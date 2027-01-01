import 'package:flutter/foundation.dart';

/// Login snapshot for the sync screen. The cookie is only present long enough
/// for `POST /v1/session` and is never copied into sync storage.
class CloudSyncLogin {
  const CloudSyncLogin({
    required this.loggedIn,
    this.nicename,
    this.origin,
    this.cookie,
    this.accountScope,
  });

  const CloudSyncLogin.signedOut()
    : loggedIn = false,
      nicename = null,
      origin = null,
      cookie = null,
      accountScope = null;

  final bool loggedIn;
  final String? nicename;
  final String? origin;
  final String? cookie;
  final String? accountScope;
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
  bool get hasLocalKey;
  bool get busy;
  String? get recoveryCode;
  bool get needsRecoveryConfirm;
  bool get canOverwriteCloud => enabled && !needsRecoveryConfirm;
  bool get hasDecryptError =>
      error == '密文已被篡改或密钥不正确' || (error?.contains('云端已存在其他密钥加密的数据') ?? false);
  String? get message;
  String? get error;
  String? get viewLogCleanNotice;
  String? get pairCode;
  List<CloudSyncBucketStatus> get buckets;

  Future<void> load();
  Future<void> setServerUrl(String url);
  Future<void> setEnabled(bool enabled);
  Future<void> enableWithRecoveryCode(String recoveryCode) => setEnabled(true);
  Future<void> confirmRecoverySaved();
  Future<void> restoreWithRecoveryCode(String code);
  Future<void> overwriteCloudWithCurrentKey() => syncNow();
  Future<void> showPairCode();
  Future<void> joinWithPairCode(String code);
  Future<void> syncNow();
  Future<void> restoreFromCloud();
  Future<void> signOut();
  Future<void> copyText(String text);
}
