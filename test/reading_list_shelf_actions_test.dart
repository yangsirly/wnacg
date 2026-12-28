import 'dart:async';
import 'dart:convert' show base64Url, jsonDecode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/favourite_screen.dart';

import 'support/shelf_fakes.dart';

const String _originA = 'https://www.wnacg.buzz';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{
      'content-type': 'text/html; charset=utf-8',
    },
  );
}

String _favHtml({
  required String userName,
  required List<MapEntry<int, String>> partitions,
  required List<MapEntry<int, String>> comics,
}) {
  final partLinks = partitions
      .map((e) => '<a href="/users-users_fav-c-${e.key}.html">${e.value}</a>')
      .join('\n');
  final comicItems = comics
      .map(
        (e) => '''
    <li class="gallary_item">
      <a href="/photos-index-aid-${e.key}.html" title="${e.value}">
        <img src="//t4.wnimg2.cfd/data/t/7700/01/cover.webp" />
      </a>
      <a href="/users-fav_del-aid-${e.key + 1000}.html">删除</a>
    </li>''',
      )
      .join('\n');
  return '''
<!doctype html><html><body>
  <div class="user_name">$userName</div>
  <a href="/users-logout.html">退出登錄</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    $partLinks
  </div>
  <ul class="fav_list">
    $comicItems
  </ul>
  <div class="paginator"><span class="thispage">1</span></div>
</body></html>
''';
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] =
        account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _PlatformClipboard {
  _PlatformClipboard({this.text});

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
          writes.add(args['text']! as String);
          return null;
        case 'Clipboard.getData':
          reads++;
          final current = text;
          if (current == null) {
            return null;
          }
          return <String, dynamic>{'text': current};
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

class _InMemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _FakeShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final _InMemoryShelfKvStore _kv = _InMemoryShelfKvStore();
  late final ShelfMarkerStore _store;
  int mutationCalls = 0;

  _FakeShelfRepository({
    this.histories = const <ShelfHistoryRecord>[],
    this.downloads = const <ShelfDownloadRecord>[],
    Map<int, ShelfMarker>? initialMarkers,
  }) {
    _store = ShelfMarkerStore(kv: _kv, nowMs: () => 1734160000000);
    if (initialMarkers != null && initialMarkers.isNotEmpty) {
      _initialMarkers = Map<int, ShelfMarker>.of(initialMarkers);
    }
  }

  Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null) {
      await seedShelfMarkers(_kv, seed);
    }
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    await _ensureSeeded();
    final markers = (await _store.inspectMarkers()).markers;
    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: histories,
        downloads: downloads,
        markers: markers,
      ),
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.setReadLaterDetailed(
      comicId,
      readLater,
      titleSnapshot: titleSnapshot,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.clearAllReadLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.setReadLaterBatch(
      comicIds,
      readLater,
      titleSnapshots: titleSnapshots,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.updateTagsBatch(
      comicIds,
      addTags: addTags,
      removeTags: removeTags,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(
    Iterable<int> comicIds,
  ) async {
    mutationCalls++;
    await _ensureSeeded();
    return _store.removeMarkersBatch(comicIds);
  }
}

ShelfDownloadRecord _download({
  required int id,
  required String title,
  int pageCount = 20,
  int pageDown = 20,
  List<String> tags = const <String>[],
  int createdAt = 1734100000000,
  int updatedAt = 1734100000000,
}) {
  return ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: 'https://example.invalid/c/$id.jpg',
    title: title,
    status: downloads.downloadStatusSuccess,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: false,
    coverPath: '',
    tags: tags,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

const String _payloadPrefix = 'WNACG1:';

/// Asserts [payload] is the canonical id/title-only encoding of [expected] in
/// exact order, including that every JSON entry has exactly two fields.
String _expectPayload(String payload, List<List<Object>> expected) {
  expect(
    payload,
    encodeReadingList(<SharedWork>[
      for (final entry in expected)
        SharedWork(id: entry[0] as int, title: entry[1] as String),
    ]),
  );
  expect(payload.startsWith(_payloadPrefix), isTrue);
  final jsonText = utf8.decode(
    base64Url.decode(payload.substring(_payloadPrefix.length)),
  );
  expect(jsonDecode(jsonText), expected);
  final decoded = decodeReadingList(payload);
  expect(decoded.map((work) => work.id).toList(), [
    for (final entry in expected) entry[0],
  ]);
  expect(decoded.map((work) => work.title).toList(), [
    for (final entry in expected) entry[1],
  ]);
  return jsonText;
}

void _expectOfficialReadOnly(List<String> calls) {
  expect(calls, isNotEmpty);
  for (final call in calls) {
    expect(call.startsWith('GET '), isTrue, reason: call);
    final lower = call.toLowerCase();
    expect(lower, isNot(contains('fav_del')), reason: call);
    expect(lower, isNot(contains('save_fav')), reason: call);
    expect(lower, isNot(contains('favclass')), reason: call);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms.');
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> initTestStorage(WidgetTester tester, String suffix) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_reading_list_actions_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
      await initNoReaderAnime();
      await initFullScreenPageNumber();
      await initViewLogClean();
      await initAutoCleanConfig();
    });
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in widget test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    resetContentConvertForTest();
    labShelfLaterController.resetForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    resetContentConvertForTest();
    labShelfLaterController.resetForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('ShelfScreen reading list actions', () {
    testWidgets(
      'copies only the current visible filtered list in display order, without private metadata, clipboard reads, mutations or account calls',
      (tester) async {
        await initTestStorage(tester, 'shelf_copy_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: _MemorySessionStore(),
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              return _utf8Html('unexpected', statusCode: 500);
            }),
          ),
        );

        final repo = _FakeShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 22,
              title: '书架甲',
              cover: 'https://example.invalid/22.jpg',
              lastPage: 4,
              viewedAt: 1734150003000,
            ),
            ShelfHistoryRecord(
              comicId: 11,
              title: '书架乙',
              cover: 'https://example.invalid/11.jpg',
              lastPage: 2,
              viewedAt: 1734150002000,
            ),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(
              id: 33,
              title: '书架丙',
              pageCount: 20,
              tags: const <String>['内部标签'],
              createdAt: 1734150001000,
              updatedAt: 1734150001000,
            ),
          ],
          initialMarkers: const <int, ShelfMarker>{
            22: ShelfMarker(
              readLater: true,
              tags: <String>['私密标签'],
              updatedAt: 1734150000000,
            ),
            11: ShelfMarker(
              readLater: false,
              tags: <String>['私密乙'],
              updatedAt: 1734150000000,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(repositoryForTest: repo),
          ),
        );
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);

        // Default order is by latest activity, not comic ID order.
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（当前列表 3 项）'), findsOneWidget);
        expect(clipboard.reads, 0);
        await tester.tap(find.byKey(shelfCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(1));
        final allJson = _expectPayload(
          clipboard.writes.single,
          const <List<Object>>[
            [22, '书架甲'],
            [11, '书架乙'],
            [33, '书架丙'],
          ],
        );
        expect(allJson, isNot(contains('私密')));
        expect(allJson, isNot(contains('内部标签')));
        expect(allJson, isNot(contains('example.invalid')));
        expect(allJson, isNot(contains('173415')));
        expect(find.text('已复制到剪贴板'), findsOneWidget);
        expect(repo.mutationCalls, 0);
        expect(accountCalls, isEmpty);

        // Only the current filtered list is copied, still in display order.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_reading')),
        );
        await tester.pumpAndSettle();
        expect(find.text('书架甲'), findsOneWidget);
        expect(find.text('书架乙'), findsOneWidget);
        expect(find.text('书架丙'), findsNothing);

        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（当前列表 2 项）'), findsOneWidget);
        await tester.tap(find.byKey(shelfCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(2));
        final filteredJson = _expectPayload(
          clipboard.writes[1],
          const <List<Object>>[
            [22, '书架甲'],
            [11, '书架乙'],
          ],
        );
        expect(filteredJson, isNot(contains('书架丙')));
        expect(filteredJson, isNot(contains('私密')));

        // An empty filtered list disables copy and leaves the clipboard untouched.
        final finishedFilter = find.byKey(
          const ValueKey<String>('shelf_filter_finished'),
        );
        await tester.ensureVisible(finishedFilter);
        await tester.pumpAndSettle();
        expect(finishedFilter.hitTestable(), findsOneWidget);
        await tester.tap(finishedFilter);
        await tester.pumpAndSettle();
        expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（当前列表为空）'), findsOneWidget);
        expect(
          tester
              .widget<PopupMenuItem>(
                find.byKey(shelfCopyShareMenuKey),
              )
              .enabled,
          isFalse,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(2));
        expect(repo.mutationCalls, 0);
        expect(accountCalls, isEmpty);
        expect(tester.takeException(), isNull);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'orphan marker without a title shares the same display fallback and encoded ID shown on the shelf card',
      (tester) async {
        await initTestStorage(tester, 'shelf_orphan_title_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final repo = _FakeShelfRepository(
          initialMarkers: const <int, ShelfMarker>{
            9901: ShelfMarker(
              readLater: true,
              tags: <String>['孤立私密标签'],
              updatedAt: 1734150000000,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(repositoryForTest: repo),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('漫画 #9901'), findsOneWidget);
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);

        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（当前列表 1 项）'), findsOneWidget);
        await tester.tap(find.byKey(shelfCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(1));
        final orphanJson = _expectPayload(
          clipboard.writes.single,
          const <List<Object>>[
            [9901, '漫画 #9901'],
          ],
        );
        expect(orphanJson, isNot(contains('孤立私密标签')));
        expect(find.text('已复制到剪贴板'), findsOneWidget);
        expect(repo.mutationCalls, 0);
        expect(tester.takeException(), isNull);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'import entry opens local reading lists with import form, without reading clipboard, writing, mutating or account calls',
      (tester) async {
        await initTestStorage(tester, 'shelf_import_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: _MemorySessionStore(),
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              return _utf8Html('unexpected', statusCode: 500);
            }),
          ),
        );
        final repo = _FakeShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 5,
              title: '本地作品',
              cover: '',
              lastPage: 1,
              viewedAt: 1734150000000,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(repositoryForTest: repo),
          ),
        );
        await tester.pumpAndSettle();
        expect(clipboard.reads, 0);

        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfReadingListsMenuKey));
        await tester.pump();
        await pumpUntil(
          tester,
          () =>
              find.byKey(readingListScreenKey).evaluate().isNotEmpty &&
              find.byKey(readingListImportFieldKey).evaluate().isNotEmpty &&
              find.text('已保存的清单（0）').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(readingListImportFieldKey), findsOneWidget);
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(repo.mutationCalls, 0);
        expect(accountCalls, isEmpty);

        // Manual paste preview works fully offline and never reads the clipboard.
        await tester.enterText(
          find.byKey(readingListImportFieldKey),
          encodeReadingList(
            const <SharedWork>[SharedWork(id: 901, title: '导入作品')],
          ),
        );
        await tester.tap(find.byKey(readingListPasteAndViewKey));
        await tester.pumpAndSettle();
        expect(find.text('本地预览：1 部作品'), findsOneWidget);
        expect(find.byKey(readingListWorkKey(901)), findsOneWidget);
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(repo.mutationCalls, 0);
        expect(accountCalls, isEmpty);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );
  });

  group('FavouriteScreen reading list actions', () {
    testWidgets(
      'copies loaded works in order and only the explicit selection subset in selection mode, without private metadata, clipboard reads or official writes',
      (tester) async {
        await initTestStorage(tester, 'favourite_share_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_share');
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(
                  '<html><body><p class="nikename_p">SheetUser</p>'
                  '<a href="/users-users_fav.html">我的收藏</a>'
                  '<a href="/users-logout.html">退出登錄</a></body></html>',
                );
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favHtml(
                    userName: 'SheetUser',
                    partitions: const <MapEntry<int, String>>[
                      MapEntry(11, '私密收藏夹'),
                    ],
                    comics: const <MapEntry<int, String>>[
                      MapEntry(8811, '收藏甲'),
                      MapEntry(8822, '收藏乙'),
                      MapEntry(8833, '收藏丙'),
                    ],
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          MaterialApp(
            theme: darkTheme,
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('收藏甲').evaluate().isNotEmpty &&
              find.text('收藏乙').evaluate().isNotEmpty &&
              find.text('收藏丙').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(find.byKey(favouriteLocalReadingListsEntryKey), findsOneWidget);
        expect(find.byKey(const Key('FAVOURITE_LATER_ENTRY')), findsNothing);
        expect(
          find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')),
          findsNothing,
        );
        expect(find.text('我的清单'), findsOneWidget);
        expect(find.text('本地清单'), findsNothing);
        _expectOfficialReadOnly(accountCalls);

        // Loaded mode copies all currently loaded works in display order.
        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（已加载 3 项）'), findsOneWidget);
        expect(
          find.byKey(const Key('FAVOURITE_READING_LISTS_MENU')),
          findsNothing,
        );
        expect(clipboard.reads, 0);
        await tester.tap(find.byKey(favouriteCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(1));
        final loadedJson = _expectPayload(
          clipboard.writes.single,
          const <List<Object>>[
            [8811, '收藏甲'],
            [8822, '收藏乙'],
            [8833, '收藏丙'],
          ],
        );
        expect(loadedJson, isNot(contains('SheetUser')));
        expect(loadedJson, isNot(contains('私密收藏夹')));
        expect(loadedJson, isNot(contains('cover')));
        expect(loadedJson, isNot(contains('fav_del')));
        expect(find.text('已复制到剪贴板'), findsOneWidget);
        _expectOfficialReadOnly(accountCalls);

        // Selection mode with no explicit selection cannot copy.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        expect(find.text('已选 0'), findsOneWidget);
        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（请选择作品）'), findsOneWidget);
        expect(
          tester
              .widget<PopupMenuItem>(
                find.byKey(favouriteCopyShareMenuKey),
              )
              .enabled,
          isFalse,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(clipboard.writes, hasLength(1));
        expect(clipboard.reads, 0);

        // Selecting an explicit subset keeps unselected works private.
        await tester.ensureVisible(find.text('收藏甲'));
        await tester.tap(find.text('收藏甲'));
        await tester.pump();
        await tester.ensureVisible(find.text('收藏丙'));
        await tester.tap(find.text('收藏丙'));
        await tester.pumpAndSettle();
        expect(find.text('已选 2'), findsOneWidget);

        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（已选 2 项）'), findsOneWidget);
        await tester.tap(find.byKey(favouriteCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, hasLength(2));
        final selectedJson = _expectPayload(
          clipboard.writes[1],
          const <List<Object>>[
            [8811, '收藏甲'],
            [8833, '收藏丙'],
          ],
        );
        expect(selectedJson, isNot(contains('收藏乙')));
        expect(selectedJson, isNot(contains('8822')));
        expect(selectedJson, isNot(contains('SheetUser')));
        expect(selectedJson, isNot(contains('私密收藏夹')));
        expect(find.text('已复制到剪贴板'), findsOneWidget);
        _expectOfficialReadOnly(accountCalls);
        expect(tester.takeException(), isNull);

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'stale snapshot while share menu is open refuses copy with retry feedback and never copies newly appended works',
      (tester) async {
        await initTestStorage(tester, 'favourite_share_stale_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_stale');
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(
                  '<html><body><p class="nikename_p">SheetUser</p>'
                  '<a href="/users-users_fav.html">我的收藏</a>'
                  '<a href="/users-logout.html">退出登錄</a></body></html>',
                );
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favHtml(
                    userName: 'SheetUser',
                    partitions: const <MapEntry<int, String>>[
                      MapEntry(11, '私密收藏夹'),
                    ],
                    comics: const <MapEntry<int, String>>[
                      MapEntry(8811, '收藏甲'),
                      MapEntry(8822, '收藏乙'),
                    ],
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          MaterialApp(
            theme: darkTheme,
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('收藏甲').evaluate().isNotEmpty &&
              find.text('收藏乙').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（已加载 2 项）'), findsOneWidget);

        // Simulate the loaded list changing while the share menu stays open.
        final comicList = tester.widget<ComicList>(find.byType(ComicList));
        expect(comicList.data, hasLength(2));
        comicList.data.add(
          const ComicSimple(
            id: 8899,
            cover: 'https://example.invalid/8899.jpg',
            title: '延迟加载作品',
            favouriteId: 0,
          ),
        );

        await tester.tap(find.byKey(favouriteCopyShareMenuKey));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(find.text('列表或登录状态已变化，请重新打开菜单重试'), findsOneWidget);
        expect(find.text('已复制到剪贴板'), findsNothing);
        _expectOfficialReadOnly(accountCalls);
        expect(tester.takeException(), isNull);

        comicList.data.removeLast();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'empty logged-in favourites disables share export without clipboard access or import menu item',
      (tester) async {
        await initTestStorage(tester, 'favourite_share_empty_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=tok_empty');
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: store,
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              if (request.url.path == '/users-login.html' ||
                  request.url.path == '/users.html') {
                return _utf8Html(
                  '<html><body><p class="nikename_p">EmptyUser</p>'
                  '<a href="/users-users_fav.html">我的收藏</a>'
                  '<a href="/users-logout.html">退出登錄</a></body></html>',
                );
              }
              if (request.url.path == '/users-users_fav.html') {
                return _utf8Html(
                  _favHtml(
                    userName: 'EmptyUser',
                    partitions: const <MapEntry<int, String>>[],
                    comics: const <MapEntry<int, String>>[],
                  ),
                );
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          ),
        );
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          MaterialApp(
            theme: darkTheme,
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('暂无收藏').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('复制分享（暂无已加载作品）'), findsOneWidget);
        expect(
          find.byKey(const Key('FAVOURITE_READING_LISTS_MENU')),
          findsNothing,
        );
        expect(
          tester
              .widget<PopupMenuItem>(
                find.byKey(favouriteCopyShareMenuKey),
              )
              .enabled,
          isFalse,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        _expectOfficialReadOnly(accountCalls);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'guest local reading list entry opens 我的清单 offline without share export, duplicate entries, account calls or clipboard access',
      (tester) async {
        await initTestStorage(tester, 'favourite_guest_lists_');
        final clipboard = _PlatformClipboard(text: '外部剪贴板内容')..install();
        final accountCalls = <String>[];
        account.configureAccountServiceForTest(
          account.AccountService(
            store: _MemorySessionStore(),
            client: MockClient((request) async {
              accountCalls.add('${request.method} ${request.url.path}');
              return _utf8Html('unexpected', statusCode: 500);
            }),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: darkTheme,
            home: const FavouriteScreen(inMainTab: true),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(favouriteGuestLoginPromptKey), findsOneWidget);
        expect(find.byKey(favouriteShareMenuButtonKey), findsNothing);
        expect(find.byKey(const Key('FAVOURITE_LATER_ENTRY')), findsNothing);
        expect(
          find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')),
          findsNothing,
        );
        expect(find.byKey(favouriteHistoryEntryKey), findsOneWidget);
        expect(find.byKey(favouriteDownloadsEntryKey), findsOneWidget);
        final entry = find.byKey(favouriteLocalReadingListsEntryKey);
        expect(entry, findsOneWidget);
        expect(
          find.descendant(of: entry, matching: find.text('我的清单')),
          findsOneWidget,
        );
        expect(find.text('本地清单'), findsNothing);
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);

        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await pumpUntil(
          tester,
          () =>
              find.byKey(readingListScreenKey).evaluate().isNotEmpty &&
              find.byKey(shelfListsReadLaterEntryKey).evaluate().isNotEmpty &&
              find.byKey(shelfListsTagsEntryKey).evaluate().isNotEmpty &&
              find.byKey(readingListImportButtonKey).evaluate().isNotEmpty &&
              find.text('已保存的清单（0）').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(readingListScreenKey), findsOneWidget);
        expect(find.byKey(readingListImportFieldKey), findsNothing);
        expect(find.text('还没有保存的清单'), findsOneWidget);
        expect(
          tester.getTopLeft(find.byKey(shelfListsReadLaterEntryKey)).dy,
          lessThan(tester.getTopLeft(find.byKey(shelfListsTagsEntryKey)).dy),
        );
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(accountCalls, isEmpty);

        // Expanding the import card via 我的清单 still does not touch the clipboard.
        await tester.tap(find.byKey(readingListImportButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(readingListImportFieldKey), findsOneWidget);
        expect(clipboard.reads, 0);
        expect(clipboard.writes, isEmpty);
        expect(accountCalls, isEmpty);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(readingListScreenKey), findsNothing);
        expect(find.byKey(favouriteGuestLoginPromptKey), findsOneWidget);
        expect(clipboard.reads, 0);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );
  });
}
