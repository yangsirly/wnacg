part of 'site.dart';

/// A bounded page of an uploader's existing public listing.
class UploaderComicResult {
  final FetchComicResult page;
  final String? nextPagePath;
  final String? prevPagePath;
  final Map<int, String> pagePaths;
  final bool hasKnownTotalPages;

  const UploaderComicResult({
    required this.page,
    this.nextPagePath,
    this.prevPagePath,
    this.pagePaths = const <int, String>{},
    this.hasKnownTotalPages = false,
  });
}

({String uid, String path})? parseUploaderListRoute(
  String? href, {
  required Uri baseUri,
}) {
  final resolved = resolveSameOriginHref(href, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }
  final uid = Uploader.uidForListPath(resolved.path);
  return uid == null ? null : (uid: uid, path: resolved.path);
}

final RegExp _uploaderPagePath = RegExp(
  r'^/albums-user-([a-zA-Z0-9_-]+)\.html$',
);
final RegExp _uploaderPageUid = RegExp(
  r'(?:^|-)uid(?:-([^-]+))?(?=-|$)',
  caseSensitive: false,
);

String? _uploaderPageHref(String? href, Uri baseUri, String expectedUid) {
  final resolved = resolveSameOriginHref(href, baseUri: baseUri);
  if (resolved == null || resolved.hasQuery || resolved.hasFragment) {
    return null;
  }
  final path = resolved.path;
  if (path.length > 512) {
    return null;
  }
  final segment = _uploaderPagePath.firstMatch(path)?.group(1);
  if (segment == null) {
    return null;
  }
  final uidMatches = _uploaderPageUid
      .allMatches(segment)
      .toList(growable: false);
  if (uidMatches.isEmpty || uidMatches.any((m) => m.group(1) != expectedUid)) {
    return null;
  }
  return path;
}

/// Fetches one verified uploader route through the unchanged site transport.
/// A later page must supply a path obtained from the listing's paginator.
Future<UploaderComicResult> fetchUploaderComicPage({
  required String host,
  required String initialListPath,
  int pageNumber = 1,
  String? pagePath,
  http.Client? client,
}) async {
  _requireValidPageNumber(pageNumber);
  final baseUri = normalizeSiteHost(host);
  final initial = parseUploaderListRoute(initialListPath, baseUri: baseUri);
  if (initial == null) {
    throw ArgumentError.value(
      initialListPath,
      'initialListPath',
      'Expected a same-origin uploader listing route.',
    );
  }
  final targetPath = pageNumber == 1
      ? initial.path
      : _uploaderPageHref(pagePath, baseUri, initial.uid);
  if (targetPath == null || (pageNumber > 1 && targetPath == initial.path)) {
    throw SiteParseException(
      'No verified uploader link for page $pageNumber.',
      uri: baseUri.resolve(initial.path),
    );
  }
  // The uploader adapter must not follow even a same-origin redirect to an
  // unrelated route. The shared Stable transport itself is unchanged.
  final response = await siteGet(
    host: host,
    path: targetPath,
    maxRedirects: 0,
    client: client,
  );
  final result = await runSiteHtmlParse(
    _parseUploaderComicListTask,
    _UploaderComicListParseRequest(
      html: response.body,
      baseUri: baseUri,
      pageNumber: pageNumber,
      currentPath: targetPath,
      expectedUid: initial.uid,
      requestUri: response.uri,
    ),
    html: response.body,
  );
  _registerObservedComicCovers(result.page.comics);
  return result;
}

class _UploaderComicListParseRequest {
  final String html;
  final Uri baseUri;
  final int pageNumber;
  final String currentPath;
  final String? expectedUid;
  final Uri? requestUri;

  const _UploaderComicListParseRequest({
    required this.html,
    required this.baseUri,
    required this.pageNumber,
    required this.currentPath,
    required this.expectedUid,
    required this.requestUri,
  });
}

UploaderComicResult _parseUploaderComicListTask(
  _UploaderComicListParseRequest request,
) {
  return parseUploaderComicListHtml(
    request.html,
    baseUri: request.baseUri,
    pageNumber: request.pageNumber,
    currentPath: request.currentPath,
    expectedUid: request.expectedUid,
    requestUri: request.requestUri,
  );
}

/// Parses the existing listing cards and only the explicitly linked pages.
UploaderComicResult parseUploaderComicListHtml(
  String html, {
  required Uri baseUri,
  required int pageNumber,
  required String currentPath,
  String? expectedUid,
  Uri? requestUri,
}) {
  _requireValidPageNumber(pageNumber);
  _ensureNotBlankOrChallenge(html, requestUri: requestUri ?? baseUri);
  final uid =
      expectedUid?.trim() ??
      parseUploaderListRoute(currentPath, baseUri: baseUri)?.uid;
  if (uid == null || (int.tryParse(uid) ?? 0) < 1) {
    throw SiteParseException(
      'Missing verified uploader identity.',
      uri: requestUri ?? baseUri,
    );
  }
  final current = _uploaderPageHref(currentPath, baseUri, uid);
  final finalPath = requestUri == null
      ? null
      : _uploaderPageHref(requestUri.toString(), baseUri, uid);
  if (current == null || (requestUri != null && finalPath == null)) {
    throw SiteParseException(
      'Unverified uploader listing location.',
      uri: requestUri ?? baseUri,
    );
  }
  final document = html_parser.parse(html);
  final listing = _parseComicListDocument(
    document,
    baseUri: baseUri,
    pageNumber: pageNumber,
    requestUri: requestUri,
  );
  final paths = <int, String>{pageNumber: current};

  String? linkPath(dom.Element anchor) {
    if (isInsideBlockedAdNode(anchor)) {
      return null;
    }
    final path = _uploaderPageHref(anchor.attributes['href'], baseUri, uid);
    return path == current || path == finalPath ? null : path;
  }

  String? firstLink(String selector) {
    for (final anchor in document.querySelectorAll(selector)) {
      final path = linkPath(anchor);
      if (path != null) {
        return path;
      }
    }
    return null;
  }

  var hasNumericLinks = false;
  final seen = <String>{current, ?finalPath};
  for (final anchor in document.querySelectorAll(
    '.paginator a[href], .block-pagination .page a[href]',
  )) {
    final number = int.tryParse(cleanHtmlText(anchor.text));
    if (number == null || number < 1 || paths.containsKey(number)) {
      continue;
    }
    final path = linkPath(anchor);
    if (path != null && seen.add(path)) {
      paths[number] = path;
      hasNumericLinks = true;
    }
  }
  final previous = pageNumber > 1
      ? firstLink(
              '.paginator .prev a[href], .block-pagination .page .prev a[href]',
            ) ??
            paths[pageNumber - 1]
      : null;
  final nextLink =
      firstLink(
        '.paginator .next a[href], .block-pagination .page .next a[href]',
      ) ??
      paths[pageNumber + 1];
  final next =
      listing.comics.isNotEmpty &&
          nextLink != previous &&
          Uploader.uidForListPath(nextLink) == null
      ? nextLink
      : null;
  paths.remove(pageNumber + 1);
  void assignPage(int number, String? path) {
    if (path == null) {
      return;
    }
    paths.removeWhere((_, existing) => existing == path);
    paths[number] = path;
  }

  assignPage(pageNumber + 1, next);
  assignPage(pageNumber - 1, previous);
  var maxPage = listing.comics.isEmpty ? 1 : pageNumber;
  if (listing.comics.isNotEmpty) {
    while (paths.containsKey(maxPage + 1)) {
      maxPage++;
    }
  }
  return UploaderComicResult(
    page: FetchComicResult(
      comics: listing.comics,
      currentPage: pageNumber,
      maxPage: maxPage,
    ),
    nextPagePath: next,
    prevPagePath: previous,
    pagePaths: Map<int, String>.unmodifiable(paths),
    hasKnownTotalPages: hasNumericLinks && next == null,
  );
}

final RegExp _albumCodeLabel = RegExp(r'^(?:編號|编号)(?:\s*[：:]|\s+\S|\s*$)');
final RegExp _editTagLabel = RegExp(
  r'^(?:(?:\+\s*tag|加\s*tag)\s*)+$',
  caseSensitive: false,
);
final RegExp _displayNone = RegExp(
  r'(?:^|;)\s*display\s*:\s*none(?:\s*!important)?\s*(?:;|$)',
  caseSensitive: false,
);

/// Cleans visible detail labels, including older data already held by the UI.
List<String> filterVisibleComicLabels(Iterable<String> labels) {
  return <String>{
    for (final label in labels.map(cleanHtmlText))
      if (label.isNotEmpty &&
          label != '+' &&
          !_albumCodeLabel.hasMatch(label) &&
          !_editTagLabel.hasMatch(label))
        label,
  }.toList();
}

bool _isLocallyHidden(dom.Element element) =>
    element.attributes.containsKey('hidden') ||
    element.attributes['aria-hidden'] == 'true' ||
    _displayNone.hasMatch(element.attributes['style'] ?? '');

bool _isHiddenDetailElement(dom.Element element, dom.Element boundary) {
  if (isInsideBlockedAdNode(element)) {
    return true;
  }
  for (
    dom.Element? current = element;
    current != null;
    current = current.parent
  ) {
    if (_isLocallyHidden(current) ||
        current.classes.any((cls) => cls.toLowerCase() == 'inline_edit')) {
      return true;
    }
    if (identical(current, boundary)) {
      break;
    }
  }
  return false;
}

Uploader _detailUploader(dom.Element? uploader, Uri baseUri) {
  if (uploader == null) {
    return const Uploader(name: '');
  }
  for (final link in uploader.querySelectorAll('a[href]')) {
    if (_isHiddenDetailElement(link, uploader)) {
      continue;
    }
    final route = parseUploaderListRoute(
      link.attributes['href'],
      baseUri: baseUri,
    );
    final name = cleanHtmlText(link.querySelector('p')?.text ?? link.text);
    if (route != null && name.isNotEmpty) {
      return Uploader(name: name, uid: route.uid, listPath: route.path);
    }
  }
  for (final selector in const ['p', 'a[href]']) {
    for (final candidate in uploader.querySelectorAll(selector)) {
      if (_isHiddenDetailElement(candidate, uploader) ||
          (candidate.localName == 'a' &&
              resolveSameOriginHref(
                    candidate.attributes['href'],
                    baseUri: baseUri,
                  ) ==
                  null)) {
        continue;
      }
      final name = cleanHtmlText(candidate.text);
      if (name.isNotEmpty) {
        return Uploader(name: name);
      }
    }
  }
  return const Uploader(name: '');
}

/// Maximum number of thumbnail metadata entries supplied to the detail UI.
const int defaultMaxPreviewThumbnails = 6;

ComicInfoResult _mobileDetailInfo(
  dom.Document document,
  dom.Element header,
  Uri baseUri,
) {
  final category = cleanHtmlText(
    header.querySelector('a[href*="albums-index-cate-"]')?.text ?? '',
  );
  final stats = cleanHtmlText(header.querySelector('span.date')?.text ?? '');
  final count = RegExp(r'^(\d+)\s*([Pp話话])').firstMatch(stats);
  final favorites = RegExp(r'收藏\s*([0-9,]+)').firstMatch(stats);
  if (category.isEmpty || count == null) {
    throw SiteParseException(
      'Incomplete mobile detail metadata.',
      uri: baseUri,
    );
  }
  final labels = [
    '分類：$category',
    if (count[2]!.toLowerCase() == 'p')
      '頁數：${count[1]}P'
    else
      '章節：${count[1]} 話',
    if (favorites != null) '收藏：${favorites[1]}',
  ];
  final tags = <String>{};
  for (final group in document.querySelectorAll('#mo-tags-wrap')) {
    for (final link in group.querySelectorAll('a.dv-tag[href]')) {
      final name = cleanHtmlText(link.text);
      if (name.isNotEmpty &&
          name != '+' &&
          !_editTagLabel.hasMatch(name) &&
          !_isHiddenDetailElement(link, group) &&
          _isSameOriginTagHref(link.attributes['href']!, baseUri: baseUri)) {
        tags.add(name);
      }
    }
  }
  final desc = document.querySelector('.dv-desc-text');
  final description = desc == null ? '' : _extractParagraphText(desc);
  return ComicInfoResult(
    comicInfo: ComicInfo(
      labels: labels,
      tags: tags.toList(),
      description: description.trim() == '暫無簡介' ? '' : description.trim(),
      pageCount: _extractPageCountFromLabels(labels),
      favoriteCount: _extractFavoriteCountFromLabels(labels),
    ),
    uploader: _detailUploader(
      header.querySelector('a.introName')?.parent,
      baseUri,
    ),
  );
}

class ComicPreviewThumbnail {
  final int photoId;
  final String url;
  final String label;

  /// Verified 0-based gallery index from page 1 of a non-series detail page
  /// (`/photos-index-aid-<id>.html`), recorded before cover deduplication.
  /// Remains `null` when gallery order is unknown or unverified.
  final int? pageIndex;

  const ComicPreviewThumbnail({
    required this.photoId,
    required this.url,
    this.label = '',
    this.pageIndex,
  });

  @override
  int get hashCode => Object.hash(photoId, url, label, pageIndex);

  @override
  bool operator ==(Object other) =>
      other is ComicPreviewThumbnail &&
      other.photoId == photoId &&
      other.url == url &&
      other.label == label &&
      other.pageIndex == pageIndex;
}

/// Metadata from the existing detail response, not a cache or a new fetch.
class ComicPreviewResult {
  final int comicId;
  final List<ComicPreviewThumbnail> thumbnails;
  final bool isSeries;
  final int chapterCount;
  final String? coverUrl;

  ComicPreviewResult({
    required this.comicId,
    required Iterable<ComicPreviewThumbnail> thumbnails,
    this.isSeries = false,
    this.chapterCount = 0,
    this.coverUrl,
  }) : thumbnails = List<ComicPreviewThumbnail>.unmodifiable(thumbnails);

  bool get hasThumbnails => thumbnails.isNotEmpty;
}

final RegExp _previewPhotoPath = RegExp(r'^/photos-view-id-(\d+)\.html$');
final RegExp _previewGalleryLabelPattern = RegExp(r'^\d+$');
final RegExp _previewDnsName = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$',
);
const _previewNonPageClasses = <String>{
  'ar_wrap',
  'ar_grid',
  'comment_wrap',
  'uwthumb',
  'uwuinfo',
  'header',
  'sr_tb',
  'sr_compact',
  'chapter_list',
  'chapters',
  'episode_list',
  'series_list',
};
const _previewImageAttributes = <String>['src', 'data-original', 'data-src'];

/// Verified wnacg image CDN root domains whose subdomains are permitted
/// regardless of which site mirror is currently selected.
const Set<String> _verifiedImageCdnRootDomains = <String>{'wnimg2.cfd'};

/// Maximum number of runtime-observed official site image hosts retained in
/// memory.
const int _maxObservedSiteImageHosts = 32;

final LinkedHashSet<String> _observedSiteImageHosts = LinkedHashSet<String>();

/// Registers a validated public HTTPS image host observed while parsing an
/// official site response.
///
/// Only call this with URLs/hosts extracted from official site HTML or JS
/// responses — never with untrusted external inputs. Returns `true` when the
/// host passed validation and is recorded.
bool registerObservedSiteImageHost(String urlOrHost) {
  final trimmed = urlOrHost.trim();
  if (trimmed.isEmpty ||
      _controlCharPattern.hasMatch(trimmed) ||
      _whitespacePattern.hasMatch(trimmed) ||
      trimmed.contains('\\')) {
    return false;
  }

  final String host;
  if (trimmed.contains('://')) {
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'https' ||
        parsed.userInfo.isNotEmpty ||
        (parsed.hasPort && parsed.port != 443)) {
      return false;
    }
    host = parsed.host.toLowerCase();
  } else {
    if (trimmed.startsWith('//') ||
        trimmed.contains(':') ||
        trimmed.contains('/') ||
        trimmed.contains('?') ||
        trimmed.contains('#')) {
      return false;
    }
    host = trimmed.toLowerCase();
  }

  if (!isValidPublicImageHostname(host) ||
      host.endsWith('.test') ||
      host.endsWith('.invalid')) {
    return false;
  }

  if (_observedSiteImageHosts.remove(host)) {
    _observedSiteImageHosts.add(host);
    return true;
  }
  if (_observedSiteImageHosts.length >= _maxObservedSiteImageHosts) {
    _observedSiteImageHosts.remove(_observedSiteImageHosts.first);
  }
  _observedSiteImageHosts.add(host);
  return true;
}

/// Clears runtime-observed site image hosts (for unit tests).
void clearObservedSiteImageHostsForTest() {
  _observedSiteImageHosts.clear();
}

/// Returns an unmodifiable snapshot of runtime-observed site image hosts.
Set<String> observedSiteImageHostsSnapshot() =>
    Set<String>.unmodifiable(_observedSiteImageHosts);

void _registerObservedComicCovers(Iterable<ComicSimple> comics) {
  for (final comic in comics) {
    if (comic.cover.isNotEmpty) {
      registerObservedSiteImageHost(comic.cover);
    }
  }
}

/// Two-label public suffixes that must never be widened when stripping `www.`.
const Set<String> _twoLabelPublicSuffixes = <String>{
  'co.uk',
  'org.uk',
  'ac.uk',
  'gov.uk',
  'com.cn',
  'net.cn',
  'org.cn',
  'gov.cn',
  'edu.cn',
  'com.hk',
  'com.tw',
  'co.jp',
  'ne.jp',
  'or.jp',
  'com.au',
  'com.sg',
  'co.kr',
};

/// Returns whether a lowercased [host] is a valid public DNS hostname.
bool isValidPublicImageHostname(String host) =>
    host.isNotEmpty &&
    host.length <= 253 &&
    _previewDnsName.hasMatch(host) &&
    !const <String>['.local', '.localhost', '.internal'].any(host.endsWith);

bool _isImageSubdomainOf(String host, String parentDomain) =>
    host.length > parentDomain.length + 1 && host.endsWith('.$parentDomain');

/// Derives allowed same-site domains for a validated [siteHost], stripping a
/// single leading `www.` only when the bare host is a valid public hostname
/// and not a two-label public suffix.
Set<String> deriveAllowedImageSiteDomains(String siteHost) {
  final normalized = siteHost.toLowerCase();
  if (!isValidPublicImageHostname(normalized)) {
    return const <String>{};
  }
  final allowed = <String>{normalized};
  if (normalized.startsWith('www.')) {
    final bare = normalized.substring(4);
    if (isValidPublicImageHostname(bare) &&
        !_twoLabelPublicSuffixes.contains(bare)) {
      allowed.add(bare);
    }
  }
  return allowed;
}

/// Returns whether a validated lowercase [host] matches [allowedSiteDomains],
/// a verified image CDN subdomain (`*.wnimg2.cfd`), or a runtime-observed
/// official site image host.
bool isAllowedSiteImageHost(String host, Set<String> allowedSiteDomains) {
  final normalized = host.toLowerCase();
  if (!isValidPublicImageHostname(normalized)) {
    return false;
  }
  for (final domain in allowedSiteDomains) {
    if (normalized == domain || _isImageSubdomainOf(normalized, domain)) {
      return true;
    }
  }
  for (final rootDomain in _verifiedImageCdnRootDomains) {
    if (_isImageSubdomainOf(normalized, rootDomain)) {
      return true;
    }
  }
  return _observedSiteImageHosts.contains(normalized);
}

Set<String> _allowedPreviewSiteDomains(Uri baseUri) {
  if (baseUri.scheme.toLowerCase() != 'https' ||
      baseUri.userInfo.isNotEmpty ||
      (baseUri.hasPort && baseUri.port != 443)) {
    return const <String>{};
  }
  return deriveAllowedImageSiteDomains(baseUri.host);
}

/// Narrows Stable's image normalization for UI preview metadata only. Accepts
/// the selected site's DNS namespace (sharing the exact policy with
/// `lib/backend/cache.dart`) and the verified CDN subdomains. Loading a
/// returned URL still requires that image cache.
String? normalizePreviewImageUrl(String rawUrl, {required Uri baseUri}) {
  final allowedSiteDomains = _allowedPreviewSiteDomains(baseUri);
  if (allowedSiteDomains.isEmpty) {
    return null;
  }
  final raw = Uri.tryParse(rawUrl.trim());
  if (raw == null ||
      (raw.hasPort && raw.port != (raw.scheme == 'http' ? 80 : 443))) {
    return null;
  }
  final normalized = normalizeSiteImageUrl(rawUrl, baseUri: baseUri);
  if (normalized == null) {
    return null;
  }
  final parsed = Uri.parse(normalized);
  final host = parsed.host.toLowerCase();
  if (parsed.scheme != 'https' ||
      parsed.port != 443 ||
      !isValidPublicImageHostname(host)) {
    return null;
  }
  return isAllowedSiteImageHost(host, allowedSiteDomains) ? normalized : null;
}

bool _excludedPreviewItem(dom.Element element) {
  if (isInsideBlockedAdNode(element)) {
    return true;
  }
  for (
    dom.Element? current = element;
    current != null;
    current = current.parent
  ) {
    if (_isLocallyHidden(current) ||
        current.id == 'sr_pub' ||
        current.id == 'chapter_list' ||
        current.classes.any(
          (cls) => _previewNonPageClasses.contains(cls.toLowerCase()),
        )) {
      return true;
    }
  }
  return false;
}

Iterable<String> _previewImageUrls(dom.Element image, Uri baseUri) sync* {
  for (final attr in _previewImageAttributes) {
    final value = image.attributes[attr];
    if (value != null) {
      final url = normalizePreviewImageUrl(value, baseUri: baseUri);
      if (url != null) {
        yield url;
      }
    }
  }
}

(String, String) _previewImageKey(String url) {
  final uri = Uri.parse(url);
  return (uri.host.toLowerCase(), uri.path);
}

ComicPreviewResult _detailPreviewMetadata(
  dom.Document document, {
  required int comicId,
  required Uri baseUri,
  required int chapterCount,
}) {
  final isSeries =
      chapterCount > 0 || document.querySelector('#sr_pub') != null;
  final usedImages = <(String, String)>{};
  String? cover;
  for (final image in document.querySelectorAll('.uwthumb img')) {
    if (isInsideBlockedAdNode(image) || _isLocallyHidden(image)) {
      continue;
    }
    for (final attr in _previewImageAttributes) {
      final value = image.attributes[attr];
      if (value != null) {
        final normalized = normalizeSiteImageUrl(value, baseUri: baseUri);
        if (normalized != null) {
          registerObservedSiteImageHost(normalized);
        }
      }
    }
    for (final url in _previewImageUrls(image, baseUri)) {
      cover ??= url;
      usedImages.add(_previewImageKey(url));
    }
  }
  if (cover == null) {
    final src = document
        .querySelector('.Introduct_Sub #Cover img')
        ?.attributes['src'];
    if (src != null) {
      final cleanedSrc = src.replaceFirst(RegExp(r'^////'), '//');
      final normalized = normalizeSiteImageUrl(cleanedSrc, baseUri: baseUri);
      if (normalized != null) {
        registerObservedSiteImageHost(normalized);
      }
      cover = normalizePreviewImageUrl(cleanedSrc, baseUri: baseUri);
    }
  }
  final thisPageRaw = cleanHtmlText(
    document.querySelector('.paginator .thispage')?.text ?? '',
  );
  // `_detailPreviewMetadata` is only called for the first-page detail response
  // (`/photos-index-aid-<id>.html`). Verified unpaginated first-page listings
  // may omit `.paginator` entirely; that known base-path context is trusted.
  // Any present paginator must explicitly identify page 1, and malformed or
  // later-page paginators fail closed.
  var orderingTrusted =
      document.querySelector('.paginator') == null || thisPageRaw == '1';
  var galleryPageIndex = 0;
  int? numericLabelOffset;
  final seenPhotos = <int>{};
  final thumbnails = <ComicPreviewThumbnail>[];
  if (!isSeries) {
    for (final item in document.querySelectorAll(
      '.gallary_wrap li.gallary_item',
    )) {
      if (thumbnails.length == defaultMaxPreviewThumbnails) {
        break;
      }
      if (_excludedPreviewItem(item)) {
        continue;
      }
      final picBox = item.querySelector('.pic_box');
      if (picBox == null) {
        // A malformed gallery item may still occupy a real page slot; never
        // silently shift the positions of later items.
        orderingTrusted = false;
        continue;
      }
      final link = picBox.querySelector('a[href]');
      if (link == null) {
        orderingTrusted = false;
        continue;
      }
      final href = resolveSameOriginHref(
        link.attributes['href'],
        baseUri: baseUri,
      );
      if (href == null) {
        orderingTrusted = false;
        continue;
      }
      final id = int.tryParse(
        _previewPhotoPath.firstMatch(href.path)?.group(1) ?? '',
      );
      if (href.hasQuery || href.hasFragment || id == null || id < 1) {
        orderingTrusted = false;
        continue;
      }
      if (!seenPhotos.add(id)) {
        // Repeated photo slots make the gallery order ambiguous for later
        // items; fail closed instead of shifting their page indexes.
        orderingTrusted = false;
        continue;
      }
      final label = cleanHtmlText(
        item.querySelector('.info .title, .title, .name')?.text ?? '',
      );
      final thumbnailLabel = label.length <= 24 ? label : '';
      if (orderingTrusted && _previewGalleryLabelPattern.hasMatch(label)) {
        final labelNumber = int.tryParse(label);
        final offset = labelNumber == null
            ? null
            : labelNumber - galleryPageIndex;
        if (offset == null ||
            (offset != 0 && offset != 1) ||
            (numericLabelOffset != null && numericLabelOffset != offset)) {
          // Conflicting ordered labels outside supported zero/one offsets
          // make later positional page guesses untrustworthy.
          orderingTrusted = false;
        } else {
          numericLabelOffset = offset;
        }
      }
      final currentPageIndex = orderingTrusted ? galleryPageIndex : null;
      galleryPageIndex++;

      var foundImage = false;
      var skippedAsDuplicate = false;
      for (final image in link.querySelectorAll('img')) {
        if (_excludedPreviewItem(image)) {
          continue;
        }
        final allUrls = _previewImageUrls(
          image,
          baseUri,
        ).toList(growable: false);
        if (allUrls.isEmpty) {
          continue;
        }
        final url = allUrls
            .where(
              (candidate) => !usedImages.contains(_previewImageKey(candidate)),
            )
            .firstOrNull;
        if (url == null) {
          skippedAsDuplicate = true;
          continue;
        }
        usedImages.add(_previewImageKey(url));
        thumbnails.add(
          ComicPreviewThumbnail(
            photoId: id,
            url: url,
            label: thumbnailLabel,
            pageIndex: currentPageIndex,
          ),
        );
        foundImage = true;
        break;
      }
      if (!foundImage && !skippedAsDuplicate) {
        // A valid gallery photo slot had no allowed image URL; stop trusting
        // positional alignment for later items rather than risk an index shift.
        orderingTrusted = false;
      }
    }
  }
  return ComicPreviewResult(
    comicId: comicId,
    thumbnails: thumbnails,
    isSeries: isSeries,
    chapterCount: chapterCount,
    coverUrl: cover,
  );
}

ComicPreviewResult _reconcileDetailPreviewMetadata(
  ComicPreviewResult initialPreview, {
  required int chapterCount,
}) {
  final isSeries = initialPreview.isSeries || chapterCount > 0;
  if (initialPreview.chapterCount == chapterCount &&
      initialPreview.isSeries == isSeries) {
    return initialPreview;
  }
  return ComicPreviewResult(
    comicId: initialPreview.comicId,
    thumbnails: isSeries
        ? const <ComicPreviewThumbnail>[]
        : initialPreview.thumbnails,
    isSeries: isSeries,
    chapterCount: chapterCount,
    coverUrl: initialPreview.coverUrl,
  );
}
