import 'package:flutter/foundation.dart';

import 'discover_kv_toggle.dart';
import 'discover_store.dart';

const String discoverEnabledPropertyKey = 'lab_discover_enabled_v1';

/// Opt-in state for Lab Discover feed capture (Settings > 实验室).
///
/// Defaults to `false` so normal feeds perform zero capture, sorting, or
/// storage awaits until the user explicitly opts in.
final ValueNotifier<bool> discoverEnabled = ValueNotifier<bool>(false);

DiscoverFeedStore _feedStore = discoverStore;
int _captureEpoch = 0;

final DiscoverKvToggle _discoverEnabledToggle = DiscoverKvToggle(
  propertyKey: discoverEnabledPropertyKey,
  notifier: discoverEnabled,
  onDisabled: () {
    _captureEpoch++;
    _feedStore.clear();
  },
);

/// Monotonic epoch incremented whenever Discover capture is disabled or reset.
///
/// Feed hooks compare this value before and after an async page fetch so stale
/// responses from before a disable/re-enable cycle cannot be recorded.
int get discoverCaptureEpoch => _captureEpoch;

/// Lazily loads the local Discover opt-in preference once and caches it in
/// memory. Never triggers any network request.
Future<void> loadDiscoverEnabled() => _discoverEnabledToggle.load();

/// Forces a fresh read of the local Discover opt-in preference from storage,
/// bypassing the in-memory `_loaded` cache (e.g. after restoring a backup).
Future<void> reloadDiscoverEnabled() => _discoverEnabledToggle.reload();

/// Persists the local Discover opt-in preference and updates [discoverEnabled].
///
/// Returns `true` when persisted successfully, `false` on storage failure.
/// Disabling clears only the in-memory feed capture ([discoverStore]), leaving
/// persisted user rules and all other local data untouched.
Future<bool> setDiscoverEnabled(bool value) =>
    _discoverEnabledToggle.setEnabled(value);

/// Configures fake KV / store dependencies for isolated offline unit tests.
@visibleForTesting
void configureDiscoverAccessForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  DiscoverFeedStore? store,
  bool initialEnabled = false,
  bool markLoaded = false,
}) {
  _captureEpoch++;
  _feedStore = store ?? discoverStore;
  // ignore: invalid_use_of_visible_for_testing_member
  _discoverEnabledToggle.configureForTest(
    readProperty: readProperty,
    writeProperty: writeProperty,
    initialValue: initialEnabled,
    markLoaded: markLoaded,
  );
}

/// Restores default Discover access state and dependencies after tests.
@visibleForTesting
void resetDiscoverAccessForTest() {
  configureDiscoverAccessForTest();
}
