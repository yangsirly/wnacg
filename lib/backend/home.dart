import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:wnacg/backend/html_parse_runner.dart';
import 'package:wnacg/backend/html_parsing_helpers.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';

/// Verified live category IDs matching `lib/basic/cates.dart` (pure Dart).
const Set<String> _verifiedHomeCateIds = <String>{
  '1',
  '2',
  '3',
  '5',
  '6',
  '7',
  '9',
  '10',
  '12',
  '13',
  '14',
  '16',
  '17',
  '18',
  '22',
  '37',
};

const Set<String> _homeExtraAdClassTokens = <String>{'couplet'};

final RegExp _aidPathPattern = RegExp(r'^/photos-index-aid-(\d+)\.html$');
final RegExp _catePathPattern = RegExp(r'^/albums-index-cate-(\d+)\.html$');
final RegExp _asciiAlnumStart = RegExp(r'^[A-Za-z0-9]');
final RegExp _asciiAlnumEnd = RegExp(r'[A-Za-z0-9]$');

/// Single comic entry displayed within a homepage module.
class HomeComicItem {
  final ComicSimple comic;
  final String subtitle;
  final List<String> badges;

  const HomeComicItem({
    required this.comic,
    this.subtitle = '',
    this.badges = const <String>[],
  });
}

/// A parsed content section from the public guest homepage (`GET /`).
class HomeSection {
  final String id;
  final String title;
  final String? morePath;

  /// Category ID for "更多" navigation: `""` for `/albums.html` (Updates),
  /// a verified numeric category string for `/albums-index-cate-<id>.html`,
  /// or `null` if no recognized same-origin link was present.
  final String? cateId;
  final List<HomeComicItem> items;

  const HomeSection({
    required this.id,
    required this.title,
    required this.items,
    this.morePath,
    this.cateId,
  });
}

/// Parsed payload for the public guest homepage (`GET /`).
class HomePageResult {
  final List<HomeSection> sections;
  final Uri? sourceUri;

  const HomePageResult({required this.sections, this.sourceUri});
}

/// Fetches and parses the public guest homepage (`GET /`) for [host].
///
/// Reuses [site.siteGet] so TLS verification, timeout, same-origin redirect
/// checks, and test HTTP client overrides apply consistently.
Future<HomePageResult> fetchHomePage({
  required String host,
  http.Client? client,
}) async {
  final response = await site.siteGet(host: host, path: '/', client: client);
  final baseUri = site.normalizeSiteHost(host);
  return runSiteHtmlParse(
    _parseHomePageTask,
    _HomePageParseRequest(
      html: response.body,
      baseUri: baseUri,
      requestUri: response.uri,
    ),
    html: response.body,
  );
}

class _HomePageParseRequest {
  final String html;
  final Uri baseUri;
  final Uri? requestUri;

  const _HomePageParseRequest({
    required this.html,
    required this.baseUri,
    required this.requestUri,
  });
}

HomePageResult _parseHomePageTask(_HomePageParseRequest request) {
  return parseHomePageHtml(
    request.html,
    baseUri: request.baseUri,
    requestUri: request.requestUri,
  );
}

/// Parses the public guest homepage HTML (`GET /`) into clean native sections.
///
/// Promotional banners, ad containers, third-party links, and tracking pixels
/// are stripped. Blank, anti-bot challenge, or unrecognized markup throws
/// [site.SiteChallengeException] or [site.SiteParseException].
HomePageResult parseHomePageHtml(
  String html, {
  required Uri baseUri,
  Uri? requestUri,
}) {
  final effectiveUri = requestUri ?? baseUri;
  _ensureNotBlankOrChallenge(html, requestUri: effectiveUri);

  final document = html_parser.parse(html);
  final blocks = document.querySelectorAll('.title_sort, .bodywrap');
  final sections = <HomeSection>[];

  for (var i = 0; i < blocks.length; i++) {
    final node = blocks[i];
    if (!node.classes.contains('title_sort') ||
        isInsideBlockedAdNode(
          node,
          extraClassTokens: _homeExtraAdClassTokens,
        )) {
      continue;
    }

    final titleEl = node.querySelector('.title_h2');
    if (titleEl == null ||
        isInsideBlockedAdNode(
          titleEl,
          extraClassTokens: _homeExtraAdClassTokens,
        )) {
      continue;
    }
    final title = _extractSectionTitle(titleEl);
    if (title.isEmpty) {
      continue;
    }

    dom.Element? bodyWrap;
    for (var j = i + 1; j < blocks.length; j++) {
      final candidate = blocks[j];
      if (candidate.classes.contains('title_sort')) {
        break;
      }
      if (candidate.classes.contains('bodywrap')) {
        bodyWrap = candidate;
        break;
      }
    }
    if (bodyWrap == null ||
        isInsideBlockedAdNode(
          bodyWrap,
          extraClassTokens: _homeExtraAdClassTokens,
        )) {
      continue;
    }

    final items = _parseSectionItems(bodyWrap, baseUri: baseUri);
    if (items.isEmpty) {
      continue;
    }

    final moreInfo = _parseMoreLink(node, baseUri: baseUri);
    final sectionId = moreInfo.cateId == ''
        ? 'latest'
        : (moreInfo.cateId != null
              ? 'cate-${moreInfo.cateId}'
              : 'section-${sections.length}');

    sections.add(
      HomeSection(
        id: sectionId,
        title: title,
        morePath: moreInfo.morePath,
        cateId: moreInfo.cateId,
        items: List<HomeComicItem>.unmodifiable(items),
      ),
    );
  }

  if (sections.isEmpty) {
    throw site.SiteParseException(
      'Homepage HTML is missing expected section markup (.title_sort + .bodywrap).',
      uri: effectiveUri,
    );
  }

  return HomePageResult(
    sections: List<HomeSection>.unmodifiable(sections),
    sourceUri: effectiveUri,
  );
}

List<HomeComicItem> _parseSectionItems(
  dom.Element bodyWrap, {
  required Uri baseUri,
}) {
  final items = <HomeComicItem>[];
  final seenIds = <int>{};
  for (final li in bodyWrap.querySelectorAll('li.gallary_item')) {
    final parsed = _parseHomeItem(li, baseUri: baseUri);
    if (parsed != null && seenIds.add(parsed.comic.id)) {
      items.add(parsed);
    }
  }
  return items;
}

HomeComicItem? _parseHomeItem(dom.Element item, {required Uri baseUri}) {
  if (isInsideBlockedAdNode(item, extraClassTokens: _homeExtraAdClassTokens)) {
    return null;
  }

  final picAnchor = item.querySelector('.pic_box a[href]');
  if (picAnchor == null ||
      isInsideBlockedAdNode(
        picAnchor,
        extraClassTokens: _homeExtraAdClassTokens,
      )) {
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
  final cover = site.normalizeSiteImageUrl(rawCover, baseUri: baseUri);
  if (cover == null) {
    return null;
  }

  final title = extractComicTitle(item, picAnchor: picAnchor, img: img);
  if (title.isEmpty) {
    return null;
  }

  final infoCol = item.querySelector('.info_col');
  final subtitle = infoCol == null ? '' : cleanHtmlText(infoCol.text);

  final badges = <String>[];
  final seenBadges = <String>{};
  for (final span in item.querySelectorAll('.sr_tags span')) {
    final text = cleanHtmlText(span.text);
    if (text.isNotEmpty && seenBadges.add(text)) {
      badges.add(text);
      if (badges.length >= 2) {
        break;
      }
    }
  }

  return HomeComicItem(
    comic: ComicSimple(id: comicId, cover: cover, title: title, favouriteId: 0),
    subtitle: subtitle,
    badges: List<String>.unmodifiable(badges),
  );
}

({String? morePath, String? cateId}) _parseMoreLink(
  dom.Element titleSort, {
  required Uri baseUri,
}) {
  final anchor = titleSort.querySelector('.r a[href]');
  if (anchor == null ||
      isInsideBlockedAdNode(
        anchor,
        extraClassTokens: _homeExtraAdClassTokens,
      )) {
    return (morePath: null, cateId: null);
  }
  final resolved = resolveSameOriginHref(
    anchor.attributes['href'],
    baseUri: baseUri,
  );
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return (morePath: null, cateId: null);
  }
  if (resolved.path == '/albums.html') {
    return (morePath: '/albums.html', cateId: '');
  }
  final cateMatch = _catePathPattern.firstMatch(resolved.path);
  if (cateMatch != null) {
    final rawCate = cateMatch.group(1)!;
    if (_verifiedHomeCateIds.contains(rawCate)) {
      return (morePath: resolved.path, cateId: rawCate);
    }
  }
  return (morePath: null, cateId: null);
}

String _extractSectionTitle(dom.Element titleEl) {
  final parts = <String>[];
  for (final node in titleEl.nodes) {
    final text = cleanHtmlText(node.text ?? '');
    if (text.isNotEmpty) {
      parts.add(text);
    }
  }
  if (parts.isEmpty) {
    return cleanHtmlText(titleEl.text);
  }
  final buffer = StringBuffer(parts.first);
  for (var i = 1; i < parts.length; i++) {
    final prev = parts[i - 1];
    final next = parts[i];
    final needsSpace =
        _asciiAlnumEnd.hasMatch(prev) || _asciiAlnumStart.hasMatch(next);
    if (needsSpace) {
      buffer.write(' ');
    }
    buffer.write(next);
  }
  return buffer.toString();
}

int? _parseComicAidFromHref(String? rawHref, {required Uri baseUri}) {
  final resolved = resolveSameOriginHref(rawHref, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }
  final match = _aidPathPattern.firstMatch(resolved.path);
  if (match == null) {
    return null;
  }
  final id = int.tryParse(match.group(1)!);
  return (id != null && id > 0) ? id : null;
}

void _ensureNotBlankOrChallenge(String body, {required Uri requestUri}) {
  if (body.trim().isEmpty) {
    throw site.SiteParseException(
      'Received empty homepage response body.',
      uri: requestUri,
    );
  }
  final marker = findChallengeMarker(body);
  if (marker != null) {
    throw site.SiteChallengeException(
      'Received anti-bot challenge response ($marker).',
      uri: requestUri,
    );
  }
}
