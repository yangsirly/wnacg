import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/local_backup.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/methods.dart';

const String autoBackupIntervalProperty = 'auto_backup_interval';
const String autoBackupRetentionProperty = 'auto_backup_retention';
const String autoBackupLastAtProperty = 'auto_backup_last_at';
const String autoBackupSubdirName = 'autobackup';

const List<int> autoBackupRetentionOptions = <int>[2, 5, 10];
const int defaultAutoBackupRetention = 5;

final RegExp _snapshotNamePattern = RegExp(
  r'^wnacg-backup-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})\.json$',
);

/// Supported intervals for on-launch automatic local backups.
enum AutoBackupInterval {
  off('off', '关闭', 0),
  daily('daily', '每天', Duration.millisecondsPerDay),
  every3Days('3days', '每 3 天', 3 * Duration.millisecondsPerDay),
  weekly('weekly', '每周', 7 * Duration.millisecondsPerDay);

  const AutoBackupInterval(this.propertyValue, this.label, this.durationMs);

  final String propertyValue;
  final String label;
  final int durationMs;

  static AutoBackupInterval fromPropertyValue(String raw) {
    final trimmed = raw.trim();
    for (final value in AutoBackupInterval.values) {
      if (value.propertyValue == trimmed) {
        return value;
      }
    }
    return AutoBackupInterval.off;
  }
}

/// Metadata for an app-managed local auto-backup snapshot.
class AutoBackupSnapshotInfo {
  final String fileName;
  final String filePath;
  final DateTime createdAt;
  final int sizeBytes;

  const AutoBackupSnapshotInfo({
    required this.fileName,
    required this.filePath,
    required this.createdAt,
    required this.sizeBytes,
  });
}

AutoBackupInterval _autoBackupInterval = AutoBackupInterval.off;
int _autoBackupRetention = defaultAutoBackupRetention;
int _autoBackupGeneration = 0;
Future<bool>? _activeStartupAutoBackupFuture;
DateTime Function() _clock = DateTime.now;
LocalBackupEngine _defaultEngine = const LocalBackupEngine();

AutoBackupInterval get autoBackupInterval => _autoBackupInterval;
int get autoBackupRetention => _autoBackupRetention;

/// In-flight startup auto-backup task, if any.
Future<bool>? get activeStartupAutoBackupFuture =>
    _activeStartupAutoBackupFuture;

int _parseRetention(String raw) {
  final parsed = int.tryParse(raw.trim());
  if (parsed != null && autoBackupRetentionOptions.contains(parsed)) {
    return parsed;
  }
  return defaultAutoBackupRetention;
}

/// Loads persisted auto-backup interval and retention count from SQLite
/// `properties`. Safe to call on startup or when opening `LocalBackupScreen`.
Future<void> initAutoBackupConfig() async {
  final generation = ++_autoBackupGeneration;
  final rawInterval = await methods.loadProperty(k: autoBackupIntervalProperty);
  final rawRetention = await methods.loadProperty(
    k: autoBackupRetentionProperty,
  );
  if (generation != _autoBackupGeneration) {
    return;
  }
  _autoBackupInterval = AutoBackupInterval.fromPropertyValue(rawInterval);
  _autoBackupRetention = _parseRetention(rawRetention);
}

/// Persists a new on-launch auto-backup interval.
Future<void> setAutoBackupInterval(AutoBackupInterval interval) async {
  final generation = ++_autoBackupGeneration;
  await methods.saveProperty(
    k: autoBackupIntervalProperty,
    v: interval.propertyValue,
  );
  if (generation != _autoBackupGeneration) {
    return;
  }
  _autoBackupInterval = interval;
}

/// Persists a new auto-backup retention count (2, 5, or 10) and immediately
/// prunes older snapshots exceeding the new limit.
Future<void> setAutoBackupRetention(int retention) async {
  if (!autoBackupRetentionOptions.contains(retention)) {
    throw ArgumentError.value(retention, 'retention', '保留份数仅支持 2、5 或 10');
  }
  final generation = ++_autoBackupGeneration;
  await methods.saveProperty(
    k: autoBackupRetentionProperty,
    v: '$retention',
  );
  if (generation != _autoBackupGeneration) {
    return;
  }
  _autoBackupRetention = retention;
  await pruneAutoBackupSnapshots(retention: retention);
}

/// Returns the app-managed `autobackup/` subdirectory inside `storage.dataDir`.
Directory autoBackupDirectory() =>
    Directory(p.join(storage.dataDir.path, autoBackupSubdirName));

/// Runs an on-launch local auto-backup when enabled and due.
///
/// Writes a timestamped JSON snapshot into `autobackup/` under `storage.dataDir`,
/// prunes older snapshots beyond the configured retention count, and persists
/// `auto_backup_last_at`. Returns `true` when a new snapshot was written.
Future<bool> runStartupAutoBackupIfDue({
  bool force = false,
  LocalBackupEngine? engine,
}) {
  final startGeneration = _autoBackupGeneration;
  final interval = _autoBackupInterval;
  final retention = _autoBackupRetention;
  late final Future<bool> run;
  run = _runStartupAutoBackupIfDueInternal(
    startGeneration: startGeneration,
    interval: interval,
    retention: retention,
    force: force,
    engine: engine ?? _defaultEngine,
  ).whenComplete(() {
    if (identical(_activeStartupAutoBackupFuture, run)) {
      _activeStartupAutoBackupFuture = null;
    }
  });
  _activeStartupAutoBackupFuture = run;
  return run;
}

Future<bool> _runStartupAutoBackupIfDueInternal({
  required int startGeneration,
  required AutoBackupInterval interval,
  required int retention,
  required bool force,
  required LocalBackupEngine engine,
}) async {
  bool generationMatches() => _autoBackupGeneration == startGeneration;
  if (!generationMatches()) {
    return false;
  }
  if (!force && interval == AutoBackupInterval.off) {
    return false;
  }
  final now = _clock();
  final nowMs = now.toUtc().millisecondsSinceEpoch;
  if (!force) {
    final rawLast = await methods.loadProperty(k: autoBackupLastAtProperty);
    if (!generationMatches()) {
      return false;
    }
    final lastAt = int.tryParse(rawLast.trim());
    if (lastAt != null &&
        lastAt <= nowMs &&
        nowMs - lastAt < interval.durationMs) {
      return false;
    }
  }

  final bytes = await engine.exportBackup();
  if (!generationMatches()) {
    return false;
  }
  if (bytes.isEmpty || bytes.length > LocalBackupEngine.maxBackupBytes) {
    return false;
  }

  final dir = autoBackupDirectory();
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  final fileName = formatLocalBackupFilename(now);
  final targetPath = p.join(dir.path, fileName);
  final tmpPath = p.join(dir.path, '.$fileName.tmp');
  final tmpFile = File(tmpPath);
  await tmpFile.writeAsBytes(bytes, flush: true);
  await tmpFile.rename(targetPath);

  await pruneAutoBackupSnapshots(retention: retention);

  try {
    await methods.saveProperty(k: autoBackupLastAtProperty, v: '$nowMs');
  } catch (_) {
    // Ignore if storage closed cleanly right as auto-backup finished.
  }
  return generationMatches();
}

/// Deletes the oldest auto-backup snapshots beyond [retention].
Future<void> pruneAutoBackupSnapshots({int? retention}) async {
  final limit = retention ?? _autoBackupRetention;
  if (limit <= 0) return;
  final snapshots = await listAutoBackupSnapshots();
  if (snapshots.length <= limit) return;
  for (final old in snapshots.skip(limit)) {
    try {
      final file = File(old.filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort pruning; never fail startup or settings updates.
    }
  }
}

/// Lists available auto-backup snapshots under `storage.dataDir/autobackup/`,
/// sorted newest-first.
Future<List<AutoBackupSnapshotInfo>> listAutoBackupSnapshots() async {
  final Directory dir;
  try {
    dir = autoBackupDirectory();
  } on StateError {
    return const <AutoBackupSnapshotInfo>[];
  }
  if (!await dir.exists()) {
    return const <AutoBackupSnapshotInfo>[];
  }
  final results = <AutoBackupSnapshotInfo>[];
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    final match = _snapshotNamePattern.firstMatch(name);
    if (match == null) continue;
    try {
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final parsedAt = DateTime(
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
      );
      results.add(
        AutoBackupSnapshotInfo(
          fileName: name,
          filePath: entity.path,
          createdAt: parsedAt,
          sizeBytes: stat.size,
        ),
      );
    } catch (_) {
      // Skip unreadable or vanished entries.
    }
  }
  results.sort((a, b) {
    final byName = b.fileName.compareTo(a.fileName);
    if (byName != 0) return byName;
    return b.createdAt.compareTo(a.createdAt);
  });
  return results;
}

/// Reads an auto-backup snapshot with strict size bounds matching
/// [LocalBackupEngine.maxBackupBytes].
Future<Uint8List> readAutoBackupSnapshotBytes(
  AutoBackupSnapshotInfo snapshot,
) async {
  final type = await FileSystemEntity.type(
    snapshot.filePath,
    followLinks: false,
  );
  if (type != FileSystemEntityType.file) {
    throw const FormatException('自动备份文件不存在或类型无效');
  }
  final file = File(snapshot.filePath);
  final size = await file.length();
  if (size <= 0 || size > LocalBackupEngine.maxBackupBytes) {
    throw const FormatException('自动备份大小无效');
  }
  return file.readAsBytes();
}

/// Formats a byte count into a concise human-readable label.
String formatBackupFileSize(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

@visibleForTesting
void configureAutoBackupForTest({
  DateTime Function()? clock,
  LocalBackupEngine? engine,
  AutoBackupInterval? interval,
  int? retention,
}) {
  _autoBackupGeneration++;
  _activeStartupAutoBackupFuture = null;
  _clock = clock ?? DateTime.now;
  _defaultEngine = engine ?? const LocalBackupEngine();
  if (interval != null) {
    _autoBackupInterval = interval;
  }
  if (retention != null) {
    _autoBackupRetention = retention;
  }
}

@visibleForTesting
void resetAutoBackupForTest() {
  _autoBackupGeneration++;
  _activeStartupAutoBackupFuture = null;
  _clock = DateTime.now;
  _defaultEngine = const LocalBackupEngine();
  _autoBackupInterval = AutoBackupInterval.off;
  _autoBackupRetention = defaultAutoBackupRetention;
}
