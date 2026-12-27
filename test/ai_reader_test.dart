import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _FakeAiClient implements AiReaderClient {
  final int aid;
  int statusCalls = 0;
  int colorStatusCalls = 0;
  int translationStatusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;
  int closeCalls = 0;
  final List<AiKind> requestedKinds = <AiKind>[];
  final List<bool> requestedPools = <bool>[];

  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onResult;

  _FakeAiClient(this.aid);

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
      'pages': <dynamic>[],
    });
  }

  @override
  void close() {
    closeCalls++;
  }
}

String _testPageKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  final cleaned = path.startsWith('/') ? path.substring(1) : path;
  return cleaned;
}

Future<ui.Image> _createSolidImage(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

Future<File> _writeSolidPng(
  Directory dir,
  String name,
  int width,
  int height,
  Color color,
) async {
  final image = await _createSolidImage(width, height, color);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(byteData!.buffer.asUint8List(), flush: true);
    return file;
  } finally {
    image.dispose();
  }
}

Future<ImageInfo> _resolveProvider(ImageProvider provider) {
  final completer = Completer<ImageInfo>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(info);
      }
    },
    onError: (Object error, StackTrace? stack) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(error, stack);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

void main() {
  group('AiFeatureStatus & AiQuota parsing and request guards', () {
    test('parses all server states and quota/page fields', () {
      const expected = <String, AiTaskState>{
        'none': AiTaskState.none,
        'login': AiTaskState.login,
        'unavailable': AiTaskState.unavailable,
        'queued': AiTaskState.queued,
        'running': AiTaskState.running,
        'done': AiTaskState.done,
        'failed': AiTaskState.failed,
        'maint': AiTaskState.maint,
        'pool': AiTaskState.pool,
      };
      for (final entry in expected.entries) {
        expect(parseAiTaskState(entry.key), entry.value);
      }

      final parsed = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'none',
        'quota': <String, dynamic>{'remaining': 40, 'limit': 100},
        'pages': 20,
        'done_pages': 4,
        'need': 16,
      });
      expect(parsed.quota?.remaining, 40);
      expect(parsed.quota?.limit, 100);
      expect(parsed.pageCount, 20);
      expect(parsed.donePages, 4);
      expect(parsed.requiredCost, 16);
      expect(parsed.canRequest, isTrue);
    });

    test('blocks request when quota or cost is unclear, insufficient, or pool', () {
      final missingQuota = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'none',
        'pages': 12,
      });
      expect(missingQuota.canRequest, isFalse);

      final unclearQuota = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'none',
        'quota': 'unknown',
        'pages': 12,
      });
      expect(unclearQuota.canRequest, isFalse);

      final missingCost = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'none',
        'quota': 50,
      });
      expect(missingCost.canRequest, isFalse);

      final insufficient = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'none',
        'quota': 10,
        'pages': 20,
      });
      expect(insufficient.canRequest, isFalse);

      final pool = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'pool',
        'quota': 100,
        'pages': 20,
      });
      expect(pool.canRequest, isFalse);

      final poolColor = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'pool',
        'total': 100,
        'pages': 20,
        'need_pages': 20,
      });
      expect(poolColor.canRequest, isFalse);

      final maint = AiFeatureStatus.fromJson(const <String, dynamic>{
        'state': 'maint',
        'quota': 100,
        'pages': 20,
      });
      expect(maint.canRequest, isFalse);
    });
  });

  group('AiReaderScope & AiReaderButton behavior', () {
    testWidgets(
        'defaults to OFF with zero network calls before panel open, and queries read-only color status once on panel open without result/polling',
        (WidgetTester tester) async {
      var factoryCalls = 0;
      _FakeAiClient? createdClient;
      AiReaderState? captured;

      await tester.pumpWidget(
        MaterialApp(
          home: AiReaderScope(
            aid: 101,
            pageKey: _testPageKey,
            isLoggedIn: () => true,
            clientFactory: (int aid) {
              factoryCalls++;
              return createdClient = _FakeAiClient(aid)
                ..onStatus = (AiKind kind, int _) async => const <String, dynamic>{
                      'ok': 1,
                      'state': 'done',
                      'pages': 10,
                      'done_pages': 10,
                      'total': 12,
                    };
            },
            child: Scaffold(
              appBar: AppBar(actions: const [AiReaderButton()]),
              body: Builder(
                builder: (BuildContext context) {
                  captured = AiReaderScope.of(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );

      expect(captured, isNotNull);
      expect(captured!.enabled, isFalse);
      expect(factoryCalls, 0);

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();

      expect(find.text('AI 翻译与上色'), findsOneWidget);
      expect(factoryCalls, 1);
      expect(createdClient!.colorStatusCalls, 1);
      expect(createdClient!.translationStatusCalls, 1);
      expect(createdClient!.resultCalls, 0);
      expect(createdClient!.requestCalls, 0);
      expect(captured!.enabled, isFalse);
      expect(captured!.colorPages, isEmpty);
    });

    testWidgets(
      'requires explicit confirmation with exact cost/quota and never auto-requests',
      (WidgetTester tester) async {
        final client = _FakeAiClient(202);
        // 翻译站点字段为 quota(余额) + pages(作品页数)；保留 need 以兼容当前
        // _buildMetricsText 展示「需要消耗 24」并保持原断言（本批不改生产代码）。
        client.onStatus = (AiKind kind, int _) async => const <String, dynamic>{
              'state': 'none',
              'quota': 80,
              'pages': 24,
              'need': 24,
            };
        client.onRequest =
            (AiKind kind, String? _, bool _) async => const <String, dynamic>{
                  'state': 'done',
                  'pages': 24,
                  'done_pages': 24,
                };
        client.onResult = (AiKind kind, int _) async => const <String, dynamic>{
              'pages': <Map<String, dynamic>>[
                <String, dynamic>{
                  'path': 'data/202/01.jpg',
                  'boxes': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'x': 0.1,
                      'y': 0.2,
                      'w': 0.3,
                      'h': 0.1,
                      'v': false,
                      'skip': false,
                      'zh': '繁體',
                      'zs': '简体',
                      'c': '#000000',
                    },
                  ],
                },
              ],
            };

        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 202,
              pageKey: _testPageKey,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const [AiReaderButton()]),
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

        // Enable translation -> queries status only, NEVER auto-calls request().
        // (Panel open already performed 1 read-only status check.)
        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();

        expect(client.translationStatusCalls, 2);
        expect(client.requestCalls, 0);
        expect(find.textContaining('剩余额度 80'), findsOneWidget);
        expect(find.textContaining('剩余额度 80 · 总页数 24 页 · 需要消耗 24'), findsOneWidget);

        // Open confirmation dialog and cancel -> still zero requests.
        await tester.tap(find.byKey(const ValueKey<String>('ai_request_translation')));
        await tester.pumpAndSettle();
        expect(find.text('确认发起AI 翻译'), findsOneWidget);
        expect(find.textContaining('本次消耗：24'), findsOneWidget);
        expect(find.textContaining('当前剩余额度：80'), findsOneWidget);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(client.requestCalls, 0);

        // Open confirmation dialog and confirm -> sends request and loads result.
        await tester.tap(find.byKey(const ValueKey<String>('ai_request_translation')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(client.requestedKinds, <AiKind>[AiKind.translation]);
        expect(client.resultCalls, 1);
        expect(latest!.enabled, isTrue);
        expect(
          latest!.translationBoxesFor(
            'https://img.wnimg2.cfd/data/202/01.jpg',
            keyFn: _testPageKey,
          ),
          hasLength(1),
        );
      },
    );

    testWidgets(
      'blocks unclear quota & pool states and reuses login entry without auto-request',
      (WidgetTester tester) async {
        var loggedIn = false;
        var loginOpened = 0;

        final client = _FakeAiClient(303);
        client.onStatus = (AiKind kind, int _) async {
          if (kind == AiKind.translation) {
            if (!loggedIn) {
              return const <String, dynamic>{'state': 'login'};
            }
            // After login, quota is missing -> must block request!
            return const <String, dynamic>{
              'state': 'none',
              'pages': 10,
            };
          }
          // Color status uses total(余额), pages(作品总页数), need_pages(实际预扣页数).
          return const <String, dynamic>{
            'state': 'pool',
            'total': 100,
            'pages': 10,
            'need_pages': 10,
          };
        };

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 303,
              pageKey: _testPageKey,
              isLoggedIn: () => loggedIn,
              loginLauncher: (BuildContext _) async {
                loginOpened++;
                loggedIn = true;
                return true;
              },
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const [AiReaderButton()]),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        // Translation requires login.
        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        final trLoginBtn =
            find.byKey(const ValueKey<String>('ai_login_translation'));
        expect(trLoginBtn, findsOneWidget);

        await tester.tap(trLoginBtn);
        await tester.pumpAndSettle();
        expect(loginOpened, 1);
        expect(client.requestCalls, 0);
        // After login, quota is missing -> must NOT expose request button.
        expect(
          find.byKey(const ValueKey<String>('ai_request_translation')),
          findsNothing,
        );
        expect(find.textContaining('额度或消耗页数不明确'), findsOneWidget);

        // Color is in pool state without need/got progress -> must NOT allow contribution/request.
        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('ai_request_color')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_pool_contribute_color')),
          findsNothing,
        );
        expect(find.textContaining('众筹进度、风格或额度信息不明确'), findsOneWidget);
        expect(client.requestCalls, 0);
      },
    );

    testWidgets(
      'polls running partial color, preserves progress across page flips, and stops on disable/book switch/dispose',
      (WidgetTester tester) async {
        final clients = <int, _FakeAiClient>{};
        var currentAid = 401;
        var currentPage = 0;
        late StateSetter setHostState;
        AiReaderState? latest;

        _FakeAiClient makeClient(int aid) {
          final client = _FakeAiClient(aid);
          client.onStatus = (AiKind kind, int call) async {
            if (kind == AiKind.translation) {
              return const <String, dynamic>{'state': 'none'};
            }
            if (call <= 3) {
              return const <String, dynamic>{
                'state': 'running',
                'pages': 4,
                'done_pages': 2,
              };
            }
            return const <String, dynamic>{
              'state': 'running',
              'pages': 4,
              'done_pages': 3,
            };
          };
          client.onResult = (AiKind kind, int call) async {
            if (call == 1) {
              return const <String, dynamic>{
                'pages': <String, dynamic>{
                  'data/401/01.jpg': <String, dynamic>{
                    'url': 'https://cdn.example/c1.jpg',
                  },
                  'data/401/02.jpg': <String, dynamic>{
                    'url': 'https://cdn.example/c2.jpg',
                  },
                },
              };
            }
            return const <String, dynamic>{
              'pages': <String, dynamic>{
                'data/401/01.jpg': <String, dynamic>{
                  'url': 'https://cdn.example/c1.jpg',
                },
                'data/401/02.jpg': <String, dynamic>{
                  'url': 'https://cdn.example/c2.jpg',
                },
                'data/401/03.jpg': <String, dynamic>{
                  'url': 'https://cdn.example/c3.jpg',
                },
              },
            };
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
                  pollInterval: const Duration(milliseconds: 300),
                  pageKey: _testPageKey,
                  isLoggedIn: () => true,
                  clientFactory: makeClient,
                  child: Scaffold(
                    appBar: AppBar(actions: const [AiReaderButton()]),
                    body: Builder(
                      builder: (BuildContext context) {
                        latest = AiReaderScope.of(context);
                        return Text('page-$currentPage');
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

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        final client401 = clients[401]!;
        // 2 read-only checks on panel open (tr+color, zero result/polling) + 1 check on enabling color switch.
        expect(client401.statusCalls, 3);
        expect(client401.resultCalls, 1);
        expect(latest!.colorPages.length, 2);

        // Close sheet & flip pages -> progress & polling must continue.
        await tester.tap(find.byTooltip('关闭'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        setHostState(() {
          currentPage = 2;
        });
        await tester.pump(const Duration(milliseconds: 100));

        expect(client401.statusCalls, greaterThanOrEqualTo(3));
        expect(latest!.colorPages.length, 3);
        expect(
          latest!.colorUrlFor(
            'https://img.wnimg2.cfd/data/401/03.jpg',
            keyFn: _testPageKey,
          ),
          'https://cdn.example/c3.jpg',
        );

        // Switch books (aid 401 -> 402): stops polling, closes old client, resets OFF.
        final callsBeforeSwitch = client401.statusCalls;
        setHostState(() {
          currentAid = 402;
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(client401.closeCalls, 1);
        expect(client401.statusCalls, callsBeforeSwitch);
        expect(clients.containsKey(402), isFalse);
        expect(latest!.aid, 402);
        expect(latest!.enabled, isFalse);
        expect(latest!.colorPages, isEmpty);

        // Enable on book 402, then leave reader (dispose) -> stops polling & closes.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        final client402 = clients[402]!;
        final callsBeforeDispose = client402.statusCalls;

        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey<String>('disposed'),
            home: SizedBox.shrink(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        expect(client402.closeCalls, 1);
        expect(client402.statusCalls, callsBeforeDispose);
      },
    );

    testWidgets(
      'stops polling on disable, displays network failure with retry, and toggles simplified/fontScale',
      (WidgetTester tester) async {
        var shouldFail = true;
        final client = _FakeAiClient(505);
        client.onStatus = (AiKind kind, int _) async {
          if (shouldFail) {
            throw const SocketException('offline');
          }
          return const <String, dynamic>{
            'state': 'queued',
            'pages': 12,
          };
        };

        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 505,
              pollInterval: const Duration(milliseconds: 40),
              pageKey: _testPageKey,
              isLoggedIn: () => true,
              clientFactory: (_) => client,
              child: Scaffold(
                appBar: AppBar(actions: const [AiReaderButton()]),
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

        // Network failure shows prompt and retry button, does not keep polling.
        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();

        expect(find.textContaining('网络请求失败'), findsAtLeastNWidgets(1));
        final retryButtons = find.text('重试');
        expect(retryButtons, findsAtLeastNWidgets(1));
        final failedCalls = client.statusCalls;
        await tester.pump(const Duration(milliseconds: 100));
        expect(client.statusCalls, failedCalls);

        // Retry succeeds -> enters queued and polls.
        shouldFail = false;
        await tester.tap(retryButtons.first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        expect(latest!.translationStatus.state, AiTaskState.queued);

        // Toggle Simplified -> Traditional.
        expect(latest!.simplified, isTrue);
        final tradChip = find.text('繁体');
        await tester.ensureVisible(tradChip);
        await tester.pump();
        await tester.tap(tradChip);
        await tester.pump();
        expect(latest!.simplified, isFalse);

        // Disable translation -> stops polling immediately.
        final trSwitch = find.byKey(const ValueKey<String>('ai_switch_translation'));
        await tester.ensureVisible(trSwitch);
        await tester.pump();
        await tester.tap(trSwitch);
        await tester.pump();
        final callsAfterDisable = client.statusCalls;
        await tester.pump(const Duration(milliseconds: 120));
        expect(client.statusCalls, callsAfterDisable);
        expect(latest!.enabled, isFalse);
      },
    );
  });

  group('AiPageImageProvider', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ai_reader_test_');
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    tearDown(() {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'maps original URL to color & translation, disposes source on overlay, and falls back on errors',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final origFile = await _writeSolidPng(
            tempDir,
            'orig.png',
            2,
            2,
            const Color(0xFFFF0000),
          );
          final colorFile = await _writeSolidPng(
            tempDir,
            'color.png',
            4,
            3,
            const Color(0xFF0000FF),
          );
          final corruptFile = File(
            '${tempDir.path}${Platform.pathSeparator}corrupt.png',
          )..writeAsBytesSync(<int>[1, 2, 3, 4], flush: true);

          const origUrl = 'https://img.wnimg2.cfd/data/900/01.jpg';
          const colorUrl = 'https://color.wnimg2.cfd/c/900/01.jpg';
          const missingColorOrigUrl = 'https://img.wnimg2.cfd/data/900/02.jpg';

          Future<CacheImageResult> fakeCache(String url) async {
            if (url == origUrl || url == missingColorOrigUrl) {
              return CacheImageResult(
                localPath: origFile.path,
                width: 2,
                height: 2,
              );
            }
            if (url == colorUrl) {
              return CacheImageResult(
                localPath: colorFile.path,
                width: 4,
                height: 3,
              );
            }
            if (url == 'https://color.wnimg2.cfd/c/900/corrupt.jpg') {
              return CacheImageResult(
                localPath: corruptFile.path,
                width: 4,
                height: 3,
              );
            }
            throw const SocketException('cache failed');
          }

          const boxes = <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.1,
              'y': 0.1,
              'w': 0.5,
              'h': 0.2,
              'v': false,
              'skip': false,
              'zh': '測試',
              'zs': '测试',
              'c': '#000000',
            },
          ];

          final state = AiReaderState(
            aid: 900,
            colorEnabled: true,
            translationEnabled: true,
            simplified: false,
            fontScale: 1.3,
            colorPages: const <String, String>{
              'data/900/01.jpg': colorUrl,
            },
            translationPages: const <String, List<Map<String, dynamic>>>{
              'data/900/01.jpg': boxes,
            },
          );

          // 1. Color + Translation: matches translation via original URL,
          //    draws on colored source (4x3), returns rendered (5x5), disposes source.
          ui.Image? seenSource;
          bool? seenSimplified;
          double? seenScale;
          List<Map<String, dynamic>>? seenBoxes;

          final combinedProvider = AiPageImageProvider(
            url: origUrl,
            state: state,
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
            renderTranslationFn: (
              ui.Image source,
              List<Map<String, dynamic>> b, {
              required bool simplified,
              required double scale,
            }) async {
              seenSource = source;
              seenBoxes = b;
              seenSimplified = simplified;
              seenScale = scale;
              return _createSolidImage(5, 5, const Color(0xFF00FF00));
            },
          );

          final combinedInfo = await _resolveProvider(combinedProvider);
          expect(seenSource, isNotNull);
          expect(seenSource!.width, 4);
          expect(seenSource!.height, 3);
          expect(seenSource!.debugDisposed, isTrue);
          expect(seenBoxes, boxes);
          expect(seenSimplified, isFalse);
          expect(seenScale, 1.3);
          expect(combinedInfo.image.width, 5);
          expect(combinedInfo.image.height, 5);
          combinedInfo.dispose();

          // 2. Missing color page falls back to original (2x2).
          final missingProvider = AiPageImageProvider(
            url: missingColorOrigUrl,
            state: state,
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
          );
          final missingInfo = await _resolveProvider(missingProvider);
          expect(missingInfo.image.width, 2);
          expect(missingInfo.image.height, 2);
          missingInfo.dispose();

          // 3. Corrupt/failing color image falls back to original (2x2).
          final badColorState = state.copyWith(
            translationEnabled: false,
            colorPages: const <String, String>{
              'data/900/01.jpg': 'https://color.wnimg2.cfd/c/900/corrupt.jpg',
            },
          );
          final fallbackColorProvider = AiPageImageProvider(
            url: origUrl,
            state: badColorState,
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
          );
          final fallbackColorInfo = await _resolveProvider(fallbackColorProvider);
          expect(fallbackColorInfo.image.width, 2);
          expect(fallbackColorInfo.image.height, 2);
          fallbackColorInfo.dispose();

          // 4. Translation renderer throws -> falls back to undisposed colored source (4x3).
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          final fallbackOverlayProvider = AiPageImageProvider(
            url: origUrl,
            state: state,
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
            renderTranslationFn: (
              ui.Image source,
              List<Map<String, dynamic>> b, {
              required bool simplified,
              required double scale,
            }) async {
              throw StateError('overlay failed');
            },
          );
          final fallbackOverlayInfo =
              await _resolveProvider(fallbackOverlayProvider);
          expect(fallbackOverlayInfo.image.width, 4);
          expect(fallbackOverlayInfo.image.height, 3);
          expect(fallbackOverlayInfo.image.debugDisposed, isFalse);
          fallbackOverlayInfo.dispose();

          // 5. Original image load failure reports error cleanly.
          final brokenProvider = AiPageImageProvider(
            url: 'https://img.wnimg2.cfd/data/900/missing.jpg',
            state: const AiReaderState(aid: 900),
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
          );
          await expectLater(
            _resolveProvider(brokenProvider),
            throwsA(isA<SocketException>()),
          );

          // 6. Provider equality stays stable when unrelated pages update.
          final page1Before = AiPageImageProvider(
            url: origUrl,
            state: state,
            pageKeyFn: _testPageKey,
          );
          final stateWithAnotherPage = state.copyWith(
            colorPages: const <String, String>{
              'data/900/01.jpg': colorUrl,
              'data/900/02.jpg': 'https://color.wnimg2.cfd/c/900/02.jpg',
            },
          );
          final page1After = AiPageImageProvider(
            url: origUrl,
            state: stateWithAnotherPage,
            pageKeyFn: _testPageKey,
          );
          expect(page1Before, equals(page1After));
          expect(page1Before.hashCode, equals(page1After.hashCode));

          final page1ChangedFont = AiPageImageProvider(
            url: origUrl,
            state: state.copyWith(fontScale: 1.5),
            pageKeyFn: _testPageKey,
          );
          expect(page1Before, isNot(equals(page1ChangedFont)));
        });
      },
    );
  });

  group('Global ContentConvertMode linkage, manual override, and cache key', () {
    late Directory tempDir;

    setUp(() {
      resetContentConvertForTest();
      tempDir = Directory.systemTemp.createTempSync('ai_reader_cc_test_');
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    });

    tearDown(() {
      resetContentConvertForTest();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
      'follows global off/s2t/t2s on init and live updates, while preserving manual selection priority',
      (WidgetTester tester) async {
        // 1. Initialize under global s2t -> defaults to Traditional without network calls.
        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.s2t, persist: false),
        );

        var factoryCalls = 0;
        var currentAid = 601;
        late StateSetter setHostState;
        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) {
                setHostState = setState;
                return AiReaderScope(
                  aid: currentAid,
                  pageKey: _testPageKey,
                  isLoggedIn: () => true,
                  clientFactory: (int aid) {
                    factoryCalls++;
                    return _FakeAiClient(aid);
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
                );
              },
            ),
          ),
        );

        expect(factoryCalls, 0);
        expect(latest!.contentConvertMode, ContentConvertMode.s2t);
        expect(latest!.simplified, isFalse);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.s2t);

        // 2. Live global switch s2t -> t2s -> off -> s2t tracks global automatically.
        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.t2s, persist: false),
        );
        await tester.pump();
        expect(latest!.contentConvertMode, ContentConvertMode.t2s);
        expect(latest!.simplified, isTrue);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.t2s);

        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.off, persist: false),
        );
        await tester.pump();
        expect(latest!.contentConvertMode, ContentConvertMode.off);
        expect(latest!.simplified, isTrue);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.off);

        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.s2t, persist: false),
        );
        await tester.pump();
        expect(latest!.contentConvertMode, ContentConvertMode.s2t);
        expect(latest!.simplified, isFalse);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.s2t);
        expect(factoryCalls, 0);

        // 3. User manually selects 简体 under global s2t -> manual choice takes priority,
        //    and opposing s2t converter is disabled.
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();

        final simpChip = find.widgetWithText(ChoiceChip, '简体');
        await tester.ensureVisible(simpChip);
        await tester.pump();
        await tester.tap(simpChip);
        await tester.pump();

        expect(latest!.simplified, isTrue);
        expect(latest!.contentConvertMode, ContentConvertMode.s2t);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.off);

        // Subsequent global changes must NOT overwrite manual Simplified choice.
        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.t2s, persist: false),
        );
        await tester.pump();
        expect(latest!.simplified, isTrue);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.t2s);

        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.s2t, persist: false),
        );
        await tester.pump();
        expect(latest!.simplified, isTrue);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.off);

        // Close sheet before switching book (aid 601 -> 602): retains manual choice.
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        setHostState(() {
          currentAid = 602;
        });
        await tester.pump();
        expect(latest!.aid, 602);
        expect(latest!.simplified, isTrue);
        expect(latest!.contentConvertMode, ContentConvertMode.s2t);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.off);

        // User switches manually to 繁体 while global is t2s -> manual Traditional wins.
        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.t2s, persist: false),
        );
        await tester.pump();
        await tester.tap(find.byType(AiReaderButton));
        await tester.pumpAndSettle();
        final tradChip = find.widgetWithText(ChoiceChip, '繁体');
        await tester.ensureVisible(tradChip);
        await tester.pump();
        await tester.tap(tradChip);
        await tester.pump();

        expect(latest!.simplified, isFalse);
        expect(latest!.contentConvertMode, ContentConvertMode.t2s);
        expect(latest!.effectiveContentConvertMode, ContentConvertMode.off);
        // Opening the panel on aid 601 and 602 creates one client per book for
        // read-only color status inspection (zero translation calls / zero requests).
        expect(factoryCalls, 2);

        // Dispose unsubscribes cleanly from contentConvertEvent.
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey<String>('disposed_cc'),
            home: SizedBox.shrink(),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.off, persist: false),
        );
      },
    );

    testWidgets(
      'adapts AiPageImageProvider cache key and invokes ccConvert only when aligned with target script',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          final origFile = await _writeSolidPng(
            tempDir,
            'orig_cc.png',
            120,
            120,
            const Color(0xFFFFFFFF),
          );
          const origUrl = 'https://img.wnimg2.cfd/data/910/01.jpg';
          const colorUrl = 'https://color.wnimg2.cfd/c/910/01.jpg';

          Future<CacheImageResult> fakeCache(String _) async => CacheImageResult(
                localPath: origFile.path,
                width: 120,
                height: 120,
              );

          const onlyZsBoxes = <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.1,
              'y': 0.1,
              'w': 0.8,
              'h': 0.8,
              'zs': '发现头发',
              'c': '#000000',
            },
          ];
          const onlyZhBoxes = <Map<String, dynamic>>[
            <String, dynamic>{
              'x': 0.1,
              'y': 0.1,
              'w': 0.8,
              'h': 0.8,
              'zh': '發現頭髮',
              'c': '#000000',
            },
          ];

          // 1. Cache key differentiates off vs t2s (even though simplified is true for both),
          //    and off(manual Traditional) vs s2t(auto Traditional).
          const stateOff = AiReaderState(
            aid: 910,
            translationEnabled: true,
            simplified: true,
            contentConvertMode: ContentConvertMode.off,
            translationPages: <String, List<Map<String, dynamic>>>{
              'data/910/01.jpg': onlyZhBoxes,
            },
          );
          final stateT2s = stateOff.copyWith(
            contentConvertMode: ContentConvertMode.t2s,
          );
          final stateOffManualTrad = stateOff.copyWith(simplified: false);
          final stateS2tAuto = stateOff.copyWith(
            simplified: false,
            contentConvertMode: ContentConvertMode.s2t,
          );
          final stateS2tManualSimp = stateS2tAuto.copyWith(simplified: true);

          final pOff = AiPageImageProvider(
            url: origUrl,
            state: stateOff,
            pageKeyFn: _testPageKey,
          );
          final pT2s = AiPageImageProvider(
            url: origUrl,
            state: stateT2s,
            pageKeyFn: _testPageKey,
          );
          final pOffManualTrad = AiPageImageProvider(
            url: origUrl,
            state: stateOffManualTrad,
            pageKeyFn: _testPageKey,
          );
          final pS2tAuto = AiPageImageProvider(
            url: origUrl,
            state: stateS2tAuto,
            pageKeyFn: _testPageKey,
          );
          final pS2tManualSimp = AiPageImageProvider(
            url: origUrl,
            state: stateS2tManualSimp,
            pageKeyFn: _testPageKey,
          );

          expect(pOff, isNot(equals(pT2s)));
          expect(pOffManualTrad, isNot(equals(pS2tAuto)));
          expect(pS2tAuto, isNot(equals(pS2tManualSimp)));
          // Manual Simplified under global s2t matches off Simplified (both effective=off).
          expect(pS2tManualSimp, equals(pOff));
          expect(pS2tManualSimp.hashCode, equals(pOff.hashCode));

          // 2. Color-only page (no translation boxes): cache key is invariant to convertMode/simplified.
          const colorOnlyOff = AiReaderState(
            aid: 910,
            colorEnabled: true,
            simplified: true,
            contentConvertMode: ContentConvertMode.off,
            colorPages: <String, String>{'data/910/01.jpg': colorUrl},
          );
          final colorOnlyS2t = colorOnlyOff.copyWith(
            simplified: false,
            contentConvertMode: ContentConvertMode.s2t,
          );
          final colorOnlyT2s = colorOnlyOff.copyWith(
            simplified: true,
            contentConvertMode: ContentConvertMode.t2s,
          );
          final cOff = AiPageImageProvider(
            url: origUrl,
            state: colorOnlyOff,
            pageKeyFn: _testPageKey,
          );
          final cS2t = AiPageImageProvider(
            url: origUrl,
            state: colorOnlyS2t,
            pageKeyFn: _testPageKey,
          );
          final cT2s = AiPageImageProvider(
            url: origUrl,
            state: colorOnlyT2s,
            pageKeyFn: _testPageKey,
          );
          expect(cOff, equals(cS2t));
          expect(cOff.hashCode, equals(cS2t.hashCode));
          expect(cOff, equals(cT2s));
          expect(cOff.hashCode, equals(cT2s.hashCode));

          // 3. End-to-end provider resolution with real OpenCC dictionaries via ccConvert:
          //    - s2t with only-zs box converts '发现头发' -> '發現頭髮'
          expect(
            await setContentConvertMode(ContentConvertMode.s2t, persist: false),
            isTrue,
          );
          final s2tOutputs = <String>[];
          final s2tProvider = AiPageImageProvider(
            url: origUrl,
            state: const AiReaderState(
              aid: 910,
              translationEnabled: true,
              simplified: false,
              contentConvertMode: ContentConvertMode.s2t,
              translationPages: <String, List<Map<String, dynamic>>>{
                'data/910/01.jpg': onlyZsBoxes,
              },
            ),
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
            textConverterFn: (String text) {
              final converted = ccConvert(text);
              s2tOutputs.add(converted);
              return converted;
            },
          );
          final s2tInfo = await _resolveProvider(s2tProvider);
          s2tInfo.dispose();
          expect(s2tOutputs, equals(<String>['發現頭髮']));

          //    - manual Simplified under global s2t must NOT invoke s2t converter
          final manualSimpUnderS2tOutputs = <String>[];
          final manualSimpProvider = AiPageImageProvider(
            url: origUrl,
            state: const AiReaderState(
              aid: 910,
              translationEnabled: true,
              simplified: true,
              contentConvertMode: ContentConvertMode.s2t,
              translationPages: <String, List<Map<String, dynamic>>>{
                'data/910/01.jpg': onlyZsBoxes,
              },
            ),
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
            textConverterFn: (String text) {
              final converted = ccConvert(text);
              manualSimpUnderS2tOutputs.add(converted);
              return converted;
            },
          );
          final manualSimpInfo = await _resolveProvider(manualSimpProvider);
          manualSimpInfo.dispose();
          expect(manualSimpUnderS2tOutputs, isEmpty);

          //    - t2s with only-zh box converts '發現頭髮' -> '发现头发'
          expect(
            await setContentConvertMode(ContentConvertMode.t2s, persist: false),
            isTrue,
          );
          final t2sOutputs = <String>[];
          final t2sProvider = AiPageImageProvider(
            url: origUrl,
            state: stateT2s,
            cacheImageFn: fakeCache,
            pageKeyFn: _testPageKey,
            textConverterFn: (String text) {
              final converted = ccConvert(text);
              t2sOutputs.add(converted);
              return converted;
            },
          );
          final t2sInfo = await _resolveProvider(t2sProvider);
          t2sInfo.dispose();
          expect(t2sOutputs, equals(<String>['发现头发']));
        });
      },
    );
  });
}
