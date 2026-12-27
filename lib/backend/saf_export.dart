import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'export_path_policy.dart';
import '../basic/methods.dart';

const String exportDestinationModePropertyKey = 'export_destination_mode_v1';
const String exportDestinationTargetPropertyKey =
    'export_destination_target_v1';
const String exportDestinationLabelPropertyKey = 'export_destination_label_v1';

/// Storage mode of a remembered comic export destination.
enum ExportDestinationMode {
  /// Android Storage Access Framework (`ACTION_OPEN_DOCUMENT_TREE`) URI.
  safTree('saf_tree'),

  /// Direct filesystem directory path (desktop or legacy Android < 11).
  directPath('direct_path');

  final String propertyValue;
  const ExportDestinationMode(this.propertyValue);

  static ExportDestinationMode? fromPropertyValue(String raw) {
    final normalized = raw.trim();
    for (final value in ExportDestinationMode.values) {
      if (value.propertyValue == normalized) {
        return value;
      }
    }
    return null;
  }
}

/// Persisted export destination stored in SQLite `properties`.
class SavedExportDestination {
  final ExportDestinationMode mode;
  final String target;
  final String displayLabel;

  const SavedExportDestination({
    required this.mode,
    required this.target,
    required this.displayLabel,
  });

  bool get isSafTree => mode == ExportDestinationMode.safTree;

  String get readableLabel =>
      formatExportDestinationLabel(target, savedLabel: displayLabel);
}

/// Result returned by `pickTree` on `wnacg/saf_export`.
class SafPickedTree {
  final String treeUri;
  final String displayLabel;

  const SafPickedTree({required this.treeUri, required this.displayLabel});
}

/// Result returned by `checkTreeAccess` on `wnacg/saf_export`.
class SafTreeAccessResult {
  final bool accessible;
  final String? displayLabel;
  final String? reason;

  const SafTreeAccessResult({
    required this.accessible,
    this.displayLabel,
    this.reason,
  });
}

/// Result returned by `beginBatchExport` on `wnacg/saf_export`.
class SafBatchExportSession {
  final String? sessionId;
  final bool accessible;
  final String? displayLabel;
  final String? reason;

  const SafBatchExportSession({
    required this.accessible,
    this.sessionId,
    this.displayLabel,
    this.reason,
  });
}

/// Result returned by `writeFileToTree` on `wnacg/saf_export`.
class SafWriteResult {
  final String documentUri;
  final String fileName;

  const SafWriteResult({required this.documentUri, required this.fileName});
}

/// Abstract bridge to Android's native `wnacg/saf_export` MethodChannel.
abstract class SafExportBridge {
  Future<SafPickedTree?> pickTree({String? previousTreeUri});

  Future<SafTreeAccessResult> checkTreeAccess(String treeUri);

  Future<bool> releaseTree(String treeUri);

  Future<SafBatchExportSession> beginBatchExport(String treeUri);

  Future<void> endBatchExport(String sessionId);

  Future<SafWriteResult> writeFileToTree({
    required String treeUri,
    required String sourcePath,
    required String baseName,
    required String extension,
    required String mimeType,
    required String transferId,
    String? sessionId,
  });

  Future<void> cancelTransfer(String transferId);
}

class _MethodChannelSafExportBridge implements SafExportBridge {
  static const MethodChannel _channel = MethodChannel('wnacg/saf_export');

  const _MethodChannelSafExportBridge();

  @override
  Future<SafPickedTree?> pickTree({String? previousTreeUri}) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'pickTree',
      previousTreeUri == null || previousTreeUri.isEmpty
          ? null
          : <String, Object?>{'previousTreeUri': previousTreeUri},
    );
    if (raw == null) {
      return null;
    }
    final treeUri = (raw['treeUri'] as String?)?.trim() ?? '';
    if (treeUri.isEmpty) {
      return null;
    }
    final label = (raw['displayLabel'] as String?)?.trim() ?? '';
    return SafPickedTree(
      treeUri: treeUri,
      displayLabel: formatExportDestinationLabel(treeUri, savedLabel: label),
    );
  }

  @override
  Future<SafTreeAccessResult> checkTreeAccess(String treeUri) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'checkTreeAccess',
      <String, Object?>{'treeUri': treeUri},
    );
    if (raw == null) {
      return const SafTreeAccessResult(accessible: false, reason: 'not_found');
    }
    final accessible = raw['accessible'] == true;
    final label = (raw['displayLabel'] as String?)?.trim();
    final reason = (raw['reason'] as String?)?.trim();
    return SafTreeAccessResult(
      accessible: accessible,
      displayLabel: label != null && label.isNotEmpty ? label : null,
      reason: reason != null && reason.isNotEmpty ? reason : null,
    );
  }

  @override
  Future<bool> releaseTree(String treeUri) async {
    final released = await _channel.invokeMethod<bool>(
      'releaseTree',
      <String, Object?>{'treeUri': treeUri},
    );
    return released == true;
  }

  @override
  Future<SafBatchExportSession> beginBatchExport(String treeUri) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'beginBatchExport',
      <String, Object?>{'treeUri': treeUri},
    );
    if (raw == null) {
      return const SafBatchExportSession(
        accessible: false,
        reason: 'not_found',
      );
    }
    final accessible = raw['accessible'] == true;
    final sessionId = (raw['sessionId'] as String?)?.trim();
    final label = (raw['displayLabel'] as String?)?.trim();
    final reason = (raw['reason'] as String?)?.trim();
    return SafBatchExportSession(
      accessible: accessible,
      sessionId: sessionId != null && sessionId.isNotEmpty ? sessionId : null,
      displayLabel: label != null && label.isNotEmpty ? label : null,
      reason: reason != null && reason.isNotEmpty ? reason : null,
    );
  }

  @override
  Future<void> endBatchExport(String sessionId) async {
    if (sessionId.isEmpty) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('endBatchExport', <String, Object?>{
        'sessionId': sessionId,
      });
    } catch (_) {
      // Best-effort session cleanup.
    }
  }

  @override
  Future<SafWriteResult> writeFileToTree({
    required String treeUri,
    required String sourcePath,
    required String baseName,
    required String extension,
    required String mimeType,
    required String transferId,
    String? sessionId,
  }) async {
    final args = <String, Object?>{
      'treeUri': treeUri,
      'sourcePath': sourcePath,
      'baseName': baseName,
      'extension': extension,
      'mimeType': mimeType,
      'transferId': transferId,
      if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
    };
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'writeFileToTree',
      args,
    );
    final docUri = (raw?['documentUri'] as String?)?.trim() ?? '';
    final fileName = (raw?['fileName'] as String?)?.trim() ?? '';
    return SafWriteResult(documentUri: docUri, fileName: fileName);
  }

  @override
  Future<void> cancelTransfer(String transferId) async {
    if (transferId.isEmpty) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('cancelTransfer', <String, Object?>{
        'transferId': transferId,
      });
    } catch (_) {
      // Best-effort cancellation signal.
    }
  }
}

const SafExportBridge _defaultSafExportBridge = _MethodChannelSafExportBridge();

@visibleForTesting
SafExportBridge? debugSafExportBridgeOverride;

SafExportBridge get safExportBridge =>
    debugSafExportBridgeOverride ?? _defaultSafExportBridge;

/// Loads the persisted export destination from SQLite `properties`.
/// Returns `null` if none is saved or stored values are incomplete/invalid.
Future<SavedExportDestination?> loadSavedExportDestination() async {
  try {
    final rawMode = await methods.loadProperty(
      k: exportDestinationModePropertyKey,
    );
    final rawTarget = await methods.loadProperty(
      k: exportDestinationTargetPropertyKey,
    );
    final rawLabel = await methods.loadProperty(
      k: exportDestinationLabelPropertyKey,
    );
    final mode = ExportDestinationMode.fromPropertyValue(rawMode);
    final target = rawTarget.trim();
    if (mode == null || target.isEmpty) {
      return null;
    }
    if (mode == ExportDestinationMode.safTree && !isAndroidSafTreeUri(target)) {
      return null;
    }
    return SavedExportDestination(
      mode: mode,
      target: target,
      displayLabel: formatExportDestinationLabel(target, savedLabel: rawLabel),
    );
  } catch (_) {
    return null;
  }
}

/// Persists [destination] in SQLite `properties`.
Future<void> saveExportDestination(SavedExportDestination destination) async {
  final target = destination.target.trim();
  final label = formatExportDestinationLabel(
    target,
    savedLabel: destination.displayLabel,
  );
  await methods.saveProperty(
    k: exportDestinationModePropertyKey,
    v: destination.mode.propertyValue,
  );
  await methods.saveProperty(k: exportDestinationTargetPropertyKey, v: target);
  await methods.saveProperty(k: exportDestinationLabelPropertyKey, v: label);
}

/// Clears the persisted export destination from SQLite `properties`.
Future<void> clearSavedExportDestination() async {
  await methods.saveProperty(k: exportDestinationModePropertyKey, v: '');
  await methods.saveProperty(k: exportDestinationTargetPropertyKey, v: '');
  await methods.saveProperty(k: exportDestinationLabelPropertyKey, v: '');
}

/// Formats a human-readable export folder label so UI never surfaces raw
/// percent-encoded Android `content://` URIs.
String formatExportDestinationLabel(String target, {String? savedLabel}) {
  final cleanedSaved = savedLabel?.trim() ?? '';
  if (cleanedSaved.isNotEmpty && !cleanedSaved.startsWith('content://')) {
    return cleanedSaved;
  }
  final trimmed = target.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (!trimmed.startsWith('content://')) {
    return trimmed;
  }
  const treeMarker = '/tree/';
  final idx = trimmed.indexOf(treeMarker);
  if (idx >= 0) {
    var rawTreeId = trimmed.substring(idx + treeMarker.length);
    final docIdx = rawTreeId.indexOf('/document/');
    if (docIdx >= 0) {
      rawTreeId = rawTreeId.substring(0, docIdx);
    }
    final queryIdx = rawTreeId.indexOf('?');
    if (queryIdx >= 0) {
      rawTreeId = rawTreeId.substring(0, queryIdx);
    }
    String decoded;
    try {
      decoded = Uri.decodeComponent(rawTreeId);
    } catch (_) {
      decoded = rawTreeId;
    }
    final colonIdx = decoded.indexOf(':');
    if (colonIdx >= 0) {
      final volume = decoded.substring(0, colonIdx).trim();
      final relative = decoded.substring(colonIdx + 1).trim();
      final segments = relative
          .split('/')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList(growable: false);
      if (volume.toLowerCase() == 'primary') {
        return segments.isEmpty ? '内部存储' : segments.join(' / ');
      }
      if (volume.isNotEmpty) {
        return segments.isEmpty
            ? volume
            : <String>[volume, ...segments].join(' / ');
      }
    }
    final fallbackSegments = decoded
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (fallbackSegments.isNotEmpty) {
      return fallbackSegments.join(' / ');
    }
  }
  return '已授权文件夹';
}
