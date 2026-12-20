import 'package:wnacg/basic/entities.dart';

import 'discover_filter.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';

/// Process-local consent for optional filtering in Updates / Rank callers.
/// Defaults off after every app start; it is never persisted.
bool discoverFeedExclusionsEnabled = false;

/// Shares loaded rules across feed pages and screens. Failed reads are evicted,
/// so the next feed fetch can retry instead of retaining a failed future.
class DiscoverFeedRuleCache {
  final Map<DiscoverSource, Future<DiscoverRuleSet>> _loads =
      <DiscoverSource, Future<DiscoverRuleSet>>{};

  Future<DiscoverRuleSet> load(
    DiscoverSource source,
    Future<DiscoverRuleSet> Function() read,
  ) {
    final cached = _loads[source];
    if (cached != null) return cached;
    final future = Future<DiscoverRuleSet>.sync(read);
    _loads[source] = future;
    return future.catchError((Object error, StackTrace stackTrace) {
      if (identical(_loads[source], future)) _loads.remove(source);
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  void invalidate(DiscoverSource source) => _loads.remove(source);
}

final discoverFeedRuleCache = DiscoverFeedRuleCache();

/// Applies only exclusion and keep-exception rules to an already-loaded feed.
///
/// Call outside build/scroll, after the caller has loaded its page and rules.
/// [enabled] must be explicitly supplied. Disabled calls return the original
/// list unchanged. No pagination, fetching, library, or search state is touched.
Future<List<ComicSimple>> filterLoadedFeed({
  required bool enabled,
  required String origin,
  required DiscoverSource source,
  required List<ComicSimple> comics,
  required DiscoverRuleSet rules,
  required DiscoverTextMatcher matcher,
  String channelKey = '',
  String channelLabel = '',
  int page = 1,
}) async {
  if (!enabled || comics.isEmpty || !rules.hasExcludes) return comics;

  final exclusions = DiscoverRuleSet(List<DiscoverRule>.unmodifiable([
    ...rules.excludes,
    ...rules.keepExceptions,
  ]));
  final items = <DiscoverLoadedItem>[
    for (final comic in comics)
      DiscoverLoadedItem(
        origin: origin,
        source: source,
        channelKey: channelKey,
        channelLabel: channelLabel,
        page: page,
        comic: comic,
      ),
  ];
  final metadata = await loadDiscoverFilterMetadata(
    enabled: true,
    origin: origin,
    items: items,
    rules: exclusions,
  );
  final evaluation = matcher.evaluateWithMetadata(
    items: items,
    rules: exclusions,
    metadata: metadata,
  );
  final excludedIds = <int>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id > 0) entry.item.comic.id,
  };
  final excludedUnknownIdComics = <ComicSimple>{
    for (final entry in evaluation.allItems)
      if (entry.isExcluded && entry.item.comic.id <= 0) entry.item.comic,
  };
  return List<ComicSimple>.unmodifiable([
    for (final comic in comics)
      if (comic.id > 0
          ? !excludedIds.contains(comic.id)
          : !excludedUnknownIdComics.contains(comic))
        comic,
  ]);
}
