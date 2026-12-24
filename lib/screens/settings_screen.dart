import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/lab/lab_screen.dart';

import '../configs/android_display_mode.dart';
import '../configs/app_orientation.dart';
import '../configs/content_convert.dart';
import '../configs/auto_clean.dart';
import '../configs/download_foreground_notice.dart';
import '../configs/download_read_auto_clean.dart';
import '../configs/feed_network.dart';
import '../configs/full_screen_page_number.dart';
import '../configs/image_cache_clean.dart';
import '../configs/login_state.dart';
import '../configs/numeric_search_source.dart';
import '../configs/pager_column_number.dart';
import '../configs/pager_controller_mode.dart';
import '../configs/pager_view_mode.dart';
import '../configs/reader_background.dart';
import '../configs/reader_keep_screen_on.dart';
import '../configs/reader_tap_zone.dart';
import '../configs/reader_zoom_scale.dart';
import '../configs/show_viewed_mark.dart';
import '../configs/third_party_licenses.dart';
import '../configs/view_log_clean.dart';
import '../configs/volume_controller.dart';
import '../backend/cloud_sync/cloud_sync_binding.dart';
import 'cloud_sync_screen.dart';
import 'downloads_screen.dart';
import 'local_backup_screen.dart';

enum _SettingsEntry {
  divider,
  versionInfo,
  accountAndNetworkHeader,
  loginState,
  host,
  numericSearchSource,
  lab,
  appearanceAndDisplayHeader,
  lightTheme,
  darkTheme,
  contentConvert,
  androidDisplayMode,
  customAccentColor,
  simpleMode,
  reduceAnimations,
  listLayoutHeader,
  pagerViewMode,
  pagerControllerMode,
  pagerColumnNumber,
  readingHeader,
  volumeController,
  readerKeepScreenOn,
  readerBackground,
  readerScaleType,
  readerZoomStart,
  readerTapZonePreset,
  readerTapZoneInvert,
  readerTapZoneOverlay,
  fullScreenPageNumber,
  showViewedMark,
  appOrientation,
  storageAndSyncHeader,
  viewLogClean,
  autoClean,
  imageCacheClean,
  offlineDownloadStorage,
  autoDeleteReadDownloads,
  localBackup,
  cloudSync,
  downloadForegroundNotice,
  downloadOnlyWifi,
  feedPreload,
  aboutAndLicensesHeader,
  thirdPartyLicenses,
}

const Key settingsLabEntryKey = Key('SETTINGS_LAB_ENTRY');
const Key settingsThirdPartyLicensesKey = ValueKey<String>(
  'settings_third_party_licenses',
);

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // Pace initial list inflation across the opening ~40 ms of an animated push
  // (starting from the offstage Hero layout frame) so no single 120 Hz frame
  // bears the synchronous layout cost of every ListTile and SwitchListTile.
  static const List<int> _revealStageCounts = <int>[0, 5, 9, 12, 16];

  late final List<_SettingsEntry> _entries = _buildEntries();
  late final List<Widget?> _builtEntries = List<Widget?>.filled(
    _entries.length,
    null,
  );
  final ImageCacheCleanController _imageCacheController =
      ImageCacheCleanController();
  final DownloadStorageSizeController _downloadStorageController =
      DownloadStorageSizeController();
  int _revealStageIndex = _revealStageCounts.length;
  bool _revealInitialized = false;
  bool _revealScheduled = false;

  static List<_SettingsEntry> _buildEntries() {
    return <_SettingsEntry>[
      _SettingsEntry.versionInfo,
      _SettingsEntry.divider,
      _SettingsEntry.accountAndNetworkHeader,
      _SettingsEntry.loginState,
      _SettingsEntry.host,
      _SettingsEntry.numericSearchSource,
      _SettingsEntry.lab,
      _SettingsEntry.divider,
      _SettingsEntry.appearanceAndDisplayHeader,
      _SettingsEntry.lightTheme,
      _SettingsEntry.darkTheme,
      _SettingsEntry.customAccentColor,
      _SettingsEntry.simpleMode,
      _SettingsEntry.reduceAnimations,
      _SettingsEntry.contentConvert,
      _SettingsEntry.androidDisplayMode,
      _SettingsEntry.divider,
      _SettingsEntry.listLayoutHeader,
      _SettingsEntry.pagerViewMode,
      _SettingsEntry.pagerControllerMode,
      _SettingsEntry.pagerColumnNumber,
      _SettingsEntry.divider,
      _SettingsEntry.readingHeader,
      if (defaultTargetPlatform == TargetPlatform.android)
        _SettingsEntry.volumeController,
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)
        _SettingsEntry.readerKeepScreenOn,
      _SettingsEntry.readerBackground,
      _SettingsEntry.readerScaleType,
      _SettingsEntry.readerZoomStart,
      _SettingsEntry.readerTapZonePreset,
      _SettingsEntry.readerTapZoneInvert,
      _SettingsEntry.readerTapZoneOverlay,
      _SettingsEntry.fullScreenPageNumber,
      _SettingsEntry.showViewedMark,
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)
        _SettingsEntry.appOrientation,
      _SettingsEntry.divider,
      _SettingsEntry.storageAndSyncHeader,
      _SettingsEntry.viewLogClean,
      _SettingsEntry.autoClean,
      _SettingsEntry.imageCacheClean,
      _SettingsEntry.offlineDownloadStorage,
      _SettingsEntry.autoDeleteReadDownloads,
      _SettingsEntry.localBackup,
      _SettingsEntry.cloudSync,
      if (Platform.isAndroid) _SettingsEntry.downloadForegroundNotice,
      _SettingsEntry.downloadOnlyWifi,
      _SettingsEntry.feedPreload,
      _SettingsEntry.divider,
      _SettingsEntry.aboutAndLicensesHeader,
      _SettingsEntry.thirdPartyLicenses,
    ];
  }

  int get _visibleItemCount {
    if (_revealStageIndex >= _revealStageCounts.length) {
      return _entries.length;
    }
    final target = _revealStageCounts[_revealStageIndex];
    return target < _entries.length ? target : _entries.length;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = appShouldReduceMotion(context);
    if (!_revealInitialized) {
      _revealInitialized = true;
      final isFirstRoute = ModalRoute.isFirstOf(context) ?? true;
      final animatingIn = !disableAnimations && !isFirstRoute;
      if (animatingIn) {
        _revealStageIndex = 0;
        _scheduleNextReveal();
      } else {
        _revealStageIndex = _revealStageCounts.length;
      }
      return;
    }
    if (disableAnimations && _revealStageIndex < _revealStageCounts.length) {
      _revealStageIndex = _revealStageCounts.length;
    }
  }

  @override
  void dispose() {
    _imageCacheController.dispose();
    _downloadStorageController.dispose();
    super.dispose();
  }

  void _scheduleNextReveal() {
    if (_revealScheduled || _visibleItemCount >= _entries.length) {
      return;
    }
    _revealScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted) {
        return;
      }
      if (_revealStageIndex < _revealStageCounts.length) {
        setState(() {
          _revealStageIndex++;
        });
        if (_visibleItemCount < _entries.length) {
          _scheduleNextReveal();
        }
      }
    });
  }

  Widget _buildEntry(_SettingsEntry entry) {
    switch (entry) {
      case _SettingsEntry.divider:
        return const Divider();
      case _SettingsEntry.versionInfo:
        return const VersionInfo();
      case _SettingsEntry.accountAndNetworkHeader:
        return const _SettingsSectionHeader(title: '账号与网络');
      case _SettingsEntry.loginState:
        return const LoginStateSetting();
      case _SettingsEntry.host:
        return hostSetting();
      case _SettingsEntry.numericSearchSource:
        return numericSearchSourceSetting();
      case _SettingsEntry.lab:
        return const _LabSettingTile();
      case _SettingsEntry.appearanceAndDisplayHeader:
        return const _SettingsSectionHeader(title: '外观与显示');
      case _SettingsEntry.lightTheme:
        return lightThemeSetting();
      case _SettingsEntry.darkTheme:
        return darkThemeSetting();
      case _SettingsEntry.contentConvert:
        return contentConvertSetting();
      case _SettingsEntry.androidDisplayMode:
        return androidDisplayModeSetting();
      case _SettingsEntry.customAccentColor:
        return customAccentColorSetting();
      case _SettingsEntry.simpleMode:
        return simpleModeSetting();
      case _SettingsEntry.reduceAnimations:
        return reduceAnimationsSetting();
      case _SettingsEntry.listLayoutHeader:
        return const _SettingsSectionHeader(title: '列表与排版');
      case _SettingsEntry.pagerViewMode:
        return pagerViewModeSetting();
      case _SettingsEntry.pagerControllerMode:
        return pagerControllerModeSetting();
      case _SettingsEntry.pagerColumnNumber:
        return pagerColumnNumberSetting();
      case _SettingsEntry.readingHeader:
        return const _SettingsSectionHeader(title: '阅读');
      case _SettingsEntry.volumeController:
        return volumeControllerSetting();
      case _SettingsEntry.readerKeepScreenOn:
        return readerKeepScreenOnSetting();
      case _SettingsEntry.readerBackground:
        return readerBackgroundSetting();
      case _SettingsEntry.readerScaleType:
        return readerScaleTypeSetting();
      case _SettingsEntry.readerZoomStart:
        return readerZoomStartSetting();
      case _SettingsEntry.readerTapZonePreset:
        return readerTapZonePresetSetting();
      case _SettingsEntry.readerTapZoneInvert:
        return readerTapZoneInvertSetting();
      case _SettingsEntry.readerTapZoneOverlay:
        return readerTapZoneOverlaySetting();
      case _SettingsEntry.fullScreenPageNumber:
        return fullScreenPageNumberSetting();
      case _SettingsEntry.showViewedMark:
        return showViewedMarkSetting();
      case _SettingsEntry.appOrientation:
        return appOrientationWidget();
      case _SettingsEntry.storageAndSyncHeader:
        return const _SettingsSectionHeader(title: '存储与同步');
      case _SettingsEntry.viewLogClean:
        return viewLogCleanSetting();
      case _SettingsEntry.autoClean:
        return autoCleanSetting();
      case _SettingsEntry.imageCacheClean:
        return imageCacheCleanSetting(controller: _imageCacheController);
      case _SettingsEntry.offlineDownloadStorage:
        return offlineDownloadStorageTile(
          controller: _downloadStorageController,
          onOpenDownloads: (BuildContext tileContext) async {
            await Navigator.of(tileContext).push(
              MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
            );
          },
        );
      case _SettingsEntry.autoDeleteReadDownloads:
        return autoDeleteReadDownloadsSetting();
      case _SettingsEntry.localBackup:
        return const _LocalBackupSettingTile();
      case _SettingsEntry.cloudSync:
        return const _CloudSyncSettingTile();
      case _SettingsEntry.downloadForegroundNotice:
        return downloadForegroundNoticeSetting();
      case _SettingsEntry.downloadOnlyWifi:
        return const _DownloadOnlyWifiSettingTile();
      case _SettingsEntry.feedPreload:
        return const _FeedPreloadSettingTile();
      case _SettingsEntry.aboutAndLicensesHeader:
        return const _SettingsSectionHeader(title: '关于与许可');
      case _SettingsEntry.thirdPartyLicenses:
        return const _ThirdPartyLicensesTile();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: const Text('设置')),
      body: ListView.builder(
        cacheExtent: 0,
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: false,
        itemCount: _visibleItemCount,
        itemBuilder: (BuildContext context, int index) {
          return _builtEntries[index] ??= _buildEntry(_entries[index]);
        },
      ),
    );
  }
}

class _SettingsSectionHeader extends StatelessWidget {
  final String title;

  const _SettingsSectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
    );
  }
}

class _DownloadOnlyWifiSettingTile extends StatefulWidget {
  const _DownloadOnlyWifiSettingTile();

  @override
  State<_DownloadOnlyWifiSettingTile> createState() =>
      _DownloadOnlyWifiSettingTileState();
}

class _DownloadOnlyWifiSettingTileState
    extends State<_DownloadOnlyWifiSettingTile> {
  @override
  void initState() {
    super.initState();
    unawaited(feedNetwork.ensureInitialized());
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: feedNetwork,
      builder: (BuildContext context, Widget? child) {
        return SwitchListTile.adaptive(
          key: const Key('download_only_wifi_setting'),
          dense: true,
          title: const Text('仅在 Wi-Fi 下下载'),
          subtitle: const Text('默认开启。使用移动数据时暂停离线下载队列并等待 Wi-Fi，可在下载页临时放行本次任务。'),
          value: feedNetwork.downloadOnlyWifi,
          onChanged: (bool value) async {
            await feedNetwork.setDownloadOnlyWifi(value);
          },
        );
      },
    );
  }
}

class _FeedPreloadSettingTile extends StatefulWidget {
  const _FeedPreloadSettingTile();

  @override
  State<_FeedPreloadSettingTile> createState() =>
      _FeedPreloadSettingTileState();
}

class _FeedPreloadSettingTileState extends State<_FeedPreloadSettingTile> {
  @override
  void initState() {
    super.initState();
    unawaited(feedNetwork.ensureInitialized());
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: feedNetwork,
      builder: (BuildContext context, Widget? child) {
        return SwitchListTile.adaptive(
          key: const Key('allow_mobile_preload_setting'),
          dense: true,
          title: const Text('允许使用移动数据预加载'),
          subtitle: const Text('Wi-Fi 下自动预加载。开启后，使用移动数据时也会提前加载列表和封面，可能增加流量消耗。'),
          value: feedNetwork.allowMobilePreload,
          onChanged: (bool value) async {
            await feedNetwork.setAllowMobilePreload(value);
          },
        );
      },
    );
  }
}

class _LabSettingTile extends StatelessWidget {
  const _LabSettingTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: settingsLabEntryKey,
      title: const Text('实验室'),
      subtitle: const Text('阅读偏好与发现筛选等可选实验功能'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const LabScreen(),
          ),
        );
      },
    );
  }
}

class _LocalBackupSettingTile extends StatelessWidget {
  const _LocalBackupSettingTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: localBackupEntryKey,
      title: const Text('本地备份与恢复'),
      subtitle: const Text('导出或预览有限范围的本地数据；备份文件未加密'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => const LocalBackupScreen(),
          ),
        );
      },
    );
  }
}

class _CloudSyncSettingTile extends StatelessWidget {
  const _CloudSyncSettingTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: cloudSyncEntryKey,
      title: const Text('云同步'),
      subtitle: const Text('用恢复码加密阅读偏好、清单和阅读历史，在你自己的同步服务上合并'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (BuildContext context) => CloudSyncScreen(
              model: createCloudSyncScreenModel(),
              onLogin: loginDialog,
            ),
          ),
        );
      },
    );
  }
}

class _ThirdPartyLicensesTile extends StatelessWidget {
  const _ThirdPartyLicensesTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: settingsThirdPartyLicensesKey,
      title: const Text('第三方许可'),
      subtitle: const Text('查看随应用附带的第三方组件许可与声明'),
      onTap: () {
        registerBundledThirdPartyLicenses();
        showLicensePage(
          context: context,
          applicationName: 'wnacg',
          applicationVersion: currentVersionLabel(),
          applicationLegalese: '本页仅展示第三方组件许可与声明，不构成本应用整体授权。',
        );
      },
    );
  }
}
