import 'package:flutter/foundation.dart' show debugPrint;

import 'creator_watch.dart' show CreatorWatchController, creatorWatchController;
import 'discover_access.dart' show reloadDiscoverEnabled;
import 'feed_exclusions.dart' show DiscoverFeedRuleCache, discoverFeedRuleCache;

/// Shared coordinator that refreshes in-memory discovery caches after external
/// storage writes (such as local backup restore or cloud sync).
///
/// Each step is isolated so a failure in one cache reload does not block other
/// discovery caches from refreshing.
Future<void> reloadDiscoverAfterExternalStorageWrite({
  bool reloadEnabled = true,
  bool clearFeedRules = true,
  bool reloadCreatorWatch = true,
  Future<void> Function()? reloadEnabledFn,
  DiscoverFeedRuleCache? feedRuleCache,
  CreatorWatchController? creatorWatch,
}) async {
  if (reloadEnabled) {
    try {
      await (reloadEnabledFn ?? reloadDiscoverEnabled)();
    } catch (error) {
      debugPrint('Live discover enabled reload failed: ${error.runtimeType}');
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
}
