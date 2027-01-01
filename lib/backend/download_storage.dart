import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

import 'storage.dart';

/// SQLite `properties` key storing the active external download root directory.
/// Empty string means default internal `[dataDir]/downloads`.
const String downloadStorageRootPropertyKey = 'download_storage_root';

/// SQLite `properties` key storing a JSON list of previously approved external
/// download root paths so downloads kept on other volumes remain readable and
/// unmounted SD cards can be detected cleanly.
const String downloadStorageKnownRootsPropertyKey =
    'download_storage_known_roots';

const String _downloadsSubdirName = 'downloads';
const String _propertiesTable = 'properties';
const String _downloadsTable = 'downloads';
const String _downloadPagesTable = 'download_pages';
const MethodChannel _platformChannel = MethodChannel('methods');
const int _defaultMigrationSafetyMarginBytes = 16 * 1024 * 1024;

/// Represents an available app-specific download storage volume.
class DownloadStorageVolume {
  final String id;
  final String label;
  final String rootPath;
  final int totalBytes;
  final int availableBytes;
  final bool writable;
  final bool isInternal;
  final bool isRemovable;
  final bool isMounted;

  const DownloadStorageVolume({
    required this.id,
    required this.label,
    required this.rootPath,
    required this.totalBytes,
    required this.availableBytes,
    required this.writable,
    required this.isInternal,
    required this.isRemovable,
    this.isMounted = true,
  });

  String get downloadsPath =>
      p.normalize(p.join(rootPath, _downloadsSubdirName));

  double get usedFraction {
    if (totalBytes <= 0) {
      return 0.0;
    }
    final used = (totalBytes - availableBytes).clamp(0, totalBytes);
    return used / totalBytes;
  }
}

/// Progress snapshot emitted during download migration between volumes.
class DownloadMigrationProgress {
  final int completedComics;
  final int totalComics;
  final int copiedBytes;
  final int totalBytes;

  const DownloadMigrationProgress({
    required this.completedComics,
    required this.totalComics,
    required this.copiedBytes,
    required this.totalBytes,
  });

  double get fraction {
    if (totalBytes > 0) {
      return (copiedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalComics > 0) {
      return (completedComics / totalComics).clamp(0.0, 1.0);
    }
    return 0.0;
  }
}

/// Outcome returned after switching download storage volumes.
class DownloadMigrationResult {
  final DownloadStorageVolume targetVolume;
  final bool movedFiles;
  final int migratedComics;
  final int migratedBytes;

  const DownloadMigrationResult({
    required this.targetVolume,
    required this.movedFiles,
    required this.migratedComics,
    required this.migratedBytes,
  });
}

/// Represents a validated downloads root directory on internal or mounted
/// external storage.
class ApprovedDownloadsRootEntry {
  final String rawDownloadsDir;
  final String resolvedDownloadsDir;

  const ApprovedDownloadsRootEntry({
    required this.rawDownloadsDir,
    required this.resolvedDownloadsDir,
  });
}

/// Resolved storage boundary information for internal and mounted external
/// download roots.
class ResolvedDownloadsStorageBounds {
  final String canonicalDataDir;
  final String rawInternalDownloadsDir;
  final String resolvedInternalDownloadsDir;
  final bool internalRootEscaped;
  final List<ApprovedDownloadsRootEntry> approvedRoots;

  const ResolvedDownloadsStorageBounds({
    required this.canonicalDataDir,
    required this.rawInternalDownloadsDir,
    required this.resolvedInternalDownloadsDir,
    required this.internalRootEscaped,
    required this.approvedRoots,
  });
}

final RegExp _downloadPathControlCharsPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _downloadPathSplitPattern = RegExp(r'[/\\]');

/// Resolves and validates internal and mounted external download storage roots.
Future<ResolvedDownloadsStorageBounds> resolveDownloadsStorageBounds({
  String? fallbackDataDirPath,
}) async {
  final basePath = fallbackDataDirPath ?? dataDir.path;
  final rootDir = Directory(basePath);
  final rawDataDir = p.normalize(rootDir.absolute.path);
  final canonicalDataDir = p.normalize(await rootDir.resolveSymbolicLinks());
  final rawInternalDownloadsDir = p.normalize(
    p.join(rawDataDir, _downloadsSubdirName),
  );
  final canonicalInternalDownloadsDir = p.normalize(
    p.join(canonicalDataDir, _downloadsSubdirName),
  );

  final approvedRoots = <ApprovedDownloadsRootEntry>[];
  var resolvedInternalDownloadsDir = canonicalInternalDownloadsDir;
  var internalRootEscaped = false;

  final internalType = await FileSystemEntity.type(
    canonicalInternalDownloadsDir,
    followLinks: false,
  );
  if (internalType == FileSystemEntityType.directory) {
    final resolvedInternal = p.normalize(
      await Directory(canonicalInternalDownloadsDir).resolveSymbolicLinks(),
    );
    if (!p.isWithin(canonicalDataDir, resolvedInternal)) {
      internalRootEscaped = true;
    } else {
      resolvedInternalDownloadsDir = resolvedInternal;
      approvedRoots.add(
        ApprovedDownloadsRootEntry(
          rawDownloadsDir: rawInternalDownloadsDir,
          resolvedDownloadsDir: resolvedInternal,
        ),
      );
    }
  }

  for (final candidateDirPath in approvedDownloadsDirPaths(
    fallbackDataDirPath: basePath,
  )) {
    final normCandidate = p.normalize(candidateDirPath);
    if (normCandidate == rawInternalDownloadsDir ||
        normCandidate == canonicalInternalDownloadsDir) {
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
        p.join(canonicalParent, _downloadsSubdirName),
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
        ApprovedDownloadsRootEntry(
          rawDownloadsDir: normCandidate,
          resolvedDownloadsDir: resolvedExt,
        ),
      );
    } catch (_) {
      // Unmounted or inaccessible external volume; skip gracefully.
    }
  }

  return ResolvedDownloadsStorageBounds(
    canonicalDataDir: canonicalDataDir,
    rawInternalDownloadsDir: rawInternalDownloadsDir,
    resolvedInternalDownloadsDir: resolvedInternalDownloadsDir,
    internalRootEscaped: internalRootEscaped,
    approvedRoots: List<ApprovedDownloadsRootEntry>.unmodifiable(approvedRoots),
  );
}

/// Returns `true` when [trimmedPath] is empty or contains ASCII control chars.
bool hasDisallowedDownloadPathChars(String trimmedPath) {
  return trimmedPath.isEmpty ||
      _downloadPathControlCharsPattern.hasMatch(trimmedPath);
}

/// Returns `true` when [trimmedPath] contains any `..` traversal segment.
bool hasDownloadPathTraversalSegment(String trimmedPath) {
  return trimmedPath
      .split(_downloadPathSplitPattern)
      .any((segment) => segment == '..');
}

/// Normalizes a trimmed download path relative to [canonicalDataDir] when
/// non-absolute, or directly when absolute.
({bool isAbsolute, String candidatePath}) normalizeDownloadCandidatePath(
  String trimmedPath, {
  required String canonicalDataDir,
}) {
  final isAbsolute = p.isAbsolute(trimmedPath);
  final candidatePath = isAbsolute
      ? p.normalize(trimmedPath)
      : p.normalize(p.join(canonicalDataDir, trimmedPath));
  return (isAbsolute: isAbsolute, candidatePath: candidatePath);
}

/// Pre-resolution containment check for a normalized download [candidatePath].
bool isDownloadCandidatePathWithinBounds(
  String candidatePath, {
  required bool isAbsolute,
  required ResolvedDownloadsStorageBounds bounds,
  bool relativeMustBeInternal = false,
}) {
  if (isAbsolute) {
    return bounds.approvedRoots.any(
      (entry) =>
          p.isWithin(entry.resolvedDownloadsDir, candidatePath) ||
          p.isWithin(entry.rawDownloadsDir, candidatePath),
    );
  }
  if (relativeMustBeInternal) {
    return p.isWithin(bounds.resolvedInternalDownloadsDir, candidatePath);
  }
  return bounds.approvedRoots.any(
    (entry) => p.isWithin(entry.resolvedDownloadsDir, candidatePath),
  );
}

/// Post-resolution containment check for a canonicalized file path against
/// [approvedRoots].
bool isResolvedDownloadPathWithinApprovedRoots(
  String canonicalFilePath,
  List<ApprovedDownloadsRootEntry> approvedRoots,
) {
  return approvedRoots.any(
    (entry) => p.isWithin(entry.resolvedDownloadsDir, canonicalFilePath),
  );
}

/// Domain error thrown when a download storage volume operation cannot proceed.
class DownloadStorageException implements Exception {
  final String message;
  final Object? cause;

  const DownloadStorageException(this.message, {this.cause});

  @override
  String toString() => cause == null
      ? 'DownloadStorageException: $message'
      : 'DownloadStorageException: $message ($cause)';
}

/// Notifies listeners whenever the active download storage volume changes.
final ValueNotifier<int> downloadStorageRevisionNotifier = ValueNotifier<int>(
  0,
);

/// Whether the currently configured external download volume is missing or
/// unmounted (e.g. SD card removed).
final ValueNotifier<bool> activeDownloadVolumeMissingNotifier =
    ValueNotifier<bool>(false);

String? _configuredExternalRoot;
final Set<String> _knownExternalRoots = <String>{};
final Set<String> _mountedExternalRoots = <String>{};
List<DownloadStorageVolume> _cachedVolumes = const <DownloadStorageVolume>[];
bool _downloadStorageInitialized = false;
void Function()? _onDownloadStorageRootChanged;

Future<List<Map<String, dynamic>>> Function()? _volumesProviderForTest;
int? _migrationSafetyMarginBytesForTest;

/// Registers a callback invoked whenever the active download root or approved
/// roots change (used by `offline.dart` to invalidate its validated root cache).
void registerDownloadStorageRootChangeListener(void Function()? listener) {
  _onDownloadStorageRootChanged = listener;
}

/// Overrides native volume enumeration in unit and widget tests.
@visibleForTesting
void setDownloadStorageVolumesProviderForTest(
  Future<List<Map<String, dynamic>>> Function()? provider,
) {
  _volumesProviderForTest = provider;
}

/// Overrides the free-space safety margin in migration tests.
@visibleForTesting
void setMigrationSafetyMarginBytesForTest(int? bytes) {
  _migrationSafetyMarginBytesForTest = bytes;
}

/// Resets in-memory download storage state (called on storage close and tests).
void resetDownloadStorageRuntimeState() {
  _configuredExternalRoot = null;
  _knownExternalRoots.clear();
  _mountedExternalRoots.clear();
  _cachedVolumes = const <DownloadStorageVolume>[];
  _downloadStorageInitialized = false;
  activeDownloadVolumeMissingNotifier.value = false;
  _onDownloadStorageRootChanged?.call();
}

/// Resets both runtime state and test overrides.
@visibleForTesting
void resetDownloadStorageForTest() {
  _volumesProviderForTest = null;
  _migrationSafetyMarginBytesForTest = null;
  resetDownloadStorageRuntimeState();
}

String? get configuredExternalDownloadRoot => _configuredExternalRoot;

bool get isActiveDownloadVolumeMissing =>
    activeDownloadVolumeMissingNotifier.value;

String _normalizeRootPath(String rawPath) {
  return p.normalize(rawPath.trim());
}

String _internalRootPath([String? fallbackDataDirPath]) {
  final path = fallbackDataDirPath ?? dataDir.path;
  return _normalizeRootPath(path);
}

/// Returns the active downloads directory (`<activeRoot>/downloads`).
///
/// Always uses internal `[dataDir]/downloads` when no external root is
/// configured.
String activeDownloadsDirPath({String? fallbackDataDirPath}) {
  final externalRoot = _configuredExternalRoot;
  if (externalRoot != null && externalRoot.isNotEmpty) {
    return p.normalize(p.join(externalRoot, _downloadsSubdirName));
  }
  return p.normalize(
    p.join(_internalRootPath(fallbackDataDirPath), _downloadsSubdirName),
  );
}

/// Returns true when the currently active download volume is mounted and
/// writable (always true for internal storage).
Future<bool> isActiveDownloadVolumeAvailable({
  String? fallbackDataDirPath,
}) async {
  final externalRoot = _configuredExternalRoot;
  if (externalRoot == null || externalRoot.isEmpty) {
    return true;
  }
  try {
    final exists = await Directory(externalRoot).exists();
    activeDownloadVolumeMissingNotifier.value = !exists;
    return exists;
  } catch (_) {
    activeDownloadVolumeMissingNotifier.value = true;
    return false;
  }
}

/// Returns all approved download root directories (`<root>/downloads`),
/// starting with internal storage followed by any mounted approved external
/// volumes.
List<String> approvedDownloadsDirPaths({String? fallbackDataDirPath}) {
  final seen = <String>{};
  final result = <String>[];

  void addRoot(String rootPath) {
    final normalized = _normalizeRootPath(rootPath);
    if (normalized.isEmpty) {
      return;
    }
    final downloadsDir = p.normalize(p.join(normalized, _downloadsSubdirName));
    if (seen.add(downloadsDir)) {
      result.add(downloadsDir);
    }
  }

  addRoot(_internalRootPath(fallbackDataDirPath));

  final externalCandidates = <String>{
    if (_configuredExternalRoot != null && _configuredExternalRoot!.isNotEmpty)
      _configuredExternalRoot!,
    ..._mountedExternalRoots,
    ..._knownExternalRoots,
  };
  for (final root in externalCandidates) {
    try {
      if (Directory(root).existsSync()) {
        addRoot(root);
      }
    } catch (_) {
      // Unmounted or inaccessible volume: skip without throwing.
    }
  }
  return result;
}

/// Returns `true` when [rawPath] points to a downloaded file on an external
/// storage volume that is currently unmounted or missing.
///
/// Never returns `true` for empty paths or files located inside internal
/// `dataDir`.
bool isDownloadPathOnUnavailableVolume(
  String rawPath, {
  String? fallbackDataDirPath,
}) {
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty || !p.isAbsolute(trimmed)) {
    return false;
  }
  String internalRoot;
  try {
    internalRoot = _internalRootPath(fallbackDataDirPath);
  } catch (_) {
    return false;
  }
  final normalized = p.normalize(trimmed);
  final internalDownloads = p.normalize(
    p.join(internalRoot, _downloadsSubdirName),
  );
  if (p.isWithin(internalDownloads, normalized) ||
      p.isWithin(internalRoot, normalized)) {
    return false;
  }

  // Check against known/configured external roots first.
  final externalRoots = <String>{
    if (_configuredExternalRoot != null && _configuredExternalRoot!.isNotEmpty)
      _configuredExternalRoot!,
    ..._knownExternalRoots,
  };
  for (final root in externalRoots) {
    final normRoot = _normalizeRootPath(root);
    if (normRoot.isEmpty) {
      continue;
    }
    if (p.isWithin(normRoot, normalized)) {
      try {
        return !Directory(normRoot).existsSync();
      } catch (_) {
        return true;
      }
    }
  }

  // Fallback for an external path whose root is not mounted at startup:
  // if the file itself does not exist and its ancestor `downloads` directory
  // does not exist either, treat the volume as unavailable.
  try {
    if (File(normalized).existsSync()) {
      return false;
    }
    var current = p.dirname(normalized);
    for (var depth = 0; depth < 4; depth++) {
      if (p.basename(current) == _downloadsSubdirName) {
        final parentRoot = p.dirname(current);
        return !Directory(parentRoot).existsSync();
      }
      final next = p.dirname(current);
      if (next == current) {
        break;
      }
      current = next;
    }
  } catch (_) {
    return true;
  }
  return false;
}

/// Loads persisted download storage root & known roots from SQLite `properties`
/// and refreshes mounted volumes on Android without throwing or deleting rows
/// when an SD card is unmounted.
Future<void> initDownloadStorageLocation() async {
  try {
    final savedRoot = (await readProperty(
      downloadStorageRootPropertyKey,
    )).trim();
    final savedKnownRaw = (await readProperty(
      downloadStorageKnownRootsPropertyKey,
    )).trim();

    _knownExternalRoots.clear();
    if (savedKnownRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedKnownRaw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is String && item.trim().isNotEmpty) {
              _knownExternalRoots.add(_normalizeRootPath(item));
            }
          }
        }
      } catch (_) {
        // Ignore malformed JSON gracefully.
      }
    }

    if (savedRoot.isNotEmpty) {
      final normalized = _normalizeRootPath(savedRoot);
      final internalRoot = _internalRootPath();
      if (normalized == internalRoot) {
        _configuredExternalRoot = null;
      } else {
        _configuredExternalRoot = normalized;
        _knownExternalRoots.add(normalized);
      }
    } else {
      _configuredExternalRoot = null;
    }

    await listDownloadStorageVolumes(refresh: true);
    await isActiveDownloadVolumeAvailable();
    _downloadStorageInitialized = true;
    _onDownloadStorageRootChanged?.call();
  } catch (error) {
    debugPrint('Download storage location init failed: ${error.runtimeType}');
  }
}

/// Queries mounted app-specific storage volumes on Android (or test override).
///
/// On non-Android platforms (without a test override), returns a single
/// internal volume so the volume selector stays hidden.
Future<List<DownloadStorageVolume>> listDownloadStorageVolumes({
  bool refresh = true,
}) async {
  if (!refresh && _cachedVolumes.isNotEmpty) {
    return _cachedVolumes;
  }

  final internalRoot = _internalRootPath();
  final rawList = await _fetchNativeVolumeMaps();

  final volumes = <DownloadStorageVolume>[];
  final seenIds = <String>{};
  _mountedExternalRoots.clear();

  for (final item in rawList) {
    final isInternal = item['isInternal'] == true;
    final rawPath = (item['path'] as String? ?? '').trim();
    final rootPath = isInternal
        ? internalRoot
        : (rawPath.isEmpty ? '' : _normalizeRootPath(rawPath));
    if (rootPath.isEmpty) {
      continue;
    }
    final id = isInternal ? 'internal' : rootPath;
    if (!seenIds.add(id)) {
      continue;
    }
    final label = (item['label'] as String? ?? '').trim();
    final totalBytes = (item['totalBytes'] as num?)?.toInt() ?? 0;
    final availableBytes = (item['availableBytes'] as num?)?.toInt() ?? 0;
    final writable = item['writable'] != false;
    final isRemovable = item['isRemovable'] == true;

    if (!isInternal) {
      _mountedExternalRoots.add(rootPath);
    }

    volumes.add(
      DownloadStorageVolume(
        id: id,
        label: label.isEmpty
            ? (isInternal ? '内部存储' : (isRemovable ? 'SD 卡' : '外部存储'))
            : label,
        rootPath: rootPath,
        totalBytes: totalBytes < 0 ? 0 : totalBytes,
        availableBytes: availableBytes < 0 ? 0 : availableBytes,
        writable: writable,
        isInternal: isInternal,
        isRemovable: isRemovable,
        isMounted: true,
      ),
    );
  }

  if (volumes.isEmpty) {
    volumes.add(
      DownloadStorageVolume(
        id: 'internal',
        label: '内部存储',
        rootPath: internalRoot,
        totalBytes: 0,
        availableBytes: 0,
        writable: true,
        isInternal: true,
        isRemovable: false,
        isMounted: true,
      ),
    );
  }

  _cachedVolumes = List<DownloadStorageVolume>.unmodifiable(volumes);
  if (_configuredExternalRoot != null) {
    final mounted =
        _mountedExternalRoots.contains(_configuredExternalRoot) ||
        Directory(_configuredExternalRoot!).existsSync();
    activeDownloadVolumeMissingNotifier.value = !mounted;
  } else {
    activeDownloadVolumeMissingNotifier.value = false;
  }
  _onDownloadStorageRootChanged?.call();
  return _cachedVolumes;
}

Future<List<Map<String, dynamic>>> _fetchNativeVolumeMaps() async {
  final testProvider = _volumesProviderForTest;
  if (testProvider != null) {
    return testProvider();
  }
  if (!Platform.isAndroid) {
    return const <Map<String, dynamic>>[];
  }
  try {
    final raw = await _platformChannel.invokeMethod<List<dynamic>>(
      'androidGetDownloadVolumes',
    );
    if (raw == null) {
      return const <Map<String, dynamic>>[];
    }
    final result = <Map<String, dynamic>>[];
    for (final entry in raw) {
      if (entry is Map) {
        result.add(entry.map((k, v) => MapEntry('$k', v)));
      }
    }
    return result;
  } on MissingPluginException {
    return const <Map<String, dynamic>>[];
  } on PlatformException {
    return const <Map<String, dynamic>>[];
  }
}

/// Returns the currently active [DownloadStorageVolume] from [volumes].
///
/// If the persisted external volume is currently unmounted, synthesizes an
/// unmounted placeholder volume so UI can display a clear status.
DownloadStorageVolume resolveActiveDownloadVolume(
  List<DownloadStorageVolume> volumes,
) {
  final configured = _configuredExternalRoot;
  if (configured == null || configured.isEmpty) {
    for (final v in volumes) {
      if (v.isInternal) {
        return v;
      }
    }
    return volumes.first;
  }
  for (final v in volumes) {
    if (!v.isInternal && _normalizeRootPath(v.rootPath) == configured) {
      return v;
    }
  }
  return DownloadStorageVolume(
    id: configured,
    label: 'SD 卡（未挂载）',
    rootPath: configured,
    totalBytes: 0,
    availableBytes: 0,
    writable: false,
    isInternal: false,
    isRemovable: true,
    isMounted: false,
  );
}

/// Calculates total disk usage (in bytes) of downloaded comics stored on a
/// specific [volume].
Future<int> volumeDownloadsSizeBytes(DownloadStorageVolume volume) async {
  if (!volume.isMounted) {
    return 0;
  }
  final dir = Directory(volume.downloadsPath);
  if (!await dir.exists()) {
    return 0;
  }
  return _computeDirectoryBytes(dir);
}

Future<int> _computeDirectoryBytes(Directory dir) async {
  var total = 0;
  try {
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return total;
}

/// Switches the active download storage volume to [target].
///
/// - Always invokes [pauseActiveDownloads] before mutating settings or files.
/// - When [moveExisting] is `false`, leaves existing downloads untouched and
///   readable while routing future downloads to [target].
/// - When [moveExisting] is `true`, verifies free space, copies each comic
///   atomically into a staging directory, verifies file sizes, updates SQLite
///   paths inside a single transaction, persists the new root, and removes
///   source files only after commit succeeds. Rolls back cleanly on any error.
Future<DownloadMigrationResult> switchDownloadStorageVolume({
  required DownloadStorageVolume target,
  required bool moveExisting,
  Future<void> Function()? pauseActiveDownloads,
  void Function(DownloadMigrationProgress progress)? onProgress,
  @visibleForTesting
  Future<void> Function(File source, File destination)? copyFileForTest,
  @visibleForTesting Future<void> Function()? afterDbCommitForTest,
}) async {
  if (!_downloadStorageInitialized) {
    await initDownloadStorageLocation();
  }

  if (pauseActiveDownloads != null) {
    await pauseActiveDownloads();
  }

  if (!target.isMounted || !target.writable) {
    throw const DownloadStorageException('目标存储位置不可写入或未挂载，请检查 SD 卡状态。');
  }

  final targetRoot = target.isInternal
      ? _internalRootPath()
      : _normalizeRootPath(target.rootPath);
  final targetDownloadsDir = Directory(
    p.normalize(p.join(targetRoot, _downloadsSubdirName)),
  );
  try {
    if (!await targetDownloadsDir.exists()) {
      await targetDownloadsDir.create(recursive: true);
    }
  } catch (e) {
    throw DownloadStorageException('无法创建目标下载目录，请检查存储权限。', cause: e);
  }

  if (!moveExisting) {
    await _persistActiveRoot(target);
    return DownloadMigrationResult(
      targetVolume: target,
      movedFiles: false,
      migratedComics: 0,
      migratedBytes: 0,
    );
  }

  // Collect all comic directories across other approved mounted roots.
  final canonicalTargetDownloads = p.normalize(
    await targetDownloadsDir.resolveSymbolicLinks(),
  );
  final sourceRoots = approvedDownloadsDirPaths().where((dirPath) {
    try {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) {
        return false;
      }
      final canonical = p.normalize(dir.resolveSymbolicLinksSync());
      return canonical != canonicalTargetDownloads;
    } catch (_) {
      return false;
    }
  }).toList();

  final tasks = <_ComicMigrationTask>[];
  var totalBytes = 0;

  for (final srcDownloadsPath in sourceRoots) {
    final srcDownloadsDir = Directory(srcDownloadsPath);
    try {
      await for (final entity in srcDownloadsDir.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final comicId = int.tryParse(p.basename(entity.path));
        if (comicId == null || comicId <= 0) {
          continue;
        }
        final files = <_FileCopyEntry>[];
        var comicBytes = 0;
        await for (final sub in entity.list(
          recursive: true,
          followLinks: false,
        )) {
          if (sub is File) {
            final len = await sub.length();
            final relPath = p.relative(sub.path, from: entity.path);
            files.add(
              _FileCopyEntry(source: sub, relativePath: relPath, size: len),
            );
            comicBytes += len;
          }
        }
        if (files.isEmpty) {
          continue;
        }
        tasks.add(
          _ComicMigrationTask(
            comicId: comicId,
            sourceDir: entity,
            files: files,
            totalBytes: comicBytes,
          ),
        );
        totalBytes += comicBytes;
      }
    } catch (e) {
      throw DownloadStorageException('扫描现有下载目录失败。', cause: e);
    }
  }

  final safetyMargin =
      _migrationSafetyMarginBytesForTest ?? _defaultMigrationSafetyMarginBytes;
  if (target.totalBytes > 0 &&
      target.availableBytes < totalBytes + safetyMargin) {
    throw const DownloadStorageException('目标存储卷可用空间不足，无法迁移现有下载。');
  }

  if (tasks.isEmpty) {
    await _persistActiveRoot(target);
    return DownloadMigrationResult(
      targetVolume: target,
      movedFiles: true,
      migratedComics: 0,
      migratedBytes: 0,
    );
  }

  final nextRootValue = target.isInternal
      ? ''
      : _normalizeRootPath(target.rootPath);
  final nextKnownRoots = Set<String>.from(_knownExternalRoots);
  if (!target.isInternal && nextRootValue.isNotEmpty) {
    nextKnownRoots.add(nextRootValue);
  }
  final nextKnownRootsJson = jsonEncode(nextKnownRoots.toList()..sort());
  var dbCommitted = false;

  final runTag = DateTime.now().microsecondsSinceEpoch;
  final stagedToFinal =
      <({Directory staged, Directory finalDir, Directory? backupDir})>[];
  final pathRewrites = <int, ({String oldDirPath, String newDirPath})>{};
  final createdDirsForRollback = <Directory>[];
  var copiedBytes = 0;
  var completedComics = 0;

  onProgress?.call(
    DownloadMigrationProgress(
      completedComics: 0,
      totalComics: tasks.length,
      copiedBytes: 0,
      totalBytes: totalBytes,
    ),
  );

  try {
    // Phase 1: Copy all comics into staging directories and verify every file.
    for (final task in tasks) {
      final stagedDir = Directory(
        p.join(targetDownloadsDir.path, '.migrate_tmp_${task.comicId}_$runTag'),
      );
      await stagedDir.create(recursive: true);
      createdDirsForRollback.add(stagedDir);

      for (final fileEntry in task.files) {
        final destFile = File(p.join(stagedDir.path, fileEntry.relativePath));
        await destFile.parent.create(recursive: true);
        if (copyFileForTest != null) {
          await copyFileForTest(fileEntry.source, destFile);
        } else {
          await fileEntry.source.copy(destFile.path);
        }
        final copiedStat = await destFile.stat();
        if (copiedStat.type != FileSystemEntityType.file ||
            copiedStat.size != fileEntry.size) {
          throw DownloadStorageException(
            '迁移校验失败：文件 ${fileEntry.relativePath} 大小不匹配。',
          );
        }
        copiedBytes += fileEntry.size;
        onProgress?.call(
          DownloadMigrationProgress(
            completedComics: completedComics,
            totalComics: tasks.length,
            copiedBytes: copiedBytes,
            totalBytes: totalBytes,
          ),
        );
      }

      final finalDir = Directory(
        p.join(targetDownloadsDir.path, '${task.comicId}'),
      );
      if (await finalDir.exists()) {
        throw DownloadStorageException(
          '目标存储卷已存在漫画 ${task.comicId} 的下载目录，已中止迁移以避免覆盖。',
        );
      }
      stagedToFinal.add((
        staged: stagedDir,
        finalDir: finalDir,
        backupDir: null,
      ));
      pathRewrites[task.comicId] = (
        oldDirPath: p.normalize(task.sourceDir.path),
        newDirPath: p.normalize(finalDir.path),
      );
      completedComics += 1;
      onProgress?.call(
        DownloadMigrationProgress(
          completedComics: completedComics,
          totalComics: tasks.length,
          copiedBytes: copiedBytes,
          totalBytes: totalBytes,
        ),
      );
    }

    // Phase 2: Move staged directories into final comic directories.
    for (final entry in stagedToFinal) {
      await entry.staged.rename(entry.finalDir.path);
      createdDirsForRollback.add(entry.finalDir);
    }

    // Phase 3: Update SQLite cover_path, download_pages.path, and active root
    // properties in one atomic transaction.
    final database = db;
    await database.transaction((txn) async {
      for (final entry in pathRewrites.entries) {
        final comicId = entry.key;
        final oldDir = entry.value.oldDirPath;
        final newDir = entry.value.newDirPath;

        final dlRows = await txn.query(
          _downloadsTable,
          columns: const <String>['cover_path'],
          where: 'id = ?',
          whereArgs: <Object?>[comicId],
          limit: 1,
        );
        if (dlRows.isNotEmpty) {
          final coverPath = (dlRows.first['cover_path'] as String? ?? '')
              .trim();
          final rewrittenCover = _rewritePathPrefix(coverPath, oldDir, newDir);
          if (rewrittenCover != null) {
            await txn.update(
              _downloadsTable,
              <String, Object?>{'cover_path': rewrittenCover},
              where: 'id = ?',
              whereArgs: <Object?>[comicId],
            );
          }
        }

        final pageRows = await txn.query(
          _downloadPagesTable,
          columns: const <String>['page_index', 'path'],
          where: 'comic_id = ?',
          whereArgs: <Object?>[comicId],
        );
        final batch = txn.batch();
        var hasPageUpdates = false;
        for (final row in pageRows) {
          final pagePath = (row['path'] as String? ?? '').trim();
          final rewrittenPage = _rewritePathPrefix(pagePath, oldDir, newDir);
          if (rewrittenPage != null) {
            batch.update(
              _downloadPagesTable,
              <String, Object?>{'path': rewrittenPage},
              where: 'comic_id = ? AND page_index = ?',
              whereArgs: <Object?>[comicId, row['page_index']],
            );
            hasPageUpdates = true;
          }
        }
        if (hasPageUpdates) {
          await batch.commit(noResult: true);
        }
      }

      await txn.insert(_propertiesTable, <String, Object?>{
        'k': downloadStorageRootPropertyKey,
        'v': nextRootValue,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert(_propertiesTable, <String, Object?>{
        'k': downloadStorageKnownRootsPropertyKey,
        'v': nextKnownRootsJson,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    dbCommitted = true;

    // Phase 4: Sync in-memory property cache & broadcast listeners after commit.
    await afterDbCommitForTest?.call();
    await writeProperties(<String, String>{
      downloadStorageRootPropertyKey: nextRootValue,
      downloadStorageKnownRootsPropertyKey: nextKnownRootsJson,
    });
    _applyActiveRootMemoryState(target, nextRootValue);
  } catch (error) {
    if (!dbCommitted) {
      // Rollback: remove any staged or moved directories created on target.
      for (final dir in createdDirsForRollback.reversed) {
        try {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        } catch (_) {}
      }
    } else {
      // Phase 3 already committed the new paths and active root in SQLite;
      // never delete target final directories and keep in-memory state aligned.
      _applyActiveRootMemoryState(target, nextRootValue);
    }
    if (error is DownloadStorageException) {
      rethrow;
    }
    throw DownloadStorageException(
      dbCommitted ? '迁移已提交但同步存储状态失败。' : '迁移下载文件失败，已回滚更改。',
      cause: error,
    );
  }

  // Phase 5: Only after DB commit + property save succeed, remove source dirs.
  for (final task in tasks) {
    try {
      if (await task.sourceDir.exists()) {
        await task.sourceDir.delete(recursive: true);
      }
    } catch (_) {
      // Best-effort cleanup of original files after verified commit.
    }
  }

  return DownloadMigrationResult(
    targetVolume: target,
    movedFiles: true,
    migratedComics: tasks.length,
    migratedBytes: copiedBytes,
  );
}

String? _rewritePathPrefix(String rawPath, String oldDir, String newDir) {
  if (rawPath.isEmpty) {
    return null;
  }
  final normalized = p.normalize(rawPath);
  if (p.isWithin(oldDir, normalized)) {
    final rel = p.relative(normalized, from: oldDir);
    return p.normalize(p.join(newDir, rel));
  }
  // Also support legacy relative paths like `downloads/<comicId>/cover.jpg`.
  if (!p.isAbsolute(rawPath)) {
    final internalDownloads = p.normalize(
      p.join(_internalRootPath(), _downloadsSubdirName),
    );
    final resolved = p.normalize(p.join(_internalRootPath(), rawPath));
    if (p.isWithin(oldDir, resolved) &&
        p.isWithin(internalDownloads, resolved)) {
      final rel = p.relative(resolved, from: oldDir);
      return p.normalize(p.join(newDir, rel));
    }
  }
  return null;
}

Future<void> _persistActiveRoot(DownloadStorageVolume target) async {
  final nextRootValue = target.isInternal
      ? ''
      : _normalizeRootPath(target.rootPath);
  final nextKnownRoots = Set<String>.from(_knownExternalRoots);
  if (!target.isInternal && nextRootValue.isNotEmpty) {
    nextKnownRoots.add(nextRootValue);
  }
  await writeProperties(<String, String>{
    downloadStorageRootPropertyKey: nextRootValue,
    downloadStorageKnownRootsPropertyKey: jsonEncode(
      nextKnownRoots.toList()..sort(),
    ),
  });
  _applyActiveRootMemoryState(target, nextRootValue);
}

void _applyActiveRootMemoryState(
  DownloadStorageVolume target,
  String nextRootValue,
) {
  if (!target.isInternal && nextRootValue.isNotEmpty) {
    _knownExternalRoots.add(nextRootValue);
    _mountedExternalRoots.add(nextRootValue);
  }
  _configuredExternalRoot = nextRootValue.isEmpty ? null : nextRootValue;
  activeDownloadVolumeMissingNotifier.value = false;
  _onDownloadStorageRootChanged?.call();
  downloadStorageRevisionNotifier.value += 1;
}

class _FileCopyEntry {
  final File source;
  final String relativePath;
  final int size;

  const _FileCopyEntry({
    required this.source,
    required this.relativePath,
    required this.size,
  });
}

class _ComicMigrationTask {
  final int comicId;
  final Directory sourceDir;
  final List<_FileCopyEntry> files;
  final int totalBytes;

  const _ComicMigrationTask({
    required this.comicId,
    required this.sourceDir,
    required this.files,
    required this.totalBytes,
  });
}
