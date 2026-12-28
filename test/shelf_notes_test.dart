import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_note_sheet.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';

import 'support/shelf_fakes.dart';

class _MemoryKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _NoteShelfRepository extends FakeShelfRepository {
  final ShelfMarkerStore store;
  final List<ShelfHistoryRecord> histories;

  _NoteShelfRepository({
    required this.store,
    this.histories = const <ShelfHistoryRecord>[],
  });

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    final inspection = await store.inspectMarkers();
    final items = mergeShelfItems(
      histories: histories,
      downloads: const <ShelfDownloadRecord>[],
      markers: inspection.markers,
    );
    return ShelfSnapshot(
      histories: histories,
      downloads: const <ShelfDownloadRecord>[],
      markers: inspection.markers,
      items: items,
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
      storageIssue: inspection.issue,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) => store.setReadLaterDetailed(
    comicId,
    readLater,
    titleSnapshot: titleSnapshot,
  );

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) => store.undoLaterMutation(mutation);

  @override
  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) =>
      store.setTags(comicId, tags);

  @override
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) =>
      store.setNote(comicId, note);

  @override
  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) => store.undoNoteMutation(mutation);

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) =>
      store.removeMarker(comicId);

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() =>
      store.clearAllReadLater();

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() => store.clearAllMarkers();

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) => store.setReadLaterBatch(
    comicIds,
    readLater,
    titleSnapshots: titleSnapshots,
  );

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) => store.undoBatchLaterMutation(mutation);

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) =>
      store.updateTagsBatch(comicIds, addTags: addTags, removeTags: removeTags);

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) =>
      store.removeMarkersBatch(comicIds);
}

const String _minimalDetailHtml = '''
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-fantasy.html">奇幻</a>
    <p>簡介：测试简介</p>
  </div>
  <div class="uwuinfo"><p>测试作者</p></div>
</body></html>
''';

void main() {
  group('ShelfMarker & ShelfItem note model', () {
    test(
      'serializes trimmed note under key n, caps at 500 chars, drops empty',
      () {
        final marker = ShelfMarker(
          note: '  第3章彩页很棒  \r\n第二行  ',
          updatedAt: 1000,
        );
        expect(marker.isEmpty, isFalse);
        expect(marker.isNotEmpty, isTrue);

        final json = marker.toJson();
        expect(json['n'], '第3章彩页很棒  \n第二行');
        expect(json.containsKey('rl'), isFalse);
        expect(json.containsKey('tags'), isFalse);

        final roundtrip = ShelfMarker.fromJson(json);
        expect(roundtrip.note, '第3章彩页很棒  \n第二行');
        expect(roundtrip.readLater, isFalse);
        expect(roundtrip.tags, isEmpty);

        final blank = const ShelfMarker(note: '   \n\t  ');
        expect(blank.toJson().containsKey('n'), isFalse);

        final overLimit = 'a' * (maxShelfNoteLength + 40);
        final capped = ShelfMarker.empty.copyWith(note: overLimit);
        expect(capped.note.length, maxShelfNoteLength);
      },
    );

    test('loads legacy payloads without n key cleanly', () {
      final legacy = ShelfMarker.fromJson(<String, Object?>{
        'rl': true,
        'la': 500,
        't': '旧记录',
        'tags': <String>['收藏'],
        'at': 600,
      });
      expect(legacy.readLater, isTrue);
      expect(legacy.note, '');
      expect(legacy.tags, <String>['收藏']);
    });

    test('ShelfItem.matchesQuery matches note text case-insensitively', () {
      const marker = ShelfMarker(note: '汉化组Quality高，推荐重看', updatedAt: 100);
      final items = mergeShelfItems(
        histories: const <ShelfHistoryRecord>[
          ShelfHistoryRecord(
            comicId: 77,
            title: '普通标题',
            cover: '',
            lastPage: 2,
            viewedAt: 200,
          ),
        ],
        downloads: const <ShelfDownloadRecord>[],
        markers: const <int, ShelfMarker>{77: marker},
      );
      expect(items, hasLength(1));
      expect(items.single.hasNote, isTrue);
      expect(items.single.matchesQuery('quality'), isTrue);
      expect(items.single.matchesQuery('重看'), isTrue);
      expect(items.single.matchesQuery('不存在'), isFalse);
    });
  });

  group('ShelfMarkerStore note mutations & validation', () {
    test('persists note-only marker and supports race-safe undo', () async {
      final kv = _MemoryKvStore();
      var now = 1000;
      final store = ShelfMarkerStore(kv: kv, nowMs: () => now += 10);

      final added = await store.setNote(42, '  记个提醒  ');
      expect(added.previousMarker, ShelfMarker.empty);
      expect(added.currentMarker.note, '记个提醒');
      expect(added.currentMarker.readLater, isFalse);

      // Re-instantiate store against same KV to verify persistence across restart.
      final reloadedInspection = await ShelfMarkerStore(
        kv: kv,
      ).inspectMarkers();
      expect(reloadedInspection.isHealthy, isTrue);
      expect(reloadedInspection.markers[42]?.note, '记个提醒');

      // Concurrent tag edit should survive undoing the note mutation.
      await store.setTags(42, <String>['精装']);
      final afterUndo = await store.undoNoteMutation(added);
      expect(afterUndo[42]?.note, '');
      expect(afterUndo[42]?.tags, <String>['精装']);

      // Clearing note when no other fields exist removes marker cleanly.
      await store.setTags(42, const <String>[]);
      final cleared = await store.setNote(42, '   ');
      expect(cleared.markers.containsKey(42), isFalse);
    });

    test(
      '_validateItemMap rejects non-string or over-limit n without corrupting valid markers',
      () async {
        final kv = _MemoryKvStore();
        kv.data[labShelfMarkersPropertyKey] = jsonEncode(<String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '1': <String, Object?>{'n': '有效备注', 'at': 100},
            '2': <String, Object?>{'n': 12345, 'at': 200},
            '3': <String, Object?>{
              'n': 'x' * (maxShelfNoteLength + 1),
              'at': 300,
            },
          },
        });

        final store = ShelfMarkerStore(kv: kv);
        final inspection = await store.inspectMarkers();
        expect(inspection.isHealthy, isFalse);
        expect(
          inspection.issue?.kind,
          ShelfMarkerStorageErrorKind.partialCorruption,
        );
        expect(inspection.issue?.corruptedEntryCount, 2);
        expect(inspection.markers.keys, <int>[1]);
        expect(inspection.markers[1]?.note, '有效备注');
      },
    );
  });

  group('Local backup & Cloud Sync note portability', () {
    late Directory sourceRoot;
    late Directory restoreRoot;

    setUp(() async {
      sourceRoot = await Directory.systemTemp.createTemp('wnacg-notes-src-');
      restoreRoot = await Directory.systemTemp.createTemp('wnacg-notes-dst-');
      await storage.initStorage(root: sourceRoot.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (sourceRoot.existsSync()) await sourceRoot.delete(recursive: true);
      if (restoreRoot.existsSync()) await restoreRoot.delete(recursive: true);
    });

    test('local backup export & restore preserves per-comic notes', () async {
      final store = ShelfMarkerStore();
      await store.setNote(88, '备份里的本地备注');

      const engine = LocalBackupEngine();
      final bytes = await engine.exportBackup();
      final preview = await engine.previewBackup(bytes);
      expect(preview.counts['shelfItems'], 1);

      await storage.closeStorage();
      await storage.initStorage(root: restoreRoot.path);
      await engine.restoreBackup(preview, confirmed: true);

      final restoredInspection = await ShelfMarkerStore().inspectMarkers();
      expect(restoredInspection.isHealthy, isTrue);
      expect(restoredInspection.markers[88]?.note, '备份里的本地备注');
    });

    test(
      'local backup rejects non-string or over-limit note in shelf',
      () async {
        const engine = LocalBackupEngine();
        String buildBackup(Object? noteVal) => jsonEncode(<String, Object?>{
          'format': 'wnacg-local-backup',
          'v': 1,
          'createdAt': 0,
          'history': const <Object>[],
          'properties': <String, String>{
            labShelfMarkersPropertyKey: jsonEncode(<String, Object?>{
              'v': 1,
              'items': <String, Object?>{
                '88': <String, Object?>{'n': noteVal, 'at': 100},
              },
            }),
          },
        });

        await expectLater(
          engine.previewBackup(utf8.encode(buildBackup(999))),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          engine.previewBackup(utf8.encode(buildBackup('a' * 501))),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'Cloud Sync merges shelf notes by newer at timestamp and caps size',
      () {
        final local = <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '10': <String, Object?>{'n': '旧备注', 'at': 100},
            '20': <String, Object?>{'n': '本地较新备注', 'at': 500},
            '30': <String, Object?>{'n': '仅本地备注', 'at': 300},
          },
        };
        final remote = <String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '10': <String, Object?>{'n': '远端较新备注', 'at': 200},
            '20': <String, Object?>{'n': '远端旧备注', 'at': 400},
            '40': <String, Object?>{'n': '  ${'b' * 600}  ', 'at': 600},
          },
        };

        final merged = mergeCloudSyncBucket('shelf', local, remote);
        final items = merged.document['items'] as Map<String, Object?>;
        expect((items['10'] as Map)['n'], '远端较新备注');
        expect((items['20'] as Map)['n'], '本地较新备注');
        expect((items['30'] as Map)['n'], '仅本地备注');
        expect(((items['40'] as Map)['n'] as String).length, 500);

        final tiny = mergeCloudSyncBucket(
          'shelf',
          local,
          remote,
          limits: const CloudSyncMergeLimits(maxShelfBytes: 120),
        );
        expect(jsonEncode(tiny.document).length, lessThanOrEqualTo(120));
        expect(tiny.warnings, isNotEmpty);
      },
    );
  });

  group('ComicInfoScreen & ShelfScreen local notes UI', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('wnacg-notes-ui-');
      await storage.initStorage(root: tempRoot.path);
      await host_config.initHost();
      host_config.host = 'https://mirror-a.example';
    });

    tearDown(() async {
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      await storage.closeStorage();
      if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
    });

    testWidgets(
      'ComicInfoScreen hides note card when empty, edits/saves/clears with zero extra network calls',
      (tester) async {
        var detailRequests = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            detailRequests += 1;
            return http.Response.bytes(
              utf8.encode(_minimalDetailHtml),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          }),
        );

        final kv = _MemoryKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv),
        );
        final comic = ComicSimple(
          id: 501,
          cover: '',
          title: '雾都回响',
          favouriteId: 0,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(comic, laterControllerForTest: controller),
          ),
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final baselineRequests = detailRequests;
        // No note card when empty.
        expect(find.byKey(comicInfoNoteCardKey), findsNothing);
        expect(find.byKey(comicInfoNoteButtonKey), findsOneWidget);

        // Tap 备注 to open bottom sheet.
        await tester.tap(find.byKey(comicInfoNoteButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfNoteEditorSheetKey), findsOneWidget);
        expect(find.text('仅本地保存，随书架同步'), findsOneWidget);
        expect(find.text('0 / 500'), findsOneWidget);

        // Enter note and save.
        await tester.enterText(
          find.byKey(shelfNoteEditorInputKey),
          '画风很精致，第3章彩页值得重看',
        );
        await tester.pump();
        expect(find.text('15 / 500'), findsOneWidget);

        await tester.tap(find.byKey(shelfNoteEditorSaveButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(comicInfoNoteCardKey), findsOneWidget);
        expect(find.text('画风很精致，第3章彩页值得重看'), findsOneWidget);
        expect(controller.noteSync(501), '画风很精致，第3章彩页值得重看');

        // Reopen editor via card's 编辑 button, tap 清空 with confirmation, save.
        await tester.tap(find.byKey(comicInfoNoteEditButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfNoteEditorClearButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfNoteEditorClearConfirmKey), findsOneWidget);
        await tester.tap(find.byKey(shelfNoteEditorClearConfirmKey));
        await tester.pumpAndSettle();
        expect(find.text('0 / 500'), findsOneWidget);

        await tester.tap(find.byKey(shelfNoteEditorSaveButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(comicInfoNoteCardKey), findsNothing);
        expect(controller.noteSync(501), '');
        // Zero network requests fired during note view/edit/clear.
        expect(detailRequests, baselineRequests);
      },
    );

    testWidgets(
      'ShelfScreen searches by note text, shows note badge, and edits note from badge',
      (tester) async {
        final kv = _MemoryKvStore();
        final store = ShelfMarkerStore(kv: kv);
        await store.setNote(101, '特别喜欢的彩页合集');
        await store.setNote(202, '待补完');

        final repo = _NoteShelfRepository(
          store: store,
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 101,
              title: '甲作品',
              cover: '',
              lastPage: 3,
              viewedAt: 2000,
            ),
            ShelfHistoryRecord(
              comicId: 202,
              title: '乙作品',
              cover: '',
              lastPage: 1,
              viewedAt: 1000,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(home: ShelfScreen(repositoryForTest: repo)),
        );
        await tester.pumpAndSettle();

        expect(find.text('甲作品'), findsOneWidget);
        expect(find.text('乙作品'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('shelf_note_badge_101')),
          findsOneWidget,
        );

        // Search by note keyword.
        await tester.tap(find.byKey(shelfSearchButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(shelfSearchFieldKey), '彩页合集');
        await tester.pumpAndSettle();

        expect(find.text('甲作品'), findsOneWidget);
        expect(find.text('乙作品'), findsNothing);

        // Tap note badge to open editor and update note.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_note_badge_101')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(shelfNoteEditorSheetKey), findsOneWidget);
        await tester.enterText(find.byKey(shelfNoteEditorInputKey), '彩页合集已二刷');
        await tester.tap(find.byKey(shelfNoteEditorSaveButtonKey));
        await tester.pumpAndSettle();

        final reloadedInspection = await store.inspectMarkers();
        expect(reloadedInspection.isHealthy, isTrue);
        expect(reloadedInspection.markers[101]?.note, '彩页合集已二刷');
      },
    );
  });
}
