// Synthetic offline regressions for AI write-in-flight guards.
// No network, accounts, credentials, or real site calls.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/screens/components/ai_reader.dart';

class _GuardClient implements AiReaderClient {
  int statusCalls = 0;
  int translationStatusCalls = 0;
  int colorStatusCalls = 0;
  int requestCalls = 0;
  int resultCalls = 0;
  int closeCalls = 0;
  final List<AiKind> requestedKinds = <AiKind>[];
  final List<String?> requestedStyles = <String?>[];
  final List<bool> requestedPools = <bool>[];

  Future<Map<String, dynamic>> Function(AiKind kind)? onStatus;
  Future<Map<String, dynamic>> Function(AiKind kind, String? style, bool pool)?
      onRequest;
  Future<Map<String, dynamic>> Function(AiKind kind)? onResult;

  @override
  Future<Map<String, dynamic>> status(AiKind kind) {
    statusCalls++;
    if (kind == AiKind.color) {
      colorStatusCalls++;
    } else {
      translationStatusCalls++;
    }
    final handler = onStatus;
    if (handler != null) return handler(kind);
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'idle',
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
    if (handler != null) return handler(kind, style, pool);
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'state': 'queued',
    });
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) {
    resultCalls++;
    final handler = onResult;
    if (handler != null) return handler(kind);
    return Future<Map<String, dynamic>>.value(const <String, dynamic>{
      'ok': 1,
      'pages': <String, dynamic>{},
    });
  }

  @override
  void close() {
    closeCalls++;
  }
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

String _pageKey(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

Widget _buildGuardApp({
  required AiReaderClient Function(int aid) clientFactory,
  required int aid,
  required void Function(AiReaderState state) onState,
  bool Function()? isLoggedIn,
}) {
  return MaterialApp(
    home: AiReaderScope(
      aid: aid,
      pollInterval: const Duration(milliseconds: 20),
      pageKey: _pageKey,
      isLoggedIn: isLoggedIn ?? () => true,
      clientFactory: clientFactory,
      child: Scaffold(
        appBar: AppBar(actions: const <Widget>[AiReaderButton()]),
        body: Builder(
          builder: (BuildContext context) {
            onState(AiReaderScope.of(context)!);
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
}

Finder _headerRefreshButton() => find.ancestor(
      of: find.byIcon(Icons.refresh),
      matching: find.byType(IconButton),
    );

void main() {
  testWidgets(
    'held translation POST ignores refresh/toggle and timeout lands unknown once',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      final client = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.translation) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 10,
              'pages': 5,
            };
          }
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;

      AiReaderState? latest;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: (_) => client,
          aid: 4401,
          onState: (AiReaderState state) => latest = state,
        ),
      );

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();

      final trSwitch =
          find.byKey(const ValueKey<String>('ai_switch_translation'));
      await tester.ensureVisible(trSwitch);
      await tester.tap(trSwitch);
      await tester.pumpAndSettle();
      expect(latest!.translationEnabled, isTrue);
      expect(latest!.translationStatus.canRequest, isTrue);

      final statusCallsBeforePost = client.statusCalls;
      await tester.tap(
        find.byKey(const ValueKey<String>('ai_request_translation')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认发起'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(client.requestCalls, 1);
      expect(client.requestedKinds, <AiKind>[AiKind.translation]);
      expect(latest!.translationStatus.requesting, isTrue);
      expect(latest!.translationStatus.state, AiTaskState.none);

      // Both UI affordances are disabled while the write is in flight.
      expect(tester.widget<Switch>(trSwitch).onChanged, isNull);
      expect(
        tester.widget<IconButton>(_headerRefreshButton()).onPressed,
        isNull,
      );

      // Concurrent refresh/toggle attempts must not bump the write epoch or
      // issue any extra GET/POST.
      await tester.tap(trSwitch, warnIfMissed: false);
      await tester.tap(_headerRefreshButton(), warnIfMissed: false);
      await tester.pump();
      expect(client.statusCalls, statusCallsBeforePost);
      expect(client.requestCalls, 1);
      expect(latest!.translationStatus.requesting, isTrue);

      pendingPost.completeError(TimeoutException('held POST timed out'));
      await tester.pumpAndSettle();

      expect(client.requestCalls, 1);
      expect(latest!.translationStatus.state, AiTaskState.unknown);
      expect(latest!.translationStatus.requesting, isFalse);
      expect(latest!.translationStatus.canRequest, isFalse);
      expect(latest!.translationStatus.error, contains('提交结果未知'));
      expect(
        find.byKey(const ValueKey<String>('ai_request_translation')),
        findsNothing,
      );

      await tester.pump(const Duration(milliseconds: 150));
      expect(client.requestCalls, 1);
      expect(client.statusCalls, statusCallsBeforePost);
    },
  );

  testWidgets(
    'held color POST ignores refresh/toggle and timeout lands unknown once',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      final client = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.color) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'style': 'default',
              'styles': _styles,
              'free': 5,
              'paid': 5,
              'total': 10,
              'pages': 5,
              'need_pages': 5,
              'eligible': 1,
              'new_account_wait': 0,
            };
          }
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;

      AiReaderState? latest;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: (_) => client,
          aid: 4402,
          onState: (AiReaderState state) => latest = state,
        ),
      );

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();

      final colorSwitch =
          find.byKey(const ValueKey<String>('ai_switch_color'));
      await tester.ensureVisible(colorSwitch);
      await tester.tap(colorSwitch);
      await tester.pumpAndSettle();
      expect(latest!.colorEnabled, isTrue);
      expect(latest!.colorStatus.canRequest, isTrue);

      final statusCallsBeforePost = client.statusCalls;
      await tester.tap(find.byKey(const ValueKey<String>('ai_request_color')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认发起'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(client.requestCalls, 1);
      expect(client.requestedKinds, <AiKind>[AiKind.color]);
      expect(client.requestedStyles, <String?>['default']);
      expect(client.requestedPools, <bool>[false]);
      expect(latest!.colorStatus.requesting, isTrue);
      expect(latest!.colorStatus.state, AiTaskState.none);

      expect(tester.widget<Switch>(colorSwitch).onChanged, isNull);
      expect(
        tester.widget<IconButton>(_headerRefreshButton()).onPressed,
        isNull,
      );

      await tester.tap(colorSwitch, warnIfMissed: false);
      await tester.tap(_headerRefreshButton(), warnIfMissed: false);
      await tester.pump();
      expect(client.statusCalls, statusCallsBeforePost);
      expect(client.requestCalls, 1);
      expect(latest!.colorStatus.requesting, isTrue);

      pendingPost.completeError(TimeoutException('held POST timed out'));
      await tester.pumpAndSettle();

      expect(client.requestCalls, 1);
      expect(latest!.colorStatus.state, AiTaskState.unknown);
      expect(latest!.colorStatus.requesting, isFalse);
      expect(latest!.colorStatus.canRequest, isFalse);
      expect(latest!.colorStatus.error, contains('提交结果未知'));
      expect(
        find.byKey(const ValueKey<String>('ai_request_color')),
        findsNothing,
      );

      await tester.pump(const Duration(milliseconds: 150));
      expect(client.requestCalls, 1);
      expect(client.statusCalls, statusCallsBeforePost);
    },
  );

  testWidgets(
    'held color pool contribution ignores concurrent refresh/toggle, clears snapshot, and lands unknown on timeout',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      const poolPayload = <String, dynamic>{
        'ok': 1,
        'state': 'pool',
        'style': 'default',
        'styles': _styles,
        'need': 20,
        'got': 10,
        'mine': 0,
        'total': 4,
        'free': 2,
        'paid': 2,
        'eligible': 1,
      };
      final client = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.color) return poolPayload;
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;

      AiReaderState? latest;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: (_) => client,
          aid: 4403,
          onState: (AiReaderState state) => latest = state,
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
      await tester.pump(const Duration(milliseconds: 250));

      expect(client.requestCalls, 1);
      expect(client.requestedKinds, <AiKind>[AiKind.color]);
      expect(client.requestedPools, <bool>[true]);
      expect(latest!.colorStatus.requesting, isTrue);
      expect(latest!.colorStatus.state, AiTaskState.pool);
      expect(latest!.colorStatusFetchedAt, isNull);

      final statusCallsAfterPostStart = client.statusCalls;
      final colorSwitch =
          find.byKey(const ValueKey<String>('ai_switch_color'));
      expect(tester.widget<Switch>(colorSwitch).onChanged, isNull);
      expect(
        tester.widget<IconButton>(_headerRefreshButton()).onPressed,
        isNull,
      );

      await tester.ensureVisible(colorSwitch);
      await tester.pump();
      await tester.tap(colorSwitch, warnIfMissed: false);
      await tester.ensureVisible(_headerRefreshButton());
      await tester.pump();
      await tester.tap(_headerRefreshButton(), warnIfMissed: false);
      await tester.pump();
      expect(client.statusCalls, statusCallsAfterPostStart);
      expect(client.requestCalls, 1);
      expect(latest!.colorStatus.requesting, isTrue);
      expect(latest!.colorStatus.state, AiTaskState.pool);
      expect(latest!.colorStatusFetchedAt, isNull);

      pendingPost.completeError(TimeoutException('held POST timed out'));
      await tester.pumpAndSettle();

      expect(client.requestCalls, 1);
      expect(latest!.colorStatus.state, AiTaskState.unknown);
      expect(latest!.colorStatus.requesting, isFalse);
      expect(latest!.colorStatus.canContributeColorPool, isFalse);
      expect(latest!.colorStatus.error, contains('投入结果未知'));
      expect(latest!.colorStatusFetchedAt, isNull);
      expect(contributeBtn, findsNothing);
      expect(client.statusCalls, statusCallsAfterPostStart);

      await tester.pump(const Duration(milliseconds: 150));
      expect(client.requestCalls, 1);
      expect(client.statusCalls, statusCallsAfterPostStart);
    },
  );

  testWidgets(
    'book change during held POST discards stale result for the new work',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      final oldClient = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.translation) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 10,
              'pages': 5,
            };
          }
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;
      final newClient = _GuardClient();

      AiReaderState? latest;
      AiReaderClient factory(int aid) => aid == 4404 ? oldClient : newClient;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: factory,
          aid: 4404,
          onState: (AiReaderState state) => latest = state,
        ),
      );

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();
      final trSwitch =
          find.byKey(const ValueKey<String>('ai_switch_translation'));
      await tester.ensureVisible(trSwitch);
      await tester.tap(trSwitch);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('ai_request_translation')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认发起'));
      await tester.pump();
      expect(oldClient.requestCalls, 1);

      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: factory,
          aid: 4405,
          onState: (AiReaderState state) => latest = state,
        ),
      );
      await tester.pump();
      pendingPost.complete(
        const <String, dynamic>{
          'ok': 1,
          'state': 'queued',
          'quota': 2,
          'pages': 5,
        },
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(latest!.aid, 4405);
      expect(latest!.translationStatus.state, AiTaskState.idle);
      expect(latest!.translationStatus.requesting, isFalse);
      expect(oldClient.requestCalls, 1);
      expect(newClient.requestCalls, 0);
    },
  );

  testWidgets(
    'logout/session change during held POST discards stale timeout result',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      var loggedIn = true;
      final client = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.translation) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 10,
              'pages': 5,
            };
          }
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;

      AiReaderState? latest;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: (_) => client,
          aid: 4406,
          isLoggedIn: () => loggedIn,
          onState: (AiReaderState state) => latest = state,
        ),
      );

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();
      final trSwitch =
          find.byKey(const ValueKey<String>('ai_switch_translation'));
      await tester.ensureVisible(trSwitch);
      await tester.tap(trSwitch);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('ai_request_translation')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认发起'));
      await tester.pump();
      expect(client.requestCalls, 1);

      loggedIn = false;
      loginEvent.broadcast();
      await tester.pump();
      loggedIn = true;
      loginEvent.broadcast();
      await tester.pump();

      pendingPost.completeError(TimeoutException('held POST timed out'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(client.requestCalls, 1);
      expect(latest!.translationStatus.state, AiTaskState.idle);
      expect(latest!.translationStatus.requesting, isFalse);
      expect(latest!.translationStatus.error, isNull);
    },
  );

  testWidgets(
    'dispose during held POST discards late timeout without emitting',
    (WidgetTester tester) async {
      final pendingPost = Completer<Map<String, dynamic>>();
      final client = _GuardClient()
        ..onStatus = (AiKind kind) async {
          if (kind == AiKind.translation) {
            return const <String, dynamic>{
              'ok': 1,
              'state': 'none',
              'quota': 10,
              'pages': 5,
            };
          }
          return const <String, dynamic>{'ok': 1, 'state': 'idle'};
        }
        ..onRequest = (AiKind kind, String? style, bool pool) =>
            pendingPost.future;

      AiReaderState? latest;
      await tester.pumpWidget(
        _buildGuardApp(
          clientFactory: (_) => client,
          aid: 4407,
          onState: (AiReaderState state) => latest = state,
        ),
      );

      await tester.tap(find.byType(AiReaderButton));
      await tester.pumpAndSettle();
      final trSwitch =
          find.byKey(const ValueKey<String>('ai_switch_translation'));
      await tester.ensureVisible(trSwitch);
      await tester.tap(trSwitch);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('ai_request_translation')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认发起'));
      await tester.pump();
      expect(client.requestCalls, 1);

      final stateBeforeDispose = latest;
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey<String>('disposed'),
          home: SizedBox.shrink(),
        ),
      );
      await tester.pump();
      expect(client.closeCalls, greaterThanOrEqualTo(1));

      pendingPost.completeError(TimeoutException('held POST timed out'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(tester.takeException(), isNull);
      expect(client.requestCalls, 1);
      expect(stateBeforeDispose!.translationStatus.state, isNot(AiTaskState.unknown));
      expect(latest, same(stateBeforeDispose));
    },
  );
}
