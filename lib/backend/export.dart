import 'dart:async';
import 'dart:convert' show ascii, jsonDecode, jsonEncode, utf8;
import 'dart:io';
import 'dart:isolate'
    show Isolate, ReceivePort, SendPort, TransferableTypedData;
import 'dart:math' show Random, max, min, sqrt;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;

import 'export_path_policy.dart' show isAndroidSafTreeUri;
import 'saf_export.dart' show safExportBridge;
import 'storage.dart';

/// Export format constants matching `ExportingScreen` and `GOAL.md`.
const int exportTypeZip = 1;
const int exportTypeCbz = 2;
const int exportTypePdf = 3;

const String _downloadsTable = 'downloads';
const String _downloadPagesTable = 'download_pages';
const String _exportTempLedgerKey = 'export_active_temp_files_v1';
const String _exportLockDirName = '.export_locks';
const String _exportStagingDirName = '.export_staging';

const int _downloadStatusComplete = 1;
const int _maxBaseNameRunes = 100;
const int _maxFileNameUtf8Bytes = 255;
const int _maxConflictAttempts = 10000;
const int _maxTempLedgerEntries = 64;
const double _maxPdfPagePoints = 14400.0;
const int _maxPdfDecodedDimension = 8192;
const int _maxPdfDecodedPixels = 8 * 1024 * 1024;
const int _defaultExportPreflightSqlChunkSize = 500;
const int _exportPreflightValidationConcurrency = 16;

/// Overrides the SQLite `IN (...)` chunk size during export preflight.
/// Exposed for regression tests covering multi-chunk batches.
@visibleForTesting
int exportPreflightChunkSizeForTest = _defaultExportPreflightSqlChunkSize;

/// Counts SQLite queries executed by `_loadValidatedComics` since the last
/// reset. Exposed for regression tests and preflight benchmarks.
@visibleForTesting
int debugExportPreflightQueryCountForTest = 0;

/// Resets [debugExportPreflightQueryCountForTest] to zero for tests.
@visibleForTesting
void resetDebugExportPreflightQueryCountForTest() {
  debugExportPreflightQueryCountForTest = 0;
}

final RegExp _exportTempFileNamePattern = RegExp(
  r'^\.wnacg_export_\d+_\d+_\d+_[0-9a-f]{16}\.tmp$',
);
final RegExp _exportLockFileNamePattern = RegExp(
  r'^export_run_\d+_\d+_\d+_[0-9a-f]{16}\.lock$',
);

const Set<String> _windowsReservedNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

int _tempFileSequence = 0;
int _exportRunSequence = 0;
int _safTransferSequence = 0;
final Random _nonceRandom = _createNonceRandom();
final Set<String> _activeRunIds = <String>{};
final Set<String> _activeTempFilePaths = <String>{};
Future<void>? _ledgerLock;

Random _createNonceRandom() {
  try {
    return Random.secure();
  } catch (_) {
    return Random();
  }
}

String _nextHexNonce() {
  final buffer = StringBuffer();
  for (var i = 0; i < 4; i++) {
    buffer.write(
      _nonceRandom.nextInt(0x10000).toRadixString(16).padLeft(4, '0'),
    );
  }
  return buffer.toString();
}

/// Exception thrown when an export operation cannot be completed safely.
class ExportException implements Exception {
  final String message;
  final Object? cause;

  const ExportException(this.message, [this.cause]);

  @override
  String toString() => cause == null
      ? 'ExportException: $message'
      : 'ExportException: $message ($cause)';
}

/// Exception thrown when an export operation is cooperatively cancelled.
class ExportCancelledException implements Exception {
  final String message;

  /// Number of comics already committed to the destination directory before
  /// cancellation took effect. Committed comics are preserved intact.
  final int completedCount;

  /// Whether one or more unfinished temporary files could not be removed
  /// immediately and remain tracked (with the session lock preserved) for
  /// automatic cleanup on a subsequent run.
  final bool hasPendingTempCleanup;

  const ExportCancelledException([
    this.message = 'Export cancelled.',
    this.completedCount = 0,
    this.hasPendingTempCleanup = false,
  ]);

  @override
  String toString() => completedCount > 0
      ? 'ExportCancelledException: $message (completed: $completedCount)'
      : 'ExportCancelledException: $message';
}

/// Lightweight cooperative cancellation token for [exportToDir].
class ExportCancelToken {
  bool _isCancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  /// Whether cancellation has been requested.
  bool get isCancelled => _isCancelled;

  /// Requests cancellation of any in-progress export using this token.
  /// Idempotent and safe to call multiple times.
  void cancel() {
    if (_isCancelled) {
      return;
    }
    _isCancelled = true;
    if (_listeners.isEmpty) {
      return;
    }
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  /// Throws [ExportCancelledException] if cancellation has been requested.
  void throwIfCancelled({int completedCount = 0}) {
    if (_isCancelled) {
      throw ExportCancelledException('Export cancelled.', completedCount);
    }
  }

  void _addCancelListener(void Function() listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void _removeCancelListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Lightweight snapshot of export progress reported per page and per comic.
class ExportProgress {
  final int completedComics;
  final int totalComics;
  final int currentComicId;
  final String currentComicTitle;
  final int currentPage;
  final int totalPages;

  const ExportProgress({
    required this.completedComics,
    required this.totalComics,
    required this.currentComicId,
    required this.currentComicTitle,
    required this.currentPage,
    required this.totalPages,
  });
}

typedef ExportProgressCallback = void Function(ExportProgress progress);

/// Exports one or more completed comic downloads to [folder].
///
/// [exportType] selects the output container format:
/// - `1`: `*.jpegs.zip`
/// - `2`: `*.cbz`
/// - `3`: `*.pdf`
///
/// All requested comics are validated before any output file is written:
/// incomplete downloads, deleting entries, missing page files, and any file
/// paths escaping [dataDir] are rejected. Pages are processed sequentially in
/// ascending `page_index` order into temporary files that are cleaned up on
/// cancellation or failure and atomically renamed to conflict-free target
/// filenames on success. Already-committed comics are preserved if a later
/// comic is cancelled or fails.
///
/// When [cancelToken] is provided, cancellation is checked before each comic
/// and each page (yielding briefly to the event loop between pages so UI
/// cancellation gestures remain responsive).
Future<void> exportToDir({
  required String folder,
  required List<int> comicIds,
  required int exportType,
  ExportCancelToken? cancelToken,
  ExportProgressCallback? onProgress,
}) async {
  final extension = _extensionForType(exportType);

  if (comicIds.isEmpty) {
    throw ArgumentError.value(
      comicIds,
      'comicIds',
      'At least one comic ID is required for export.',
    );
  }

  final trimmedFolder = folder.trim();
  if (trimmedFolder.isEmpty || trimmedFolder.contains('\u0000')) {
    throw ArgumentError.value(
      folder,
      'folder',
      'Export folder path must be a non-empty valid path.',
    );
  }

  await _checkCancelled(cancelToken);

  // Ensure storage is initialized and resolve canonical data root before
  // touching the output directory.
  final database = db;
  final rawDataDir = p.normalize(dataDir.absolute.path);
  final canonicalDataDir = p.normalize(await dataDir.resolveSymbolicLinks());

  final uniqueIds = <int>{...comicIds}.toList(growable: false);
  final comics = await _loadValidatedComics(
    database: database,
    rawDataDir: rawDataDir,
    canonicalDataDir: canonicalDataDir,
    comicIds: uniqueIds,
    cancelToken: cancelToken,
  );

  await _checkCancelled(cancelToken);
  final isSafDestination = isAndroidSafTreeUri(trimmedFolder);
  String? safBatchSessionId;
  _ExportSessionLock? session;

  try {
    final Directory outDir;
    if (isSafDestination) {
      safBatchSessionId = await _beginSafBatchExport(trimmedFolder);
      await _checkCancelled(cancelToken);
      outDir = await _prepareOutputDirectory(
        p.join(canonicalDataDir, _exportStagingDirName),
      );
    } else {
      outDir = await _prepareOutputDirectory(trimmedFolder);
    }

    // On-demand cleanup of provably app-owned, OS-lock-verified inactive temp
    // files left behind by an earlier force-killed export session.
    await cleanupOrphanExportTempFiles(canonicalDataDir: canonicalDataDir);
    await _checkCancelled(cancelToken);

    final activeSession = await _ExportSessionLock.acquire(canonicalDataDir);
    session = activeSession;
    var completedCount = 0;

    for (final comic in comics) {
      await _checkCancelled(cancelToken, completedCount: completedCount);

      final baseName = _sanitizeFileBaseName(
        comic.title,
        comic.id,
        extension: extension,
      );
      final trackedTemp = await _createTrackedTempExportFile(
        outDir: outDir,
        comicId: comic.id,
        session: activeSession,
      );
      var committed = false;

      try {
        await _checkCancelled(cancelToken, completedCount: completedCount);
        if (exportType == exportTypeZip || exportType == exportTypeCbz) {
          final comicInfoXml = exportType == exportTypeCbz
              ? buildComicInfoXml(
                  comicId: comic.id,
                  title: comic.title,
                  description: comic.description,
                  labels: comic.labels,
                  tags: comic.tags,
                  pageCount: comic.pages.length,
                  host: comic.host,
                )
              : null;
          await _writeZipArchive(
            tempFile: trackedTemp.file,
            outDir: outDir,
            comic: comic,
            session: activeSession,
            completedComics: completedCount,
            totalComics: comics.length,
            comicInfoXml: comicInfoXml,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
        } else {
          await _writeStreamingPdf(
            tempFile: trackedTemp.file,
            comic: comic,
            completedComics: completedCount,
            totalComics: comics.length,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
        }

        await _checkCancelled(cancelToken, completedCount: completedCount);

        if (isSafDestination) {
          await _commitTempFileToSafTree(
            tempFile: trackedTemp.file,
            treeUri: trimmedFolder,
            baseName: baseName,
            extension: extension,
            exportType: exportType,
            completedCount: completedCount,
            cancelToken: cancelToken,
            sessionId: safBatchSessionId,
          );
        } else {
          await _commitTempFileToUniqueTarget(
            tempFile: trackedTemp.file,
            outDir: outDir,
            baseName: baseName,
            extension: extension,
          );
        }
        committed = true;
        completedCount++;
      } finally {
        final bool removeLedgerEntry;
        if (isSafDestination || !committed) {
          removeLedgerEntry = await _tryDeleteFile(trackedTemp.file);
        } else {
          removeLedgerEntry = true;
        }
        await _releaseTrackedTempFile(
          trackedTemp,
          session: activeSession,
          removeFromLedger: removeLedgerEntry,
        );
      }
    }
  } on ExportCancelledException catch (error) {
    if (session != null &&
        session.hasPendingLedgerCleanup &&
        !error.hasPendingTempCleanup) {
      throw ExportCancelledException(error.message, error.completedCount, true);
    }
    rethrow;
  } finally {
    if (safBatchSessionId != null) {
      try {
        await safExportBridge.endBatchExport(safBatchSessionId);
      } catch (_) {
        // Best-effort SAF batch session cleanup.
      }
    }
    if (session != null) {
      await session.release();
    }
  }
}

/// On-demand cleanup of unfinished `.wnacg_export_*.tmp` files recorded in the
/// app-private SQLite ledger from earlier force-killed or crashed runs.
///
/// Only files that are **both** recorded by this app (matching exact canonical
/// directory, filename, and 64-bit nonce, and strictly a regular non-symlink
/// file) **and** proven inactive via a non-blocking exclusive OS lock on the
/// owning session's lock file inside [dataDir] are ever deleted. Unrelated user
/// files or active exports are never touched.
Future<int> cleanupOrphanExportTempFiles({String? canonicalDataDir}) async {
  // Ensure storage is open before reading ledger.
  final resolvedDataDir =
      canonicalDataDir ?? p.normalize(await dataDir.resolveSymbolicLinks());

  return _runLedgerLocked(() async {
    final entries = await _readTempLedgerUnlocked();
    if (entries.isEmpty) {
      return 0;
    }

    final lockDirPath = p.normalize(
      p.join(resolvedDataDir, _exportLockDirName),
    );
    final groupedByLock = <String, List<_TempFileLedgerEntry>>{};
    final keptEntries = <_TempFileLedgerEntry>[];
    var deletedCount = 0;

    for (final entry in entries) {
      if (_activeRunIds.contains(entry.runId) ||
          _activeTempFilePaths.contains(entry.path)) {
        keptEntries.add(entry);
        continue;
      }
      if (!_isValidLedgerEntry(entry)) {
        // Drop malformed records without touching the filesystem.
        continue;
      }
      groupedByLock
          .putIfAbsent(entry.lockFile, () => <_TempFileLedgerEntry>[])
          .add(entry);
    }

    for (final group in groupedByLock.entries) {
      final lockFileName = group.key;
      final groupEntries = group.value;
      final lockPath = p.normalize(p.join(lockDirPath, lockFileName));

      if (!p.isWithin(lockDirPath, lockPath)) {
        continue;
      }

      final lockType = await FileSystemEntity.type(
        lockPath,
        followLinks: false,
      );
      if (lockType != FileSystemEntityType.file) {
        // Fail closed when the lock file is absent or not a regular file:
        // never delete an existing file without OS-lock inactivity proof,
        // and only prune ledger entries whose temp file is already gone.
        for (final entry in groupEntries) {
          final fileType = await FileSystemEntity.type(
            entry.path,
            followLinks: false,
          );
          if (fileType != FileSystemEntityType.notFound) {
            keptEntries.add(entry);
          }
        }
        continue;
      }

      RandomAccessFile? lockProbe;
      var lockAcquired = false;
      try {
        lockProbe = await File(lockPath).open(mode: FileMode.append);
        await lockProbe.lock(FileLock.exclusive);
        lockAcquired = true;
      } on FileSystemException {
        // Lock is held by another live process (or inaccessible): treat as
        // active and leave both lock file and temp files untouched.
        keptEntries.addAll(groupEntries);
        continue;
      } finally {
        if (!lockAcquired && lockProbe != null) {
          try {
            await lockProbe.close();
          } catch (_) {
            // Ignore close failure on failed lock probe.
          }
        }
      }

      var allResolvedForLock = true;
      try {
        for (final entry in groupEntries) {
          final outcome = await _tryCleanVerifiedOrphanEntry(entry);
          switch (outcome) {
            case _OrphanCleanupOutcome.deleted:
              deletedCount++;
              break;
            case _OrphanCleanupOutcome.alreadyMissing:
            case _OrphanCleanupOutcome.rejectedNotOwned:
              break;
            case _OrphanCleanupOutcome.deleteFailed:
              allResolvedForLock = false;
              keptEntries.add(entry);
              break;
          }
        }
      } finally {
        try {
          await lockProbe.unlock();
        } catch (_) {
          // Ignore unlock failure during cleanup.
        }
        try {
          await lockProbe.close();
        } catch (_) {
          // Ignore close failure during cleanup.
        }
      }

      if (allResolvedForLock) {
        await _tryDeleteFile(File(lockPath));
      }
    }

    await _writeTempLedgerUnlocked(keptEntries);
    return deletedCount;
  });
}

Future<void> _checkCancelled(
  ExportCancelToken? cancelToken, {
  int completedCount = 0,
  bool yieldEventLoop = false,
}) async {
  cancelToken?.throwIfCancelled(completedCount: completedCount);
  if (yieldEventLoop) {
    await Future<void>.delayed(Duration.zero);
    cancelToken?.throwIfCancelled(completedCount: completedCount);
  }
}

String _extensionForType(int exportType) {
  switch (exportType) {
    case exportTypeZip:
      return '.jpegs.zip';
    case exportTypeCbz:
      return '.cbz';
    case exportTypePdf:
      return '.pdf';
    default:
      throw ArgumentError.value(
        exportType,
        'exportType',
        'Unsupported exportType (expected 1, 2, or 3).',
      );
  }
}

String _mimeTypeForExportType(int exportType) {
  switch (exportType) {
    case exportTypeZip:
      return 'application/zip';
    case exportTypeCbz:
      return 'application/vnd.comicbook+zip';
    case exportTypePdf:
      return 'application/pdf';
    default:
      return 'application/octet-stream';
  }
}

Future<String?> _beginSafBatchExport(String treeUri) async {
  try {
    final result = await safExportBridge.beginBatchExport(treeUri);
    if (!result.accessible) {
      if (result.reason == 'revoked') {
        throw const ExportException(
          'Android SAF export folder access revoked. Please select the folder again.',
        );
      }
      throw const ExportException(
        'Android SAF export folder is not accessible or writable. Please select a folder again.',
      );
    }
    final sessionId = result.sessionId?.trim();
    return sessionId != null && sessionId.isNotEmpty ? sessionId : null;
  } on ExportException {
    rethrow;
  } on PlatformException catch (error) {
    if (error.code == 'SAF_PERMISSION_REVOKED') {
      throw ExportException(
        'Android SAF export folder access revoked. Please select the folder again.',
        error,
      );
    }
    throw ExportException(
      'Android SAF export folder is not accessible or writable.',
      error,
    );
  } catch (error) {
    throw ExportException(
      'Android SAF export folder is not accessible or writable.',
      error,
    );
  }
}

Future<void> _commitTempFileToSafTree({
  required File tempFile,
  required String treeUri,
  required String baseName,
  required String extension,
  required int exportType,
  required int completedCount,
  ExportCancelToken? cancelToken,
  String? sessionId,
}) async {
  await _checkCancelled(cancelToken, completedCount: completedCount);
  final transferId =
      'saf_${DateTime.now().microsecondsSinceEpoch}_${++_safTransferSequence}';
  void onCancel() {
    safExportBridge.cancelTransfer(transferId);
  }

  cancelToken?._addCancelListener(onCancel);
  try {
    await safExportBridge.writeFileToTree(
      treeUri: treeUri,
      sourcePath: tempFile.path,
      baseName: baseName,
      extension: extension,
      mimeType: _mimeTypeForExportType(exportType),
      transferId: transferId,
      sessionId: sessionId,
    );
    await _checkCancelled(cancelToken, completedCount: completedCount);
  } on ExportCancelledException {
    rethrow;
  } on PlatformException catch (error) {
    if (error.code == 'SAF_CANCELLED' || cancelToken?.isCancelled == true) {
      throw ExportCancelledException('Export cancelled.', completedCount);
    }
    if (error.code == 'SAF_PERMISSION_REVOKED') {
      throw ExportException(
        'Android SAF export folder access revoked. Please select the folder again.',
        error,
      );
    }
    if (error.code == 'SAF_TREE_NOT_FOUND' ||
        error.code == 'SAF_NOT_WRITABLE') {
      throw ExportException(
        'Android SAF export folder is not accessible or writable.',
        error,
      );
    }
    throw ExportException(
      'Failed to write export file to Android SAF folder.',
      error,
    );
  } catch (error) {
    if (cancelToken?.isCancelled == true) {
      throw ExportCancelledException('Export cancelled.', completedCount);
    }
    if (error is ExportException) {
      rethrow;
    }
    throw ExportException(
      'Failed to write export file to Android SAF folder.',
      error,
    );
  } finally {
    cancelToken?._removeCancelListener(onCancel);
  }
}

Future<Directory> _prepareOutputDirectory(String folderPath) async {
  if (folderPath.startsWith('content://')) {
    throw ExportException(
      'Export destination is an Android SAF content URI ($folderPath) that '
      'cannot be written directly. Please choose a local subdirectory '
      '(for example under Download or Documents).',
    );
  }

  try {
    final rawType = await FileSystemEntity.type(folderPath, followLinks: false);
    if (rawType == FileSystemEntityType.file) {
      throw ExportException(
        'Export destination is an existing file, not a directory: $folderPath',
      );
    }

    final dir = Directory(folderPath);
    if (rawType == FileSystemEntityType.notFound) {
      await dir.create(recursive: true);
    } else if (rawType == FileSystemEntityType.link) {
      final targetType = await FileSystemEntity.type(
        folderPath,
        followLinks: true,
      );
      if (targetType != FileSystemEntityType.directory) {
        throw ExportException(
          'Export destination symlink does not point to a directory: $folderPath',
        );
      }
    }

    final resolvedPath = p.normalize(await dir.resolveSymbolicLinks());
    return Directory(resolvedPath);
  } on ExportException {
    rethrow;
  } on FileSystemException catch (error) {
    throw ExportException(
      'Export destination directory is not accessible or writable: $folderPath',
      error,
    );
  }
}

class _PageValidationTask {
  final int flatIndex;
  final int comicIndex;
  final int pageListIndex;
  final int comicId;
  final int pageIndex;
  final String rawPath;

  const _PageValidationTask({
    required this.flatIndex,
    required this.comicIndex,
    required this.pageListIndex,
    required this.comicId,
    required this.pageIndex,
    required this.rawPath,
  });
}

Future<String> _resolveCanonicalParentDir(
  String parentPath,
  Map<String, Future<String>> cache,
) {
  return cache.putIfAbsent(parentPath, () {
    final future = Directory(
      parentPath,
    ).resolveSymbolicLinks().then(p.normalize);
    // Prevent unhandled async errors if multiple workers observe a missing dir.
    future.ignore();
    return future;
  });
}

Future<List<_ExportComic>> _loadValidatedComics({
  required Database database,
  required String rawDataDir,
  required String canonicalDataDir,
  required List<int> comicIds,
  ExportCancelToken? cancelToken,
}) async {
  final canonicalDbPath = p.normalize(
    p.join(canonicalDataDir, storageDbFileName),
  );
  if (comicIds.isEmpty) {
    return const <_ExportComic>[];
  }

  await _checkCancelled(cancelToken);
  final chunkSize = exportPreflightChunkSizeForTest > 0
      ? exportPreflightChunkSizeForTest
      : _defaultExportPreflightSqlChunkSize;

  final uniqueIds = comicIds.toSet().toList(growable: false);
  final downloadsById = <int, Map<String, Object?>>{};
  for (var start = 0; start < uniqueIds.length; start += chunkSize) {
    await _checkCancelled(cancelToken);
    final end = min(start + chunkSize, uniqueIds.length);
    final chunk = uniqueIds.sublist(start, end);
    final placeholders = List<String>.filled(chunk.length, '?').join(',');
    debugExportPreflightQueryCountForTest++;
    final rows = await database.query(
      _downloadsTable,
      columns: const <String>[
        'id',
        'host',
        'title',
        'status',
        'page_count',
        'page_down',
        'deleting',
        'labels_json',
        'tags_json',
        'description',
      ],
      where: 'id IN ($placeholders)',
      whereArgs: chunk,
    );
    for (final row in rows) {
      final rawId = row['id'];
      if (rawId is num) {
        downloadsById[rawId.toInt()] = row;
      }
    }
  }

  // Validate comic metadata in original comicIds order before querying pages.
  final comicMeta =
      <
        ({
          int id,
          String host,
          String title,
          String description,
          List<String> labels,
          List<String> tags,
          int pageCount,
        })
      >[];
  for (final comicId in comicIds) {
    await _checkCancelled(cancelToken);
    final row = downloadsById[comicId];
    if (row == null) {
      throw ExportException('Comic $comicId was not found in downloads.');
    }

    final host = (row['host'] as String?) ?? '';
    final title = (row['title'] as String?) ?? '';
    final description = (row['description'] as String?) ?? '';
    final labels = _decodeStringList((row['labels_json'] as String?) ?? '');
    final tags = _decodeStringList((row['tags_json'] as String?) ?? '');
    final status = (row['status'] as int?) ?? 0;
    final pageCount = (row['page_count'] as int?) ?? 0;
    final pageDown = (row['page_down'] as int?) ?? 0;
    final deleting = ((row['deleting'] as int?) ?? 0) != 0;

    if (deleting) {
      throw ExportException('Comic $comicId is marked for deletion.');
    }
    if (status != _downloadStatusComplete) {
      throw ExportException(
        'Comic $comicId download is incomplete (status=$status).',
      );
    }
    if (pageCount <= 0) {
      throw ExportException(
        'Comic $comicId has no downloadable pages (page_count=$pageCount).',
      );
    }
    if (pageDown < pageCount) {
      throw ExportException(
        'Comic $comicId download is incomplete ($pageDown/$pageCount pages).',
      );
    }
    comicMeta.add((
      id: comicId,
      host: host,
      title: title,
      description: description,
      labels: labels,
      tags: tags,
      pageCount: pageCount,
    ));
  }

  await _checkCancelled(cancelToken);
  final pagesByComicId = <int, List<Map<String, Object?>>>{};
  for (var start = 0; start < uniqueIds.length; start += chunkSize) {
    await _checkCancelled(cancelToken);
    final end = min(start + chunkSize, uniqueIds.length);
    final chunk = uniqueIds.sublist(start, end);
    final placeholders = List<String>.filled(chunk.length, '?').join(',');
    debugExportPreflightQueryCountForTest++;
    final rows = await database.query(
      _downloadPagesTable,
      columns: const <String>['comic_id', 'page_index', 'path', 'status'],
      where: 'comic_id IN ($placeholders)',
      whereArgs: chunk,
      orderBy: 'comic_id ASC, page_index ASC',
    );
    for (final row in rows) {
      final rawComicId = row['comic_id'];
      if (rawComicId is num) {
        pagesByComicId
            .putIfAbsent(rawComicId.toInt(), () => <Map<String, Object?>>[])
            .add(row);
      }
    }
  }

  final comicPages = List<List<_ExportPage?>>.generate(
    comicMeta.length,
    (index) => List<_ExportPage?>.filled(comicMeta[index].pageCount, null),
    growable: false,
  );
  final tasks = <_PageValidationTask>[];

  for (var comicIndex = 0; comicIndex < comicMeta.length; comicIndex++) {
    await _checkCancelled(cancelToken);
    final meta = comicMeta[comicIndex];
    final pageRows = pagesByComicId[meta.id] ?? const <Map<String, Object?>>[];
    if (pageRows.isEmpty || pageRows.length != meta.pageCount) {
      throw ExportException(
        'Comic ${meta.id} page list is incomplete '
        '(${pageRows.length}/${meta.pageCount} pages).',
      );
    }

    for (var pageListIdx = 0; pageListIdx < pageRows.length; pageListIdx++) {
      final pageRow = pageRows[pageListIdx];
      final pageIndex = (pageRow['page_index'] as int?) ?? -1;
      final pageStatus = (pageRow['status'] as int?) ?? 0;
      if (pageStatus != _downloadStatusComplete) {
        throw ExportException(
          'Comic ${meta.id} page $pageIndex is not completely downloaded '
          '(status=$pageStatus).',
        );
      }
      final rawPath = ((pageRow['path'] as String?) ?? '').trim();
      tasks.add(
        _PageValidationTask(
          flatIndex: tasks.length,
          comicIndex: comicIndex,
          pageListIndex: pageListIdx,
          comicId: meta.id,
          pageIndex: pageIndex,
          rawPath: rawPath,
        ),
      );
    }
  }

  if (tasks.isNotEmpty) {
    final parentCanonicalCache = <String, Future<String>>{};
    final workerCount = min(
      tasks.length,
      _exportPreflightValidationConcurrency,
    );
    var nextTaskIndex = 0;
    var stopRequested = false;
    int? earliestErrorIndex;
    Object? earliestError;
    StackTrace? earliestStackTrace;

    void recordFailure(int flatIndex, Object error, StackTrace stackTrace) {
      stopRequested = true;
      if (earliestErrorIndex == null || flatIndex < earliestErrorIndex!) {
        earliestErrorIndex = flatIndex;
        earliestError = error;
        earliestStackTrace = stackTrace;
      }
    }

    Future<void> worker() async {
      while (true) {
        if (stopRequested) {
          return;
        }
        if (cancelToken?.isCancelled == true) {
          stopRequested = true;
          return;
        }
        final idx = nextTaskIndex++;
        if (idx >= tasks.length) {
          return;
        }
        final task = tasks[idx];
        try {
          await _checkCancelled(cancelToken);
          final validatedFile = await _validatePageFile(
            comicId: task.comicId,
            pageIndex: task.pageIndex,
            rawPath: task.rawPath,
            rawDataDir: rawDataDir,
            canonicalDataDir: canonicalDataDir,
            canonicalDbPath: canonicalDbPath,
            parentCanonicalCache: parentCanonicalCache,
          );
          comicPages[task.comicIndex][task.pageListIndex] = _ExportPage(
            pageIndex: task.pageIndex,
            file: validatedFile,
          );
        } catch (error, stackTrace) {
          recordFailure(task.flatIndex, error, stackTrace);
        }
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );

    if (earliestError != null) {
      if (earliestError is ExportCancelledException ||
          (cancelToken?.isCancelled == true &&
              earliestError is! ExportException)) {
        await _checkCancelled(cancelToken);
      }
      Error.throwWithStackTrace(earliestError!, earliestStackTrace!);
    }
    await _checkCancelled(cancelToken);
  }

  return List<_ExportComic>.generate(comicMeta.length, (comicIndex) {
    final meta = comicMeta[comicIndex];
    final pages = comicPages[comicIndex].cast<_ExportPage>().toList(
      growable: false,
    );
    return _ExportComic(
      id: meta.id,
      title: meta.title,
      host: meta.host,
      description: meta.description,
      labels: meta.labels,
      tags: meta.tags,
      pages: pages,
    );
  }, growable: false);
}

List<String> _decodeStringList(String rawJson) {
  if (rawJson.trim().isEmpty) {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is List) {
      return decoded.map((e) => '$e').toList(growable: false);
    }
  } catch (_) {}
  return const <String>[];
}

/// Builds a UTF-8 ComicInfo v2.0 `ComicInfo.xml` document for CBZ archives.
@visibleForTesting
String buildComicInfoXml({
  required int comicId,
  required String title,
  String description = '',
  List<String> labels = const <String>[],
  List<String> tags = const <String>[],
  required int pageCount,
  String host = '',
}) {
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
      'xmlns:xsd="http://www.w3.org/2001/XMLSchema">',
    );

  void writeElement(String tag, String value) {
    final sanitized = _sanitizeXmlText(value).trim();
    if (sanitized.isEmpty) {
      return;
    }
    buffer.writeln('  <$tag>${_escapeXmlText(sanitized)}</$tag>');
  }

  writeElement('Title', title);
  writeElement('Summary', description);

  final genre = labels
      .map((item) => _sanitizeXmlText(item).trim())
      .where((item) => item.isNotEmpty)
      .join(', ');
  writeElement('Genre', genre);

  final joinedTags = tags
      .map((item) => _sanitizeXmlText(item).trim())
      .where((item) => item.isNotEmpty)
      .join(', ');
  writeElement('Tags', joinedTags);

  if (pageCount > 0) {
    buffer.writeln('  <PageCount>$pageCount</PageCount>');
  }

  final webUrl = _buildComicWebUrl(host: host, comicId: comicId);
  if (webUrl != null) {
    writeElement('Web', webUrl);
  }

  buffer.writeln('</ComicInfo>');
  return buffer.toString();
}

String? _buildComicWebUrl({required String host, required int comicId}) {
  final cleanedHost = _sanitizeXmlText(host).trim();
  if (cleanedHost.isEmpty || comicId <= 0) {
    return null;
  }
  final parsed = Uri.tryParse(cleanedHost);
  if (parsed == null) {
    return null;
  }
  final scheme = parsed.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || parsed.host.isEmpty) {
    return null;
  }
  var normalized = cleanedHost;
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return '$normalized/photos-index-aid-$comicId.html';
}

String _sanitizeXmlText(String input) {
  if (input.isEmpty) {
    return '';
  }
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    final validXml10 =
        rune == 0x09 ||
        rune == 0x0A ||
        rune == 0x0D ||
        (rune >= 0x20 && rune <= 0xD7FF) ||
        (rune >= 0xE000 && rune <= 0xFFFD) ||
        (rune >= 0x10000 && rune <= 0x10FFFF);
    if (validXml10) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

String _escapeXmlText(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

Future<File> _validatePageFile({
  required int comicId,
  required int pageIndex,
  required String rawPath,
  required String rawDataDir,
  required String canonicalDataDir,
  required String canonicalDbPath,
  required Map<String, Future<String>> parentCanonicalCache,
}) async {
  if (rawPath.isEmpty || rawPath.contains('\u0000')) {
    throw ExportException(
      'Comic $comicId page $pageIndex has an empty or invalid path.',
    );
  }

  final isAbsolute = p.isAbsolute(rawPath);
  final candidatePath = isAbsolute
      ? p.normalize(rawPath)
      : p.normalize(p.join(canonicalDataDir, rawPath));

  // Pre-check before touching the filesystem so arbitrary external paths and
  // relative traversals are rejected immediately. Accept both rawDataDir and
  // canonicalDataDir for absolute paths (e.g. macOS /var vs /private/var or
  // Windows 8.3 short paths); symlink resolution enforces canonical containment.
  final passesPreCheck = isAbsolute
      ? (p.isWithin(canonicalDataDir, candidatePath) ||
            p.isWithin(rawDataDir, candidatePath))
      : p.isWithin(canonicalDataDir, candidatePath);
  if (!passesPreCheck) {
    throw ExportException(
      'Comic $comicId page $pageIndex references a file outside app storage.',
    );
  }

  final entryType = await FileSystemEntity.type(
    candidatePath,
    followLinks: false,
  );
  if (entryType != FileSystemEntityType.file &&
      entryType != FileSystemEntityType.link) {
    throw ExportException(
      'Comic $comicId page $pageIndex file is missing or not a regular file.',
    );
  }

  final String canonicalFilePath;
  try {
    if (entryType == FileSystemEntityType.link) {
      canonicalFilePath = p.normalize(
        await File(candidatePath).resolveSymbolicLinks(),
      );
    } else {
      final parentDir = p.dirname(candidatePath);
      final canonicalParent = await _resolveCanonicalParentDir(
        parentDir,
        parentCanonicalCache,
      );
      canonicalFilePath = p.normalize(
        p.join(canonicalParent, p.basename(candidatePath)),
      );
    }
  } on FileSystemException {
    throw ExportException(
      'Comic $comicId page $pageIndex file is missing or not a regular file.',
    );
  }

  if (!p.isWithin(canonicalDataDir, canonicalFilePath)) {
    throw ExportException(
      'Comic $comicId page $pageIndex resolves outside app storage.',
    );
  }

  if (p.equals(canonicalFilePath, canonicalDbPath) ||
      p.equals(canonicalFilePath, '$canonicalDbPath-wal') ||
      p.equals(canonicalFilePath, '$canonicalDbPath-shm') ||
      p.equals(canonicalFilePath, '$canonicalDbPath-journal')) {
    throw ExportException(
      'Comic $comicId page $pageIndex points to an internal database file.',
    );
  }

  final file = File(canonicalFilePath);
  final stat = await file.stat();
  if (entryType == FileSystemEntityType.link &&
      stat.type != FileSystemEntityType.file) {
    throw ExportException(
      'Comic $comicId page $pageIndex file is missing or not a regular file.',
    );
  }
  if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
    throw ExportException(
      'Comic $comicId page $pageIndex file is empty or unreadable.',
    );
  }

  return file;
}

class _ZipWorkerInit {
  final SendPort mainSendPort;
  final String tempFilePath;
  final List<String> pagePaths;
  final int padWidth;
  final String? comicInfoXml;

  const _ZipWorkerInit({
    required this.mainSendPort,
    required this.tempFilePath,
    required this.pagePaths,
    required this.padWidth,
    this.comicInfoXml,
  });
}

class _ZipWorkerReady {
  final SendPort commandPort;

  const _ZipWorkerReady(this.commandPort);
}

class _ZipWorkerProgress {
  final int pageNumber;

  const _ZipWorkerProgress(this.pageNumber);
}

class _ZipWorkerFallbackRequest {
  final int pageIndexInComic;

  const _ZipWorkerFallbackRequest(this.pageIndexInComic);
}

class _ZipWorkerFallbackAdded {
  final int pageIndexInComic;

  const _ZipWorkerFallbackAdded(this.pageIndexInComic);
}

class _ZipWorkerDone {
  const _ZipWorkerDone();
}

class _ZipWorkerCancelled {
  const _ZipWorkerCancelled();
}

class _ZipWorkerError {
  final String message;
  final String? detail;

  const _ZipWorkerError({required this.message, this.detail});
}

class _ZipWorkerCancel {
  const _ZipWorkerCancel();
}

class _ZipFallbackResponse {
  final String? tempPngPath;
  final bool cancelled;
  final bool failed;

  const _ZipFallbackResponse.ok(String path)
    : tempPngPath = path,
      cancelled = false,
      failed = false;

  const _ZipFallbackResponse.cancelled()
    : tempPngPath = null,
      cancelled = true,
      failed = false;

  const _ZipFallbackResponse.failed()
    : tempPngPath = null,
      cancelled = false,
      failed = true;
}

Future<void> _zipArchiveWorkerEntryPoint(_ZipWorkerInit init) async {
  final commandPort = ReceivePort();
  var cancelled = false;
  Completer<_ZipFallbackResponse>? pendingFallback;

  commandPort.listen((Object? message) {
    if (message is _ZipWorkerCancel) {
      cancelled = true;
      final pending = pendingFallback;
      if (pending != null && !pending.isCompleted) {
        pending.complete(const _ZipFallbackResponse.cancelled());
      }
    } else if (message is _ZipFallbackResponse) {
      final pending = pendingFallback;
      if (pending != null && !pending.isCompleted) {
        pending.complete(message);
      }
    }
  });

  init.mainSendPort.send(_ZipWorkerReady(commandPort.sendPort));

  final encoder = ZipFileEncoder();
  var encoderOpen = false;
  Object? terminalMessage;

  try {
    await Future<void>.delayed(Duration.zero);
    if (cancelled) {
      terminalMessage = const _ZipWorkerCancelled();
      return;
    }

    encoder.create(init.tempFilePath, level: ZipFileEncoder.store);
    encoderOpen = true;

    for (var i = 0; i < init.pagePaths.length; i++) {
      await Future<void>.delayed(Duration.zero);
      if (cancelled) {
        terminalMessage = const _ZipWorkerCancelled();
        return;
      }

      init.mainSendPort.send(_ZipWorkerProgress(i + 1));

      final pageFile = File(init.pagePaths[i]);
      final pageLabel = (i + 1).toString().padLeft(init.padWidth, '0');
      final detected = await _sniffImageFormat(pageFile);
      if (cancelled) {
        terminalMessage = const _ZipWorkerCancelled();
        return;
      }

      if (detected != _ImageFormat.unknown) {
        final entryName = '$pageLabel.${detected.extension}';
        await encoder.addFile(pageFile, entryName, ZipFileEncoder.store);
      } else {
        final fallbackCompleter = Completer<_ZipFallbackResponse>();
        pendingFallback = fallbackCompleter;
        init.mainSendPort.send(_ZipWorkerFallbackRequest(i));
        final response = await fallbackCompleter.future;
        pendingFallback = null;

        if (cancelled || response.cancelled || response.failed) {
          terminalMessage = const _ZipWorkerCancelled();
          return;
        }

        final tempPngPath = response.tempPngPath;
        if (tempPngPath == null) {
          terminalMessage = const _ZipWorkerCancelled();
          return;
        }

        try {
          await encoder.addFile(
            File(tempPngPath),
            '$pageLabel.png',
            ZipFileEncoder.store,
          );
        } finally {
          init.mainSendPort.send(_ZipWorkerFallbackAdded(i));
        }
      }
    }

    await Future<void>.delayed(Duration.zero);
    if (cancelled) {
      terminalMessage = const _ZipWorkerCancelled();
      return;
    }

    final comicInfoXml = init.comicInfoXml;
    if (comicInfoXml != null && comicInfoXml.isNotEmpty) {
      final xmlBytes = utf8.encode(comicInfoXml);
      encoder.addArchiveFile(ArchiveFile.bytes('ComicInfo.xml', xmlBytes));
    }

    await encoder.close();
    encoderOpen = false;
    terminalMessage = cancelled
        ? const _ZipWorkerCancelled()
        : const _ZipWorkerDone();
  } catch (error) {
    terminalMessage = _ZipWorkerError(
      message: error is ExportException
          ? error.message
          : 'Failed to write ZIP archive.',
      detail: error is ExportException
          ? error.cause?.toString()
          : error.toString(),
    );
  } finally {
    if (encoderOpen) {
      try {
        await encoder.close();
      } catch (_) {
        // Ignore secondary errors while releasing file handle before cleanup.
      }
      encoderOpen = false;
    }
    commandPort.close();
    init.mainSendPort.send(terminalMessage ?? const _ZipWorkerCancelled());
  }
}

Future<void> _writeZipArchive({
  required File tempFile,
  required Directory outDir,
  required _ExportComic comic,
  required _ExportSessionLock session,
  required int completedComics,
  required int totalComics,
  String? comicInfoXml,
  ExportCancelToken? cancelToken,
  ExportProgressCallback? onProgress,
}) async {
  await _checkCancelled(cancelToken, completedCount: completedComics);

  final padWidth = comic.pages.length >= 10000
      ? comic.pages.length.toString().length
      : 4;
  final pagePaths = comic.pages
      .map((page) => page.file.path)
      .toList(growable: false);

  final receivePort = ReceivePort();
  final errorPort = ReceivePort();
  final exitPort = ReceivePort();
  final workerFinished = Completer<void>();

  Isolate? isolate;
  SendPort? workerCommandPort;
  var cancelRequested = cancelToken?.isCancelled ?? false;
  var workerCancelled = false;
  Object? mainFailure;
  ExportException? workerFailure;
  Completer<void>? pendingFallbackRelease;
  Future<void>? activeFallbackTask;

  void releasePendingFallback() {
    final pending = pendingFallbackRelease;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  void signalWorkerCancel() {
    cancelRequested = true;
    workerCommandPort?.send(const _ZipWorkerCancel());
  }

  Future<void> handleFallbackDecode(int pageIndexInComic) async {
    final page = comic.pages[pageIndexInComic];
    _TrackedTempFile? trackedPageTemp;
    var sentToWorker = false;
    try {
      await _checkCancelled(cancelToken, completedCount: completedComics);
      final pngBytes = await _decodeFileToPngBytes(
        file: page.file,
        comicId: comic.id,
        pageIndex: page.pageIndex,
        cancelToken: cancelToken,
        completedComics: completedComics,
      );
      await _checkCancelled(cancelToken, completedCount: completedComics);
      trackedPageTemp = await _createTrackedTempExportFile(
        outDir: outDir,
        comicId: comic.id,
        session: session,
      );
      await _checkCancelled(cancelToken, completedCount: completedComics);
      await trackedPageTemp.file.writeAsBytes(pngBytes, flush: true);
      await _checkCancelled(cancelToken, completedCount: completedComics);

      final addedCompleter = Completer<void>();
      pendingFallbackRelease = addedCompleter;
      sentToWorker = true;
      workerCommandPort?.send(
        _ZipFallbackResponse.ok(trackedPageTemp.file.path),
      );
      await addedCompleter.future;
    } on ExportCancelledException catch (error) {
      mainFailure ??= error;
      if (!sentToWorker) {
        workerCommandPort?.send(const _ZipFallbackResponse.cancelled());
      }
    } catch (error) {
      mainFailure ??= error;
      if (!sentToWorker) {
        workerCommandPort?.send(const _ZipFallbackResponse.failed());
      }
    } finally {
      pendingFallbackRelease = null;
      if (trackedPageTemp != null) {
        final deleted = await _tryDeleteFile(trackedPageTemp.file);
        await _releaseTrackedTempFile(
          trackedPageTemp,
          session: session,
          removeFromLedger: deleted,
        );
      }
    }
  }

  receivePort.listen((Object? message) {
    if (message is _ZipWorkerReady) {
      workerCommandPort = message.commandPort;
      if (cancelRequested || (cancelToken?.isCancelled ?? false)) {
        workerCommandPort?.send(const _ZipWorkerCancel());
      }
    } else if (message is _ZipWorkerProgress) {
      if (cancelRequested ||
          (cancelToken?.isCancelled ?? false) ||
          mainFailure != null) {
        return;
      }
      try {
        onProgress?.call(
          ExportProgress(
            completedComics: completedComics,
            totalComics: totalComics,
            currentComicId: comic.id,
            currentComicTitle: comic.title,
            currentPage: message.pageNumber,
            totalPages: comic.pages.length,
          ),
        );
      } catch (error) {
        mainFailure ??= error;
        signalWorkerCancel();
      }
    } else if (message is _ZipWorkerFallbackRequest) {
      activeFallbackTask = handleFallbackDecode(message.pageIndexInComic);
    } else if (message is _ZipWorkerFallbackAdded) {
      releasePendingFallback();
    } else if (message is _ZipWorkerDone) {
      releasePendingFallback();
      if (!workerFinished.isCompleted) {
        workerFinished.complete();
      }
    } else if (message is _ZipWorkerCancelled) {
      workerCancelled = true;
      releasePendingFallback();
      if (!workerFinished.isCompleted) {
        workerFinished.complete();
      }
    } else if (message is _ZipWorkerError) {
      workerFailure ??= ExportException(message.message, message.detail);
      releasePendingFallback();
      if (!workerFinished.isCompleted) {
        workerFinished.complete();
      }
    }
  });

  errorPort.listen((Object? message) {
    final detail = message is List && message.isNotEmpty
        ? message.first?.toString()
        : message?.toString();
    workerFailure ??= ExportException('Failed to write ZIP archive.', detail);
    releasePendingFallback();
    if (!workerFinished.isCompleted) {
      workerFinished.complete();
    }
  });

  exitPort.listen((Object? _) {
    releasePendingFallback();
    if (!workerFinished.isCompleted) {
      if (!cancelRequested &&
          !(cancelToken?.isCancelled ?? false) &&
          mainFailure == null &&
          workerFailure == null) {
        workerFailure = const ExportException(
          'ZIP archive worker exited unexpectedly.',
        );
      }
      workerFinished.complete();
    }
  });

  cancelToken?._addCancelListener(signalWorkerCancel);

  try {
    try {
      isolate = await Isolate.spawn<_ZipWorkerInit>(
        _zipArchiveWorkerEntryPoint,
        _ZipWorkerInit(
          mainSendPort: receivePort.sendPort,
          tempFilePath: tempFile.path,
          pagePaths: pagePaths,
          padWidth: padWidth,
          comicInfoXml: comicInfoXml,
        ),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        errorsAreFatal: true,
      );
    } catch (error) {
      throw ExportException('Failed to start ZIP archive worker.', error);
    }

    await workerFinished.future;
  } finally {
    cancelToken?._removeCancelListener(signalWorkerCancel);
    releasePendingFallback();
    if (activeFallbackTask != null) {
      await activeFallbackTask;
    }
    receivePort.close();
    errorPort.close();
    exitPort.close();
    if (!workerFinished.isCompleted) {
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  if (mainFailure != null) {
    throw mainFailure!;
  }
  if (cancelRequested ||
      workerCancelled ||
      (cancelToken?.isCancelled ?? false)) {
    throw ExportCancelledException('Export cancelled.', completedComics);
  }
  if (workerFailure != null) {
    throw workerFailure!;
  }
}

Future<void> _writeStreamingPdf({
  required File tempFile,
  required _ExportComic comic,
  required int completedComics,
  required int totalComics,
  ExportCancelToken? cancelToken,
  ExportProgressCallback? onProgress,
}) async {
  final raf = await tempFile.open(mode: FileMode.write);
  var closed = false;

  try {
    final writer = _StreamingPdfWriter(raf);
    await writer.writeHeader();

    for (var i = 0; i < comic.pages.length; i++) {
      await _checkCancelled(
        cancelToken,
        completedCount: completedComics,
        yieldEventLoop: true,
      );
      onProgress?.call(
        ExportProgress(
          completedComics: completedComics,
          totalComics: totalComics,
          currentComicId: comic.id,
          currentComicTitle: comic.title,
          currentPage: i + 1,
          totalPages: comic.pages.length,
        ),
      );
      await _checkCancelled(cancelToken, completedCount: completedComics);

      final page = comic.pages[i];
      final payload = await _encodePageForPdf(
        file: page.file,
        comicId: comic.id,
        pageIndex: page.pageIndex,
        cancelToken: cancelToken,
        completedComics: completedComics,
      );
      await _checkCancelled(cancelToken, completedCount: completedComics);
      await writer.addImagePage(payload);
    }

    await _checkCancelled(cancelToken, completedCount: completedComics);
    await writer.finish();
    await raf.close();
    closed = true;
  } finally {
    if (!closed) {
      try {
        await raf.close();
      } catch (_) {
        // Ignore secondary errors while releasing file handle before cleanup.
      }
    }
  }
}

Future<_PdfImagePayload> _encodePageForPdf({
  required File file,
  required int comicId,
  required int pageIndex,
  ExportCancelToken? cancelToken,
  int completedComics = 0,
}) async {
  if (await file.length() <= 0) {
    throw ExportException('Comic $comicId page $pageIndex file is empty.');
  }

  final format = await _sniffImageFormat(file);
  await _checkCancelled(cancelToken, completedCount: completedComics);

  final ({int width, int height, TransferableTypedData rgba}) decoded;
  if (format == _ImageFormat.jpeg) {
    final rawBytes = await file.readAsBytes();
    if (rawBytes.isEmpty) {
      throw ExportException('Comic $comicId page $pageIndex file is empty.');
    }
    final jpegInfo = _parseJpegInfo(rawBytes);
    if (jpegInfo != null) {
      return _PdfImagePayload(
        width: jpegInfo.width,
        height: jpegInfo.height,
        colorSpace: jpegInfo.components == 1 ? '/DeviceGray' : '/DeviceRGB',
        filter: '/DCTDecode',
        streamBytes: rawBytes,
      );
    }
    decoded = await _decodePdfRgbaTransferable(
      file: file,
      preloadedBytes: rawBytes,
      comicId: comicId,
      pageIndex: pageIndex,
      cancelToken: cancelToken,
      completedComics: completedComics,
    );
  } else {
    decoded = await _decodePdfRgbaTransferable(
      file: file,
      preloadedBytes: null,
      comicId: comicId,
      pageIndex: pageIndex,
      cancelToken: cancelToken,
      completedComics: completedComics,
    );
  }

  await _checkCancelled(cancelToken, completedCount: completedComics);
  final pixelCount = decoded.width * decoded.height;
  final Uint8List compressed;
  try {
    compressed = await _compressRgbaInBackground(decoded.rgba, pixelCount);
  } on ExportException {
    rethrow;
  } catch (error) {
    throw ExportException(
      'Failed to compress image for comic $comicId page $pageIndex.',
      error,
    );
  }

  return _PdfImagePayload(
    width: decoded.width,
    height: decoded.height,
    colorSpace: '/DeviceRGB',
    filter: '/FlateDecode',
    streamBytes: compressed,
  );
}

Future<T> _withDecodedBoundedImage<T>({
  required File file,
  required Uint8List? preloadedBytes,
  required int comicId,
  required int pageIndex,
  ExportCancelToken? cancelToken,
  required int completedComics,
  required String decodeFailureMessage,
  required Future<T> Function(ui.Image image, void Function() releaseImage)
  extract,
}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  void releaseImage() {
    image?.dispose();
    image = null;
  }

  try {
    buffer = preloadedBytes != null
        ? await ui.ImmutableBuffer.fromUint8List(preloadedBytes)
        : await ui.ImmutableBuffer.fromFilePath(file.path);
    if (buffer.length <= 0) {
      throw ExportException('Comic $comicId page $pageIndex file is empty.');
    }

    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final srcWidth = descriptor.width;
    final srcHeight = descriptor.height;
    if (srcWidth <= 0 || srcHeight <= 0) {
      throw ExportException(
        'Comic $comicId page $pageIndex decoded with invalid dimensions '
        '(${srcWidth}x$srcHeight).',
      );
    }

    await _checkCancelled(cancelToken, completedCount: completedComics);

    final target = _boundedDecodeSize(srcWidth, srcHeight);
    final needsResize = target.width != srcWidth || target.height != srcHeight;
    codec = needsResize
        ? await descriptor.instantiateCodec(
            targetWidth: target.width,
            targetHeight: target.height,
          )
        : await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    final decodedImage = frame.image;
    image = decodedImage;

    codec.dispose();
    codec = null;
    descriptor.dispose();
    descriptor = null;
    buffer.dispose();
    buffer = null;

    await _checkCancelled(cancelToken, completedCount: completedComics);

    return await extract(decodedImage, releaseImage);
  } on ExportException {
    rethrow;
  } on ExportCancelledException {
    rethrow;
  } catch (error) {
    throw ExportException(decodeFailureMessage, error);
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

Future<({int width, int height, TransferableTypedData rgba})>
_decodePdfRgbaTransferable({
  required File file,
  required Uint8List? preloadedBytes,
  required int comicId,
  required int pageIndex,
  ExportCancelToken? cancelToken,
  required int completedComics,
}) {
  // Decode WebP, PNG, GIF, BMP, CMYK-JPEG, or other formats one page at a time
  // via Flutter dart:ui with bounded pixel dimensions and immediately dispose
  // native resources before extracting and compressing pixel data.
  return _withDecodedBoundedImage(
    file: file,
    preloadedBytes: preloadedBytes,
    comicId: comicId,
    pageIndex: pageIndex,
    cancelToken: cancelToken,
    completedComics: completedComics,
    decodeFailureMessage:
        'Failed to decode image for comic $comicId page $pageIndex.',
    extract: (image, releaseImage) async {
      final width = image.width;
      final height = image.height;
      if (width <= 0 || height <= 0) {
        throw ExportException(
          'Comic $comicId page $pageIndex decoded with invalid dimensions '
          '(${width}x$height).',
        );
      }

      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      releaseImage();

      if (byteData == null) {
        throw ExportException(
          'Comic $comicId page $pageIndex failed to extract pixel data.',
        );
      }

      await _checkCancelled(cancelToken, completedCount: completedComics);

      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      if (rgba.length < width * height * 4) {
        throw const ExportException(
          'Decoded RGBA buffer is shorter than expected.',
        );
      }

      final transferable = TransferableTypedData.fromList(<TypedData>[rgba]);
      return (width: width, height: height, rgba: transferable);
    },
  );
}

Future<Uint8List> _compressRgbaInBackground(
  TransferableTypedData rgbaData,
  int pixelCount,
) {
  return Isolate.run<Uint8List>(
    () => _compressPremultipliedRgbaToFlate(rgbaData, pixelCount),
  );
}

Uint8List _compressPremultipliedRgbaToFlate(
  TransferableTypedData rgbaData,
  int pixelCount,
) {
  final bytes = rgbaData.materialize().asUint8List();
  final rgb = _premultipliedRgbaToWhiteRgbInPlace(bytes, pixelCount);
  final encoded = zlib.encode(rgb);
  return encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
}

({int width, int height}) _boundedDecodeSize(int width, int height) {
  final pixels = width.toDouble() * height.toDouble();
  var scale = 1.0;
  if (width > _maxPdfDecodedDimension) {
    scale = min(scale, _maxPdfDecodedDimension / width);
  }
  if (height > _maxPdfDecodedDimension) {
    scale = min(scale, _maxPdfDecodedDimension / height);
  }
  if (pixels > _maxPdfDecodedPixels) {
    scale = min(scale, sqrt(_maxPdfDecodedPixels / pixels));
  }
  if (scale >= 1.0) {
    return (width: width, height: height);
  }
  var targetWidth = max(1, (width * scale).floor());
  var targetHeight = max(1, (height * scale).floor());
  if (targetWidth > _maxPdfDecodedDimension) {
    targetWidth = _maxPdfDecodedDimension;
  }
  if (targetHeight > _maxPdfDecodedDimension) {
    targetHeight = _maxPdfDecodedDimension;
  }
  return (width: targetWidth, height: targetHeight);
}

Future<Uint8List> _decodeFileToPngBytes({
  required File file,
  required int comicId,
  required int pageIndex,
  ExportCancelToken? cancelToken,
  int completedComics = 0,
}) async {
  if (await file.length() <= 0) {
    throw ExportException('Comic $comicId page $pageIndex file is empty.');
  }

  return _withDecodedBoundedImage(
    file: file,
    preloadedBytes: null,
    comicId: comicId,
    pageIndex: pageIndex,
    cancelToken: cancelToken,
    completedComics: completedComics,
    decodeFailureMessage:
        'Comic $comicId page $pageIndex contains unsupported or corrupt image data.',
    extract: (image, _) async {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null || byteData.lengthInBytes == 0) {
        throw ExportException(
          'Comic $comicId page $pageIndex failed to encode fallback PNG.',
        );
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    },
  );
}

/// Compacts premultiplied RGBA8888 pixels (from `ui.ImageByteFormat.rawRgba`)
/// in-place into opaque RGB888 composited onto a white background for PDF
/// rendering, returning a zero-copy view over the leading `pixelCount * 3`
/// bytes.
Uint8List _premultipliedRgbaToWhiteRgbInPlace(Uint8List rgba, int pixelCount) {
  if (rgba.length < pixelCount * 4) {
    throw const ExportException(
      'Decoded RGBA buffer is shorter than expected.',
    );
  }

  var src = 0;
  var dst = 0;
  for (var i = 0; i < pixelCount; i++) {
    final r0 = rgba[src];
    final g0 = rgba[src + 1];
    final b0 = rgba[src + 2];
    final a = rgba[src + 3];
    if (a == 255) {
      rgba[dst] = r0;
      rgba[dst + 1] = g0;
      rgba[dst + 2] = b0;
    } else if (a == 0) {
      rgba[dst] = 255;
      rgba[dst + 1] = 255;
      rgba[dst + 2] = 255;
    } else {
      final invA = 255 - a;
      final r = r0 + invA;
      final g = g0 + invA;
      final b = b0 + invA;
      rgba[dst] = r > 255 ? 255 : r;
      rgba[dst + 1] = g > 255 ? 255 : g;
      rgba[dst + 2] = b > 255 ? 255 : b;
    }
    src += 4;
    dst += 3;
  }
  return Uint8List.sublistView(rgba, 0, pixelCount * 3);
}

Future<_ImageFormat> _sniffImageFormat(File file) async {
  final raf = await file.open(mode: FileMode.read);
  try {
    final header = await raf.read(16);
    return _detectImageFormatFromBytes(header);
  } finally {
    await raf.close();
  }
}

_ImageFormat _detectImageFormatFromBytes(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return _ImageFormat.jpeg;
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return _ImageFormat.png;
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return _ImageFormat.webp;
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return _ImageFormat.gif;
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return _ImageFormat.bmp;
  }
  return _ImageFormat.unknown;
}

/// Parses baseline/extended/progressive 8-bit Grayscale or RGB JPEG metadata
/// suitable for direct PDF `/DCTDecode` embedding. Returns `null` if the JPEG
/// uses unsupported SOF modes, CMYK, or appears truncated/corrupt.
_JpegInfo? _parseJpegInfo(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
    return null;
  }

  var offset = 2;
  _JpegInfo? sofInfo;

  while (offset < bytes.length) {
    if (bytes[offset] != 0xFF) {
      return null;
    }
    while (offset < bytes.length && bytes[offset] == 0xFF) {
      offset++;
    }
    if (offset >= bytes.length) {
      return null;
    }

    final marker = bytes[offset++];
    if (marker == 0x00 || marker == 0xD9) {
      return null;
    }
    if (marker == 0xDA) {
      // SOS (Start of Scan): verify header length and presence of EOI marker.
      if (offset + 2 > bytes.length) {
        return null;
      }
      final sosLen = (bytes[offset] << 8) | bytes[offset + 1];
      if (sosLen < 2 || offset + sosLen > bytes.length) {
        return null;
      }
      var hasEoi = false;
      for (var i = bytes.length - 2; i >= offset + sosLen; i--) {
        if (bytes[i] == 0xFF && bytes[i + 1] == 0xD9) {
          hasEoi = true;
          break;
        }
      }
      return hasEoi ? sofInfo : null;
    }
    if (marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7) ||
        marker == 0xD8) {
      continue;
    }

    if (offset + 2 > bytes.length) {
      return null;
    }
    final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
    if (segmentLength < 2 || offset + segmentLength > bytes.length) {
      return null;
    }

    if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
      if (segmentLength < 8) {
        return null;
      }
      final precision = bytes[offset + 2];
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      final components = bytes[offset + 7];
      if (precision == 8 &&
          width > 0 &&
          height > 0 &&
          (components == 1 || components == 3)) {
        sofInfo = _JpegInfo(
          width: width,
          height: height,
          components: components,
        );
      } else {
        return null;
      }
    } else if (marker >= 0xC3 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC) {
      return null;
    }

    offset += segmentLength;
  }

  return null;
}

String _sanitizeFileBaseName(
  String rawTitle,
  int comicId, {
  required String extension,
}) {
  final maxBaseBytes = _maxBaseNameUtf8BytesForExtension(extension);
  final replaced = rawTitle
      .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"/\\|?*]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  var cleaned = _trimLeadingAndTrailingDotsAndSpaces(replaced);
  cleaned = _truncateToRuneAndUtf8Limit(
    cleaned,
    maxRunes: _maxBaseNameRunes,
    maxUtf8Bytes: maxBaseBytes,
  );
  cleaned = _trimLeadingAndTrailingDotsAndSpaces(cleaned);

  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    cleaned = 'comic_$comicId';
  }

  final dotIndex = cleaned.indexOf('.');
  final stem = dotIndex == -1 ? cleaned : cleaned.substring(0, dotIndex);
  if (_windowsReservedNames.contains(stem.toUpperCase())) {
    cleaned = _trimLeadingAndTrailingDotsAndSpaces(
      _truncateToRuneAndUtf8Limit(
        '_$cleaned',
        maxRunes: _maxBaseNameRunes,
        maxUtf8Bytes: maxBaseBytes,
      ),
    );
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      cleaned = 'comic_$comicId';
    }
  }

  return cleaned;
}

int _maxBaseNameUtf8BytesForExtension(String extension) {
  final extensionBytes = utf8.encode(extension).length;
  final maxSuffixBytes = utf8.encode(' (${_maxConflictAttempts - 1})').length;
  final available = _maxFileNameUtf8Bytes - extensionBytes - maxSuffixBytes;
  return available > 0 ? available : 1;
}

String _truncateToRuneAndUtf8Limit(
  String value, {
  required int maxRunes,
  required int maxUtf8Bytes,
}) {
  final buffer = StringBuffer();
  var runeCount = 0;
  var byteCount = 0;
  for (final rune in value.runes) {
    if (runeCount >= maxRunes) {
      break;
    }
    final runeBytes = _utf8ByteLength(rune);
    if (byteCount + runeBytes > maxUtf8Bytes) {
      break;
    }
    buffer.writeCharCode(rune);
    runeCount++;
    byteCount += runeBytes;
  }
  return buffer.toString();
}

int _utf8ByteLength(int rune) {
  if (rune <= 0x7F) {
    return 1;
  }
  if (rune <= 0x7FF) {
    return 2;
  }
  if (rune <= 0xFFFF) {
    return 3;
  }
  return 4;
}

String _trimLeadingAndTrailingDotsAndSpaces(String value) {
  var start = 0;
  var end = value.length;
  while (start < end && (value[start] == '.' || value[start] == ' ')) {
    start++;
  }
  while (end > start && (value[end - 1] == '.' || value[end - 1] == ' ')) {
    end--;
  }
  return value.substring(start, end);
}

Future<_TrackedTempFile> _createTrackedTempExportFile({
  required Directory outDir,
  required int comicId,
  required _ExportSessionLock session,
}) async {
  final canonicalOutDir = p.normalize(outDir.path);
  for (var attempt = 0; attempt < 100; attempt++) {
    final seq = ++_tempFileSequence;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final nonce = _nextHexNonce();
    final fileName = '.wnacg_export_${comicId}_${stamp}_${seq}_$nonce.tmp';
    final filePath = p.normalize(p.join(canonicalOutDir, fileName));
    final file = File(filePath);
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      continue;
    } on FileSystemException catch (error) {
      throw ExportException(
        'Unable to create temporary export file in $canonicalOutDir.',
        error,
      );
    }

    final entry = _TempFileLedgerEntry(
      runId: session.runId,
      path: filePath,
      folder: canonicalOutDir,
      fileName: fileName,
      nonce: nonce,
      lockFile: session.lockFileName,
      pid: pid,
      createdAtMicros: stamp,
    );
    _activeTempFilePaths.add(filePath);
    try {
      await _registerTempLedgerEntry(entry);
    } catch (_) {
      _activeTempFilePaths.remove(filePath);
      await _tryDeleteFile(file);
      rethrow;
    }
    return _TrackedTempFile(file: file, entry: entry);
  }
  throw const ExportException('Unable to create temporary export file.');
}

Future<void> _releaseTrackedTempFile(
  _TrackedTempFile tracked, {
  required _ExportSessionLock session,
  required bool removeFromLedger,
}) async {
  _activeTempFilePaths.remove(tracked.entry.path);
  if (!removeFromLedger) {
    session.markPendingLedgerCleanup();
    return;
  }
  try {
    await _unregisterTempLedgerEntry(tracked.entry.path);
  } catch (_) {
    session.markPendingLedgerCleanup();
    // Best-effort ledger cleanup (storage may already be closing).
  }
}

Future<T> _runLedgerLocked<T>(Future<T> Function() action) {
  final previous = _ledgerLock;
  final completer = Completer<void>();
  final current = completer.future;
  _ledgerLock = current;

  Future<T> run() async {
    if (previous != null) {
      try {
        await previous;
      } catch (_) {
        // Previous ledger operation failed; continue.
      }
    }
    try {
      return await action();
    } finally {
      if (identical(_ledgerLock, current)) {
        _ledgerLock = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  return run();
}

Future<void> _registerTempLedgerEntry(_TempFileLedgerEntry entry) {
  return _runLedgerLocked(() async {
    final entries = await _readTempLedgerUnlocked();
    entries.removeWhere((e) => e.path == entry.path);
    entries.add(entry);
    if (entries.length > _maxTempLedgerEntries) {
      entries.removeRange(0, entries.length - _maxTempLedgerEntries);
    }
    await _writeTempLedgerUnlocked(entries);
  });
}

Future<void> _unregisterTempLedgerEntry(String path) {
  return _runLedgerLocked(() async {
    final entries = await _readTempLedgerUnlocked();
    final before = entries.length;
    entries.removeWhere((e) => e.path == path);
    if (entries.length != before) {
      await _writeTempLedgerUnlocked(entries);
    }
  });
}

Future<List<_TempFileLedgerEntry>> _readTempLedgerUnlocked() async {
  final raw = await readProperty(_exportTempLedgerKey);
  if (raw.trim().isEmpty) {
    return <_TempFileLedgerEntry>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return <_TempFileLedgerEntry>[];
    }
    final result = <_TempFileLedgerEntry>[];
    for (final item in decoded) {
      if (item is Map<String, Object?>) {
        final parsed = _TempFileLedgerEntry.tryFromJson(item);
        if (parsed != null) {
          result.add(parsed);
        }
      } else if (item is Map) {
        final parsed = _TempFileLedgerEntry.tryFromJson(
          item.cast<String, Object?>(),
        );
        if (parsed != null) {
          result.add(parsed);
        }
      }
    }
    return result;
  } catch (_) {
    return <_TempFileLedgerEntry>[];
  }
}

Future<void> _writeTempLedgerUnlocked(
  List<_TempFileLedgerEntry> entries,
) async {
  final encoded = jsonEncode(
    entries.map((e) => e.toJson()).toList(growable: false),
  );
  await writeProperty(_exportTempLedgerKey, encoded);
}

bool _isValidLedgerEntry(_TempFileLedgerEntry entry) {
  if (entry.runId.isEmpty ||
      entry.path.isEmpty ||
      entry.folder.isEmpty ||
      entry.fileName.isEmpty ||
      entry.nonce.length != 16) {
    return false;
  }
  if (!_exportTempFileNamePattern.hasMatch(entry.fileName)) {
    return false;
  }
  if (!entry.fileName.endsWith('_${entry.nonce}.tmp')) {
    return false;
  }
  if (!_exportLockFileNamePattern.hasMatch(entry.lockFile)) {
    return false;
  }
  final normalizedPath = p.normalize(entry.path);
  final normalizedFolder = p.normalize(entry.folder);
  if (p.basename(normalizedPath) != entry.fileName) {
    return false;
  }
  if (!p.equals(p.normalize(p.dirname(normalizedPath)), normalizedFolder)) {
    return false;
  }
  return true;
}

enum _OrphanCleanupOutcome {
  deleted,
  alreadyMissing,
  rejectedNotOwned,
  deleteFailed,
}

Future<_OrphanCleanupOutcome> _tryCleanVerifiedOrphanEntry(
  _TempFileLedgerEntry entry,
) async {
  final normalizedPath = p.normalize(entry.path);
  final normalizedFolder = p.normalize(entry.folder);

  // Never follow symlinks on the target file itself.
  final fileType = await FileSystemEntity.type(
    normalizedPath,
    followLinks: false,
  );
  if (fileType == FileSystemEntityType.notFound) {
    return _OrphanCleanupOutcome.alreadyMissing;
  }
  if (fileType != FileSystemEntityType.file) {
    return _OrphanCleanupOutcome.rejectedNotOwned;
  }

  // Verify the parent folder resolves to the exact canonical directory recorded
  // when this app created the temp file, preventing symlink swap attacks.
  final folderType = await FileSystemEntity.type(
    normalizedFolder,
    followLinks: false,
  );
  if (folderType != FileSystemEntityType.directory) {
    return _OrphanCleanupOutcome.rejectedNotOwned;
  }
  try {
    final resolvedFolder = p.normalize(
      await Directory(normalizedFolder).resolveSymbolicLinks(),
    );
    if (!p.equals(resolvedFolder, normalizedFolder)) {
      return _OrphanCleanupOutcome.rejectedNotOwned;
    }
    final resolvedFile = p.normalize(
      await File(normalizedPath).resolveSymbolicLinks(),
    );
    if (!p.equals(p.normalize(p.dirname(resolvedFile)), normalizedFolder) ||
        p.basename(resolvedFile) != entry.fileName) {
      return _OrphanCleanupOutcome.rejectedNotOwned;
    }
  } on FileSystemException {
    return _OrphanCleanupOutcome.deleteFailed;
  }

  try {
    await File(normalizedPath).delete();
    return _OrphanCleanupOutcome.deleted;
  } on PathNotFoundException {
    return _OrphanCleanupOutcome.alreadyMissing;
  } on FileSystemException {
    return _OrphanCleanupOutcome.deleteFailed;
  }
}

class _ExportSessionLock {
  final String runId;
  final String lockFileName;
  final File _lockFile;
  final RandomAccessFile _raf;
  bool _released = false;
  bool _hasPendingLedgerCleanup = false;

  _ExportSessionLock._({
    required this.runId,
    required this.lockFileName,
    required File lockFile,
    required RandomAccessFile raf,
  }) : _lockFile = lockFile,
       _raf = raf;

  bool get hasPendingLedgerCleanup => _hasPendingLedgerCleanup;

  void markPendingLedgerCleanup() {
    _hasPendingLedgerCleanup = true;
  }

  static Future<_ExportSessionLock> acquire(String canonicalDataDir) async {
    final lockDir = Directory(p.join(canonicalDataDir, _exportLockDirName));
    if (!await lockDir.exists()) {
      await lockDir.create(recursive: true);
    }

    for (var attempt = 0; attempt < 50; attempt++) {
      final seq = ++_exportRunSequence;
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final nonce = _nextHexNonce();
      final runId = '${pid}_${stamp}_${seq}_$nonce';
      final lockFileName = 'export_run_$runId.lock';
      final lockFile = File(p.join(lockDir.path, lockFileName));

      try {
        await lockFile.create(exclusive: true);
      } on PathExistsException {
        continue;
      }

      RandomAccessFile? raf;
      try {
        raf = await lockFile.open(mode: FileMode.write);
        await raf.lock(FileLock.exclusive);
        _activeRunIds.add(runId);
        return _ExportSessionLock._(
          runId: runId,
          lockFileName: lockFileName,
          lockFile: lockFile,
          raf: raf,
        );
      } catch (_) {
        try {
          await raf?.close();
        } catch (_) {}
        await _tryDeleteFile(lockFile);
        rethrow;
      }
    }

    throw const ExportException('Unable to acquire export session lock.');
  }

  Future<void> release() async {
    if (_released) {
      return;
    }
    _released = true;
    try {
      try {
        await _raf.unlock();
      } catch (_) {
        // Ignore unlock errors on shutdown.
      }
      try {
        await _raf.close();
      } catch (_) {
        // Ignore close errors on shutdown.
      }
      if (!_hasPendingLedgerCleanup) {
        await _tryDeleteFile(_lockFile);
      }
    } finally {
      _activeRunIds.remove(runId);
    }
  }
}

class _TrackedTempFile {
  final File file;
  final _TempFileLedgerEntry entry;

  const _TrackedTempFile({required this.file, required this.entry});
}

class _TempFileLedgerEntry {
  final String runId;
  final String path;
  final String folder;
  final String fileName;
  final String nonce;
  final String lockFile;
  final int pid;
  final int createdAtMicros;

  const _TempFileLedgerEntry({
    required this.runId,
    required this.path,
    required this.folder,
    required this.fileName,
    required this.nonce,
    required this.lockFile,
    required this.pid,
    required this.createdAtMicros,
  });

  Map<String, Object?> toJson() => <String, Object?>{
    'runId': runId,
    'path': path,
    'folder': folder,
    'fileName': fileName,
    'nonce': nonce,
    'lockFile': lockFile,
    'pid': pid,
    'createdAtMicros': createdAtMicros,
  };

  static _TempFileLedgerEntry? tryFromJson(Map<String, Object?> json) {
    final runId = json['runId'];
    final path = json['path'];
    final folder = json['folder'];
    final fileName = json['fileName'];
    final nonce = json['nonce'];
    final lockFile = json['lockFile'];
    final pidVal = json['pid'];
    final created = json['createdAtMicros'];
    if (runId is! String ||
        path is! String ||
        folder is! String ||
        fileName is! String ||
        nonce is! String ||
        lockFile is! String ||
        pidVal is! int ||
        created is! int) {
      return null;
    }
    return _TempFileLedgerEntry(
      runId: runId,
      path: p.normalize(path),
      folder: p.normalize(folder),
      fileName: fileName,
      nonce: nonce,
      lockFile: lockFile,
      pid: pidVal,
      createdAtMicros: created,
    );
  }
}

Future<File> _commitTempFileToUniqueTarget({
  required File tempFile,
  required Directory outDir,
  required String baseName,
  required String extension,
}) async {
  for (var suffix = 0; suffix < _maxConflictAttempts; suffix++) {
    final fileName = suffix == 0
        ? '$baseName$extension'
        : '$baseName ($suffix)$extension';
    if (p.basename(fileName) != fileName) {
      throw ExportException('Generated unsafe output filename: $fileName');
    }

    final candidatePath = p.normalize(p.join(outDir.path, fileName));
    if (!p.isWithin(outDir.path, candidatePath)) {
      throw ExportException(
        'Generated output path escapes destination directory: $fileName',
      );
    }

    final existingType = await FileSystemEntity.type(
      candidatePath,
      followLinks: false,
    );
    if (existingType != FileSystemEntityType.notFound) {
      continue;
    }

    final targetFile = File(candidatePath);
    var reserved = false;
    try {
      await targetFile.create(exclusive: true);
      reserved = true;
      return await tempFile.rename(candidatePath);
    } on PathExistsException {
      continue;
    } catch (_) {
      if (reserved) {
        await _tryDeleteFile(targetFile);
      }
      rethrow;
    }
  }

  throw ExportException(
    'Unable to allocate a unique output filename for "$baseName$extension".',
  );
}

Future<bool> _tryDeleteFile(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
    return true;
  } on PathNotFoundException {
    return true;
  } catch (_) {
    // Best-effort cleanup of temporary files.
    return false;
  }
}

enum _ImageFormat {
  jpeg('jpg'),
  png('png'),
  webp('webp'),
  gif('gif'),
  bmp('bmp'),
  unknown('');

  final String extension;
  const _ImageFormat(this.extension);
}

class _ExportComic {
  final int id;
  final String title;
  final String host;
  final String description;
  final List<String> labels;
  final List<String> tags;
  final List<_ExportPage> pages;

  const _ExportComic({
    required this.id,
    required this.title,
    this.host = '',
    this.description = '',
    this.labels = const <String>[],
    this.tags = const <String>[],
    required this.pages,
  });
}

class _ExportPage {
  final int pageIndex;
  final File file;

  const _ExportPage({required this.pageIndex, required this.file});
}

class _JpegInfo {
  final int width;
  final int height;
  final int components;

  const _JpegInfo({
    required this.width,
    required this.height,
    required this.components,
  });
}

class _PdfImagePayload {
  final int width;
  final int height;
  final String colorSpace;
  final String filter;
  final Uint8List streamBytes;

  const _PdfImagePayload({
    required this.width,
    required this.height,
    required this.colorSpace,
    required this.filter,
    required this.streamBytes,
  });
}

/// Minimal ISO 32000-1 / PDF 1.4 writer that streams one image page at a time
/// directly to disk while tracking exact byte offsets for the xref table.
class _StreamingPdfWriter {
  final RandomAccessFile _raf;
  final Map<int, int> _objectOffsets = <int, int>{};
  final List<int> _pageObjectIds = <int>[];

  int _offset = 0;
  // Object 1 is /Catalog, object 2 is /Pages.
  int _nextObjectId = 3;

  _StreamingPdfWriter(this._raf);

  Future<void> writeHeader() async {
    await _writeAscii('%PDF-1.4\n');
    await _writeBytes(
      Uint8List.fromList(const <int>[0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]),
    );
  }

  Future<void> addImagePage(_PdfImagePayload image) async {
    double pageW = image.width.toDouble();
    double pageH = image.height.toDouble();
    final maxDim = pageW > pageH ? pageW : pageH;
    if (maxDim > _maxPdfPagePoints) {
      final scale = _maxPdfPagePoints / maxDim;
      pageW *= scale;
      pageH *= scale;
    }

    final wStr = _formatPdfNumber(pageW);
    final hStr = _formatPdfNumber(pageH);

    final imageObjId = _nextObjectId++;
    final contentObjId = _nextObjectId++;
    final pageObjId = _nextObjectId++;
    _pageObjectIds.add(pageObjId);

    _objectOffsets[imageObjId] = _offset;
    await _writeAscii(
      '$imageObjId 0 obj\n'
      '<< /Type /XObject /Subtype /Image '
      '/Width ${image.width} /Height ${image.height} '
      '/ColorSpace ${image.colorSpace} /BitsPerComponent 8 '
      '/Filter ${image.filter} /Length ${image.streamBytes.length} >>\n'
      'stream\n',
    );
    await _writeBytes(image.streamBytes);
    await _writeAscii('\nendstream\nendobj\n');

    final contentText = 'q\n$wStr 0 0 $hStr 0 0 cm\n/Im0 Do\nQ\n';
    final contentBytes = Uint8List.fromList(ascii.encode(contentText));
    _objectOffsets[contentObjId] = _offset;
    await _writeAscii(
      '$contentObjId 0 obj\n'
      '<< /Length ${contentBytes.length} >>\n'
      'stream\n',
    );
    await _writeBytes(contentBytes);
    await _writeAscii('\nendstream\nendobj\n');

    _objectOffsets[pageObjId] = _offset;
    await _writeAscii(
      '$pageObjId 0 obj\n'
      '<< /Type /Page /Parent 2 0 R '
      '/MediaBox [0 0 $wStr $hStr] '
      '/Resources << /XObject << /Im0 $imageObjId 0 R >> '
      '/ProcSet [/PDF /ImageB /ImageC] >> '
      '/Contents $contentObjId 0 R >>\n'
      'endobj\n',
    );
  }

  Future<void> finish() async {
    _objectOffsets[1] = _offset;
    await _writeAscii(
      '1 0 obj\n'
      '<< /Type /Catalog /Pages 2 0 R >>\n'
      'endobj\n',
    );

    final kids = _pageObjectIds.map((id) => '$id 0 R').join(' ');
    _objectOffsets[2] = _offset;
    await _writeAscii(
      '2 0 obj\n'
      '<< /Type /Pages /Kids [$kids] /Count ${_pageObjectIds.length} >>\n'
      'endobj\n',
    );

    final xrefOffset = _offset;
    final totalObjects = _nextObjectId;
    final xrefBuffer = StringBuffer()
      ..write('xref\n')
      ..write('0 $totalObjects\n')
      ..write('0000000000 65535 f \n');
    for (var id = 1; id < totalObjects; id++) {
      final objOffset = _objectOffsets[id];
      if (objOffset == null) {
        throw StateError('Missing PDF xref offset for object $id.');
      }
      xrefBuffer
        ..write(objOffset.toString().padLeft(10, '0'))
        ..write(' 00000 n \n');
    }
    await _writeAscii(xrefBuffer.toString());

    await _writeAscii(
      'trailer\n'
      '<< /Size $totalObjects /Root 1 0 R >>\n'
      'startxref\n'
      '$xrefOffset\n'
      '%%EOF\n',
    );
    await _raf.flush();
  }

  Future<void> _writeAscii(String text) async {
    final bytes = ascii.encode(text);
    await _raf.writeFrom(bytes);
    _offset += bytes.length;
  }

  Future<void> _writeBytes(Uint8List bytes) async {
    await _raf.writeFrom(bytes);
    _offset += bytes.length;
  }

  String _formatPdfNumber(double value) {
    if ((value - value.roundToDouble()).abs() < 1e-6) {
      return value.round().toString();
    }
    var formatted = value.toStringAsFixed(4);
    while (formatted.contains('.') &&
        (formatted.endsWith('0') || formatted.endsWith('.'))) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    return formatted;
  }
}
