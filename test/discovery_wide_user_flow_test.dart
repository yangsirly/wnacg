import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';

const List<String> _wideTags = <String>[
  'WideA',
  'WideB',
  'WideC',
  'WideD',
  'WideE',
  'WideF',
];

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _PlatformClipboard {
  String? text;
  final List<String> writes = <String>[];
  int reads = 0;

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          final args = call.arguments as Map<Object?, Object?>;
          final value = args['text'];
          if (value is! String) {
            throw PlatformException(code: 'CLIPBOARD_BAD_ARGS');
          }
          writes.add(value);
          text = value;
          return null;
        case 'Clipboard.getData':
          reads++;
          final current = text;
          return current == null ? null : <String, dynamic>{'text': current};
        case 'Clipboard.hasStrings':
          return <String, dynamic>{'value': text != null};
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _LocalSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  _LocalSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return dataset;
  }
}

class _DummyOfficialFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'offline|none|';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: page,
      );
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  required List<String> tags,
}) {
  final history = ShelfHistoryRecord(
    comicId: id,
    title: title,
    cover: '',
    lastPage: 10,
    viewedAt: DateTime(2026, 12, 15, 12).millisecondsSinceEpoch,
  );
  final marker = ShelfMarker(tags: tags, updatedAt: 1000);
  final cls = classifyShelfSignals(history: history, download: null);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: null,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

RecommendLocalWork _makeLocalWork({
  required int id,
  required String title,
  required List<String> tags,
}) {
  return RecommendLocalWork(
    workId: id,
    shelfItem: _makeShelfItem(id: id, title: title, tags: tags),
    tags: tags,
  );
}

ComicSimple _comic(int id, String title) {
  return ComicSimple(id: id, cover: '', title: title, favouriteId: 0);
}

Future<TagRecommendController> _buildController({
  required List<String> importedOrdered,
  List<String> importedExcluded = const <String>[],
  List<RecommendLocalWork> localWorks = const <RecommendLocalWork>[],
  Map<int, ({TagFeedbackVote vote, List<String> tags})> feedback =
      const <int, ({TagFeedbackVote vote, List<String> tags})>{},
}) async {
  final fixedTime = DateTime(2026, 12, 16, 12);
  final store = RecommendStore(
    kv: _MemoryRecommendKv(),
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final controller = TagRecommendController(
    store: store,
    localDataSource: _LocalSource(
      RecommendLocalDataset(
        taggedWorks: localWorks,
        untaggedLocalCount: 0,
        taggedHistoryCount: localWorks.length,
        untaggedHistoryCount: 0,
      ),
    ),
    folderSource: _DummyOfficialFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  if (importedOrdered.isNotEmpty || importedExcluded.isNotEmpty) {
    await controller.applyImportedTags(
      orderedTags: importedOrdered,
      excludedTags: importedExcluded,
    );
  }
  for (final entry in feedback.entries) {
    await controller.setFeedback(
      workId: entry.key,
      vote: entry.value.vote,
      tags: entry.value.tags,
    );
  }
  return controller;
}

Widget _wrapScreen(Widget screen) => MaterialApp(home: screen);

void _useCompactPhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _useTallSurface(WidgetTester tester, {Size size = const Size(420, 3000)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

List<int> _renderedItemIds(WidgetTester tester) {
  const prefix = 'RECOMMEND_DISCOVERY_ITEM_';
  final entries = <(int, double)>[];
  for (final element in _discoveryItems.evaluate()) {
    final key = element.widget.key;
    if (key is! ValueKey<String> || !key.value.startsWith(prefix)) {
      continue;
    }
    final id = int.tryParse(key.value.substring(prefix.length));
    if (id == null) {
      continue;
    }
    final finder = find.byKey(discoveryItemKey(id));
    entries.add((id, tester.getTopLeft(finder).dy));
  }
  entries.sort((a, b) {
    final byY = a.$2.compareTo(b.$2);
    return byY != 0 ? byY : a.$1.compareTo(b.$1);
  });
  return <int>[for (final entry in entries) entry.$1];
}

void _expectReadingListPayload(
  String payload, {
  required List<int> orderedIds,
  required Map<int, String> titlesById,
  Iterable<String> forbiddenMetadata = const <String>[],
}) {
  const prefix = 'WNACG1:';
  expect(payload.startsWith(prefix), isTrue);
  expect(payload.trim(), payload);
  expect(payload, isNot(contains('\n')));
  final body = payload.substring(prefix.length);
  final rawJson = utf8.decode(base64Url.decode(body));
  for (final token in <String>[
    'style',
    'score',
    'tag',
    'listedDate',
    'private',
    ...forbiddenMetadata,
  ]) {
    expect(rawJson, isNot(contains(token)));
  }
  final raw = jsonDecode(rawJson);
  expect(raw, isA<List<dynamic>>());
  final entries = raw as List<dynamic>;
  for (final entry in entries) {
    expect(entry, isA<List<dynamic>>());
    final pair = entry as List<dynamic>;
    expect(pair.length, 2);
    expect(pair[0], isA<int>());
    expect(pair[1], isA<String>());
  }
  expect(raw, <List<Object>>[
    for (final id in orderedIds) <Object>[id, titlesById[id]!],
  ]);
  final works = decodeReadingList(payload);
  expect(works.map((work) => work.id).toList(), orderedIds);
  expect(works.map((work) => work.title).toList(), <String>[
    for (final id in orderedIds) titlesById[id]!,
  ]);
}

List<ComicSimple> _syntheticComics(
  String tag,
  int page,
  List<String> knownTags, {
  List<int> leakIds = const <int>[],
}) {
  final index = knownTags.indexOf(tag);
  final slot = index >= 0 ? index : 90;
  return <ComicSimple>[
    for (var i = 0; i < 8; i++)
      _comic(100000 + slot * 1000 + page * 100 + i, 'Synthetic $tag $page $i'),
    for (final id in leakIds) _comic(id, 'Known $id'),
  ];
}

List<ComicSimple> _datedSyntheticComics(
  String tag,
  int page,
  List<String> knownTags, {
  List<int> leakIds = const <int>[],
  Map<int, String>? titlesOut,
  Map<int, DateTime?>? datesOut,
}) {
  final index = knownTags.indexOf(tag);
  final slot = index >= 0 ? index : 90;
  final listedDate = page <= 1
      ? DateTime.utc(2026, 11, 4)
      : DateTime.utc(2012, 7, 15);
  final comics = <ComicSimple>[
    for (var i = 0; i < 8; i++)
      ComicSimple(
        id: 100000 + slot * 1000 + page * 100 + i,
        cover: '',
        title: 'Work $slot-$page-$i',
        favouriteId: 0,
        listedDate: listedDate,
      ),
    for (final id in leakIds)
      ComicSimple(
        id: id,
        cover: '',
        title: 'Known $id',
        favouriteId: 0,
        listedDate: listedDate,
      ),
  ];
  for (final comic in comics) {
    titlesOut?[comic.id] = comic.title;
    datesOut?[comic.id] = listedDate;
  }
  return comics;
}

final Finder _discoveryItems = find.byWidgetPredicate((Widget widget) {
  final key = widget.key;
  return key is ValueKey<String> &&
      key.value.startsWith('RECOMMEND_DISCOVERY_ITEM_');
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  setUp(() {
    host_config.host = host_config.defaultSiteHost;
  });

  testWidgets(
    'wide discovery fetches only on explicit clicks, filters known works, and diversifies labels',
    (tester) async {
      _useCompactPhoneSurface(tester);
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(
            id: 501,
            title: 'Known Local',
            tags: const <String>['WideA'],
          ),
        ],
        feedback: const <int, ({TagFeedbackVote vote, List<String> tags})>{
          502: (vote: TagFeedbackVote.dislike, tags: <String>['WideB']),
        },
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: _syntheticComics(
                  tag,
                  page,
                  _wideTags,
                  leakIds: const <int>[501, 502],
                ),
                currentPage: page,
                maxPage: 3,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.byKey(wideDiscoveryControlCardKey), findsOneWidget);

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      expect(find.byKey(wideDiscoveryControlCardKey), findsOneWidget);
      expect(calls, isEmpty);

      await tester.tap(find.byKey(wideDiscoveryPoolToggleKey));
      await tester.pump();
      expect(find.byKey(wideDiscoveryPoolListKey), findsOneWidget);
      expect(
        find.byKey(wideDiscoveryTagSteeringChipKey('Banned')),
        findsNothing,
      );
      expect(
        find.byKey(wideDiscoveryTagSteeringChipKey('WideA')),
        findsOneWidget,
      );
      expect(calls, isEmpty);

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, isNotEmpty);
      expect(calls.length, 3);
      expect(calls.map((call) => call.$1).toSet().length, 3);
      expect(calls.every((call) => call.$2 == 1), isTrue);
      expect(calls.every((call) => _wideTags.contains(call.$1)), isTrue);
      expect(calls.any((call) => call.$1 == 'Banned'), isFalse);
      expect(find.byKey(wideDiscoveryResultsHeaderKey), findsOneWidget);
      expect(_discoveryItems, findsWidgets);
      expect(find.byKey(discoveryItemKey(501)), findsNothing);
      expect(find.byKey(discoveryItemKey(502)), findsNothing);

      final beforeNext = calls.length;
      await tester.ensureVisible(find.byKey(wideDiscoveryNextButtonKey));
      await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
      await tester.pumpAndSettle();

      final batchCalls = calls.length - beforeNext;
      expect(batchCalls, inInclusiveRange(1, 3));
      expect(calls.any((call) => call.$2 > 1), isTrue);
      expect(calls.every((call) => _wideTags.contains(call.$1)), isTrue);
      final loadedTags = calls.map((call) => call.$1).toSet();
      expect(loadedTags.length, greaterThan(3));
      final requestKeys = calls.map((call) => '${call.$1}:${call.$2}').toList();
      expect(requestKeys.toSet().length, requestKeys.length);
      expect(find.byKey(wideDiscoveryResultsHeaderKey), findsOneWidget);
      expect(find.byKey(wideDiscoveryDeeperNoticeKey), findsOneWidget);
    },
  );

  testWidgets(
    'wide discovery discards stale in-flight response after profile change without auto refetch',
    (tester) async {
      _useCompactPhoneSurface(tester);
      const newTags = <String>['NewA', 'NewB', 'NewC', 'NewD'];
      final allTags = <String>[..._wideTags, ...newTags];
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      final pending = Completer<FetchComicResult>();
      final calls = <(String, int)>[];
      var holdFirst = true;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) {
              calls.add((tag, page));
              if (holdFirst) {
                holdFirst = false;
                return pending.future;
              }
              return Future<FetchComicResult>.value(
                FetchComicResult(
                  comics: _syntheticComics(tag, page, allTags),
                  currentPage: page,
                  maxPage: 2,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pump();
      expect(calls, isEmpty);

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pump();
      expect(calls.length, 1);

      await controller.applyImportedTags(
        orderedTags: newTags,
        excludedTags: const <String>['Banned'],
      );
      await tester.pump();
      expect(calls.length, 1);
      expect(find.byKey(wideDiscoveryNoticeBannerKey), findsOneWidget);

      pending.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(990001, 'Stale Profile Result')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(990001)), findsNothing);
      expect(calls.length, 1);

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls.length, greaterThan(1));
      final reloadedCalls = calls.skip(1).toList();
      expect(reloadedCalls.every((call) => newTags.contains(call.$1)), isTrue);
      expect(find.byKey(discoveryItemKey(990001)), findsNothing);
      expect(find.byKey(wideDiscoveryResultsHeaderKey), findsOneWidget);
      expect(_discoveryItems, findsWidgets);
    },
  );

  testWidgets(
    'wide discovery discards stale in-flight response after style switch without auto refetch',
    (tester) async {
      _useCompactPhoneSurface(tester);
      const altTags = <String>['AltA', 'AltB', 'AltC', 'AltD'];
      final allTags = <String>[..._wideTags, ...altTags];
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      final defaultStyleId = controller.activeStyleId;
      await controller.createStyle('Alt');
      final altStyleId = controller.activeStyleId;
      expect(altStyleId, isNot(defaultStyleId));
      await controller.applyImportedTags(
        orderedTags: altTags,
        excludedTags: const <String>[],
      );
      await controller.switchStyle(defaultStyleId);
      expect(controller.activeStyleId, defaultStyleId);

      final pending = Completer<FetchComicResult>();
      final calls = <(String, int)>[];
      var holdFirst = true;

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) {
              calls.add((tag, page));
              if (holdFirst) {
                holdFirst = false;
                return pending.future;
              }
              return Future<FetchComicResult>.value(
                FetchComicResult(
                  comics: _syntheticComics(tag, page, allTags),
                  currentPage: page,
                  maxPage: 2,
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pump();
      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pump();
      expect(calls.length, 1);

      await controller.switchStyle(altStyleId);
      await tester.pump();
      expect(controller.activeStyleId, altStyleId);
      expect(calls.length, 1);
      expect(find.byKey(wideDiscoveryControlCardKey), findsOneWidget);

      pending.complete(
        FetchComicResult(
          comics: <ComicSimple>[_comic(990002, 'Stale Style Result')],
          currentPage: 1,
          maxPage: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryItemKey(990002)), findsNothing);
      expect(calls.length, 1);

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls.length, greaterThan(1));
      final reloadedCalls = calls.skip(1).toList();
      expect(reloadedCalls.every((call) => altTags.contains(call.$1)), isTrue);
      expect(find.byKey(discoveryItemKey(990002)), findsNothing);
      expect(find.byKey(wideDiscoveryResultsHeaderKey), findsOneWidget);
      expect(_discoveryItems, findsWidgets);
    },
  );

  testWidgets(
    'manual discovery copies exact ordered id/title payload on explicit tap '
    'without reads or extra requests, and clears stale copy state',
    (tester) async {
      _useTallSurface(tester);
      final clipboard = _PlatformClipboard()..install();
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      final calls = <(String, int)>[];
      final titlesById = <int, String>{};

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              final slot = _wideTags.indexOf(tag);
              final id = 700 + slot;
              final title = 'Work M $slot';
              titlesById[id] = title;
              return FetchComicResult(
                comics: <ComicSimple>[
                  ComicSimple(id: id, cover: '', title: title, favouriteId: 0),
                ],
                currentPage: page,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);
      expect(find.byKey(discoveryShareCopyButtonKey), findsNothing);
      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoverySearchButtonKey), findsOneWidget);

      await tester.ensureVisible(find.byKey(discoverySearchButtonKey));
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, hasLength(3));
      expect(calls.every((call) => call.$2 == 1), isTrue);
      expect(find.byKey(discoveryShareCopyButtonKey), findsOneWidget);
      expect(_discoveryItems, findsNWidgets(3));
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      final copyButton = tester.widget<TextButton>(
        find.byKey(discoveryShareCopyButtonKey),
      );
      expect(copyButton.onPressed, isNotNull);
      final callsBeforeCopy = calls.length;

      await tester.ensureVisible(find.byKey(discoveryShareCopyButtonKey));
      await tester.tap(find.byKey(discoveryShareCopyButtonKey));
      await tester.pumpAndSettle();

      expect(clipboard.writes, hasLength(1));
      expect(clipboard.reads, 0);
      expect(calls, hasLength(callsBeforeCopy));
      expect(find.text('已复制到剪贴板'), findsOneWidget);
      final visualIds = _renderedItemIds(tester);
      expect(visualIds, hasLength(3));
      expect(visualIds.toSet(), hasLength(3));
      _expectReadingListPayload(
        clipboard.writes.single,
        orderedIds: visualIds,
        titlesById: titlesById,
        forbiddenMetadata: <String>[..._wideTags, '综合'],
      );

      await controller.applyImportedTags(
        orderedTags: _wideTags,
        excludedTags: const <String>['Banned', 'NewExcluded'],
      );
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryShareCopyButtonKey), findsNothing);
      expect(_discoveryItems, findsNothing);
      expect(find.byKey(discoveryNoticeBannerKey), findsOneWidget);
      expect(clipboard.writes, hasLength(1));
      expect(clipboard.reads, 0);
      expect(calls, hasLength(callsBeforeCopy));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide discovery shows older listed dates and copies exact ordered '
    'id/title payload on explicit tap without reads or extra requests',
    (tester) async {
      _useTallSurface(tester, size: const Size(800, 5000));
      final clipboard = _PlatformClipboard()..install();
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
        localWorks: <RecommendLocalWork>[
          _makeLocalWork(
            id: 501,
            title: 'Known Local',
            tags: const <String>['WideA'],
          ),
        ],
        feedback: const <int, ({TagFeedbackVote vote, List<String> tags})>{
          502: (vote: TagFeedbackVote.dislike, tags: <String>['WideB']),
        },
      );
      await controller.createStyle('PrivateStyle');
      await controller.applyImportedTags(
        orderedTags: _wideTags,
        excludedTags: const <String>['Banned'],
      );
      expect(controller.activeVoteFor(502), isNull);
      await controller.setFeedback(
        workId: 502,
        vote: TagFeedbackVote.dislike,
        tags: const <String>['WideB'],
      );
      expect(controller.activeVoteFor(502), TagFeedbackVote.dislike);
      final styleId = controller.activeStyleId;
      expect(styleId, isNotEmpty);

      final calls = <(String, int)>[];
      final titlesById = <int, String>{};
      final datesById = <int, DateTime?>{};
      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: _datedSyntheticComics(
                  tag,
                  page,
                  _wideTags,
                  leakIds: const <int>[501, 502],
                  titlesOut: titlesById,
                  datesOut: datesById,
                ),
                currentPage: page,
                maxPage: 3,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);
      expect(find.byKey(wideDiscoveryShareCopyButtonKey), findsNothing);

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, isNotEmpty);
      expect(calls.length, 3);
      expect(calls.map((call) => call.$1).toSet().length, 3);
      expect(calls.every((call) => call.$2 == 1), isTrue);
      expect(find.byKey(wideDiscoveryResultsHeaderKey), findsOneWidget);
      expect(find.byKey(wideDiscoveryShareCopyButtonKey), findsOneWidget);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);

      // Second explicit click fetches deeper pages with older listed dates.
      await tester.ensureVisible(find.byKey(wideDiscoveryNextButtonKey));
      await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
      await tester.pumpAndSettle();
      expect(calls.any((call) => call.$2 > 1), isTrue);
      expect(find.byKey(wideDiscoveryDeeperNoticeKey), findsOneWidget);

      final visualIds = _renderedItemIds(tester);
      expect(visualIds, isNotEmpty);
      expect(visualIds.toSet().length, visualIds.length);
      expect(visualIds.contains(501), isFalse);
      expect(visualIds.contains(502), isFalse);

      final olderIds = visualIds
          .where((id) => datesById[id] == DateTime.utc(2012, 7, 15))
          .toList();
      expect(olderIds, isNotEmpty);
      for (final id in olderIds) {
        expect(
          find.descendant(
            of: find.byKey(discoveryItemKey(id)),
            matching: find.textContaining('2012-07'),
          ),
          findsWidgets,
        );
      }

      final copyButton = tester.widget<TextButton>(
        find.byKey(wideDiscoveryShareCopyButtonKey),
      );
      expect(copyButton.onPressed, isNotNull);
      final callsBeforeCopy = calls.length;

      await tester.ensureVisible(find.byKey(wideDiscoveryShareCopyButtonKey));
      await tester.tap(find.byKey(wideDiscoveryShareCopyButtonKey));
      await tester.pumpAndSettle();

      expect(clipboard.writes, hasLength(1));
      expect(clipboard.reads, 0);
      expect(calls, hasLength(callsBeforeCopy));
      expect(find.text('已复制到剪贴板'), findsOneWidget);
      _expectReadingListPayload(
        clipboard.writes.single,
        orderedIds: visualIds,
        titlesById: titlesById,
        forbiddenMetadata: <String>[
          ..._wideTags,
          'PrivateStyle',
          styleId,
          '2012-07',
          '2026-11',
        ],
      );

      await controller.applyImportedTags(
        orderedTags: _wideTags,
        excludedTags: const <String>['Banned', 'NewExcluded'],
      );
      await tester.pumpAndSettle();

      expect(find.byKey(wideDiscoveryShareCopyButtonKey), findsNothing);
      expect(_discoveryItems, findsNothing);
      expect(find.byKey(wideDiscoveryNoticeBannerKey), findsOneWidget);
      expect(clipboard.writes, hasLength(1));
      expect(clipboard.reads, 0);
      expect(calls, hasLength(callsBeforeCopy));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disabling local preference clears existing results and copy control '
    'without clipboard reads or extra requests',
    (tester) async {
      _useTallSurface(tester);
      final clipboard = _PlatformClipboard()..install();
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: <ComicSimple>[_comic(710, 'Disabled Stale Result')],
                currentPage: page,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(discoverySearchButtonKey));
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryShareCopyButtonKey), findsOneWidget);
      expect(_discoveryItems, findsWidgets);
      expect(calls, isNotEmpty);
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      final callsBeforeDisable = calls.length;

      await controller.setEnabled(false);
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryDisabledCardKey), findsOneWidget);
      expect(find.byKey(discoveryShareCopyButtonKey), findsNothing);
      expect(find.byKey(wideDiscoveryShareCopyButtonKey), findsNothing);
      expect(_discoveryItems, findsNothing);
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      expect(calls, hasLength(callsBeforeDisable));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty manual and wide discovery results expose no copy control and '
    'perform no clipboard writes',
    (tester) async {
      _useTallSurface(tester);
      final clipboard = _PlatformClipboard()..install();
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: const <ComicSimple>[],
                currentPage: page,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);

      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(discoverySearchButtonKey));
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, isNotEmpty);
      expect(find.byKey(discoveryEmptyResultCardKey), findsOneWidget);
      expect(find.byKey(discoveryShareCopyButtonKey), findsNothing);
      expect(_discoveryItems, findsNothing);
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      final callsAfterManual = calls.length;

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();
      expect(calls, hasLength(callsAfterManual));

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls.length, greaterThan(callsAfterManual));
      expect(find.byKey(wideDiscoveryEmptyResultKey), findsOneWidget);
      expect(find.byKey(wideDiscoveryShareCopyButtonKey), findsNothing);
      expect(_discoveryItems, findsNothing);
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide discovery shows circuit-open cooldown notice instead of clearing it and retries tag index 0 after cooldown',
    (tester) async {
      _useTallSurface(tester);
      final controller = await _buildController(
        importedOrdered: _wideTags,
        importedExcluded: const <String>['Banned'],
      );
      var fakeNow = DateTime.utc(2026, 12, 26, 8, 0, 0);
      final governor = RecommendRequestGovernor(
        minInterval: Duration.zero,
        defaultCooldown: const Duration(seconds: 30),
        now: () => fakeNow,
        sleep: (_) async {},
      );
      final activeOrigin = host_config.host;
      governor.recordError(
        activeOrigin,
        const site.SiteHttpException(
          'Too Many Requests',
          statusCode: 429,
          retryAfter: Duration(seconds: 25),
        ),
      );
      final calls = <(String, int)>[];

      await tester.pumpWidget(
        _wrapScreen(
          RecommendDiscoveryScreen(
            controller: controller,
            requestGovernorForTest: governor,
            autoFirstStageEnrichForTest: false,
            tagPageLoaderForTest: (tag, page) async {
              calls.add((tag, page));
              return FetchComicResult(
                comics: <ComicSimple>[
                  ComicSimple(
                    id: 6000 + calls.length,
                    cover: 'https://example.invalid/c/6000.jpg',
                    title: 'Recovered $tag',
                    favouriteId: 0,
                  ),
                ],
                currentPage: page,
                maxPage: 1,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(wideDiscoverySearchButtonKey));
      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.textContaining('官网限流冷却中'), findsOneWidget);
      expect(find.textContaining('25 秒'), findsOneWidget);

      // Advance past cooldown and tap again: tag index 0 ('WideA') must be
      // retried and notice cleared on successful load.
      fakeNow = fakeNow.add(const Duration(seconds: 35));
      await tester.ensureVisible(find.byKey(wideDiscoveryNextButtonKey));
      await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
      await tester.pumpAndSettle();

      expect(calls.map((c) => c.$1).toList(), <String>[
        'WideA',
        'WideB',
        'WideC',
      ]);
      expect(find.textContaining('官网限流冷却中'), findsNothing);
      expect(find.textContaining('Recovered WideA'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
