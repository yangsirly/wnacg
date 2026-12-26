import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart';

import '../discover/discover_access.dart';
import '../discover/discover_filter.dart';
import '../discover/discover_matcher.dart';
import '../discover/discover_models.dart';
import '../discover/discover_store.dart';
import 'recommend_store.dart' show recommendAccountScopeId;

class _PreparedBridgedRule {
  final DiscoverRule rule;
  final String raw;
  final String folded;

  const _PreparedBridgedRule({
    required this.rule,
    required this.raw,
    required this.folded,
  });
}

class _PreparedBridgedRuleGroup {
  static const _PreparedBridgedRuleGroup empty = _PreparedBridgedRuleGroup(
    workDislikeIds: <int>{},
    titleRules: <_PreparedBridgedRule>[],
    tagRules: <_PreparedBridgedRule>[],
    uploaderRules: <_PreparedBridgedRule>[],
    matchesCompleted: false,
  );

  final Set<int> workDislikeIds;
  final List<_PreparedBridgedRule> titleRules;
  final List<_PreparedBridgedRule> tagRules;
  final List<_PreparedBridgedRule> uploaderRules;
  final bool matchesCompleted;

  const _PreparedBridgedRuleGroup({
    required this.workDislikeIds,
    required this.titleRules,
    required this.tagRules,
    required this.uploaderRules,
    required this.matchesCompleted,
  });

  bool get isEmpty =>
      workDislikeIds.isEmpty &&
      titleRules.isEmpty &&
      tagRules.isEmpty &&
      uploaderRules.isEmpty &&
      !matchesCompleted;
}

class _LazyNormalizedValue {
  final String raw;
  String? _folded;

  _LazyNormalizedValue(this.raw);

  String folded(DiscoverTextMatcher matcher) =>
      _folded ??= matcher.foldRaw(raw);
}

class _CandidateExclusionFields {
  final String _title;
  final Iterable<String> _knownTags;
  final String _uploaderName;
  final String _uploaderUid;
  final DiscoverDetailMetadata? _detailMetadata;
  final DiscoverTextMatcher _matcher;

  String? _rawTitle;
  String? _foldedTitle;
  List<_LazyNormalizedValue>? _tags;
  List<_LazyNormalizedValue>? _uploaders;

  _CandidateExclusionFields({
    required String title,
    required Iterable<String> knownTags,
    required String uploaderName,
    required String uploaderUid,
    required DiscoverDetailMetadata? detailMetadata,
    required DiscoverTextMatcher matcher,
  }) : _title = title,
       _knownTags = knownTags,
       _uploaderName = uploaderName,
       _uploaderUid = uploaderUid,
       _detailMetadata = detailMetadata,
       _matcher = matcher;

  String get rawTitle => _rawTitle ??= DiscoverTextMatcher.normalizeRaw(_title);

  String get foldedTitle => _foldedTitle ??= _matcher.foldRaw(rawTitle);

  List<_LazyNormalizedValue> get tags {
    final cached = _tags;
    if (cached != null) {
      return cached;
    }
    final seenRaw = <String>{};
    final normalized = <_LazyNormalizedValue>[];
    for (final tag in _knownTags) {
      final raw = DiscoverTextMatcher.normalizeRaw(tag);
      if (raw.isNotEmpty && seenRaw.add(raw)) {
        normalized.add(_LazyNormalizedValue(raw));
      }
    }
    final details = _detailMetadata;
    if (details != null) {
      for (final tag in details.tags) {
        final raw = DiscoverTextMatcher.normalizeRaw(tag);
        if (raw.isNotEmpty && seenRaw.add(raw)) {
          normalized.add(_LazyNormalizedValue(raw));
        }
      }
    }
    return _tags = normalized.isEmpty
        ? const <_LazyNormalizedValue>[]
        : normalized;
  }

  List<_LazyNormalizedValue> get uploaders {
    final cached = _uploaders;
    if (cached != null) {
      return cached;
    }
    final seenRaw = <String>{};
    final normalized = <_LazyNormalizedValue>[];
    final effectiveUploaderName = _uploaderName.trim().isNotEmpty
        ? _uploaderName
        : (_detailMetadata?.uploaderName ?? '');
    if (effectiveUploaderName.isNotEmpty) {
      final raw = DiscoverTextMatcher.normalizeRaw(effectiveUploaderName);
      if (raw.isNotEmpty && seenRaw.add(raw)) {
        normalized.add(_LazyNormalizedValue(raw));
      }
    }
    final effectiveUploaderUid = _uploaderUid.trim().isNotEmpty
        ? _uploaderUid
        : (_detailMetadata?.uploaderUid ?? '');
    if (effectiveUploaderUid.isNotEmpty) {
      final raw = DiscoverTextMatcher.normalizeRaw(effectiveUploaderUid);
      if (raw.isNotEmpty && seenRaw.add(raw)) {
        normalized.add(_LazyNormalizedValue(raw));
      }
    }
    return _uploaders = normalized.isEmpty
        ? const <_LazyNormalizedValue>[]
        : normalized;
  }
}

/// Immutable, read-only snapshot of active Discover exclusion and
/// keep-exception rules bridged into personalized discovery (`Recommend`).
///
/// Always [empty] when Discover is disabled, when no exclusion rules exist,
/// or when an account/origin boundary changed during load.
class BridgedDiscoverExclusions {
  static const BridgedDiscoverExclusions empty = BridgedDiscoverExclusions._(
    active: false,
    accountScope: '',
    origin: '',
    excludeRules: <DiscoverRule>[],
    keepExceptionRules: <DiscoverRule>[],
    preparedExcludes: _PreparedBridgedRuleGroup.empty,
    preparedExceptions: _PreparedBridgedRuleGroup.empty,
    matcher: DiscoverTextMatcher(),
    fingerprint: '',
  );

  final bool active;
  final String accountScope;
  final String origin;
  final List<DiscoverRule> excludeRules;
  final List<DiscoverRule> keepExceptionRules;
  final _PreparedBridgedRuleGroup _preparedExcludes;
  final _PreparedBridgedRuleGroup _preparedExceptions;
  final DiscoverTextMatcher matcher;
  final String fingerprint;

  const BridgedDiscoverExclusions._({
    required this.active,
    required this.accountScope,
    required this.origin,
    required this.excludeRules,
    required this.keepExceptionRules,
    required _PreparedBridgedRuleGroup preparedExcludes,
    required _PreparedBridgedRuleGroup preparedExceptions,
    required this.matcher,
    required this.fingerprint,
  }) : _preparedExcludes = preparedExcludes,
       _preparedExceptions = preparedExceptions;

  factory BridgedDiscoverExclusions({
    bool active = true,
    String accountScope = '',
    String origin = '',
    Iterable<DiscoverRule> rules = const <DiscoverRule>[],
    DiscoverTextMatcher matcher = const DiscoverTextMatcher(),
  }) {
    if (!active) {
      return empty;
    }
    final excludes = <DiscoverRule>[];
    final exceptions = <DiscoverRule>[];
    final seen = <String>{};
    final fpTokens = <String>[accountScope, origin];
    for (final rule in rules) {
      if (rule.kind != DiscoverRuleKind.exclude &&
          rule.kind != DiscoverRuleKind.keepException) {
        continue;
      }
      final raw = DiscoverTextMatcher.normalizeRaw(rule.keyword);
      if (raw.isEmpty) {
        continue;
      }
      final dedupKey = '${rule.kind.id}\u0000${rule.target.id}\u0000$raw';
      if (!seen.add(dedupKey)) {
        continue;
      }
      if (rule.kind == DiscoverRuleKind.exclude) {
        excludes.add(rule);
        fpTokens.add('e:${rule.target.id}:$raw');
      } else {
        exceptions.add(rule);
        fpTokens.add('k:${rule.target.id}:$raw');
      }
    }
    if (excludes.isEmpty) {
      return empty;
    }
    final preparedExcludes = _prepareRuleGroup(excludes, matcher);
    final preparedExceptions = _prepareRuleGroup(exceptions, matcher);
    fpTokens.sort();
    return BridgedDiscoverExclusions._(
      active: true,
      accountScope: accountScope,
      origin: origin,
      excludeRules: List<DiscoverRule>.unmodifiable(excludes),
      keepExceptionRules: List<DiscoverRule>.unmodifiable(exceptions),
      preparedExcludes: preparedExcludes,
      preparedExceptions: preparedExceptions,
      matcher: matcher,
      fingerprint: fpTokens.join('\u0001'),
    );
  }

  static _PreparedBridgedRuleGroup _prepareRuleGroup(
    List<DiscoverRule> rules,
    DiscoverTextMatcher matcher,
  ) {
    if (rules.isEmpty) {
      return _PreparedBridgedRuleGroup.empty;
    }
    final workDislikeIds = <int>{};
    final titleRules = <_PreparedBridgedRule>[];
    final tagRules = <_PreparedBridgedRule>[];
    final uploaderRules = <_PreparedBridgedRule>[];
    var matchesCompleted = false;
    String? foldedCompleted;

    for (final rule in rules) {
      final raw = DiscoverTextMatcher.normalizeRaw(rule.keyword);
      if (raw.isEmpty) {
        continue;
      }
      if (rule.target == DiscoverRuleTarget.workDislike) {
        final parsedId = int.tryParse(rule.keyword.trim());
        if (parsedId != null && parsedId > 0) {
          workDislikeIds.add(parsedId);
        }
        continue;
      }
      final folded = matcher.supportsZhScriptFolding
          ? matcher.foldRaw(raw)
          : raw;
      if (rule.target == DiscoverRuleTarget.completed) {
        if (!matchesCompleted) {
          if ('completed'.contains(raw)) {
            matchesCompleted = true;
          } else if (matcher.supportsZhScriptFolding && folded.isNotEmpty) {
            foldedCompleted ??= matcher.foldRaw('completed');
            if (foldedCompleted.contains(folded)) {
              matchesCompleted = true;
            }
          }
        }
        continue;
      }
      final prepared = _PreparedBridgedRule(
        rule: rule,
        raw: raw,
        folded: folded,
      );
      switch (rule.target) {
        case DiscoverRuleTarget.title:
        case DiscoverRuleTarget.seriesDislike:
          titleRules.add(prepared);
          break;
        case DiscoverRuleTarget.tag:
          tagRules.add(prepared);
          break;
        case DiscoverRuleTarget.uploader:
          uploaderRules.add(prepared);
          break;
        case DiscoverRuleTarget.workDislike:
        case DiscoverRuleTarget.completed:
          break;
      }
    }

    if (workDislikeIds.isEmpty &&
        titleRules.isEmpty &&
        tagRules.isEmpty &&
        uploaderRules.isEmpty &&
        !matchesCompleted) {
      return _PreparedBridgedRuleGroup.empty;
    }
    return _PreparedBridgedRuleGroup(
      workDislikeIds: Set<int>.unmodifiable(workDislikeIds),
      titleRules: List<_PreparedBridgedRule>.unmodifiable(titleRules),
      tagRules: List<_PreparedBridgedRule>.unmodifiable(tagRules),
      uploaderRules: List<_PreparedBridgedRule>.unmodifiable(uploaderRules),
      matchesCompleted: matchesCompleted,
    );
  }

  bool get isEmpty => !active || excludeRules.isEmpty;
  bool get hasExclusions => active && excludeRules.isNotEmpty;

  /// Evaluates whether a discovery candidate should be hidden by bridged
  /// Discover exclusion rules while honoring [DiscoverRuleTarget] and
  /// [DiscoverRuleKind.keepException] semantics.
  ///
  /// - Tag rules match only when [knownTags] or `detailMetadata.tags` are
  ///   known (non-empty); unknown tags never hide a work.
  /// - Uploader rules match available `uploaderName` / `uploaderUid` metadata.
  /// - Title and series-dislike rules match [title].
  /// - Work-dislike rules match [workId].
  /// - Any matching [DiscoverRuleKind.keepException] overrides all exclusions.
  bool isExcluded({
    required int workId,
    required String title,
    Iterable<String> knownTags = const <String>[],
    String uploaderName = '',
    String uploaderUid = '',
    bool? completed,
    DiscoverDetailMetadata? detailMetadata,
  }) {
    if (!hasExclusions || _preparedExcludes.isEmpty) {
      return false;
    }
    final effectiveCompleted = completed ?? detailMetadata?.completed;
    final fields = _CandidateExclusionFields(
      title: title,
      knownTags: knownTags,
      uploaderName: uploaderName,
      uploaderUid: uploaderUid,
      detailMetadata: detailMetadata,
      matcher: matcher,
    );

    final matchedExclude = _matchesGroup(
      workId: workId,
      completed: effectiveCompleted,
      fields: fields,
      group: _preparedExcludes,
    );
    if (!matchedExclude) {
      return false;
    }
    if (_preparedExceptions.isEmpty) {
      return true;
    }
    final rescued = _matchesGroup(
      workId: workId,
      completed: effectiveCompleted,
      fields: fields,
      group: _preparedExceptions,
    );
    return !rescued;
  }

  /// Convenience wrapper for a [ComicSimple] candidate.
  bool isComicExcluded(
    ComicSimple comic, {
    Iterable<String> knownTags = const <String>[],
    DiscoverDetailMetadata? detailMetadata,
  }) {
    return isExcluded(
      workId: comic.id,
      title: comic.title,
      knownTags: knownTags,
      detailMetadata: detailMetadata,
    );
  }

  bool _matchesGroup({
    required int workId,
    required bool? completed,
    required _CandidateExclusionFields fields,
    required _PreparedBridgedRuleGroup group,
  }) {
    if (workId > 0 && group.workDislikeIds.contains(workId)) {
      return true;
    }
    if (completed == true && group.matchesCompleted) {
      return true;
    }
    if (group.titleRules.isNotEmpty &&
        _matchesTitleRules(fields, group.titleRules)) {
      return true;
    }
    if (group.tagRules.isNotEmpty &&
        _matchesValueRules(fields.tags, group.tagRules)) {
      return true;
    }
    if (group.uploaderRules.isNotEmpty &&
        _matchesValueRules(fields.uploaders, group.uploaderRules)) {
      return true;
    }
    return false;
  }

  bool _matchesTitleRules(
    _CandidateExclusionFields fields,
    List<_PreparedBridgedRule> rules,
  ) {
    final rawTitle = fields.rawTitle;
    if (rawTitle.isEmpty) {
      return false;
    }
    for (final candidate in rules) {
      if (rawTitle.contains(candidate.raw)) {
        return true;
      }
    }
    if (!matcher.supportsZhScriptFolding) {
      return false;
    }
    final foldedTitle = fields.foldedTitle;
    if (foldedTitle.isEmpty) {
      return false;
    }
    for (final candidate in rules) {
      if (candidate.folded.isNotEmpty &&
          foldedTitle.contains(candidate.folded)) {
        return true;
      }
    }
    return false;
  }

  bool _matchesValueRules(
    List<_LazyNormalizedValue> values,
    List<_PreparedBridgedRule> rules,
  ) {
    if (values.isEmpty || rules.isEmpty) {
      return false;
    }
    for (final value in values) {
      for (final candidate in rules) {
        if (value.raw.contains(candidate.raw)) {
          return true;
        }
      }
    }
    if (!matcher.supportsZhScriptFolding) {
      return false;
    }
    for (final value in values) {
      final folded = value.folded(matcher);
      if (folded.isEmpty) {
        continue;
      }
      for (final candidate in rules) {
        if (candidate.folded.isNotEmpty && folded.contains(candidate.folded)) {
          return true;
        }
      }
    }
    return false;
  }
}

/// Read-only local bridge loading active account-scoped Discover exclusion and
/// keep-exception rules into personalized discovery (`RecommendDiscoveryScreen`).
///
/// Guarantees:
/// - Read-only: never mutates or duplicates rules in `discoverRuleRepository`
///   or `TagRecommendController` storage.
/// - Zero network requests.
/// - Respects `discoverEnabled`, account scope, and site origin boundaries so
///   rules from another account scope never leak.
class DiscoverExclusionBridge {
  final DiscoverRuleRepository Function() _ruleRepositoryReader;
  final bool Function() _discoverEnabledReader;
  final Future<void> Function() _ensureDiscoverEnabledLoaded;
  final String Function() _accountScopeReader;
  final String Function() _originReader;
  final DiscoverMatcherProvider _matcherProvider;
  final DiscoverFilterMetadataIndex _metadataIndex;

  DiscoverExclusionBridge({
    DiscoverRuleRepository? ruleRepository,
    DiscoverRuleRepository Function()? ruleRepositoryReader,
    bool Function()? discoverEnabledReader,
    Future<void> Function()? ensureDiscoverEnabledLoaded,
    String Function()? accountScopeReader,
    String Function()? originReader,
    DiscoverMatcherProvider? matcherProvider,
    DiscoverFilterMetadataIndex? metadataIndex,
  }) : _ruleRepositoryReader =
           ruleRepositoryReader ??
           (ruleRepository != null
               ? () => ruleRepository
               : () => discoverRuleRepository),
       _discoverEnabledReader =
           discoverEnabledReader ?? (() => discoverEnabled.value),
       _ensureDiscoverEnabledLoaded =
           ensureDiscoverEnabledLoaded ?? loadDiscoverEnabled,
       _accountScopeReader =
           accountScopeReader ??
           (() => recommendAccountScopeId(account.activeAccountScope())),
       _originReader = originReader ?? currentDiscoverOrigin,
       _matcherProvider = matcherProvider ?? discoverMatcherProvider,
       _metadataIndex = metadataIndex ?? discoverFilterMetadata;

  void _clearDiscoverMetadata() {
    for (final source in DiscoverSource.values) {
      _metadataIndex.setRules(source, DiscoverRuleSet.empty);
    }
    _metadataIndex.setDiscoverBridgeNeedsMetadata(false);
  }

  void _syncDiscoverMetadata(
    Map<DiscoverSource, DiscoverRuleSet> perSourceRuleSets,
    List<DiscoverRule> combinedRules,
  ) {
    for (final source in DiscoverSource.values) {
      _metadataIndex.setRules(
        source,
        perSourceRuleSets[source] ?? DiscoverRuleSet.empty,
      );
    }
    final needsMetadata = combinedRules.any(
      (rule) =>
          rule.target == DiscoverRuleTarget.tag ||
          rule.target == DiscoverRuleTarget.uploader ||
          rule.target == DiscoverRuleTarget.completed,
    );
    _metadataIndex.setDiscoverBridgeNeedsMetadata(needsMetadata);
  }

  Future<BridgedDiscoverExclusions> load() async {
    try {
      await _ensureDiscoverEnabledLoaded();
    } catch (_) {
      _clearDiscoverMetadata();
      return BridgedDiscoverExclusions.empty;
    }
    if (!_discoverEnabledReader()) {
      _clearDiscoverMetadata();
      return BridgedDiscoverExclusions.empty;
    }
    final scopeBefore = _accountScopeReader();
    final originBefore = _originReader();
    final repo = _ruleRepositoryReader();
    final combined = <DiscoverRule>[];
    final perSourceRuleSets = <DiscoverSource, DiscoverRuleSet>{};
    for (final source in DiscoverSource.values) {
      final sourceRules = <DiscoverRule>[];
      try {
        final ruleSet = await repo.load(source);
        for (final rule in ruleSet.rules) {
          if (rule.kind == DiscoverRuleKind.exclude ||
              rule.kind == DiscoverRuleKind.keepException) {
            sourceRules.add(rule);
            combined.add(rule);
          }
        }
      } catch (_) {
        // Storage corruption or missing KV for one source degrades safely.
      }
      perSourceRuleSets[source] = DiscoverRuleSet(sourceRules);
    }
    if (!_discoverEnabledReader() ||
        _accountScopeReader() != scopeBefore ||
        _originReader() != originBefore) {
      if (!_discoverEnabledReader()) {
        _clearDiscoverMetadata();
      }
      return BridgedDiscoverExclusions.empty;
    }
    final hasExclude = combined.any(
      (rule) => rule.kind == DiscoverRuleKind.exclude,
    );
    if (!hasExclude) {
      _clearDiscoverMetadata();
      return BridgedDiscoverExclusions.empty;
    }
    var matcher = _matcherProvider.current;
    try {
      matcher = await _matcherProvider.ensureLoaded();
    } catch (_) {
      matcher = _matcherProvider.current;
    }
    if (!_discoverEnabledReader() ||
        _accountScopeReader() != scopeBefore ||
        _originReader() != originBefore) {
      if (!_discoverEnabledReader()) {
        _clearDiscoverMetadata();
      }
      return BridgedDiscoverExclusions.empty;
    }
    _syncDiscoverMetadata(perSourceRuleSets, combined);
    return BridgedDiscoverExclusions(
      active: true,
      accountScope: scopeBefore,
      origin: originBefore,
      rules: combined,
      matcher: matcher,
    );
  }
}

DiscoverExclusionBridge discoverExclusionBridge = DiscoverExclusionBridge();

/// Restores the default [discoverExclusionBridge] after tests.
@visibleForTesting
void resetDiscoverExclusionBridgeForTest() {
  discoverExclusionBridge = DiscoverExclusionBridge();
}
