import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, Uint8List, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/diagnostic_log.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

import '../backend/cloud_sync/cloud_sync_binding.dart';
import '../configs/android_display_mode.dart';
import '../configs/app_orientation.dart';
import '../configs/app_update.dart';
import '../configs/app_update_state.dart';
import '../configs/auto_clean.dart';
import '../configs/content_convert.dart';
import '../configs/download_foreground_notice.dart';
import '../configs/download_read_auto_clean.dart';
import '../configs/download_storage_location.dart';
import '../configs/feed_network.dart';
import '../configs/full_screen_page_number.dart';
import '../configs/image_cache_clean.dart';
import '../configs/image_cache_limit.dart';
import '../configs/login_state.dart';
import '../configs/numeric_search_source.dart';
import '../configs/pager_column_number.dart';
import '../configs/pager_controller_mode.dart';
import '../configs/pager_view_mode.dart';
import '../configs/privacy_shield.dart';
import '../configs/reader_background.dart';
import '../configs/reader_controller_type.dart';
import '../configs/reader_direction.dart';
import '../configs/reader_display_cutout.dart';
import '../configs/reader_eink_flash.dart';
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
import 'settings_search.dart';

const Key settingsCategoryAccountKey = Key('SETTINGS_CATEGORY_ACCOUNT');
const Key settingsCategoryNetworkKey = Key('SETTINGS_CATEGORY_NETWORK');
const Key settingsCategoryAppearanceKey = Key('SETTINGS_CATEGORY_APPEARANCE');
const Key settingsCategoryReadingKey = Key('SETTINGS_CATEGORY_READING');
const Key settingsCategoryStorageKey = Key('SETTINGS_CATEGORY_STORAGE');
const Key settingsLabEntryKey = Key('SETTINGS_LAB_ENTRY');
const Key settingsCategoryAboutKey = Key('SETTINGS_CATEGORY_ABOUT');
const Key settingsUpdateBannerKey = Key('SETTINGS_UPDATE_BANNER');
const Key settingsUpdateBannerDismissKey = Key(
  'SETTINGS_UPDATE_BANNER_DISMISS',
);
const Key settingsUpdateBannerViewKey = Key('SETTINGS_UPDATE_BANNER_VIEW');
const Key settingsUpdateBannerIgnoreKey = Key('SETTINGS_UPDATE_BANNER_IGNORE');
const Key settingsAboutUpdateBadgeKey = Key('SETTINGS_ABOUT_UPDATE_BADGE');
const Key settingsThirdPartyLicensesKey = ValueKey<String>(
  'settings_third_party_licenses',
);
const Key settingsDiagnosticLogKey = ValueKey<String>(
  'settings_diagnostic_log',
);
const Key settingsDiagnosticLogSheetKey = Key('SETTINGS_DIAGNOSTIC_LOG_SHEET');
const Key settingsDiagnosticLogSaveKey = Key('SETTINGS_DIAGNOSTIC_LOG_SAVE');
const Key settingsDiagnosticLogCopyKey = Key('SETTINGS_DIAGNOSTIC_LOG_COPY');
const Key settingsDiagnosticLogClearKey = Key('SETTINGS_DIAGNOSTIC_LOG_CLEAR');
const Key settingsResetWebViewKey = Key('SETTINGS_RESET_WEBVIEW');
const Key settingsResetWebViewDialogKey = Key('SETTINGS_RESET_WEBVIEW_DIALOG');
const Key settingsResetWebViewCancelKey = Key('SETTINGS_RESET_WEBVIEW_CANCEL');
const Key settingsResetWebViewConfirmKey = Key(
  'SETTINGS_RESET_WEBVIEW_CONFIRM',
);

typedef OriginWebViewCookieDeleter = Future<void> Function(Uri origin);
typedef OriginWebViewStorageDeleter = Future<void> Function(Uri origin);

Future<void> _defaultDeleteOriginWebViewCookies(Uri origin) async {
  await CookieManager.instance().deleteCookies(url: WebUri('$origin/'));
}

Future<void> _defaultDeleteOriginWebViewStorage(Uri origin) async {
  final storageManager = WebStorageManager.instance();
  final os = Platform.operatingSystem.trim().toLowerCase();
  if (os == 'android') {
    await storageManager.deleteOrigin(origin: origin.toString());
  } else if (os == 'ios' || os == 'macos') {
    final records = await storageManager.fetchDataRecords(
      dataTypes: WebsiteDataType.ALL,
    );
    final targetHost = origin.host.toLowerCase();
    final matching = records
        .where(
          (record) => record.displayName?.trim().toLowerCase() == targetHost,
        )
        .toList(growable: false);
    if (matching.isNotEmpty) {
      await storageManager.removeDataFor(
        dataTypes: WebsiteDataType.ALL,
        dataRecords: matching,
      );
    }
  }
}

OriginWebViewCookieDeleter _originWebViewCookieDeleter =
    _defaultDeleteOriginWebViewCookies;
OriginWebViewStorageDeleter _originWebViewStorageDeleter =
    _defaultDeleteOriginWebViewStorage;
String? _webViewResetOsOverride;

@visibleForTesting
void configureOriginWebViewResetForTest({
  OriginWebViewCookieDeleter? deleteCookies,
  OriginWebViewStorageDeleter? deleteStorage,
  String? operatingSystemOverride,
}) {
  _originWebViewCookieDeleter =
      deleteCookies ?? _defaultDeleteOriginWebViewCookies;
  _originWebViewStorageDeleter =
      deleteStorage ?? _defaultDeleteOriginWebViewStorage;
  _webViewResetOsOverride = operatingSystemOverride;
}

@visibleForTesting
void resetOriginWebViewResetForTest() {
  _originWebViewCookieDeleter = _defaultDeleteOriginWebViewCookies;
  _originWebViewStorageDeleter = _defaultDeleteOriginWebViewStorage;
  _webViewResetOsOverride = null;
}

/// Clears WebView cookies, origin-scoped WebView storage, and in-memory
/// challenge clearance strictly for the resolved active HTTPS origin.
///
/// Never calls `deleteAllCookies`, never touches other origins, and never
/// invokes `account.clearSession`.
Future<bool> resetOriginWebViewData({
  String? hostOverride,
  String? operatingSystemOverride,
  OriginWebViewCookieDeleter? deleteCookies,
  OriginWebViewStorageDeleter? deleteStorage,
}) async {
  final origin = OfficialWebViewConfig.resolveOrigin(
    hostOverride: hostOverride,
    requireValidPublicHttpsHost: true,
  );
  if (origin == null) {
    return false;
  }
  final originText = origin.toString();
  final os = (operatingSystemOverride ?? Platform.operatingSystem)
      .trim()
      .toLowerCase();
  if (LoginWebViewPolicy.isSupportedOperatingSystem(os)) {
    try {
      await (deleteCookies ?? _defaultDeleteOriginWebViewCookies)(origin);
    } catch (_) {
      // Best-effort cleanup; never crash or leak cookie values on plugin errors.
    }
    try {
      await (deleteStorage ?? _defaultDeleteOriginWebViewStorage)(origin);
    } catch (_) {
      // Best-effort cleanup; never crash or leak storage data on plugin errors.
    }
  }
  site.clearSiteClearanceCookies(originText);
  return true;
}

typedef DiagnosticLogFileSaver =
    Future<String?> Function({
      required String fileName,
      required Uint8List bytes,
      required String dialogTitle,
    });

Future<String?> _defaultSaveDiagnosticLogFile({
  required String fileName,
  required Uint8List bytes,
  required String dialogTitle,
}) async {
  final mobile =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  final path = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: const <String>['txt'],
    bytes: mobile ? bytes : null,
  );
  if (path == null || path.trim().isEmpty) {
    return null;
  }
  if (!mobile) {
    await File(path).writeAsBytes(bytes, flush: true);
  }
  return path;
}

DiagnosticLogFileSaver _diagnosticLogFileSaver = _defaultSaveDiagnosticLogFile;

@visibleForTesting
void configureDiagnosticLogFileSaverForTest(DiagnosticLogFileSaver? saver) {
  _diagnosticLogFileSaver = saver ?? _defaultSaveDiagnosticLogFile;
}

@visibleForTesting
void resetDiagnosticLogFileSaverForTest() {
  _diagnosticLogFileSaver = _defaultSaveDiagnosticLogFile;
}

enum SettingsCategory { account, network, appearance, reading, storage, about }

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
      appBar: AppBar(
        centerTitle: false,
        title: const Text('设置'),
        actions: <Widget>[
          IconButton(
            key: settingsSearchActionKey,
            tooltip: '搜索设置',
            icon: const Icon(Icons.search),
            onPressed: () => unawaited(showSettingsSearch(context)),
          ),
        ],
      ),
      body: ValueListenableBuilder<AppUpdateState>(
        valueListenable: appUpdateState,
        builder: (BuildContext context, AppUpdateState updateState, _) {
          final release = updateState.availableRelease;
          return ListView(
            children: [
              if (updateState.showSettingsBanner && release != null)
                _SettingsUpdateBannerCard(
                  release: release,
                  channel: updateState.channel,
                  onDismiss: appUpdateState.dismissBanner,
                  onIgnore: () =>
                      unawaited(appUpdateState.ignoreRelease(release)),
                  onViewUpdate: () => unawaited(
                    openDiscoveredAppUpdate(
                      context,
                      release: release,
                      channel: updateState.channel,
                    ),
                  ),
                ),
              _SettingsHubTile(
                tileKey: settingsCategoryAccountKey,
                icon: Icons.person_outline,
                title: '账号与同步',
                subtitle: '登录状态、云同步与本地备份',
                onTap: () => _openCategory(context, SettingsCategory.account),
              ),
              _SettingsHubTile(
                tileKey: settingsCategoryNetworkKey,
                icon: Icons.public_outlined,
                title: '网络与搜索',
                subtitle: '分流地址、加密 DNS、搜索来源、网络策略与验证重置',
                onTap: () => _openCategory(context, SettingsCategory.network),
              ),
              _SettingsHubTile(
                tileKey: settingsCategoryAppearanceKey,
                icon: Icons.palette_outlined,
                title: '外观与显示',
                subtitle: '主题模式、配色、隐私保护与列表排版',
                onTap: () =>
                    _openCategory(context, SettingsCategory.appearance),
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
                subtitle: '离线下载、缓存与自动清理',
                onTap: () => _openCategory(context, SettingsCategory.storage),
              ),
              _SettingsHubTile(
                tileKey: settingsLabEntryKey,
                icon: Icons.science_outlined,
                title: '实验室',
                subtitle: '发现筛选、画师关注与阅读统计等可选实验功能',
                onTap: () => _openLab(context),
              ),
              _SettingsHubTile(
                tileKey: settingsCategoryAboutKey,
                icon: Icons.info_outline,
                title: '关于与许可',
                subtitle: '软件版本、第三方开源许可与诊断日志',
                trailingBadge: updateState.hasUnignoredUpdate
                    ? const _SettingsUpdateBadge()
                    : null,
                onTap: () => _openCategory(context, SettingsCategory.about),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SettingsUpdateBadge extends StatelessWidget {
  const _SettingsUpdateBadge();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      key: settingsAboutUpdateBadgeKey,
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colorScheme.error.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '新版本',
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colorScheme.error,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _SettingsUpdateBannerCard extends StatelessWidget {
  final AppUpdateRelease release;
  final AppChannel channel;
  final VoidCallback onDismiss;
  final VoidCallback onIgnore;
  final VoidCallback onViewUpdate;

  const _SettingsUpdateBannerCard({
    required this.release,
    required this.channel,
    required this.onDismiss,
    required this.onIgnore,
    required this.onViewUpdate,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final isBeta = channel == AppChannel.beta;
    final accent = dark ? Colors.pink.shade200 : Colors.pink.shade700;
    final background = accent.withValues(alpha: dark ? 0.14 : 0.08);
    final borderColor = accent.withValues(alpha: dark ? 0.32 : 0.25);
    final versionLabel = isBeta
        ? '发现 Beta ${release.version.displayName}'
        : '发现新版本 ${release.version.displayName}';
    final size = release.apkSize;
    final sizeLabel = (size != null && size > 0)
        ? formatUpdateBytes(size)
        : null;
    final notes = release.releaseNotes.replaceAll('**', '').trim();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Material(
        key: settingsUpdateBannerKey,
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: borderColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onViewUpdate,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.system_update_outlined, size: 20, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 2,
                        children: <Widget>[
                          Text(
                            versionLabel,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          if (sizeLabel != null)
                            Text(
                              sizeLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: settingsUpdateBannerDismissKey,
                      tooltip: '关闭提示',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: onDismiss,
                    ),
                  ],
                ),
                if (notes.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      notes,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    if (!release.isCritical) ...[
                      TextButton(
                        key: settingsUpdateBannerIgnoreKey,
                        onPressed: onIgnore,
                        child: const Text('忽略此版本'),
                      ),
                      const SizedBox(width: 8),
                    ],
                    FilledButton(
                      key: settingsUpdateBannerViewKey,
                      onPressed: onViewUpdate,
                      child: const Text('查看更新'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsHubTile extends StatelessWidget {
  final Key tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailingBadge;
  final VoidCallback onTap;

  const _SettingsHubTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailingBadge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: tileKey,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: trailingBadge == null
          ? const Icon(Icons.chevron_right)
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                trailingBadge!,
                const Icon(Icons.chevron_right),
              ],
            ),
      onTap: onTap,
    );
  }
}

class SettingsCategoryScreen extends StatefulWidget {
  final SettingsCategory category;
  final String? highlightSettingId;

  const SettingsCategoryScreen({
    super.key,
    required this.category,
    this.highlightSettingId,
  });

  @override
  State<SettingsCategoryScreen> createState() => _SettingsCategoryScreenState();
}

class _SettingsCategoryScreenState extends State<SettingsCategoryScreen> {
  ImageCacheCleanController? _imageCacheController;
  DownloadStorageSizeController? _downloadStorageController;
  String? _activeHighlightId;
  Timer? _highlightTimer;
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _activeHighlightId = widget.highlightSettingId;
    if (widget.category == SettingsCategory.storage) {
      _imageCacheController = ImageCacheCleanController();
      _downloadStorageController = DownloadStorageSizeController();
    }
    if (_activeHighlightId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final targetContext = _itemKeys[_activeHighlightId]?.currentContext;
        if (targetContext != null) {
          final reduceMotion = appShouldReduceMotion(context);
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.2,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 260),
          );
        }
        _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
          if (mounted) {
            setState(() => _activeHighlightId = null);
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _imageCacheController?.dispose();
    _downloadStorageController?.dispose();
    super.dispose();
  }

  Widget _slot(String settingId, Widget child) {
    final key = _itemKeys.putIfAbsent(settingId, GlobalKey.new);
    return SettingsHighlightContainer(
      key: key,
      settingId: settingId,
      highlighted: _activeHighlightId == settingId,
      child: child,
    );
  }

  String get _title {
    switch (widget.category) {
      case SettingsCategory.account:
        return '账号与同步';
      case SettingsCategory.network:
        return '网络与搜索';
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
          _slot('account_login_state', const LoginStateSetting()),
          const Divider(),
          _slot('account_cloud_sync', const _CloudSyncSettingTile()),
          _slot('account_local_backup', const _LocalBackupSettingTile()),
        ];
      case SettingsCategory.network:
        return <Widget>[
          const _SettingsSectionHeader('连接与分流'),
          _slot('account_host', hostSetting()),
          _slot('account_doh', dohSetting()),
          const Divider(),
          const _SettingsSectionHeader('搜索路由'),
          _slot('account_numeric_search_source', numericSearchSourceSetting()),
          const Divider(),
          const _SettingsSectionHeader('流量与网络策略'),
          _slot(
            'storage_download_only_wifi',
            const _DownloadOnlyWifiSettingTile(),
          ),
          _slot('storage_feed_preload', const _FeedPreloadSettingTile()),
          const Divider(),
          const _SettingsSectionHeader('连接排查'),
          _slot('account_reset_webview', const _ResetOriginWebViewTile()),
        ];
      case SettingsCategory.appearance:
        return <Widget>[
          _slot('appearance_theme_mode', themeModeSetting()),
          _slot('appearance_light_theme', lightThemeSetting()),
          _slot('appearance_dark_theme', darkThemeSetting()),
          _slot('appearance_pure_black_dark_mode', pureBlackDarkModeSetting()),
          _slot('appearance_accent_color', customAccentColorSetting()),
          _slot('appearance_simple_mode', simpleModeSetting()),
          _slot('appearance_reduce_animations', reduceAnimationsSetting()),
          _slot('appearance_content_convert', contentConvertSetting()),
          _slot('appearance_android_display_mode', androidDisplayModeSetting()),
          if (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)
            _slot('appearance_app_orientation', appOrientationWidget()),
          const Divider(),
          const _SettingsSectionHeader('隐私保护'),
          _slot(
            'appearance_privacy_background_blur',
            privacyBackgroundBlurSetting(),
          ),
          if (defaultTargetPlatform == TargetPlatform.android)
            _slot(
              'appearance_privacy_block_screenshots',
              privacyBlockScreenshotsSetting(),
            ),
          const PrivacyShieldPreviewCard(),
          const Divider(),
          _slot('appearance_pager_view_mode', pagerViewModeSetting()),
          _slot(
            'appearance_pager_controller_mode',
            pagerControllerModeSetting(),
          ),
          _slot('appearance_pager_column_number', pagerColumnNumberSetting()),
          _slot('appearance_show_viewed_mark', showViewedMarkSetting()),
        ];
      case SettingsCategory.reading:
        return <Widget>[
          _slot('reading_direction', readerDirectionSetting()),
          _slot('reading_type', readerTypeSetting()),
          _slot('reading_webtoon_page_gap', webtoonPageGapSetting()),
          _slot(
            'reading_webtoon_scroll_hide_toolbar',
            webtoonScrollHideToolbarSetting(),
          ),
          _slot('reading_two_page_single_cover', twoPageSingleCoverSetting()),
          _slot('reading_split_wide_pages', readerSplitWidePagesSetting()),
          const Divider(),
          if (defaultTargetPlatform == TargetPlatform.android)
            _slot('reading_volume_controller', volumeControllerSetting()),
          if (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS) ...[
            _slot('reading_orientation', readerOrientationSetting()),
            _slot('reading_keep_screen_on', readerKeepScreenOnSetting()),
            _slot('reading_fullscreen', readerFullscreenSetting()),
          ],
          if (supportsReaderDisplayCutoutSetting)
            _slot('reading_display_cutout', readerShowInCutoutSetting()),
          _slot('reading_background', readerBackgroundSetting()),
          _slot('reading_scale_type', readerScaleTypeSetting()),
          _slot('reading_landscape_zoom', readerLandscapeZoomSetting()),
          _slot('reading_zoom_start', readerZoomStartSetting()),
          _slot('reading_navigate_pan', readerNavigatePanSetting()),
          _slot('reading_eink_flash', readerEinkFlashSetting()),
          _slot('reading_controller_type', readerControllerTypeSetting()),
          readerTapZoneModeGateBanner(),
          _slot('reading_tap_zone_preset', readerTapZonePresetSetting()),
          _slot('reading_tap_zone_invert', readerTapZoneInvertSetting()),
          _slot('reading_tap_zone_overlay', readerTapZoneOverlaySetting()),
          _slot(
            'reading_full_screen_page_number',
            fullScreenPageNumberSetting(),
          ),
        ];
      case SettingsCategory.storage:
        return <Widget>[
          _slot(
            'storage_offline_downloads',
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
          ),
          _slot(
            'storage_download_location',
            downloadStorageLocationSetting(
              downloadSizeController: _downloadStorageController,
            ),
          ),
          if (Platform.isAndroid)
            _slot(
              'storage_download_foreground_notice',
              downloadForegroundNoticeSetting(),
            ),
          _slot(
            'storage_auto_delete_read_downloads',
            autoDeleteReadDownloadsSetting(),
          ),
          const Divider(),
          _slot(
            'storage_image_cache_clean',
            imageCacheCleanSetting(controller: _imageCacheController!),
          ),
          _slot(
            'storage_image_cache_limit',
            imageCacheLimitSetting(controller: _imageCacheController!),
          ),
          _slot('storage_view_log_clean', viewLogCleanSetting()),
          _slot('storage_auto_clean', autoCleanSetting()),
        ];
      case SettingsCategory.about:
        return <Widget>[
          _slot('about_version', const VersionInfo()),
          _slot('about_auto_update_check', autoUpdateCheckSetting()),
          _slot('about_third_party_licenses', const _ThirdPartyLicensesTile()),
          _slot('about_diagnostic_log', const _DiagnosticLogTile()),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final children = _buildChildren();
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(_title)),
      body: ListView(
        cacheExtent: widget.highlightSettingId != null ? 5000 : null,
        children: children,
      ),
    );
  }
}

class _SettingsSectionHeader extends StatelessWidget {
  final String title;

  const _SettingsSectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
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

class _ResetOriginWebViewTile extends StatelessWidget {
  const _ResetOriginWebViewTile();

  Future<void> _handleReset(BuildContext context) async {
    final origin = OfficialWebViewConfig.resolveOrigin(
      requireValidPublicHttpsHost: true,
    );
    if (origin == null) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前分流地址无效，无法重置 WebView 与 Cookie')),
      );
      return;
    }
    final originText = origin.toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          key: settingsResetWebViewDialogKey,
          title: const Text('重置当前分流 WebView 与 Cookie'),
          content: Text(
            '将仅清理当前分流（$originText）的 WebView 缓存、Cookie 与安全验证状态，用于解除循环验证。\n\n'
            '已保存的登录会话以及其他分流的数据不会受到影响。',
          ),
          actions: [
            TextButton(
              key: settingsResetWebViewCancelKey,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: settingsResetWebViewConfirmKey,
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认重置'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) {
      return;
    }
    await resetOriginWebViewData(
      hostOverride: originText,
      operatingSystemOverride: _webViewResetOsOverride,
      deleteCookies: _originWebViewCookieDeleter,
      deleteStorage: _originWebViewStorageDeleter,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已重置当前分流（$originText）的 WebView 与 Cookie')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: settingsResetWebViewKey,
      title: const Text('重置当前分流 WebView 与 Cookie'),
      subtitle: const Text('仅清理当前分流的 WebView 缓存、Cookie 与验证状态，不影响已保存的登录会话或其他分流'),
      onTap: () => unawaited(_handleReset(context)),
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

class _DiagnosticLogTile extends StatelessWidget {
  const _DiagnosticLogTile();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: settingsDiagnosticLogKey,
      title: const Text('诊断日志'),
      subtitle: const Text('导出、复制或清理本地脱敏崩溃与错误日志'),
      onTap: () {
        showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (BuildContext sheetContext) => const _DiagnosticLogSheet(),
        );
      },
    );
  }
}

class _DiagnosticLogSheet extends StatefulWidget {
  const _DiagnosticLogSheet();

  @override
  State<_DiagnosticLogSheet> createState() => _DiagnosticLogSheetState();
}

class _DiagnosticLogSheetState extends State<_DiagnosticLogSheet> {
  bool _busy = false;
  String? _statusMessage;

  Future<void> _saveLog() async {
    final payload = diagnosticLog.exportText();
    if (payload.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      final now = DateTime.now().toUtc();
      final stamp =
          '${now.year.toString().padLeft(4, '0')}'
          '${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}-'
          '${now.hour.toString().padLeft(2, '0')}'
          '${now.minute.toString().padLeft(2, '0')}'
          '${now.second.toString().padLeft(2, '0')}';
      final bytes = Uint8List.fromList(utf8.encode(payload));
      final savedPath = await _diagnosticLogFileSaver(
        fileName: 'wnacg-diagnostic-$stamp.txt',
        bytes: bytes,
        dialogTitle: '保存诊断日志',
      );
      if (!mounted) return;
      setState(() {
        _statusMessage = savedPath == null ? '已取消保存。' : '诊断日志已保存。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _statusMessage = '保存诊断日志失败，请检查所选位置是否可写。';
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _copyLog() async {
    final payload = diagnosticLog.exportText();
    if (payload.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      await Clipboard.setData(ClipboardData(text: payload));
      if (!mounted) return;
      setState(() {
        _statusMessage = '已复制脱敏诊断日志到剪贴板。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _statusMessage = '复制失败，请稍后重试。';
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _clearLog() async {
    if (_busy || diagnosticLog.entryCount == 0) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    try {
      await diagnosticLog.clear();
      if (!mounted) return;
      setState(() {
        _statusMessage = '已清理本地诊断日志。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _statusMessage = '清理诊断日志失败。';
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final count = diagnosticLog.entryCount;
    final hasEntries = count > 0;

    return SafeArea(
      child: Padding(
        key: settingsDiagnosticLogSheetKey,
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text('本地诊断日志', style: theme.textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              hasEntries ? '已记录 $count 条本地诊断日志' : '暂无本地诊断日志',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '诊断日志仅保存在本机应用目录，不会自动上传。记录前会自动脱敏 Cookie、认证令牌、密码、URL、查询参数、HTML 内容、漫画标题和本地文件路径。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 10),
              Text(
                _statusMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.primary,
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              key: settingsDiagnosticLogSaveKey,
              onPressed: (!hasEntries || _busy) ? null : _saveLog,
              icon: const Icon(Icons.save_alt),
              label: const Text('保存为 .txt 文件'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: settingsDiagnosticLogCopyKey,
              onPressed: (!hasEntries || _busy) ? null : _copyLog,
              icon: const Icon(Icons.copy_outlined),
              label: const Text('复制到剪贴板'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              key: settingsDiagnosticLogClearKey,
              onPressed: (!hasEntries || _busy) ? null : _clearLog,
              icon: const Icon(Icons.delete_outline),
              label: const Text('清理本地日志'),
            ),
          ],
        ),
      ),
    );
  }
}
