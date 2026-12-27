import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _FakeLifecycleClient implements AiReaderClient {
  final int aid;
  int statusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;
  int closeCalls = 0;

  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind, int callIndex)? onResult;

  _FakeLifecycleClient(this.aid);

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
  void close() {
    closeCalls++;
  }
}

String _testPageKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

void main() {
  group('AI lifecycle: logout, mirror switch, and initial login', () {
    testWidgets(
      'logout cancels polling, invalidates in-flight results, clears quota/layers, and closes client',
      (WidgetTester tester) async {
        var loggedIn = true;
        final createdClients = <_FakeLifecycleClient>[];
        final pendingColorStatus = Completer<Map<String, dynamic>>();
        AiReaderState? latest;

        _FakeLifecycleClient makeClient(int aid) {
          final client = _FakeLifecycleClient(aid);
          var colorCalls = 0;
          client.onStatus = (AiKind kind, int call) async {
            if (kind == AiKind.translation) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'quota': 80,
                'pages': 12,
              };
            }
            colorCalls++;
            if (colorCalls <= 2) {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'running',
                'total': 60,
                'pages': 12,
                'done_pages': 1,
              };
            }
            return pendingColorStatus.future;
          };
          client.onResult = (AiKind kind, int _) async {
            if (kind == AiKind.translation) {
              return const <String, dynamic>{
                'ok': 1,
                'pages': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'path': 'data/101/01.jpg',
                    'boxes': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'x': 0.1,
                        'y': 0.1,
                        'w': 0.3,
                        'h': 0.1,
                        'zs': '译文',
                      },
                    ],
                  },
                ],
              };
            }
            return const <String, dynamic>{
              'ok': 1,
              'pages': <String, dynamic>{
                'data/101/01.jpg': <String, dynamic>{
                  'url': 'https://cdn.example/color-01.jpg',
                },
              },
            };
          };
          createdClients.add(client);
          return client;
        }

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 101,
              pollInterval: const Duration(milliseconds: 50),
              pageKey: _testPageKey,
              isLoggedIn: () => loggedIn,
              clientFactory: makeClient,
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

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        expect(latest!.translationStatus.quota?.remaining, 80);
        expect(latest!.translationPages, hasLength(1));

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        expect(latest!.colorPages, hasLength(1));
        expect(latest!.colorStatus.quota?.remaining, 60);

        // Trigger timer so color status call #5 is in-flight (panel open tr+color + tr enable + color enable + poll).
        await tester.pump(const Duration(milliseconds: 60));
        final firstClient = createdClients.single;
        final callsBeforeLogout = firstClient.statusCalls;
        expect(callsBeforeLogout, 5);

        // Logout: must reset, close old client, cancel timers, and clear state.
        loggedIn = false;
        loginEvent.value++;
        await tester.pump();

        expect(firstClient.closeCalls, 1);
        expect(latest!.loggedIn, isFalse);
        expect(latest!.enabled, isFalse);
        expect(latest!.translationStatus.quota, isNull);
        expect(latest!.colorStatus.quota, isNull);
        expect(latest!.translationPages, isEmpty);
        expect(latest!.colorPages, isEmpty);

        // Late in-flight response from before logout must be discarded.
        pendingColorStatus.complete(const <String, dynamic>{
          'ok': 1,
          'state': 'running',
          'total': 99,
          'pages': 12,
          'done_pages': 2,
        });
        await tester.pump(const Duration(milliseconds: 120));

        expect(firstClient.statusCalls, callsBeforeLogout);
        expect(latest!.enabled, isFalse);
        expect(latest!.colorStatus.quota, isNull);
        expect(latest!.colorPages, isEmpty);
      },
    );

    testWidgets(
      'mirror switch cancels polling, discards stale results, clears state, and recreates client',
      (WidgetTester tester) async {
        final createdClients = <_FakeLifecycleClient>[];
        final staleResponse = Completer<Map<String, dynamic>>();
        AiReaderState? latest;

        _FakeLifecycleClient makeClient(int aid) {
          final client = _FakeLifecycleClient(aid);
          final index = createdClients.length;
          if (index == 0) {
            client.onStatus = (AiKind kind, int call) async {
              if (kind == AiKind.translation) {
                return const <String, dynamic>{'ok': 1, 'state': 'none'};
              }
              if (call <= 3) {
                return const <String, dynamic>{
                  'ok': 1,
                  'state': 'running',
                  'total': 45,
                  'pages': 8,
                  'done_pages': 1,
                };
              }
              return staleResponse.future;
            };
            client.onResult = (AiKind kind, int _) async {
              return const <String, dynamic>{
                'ok': 1,
                'pages': <String, dynamic>{
                  'data/202/01.jpg': <String, dynamic>{
                    'url': 'https://mirror-a.example/c1.jpg',
                  },
                },
              };
            };
          } else {
            client.onStatus = (AiKind kind, int _) async {
              return const <String, dynamic>{
                'ok': 1,
                'state': 'none',
                'total': 12,
                'pages': 8,
                'need_pages': 8,
              };
            };
          }
          createdClients.add(client);
          return client;
        }

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 202,
              pollInterval: const Duration(milliseconds: 50),
              pageKey: _testPageKey,
              isLoggedIn: () => true,
              clientFactory: makeClient,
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

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        expect(latest!.colorPages, hasLength(1));
        expect(latest!.colorStatus.quota?.remaining, 45);

        // Start poll in-flight (panel open tr+color + color enable + scheduled poll = 4), then switch mirror.
        await tester.pump(const Duration(milliseconds: 60));
        final oldClient = createdClients.single;
        final oldCalls = oldClient.statusCalls;
        expect(oldCalls, 4);

        hostEvent.value++;
        await tester.pump();

        expect(oldClient.closeCalls, 1);
        expect(latest!.enabled, isFalse);
        expect(latest!.colorStatus.quota, isNull);
        expect(latest!.colorPages, isEmpty);

        // Stale response from mirror A must not overwrite mirror B state.
        staleResponse.complete(const <String, dynamic>{
          'ok': 1,
          'state': 'running',
          'total': 45,
          'pages': 8,
          'done_pages': 3,
        });
        await tester.pump(const Duration(milliseconds: 120));
        expect(oldClient.statusCalls, oldCalls);
        expect(latest!.colorPages, isEmpty);

        // Re-enabling on new mirror creates a fresh client.
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);
        await tester.pumpAndSettle();

        expect(createdClients, hasLength(2));
        expect(latest!.colorStatus.quota?.remaining, 12);
        expect(latest!.colorPages, isEmpty);
      },
    );

    testWidgets(
      'initial login flow keeps user-enabled feature active and refreshes after login',
      (WidgetTester tester) async {
        var loggedIn = false;
        final client = _FakeLifecycleClient(303);
        client.onStatus = (AiKind kind, int _) async {
          if (!loggedIn) {
            return const <String, dynamic>{'ok': 0, 'login': 1};
          }
          return const <String, dynamic>{
            'ok': 1,
            'state': 'none',
            'quota': 30,
            'pages': 10,
          };
        };

        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 303,
              pageKey: _testPageKey,
              isLoggedIn: () => loggedIn,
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

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();
        expect(latest!.translationEnabled, isTrue);
        expect(latest!.translationStatus.state, AiTaskState.login);

        // Intermediate LoginState.logging broadcast while still not logged in must NOT reset.
        loginEvent.value++;
        await tester.pump();
        expect(client.closeCalls, 0);
        expect(latest!.translationEnabled, isTrue);

        // Login completes -> keeps translation enabled and refreshes quota without auto-request.
        loggedIn = true;
        loginEvent.value++;
        await tester.pumpAndSettle();

        expect(client.closeCalls, 0);
        expect(client.requestCalls, 0);
        expect(latest!.loggedIn, isTrue);
        expect(latest!.translationEnabled, isTrue);
        expect(latest!.translationStatus.state, AiTaskState.none);
        expect(latest!.translationStatus.quota?.remaining, 30);
      },
    );
  });

  group('AI lifecycle: bounded polling and POST unknown-result guard', () {
    testWidgets(
      'stops running poll after maxPolls, switches to manual refresh, and never auto-resubmits',
      (WidgetTester tester) async {
        var finishTask = false;
        final client = _FakeLifecycleClient(404);
        client.onStatus = (AiKind kind, int _) async {
          if (finishTask) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': 6,
              'done_pages': 6,
            };
          }
          return const <String, dynamic>{
            'ok': 1,
            'state': 'running',
            'pages': 6,
            'done_pages': 2,
          };
        };
        client.onResult = (AiKind kind, int _) async {
          return const <String, dynamic>{
            'ok': 1,
            'pages': <String, dynamic>{
              'data/404/01.jpg': <String, dynamic>{
                'url': 'https://cdn.example/404-01.jpg',
              },
            },
          };
        };

        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 404,
              pollInterval: const Duration(milliseconds: 30),
              maxPolls: 2,
              pageKey: _testPageKey,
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

        final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
        await tester.ensureVisible(colorSwitch);
        await tester.pump();
        await tester.tap(colorSwitch);

        // Panel open read-only checks (2) + enable check (3) + 2 automatic polls (4, 5), then must stop.
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }

        expect(client.statusCalls, 5);
        expect(client.requestCalls, 0);
        expect(find.textContaining('已暂停自动轮询'), findsOneWidget);
        expect(find.text('刷新状态'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('ai_request_color')),
          findsNothing,
        );

        // Manual refresh queries status again without submitting a new request.
        finishTask = true;
        final refreshBtn = find.text('刷新状态');
        await tester.ensureVisible(refreshBtn);
        await tester.pump();
        await tester.tap(refreshBtn);
        await tester.pumpAndSettle();

        expect(client.statusCalls, 6);
        expect(client.requestCalls, 0);
        expect(latest!.colorStatus.state, AiTaskState.done);
        expect(latest!.colorPages, hasLength(1));
      },
    );

    testWidgets(
      'POST timeout/failure reports unknown result and blocks duplicate submission until refreshed',
      (WidgetTester tester) async {
        var failStatusRefresh = false;
        var nextStatusAfterSubmit = const <String, dynamic>{
          'ok': 1,
          'state': 'none',
          'quota': 50,
          'pages': 12,
        };
        final client = _FakeLifecycleClient(505);
        client.onStatus = (AiKind kind, int _) async {
          if (failStatusRefresh) {
            throw const SocketException('offline');
          }
          return nextStatusAfterSubmit;
        };
        client.onRequest = (AiKind kind, String? _, bool _) async {
          throw TimeoutException('request timed out');
        };

        AiReaderState? latest;

        await tester.pumpWidget(
          MaterialApp(
            home: AiReaderScope(
              aid: 505,
              pollInterval: const Duration(milliseconds: 100),
              pageKey: _testPageKey,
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

        await tester.tap(find.byKey(const ValueKey<String>('ai_switch_translation')));
        await tester.pumpAndSettle();

        final reqBtn = find.byKey(const ValueKey<String>('ai_request_translation'));
        expect(reqBtn, findsOneWidget);

        await tester.tap(reqBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认发起'));
        await tester.pumpAndSettle();

        expect(client.requestCalls, 1);
        expect(latest!.translationStatus.state, AiTaskState.unknown);
        expect(latest!.translationStatus.canRequest, isFalse);
        expect(find.textContaining('提交结果未知'), findsOneWidget);
        expect(find.text('刷新状态'), findsOneWidget);
        expect(reqBtn, findsNothing);

        // Failed refresh must keep submission blocked.
        failStatusRefresh = true;
        final refreshBtn = find.text('刷新状态');
        await tester.ensureVisible(refreshBtn);
        await tester.pump();
        await tester.tap(refreshBtn);
        await tester.pumpAndSettle();

        expect(latest!.translationStatus.state, AiTaskState.unknown);
        expect(latest!.translationStatus.canRequest, isFalse);
        expect(find.textContaining('提交结果未知'), findsOneWidget);
        expect(reqBtn, findsNothing);

        // Successful refresh confirms server queued the task -> no duplicate charge.
        failStatusRefresh = false;
        nextStatusAfterSubmit = const <String, dynamic>{
          'ok': 1,
          'state': 'queued',
          'quota': 38,
          'pages': 12,
        };
        await tester.ensureVisible(refreshBtn);
        await tester.pump();
        await tester.tap(refreshBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        expect(client.requestCalls, 1);
        expect(latest!.translationStatus.state, AiTaskState.queued);
        expect(reqBtn, findsNothing);

        // Dispose to stop active queued polling timer cleanly before test ends.
        await tester.pumpWidget(
          const MaterialApp(
            key: ValueKey<String>('disposed'),
            home: SizedBox.shrink(),
          ),
        );
      },
    );
  });

  group('AiPageImageProvider cache key & error sanitization', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('ai_lifecycle_test_');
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
      'cache key keeps only current-page data and omits full URL from error reports',
      (WidgetTester tester) async {
        const secretUrl =
            'https://img.example/data/900/01.jpg?sign=secret_token_123';
        const pageColorUrl = 'https://color.example/c/900/01.jpg?sig=c_secret';
        const boxes = <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.1,
            'y': 0.1,
            'w': 0.4,
            'h': 0.2,
            'zs': '测试',
          },
        ];

        const stateA = AiReaderState(
          aid: 900,
          colorEnabled: true,
          translationEnabled: true,
          colorPages: <String, String>{
            'data/900/01.jpg': pageColorUrl,
            'data/900/02.jpg': 'https://color.example/c/900/02.jpg',
          },
          translationPages: <String, List<Map<String, dynamic>>>{
            'data/900/01.jpg': boxes,
            'data/900/02.jpg': boxes,
          },
        );
        const stateB = AiReaderState(
          aid: 901,
          colorEnabled: true,
          translationEnabled: true,
          colorPages: <String, String>{
            'data/900/01.jpg': pageColorUrl,
          },
          translationPages: <String, List<Map<String, dynamic>>>{
            'data/900/01.jpg': boxes,
          },
        );

        final providerA = AiPageImageProvider(
          url: secretUrl,
          state: stateA,
          pageKeyFn: _testPageKey,
        );
        final providerB = AiPageImageProvider(
          url: secretUrl,
          state: stateB,
          pageKeyFn: _testPageKey,
        );

        final keyA = await providerA.obtainKey(ImageConfiguration.empty);
        final keyB = await providerB.obtainKey(ImageConfiguration.empty);
        expect(keyA, equals(keyB));
        expect(keyA.hashCode, equals(keyB.hashCode));
        expect(keyA.toString(), isNot(contains('img.example')));
        expect(keyA.toString(), isNot(contains('secret_token_123')));

        await tester.runAsync(() async {
          final emptyFile = File(
            '${tempDir.path}${Platform.pathSeparator}empty.png',
          )..writeAsBytesSync(const <int>[], flush: true);

          final errorDone = Completer<FlutterErrorDetails>();
          final originalOnError = FlutterError.onError;
          FlutterError.onError = (FlutterErrorDetails details) {
            if (!errorDone.isCompleted) {
              errorDone.complete(details);
            }
          };

          final emptyProvider = AiPageImageProvider(
            url: secretUrl,
            state: const AiReaderState(aid: 900),
            pageKeyFn: _testPageKey,
            cacheImageFn: (String _) async => CacheImageResult(
              localPath: emptyFile.path,
              width: 1,
              height: 1,
            ),
          );
          final stream = emptyProvider.resolve(ImageConfiguration.empty);
          final listener = ImageStreamListener((ImageInfo info, bool _) {
            info.dispose();
          });
          stream.addListener(listener);
          try {
            final details = await errorDone.future.timeout(
              const Duration(seconds: 5),
            );
            final collectorNodes =
                details.informationCollector?.call() ?? const <DiagnosticsNode>[];
            final collectorText =
                collectorNodes.map((DiagnosticsNode n) => n.toString()).join('\n');
            final dump =
                '${details.exceptionAsString()}\n$collectorText\n${details.toString()}';
            expect(dump, isNot(contains('https://img.example')));
            expect(dump, isNot(contains('secret_token_123')));
            expect(dump, isNot(contains('Original URL:')));
          } finally {
            stream.removeListener(listener);
            FlutterError.onError = originalOnError;
          }
        });
      },
    );
  });
}
