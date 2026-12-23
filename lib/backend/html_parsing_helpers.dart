import 'package:html/dom.dart' as dom;

/// Base lower-cased CSS class tokens identifying ad containers shared across
/// backend HTML parsers.
const Set<String> baseBlockedAdClassTokens = <String>{
  'ad',
  'ads',
  'adv',
  'advert',
  'ad_item',
  'ad-item',
  'banner',
  'promo',
  'sponsor',
};

/// Base lower-cased Cloudflare / anti-bot challenge markers shared across
/// backend HTML parsers.
const List<String> baseChallengeMarkers = <String>[
  'cf-browser-verification',
  'challenge-platform',
  'attention required! | cloudflare',
  'just a moment...',
  'checking your browser before accessing',
  '_cf_chl_opt',
  'cf-turnstile',
];

final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');

/// Resolves [rawHref] against [baseUri] when it is a safe same-origin HTTP(S)
/// URL; returns `null` otherwise.
Uri? resolveSameOriginHref(String? rawHref, {required Uri baseUri}) {
  if (rawHref == null) {
    return null;
  }
  final trimmed = rawHref.trim();
  if (trimmed.isEmpty ||
      trimmed.startsWith('#') ||
      _controlCharPattern.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    return null;
  }

  final lower = trimmed.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('tel:')) {
    return null;
  }

  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) {
    return null;
  }
  final resolved = baseUri.resolveUri(parsed);
  if (!isAllowedSameOrigin(baseUri, resolved)) {
    return null;
  }
  return resolved;
}

/// Returns true if [candidate] shares [base]'s origin (allowing http -> https
/// upgrade only on default ports 80 -> 443) and carries no userInfo.
bool isAllowedSameOrigin(Uri base, Uri candidate) {
  if (candidate.userInfo.isNotEmpty) {
    return false;
  }
  final candidateScheme = candidate.scheme.toLowerCase();
  if (candidateScheme != 'https' && candidateScheme != 'http') {
    return false;
  }
  if (base.scheme == 'https' && candidateScheme != 'https') {
    return false;
  }
  if (candidate.host.toLowerCase() != base.host.toLowerCase()) {
    return false;
  }
  if (candidateScheme == base.scheme) {
    return effectivePort(candidate) == effectivePort(base);
  }
  // Allow http -> https upgrade only on default ports.
  return effectivePort(base) == 80 && effectivePort(candidate) == 443;
}

/// Returns the explicit port of [uri], or its default HTTP(S) port (443/80).
int effectivePort(Uri uri) {
  if (uri.hasPort) {
    return uri.port;
  }
  return uri.scheme.toLowerCase() == 'https' ? 443 : 80;
}

/// Collapses contiguous whitespace into single spaces and trims [raw].
String cleanHtmlText(String raw) {
  return raw.replaceAll(_whitespacePattern, ' ').trim();
}

/// Extracts the preferred image source attribute from an `<img>` element,
/// preferring a non-data `src`, then `data-original`, then `data-src`, and
/// finally any remaining `src`.
String? extractImgSource(dom.Element img) {
  final src = img.attributes['src']?.trim() ?? '';
  if (src.isNotEmpty && !src.toLowerCase().startsWith('data:')) {
    return src;
  }
  final dataOriginal = img.attributes['data-original']?.trim() ?? '';
  if (dataOriginal.isNotEmpty) {
    return dataOriginal;
  }
  final dataSrc = img.attributes['data-src']?.trim() ?? '';
  if (dataSrc.isNotEmpty) {
    return dataSrc;
  }
  return src.isEmpty ? null : src;
}

/// Extracts a comic card title from [item], checking [picAnchor]'s `title`,
/// `.info .title a, .title a` (`title` then text), [img]'s `alt`, and finally
/// [picAnchor]'s text.
String extractComicTitle(
  dom.Element item, {
  required dom.Element picAnchor,
  required dom.Element img,
}) {
  final picTitle = cleanHtmlText(picAnchor.attributes['title'] ?? '');
  if (picTitle.isNotEmpty) {
    return picTitle;
  }
  final infoAnchor = item.querySelector('.info .title a, .title a');
  if (infoAnchor != null) {
    final attrTitle = cleanHtmlText(infoAnchor.attributes['title'] ?? '');
    if (attrTitle.isNotEmpty) {
      return attrTitle;
    }
    final textTitle = cleanHtmlText(infoAnchor.text);
    if (textTitle.isNotEmpty) {
      return textTitle;
    }
  }
  final altTitle = cleanHtmlText(img.attributes['alt'] ?? '');
  if (altTitle.isNotEmpty) {
    return altTitle;
  }
  return cleanHtmlText(picAnchor.text);
}

/// Returns true if [element] itself matches blocked ad-node heuristics.
///
/// - When [matchDataAdxadPrefix] is `false` (default), checks the exact
///   `data-adxad-v3` attribute key. When `true`, matches any attribute key
///   whose lower-cased name starts with `data-adxad`.
/// - When [checkAdIdPrefix] is `true` (default), matches elements whose
///   lower-cased `id` starts with `ad-` or `ad_`.
/// - Matches any class token in [baseBlockedAdClassTokens] or
///   [extraClassTokens] (compared case-insensitively).
bool isBlockedAdNode(
  dom.Element element, {
  Set<String> extraClassTokens = const <String>{},
  bool checkAdIdPrefix = true,
  bool matchDataAdxadPrefix = false,
}) {
  if (matchDataAdxadPrefix) {
    if (element.attributes.keys.any(
      (k) => k.toString().toLowerCase().startsWith('data-adxad'),
    )) {
      return true;
    }
  } else if (element.attributes.containsKey('data-adxad-v3')) {
    return true;
  }
  if (checkAdIdPrefix) {
    final id = element.id.toLowerCase();
    if (id.startsWith('ad-') || id.startsWith('ad_')) {
      return true;
    }
  }
  for (final cls in element.classes) {
    final lower = cls.toLowerCase();
    if (baseBlockedAdClassTokens.contains(lower) ||
        extraClassTokens.contains(lower)) {
      return true;
    }
  }
  return false;
}

/// Returns true if [element] or any of its DOM ancestors matches
/// [isBlockedAdNode].
bool isInsideBlockedAdNode(
  dom.Element element, {
  Set<String> extraClassTokens = const <String>{},
  bool checkAdIdPrefix = true,
  bool matchDataAdxadPrefix = false,
}) {
  dom.Element? current = element;
  while (current != null) {
    if (isBlockedAdNode(
      current,
      extraClassTokens: extraClassTokens,
      checkAdIdPrefix: checkAdIdPrefix,
      matchDataAdxadPrefix: matchDataAdxadPrefix,
    )) {
      return true;
    }
    current = current.parent;
  }
  return false;
}

/// Returns the first anti-bot / Cloudflare challenge marker matched
/// (case-insensitively) in [body], or `null` if none match.
///
/// Uses [markers] when provided, otherwise [baseChallengeMarkers]. Any
/// [extraMarkers] are checked after the primary marker list.
String? findChallengeMarker(
  String body, {
  List<String>? markers,
  List<String> extraMarkers = const <String>[],
}) {
  final lower = body.toLowerCase();
  final primary = markers ?? baseChallengeMarkers;
  for (final marker in primary) {
    if (lower.contains(marker.toLowerCase())) {
      return marker;
    }
  }
  for (final marker in extraMarkers) {
    if (lower.contains(marker.toLowerCase())) {
      return marker;
    }
  }
  return null;
}
