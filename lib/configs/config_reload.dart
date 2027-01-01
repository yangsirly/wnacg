import 'package:flutter/foundation.dart' show debugPrint;

import '../lab/discover/discover_reload.dart'
    show reloadDiscoverAfterExternalStorageWrite;
import '../lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import '../lab/stats/reading_stats_access.dart' show reloadReadingStatsEnabled;
import 'android_display_mode.dart';
import 'app_orientation.dart';
import 'app_update_state.dart';
import 'content_convert.dart';
import 'download_read_auto_clean.dart';
import 'drag_region_lock.dart';
import 'feed_network.dart';
import 'full_screen_page_number.dart';
import 'gesture_speed.dart';
import 'image_cache_limit.dart';
import 'no_reader_anime.dart';
import 'numeric_search_source.dart';
import 'pager_column_number.dart';
import 'pager_controller_mode.dart';
import 'pager_view_mode.dart';
import 'privacy_shield.dart';
import 'reader_background.dart';
import 'reader_chapter_transition.dart';
import 'reader_color_filter.dart';
import 'reader_controller_type.dart';
import 'reader_dim_overlay.dart';
import 'reader_direction.dart';
import 'reader_display_cutout.dart';
import 'reader_eink_flash.dart';
import 'reader_keep_screen_on.dart';
import 'reader_orientation.dart';
import 'reader_scroll_by_screen_percentage.dart';
import 'reader_side_inset.dart';
import 'reader_slider_position.dart';
import 'reader_tap_zone.dart';
import 'reader_trim.dart';
import 'reader_two_page_direction.dart';
import 'reader_type.dart';
import 'reader_wheel.dart';
import 'reader_wide_page.dart';
import 'reader_zoom_scale.dart';
import 'search_exclusion_templates.dart';
import 'show_viewed_mark.dart';
import 'themes.dart';
import 'two_page_direction.dart';
import 'two_page_single_cover.dart';
import 'view_log_clean.dart';
import 'volume_controller.dart';
import 'webtoon_reading_options.dart';
import 'webtoon_scroll_mode.dart';

/// Loads all restorable local preference modules from SQLite `properties` into
/// memory and broadcasts theme updates via [themeEvent].
///
/// Shared by `InitScreen._init` on app startup and [reloadRestoredConfigs]
/// immediately after a local backup restore so restored settings take effect
/// without restarting the app.
Future<void> initRestorablePreferenceConfigs() async {
  await initAndroidDisplayMode();
  await initReaderControllerType();
  await initReaderTapZoneConfig();
  await initReaderDirection();
  await initReaderSliderPosition();
  await initReaderType();
  await initWebToonScrollMode();
  await initWebToonPageGap();
  await initWebToonScrollHideToolbar();
  await initWebToonAutoScrollSpeed();
  await initPagedAutoTurnInterval();
  await initReaderShowChapterTransition();
  await initReaderScrollByScreenPercentage();
  await initReaderZoomScale();
  await initReaderWidePageConfig();
  await reloadAllReaderTrimSettings();
  await initReaderSideInset();
  await initReaderWheel();
  await initDragRegionLock();
  await initGestureSpeed();
  await initFullScreenPageNumber();
  await initShowViewedMark();
  await initTwoPageDirection();
  await initReaderTwoPageDirection();
  await initTwoPageSingleCover();
  await initTheme();
  await initPrivacyShield();
  await initAppUpdateConfig();
  await initPagerColumnCount();
  await initPagerControllerMode();
  await initPagerViewMode();
  await initVolumeController();
  await initReaderKeepScreenOn();
  await initReaderFullscreen();
  await initReaderShowInCutout();
  await initReaderBackground();
  await initReaderDimOverlay();
  await initReaderColorFilter();
  await initReaderEinkFlash();
  await initNoReaderAnime();
  await initAppOrientation();
  await initReaderOrientation();
  await initContentConvert();
  await initAutoDeleteReadDownloads();
  await initImageCacheLimitConfig();
  await initSearchExclusionTemplates();
  await initNumericSearchSource();
}

/// Reloads in-memory preference modules and cached lab state after a local
/// backup restore completes.
///
/// When [reloadPreferences] is true, reloads all restorable appearance, theme
/// (broadcasting [themeEvent]), reader, pager, and preload preferences without
/// running destructive cleanup tasks. When [reloadDiscover] is true, refreshes
/// the cached [discoverEnabled] notifier from storage.
Future<void> reloadRestoredConfigs({
  bool reloadPreferences = true,
  bool reloadDiscover = true,
  bool reloadRecommend = true,
}) async {
  if (reloadPreferences) {
    final steps = <Future<dynamic> Function()>[
      initAndroidDisplayMode,
      initReaderControllerType,
      reloadReaderTapZoneConfig,
      initReaderDirection,
      initReaderSliderPosition,
      initReaderType,
      initWebToonScrollMode,
      initWebToonPageGap,
      initWebToonScrollHideToolbar,
      initWebToonAutoScrollSpeed,
      initPagedAutoTurnInterval,
      initReaderShowChapterTransition,
      initReaderScrollByScreenPercentage,
      initReaderZoomScale,
      reloadReaderWidePageConfig,
      initReaderSideInset,
      initReaderWheel,
      initDragRegionLock,
      initGestureSpeed,
      initFullScreenPageNumber,
      initShowViewedMark,
      initTwoPageDirection,
      initReaderTwoPageDirection,
      initTwoPageSingleCover,
      initTheme,
      initPrivacyShield,
      initAppUpdateConfig,
      initPagerColumnCount,
      initPagerControllerMode,
      initPagerViewMode,
      initVolumeController,
      initReaderKeepScreenOn,
      initReaderFullscreen,
      initReaderShowInCutout,
      initReaderBackground,
      initReaderDimOverlay,
      initReaderColorFilter,
      initReaderEinkFlash,
      initNoReaderAnime,
      initAppOrientation,
      initReaderOrientation,
      initContentConvert,
      reloadAllReaderTrimSettings,
      reloadViewLogCleanConfig,
      reloadAutoDeleteReadDownloads,
      reloadImageCacheLimitConfig,
      reloadSearchExclusionTemplates,
      initNumericSearchSource,
      reloadReadingStatsEnabled,
      feedNetwork.reloadAllowMobilePreload,
      feedNetwork.reloadDownloadOnlyWifi,
    ];
    for (final step in steps) {
      try {
        await step();
      } catch (error) {
        debugPrint('Live config reload step failed: ${error.runtimeType}');
      }
    }
  }
  if (reloadDiscover) {
    await reloadDiscoverAfterExternalStorageWrite();
  }
  if (reloadRecommend) {
    try {
      await labTagRecommendController.reloadAfterExternalStorageWrite();
    } catch (error) {
      debugPrint('Live recommend reload failed: ${error.runtimeType}');
    }
  }
}
