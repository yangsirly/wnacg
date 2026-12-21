import 'dart:async';
import '../backend/downloads.dart' show resumeDownloads;
import 'package:flutter/material.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';

import '../configs/android_display_mode.dart';
import '../configs/content_convert.dart';
import '../configs/android_version.dart';
import '../configs/app_orientation.dart';
import '../configs/auto_clean.dart';
import '../configs/download_foreground_notice.dart';
import '../configs/download_thread_count.dart';
import '../configs/full_screen_page_number.dart';
import '../configs/drag_region_lock.dart';
import '../configs/gesture_speed.dart';
import '../configs/login_state.dart';
import '../configs/reader_controller_type.dart';
import '../configs/reader_direction.dart';
import '../configs/reader_scroll_by_screen_percentage.dart';
import '../configs/reader_slider_position.dart';
import '../configs/reader_two_page_direction.dart';
import '../configs/reader_type.dart';
import '../configs/reader_side_inset.dart';
import '../configs/reader_wheel.dart';
import '../configs/reader_zoom_scale.dart';
import '../configs/show_viewed_mark.dart';
import '../configs/two_page_direction.dart';
import '../configs/themes.dart';
import '../configs/versions.dart';
import '../configs/view_log_clean.dart';
import '../configs/volume_controller.dart';
import '../configs/webtoon_scroll_mode.dart';
import '../lab/discover/discover_access.dart';
import 'app_screen.dart';

class InitScreen extends StatefulWidget {
  final Future<void> Function()? ensureStorage;

  const InitScreen({super.key, this.ensureStorage});

  @override
  State<StatefulWidget> createState() => _InitScreenState();
}

class _InitScreenState extends State<InitScreen> {
  bool _failed = false;
  bool _initializing = false;

  Future<void> _init() async {
    await widget.ensureStorage?.call();
    await initAndroidVersion();
    await initAndroidDisplayMode();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initWebToonScrollMode();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await initShowViewedMark();
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVersion();
    await initTheme();
    await initPagerColumnCount();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initNumericSearchSource();
    await initHost();
    await initVolumeController();
    await initNoReaderAnime();
    await initDownloadThreadCount();
    await initDownloadForegroundNotice();
    await initAppOrientation();
    await initContentConvert();
    // Restore local opt-in before AppScreen can start any feed capture.
    // Cached, error-tolerant KV read only; never starts network activity.
    await loadDiscoverEnabled();
    await _runStartupCleanup('cache cleanup config', initAutoCleanConfig);
    await _runStartupCleanup('history cleanup', initViewLogClean);
    if (!mounted) return;
    unawaited(
      Future<void>.sync(() async {
        await initLogin();
      }).catchError((Object error) {
        debugPrint('Login check failed: ${error.runtimeType}');
      }),
    );
    unawaited(
      Future<void>.sync(() async {
        await resumeDownloads();
      }).catchError((Object error) {
        debugPrint('Download recovery failed: ${error.runtimeType}');
      }),
    );
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const AppScreen()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        Future<void>.sync(() async {
          await runStartupAutoCleanIfDue();
        }).catchError((Object error) {
          debugPrint('Startup cache cleanup failed: ${error.runtimeType}');
        }),
      );
    });
  }

  Future<void> _runStartupCleanup(
    String label,
    Future<dynamic> Function() task,
  ) async {
    try {
      await task();
    } on StateError {
      rethrow;
    } catch (error) {
      debugPrint('Startup $label failed: ${error.runtimeType}');
    }
  }

  Future<void> _start() async {
    if (_initializing) return;
    _initializing = true;
    try {
      await _init();
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'wnacg startup',
          context: ErrorDescription('while loading local settings'),
        ),
      );
      if (mounted) {
        setState(() => _failed = true);
      }
    } finally {
      _initializing = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: _failed
            ? TextButton(
                onPressed: () {
                  if (_initializing) return;
                  setState(() => _failed = false);
                  _start();
                },
                child: const Text('本地设置加载失败，点击重试'),
              )
            : const CircularProgressIndicator(),
      ),
    );
  }
}
