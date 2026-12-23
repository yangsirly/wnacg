import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/feed_network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Object?> events;
  late Map<String, String> properties;
  late List<bool> writes;
  late FeedNetworkPolicy policy;

  setUp(() {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    events = StreamController<Object?>.broadcast();
    properties = <String, String>{};
    writes = <bool>[];
    policy = FeedNetworkPolicy.forTesting(
      loadProperty: () async => properties['allow_mobile_preload'] ?? '',
      saveProperty: (value) async {
        writes.add(value);
        properties['allow_mobile_preload'] = value.toString();
      },
      networkEvents: () => events.stream,
    );
  });

  tearDown(() async {
    policy.dispose();
    await events.close();
    // Flush queued foreground cancellation after dispose.
    await Future<void>.delayed(Duration.zero);
  });

  test(
    'defaults conservatively and Wi-Fi never changes mobile permission',
    () async {
      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(policy.allowMobilePreload, isFalse);
      expect(policy.eager, isFalse);

      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.kind, FeedNetworkKind.wifi);
      expect(policy.eager, isTrue);
      expect(policy.allowMobilePreload, isFalse);

      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.kind, FeedNetworkKind.mobile);
      expect(policy.eager, isFalse);
      expect(policy.allowMobilePreload, isFalse);
      expect(writes, isEmpty);
    },
  );

  test(
    'persists explicit mobile permission and uses it after network changes',
    () async {
      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      await policy.setAllowMobilePreload(true);
      expect(properties['allow_mobile_preload'], 'true');

      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);

      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.allowMobilePreload, isTrue);
      expect(policy.eager, isTrue);

      events.add('offline');
      await Future<void>.delayed(Duration.zero);
      expect(policy.allowMobilePreload, isTrue);
      expect(policy.eager, isFalse);
    },
  );

  test('loads persisted preference on initialization', () async {
    properties['allow_mobile_preload'] = 'true';
    await policy.ensureInitialized();
    await Future<void>.delayed(Duration.zero);
    events.add('mobile');
    await Future<void>.delayed(Duration.zero);

    expect(policy.allowMobilePreload, isTrue);
    expect(policy.eager, isTrue);
    expect(writes, isEmpty);
  });

  test('a late preference read cannot overwrite a user change', () async {
    final read = Completer<String>();
    policy.dispose();
    policy = FeedNetworkPolicy.forTesting(
      loadProperty: () => read.future,
      saveProperty: (value) async {
        writes.add(value);
      },
      networkEvents: () => events.stream,
    );

    final initializing = policy.ensureInitialized();
    await policy.setAllowMobilePreload(true);
    read.complete('false');
    await initializing;

    expect(policy.allowMobilePreload, isTrue);
    expect(writes, <bool>[true]);
  });

  test(
    'mobile preference is stored across turns and false resets explicitly',
    () async {
      await policy.setAllowMobilePreload(true);
      await policy.setAllowMobilePreload(false);
      expect(writes, <bool>[true, false]);
      expect(properties['allow_mobile_preload'], 'false');
    },
  );

  test('unknown events and failed preference loads are conservative', () async {
    policy.dispose();
    policy = FeedNetworkPolicy.forTesting(
      loadProperty: () =>
          Future<String>.error(StateError('storage unavailable')),
      saveProperty: (value) async {},
      networkEvents: () => events.stream,
    );
    await policy.ensureInitialized();
    await Future<void>.delayed(Duration.zero);

    events.add('unexpected');
    await Future<void>.delayed(Duration.zero);
    expect(policy.kind, FeedNetworkKind.other);
    expect(policy.allowMobilePreload, isFalse);
    expect(policy.eager, isFalse);
  });

  test(
    'background disables preloading; resume awaits a fresh network event',
    () async {
      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);

      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      expect(policy.eager, isFalse);

      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      // Monitoring restarts after the previous subscription finishes cancelling.
      await Future<void>.delayed(Duration.zero);
      expect(policy.kind, FeedNetworkKind.other);
      expect(policy.eager, isFalse);
      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.eager, isTrue);
    },
  );

  test('debug override changes effective kind without persisting', () async {
    await policy.ensureInitialized();
    await Future<void>.delayed(Duration.zero);
    policy.debugSetKind(FeedNetworkKind.mobile);
    expect(policy.kind, FeedNetworkKind.mobile);
    expect(policy.eager, isFalse);

    await policy.setAllowMobilePreload(true);
    expect(policy.eager, isTrue);
    expect(writes, <bool>[true]);

    policy.debugSetKind(null);
    expect(policy.kind, FeedNetworkKind.other);
    expect(policy.eager, isFalse);
  });

  test(
    'downloadOnlyWifi defaults to true, persists toggles, reloads, and gates canRunDownloads',
    () async {
      final downloadWrites = <bool>[];
      policy.dispose();
      policy = FeedNetworkPolicy.forTesting(
        loadProperty: () async => properties['allow_mobile_preload'] ?? '',
        saveProperty: (value) async {
          properties['allow_mobile_preload'] = value.toString();
        },
        loadDownloadOnlyWifi: () async =>
            properties['download_only_wifi'] ?? '',
        saveDownloadOnlyWifi: (value) async {
          downloadWrites.add(value);
          properties['download_only_wifi'] = value.toString();
        },
        networkEvents: () => events.stream,
      );

      await policy.ensureInitialized();
      await Future<void>.delayed(Duration.zero);
      expect(policy.downloadOnlyWifi, isTrue);

      events.add('wifi');
      await Future<void>.delayed(Duration.zero);
      expect(policy.canRunDownloads, isTrue);

      // Backgrounding while on Wi-Fi continues to allow downloads.
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.paused,
      );
      expect(policy.canRunDownloads, isTrue);

      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await Future<void>.delayed(Duration.zero);

      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.canRunDownloads, isFalse);

      // Disabling Wi-Fi-only persists false and immediately allows mobile downloads.
      await policy.setDownloadOnlyWifi(false);
      expect(policy.downloadOnlyWifi, isFalse);
      expect(properties['download_only_wifi'], 'false');
      expect(downloadWrites, <bool>[false]);
      expect(policy.canRunDownloads, isTrue);

      // Offline still blocks downloads even when Wi-Fi-only is disabled.
      events.add('offline');
      await Future<void>.delayed(Duration.zero);
      expect(policy.canRunDownloads, isFalse);

      // Reloading from storage restores persisted value.
      properties['download_only_wifi'] = 'true';
      await policy.reloadDownloadOnlyWifi();
      expect(policy.downloadOnlyWifi, isTrue);

      events.add('mobile');
      await Future<void>.delayed(Duration.zero);
      expect(policy.canRunDownloads, isFalse);
    },
  );
}
