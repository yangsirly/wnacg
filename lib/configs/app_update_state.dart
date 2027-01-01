import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../backend/portable_property_registry.dart';
import '../basic/commons.dart';
import '../basic/methods.dart';
import 'app_update.dart';

const String appUpdateAutoCheckProperty = 'app_update.auto_check';
const String appUpdateLastCheckedAtProperty = 'app_update.last_checked_at';
const String appUpdateIgnoredVersionProperty = 'app_update.ignored_version';
const int appUpdateStartupCooldownMs = 24 * 60 * 60 * 1000;

const Key settingsAutoUpdateCheckKey = Key('SETTINGS_AUTO_UPDATE_CHECK_SWITCH');

@immutable
class AppUpdateState {
  final bool autoCheckEnabled;
  final DateTime? lastCheckedAt;
  final String ignoredVersionTag;
  final AppChannel channel;
  final AppUpdateRelease? availableRelease;
  final bool bannerDismissed;

  const AppUpdateState({
    this.autoCheckEnabled = true,
    this.lastCheckedAt,
    this.ignoredVersionTag = '',
    this.channel = AppChannel.stable,
    this.availableRelease,
    this.bannerDismissed = false,
  });

  bool get isCurrentReleaseIgnored {
    final release = availableRelease;
    if (release == null || release.isCritical) return false;
    final ignored = ignoredVersionTag.trim();
    if (ignored.isEmpty) return false;
    if (ignored == release.tagName.trim()) {
      return true;
    }
    try {
      final ignoredVersion = ReleaseVersion.parse(ignored);
      return release.version.compareTo(ignoredVersion) <= 0;
    } on FormatException {
      return false;
    }
  }

  bool get hasUnignoredUpdate =>
      availableRelease != null && !isCurrentReleaseIgnored;

  bool get showSettingsBanner => hasUnignoredUpdate && !bannerDismissed;

  AppUpdateState copyWith({
    bool? autoCheckEnabled,
    DateTime? lastCheckedAt,
    bool clearLastCheckedAt = false,
    String? ignoredVersionTag,
    AppChannel? channel,
    AppUpdateRelease? availableRelease,
    bool clearAvailableRelease = false,
    bool? bannerDismissed,
  }) => AppUpdateState(
    autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
    lastCheckedAt: clearLastCheckedAt
        ? null
        : (lastCheckedAt ?? this.lastCheckedAt),
    ignoredVersionTag: ignoredVersionTag ?? this.ignoredVersionTag,
    channel: channel ?? this.channel,
    availableRelease: clearAvailableRelease
        ? null
        : (availableRelease ?? this.availableRelease),
    bannerDismissed: bannerDismissed ?? this.bannerDismissed,
  );
}

class AppUpdateStateNotifier extends ValueNotifier<AppUpdateState> {
  AppUpdateStateNotifier()
    : super(AppUpdateState(channel: resolveAppChannel()));

  Future<bool>? _activeStartupCheck;

  Future<void> loadFromStorage() async {
    final values = await Future.wait<String>(<Future<String>>[
      methods.loadProperty(k: appUpdateAutoCheckProperty),
      methods.loadProperty(k: appUpdateLastCheckedAtProperty),
      methods.loadProperty(k: appUpdateIgnoredVersionProperty),
    ]);
    final autoRaw = values[0].trim().toLowerCase();
    final autoEnabled = autoRaw != 'false';
    final lastCheckedMs = int.tryParse(values[1].trim());
    final lastCheckedAt = (lastCheckedMs != null && lastCheckedMs > 0)
        ? DateTime.fromMillisecondsSinceEpoch(lastCheckedMs)
        : null;
    final ignoredTag = values[2].trim();
    value = value.copyWith(
      autoCheckEnabled: autoEnabled,
      lastCheckedAt: lastCheckedAt,
      clearLastCheckedAt: lastCheckedAt == null,
      ignoredVersionTag: ignoredTag,
    );
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    await methods.saveProperty(
      k: appUpdateAutoCheckProperty,
      v: enabled.toString(),
    );
    value = value.copyWith(autoCheckEnabled: enabled);
  }

  Future<void> recordCheckResult(
    AppUpdateCheckResult result, {
    DateTime? checkedAt,
  }) async {
    final timestamp = checkedAt ?? DateTime.now();
    try {
      await methods.saveProperty(
        k: appUpdateCachedReleaseProperty,
        v: result.release?.toCache(result.channel) ?? '',
      );
      await methods.saveProperty(
        k: appUpdateLastCheckedAtProperty,
        v: '${timestamp.millisecondsSinceEpoch}',
      );
    } catch (_) {
      // Best-effort persistence: isolated tests without storage still update UI state.
    }
    final previousTag = value.availableRelease?.tagName;
    final nextTag = result.release?.tagName;
    final shouldResetDismiss = nextTag != null && nextTag != previousTag;
    value = value.copyWith(
      channel: result.channel,
      availableRelease: result.release,
      clearAvailableRelease: result.release == null,
      lastCheckedAt: timestamp,
      bannerDismissed: shouldResetDismiss ? false : value.bannerDismissed,
    );
  }

  Future<void> ignoreRelease(AppUpdateRelease release) async {
    if (release.isCritical) return;
    final tag = release.tagName.trim();
    try {
      await methods.saveProperty(k: appUpdateIgnoredVersionProperty, v: tag);
    } catch (_) {
      // Best-effort persistence.
    }
    value = value.copyWith(ignoredVersionTag: tag, bannerDismissed: true);
  }

  void dismissBanner() {
    if (!value.bannerDismissed) {
      value = value.copyWith(bannerDismissed: true);
    }
  }

  Future<bool> runStartupCheckIfDue({
    bool force = false,
    bool? isAndroidOverride,
    AppUpdateService Function()? serviceFactory,
    DateTime Function()? now,
  }) {
    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    if (!isAndroid) {
      return Future<bool>.value(false);
    }
    final inFlight = _activeStartupCheck;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<bool> run;
    run =
        _runStartupCheckInternal(
          force: force,
          serviceFactory: serviceFactory,
          now: now ?? DateTime.now,
        ).whenComplete(() {
          if (identical(_activeStartupCheck, run)) {
            _activeStartupCheck = null;
          }
        });
    _activeStartupCheck = run;
    return run;
  }

  Future<bool> _runStartupCheckInternal({
    required bool force,
    AppUpdateService Function()? serviceFactory,
    required DateTime Function() now,
  }) async {
    final currentTime = now();
    final nowMs = currentTime.millisecondsSinceEpoch;
    final ownsService = serviceFactory == null;
    final service = serviceFactory?.call() ?? AppUpdateService();
    try {
      await _restoreCachedRelease(service);
      if (!force && !value.autoCheckEnabled) return false;
      final lastCheckedMs =
          value.lastCheckedAt?.millisecondsSinceEpoch ??
          int.tryParse(
            await methods.loadProperty(k: appUpdateLastCheckedAtProperty),
          );
      if (!force &&
          lastCheckedMs != null &&
          lastCheckedMs <= nowMs &&
          nowMs - lastCheckedMs < appUpdateStartupCooldownMs) {
        return false;
      }
      final result = await service.checkForUpdate().timeout(
        const Duration(seconds: 12),
      );
      await recordCheckResult(result, checkedAt: currentTime);
      return true;
    } catch (error) {
      debugPrint('Background update check skipped: ${error.runtimeType}');
      return false;
    } finally {
      if (ownsService) {
        service.close();
      }
    }
  }

  Future<void> _restoreCachedRelease(AppUpdateService service) async {
    final raw = await methods.loadProperty(k: appUpdateCachedReleaseProperty);
    if (raw.isEmpty) return;
    final channel = await service.currentChannel();
    final installed = await service.installedVersion();
    AppUpdateRelease? cached;
    try {
      cached = AppUpdateRelease.fromCache(raw, channel);
    } catch (_) {
      // Discard malformed or cross-channel local data.
    }
    if (cached == null || !cached.isNewerThan(installed)) {
      value = value.copyWith(clearAvailableRelease: true);
      await methods.saveProperty(k: appUpdateCachedReleaseProperty, v: '');
      return;
    }
    value = value.copyWith(channel: channel, availableRelease: cached);
  }

  Future<AppUpdateRelease?> startupPrompt() async {
    final release = value.availableRelease;
    if (!value.autoCheckEnabled ||
        release == null ||
        value.isCurrentReleaseIgnored) {
      return null;
    }
    if (release.isCritical) return release;
    final last = await methods.loadProperty(k: appUpdateLastPromptedProperty);
    if (last.isNotEmpty) {
      try {
        if (release.version.compareTo(ReleaseVersion.parse(last)) <= 0) {
          return null;
        }
      } on FormatException {
        // A malformed marker must not suppress future updates.
      }
    }
    return release;
  }

  Future<void> recordPromptShown(AppUpdateRelease release) async {
    if (release.isCritical) return;
    await methods.saveProperty(
      k: appUpdateLastPromptedProperty,
      v: release.version.toString(),
    );
  }

  @visibleForTesting
  void resetForTest({AppChannel? channel}) {
    _activeStartupCheck = null;
    value = AppUpdateState(channel: channel ?? resolveAppChannel());
  }
}

final AppUpdateStateNotifier appUpdateState = AppUpdateStateNotifier();

Future<void> initAppUpdateConfig() => appUpdateState.loadFromStorage();

Future<bool> runStartupUpdateCheckIfDue({
  bool force = false,
  bool? isAndroidOverride,
  AppUpdateService Function()? serviceFactory,
  DateTime Function()? now,
}) => appUpdateState.runStartupCheckIfDue(
  force: force,
  isAndroidOverride: isAndroidOverride,
  serviceFactory: serviceFactory,
  now: now,
);

String formatLastCheckedTime(DateTime? checkedAt, {DateTime? now}) {
  if (checkedAt == null) {
    return '尚未检查';
  }
  final current = now ?? DateTime.now();
  final diff = current.difference(checkedAt);
  if (diff.isNegative || diff.inMinutes < 1) {
    return '刚刚';
  }
  if (diff.inMinutes < 60) {
    return '${diff.inMinutes} 分钟前';
  }
  if (diff.inHours < 24) {
    return '${diff.inHours} 小时前';
  }
  if (diff.inDays < 7) {
    return '${diff.inDays} 天前';
  }
  final local = checkedAt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

Widget autoUpdateCheckSetting() => const _AutoUpdateCheckSwitchTile();

class _AutoUpdateCheckSwitchTile extends StatefulWidget {
  const _AutoUpdateCheckSwitchTile();

  @override
  State<_AutoUpdateCheckSwitchTile> createState() =>
      _AutoUpdateCheckSwitchTileState();
}

class _AutoUpdateCheckSwitchTileState
    extends State<_AutoUpdateCheckSwitchTile> {
  bool _saving = false;

  Future<void> _toggle(bool enabled) async {
    setState(() => _saving = true);
    try {
      await appUpdateState.setAutoCheckEnabled(enabled);
    } catch (_) {
      if (mounted) defaultToast(context, '保存更新检查设置失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppUpdateState>(
      valueListenable: appUpdateState,
      builder: (BuildContext context, AppUpdateState state, _) {
        return SwitchListTile.adaptive(
          key: settingsAutoUpdateCheckKey,
          dense: true,
          title: const Text('启动时自动检查更新'),
          subtitle: const Text('Android 每 24 小时检查一次。普通版本仅提醒一次，重要修复每次启动提醒。'),
          value: state.autoCheckEnabled,
          onChanged: _saving ? null : _toggle,
        );
      },
    );
  }
}
