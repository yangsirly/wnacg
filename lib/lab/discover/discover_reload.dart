import 'package:flutter/foundation.dart' show debugPrint;

import 'creator_watch.dart' show CreatorWatchController, creatorWatchController;
import 'discover_access.dart' show reloadDiscoverEnabled;
import 'feed_exclusions.dart'
    show
        DiscoverFeedRuleCache,
        discoverFeedRuleCache,
        reloadDiscoverFeedExclusionsEnabled;
import 'recommend_preference_bridge.dart' show recommendPreferenceBridge;

/// Shared coordinator that refreshes in-memory discovery caches after external
/// storage writes (such as local backup restore or cloud sync).
///
/// Each step is isolated so a failure in one cache reload does not block other
/// discovery caches from refreshing.
Future<void> reloadDiscoverAfterExternalStorageWrite({
  bool reloadEnabled = true,
  bool reloadFeedExclusions = true,
  bool clearFeedRules = true,
  bool reloadCreatorWatch = true,
  bool reloadDiscoveryState = true,
  Future<void> Function()? reloadEnabledFn,
  Future<void> Function()? reloadFeedExclusionsFn,
  DiscoverFeedRuleCache? feedRuleCache,
  CreatorWatchController? creatorWatch,
  Future<void> Function()? reloadDiscoveryStateFn,
}) async {
  if (reloadEnabled) {
    try {
      await (reloadEnabledFn ?? reloadDiscoverEnabled)();
    } catch (error) {
      debugPrint('Live discover enabled reload failed: ${error.runtimeType}');
    }
  }
  if (reloadFeedExclusions) {
    try {
      await (reloadFeedExclusionsFn ?? reloadDiscoverFeedExclusionsEnabled)();
    } catch (error) {
      debugPrint(
        'Live discover feed exclusions reload failed: ${error.runtimeType}',
      );
    }
  }
  if (clearFeedRules) {
    try {
      (feedRuleCache ?? discoverFeedRuleCache).clear();
    } catch (error) {
      debugPrint('Live discover rule cache clear failed: ${error.runtimeType}');
    }
  }
  if (reloadCreatorWatch) {
    try {
      await (creatorWatch ?? creatorWatchController)
          .reloadAfterExternalStorageWrite();
    } catch (error) {
      debugPrint('Live creator watch reload failed: ${error.runtimeType}');
    }
  }
  if (reloadDiscoveryState) {
    try {
      await (reloadDiscoveryStateFn ??
          recommendPreferenceBridge
              .reloadDiscoveryStateAfterExternalStorageWrite)();
    } catch (error) {
      debugPrint('Live discovery state reload failed: ${error.runtimeType}');
    }
  }
}
