import 'dart:async';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/jm_host_discovery.dart';
import 'package:wnacg/backend/jm_native_metadata.dart';

/// Hard budget for discovery, redirects, response bodies and all HTML routes.
const Duration defaultJmTimeout = Duration(seconds: 10);
const int defaultJmMaxRedirects = 3;
const int defaultJmMaxResponseBytes = 2 * 1024 * 1024;
const int _maxHosts = 4;
const int _maxChallengeInspectionBytes = 64 * 1024;

/// Trusted caller-supplied advertisement source, not an arbitrary URL resolver.
/// Brand syntax alone never authorizes following a redirect to a new host.
typedef JmHostProvider = Future<List<String>> Function();

const List<String> defaultJmMetadataHosts = <String>[
  '18comic.vip',
  '18comic.org',
  'jmcomic.me',
];
final RegExp _jmNumericIdPattern = RegExp(r'^[1-9]\d{0,9}$');
final RegExp _explicitJmQueryPattern = RegExp(
  r'^(?:jm|禁漫号|禁漫)\s*[:：#\-]?\s*([1-9]\d{0,9})$',
  caseSensitive: false,
);
final RegExp _albumPath = RegExp(r'^/album/([1-9]\d{0,9})/?$');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _titleSuffixPattern = RegExp(
  r'\s*(?:[-|–—_]\s*(?:禁漫天堂|18comic(?:\.\w+)?|jmcomic(?:\.\w+)?))\s*$',
  caseSensitive: false,
);
final RegExp _authorLabelPattern = RegExp(
  r'^(?:作者|author)\s*[:：]\s*', caseSensitive: false,
);
final RegExp _genericTitle = RegExp(
  r'^(?:(?:jmcomic|18comic)(?:\.[a-z]+)?|禁漫天堂(?:發布頁|发布页)?|首頁|首页|主頁|主页|搜尋|搜索|人機驗證|人机验证|home(?:page)?|welcome(?: to .*)?|search(?: results)?|(?:error\s*)?40[034](?:\b.*)?|(?:error\s*)?50[023](?:\b.*)?|not found|page not found|access denied|forbidden|service unavailable|internal server error|error|verify you are human|just a moment[.!]*)$',
  caseSensitive: false,
);

http.Client? _injectedJmClient;

/// Existing test hook. No cookies or account state are consumed by this path.
void setJmBridgeHttpClient(http.Client? client) => _injectedJmClient = client;

class JmBridgeException implements Exception {
  final String message;
  final Uri? uri;
  const JmBridgeException(this.message, {this.uri});
  @override
  String toString() => message;
}

/// UI-safe labels are selected only from types/codes, never exception text.
enum JmBridgeFailure {
  timeout('JM 查询超时，请稍后重试', true),
  network('JM 网络暂不可用，请稍后重试', true),
  denied('当前网络暂时无法查询该 JM 漫画', false),
  challenge('JM 页面需要人机验证，请手动输入标题', false),
  notFound('没有找到对应的 JM 漫画', false),
  rateLimited('JM 请求较频繁，请稍后再试', false),
  invalidId('请输入有效的数字禁漫号（JM ID）', false),
  invalidData('JM 返回的元数据暂不可用', false),
  unavailable('JM 查询暂不可用，请稍后重试', true),
  unknown('JM 标题暂时解析失败，可重试或手动输入标题。', true);

  final String label;
  final bool canRetry;
  const JmBridgeFailure(this.label, this.canRetry);
}

class JmBridgeFailureException extends JmBridgeException {
  final JmBridgeFailure failure;
  const JmBridgeFailureException(this.failure) : super('');
  @override
  String get message => failure.label;
  @override
  String toString() => message;
}

JmBridgeFailure jmBridgeFailure(Object error) {
  if (error is JmBridgeFailureException) return error.failure;
  if (error is JmBridgeChallengeException) return JmBridgeFailure.challenge;
  if (error is JmBridgeHttpException) {
    return switch (error.statusCode) {
      429 => JmBridgeFailure.rateLimited,
      401 || 403 || 451 => JmBridgeFailure.denied,
      404 || 410 => JmBridgeFailure.notFound,
      >= 500 && <= 599 => JmBridgeFailure.network,
      _ => JmBridgeFailure.unknown,
    };
  }
  if (error is JmBridgeParseException) return JmBridgeFailure.invalidData;
  if (error is JmBridgeHostNotAllowedException) return JmBridgeFailure.denied;
  if (error is JmBridgeException) return JmBridgeFailure.unknown;
  if (error is TimeoutException) return JmBridgeFailure.timeout;
  if (error is http.ClientException) return JmBridgeFailure.network;
  return JmBridgeFailure.unknown;
}

class JmBridgeHostNotAllowedException extends JmBridgeException {
  const JmBridgeHostNotAllowedException(super.message, {super.uri});
}

class JmBridgeHttpException extends JmBridgeException {
  final int statusCode;
  const JmBridgeHttpException(super.message, {required this.statusCode, super.uri});
}

class JmBridgeChallengeException extends JmBridgeException {
  final int? statusCode;
  const JmBridgeChallengeException(super.message, {this.statusCode, super.uri});
}

class JmBridgeParseException extends JmBridgeException {
  const JmBridgeParseException(super.message, {super.uri});
}

/// Metadata only: no images, chapters, pages or credentials.
class JmAlbumMetadata {
  final String jmId;
  final String title;
  final String? author;
  final Uri? sourceUri;
  const JmAlbumMetadata({
    required this.jmId, required this.title, this.author, this.sourceUri,
  });
  String get searchKeyword => title;
  @override
  bool operator ==(Object other) => identical(this, other) ||
      other is JmAlbumMetadata && jmId == other.jmId && title == other.title &&
      author == other.author && sourceUri == other.sourceUri;
  @override
  int get hashCode => Object.hash(jmId, title, author, sourceUri);
  @override
  String toString() =>
      'JmAlbumMetadata(jmId: $jmId, title: $title, author: $author, sourceUri: $sourceUri)';
}

String? parseJmId(String raw) {
  final trimmed = raw.trim();
  return _jmNumericIdPattern.hasMatch(trimmed) ? trimmed : parseExplicitJmQuery(trimmed);
}

/// Bare numbers intentionally do not match explicit queries.
String? parseExplicitJmQuery(String raw) =>
    _explicitJmQueryPattern.firstMatch(raw.trim())?.group(1);

String _normalizeAllowedHost(String host) {
  final normalized = host.trim().toLowerCase();
  if (!RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$')
          .hasMatch(normalized) || normalized.length > 253 ||
      isJmPublishPageHost(normalized)) {
    throw const JmBridgeHostNotAllowedException('JM 地址不在允许范围内');
  }
  return normalized;
}

Uri _validateAlbumUri(Uri uri, Set<String> allowed, String id) {
  if (!isSafeJmHttpsUri(uri) || !allowed.contains(uri.host) ||
      isJmPublishPageHost(uri.host)) {
    throw JmBridgeHostNotAllowedException('JM 地址不在允许范围内', uri: uri);
  }
  if (_albumPath.firstMatch(uri.path)?.group(1) != id) {
    throw JmBridgeParseException('JM 地址不是请求的漫画页面', uri: uri);
  }
  return uri;
}

String _normalizeText(String raw) => raw.replaceAll(_whitespacePattern, ' ').trim();

String _cleanTitle(String raw) {
  var title = _normalizeText(raw);
  while (title.isNotEmpty) {
    final next = title.replaceFirst(_titleSuffixPattern, '').trim();
    if (next == title) break;
    title = next;
  }
  return title;
}

String? _extractTitle(dom.Document doc) {
  for (final raw in <String?>[
    doc.querySelector('h1#book-name')?.text,
    doc.querySelector('h1[itemprop="name"]')?.text,
    doc.querySelector('h1')?.text,
    doc.querySelector('meta[property="og:title"]')?.attributes['content'],
    doc.querySelector('title')?.text,
  ]) {
    if (raw == null) continue;
    final title = _cleanTitle(raw);
    if (title.isNotEmpty) return title;
  }
  return null;
}

String? _cleanAuthor(String raw) {
  final author = _normalizeText(raw.replaceFirst(_authorLabelPattern, ''));
  if (const ['', '無', '无', 'n/a', 'unknown'].contains(author.toLowerCase())) return null;
  return author;
}

String? _extractAuthor(dom.Document doc) {
  for (final selector in const [
    '[itemprop="author"] a', '[itemprop="author"]',
    'span[data-type="author"] a', 'span[data-type="author"]',
  ]) {
    final element = doc.querySelector(selector);
    if (element == null) continue;
    final author = _cleanAuthor(element.text);
    if (author != null) return author;
  }
  for (final block in doc.querySelectorAll('.tag-block')) {
    final label = _normalizeText(block.text);
    if (!_authorLabelPattern.hasMatch(label)) continue;
    final author = _cleanAuthor(block.querySelector('a')?.text ?? label);
    if (author != null) return author;
  }
  final author = doc.querySelector('meta[name="author"]')?.attributes['content'];
  return author == null ? null : _cleanAuthor(author);
}

/// Keeps legacy standalone title/og:title parsing for offline fixtures. Network
/// parsing additionally requires album-shaped h1 or a verified album canonical.
JmAlbumMetadata parseJmAlbumMetadata(
  String html, {required String expectedId, Uri? sourceUri}
) {
  final id = parseJmId(expectedId);
  if (id == null) throw const JmBridgeFailureException(JmBridgeFailure.invalidId);
  if (isJmChallengeHtml(html)) {
    throw JmBridgeChallengeException('JM 页面需要人机验证', uri: sourceUri);
  }
  final doc = html_parser.parse(html);
  var verifiedCanonical = false;
  for (final raw in <String?>[
    ...doc.querySelectorAll('link[rel="canonical"]').map((el) => el.attributes['href']),
    ...doc.querySelectorAll('meta[property="og:url"]').map((el) => el.attributes['content']),
  ]) {
    if (raw == null) continue;
    final base = sourceUri ?? Uri.https(defaultJmMetadataHosts.first, '/album/$id/');
    final canonical = resolveJmRedirect(base, raw);
    if (canonical == null || !isSafeJmHttpsUri(canonical) ||
        isJmPublishPageHost(canonical.host) ||
        _albumPath.firstMatch(canonical.path)?.group(1) != id) {
      throw JmBridgeParseException('JM 页面与请求的漫画不匹配', uri: sourceUri);
    }
    verifiedCanonical = true;
  }
  if (sourceUri != null &&
      (!isSafeJmHttpsUri(sourceUri) || isJmPublishPageHost(sourceUri.host) ||
       _albumPath.firstMatch(sourceUri.path)?.group(1) != id)) {
    throw JmBridgeParseException('JM 页面与请求的漫画不匹配', uri: sourceUri);
  }
  final title = _extractTitle(doc);
  final hasAlbumHeading = doc.querySelector('h1#book-name, h1[itemprop="name"]') != null;
  if (title == null || _genericTitle.hasMatch(title) ||
      (sourceUri != null && !hasAlbumHeading && !verifiedCanonical)) {
    throw JmBridgeParseException('未找到有效的 JM 漫画标题', uri: sourceUri);
  }
  return JmAlbumMetadata(jmId: id, title: title,
      author: _extractAuthor(doc), sourceUri: sourceUri);
}

Future<({String body, Uri finalUri})> _cookieLessGetHtml({

  required Uri initialUri,
  required Set<String> allowedHosts,
  required Set<String> triedHosts,
  required Set<String> visitedUrls,
  required String expectedId,
  required http.Client client,
  required Duration timeout,
}) async {
  var uri = initialUri;
  final clock = Stopwatch()..start();
  for (var hop = 0; hop <= defaultJmMaxRedirects; hop++) {
    _validateAlbumUri(uri, allowedHosts, expectedId);
    if (clock.elapsed >= timeout) throw TimeoutException('JM route deadline');
    final host = uri.host.toLowerCase();
    final canonicalUrl = uri.replace(host: host).toString();
    if ((!triedHosts.contains(host) && triedHosts.length >= _maxHosts) ||
        !visitedUrls.add(canonicalUrl)) {
      throw const JmBridgeException('JM 地址已尝试，跳过重复请求');
    }
    triedHosts.add(host);
    final response = await sendJmHtmlRequest(client, uri, timeout - clock.elapsed);
    if (jmRedirectStatusCodes.contains(response.statusCode)) {
      discardJmResponse(response);
      final next = resolveJmRedirect(uri, response.headers['location']);
      if (next == null) {
        throw JmBridgeHostNotAllowedException('JM 重定向地址无效', uri: uri);
      }
      uri = next;
      continue;
    }
    if (response.statusCode == 429) {
      discardJmResponse(response);
      throw JmBridgeHttpException('JM 镜像暂时不可用',
          statusCode: response.statusCode, uri: uri);
    }
    if (hasJmChallengeHeader(response.headers)) {
      discardJmResponse(response);
      throw JmBridgeChallengeException('JM 页面需要人机验证',
          statusCode: response.statusCode, uri: uri);
    }
    if (response.statusCode != 200) {
      if (response.statusCode == 403 || response.statusCode == 503) {
        final body = await readJmHtml(response,
            timeout: timeout - clock.elapsed,
            maxBytes: _maxChallengeInspectionBytes, allowTruncation: true);
        if (isJmChallengeHtml(body)) {
          throw JmBridgeChallengeException('JM 页面需要人机验证',
              statusCode: response.statusCode, uri: uri);
        }
      } else {
        discardJmResponse(response);
      }
      throw JmBridgeHttpException('JM 镜像暂时不可用',
          statusCode: response.statusCode, uri: uri);
    }
    final body = await readJmHtml(response,
        timeout: timeout - clock.elapsed, maxBytes: defaultJmMaxResponseBytes);
    return (body: body, finalUri: uri);
  }
  throw const JmBridgeException('JM 重定向过多，已停止请求');
}

JmBridgeException _friendlyNativeError(JmNativeLookupException error) {
  final failure = switch (error.code) {
    'TIMEOUT' => JmBridgeFailure.timeout,
    'RATE_LIMITED' => JmBridgeFailure.rateLimited,
    'NOT_FOUND' => JmBridgeFailure.notFound,
    'FORBIDDEN' || 'BLOCKED' => JmBridgeFailure.denied,
    'INVALID_ID' => JmBridgeFailure.invalidId,
    'INVALID_DATA' => JmBridgeFailure.invalidData,
    _ => JmBridgeFailure.unavailable,
  };
  return JmBridgeFailureException(failure);
}

/// Android native metadata is primary in production; cookie-less HTML is a
/// bounded fallback only when the native transport is absent/unavailable.
/// Injected clients, providers and custom host lists stay HTML-only.
Future<JmAlbumMetadata> fetchJmAlbumMetadata(
  String rawId, {
  http.Client? client,
  List<String> allowedHosts = defaultJmMetadataHosts,
  JmHostProvider? hostProvider,
  Duration? timeout,
}) async {
  final clock = Stopwatch()..start();
  final id = parseJmId(rawId);
  if (id == null) throw const JmBridgeFailureException(JmBridgeFailure.invalidId);

  // Native is production-only: injected clients, providers and host overrides
  // retain deterministic HTML behavior and can never trigger a platform call.
  final useNative = client == null &&
      _injectedJmClient == null &&
      hostProvider == null &&
      identical(allowedHosts, defaultJmMetadataHosts);
  final totalBudget = timeout ??
      (useNative ? const Duration(seconds: 32) : defaultJmTimeout);
  if (totalBudget <= clock.elapsed) {
    throw const JmBridgeFailureException(JmBridgeFailure.timeout);
  }
  if (useNative) {
    final nativeBudget = totalBudget > const Duration(seconds: 32)
        ? const Duration(seconds: 32)
        : totalBudget;
    try {
      final native = await lookupJmNativeMetadata(id)
          .timeout(nativeBudget - clock.elapsed);
      if (native != null) {
        if (native.id != id) {
          throw const JmBridgeException('JM 元数据与请求的禁漫号不匹配');
        }
        return JmAlbumMetadata(
          jmId: id, title: native.title, author: native.author,
        );
      }
    } on JmNativeLookupException catch (error) {
      throw _friendlyNativeError(error);
    } on TimeoutException {
      throw const JmBridgeFailureException(JmBridgeFailure.timeout);
    }
  }

  final budget = totalBudget - clock.elapsed;
  if (budget <= Duration.zero) {
    throw const JmBridgeFailureException(JmBridgeFailure.timeout);
  }
  final htmlBudget = budget < defaultJmTimeout ? budget : defaultJmTimeout;
  final htmlStartedAt = clock.elapsed;
  final staticHosts = allowedHosts.map(_normalizeAllowedHost).toSet();
  if (staticHosts.isEmpty) {
    throw const JmBridgeHostNotAllowedException('没有可用的 JM 地址');
  }
  final injectedClient = client ?? _injectedJmClient;
  final effectiveClient = injectedClient ?? sharedJmHttpClient();
  final triedHosts = <String>{};
  final visitedUrls = <String>{};
  final challengedHosts = <String>{};
  JmBridgeException? lastError;
  JmBridgeHostNotAllowedException? unsafeRedirect;
  JmBridgeChallengeException? challenge;
  final discoveryBudget = Duration(
    microseconds: (htmlBudget.inMicroseconds ~/ 4).clamp(0, 2000000).toInt(),
  );
  final provider =
      hostProvider ??
      (identical(allowedHosts, defaultJmMetadataHosts)
          ? () => defaultJmPublishPageHostProvider(
              overrideClient: injectedClient,
            )
          : null);
  var advertised = const <String>[];
  if (provider != null && discoveryBudget > Duration.zero) {
    try {
      advertised = await Future<List<String>>.sync(
        provider,
      ).timeout(discoveryBudget);
    } catch (_) {
      // An injected provider is fallible too; reserve time for static routes.
    }
  }
  final ordered = <String>{};
  for (final raw in advertised) {
    final host = raw.trim().toLowerCase();
    if (isJmPublishPageHost(host)) continue;
    if (staticHosts.contains(host) || isValidJmDynamicHost(host)) {
      ordered.add(host);
    }
    if (ordered.length >= _maxHosts - 1) break; // Reserve a static fallback.
  }
  ordered.addAll(staticHosts);
  final candidates = ordered.take(_maxHosts).toList();
  final allowed = candidates.toSet();
  for (final host in candidates) {
    if (triedHosts.contains(host)) continue;
    final remaining = htmlBudget - (clock.elapsed - htmlStartedAt);
    if (remaining <= Duration.zero || triedHosts.length >= _maxHosts) break;
    final routesLeft = candidates.where((h) => !triedHosts.contains(h)).length;
    final routeBudget = Duration(
      microseconds: remaining.inMicroseconds ~/ routesLeft,
    );
    try {
      final response = await _cookieLessGetHtml(
        initialUri: Uri.https(host, '/album/$id/'),
        allowedHosts: allowed,
        triedHosts: triedHosts,
        visitedUrls: visitedUrls,
        expectedId: id,
        client: effectiveClient,
        timeout: routeBudget,
      );
      final metadata = parseJmAlbumMetadata(
        response.body,
        expectedId: id,
        sourceUri: response.finalUri,
      );
      if (clock.elapsed - htmlStartedAt >= htmlBudget) {
        throw TimeoutException('JM overall deadline');
      }
      return metadata;
    } on JmBridgeChallengeException catch (error) {
      challengedHosts.add(error.uri!.host);
      challenge = error;
    } on JmBridgeHttpException catch (error) {
      if (error.statusCode == 429) rethrow;
      lastError = error;
    } on JmBridgeHostNotAllowedException catch (error) {
      unsafeRedirect = error;
    } on JmBridgeException catch (error) {
      lastError = error;
    } on Exception {
      // Includes ClientException, Socket/TLS errors, timeouts and body errors.
      lastError = const JmBridgeException('JM 镜像连接失败或超时，请稍后重试');
    }
  }
  if (challengedHosts.isNotEmpty) {
    final total = triedHosts.length;
    final count = challengedHosts.length;
    throw JmBridgeChallengeException(
      count == total
          ? '已尝试 $total 个允许的 JM 域名，均返回了人机验证，已停止请求。'
          : '已尝试 $total 个允许的 JM 域名，其中 $count 个返回了人机验证，其余不可用。',
      statusCode: challenge?.statusCode, uri: challenge?.uri,
    );
  }
  throw unsafeRedirect ?? lastError ?? const JmBridgeException('JM 查询超时或暂不可用，请稍后重试');
}
