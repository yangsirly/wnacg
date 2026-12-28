import 'dart:async';

import 'package:flutter/material.dart';
import '../backend/cache.dart' as cache;
import '../basic/commons.dart';
import '../basic/methods.dart';

const _propertyName = "auto_clean";
const _lastCleanPropertyName = "auto_clean_last_at";
const int _neverAutoCleanMs = 0;
const int _defaultAutoCleanMs = 1000 * 3600 * 24 * 7;
const int _startupCleanCooldownMs = 1000 * 3600 * 12;

String autoClean = "$_defaultAutoCleanMs";
int _autoCleanSettingGeneration = 0;
Future<bool>? _activeStartupAutoCleanFuture;

/// In-flight startup or setting-change bounded cache cleanup, if any.
Future<bool>? get activeStartupAutoCleanFuture => _activeStartupAutoCleanFuture;

Map<String, String> _nameMap(BuildContext context) => {
  (1000 * 3600 * 24 * 7).toString(): "一周",
  (1000 * 3600 * 24 * 30).toString(): "一月",
  (1000 * 3600 * 24 * 30 * 12).toString(): "一年",
  "$_neverAutoCleanMs": "永不自动清理",
};

int _parseAutoCleanMs(String raw) {
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed < 0) {
    return _defaultAutoCleanMs;
  }
  return parsed;
}

/// Loads the persisted cache retention window and activates read-time expiry
/// enforcement without scanning `image_cache` on the startup critical path.
Future<void> initAutoCleanConfig() async {
  final generation = ++_autoCleanSettingGeneration;
  // Arm the default 7-day read-time expiry guard before any async I/O so a
  // transient property-read failure never leaves expired cache readable.
  autoClean = "$_defaultAutoCleanMs";
  cache.configureAutoCleanExpireMs(_defaultAutoCleanMs);
  final saved = await methods.loadProperty(k: _propertyName);
  if (generation != _autoCleanSettingGeneration) {
    return;
  }
  final expireMs = _parseAutoCleanMs(saved);
  autoClean = "$expireMs";
  cache.configureAutoCleanExpireMs(expireMs <= 0 ? null : expireMs);
}

/// Runs a single bounded, interruptible cache expiration pass when due.
///
/// Skips disk scanning when automatic cleanup is disabled (`0`), or when a full
/// cleanup already succeeded within the cooldown window (12 hours, capped by
/// the configured retention window) unless [force] is true. Returns `true` only
/// when a full bounded pass completed.
Future<bool> runStartupAutoCleanIfDue({
  bool force = false,
  int? batchSize,
  bool Function()? shouldContinue,
}) {
  final startGeneration = _autoCleanSettingGeneration;
  final expireMs = _parseAutoCleanMs(autoClean);
  if (expireMs <= 0) {
    cache.configureAutoCleanExpireMs(null);
    return Future<bool>.value(false);
  }
  late final Future<bool> run;
  run =
      _runStartupAutoCleanIfDueInternal(
        startGeneration: startGeneration,
        expireMs: expireMs,
        force: force,
        batchSize: batchSize,
        shouldContinue: shouldContinue,
      ).whenComplete(() {
        if (identical(_activeStartupAutoCleanFuture, run)) {
          _activeStartupAutoCleanFuture = null;
        }
      });
  _activeStartupAutoCleanFuture = run;
  return run;
}

Future<bool> _runStartupAutoCleanIfDueInternal({
  required int startGeneration,
  required int expireMs,
  required bool force,
  int? batchSize,
  bool Function()? shouldContinue,
}) async {
  bool generationMatches() => _autoCleanSettingGeneration == startGeneration;
  if (!generationMatches()) {
    return false;
  }
  if (expireMs <= 0) {
    cache.configureAutoCleanExpireMs(null);
    return false;
  }
  cache.configureAutoCleanExpireMs(expireMs);
  if (!force) {
    final nowMs = cache.cacheNowMilliseconds();
    final rawLast = await methods.loadProperty(k: _lastCleanPropertyName);
    if (!generationMatches()) {
      return false;
    }
    final lastAt = int.tryParse(rawLast.trim());
    final cooldownMs = expireMs < _startupCleanCooldownMs
        ? expireMs
        : _startupCleanCooldownMs;
    if (lastAt != null && lastAt <= nowMs && nowMs - lastAt < cooldownMs) {
      return false;
    }
  }
  final completed = await cache.autoCleanStartupBounded(
    expire: expireMs,
    batchSize: batchSize ?? cache.defaultStartupCleanBatchSize,
    shouldContinue: () =>
        generationMatches() && (shouldContinue == null || shouldContinue()),
  );
  if (!completed || !generationMatches()) {
    return false;
  }
  try {
    await methods.saveProperty(
      k: _lastCleanPropertyName,
      v: "${cache.cacheNowMilliseconds()}",
    );
  } catch (_) {
    // Ignore if storage closed cleanly right as cleanup finished.
  }
  return generationMatches();
}

String autoCleanName(BuildContext context) {
  return _nameMap(context)[autoClean] ?? "-";
}

/// Persists a new cache retention setting, updates read-time expiry
/// immediately, and clears cooldown + triggers bounded disk cleanup when the
/// retention period is shortened (including switching from Never to a finite
/// window). Switching to Never (`0`) cancels any active sweep.
Future<void> applyAutoCleanSetting(
  String value, {
  bool triggerCleanupIfShortened = true,
}) async {
  final generation = ++_autoCleanSettingGeneration;
  final savedPrev = await methods.loadProperty(k: _propertyName);
  if (generation != _autoCleanSettingGeneration) {
    return;
  }
  final previousExpireMs = savedPrev.trim().isEmpty
      ? _parseAutoCleanMs(autoClean)
      : _parseAutoCleanMs(savedPrev);
  final nextExpireMs = _parseAutoCleanMs(value);
  final normalized = "$nextExpireMs";
  await methods.saveProperty(k: _propertyName, v: normalized);
  if (generation != _autoCleanSettingGeneration) {
    return;
  }
  autoClean = normalized;
  cache.configureAutoCleanExpireMs(nextExpireMs <= 0 ? null : nextExpireMs);
  final bool shortened =
      nextExpireMs > 0 &&
      (previousExpireMs <= 0 || nextExpireMs < previousExpireMs);
  if (shortened) {
    await methods.saveProperty(k: _lastCleanPropertyName, v: "");
    if (generation != _autoCleanSettingGeneration) {
      return;
    }
    if (triggerCleanupIfShortened) {
      unawaited(
        Future<void>.sync(() async {
          await runStartupAutoCleanIfDue(force: true);
        }).catchError((Object error) {
          debugPrint('Auto clean setting sweep failed: ${error.runtimeType}');
        }),
      );
    }
  }
}

Future<void> chooseAutoClean(BuildContext context) async {
  String? choose = await chooseMapDialog(
    context,
    title: "图片缓存自动清理",
    values: _nameMap(context).map((key, value) => MapEntry(value, key)),
    currentValue: autoClean,
    tips: "选择“永不自动清理”后，图片缓存仍受上方图片缓存上限控制",
  );
  if (choose != null) {
    await applyAutoCleanSetting(choose);
  }
}

Widget autoCleanSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return ListTile(
        title: const Text("图片缓存自动清理"),
        subtitle: Text(autoCleanName(context)),
        onTap: () async {
          await chooseAutoClean(context);
          setState(() {});
        },
      );
    },
  );
}
