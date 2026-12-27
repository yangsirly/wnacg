import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _FakeQuotaAiClient implements AiReaderClient {
  int statusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;
  final List<AiKind> requestedKinds = <AiKind>[];
  final List<bool> requestedPools = <bool>[];
  int colorStatusCalls = 0;
  int translationStatusCalls = 0;

  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onResult;

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    final idx = ++statusCalls;
    if (kind == AiKind.color) {
      colorStatusCalls++;
    } else {
      translationStatusCalls++;
    }
    final handler = onStatus;
    if (handler != null) {
      return handler(kind, idx);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'none',
    });
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) {
    requestCalls++;
    requestedKinds.add(kind);
    requestedPools.add(pool);
    final handler = onRequest;
    if (handler != null) {
      return handler(kind, style, pool);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'queued',
    });
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    final idx = ++resultCalls;
    final handler = onResult;
    if (handler != null) {
      return handler(kind, idx);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'pages': <dynamic>[],
    });
  }

  @override
  void close() {}
}

String _testPageKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

Widget _buildScopeApp({
  required _FakeQuotaAiClient client,
  bool Function()? isLoggedIn,
  AiLoginLauncher? loginLauncher,
}) {
  return MaterialApp(
    home: AiReaderScope(
      aid: 777,
      pageKey: _testPageKey,
      isLoggedIn: isLoggedIn ?? () => true,
      loginLauncher: loginLauncher,
      clientFactory: (_) => client,
      child: Scaffold(
        appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
        body: const SizedBox.shrink(),
      ),
    ),
  );
}

void main() {
  group('AiFeatureStatus.fromJson - translation real site shape', () {
    test('uses quota as balance and pages as required cost without subtracting done_pages',
        () {
      final sufficient = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 50,
          'pages': 24,
        },
        kind: AiKind.translation,
      );
      expect(sufficient.ok, isTrue);
      expect(sufficient.state, AiTaskState.none);
      expect(sufficient.quota?.remaining, 50);
      expect(sufficient.pageCount, 24);
      expect(sufficient.requiredCost, 24);
      expect(sufficient.hasClearQuota, isTrue);
      expect(sufficient.hasClearCost, isTrue);
      expect(sufficient.hasSufficientQuota, isTrue);
      expect(sufficient.canRequest, isTrue);

      final exactBoundary = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 24,
          'pages': 24,
        },
        kind: AiKind.translation,
      );
      expect(exactBoundary.canRequest, isTrue);

      // done_pages is progress only and must NOT reduce requiredCost.
      final insufficientWithProgress = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 18,
          'pages': 24,
          'done_pages': 10,
        },
        kind: AiKind.translation,
      );
      expect(insufficientWithProgress.pageCount, 24);
      expect(insufficientWithProgress.donePages, 10);
      expect(insufficientWithProgress.requiredCost, 24);
      expect(insufficientWithProgress.hasClearQuota, isTrue);
      expect(insufficientWithProgress.hasClearCost, isTrue);
      expect(insufficientWithProgress.hasSufficientQuota, isFalse);
      expect(insufficientWithProgress.canRequest, isFalse);

      final zeroBalance = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 0,
          'pages': 24,
        },
        kind: AiKind.translation,
      );
      expect(zeroBalance.hasClearQuota, isTrue);
      expect(zeroBalance.hasSufficientQuota, isFalse);
      expect(zeroBalance.canRequest, isFalse);
    });

    test('never uses total as balance or pageCount and rejects unclear/blocked states',
        () {
      final onlyTotalNoQuota = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 100,
          'pages': 20,
        },
        kind: AiKind.translation,
      );
      expect(onlyTotalNoQuota.quota, isNull);
      expect(onlyTotalNoQuota.hasClearQuota, isFalse);
      expect(onlyTotalNoQuota.canRequest, isFalse);

      final onlyTotalNoPages = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 100,
          'total': 20,
        },
        kind: AiKind.translation,
      );
      expect(onlyTotalNoPages.pageCount, isNull);
      expect(onlyTotalNoPages.requiredCost, isNull);
      expect(onlyTotalNoPages.canRequest, isFalse);

      final zeroPages = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 100,
          'pages': 0,
        },
        kind: AiKind.translation,
      );
      expect(zeroPages.hasClearCost, isFalse);
      expect(zeroPages.canRequest, isFalse);

      final pool = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'quota': 100,
          'pages': 20,
        },
        kind: AiKind.translation,
      );
      expect(pool.canRequest, isFalse);

      final maint = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'maint',
          'quota': 100,
          'pages': 20,
        },
        kind: AiKind.translation,
      );
      expect(maint.canRequest, isFalse);
    });
  });

  group('AiFeatureStatus.fromJson - color real site shape', () {
    test('uses total as balance (never pageCount) and prioritizes need_pages > 0 else pages',
        () {
      final withNeedPages = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 80,
          'pages': 24,
          'need_pages': 10,
          'done_pages': 14,
        },
        kind: AiKind.color,
      );
      expect(withNeedPages.quota?.remaining, 80);
      expect(withNeedPages.pageCount, 24);
      expect(withNeedPages.donePages, 14);
      expect(withNeedPages.needPages, 10);
      expect(withNeedPages.requiredCost, 10);
      expect(withNeedPages.hasClearQuota, isTrue);
      expect(withNeedPages.hasClearCost, isTrue);
      expect(withNeedPages.hasSufficientQuota, isTrue);
      expect(withNeedPages.canRequest, isTrue);

      // need_pages == 0 falls back to pages (24), never subtracting done_pages (14).
      final needPagesZeroSufficient = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 30,
          'pages': 24,
          'need_pages': 0,
          'done_pages': 14,
        },
        kind: AiKind.color,
      );
      expect(needPagesZeroSufficient.quota?.remaining, 30);
      expect(needPagesZeroSufficient.pageCount, 24);
      expect(needPagesZeroSufficient.requiredCost, 24);
      expect(needPagesZeroSufficient.canRequest, isTrue);

      // need_pages == 0 and total(15) < pages(24), even though 15 >= 24 - 14.
      final needPagesZeroInsufficient = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 15,
          'pages': 24,
          'need_pages': 0,
          'done_pages': 14,
        },
        kind: AiKind.color,
      );
      expect(needPagesZeroInsufficient.requiredCost, 24);
      expect(needPagesZeroInsufficient.hasSufficientQuota, isFalse);
      expect(needPagesZeroInsufficient.canRequest, isFalse);

      // need_pages absent -> pages is pre-deducted cost, done_pages not subtracted.
      final noNeedPagesInsufficient = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 19,
          'pages': 20,
          'done_pages': 5,
        },
        kind: AiKind.color,
      );
      expect(noNeedPagesInsufficient.requiredCost, 20);
      expect(noNeedPagesInsufficient.hasSufficientQuota, isFalse);
      expect(noNeedPagesInsufficient.canRequest, isFalse);

      // need_pages > 0 but total < need_pages -> insufficient balance.
      final needPagesInsufficient = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 11,
          'pages': 30,
          'need_pages': 12,
          'done_pages': 18,
        },
        kind: AiKind.color,
      );
      expect(needPagesInsufficient.requiredCost, 12);
      expect(needPagesInsufficient.hasSufficientQuota, isFalse);
      expect(needPagesInsufficient.canRequest, isFalse);

      // need_pages > 0 without pages -> pageCount remains null (never total).
      final onlyNeedPages = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 40,
          'need_pages': 15,
        },
        kind: AiKind.color,
      );
      expect(onlyNeedPages.quota?.remaining, 40);
      expect(onlyNeedPages.pageCount, isNull);
      expect(onlyNeedPages.requiredCost, 15);
      expect(onlyNeedPages.canRequest, isTrue);

      // Running color task: total is balance, pages is total comic pages.
      final running = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'running',
          'total': 120,
          'pages': 24,
          'done_pages': 6,
        },
        kind: AiKind.color,
      );
      expect(running.quota?.remaining, 120);
      expect(running.pageCount, 24);
      expect(running.donePages, 6);
      expect(running.isActiveTask, isTrue);
      expect(running.canRequest, isFalse);
    });

    test('rejects unknown balance, unknown cost, pool, and maint for color', () {
      final missingTotal = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'pages': 20,
          'need_pages': 10,
        },
        kind: AiKind.color,
      );
      expect(missingTotal.quota, isNull);
      expect(missingTotal.hasClearQuota, isFalse);
      expect(missingTotal.canRequest, isFalse);

      final quotaOnlyNoTotal = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 100,
          'pages': 20,
        },
        kind: AiKind.color,
      );
      expect(quotaOnlyNoTotal.quota, isNull);
      expect(quotaOnlyNoTotal.canRequest, isFalse);

      final negativeTotal = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': -1,
          'pages': 20,
        },
        kind: AiKind.color,
      );
      expect(negativeTotal.hasClearQuota, isFalse);
      expect(negativeTotal.canRequest, isFalse);

      final zeroPagesAndNeed = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 100,
          'pages': 0,
          'need_pages': 0,
        },
        kind: AiKind.color,
      );
      expect(zeroPagesAndNeed.hasClearCost, isFalse);
      expect(zeroPagesAndNeed.canRequest, isFalse);

      final pool = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'total': 100,
          'pages': 20,
          'need_pages': 20,
        },
        kind: AiKind.color,
      );
      expect(pool.canRequest, isFalse);

      final maint = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'maint',
          'total': 100,
          'pages': 20,
          'need_pages': 20,
        },
        kind: AiKind.color,
      );
      expect(maint.canRequest, isFalse);
    });
  });

  group('Real ok:0, login:1 and safe err feedback parsing', () {
    test('maps ok:0, login:1 and NO_LOGIN to AiTaskState.login without false positives',
        () {
      for (final kind in AiKind.values) {
        final loginOnly = AiFeatureStatus.fromJson(
          const <String, dynamic>{'ok': 0, 'login': 1},
          kind: kind,
        );
        expect(loginOnly.ok, isFalse);
        expect(loginOnly.state, AiTaskState.login);
        expect(loginOnly.canRequest, isFalse);
        expect(loginOnly.error, isNull);

        final loginWithMsg = AiFeatureStatus.fromJson(
          const <String, dynamic>{'ok': 0, 'login': 1, 'err': '请先登录后操作'},
          kind: kind,
        );
        expect(loginWithMsg.ok, isFalse);
        expect(loginWithMsg.state, AiTaskState.login);
        expect(loginWithMsg.message, '请先登录后操作');
        expect(loginWithMsg.error, isNull);
        expect(loginWithMsg.canRequest, isFalse);

        final noLoginCode = AiFeatureStatus.fromJson(
          const <String, dynamic>{'ok': false, 'state': 'login', 'err': 'NO_LOGIN'},
          kind: kind,
        );
        expect(noLoginCode.state, AiTaskState.login);
        expect(noLoginCode.message, isNull);
        expect(noLoginCode.error, isNull);
        expect(noLoginCode.canRequest, isFalse);
      }

      // ok: 1 with login: 1 and valid state must NOT be misclassified as login required.
      final okWithLoginFlag = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'login': 1,
          'state': 'none',
          'quota': 50,
          'pages': 10,
        },
        kind: AiKind.translation,
      );
      expect(okWithLoginFlag.ok, isTrue);
      expect(okWithLoginFlag.state, AiTaskState.none);
      expect(okWithLoginFlag.canRequest, isTrue);
    });

    test('sanitizes err feedback and blocks canRequest whenever ok is 0', () {
      final plainErr = AiFeatureStatus.fromJson(
        const <String, dynamic>{'ok': 0, 'err': '当前余额不足'},
        kind: AiKind.color,
      );
      expect(plainErr.ok, isFalse);
      expect(plainErr.state, AiTaskState.unavailable);
      expect(plainErr.error, '当前余额不足');
      expect(plainErr.canRequest, isFalse);

      final taggedErr = AiFeatureStatus.fromJson(
        const <String, dynamic>{'ok': 0, 'err': '<b>余额\r\n不足</b>\t'},
        kind: AiKind.translation,
      );
      expect(taggedErr.error, '余额 不足');

      final htmlDocErr = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 0,
          'err': '<!DOCTYPE html><html><script>alert(1)</script></html>',
        },
        kind: AiKind.color,
      );
      expect(htmlDocErr.error, '服务返回异常，请稍后重试');

      final cookieLeakErr = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 0,
          'err': 'Set-Cookie: phpsessid=secret_token_value',
        },
        kind: AiKind.color,
      );
      expect(cookieLeakErr.error, '服务返回异常，请稍后重试');

      final longErr = AiFeatureStatus.fromJson(
        <String, dynamic>{'ok': 0, 'err': 'A' * 300},
        kind: AiKind.translation,
      );
      expect(longErr.error, isNotNull);
      expect(longErr.error!.length, lessThanOrEqualTo(161));
      expect(longErr.error!.endsWith('…'), isTrue);

      final okZeroEvenWithNumbers = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 0,
          'state': 'none',
          'total': 100,
          'pages': 10,
          'err': '请求被拒绝',
        },
        kind: AiKind.color,
      );
      expect(okZeroEvenWithNumbers.ok, isFalse);
      expect(okZeroEvenWithNumbers.error, '请求被拒绝');
      expect(okZeroEvenWithNumbers.canRequest, isFalse);
    });
  });

  group('AiReaderScope widget flows with real site payloads (offline)', () {
    testWidgets(
      'color real payload displays total balance and need_pages cost, requiring explicit confirmation',
      (WidgetTester tester) async {
        final client = _FakeQuotaAiClient();
        client.onStatus = (AiKind kind, int _) async => const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'total': 80,
              'pages': 24,
              'need_pages': 10,
              'done_pages': 14,
            };
        client.onRequest = (AiKind kind, String? _, bool _) async =>
            const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'total': 70,
              'pages': 24,
              'done_pages': 24,
            };
        client.onResult = (AiKind kind, int _) async => const <String, dynamic>{
              'ok': 1,
              'pages': <String, dynamic>{
                'data/777/01.jpg': <String, dynamic>{
                  'url': 'https://cdn.example/c01.jpg',
                },
              },
            };

        await tester.pumpWidget(_buildScopeApp(client: client));
        expect(client.statusCalls, 0);
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        // Opening the panel performs one read-only status query per available feature, zero results/requests.
        expect(client.colorStatusCalls, 1);
        expect(client.translationStatusCalls, 1);
        expect(client.resultCalls, 0);
        expect(client.requestCalls, 0);

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_color')));
        await tester.pumpAndSettle();

        expect(client.statusCalls, 3);
        expect(client.requestCalls, 0);
        expect(find.textContaining('剩余额度 80'), findsOneWidget);
        expect(
          find.textContaining('剩余额度 80 · 进度 14/24 页 · 需要消耗 10'),
          findsOneWidget,
        );
        expect(find.textContaining('/80'), findsNothing);

        // Open confirmation dialog and cancel -> still zero request calls.
        final requestColorBtn = find.byKey(const ValueKey<String>('ai_request_color'));
        await tester.ensureVisible(requestColorBtn);
        await tester.tap(requestColorBtn);
        await tester.pumpAndSettle();
        expect(find.text('确认发起AI 上色'), findsOneWidget);
        expect(find.textContaining('漫画页数：24 页'), findsOneWidget);
        expect(find.textContaining('已完成：14 页'), findsOneWidget);
        expect(find.textContaining('本次消耗：10'), findsOneWidget);
        expect(find.textContaining('当前剩余额度：80'), findsOneWidget);
        expect(find.textContaining('漫画页数：80 页'), findsNothing);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);

        // Confirm explicitly -> triggers exactly one request.
        await tester.ensureVisible(requestColorBtn);
        await tester.tap(requestColorBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(client.requestedKinds, <AiKind>[AiKind.color]);
        expect(client.resultCalls, 1);
      },
    );

    testWidgets(
      'blocks insufficient balance for both color (need_pages=0 -> pages) and translation (no done_pages subtraction)',
      (WidgetTester tester) async {
        final client = _FakeQuotaAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'none',
                'total': 15,
                'pages': 24,
                'need_pages': 0,
                'done_pages': 14,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 10,
              'pages': 20,
              'done_pages': 15,
            };
          };

        await tester.pumpWidget(_buildScopeApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_color')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('ai_request_color')),
          findsNothing,
        );
        expect(
          find.textContaining('剩余额度不足（需要 24，剩余 15）'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsNothing,
        );
        expect(
          find.textContaining('剩余额度不足（需要 20，剩余 10）'),
          findsOneWidget,
        );
        expect(client.requestCalls, 0);
      },
    );

    testWidgets(
      'shows login prompt on real ok:0, login:1 even when local loggedIn is true and surfaces request err safely',
      (WidgetTester tester) async {
        var trStatusStep = 0;
        var loginCalls = 0;
        final client = _FakeQuotaAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': 20,
                'done_pages': 20,
                'total': 50,
              };
            }
            trStatusStep++;
            if (trStatusStep <= 2) {
              return const <String, dynamic>{'ok': 0, 'login': 1};
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 50,
              'pages': 20,
            };
          }
          ..onRequest = (AiKind kind, String? _, bool _) async =>
              const <String, dynamic>{
                'ok': 0,
                'err': '<b>服务器繁忙\n请稍后再试</b>',
              };

        await tester.pumpWidget(
          _buildScopeApp(
            client: client,
            isLoggedIn: () => true,
            loginLauncher: (BuildContext _) async {
              loginCalls++;
              return true;
            },
          ),
        );
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();

        expect(find.text('状态：需要登录'), findsOneWidget);
        expect(find.text('去登录'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsNothing,
        );
        expect(client.requestCalls, 0);

        // After login refresh, status returns valid quota & pages -> still no auto-request.
        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        expect(loginCalls, 1);
        expect(client.requestCalls, 0);
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsOneWidget,
        );

        // Explicit confirmation -> request returns ok:0 with err -> safely displayed.
        final requestTranslationBtn =
            find.byKey(const ValueKey<String>('ai_request_translation'));
        await tester.ensureVisible(requestTranslationBtn);
        await tester.tap(requestTranslationBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(find.text('服务器繁忙 请稍后再试'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(requestTranslationBtn, findsNothing);

        // Retry refreshes status; if request returns ok:0, login:1 -> shows login prompt.
        client.onRequest =
            (AiKind kind, String? _, bool _) async => const <String, dynamic>{
              'ok': 0,
              'login': 1,
            };
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(requestTranslationBtn);
        await tester.tap(requestTranslationBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 2);
        expect(find.text('状态：需要登录'), findsOneWidget);
        expect(find.text('去登录'), findsOneWidget);
        expect(requestTranslationBtn, findsNothing);
      },
    );

    testWidgets(
      'blocks incomplete pool info, maint, and unknown balance states in UI without calling request',
      (WidgetTester tester) async {
        final client = _FakeQuotaAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              // Pool payload missing required need/got progress fields -> must disable contribution.
              return const <String, dynamic>{
                'ok': 1,
                'state': 'pool',
                'total': 100,
                'pages': 20,
                'need_pages': 20,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'maint',
              'quota': 100,
              'pages': 20,
            };
          };

        await tester.pumpWidget(_buildScopeApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_color')));
        await tester.pumpAndSettle();
        expect(find.textContaining('众筹进度、风格或额度信息不明确'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_request_color')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_pool_contribute_color')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        expect(find.text('状态：维护中'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsNothing,
        );
        expect(client.requestCalls, 0);
      },
    );
  });
}
