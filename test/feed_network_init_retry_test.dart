import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/feed_network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Object?> events;
  FeedNetworkPolicy? activePolicy;
  Directory? tempDir;

  setUp(() {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    events = StreamController<Object?>.broadcast();
    activePolicy = null;
    tempDir = null;
  });

  tearDown(() async {
    activePolicy?.dispose();
    activePolicy = null;
    await events.close();
    await feedNetwork.debugResetForTest();
    await closeStorage();
    final dir = tempDir;
    tempDir = null;
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    await Future<void>.delayed(Duration.zero);
  });

  test(
    'transient load failure stays conservative, never polls, and retries idempotently without duplicate monitoring',
    () async {
      var loadCalls = 0;
      var listenCalls = 0;
      final firstAttempt = Completer<String>();
      final policy = FeedNetworkPolicy.forTesting(
        loadProperty: () {
          loadCalls++;
          if (loadCalls == 1) return firstAttempt.future;
          return Future<String>.value('true');
        },
        saveProperty: (_) async {},
        networkEvents: () {
          listenCalls++;
          return events.stream;
        },
      );
      activePolicy = policy;

      // Concurrent calls share the active in-flight attempt.
      final first = policy.ensureInitialized();
      final second = policy.ensureInitialized();
      expect(identical(first, second), isTrue);

      await Future<void>.delayed(Duration.zero);
      expect(loadCalls, 1);
      expect(listenCalls, 1);

      // Fail attempt 1 transiently (e.g., storage not ready yet).
      firstAttempt.completeError(StateError('Storage is not initialized'));
      await Future.wait<void>([first, second]);
      await Future<void>.delayed(Duration.zero);

      expect(policy.allowMobilePreload, isFalse);
      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.kind, FeedNetworkKind.mobile);
      expect(policy.eager, isFalse);

      // Wi-Fi preloading still works strictly on Wi-Fi while mobile stays off.
      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);

      // Idle time never triggers background polling or automatic retries.
      await Future<void>.delayed(Duration.zero);
      expect(loadCalls, 1);
      expect(listenCalls, 1);

      // Subsequent ensureInitialized() retries once storage is ready,
      // without re-registering lifecycle observer or duplicating monitoring.
      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(loadCalls, 2);
      expect(listenCalls, 1);
      expect(policy.allowMobilePreload, isTrue);

      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);
      events.add('offline');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isFalse);

      // Once loaded, ensureInitialized() is cached and strictly idempotent.
      final third = policy.ensureInitialized();
      final fourth = policy.ensureInitialized();
      expect(identical(third, fourth), isTrue);
      await Future.wait<void>([third, fourth]);
      expect(loadCalls, 2);
      expect(listenCalls, 1);
    },
  );

  test(
    'repeated transient failures stay conservative until a later call succeeds',
    () async {
      var loadCalls = 0;
      final policy = FeedNetworkPolicy.forTesting(
        loadProperty: () async {
          loadCalls++;
          if (loadCalls < 3) {
            throw StateError('transient failure #$loadCalls');
          }
          return 'true';
        },
        saveProperty: (_) async {},
        networkEvents: () => events.stream,
      );
      activePolicy = policy;

      await policy.ensureInitialized();
      expect(loadCalls, 1);
      expect(policy.allowMobilePreload, isFalse);

      await policy.ensureInitialized();
      expect(loadCalls, 2);
      expect(policy.allowMobilePreload, isFalse);

      await policy.ensureInitialized();
      expect(loadCalls, 3);
      expect(policy.allowMobilePreload, isTrue);

      // Cached after success.
      await policy.ensureInitialized();
      expect(loadCalls, 3);
    },
  );

  test(
    'explicit user choice after or during a failed load wins and suppresses retries',
    () async {
      // Case 1: explicit toggle after a transient failure settles initialization.
      var loadCalls = 0;
      final saved = <bool>[];
      final policyAfter = FeedNetworkPolicy.forTesting(
        loadProperty: () async {
          loadCalls++;
          if (loadCalls == 1) {
            throw StateError('storage unavailable');
          }
          return 'false';
        },
        saveProperty: (value) async => saved.add(value),
        networkEvents: () => events.stream,
      );
      activePolicy = policyAfter;

      await policyAfter.ensureInitialized();
      expect(loadCalls, 1);
      expect(policyAfter.allowMobilePreload, isFalse);

      await policyAfter.setAllowMobilePreload(true);
      await policyAfter.ensureInitialized();
      expect(loadCalls, 1);
      expect(policyAfter.allowMobilePreload, isTrue);
      expect(saved, <bool>[true]);

      policyAfter.dispose();
      activePolicy = null;

      // Case 2: explicit toggle while load is in flight prevents a later retry
      // from reading stale persisted state after the in-flight load fails.
      var inFlightLoads = 0;
      final inFlightCompleter = Completer<String>();
      final policyDuring = FeedNetworkPolicy.forTesting(
        loadProperty: () {
          inFlightLoads++;
          if (inFlightLoads == 1) return inFlightCompleter.future;
          return Future<String>.value('true');
        },
        saveProperty: (_) async {},
        networkEvents: () => events.stream,
      );
      activePolicy = policyDuring;

      final initFuture = policyDuring.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(inFlightLoads, 1);

      await policyDuring.setAllowMobilePreload(false);
      inFlightCompleter.completeError(StateError('transient read error'));
      await initFuture;

      await policyDuring.ensureInitialized();
      expect(inFlightLoads, 1);
      expect(policyDuring.allowMobilePreload, isFalse);
    },
  );

  test(
    'background transient failure and retry never listen until foreground resume',
    () async {
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      var loadCalls = 0;
      var listenCalls = 0;
      final policy = FeedNetworkPolicy.forTesting(
        loadProperty: () async {
          loadCalls++;
          if (loadCalls == 1) throw StateError('storage unavailable');
          return 'true';
        },
        saveProperty: (_) async {},
        networkEvents: () {
          listenCalls++;
          return events.stream;
        },
      );
      activePolicy = policy;

      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(loadCalls, 1);
      expect(listenCalls, 0);
      expect(policy.allowMobilePreload, isFalse);
      expect(policy.eager, isFalse);

      // Retry while still backgrounded loads preference without listening.
      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(loadCalls, 2);
      expect(listenCalls, 0);
      expect(policy.allowMobilePreload, isTrue);
      expect(policy.eager, isFalse);

      // Resuming activates monitoring once and applies loaded mobile opt-in.
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await Future<void>.delayed(Duration.zero);
      expect(listenCalls, 1);
      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);
    },
  );

  test(
    'shared feedNetwork singleton recovers after pre-storage init and resets cleanly via debugResetForTest',
    () async {
      await closeStorage();
      await feedNetwork.debugResetForTest();

      // Calling ensureInitialized before initStorage fails transiently and stays off.
      await feedNetwork.ensureInitialized();
      expect(feedNetwork.allowMobilePreload, isFalse);

      // Once isolated storage is opened with a persisted opt-in, a subsequent
      // ensureInitialized() loads it cleanly.
      final dir = await Directory.systemTemp.createTemp('wnacg_feed_retry_');
      tempDir = dir;
      await initStorage(root: dir.path);
      await writeProperty('allow_mobile_preload', 'true');

      await feedNetwork.ensureInitialized();
      expect(feedNetwork.allowMobilePreload, isTrue);

      // Reset clears cached state without disposing the shared singleton.
      await feedNetwork.debugResetForTest();
      expect(feedNetwork.allowMobilePreload, isFalse);
      expect(feedNetwork.kind, FeedNetworkKind.other);
      expect(feedNetwork.eager, isFalse);

      await writeProperty('allow_mobile_preload', 'false');
      await feedNetwork.ensureInitialized();
      expect(feedNetwork.allowMobilePreload, isFalse);
    },
  );
}
