import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';

CloudSyncController? _shared;

/// Production screen model. Created when the settings tile is tapped, and
/// reused after that. Tests inject their own model and do not call this.
CloudSyncScreenModel createCloudSyncScreenModel() {
  return _shared ??= CloudSyncController(
    secrets: FlutterCloudSyncSecretStore(),
    local: StorageCloudSyncLocalStore(),
    clock: const SystemCloudSyncClock(),
    connectivity: const CloudSyncConnectivitySnapshot(onWifi: true),
    loginReader: readCloudSyncLogin,
    automatic: true,
  );
}

/// Reads the current wnacg login. The cookie is returned only so the
/// controller can exchange it once for a sync token.
Future<CloudSyncLogin> readCloudSyncLogin() async {
  try {
    final name = loginUserInfo?.nicename;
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
    );
  } catch (_) {
    return const CloudSyncLogin.signedOut();
  }
}
