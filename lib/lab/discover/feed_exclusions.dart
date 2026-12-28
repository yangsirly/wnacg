import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId;

import 'discover_access.dart';
import 'discover_kv_toggle.dart';
import 'discover_models.dart';
import 'discover_store.dart';
import 'recommend_preference_bridge.dart';

const String discoverFeedExclusionsEnabledPropertyKey =
    'lab_discover_feed_exclusions_enabled_v1';

/// Persisted user opt-in for optional exclusion filtering in Updates / Rank
/// feeds. Defaults to `false` for new users.
final ValueNotifier<bool> discoverFeedExclusionsOptIn = ValueNotifier<bool>(
  false,
);

/// Effective Lab Discover exclusion filtering flag for Updates / Rank feeds.
///
/// Automatically deactivates whenever the Discover lab switch
/// ([discoverEnabled]) is turned off without deleting saved rules.
///
/// Graduated Reading Preferences exclusions are evaluated independently via
/// [recommendPreferenceBridge].
bool get discoverFeedExclusionsEnabled =>
    discoverEnabled.value && discoverFeedExclusionsOptIn.value;

final DiscoverKvToggle _feedExclusionsToggle = DiscoverKvToggle(
  propertyKey: discoverFeedExclusionsEnabledPropertyKey,
  notifier: discoverFeedExclusionsOptIn,
);

/// Lazily loads the persisted feed exclusion opt-in once and caches it in
/// memory. Never triggers any network request.
Future<void> loadDiscoverFeedExclusionsEnabled() =>
    _feedExclusionsToggle.load();

/// Forces a fresh read of the feed exclusion opt-in from storage after
/// external writes (such as local backup restore or cloud sync).
Future<void> reloadDiscoverFeedExclusionsEnabled() =>
    _feedExclusionsToggle.reload();

/// Persists the feed exclusion opt-in toggle and updates
/// [discoverFeedExclusionsOptIn]. Returns `true` on success, `false` on
/// storage failure.
Future<bool> setDiscoverFeedExclusionsEnabled(bool value) =>
    _feedExclusionsToggle.setEnabled(value);

/// Configures fake KV dependencies for isolated offline unit tests.
@visibleForTesting
void configureDiscoverFeedExclusionsForTest({
  DiscoverKvReader? readProperty,
  DiscoverKvWriter? writeProperty,
  bool initialOptIn = false,
  bool markLoaded = false,
}) {
  // ignore: invalid_use_of_visible_for_testing_member
  _feedExclusionsToggle.configureForTest(
    readProperty: readProperty,
    writeProperty: writeProperty,
    initialValue: initialOptIn,
    markLoaded: markLoaded,
  );
}

/// Restores default feed exclusion state and dependencies after tests.
@visibleForTesting
void resetDiscoverFeedExclusionsForTest() {
  configureDiscoverFeedExclusionsForTest();
}

/// Shares loaded rules across feed pages and screens, partitioned by active
/// account scope and [DiscoverSource]. Failed reads are evicted, so the next
/// feed fetch can retry instead of retaining a failed future.
class DiscoverFeedRuleCache {
  final String? Function() _scopeProvider;
  final Map<({String scope, DiscoverSource source}), Future<DiscoverRuleSet>>
  _loads = <({String scope, DiscoverSource source}), Future<DiscoverRuleSet>>{};

  DiscoverFeedRuleCache({String? Function()? scopeProvider})
    : _scopeProvider = scopeProvider ?? account.activeAccountScope;

  String _currentScopeKey() => recommendAccountScopeId(_scopeProvider());

  Future<DiscoverRuleSet> load(
    DiscoverSource source,
    Future<DiscoverRuleSet> Function() read,
  ) {
    final key = (scope: _currentScopeKey(), source: source);
    final cached = _loads[key];
    if (cached != null) return cached;
    final future = Future<DiscoverRuleSet>.sync(read);
    _loads[key] = future;
    return future.catchError((Object error, StackTrace stackTrace) {
      if (identical(_loads[key], future)) _loads.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  final ValueNotifier<int> version = ValueNotifier<int>(0);

  void invalidate(DiscoverSource source) {
    _loads.removeWhere((key, _) => key.source == source);
    version.value++;
  }

  void clear() {
    _loads.clear();
    version.value++;
  }
}

final discoverFeedRuleCache = DiscoverFeedRuleCache();

/// Builds the transient exclusion + keep-exception rule set combining Lab
/// Discover rules and bridged Reading Preferences.
DiscoverRuleSet buildFeedExclusionRuleSet({
  required DiscoverRuleSet rules,
  BridgedRecommendPreferences? bridgedPreferences,
}) {
  final bridgedRules =
      bridgedPreferences?.toExclusionRules() ?? const <DiscoverRule>[];
  if (!rules.hasExcludes && bridgedRules.isEmpty) {
    return DiscoverRuleSet.empty;
  }
  return DiscoverRuleSet(
    List<DiscoverRule>.unmodifiable(<DiscoverRule>[
      ...rules.excludes,
      ...bridgedRules,
      ...rules.keepExceptions,
    ]),
  );
}
