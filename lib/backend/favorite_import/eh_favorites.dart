import 'dart:async';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import 'import_http.dart';

class EhFavoritesException implements Exception {
  const EhFavoritesException(
    this.message, {
    this.statusCode,
    this.retryAfter,
    this.authExpired = false,
  });

  final String message;
  final int? statusCode;
  final Duration? retryAfter;
  final bool authExpired;

  bool get rateLimited =>
      statusCode == 429 || message.contains('过快');

  @override
  String toString() => message;
}

class EhGalleryRef {
  const EhGalleryRef({
    required this.gid,
    required this.token,
    required this.title,
    this.favcat,
  });

  final int gid;
  final String token;
  final String title;
  final int? favcat;

  String get externalId => '$gid/$token';
}

class EhFavCat {
  const EhFavCat({required this.id, required this.name});

  final int id;
  final String name;
}

class EhFavoritesPage {
  const EhFavoritesPage({
    required this.galleries,
    required this.page,
    required this.pages,
    required this.categories,
    this.rateLimited = false,
    this.banned = false,
    this.challenge = false,
    this.authExpired = false,
    this.recognized = true,
  });

  final List<EhGalleryRef> galleries;
  final int page;
  final int pages;
  final List<EhFavCat> categories;
  final bool rateLimited;
  final bool banned;
  final bool challenge;
  final bool authExpired;
  final bool recognized;
}

final RegExp _galleryPath = RegExp(
  r'/g/(\d+)/([0-9a-z]{10})/?',
  caseSensitive: false,
);
final RegExp _favcatQuery = RegExp(r'(?:^|[?&])favcat=(\d+)\b');
final RegExp _pageQuery = RegExp(r'(?:^|[?&])page=(\d+)\b');

/// Parses an e-hentai `favorites.php` document.
///
/// Gallery identity comes from `/g/<gid>/<token>/`. Titles prefer `.glink`,
/// which is present in both list and thumbnail modes. `page` is 0-based.
EhFavoritesPage parseEhFavoritesHtml(
  String html, {
  int requestedPage = 0,
}) {
  final lower = html.toLowerCase();
  if (lower.contains('opening pages too fast') ||
      lower.contains('you are opening pages too fast')) {
    return EhFavoritesPage(
      galleries: const <EhGalleryRef>[],
      page: requestedPage,
      pages: requestedPage + 1,
      categories: const <EhFavCat>[],
      rateLimited: true,
    );
  }
  if (lower.contains('temporarily banned') ||
      lower.contains('ip address has been')) {
    return EhFavoritesPage(
      galleries: const <EhGalleryRef>[],
      page: requestedPage,
      pages: requestedPage + 1,
      categories: const <EhFavCat>[],
      banned: true,
    );
  }
  if (lower.contains('cf-challenge') ||
      lower.contains('just a moment...') ||
      lower.contains('attention required') ||
      lower.contains('verify you are human') ||
      lower.contains('cloudflare')) {
    return EhFavoritesPage(
      galleries: const <EhGalleryRef>[],
      page: requestedPage,
      pages: requestedPage + 1,
      categories: const <EhFavCat>[],
      challenge: true,
    );
  }
  final document = html_parser.parse(html);
  if (_looksLikeLoginPage(document, lower)) {
    return EhFavoritesPage(
      galleries: const <EhGalleryRef>[],
      page: requestedPage,
      pages: requestedPage + 1,
      categories: const <EhFavCat>[],
      authExpired: true,
    );
  }
  final selected = _selectedFavcat(document);
  final galleries = <EhGalleryRef>[];
  final seen = <String>{};
  for (final anchor in document.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href'] ?? '';
    final match = _galleryPath.firstMatch(href);
    if (match == null) {
      continue;
    }
    final gid = int.tryParse(match.group(1)!);
    final token = match.group(2)!;
    if (gid == null || gid <= 0) {
      continue;
    }
    final id = '$gid/$token';
    if (!seen.add(id)) {
      continue;
    }
    final title = _galleryTitle(anchor);
    if (title.isEmpty) {
      continue;
    }
    galleries.add(
      EhGalleryRef(
        gid: gid,
        token: token,
        title: title,
        favcat: selected,
      ),
    );
  }

  final categories = <EhFavCat>[];
  final seenCats = <int>{};
  for (final anchor in document.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href'] ?? '';
    final match = _favcatQuery.firstMatch(href);
    if (match == null || href.contains('/g/')) {
      continue;
    }
    final id = int.tryParse(match.group(1)!);
    if (id == null || id < 0 || id > 9 || !seenCats.add(id)) {
      continue;
    }
    final name = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (name.isEmpty) {
      continue;
    }
    categories.add(EhFavCat(id: id, name: name));
  }

  var maxPage = requestedPage;
  for (final anchor in document.querySelectorAll('a[href]')) {
    final href = anchor.attributes['href'] ?? '';
    if (!href.contains('favorites.php')) {
      continue;
    }
    final match = _pageQuery.firstMatch(href);
    final page = match == null ? null : int.tryParse(match.group(1)!);
    if (page != null && page > maxPage) {
      maxPage = page;
    }
  }
  final recognized = galleries.isNotEmpty ||
      categories.isNotEmpty ||
      _looksLikeFavoritesStructure(document, lower);
  return EhFavoritesPage(
    galleries: galleries,
    page: requestedPage,
    pages: maxPage + 1,
    categories: categories,
    recognized: recognized,
  );
}

bool _looksLikeLoginPage(Document document, String lower) {
  if (lower.contains('this page requires you to log on') ||
      lower.contains('you are not logged in') ||
      lower.contains('please log in to view your favorites')) {
    return true;
  }
  for (final form in document.querySelectorAll('form')) {
    final action = (form.attributes['action'] ?? '').toLowerCase();
    final hasPassword = form.querySelector('input[type="password"]') != null;
    if (hasPassword &&
        (action.contains('login') ||
            action.contains('act=login') ||
            form.querySelector('input[name="UserName"]') != null ||
            form.querySelector('input[name="ipb_login_submit"]') != null)) {
      return true;
    }
  }
  return false;
}

bool _looksLikeFavoritesStructure(Document document, String lower) {
  if (lower.contains('no hits found') ||
      lower.contains('no favorites') ||
      lower.contains('you do not have any') ||
      lower.contains('no galleries found')) {
    return true;
  }
  if (document.querySelector(
        '#favform, form[name="favform"], .nosel, .itg, .gl1t, .glname, .glink',
      ) !=
      null) {
    return true;
  }
  return false;
}

int? _selectedFavcat(Document document) {
  final uriText = document.body?.attributes['data-favcat'] ?? '';
  return int.tryParse(uriText);
}

String _galleryTitle(Element anchor) {
  final glink = anchor.querySelector('.glink');
  final fromChild = glink?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  if (fromChild.isNotEmpty) {
    return fromChild;
  }
  var parent = anchor.parent;
  for (var depth = 0; parent != null && depth < 4; depth++) {
    final nested = parent.querySelector('.glink');
    final text = nested?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    if (text.isNotEmpty) {
      return text;
    }
    parent = parent.parent;
  }
  return anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class EhFavoritesClient {
  EhFavoritesClient({
    http.Client? client,
    this.origin = 'https://e-hentai.org',
    this.timeout = defaultImportRequestTimeout,
  }) : _client = client;

  final String origin;
  final Duration timeout;
  final http.Client? _client;

  Future<EhFavoritesPage> fetch({
    required String cookie,
    int page = 0,
    int? favcat,
  }) async {
    if (cookie.trim().isEmpty) {
      throw const EhFavoritesException('请先登录 E-Hentai');
    }
    if (page < 0) {
      throw ArgumentError.value(page, 'page', 'must be >= 0');
    }
    final params = <String, String>{'page': '$page'};
    if (favcat != null) {
      params['favcat'] = '$favcat';
    }
    final uri = Uri.parse('$origin/favorites.php').replace(
      queryParameters: params,
    );
    final http.Response response;
    try {
      response = await runWithImportClient(
        client: _client,
        timeout: timeout,
        action: (client) => client.get(
          uri,
          headers: <String, String>{
            'Cookie': cookie.trim(),
            'User-Agent':
                'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) '
                'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1',
            'Accept': 'text/html',
          },
        ),
      );
    } on TimeoutException {
      throw const EhFavoritesException('E-Hentai 收藏拉取超时，已暂停');
    } on http.ClientException {
      throw const EhFavoritesException('E-Hentai 收藏拉取失败');
    }
    final retryAfter = parseImportRetryAfter(response.headers);
    if (response.statusCode == 429) {
      throw EhFavoritesException(
        'E-Hentai 翻页过快，请稍后再试',
        statusCode: 429,
        retryAfter: retryAfter,
      );
    }
    if (response.statusCode == 401) {
      throw EhFavoritesException(
        'E-Hentai 登录已失效，请重新登录',
        statusCode: 401,
        retryAfter: retryAfter,
        authExpired: true,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw EhFavoritesException(
        'E-Hentai 收藏拉取失败',
        statusCode: response.statusCode,
        retryAfter: retryAfter,
      );
    }
    final parsed = parseEhFavoritesHtml(response.body, requestedPage: page);
    if (parsed.banned) {
      throw EhFavoritesException(
        'E-Hentai 提示当前 IP 被暂时封禁，请稍后再试',
        statusCode: response.statusCode,
        retryAfter: retryAfter,
      );
    }
    if (parsed.rateLimited) {
      throw EhFavoritesException(
        'E-Hentai 翻页过快，请稍后再试',
        retryAfter: retryAfter,
      );
    }
    if (parsed.challenge) {
      throw EhFavoritesException(
        'E-Hentai 站点要求验证，已暂停',
        statusCode: response.statusCode,
        retryAfter: retryAfter,
      );
    }
    if (parsed.authExpired) {
      throw EhFavoritesException(
        'E-Hentai 登录已失效，请重新登录',
        statusCode: response.statusCode,
        authExpired: true,
      );
    }
    if (!parsed.recognized) {
      throw EhFavoritesException(
        '未能识别 E-Hentai 收藏页内容，已暂停',
        statusCode: response.statusCode,
      );
    }
    return parsed;
  }
}

/// Keeps only the forum cookies needed to read `favorites.php`.
String selectEhSessionCookie(String rawCookie) {
  const names = <String>{
    'ipb_member_id',
    'ipb_pass_hash',
    'ipb_session_id',
    'igneous',
    'sk',
  };
  final pairs = <String>[];
  final seen = <String>{};
  for (final segment in rawCookie.split(';')) {
    final part = segment.trim();
    final eq = part.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final name = part.substring(0, eq).trim().toLowerCase();
    final value = part.substring(eq + 1).trim();
    if (!names.contains(name) || value.isEmpty || !seen.add(name)) {
      continue;
    }
    pairs.add('$name=$value');
  }
  final hasId = seen.contains('ipb_member_id');
  final hasHash = seen.contains('ipb_pass_hash');
  if (!hasId || !hasHash) {
    return '';
  }
  return pairs.join('; ');
}
