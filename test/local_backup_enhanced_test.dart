import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/auto_backup.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_trim.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/screens/local_backup_screen.dart';

final Uint8List _syntheticBackupBytes = Uint8List.fromList(
  utf8.encode(
    jsonEncode(<String, Object?>{
      'format': 'wnacg-local-backup',
      'v': 1,
      'createdAt': 1700000000000,
      'history': <Object?>[
        <String, Object?>{'id': 101, 'title': '测试漫画', 'page': 5, 'at': 2000},
      ],
      'properties': <String, String>{'appearance.simple_mode': 'true'},
    }),
  ),
);

class _RecordingPicker extends FilePicker {
  String? savedPath = 'content://synthetic/saved.json';
  String? lastSavedFileName;
  Uint8List? lastSavedBytes;
  int saves = 0;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    saves++;
    lastSavedFileName = fileName;
    lastSavedBytes = bytes;
    return savedPath;
  }
}

/// Fake engine for widget tests (avoids `compute()` / SQLite inside FakeAsync).
class _FakeBackupEngine extends LocalBackupEngine {
  _FakeBackupEngine(this.preview);

  final LocalBackupPreview preview;
  Set<LocalBackupCategory>? lastExportCategories;
  Set<LocalBackupCategory>? lastRestoreCategories;
  int exports = 0;
  int previews = 0;
  int restores = 0;

  @override
  Future<Uint8List> exportBackup({
    Set<LocalBackupCategory>? categories,
    List<String>? warnings,
  }) async {
    exports++;
    lastExportCategories = categories;
    return _syntheticBackupBytes;
  }

  @override
  Future<LocalBackupPreview> previewBackup(List<int> bytes) async {
    previews++;
    return preview;
  }

  @override
  Future<LocalBackupRestoreResult> restoreBackup(
    LocalBackupPreview preview, {
    required bool confirmed,
    Set<LocalBackupCategory>? categories,
  }) async {
    restores++;
    lastRestoreCategories = categories;
    return const LocalBackupRestoreResult(
      historyImported: 1,
      historyPreserved: 0,
      propertiesReplaced: 1,
      refreshNotice: '恢复完成，已立即重载本地设置与实验室状态，无需重启应用。',
    );
  }
}

class _ThrowingEngine extends LocalBackupEngine {
  @override
  Future<Uint8List> exportBackup({
    Set<LocalBackupCategory>? categories,
    List<String>? warnings,
  }) async {
    throw StateError('simulated export failure');
  }
}

Future<void> _seedAllCategories() async {
  await storage.db.insert('view_log', <String, Object?>{
    'comic_id': 101,
    'title': '测试漫画',
    'cover': 'https://example.invalid/cover.jpg',
    'favourite_id': 0,
    'last_page': 5,
    'viewed_at': 2000,
  });
  await storage.writeProperty('appearance.simple_mode', 'true');
  await storage.writeProperty('appearance.reduce_animations', 'true');
  await storage.writeProperty('theme.light', 'pink');
  await storage.writeProperty(
    'readerDirection',
    ReaderDirection.leftToRight.toString(),
  );
  await storage.writeProperty('readerAutoMarginTrim', 'true');
  await storage.writeProperty('allow_mobile_preload', 'true');
  await storage.writeProperty(
    'lab_shelf_markers_v1',
    jsonEncode(<String, Object?>{
      'v': 1,
      'items': <String, Object?>{
        '101': <String, Object?>{'rl': true},
      },
    }),
  );
  await storage.writeProperty(
    'lab_shared_reading_lists_v1',
    jsonEncode(<String, Object?>{
      'v': 1,
      'lists': <Object?>[
        <String, Object?>{'id': 'list-1', 'name': '我的清单', 'works': '101'},
      ],
    }),
  );
  await storage.writeProperty('lab_discover_enabled_v1', 'true');
  await storage.writeProperty(
    'lab_discover_rules_v1:updates',
    jsonEncode(<String, Object?>{
      'v': 1,
      'rules': <Object?>[
        <String, Object?>{
          'id': 'rule-1',
          'kind': 'subscribe',
          'keyword': '科幻',
          'target': 'tag',
        },
      ],
    }),
  );
  await storage.writeProperty(
    'lab_tag_recommend_v1',
    jsonEncode(<String, Object?>{
      'v': 2,
      'enabled': true,
      'activeStyleId': 'default',
      'styles': <Object?>[
        <String, Object?>{'id': 'default', 'name': '综合'},
      ],
    }),
  );
}

Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final previewFinder = find.byKey(localBackupPreviewKey);
  final scrollable =
      previewFinder.evaluate().isNotEmpty &&
          find
              .descendant(of: previewFinder, matching: finder)
              .evaluate()
              .isNotEmpty
      ? find
            .descendant(of: previewFinder, matching: find.byType(Scrollable))
            .first
      : find.byType(Scrollable).first;
  final position = tester.state<ScrollableState>(scrollable).position;
  position.jumpTo(position.minScrollExtent);
  await tester.pump();
  await tester.scrollUntilVisible(finder, 180, scrollable: scrollable);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalBackupPreview realPreview;

  setUpAll(() async {
    realPreview = await const LocalBackupEngine().previewBackup(
      _syntheticBackupBytes,
    );
  });

  group('storage-backed backup engine & auto-backup tests', () {
    late Directory sourceRoot;
    late Directory restoreRoot;

    setUp(() async {
      resetAutoBackupForTest();
      resetDiscoverAccessForTest();
      sourceRoot = await Directory.systemTemp.createTemp('wnacg-enh-src-');
      restoreRoot = await Directory.systemTemp.createTemp('wnacg-enh-dst-');
      await storage.initStorage(root: sourceRoot.path);
    });

    tearDown(() async {
      resetAutoBackupForTest();
      resetDiscoverAccessForTest();
      await storage.closeStorage();
      if (sourceRoot.existsSync()) {
        await sourceRoot.delete(recursive: true);
      }
      if (restoreRoot.existsSync()) {
        await restoreRoot.delete(recursive: true);
      }
    });

    test('formats local DateTime as wnacg-backup-YYYYMMDD-HHMMSS.json', () {
      final ts = DateTime(2026, 12, 23, 6, 15, 9);
      expect(
        formatLocalBackupFilename(ts),
        'wnacg-backup-20261223-061509.json',
      );
    });

    test('export rejects empty category set', () async {
      const engine = LocalBackupEngine();
      await expectLater(
        engine.exportBackup(categories: const <LocalBackupCategory>{}),
        throwsArgumentError,
      );
    });

    test('unchecking categories omits them from exported JSON', () async {
      const engine = LocalBackupEngine();
      await _seedAllCategories();
      final bytes = await engine.exportBackup(
        categories: const <LocalBackupCategory>{
          LocalBackupCategory.readingHistory,
          LocalBackupCategory.shelfMarkers,
        },
      );
      final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(decoded['format'], 'wnacg-local-backup');
      expect(decoded['v'], localBackupFormatVersion);
      expect((decoded['history'] as List).length, 1);

      final props = decoded['properties'] as Map<String, dynamic>;
      expect(props.keys, equals(<String>['lab_shelf_markers_v1']));
      expect(props.containsKey('appearance.simple_mode'), isFalse);
      expect(props.containsKey('lab_shared_reading_lists_v1'), isFalse);
      expect(props.containsKey('lab_discover_enabled_v1'), isFalse);
      expect(props.containsKey('lab_discover_rules_v1:updates'), isFalse);
      expect(props.containsKey('lab_tag_recommend_v1'), isFalse);

      final preview = await engine.previewBackup(bytes);
      expect(preview.counts['history'], 1);
      expect(preview.counts['properties'], 0);
      expect(preview.counts['shelfItems'], 1);
      expect(preview.counts['readingLists'], 0);
      expect(preview.counts['discoverRules'], 0);
      expect(preview.counts['recommendStyles'], 0);
    });

    test(
      'unchecking categories during restore leaves local SQLite untouched',
      () async {
        const engine = LocalBackupEngine();
        await _seedAllCategories();
        final fullBytes = await engine.exportBackup();
        final preview = await engine.previewBackup(fullBytes);

        await storage.closeStorage();
        await storage.initStorage(root: restoreRoot.path);
        await storage.writeProperty('appearance.simple_mode', 'false');
        await storage.writeProperty('theme.light', 'monochrome');
        await storage.writeProperty('lab_discover_enabled_v1', 'false');

        await expectLater(
          engine.restoreBackup(
            preview,
            confirmed: true,
            categories: const <LocalBackupCategory>{},
          ),
          throwsArgumentError,
        );

        final result = await engine.restoreBackup(
          preview,
          confirmed: true,
          categories: const <LocalBackupCategory>{
            LocalBackupCategory.readingHistory,
            LocalBackupCategory.shelfMarkers,
          },
        );

        expect(result.historyImported, 1);
        expect(result.propertiesReplaced, 1);
        expect(result.refreshNotice, contains('无需重启'));
        expect(await storage.readProperty('appearance.simple_mode'), 'false');
        expect(await storage.readProperty('theme.light'), 'monochrome');
        expect(await storage.readProperty('lab_discover_enabled_v1'), 'false');
        expect(await storage.readProperty('lab_shelf_markers_v1'), isNotEmpty);
        expect(await storage.readProperty('lab_shared_reading_lists_v1'), '');
        expect(await storage.readProperty('lab_tag_recommend_v1'), '');
      },
    );

    test(
      'restore updates theme, reader prefs, and discoverEnabled in memory immediately',
      () async {
        const engine = LocalBackupEngine();
        await _seedAllCategories();
        final fullBytes = await engine.exportBackup();
        final preview = await engine.previewBackup(fullBytes);

        await storage.closeStorage();
        await storage.initStorage(root: restoreRoot.path);

        await initTheme();
        await initReaderDirection();
        await reloadReaderTrimEnabled();
        await loadDiscoverEnabled();
        expect(appearance.simpleMode, isFalse);
        expect(discoverEnabled.value, isFalse);
        expect(readerTrimEnabled.value, isFalse);

        var themeBroadcasts = 0;
        void onThemeChanged() => themeBroadcasts++;
        themeEvent.addListener(onThemeChanged);
        addTearDown(() => themeEvent.removeListener(onThemeChanged));

        await engine.restoreBackup(preview, confirmed: true);

        expect(themeBroadcasts, greaterThanOrEqualTo(1));
        expect(appearance.simpleMode, isTrue);
        expect(appearance.reduceAnimations, isTrue);
        expect(currentReaderDirection, ReaderDirection.values[1]);
        expect(readerTrimEnabled.value, isTrue);
        expect(feedNetwork.allowMobilePreload, isTrue);
        expect(discoverEnabled.value, isTrue);
      },
    );

    test(
      'auto-backup respects interval window, writes to autobackup/, and prunes beyond retention',
      () async {
        await _seedAllCategories();
        var currentTime = DateTime(2026, 12, 23, 6, 0, 0);
        configureAutoBackupForTest(clock: () => currentTime);

        await initAutoBackupConfig();
        expect(autoBackupInterval, AutoBackupInterval.off);
        expect(autoBackupRetention, defaultAutoBackupRetention);
        expect(await runStartupAutoBackupIfDue(), isFalse);
        expect(await listAutoBackupSnapshots(), isEmpty);

        await setAutoBackupInterval(AutoBackupInterval.daily);
        await setAutoBackupRetention(2);
        expect(await storage.readProperty(autoBackupIntervalProperty), 'daily');
        expect(await storage.readProperty(autoBackupRetentionProperty), '2');

        final exported = utf8.decode(
          await const LocalBackupEngine().exportBackup(),
        );
        expect(exported, isNot(contains(autoBackupIntervalProperty)));
        expect(exported, isNot(contains(autoBackupRetentionProperty)));
        expect(exported, isNot(contains(autoBackupLastAtProperty)));

        expect(await runStartupAutoBackupIfDue(), isTrue);
        var snapshots = await listAutoBackupSnapshots();
        expect(snapshots.length, 1);
        expect(snapshots.single.fileName, 'wnacg-backup-20261223-060000.json');
        expect(
          p.dirname(snapshots.single.filePath),
          p.join(storage.dataDir.path, autoBackupSubdirName),
        );

        // Inside 1-day interval window: skipped.
        currentTime = DateTime(2026, 12, 23, 18, 0, 0);
        expect(await runStartupAutoBackupIfDue(), isFalse);
        expect((await listAutoBackupSnapshots()).length, 1);

        // Past 1-day interval: creates second snapshot.
        currentTime = DateTime(2026, 12, 24, 6, 0, 1);
        expect(await runStartupAutoBackupIfDue(), isTrue);
        snapshots = await listAutoBackupSnapshots();
        expect(snapshots.length, 2);

        // Past another day: creates third snapshot and prunes oldest to retain 2.
        currentTime = DateTime(2026, 12, 25, 6, 0, 2);
        expect(await runStartupAutoBackupIfDue(), isTrue);
        snapshots = await listAutoBackupSnapshots();
        expect(snapshots.length, 2);
        expect(
          snapshots.map((s) => s.fileName).toList(),
          equals(<String>[
            'wnacg-backup-20261225-060002.json',
            'wnacg-backup-20261224-060001.json',
          ]),
        );

        final bytes = await readAutoBackupSnapshotBytes(snapshots.first);
        final preview = await const LocalBackupEngine().previewBackup(bytes);
        expect(preview.formatVersion, 1);
        expect(preview.counts['history'], 1);
      },
    );

    test(
      'auto-backup error leaves no partial files and does not update lastAt',
      () async {
        configureAutoBackupForTest(
          clock: () => DateTime(2026, 12, 23, 7, 0, 0),
          engine: _ThrowingEngine(),
          interval: AutoBackupInterval.daily,
        );
        await expectLater(runStartupAutoBackupIfDue(), throwsStateError);
        expect(await listAutoBackupSnapshots(), isEmpty);
        expect(await storage.readProperty(autoBackupLastAtProperty), '');
      },
    );
  });

  group('LocalBackupScreen UI tests', () {
    late _RecordingPicker picker;
    FilePicker? originalPicker;

    setUp(() {
      resetAutoBackupForTest();
      picker = _RecordingPicker();
      try {
        originalPicker = FilePicker.platform;
      } on Error {
        originalPicker = null;
      }
      FilePicker.platform = picker;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });

    tearDown(() {
      resetAutoBackupForTest();
      FilePicker.platform = originalPicker ?? _RecordingPicker();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
      'export uses timestamped filename and disables when all categories unchecked',
      (tester) async {
        try {
          final engine = _FakeBackupEngine(realPreview);
          final fixedNow = DateTime(2026, 12, 23, 6, 15, 0);

          await tester.pumpWidget(
            MaterialApp(
              home: LocalBackupScreen(engine: engine, now: () => fixedNow),
            ),
          );
          await tester.pumpAndSettle();

          final recBox = find.byKey(
            localBackupExportCategoryKey(LocalBackupCategory.recommendStyles),
          );
          await _reveal(tester, recBox);
          await tester.tap(recBox);
          await tester.pumpAndSettle();

          final exportBtn = find.byKey(localBackupExportButtonKey);
          await _reveal(tester, exportBtn);
          await tester.tap(exportBtn);
          await tester.pumpAndSettle();

          expect(engine.exports, 1);
          expect(
            engine.lastExportCategories,
            isNot(contains(LocalBackupCategory.recommendStyles)),
          );
          expect(picker.saves, 1);
          expect(picker.lastSavedFileName, 'wnacg-backup-20261223-061500.json');

          for (final cat in LocalBackupCategory.values) {
            if (cat == LocalBackupCategory.recommendStyles) continue;
            final box = find.byKey(localBackupExportCategoryKey(cat));
            await _reveal(tester, box);
            await tester.tap(box);
            await tester.pumpAndSettle();
          }
          await _reveal(tester, exportBtn);
          expect(tester.widget<FilledButton>(exportBtn).onPressed, isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'auto-backup section shows uninstall notice, lists snapshots, supports preview/restore and export copy',
      (tester) async {
        late Directory tempRoot;
        try {
          const expectedFileName = 'wnacg-backup-20261223-083000.json';
          await tester.runAsync(() async {
            tempRoot = await Directory.systemTemp.createTemp('wnacg-ui-ab-');
            await storage.initStorage(root: tempRoot.path);
            await setAutoBackupInterval(AutoBackupInterval.daily);
            await setAutoBackupRetention(5);
            final dir = autoBackupDirectory();
            await dir.create(recursive: true);
            await File(
              p.join(dir.path, expectedFileName),
            ).writeAsBytes(_syntheticBackupBytes, flush: true);
          });

          final engine = _FakeBackupEngine(realPreview);
          await tester.pumpWidget(
            MaterialApp(home: LocalBackupScreen(engine: engine)),
          );
          for (var i = 0; i < 20; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();

          final uninstallText = find.textContaining('卸载应用时会被一并删除');
          await _reveal(tester, uninstallText);
          expect(uninstallText, findsOneWidget);

          // Test changing auto-backup interval via dialog.
          final intervalTile = find.byKey(localBackupAutoIntervalKey);
          await _reveal(tester, intervalTile);
          await tester.tap(intervalTile);
          await tester.pumpAndSettle();
          await tester.tap(find.text('每周'));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pumpAndSettle();
          expect(autoBackupInterval, AutoBackupInterval.weekly);

          final previewBtn = find.byKey(
            localBackupAutoPreviewKey(expectedFileName),
          );
          final exportCopyBtn = find.byKey(
            localBackupAutoExportKey(expectedFileName),
          );
          await _reveal(tester, previewBtn);
          expect(previewBtn, findsOneWidget);
          expect(exportCopyBtn, findsOneWidget);

          // Export copy uses snapshot filename.
          await tester.tap(exportCopyBtn);
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(picker.saves, 1);
          expect(picker.lastSavedFileName, expectedFileName);

          // Preview snapshot -> uncheck localPreferences -> restore selectively.
          await _reveal(tester, previewBtn);
          await tester.tap(previewBtn);
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();

          expect(find.byKey(localBackupPreviewKey), findsOneWidget);
          final prefRestoreBox = find.byKey(
            localBackupRestoreCategoryKey(LocalBackupCategory.localPreferences),
          );
          await _reveal(tester, prefRestoreBox);
          await tester.tap(prefRestoreBox);
          await tester.pumpAndSettle();

          final restoreBtn = find.byKey(localBackupRestoreButtonKey);
          await _reveal(tester, restoreBtn);
          await tester.tap(restoreBtn);
          await tester.pumpAndSettle();

          await tester.tap(find.text('已停止阅读和编辑，确认恢复'));
          await tester.pumpAndSettle();

          expect(engine.restores, 1);
          expect(
            engine.lastRestoreCategories,
            isNot(contains(LocalBackupCategory.localPreferences)),
          );
          expect(
            engine.lastRestoreCategories,
            contains(LocalBackupCategory.readingHistory),
          );

          final exportBtn = find.byKey(localBackupExportButtonKey);
          await _reveal(tester, exportBtn);
          expect(tester.widget<FilledButton>(exportBtn).onPressed, isNotNull);
        } finally {
          await tester.runAsync(() async {
            await storage.closeStorage();
            if (tempRoot.existsSync()) {
              await tempRoot.delete(recursive: true);
            }
          });
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
