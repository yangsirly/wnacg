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
  final result = await runSiteHtmlParse(
    _parseHomePageTask,
    _HomePageParseRequest(
      html: response.body,
      baseUri: baseUri,
      requestUri: response.uri,
    ),
    html: response.body,
  );
  for (final section in result.sections) {
    for (final item in section.items) {
      if (item.comic.cover.isNotEmpty) {
        site.registerObservedSiteImageHost(item.comic.cover);
      }
    }
  }
  return result;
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
    sections.addAll(_parseMobileHomeSections(document, baseUri: baseUri));
  }

  if (sections.isEmpty) {
    throw site.SiteParseException(
      'Homepage HTML is missing expected section markup (.title_sort + .bodywrap or mobile .imgBox/.UpdateList).',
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
  site.registerObservedSiteImageHost(cover);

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
  return _parseMoreLinkAnchor(anchor, baseUri: baseUri);
}

({String? morePath, String? cateId}) _parseMoreLinkAnchor(
  dom.Element? anchor, {
  required Uri baseUri,
}) {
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

List<HomeSection> _parseMobileHomeSections(
  dom.Document document, {
  required Uri baseUri,
}) {
  final containers = document.querySelectorAll('.imgBox, .UpdateList');
  final sections = <HomeSection>[];

  for (final container in containers) {
    if (isInsideBlockedAdNode(
      container,
      extraClassTokens: _homeExtraAdClassTokens,
    )) {
      continue;
    }

    final rawItems = container.classes.contains('UpdateList')
        ? container.querySelectorAll('.itemBox')
        : container.querySelectorAll('#classify_container > li, ul.col_3_2 > li');
    if (rawItems.isEmpty) {
      continue;
    }

    final items = <HomeComicItem>[];
    final seenIds = <int>{};
    for (final rawItem in rawItems) {
      final parsed = _parseMobileHomeItem(rawItem, baseUri: baseUri);
      if (parsed != null && seenIds.add(parsed.comic.id)) {
        items.add(parsed);
      }
    }
    if (items.isEmpty) {
      continue;
    }

    final header = _findMobileSectionHeader(container);
    final moreInfo = _findMobileMoreLink(header, container, baseUri: baseUri);
    var title = header == null
        ? ''
        : _extractMobileSectionTitle(header, baseUri: baseUri);
    if (title.isEmpty) {
      title = moreInfo.cateId == '' || sections.isEmpty ? '最新更新' : '推荐内容';
    }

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

  return sections;
}

HomeComicItem? _parseMobileHomeItem(
  dom.Element item, {
  required Uri baseUri,
}) {
  if (isInsideBlockedAdNode(item, extraClassTokens: _homeExtraAdClassTokens)) {
    return null;
  }

  final picAnchor = item.querySelector(
    'a.ImgA[href], .itemImg a[href], .pic_box a[href]',
  );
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
  site.registerObservedSiteImageHost(cover);

  var title = picAnchor.classes.contains('ImgA')
      ? cleanHtmlText(
          item.querySelector('a.txtA')?.text ??
              picAnchor.querySelector('span:last-child')?.text ??
              '',
        )
      : '';
  if (title.isEmpty) {
    title = extractComicTitle(item, picAnchor: picAnchor, img: img);
  }
  if (title.isEmpty) {
    return null;
  }

  final infoEl =
      item.querySelector('.info_col, span.info, .info') ??
      item.querySelector('.itemTxt .txtItme:last-child');
  final subtitle = infoEl == null ? '' : cleanHtmlText(infoEl.text);

  return HomeComicItem(
    comic: ComicSimple(id: comicId, cover: cover, title: title, favouriteId: 0),
    subtitle: subtitle,
  );
}

dom.Element? _findMobileSectionHeader(dom.Element container) {
  for (final child in container.children) {
    if (isInsideBlockedAdNode(
      child,
      extraClassTokens: _homeExtraAdClassTokens,
    )) {
      continue;
    }
    final tag = child.localName?.toLowerCase();
    if (tag == 'ul' || child.classes.contains('itemBox')) {
      break;
    }
    if (tag == 'h2' ||
        tag == 'h3' ||
        child.classes.contains('Sub_H2') ||
        child.classes.contains('title_sort') ||
        child.classes.contains('title') ||
        child.classes.contains('bar') ||
        child.classes.contains('head')) {
      return child;
    }
  }
  final prev = container.previousElementSibling;
  if (prev != null &&
      !isInsideBlockedAdNode(prev, extraClassTokens: _homeExtraAdClassTokens)) {
    final tag = prev.localName?.toLowerCase();
    if (tag == 'h2' ||
        tag == 'h3' ||
        prev.classes.contains('Sub_H2') ||
        prev.classes.contains('title_sort') ||
        prev.classes.contains('title') ||
        prev.classes.contains('bar') ||
        prev.classes.contains('head')) {
      return prev;
    }
  }
  return null;
}

({String? morePath, String? cateId}) _findMobileMoreLink(
  dom.Element? header,
  dom.Element container, {
  required Uri baseUri,
}) {
  if (header != null) {
    for (final anchor in header.querySelectorAll('a[href]')) {
      final parsed = _parseMoreLinkAnchor(anchor, baseUri: baseUri);
      if (parsed.morePath != null) {
        return parsed;
      }
    }
  }
  for (final child in container.children) {
    final tag = child.localName?.toLowerCase();
    if (tag == 'ul' || child.classes.contains('itemBox')) {
      continue;
    }
    for (final anchor in child.querySelectorAll('a[href]')) {
      final parsed = _parseMoreLinkAnchor(anchor, baseUri: baseUri);
      if (parsed.morePath != null) {
        return parsed;
      }
    }
  }
  return (morePath: null, cateId: null);
}

String _extractMobileSectionTitle(
  dom.Element header, {
  required Uri baseUri,
}) {
  final dedicated = header.querySelector('.title_h2, .Title, h2, h3');
  if (dedicated != null &&
      !isInsideBlockedAdNode(
        dedicated,
        extraClassTokens: _homeExtraAdClassTokens,
      )) {
    final title = _extractSectionTitle(dedicated);
    if (title.isNotEmpty) {
      return title;
    }
  }

  final parts = <String>[];
  for (final node in header.nodes) {
    if (node is dom.Element) {
      if (isInsideBlockedAdNode(
        node,
        extraClassTokens: _homeExtraAdClassTokens,
      )) {
        continue;
      }
      if (node.localName?.toLowerCase() == 'a' &&
          _parseMoreLinkAnchor(node, baseUri: baseUri).morePath != null) {
        continue;
      }
      if (node.classes.contains('r') || node.classes.contains('more')) {
        continue;
      }
    }
    final text = cleanHtmlText(node.text ?? '');
    if (text.isNotEmpty) {
      parts.add(text);
    }
  }
  return parts.join(' ').trim();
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
