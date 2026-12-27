import 'package:flutter/foundation.dart';

import '../discover/discover_kv_toggle.dart';
import '../discover/discover_store.dart';

/// SQLite `properties` key storing the opt-in Reading Statistics toggle.
/// Defaults to off (`false`) until the user explicitly enables it.
const String readingStatsEnabledPropertyKey = 'lab_reading_stats_enabled_v1';

/// Opt-in state for local SQLite Reading Statistics (Settings > 实验室).
///
/// Defaults to `false` so startup and normal browsing perform zero statistics
/// queries and render zero statistics UI until the user explicitly opts in.
final ValueNotifier<bool> readingStatsEnabled = ValueNotifier<bool>(false);

int _sessionEpoch = 0;

final DiscoverKvToggle _readingStatsEnabledToggle = DiscoverKvToggle(
  propertyKey: readingStatsEnabledPropertyKey,
  notifier: readingStatsEnabled,
  onDisabled: () {
    _sessionEpoch++;
  },
);

/// Monotonic epoch incremented whenever Reading Statistics is disabled or
/// reset so in-flight local queries from before a disable cannot publish stale
/// aggregates into the UI.
int get readingStatsSessionEpoch => _sessionEpoch;

/// Lazily loads the local Reading Statistics opt-in preference once and caches
/// it in memory. Never triggers any network request or stats query.
Future<void> loadReadingStatsEnabled() => _readingStatsEnabledToggle.load();

/// Forces a fresh read of the local Reading Statistics opt-in preference from
/// storage (e.g. after restoring a local backup).
Future<void> reloadReadingStatsEnabled() => _readingStatsEnabledToggle.reload();

/// Persists the local Reading Statistics opt-in preference and updates
/// [readingStatsEnabled].
///
/// Returns `true` when persisted successfully, `false` on storage failure.
/// Disabling only clears in-memory session state and hides statistics UI;
/// underlying reading history, downloads, and bookmarks are never deleted.
Future<bool> setReadingStatsEnabled(bool value) =>
    _readingStatsEnabledToggle.setEnabled(value);

/// Configures fake KV dependencies for isolated offline unit/widget tests.
@visibleForTesting
void configureReadingStatsAccessForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  bool initialEnabled = false,
  bool markLoaded = false,
}) {
  _sessionEpoch++;
  // ignore: invalid_use_of_visible_for_testing_member
  _readingStatsEnabledToggle.configureForTest(
    readProperty: readProperty,
    writeProperty: writeProperty,
    initialValue: initialEnabled,
    markLoaded: markLoaded,
  );
}

/// Restores default Reading Statistics access state and dependencies after tests.
@visibleForTesting
void resetReadingStatsAccessForTest() {
  configureReadingStatsAccessForTest();
}
