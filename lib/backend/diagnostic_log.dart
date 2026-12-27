import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show
        FlutterError,
        FlutterErrorDetails,
        PlatformDispatcher,
        kDebugMode,
        visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/versions.dart';

/// Maximum number of diagnostic entries kept in the local ring buffer.
const int diagnosticLogMaxEntries = 100;

/// Maximum persisted size (in UTF-8 bytes) for the local diagnostic log file.
const int diagnosticLogMaxBytes = 128 * 1024;

/// Maximum stack frames retained per diagnostic entry.
const int diagnosticLogMaxStackFrames = 12;

/// Plain-text filename stored inside the app data directory.
const String diagnosticLogFileName = 'diagnostic_log.txt';

const String _entrySeparator = '\n---\n';

final RegExp _controlCharsPattern = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');
final RegExp _htmlBodyPattern = RegExp(
  r'(?:<!doctype\b|<html\b)[\s\S]*',
  caseSensitive: false,
);
final RegExp _urlInTextPattern = RegExp(
  r'''(?:[a-zA-Z][a-zA-Z0-9+.-]*://|//)[^\s"'<>()\[\]{}]+''',
);
final RegExp _failedHostLookupPattern = RegExp(
  r'''failed host lookup:\s*['"]?[^\s'",)]+['"]?''',
  caseSensitive: false,
);
final RegExp _relativeQueryInTextPattern = RegExp(
  r'''(^|[\s"'(\[])(/[^\s"'<>()\[\]{}?#]+)\?[^\s"'<>()\[\]{}]+''',
);
final RegExp _bearerTokenPattern = RegExp(
  r'\bbearer\s+[^\s,;]+',
  caseSensitive: false,
);
final RegExp _sensitiveHeaderLinePattern = RegExp(
  r'(?<![A-Za-z0-9_-])(set-cookie|cookie|authorization)\s*:\s*[^\r\n]+',
  caseSensitive: false,
);
final RegExp _sensitiveHeaderOrKeyValuePattern = RegExp(
  r'''(?<![A-Za-z0-9_])(set-cookie|cookie|authorization|x-auth-token|phpsessid|wnacg_auth|ipb_member_id|ipb_pass_hash|igneous|cf_clearance|password|passwd|passphrase|secret|token|access_token|refresh_token|auth[_-]?token|session|sid|api[_-]?key|sync[_-]?key|syncKey|cloud[_-]?sync[_-]?key|encryption[_-]?key|private[_-]?key|mnemonic|signature|sig|recovery[_-]?code|recoveryCode|comic[_-]?title|book[_-]?title|title|标题|作品名|漫画名)["']?\s*([:=])\s*(?!\[redacted\](?:[\s&;,\r\n}]|$))(?:"[^"]*"|'[^']*'|[^\s&;,\r\n}]+)''',
  caseSensitive: false,
);
final RegExp _quotedTitleBracketsPattern = RegExp(
  r'《[^》\r\n]{1,120}》|「[^」\r\n]{1,120}」',
);
final RegExp _windowsPathPattern = RegExp(
  r'''[A-Za-z]:[\\/][^\s"'<>()\[\]{}]+''',
);
final RegExp _unixPathPattern = RegExp(
  r'''(?<![A-Za-z0-9_])/(?:data|storage|sdcard|mnt|Users|home|tmp|var|private|opt|root|etc|proc|app)/[^\s"'<>()\[\]{},]+''',
);

/// Redacts sensitive values from diagnostic messages and stack traces so
/// cookies, auth headers, tokens, credentials, URLs, query strings, HTML
/// bodies, comic titles, and local filesystem paths never reach the local log.
String redactDiagnosticText(String raw) {
  if (raw.isEmpty) return '';
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  text = text.replaceAll(_controlCharsPattern, ' ');
  text = text.replaceAll(_htmlBodyPattern, '[redacted-html]');
  text = text.replaceAll(_urlInTextPattern, '[redacted-url]');
  text = text.replaceAll(
    _failedHostLookupPattern,
    'Failed host lookup: [redacted-host]',
  );
  text = text.replaceAllMapped(
    _relativeQueryInTextPattern,
    (Match m) => '${m.group(1)}[redacted-path]',
  );
  text = text.replaceAll(_bearerTokenPattern, 'Bearer [redacted]');
  text = text.replaceAllMapped(
    _sensitiveHeaderLinePattern,
    (Match m) => '${m.group(1)}: [redacted]',
  );
  text = text.replaceAllMapped(
    _sensitiveHeaderOrKeyValuePattern,
    (Match m) => '${m.group(1)}${m.group(2)}[redacted]',
  );
  text = text.replaceAll(_quotedTitleBracketsPattern, '[redacted-title]');
  text = text.replaceAll(_windowsPathPattern, '[redacted-path]');
  text = text.replaceAll(_unixPathPattern, '[redacted-path]');
  return text.trim();
}

String _redactSingleLine(String raw, {int maxLength = 400}) {
  final redacted = redactDiagnosticText(
    raw,
  ).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (redacted.length <= maxLength) {
    return redacted;
  }
  return '${redacted.substring(0, maxLength)}…';
}

List<String> _trimAndRedactStack(
  StackTrace? stack, {
  int maxFrames = diagnosticLogMaxStackFrames,
}) {
  if (stack == null) return const <String>[];
  final lines = stack
      .toString()
      .split(RegExp(r'\r?\n'))
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .take(maxFrames)
      .map((String line) => _redactSingleLine(line, maxLength: 240))
      .where((String line) => line.isNotEmpty)
      .toList(growable: false);
  return lines;
}

/// Local-only bounded ring buffer for redacted crash and error diagnostics.
///
/// Zero network requests or automatic uploads are ever performed. All disk I/O
/// errors are swallowed so logging can never trigger a recursive crash loop.
class DiagnosticLogStore {
  final int maxEntries;
  final int maxBytes;
  final DateTime Function() _now;
  final String Function() _versionProvider;
  final String Function() _platformProvider;

  Directory? _attachedDir;
  final List<String> _entries = <String>[];
  final List<String> _preStorageBuffer = <String>[];
  Future<void>? _writeQueue;

  DiagnosticLogStore({
    this.maxEntries = diagnosticLogMaxEntries,
    this.maxBytes = diagnosticLogMaxBytes,
    DateTime Function()? now,
    String Function()? versionProvider,
    String Function()? platformProvider,
  }) : _now = now ?? (() => DateTime.now().toUtc()),
       _versionProvider = versionProvider ?? currentVersionLabel,
       _platformProvider = platformProvider ?? (() => Platform.operatingSystem);

  bool get isStorageAttached => _attachedDir != null;

  int get entryCount => _entries.length + _preStorageBuffer.length;

  List<String> get entriesSnapshot =>
      List<String>.unmodifiable(<String>[..._entries, ..._preStorageBuffer]);

  String? get logFilePath {
    final dir = _attachedDir;
    if (dir == null) return null;
    return p.join(dir.path, diagnosticLogFileName);
  }

  /// Formats and records an error synchronously in memory, buffering until
  /// storage is ready or scheduling an async bounded disk write once attached.
  void recordError(
    Object error,
    StackTrace? stack, {
    String? source,
    String? contextLabel,
  }) {
    try {
      final entry = _formatEntry(
        error: error,
        stack: stack,
        source: source,
        contextLabel: contextLabel,
      );
      if (_attachedDir == null) {
        _preStorageBuffer.add(entry);
        _enforceBounds(_preStorageBuffer);
        return;
      }
      _entries.add(entry);
      _enforceBounds(_entries);
      _schedulePersist();
    } catch (_) {
      // Never allow diagnostic logging to throw or recurse.
    }
  }

  /// Attaches the local storage directory, loads any existing persisted log
  /// entries, flushes any pre-storage buffered errors, and writes the bounded
  /// ring buffer to disk.
  Future<void> attachStorage({Directory? directory}) async {
    try {
      final targetDir = directory ?? storage.dataDir;
      _attachedDir = targetDir;
      final loaded = await _readEntriesFromDisk(targetDir);
      final combined = <String>[...loaded, ..._entries, ..._preStorageBuffer];
      _preStorageBuffer.clear();
      _entries
        ..clear()
        ..addAll(combined);
      _enforceBounds(_entries);
      await _enqueuePersist();
    } catch (_) {
      // Swallow storage/IO failures; pre-storage entries remain in memory.
    }
  }

  /// Returns the full plain-text export payload, or an empty string when no
  /// entries are stored.
  String exportText() {
    final all = entriesSnapshot;
    if (all.isEmpty) return '';
    return all.join(_entrySeparator);
  }

  /// Clears all in-memory and persisted diagnostic entries.
  Future<void> clear() async {
    _entries.clear();
    _preStorageBuffer.clear();
    final dir = _attachedDir;
    if (dir == null) return;
    Future<void> doDelete() async {
      try {
        final file = File(p.join(dir.path, diagnosticLogFileName));
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // Swallow I/O errors.
      }
    }

    final previous = _writeQueue;
    final next = previous == null
        ? doDelete()
        : previous.then((_) => doDelete());
    _writeQueue = next;
    await next;
    if (identical(_writeQueue, next)) {
      _writeQueue = null;
    }
  }

  /// Waits for any queued background persistence operations to complete.
  Future<void> flush() => _writeQueue ?? Future<void>.value();

  @visibleForTesting
  void resetForTest() {
    _attachedDir = null;
    _entries.clear();
    _preStorageBuffer.clear();
    _writeQueue = null;
  }

  String _formatEntry({
    required Object error,
    StackTrace? stack,
    String? source,
    String? contextLabel,
  }) {
    final timestamp = _now().toUtc().toIso8601String();
    final version = _redactSingleLine(_versionProvider(), maxLength: 64);
    final platform = _redactSingleLine(_platformProvider(), maxLength: 32);
    final typeName = _redactSingleLine('${error.runtimeType}', maxLength: 80);
    final message = _redactSingleLine('$error');
    final frames = _trimAndRedactStack(stack);

    final buffer = StringBuffer()
      ..writeln(
        '[$timestamp] version=$version platform=$platform${source != null && source.isNotEmpty ? ' source=${_redactSingleLine(source, maxLength: 40)}' : ''}',
      )
      ..writeln('type: $typeName');
    if (contextLabel != null && contextLabel.trim().isNotEmpty) {
      buffer.writeln(
        'context: ${_redactSingleLine(contextLabel, maxLength: 160)}',
      );
    }
    buffer.writeln('message: ${message.isEmpty ? '(empty)' : message}');
    if (frames.isNotEmpty) {
      buffer.writeln('stack:');
      for (final frame in frames) {
        buffer.writeln('  $frame');
      }
    }
    return buffer.toString().trimRight();
  }

  void _enforceBounds(List<String> list) {
    while (list.length > maxEntries) {
      list.removeAt(0);
    }
    while (list.length > 1 &&
        utf8.encode(list.join(_entrySeparator)).length > maxBytes) {
      list.removeAt(0);
    }
    if (list.length == 1) {
      final encoded = utf8.encode(list.first);
      if (encoded.length > maxBytes) {
        list[0] = utf8.decode(
          encoded.sublist(0, maxBytes),
          allowMalformed: true,
        );
      }
    }
  }

  void _schedulePersist() {
    unawaited(_enqueuePersist());
  }

  Future<void> _enqueuePersist() {
    final dir = _attachedDir;
    if (dir == null) return Future<void>.value();
    final payload = _entries.join(_entrySeparator);
    Future<void> doWrite() async {
      try {
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final target = File(p.join(dir.path, diagnosticLogFileName));
        if (payload.isEmpty) {
          if (await target.exists()) {
            await target.delete();
          }
          return;
        }
        await target.writeAsString(payload, flush: true);
      } catch (_) {
        // Swallow all I/O failures (disk full, read-only fs, etc.).
      }
    }

    final previous = _writeQueue;
    final next = previous == null ? doWrite() : previous.then((_) => doWrite());
    _writeQueue = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_writeQueue, next)) {
          _writeQueue = null;
        }
      }),
    );
    return next;
  }

  Future<List<String>> _readEntriesFromDisk(Directory dir) async {
    try {
      final file = File(p.join(dir.path, diagnosticLogFileName));
      if (!await file.exists()) {
        return const <String>[];
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const <String>[];
      }
      return raw
          .split(_entrySeparator)
          .map((String part) => part.trim())
          .where((String part) => part.isNotEmpty)
          .toList(growable: true);
    } catch (_) {
      return const <String>[];
    }
  }
}

/// Shared local diagnostic log store used across startup and About settings.
final DiagnosticLogStore diagnosticLog = DiagnosticLogStore();

bool _diagnosticHandlersInstalled = false;

/// Installs global `FlutterError.onError` and `PlatformDispatcher.instance.onError`
/// handlers that record redacted diagnostics into [store] while preserving
/// default debug presentation.
void installDiagnosticErrorHandlers({
  DiagnosticLogStore? store,
  bool forceReinstallForTest = false,
}) {
  if (_diagnosticHandlersInstalled && !forceReinstallForTest) {
    return;
  }
  _diagnosticHandlersInstalled = true;
  final target = store ?? diagnosticLog;
  final previousFlutterErrorHandler = FlutterError.onError;
  final previousPlatformErrorHandler = PlatformDispatcher.instance.onError;

  FlutterError.onError = (FlutterErrorDetails details) {
    target.recordError(
      details.exception,
      details.stack,
      source: 'flutter',
      contextLabel: details.context?.toDescription(),
    );
    if (kDebugMode) {
      if (previousFlutterErrorHandler != null) {
        previousFlutterErrorHandler(details);
      } else {
        FlutterError.presentError(details);
      }
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    target.recordError(error, stack, source: 'platform');
    if (previousPlatformErrorHandler != null) {
      return previousPlatformErrorHandler(error, stack);
    }
    return false;
  };
}

@visibleForTesting
void resetDiagnosticErrorHandlersStateForTest() {
  _diagnosticHandlersInstalled = false;
}
