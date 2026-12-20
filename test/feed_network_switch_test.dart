import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/feed_network.dart';

const _channelName = 'wnacg/feed_network';
const _channel = MethodChannel(_channelName);
const _codec = StandardMethodCodec();
const _propertyKey = 'allow_mobile_preload';

/// Deliver a native EventChannel envelope, not a call to debugSetKind or a
/// substitute policy. Await the messenger acknowledgement before flushing Dart.
Future<void> _sendEnvelope(WidgetTester tester, ByteData envelope) async {
  final acknowledged = Completer<void>();
  tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _channelName,
    envelope,
    (_) => acknowledged.complete(),
  );
  await acknowledged.future;
  await tester.pump();
}

Future<void> _send(WidgetTester tester, Object? event) =>
    _sendEnvelope(tester, _codec.encodeSuccessEnvelope(event));

Future<void> _flushPlatformTasks(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1)),
  );
  await tester.pump();
}

Future<void> _initialize(
  WidgetTester tester,
  FeedNetworkPolicy policy,
  List<String> calls,
) async {
  await tester.runAsync(policy.ensureInitialized);
  // Flush the asynchronous serialized EventChannel listen activation on the
  // real host loop; a fake-frame pump alone does not run platform futures.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 1)),
  );
  await tester.pump();
  expect(
    calls.where((call) => call == 'listen'),
    hasLength(1),
    reason: 'Must actually subscribe to the mocked Android EventChannel. '
        'Platform.isAndroid ignores debugDefaultTargetPlatformOverride on a '
        'desktop host; do not skip this assertion or replace events with '
        'debugSetKind, which would hide an untested production path.',
  );
}

void _expectPolicy(
  FeedNetworkPolicy policy,
  FeedNetworkKind kind, {
  required bool eager,
  required bool allowed,
}) {
  expect(policy.kind, kind);
  expect(policy.eager, eager);
  expect(policy.allowMobilePreload, allowed);
}

/// Only the platform boundary is mocked; storage and policy are production code.
/// Runtime SQLite artifacts stay in a unique directory inside this worktree.
/// No system temp, path-provider lookup, HTTP, widgets, or device is involved.
void _networkTest(
  String description,
  Future<void> Function(
    WidgetTester tester,
    FeedNetworkPolicy policy,
    List<String> calls,
  ) body,
) {
  testWidgets(description, (tester) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final calls = <String>[];
    Directory? root;
    FeedNetworkPolicy? policy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      (call) async {
        calls.add(call.method);
        expect(call.method, anyOf('listen', 'cancel'));
        return null;
      },
    );

    try {
      await tester.runAsync(() async {
        final build = Directory('${Directory.current.path}/build');
        await build.create(recursive: true);
        final isolated = await build.createTemp('feed_network_switch_');
        root = isolated;
        await initStorage(root: isolated.path);
      });
      // Explicitly enable the production EventChannel on desktop test hosts;
      // Platform.isAndroid/defaultTargetPlatform are not a reliable host proxy.
      final activePolicy = FeedNetworkPolicy(monitorNetwork: true);
      policy = activePolicy;
      await body(tester, activePolicy, calls);
    } finally {
      policy?.dispose();
      await tester.pump();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = previousPlatform;
      await tester.runAsync(() async {
        await closeStorage();
        final isolated = root;
        if (isolated != null && await isolated.exists()) {
          await isolated.delete(recursive: true);
        }
      });
    }
  });
}

void main() {
  _networkTest(
    'native wifi -> mobile -> offline -> wifi updates listeners conservatively',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      _expectPolicy(
        policy,
        FeedNetworkKind.other,
        eager: false,
        allowed: false,
      );
      final observed = <(FeedNetworkKind, bool, bool)>[];
      void record() => observed.add((
        policy.kind,
        policy.eager,
        policy.allowMobilePreload,
      ));
      policy.addListener(record);
      try {
        for (final event in ['wifi', 'mobile', 'offline', 'wifi']) {
          await _send(tester, event);
        }
        expect(observed, [
          (FeedNetworkKind.wifi, true, false),
          (FeedNetworkKind.mobile, false, false),
          (FeedNetworkKind.offline, false, false),
          (FeedNetworkKind.wifi, true, false),
        ]);
        await _send(tester, 'wifi');
        expect(observed, hasLength(4), reason: 'No duplicate feed wake-up.');
        expect(calls, ['listen']);
      } finally {
        policy.removeListener(record);
      }
    },
  );

  _networkTest(
    'explicit refusal survives repeated native network transitions',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      // An explicit false must be written even when the default is already false.
      await tester.runAsync(() => policy.setAllowMobilePreload(false));
      for (var cycle = 0; cycle < 2; cycle++) {
        await _send(tester, 'wifi');
        _expectPolicy(policy, FeedNetworkKind.wifi, eager: true, allowed: false);
        await _send(tester, 'mobile');
        _expectPolicy(
          policy,
          FeedNetworkKind.mobile,
          eager: false,
          allowed: false,
        );
        await _send(tester, 'offline');
        _expectPolicy(
          policy,
          FeedNetworkKind.offline,
          eager: false,
          allowed: false,
        );
      }
      expect(await tester.runAsync(() => readProperty(_propertyKey)), 'false');
      expect(calls, ['listen']);
    },
  );

  _networkTest(
    'opt-in survives switching; offline and unknown never become eager; '
    'only explicit disabling resets the choice',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      await _send(tester, 'mobile');
      await tester.runAsync(() => policy.setAllowMobilePreload(true));
      _expectPolicy(policy, FeedNetworkKind.mobile, eager: true, allowed: true);
      for (final event in ['wifi', 'offline', 'other', 'mobile', 'wifi', 'mobile']) {
        await _send(tester, event);
        expect(policy.allowMobilePreload, isTrue);
        expect(policy.eager, event == 'wifi' || event == 'mobile');
        expect(await tester.runAsync(() => readProperty(_propertyKey)), 'true');
      }

      await tester.runAsync(() => policy.setAllowMobilePreload(false));
      for (final event in ['offline', 'wifi', 'mobile']) {
        await _send(tester, event);
      }
      _expectPolicy(policy, FeedNetworkKind.mobile, eager: false, allowed: false);
      expect(await tester.runAsync(() => readProperty(_propertyKey)), 'false');
    },
  );

  _networkTest(
    'initialization is idempotent and background initialization does not listen',
    (tester, policy, calls) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.runAsync(() async {
        final first = policy.ensureInitialized();
        final second = policy.ensureInitialized();
        expect(identical(first, second), isTrue);
        await Future.wait([first, second]);
      });
      await tester.pump();
      expect(calls, isEmpty);
      expect(policy.eager, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _initialize(tester, policy, calls);
      await _send(tester, 'wifi');
      _expectPolicy(policy, FeedNetworkKind.wifi, eager: true, allowed: false);
      await _initialize(tester, policy, calls);
      expect(calls, ['listen']);
    },
  );

  _networkTest(
    'pause cancels once, ignores background events, and resume resubscribes '
    'without clearing mobile opt-in',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      await tester.runAsync(() => policy.setAllowMobilePreload(true));
      await _send(tester, 'mobile');
      final observations = <FeedNetworkKind>[];
      void record() => observations.add(policy.kind);
      policy.addListener(record);
      try {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _flushPlatformTasks(tester);
        expect(calls, ['listen', 'cancel']);
        observations.clear();
        await _send(tester, 'offline');
        expect(observations, isEmpty, reason: 'No background subscription.');
        expect(policy.allowMobilePreload, isTrue);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _flushPlatformTasks(tester);
        expect(calls, ['listen', 'cancel', 'listen']);
        await _send(tester, 'offline');
        _expectPolicy(
          policy,
          FeedNetworkKind.offline,
          eager: false,
          allowed: true,
        );
        await _send(tester, 'wifi');
        await _send(tester, 'mobile');
        _expectPolicy(policy, FeedNetworkKind.mobile, eager: true, allowed: true);
        await tester.runAsync(policy.ensureInitialized);
        await tester.pump();
        expect(calls, ['listen', 'cancel', 'listen']);
        expect(await tester.runAsync(() => readProperty(_propertyKey)), 'true');
      } finally {
        policy.removeListener(record);
      }
    },
  );

  _networkTest(
    'native stream error downgrades to other and later events recover '
    'without revoking mobile opt-in',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      await tester.runAsync(() => policy.setAllowMobilePreload(true));
      await _send(tester, 'wifi');
      expect(policy.eager, isTrue);
      await _sendEnvelope(
        tester,
        _codec.encodeErrorEnvelope(
          code: 'NETWORK_UNAVAILABLE',
          message: 'Synthetic platform stream failure',
        ),
      );
      _expectPolicy(policy, FeedNetworkKind.other, eager: false, allowed: true);
      expect(tester.takeException(), isNull, reason: 'Stream errors are handled.');
      await _send(tester, 'mobile');
      _expectPolicy(policy, FeedNetworkKind.mobile, eager: true, allowed: true);
      expect(calls, ['listen']);
    },
  );

  _networkTest(
    'unrecognized platform payloads conservatively reset a previous wifi event',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      await tester.runAsync(() => policy.setAllowMobilePreload(true));
      for (final payload in <Object?>[
        'other',
        'WIFI',
        'ethernet',
        '',
        null,
        1,
        {'kind': 'wifi'},
      ]) {
        await _send(tester, 'wifi');
        await _send(tester, payload);
        _expectPolicy(policy, FeedNetworkKind.other, eager: false, allowed: true);
      }
      await _send(tester, 'wifi');
      _expectPolicy(policy, FeedNetworkKind.wifi, eager: true, allowed: true);
    },
  );

  _networkTest(
    'missing channel on resume cannot retain stale wifi eagerness',
    (tester, policy, calls) async {
      await _initialize(tester, policy, calls);
      await tester.runAsync(() => policy.setAllowMobilePreload(true));
      await _send(tester, 'wifi');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _flushPlatformTasks(tester);
      expect(calls, ['listen', 'cancel']);

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        (call) async {
          calls.add(call.method);
          if (call.method == 'listen') {
            throw MissingPluginException('Synthetic unavailable feed channel');
          }
          return null;
        },
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _flushPlatformTasks(tester);
      // The production channel wrapper closes and cleans up a failed listen.
      // Assert the exact cleanup sequence and absence of framework errors;
      // activation failures must be handled by the policy's stream onError.
      expect(calls, ['listen', 'cancel', 'listen', 'cancel']);
      expect(tester.takeException(), isNull);
      _expectPolicy(policy, FeedNetworkKind.other, eager: false, allowed: true);
      expect(await tester.runAsync(() => readProperty(_propertyKey)), 'true');
    },
  );
}
