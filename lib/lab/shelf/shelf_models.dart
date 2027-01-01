import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';

/// Objective reading progress state derived strictly from local SQLite signals.
enum ShelfReadingState {
  /// Known total pages (>= 2) and local `last_page` reached the final page.
  finished,

  /// Local `last_page > 0` without reaching a known final page.
  reading,

  /// Downloaded completely and no local `view_log` record exists at all.
  unread,

  /// Local signals are insufficient to determine reading progress safely
  /// (e.g. `last_page == 0` after viewing detail page, incomplete download,
  /// or orphan marker without history/download).
  unknown,
}

/// Objective local download state from the `downloads` table.
enum ShelfDownloadState { none, completed, downloading, failed }

/// Smart bookshelf filter categories.
enum ShelfFilter {
  all,
  readLater,
  recent,
  downloadedUnread,
  reading,
  finished,
  downloaded,
  unknown,
}

extension ShelfFilterLabel on ShelfFilter {
  String get label {
    switch (this) {
      case ShelfFilter.all:
        return '全部';
      case ShelfFilter.readLater:
        return '稍后再看';
      case ShelfFilter.recent:
        return '最近阅读';
      case ShelfFilter.downloadedUnread:
        return '已下载未读';
      case ShelfFilter.reading:
        return '阅读中';
      case ShelfFilter.finished:
        return '已读完';
      case ShelfFilter.downloaded:
        return '本地下载';
      case ShelfFilter.unknown:
        return '进度未知';
    }
  }
}

extension ShelfReadingStateLabel on ShelfReadingState {
  String get label {
    switch (this) {
      case ShelfReadingState.finished:
        return '已读完';
      case ShelfReadingState.reading:
        return '阅读中';
      case ShelfReadingState.unread:
        return '未读';
      case ShelfReadingState.unknown:
        return '进度未知';
    }
  }
}

extension ShelfDownloadStateLabel on ShelfDownloadState {
  String get label {
    switch (this) {
      case ShelfDownloadState.none:
        return '未下载';
      case ShelfDownloadState.completed:
        return '已下载';
      case ShelfDownloadState.downloading:
        return '下载中';
      case ShelfDownloadState.failed:
        return '下载失败';
    }
  }
}

/// Maximum length of a single custom shelf tag.
const int maxShelfTagLength = 24;

/// Maximum number of custom tags stored per comic in local KV.
const int maxShelfTagsPerItem = 20;

/// Maximum length of a local title snapshot saved when manually adding a comic
/// to "稍后再看" so it stays recognizable even without history or downloads.
const int maxShelfTitleSnapshotLength = 120;

/// Maximum length of a local cover URL snapshot saved when adding a comic to
/// "稍后再看" so online covers can render before opening detail or downloading.
const int maxShelfCoverSnapshotLength = 512;

/// Maximum length of a per-comic local note persisted in KV.
const int maxShelfNoteLength = 500;

final RegExp _shelfNoteControlCharsRegExp = RegExp(
  r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+',
);
final RegExp _shelfWhitespaceRegExp = RegExp(r'\s+');
final RegExp _shelfTitleControlCharsRegExp = RegExp(r'[\x00-\x1F\x7F]+');
final RegExp _shelfTagSplitRegExp = RegExp(r'[,，、\n\r]+');

/// Normalizes a per-comic local note: normalizes line endings, strips
/// non-newline control characters, trims leading/trailing whitespace, and caps
/// length at [maxShelfNoteLength]. Returns `''` when blank.
String normalizeShelfNote(String? raw) {
  if (raw == null) return '';
  final normalized = raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_shelfNoteControlCharsRegExp, '')
      .trim();
  if (normalized.isEmpty) return '';
  if (normalized.length <= maxShelfNoteLength) {
    return normalized;
  }
  return normalized.substring(0, maxShelfNoteLength).trimRight();
}

/// Normalizes a single tag string; returns `null` if blank after trimming.
String? normalizeShelfTag(String raw) {
  final collapsed = raw.trim().replaceAll(_shelfWhitespaceRegExp, ' ');
  if (collapsed.isEmpty) {
    return null;
  }
  if (collapsed.length <= maxShelfTagLength) {
    return collapsed;
  }
  return collapsed.substring(0, maxShelfTagLength);
}

/// Normalizes a local title snapshot for a manually saved "稍后再看" item.
///
/// Strips control characters, collapses whitespace, and caps length.
String normalizeShelfTitleSnapshot(String? raw) {
  if (raw == null) return '';
  final cleaned = raw
      .replaceAll(_shelfTitleControlCharsRegExp, ' ')
      .trim()
      .replaceAll(_shelfWhitespaceRegExp, ' ');
  if (cleaned.isEmpty) return '';
  if (cleaned.length <= maxShelfTitleSnapshotLength) {
    return cleaned;
  }
  return cleaned.substring(0, maxShelfTitleSnapshotLength);
}

/// Normalizes a local cover URL snapshot saved for a "稍后再看" item.
///
/// Accepts HTTPS/HTTP URLs, protocol-relative `//...` URLs (upgraded to
/// `https:`), and site-relative `/...` paths. Strips control characters and
/// rejects non-web schemes or oversized values.
String normalizeShelfCoverSnapshot(String? raw) {
  if (raw == null) return '';
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      _shelfTitleControlCharsRegExp.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    return '';
  }
  final normalized = trimmed.startsWith('//') ? 'https:$trimmed' : trimmed;
  if (normalized.length > maxShelfCoverSnapshotLength) {
    return '';
  }
  final lower = normalized.toLowerCase();
  if (lower.startsWith('https://') ||
      lower.startsWith('http://') ||
      normalized.startsWith('/')) {
    return normalized;
  }
  return '';
}

/// Trims, deduplicates (preserving first-seen order), and caps custom tags.
List<String> normalizeShelfTags(Iterable<String> rawTags) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in rawTags) {
    final normalized = normalizeShelfTag(raw);
    if (normalized == null) {
      continue;
    }
    final dedupeKey = normalized.toLowerCase();
    if (seen.add(dedupeKey)) {
      result.add(normalized);
      if (result.length >= maxShelfTagsPerItem) {
        break;
      }
    }
  }
  return List<String>.unmodifiable(result);
}

/// Parses a user input string containing one or more tags separated by commas
/// (ASCII or full-width) or newlines.
List<String> parseShelfTagInput(String rawInput) {
  if (rawInput.trim().isEmpty) {
    return const <String>[];
  }
  final parts = rawInput.split(_shelfTagSplitRegExp);
  return normalizeShelfTags(parts);
}

/// Minimal, non-sensitive local marker persisted in KV per comic ID.
///
/// Stores `readLater` flag, `laterAddedAt` timestamp, optional minimal local
/// title/cover snapshots (only while `readLater == true`, cleared on removal),
/// custom `tags`, and `updatedAt`. Never persists cookies or account data.
class ShelfMarker {
  final bool readLater;
  final List<String> tags;
  final int updatedAt;
  final int laterAddedAt;
  final String titleSnapshot;
  final String coverSnapshot;
  final String note;

  const ShelfMarker({
    this.readLater = false,
    this.tags = const <String>[],
    this.updatedAt = 0,
    this.laterAddedAt = 0,
    this.titleSnapshot = '',
    this.coverSnapshot = '',
    this.note = '',
  });

  static const ShelfMarker empty = ShelfMarker();

  bool get isEmpty => !readLater && tags.isEmpty && note.isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// Effective timestamp for "稍后再看" descending order (compatible with
  /// legacy KV records that only stored `at`).
  int get effectiveLaterAddedAt =>
      !readLater ? 0 : (laterAddedAt > 0 ? laterAddedAt : updatedAt);

  ShelfMarker copyWith({
    bool? readLater,
    List<String>? tags,
    int? updatedAt,
    int? laterAddedAt,
    String? titleSnapshot,
    String? coverSnapshot,
    String? note,
  }) {
    final nextReadLater = readLater ?? this.readLater;
    final nextLaterAddedAt = !nextReadLater
        ? 0
        : (laterAddedAt ?? this.laterAddedAt);
    final nextTitle = !nextReadLater
        ? ''
        : normalizeShelfTitleSnapshot(titleSnapshot ?? this.titleSnapshot);
    final nextCover = !nextReadLater
        ? ''
        : normalizeShelfCoverSnapshot(coverSnapshot ?? this.coverSnapshot);
    final nextNote = note == null ? this.note : normalizeShelfNote(note);
    return ShelfMarker(
      readLater: nextReadLater,
      tags: tags == null ? this.tags : normalizeShelfTags(tags),
      updatedAt: updatedAt ?? this.updatedAt,
      laterAddedAt: nextLaterAddedAt < 0 ? 0 : nextLaterAddedAt,
      titleSnapshot: nextTitle,
      coverSnapshot: nextCover,
      note: nextNote,
    );
  }

  Map<String, Object?> toJson() {
    final normalizedTitle = readLater
        ? normalizeShelfTitleSnapshot(titleSnapshot)
        : '';
    final normalizedCover = readLater
        ? normalizeShelfCoverSnapshot(coverSnapshot)
        : '';
    final normalizedNote = normalizeShelfNote(note);
    return <String, Object?>{
      if (readLater) 'rl': true,
      if (readLater && laterAddedAt > 0) 'la': laterAddedAt,
      if (readLater && normalizedTitle.isNotEmpty) 't': normalizedTitle,
      if (readLater && normalizedCover.isNotEmpty) 'c': normalizedCover,
      if (tags.isNotEmpty) 'tags': tags,
      if (normalizedNote.isNotEmpty) 'n': normalizedNote,
      if (updatedAt > 0) 'at': updatedAt,
    };
  }

  /// Serializes an already-canonical [ShelfMarker] without repeating string
  /// normalization.
  Map<String, Object?> toCanonicalJson() {
    return <String, Object?>{
      if (readLater) 'rl': true,
      if (readLater && laterAddedAt > 0) 'la': laterAddedAt,
      if (readLater && titleSnapshot.isNotEmpty) 't': titleSnapshot,
      if (readLater && coverSnapshot.isNotEmpty) 'c': coverSnapshot,
      if (tags.isNotEmpty) 'tags': tags,
      if (note.isNotEmpty) 'n': note,
      if (updatedAt > 0) 'at': updatedAt,
    };
  }

  factory ShelfMarker.fromJson(Map<String, Object?> json) {
    final rl = json['rl'] == true;
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? normalizeShelfTags(rawTags.whereType<String>())
        : const <String>[];
    final at = _nonNegativeInt(json['at']);
    final rawLa = _nonNegativeInt(json['la']);
    final la = rl ? (rawLa > 0 ? rawLa : at) : 0;
    final rawTitle = json['t'];
    final title = rl && rawTitle is String
        ? normalizeShelfTitleSnapshot(rawTitle)
        : '';
    final rawCover = json['c'];
    final cover = rl && rawCover is String
        ? normalizeShelfCoverSnapshot(rawCover)
        : '';
    final rawNote = json['n'];
    final note = rawNote is String ? normalizeShelfNote(rawNote) : '';
    return ShelfMarker(
      readLater: rl,
      tags: tags,
      updatedAt: at,
      laterAddedAt: la,
      titleSnapshot: title,
      coverSnapshot: cover,
      note: note,
    );
  }

  static int _nonNegativeInt(Object? raw) {
    if (raw is int) return raw < 0 ? 0 : raw;
    if (raw is num) {
      final v = raw.toInt();
      return v < 0 ? 0 : v;
    }
    return 0;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ShelfMarker ||
        other.readLater != readLater ||
        other.updatedAt != updatedAt ||
        other.laterAddedAt != laterAddedAt ||
        other.titleSnapshot != titleSnapshot ||
        other.coverSnapshot != coverSnapshot ||
        other.note != note ||
        other.tags.length != tags.length) {
      return false;
    }
    for (var i = 0; i < tags.length; i++) {
      if (other.tags[i] != tags[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    readLater,
    updatedAt,
    laterAddedAt,
    titleSnapshot,
    coverSnapshot,
    note,
    Object.hashAll(tags),
  );
}

/// Read-only snapshot of a local `view_log` row.
class ShelfHistoryRecord {
  final int comicId;
  final String title;
  final String cover;
  final int lastPage;
  final int viewedAt;

  const ShelfHistoryRecord({
    required this.comicId,
    required this.title,
    required this.cover,
    required this.lastPage,
    required this.viewedAt,
  });

  /// Matches `history.dart`'s definition of a real browsing-history entry vs a
  /// progress-only row.
  bool get hasBrowsingMetadata =>
      viewedAt > 0 && (title.isNotEmpty || cover.isNotEmpty);

  bool get hasViewRecord => viewedAt > 0;
}

/// Read-only snapshot of a local `downloads` row (excluding `deleting != 0`).
class ShelfDownloadRecord {
  final int id;
  final String host;
  final String cover;
  final String title;
  final int status;
  final bool coverDownload;
  final bool fetchedInfo;
  final bool fetchPage;
  final int pageCount;
  final int pageDown;
  final bool deleting;
  final String coverPath;
  final List<String> labels;
  final List<String> tags;
  final int createdAt;
  final int updatedAt;

  const ShelfDownloadRecord({
    required this.id,
    required this.host,
    required this.cover,
    required this.title,
    required this.status,
    required this.coverDownload,
    required this.fetchedInfo,
    required this.fetchPage,
    required this.pageCount,
    required this.pageDown,
    required this.deleting,
    required this.coverPath,
    this.labels = const <String>[],
    this.tags = const <String>[],
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  bool get isCompleted => !deleting && status == downloadStatusSuccess;

  bool get isFailed => !deleting && status == downloadStatusFailed;

  bool get isDownloading => !deleting && status == downloadStatusPending;

  bool get canOpenOfflineDetail => !deleting && fetchedInfo && fetchPage;

  int? get knownTotalPages => (fetchPage && pageCount > 0) ? pageCount : null;

  ComicDownloadDto toDownloadDto() {
    return ComicDownloadDto(
      host: host,
      id: id,
      cover: cover,
      title: title,
      status: status,
      coverDownload: coverDownload,
      fetchedInfo: fetchedInfo,
      fetchPage: fetchPage,
      pageCount: pageCount,
      pageDown: pageDown,
      deleting: deleting,
      coverPath: coverPath,
    );
  }
}

/// Result of objective reading-state classification.
class ShelfClassification {
  final ShelfReadingState readingState;
  final ShelfDownloadState downloadState;
  final String basis;

  const ShelfClassification({
    required this.readingState,
    required this.downloadState,
    required this.basis,
  });
}

/// Classifies a comic's reading and download state strictly from objective
/// local signals without guessing missing fields.
ShelfClassification classifyShelfSignals({
  required ShelfHistoryRecord? history,
  required ShelfDownloadRecord? download,
}) {
  final ShelfDownloadState downloadState;
  if (download == null || download.deleting) {
    downloadState = ShelfDownloadState.none;
  } else if (download.isCompleted) {
    downloadState = ShelfDownloadState.completed;
  } else if (download.isFailed) {
    downloadState = ShelfDownloadState.failed;
  } else {
    downloadState = ShelfDownloadState.downloading;
  }

  final int? totalPages = download?.knownTotalPages;
  final bool hasView = history != null && history.hasViewRecord;
  final int? lastPage = hasView
      ? (history.lastPage < 0 ? 0 : history.lastPage)
      : null;

  // 1. Finished: strictly requires known totalPages >= 2 and reaching final page.
  if (hasView &&
      lastPage != null &&
      totalPages != null &&
      totalPages >= 2 &&
      lastPage >= totalPages - 1) {
    return ShelfClassification(
      readingState: ShelfReadingState.finished,
      downloadState: downloadState,
      basis: '已读至末页（第 $totalPages/$totalPages 页）',
    );
  }

  // 2. Reading: strictly requires objective page turn (`last_page > 0`).
  if (hasView && lastPage != null && lastPage > 0) {
    final displayPage = totalPages != null
        ? (lastPage + 1).clamp(1, totalPages)
        : lastPage + 1;
    final basis = totalPages != null
        ? '阅读至第 $displayPage/$totalPages 页'
        : '阅读至第 $displayPage 页（总页数未知）';
    return ShelfClassification(
      readingState: ShelfReadingState.reading,
      downloadState: downloadState,
      basis: basis,
    );
  }

  // 3. Unread: completed local download with strictly zero local view records.
  if (!hasView && downloadState == ShelfDownloadState.completed) {
    final pageHint = totalPages != null ? '（共 $totalPages 页）' : '';
    return ShelfClassification(
      readingState: ShelfReadingState.unread,
      downloadState: downloadState,
      basis: '已下载完成$pageHint，无本地阅读记录',
    );
  }

  // 4. Unknown: do not guess when evidence is ambiguous or missing.
  if (hasView) {
    final totalHint = totalPages != null ? '，共 $totalPages 页' : '，总页数未知';
    return ShelfClassification(
      readingState: ShelfReadingState.unknown,
      downloadState: downloadState,
      basis: '仅浏览或停在第 1 页（未记录翻页进度$totalHint）',
    );
  }

  if (downloadState == ShelfDownloadState.downloading) {
    final progressHint = (download != null && download.pageCount > 0)
        ? '（已下 ${download.pageDown}/${download.pageCount} 页）'
        : '';
    return ShelfClassification(
      readingState: ShelfReadingState.unknown,
      downloadState: downloadState,
      basis: '下载尚未完成$progressHint，无本地阅读记录',
    );
  }

  if (downloadState == ShelfDownloadState.failed) {
    return ShelfClassification(
      readingState: ShelfReadingState.unknown,
      downloadState: downloadState,
      basis: '下载未成功，无本地阅读记录',
    );
  }

  return const ShelfClassification(
    readingState: ShelfReadingState.unknown,
    downloadState: ShelfDownloadState.none,
    basis: '无本地历史与下载记录（仅保留本地标记），进度未知',
  );
}

/// Merged local shelf item combining local history, local downloads, and
/// local KV markers.
class ShelfItem {
  final int comicId;
  final String title;
  final String coverUrl;
  final String localCoverPath;
  final bool hasLocalCover;
  final ShelfHistoryRecord? history;
  final ShelfDownloadRecord? download;
  final ShelfMarker marker;
  final ShelfReadingState readingState;
  final ShelfDownloadState downloadState;
  final String classificationBasis;

  const ShelfItem({
    required this.comicId,
    required this.title,
    required this.coverUrl,
    required this.localCoverPath,
    required this.hasLocalCover,
    required this.history,
    required this.download,
    required this.marker,
    required this.readingState,
    required this.downloadState,
    required this.classificationBasis,
  });

  bool get isReadLater => marker.readLater;

  List<String> get customTags => marker.tags;

  String get note => marker.note;

  bool get hasNote => marker.note.isNotEmpty;

  List<String> get downloadTags => download?.tags ?? const <String>[];

  List<String> get downloadLabels => download?.labels ?? const <String>[];

  bool get hasLocalMarker => marker.isNotEmpty;

  bool get hasHistory => history != null && history!.hasBrowsingMetadata;

  bool get hasViewRecord => history != null && history!.hasViewRecord;

  bool get hasDownload => download != null && !download!.deleting;

  bool get isDownloadCompleted => downloadState == ShelfDownloadState.completed;

  bool get canOpenOfflineDetail => download?.canOpenOfflineDetail ?? false;

  int? get viewedAtMs =>
      (history != null && history!.viewedAt > 0) ? history!.viewedAt : null;

  int? get laterAddedAtMs =>
      marker.effectiveLaterAddedAt > 0 ? marker.effectiveLaterAddedAt : null;

  int? get downloadCreatedAtMs => (download != null && download!.createdAt > 0)
      ? download!.createdAt
      : null;

  int? get totalPages => download?.knownTotalPages;

  int? get lastPage =>
      hasViewRecord ? (history!.lastPage < 0 ? 0 : history!.lastPage) : null;

  /// Effective sort timestamp (strictly derived from known local timestamps;
  /// `0` when all timestamps are unknown).
  int get latestActivityAtMs {
    var best = 0;
    final v = viewedAtMs ?? 0;
    if (v > best) best = v;
    final d = download?.updatedAt ?? 0;
    if (d > best) best = d;
    final c = downloadCreatedAtMs ?? 0;
    if (c > best) best = c;
    if (marker.effectiveLaterAddedAt > best) {
      best = marker.effectiveLaterAddedAt;
    }
    if (marker.updatedAt > best) best = marker.updatedAt;
    return best;
  }

  String get displayTitle =>
      title.trim().isNotEmpty ? title.trim() : '漫画 #$comicId';

  ComicSimple toComicSimple() {
    return ComicSimple(
      id: comicId,
      cover: coverUrl,
      title: displayTitle,
      favouriteId: 0,
    );
  }

  bool matchesFilter(ShelfFilter filter) {
    switch (filter) {
      case ShelfFilter.all:
        return true;
      case ShelfFilter.readLater:
        return isReadLater;
      case ShelfFilter.recent:
        return hasViewRecord;
      case ShelfFilter.downloadedUnread:
        return isDownloadCompleted && readingState == ShelfReadingState.unread;
      case ShelfFilter.reading:
        return readingState == ShelfReadingState.reading;
      case ShelfFilter.finished:
        return readingState == ShelfReadingState.finished;
      case ShelfFilter.downloaded:
        return hasDownload;
      case ShelfFilter.unknown:
        return readingState == ShelfReadingState.unknown;
    }
  }

  bool hasTagIgnoreCase(String tag) {
    final target = tag.trim().toLowerCase();
    if (target.isEmpty) return true;
    for (final t in customTags) {
      if (t.toLowerCase() == target) return true;
    }
    for (final t in downloadTags) {
      if (t.toLowerCase() == target) return true;
    }
    return false;
  }

  bool matchesQuery(String rawQuery) {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) return true;
    if (comicId.toString().contains(query)) return true;
    if (displayTitle.toLowerCase().contains(query)) return true;
    if (note.isNotEmpty && note.toLowerCase().contains(query)) return true;
    for (final t in customTags) {
      if (t.toLowerCase().contains(query)) return true;
    }
    for (final t in downloadTags) {
      if (t.toLowerCase().contains(query)) return true;
    }
    for (final l in downloadLabels) {
      if (l.toLowerCase().contains(query)) return true;
    }
    return false;
  }
}

/// Merges local history rows, local downloads, and local KV markers into a
/// deduplicated list of [ShelfItem]s.
///
/// Progress-only `view_log` rows (empty title and cover) are attached to
/// matching downloads/markers so offline reading progress is preserved, while
/// unattached chapter-progress rows are excluded from top-level shelf items.
List<ShelfItem> mergeShelfItems({
  required List<ShelfHistoryRecord> histories,
  required List<ShelfDownloadRecord> downloads,
  required Map<int, ShelfMarker> markers,
}) {
  final historyById = <int, ShelfHistoryRecord>{};
  for (final record in histories) {
    historyById[record.comicId] = record;
  }

  final downloadById = <int, ShelfDownloadRecord>{};
  for (final record in downloads) {
    if (!record.deleting) {
      downloadById[record.id] = record;
    }
  }

  final allIds = <int>{
    ...downloadById.keys,
    for (final entry in markers.entries)
      if (entry.value.isNotEmpty) entry.key,
    for (final record in histories)
      if (record.hasBrowsingMetadata) record.comicId,
  };

  final items = <ShelfItem>[];
  for (final id in allIds) {
    final history = historyById[id];
    final download = downloadById[id];
    final marker = markers[id] ?? ShelfMarker.empty;

    final title = (download != null && download.title.trim().isNotEmpty)
        ? download.title.trim()
        : (history != null && history.title.trim().isNotEmpty)
        ? history.title.trim()
        : marker.titleSnapshot.trim();
    final coverUrl = (download != null && download.cover.trim().isNotEmpty)
        ? download.cover.trim()
        : (history != null && history.cover.trim().isNotEmpty)
        ? history.cover.trim()
        : marker.coverSnapshot.trim();
    final hasLocalCover =
        download != null &&
        download.coverDownload &&
        download.coverPath.trim().isNotEmpty;
    final localCoverPath = hasLocalCover ? download.coverPath.trim() : '';

    final classification = classifyShelfSignals(
      history: history,
      download: download,
    );

    items.add(
      ShelfItem(
        comicId: id,
        title: title,
        coverUrl: coverUrl,
        localCoverPath: localCoverPath,
        hasLocalCover: hasLocalCover,
        history: history,
        download: download,
        marker: marker,
        readingState: classification.readingState,
        downloadState: classification.downloadState,
        classificationBasis: classification.basis,
      ),
    );
  }

  items.sort(_compareDefault);
  return items;
}

/// Applies [filter], optional [selectedTag], and optional [query], then sorts
/// deterministically according to [filter].
List<ShelfItem> filterAndSortShelfItems(
  List<ShelfItem> items, {
  required ShelfFilter filter,
  String? selectedTag,
  String query = '',
}) {
  final filtered = items.where((item) {
    if (!item.matchesFilter(filter)) return false;
    if (selectedTag != null &&
        selectedTag.trim().isNotEmpty &&
        !item.hasTagIgnoreCase(selectedTag)) {
      return false;
    }
    if (!item.matchesQuery(query)) return false;
    return true;
  }).toList();

  switch (filter) {
    case ShelfFilter.recent:
      filtered.sort((a, b) {
        final cmp = (b.viewedAtMs ?? 0).compareTo(a.viewedAtMs ?? 0);
        if (cmp != 0) return cmp;
        return b.comicId.compareTo(a.comicId);
      });
    case ShelfFilter.readLater:
      filtered.sort((a, b) {
        final cmp = b.marker.effectiveLaterAddedAt.compareTo(
          a.marker.effectiveLaterAddedAt,
        );
        if (cmp != 0) return cmp;
        return _compareDefault(a, b);
      });
    case ShelfFilter.downloadedUnread:
    case ShelfFilter.downloaded:
      filtered.sort((a, b) {
        final cmp = (b.downloadCreatedAtMs ?? 0).compareTo(
          a.downloadCreatedAtMs ?? 0,
        );
        if (cmp != 0) return cmp;
        return b.comicId.compareTo(a.comicId);
      });
    case ShelfFilter.all:
    case ShelfFilter.reading:
    case ShelfFilter.finished:
    case ShelfFilter.unknown:
      filtered.sort(_compareDefault);
  }
  return filtered;
}

/// Collects all distinct custom tags first (ordered by frequency desc, then
/// lexicographically), followed by distinct local download tags.
List<({String tag, bool isCustom, int count})> collectShelfTags(
  List<ShelfItem> items,
) {
  final customCounts = <String, ({String display, int count})>{};
  final downloadCounts = <String, ({String display, int count})>{};

  for (final item in items) {
    final seenInItemCustom = <String>{};
    for (final raw in item.customTags) {
      final key = raw.toLowerCase();
      if (!seenInItemCustom.add(key)) continue;
      final existing = customCounts[key];
      customCounts[key] = existing == null
          ? (display: raw, count: 1)
          : (display: existing.display, count: existing.count + 1);
    }
    final seenInItemDownload = <String>{};
    for (final raw in item.downloadTags) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final key = trimmed.toLowerCase();
      if (customCounts.containsKey(key) || !seenInItemDownload.add(key)) {
        continue;
      }
      final existing = downloadCounts[key];
      downloadCounts[key] = existing == null
          ? (display: trimmed, count: 1)
          : (display: existing.display, count: existing.count + 1);
    }
  }

  // Remove download tags that collide with custom tags added later in iteration.
  downloadCounts.removeWhere((key, _) => customCounts.containsKey(key));

  final customEntries =
      customCounts.values
          .map((e) => (tag: e.display, isCustom: true, count: e.count))
          .toList()
        ..sort((a, b) {
          final cmp = b.count.compareTo(a.count);
          if (cmp != 0) return cmp;
          return a.tag.compareTo(b.tag);
        });

  final downloadEntries =
      downloadCounts.values
          .map((e) => (tag: e.display, isCustom: false, count: e.count))
          .toList()
        ..sort((a, b) {
          final cmp = b.count.compareTo(a.count);
          if (cmp != 0) return cmp;
          return a.tag.compareTo(b.tag);
        });

  return <({String tag, bool isCustom, int count})>[
    ...customEntries,
    ...downloadEntries,
  ];
}

int _compareDefault(ShelfItem a, ShelfItem b) {
  final cmp = b.latestActivityAtMs.compareTo(a.latestActivityAtMs);
  if (cmp != 0) return cmp;
  return b.comicId.compareTo(a.comicId);
}

/// Flattened entry in reading history mode: either a non-interactive relative
/// date header or a comic row.
sealed class ShelfHistoryListEntry {
  const ShelfHistoryListEntry();
}

/// Non-interactive section header for a relative local-date bucket in reading
/// history.
class ShelfHistoryDateHeader extends ShelfHistoryListEntry {
  final String label;
  final int count;

  const ShelfHistoryDateHeader({required this.label, required this.count});
}

/// Comic row item within a reading history date bucket.
class ShelfHistoryComicEntry extends ShelfHistoryListEntry {
  final ShelfItem item;

  const ShelfHistoryComicEntry(this.item);
}

/// Maps a local-time `viewedAtMs` timestamp to a relative date bucket label:
/// - `今天`: same local calendar day as [now]
/// - `昨天`: previous local calendar day
/// - `本周`: within the past 7 local calendar days excluding today & yesterday
/// - `YYYY-MM-DD`: older dates (or future timestamps from clock skew)
/// - `时间未知`: missing or non-positive timestamps
String formatHistoryDateBucket(int? viewedAtMs, {DateTime? now}) {
  if (viewedAtMs == null || viewedAtMs <= 0) {
    return '时间未知';
  }
  final localNow = (now ?? DateTime.now()).toLocal();
  final localViewed = DateTime.fromMillisecondsSinceEpoch(viewedAtMs).toLocal();
  final utcToday = DateTime.utc(localNow.year, localNow.month, localNow.day);
  final utcViewed = DateTime.utc(
    localViewed.year,
    localViewed.month,
    localViewed.day,
  );
  final diffDays = utcToday.difference(utcViewed).inDays;
  if (diffDays == 0) {
    return '今天';
  }
  if (diffDays == 1) {
    return '昨天';
  }
  if (diffDays >= 2 && diffDays <= 6) {
    return '本周';
  }
  final y = localViewed.year.toString().padLeft(4, '0');
  final m = localViewed.month.toString().padLeft(2, '0');
  final d = localViewed.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Projects an already-sorted list of history [ShelfItem]s into a flat list of
/// [ShelfHistoryDateHeader] and [ShelfHistoryComicEntry] entries without empty
/// or duplicate headers.
List<ShelfHistoryListEntry> groupHistoryItemsByDate(
  List<ShelfItem> sortedItems, {
  DateTime? now,
}) {
  if (sortedItems.isEmpty) {
    return const <ShelfHistoryListEntry>[];
  }
  final effectiveNow = (now ?? DateTime.now()).toLocal();
  final entries = <ShelfHistoryListEntry>[];
  String? currentLabel;
  var currentBucketItems = <ShelfItem>[];

  void flushBucket() {
    final label = currentLabel;
    if (label == null || currentBucketItems.isEmpty) {
      return;
    }
    entries.add(
      ShelfHistoryDateHeader(label: label, count: currentBucketItems.length),
    );
    for (final item in currentBucketItems) {
      entries.add(ShelfHistoryComicEntry(item));
    }
    currentBucketItems = <ShelfItem>[];
  }

  for (final item in sortedItems) {
    final label = formatHistoryDateBucket(item.viewedAtMs, now: effectiveNow);
    if (label != currentLabel) {
      flushBucket();
      currentLabel = label;
    }
    currentBucketItems.add(item);
  }
  flushBucket();
  return List<ShelfHistoryListEntry>.unmodifiable(entries);
}
