import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:wnacg/backend/cache.dart'
    show ImageLoadPriority, ImageRequestCancelToken;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/images.dart'
    show evictCorruptedCachedImage, invalidateResolvedImagePath;

const detailPreviewGridKey = Key('DETAIL_PREVIEW_GRID');
const detailPreviewOriginalButtonKey = Key('DETAIL_PREVIEW_ORIGINAL_BUTTON');
const detailPreviewMaxConcurrent = 2;
const _columns = 3;
const _gap = 8.0;
const _maxDecodeWidth = 360;
const _maxOriginals = 3;

typedef DetailPreviewImageLoader =
    Future<CacheImageResult> Function(
      String url,
      ImageRequestCancelToken cancelToken,
    );

final RegExp _previewControlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
final RegExp _previewResizeSuffixPattern = RegExp(
  r'\.w\d+\.(?:webp|jpe?g|png|gif|avif|bmp)$',
  caseSensitive: false,
);
final RegExp _previewOpaqueNumericStemPattern = RegExp(r'^\d{10,}$');
final RegExp _previewSequentialNumericStemPattern = RegExp(r'^\d{1,6}$');
final RegExp _previewNumericLabelPattern = RegExp(r'^\d+$');
final RegExp _previewPercentPairPattern = RegExp(r'%[0-9a-fA-F]{2}');

const Set<String> _previewKnownImageExtensions = <String>{
  '.webp',
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.avif',
  '.bmp',
};

bool _isPreviewThumbDirSegment(String segment) {
  final lower = segment.toLowerCase();
  return lower == 't' || lower == 'thumb' || lower == 'thumbs';
}

bool _isSingleDotSegment(String segment) {
  if (segment == '.') return true;
  return segment.toLowerCase() == '%2e';
}

bool _isDoubleDotSegment(String segment) {
  if (segment == '..') return true;
  final lower = segment.toLowerCase();
  return lower == '.%2e' || lower == '%2e.' || lower == '%2e%2e';
}

String _decodePreviewPathSegment(String segment) {
  if (!segment.contains('%')) return segment;
  try {
    return Uri.decodeComponent(segment);
  } on FormatException {
    return segment.replaceAllMapped(
      _previewPercentPairPattern,
      (match) => match.group(0)!.toUpperCase(),
    );
  }
}

String _joinCanonicalSegments(List<String> segments) {
  if (segments.length == 1) {
    return segments.single.replaceAll('/', '%2F');
  }
  return segments.map((segment) => segment.replaceAll('/', '%2F')).join('/');
}

String? _knownImageExtensionOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || dot >= fileName.length - 1) return null;
  final ext = fileName.substring(dot).toLowerCase();
  return _previewKnownImageExtensions.contains(ext) ? ext : null;
}

({String fileName, String stem, String? extension, bool hasImageExtension})
_normalizeImageFileName(String rawFileName) {
  var name = rawFileName;
  var hadResizeSuffix = false;
  final resizeMatch = _previewResizeSuffixPattern.firstMatch(name);
  if (resizeMatch != null && resizeMatch.start > 0) {
    name = name.substring(0, resizeMatch.start);
    hadResizeSuffix = true;
  }
  while (true) {
    final outerExt = _knownImageExtensionOf(name);
    if (outerExt == null) break;
    final inner = name.substring(0, name.length - outerExt.length);
    if (_knownImageExtensionOf(inner) == null) break;
    name = inner;
  }
  final ext = _knownImageExtensionOf(name);
  if (ext == null) {
    return (
      fileName: name,
      stem: name,
      extension: null,
      hasImageExtension: hadResizeSuffix,
    );
  }
  final stem = name.substring(0, name.length - ext.length);
  return (
    fileName: '$stem$ext',
    stem: stem,
    extension: ext,
    hasImageExtension: true,
  );
}

class _PreviewImageIdentity {
  final String host;
  final String exactPath;
  final bool hasDataPrefix;
  final bool isThumbPath;
  final String directoryKey;
  final String canonicalMediaPath;
  final String? canonicalMediaStemPath;
  final String stem;
  final bool hasImageExtension;

  const _PreviewImageIdentity({
    required this.host,
    required this.exactPath,
    required this.hasDataPrefix,
    required this.isThumbPath,
    required this.directoryKey,
    required this.canonicalMediaPath,
    required this.canonicalMediaStemPath,
    required this.stem,
    required this.hasImageExtension,
  });

  static _PreviewImageIdentity? tryParse(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || _previewControlCharPattern.hasMatch(trimmed)) {
      return null;
    }
    Uri? uri;
    if (trimmed.startsWith('//')) {
      var authorityStart = 2;
      while (authorityStart < trimmed.length &&
          trimmed.codeUnitAt(authorityStart) == 0x2F /* / */ ) {
        authorityStart++;
      }
      if (authorityStart == 2) {
        uri = Uri.tryParse('https:$trimmed');
      } else {
        final rest = trimmed.substring(authorityStart);
        final slashIndex = rest.indexOf('/');
        final authority = slashIndex > 0 ? rest.substring(0, slashIndex) : '';
        uri = authority.contains('.') ? Uri.tryParse('https://$rest') : null;
      }
    } else {
      uri = Uri.tryParse(trimmed);
    }
    if (uri == null || uri.host.isEmpty || uri.path.isEmpty) return null;

    final normalizedSegments = <String>[];
    for (final rawSegment in uri.path.split('/')) {
      if (rawSegment.isEmpty || _isSingleDotSegment(rawSegment)) {
        continue;
      }
      if (_isDoubleDotSegment(rawSegment)) {
        if (normalizedSegments.isNotEmpty) {
          normalizedSegments.removeLast();
        }
        continue;
      }
      normalizedSegments.add(_decodePreviewPathSegment(rawSegment));
    }
    if (normalizedSegments.isEmpty) return null;

    final exactPath = _joinCanonicalSegments(normalizedSegments);
    final dataIndex = normalizedSegments.indexWhere(
      (segment) => segment.toLowerCase() == 'data',
    );
    final hasDataPrefix =
        dataIndex >= 0 && dataIndex + 1 < normalizedSegments.length;
    final bool isThumbPath;
    final List<String> mediaSegments;
    if (hasDataPrefix) {
      final afterData = normalizedSegments.sublist(dataIndex + 1);
      final hasInnerThumb =
          afterData.length > 1 && _isPreviewThumbDirSegment(afterData.first);
      final hasLeadingThumb =
          dataIndex > 0 &&
          _isPreviewThumbDirSegment(normalizedSegments[dataIndex - 1]);
      isThumbPath = hasInnerThumb || hasLeadingThumb;
      mediaSegments = hasInnerThumb ? afterData.sublist(1) : afterData;
    } else {
      isThumbPath =
          normalizedSegments.length > 1 &&
          _isPreviewThumbDirSegment(normalizedSegments.first);
      mediaSegments = isThumbPath
          ? normalizedSegments.sublist(1)
          : normalizedSegments;
    }
    if (mediaSegments.isEmpty) return null;

    final directoryKey = mediaSegments.length > 1
        ? _joinCanonicalSegments(
            mediaSegments.sublist(0, mediaSegments.length - 1),
          )
        : '';
    final normalizedName = _normalizeImageFileName(mediaSegments.last);
    final escapedFileName = normalizedName.fileName.replaceAll('/', '%2F');
    final escapedStem = normalizedName.stem.replaceAll('/', '%2F');
    final canonicalMediaPath = directoryKey.isEmpty
        ? escapedFileName
        : '$directoryKey/$escapedFileName';
    final canonicalMediaStemPath =
        normalizedName.hasImageExtension && normalizedName.stem.isNotEmpty
        ? (directoryKey.isEmpty ? escapedStem : '$directoryKey/$escapedStem')
        : null;

    return _PreviewImageIdentity(
      host: uri.host.toLowerCase(),
      exactPath: exactPath,
      hasDataPrefix: hasDataPrefix,
      isThumbPath: isThumbPath,
      directoryKey: directoryKey,
      canonicalMediaPath: canonicalMediaPath,
      canonicalMediaStemPath: canonicalMediaStemPath,
      stem: normalizedName.stem,
      hasImageExtension: normalizedName.hasImageExtension,
    );
  }
}

enum _ImageMatchStatus { unique, ambiguous, none }

({int? index, _ImageMatchStatus status}) _matchImageIdentity(
  _PreviewImageIdentity target,
  List<_PreviewImageIdentity?> parsedPages,
) {
  final exact = <int>[];
  final mediaPathMatches = <int>[];
  final mediaStemMatches = <int>[];
  final allowCrossHostMediaMatch = target.hasDataPrefix || target.isThumbPath;

  for (var i = 0; i < parsedPages.length; i++) {
    final page = parsedPages[i];
    if (page == null) continue;
    if (page.host == target.host && page.exactPath == target.exactPath) {
      exact.add(i);
      continue;
    }
    if (!allowCrossHostMediaMatch && page.host != target.host) {
      continue;
    }
    if (allowCrossHostMediaMatch &&
        !page.hasDataPrefix &&
        !page.isThumbPath &&
        !target.isThumbPath &&
        page.host != target.host) {
      continue;
    }
    if (page.canonicalMediaPath == target.canonicalMediaPath) {
      mediaPathMatches.add(i);
    } else if (target.canonicalMediaStemPath != null &&
        page.canonicalMediaStemPath == target.canonicalMediaStemPath) {
      mediaStemMatches.add(i);
    }
  }

  for (final bucket in <List<int>>[exact, mediaPathMatches, mediaStemMatches]) {
    if (bucket.isEmpty) continue;
    if (bucket.length == 1) {
      return (index: bucket.single, status: _ImageMatchStatus.unique);
    }
    return (index: null, status: _ImageMatchStatus.ambiguous);
  }
  return (index: null, status: _ImageMatchStatus.none);
}

bool _isVerifiedLiveDivergentStemPair(
  _PreviewImageIdentity target,
  _PreviewImageIdentity candidate,
) {
  if (!target.hasDataPrefix || !target.isThumbPath) return false;
  if (!candidate.hasDataPrefix || candidate.isThumbPath) return false;
  if (target.directoryKey.isEmpty ||
      target.directoryKey != candidate.directoryKey) {
    return false;
  }
  if (!target.hasImageExtension || !candidate.hasImageExtension) return false;
  return _previewOpaqueNumericStemPattern.hasMatch(target.stem) &&
      _previewSequentialNumericStemPattern.hasMatch(candidate.stem);
}

bool _isPreviewLabelConsistent(
  String rawLabel,
  int pageIndex,
  _PreviewImageIdentity candidate,
) {
  final label = rawLabel.trim();
  if (!_previewNumericLabelPattern.hasMatch(label)) {
    return true;
  }
  final labelNumber = int.tryParse(label);
  final candidateStem = int.tryParse(candidate.stem);
  if (labelNumber == null || candidateStem == null) {
    return false;
  }
  if (labelNumber == candidateStem) {
    return labelNumber == pageIndex || labelNumber == pageIndex + 1;
  }
  if (candidateStem == labelNumber + 1) {
    return labelNumber == pageIndex;
  }
  return false;
}

/// Returns only an unambiguous page match, never an unverified grid guess.
///
/// Tier 1 matches exact host+path, canonical media path (host/prefix/encoding/
/// resize/double-ext normalized), or unique same-directory media stem.
/// Ambiguous duplicates fail closed (`null`) without falling through.
///
/// Tier 2 applies only when Tier 1 finds zero matches and [thumbnail.pageIndex]
/// was recorded from page 1 of a non-series detail gallery before cover dedup,
/// verifying the live opaque-numeric thumbnail (`/data/t/<dir>/<10+d>.<ext>`)
/// vs sequential reader page (`/data/<dir>/<1..6d>.<ext>`) contract. A numeric
/// label must agree with both the candidate page position and filename (under
/// supported zero/one-based offsets); any conflict fails closed.
int? resolveDetailPreviewPageIndex(
  site.ComicPreviewThumbnail thumbnail,
  List<ComicPage> pages,
) {
  final target = _PreviewImageIdentity.tryParse(thumbnail.url);
  if (target == null) return null;
  final parsedPages = <_PreviewImageIdentity?>[
    for (final page in pages) _PreviewImageIdentity.tryParse(page.url),
  ];
  final direct = _matchImageIdentity(target, parsedPages);
  if (direct.status == _ImageMatchStatus.unique) {
    return direct.index;
  }
  if (direct.status == _ImageMatchStatus.ambiguous) {
    return null;
  }

  final pageIndex = thumbnail.pageIndex;
  if (pageIndex == null || pageIndex < 0 || pageIndex >= parsedPages.length) {
    return null;
  }
  final candidate = parsedPages[pageIndex];
  if (candidate == null ||
      !_isVerifiedLiveDivergentStemPair(target, candidate)) {
    return null;
  }
  if (!_isPreviewLabelConsistent(thumbnail.label, pageIndex, candidate)) {
    return null;
  }
  final candidateStemPath = candidate.canonicalMediaStemPath;
  var duplicateCount = 0;
  for (final page in parsedPages) {
    if (page == null) continue;
    if (page.canonicalMediaPath == candidate.canonicalMediaPath ||
        (candidateStemPath != null &&
            page.canonicalMediaStemPath == candidateStemPath)) {
      duplicateCount++;
      if (duplicateCount > 1) return null;
    }
  }
  return pageIndex;
}

int? _matchImage(String url, List<ComicPage> pages) {
  final target = _PreviewImageIdentity.tryParse(url);
  if (target == null) return null;
  final parsedPages = <_PreviewImageIdentity?>[
    for (final page in pages) _PreviewImageIdentity.tryParse(page.url),
  ];
  return _matchImageIdentity(target, parsedPages).index;
}

/// Inline three-column thumbnails from the already fetched detail. A single
/// post-layout check gates the shared two-slot queue by actual row visibility.
/// The optional originals only use the existing page API after a manual action.
class DetailPreview extends StatefulWidget {
  final site.ComicPreviewResult preview;
  final ValueListenable<bool> coverSettled;
  final bool enabled;
  final ValueChanged<site.ComicPreviewThumbnail> onOpenPage;
  final Object? openingTileId;
  final Future<ComicPagesResult> Function()? loadOriginalPages;
  final void Function(ComicPagesResult, int)? onOpenOriginalPage;
  final DetailPreviewImageLoader? imageLoaderForTest;
  final VoidCallback? onViewportCheckForTest;

  const DetailPreview({
    super.key,
    required this.preview,
    required this.coverSettled,
    required this.onOpenPage,
    this.openingTileId,
    this.enabled = true,
    this.loadOriginalPages,
    this.onOpenOriginalPage,
    @visibleForTesting this.imageLoaderForTest,
    @visibleForTesting this.onViewportCheckForTest,
  });

  /// Allows composing previews with an image loader and viewport observer.
  /// Null callbacks retain the default cache loader and viewport behavior.
  const DetailPreview.withDependencies({
    super.key,
    required this.preview,
    required this.coverSettled,
    required this.onOpenPage,
    this.openingTileId,
    this.enabled = true,
    this.loadOriginalPages,
    this.onOpenOriginalPage,
    DetailPreviewImageLoader? imageLoader,
    VoidCallback? onViewportCheck,
  }) : imageLoaderForTest = imageLoader,
       onViewportCheckForTest = onViewportCheck;

  @override
  State<DetailPreview> createState() => _DetailPreviewState();
}

typedef _Tile = ({String url, Object id, VoidCallback open, int? pageNumber});

class _DetailPreviewState extends State<DetailPreview> {
  final _rowKeys = <int, GlobalKey>{};
  final _visibleRows = <int>{};
  final _inFlight = <String, ImageRequestCancelToken>{};
  final _files = <String, String>{};
  final _fileHosts = <String, String>{};
  final _failed = <String>{};
  final _pendingEvictions = <String, Future<void>>{};
  final _reportedDecodeFailures = <String, String>{};
  ScrollPosition? _position;
  ScrollableState? _scrollable;
  bool _listeningToPosition = false;
  bool _routeCurrent = true;
  bool _tickerEnabled = true;
  bool _offstage = false;
  bool _scheduled = false;
  double? _lastLayoutWidth;
  int _lastRowCount = 0;
  Size? _lastViewportSize;
  List<_Tile> _originals = const [];
  int _revealed = 0;
  int _originalGeneration = 0;
  bool _loadingOriginals = false;
  bool _failedOriginals = false;
  bool _noMoreOriginals = false;

  /// Opaque routes disable tickers; transient dialogs keep tickers enabled.
  bool get _isVisible => widget.enabled && _tickerEnabled && !_offstage;
  bool get _canLoad => _isVisible && widget.coverSettled.value;
  bool get _active => _isVisible && _routeCurrent;
  bool get _hasPendingTiles => _tiles.any(
    (tile) =>
        !_files.containsKey(tile.url) &&
        !_failed.contains(tile.url) &&
        !_inFlight.containsKey(tile.url),
  );

  bool get _needsViewportCheck =>
      _canLoad && (_inFlight.isNotEmpty || _hasPendingTiles);
  bool get _canRevealOriginals =>
      widget.loadOriginalPages != null &&
      widget.onOpenOriginalPage != null &&
      !widget.preview.hasThumbnails;
  bool get _showOriginalButton =>
      _canRevealOriginals &&
      !_noMoreOriginals &&
      (_originals.isEmpty || _revealed < _originals.length);
  List<_Tile> get _tiles => widget.preview.isSeries
      ? const []
      : widget.preview.hasThumbnails
      ? [
          for (final item in widget.preview.thumbnails.take(
            site.defaultMaxPreviewThumbnails,
          ))
            (
              url: item.url,
              id: item.photoId,
              open: () => widget.onOpenPage(item),
              pageNumber: null,
            ),
        ]
      : _originals.take(_revealed).toList(growable: false);

  @override
  void initState() {
    super.initState();
    widget.coverSettled.addListener(_handleVisibilityChange);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _tickerEnabled = TickerMode.of(context);
    final scrollable = Scrollable.maybeOf(context);
    _scrollable = scrollable;
    final position = scrollable?.position;
    if (!identical(_position, position)) {
      if (_listeningToPosition) {
        _position?.removeListener(_scheduleVisibilityCheck);
        _listeningToPosition = false;
      }
      _position = position;
    }
    _offstage = _isInsideOffstage();
    _handleVisibilityChange();
  }

  @override
  void didUpdateWidget(covariant DetailPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.coverSettled, widget.coverSettled)) {
      oldWidget.coverSettled.removeListener(_handleVisibilityChange);
      widget.coverSettled.addListener(_handleVisibilityChange);
    }
    if (!identical(oldWidget.preview, widget.preview) ||
        oldWidget.enabled != widget.enabled) {
      _cancelAll();
      _files.clear();
      _fileHosts.clear();
      _failed.clear();
      _reportedDecodeFailures.clear();
      _rowKeys.clear();
      _visibleRows.clear();
      _lastLayoutWidth = null;
      _lastRowCount = 0;
      _lastViewportSize = null;
      _originalGeneration++;
      _originals = const [];
      _revealed = 0;
      _loadingOriginals = false;
      _failedOriginals = false;
      _noMoreOriginals = false;
    }
    _offstage = _isInsideOffstage();
    _handleVisibilityChange();
  }

  @override
  void dispose() {
    _cancelAll();
    if (_listeningToPosition) {
      _position?.removeListener(_scheduleVisibilityCheck);
      _listeningToPosition = false;
    }
    _position = null;
    _scrollable = null;
    widget.coverSettled.removeListener(_handleVisibilityChange);
    super.dispose();
  }

  void _cancelAll() {
    for (final token in List<ImageRequestCancelToken>.of(_inFlight.values)) {
      token.cancel();
    }
  }

  void _syncScrollListener() {
    final shouldListen = mounted && _position != null && _needsViewportCheck;
    if (shouldListen == _listeningToPosition) return;
    if (shouldListen) {
      _position!.addListener(_scheduleVisibilityCheck);
      _listeningToPosition = true;
    } else {
      _position?.removeListener(_scheduleVisibilityCheck);
      _listeningToPosition = false;
    }
  }

  bool _isInsideOffstage() {
    var hidden = false;
    context.visitAncestorElements((element) {
      final ancestor = element.widget;
      if (ancestor is Offstage && ancestor.offstage) {
        hidden = true;
        return false;
      }
      return true;
    });
    return hidden;
  }

  void _handleVisibilityChange() {
    if (!_canLoad) _cancelAll();
    _syncScrollListener();
    if (_needsViewportCheck) {
      _scheduleVisibilityCheck();
    }
  }

  void _scheduleVisibilityCheck() {
    if (_scheduled || !mounted || !_needsViewportCheck) return;
    _scheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _checkViewport();
    });
    binding.ensureVisualUpdate();
  }

  void _checkViewport() {
    _visibleRows.clear();
    if (!_needsViewportCheck) {
      _syncScrollListener();
      return;
    }
    widget.onViewportCheckForTest?.call();
    final scrollable = _scrollable;
    final object = scrollable != null && scrollable.mounted
        ? scrollable.context.findRenderObject()
        : null;
    final viewport = object is RenderBox && object.attached && object.hasSize
        ? object
        : null;
    final bounds = Offset.zero & (viewport?.size ?? MediaQuery.sizeOf(context));
    for (final entry in _rowKeys.entries) {
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport);
      final bottom = box.localToGlobal(
        box.size.bottomRight(Offset.zero),
        ancestor: viewport,
      );
      if (top.isFinite &&
          bottom.isFinite &&
          bounds.overlaps(Rect.fromPoints(top, bottom))) {
        _visibleRows.add(entry.key);
      }
    }
    final visible = _visibleTiles().map((tile) => tile.url).toSet();
    for (final entry in List<MapEntry<String, ImageRequestCancelToken>>.of(
      _inFlight.entries,
    )) {
      if (!visible.contains(entry.key)) entry.value.cancel();
    }
    _fillSlots();
    _syncScrollListener();
  }

  Iterable<_Tile> _visibleTiles() sync* {
    final tiles = _tiles;
    for (var index = 0; index < tiles.length; index++) {
      if (_visibleRows.contains(index ~/ _columns)) yield tiles[index];
    }
  }

  void _fillSlots() {
    if (!_canLoad || _scheduled) return;
    for (final tile in _visibleTiles()) {
      if (_inFlight.length >= detailPreviewMaxConcurrent) return;
      final url = tile.url;
      if (_inFlight.containsKey(url) ||
          _files.containsKey(url) ||
          _failed.contains(url)) {
        continue;
      }
      final token = ImageRequestCancelToken();
      _inFlight[url] = token;
      unawaited(_load(url, token));
    }
  }

  String? _currentHostOrNull() {
    try {
      return host_config.host;
    } catch (_) {
      return null;
    }
  }

  void _trackEviction(String url, Future<void> Function() action) {
    final previous = _pendingEvictions[url];
    Future<void> run() async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      try {
        await action();
      } catch (_) {}
    }

    final tracked = run();
    _pendingEvictions[url] = tracked;
    unawaited(
      tracked.whenComplete(() {
        if (identical(_pendingEvictions[url], tracked)) {
          _pendingEvictions.remove(url);
        }
      }),
    );
  }

  void _handleDecodeError(String url, String path, int decode) {
    if (_reportedDecodeFailures[url] == path) return;
    _reportedDecodeFailures[url] = path;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_reportedDecodeFailures[url] == path) {
        _reportedDecodeFailures.remove(url);
      }
      if (!mounted || _files[url] != path) return;
      final cachedHost = _fileHosts.remove(url);
      final useRealCache =
          widget.imageLoaderForTest == null && cachedHost != null;
      _trackEviction(url, () async {
        await invalidateResolvedImagePath(path, url: url, cacheWidth: decode);
        if (useRealCache) {
          await evictCorruptedCachedImage(
            host: cachedHost,
            url: url,
            expectedLocalPath: path,
            decodeWidth: decode,
          );
        }
      });
      setState(() {
        _files.remove(url);
        _failed.add(url);
      });
      _syncScrollListener();
    });
  }

  Future<void> _load(String url, ImageRequestCancelToken token) async {
    final customLoader = widget.imageLoaderForTest;
    final activeHost = customLoader == null ? _currentHostOrNull() : null;
    try {
      final pendingEviction = _pendingEvictions[url];
      if (pendingEviction != null) {
        await pendingEviction;
        if (!mounted || token.isCancelled) return;
      }
      final result =
          await (customLoader?.call(url, token) ??
              methods.cacheImage(
                url,
                priority: ImageLoadPriority.prefetch,
                cancelToken: token,
              ));

      if (!mounted || token.isCancelled) return;
      setState(() {
        if (result.localPath.isEmpty) {
          _fileHosts.remove(url);
          _failed.add(url);
        } else {
          _reportedDecodeFailures.remove(url);
          if (activeHost != null) {
            _fileHosts[url] = activeHost;
          }
          _files[url] = result.localPath;
        }
      });
    } catch (_) {
      if (mounted && !token.isCancelled) {
        setState(() {
          _fileHosts.remove(url);
          _failed.add(url);
        });
      }
    } finally {
      if (identical(_inFlight[url], token)) {
        _inFlight.remove(url);
      }
      if (mounted) {
        _fillSlots();
        _syncScrollListener();
      }
    }
  }

  Future<void> _revealOriginal() async {
    if (!_active || _loadingOriginals || _noMoreOriginals) return;
    if (_originals.isNotEmpty) {
      if (_revealed < _originals.length) {
        setState(() => _revealed++);
        _syncScrollListener();
        _scheduleVisibilityCheck();
      }
      return;
    }
    final load = widget.loadOriginalPages;
    final open = widget.onOpenOriginalPage;
    if (load == null || open == null) return;
    final generation = ++_originalGeneration;
    setState(() {
      _loadingOriginals = true;
      _failedOriginals = false;
    });
    try {
      final result = await load();
      if (!mounted || generation != _originalGeneration || !_active) return;
      final cover = widget.preview.coverUrl;
      final coverIndex = cover == null
          ? null
          : _matchImage(cover, result.pages);
      final indices = Iterable<int>.generate(result.pages.length)
          .where(
            (index) =>
                index != coverIndex &&
                result.pages[index].url.trim().isNotEmpty,
          )
          .take(_maxOriginals);
      setState(() {
        _originals = [
          for (final index in indices)
            (
              url: result.pages[index].url.trim(),
              id: 'original-$index',
              open: () => open(result, index),
              pageNumber: index + 1,
            ),
        ];
        _revealed = _originals.isEmpty ? 0 : 1;
        _failedOriginals = false;
        _noMoreOriginals = _originals.isEmpty;
      });
    } catch (_) {
      if (mounted && generation == _originalGeneration && _active) {
        setState(() => _failedOriginals = true);
      }
    } finally {
      if (mounted && generation == _originalGeneration) {
        setState(() => _loadingOriginals = false);
        _syncScrollListener();
        _scheduleVisibilityCheck();
      }
    }
  }

  String _originalButtonLabel() {
    if (_loadingOriginals) return '加载中…';
    if (_failedOriginals) return '重试';
    if (_originals.isEmpty) return '加载预览图';
    final nextPage = _originals[_revealed].pageNumber;
    return nextPage != null ? '加载第 $nextPage 页' : '加载预览图';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.preview.isSeries) return const SizedBox.shrink();
    final tiles = _tiles;
    final showOriginalButton = _showOriginalButton;
    if (tiles.isEmpty && !showOriginalButton) return const SizedBox.shrink();
    final viewportSize = MediaQuery.sizeOf(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = math.max(
            1.0,
            (constraints.maxWidth - 2 * _gap) / _columns,
          );
          final rows = (tiles.length + _columns - 1) ~/ _columns;
          final decode = (width * MediaQuery.devicePixelRatioOf(context))
              .round()
              .clamp(1, _maxDecodeWidth);
          final layoutChanged =
              _lastLayoutWidth != constraints.maxWidth ||
              _lastRowCount != rows ||
              _lastViewportSize != viewportSize;
          _lastLayoutWidth = constraints.maxWidth;
          _lastRowCount = rows;
          _lastViewportSize = viewportSize;
          _rowKeys.removeWhere((row, _) => row >= rows);
          if (_needsViewportCheck && (layoutChanged || _visibleRows.isEmpty)) {
            _scheduleVisibilityCheck();
          }
          return Column(
            key: detailPreviewGridKey,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var row = 0; row < rows; row++) ...[
                if (row > 0) const SizedBox(height: _gap),
                Row(
                  key: _rowKeys.putIfAbsent(row, () => GlobalKey()),
                  children: [
                    for (var column = 0; column < _columns; column++) ...[
                      if (column > 0) const SizedBox(width: _gap),
                      Expanded(
                        child: SizedBox(
                          height: width * 1.38,
                          child: row * _columns + column < tiles.length
                              ? _buildTile(
                                  tiles[row * _columns + column],
                                  row * _columns + column,
                                  decode,
                                )
                              : null,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (showOriginalButton)
                TextButton(
                  key: detailPreviewOriginalButtonKey,
                  onPressed: _active && !_loadingOriginals
                      ? _revealOriginal
                      : null,
                  child: Text(_originalButtonLabel()),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTile(_Tile tile, int index, int decode) {
    final path = _files[tile.url];
    final isOpening =
        widget.openingTileId != null && widget.openingTileId == tile.id;
    final label = tile.pageNumber != null
        ? '第 ${tile.pageNumber} 页'
        : '预览 ${index + 1}';
    return Semantics(
      button: true,
      label: '$label，点击阅读对应页',
      child: Material(
        key: ValueKey('DETAIL_PREVIEW_TILE_${tile.id}'),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (path != null)
              Image.file(
                File(path),
                cacheWidth: decode,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) {
                  _handleDecodeError(tile.url, path, decode);
                  return const SizedBox.expand();
                },
              ),
            InkWell(
              onTap: _active && widget.openingTileId == null ? tile.open : null,
            ),
            if (_failed.contains(tile.url))
              Center(
                child: IconButton(
                  tooltip: '重试$label',
                  onPressed: !_canLoad
                      ? null
                      : () {
                          setState(() => _failed.remove(tile.url));
                          _syncScrollListener();
                          _scheduleVisibilityCheck();
                        },
                  icon: const Icon(Icons.refresh, size: 20),
                ),
              ),
            if (isOpening)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    key: ValueKey('DETAIL_PREVIEW_OPENING_${tile.id}'),
                    color: Colors.black38,
                    alignment: Alignment.center,
                    child: const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.bottomCenter,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: Container(
                    margin: const EdgeInsets.all(4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 10),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
