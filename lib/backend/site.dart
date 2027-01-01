import 'dart:async';
import 'dart:collection' show LinkedHashSet;
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:typed_data' show BytesBuilder;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart' show createDohAwareHttpClient;
import 'package:wnacg/backend/html_parse_runner.dart';
import 'package:wnacg/backend/html_parsing_helpers.dart';
import 'package:wnacg/basic/entities.dart';

export 'package:wnacg/backend/html_parse_runner.dart'
    show
        SiteHtmlParseRunner,
        defaultSiteHtmlIsolateOffloadBytes,
        setSiteHtmlParseRunnerForTest;

part 'site_frontend.dart';

/// Default network timeout applied to a complete site GET request (including
/// any same-origin redirects and body reading).
const Duration defaultSiteTimeout = Duration(seconds: 15);

/// Maximum number of same-origin HTTP redirects allowed per [siteGet] call.
const int defaultSiteMaxRedirects = 3;

/// Maximum response payload size (in bytes) accepted for a single [siteGet]
/// HTML or JSON response.
const int defaultSiteMaxResponseBytes = 4 * 1024 * 1024; // 4 MiB

/// Maximum number of paginated chapter pages fetched by [comicChapters].
const int defaultMaxChapterPages = 20;

/// Default desktop-like User-Agent sent for guest browsing requests.
const String defaultSiteUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Safari/537.36';

class _OriginClearanceEntry {
  final String cookie;
  final String? userAgent;

  const _OriginClearanceEntry({required this.cookie, this.userAgent});
}

final Map<String, _OriginClearanceEntry> _originClearanceStore =
    <String, _OriginClearanceEntry>{};

String _sanitizeClearanceCookieHeader(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[\r\n\x00-\x1F\x7F]'), '').trim();
  if (cleaned.isEmpty) return '';
  final parts = <String>[];
  for (final segment in cleaned.split(';')) {
    final trimmed = segment.trim();
    if (trimmed.isEmpty) continue;
    final eq = trimmed.indexOf('=');
    if (eq <= 0) continue;
    final name = trimmed.substring(0, eq).trim();
    final value = trimmed.substring(eq + 1).trim();
    if (name.isEmpty) continue;
    parts.add('$name=$value');
  }
  return parts.join('; ');
}

String? _normalizeClearanceOrigin(String origin) {
  try {
    final uri = normalizeSiteHost(origin);
    if (uri.scheme.toLowerCase() != 'https') return null;
    return uri.origin;
  } catch (_) {
    return null;
  }
}

/// Stores user-confirmed challenge clearance cookies for a single canonical
/// HTTPS origin. Never shares cookies across origins.
void setSiteClearanceCookies({
  required String origin,
  required String cookie,
  String? userAgent,
}) {
  final key = _normalizeClearanceOrigin(origin);
  if (key == null) return;
  final sanitized = _sanitizeClearanceCookieHeader(cookie);
  if (sanitized.isEmpty) {
    _originClearanceStore.remove(key);
    return;
  }
  final cleanUa = userAgent
      ?.replaceAll(RegExp(r'[\r\n\x00-\x1F\x7F]'), '')
      .trim();
  _originClearanceStore[key] = _OriginClearanceEntry(
    cookie: sanitized,
    userAgent: (cleanUa == null || cleanUa.isEmpty) ? null : cleanUa,
  );
}

/// Returns stored challenge clearance cookies for [origin], or `null` if none.
String? getSiteClearanceCookies(String origin) {
  final key = _normalizeClearanceOrigin(origin);
  if (key == null) return null;
  return _originClearanceStore[key]?.cookie;
}

/// Returns the WebView-aligned User-Agent stored with clearance cookies for
/// [origin], or `null` if none.
String? getSiteClearanceUserAgent(String origin) {
  final key = _normalizeClearanceOrigin(origin);
  if (key == null) return null;
  return _originClearanceStore[key]?.userAgent;
}

/// Clears stored challenge clearance cookies for [origin], or all origins when
/// [origin] is omitted (for test cleanup).
void clearSiteClearanceCookies([String? origin]) {
  if (origin == null) {
    _originClearanceStore.clear();
    return;
  }
  final key = _normalizeClearanceOrigin(origin);
  if (key != null) {
    _originClearanceStore.remove(key);
  }
}

const Set<int> _redirectStatusCodes = <int>{301, 302, 303, 307, 308};

const Set<String> _rankTypes = <String>{'day', 'week', 'month', 'year'};

/// Default search sort order (newest first).
const String searchSortCreateTimeDesc = 'create_time_DESC';

/// Search sort order by daily heat.
const String searchSortHeatDayDesc = 'heat_day_DESC';

/// Search sort order by weekly heat.
const String searchSortHeatWeekDesc = 'heat_week_DESC';

/// Search sort order by monthly heat.
const String searchSortHeatMonthDesc = 'heat_month_DESC';

/// Search sort order by yearly heat.
const String searchSortHeatYearDesc = 'heat_year_DESC';

/// Supported site search sort query values (`s=`).
const List<String> supportedSearchSorts = <String>[
  searchSortCreateTimeDesc,
  searchSortHeatDayDesc,
  searchSortHeatWeekDesc,
  searchSortHeatMonthDesc,
  searchSortHeatYearDesc,
];

const Set<String> _searchSortTypes = <String>{
  searchSortCreateTimeDesc,
  searchSortHeatDayDesc,
  searchSortHeatWeekDesc,
  searchSortHeatMonthDesc,
  searchSortHeatYearDesc,
};

const Set<String> _imageExtensions = <String>{
  '.webp',
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.avif',
  '.bmp',
};

const Set<String> _blockedAdHostLabels = <String>{
  'ad',
  'ads',
  'adv',
  'adservice',
  'adserver',
  'banner',
  'banners',
  'doubleclick',
  'googlesyndication',
  'googleadservices',
  'pixel',
  'promo',
  'sponsor',
  'track',
  'tracker',
  'tracking',
};

const Set<String> _blockedAdPathSegments = <String>{
  'ad',
  'ads',
  'adv',
  'advert',
  'banner',
  'banners',
  'beacon',
  'pixel',
  'promo',
  'sponsor',
  'track',
  'tracker',
  'tracking',
};

final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');
final RegExp _comicAidPathPattern = RegExp(r'^/photos-index-aid-(\d+)\.html$');
final RegExp _comicChapterSlidePathPattern = RegExp(
  r'^/photos-slide-aid-(\d+)(?:-sid-(\d+))?\.html$',
);
final RegExp _explicitWnacgAidPattern = RegExp(
  r'^(?:wnacg\s*)?aid[-:\s]?(\d+)$',
  caseSensitive: false,
);

/// Extracts a positive WNACG comic `aid` from a full URL, scheme-less path,
/// or explicit `aid-<id>` token while ignoring any pasted mirror hostname,
/// query parameters, or fragments.
///
/// Returns `null` for bare numbers, zero/negative IDs, or non-comic URLs.
int? parseWnacgComicId(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }

  final explicit = _explicitWnacgAidPattern.firstMatch(trimmed);
  if (explicit != null) {
    final parsed = int.tryParse(explicit.group(1)!);
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  String? candidatePath;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return null;
    }
    candidatePath = uri.path;
  } else {
    final withoutFragment = trimmed.split('#').first;
    final withoutQuery = withoutFragment.split('?').first.trim();
    if (withoutQuery.isEmpty) {
      return null;
    }
    if (withoutQuery.startsWith('/')) {
      candidatePath = withoutQuery;
    } else if (withoutQuery.contains('/')) {
      final slashIndex = withoutQuery.indexOf('/');
      candidatePath = withoutQuery.substring(slashIndex);
    } else if (withoutQuery.startsWith('photos-')) {
      candidatePath = '/$withoutQuery';
    }
  }

  if (candidatePath == null || candidatePath.isEmpty) {
    return null;
  }
  final normalizedPath = candidatePath.startsWith('/')
      ? candidatePath
      : '/$candidatePath';
  final match =
      _comicAidPathPattern.firstMatch(normalizedPath) ??
      _comicChapterSlidePathPattern.firstMatch(normalizedPath);
  if (match == null) {
    return null;
  }
  final parsed = int.tryParse(match.group(1)!);
  return (parsed != null && parsed > 0) ? parsed : null;
}

final RegExp _pageInPathPattern = RegExp(r'-page-(\d+)(?:-|\.)');
final RegExp _seriesPagePlaceholderPattern = RegExp(
  r'\[#page#\]|%5b%23page%23%5d',
  caseSensitive: false,
);
final RegExp _tagPathPattern = RegExp(
  r'^/albums-index-(?:page-\d+-)?tag-.+\.html$',
);
final RegExp _descriptionPrefixPattern = RegExp(r'^(?:簡介|简介)\s*[：:]\s*');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _initDataCallPattern = RegExp(r'\bmReader\s*\.\s*initData\s*\(');

http.Client? _injectedClient;
http.Client? _defaultClient;

/// Base exception for site request and parsing failures.
class SiteException implements Exception {
  final String message;
  final Uri? uri;

  const SiteException(this.message, {this.uri});

  @override
  String toString() =>
      uri == null ? 'SiteException: $message' : 'SiteException($uri): $message';
}

/// Exception thrown when a site request receives a non-2xx HTTP response.
class SiteHttpException extends SiteException {
  final int statusCode;
  final Duration? retryAfter;

  const SiteHttpException(
    super.message, {
    required this.statusCode,
    this.retryAfter,
    super.uri,
  });

  @override
  String toString() =>
      'SiteHttpException($statusCode${uri == null ? '' : ', $uri'}): $message';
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

/// Exception thrown when a request or redirect attempts to escape the active
/// site origin or downgrade from HTTPS to HTTP.
class SiteCrossOriginException extends SiteException {
  final Uri targetUri;

  const SiteCrossOriginException(
    super.message, {
    required this.targetUri,
    super.uri,
  });

  @override
  String toString() =>
      'SiteCrossOriginException(${uri ?? ''} -> $targetUri): $message';
}

/// Exception thrown when a site request exceeds its configured timeout.
class SiteTimeoutException extends SiteException implements TimeoutException {
  @override
  final Duration? duration;

  const SiteTimeoutException(super.message, {this.duration, super.uri});

  @override
  String toString() =>
      'SiteTimeoutException(${duration ?? ''}${uri == null ? '' : ', $uri'}): '
      '$message';
}

/// Exception thrown when the site responds with an anti-bot/WAF challenge page
/// instead of comic content.
class SiteChallengeException extends SiteException {
  const SiteChallengeException(super.message, {super.uri});

  @override
  String toString() => uri == null
      ? 'SiteChallengeException: $message'
      : 'SiteChallengeException($uri): $message';
}

/// Exception thrown when response HTML or script structure does not match
/// expected site markup, preventing silent empty fallbacks.
class SiteParseException extends SiteException {
  const SiteParseException(super.message, {super.uri});
}

/// Decoded response returned by [siteGet].
class SiteResponse {
  final Uri uri;
  final int statusCode;
  final String body;
  final Map<String, String> headers;

  const SiteResponse({
    required this.uri,
    required this.statusCode,
    required this.body,
    required this.headers,
  });
}

/// Result of a search listing request, including same-origin pagination cursor
/// tokens (`c=`) extracted from `.paginator` for deep pagination beyond page 10.
class SearchComicResult {
  final FetchComicResult page;
  final Map<int, String> pageCursors;
  final String sort;

  const SearchComicResult({
    required this.page,
    this.pageCursors = const <int, String>{},
    this.sort = searchSortCreateTimeDesc,
  });
}

/// Combined metadata and chapter list parsed from a single comic detail fetch.
class ComicDetailResult {
  final ComicInfoResult info;
  final FetchComicResult chapters;
  final ComicPreviewResult? preview;

  const ComicDetailResult({
    required this.info,
    required this.chapters,
    this.preview,
  });
}

/// Parsed payload from the public chapters JSON endpoint
/// (`GET /?ctl=photos&act=chapters&sid=<id>`).
class ComicChaptersJsonResult {
  final List<ComicSimple> chapters;
  final int? total;

  const ComicChaptersJsonResult({required this.chapters, this.total});
}

/// Sets a shared [http.Client] override used when individual calls omit
/// `client`. Passing `null` restores the default internal client.
///
/// The caller retains ownership of any injected [client].
void setSiteHttpClient(http.Client? client) {
  _injectedClient = client;
}

/// Closes and discards the internally created default [http.Client], if any.
/// Does not close a client injected via [setSiteHttpClient].
void closeSiteHttpClient() {
  _defaultClient?.close();
  _defaultClient = null;
}

http.Client _resolveClient(http.Client? override) {
  if (override != null) {
    return override;
  }
  final injected = _injectedClient;
  if (injected != null) {
    return injected;
  }
  return _defaultClient ??= createDohAwareHttpClient();
}

/// Validates and normalizes a configured site [host] into an origin [Uri]
/// without trailing path, query, fragment, or userInfo.
Uri normalizeSiteHost(String host) {
  final trimmed = host.trim();
  if (trimmed.isEmpty ||
      _controlCharPattern.hasMatch(trimmed) ||
      _whitespacePattern.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    throw SiteException('Invalid site host: "$host"');
  }

  final Uri? parsed;
  if (trimmed.contains('://')) {
    parsed = Uri.tryParse(trimmed);
  } else {
    if (trimmed.contains(':')) {
      throw SiteException('Invalid site host scheme: "$host"');
    }
    parsed = Uri.tryParse('https://$trimmed');
  }

  if (parsed == null) {
    throw SiteException('Invalid site host URI: "$host"');
  }
  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    throw SiteException('Unsupported site host scheme "$scheme".', uri: parsed);
  }
  if (parsed.host.isEmpty ||
      parsed.userInfo.isNotEmpty ||
      parsed.hasQuery ||
      parsed.hasFragment) {
    throw SiteException('Site host must be a plain origin.', uri: parsed);
  }
  if (parsed.path.isNotEmpty && parsed.path != '/') {
    throw SiteException(
      'Site host must not include a path: "${parsed.path}".',
      uri: parsed,
    );
  }

  return Uri(
    scheme: scheme,
    host: parsed.host.toLowerCase(),
    port: parsed.hasPort ? parsed.port : null,
  );
}

/// Performs a reusable HTTP GET against [host] and relative [path] with a
/// hard timeout and strict same-origin redirect enforcement.
///
/// Cross-origin redirects, external schemes, and HTTPS-to-HTTP downgrades are
/// rejected with [SiteCrossOriginException] before any request is sent to the
/// redirect target.
Future<SiteResponse> siteGet({
  required String host,
  required String path,
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
  Duration timeout = defaultSiteTimeout,
  int maxRedirects = defaultSiteMaxRedirects,
  int maxResponseBytes = defaultSiteMaxResponseBytes,
  http.Client? client,
}) async {
  if (timeout <= Duration.zero) {
    throw ArgumentError.value(timeout, 'timeout', 'must be positive');
  }
  if (maxRedirects < 0) {
    throw ArgumentError.value(maxRedirects, 'maxRedirects', 'must be >= 0');
  }
  if (maxResponseBytes <= 0) {
    throw ArgumentError.value(
      maxResponseBytes,
      'maxResponseBytes',
      'must be positive',
    );
  }

  final baseUri = normalizeSiteHost(host);
  if (path.isEmpty ||
      !path.startsWith('/') ||
      path.startsWith('//') ||
      path.contains('\\') ||
      _controlCharPattern.hasMatch(path) ||
      _whitespacePattern.hasMatch(path)) {
    throw SiteException('Invalid relative site path: "$path"', uri: baseUri);
  }

  final parsedPath = Uri.tryParse(path);
  if (parsedPath == null || parsedPath.hasScheme || parsedPath.hasAuthority) {
    throw SiteException('Site path must be relative: "$path"', uri: baseUri);
  }

  var currentUri = baseUri.resolveUri(parsedPath);
  if (queryParameters != null && queryParameters.isNotEmpty) {
    final mergedQuery = <String, String>{
      ...currentUri.queryParameters,
      ...queryParameters,
    };
    currentUri = currentUri.replace(queryParameters: mergedQuery);
  }

  if (!isAllowedSameOrigin(baseUri, currentUri)) {
    throw SiteCrossOriginException(
      'Resolved request URI escaped the configured site origin.',
      uri: baseUri,
      targetUri: currentUri,
    );
  }

  final clearance = baseUri.scheme.toLowerCase() == 'https'
      ? _originClearanceStore[baseUri.origin]
      : null;
  final defaultHeaders = <String, String>{
    'User-Agent': clearance?.userAgent ?? defaultSiteUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'Referer': '${baseUri.origin}/',
  };
  if (clearance != null && clearance.cookie.isNotEmpty) {
    defaultHeaders['Cookie'] = clearance.cookie;
  }
  final requestHeaders = _mergeHeaders(defaultHeaders, headers);

  final httpClient = _resolveClient(client);
  final deadline = DateTime.now().add(timeout);
  final visited = <String>{currentUri.toString()};

  for (var redirectCount = 0; ; redirectCount++) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw SiteTimeoutException(
        'Site request timed out after ${timeout.inMilliseconds}ms.',
        duration: timeout,
        uri: currentUri,
      );
    }

    final abortCompleter = Completer<void>();
    void abortRequest() {
      if (!abortCompleter.isCompleted) {
        abortCompleter.complete();
      }
    }

    final request =
        http.AbortableRequest(
            'GET',
            currentUri,
            abortTrigger: abortCompleter.future,
          )
          ..followRedirects = false
          ..maxRedirects = 0;
    request.headers.addAll(requestHeaders);

    var timedOut = false;
    final sendFuture = httpClient.send(request);
    final http.StreamedResponse streamed;
    try {
      streamed = await sendFuture.timeout(
        remaining,
        onTimeout: () {
          timedOut = true;
          abortRequest();
          unawaited(
            sendFuture.then((lateResponse) {
              _cancelByteStream(lateResponse.stream);
            }, onError: (Object _) {}),
          );
          throw TimeoutException(
            'Site request timed out after ${timeout.inMilliseconds}ms.',
            timeout,
          );
        },
      );
    } on TimeoutException {
      throw SiteTimeoutException(
        'Site request timed out after ${timeout.inMilliseconds}ms.',
        duration: timeout,
        uri: currentUri,
      );
    } on http.RequestAbortedException {
      if (timedOut) {
        throw SiteTimeoutException(
          'Site request timed out after ${timeout.inMilliseconds}ms.',
          duration: timeout,
          uri: currentUri,
        );
      }
      rethrow;
    }

    if (_redirectStatusCodes.contains(streamed.statusCode)) {
      _cancelByteStream(streamed.stream);
      final location = _findHeaderCaseInsensitive(streamed.headers, 'location');
      if (location == null || location.trim().isEmpty) {
        throw SiteHttpException(
          'Redirect response missing Location header.',
          statusCode: streamed.statusCode,
          uri: currentUri,
        );
      }

      final trimmedLocation = location.trim();
      if (_controlCharPattern.hasMatch(trimmedLocation) ||
          trimmedLocation.contains('\\')) {
        throw SiteCrossOriginException(
          'Blocked malformed redirect Location header.',
          uri: currentUri,
          targetUri: currentUri,
        );
      }

      final parsedLocation = Uri.tryParse(trimmedLocation);
      if (parsedLocation == null) {
        throw SiteCrossOriginException(
          'Blocked unparseable redirect Location header.',
          uri: currentUri,
          targetUri: currentUri,
        );
      }

      final nextUri = currentUri.resolveUri(parsedLocation);
      if (!isAllowedSameOrigin(baseUri, nextUri)) {
        throw SiteCrossOriginException(
          'Blocked cross-origin or unsafe redirect.',
          uri: currentUri,
          targetUri: nextUri,
        );
      }

      if (redirectCount >= maxRedirects) {
        throw SiteException(
          'Exceeded maximum same-origin redirects ($maxRedirects).',
          uri: nextUri,
        );
      }
      if (!visited.add(nextUri.toString())) {
        throw SiteException('Detected redirect loop.', uri: nextUri);
      }

      currentUri = nextUri;
      continue;
    }

    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      final retryAfter = _parseRetryAfterHeader(
        streamed.headers['retry-after'],
      );
      abortRequest();
      _cancelByteStream(streamed.stream);
      throw SiteHttpException(
        'Unexpected HTTP status ${streamed.statusCode}.',
        statusCode: streamed.statusCode,
        retryAfter: retryAfter,
        uri: currentUri,
      );
    }

    final declaredLength = _declaredContentLength(streamed);
    if (declaredLength != null && declaredLength > maxResponseBytes) {
      abortRequest();
      _cancelByteStream(streamed.stream);
      throw SiteException(
        'Site response content length ($declaredLength bytes) exceeds '
        'maximum allowed size ($maxResponseBytes bytes).',
        uri: currentUri,
      );
    }

    final bodyBytes = await _readSiteResponseBytes(
      streamed.stream,
      deadline: deadline,
      totalTimeout: timeout,
      maxBytes: maxResponseBytes,
      uri: currentUri,
      onAbort: abortRequest,
    );
    final body = utf8.decode(bodyBytes, allowMalformed: true);
    return SiteResponse(
      uri: currentUri,
      statusCode: streamed.statusCode,
      body: body,
      headers: Map<String, String>.unmodifiable(streamed.headers),
    );
  }
}

void _cancelByteStream(http.ByteStream stream) {
  try {
    final sub = stream.listen(
      (_) {},
      onError: (Object _) {},
      cancelOnError: true,
    );
    unawaited(sub.cancel().catchError((Object _) {}));
  } catch (_) {}
}

int? _declaredContentLength(http.StreamedResponse response) {
  final direct = response.contentLength;
  if (direct != null && direct >= 0) {
    return direct;
  }
  final header = _findHeaderCaseInsensitive(response.headers, 'content-length');
  if (header == null) {
    return null;
  }
  final parsed = int.tryParse(header.trim());
  return (parsed != null && parsed >= 0) ? parsed : null;
}

Future<List<int>> _readSiteResponseBytes(
  http.ByteStream stream, {
  required DateTime deadline,
  required Duration totalTimeout,
  required int maxBytes,
  required Uri uri,
  required void Function() onAbort,
}) async {
  final remaining = deadline.difference(DateTime.now());
  if (remaining <= Duration.zero) {
    onAbort();
    _cancelByteStream(stream);
    throw SiteTimeoutException(
      'Site request timed out after ${totalTimeout.inMilliseconds}ms.',
      duration: totalTimeout,
      uri: uri,
    );
  }

  final builder = BytesBuilder(copy: false);
  final completer = Completer<List<int>>();
  StreamSubscription<List<int>>? sub;
  Timer? timer;
  var finished = false;

  void fail(Object error, StackTrace stackTrace, {bool abort = false}) {
    if (finished) {
      return;
    }
    finished = true;
    timer?.cancel();
    final activeSub = sub;
    sub = null;
    if (activeSub != null) {
      unawaited(activeSub.cancel().catchError((Object _) {}));
    }
    if (abort) {
      onAbort();
    }
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }

  timer = Timer(remaining, () {
    fail(
      SiteTimeoutException(
        'Site request timed out after ${totalTimeout.inMilliseconds}ms.',
        duration: totalTimeout,
        uri: uri,
      ),
      StackTrace.current,
      abort: true,
    );
  });

  sub = stream.listen(
    (chunk) {
      if (finished) {
        return;
      }
      if (builder.length + chunk.length > maxBytes) {
        fail(
          SiteException(
            'Site response exceeded maximum allowed size ($maxBytes bytes).',
            uri: uri,
          ),
          StackTrace.current,
          abort: true,
        );
        return;
      }
      builder.add(chunk);
    },
    onError: (Object error, StackTrace stackTrace) {
      fail(error, stackTrace);
    },
    onDone: () {
      if (finished) {
        return;
      }
      finished = true;
      timer?.cancel();
      sub = null;
      if (!completer.isCompleted) {
        completer.complete(builder.takeBytes());
      }
    },
    cancelOnError: true,
  );

  if (finished) {
    final activeSub = sub;
    sub = null;
    if (activeSub != null) {
      unawaited(activeSub.cancel().catchError((Object _) {}));
    }
  }

  return completer.future;
}

/// Fetches a paginated comic listing for all comics, a category (`cate`), or
/// a tag (`tag`).
Future<FetchComicResult> fetchComic({
  required String host,
  required String filterName,
  required String filterValue,
  required int pageNumber,
  http.Client? client,
}) async {
  _requireValidPageNumber(pageNumber);

  final trimmedFilterName = filterName.trim();
  final trimmedFilterValue = filterValue.trim();
  final path = _buildFetchComicPath(
    filterName: filterName,
    filterValue: filterValue,
    pageNumber: pageNumber,
  );
  final response = await siteGet(host: host, path: path, client: client);
  final baseUri = normalizeSiteHost(host);
  final isTagFilter = trimmedFilterName == 'tag';
  final result = await runSiteHtmlParse(
    _parseComicListTask,
    _ComicListParseRequest(
      html: response.body,
      baseUri: baseUri,
      pageNumber: pageNumber,
      requestUri: response.uri,
      includeListedDate: isTagFilter,
      expectedTag: isTagFilter ? trimmedFilterValue : null,
    ),
    html: response.body,
  );
  _registerObservedComicCovers(result.comics);
  return result;
}

/// Searches comics by [query] with pagination, optional [sort] (`s=`), and
/// optional deep-pagination [cursor] (`c=`), returning both the page result and
/// same-origin pagination cursors extracted from `.paginator`.
Future<SearchComicResult> searchComicPage({
  required String host,
  required String query,
  required int pageNumber,
  String sort = searchSortCreateTimeDesc,
  String? cursor,
  http.Client? client,
}) async {
  _requireValidPageNumber(pageNumber);
  final trimmedQuery = query.trim();
  if (trimmedQuery.isEmpty) {
    throw ArgumentError.value(query, 'query', 'must not be empty');
  }

  final normalizedSort = sort.trim();
  if (!_searchSortTypes.contains(normalizedSort)) {
    throw ArgumentError.value(
      sort,
      'sort',
      'Unsupported search sort; expected one of ${supportedSearchSorts.join(', ')}',
    );
  }

  final normalizedCursor = _normalizeSearchCursor(cursor);

  final params = <String, String>{
    'q': trimmedQuery,
    'f': '_all',
    's': normalizedSort,
    'syn': 'yes',
    if (pageNumber > 1) 'p': '$pageNumber',
    if (pageNumber > 1 && normalizedCursor != null) 'c': normalizedCursor,
  };

  final response = await siteGet(
    host: host,
    path: '/search/',
    queryParameters: params,
    client: client,
  );
  final baseUri = normalizeSiteHost(host);
  final result = await runSiteHtmlParse(
    _parseSearchComicListTask,
    _SearchComicListParseRequest(
      html: response.body,
      baseUri: baseUri,
      pageNumber: pageNumber,
      requestUri: response.uri,
      sort: normalizedSort,
    ),
    html: response.body,
  );
  _registerObservedComicCovers(result.page.comics);
  return result;
}

/// Searches comics by [query] with pagination and optional [sort]/[cursor].
Future<FetchComicResult> searchComic({
  required String host,
  required String query,
  required int pageNumber,
  String sort = searchSortCreateTimeDesc,
  String? cursor,
  http.Client? client,
}) async {
  final result = await searchComicPage(
    host: host,
    query: query,
    pageNumber: pageNumber,
    sort: sort,
    cursor: cursor,
    client: client,
  );
  return result.page;
}

/// Fetches a ranking comic listing where [query] is `day`, `week`, `month`, or
/// `year`, with an optional validated numeric [category] id.
Future<FetchComicResult> rankComic({
  required String host,
  required String query,
  required int pageNumber,
  String? category,
  http.Client? client,
}) async {
  _requireValidPageNumber(pageNumber);
  final rankType = query.trim().toLowerCase();
  if (!_rankTypes.contains(rankType)) {
    throw ArgumentError.value(
      query,
      'query',
      'Unsupported rank type; expected day, week, month, or year',
    );
  }

  final normalizedCategory = category?.trim() ?? '';
  if (normalizedCategory.isNotEmpty &&
      !_digitsOnlyPattern.hasMatch(normalizedCategory)) {
    throw ArgumentError.value(
      category,
      'category',
      'Category id must be numeric',
    );
  }

  final cateSegment = normalizedCategory.isEmpty
      ? 'cate'
      : 'cate-$normalizedCategory';
  final path = pageNumber == 1
      ? '/albums-favorite_ranking-type-$rankType-$cateSegment.html'
      : '/albums-favorite_ranking-page-$pageNumber-type-$rankType-$cateSegment.html';

  final response = await siteGet(host: host, path: path, client: client);
  final baseUri = normalizeSiteHost(host);
  final result = await runSiteHtmlParse(
    _parseComicListTask,
    _ComicListParseRequest(
      html: response.body,
      baseUri: baseUri,
      pageNumber: pageNumber,
      requestUri: response.uri,
    ),
    html: response.body,
  );
  _registerObservedComicCovers(result.comics);
  return result;
}

/// Fetches comic metadata (`.uwconn`) and uploader info (`.uwuinfo`) from
/// `/photos-index-aid-<id>.html`.
Future<ComicInfoResult> comicInfo({
  required String host,
  required int id,
  http.Client? client,
}) async {
  _requireValidComicId(id);

  final response = await siteGet(
    host: host,
    path: '/photos-index-aid-$id.html',
    client: client,
  );
  final baseUri = normalizeSiteHost(host);
  return runSiteHtmlParse(
    _parseComicInfoTask,
    _ComicInfoParseRequest(
      html: response.body,
      baseUri: baseUri,
      requestUri: response.uri,
    ),
    html: response.body,
  );
}

class _ComicListParseRequest {
  final String html;
  final Uri baseUri;
  final int pageNumber;
  final Uri? requestUri;
  final bool includeListedDate;
  final String? expectedTag;

  const _ComicListParseRequest({
    required this.html,
    required this.baseUri,
    required this.pageNumber,
    required this.requestUri,
    this.includeListedDate = false,
    this.expectedTag,
  });
}

FetchComicResult _parseComicListTask(_ComicListParseRequest request) {
  return parseComicListHtml(
    request.html,
    baseUri: request.baseUri,
    pageNumber: request.pageNumber,
    requestUri: request.requestUri,
    includeListedDate: request.includeListedDate,
    expectedTag: request.expectedTag,
  );
}

class _SearchComicListParseRequest {
  final String html;
  final Uri baseUri;
  final int pageNumber;
  final Uri? requestUri;
  final String sort;

  const _SearchComicListParseRequest({
    required this.html,
    required this.baseUri,
    required this.pageNumber,
    required this.requestUri,
    required this.sort,
  });
}

SearchComicResult _parseSearchComicListTask(
  _SearchComicListParseRequest request,
) {
  return parseSearchComicListHtml(
    request.html,
    baseUri: request.baseUri,
    pageNumber: request.pageNumber,
    requestUri: request.requestUri,
    sort: request.sort,
  );
}

class _ComicInfoParseRequest {
  final String html;
  final Uri baseUri;
  final Uri? requestUri;

  const _ComicInfoParseRequest({
    required this.html,
    required this.baseUri,
    required this.requestUri,
  });
}

ComicInfoResult _parseComicInfoTask(_ComicInfoParseRequest request) {
  return parseComicInfoHtml(
    request.html,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
  );
}

class _SrPubMetadata {
  final bool hasSrPub;
  final int? expectedTotal;
  final String? rawPageUrlTemplate;

  const _SrPubMetadata({
    required this.hasSrPub,
    required this.expectedTotal,
    required this.rawPageUrlTemplate,
  });
}

class _ComicDetailFirstPageParseRequest {
  final String html;
  final int comicId;
  final Uri baseUri;
  final Uri requestUri;

  const _ComicDetailFirstPageParseRequest({
    required this.html,
    required this.comicId,
    required this.baseUri,
    required this.requestUri,
  });
}

class _ComicDetailFirstPageParseResult {
  final ComicInfoResult info;
  final FetchComicResult firstPageChapters;
  final _SrPubMetadata srPub;
  final ComicPreviewResult initialPreview;

  const _ComicDetailFirstPageParseResult({
    required this.info,
    required this.firstPageChapters,
    required this.srPub,
    required this.initialPreview,
  });
}

class _ComicChaptersFirstPageParseRequest {
  final String html;
  final int comicId;
  final Uri baseUri;
  final Uri requestUri;

  const _ComicChaptersFirstPageParseRequest({
    required this.html,
    required this.comicId,
    required this.baseUri,
    required this.requestUri,
  });
}

class _ComicChaptersFirstPageParseResult {
  final FetchComicResult firstPageChapters;
  final _SrPubMetadata srPub;

  const _ComicChaptersFirstPageParseResult({
    required this.firstPageChapters,
    required this.srPub,
  });
}

class _ComicChaptersPageParseRequest {
  final String html;
  final int comicId;
  final Uri baseUri;
  final Uri requestUri;
  final int pageNumber;

  const _ComicChaptersPageParseRequest({
    required this.html,
    required this.comicId,
    required this.baseUri,
    required this.requestUri,
    required this.pageNumber,
  });
}

_SrPubMetadata _parseSrPubMetadata(dom.Document document) {
  final srPub = document.querySelector('#sr_pub');
  final hasSrPub = srPub != null;
  final dataTotalRaw = srPub?.attributes['data-total']?.trim();
  final parsedDataTotal = dataTotalRaw == null
      ? null
      : int.tryParse(dataTotalRaw);
  final expectedTotal = (parsedDataTotal != null && parsedDataTotal > 0)
      ? parsedDataTotal
      : null;
  final rawPageUrlTemplate = srPub?.attributes['data-pageurl']?.trim();
  return _SrPubMetadata(
    hasSrPub: hasSrPub,
    expectedTotal: expectedTotal,
    rawPageUrlTemplate: rawPageUrlTemplate,
  );
}

_ComicDetailFirstPageParseResult _parseComicDetailFirstPageTask(
  _ComicDetailFirstPageParseRequest request,
) {
  _ensureNotBlankOrChallenge(request.html, requestUri: request.requestUri);
  final document = html_parser.parse(request.html);
  final info = _parseComicInfoDocument(
    document,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
  );
  final firstPageChapters = _parseComicChaptersDocument(
    document,
    comicId: request.comicId,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
  );
  final srPub = _parseSrPubMetadata(document);
  final initialPreview = _detailPreviewMetadata(
    document,
    comicId: request.comicId,
    baseUri: request.baseUri,
    chapterCount: firstPageChapters.comics.length,
  );
  return _ComicDetailFirstPageParseResult(
    info: info,
    firstPageChapters: firstPageChapters,
    srPub: srPub,
    initialPreview: initialPreview,
  );
}

_ComicChaptersFirstPageParseResult _parseComicChaptersFirstPageTask(
  _ComicChaptersFirstPageParseRequest request,
) {
  _ensureNotBlankOrChallenge(request.html, requestUri: request.requestUri);
  final document = html_parser.parse(request.html);
  final firstPageChapters = _parseComicChaptersDocument(
    document,
    comicId: request.comicId,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
  );
  final srPub = _parseSrPubMetadata(document);
  return _ComicChaptersFirstPageParseResult(
    firstPageChapters: firstPageChapters,
    srPub: srPub,
  );
}

FetchComicResult _parseComicChaptersPageTask(
  _ComicChaptersPageParseRequest request,
) {
  return parseComicChaptersHtml(
    request.html,
    comicId: request.comicId,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
    pageNumber: request.pageNumber,
  );
}

/// Fetches both comic metadata and optional series chapters starting from a
/// single GET to `/photos-index-aid-<id>.html`.
///
/// For standalone comics and single-page series whose first HTML page already
/// contains all chapters, no extra network request is issued. For multi-page
/// series (`#sr_pub`), prefers the public chapters JSON endpoint
/// (`GET /?ctl=photos&act=chapters&sid=<id>`) and falls back to HTML chapter
/// pagination without silently dropping chapters.
Future<ComicDetailResult> comicDetail({
  required String host,
  required int id,
  int maxPages = defaultMaxChapterPages,
  http.Client? client,
}) async {
  _requireValidComicId(id);
  if (maxPages < 1) {
    throw ArgumentError.value(maxPages, 'maxPages', 'must be >= 1');
  }

  final firstResponse = await siteGet(
    host: host,
    path: '/photos-index-aid-$id.html',
    client: client,
  );
  final baseUri = normalizeSiteHost(host);
  final parsedFirstPage = await runSiteHtmlParse(
    _parseComicDetailFirstPageTask,
    _ComicDetailFirstPageParseRequest(
      html: firstResponse.body,
      comicId: id,
      baseUri: baseUri,
      requestUri: firstResponse.uri,
    ),
    html: firstResponse.body,
  );
  final chapters = await _resolveComicChaptersFromFirstPage(
    host: host,
    id: id,
    firstPage: parsedFirstPage.firstPageChapters,
    srPub: parsedFirstPage.srPub,
    baseUri: baseUri,
    firstRequestUri: firstResponse.uri,
    maxPages: maxPages,
    client: client,
  );
  final preview = _reconcileDetailPreviewMetadata(
    parsedFirstPage.initialPreview,
    chapterCount: chapters.comics.length,
  );
  if (preview.coverUrl != null) {
    registerObservedSiteImageHost(preview.coverUrl!);
  }
  for (final thumb in preview.thumbnails) {
    registerObservedSiteImageHost(thumb.url);
  }
  _registerObservedComicCovers(chapters.comics);
  return ComicDetailResult(
    info: parsedFirstPage.info,
    chapters: chapters,
    preview: preview,
  );
}

/// Fetches child chapters when `/photos-index-aid-<id>.html` represents a
/// collection/series, or returns an empty list for a standalone comic.
///
/// For multi-page series (`#sr_pub`), prefers `GET /?ctl=photos&act=chapters&sid=<id>`
/// and falls back to sequential HTML pagination up to [maxPages]. Never
/// silently drops chapters when pagination is truncated or incomplete; throws
/// [SiteParseException] instead.
Future<FetchComicResult> comicChapters({
  required String host,
  required int id,
  int maxPages = defaultMaxChapterPages,
  http.Client? client,
}) async {
  _requireValidComicId(id);
  if (maxPages < 1) {
    throw ArgumentError.value(maxPages, 'maxPages', 'must be >= 1');
  }

  final firstResponse = await siteGet(
    host: host,
    path: '/photos-index-aid-$id.html',
    client: client,
  );
  final baseUri = normalizeSiteHost(host);
  final parsedFirstPage = await runSiteHtmlParse(
    _parseComicChaptersFirstPageTask,
    _ComicChaptersFirstPageParseRequest(
      html: firstResponse.body,
      comicId: id,
      baseUri: baseUri,
      requestUri: firstResponse.uri,
    ),
    html: firstResponse.body,
  );
  final chapters = await _resolveComicChaptersFromFirstPage(
    host: host,
    id: id,
    firstPage: parsedFirstPage.firstPageChapters,
    srPub: parsedFirstPage.srPub,
    baseUri: baseUri,
    firstRequestUri: firstResponse.uri,
    maxPages: maxPages,
    client: client,
  );
  _registerObservedComicCovers(chapters.comics);
  return chapters;
}

Future<FetchComicResult> _resolveComicChaptersFromFirstPage({
  required String host,
  required int id,
  required FetchComicResult firstPage,
  required _SrPubMetadata srPub,
  required Uri baseUri,
  required Uri firstRequestUri,
  required int maxPages,
  http.Client? client,
}) async {
  final hasSrPub = srPub.hasSrPub;
  final expectedTotal = srPub.expectedTotal;

  // Standalone comic (no #sr_pub and no HTML chapters).
  if (!hasSrPub && firstPage.comics.isEmpty) {
    return firstPage;
  }

  // Single-page series whose first HTML response already contains every chapter.
  final firstPageComplete =
      firstPage.comics.isNotEmpty &&
      firstPage.maxPage <= 1 &&
      (expectedTotal == null || firstPage.comics.length >= expectedTotal);
  if (firstPageComplete) {
    return firstPage;
  }

  final fallbackCovers = <int, String>{
    for (final c in firstPage.comics)
      if (c.cover.isNotEmpty) c.id: c.cover,
  };

  // Prefer the lightweight public chapters JSON endpoint when #sr_pub indicates
  // a series requiring additional chapters (e.g. >12 chapters or empty SSR list).
  if (hasSrPub) {
    final jsonChapters = await _tryFetchChaptersJson(
      host: host,
      comicId: id,
      expectedTotal: expectedTotal,
      fallbackCovers: fallbackCovers,
      client: client,
    );
    if (jsonChapters != null) {
      return FetchComicResult(
        comics: jsonChapters,
        currentPage: 1,
        maxPage: firstPage.maxPage,
      );
    }
  }

  // HTML fallback path: never silently drop chapters.
  if (firstPage.comics.isEmpty) {
    if (expectedTotal != null && expectedTotal > 0) {
      throw SiteParseException(
        'Series detail reported $expectedTotal chapter(s) but none could be '
        'loaded from HTML or chapters JSON.',
        uri: firstRequestUri,
      );
    }
    return firstPage;
  }

  if (firstPage.maxPage > maxPages) {
    throw SiteParseException(
      'Series chapter pagination requires ${firstPage.maxPage} page(s), '
      'exceeding maxPages=$maxPages; refusing to silently drop chapters.',
      uri: firstRequestUri,
    );
  }

  final rawPageUrlTemplate = srPub.rawPageUrlTemplate;
  final merged = <ComicSimple>[...firstPage.comics];
  final seenIds = merged.map((c) => c.id).toSet();

  for (var page = 2; page <= firstPage.maxPage; page++) {
    final nextPath = _buildSeriesChapterPagePath(
      comicId: id,
      pageNumber: page,
      rawPageUrlTemplate: rawPageUrlTemplate,
      baseUri: baseUri,
    );
    final pageResponse = await siteGet(
      host: host,
      path: nextPath,
      client: client,
    );
    final parsedPage = await runSiteHtmlParse(
      _parseComicChaptersPageTask,
      _ComicChaptersPageParseRequest(
        html: pageResponse.body,
        comicId: id,
        baseUri: baseUri,
        requestUri: pageResponse.uri,
        pageNumber: page,
      ),
      html: pageResponse.body,
    );

    var added = 0;
    for (final chapter in parsedPage.comics) {
      if (seenIds.add(chapter.id)) {
        merged.add(chapter);
        added++;
      }
    }
    if (added == 0) {
      if (expectedTotal != null && merged.length >= expectedTotal) {
        break;
      }
      throw SiteParseException(
        'Series chapter page $page/${firstPage.maxPage} yielded no new '
        'chapters (loaded ${merged.length}'
        '${expectedTotal == null ? '' : '/$expectedTotal'}); '
        'refusing to silently drop chapters.',
        uri: pageResponse.uri,
      );
    }
  }

  if (expectedTotal != null && merged.length < expectedTotal) {
    throw SiteParseException(
      'Series chapter pagination incomplete: loaded ${merged.length} of '
      '$expectedTotal expected chapter(s); refusing to silently drop chapters.',
      uri: firstRequestUri,
    );
  }

  return FetchComicResult(
    comics: merged,
    currentPage: firstPage.currentPage,
    maxPage: firstPage.maxPage,
  );
}

Future<List<ComicSimple>?> _tryFetchChaptersJson({
  required String host,
  required int comicId,
  required int? expectedTotal,
  required Map<int, String> fallbackCovers,
  http.Client? client,
}) async {
  try {
    final response = await siteGet(
      host: host,
      path: '/',
      queryParameters: <String, String>{
        'ctl': 'photos',
        'act': 'chapters',
        'sid': '$comicId',
      },
      headers: const <String, String>{
        'Accept': 'application/json, text/plain, */*',
      },
      client: client,
    );
    final parsed = parseComicChaptersJson(
      response.body,
      comicId: comicId,
      requestUri: response.uri,
      fallbackCovers: fallbackCovers,
    );
    var requiredCount = expectedTotal ?? 0;
    if (parsed.total != null && parsed.total! > requiredCount) {
      requiredCount = parsed.total!;
    }
    if (parsed.chapters.isEmpty) {
      return null;
    }
    if (requiredCount > 0 && parsed.chapters.length < requiredCount) {
      return null;
    }
    return parsed.chapters;
  } on SiteCrossOriginException {
    rethrow;
  } on SiteChallengeException {
    rethrow;
  } catch (_) {
    return null;
  }
}

/// Fetches and extracts comic page image URLs from `/photos-item-aid-<id>.html`
/// by strictly locating and decoding the JSON payload in `mReader.initData(...)`
/// without executing JavaScript.
///
/// When the site truncates `page_url` (e.g. moving remaining pages into `p_enc`
/// so `page_url` only holds the first 3 preview pages), fetches the full
/// plaintext list from `/photos-gallery-aid-<id>.html` (`var imglist = [...]`).
Future<ComicPagesResult> comicPages({
  required String host,
  required int id,
  http.Client? client,
}) async {
  _requireValidComicId(id);

  final response = await siteGet(
    host: host,
    path: '/photos-item-aid-$id.html',
    client: client,
  );
  final baseUri = normalizeSiteHost(host);
  final itemResult = parseComicPagesScript(
    response.body,
    baseUri: baseUri,
    requestUri: response.uri,
  );
  final payload = _extractInitDataJson(response.body);
  if (payload != null &&
      _isInitDataPageListTruncated(payload, itemResult.pages.length)) {
    final galleryResponse = await siteGet(
      host: host,
      path: '/photos-gallery-aid-$id.html',
      client: client,
    );
    final galleryResult = parseComicGalleryScript(
      galleryResponse.body,
      baseUri: baseUri,
      requestUri: galleryResponse.uri,
    );
    if (galleryResult.pages.length >= itemResult.pages.length) {
      return galleryResult;
    }
  }
  return itemResult;
}

/// Parses a comic listing HTML document (all comics, category, tag, search, or
/// ranking) into a [FetchComicResult].
///
/// Promotional/cross-origin cards and external pagination links are filtered
/// out. Abnormal or unrecognized page structures throw [SiteParseException] or
/// [SiteChallengeException] rather than returning a fake empty list.
FetchComicResult parseComicListHtml(
  String html, {
  required Uri baseUri,
  required int pageNumber,
  Uri? requestUri,
  bool isSearchPage = false,
  bool includeListedDate = false,
  String? expectedTag,
}) {
  _requireValidPageNumber(pageNumber);
  _ensureNotBlankOrChallenge(html, requestUri: requestUri ?? baseUri);

  return _parseComicListDocument(
    html_parser.parse(html),
    baseUri: baseUri,
    pageNumber: pageNumber,
    requestUri: requestUri,
    isSearchPage: isSearchPage,
    includeListedDate: includeListedDate,
    expectedTag: expectedTag,
  );
}

FetchComicResult _parseComicListDocument(
  dom.Document document, {
  required Uri baseUri,
  required int pageNumber,
  Uri? requestUri,
  bool isSearchPage = false,
  bool includeListedDate = false,
  String? expectedTag,
}) {
  final desktop = document.querySelectorAll('li.gallary_item');
  final items = desktop.isNotEmpty
      ? desktop
      : document.querySelectorAll(
          '.imgBox #classify_container > li, .imgBox ul.col_3_2 > li, .UpdateList .itemBox',
        );
  final comics = <ComicSimple>[];
  final seenIds = <int>{};

  for (final item in items) {
    final parsed = _parseComicListItem(
      item,
      baseUri: baseUri,
      includeListedDate: includeListedDate,
    );
    if (parsed == null) {
      continue;
    }
    if (seenIds.add(parsed.id)) {
      comics.add(parsed);
    }
  }

  if (comics.isEmpty) {
    if (items.isNotEmpty) {
      throw SiteParseException(
        'Found ${items.length} card element(s) but none matched '
        'valid same-origin comic card markup.',
        uri: requestUri ?? baseUri,
      );
    }
    if (!_hasRecognizedListContainer(document, isSearchPage: isSearchPage)) {
      throw SiteParseException(
        'Comic list page is missing expected list container structure.',
        uri: requestUri ?? baseUri,
      );
    }
  }

  final maxPage = _parseMaxPage(
    document,
    baseUri: baseUri,
    fallbackPage: comics.isEmpty ? 1 : pageNumber,
    hasComics: comics.isNotEmpty,
  );

  final currentPage = expectedTag == null
      ? pageNumber
      : _resolveTagListCurrentPage(
          document,
          baseUri: baseUri,
          requestUri: requestUri,
          expectedTag: expectedTag,
          requestedPage: pageNumber,
        );

  return FetchComicResult(
    comics: comics,
    currentPage: currentPage,
    maxPage: maxPage,
  );
}

/// Parses a search listing HTML document into a [SearchComicResult], including
/// same-origin pagination cursor tokens (`c=`) from `.paginator` links.
SearchComicResult parseSearchComicListHtml(
  String html, {
  required Uri baseUri,
  required int pageNumber,
  Uri? requestUri,
  String sort = searchSortCreateTimeDesc,
}) {
  _requireValidPageNumber(pageNumber);
  _ensureNotBlankOrChallenge(html, requestUri: requestUri ?? baseUri);

  final document = html_parser.parse(html);
  final page = _parseComicListDocument(
    document,
    baseUri: baseUri,
    pageNumber: pageNumber,
    requestUri: requestUri,
    isSearchPage: true,
  );
  final cursors = _parseSearchPaginatorCursors(document, baseUri: baseUri);
  return SearchComicResult(
    page: page,
    pageCursors: Map<int, String>.unmodifiable(cursors),
    sort: sort,
  );
}

/// Parses the public series chapters JSON returned by
/// `GET /?ctl=photos&act=chapters&sid=<comicId>`.
ComicChaptersJsonResult parseComicChaptersJson(
  String body, {
  required int comicId,
  Uri? requestUri,
  Map<int, String> fallbackCovers = const <int, String>{},
}) {
  _requireValidComicId(comicId);
  _ensureNotBlankOrChallenge(body, requestUri: requestUri ?? Uri());

  final dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException catch (e) {
    throw SiteParseException(
      'Invalid chapters JSON response: ${e.message}',
      uri: requestUri,
    );
  }

  if (decoded is! Map<String, dynamic>) {
    throw SiteParseException(
      'Chapters JSON payload must be an object.',
      uri: requestUri,
    );
  }

  final code = _parseJsonInt(decoded['code']);
  if (code != 0) {
    throw SiteParseException(
      'Chapters JSON returned non-zero code: ${decoded['code']}.',
      uri: requestUri,
    );
  }

  final total = _parseJsonInt(decoded['total']);
  final rawList = decoded['list'];
  if (rawList is! List) {
    throw SiteParseException(
      'Chapters JSON payload is missing a list array.',
      uri: requestUri,
    );
  }

  final chapters = <ComicSimple>[];
  final seenIds = <int>{};
  for (final item in rawList) {
    if (item is! Map) {
      continue;
    }
    final chId = _parseJsonInt(item['id']);
    if (chId == null || chId <= 0 || chId == comicId) {
      continue;
    }
    final idx = _parseJsonInt(item['idx']);
    final rawName = item['name'];
    var title = rawName is String ? cleanHtmlText(rawName) : '';
    if (title.isEmpty && idx != null && idx > 0) {
      title = '第 $idx 話';
    }
    if (title.isEmpty) {
      continue;
    }
    if (seenIds.add(chId)) {
      chapters.add(
        ComicSimple(
          id: chId,
          cover: fallbackCovers[chId] ?? '',
          title: title,
          favouriteId: 0,
        ),
      );
    }
  }

  if (total != null && total > 0 && chapters.isEmpty) {
    throw SiteParseException(
      'Chapters JSON declared total=$total but yielded no valid chapters.',
      uri: requestUri,
    );
  }

  return ComicChaptersJsonResult(
    chapters: chapters,
    total: (total != null && total >= 0) ? total : null,
  );
}

/// Parses a comic detail HTML document (`/photos-index-aid-<id>.html`) into a
/// [ComicInfoResult].
ComicInfoResult parseComicInfoHtml(
  String html, {
  required Uri baseUri,
  Uri? requestUri,
}) {
  _ensureNotBlankOrChallenge(html, requestUri: requestUri ?? baseUri);

  return _parseComicInfoDocument(
    html_parser.parse(html),
    baseUri: baseUri,
    requestUri: requestUri,
  );
}

ComicInfoResult _parseComicInfoDocument(
  dom.Document document, {
  required Uri baseUri,
  Uri? requestUri,
}) {
  final conn = document.querySelector('.uwconn');
  final uinfo = document.querySelector('.uwuinfo');
  final mobile = document.querySelector('.Introduct_Sub .sub_r');
  if (conn == null && mobile != null) {
    return _mobileDetailInfo(document, mobile, baseUri);
  }
  if (conn == null) {
    throw SiteParseException(
      'Comic detail page is missing .uwconn metadata container.',
      uri: requestUri ?? baseUri,
    );
  }

  final labels = filterVisibleComicLabels(
    conn
        .querySelectorAll('label')
        .where(
          (label) =>
              !_isHiddenDetailElement(label, conn) &&
              label.querySelector(
                    'a.btnNarrow, a.tagadd, a[onclick*="add_tags_inline"]',
                  ) ==
                  null,
        )
        .map((label) => label.text),
  );

  final tags = <String>[];
  final seenTags = <String>{};
  final tagLinks = conn.querySelectorAll('.addtags a.tagshow, a.tagshow');
  final candidateTagLinks = tagLinks.isNotEmpty
      ? tagLinks
      : conn.querySelectorAll('a[href]');
  for (final anchor in candidateTagLinks) {
    if (_isHiddenDetailElement(anchor, conn) ||
        anchor.classes.any(
          (cls) => const {'tagadd', 'btnnarrow'}.contains(cls.toLowerCase()),
        )) {
      continue;
    }
    final href = anchor.attributes['href']?.trim() ?? '';
    if (!_isSameOriginTagHref(href, baseUri: baseUri)) {
      continue;
    }
    final text = cleanHtmlText(anchor.text);
    if (text.isEmpty || text == '+' || _editTagLabel.hasMatch(text)) {
      continue;
    }
    if (seenTags.add(text)) {
      tags.add(text);
    }
  }

  final descriptionParts = <String>[];
  for (final p in conn.querySelectorAll('p')) {
    if (_isHiddenDetailElement(p, conn)) {
      continue;
    }
    var text = _extractParagraphText(p);
    text = text.replaceFirst(_descriptionPrefixPattern, '').trim();
    if (text.isNotEmpty) {
      descriptionParts.add(text);
    }
  }
  final description = descriptionParts.join('\n');

  if (labels.isEmpty && tags.isEmpty && description.isEmpty && uinfo == null) {
    throw SiteParseException(
      'Comic detail .uwconn container has no parseable metadata and .uwuinfo '
      'is absent.',
      uri: requestUri ?? baseUri,
    );
  }

  return ComicInfoResult(
    comicInfo: ComicInfo(
      labels: labels,
      tags: tags,
      description: description,
      pageCount: _extractPageCountFromLabels(labels),
      favoriteCount: _extractFavoriteCountFromLabels(labels),
    ),
    uploader: _detailUploader(uinfo, baseUri),
  );
}

/// Parses optional series/collection chapters from a comic detail HTML
/// document (`/photos-index-aid-<id>.html`).
///
/// Supports both the live site's compact series list (`.sr_compact` with
/// `/photos-slide-aid-<childId>-sid-<seriesId>.html` anchors) and thumbnail
/// grid / collection gallery cards (`.gallary_wrap li.gallary_item` pointing
/// to child chapter slide or album links).
///
/// Standalone comics (whose gallery items link to `/photos-view-id-...` and
/// whose recommendations live inside `.ar_wrap`) return an empty chapter list.
/// Abnormal HTML without `.uwconn` throws [SiteParseException].
FetchComicResult parseComicChaptersHtml(
  String html, {
  required int comicId,
  required Uri baseUri,
  Uri? requestUri,
  int pageNumber = 1,
}) {
  _requireValidComicId(comicId);
  _requireValidPageNumber(pageNumber);
  _ensureNotBlankOrChallenge(html, requestUri: requestUri ?? baseUri);

  return _parseComicChaptersDocument(
    html_parser.parse(html),
    comicId: comicId,
    baseUri: baseUri,
    requestUri: requestUri,
    pageNumber: pageNumber,
  );
}

FetchComicResult _parseComicChaptersDocument(
  dom.Document document, {
  required int comicId,
  required Uri baseUri,
  Uri? requestUri,
  int pageNumber = 1,
}) {
  if (document.querySelector('.uwconn, .Introduct_Sub .sub_r') == null) {
    throw SiteParseException(
      'Comic chapters page is missing .uwconn detail container.',
      uri: requestUri ?? baseUri,
    );
  }

  final chapters = <ComicSimple>[];
  final seenIds = <int>{};

  // 1. Check live series compact list (`.sr_compact`) and dedicated chapter
  //    containers first if present in collection HTML.
  final explicitContainers = document.querySelectorAll(
    '.sr_compact, #dv-ch-list, #chapter_list, .chapter_list, .chapters, .episode_list, .series_list',
  );
  for (final container in explicitContainers) {
    if (isInsideBlockedAdNode(container)) {
      continue;
    }
    for (final anchor in container.querySelectorAll('a[href]')) {
      final chapter = _parseChapterAnchor(
        anchor,
        parentComicId: comicId,
        baseUri: baseUri,
      );
      if (chapter != null && seenIds.add(chapter.id)) {
        chapters.add(chapter);
      }
    }
  }

  // 2. Fallback: inspect main gallery list items that point to child chapters
  //    (`/photos-slide-aid-<childId>-sid-<seriesId>.html` in series grid mode
  //    or `/photos-index-aid-<childId>.html`) rather than single-page views
  //    (`/photos-view-id-<photoId>.html`). Recommendation grids (`.ar_wrap`)
  //    are deliberately excluded.
  if (chapters.isEmpty) {
    final galleryItems = document.querySelectorAll(
      '.gallary_wrap li.gallary_item',
    );
    for (final item in galleryItems) {
      final parsed = _parseChapterGalleryItem(
        item,
        parentComicId: comicId,
        baseUri: baseUri,
      );
      if (parsed == null) {
        continue;
      }
      if (seenIds.add(parsed.id)) {
        chapters.add(parsed);
      }
    }
  }

  if (chapters.isEmpty) {
    return const FetchComicResult(
      comics: <ComicSimple>[],
      currentPage: 1,
      maxPage: 1,
    );
  }

  final pagination = _parseSeriesChapterPagination(
    document,
    baseUri: baseUri,
    fallbackPage: pageNumber,
  );

  return FetchComicResult(
    comics: chapters,
    currentPage: pagination.currentPage,
    maxPage: pagination.maxPage,
  );
}

/// Extracts and validates comic page image URLs from the JS payload returned
/// by `/photos-item-aid-<id>.html` (`mReader.initData({...});`).
///
/// Strictly extracts the JSON object literal, strips trailing commas outside
/// JSON strings, and decodes it via [jsonDecode] without evaluating JavaScript.
/// Upgrades image URLs to HTTPS while preserving query parameters such as
/// `?verify=...`.
ComicPagesResult parseComicPagesScript(
  String script, {
  required Uri baseUri,
  Uri? requestUri,
}) {
  _ensureNotBlankOrChallenge(script, requestUri: requestUri ?? baseUri);

  final payload = _extractInitDataJson(script);
  if (payload == null) {
    throw SiteParseException(
      'Unable to locate valid JSON payload in mReader.initData(...).',
      uri: requestUri ?? baseUri,
    );
  }

  final rawUrls = payload['page_url'];
  if (rawUrls is! List || rawUrls.isEmpty) {
    throw SiteParseException(
      'mReader.initData payload is missing a non-empty page_url array.',
      uri: requestUri ?? baseUri,
    );
  }

  final rawCaptions = payload['page_caption'] is List
      ? payload['page_caption'] as List
      : (payload['captions'] is List ? payload['captions'] as List : null);

  final pages = <ComicPage>[];
  for (var i = 0; i < rawUrls.length; i++) {
    final entry = rawUrls[i];
    String? rawUrl;
    var caption = '';

    if (entry is String) {
      rawUrl = entry;
      if (rawCaptions != null && i < rawCaptions.length) {
        final rawCaption = rawCaptions[i];
        if (rawCaption is String) {
          caption = cleanHtmlText(rawCaption);
        }
      }
    } else if (entry is Map) {
      final mapUrl = entry['url'];
      if (mapUrl is String) {
        rawUrl = mapUrl;
      }
      final mapCaption = entry['caption'];
      if (mapCaption is String) {
        caption = cleanHtmlText(mapCaption);
      }
    }

    if (rawUrl == null) {
      continue;
    }

    final normalized = normalizeSiteImageUrl(rawUrl, baseUri: baseUri);
    if (normalized == null) {
      continue;
    }
    registerObservedSiteImageHost(normalized);

    pages.add(ComicPage(caption: caption, url: normalized));
  }

  if (pages.isEmpty) {
    throw SiteParseException(
      'mReader.initData contained no valid HTTPS-upgradable comic image URLs.',
      uri: requestUri ?? baseUri,
    );
  }

  return ComicPagesResult(pages: pages);
}

/// Extracts and validates comic page image URLs from the JS payload returned
/// by `/photos-gallery-aid-<id>.html` (`var imglist = [{ url: ..., caption: ... }];`).
///
/// Handles both `document.writeln("...")`-wrapped responses and raw `<script>`
/// blocks without evaluating JavaScript. Upgrades image URLs to HTTPS while
/// preserving query parameters such as `?verify=...`, and filters out site
/// bookmark/theme banner assets such as `/themes/weitu/images/bg/shoucang.jpg`.
ComicPagesResult parseComicGalleryScript(
  String script, {
  required Uri baseUri,
  Uri? requestUri,
}) {
  _ensureNotBlankOrChallenge(script, requestUri: requestUri ?? baseUri);

  final rawEntries = _extractGalleryImgListEntries(script);
  if (rawEntries == null || rawEntries.isEmpty) {
    throw SiteParseException(
      'Unable to locate valid imglist array in photos-gallery response.',
      uri: requestUri ?? baseUri,
    );
  }

  final pages = <ComicPage>[];
  for (final entry in rawEntries) {
    final normalized = normalizeSiteImageUrl(entry.url, baseUri: baseUri);
    if (normalized == null || _isGalleryPromoAsset(normalized)) {
      continue;
    }
    registerObservedSiteImageHost(normalized);
    pages.add(ComicPage(caption: cleanHtmlText(entry.caption), url: normalized));
  }

  if (pages.isEmpty) {
    throw SiteParseException(
      'photos-gallery imglist contained no valid HTTPS-upgradable comic image URLs.',
      uri: requestUri ?? baseUri,
    );
  }

  return ComicPagesResult(pages: pages);
}

/// Validates and normalizes a cover or page image URL to HTTPS, preserving
/// original query parameters (e.g. `?verify=...`).
///
/// Returns `null` for non-image, non-HTTP(S), malformed, or promotional/tracker
/// URLs.
String? normalizeSiteImageUrl(String rawUrl, {required Uri baseUri}) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty ||
      _controlCharPattern.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    return null;
  }

  final lower = trimmed.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('blob:') ||
      lower.startsWith('about:') ||
      lower.startsWith('file:')) {
    return null;
  }

  final Uri? parsed;
  if (trimmed.startsWith('//')) {
    var authorityStart = 2;
    while (authorityStart < trimmed.length &&
        trimmed.codeUnitAt(authorityStart) == 0x2F /* / */ ) {
      authorityStart++;
    }
    if (authorityStart == 2) {
      parsed = Uri.tryParse('https:$trimmed');
    } else {
      final rest = trimmed.substring(authorityStart);
      final slashIndex = rest.indexOf('/');
      final authority = slashIndex > 0 ? rest.substring(0, slashIndex) : '';
      // Collapse extra leading slashes (e.g. live `.uwthumb` `////host/...`)
      // only when the leading authority looks like a dotted hostname, never
      // turning relative paths like `///data/01.webp` into fake hosts.
      parsed = authority.contains('.') ? Uri.tryParse('https://$rest') : null;
    }
  } else if (trimmed.startsWith('/')) {
    final relative = Uri.tryParse(trimmed);
    parsed = relative == null ? null : baseUri.resolveUri(relative);
  } else {
    parsed = Uri.tryParse(trimmed);
  }

  if (parsed == null) {
    return null;
  }

  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    return null;
  }
  if (parsed.host.isEmpty ||
      parsed.userInfo.isNotEmpty ||
      _whitespacePattern.hasMatch(parsed.host)) {
    return null;
  }

  if (_isBlockedAdImageUri(parsed)) {
    return null;
  }

  final pathLower = parsed.path.toLowerCase();
  if (!_hasAllowedImageExtension(pathLower)) {
    return null;
  }

  var upgraded = parsed.removeFragment();
  if (scheme == 'http') {
    // Drop explicit port 80 when upgrading to HTTPS while keeping raw query.
    upgraded = upgraded.hasPort && upgraded.port == 80
        ? upgraded.replace(scheme: 'https', port: 443)
        : upgraded.replace(scheme: 'https');
  }

  return upgraded.toString();
}

String _buildFetchComicPath({
  required String filterName,
  required String filterValue,
  required int pageNumber,
}) {
  final name = filterName.trim();
  final value = filterValue.trim();

  if (name.isEmpty) {
    return pageNumber == 1
        ? '/albums.html'
        : '/albums-index-page-$pageNumber.html';
  }

  if (name == 'cate') {
    if (value.isEmpty) {
      return pageNumber == 1
          ? '/albums.html'
          : '/albums-index-page-$pageNumber.html';
    }
    if (!_digitsOnlyPattern.hasMatch(value)) {
      throw ArgumentError.value(
        filterValue,
        'filterValue',
        'Category id must be numeric',
      );
    }
    return pageNumber == 1
        ? '/albums-index-cate-$value.html'
        : '/albums-index-page-$pageNumber-cate-$value.html';
  }

  if (name == 'tag') {
    if (value.isEmpty) {
      throw ArgumentError.value(
        filterValue,
        'filterValue',
        'Tag value must not be empty',
      );
    }
    final encoded = Uri.encodeComponent(value);
    return pageNumber == 1
        ? '/albums-index-tag-$encoded.html'
        : '/albums-index-page-$pageNumber-tag-$encoded.html';
  }

  throw ArgumentError.value(
    filterName,
    'filterName',
    'Unsupported filterName; expected "", "cate", or "tag"',
  );
}

ComicSimple? _parseComicListItem(
  dom.Element item, {
  required Uri baseUri,
  bool includeListedDate = false,
}) {
  if (isInsideBlockedAdNode(item)) {
    return null;
  }

  final mobile = !item.classes.contains('gallary_item');
  final picAnchor = item.querySelector(
    mobile ? 'a.ImgA[href], .itemImg a[href]' : '.pic_box a[href]',
  );
  if (picAnchor == null) {
    return null;
  }

  final comicId = _parseComicAidFromHref(
    picAnchor.attributes['href'],
    baseUri: baseUri,
  );
  if (comicId == null) {
    return null;
  }

  final img =
      picAnchor.querySelector('img') ?? item.querySelector('.pic_box img');
  if (img == null) {
    return null;
  }

  final rawCover = extractImgSource(img);
  if (rawCover == null) {
    return null;
  }
  final cover = normalizeSiteImageUrl(rawCover, baseUri: baseUri);
  if (cover == null) {
    return null;
  }
  registerObservedSiteImageHost(cover);

  final title = mobile && picAnchor.classes.contains('ImgA')
      ? cleanHtmlText(
          item.querySelector('a.txtA')?.text ??
              picAnchor.querySelector('span:last-child')?.text ??
              '',
        )
      : extractComicTitle(item, picAnchor: picAnchor, img: img);
  if (title.isEmpty) {
    return null;
  }

  return ComicSimple(
    id: comicId,
    cover: cover,
    title: title,
    favouriteId: 0,
    listedDate: includeListedDate ? _extractListedDate(item) : null,
    pageCount: _extractListPageCount(item),
  );
}

ComicSimple? _parseChapterGalleryItem(
  dom.Element item, {
  required int parentComicId,
  required Uri baseUri,
}) {
  if (isInsideBlockedAdNode(item)) {
    return null;
  }

  final picAnchor = item.querySelector('.pic_box a[href]');
  if (picAnchor == null) {
    return null;
  }

  final comicId = _parseChapterAidFromHref(
    picAnchor.attributes['href'],
    baseUri: baseUri,
    expectedSeriesId: parentComicId,
  );
  if (comicId == null || comicId == parentComicId) {
    return null;
  }

  final rawChId =
      item.attributes['data-chid']?.trim() ??
      picAnchor.attributes['data-chid']?.trim();
  if (rawChId != null && rawChId.isNotEmpty) {
    final dataChId = int.tryParse(rawChId);
    if (dataChId != null && dataChId > 0 && dataChId != comicId) {
      return null;
    }
  }

  final img =
      picAnchor.querySelector('img') ?? item.querySelector('.pic_box img');
  var cover = '';
  if (img != null) {
    final rawCover = extractImgSource(img);
    if (rawCover == null) {
      return null;
    }
    final normalized = normalizeSiteImageUrl(rawCover, baseUri: baseUri);
    if (normalized == null) {
      return null;
    }
    registerObservedSiteImageHost(normalized);
    cover = normalized;
  }

  final title = _extractChapterGalleryTitle(
    item,
    picAnchor: picAnchor,
    img: img,
  );
  if (title.isEmpty) {
    return null;
  }

  return ComicSimple(id: comicId, cover: cover, title: title, favouriteId: 0);
}

String _extractChapterGalleryTitle(
  dom.Element item, {
  required dom.Element picAnchor,
  required dom.Element? img,
}) {
  final infoAnchor = item.querySelector('.info .title a, .title a');
  if (infoAnchor != null) {
    final textTitle = cleanHtmlText(infoAnchor.text);
    if (textTitle.isNotEmpty) {
      return textTitle;
    }
    final attrTitle = cleanHtmlText(infoAnchor.attributes['title'] ?? '');
    if (attrTitle.isNotEmpty) {
      return attrTitle;
    }
  }
  final picTitle = cleanHtmlText(picAnchor.attributes['title'] ?? '');
  if (picTitle.isNotEmpty) {
    return picTitle;
  }
  if (img != null) {
    final altTitle = cleanHtmlText(img.attributes['alt'] ?? '');
    if (altTitle.isNotEmpty) {
      return altTitle;
    }
  }
  return cleanHtmlText(picAnchor.text);
}

ComicSimple? _parseChapterAnchor(
  dom.Element anchor, {
  required int parentComicId,
  required Uri baseUri,
}) {
  if (isInsideBlockedAdNode(anchor)) {
    return null;
  }
  final id = _parseChapterAidFromHref(
    anchor.attributes['href'],
    baseUri: baseUri,
    expectedSeriesId: parentComicId,
  );
  if (id == null || id == parentComicId) {
    return null;
  }

  final rawChId =
      (anchor.attributes['data-chid'] ?? anchor.parent?.attributes['data-chid'])
          ?.trim();
  if (rawChId != null && rawChId.isNotEmpty) {
    final dataChId = int.tryParse(rawChId);
    if (dataChId != null && dataChId > 0 && dataChId != id) {
      return null;
    }
  }

  final img = anchor.querySelector('img');
  var cover = '';
  if (img != null) {
    final rawCover = extractImgSource(img);
    if (rawCover != null) {
      final normalized = normalizeSiteImageUrl(rawCover, baseUri: baseUri);
      if (normalized != null) {
        registerObservedSiteImageHost(normalized);
        cover = normalized;
      }
    }
  }

  final visibleText = cleanHtmlText(anchor.text);
  final attrTitle = cleanHtmlText(anchor.attributes['title'] ?? '');
  final altTitle = img == null
      ? ''
      : cleanHtmlText(img.attributes['alt'] ?? '');
  final mobileChapter = anchor.parent?.parent?.id == 'dv-ch-list';
  final title = mobileChapter && attrTitle.isNotEmpty
      ? attrTitle
      : visibleText.isNotEmpty
      ? visibleText
      : (attrTitle.isNotEmpty ? attrTitle : altTitle);
  if (title.isEmpty) {
    return null;
  }

  return ComicSimple(id: id, cover: cover, title: title, favouriteId: 0);
}

int? _parseChapterAidFromHref(
  String? rawHref, {
  required Uri baseUri,
  int? expectedSeriesId,
}) {
  final resolved = resolveSameOriginHref(rawHref, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }

  final aidMatch = _comicAidPathPattern.firstMatch(resolved.path);
  if (aidMatch != null) {
    final id = int.tryParse(aidMatch.group(1)!);
    return (id != null && id > 0) ? id : null;
  }

  final slideMatch = _comicChapterSlidePathPattern.firstMatch(resolved.path);
  if (slideMatch != null) {
    final id = int.tryParse(slideMatch.group(1)!);
    if (id == null || id <= 0) {
      return null;
    }
    final rawSid = slideMatch.group(2);
    if (rawSid != null && expectedSeriesId != null) {
      final sid = int.tryParse(rawSid);
      if (sid == null || sid != expectedSeriesId) {
        return null;
      }
    }
    return id;
  }

  return null;
}

({int currentPage, int maxPage}) _parseSeriesChapterPagination(
  dom.Document document, {
  required Uri baseUri,
  required int fallbackPage,
}) {
  var currentPage = fallbackPage;
  var maxPage = fallbackPage;

  final srPub = document.querySelector('#sr_pub');
  if (srPub != null) {
    final dataPage = int.tryParse(srPub.attributes['data-page']?.trim() ?? '');
    if (dataPage != null && dataPage >= 1) {
      currentPage = dataPage;
      if (currentPage > maxPage) {
        maxPage = currentPage;
      }
    }

    final dataTotal = int.tryParse(
      srPub.attributes['data-total']?.trim() ?? '',
    );
    final dataPer = int.tryParse(srPub.attributes['data-per']?.trim() ?? '');
    if (dataTotal != null && dataTotal > 0 && dataPer != null && dataPer > 0) {
      final computedPages = (dataTotal + dataPer - 1) ~/ dataPer;
      if (computedPages > maxPage) {
        maxPage = computedPages;
      }
    }
  }

  final paginatorMax = _parseMaxPage(
    document,
    baseUri: baseUri,
    fallbackPage: currentPage,
    hasComics: true,
  );
  if (paginatorMax > maxPage) {
    maxPage = paginatorMax;
  }

  return (
    currentPage: currentPage < 1 ? 1 : currentPage,
    maxPage: maxPage < 1 ? 1 : maxPage,
  );
}

String _buildSeriesChapterPagePath({
  required int comicId,
  required int pageNumber,
  required String? rawPageUrlTemplate,
  required Uri baseUri,
}) {
  final fallback = '/photos-index-aid-$comicId-page-$pageNumber.html';
  if (rawPageUrlTemplate == null || rawPageUrlTemplate.isEmpty) {
    return fallback;
  }
  if (!_seriesPagePlaceholderPattern.hasMatch(rawPageUrlTemplate)) {
    return fallback;
  }

  final candidate = rawPageUrlTemplate.replaceAll(
    _seriesPagePlaceholderPattern,
    '$pageNumber',
  );
  final resolved = resolveSameOriginHref(candidate, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return fallback;
  }

  final expectedPattern = RegExp(
    '^/photos-index-aid-$comicId-page-$pageNumber(?:-[a-z0-9_-]+)*\\.html\$',
    caseSensitive: false,
  );
  if (!expectedPattern.hasMatch(resolved.path)) {
    return fallback;
  }
  return resolved.path;
}

int? _parseComicAidFromHref(String? rawHref, {required Uri baseUri}) {
  final resolved = resolveSameOriginHref(rawHref, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }
  final match = _comicAidPathPattern.firstMatch(resolved.path);
  if (match == null) {
    return null;
  }
  final id = int.tryParse(match.group(1)!);
  if (id == null || id <= 0) {
    return null;
  }
  return id;
}

bool _isSameOriginTagHref(String rawHref, {required Uri baseUri}) {
  final resolved = resolveSameOriginHref(rawHref, baseUri: baseUri);
  if (resolved == null) {
    return false;
  }
  return _tagPathPattern.hasMatch(resolved.path);
}

int _parseMaxPage(
  dom.Document document, {
  required Uri baseUri,
  required int fallbackPage,
  required bool hasComics,
}) {
  var maxPage = hasComics ? fallbackPage : 1;

  for (final paginator in document.querySelectorAll(
    '.paginator, .block-pagination .page',
  )) {
    for (final current in paginator.querySelectorAll('.thispage')) {
      final page = int.tryParse(cleanHtmlText(current.text));
      if (page != null && page > maxPage) {
        maxPage = page;
      }
    }

    for (final anchor in paginator.querySelectorAll('a[href]')) {
      final resolved = resolveSameOriginHref(
        anchor.attributes['href'],
        baseUri: baseUri,
      );
      if (resolved == null) {
        continue;
      }

      final textPage = int.tryParse(cleanHtmlText(anchor.text));
      if (textPage != null && textPage > maxPage) {
        maxPage = textPage;
      }

      final pathMatch = _pageInPathPattern.firstMatch(resolved.path);
      if (pathMatch != null) {
        final pathPage = int.tryParse(pathMatch.group(1)!);
        if (pathPage != null && pathPage > maxPage) {
          maxPage = pathPage;
        }
      }

      final queryPageRaw =
          resolved.queryParameters['p'] ?? resolved.queryParameters['page'];
      if (queryPageRaw != null) {
        final queryPage = int.tryParse(queryPageRaw.trim());
        if (queryPage != null && queryPage > maxPage) {
          maxPage = queryPage;
        }
      }
    }
  }

  return maxPage < 1 ? 1 : maxPage;
}

bool _hasRecognizedListContainer(
  dom.Document document, {
  required bool isSearchPage,
}) {
  if (document.querySelector('.gallary_wrap') != null ||
      document.querySelector('ul.cc') != null ||
      document.querySelector('.paginator') != null ||
      document.querySelector(
            '.imgBox #classify_container, .imgBox ul.col_3_2, .UpdateList',
          ) !=
          null) {
    return true;
  }
  if (isSearchPage &&
      (document.querySelector('form[action*="/search"]') != null ||
          document.querySelector('.search_box') != null ||
          document.querySelector('.result_msg') != null)) {
    return true;
  }
  return false;
}

bool _isInitDataPageListTruncated(
  Map<String, dynamic> payload,
  int parsedCount,
) {
  final pEnc = payload['p_enc'];
  if (pEnc is List && pEnc.isNotEmpty) {
    return true;
  }
  final pageSize = payload['page_size'];
  if (pageSize is List && pageSize.length > parsedCount) {
    return true;
  }
  final sumPages = payload['sum_pages'];
  if (sumPages is num && sumPages.toInt() > parsedCount) {
    return true;
  }
  final picNum = payload['picnum'];
  if (picNum is num && picNum.toInt() > parsedCount) {
    return true;
  }
  return false;
}

bool _isGalleryPromoAsset(String normalizedUrl) {
  final uri = Uri.tryParse(normalizedUrl);
  if (uri == null) {
    return false;
  }
  final pathLower = uri.path.toLowerCase();
  if (pathLower.startsWith('/themes/')) {
    return true;
  }
  return pathLower.endsWith('/shoucang.jpg') ||
      pathLower.endsWith('/shoucang.png') ||
      pathLower.endsWith('/shoucang.webp');
}

class _RawGalleryEntry {
  final String url;
  final String caption;

  const _RawGalleryEntry({required this.url, required this.caption});
}

final RegExp _galleryImgListPattern = RegExp(r'\bimglist\s*=\s*\[');
final RegExp _galleryDocWritelnPattern = RegExp(
  r'document\.writeln\(\s*"((?:\\.|[^"\\])*)"\s*\)\s*;?',
);

String _unescapeGalleryJsString(String raw) {
  if (!raw.contains('\\')) {
    return raw;
  }
  final buffer = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final ch = raw.codeUnitAt(i);
    if (ch == 0x5C /* \ */ && i + 1 < raw.length) {
      final next = raw.codeUnitAt(++i);
      switch (next) {
        case 0x22: // "
          buffer.write('"');
        case 0x27: // '
          buffer.write("'");
        case 0x5C: // \
          buffer.write('\\');
        case 0x6E: // n
          buffer.write('\n');
        case 0x72: // r
          buffer.write('\r');
        case 0x74: // t
          buffer.write('\t');
        case 0x2F: // /
          buffer.write('/');
        default:
          buffer.writeCharCode(next);
      }
    } else {
      buffer.writeCharCode(ch);
    }
  }
  return buffer.toString();
}

String _unwrapGalleryScript(String script) {
  final matches = _galleryDocWritelnPattern.allMatches(script).toList();
  if (matches.isEmpty) {
    return script;
  }
  final buffer = StringBuffer();
  for (final match in matches) {
    buffer.writeln(_unescapeGalleryJsString(match.group(1) ?? ''));
  }
  return buffer.toString();
}

({String value, int nextIndex})? _readGalleryJsString(String input, int start) {
  if (start >= input.length) {
    return null;
  }
  final quote = input.codeUnitAt(start);
  if (quote != 0x22 /* " */ && quote != 0x27 /* ' */ ) {
    return null;
  }
  final buffer = StringBuffer();
  for (var i = start + 1; i < input.length; i++) {
    final ch = input.codeUnitAt(i);
    if (ch == 0x5C /* \ */ && i + 1 < input.length) {
      final next = input.codeUnitAt(++i);
      switch (next) {
        case 0x22:
          buffer.write('"');
        case 0x27:
          buffer.write("'");
        case 0x5C:
          buffer.write('\\');
        case 0x6E:
          buffer.write('\n');
        case 0x72:
          buffer.write('\r');
        case 0x74:
          buffer.write('\t');
        case 0x2F:
          buffer.write('/');
        default:
          buffer.writeCharCode(next);
      }
      continue;
    }
    if (ch == quote) {
      return (value: buffer.toString(), nextIndex: i + 1);
    }
    buffer.writeCharCode(ch);
  }
  return null;
}

List<_RawGalleryEntry>? _extractGalleryImgListEntries(String script) {
  final source = _unwrapGalleryScript(script);
  final match = _galleryImgListPattern.firstMatch(source);
  if (match == null) {
    return null;
  }

  final arrayStart = match.end - 1;
  var depth = 0;
  var quote = 0;
  var escaped = false;
  var arrayEnd = -1;

  for (var i = arrayStart; i < source.length; i++) {
    final ch = source.codeUnitAt(i);
    if (quote != 0) {
      if (escaped) {
        escaped = false;
      } else if (ch == 0x5C /* \ */ ) {
        escaped = true;
      } else if (ch == quote) {
        quote = 0;
      }
    } else if (ch == 0x22 /* " */ || ch == 0x27 /* ' */ ) {
      quote = ch;
    } else if (ch == 0x5B /* [ */ ) {
      depth++;
    } else if (ch == 0x5D /* ] */ ) {
      depth--;
      if (depth == 0) {
        arrayEnd = i;
        break;
      }
    }
  }
  if (arrayEnd == -1) {
    return null;
  }

  final entries = <_RawGalleryEntry>[];
  var pos = arrayStart + 1;
  while (pos < arrayEnd) {
    final objStart = source.indexOf('{', pos);
    if (objStart == -1 || objStart >= arrayEnd) {
      break;
    }
    var objDepth = 0;
    var objQuote = 0;
    var objEscaped = false;
    var objEnd = -1;
    for (var i = objStart; i < arrayEnd; i++) {
      final ch = source.codeUnitAt(i);
      if (objQuote != 0) {
        if (objEscaped) {
          objEscaped = false;
        } else if (ch == 0x5C /* \ */ ) {
          objEscaped = true;
        } else if (ch == objQuote) {
          objQuote = 0;
        }
      } else if (ch == 0x22 /* " */ || ch == 0x27 /* ' */ ) {
        objQuote = ch;
      } else if (ch == 0x7B /* { */ ) {
        objDepth++;
      } else if (ch == 0x7D /* } */ ) {
        objDepth--;
        if (objDepth == 0) {
          objEnd = i;
          break;
        }
      }
    }
    if (objEnd == -1) {
      break;
    }

    final objectBody = source.substring(objStart + 1, objEnd);
    final url = _extractGalleryObjectField(objectBody, 'url');
    if (url != null && url.isNotEmpty) {
      final caption = _extractGalleryObjectField(objectBody, 'caption') ?? '';
      entries.add(_RawGalleryEntry(url: url, caption: caption));
    }
    pos = objEnd + 1;
  }

  return entries;
}

String? _extractGalleryObjectField(String objectBody, String fieldName) {
  final pattern = RegExp('(?:^|[,\\s"\'])$fieldName\\s*:\\s*');
  final match = pattern.firstMatch(objectBody);
  if (match == null) {
    return null;
  }
  var pos = match.end;
  while (pos < objectBody.length &&
      _isAsciiWhitespace(objectBody.codeUnitAt(pos))) {
    pos++;
  }
  // Skip optional `fast_img_host + ` concatenation prefix.
  const hostPrefix = 'fast_img_host';
  if (objectBody.startsWith(hostPrefix, pos)) {
    pos += hostPrefix.length;
    while (pos < objectBody.length &&
        _isAsciiWhitespace(objectBody.codeUnitAt(pos))) {
      pos++;
    }
    if (pos < objectBody.length && objectBody.codeUnitAt(pos) == 0x2B /* + */) {
      pos++;
      while (pos < objectBody.length &&
          _isAsciiWhitespace(objectBody.codeUnitAt(pos))) {
        pos++;
      }
    }
  }
  return _readGalleryJsString(objectBody, pos)?.value;
}

Map<String, dynamic>? _extractInitDataJson(String script) {
  for (final match in _initDataCallPattern.allMatches(script)) {
    var pos = match.end;
    while (pos < script.length && _isAsciiWhitespace(script.codeUnitAt(pos))) {
      pos++;
    }
    if (pos >= script.length || script.codeUnitAt(pos) != 0x7B /* { */ ) {
      continue;
    }

    final start = pos;
    var depth = 0;
    var inString = false;
    var escaped = false;
    var end = -1;

    for (var i = start; i < script.length; i++) {
      final ch = script.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C /* \ */ ) {
          escaped = true;
        } else if (ch == 0x22 /* " */ ) {
          inString = false;
        }
      } else {
        if (ch == 0x22 /* " */ ) {
          inString = true;
        } else if (ch == 0x7B /* { */ ) {
          depth++;
        } else if (ch == 0x7D /* } */ ) {
          depth--;
          if (depth == 0) {
            end = i + 1;
            break;
          }
        }
      }
    }

    if (end == -1) {
      continue;
    }

    var after = end;
    while (after < script.length &&
        _isAsciiWhitespace(script.codeUnitAt(after))) {
      after++;
    }
    if (after >= script.length) {
      continue;
    }
    final nextChar = script.codeUnitAt(after);
    if (nextChar != 0x29 /* ) */ && nextChar != 0x2C /* , */ ) {
      continue;
    }

    final candidateJson = _stripTrailingCommasOutsideStrings(
      script.substring(start, end),
    );
    try {
      final decoded = jsonDecode(candidateJson);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } on FormatException {
      continue;
    }
  }
  return null;
}

/// Removes trailing commas immediately before `]` or `}` outside JSON string
/// literals without altering any string contents.
String _stripTrailingCommasOutsideStrings(String input) {
  StringBuffer? buffer;
  var sliceStart = 0;
  var inString = false;
  var escaped = false;
  var lastNonWhitespace = 0;

  for (var i = 0; i < input.length; i++) {
    final ch = input.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == 0x5C /* \ */ ) {
        escaped = true;
      } else if (ch == 0x22 /* " */ ) {
        inString = false;
        lastNonWhitespace = ch;
      }
      continue;
    }

    if (ch == 0x22 /* " */ ) {
      inString = true;
      continue;
    }

    if (_isAsciiWhitespace(ch)) {
      continue;
    }

    if (ch == 0x2C /* , */ &&
        lastNonWhitespace != 0 &&
        lastNonWhitespace != 0x5B /* [ */ &&
        lastNonWhitespace != 0x7B /* { */ &&
        lastNonWhitespace != 0x2C /* , */ &&
        lastNonWhitespace != 0x3A /* : */ ) {
      var lookahead = i + 1;
      while (lookahead < input.length &&
          _isAsciiWhitespace(input.codeUnitAt(lookahead))) {
        lookahead++;
      }
      if (lookahead < input.length) {
        final next = input.codeUnitAt(lookahead);
        if (next == 0x5D /* ] */ || next == 0x7D /* } */ ) {
          buffer ??= StringBuffer();
          buffer.write(input.substring(sliceStart, i));
          sliceStart = i + 1;
          continue;
        }
      }
    }

    lastNonWhitespace = ch;
  }

  if (buffer == null) {
    return input;
  }
  buffer.write(input.substring(sliceStart));
  return buffer.toString();
}

void _ensureNotBlankOrChallenge(String body, {required Uri requestUri}) {
  if (body.trim().isEmpty) {
    throw SiteParseException('Received empty response body.', uri: requestUri);
  }
  final marker = findChallengeMarker(body);
  if (marker != null) {
    throw SiteChallengeException(
      'Received anti-bot challenge response ($marker).',
      uri: requestUri,
    );
  }
}

bool _isBlockedAdImageUri(Uri uri) {
  final hostLabels = uri.host.toLowerCase().split('.');
  for (final label in hostLabels) {
    if (_blockedAdHostLabels.contains(label)) {
      return true;
    }
  }

  for (final segment in uri.pathSegments) {
    final lower = segment.toLowerCase();
    if (_blockedAdPathSegments.contains(lower)) {
      return true;
    }
    if (lower == '1x1.gif' || lower == 'spacer.gif' || lower == 'pixel.gif') {
      return true;
    }
  }

  return false;
}

bool _hasAllowedImageExtension(String lowerPath) {
  for (final ext in _imageExtensions) {
    if (lowerPath.endsWith(ext)) {
      return true;
    }
  }
  return false;
}

Map<String, String> _mergeHeaders(
  Map<String, String> defaults,
  Map<String, String>? overrides,
) {
  final result = <String, String>{...defaults};
  if (overrides == null || overrides.isEmpty) {
    return result;
  }
  for (final entry in overrides.entries) {
    final lowerKey = entry.key.toLowerCase();
    String? existingKey;
    for (final key in result.keys) {
      if (key.toLowerCase() == lowerKey) {
        existingKey = key;
        break;
      }
    }
    if (existingKey != null) {
      result.remove(existingKey);
    }
    result[entry.key] = entry.value;
  }
  return result;
}

String? _findHeaderCaseInsensitive(Map<String, String> headers, String name) {
  final target = name.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == target) {
      return entry.value;
    }
  }
  return null;
}

String _extractParagraphText(dom.Element paragraph) {
  final buffer = StringBuffer();
  void visit(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is dom.Element) {
      if (node.localName?.toLowerCase() == 'br') {
        buffer.write('\n');
        return;
      }
      for (final child in node.nodes) {
        visit(child);
      }
    }
  }

  for (final child in paragraph.nodes) {
    visit(child);
  }
  final lines = buffer
      .toString()
      .split('\n')
      .map(cleanHtmlText)
      .where((line) => line.isNotEmpty)
      .toList();
  return lines.join('\n');
}

String? _normalizeSearchCursor(String? rawCursor) {
  if (rawCursor == null) {
    return null;
  }
  final trimmed = rawCursor.trim();
  if (trimmed.isEmpty ||
      _controlCharPattern.hasMatch(trimmed) ||
      _whitespacePattern.hasMatch(trimmed)) {
    return null;
  }
  return trimmed;
}

Map<int, String> _parseSearchPaginatorCursors(
  dom.Document document, {
  required Uri baseUri,
}) {
  final cursors = <int, String>{};
  for (final paginator in document.querySelectorAll(
    '.paginator, .block-pagination .page',
  )) {
    for (final anchor in paginator.querySelectorAll('a[href]')) {
      final resolved = resolveSameOriginHref(
        anchor.attributes['href'],
        baseUri: baseUri,
      );
      if (resolved == null) {
        continue;
      }
      if (resolved.path != '/search/' && resolved.path != '/search/index.php') {
        continue;
      }
      final rawPage = resolved.queryParameters['p']?.trim();
      final page = rawPage == null ? null : int.tryParse(rawPage);
      if (page == null || page < 1) {
        continue;
      }
      final cursor = _normalizeSearchCursor(resolved.queryParameters['c']);
      if (cursor != null) {
        cursors[page] = cursor;
      }
    }
  }
  return cursors;
}

int? _parseJsonInt(Object? raw) {
  if (raw is int) {
    return raw;
  }
  if (raw is num && raw == raw.toInt()) {
    return raw.toInt();
  }
  if (raw is String) {
    return int.tryParse(raw.trim());
  }
  return null;
}

bool _isAsciiWhitespace(int codeUnit) {
  return codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D;
}

void _requireValidPageNumber(int pageNumber) {
  if (pageNumber < 1) {
    throw ArgumentError.value(pageNumber, 'pageNumber', 'must be >= 1');
  }
}

void _requireValidComicId(int id) {
  if (id <= 0) {
    throw ArgumentError.value(id, 'id', 'must be > 0');
  }
}

final RegExp _listedDatePattern = RegExp(
  r'(?<!\d)(19\d{2}|20\d{2})-(\d{2})-(\d{2})(?!\d)',
);
const Set<String> _listedDateIgnoredTags = <String>{
  'script',
  'style',
  'noscript',
  'template',
  'title',
};
const int _maxListedDateMatchesPerCard = 8;
const int _maxListedDateDomDepth = 32;
const int _maxListedDateDomNodes = 512;

bool _hasDisplayNoneStyle(dom.Element element) {
  final style = element.attributes['style'];
  if (style == null || style.isEmpty) {
    return false;
  }
  return _displayNone.hasMatch(style);
}

bool _isHiddenOrUnrelatedListedDateElement(dom.Element element) {
  final tag = element.localName?.toLowerCase() ?? '';
  if (_listedDateIgnoredTags.contains(tag)) {
    return true;
  }
  if (element.attributes.containsKey('hidden')) {
    return true;
  }
  if (element.attributes['aria-hidden']?.trim().toLowerCase() == 'true') {
    return true;
  }
  if (_hasDisplayNoneStyle(element)) {
    return true;
  }
  return element.classes.any((cls) => cls.toLowerCase() == 'title');
}

bool _isIgnoredListedDateAncestor(dom.Element element, dom.Element item) {
  dom.Element? current = element;
  while (current != null) {
    if (_isHiddenOrUnrelatedListedDateElement(current) ||
        isInsideBlockedAdNode(current)) {
      return true;
    }
    if (identical(current, item)) {
      return false;
    }
    current = current.parent;
  }
  return false;
}

String? _collectListedDateText(dom.Element root) {
  final buffer = StringBuffer();
  var visited = 0;
  var overflowed = false;
  void visit(dom.Node node, int depth) {
    if (overflowed) {
      return;
    }
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is! dom.Element) {
      return;
    }
    if (depth > _maxListedDateDomDepth) {
      overflowed = true;
      return;
    }
    if (!identical(node, root) &&
        (isBlockedAdNode(node) ||
            _isHiddenOrUnrelatedListedDateElement(node))) {
      return;
    }
    visited++;
    if (visited > _maxListedDateDomNodes) {
      overflowed = true;
      return;
    }
    for (final child in node.nodes) {
      visit(child, depth + 1);
    }
  }

  visit(root, 0);
  return overflowed ? null : buffer.toString();
}

DateTime? _validateListedYmd(int year, int month, int day) {
  if (year < 1900 || year > 2099 || month < 1 || month > 12) {
    return null;
  }
  if (day < 1 || day > 31) {
    return null;
  }
  final candidate = DateTime.utc(year, month, day);
  if (candidate.year != year ||
      candidate.month != month ||
      candidate.day != day) {
    return null;
  }
  return candidate;
}

final RegExp _listPageCountPattern = RegExp(
  r'(?<!\d)(\d{1,6})\s*(?:張圖片|张图片|張|张|頁|页|[Pp]\b)',
);
final RegExp _detailPageCountLabelPattern = RegExp(
  r'^(?:頁數|页数)\s*[：:]?\s*(\d{1,6})\s*(?:[Pp]|頁|页)?$',
);
final RegExp _detailFavoriteCountLabelPattern = RegExp(
  r'^(?:收藏|收藏數|收藏数)\s*[：:]\s*(\d+(?:[,，]\d{3})*)$',
);

int? _parsePositivePageCount(String rawDigits) {
  final value = int.tryParse(rawDigits);
  if (value == null || value <= 0 || value > 100000) {
    return null;
  }
  return value;
}

List<dom.Element> _listMetadata(dom.Element item) => item.querySelectorAll(
  item.classes.contains('gallary_item')
      ? '.info_col'
      : 'span.info, .itemTxt .txtItme',
);

int? _extractListPageCount(dom.Element item) {
  int? resolved;
  var matched = 0;
  for (final infoCol in _listMetadata(item)) {
    if (_isIgnoredListedDateAncestor(infoCol, item)) {
      continue;
    }
    final text = _collectListedDateText(infoCol);
    if (text == null || text.isEmpty) {
      continue;
    }
    for (final match in _listPageCountPattern.allMatches(text)) {
      matched++;
      if (matched > _maxListedDateMatchesPerCard) {
        return null;
      }
      final parsed = _parsePositivePageCount(match.group(1)!);
      if (parsed == null) {
        return null;
      }
      if (resolved != null && resolved != parsed) {
        return null;
      }
      resolved = parsed;
    }
  }
  return resolved;
}

int? _extractPageCountFromLabels(List<String> labels) {
  int? resolved;
  for (final raw in labels) {
    final cleaned = cleanHtmlText(raw);
    final match = _detailPageCountLabelPattern.firstMatch(cleaned);
    if (match == null) {
      continue;
    }
    final parsed = _parsePositivePageCount(match.group(1)!);
    if (parsed == null) {
      continue;
    }
    if (resolved != null && resolved != parsed) {
      return null;
    }
    resolved = parsed;
  }
  return resolved;
}

int? _extractFavoriteCountFromLabels(List<String> labels) {
  int? resolved;
  for (final raw in labels) {
    final cleaned = cleanHtmlText(raw);
    final match = _detailFavoriteCountLabelPattern.firstMatch(cleaned);
    if (match == null) {
      continue;
    }
    final normalized = match.group(1)!.replaceAll(',', '').replaceAll('，', '');
    final parsed = int.tryParse(normalized);
    if (parsed == null || parsed < 0 || parsed > 100000000) {
      continue;
    }
    if (resolved != null && resolved != parsed) {
      return null;
    }
    resolved = parsed;
  }
  return resolved;
}

DateTime? _extractListedDate(dom.Element item) {
  DateTime? resolved;
  var matched = 0;
  for (final infoCol in _listMetadata(item)) {
    if (_isIgnoredListedDateAncestor(infoCol, item)) {
      continue;
    }
    final text = _collectListedDateText(infoCol);
    if (text == null) {
      return null;
    }
    for (final match in _listedDatePattern.allMatches(text)) {
      matched++;
      if (matched > _maxListedDateMatchesPerCard) {
        return null;
      }
      final parsed = _validateListedYmd(
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
      );
      if (parsed == null) {
        return null;
      }
      if (resolved != null && resolved != parsed) {
        return null;
      }
      resolved = parsed;
    }
  }
  return resolved;
}

final RegExp _tagListPageIdentityPathPattern = RegExp(
  r'^/albums-index-(?:page-(\d+)-)?tag-(.+)\.html$',
);

int _resolveTagListCurrentPage(
  dom.Document document, {
  required Uri baseUri,
  required Uri? requestUri,
  required String expectedTag,
  required int requestedPage,
}) {
  int? markerPage;
  var hasConflictingMarkers = false;

  for (final paginator in document.querySelectorAll(
    '.paginator, .block-pagination .page',
  )) {
    for (final current in paginator.querySelectorAll('.thispage')) {
      if (isInsideBlockedAdNode(current)) {
        continue;
      }
      final page = int.tryParse(cleanHtmlText(current.text));
      if (page == null || page < 1) {
        continue;
      }
      if (markerPage == null) {
        markerPage = page;
      } else if (markerPage != page) {
        hasConflictingMarkers = true;
      }
    }
  }

  if (hasConflictingMarkers) {
    throw SiteParseException(
      'Conflicting .paginator .thispage markers on tag list page.',
      uri: requestUri ?? baseUri,
    );
  }

  if (markerPage != null) {
    return markerPage;
  }

  final finalUrlPage = _tagListPageFromResponseUri(
    requestUri,
    baseUri: baseUri,
    expectedTag: expectedTag,
  );
  return finalUrlPage ?? requestedPage;
}

int? _tagListPageFromResponseUri(
  Uri? uri, {
  required Uri baseUri,
  required String expectedTag,
}) {
  if (uri == null ||
      !isAllowedSameOrigin(baseUri, uri) ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  final match = _tagListPageIdentityPathPattern.firstMatch(uri.path);
  if (match == null) {
    return null;
  }
  final String decodedTag;
  try {
    decodedTag = Uri.decodeComponent(match.group(2)!);
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
  if (decodedTag != expectedTag) {
    return null;
  }
  final rawPage = match.group(1);
  if (rawPage == null) {
    return 1;
  }
  final page = int.tryParse(rawPage);
  return (page != null && page >= 1) ? page : null;
}
