import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto_worker.dart';

/// Sync service client.
///
/// The base URL is whatever the user typed. It must be `https://`. Tests pass
/// a fake [http.Client]; that does not relax the scheme check. This file does
/// not embed a public IP. The site cookie is a request parameter only and is
/// never written to a field.
const int cloudSyncConflictRetries = 2;

class CloudSyncUrlException implements Exception {
  const CloudSyncUrlException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CloudSyncProtocolException implements Exception {
  const CloudSyncProtocolException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class CloudSyncSessionGrant {
  const CloudSyncSessionGrant({
    required this.token,
    this.syncUserId = '',
    this.nicename = '',
  });

  final String token;
  final String syncUserId;
  final String nicename;
}

class CloudSyncRemoteBucket {
  const CloudSyncRemoteBucket({
    required this.rev,
    required this.ciphertext,
    required this.sha256,
    this.updatedAt = 0,
  });

  final int rev;
  final Uint8List ciphertext;
  final String sha256;
  final int updatedAt;
}

class CloudSyncConflict implements Exception {
  const CloudSyncConflict(this.remote);

  final CloudSyncRemoteBucket remote;

  @override
  String toString() => '云端修订号已变化';
}

void validateCloudSyncBaseUrl(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw const CloudSyncUrlException('同步服务地址无效');
  }
  if (uri.scheme != 'https') {
    throw const CloudSyncUrlException('同步服务地址必须使用 https://');
  }
  if (uri.userInfo.isNotEmpty) {
    throw const CloudSyncUrlException('同步服务地址不能包含账号信息');
  }
  if (uri.hasQuery || uri.hasFragment) {
    throw const CloudSyncUrlException('同步服务地址不能包含查询参数');
  }
}

class CloudSyncClient {
  CloudSyncClient({
    required String baseUrl,
    http.Client? httpClient,
    Future<String?> Function()? tokenReader,
    CloudSyncCryptoTaskRunner cryptoRunner = cloudSyncIsolateCryptoRunner,
    this.timeout = const Duration(seconds: 45),
  }) : _base = Uri.parse(validateAndReturn(baseUrl)),
       _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _tokenReader = tokenReader,
       _cryptoRunner = cryptoRunner;

  final Uri _base;
  final http.Client _http;
  final bool _ownsClient;
  final Future<String?> Function()? _tokenReader;
  final CloudSyncCryptoTaskRunner _cryptoRunner;
  final Duration timeout;
  String? _cachedToken;
  Future<String?>? _tokenReadInFlight;

  static String validateAndReturn(String raw) {
    validateCloudSyncBaseUrl(raw);
    return raw.trim();
  }

  void cacheToken(String? token) {
    _cachedToken = (token != null && token.isNotEmpty) ? token : null;
    _tokenReadInFlight = null;
  }

  void clearCachedToken() {
    _cachedToken = null;
    _tokenReadInFlight = null;
  }

  void close() {
    if (_ownsClient) {
      _http.close();
    }
  }

  /// Exchanges a one-time site session for a sync token.
  /// The cookie is not stored on this object.
  Future<CloudSyncSessionGrant> openSession({
    required String origin,
    required String cookie,
  }) async {
    validateCloudSyncBaseUrl(origin);
    final response = await _send(
      'POST',
      '/v1/session',
      body: <String, Object?>{'origin': origin, 'cookie': cookie},
      authenticated: false,
    );
    final token = response.json['token'];
    if (token is! String || token.isEmpty) {
      throw const CloudSyncProtocolException('同步服务没有返回 Token');
    }
    cacheToken(token);
    return CloudSyncSessionGrant(
      token: token,
      syncUserId: _string(response.json['sync_user_id']),
      nicename: _string(response.json['nicename']),
    );
  }

  Future<void> deleteSession() async {
    try {
      await _send('DELETE', '/v1/session');
    } finally {
      clearCachedToken();
    }
  }

  Future<String> createPairCode() async {
    final response = await _send(
      'POST',
      '/v1/pair',
      body: const <String, Object?>{'action': 'create'},
    );
    final code = _string(response.json['code']);
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const CloudSyncProtocolException('同步服务没有返回 6 位配对码');
    }
    return code;
  }

  Future<void> offerPairBlob({
    required String code,
    required Uint8List blob,
  }) async {
    await _send(
      'POST',
      '/v1/pair',
      body: <String, Object?>{
        'action': 'offer',
        'code': code,
        'blob': base64Encode(blob),
      },
    );
  }

  Future<Uint8List> redeemPairCode(String code) async {
    final normalized = code.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(normalized)) {
      throw const CloudSyncProtocolException('配对码必须是 6 位数字');
    }
    final response = await _send(
      'POST',
      '/v1/pair',
      body: <String, Object?>{'action': 'redeem', 'code': normalized},
    );
    final blob = _string(response.json['blob']);
    if (blob.isEmpty) {
      throw const CloudSyncProtocolException('配对响应没有携带数据密钥，请改用恢复码');
    }
    try {
      return Uint8List.fromList(base64Decode(blob));
    } on FormatException {
      throw const CloudSyncProtocolException('配对数据无法读取');
    }
  }

  Future<CloudSyncRemoteBucket?> getBucket(String name) async {
    final response = await _sendRaw(
      'GET',
      '/v1/buckets/$name',
      allowNotFound: true,
    );
    if (response.statusCode == 404) {
      return null;
    }
    return _decodeBucketResponse(response.bodyBytes);
  }

  Future<CloudSyncRemoteBucket> putBucket({
    required String name,
    required Uint8List ciphertext,
    required int ifMatch,
    String? ciphertextSha256,
    Uint8List? wireBodyBytes,
  }) async {
    final String digest;
    final Uint8List bodyBytes;
    if (ciphertextSha256 != null &&
        ciphertextSha256.isNotEmpty &&
        wireBodyBytes != null) {
      digest = ciphertextSha256.toLowerCase();
      bodyBytes = wireBodyBytes;
    } else {
      final encoded = await _cryptoRunner(
        _encodeBucketUploadTask,
        TransferableTypedData.fromList(<TypedData>[ciphertext]),
      );
      digest = encoded.sha256;
      bodyBytes = encoded.wireBodyBytes.materialize().asUint8List();
    }
    final response = await _sendRaw(
      'PUT',
      '/v1/buckets/$name',
      bodyBytes: bodyBytes,
      contentType: 'application/json',
      ifMatch: ifMatch,
      allowConflict: true,
    );
    if (response.statusCode == 409) {
      final remote = await _decodeBucketResponse(
        response.bodyBytes,
        allowEmptyBody: false,
      );
      throw CloudSyncConflict(remote);
    }
    return _decodeBucketResponse(
      response.bodyBytes,
      ciphertextFallback: ciphertext,
      sha256Fallback: digest,
    );
  }

  Future<CloudSyncRemoteBucket> _decodeBucketResponse(
    Uint8List bodyBytes, {
    Uint8List? ciphertextFallback,
    String? sha256Fallback,
    bool allowEmptyBody = true,
  }) async {
    final decoded = await _cryptoRunner(
      _decodeBucketResponseTask,
      _DecodeBucketResponseRequest(
        bodyBytes: TransferableTypedData.fromList(<TypedData>[bodyBytes]),
        sha256Fallback: sha256Fallback,
        allowEmptyBody: allowEmptyBody,
      ),
    );
    final ciphertext =
        decoded.ciphertext?.materialize().asUint8List() ?? ciphertextFallback;
    if (ciphertext == null) {
      throw const CloudSyncProtocolException('云端密文为空');
    }
    return CloudSyncRemoteBucket(
      rev: decoded.rev,
      ciphertext: ciphertext,
      sha256: decoded.sha256,
      updatedAt: decoded.updatedAt,
    );
  }

  Future<_RawResponse> _sendRaw(
    String method,
    String path, {
    Uint8List? bodyBytes,
    String? contentType,
    bool authenticated = true,
    int? ifMatch,
    bool allowNotFound = false,
    bool allowConflict = false,
  }) async {
    final request = http.Request(method, _resolve(path));
    request.followRedirects = false;
    request.headers['accept'] = 'application/json';
    if (ifMatch != null) {
      request.headers['if-match'] = '$ifMatch';
    }
    if (authenticated) {
      final token = await _readToken();
      if (token == null || token.isEmpty) {
        throw const CloudSyncProtocolException('还没有同步凭证，请先登录官网并开启同步');
      }
      request.headers['authorization'] = 'Bearer $token';
    }
    if (bodyBytes != null) {
      if (contentType != null) {
        request.headers['content-type'] = contentType;
      }
      request.bodyBytes = bodyBytes;
    }
    final http.Response response;
    try {
      response = await _http
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on CloudSyncProtocolException {
      rethrow;
    } catch (error) {
      throw CloudSyncProtocolException(_describeTransportError(error));
    }
    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw const CloudSyncProtocolException('同步服务拒绝跳转到其他地址');
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      if (authenticated) {
        clearCachedToken();
        throw CloudSyncProtocolException(
          '同步凭证已失效',
          statusCode: response.statusCode,
        );
      }
      throw CloudSyncProtocolException(
        _describeSessionAuthError(response.statusCode, response.body),
        statusCode: response.statusCode,
      );
    }
    if (allowNotFound && response.statusCode == 404) {
      return _RawResponse(404, Uint8List(0));
    }
    if (allowConflict && response.statusCode == 409) {
      return _RawResponse(409, response.bodyBytes);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw CloudSyncProtocolException(
        '同步服务返回 ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    return _RawResponse(response.statusCode, response.bodyBytes);
  }

  Future<_JsonResponse> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool authenticated = true,
    int? ifMatch,
    bool allowNotFound = false,
    bool allowConflict = false,
  }) async {
    final response = await _sendRaw(
      method,
      path,
      bodyBytes: body == null ? null : utf8.encode(jsonEncode(body)),
      contentType: body == null ? null : 'application/json',
      authenticated: authenticated,
      ifMatch: ifMatch,
      allowNotFound: allowNotFound,
      allowConflict: allowConflict,
    );
    if (allowNotFound && response.statusCode == 404) {
      return const _JsonResponse(404, <String, Object?>{});
    }
    if (allowConflict && response.statusCode == 409) {
      return _JsonResponse(409, _decodeObject(_decodeUtf8(response.bodyBytes)));
    }
    if (response.bodyBytes.isEmpty) {
      return _JsonResponse(response.statusCode, const <String, Object?>{});
    }
    return _JsonResponse(
      response.statusCode,
      _decodeObject(_decodeUtf8(response.bodyBytes)),
    );
  }

  Future<String?> _readToken() async {
    final cached = _cachedToken;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    final reader = _tokenReader;
    if (reader == null) {
      return null;
    }
    final inFlight = _tokenReadInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    final future = reader();
    _tokenReadInFlight = future;
    try {
      final token = await future;
      if (token != null &&
          token.isNotEmpty &&
          identical(_tokenReadInFlight, future)) {
        _cachedToken = token;
      }
      return token;
    } finally {
      if (identical(_tokenReadInFlight, future)) {
        _tokenReadInFlight = null;
      }
    }
  }

  Uri _resolve(String path) {
    final prefix = _base.path.endsWith('/')
        ? _base.path.substring(0, _base.path.length - 1)
        : _base.path;
    final suffix = path.startsWith('/') ? path : '/$path';
    final joined = prefix.isEmpty || prefix == '/' ? suffix : '$prefix$suffix';
    return _base.replace(path: joined);
  }
}

class _RawResponse {
  const _RawResponse(this.statusCode, this.bodyBytes);

  final int statusCode;
  final Uint8List bodyBytes;
}

class _JsonResponse {
  const _JsonResponse(this.statusCode, this.json);

  final int statusCode;
  final Map<String, Object?> json;
}

class _EncodedBucketUpload {
  const _EncodedBucketUpload({
    required this.sha256,
    required this.wireBodyBytes,
  });

  final String sha256;
  final TransferableTypedData wireBodyBytes;
}

class _DecodeBucketResponseRequest {
  const _DecodeBucketResponseRequest({
    required this.bodyBytes,
    this.sha256Fallback,
    this.allowEmptyBody = true,
  });

  final TransferableTypedData bodyBytes;
  final String? sha256Fallback;
  final bool allowEmptyBody;
}

class _DecodedBucketResponse {
  const _DecodedBucketResponse({
    required this.rev,
    required this.ciphertext,
    required this.sha256,
    required this.updatedAt,
  });

  final int rev;
  final TransferableTypedData? ciphertext;
  final String sha256;
  final int updatedAt;
}

_EncodedBucketUpload _encodeBucketUploadTask(TransferableTypedData ciphertext) {
  final wire = encodeCloudSyncBucketWireBody(
    ciphertext.materialize().asUint8List(),
  );
  return _EncodedBucketUpload(
    sha256: wire.sha256,
    wireBodyBytes: TransferableTypedData.fromList(<TypedData>[
      wire.wireBodyBytes,
    ]),
  );
}

_DecodedBucketResponse _decodeBucketResponseTask(
  _DecodeBucketResponseRequest request,
) {
  final rawBytes = request.bodyBytes.materialize().asUint8List();
  final Map<String, Object?> json = rawBytes.isEmpty && request.allowEmptyBody
      ? const <String, Object?>{}
      : _decodeObject(_decodeUtf8(rawBytes));
  final rev = json['rev'];
  if (rev is! int || rev < 0) {
    throw const CloudSyncProtocolException('同步服务没有返回修订号');
  }
  final encoded = json['ciphertext'];
  final TransferableTypedData? ciphertext;
  final String digest;
  if (encoded is String && encoded.isNotEmpty) {
    final Uint8List decodedBytes;
    try {
      decodedBytes = base64Decode(encoded);
    } on FormatException {
      throw const CloudSyncProtocolException('云端密文无法读取');
    }
    digest = sha256.convert(decodedBytes).toString();
    ciphertext = TransferableTypedData.fromList(<TypedData>[decodedBytes]);
  } else if (request.sha256Fallback != null) {
    ciphertext = null;
    digest = request.sha256Fallback!.toLowerCase();
  } else {
    throw const CloudSyncProtocolException('云端密文为空');
  }
  final claimed = json['sha256'];
  if (claimed is String &&
      claimed.isNotEmpty &&
      claimed.toLowerCase() != digest) {
    throw const CloudSyncProtocolException('云端密文校验失败');
  }
  final updated = json['updated_at'];
  return _DecodedBucketResponse(
    rev: rev,
    ciphertext: ciphertext,
    sha256: digest,
    updatedAt: updated is int ? updated : 0,
  );
}

String _decodeUtf8(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const CloudSyncProtocolException('同步服务返回了无法读取的内容');
  }
}

Map<String, Object?> _decodeObject(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return <String, Object?>{
        for (final entry in decoded.entries) entry.key.toString(): entry.value,
      };
    }
  } on FormatException {
    throw const CloudSyncProtocolException('同步服务返回了无法读取的内容');
  }
  throw const CloudSyncProtocolException('同步服务返回了无法读取的内容');
}

String _string(Object? value) => value is String ? value : '';

String _describeTransportError(Object error) {
  if (error is TimeoutException) {
    return '连接同步服务超时';
  }
  if (error is HandshakeException || error is TlsException) {
    return '同步服务 TLS 握手失败';
  }
  if (error is SocketException) {
    final msg = error.message.toLowerCase();
    final osMsg = (error.osError?.message ?? '').toLowerCase();
    final combined = '$msg $osMsg';
    if (combined.contains('failed host lookup') ||
        combined.contains('name or service not known') ||
        combined.contains('no address associated')) {
      return '无法解析同步服务域名';
    }
    if (combined.contains('connection refused')) {
      return '同步服务拒绝连接';
    }
    final code = error.osError?.errorCode;
    if (code != null) {
      return '无法连接同步服务（OS $code）';
    }
    return '无法连接同步服务（网络异常）';
  }
  if (error is http.ClientException) {
    final msg = error.message.toLowerCase();
    if (msg.contains('connection closed') ||
        msg.contains('closed before full header') ||
        msg.contains('closed while receiving')) {
      return '无法连接同步服务（连接意外关闭）';
    }
    if (msg.contains('reset') || msg.contains('broken pipe')) {
      return '无法连接同步服务（连接被重置）';
    }
    if (msg.contains('write failed')) {
      return '无法连接同步服务（上传写入中断）';
    }
    if (msg.contains('abort') || msg.contains('cancel')) {
      return '无法连接同步服务（请求已中止）';
    }
    return '无法连接同步服务（网络请求异常）';
  }
  return '无法连接同步服务（${error.runtimeType}）';
}

String _describeSessionAuthError(int statusCode, String rawBody) {
  String code = '';
  try {
    final decoded = jsonDecode(rawBody);
    if (decoded is Map && decoded['error'] is String) {
      code = decoded['error'] as String;
    }
  } on FormatException {
    // Fall back to status-based message below.
  }
  return switch (code) {
    'not_logged_in' => '官网登录状态已失效，请重新登录官网',
    'cloudflare' => '同步服务校验官网登录时被拦截，请稍后重试',
    'origin_not_allowed' => '同步服务不允许当前官网分流域名',
    'cross_origin' || 'redirect_rejected' => '官网登录校验跳转异常，请检查分流设置',
    _ => '同步服务拒绝登录校验（$statusCode）',
  };
}
