import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';
import '../backend/offline.dart';
import '../basic/commons.dart';
import '../configs/content_convert.dart';
import '../basic/methods.dart';
import 'package:wnacg/basic/entities.dart';
import 'browser_screen.dart';
import 'comic_reader_screen.dart';
import 'components/content_builder.dart';
import 'components/images.dart';
import 'components/quick_resume.dart';

class DownloadInfoScreen extends StatefulWidget {
  final ComicDownloadDto e;

  const DownloadInfoScreen(this.e, {Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _DownloadInfoScreenState();
}

class _DownloadInfoScreenState extends State<DownloadInfoScreen>
    with RouteAware {
  late Future<ComicDownloadInfoDto> _future;
  final ValueNotifier<int> _positionNotifier = ValueNotifier<int>(0);
  ModalRoute<void>? _subscribedRoute;
  int _positionLoadSeq = 0;
  bool _openingReader = false;
  int _openReaderSeq = 0;

  @override
  void initState() {
    super.initState();
    _future = methods.downloadInfo(widget.e.id);
    unawaited(_reloadViewPosition());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _subscribedRoute)) {
      if (_subscribedRoute != null) {
        routeObserver.unsubscribe(this);
      }
      routeObserver.subscribe(this, route);
      _subscribedRoute = route;
    }
  }

  @override
  void didUpdateWidget(covariant DownloadInfoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.e.id != widget.e.id) {
      _openReaderSeq++;
      _openingReader = false;
      _future = methods.downloadInfo(widget.e.id);
      _positionNotifier.value = 0;
      unawaited(_reloadViewPosition());
    }
  }

  @override
  void didPopNext() {
    unawaited(_reloadViewPosition());
  }

  Future<void> _reloadViewPosition() async {
    final requestSeq = ++_positionLoadSeq;
    final comicId = widget.e.id;
    try {
      final nextPosition = await methods.loadViewLog(comicId);
      if (!mounted ||
          requestSeq != _positionLoadSeq ||
          comicId != widget.e.id) {
        return;
      }
      if (_positionNotifier.value != nextPosition) {
        _positionNotifier.value = nextPosition;
      }
    } catch (_) {
      // Best-effort read-progress refresh; ignore errors when unmounted or
      // storage is unavailable.
    }
  }

  @override
  void dispose() {
    _positionLoadSeq++;
    _openReaderSeq++;
    _openingReader = false;
    if (_subscribedRoute != null) {
      routeObserver.unsubscribe(this);
      _subscribedRoute = null;
    }
    _positionNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: CcText(widget.e.title),
      ),
      body: Stack(
        children: [
          ContentBuilder(
            future: _future,
            onRefresh: () async {
              if (!mounted) {
                return;
              }
              setState(() {
                _future = methods.downloadInfo(widget.e.id);
              });
            },
            successBuilder: (BuildContext context,
                AsyncSnapshot<ComicDownloadInfoDto> snapshot) {
              var item = snapshot.data!;
              var mq = MediaQuery.of(context);
              var imageWidth = (mq.size.width < mq.size.height)
                  ? mq.size.width
                  : mq.size.height;
              imageWidth = imageWidth / 2;
              return ListView(
                children: [
                  Container(height: 20),
                  Align(
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: imageWidth,
                      child: ClipRRect(
                        borderRadius:
                            const BorderRadius.all(Radius.circular(4.0)),
                        child: HorizontalStretchComicImage(
                          key: ValueKey(
                            'download_info_cover_${item.id}_${item.coverDownload}',
                          ),
                          url: methods.offlineDownloadCoverUri(item.id),
                          originSize: Size(
                            coverWidth.toDouble(),
                            coverHeight.toDouble(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Container(height: 20),
                  Container(
                    margin: const EdgeInsets.only(left: 20, right: 20),
                    child: CcText(
                      widget.e.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Container(height: 10),
                  Container(
                    margin: const EdgeInsets.only(left: 20, right: 20),
                    child: Wrap(
                      children: (item.tags.map(_buildTag)).toList(),
                    ),
                  ),
                  const SizedBox(height: 132),
                ],
              );
            },
          ),
          FutureBuilder<ComicDownloadInfoDto>(
            future: _future,
            builder: (BuildContext context,
                AsyncSnapshot<ComicDownloadInfoDto> snapshot) {
              if (snapshot.connectionState != ConnectionState.done ||
                  snapshot.hasError) {
                return const SizedBox.shrink();
              }
              final info = snapshot.data;
              return ValueListenableBuilder<int>(
                valueListenable: _positionNotifier,
                builder: (BuildContext context, int position, _) {
                  final hasProgress = position > 0;
                  final pageCount = info?.pageCount ?? 0;
                  final displayPage = (pageCount > 0
                          ? position.clamp(0, pageCount - 1)
                          : position) +
                      1;
                  return SafeArea(
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 20, bottom: 24),
                        child: DetailReadingActionGroup(
                          hasProgress: hasProgress,
                          primaryLabel: hasProgress
                              ? '继续第 $displayPage 页'
                              : '开始阅读',
                          heroTag: hasProgress
                              ? 'download_info_continue_read'
                              : 'download_info_read',
                          onPrimaryPressed: () {
                            _openOfflineReader(
                              info: info,
                              initRank: hasProgress ? position : 0,
                            );
                          },
                          onRestartPressed: hasProgress
                              ? () {
                                  _openOfflineReader(info: info, initRank: 0);
                                }
                              : null,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }

  bool _isCurrentRoute() {
    final route = _subscribedRoute ?? ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  Future<void> _openOfflineReader({
    ComicDownloadInfoDto? info,
    int initRank = 0,
  }) async {
    if (_openingReader || !_isCurrentRoute()) {
      return;
    }
    final openSeq = ++_openReaderSeq;
    _openingReader = true;
    final comicId = widget.e.id;
    final title = widget.e.title;
    try {
      final pagesResult = await methods.offlineDownloadPages(comicId);
      if (!mounted ||
          openSeq != _openReaderSeq ||
          comicId != widget.e.id ||
          !_isCurrentRoute()) {
        return;
      }
      final safeInitRank = pagesResult.pages.isEmpty || initRank < 0
          ? 0
          : (initRank >= pagesResult.pages.length
              ? pagesResult.pages.length - 1
              : initRank);
      final comicInfo = info == null
          ? null
          : ComicInfo(
              labels: info.labels,
              tags: info.tags,
              description: info.description,
            );
      ComicPagesResult? prefetched = pagesResult;
      Future<ComicPagesResult> loadResult() {
        final initial = prefetched;
        if (initial != null) {
          prefetched = null;
          return Future<ComicPagesResult>.value(initial);
        }
        return methods.offlineDownloadPages(comicId);
      }

      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (BuildContext context) {
            return ComicReaderScreen(
              comic: ComicSimple(
                id: comicId,
                cover: methods.offlineDownloadCoverUri(comicId),
                title: title,
                favouriteId: 0,
              ),
              comicInfo: comicInfo,
              initRank: safeInitRank,
              loadResult: loadResult,
            );
          },
        ),
      );
    } catch (e) {
      if (!mounted ||
          openSeq != _openReaderSeq ||
          comicId != widget.e.id ||
          !_isCurrentRoute()) {
        return;
      }
      defaultToast(context, _formatOfflineReadError(e));
    } finally {
      if (openSeq == _openReaderSeq) {
        _openingReader = false;
      }
    }
  }

  String _formatOfflineReadError(Object error) {
    if (error is OfflineDownloadImageException) {
      final msg = error.message;
      if (msg.contains('is being deleted')) {
        return '无法离线阅读：该漫画正在删除中';
      }
      if (msg.contains('was not found')) {
        return '无法离线阅读：未找到该下载记录';
      }
      if (msg.contains('is incomplete') ||
          msg.contains('is not completed') ||
          msg.contains('page records are incomplete')) {
        return '无法离线阅读：该漫画尚未下载完成，请等待或重新下载';
      }
      if (msg.contains('no available pages')) {
        return '无法离线阅读：该漫画没有可阅读的页面';
      }
      if (msg.contains('empty local path') ||
          msg.contains('invalid page_index')) {
        return '无法离线阅读：本地页面记录异常，请尝试重新下载';
      }
      return '无法离线阅读：本地下载数据异常，请稍后重试或重新下载';
    }
    if (error is FileSystemException) {
      return '无法离线阅读：本地文件暂不可访问，请检查存储空间或权限后重试';
    }
    return '暂时无法打开已下载的内容，请稍后重试';
  }

  Widget _buildTag(String tag) {
    return GestureDetector(
      onTap: () {
        Navigator.of(context)
            .push(MaterialPageRoute(builder: (BuildContext context) {
          return BrowserScreen(tag: tag);
        }));
      },
      child: Card(
        child: Text.rich(TextSpan(
          style: const TextStyle(fontSize: 10),
          children: [
            WidgetSpan(
              child: ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(4.0)),
                child: Container(
                  color: Colors.grey.withAlpha(20),
                  padding: const EdgeInsets.only(
                      top: 4, bottom: 4, left: 4, right: 4),
                  child: CcText(tag),
                ),
              ),
            ),
          ],
        )),
      ),
    );
  }
}
