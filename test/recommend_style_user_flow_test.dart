import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    values[key] = value;
  }
}

class _SpyLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _SpyLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = true;

  @override
  String sessionScopeKey = 'https://example.invalid|success|synthetic_user';

  final Map<String, FetchComicResult> pages;
  int listCalls = 0;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeOfficialFolderSource({this.pages = const <String, FetchComicResult>{}});

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    return const <FavoritesPartitionDto>[];
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    return pages['$folderId:$page'] ??
        FetchComicResult(
          comics: const <ComicSimple>[],
          currentPage: page,
          maxPage: page,
        );
  }
}

class _ClipboardSpy {
  final List<String> writes = <String>[];

  void install(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments;
          if (args is Map && args['text'] is String) {
            writes.add(args['text'] as String);
          }
        }
        return null;
      },
    );
  }

  void uninstall(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  }
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  required List<String> tags,
  int? viewedAt,
}) {
  final history = viewedAt != null
      ? ShelfHistoryRecord(
          comicId: id,
          title: title,
          cover: '',
          lastPage: 10,
          viewedAt: viewedAt,
        )
      : null;
  final download = ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: '',
    title: title,
    status: downloads.downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 20,
    pageDown: 20,
    deleting: false,
    coverPath: '',
    tags: tags,
  );
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker.empty,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

RecommendLocalDataset _buildSampleDataset() {
  return buildRecommendLocalDataset(<ShelfItem>[
    _makeShelfItem(
      id: 101,
      title: '本地纯爱测试本',
      tags: const <String>['纯爱', '校园'],
      viewedAt: 1700000100000,
    ),
    _makeShelfItem(id: 102, title: '本地奇幻测试本', tags: const <String>['奇幻', '冒险']),
    _makeShelfItem(id: 103, title: '本地日常测试本', tags: const <String>['日常']),
  ]);
}

TagRecommendController _controller({
  required _MemoryRecommendKv kv,
  required RecommendLocalDataset dataset,
  RecommendLocalDataSource? localDataSource,
  OfficialFolderSource? folderSource,
  required int nowMs,
}) {
  return TagRecommendController(
    store: RecommendStore(kv: kv, nowMs: () => nowMs),
    localDataSource: localDataSource ?? _SpyLocalDataSource(dataset),
    folderSource: folderSource ?? _FakeOfficialFolderSource(),
    now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
  );
}

Finder _recommendScrollable() => find
    .descendant(
      of: find.byKey(recommendRankedListKey),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _openManageSheet(WidgetTester tester) async {
  if (find.byKey(recommendEnableSwitchKey).evaluate().isNotEmpty) {
    return;
  }
  final button = find.byKey(recommendManageSheetButtonKey);
  await _reveal(tester, button, delta: -200);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _closeManageSheet(WidgetTester tester) async {
  final switchFinder = find.byKey(recommendEnableSwitchKey);
  if (switchFinder.evaluate().isEmpty) {
    return;
  }
  Navigator.of(tester.element(switchFinder)).pop();
  await tester.pumpAndSettle();
}

Future<void> _reveal(
  WidgetTester tester,
  Finder target, {
  double delta = 200,
}) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      delta,
      scrollable: _recommendScrollable(),
    );
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

Future<void> _revealInSheet(WidgetTester tester, Finder target) async {
  await _openManageSheet(tester);
  final sheetScrollable = find.byType(Scrollable).last;
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 200, scrollable: sheetScrollable);
  }
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

Future<void> _selectStyle(WidgetTester tester, String styleId) async {
  final dropdown = find.byKey(recommendStyleDropdownKey);
  await _reveal(tester, dropdown, delta: -200);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  // The same keyed DropdownMenuItem is also built inside the closed button's
  // IndexedStack, which is not hit-testable. The open menu's copy is the last
  // one in the overlay tree. The DropdownMenuItem layout widget itself is not
  // a hit target, so tap its hit-testable Text descendant (inside the menu
  // item's InkWell) instead.
  final option = find.byKey(Key('RECOMMEND_STYLE_OPTION_$styleId')).last;
  expect(option, findsOneWidget);
  final optionText = find
      .descendant(of: option, matching: find.byType(Text))
      .hitTestable();
  expect(optionText, findsOneWidget);
  await tester.tap(optionText);
  await tester.pumpAndSettle();
}

void _expectTextScale(WidgetTester tester, Finder target, double scale) {
  final context = tester.element(target);
  expect(
    MediaQuery.textScalerOf(context).scale(14),
    closeTo(14 * scale, 0.001),
  );
}

void _expectVisibleStyle(WidgetTester tester, String styleName) {
  final picker = find.byKey(recommendStylePickerKey);
  expect(picker, findsOneWidget);
  expect(
    find.descendant(of: picker, matching: find.text(styleName)),
    findsWidgets,
  );
}

void _expectFolderSnapshot(WidgetTester tester, String folderName) {
  final card = find.byKey(recommendFolderSnapshotCardKey);
  expect(card, findsOneWidget);
  expect(
    find.descendant(of: card, matching: find.text('部分分析')),
    findsOneWidget,
  );
  expect(
    find.descendant(of: card, matching: find.text('$folderName · 第 1/1 页')),
    findsOneWidget,
  );
  expect(
    find.descendant(of: card, matching: find.text('已分析 1 本 · 缺标签 0 本')),
    findsOneWidget,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    resetContentConvertForTest();
  });

  tearDown(() {
    resetContentConvertForTest();
    HttpOverrides.global = previousHttpOverrides;
  });

  testWidgets(
    'enable, create/select named styles with per-style feedback and folder, rename, delete confirm and default restore',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final localSpy = _SpyLocalDataSource(_buildSampleDataset());
      final folderFake = _FakeOfficialFolderSource(
        pages: const <String, FetchComicResult>{
          '42:1': FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 101, cover: '', title: '本地纯爱测试本', favouriteId: 1),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
          '43:1': FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 102, cover: '', title: '本地奇幻测试本', favouriteId: 2),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        },
      );
      final dataset = _buildSampleDataset();
      final controller = _controller(
        kv: kv,
        dataset: dataset,
        localDataSource: localSpy,
        folderSource: folderFake,
        nowMs: 1700000500000,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: RecommendScreen(controllerForTest: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(recommendOptInCardKey), findsOneWidget);
      expect(find.byKey(recommendStylePickerKey), findsNothing);
      expect(kv.writeCalls, 0);
      expect(localSpy.loadCalls, 0);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, isEmpty);

      await tester.tap(find.byKey(recommendOptInEnableButtonKey));
      await tester.pumpAndSettle();
      expect(controller.isEnabled, isTrue);
      expect(find.byKey(recommendStylePickerKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(recommendStylePickerKey),
          matching: find.text('综合'),
        ),
        findsWidgets,
      );
      expect(find.byKey(recommendStyleRenameButtonKey), findsNothing);
      expect(find.byKey(recommendStyleDeleteButtonKey), findsNothing);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, isEmpty);

      await controller.captureOfficialFolderBatch(
        folderId: 42,
        folderName: '默认目录',
        startPage: 1,
        appendToExisting: false,
        maxPages: 1,
      );
      await tester.pumpAndSettle();
      expect(folderFake.fetchCalls, equals(const <(int, int)>[(42, 1)]));
      await _openManageSheet(tester);
      _expectFolderSnapshot(tester, '默认目录');
      await _closeManageSheet(tester);

      final like101 = find.byKey(const Key('RECOMMEND_LIKE_101'));
      await _reveal(tester, like101, delta: 200);
      await tester.tap(like101);
      await tester.pumpAndSettle();
      expect(controller.activeVoteFor(101), TagFeedbackVote.like);
      expect(controller.storedState.feedback[101]?.vote, TagFeedbackVote.like);
      expect(
        find.descendant(
          of: find.byKey(const Key('RECOMMEND_ITEM_101')),
          matching: find.text('已喜欢'),
        ),
        findsOneWidget,
      );

      final createButton = find.byKey(recommendStyleCreateButtonKey);
      await _revealInSheet(tester, createButton);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsOneWidget);

      final writesBeforeInvalidCreate = kv.writeCalls;
      await tester.enterText(find.byKey(recommendStyleNameFieldKey), '综合');
      await tester.tap(find.byKey(recommendStyleNameConfirmKey));
      await tester.pumpAndSettle();
      expect(find.text('风格名称已存在'), findsOneWidget);
      expect(controller.styleNames.length, 1);
      expect(kv.writeCalls, writesBeforeInvalidCreate);

      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsNothing);
      expect(controller.styleNames.length, 1);
      expect(kv.writeCalls, writesBeforeInvalidCreate);

      await _revealInSheet(tester, createButton);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(recommendStyleNameFieldKey), ' 奇幻 ');
      await tester.tap(find.byKey(recommendStyleNameConfirmKey));
      await tester.pumpAndSettle();

      final styleId = controller.activeStyleId;
      expect(styleId, isNot('default'));
      expect(controller.styleNames[styleId], '奇幻');
      expect(controller.activeStyleName, '奇幻');
      _expectVisibleStyle(tester, '奇幻');
      await _openManageSheet(tester);
      expect(find.byKey(recommendStyleRenameButtonKey), findsOneWidget);
      expect(find.byKey(recommendStyleDeleteButtonKey), findsOneWidget);
      expect(controller.storedState.feedback, isEmpty);
      expect(controller.storedState.folderSnapshot, isNull);
      expect(find.textContaining('默认目录'), findsNothing);

      await controller.captureOfficialFolderBatch(
        folderId: 43,
        folderName: '奇幻目录',
        startPage: 1,
        appendToExisting: false,
        maxPages: 1,
      );
      await tester.pumpAndSettle();
      _expectFolderSnapshot(tester, '奇幻目录');
      await _closeManageSheet(tester);

      final dislike102 = find.byKey(const Key('RECOMMEND_DISLIKE_102'));
      await _reveal(tester, dislike102, delta: 200);
      await tester.tap(dislike102);
      await tester.pumpAndSettle();
      expect(controller.activeVoteFor(102), TagFeedbackVote.dislike);
      expect(controller.activeVoteFor(101), isNull);
      expect(controller.storedState.feedback.keys.toList(), equals(<int>[102]));
      expect(
        find.descendant(
          of: find.byKey(const Key('RECOMMEND_ITEM_102')),
          matching: find.text('已不喜欢'),
        ),
        findsOneWidget,
      );

      await _selectStyle(tester, 'default');
      expect(controller.activeStyleId, 'default');
      expect(controller.activeStyleName, '综合');
      expect(controller.activeVoteFor(101), TagFeedbackVote.like);
      expect(controller.activeVoteFor(102), isNull);
      _expectVisibleStyle(tester, '综合');
      await _openManageSheet(tester);
      _expectFolderSnapshot(tester, '默认目录');
      expect(find.text('奇幻目录 · 第 1/1 页'), findsNothing);
      await _closeManageSheet(tester);

      await _reveal(
        tester,
        find.byKey(const Key('RECOMMEND_LIKE_101')),
        delta: 200,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('RECOMMEND_ITEM_101')),
          matching: find.text('已喜欢'),
        ),
        findsOneWidget,
      );

      await _selectStyle(tester, styleId);
      expect(controller.activeStyleId, styleId);
      expect(controller.activeStyleName, '奇幻');
      expect(controller.activeVoteFor(102), TagFeedbackVote.dislike);
      expect(controller.activeVoteFor(101), isNull);
      _expectVisibleStyle(tester, '奇幻');
      await _openManageSheet(tester);
      _expectFolderSnapshot(tester, '奇幻目录');
      expect(find.text('默认目录 · 第 1/1 页'), findsNothing);

      final renameButton = find.byKey(recommendStyleRenameButtonKey);
      await _revealInSheet(tester, renameButton);
      await tester.tap(renameButton);
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsOneWidget);

      final writesBeforeRenameError = kv.writeCalls;
      await tester.enterText(find.byKey(recommendStyleNameFieldKey), '综合');
      await tester.tap(find.byKey(recommendStyleNameConfirmKey));
      await tester.pumpAndSettle();
      expect(find.text('风格名称已存在'), findsOneWidget);
      expect(controller.styleNames[styleId], '奇幻');
      expect(kv.writeCalls, writesBeforeRenameError);

      await tester.enterText(find.byKey(recommendStyleNameFieldKey), ' 新奇幻 ');
      await tester.tap(find.byKey(recommendStyleNameConfirmKey));
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsNothing);
      expect(controller.activeStyleId, styleId);
      expect(controller.styleNames[styleId], '新奇幻');
      expect(controller.activeStyleName, '新奇幻');
      _expectVisibleStyle(tester, '新奇幻');
      await _openManageSheet(tester);
      _expectFolderSnapshot(tester, '奇幻目录');
      expect(controller.activeVoteFor(102), TagFeedbackVote.dislike);

      final deleteButton = find.byKey(recommendStyleDeleteButtonKey);
      await _revealInSheet(tester, deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「新奇幻」？'), findsOneWidget);

      final writesBeforeDeleteCancel = kv.writeCalls;
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「新奇幻」？'), findsNothing);
      expect(controller.styleNames.containsKey(styleId), isTrue);
      expect(controller.activeStyleId, styleId);
      expect(kv.writeCalls, writesBeforeDeleteCancel);

      await _revealInSheet(tester, deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(recommendStyleDeleteConfirmKey));
      await tester.pumpAndSettle();
      expect(controller.activeStyleId, 'default');
      expect(controller.activeStyleName, '综合');
      expect(controller.styleNames.keys.toList(), equals(<String>['default']));
      expect(controller.storedState.feedback.keys.toList(), equals(<int>[101]));
      expect(controller.storedState.feedback[102], isNull);
      expect(controller.activeVoteFor(101), TagFeedbackVote.like);
      _expectVisibleStyle(tester, '综合');
      await _openManageSheet(tester);
      expect(find.byKey(recommendStyleRenameButtonKey), findsNothing);
      expect(find.byKey(recommendStyleDeleteButtonKey), findsNothing);
      _expectFolderSnapshot(tester, '默认目录');
      await _closeManageSheet(tester);
    },
  );

  testWidgets(
    'copy is disabled for empty results and enabled only when ranked items exist',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final controller = _controller(
        kv: kv,
        dataset: RecommendLocalDataset.empty,
        nowMs: 1700000510000,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: RecommendScreen(controllerForTest: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(recommendShareCopyButtonKey), findsNothing);

      await tester.tap(find.byKey(recommendOptInEnableButtonKey));
      await tester.pumpAndSettle();
      expect(controller.isEnabled, isTrue);
      expect(controller.snapshot.rankedItems, isEmpty);
      await _reveal(tester, find.byKey(recommendEmptyListKey), delta: 200);
      expect(find.byKey(recommendEmptyListKey), findsOneWidget);

      final copyButton = find.byKey(recommendShareCopyButtonKey);
      await _revealInSheet(tester, copyButton);
      expect(tester.widget<TextButton>(copyButton).onPressed, isNull);

      final writesBefore = kv.writeCalls;
      final createButton = find.byKey(recommendStyleCreateButtonKey);
      await _revealInSheet(tester, createButton);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsNothing);
      await _revealInSheet(tester, copyButton);
      expect(tester.widget<TextButton>(copyButton).onPressed, isNull);
      expect(kv.writeCalls, writesBefore);
    },
  );

  testWidgets(
    'mere viewing, dropdown dismissal, canceled dialogs and copy write nothing; copy sends current ranked payload',
    (tester) async {
      final kv = _MemoryRecommendKv();
      final folderFake = _FakeOfficialFolderSource(
        pages: const <String, FetchComicResult>{
          '43:1': FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 102, cover: '', title: '本地奇幻测试本', favouriteId: 2),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        },
      );
      final controller = _controller(
        kv: kv,
        dataset: _buildSampleDataset(),
        folderSource: folderFake,
        nowMs: 1700000520000,
      );
      await controller.setEnabled(true);
      await controller.createStyle('预览');
      final styleId = controller.activeStyleId;
      await controller.setFeedback(
        workId: 102,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['奇幻'],
      );
      await controller.captureOfficialFolderBatch(
        folderId: 43,
        folderName: '预览目录',
        startPage: 1,
        appendToExisting: false,
        maxPages: 1,
      );

      final writesBefore = kv.writeCalls;
      final fetchesBefore = folderFake.fetchCalls.length;
      expect(writesBefore, greaterThan(0));

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: RecommendScreen(controllerForTest: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(kv.writeCalls, writesBefore);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, hasLength(fetchesBefore));
      expect(controller.activeStyleId, styleId);

      final dropdown = find.byKey(recommendStyleDropdownKey);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      expect(find.byKey(Key('RECOMMEND_STYLE_OPTION_$styleId')), findsWidgets);
      await tester.tapAt(const Offset(790, 590));
      await tester.pumpAndSettle();
      expect(controller.activeStyleId, styleId);
      expect(kv.writeCalls, writesBefore);

      final createButton = find.byKey(recommendStyleCreateButtonKey);
      await _revealInSheet(tester, createButton);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsNothing);
      expect(kv.writeCalls, writesBefore);

      final renameButton = find.byKey(recommendStyleRenameButtonKey);
      await _revealInSheet(tester, renameButton);
      await tester.tap(renameButton);
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsNothing);
      expect(kv.writeCalls, writesBefore);

      final deleteButton = find.byKey(recommendStyleDeleteButtonKey);
      await _revealInSheet(tester, deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「预览」？'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「预览」？'), findsNothing);
      expect(controller.styleNames.containsKey(styleId), isTrue);
      expect(controller.activeStyleId, styleId);
      expect(kv.writeCalls, writesBefore);

      final copyFinder = find.byKey(recommendShareCopyButtonKey);
      await _revealInSheet(tester, copyFinder);
      expect(tester.widget<TextButton>(copyFinder).onPressed, isNotNull);
      final clipboard = _ClipboardSpy()..install(tester);
      addTearDown(() => clipboard.uninstall(tester));
      await tester.tap(copyFinder);
      await tester.pumpAndSettle();

      expect(clipboard.writes, hasLength(1));
      final decoded = decodeReadingList(clipboard.writes.single);
      final ranked = controller.snapshot.rankedItems;
      expect(ranked, isNotEmpty);
      expect(
        decoded.map((work) => work.id).toList(),
        ranked.map((entry) => entry.workId).toList(),
      );
      expect(
        decoded.map((work) => work.title).toList(),
        ranked.map((entry) => entry.localWork.displayTitle).toList(),
      );
      expect(find.text('已复制到剪贴板'), findsOneWidget);
      expect(kv.writeCalls, writesBefore);
      expect(folderFake.listCalls, 0);
      expect(folderFake.fetchCalls, hasLength(fetchesBefore));
    },
  );

  testWidgets(
    '320dp narrow screen at 2.0x text renders style controls, dialogs and share copy without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final kv = _MemoryRecommendKv();
      final folderFake = _FakeOfficialFolderSource(
        pages: const <String, FetchComicResult>{
          '43:1': FetchComicResult(
            comics: <ComicSimple>[
              ComicSimple(id: 102, cover: '', title: '本地奇幻测试本', favouriteId: 2),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        },
      );
      final controller = _controller(
        kv: kv,
        dataset: _buildSampleDataset(),
        folderSource: folderFake,
        nowMs: 1700000530000,
      );
      await controller.setEnabled(true);
      await controller.createStyle('窄屏风格');
      await controller.setFeedback(
        workId: 102,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['奇幻'],
      );
      await controller.captureOfficialFolderBatch(
        folderId: 43,
        folderName: '窄屏目录',
        startPage: 1,
        appendToExisting: false,
        maxPages: 1,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          // Inject above the Navigator so showDialog and screen routes both
          // inherit the 2.0x text scaler.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: RecommendScreen(controllerForTest: controller),
        ),
      );
      await tester.pumpAndSettle();
      _expectTextScale(tester, find.byKey(recommendStylePickerKey), 2.0);
      expect(tester.takeException(), isNull);
      expect(find.byKey(recommendStylePickerKey), findsOneWidget);
      await _openManageSheet(tester);
      expect(find.byKey(recommendStyleRenameButtonKey), findsOneWidget);
      expect(find.byKey(recommendStyleDeleteButtonKey), findsOneWidget);

      final createButton = find.byKey(recommendStyleCreateButtonKey);
      await _revealInSheet(tester, createButton);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsOneWidget);
      _expectTextScale(tester, find.byKey(recommendStyleNameFieldKey), 2.0);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(recommendStyleNameConfirmKey));
      await tester.pumpAndSettle();
      expect(find.text('风格名称不能为空'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('新建风格'), findsNothing);
      expect(tester.takeException(), isNull);

      final renameButton = find.byKey(recommendStyleRenameButtonKey);
      await _revealInSheet(tester, renameButton);
      await tester.tap(renameButton);
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsOneWidget);
      _expectTextScale(tester, find.byKey(recommendStyleNameFieldKey), 2.0);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('重命名风格'), findsNothing);
      expect(tester.takeException(), isNull);

      final deleteButton = find.byKey(recommendStyleDeleteButtonKey);
      await _revealInSheet(tester, deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「窄屏风格」？'), findsOneWidget);
      expect(find.byKey(recommendStyleDeleteConfirmKey), findsOneWidget);
      _expectTextScale(tester, find.byKey(recommendStyleDeleteConfirmKey), 2.0);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      expect(find.text('删除风格「窄屏风格」？'), findsNothing);
      expect(tester.takeException(), isNull);

      final copyFinder = find.byKey(recommendShareCopyButtonKey);
      await _revealInSheet(tester, copyFinder);
      expect(tester.widget<TextButton>(copyFinder).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
      final clipboard = _ClipboardSpy()..install(tester);
      addTearDown(() => clipboard.uninstall(tester));
      await tester.tap(copyFinder);
      await tester.pumpAndSettle();
      expect(clipboard.writes, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}
