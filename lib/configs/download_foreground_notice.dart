import 'dart:io';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../backend/downloads.dart' show downloadBusy;
import '../basic/commons.dart';
import '../basic/methods.dart';
import 'android_version.dart';

const _propertyName = "downloadForegroundNotice";

/// Platform seams so the notice flow can be tested offline.
@visibleForTesting
class DownloadForegroundNoticeHooks {
  const DownloadForegroundNoticeHooks({
    required this.isAndroid,
    required this.getAndroidVersion,
    required this.loadProperty,
    required this.saveProperty,
    required this.isNotificationGranted,
    required this.requestNotification,
    required this.setNotice,
  });

  final bool Function() isAndroid;
  final int Function() getAndroidVersion;
  final Future<String> Function(String k) loadProperty;
  final Future<dynamic> Function(String k, String v) saveProperty;

  /// Status check only; must never show a system dialog.
  final Future<bool> Function() isNotificationGranted;

  /// May show the system dialog; only called from an explicit user action.
  final Future<PermissionStatus> Function() requestNotification;
  final Future<dynamic> Function(bool on) setNotice;
}

final _defaultHooks = DownloadForegroundNoticeHooks(
  isAndroid: () => Platform.isAndroid,
  getAndroidVersion: () => androidVersion,
  loadProperty: (k) => methods.loadProperty(k: k),
  saveProperty: (k, v) => methods.saveProperty(k: k, v: v),
  isNotificationGranted: () => Permission.notification.isGranted,
  requestNotification: () => Permission.notification.request(),
  setNotice: (on) => methods.androidDownloadNotice(on),
);

DownloadForegroundNoticeHooks _hooks = _defaultHooks;

late bool downloadForegroundNotice;
bool _notifying = false;
Future<void> _pending = Future.value();

Future<void> initDownloadForegroundNotice() async {
  downloadForegroundNotice =
      (await _hooks.loadProperty(_propertyName)) != "false";
  if (!_hooks.isAndroid()) return;
  downloadBusy.removeListener(_scheduleNotice);
  downloadBusy.addListener(_scheduleNotice);
  if (downloadBusy.value) _scheduleNotice();
}

// Runs on download state changes (including startup restore): it only checks
// the permission status. It never prompts and never rewrites the user's choice;
// without permission it just skips this time.
void _scheduleNotice() {
  _pending = _pending
      .then((_) async {
        var target = downloadForegroundNotice && downloadBusy.value;
        if (target == _notifying) return;
        if (target) {
          if (!await _hasNotificationPermission()) return;
          target = downloadForegroundNotice && downloadBusy.value;
          if (!target) return;
        }
        await _hooks.setNotice(target);
        _notifying = target;
      })
      .catchError((Object error) {
        debugPrint('Download notification failed: ${error.runtimeType}');
      });
}

Future<bool> _hasNotificationPermission() async {
  if (_hooks.getAndroidVersion() < 33) return true;
  return _hooks.isNotificationGranted();
}

/// Explicit user action only (settings switch). Each tap may ask again, so a
/// previous refusal never blocks a later retry.
Future<PermissionStatus> _requestNotificationPermission() async {
  if (await _hasNotificationPermission()) return PermissionStatus.granted;
  return _hooks.requestNotification();
}

/// Returns null on success, or a short message for the user.
Future<String?> _setDownloadForegroundNotice(bool target) async {
  if (target && _hooks.isAndroid()) {
    final status = await _requestNotificationPermission();
    if (!status.isGranted) {
      return status.isPermanentlyDenied
          ? "通知权限已被系统拒绝，请在系统设置中允许通知后再打开"
          : "没有通知权限，无法开启常驻提醒";
    }
  }
  await _hooks.saveProperty(_propertyName, "$target");
  downloadForegroundNotice = target;
  _scheduleNotice();
  return null;
}

Widget downloadForegroundNoticeSetting() {
  return StatefulBuilder(
    builder: (BuildContext context, void Function(void Function()) setState) {
      return SwitchListTile.adaptive(
        dense: true,
        title: const Text("下载时使用常驻提醒"),
        value: downloadForegroundNotice,
        onChanged: (target) async {
          final message = await _setDownloadForegroundNotice(target);
          if (!context.mounted) return;
          if (message != null) {
            defaultToast(context, message);
            return;
          }
          setState(() {});
        },
      );
    },
  );
}

@visibleForTesting
Future<String?> setDownloadForegroundNoticeForTest(bool target) =>
    _setDownloadForegroundNotice(target);

@visibleForTesting
Future<void> waitForDownloadForegroundNoticeForTest() => _pending;

@visibleForTesting
void resetDownloadForegroundNoticeForTest({
  DownloadForegroundNoticeHooks? hooks,
}) {
  downloadBusy.removeListener(_scheduleNotice);
  _hooks = hooks ?? _defaultHooks;
  _notifying = false;
  _pending = Future.value();
}
