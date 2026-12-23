// 显示刷新率适配, 仅安卓有效

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import '../basic/commons.dart';
import '../basic/methods.dart';
import 'android_version.dart';

const _propertyName = "androidDisplayMode";

const String androidDisplayModeAuto = "auto";
const String androidDisplayModeSystem = "system";
const String androidDisplayModeHigh = "high";
const String androidDisplayModeHzPrefix = "hz:";

const int _minValidHz = 24;
const int _maxValidHz = 480;
const Duration _nativeChannelTimeout = Duration(seconds: 2);

final RegExp _legacyFpsRegExp = RegExp(
  r'\bfps\s*=\s*([0-9]+(?:\.[0-9]+)?)',
  caseSensitive: false,
);
final RegExp _manualHzRegExp = RegExp(
  r'^(?:hz:)?\s*([0-9]+(?:\.[0-9]+)?)\s*(?:hz)?$',
  caseSensitive: false,
);

enum AndroidDisplayModeKind {
  auto,
  system,
  high,
  manualHz,
}

class AndroidDisplayModeSelection {
  final AndroidDisplayModeKind kind;
  final int? targetHz;
  final bool fromLegacy;

  const AndroidDisplayModeSelection._({
    required this.kind,
    this.targetHz,
    this.fromLegacy = false,
  });

  const AndroidDisplayModeSelection.auto()
      : this._(kind: AndroidDisplayModeKind.auto);

  const AndroidDisplayModeSelection.system()
      : this._(kind: AndroidDisplayModeKind.system);

  const AndroidDisplayModeSelection.high()
      : this._(kind: AndroidDisplayModeKind.high);

  const AndroidDisplayModeSelection.manualHz(
    int hz, {
    bool fromLegacy = false,
  }) : this._(
          kind: AndroidDisplayModeKind.manualHz,
          targetHz: hz,
          fromLegacy: fromLegacy,
        );

  String get canonicalValue {
    switch (kind) {
      case AndroidDisplayModeKind.auto:
        return androidDisplayModeAuto;
      case AndroidDisplayModeKind.system:
        return androidDisplayModeSystem;
      case AndroidDisplayModeKind.high:
        return androidDisplayModeHigh;
      case AndroidDisplayModeKind.manualHz:
        return "$androidDisplayModeHzPrefix${targetHz ?? 60}";
    }
  }

  String get shortLabel {
    switch (kind) {
      case AndroidDisplayModeKind.auto:
        return "智能高刷（默认）";
      case AndroidDisplayModeKind.system:
        return "跟随系统";
      case AndroidDisplayModeKind.high:
        return "同分辨率可用高刷";
      case AndroidDisplayModeKind.manualHz:
        return "${targetHz ?? 60} Hz";
    }
  }

  @override
  bool operator ==(Object other) {
    return other is AndroidDisplayModeSelection &&
        other.kind == kind &&
        other.targetHz == targetHz &&
        other.fromLegacy == fromLegacy;
  }

  @override
  int get hashCode => Object.hash(kind, targetHz, fromLegacy);
}

class AndroidDisplayState {
  final int sdkInt;
  final List<int> supportedHz;
  final double currentHz;
  final int width;
  final int height;
  final bool powerSave;
  final bool reducedMotion;
  final bool arrSupported;
  final String appliedStrategy;
  final double? appliedHz;
  final String requestedMode;

  const AndroidDisplayState({
    this.sdkInt = 0,
    this.supportedHz = const [],
    this.currentHz = 0,
    this.width = 0,
    this.height = 0,
    this.powerSave = false,
    this.reducedMotion = false,
    this.arrSupported = false,
    this.appliedStrategy = "",
    this.appliedHz,
    this.requestedMode = androidDisplayModeAuto,
  });

  int get maxSupportedHz => supportedHz.isEmpty ? 0 : supportedHz.last;

  factory AndroidDisplayState.fromMap(Map<String, dynamic> map) {
    final hzSet = <int>{};
    final rawSupported = map["supportedHz"];
    if (rawSupported is Iterable) {
      for (final item in rawSupported) {
        final hz = _parsePositiveHz(item);
        if (hz != null) {
          hzSet.add(hz);
        }
      }
    }
    final sortedHz = hzSet.toList()..sort();
    final rawApplied = map["appliedHz"];
    double? appliedHz;
    if (rawApplied is num && rawApplied.isFinite && rawApplied > 0) {
      appliedHz = rawApplied.toDouble();
    }
    final rawCurrent = map["currentHz"];
    final currentHz = (rawCurrent is num && rawCurrent.isFinite && rawCurrent > 0)
        ? rawCurrent.toDouble()
        : 0.0;
    final rawRequested = map["requestedMode"];
    final requestedMode = rawRequested is String
        ? parseAndroidDisplayMode(rawRequested).canonicalValue
        : androidDisplayModeAuto;

    return AndroidDisplayState(
      sdkInt: (map["sdkInt"] is num) ? (map["sdkInt"] as num).toInt() : 0,
      supportedHz: List.unmodifiable(sortedHz),
      currentHz: currentHz,
      width: (map["width"] is num) ? (map["width"] as num).toInt() : 0,
      height: (map["height"] is num) ? (map["height"] as num).toInt() : 0,
      powerSave: map["powerSave"] == true,
      reducedMotion: map["reducedMotion"] == true,
      arrSupported: map["arrSupported"] == true,
      appliedStrategy: map["appliedStrategy"] is String
          ? map["appliedStrategy"] as String
          : "",
      appliedHz: appliedHz,
      requestedMode: requestedMode,
    );
  }
}

class AndroidDisplayModePlatformHooks {
  final bool Function() isAndroid;
  final int Function() getAndroidVersion;
  final Future<String> Function(String key) loadProperty;
  final Future<void> Function(String key, String value) saveProperty;
  final Future<Map<String, dynamic>> Function(String mode) setAndroidMode;
  final Future<Map<String, dynamic>> Function() loadAndroidDisplayState;
  final Future<List<String>> Function() loadAndroidModes;
  final Duration nativeTimeout;

  const AndroidDisplayModePlatformHooks({
    required this.isAndroid,
    required this.getAndroidVersion,
    required this.loadProperty,
    required this.saveProperty,
    required this.setAndroidMode,
    required this.loadAndroidDisplayState,
    required this.loadAndroidModes,
    this.nativeTimeout = _nativeChannelTimeout,
  });

  factory AndroidDisplayModePlatformHooks.defaults() {
    return AndroidDisplayModePlatformHooks(
      isAndroid: () => Platform.isAndroid,
      getAndroidVersion: () => androidVersion,
      loadProperty: (key) => methods.loadProperty(k: key),
      saveProperty: (key, value) async {
        await methods.saveProperty(k: key, v: value);
      },
      setAndroidMode: (mode) => methods.setAndroidMode(mode),
      loadAndroidDisplayState: () => methods.loadAndroidDisplayState(),
      loadAndroidModes: () => methods.loadAndroidModes(),
    );
  }
}

AndroidDisplayModePlatformHooks _hooks =
    AndroidDisplayModePlatformHooks.defaults();

String _rawAndroidDisplayMode = "";
AndroidDisplayModeSelection _selection =
    const AndroidDisplayModeSelection.auto();
AndroidDisplayState? _displayState;
int _applyGeneration = 0;
final Set<Future<void>> _activeSyncs = <Future<void>>{};
bool _observerAttached = false;
int _observerAttachCount = 0;
final ValueNotifier<int> _stateRevision = ValueNotifier<int>(0);

class _AndroidDisplayLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _hooks.isAndroid()) {
      unawaited(_scheduleNativeSync(applyMode: true));
    }
  }
}

final _AndroidDisplayLifecycleObserver _lifecycleObserver =
    _AndroidDisplayLifecycleObserver();

AndroidDisplayModeSelection parseAndroidDisplayMode(String? raw) {
  final trimmed = (raw ?? "").trim();
  if (trimmed.isEmpty) {
    return const AndroidDisplayModeSelection.auto();
  }
  switch (trimmed.toLowerCase()) {
    case androidDisplayModeAuto:
    case "smart":
    case "default":
      return const AndroidDisplayModeSelection.auto();
    case androidDisplayModeSystem:
      return const AndroidDisplayModeSelection.system();
    case androidDisplayModeHigh:
    case "max":
      return const AndroidDisplayModeSelection.high();
  }

  final manualMatch = _manualHzRegExp.firstMatch(trimmed);
  if (manualMatch != null) {
    final hz = _parseHzString(manualMatch.group(1));
    if (hz != null) {
      final isCanonical =
          trimmed.toLowerCase().startsWith(androidDisplayModeHzPrefix);
      return AndroidDisplayModeSelection.manualHz(
        hz,
        fromLegacy: !isCanonical,
      );
    }
  }

  final legacyMatch = _legacyFpsRegExp.firstMatch(trimmed);
  if (legacyMatch != null) {
    final hz = _parseHzString(legacyMatch.group(1));
    if (hz != null) {
      return AndroidDisplayModeSelection.manualHz(hz, fromLegacy: true);
    }
  }

  return const AndroidDisplayModeSelection.auto();
}

int? _parseHzString(String? raw) {
  if (raw == null) return null;
  final value = double.tryParse(raw);
  if (value == null || !value.isFinite) return null;
  final rounded = value.round();
  if (rounded < _minValidHz || rounded > _maxValidHz) return null;
  return rounded;
}

int? _parsePositiveHz(Object? raw) {
  if (raw is num && raw.isFinite) {
    final rounded = raw.round();
    if (rounded >= _minValidHz && rounded <= _maxValidHz) {
      return rounded;
    }
    return null;
  }
  if (raw is String) {
    return parseAndroidDisplayMode(raw).targetHz;
  }
  return null;
}

String formatAndroidDisplayModeSubtitle(
  AndroidDisplayModeSelection selection,
  AndroidDisplayState? state,
) {
  final base = selection.shortLabel;
  if (state == null) {
    return base;
  }
  final maxHz = state.maxSupportedHz;
  switch (selection.kind) {
    case AndroidDisplayModeKind.system:
      return base;
    case AndroidDisplayModeKind.auto:
      if (state.powerSave || state.appliedStrategy == "degraded_power_save") {
        return "$base · 省电模式已回退系统";
      }
      if (state.reducedMotion ||
          state.appliedStrategy == "degraded_reduced_motion") {
        return "$base · 减少动画已回退系统";
      }
      if (state.appliedStrategy == "arr_auto") {
        return maxHz > 60
            ? "$base · 自适应刷新率（最高 $maxHz Hz）"
            : "$base · 自适应刷新率";
      }
      if (maxHz > 60) {
        return "$base · 同分辨率最高 $maxHz Hz";
      }
      if (maxHz > 0) {
        return "$base · 当前屏幕仅支持 $maxHz Hz";
      }
      return base;
    case AndroidDisplayModeKind.high:
      if (state.powerSave || state.appliedStrategy == "degraded_power_save") {
        return "$base · 省电模式已回退系统";
      }
      if (state.appliedStrategy == "arr_high") {
        return maxHz > 60
            ? "$base · 自适应高刷（最高 $maxHz Hz）"
            : "$base · 自适应刷新率";
      }
      if (maxHz > 60) {
        return "$base（最高 $maxHz Hz）";
      }
      if (maxHz > 0) {
        return "$base（当前仅支持 $maxHz Hz）";
      }
      return base;
    case AndroidDisplayModeKind.manualHz:
      if (state.powerSave || state.appliedStrategy == "degraded_power_save") {
        return "$base · 省电模式已回退系统";
      }
      if (state.appliedStrategy == "degraded_rate_fallback" &&
          state.appliedHz != null) {
        return "$base · 当前屏幕回退至 ${state.appliedHz!.round()} Hz";
      }
      return base;
  }
}

List<Entity<String>> buildAndroidDisplayModeOptions(
  AndroidDisplayModeSelection currentSelection,
  AndroidDisplayState? state,
) {
  final supportedHz = state?.supportedHz ?? const <int>[];
  final maxHz = state?.maxSupportedHz ?? 0;
  final currentCanonical = currentSelection.canonicalValue;

  String markCurrent(String label, String value) {
    return value == currentCanonical ? "$label（当前）" : label;
  }

  final items = <Entity<String>>[
    Entity(
      markCurrent(
        maxHz > 60 ? "智能高刷（默认，最高 $maxHz Hz）" : "智能高刷（默认）",
        androidDisplayModeAuto,
      ),
      androidDisplayModeAuto,
    ),
    Entity(
      markCurrent("跟随系统", androidDisplayModeSystem),
      androidDisplayModeSystem,
    ),
  ];

  if (maxHz > 60) {
    items.add(
      Entity(
        markCurrent("同分辨率可用高刷（最高 $maxHz Hz）", androidDisplayModeHigh),
        androidDisplayModeHigh,
      ),
    );
  }

  for (final hz in supportedHz) {
    final token = "$androidDisplayModeHzPrefix$hz";
    items.add(Entity(markCurrent("$hz Hz", token), token));
  }

  return items;
}

void _attachLifecycleObserverIfNeeded() {
  if (_observerAttached) return;
  try {
    WidgetsBinding.instance.addObserver(_lifecycleObserver);
    _observerAttached = true;
    _observerAttachCount += 1;
  } catch (_) {
    // No WidgetsBinding initialized in headless unit tests.
  }
}

void _detachLifecycleObserverIfNeeded() {
  if (!_observerAttached) return;
  try {
    WidgetsBinding.instance.removeObserver(_lifecycleObserver);
  } catch (_) {
    // Ignore if binding was torn down.
  }
  _observerAttached = false;
}

void _notifyRevision() {
  _stateRevision.value = _stateRevision.value + 1;
}

/// Initializes Android display refresh rate adaptation without blocking startup.
///
/// Initialization order:
/// 1. Local storage (`ensureStorage`) and `initAndroidVersion()` run first in `InitScreen`.
/// 2. This function reads the saved preference, parses legacy values safely,
///    attaches the app lifecycle observer, and dispatches native synchronization
///    asynchronously so slow/unavailable platform calls cannot block or fail startup.
Future<void> initAndroidDisplayMode() async {
  if (!_hooks.isAndroid()) {
    return;
  }
  try {
    _rawAndroidDisplayMode = await _hooks.loadProperty(_propertyName);
  } catch (error) {
    debugPrint(
      'Failed to load androidDisplayMode property: ${error.runtimeType}',
    );
    _rawAndroidDisplayMode = "";
  }
  _selection = parseAndroidDisplayMode(_rawAndroidDisplayMode);
  _attachLifecycleObserverIfNeeded();
  _notifyRevision();
  // Fire-and-forget serialized native sync to avoid blocking cold startup.
  unawaited(_scheduleNativeSync(applyMode: true));
}

Future<void> _scheduleNativeSync({required bool applyMode}) {
  final generation = _applyGeneration;
  final targetCanonical = _selection.canonicalValue;
  late final Future<void> run;
  run = Future<void>.sync(() async {
    if (!_hooks.isAndroid()) return;
    if (generation != _applyGeneration) return;
    final state = await _syncWithNativeOnce(
      canonicalMode: targetCanonical,
      applyMode: applyMode,
    );
    if (generation != _applyGeneration) return;
    if (state != null) {
      _displayState = state;
      _notifyRevision();
    }
  }).catchError((Object error) {
    debugPrint('Android display mode sync failed: ${error.runtimeType}');
  }).whenComplete(() {
    _activeSyncs.remove(run);
  });
  _activeSyncs.add(run);
  return run;
}

Future<AndroidDisplayState?> _syncWithNativeOnce({
  required String canonicalMode,
  required bool applyMode,
}) async {
  try {
    Map<String, dynamic> map = const {};
    if (applyMode) {
      map = await _hooks
          .setAndroidMode(canonicalMode)
          .timeout(_hooks.nativeTimeout);
    }
    if (map.isEmpty) {
      map = await _hooks
          .loadAndroidDisplayState()
          .timeout(_hooks.nativeTimeout);
    }
    if (map.isNotEmpty) {
      return AndroidDisplayState.fromMap(map);
    }
    final fallbackModes = await _hooks
        .loadAndroidModes()
        .timeout(_hooks.nativeTimeout);
    final hzSet = <int>{};
    for (final raw in fallbackModes) {
      final parsed = parseAndroidDisplayMode(raw);
      if (parsed.kind == AndroidDisplayModeKind.manualHz &&
          parsed.targetHz != null) {
        hzSet.add(parsed.targetHz!);
      }
    }
    if (hzSet.isNotEmpty) {
      final sorted = hzSet.toList()..sort();
      return AndroidDisplayState(
        sdkInt: _hooks.getAndroidVersion(),
        supportedHz: List.unmodifiable(sorted),
        requestedMode: canonicalMode,
      );
    }
  } catch (error) {
    debugPrint('Android display channel error: ${error.runtimeType}');
  }
  return null;
}

Future<void> setAndroidDisplayMode(String mode) async {
  final normalized = parseAndroidDisplayMode(mode);
  final canonical = normalized.canonicalValue;
  _applyGeneration += 1;
  _rawAndroidDisplayMode = canonical;
  _selection = normalized;
  await _hooks.saveProperty(_propertyName, canonical);
  _notifyRevision();
  if (_hooks.isAndroid()) {
    await _scheduleNativeSync(applyMode: true);
  }
}

Future<void> _chooseAndroidDisplayMode(BuildContext context) async {
  if (!_hooks.isAndroid()) {
    return;
  }
  await _scheduleNativeSync(applyMode: false);
  if (!context.mounted) {
    return;
  }
  final options = buildAndroidDisplayModeOptions(_selection, _displayState);
  final selected = await chooseEntity<String>(
    context,
    "安卓屏幕刷新率",
    options,
    tips: "默认智能适配当前分辨率可用高刷并兼顾静态省电；自动遵循系统省电与减少动画设置，不切换屏幕分辨率。",
  );
  if (selected != null) {
    await setAndroidDisplayMode(selected.value);
  }
}

Widget androidDisplayModeSetting() {
  if (_hooks.isAndroid() && _hooks.getAndroidVersion() >= 23) {
    return ValueListenableBuilder<int>(
      valueListenable: _stateRevision,
      builder: (BuildContext context, int _, Widget? _) {
        return ListTile(
          title: const Text("屏幕刷新率(安卓)"),
          subtitle: Text(
            formatAndroidDisplayModeSubtitle(_selection, _displayState),
          ),
          onTap: () async {
            await _chooseAndroidDisplayMode(context);
          },
        );
      },
    );
  }
  return Container();
}

@visibleForTesting
AndroidDisplayModeSelection get currentAndroidDisplayModeSelection =>
    _selection;

@visibleForTesting
String get currentRawAndroidDisplayMode => _rawAndroidDisplayMode;

@visibleForTesting
AndroidDisplayState? get currentAndroidDisplayState => _displayState;

@visibleForTesting
int get androidDisplayModeObserverAttachCountForTest => _observerAttachCount;

@visibleForTesting
Future<void> waitForAndroidDisplayModeSyncForTest() async {
  while (_activeSyncs.isNotEmpty) {
    await Future.wait<void>(List<Future<void>>.of(_activeSyncs));
  }
}

@visibleForTesting
void resetAndroidDisplayModeForTest({
  AndroidDisplayModePlatformHooks? hooks,
}) {
  _detachLifecycleObserverIfNeeded();
  _hooks = hooks ?? AndroidDisplayModePlatformHooks.defaults();
  _rawAndroidDisplayMode = "";
  _selection = const AndroidDisplayModeSelection.auto();
  _displayState = null;
  _applyGeneration += 1;
  _activeSyncs.clear();
  _observerAttachCount = 0;
  _notifyRevision();
}
