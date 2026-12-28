import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/offline.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/comic_detail_selectable_title.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/download_info_screen.dart';
import 'package:wnacg/screens/exporting_screen.dart';

class _BlockingHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _BlockingHttpClient(this);
  }
}

class _BlockingHttpClient implements HttpClient {
  _BlockingHttpClient(this._owner);

  final _BlockingHttpOverrides _owner;

  Never _block() {
    _owner.blockedRequests++;
    throw const SocketException('Network disabled in offline widget test');
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => _block();

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _block();

  @override
  dynamic noSuchMethod(Invocation invocation) => _block();
}

ComicDownloadDto _makeDownloadDto({
  int id = 810001,
  String title = '测试离线漫画',
  int status = downloads_backend.downloadStatusPending,
  int pageCount = 10,
  int pageDown = 3,
  bool deleting = false,
}) {
  return ComicDownloadDto(
    host: 'https://offline.invalid',
    id: id,
    cover: '',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: deleting,
    coverPath: '',
  );
}

ComicDownloadInfoDto _makeDownloadInfo({
  int id = 810001,
  String title = '测试离线漫画',
  int status = downloads_backend.downloadStatusPending,
  int pageCount = 10,
  int pageDown = 3,
  bool deleting = false,
  List<String> labels = const <String>[],
  List<String> tags = const <String>[],
  String description = '',
}) {
  return ComicDownloadInfoDto(
    host: 'https://offline.invalid',
    id: id,
    cover: '',
    title: title,
    status: status,
    coverDownload: false,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: deleting,
    labels: labels,
    tags: tags,
    description: description,
  );
}

Future<void> _drainDbBarrier(WidgetTester tester, {int passes = 2}) async {
  for (var pass = 0; pass < passes; pass++) {
    await tester.pump();
    var done = false;
    Object? error;
    StackTrace? stackTrace;
    unawaited(
      db
          .rawQuery('SELECT 1')
          .then<void>(
            (_) => done = true,
            onError: (Object e, StackTrace s) {
              error = e;
              stackTrace = s;
              done = true;
            },
          ),
    );
    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 5)) {
        fail('Timed out draining pending SQLite queries');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace!);
    }
    await tester.pump();
  }
}

Future<void> _unmountAndDrain(WidgetTester tester) async {
  await _drainDbBarrier(tester);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await _drainDbBarrier(tester, passes: 1);
}

void main() {
  late Directory tempDir;
  late _BlockingHttpOverrides offlineGuard;

  setUp(() async {
    offlineGuard = _BlockingHttpOverrides();
    HttpOverrides.global = offlineGuard;
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_info_screen_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    await initContentConvert();
    await initDragRegionLock();
    await initFullScreenPageNumber();
    await initGestureSpeed();
    await initNoReaderAnime();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderScrollByScreenPercentage();
    await initReaderSideInset();
    await initReaderSliderPosition();
    await initReaderTwoPageDirection();
    await initReaderType();
    await initReaderWheel();
    await initReaderZoomScale();
    await initShowViewedMark();
    await initTwoPageDirection();
    await initVolumeController();
  });

  tearDown(() async {
    ToastManager().dismissAll(showAnim: false);
    HttpOverrides.global = null;
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets(
    'active download shows live progress, stops polling when covered/backgrounded/disposed, and enables read on completion',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final navKey = GlobalKey<NavigatorState>();

      var loadCalls = 0;
      var currentInfo = _makeDownloadInfo(
        id: 810001,
        title: '下载中测试漫画',
        status: downloads_backend.downloadStatusPending,
        pageCount: 10,
        pageDown: 3,
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810001,
              title: '下载中测试漫画',
              status: downloads_backend.downloadStatusPending,
              pageCount: 10,
              pageDown: 3,
            ),
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 80),
            loadDownloadInfoForTest: (int comicId) async {
              loadCalls++;
              return currentInfo;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoStatusBannerKey), findsOneWidget);
      expect(find.text('下载中'), findsOneWidget);
      expect(find.text('3 / 10'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.byKey(downloadInfoRetryButtonKey), findsNothing);
      expect(find.byKey(downloadInfoOnlineDetailButtonKey), findsOneWidget);

      final readFabPending = tester.widget<FloatingActionButton>(
        find.byKey(const Key('READ_BUTTON')),
      );
      expect(readFabPending.onPressed, isNull);

      // Progress advances while visible and busy.
      currentInfo = _makeDownloadInfo(
        id: 810001,
        title: '下载中测试漫画',
        status: downloads_backend.downloadStatusPending,
        pageCount: 10,
        pageDown: 7,
      );
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pump();
      expect(find.text('7 / 10'), findsOneWidget);
      final callsAfterTick = loadCalls;
      expect(callsAfterTick, greaterThanOrEqualTo(2));

      // Covering the route stops polling.
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Covering Route')),
        ),
      );
      await tester.pumpAndSettle();
      final callsWhileCovered = loadCalls;
      await tester.pump(const Duration(milliseconds: 250));
      expect(loadCalls, callsWhileCovered);

      // Popping back resumes visibility and triggers a sync.
      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(loadCalls, greaterThan(callsWhileCovered));

      // Backgrounding the app stops polling.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      final callsWhilePaused = loadCalls;
      await tester.pump(const Duration(milliseconds: 250));
      expect(loadCalls, callsWhilePaused);

      // Returning to foreground resumes and busy -> idle triggers final sync.
      currentInfo = _makeDownloadInfo(
        id: 810001,
        title: '下载中测试漫画',
        status: downloads_backend.downloadStatusSuccess,
        pageCount: 10,
        pageDown: 10,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      busy.value = false;
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoStatusBannerKey), findsNothing);
      final readFabCompleted = tester.widget<FloatingActionButton>(
        find.byKey(const Key('READ_BUTTON')),
      );
      expect(readFabCompleted.onPressed, isNotNull);

      final callsBeforeDispose = loadCalls;
      await _unmountAndDrain(tester);
      await tester.pump(const Duration(milliseconds: 250));
      expect(loadCalls, callsBeforeDispose);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'failed download shows failed banner, inline retry preserves pages, and online detail opens ComicInfoScreen',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);

      var retriedIds = <int>[];
      var currentInfo = _makeDownloadInfo(
        id: 810002,
        title: '失败测试漫画',
        status: downloads_backend.downloadStatusFailed,
        pageCount: 12,
        pageDown: 5,
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810002,
              title: '失败测试漫画',
              status: downloads_backend.downloadStatusFailed,
              pageCount: 12,
              pageDown: 5,
            ),
            downloadBusyForTest: busy,
            progressThrottleForTest: const Duration(milliseconds: 80),
            loadDownloadInfoForTest: (int comicId) async => currentInfo,
            retryFailedDownloadForTest: (ComicDownloadInfoDto info) async {
              retriedIds.add(info.id);
              currentInfo = _makeDownloadInfo(
                id: info.id,
                title: info.title,
                status: downloads_backend.downloadStatusPending,
                pageCount: info.pageCount,
                pageDown: info.pageDown,
              );
              busy.value = true;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoStatusBannerKey), findsOneWidget);
      expect(find.text('下载失败'), findsOneWidget);
      expect(find.text('5 / 12'), findsOneWidget);
      expect(find.byKey(downloadInfoRetryButtonKey), findsOneWidget);
      expect(find.byKey(downloadInfoOnlineDetailButtonKey), findsOneWidget);

      final readFab = tester.widget<FloatingActionButton>(
        find.byKey(const Key('READ_BUTTON')),
      );
      expect(readFab.onPressed, isNull);
      expect(offlineGuard.blockedRequests, 0);

      // Tap inline retry -> calls retry callback, preserves 5 / 12, transitions to pending.
      await tester.ensureVisible(find.byKey(downloadInfoRetryButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoRetryButtonKey));
      await tester.pump();
      await tester.pump();

      expect(retriedIds, <int>[810002]);
      expect(find.text('下载中'), findsOneWidget);
      expect(find.text('5 / 12'), findsOneWidget);
      expect(find.byKey(downloadInfoRetryButtonKey), findsNothing);

      // Tap online detail -> pushes ComicInfoScreen.
      await tester.ensureVisible(find.byKey(downloadInfoOnlineDetailButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoOnlineDetailButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ComicInfoScreen), findsOneWidget);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));
      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'deleting download disables read CTA, hides retry, and explains deletion is in progress',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810003,
              title: '删除中测试漫画',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 8,
              pageDown: 8,
              deleting: true,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (int comicId) async => _makeDownloadInfo(
              id: 810003,
              title: '删除中测试漫画',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 8,
              pageDown: 8,
              deleting: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoStatusBannerKey), findsOneWidget);
      expect(find.text('正在删除中'), findsOneWidget);
      expect(find.textContaining('删除中'), findsWidgets);
      expect(find.byKey(downloadInfoRetryButtonKey), findsNothing);

      final readFab = tester.widget<FloatingActionButton>(
        find.byKey(const Key('READ_BUTTON')),
      );
      expect(readFab.onPressed, isNull);
      expect(offlineGuard.blockedRequests, 0);

      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'completed download shows loading indicator on DetailReadingActionGroup while offlineDownloadPages is in flight and recovers on error',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);
      var pagesCalls = 0;
      late Completer<ComicPagesResult> pagesCompleter;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810004,
              title: '已完成测试漫画',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 5,
              pageDown: 5,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (int comicId) async => _makeDownloadInfo(
              id: 810004,
              title: '已完成测试漫画',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 5,
              pageDown: 5,
            ),
            loadOfflinePagesForTest: (int comicId) {
              pagesCalls++;
              return pagesCompleter.future;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 1. Error path: enters loading state, blocks duplicate tap, clears loading on error toast.
      pagesCompleter = Completer<ComicPagesResult>();
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await tester.pump();

      final actionGroupLoading = tester.widget<DetailReadingActionGroup>(
        find.byType(DetailReadingActionGroup),
      );
      expect(actionGroupLoading.enabled, isTrue);
      expect(actionGroupLoading.loading, isTrue);
      expect(
        find.descendant(
          of: find.byType(DetailReadingActionGroup),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      // Duplicate tap while loading is ignored.
      await tester.tap(
        find.byKey(const Key('READ_BUTTON')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(pagesCalls, 1);

      pagesCompleter.completeError(
        const OfflineDownloadImageException(
          'Download comic 810004 has no available pages.',
        ),
      );
      await tester.pump();
      await tester.pump();

      final actionGroupIdleAfterError = tester.widget<DetailReadingActionGroup>(
        find.byType(DetailReadingActionGroup),
      );
      expect(actionGroupIdleAfterError.loading, isFalse);
      expect(find.text('无法离线阅读：该漫画没有可阅读的页面'), findsOneWidget);

      // 2. Success path: enters loading state, then pushes ComicReaderScreen and clears loading.
      pagesCompleter = Completer<ComicPagesResult>();
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await tester.pump();
      expect(
        tester
            .widget<DetailReadingActionGroup>(
              find.byType(DetailReadingActionGroup),
            )
            .loading,
        isTrue,
      );

      pagesCompleter.complete(
        const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(caption: '1', url: 'wnacg-download://page/810004/0'),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ComicReaderScreen), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));
      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'renders saved labels, description, ComicDetailSelectableTitle, and ComicDetailTagChip with copy and search parity on 320px width',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (
            MethodCall call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<Object?, Object?>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810005,
              title: '元数据与标签一致性测试漫画标题',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 20,
              pageDown: 20,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (int comicId) async => _makeDownloadInfo(
              id: 810005,
              title: '元数据与标签一致性测试漫画标题',
              status: downloads_backend.downloadStatusSuccess,
              pageCount: 20,
              pageDown: 20,
              labels: const <String>['同人誌', '漢化', '   '],
              tags: const <String>['纯爱', '全彩'],
              description: '这是一段离线保存的漫画简介，用于验证展示一致性。',
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byType(ComicDetailSelectableTitle), findsOneWidget);
      expect(find.byKey(downloadInfoLabelsKey), findsOneWidget);
      expect(find.text('同人誌'), findsOneWidget);
      expect(find.text('漢化'), findsOneWidget);
      expect(find.byKey(downloadInfoDescriptionKey), findsOneWidget);
      expect(find.text('简介'), findsOneWidget);
      expect(find.text('这是一段离线保存的漫画简介，用于验证展示一致性。'), findsOneWidget);
      expect(find.byType(ComicDetailTagChip), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      expect(offlineGuard.blockedRequests, 0);

      // Long-press tag opens action sheet with copy and template quick-save.
      await tester.ensureVisible(find.widgetWithText(ComicDetailTagChip, '纯爱'));
      await tester.pump();
      await tester.longPress(find.widgetWithText(ComicDetailTagChip, '纯爱'));
      await tester.pumpAndSettle();
      expect(find.byKey(comicDetailTagSheetKey), findsOneWidget);
      expect(find.byKey(comicDetailTagSheetAddTemplateKey), findsOneWidget);
      await tester.tap(find.byKey(comicDetailTagSheetCopyKey));
      await tester.pumpAndSettle();
      expect(copiedText, '纯爱');
      expect(find.text('已复制标签'), findsOneWidget);

      // Tap tag opens BrowserScreen(tag: ...).
      await tester.ensureVisible(find.widgetWithText(ComicDetailTagChip, '全彩'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ComicDetailTagChip, '全彩'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(BrowserScreen), findsOneWidget);

      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'DetailReadingActionGroup preserves READ_BUTTON and CONTINUE_READ_BUTTON keys across enabled and loading states',
    (WidgetTester tester) async {
      var primaryTaps = 0;
      var restartTaps = 0;

      Future<void> pumpGroup({
        required bool hasProgress,
        required bool enabled,
        required bool loading,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: DetailReadingActionGroup(
                  hasProgress: hasProgress,
                  primaryLabel: hasProgress ? '继续第 3 页' : '开始阅读',
                  heroTag: 'test_group_hero',
                  enabled: enabled,
                  loading: loading,
                  onPrimaryPressed: () => primaryTaps++,
                  onRestartPressed: hasProgress ? () => restartTaps++ : null,
                ),
              ),
            ),
          ),
        );
      }

      // Disabled with progress: both CONTINUE_READ_BUTTON and READ_BUTTON present and non-interactive.
      await pumpGroup(hasProgress: true, enabled: false, loading: false);
      expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);
      await tester.tap(find.byKey(const Key('CONTINUE_READ_BUTTON')));
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      expect(primaryTaps, 0);
      expect(restartTaps, 0);

      // Loading with progress: shows CircularProgressIndicator and blocks taps on both buttons.
      await pumpGroup(hasProgress: true, enabled: true, loading: true);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(find.byKey(const Key('CONTINUE_READ_BUTTON')));
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      expect(primaryTaps, 0);
      expect(restartTaps, 0);

      // Enabled and idle with progress: both buttons fire callbacks.
      await pumpGroup(hasProgress: true, enabled: true, loading: false);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.byKey(const Key('CONTINUE_READ_BUTTON')));
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      expect(primaryTaps, 1);
      expect(restartTaps, 1);
    },
  );

  testWidgets(
    'failed status card displays sanitized error message, failing mirror host, and inline switch mirror button',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);
      var switchMirrorCalls = 0;

      final failedInfo = ComicDownloadInfoDto(
        host: 'https://old-mirror.invalid',
        id: 810099,
        cover: '',
        title: '诊断展示测试漫画',
        status: downloads_backend.downloadStatusFailed,
        coverDownload: false,
        pageCount: 10,
        pageDown: 3,
        deleting: false,
        labels: const <String>[],
        tags: const <String>[],
        description: '',
        lastErrorCode: 'timeout',
        lastErrorMessage: '连接超时，请稍后重试或切换分流',
        lastErrorHost: 'https://old-mirror.invalid',
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810099,
              title: '诊断展示测试漫画',
              status: downloads_backend.downloadStatusFailed,
              pageCount: 10,
              pageDown: 3,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (int comicId) async => failedInfo,
            chooseHostForTest: (context) async {
              switchMirrorCalls++;
              return true;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoStatusBannerKey), findsOneWidget);
      expect(find.textContaining('连接超时，请稍后重试或切换分流'), findsOneWidget);
      expect(find.textContaining('old-mirror.invalid'), findsOneWidget);
      expect(find.byKey(downloadInfoSwitchMirrorButtonKey), findsOneWidget);

      await tester.ensureVisible(find.byKey(downloadInfoSwitchMirrorButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoSwitchMirrorButtonKey));
      await tester.pump();
      expect(switchMirrorCalls, 1);

      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'completed download renders compact metadata chips, AppBar online detail, export navigation, and delete confirmation with pop',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);
      final sizeCompleter = Completer<int>();
      final deletedIds = <int>[];
      var parentPoppedBack = false;

      final completedDto = _makeDownloadDto(
        id: 810120,
        title: '已完成离线管理测试漫画',
        status: downloads_backend.downloadStatusSuccess,
        pageCount: 48,
        pageDown: 48,
      );
      final completedInfo = _makeDownloadInfo(
        id: 810120,
        title: '已完成离线管理测试漫画',
        status: downloads_backend.downloadStatusSuccess,
        pageCount: 48,
        pageDown: 48,
        labels: const <String>['同人誌'],
        tags: const <String>['全彩'],
        description: '离线详情管理测试简介。',
      );

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: <NavigatorObserver>[routeObserver],
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.35)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('OPEN_DOWNLOAD_INFO_BUTTON'),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => DownloadInfoScreen(
                            completedDto,
                            downloadBusyForTest: busy,
                            loadDownloadInfoForTest: (_) async => completedInfo,
                            loadDownloadSizeForTest: (_) =>
                                sizeCompleter.future,
                            deleteDownloadForTest: (id) async {
                              deletedIds.add(id);
                            },
                          ),
                        ),
                      );
                      parentPoppedBack = true;
                    },
                    child: const Text('打开详情'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(const Key('OPEN_DOWNLOAD_INFO_BUTTON')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Metadata chips appear immediately for 已下载 and page count; size chip appears asynchronously.
      expect(find.byKey(downloadInfoMetadataChipsKey), findsOneWidget);
      expect(find.text('已下载'), findsOneWidget);
      expect(find.text('48 页'), findsOneWidget);
      expect(find.byKey(downloadInfoSizeChipKey), findsNothing);

      // Complete async size lookup -> formatted size chip renders without overflow.
      sizeCompleter.complete((86.4 * 1024 * 1024).round());
      await tester.pump();
      await tester.pump();
      expect(find.byKey(downloadInfoSizeChipKey), findsOneWidget);
      expect(find.text('86.40 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // AppBar actions exist for completed download.
      expect(find.byKey(downloadInfoOnlineDetailButtonKey), findsOneWidget);
      expect(find.byKey(downloadInfoMoreMenuButtonKey), findsOneWidget);

      // Tapping AppBar online detail pushes ComicInfoScreen.
      await tester.tap(find.byKey(downloadInfoOnlineDetailButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ComicInfoScreen), findsOneWidget);
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      // Overflow menu -> 导出漫画 pushes ExportingScreen([info.id]).
      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(downloadInfoExportMenuItemKey), findsOneWidget);
      expect(find.byKey(downloadInfoDeleteMenuItemKey), findsOneWidget);
      await tester.tap(find.byKey(downloadInfoExportMenuItemKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final exportingFinder = find.byType(ExportingScreen);
      expect(exportingFinder, findsOneWidget);
      expect(
        tester.widget<ExportingScreen>(exportingFinder).selected,
        equals(<int>[810120]),
      );
      navKey.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      // Overflow menu -> 删除下载 -> cancel keeps screen open.
      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(downloadInfoDeleteMenuItemKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('确认删除下载'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(deletedIds, isEmpty);
      expect(find.byType(DownloadInfoScreen), findsOneWidget);

      // Overflow menu -> 删除下载 -> confirm deletes and pops back to parent.
      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(downloadInfoDeleteMenuItemKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(deletedIds, equals(<int>[810120]));
      expect(parentPoppedBack, isTrue);
      expect(find.byType(DownloadInfoScreen), findsNothing);
      expect(find.text('已删除《已完成离线管理测试漫画》'), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));
      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'incomplete download disables export in overflow menu and hides metadata chips',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810121,
              title: '未完成下载测试',
              status: downloads_backend.downloadStatusPaused,
              pageCount: 20,
              pageDown: 8,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (_) async => _makeDownloadInfo(
              id: 810121,
              title: '未完成下载测试',
              status: downloads_backend.downloadStatusPaused,
              pageCount: 20,
              pageDown: 8,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoMetadataChipsKey), findsNothing);
      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      final exportItem = tester.widget<PopupMenuItem<dynamic>>(
        find.byKey(downloadInfoExportMenuItemKey),
      );
      final deleteItem = tester.widget<PopupMenuItem<dynamic>>(
        find.byKey(downloadInfoDeleteMenuItemKey),
      );
      expect(exportItem.enabled, isFalse);
      expect(deleteItem.enabled, isTrue);

      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'active download exposes inline pause with busy feedback, menu pause/resume, sim_card_download_outlined export icon, and local error hides mirror switch',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(true);
      addTearDown(busy.dispose);
      final pauseCompleter = Completer<void>();
      final pausedIds = <int>[];
      final resumedIds = <int>[];

      // 1. Active download -> inline pause button + menu pause + sim_card_download_outlined export icon.
      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(
              _makeDownloadDto(
                id: 810201,
                title: '测试暂停下载漫画',
                status: downloads_backend.downloadStatusPending,
                pageCount: 12,
                pageDown: 4,
              ),
              downloadBusyForTest: busy,
              loadDownloadInfoForTest: (_) async => _makeDownloadInfo(
                id: 810201,
                title: '测试暂停下载漫画',
                status: downloads_backend.downloadStatusPending,
                pageCount: 12,
                pageDown: 4,
              ),
              pauseDownloadForTest: (id) {
                pausedIds.add(id);
                return pauseCompleter.future;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(downloadInfoPauseButtonKey), findsOneWidget);
      expect(find.text('暂停下载'), findsOneWidget);

      // Open overflow menu -> pause menu item shown, resume hidden, export icon is sim_card_download_outlined.
      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(downloadInfoPauseMenuItemKey), findsOneWidget);
      expect(find.byKey(downloadInfoResumeMenuItemKey), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(downloadInfoExportMenuItemKey),
          matching: find.byIcon(Icons.sim_card_download_outlined),
        ),
        findsOneWidget,
      );
      // Dismiss menu by tapping barrier.
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Tap inline pause button -> shows busy spinner + 正在暂停….
      await tester.ensureVisible(find.byKey(downloadInfoPauseButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadInfoPauseButtonKey));
      await tester.pump();
      expect(pausedIds, equals(<int>[810201]));
      expect(find.text('正在暂停…'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(downloadInfoPauseButtonKey),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      pauseCompleter.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('已暂停下载《测试暂停下载漫画》'), findsOneWidget);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));

      // 2. Paused download -> overflow menu shows 继续下载 and invokes resumeDownloadForTest.
      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(
              _makeDownloadDto(
                id: 810202,
                title: '测试继续下载漫画',
                status: downloads_backend.downloadStatusPaused,
                pageCount: 12,
                pageDown: 4,
              ),
              downloadBusyForTest: busy,
              loadDownloadInfoForTest: (_) async => _makeDownloadInfo(
                id: 810202,
                title: '测试继续下载漫画',
                status: downloads_backend.downloadStatusPaused,
                pageCount: 12,
                pageDown: 4,
              ),
              resumeDownloadForTest: (id) async {
                resumedIds.add(id);
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(downloadInfoResumeMenuItemKey), findsOneWidget);
      expect(find.byKey(downloadInfoPauseMenuItemKey), findsNothing);
      await tester.tap(find.byKey(downloadInfoResumeMenuItemKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(resumedIds, equals(<int>[810202]));
      expect(find.text('已继续下载《测试继续下载漫画》'), findsOneWidget);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));

      // 3. Local load error renders ContentError without mirror switcher (allowSwitchMirror: false).
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: DownloadInfoScreen(
            _makeDownloadDto(
              id: 810203,
              title: '本地加载失败测试',
              status: downloads_backend.downloadStatusSuccess,
            ),
            downloadBusyForTest: busy,
            loadDownloadInfoForTest: (_) async =>
                throw StateError('local db error'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('切换分流'), findsNothing);

      await _unmountAndDrain(tester);
    },
  );

  testWidgets(
    'completed download supports on-demand integrity check, inline repair banner, mirror switch, healthy confirmation, and offline error handoff',
    (WidgetTester tester) async {
      final busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);

      var currentInfo = _makeDownloadInfo(
        id: 810301,
        title: '星辰之海：失落的古代遗迹',
        status: downloads_backend.downloadStatusSuccess,
        pageCount: 42,
        pageDown: 42,
        tags: const <String>['汉化', '全彩'],
        description: '测试简介内容',
      );
      var checkCalls = 0;
      var repairCalls = 0;
      var mirrorSwitchCalls = 0;
      String? lastRepairHost;

      var nextReport = const downloads_backend.DownloadIntegrityReport(
        comicId: 810301,
        totalPages: 42,
        intactPages: 39,
        missingOrCorruptPageIndices: <int>[6, 17, 30],
        coverExpected: true,
        coverIntact: true,
      );

      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(
              _makeDownloadDto(
                id: 810301,
                title: '星辰之海：失落的古代遗迹',
                status: downloads_backend.downloadStatusSuccess,
                pageCount: 42,
                pageDown: 42,
              ),
              downloadBusyForTest: busy,
              loadDownloadInfoForTest: (_) async => currentInfo,
              loadDownloadSizeForTest: (_) async => 40265318,
              checkIntegrityForTest: (_) async {
                checkCalls++;
                return nextReport;
              },
              repairIntegrityForTest: (id, {String? host}) async {
                repairCalls++;
                lastRepairHost = host;
                currentInfo = _makeDownloadInfo(
                  id: id,
                  title: '星辰之海：失落的古代遗迹',
                  status: downloads_backend.downloadStatusPending,
                  pageCount: 42,
                  pageDown: 39,
                );
                return nextReport;
              },
              chooseHostForTest: (_) async {
                mirrorSwitchCalls++;
                return true;
              },
              loadOfflinePagesForTest: (_) async =>
                  throw const OfflineDownloadImageException(
                    'Download comic 810301 page 6 has an empty local path.',
                  ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 1. Trigger offline read error -> inline recovery card offers direct jump to integrity check.
      await tester.tap(find.text('开始阅读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.byKey(downloadInfoOfflineErrorCheckButtonKey),
        findsOneWidget,
      );

      // Tap direct jump button -> runs integrity check and shows amber alert banner.
      await tester.ensureVisible(
        find.byKey(downloadInfoOfflineErrorCheckButtonKey),
      );
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoOfflineErrorCheckButtonKey));
      await tester.pump();
      await tester.pump();
      expect(checkCalls, 1);
      expect(find.byKey(downloadInfoIntegrityBannerKey), findsOneWidget);
      expect(find.text('检测到 3 页缺失或损坏'), findsOneWidget);
      expect(find.text('39 / 42 页完好'), findsOneWidget);
      expect(find.textContaining('第 7、18、31 页'), findsOneWidget);
      expect(find.byKey(downloadInfoRepairIntegrityButtonKey), findsOneWidget);
      expect(
        find.byKey(downloadInfoIntegritySwitchMirrorButtonKey),
        findsOneWidget,
      );

      // 2. Tap secondary switch-mirror button inside integrity card.
      await tester.ensureVisible(
        find.byKey(downloadInfoIntegritySwitchMirrorButtonKey),
      );
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoIntegritySwitchMirrorButtonKey));
      await tester.pump();
      expect(mirrorSwitchCalls, 1);

      // 3. Tap primary repair button -> invokes selective repair and transitions to live download banner.
      await tester.ensureVisible(
        find.byKey(downloadInfoRepairIntegrityButtonKey),
      );
      await tester.pump();
      await tester.tap(find.byKey(downloadInfoRepairIntegrityButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(repairCalls, 1);
      expect(lastRepairHost, isNotNull);
      expect(find.byKey(downloadInfoStatusBannerKey), findsOneWidget);
      expect(find.text('39 / 42'), findsOneWidget);

      // 4. After completion, trigger overflow menu check on a healthy comic.
      currentInfo = _makeDownloadInfo(
        id: 810301,
        title: '星辰之海：失落的古代遗迹',
        status: downloads_backend.downloadStatusSuccess,
        pageCount: 42,
        pageDown: 42,
      );
      nextReport = const downloads_backend.DownloadIntegrityReport(
        comicId: 810301,
        totalPages: 42,
        intactPages: 42,
        missingOrCorruptPageIndices: <int>[],
        coverExpected: true,
        coverIntact: true,
      );
      busy.value = true;
      busy.value = false;
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byKey(downloadInfoMoreMenuButtonKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(downloadInfoCheckIntegrityMenuItemKey), findsOneWidget);
      await tester.tap(find.byKey(downloadInfoCheckIntegrityMenuItemKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(checkCalls, 2);
      expect(find.text('本地页面校验通过'), findsOneWidget);
      expect(find.text('42 / 42 页完好'), findsOneWidget);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));
      await _unmountAndDrain(tester);
    },
  );
}
