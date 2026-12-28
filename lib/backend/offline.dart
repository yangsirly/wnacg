import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;

import '../basic/entities.dart';
import 'download_storage.dart'
    show
        approvedDownloadsDirPaths,
        isDownloadPathOnUnavailableVolume,
        registerDownloadStorageRootChangeListener;
import 'downloads.dart' show downloadStatusSuccess, downloadsDirName;
import 'storage.dart';

/// Private URI scheme used exclusively for locally downloaded comic assets.
const String offlineDownloadScheme = 'wnacg-download';

const String _downloadsTable = 'downloads';
const String _downloadPagesTable = 'download_pages';

final RegExp _coverUriPattern = RegExp(
  r'^wnacg-download://cover/(0|[1-9][0-9]*)$',
);
final RegExp _pageUriPattern = RegExp(
  r'^wnacg-download://page/(0|[1-9][0-9]*)/(0|[1-9][0-9]*)$',
);
final RegExp _controlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _pathSplitPattern = RegExp(r'[/\\]');

const int _headerProbeInitialBytes = 4096;
const int _headerProbeMaxBytes = 64 * 1024;

class _ValidatedDownloadsRootEntry {
  final String rawDownloadsDir;
  final String resolvedDownloadsDir;

  const _ValidatedDownloadsRootEntry({
    required this.rawDownloadsDir,
    required this.resolvedDownloadsDir,
  });
}

class _ValidatedDownloadsRoot {
  final String activeDataDirPath;
  final String canonicalDataDir;
  final String rawDownloadsDir;
  final String resolvedDownloadsDir;
  final List<_ValidatedDownloadsRootEntry> approvedRoots;

  const _ValidatedDownloadsRoot({
    required this.activeDataDirPath,
    required this.canonicalDataDir,
    required this.rawDownloadsDir,
    required this.resolvedDownloadsDir,
    required this.approvedRoots,
  });
}

_ValidatedDownloadsRoot? _cachedDownloadsRoot;
bool _rootChangeListenerRegistered = false;

/// Clears the cached validated downloads root directory.
///
/// Called when storage is closed or switched to a different root directory.
void clearOfflineDownloadsRootCache() {
  _cachedDownloadsRoot = null;
}

int _debugOfflineRootValidationCount = 0;
int _debugOfflineFullDecodeCount = 0;
int _debugOfflineHeaderProbeHitCount = 0;
int _debugOfflinePageQueryCount = 0;

@visibleForTesting
int get debugOfflineRootValidationCount => _debugOfflineRootValidationCount;

@visibleForTesting
int get debugOfflineFullDecodeCount => _debugOfflineFullDecodeCount;

@visibleForTesting
int get debugOfflineHeaderProbeHitCount => _debugOfflineHeaderProbeHitCount;

@visibleForTesting
int get debugOfflinePageQueryCount => _debugOfflinePageQueryCount;

@visibleForTesting
void resetOfflineResolverDebugStats() {
  _debugOfflineRootValidationCount = 0;
  _debugOfflineFullDecodeCount = 0;
  _debugOfflineHeaderProbeHitCount = 0;
  _debugOfflinePageQueryCount = 0;
}

/// Exception thrown when resolving or validating an offline downloaded image.
class OfflineDownloadImageException implements Exception {
  final String message;
  final String? uri;
  final Object? cause;

  const OfflineDownloadImageException(this.message, {this.uri, this.cause});

  @override
  String toString() {
    final buffer = StringBuffer('OfflineDownloadImageException: $message');
    if (uri != null) {
      buffer.write(' (uri: $uri)');
    }
    if (cause != null) {
      buffer.write(' [cause: $cause]');
    }
    return buffer.toString();
  }
}

/// Builds the private offline URI for a downloaded comic's local cover.
String buildOfflineDownloadCoverUri(int comicId) {
  if (comicId < 0) {
    throw ArgumentError.value(comicId, 'comicId', 'must be non-negative');
  }
  return '$offlineDownloadScheme://cover/$comicId';
}

/// Builds the private offline URI for a downloaded comic page using its actual
/// SQLite `download_pages.page_index`.
String buildOfflineDownloadPageUri(int comicId, int pageIndex) {
  if (comicId < 0) {
    throw ArgumentError.value(comicId, 'comicId', 'must be non-negative');
  }
  if (pageIndex < 0) {
    throw ArgumentError.value(pageIndex, 'pageIndex', 'must be non-negative');
  }
  return '$offlineDownloadScheme://page/$comicId/$pageIndex';
}

/// Returns `true` if [url] uses the private `wnacg-download:` scheme.
///
/// Any matching string (even malformed) is dispatched strictly to the local
/// offline resolver and must never fall back to remote network fetching.
bool isOfflineDownloadImageUri(String url) {
  final trimmed = url.trimLeft();
  const prefix = '$offlineDownloadScheme:';
  if (trimmed.length < prefix.length) {
    return false;
  }
  return trimmed.substring(0, prefix.length).toLowerCase() == prefix;
}

/// Parses a private `wnacg-download://page/<comicId>/<pageIndex>` URI.
///
/// Returns `null` for cover URIs, remote URLs, or malformed offline URIs.
({int comicId, int pageIndex})? tryParseOfflineDownloadPageUri(String rawUrl) {
  if (rawUrl.isEmpty || _controlCharsPattern.hasMatch(rawUrl)) {
    return null;
  }
  final pageMatch = _pageUriPattern.firstMatch(rawUrl);
  if (pageMatch == null) {
    return null;
  }
  final comicId = int.tryParse(pageMatch.group(1)!);
  final pageIndex = int.tryParse(pageMatch.group(2)!);
  if (comicId == null || comicId < 0 || pageIndex == null || pageIndex < 0) {
    return null;
  }
  return (comicId: comicId, pageIndex: pageIndex);
}

/// Immutable database metadata for a single downloaded comic page row.
class OfflineDownloadPageRecord {
  final int pageIndex;
  final String path;
  final int status;
  final int width;
  final int height;

  const OfflineDownloadPageRecord({
    required this.pageIndex,
    required this.path,
    required this.status,
    required this.width,
    required this.height,
  });
}

/// Immutable single-query snapshot of a downloaded comic's `deleting` flag and
/// all `download_pages` rows indexed by `page_index`.
class OfflineDownloadComicPageIndex {
  final int comicId;
  final bool found;
  final bool deleting;
  final Map<int, OfflineDownloadPageRecord> pagesByIndex;

  OfflineDownloadComicPageIndex({
    required this.comicId,
    required this.found,
    required this.deleting,
    required Map<int, OfflineDownloadPageRecord> pagesByIndex,
  }) : pagesByIndex = Map<int, OfflineDownloadPageRecord>.unmodifiable(
         pagesByIndex,
       );
}

/// Loads a comic's `deleting` flag and all `download_pages` metadata in one
/// SQLite query ordered by `page_index`, without performing disk I/O.
Future<OfflineDownloadComicPageIndex> loadOfflineDownloadPageIndex(
  int comicId, {
  @visibleForTesting Database? databaseOverride,
}) async {
  if (comicId < 0) {
    throw OfflineDownloadImageException('Invalid comic ID: $comicId.');
  }

  final database = databaseOverride ?? db;
  _debugOfflinePageQueryCount += 1;
  final rows = await database.rawQuery(
    '''
    SELECT
      d.id AS comic_id,
      d.deleting AS deleting,
      p.page_index AS page_index,
      p.width AS width,
      p.height AS height,
      p.path AS path,
      p.status AS status
    FROM $_downloadsTable d
    LEFT JOIN $_downloadPagesTable p
      ON p.comic_id = d.id
    WHERE d.id = ?
    ORDER BY p.page_index ASC
    ''',
    <Object?>[comicId],
  );
  if (rows.isEmpty) {
    return OfflineDownloadComicPageIndex(
      comicId: comicId,
      found: false,
      deleting: false,
      pagesByIndex: const <int, OfflineDownloadPageRecord>{},
    );
  }

  final deleting = _asInt(rows.first['deleting']) != 0;
  final pagesByIndex = <int, OfflineDownloadPageRecord>{};
  for (final row in rows) {
    if (row['page_index'] == null) {
      continue;
    }
    final pageIndex = _asInt(row['page_index']);
    pagesByIndex[pageIndex] = OfflineDownloadPageRecord(
      pageIndex: pageIndex,
      path: _asString(row['path']),
      status: _asInt(row['status']),
      width: _asInt(row['width']),
      height: _asInt(row['height']),
    );
  }

  return OfflineDownloadComicPageIndex(
    comicId: comicId,
    found: true,
    deleting: deleting,
    pagesByIndex: pagesByIndex,
  );
}

/// Resolves a private `wnacg-download://page/<comicId>/<pageIndex>` URI using a
/// preloaded [OfflineDownloadComicPageIndex] while lazily enforcing all file
/// security checks in [_validateDownloadFile].
Future<CacheImageResult> resolveOfflineDownloadPageFromIndex({
  required OfflineDownloadComicPageIndex index,
  required String rawUrl,
  bool ignoreFormat = false,
  bool decodeDimensions = true,
}) async {
  final target = _parseOfflineUri(rawUrl);
  if (target.isCover || target.comicId != index.comicId) {
    throw OfflineDownloadImageException(
      'Offline download URI does not match preloaded comic ${index.comicId}.',
      uri: rawUrl,
    );
  }
  final comicId = target.comicId;
  final pageIndex = target.pageIndex!;

  if (!index.found) {
    throw OfflineDownloadImageException(
      'Download comic $comicId was not found.',
      uri: rawUrl,
    );
  }
  if (index.deleting) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is being deleted.',
      uri: rawUrl,
    );
  }

  final record = index.pagesByIndex[pageIndex];
  if (record == null) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex was not found.',
      uri: rawUrl,
    );
  }
  if (record.status != downloadStatusSuccess) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex is not completed '
      '(status=${record.status}).',
      uri: rawUrl,
    );
  }

  final validatedFile = await _validateDownloadFile(
    rawPath: record.path,
    rawUrl: rawUrl,
    label: 'page $comicId#$pageIndex',
  );

  var width = record.width;
  var height = record.height;
  if (decodeDimensions && (width <= 0 || height <= 0)) {
    final dims = await _resolveDimensionsFromFile(
      validatedFile,
      ignoreFormat: ignoreFormat,
      rawUrl: rawUrl,
    );
    width = dims.width;
    height = dims.height;
  }

  return CacheImageResult(
    localPath: validatedFile.path,
    width: width,
    height: height,
  );
}

/// Loads the offline reading page list for a completed comic download [comicId]
/// directly from SQLite `downloads` and `download_pages` tables, preserving
/// actual `page_index` values in ascending order.
///
/// Rejects missing, deleting, or incomplete downloads explicitly.
Future<ComicPagesResult> loadOfflineDownloadPages(int comicId) async {
  if (comicId < 0) {
    throw OfflineDownloadImageException('Invalid comic ID: $comicId.');
  }

  final database = db;
  final downloadRows = await database.query(
    _downloadsTable,
    columns: const <String>[
      'id',
      'status',
      'fetch_page',
      'page_count',
      'page_down',
      'deleting',
    ],
    where: 'id = ?',
    whereArgs: <Object?>[comicId],
    limit: 1,
  );
  if (downloadRows.isEmpty) {
    throw OfflineDownloadImageException(
      'Download comic $comicId was not found.',
    );
  }

  final row = downloadRows.first;
  final deleting = _asInt(row['deleting']) != 0;
  final status = _asInt(row['status']);
  final fetchPage = _asInt(row['fetch_page']) != 0;
  final pageCount = _asInt(row['page_count']);
  final pageDown = _asInt(row['page_down']);

  if (deleting) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is being deleted.',
    );
  }
  if (!fetchPage || pageCount <= 0) {
    throw OfflineDownloadImageException(
      'Download comic $comicId has no available pages (page_count=$pageCount).',
    );
  }
  if (status != downloadStatusSuccess || pageDown < pageCount) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is incomplete '
      '(status=$status, progress=$pageDown/$pageCount).',
    );
  }

  final pageRows = await database.query(
    _downloadPagesTable,
    columns: const <String>['page_index', 'caption', 'path', 'status'],
    where: 'comic_id = ?',
    whereArgs: <Object?>[comicId],
    orderBy: 'page_index ASC',
  );

  if (pageRows.isEmpty || pageRows.length != pageCount) {
    throw OfflineDownloadImageException(
      'Download comic $comicId page records are incomplete '
      '(${pageRows.length}/$pageCount).',
    );
  }

  final pages = <ComicPage>[];
  for (final pageRow in pageRows) {
    final pageIndex = _asInt(pageRow['page_index']);
    final pageStatus = _asInt(pageRow['status']);
    final pagePath = _asString(pageRow['path']).trim();
    if (pageIndex < 0) {
      throw OfflineDownloadImageException(
        'Download comic $comicId contains an invalid page_index ($pageIndex).',
      );
    }
    if (pageStatus != downloadStatusSuccess) {
      throw OfflineDownloadImageException(
        'Download comic $comicId page $pageIndex is not completed '
        '(status=$pageStatus).',
      );
    }
    if (pagePath.isEmpty) {
      throw OfflineDownloadImageException(
        'Download comic $comicId page $pageIndex has an empty local path.',
      );
    }
    pages.add(
      ComicPage(
        caption: _asString(pageRow['caption']),
        url: buildOfflineDownloadPageUri(comicId, pageIndex),
      ),
    );
  }

  return ComicPagesResult(pages: List<ComicPage>.unmodifiable(pages));
}

/// Resolves a private `wnacg-download://` URI to a validated local file inside
/// `[dataDir]/downloads`.
///
/// Only database-recorded downloaded covers (`cover_download = 1`) and
/// completed pages (`download_pages.status = 1`) belonging to non-deleting
/// comics are permitted. Arbitrary paths, traversal segments, symlinks, files
/// outside `downloads`, and missing or empty files are rejected explicitly
/// without any network fallback.
Future<CacheImageResult> resolveOfflineDownloadImage(
  String rawUrl, {
  bool ignoreFormat = false,
  bool decodeDimensions = true,
  @visibleForTesting Database? databaseOverride,
}) async {
  final target = _parseOfflineUri(rawUrl);
  final database = databaseOverride ?? db;

  if (target.isCover) {
    return _resolveCoverImage(
      database: database,
      comicId: target.comicId,
      rawUrl: rawUrl,
      ignoreFormat: ignoreFormat,
      decodeDimensions: decodeDimensions,
    );
  }

  return _resolvePageImage(
    database: database,
    comicId: target.comicId,
    pageIndex: target.pageIndex!,
    rawUrl: rawUrl,
    ignoreFormat: ignoreFormat,
    decodeDimensions: decodeDimensions,
  );
}

Future<CacheImageResult> _resolveCoverImage({
  required Database database,
  required int comicId,
  required String rawUrl,
  required bool ignoreFormat,
  required bool decodeDimensions,
}) async {
  final rows = await database.query(
    _downloadsTable,
    columns: const <String>['id', 'cover_download', 'cover_path', 'deleting'],
    where: 'id = ?',
    whereArgs: <Object?>[comicId],
    limit: 1,
  );
  if (rows.isEmpty) {
    throw OfflineDownloadImageException(
      'Download comic $comicId was not found.',
      uri: rawUrl,
    );
  }

  final row = rows.first;
  final deleting = _asInt(row['deleting']) != 0;
  final coverDownload = _asInt(row['cover_download']) != 0;
  final coverPath = _asString(row['cover_path']);

  if (deleting) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is being deleted.',
      uri: rawUrl,
    );
  }
  if (!coverDownload) {
    throw OfflineDownloadImageException(
      'Download cover for comic $comicId is not completed.',
      uri: rawUrl,
    );
  }

  final validatedFile = await _validateDownloadFile(
    rawPath: coverPath,
    rawUrl: rawUrl,
    label: 'cover for comic $comicId',
  );

  if (!decodeDimensions) {
    return CacheImageResult(localPath: validatedFile.path, width: 0, height: 0);
  }

  final dims = await _resolveDimensionsFromFile(
    validatedFile,
    ignoreFormat: ignoreFormat,
    rawUrl: rawUrl,
  );

  return CacheImageResult(
    localPath: validatedFile.path,
    width: dims.width,
    height: dims.height,
  );
}

Future<CacheImageResult> _resolvePageImage({
  required Database database,
  required int comicId,
  required int pageIndex,
  required String rawUrl,
  required bool ignoreFormat,
  required bool decodeDimensions,
}) async {
  _debugOfflinePageQueryCount += 1;
  final rows = await database.rawQuery(
    '''
    SELECT
      d.id AS comic_id,
      d.deleting AS deleting,
      p.page_index AS page_index,
      p.width AS width,
      p.height AS height,
      p.path AS path,
      p.status AS status
    FROM $_downloadsTable d
    LEFT JOIN $_downloadPagesTable p
      ON p.comic_id = d.id AND p.page_index = ?
    WHERE d.id = ?
    LIMIT 1
    ''',
    <Object?>[pageIndex, comicId],
  );
  if (rows.isEmpty) {
    throw OfflineDownloadImageException(
      'Download comic $comicId was not found.',
      uri: rawUrl,
    );
  }

  final row = rows.first;
  if (_asInt(row['deleting']) != 0) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is being deleted.',
      uri: rawUrl,
    );
  }
  if (row['page_index'] == null) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex was not found.',
      uri: rawUrl,
    );
  }

  final pageStatus = _asInt(row['status']);
  if (pageStatus != downloadStatusSuccess) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex is not completed (status=$pageStatus).',
      uri: rawUrl,
    );
  }

  final validatedFile = await _validateDownloadFile(
    rawPath: _asString(row['path']),
    rawUrl: rawUrl,
    label: 'page $comicId#$pageIndex',
  );

  var width = _asInt(row['width']);
  var height = _asInt(row['height']);
  if (decodeDimensions && (width <= 0 || height <= 0)) {
    final dims = await _resolveDimensionsFromFile(
      validatedFile,
      ignoreFormat: ignoreFormat,
      rawUrl: rawUrl,
    );
    width = dims.width;
    height = dims.height;
  }

  return CacheImageResult(
    localPath: validatedFile.path,
    width: width,
    height: height,
  );
}

Future<_ValidatedDownloadsRoot> _getValidatedDownloadsRoot({
  required String rawUrl,
}) async {
  if (!_rootChangeListenerRegistered) {
    _rootChangeListenerRegistered = true;
    registerDownloadStorageRootChangeListener(clearOfflineDownloadsRootCache);
  }
  final rootDir = dataDir;
  final activeDataDirPath = rootDir.path;
  final cached = _cachedDownloadsRoot;
  if (cached != null && cached.activeDataDirPath == activeDataDirPath) {
    return cached;
  }

  _debugOfflineRootValidationCount += 1;

  final rawDataDir = p.normalize(rootDir.absolute.path);
  final canonicalDataDir = p.normalize(await rootDir.resolveSymbolicLinks());
  final rawDownloadsDir = p.normalize(p.join(rawDataDir, downloadsDirName));
  final canonicalDownloadsDir = p.normalize(
    p.join(canonicalDataDir, downloadsDirName),
  );

  final approvedRoots = <_ValidatedDownloadsRootEntry>[];
  String resolvedInternalDownloadsDir = canonicalDownloadsDir;

  final downloadsDirType = await FileSystemEntity.type(
    canonicalDownloadsDir,
    followLinks: false,
  );
  if (downloadsDirType == FileSystemEntityType.directory) {
    final resolved = p.normalize(
      await Directory(canonicalDownloadsDir).resolveSymbolicLinks(),
    );
    if (!p.isWithin(canonicalDataDir, resolved)) {
      throw OfflineDownloadImageException(
        'Downloads directory resolves outside application storage.',
        uri: rawUrl,
      );
    }
    resolvedInternalDownloadsDir = resolved;
    approvedRoots.add(
      _ValidatedDownloadsRootEntry(
        rawDownloadsDir: rawDownloadsDir,
        resolvedDownloadsDir: resolved,
      ),
    );
  }

  // Also include any mounted approved external app-specific download roots.
  for (final candidateDirPath in approvedDownloadsDirPaths(
    fallbackDataDirPath: activeDataDirPath,
  )) {
    final normCandidate = p.normalize(candidateDirPath);
    if (normCandidate == rawDownloadsDir ||
        normCandidate == canonicalDownloadsDir) {
      continue;
    }
    try {
      final parentRoot = Directory(p.dirname(normCandidate));
      if (!await parentRoot.exists()) {
        continue;
      }
      final canonicalParent = p.normalize(
        await parentRoot.resolveSymbolicLinks(),
      );
      final extDownloadsDir = p.normalize(
        p.join(canonicalParent, downloadsDirName),
      );
      final extType = await FileSystemEntity.type(
        extDownloadsDir,
        followLinks: false,
      );
      if (extType != FileSystemEntityType.directory) {
        continue;
      }
      final resolvedExt = p.normalize(
        await Directory(extDownloadsDir).resolveSymbolicLinks(),
      );
      if (!p.isWithin(canonicalParent, resolvedExt)) {
        continue;
      }
      approvedRoots.add(
        _ValidatedDownloadsRootEntry(
          rawDownloadsDir: normCandidate,
          resolvedDownloadsDir: resolvedExt,
        ),
      );
    } catch (_) {
      // Unmounted or inaccessible external volume; skip gracefully.
    }
  }

  if (approvedRoots.isEmpty) {
    throw OfflineDownloadImageException(
      'Downloads directory is missing or is not a real directory.',
      uri: rawUrl,
    );
  }

  final validated = _ValidatedDownloadsRoot(
    activeDataDirPath: activeDataDirPath,
    canonicalDataDir: canonicalDataDir,
    rawDownloadsDir: rawDownloadsDir,
    resolvedDownloadsDir: resolvedInternalDownloadsDir,
    approvedRoots: List<_ValidatedDownloadsRootEntry>.unmodifiable(
      approvedRoots,
    ),
  );
  try {
    if (dataDir.path == activeDataDirPath) {
      _cachedDownloadsRoot = validated;
    }
  } catch (_) {
    // Storage may have been closed while validating; do not cache stale root.
  }
  return validated;
}

Future<File> _validateDownloadFile({
  required String rawPath,
  required String rawUrl,
  required String label,
}) async {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty || _controlCharsPattern.hasMatch(trimmed)) {
    throw OfflineDownloadImageException(
      'Offline $label has an empty or invalid path.',
      uri: rawUrl,
    );
  }

  if (trimmed.split(_pathSplitPattern).any((segment) => segment == '..')) {
    throw OfflineDownloadImageException(
      'Offline $label path contains disallowed traversal segments.',
      uri: rawUrl,
    );
  }

  if (isDownloadPathOnUnavailableVolume(trimmed)) {
    throw OfflineDownloadImageException(
      'Offline $label storage volume is unavailable (SD card may be removed).',
      uri: rawUrl,
    );
  }

  final root = await _getValidatedDownloadsRoot(rawUrl: rawUrl);
  final canonicalDataDir = root.canonicalDataDir;
  final resolvedInternalDownloadsDir = root.resolvedDownloadsDir;

  final isAbsolute = p.isAbsolute(trimmed);
  final candidatePath = isAbsolute
      ? p.normalize(trimmed)
      : p.normalize(p.join(canonicalDataDir, trimmed));

  final passesPreCheck = isAbsolute
      ? root.approvedRoots.any(
          (entry) =>
              p.isWithin(entry.resolvedDownloadsDir, candidatePath) ||
              p.isWithin(entry.rawDownloadsDir, candidatePath),
        )
      : p.isWithin(resolvedInternalDownloadsDir, candidatePath);
  if (!passesPreCheck) {
    throw OfflineDownloadImageException(
      'Offline $label references a path outside the downloads directory.',
      uri: rawUrl,
    );
  }

  final entityType = await FileSystemEntity.type(
    candidatePath,
    followLinks: false,
  );
  if (entityType == FileSystemEntityType.notFound) {
    throw OfflineDownloadImageException(
      'Offline $label file is missing on disk.',
      uri: rawUrl,
    );
  }
  if (entityType != FileSystemEntityType.file) {
    throw OfflineDownloadImageException(
      'Offline $label path is not a regular file (type=$entityType).',
      uri: rawUrl,
    );
  }

  final String canonicalFilePath;
  try {
    canonicalFilePath = p.normalize(
      await File(candidatePath).resolveSymbolicLinks(),
    );
  } on FileSystemException catch (e) {
    throw OfflineDownloadImageException(
      'Offline $label file path could not be resolved.',
      uri: rawUrl,
      cause: e,
    );
  }

  final withinApprovedRoot = root.approvedRoots.any(
    (entry) => p.isWithin(entry.resolvedDownloadsDir, canonicalFilePath),
  );
  if (!withinApprovedRoot) {
    throw OfflineDownloadImageException(
      'Offline $label resolves outside the downloads directory.',
      uri: rawUrl,
    );
  }

  final file = File(canonicalFilePath);
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
    throw OfflineDownloadImageException(
      'Offline $label file is empty or unreadable.',
      uri: rawUrl,
    );
  }

  return file;
}

Future<({int width, int height})> _resolveDimensionsFromFile(
  File file, {
  required bool ignoreFormat,
  required String rawUrl,
}) async {
  final probed = await _probeDimensionsFromFileHeader(file);
  if (probed != null) {
    _debugOfflineHeaderProbeHitCount += 1;
    return probed;
  }
  return _decodeDimensionsFromFile(
    file,
    ignoreFormat: ignoreFormat,
    rawUrl: rawUrl,
  );
}

Future<({int width, int height})?> _probeDimensionsFromFileHeader(
  File file,
) async {
  RandomAccessFile? raf;
  try {
    raf = await file.open();
    final initial = await raf.read(_headerProbeInitialBytes);
    if (initial.isEmpty) {
      return null;
    }
    final quick = _parseImageHeaderDimensions(initial);
    if (quick != null) {
      return quick;
    }
    // Only JPEG files with large APP/EXIF/ICC segments may need more than 4 KiB
    // to reach the SOF frame header.
    if (initial.length == _headerProbeInitialBytes &&
        initial.length >= 2 &&
        initial[0] == 0xFF &&
        initial[1] == 0xD8) {
      final remaining = _headerProbeMaxBytes - initial.length;
      final extra = await raf.read(remaining);
      if (extra.isNotEmpty) {
        final combined = Uint8List(initial.length + extra.length);
        combined.setRange(0, initial.length, initial);
        combined.setRange(initial.length, combined.length, extra);
        return _parseImageHeaderDimensions(combined);
      }
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    try {
      await raf?.close();
    } catch (_) {
      // Ignore close failures on probe handle.
    }
  }
}

({int width, int height})? _parseImageHeaderDimensions(Uint8List bytes) {
  return _parsePngDimensions(bytes) ??
      _parseGifDimensions(bytes) ??
      _parseWebpDimensions(bytes) ??
      _parseJpegDimensions(bytes);
}

({int width, int height})? _parsePngDimensions(Uint8List bytes) {
  if (bytes.length < 24) {
    return null;
  }
  if (bytes[0] != 0x89 ||
      bytes[1] != 0x50 ||
      bytes[2] != 0x4E ||
      bytes[3] != 0x47 ||
      bytes[4] != 0x0D ||
      bytes[5] != 0x0A ||
      bytes[6] != 0x1A ||
      bytes[7] != 0x0A) {
    return null;
  }
  if (bytes[12] != 0x49 ||
      bytes[13] != 0x48 ||
      bytes[14] != 0x44 ||
      bytes[15] != 0x52) {
    return null;
  }
  final width =
      (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
  final height =
      (bytes[20] << 24) | (bytes[21] << 16) | (bytes[22] << 8) | bytes[23];
  if (width <= 0 || height <= 0) {
    return null;
  }
  return (width: width, height: height);
}

({int width, int height})? _parseGifDimensions(Uint8List bytes) {
  if (bytes.length < 10) {
    return null;
  }
  if (bytes[0] != 0x47 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x46 ||
      bytes[3] != 0x38 ||
      (bytes[4] != 0x37 && bytes[4] != 0x39) ||
      bytes[5] != 0x61) {
    return null;
  }
  final width = bytes[6] | (bytes[7] << 8);
  final height = bytes[8] | (bytes[9] << 8);
  if (width <= 0 || height <= 0) {
    return null;
  }
  return (width: width, height: height);
}

({int width, int height})? _parseWebpDimensions(Uint8List bytes) {
  if (bytes.length < 25) {
    return null;
  }
  if (bytes[0] != 0x52 ||
      bytes[1] != 0x49 ||
      bytes[2] != 0x46 ||
      bytes[3] != 0x46 ||
      bytes[8] != 0x57 ||
      bytes[9] != 0x45 ||
      bytes[10] != 0x42 ||
      bytes[11] != 0x50) {
    return null;
  }
  // VP8  (lossy)
  if (bytes[12] == 0x56 &&
      bytes[13] == 0x50 &&
      bytes[14] == 0x38 &&
      bytes[15] == 0x20) {
    if (bytes.length < 30 ||
        bytes[23] != 0x9D ||
        bytes[24] != 0x01 ||
        bytes[25] != 0x2A) {
      return null;
    }
    final width = (bytes[26] | (bytes[27] << 8)) & 0x3FFF;
    final height = (bytes[28] | (bytes[29] << 8)) & 0x3FFF;
    if (width <= 0 || height <= 0) {
      return null;
    }
    return (width: width, height: height);
  }
  // VP8L (lossless)
  if (bytes[12] == 0x56 &&
      bytes[13] == 0x50 &&
      bytes[14] == 0x38 &&
      bytes[15] == 0x4C) {
    if (bytes[20] != 0x2F) {
      return null;
    }
    final bits =
        bytes[21] | (bytes[22] << 8) | (bytes[23] << 16) | (bytes[24] << 24);
    final width = (bits & 0x3FFF) + 1;
    final height = ((bits >> 14) & 0x3FFF) + 1;
    if (width <= 0 || height <= 0) {
      return null;
    }
    return (width: width, height: height);
  }
  // VP8X (extended)
  if (bytes[12] == 0x56 &&
      bytes[13] == 0x50 &&
      bytes[14] == 0x38 &&
      bytes[15] == 0x58) {
    if (bytes.length < 30) {
      return null;
    }
    final width = (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16)) + 1;
    final height = (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16)) + 1;
    if (width <= 0 || height <= 0) {
      return null;
    }
    return (width: width, height: height);
  }
  return null;
}

({int width, int height})? _parseJpegDimensions(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
    return null;
  }
  var offset = 2;
  while (offset < bytes.length) {
    if (bytes[offset] != 0xFF) {
      return null;
    }
    while (offset < bytes.length && bytes[offset] == 0xFF) {
      offset += 1;
    }
    if (offset >= bytes.length) {
      return null;
    }
    final marker = bytes[offset];
    offset += 1;
    // EOI or SOS (entropy-coded image data follows).
    if (marker == 0xD9 || marker == 0xDA) {
      return null;
    }
    // Standalone markers without a length payload.
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
      continue;
    }
    if (offset + 2 > bytes.length) {
      return null;
    }
    final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
    if (segmentLength < 2) {
      return null;
    }
    final isSof =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (isSof) {
      if (offset + 7 > bytes.length) {
        return null;
      }
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      if (width <= 0 || height <= 0) {
        return null;
      }
      return (width: width, height: height);
    }
    offset += segmentLength;
  }
  return null;
}

Future<({int width, int height})> _decodeDimensionsFromFile(
  File file, {
  required bool ignoreFormat,
  required String rawUrl,
}) async {
  _debugOfflineFullDecodeCount += 1;
  final Uint8List bytes;
  try {
    bytes = await file.readAsBytes();
  } on FileSystemException catch (e) {
    throw OfflineDownloadImageException(
      'Failed to read offline image file.',
      uri: rawUrl,
      cause: e,
    );
  }

  if (bytes.isEmpty) {
    throw OfflineDownloadImageException(
      'Offline image file is empty.',
      uri: rawUrl,
    );
  }

  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) {
      throw OfflineDownloadImageException(
        'Decoded offline image has invalid dimensions ${width}x$height.',
        uri: rawUrl,
      );
    }
    return (width: width, height: height);
  } catch (e) {
    if (ignoreFormat) {
      return (width: 0, height: 0);
    }
    if (e is OfflineDownloadImageException) {
      rethrow;
    }
    throw OfflineDownloadImageException(
      'Failed to decode offline image format or dimensions.',
      uri: rawUrl,
      cause: e,
    );
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}

_OfflineTarget _parseOfflineUri(String rawUrl) {
  if (rawUrl.isEmpty || _controlCharsPattern.hasMatch(rawUrl)) {
    throw OfflineDownloadImageException(
      'Offline download image URI is empty or contains forbidden characters.',
      uri: rawUrl,
    );
  }

  final coverMatch = _coverUriPattern.firstMatch(rawUrl);
  if (coverMatch != null) {
    final comicId = int.tryParse(coverMatch.group(1)!);
    if (comicId == null || comicId < 0) {
      throw OfflineDownloadImageException(
        'Offline download cover URI has an invalid comic ID.',
        uri: rawUrl,
      );
    }
    return _OfflineTarget.cover(comicId);
  }

  final pageMatch = _pageUriPattern.firstMatch(rawUrl);
  if (pageMatch != null) {
    final comicId = int.tryParse(pageMatch.group(1)!);
    final pageIndex = int.tryParse(pageMatch.group(2)!);
    if (comicId == null || comicId < 0 || pageIndex == null || pageIndex < 0) {
      throw OfflineDownloadImageException(
        'Offline download page URI has an invalid comic ID or page index.',
        uri: rawUrl,
      );
    }
    return _OfflineTarget.page(comicId, pageIndex);
  }

  throw OfflineDownloadImageException(
    'Invalid offline download image URI format.',
    uri: rawUrl,
  );
}

class _OfflineTarget {
  final int comicId;
  final int? pageIndex;

  const _OfflineTarget.cover(this.comicId) : pageIndex = null;

  const _OfflineTarget.page(this.comicId, int this.pageIndex);

  bool get isCover => pageIndex == null;
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

String _asString(Object? value) => value is String ? value : '';
