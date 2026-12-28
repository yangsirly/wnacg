import 'dart:collection';

import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';

import 'discover_models.dart';

/// Local evidence only. [completed] means read through the final page, NOT a
/// publication's completion status. Null is unknown and must never hide a work.
class DiscoverDetailMetadata {
  final List<String> tags;
  final String title;
  final String uploaderName;
  final String uploaderUid;
  final int? totalPages;
  final bool? completed;

  const DiscoverDetailMetadata({
    this.tags = const <String>[],
    this.title = '',
    this.uploaderName = '',
    this.uploaderUid = '',
    this.totalPages,
    this.completed,
  });

  Iterable<String> valuesFor(DiscoverRuleTarget target) sync* {
    switch (target) {
      case DiscoverRuleTarget.tag:
        yield* tags;
        break;
      case DiscoverRuleTarget.uploader:
        if (uploaderName.isNotEmpty) yield uploaderName;
        if (uploaderUid.isNotEmpty) yield uploaderUid;
        break;
      case DiscoverRuleTarget.completed:
        if (completed == true) yield 'completed';
        break;
      default:
        break;
    }
  }
}

/// Distinct consumers that can register metadata indexing demand on
/// [DiscoverFilterMetadataIndex] without overwriting each other's state.
enum DiscoverMetadataDemandConsumer {
  /// Ranking-weight / bridged Reading Preferences demand registered by
  /// `DiscoverScreen`.
  discoverBridgedPreferences,

  /// Bridged Reading Preferences filtering demand registered by
  /// `FeedExclusionController`.
  feedExclusionBridged,

  /// Discover exclusion/keep-exception bridge demand registered by
  /// `DiscoverExclusionBridge`.
  discoverExclusionBridge,
}

/// Opt-in, origin-scoped RAM index, at most 300 entries by default. No fetches,
/// disk writes, title parsing, or asset loading. All supplied lists are copied.
class DiscoverFilterMetadataIndex {
  final int maxEntries;
  final LinkedHashMap<String, DiscoverDetailMetadata> _entries =
      LinkedHashMap<String, DiscoverDetailMetadata>();
  final Map<DiscoverSource, bool> _discoverSourceNeedsMetadata =
      <DiscoverSource, bool>{};
  final Map<DiscoverSource, bool> _feedSourceNeedsMetadata =
      <DiscoverSource, bool>{};
  final Map<DiscoverMetadataDemandConsumer, bool> _consumerNeedsMetadata =
      <DiscoverMetadataDemandConsumer, bool>{};

  DiscoverFilterMetadataIndex({this.maxEntries = 300}) : assert(maxEntries > 0);

  static bool rulesNeedMetadata(DiscoverRuleSet rules) => rules.rules.any(
    (rule) =>
        rule.target == DiscoverRuleTarget.tag ||
        rule.target == DiscoverRuleTarget.uploader ||
        rule.target == DiscoverRuleTarget.completed,
  );

  bool get needsMetadata =>
      _discoverSourceNeedsMetadata.values.any((value) => value) ||
      _feedSourceNeedsMetadata.values.any((value) => value) ||
      _consumerNeedsMetadata.values.any((value) => value);
  int get length => _entries.length;

  /// Updates `DiscoverScreen`'s per-source metadata demand slot.
  void setRules(DiscoverSource source, DiscoverRuleSet rules) {
    _discoverSourceNeedsMetadata[source] = rulesNeedMetadata(rules);
    if (!needsMetadata) _entries.clear();
  }

  /// Updates `FeedExclusionController`'s per-source metadata demand slot
  /// without overwriting `DiscoverScreen`'s rules.
  void setFeedExclusionRules(DiscoverSource source, DiscoverRuleSet rules) {
    _feedSourceNeedsMetadata[source] = rulesNeedMetadata(rules);
    if (!needsMetadata) _entries.clear();
  }

  /// Updates the metadata demand slot for a specific [consumer].
  void setConsumerNeedsMetadata(
    DiscoverMetadataDemandConsumer consumer,
    bool value,
  ) {
    _consumerNeedsMetadata[consumer] = value;
    if (!needsMetadata) _entries.clear();
  }

  /// Marks whether `DiscoverScreen`'s bridged Recommend tag exclusions or
  /// ranking tag weights require local detail tag indexing.
  void setBridgedNeedsMetadata(bool value) {
    setConsumerNeedsMetadata(
      DiscoverMetadataDemandConsumer.discoverBridgedPreferences,
      value,
    );
  }

  /// Marks whether `FeedExclusionController`'s bridged Recommend tag
  /// exclusions require local detail tag indexing.
  void setFeedExclusionBridgedNeedsMetadata(bool value) {
    setConsumerNeedsMetadata(
      DiscoverMetadataDemandConsumer.feedExclusionBridged,
      value,
    );
  }

  /// Marks whether bridged Discover exclusion or keep-exception rules (loaded
  /// for Recommend discovery) require local detail metadata indexing.
  void setDiscoverBridgeNeedsMetadata(bool value) {
    setConsumerNeedsMetadata(
      DiscoverMetadataDemandConsumer.discoverExclusionBridge,
      value,
    );
  }

  /// Only call with details already fetched for another user action. Hydrate
  /// source rules first. Pass the existing Discover opt-in as [enabled]; false
  /// performs no indexing. Do not pass scraped/guessed tags or series metadata.
  void recordFetchedDetail({
    required bool enabled,
    required String origin,
    required int comicId,
    required DiscoverDetailMetadata metadata,
  }) {
    if (!enabled || !needsMetadata || comicId <= 0) return;
    String bounded(String value) => value.trim().length <= 160
        ? value.trim()
        : value.trim().substring(0, 160);
    final key = '$origin#$comicId';
    _entries.remove(key);
    _entries[key] = DiscoverDetailMetadata(
      tags: List<String>.unmodifiable(
        metadata.tags.take(32).map(bounded).where((value) => value.isNotEmpty),
      ),
      title: bounded(metadata.title),
      uploaderName: bounded(metadata.uploaderName),
      uploaderUid: bounded(metadata.uploaderUid),
      totalPages: metadata.totalPages,
      // Completion is refreshed from history in a batch, never cached here.
    );
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  DiscoverDetailMetadata? forItem(DiscoverLoadedItem item) =>
      _entries[item.stableKey];

  DiscoverDetailMetadata? forOriginAndId(String origin, int comicId) =>
      comicId > 0 ? _entries['$origin#$comicId'] : null;

  void clear() {
    _entries.clear();
    _discoverSourceNeedsMetadata.clear();
    _feedSourceNeedsMetadata.clear();
    _consumerNeedsMetadata.clear();
  }
}

final DiscoverFilterMetadataIndex discoverFilterMetadata =
    DiscoverFilterMetadataIndex();

/// Zero-based saved page plus optional reliable local download page count.
class DiscoverReadingEvidence {
  final int lastPage;
  final int? totalPages;
  final String title;
  const DiscoverReadingEvidence(
    this.lastPage, {
    this.totalPages,
    this.title = '',
  });
}

typedef DiscoverHistoryBatchReader =
    Future<Map<int, DiscoverReadingEvidence>> Function(
      String origin,
      List<int> ids,
    );

/// SELECT-only bounded history lookup; at most two queries for 300 candidates.
/// No per-card loadViewLog, no history writes, no full shelf/global hydration.
Future<Map<int, DiscoverReadingEvidence>> readDiscoverHistoryBatch(
  String origin,
  List<int> ids,
) async {
  final result = <int, DiscoverReadingEvidence>{};
  final database = db;
  final boundedIds = ids.where((id) => id > 0).toSet().take(300).toList();
  for (var start = 0; start < boundedIds.length; start += 200) {
    final chunk = boundedIds.skip(start).take(200).toList();
    final placeholders = List<String>.filled(chunk.length, '?').join(',');
    final rows = await database.rawQuery(
      'SELECT h.comic_id, h.last_page, h.title, d.page_count, d.fetch_page '
      'FROM view_log h LEFT JOIN downloads d '
      'ON d.id = h.comic_id AND d.host = ? AND d.deleting = 0 '
      'WHERE h.viewed_at > 0 AND h.comic_id IN ($placeholders)',
      <Object?>[origin, ...chunk],
    );
    for (final row in rows) {
      final id = row['comic_id'];
      final lastPage = row['last_page'];
      final count = row['page_count'];
      if (id is int && lastPage is int) {
        result[id] = DiscoverReadingEvidence(
          lastPage,
          title: row['title'] is String ? row['title'] as String : '',
          totalPages: row['fetch_page'] == 1 && count is int ? count : null,
        );
      }
    }
  }
  return result;
}

/// Explicit-action preparation, never call from build/scroll. Disabled or
/// title/work/series-only rules perform zero metadata/history reads. Returns a
/// bounded immutable snapshot for a matcher; unknown or failed reads stay open.
Future<Map<String, DiscoverDetailMetadata>> loadDiscoverFilterMetadata({
  required bool enabled,
  required String origin,
  required List<DiscoverLoadedItem> items,
  required DiscoverRuleSet rules,
  bool includeDetailTags = false,
  DiscoverFilterMetadataIndex? index,
  DiscoverHistoryBatchReader readHistory = readDiscoverHistoryBatch,
  ComicTagCache? tagCache,
}) async {
  if (!enabled) return const <String, DiscoverDetailMetadata>{};
  final needsDetails =
      includeDetailTags ||
      rules.rules.any(
        (rule) =>
            rule.target == DiscoverRuleTarget.tag ||
            rule.target == DiscoverRuleTarget.uploader ||
            rule.target == DiscoverRuleTarget.completed,
      );
  if (!needsDetails) return const <String, DiscoverDetailMetadata>{};
  final candidates = items
      .where((item) => item.origin == origin)
      .take(300)
      .toList();
  final metadataIndex = index ?? discoverFilterMetadata;
  final needsCompleted = rules.rules.any(
    (rule) => rule.target == DiscoverRuleTarget.completed,
  );
  final needsTagCache =
      includeDetailTags ||
      needsCompleted ||
      rules.rules.any((rule) => rule.target == DiscoverRuleTarget.tag);
  var history = const <int, DiscoverReadingEvidence>{};
  final cachedPages = <int, int>{};
  final cachedTags = <int, List<String>>{};
  if (needsCompleted || needsTagCache) {
    final ids = candidates
        .map((item) => item.comic.id)
        .where((id) => id > 0)
        .toSet()
        .toList();
    if (ids.isNotEmpty) {
      final tasks = <Future<void>>[];
      if (needsCompleted) {
        tasks.add(() async {
          try {
            history = await readHistory(origin, ids);
          } catch (_) {
            // Unknown is not completed. Existing title/tag rules still apply.
          }
        }());
      }
      if (needsTagCache) {
        tasks.add(() async {
          try {
            final cache = tagCache ?? sharedComicTagCache;
            final hits = await cache.lookupEntryBatchAsync(origin, ids);
            for (final entry in hits.entries) {
              final p = entry.value.pageCount;
              if (p != null && p > 0) {
                cachedPages[entry.key] = p;
              }
              if (entry.value.tags.isNotEmpty) {
                cachedTags[entry.key] = entry.value.tags;
              }
            }
          } catch (_) {
            // Persisted tag/page-count fallback is best-effort; unknown stays null.
          }
        }());
      }
      if (tasks.length == 1) {
        await tasks.first;
      } else {
        await Future.wait<void>(tasks);
      }
    }
  }
  final result = <String, DiscoverDetailMetadata>{};
  for (final item in candidates) {
    final details = metadataIndex.forItem(item);
    final progress = history[item.comic.id];
    final total =
        progress?.totalPages ??
        details?.totalPages ??
        cachedPages[item.comic.id];
    final sameKnownTitle =
        progress != null &&
        progress.title.trim().toLowerCase() ==
            item.comic.title.trim().toLowerCase();
    final completed = sameKnownTitle && total != null && total >= 2
        ? progress.lastPage >= total - 1
        : null;
    final ramTags = details?.tags;
    final mergedTags = ramTags != null && ramTags.isNotEmpty
        ? ramTags
        : (cachedTags[item.comic.id] ?? const <String>[]);
    result[item.stableKey] = DiscoverDetailMetadata(
      tags: mergedTags,
      uploaderName: details?.uploaderName ?? '',
      uploaderUid: details?.uploaderUid ?? '',
      totalPages: total,
      completed: completed,
    );
  }
  return Map<String, DiscoverDetailMetadata>.unmodifiable(result);
}
