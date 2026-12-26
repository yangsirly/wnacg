import 'dart:io';

/// Android storage permission required before opening the folder picker for
/// export.
enum AndroidExportStoragePermission {
  /// System API level could not be determined (`sdkInt <= 0`). Fail closed
  /// instead of requesting broad storage access.
  unknownVersion,

  /// Android 10 (API 29) and below.
  legacyStorage,

  /// Android 11 (API 30) and above: uses Storage Access Framework
  /// (`ACTION_OPEN_DOCUMENT_TREE`) with no broad runtime storage permission.
  safScopedStorage,
}

/// Result of requesting a single Android storage permission from the OS.
enum AndroidExportPermissionStatus { granted, denied, permanentlyDenied }

/// Outcome of requesting Android export storage permission.
enum AndroidExportPermissionOutcome {
  granted,
  denied,
  permanentlyDenied,
  unknownVersion,
}

/// Result of validating a chosen export directory path or SAF tree URI before
/// starting export.
enum ExportFolderValidationResult { valid, invalidOrUnsafe, notFound }

/// Selects the required Android storage permission for [sdkInt].
///
/// Android 11 (API 30) and above use Storage Access Framework scoped access
/// instead of requesting `MANAGE_EXTERNAL_STORAGE`. Never escalates to broad
/// storage access when version detection fails (`sdkInt <= 0`).
AndroidExportStoragePermission selectAndroidExportStoragePermission(
  int sdkInt,
) {
  if (sdkInt <= 0) {
    return AndroidExportStoragePermission.unknownVersion;
  }
  if (sdkInt < 30) {
    return AndroidExportStoragePermission.legacyStorage;
  }
  return AndroidExportStoragePermission.safScopedStorage;
}

/// Returns `true` when [sdkInt] should use Android Storage Access Framework
/// (`ACTION_OPEN_DOCUMENT_TREE`) for export instead of legacy storage.
bool shouldUseAndroidSafExport(int sdkInt) => sdkInt >= 30;

AndroidExportPermissionOutcome _outcomeForPermissionStatus(
  AndroidExportPermissionStatus status,
) {
  switch (status) {
    case AndroidExportPermissionStatus.granted:
      return AndroidExportPermissionOutcome.granted;
    case AndroidExportPermissionStatus.denied:
      return AndroidExportPermissionOutcome.denied;
    case AndroidExportPermissionStatus.permanentlyDenied:
      return AndroidExportPermissionOutcome.permanentlyDenied;
  }
}

/// Resolves Android API level (probing once if [cachedSdkInt] is unavailable)
/// and requests only the matching storage permission.
///
/// On Android 11+ (API 30+), returns [AndroidExportPermissionOutcome.granted]
/// without invoking broad all-files storage permission prompts.
/// If version probing fails or returns `<= 0`, returns
/// [AndroidExportPermissionOutcome.unknownVersion] without requesting any
/// storage permission.
Future<AndroidExportPermissionOutcome> requestAndroidExportStoragePermission({
  required int cachedSdkInt,
  required Future<int> Function() readSdkInt,
  required Future<AndroidExportPermissionStatus> Function()
  requestLegacyStorage,
  Future<AndroidExportPermissionStatus> Function()?
  requestManageExternalStorage,
}) async {
  var sdkInt = cachedSdkInt;
  if (sdkInt <= 0) {
    try {
      sdkInt = await readSdkInt();
    } catch (_) {
      sdkInt = 0;
    }
  }

  switch (selectAndroidExportStoragePermission(sdkInt)) {
    case AndroidExportStoragePermission.unknownVersion:
      return AndroidExportPermissionOutcome.unknownVersion;
    case AndroidExportStoragePermission.legacyStorage:
      return _outcomeForPermissionStatus(await requestLegacyStorage());
    case AndroidExportStoragePermission.safScopedStorage:
      return AndroidExportPermissionOutcome.granted;
  }
}

/// Returns `true` when [value] is a syntactically valid Android Storage Access
/// Framework document-tree URI (`content://<authority>/tree/<treeId>`).
bool isAndroidSafTreeUri(String value) {
  if (value.isEmpty ||
      value.trim() != value ||
      !value.startsWith('content://') ||
      value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
    return false;
  }
  final afterScheme = value.substring('content://'.length);
  final slashIndex = afterScheme.indexOf('/');
  if (slashIndex <= 0) {
    return false;
  }
  final path = afterScheme.substring(slashIndex);
  return path.startsWith('/tree/') && path.length > '/tree/'.length;
}

/// Accepts only absolute paths inside Android shared storage (the storage
/// volume root itself, such as `/storage/emulated/0`, or any folder below it).
///
/// Rejects empty/whitespace paths, control characters, relative or `.`/`..`
/// traversal segments, backslashes, duplicate slashes, `content://` URIs,
/// filesystem root `/` (returned by the picker for virtual/cloud folders),
/// and app-private/system paths (such as `/data/...` or `/system/...`).
bool isAndroidExportDirectoryPath(String path) {
  if (path.isEmpty ||
      !path.startsWith('/') ||
      path.contains('\\') ||
      path.contains('//') ||
      path.trim() != path ||
      path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
    return false;
  }
  final segments = path.split('/');
  if (segments.any((segment) => segment == '.' || segment == '..')) {
    return false;
  }

  final normalized = path.length > 1 && path.endsWith('/')
      ? path.substring(0, path.length - 1)
      : path;
  if (normalized == '/') {
    return false;
  }

  final primary =
      RegExp(
        r'^/storage/emulated/(?:[0-9]+|legacy)(?:/.+)?$',
      ).hasMatch(normalized) ||
      RegExp(r'^/storage/self/primary(?:/.+)?$').hasMatch(normalized) ||
      RegExp(r'^/(?:sdcard|mnt/sdcard)(?:/.+)?$').hasMatch(normalized) ||
      RegExp(
        r'^/mnt/runtime/(?:default|read|write)/emulated/[0-9]+(?:/.+)?$',
      ).hasMatch(normalized) ||
      RegExp(r'^/mnt/user/[0-9]+/primary(?:/.+)?$').hasMatch(normalized);
  final removable = RegExp(
    r'^/storage/[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}(?:/.+)?$',
  ).hasMatch(normalized);
  return primary || removable;
}

/// Validates a chosen Android export directory path or SAF tree URI
/// syntactically and against the filesystem (or SAF provider), ensuring it
/// exists and its canonical target stays inside Android shared storage.
Future<ExportFolderValidationResult> validateAndroidExportDirectory(
  String folder, {
  Future<bool> Function(String path)? directoryExists,
  Future<String> Function(String path)? resolveSymbolicLinks,
  Future<bool> Function(String treeUri)? checkSafTreeAccess,
}) async {
  if (isAndroidSafTreeUri(folder)) {
    if (checkSafTreeAccess == null) {
      return ExportFolderValidationResult.valid;
    }
    try {
      return (await checkSafTreeAccess(folder))
          ? ExportFolderValidationResult.valid
          : ExportFolderValidationResult.notFound;
    } catch (_) {
      return ExportFolderValidationResult.invalidOrUnsafe;
    }
  }
  if (!isAndroidExportDirectoryPath(folder)) {
    return ExportFolderValidationResult.invalidOrUnsafe;
  }
  final existsCheck =
      directoryExists ?? ((String path) => Directory(path).exists());
  final resolveCheck =
      resolveSymbolicLinks ??
      ((String path) => Directory(path).resolveSymbolicLinks());
  try {
    if (!await existsCheck(folder)) {
      return ExportFolderValidationResult.notFound;
    }
    final resolved = await resolveCheck(folder);
    if (!isAndroidExportDirectoryPath(resolved)) {
      return ExportFolderValidationResult.invalidOrUnsafe;
    }
    return ExportFolderValidationResult.valid;
  } catch (_) {
    return ExportFolderValidationResult.invalidOrUnsafe;
  }
}

/// Validates non-Android (desktop/iOS) export destination strings before
/// starting export.
///
/// Rejects empty/whitespace strings, control characters, relative paths,
/// parent traversal segments (`..`), bare drive letters without a separator
/// (`C:`, which is drive-relative), and the POSIX filesystem root `/`.
/// Windows drive roots such as `E:\` (e.g. a USB drive) stay valid. Android SAF `content://` URIs are passed through so the export
/// backend rejects them with its dedicated guidance error before writing.
bool isSafeNonAndroidExportPath(String path) {
  if (path.isEmpty ||
      path.trim() != path ||
      path.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
    return false;
  }
  if (path.startsWith('content://')) {
    return true;
  }
  if (path == '/' || path == r'\') {
    return false;
  }
  if (RegExp(r'^[A-Za-z]:$').hasMatch(path)) {
    return false;
  }
  final segments = path.split(RegExp(r'[/\\]'));
  if (segments.any((segment) => segment == '..')) {
    return false;
  }
  final isPosixAbsolute = path.startsWith('/') && path.length > 1;
  final isWindowsDrivePath = RegExp(r'^[A-Za-z]:[/\\]').hasMatch(path);
  final isWindowsUncPath = RegExp(r'^\\\\[^\\]+\\[^\\]+').hasMatch(path);
  return isPosixAbsolute || isWindowsDrivePath || isWindowsUncPath;
}
