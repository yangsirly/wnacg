import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/configs/appearance.dart' show AppAppearanceTheme;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const _hostA = 'https://rank48-a.example.com';
const _hostB = 'https://rank48-b.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Rank48 fixture rejects direct network');
}

http.Response _rankingPage(String period, int page, {String prefix = ''}) {
  final cards = StringBuffer();
  for (var index = 1; index <= 12; index++) {
    final id = page * 1000 + index;
    final title = '$prefix$period-$page-$index';
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
    <img src="/cover/$id.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
</li>''');
  }
  final links = [
    for (final n in [1, 2])
      if (n == page)
        '<span class="thispage">$n</span>'
      else
        '<a href="/albums-favorite_ranking-page-$n-type-$period-cate.html">$n</a>',
  ].join();
  return http.Response.bytes(
    utf8.encode('''<html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator">$links</div>
</body></html>'''),
    200,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUp(() {
    root = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initPagerRankEnv(
    WidgetTester tester,
    String prefix, {
    Size size = const Size(410, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _hostA;
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty(
        'pager_view_mode',
        PagerViewMode.info.toString(),
      );
      await writeProperty('show_viewed_mark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
    });
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    required String reason,
  }) async {
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 8)) {
      await tester.pump(const Duration(milliseconds: 30));
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail(reason);
  }

  Finder unsavedPositionAction() => find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.key == rankPositionActionKey &&
            widget.onPressed != null &&
            widget.color == null &&
            widget.icon is Icon &&
            (widget.icon as Icon).icon == Icons.bookmark_add_outlined &&
            widget.tooltip == '记住当前位置',
        description: 'enabled unsaved rank position action',
      );

  Finder savedPositionAction({int? page}) => find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.key == rankPositionActionKey &&
            widget.onPressed != null &&
            widget.color != null &&
            widget.icon is Icon &&
            (widget.icon as Icon).icon == Icons.bookmark_rounded &&
            (page == null || widget.tooltip == '已存第 $page 页位置，点击管理'),
        description: 'enabled saved rank position action',
      );

  group('bookmark title UTF-16 storage bounds', () {
    final ascii118 = 'a' * 118;
    final ascii119 = 'a' * 119;
    final ascii120 = 'a' * 120;
    final cases = <(String, String, String)>[
      ('empty', '', ''),
      ('ordinary trimmed title', '  short title  ', 'short title'),
      ('exact ASCII boundary', ascii120, ascii120),
      ('overlong ASCII', '${ascii120}extra', ascii120),
      ('emoji exactly at boundary', '$ascii118😀', '$ascii118😀'),
      ('emoji at boundary with extra', '$ascii118😀extra', '$ascii118😀'),
      ('emoji split at boundary', '$ascii119😀extra', ascii119),
      ('emoji beyond boundary', '$ascii120😀extra', ascii120),
    ];

    void expectSafeTitle(String actual, String expected) {
      expect(actual, expected);
      expect(actual.length, lessThanOrEqualTo(120));
      expect(actual, isNot(contains('\uFFFD')));
      expect(
        actual.runes,
        everyElement(isNot(inInclusiveRange(0xD800, 0xDFFF))),
        reason: 'Stored/reloaded titles must not contain lone surrogates',
      );
      expect(utf8.decode(utf8.encode(actual)), actual);
    }

    for (final (name, title, expected) in cases) {
      test('$name survives save/reload and direct read', () async {
        final storage = <String, String>{};
        final store = RankPositionStore(
          readProperty: (key) async => storage[key] ?? '',
          writeProperty: (key, value) async {
            storage[key] = value;
          },
        );
        final position = RankBrowsePosition(
          period: 'day',
          page: 1,
          comicId: 1,
          comicTitle: title,
          indexInPage: 0,
          savedAtMillis: 1,
        );
        await store.save(position);
        final payload =
            jsonDecode(storage[position.storageKey]!) as Map<String, dynamic>;
        expectSafeTitle(payload['comicTitle'] as String, expected);
        final reloaded = await store.load(period: 'day');
        expect(reloaded, isNotNull);
        expectSafeTitle(reloaded!.comicTitle, expected);

        // Bypass write-side truncation to exercise the read boundary itself.
        payload['comicTitle'] = title;
        storage[position.storageKey] = jsonEncode(payload);
        final loadedRaw = await store.load(period: 'day');
        expect(loadedRaw, isNotNull);
        expectSafeTitle(loadedRaw!.comicTitle, expected);
      });
    }

    test('existing numeric bounds and missing-title defaults stay unchanged', () {
      final payload = const RankBrowsePosition(
        period: 'day',
        page: 0,
        comicId: -1,
        comicTitle: '  title  ',
        indexInPage: -1,
        savedAtMillis: 0,
      ).toJson();
      expect(payload['page'], 1);
      expect(payload['comicId'], 0);
      expect(payload['indexInPage'], 0);
      expect(payload['comicTitle'], 'title');

      payload.remove('comicTitle');
      payload.remove('comicId');
      payload.remove('savedAt');
      final parsed = RankBrowsePosition.tryParseJson(jsonEncode(payload));
      expect(parsed, isNotNull);
      expect(parsed!.comicTitle, isEmpty);
      expect(parsed.page, 1);
      expect(parsed.comicId, 0);
      expect(parsed.indexInPage, 0);
      expect(parsed.savedAtMillis, 0);
    });
  });

  testWidgets(
    'single top bookmark action supports quick initial save, cancel-without-overwrite, update, restore, clear and no duplicate entry',
    (tester) async {
      await initPagerRankEnv(tester, 'rank48_lifecycle_');
      final storage = <String, String>{};
      final writes = <(String, String)>[];
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async {
          writes.add((key, value));
          storage[key] = value;
        },
      );
      final requests = <(String, int)>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _hostA);
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((period, page));
          return _rankingPage(period, page);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );
      await waitUntil(
        tester,
        () => find.text('day-1-1').evaluate().isNotEmpty,
        reason: 'Page 1 did not load. Requests: $requests',
      );
      expect(unsavedPositionAction(), findsOneWidget);
      expect(find.byKey(rankPositionActionKey), findsOneWidget);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(find.byKey(rankRestorePositionButtonKey), findsNothing);
      expect(find.byKey(rankUpdatePositionButtonKey), findsNothing);
      expect(find.byKey(rankClearPositionButtonKey), findsNothing);
      expect(writes, isEmpty);

      // Quick initial save directly from the single top action (no sheet).
      await tester.tap(find.byKey(rankPositionActionKey));
      await waitUntil(
        tester,
        () => savedPositionAction(page: 1).evaluate().isNotEmpty,
        reason: 'Quick initial save did not switch action to saved state',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(find.byKey(rankRestorePositionButtonKey), findsNothing);
      expect(writes, hasLength(1));
      final firstPayload = jsonDecode(writes.single.$2) as Map<String, dynamic>;
      expect(firstPayload['page'], 1);
      expect(firstPayload['period'], 'day');
      expect(firstPayload['category'], _hostA);
      expect(await tester.runAsync(() => history.hasViewLog(1001)), isFalse);

      // Move to page 2; tapping saved control opens sheet without overwriting.
      final next = find.text('下一页');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await waitUntil(
        tester,
        () => find.text('day-2-1').evaluate().isNotEmpty,
        reason: 'Page 2 did not load',
      );
      await tester.tap(savedPositionAction(page: 1));
      await tester.pumpAndSettle();
      expect(find.text('已存第 1 页 · day-1-1'), findsOneWidget);
      expect(find.byKey(rankRestorePositionButtonKey), findsOneWidget);
      expect(find.byKey(rankUpdatePositionButtonKey), findsOneWidget);
      expect(find.byKey(rankClearPositionButtonKey), findsOneWidget);

      // Dismiss sheet without choosing an action -> preserves page 1 bookmark.
      Navigator.of(tester.element(find.byKey(rankRestorePositionButtonKey)))
          .pop();
      await tester.pumpAndSettle();
      expect(writes, hasLength(1), reason: 'Cancel must not overwrite');
      expect(savedPositionAction(page: 1), findsOneWidget);

      // Re-open sheet and explicitly update bookmark to page 2.
      await tester.tap(savedPositionAction(page: 1));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(rankUpdatePositionButtonKey));
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Explicit update did not save page 2',
      );
      expect(writes, hasLength(2));
      final secondPayload = jsonDecode(writes.last.$2) as Map<String, dynamic>;
      expect(secondPayload['page'], 2);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);

      // Back to top preserves page 2 bookmark; restore jumps back to page 2.
      final backToTop = find.byKey(rankBackToTopButtonKey);
      await waitUntil(
        tester,
        () => backToTop.evaluate().isNotEmpty,
        reason: 'Back-to-top FAB did not appear on page 2',
      );
      await tester.tap(backToTop);
      await waitUntil(
        tester,
        () =>
            find.text('day-1-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Back-to-top did not return to page 1 with saved state intact',
      );
      await tester.tap(savedPositionAction(page: 2));
      await tester.pumpAndSettle();
      expect(find.text('已存第 2 页 · day-2-1'), findsOneWidget);
      await tester.tap(find.byKey(rankRestorePositionButtonKey));
      await waitUntil(
        tester,
        () =>
            find.text('day-2-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Restore did not navigate back to page 2',
      );
      expect(writes, hasLength(2), reason: 'Restore must not write again');

      // Clear from the same control returns to unsaved state.
      await tester.tap(savedPositionAction(page: 2));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(rankClearPositionButtonKey));
      await tester.pumpAndSettle();
      expect(unsavedPositionAction(), findsOneWidget);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(writes, hasLength(3));
      expect(writes.last.$2, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'pending write disables bookmark action and host switch discards stale sheet action',
    (tester) async {
      await initPagerRankEnv(tester, 'rank48_source_switch_');
      final storage = <String, String>{};
      final writes = <(String, String)>[];
      Completer<void>? pendingWrite;
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async {
          final gate = pendingWrite;
          if (gate != null) {
            await gate.future;
          }
          writes.add((key, value));
          storage[key] = value;
        },
      );
      site.setSiteHttpClient(
        MockClient((request) async {
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          final prefix = request.url.origin == _hostB ? 'b-' : 'a-';
          return _rankingPage(period, page, prefix: prefix);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );
      await waitUntil(
        tester,
        () => find.text('a-day-1-1').evaluate().isNotEmpty,
        reason: 'Host A page 1 did not load',
      );

      final next = find.text('下一页');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await waitUntil(
        tester,
        () => find.text('a-day-2-1').evaluate().isNotEmpty,
        reason: 'Host A page 2 did not load',
      );

      // Pending write disables the single top bookmark action until complete.
      pendingWrite = Completer<void>();
      await tester.tap(find.byKey(rankPositionActionKey));
      await tester.pump();
      expect(
        tester.widget<IconButton>(find.byKey(rankPositionActionKey)).onPressed,
        isNull,
        reason: 'Bookmark action must stay disabled while write is pending',
      );
      pendingWrite.complete();
      pendingWrite = null;
      await waitUntil(
        tester,
        () => savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Bookmark action did not re-enable after write completed',
      );
      expect(writes, hasLength(1));

      // Open sheet on Host A, switch host to Host B, then tap Clear on stale sheet.
      await tester.tap(savedPositionAction(page: 2));
      await tester.pumpAndSettle();
      expect(find.byKey(rankClearPositionButtonKey), findsOneWidget);

      host_config.host = _hostB;
      host_config.hostEvent.broadcast();
      await tester.pump();

      await tester.tap(find.byKey(rankClearPositionButtonKey));
      await waitUntil(
        tester,
        () => find.text('b-day-1-1').evaluate().isNotEmpty,
        reason: 'Host B page 1 did not load after source switch',
      );
      expect(
        writes,
        hasLength(1),
        reason: 'Stale sheet action after host switch must be discarded',
      );
      expect(unsavedPositionAction(), findsOneWidget);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);

      // Switching back to Host A restores its intact page 2 bookmark state.
      host_config.host = _hostA;
      host_config.hostEvent.broadcast();
      await waitUntil(
        tester,
        () =>
            find.text('a-day-1-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Host A saved bookmark did not survive host round-trip',
      );
      expect(writes, hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'reduced motion bookmark sheet opens without animation and restores cleanly on narrow screen',
    (tester) async {
      await initPagerRankEnv(
        tester,
        'rank48_narrow_reduce_motion_',
        size: const Size(320, 568),
      );
      final storage = <String, String>{};
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async => storage[key] = value,
      );
      const longTitle = 'day-2-1 很长的排行榜漫画标题用于验证窄屏单行省略不溢出';
      await store.save(
        const RankBrowsePosition(
          period: 'day',
          category: _hostA,
          page: 2,
          comicId: 2001,
          comicTitle: longTitle,
          indexInPage: 0,
          savedAtMillis: 200,
        ),
      );

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _hostA);
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          return _rankingPage(period, page);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          theme: ThemeData.light(useMaterial3: true).copyWith(
            extensions: const [AppAppearanceTheme(reduceAnimations: true)],
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );

      await waitUntil(
        tester,
        () =>
            find.text('day-1-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Narrow reduced-motion rank screen did not load saved state',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(tester.takeException(), isNull);

      // Under reduced motion, AnimationStyle.noAnimation exposes sheet immediately.
      await tester.tap(savedPositionAction(page: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('已存第 2 页 · $longTitle'), findsOneWidget);
      expect(
        find.byKey(rankRestorePositionButtonKey).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(rankUpdatePositionButtonKey).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(rankClearPositionButtonKey).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(rankRestorePositionButtonKey));
      await waitUntil(
        tester,
        () =>
            find.text('day-2-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Reduced-motion bookmark restore did not reach page 2',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
