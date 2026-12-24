import 'dart:async';

import 'package:wnacg/backend/convert.dart';

import 'creator_watch.dart'
    show CreatorTitleEvidence, WatchedArtist, matchWatchedCreatorTitle;
import 'discover_filter.dart';
import 'discover_models.dart';
import 'recommend_preference_bridge.dart';

/// Bounded additive boost for a comic whose title matches a user-confirmed
/// [WatchedArtist] via an explicit artist marker (e.g. `[Circle (Artist)]`).
const double discoverCreatorWatchMarkerBoost = 0.35;

/// Bounded additive boost for a comic whose title matches a user-confirmed
/// [WatchedArtist] via unstructured title text.
const double discoverCreatorWatchTitleBoost = 0.20;

final RegExp _discoverWhitespacePattern = RegExp(r'\s+');

/// Lightweight title matcher supporting Traditional/Simplified Chinese folding
/// via the app's bundled OpenCC `t2s` converter (loaded lazily on demand).
class DiscoverTextMatcher {
  final ZhConverter? _t2sConverter;

  const DiscoverTextMatcher({ZhConverter? t2sConverter})
    : _t2sConverter = t2sConverter;

  bool get supportsZhScriptFolding => _t2sConverter != null;

  /// Normalizes whitespace and ASCII letter case without script conversion.
  static String normalizeRaw(String input) {
    if (input.isEmpty) {
      return '';
    }
    return input
        .trim()
        .replaceAll(_discoverWhitespacePattern, ' ')
        .toLowerCase();
  }

  String _foldRaw(String raw) {
    final converter = _t2sConverter;
    if (raw.isEmpty || converter == null) {
      return raw;
    }
    return converter.convert(raw);
  }

  /// Normalizes [input] to a canonical lowercase + Simplified Chinese string
  /// when the OpenCC `t2s` dictionary is available.
  String normalizeFolded(String input) => _foldRaw(normalizeRaw(input));

  /// Evaluates [rules] against already-loaded [items] while preserving original
  /// order and deduplicating by comic id.
  DiscoverEvaluationResult evaluate({
    required List<DiscoverLoadedItem> items,
    required DiscoverRuleSet rules,
    bool showAllOverride = false,
  }) => evaluateWithMetadata(
    items: items,
    rules: rules,
    showAllOverride: showAllOverride,
  );

  /// Evaluates with an explicitly supplied bounded metadata snapshot. A null
  /// map preserves the title-only fast path and does no metadata lookups.
  DiscoverEvaluationResult evaluateWithMetadata({
    required List<DiscoverLoadedItem> items,
    required DiscoverRuleSet rules,
    bool showAllOverride = false,
    Map<String, DiscoverDetailMetadata>? metadata,
  }) {
    final deduped = <DiscoverLoadedItem>[];
    final seenIds = <int>{};
    for (final item in items) {
      if (item.comic.id <= 0 || seenIds.add(item.comic.id)) {
        deduped.add(item);
      }
    }

    if (rules.isEmpty) {
      final evaluated = <DiscoverEvaluatedItem>[
        for (final item in deduped)
          DiscoverEvaluatedItem(
            item: item,
            subscriptionMatches: const <DiscoverRuleMatch>[],
            excludeMatches: const <DiscoverRuleMatch>[],
            exceptionMatches: const <DiscoverRuleMatch>[],
          ),
      ];
      return DiscoverEvaluationResult(
        allItems: List<DiscoverEvaluatedItem>.unmodifiable(evaluated),
        visibleFilteredItems: List<DiscoverEvaluatedItem>.unmodifiable(
          evaluated,
        ),
        visibleSubscriptionItems: const <DiscoverEvaluatedItem>[],
        totalCount: evaluated.length,
        excludedCount: 0,
        rescuedCount: 0,
        totalSubscriptionHitCount: 0,
        hiddenSubscriptionHitCount: 0,
        usedZhConverter: supportsZhScriptFolding,
      );
    }

    final preparedSubscriptions = _prepareRules(rules.subscriptions);
    final preparedExcludes = _prepareRules(rules.excludes);
    final preparedExceptions = _prepareRules(rules.keepExceptions);
    final anyGroupNeedsMetadata =
        preparedSubscriptions.needsMetadata ||
        preparedExcludes.needsMetadata ||
        preparedExceptions.needsMetadata;

    final allEvaluated = <DiscoverEvaluatedItem>[];
    final visibleFiltered = <DiscoverEvaluatedItem>[];
    final visibleSubscriptions = <DiscoverEvaluatedItem>[];
    var excludedCount = 0;
    var rescuedCount = 0;
    var totalSubHits = 0;
    var hiddenSubHits = 0;

    for (final item in deduped) {
      final details = metadata?[item.stableKey];
      final itemMetadata = details != null && anyGroupNeedsMetadata
          ? _NormalizedItemMetadata(details, this)
          : null;
      final rawTitle = normalizeRaw(item.comic.title);
      final foldedTitle = _foldRaw(rawTitle);

      final subMatches = _matchItem(
        item.comic.id,
        itemMetadata,
        rawTitle,
        foldedTitle,
        preparedSubscriptions,
      );
      final excludeMatches = _matchItem(
        item.comic.id,
        itemMetadata,
        rawTitle,
        foldedTitle,
        preparedExcludes,
      );
      final exceptionMatches = excludeMatches.isEmpty
          ? const <DiscoverRuleMatch>[]
          : _matchItem(
              item.comic.id,
              itemMetadata,
              rawTitle,
              foldedTitle,
              preparedExceptions,
            );

      final entry = DiscoverEvaluatedItem(
        item: item,
        subscriptionMatches: subMatches,
        excludeMatches: excludeMatches,
        exceptionMatches: exceptionMatches,
      );
      allEvaluated.add(entry);

      if (entry.isExcluded) {
        excludedCount++;
      } else if (entry.isRescuedByException) {
        rescuedCount++;
      }

      if (showAllOverride || !entry.isExcluded) {
        visibleFiltered.add(entry);
      }

      if (entry.hasSubscriptionHit) {
        totalSubHits++;
        if (entry.isExcluded) {
          hiddenSubHits++;
        }
        if (showAllOverride || !entry.isExcluded) {
          visibleSubscriptions.add(entry);
        }
      }
    }

    return DiscoverEvaluationResult(
      allItems: List<DiscoverEvaluatedItem>.unmodifiable(allEvaluated),
      visibleFilteredItems: List<DiscoverEvaluatedItem>.unmodifiable(
        visibleFiltered,
      ),
      visibleSubscriptionItems: List<DiscoverEvaluatedItem>.unmodifiable(
        visibleSubscriptions,
      ),
      totalCount: allEvaluated.length,
      excludedCount: excludedCount,
      rescuedCount: rescuedCount,
      totalSubscriptionHitCount: totalSubHits,
      hiddenSubscriptionHitCount: hiddenSubHits,
      usedZhConverter: supportsZhScriptFolding,
    );
  }

  _PreparedRuleGroup _prepareRules(List<DiscoverRule> source) {
    if (source.isEmpty) {
      return _PreparedRuleGroup.empty;
    }
    final nonWorkDislikeRules = <_IndexedPreparedRule>[];
    final workDislikeById = <int, List<_IndexedPreparedRule>>{};
    var hasTagRules = false;
    var hasUploaderRules = false;
    var hasCompletedRules = false;

    for (var i = 0; i < source.length; i++) {
      final rule = source[i];
      final raw = normalizeRaw(rule.keyword);
      if (raw.isEmpty) {
        continue;
      }
      if (rule.target == DiscoverRuleTarget.workDislike) {
        final parsedId = int.tryParse(rule.keyword);
        if (parsedId == null) {
          continue;
        }
        workDislikeById
            .putIfAbsent(parsedId, () => <_IndexedPreparedRule>[])
            .add(
              _IndexedPreparedRule(
                orderIndex: i,
                rule: rule,
                raw: raw,
                folded: raw,
              ),
            );
        continue;
      }
      final folded = _foldRaw(raw);
      nonWorkDislikeRules.add(
        _IndexedPreparedRule(
          orderIndex: i,
          rule: rule,
          raw: raw,
          folded: folded,
        ),
      );
      switch (rule.target) {
        case DiscoverRuleTarget.tag:
          hasTagRules = true;
          break;
        case DiscoverRuleTarget.uploader:
          hasUploaderRules = true;
          break;
        case DiscoverRuleTarget.completed:
          hasCompletedRules = true;
          break;
        case DiscoverRuleTarget.title:
        case DiscoverRuleTarget.workDislike:
        case DiscoverRuleTarget.seriesDislike:
          break;
      }
    }

    if (nonWorkDislikeRules.isEmpty && workDislikeById.isEmpty) {
      return _PreparedRuleGroup.empty;
    }
    return _PreparedRuleGroup(
      nonWorkDislikeRules: nonWorkDislikeRules,
      workDislikeById: workDislikeById,
      hasTagRules: hasTagRules,
      hasUploaderRules: hasUploaderRules,
      hasCompletedRules: hasCompletedRules,
    );
  }

  List<DiscoverRuleMatch> _matchItem(
    int comicId,
    _NormalizedItemMetadata? itemMetadata,
    String rawTitle,
    String foldedTitle,
    _PreparedRuleGroup prepared,
  ) {
    if (prepared.isEmpty) return const <DiscoverRuleMatch>[];

    final workDislikeHits = prepared.workDislikeById[comicId];

    List<({int orderIndex, DiscoverRuleMatch match})>? nonWorkHits;
    for (final candidate in prepared.nonWorkDislikeRules) {
      final target = candidate.rule.target;
      if (target == DiscoverRuleTarget.title ||
          target == DiscoverRuleTarget.seriesDislike) {
        if (rawTitle.isEmpty) continue;
        if (rawTitle.contains(candidate.raw)) {
          (nonWorkHits ??= <({int orderIndex, DiscoverRuleMatch match})>[])
              .add((
                orderIndex: candidate.orderIndex,
                match: DiscoverRuleMatch(
                  rule: candidate.rule,
                  viaScriptConvert: false,
                ),
              ));
        } else if (supportsZhScriptFolding &&
            candidate.folded.isNotEmpty &&
            foldedTitle.contains(candidate.folded)) {
          (nonWorkHits ??= <({int orderIndex, DiscoverRuleMatch match})>[])
              .add((
                orderIndex: candidate.orderIndex,
                match: DiscoverRuleMatch(
                  rule: candidate.rule,
                  viaScriptConvert: true,
                ),
              ));
        }
        continue;
      }
      if (itemMetadata == null) continue;
      for (final value in itemMetadata.valuesFor(target)) {
        final hit = value.raw.contains(candidate.raw);
        final foldedHit =
            !hit &&
            supportsZhScriptFolding &&
            candidate.folded.isNotEmpty &&
            value.folded.contains(candidate.folded);
        if (hit || foldedHit) {
          (nonWorkHits ??= <({int orderIndex, DiscoverRuleMatch match})>[])
              .add((
                orderIndex: candidate.orderIndex,
                match: DiscoverRuleMatch(
                  rule: candidate.rule,
                  viaScriptConvert: foldedHit,
                ),
              ));
          break;
        }
      }
    }

    if (workDislikeHits == null || workDislikeHits.isEmpty) {
      if (nonWorkHits == null) {
        return const <DiscoverRuleMatch>[];
      }
      return List<DiscoverRuleMatch>.unmodifiable(<DiscoverRuleMatch>[
        for (final hit in nonWorkHits) hit.match,
      ]);
    }

    if (nonWorkHits == null) {
      return List<DiscoverRuleMatch>.unmodifiable(<DiscoverRuleMatch>[
        for (final candidate in workDislikeHits)
          DiscoverRuleMatch(rule: candidate.rule, viaScriptConvert: false),
      ]);
    }

    final merged = <DiscoverRuleMatch>[];
    var workIndex = 0;
    var otherIndex = 0;
    while (workIndex < workDislikeHits.length &&
        otherIndex < nonWorkHits.length) {
      final workCandidate = workDislikeHits[workIndex];
      final otherHit = nonWorkHits[otherIndex];
      if (workCandidate.orderIndex < otherHit.orderIndex) {
        merged.add(
          DiscoverRuleMatch(rule: workCandidate.rule, viaScriptConvert: false),
        );
        workIndex++;
      } else {
        merged.add(otherHit.match);
        otherIndex++;
      }
    }
    while (workIndex < workDislikeHits.length) {
      merged.add(
        DiscoverRuleMatch(
          rule: workDislikeHits[workIndex].rule,
          viaScriptConvert: false,
        ),
      );
      workIndex++;
    }
    while (otherIndex < nonWorkHits.length) {
      merged.add(nonWorkHits[otherIndex].match);
      otherIndex++;
    }
    return List<DiscoverRuleMatch>.unmodifiable(merged);
  }
}

class _IndexedPreparedRule {
  final int orderIndex;
  final DiscoverRule rule;
  final String raw;
  final String folded;

  const _IndexedPreparedRule({
    required this.orderIndex,
    required this.rule,
    required this.raw,
    required this.folded,
  });
}

class _PreparedRuleGroup {
  static const _PreparedRuleGroup empty = _PreparedRuleGroup(
    nonWorkDislikeRules: <_IndexedPreparedRule>[],
    workDislikeById: <int, List<_IndexedPreparedRule>>{},
    hasTagRules: false,
    hasUploaderRules: false,
    hasCompletedRules: false,
  );

  final List<_IndexedPreparedRule> nonWorkDislikeRules;
  final Map<int, List<_IndexedPreparedRule>> workDislikeById;
  final bool hasTagRules;
  final bool hasUploaderRules;
  final bool hasCompletedRules;

  const _PreparedRuleGroup({
    required this.nonWorkDislikeRules,
    required this.workDislikeById,
    required this.hasTagRules,
    required this.hasUploaderRules,
    required this.hasCompletedRules,
  });

  bool get isEmpty => nonWorkDislikeRules.isEmpty && workDislikeById.isEmpty;

  bool get needsMetadata =>
      hasTagRules || hasUploaderRules || hasCompletedRules;
}

class _NormalizedItemMetadata {
  final DiscoverDetailMetadata _details;
  final DiscoverTextMatcher _matcher;

  List<({String raw, String folded})>? _tags;
  List<({String raw, String folded})>? _uploaders;
  List<({String raw, String folded})>? _completed;

  _NormalizedItemMetadata(this._details, this._matcher);

  List<({String raw, String folded})> valuesFor(DiscoverRuleTarget target) {
    switch (target) {
      case DiscoverRuleTarget.tag:
        return _tags ??= _normalizeTags();
      case DiscoverRuleTarget.uploader:
        return _uploaders ??= _normalizeUploaders();
      case DiscoverRuleTarget.completed:
        return _completed ??= _normalizeCompleted();
      case DiscoverRuleTarget.title:
      case DiscoverRuleTarget.workDislike:
      case DiscoverRuleTarget.seriesDislike:
        return const <({String raw, String folded})>[];
    }
  }

  List<({String raw, String folded})> _normalizeTags() {
    if (_details.tags.isEmpty) {
      return const <({String raw, String folded})>[];
    }
    final normalized = <({String raw, String folded})>[];
    for (final tag in _details.tags) {
      final raw = DiscoverTextMatcher.normalizeRaw(tag);
      if (raw.isEmpty) continue;
      normalized.add((raw: raw, folded: _matcher._foldRaw(raw)));
    }
    return normalized.isEmpty
        ? const <({String raw, String folded})>[]
        : normalized;
  }

  List<({String raw, String folded})> _normalizeUploaders() {
    final normalized = <({String raw, String folded})>[];
    if (_details.uploaderName.isNotEmpty) {
      final raw = DiscoverTextMatcher.normalizeRaw(_details.uploaderName);
      if (raw.isNotEmpty) {
        normalized.add((raw: raw, folded: _matcher._foldRaw(raw)));
      }
    }
    if (_details.uploaderUid.isNotEmpty) {
      final raw = DiscoverTextMatcher.normalizeRaw(_details.uploaderUid);
      if (raw.isNotEmpty) {
        normalized.add((raw: raw, folded: _matcher._foldRaw(raw)));
      }
    }
    return normalized.isEmpty
        ? const <({String raw, String folded})>[]
        : normalized;
  }

  List<({String raw, String folded})> _normalizeCompleted() {
    if (_details.completed != true) {
      return const <({String raw, String folded})>[];
    }
    const raw = 'completed';
    return <({String raw, String folded})>[
      (raw: raw, folded: _matcher._foldRaw(raw)),
    ];
  }
}

/// Manages lazy on-demand loading of the bundled OpenCC `t2s` dictionary so
/// app startup pays zero cost until Discover is opened.
class DiscoverMatcherProvider {
  ZhConverter? _converter;
  bool _loadAttempted = false;
  bool _loadFailed = false;
  Future<DiscoverTextMatcher>? _inFlight;
  DictAssetLoader? _assetLoaderOverride;

  DiscoverTextMatcher get current =>
      DiscoverTextMatcher(t2sConverter: _converter);

  bool get loadFailed => _loadFailed;

  Future<DiscoverTextMatcher> ensureLoaded() {
    if (_converter != null || _loadAttempted) {
      return Future<DiscoverTextMatcher>.value(current);
    }
    final existing = _inFlight;
    if (existing != null) {
      return existing;
    }
    final future = _loadInternal();
    _inFlight = future;
    return future;
  }

  Future<DiscoverTextMatcher> _loadInternal() async {
    try {
      final converter = await loadZhConverter(
        ConvertDirection.t2s,
        assetLoader: _assetLoaderOverride,
        cacheLimit: 2000,
      );
      _converter = converter;
      _loadFailed = false;
      _loadAttempted = true;
    } catch (_) {
      _converter = null;
      _loadFailed = true;
      _loadAttempted = true;
    } finally {
      _inFlight = null;
    }
    return current;
  }

  void resetForTest({
    ZhConverter? converter,
    DictAssetLoader? assetLoader,
    bool loadFailed = false,
  }) {
    _inFlight = null;
    _converter = converter;
    _assetLoaderOverride = assetLoader;
    _loadFailed = loadFailed;
    _loadAttempted = converter != null || loadFailed;
  }
}

final DiscoverMatcherProvider discoverMatcherProvider =
    DiscoverMatcherProvider();

/// Opt-in, in-memory recommendation ordering for the already loaded Discover
/// candidates. This does not alter [DiscoverTextMatcher.evaluate] or its order.
///
/// Subscription rules are independent interests. Optional metadata is only the
/// caller's bounded already-fetched snapshot. Exclusions (including
/// keep-exceptions) are resolved by the existing evaluator before ranking.
/// Candidates matching more interests always precede unmatched exploration;
/// ties are interleaved by interest. Unmatched titles are grouped by their
/// rarest title token to retain a small amount of sparse-tag exploration.
class DiscoverRecommendationMatcher {
  static const int maxCandidates = 300;

  final DiscoverTextMatcher textMatcher;

  const DiscoverRecommendationMatcher({
    this.textMatcher = const DiscoverTextMatcher(),
  });

  List<DiscoverRecommendation> recommend({
    required List<DiscoverLoadedItem> items,
    required DiscoverRuleSet rules,
    int limit = 20,
    Map<String, DiscoverDetailMetadata>? metadata,
    BridgedRecommendPreferences? bridgedPreferences,
    List<WatchedArtist> watchedArtists = const <WatchedArtist>[],
  }) {
    if (limit <= 0 || items.isEmpty) {
      return const <DiscoverRecommendation>[];
    }

    // Bound work before evaluation: slicing after evaluate would still scan an
    // arbitrarily large local pool. Evaluation itself remains unchanged.
    final boundedItems = items.length <= maxCandidates
        ? items
        : items.sublist(0, maxCandidates);

    final activeBridge = bridgedPreferences != null && bridgedPreferences.active
        ? bridgedPreferences
        : null;
    final effectiveRules = activeBridge != null
        ? activeBridge.mergeExclusionsInto(rules)
        : rules;

    // Reuse the established matcher so exclusions, exceptions, script folding,
    // and first-seen comic-id deduplication retain their existing semantics.
    final evaluation = metadata == null
        ? textMatcher.evaluate(items: boundedItems, rules: effectiveRules)
        : textMatcher.evaluateWithMetadata(
            items: boundedItems,
            rules: effectiveRules,
            metadata: metadata,
          );
    final eligible = evaluation.visibleFilteredItems;
    if (eligible.isEmpty) {
      return const <DiscoverRecommendation>[];
    }

    final preparedTagWeights =
        activeBridge != null && activeBridge.hasTagWeights
        ? _prepareTagWeights(activeBridge.tagWeights)
        : const <_PreparedTagWeight>[];
    final activeWatchedArtists = watchedArtists.isEmpty
        ? const <WatchedArtist>[]
        : watchedArtists;

    final interests = rules.subscriptions;
    final records = <DiscoverRecommendation>[];
    final tokenCounts = <String, int>{};
    final tokenById = <int, List<String>>{};

    // First gather sparse title tokens using linear work; no pairwise similarity
    // comparisons are needed. Punctuation and whitespace delimit simple tags.
    for (var index = 0; index < eligible.length; index++) {
      final evaluated = eligible[index];
      final normalized = textMatcher.normalizeFolded(
        evaluated.item.comic.title,
      );
      final tokens = _recommendationTokens(normalized);
      tokenById[index] = tokens;
      for (final token in tokens) {
        tokenCounts.update(token, (count) => count + 1, ifAbsent: () => 1);
      }
    }

    for (var index = 0; index < eligible.length; index++) {
      final evaluated = eligible[index];
      final hitIds = evaluated.subscriptionMatches
          .map((match) => match.rule.id)
          .toSet();
      final matched = <int>[
        for (var interest = 0; interest < interests.length; interest++)
          if (hitIds.contains(interests[interest].id)) interest,
      ];
      final prefResult = preparedTagWeights.isEmpty
          ? (score: 0.0, matchedTags: const <String>[])
          : _scorePreferenceTags(
              item: evaluated.item,
              details: metadata?[evaluated.item.stableKey],
              weights: preparedTagWeights,
            );
      final creatorResult = activeWatchedArtists.isEmpty
          ? (boost: 0.0, matchedCreators: const <String>[])
          : _scoreWatchedCreatorBoost(
              evaluated.item.comic.title,
              activeWatchedArtists,
            );
      final prefScore = prefResult.score + creatorResult.boost;
      final recommendation = DiscoverRecommendation(
        item: evaluated.item,
        score: matched.length,
        matchedInterests: List<int>.unmodifiable(matched),
        preferenceScore: prefScore,
        matchedPreferenceTags: prefResult.matchedTags,
        matchedCreators: creatorResult.matchedCreators,
      );
      records.add(recommendation);
    }

    final ranked = <DiscoverRecommendation>[];
    final positiveScores =
        records
            .where((record) => record.score > 0)
            .map((record) => record.score)
            .toSet()
            .toList()
          ..sort((a, b) => b.compareTo(a));
    for (final score in positiveScores) {
      final tier = records.where((record) => record.score == score).toList();
      // Round-robin only within an equal score tier, preserving priority for
      // stronger matches and deterministic input order within each bucket.
      final buckets = <int, List<DiscoverRecommendation>>{};
      for (final record in tier) {
        final key = record.matchedInterests.isEmpty
            ? -1
            : _leastLoadedInterest(record.matchedInterests, buckets);
        buckets.putIfAbsent(key, () => <DiscoverRecommendation>[]).add(record);
      }
      if (preparedTagWeights.isNotEmpty || activeWatchedArtists.isNotEmpty) {
        for (final bucket in buckets.values) {
          _sortByPreferenceDescStable(bucket);
        }
      }
      ranked.addAll(_roundRobin(buckets));
    }

    // No explicit subscription hit:
    // 1. Positive bridged Recommend preference matches precede neutral exploration.
    // 2. Neutral items use sparse title tokens for rarest-token exploration.
    // 3. Negative-affinity items follow neutral exploration.
    final positivePref = <DiscoverRecommendation>[];
    final negativePref = <DiscoverRecommendation>[];
    final explorationBuckets = <String, List<DiscoverRecommendation>>{};
    final tokenless = <DiscoverRecommendation>[];
    for (var index = 0; index < eligible.length; index++) {
      final record = records[index];
      if (record.score != 0) continue;
      if (record.preferenceScore > 0.0) {
        positivePref.add(record);
        continue;
      }
      if (record.preferenceScore < 0.0) {
        negativePref.add(record);
        continue;
      }
      final tokens = tokenById[index] ?? const <String>[];
      if (tokens.isEmpty) {
        tokenless.add(record);
        continue;
      }
      var rarest = tokens.first;
      var rarestCount = tokenCounts[rarest] ?? 0;
      for (final token in tokens.skip(1)) {
        final count = tokenCounts[token] ?? 0;
        if (count < rarestCount ||
            (count == rarestCount && token.compareTo(rarest) < 0)) {
          rarest = token;
          rarestCount = count;
        }
      }
      explorationBuckets
          .putIfAbsent(rarest, () => <DiscoverRecommendation>[])
          .add(record);
    }
    if (positivePref.isNotEmpty) {
      _sortByPreferenceDescStable(positivePref);
      ranked.addAll(positivePref);
    }
    if (explorationBuckets.isNotEmpty || tokenless.isNotEmpty) {
      ranked
        ..addAll(_roundRobin(explorationBuckets))
        ..addAll(tokenless);
    }
    if (negativePref.isNotEmpty) {
      _sortByPreferenceDescStable(negativePref);
      ranked.addAll(negativePref);
    }

    return List<DiscoverRecommendation>.unmodifiable(ranked.take(limit));
  }

  ({double boost, List<String> matchedCreators}) _scoreWatchedCreatorBoost(
    String title,
    List<WatchedArtist> watchedArtists,
  ) {
    if (title.isEmpty || watchedArtists.isEmpty) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    var best = 0.0;
    final markerMatched = <String>[];
    final titleMatched = <String>[];
    final seen = <String>{};
    for (final artist in watchedArtists) {
      final match = matchWatchedCreatorTitle(title, artist);
      if (match == null) {
        continue;
      }
      final isMarker = match.evidence == CreatorTitleEvidence.artistMarker;
      final boost = isMarker
          ? discoverCreatorWatchMarkerBoost
          : discoverCreatorWatchTitleBoost;
      if (boost > best) {
        best = boost;
      }
      final name = artist.name.trim();
      if (name.isNotEmpty && seen.add(name.toLowerCase())) {
        if (isMarker) {
          markerMatched.add(name);
        } else {
          titleMatched.add(name);
        }
      }
    }
    if (best <= 0.0) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    return (
      boost: best,
      matchedCreators: List<String>.unmodifiable(<String>[
        ...markerMatched,
        ...titleMatched,
      ]),
    );
  }

  List<_PreparedTagWeight> _prepareTagWeights(Map<String, double> weights) {
    final result = <_PreparedTagWeight>[];
    final seenFolded = <String>{};
    for (final entry in weights.entries) {
      final weight = entry.value;
      if (!weight.isFinite || weight == 0.0) continue;
      final label = entry.key.trim();
      final raw = DiscoverTextMatcher.normalizeRaw(label);
      if (raw.isEmpty) continue;
      final folded = textMatcher.supportsZhScriptFolding
          ? textMatcher.normalizeFolded(label)
          : raw;
      if (folded.isEmpty || !seenFolded.add(folded)) continue;
      result.add(
        _PreparedTagWeight(
          label: label,
          raw: raw,
          folded: folded,
          weight: weight,
        ),
      );
    }
    return result;
  }

  ({double score, List<String> matchedTags}) _scorePreferenceTags({
    required DiscoverLoadedItem item,
    required DiscoverDetailMetadata? details,
    required List<_PreparedTagWeight> weights,
  }) {
    final rawTitle = DiscoverTextMatcher.normalizeRaw(item.comic.title);
    final foldedTitle = textMatcher.supportsZhScriptFolding
        ? textMatcher.normalizeFolded(item.comic.title)
        : rawTitle;
    final detailTags = details?.tags;
    Set<String>? normalizedDetailTags;
    if (detailTags != null && detailTags.isNotEmpty) {
      normalizedDetailTags = <String>{
        for (final tag in detailTags)
          if (tag.trim().isNotEmpty)
            textMatcher.supportsZhScriptFolding
                ? textMatcher.normalizeFolded(tag)
                : DiscoverTextMatcher.normalizeRaw(tag),
      };
    }

    var total = 0.0;
    final positiveMatches = <(int, double, String)>[];
    for (var i = 0; i < weights.length; i++) {
      final candidate = weights[i];
      double? delta;
      if (normalizedDetailTags != null &&
          (normalizedDetailTags.contains(candidate.folded) ||
              normalizedDetailTags.contains(candidate.raw))) {
        delta = candidate.weight;
      } else if (rawTitle.isNotEmpty &&
          (rawTitle.contains(candidate.raw) ||
              (textMatcher.supportsZhScriptFolding &&
                  foldedTitle.contains(candidate.folded)))) {
        delta = candidate.weight * 0.75;
      }
      if (delta != null) {
        total += delta;
        if (delta > 0.0) {
          positiveMatches.add((i, delta, candidate.label));
        }
      }
    }
    if (total <= 0.0 || positiveMatches.isEmpty) {
      return (score: total, matchedTags: const <String>[]);
    }
    positiveMatches.sort((a, b) {
      final byDelta = b.$2.compareTo(a.$2);
      if (byDelta != 0) return byDelta;
      return a.$1.compareTo(b.$1);
    });
    return (
      score: total,
      matchedTags: List<String>.unmodifiable(
        positiveMatches.map((entry) => entry.$3),
      ),
    );
  }

  static void _sortByPreferenceDescStable(List<DiscoverRecommendation> list) {
    if (list.length <= 1) return;
    final indexed = <(int, DiscoverRecommendation)>[
      for (var i = 0; i < list.length; i++) (i, list[i]),
    ];
    indexed.sort((a, b) {
      final byPref = b.$2.preferenceScore.compareTo(a.$2.preferenceScore);
      if (byPref != 0) return byPref;
      return a.$1.compareTo(b.$1);
    });
    for (var i = 0; i < indexed.length; i++) {
      list[i] = indexed[i].$2;
    }
  }

  static int _leastLoadedInterest(
    List<int> matches,
    Map<int, List<DiscoverRecommendation>> buckets,
  ) {
    var selected = matches.first;
    for (final candidate in matches.skip(1)) {
      final candidateSize = buckets[candidate]?.length ?? 0;
      final selectedSize = buckets[selected]?.length ?? 0;
      if (candidateSize < selectedSize) selected = candidate;
    }
    return selected;
  }

  static List<DiscoverRecommendation> _roundRobin<K>(
    Map<K, List<DiscoverRecommendation>> buckets,
  ) {
    final keys = buckets.keys.toList();
    final positions = <K, int>{for (final key in keys) key: 0};
    final result = <DiscoverRecommendation>[];
    var remaining = buckets.values.fold<int>(
      0,
      (sum, bucket) => sum + bucket.length,
    );
    while (remaining > 0) {
      for (final key in keys) {
        final position = positions[key]!;
        final bucket = buckets[key]!;
        if (position >= bucket.length) continue;
        result.add(bucket[position]);
        positions[key] = position + 1;
        remaining--;
      }
    }
    return result;
  }
}

class _PreparedTagWeight {
  final String label;
  final String raw;
  final String folded;
  final double weight;

  const _PreparedTagWeight({
    required this.label,
    required this.raw,
    required this.folded,
    required this.weight,
  });
}

class DiscoverRecommendation {
  final DiscoverLoadedItem item;

  /// Number of distinct subscription interests matched by the title.
  final int score;

  /// Indices into [DiscoverRuleSet.subscriptions], in rule order.
  final List<int> matchedInterests;

  /// Weighted score contributed by active bridged Recommend tag affinities.
  final double preferenceScore;

  /// Positive bridged Recommend preference tag labels matched by this item,
  /// ordered by descending contribution.
  final List<String> matchedPreferenceTags;

  /// Watched artist display names contributing a positive Creator Watch boost.
  final List<String> matchedCreators;

  const DiscoverRecommendation({
    required this.item,
    required this.score,
    required this.matchedInterests,
    this.preferenceScore = 0.0,
    this.matchedPreferenceTags = const <String>[],
    this.matchedCreators = const <String>[],
  });
}

final RegExp _recommendationTokenPattern = RegExp(
  r'[\s\[\]（）(){}<>《》「」『』,，、:：;；.!?！？|/\\·—_+=-]+',
);

List<String> _recommendationTokens(String title) =>
    title
        .split(_recommendationTokenPattern)
        .where((token) => token.length >= 2)
        .toSet()
        .toList()
      ..sort();
