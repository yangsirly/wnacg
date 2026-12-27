import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _PoolRecordClient implements AiReaderClient {
  final int aid;
  int colorStatusCalls = 0;
  int translationStatusCalls = 0;
  int resultCalls = 0;
  int requestCalls = 0;
  final List<AiKind> requestedKinds = <AiKind>[];
  final List<String?> requestedStyles = <String?>[];
  final List<bool> requestedPools = <bool>[];

  Future<Map<String, dynamic>> Function(AiKind kind)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind)? onResult;

  _PoolRecordClient(this.aid);

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    if (kind == AiKind.color) {
      colorStatusCalls++;
    } else {
      translationStatusCalls++;
    }
    final handler = onStatus;
    if (handler != null) {
      return handler(kind);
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
    requestedStyles.add(style);
    requestedPools.add(pool);
    final handler = onRequest;
    if (handler != null) {
      return handler(kind, style, pool);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'pool',
    });
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    resultCalls++;
    final handler = onResult;
    if (handler != null) {
      return handler(kind);
    }
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'pages': <String, dynamic>{},
    });
  }

  @override
  void close() {}
}

const List<Map<String, dynamic>> _styles = <Map<String, dynamic>>[
  <String, dynamic>{
    'key': 'default',
    'label': '厚涂（默认）',
    'short': '厚涂',
    'desc': '色彩饱满',
  },
  <String, dynamic>{
    'key': 'lighting',
    'label': '光影',
    'short': '光影',
    'desc': '层次光影',
  },
];

String _keyFn(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

void main() {
  group('Panel-open read-only color status & switch-OFF hard guards', () {
    testWidgets(
      'sends zero requests before panel open, queries color status once on open with switch OFF, shows pool details, and never fetches result or polls',
      (WidgetTester tester) async {
        var clientCreated = 0;
        late _PoolRecordClient client;
        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5001,
              pollInterval: const Duration(milliseconds: 30),
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (int aid) {
                clientCreated++;
                return client = _PoolRecordClient(aid)
                  ..onStatus = (AiKind kind) async {
                    if (kind == AiKind.color) {
                      return const <String, dynamic>{
                        'ok': 1,
                        'state': 'pool',
                        'style': 'lighting',
                        'styles': _styles,
                        'need': 20,
                        'got': 12,
                        'mine': 3,
                        'days': 2,
                        'free': 2,
                        'paid': 3,
                        'total': 5,
                        'eligible': 1,
                        'new_account_wait': 0,
                        'vip_days': 30,
                        'vip_day_rate': 10,
                      };
                    }
                    throw StateError('Unexpected translation status query');
                  };
              },
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        // Normal reading before opening AI panel: zero client creation and zero requests.
        await tester.pump(const Duration(milliseconds: 100));
        expect(clientCreated, 0);
        expect(latest!.enabled, isFalse);

        // Open AI panel -> exactly one read-only mcolor_status query.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        expect(clientCreated, 1);
        expect(client.colorStatusCalls, 1);
        expect(client.translationStatusCalls, 1);
        expect(client.resultCalls, 0);
        expect(client.requestCalls, 0);
        expect(latest!.colorEnabled, isFalse);
        expect(latest!.translationEnabled, isFalse);

        // Displays crowdfunding progress, remaining, contributed, days, and balance with switch OFF.
        expect(find.text('状态：众筹池'), findsOneWidget);
        expect(find.textContaining('剩余额度 5（免费 2+兑换 3）'), findsOneWidget);
        expect(find.textContaining('众筹 12/20 页'), findsOneWidget);
        expect(find.textContaining('还差 8 页'), findsOneWidget);
        expect(find.textContaining('已投 3 页'), findsOneWidget);
        expect(find.textContaining('2 天内凑满'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_pool_contribute_color')),
          findsOneWidget,
        );
        // Never shows VIP redeem/exchange controls.
        expect(find.textContaining('换 1 天'), findsNothing);
        expect(find.text('兑换'), findsNothing);

        // Waiting while switch is OFF must never poll or fetch result.
        await tester.pump(const Duration(milliseconds: 200));
        expect(client.colorStatusCalls, 1);
        expect(client.resultCalls, 0);
        expect(client.requestCalls, 0);
      },
    );

    testWidgets(
      'switch OFF never fetches result/images or polls even when server status is done or running',
      (WidgetTester tester) async {
        var serverState = 'done';
        final client = _PoolRecordClient(5002)
          ..onStatus = (AiKind kind) async {
            if (serverState == 'done') {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': 12,
                'done_pages': 12,
                'total': 10,
                'pages_embedded_ignored': 1,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'running',
              'pages': 12,
              'done_pages': 4,
              'total': 10,
            };
          };

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5002,
              pollInterval: const Duration(milliseconds: 30),
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        expect(client.colorStatusCalls, 1);
        expect(client.resultCalls, 0);
        expect(latest!.colorPages, isEmpty);
        expect(find.textContaining('开启开关后加载上色页'), findsOneWidget);

        // Switch server to running and manually refresh while switch is still OFF -> zero polling & zero result.
        serverState = 'running';
        await tester.tap(find.byTooltip('刷新状态'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));

        expect(client.colorStatusCalls, 2);
        expect(client.resultCalls, 0);
        expect(client.requestCalls, 0);
        expect(latest!.colorPages, isEmpty);
      },
    );
  });

  group('Explicit manual color crowdfunding contribution & initiation', () {
    testWidgets(
      'contributes to existing pool with switch OFF after secondary confirmation showing cost, quota, style, and auto-queue notice; filling pool does not auto-enable or poll',
      (WidgetTester tester) async {
        final client = _PoolRecordClient(5010)
          ..onStatus = (AiKind kind) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'pool',
              'style': 'lighting',
              'styles': _styles,
              'need': 20,
              'got': 16,
              'mine': 2,
              'days': 3,
              'free': 2,
              'paid': 8,
              'total': 10,
              'eligible': 1,
              'new_account_wait': 0,
            };
          }
          ..onRequest = (AiKind kind, String? style, bool pool) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'queued',
              'finished': 1,
              'style': 'lighting',
              'styles': _styles,
              'ahead': 1,
              'eta': 120,
              'total': 6,
              'free': 0,
              'paid': 6,
            };
          };

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5010,
              pollInterval: const Duration(milliseconds: 30),
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Expected contribution cost = min(total=10, remaining=4) = 4 pages.
        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        expect(find.text('投入众筹 4 页'), findsOneWidget);

        // Open confirmation dialog and cancel -> zero POST requests.
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        final dialog = find.byType(AlertDialog);
        expect(find.text('确认投入上色众筹'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_pool_confirm_scroll')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('风格：光影（已锁定）')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('当前余额：10 页（免费 2+兑换 8）')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('预计投入：4 页')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('预计剩余：6 页')),
          findsOneWidget,
        );
        // Balance not exhausted (6 left) -> no exhaustion warning.
        expect(
          find.byKey(const ValueKey<String>('ai_pool_exhaust_warning')),
          findsNothing,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('实际扣除额度以提交时为准')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('凑满目标后自动进入上色排队')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialog, matching: find.textContaining('不支持兑换')),
          findsOneWidget,
        );

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);

        // Open again and confirm -> performs read-only re-verification then sends pool=true, style=null.
        final statusCallsBeforeConfirm = client.colorStatusCalls;
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();

        expect(client.colorStatusCalls, statusCallsBeforeConfirm + 1);
        expect(client.requestCalls, 1);
        expect(client.requestedKinds, <AiKind>[AiKind.color]);
        expect(client.requestedPools, <bool>[true]);
        expect(client.requestedStyles, <String?>[null]);
        expect(latest!.colorStatus.state, AiTaskState.queued);
        expect(find.textContaining('已凑满额度，已自动加入 AI 上色队列'), findsOneWidget);

        // Because display switch is OFF, must NOT auto-enable, fetch result, or poll!
        expect(latest!.colorEnabled, isFalse);
        final statusCallsAfter = client.colorStatusCalls;
        await tester.pump(const Duration(milliseconds: 150));
        expect(client.colorStatusCalls, statusCallsAfter);
        expect(client.resultCalls, 0);
      },
    );

    testWidgets(
      'initiates new crowdfunding pool from none state with chosen style when 1 <= total < needPages',
      (WidgetTester tester) async {
        final client = _PoolRecordClient(5011)
          ..onStatus = (AiKind kind) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'style': 'default',
              'styles': _styles,
              'pages': 20,
              'need_pages': 20,
              'free': 2,
              'paid': 3,
              'total': 5,
              'pool_days': 3,
              'eligible': 1,
              'new_account_wait': 0,
            };
          }
          ..onRequest = (AiKind kind, String? style, bool pool) async {
            return <String, dynamic>{
              'ok': 1,
              'state': 'pool',
              'style': style ?? 'default',
              'styles': _styles,
              'need': 20,
              'got': 5,
              'mine': 5,
              'days': 3,
              'contributed': 5,
              'free': 0,
              'paid': 0,
              'total': 0,
            };
          };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5011,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Can pick style even while color display switch is OFF before initiating pool.
        final lightingChip =
            find.byKey(const ValueKey<String>('ai_color_style_lighting'));
        await tester.ensureVisible(lightingChip);
        await tester.tap(lightingChip);
        await tester.pumpAndSettle();

        final initBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        expect(find.text('发起众筹（投入 5 页）'), findsOneWidget);
        await tester.ensureVisible(initBtn);
        await tester.tap(initBtn);
        await tester.pumpAndSettle();

        expect(find.text('确认发起上色众筹'), findsOneWidget);
        expect(find.textContaining('风格：光影'), findsOneWidget);
        expect(find.textContaining('当前余额：5 页（免费 2+兑换 3）'), findsOneWidget);
        expect(find.textContaining('预计投入：5 页'), findsOneWidget);
        expect(find.textContaining('预计剩余：0 页'), findsOneWidget);
        // Balance exhausted (5/5 -> 0 remaining) -> explicit warning must appear.
        expect(
          find.byKey(const ValueKey<String>('ai_pool_exhaust_warning')),
          findsOneWidget,
        );
        expect(find.textContaining('本次将用尽当前全部可用上色额度'), findsOneWidget);
        expect(find.textContaining('实际扣除额度以提交时为准'), findsOneWidget);

        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(client.requestedPools, <bool>[true]);
        expect(client.requestedStyles, <String?>['lighting']);
        expect(find.text('状态：众筹池'), findsOneWidget);
        expect(find.textContaining('已投入 5 页至众筹上色'), findsOneWidget);
        expect(find.textContaining('众筹 5/20 页'), findsOneWidget);
        expect(find.textContaining('还差 15 页'), findsOneWidget);
        expect(find.textContaining('已投 5 页'), findsOneWidget);
        // Balance is now 0 -> contribute button disappears cleanly.
        expect(initBtn, findsNothing);
      },
    );

    testWidgets(
      'contributes to existing pool with switch ON and starts bounded polling when pool fills and queues',
      (WidgetTester tester) async {
        var pollStatusCalls = 0;
        final client = _PoolRecordClient(5012)
          ..onStatus = (AiKind kind) async {
            if (kind == AiKind.translation) {
              return const <String, dynamic>{'ok': 1, 'state': 'none'};
            }
            pollStatusCalls++;
            // Call 1: panel open; Call 2: switch ON; Call 3: pre-POST read-only re-verify.
            if (pollStatusCalls <= 3) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'pool',
                'style': 'lighting',
                'styles': _styles,
                'need': 20,
                'got': 18,
                'mine': 0,
                'days': 3,
                'free': 2,
                'paid': 0,
                'total': 2,
                'eligible': 1,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'style': 'lighting',
              'styles': _styles,
              'pages': 20,
              'done_pages': 20,
              'total': 0,
            };
          }
          ..onRequest = (AiKind kind, String? style, bool pool) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'queued',
              'finished': 1,
              'style': 'lighting',
              'styles': _styles,
              'ahead': 1,
              'eta': 60,
              'total': 0,
            };
          }
          ..onResult = (AiKind kind) async {
            return const <String, dynamic>{
              'ok': 1,
              'pages': <String, dynamic>{
                'data/5012/01.jpg': <String, dynamic>{
                  'url': 'https://img4.wnimg2.cfd/data/color/5012/01.webp',
                },
              },
            };
          };

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5012,
              pollInterval: const Duration(milliseconds: 30),
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Turn ON color display switch first.
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();
        expect(latest!.colorEnabled, isTrue);

        // Manually contribute 2 pages -> fills pool and enters queued -> polls to done & loads result.
        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认投入'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        expect(client.requestCalls, 1);
        expect(client.requestedPools, <bool>[true]);
        expect(client.requestedStyles, <String?>[null]);
        expect(latest!.colorStatus.state, AiTaskState.queued);

        // Polling advances queued -> done and fetches result while switch is ON.
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(latest!.colorStatus.state, AiTaskState.done);
        expect(client.resultCalls, 1);
        expect(latest!.colorPages, hasLength(1));
      },
    );
  });

  group('Strict disable guards: missing info, quota, eligibility, expired, cross-session, re-entry & timeout',
      () {
    test('unit guards reject missing info, zero quota, ineligible, maint, and allow paid-only override',
        () {
      // Missing got -> blocked.
      final missingGot = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'need': 20,
          'total': 5,
        },
        kind: AiKind.color,
      );
      expect(missingGot.canContributeColorPool, isFalse);

      // Missing need -> blocked.
      final missingNeed = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'got': 10,
          'total': 5,
        },
        kind: AiKind.color,
      );
      expect(missingNeed.canContributeColorPool, isFalse);

      // Ambiguous locked multi-style without style -> blocked.
      final missingLockedStyle = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'need': 20,
          'got': 10,
          'total': 5,
          'styles': _styles,
        },
        kind: AiKind.color,
      );
      expect(missingLockedStyle.hasClearColorPoolStyle, isFalse);
      expect(missingLockedStyle.canContributeColorPool, isFalse);

      // Zero quota -> blocked.
      final zeroQuota = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'need': 20,
          'got': 10,
          'total': 0,
        },
        kind: AiKind.color,
      );
      expect(zeroQuota.canContributeColorPool, isFalse);

      // Ineligible without paid-only quota -> blocked.
      final ineligibleFree = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'need': 20,
          'got': 10,
          'free': 2,
          'paid': 0,
          'total': 2,
          'eligible': 0,
        },
        kind: AiKind.color,
      );
      expect(ineligibleFree.isColorPoolEligibilityBlocked, isTrue);
      expect(ineligibleFree.canContributeColorPool, isFalse);

      // New account wait WITH paid-only quota -> allowed for exact min(paid, remaining).
      final paidOnlyNewAcc = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'need': 20,
          'got': 17,
          'free': 0,
          'paid': 5,
          'total': 5,
          'eligible': 0,
          'new_account_wait': 1,
        },
        kind: AiKind.color,
      );
      expect(paidOnlyNewAcc.colorPoolContributionCost, 3);
      expect(paidOnlyNewAcc.isColorPoolEligibilityBlocked, isFalse);
      expect(paidOnlyNewAcc.canContributeColorPool, isTrue);

      // Top-level maint=1 -> blocked.
      final maintPool = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'maint': 1,
          'style': 'default',
          'need': 20,
          'got': 10,
          'total': 5,
        },
        kind: AiKind.color,
      );
      expect(maintPool.canContributeColorPool, isFalse);
    });

    testWidgets(
      'blocks contribution when snapshot expires while confirmation dialog is open (zero POST)',
      (WidgetTester tester) async {
        var now = DateTime(2026, 12, 14, 12, 0, 0);
        final client = _PoolRecordClient(5020)
          ..onStatus = (AiKind kind) async => const <String, dynamic>{
                'ok': 1,
                'state': 'pool',
                'style': 'default',
                'styles': _styles,
                'need': 20,
                'got': 10,
                'total': 4,
                'eligible': 1,
              };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5020,
              colorStatusMaxAge: const Duration(seconds: 60),
              now: () => now,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        // Advance clock past TTL while dialog is open!
        now = now.add(const Duration(seconds: 61));

        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 0);
        expect(find.textContaining('众筹状态已过期'), findsAtLeastNWidgets(1));
        expect(
          find.byKey(const ValueKey<String>('ai_pool_refresh_color')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'blocks cross-session (logout/re-login or mirror switch) contribution while confirmation dialog is open (zero POST)',
      (WidgetTester tester) async {
        var loggedIn = true;
        final client = _PoolRecordClient(5021)
          ..onStatus = (AiKind kind) async => const <String, dynamic>{
                'ok': 1,
                'state': 'pool',
                'style': 'default',
                'styles': _styles,
                'need': 20,
                'got': 10,
                'total': 4,
                'eligible': 1,
              };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5021,
              pageKey: _keyFn,
              isLoggedIn: () => loggedIn,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        // Simulate account logout + re-login as another account while dialog is open.
        loggedIn = false;
        loginEvent.value++;
        await tester.pump();
        loggedIn = true;
        loginEvent.value++;
        await tester.pump();

        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);

        // Also test host/mirror switch while dialog is open.
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        hostEvent.value++;
        await tester.pump();

        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);
      },
    );

    testWidgets(
      'prevents re-entry and duplicate charge on timeout without auto-retry until explicit refresh',
      (WidgetTester tester) async {
        final pendingPost = Completer<Map<String, dynamic>>();
        var serverAfterTimeout = const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'styles': _styles,
          'need': 20,
          'got': 10,
          'mine': 0,
          'total': 4,
          'eligible': 1,
        };
        final client = _PoolRecordClient(5022)
          ..onStatus = (AiKind kind) async {
            return serverAfterTimeout;
          }
          ..onRequest = (AiKind kind, String? style, bool pool) {
            return pendingPost.future;
          };

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5022,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认投入'));
        await tester.pump();

        // While POST is in-flight, contribute button is hidden (anti-reentry) and only 1 POST sent.
        expect(client.requestCalls, 1);
        expect(contributeBtn, findsNothing);

        // Complete with timeout error -> state transitions to unknown, ZERO automatic retries!
        pendingPost.completeError(TimeoutException('timed out'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(latest!.colorStatus.state, AiTaskState.unknown);
        expect(latest!.colorStatus.canContributeColorPool, isFalse);
        expect(find.textContaining('投入结果未知'), findsOneWidget);
        expect(contributeBtn, findsNothing);

        // Wait to confirm zero background retry.
        await tester.pump(const Duration(milliseconds: 200));
        expect(client.requestCalls, 1);

        // Explicit manual refresh reconciles updated server pool state (user already charged).
        serverAfterTimeout = const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'styles': _styles,
          'need': 20,
          'got': 14,
          'mine': 4,
          'total': 0,
          'eligible': 1,
        };
        await tester.tap(find.text('刷新状态'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(latest!.colorStatus.state, AiTaskState.pool);
        expect(find.textContaining('众筹 14/20 页'), findsOneWidget);
        expect(find.textContaining('已投 4 页'), findsOneWidget);
        expect(contributeBtn, findsNothing);
      },
    );

    testWidgets(
      'confirmation dialog scrolls cleanly with zero overflow on narrow 320x480 screen and 1.8x large text scale with balance exhaustion warning',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 480);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final client = _PoolRecordClient(5023)
          ..onStatus = (AiKind kind) async => const <String, dynamic>{
                'ok': 1,
                'state': 'pool',
                'style': 'lighting',
                'styles': _styles,
                'need': 20,
                'got': 12,
                'mine': 1,
                'days': 3,
                'free': 2,
                'paid': 2,
                'total': 4,
                'eligible': 1,
              };

        await tester.pumpWidget(
          MaterialApp(
            builder: (BuildContext context, Widget? child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.8),
              ),
              child: child!,
            ),
            home: AiReaderScope(
              aid: 5023,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final scrollFinder =
            find.byKey(const ValueKey<String>('ai_pool_confirm_scroll'));
        expect(scrollFinder, findsOneWidget);
        expect(find.textContaining('当前余额：4 页'), findsOneWidget);
        expect(find.textContaining('预计投入：4 页'), findsOneWidget);
        expect(find.textContaining('预计剩余：0 页'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_pool_exhaust_warning')),
          findsOneWidget,
        );

        // Scroll inside dialog content to verify smooth scrolling with zero overflow.
        await tester.drag(scrollFinder, const Offset(0, -120));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Action buttons remain anchored and tappable; cancelling sends 0 POST.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);
      },
    );

    testWidgets(
      'pre-POST read-only re-verification stops submission when balance, progress, style, or state changed and requires re-confirmation',
      (WidgetTester tester) async {
        var serverStatus = const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'lighting',
          'styles': _styles,
          'need': 20,
          'got': 12,
          'mine': 0,
          'days': 3,
          'free': 2,
          'paid': 4,
          'total': 6,
          'eligible': 1,
        };
        final client = _PoolRecordClient(5024)
          ..onStatus = (AiKind kind) async {
            return serverStatus;
          }
          ..onRequest = (AiKind kind, String? style, bool pool) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'pool',
              'style': 'lighting',
              'styles': _styles,
              'need': 20,
              'got': 18,
              'mine': 2,
              'days': 3,
              'contributed': 2,
              'free': 0,
              'paid': 0,
              'total': 0,
            };
          };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5024,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        expect(find.textContaining('当前余额：6 页'), findsOneWidget);
        expect(find.textContaining('预计投入：6 页'), findsOneWidget);

        // 1. Server balance & progress changed while user was reading the confirmation dialog.
        serverStatus = const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'lighting',
          'styles': _styles,
          'need': 20,
          'got': 16,
          'mine': 0,
          'days': 3,
          'free': 2,
          'paid': 0,
          'total': 2,
          'eligible': 1,
        };

        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();

        // Must NOT send POST; must update UI to latest progress/balance and require re-confirmation.
        expect(client.requestCalls, 0);
        expect(client.colorStatusCalls, 2);
        expect(find.textContaining('已停止投入'), findsOneWidget);
        expect(find.textContaining('众筹 16/20 页'), findsOneWidget);
        expect(find.textContaining('投入众筹 2 页'), findsOneWidget);

        // 2. Server style changed on re-verify -> still blocks POST.
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        serverStatus = const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'styles': _styles,
          'need': 20,
          'got': 16,
          'mine': 0,
          'days': 3,
          'free': 2,
          'paid': 0,
          'total': 2,
          'eligible': 1,
        };
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);
        expect(find.textContaining('已停止投入'), findsOneWidget);

        // 3. Re-confirm when state matches -> succeeds with exactly 1 POST.
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        expect(find.textContaining('风格：厚涂（默认）（已锁定）'), findsOneWidget);
        expect(find.textContaining('预计投入：2 页'), findsOneWidget);
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 1);
      },
    );

    testWidgets(
      'pre-POST read-only re-verification failure or already-queued server state never auto-POSTs',
      (WidgetTester tester) async {
        var failVerify = false;
        var alreadyQueued = false;
        final client = _PoolRecordClient(5025)
          ..onStatus = (AiKind kind) async {
            if (failVerify) {
              throw TimeoutException('status verify timed out');
            }
            if (alreadyQueued) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'queued',
                'style': 'default',
                'styles': _styles,
                'ahead': 2,
                'eta': 120,
                'total': 5,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'pool',
              'style': 'default',
              'styles': _styles,
              'need': 20,
              'got': 15,
              'mine': 0,
              'days': 3,
              'total': 5,
              'eligible': 1,
            };
          };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5025,
              pollInterval: const Duration(milliseconds: 30),
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        // Fail pre-POST read-only verification -> ZERO POST, ZERO retry.
        failVerify = true;
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);
        expect(find.textContaining('核对最新众筹状态失败，未提交投入'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 120));
        expect(client.requestCalls, 0);

        // Recover via manual refresh, then server transitions to queued before confirm.
        failVerify = false;
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();

        alreadyQueued = true;
        await tester.tap(find.text('确认投入'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);
        expect(find.textContaining('已停止投入（未扣费）'), findsOneWidget);
        // Switch is OFF -> still zero result calls and zero polling.
        final callsNow = client.colorStatusCalls;
        await tester.pump(const Duration(milliseconds: 120));
        expect(client.colorStatusCalls, callsNow);
        expect(client.resultCalls, 0);
      },
    );

    testWidgets(
      'blocks POST if book (aid) switches or logout occurs during in-flight pre-POST read-only re-verification',
      (WidgetTester tester) async {
        var currentAid = 5026;
        late StateSetter setHostState;
        final pendingVerify = Completer<Map<String, dynamic>>();
        var statusCall = 0;
        final clients = <int, _PoolRecordClient>{};

        _PoolRecordClient makeClient(int aid) {
          final client = _PoolRecordClient(aid)
            ..onStatus = (AiKind kind) {
              if (kind == AiKind.translation) {
                return Future<Map<String, dynamic>>.value(
                  const <String, dynamic>{'ok': 1, 'state': 'none'},
                );
              }
              statusCall++;
              if (statusCall == 1) {
                return Future<Map<String, dynamic>>.value(
                  const <String, dynamic>{
                    'ok': 1,
                    'state': 'pool',
                    'style': 'default',
                    'styles': _styles,
                    'need': 20,
                    'got': 10,
                    'total': 4,
                    'eligible': 1,
                  },
                );
              }
              return pendingVerify.future;
            };
          clients[aid] = client;
          return client;
        }

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                setHostState = setState;
                return AiReaderScope(
                  aid: currentAid,
                  pageKey: _keyFn,
                  isLoggedIn: () => true,
                  clientFactory: makeClient,
                  child: Scaffold(
                    appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                    body: const SizedBox.shrink(),
                  ),
                );
              },
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final contributeBtn =
            find.byKey(const ValueKey<String>('ai_pool_contribute_color'));
        await tester.ensureVisible(contributeBtn);
        await tester.tap(contributeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认投入'));
        await tester.pump();

        // Pre-POST read-only status verify is now in-flight; switch to another book.
        setHostState(() {
          currentAid = 5027;
        });
        await tester.pump();

        pendingVerify.complete(const <String, dynamic>{
          'ok': 1,
          'state': 'pool',
          'style': 'default',
          'styles': _styles,
          'need': 20,
          'got': 10,
          'total': 4,
          'eligible': 1,
        });
        await tester.pumpAndSettle();

        // Zero POST on both old and new book.
        expect(clients[5026]!.requestCalls, 0);
        expect(clients[5027], isNull);
      },
    );
  });

  group('Cross-team translationAvailable=false propagation', () {
    testWidgets(
      'hides translation row and labels, sends zero translation requests, and keeps AI coloring & crowdfunding working on 320px viewport',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final client = _PoolRecordClient(5030)
          ..onStatus = (AiKind kind) async {
            if (kind == AiKind.translation) {
              throw StateError('Translation must NEVER be requested when translationAvailable=false');
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'pool',
              'style': 'lighting',
              'styles': _styles,
              'need': 20,
              'got': 15,
              'mine': 1,
              'days': 2,
              'free': 2,
              'paid': 0,
              'total': 2,
              'eligible': 1,
            };
          };

        AiReaderState? latest;
        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 5030,
              translationAvailable: false,
              pageKey: _keyFn,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                body: Builder(
                  builder: (BuildContext context) {
                    latest = AiReaderScope.of(context);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        );

        expect(latest!.translationAvailable, isFalse);

        // Button tooltip hides translation wording.
        final btn = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(AiReaderButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(btn.tooltip, 'AI 上色');
        expect(btn.tooltip, isNot(contains('翻译')));

        // Open panel -> title is 'AI 上色', translation row & controls completely hidden.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('AI 翻译与上色'), findsNothing);
        expect(find.text('AI 翻译'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
          findsNothing,
        );
        expect(find.text('译文字体'), findsNothing);

        // Color card & crowdfunding controls remain fully functional.
        expect(find.byKey(const ValueKey<String>('ai_switch_color')), findsOneWidget);
        expect(find.textContaining('众筹 15/20 页'), findsOneWidget);
        expect(find.textContaining('还差 5 页'), findsOneWidget);
        expect(find.textContaining('已投 1 页'), findsOneWidget);
        expect(find.text('投入众筹 2 页'), findsOneWidget);

        // Header refresh never touches translation.
        await tester.tap(find.byTooltip('刷新状态'));
        await tester.pumpAndSettle();
        expect(client.translationStatusCalls, 0);
        expect(client.colorStatusCalls, 2);
      },
    );

    testWidgets(
      'dynamically switching translationAvailable from true to false stops translation polling and clears translation boxes while preserving color',
      (WidgetTester tester) async {
        var translationAvailable = true;
        late StateSetter setHostState;
        AiReaderState? latest;

        final client = _PoolRecordClient(5031)
          ..onStatus = (AiKind kind) async {
            if (kind == AiKind.translation) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'queued',
                'pages': 10,
                'quota': 50,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 10,
              'done_pages': 10,
              'total': 10,
            };
          }
          ..onResult = (AiKind kind) async => const <String, dynamic>{
                'ok': 1,
                'pages': <String, dynamic>{
                  'data/5031/01.jpg': <String, dynamic>{
                    'url': 'https://img4.wnimg2.cfd/data/color/5031/01.webp',
                  },
                },
              };

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                setHostState = setState;
                return AiReaderScope(
                  aid: 5031,
                  translationAvailable: translationAvailable,
                  pollInterval: const Duration(milliseconds: 40),
                  pageKey: _keyFn,
                  isLoggedIn: () => true,
                  clientFactory: (_) => client,
                  child: Scaffold(
                    appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
                    body: Builder(
                      builder: (BuildContext context) {
                        latest = AiReaderScope.of(context);
                        return const SizedBox.shrink();
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Enable both translation (queued polling) and color (done).
        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        expect(latest!.translationEnabled, isTrue);
        expect(latest!.colorEnabled, isTrue);
        expect(latest!.colorPages, hasLength(1));

        // Flip translationAvailable to false -> cancels translation polling, preserves color!
        final trCallsBefore = client.translationStatusCalls;
        setHostState(() {
          translationAvailable = false;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump();

        expect(client.translationStatusCalls, trCallsBefore);
        expect(latest!.translationAvailable, isFalse);
        expect(latest!.translationEnabled, isFalse);
        expect(latest!.colorEnabled, isTrue);
        expect(latest!.colorPages, hasLength(1));
        expect(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
          findsNothing,
        );

        // State guard: translationBoxesFor returns null even if state had pages.
        const forcedState = AiReaderState(
          aid: 5031,
          translationAvailable: false,
          translationEnabled: true,
          translationPages: <String, List<Map<String, dynamic>>>{
            'data/5031/01.jpg': <Map<String, dynamic>>[
              <String, dynamic>{'x': 0.1, 'y': 0.1, 'w': 0.2, 'h': 0.1, 'zs': '译'},
            ],
          },
        );
        expect(forcedState.enabled, isFalse);
        expect(
          forcedState.translationBoxesFor('https://img4.wnimg2.cfd/data/5031/01.jpg'),
          isNull,
        );
      },
    );
  });
}
