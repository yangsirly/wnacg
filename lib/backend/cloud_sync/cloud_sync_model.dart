import 'package:flutter/foundation.dart';

/// Login snapshot for the sync screen. The cookie is only present long enough
/// for `POST /v1/session` and is never copied into sync storage.
class CloudSyncLogin {
  const CloudSyncLogin({
    required this.loggedIn,
    this.nicename,
    this.origin,
    this.cookie,
  });

  const CloudSyncLogin.signedOut()
    : loggedIn = false,
      nicename = null,
      origin = null,
      cookie = null;

  final bool loggedIn;
  final String? nicename;
  final String? origin;
  final String? cookie;
}

class CloudSyncBucketStatus {
  const CloudSyncBucketStatus({
    required this.name,
    required this.label,
    required this.state,
    required this.detail,
    this.syncedAtMs,
  });

  final String name;
  final String label;
  final String state;
  final String detail;
  final int? syncedAtMs;
}

abstract class CloudSyncScreenModel extends ChangeNotifier {
  bool get ready;
  bool get loggedIn;
  String? get nicename;
  String get serverUrl;
  bool get enabled;
  bool get busy;
  String? get recoveryCode;
  bool get needsRecoveryConfirm;
  String? get message;
  String? get error;
  String? get viewLogCleanNotice;
  String? get pairCode;
  List<CloudSyncBucketStatus> get buckets;

  Future<void> load();
  Future<void> setServerUrl(String url);
  Future<void> setEnabled(bool enabled);
  Future<void> confirmRecoverySaved();
  Future<void> restoreWithRecoveryCode(String code);
  Future<void> showPairCode();
  Future<void> joinWithPairCode(String code);
  Future<void> syncNow();
  Future<void> restoreFromCloud();
  Future<void> signOut();
  Future<void> copyText(String text);
}
