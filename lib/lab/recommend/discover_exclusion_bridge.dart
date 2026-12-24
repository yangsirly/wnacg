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
  final int? parsedWorkId;

  const _PreparedBridgedRule({
    required this.rule,
    required this.raw,
    required this.folded,
    this.parsedWorkId,
  });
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
    preparedExcludes: <_PreparedBridgedRule>[],
    preparedExceptions: <_PreparedBridgedRule>[],
    matcher: DiscoverTextMatcher(),
    fingerprint: '',
  );

  final bool active;
  final String accountScope;
  final String origin;
  final List<DiscoverRule> excludeRules;
  final List<DiscoverRule> keepExceptionRules;
  final List<_PreparedBridgedRule> _preparedExcludes;
  final List<_PreparedBridgedRule> _preparedExceptions;
  final DiscoverTextMatcher matcher;
  final String fingerprint;

  const BridgedDiscoverExclusions._({
    required this.active,
    required this.accountScope,
    required this.origin,
    required this.excludeRules,
    required this.keepExceptionRules,
    required List<_PreparedBridgedRule> preparedExcludes,
    required List<_PreparedBridgedRule> preparedExceptions,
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
      } else {
        exceptions.add(rule);
      }
    }
    if (excludes.isEmpty) {
      return empty;
    }
    final preparedExcludes = _prepareRules(excludes, matcher);
    final preparedExceptions = _prepareRules(exceptions, matcher);
    final fpTokens = <String>[
      accountScope,
      origin,
      for (final p in preparedExcludes) 'e:${p.rule.target.id}:${p.raw}',
      for (final p in preparedExceptions) 'k:${p.rule.target.id}:${p.raw}',
    ]..sort();
    return BridgedDiscoverExclusions._(
      active: true,
      accountScope: accountScope,
      origin: origin,
      excludeRules: List<DiscoverRule>.unmodifiable(excludes),
      keepExceptionRules: List<DiscoverRule>.unmodifiable(exceptions),
      preparedExcludes: List<_PreparedBridgedRule>.unmodifiable(
        preparedExcludes,
      ),
      preparedExceptions: List<_PreparedBridgedRule>.unmodifiable(
        preparedExceptions,
      ),
      matcher: matcher,
      fingerprint: fpTokens.join('\u0001'),
    );
  }

  static List<_PreparedBridgedRule> _prepareRules(
    List<DiscoverRule> rules,
    DiscoverTextMatcher matcher,
  ) {
    final result = <_PreparedBridgedRule>[];
    for (final rule in rules) {
      final raw = DiscoverTextMatcher.normalizeRaw(rule.keyword);
      if (raw.isEmpty) {
        continue;
      }
      final folded = matcher.supportsZhScriptFolding
          ? matcher.normalizeFolded(rule.keyword)
          : raw;
      result.add(
        _PreparedBridgedRule(
          rule: rule,
          raw: raw,
          folded: folded,
          parsedWorkId: rule.target == DiscoverRuleTarget.workDislike
              ? int.tryParse(rule.keyword.trim())
              : null,
        ),
      );
    }
    return result;
  }

  bool get isEmpty => !active || _preparedExcludes.isEmpty;
  bool get hasExclusions => active && _preparedExcludes.isNotEmpty;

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
    if (!hasExclusions) {
      return false;
    }
    final rawTitle = DiscoverTextMatcher.normalizeRaw(title);
    final foldedTitle = matcher.supportsZhScriptFolding
        ? matcher.normalizeFolded(title)
        : rawTitle;
    final mergedTags = <String>[
      for (final t in knownTags)
        if (t.trim().isNotEmpty) t.trim(),
      if (detailMetadata != null)
        for (final t in detailMetadata.tags)
          if (t.trim().isNotEmpty) t.trim(),
    ];
    final effectiveUploaderName = uploaderName.trim().isNotEmpty
        ? uploaderName.trim()
        : (detailMetadata?.uploaderName.trim() ?? '');
    final effectiveUploaderUid = uploaderUid.trim().isNotEmpty
        ? uploaderUid.trim()
        : (detailMetadata?.uploaderUid.trim() ?? '');
    final effectiveCompleted = completed ?? detailMetadata?.completed;

    final matchedExclude = _matchesAny(
      workId: workId,
      rawTitle: rawTitle,
      foldedTitle: foldedTitle,
      tags: mergedTags,
      uploaderName: effectiveUploaderName,
      uploaderUid: effectiveUploaderUid,
      completed: effectiveCompleted,
      rules: _preparedExcludes,
    );
    if (!matchedExclude) {
      return false;
    }
    if (_preparedExceptions.isEmpty) {
      return true;
    }
    final rescued = _matchesAny(
      workId: workId,
      rawTitle: rawTitle,
      foldedTitle: foldedTitle,
      tags: mergedTags,
      uploaderName: effectiveUploaderName,
      uploaderUid: effectiveUploaderUid,
      completed: effectiveCompleted,
      rules: _preparedExceptions,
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

  bool _matchesAny({
    required int workId,
    required String rawTitle,
    required String foldedTitle,
    required List<String> tags,
    required String uploaderName,
    required String uploaderUid,
    required bool? completed,
    required List<_PreparedBridgedRule> rules,
  }) {
    for (final candidate in rules) {
      switch (candidate.rule.target) {
        case DiscoverRuleTarget.title:
        case DiscoverRuleTarget.seriesDislike:
          if (_matchesText(rawTitle, foldedTitle, candidate)) {
            return true;
          }
          break;
        case DiscoverRuleTarget.workDislike:
          if (workId > 0 && candidate.parsedWorkId == workId) {
            return true;
          }
          break;
        case DiscoverRuleTarget.tag:
          if (tags.isEmpty) {
            break;
          }
          for (final tag in tags) {
            if (_matchesRawOrFoldedValue(tag, candidate)) {
              return true;
            }
          }
          break;
        case DiscoverRuleTarget.uploader:
          if (uploaderName.isNotEmpty &&
              _matchesRawOrFoldedValue(uploaderName, candidate)) {
            return true;
          }
          if (uploaderUid.isNotEmpty &&
              _matchesRawOrFoldedValue(uploaderUid, candidate)) {
            return true;
          }
          break;
        case DiscoverRuleTarget.completed:
          if (completed == true &&
              _matchesRawOrFoldedValue('completed', candidate)) {
            return true;
          }
          break;
      }
    }
    return false;
  }

  bool _matchesText(
    String rawText,
    String foldedText,
    _PreparedBridgedRule candidate,
  ) {
    if (rawText.isEmpty) {
      return false;
    }
    if (rawText.contains(candidate.raw)) {
      return true;
    }
    return matcher.supportsZhScriptFolding &&
        candidate.folded.isNotEmpty &&
        foldedText.contains(candidate.folded);
  }

  bool _matchesRawOrFoldedValue(String value, _PreparedBridgedRule candidate) {
    final raw = DiscoverTextMatcher.normalizeRaw(value);
    if (raw.isEmpty) {
      return false;
    }
    if (raw.contains(candidate.raw)) {
      return true;
    }
    if (!matcher.supportsZhScriptFolding || candidate.folded.isEmpty) {
      return false;
    }
    return matcher.normalizeFolded(value).contains(candidate.folded);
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

  DiscoverExclusionBridge({
    DiscoverRuleRepository? ruleRepository,
    DiscoverRuleRepository Function()? ruleRepositoryReader,
    bool Function()? discoverEnabledReader,
    Future<void> Function()? ensureDiscoverEnabledLoaded,
    String Function()? accountScopeReader,
    String Function()? originReader,
    DiscoverMatcherProvider? matcherProvider,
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
       _matcherProvider = matcherProvider ?? discoverMatcherProvider;

  Future<BridgedDiscoverExclusions> load() async {
    try {
      await _ensureDiscoverEnabledLoaded();
    } catch (_) {
      return BridgedDiscoverExclusions.empty;
    }
    if (!_discoverEnabledReader()) {
      return BridgedDiscoverExclusions.empty;
    }
    final scopeBefore = _accountScopeReader();
    final originBefore = _originReader();
    final repo = _ruleRepositoryReader();
    final combined = <DiscoverRule>[];
    for (final source in DiscoverSource.values) {
      try {
        final ruleSet = await repo.load(source);
        for (final rule in ruleSet.rules) {
          if (rule.kind == DiscoverRuleKind.exclude ||
              rule.kind == DiscoverRuleKind.keepException) {
            combined.add(rule);
          }
        }
      } catch (_) {
        // Storage corruption or missing KV for one source degrades safely.
      }
    }
    if (!_discoverEnabledReader() ||
        _accountScopeReader() != scopeBefore ||
        _originReader() != originBefore) {
      return BridgedDiscoverExclusions.empty;
    }
    final hasExclude = combined.any(
      (rule) => rule.kind == DiscoverRuleKind.exclude,
    );
    if (!hasExclude) {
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
      return BridgedDiscoverExclusions.empty;
    }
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

/// Replaces the global [discoverExclusionBridge] for isolated tests.
@visibleForTesting
void configureDiscoverExclusionBridgeForTest(DiscoverExclusionBridge bridge) {
  discoverExclusionBridge = bridge;
}

/// Restores the default [discoverExclusionBridge] after tests.
@visibleForTesting
void resetDiscoverExclusionBridgeForTest() {
  discoverExclusionBridge = DiscoverExclusionBridge();
}
