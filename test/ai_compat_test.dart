import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _RecordingAiClient implements AiReaderClient {
  int statusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;
  final List<AiKind> requestedKinds = <AiKind>[];
  final List<String?> requestedStyles = <String?>[];
  final List<bool> requestedPools = <bool>[];

  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onResult;

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    final idx = ++statusCalls;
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
    requestedStyles.add(style);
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
      'pages': <String, dynamic>{},
    });
  }

  @override
  void close() {}
}

String _simplePageKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

Widget _buildCompatApp({
  required _RecordingAiClient client,
  bool Function()? isLoggedIn,
  void Function(AiReaderState state)? onState,
  AiLoginLauncher? loginLauncher,
}) {
  return MaterialApp(
    home: AiReaderScope(
      aid: 413145,
      pageKey: _simplePageKey,
      isLoggedIn: isLoggedIn ?? () => true,
      loginLauncher: loginLauncher,
      clientFactory: (_) => client,
      child: Scaffold(
        appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
        body: Builder(
          builder: (BuildContext context) {
            final state = AiReaderScope.of(context);
            if (state != null) {
              onState?.call(state);
            }
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
}

const List<Map<String, dynamic>> _sampleStyles = <Map<String, dynamic>>[
  <String, dynamic>{
    'key': 'default',
    'label': '厚涂（默认）',
    'short': '厚涂',
    'desc': '色彩饱满，适合多数黑白漫画',
  },
  <String, dynamic>{
    'key': 'lighting',
    'label': '光影',
    'short': '光影',
    'desc': '强化氛围光影与层次对比',
  },
];

void main() {
  group('Protocol compat: top-level maint & maint_msg', () {
    test('blocks submission on top-level maint=1 even when state is none or failed', () {
      final trMaintNone = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'maint': 1,
          'maint_msg': '翻译集群升级中，暂停新任务',
          'quota': 80,
          'pages': 12,
        },
        kind: AiKind.translation,
      );
      expect(trMaintNone.state, AiTaskState.none);
      expect(trMaintNone.isMaintenance, isTrue);
      expect(trMaintNone.maintMessage, '翻译集群升级中，暂停新任务');
      expect(trMaintNone.canRequest, isFalse);

      final colorMaintFailed = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'failed',
          'maint': true,
          'maint_msg': '<b>上色维护中</b>',
          'total': 50,
          'pages': 10,
          'need_pages': 10,
        },
        kind: AiKind.color,
      );
      expect(colorMaintFailed.state, AiTaskState.failed);
      expect(colorMaintFailed.isMaintenance, isTrue);
      expect(colorMaintFailed.maintMessage, '上色维护中');
      expect(colorMaintFailed.canRequest, isFalse);

      // Bare HTTP 503 payload with only maint flag maps to AiTaskState.maint.
      final bareMaint = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'maint': 1,
          'maint_msg': '服务维护',
        },
        kind: AiKind.color,
      );
      expect(bareMaint.state, AiTaskState.maint);
      expect(bareMaint.isMaintenance, isTrue);
      expect(bareMaint.canRequest, isFalse);
    });

    testWidgets(
      'keeps existing done results viewable during top-level maint while blocking new submissions',
      (WidgetTester tester) async {
        AiReaderState? latest;
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'maint': 1,
                'maint_msg': 'GPU 维护中，已完成作品照常可看',
                'style': 'lighting',
                'styles': _sampleStyles,
                'pages': 12,
                'done_pages': 12,
                'colored_pages': 10,
                'skip_pages': 2,
                'total': 30,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'maint': 1,
              'maint_msg': '翻译维护中',
              'quota': 50,
              'pages': 12,
            };
          }
          ..onResult = (AiKind kind, int _) async => const <String, dynamic>{
                'ok': 1,
                'pages': <String, dynamic>{
                  'data/413145/01.jpg': <String, dynamic>{
                    'url': '//img4.wnimg2.cfd/data/color/413145/01.webp',
                  },
                },
              };

        await tester.pumpWidget(
          _buildCompatApp(client: client, onState: (s) => latest = s),
        );
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Enable color (done + maint=1) -> loads existing result & shows maint notice.
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(client.resultCalls, 1);
        expect(latest!.colorStatus.state, AiTaskState.done);
        expect(latest!.colorStatus.isMaintenance, isTrue);
        expect(
          latest!.colorUrlFor(
            'https://img4.wnimg2.cfd/data/413145/01.jpg',
            keyFn: _simplePageKey,
          ),
          'https://img4.wnimg2.cfd/data/color/413145/01.webp',
        );
        expect(find.text('GPU 维护中，已完成作品照常可看'), findsOneWidget);
        expect(find.textContaining('实色 10/12 页'), findsOneWidget);
        expect(find.textContaining('2 页原彩/纯字保留原图'), findsOneWidget);

        // Enable translation (none + maint=1) -> blocks request button.
        final trSwitch =
            find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.tap(trSwitch);
        await tester.pumpAndSettle();

        expect(find.text('翻译维护中'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsNothing,
        );
        expect(client.requestCalls, 0);
      },
    );
  });

  group('Protocol compat: color styles selection & locking', () {
    test('parses styles list, applies default/first fallback, and matches isStyleLocked rules', () {
      final unlockedDefault = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'styles': _sampleStyles,
          'total': 30,
          'pages': 12,
        },
        kind: AiKind.color,
      );
      expect(unlockedDefault.styles, hasLength(2));
      expect(unlockedDefault.isStyleLocked, isFalse);
      expect(unlockedDefault.resolveDefaultStyleKey(), 'default');
      expect(
        unlockedDefault.resolveDefaultStyleKey(preferred: 'lighting'),
        'lighting',
      );
      expect(
        unlockedDefault.resolveDefaultStyleKey(preferred: 'removed_style'),
        'default',
      );

      // When server omits 'default', falls back to styles[0].key.
      final noDefaultStyles = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'styles': <Map<String, dynamic>>[
            <String, dynamic>{'key': 'lighting', 'label': '光影'},
            <String, dynamic>{'key': 'cel', 'label': '赛璐璐'},
          ],
          'total': 30,
          'pages': 12,
        },
        kind: AiKind.color,
      );
      expect(noDefaultStyles.resolveDefaultStyleKey(preferred: 'default'), 'lighting');

      // Failed with done_pages == 0 -> NOT locked.
      final failedZero = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'failed',
          'style': 'lighting',
          'styles': _sampleStyles,
          'done_pages': 0,
          'pages': 12,
          'total': 30,
        },
        kind: AiKind.color,
      );
      expect(failedZero.isStyleLocked, isFalse);

      // Failed with done_pages > 0 -> LOCKED!
      final failedPartial = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'failed',
          'style': 'lighting',
          'styles': _sampleStyles,
          'done_pages': 5,
          'need_pages': 7,
          'pages': 12,
          'total': 30,
        },
        kind: AiKind.color,
      );
      expect(failedPartial.isStyleLocked, isTrue);
      expect(failedPartial.resolveDefaultStyleKey(preferred: 'default'), 'lighting');

      // done / running / queued / pool are all locked.
      for (final lockedState in const <String>['done', 'running', 'queued', 'pool']) {
        final st = AiFeatureStatus.fromJson(
          <String, dynamic>{
            'ok': 1,
            'state': lockedState,
            'style': 'lighting',
            'styles': _sampleStyles,
          },
          kind: AiKind.color,
        );
        expect(st.isStyleLocked, isTrue, reason: '$lockedState must lock style');
      }
    });

    testWidgets(
      'lets user select unlocked style, shows it in confirmation, and sends chosen style',
      (WidgetTester tester) async {
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'style': 'default',
              'styles': _sampleStyles,
              'free': 2,
              'paid': 28,
              'total': 30,
              'pages': 12,
              'need_pages': 12,
              'eligible': 1,
              'new_account_wait': 0,
            };
          }
          ..onRequest = (AiKind kind, String? style, bool _) async {
            return <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'style': style ?? 'default',
              'styles': _sampleStyles,
              'pages': 12,
              'done_pages': 12,
              'colored_pages': 12,
              'total': 18,
            };
          };

        await tester.pumpWidget(_buildCompatApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(find.textContaining('免费 2+兑换 28'), findsOneWidget);

        // Select 'lighting' style chip.
        final lightingChip =
            find.byKey(const ValueKey<String>('ai_color_style_lighting'));
        await tester.ensureVisible(lightingChip);
        await tester.tap(lightingChip);
        await tester.pumpAndSettle();
        expect(find.textContaining('强化氛围光影与层次对比'), findsOneWidget);

        // Confirm submission -> passes style='lighting'.
        final reqBtn = find.byKey(const ValueKey<String>('ai_request_color'));
        await tester.ensureVisible(reqBtn);
        await tester.tap(reqBtn);
        await tester.pumpAndSettle();

        expect(find.textContaining('上色风格：光影'), findsOneWidget);
        expect(find.textContaining('额度明细：免费 2 + 兑换 28'), findsOneWidget);
        expect(find.textContaining('不自动兑换额度'), findsOneWidget);

        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(client.requestedStyles, <String?>['lighting']);
      },
    );

    testWidgets(
      'loads partial results on failed color task with done_pages>0, locks style, and omits style on retry',
      (WidgetTester tester) async {
        AiReaderState? latest;
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'failed',
              'style': 'lighting',
              'styles': _sampleStyles,
              'total': 20,
              'pages': 12,
              'done_pages': 5,
              'need_pages': 7,
            };
          }
          ..onResult = (AiKind kind, int _) async {
            return const <String, dynamic>{
              'ok': 1,
              'done_pages': 5,
              'pages': <String, dynamic>{
                'data/413145/01.jpg': <String, dynamic>{
                  'url': 'https://img4.wnimg2.cfd/data/color/413145/01.webp',
                },
              },
            };
          }
          ..onRequest = (AiKind kind, String? style, bool _) async {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'style': 'lighting',
              'styles': _sampleStyles,
              'pages': 12,
              'done_pages': 12,
              'colored_pages': 12,
              'total': 13,
            };
          };

        await tester.pumpWidget(
          _buildCompatApp(client: client, onState: (s) => latest = s),
        );
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        // Panel open checked translation + color status once (without fetching results),
        // then enabling switch checked color once & loaded already-colored partial pages once with zero polling.
        expect(client.statusCalls, 3);
        expect(client.resultCalls, 1);
        expect(latest!.colorPages, hasLength(1));
        expect(latest!.colorStatus.isStyleLocked, isTrue);
        expect(latest!.activeColorStyle, 'lighting');
        expect(find.text('已锁定'), findsOneWidget);
        expect(find.textContaining('任务已锁定「光影」风格'), findsOneWidget);

        // Tapping default style chip has no effect because style is locked.
        final defaultChip =
            find.byKey(const ValueKey<String>('ai_color_style_default'));
        await tester.ensureVisible(defaultChip);
        await tester.tap(defaultChip);
        await tester.pumpAndSettle();
        expect(latest!.activeColorStyle, 'lighting');

        // Confirm retry -> must send style=null so backend keeps locked style.
        final reqBtn = find.byKey(const ValueKey<String>('ai_request_color'));
        await tester.ensureVisible(reqBtn);
        await tester.tap(reqBtn);
        await tester.pumpAndSettle();
        expect(find.textContaining('上色风格：光影（已锁定）'), findsOneWidget);
        expect(find.textContaining('本次消耗：7'), findsOneWidget);

        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(client.requestedStyles, <String?>[null]);
      },
    );
  });

  group('Protocol compat: eligibility & new_account_wait', () {
    test('blocks submission when eligible=0 without paid quota or new_account_wait with insufficient quota', () {
      final newAccountZero = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'free': 0,
          'paid': 0,
          'total': 0,
          'pages': 10,
          'need_pages': 10,
          'eligible': 0,
          'new_account_wait': 1,
          'daily_gift': 2,
        },
        kind: AiKind.color,
      );
      expect(newAccountZero.eligible, isFalse);
      expect(newAccountZero.hasNewAccountWait, isTrue);
      expect(newAccountZero.isEligibilityBlocked, isTrue);
      expect(newAccountZero.canRequest, isFalse);

      final ineligibleNoPaid = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'total': 20,
          'pages': 10,
          'need_pages': 10,
          'eligible': 0,
        },
        kind: AiKind.color,
      );
      expect(ineligibleNoPaid.isEligibilityBlocked, isTrue);
      expect(ineligibleNoPaid.canRequest, isFalse);

      // New account WITH sufficient paid/exchanged quota is allowed per mtr.js.
      final newAccountWithPaid = AiFeatureStatus.fromJson(
        const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'free': 0,
          'paid': 20,
          'total': 20,
          'pages': 10,
          'need_pages': 10,
          'eligible': 0,
          'new_account_wait': 1,
          'daily_gift': 2,
        },
        kind: AiKind.color,
      );
      expect(newAccountWithPaid.isEligibilityBlocked, isFalse);
      expect(newAccountWithPaid.canRequest, isTrue);
    });

    testWidgets(
      'displays waiting hint for new_account_wait and exposes zero exchange or request buttons',
      (WidgetTester tester) async {
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async => const <String, dynamic>{
                'ok': 1,
                'state': 'none',
                'free': 0,
                'paid': 0,
                'total': 0,
                'pages': 10,
                'need_pages': 10,
                'eligible': 0,
                'new_account_wait': 1,
                'daily_gift': 2,
                'vip_days': 30,
                'vip_day_rate': 10,
              };

        await tester.pumpWidget(_buildCompatApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('新注册账号次日登录可领每日 2 页免费额度'),
          findsNWidgets(2),
        );
        expect(find.byKey(const ValueKey<String>('ai_request_color')), findsNothing);
        // Never exposes VIP exchange buttons even when vip_days > 0.
        expect(find.textContaining('换 1 天'), findsNothing);
        expect(find.text('兑换'), findsNothing);
        expect(client.requestCalls, 0);
      },
    );
  });

  group('Protocol compat: all-skipped color, HTTP 403 result, and narrow Android UI', () {
    testWidgets(
      'handles all-skipped color (colored_pages=0, skip_pages>0) and HTTP 403 result cleanly',
      (WidgetTester tester) async {
        var result403 = false;
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': 16,
                'done_pages': 16,
                'colored_pages': 0,
                'skip_pages': 16,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 16,
            };
          }
          ..onResult = (AiKind kind, int _) async {
            if (result403) {
              throw AiApiException.httpError(403, 'Unexpected HTTP status 403');
            }
            return const <String, dynamic>{
              'ok': 1,
              'pages': <String, dynamic>{},
            };
          };

        await tester.pumpWidget(_buildCompatApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(find.textContaining('全书 16 页为原彩/纯字，已保留原图'), findsOneWidget);

        // Simulated guest/expired-session HTTP 403 on mtr_result transitions to login prompt.
        result403 = true;
        final trSwitch =
            find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.tap(trSwitch);
        await tester.pumpAndSettle();

        expect(find.text('状态：需要登录'), findsOneWidget);
        expect(find.text('去登录'), findsOneWidget);
      },
    );

    testWidgets(
      'renders cleanly without overflow on narrow 320x568 Android viewport with multi-style and metrics',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'none',
                'maint': 0,
                'style': 'default',
                'styles': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'key': 'default',
                    'label': '厚涂（默认）',
                    'short': '厚涂',
                    'desc': '色彩饱满且过渡柔和',
                  },
                  <String, dynamic>{
                    'key': 'lighting',
                    'label': '电影光影',
                    'short': '光影',
                    'desc': '强调环境光与明暗层次',
                  },
                  <String, dynamic>{
                    'key': 'anime',
                    'label': '动漫平涂风格',
                    'short': '平涂',
                    'desc': '清晰赛璐璐分界',
                  },
                ],
                'free': 2,
                'paid': 18,
                'total': 20,
                'pages': 16,
                'need_pages': 16,
                'eligible': 1,
                'new_account_wait': 0,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'queued',
              'quota': 50,
              'limit': 100,
              'pages': 16,
              'ahead': 3,
              'eta': 180,
            };
          };

        await tester.pumpWidget(_buildCompatApp(client: client));
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        expect(tester.takeException(), isNull);
        expect(find.textContaining('额度 50/100'), findsOneWidget);
        expect(find.textContaining('前方 3 本'), findsOneWidget);
        expect(find.textContaining('约 3 分钟'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('ai_color_style_anime')), findsOneWidget);

        // Dispose to stop active queued polling timer cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'disables style selection during maint and shows missing-page fallback metrics for partial translation',
      (WidgetTester tester) async {
        AiReaderState? latest;
        final client = _RecordingAiClient()
          ..onStatus = (AiKind kind, int _) async {
            if (kind == AiKind.color) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'none',
                'maint': 1,
                'maint_msg': '上色维护中',
                'style': 'default',
                'styles': _sampleStyles,
                'total': 30,
                'pages': 10,
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 10,
              'quota': 40,
            };
          }
          ..onResult = (AiKind kind, int _) async => const <String, dynamic>{
                'ok': 1,
                'pages': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'path': 'data/413145/01.jpg',
                    'boxes': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'x': 0.1,
                        'y': 0.1,
                        'w': 0.4,
                        'h': 0.2,
                        'v': true,
                        'zs': '测试－‥',
                      },
                    ],
                  },
                ],
              };

        await tester.pumpWidget(
          _buildCompatApp(client: client, onState: (s) => latest = s),
        );
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        // Tapping lighting style during maint must be ignored.
        final lightingChip =
            find.byKey(const ValueKey<String>('ai_color_style_lighting'));
        await tester.ensureVisible(lightingChip);
        await tester.tap(lightingChip);
        await tester.pumpAndSettle();
        expect(latest!.selectedColorStyle, 'default');
        expect(find.byKey(const ValueKey<String>('ai_request_color')), findsNothing);

        final trSwitch =
            find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.tap(trSwitch);
        await tester.pumpAndSettle();

        expect(find.textContaining('已加载译文 1/10 页（缺页保留原图）'), findsOneWidget);
        expect(client.requestCalls, 0);
      },
    );
  });
}
