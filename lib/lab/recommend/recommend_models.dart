// Local opt-in reading preference models for wnacg Lab (EXP-04 / minimal EXP-05).
//
// Attribution:
// - Original independent Dart implementation.
// - Conceptual inspiration for opt-in reading preference tags (orderedTags /
//   excludedTags) acknowledges HongShi2333/jmcomic-next (GPL-3.0) as read-only
//   reference; zero upstream source code was copied.
// - Privacy boundary: stores only minimal normalized local preference data
//   (opt-in flag, explicit per-work feedback with tags, intersected tagged work
//   IDs from a user-confirmed read-only folder snapshot, and confirmed
//   normalized imported tags). Never stores raw pasted text, cookies, tokens,
//   account names, host URLs, or untagged online work lists.

import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart'
    show ShelfMarkerStorageException;

import 'comic_tag_cache.dart';
import 'tag_engine.dart';

/// Maximum number of tags combined per local work across custom + download tags.
const int maxRecommendTagsPerWork = maxShelfTagsPerItem * 2;

/// Maximum number of explicit feedback entries stored locally.
const int maxRecommendFeedbackEntries = 500;

/// Maximum number of intersected tagged work IDs stored for a quick folder snapshot.
const int maxRecommendFolderWorkIds = 500;

/// Maximum number of untagged online favorite work IDs persisted inside a
/// local folder snapshot solely for recommendation exclusion (IDs only).
const int maxRecommendUntaggedFolderExclusionIds = 2000;

/// Default implicit reading history opt-in for [styleId].
///
/// The reserved default style (`default`) includes local implicit reading
/// history by default; named styles remain isolated unless explicitly opted in.
bool defaultIncludeImplicitHistoryForStyle(String styleId) =>
    styleId == recommendDefaultStyleId;

/// Maximum number of works permitted in a single whole-folder snapshot.
///
/// Whole-folder captures above this safety bound are rejected explicitly rather
/// than silently truncated.
const int maxWholeFolderWorks = 100000;

/// UTF-8 JSON upper-bound budget for optional fetched tag metadata in a folder
/// snapshot. IDs remain governed only by [maxWholeFolderWorks].
const int maxWholeFolderFetchedTagBytes = 4 * 1024 * 1024;

/// Conservative incremental upper bound for one fetched-tag entry, including
/// JSON key/list punctuation and the encoded JSON string bytes for each tag.
int estimateRecommendFetchedTagEntryBytes(int workId, Iterable<String> tags) {
  var bytes = 32 + workId.toString().length;
  for (final tag in tags) {
    bytes += _estimateJsonStringBytes(tag) + 2;
  }
  return bytes;
}

int _estimateJsonStringBytes(String value) {
  var bytes = 0;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit == 0x22 || unit == 0x5C) {
      bytes += 2;
    } else if (unit <= 0x1F) {
      bytes +=
          unit == 0x08 ||
              unit == 0x09 ||
              unit == 0x0A ||
              unit == 0x0C ||
              unit == 0x0D
          ? 2
          : 6;
    } else if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 < value.length) {
        final next = value.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          bytes += 4;
          i++;
          continue;
        }
      }
      bytes += 6;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      bytes += 6;
    } else if (unit <= 0x7F) {
      bytes++;
    } else if (unit <= 0x7FF) {
      bytes += 2;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

/// Maximum number of confirmed imported priority tags persisted locally.
const int maxRecommendOrderedTags = 50;

/// Maximum number of confirmed imported excluded tags persisted locally.
const int maxRecommendExcludedTags = 100;

/// Maximum length of a sanitized folder label saved with a local snapshot.
const int maxRecommendFolderNameLength = 32;

/// Reserved style ID and display name for legacy/default preferences.
const String recommendDefaultStyleId = 'default';
const String recommendDefaultStyleName = '综合';

/// Maximum length (in Unicode code points) of a user-defined style name.
const int maxRecommendStyleNameCodePoints = 24;

/// Maximum number of taste styles including the reserved default style.
const int maxRecommendStyles = 12;

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]+');
final RegExp _styleControlCharsPattern = RegExp(r'[\x00-\x1F\x7F-\x9F]');
final RegExp _collapseWhitespacePattern = RegExp(r'\s+');

/// Whether [value] is an already-trimmed, valid style name.
bool isValidRecommendStyleName(String value) {
  return value == value.trim() &&
      value.isNotEmpty &&
      !_styleControlCharsPattern.hasMatch(value) &&
      value.runes.length <= maxRecommendStyleNameCodePoints;
}

/// Normalizes a single tag string for local preference storage.
String? normalizeRecommendTag(String raw) {
  final cleaned = raw
      .replaceAll(_controlCharsPattern, ' ')
      .trim()
      .replaceAll(_collapseWhitespacePattern, ' ');
  if (cleaned.isEmpty) {
    return null;
  }
  if (cleaned.length <= maxShelfTagLength) {
    return cleaned;
  }
  var end = maxShelfTagLength;
  if (end > 0 && end < cleaned.length) {
    final lastUnit = cleaned.codeUnitAt(end - 1);
    if (lastUnit >= 0xD800 && lastUnit <= 0xDBFF) {
      end--;
    }
  }
  return cleaned.substring(0, end);
}

String _canonicalRecommendTagKey(
  String normalizedTag,
  TagCanonicalizer canonicalizer,
) {
  if (identical(canonicalizer, defaultCanonicalizeTag)) {
    return defaultCanonicalizeTag(normalizedTag);
  }
  return defaultCanonicalizeTag(canonicalizer(normalizedTag));
}

List<String> _dedupeRecommendTags(
  Iterable<String> rawTags, {
  int? maxCount,
  Set<String> excludeCanonical = const <String>{},
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) {
  if (maxCount != null && maxCount <= 0) {
    return const <String>[];
  }
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawTags) {
    final normalized = normalizeRecommendTag(raw);
    if (normalized == null) {
      continue;
    }
    final key = _canonicalRecommendTagKey(normalized, canonicalizer);
    if (key.isEmpty || excludeCanonical.contains(key) || !seen.add(key)) {
      continue;
    }
    result.add(normalized);
    if (maxCount != null && result.length >= maxCount) {
      break;
    }
  }
  return List<String>.unmodifiable(result);
}

/// Deduplicates and caps [rawTags] using [canonicalizer] (defaults to
/// [defaultCanonicalizeTag]), preserving first-seen display text.
List<String> normalizeRecommendTagList(
  Iterable<String> rawTags, {
  int maxCount = maxRecommendTagsPerWork,
  Set<String> excludeCanonical = const <String>{},
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) => _dedupeRecommendTags(
  rawTags,
  maxCount: maxCount,
  excludeCanonical: excludeCanonical,
  canonicalizer: canonicalizer,
);

/// Deduplicates [rawTags] using [normalizeRecommendTag] and [canonicalizer]
/// (defaults to [defaultCanonicalizeTag]) without applying a storage cap,
/// preserving first-seen display text.
List<String> normalizeRecommendTagListUnbounded(
  Iterable<String> rawTags, {
  Set<String> excludeCanonical = const <String>{},
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) => _dedupeRecommendTags(
  rawTags,
  excludeCanonical: excludeCanonical,
  canonicalizer: canonicalizer,
);

/// Sanitizes an official folder display name into a short non-sensitive label.
String sanitizeRecommendFolderName(String raw, {required int folderId}) {
  final cleaned = raw
      .replaceAll(_controlCharsPattern, ' ')
      .trim()
      .replaceAll(_collapseWhitespacePattern, ' ');
  if (cleaned.isEmpty) {
    return folderId == 0 ? '全部' : '收藏夹 #$folderId';
  }
  if (cleaned.length <= maxRecommendFolderNameLength) {
    return cleaned;
  }
  return cleaned.substring(0, maxRecommendFolderNameLength);
}

/// Builds bounded positive priors from confirmed imported [orderedTags].
///
/// Maximum per-tag weight is `0.30` (effective contribution `0.20 * 0.30 = 0.06`
/// in [TagRecommendationEngine]), keeping imported priors strictly subordinate
/// to even a single fresh explicit like (`+0.067`) or dislike (`-0.089`).
Map<String, double> buildImportedOrderedTagWeights(
  Iterable<String> orderedTags, {
  Iterable<String> excludedTags = const <String>[],
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) {
  // Scoring-only equivalence: never rewrite the confirmed imported payload.
  final excludedKeys = <String>{
    for (final tag in normalizeRecommendTagListUnbounded(excludedTags))
      canonicalizer(tag),
  };
  final seen = <String>{};
  final weights = <String, double>{};
  for (final raw in orderedTags) {
    final tag = normalizeRecommendTag(raw);
    if (tag == null) continue;
    final key = canonicalizer(tag);
    if (key.isEmpty || excludedKeys.contains(key) || !seen.add(key)) continue;
    weights[tag] = 0.30 / (1.0 + 0.15 * weights.length);
    if (weights.length >= maxRecommendOrderedTags) break;
  }
  return Map<String, double>.unmodifiable(weights);
}

/// Persisted explicit user feedback for a single tagged work.
class RecommendFeedbackEntry {
  final int workId;
  final TagFeedbackVote vote;
  final List<String> tags;
  final int updatedAtMs;

  const RecommendFeedbackEntry({
    required this.workId,
    required this.vote,
    required this.tags,
    this.updatedAtMs = 0,
  });

  bool get isValid =>
      workId > 0 &&
      vote != TagFeedbackVote.neutral &&
      (tags.isNotEmpty || vote == TagFeedbackVote.dislike);

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'v': vote == TagFeedbackVote.like ? 1 : -1,
      'tags': tags,
      if (updatedAtMs > 0) 'at': updatedAtMs,
    };
  }

  factory RecommendFeedbackEntry.fromJson(
    int workId,
    Map<String, Object?> json,
  ) {
    final voteCode = json['v'];
    final vote = voteCode == 1
        ? TagFeedbackVote.like
        : voteCode == -1
        ? TagFeedbackVote.dislike
        : TagFeedbackVote.neutral;
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? normalizeRecommendTagList(
            rawTags.whereType<String>(),
            maxCount: maxRecommendTagsPerWork,
          )
        : const <String>[];
    final rawAt = json['at'];
    final at = rawAt is int && rawAt > 0 ? rawAt : 0;
    return RecommendFeedbackEntry(
      workId: workId,
      vote: vote,
      tags: tags,
      updatedAtMs: at,
    );
  }

  TagFeedbackRecord toEngineRecord({List<String>? mergedTags}) {
    final effectiveTags = mergedTags != null && mergedTags.isNotEmpty
        ? mergedTags
        : tags;
    return TagFeedbackRecord(
      workId: workId,
      vote: vote,
      tags: effectiveTags,
      timestamp: updatedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs)
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RecommendFeedbackEntry ||
        other.workId != workId ||
        other.vote != vote ||
        other.updatedAtMs != updatedAtMs ||
        other.tags.length != tags.length) {
      return false;
    }
    for (var i = 0; i < tags.length; i++) {
      if (other.tags[i] != tags[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(workId, vote, updatedAtMs, Object.hashAll(tags));
}

/// Validates safety limits for a [RecommendFolderSnapshot].
///
/// Returns a descriptive error string when the snapshot is oversized or
/// malformed, or `null` when valid (including legacy quick snapshots where
/// `wholeFolder` is `false`).
String? validateWholeFolderSnapshotLimits(RecommendFolderSnapshot snapshot) {
  if (snapshot.fetchedTags.length > maxWholeFolderWorks) {
    return 'Folder snapshot fetchedTags (${snapshot.fetchedTags.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  var fetchedTagBytes = 0;
  for (final entry in snapshot.fetchedTags.entries) {
    fetchedTagBytes += estimateRecommendFetchedTagEntryBytes(
      entry.key,
      entry.value,
    );
    if (fetchedTagBytes > maxWholeFolderFetchedTagBytes) {
      return 'Folder snapshot fetched tag metadata exceeds the $maxWholeFolderFetchedTagBytes-byte safety budget.';
    }
  }
  if (!snapshot.wholeFolder) {
    if (snapshot.maxBooks != null) {
      return 'Quick folder snapshots cannot carry maxBooks.';
    }
    return null;
  }
  if (snapshot.maxBooks != null &&
      (snapshot.maxBooks! < 1 || snapshot.maxBooks! > maxWholeFolderWorks)) {
    return 'Whole-folder snapshot maxBooks must be between 1 and $maxWholeFolderWorks.';
  }
  if (snapshot.missingTagCount < 0) {
    return 'Whole-folder snapshot missingTagCount must be >= 0.';
  }
  if (snapshot.missingTagCount > maxWholeFolderWorks) {
    return 'Whole-folder snapshot missingTagCount (${snapshot.missingTagCount}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  final ids = snapshot.taggedWorkIds;
  if (ids.length > maxWholeFolderWorks) {
    return 'Whole-folder snapshot taggedWorkIds (${ids.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  var previousId = 0;
  var uniqueCount = 0;
  Set<int>? seen;
  for (var i = 0; i < ids.length; i++) {
    final id = ids[i];
    if (id <= 0) {
      return 'Whole-folder snapshot contains invalid work ID ($id).';
    }
    if (seen == null) {
      if (id > previousId) {
        previousId = id;
        uniqueCount++;
      } else {
        seen = <int>{};
        for (var j = 0; j < i; j++) {
          seen.add(ids[j]);
        }
        if (seen.add(id)) {
          uniqueCount++;
        }
      }
    } else if (seen.add(id)) {
      uniqueCount++;
    }
  }
  if (uniqueCount > maxWholeFolderWorks) {
    return 'Whole-folder snapshot unique taggedWorkIds ($uniqueCount) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  if (uniqueCount + snapshot.missingTagCount > maxWholeFolderWorks) {
    return 'Whole-folder snapshot total works (${uniqueCount + snapshot.missingTagCount}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  if (snapshot.maxBooks != null &&
      uniqueCount + snapshot.missingTagCount > snapshot.maxBooks!) {
    return 'Capped whole-folder snapshot total works (${uniqueCount + snapshot.missingTagCount}) exceeds maxBooks (${snapshot.maxBooks}).';
  }
  return null;
}

/// Sanitizes [rawFetchedTags] for storage inside a [RecommendFolderSnapshot].
///
/// Keeps only positive IDs present in [allowedWorkIds] (stripping unrelated
/// or untagged IDs), normalizes tag lists with [normalizeRecommendTagList],
/// drops entries that normalize to empty, sorts keys ascending, and returns
/// an unmodifiable map of unmodifiable lists.
Map<int, List<String>> sanitizeRecommendFolderFetchedTags(
  Map<int, List<String>> rawFetchedTags, {
  required Set<int> allowedWorkIds,
}) {
  if (rawFetchedTags.isEmpty || allowedWorkIds.isEmpty) {
    return const <int, List<String>>{};
  }
  final keptKeys = <int>[];
  if (allowedWorkIds.length < rawFetchedTags.length) {
    for (final id in allowedWorkIds) {
      if (id > 0 && rawFetchedTags.containsKey(id)) {
        keptKeys.add(id);
      }
    }
  } else {
    for (final id in rawFetchedTags.keys) {
      if (id > 0 && allowedWorkIds.contains(id)) {
        keptKeys.add(id);
      }
    }
  }
  if (keptKeys.isEmpty) {
    return const <int, List<String>>{};
  }
  keptKeys.sort();
  final result = <int, List<String>>{};
  for (final id in keptKeys) {
    final normalized = normalizeRecommendTagList(
      rawFetchedTags[id]!,
      maxCount: maxRecommendTagsPerWork,
    );
    if (normalized.isNotEmpty) {
      result[id] = normalized;
    }
  }
  if (result.isEmpty) {
    return const <int, List<String>>{};
  }
  return Map<int, List<String>>.unmodifiable(result);
}

/// Persisted read-only local snapshot of a user-selected official favorite
/// folder, storing ONLY intersected local tagged work IDs and counts.
///
/// Never stores account identifiers, cookies, hosts, titles, or untagged IDs.
/// When [wholeFolder] is `true`, [taggedWorkIds] preserves the full sorted set
/// up to [maxWholeFolderWorks] without quick-capture truncation. When
/// [maxBooks] is non-null, it records a deliberate newest-first scope cap and
/// the IDs/counts describe only that capped scope. Optional [fetchedTags] holds
/// sanitized tags explicitly fetched from site metadata, keyed strictly by IDs
/// present in [taggedWorkIds].
class RecommendFolderSnapshot {
  final int folderId;
  final String folderName;
  final List<int> taggedWorkIds;
  final List<int> untaggedWorkIds;
  final int missingTagCount;
  final int fetchedPages;
  final int maxPage;
  final int capturedAtMs;
  final bool wholeFolder;
  final int? maxBooks;
  final Map<int, List<String>> fetchedTags;

  const RecommendFolderSnapshot({
    required this.folderId,
    required this.folderName,
    required this.taggedWorkIds,
    this.untaggedWorkIds = const <int>[],
    required this.missingTagCount,
    this.fetchedPages = 1,
    this.maxPage = 1,
    this.capturedAtMs = 0,
    this.wholeFolder = false,
    this.maxBooks,
    this.fetchedTags = const <int, List<String>>{},
  });

  bool get hasMorePages => fetchedPages < maxPage;

  int get matchedTaggedCount => taggedWorkIds.length;

  int get totalFetchedCount => taggedWorkIds.length + missingTagCount;

  Map<String, Object?> toJson() {
    final safeFp = fetchedPages < 1 ? 1 : fetchedPages;
    final safeMp = maxPage < safeFp ? safeFp : maxPage;
    final taggedSet = taggedWorkIds.toSet();
    final sanitizedUntagged = untaggedWorkIds.isEmpty
        ? const <int>[]
        : (untaggedWorkIds
                  .where((id) => id > 0 && !taggedSet.contains(id))
                  .toSet()
                  .toList()
                ..sort())
              .take(maxRecommendUntaggedFolderExclusionIds)
              .toList(growable: false);
    final sanitizedFetched = fetchedTags.isEmpty
        ? const <int, List<String>>{}
        : sanitizeRecommendFolderFetchedTags(
            fetchedTags,
            allowedWorkIds: taggedSet,
          );
    return <String, Object?>{
      'fid': folderId,
      'name': sanitizeRecommendFolderName(folderName, folderId: folderId),
      'ids': taggedWorkIds,
      if (sanitizedUntagged.isNotEmpty) 'uids': sanitizedUntagged,
      'miss': missingTagCount < 0 ? 0 : missingTagCount,
      'fp': safeFp,
      'mp': safeMp,
      if (capturedAtMs > 0) 'at': capturedAtMs,
      if (wholeFolder) 'whole': true,
      if (maxBooks != null) 'lim': maxBooks,
      if (sanitizedFetched.isNotEmpty)
        'ftags': <String, Object?>{
          for (final entry in sanitizedFetched.entries)
            '${entry.key}': entry.value,
        },
    };
  }

  /// Lightweight encoder for already-canonical snapshots; avoids reallocating
  /// ID sets and re-normalizing/sorting `fetchedTags` on unrelated writes.
  Map<String, Object?> toCanonicalJson() {
    final safeFp = fetchedPages < 1 ? 1 : fetchedPages;
    final safeMp = maxPage < safeFp ? safeFp : maxPage;
    return <String, Object?>{
      'fid': folderId,
      'name': folderName,
      'ids': taggedWorkIds,
      if (untaggedWorkIds.isNotEmpty) 'uids': untaggedWorkIds,
      'miss': missingTagCount < 0 ? 0 : missingTagCount,
      'fp': safeFp,
      'mp': safeMp,
      if (capturedAtMs > 0) 'at': capturedAtMs,
      if (wholeFolder) 'whole': true,
      if (maxBooks != null) 'lim': maxBooks,
      if (fetchedTags.isNotEmpty)
        'ftags': <String, Object?>{
          for (final entry in fetchedTags.entries) '${entry.key}': entry.value,
        },
    };
  }

  factory RecommendFolderSnapshot.fromJson(Map<String, Object?> json) {
    final rawWhole = json['whole'];
    if (rawWhole != null && rawWhole is! bool) {
      throw const FormatException(
        'Folder snapshot field "whole" must be boolean.',
      );
    }
    final isWhole = rawWhole == true;
    final rawLimit = json['lim'];
    if (rawLimit != null &&
        (rawLimit is! int || rawLimit < 1 || rawLimit > maxWholeFolderWorks)) {
      throw FormatException(
        'Whole-folder snapshot field "lim" is invalid or exceeds $maxWholeFolderWorks.',
      );
    }
    if (!isWhole && rawLimit != null) {
      throw const FormatException(
        'Legacy quick snapshot cannot contain a whole-folder limit.',
      );
    }
    final maxBooks = rawLimit is int ? rawLimit : null;
    final rawFid = json['fid'];
    final fid = rawFid is int && rawFid >= 0 ? rawFid : 0;
    final rawName = json['name'] is String ? json['name'] as String : '';
    final rawMiss = json['miss'];
    if (isWhole &&
        rawMiss != null &&
        (rawMiss is! int || rawMiss < 0 || rawMiss > maxWholeFolderWorks)) {
      throw FormatException(
        'Whole-folder snapshot field "miss" is invalid or exceeds $maxWholeFolderWorks.',
      );
    }
    final miss = rawMiss is int && rawMiss >= 0 ? rawMiss : 0;
    final rawIds = json['ids'];
    final idSet = <int>{};
    if (isWhole) {
      if (rawIds != null && rawIds is! List) {
        throw const FormatException(
          'Whole-folder snapshot field "ids" must be a list.',
        );
      }
      if (rawIds is List) {
        if (rawIds.length > maxWholeFolderWorks) {
          throw FormatException(
            'Whole-folder snapshot field "ids" (${rawIds.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).',
          );
        }
        for (final item in rawIds) {
          if (item is! int || item <= 0) {
            throw FormatException(
              'Whole-folder snapshot contains invalid work ID "$item".',
            );
          }
          idSet.add(item);
        }
      }
      if (idSet.length + miss > maxWholeFolderWorks) {
        throw FormatException(
          'Whole-folder snapshot total works (${idSet.length + miss}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).',
        );
      }
      if (maxBooks != null && idSet.length + miss > maxBooks) {
        throw FormatException(
          'Capped whole-folder snapshot total works (${idSet.length + miss}) exceeds maxBooks ($maxBooks).',
        );
      }
    } else if (rawIds is List) {
      for (final item in rawIds) {
        if (item is int && item > 0) {
          idSet.add(item);
          if (idSet.length >= maxRecommendFolderWorkIds) {
            break;
          }
        }
      }
    }
    final sortedIds = idSet.toList()..sort();
    final untaggedIdSet = <int>{};
    final rawUids = json['uids'];
    if (rawUids != null) {
      if (rawUids is! List) {
        throw const FormatException(
          'Folder snapshot field "uids" must be a list.',
        );
      }
      if (rawUids.length > maxRecommendUntaggedFolderExclusionIds) {
        throw FormatException(
          'Folder snapshot field "uids" (${rawUids.length}) exceeds maxRecommendUntaggedFolderExclusionIds ($maxRecommendUntaggedFolderExclusionIds).',
        );
      }
      for (final item in rawUids) {
        if (item is! int || item <= 0) {
          throw FormatException(
            'Folder snapshot "uids" contains invalid work ID "$item".',
          );
        }
        if (!idSet.contains(item)) {
          untaggedIdSet.add(item);
        }
      }
    }
    final sortedUntaggedIds = untaggedIdSet.toList()..sort();
    Map<int, List<String>> fetchedTags = const <int, List<String>>{};
    final rawFtags = json['ftags'];
    if (rawFtags != null) {
      if (rawFtags is! Map) {
        throw const FormatException(
          'Folder snapshot field "ftags" must be an object.',
        );
      }
      if (rawFtags.length > maxWholeFolderWorks) {
        throw FormatException(
          'Folder snapshot field "ftags" (${rawFtags.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).',
        );
      }
      final parsedFetched = <int, List<String>>{};
      var fetchedTagBytes = 0;
      for (final entry in rawFtags.entries) {
        final rawKey = entry.key;
        final workId = rawKey is String ? int.tryParse(rawKey) : null;
        if (rawKey is! String ||
            workId == null ||
            workId <= 0 ||
            '$workId' != rawKey) {
          throw FormatException(
            'Folder snapshot "ftags" contains invalid work ID "$rawKey".',
          );
        }
        final rawTags = entry.value;
        if (rawTags is! List) {
          throw FormatException(
            'Folder snapshot "ftags" for work $workId must be a list.',
          );
        }
        final tags = <String>[];
        for (final tag in rawTags) {
          if (tag is! String) {
            throw FormatException(
              'Folder snapshot "ftags" for work $workId contains non-string tag.',
            );
          }
          tags.add(tag);
        }
        fetchedTagBytes += estimateRecommendFetchedTagEntryBytes(workId, tags);
        if (fetchedTagBytes > maxWholeFolderFetchedTagBytes) {
          throw FormatException(
            'Whole-folder fetched tag metadata exceeds the $maxWholeFolderFetchedTagBytes-byte safety budget.',
          );
        }
        if (idSet.contains(workId)) {
          parsedFetched[workId] = tags;
        }
      }
      fetchedTags = sanitizeRecommendFolderFetchedTags(
        parsedFetched,
        allowedWorkIds: idSet,
      );
    }
    final rawFp = json['fp'];
    final fp = rawFp is int && rawFp >= 1 ? rawFp : 1;
    final rawMp = json['mp'];
    final mp = rawMp is int && rawMp >= fp ? rawMp : fp;
    final rawAt = json['at'];
    final at = rawAt is int && rawAt > 0 ? rawAt : 0;
    return RecommendFolderSnapshot(
      folderId: fid,
      folderName: sanitizeRecommendFolderName(rawName, folderId: fid),
      taggedWorkIds: List<int>.unmodifiable(sortedIds),
      untaggedWorkIds: List<int>.unmodifiable(sortedUntaggedIds),
      missingTagCount: miss,
      fetchedPages: fp,
      maxPage: mp,
      capturedAtMs: at,
      wholeFolder: isWhole,
      maxBooks: maxBooks,
      fetchedTags: fetchedTags,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RecommendFolderSnapshot ||
        other.folderId != folderId ||
        other.folderName != folderName ||
        other.missingTagCount != missingTagCount ||
        other.fetchedPages != fetchedPages ||
        other.maxPage != maxPage ||
        other.capturedAtMs != capturedAtMs ||
        other.wholeFolder != wholeFolder ||
        other.maxBooks != maxBooks ||
        other.taggedWorkIds.length != taggedWorkIds.length ||
        other.untaggedWorkIds.length != untaggedWorkIds.length ||
        other.fetchedTags.length != fetchedTags.length) {
      return false;
    }
    for (var i = 0; i < taggedWorkIds.length; i++) {
      if (other.taggedWorkIds[i] != taggedWorkIds[i]) return false;
    }
    for (var i = 0; i < untaggedWorkIds.length; i++) {
      if (other.untaggedWorkIds[i] != untaggedWorkIds[i]) return false;
    }
    if (fetchedTags.isNotEmpty) {
      for (final entry in fetchedTags.entries) {
        final otherTags = other.fetchedTags[entry.key];
        if (otherTags == null || otherTags.length != entry.value.length) {
          return false;
        }
        for (var i = 0; i < entry.value.length; i++) {
          if (otherTags[i] != entry.value[i]) return false;
        }
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    folderId,
    folderName,
    missingTagCount,
    fetchedPages,
    maxPage,
    capturedAtMs,
    wholeFolder,
    maxBooks,
    Object.hashAll(taggedWorkIds),
    Object.hashAll(untaggedWorkIds),
    fetchedTags.isEmpty
        ? 0
        : Object.hashAllUnordered(<int>[
            for (final entry in fetchedTags.entries)
              Object.hash(entry.key, Object.hashAll(entry.value)),
          ]),
  );
}

/// Read-only, deterministic result of planning an exclusion addition against
/// current [RecommendImportedTags] using a [TagCanonicalizer] and enforcing
/// [maxRecommendExcludedTags].
class RecommendExcludePlan {
  /// Resulting normalized tags if the admitted exclusions are persisted.
  final RecommendImportedTags tags;

  /// Newly admitted excluded tags in order (empty when blocked or unchanged).
  final List<String> admittedTags;

  /// Number of valid unique incoming tags (deduplicated by canonicalizer).
  final int validInputCount;

  /// Number of valid unique incoming tags already present in `excludedTags`.
  final int alreadyExcludedCount;

  /// Number of unique new excluded tags omitted due to
  /// [maxRecommendExcludedTags].
  final int skippedExcludedCount;

  /// Number of unique ordered tags removed because they conflicted with an
  /// admitted excluded tag.
  final int conflictDroppedOrderedCount;

  const RecommendExcludePlan({
    required this.tags,
    this.admittedTags = const <String>[],
    this.validInputCount = 0,
    this.alreadyExcludedCount = 0,
    this.skippedExcludedCount = 0,
    this.conflictDroppedOrderedCount = 0,
  });

  bool get hasValidInput => validInputCount > 0;

  bool get allAlreadyExcluded =>
      validInputCount > 0 &&
      admittedTags.isEmpty &&
      skippedExcludedCount == 0 &&
      alreadyExcludedCount > 0;

  bool get isBlockedByCap => admittedTags.isEmpty && skippedExcludedCount > 0;

  bool get hasChanges => admittedTags.isNotEmpty;
}

/// Read-only, deterministic result of planning an import against current
/// [RecommendImportedTags] in either merge or replace mode.
class RecommendImportPlan {
  /// Resulting normalized tags that will be saved if the user confirms.
  final RecommendImportedTags tags;

  /// Number of unique excluded tags omitted due to [maxRecommendExcludedTags].
  final int skippedExcludedCount;

  /// Number of unique non-conflicting ordered tags omitted due to
  /// [maxRecommendOrderedTags].
  final int skippedOrderedCount;

  /// Number of unique ordered tags ignored because they conflicted with an
  /// excluded tag (case- and whitespace-insensitively).
  final int conflictDroppedOrderedCount;

  const RecommendImportPlan({
    required this.tags,
    this.skippedExcludedCount = 0,
    this.skippedOrderedCount = 0,
    this.conflictDroppedOrderedCount = 0,
  });
}

/// Confirmed normalized tag preferences imported via paste (EXP-05 minimal).
///
/// Stores ONLY normalized [orderedTags] and [excludedTags]; raw pasted text is
/// never stored.
class RecommendImportedTags {
  final List<String> orderedTags;
  final List<String> excludedTags;
  final int updatedAtMs;

  const RecommendImportedTags({
    this.orderedTags = const <String>[],
    this.excludedTags = const <String>[],
    this.updatedAtMs = 0,
  });

  static const RecommendImportedTags empty = RecommendImportedTags();

  bool get isEmpty => orderedTags.isEmpty && excludedTags.isEmpty;

  bool get isNotEmpty => !isEmpty;

  factory RecommendImportedTags.normalized({
    required Iterable<String> orderedTags,
    required Iterable<String> excludedTags,
    int updatedAtMs = 0,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
  }) {
    final allExcluded = normalizeRecommendTagListUnbounded(
      excludedTags,
      canonicalizer: canonicalizer,
    );
    final allExcludedKeys = <String>{
      for (final tag in allExcluded)
        _canonicalRecommendTagKey(tag, canonicalizer),
    };
    final normalizedExcluded = allExcluded.length <= maxRecommendExcludedTags
        ? allExcluded
        : List<String>.unmodifiable(
            allExcluded.sublist(0, maxRecommendExcludedTags),
          );
    final normalizedOrdered = normalizeRecommendTagList(
      orderedTags,
      maxCount: maxRecommendOrderedTags,
      excludeCanonical: allExcludedKeys,
      canonicalizer: canonicalizer,
    );
    return RecommendImportedTags(
      orderedTags: normalizedOrdered,
      excludedTags: normalizedExcluded,
      updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
    );
  }

  /// Computes a deterministic, read-only import plan without mutating `this`.
  ///
  /// - Merge (`replace == false`): preserves saved exclusions ahead of new ones
  ///   up to [maxRecommendExcludedTags]. Incoming ordered tags are filtered
  ///   against ALL incoming exclusions (including over-limit ones) and all
  ///   admitted exclusions, while previously saved ordered tags are evicted
  ///   only by admitted exclusions.
  /// - Replace (`replace == true`): evaluates incoming lists alone, applying
  ///   canonical exclusion priority across ALL incoming exclusions before
  ///   enforcing [maxRecommendExcludedTags] and [maxRecommendOrderedTags].
  /// - Equivalence uses [canonicalizer] (defaults to [defaultCanonicalizeTag]),
  ///   deduplicating aliases before caps while preserving source spelling.
  RecommendImportPlan planImport({
    required Iterable<String> newOrderedTags,
    required Iterable<String> newExcludedTags,
    Iterable<String> preDroppedConflictTags = const <String>[],
    bool replace = false,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
  }) {
    final incomingExcluded = normalizeRecommendTagListUnbounded(
      newExcludedTags,
      canonicalizer: canonicalizer,
    );
    final incomingExcludedKeys = <String>{
      for (final tag in incomingExcluded)
        _canonicalRecommendTagKey(tag, canonicalizer),
    };
    final incomingOrderedAll = normalizeRecommendTagListUnbounded(
      newOrderedTags,
      canonicalizer: canonicalizer,
    );

    final baseExcluded = replace
        ? const <String>[]
        : normalizeRecommendTagList(
            excludedTags,
            maxCount: maxRecommendExcludedTags,
            canonicalizer: canonicalizer,
          );
    final combinedExcluded = normalizeRecommendTagListUnbounded(<String>[
      ...baseExcluded,
      ...incomingExcluded,
    ], canonicalizer: canonicalizer);
    final admittedExcluded = combinedExcluded.length <= maxRecommendExcludedTags
        ? combinedExcluded
        : List<String>.unmodifiable(
            combinedExcluded.sublist(0, maxRecommendExcludedTags),
          );
    final skippedExcludedCount =
        combinedExcluded.length - admittedExcluded.length;

    final admittedExcludedKeys = <String>{
      for (final tag in admittedExcluded)
        _canonicalRecommendTagKey(tag, canonicalizer),
    };
    final incomingBlockedKeys = <String>{
      ...admittedExcludedKeys,
      ...incomingExcludedKeys,
    };

    final conflictKeys = <String>{
      for (final tag in normalizeRecommendTagListUnbounded(
        preDroppedConflictTags,
        canonicalizer: canonicalizer,
      ))
        _canonicalRecommendTagKey(tag, canonicalizer),
    };
    final survivingNewOrdered = <String>[];
    for (final tag in incomingOrderedAll) {
      final key = _canonicalRecommendTagKey(tag, canonicalizer);
      if (incomingBlockedKeys.contains(key)) {
        conflictKeys.add(key);
        continue;
      }
      survivingNewOrdered.add(tag);
    }

    final survivingExistingOrdered = <String>[];
    if (!replace) {
      final existingOrderedAll = normalizeRecommendTagListUnbounded(
        orderedTags,
        canonicalizer: canonicalizer,
      );
      for (final tag in existingOrderedAll) {
        final key = _canonicalRecommendTagKey(tag, canonicalizer);
        if (admittedExcludedKeys.contains(key)) {
          conflictKeys.add(key);
          continue;
        }
        survivingExistingOrdered.add(tag);
      }
    }

    final combinedOrdered = normalizeRecommendTagListUnbounded(<String>[
      ...survivingNewOrdered,
      ...survivingExistingOrdered,
    ], canonicalizer: canonicalizer);
    final admittedOrdered = combinedOrdered.length <= maxRecommendOrderedTags
        ? combinedOrdered
        : List<String>.unmodifiable(
            combinedOrdered.sublist(0, maxRecommendOrderedTags),
          );
    final skippedOrderedCount = combinedOrdered.length - admittedOrdered.length;

    final resultTags = RecommendImportedTags(
      orderedTags: admittedOrdered,
      excludedTags: admittedExcluded,
      updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
    );
    return RecommendImportPlan(
      tags: resultTags,
      skippedExcludedCount: skippedExcludedCount,
      skippedOrderedCount: skippedOrderedCount,
      conflictDroppedOrderedCount: conflictKeys.length,
    );
  }

  /// Plans adding one or more [tags] to [excludedTags] using [canonicalizer]
  /// and enforcing [maxRecommendExcludedTags], backed by [planImport].
  RecommendExcludePlan planExcludeTags({
    required Iterable<String> tags,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
  }) {
    final validIncoming = normalizeRecommendTagListUnbounded(
      tags,
      canonicalizer: canonicalizer,
    );
    if (validIncoming.isEmpty) {
      return RecommendExcludePlan(tags: this);
    }

    final existingExcluded = normalizeRecommendTagList(
      excludedTags,
      maxCount: maxRecommendExcludedTags,
      canonicalizer: canonicalizer,
    );
    final existingExcludedKeys = <String>{
      for (final tag in existingExcluded)
        _canonicalRecommendTagKey(tag, canonicalizer),
    };

    final candidateNewTags = <String>[];
    var alreadyExcludedCount = 0;
    for (final tag in validIncoming) {
      final key = _canonicalRecommendTagKey(tag, canonicalizer);
      if (existingExcludedKeys.contains(key)) {
        alreadyExcludedCount++;
      } else {
        candidateNewTags.add(tag);
      }
    }

    if (candidateNewTags.isEmpty) {
      return RecommendExcludePlan(
        tags: this,
        validInputCount: validIncoming.length,
        alreadyExcludedCount: alreadyExcludedCount,
      );
    }

    final importPlan = planImport(
      newOrderedTags: const <String>[],
      newExcludedTags: candidateNewTags,
      replace: false,
      canonicalizer: canonicalizer,
    );

    final admittedTags = List<String>.unmodifiable(<String>[
      for (final tag in importPlan.tags.excludedTags)
        if (!existingExcludedKeys.contains(
          _canonicalRecommendTagKey(tag, canonicalizer),
        ))
          tag,
    ]);

    return RecommendExcludePlan(
      tags: importPlan.tags,
      admittedTags: admittedTags,
      validInputCount: validIncoming.length,
      alreadyExcludedCount: alreadyExcludedCount,
      skippedExcludedCount: importPlan.skippedExcludedCount,
      conflictDroppedOrderedCount: importPlan.conflictDroppedOrderedCount,
    );
  }

  /// Keeps saved exclusions ahead of new ones when merging at the cap.
  /// New priority tags still come first, unless an admitted exclusion or an
  /// incoming exclusion from the same import wins.
  ({RecommendImportedTags tags, int skippedNewExclusions}) merge({
    required Iterable<String> newOrderedTags,
    required Iterable<String> newExcludedTags,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
  }) {
    final plan = planImport(
      newOrderedTags: newOrderedTags,
      newExcludedTags: newExcludedTags,
      replace: false,
      canonicalizer: canonicalizer,
    );
    return (tags: plan.tags, skippedNewExclusions: plan.skippedExcludedCount);
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (orderedTags.isNotEmpty) 'ord': orderedTags,
      if (excludedTags.isNotEmpty) 'exc': excludedTags,
      if (updatedAtMs > 0) 'at': updatedAtMs,
    };
  }

  factory RecommendImportedTags.fromJson(Map<String, Object?> json) {
    final rawOrd = json['ord'];
    final rawExc = json['exc'];
    final rawAt = json['at'];
    final at = rawAt is int && rawAt > 0 ? rawAt : 0;
    return RecommendImportedTags.normalized(
      orderedTags: rawOrd is List
          ? rawOrd.whereType<String>()
          : const <String>[],
      excludedTags: rawExc is List
          ? rawExc.whereType<String>()
          : const <String>[],
      updatedAtMs: at,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! RecommendImportedTags ||
        other.updatedAtMs != updatedAtMs ||
        other.orderedTags.length != orderedTags.length ||
        other.excludedTags.length != excludedTags.length) {
      return false;
    }
    for (var i = 0; i < orderedTags.length; i++) {
      if (other.orderedTags[i] != orderedTags[i]) return false;
    }
    for (var i = 0; i < excludedTags.length; i++) {
      if (other.excludedTags[i] != excludedTags[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    updatedAtMs,
    Object.hashAll(orderedTags),
    Object.hashAll(excludedTags),
  );
}

/// Persisted preference data belonging to one local taste style.
///
/// The active style's content is exposed through the legacy flat fields of
/// [RecommendStoredState]; inactive styles are kept in
/// [RecommendStoredState.otherStyles].
class RecommendStyleData {
  final String id;
  final Map<int, RecommendFeedbackEntry> feedback;
  final RecommendFolderSnapshot? folderSnapshot;
  final RecommendImportedTags importedTags;
  final int updatedAtMs;
  final bool includeImplicitHistory;

  const RecommendStyleData({
    required this.id,
    this.feedback = const <int, RecommendFeedbackEntry>{},
    this.folderSnapshot,
    this.importedTags = RecommendImportedTags.empty,
    this.updatedAtMs = 0,
    bool? includeImplicitHistory,
  }) : includeImplicitHistory =
           includeImplicitHistory ?? (id == recommendDefaultStyleId);

  bool get isEmpty =>
      feedback.isEmpty && folderSnapshot == null && importedTags.isEmpty;
}

/// Complete persisted state for the opt-in local reading preference experiment.
///
/// Legacy single-profile fields ([feedback], [folderSnapshot], [importedTags],
/// [updatedAtMs]) always describe the currently active style.
class RecommendStoredState {
  final bool enabled;
  final Map<int, RecommendFeedbackEntry> feedback;
  final RecommendFolderSnapshot? folderSnapshot;
  final RecommendImportedTags importedTags;
  final int updatedAtMs;
  final bool includeImplicitHistory;

  /// Reserved ID (`default`) or store-generated ID of the active style.
  final String activeStyleId;

  /// Immutable style ID -> display name map, always including `default: 综合`.
  final Map<String, String> styleNames;

  /// Data for inactive styles, keyed by style ID.
  final Map<String, RecommendStyleData> otherStyles;

  /// Next numeric style ID serial; persisted to never reuse deleted IDs.
  final int styleSequence;

  /// Monotonic write revision for the versioned v2 envelope.
  final int rev;

  /// Whether the state uses the multi-style v2 envelope.
  final bool usesStyleProfiles;

  const RecommendStoredState({
    this.enabled = false,
    this.feedback = const <int, RecommendFeedbackEntry>{},
    this.folderSnapshot,
    this.importedTags = RecommendImportedTags.empty,
    this.updatedAtMs = 0,
    bool? includeImplicitHistory,
    this.activeStyleId = recommendDefaultStyleId,
    this.styleNames = const <String, String>{
      recommendDefaultStyleId: recommendDefaultStyleName,
    },
    this.otherStyles = const <String, RecommendStyleData>{},
    this.styleSequence = 1,
    this.rev = 0,
    this.usesStyleProfiles = false,
  }) : includeImplicitHistory =
           includeImplicitHistory ?? (activeStyleId == recommendDefaultStyleId);

  static const RecommendStoredState disabledEmpty = RecommendStoredState();

  String get activeStyleName =>
      styleNames[activeStyleId] ??
      (activeStyleId == recommendDefaultStyleId
          ? recommendDefaultStyleName
          : activeStyleId);

  bool get hasAnyData =>
      enabled ||
      feedback.isNotEmpty ||
      folderSnapshot != null ||
      importedTags.isNotEmpty ||
      includeImplicitHistory != (activeStyleId == recommendDefaultStyleId) ||
      usesStyleProfiles ||
      styleSequence > 1 ||
      styleNames.length > 1 ||
      otherStyles.isNotEmpty;

  RecommendStoredState copyWith({
    bool? enabled,
    Map<int, RecommendFeedbackEntry>? feedback,
    RecommendFolderSnapshot? folderSnapshot,
    bool clearFolderSnapshot = false,
    RecommendImportedTags? importedTags,
    int? updatedAtMs,
    bool? includeImplicitHistory,
    int? rev,
  }) {
    return RecommendStoredState(
      enabled: enabled ?? this.enabled,
      feedback: feedback == null
          ? this.feedback
          : Map<int, RecommendFeedbackEntry>.unmodifiable(feedback),
      folderSnapshot: clearFolderSnapshot
          ? null
          : (folderSnapshot ?? this.folderSnapshot),
      importedTags: importedTags ?? this.importedTags,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      includeImplicitHistory:
          includeImplicitHistory ?? this.includeImplicitHistory,
      activeStyleId: activeStyleId,
      styleNames: styleNames,
      otherStyles: otherStyles,
      styleSequence: styleSequence,
      rev: rev ?? this.rev,
      usesStyleProfiles: usesStyleProfiles,
    );
  }
}

/// In-memory joined local work (history + shelf markers + download tags +
/// cached detail metadata).
///
/// Only constructed on demand after opt-in is enabled; never persisted back to
/// the preference KV key.
class RecommendLocalWork {
  final int workId;
  final ShelfItem shelfItem;
  final List<String> tags;
  final int? cachedTotalPages;

  const RecommendLocalWork({
    required this.workId,
    required this.shelfItem,
    required this.tags,
    this.cachedTotalPages,
  });

  String get displayTitle => shelfItem.displayTitle;

  bool get hasTags => tags.isNotEmpty;

  bool get hasHistory => shelfItem.hasViewRecord;

  bool get isFinished => shelfItem.readingState == ShelfReadingState.finished;

  int? get lastPage => shelfItem.lastPage;

  int? get totalPages =>
      shelfItem.totalPages ??
      ((cachedTotalPages != null && cachedTotalPages! > 0)
          ? cachedTotalPages
          : null);

  DateTime? get viewedAt => shelfItem.viewedAtMs != null
      ? DateTime.fromMillisecondsSinceEpoch(shelfItem.viewedAtMs!)
      : null;

  TagReadingRecord? toEngineReadingRecord() {
    if (tags.isEmpty) {
      return null;
    }
    if (hasHistory) {
      return TagReadingRecord(
        workId: workId,
        tags: tags,
        lastPage: lastPage ?? 0,
        totalPages: totalPages,
        isFinished: isFinished,
        viewedAt: viewedAt,
      );
    }
    if (shelfItem.isDownloadCompleted) {
      final updatedAt = shelfItem.download?.updatedAt ?? 0;
      final downloadTs = updatedAt > 0
          ? updatedAt
          : (shelfItem.downloadCreatedAtMs ?? 0);
      return TagReadingRecord(
        workId: workId,
        tags: tags,
        lastPage: 0,
        totalPages: null,
        isFinished: false,
        viewedAt: downloadTs > 0
            ? DateTime.fromMillisecondsSinceEpoch(downloadTs)
            : null,
      );
    }
    return null;
  }

  TagWorkCandidate toEngineCandidate() {
    return TagWorkCandidate(workId: workId, tags: tags);
  }
}

/// Result of joining local `view_log`, `downloads`, and `ShelfMarker` records
/// by comic ID on demand.
class RecommendLocalDataset {
  final List<RecommendLocalWork> taggedWorks;
  final Map<int, RecommendLocalWork> taggedById;

  /// All positive local work IDs known from history, "稍后再看", or downloads,
  /// including entries without tags. Kept strictly in memory for discovery
  /// exclusion; never persisted and never used for scoring.
  final Set<int> knownWorkIds;

  final int untaggedLocalCount;
  final int taggedHistoryCount;
  final int untaggedHistoryCount;
  final ShelfMarkerStorageException? shelfStorageIssue;

  RecommendLocalDataset({
    required List<RecommendLocalWork> taggedWorks,
    required this.untaggedLocalCount,
    required this.taggedHistoryCount,
    required this.untaggedHistoryCount,
    Set<int> knownWorkIds = const <int>{},
    this.shelfStorageIssue,
  }) : taggedWorks = List<RecommendLocalWork>.unmodifiable(taggedWorks),
       taggedById = Map<int, RecommendLocalWork>.unmodifiable(
         <int, RecommendLocalWork>{
           for (final work in taggedWorks) work.workId: work,
         },
       ),
       knownWorkIds = Set<int>.unmodifiable(<int>{
         for (final work in taggedWorks)
           if (work.workId > 0) work.workId,
         for (final id in knownWorkIds)
           if (id > 0) id,
       });

  static final RecommendLocalDataset empty = RecommendLocalDataset(
    taggedWorks: const <RecommendLocalWork>[],
    untaggedLocalCount: 0,
    taggedHistoryCount: 0,
    untaggedHistoryCount: 0,
  );
}

/// Single UI-ready ranked local work with concise Chinese explanation.
class RecommendRankedEntry {
  final RecommendLocalWork localWork;
  final RankedTagWork ranked;
  final TagFeedbackVote? activeVote;
  final String chineseExplanation;

  const RecommendRankedEntry({
    required this.localWork,
    required this.ranked,
    required this.activeVote,
    required this.chineseExplanation,
  });

  int get workId => localWork.workId;
}

/// Formats a concise Chinese explanation from engine output.
String formatRecommendChineseExplanation(
  RankedTagWork ranked,
  TagPreferenceProfile profile,
) {
  if (ranked.status == TagCandidateStatus.untagged) {
    return '缺少标签，未参与偏好打分';
  }
  if (ranked.contributions.isEmpty) {
    final orderedIndex = ranked.bestOrderedTagRank;
    if (orderedIndex != null &&
        orderedIndex >= 0 &&
        orderedIndex < profile.orderedTags.length) {
      return '优先标签顺序：${profile.tagLabel(profile.orderedTags[orderedIndex])}';
    }
    return '已带标签，暂无明显偏好倾向';
  }
  final parts = <String>[];
  final shown = ranked.contributions.length > 3
      ? 3
      : ranked.contributions.length;
  for (var i = 0; i < shown; i++) {
    final c = ranked.contributions[i];
    final sign = c.score >= 0.0 ? '+' : '';
    parts.add('${c.displayTag}($sign${c.score.toStringAsFixed(2)})');
  }
  final suffix = ranked.contributions.length > shown
      ? ' 等${ranked.contributions.length}项'
      : '';
  return '标签匹配：${parts.join('、')}$suffix';
}

/// Builds a [RecommendLocalDataset] from [ShelfItem]s, strictly separating
/// tagged works from untagged works without inferring tags from titles.
///
/// Optionally joins [cachedMetadataById] from [ComicTagCache] to recover detail
/// tags and `pageCount` for online-read comics, and merges [extraKnownWorkIds]
/// (e.g. from the unbounded ID-only `view_log` index) into `knownWorkIds`.
RecommendLocalDataset buildRecommendLocalDataset(
  List<ShelfItem> shelfItems, {
  ShelfMarkerStorageException? shelfStorageIssue,
  Map<int, ComicTagCacheEntry> cachedMetadataById =
      const <int, ComicTagCacheEntry>{},
  Set<int> extraKnownWorkIds = const <int>{},
}) {
  final taggedWorks = <RecommendLocalWork>[];
  final knownWorkIds = <int>{
    for (final id in extraKnownWorkIds)
      if (id > 0) id,
  };
  var untaggedLocalCount = 0;
  var taggedHistoryCount = 0;
  var untaggedHistoryCount = 0;

  for (final item in shelfItems) {
    if (item.comicId <= 0) {
      continue;
    }
    knownWorkIds.add(item.comicId);
    final cached = cachedMetadataById[item.comicId];
    final combinedTags = normalizeRecommendTagList(<String>[
      ...item.customTags,
      ...item.downloadTags,
      if (cached != null) ...cached.tags,
    ], maxCount: maxRecommendTagsPerWork);

    if (combinedTags.isEmpty) {
      untaggedLocalCount++;
      if (item.hasViewRecord) {
        untaggedHistoryCount++;
      }
      continue;
    }

    if (item.hasViewRecord) {
      taggedHistoryCount++;
    }
    taggedWorks.add(
      RecommendLocalWork(
        workId: item.comicId,
        shelfItem: item,
        tags: combinedTags,
        cachedTotalPages: cached?.pageCount,
      ),
    );
  }

  return RecommendLocalDataset(
    taggedWorks: taggedWorks,
    knownWorkIds: knownWorkIds,
    untaggedLocalCount: untaggedLocalCount,
    taggedHistoryCount: taggedHistoryCount,
    untaggedHistoryCount: untaggedHistoryCount,
    shelfStorageIssue: shelfStorageIssue,
  );
}
