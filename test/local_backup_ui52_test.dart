import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/screens/local_backup_screen.dart';

final Uint8List _backupBytes = Uint8List.fromList(
  utf8.encode(
    jsonEncode(<String, Object?>{
      'format': 'wnacg-local-backup',
      'v': 1,
      'createdAt': 1700000000000,
      'history': <Object?>[
        <String, Object?>{
          'id': 52,
          'title': 'Synthetic book',
          'page': 3,
          'at': 100,
        },
      ],
      'properties': <String, String>{'appearance.simple_mode': 'true'},
    }),
  ),
);

const _restored = LocalBackupRestoreResult(
  historyImported: 1,
  historyPreserved: 2,
  propertiesReplaced: 1,
  refreshNotice: '恢复完成，已立即重载本地设置与实验室状态，无需重启应用。',
);

class _RecordingEngine extends LocalBackupEngine {
  _RecordingEngine(this.preview);

  final LocalBackupPreview preview;
  int exports = 0;
  int previews = 0;
  int restores = 0;
  List<int>? receivedBytes;
  LocalBackupPreview? restoredPreview;
  bool? restoreConfirmed;
  Set<LocalBackupCategory>? exportedCategories;
  Set<LocalBackupCategory>? restoredCategories;
  Future<Uint8List> Function()? onExport;
  Future<LocalBackupPreview> Function()? onPreview;
  Future<LocalBackupRestoreResult> Function()? onRestore;

  @override
  Future<Uint8List> exportBackup({
    Set<LocalBackupCategory>? categories,
    List<String>? warnings,
  }) async {
    exports++;
    exportedCategories = categories;
    return onExport == null ? _backupBytes : await onExport!();
  }

  @override
  Future<LocalBackupPreview> previewBackup(List<int> bytes) async {
    previews++;
    receivedBytes = List<int>.of(bytes);
    return onPreview == null ? preview : await onPreview!();
  }

  @override
  Future<LocalBackupRestoreResult> restoreBackup(
    LocalBackupPreview preview, {
    required bool confirmed,
    Set<LocalBackupCategory>? categories,
  }) async {
    restores++;
    restoredPreview = preview;
    restoreConfirmed = confirmed;
    restoredCategories = categories;
    return onRestore == null ? _restored : await onRestore!();
  }
}

// The native picker boundary is replaced; no system dialogs or real files.
class _Picker extends FilePicker {
  FilePickerResult? result;
  String? savedPath = 'content://synthetic-picker/chosen-document';
  Future<FilePickerResult?> Function()? onPick;
  Future<String?> Function()? onSave;
  int picks = 0;
  int saves = 0;
  Uint8List? savedBytes;
  bool? requestedData;
  bool? requestedStream;
  bool? requestedMultiple;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    picks++;
    requestedData = withData;
    requestedStream = withReadStream;
    requestedMultiple = allowMultiple;
    return onPick == null ? result : await onPick!();
  }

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
    savedBytes = bytes;
    return onSave == null ? savedPath : await onSave!();
  }
}

class _OfflineOnly extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Network forbidden in local backup UI tests');
  }
}

FilePickerResult _selection({int? size, Stream<List<int>>? stream}) {
  return FilePickerResult(<PlatformFile>[
    PlatformFile(
      name: 'synthetic.json',
      size: size ?? _backupBytes.length,
      readStream: stream ?? Stream<List<int>>.value(_backupBytes),
    ),
  ]);
}

Future<void> _reveal(WidgetTester tester, Key key) async {
  final previewFinder = find.byKey(localBackupPreviewKey);
  final scrollable =
      previewFinder.evaluate().isNotEmpty &&
          find
              .descendant(of: previewFinder, matching: find.byKey(key))
              .evaluate()
              .isNotEmpty
      ? find
            .descendant(of: previewFinder, matching: find.byType(Scrollable))
            .first
      : find.byType(Scrollable).first;
  final position = tester.state<ScrollableState>(scrollable).position;
  position.jumpTo(position.minScrollExtent);
  await tester.pump();
  await tester.scrollUntilVisible(find.byKey(key), 180, scrollable: scrollable);
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Key key) async {
  await _reveal(tester, key);
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

Future<void> _showPreview(WidgetTester tester) async {
  await _tap(tester, localBackupImportButtonKey);
  expect(find.byKey(localBackupPreviewKey), findsOneWidget);
  await _reveal(tester, localBackupRestoreButtonKey);
}

void _androidTest(
  String description,
  Future<void> Function(WidgetTester) body,
) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      // Flutter verifies foundation globals before tearDown callbacks run.
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalBackupPreview realPreview;
  late _RecordingEngine engine;
  late _Picker picker;
  late _OfflineOnly offline;
  FilePicker? originalPicker;
  HttpOverrides? originalHttp;

  setUpAll(() async {
    // Genuine validated token, without accessing storage or any real user data.
    realPreview = await const LocalBackupEngine().previewBackup(_backupBytes);
  });

  setUp(() {
    engine = _RecordingEngine(realPreview);
    picker = _Picker();
    try {
      originalPicker = FilePicker.platform;
    } on Error {
      originalPicker = null;
    }
    FilePicker.platform = picker;
    originalHttp = HttpOverrides.current;
    offline = _OfflineOnly();
    HttpOverrides.global = offline;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    HttpOverrides.global = originalHttp;
    FilePicker.platform = originalPicker ?? _Picker();
    debugDefaultTargetPlatformOverride = null;
    expect(offline.attempts, 0);
  });

  Future<void> mount(WidgetTester tester, {bool largeText = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(largeText ? 2 : 1),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: LocalBackupScreen(engine: engine),
      ),
    );
    await tester.pumpAndSettle();
  }

  _androidTest(
    'opening is inert; warnings remain accessible with reduced motion',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await mount(tester);
      expect(engine.exports + engine.previews + engine.restores, 0);
      expect(picker.picks + picker.saves, 0);
      // Primary actions are visible above the fold on 390x844 without scrolling.
      final exportRect = tester.getRect(find.byKey(localBackupExportButtonKey));
      final importRect = tester.getRect(find.byKey(localBackupImportButtonKey));
      expect(exportRect.bottom, lessThanOrEqualTo(844));
      expect(importRect.bottom, lessThanOrEqualTo(844));
      // Compact warning notice is visible initially; full copy expands cleanly.
      expect(find.textContaining('未加密、无密码保护'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(localBackupRestoreButtonKey), findsNothing);

      await tester.tap(find.byKey(localBackupSafetyNoticeKey));
      await tester.pumpAndSettle();
      expect(find.textContaining('不会上传或联网同步'), findsOneWidget);
      expect(find.textContaining('包含：阅读历史'), findsOneWidget);
      expect(find.textContaining('不包含：账号与凭据'), findsOneWidget);
      expect(find.textContaining('缺少内容的本地设置不变'), findsOneWidget);
    },
  );

  _androidTest(
    'Android save sends bytes once and never opens the returned URI',
    (tester) async {
      final gate = Completer<String?>();
      picker.onSave = () => gate.future;
      await mount(tester);
      await tester.scrollUntilVisible(
        find.byKey(localBackupExportButtonKey),
        180,
      );
      final send = tester
          .widget<FilledButton>(find.byKey(localBackupExportButtonKey))
          .onPressed!;
      send();
      send();
      await tester.pump();
      expect(engine.exports, 1);
      expect(picker.saves, 1);
      expect(identical(picker.savedBytes, _backupBytes), isTrue);
      expect(
        tester
            .widget<FilledButton>(find.byKey(localBackupExportButtonKey))
            .onPressed,
        isNull,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      gate.complete(picker.savedPath);
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byKey(localBackupStatusBannerKey), findsOneWidget);
      expect(find.textContaining('备份已保存'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
      expect(picker.saves, 1);
      expect(engine.previews + engine.restores, 0);
    },
  );

  _androidTest(
    'cancelled save and picker failure fail safely and allow retry',
    (tester) async {
      picker.savedPath = null;
      await mount(tester);
      await _tap(tester, localBackupExportButtonKey);
      expect(find.text('已取消保存备份。'), findsOneWidget);
      expect(find.textContaining('备份已保存'), findsNothing);
      picker.onSave = () async => throw StateError('synthetic-private-path');
      await _tap(tester, localBackupExportButtonKey);
      expect(find.byKey(localBackupStatusBannerKey), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      expect(find.textContaining('保存失败'), findsOneWidget);
      expect(find.textContaining('synthetic-private-path'), findsNothing);
      expect(engine.exports, 2);
      expect(picker.saves, 2);
    },
  );

  _androidTest('desktop rejects URIs, shares, traversal and device targets', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await mount(tester);
    for (final path in <String>[
      'content://synthetic-picker/document',
      '//synthetic-share/out.json',
      '../out.json',
      '/dev/null.json',
    ]) {
      picker.savedPath = path;
      await _tap(tester, localBackupExportButtonKey);
      expect(find.textContaining('保存失败'), findsOneWidget);
      expect(find.textContaining('备份已保存'), findsNothing);
    }
    expect(picker.saves, 4);
    expect(picker.savedBytes, isNull);
  });

  _androidTest('pending native import is locked against repeated activation', (
    tester,
  ) async {
    final gate = Completer<FilePickerResult?>();
    picker.onPick = () => gate.future;
    await mount(tester);
    await _reveal(tester, localBackupImportButtonKey);
    final choose = tester
        .widget<OutlinedButton>(find.byKey(localBackupImportButtonKey))
        .onPressed!;
    choose();
    choose();
    await tester.pump();
    expect(picker.picks, 1);
    expect(engine.previews + engine.restores, 0);
    gate.complete(null);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(localBackupImportButtonKey))
          .onPressed,
      isNotNull,
    );
  });

  _androidTest('cancelled import does not preview, restore or load storage', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, localBackupImportButtonKey);
    expect(engine.exports + engine.previews + engine.restores, 0);
    expect(picker.picks, 1);
    expect(find.byKey(localBackupPreviewKey), findsNothing);
  });

  for (final size in <int>[-1, 0, LocalBackupEngine.maxBackupBytes + 1]) {
    _androidTest(
      'reject metadata size $size before subscribing or allocating',
      (tester) async {
        var subscriptions = 0;
        Stream<List<int>> stream() async* {
          subscriptions++;
          yield <int>[1];
        }

        picker.result = _selection(size: size, stream: stream());
        await mount(tester);
        await _tap(tester, localBackupImportButtonKey);
        expect(subscriptions, 0);
        expect(engine.previews + engine.restores, 0);
        expect(find.byKey(localBackupPreviewKey), findsNothing);
      },
    );
  }

  _androidTest('growth and truncation are rejected before engine preview', (
    tester,
  ) async {
    var closed = false;
    Stream<List<int>> growing() async* {
      try {
        yield <int>[1, 2];
        fail('oversized stream must be cancelled');
      } finally {
        closed = true;
      }
    }

    picker.result = _selection(size: 1, stream: growing());
    await mount(tester);
    await _tap(tester, localBackupImportButtonKey);
    expect(closed, isTrue);
    expect(engine.previews, 0);
    picker.result = _selection(
      size: 2,
      stream: Stream<List<int>>.value(<int>[1]),
    );
    await _tap(tester, localBackupImportButtonKey);
    expect(engine.previews + engine.restores, 0);
  });

  _androidTest(
    'missing stream does not fall back to picker bytes or unsafe paths',
    (tester) async {
      picker.result = FilePickerResult(<PlatformFile>[
        PlatformFile(
          name: 'synthetic.json',
          size: _backupBytes.length,
          bytes: _backupBytes,
          path: '//synthetic-share/never-open.json',
        ),
      ]);
      await mount(tester);
      await _tap(tester, localBackupImportButtonKey);
      expect(engine.previews + engine.restores, 0);
      expect(find.byKey(localBackupPreviewKey), findsNothing);
    },
  );

  _androidTest(
    'bounded preview shows counts and scope; cancelling restores nothing',
    (tester) async {
      picker.result = _selection();
      await mount(tester);
      await _showPreview(tester);
      expect(engine.receivedBytes, orderedEquals(_backupBytes));
      expect(picker.requestedData, isFalse);
      expect(picker.requestedStream, isTrue);
      expect(picker.requestedMultiple, isFalse);
      expect(engine.restores, 0);
      expect(find.text('格式版本：1'), findsOneWidget);
      expect(
        find.textContaining(
          RegExp(r'^创建时间：\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$'),
        ),
        findsOneWidget,
      );
      expect(find.text('阅读历史：1 条'), findsOneWidget);
      expect(find.text('本地偏好：1 项'), findsOneWidget);
      for (final label in <String>[
        '书架标记：0 项',
        '阅读列表：0 项',
        '发现规则：0 条',
        '推荐样式：0 项',
        '备份中的外观、阅读设置、书架标记、阅读列表和发现规则才会写入。'
            '推荐开关和样式谨慎合并；本地推荐反馈、文件夹和导入快照不导出，也不会被覆盖。'
            '不兼容冲突保留本地偏好；阅读历史只写入较新的记录。',
        realPreview.refreshNotice,
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      await _tap(tester, localBackupRestoreButtonKey);
      expect(engine.restores, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(engine.restores, 0);
      expect(find.byKey(localBackupRestoreButtonKey), findsOneWidget);
    },
  );

  _androidTest(
    'dismissing preview sheet and invalid import discard the previous restore token',
    (tester) async {
      picker.result = _selection();
      await mount(tester);
      await _showPreview(tester);
      // Dismiss modal sheet -> active preview token is cleared.
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byKey(localBackupPreviewKey), findsNothing);
      picker.result = null;
      await _tap(tester, localBackupImportButtonKey);
      expect(find.byKey(localBackupPreviewKey), findsNothing);
      picker.result = _selection();
      await _showPreview(tester);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      engine.onPreview = () async =>
          throw const FormatException('synthetic-payload');
      await _tap(tester, localBackupImportButtonKey);
      expect(find.byKey(localBackupPreviewKey), findsNothing);
      expect(find.textContaining('synthetic-payload'), findsNothing);
      expect(engine.restores, 0);
    },
  );

  _androidTest(
    'explicit confirmation sends once, locks navigation during restore, then unlocks after live reload',
    (tester) async {
      picker.result = _selection();
      final gate = Completer<LocalBackupRestoreResult>();
      engine.onRestore = () => gate.future;
      await mount(tester);
      await _showPreview(tester);
      final restore = tester
          .widget<FilledButton>(find.byKey(localBackupRestoreButtonKey))
          .onPressed!;
      restore();
      restore();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(engine.restores, 0);
      final confirm = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, '已停止阅读和编辑，确认恢复'),
          )
          .onPressed!;
      confirm();
      confirm();
      await tester.pump();
      await tester.pump();
      expect(engine.restores, 1);
      expect(identical(engine.restoredPreview, realPreview), isTrue);
      expect(engine.restoreConfirmed, isTrue);
      expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isFalse);
      gate.complete(_restored);
      await tester.pumpAndSettle();
      expect(find.byKey(localBackupPreviewKey), findsNothing);
      expect(tester.widget<PopScope>(find.byType(PopScope)).canPop, isTrue);
      expect(find.textContaining(_restored.refreshNotice), findsOneWidget);
      await _reveal(tester, localBackupExportButtonKey);
      expect(
        tester
            .widget<FilledButton>(find.byKey(localBackupExportButtonKey))
            .onPressed,
        isNotNull,
      );
      await _reveal(tester, localBackupImportButtonKey);
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(localBackupImportButtonKey))
            .onPressed,
        isNotNull,
      );
    },
  );

  _androidTest(
    'late preview completion after disposal never restores or sets state',
    (tester) async {
      picker.result = _selection();
      final gate = Completer<LocalBackupPreview>();
      engine.onPreview = () => gate.future;
      await mount(tester);
      await _reveal(tester, localBackupImportButtonKey);
      await tester.tap(find.byKey(localBackupImportButtonKey));
      await tester.pump();
      expect(engine.previews, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      gate.complete(realPreview);
      await tester.pumpAndSettle();
      expect(engine.restores, 0);
      expect(tester.takeException(), isNull);
    },
  );

  _androidTest(
    'restore failure is non-sensitive and permits an explicit retry',
    (tester) async {
      picker.result = _selection();
      engine.onRestore = () async =>
          throw StateError('synthetic-storage-detail');
      await mount(tester);
      await _showPreview(tester);
      await _tap(tester, localBackupRestoreButtonKey);
      await tester.tap(find.text('已停止阅读和编辑，确认恢复'));
      await tester.pumpAndSettle();
      expect(engine.restores, 1);
      expect(find.textContaining('synthetic-storage-detail'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(find.byKey(localBackupRestoreButtonKey))
            .onPressed,
        isNotNull,
      );
    },
  );

  _androidTest(
    'small screen and 200 percent text keep preview and dialog usable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      picker.result = _selection();
      await mount(tester, largeText: true);
      await _showPreview(tester);
      expect(tester.takeException(), isNull);
      await _tap(tester, localBackupRestoreButtonKey);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        ModalRoute.of(
          tester.element(find.byType(AlertDialog)),
        )!.transitionDuration,
        Duration.zero,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(engine.restores, 0);
    },
  );
}
