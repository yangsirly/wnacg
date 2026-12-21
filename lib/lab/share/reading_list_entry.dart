import 'reading_list_codec.dart';

export 'reading_list_codec.dart'
    show
        canonicalizeReadingListHost,
        readingListCompositeKey,
        readingListHostsCompatible;

/// Lightweight batch provenance attached to a saved reading list.
class ReadingListBatchMeta {
  const ReadingListBatchMeta({
    this.savedAtMs = 0,
    this.sourceKind = '',
    this.batchLabel = '',
  });

  final int savedAtMs;
  final String sourceKind;
  final String batchLabel;

  bool get isEmpty =>
      savedAtMs <= 0 && sourceKind.isEmpty && batchLabel.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    if (savedAtMs > 0) 'at': savedAtMs,
    if (sourceKind.isNotEmpty) 'src': sourceKind,
    if (batchLabel.isNotEmpty) 'lbl': batchLabel,
  };

  static ReadingListBatchMeta? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final atRaw = raw['at'];
    final srcRaw = raw['src'];
    final lblRaw = raw['lbl'];
    final meta = ReadingListBatchMeta(
      savedAtMs: atRaw is int && atRaw > 0 ? atRaw : 0,
      sourceKind: srcRaw is String ? srcRaw.trim() : '',
      batchLabel: lblRaw is String ? lblRaw.trim() : '',
    );
    return meta.isEmpty ? null : meta;
  }
}

/// Rich local metadata for one work saved inside a [SavedReadingList].
///
/// Stored separately in `lab_shared_reading_lists_meta_v1` so share payloads
/// keep only compact work references (`WNACG1:` or `WNACG3:`).
class ReadingListWorkEntry {
  ReadingListWorkEntry({
    required this.id,
    required this.title,
    this.cover = '',
    String sourceHost = '',
    this.savedAtMs = 0,
    this.pageCount,
    List<String> tags = const <String>[],
    this.listedDate,
    this.batchLabel = '',
  }) : sourceHost = canonicalizeReadingListHost(sourceHost),
       tags = List<String>.unmodifiable(_normalizeTags(tags));

  final int id;
  final String title;
  final String cover;
  final String sourceHost;
  final int savedAtMs;
  final int? pageCount;
  final List<String> tags;
  final String? listedDate;
  final String batchLabel;

  String get compositeKey =>
      readingListCompositeKey(id, sourceHost: sourceHost);

  bool get hasRichMetadata =>
      cover.isNotEmpty ||
      sourceHost.isNotEmpty ||
      savedAtMs > 0 ||
      (pageCount != null && pageCount! > 0) ||
      tags.isNotEmpty ||
      (listedDate != null && listedDate!.isNotEmpty) ||
      batchLabel.isNotEmpty;

  SharedWork toSharedWork() =>
      SharedWork(id: id, title: title, sourceHost: sourceHost);

  /// Merges [other] (same work ID) preserving the more complete fields.
  ReadingListWorkEntry mergeWith(ReadingListWorkEntry other) {
    final mergedTitle = other.title.trim().length > title.trim().length
        ? other.title
        : title;
    final mergedCover = cover.trim().isNotEmpty ? cover : other.cover;
    final mergedHost = sourceHost.isNotEmpty ? sourceHost : other.sourceHost;
    final mergedSavedAt = (savedAtMs > 0 && other.savedAtMs > 0)
        ? (savedAtMs <= other.savedAtMs ? savedAtMs : other.savedAtMs)
        : (savedAtMs > 0 ? savedAtMs : other.savedAtMs);
    final mergedPages = (pageCount != null && pageCount! > 0)
        ? pageCount
        : ((other.pageCount != null && other.pageCount! > 0)
              ? other.pageCount
              : null);
    final mergedTags = _normalizeTags(<String>[...tags, ...other.tags]);
    final mergedDate = (listedDate != null && listedDate!.trim().isNotEmpty)
        ? listedDate
        : other.listedDate;
    final mergedBatch = batchLabel.trim().isNotEmpty
        ? batchLabel
        : other.batchLabel;
    return ReadingListWorkEntry(
      id: id,
      title: mergedTitle,
      cover: mergedCover,
      sourceHost: mergedHost,
      savedAtMs: mergedSavedAt,
      pageCount: mergedPages,
      tags: mergedTags,
      listedDate: mergedDate,
      batchLabel: mergedBatch,
    );
  }

  Map<String, Object?> toMetaJson() => <String, Object?>{
    if (cover.trim().isNotEmpty) 'c': cover.trim(),
    if (sourceHost.isNotEmpty) 'h': sourceHost,
    if (savedAtMs > 0) 'at': savedAtMs,
    if (pageCount != null && pageCount! > 0) 'p': pageCount,
    if (tags.isNotEmpty) 't': tags,
    if (listedDate != null && listedDate!.trim().isNotEmpty)
      'd': listedDate!.trim(),
    if (batchLabel.trim().isNotEmpty) 'b': batchLabel.trim(),
  };

  static ReadingListWorkEntry? fromMetaJson(
    SharedWork work,
    Object? raw,
  ) {
    if (raw is! Map) {
      return null;
    }
    final cover = raw['c'] is String ? (raw['c'] as String).trim() : '';
    final metaHost = raw['h'] is String ? (raw['h'] as String) : '';
    final host = work.sourceHost.isNotEmpty ? work.sourceHost : metaHost;
    final at = raw['at'] is int && (raw['at'] as int) > 0
        ? raw['at'] as int
        : 0;
    final page = raw['p'] is int && (raw['p'] as int) > 0
        ? raw['p'] as int
        : null;
    final tagsRaw = raw['t'];
    final tags = tagsRaw is List
        ? tagsRaw.whereType<String>().toList(growable: false)
        : const <String>[];
    final date = raw['d'] is String ? (raw['d'] as String).trim() : null;
    final batch = raw['b'] is String ? (raw['b'] as String).trim() : '';
    return ReadingListWorkEntry(
      id: work.id,
      title: work.title,
      cover: cover,
      sourceHost: host,
      savedAtMs: at,
      pageCount: page,
      tags: tags,
      listedDate: (date != null && date.isNotEmpty) ? date : null,
      batchLabel: batch,
    );
  }

  static List<String> _normalizeTags(Iterable<String> raw) {
    final seen = <String>{};
    final result = <String>[];
    for (final tag in raw) {
      final cleaned = tag.trim();
      if (cleaned.isEmpty || !seen.add(cleaned.toLowerCase())) {
        continue;
      }
      result.add(cleaned);
      if (result.length >= 24) {
        break;
      }
    }
    return result;
  }
}

/// Result of appending/merging works into a saved reading list.
class ReadingListSaveResult<T> {
  const ReadingListSaveResult({
    required this.list,
    required this.addedCount,
    required this.duplicateCount,
    this.metaPersisted = true,
    this.metaError,
  });

  final T list;
  final int addedCount;
  final int duplicateCount;
  final bool metaPersisted;
  final String? metaError;
}
