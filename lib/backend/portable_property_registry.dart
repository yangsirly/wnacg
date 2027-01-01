import 'package:wnacg/lab/discover/creator_watch.dart'
    show creatorWatchStorageKeyForScope;
import 'package:wnacg/lab/discover/discover_models.dart' show DiscoverSource;
import 'package:wnacg/lab/discover/discover_store.dart'
    show DiscoverRuleRepository;
import 'package:wnacg/lab/recommend/discovery_state_store.dart'
    show discoveryStateStorageKeyForScope;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show
        recommendAccountScopeId,
        recommendGuestAccountScope,
        recommendStorageKeyForScope,
        recommendTombstonesKeyPrefix;

export 'package:wnacg/lab/recommend/recommend_store.dart'
    show
        recommendSchemaV1RootKeys,
        recommendSchemaV2RootKeys,
        recommendSchemaV2StyleKeys;

/// Neutral single source of truth for portable user-preference keys, shared
/// theme/lab property keys, device-local backup keys, and account-scoped
/// logical-to-physical SQLite key resolution.

const String portableViewLogCleanKey = 'viewLog_clean';
const String portableRecommendKey = 'lab_tag_recommend_v1';
const String portableRecommendTombstonesKey = 'recommend_tombstones_v1';
const String portableListsKey = 'lab_shared_reading_lists_v1';
const String portableShelfKey = 'lab_shelf_markers_v1';
const String portableDiscoverEnabledKey = 'lab_discover_enabled_v1';
const String portableDiscoverFeedExclusionsEnabledKey =
    'lab_discover_feed_exclusions_enabled_v1';
const String portableDiscoverUpdatesKey = 'lab_discover_rules_v1:updates';
const String portableDiscoverRankKey = 'lab_discover_rules_v1:rank';
const String portableCreatorWatchKey = 'lab_creator_watch_v1';
const String portableDiscoveryStateKey = 'lab_discovery_state_v1';
const String portableCloudSyncDeviceMetaKey = 'cloud_sync_device_meta_v1';
const String portableThemeModeKey = 'theme.mode';
const String portableThemeLightKey = 'theme.light';
const String portableThemeDarkKey = 'theme.dark';
const String portableThemeCustomsKey = 'theme.customs';

const Set<String> portableThemeKeys = <String>{
  portableThemeModeKey,
  portableThemeLightKey,
  portableThemeDarkKey,
  portableThemeCustomsKey,
};

const Set<String> portableSettingsKeys = <String>{
  'appearance.simple_mode',
  'appearance.reduce_animations',
  'appearance.accent_color',
  'appearance.pure_black_dark_mode',
  'contentConvertMode',
  'full_screen_show_battery',
  'full_screen_show_clock',
  'full_screen_show_page_number',
  'full_screen_page_number_position',
  'gestureSpeed',
  'noReaderAnime',
  'pagedAutoTurnInterval',
  'pager_column_number',
  'pager_controller_mode',
  'pager_view_mode',
  'reader_controller_type',
  'readerAutoMarginTrim',
  'readerAutoMarginTrimPaged',
  'readerDirection',
  'readerEinkFlashColor',
  'readerEinkFlashDurationMs',
  'readerEinkFlashEnabled',
  'readerEinkFlashInterval',
  'readerFilterCustomEnabled',
  'readerFilterCustomRed',
  'readerFilterCustomGreen',
  'readerFilterCustomBlue',
  'readerFilterCustomAlpha',
  'readerFilterCustomBlendMode',
  'readerInvertWidePageSplit',
  'readerLandscapeZoom',
  'readerNavigatePan',
  'readerRotateWidePages',
  'readerScaleType',
  'readerScrollByScreenPercentage',
  'readerShowChapterTransition',
  'readerSideInsetMode',
  'readerSideInsetPortrait',
  'readerSideInsetLandscape',
  'reader_slider_position',
  'readerSplitWidePages',
  'readerTapZoneInvert',
  'readerTapZonePreset',
  'readerTapZoneShowOverlayOnStart',
  'readerTwoPageDirection',
  'readerWheelMode',
  'readerWheelEventsPerPage',
  'readerWheelStepPercent',
  'readerWheelNoAnimation',
  'readerZoomMinScale',
  'readerZoomMaxScale',
  'readerZoomDoubleTapScale',
  'readerZoomStart',
  'readerType',
  'readerType.topToBottom',
  'readerType.leftToRight',
  'readerType.rightToLeft',
  'showViewedMark',
  'twoPageDirection',
  'twoPageSingleCover',
  'volumeController',
  'webtoonAutoScrollSpeed',
  'webtoonPageGap',
  'webtoonScrollHideToolbar',
  'webtoonScrollMode',
  portableViewLogCleanKey,
  'allow_mobile_preload',
  'numeric_search_source',
};

/// Installation-specific state. Never restored or synced.
const appUpdateCachedReleaseProperty = 'app_update.cached_release';
const appUpdateLastPromptedProperty = 'app_update.last_prompted_version';
const deviceLocalUpdateKeys = <String>{
  appUpdateCachedReleaseProperty,
  appUpdateLastPromptedProperty,
  'app_update.auto_check',
  'app_update.last_checked_at',
  'app_update.ignored_version',
};

/// Device-local preference keys preserved by local backup only (excluded from
/// cross-device cloud sync).
const Set<String> deviceLocalBackupPropertyKeys = <String>{
  'imageCacheMaxMb',
  'lab_reading_stats_enabled_v1',
  'androidDisplayMode',
  'appOrientation',
  'dragRegionLock',
  'readerOrientation',
  'search_exclusion_templates_v1',
};

/// Resolves a portable logical property key to the active account-scoped
/// SQLite `properties` key. Guest scope keeps unscoped keys.
String physicalPropertyKeyForLogical(
  String logicalKey, {
  String? accountScope,
}) {
  switch (logicalKey) {
    case portableRecommendKey:
      return recommendStorageKeyForScope(accountScope);
    case portableRecommendTombstonesKey:
      return '$recommendTombstonesKeyPrefix${recommendAccountScopeId(accountScope)}';
    case portableDiscoverUpdatesKey:
      return DiscoverRuleRepository.storageKeyFor(
        DiscoverSource.updates,
        accountScope: accountScope,
      );
    case portableDiscoverRankKey:
      return DiscoverRuleRepository.storageKeyFor(
        DiscoverSource.rank,
        accountScope: accountScope,
      );
    case portableCreatorWatchKey:
      return creatorWatchStorageKeyForScope(accountScope);
    case portableDiscoveryStateKey:
      return discoveryStateStorageKeyForScope(accountScope);
    case portableCloudSyncDeviceMetaKey:
      final scopeId = recommendAccountScopeId(accountScope);
      if (scopeId == recommendGuestAccountScope) {
        return portableCloudSyncDeviceMetaKey;
      }
      return '${portableCloudSyncDeviceMetaKey}_$scopeId';
    default:
      return logicalKey;
  }
}

/// Builds a map from physical account-scoped SQLite `properties` keys back to
/// their portable logical keys for `storage.readBackupProperties`.
Map<String, String> physicalToLogicalPropertyKeyMap(
  Iterable<String> logicalKeys, {
  String? accountScope,
}) {
  return <String, String>{
    for (final logicalKey in logicalKeys)
      physicalPropertyKeyForLogical(logicalKey, accountScope: accountScope):
          logicalKey,
  };
}
