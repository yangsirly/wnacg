import 'package:flutter/foundation.dart' show listEquals;

import 'discover_filter.dart';
import 'discover_matcher.dart';
import 'discover_models.dart';

/// Reuses the active Discover evaluation across presentation-only rebuilds.
class DiscoverViewEvaluation {
  DiscoverSourceSnapshot? _snapshot;
  DiscoverRuleSet? _rules;
  DiscoverTextMatcher? _matcher;
  DiscoverEvaluationResult? _filtered;
  DiscoverEvaluationResult? _showAll;
  Map<String, DiscoverDetailMetadata>? _metadata;

  DiscoverEvaluationResult evaluate({
    required DiscoverSourceSnapshot snapshot,
    required DiscoverRuleSet rules,
    required DiscoverTextMatcher matcher,
    required bool showAll,
    Map<String, DiscoverDetailMetadata>? metadata,
  }) {
    final previous = _snapshot;
    if (previous == null ||
        previous.origin != snapshot.origin ||
        previous.source != snapshot.source ||
        !identical(_rules, rules) ||
        !identical(_matcher, matcher) ||
        !identical(_metadata, metadata) ||
        !listEquals(previous.items, snapshot.items)) {
      _filtered = metadata == null
          ? matcher.evaluate(items: snapshot.items, rules: rules)
          : matcher.evaluateWithMetadata(
              items: snapshot.items,
              rules: rules,
              metadata: metadata,
            );
      _snapshot = snapshot;
      _rules = rules;
      _matcher = matcher;
      _metadata = metadata;
      _showAll = null;
    }

    final filtered = _filtered!;
    if (!showAll || filtered.excludedCount == 0) return filtered;
    return _showAll ??= DiscoverEvaluationResult(
      allItems: filtered.allItems,
      visibleFilteredItems: filtered.allItems,
      visibleSubscriptionItems: List<DiscoverEvaluatedItem>.unmodifiable(
        filtered.allItems.where((item) => item.hasSubscriptionHit),
      ),
      totalCount: filtered.totalCount,
      excludedCount: filtered.excludedCount,
      rescuedCount: filtered.rescuedCount,
      totalSubscriptionHitCount: filtered.totalSubscriptionHitCount,
      hiddenSubscriptionHitCount: filtered.hiddenSubscriptionHitCount,
      usedZhConverter: filtered.usedZhConverter,
    );
  }
}
