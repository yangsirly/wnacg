import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/screens/official_account_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart';

enum LoginState { logging, success, fail, noLogin }

const Key logoutConfirmDialogKey = Key('LOGIN_LOGOUT_CONFIRM_DIALOG');
const Key logoutConfirmCancelKey = Key('LOGIN_LOGOUT_CONFIRM_CANCEL');
const Key logoutConfirmSubmitKey = Key('LOGIN_LOGOUT_CONFIRM_SUBMIT');

LoginState _loginState = LoginState.noLogin;
LoginUser? _loginUser;
account.AccountFailureStage? _lastFailureStage;
bool _lastFailureIsStorage = false;
account.AccountSessionToken? _loginToken;
int _requestSeq = 0;
bool _hostListenerAttached = false;
Future<void>? _activeCheck;

Future<LoginUser> Function() _loginUserLoader = () => methods.loginUser();
Future<void> Function() _sessionClearer = () =>
    account.clearSession(host: host);
Future<String> Function(String key) _propertyReader = (key) =>
    methods.loadProperty(k: key);
Future<void> Function(String key, String value) _propertyWriter =
    (key, value) => methods.saveProperty(k: key, v: value);

Future<void> _clearOriginWebViewCookies(String origin) async {
  try {
    await CookieManager.instance().deleteCookies(url: WebUri('$origin/'));
  } catch (_) {
    // WebView cleanup is best-effort and must never affect saved-session logout.
  }
}

Future<void> Function(String origin) _webViewCookieCleaner =
    _clearOriginWebViewCookies;
final Set<String> _blockedAccountPageOrigins = <String>{};

String _blockedAccountPageProperty(String origin) =>
    'blocked_account_page_${Uri.encodeComponent(origin)}';

Future<bool> _isAccountPageBlocked(String origin) async {
  if (_blockedAccountPageOrigins.contains(origin)) return true;
  try {
    final blocked =
        await _propertyReader(_blockedAccountPageProperty(origin)) == '1';
    if (blocked) _blockedAccountPageOrigins.add(origin);
    return blocked;
  } catch (_) {
    // Fail closed only when the account menu is explicitly opened; no startup
    // or ordinary settings build performs this storage read.
    _blockedAccountPageOrigins.add(origin);
    return true;
  }
}

Future<void> _setAccountPageBlocked(String origin, bool blocked) async {
  await _propertyWriter(
    _blockedAccountPageProperty(origin),
    blocked ? '1' : '',
  );
  if (blocked) {
    _blockedAccountPageOrigins.add(origin);
  } else {
    _blockedAccountPageOrigins.remove(origin);
  }
}

String? _tryNormalizeHost(String value) {
  try {
    return account.normalizeHttpsOrigin(value);
  } catch (_) {
    return null;
  }
}

LoginState get loginState => _loginState;

LoginUser? get loginUserInfo => _loginUser;

account.AccountFailureStage? get lastLoginFailureStage => _lastFailureStage;

/// Changes whenever verification starts, on logout and on test reset. Use it
/// (with the host) instead of the display name to detect account changes.
int get loginSessionVersion => _requestSeq;

/// In-memory backend session marker; non-null only in [LoginState.success].
/// Pass it as `expectedSession` to account writes.
account.AccountSessionToken? get loginSessionToken =>
    _loginState == LoginState.success ? _loginToken : null;

final ValueNotifier<int> loginEvent = ValueNotifier<int>(0);

@visibleForTesting
Future<void>? get activeLoginCheckFuture => _activeCheck;

bool _isNoLoginError(Object error) {
  if (error is account.AccountException) {
    return error.kind == account.AccountErrorKind.noLogin;
  }
  return '$error'.contains('NO_LOGIN');
}

void _attachHostListener() {
  if (_hostListenerAttached) {
    return;
  }
  _hostListenerAttached = true;
  hostEvent.addListener(_onHostChanged);
}

void _onHostChanged() {
  unawaited(reloadLogin());
}

account.AccountSessionToken? _tokenForCurrentHost() {
  try {
    return account.currentSessionToken(host: host);
  } catch (_) {
    return null;
  }
}

/// Loads the user and the session marker it belongs to. Retries once when the
/// saved session is replaced mid-check.
Future<(LoginUser, account.AccountSessionToken?)> _loadUserWithToken(
  int seq,
) async {
  for (var attempt = 0; ; attempt++) {
    final token = _tokenForCurrentHost();
    try {
      final user = await _loginUserLoader();
      if (token == null || account.isCurrentSession(token)) {
        return (user, token);
      }
    } on account.AccountSessionChangedException {
      if (attempt > 0 || seq != _requestSeq) rethrow;
      continue;
    }
    if (attempt > 0 || seq != _requestSeq) {
      throw const account.AccountSessionChangedException();
    }
  }
}

Future<void> _verifyCurrentHost({bool loadPersistedScope = false}) {
  final seq = ++_requestSeq;
  _loginState = LoginState.logging;
  _loginUser = null;
  _loginToken = null;
  _lastFailureStage = null;
  _lastFailureIsStorage = false;
  loginEvent.value++;

  final future = () async {
    try {
      if (loadPersistedScope) {
        await account.loadPersistedAccountScope();
        if (seq != _requestSeq) {
          return;
        }
      }
      final (user, token) = await _loadUserWithToken(seq);
      if (seq != _requestSeq) {
        return;
      }
      _loginUser = user;
      _loginToken = token;
      _lastFailureStage = null;
      _loginState = LoginState.success;
    } catch (e) {
      if (seq != _requestSeq) {
        return;
      }
      _loginUser = null;
      _loginToken = null;
      _lastFailureIsStorage = e is account.AccountStorageException;
      if (e is account.AccountSessionChangedException) {
        _lastFailureStage = account.AccountFailureStage.siteSessionUnconfirmed;
        _loginState = LoginState.fail;
      } else if (_isNoLoginError(e)) {
        _lastFailureStage = e is account.AccountException ? e.stage : null;
        _loginState = LoginState.noLogin;
        await account.clearPersistedAccountScope();
      } else {
        _lastFailureStage = e is account.AccountException
            ? e.stage
            : account.AccountFailureStage.networkError;
        _loginState = LoginState.fail;
      }
    } finally {
      if (seq == _requestSeq) {
        loginEvent.value++;
      }
    }
  }();

  _activeCheck = future;
  return future;
}

/// Initializes login state for the current mirror and attaches a mirror-switch
/// listener so subsequent `hostEvent` broadcasts re-verify the new origin.
///
/// Safe to invoke asynchronously; broadcasts `loginEvent` when verification
/// starts and finishes. When no session exists for the current origin,
/// `account.loginUser` throws `NO_LOGIN` immediately without network I/O.
Future<void> initLogin() {
  _attachHostListener();
  return _verifyCurrentHost(loadPersistedScope: true);
}

/// Re-verifies login state against the current mirror. Any older in-flight
/// verification is superseded so stale responses cannot overwrite newer state.
Future<void> reloadLogin() {
  _attachHostListener();
  return _verifyCurrentHost();
}

/// Clears the saved session for the captured mirror only and, after that
/// succeeds, best-effort clears that mirror's shared WebView cookies.
Future<void> logout() async {
  final seq = ++_requestSeq;
  final capturedOrigin = _tryNormalizeHost(host);
  _activeCheck = null;
  _loginToken = null;
  try {
    await _sessionClearer();
  } on account.AccountStorageException {
    // Nothing was confirmed deleted; report the local storage problem.
    if (seq != _requestSeq) {
      return;
    }
    _loginUser = null;
    _lastFailureStage = null;
    _lastFailureIsStorage = true;
    _loginState = LoginState.fail;
    loginEvent.value++;
    return;
  }
  if (seq != _requestSeq) {
    return;
  }
  if (capturedOrigin != null) {
    try {
      await _setAccountPageBlocked(capturedOrigin, false);
    } catch (_) {
      // Explicit logout remains successful even if the local guard cannot clear.
      _blockedAccountPageOrigins.remove(capturedOrigin);
    }
  }
  if (seq != _requestSeq) {
    return;
  }
  // Do not let delayed cleanup for mirror A touch a newly selected mirror or
  // a newer login on A. The saved app session has already been cleared above.
  if (capturedOrigin != null && _tryNormalizeHost(host) == capturedOrigin) {
    try {
      await _webViewCookieCleaner(capturedOrigin);
    } catch (_) {
      // Origin cleanup is best-effort; saved-session logout already succeeded.
    }
  }
  if (seq != _requestSeq) {
    return;
  }
  _loginUser = null;
  _lastFailureStage = null;
  _lastFailureIsStorage = false;
  _loginState = LoginState.noLogin;
  loginEvent.value++;
}

@visibleForTesting
void resetLoginStateForTest({
  Future<LoginUser> Function()? loginUserLoader,
  Future<void> Function()? sessionClearer,
  Future<void> Function(String origin)? webViewCookieCleaner,
  Future<String> Function(String key)? propertyReader,
  Future<void> Function(String key, String value)? propertyWriter,
}) {
  if (_hostListenerAttached) {
    hostEvent.removeListener(_onHostChanged);
    _hostListenerAttached = false;
  }
  _requestSeq++;
  _activeCheck = null;
  _loginState = LoginState.noLogin;
  _loginUser = null;
  _loginToken = null;
  _lastFailureStage = null;
  _lastFailureIsStorage = false;
  _loginUserLoader = loginUserLoader ?? () => methods.loginUser();
  _sessionClearer = sessionClearer ?? () => account.clearSession(host: host);
  _webViewCookieCleaner = webViewCookieCleaner ?? _clearOriginWebViewCookies;
  _propertyReader = propertyReader ?? (key) => methods.loadProperty(k: key);
  _propertyWriter =
      propertyWriter ?? (key, value) => methods.saveProperty(k: key, v: value);
  _blockedAccountPageOrigins.clear();
}

Future<bool> _openSiteLogin(
  BuildContext context, {
  required String path,
  Future<bool> Function(BuildContext context, String path)? opener,
  Widget Function(String path, Future<void> Function()? onCoveredSave)?
  siteLoginScreenBuilder,
  bool guardAbortedRelogin = false,
}) async {
  final capturedHost = host;
  final capturedOrigin = _tryNormalizeHost(capturedHost);
  final capturedVersion = loginSessionVersion;
  final capturedState = loginState;
  final capturedToken = loginSessionToken;
  Future<void> completeSavedLogin() async {
    if (!context.mounted ||
        host != capturedHost ||
        loginSessionVersion != capturedVersion ||
        loginState != capturedState) {
      return;
    }
    final verification = reloadLogin();
    final verificationVersion = loginSessionVersion;
    await verification;
    if (guardAbortedRelogin &&
        capturedOrigin != null &&
        context.mounted &&
        host == capturedHost &&
        loginSessionVersion == verificationVersion &&
        loginState == LoginState.success &&
        (loginSessionToken == null ||
            account.isCurrentSession(loginSessionToken!))) {
      try {
        await _setAccountPageBlocked(capturedOrigin, false);
        if (loginSessionVersion != verificationVersion ||
            host != capturedHost) {
          await _setAccountPageBlocked(capturedOrigin, true);
          return;
        }
      } catch (_) {
        _blockedAccountPageOrigins.add(capturedOrigin);
      }
      loginEvent.value++;
    }
  }

  if (guardAbortedRelogin &&
      capturedOrigin != null &&
      loginState == LoginState.success) {
    try {
      // Persist before opening the shared WebView: process death during this
      // explicit re-login must not expose the saved session's account page.
      await _setAccountPageBlocked(capturedOrigin, true);
    } catch (_) {
      // Fail closed in memory too; never risk opening the shared WebView when
      // durability of the guard could not be confirmed.
      _blockedAccountPageOrigins.add(capturedOrigin);
      return false;
    }
  }
  // The guard write can yield to a mirror switch, logout, or a newer check.
  // Never open the shared WebView using a stale context/session.
  if (host != capturedHost ||
      loginSessionVersion != capturedVersion ||
      loginState != capturedState ||
      loginSessionToken != capturedToken ||
      (capturedToken != null && !account.isCurrentSession(capturedToken)) ||
      (guardAbortedRelogin && loginState != LoginState.success)) {
    return false;
  }
  if (!context.mounted) return false;
  final Future<bool?> loginResult = opener != null
      ? opener(context, path)
      : Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (context) {
              final onCoveredSave = guardAbortedRelogin
                  ? completeSavedLogin
                  : null;
              return siteLoginScreenBuilder?.call(path, onCoveredSave) ??
                  SiteLoginScreen(path: path, onCoveredSave: onCoveredSave);
            },
          ),
        );
  final ok = await loginResult;
  if (ok == true) {
    // The opener may have remained open while another mirror/session became
    // current. Do not let its completion trigger verification of that newer
    // session or clear its account-page guard.
    if (!context.mounted ||
        host != capturedHost ||
        loginSessionVersion != capturedVersion ||
        loginState != capturedState) {
      return false;
    }
    await completeSavedLogin();
    return true;
  }
  if (guardAbortedRelogin &&
      host == capturedHost &&
      loginSessionVersion == capturedVersion &&
      loginState == LoginState.success) {
    // The shared WebView may now hold another account, while the saved app
    // session is still valid. Keep the app session but block its account page
    // until this same-origin re-login succeeds or the user logs out.
    // The per-origin durable guard was written before opening the WebView.
    loginEvent.value++;
  }
  return false;
}

/// Opens the site login WebView only when explicitly invoked by the user.
Future<bool> loginDialog(BuildContext context) {
  return _openSiteLogin(context, path: account.verifiedLoginPath);
}

class LoginStateSetting extends StatefulWidget {
  const LoginStateSetting({
    super.key,
    this.accountPageOpener,
    this.loginOpener,
    this.siteLoginScreenBuilderForTest,
  });

  @visibleForTesting
  final Widget Function(String path, Future<void> Function()? onCoveredSave)?
  siteLoginScreenBuilderForTest;

  @visibleForTesting
  final Future<void> Function(BuildContext context)? accountPageOpener;

  @visibleForTesting
  final Future<bool> Function(BuildContext context, String path)? loginOpener;

  @override
  State<StatefulWidget> createState() => _LoginStateSettingState();
}

class _LoginStateSettingState extends State<LoginStateSetting> {
  @override
  void initState() {
    loginEvent.addListener(_setState);
    super.initState();
  }

  @override
  void dispose() {
    loginEvent.removeListener(_setState);
    super.dispose();
  }

  void _setState() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: () {
        _loginStateAction(context);
      },
      title: Text(_loginStateText()),
      subtitle: Text(_loginStateSubtitle()),
    );
  }

  String _loginStateText() {
    switch (loginState) {
      case LoginState.logging:
        return '登录中';
      case LoginState.success:
        return '登录成功';
      case LoginState.fail:
        return '登录失败';
      case LoginState.noLogin:
        return '未登录';
    }
  }

  String _loginStateSubtitle() {
    switch (loginState) {
      case LoginState.logging:
        return '正在校验当前分流登录态';
      case LoginState.success:
        final name = loginUserInfo?.nicename.trim() ?? '';
        if (name.isNotEmpty) {
          return '$name（点击查看我的主页、管理或退出会话）';
        }
        return '点击查看我的主页、重新登录或退出会话';
      case LoginState.fail:
        if (_lastFailureIsStorage) {
          return '本机会话存储读写失败（登录信息已保留），点击重试';
        }
        switch (lastLoginFailureStage) {
          case account.AccountFailureStage.challengeOrBlocked:
            return '站点返回风控校验拦截，点击重试或重新登录';
          case account.AccountFailureStage.siteSessionUnconfirmed:
            return '站点响应未能确认登录态，点击重试或重新登录';
          case account.AccountFailureStage.crossOriginBlocked:
            return '校验过程中检测到跨站跳转并已拦截，点击重试或切换分流';
          default:
            return '网络或站点校验异常，点击重试或重新登录';
        }
      case LoginState.noLogin:
        return '点击打开登录页';
    }
  }

  Future<bool> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          key: logoutConfirmDialogKey,
          title: const Text('确认退出登录？'),
          content: const Text(
            '退出后将清除当前分流的登录状态，之后需要重新登录才能使用收藏等账号功能。本机已有的阅读记录、下载内容和书单不会被删除。',
          ),
          actions: <Widget>[
            TextButton(
              key: logoutConfirmCancelKey,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              key: logoutConfirmSubmitKey,
              style: TextButton.styleFrom(foregroundColor: colorScheme.error),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('退出登录'),
            ),
          ],
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _loginStateAction(BuildContext context) async {
    switch (loginState) {
      case LoginState.logging:
        return;
      case LoginState.noLogin:
        await _openSiteLogin(
          context,
          path: account.verifiedLoginPath,
          opener: widget.loginOpener,
          siteLoginScreenBuilder: widget.siteLoginScreenBuilderForTest,
        );
        return;
      case LoginState.success:
        final capturedHost = host;
        final capturedVersion = loginSessionVersion;
        final capturedToken = loginSessionToken;
        final capturedOrigin = _tryNormalizeHost(capturedHost);
        final blockedForCurrentOrigin =
            capturedOrigin != null &&
            await _isAccountPageBlocked(capturedOrigin);
        if (!context.mounted ||
            host != capturedHost ||
            loginSessionVersion != capturedVersion ||
            loginState != LoginState.success ||
            loginSessionToken != capturedToken ||
            (capturedToken != null &&
                !account.isCurrentSession(capturedToken))) {
          return;
        }
        final values = blockedForCurrentOrigin
            ? const ['重新登录', '退出登录']
            : const ['我的主页', '重新验证', '重新登录', '退出登录'];
        final action = await chooseListDialog<String>(
          context,
          title: '账号会话',
          values: values,
          tips: blockedForCurrentOrigin
              ? '当前分流暂不可打开「我的主页」，可选择重新登录或切换其他分流后重试。'
              : null,
        );
        if (!context.mounted) return;
        // Mirror or session changed while the dialog was open: act on nothing.
        if (host != capturedHost ||
            loginSessionVersion != capturedVersion ||
            loginState != LoginState.success ||
            loginSessionToken != capturedToken ||
            (capturedToken != null &&
                !account.isCurrentSession(capturedToken))) {
          return;
        }
        if (action == '我的主页') {
          final opener = widget.accountPageOpener;
          if (opener != null) {
            await opener(context);
          } else {
            await Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const OfficialAccountScreen(),
              ),
            );
          }
        } else if (action == '重新验证') {
          await reloadLogin();
        } else if (action == '重新登录') {
          await _openSiteLogin(
            context,
            path: account.verifiedLoginPath,
            opener: widget.loginOpener,
            siteLoginScreenBuilder: widget.siteLoginScreenBuilderForTest,
            guardAbortedRelogin: true,
          );
        } else if (action == '退出登录') {
          final confirmed = await _confirmLogout(context);
          if (!confirmed ||
              !context.mounted ||
              host != capturedHost ||
              loginSessionVersion != capturedVersion ||
              loginState != LoginState.success ||
              loginSessionToken != capturedToken ||
              (capturedToken != null &&
                  !account.isCurrentSession(capturedToken))) {
            return;
          }
          await logout();
        }
        return;
      case LoginState.fail:
        final capturedHost = host;
        final capturedVersion = loginSessionVersion;
        final capturedToken = _tokenForCurrentHost();
        final action = await chooseListDialog<String>(
          context,
          title: '登录校验失败',
          values: const ['重试验证', '重新登录', '退出登录'],
        );
        if (!context.mounted) return;
        if (host != capturedHost ||
            loginSessionVersion != capturedVersion ||
            (capturedToken != null &&
                !account.isCurrentSession(capturedToken))) {
          return;
        }
        if (action == '重试验证') {
          await reloadLogin();
        } else if (action == '重新登录') {
          await loginDialog(context);
        } else if (action == '退出登录') {
          final confirmed = await _confirmLogout(context);
          if (!confirmed ||
              !context.mounted ||
              host != capturedHost ||
              loginSessionVersion != capturedVersion ||
              (capturedToken != null &&
                  !account.isCurrentSession(capturedToken))) {
            return;
          }
          await logout();
        }
        return;
    }
  }
}
