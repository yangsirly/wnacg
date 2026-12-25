import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/lab/lab_screen.dart';

import '../backend/cloud_sync/cloud_sync_binding.dart';
import '../configs/android_display_mode.dart';
import '../configs/app_orientation.dart';
import '../configs/auto_clean.dart';
import '../configs/content_convert.dart';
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
import '../configs/reader_controller_type.dart';
import '../configs/reader_direction.dart';
import '../configs/reader_display_cutout.dart';
import '../configs/reader_keep_screen_on.dart';
import '../configs/reader_orientation.dart';
import '../configs/reader_tap_zone.dart';
import '../configs/reader_type.dart';
import '../configs/reader_wide_page.dart';
import '../configs/reader_zoom_scale.dart';
import '../configs/show_viewed_mark.dart';
import '../configs/third_party_licenses.dart';
import '../configs/two_page_single_cover.dart';
import '../configs/view_log_clean.dart';
import '../configs/volume_controller.dart';
import '../configs/webtoon_reading_options.dart';
import 'cloud_sync_screen.dart';
import 'downloads_screen.dart';
import 'local_backup_screen.dart';

const Key settingsCategoryAccountKey = Key('SETTINGS_CATEGORY_ACCOUNT');
const Key settingsCategoryAppearanceKey = Key('SETTINGS_CATEGORY_APPEARANCE');
const Key settingsCategoryReadingKey = Key('SETTINGS_CATEGORY_READING');
const Key settingsCategoryStorageKey = Key('SETTINGS_CATEGORY_STORAGE');
const Key settingsLabEntryKey = Key('SETTINGS_LAB_ENTRY');
const Key settingsCategoryAboutKey = Key('SETTINGS_CATEGORY_ABOUT');
const Key settingsThirdPartyLicensesKey = ValueKey<String>(
  'settings_third_party_licenses',
);

enum SettingsCategory { account, appearance, reading, storage, about }

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  void _openCategory(BuildContext context, SettingsCategory category) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            SettingsCategoryScreen(category: category),
      ),
    );
  }

  void _openLab(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const LabScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: const Text('设置')),
      body: ListView(
        children: [
          _SettingsHubTile(
            tileKey: settingsCategoryAccountKey,
            icon: Icons.person_outline,
            title: '账号与同步',
            subtitle: '登录状态、分流地址、云同步与本地备份',
            onTap: () => _openCategory(context, SettingsCategory.account),
          ),
          _SettingsHubTile(
            tileKey: settingsCategoryAppearanceKey,
            icon: Icons.palette_outlined,
            title: '外观与显示',
            subtitle: '主题模式、配色、屏幕方向与列表排版',
            onTap: () => _openCategory(context, SettingsCategory.appearance),
          ),
          _SettingsHubTile(
            tileKey: settingsCategoryReadingKey,
            icon: Icons.menu_book_outlined,
            title: '阅读',
            subtitle: '阅读方向、模式、背景、缩放与触控分区',
            onTap: () => _openCategory(context, SettingsCategory.reading),
          ),
          _SettingsHubTile(
            tileKey: settingsCategoryStorageKey,
            icon: Icons.download_outlined,
            title: '下载与存储',
            subtitle: '离线下载、网络策略、缓存与自动清理',
            onTap: () => _openCategory(context, SettingsCategory.storage),
          ),
          _SettingsHubTile(
            tileKey: settingsLabEntryKey,
            icon: Icons.science_outlined,
            title: '实验室',
            subtitle: '发现筛选与画师关注等可选实验功能',
            onTap: () => _openLab(context),
          ),
          _SettingsHubTile(
            tileKey: settingsCategoryAboutKey,
            icon: Icons.info_outline,
            title: '关于与许可',
            subtitle: '软件版本与第三方开源许可',
            onTap: () => _openCategory(context, SettingsCategory.about),
          ),
        ],
      ),
    );
  }
}

class _SettingsHubTile extends StatelessWidget {
  final Key tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SettingsHubTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: tileKey,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

class SettingsCategoryScreen extends StatefulWidget {
  final SettingsCategory category;

  const SettingsCategoryScreen({super.key, required this.category});

  @override
  State<SettingsCategoryScreen> createState() => _SettingsCategoryScreenState();
}

class _SettingsCategoryScreenState extends State<SettingsCategoryScreen> {
  ImageCacheCleanController? _imageCacheController;
  DownloadStorageSizeController? _downloadStorageController;

  @override
  void initState() {
    super.initState();
    if (widget.category == SettingsCategory.storage) {
      _imageCacheController = ImageCacheCleanController();
      _downloadStorageController = DownloadStorageSizeController();
    }
  }

  @override
  void dispose() {
    _imageCacheController?.dispose();
    _downloadStorageController?.dispose();
    super.dispose();
  }

  String get _title {
    switch (widget.category) {
      case SettingsCategory.account:
        return '账号与同步';
      case SettingsCategory.appearance:
        return '外观与显示';
      case SettingsCategory.reading:
        return '阅读';
      case SettingsCategory.storage:
        return '下载与存储';
      case SettingsCategory.about:
        return '关于与许可';
    }
  }

  List<Widget> _buildChildren() {
    switch (widget.category) {
      case SettingsCategory.account:
        return <Widget>[
          const LoginStateSetting(),
          hostSetting(),
          dohSetting(),
          numericSearchSourceSetting(),
          const Divider(),
          const _CloudSyncSettingTile(),
          const _LocalBackupSettingTile(),
        ];
      case SettingsCategory.appearance:
        return <Widget>[
          themeModeSetting(),
          lightThemeSetting(),
          darkThemeSetting(),
          customAccentColorSetting(),
          simpleModeSetting(),
          reduceAnimationsSetting(),
          contentConvertSetting(),
          androidDisplayModeSetting(),
          if (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)
            appOrientationWidget(),
          const Divider(),
          pagerViewModeSetting(),
          pagerControllerModeSetting(),
          pagerColumnNumberSetting(),
          showViewedMarkSetting(),
        ];
      case SettingsCategory.reading:
        return <Widget>[
          readerDirectionSetting(),
          readerTypeSetting(),
          webtoonPageGapSetting(),
          webtoonScrollHideToolbarSetting(),
          twoPageSingleCoverSetting(),
          readerSplitWidePagesSetting(),
          const Divider(),
          if (defaultTargetPlatform == TargetPlatform.android)
            volumeControllerSetting(),
          if (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS) ...[
            readerOrientationSetting(),
            readerKeepScreenOnSetting(),
            readerFullscreenSetting(),
          ],
          if (supportsReaderDisplayCutoutSetting) readerShowInCutoutSetting(),
          readerBackgroundSetting(),
          readerScaleTypeSetting(),
          readerZoomStartSetting(),
          readerControllerTypeSetting(),
          readerTapZoneModeGateBanner(),
          readerTapZonePresetSetting(),
          readerTapZoneInvertSetting(),
          readerTapZoneOverlaySetting(),
          fullScreenPageNumberSetting(),
        ];
      case SettingsCategory.storage:
        return <Widget>[
          offlineDownloadStorageTile(
            controller: _downloadStorageController!,
            onOpenDownloads: (BuildContext tileContext) async {
              await Navigator.of(tileContext).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(),
                ),
              );
            },
          ),
          const _DownloadOnlyWifiSettingTile(),
          if (Platform.isAndroid) downloadForegroundNoticeSetting(),
          const _FeedPreloadSettingTile(),
          autoDeleteReadDownloadsSetting(),
          const Divider(),
          imageCacheCleanSetting(controller: _imageCacheController!),
          viewLogCleanSetting(),
          autoCleanSetting(),
        ];
      case SettingsCategory.about:
        return const <Widget>[VersionInfo(), _ThirdPartyLicensesTile()];
    }
  }

  @override
  Widget build(BuildContext context) {
    final children = _buildChildren();
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(_title)),
      body: ListView(children: children),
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
