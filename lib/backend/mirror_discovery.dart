import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/doh.dart' show createDohAwareHttpClient;
import 'package:wnacg/backend/site.dart' show isValidPublicImageHostname;
import 'package:wnacg/backend/storage.dart' show readProperty, writeProperty;

/// Official release page URL used for dynamic mirror discovery.
const String defaultReleasePageUrl = 'https://wnacglink.com/';

/// Property storage key for the locally cached discovered mirror list.
const String mirrorCachePropertyKey = 'discovered_mirrors_cache_v1';

/// Default TTL for cached discovered mirrors.
const Duration defaultMirrorCacheTtl = Duration(hours: 6);

/// Default upper bound on cached/returned mirror origins.
const int defaultMaxCachedMirrors = 16;

/// Default timeout for fetching the release page.
const Duration defaultReleasePageTimeout = Duration(seconds: 8);

/// Maximum release page response size accepted into memory (256 KiB).
const int maxReleasePageBytes = 256 * 1024;

/// Maximum serialized `window.__INITIAL_CONFIG__` object size parsed (64 KiB).
const int maxInitialConfigChars = 64 * 1024;

/// Maximum nesting depth permitted when scanning `window.__INITIAL_CONFIG__`.
const int _maxInitialConfigBraceDepth = 32;

/// Maximum number of entries inspected inside `window.__INITIAL_CONFIG__.sites`.
const int _maxInitialConfigSites = 256;

/// Maximum clock skew tolerated on cached `fetchedAtMs` timestamps.
const Duration _maxCacheFutureSkew = Duration(minutes: 5);

/// Release-page domains that must never be exposed as site mirrors.
const Set<String> _knownReleasePageDomains = <String>{
  'wnacglink.com',
  'wnacglink.net',
  'wnlink.ru',
  'wnacg01.link',
  'wnacg02.link',
};

/// External messaging / non-mirror domains rejected as defense in depth.
const Set<String> _excludedExternalDomains = <String>{
  't.me',
  'telegram.me',
  'telegram.org',
  'github.com',
};

final RegExp _controlOrSpacePattern = RegExp(r'[\x00-\x20\x7F\\]');

final List<String> _headingTags = const <String>[
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'dt',
  'legend',
];

final RegExp _excludedSectionKeywords = RegExp(
  r'(apk|android|ios|客户端|软件下载|下载|download|telegram|\btg\b|电报|'
  r'群组|频道|邮箱|email|mail|联系|contact|发布页|地址发布|release|'
  r'github|公告|反馈|forum|论坛)',
  caseSensitive: false,
);

final RegExp _latestRouteSectionKeywords = RegExp(
  r'((最新|可用|当前|主站|推荐|官网|网站).{0,8}(网址|域名|地址|线路|入口|分流|镜像|站点))|'
  r'((网址|域名|地址|线路|入口|分流|镜像).{0,6}(列表|汇总|导航))|'
  r'((latest|current|available|official).{0,16}(url|site|mirror|domain|route|address|link))',
  caseSensitive: false,
);

final RegExp _excludedLinkKeywords = RegExp(
  r'(apk|android|ios|ipa|下载|download|telegram|\btg\b|电报|t\.me|'
  r'邮箱|email|mail|发布页|release|github|论坛|forum|客服|联系)',
  caseSensitive: false,
);

final RegExp _initialConfigAssignmentPattern = RegExp(
  r'\bwindow\s*\.\s*__INITIAL_CONFIG__\s*=(?!=)\s*',
);

const Set<String> _allowedInlineScriptTypes = <String>{
  'text/javascript',
  'application/javascript',
  'module',
};

typedef MirrorPropertyReader = Future<String> Function(String key);
typedef MirrorPropertyWriter = Future<void> Function(String key, String value);

/// Snapshot of a validated local mirror cache entry.
class MirrorCacheEntry {
  const MirrorCacheEntry({
    required this.mirrors,
    required this.fetchedAtMs,
  });

  final List<String> mirrors;
  final int fetchedAtMs;

  bool isExpired({
    required DateTime now,
    required Duration ttl,
  }) {
    final nowMs = now.millisecondsSinceEpoch;
    final ageMs = nowMs - fetchedAtMs;
    if (ageMs < -_maxCacheFutureSkew.inMilliseconds) {
      return true;
    }
    return ageMs > ttl.inMilliseconds;
  }

  Map<String, Object> toJson() => <String, Object>{
        'fetchedAtMs': fetchedAtMs,
        'mirrors': mirrors,
      };
}

/// Result returned by [MirrorDiscoveryService.discoverMirrors].
class MirrorDiscoveryResult {
  const MirrorDiscoveryResult({
    required this.mirrors,
    required this.fromCache,
    required this.stale,
    this.error,
  });

  final List<String> mirrors;
  final bool fromCache;
  final bool stale;
  final Object? error;

  bool get hasError => error != null;
}

String _stripLeadingWww(String host) =>
    host.startsWith('www.') ? host.substring(4) : host;

bool _matchesDomainOrSubdomain(String host, String domain) =>
    host == domain || host.endsWith('.$domain');

Set<String> _buildExcludedDomains(Uri? releasePageUri) {
  final excluded = <String>{
    ..._knownReleasePageDomains,
    ..._excludedExternalDomains,
  };
  if (releasePageUri != null && releasePageUri.host.isNotEmpty) {
    final releaseHost = releasePageUri.host.toLowerCase();
    excluded.add(releaseHost);
    final bare = _stripLeadingWww(releaseHost);
    if (bare.isNotEmpty) {
      excluded.add(bare);
    }
  }
  return excluded;
}

bool _isExcludedDomain(String host, Set<String> excludedDomains) {
  for (final domain in excludedDomains) {
    if (_matchesDomainOrSubdomain(host, domain)) {
      return true;
    }
  }
  return false;
}

/// Validates and normalizes [raw] into a canonical standard-port HTTPS origin
/// (`https://host`), returning `null` if rejected.
///
/// Enforces the repository's public HTTPS hostname rules and additionally
/// rejects IP literals, non-443 ports, credentials, paths (other than `/`),
/// query/fragment components, release-page domains, and messaging domains.
String? normalizeMirrorOrigin(
  String raw, {
  Uri? releasePageUri,
  Set<String>? extraExcludedDomains,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || _controlOrSpacePattern.hasMatch(trimmed)) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      (uri.hasPort && uri.port != 443)) {
    return null;
  }
  final host = uri.host.toLowerCase();
  if (host.contains(':') ||
      host.contains('[') ||
      host.contains(']') ||
      InternetAddress.tryParse(host) != null ||
      !isValidPublicImageHostname(host)) {
    return null;
  }
  final excluded = _buildExcludedDomains(releasePageUri);
  if (extraExcludedDomains != null) {
    for (final domain in extraExcludedDomains) {
      final normalized = domain.trim().toLowerCase();
      if (normalized.isNotEmpty) {
        excluded.add(normalized);
      }
    }
  }
  if (_isExcludedDomain(host, excluded)) {
    return null;
  }
  return Uri(scheme: 'https', host: host).origin;
}

bool _isHeadingElement(dom.Element element) {
  final tag = element.localName?.toLowerCase();
  if (tag != null && _headingTags.contains(tag)) {
    return true;
  }
  final cls = (element.attributes['class'] ?? '').toLowerCase();
  final id = (element.attributes['id'] ?? '').toLowerCase();
  return cls.contains('section-title') ||
      cls.contains('card-title') ||
      cls.contains('panel-title') ||
      cls == 'title' ||
      id.endsWith('-title');
}

bool _isExcludedElement(dom.Element element) {
  final attrs =
      '${element.attributes['id'] ?? ''} ${element.attributes['class'] ?? ''}';
  return attrs.trim().isNotEmpty && _excludedSectionKeywords.hasMatch(attrs);
}

bool _isLatestRouteHeadingText(String text) {
  final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.isEmpty || normalized.length > 80) {
    return false;
  }
  if (_excludedSectionKeywords.hasMatch(normalized)) {
    return false;
  }
  return _latestRouteSectionKeywords.hasMatch(normalized);
}

bool _isExcludedAnchor(dom.Element anchor) {
  if (anchor.attributes.containsKey('download')) {
    return true;
  }
  final href = (anchor.attributes['href'] ?? '').trim().toLowerCase();
  if (!href.startsWith('https://')) {
    return true;
  }
  final meta = <String>[
    anchor.text,
    anchor.attributes['title'] ?? '',
    anchor.attributes['aria-label'] ?? '',
    anchor.attributes['class'] ?? '',
    anchor.attributes['id'] ?? '',
  ].join(' ');
  return _excludedLinkKeywords.hasMatch(meta);
}

bool _isInsideExcludedAncestor(dom.Element element, dom.Element? stopAt) {
  for (dom.Element? cur = element; cur != null && cur != stopAt; cur = cur.parent) {
    if (_isExcludedElement(cur)) {
      return true;
    }
  }
  return false;
}

void _collectMirrorsFromElement(
  dom.Element root, {
  required Uri? releasePageUri,
  required int maxMirrors,
  required Set<String> seen,
  required List<String> results,
}) {
  if (results.length >= maxMirrors || _isExcludedElement(root)) {
    return;
  }
  final anchors = root.localName?.toLowerCase() == 'a'
      ? <dom.Element>[root]
      : root.querySelectorAll('a[href]');
  for (final anchor in anchors) {
    if (results.length >= maxMirrors) {
      return;
    }
    if (_isInsideExcludedAncestor(anchor, root) || _isExcludedAnchor(anchor)) {
      continue;
    }
    final href = anchor.attributes['href'];
    if (href == null) {
      continue;
    }
    final normalized = normalizeMirrorOrigin(
      href,
      releasePageUri: releasePageUri,
    );
    if (normalized != null && seen.add(normalized)) {
      results.add(normalized);
    }
  }
}

bool _isInlineJavaScriptTag(dom.Element script) {
  if (script.attributes.containsKey('src')) {
    return false;
  }
  final rawType = (script.attributes['type'] ?? '').trim().toLowerCase();
  if (rawType.isEmpty) {
    return true;
  }
  final mime = rawType.split(';').first.trim();
  return _allowedInlineScriptTypes.contains(mime);
}

/// Scans a bounded balanced JSON object starting at [startIndex] without
/// executing JavaScript. Returns `null` if malformed, too deeply nested, or
/// larger than [maxChars].
String? _extractBoundedJsonObject(
  String source,
  int startIndex, {
  int maxChars = maxInitialConfigChars,
  int maxDepth = _maxInitialConfigBraceDepth,
}) {
  if (startIndex < 0 ||
      startIndex >= source.length ||
      source.codeUnitAt(startIndex) != 0x7B /* '{' */ ||
      maxChars <= 0) {
    return null;
  }

  final limit = startIndex + maxChars < source.length
      ? startIndex + maxChars
      : source.length;
  var depth = 0;
  var inString = false;
  var escaped = false;

  for (var i = startIndex; i < limit; i++) {
    final code = source.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (code == 0x5C /* '\\' */) {
        escaped = true;
      } else if (code == 0x22 /* '"' */) {
        inString = false;
      }
      continue;
    }

    if (code == 0x22 /* '"' */) {
      inString = true;
    } else if (code == 0x7B /* '{' */) {
      depth++;
      if (depth > maxDepth) {
        return null;
      }
    } else if (code == 0x7D /* '}' */) {
      depth--;
      if (depth == 0) {
        return source.substring(startIndex, i + 1);
      }
      if (depth < 0) {
        return null;
      }
    }
  }

  return null;
}

/// Extracts validated mirror origins solely from `window.__INITIAL_CONFIG__`'s
/// `sites[*].url` entries inside inline `<script>` elements.
///
/// Fails closed on malformed, non-JSON, oversized, or deeply nested payloads.
/// Never reads `androidApp`, `telegramUrl`, `recoveryEmail`, `releasePageUrl`,
/// or any field other than `sites[*].url`.
List<String> _parseInitialConfigMirrors(
  dom.Document document, {
  required Uri releasePageUri,
  required int maxMirrors,
}) {
  if (maxMirrors <= 0) {
    return const <String>[];
  }

  final seen = <String>{};
  final results = <String>[];

  for (final script in document.querySelectorAll('script')) {
    if (results.length >= maxMirrors) {
      break;
    }
    if (!_isInlineJavaScriptTag(script)) {
      continue;
    }
    final content = script.text;
    if (content.isEmpty) {
      continue;
    }

    for (final match in _initialConfigAssignmentPattern.allMatches(content)) {
      if (results.length >= maxMirrors) {
        break;
      }
      final jsonStart = match.end;
      if (jsonStart >= content.length ||
          content.codeUnitAt(jsonStart) != 0x7B /* '{' */) {
        continue;
      }
      final jsonSlice = _extractBoundedJsonObject(content, jsonStart);
      if (jsonSlice == null) {
        continue;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(jsonSlice);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) {
        continue;
      }
      final sites = decoded['sites'];
      if (sites is! List) {
        continue;
      }
      final count = sites.length < _maxInitialConfigSites
          ? sites.length
          : _maxInitialConfigSites;
      for (var i = 0; i < count && results.length < maxMirrors; i++) {
        final entry = sites[i];
        if (entry is! Map) {
          continue;
        }
        final rawUrl = entry['url'];
        if (rawUrl is! String) {
          continue;
        }
        final normalized = normalizeMirrorOrigin(
          rawUrl,
          releasePageUri: releasePageUri,
        );
        if (normalized != null && seen.add(normalized)) {
          results.add(normalized);
        }
      }
    }
  }

  return results;
}

/// Parses canonical HTTPS website mirror origins from the release page HTML.
///
/// Primary path: safely extracts the JSON object assigned to
/// `window.__INITIAL_CONFIG__` in inline `<script>` tags (without executing
/// JavaScript) and reads only `sites[*].url`.
///
/// Fallback path: parses the section-scoped "latest available site routes"
/// anchor elements for static HTML layouts.
///
/// Fails closed (returns an empty list) when neither source yields valid
/// mirror origins. Never falls back to scanning all links on the page.
List<String> parseReleasePageMirrors(
  String htmlBody, {
  Uri? releasePageUri,
  int maxMirrors = defaultMaxCachedMirrors,
}) {
  if (htmlBody.trim().isEmpty || maxMirrors <= 0) {
    return const <String>[];
  }
  final document = html_parser.parse(htmlBody);
  final effectiveReleaseUri =
      releasePageUri ?? Uri.parse(defaultReleasePageUrl);

  final configMirrors = _parseInitialConfigMirrors(
    document,
    releasePageUri: effectiveReleaseUri,
    maxMirrors: maxMirrors,
  );
  if (configMirrors.isNotEmpty) {
    return List<String>.unmodifiable(configMirrors);
  }

  final seen = <String>{};
  final results = <String>[];

  final candidates = document.querySelectorAll(
    'h1, h2, h3, h4, h5, h6, dt, legend, .title, .section-title, '
    '.card-title, .panel-title, [id\$="-title"]',
  );

  for (final heading in candidates) {
    if (results.length >= maxMirrors) {
      break;
    }
    if (_isInsideExcludedAncestor(heading, null) ||
        !_isLatestRouteHeadingText(heading.text)) {
      continue;
    }
    var sibling = heading.nextElementSibling;
    if (sibling == null) {
      final parent = heading.parent;
      if (parent != null &&
          parent.querySelectorAll('a[href]').isEmpty &&
          parent.localName?.toLowerCase() != 'body') {
        sibling = parent.nextElementSibling;
      }
    }
    while (sibling != null && results.length < maxMirrors) {
      if (_isHeadingElement(sibling)) {
        break;
      }
      final innerHeading = sibling.querySelector(
        'h1, h2, h3, h4, h5, h6, dt, legend',
      );
      if (innerHeading != null) {
        break;
      }
      if (_isExcludedElement(sibling)) {
        break;
      }
      _collectMirrorsFromElement(
        sibling,
        releasePageUri: effectiveReleaseUri,
        maxMirrors: maxMirrors,
        seen: seen,
        results: results,
      );
      sibling = sibling.nextElementSibling;
    }
  }

  return List<String>.unmodifiable(results);
}

/// Service that fetches, validates, parses, and locally caches website mirror
/// origins from the official release page without sending account cookies.
class MirrorDiscoveryService {
  MirrorDiscoveryService({
    Uri? releasePageUri,
    http.Client Function()? clientFactory,
    MirrorPropertyReader? propertyReader,
    MirrorPropertyWriter? propertyWriter,
    DateTime Function()? clock,
    this.cacheKey = mirrorCachePropertyKey,
    this.cacheTtl = defaultMirrorCacheTtl,
    this.maxMirrors = defaultMaxCachedMirrors,
    this.timeout = defaultReleasePageTimeout,
    this.maxBytes = maxReleasePageBytes,
  })  : releasePageUri = releasePageUri ?? Uri.parse(defaultReleasePageUrl),
        _clientFactory = clientFactory,
        _propertyReader = propertyReader ?? readProperty,
        _propertyWriter = propertyWriter ?? writeProperty,
        _clock = clock ?? DateTime.now;

  final Uri releasePageUri;
  final http.Client Function()? _clientFactory;
  final MirrorPropertyReader _propertyReader;
  final MirrorPropertyWriter _propertyWriter;
  final DateTime Function() _clock;
  final String cacheKey;
  final Duration cacheTtl;
  final int maxMirrors;
  final Duration timeout;
  final int maxBytes;

  List<String> _sanitizeList(Iterable<Object?> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final normalized = normalizeMirrorOrigin(
        item,
        releasePageUri: releasePageUri,
      );
      if (normalized != null && seen.add(normalized)) {
        out.add(normalized);
        if (out.length >= maxMirrors) {
          break;
        }
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Reads and re-validates the local mirror cache without network I/O.
  Future<MirrorCacheEntry?> loadCache() async {
    try {
      final raw = await _propertyReader(cacheKey);
      if (raw.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final fetchedAtMs = decoded['fetchedAtMs'];
      final rawMirrors = decoded['mirrors'];
      if (fetchedAtMs is! int || rawMirrors is! List) {
        return null;
      }
      final mirrors = _sanitizeList(rawMirrors);
      if (mirrors.isEmpty) {
        return null;
      }
      return MirrorCacheEntry(
        mirrors: mirrors,
        fetchedAtMs: fetchedAtMs,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCache(List<String> mirrors, DateTime now) async {
    final entry = MirrorCacheEntry(
      mirrors: mirrors,
      fetchedAtMs: now.millisecondsSinceEpoch,
    );
    await _propertyWriter(cacheKey, jsonEncode(entry.toJson()));
  }

  /// Returns cached mirror origins synchronously from local storage, or empty.
  Future<List<String>> loadCachedMirrors() async {
    final entry = await loadCache();
    return entry?.mirrors ?? const <String>[];
  }

  bool _isValidReleasePageUri(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (uri.hasPort && uri.port != 443)) {
      return false;
    }
    final host = uri.host.toLowerCase();
    return !host.contains(':') &&
        !host.contains('[') &&
        !host.contains(']') &&
        InternetAddress.tryParse(host) == null &&
        isValidPublicImageHostname(host);
  }

  Future<String> _fetchReleasePageHtml() async {
    if (!_isValidReleasePageUri(releasePageUri)) {
      throw const FormatException('Invalid release page URL');
    }

    final ownsClient = _clientFactory == null;
    final client = ownsClient ? createDohAwareHttpClient() : _clientFactory();
    try {
      final request = http.Request('GET', releasePageUri)
        ..followRedirects = false
        ..headers['Accept'] = 'text/html,application/xhtml+xml';
      final stopwatch = Stopwatch()..start();
      // Deliberately omit Cookie and Authorization headers.
      final response = await client.send(request).timeout(timeout);
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        throw HttpException(
          'Unexpected release page status ${response.statusCode}',
          uri: releasePageUri,
        );
      }

      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        await response.stream.listen((_) {}).cancel();
        throw TimeoutException('Release page request timed out', timeout);
      }

      final completer = Completer<List<int>>();
      final bytes = <int>[];
      StreamSubscription<List<int>>? sub;
      Timer? timer;

      void finishWithError(Object error, [StackTrace? stackTrace]) {
        if (completer.isCompleted) {
          return;
        }
        timer?.cancel();
        timer = null;
        final subscription = sub;
        if (subscription != null) {
          unawaited(subscription.cancel());
        }
        completer.completeError(error, stackTrace);
      }

      void finishWithBytes() {
        if (completer.isCompleted) {
          return;
        }
        timer?.cancel();
        timer = null;
        completer.complete(bytes);
      }

      timer = Timer(remaining, () {
        finishWithError(
          TimeoutException('Release page request timed out', timeout),
        );
      });

      sub = response.stream.listen(
        (chunk) {
          if (completer.isCompleted) {
            return;
          }
          if (bytes.length + chunk.length > maxBytes) {
            finishWithError(
              const FormatException('Release page exceeds size limit'),
            );
            return;
          }
          bytes.addAll(chunk);
        },
        onError: (Object error, StackTrace stackTrace) {
          finishWithError(error, stackTrace);
        },
        onDone: finishWithBytes,
        cancelOnError: true,
      );
      if (completer.isCompleted) {
        unawaited(sub.cancel());
      }

      try {
        final bodyBytes = await completer.future;
        return utf8.decode(bodyBytes, allowMalformed: true);
      } finally {
        timer?.cancel();
      }
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  /// Discovers current mirror origins from the release page, using the local
  /// cache when fresh or as a fallback when fetching or parsing fails.
  ///
  /// Never modifies the currently selected host.
  Future<MirrorDiscoveryResult> discoverMirrors({
    bool forceRefresh = false,
  }) async {
    final now = _clock();
    final cached = await loadCache();
    final cacheExpired =
        cached == null || cached.isExpired(now: now, ttl: cacheTtl);

    if (!forceRefresh && cached != null && !cacheExpired) {
      return MirrorDiscoveryResult(
        mirrors: cached.mirrors,
        fromCache: true,
        stale: false,
      );
    }

    try {
      final html = await _fetchReleasePageHtml();
      final parsed = parseReleasePageMirrors(
        html,
        releasePageUri: releasePageUri,
        maxMirrors: maxMirrors,
      );
      if (parsed.isEmpty) {
        throw const FormatException('No valid mirror links found');
      }
      await _saveCache(parsed, _clock());
      return MirrorDiscoveryResult(
        mirrors: parsed,
        fromCache: false,
        stale: false,
      );
    } catch (e) {
      if (cached != null) {
        return MirrorDiscoveryResult(
          mirrors: cached.mirrors,
          fromCache: true,
          stale: cacheExpired,
          error: e,
        );
      }
      return MirrorDiscoveryResult(
        mirrors: const <String>[],
        fromCache: false,
        stale: false,
        error: e,
      );
    }
  }
}

/// Default app-wide mirror discovery service.
MirrorDiscoveryService mirrorDiscoveryService = MirrorDiscoveryService();
