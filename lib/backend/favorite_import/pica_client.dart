import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'import_http.dart';
import 'pica_sign.dart';

class PicaException implements Exception {
  const PicaException(this.message, {this.statusCode, this.retryAfter});

  final String message;
  final int? statusCode;
  final Duration? retryAfter;

  bool get rateLimited => statusCode == 429;

  @override
  String toString() => message;
}

class PicaComicRef {
  const PicaComicRef({required this.id, required this.title, this.author});

  final String id;
  final String title;
  final String? author;
}

class PicaFavoritePage {
  const PicaFavoritePage({
    required this.comics,
    required this.page,
    required this.pages,
  });

  final List<PicaComicRef> comics;
  final int page;
  final int pages;
}

class PicaClient {
  PicaClient({
    http.Client? client,
    this.baseUrl = picaApiBase,
    this.appUuid = 'defaultUuid',
    this.timeout = defaultImportRequestTimeout,
    Random? random,
    int Function()? nowSeconds,
    String Function()? nonce,
  }) : _client = client,
       _random = random ?? Random.secure(),
       _nowSeconds = nowSeconds ?? _unixSeconds,
       _nonce = nonce;

  final String baseUrl;
  final String appUuid;
  final Duration timeout;
  final http.Client? _client;
  final Random _random;
  final int Function() _nowSeconds;
  final String Function()? _nonce;

  static int _unixSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Future<String> signIn({
    required String email,
    required String password,
  }) async {
    final trimmedEmail = email.trim();
    if (trimmedEmail.isEmpty || password.isEmpty) {
      throw const PicaException('请输入哔咔账号和密码');
    }
    final decoded = await _send(
      method: 'POST',
      path: 'auth/sign-in',
      body: jsonEncode(<String, String>{
        'email': trimmedEmail,
        'password': password,
      }),
      failureMessage: '哔咔登录失败',
    );
    final data = decoded['data'];
    final token = data is Map ? data['token'] : null;
    if (token is! String || token.trim().isEmpty) {
      throw const PicaException('哔咔登录失败');
    }
    return token.trim();
  }

  Future<PicaFavoritePage> favorites({
    required String token,
    required int page,
    String sort = 'dd',
  }) async {
    if (token.trim().isEmpty) {
      throw const PicaException('哔咔登录已失效，请重新登录');
    }
    if (page < 1) {
      throw ArgumentError.value(page, 'page', 'must be >= 1');
    }
    final safeSort = sort.trim().isEmpty ? 'dd' : sort.trim();
    final decoded = await _send(
      method: 'GET',
      path: 'users/favourite?s=$safeSort&page=$page',
      token: token.trim(),
      failureMessage: '哔咔收藏拉取失败',
    );
    return _parseFavorites(decoded, requestedPage: page);
  }

  Future<Map<String, dynamic>> _send({
    required String method,
    required String path,
    String? token,
    String? body,
    required String failureMessage,
  }) async {
    final signedPath = picaSignPath(path);
    final time = _nowSeconds().toString();
    final nonce = (_nonce ?? () => newPicaNonce(_random))();
    final uri = Uri.parse('$baseUrl$signedPath');
    final headers = picaHeaders(
      path: signedPath,
      method: method,
      time: time,
      nonce: nonce,
      token: token,
      appUuid: appUuid,
    );
    final http.Response response;
    try {
      response = await runWithImportClient(
        client: _client,
        timeout: timeout,
        action: (client) {
          if (method.toUpperCase() == 'POST') {
            return client.post(uri, headers: headers, body: body);
          }
          return client.get(uri, headers: headers);
        },
      );
    } on TimeoutException {
      throw PicaException('$failureMessage（请求超时）');
    } on http.ClientException {
      throw PicaException(failureMessage);
    }
    if (response.statusCode == 429) {
      throw PicaException(
        '哔咔请求较频繁，请稍后再试',
        statusCode: 429,
        retryAfter: parseImportRetryAfter(response.headers),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PicaException(
        failureMessage,
        statusCode: response.statusCode,
        retryAfter: parseImportRetryAfter(response.headers),
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw PicaException(failureMessage);
    }
    if (decoded is! Map) {
      throw PicaException(failureMessage);
    }
    final map = Map<String, dynamic>.from(decoded);
    final code = map['code'];
    if (code is num && code.toInt() != 200) {
      throw PicaException(failureMessage, statusCode: code.toInt());
    }
    return map;
  }
}

PicaFavoritePage _parseFavorites(
  Map<String, dynamic> decoded, {
  required int requestedPage,
}) {
  final data = decoded['data'];
  final comicsNode = data is Map ? data['comics'] : null;
  if (comicsNode is! Map) {
    throw const PicaException('哔咔收藏拉取失败');
  }
  final docs = comicsNode['docs'];
  final comics = <PicaComicRef>[];
  if (docs is List) {
    for (final raw in docs) {
      if (raw is! Map) {
        continue;
      }
      final id = '${raw['_id'] ?? ''}'.trim();
      final title = '${raw['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) {
        continue;
      }
      final authorRaw = raw['author'];
      final author = authorRaw == null ? null : '$authorRaw'.trim();
      comics.add(
        PicaComicRef(
          id: id,
          title: title,
          author: (author == null || author.isEmpty) ? null : author,
        ),
      );
    }
  }
  final pagesRaw = comicsNode['pages'];
  final pageRaw = comicsNode['page'];
  final pages = pagesRaw is num && pagesRaw.toInt() > 0
      ? pagesRaw.toInt()
      : 1;
  final page = pageRaw is num && pageRaw.toInt() > 0
      ? pageRaw.toInt()
      : requestedPage;
  return PicaFavoritePage(comics: comics, page: page, pages: pages);
}
