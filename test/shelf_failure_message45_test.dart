import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/content_error.dart';

const String _sensitiveBlob =
    'https://secret-host.example/secret-path?token=sensitive-token '
    'id=8675309 Cookie: MPIC_AUTH=secret-cookie '
    'C:\\Users\\secret\\session.db '
    '#0 fakeStackFrame (package:wnacg/test.dart:1)';

const List<String> _forbiddenTokens = <String>[
  'secret-host.example',
  'secret-path',
  'sensitive-token',
  'MPIC_AUTH',
  'secret-cookie',
  '8675309',
  'fakeStackFrame',
  'users-fav',
  'AccountException',
  'StateError',
  'SocketException',
  'NO_LOGIN',
  'session changed',
];

String _sensitiveError(String context) => '$context $_sensitiveBlob';

const String _directSensitiveBlob =
    'invalid page https://secret-host.example/secret-path '
    'secret-cookie id=8675309 '
    'C:\\Users\\secret\\session.db #0 fakeStackFrame';

void _expectNoLeak(WidgetTester tester) {
  final texts = tester
      .widgetList<Text>(find.byType(Text, skipOffstage: false))
      .map((widget) => widget.data ?? widget.textSpan?.toPlainText() ?? '')
      .toList();
  for (final token in _forbiddenTokens) {
    for (final text in texts) {
      expect(
        text.contains(token),
        isFalse,
        reason: 'Leaked "$token" in "$text"',
      );
    }
    expect(
      find.bySemanticsLabel(RegExp(RegExp.escape(token))),
      findsNothing,
      reason: 'Leaked "$token" through semantics',
    );
  }
}

Future<void> _pumpTicks(WidgetTester tester, [int count = 8]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump();
  }
}

Future<void> _tapRetry(WidgetTester tester, PagerControllerMode mode) async {
  if (mode == PagerControllerMode.stream) {
    await tester.tap(find.byKey(comicPagerRetryKey));
  } else {
    await tester.tap(find.byType(ContentError));
  }
  await _pumpTicks(tester);
}

void main() {
  late Directory temp;
  setUp(() async {
    ContentError.debugOperatingSystemOverride = 'android';
    temp = await Directory.systemTemp.createTemp('shelf-failure45-');
    await initStorage(root: temp.path);
    await initPagerViewMode();
    await initPagerColumnCount();
  });
  tearDown(() async {
    ContentError.debugOperatingSystemOverride = null;
    await closeStorage();
    await temp.delete(recursive: true);
  });

  for (final mode in <PagerControllerMode>[
    PagerControllerMode.stream,
    PagerControllerMode.pager,
  ]) {
    testWidgets(
      '${mode.name}: first-load failures map to fixed safe copy and retry every time',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.runAsync(() async {
            await writeProperty('pager_controller_mode', mode.toString());
            await initPagerControllerMode();
          });

          final failures = <({Object error, String message, bool isNetwork})>[
            (
              error: account.AccountException.invalidResponse(
                _sensitiveError('invalid page structure'),
              ),
              message: '页面结构无法确认，请稍后重试',
              isNetwork: false,
            ),
            (
              error: account.AccountException.network(
                _sensitiveError('challenge'),
                stage: account.AccountFailureStage.challengeOrBlocked,
              ),
              message: '站点返回验证拦截，请先完成验证或切换分流后重试',
              isNetwork: false,
            ),
            (
              error: account.AccountException.unsupportedRoute(
                _sensitiveError('unsupported route'),
              ),
              message: '不支持当前页面路由，请稍后重试',
              isNetwork: false,
            ),
            (
              error: const account.AccountSessionChangedException(),
              message: '登录状态已变化，请重新登录或重新加载',
              isNetwork: false,
            ),
            (
              error: const account.AccountStorageException(),
              message: '本机会话存储读写失败，请重试',
              isNetwork: false,
            ),
            (
              error: account.AccountException.noLogin(
                'NO_LOGIN: ${_sensitiveError('login required')}',
                stage: account.AccountFailureStage.siteRejectedUnauthenticated,
              ),
              message: '登录态已失效，请重新登录',
              isNetwork: false,
            ),
            (
              error: account.AccountException.crossOriginBlocked(
                _sensitiveError('cross origin'),
              ),
              message: '检测到跨站跳转并已拦截，请检查分流后重试',
              isNetwork: false,
            ),
            (
              error: account.AccountException.invalidHost(
                _sensitiveError('invalid host'),
              ),
              message: '当前分流地址无效，请检查设置',
              isNetwork: false,
            ),
            (
              error: StateError(_sensitiveError('unexpected Dart failure')),
              message: mode == PagerControllerMode.stream
                  ? '加载失败'
                  : '内容加载失败，请稍后重试',
              isNetwork: false,
            ),
            (
              error: const SocketException(
                'Failed host lookup: secret-host.example sensitive-token',
              ),
              message: '连接不上啦, 请检查网络',
              isNetwork: true,
            ),
          ];
          expect(
            failures.map((failure) => failure.message).toSet().length,
            failures.length,
            reason: 'invalidResponse must differ from every other source',
          );

          final requested = <int>[];
          var failureIndex = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ComicPager(
                  showViewedMark: false,
                  onPage: (page) async {
                    requested.add(page);
                    if (failureIndex < failures.length) {
                      throw failures[failureIndex++].error;
                    }
                    return FetchComicResult(
                      comics: const <ComicSimple>[],
                      currentPage: page,
                      maxPage: 1,
                    );
                  },
                ),
              ),
            ),
          );
          await _pumpTicks(tester);
          expect(tester.takeException(), isNull);

          for (var i = 0; i < failures.length; i++) {
            final failure = failures[i];
            expect(requested.length, i + 1);
            expect(
              find.text(failure.message),
              findsOneWidget,
              reason: '${mode.name} step $i should show fixed copy',
            );
            if (mode == PagerControllerMode.stream) {
              expect(find.byKey(comicPagerRetryKey), findsOneWidget);
              expect(find.text('(点击重试)'), findsOneWidget);
              expect(find.byType(ContentError), findsNothing);
            } else {
              expect(find.byType(ContentError), findsOneWidget);
              expect(find.text('(点击刷新)'), findsOneWidget);
              expect(find.byKey(comicPagerRetryKey), findsNothing);
            }
            final nonNetworkIcon = mode == PagerControllerMode.stream
                ? Icons.sync_problem_rounded
                : failure.message == '站点返回验证拦截，请先完成验证或切换分流后重试'
                ? Icons.verified_user_outlined
                : Icons.highlight_off;
            if (failure.isNetwork) {
              expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
              expect(find.byIcon(nonNetworkIcon), findsNothing);
            } else {
              if (nonNetworkIcon == Icons.verified_user_outlined) {
                // The error illustration and the verification action each use it.
                expect(find.byIcon(nonNetworkIcon), findsNWidgets(2));
                expect(find.text('前往验证'), findsOneWidget);
              } else {
                expect(find.byIcon(nonNetworkIcon), findsOneWidget);
              }
              expect(find.byIcon(Icons.wifi_off_rounded), findsNothing);
            }
            if (failure.error is StateError) {
              expect(find.text('页面结构无法确认，请稍后重试'), findsNothing);
            }
            if (failure.message == '站点返回验证拦截，请先完成验证或切换分流后重试') {
              expect(find.text('连接不上啦, 请检查网络'), findsNothing);
            }
            _expectNoLeak(tester);
            expect(tester.takeException(), isNull);

            await _tapRetry(tester, mode);
            expect(tester.takeException(), isNull);
          }

          expect(requested.length, failures.length + 1);
          expect(requested.every((page) => page == 1), isTrue);
          expect(find.byType(ContentError), findsNothing);
          expect(find.byKey(comicPagerRetryKey), findsNothing);
          expect(find.byKey(comicPagerEmptyKey), findsOneWidget);
          expect(find.text('暂无内容'), findsOneWidget);
          _expectNoLeak(tester);
          expect(tester.takeException(), isNull);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  }

  testWidgets(
    'ContentError maps invalidResponse safely and keeps Dart failures distinct',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ContentError(
                error: account.AccountException.invalidResponse(
                  _directSensitiveBlob,
                ),
                stackTrace: StackTrace.fromString(
                  '#0 fakeStackFrame (package:wnacg/test.dart:1)',
                ),
                onRefresh: () async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('页面结构无法确认，请稍后重试'), findsOneWidget);
        expect(find.text('内容加载失败，请稍后重试'), findsNothing);
        expect(find.text('(点击刷新)'), findsOneWidget);
        _expectNoLeak(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ContentError(
                error: StateError(_directSensitiveBlob),
                stackTrace: StackTrace.fromString(
                  '#0 fakeStackFrame (package:wnacg/test.dart:1)',
                ),
                onRefresh: () async {},
                showDetail: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('页面结构无法确认，请稍后重试'), findsNothing);
        expect(find.text('(点击刷新)'), findsOneWidget);
        _expectNoLeak(tester);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );
}
