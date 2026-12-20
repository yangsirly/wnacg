import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;

import '../basic/entities.dart';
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

/// Exception thrown when resolving or validating an offline downloaded image.
class OfflineDownloadImageException implements Exception {
  final String message;
  final String? uri;
  final Object? cause;

  const OfflineDownloadImageException(
    this.message, {
    this.uri,
    this.cause,
  });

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
}) async {
  final target = _parseOfflineUri(rawUrl);
  final database = db;

  if (target.isCover) {
    return _resolveCoverImage(
      database: database,
      comicId: target.comicId,
      rawUrl: rawUrl,
      ignoreFormat: ignoreFormat,
    );
  }

  return _resolvePageImage(
    database: database,
    comicId: target.comicId,
    pageIndex: target.pageIndex!,
    rawUrl: rawUrl,
    ignoreFormat: ignoreFormat,
  );
}

Future<CacheImageResult> _resolveCoverImage({
  required Database database,
  required int comicId,
  required String rawUrl,
  required bool ignoreFormat,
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

  final dims = await _decodeDimensionsFromFile(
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
}) async {
  final downloadRows = await database.query(
    _downloadsTable,
    columns: const <String>['id', 'deleting'],
    where: 'id = ?',
    whereArgs: <Object?>[comicId],
    limit: 1,
  );
  if (downloadRows.isEmpty) {
    throw OfflineDownloadImageException(
      'Download comic $comicId was not found.',
      uri: rawUrl,
    );
  }
  if (_asInt(downloadRows.first['deleting']) != 0) {
    throw OfflineDownloadImageException(
      'Download comic $comicId is being deleted.',
      uri: rawUrl,
    );
  }

  final pageRows = await database.query(
    _downloadPagesTable,
    columns: const <String>['width', 'height', 'path', 'status'],
    where: 'comic_id = ? AND page_index = ?',
    whereArgs: <Object?>[comicId, pageIndex],
    limit: 1,
  );
  if (pageRows.isEmpty) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex was not found.',
      uri: rawUrl,
    );
  }

  final pageRow = pageRows.first;
  final pageStatus = _asInt(pageRow['status']);
  if (pageStatus != downloadStatusSuccess) {
    throw OfflineDownloadImageException(
      'Download page $comicId#$pageIndex is not completed (status=$pageStatus).',
      uri: rawUrl,
    );
  }

  final validatedFile = await _validateDownloadFile(
    rawPath: _asString(pageRow['path']),
    rawUrl: rawUrl,
    label: 'page $comicId#$pageIndex',
  );

  var width = _asInt(pageRow['width']);
  var height = _asInt(pageRow['height']);
  if (width <= 0 || height <= 0) {
    final dims = await _decodeDimensionsFromFile(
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

  final rootDir = dataDir;
  final rawDataDir = p.normalize(rootDir.absolute.path);
  final canonicalDataDir = p.normalize(await rootDir.resolveSymbolicLinks());
  final rawDownloadsDir = p.normalize(p.join(rawDataDir, downloadsDirName));
  final canonicalDownloadsDir = p.normalize(
    p.join(canonicalDataDir, downloadsDirName),
  );

  final downloadsDirType = await FileSystemEntity.type(
    canonicalDownloadsDir,
    followLinks: false,
  );
  if (downloadsDirType != FileSystemEntityType.directory) {
    throw OfflineDownloadImageException(
      'Downloads directory is missing or is not a real directory.',
      uri: rawUrl,
    );
  }

  final resolvedDownloadsDir = p.normalize(
    await Directory(canonicalDownloadsDir).resolveSymbolicLinks(),
  );
  if (!p.isWithin(canonicalDataDir, resolvedDownloadsDir)) {
    throw OfflineDownloadImageException(
      'Downloads directory resolves outside application storage.',
      uri: rawUrl,
    );
  }

  final isAbsolute = p.isAbsolute(trimmed);
  final candidatePath = isAbsolute
      ? p.normalize(trimmed)
      : p.normalize(p.join(canonicalDataDir, trimmed));

  final passesPreCheck = isAbsolute
      ? (p.isWithin(resolvedDownloadsDir, candidatePath) ||
          p.isWithin(rawDownloadsDir, candidatePath))
      : p.isWithin(resolvedDownloadsDir, candidatePath);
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

  if (!p.isWithin(resolvedDownloadsDir, canonicalFilePath)) {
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

Future<({int width, int height})> _decodeDimensionsFromFile(
  File file, {
  required bool ignoreFormat,
  required String rawUrl,
}) async {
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
