import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show HandshakeException, HttpException, InternetAddress, SocketException;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart' show createDohAwareHttpClient;
import 'package:wnacg/backend/account.dart'
    show
        AccountException,
        AccountSessionToken,
        SecureSessionStore,
        SessionStore,
        accountDefaultUserAgent,
        currentSessionToken,
        isCurrentSession,
        normalizeHttpsOrigin,
        sanitizeCookieHeader;

/// Supported site AI task kinds.
enum AiKind { translation, color }

/// Known state values reported by the site's AI endpoints.
const Set<String> knownAiStates = <String>{
  'none',
  'login',
  'unavailable',
  'queued',
  'running',
  'done',
  'failed',
  'maint',
  'pool',
};

/// Default overall timeout applied to a single AI API request (including
/// connection, same-origin redirects, and response body reading).
const Duration defaultAiTimeout = Duration(seconds: 15);

/// Maximum number of same-origin HTTPS redirects followed on GET requests.
const int defaultAiMaxRedirects = 3;

/// Maximum response payload size accepted for a single AI JSON response.
const int defaultAiMaxResponseBytes = 16 * 1024 * 1024; // 16 MiB

const Set<int> _redirectStatusCodes = <int>{301, 302, 303, 307, 308};

const Set<int> _jsonErrorPayloadStatuses = <int>{400, 401, 403, 429, 503};

final RegExp _webpResizeSuffixPattern = RegExp(
  r'\.w\d+\.webp$',
  caseSensitive: false,
);
final RegExp _dataSegmentPattern = RegExp(r'(?:^|/)data/');
final RegExp _leadingSlashesPattern = RegExp(r'^/+');
final RegExp _urlSchemeAuthorityPattern = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://');
final RegExp _asciiTabOrNewlinePattern = RegExp(r'[\t\r\n]+');
const String _upperHexDigits = '0123456789ABCDEF';

/// Callback used to emit sanitized operational logs without leaking cookies,
/// tokens, signed query strings, or raw response bodies.
typedef AiLogCallback = void Function(String message);

/// Error categories produced by [AiApi].
enum AiErrorKind {
  network,
  timeout,
  crossOriginBlocked,
  httpError,
  invalidResponse,
}

/// Exception thrown when an [AiApi] call fails at the transport, security, or
/// JSON protocol layer.
class AiApiException implements Exception {
  final AiErrorKind kind;
  final String message;
  final int? statusCode;

  const AiApiException(
    this.kind,
    this.message, {
    this.statusCode,
  });

  factory AiApiException.network(String detail) {
    return AiApiException(AiErrorKind.network, detail);
  }

  factory AiApiException.timeout(String detail) {
    return AiApiException(AiErrorKind.timeout, detail);
  }

  factory AiApiException.crossOriginBlocked(String detail) {
    return AiApiException(AiErrorKind.crossOriginBlocked, detail);
  }

  factory AiApiException.httpError(int statusCode, String detail) {
    return AiApiException(
      AiErrorKind.httpError,
      detail,
      statusCode: statusCode,
    );
  }

  factory AiApiException.invalidResponse(String detail) {
    return AiApiException(AiErrorKind.invalidResponse, detail);
  }

  @override
  String toString() {
    if (statusCode != null) {
      return 'AiApiException(${kind.name}, HTTP $statusCode): $message';
    }
    return 'AiApiException(${kind.name}): $message';
  }
}

/// Extracts the canonical page key used by the site's AI translation/color
/// payloads from an image [url] or result path.
///
/// Matches the browser `new URL(src, location.href).pathname` encoding
/// semantics used by the site:
/// 1. Extracts the pathname (dropping query signatures and fragments, and
///    resolving `.` / `..` dot segments).
/// 2. Percent-encodes bytes in the WHATWG URL path percent-encode set (such as
///    spaces as `%20` and non-ASCII UTF-8 bytes) while preserving literal `[`
///    and `]` and leaving existing percent-escapes (including `%2F`) untouched.
/// 3. Removes a trailing `.w<digits>.webp` resize suffix if present.
/// 4. Takes the substring starting at the `data/` path segment without any
///    leading slash.
String aiPageKey(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) {
    return '';
  }

  var raw = trimmed.replaceAll(_asciiTabOrNewlinePattern, '');
  if (raw.isEmpty) {
    return '';
  }

  final hashIndex = raw.indexOf('#');
  if (hashIndex >= 0) {
    raw = raw.substring(0, hashIndex);
  }
  final queryIndex = raw.indexOf('?');
  if (queryIndex >= 0) {
    raw = raw.substring(0, queryIndex);
  }

  final schemeMatch = _urlSchemeAuthorityPattern.firstMatch(raw);
  if (schemeMatch != null) {
    final pathStart = raw.indexOf('/', schemeMatch.end);
    raw = pathStart >= 0 ? raw.substring(pathStart) : '';
  } else if (raw.startsWith('//')) {
    final pathStart = raw.indexOf('/', 2);
    raw = pathStart >= 0 ? raw.substring(pathStart) : '';
  }

  if (raw.isEmpty) {
    return '';
  }

  var path = _normalizeDotSegments(raw);
  path = _encodeWhatwgPathname(path);
  path = path.replaceFirst(_webpResizeSuffixPattern, '');

  final dataMatch = _dataSegmentPattern.firstMatch(path);
  if (dataMatch != null) {
    final start = path.startsWith('/', dataMatch.start)
        ? dataMatch.start + 1
        : dataMatch.start;
    return path.substring(start);
  }

  return path.replaceFirst(_leadingSlashesPattern, '');
}

/// Pure-Dart client for the site's same-origin AI translation (`mtr_*`) and
/// AI colorization (`mcolor_*`) JSON endpoints.
///
/// Security and behavior guarantees:
/// - Validates [host] with [normalizeHttpsOrigin] and sends requests strictly
///   to that HTTPS origin.
/// - Reads session cookies strictly for [origin] via [SessionStore.readCookie]
///   (defaulting to [SecureSessionStore]) and never forwards cookies across
///   origins or over plaintext HTTP.
/// - Rejects all cross-origin and non-HTTPS redirects.
/// - Issues requests only on explicit method calls; never retries
///   automatically, never polls, never contributes automatically, and never
///   triggers code/VIP redemption endpoints.
class AiApi {
  /// Canonical normalized HTTPS origin (e.g. `https://www.wnacg.buzz`).
  final String origin;

  /// Target comic album ID.
  final int aid;

  late final Uri _originUri = Uri.parse(origin);
  final SessionStore _sessionStore;
  final http.Client? _injectedClient;
  final http.Client Function() _clientFactory;
  final Duration _timeout;
  final int _maxRedirects;
  final int _maxResponseBytes;
  final String _userAgent;
  final AiLogCallback? _logCallback;

  http.Client? _ownedClient;
  bool _closed = false;

  /// Creates an [AiApi] bound to [host] and comic [aid].
  ///
  /// Throws [AccountException] if [host] is not a valid HTTPS origin, and
  /// [ArgumentError] if [aid], [timeout], [maxRedirects], or
  /// [maxResponseBytes] are invalid.
  AiApi({
    required String host,
    required int aid,
    http.Client? client,
    http.Client Function()? clientFactory,
    SessionStore? sessionStore,
    Duration timeout = defaultAiTimeout,
    int maxRedirects = defaultAiMaxRedirects,
    int maxResponseBytes = defaultAiMaxResponseBytes,
    String userAgent = accountDefaultUserAgent,
    AiLogCallback? log,
  })  : origin = normalizeHttpsOrigin(host),
        aid = _validateAid(aid),
        _sessionStore = sessionStore ?? const SecureSessionStore(),
        _injectedClient = client,
        _clientFactory = clientFactory ?? createDohAwareHttpClient,
        _timeout = _validateTimeout(timeout),
        _maxRedirects = _validateMaxRedirects(maxRedirects),
        _maxResponseBytes = _validateMaxResponseBytes(maxResponseBytes),
        _userAgent = userAgent,
        _logCallback = log;

  /// Canonical HTTPS origin string.
  String get host => origin;

  /// Whether [close] has already been called.
  bool get isClosed => _closed;

  /// Queries the current status of the AI task (`mtr_status` / `mcolor_status`).
  ///
  /// Works both with and without a stored session cookie. Normalizes `ok`
  /// (`0`/`1` and `bool`) to `bool`, and maps guest login payloads such as
  /// `{"ok": 0, "login": 1, "err": "..."}` (without `state`) to
  /// `state: 'login'` while preserving `err`.
  Future<Map<String, dynamic>> status(AiKind kind) async {
    _ensureOpen();
    final act = kind == AiKind.translation ? 'mtr_status' : 'mcolor_status';
    return _sendJsonRequest(
      method: 'GET',
      act: act,
      queryParameters: <String, String>{
        'ctl': 'photos',
        'act': act,
        'aid': '$aid',
      },
      requireAuth: false,
    );
  }

  /// Explicitly requests generation of an AI task (`mtr_request` /
  /// `mcolor_request`).
  ///
  /// Requires a stored session cookie for [origin]. When no session is stored,
  /// or when [expectedSession] (or the active session for [origin]) becomes
  /// stale or belongs to another origin before the request is sent, returns
  /// `{'ok': false, 'state': 'login', 'err': 'NO_LOGIN'}` without issuing any
  /// network request.
  ///
  /// For [AiKind.translation], only form field `aid` is submitted (`pool: true`
  /// is rejected with [ArgumentError]).
  /// For [AiKind.color], form field `aid` is always submitted; `pool=1` is
  /// included only when [pool] is explicitly `true` (matching site
  /// `mcolor_request` crowdfunding submission after user confirmation); `style`
  /// is included when non-null (default `"default"`, matching site behavior
  /// when style is not locked) and omitted when explicitly `null` (matching
  /// site behavior when style is already locked on the server, including
  /// `state == 'pool'` and `failed` with `done_pages > 0`).
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
    AccountSessionToken? expectedSession,
  }) async {
    _ensureOpen();
    if (pool && kind != AiKind.color) {
      throw ArgumentError.value(
        pool,
        'pool',
        'pool contribution is only supported for AiKind.color',
      );
    }
    final act = kind == AiKind.translation ? 'mtr_request' : 'mcolor_request';
    final formFields = <String, String>{'aid': '$aid'};
    if (kind == AiKind.color) {
      if (pool) {
        formFields['pool'] = '1';
      }
      if (style != null) {
        if (_containsControlChars(style)) {
          throw ArgumentError.value(
            style,
            'style',
            'style must not contain control characters',
          );
        }
        final trimmedStyle = style.trim();
        formFields['style'] = trimmedStyle.isEmpty ? 'default' : trimmedStyle;
      }
    }

    return _sendJsonRequest(
      method: 'POST',
      act: act,
      queryParameters: <String, String>{
        'ctl': 'photos',
        'act': act,
      },
      formFields: formFields,
      requireAuth: true,
      expectedSession: expectedSession,
    );
  }

  /// Fetches the completed AI result payload (`mtr_result` / `mcolor_result`).
  ///
  /// Works both with and without a stored session cookie and returns the
  /// decoded site JSON preserving its original `pages` structure while
  /// applying the same `ok` / `login` -> `state: 'login'` normalization.
  Future<Map<String, dynamic>> result(AiKind kind) async {
    _ensureOpen();
    final act = kind == AiKind.translation ? 'mtr_result' : 'mcolor_result';
    return _sendJsonRequest(
      method: 'GET',
      act: act,
      queryParameters: <String, String>{
        'ctl': 'photos',
        'act': act,
        'aid': '$aid',
      },
      requireAuth: false,
    );
  }

  /// Closes any internally owned [http.Client] and marks this instance closed.
  ///
  /// Does not close an externally injected [client]. Safe to call repeatedly.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _ownedClient?.close();
    _ownedClient = null;
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('AiApi has been closed');
    }
  }

  http.Client _resolveClient() {
    final injected = _injectedClient;
    if (injected != null) {
      return injected;
    }
    return _ownedClient ??= _clientFactory();
  }

  Future<String?> _readSanitizedCookie({required String act}) async {
    try {
      final raw = await _sessionStore.readCookie(origin);
      if (raw == null || raw.trim().isEmpty) {
        return null;
      }
      final sanitized = sanitizeCookieHeader(raw);
      return sanitized.isEmpty ? null : sanitized;
    } on AccountException catch (e) {
      _log(
        'act=$act aid=$aid host=${_originUri.host} '
        'cookie_read_rejected=${e.kind.name}',
      );
      return null;
    } catch (e) {
      _log(
        'act=$act aid=$aid host=${_originUri.host} '
        'cookie_read_error=${e.runtimeType}',
      );
      return null;
    }
  }

  bool _isSessionTokenFresh(AccountSessionToken? token) {
    return token != null && token.origin == origin && isCurrentSession(token);
  }

  Map<String, dynamic> _sessionChangedLoginPayload({
    required String method,
    required String act,
  }) {
    _log(
      '$method act=$act aid=$aid host=${_originUri.host} '
      'auth=false blocked=session_changed',
    );
    return <String, dynamic>{
      'ok': false,
      'state': 'login',
      'err': 'NO_LOGIN',
    };
  }

  Future<Map<String, dynamic>> _sendJsonRequest({
    required String method,
    required String act,
    required Map<String, String> queryParameters,
    Map<String, String>? formFields,
    required bool requireAuth,
    AccountSessionToken? expectedSession,
  }) async {
    AccountSessionToken? pinnedSession;
    if (requireAuth) {
      pinnedSession = expectedSession ?? currentSessionToken(host: origin);
      if (!_isSessionTokenFresh(pinnedSession)) {
        return _sessionChangedLoginPayload(method: method, act: act);
      }
    }

    final cookie = await _readSanitizedCookie(act: act);
    if (requireAuth && !_isSessionTokenFresh(pinnedSession)) {
      return _sessionChangedLoginPayload(method: method, act: act);
    }
    if (requireAuth && cookie == null) {
      _log(
        '$method act=$act aid=$aid host=${_originUri.host} '
        'auth=false blocked=login_required',
      );
      return <String, dynamic>{
        'ok': false,
        'state': 'login',
        'err': 'NO_LOGIN',
      };
    }

    final initialUri = _originUri.replace(
      path: '/index.php',
      queryParameters: queryParameters,
    );
    if (!_isSameHttpsOrigin(_originUri, initialUri)) {
      throw AiApiException.crossOriginBlocked(
        'Resolved URI escaped the configured HTTPS origin',
      );
    }

    final client = _resolveClient();
    final deadline = DateTime.now().add(_timeout);
    var currentUri = initialUri;
    var currentReferer = '$origin/photos-slide-aid-$aid.html';
    final visited = <String>{currentUri.toString()};

    final poolSuffix =
        (formFields != null && formFields['pool'] == '1') ? ' pool=true' : '';
    _log(
      '$method act=$act aid=$aid host=${_originUri.host} '
      'auth=${cookie != null}$poolSuffix',
    );

    for (var hop = 0; ; hop++) {
      if (!_isSameHttpsOrigin(_originUri, currentUri)) {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'blocked=cross_origin',
        );
        throw AiApiException.crossOriginBlocked(
          'Refused to send request outside configured HTTPS origin',
        );
      }

      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=timeout',
        );
        throw AiApiException.timeout(
          'AI request timed out after ${_timeout.inMilliseconds}ms',
        );
      }

      final req = http.Request(method, currentUri)
        ..followRedirects = false
        ..maxRedirects = 0
        ..headers['User-Agent'] = _userAgent
        ..headers['Accept'] = 'application/json, text/javascript, */*; q=0.01'
        ..headers['X-Requested-With'] = 'XMLHttpRequest'
        ..headers['Referer'] = currentReferer;

      if (method == 'POST') {
        req.headers['Origin'] = origin;
        if (formFields != null) {
          req.bodyFields = formFields;
        }
      }
      if (cookie != null) {
        req.headers['Cookie'] = cookie;
      }

      if (requireAuth && !_isSessionTokenFresh(pinnedSession)) {
        return _sessionChangedLoginPayload(method: method, act: act);
      }

      http.StreamedResponse streamed;
      try {
        streamed = await client.send(req).timeout(remaining);
      } on TimeoutException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=timeout',
        );
        throw AiApiException.timeout(
          'AI request timed out after ${_timeout.inMilliseconds}ms',
        );
      } on SocketException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=socket',
        );
        throw AiApiException.network('Network connection error');
      } on HandshakeException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=tls_handshake',
        );
        throw AiApiException.network('TLS handshake error');
      } on HttpException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=http_transport',
        );
        throw AiApiException.network('HTTP transport error');
      } on http.ClientException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'error=client',
        );
        throw AiApiException.network('HTTP client error');
      }

      final statusCode = streamed.statusCode;

      if (_redirectStatusCodes.contains(statusCode)) {
        // Drain/cancel the redirect body stream cleanly without blocking.
        unawaited(streamed.stream.drain<void>().catchError((Object _) {}));

        final location = _headerValue(streamed.headers, 'location')?.trim();
        if (location == null ||
            location.isEmpty ||
            _containsControlChars(location) ||
            location.contains('\\')) {
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode error=invalid_redirect_location',
          );
          throw AiApiException.invalidResponse(
            'Redirect response missing valid Location header',
          );
        }

        final parsedLocation = Uri.tryParse(location);
        if (parsedLocation == null) {
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode error=invalid_redirect_uri',
          );
          throw AiApiException.invalidResponse('Invalid redirect Location URI');
        }

        final nextUri = currentUri.resolveUri(parsedLocation);
        if (!_isSameHttpsOrigin(_originUri, nextUri)) {
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode blocked=cross_origin_redirect',
          );
          throw AiApiException.crossOriginBlocked(
            'Blocked redirect to cross-origin or non-HTTPS URL',
          );
        }

        if (method == 'POST') {
          if (_isLoginRedirectPath(nextUri.path)) {
            _log(
              '$method act=$act aid=$aid host=${_originUri.host} '
              'status=$statusCode state=login',
            );
            return <String, dynamic>{
              'ok': false,
              'state': 'login',
              'err': 'NO_LOGIN',
            };
          }
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode error=post_redirect_rejected',
          );
          throw AiApiException.invalidResponse(
            'Refused to follow redirect on POST request (HTTP $statusCode)',
          );
        }

        if (hop >= _maxRedirects) {
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode error=too_many_redirects',
          );
          throw AiApiException.invalidResponse(
            'Too many same-origin redirects',
          );
        }

        final nextKey = nextUri.toString();
        if (!visited.add(nextKey)) {
          _log(
            '$method act=$act aid=$aid host=${_originUri.host} '
            'status=$statusCode error=redirect_loop',
          );
          throw AiApiException.invalidResponse('Redirect loop detected');
        }

        currentReferer = currentUri.toString();
        currentUri = nextUri;
        continue;
      }

      final List<int> bytes;
      try {
        bytes = await _readStreamWithLimitAndTimeout(
          streamed.stream,
          deadline: deadline,
          maxBytes: _maxResponseBytes,
        );
      } on TimeoutException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'status=$statusCode error=body_timeout',
        );
        throw AiApiException.timeout(
          'AI response body timed out after ${_timeout.inMilliseconds}ms',
        );
      } on AiApiException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'status=$statusCode error=response_too_large',
        );
        rethrow;
      } on SocketException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'status=$statusCode error=body_socket',
        );
        throw AiApiException.network(
          'Network connection error while reading body',
        );
      } on HttpException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'status=$statusCode error=body_http',
        );
        throw AiApiException.network(
          'HTTP transport error while reading body',
        );
      } on http.ClientException {
        _log(
          '$method act=$act aid=$aid host=${_originUri.host} '
          'status=$statusCode error=body_client',
        );
        throw AiApiException.network('HTTP client error while reading body');
      }

      if (statusCode >= 200 && statusCode < 300) {
        final decoded = _decodeJsonObject(
          bytes: bytes,
          method: method,
          act: act,
          statusCode: statusCode,
        );
        _logDecodedOutcome(
          method: method,
          act: act,
          statusCode: statusCode,
          decoded: decoded,
        );
        return decoded;
      }

      if (_jsonErrorPayloadStatuses.contains(statusCode)) {
        final maybeJson = _tryDecodeKnownAiErrorObject(bytes);
        if (maybeJson != null) {
          _logDecodedOutcome(
            method: method,
            act: act,
            statusCode: statusCode,
            decoded: maybeJson,
          );
          return maybeJson;
        }
      }

      _log(
        '$method act=$act aid=$aid host=${_originUri.host} '
        'status=$statusCode error=http_status',
      );
      throw AiApiException.httpError(
        statusCode,
        'Unexpected HTTP status $statusCode',
      );
    }
  }

  Map<String, dynamic> _decodeJsonObject({
    required List<int> bytes,
    required String method,
    required String act,
    required int statusCode,
  }) {
    final String body;
    try {
      body = utf8.decode(bytes);
    } on FormatException {
      _log(
        '$method act=$act aid=$aid host=${_originUri.host} '
        'status=$statusCode error=invalid_utf8',
      );
      throw AiApiException.invalidResponse('Response is not valid UTF-8');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      _log(
        '$method act=$act aid=$aid host=${_originUri.host} '
        'status=$statusCode error=invalid_json',
      );
      throw AiApiException.invalidResponse('Response is not valid JSON');
    }

    if (decoded is! Map<String, dynamic>) {
      _log(
        '$method act=$act aid=$aid host=${_originUri.host} '
        'status=$statusCode error=non_object_json',
      );
      throw AiApiException.invalidResponse(
        'Expected JSON object response from AI endpoint',
      );
    }

    return _normalizeAiResponse(decoded);
  }

  Map<String, dynamic>? _tryDecodeKnownAiErrorObject(List<int> bytes) {
    try {
      final body = utf8.decode(bytes);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final hasState = decoded['state'] is String;
      final hasOk = _parseAiBoolFlag(decoded['ok']) != null;
      final hasLogin = _parseAiBoolFlag(decoded['login']) == true;
      final hasMaint = _parseAiBoolFlag(decoded['maint']) == true;
      if (hasState || hasOk || hasLogin || hasMaint) {
        return _normalizeAiResponse(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<List<int>> _readStreamWithLimitAndTimeout(
    http.ByteStream stream, {
    required DateTime deadline,
    required int maxBytes,
  }) async {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Response body timed out', _timeout);
    }

    final builder = BytesBuilder(copy: false);
    final completer = Completer<List<int>>();
    late StreamSubscription<List<int>> sub;
    Timer? timer;

    void finishError(Object error, StackTrace stackTrace) {
      timer?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }

    timer = Timer(remaining, () {
      unawaited(sub.cancel().catchError((Object _) {}));
      finishError(
        TimeoutException('Response body timed out', _timeout),
        StackTrace.current,
      );
    });

    sub = stream.listen(
      (chunk) {
        if (builder.length + chunk.length > maxBytes) {
          timer?.cancel();
          unawaited(sub.cancel().catchError((Object _) {}));
          finishError(
            AiApiException.invalidResponse(
              'Response exceeded maximum allowed size ($maxBytes bytes)',
            ),
            StackTrace.current,
          );
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        timer?.cancel();
        finishError(error, stackTrace);
      },
      onDone: () {
        timer?.cancel();
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      cancelOnError: true,
    );

    return completer.future;
  }

  void _logDecodedOutcome({
    required String method,
    required String act,
    required int statusCode,
    required Map<String, dynamic> decoded,
  }) {
    final rawState = decoded['state'];
    final safeState = (rawState is String && knownAiStates.contains(rawState))
        ? rawState
        : (rawState is String ? 'other' : 'absent');
    final rawOk = decoded['ok'];
    final safeOk = rawOk is bool ? '$rawOk' : 'absent';
    final rawMaint = decoded['maint'];
    final maintSuffix = rawMaint is bool && rawMaint ? ' maint=true' : '';
    final hasErr = decoded['err'] != null && '${decoded['err']}'.isNotEmpty;
    _log(
      '$method act=$act aid=$aid host=${_originUri.host} '
      'status=$statusCode ok=$safeOk state=$safeState$maintSuffix hasErr=$hasErr',
    );
  }

  void _log(String message) {
    final callback = _logCallback;
    if (callback != null) {
      callback(message);
      return;
    }
    if (kDebugMode) {
      debugPrint('[AiApi] $message');
    }
  }

  static int _validateAid(int aid) {
    if (aid <= 0) {
      throw ArgumentError.value(aid, 'aid', 'aid must be a positive integer');
    }
    return aid;
  }

  static Duration _validateTimeout(Duration timeout) {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'timeout must be positive');
    }
    return timeout;
  }

  static int _validateMaxRedirects(int maxRedirects) {
    if (maxRedirects < 0) {
      throw ArgumentError.value(
        maxRedirects,
        'maxRedirects',
        'maxRedirects must be >= 0',
      );
    }
    return maxRedirects;
  }

  static int _validateMaxResponseBytes(int maxResponseBytes) {
    if (maxResponseBytes <= 0) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        'maxResponseBytes must be positive',
      );
    }
    return maxResponseBytes;
  }
}

bool _isSingleDotSegment(String segment) {
  return segment == '.' || segment.toLowerCase() == '%2e';
}

bool _isDoubleDotSegment(String segment) {
  if (segment == '..') {
    return true;
  }
  final lower = segment.toLowerCase();
  return lower == '.%2e' || lower == '%2e.' || lower == '%2e%2e';
}

String _normalizeDotSegments(String path) {
  if (!path.contains('.') && !path.contains('%2e') && !path.contains('%2E')) {
    return path;
  }
  final leadingSlash = path.startsWith('/');
  final parts = (leadingSlash ? path.substring(1) : path).split('/');
  final out = <String>[];
  for (var i = 0; i < parts.length; i++) {
    final segment = parts[i];
    if (_isSingleDotSegment(segment)) {
      if (i == parts.length - 1) {
        out.add('');
      }
      continue;
    }
    if (_isDoubleDotSegment(segment)) {
      if (out.isNotEmpty) {
        out.removeLast();
      }
      if (i == parts.length - 1) {
        out.add('');
      }
      continue;
    }
    out.add(segment);
  }
  final joined = out.join('/');
  return leadingSlash ? '/$joined' : joined;
}

bool _shouldEncodeWhatwgPathByte(int byte) {
  // WHATWG URL path percent-encode set: C0 controls (<= 0x1F), > 0x7E
  // (DEL and non-ASCII UTF-8 bytes), plus space (0x20), '"' (0x22),
  // '#' (0x23), '<' (0x3C), '>' (0x3E), '?' (0x3F), '`' (0x60),
  // '{' (0x7B), and '}' (0x7D). Literal '[' (0x5B), ']' (0x5D),
  // '%' (0x25), and '/' (0x2F) are preserved untouched.
  if (byte <= 0x20 || byte >= 0x7F) {
    return true;
  }
  switch (byte) {
    case 0x22:
    case 0x23:
    case 0x3C:
    case 0x3E:
    case 0x3F:
    case 0x60:
    case 0x7B:
    case 0x7D:
      return true;
    default:
      return false;
  }
}

String _encodeWhatwgPathname(String path) {
  final bytes = utf8.encode(path);
  var needsEncoding = false;
  for (var i = 0; i < bytes.length; i++) {
    if (_shouldEncodeWhatwgPathByte(bytes[i])) {
      needsEncoding = true;
      break;
    }
  }
  if (!needsEncoding) {
    return path;
  }

  final out = StringBuffer();
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    if (_shouldEncodeWhatwgPathByte(byte)) {
      out
        ..write('%')
        ..write(_upperHexDigits[(byte >> 4) & 0x0F])
        ..write(_upperHexDigits[byte & 0x0F]);
    } else {
      out.writeCharCode(byte);
    }
  }
  return out.toString();
}

bool? _parseAiBoolFlag(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is int) {
    if (value == 1) {
      return true;
    }
    if (value == 0) {
      return false;
    }
  }
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == '1' || lower == 'true') {
      return true;
    }
    if (lower == '0' || lower == 'false') {
      return false;
    }
  }
  return null;
}

Map<String, dynamic> _normalizeAiResponse(Map<String, dynamic> raw) {
  final normalized = Map<String, dynamic>.of(raw);

  final parsedOk = _parseAiBoolFlag(normalized['ok']);
  if (parsedOk != null) {
    normalized['ok'] = parsedOk;
  }

  if (normalized.containsKey('maint')) {
    final parsedMaint = _parseAiBoolFlag(normalized['maint']);
    if (parsedMaint != null) {
      normalized['maint'] = parsedMaint;
    }
  }

  final Object? rawState = normalized['state'];
  final trimmedState = rawState is String ? rawState.trim() : '';
  final requiresLogin = _parseAiBoolFlag(normalized['login']) == true;

  if (trimmedState.isEmpty && requiresLogin && parsedOk != true) {
    normalized['state'] = 'login';
  } else if (trimmedState.isNotEmpty &&
      rawState is String &&
      trimmedState != rawState) {
    normalized['state'] = trimmedState;
  }

  return normalized;
}

bool _containsControlChars(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x20 || code == 0x7F) {
      return true;
    }
  }
  return false;
}

bool _isSameHttpsOrigin(Uri originUri, Uri targetUri) {
  if (originUri.scheme.toLowerCase() != 'https' ||
      targetUri.scheme.toLowerCase() != 'https') {
    return false;
  }
  if (targetUri.userInfo.isNotEmpty) {
    return false;
  }
  if (originUri.host.toLowerCase() != targetUri.host.toLowerCase()) {
    return false;
  }
  final originPort = originUri.hasPort ? originUri.port : 443;
  final targetPort = targetUri.hasPort ? targetUri.port : 443;
  return originPort == targetPort;
}

bool _isLoginRedirectPath(String path) {
  final lower = path.toLowerCase();
  return lower.contains('users-login') ||
      lower.contains('/login') ||
      lower.endsWith('login.html');
}

final RegExp _aiPublicHostnamePattern = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$',
);
final RegExp _aiTldLettersPattern = RegExp(r'^[a-z]{2,63}$');

/// Reason why an AI colorized image URL was blocked by client security policy.
enum AiColorImageBlockReason {
  /// Retained for compatibility with callers that classify legacy cache errors.
  /// Official AI responses are no longer rejected merely for using a new CDN.
  untrustedCdnHost,

  /// URL is malformed, non-HTTPS, non-standard port, IP/local host, or carries
  /// embedded credentials.
  invalidOrNonHttpsUrl,
}

/// Sanitized validation outcome for an AI colorized image URL.
///
/// [host] is populated only when it is a valid public hostname. Blocked
/// results never expose userInfo credentials; allowed results retain the exact
/// API URL, including its signed query string.
class AiColorImageUrlCheck {
  final bool allowed;
  final String? normalizedUrl;
  final String? host;
  final AiColorImageBlockReason? blockReason;

  const AiColorImageUrlCheck._({
    required this.allowed,
    this.normalizedUrl,
    this.host,
    this.blockReason,
  });

  const AiColorImageUrlCheck.allowed({
    required String normalizedUrl,
    required String host,
  }) : this._(
          allowed: true,
          normalizedUrl: normalizedUrl,
          host: host,
        );

  const AiColorImageUrlCheck.blocked({
    required AiColorImageBlockReason reason,
    String? host,
  }) : this._(
          allowed: false,
          host: host,
          blockReason: reason,
        );
}

/// Validates an AI colorized image [rawUrl] supplied by the official AI API.
///
/// The API is the source of authority for the CDN host: no host, domain,
/// suffix, or path list is maintained here. Baseline URL safety still applies:
/// HTTPS, public hostname, standard port, and no embedded credentials. The
/// returned URL preserves the original path and signed query string.
AiColorImageUrlCheck validateAiColorImageUrl(
  String rawUrl, {
  required String siteHost,
}) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty ||
      _containsControlChars(trimmed) ||
      trimmed.contains('\\')) {
    return const AiColorImageUrlCheck.blocked(
      reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
    );
  }

  final normalizedInput = trimmed.startsWith('//') ? 'https:$trimmed' : trimmed;
  final parsed = Uri.tryParse(normalizedInput);
  if (parsed == null) {
    return const AiColorImageUrlCheck.blocked(
      reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
    );
  }

  final Uri resolved;
  if (parsed.hasScheme) {
    resolved = parsed;
  } else {
    final siteBase = _tryParseSiteBaseUri(siteHost);
    if (siteBase == null) {
      return const AiColorImageUrlCheck.blocked(
        reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
      );
    }
    resolved = siteBase.resolveUri(parsed);
  }

  if (resolved.scheme.toLowerCase() != 'https' ||
      resolved.userInfo.isNotEmpty ||
      (resolved.hasPort && resolved.port != 443)) {
    return const AiColorImageUrlCheck.blocked(
      reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
    );
  }

  final targetHost = resolved.host.toLowerCase();
  if (!_isValidAiPublicHostname(targetHost)) {
    return const AiColorImageUrlCheck.blocked(
      reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
    );
  }

  return AiColorImageUrlCheck.allowed(
    normalizedUrl: resolved.toString(),
    host: targetHost,
  );
}

/// Classifies a runtime image-cache failure (e.g. cross-site redirect blocked
/// by `lib/backend/cache.dart`) into a sanitized [AiColorImageUrlCheck], or
/// returns `null` if the failure was not a CDN/URL security policy rejection.
AiColorImageUrlCheck? classifyAiColorImageSecurityError({
  required String message,
  Uri? uri,
}) {
  if (message.contains('Only HTTPS image URLs are allowed') ||
      message.contains('must not contain userInfo credentials') ||
      message.contains('Non-standard HTTPS port') ||
      message.contains('Invalid or disallowed host')) {
    return const AiColorImageUrlCheck.blocked(
      reason: AiColorImageBlockReason.invalidOrNonHttpsUrl,
    );
  }

  return null;
}

Uri? _tryParseSiteBaseUri(String rawSiteHost) {
  final trimmed = rawSiteHost.trim();
  if (trimmed.isEmpty || _containsControlChars(trimmed)) {
    return null;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null ||
      parsed.scheme.toLowerCase() != 'https' ||
      parsed.userInfo.isNotEmpty ||
      (parsed.hasPort && parsed.port != 443)) {
    return null;
  }
  final host = parsed.host.toLowerCase();
  if (!_isValidAiPublicHostname(host)) {
    return null;
  }
  return Uri(scheme: 'https', host: host, path: '/');
}

bool _isValidAiPublicHostname(String host) {
  if (host.isEmpty || host.length > 253) {
    return false;
  }
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal')) {
    return false;
  }
  if (InternetAddress.tryParse(host) != null) {
    return false;
  }
  if (!_aiPublicHostnamePattern.hasMatch(host)) {
    return false;
  }
  final labels = host.split('.');
  return _aiTldLettersPattern.hasMatch(labels.last);
}

String? _headerValue(Map<String, String> headers, String lowerCaseName) {
  final direct = headers[lowerCaseName];
  if (direct != null) {
    return direct;
  }
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lowerCaseName) {
      return entry.value;
    }
  }
  return null;
}
