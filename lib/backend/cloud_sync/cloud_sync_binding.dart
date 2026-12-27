import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';

CloudSyncController? _shared;
bool _writeHooksRegistered = false;

CloudSyncController _ensureSharedController() {
  return _shared ??= CloudSyncController(
    secrets: FlutterCloudSyncSecretStore(),
    local: StorageCloudSyncLocalStore(),
    clock: const SystemCloudSyncClock(),
    connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
    loginReader: readCloudSyncLogin,
    accountScopeProvider: activeAccountScope,
    automatic: true,
  );
}

/// Production screen model. Reuses the shared startup controller.
/// Tests inject their own model and do not call this.
CloudSyncScreenModel createCloudSyncScreenModel() {
  registerCloudSyncWriteHooks();
  return _ensureSharedController();
}

/// Registers local storage commit observers so writes to portable properties,
/// recommendation feedback, and view history mark affected Cloud Sync buckets
/// dirty without requiring the user to open Settings.
void registerCloudSyncWriteHooks() {
  if (_writeHooksRegistered) {
    return;
  }
  _writeHooksRegistered = true;
  storage.setCloudSyncStorageCommitObserver(({
    Iterable<String> propertyKeys = const <String>[],
    bool recommendFeedbackChanged = false,
    bool historyChanged = false,
  }) {
    final controller = _shared;
    if (controller == null) {
      return;
    }
    final dirtyBuckets = <String>{};
    for (final physicalKey in propertyKeys) {
      dirtyBuckets.addAll(cloudSyncBucketsForPhysicalPropertyKey(physicalKey));
    }
    if (recommendFeedbackChanged) {
      dirtyBuckets.add('recommend');
    }
    if (historyChanged) {
      dirtyBuckets.add('history');
    }
    if (dirtyBuckets.isNotEmpty) {
      controller.noteLocalWrite(dirtyBuckets);
    }
  });
}

/// Initializes the shared Cloud Sync controller automatically at startup once
/// local storage is ready. Never throws uncaught errors when signed out or
/// offline.
Future<void> initCloudSyncAtStartup() async {
  registerCloudSyncWriteHooks();
  final controller = _ensureSharedController();
  try {
    await controller.load();
  } catch (error) {
    debugPrint('Cloud Sync startup load failed: ${error.runtimeType}');
  }
}

/// Reloads the shared Cloud Sync controller after cold-start login
/// verification completes so an already-enabled account starts scheduling
/// without visiting Settings.
Future<void> reloadCloudSyncAfterLoginCheck() async {
  final controller = _shared;
  if (controller == null) {
    return;
  }
  try {
    await controller.load();
  } catch (error) {
    debugPrint('Cloud Sync post-login load failed: ${error.runtimeType}');
  }
}

/// Account-switch / logout hook registered with `account.dart` session
/// checkpoint invalidators.
Future<void> handleCloudSyncAccountSessionChanged(
  String? previousScope,
  String? nextScope,
) async {
  final controller = _shared;
  if (controller == null) {
    return;
  }
  try {
    await controller.handleAccountSessionChanged(
      previousScope: previousScope,
      nextScope: nextScope,
    );
  } catch (error) {
    debugPrint(
      'Cloud Sync account switch handling failed: ${error.runtimeType}',
    );
  }
}

@visibleForTesting
void configureSharedCloudSyncControllerForTest(
  CloudSyncController? controller,
) {
  _shared = controller;
  _writeHooksRegistered = false;
  storage.setCloudSyncStorageCommitObserver(null);
}

/// Reads the current wnacg login. The cookie is returned only so the
/// controller can exchange it once for a sync token.
Future<CloudSyncLogin> readCloudSyncLogin() async {
  try {
    final name = loginUserInfo?.nicename;
    final scope = activeAccountScope();
    if (loginState != LoginState.success) {
      return CloudSyncLogin(loggedIn: false, nicename: name);
    }
    final origin = host;
    final cookie = await const SecureSessionStore().readCookie(origin);
    if (cookie == null || cookie.isEmpty) {
      return CloudSyncLogin(loggedIn: false, nicename: name);
    }
    return CloudSyncLogin(
      loggedIn: true,
      nicename: name,
      origin: origin,
      cookie: cookie,
      accountScope: scope,
    );
  } catch (_) {
    return const CloudSyncLogin.signedOut();
  }
}
