// Bridge integrating `lib/lab/recommend/tag_import.dart` (`EXP-05`) into the
// local reading preference UI.
//
// Attribution:
// - Original independent Dart implementation.
// - Whitelisted field names (`orderedTags`, `excludedTags`) follow the public
//   data-shape reference of HongShi2333/jmcomic-next (GPL-3.0); zero upstream
//   source code was copied.
// - Privacy: delegates strictly to `parseTagImport(text)` from
//   `tag_import.dart`; fixed content-free Chinese `FormatException` messages
//   never echo raw input, and raw pasted text is never stored.

import 'recommend_models.dart';
import 'tag_engine.dart';
import 'tag_import.dart';

/// Normalized preview output for pasted or native tag preferences.
class RecommendTagImportPreview {
  /// Effective ordered tags capped to [maxRecommendOrderedTags] after canonical
  /// exclusion priority.
  final List<String> orderedTags;

  /// Effective excluded tags capped to [maxRecommendExcludedTags].
  final List<String> excludedTags;

  final List<String>? _candidateOrderedTags;
  final List<String>? _candidateExcludedTags;

  /// Ordered tags from the incoming import dropped due to exclusion conflict
  /// (exact or canonical), used for deduplicated conflict counting in preview.
  final List<String> conflictDroppedOrderedTags;

  /// Unique incoming ordered tags omitted by [maxRecommendOrderedTags] when
  /// evaluated standalone.
  final int skippedOrderedCount;

  /// Unique incoming excluded tags omitted by [maxRecommendExcludedTags] when
  /// evaluated standalone.
  final int skippedExcludedCount;

  /// Unique incoming ordered tags ignored due to exclusion conflict when
  /// evaluated standalone.
  final int conflictDroppedOrderedCount;

  const RecommendTagImportPreview({
    required this.orderedTags,
    required this.excludedTags,
    List<String>? candidateOrderedTags,
    List<String>? candidateExcludedTags,
    this.conflictDroppedOrderedTags = const <String>[],
    this.skippedOrderedCount = 0,
    this.skippedExcludedCount = 0,
    this.conflictDroppedOrderedCount = 0,
  })  : _candidateOrderedTags = candidateOrderedTags,
        _candidateExcludedTags = candidateExcludedTags;

  /// Full canonically normalized incoming ordered tags prior to the 50-tag cap
  /// (already filtered against all incoming exclusions).
  List<String> get effectiveCandidateOrderedTags =>
      _candidateOrderedTags ?? orderedTags;

  /// Full canonically normalized incoming excluded tags prior to the 100-tag
  /// cap.
  List<String> get effectiveCandidateExcludedTags =>
      _candidateExcludedTags ?? excludedTags;

  bool get isEmpty => orderedTags.isEmpty && excludedTags.isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// Plans applying this parsed import against [currentImported] in merge or
  /// replace mode without mutating any state.
  RecommendImportPlan planAgainst(
    RecommendImportedTags currentImported, {
    required bool replace,
  }) {
    return currentImported.planImport(
      newOrderedTags: effectiveCandidateOrderedTags,
      newExcludedTags: effectiveCandidateExcludedTags,
      preDroppedConflictTags: conflictDroppedOrderedTags,
      replace: replace,
    );
  }
}

typedef RecommendTagImportParser = RecommendTagImportPreview Function(
  String text,
);

/// Converts a strictly validated [TagImport] into a [RecommendTagImportPreview]
/// while enforcing case- and whitespace-insensitive exclusion priority across
/// ALL incoming exclusions before storage caps, and retaining uncapped
/// normalized candidates for accurate merge/replace preview reporting.
RecommendTagImportPreview buildRecommendTagImportPreview(TagImport parsed) {
  final incomingExcluded = normalizeRecommendTagListUnbounded(
    parsed.excludedTags,
  );
  final incomingExcludedKeys = <String>{
    for (final tag in incomingExcluded) defaultCanonicalizeTag(tag),
  };
  final incomingOrderedRaw = normalizeRecommendTagListUnbounded(
    parsed.orderedTags,
  );
  final incomingOrdered = <String>[];
  final canonicalConflicts = <String>[];
  for (final tag in incomingOrderedRaw) {
    if (incomingExcludedKeys.contains(defaultCanonicalizeTag(tag))) {
      canonicalConflicts.add(tag);
      continue;
    }
    incomingOrdered.add(tag);
  }
  final allConflictDropped = List<String>.unmodifiable(<String>[
    ...parsed.conflictDroppedOrderedTags,
    ...canonicalConflicts,
  ]);
  final standalone = RecommendImportedTags.empty.planImport(
    newOrderedTags: incomingOrdered,
    newExcludedTags: incomingExcluded,
    preDroppedConflictTags: allConflictDropped,
    replace: true,
  );

  return RecommendTagImportPreview(
    orderedTags: standalone.tags.orderedTags,
    excludedTags: standalone.tags.excludedTags,
    candidateOrderedTags: List<String>.unmodifiable(incomingOrdered),
    candidateExcludedTags: incomingExcluded,
    conflictDroppedOrderedTags: allConflictDropped,
    skippedOrderedCount: standalone.skippedOrderedCount,
    skippedExcludedCount: standalone.skippedExcludedCount,
    conflictDroppedOrderedCount: standalone.conflictDroppedOrderedCount,
  );
}

/// Parses user-pasted tag preferences via [parseTagImport] and applies local
/// storage normalization (canonical dedup, exclusion priority across all
/// incoming exclusions before caps, length/count caps).
///
/// Propagates [FormatException] with a fixed content-free Chinese message on
/// rejected input. Never retains raw text.
RecommendTagImportPreview parseRecommendTagImport(String text) {
  return buildRecommendTagImportPreview(parseTagImport(text));
}
