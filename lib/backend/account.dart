import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart'
    show DohException, createDohAwareHttpClient;
import 'package:wnacg/backend/favorite_status.dart';
import 'package:wnacg/backend/html_parse_runner.dart';
import 'package:wnacg/backend/html_parsing_helpers.dart';
import 'package:wnacg/basic/entities.dart';

/// Mobile User-Agent aligned with the site's login WebView so session cookies
/// and HTML layouts stay consistent across login and subsequent requests.
const String accountDefaultUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 '
    'Mobile/15E148 Safari/604.1';

/// Desktop User-Agent used only as a read-only verification fallback when a
/// mobile user-center / favorites response returns an ambiguous shell page.
const String accountDesktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// Verified site routes confirmed by observation.
const String verifiedLoginPath = '/users-login.html';
const String verifiedUserCenterPath = '/users.html';
const String verifiedFavoritesPath = '/users-users_fav.html';
const String verifiedFavClassPath = '/users-favclass.html';

String verifiedSaveFavPath(int comicId) => '/users-save_fav-id-$comicId.html';

String verifiedDeleteFavPath(int favouriteId) =>
    '/users-fav_del-aid-$favouriteId.html';

String verifiedDeleteFavRecordPath(int favouriteRecordId) =>
    '/users-fav_del-id-$favouriteRecordId.html';

enum AccountErrorKind {
  noLogin,
  network,
  crossOriginBlocked,
  unsupportedRoute,
  invalidResponse,
  invalidHost,
}

/// Privacy-preserving failure stage classification for login verification so
/// UI hints can distinguish cookie collection failure, explicit site unauth
/// rejection, unrecognized response structure, WAF challenge, and network errors
/// without exposing any cookie values or account data.
enum AccountFailureStage {
  cookieReadEmpty,
  siteRejectedUnauthenticated,
  siteSessionUnconfirmed,
  challengeOrBlocked,
  networkError,
  crossOriginBlocked,
}

enum _FavoriteListIssue {
  identityUnconfirmed('F01', 'D01'),
  unexpectedHttpStatus('F02', 'D02'),
  redirectOrRouteMismatch('F03', 'D03'),
  selectedFolderUnconfirmed('F04', 'D04'),
  paginationUnconfirmed('F05', 'D05'),
  noRecognizedListOrCards('F10', 'D10'),
  mobileMissingDeleteControl('F11', 'D11'),
  mobileDeleteNonAidPath('F12', 'D12'),
  mobileOnclickUnsupported('F13', 'D13'),
  cardLayoutOrAnchorRejected('F14', 'D14'),
  outsideFavoritesNavPath('F15', 'D15'),
  blockedByAuthOrValidationMarkers('F16', 'D16'),
  suspiciousOrConflictingAction('F17', 'D17');

  final String mobileCode;
  final String desktopCode;

  const _FavoriteListIssue(this.mobileCode, this.desktopCode);
}

class AccountException implements Exception {
  final AccountErrorKind kind;
  final String message;
  final AccountFailureStage? stage;
  final int? statusCode;
  final Duration? retryAfter;
  final _FavoriteListIssue? _favoriteListIssue;
  final _FavoriteListIssue? _desktopFallbackIssue;

  const AccountException(
    this.kind,
    this.message, {
    this.stage,
    this.statusCode,
    this.retryAfter,
  }) : _favoriteListIssue = null,
       _desktopFallbackIssue = null;

  const AccountException._invalidResponseWithDiagnostic(
    this.message, {
    this.stage,
    _FavoriteListIssue? issue,
    _FavoriteListIssue? desktopIssue,
  }) : kind = AccountErrorKind.invalidResponse,
       statusCode = null,
       retryAfter = null,
       _favoriteListIssue = issue,
       _desktopFallbackIssue = desktopIssue;

  factory AccountException.noLogin(
    String detail, {
    AccountFailureStage? stage,
  }) {
    final msg = detail.contains('NO_LOGIN') ? detail : 'NO_LOGIN: $detail';
    final resolvedStage =
        stage ??
        (msg.contains('NO_COOKIE')
            ? AccountFailureStage.cookieReadEmpty
            : AccountFailureStage.siteRejectedUnauthenticated);
    return AccountException(
      AccountErrorKind.noLogin,
      msg,
      stage: resolvedStage,
    );
  }

  factory AccountException.network(
    String detail, {
    AccountFailureStage stage = AccountFailureStage.networkError,
    int? statusCode,
    Duration? retryAfter,
  }) {
    return AccountException(
      AccountErrorKind.network,
      detail,
      stage: stage,
      statusCode: statusCode,
      retryAfter: retryAfter,
    );
  }

  factory AccountException.crossOriginBlocked(String detail) {
    return AccountException(
      AccountErrorKind.crossOriginBlocked,
      detail,
      stage: AccountFailureStage.crossOriginBlocked,
    );
  }

  factory AccountException.unsupportedRoute(String detail) {
    return AccountException(AccountErrorKind.unsupportedRoute, detail);
  }

  factory AccountException.invalidResponse(
    String detail, {
    AccountFailureStage? stage,
  }) {
    return AccountException(
      AccountErrorKind.invalidResponse,
      detail,
      stage: stage,
    );
  }

  factory AccountException.invalidHost(String detail) {
    return AccountException(AccountErrorKind.invalidHost, detail);
  }

  @override
  String toString() {
    if (kind == AccountErrorKind.noLogin) {
      return message;
    }
    return 'AccountException(${kind.name}): $message';
  }
}

/// The saved session for the origin changed (login, re-login or logout) before
/// or while an operation ran. Callers should drop the result and refresh.
class AccountSessionChangedException extends AccountException {
  const AccountSessionChangedException()
    : super(AccountErrorKind.noLogin, 'NO_LOGIN: session changed');
}

/// A read-only account operation was cancelled before completing.
class AccountRequestCancelledException implements Exception {
  const AccountRequestCancelledException();

  @override
  String toString() => 'AccountRequestCancelledException: cancelled';
}

/// Local session storage could not be read or written. Saved state is kept;
/// this is neither a logout nor a network failure.
class AccountStorageException extends AccountException {
  const AccountStorageException()
    : super(AccountErrorKind.invalidResponse, '本机会话存储读写失败，已保留现有登录信息');
}

/// A verified authenticated favorites list route returned HTML whose list
/// structure could not be confirmed as either comics or an explicit empty
/// shelf. Carries no raw HTML, titles, IDs, or session data.
class AccountUnrecognizedFavoritesListException extends AccountException {
  const AccountUnrecognizedFavoritesListException()
    : super(AccountErrorKind.invalidResponse, '无法确认返回的是收藏夹列表');

  const AccountUnrecognizedFavoritesListException._({
    super.issue,
    super.desktopIssue,
  }) : super._invalidResponseWithDiagnostic('无法确认返回的是收藏夹列表');
}

/// Returns a fixed, privacy-safe diagnostic code for `invalidResponse`
/// failures produced by favorites list loading, or `null` for all other errors
/// (including `noLogin`, storage, challenge, network, and unrelated errors).
///
/// The returned string is always an allowlisted literal (`Fxx`, `Dxx`, or
/// `Fxx/Dxx`) derived solely from typed internal failure enums—never from
/// exception messages, URLs, HTML, cookies, or user data.
String? favoriteListIssueCode(Object? error) {
  if (error is! AccountException ||
      error is AccountStorageException ||
      error is AccountSessionChangedException ||
      error.kind != AccountErrorKind.invalidResponse ||
      error.stage == AccountFailureStage.challengeOrBlocked) {
    return null;
  }
  if (error.stage == AccountFailureStage.siteSessionUnconfirmed) {
    return _FavoriteListIssue.identityUnconfirmed.mobileCode;
  }
  final mobile = error._favoriteListIssue;
  final desktop = error._desktopFallbackIssue;
  if (mobile != null && desktop != null) {
    return '${mobile.mobileCode}/${desktop.desktopCode}';
  }
  if (desktop != null) {
    return desktop.desktopCode;
  }
  if (mobile != null) {
    return mobile.mobileCode;
  }
  return null;
}

/// Opaque in-memory marker of the saved session for one origin. Compare with
/// `==` or [isCurrentSession]; it holds no cookie, name or digest.
class AccountSessionToken {
  final String origin;
  final Object _owner;
  final int _epoch;

  const AccountSessionToken._(this.origin, this._owner, this._epoch);

  @override
  bool operator ==(Object other) =>
      other is AccountSessionToken &&
      other.origin == origin &&
      identical(other._owner, _owner) &&
      other._epoch == _epoch;

  @override
  int get hashCode => Object.hash(origin, identityHashCode(_owner), _epoch);

  @override
  String toString() => 'AccountSessionToken($origin)';
}

final Object _sessionPinKey = Object();

/// Session epoch captured for one service call (zone value). A scratch pin
/// marks verification of a not-yet-saved cookie: it must not touch caches.
class _SessionPin {
  final AccountService owner;
  final String origin;
  final int epoch;
  final bool scratch;
  final bool Function()? cancelled;

  const _SessionPin(this.owner, this.origin, this.epoch, {this.cancelled})
    : scratch = false;

  const _SessionPin.scratch(this.owner)
    : origin = '',
      epoch = 0,
      scratch = true,
      cancelled = null;
}

/// Persistence contract for per-origin session cookies.
///
/// Implementations must isolate entries strictly by canonical HTTPS origin and
/// must never emit cookie values to logs.
abstract class SessionStore {
  Future<String?> readCookie(String origin);
  Future<void> writeCookie(String origin, String cookieHeader);
  Future<void> deleteCookie(String origin);
}

/// Optional extension of [SessionStore] that persists a mirror-independent
/// SHA-256 account scope digest separately from per-origin cookie envelopes.
abstract class AccountScopeSessionStore implements SessionStore {
  Future<String?> readAccountScope();
  Future<void> writeAccountScope(String scopeHash);
  Future<void> deleteAccountScope();
}

/// Session checkpoint invalidator receiving the outgoing [previousScope] and
/// incoming [nextScope] SHA-256 account scope digests (or `null` for guest).
typedef ScopedSessionCheckpointInvalidator =
    Future<void> Function(String? previousScope, String? nextScope);

Future<void> Function()? _sessionCheckpointInvalidator;
final Map<String, ScopedSessionCheckpointInvalidator>
_extraSessionCheckpointInvalidators =
    <String, ScopedSessionCheckpointInvalidator>{};
int _extraSessionInvalidatorSeq = 0;

/// App startup registers the SAME serialized cache store before any explicit
/// saved-login change. Registration does no I/O; credentials stay independent.
void registerSessionCheckpointInvalidator(Future<void> Function() clear) {
  _sessionCheckpointInvalidator = clear;
}

/// Registers an additional session checkpoint invalidator that runs alongside
/// the primary invalidator on every login change or logout.
///
/// When [key] is supplied, repeated registrations with the same key replace the
/// previous callback for that key rather than duplicating it. Returns a
/// callback that unregisters this invalidator.
void Function() addSessionCheckpointInvalidator(
  Future<void> Function() clear, {
  String? key,
}) {
  return addScopedSessionCheckpointInvalidator(
    (previousScope, nextScope) => clear(),
    key: key,
  );
}

/// Registers an additional session checkpoint invalidator that receives the
/// explicit outgoing [previousScope] and incoming [nextScope] account scopes
/// on every login change or logout.
///
/// When [key] is supplied, repeated registrations with the same key replace the
/// previous callback for that key rather than duplicating it. Returns a
/// callback that unregisters this invalidator.
void Function() addScopedSessionCheckpointInvalidator(
  ScopedSessionCheckpointInvalidator clear, {
  String? key,
}) {
  final effectiveKey = (key != null && key.isNotEmpty)
      ? key
      : '__anon_${++_extraSessionInvalidatorSeq}';
  _extraSessionCheckpointInvalidators[effectiveKey] = clear;
  return () {
    if (identical(_extraSessionCheckpointInvalidators[effectiveKey], clear)) {
      _extraSessionCheckpointInvalidators.remove(effectiveKey);
    }
  };
}

/// Removes a previously registered keyed session checkpoint invalidator.
void removeSessionCheckpointInvalidator(String key) {
  _extraSessionCheckpointInvalidators.remove(key);
}

Future<void> _clearSessionCheckpoints({
  String? previousScope,
  String? nextScope,
}) async {
  final primary = _sessionCheckpointInvalidator;
  if (primary != null) {
    try {
      await primary();
    } catch (_) {
      // Disposable cache failure must not block valid login or browsing.
    }
  }
  if (_extraSessionCheckpointInvalidators.isEmpty) {
    return;
  }
  final extras = _extraSessionCheckpointInvalidators.values.toList(
    growable: false,
  );
  for (final invalidator in extras) {
    try {
      await invalidator(previousScope, nextScope);
    } catch (_) {
      // Disposable cache failure must not block valid login or browsing.
    }
  }
}

/// Platform secure storage backed by `flutter_secure_storage`, keyed by the
/// SHA-256 hash of the canonical HTTPS origin.
class SecureSessionStore implements AccountScopeSessionStore {
  static const String _keyPrefix = 'wnacg.account.session.v1.';
  static const String accountScopeStorageKey = 'wnacg.account.scope.v1';
  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

  final FlutterSecureStorage _storage;

  const SecureSessionStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static String storageKeyForOrigin(String origin) {
    final canonical = normalizeHttpsOrigin(origin);
    final hash = sha256.convert(utf8.encode(canonical)).toString();
    return '$_keyPrefix$hash';
  }

  @override
  Future<String?> readCookie(String origin) async {
    final canonical = normalizeHttpsOrigin(origin);
    final raw = await _storage.read(key: storageKeyForOrigin(canonical));
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      if (decoded['origin'] != canonical) {
        return null;
      }
      final cookie = decoded['cookie'];
      if (cookie is! String || cookie.trim().isEmpty) {
        return null;
      }
      return sanitizeCookieHeader(cookie);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    final canonical = normalizeHttpsOrigin(origin);
    final sanitized = sanitizeCookieHeader(cookieHeader);
    if (sanitized.isEmpty) {
      throw AccountException.noLogin('NO_LOGIN: NO_COOKIE');
    }
    final payload = <String, String>{'origin': canonical, 'cookie': sanitized};
    await _storage.write(
      key: storageKeyForOrigin(canonical),
      value: jsonEncode(payload),
    );
  }

  @override
  Future<void> deleteCookie(String origin) async {
    final canonical = normalizeHttpsOrigin(origin);
    await _storage.delete(key: storageKeyForOrigin(canonical));
  }

  @override
  Future<String?> readAccountScope() async {
    final raw = await _storage.read(key: accountScopeStorageKey);
    if (raw == null) {
      return null;
    }
    final trimmed = raw.trim().toLowerCase();
    return _sha256HexPattern.hasMatch(trimmed) ? trimmed : null;
  }

  @override
  Future<void> writeAccountScope(String scopeHash) async {
    final trimmed = scopeHash.trim().toLowerCase();
    if (!_sha256HexPattern.hasMatch(trimmed)) {
      return;
    }
    await _storage.write(key: accountScopeStorageKey, value: trimmed);
  }

  @override
  Future<void> deleteAccountScope() async {
    await _storage.delete(key: accountScopeStorageKey);
  }
}

/// Normalizes and validates [host] into a canonical HTTPS origin
/// (`https://host` or `https://host:port` when port != 443).
///
/// Rejects non-HTTPS schemes, credentials in URL, queries, fragments, and
/// non-root paths to guarantee strict origin isolation.
String normalizeHttpsOrigin(String host) {
  final trimmed = host.trim();
  if (trimmed.isEmpty) {
    throw AccountException.invalidHost('Host is empty');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.trim().isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw AccountException.invalidHost('Only valid HTTPS origins are allowed');
  }
  if (uri.path.isNotEmpty && uri.path != '/') {
    throw AccountException.invalidHost(
      'Host must be an HTTPS origin without path',
    );
  }
  final normalizedHost = uri.host.toLowerCase();
  if (_containsControlChars(normalizedHost) ||
      normalizedHost.contains(RegExp(r'\s'))) {
    throw AccountException.invalidHost('Host contains invalid characters');
  }
  if (uri.hasPort && uri.port != 443) {
    return 'https://$normalizedHost:${uri.port}';
  }
  return 'https://$normalizedHost';
}

/// Parses and sanitizes a `Cookie` header string, rejecting header-injection
/// control characters and dropping cookie attribute directives or empty pairs.
String sanitizeCookieHeader(String rawCookie) {
  if (_containsControlChars(rawCookie)) {
    throw AccountException.invalidResponse(
      'Cookie contains invalid characters',
    );
  }
  const attributeNames = <String>{
    'path',
    'domain',
    'expires',
    'max-age',
    'secure',
    'httponly',
    'samesite',
    'priority',
    'partitioned',
  };
  final pairs = <String, String>{};
  for (final segment in rawCookie.split(';')) {
    final part = segment.trim();
    if (part.isEmpty) {
      continue;
    }
    final eq = part.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final name = part.substring(0, eq).trim();
    final value = part.substring(eq + 1).trim();
    if (name.isEmpty || value.isEmpty) {
      continue;
    }
    if (attributeNames.contains(name.toLowerCase())) {
      continue;
    }
    if (!_validCookieNameRegExp.hasMatch(name)) {
      continue;
    }
    pairs[name] = value;
  }
  if (pairs.isEmpty) {
    return '';
  }
  return pairs.entries.map((e) => '${e.key}=${e.value}').join('; ');
}

final RegExp _validCookieNameRegExp = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

bool _containsControlChars(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7F) {
      return true;
    }
  }
  return false;
}

Duration? _parseRetryAfterHeader(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final seconds = int.tryParse(trimmed);
  if (seconds != null) {
    return seconds < 0 ? Duration.zero : Duration(seconds: seconds);
  }
  try {
    final target = HttpDate.parse(trimmed);
    final diff = target.difference(DateTime.now().toUtc());
    return diff.isNegative ? Duration.zero : diff;
  } catch (_) {
    return null;
  }
}

bool _isSameHttpsOrigin(Uri originUri, Uri targetUri) {
  if (originUri.scheme.toLowerCase() != 'https' ||
      targetUri.scheme.toLowerCase() != 'https') {
    return false;
  }
  if (originUri.host.toLowerCase() != targetUri.host.toLowerCase()) {
    return false;
  }
  final originPort = originUri.hasPort ? originUri.port : 443;
  final targetPort = targetUri.hasPort ? targetUri.port : 443;
  return originPort == targetPort;
}

class _HttpResult {
  final Uri uri;
  final int statusCode;
  final Map<String, String> headers;
  final String body;
  final String effectiveCookie;
  final String userAgent;
  final bool redirected;

  const _HttpResult({
    required this.uri,
    required this.statusCode,
    required this.headers,
    required this.body,
    required this.effectiveCookie,
    required this.userAgent,
    this.redirected = false,
  });
}

class _DiscoveredOriginRoutes {
  // Origin-local and discarded on session changes. Never used to prove login.
  bool loginVerified = false;
  Uri? favoritesListUri;
  Uri? favoritesManageUri;
  final Map<int, Uri> partitionUris = <int, Uri>{};
}

class _ParsedForm {
  final Uri actionUri;
  final String method;
  final Map<String, String> hiddenFields;
  final List<_FormFieldInfo> visibleInputs;
  final List<_FormSelectInfo> selects;
  final String contextText;

  const _ParsedForm({
    required this.actionUri,
    required this.method,
    required this.hiddenFields,
    required this.visibleInputs,
    required this.selects,
    required this.contextText,
  });
}

class _FormFieldInfo {
  final String name;
  final String type;
  final String value;

  const _FormFieldInfo({
    required this.name,
    required this.type,
    required this.value,
  });
}

class _FormSelectInfo {
  final String name;
  final List<MapEntry<String, String>> options;
  final String? selectedValue;

  const _FormSelectInfo({
    required this.name,
    required this.options,
    required this.selectedValue,
  });
}

/// Pure-Dart account & favorites backend service with strict HTTPS origin
/// isolation and injectable transport/storage for tests.
class AccountService {
  final SessionStore _store;
  final http.Client? _sharedClient;
  final http.Client Function() _clientFactory;
  http.Client? _ownedClient;
  final Duration _timeout;
  final String _userAgent;
  final Map<String, _DiscoveredOriginRoutes> _routeCache =
      <String, _DiscoveredOriginRoutes>{};
  final Map<String, int> _sessionEpochs = <String, int>{};
  String? _persistedAccountScopeHash;

  static const String _placeholderLoginNicename = '已登录用户';
  static final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _userIdHrefPattern = RegExp(
    r'(?:[?&]uid=|users-(?:index|space|profile)-id-)(\d+)',
    caseSensitive: false,
  );

  AccountService({
    SessionStore? store,
    http.Client? client,
    http.Client Function()? clientFactory,
    Duration timeout = const Duration(seconds: 20),
    String userAgent = accountDefaultUserAgent,
  }) : _store = store ?? const SecureSessionStore(),
       _sharedClient = client,
       _clientFactory = clientFactory ?? createDohAwareHttpClient,
       _timeout = timeout,
       _userAgent = userAgent;

  /// Closes and discards any internally owned [http.Client] so the next
  /// request lazily creates a fresh client (for example after a DoH change).
  ///
  /// Does not close an externally injected [client]. Safe to call repeatedly.
  void closeHttpClient() {
    final client = _ownedClient;
    _ownedClient = null;
    client?.close();
  }

  http.Client _resolveClient() {
    final shared = _sharedClient;
    if (shared != null) {
      return shared;
    }
    return _ownedClient ??= _clientFactory();
  }

  /// Snapshot of the in-memory session epoch for [host]. No storage I/O.
  AccountSessionToken currentSessionToken({required String host}) {
    final origin = normalizeHttpsOrigin(host);
    return AccountSessionToken._(origin, this, _epochOf(origin));
  }

  /// Whether no login, re-login or logout happened for the token's origin
  /// since it was taken. No storage I/O.
  bool isCurrentSession(AccountSessionToken token) =>
      identical(token._owner, this) && token._epoch == _epochOf(token.origin);

  int _epochOf(String origin) => _sessionEpochs[origin] ?? 0;

  void _bumpSession(String origin) {
    _sessionEpochs[origin] = _epochOf(origin) + 1;
    _routeCache.remove(origin);
  }

  /// Active mirror-independent SHA-256 account scope hash, or `null` when
  /// logged out (guest). Performs zero storage I/O.
  String? get activeAccountScope => _persistedAccountScopeHash;

  /// Loads the persisted mirror-independent account scope from secure storage
  /// during startup so cold starts and offline launches bind immediately before
  /// network verification runs.
  Future<String?> loadPersistedAccountScope() async {
    if (_persistedAccountScopeHash != null) {
      return _persistedAccountScopeHash;
    }
    final store = _store;
    if (store is! AccountScopeSessionStore) {
      return null;
    }
    try {
      final loaded = await store.readAccountScope();
      if (loaded != null && _sha256HexPattern.hasMatch(loaded)) {
        _persistedAccountScopeHash ??= loaded;
      }
    } catch (_) {
      // Best-effort hydration; never block startup on secure storage errors.
    }
    return _persistedAccountScopeHash;
  }

  /// Clears the persisted mirror-independent account scope (called on explicit
  /// logout or confirmed `NO_LOGIN`).
  Future<void> clearPersistedAccountScope() async {
    _persistedAccountScopeHash = null;
    final store = _store;
    if (store is! AccountScopeSessionStore) {
      return;
    }
    try {
      await store.deleteAccountScope();
    } catch (_) {
      // Best-effort cleanup; never block logout or login state transitions.
    }
  }

  Future<void> _persistAccountScope(String scopeHash) async {
    final store = _store;
    if (store is! AccountScopeSessionStore) {
      return;
    }
    try {
      await store.writeAccountScope(scopeHash);
    } catch (_) {
      // Local scope persistence failure must never block valid login/browsing.
    }
  }

  String _deriveAccountScopeHash(_VerifiedSession verified) {
    final rawName = verified.user.nicename.trim();
    if (rawName.isNotEmpty && rawName != _placeholderLoginNicename) {
      return sha256
          .convert(utf8.encode('wnacg-account:v1:${rawName.toLowerCase()}'))
          .toString();
    }
    final uid = verified.landingPage.parsed.firstUserId;
    if (uid != null && uid.isNotEmpty && uid != '0') {
      return sha256
          .convert(utf8.encode('wnacg-account-uid:v1:$uid'))
          .toString();
    }
    final existing = _persistedAccountScopeHash;
    if (existing != null && _sha256HexPattern.hasMatch(existing)) {
      return existing;
    }
    final rng = math.Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final token = base64UrlEncode(bytes);
    return sha256
        .convert(utf8.encode('wnacg-account-local:v1:$token'))
        .toString();
  }

  /// Mirror-independent SHA-256 account scope hash for the active verified or
  /// persisted session. No storage I/O.
  String? verifiedSessionCheckpointScope({required String host}) {
    normalizeHttpsOrigin(host);
    return _persistedAccountScopeHash;
  }

  /// Runs [body] with the current session epoch of [host] pinned: stale
  /// [expected] tokens fail before any I/O, a session change aborts the next
  /// request, and stale calls never write the route cache. Read-only calls
  /// also refuse to return data fetched across a session change.
  Future<T> _pinned<T>(
    String host,
    AccountSessionToken? expected,
    Future<T> Function() body, {
    bool readOnly = false,
    bool Function()? cancelled,
  }) async {
    final String origin;
    try {
      origin = normalizeHttpsOrigin(host);
    } on AccountException {
      if (cancelled != null && cancelled()) {
        throw const AccountRequestCancelledException();
      }
      return body();
    }
    if (expected != null &&
        (expected.origin != origin || !isCurrentSession(expected))) {
      throw const AccountSessionChangedException();
    }
    if (cancelled != null && cancelled()) {
      throw const AccountRequestCancelledException();
    }
    final epoch = _epochOf(origin);
    final result = await runZoned(
      body,
      zoneValues: <Object, Object>{
        _sessionPinKey: _SessionPin(this, origin, epoch, cancelled: cancelled),
      },
    );
    if (readOnly && _epochOf(origin) != epoch) {
      throw const AccountSessionChangedException();
    }
    if (cancelled != null && cancelled()) {
      throw const AccountRequestCancelledException();
    }
    return result;
  }

  _SessionPin? get _currentPin {
    final pin = Zone.current[_sessionPinKey];
    return pin is _SessionPin && identical(pin.owner, this) ? pin : null;
  }

  void _ensurePinnedSessionCurrent() {
    final pin = _currentPin;
    if (pin != null && !pin.scratch && pin.epoch != _epochOf(pin.origin)) {
      throw const AccountSessionChangedException();
    }
    final cancelled = pin?.cancelled;
    if (cancelled != null && cancelled()) {
      throw const AccountRequestCancelledException();
    }
  }

  Future<String?> _readStoredCookie(String origin) async {
    try {
      return await _store.readCookie(origin);
    } on AccountException {
      rethrow;
    } catch (_) {
      throw const AccountStorageException();
    }
  }

  /// Returns whether a non-empty session cookie is persisted for [host].
  Future<bool> hasSession({required String host}) async {
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _readStoredCookie(origin);
    return cookie != null && cookie.trim().isNotEmpty;
  }

  /// Removes the persisted session and route cache for [host] only.
  /// Older tokens and in-flight calls for [host] become stale first.
  Future<void> clearSession({required String host}) async {
    final origin = normalizeHttpsOrigin(host);
    final previousScope = _persistedAccountScopeHash;
    _bumpSession(origin);
    _persistedAccountScopeHash = null;
    try {
      await _store.deleteCookie(origin);
      await clearPersistedAccountScope();
    } on AccountException {
      rethrow;
    } catch (_) {
      throw const AccountStorageException();
    } finally {
      _bumpSession(origin);
      await _clearSessionCheckpoints(
        previousScope: previousScope,
        nextScope: null,
      );
    }
  }

  /// Validates [cookie] against [host] first and persists it under [host]'s
  /// isolated HTTPS origin only after login verification succeeds.
  Future<void> setCookies({
    required String host,
    required String cookie,
  }) async {
    final origin = normalizeHttpsOrigin(host);
    final sanitized = sanitizeCookieHeader(cookie);
    if (sanitized.isEmpty) {
      throw AccountException.noLogin('NO_LOGIN: NO_COOKIE');
    }
    final originUri = Uri.parse(origin);
    // Verify the candidate without touching the current session's caches.
    final verified = await runZoned(
      () => _verifySession(originUri: originUri, cookieHeader: sanitized),
      zoneValues: <Object, Object>{_sessionPinKey: _SessionPin.scratch(this)},
    );
    // Invalidate before and after the write so nothing started in between
    // can keep using the old cookie or repopulate the route cache.
    _bumpSession(origin);
    var saved = false;
    try {
      await _store.writeCookie(origin, verified.effectiveCookie);
      saved = true;
    } on AccountException {
      rethrow;
    } catch (_) {
      throw const AccountStorageException();
    } finally {
      _bumpSession(origin);
      if (saved) {
        final previousScope = _persistedAccountScopeHash;
        final nextScope = _deriveAccountScopeHash(verified);
        _persistedAccountScopeHash = nextScope;
        await _persistAccountScope(nextScope);
        await _clearSessionCheckpoints(
          previousScope: previousScope,
          nextScope: nextScope,
        );
      }
    }
  }

  /// Verifies the stored session for [host].
  ///
  /// Throws `NO_LOGIN` immediately without issuing any network request when
  /// no cookie is stored for [host]. Network failures do not clear stored
  /// credentials and do not emit `NO_LOGIN`.
  Future<LoginUser> loginUser({required String host}) {
    return _pinned(host, null, () => _loginUser(host: host), readOnly: true);
  }

  Future<LoginUser> _loginUser({required String host}) async {
    final origin = normalizeHttpsOrigin(host);
    _existingCacheFor(origin)?.loginVerified = false;
    final String cookie;
    try {
      cookie = await _requireStoredCookie(origin);
    } on AccountException catch (e) {
      if (e.kind == AccountErrorKind.noLogin) {
        final previousScope = _persistedAccountScopeHash;
        await clearPersistedAccountScope();
        if (previousScope != null) {
          await _clearSessionCheckpoints(
            previousScope: previousScope,
            nextScope: null,
          );
        }
      }
      rethrow;
    }
    final originUri = Uri.parse(origin);
    final _VerifiedSession verified;
    try {
      verified = await _verifySession(
        originUri: originUri,
        cookieHeader: cookie,
      );
    } on AccountException catch (e) {
      if (e.kind == AccountErrorKind.noLogin) {
        final previousScope = _persistedAccountScopeHash;
        await clearPersistedAccountScope();
        if (previousScope != null) {
          await _clearSessionCheckpoints(
            previousScope: previousScope,
            nextScope: null,
          );
        }
      }
      rethrow;
    }
    _ensurePinnedSessionCurrent();
    _cacheFor(origin).loginVerified = true;
    final previousScope = _persistedAccountScopeHash;
    final nextScope = _deriveAccountScopeHash(verified);
    _persistedAccountScopeHash = nextScope;
    await _persistAccountScope(nextScope);
    if (previousScope != nextScope) {
      await _clearSessionCheckpoints(
        previousScope: previousScope,
        nextScope: nextScope,
      );
    }
    return verified.user;
  }

  /// Fetches favorite partitions discovered from confirmed same-origin site links.
  Future<FavoritesPartitionResult> favoritesPartitions({
    required String host,
    bool includeVerifiedNumericFolderNames = true,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _favoritesPartitions(
        host: host,
        includeVerifiedNumericFolderNames: includeVerifiedNumericFolderNames,
      ),
      readOnly: true,
    );
  }

  Future<
    ({
      _HttpResult result,
      bool fromVerifiedLanding,
      _LoadedSessionPage? verifiedLanding,
    })
  >
  _loadFavoritesEntryResponse({
    required String origin,
    required Uri originUri,
    required String cookieHeader,
    bool tagFavoriteListIssue = false,
  }) async {
    final cachedFav = _existingCacheFor(origin)?.favoritesListUri;
    if (cachedFav != null) {
      final result = await _sendAuthenticated(
        originUri: originUri,
        initialUri: cachedFav,
        cookieHeader: cookieHeader,
        method: 'GET',
        referer: '$origin/',
        tagFavoriteListIssue: tagFavoriteListIssue,
      );
      return (
        result: result,
        fromVerifiedLanding: false,
        verifiedLanding: null,
      );
    }

    final verified = await _verifySession(
      originUri: originUri,
      cookieHeader: cookieHeader,
    );
    final landing = verified.landingPage;
    if (landing.parsed.looksLikeFavoritesPage) {
      _cacheFor(origin).favoritesListUri = landing.result.uri;
      return (
        result: landing.result,
        fromVerifiedLanding: true,
        verifiedLanding: landing,
      );
    }

    final discoveredFav =
        _existingCacheFor(origin)?.favoritesListUri ??
        landing.parsed.confirmedFavoritesLink;
    if (discoveredFav == null) {
      throw AccountException.unsupportedRoute('未在已登录页面中确认收藏夹列表入口链接');
    }

    _cacheFor(origin).favoritesListUri = discoveredFav;
    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: discoveredFav,
      cookieHeader: verified.effectiveCookie,
      method: 'GET',
      referer: landing.result.uri.toString(),
      tagFavoriteListIssue: tagFavoriteListIssue,
    );
    return (result: result, fromVerifiedLanding: false, verifiedLanding: null);
  }

  Future<FavoritesPartitionResult> _favoritesPartitions({
    required String host,
    required bool includeVerifiedNumericFolderNames,
  }) async {
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);
    final entry = await _loadFavoritesEntryResponse(
      origin: origin,
      originUri: originUri,
      cookieHeader: cookie,
    );
    final snapshot = await runSiteHtmlParse(
      _parseFavoritesPartitionsPageTask,
      _FavoritesPartitionsParseRequest(
        body: entry.result.body,
        pageUri: entry.result.uri,
        originUri: originUri,
        includeVerifiedNumericFolderNames: includeVerifiedNumericFolderNames,
        checkAuthGuards: !entry.fromVerifiedLanding,
      ),
      html: entry.result.body,
    );
    if (!entry.fromVerifiedLanding) {
      _applyDiscoveredRoutes(origin, snapshot.discoveredRoutes);
    }
    _applyPartitionCacheUpdates(
      origin,
      snapshot.partitionsResult.cachePartitionUris,
    );
    return FavoritesPartitionResult(
      partitionList: snapshot.partitionsResult.partitions,
    );
  }

  /// Fetches favorite comics for [partitionId] (`0` means all favorites) and
  /// 1-based [page]. A verification read must prove the selected folder rather
  /// than accepting whatever list an ordinary browse request can display.
  Future<FetchComicResult> favoriteList({
    required String host,
    required int partitionId,
    required int page,
    bool verifySelectedFolder = false,
    AccountSessionToken? expectedSession,
  }) {
    return favoritePageReader(
      host: host,
      partitionId: partitionId,
      verifySelectedFolder: verifySelectedFolder,
      expectedSession: expectedSession,
    )(page);
  }

  /// Returns a fresh, read-only per-scan page loader pinned to [host], the
  /// current (or [expectedSession]) session token, [partitionId], and
  /// [verifySelectedFolder]. Performs no storage or network I/O until called.
  ///
  /// The first call loads and verifies the favorites base page (reusing it
  /// directly when `page <= 1`). Later calls reuse the pinned base URI,
  /// pagination template, effective cookie, and desktop-fallback state so the
  /// standard happy path performs 1 GET per page.
  Future<FetchComicResult> Function(int page) favoritePageReader({
    required String host,
    required int partitionId,
    bool verifySelectedFolder = false,
    AccountSessionToken? expectedSession,
    bool Function()? cancelled,
  }) {
    final String origin;
    try {
      origin = normalizeHttpsOrigin(host);
    } on AccountException catch (error) {
      return (_) => Future<FetchComicResult>.error(error);
    }
    final pinnedSession = expectedSession ?? currentSessionToken(host: origin);
    _FavoritePageReaderState? state;

    return (int page) => _pinned(
      origin,
      pinnedSession,
      () async {
        if (partitionId < 0) {
          throw AccountException.unsupportedRoute('无效的收藏夹 ID');
        }
        if (verifySelectedFolder && partitionId <= 0) {
          throw AccountException.unsupportedRoute('回查只支持所选收藏夹');
        }
        final safePage = page < 1 ? 1 : page;
        var activeState = state;
        if (activeState == null) {
          final originUri = Uri.parse(origin);
          var usedDesktopFallback = false;
          final base = await _loadFavoriteBasePage(
            origin: origin,
            originUri: originUri,
            partitionId: partitionId,
            verifySelectedFolder: verifySelectedFolder,
            onDesktopFallbackUsed: () => usedDesktopFallback = true,
          );
          _ensurePinnedSessionCurrent();
          activeState = _FavoritePageReaderState(
            originUri: originUri,
            baseUri: base.pageUri,
            baseReferer: base.baseReferer,
            basePagination: base.pagination,
            cookieHeader: base.effectiveCookie,
            knownMaxPage: base.parsed.maxPage,
            usedDesktopFallback: usedDesktopFallback,
          );
          state = activeState;
          if (safePage == 1) {
            return base.parsed;
          }
        }

        _ensurePinnedSessionCurrent();
        if (safePage > activeState.knownMaxPage) {
          return FetchComicResult(
            comics: const <ComicSimple>[],
            currentPage: safePage,
            maxPage: activeState.knownMaxPage,
          );
        }

        final pageUri = _resolveReaderPaginationUri(
          activeState,
          targetPage: safePage,
          partitionId: partitionId,
        );
        if (pageUri == null) {
          throw AccountException.unsupportedRoute(
            '未在收藏夹页面中确认第 $safePage 页的分页链接路由',
          );
        }

        var usedDesktopFallback = activeState.usedDesktopFallback;
        final pageResult = await _loadFavoriteNumberedPage(
          originUri: activeState.originUri,
          baseUri: activeState.baseUri,
          cookieHeader: activeState.cookieHeader,
          pageUri: pageUri,
          targetPage: safePage,
          partitionId: partitionId,
          verifySelectedFolder: verifySelectedFolder,
          usedDesktopFallback: usedDesktopFallback,
          onDesktopFallbackUsed: () => usedDesktopFallback = true,
          referer: safePage == 1
              ? activeState.baseReferer
              : activeState.baseUri.toString(),
        );
        _ensurePinnedSessionCurrent();
        activeState.usedDesktopFallback = usedDesktopFallback;
        activeState.cookieHeader = pageResult.effectiveCookie;
        if (pageResult.parsed.maxPage > activeState.knownMaxPage) {
          activeState.knownMaxPage = pageResult.parsed.maxPage;
        }
        if (safePage > 1) {
          activeState.latestPagination = pageResult.pagination;
        }
        return pageResult.parsed;
      },
      readOnly: true,
      cancelled: cancelled,
    );
  }

  Future<_FavoriteBasePageResult> _loadFavoriteBasePage({
    required String origin,
    required Uri originUri,
    required int partitionId,
    required bool verifySelectedFolder,
    required void Function() onDesktopFallbackUsed,
  }) async {
    final cookie = await _requireStoredCookie(origin);
    final isMobileClient = _isMobileUserAgent(_userAgent);
    final cachedPartitionUri = partitionId > 0
        ? _existingCacheFor(origin)?.partitionUris[partitionId]
        : null;
    final entry = await _loadFavoritesEntryResponse(
      origin: origin,
      originUri: originUri,
      cookieHeader: cookie,
      tagFavoriteListIssue: true,
    );
    final initialOutcome = await runSiteHtmlParse(
      _parseFavoriteBasePageTask,
      _FavoriteBasePageParseRequest(
        loginVerified: _existingCacheFor(origin)?.loginVerified ?? false,
        body: entry.result.body,
        pageUri: entry.result.uri,
        originUri: originUri,
        statusCode: entry.result.statusCode,
        redirected: entry.result.redirected,
        responseUserAgent: entry.result.userAgent,
        effectiveCookie: entry.result.effectiveCookie,
        isMobileClient: isMobileClient,
        partitionId: partitionId,
        verifySelectedFolder: verifySelectedFolder,
        cachedPartitionUri: cachedPartitionUri,
        checkAuthGuards: !entry.fromVerifiedLanding,
      ),
      html: entry.result.body,
    );
    if (!entry.fromVerifiedLanding) {
      _applyDiscoveredRoutes(origin, initialOutcome.discoveredRoutes);
    }

    _applyPartitionCacheUpdates(
      origin,
      initialOutcome.partitionsResult.cachePartitionUris,
    );

    final favPageUri = initialOutcome.pageUri;
    final baseReferer = partitionId > 0 ? favPageUri.toString() : '$origin/';

    if (partitionId > 0) {
      final partitionUri = initialOutcome.effectivePartitionUri;
      if (partitionUri == null) {
        throw AccountException.unsupportedRoute(
          '未在收藏夹页面中确认分类(ID: $partitionId)对应的链接路由',
        );
      }
      if (partitionUri != favPageUri) {
        final targetResult = await _sendAuthenticated(
          originUri: originUri,
          initialUri: partitionUri,
          cookieHeader: entry.result.effectiveCookie,
          method: 'GET',
          referer: favPageUri.toString(),
          tagFavoriteListIssue: true,
        );
        final listOutcome = await runSiteHtmlParse(
          _parseFavoriteListPageTask,
          _FavoriteListPageParseRequest(
            body: targetResult.body,
            pageUri: targetResult.uri,
            originUri: originUri,
            requestedUri: partitionUri,
            statusCode: targetResult.statusCode,
            redirected: targetResult.redirected,
            responseUserAgent: targetResult.userAgent,
            effectiveCookie: targetResult.effectiveCookie,
            currentPage: 1,
            partitionId: partitionId,
            verifySelectedFolder: verifySelectedFolder,
            allowDesktopFallback: !verifySelectedFolder,
            isMobileClient: isMobileClient,
            checkNumberedPageGuards: false,
          ),
          html: targetResult.body,
        );
        final baseResult = await _completeFavoriteListParseOutcome(
          outcome: listOutcome,
          pageUri: targetResult.uri,
          originUri: originUri,
          effectiveCookie: targetResult.effectiveCookie,
          referer: baseReferer,
          currentPage: 1,
          partitionId: partitionId,
          onDesktopFallbackUsed: onDesktopFallbackUsed,
        );
        return _FavoriteBasePageResult(
          pageUri: baseResult.pageUri,
          effectiveCookie: baseResult.effectiveCookie,
          parsed: baseResult.parsed,
          pagination: baseResult.pagination,
          baseReferer: baseReferer,
        );
      }
    }

    if (initialOutcome.selectedFolderUnconfirmed) {
      throw const AccountException._invalidResponseWithDiagnostic(
        '无法确认返回的是所选收藏夹',
        issue: _FavoriteListIssue.selectedFolderUnconfirmed,
      );
    }

    final listOutcome = initialOutcome.listOutcome!;
    final baseResult = await _completeFavoriteListParseOutcome(
      outcome: listOutcome,
      pageUri: favPageUri,
      originUri: originUri,
      effectiveCookie: initialOutcome.effectiveCookie,
      referer: baseReferer,
      currentPage: 1,
      partitionId: partitionId,
      onDesktopFallbackUsed: onDesktopFallbackUsed,
    );
    return _FavoriteBasePageResult(
      pageUri: baseResult.pageUri,
      effectiveCookie: baseResult.effectiveCookie,
      parsed: baseResult.parsed,
      pagination: baseResult.pagination,
      baseReferer: baseReferer,
    );
  }

  Future<_ParsedFavoriteListPage> _loadFavoriteNumberedPage({
    required Uri originUri,
    required Uri baseUri,
    required String cookieHeader,
    required Uri pageUri,
    required int targetPage,
    required int partitionId,
    required bool verifySelectedFolder,
    required bool usedDesktopFallback,
    required void Function() onDesktopFallbackUsed,
    required String referer,
  }) async {
    if (usedDesktopFallback && !verifySelectedFolder) {
      return _fetchAndParseDesktopFavoriteListPage(
        targetUri: pageUri.removeFragment(),
        originUri: originUri,
        cookieHeader: cookieHeader,
        referer: referer,
        currentPage: targetPage,
        partitionId: partitionId,
        baseUriForPageCheck: baseUri,
      );
    }

    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: pageUri,
      cookieHeader: cookieHeader,
      method: 'GET',
      referer: referer,
      tagFavoriteListIssue: true,
    );
    final outcome = await runSiteHtmlParse(
      _parseFavoriteListPageTask,
      _FavoriteListPageParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
        requestedUri: pageUri,
        baseUriForPageCheck: baseUri,
        statusCode: result.statusCode,
        redirected: result.redirected,
        responseUserAgent: result.userAgent,
        effectiveCookie: result.effectiveCookie,
        currentPage: targetPage,
        partitionId: partitionId,
        verifySelectedFolder: verifySelectedFolder,
        allowDesktopFallback: !verifySelectedFolder && !usedDesktopFallback,
        isMobileClient: _isMobileUserAgent(_userAgent),
        checkNumberedPageGuards: true,
      ),
      html: result.body,
    );
    return _completeFavoriteListParseOutcome(
      outcome: outcome,
      pageUri: result.uri,
      originUri: originUri,
      effectiveCookie: result.effectiveCookie,
      referer: referer,
      currentPage: targetPage,
      partitionId: partitionId,
      onDesktopFallbackUsed: onDesktopFallbackUsed,
      baseUriForPageCheck: baseUri,
    );
  }

  Uri? _resolveReaderPaginationUri(
    _FavoritePageReaderState state, {
    required int targetPage,
    required int partitionId,
  }) {
    if (targetPage == 1) {
      return state.baseUri.removeFragment();
    }
    final pid = partitionId > 0 ? partitionId : null;
    final fromBase = _resolveConfirmedPaginationUriFromSnapshot(
      snapshot: state.basePagination,
      targetPage: targetPage,
      partitionId: pid,
    );
    if (fromBase != null) {
      return fromBase;
    }
    final latestPagination = state.latestPagination;
    if (latestPagination != null) {
      return _resolveConfirmedPaginationUriFromSnapshot(
        snapshot: latestPagination,
        targetPage: targetPage,
        partitionId: pid,
      );
    }
    return null;
  }

  /// Bounded, read-only single-work favorite status lookup for authenticated
  /// sessions, grounded only in the verified slide template's
  /// `window.mReader.cfg` (`logged`, `fav`, `aid`, `saveFavUrl`, `sid`).
  ///
  /// Returns `true` (favorited), `false` (confirmed absent), or `null` when
  /// guest/unauthenticated, challenged, ambiguous/series, malformed, network
  /// failure, or otherwise untrusted. Issues one GET to the same-origin slide
  /// route only; never calls save/delete routes, never loads images, and never
  /// crawls shelf pages. Stale [expectedSession] tokens, invalid origins, and
  /// cross-origin redirects are still rejected with `AccountException`.
  Future<bool?> favoriteStatus({
    required String host,
    required int comicId,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _favoriteStatus(host: host, comicId: comicId),
      readOnly: true,
    );
  }

  Future<bool?> _favoriteStatus({
    required String host,
    required int comicId,
  }) async {
    if (comicId <= 0) return null;
    final origin = normalizeHttpsOrigin(host);
    final originUri = Uri.parse(origin);
    final _HttpResult result;
    try {
      final cookie = await _requireStoredCookie(origin);
      result = await _sendAuthenticated(
        originUri: originUri,
        initialUri: originUri.resolve('/photos-slide-aid-$comicId.html'),
        cookieHeader: cookie,
        method: 'GET',
        referer: '$origin/',
        maxRedirects: 2,
      );
    } on AccountException catch (e) {
      if (e is AccountSessionChangedException ||
          e is AccountStorageException ||
          e.kind == AccountErrorKind.invalidHost ||
          e.kind == AccountErrorKind.crossOriginBlocked) {
        rethrow;
      }
      return null;
    }
    if (_isLoginPath(result.uri.path)) return null;
    return runSiteHtmlParse(
      _parseSlideFavoriteStatusTask,
      _SlideFavoriteStatusParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
        comicId: comicId,
      ),
      html: result.body,
    );
  }

  /// Adds [comicId] to [partitionId] using the verified route
  /// `/users-save_fav-id-<comicId>.html`.
  ///
  /// Supports both:
  /// 1. Confirmed same-origin `<form>` returned by `GET` (preserving hidden/CSRF
  ///    fields without duplicate writes), and
  /// 2. The verified `reader-bar` direct `POST /users-save_fav-id-<comicId>.html`
  ///    protocol (`favc_id=<partitionId>`, JSON `{ret}`) when `GET` does not
  ///    already succeed and does not render a form (requires `partitionId > 0`,
  ///    as the live site has no default bookshelf).
  Future<void> favoriteComic({
    required String host,
    required int comicId,
    required int partitionId,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _favoriteComic(
        host: host,
        comicId: comicId,
        partitionId: partitionId,
      ),
    );
  }

  Future<void> _favoriteComic({
    required String host,
    required int comicId,
    required int partitionId,
  }) async {
    if (comicId <= 0) {
      throw AccountException.invalidResponse('Invalid comicId: $comicId');
    }
    if (partitionId <= 0) {
      throw AccountException.invalidResponse('请先选择一个收藏夹分类');
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);
    final saveFavUri = originUri.resolve(verifiedSaveFavPath(comicId));

    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: saveFavUri,
      cookieHeader: cookie,
      method: 'GET',
      referer: '$origin/',
      allowMethodNotAllowed: true,
    );

    if (result.statusCode == 405) {
      final postResult = await _sendAuthenticated(
        originUri: originUri,
        initialUri: saveFavUri,
        cookieHeader: result.effectiveCookie,
        method: 'POST',
        formFields: <String, String>{'favc_id': '$partitionId'},
        referer: '$origin/',
      );
      await _assertMutationSucceeded(
        postResult,
        mode: _MutationMode.favoriteSave,
        initialUri: saveFavUri,
        originUri: originUri,
      );
      return;
    }

    final jsonStatus = _tryCheckJsonResponse(result.body);
    if (jsonStatus == _JsonStatus.noLogin) {
      throw AccountException.noLogin('NO_LOGIN: site requires login');
    }
    if (jsonStatus == _JsonStatus.success) {
      if (!_jsonConfirmsFavoriteSave(result.body, partitionId: partitionId)) {
        throw AccountException.invalidResponse(
          'GET 收藏响应缺少所选收藏夹或明确成功证据，已中止补发写入',
        );
      }
      return;
    }
    if (jsonStatus == _JsonStatus.ambiguous) {
      throw AccountException.invalidResponse('GET 收藏响应格式无法确认，已中止补发写入');
    }
    if (jsonStatus == _JsonStatus.failure) {
      if (_jsonIndicatesAlreadySavedOrDuplicate(result.body)) {
        throw AccountException.invalidResponse('GET 收藏响应提示已收藏或重复操作，已中止补发写入');
      }
      // On live wnacg mirrors (`reader-bar.20261031.js`), `save_fav` expects
      // `POST favc_id=<id>`; a bare `GET` without `favc_id` returns a JSON
      // failure without mutating state. Perform a single verified direct POST.
      final postResult = await _sendAuthenticated(
        originUri: originUri,
        initialUri: saveFavUri,
        cookieHeader: result.effectiveCookie,
        method: 'POST',
        formFields: <String, String>{'favc_id': '$partitionId'},
        referer: result.uri.toString(),
      );
      await _assertMutationSucceeded(
        postResult,
        mode: _MutationMode.favoriteSave,
        initialUri: saveFavUri,
        originUri: originUri,
      );
      return;
    }

    final snapshot = await runSiteHtmlParse(
      _parseSaveFavoritePageTask,
      _SaveFavoritePageParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
        comicId: comicId,
      ),
      html: result.body,
    );
    final form = snapshot.form;
    if (form == null) {
      if (snapshot.hasSaveSuccess && !snapshot.hasSaveFailure) {
        return;
      }
      if (snapshot.hasSaveSuccess && snapshot.hasSaveFailure) {
        throw AccountException.invalidResponse('GET 收藏响应存在冲突，已中止补发写入');
      }
      if (snapshot.hasAlertMutationSignal) {
        throw AccountException.invalidResponse('GET 收藏响应包含混合提示，已中止补发写入');
      }
      if (snapshot.hasSaveFailure) {
        throw AccountException.invalidResponse('收藏请求被站点拒绝');
      }
      if (result.uri.normalizePath().removeFragment() !=
          saveFavUri.normalizePath().removeFragment()) {
        throw AccountException.invalidResponse('GET 收藏发生跳转，响应状态不明，已中止补发写入');
      }
      if (snapshot.hasUnconfirmedForm) {
        throw AccountException.unsupportedRoute('页面包含未确认的收藏提交表单，已拒绝提交');
      }
      if (snapshot.looksLikeSelectFavoriteFolderPrompt) {
        final postResult = await _sendAuthenticated(
          originUri: originUri,
          initialUri: saveFavUri,
          cookieHeader: result.effectiveCookie,
          method: 'POST',
          formFields: <String, String>{'favc_id': '$partitionId'},
          referer: result.uri.toString(),
        );
        await _assertMutationSucceeded(
          postResult,
          mode: _MutationMode.favoriteSave,
          initialUri: saveFavUri,
          originUri: originUri,
        );
        return;
      }
      throw AccountException.invalidResponse(
        '未在 ${verifiedSaveFavPath(comicId)} 确认收藏表单或安全补发条件，已中止写入',
      );
    }

    final actionPartitionId = _extractPartitionIdFromUri(form.actionUri);
    if (actionPartitionId != null && actionPartitionId != partitionId) {
      throw AccountException.invalidResponse(
        '收藏表单目标分类($actionPartitionId)与所选分类($partitionId)冲突',
      );
    }
    for (final entry in form.hiddenFields.entries) {
      final keyLower = entry.key.toLowerCase();
      if (keyLower == 'aid' || keyLower == 'comic_id') {
        final hiddenAid = int.tryParse(entry.value.trim());
        if (hiddenAid != null && hiddenAid != comicId) {
          throw AccountException.invalidResponse(
            '收藏表单作品 ID($hiddenAid)与目标作品($comicId)不匹配',
          );
        }
      }
    }

    final fields = Map<String, String>.from(form.hiddenFields);
    final targetVal = '$partitionId';
    final partitionSelect = _pickPartitionSelect(form.selects);
    final partitionRadios = form.visibleInputs
        .where((f) => f.type == 'radio' && _isPartitionFieldName(f.name))
        .toList(growable: false);
    final partitionHiddenNames = form.hiddenFields.keys
        .where(_isExactPartitionHiddenFieldName)
        .toList(growable: false);

    if (partitionSelect != null) {
      if (!partitionSelect.options.any((opt) => opt.key == targetVal)) {
        throw AccountException.invalidResponse(
          '收藏夹分类 ID $partitionId 不在页面可选项中',
        );
      }
      _assertNoConflictingHiddenPartition(
        form.hiddenFields,
        selectedFieldName: partitionSelect.name,
        targetPartitionId: partitionId,
      );
      fields[partitionSelect.name] = targetVal;
    } else if (partitionRadios.isNotEmpty) {
      final matchingRadios = partitionRadios
          .where((f) => f.value == targetVal)
          .toList(growable: false);
      if (matchingRadios.isEmpty) {
        throw AccountException.invalidResponse(
          '收藏夹分类 ID $partitionId 不在页面单选项中',
        );
      }
      final matchedRadioNames = matchingRadios.map((f) => f.name).toSet();
      if (matchedRadioNames.length != 1) {
        throw AccountException.invalidResponse('收藏表单存在多个冲突的分类单选字段');
      }
      final radioFieldName = matchedRadioNames.single;
      _assertNoConflictingHiddenPartition(
        form.hiddenFields,
        selectedFieldName: radioFieldName,
        targetPartitionId: partitionId,
      );
      fields[radioFieldName] = targetVal;
    } else if (partitionHiddenNames.isNotEmpty) {
      for (final name in partitionHiddenNames) {
        final rawHiddenVal = (form.hiddenFields[name] ?? '').trim();
        if (rawHiddenVal.isNotEmpty && rawHiddenVal != targetVal) {
          throw AccountException.invalidResponse(
            '收藏表单隐藏分类字段($name=$rawHiddenVal)与所选分类($partitionId)冲突',
          );
        }
      }
      for (final name in partitionHiddenNames) {
        fields[name] = targetVal;
      }
    } else {
      throw AccountException.invalidResponse('收藏表单未提供可绑定所选收藏夹的字段');
    }

    final submitResult = await _submitConfirmedForm(
      originUri: originUri,
      form: form,
      fields: fields,
      cookieHeader: result.effectiveCookie,
      referer: result.uri.toString(),
    );
    await _assertMutationSucceeded(
      submitResult,
      mode: _MutationMode.favoriteSave,
      initialUri: form.actionUri,
      originUri: originUri,
    );
  }

  /// Removes a favourite item via the verified route
  /// `/users-fav_del-aid-<favouriteId>.html`.
  Future<void> deleteFavourite({
    required String host,
    required int favouriteId,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _deleteFavourite(host: host, favouriteId: favouriteId),
    );
  }

  Future<void> _deleteFavourite({
    required String host,
    required int favouriteId,
  }) async {
    if (favouriteId <= 0) {
      throw AccountException.invalidResponse(
        'Invalid favouriteId: $favouriteId',
      );
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);
    final deleteUri = originUri.resolve(verifiedDeleteFavPath(favouriteId));

    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: deleteUri,
      cookieHeader: cookie,
      method: 'GET',
      referer: (_existingCacheFor(origin)?.favoritesListUri ?? originUri)
          .toString(),
    );

    final jsonStatus = _tryCheckJsonResponse(result.body);
    if (jsonStatus == _JsonStatus.noLogin) {
      throw AccountException.noLogin('NO_LOGIN: site requires login');
    }
    if (jsonStatus == _JsonStatus.failure ||
        jsonStatus == _JsonStatus.ambiguous) {
      throw AccountException.invalidResponse('删除收藏请求被站点拒绝');
    }
    if (jsonStatus == _JsonStatus.success) {
      return;
    }

    final confirmForm = await runSiteHtmlParse(
      _parseDeleteFavouritePageTask,
      _DeleteFavouritePageParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
        deleteUri: deleteUri,
        favouriteId: favouriteId,
      ),
      html: result.body,
    );
    if (confirmForm != null) {
      final submitResult = await _submitConfirmedForm(
        originUri: originUri,
        form: confirmForm,
        fields: Map<String, String>.from(confirmForm.hiddenFields),
        cookieHeader: result.effectiveCookie,
        referer: result.uri.toString(),
      );
      await _assertMutationSucceeded(
        submitResult,
        mode: _MutationMode.favoriteDelete,
        initialUri: confirmForm.actionUri,
        originUri: originUri,
        expectedDeletedFavId: favouriteId,
      );
    }
  }

  /// Removes a favourite record via the verified mobile route
  /// `/users-fav_del-id-<favouriteRecordId>.html`.
  ///
  /// Issues a single same-origin GET with no fallback to legacy `-aid-` routes,
  /// no redirect following, and no implicit form/POST submission, requiring an
  /// explicit recognized success response.
  Future<void> deleteFavouriteRecord({
    required String host,
    required int favouriteRecordId,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _deleteFavouriteRecord(
        host: host,
        favouriteRecordId: favouriteRecordId,
      ),
    );
  }

  Future<void> _deleteFavouriteRecord({
    required String host,
    required int favouriteRecordId,
  }) async {
    if (favouriteRecordId <= 0) {
      throw AccountException.invalidResponse(
        'Invalid favouriteRecordId: $favouriteRecordId',
      );
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);
    final deleteUri = originUri.resolve(
      verifiedDeleteFavRecordPath(favouriteRecordId),
    );

    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: deleteUri,
      cookieHeader: cookie,
      method: 'GET',
      referer: (_existingCacheFor(origin)?.favoritesListUri ?? originUri)
          .toString(),
      maxRedirects: 0,
    );

    final jsonStatus = _tryCheckJsonResponse(result.body);
    if (jsonStatus == _JsonStatus.noLogin) {
      throw AccountException.noLogin('NO_LOGIN: site requires login');
    }
    if (jsonStatus == _JsonStatus.failure ||
        jsonStatus == _JsonStatus.ambiguous) {
      throw AccountException.invalidResponse('删除收藏请求被站点拒绝');
    }
    if (jsonStatus == _JsonStatus.success) {
      return;
    }

    await runSiteHtmlParse(
      _parseDeleteFavouriteRecordTask,
      _DeleteFavouriteRecordParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
      ),
      html: result.body,
    );
  }

  /// Creates a favorites partition ONLY when an explicit same-origin create
  /// form is confirmed on the fetched favorites or partition-management page.
  Future<void> createFavoritesPartition({
    required String host,
    required String name,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _createFavoritesPartition(host: host, name: name),
    );
  }

  Future<void> _createFavoritesPartition({
    required String host,
    required String name,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw AccountException.invalidResponse('收藏夹名称不能为空');
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);

    final pages = await _loadConfirmedPartitionManagePages(
      originUri: originUri,
      cookieHeader: cookie,
      target: const _PartitionManageTarget.create(),
    );

    for (final page in pages) {
      final match = page.createForm;
      if (match != null) {
        final fields = Map<String, String>.from(match.form.hiddenFields);
        fields[match.nameField] = trimmedName;
        final submitResult = await _submitConfirmedForm(
          originUri: originUri,
          form: match.form,
          fields: fields,
          cookieHeader: page.result.effectiveCookie,
          referer: page.result.uri.toString(),
        );
        await _assertMutationSucceeded(
          submitResult,
          mode: _MutationMode.partitionWrite,
          initialUri: match.form.actionUri,
          originUri: originUri,
        );
        return;
      }
    }

    throw AccountException.unsupportedRoute('未在站点页面中确认新建收藏夹表单路由，已拒绝猜测写入操作');
  }

  /// Renames a favorites partition ONLY when an explicit same-origin rename
  /// form or edit link bound to [id] is confirmed on the fetched page.
  Future<void> renameFavoritesPartition({
    required String host,
    required int id,
    required String name,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _renameFavoritesPartition(host: host, id: id, name: name),
    );
  }

  Future<void> _renameFavoritesPartition({
    required String host,
    required int id,
    required String name,
  }) async {
    final trimmedName = name.trim();
    if (id <= 0 || trimmedName.isEmpty) {
      throw AccountException.invalidResponse('无效的收藏夹 ID 或名称');
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);

    final pages = await _loadConfirmedPartitionManagePages(
      originUri: originUri,
      cookieHeader: cookie,
      target: _PartitionManageTarget.rename(id),
    );

    for (final page in pages) {
      final formMatch = page.renameForm;
      if (formMatch != null) {
        final fields = Map<String, String>.from(formMatch.form.hiddenFields);
        fields[formMatch.nameField] = trimmedName;
        final submitResult = await _submitConfirmedForm(
          originUri: originUri,
          form: formMatch.form,
          fields: fields,
          cookieHeader: page.result.effectiveCookie,
          referer: page.result.uri.toString(),
        );
        await _assertMutationSucceeded(
          submitResult,
          mode: _MutationMode.partitionWrite,
          initialUri: formMatch.form.actionUri,
          originUri: originUri,
        );
        return;
      }

      final editLink = page.actionLink;
      if (editLink != null) {
        final editResult = await _sendAuthenticated(
          originUri: originUri,
          initialUri: editLink,
          cookieHeader: page.result.effectiveCookie,
          method: 'GET',
          referer: page.result.uri.toString(),
        );
        final editForm = await runSiteHtmlParse(
          _parseRenameEditPageTask,
          _RenameEditPageParseRequest(
            body: editResult.body,
            pageUri: editResult.uri,
            originUri: originUri,
            partitionId: id,
          ),
          html: editResult.body,
        );
        if (editForm != null) {
          final fields = Map<String, String>.from(editForm.form.hiddenFields);
          fields[editForm.nameField] = trimmedName;
          final submitResult = await _submitConfirmedForm(
            originUri: originUri,
            form: editForm.form,
            fields: fields,
            cookieHeader: editResult.effectiveCookie,
            referer: editResult.uri.toString(),
          );
          await _assertMutationSucceeded(
            submitResult,
            mode: _MutationMode.partitionWrite,
            initialUri: editForm.form.actionUri,
            originUri: originUri,
          );
          return;
        }
      }
    }

    throw AccountException.unsupportedRoute(
      '未在站点页面中确认重命名收藏夹(ID: $id)的表单或链接路由，已拒绝猜测写入操作',
    );
  }

  /// Deletes a favorites partition ONLY when an explicit same-origin delete
  /// form or delete link bound to [id] is confirmed on the fetched page.
  Future<void> deleteFavoritesPartition({
    required String host,
    required int id,
    AccountSessionToken? expectedSession,
  }) {
    return _pinned(
      host,
      expectedSession,
      () => _deleteFavoritesPartition(host: host, id: id),
    );
  }

  Future<void> _deleteFavoritesPartition({
    required String host,
    required int id,
  }) async {
    if (id <= 0) {
      throw AccountException.invalidResponse('无效的收藏夹 ID: $id');
    }
    final origin = normalizeHttpsOrigin(host);
    final cookie = await _requireStoredCookie(origin);
    final originUri = Uri.parse(origin);

    final pages = await _loadConfirmedPartitionManagePages(
      originUri: originUri,
      cookieHeader: cookie,
      target: _PartitionManageTarget.delete(id),
    );

    for (final page in pages) {
      final deleteForm = page.deleteForm;
      if (deleteForm != null) {
        final submitResult = await _submitConfirmedForm(
          originUri: originUri,
          form: deleteForm,
          fields: Map<String, String>.from(deleteForm.hiddenFields),
          cookieHeader: page.result.effectiveCookie,
          referer: page.result.uri.toString(),
        );
        await _assertMutationSucceeded(
          submitResult,
          mode: _MutationMode.partitionWrite,
          initialUri: deleteForm.actionUri,
          originUri: originUri,
        );
        _existingCacheFor(origin)?.partitionUris.remove(id);
        return;
      }

      final deleteLink = page.actionLink;
      if (deleteLink != null) {
        final delResult = await _sendAuthenticated(
          originUri: originUri,
          initialUri: deleteLink,
          cookieHeader: page.result.effectiveCookie,
          method: 'GET',
          referer: page.result.uri.toString(),
        );
        final jsonStatus = _tryCheckJsonResponse(delResult.body);
        if (jsonStatus == _JsonStatus.noLogin) {
          throw AccountException.noLogin('NO_LOGIN: site requires login');
        }
        if (jsonStatus == _JsonStatus.failure ||
            jsonStatus == _JsonStatus.ambiguous) {
          throw AccountException.invalidResponse('删除收藏夹被站点拒绝');
        }
        if (jsonStatus != _JsonStatus.success) {
          final confirmForm = await runSiteHtmlParse(
            _parseDeletePartitionLinkPageTask,
            _DeletePartitionLinkParseRequest(
              body: delResult.body,
              pageUri: delResult.uri,
              originUri: originUri,
              deleteLink: deleteLink,
              partitionId: id,
            ),
            html: delResult.body,
          );
          if (confirmForm != null) {
            final submitResult = await _submitConfirmedForm(
              originUri: originUri,
              form: confirmForm,
              fields: Map<String, String>.from(confirmForm.hiddenFields),
              cookieHeader: delResult.effectiveCookie,
              referer: delResult.uri.toString(),
            );
            await _assertMutationSucceeded(
              submitResult,
              mode: _MutationMode.partitionWrite,
              initialUri: confirmForm.actionUri,
              originUri: originUri,
            );
          }
        }
        _existingCacheFor(origin)?.partitionUris.remove(id);
        return;
      }
    }

    throw AccountException.unsupportedRoute(
      '未在站点页面中确认删除收藏夹(ID: $id)的表单或链接路由，已拒绝猜测危险写操作',
    );
  }

  Future<String> _requireStoredCookie(String origin) async {
    _ensurePinnedSessionCurrent();
    final cookie = await _readStoredCookie(origin);
    _ensurePinnedSessionCurrent();
    if (cookie == null || cookie.trim().isEmpty) {
      throw AccountException.noLogin(
        'NO_LOGIN: no saved session',
        stage: AccountFailureStage.cookieReadEmpty,
      );
    }
    return cookie;
  }

  Future<_VerifiedSession> _verifySession({
    required Uri originUri,
    required String cookieHeader,
  }) async {
    final loginUri = originUri.resolve(verifiedLoginPath);
    var page = await _fetchSessionPage(
      originUri: originUri,
      targetUri: loginUri,
      cookieHeader: cookieHeader,
      referer: '$originUri/',
      allowRedirectToLoginAsNoLogin: false,
    );

    // Follow at most 2 same-origin meta-refresh or inline JS redirects if the
    // site uses one on `/users-login.html` when already logged in.
    for (var hop = 0; hop < 2; hop++) {
      final redirectTarget = page.parsed.redirectTarget;
      if (redirectTarget == null) {
        break;
      }
      if (redirectTarget.userInfo.isNotEmpty ||
          !_isSameHttpsOrigin(originUri, redirectTarget)) {
        throw AccountException.crossOriginBlocked(
          'Blocked cross-origin redirect during session check',
        );
      }
      if (_isLoginPath(redirectTarget.path)) {
        throw AccountException.noLogin(
          'NO_LOGIN: redirect back to login page',
          stage: AccountFailureStage.siteRejectedUnauthenticated,
        );
      }
      page = await _fetchSessionPage(
        originUri: originUri,
        targetUri: redirectTarget,
        cookieHeader: page.result.effectiveCookie,
        referer: page.result.uri.toString(),
        allowRedirectToLoginAsNoLogin: true,
      );
    }

    if (page.parsed.isChallenge) {
      throw AccountException.network(
        'Verification challenge returned by site',
        stage: AccountFailureStage.challengeOrBlocked,
      );
    }

    final initialUnauth = page.parsed.isUnauthenticated;
    final stayedOnLoginPath = _isLoginPath(page.result.uri.path);

    if (!initialUnauth) {
      final verified = await _tryVerifyFromLoadedPage(
        originUri: originUri,
        page: page,
        allowFallbackUserCenter: false,
      );
      if (verified != null) {
        return verified;
      }
    }

    // Real wnacg mirrors may keep returning HTTP 200 on `/users-login.html`
    // (rendering the AJAX login form without an HTTP redirect) even when the
    // session cookie is already valid, OR redirect to a mobile homepage/shell
    // without user markers. Cross-check auth-gated routes before rejecting.
    if (stayedOnLoginPath || !initialUnauth) {
      final favProbe = await _verifyViaAuthGatedFavoritesRoute(
        originUri: originUri,
        cookieHeader: page.result.effectiveCookie,
        referer: page.result.uri.toString(),
        allowDesktopFallbackOn404: !stayedOnLoginPath && !initialUnauth,
      );
      if (favProbe != null) {
        return favProbe;
      }
    }

    if (initialUnauth) {
      throw AccountException.noLogin(
        'NO_LOGIN: session is not authenticated',
        stage: AccountFailureStage.siteRejectedUnauthenticated,
      );
    }

    if (page.parsed.hasLoginLink || stayedOnLoginPath) {
      throw AccountException.noLogin(
        'NO_LOGIN: guest page returned',
        stage: AccountFailureStage.siteRejectedUnauthenticated,
      );
    }

    throw AccountException.invalidResponse(
      'Unable to confirm authenticated user from site response',
      stage: AccountFailureStage.siteSessionUnconfirmed,
    );
  }

  Future<_VerifiedSession?> _verifyViaAuthGatedFavoritesRoute({
    required Uri originUri,
    required String cookieHeader,
    required String referer,
    bool allowDesktopFallbackOn404 = false,
  }) async {
    final favUri = originUri.resolve(verifiedFavoritesPath);
    final _LoadedSessionPage favPage;
    try {
      favPage = await _fetchSessionPage(
        originUri: originUri,
        targetUri: favUri,
        cookieHeader: cookieHeader,
        referer: referer,
        allowRedirectToLoginAsNoLogin: true,
      );
    } on AccountException catch (e) {
      if (e.kind == AccountErrorKind.unsupportedRoute) {
        if (allowDesktopFallbackOn404 && _isMobileUserAgent(_userAgent)) {
          return _verifyViaDesktopAuthGatedRoutes(
            originUri: originUri,
            cookieHeader: cookieHeader,
            referer: referer,
            checkFavoritesRoute: false,
          );
        }
        return null;
      }
      rethrow;
    }

    _assertAuthenticatedSessionPage(
      favPage.parsed,
      challengeMessage: 'Verification challenge returned on favorites check',
      noLoginMessage: 'NO_LOGIN: favorites page requires login',
    );

    final verified = await _tryVerifyFromLoadedPage(
      originUri: originUri,
      page: favPage,
      allowFallbackUserCenter: !favPage.parsed.hasLoginLink,
    );
    if (verified != null) {
      return verified;
    }

    // Weak favorites-page structure (empty list, shelf links) never confirms
    // login; only a real name or same-origin logout link does.
    // Mobile theme endpoints can occasionally return an ambiguous category/nav
    // shell without explicit unauth denial or user markers. When running with a
    // mobile UA, cross-check Desktop UA on auth-gated routes so logged-in users
    // are not misclassified and guests are strictly rejected by desktop denial.
    if (_isMobileUserAgent(_userAgent)) {
      final desktopVerified = await _verifyViaDesktopAuthGatedRoutes(
        originUri: originUri,
        cookieHeader: favPage.result.effectiveCookie,
        referer: favPage.result.uri.toString(),
        checkFavoritesRoute: true,
      );
      if (desktopVerified != null) {
        return desktopVerified;
      }
    }

    if (favPage.parsed.hasLoginLink) {
      throw AccountException.noLogin(
        'NO_LOGIN: guest favorites page returned',
        stage: AccountFailureStage.siteRejectedUnauthenticated,
      );
    }

    throw AccountException.invalidResponse(
      'Unable to confirm authenticated user from site response',
      stage: AccountFailureStage.siteSessionUnconfirmed,
    );
  }

  Future<_VerifiedSession?> _verifyViaDesktopAuthGatedRoutes({
    required Uri originUri,
    required String cookieHeader,
    required String referer,
    required bool checkFavoritesRoute,
  }) async {
    var activeCookie = cookieHeader;
    var activeReferer = referer;
    var sawGuestLoginLink = false;

    final candidatePaths = <String>[
      verifiedUserCenterPath,
      if (checkFavoritesRoute) verifiedFavoritesPath,
    ];

    for (final path in candidatePaths) {
      final targetUri = originUri.resolve(path);
      final _LoadedSessionPage desktopPage;
      try {
        desktopPage = await _fetchSessionPage(
          originUri: originUri,
          targetUri: targetUri,
          cookieHeader: activeCookie,
          referer: activeReferer,
          allowRedirectToLoginAsNoLogin: true,
          userAgentOverride: accountDesktopUserAgent,
        );
      } on AccountException catch (e) {
        if (e.kind == AccountErrorKind.unsupportedRoute) {
          continue;
        }
        rethrow;
      }

      activeCookie = desktopPage.result.effectiveCookie;
      activeReferer = desktopPage.result.uri.toString();

      _assertAuthenticatedSessionPage(
        desktopPage.parsed,
        challengeMessage:
            'Verification challenge returned on desktop session check',
        noLoginMessage: 'NO_LOGIN: desktop auth-gated route requires login',
      );

      final verified = await _tryVerifyFromLoadedPage(
        originUri: originUri,
        page: desktopPage,
        allowFallbackUserCenter: false,
        userAgentOverride: accountDesktopUserAgent,
      );
      if (verified != null) {
        return verified;
      }

      if (desktopPage.parsed.hasLoginLink) {
        sawGuestLoginLink = true;
      }
    }

    if (sawGuestLoginLink) {
      throw AccountException.noLogin(
        'NO_LOGIN: desktop guest page returned',
        stage: AccountFailureStage.siteRejectedUnauthenticated,
      );
    }

    return null;
  }

  Future<_VerifiedSession?> _tryVerifyFromLoadedPage({
    required Uri originUri,
    required _LoadedSessionPage page,
    required bool allowFallbackUserCenter,
    String? userAgentOverride,
  }) async {
    _applyDiscoveredRoutes(originUri.toString(), page.parsed.discoveredRoutes);

    var currentPage = page;
    var nicename = currentPage.parsed.nicename;
    var hasLogout = currentPage.parsed.hasLogout;

    // If the landing page did not include a username, follow a confirmed
    // same-origin user-center link once (or `/users.html` when already on a
    // verified non-guest auth-gated page) to obtain user details and routes.
    if (nicename == null) {
      Uri? userCenterUri = currentPage.parsed.confirmedUserCenterLink;
      if (userCenterUri == null && allowFallbackUserCenter) {
        final candidate = originUri.resolve(verifiedUserCenterPath);
        if (candidate != currentPage.result.uri) {
          userCenterUri = candidate;
        }
      }
      if (userCenterUri != null && userCenterUri != currentPage.result.uri) {
        try {
          final userPage = await _fetchSessionPage(
            originUri: originUri,
            targetUri: userCenterUri,
            cookieHeader: currentPage.result.effectiveCookie,
            referer: currentPage.result.uri.toString(),
            userAgentOverride: userAgentOverride,
          );
          _assertAuthenticatedSessionPage(
            userPage.parsed,
            challengeMessage: 'Verification challenge returned on user center',
            noLoginMessage: 'NO_LOGIN: user center requires login',
          );
          _applyDiscoveredRoutes(
            originUri.toString(),
            userPage.parsed.discoveredRoutes,
          );
          currentPage = userPage;
          nicename = userPage.parsed.nicename;
          hasLogout = hasLogout || userPage.parsed.hasLogout;
        } on AccountException catch (e) {
          if (e.kind != AccountErrorKind.unsupportedRoute) {
            rethrow;
          }
        }
      }
    }

    if (nicename != null && nicename.isNotEmpty) {
      return _VerifiedSession(
        user: LoginUser(nicename: nicename),
        effectiveCookie: currentPage.result.effectiveCookie,
        landingPage: currentPage,
      );
    }

    if (hasLogout) {
      return _VerifiedSession(
        user: const LoginUser(nicename: '已登录用户'),
        effectiveCookie: currentPage.result.effectiveCookie,
        landingPage: currentPage,
      );
    }

    return null;
  }

  Future<_LoadedSessionPage> _loadConfirmedFavoritesPage({
    required Uri originUri,
    required String cookieHeader,
    _PartitionManageTarget? manageTarget,
  }) async {
    final origin = originUri.toString();
    final entry = await _loadFavoritesEntryResponse(
      origin: origin,
      originUri: originUri,
      cookieHeader: cookieHeader,
    );
    if (entry.fromVerifiedLanding && manageTarget == null) {
      return entry.verifiedLanding!;
    }
    final parsed = await runSiteHtmlParse(
      _parseSessionPageTask,
      _SessionPageParseRequest(
        body: entry.result.body,
        pageUri: entry.result.uri,
        originUri: originUri,
        manageTarget: manageTarget,
      ),
      html: entry.result.body,
    );
    if (!entry.fromVerifiedLanding) {
      _assertAuthenticatedSessionPage(
        parsed,
        challengeMessage: 'Verification challenge returned on favorites page',
      );
      _applyDiscoveredRoutes(origin, parsed.discoveredRoutes);
    }
    return _LoadedSessionPage(result: entry.result, parsed: parsed);
  }

  Future<List<_PartitionManagePageSnapshot>>
  _loadConfirmedPartitionManagePages({
    required Uri originUri,
    required String cookieHeader,
    required _PartitionManageTarget target,
  }) async {
    final favPage = await _loadConfirmedFavoritesPage(
      originUri: originUri,
      cookieHeader: cookieHeader,
      manageTarget: target,
    );
    final pages = <_PartitionManagePageSnapshot>[
      _PartitionManagePageSnapshot(
        result: favPage.result,
        createForm: favPage.parsed.createForm,
        renameForm: favPage.parsed.renameForm,
        deleteForm: favPage.parsed.deleteForm,
        actionLink: favPage.parsed.actionLink,
      ),
    ];
    final origin = originUri.toString();
    final discoveredManageUri =
        _existingCacheFor(origin)?.favoritesManageUri ??
        favPage.parsed.confirmedPartitionManageLink;
    final isVerifiedFallback = discoveredManageUri == null;
    final manageUri =
        discoveredManageUri ?? originUri.resolve(verifiedFavClassPath);
    if (manageUri != favPage.result.uri) {
      try {
        final manageResult = await _sendAuthenticated(
          originUri: originUri,
          initialUri: manageUri,
          cookieHeader: favPage.result.effectiveCookie,
          method: 'GET',
          referer: favPage.result.uri.toString(),
        );
        final manageParsed = await runSiteHtmlParse(
          _parsePartitionManagePageTask,
          _PartitionManagePageParseRequest(
            body: manageResult.body,
            pageUri: manageResult.uri,
            originUri: originUri,
            target: target,
          ),
          html: manageResult.body,
        );
        _cacheFor(origin).favoritesManageUri = manageResult.uri;
        pages.add(
          _PartitionManagePageSnapshot(
            result: manageResult,
            createForm: manageParsed.createForm,
            renameForm: manageParsed.renameForm,
            deleteForm: manageParsed.deleteForm,
            actionLink: manageParsed.actionLink,
          ),
        );
      } on AccountException catch (e) {
        if (!(isVerifiedFallback &&
            e.kind == AccountErrorKind.unsupportedRoute)) {
          rethrow;
        }
      }
    }
    return pages;
  }

  Future<_LoadedSessionPage> _fetchSessionPage({
    required Uri originUri,
    required Uri targetUri,
    required String cookieHeader,
    required String referer,
    bool allowRedirectToLoginAsNoLogin = true,
    String? userAgentOverride,
    int maxRedirects = 5,
    bool tagFavoriteListIssue = false,
    _PartitionManageTarget? manageTarget,
  }) async {
    final result = await _sendAuthenticated(
      originUri: originUri,
      initialUri: targetUri,
      cookieHeader: cookieHeader,
      method: 'GET',
      referer: referer,
      allowRedirectToLoginAsNoLogin: allowRedirectToLoginAsNoLogin,
      userAgentOverride: userAgentOverride,
      maxRedirects: maxRedirects,
      tagFavoriteListIssue: tagFavoriteListIssue,
    );
    final parsed = await runSiteHtmlParse(
      _parseSessionPageTask,
      _SessionPageParseRequest(
        body: result.body,
        pageUri: result.uri,
        originUri: originUri,
        manageTarget: manageTarget,
      ),
      html: result.body,
    );
    return _LoadedSessionPage(result: result, parsed: parsed);
  }

  Future<_HttpResult> _submitConfirmedForm({
    required Uri originUri,
    required _ParsedForm form,
    required Map<String, String> fields,
    required String cookieHeader,
    required String referer,
  }) async {
    if (form.actionUri.userInfo.isNotEmpty ||
        !_isSameHttpsOrigin(originUri, form.actionUri)) {
      throw AccountException.crossOriginBlocked(
        'Blocked cross-origin form submission',
      );
    }
    if (form.method == 'POST') {
      return _sendAuthenticated(
        originUri: originUri,
        initialUri: form.actionUri,
        cookieHeader: cookieHeader,
        method: 'POST',
        formFields: fields,
        referer: referer,
      );
    }
    final mergedQuery = Map<String, String>.from(form.actionUri.queryParameters)
      ..addAll(fields);
    final getUri = form.actionUri.replace(queryParameters: mergedQuery);
    return _sendAuthenticated(
      originUri: originUri,
      initialUri: getUri,
      cookieHeader: cookieHeader,
      method: 'GET',
      referer: referer,
    );
  }

  AccountException _httpInvalidResponse(
    String message,
    _FavoriteListIssue issue,
    bool tagFavoriteListIssue,
  ) => tagFavoriteListIssue
      ? AccountException._invalidResponseWithDiagnostic(message, issue: issue)
      : AccountException.invalidResponse(message);

  Future<_HttpResult> _sendAuthenticated({
    required Uri originUri,
    required Uri initialUri,
    required String cookieHeader,
    required String method,
    Map<String, String>? formFields,
    required String referer,
    bool allowRedirectToLoginAsNoLogin = true,
    bool allowMethodNotAllowed = false,
    String? userAgentOverride,
    int maxRedirects = 5,
    bool tagFavoriteListIssue = false,
  }) async {
    if (initialUri.userInfo.isNotEmpty ||
        !_isSameHttpsOrigin(originUri, initialUri)) {
      throw AccountException.crossOriginBlocked(
        'Refused to send session cookie to non-origin target',
      );
    }
    final sanitizedCookie = sanitizeCookieHeader(cookieHeader);
    if (sanitizedCookie.isEmpty) {
      throw AccountException.noLogin('NO_LOGIN: NO_COOKIE');
    }

    final persistedOrigin = normalizeHttpsOrigin(originUri.toString());
    final initialEpoch = _epochOf(persistedOrigin);
    final client = _resolveClient();
    var currentUri = initialUri;
    var currentMethod = method.toUpperCase();
    var currentFormFields = formFields;
    var currentCookie = sanitizedCookie;
    var currentReferer = referer;
    final effectiveUserAgent = userAgentOverride ?? _userAgent;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      _ensurePinnedSessionCurrent();
      if (currentUri.userInfo.isNotEmpty ||
          !_isSameHttpsOrigin(originUri, currentUri)) {
        throw AccountException.crossOriginBlocked(
          'Refused to forward session cookie across origins',
        );
      }

      final safeRefererUri = Uri.tryParse(currentReferer);
      final safeReferer =
          (safeRefererUri != null &&
              _isSameHttpsOrigin(originUri, safeRefererUri))
          ? safeRefererUri.toString()
          : '$originUri/';

      final request = http.Request(currentMethod, currentUri)
        ..followRedirects = false
        ..maxRedirects = 0
        ..headers['Cookie'] = currentCookie
        ..headers['User-Agent'] = effectiveUserAgent
        ..headers['Referer'] = safeReferer
        ..headers['Accept'] =
            'text/html,application/xhtml+xml,application/xml;q=0.9,application/json,*/*;q=0.8';

      if (currentMethod == 'POST' && currentFormFields != null) {
        request.bodyFields = currentFormFields;
      }

      http.StreamedResponse streamed;
      try {
        streamed = await client.send(request).timeout(_timeout);
      } on TimeoutException {
        throw AccountException.network('Request timeout');
      } on DohException catch (e) {
        throw AccountException.network('DoH error: ${e.message}');
      } on SocketException catch (e) {
        throw AccountException.network('Network error: ${e.message}');
      } on HandshakeException catch (e) {
        throw AccountException.network('TLS handshake error: ${e.message}');
      } on HttpException catch (e) {
        throw AccountException.network('HTTP error: ${e.message}');
      } on http.ClientException catch (e) {
        throw AccountException.network('Client network error: ${e.message}');
      }
      _ensurePinnedSessionCurrent();

      final bytes = await streamed.stream.toBytes().timeout(
        _timeout,
        onTimeout: () => throw AccountException.network('Response timeout'),
      );
      _ensurePinnedSessionCurrent();
      final body = utf8.decode(bytes, allowMalformed: true);
      final statusCode = streamed.statusCode;

      final setCookieHeader = streamed.headers['set-cookie'];
      if (setCookieHeader != null && setCookieHeader.isNotEmpty) {
        currentCookie = _mergeSameOriginSetCookies(
          currentCookie,
          setCookieHeader,
        );
      }

      if (_isRedirectStatus(statusCode)) {
        final location = streamed.headers['location']?.trim();
        if (location == null || location.isEmpty) {
          throw _httpInvalidResponse(
            'Redirect response missing Location header',
            _FavoriteListIssue.redirectOrRouteMismatch,
            tagFavoriteListIssue,
          );
        }
        final nextUri = currentUri.resolve(location);
        if (nextUri.userInfo.isNotEmpty ||
            !_isSameHttpsOrigin(originUri, nextUri)) {
          throw AccountException.crossOriginBlocked(
            'Blocked redirect to cross-origin or non-HTTPS URL',
          );
        }
        if (allowRedirectToLoginAsNoLogin && _isLoginPath(nextUri.path)) {
          throw AccountException.noLogin('NO_LOGIN: redirected to login page');
        }
        if (hop >= maxRedirects) {
          throw _httpInvalidResponse(
            'Too many same-origin redirects',
            _FavoriteListIssue.redirectOrRouteMismatch,
            tagFavoriteListIssue,
          );
        }
        if (currentMethod == 'POST' &&
            (statusCode == 307 || statusCode == 308)) {
          throw AccountException.invalidResponse(
            'POST redirect HTTP $statusCode rejected to avoid duplicate write',
          );
        }
        if (statusCode == 303 ||
            ((statusCode == 301 || statusCode == 302) &&
                currentMethod == 'POST')) {
          currentMethod = 'GET';
          currentFormFields = null;
        }
        currentReferer = currentUri.toString();
        currentUri = nextUri;
        continue;
      }

      if (statusCode == 429) {
        throw AccountException.network(
          'Rate limited HTTP 429',
          statusCode: 429,
          retryAfter: _parseRetryAfterHeader(streamed.headers['retry-after']),
        );
      }
      if (statusCode >= 500) {
        throw AccountException.network(
          'Server error HTTP $statusCode',
          statusCode: statusCode,
          retryAfter: _parseRetryAfterHeader(streamed.headers['retry-after']),
        );
      }
      if (statusCode == 401) {
        throw AccountException.noLogin('NO_LOGIN: HTTP 401');
      }
      if (statusCode == 403) {
        final isUnauthenticated = await runSiteHtmlParse(
          _parseHttp403UnauthenticatedTask,
          _Http403ParseRequest(
            body: body,
            pageUri: currentUri,
            originUri: originUri,
          ),
          html: body,
        );
        if (isUnauthenticated) {
          throw AccountException.noLogin(
            'NO_LOGIN: HTTP 403 login required',
            stage: AccountFailureStage.siteRejectedUnauthenticated,
          );
        }
        throw AccountException.network(
          'HTTP 403 blocked or verification challenge',
          stage: AccountFailureStage.challengeOrBlocked,
        );
      }
      if (statusCode == 404) {
        throw AccountException.unsupportedRoute(
          'HTTP 404 for ${currentUri.path}',
        );
      }
      if (statusCode == 405 && allowMethodNotAllowed) {
        return _HttpResult(
          uri: currentUri,
          statusCode: statusCode,
          headers: streamed.headers,
          body: body,
          effectiveCookie: currentCookie,
          userAgent: effectiveUserAgent,
          redirected: hop > 0,
        );
      }
      if (statusCode < 200 || statusCode >= 300) {
        throw _httpInvalidResponse(
          'Unexpected HTTP status $statusCode',
          _FavoriteListIssue.unexpectedHttpStatus,
          tagFavoriteListIssue,
        );
      }

      if (currentCookie != sanitizedCookie) {
        await _persistRotatedCookieIfCurrent(
          origin: persistedOrigin,
          initialEpoch: initialEpoch,
          effectiveCookie: currentCookie,
        );
      }

      return _HttpResult(
        uri: currentUri,
        statusCode: statusCode,
        headers: streamed.headers,
        body: body,
        effectiveCookie: currentCookie,
        userAgent: effectiveUserAgent,
        redirected: hop > 0,
      );
    }
    throw _httpInvalidResponse(
      'Too many redirects',
      _FavoriteListIssue.redirectOrRouteMismatch,
      tagFavoriteListIssue,
    );
  }

  Future<void> _persistRotatedCookieIfCurrent({
    required String origin,
    required int initialEpoch,
    required String effectiveCookie,
  }) async {
    if (effectiveCookie.isEmpty) {
      return;
    }
    if (_isPinDisallowedForOrigin(origin) || _epochOf(origin) != initialEpoch) {
      return;
    }
    try {
      final stored = await _store.readCookie(origin);
      if (_isPinDisallowedForOrigin(origin) ||
          _epochOf(origin) != initialEpoch) {
        return;
      }
      if (stored == null || stored.trim().isEmpty) {
        return;
      }
      final sanitizedStored = sanitizeCookieHeader(stored);
      final sanitizedEffective = sanitizeCookieHeader(effectiveCookie);
      if (sanitizedEffective.isEmpty || sanitizedEffective == sanitizedStored) {
        return;
      }
      await _store.writeCookie(origin, sanitizedEffective);
    } catch (_) {
      // Best-effort cookie rotation persistence must not disrupt valid responses.
    }
  }

  bool _isPinDisallowedForOrigin(String origin) {
    final pin = _currentPin;
    return pin != null &&
        (pin.scratch ||
            pin.origin != origin ||
            pin.epoch != _epochOf(pin.origin));
  }

  _DiscoveredOriginRoutes? _existingCacheFor(String origin) {
    if (_isPinDisallowedForOrigin(origin)) {
      return null;
    }
    return _routeCache[origin];
  }

  _DiscoveredOriginRoutes _cacheFor(String origin) {
    if (_isPinDisallowedForOrigin(origin)) {
      // Unsaved candidate or stale session: discard discovered routes.
      return _DiscoveredOriginRoutes();
    }
    return _routeCache.putIfAbsent(origin, _DiscoveredOriginRoutes.new);
  }

  void _applyDiscoveredRoutes(String origin, _DiscoveredRoutesSnapshot routes) {
    final cache = _cacheFor(origin);
    if (cache.favoritesListUri == null && routes.favoritesListUri != null) {
      cache.favoritesListUri = routes.favoritesListUri;
    }
    if (cache.favoritesManageUri == null && routes.favoritesManageUri != null) {
      cache.favoritesManageUri = routes.favoritesManageUri;
    }
  }

  void _applyPartitionCacheUpdates(String origin, Map<int, Uri> updates) {
    if (updates.isEmpty) {
      return;
    }
    _cacheFor(origin).partitionUris.addAll(updates);
  }

  Future<_ParsedFavoriteListPage> _completeFavoriteListParseOutcome({
    required _FavoriteListParseOutcome outcome,
    required Uri pageUri,
    required Uri originUri,
    required String effectiveCookie,
    required String referer,
    required int currentPage,
    required int partitionId,
    required void Function() onDesktopFallbackUsed,
    Uri? baseUriForPageCheck,
  }) {
    final page = outcome.page;
    if (page != null) {
      return Future<_ParsedFavoriteListPage>.value(page);
    }
    if (outcome.shouldFallbackToDesktop) {
      onDesktopFallbackUsed();
      return _fetchAndParseDesktopFavoriteListPage(
        targetUri: pageUri.removeFragment(),
        originUri: originUri,
        cookieHeader: effectiveCookie,
        referer: referer,
        currentPage: currentPage,
        partitionId: partitionId,
        baseUriForPageCheck: baseUriForPageCheck,
        mobileIssue: outcome.mobileIssue,
      );
    }
    throw AccountUnrecognizedFavoritesListException._(
      issue: outcome.mobileIssue,
    );
  }

  Future<_ParsedFavoriteListPage> _fetchAndParseDesktopFavoriteListPage({
    required Uri targetUri,
    required Uri originUri,
    required String cookieHeader,
    required String referer,
    required int currentPage,
    required int partitionId,
    Uri? baseUriForPageCheck,
    _FavoriteListIssue? mobileIssue,
  }) async {
    final _HttpResult desktopResult;
    try {
      desktopResult = await _sendAuthenticated(
        originUri: originUri,
        initialUri: targetUri,
        cookieHeader: cookieHeader,
        method: 'GET',
        referer: referer,
        allowRedirectToLoginAsNoLogin: true,
        userAgentOverride: accountDesktopUserAgent,
        maxRedirects: 0,
        tagFavoriteListIssue: true,
      );
    } on AccountException catch (e) {
      if (e.kind == AccountErrorKind.invalidResponse &&
          e is! AccountStorageException &&
          e is! AccountSessionChangedException &&
          e._favoriteListIssue != null) {
        throw AccountException._invalidResponseWithDiagnostic(
          e.message,
          stage: e.stage,
          issue: mobileIssue,
          desktopIssue: e._favoriteListIssue,
        );
      }
      rethrow;
    }
    return runSiteHtmlParse(
      _parseDesktopFavoriteListPageTask,
      _DesktopFavoriteListPageParseRequest(
        body: desktopResult.body,
        pageUri: desktopResult.uri,
        targetUri: targetUri,
        originUri: originUri,
        baseUriForPageCheck: baseUriForPageCheck,
        redirected: desktopResult.redirected,
        effectiveCookie: desktopResult.effectiveCookie,
        currentPage: currentPage,
        partitionId: partitionId,
        mobileIssue: mobileIssue,
      ),
      html: desktopResult.body,
    );
  }

  Future<void> _assertMutationSucceeded(
    _HttpResult result, {
    required _MutationMode mode,
    required Uri initialUri,
    required Uri originUri,
    int? expectedDeletedFavId,
  }) async {
    final jsonStatus = _tryCheckJsonResponse(result.body);
    if (jsonStatus == _JsonStatus.noLogin) {
      throw AccountException.noLogin('NO_LOGIN: site requires login');
    }
    if (jsonStatus == _JsonStatus.failure ||
        jsonStatus == _JsonStatus.ambiguous) {
      throw AccountException.invalidResponse('站点返回操作失败');
    }
    if (jsonStatus == _JsonStatus.success) {
      return;
    }

    await runSiteHtmlParse(
      _assertMutationDocumentTask,
      _MutationAssertParseRequest(
        body: result.body,
        pageUri: result.uri,
        mode: mode,
        initialUri: initialUri,
        originUri: originUri,
        expectedDeletedFavId: expectedDeletedFavId,
      ),
      html: result.body,
    );
  }
}

enum _MutationMode { favoriteSave, favoriteDelete, partitionWrite }

enum _PartitionManageAction { create, rename, delete }

class _PartitionManageTarget {
  final _PartitionManageAction action;
  final int? partitionId;

  const _PartitionManageTarget.create()
    : action = _PartitionManageAction.create,
      partitionId = null;

  const _PartitionManageTarget.rename(int id)
    : action = _PartitionManageAction.rename,
      partitionId = id;

  const _PartitionManageTarget.delete(int id)
    : action = _PartitionManageAction.delete,
      partitionId = id;
}

class _PartitionManagePageSnapshot {
  final _HttpResult result;
  final _NamedFormMatch? createForm;
  final _NamedFormMatch? renameForm;
  final _ParsedForm? deleteForm;
  final Uri? actionLink;

  const _PartitionManagePageSnapshot({
    required this.result,
    this.createForm,
    this.renameForm,
    this.deleteForm,
    this.actionLink,
  });
}

class _PartitionManagePageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final _PartitionManageTarget target;

  const _PartitionManagePageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.target,
  });
}

class _PartitionManagePageParseResult {
  final _NamedFormMatch? createForm;
  final _NamedFormMatch? renameForm;
  final _ParsedForm? deleteForm;
  final Uri? actionLink;

  const _PartitionManagePageParseResult({
    this.createForm,
    this.renameForm,
    this.deleteForm,
    this.actionLink,
  });
}

class _SessionPageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final _PartitionManageTarget? manageTarget;

  const _SessionPageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    this.manageTarget,
  });
}

class _SessionPageParseResult {
  final Uri? redirectTarget;
  final bool isChallenge;
  final bool isUnauthenticated;
  final bool hasLoginLink;
  final bool hasLogout;
  final _DiscoveredRoutesSnapshot discoveredRoutes;
  final String? nicename;
  final Uri? confirmedUserCenterLink;
  final bool looksLikeFavoritesPage;
  final Uri? confirmedFavoritesLink;
  final Uri? confirmedPartitionManageLink;
  final String? firstUserId;
  final _NamedFormMatch? createForm;
  final _NamedFormMatch? renameForm;
  final _ParsedForm? deleteForm;
  final Uri? actionLink;

  const _SessionPageParseResult({
    required this.redirectTarget,
    required this.isChallenge,
    required this.isUnauthenticated,
    required this.hasLoginLink,
    required this.hasLogout,
    required this.discoveredRoutes,
    required this.nicename,
    required this.confirmedUserCenterLink,
    required this.looksLikeFavoritesPage,
    required this.confirmedFavoritesLink,
    required this.confirmedPartitionManageLink,
    required this.firstUserId,
    this.createForm,
    this.renameForm,
    this.deleteForm,
    this.actionLink,
  });
}

class _LoadedSessionPage {
  final _HttpResult result;
  final _SessionPageParseResult parsed;

  const _LoadedSessionPage({required this.result, required this.parsed});
}

class _VerifiedSession {
  final LoginUser user;
  final String effectiveCookie;
  final _LoadedSessionPage landingPage;

  const _VerifiedSession({
    required this.user,
    required this.effectiveCookie,
    required this.landingPage,
  });
}

class _SlideFavoriteStatusParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final int comicId;

  const _SlideFavoriteStatusParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.comicId,
  });
}

class _SaveFavoritePageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final int comicId;

  const _SaveFavoritePageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.comicId,
  });
}

class _SaveFavoritePageSnapshot {
  final _ParsedForm? form;
  final bool hasSaveSuccess;
  final bool hasSaveFailure;
  final bool hasAlertMutationSignal;
  final bool hasUnconfirmedForm;
  final bool looksLikeSelectFavoriteFolderPrompt;

  const _SaveFavoritePageSnapshot({
    this.form,
    this.hasSaveSuccess = false,
    this.hasSaveFailure = false,
    this.hasAlertMutationSignal = false,
    this.hasUnconfirmedForm = false,
    this.looksLikeSelectFavoriteFolderPrompt = false,
  });
}

class _DeleteFavouritePageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final Uri deleteUri;
  final int favouriteId;

  const _DeleteFavouritePageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.deleteUri,
    required this.favouriteId,
  });
}

class _DeleteFavouriteRecordParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;

  const _DeleteFavouriteRecordParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
  });
}

class _RenameEditPageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final int partitionId;

  const _RenameEditPageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.partitionId,
  });
}

class _DeletePartitionLinkParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final Uri deleteLink;
  final int partitionId;

  const _DeletePartitionLinkParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.deleteLink,
    required this.partitionId,
  });
}

class _Http403ParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;

  const _Http403ParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
  });
}

class _MutationAssertParseRequest {
  final String body;
  final Uri pageUri;
  final _MutationMode mode;
  final Uri initialUri;
  final Uri originUri;
  final int? expectedDeletedFavId;

  const _MutationAssertParseRequest({
    required this.body,
    required this.pageUri,
    required this.mode,
    required this.initialUri,
    required this.originUri,
    this.expectedDeletedFavId,
  });
}

class _FavoritePaginationEntry {
  final Uri uri;
  final int pageNumber;

  const _FavoritePaginationEntry({required this.uri, required this.pageNumber});
}

class _FavoritePaginationSnapshot {
  final Uri baseUri;
  final List<_FavoritePaginationEntry> entries;

  const _FavoritePaginationSnapshot({
    required this.baseUri,
    required this.entries,
  });
}

class _DiscoveredRoutesSnapshot {
  final Uri? favoritesListUri;
  final Uri? favoritesManageUri;

  const _DiscoveredRoutesSnapshot({
    this.favoritesListUri,
    this.favoritesManageUri,
  });
}

class _ParsedPartitionsResult {
  final List<FavoritesPartitionDto> partitions;
  final Map<int, Uri> verifiedFolderUris;
  final Map<int, Uri> cachePartitionUris;

  const _ParsedPartitionsResult({
    required this.partitions,
    required this.verifiedFolderUris,
    required this.cachePartitionUris,
  });
}

class _FavoritesPartitionsParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final bool includeVerifiedNumericFolderNames;
  final bool checkAuthGuards;

  const _FavoritesPartitionsParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.includeVerifiedNumericFolderNames,
    this.checkAuthGuards = true,
  });
}

class _FavoritesPartitionsPageSnapshot {
  final _DiscoveredRoutesSnapshot discoveredRoutes;
  final _ParsedPartitionsResult partitionsResult;

  const _FavoritesPartitionsPageSnapshot({
    required this.discoveredRoutes,
    required this.partitionsResult,
  });
}

class _FavoriteListParseOutcome {
  final _ParsedFavoriteListPage? page;
  final bool shouldFallbackToDesktop;
  final _FavoriteListIssue? mobileIssue;

  const _FavoriteListParseOutcome.success(this.page)
    : shouldFallbackToDesktop = false,
      mobileIssue = null;

  const _FavoriteListParseOutcome.desktopFallback({required this.mobileIssue})
    : page = null,
      shouldFallbackToDesktop = true;

  const _FavoriteListParseOutcome.unrecognized({required this.mobileIssue})
    : page = null,
      shouldFallbackToDesktop = false;
}

class _FavoriteBasePageParseRequest {
  final bool loginVerified;
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final int statusCode;
  final bool redirected;
  final String responseUserAgent;
  final String effectiveCookie;
  final bool isMobileClient;
  final int partitionId;
  final bool verifySelectedFolder;
  final Uri? cachedPartitionUri;
  final bool checkAuthGuards;

  const _FavoriteBasePageParseRequest({
    required this.loginVerified,
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.statusCode,
    required this.redirected,
    required this.responseUserAgent,
    required this.effectiveCookie,
    required this.isMobileClient,
    required this.partitionId,
    required this.verifySelectedFolder,
    required this.cachedPartitionUri,
    required this.checkAuthGuards,
  });
}

class _FavoriteBasePageParseOutcome {
  final Uri pageUri;
  final String effectiveCookie;
  final _DiscoveredRoutesSnapshot discoveredRoutes;
  final _ParsedPartitionsResult partitionsResult;
  final Uri? effectivePartitionUri;
  final bool selectedFolderUnconfirmed;
  final _FavoriteListParseOutcome? listOutcome;

  const _FavoriteBasePageParseOutcome({
    required this.pageUri,
    required this.effectiveCookie,
    required this.discoveredRoutes,
    required this.partitionsResult,
    required this.effectivePartitionUri,
    required this.selectedFolderUnconfirmed,
    required this.listOutcome,
  });
}

class _FavoriteListPageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri originUri;
  final Uri requestedUri;
  final Uri? baseUriForPageCheck;
  final int statusCode;
  final bool redirected;
  final String responseUserAgent;
  final String effectiveCookie;
  final int currentPage;
  final int partitionId;
  final bool verifySelectedFolder;
  final bool allowDesktopFallback;
  final bool isMobileClient;
  final bool checkNumberedPageGuards;

  const _FavoriteListPageParseRequest({
    required this.body,
    required this.pageUri,
    required this.originUri,
    required this.requestedUri,
    this.baseUriForPageCheck,
    required this.statusCode,
    required this.redirected,
    required this.responseUserAgent,
    required this.effectiveCookie,
    required this.currentPage,
    required this.partitionId,
    required this.verifySelectedFolder,
    required this.allowDesktopFallback,
    required this.isMobileClient,
    required this.checkNumberedPageGuards,
  });
}

class _DesktopFavoriteListPageParseRequest {
  final String body;
  final Uri pageUri;
  final Uri targetUri;
  final Uri originUri;
  final Uri? baseUriForPageCheck;
  final bool redirected;
  final String effectiveCookie;
  final int currentPage;
  final int partitionId;
  final _FavoriteListIssue? mobileIssue;

  const _DesktopFavoriteListPageParseRequest({
    required this.body,
    required this.pageUri,
    required this.targetUri,
    required this.originUri,
    required this.baseUriForPageCheck,
    required this.redirected,
    required this.effectiveCookie,
    required this.currentPage,
    required this.partitionId,
    required this.mobileIssue,
  });
}

class _ParsedFavoriteListPage {
  final Uri pageUri;
  final String effectiveCookie;
  final FetchComicResult parsed;
  final _FavoritePaginationSnapshot pagination;

  const _ParsedFavoriteListPage({
    required this.pageUri,
    required this.effectiveCookie,
    required this.parsed,
    required this.pagination,
  });
}

class _FavoriteBasePageResult {
  final Uri pageUri;
  final String effectiveCookie;
  final FetchComicResult parsed;
  final _FavoritePaginationSnapshot pagination;
  final String baseReferer;

  const _FavoriteBasePageResult({
    required this.pageUri,
    required this.effectiveCookie,
    required this.parsed,
    required this.pagination,
    required this.baseReferer,
  });
}

class _FavoritePageReaderState {
  final Uri originUri;
  final Uri baseUri;
  final String baseReferer;
  final _FavoritePaginationSnapshot basePagination;
  _FavoritePaginationSnapshot? latestPagination;
  String cookieHeader;
  int knownMaxPage;
  bool usedDesktopFallback;

  _FavoritePageReaderState({
    required this.originUri,
    required this.baseUri,
    required this.baseReferer,
    required this.basePagination,
    required this.cookieHeader,
    required this.knownMaxPage,
    required this.usedDesktopFallback,
  });
}

_DiscoveredRoutesSnapshot _extractDiscoveredRoutesFromDoc({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  final Uri? favoritesListUri;
  if (_looksLikeFavoritesPage(doc, pageUri, originUri: originUri)) {
    favoritesListUri = pageUri;
  } else {
    favoritesListUri = _findConfirmedFavoritesLink(
      doc: doc,
      pageUri: pageUri,
      originUri: originUri,
    );
  }
  final favoritesManageUri = _findConfirmedPartitionManageLink(
    doc: doc,
    pageUri: pageUri,
    originUri: originUri,
  );
  return _DiscoveredRoutesSnapshot(
    favoritesListUri: favoritesListUri,
    favoritesManageUri: favoritesManageUri,
  );
}

_ParsedPartitionsResult _parsePartitionsFromDocument({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  bool includeVerifiedNumericFolderNames = true,
}) {
  final seenIds = <int>{};
  final result = <FavoritesPartitionDto>[];
  final verifiedFolderUris = <int, Uri>{};
  final cachePartitionUris = <int, Uri>{};

  for (final anchor in doc.querySelectorAll('a[href]')) {
    if (_isInsidePaginationContainer(anchor) || _isGridAction(anchor)) {
      continue;
    }
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    final actLower =
        resolved.queryParameters['act']?.trim().toLowerCase() ?? '';
    if (pathLower.contains('photos-') ||
        pathLower.contains('fav_del') ||
        pathLower.contains('save_fav') ||
        pathLower.contains('addfav') ||
        pathLower.contains('favclass') ||
        pathLower.contains('fav_class') ||
        pathLower.contains('logout') ||
        pathLower.contains('login') ||
        pathLower.contains('reg') ||
        pathLower.contains('del') ||
        pathLower.contains('edit') ||
        pathLower.contains('rename') ||
        actLower.contains('fav_del') ||
        actLower.contains('save_fav') ||
        actLower.contains('addfav') ||
        actLower.contains('logout') ||
        actLower.contains('login')) {
      continue;
    }
    if (!pathLower.contains('fav') &&
        !pathLower.contains('users') &&
        !_isFavoriteNavigationUri(resolved)) {
      continue;
    }
    final id = _extractPartitionIdFromUri(resolved);
    if (id == null || id <= 0) {
      continue;
    }
    if (_hasNonFirstFavoritePagination(resolved)) {
      continue;
    }
    final hasVerifiedFolderUri = _isVerifiedFirstFavoriteFolderUri(
      resolved,
      id,
    );
    final label = _cleanLabel(anchor.text);
    final verifiedNumericFolderName =
        includeVerifiedNumericFolderNames &&
        hasVerifiedFolderUri &&
        RegExp(r'^\d+$').hasMatch(label) &&
        (!_hasExplicitFavoritePageParam(resolved) ||
            _isInsideFolderNavContainer(anchor));
    if (label.isEmpty ||
        (_isPaginationOrGenericLabel(label) && !verifiedNumericFolderName)) {
      continue;
    }
    if (hasVerifiedFolderUri) {
      verifiedFolderUris.putIfAbsent(id, () => resolved);
    }
    if (seenIds.add(id)) {
      result.add(FavoritesPartitionDto(id: id, name: label));
      cachePartitionUris[id] = hasVerifiedFolderUri
          ? resolved
          : _stripPageSegment(resolved);
    }
  }

  final templateUris = <Uri>[];
  void addTemplate(Uri? uri) {
    if (uri != null && !templateUris.contains(uri)) {
      templateUris.add(uri);
    }
  }

  for (final uri in verifiedFolderUris.values) {
    addTemplate(uri);
  }
  final pageFolderUri = _stripPageSegment(pageUri);
  final pageFolderId = _extractPartitionIdFromUri(pageFolderUri);
  if (pageFolderId != null &&
      pageFolderId > 0 &&
      _isVerifiedFirstFavoriteFolderUri(pageFolderUri, pageFolderId)) {
    addTemplate(pageFolderUri);
  }

  // Keep existing selector options visible. Numeric <option> values are only
  // navigable when an authoritative same-folder URL/form template exists.
  for (final select in doc.querySelectorAll('select')) {
    if (_isGridAction(select)) continue;
    final selectName = select.attributes['name']?.trim() ?? '';
    final name = selectName.toLowerCase();
    if (!name.contains('fav') &&
        !name.contains('cid') &&
        !name.contains('class') &&
        !name.contains('cate')) {
      continue;
    }
    for (final option in select.querySelectorAll('option')) {
      final rawVal = option.attributes['value']?.trim() ?? '';
      if (rawVal.isEmpty) {
        continue;
      }
      final label = _cleanLabel(option.text);
      if (label.isEmpty ||
          const <String>{'全部', '全部收藏', '所有收藏'}.contains(label)) {
        continue;
      }
      int? id = int.tryParse(rawVal);
      Uri? optionUri;
      if (id == null) {
        final resolvedOption = _tryResolveSameOrigin(
          pageUri,
          rawVal,
          originUri,
        );
        if (resolvedOption != null) {
          final candidateId = _extractPartitionIdFromUri(resolvedOption);
          if (candidateId != null &&
              candidateId > 0 &&
              _isVerifiedFirstFavoriteFolderUri(resolvedOption, candidateId)) {
            id = candidateId;
            optionUri = resolvedOption;
          }
        }
      } else if (id > 0) {
        optionUri = _resolveNumericSelectFolderUri(
          select: select,
          selectName: selectName,
          partitionId: id,
          pageUri: pageUri,
          originUri: originUri,
          templateUris: templateUris,
        );
      }
      if (id == null || id <= 0) {
        continue;
      }
      final resolvedOptionUri = optionUri;
      if (resolvedOptionUri != null) {
        final hadVerified = verifiedFolderUris.containsKey(id);
        verifiedFolderUris.putIfAbsent(id, () => resolvedOptionUri);
        if (!hadVerified) {
          cachePartitionUris[id] = resolvedOptionUri;
        }
      }
      if (seenIds.add(id)) {
        result.add(FavoritesPartitionDto(id: id, name: label));
      }
    }
  }

  return _ParsedPartitionsResult(
    partitions: result,
    verifiedFolderUris: verifiedFolderUris,
    cachePartitionUris: cachePartitionUris,
  );
}

({FetchComicResult parsed, _FavoritePaginationSnapshot pagination})
_parseFavoriteListDocument({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int currentPage,
  bool verifyMembership = false,
  String rawBody = '',
}) {
  final comics = <ComicSimple>[];
  final seenComicIds = <int>{};
  final comicIndexById = <int, int>{};
  final mobileCardCache = <dom.Element, _MobileCardMatch?>{};
  final hasFavoritesList = doc
      .querySelectorAll('.fav_list, #fav_list')
      .any((el) => !_isInExcludedFavoriteRegion(el));

  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final comicId = _extractComicAid(resolved.path);
    if (comicId == null || comicId <= 0) {
      continue;
    }
    if (verifyMembership) {
      if (seenComicIds.contains(comicId)) {
        continue;
      }
      final container = _findVerifiedFavoriteMemberCard(
        anchor,
        comicId: comicId,
        pageUri: pageUri,
        originUri: originUri,
        hasFavoritesList: hasFavoritesList,
        mobileCardCache: mobileCardCache,
      );
      // A preceding sidebar/promo link for the same comic is not a member and
      // must not consume the dedupe slot for the real favorite card.
      if (container == null || !seenComicIds.add(comicId)) {
        continue;
      }
      final title = _extractComicTitle(container, anchor);
      final cover = _extractComicCover(container, originUri, pageUri: pageUri);
      final cachedMobile = mobileCardCache[container];
      final favId = cachedMobile != null
          ? cachedMobile.favId
          : _extractVerifiedDeleteFavId(
              container,
              pageUri: pageUri,
              originUri: originUri,
            );
      final favRecordId = cachedMobile?.favRecordId ?? 0;
      comics.add(
        ComicSimple(
          id: comicId,
          cover: cover,
          title: title,
          favouriteId: favId,
          favouriteRecordId: favRecordId,
        ),
      );
      continue;
    }

    if (_isInExcludedFavoriteRegion(anchor)) {
      continue;
    }
    final mobileMatch = _findConfirmedMobileFavoriteCard(
      anchor,
      comicId: comicId,
      pageUri: pageUri,
      originUri: originUri,
      hasFavoritesList: hasFavoritesList,
      cardCache: mobileCardCache,
    );
    if (mobileMatch == null &&
        _isInMobileEnvelope(anchor, hasFavoritesList: hasFavoritesList)) {
      continue;
    }
    final container =
        mobileMatch?.card ??
        _findComicCardContainer(
          anchor,
          comicId,
          pageUri: pageUri,
          originUri: originUri,
        );
    if (container == null) {
      continue;
    }
    final favId = mobileMatch != null
        ? mobileMatch.favId
        : _extractVerifiedDeleteFavId(
            container,
            pageUri: pageUri,
            originUri: originUri,
          );
    final favRecordId = mobileMatch?.favRecordId ?? 0;
    final inFavoritesList = _isInsideFavoritesList(container);
    if (mobileMatch == null &&
        !inFavoritesList &&
        favId <= 0 &&
        !_isFavoriteCardElement(container)) {
      continue;
    }
    final existingIndex = comicIndexById[comicId];
    if (existingIndex != null) {
      // Never allow an earlier non-delete/loose mention of the same comic to
      // mask a later trusted shelf card carrying a verified delete binding.
      final existing = comics[existingIndex];
      final existingHasDelete =
          existing.favouriteId > 0 || existing.favouriteRecordId > 0;
      final incomingHasDelete = favId > 0 || favRecordId > 0;
      if (!existingHasDelete && incomingHasDelete) {
        comics[existingIndex] = ComicSimple(
          id: comicId,
          cover: _extractComicCover(container, originUri, pageUri: pageUri),
          title: _extractComicTitle(container, anchor),
          favouriteId: favId,
          favouriteRecordId: favRecordId,
        );
      }
      continue;
    }
    comicIndexById[comicId] = comics.length;
    comics.add(
      ComicSimple(
        id: comicId,
        cover: _extractComicCover(container, originUri, pageUri: pageUri),
        title: _extractComicTitle(container, anchor),
        favouriteId: favId,
        favouriteRecordId: favRecordId,
      ),
    );
  }

  // Maintenance pages and navigation-only shells on a cached route must not
  // masquerade as a confirmed empty collection. Real cards above are honored
  // without a wrapper; otherwise only an explicit empty list shell proves it.
  if (comics.isEmpty && !hasFavoritesList) {
    final issue = _classifyUnrecognizedFavoriteList(
      doc: doc,
      rawBody: rawBody,
      pageUri: pageUri,
      originUri: originUri,
    );
    throw AccountUnrecognizedFavoritesListException._(issue: issue);
  }

  final pagination = _collectFavoritePaginationSnapshot(
    doc: doc,
    baseUri: pageUri,
    originUri: originUri,
  );
  var maxPage = currentPage < 1 ? 1 : currentPage;
  for (final entry in pagination.entries) {
    if (entry.pageNumber > maxPage) {
      maxPage = entry.pageNumber;
    }
  }

  return (
    parsed: FetchComicResult(
      comics: comics,
      currentPage: currentPage,
      maxPage: maxPage,
    ),
    pagination: pagination,
  );
}

bool _canFallbackToDesktopFavoriteListDoc({
  required bool verifiedAllShelfShell,
  required dom.Document doc,
  required Uri pageUri,
  required String rawBody,
  required int statusCode,
  required bool redirected,
  required String responseUserAgent,
  required bool isMobileClient,
  required Uri requestedUri,
  required Uri originUri,
  required int expectedPage,
  required int partitionId,
  bool? hasConfirmedUserFolder,
}) {
  if (!isMobileClient || !_isMobileUserAgent(responseUserAgent)) {
    return false;
  }
  if (statusCode < 200 || statusCode >= 300) {
    return false;
  }
  if (redirected) {
    return false;
  }
  if (requestedUri.userInfo.isNotEmpty ||
      pageUri.normalizePath().removeFragment() !=
          requestedUri.normalizePath().removeFragment() ||
      _isLoginPath(pageUri.path) ||
      !_isConfirmedFavoritePageResponse(
        pageUri,
        baseUri: requestedUri,
        originUri: originUri,
        expectedPage: expectedPage,
        partitionId: partitionId > 0 ? partitionId : null,
      ) ||
      !_matchesExpectedFavoritePartition(pageUri, partitionId)) {
    return false;
  }
  if (_hasMetaRefresh(doc) ||
      _extractSameOriginJsRedirectUri(doc, pageUri, originUri) != null) {
    return false;
  }
  if (_isChallengeDocument(doc, rawBody) ||
      _isUnauthenticatedDocument(doc, pageUri, originUri: originUri) ||
      _hasLoginPasswordForm(doc)) {
    return false;
  }
  final hasLogout = _hasLogoutLink(doc, pageUri: pageUri, originUri: originUri);
  if (_hasLoginLink(doc) && !hasLogout) {
    return false;
  }
  if (_looksLikeErrorOrMaintenanceDocument(doc, rawBody)) {
    return false;
  }
  // A verified session can receive a mobile shell without user or list
  // markers. Only probe the canonical all-shelf URL, never infer an empty list.
  if (verifiedAllShelfShell &&
      expectedPage == 1 &&
      partitionId == 0 &&
      pageUri == originUri.resolve(verifiedFavoritesPath)) {
    return true;
  }
  final hasAuthSignal =
      hasLogout ||
      _extractNicename(doc, pageUri: pageUri, originUri: originUri) != null;
  if (!hasAuthSignal) {
    return false;
  }
  final hasUserFolder =
      hasConfirmedUserFolder ??
      _parsePartitionsFromDocument(
        doc: doc,
        pageUri: pageUri,
        originUri: originUri,
        includeVerifiedNumericFolderNames: true,
      ).partitions.any((p) => p.id > 0);
  return hasUserFolder ||
      _hasNonExcludedComicAidAnchor(
        doc,
        pageUri: pageUri,
        originUri: originUri,
      );
}

_FavoriteListParseOutcome _analyzeFavoriteListDocument({
  bool loginVerified = false,
  required dom.Document doc,
  required Uri pageUri,
  required String rawBody,
  required int statusCode,
  required bool redirected,
  required String responseUserAgent,
  required String effectiveCookie,
  required Uri requestedUri,
  required Uri originUri,
  required int currentPage,
  required int partitionId,
  required bool verifySelectedFolder,
  required bool allowDesktopFallback,
  required bool isMobileClient,
  bool? hasConfirmedUserFolder,
}) {
  try {
    final result = _parseFavoriteListDocument(
      doc: doc,
      pageUri: pageUri,
      originUri: originUri,
      currentPage: currentPage,
      verifyMembership: verifySelectedFolder,
      rawBody: rawBody,
    );
    return _FavoriteListParseOutcome.success(
      _ParsedFavoriteListPage(
        pageUri: pageUri,
        effectiveCookie: effectiveCookie,
        parsed: result.parsed,
        pagination: result.pagination,
      ),
    );
  } on AccountUnrecognizedFavoritesListException catch (mobileError) {
    final canFallback =
        allowDesktopFallback &&
        !verifySelectedFolder &&
        _canFallbackToDesktopFavoriteListDoc(
          verifiedAllShelfShell: loginVerified &&
              mobileError._favoriteListIssue ==
                  _FavoriteListIssue.noRecognizedListOrCards,
          doc: doc,
          pageUri: pageUri,
          rawBody: rawBody,
          statusCode: statusCode,
          redirected: redirected,
          responseUserAgent: responseUserAgent,
          isMobileClient: isMobileClient,
          requestedUri: requestedUri,
          originUri: originUri,
          expectedPage: currentPage,
          partitionId: partitionId,
          hasConfirmedUserFolder: hasConfirmedUserFolder,
        );
    if (canFallback) {
      return _FavoriteListParseOutcome.desktopFallback(
        mobileIssue: mobileError._favoriteListIssue,
      );
    }
    return _FavoriteListParseOutcome.unrecognized(
      mobileIssue: mobileError._favoriteListIssue,
    );
  }
}

_FavoritesPartitionsPageSnapshot _parseFavoritesPartitionsPageTask(
  _FavoritesPartitionsParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  if (request.checkAuthGuards) {
    _assertAuthenticatedDocument(
      doc,
      rawBody: request.body,
      pageUri: request.pageUri,
      originUri: request.originUri,
      challengeMessage: 'Verification challenge returned on favorites page',
    );
  }
  return _FavoritesPartitionsPageSnapshot(
    discoveredRoutes: _extractDiscoveredRoutesFromDoc(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    partitionsResult: _parsePartitionsFromDocument(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
      includeVerifiedNumericFolderNames:
          request.includeVerifiedNumericFolderNames,
    ),
  );
}

void _assertAuthenticatedSessionPage(
  _SessionPageParseResult parsed, {
  required String challengeMessage,
  String noLoginMessage = 'NO_LOGIN: login required',
}) {
  if (parsed.isChallenge) {
    throw AccountException.network(
      challengeMessage,
      stage: AccountFailureStage.challengeOrBlocked,
    );
  }
  if (parsed.isUnauthenticated) {
    throw AccountException.noLogin(noLoginMessage);
  }
}

_PartitionManagePageParseResult _extractPartitionManageControls({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required _PartitionManageTarget target,
}) {
  switch (target.action) {
    case _PartitionManageAction.create:
      return _PartitionManagePageParseResult(
        createForm: _findCreatePartitionForm(
          doc: doc,
          pageUri: pageUri,
          originUri: originUri,
        ),
      );
    case _PartitionManageAction.rename:
      final partitionId = target.partitionId!;
      return _PartitionManagePageParseResult(
        renameForm: _findRenamePartitionForm(
          doc: doc,
          pageUri: pageUri,
          originUri: originUri,
          partitionId: partitionId,
        ),
        actionLink: _findPartitionActionLink(
          doc: doc,
          pageUri: pageUri,
          originUri: originUri,
          partitionId: partitionId,
          isDelete: false,
        ),
      );
    case _PartitionManageAction.delete:
      final partitionId = target.partitionId!;
      return _PartitionManagePageParseResult(
        deleteForm: _findDeletePartitionForm(
          doc: doc,
          pageUri: pageUri,
          originUri: originUri,
          partitionId: partitionId,
        ),
        actionLink: _findPartitionActionLink(
          doc: doc,
          pageUri: pageUri,
          originUri: originUri,
          partitionId: partitionId,
          isDelete: true,
        ),
      );
  }
}

_SessionPageParseResult _parseSessionPageTask(
  _SessionPageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  final redirectTarget =
      _extractMetaRefreshUri(doc, request.pageUri) ??
      (_hasLoginPasswordForm(doc)
          ? null
          : _extractSameOriginJsRedirectUri(
              doc,
              request.pageUri,
              request.originUri,
            ));
  String? firstUserId;
  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href'] ?? '';
    final match = AccountService._userIdHrefPattern.firstMatch(href);
    final uid = match?.group(1);
    if (uid != null && uid.isNotEmpty && uid != '0') {
      firstUserId = uid;
      break;
    }
  }
  final manageControls = request.manageTarget == null
      ? null
      : _extractPartitionManageControls(
          doc: doc,
          pageUri: request.pageUri,
          originUri: request.originUri,
          target: request.manageTarget!,
        );
  return _SessionPageParseResult(
    redirectTarget: redirectTarget,
    isChallenge: _isChallengeDocument(doc, request.body),
    isUnauthenticated: _isUnauthenticatedDocument(
      doc,
      request.pageUri,
      originUri: request.originUri,
    ),
    hasLoginLink: _hasLoginLink(doc),
    hasLogout: _hasLogoutLink(
      doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    discoveredRoutes: _extractDiscoveredRoutesFromDoc(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    nicename: _extractNicename(
      doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    confirmedUserCenterLink: _findConfirmedUserCenterLink(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    looksLikeFavoritesPage: _looksLikeFavoritesPage(
      doc,
      request.pageUri,
      originUri: request.originUri,
    ),
    confirmedFavoritesLink: _findConfirmedFavoritesLink(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    confirmedPartitionManageLink: _findConfirmedPartitionManageLink(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
    ),
    firstUserId: firstUserId,
    createForm: manageControls?.createForm,
    renameForm: manageControls?.renameForm,
    deleteForm: manageControls?.deleteForm,
    actionLink: manageControls?.actionLink,
  );
}

_PartitionManagePageParseResult _parsePartitionManagePageTask(
  _PartitionManagePageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    doc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage:
        'Verification challenge returned on partition management page',
  );
  return _extractPartitionManageControls(
    doc: doc,
    pageUri: request.pageUri,
    originUri: request.originUri,
    target: request.target,
  );
}

bool? _parseSlideFavoriteStatusTask(_SlideFavoriteStatusParseRequest request) {
  final doc = html_parser.parse(request.body);
  if (_isChallengeDocument(doc, request.body)) return null;
  if (_isUnauthenticatedDocument(
    doc,
    request.pageUri,
    originUri: request.originUri,
  )) {
    return null;
  }
  return parseFavoriteStatusFromSlideDocument(
    doc,
    requestUri: request.pageUri,
    originUri: request.originUri,
    comicId: request.comicId,
    rawHtml: request.body,
  );
}

_SaveFavoritePageSnapshot _parseSaveFavoritePageTask(
  _SaveFavoritePageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    doc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage: 'Verification challenge returned on save_fav',
  );
  final formLookup = _findSaveFavoriteForm(
    doc: doc,
    pageUri: request.pageUri,
    originUri: request.originUri,
    comicId: request.comicId,
  );
  if (formLookup.form != null) {
    return _SaveFavoritePageSnapshot(form: formLookup.form);
  }
  return _SaveFavoritePageSnapshot(
    hasSaveSuccess: _looksLikeMutationSuccess(
      request.body,
      doc: doc,
      mode: _MutationMode.favoriteSave,
    ),
    hasSaveFailure: _looksLikeMutationFailure(doc, request.body),
    hasAlertMutationSignal: _hasAlertMutationSignal(
      doc,
      mode: _MutationMode.favoriteSave,
    ),
    hasUnconfirmedForm: formLookup.hasUnconfirmedForm,
    looksLikeSelectFavoriteFolderPrompt: _looksLikeSelectFavoriteFolderPrompt(
      doc,
      request.body,
    ),
  );
}

_ParsedForm? _parseDeleteFavouritePageTask(
  _DeleteFavouritePageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    doc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage: 'Verification challenge returned on fav_del',
  );
  if (_looksLikeMutationFailure(doc, request.body)) {
    throw AccountException.invalidResponse('站点返回操作失败');
  }
  if (_looksLikeMutationSuccess(
    request.body,
    doc: doc,
    mode: _MutationMode.favoriteDelete,
  )) {
    return null;
  }
  final stayedOnDeleteRoute =
      request.pageUri.normalizePath().removeFragment() ==
      request.deleteUri.normalizePath().removeFragment();
  if (stayedOnDeleteRoute) {
    final confirmLookup = _findDeleteFavConfirmForm(
      doc: doc,
      pageUri: request.pageUri,
      originUri: request.originUri,
      favouriteId: request.favouriteId,
    );
    if (confirmLookup.form != null) {
      return confirmLookup.form;
    }
    if (confirmLookup.hasUnconfirmedForm) {
      throw AccountException.unsupportedRoute(
        '删除收藏确认表单未绑定目标收藏(ID: ${request.favouriteId})，已拒绝提交',
      );
    }
  }
  _assertMutationDocumentSucceeded(
    doc: doc,
    body: request.body,
    pageUri: request.pageUri,
    mode: _MutationMode.favoriteDelete,
    initialUri: request.deleteUri,
    originUri: request.originUri,
    expectedDeletedFavId: request.favouriteId,
  );
  return null;
}

void _parseDeleteFavouriteRecordTask(
  _DeleteFavouriteRecordParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    doc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage: 'Verification challenge returned on fav_del',
    rejectGuestLoginPage: true,
  );
  if (_looksLikeMutationFailure(doc, request.body)) {
    throw AccountException.invalidResponse('站点返回操作失败');
  }
  if (_looksLikeMutationSuccess(
    request.body,
    doc: doc,
    mode: _MutationMode.favoriteDelete,
  )) {
    return;
  }
  throw AccountException.invalidResponse('站点响应未确认删除收藏成功');
}

_NamedFormMatch? _parseRenameEditPageTask(
  _RenameEditPageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  return _findRenamePartitionForm(
    doc: doc,
    pageUri: request.pageUri,
    originUri: request.originUri,
    partitionId: request.partitionId,
    allowSingleEditFormOnDedicatedPage: true,
  );
}

_ParsedForm? _parseDeletePartitionLinkPageTask(
  _DeletePartitionLinkParseRequest request,
) {
  final delDoc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    delDoc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage: 'Verification challenge returned on partition delete',
  );
  final confirmForm = _findDeletePartitionForm(
    doc: delDoc,
    pageUri: request.pageUri,
    originUri: request.originUri,
    partitionId: request.partitionId,
  );
  if (confirmForm != null) {
    return confirmForm;
  }
  _assertMutationDocumentSucceeded(
    doc: delDoc,
    body: request.body,
    pageUri: request.pageUri,
    mode: _MutationMode.partitionWrite,
    initialUri: request.deleteLink,
    originUri: request.originUri,
  );
  return null;
}

bool _parseHttp403UnauthenticatedTask(_Http403ParseRequest request) {
  final doc = html_parser.parse(request.body);
  if (_isChallengeDocument(doc, request.body)) {
    return false;
  }
  return _isUnauthenticatedDocument(
    doc,
    request.pageUri,
    originUri: request.originUri,
    requireLoginCueForGenericPermissionPhrase: true,
  );
}

void _assertMutationDocumentTask(_MutationAssertParseRequest request) {
  final doc = html_parser.parse(request.body);
  _assertMutationDocumentSucceeded(
    doc: doc,
    body: request.body,
    pageUri: request.pageUri,
    mode: request.mode,
    initialUri: request.initialUri,
    originUri: request.originUri,
    expectedDeletedFavId: request.expectedDeletedFavId,
  );
}

void _assertMutationDocumentSucceeded({
  required dom.Document doc,
  required String body,
  required Uri pageUri,
  required _MutationMode mode,
  required Uri initialUri,
  required Uri originUri,
  int? expectedDeletedFavId,
}) {
  _assertAuthenticatedDocument(
    doc,
    rawBody: body,
    pageUri: pageUri,
    originUri: originUri,
    challengeMessage: 'Verification challenge returned on mutation',
  );
  if (_looksLikeMutationFailure(doc, body)) {
    throw AccountException.invalidResponse('站点返回操作失败');
  }
  if (_looksLikeMutationSuccess(body, doc: doc, mode: mode)) {
    return;
  }

  // Some server routes respond with a 302 redirect back to the favorites or
  // partition-management listing after mutating state.
  final redirectedAway = pageUri.path != initialUri.path;
  final hasGuestLoginOnly =
      _hasLoginLink(doc) &&
      !_hasLogoutLink(doc, pageUri: pageUri, originUri: originUri);
  final redirectedToFavorites = _looksLikeFavoritesPage(
    doc,
    pageUri,
    originUri: originUri,
  );
  final favoriteSaveRedirectConfirmed =
      mode == _MutationMode.favoriteSave &&
      redirectedToFavorites &&
      _hasFavoritesPageStructureMarkers(
        doc: doc,
        pageUri: pageUri,
        originUri: originUri,
      );
  if (redirectedAway &&
      !hasGuestLoginOnly &&
      ((mode != _MutationMode.favoriteSave &&
              (redirectedToFavorites ||
                  (mode == _MutationMode.partitionWrite &&
                      _isPartitionManagePath(pageUri.path.toLowerCase())))) ||
          favoriteSaveRedirectConfirmed)) {
    if (mode == _MutationMode.favoriteDelete &&
        expectedDeletedFavId != null &&
        expectedDeletedFavId > 0 &&
        _docContainsVerifiedDeleteFavId(
          doc,
          pageUri: pageUri,
          originUri: originUri,
          favouriteId: expectedDeletedFavId,
        )) {
      throw AccountException.invalidResponse('删除收藏后目标仍在列表中，操作未确认生效');
    }
    return;
  }

  throw AccountException.invalidResponse('站点响应未确认操作成功');
}

_FavoriteBasePageParseOutcome _analyzeFavoriteBaseDocument({
  required dom.Document doc,
  required _FavoriteBasePageParseRequest request,
}) {
  if (request.checkAuthGuards) {
    _assertAuthenticatedDocument(
      doc,
      rawBody: request.body,
      pageUri: request.pageUri,
      originUri: request.originUri,
      challengeMessage: 'Verification challenge returned on favorites page',
    );
  }
  final discoveredRoutes = _extractDiscoveredRoutesFromDoc(
    doc: doc,
    pageUri: request.pageUri,
    originUri: request.originUri,
  );
  final partitionsResult = _parsePartitionsFromDocument(
    doc: doc,
    pageUri: request.pageUri,
    originUri: request.originUri,
    includeVerifiedNumericFolderNames: true,
  );
  final hasFavPageUserFolder = partitionsResult.partitions.any((p) => p.id > 0);
  final Uri? effectivePartitionUri;
  if (request.partitionId > 0) {
    effectivePartitionUri = request.verifySelectedFolder
        ? partitionsResult.verifiedFolderUris[request.partitionId]
        : (partitionsResult.verifiedFolderUris[request.partitionId] ??
              request.cachedPartitionUri);
  } else {
    effectivePartitionUri = null;
  }

  final isTargetPage =
      request.partitionId == 0 ||
      (effectivePartitionUri != null &&
          effectivePartitionUri == request.pageUri);
  if (!isTargetPage) {
    return _FavoriteBasePageParseOutcome(
      pageUri: request.pageUri,
      effectiveCookie: request.effectiveCookie,
      discoveredRoutes: discoveredRoutes,
      partitionsResult: partitionsResult,
      effectivePartitionUri: effectivePartitionUri,
      selectedFolderUnconfirmed: false,
      listOutcome: null,
    );
  }

  if (request.partitionId > 0 &&
      request.verifySelectedFolder &&
      !_isVerifiedSelectedFavoritePageFromDoc(
        doc: doc,
        pageUri: request.pageUri,
        rawBody: request.body,
        selectedUri: effectivePartitionUri!,
        originUri: request.originUri,
        partitionId: request.partitionId,
      )) {
    return _FavoriteBasePageParseOutcome(
      pageUri: request.pageUri,
      effectiveCookie: request.effectiveCookie,
      discoveredRoutes: discoveredRoutes,
      partitionsResult: partitionsResult,
      effectivePartitionUri: effectivePartitionUri,
      selectedFolderUnconfirmed: true,
      listOutcome: null,
    );
  }

  final requestedUri = request.partitionId > 0
      ? effectivePartitionUri!
      : request.pageUri;
  final listOutcome = _analyzeFavoriteListDocument(
    loginVerified: request.loginVerified,
    doc: doc,
    pageUri: request.pageUri,
    rawBody: request.body,
    statusCode: request.statusCode,
    redirected: request.redirected,
    responseUserAgent: request.responseUserAgent,
    effectiveCookie: request.effectiveCookie,
    requestedUri: requestedUri,
    originUri: request.originUri,
    currentPage: 1,
    partitionId: request.partitionId,
    verifySelectedFolder: request.verifySelectedFolder,
    allowDesktopFallback: !request.verifySelectedFolder,
    isMobileClient: request.isMobileClient,
    hasConfirmedUserFolder: hasFavPageUserFolder,
  );
  return _FavoriteBasePageParseOutcome(
    pageUri: request.pageUri,
    effectiveCookie: request.effectiveCookie,
    discoveredRoutes: discoveredRoutes,
    partitionsResult: partitionsResult,
    effectivePartitionUri: effectivePartitionUri,
    selectedFolderUnconfirmed: false,
    listOutcome: listOutcome,
  );
}

_FavoriteBasePageParseOutcome _parseFavoriteBasePageTask(
  _FavoriteBasePageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  return _analyzeFavoriteBaseDocument(doc: doc, request: request);
}

_FavoriteListParseOutcome _parseFavoriteListPageTask(
  _FavoriteListPageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  if (request.checkNumberedPageGuards) {
    _assertAuthenticatedDocument(
      doc,
      rawBody: request.body,
      pageUri: request.pageUri,
      originUri: request.originUri,
      challengeMessage: 'Verification challenge returned on favorites page',
      rejectGuestLoginPage: true,
      guestLoginMessage: 'NO_LOGIN: guest favorites page returned',
    );
    if (!_isConfirmedFavoritePageResponse(
      request.pageUri,
      baseUri: request.baseUriForPageCheck ?? request.requestedUri,
      originUri: request.originUri,
      expectedPage: request.currentPage,
      partitionId: request.partitionId > 0 ? request.partitionId : null,
    )) {
      throw AccountException._invalidResponseWithDiagnostic(
        '无法确认返回的是收藏夹第 ${request.currentPage} 页',
        issue: _FavoriteListIssue.paginationUnconfirmed,
      );
    }
  }
  if (request.verifySelectedFolder &&
      request.partitionId > 0 &&
      !_isVerifiedSelectedFavoritePageFromDoc(
        doc: doc,
        pageUri: request.pageUri,
        rawBody: request.body,
        selectedUri: request.requestedUri,
        originUri: request.originUri,
        partitionId: request.partitionId,
        expectedPage: request.currentPage,
      )) {
    throw const AccountException._invalidResponseWithDiagnostic(
      '无法确认返回的是所选收藏夹',
      issue: _FavoriteListIssue.selectedFolderUnconfirmed,
    );
  }
  return _analyzeFavoriteListDocument(
    doc: doc,
    pageUri: request.pageUri,
    rawBody: request.body,
    statusCode: request.statusCode,
    redirected: request.redirected,
    responseUserAgent: request.responseUserAgent,
    effectiveCookie: request.effectiveCookie,
    requestedUri: request.requestedUri,
    originUri: request.originUri,
    currentPage: request.currentPage,
    partitionId: request.partitionId,
    verifySelectedFolder: request.verifySelectedFolder,
    allowDesktopFallback: request.allowDesktopFallback,
    isMobileClient: request.isMobileClient,
  );
}

_ParsedFavoriteListPage _parseDesktopFavoriteListPageTask(
  _DesktopFavoriteListPageParseRequest request,
) {
  final doc = html_parser.parse(request.body);
  _assertAuthenticatedDocument(
    doc,
    rawBody: request.body,
    pageUri: request.pageUri,
    originUri: request.originUri,
    challengeMessage: 'Verification challenge returned on favorites page',
    rejectGuestLoginPage: true,
    guestLoginMessage: 'NO_LOGIN: guest favorites page returned',
  );
  if (_hasMetaRefresh(doc) ||
      _extractSameOriginJsRedirectUri(
            doc,
            request.pageUri,
            request.originUri,
          ) !=
          null) {
    throw AccountException._invalidResponseWithDiagnostic(
      '收藏夹列表响应发生跳转',
      issue: request.mobileIssue,
      desktopIssue: _FavoriteListIssue.redirectOrRouteMismatch,
    );
  }
  final desktopUri = request.pageUri;
  if (desktopUri.userInfo.isNotEmpty ||
      !_isSameHttpsOrigin(request.originUri, desktopUri)) {
    throw AccountException.crossOriginBlocked(
      'Blocked cross-origin favorites response',
    );
  }
  if (request.redirected ||
      desktopUri.normalizePath().removeFragment() !=
          request.targetUri.normalizePath().removeFragment() ||
      !_isConfirmedFavoritePageResponse(
        desktopUri,
        baseUri: request.baseUriForPageCheck ?? request.targetUri,
        originUri: request.originUri,
        expectedPage: request.currentPage,
        partitionId: request.partitionId > 0 ? request.partitionId : null,
      ) ||
      !_matchesExpectedFavoritePartition(desktopUri, request.partitionId)) {
    throw AccountException._invalidResponseWithDiagnostic(
      '无法确认返回的是目标收藏夹列表',
      issue: request.mobileIssue,
      desktopIssue: _FavoriteListIssue.redirectOrRouteMismatch,
    );
  }
  final ({FetchComicResult parsed, _FavoritePaginationSnapshot pagination})
  result;
  try {
    result = _parseFavoriteListDocument(
      doc: doc,
      pageUri: desktopUri,
      originUri: request.originUri,
      currentPage: request.currentPage,
      verifyMembership: false,
      rawBody: request.body,
    );
  } on AccountUnrecognizedFavoritesListException catch (desktopError) {
    throw AccountUnrecognizedFavoritesListException._(
      issue: request.mobileIssue,
      desktopIssue: desktopError._favoriteListIssue,
    );
  }
  if (result.parsed.comics.isEmpty &&
      _looksLikeErrorOrMaintenanceDocument(doc, request.body)) {
    throw AccountUnrecognizedFavoritesListException._(
      issue: request.mobileIssue,
      desktopIssue: _FavoriteListIssue.blockedByAuthOrValidationMarkers,
    );
  }
  return _ParsedFavoriteListPage(
    pageUri: desktopUri,
    effectiveCookie: request.effectiveCookie,
    parsed: result.parsed,
    pagination: result.pagination,
  );
}

bool _hasNonExcludedComicAidAnchor(
  dom.Document doc, {
  required Uri pageUri,
  required Uri originUri,
}) {
  for (final anchor in doc.querySelectorAll('a[href]')) {
    if (_isInExcludedFavoriteRegion(anchor)) {
      continue;
    }
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final comicId = _extractComicAid(resolved.path);
    if (comicId != null && comicId > 0) {
      return true;
    }
  }
  return false;
}

bool _looksLikeErrorOrMaintenanceDocument(dom.Document doc, String rawBody) {
  if (rawBody.trim().isEmpty ||
      _tryCheckJsonResponse(rawBody) != _JsonStatus.notJson) {
    return true;
  }
  if (doc
      .querySelectorAll('.error_page, .maintenance')
      .any((el) => _cleanLabel(el.text).isNotEmpty)) {
    return true;
  }
  final titleText = _cleanLabel(doc.querySelector('title')?.text ?? '');
  final bodyText = _collectSeparatedText(doc.body);
  final combined = '$titleText\n$bodyText';
  if (combined.trim().isEmpty) {
    return true;
  }
  const zhMarkers = <String>[
    '系统维护',
    '系統維護',
    '维护中',
    '維護中',
    '站点维护',
    '站點維護',
    '服务器繁忙',
    '伺服器繁忙',
    '服务不可用',
    '服務不可用',
    '访问受限',
    '訪問受限',
    '请求过于频繁',
    '請求過於頻繁',
    '页面不存在',
    '頁面不存在',
    '找不到页面',
    '找不到頁面',
    '发生错误',
    '發生錯誤',
    '系统错误',
    '系統錯誤',
    '内部错误',
    '內部錯誤',
    '暂时无法访问',
    '暫時無法訪問',
  ];
  for (final marker in zhMarkers) {
    if (combined.contains(marker)) {
      return true;
    }
  }
  final lower = combined.toLowerCase();
  const enMarkers = <String>[
    'under maintenance',
    'maintenance mode',
    'service unavailable',
    'bad gateway',
    'gateway timeout',
    'internal server error',
    '403 forbidden',
    'too many requests',
    '404 not found',
    '500 internal',
    '502 bad gateway',
    '503 service',
    '504 gateway',
  ];
  for (final marker in enMarkers) {
    if (lower.contains(marker)) {
      return true;
    }
  }
  return false;
}

class _NamedFormMatch {
  final _ParsedForm form;
  final String nameField;

  const _NamedFormMatch({required this.form, required this.nameField});
}

enum _JsonStatus { notJson, success, failure, ambiguous, noLogin }

bool _isRedirectStatus(int statusCode) {
  return statusCode == 301 ||
      statusCode == 302 ||
      statusCode == 303 ||
      statusCode == 307 ||
      statusCode == 308;
}

bool _isLoginPath(String path) {
  final lower = path.toLowerCase();
  return lower.contains('users-login') || lower.endsWith('/login');
}

Uri? _tryResolveSameOrigin(Uri baseUri, String rawHref, Uri originUri) {
  final trimmed = rawHref.trim();
  if (trimmed.isEmpty ||
      trimmed.startsWith('#') ||
      trimmed.toLowerCase().startsWith('javascript:') ||
      trimmed.toLowerCase().startsWith('mailto:') ||
      trimmed.toLowerCase().startsWith('tel:')) {
    return null;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) {
    return null;
  }
  final resolved = baseUri.resolveUri(parsed);
  if (resolved.userInfo.isNotEmpty ||
      parsed.userInfo.isNotEmpty ||
      !_isSameHttpsOrigin(originUri, resolved)) {
    return null;
  }
  return resolved.removeFragment();
}

bool _hasMetaRefresh(dom.Document doc) => doc
    .querySelectorAll('meta[http-equiv]')
    .any((m) => m.attributes['http-equiv']?.trim().toLowerCase() == 'refresh');

Uri? _extractMetaRefreshUri(dom.Document doc, Uri pageUri) {
  for (final meta in doc.querySelectorAll('meta[http-equiv]')) {
    final equiv = meta.attributes['http-equiv']?.trim().toLowerCase();
    if (equiv != 'refresh') {
      continue;
    }
    final content = meta.attributes['content'] ?? '';
    final match = RegExp(
      r'url\s*=\s*["\x27]?([^"\x27;\s]+)',
      caseSensitive: false,
    ).firstMatch(content);
    if (match != null) {
      final rawUrl = match.group(1)?.trim();
      if (rawUrl != null && rawUrl.isNotEmpty) {
        final parsed = Uri.tryParse(rawUrl);
        if (parsed != null) {
          return pageUri.resolveUri(parsed);
        }
      }
    }
  }
  return null;
}

Uri? _extractSameOriginJsRedirectUri(
  dom.Document doc,
  Uri pageUri,
  Uri originUri,
) {
  final redirectPattern = RegExp(
    r'''(?:window\.|top\.|self\.)?location(?:\.href\s*=|\s*=|\.replace\s*\(|\.assign\s*\()\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  for (final script in doc.querySelectorAll('script')) {
    if (script.attributes.containsKey('src')) {
      continue;
    }
    final text = script.text;
    if (text.trim().isEmpty) {
      continue;
    }
    // Skip scripts that conditionally redirect based on referrer or cookie probes.
    if (text.contains('document.referrer') || text.contains('app_ad')) {
      continue;
    }
    final match = redirectPattern.firstMatch(text);
    if (match == null) {
      continue;
    }
    final rawTarget = match.group(1)?.trim();
    if (rawTarget == null || rawTarget.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, rawTarget, originUri);
    if (resolved != null && resolved != pageUri.removeFragment()) {
      return resolved;
    }
  }
  return null;
}

const List<String> _accountChallengeMarkers = <String>[
  'cf-browser-verification',
  '/cdn-cgi/challenge-platform/',
  'attention required! | cloudflare',
  'just a moment...',
  'checking your browser before accessing',
  '_cf_chl_opt',
];

void _assertAuthenticatedDocument(
  dom.Document doc, {
  required String rawBody,
  required Uri pageUri,
  required Uri originUri,
  required String challengeMessage,
  String noLoginMessage = 'NO_LOGIN: login required',
  bool rejectGuestLoginPage = false,
  String? guestLoginMessage,
}) {
  if (_isChallengeDocument(doc, rawBody)) {
    throw AccountException.network(
      challengeMessage,
      stage: AccountFailureStage.challengeOrBlocked,
    );
  }
  if (_isUnauthenticatedDocument(doc, pageUri, originUri: originUri)) {
    throw AccountException.noLogin(noLoginMessage);
  }
  if (rejectGuestLoginPage &&
      _hasLoginLink(doc) &&
      !_hasLogoutLink(doc, pageUri: pageUri, originUri: originUri)) {
    throw AccountException.noLogin(guestLoginMessage ?? noLoginMessage);
  }
}

bool _isChallengeDocument(dom.Document doc, String rawBody) {
  if (_hasLoginPasswordForm(doc)) {
    return false;
  }
  return findChallengeMarker(rawBody, markers: _accountChallengeMarkers) !=
      null;
}

bool _hasLoginPasswordForm(dom.Document doc) {
  for (final form in doc.querySelectorAll('form')) {
    final hasPassword =
        form.querySelector('input[type="password"]') != null ||
        form.querySelector('input[name*="pass"]') != null;
    if (!hasPassword) {
      continue;
    }
    final action = (form.attributes['action'] ?? '').toLowerCase();
    final hasUserField =
        form.querySelector(
          'input[name*="login"], input[name*="user"], input[name*="account"], input[name*="name"]',
        ) !=
        null;
    if (action.contains('login') || hasUserField) {
      return true;
    }
  }
  return false;
}

bool _isMobileUserAgent(String userAgent) {
  final lower = userAgent.toLowerCase();
  return lower.contains('mobile') ||
      lower.contains('iphone') ||
      lower.contains('android');
}

bool _isPartitionManagePath(String pathLower) {
  return pathLower.contains('favclass') ||
      pathLower.contains('fav_class') ||
      pathLower.contains('fav_cate') ||
      pathLower.contains('favc');
}

bool _onclickReferencesForeignUrl(
  String rawOnclick,
  Uri pageUri,
  Uri originUri,
) {
  final urlMatches = RegExp(
    r'''(?:https?:)?//[^\s"'`<>)]+''',
    caseSensitive: false,
  ).allMatches(rawOnclick);
  for (final match in urlMatches) {
    final candidate = match.group(0);
    if (candidate == null || candidate.isEmpty) {
      continue;
    }
    if (_tryResolveSameOrigin(pageUri, candidate, originUri) == null) {
      return true;
    }
  }
  return false;
}

/// Structure-only check for an already logged-in folder readback page. Must
/// never be used to confirm login or save cookies.
bool _hasFavoritesPageStructureMarkers({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  if (!_looksLikeFavoritesPage(doc, pageUri, originUri: originUri)) {
    return false;
  }
  if (_hasLogoutLink(doc, pageUri: pageUri, originUri: originUri)) {
    return true;
  }
  if (_findConfirmedPartitionManageLink(
        doc: doc,
        pageUri: pageUri,
        originUri: originUri,
      ) !=
      null) {
    return true;
  }
  if (doc.querySelector('.fav_list, #fav_list') != null) {
    return true;
  }
  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    if ((_extractVerifiedDeleteFavIdFromUri(resolved) ?? 0) > 0) {
      return true;
    }
    if (_isFavoriteNavigationUri(resolved)) {
      final partitionId = _extractPartitionIdFromUri(resolved);
      if (partitionId != null && partitionId > 0) {
        return true;
      }
    }
  }
  return _hasConfirmedMobileFavoriteCard(
    doc,
    pageUri: pageUri,
    originUri: originUri,
  );
}

bool _hasLogoutLink(
  dom.Document doc, {
  required Uri pageUri,
  required Uri originUri,
}) {
  const logoutTexts = <String>{
    '退出',
    '登出',
    '退出登录',
    '退出登入',
    '退出登錄',
    '退出账号',
    '退出帳號',
    '退出賬號',
    '登出账号',
    '登出帳號',
    '登出賬號',
    '注销',
    '註銷',
    '安全退出',
  };
  for (final a in doc.querySelectorAll('a')) {
    final rawHref = a.attributes['href']?.trim() ?? '';
    final href = rawHref.toLowerCase();
    final rawOnclick = a.attributes['onclick']?.trim() ?? '';
    final onclick = rawOnclick.toLowerCase();
    final text = _cleanLabel(a.text);
    final isInteractivePseudoHref =
        rawHref.isEmpty ||
        rawHref.startsWith('#') ||
        href.startsWith('javascript:');
    if (!isInteractivePseudoHref &&
        _tryResolveSameOrigin(pageUri, rawHref, originUri) == null) {
      continue;
    }
    if (rawOnclick.isNotEmpty &&
        _onclickReferencesForeignUrl(rawOnclick, pageUri, originUri)) {
      continue;
    }
    if (href.contains('users-logout') ||
        href.contains('users_logout') ||
        href.contains('/logout') ||
        href.contains('logout.html') ||
        href.contains('act=logout') ||
        onclick.contains('users-logout') ||
        onclick.contains('users_logout') ||
        onclick.contains('act=logout')) {
      return true;
    }
    if (a.classes.contains('LogOutBtn') &&
        (rawHref.isNotEmpty || rawOnclick.isNotEmpty) &&
        !href.contains('login')) {
      return true;
    }
    if (logoutTexts.contains(text) &&
        (rawHref.isNotEmpty || rawOnclick.isNotEmpty)) {
      return true;
    }
  }
  return false;
}

bool _hasLoginLink(dom.Document doc) {
  for (final a in doc.querySelectorAll('a')) {
    final href = (a.attributes['href'] ?? '').toLowerCase();
    final onclick = (a.attributes['onclick'] ?? '').toLowerCase();
    if (href.contains('users-login') ||
        href.contains('act=login') ||
        onclick.contains('users-login') ||
        onclick.contains('act=login')) {
      return true;
    }
  }
  return false;
}

bool _isUnauthenticatedDocument(
  dom.Document doc,
  Uri pageUri, {
  required Uri originUri,
  bool requireLoginCueForGenericPermissionPhrase = false,
}) {
  final hasLogout = _hasLogoutLink(doc, pageUri: pageUri, originUri: originUri);

  for (final form in doc.querySelectorAll('form')) {
    final hasPassword =
        form.querySelector('input[type="password"]') != null ||
        form.querySelector('input[name*="pass"]') != null;
    if (!hasPassword) {
      continue;
    }
    final action = (form.attributes['action'] ?? '').toLowerCase();
    final hasUserField =
        form.querySelector(
          'input[name*="login"], input[name*="user"], input[name*="account"], input[name*="name"]',
        ) !=
        null;
    if (!hasLogout &&
        (action.contains('login') ||
            _isLoginPath(pageUri.path) ||
            hasUserField)) {
      return true;
    }
  }

  if (!hasLogout) {
    final bodyText = doc.body?.text ?? '';
    const unauthPhrases = <String>[
      '请先登录',
      '請先登入',
      '請先登錄',
      '尚未登录',
      '尚未登入',
      '尚未登錄',
      '您还未登录',
      '您還未登入',
      '您還未登錄',
      '登录后才能',
      '登入後才能',
      '登錄後才能',
      '登录后查看',
      '登入後查看',
      '登錄後查看',
      '未登录',
      '未登入',
      '未登錄',
      '需要登录',
      '需要登入',
      '需要登錄',
      '点击这里登录',
      '點擊這裡登錄',
      '點擊這裡登入',
    ];
    for (final phrase in unauthPhrases) {
      if (bodyText.contains(phrase)) {
        return true;
      }
    }
    const genericPermissionPhrases = <String>['您没有权限', '您沒有權限'];
    if (!requireLoginCueForGenericPermissionPhrase || _hasLoginLink(doc)) {
      for (final phrase in genericPermissionPhrases) {
        if (bodyText.contains(phrase)) {
          return true;
        }
      }
    }
  }

  return false;
}

String? _extractNicename(
  dom.Document doc, {
  required Uri pageUri,
  required Uri originUri,
}) {
  const genericTexts = <String>{
    '会员中心',
    '會員中心',
    '用户中心',
    '用戶中心',
    '个人中心',
    '個人中心',
    '我的主页',
    '我的主頁',
    '我的收藏',
    '收藏夹',
    '收藏夾',
    '修改密码',
    '修改密碼',
    '修改昵称',
    '修改暱稱',
    '登录',
    '登入',
    '登錄',
    '注册',
    '註冊',
    '退出',
    '登出',
    '首页',
    '首頁',
    '返回首页',
    '返回首頁',
    '点击这里登录',
    '點擊這裡登錄',
    '點擊這裡登入',
    '会员登录',
    '會員登錄',
    '我的书架',
    '我的書架',
    '书架管理',
    '書架管理',
  };

  const selectors = <String>[
    '.nikename_p',
    '.nickname',
    '.user_name',
    '.username',
    '#username',
    '.u_name',
    '.userinfo .name',
    '.user-info .name',
    '.user_info .name',
    '.user_info_area .name',
    '.userwrap .name',
    '.user_mm .name',
    '.uinfo .name',
  ];
  for (final selector in selectors) {
    final el = doc.querySelector(selector);
    if (el != null) {
      final text = _cleanLabel(el.text);
      if (text.isNotEmpty && !genericTexts.contains(text)) {
        return text;
      }
    }
  }

  final bodyText = _collectSeparatedText(doc.body);
  final patterns = <RegExp>[
    RegExp(r'(?:欢迎回来|歡迎回來|欢迎您|歡迎您|您好)[：:，,\s]+([^\s<,，|()（）]{1,40})'),
    RegExp(r'(?:用户名|用戶名|昵称|暱稱|账号|帳號|賬號|会员名|會員名)[：:\s]+([^\s<,，|()（）]{1,40})'),
  ];
  for (final pattern in patterns) {
    final match = pattern.firstMatch(bodyText);
    final candidate = _cleanLabel(match?.group(1) ?? '');
    if (candidate.isNotEmpty && !genericTexts.contains(candidate)) {
      return candidate;
    }
  }

  for (final a in doc.querySelectorAll('a[href]')) {
    final rawHref = a.attributes['href']?.trim() ?? '';
    final resolved = _tryResolveSameOrigin(pageUri, rawHref, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    if (pathLower.contains('users.html') || pathLower.contains('users-index')) {
      final text = _cleanLabel(a.text);
      if (text.isNotEmpty && !genericTexts.contains(text)) {
        return text;
      }
    }
  }

  return null;
}

Uri? _findConfirmedUserCenterLink({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']?.trim() ?? '';
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    final queryLower = resolved.query.toLowerCase();
    if (pathLower.contains('login') ||
        pathLower.contains('logout') ||
        pathLower.contains('reg') ||
        pathLower.contains('getpass') ||
        pathLower.contains('fav_del') ||
        pathLower.contains('save_fav') ||
        _isPartitionManagePath(pathLower) ||
        _isFavoriteNavigationUri(resolved) ||
        queryLower.contains('act=login') ||
        queryLower.contains('act=logout') ||
        queryLower.contains('act=reg') ||
        queryLower.contains('act=getpass')) {
      continue;
    }
    final ctl = resolved.queryParameters['ctl']?.trim().toLowerCase();
    final act = resolved.queryParameters['act']?.trim().toLowerCase() ?? '';
    if (pathLower.endsWith('/users.html') ||
        pathLower.contains('users-index') ||
        (ctl == 'users' && (act.isEmpty || act == 'index'))) {
      return resolved;
    }
  }
  return null;
}

bool _looksLikeFavoritesPage(
  dom.Document doc,
  Uri pageUri, {
  required Uri originUri,
}) {
  if (_isFavoriteNavigationUri(pageUri)) {
    return true;
  }
  final pathLower = pageUri.path.toLowerCase();
  if (pathLower.contains('users_fav') || pathLower.contains('users-fav')) {
    return !pathLower.contains('fav_del') &&
        !pathLower.contains('save_fav') &&
        !pathLower.contains('addfav') &&
        !_isPartitionManagePath(pathLower);
  }
  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    if ((_extractVerifiedDeleteFavIdFromUri(resolved) ?? 0) > 0) {
      return true;
    }
  }
  return false;
}

Uri? _findConfirmedFavoritesLink({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  Uri? fallback;
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']?.trim() ?? '';
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    if (pathLower.contains('fav_del') ||
        pathLower.contains('save_fav') ||
        pathLower.contains('addfav') ||
        _isPartitionManagePath(pathLower) ||
        pathLower.contains('login') ||
        pathLower.contains('logout') ||
        pathLower.contains('reg')) {
      continue;
    }
    if (pathLower.contains('users_fav') ||
        (pathLower.contains('users-') && pathLower.contains('fav'))) {
      // Prefer the root/all favorites link over a partition-filtered link.
      if (_extractPartitionIdFromUri(resolved) == null) {
        return resolved;
      }
      fallback ??= resolved;
    }
    final label = _cleanLabel(a.text);
    if (pathLower.contains('users') &&
        (label.contains('我的收藏') ||
            label == '收藏' ||
            label == '收藏夹' ||
            label == '收藏夾')) {
      fallback ??= resolved;
    }
  }
  return fallback;
}

Uri? _findConfirmedPartitionManageLink({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']?.trim() ?? '';
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    if (pathLower.contains('login') ||
        pathLower.contains('logout') ||
        pathLower.contains('reg') ||
        pathLower.contains('fav_del') ||
        pathLower.contains('save_fav') ||
        pathLower.contains('addfav') ||
        pathLower.contains('photos-')) {
      continue;
    }
    final label = _cleanLabel(a.text);
    final looksManage =
        _isPartitionManagePath(pathLower) ||
        (pathLower.contains('users') &&
            (label.contains('管理收藏') ||
                label.contains('收藏夹管理') ||
                label.contains('收藏夾管理') ||
                label.contains('书架管理') ||
                label.contains('書架管理') ||
                label.contains('建立书架') ||
                label.contains('建立書架') ||
                label.contains('分类管理') ||
                label.contains('分類管理') ||
                label.contains('新建收藏') ||
                label.contains('添加分类') ||
                label.contains('添加分類')));
    if (looksManage) {
      return resolved;
    }
  }
  return null;
}

const _favoritePartitionQueryKeys = <String>[
  'favc_id',
  'cid',
  'c',
  'class_id',
  'cate_id',
];

final RegExp _partitionPathSegmentPattern = RegExp(
  r'-(?:favc_id|class_id|cate_id|favc|cid|class|cate|c)-(\d+)(?:[-.]|$)',
  caseSensitive: false,
);

int? _extractPartitionIdFromUri(Uri uri) {
  for (final key in _favoritePartitionQueryKeys) {
    for (final entry in uri.queryParameters.entries) {
      if (entry.key.toLowerCase() == key) {
        final parsed = int.tryParse(entry.value.trim());
        if (parsed != null) {
          return parsed;
        }
      }
    }
  }
  final match = _partitionPathSegmentPattern.firstMatch(uri.path);
  if (match != null) {
    return int.tryParse(match.group(1)!);
  }
  return null;
}

/// The final same-origin response still has to be the discovered folder.
/// Neither a redirect to the aggregate list nor a contradictory UI selection
/// can be treated as confirmation, even if the comic also appears there.
bool _isVerifiedSelectedFavoritePageFromDoc({
  required dom.Document doc,
  required Uri pageUri,
  required String rawBody,
  required Uri selectedUri,
  required Uri originUri,
  required int partitionId,
  int expectedPage = 1,
}) {
  final uri = pageUri;
  if (uri.userInfo.isNotEmpty ||
      selectedUri.userInfo.isNotEmpty ||
      !_isSameHttpsOrigin(originUri, uri) ||
      uri.normalizePath().removeFragment() !=
          selectedUri.normalizePath().removeFragment() ||
      !_isFavoriteNavigationUri(uri) ||
      !_hasFavoritePartitionIdentity(uri, partitionId) ||
      _favoritePageNumberOrFirst(uri) != expectedPage ||
      !_hasFavoritesPageStructureMarkers(
        doc: doc,
        pageUri: uri,
        originUri: originUri,
      ) ||
      (_hasLoginLink(doc) &&
          !_hasLogoutLink(doc, pageUri: uri, originUri: originUri)) ||
      _isChallengeDocument(doc, rawBody) ||
      _isUnauthenticatedDocument(doc, uri, originUri: originUri)) {
    return false;
  }

  for (final link in doc.querySelectorAll('a[href]')) {
    if (_isGridAction(link)) continue;
    final target = _tryResolveSameOrigin(
      uri,
      link.attributes['href']!,
      originUri,
    );
    if (target == null || !_isFavoriteNavigationUri(target)) continue;
    var selected = _isExplicitFavoriteSelection(link);
    // Sites may mark the list item rather than its link. A container with
    // multiple links is navigation as a whole, not a selected folder.
    var wrapper = link.parent;
    for (
      var depth = 0;
      !selected &&
          depth < 3 &&
          wrapper != null &&
          wrapper.localName != 'body' &&
          wrapper.querySelectorAll('a[href]').length == 1;
      depth++
    ) {
      selected = _isExplicitFavoriteSelection(wrapper);
      wrapper = wrapper.parent;
    }
    if (selected && !_hasFavoritePartitionIdentity(target, partitionId)) {
      return false;
    }
    if (selected) {
      final attrId =
          link.attributes['data-favcid'] ??
          link.attributes['data-favc-id'] ??
          link.attributes['data-cid'];
      if (attrId != null && int.tryParse(attrId.trim()) != partitionId) {
        return false;
      }
    }
  }

  for (final nav in doc.querySelectorAll('.fav_sidebar, .fav_nav')) {
    for (final item in nav.querySelectorAll('*')) {
      if (!_isExplicitFavoriteSelection(item) ||
          item.localName == 'a' ||
          item.querySelector('a[href]') != null) {
        continue;
      }
      final id =
          item.attributes['data-favcid'] ??
          item.attributes['data-favc-id'] ??
          item.attributes['data-cid'];
      if (id != null && int.tryParse(id.trim()) != partitionId) return false;
      if (const {'全部', '全部收藏', '所有收藏'}.contains(_cleanLabel(item.text))) {
        return false;
      }
    }
  }

  for (final select in doc.querySelectorAll('select')) {
    if (_isGridAction(select)) continue;
    final name = (select.attributes['name'] ?? '').trim().toLowerCase();
    if (!_favoritePartitionQueryKeys.contains(name) &&
        !name.contains('fav') &&
        !select.id.toLowerCase().contains('fav')) {
      continue;
    }
    final selectedOptions = select.querySelectorAll(
      'option[selected], option[aria-selected="true"]',
    );
    for (final option in selectedOptions) {
      final value = option.attributes['value']?.trim() ?? '';
      final numericId = int.tryParse(value);
      if (numericId == partitionId) continue;
      final target = _tryResolveSameOrigin(uri, value, originUri);
      if (numericId != null ||
          target == null ||
          !_isFavoriteNavigationUri(target) ||
          !_hasFavoritePartitionIdentity(target, partitionId)) {
        return false;
      }
    }
  }
  return true;
}

final RegExp _pagePathSegmentPattern = RegExp(
  r'-page-(\d+)(?=[-.]|$)',
  caseSensitive: false,
);

bool _hasExplicitFavoritePageParam(Uri uri) =>
    _pagePathSegmentPattern.hasMatch(uri.path) ||
    uri.queryParameters.keys.any((key) => key.toLowerCase() == 'page');

bool _hasNonFirstFavoritePagination(Uri uri) {
  for (final match in _pagePathSegmentPattern.allMatches(uri.path)) {
    final page = int.tryParse(match.group(1) ?? '');
    if (page == null || page != 1) {
      return true;
    }
  }
  for (final entry in uri.queryParametersAll.entries) {
    if (entry.key.toLowerCase() != 'page') {
      continue;
    }
    if (entry.value.isEmpty) {
      return true;
    }
    for (final raw in entry.value) {
      final page = int.tryParse(raw.trim());
      if (page == null || page != 1) {
        return true;
      }
    }
  }
  return false;
}

bool _isVerifiedFirstFavoriteFolderUri(Uri uri, int partitionId) =>
    uri.userInfo.isEmpty &&
    _isFavoriteNavigationUri(uri) &&
    _hasFavoritePartitionIdentity(uri, partitionId) &&
    !_hasNonFirstFavoritePagination(uri);

bool _matchesExpectedFavoritePartition(Uri uri, int partitionId) {
  if (partitionId > 0) {
    return _hasFavoritePartitionIdentity(uri, partitionId);
  }
  return _partitionPathSegmentPattern
          .allMatches(uri.path)
          .every((m) => int.tryParse(m.group(1) ?? '') == 0) &&
      uri.queryParametersAll.entries
          .where(
            (e) => _favoritePartitionQueryKeys.contains(e.key.toLowerCase()),
          )
          .every((e) => e.value.every((v) => int.tryParse(v.trim()) == 0));
}

bool _hasFavoritePartitionIdentity(Uri uri, int partitionId) {
  if (partitionId <= 0 || _extractPartitionIdFromUri(uri) != partitionId) {
    return false;
  }
  for (final match in _partitionPathSegmentPattern.allMatches(uri.path)) {
    if (int.tryParse(match.group(1) ?? '') != partitionId) {
      return false;
    }
  }
  for (final entry in uri.queryParametersAll.entries) {
    if (!_favoritePartitionQueryKeys.contains(entry.key.toLowerCase())) {
      continue;
    }
    if (!entry.value.every(
      (value) => int.tryParse(value.trim()) == partitionId,
    )) {
      return false;
    }
  }
  return true;
}

bool _isFavoriteNavigationUri(Uri uri) {
  final path = uri.path.toLowerCase();
  if (path == verifiedFavoritesPath ||
      path == '/users-fav.html' ||
      path.startsWith('/users-users_fav-') ||
      (path.startsWith('/users-fav-') &&
          _extractPartitionIdFromUri(uri) != null &&
          !_isPartitionManagePath(path))) {
    return true;
  }
  return uri.queryParameters['ctl']?.toLowerCase() == 'users' &&
      const {
        'fav',
        'users_fav',
      }.contains(uri.queryParameters['act']?.toLowerCase());
}

bool _isExplicitFavoriteSelection(dom.Element element) {
  final current = element.attributes['aria-current']?.trim().toLowerCase();
  return (current != null && current.isNotEmpty && current != 'false') ||
      element.attributes['aria-selected']?.trim().toLowerCase() == 'true' ||
      element.classes.any(
        (name) => const {
          'active',
          'current',
          'selected',
          'is-active',
          'is-current',
          'is-selected',
        }.contains(name.toLowerCase()),
      );
}

Uri _stripPageSegment(Uri uri) {
  final strippedPath = uri.path.replaceAll(_pagePathSegmentPattern, '');
  final hasPageQuery = uri.queryParameters.keys.any(
    (key) => key.toLowerCase() == 'page',
  );
  if (!hasPageQuery) {
    return uri.replace(path: strippedPath);
  }
  final nextParams = Map<String, String>.from(uri.queryParameters)
    ..removeWhere((key, _) => key.toLowerCase() == 'page');
  return uri.replace(
    path: strippedPath,
    queryParameters: nextParams.isEmpty ? null : nextParams,
  );
}

Uri? _resolveNumericSelectFolderUri({
  required dom.Element select,
  required String selectName,
  required int partitionId,
  required Uri pageUri,
  required Uri originUri,
  required List<Uri> templateUris,
}) {
  if (selectName.isEmpty || partitionId <= 0) {
    return null;
  }
  final candidates = <String, Uri>{};
  final fromForm = _resolveFolderUriFromEnclosingForm(
    select: select,
    selectName: selectName,
    partitionId: partitionId,
    pageUri: pageUri,
    originUri: originUri,
  );
  if (fromForm != null) {
    candidates[fromForm.toString()] = fromForm;
  }
  for (final template in templateUris) {
    final derived = _deriveFolderUriFromTemplate(template, partitionId);
    if (derived != null) {
      candidates[derived.toString()] = derived;
    }
  }
  // A single authoritative template is required; conflicting templates are
  // ignored instead of guessing a route.
  return candidates.length == 1 ? candidates.values.single : null;
}

Uri? _resolveFolderUriFromEnclosingForm({
  required dom.Element select,
  required String selectName,
  required int partitionId,
  required Uri pageUri,
  required Uri originUri,
}) {
  dom.Element? current = select.parent;
  dom.Element? formEl;
  for (var depth = 0; depth < 12 && current != null; depth++) {
    if (current.localName?.toLowerCase() == 'form') {
      formEl = current;
      break;
    }
    current = current.parent;
  }
  if (formEl == null) {
    return null;
  }
  final parsed = _parseFormElement(
    formEl: formEl,
    pageUri: pageUri,
    originUri: originUri,
  );
  if (parsed == null ||
      parsed.method != 'GET' ||
      _isSearchOrAuthForm(parsed) ||
      parsed.visibleInputs.isNotEmpty ||
      parsed.selects.length != 1 ||
      parsed.selects.single.name != selectName) {
    return null;
  }
  final actionLower = parsed.actionUri.path.toLowerCase();
  if (actionLower.contains('save_fav') ||
      actionLower.contains('fav_del') ||
      actionLower.contains('addfav') ||
      _isPartitionManagePath(actionLower) ||
      actionLower.contains('del') ||
      actionLower.contains('edit') ||
      actionLower.contains('rename')) {
    return null;
  }
  final targetVal = '$partitionId';
  for (final entry in parsed.hiddenFields.entries) {
    final keyLower = entry.key.trim().toLowerCase();
    final value = entry.value.trim();
    if (_exactPartitionHiddenFieldNames.contains(keyLower) &&
        value.isNotEmpty &&
        value != targetVal) {
      return null;
    }
  }
  final params = <String, String>{};
  for (final entry in parsed.actionUri.queryParameters.entries) {
    if (entry.key.toLowerCase() == selectName.toLowerCase() &&
        entry.value.trim() != targetVal) {
      return null;
    }
    params[entry.key] = entry.value;
  }
  for (final entry in parsed.hiddenFields.entries) {
    params[entry.key] = entry.value;
  }
  params[selectName] = targetVal;
  final candidate = parsed.actionUri.replace(queryParameters: params);
  if (candidate.userInfo.isNotEmpty ||
      !_isFavoriteNavigationUri(candidate) ||
      !_isVerifiedFirstFavoriteFolderUri(candidate, partitionId) ||
      !_hasFavoritePartitionIdentity(candidate, partitionId)) {
    return null;
  }
  return candidate;
}

final RegExp _partitionPathIdPattern = RegExp(
  r'-(?:favc_id|class_id|cate_id|favc|cid|class|cate|c)-(\d+)(?=[-.]|$)',
  caseSensitive: false,
);

Uri? _deriveFolderUriFromTemplate(Uri template, int partitionId) {
  if (template.userInfo.isNotEmpty) {
    return null;
  }
  final templateId = _extractPartitionIdFromUri(template);
  if (templateId == null ||
      templateId <= 0 ||
      !_isFavoriteNavigationUri(template) ||
      !_hasFavoritePartitionIdentity(template, templateId)) {
    return null;
  }
  var replaced = false;
  final newPath = template.path.replaceAllMapped(_partitionPathIdPattern, (
    match,
  ) {
    replaced = true;
    final whole = match.group(0) ?? '';
    final digits = RegExp(r'\d+$').firstMatch(whole);
    if (digits == null) {
      return whole;
    }
    return '${whole.substring(0, digits.start)}$partitionId';
  });
  final params = <String, String>{};
  for (final entry in template.queryParameters.entries) {
    if (_favoritePartitionQueryKeys.contains(entry.key.toLowerCase())) {
      params[entry.key] = '$partitionId';
      replaced = true;
    } else {
      params[entry.key] = entry.value;
    }
  }
  if (!replaced) {
    return null;
  }
  final candidate = template.replace(
    path: newPath,
    queryParameters: params.isEmpty ? null : params,
  );
  if (!_isFavoriteNavigationUri(candidate) ||
      !_isVerifiedFirstFavoriteFolderUri(candidate, partitionId) ||
      !_hasFavoritePartitionIdentity(candidate, partitionId)) {
    return null;
  }
  return candidate;
}

int? _extractComicAid(String path) {
  final match = RegExp(
    r'photos-(?:index|slide)-aid-(\d+)',
    caseSensitive: false,
  ).firstMatch(path);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}

const Set<String> _excludedFavoriteRegionClasses = <String>{
  'ad',
  'ad_banner',
  'ad-banner',
  'promo',
  'recommend',
  'recommendations',
  'recommendation_sidebar',
  'related',
  'ar_wrap',
  'fav_sidebar',
  'fav_nav',
};

const Set<String> _favoriteCardClasses = <String>{
  'gallary_item',
  'gallery_item',
  'fav_item',
  'favorite_item',
  'astb',
};

const Set<String> _paginationContainerClasses = <String>{
  'paginator',
  'pagination',
  'pages',
  'pager',
  'pagebar',
  'page_bar',
  'page-bar',
  'page_nav',
  'page-nav',
};

const Set<String> _folderNavContainerClasses = <String>{
  'fav_sidebar',
  'fav_nav',
  'fav_menu',
  'fav_class',
};

bool _isExcludedFavoriteRegionElement(dom.Element el) {
  final tag = el.localName?.toLowerCase();
  if (const {'aside', 'nav', 'header', 'footer'}.contains(tag)) {
    return true;
  }
  if (el.attributes.containsKey('hidden') ||
      el.attributes['aria-hidden']?.toLowerCase() == 'true') {
    return true;
  }
  return el.classes.any(
    (name) => _excludedFavoriteRegionClasses.contains(name.toLowerCase()),
  );
}

bool _isInExcludedFavoriteRegion(dom.Element el) {
  dom.Element? current = el;
  for (var depth = 0; depth < 12 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' || tag == 'html') {
      break;
    }
    if (_isExcludedFavoriteRegionElement(current)) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

// Action labels and move targets are not navigation. Keep the separate
// .wn-fav-cat links available when the shelf has no folder bar.
bool _isGridAction(dom.Element element) {
  for (dom.Element? node = element; node != null; node = node.parent) {
    if (node.classes.contains('wn-fav-acts')) return true;
  }
  return false;
}

bool _isInsidePaginationContainer(dom.Element el) {
  var current = el.parent;
  for (var depth = 0; depth < 8 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' || tag == 'html') {
      break;
    }
    if (current.classes.any(
      (name) => _paginationContainerClasses.contains(name.toLowerCase()),
    )) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

bool _isInsideFolderNavContainer(dom.Element el) {
  var current = el.parent;
  for (var depth = 0; depth < 8 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' || tag == 'html') {
      break;
    }
    final idLower = current.id.toLowerCase();
    if (idLower == 'fav_sidebar' ||
        idLower == 'fav_nav' ||
        idLower == 'rb-favpop' ||
        current.classes.any(
          (name) => _folderNavContainerClasses.contains(name.toLowerCase()),
        )) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

bool _isFavoritesListElement(dom.Element el) =>
    el.classes.contains('fav_list') || el.id == 'fav_list';

bool _isInsideFavoritesList(dom.Element el) {
  dom.Element? current = el;
  for (var depth = 0; depth < 10 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' || tag == 'html') {
      break;
    }
    if (_isFavoritesListElement(current)) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

bool _isFavoriteCardElement(dom.Element el) =>
    el.classes.any((name) => _favoriteCardClasses.contains(name.toLowerCase()));

bool _isListOrPageWrapperElement(dom.Element el) {
  final tag = el.localName?.toLowerCase();
  if (const {
    'body',
    'html',
    'main',
    'section',
    'ul',
    'ol',
    'table',
    'tbody',
    'thead',
    'tfoot',
  }.contains(tag)) {
    return true;
  }
  if (_isFavoritesListElement(el)) {
    return true;
  }
  return el.classes.any(
    (name) => const {
      'gallary_wrap',
      'gallery_wrap',
      'updatelist',
    }.contains(name.toLowerCase()),
  );
}

dom.Element? _findComicCardContainer(
  dom.Element anchor,
  int comicId, {
  required Uri pageUri,
  required Uri originUri,
}) {
  if (_isInExcludedFavoriteRegion(anchor)) {
    return null;
  }
  dom.Element best = anchor;
  var current = anchor.parent;
  for (var depth = 0; depth < 8 && current != null; depth++) {
    if (_isExcludedFavoriteRegionElement(current)) {
      return null;
    }
    if (_isListOrPageWrapperElement(current)) {
      break;
    }
    final distinctAids = <int>{};
    for (final a in current.querySelectorAll('a[href]')) {
      final aid = _extractComicAid(a.attributes['href'] ?? '');
      if (aid != null) {
        distinctAids.add(aid);
      }
    }
    if (distinctAids.length > 1) {
      break;
    }
    final deleteIds = _extractVerifiedDeleteFavIds(
      current,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (deleteIds.length > 1) {
      break;
    }
    best = current;
    final tag = current.localName?.toLowerCase();
    if (tag == 'li' ||
        tag == 'tr' ||
        tag == 'article' ||
        _isFavoriteCardElement(current)) {
      break;
    }
    current = current.parent;
  }
  return best;
}

/// Distinguishes actual list-card membership from other comic links on the
/// same selected page. Older markup may use an unwrapped artwork card, but
/// only a verified existing delete control can establish that membership.
dom.Element? _findVerifiedFavoriteMemberCard(
  dom.Element anchor, {
  required int comicId,
  required Uri pageUri,
  required Uri originUri,
  required bool hasFavoritesList,
  Map<dom.Element, _MobileCardMatch?>? mobileCardCache,
}) {
  if (_isExcludedFavoriteRegionElement(anchor)) {
    return null;
  }
  final mobileMatch = _findConfirmedMobileFavoriteCard(
    anchor,
    comicId: comicId,
    pageUri: pageUri,
    originUri: originUri,
    hasFavoritesList: hasFavoritesList,
    cardCache: mobileCardCache,
  );
  if (mobileMatch != null) {
    return mobileMatch.card;
  }
  if (_isInMobileEnvelope(anchor, hasFavoritesList: hasFavoritesList)) {
    return null;
  }
  dom.Element? artwork;
  dom.Element? legacyCard;
  dom.Element? singleDivCard;
  var singleDivCardStopped = false;
  var inFavoritesList = false;
  var current = anchor.parent;
  for (var depth = 0; depth < 8 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' || tag == 'html') break;
    if (_isExcludedFavoriteRegionElement(current)) {
      return null;
    }
    if (_isFavoritesListElement(current)) {
      inFavoritesList = true;
    } else if (!inFavoritesList) {
      if (_isFavoriteCardElement(current)) {
        artwork ??= current;
      }
      if (const {'li', 'tr', 'article'}.contains(tag)) {
        legacyCard ??= current;
      } else if (tag == 'div' && !singleDivCardStopped) {
        if (_isListOrPageWrapperElement(current)) {
          singleDivCardStopped = true;
        } else {
          final distinctAids = <int>{};
          for (final a in current.querySelectorAll('a[href]')) {
            final aid = _extractComicAid(a.attributes['href'] ?? '');
            if (aid != null) {
              distinctAids.add(aid);
            }
          }
          final deleteIds = _extractVerifiedDeleteFavIds(
            current,
            pageUri: pageUri,
            originUri: originUri,
          );
          if (distinctAids.length > 1 || deleteIds.length > 1) {
            singleDivCardStopped = true;
          } else {
            singleDivCard = current;
            if (deleteIds.length == 1) {
              singleDivCardStopped = true;
            }
          }
        }
      }
    }
    current = current.parent;
  }
  final card = artwork ?? legacyCard ?? singleDivCard;
  if (card == null || (hasFavoritesList && !inFavoritesList)) return null;
  final links = card.querySelectorAll('a[href]');
  if (links.length > 48) return null;
  for (final link in links) {
    final uri = _tryResolveSameOrigin(
      pageUri,
      link.attributes['href']!,
      originUri,
    );
    if (uri == null) continue;
    final linkedComicId = _extractComicAid(uri.path);
    if (linkedComicId != null && linkedComicId != comicId) return null;
  }
  final deleteFavId = _extractVerifiedDeleteFavId(
    card,
    pageUri: pageUri,
    originUri: originUri,
  );
  final hasVerifiedDelete = deleteFavId > 0;
  return (inFavoritesList && artwork != null) || hasVerifiedDelete
      ? card
      : null;
}

typedef _MobileCardMatch = ({int comicId, int favId, int favRecordId});

final RegExp _mobileFavDelRecordRelativePattern = RegExp(
  r'^/?users-fav_del-id-([1-9]\d*)\.html$',
  caseSensitive: false,
);

final RegExp _mobileFavDelRecordPathPattern = RegExp(
  r'^/users-fav_del-id-([1-9]\d*)\.html$',
  caseSensitive: false,
);

int? _extractVerifiedMobileDeleteRecordId(
  String rawUrl, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final trimmed = rawUrl.trim();
  if (!_mobileFavDelRecordRelativePattern.hasMatch(trimmed)) {
    return null;
  }
  final resolved = _tryResolveSameOrigin(pageUri, trimmed, originUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }
  final pathMatch = _mobileFavDelRecordPathPattern.firstMatch(resolved.path);
  if (pathMatch == null) {
    return null;
  }
  final id = int.tryParse(pathMatch.group(1) ?? '');
  return (id != null && id > 0) ? id : null;
}

const Set<String> _jsNonCalleeKeywords = <String>{
  'void',
  'return',
  'if',
  'else',
  'while',
  'do',
  'for',
  'switch',
  'case',
  'catch',
  'with',
  'typeof',
  'delete',
  'throw',
  'await',
  'yield',
  'in',
  'instanceof',
  'new',
  'function',
};

bool _hasActiveJsDeleteStatement(String codeWithMarker) {
  if (RegExp(
    r'^\s*(?:javascript\s*:\s*)?return(?:\b[^;\x00]*;|[ \t]*[\r\n]+)\s*\S',
    caseSensitive: false,
  ).hasMatch(codeWithMarker)) {
    return false;
  }
  if (RegExp(
    r'(?:\blocation(?:\s*\.\s*href)?|\.\s*href)\s*=(?!=)',
    caseSensitive: false,
  ).hasMatch(codeWithMarker)) {
    return true;
  }
  for (final m in RegExp(
    r'([A-Za-z_$][\w$]*|\])\s*\(',
  ).allMatches(codeWithMarker)) {
    final callee = (m.group(1) ?? '').toLowerCase();
    if (_jsNonCalleeKeywords.contains(callee)) {
      continue;
    }
    var depth = 1;
    var containsMarker = false;
    for (var i = m.end; i < codeWithMarker.length && depth > 0; i++) {
      final ch = codeWithMarker.codeUnitAt(i);
      if (ch == 0x28 /* ( */ ) {
        depth++;
      } else if (ch == 0x29 /* ) */ ) {
        depth--;
      } else if (ch == 0x00) {
        containsMarker = true;
      }
    }
    if (depth == 0 && containsMarker) {
      return true;
    }
  }
  return false;
}

enum _JsFavDelOutcome {
  none,
  explicit,
  genericJs,
  foreign,
  unverifiedUrl,
  invalid,
}

({
  _JsFavDelOutcome outcome,
  Set<int> aidIds,
  Set<int> recordIds,
  bool genericThisOnly,
})
_inspectMobileJsFavDelAttr(
  String rawValue, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final stripped = _stripJsComments(rawValue);
  if (stripped.isEmpty) {
    return (
      outcome: _JsFavDelOutcome.none,
      aidIds: const <int>{},
      recordIds: const <int>{},
      genericThisOnly: false,
    );
  }
  if (_onclickReferencesForeignUrl(stripped, pageUri, originUri)) {
    return (
      outcome: _JsFavDelOutcome.foreign,
      aidIds: const <int>{},
      recordIds: const <int>{},
      genericThisOnly: false,
    );
  }
  if (!stripped.toLowerCase().contains('fav_del')) {
    return (
      outcome: _JsFavDelOutcome.none,
      aidIds: const <int>{},
      recordIds: const <int>{},
      genericThisOnly: false,
    );
  }
  final aidIds = <int>{};
  final recordIds = <int>{};
  var sawLiteral = false;
  var sawUnverifiedUrl = false;
  for (final match in _jsQuotedStringPattern.allMatches(stripped)) {
    final token = match.group(0) ?? '';
    final literal = token.length >= 2
        ? token.substring(1, token.length - 1).trim()
        : '';
    if (literal.isEmpty || !literal.toLowerCase().contains('fav_del')) {
      continue;
    }
    sawLiteral = true;
    if (token.startsWith('`') && literal.contains(r'${')) {
      return (
        outcome: _JsFavDelOutcome.invalid,
        aidIds: aidIds,
        recordIds: recordIds,
        genericThisOnly: false,
      );
    }
    final resolved = _tryResolveSameOrigin(pageUri, literal, originUri);
    final aid = resolved == null
        ? null
        : _extractVerifiedDeleteFavIdFromUri(resolved);
    if (aid != null && aid > 0) {
      aidIds.add(aid);
      continue;
    }
    final recordId = _extractVerifiedMobileDeleteRecordId(
      literal,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (recordId != null && recordId > 0) {
      recordIds.add(recordId);
      continue;
    }
    if (resolved != null &&
        !RegExp(r'\s').hasMatch(literal) &&
        (literal.contains('/') ||
            literal.contains('?') ||
            literal.contains('.'))) {
      sawUnverifiedUrl = true;
      continue;
    }
    return (
      outcome: _JsFavDelOutcome.invalid,
      aidIds: aidIds,
      recordIds: recordIds,
      genericThisOnly: false,
    );
  }
  final code = stripped.replaceAll('\x00', ' ').replaceAllMapped(
    _jsQuotedStringPattern,
    (m) {
      final token = m.group(0) ?? '';
      return token.toLowerCase().contains('fav_del') ? '\x00' : ' ';
    },
  );
  final outsideCount = _mobileFavDelTokenPattern.allMatches(code).length;
  if (sawLiteral) {
    if (outsideCount > 1 || !_hasActiveJsDeleteStatement(code)) {
      return (
        outcome: _JsFavDelOutcome.invalid,
        aidIds: aidIds,
        recordIds: recordIds,
        genericThisOnly: false,
      );
    }
    if (sawUnverifiedUrl) {
      final wellDelimited =
          RegExp(r'[(=,]\s*\x00(?=\s*(?:[),;}]|$))').allMatches(code).length ==
          '\x00'.allMatches(code).length;
      return (
        outcome: wellDelimited
            ? _JsFavDelOutcome.unverifiedUrl
            : _JsFavDelOutcome.invalid,
        aidIds: const <int>{},
        recordIds: const <int>{},
        genericThisOnly: false,
      );
    }
    return (
      outcome: _JsFavDelOutcome.explicit,
      aidIds: aidIds,
      recordIds: recordIds,
      genericThisOnly: false,
    );
  }
  if (outsideCount == 0) {
    return (
      outcome: _JsFavDelOutcome.none,
      aidIds: const <int>{},
      recordIds: const <int>{},
      genericThisOnly: false,
    );
  }
  if (outsideCount > 1 || !_mobileFavDelCallPattern.hasMatch(stripped)) {
    return (
      outcome: _JsFavDelOutcome.invalid,
      aidIds: const <int>{},
      recordIds: const <int>{},
      genericThisOnly: false,
    );
  }
  return (
    outcome: _JsFavDelOutcome.genericJs,
    aidIds: const <int>{},
    recordIds: const <int>{},
    genericThisOnly: _mobileFavDelThisCallPattern.hasMatch(stripped),
  );
}

final RegExp _mobileFavDelTokenPattern = RegExp(
  r'\bfav_del\b',
  caseSensitive: false,
);

final RegExp _jsCommentOrStringPattern = RegExp(
  r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`|/\*[\s\S]*?(?:\*/|$)|(?<!:)//[^\r\n]*''',
);

final RegExp _jsQuotedStringPattern = RegExp(
  r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`''',
);

final RegExp _mobileFavDelCallPattern = RegExp(
  r'''\bfav_del\s*(?:\.\s*call\s*)?\(\s*(?:(?:null|undefined)\s*,\s*)?(?:this|\+?[1-9]\d*|"\s*\+?[1-9]\d*\s*"|'\s*\+?[1-9]\d*\s*'|`\s*\+?[1-9]\d*\s*`)(?:\s*,\s*(?:this|\+?[1-9]\d*|"\s*\+?[1-9]\d*\s*"|'\s*\+?[1-9]\d*\s*'|`\s*\+?[1-9]\d*\s*`|true|false|event))*\s*\)''',
  caseSensitive: false,
);

final RegExp _mobileFavDelThisCallPattern = RegExp(
  r'''\bfav_del\s*(?:\.\s*call\s*)?\(\s*(?:(?:null|undefined)\s*,\s*)?this(?:\s*,\s*(?:event|true|false))*\s*\)''',
  caseSensitive: false,
);

String _stripJsComments(String js) =>
    js.replaceAllMapped(_jsCommentOrStringPattern, (m) {
      final token = m.group(0) ?? '';
      return token.startsWith('/') ? ' ' : token;
    }).trim();

bool _hasClassIgnoreCase(dom.Element el, String lowerClass) =>
    el.classes.any((name) => name.toLowerCase() == lowerClass);

bool _hasAncestorClassWithin(
  dom.Element el,
  dom.Element stopAt,
  String lowerClass, {
  int maxDepth = 3,
}) {
  if (_isExcludedFavoriteRegionElement(el)) return false;
  var matched = false;
  var current = el.parent;
  for (
    var depth = 0;
    current != null && current != stopAt;
    depth++, current = current.parent
  ) {
    if (_isExcludedFavoriteRegionElement(current)) return false;
    if (depth < maxDepth && _hasClassIgnoreCase(current, lowerClass)) {
      matched = true;
    }
  }
  return matched;
}

bool _isInsideMobileFavoritesShelf(dom.Element card) {
  var current = card.parent;
  for (var depth = 0; depth < 3 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' ||
        tag == 'html' ||
        _isExcludedFavoriteRegionElement(current) ||
        _hasClassIgnoreCase(current, 'itembox')) {
      return false;
    }
    if (_hasClassIgnoreCase(current, 'updatelist')) {
      return !_isInExcludedFavoriteRegion(current);
    }
    current = current.parent;
  }
  return false;
}

bool _isInMobileEnvelope(dom.Element anchor, {required bool hasFavoritesList}) {
  if (hasFavoritesList) {
    return false;
  }
  var current = anchor.parent;
  for (var depth = 0; depth < 8 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' ||
        tag == 'html' ||
        _isExcludedFavoriteRegionElement(current)) {
      return false;
    }
    if (current.classes.contains('wn-fav-card')) return true;
    if (tag == 'div' &&
        _hasClassIgnoreCase(current, 'itembox') &&
        _isInsideMobileFavoritesShelf(current)) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

bool _collectMobileDeleteAttrSignals(
  dom.Element el, {
  required Uri pageUri,
  required Uri originUri,
  required Set<int> explicitDeleteIds,
  required Set<int> explicitRecordIds,
  required bool Function() onGenericJs,
}) {
  final elExplicitIds = <int>{};
  final elExplicitRecordIds = <int>{};
  var elGenericJsCount = 0;
  var elGenericThisOnly = true;

  bool recordAid(int id) {
    if (explicitRecordIds.isNotEmpty) return false;
    elExplicitIds.add(id);
    explicitDeleteIds.add(id);
    return explicitDeleteIds.length <= 1;
  }

  bool recordMobileId(int id) {
    if (explicitDeleteIds.isNotEmpty) return false;
    elExplicitRecordIds.add(id);
    explicitRecordIds.add(id);
    return explicitRecordIds.length <= 1;
  }

  for (final attr in const <String>[
    'href',
    'onclick',
    'data-href',
    'data-url',
    'action',
    'formaction',
  ]) {
    final rawValue = el.attributes[attr]?.trim() ?? '';
    if (rawValue.isEmpty || rawValue.startsWith('#')) continue;
    final isJs =
        attr == 'onclick' || rawValue.toLowerCase().startsWith('javascript:');
    if (!isJs) {
      if (!rawValue.toLowerCase().contains('fav_del')) continue;
      final resolved = _tryResolveSameOrigin(pageUri, rawValue, originUri);
      final aid = resolved == null
          ? null
          : _extractVerifiedDeleteFavIdFromUri(resolved);
      if (aid != null && aid > 0) {
        if (!recordAid(aid)) return false;
        continue;
      }
      final recordId = _extractVerifiedMobileDeleteRecordId(
        rawValue,
        pageUri: pageUri,
        originUri: originUri,
      );
      if (recordId != null && recordId > 0) {
        if (!recordMobileId(recordId)) return false;
        continue;
      }
      return false;
    }
    final inspected = _inspectMobileJsFavDelAttr(
      rawValue,
      pageUri: pageUri,
      originUri: originUri,
    );
    switch (inspected.outcome) {
      case _JsFavDelOutcome.none:
        continue;
      case _JsFavDelOutcome.foreign:
      case _JsFavDelOutcome.unverifiedUrl:
      case _JsFavDelOutcome.invalid:
        return false;
      case _JsFavDelOutcome.explicit:
        for (final aid in inspected.aidIds) {
          if (!recordAid(aid)) return false;
        }
        for (final recordId in inspected.recordIds) {
          if (!recordMobileId(recordId)) return false;
        }
        continue;
      case _JsFavDelOutcome.genericJs:
        elGenericJsCount++;
        if (!inspected.genericThisOnly) {
          elGenericThisOnly = false;
        }
    }
  }
  final elExplicitCount = elExplicitIds.length + elExplicitRecordIds.length;
  if (elGenericJsCount > 0 &&
      !(elExplicitCount == 1 && elGenericJsCount == 1 && elGenericThisOnly)) {
    for (var i = 0; i < elGenericJsCount; i++) {
      if (!onGenericJs()) return false;
    }
  }
  return true;
}

_MobileCardMatch? _validateShelfGridCard(
  dom.Element card, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final grid = card.parent;
  if (grid == null ||
      grid.id != 'wn-fav-grid' ||
      !grid.classes.contains('wn-fav-grid') ||
      grid.parent?.id != 'wn-fav') {
    return null;
  }
  int? comicId;
  for (final selector in const ['a.wn-fav-cover', '.wn-fav-info a.wn-fav-title']) {
    final links = card.querySelectorAll(selector);
    if (links.length != 1 || _isInExcludedFavoriteRegion(links.single)) {
      return null;
    }
    final href = links.single.attributes['href']?.trim() ?? '';
    final uri = _tryResolveSameOrigin(pageUri, href, originUri);
    final id = uri == null ? null : _extractComicAid(uri.path);
    if (id == null || id <= 0 || (comicId != null && comicId != id)) {
      return null;
    }
    comicId = id;
  }
  final id = comicId!;
  final declared = card.attributes['data-aid'];
  if (declared != null && int.tryParse(declared) != id) return null;

  // data-aid and the checkbox identify the work, never the favorite record.
  // Keep a readable card when the action target cannot be confirmed.
  final readOnly = (comicId: id, favId: 0, favRecordId: 0);
  final aids = <int>{};
  final records = <int>{};
  for (final action in card.querySelectorAll('.wn-fav-acts a, .wn-fav-acts button')) {
    final href = action.attributes['href'] ?? '';
    if (_extractComicAid(href) != null) {
      final uri = _tryResolveSameOrigin(pageUri, href, originUri);
      if (uri == null || _extractComicAid(uri.path) != id) return readOnly;
    }
    if (_isInExcludedFavoriteRegion(action) ||
        !_collectMobileDeleteAttrSignals(
          action,
          pageUri: pageUri,
          originUri: originUri,
          explicitDeleteIds: aids,
          explicitRecordIds: records,
          onGenericJs: () => false,
        )) {
      return readOnly;
    }
  }
  return (
    comicId: id,
    favId: aids.singleOrNull ?? 0,
    favRecordId: records.singleOrNull ?? 0,
  );
}

_MobileCardMatch? _validateMobileFavoriteCard(
  dom.Element card, {
  required Uri pageUri,
  required Uri originUri,
}) {
  if (card.classes.contains('wn-fav-card')) {
    return _validateShelfGridCard(card, pageUri: pageUri, originUri: originUri);
  }
  if (!_isInsideMobileFavoritesShelf(card)) {
    return null;
  }
  var hasItemImg = false;
  var hasItemTxt = false;
  var linkCount = 0;
  int? cardComicId;
  final explicitDeleteIds = <int>{};
  final explicitRecordIds = <int>{};
  var genericJsCount = 0;
  var invalid = false;

  void visit(dom.Element el, bool inExcluded) {
    if (invalid) return;
    if (_hasClassIgnoreCase(el, 'itembox') ||
        _hasClassIgnoreCase(el, 'updatelist')) {
      invalid = true;
      return;
    }
    final excluded = inExcluded || _isExcludedFavoriteRegionElement(el);
    final tag = el.localName?.toLowerCase();
    if (!excluded) {
      if (_hasClassIgnoreCase(el, 'itemimg')) hasItemImg = true;
      if (_hasClassIgnoreCase(el, 'itemtxt')) hasItemTxt = true;
    }
    if (tag == 'a' && el.attributes.containsKey('href')) {
      if (++linkCount > 48) {
        invalid = true;
        return;
      }
      final rawHref = el.attributes['href']?.trim() ?? '';
      if (rawHref.isNotEmpty &&
          !rawHref.startsWith('#') &&
          !rawHref.toLowerCase().startsWith('javascript:')) {
        final resolved = _tryResolveSameOrigin(pageUri, rawHref, originUri);
        if (resolved == null) {
          if (_extractComicAid(rawHref) != null) {
            invalid = true;
            return;
          }
        } else {
          final aid = _extractComicAid(resolved.path);
          if (aid != null) {
            if (aid <= 0 || (cardComicId != null && cardComicId != aid)) {
              invalid = true;
              return;
            }
            cardComicId = aid;
          }
        }
      }
    }
    if (!excluded &&
        (tag == 'a' ||
            tag == 'button' ||
            tag == 'form' ||
            (tag == 'input' && el.attributes.containsKey('formaction')) ||
            el.attributes.containsKey('data-href') ||
            el.attributes.containsKey('data-url') ||
            el.attributes.containsKey('onclick'))) {
      if (!_collectMobileDeleteAttrSignals(
        el,
        pageUri: pageUri,
        originUri: originUri,
        explicitDeleteIds: explicitDeleteIds,
        explicitRecordIds: explicitRecordIds,
        onGenericJs: () => ++genericJsCount <= 1,
      )) {
        invalid = true;
        return;
      }
    }
    for (final child in el.children) {
      visit(child, excluded);
      if (invalid) return;
    }
  }

  for (final child in card.children) {
    visit(child, false);
    if (invalid) return null;
  }
  final resolvedComicId = cardComicId;
  if (!hasItemImg || !hasItemTxt || resolvedComicId == null) {
    return null;
  }
  if (explicitDeleteIds.length == 1 &&
      explicitRecordIds.isEmpty &&
      genericJsCount == 0) {
    return (
      comicId: resolvedComicId,
      favId: explicitDeleteIds.single,
      favRecordId: 0,
    );
  }
  if (explicitRecordIds.length == 1 &&
      explicitDeleteIds.isEmpty &&
      genericJsCount == 0) {
    return (
      comicId: resolvedComicId,
      favId: 0,
      favRecordId: explicitRecordIds.single,
    );
  }
  if (explicitDeleteIds.isEmpty &&
      explicitRecordIds.isEmpty &&
      genericJsCount == 1) {
    return (comicId: resolvedComicId, favId: 0, favRecordId: 0);
  }
  return null;
}

({dom.Element card, int favId, int favRecordId})?
_findConfirmedMobileFavoriteCard(
  dom.Element anchor, {
  required int comicId,
  required Uri pageUri,
  required Uri originUri,
  required bool hasFavoritesList,
  Map<dom.Element, _MobileCardMatch?>? cardCache,
}) {
  if (hasFavoritesList ||
      comicId <= 0 ||
      pageUri.userInfo.isNotEmpty ||
      !_isSameHttpsOrigin(originUri, pageUri) ||
      !_isFavoriteNavigationUri(pageUri) ||
      _isInExcludedFavoriteRegion(anchor)) {
    return null;
  }
  dom.Element? card;
  var inCardSlot = false;
  var current = anchor.parent;
  for (var depth = 0; depth < 6 && current != null; depth++) {
    final tag = current.localName?.toLowerCase();
    if (tag == 'body' ||
        tag == 'html' ||
        _isExcludedFavoriteRegionElement(current)) {
      return null;
    }
    if (tag == 'div' && current.classes.contains('wn-fav-card')) {
      card = current;
      inCardSlot = anchor.classes.contains('wn-fav-cover') ||
          anchor.classes.contains('wn-fav-title');
      break;
    }
    if (_hasClassIgnoreCase(current, 'itemimg') ||
        _hasClassIgnoreCase(current, 'itemtxt')) {
      inCardSlot = true;
    }
    if (tag == 'div' && _hasClassIgnoreCase(current, 'itembox')) {
      card = current;
      break;
    }
    current = current.parent;
  }
  if (card == null || !inCardSlot) {
    return null;
  }
  final resolvedCard = card;
  final match = cardCache != null
      ? cardCache.putIfAbsent(
          resolvedCard,
          () => _validateMobileFavoriteCard(
            resolvedCard,
            pageUri: pageUri,
            originUri: originUri,
          ),
        )
      : _validateMobileFavoriteCard(
          resolvedCard,
          pageUri: pageUri,
          originUri: originUri,
        );
  if (match == null || match.comicId != comicId) {
    return null;
  }
  return (
    card: resolvedCard,
    favId: match.favId,
    favRecordId: match.favRecordId,
  );
}

bool _hasConfirmedMobileFavoriteCard(
  dom.Document doc, {
  required Uri pageUri,
  required Uri originUri,
}) {
  if (pageUri.userInfo.isNotEmpty ||
      !_isSameHttpsOrigin(originUri, pageUri) ||
      !_isFavoriteNavigationUri(pageUri)) {
    return false;
  }
  final cardCache = <dom.Element, _MobileCardMatch?>{};
  for (final anchor in doc.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href']?.trim();
    if (href == null || href.isEmpty) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final comicId = _extractComicAid(resolved.path);
    if (comicId == null || comicId <= 0) {
      continue;
    }
    if (_findConfirmedMobileFavoriteCard(
          anchor,
          comicId: comicId,
          pageUri: pageUri,
          originUri: originUri,
          hasFavoritesList: false,
          cardCache: cardCache,
        ) !=
        null) {
      return true;
    }
  }
  return false;
}

const int _maxDiagnosticCards = 24;
const List<String> _diagnosticDeleteAttrs = <String>[
  'href',
  'data-href',
  'data-url',
  'action',
  'formaction',
  'onclick',
];

_FavoriteListIssue _classifyUnrecognizedFavoriteList({
  required dom.Document doc,
  required String rawBody,
  required Uri pageUri,
  required Uri originUri,
}) {
  if ((rawBody.isNotEmpty &&
          _looksLikeErrorOrMaintenanceDocument(doc, rawBody)) ||
      _hasLoginPasswordForm(doc) ||
      (_hasLoginLink(doc) &&
          !_hasLogoutLink(doc, pageUri: pageUri, originUri: originUri))) {
    return _FavoriteListIssue.blockedByAuthOrValidationMarkers;
  }
  final validNavUri =
      pageUri.userInfo.isEmpty &&
      _isSameHttpsOrigin(originUri, pageUri) &&
      _isFavoriteNavigationUri(pageUri);
  final cards = <dom.Element>[];
  var hasUpdateList = false;
  for (final el in doc.querySelectorAll('div, li, article, ul, section')) {
    if (_isInExcludedFavoriteRegion(el)) continue;
    hasUpdateList = hasUpdateList || _hasClassIgnoreCase(el, 'updatelist');
    if (cards.length < _maxDiagnosticCards &&
        _hasClassIgnoreCase(el, 'itembox')) {
      cards.add(el);
    }
    if (hasUpdateList && cards.length >= _maxDiagnosticCards) break;
  }
  if (!validNavUri &&
      (cards.isNotEmpty ||
          hasUpdateList ||
          _hasNonExcludedComicAidAnchor(
            doc,
            pageUri: pageUri,
            originUri: originUri,
          ))) {
    return _FavoriteListIssue.outsideFavoritesNavPath;
  }
  if (cards.isEmpty) return _FavoriteListIssue.noRecognizedListOrCards;

  final seen = <_FavoriteListIssue>{};
  for (final card in cards) {
    final issue = _summarizeRejectedMobileCard(
      card,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (issue == _FavoriteListIssue.suspiciousOrConflictingAction) return issue;
    seen.add(issue);
  }
  for (final issue in const <_FavoriteListIssue>[
    _FavoriteListIssue.mobileDeleteNonAidPath,
    _FavoriteListIssue.mobileOnclickUnsupported,
    _FavoriteListIssue.mobileMissingDeleteControl,
    _FavoriteListIssue.cardLayoutOrAnchorRejected,
  ]) {
    if (seen.contains(issue)) return issue;
  }
  return _FavoriteListIssue.noRecognizedListOrCards;
}

_FavoriteListIssue _summarizeRejectedMobileCard(
  dom.Element card, {
  required Uri pageUri,
  required Uri originUri,
}) {
  if (card.localName?.toLowerCase() != 'div' ||
      !_isInsideMobileFavoritesShelf(card)) {
    return _FavoriteListIssue.cardLayoutOrAnchorRejected;
  }
  var hasImg = false;
  var hasTxt = false;
  var sawSuspicious = false;
  var sawNonAid = false;
  var sawBadJs = false;
  var sawValidDel = false;
  final comicAids = <int>{};
  final deleteIds = <int>{};
  final recordIds = <int>{};

  for (final el in card.querySelectorAll('*')) {
    if (_hasClassIgnoreCase(el, 'itembox') ||
        _hasClassIgnoreCase(el, 'updatelist')) {
      return _FavoriteListIssue.cardLayoutOrAnchorRejected;
    }
    if (_isInExcludedFavoriteRegion(el)) continue;
    hasImg = hasImg || _hasClassIgnoreCase(el, 'itemimg');
    hasTxt = hasTxt || _hasClassIgnoreCase(el, 'itemtxt');
    if (el.localName?.toLowerCase() == 'a') {
      final rawHref = el.attributes['href']?.trim() ?? '';
      final resolved = _tryResolveSameOrigin(pageUri, rawHref, originUri);
      final aid = resolved == null ? null : _extractComicAid(resolved.path);
      if (aid != null && aid > 0) comicAids.add(aid);
    }
    for (final attr in _diagnosticDeleteAttrs) {
      final raw = el.attributes[attr]?.trim() ?? '';
      if (raw.isEmpty ||
          raw.startsWith('#') ||
          !raw.toLowerCase().contains('fav_del')) {
        continue;
      }
      if (attr == 'onclick' || raw.toLowerCase().startsWith('javascript:')) {
        final inspected = _inspectMobileJsFavDelAttr(
          raw,
          pageUri: pageUri,
          originUri: originUri,
        );
        switch (inspected.outcome) {
          case _JsFavDelOutcome.none:
            continue;
          case _JsFavDelOutcome.foreign:
            sawSuspicious = true;
            continue;
          case _JsFavDelOutcome.unverifiedUrl:
            sawNonAid = true;
            continue;
          case _JsFavDelOutcome.invalid:
            sawBadJs = true;
            continue;
          case _JsFavDelOutcome.explicit:
            deleteIds.addAll(inspected.aidIds);
            recordIds.addAll(inspected.recordIds);
            sawValidDel = true;
            continue;
          case _JsFavDelOutcome.genericJs:
            sawValidDel = true;
            continue;
        }
      } else {
        final resolved = _tryResolveSameOrigin(pageUri, raw, originUri);
        final id = resolved == null
            ? null
            : _extractVerifiedDeleteFavIdFromUri(resolved);
        final recordId = _extractVerifiedMobileDeleteRecordId(
          raw,
          pageUri: pageUri,
          originUri: originUri,
        );
        if (resolved == null) {
          sawSuspicious = true;
        } else if (id != null && id > 0) {
          deleteIds.add(id);
          sawValidDel = true;
        } else if (recordId != null && recordId > 0) {
          recordIds.add(recordId);
          sawValidDel = true;
        } else {
          sawNonAid = true;
        }
      }
    }
  }
  if (sawSuspicious ||
      deleteIds.length > 1 ||
      recordIds.length > 1 ||
      (deleteIds.isNotEmpty && recordIds.isNotEmpty)) {
    return _FavoriteListIssue.suspiciousOrConflictingAction;
  }
  if (sawNonAid) return _FavoriteListIssue.mobileDeleteNonAidPath;
  if (sawBadJs) return _FavoriteListIssue.mobileOnclickUnsupported;
  if (!hasImg || !hasTxt || comicAids.length != 1) {
    return _FavoriteListIssue.cardLayoutOrAnchorRejected;
  }
  return sawValidDel
      ? _FavoriteListIssue.cardLayoutOrAnchorRejected
      : _FavoriteListIssue.mobileMissingDeleteControl;
}

final _favoriteMemberDeletePath = RegExp(
  r'^/users-fav_del-aid-(\d+)\.html$',
  caseSensitive: false,
);

int? _extractVerifiedDeleteFavIdFromUri(Uri uri) {
  final pathMatch = _favoriteMemberDeletePath.firstMatch(uri.path);
  if (pathMatch != null) {
    final parsed = int.tryParse(pathMatch.group(1) ?? '');
    if (parsed == null || parsed <= 0) {
      return null;
    }
    for (final entry in uri.queryParametersAll.entries) {
      if (entry.key.toLowerCase() == 'aid') {
        if (!entry.value.every((v) => int.tryParse(v.trim()) == parsed)) {
          return null;
        }
      }
    }
    return parsed;
  }
  final pathLower = uri.path.toLowerCase();
  if (pathLower.isEmpty || pathLower == '/' || pathLower == '/index.php') {
    String? ctl;
    String? act;
    final aidValues = <int>{};
    var sawAidParam = false;
    for (final entry in uri.queryParametersAll.entries) {
      final keyLower = entry.key.toLowerCase();
      if (keyLower == 'ctl') {
        ctl = entry.value.isEmpty
            ? null
            : entry.value.last.trim().toLowerCase();
      } else if (keyLower == 'act') {
        act = entry.value.isEmpty
            ? null
            : entry.value.last.trim().toLowerCase();
      } else if (keyLower == 'aid') {
        sawAidParam = true;
        for (final v in entry.value) {
          final parsed = int.tryParse(v.trim());
          if (parsed == null || parsed <= 0) {
            return null;
          }
          aidValues.add(parsed);
        }
      }
    }
    if (ctl == 'users' &&
        act == 'fav_del' &&
        sawAidParam &&
        aidValues.length == 1) {
      return aidValues.single;
    }
  }
  return null;
}

Set<int> _extractVerifiedDeleteFavIdsFromJs(
  String jsExpr, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final stripped = _stripJsComments(jsExpr);
  if (stripped.isEmpty ||
      _onclickReferencesForeignUrl(stripped, pageUri, originUri)) {
    return const <int>{};
  }
  final ids = <int>{};
  for (final match in _jsQuotedStringPattern.allMatches(stripped)) {
    final token = match.group(0) ?? '';
    final literal = token.length >= 2
        ? token.substring(1, token.length - 1).trim()
        : '';
    if (literal.isEmpty ||
        !literal.toLowerCase().contains('fav_del') ||
        (token.startsWith('`') && literal.contains(r'${'))) {
      continue;
    }
    final resolved = _tryResolveSameOrigin(pageUri, literal, originUri);
    if (resolved == null) {
      continue;
    }
    final id = _extractVerifiedDeleteFavIdFromUri(resolved);
    if (id != null && id > 0) {
      ids.add(id);
    }
  }
  return ids;
}

Set<int> _extractVerifiedDeleteFavIds(
  dom.Element container, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final ids = <int>{};
  for (final el in container.querySelectorAll(
    'a, button, form, input[formaction], [data-href], [data-url], [onclick]',
  )) {
    for (final attr in const <String>[
      'href',
      'onclick',
      'data-href',
      'data-url',
      'action',
      'formaction',
    ]) {
      final value = el.attributes[attr]?.trim();
      if (value == null || value.isEmpty || value.startsWith('#')) {
        continue;
      }
      if (attr == 'onclick' || value.toLowerCase().startsWith('javascript:')) {
        ids.addAll(
          _extractVerifiedDeleteFavIdsFromJs(
            value,
            pageUri: pageUri,
            originUri: originUri,
          ),
        );
        continue;
      }
      final resolved = _tryResolveSameOrigin(pageUri, value, originUri);
      if (resolved == null) {
        continue;
      }
      final id = _extractVerifiedDeleteFavIdFromUri(resolved);
      if (id != null && id > 0) {
        ids.add(id);
      }
    }
  }
  return ids;
}

bool _docContainsVerifiedDeleteFavId(
  dom.Document doc, {
  required Uri pageUri,
  required Uri originUri,
  required int favouriteId,
}) {
  final body = doc.body;
  if (body == null || favouriteId <= 0) {
    return false;
  }
  return _extractVerifiedDeleteFavIds(
    body,
    pageUri: pageUri,
    originUri: originUri,
  ).contains(favouriteId);
}

String _extractComicTitle(dom.Element container, dom.Element primaryAnchor) {
  if (container.classes.contains('wn-fav-card')) {
    final title = container.querySelector('.wn-fav-info a.wn-fav-title');
    final full = _cleanLabel(title?.attributes['title'] ?? '');
    if (full.isNotEmpty) return full;
    final text = _cleanLabel(title?.text ?? '');
    if (text.isNotEmpty) return text;
    final cover = container.querySelector('a.wn-fav-cover');
    final label = _cleanLabel(cover?.attributes['title'] ?? '');
    if (label.isNotEmpty) return label;
    return _cleanLabel(cover?.querySelector('img')?.attributes['alt'] ?? '');
  }
  if (_hasClassIgnoreCase(container, 'itembox')) {
    String? titleFallback;
    for (final a in container.querySelectorAll('a[href]')) {
      if (_extractComicAid(a.attributes['href'] ?? '') == null) continue;
      final attr = _cleanLabel(a.attributes['title'] ?? '');
      final text = _cleanLabel(a.text);
      final label = attr.isNotEmpty
          ? attr
          : (text.isNotEmpty && text != '删除' && text != '刪除' ? text : '');
      if (label.isEmpty) continue;
      if (_hasAncestorClassWithin(a, container, 'subname')) return label;
      if (titleFallback == null &&
          _hasAncestorClassWithin(a, container, 'title')) {
        titleFallback = label;
      }
    }
    if (titleFallback != null) return titleFallback;
  }
  final titleAttr = _cleanLabel(primaryAnchor.attributes['title'] ?? '');
  if (titleAttr.isNotEmpty) {
    return titleAttr;
  }
  for (final a in container.querySelectorAll('a[href]')) {
    if (_extractComicAid(a.attributes['href'] ?? '') == null) {
      continue;
    }
    final attr = _cleanLabel(a.attributes['title'] ?? '');
    if (attr.isNotEmpty) {
      return attr;
    }
    final text = _cleanLabel(a.text);
    if (text.isNotEmpty && text != '删除' && text != '刪除') {
      return text;
    }
  }
  final imgAlt = _cleanLabel(
    container.querySelector('img')?.attributes['alt'] ?? '',
  );
  if (imgAlt.isNotEmpty) {
    return imgAlt;
  }
  return _cleanLabel(primaryAnchor.text);
}

String _resolveCoverUrl(String raw, Uri originUri, Uri? pageUri) {
  if (raw.isEmpty || raw.startsWith('data:') || raw.startsWith('#')) {
    return '';
  }
  if (raw.startsWith('//')) {
    return 'https:$raw';
  }
  if (raw.startsWith('/')) {
    return originUri.resolve(raw).toString();
  }
  final parsed = Uri.tryParse(raw);
  if (parsed == null) {
    return '';
  }
  if (parsed.scheme == 'https' || parsed.scheme == 'http') {
    return parsed.toString();
  }
  if (!parsed.hasScheme && parsed.host.isEmpty && pageUri != null) {
    final resolved = pageUri.resolveUri(parsed);
    if (resolved.scheme == 'https' && resolved.userInfo.isEmpty) {
      return resolved.toString();
    }
  }
  return '';
}

String _extractComicCover(
  dom.Element container,
  Uri originUri, {
  Uri? pageUri,
}) {
  final imgs = container.querySelectorAll(
    container.classes.contains('wn-fav-card') ? 'a.wn-fav-cover img' : 'img',
  );
  final orderedImgs =
      (_hasClassIgnoreCase(container, 'itembox') && imgs.length > 1)
      ? <dom.Element>[
          ...imgs.where(
            (img) => _hasAncestorClassWithin(img, container, 'itemimg'),
          ),
          ...imgs.where(
            (img) => !_hasAncestorClassWithin(img, container, 'itemimg'),
          ),
        ]
      : imgs;
  for (final img in orderedImgs) {
    for (final attr in const <String>['data-original', 'data-src', 'src']) {
      final raw = img.attributes[attr]?.trim() ?? '';
      final resolved = _resolveCoverUrl(raw, originUri, pageUri);
      if (resolved.isNotEmpty) {
        return resolved;
      }
    }
  }
  return '';
}

int _extractVerifiedDeleteFavId(
  dom.Element container, {
  required Uri pageUri,
  required Uri originUri,
}) {
  final ids = _extractVerifiedDeleteFavIds(
    container,
    pageUri: pageUri,
    originUri: originUri,
  );
  // Require a single unambiguous delete target within the card; multiple
  // distinct IDs indicate cross-card or malformed markup and must not guess.
  return ids.length == 1 ? ids.single : 0;
}

List<MapEntry<Uri, int>> _collectConfirmedFavoritePaginationUris({
  required dom.Document doc,
  required Uri baseUri,
  required Uri originUri,
  int? partitionId,
}) {
  final baseTemplate = _favoriteFolderTemplateKey(baseUri);
  final candidates = <MapEntry<Uri, int>>[];

  void tryAdd(String rawTarget) {
    if (rawTarget.isEmpty) {
      return;
    }
    final resolved = _tryResolveSameOrigin(baseUri, rawTarget, originUri);
    if (resolved == null ||
        resolved.userInfo.isNotEmpty ||
        !_isFavoriteNavigationUri(resolved) ||
        _favoriteFolderTemplateKey(resolved) != baseTemplate) {
      return;
    }
    if (partitionId != null &&
        partitionId > 0 &&
        !_hasFavoritePartitionIdentity(resolved, partitionId)) {
      return;
    }
    final pageNum = _extractPageNumberFromUri(resolved);
    if (pageNum != null && pageNum > 0) {
      candidates.add(MapEntry<Uri, int>(resolved, pageNum));
    }
  }

  for (final a in doc.querySelectorAll('a[href]')) {
    if (_isIgnoredPaginationAnchor(a)) {
      continue;
    }
    final onclick = a.attributes['onclick']?.trim() ?? '';
    if (onclick.isNotEmpty &&
        _onclickReferencesForeignUrl(onclick, baseUri, originUri)) {
      continue;
    }
    tryAdd(a.attributes['href']?.trim() ?? '');
  }

  for (final select in doc.querySelectorAll('select')) {
    if (_isIgnoredPaginationAnchor(select)) {
      continue;
    }
    final onchange = select.attributes['onchange']?.trim() ?? '';
    if (onchange.isNotEmpty &&
        _onclickReferencesForeignUrl(onchange, baseUri, originUri)) {
      continue;
    }
    for (final option in select.querySelectorAll('option[value]')) {
      if (_isInExcludedFavoriteRegion(option) &&
          !_isInsidePaginationContainer(option)) {
        continue;
      }
      final rawVal = option.attributes['value']?.trim() ?? '';
      if (rawVal.isEmpty || RegExp(r'^\d+$').hasMatch(rawVal)) {
        continue;
      }
      tryAdd(rawVal);
    }
  }

  return candidates;
}

int? _extractPageNumberFromUri(Uri uri) {
  final numbers = <int>{};
  for (final entry in uri.queryParametersAll.entries) {
    if (entry.key.toLowerCase() != 'page') {
      continue;
    }
    if (entry.value.isEmpty) {
      return null;
    }
    for (final raw in entry.value) {
      final parsed = int.tryParse(raw.trim());
      if (parsed == null || parsed <= 0) {
        return null;
      }
      numbers.add(parsed);
    }
  }
  for (final match in _pagePathSegmentPattern.allMatches(uri.path)) {
    final parsed = int.tryParse(match.group(1) ?? '');
    if (parsed == null || parsed <= 0) {
      return null;
    }
    numbers.add(parsed);
  }
  return numbers.length == 1 ? numbers.single : null;
}

int? _favoritePageNumberOrFirst(Uri uri) {
  final explicit = _extractPageNumberFromUri(uri);
  if (explicit != null) {
    return explicit;
  }
  return _hasExplicitFavoritePageParam(uri) ? null : 1;
}

final RegExp _zeroPartitionPathSegmentPattern = RegExp(
  r'-(?:favc_id|class_id|cate_id|favc|cid|class|cate|c)-0+(?=[-.]|$)',
  caseSensitive: false,
);

/// Folder route identity with any page segment/parameter stripped. Explicit
/// partition-0 markers (e.g. `-c-0`, `c=0`, `favc_id=0`) are normalized out
/// only when the entire URI represents the "all favorites" partition so
/// `/users-users_fav.html` matches its explicit partition-0 pagination links.
/// Links that differ in folder path, non-zero folder IDs, filters or other
/// query fields are never reused.
String _favoriteFolderTemplateKey(Uri uri) {
  final normalizeZeroPartition = _matchesExpectedFavoritePartition(uri, 0);
  var strippedPath = uri.path
      .replaceAll(_pagePathSegmentPattern, '')
      .toLowerCase();
  if (normalizeZeroPartition) {
    strippedPath = strippedPath.replaceAll(
      _zeroPartitionPathSegmentPattern,
      '',
    );
  }
  final params = <String>[];
  for (final entry in uri.queryParametersAll.entries) {
    final keyLower = entry.key.toLowerCase();
    if (keyLower == 'page') {
      continue;
    }
    if (normalizeZeroPartition &&
        _favoritePartitionQueryKeys.contains(keyLower)) {
      continue;
    }
    for (final value in entry.value) {
      params.add('$keyLower=${Uri.encodeQueryComponent(value)}');
    }
  }
  params.sort();
  return '$strippedPath?${params.join('&')}';
}

bool _isIgnoredPaginationAnchor(dom.Element anchor) {
  if (_isGridAction(anchor)) return true;
  return _isInExcludedFavoriteRegion(anchor) &&
      !_isInsidePaginationContainer(anchor);
}

bool _isConfirmedFavoritePageResponse(
  Uri uri, {
  required Uri baseUri,
  required Uri originUri,
  required int expectedPage,
  int? partitionId,
}) {
  if (!_isSameHttpsOrigin(originUri, uri) || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (!_isFavoriteNavigationUri(uri)) {
    return false;
  }
  if (_favoriteFolderTemplateKey(uri) != _favoriteFolderTemplateKey(baseUri)) {
    return false;
  }
  if (partitionId != null &&
      partitionId > 0 &&
      !_hasFavoritePartitionIdentity(uri, partitionId)) {
    return false;
  }
  return _favoritePageNumberOrFirst(uri) == expectedPage;
}

Uri? _replaceFavoritePageNumber(Uri uri, int targetPage) {
  var replaced = false;
  var newPath = uri.path;
  if (_pagePathSegmentPattern.hasMatch(newPath)) {
    newPath = newPath.replaceAllMapped(_pagePathSegmentPattern, (match) {
      replaced = true;
      final whole = match.group(0) ?? '';
      final digits = RegExp(r'\d+$').firstMatch(whole);
      if (digits == null) {
        return whole;
      }
      return '${whole.substring(0, digits.start)}$targetPage';
    });
  }
  var newQuery = uri.query;
  if (uri.query.isNotEmpty) {
    final segments = uri.query.split('&');
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final eq = segment.indexOf('=');
      final rawKey = eq >= 0 ? segment.substring(0, eq) : segment;
      String decodedKey;
      try {
        decodedKey = Uri.decodeQueryComponent(rawKey);
      } catch (_) {
        decodedKey = rawKey;
      }
      if (decodedKey.toLowerCase() == 'page') {
        segments[i] = eq >= 0 ? '$rawKey=$targetPage' : '$rawKey=$targetPage';
        replaced = true;
      }
    }
    newQuery = segments.join('&');
  }
  if (!replaced) {
    return null;
  }
  return uri.replace(path: newPath, query: newQuery.isEmpty ? null : newQuery);
}

_FavoritePaginationSnapshot _collectFavoritePaginationSnapshot({
  required dom.Document doc,
  required Uri baseUri,
  required Uri originUri,
}) {
  final entries =
      _collectConfirmedFavoritePaginationUris(
            doc: doc,
            baseUri: baseUri,
            originUri: originUri,
          )
          .map(
            (entry) => _FavoritePaginationEntry(
              uri: entry.key,
              pageNumber: entry.value,
            ),
          )
          .toList(growable: false);
  return _FavoritePaginationSnapshot(
    baseUri: baseUri,
    entries: List<_FavoritePaginationEntry>.unmodifiable(entries),
  );
}

Uri? _resolveConfirmedPaginationUriFromSnapshot({
  required _FavoritePaginationSnapshot snapshot,
  required int targetPage,
  int? partitionId,
}) {
  final baseUri = snapshot.baseUri;
  final baseTemplate = _favoriteFolderTemplateKey(baseUri);
  final exactMatches = <String, Uri>{};
  final samples = <String, Uri>{};
  for (final entry in snapshot.entries) {
    final resolved = entry.uri;
    if (partitionId != null &&
        partitionId > 0 &&
        !_hasFavoritePartitionIdentity(resolved, partitionId)) {
      continue;
    }
    final pageNum = entry.pageNumber;
    final key = resolved.toString();
    if (pageNum == targetPage) {
      exactMatches[key] = resolved;
    } else {
      samples[key] = resolved;
    }
  }

  if (exactMatches.length == 1) {
    return exactMatches.values.single;
  }
  if (exactMatches.length > 1) {
    throw AccountException.invalidResponse('收藏夹第 $targetPage 页分页链接存在歧义，已拒绝请求');
  }
  if (samples.isEmpty) {
    return null;
  }

  final synthesized = <String, Uri>{};
  for (final sample in samples.values) {
    final candidate = _replaceFavoritePageNumber(sample, targetPage);
    if (candidate == null ||
        !_isFavoriteNavigationUri(candidate) ||
        _favoriteFolderTemplateKey(candidate) != baseTemplate) {
      continue;
    }
    if (partitionId != null &&
        partitionId > 0 &&
        !_hasFavoritePartitionIdentity(candidate, partitionId)) {
      continue;
    }
    if (_favoritePageNumberOrFirst(candidate) != targetPage) {
      continue;
    }
    synthesized[candidate.toString()] = candidate;
  }
  if (synthesized.length == 1) {
    return synthesized.values.single;
  }
  if (synthesized.length > 1) {
    throw AccountException.invalidResponse('收藏夹第 $targetPage 页分页模板存在歧义，已拒绝请求');
  }
  return null;
}

_ParsedForm? _parseFormElement({
  required dom.Element formEl,
  required Uri pageUri,
  required Uri originUri,
  bool throwOnCrossOriginAction = false,
}) {
  final rawAction = formEl.attributes['action']?.trim() ?? '';
  Uri? actionUri;
  if (rawAction.isEmpty) {
    actionUri = pageUri.removeFragment();
  } else {
    actionUri = _tryResolveSameOrigin(pageUri, rawAction, originUri);
    if (actionUri == null && throwOnCrossOriginAction) {
      final parsedRaw = Uri.tryParse(rawAction);
      if (parsedRaw != null &&
          (parsedRaw.hasScheme || rawAction.startsWith('//'))) {
        throw AccountException.crossOriginBlocked(
          'Blocked cross-origin or non-HTTPS form action',
        );
      }
    }
  }
  if (actionUri == null) {
    return null;
  }

  final rawMethod = (formEl.attributes['method'] ?? 'GET').trim().toUpperCase();
  final method = rawMethod == 'POST' ? 'POST' : 'GET';

  final hiddenFields = <String, String>{};
  final visibleInputs = <_FormFieldInfo>[];
  final selects = <_FormSelectInfo>[];

  for (final input in formEl.querySelectorAll('input')) {
    final name = input.attributes['name']?.trim() ?? '';
    final type = (input.attributes['type'] ?? 'text').trim().toLowerCase();
    final value = input.attributes['value'] ?? '';
    if (name.isEmpty) {
      continue;
    }
    if (type == 'hidden') {
      hiddenFields[name] = value;
    } else if (type == 'submit' || type == 'button' || type == 'reset') {
      // Ignore unnamed/button controls unless needed.
    } else {
      visibleInputs.add(_FormFieldInfo(name: name, type: type, value: value));
    }
  }

  for (final select in formEl.querySelectorAll('select')) {
    final name = select.attributes['name']?.trim() ?? '';
    if (name.isEmpty) {
      continue;
    }
    final options = <MapEntry<String, String>>[];
    String? selectedValue;
    for (final option in select.querySelectorAll('option')) {
      final val = option.attributes['value']?.trim() ?? '';
      final text = _cleanLabel(option.text);
      options.add(MapEntry<String, String>(val, text));
      if (option.attributes.containsKey('selected')) {
        selectedValue = val;
      }
    }
    selects.add(
      _FormSelectInfo(
        name: name,
        options: options,
        selectedValue: selectedValue,
      ),
    );
  }

  final submitText = formEl
      .querySelectorAll('button, input[type="submit"]')
      .map((e) => '${e.text} ${e.attributes['value'] ?? ''}')
      .join(' ');
  final contextText = _cleanLabel('${formEl.text} $submitText');

  return _ParsedForm(
    actionUri: actionUri,
    method: method,
    hiddenFields: hiddenFields,
    visibleInputs: visibleInputs,
    selects: selects,
    contextText: contextText,
  );
}

bool _isSearchOrAuthForm(_ParsedForm form) {
  final actionLower = form.actionUri.path.toLowerCase();
  if (actionLower.contains('search') ||
      actionLower.contains('login') ||
      actionLower.contains('reg')) {
    return true;
  }
  for (final input in form.visibleInputs) {
    final n = input.name.toLowerCase();
    if (input.type == 'password' ||
        n == 'q' ||
        n == 's' ||
        n == 'keyword' ||
        n == 'word') {
      return true;
    }
  }
  return false;
}

class _SaveFavoriteFormLookup {
  final _ParsedForm? form;
  final bool hasUnconfirmedForm;

  const _SaveFavoriteFormLookup({
    required this.form,
    required this.hasUnconfirmedForm,
  });
}

_SaveFavoriteFormLookup _findSaveFavoriteForm({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int comicId,
}) {
  final expectedPath = verifiedSaveFavPath(comicId).toLowerCase();
  var hasUnconfirmedForm = false;
  for (final formEl in doc.querySelectorAll('form')) {
    final parsed = _parseFormElement(
      formEl: formEl,
      pageUri: pageUri,
      originUri: originUri,
      throwOnCrossOriginAction: true,
    );
    if (parsed == null) {
      hasUnconfirmedForm = true;
      continue;
    }
    if (_isSearchOrAuthForm(parsed)) {
      continue;
    }
    if (parsed.actionUri.path.toLowerCase() != expectedPath ||
        parsed.method != 'POST') {
      hasUnconfirmedForm = true;
      continue;
    }
    return _SaveFavoriteFormLookup(form: parsed, hasUnconfirmedForm: false);
  }
  return _SaveFavoriteFormLookup(
    form: null,
    hasUnconfirmedForm: hasUnconfirmedForm,
  );
}

const Set<String> _exactPartitionHiddenFieldNames = <String>{
  'favc_id',
  'favc',
  'cid',
  'c',
  'class_id',
  'cate_id',
};

const Set<String> _partitionFieldNames = <String>{
  'favc_id',
  'favc',
  'cid',
  'c',
  'class_id',
  'cate_id',
  'fav_cid',
  'fav_class',
  'fav_cate',
  'fav_class_id',
  'fav_cate_id',
  'favclass_id',
};

bool _isExactPartitionHiddenFieldName(String name) =>
    _exactPartitionHiddenFieldNames.contains(name.trim().toLowerCase());

bool _isPartitionFieldName(String name) =>
    _partitionFieldNames.contains(name.trim().toLowerCase());

void _assertNoConflictingHiddenPartition(
  Map<String, String> hiddenFields, {
  required String selectedFieldName,
  required int targetPartitionId,
}) {
  final selectedLower = selectedFieldName.trim().toLowerCase();
  final targetVal = '$targetPartitionId';
  for (final entry in hiddenFields.entries) {
    final keyLower = entry.key.trim().toLowerCase();
    if (keyLower == selectedLower ||
        !_exactPartitionHiddenFieldNames.contains(keyLower)) {
      continue;
    }
    final rawVal = entry.value.trim();
    if (rawVal.isNotEmpty && rawVal != targetVal) {
      throw AccountException.invalidResponse(
        '收藏表单存在冲突的隐藏分类字段(${entry.key}=$rawVal)，已中止提交',
      );
    }
  }
}

_FormSelectInfo? _pickPartitionSelect(List<_FormSelectInfo> selects) {
  final candidates = selects
      .where((s) => _isPartitionFieldName(s.name))
      .toList(growable: false);
  for (final s in candidates) {
    if (s.name.toLowerCase() == 'favc_id') {
      return s;
    }
  }
  return candidates.isEmpty ? null : candidates.first;
}

class _DeleteFavFormLookup {
  final _ParsedForm? form;
  final bool hasUnconfirmedForm;

  const _DeleteFavFormLookup({
    required this.form,
    required this.hasUnconfirmedForm,
  });
}

_DeleteFavFormLookup _findDeleteFavConfirmForm({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int favouriteId,
}) {
  var hasUnconfirmedForm = false;
  for (final formEl in doc.querySelectorAll('form')) {
    final parsed = _parseFormElement(
      formEl: formEl,
      pageUri: pageUri,
      originUri: originUri,
      throwOnCrossOriginAction: true,
    );
    if (parsed == null) {
      hasUnconfirmedForm = true;
      continue;
    }
    if (_isSearchOrAuthForm(parsed)) {
      continue;
    }
    final pathLower = parsed.actionUri.path.toLowerCase();
    final isQueryDelete =
        parsed.actionUri.queryParameters['ctl']?.trim().toLowerCase() ==
            'users' &&
        parsed.actionUri.queryParameters['act']?.trim().toLowerCase() ==
            'fav_del';
    if (!pathLower.contains('fav_del') && !isQueryDelete) {
      continue;
    }

    final uriTargetId = _extractVerifiedDeleteFavIdFromUri(parsed.actionUri);
    var hiddenConflict = false;
    var hiddenMatchedTarget = false;
    for (final entry in parsed.hiddenFields.entries) {
      final keyLower = entry.key.trim().toLowerCase();
      if (keyLower == 'aid' || keyLower == 'id') {
        final parsedId = int.tryParse(entry.value.trim());
        if (parsedId == null || parsedId != favouriteId) {
          hiddenConflict = true;
          break;
        }
        if (keyLower == 'aid') {
          hiddenMatchedTarget = true;
        }
      }
    }
    if (hiddenConflict) {
      hasUnconfirmedForm = true;
      continue;
    }

    if (uriTargetId == favouriteId) {
      return _DeleteFavFormLookup(form: parsed, hasUnconfirmedForm: false);
    }
    final hasAnyActionAid =
        RegExp(r'-aid-\d+', caseSensitive: false).hasMatch(pathLower) ||
        parsed.actionUri.queryParameters.keys.any(
          (k) => k.toLowerCase() == 'aid',
        );
    if (uriTargetId == null && !hasAnyActionAid && hiddenMatchedTarget) {
      return _DeleteFavFormLookup(form: parsed, hasUnconfirmedForm: false);
    }
    hasUnconfirmedForm = true;
  }
  return _DeleteFavFormLookup(
    form: null,
    hasUnconfirmedForm: hasUnconfirmedForm,
  );
}

_NamedFormMatch? _findCreatePartitionForm({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
}) {
  for (final formEl in doc.querySelectorAll('form')) {
    final parsed = _parseFormElement(
      formEl: formEl,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (parsed == null || _isSearchOrAuthForm(parsed)) {
      continue;
    }
    final actionLower = parsed.actionUri.path.toLowerCase();
    if (actionLower.contains('del') ||
        actionLower.contains('remove') ||
        actionLower.contains('rename') ||
        actionLower.contains('edit') ||
        actionLower.contains('save_fav')) {
      continue;
    }
    final textInputs = parsed.visibleInputs
        .where((f) => f.type == 'text' || f.type == '')
        .toList();
    if (textInputs.isEmpty) {
      continue;
    }
    final ctx = '$actionLower ${parsed.contextText.toLowerCase()}';
    final looksCreate =
        ctx.contains('add') ||
        ctx.contains('create') ||
        ctx.contains('new') ||
        ctx.contains('新建') ||
        ctx.contains('添加') ||
        ctx.contains('新增') ||
        ctx.contains('创建') ||
        ctx.contains('建立');
    if (!looksCreate) {
      continue;
    }
    final nameField = _pickNameInput(textInputs);
    return _NamedFormMatch(form: parsed, nameField: nameField);
  }
  return null;
}

_NamedFormMatch? _findRenamePartitionForm({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int partitionId,
  bool allowSingleEditFormOnDedicatedPage = false,
}) {
  for (final formEl in doc.querySelectorAll('form')) {
    final parsed = _parseFormElement(
      formEl: formEl,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (parsed == null || _isSearchOrAuthForm(parsed)) {
      continue;
    }
    final actionLower = parsed.actionUri.path.toLowerCase();
    if (actionLower.contains('del') ||
        actionLower.contains('remove') ||
        actionLower.contains('save_fav')) {
      continue;
    }
    final textInputs = parsed.visibleInputs
        .where((f) => f.type == 'text' || f.type == '')
        .toList();
    if (textInputs.isEmpty) {
      continue;
    }
    final boundToId = _formReferencesPartitionId(parsed, partitionId);
    final ctx = '$actionLower ${parsed.contextText.toLowerCase()}';
    final looksRename =
        ctx.contains('rename') ||
        ctx.contains('edit') ||
        ctx.contains('mod') ||
        ctx.contains('update') ||
        ctx.contains('修改') ||
        ctx.contains('重命名') ||
        ctx.contains('编辑') ||
        ctx.contains('編輯') ||
        ctx.contains('改名');
    if ((boundToId && looksRename) ||
        (allowSingleEditFormOnDedicatedPage && (boundToId || looksRename))) {
      return _NamedFormMatch(
        form: parsed,
        nameField: _pickNameInput(textInputs),
      );
    }
  }
  return null;
}

_ParsedForm? _findDeletePartitionForm({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int partitionId,
}) {
  for (final formEl in doc.querySelectorAll('form')) {
    final parsed = _parseFormElement(
      formEl: formEl,
      pageUri: pageUri,
      originUri: originUri,
    );
    if (parsed == null || _isSearchOrAuthForm(parsed)) {
      continue;
    }
    final actionLower = parsed.actionUri.path.toLowerCase();
    if (actionLower.contains('fav_del-aid-') ||
        actionLower.contains('save_fav')) {
      continue;
    }
    if (!_formReferencesPartitionId(parsed, partitionId)) {
      continue;
    }
    final ctx = '$actionLower ${parsed.contextText.toLowerCase()}';
    if (ctx.contains('del') ||
        ctx.contains('remove') ||
        ctx.contains('删除') ||
        ctx.contains('刪除')) {
      return parsed;
    }
  }
  return null;
}

Uri? _findPartitionActionLink({
  required dom.Document doc,
  required Uri pageUri,
  required Uri originUri,
  required int partitionId,
  required bool isDelete,
}) {
  final idStr = '$partitionId';
  for (final a in doc.querySelectorAll('a[href]')) {
    final href = a.attributes['href']?.trim() ?? '';
    final resolved = _tryResolveSameOrigin(pageUri, href, originUri);
    if (resolved == null) {
      continue;
    }
    final pathLower = resolved.path.toLowerCase();
    if (pathLower.contains('fav_del-aid-') ||
        pathLower.contains('save_fav') ||
        pathLower.contains('photos-') ||
        pathLower.contains('login') ||
        pathLower.contains('logout')) {
      continue;
    }
    if (!_uriReferencesPartitionId(resolved, idStr)) {
      continue;
    }
    final label = _cleanLabel(a.text).toLowerCase();
    final combined = '$pathLower ${resolved.query.toLowerCase()} $label';
    if (isDelete) {
      if (combined.contains('del') ||
          combined.contains('remove') ||
          combined.contains('删除') ||
          combined.contains('刪除')) {
        return resolved;
      }
    } else {
      if (combined.contains('edit') ||
          combined.contains('rename') ||
          combined.contains('mod') ||
          combined.contains('修改') ||
          combined.contains('编辑') ||
          combined.contains('編輯') ||
          combined.contains('重命名')) {
        return resolved;
      }
    }
  }
  return null;
}

bool _formReferencesPartitionId(_ParsedForm form, int partitionId) {
  final idStr = '$partitionId';
  if (_uriReferencesPartitionId(form.actionUri, idStr)) {
    return true;
  }
  for (final entry in form.hiddenFields.entries) {
    final keyLower = entry.key.toLowerCase();
    if (entry.value.trim() == idStr &&
        (keyLower == 'id' ||
            keyLower == 'c' ||
            keyLower == 'cid' ||
            keyLower.contains('favc') ||
            keyLower.contains('class') ||
            keyLower.contains('cate'))) {
      return true;
    }
  }
  return false;
}

bool _uriReferencesPartitionId(Uri uri, String idStr) {
  for (final entry in uri.queryParameters.entries) {
    final k = entry.key.toLowerCase();
    if (entry.value == idStr &&
        (k == 'id' ||
            k == 'c' ||
            k == 'cid' ||
            k.contains('favc') ||
            k.contains('class') ||
            k.contains('cate'))) {
      return true;
    }
  }
  return RegExp(
    r'-(?:favc_id|class_id|cate_id|id|favc|cid|class|cate|c)-' +
        RegExp.escape(idStr) +
        r'(?:[-.]|$)',
    caseSensitive: false,
  ).hasMatch(uri.path);
}

String _pickNameInput(List<_FormFieldInfo> textInputs) {
  for (final input in textInputs) {
    final lower = input.name.toLowerCase();
    if (lower.contains('name') ||
        lower.contains('title') ||
        lower.contains('class') ||
        lower.contains('fav')) {
      return input.name;
    }
  }
  return textInputs.first.name;
}

_JsonStatus _tryCheckJsonResponse(String body) {
  final trimmed = body.trim();
  if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) {
    return _JsonStatus.notJson;
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      return _JsonStatus.notJson;
    }

    final loginFlag = decoded['login'];
    if (loginFlag == true ||
        loginFlag == 1 ||
        '$loginFlag'.trim() == '1' ||
        '$loginFlag'.trim().toLowerCase() == 'true') {
      return _JsonStatus.noLogin;
    }

    final rawHtml = '${decoded['html'] ?? ''}';
    final htmlPlain = rawHtml.isEmpty
        ? ''
        : _collectSeparatedText(html_parser.parse(rawHtml).body);
    final combinedText = <String>[
      '${decoded['msg'] ?? ''}',
      '${decoded['message'] ?? ''}',
      '${decoded['error'] ?? ''}',
      '${decoded['err'] ?? ''}',
      rawHtml,
      htmlPlain,
    ].join(' ');
    final combinedUpper = combinedText.toUpperCase();
    if (_containsJsonUnauthPhrase(combinedText) ||
        combinedUpper.contains('NO_LOGIN') ||
        combinedUpper.contains('UNAUTHORIZED')) {
      return _JsonStatus.noLogin;
    }

    bool? explicitResult;
    if (decoded.containsKey('ret')) {
      explicitResult = _parseJsonExplicitFlag(decoded['ret']);
    } else if (decoded.containsKey('ok')) {
      explicitResult = _parseJsonExplicitFlag(decoded['ok']);
    } else if (decoded.containsKey('success')) {
      explicitResult = _parseJsonExplicitFlag(decoded['success']);
    } else if (decoded.containsKey('status')) {
      explicitResult = _parseJsonExplicitFlag(decoded['status']);
    } else if (decoded.containsKey('code')) {
      final code = decoded['code'];
      if (code is num) {
        if (code == 401) {
          return _JsonStatus.noLogin;
        }
        explicitResult = code == 0 || code == 200;
      } else if (code is String) {
        final parsed = int.tryParse(code.trim());
        if (parsed == 401) {
          return _JsonStatus.noLogin;
        }
        if (parsed != null) {
          explicitResult = parsed == 0 || parsed == 200;
        }
      }
    }

    if (explicitResult == false) {
      if (combinedText.contains('登录') ||
          combinedText.contains('登入') ||
          combinedText.contains('登錄')) {
        return _JsonStatus.noLogin;
      }
      return _JsonStatus.failure;
    }
    if (explicitResult == true) {
      return _JsonStatus.success;
    }

    // Never blindly assume an unrecognized JSON object represents either
    // success or safe non-mutating failure.
    return _JsonStatus.ambiguous;
  } catch (_) {
    return _JsonStatus.notJson;
  }
}

bool? _parseJsonExplicitFlag(Object? raw) {
  if (raw is bool) {
    return raw;
  }
  if (raw is num) {
    return raw > 0;
  }
  if (raw is String) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'true' ||
        normalized == '1' ||
        normalized == 'ok' ||
        normalized == 'success') {
      return true;
    }
    if (normalized == 'false' ||
        normalized == '0' ||
        normalized == 'fail' ||
        normalized == 'failed' ||
        normalized == 'error' ||
        normalized == 'no') {
      return false;
    }
  }
  return null;
}

bool _jsonConfirmsFavoriteSave(String body, {required int partitionId}) {
  final trimmed = body.trim();
  if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) {
    return false;
  }
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return false;
  }
  if (decoded is! Map<String, dynamic>) {
    return false;
  }

  final rawHtml = '${decoded['html'] ?? ''}';
  final htmlPlain = rawHtml.isEmpty
      ? ''
      : _collectSeparatedText(html_parser.parse(rawHtml).body);
  final combinedText = <String>[
    '${decoded['msg'] ?? ''}',
    '${decoded['message'] ?? ''}',
    rawHtml,
    htmlPlain,
  ].join(' ');
  if (_looksLikeMutationFailure(
    html_parser.parse(combinedText),
    combinedText,
  )) {
    return false;
  }

  var sawPartition = false;
  for (final entry in decoded.entries) {
    if (!_isExactPartitionHiddenFieldName(entry.key)) {
      continue;
    }
    final raw = entry.value;
    int? parsed;
    if (raw is int) {
      parsed = raw;
    } else if (raw is num && raw == raw.roundToDouble()) {
      parsed = raw.toInt();
    } else if (raw is String) {
      parsed = int.tryParse(raw.trim());
    }
    if (parsed == null || parsed != partitionId) {
      return false;
    }
    sawPartition = true;
  }

  const saveSuccessPhrases = <String>[
    '收藏成功',
    '已收藏',
    '已加入書架',
    '已加入书架',
    '加入收藏成功',
    '加入書架成功',
    '加入书架成功',
  ];
  for (final phrase in saveSuccessPhrases) {
    if (combinedText.contains(phrase)) {
      return true;
    }
  }
  return sawPartition;
}

bool _jsonIndicatesAlreadySavedOrDuplicate(String body) {
  final trimmed = body.trim();
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      return false;
    }
    final rawHtml = '${decoded['html'] ?? ''}';
    final htmlPlain = rawHtml.isEmpty
        ? ''
        : _collectSeparatedText(html_parser.parse(rawHtml).body);
    final combined = <String>[
      '${decoded['msg'] ?? ''}',
      '${decoded['message'] ?? ''}',
      '${decoded['error'] ?? ''}',
      '${decoded['err'] ?? ''}',
      htmlPlain,
    ].join(' ');
    const duplicatePhrases = <String>[
      '收藏成功',
      '已收藏',
      '已加入書架',
      '已加入书架',
      '加入收藏成功',
      '加入書架成功',
      '加入书架成功',
      '请勿重复',
      '請勿重複',
    ];
    for (final phrase in duplicatePhrases) {
      if (combined.contains(phrase)) {
        return true;
      }
    }
  } catch (_) {}
  return false;
}

bool _containsJsonUnauthPhrase(String text) {
  const phrases = <String>[
    '请先登录',
    '請先登入',
    '請先登錄',
    '需要登录',
    '需要登入',
    '需要登錄',
    '尚未登录',
    '尚未登入',
    '尚未登錄',
    '您还未登录',
    '您還未登入',
    '您還未登錄',
    '未登录',
    '未登入',
    '未登錄',
    '您没有权限',
    '您沒有權限',
    '点击这里登录',
    '點擊這裡登錄',
    '點擊這裡登入',
  ];
  for (final phrase in phrases) {
    if (text.contains(phrase)) {
      return true;
    }
  }
  return false;
}

String _extractVisibleMutationText(dom.Document doc, String rawBody) {
  final visible = _cleanLabel(_collectSeparatedText(doc.body));
  if (visible.isNotEmpty) {
    return visible;
  }
  // Support compact alert-only script responses (e.g. `<script>alert('刪除收藏成功')</script>`)
  // without matching arbitrary inline JS config strings like `favDelOk: '刪除收藏成功'`.
  final alertPattern = RegExp(
    r'''\balert\s*\(\s*["']([^"']+)["']\s*\)''',
    caseSensitive: false,
  );
  final alerts = <String>[];
  for (final script in doc.querySelectorAll('script')) {
    if (script.attributes.containsKey('src')) {
      continue;
    }
    for (final match in alertPattern.allMatches(script.text)) {
      final msg = match.group(1)?.trim() ?? '';
      if (msg.isNotEmpty) {
        alerts.add(msg);
      }
    }
  }
  if (alerts.isNotEmpty) {
    return alerts.join(' ');
  }
  if (!rawBody.contains('<') && !rawBody.contains('>')) {
    return _cleanLabel(rawBody);
  }
  return '';
}

bool _hasAlertMutationSignal(dom.Document doc, {required _MutationMode mode}) {
  final alertPattern = RegExp(
    r'''\balert\s*\(\s*["']([^"']+)["']\s*\)''',
    caseSensitive: false,
  );
  final alerts = <String>[];
  for (final script in doc.querySelectorAll('script')) {
    if (script.attributes.containsKey('src')) {
      continue;
    }
    for (final match in alertPattern.allMatches(script.text)) {
      final msg = match.group(1)?.trim() ?? '';
      if (msg.isNotEmpty) {
        alerts.add(msg);
      }
    }
  }
  if (alerts.isEmpty) {
    return false;
  }
  final joined = alerts.join(' ');
  return _looksLikeMutationSuccess(joined, mode: mode);
}

bool _looksLikeSelectFavoriteFolderPrompt(dom.Document doc, String body) {
  final text = _extractVisibleMutationText(doc, body);
  if (text.isEmpty) {
    return false;
  }
  const prompts = <String>[
    '請選擇書架',
    '请选择书架',
    '請選擇一個書架',
    '请选择一个书架',
    '未選擇書架',
    '未选择书架',
    '必須選一個',
    '必须选一个',
    '選擇書架',
    '选择书架',
    '請選擇收藏',
    '请选择收藏',
    '選擇收藏',
    '选择收藏',
    '請選擇分類',
    '请选择分类',
    '選擇分類',
    '选择分类',
    '請選擇分組',
    '请选择分组',
    '選擇分組',
    '选择分组',
  ];
  for (final prompt in prompts) {
    if (text.contains(prompt)) {
      return true;
    }
  }
  return false;
}

bool _looksLikeMutationSuccess(
  String body, {
  dom.Document? doc,
  _MutationMode mode = _MutationMode.partitionWrite,
}) {
  final parsedDoc = doc ?? html_parser.parse(body);
  final text = _extractVisibleMutationText(parsedDoc, body);
  if (text.isEmpty) {
    return false;
  }
  const commonSuccess = <String>['操作成功'];
  const saveSuccess = <String>[
    '收藏成功',
    '已收藏',
    '已加入書架',
    '已加入书架',
    '加入收藏成功',
    '加入書架成功',
    '加入书架成功',
  ];
  const deleteSuccess = <String>[
    '刪除收藏成功',
    '删除收藏成功',
    '刪除成功',
    '删除成功',
    '已取消收藏',
    '取消收藏成功',
    '移除成功',
  ];
  const partitionSuccess = <String>[
    '创建成功',
    '創建成功',
    '新建成功',
    '添加成功',
    '修改成功',
    '保存成功',
    '更新成功',
    '重命名成功',
    '刪除成功',
    '删除成功',
    '刪除收藏成功',
    '删除收藏成功',
  ];

  final candidates = <String>[
    ...commonSuccess,
    if (mode == _MutationMode.favoriteSave) ...saveSuccess,
    if (mode == _MutationMode.favoriteDelete) ...deleteSuccess,
    if (mode == _MutationMode.partitionWrite) ...partitionSuccess,
  ];
  for (final phrase in candidates) {
    if (text.contains(phrase)) {
      return true;
    }
  }
  return false;
}

bool _looksLikeMutationFailure(dom.Document doc, String body) {
  if (doc.querySelector('.failed') != null &&
      doc.querySelector('.success') == null) {
    return true;
  }
  final text = _extractVisibleMutationText(doc, body);
  if (text.isEmpty) {
    return false;
  }
  const failurePhrases = <String>[
    '收藏失败',
    '收藏失敗',
    '删除失败',
    '刪除失敗',
    '删除收藏失败',
    '刪除收藏失敗',
    '操作失败',
    '操作失敗',
    '创建失败',
    '創建失敗',
    '添加失败',
    '添加失敗',
    '修改失败',
    '修改失敗',
    '保存失败',
    '保存失敗',
    '更新失败',
    '更新失敗',
    '重命名失败',
    '重命名失敗',
    '参数错误',
    '參數錯誤',
    '记录不存在',
    '記錄不存在',
    '收藏不存在',
    '分类不存在',
    '分類不存在',
    '书架不存在',
    '書架不存在',
    '权限不足',
    '權限不足',
    '无权限',
    '無權限',
    '请勿重复',
    '請勿重複',
    '已达上限',
    '已達上限',
    '名称不能为空',
    '名稱不能為空',
  ];
  for (final phrase in failurePhrases) {
    if (text.contains(phrase)) {
      return true;
    }
  }
  return false;
}

String _mergeSameOriginSetCookies(
  String currentCookie,
  String setCookieHeader,
) {
  final merged = <String, String>{};
  for (final part in sanitizeCookieHeader(currentCookie).split(';')) {
    final trimmed = part.trim();
    final eq = trimmed.indexOf('=');
    if (eq > 0) {
      merged[trimmed.substring(0, eq).trim()] = trimmed
          .substring(eq + 1)
          .trim();
    }
  }

  // `package:http` folds multiple `Set-Cookie` headers with `, `.
  // Split conservatively on comma boundaries that precede a `name=` token
  // (ignoring commas inside `Expires=Wed, 21 Oct ...`).
  final rawEntries = setCookieHeader.split(
    RegExp(r",(?=\s*[!#$%&'*+\-.^_`|~0-9A-Za-z]+=)"),
  );
  for (final entry in rawEntries) {
    final firstSemi = entry.indexOf(';');
    final pair = (firstSemi >= 0 ? entry.substring(0, firstSemi) : entry)
        .trim();
    final eq = pair.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final name = pair.substring(0, eq).trim();
    final value = pair.substring(eq + 1).trim();
    if (!_validCookieNameRegExp.hasMatch(name) ||
        _containsControlChars(value)) {
      continue;
    }
    if (value.isEmpty || value.toLowerCase() == 'deleted') {
      merged.remove(name);
    } else {
      merged[name] = value;
    }
  }

  return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
}

String _collectSeparatedText(dom.Element? root) {
  if (root == null) {
    return '';
  }
  final buffer = StringBuffer();
  void visit(dom.Node node) {
    if (node is dom.Text) {
      final t = node.text;
      if (t.isNotEmpty) {
        buffer.write(t);
      }
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase();
      if (tag == 'script' || tag == 'style') {
        return;
      }
      if (buffer.isNotEmpty) {
        buffer.write('\n');
      }
      for (final child in node.nodes) {
        visit(child);
      }
      buffer.write('\n');
    }
  }

  visit(root);
  return buffer.toString();
}

String _cleanLabel(String raw) {
  return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}

bool _isPaginationOrGenericLabel(String label) {
  if (RegExp(r'^\d+$').hasMatch(label)) {
    return true;
  }
  const ignored = <String>{
    '全部',
    '上一页',
    '下一页',
    '上一頁',
    '下一頁',
    '首页',
    '首頁',
    '末页',
    '末頁',
    '«',
    '»',
    '<',
    '>',
    '...',
  };
  return ignored.contains(label);
}

// ---------------------------------------------------------------------------
// Default service facade matching `lib/basic/methods.dart` (`account.xxx`).
// ---------------------------------------------------------------------------

AccountService _service = AccountService();

/// Closes and discards any internally owned [http.Client] on the default
/// [AccountService] singleton so subsequent requests lazily create a fresh
/// client (for example after a DoH provider change).
///
/// Does not close an externally injected client.
void closeAccountHttpClient() {
  _service.closeHttpClient();
}

@visibleForTesting
void configureAccountServiceForTest(AccountService service) {
  if (!identical(_service, service)) {
    _service.closeHttpClient();
  }
  _service = service;
}

@visibleForTesting
void resetAccountServiceForTest() {
  _service.closeHttpClient();
  _service = AccountService();
}

Future<bool> hasSession({required String host}) {
  return _service.hasSession(host: host);
}

Future<void> clearSession({required String host}) {
  return _service.clearSession(host: host);
}

Future<void> setCookies({required String host, required String cookie}) {
  return _service.setCookies(host: host, cookie: cookie);
}

Future<LoginUser> loginUser({required String host}) {
  return _service.loginUser(host: host);
}

/// See [AccountService.verifiedSessionCheckpointScope].
String? verifiedSessionCheckpointScope({required String host}) =>
    _service.verifiedSessionCheckpointScope(host: host);

/// See [AccountService.activeAccountScope].
String? activeAccountScope() => _service.activeAccountScope;

/// See [AccountService.loadPersistedAccountScope].
Future<String?> loadPersistedAccountScope() =>
    _service.loadPersistedAccountScope();

/// See [AccountService.clearPersistedAccountScope].
Future<void> clearPersistedAccountScope() =>
    _service.clearPersistedAccountScope();

/// See [AccountService.currentSessionToken].
AccountSessionToken currentSessionToken({required String host}) {
  return _service.currentSessionToken(host: host);
}

/// See [AccountService.isCurrentSession].
bool isCurrentSession(AccountSessionToken token) {
  return _service.isCurrentSession(token);
}

Future<FetchComicResult> favoriteList({
  required String host,
  required int partitionId,
  required int page,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoriteList(
    host: host,
    partitionId: partitionId,
    page: page,
    expectedSession: expectedSession,
  );
}

/// See [AccountService.favoritePageReader].
Future<FetchComicResult> Function(int page) favoritePageReader({
  required String host,
  required int partitionId,
  bool verifySelectedFolder = false,
  AccountSessionToken? expectedSession,
  bool Function()? cancelled,
}) {
  return _service.favoritePageReader(
    host: host,
    partitionId: partitionId,
    verifySelectedFolder: verifySelectedFolder,
    expectedSession: expectedSession,
    cancelled: cancelled,
  );
}

/// Bounded, read-only verification of [page] (1-based) of a positive selected
/// folder. Each call reads one page bound to that folder; the underlying
/// request, session, and redirect handling are unchanged.
Future<FetchComicResult> favoriteFolderReadback({
  required String host,
  required int partitionId,
  int page = 1,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoriteList(
    host: host,
    partitionId: partitionId,
    page: page,
    verifySelectedFolder: true,
    expectedSession: expectedSession,
  );
}

/// Bounded, read-only single-work favorite status lookup using verified
/// authenticated slide `mReader.cfg` evidence (`true`/`false`/`null`).
Future<bool?> favoriteStatus({
  required String host,
  required int comicId,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoriteStatus(
    host: host,
    comicId: comicId,
    expectedSession: expectedSession,
  );
}

Future<void> deleteFavourite({
  required String host,
  required int favouriteId,
  AccountSessionToken? expectedSession,
}) {
  return _service.deleteFavourite(
    host: host,
    favouriteId: favouriteId,
    expectedSession: expectedSession,
  );
}

Future<void> deleteFavouriteRecord({
  required String host,
  required int favouriteRecordId,
  AccountSessionToken? expectedSession,
}) {
  return _service.deleteFavouriteRecord(
    host: host,
    favouriteRecordId: favouriteRecordId,
    expectedSession: expectedSession,
  );
}

Future<FavoritesPartitionResult> favoritesPartitions({
  required String host,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoritesPartitions(
    host: host,
    expectedSession: expectedSession,
  );
}

/// Detail picker: supplements the existing entries with numeric names backed
/// by verified first-page folder links, using the usual partition discovery GET.
Future<FavoritesPartitionResult> favoriteFoldersForSelection({
  required String host,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoritesPartitions(
    host: host,
    includeVerifiedNumericFolderNames: true,
    expectedSession: expectedSession,
  );
}

Future<void> createFavoritesPartition({
  required String host,
  required String name,
  AccountSessionToken? expectedSession,
}) {
  return _service.createFavoritesPartition(
    host: host,
    name: name,
    expectedSession: expectedSession,
  );
}

Future<void> renameFavoritesPartition({
  required String host,
  required int id,
  required String name,
  AccountSessionToken? expectedSession,
}) {
  return _service.renameFavoritesPartition(
    host: host,
    id: id,
    name: name,
    expectedSession: expectedSession,
  );
}

Future<void> deleteFavoritesPartition({
  required String host,
  required int id,
  AccountSessionToken? expectedSession,
}) {
  return _service.deleteFavoritesPartition(
    host: host,
    id: id,
    expectedSession: expectedSession,
  );
}

Future<void> favoriteComic({
  required String host,
  required int comicId,
  required int partitionId,
  AccountSessionToken? expectedSession,
}) {
  return _service.favoriteComic(
    host: host,
    comicId: comicId,
    partitionId: partitionId,
    expectedSession: expectedSession,
  );
}
