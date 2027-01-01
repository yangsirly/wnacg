import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/reader_display_cutout.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

const Key settingsSearchActionKey = Key('SETTINGS_SEARCH_ACTION');
const Key settingsSearchEmptyStateKey = Key('SETTINGS_SEARCH_EMPTY_STATE');

/// Immutable search index entry describing one navigable setting item.
class SettingsSearchEntry {
  final String id;
  final String title;
  final String subtitle;
  final List<String> keywords;
  final String categoryLabel;
  final IconData icon;
  final SettingsCategory? category;
  final bool isLab;
  final bool Function({
    required TargetPlatform platform,
    required bool isAndroidIo,
    required bool supportsCutout,
  })?
  visibilityPredicate;

  const SettingsSearchEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    this.keywords = const <String>[],
    required this.categoryLabel,
    required this.icon,
    this.category,
    this.isLab = false,
    this.visibilityPredicate,
  }) : assert(
         (category != null) != isLab,
         'Entry must target either a SettingsCategory or LabScreen',
       );

  bool isVisible({
    TargetPlatform? platform,
    bool? isAndroidIo,
    bool? supportsCutout,
  }) {
    final predicate = visibilityPredicate;
    if (predicate == null) return true;
    return predicate(
      platform: platform ?? defaultTargetPlatform,
      isAndroidIo: isAndroidIo ?? Platform.isAndroid,
      supportsCutout: supportsCutout ?? supportsReaderDisplayCutoutSetting,
    );
  }
}

bool _isMobileTarget({
  required TargetPlatform platform,
  required bool isAndroidIo,
  required bool supportsCutout,
}) => platform == TargetPlatform.android || platform == TargetPlatform.iOS;

bool _isAndroidTarget({
  required TargetPlatform platform,
  required bool isAndroidIo,
  required bool supportsCutout,
}) => platform == TargetPlatform.android;

bool _isAndroidIo({
  required TargetPlatform platform,
  required bool isAndroidIo,
  required bool supportsCutout,
}) => isAndroidIo;

bool _supportsCutout({
  required TargetPlatform platform,
  required bool isAndroidIo,
  required bool supportsCutout,
}) => supportsCutout;

/// Complete local index of all SettingsCategoryScreen and LabScreen items.
const List<SettingsSearchEntry> allSettingsSearchEntries =
    <SettingsSearchEntry>[
      // 账号与同步
      SettingsSearchEntry(
        id: 'account_login_state',
        title: '登录状态',
        subtitle: '管理当前站点账号会话、我的主页与退出登录',
        keywords: <String>['账号', '登录', '登出', '退出', '会话', 'login', 'account'],
        categoryLabel: '账号与同步',
        icon: Icons.person_outline,
        category: SettingsCategory.account,
      ),
      SettingsSearchEntry(
        id: 'account_host',
        title: '分流',
        subtitle: '选择或手动输入站点分流地址',
        keywords: <String>['域名', '镜像', '站点', '地址', 'host', 'mirror'],
        categoryLabel: '网络与搜索',
        icon: Icons.dns_outlined,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'account_doh',
        title: '加密 DNS (DoH)',
        subtitle: '配置 DNS-over-HTTPS 解析服务',
        keywords: <String>['dns', 'doh', '网络', '加密'],
        categoryLabel: '网络与搜索',
        icon: Icons.lock_outline,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'account_numeric_search_source',
        title: '纯数字搜索来源',
        subtitle: '配置纯数字关键词使用 WNACG 或禁漫 (JM) 来源',
        keywords: <String>['jm', '禁漫', '数字', '搜索', '车牌'],
        categoryLabel: '网络与搜索',
        icon: Icons.numbers_outlined,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'account_reset_webview',
        title: '重置当前分流 WebView 与 Cookie',
        subtitle: '仅清理当前分流的 WebView 缓存、Cookie 与验证状态，不影响已保存的登录会话或其他分流',
        keywords: <String>['webview', 'cookie', '验证', 'cloudflare', '重置'],
        categoryLabel: '网络与搜索',
        icon: Icons.cleaning_services_outlined,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'account_cloud_sync',
        title: '云同步',
        subtitle: '用恢复码加密阅读偏好、清单和阅读历史，在你自己的同步服务上合并',
        keywords: <String>['同步', '恢复码', '云端', 'sync', 'cloud'],
        categoryLabel: '账号与同步',
        icon: Icons.cloud_outlined,
        category: SettingsCategory.account,
      ),
      SettingsSearchEntry(
        id: 'account_local_backup',
        title: '本地备份与恢复',
        subtitle: '导出或预览有限范围的本地数据；备份文件未加密',
        keywords: <String>['备份', '恢复', '导出', '导入', 'backup', 'json'],
        categoryLabel: '账号与同步',
        icon: Icons.backup_outlined,
        category: SettingsCategory.account,
      ),

      // 外观与显示
      SettingsSearchEntry(
        id: 'appearance_theme_mode',
        title: '主题模式',
        subtitle: '切换跟随系统、浅色或深色模式',
        keywords: <String>['夜间', '暗黑', '日间', '主题', 'theme', 'dark', 'light'],
        categoryLabel: '外观与显示',
        icon: Icons.brightness_6_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_light_theme',
        title: '浅色模式主题',
        subtitle: '选择浅色模式配色方案（默认黑白、经典浅色、樱花粉）',
        keywords: <String>['浅色', '樱花粉', '主题', '配色'],
        categoryLabel: '外观与显示',
        icon: Icons.light_mode_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_dark_theme',
        title: '深色模式主题',
        subtitle: '选择深色模式配色方案（默认黑白、经典深色）',
        keywords: <String>['深色', '暗黑', '夜间', '主题', '配色'],
        categoryLabel: '外观与显示',
        icon: Icons.dark_mode_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_pure_black_dark_mode',
        title: '纯黑深色模式',
        subtitle: '深色模式下使用纯黑背景，适配 OLED 屏幕',
        keywords: <String>['纯黑', 'oled', 'amoled', '深色', '暗黑', 'black'],
        categoryLabel: '外观与显示',
        icon: Icons.contrast_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_accent_color',
        title: '自定义强调色',
        subtitle: '自定义主题强调色或恢复默认强调色',
        keywords: <String>['强调色', '颜色', '主题色', '配色', 'accent', 'color'],
        categoryLabel: '外观与显示',
        icon: Icons.palette_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_simple_mode',
        title: '简洁模式',
        subtitle: '减少装饰，保留原有功能',
        keywords: <String>['简洁', '极简', 'simple'],
        categoryLabel: '外观与显示',
        icon: Icons.auto_awesome_mosaic_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_reduce_animations',
        title: '减少动画',
        subtitle: '减少页面切换动画，始终遵循系统的减少动画偏好',
        keywords: <String>['动画', '过渡', 'motion', 'animation'],
        categoryLabel: '外观与显示',
        icon: Icons.motion_photos_off_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_content_convert',
        title: '繁简转换',
        subtitle: '切换简体中文或繁体中文显示转换',
        keywords: <String>['简体', '繁体', '繁简', 'opencc', '中文'],
        categoryLabel: '外观与显示',
        icon: Icons.translate_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_android_display_mode',
        title: '屏幕刷新率(安卓)',
        subtitle: '调整安卓高刷新率显示模式',
        keywords: <String>['刷新率', '帧率', '高刷', 'hz', 'fps', 'android'],
        categoryLabel: '外观与显示',
        icon: Icons.speed_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_app_orientation',
        title: '屏幕方向',
        subtitle: '设置应用界面横屏或竖屏方向',
        keywords: <String>['旋转', '横屏', '竖屏', '方向', 'orientation'],
        categoryLabel: '外观与显示',
        icon: Icons.screen_rotation_outlined,
        category: SettingsCategory.appearance,
        visibilityPredicate: _isMobileTarget,
      ),
      SettingsSearchEntry(
        id: 'appearance_privacy_background_blur',
        title: '后台模糊与隐私遮罩',
        subtitle: '切换应用时自动覆盖磨砂遮罩，隐藏多任务缩略图中的漫画内容',
        keywords: <String>[
          '隐私',
          '模糊',
          '后台',
          '遮罩',
          '多任务',
          'privacy',
          'blur',
          'recents',
          'shield',
        ],
        categoryLabel: '外观与显示',
        icon: Icons.shield_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_privacy_block_screenshots',
        title: '禁止截屏与录屏',
        subtitle: '在 Android 上启用安全窗口，禁止系统截屏与录屏',
        keywords: <String>[
          '隐私',
          '截屏',
          '截图',
          '录屏',
          '安全窗口',
          'flag_secure',
          'privacy',
          'screenshot',
          'android',
        ],
        categoryLabel: '外观与显示',
        icon: Icons.no_photography_outlined,
        category: SettingsCategory.appearance,
        visibilityPredicate: _isAndroidTarget,
      ),
      SettingsSearchEntry(
        id: 'appearance_pager_view_mode',
        title: '视图模式',
        subtitle: '切换漫画列表展现形式',
        keywords: <String>['排版', '列表', '网格', '封面', '视图'],
        categoryLabel: '外观与显示',
        icon: Icons.view_module_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_pager_controller_mode',
        title: '翻页模式',
        subtitle: '切换列表瀑布流滚动加载或手动分页',
        keywords: <String>['分页', '加载', '瀑布流', '列表'],
        categoryLabel: '外观与显示',
        icon: Icons.view_carousel_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_pager_column_number',
        title: '每行列数',
        subtitle: '设置分页每行显示的漫画数量',
        keywords: <String>['列数', '网格', '排版', 'column'],
        categoryLabel: '外观与显示',
        icon: Icons.grid_view_outlined,
        category: SettingsCategory.appearance,
      ),
      SettingsSearchEntry(
        id: 'appearance_show_viewed_mark',
        title: '显示看过标识',
        subtitle: '在列表封面上标记已看过的漫画',
        keywords: <String>['已看', '看过', '标记', '历史'],
        categoryLabel: '外观与显示',
        icon: Icons.visibility_outlined,
        category: SettingsCategory.appearance,
      ),

      // 阅读
      SettingsSearchEntry(
        id: 'reading_direction',
        title: '阅读方向',
        subtitle: '从上到下、从左到右或从右到左翻页',
        keywords: <String>['翻页方向', '竖向', '横向', '日漫', 'direction'],
        categoryLabel: '阅读',
        icon: Icons.menu_book_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_type',
        title: '阅读模式',
        subtitle: '切换条漫连续滚动或单页、双页翻页模式',
        keywords: <String>['条漫', '连续', '单页', '双页', '卷轴'],
        categoryLabel: '阅读',
        icon: Icons.layers_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_webtoon_page_gap',
        title: '页间留白',
        subtitle: '调整条漫模式页与页之间的留白间距',
        keywords: <String>['间距', '留白', '条漫', 'gap'],
        categoryLabel: '阅读',
        icon: Icons.format_line_spacing_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_webtoon_scroll_hide_toolbar',
        title: '滚动自动隐藏工具栏',
        subtitle: '调整条漫滚动时自动隐藏工具栏的灵敏度',
        keywords: <String>['工具栏', '隐藏', '条漫', '灵敏度'],
        categoryLabel: '阅读',
        icon: Icons.vertical_align_top_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_two_page_single_cover',
        title: '封面单页',
        subtitle: '双页模式下首页单独显示，后续页面按 (2,3)、(4,5) 配对',
        keywords: <String>['双页', '封面', '配对'],
        categoryLabel: '阅读',
        icon: Icons.auto_stories_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_split_wide_pages',
        title: '切分宽图跨页',
        subtitle: '将双页跨页图按阅读方向自动拆分为两页显示，不修改原图',
        keywords: <String>['宽图', '跨页', '切分', '拆分'],
        categoryLabel: '阅读',
        icon: Icons.splitscreen_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_volume_controller',
        title: '阅读器音量键翻页',
        subtitle: '使用音量加减键控制翻页',
        keywords: <String>['音量键', '按键', '翻页', 'volume'],
        categoryLabel: '阅读',
        icon: Icons.volume_up_outlined,
        category: SettingsCategory.reading,
        visibilityPredicate: _isAndroidTarget,
      ),
      SettingsSearchEntry(
        id: 'reading_orientation',
        title: '阅读器方向',
        subtitle: '设置阅读器独立的横屏或竖屏方向',
        keywords: <String>['横屏', '竖屏', '旋转', '方向'],
        categoryLabel: '阅读',
        icon: Icons.screen_lock_rotation_outlined,
        category: SettingsCategory.reading,
        visibilityPredicate: _isMobileTarget,
      ),
      SettingsSearchEntry(
        id: 'reading_keep_screen_on',
        title: '阅读时保持屏幕常亮',
        subtitle: '阅读漫画期间防止屏幕自动熄屏',
        keywords: <String>['常亮', '息屏', '熄屏', '屏幕'],
        categoryLabel: '阅读',
        icon: Icons.lightbulb_outline,
        category: SettingsCategory.reading,
        visibilityPredicate: _isMobileTarget,
      ),
      SettingsSearchEntry(
        id: 'reading_fullscreen',
        title: '全屏阅读',
        subtitle: '隐藏阅读工具栏时同步隐藏状态栏与导航栏',
        keywords: <String>['全屏', '状态栏', '导航栏', '沉浸'],
        categoryLabel: '阅读',
        icon: Icons.fullscreen_outlined,
        category: SettingsCategory.reading,
        visibilityPredicate: _isMobileTarget,
      ),
      SettingsSearchEntry(
        id: 'reading_display_cutout',
        title: '在挖孔区域显示内容',
        subtitle: '关闭后系统将在刘海或挖孔区域显示黑色遮罩',
        keywords: <String>['挖孔', '刘海', '异形屏', 'cutout'],
        categoryLabel: '阅读',
        icon: Icons.smartphone_outlined,
        category: SettingsCategory.reading,
        visibilityPredicate: _supportsCutout,
      ),
      SettingsSearchEntry(
        id: 'reading_background',
        title: '阅读背景颜色',
        subtitle: '选择阅读器背景颜色',
        keywords: <String>['背景', '颜色', '护眼', '黑色', '白色'],
        categoryLabel: '阅读',
        icon: Icons.format_color_fill_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_scale_type',
        title: '翻页缩放方式',
        subtitle: '设置图片适应屏幕宽度、高度或原图缩放',
        keywords: <String>['缩放', '适应', '裁剪', 'scale', 'zoom'],
        categoryLabel: '阅读',
        icon: Icons.zoom_in_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_landscape_zoom',
        title: '宽图自动缩放',
        subtitle: '在适应屏幕模式下，自动将宽图放大至视口高度并按缩放起始位置对齐',
        keywords: <String>['宽图', '跨页', '自动缩放', '适应屏幕', 'landscape', 'zoom'],
        categoryLabel: '阅读',
        icon: Icons.fit_screen_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_zoom_start',
        title: '缩放起始位置',
        subtitle: '设置缩放后的默认初始对齐区域',
        keywords: <String>['缩放', '对齐', '起始', 'zoom'],
        categoryLabel: '阅读',
        icon: Icons.crop_free_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_eink_flash',
        title: '墨水屏翻页闪烁刷新',
        subtitle: '翻页时短暂闪烁全屏，减少墨水屏残影',
        keywords: <String>['墨水屏', '残影', '闪烁', '刷新', 'eink', 'flash'],
        categoryLabel: '阅读',
        icon: Icons.flash_on_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_controller_type',
        title: '控制器',
        subtitle: '选择阅读器点击与手势操控方式',
        keywords: <String>['操控', '手势', '点击', '控制器'],
        categoryLabel: '阅读',
        icon: Icons.gamepad_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_tap_zone_preset',
        title: '触控分区方案',
        subtitle: '自定义点击屏幕左右或上下区域翻页行为',
        keywords: <String>['触控', '点击', '分区', '预设', 'tap'],
        categoryLabel: '阅读',
        icon: Icons.touch_app_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_tap_zone_invert',
        title: '反转触控分区',
        subtitle: '反转点击屏幕上一页与下一页的方向',
        keywords: <String>['反转', '触控', '点击', '翻页'],
        categoryLabel: '阅读',
        icon: Icons.swap_horiz_outlined,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_tap_zone_overlay',
        title: '打开章节时显示触控分区提示',
        subtitle: '在三区域触控模式下短暂显示上一页、菜单、下一页分区',
        keywords: <String>['提示', '触控', '分区', '引导'],
        categoryLabel: '阅读',
        icon: Icons.help_outline,
        category: SettingsCategory.reading,
      ),
      SettingsSearchEntry(
        id: 'reading_full_screen_page_number',
        title: '全屏时仍然显示页数',
        subtitle: '控制全屏阅读时是否显示页码及页码位置',
        keywords: <String>['页数', '页码', '全屏', '位置'],
        categoryLabel: '阅读',
        icon: Icons.pin_outlined,
        category: SettingsCategory.reading,
      ),

      // 下载与存储
      SettingsSearchEntry(
        id: 'storage_offline_downloads',
        title: '离线下载占用',
        subtitle: '查看离线下载占用空间并管理下载任务',
        keywords: <String>['下载', '离线', '空间', '占用', 'download'],
        categoryLabel: '下载与存储',
        icon: Icons.download_outlined,
        category: SettingsCategory.storage,
      ),
      SettingsSearchEntry(
        id: 'storage_download_only_wifi',
        title: '仅在 Wi-Fi 下下载',
        subtitle: '默认开启。使用移动数据时暂停离线下载队列并等待 Wi-Fi',
        keywords: <String>['wifi', '流量', '移动数据', '网络', '下载'],
        categoryLabel: '网络与搜索',
        icon: Icons.wifi_outlined,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'storage_download_foreground_notice',
        title: '下载时使用常驻提醒',
        subtitle: '在安卓通知栏显示下载进度常驻提醒',
        keywords: <String>['通知', '提醒', '后台', '下载', 'android'],
        categoryLabel: '下载与存储',
        icon: Icons.notifications_outlined,
        category: SettingsCategory.storage,
        visibilityPredicate: _isAndroidIo,
      ),
      SettingsSearchEntry(
        id: 'storage_feed_preload',
        title: '允许使用移动数据预加载',
        subtitle: '开启后，使用移动数据时也会提前加载列表和封面',
        keywords: <String>['预加载', '流量', '移动数据', 'preload'],
        categoryLabel: '网络与搜索',
        icon: Icons.network_cell_outlined,
        category: SettingsCategory.network,
      ),
      SettingsSearchEntry(
        id: 'storage_download_location',
        title: '下载存储位置',
        subtitle: '选择离线下载保存的存储卷（内部存储或 SD 卡）',
        keywords: <String>[
          '存储位置',
          '下载位置',
          'SD卡',
          'sd',
          '内存卡',
          '外部存储',
          '存储卷',
          '迁移',
          'location',
          'volume',
          'storage',
        ],
        categoryLabel: '下载与存储',
        icon: Icons.sd_storage_outlined,
        category: SettingsCategory.storage,
        visibilityPredicate: _isAndroidIo,
      ),
      SettingsSearchEntry(
        id: 'storage_auto_delete_read_downloads',
        title: '已读下载自动清理',
        subtitle: '自动清理已阅读完成的离线下载漫画',
        keywords: <String>['清理', '删除', '已读', '下载'],
        categoryLabel: '下载与存储',
        icon: Icons.auto_delete_outlined,
        category: SettingsCategory.storage,
      ),
      SettingsSearchEntry(
        id: 'storage_image_cache_clean',
        title: '清理图片缓存',
        subtitle: '查看并清理本地图片缓存释放空间',
        keywords: <String>['缓存', '清理', '图片', '存储', 'cache'],
        categoryLabel: '下载与存储',
        icon: Icons.delete_sweep_outlined,
        category: SettingsCategory.storage,
      ),
      SettingsSearchEntry(
        id: 'storage_image_cache_limit',
        title: '图片缓存上限',
        subtitle: '设置本地临时图片缓存的最大磁盘空间上限',
        keywords: <String>[
          '缓存',
          '上限',
          '空间',
          '磁盘',
          '存储',
          'cache',
          'limit',
          'cap',
          'storage',
        ],
        categoryLabel: '下载与存储',
        icon: Icons.data_usage_outlined,
        category: SettingsCategory.storage,
      ),
      SettingsSearchEntry(
        id: 'storage_view_log_clean',
        title: '阅读记录保存时长',
        subtitle: '按时间自动清理本地浏览与阅读历史记录',
        keywords: <String>[
          '阅读历史',
          '浏览记录',
          '清理',
          '历史',
          'history',
          '永久',
          '永不',
          '不清理',
          'never',
        ],
        categoryLabel: '下载与存储',
        icon: Icons.history_outlined,
        category: SettingsCategory.storage,
      ),
      SettingsSearchEntry(
        id: 'storage_auto_clean',
        title: '图片缓存自动清理',
        subtitle: '设置本地图片缓存自动清理周期',
        keywords: <String>[
          '自动清理',
          '缓存',
          '周期',
          'cache',
          '永久',
          '永不',
          '不清理',
          'never',
        ],
        categoryLabel: '下载与存储',
        icon: Icons.schedule_outlined,
        category: SettingsCategory.storage,
      ),

      // 实验室
      SettingsSearchEntry(
        id: 'lab_discover',
        title: '发现筛选',
        subtitle: '默认关闭，开启后可筛选已加载的更新与排行',
        keywords: <String>['发现', '筛选', '关键词', '订阅', '实验室', 'discover'],
        categoryLabel: '实验室',
        icon: Icons.tune_rounded,
        isLab: true,
      ),
      SettingsSearchEntry(
        id: 'lab_creator_watch',
        title: '画师关注',
        subtitle: '关注画师名称与别名，查看标题匹配候选',
        keywords: <String>['画师', '作者', '关注', '实验室', 'creator'],
        categoryLabel: '实验室',
        icon: Icons.people_outline,
        isLab: true,
      ),
      SettingsSearchEntry(
        id: 'lab_reading_stats',
        title: '阅读统计',
        subtitle: '默认关闭，开启后按需统计本地阅读总量、标签与月度趋势',
        keywords: <String>[
          '统计',
          '阅读统计',
          '数据',
          '趋势',
          '标签',
          '实验室',
          'stats',
          'statistics',
        ],
        categoryLabel: '实验室',
        icon: Icons.bar_chart_rounded,
        isLab: true,
      ),

      // 关于与许可
      SettingsSearchEntry(
        id: 'about_version',
        title: '软件版本',
        subtitle: '查看当前版本号并手动检查已发布更新',
        keywords: <String>['版本', '更新', '检查更新', 'version', 'update'],
        categoryLabel: '关于与许可',
        icon: Icons.info_outline,
        category: SettingsCategory.about,
      ),
      SettingsSearchEntry(
        id: 'about_auto_update_check',
        title: '启动时自动检查更新',
        subtitle: 'Android 每 24 小时检查一次。普通版本仅提醒一次，重要修复每次启动提醒。',
        keywords: <String>[
          '自动更新',
          '自动检查',
          '启动检查',
          '更新',
          '版本',
          'auto',
          'update',
          'check',
        ],
        categoryLabel: '关于与许可',
        icon: Icons.system_update_outlined,
        category: SettingsCategory.about,
      ),
      SettingsSearchEntry(
        id: 'about_third_party_licenses',
        title: '第三方许可',
        subtitle: '查看随应用附带的第三方组件许可与声明',
        keywords: <String>['许可', '开源', '协议', 'license'],
        categoryLabel: '关于与许可',
        icon: Icons.description_outlined,
        category: SettingsCategory.about,
      ),
      SettingsSearchEntry(
        id: 'about_diagnostic_log',
        title: '诊断日志',
        subtitle: '导出、复制或清理本地脱敏崩溃与错误日志',
        keywords: <String>['崩溃', '日志', '诊断', '报错', '导出', 'crash', 'log'],
        categoryLabel: '关于与许可',
        icon: Icons.bug_report_outlined,
        category: SettingsCategory.about,
      ),
    ];

String _normalizeSearchText(String text) {
  return ccConvert(text).toLowerCase().trim();
}

/// Returns visible [SettingsSearchEntry] items matching [query] using
/// `ccConvert`-normalized Simplified/Traditional Chinese matching.
List<SettingsSearchEntry> filterSettingsSearchEntries(
  String query, {
  TargetPlatform? platform,
  bool? isAndroidIo,
  bool? supportsCutout,
}) {
  final visible = allSettingsSearchEntries
      .where(
        (SettingsSearchEntry entry) => entry.isVisible(
          platform: platform,
          isAndroidIo: isAndroidIo,
          supportsCutout: supportsCutout,
        ),
      )
      .toList(growable: false);
  final normalizedQuery = _normalizeSearchText(query);
  if (normalizedQuery.isEmpty) {
    return visible;
  }
  final tokens = normalizedQuery
      .split(RegExp(r'\s+'))
      .where((String t) => t.isNotEmpty)
      .toList(growable: false);
  if (tokens.isEmpty) {
    return visible;
  }

  final scored = <({SettingsSearchEntry entry, int score})>[];
  for (final entry in visible) {
    final titleNorm = _normalizeSearchText(entry.title);
    final subtitleNorm = _normalizeSearchText(entry.subtitle);
    final categoryNorm = _normalizeSearchText(entry.categoryLabel);
    final keywordsNorm = entry.keywords.map(_normalizeSearchText).join(' ');
    final combined = '$titleNorm $subtitleNorm $categoryNorm $keywordsNorm';

    final matchesAll = tokens.every((String token) => combined.contains(token));
    if (!matchesAll) continue;

    var score = 0;
    if (titleNorm == normalizedQuery) {
      score += 100;
    } else if (titleNorm.startsWith(normalizedQuery)) {
      score += 60;
    } else if (titleNorm.contains(normalizedQuery)) {
      score += 40;
    }
    if (categoryNorm.contains(normalizedQuery)) {
      score += 15;
    }
    if (subtitleNorm.contains(normalizedQuery)) {
      score += 10;
    }
    if (keywordsNorm.contains(normalizedQuery)) {
      score += 5;
    }
    scored.add((entry: entry, score: score));
  }

  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.map((e) => e.entry).toList(growable: false);
}

/// Opens the local settings search delegate and navigates to the chosen
/// setting with deep-link scroll-into-view and brief highlight.
Future<void> showSettingsSearch(BuildContext context) async {
  final selected = await showSearch<SettingsSearchEntry?>(
    context: context,
    delegate: SettingsSearchDelegate(),
  );
  if (selected == null || !context.mounted) return;
  if (selected.isLab) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            LabScreen(highlightSettingId: selected.id),
      ),
    );
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (BuildContext context) => SettingsCategoryScreen(
        category: selected.category!,
        highlightSettingId: selected.id,
      ),
    ),
  );
}

class SettingsSearchDelegate extends SearchDelegate<SettingsSearchEntry?> {
  final TargetPlatform? platformOverride;
  final bool? isAndroidIoOverride;
  final bool? supportsCutoutOverride;

  SettingsSearchDelegate({
    this.platformOverride,
    this.isAndroidIoOverride,
    this.supportsCutoutOverride,
  }) : super(searchFieldLabel: '搜索设置');

  @override
  List<Widget>? buildActions(BuildContext context) {
    if (query.isEmpty) {
      return const <Widget>[];
    }
    return <Widget>[
      IconButton(
        tooltip: '清除搜索',
        icon: const Icon(Icons.close),
        onPressed: () {
          query = '';
          showSuggestions(context);
        },
      ),
    ];
  }

  @override
  Widget? buildLeading(BuildContext context) {
    return IconButton(
      tooltip: '返回',
      icon: const Icon(Icons.arrow_back),
      onPressed: () => close(context, null),
    );
  }

  @override
  Widget buildResults(BuildContext context) => _buildMatchList(context);

  @override
  Widget buildSuggestions(BuildContext context) => _buildMatchList(context);

  Widget _buildMatchList(BuildContext context) {
    final matches = filterSettingsSearchEntries(
      query,
      platform: platformOverride,
      isAndroidIo: isAndroidIoOverride,
      supportsCutout: supportsCutoutOverride,
    );
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (matches.isEmpty) {
      return Center(
        key: settingsSearchEmptyStateKey,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.search_off_outlined,
                size: 40,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text('未找到匹配的设置项', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                '试试其他关键词，例如“阅读”“深色”“缓存”或“日志”',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      itemCount: matches.length,
      separatorBuilder: (BuildContext context, int index) =>
          const Divider(height: 1),
      itemBuilder: (BuildContext context, int index) {
        final entry = matches[index];
        return ListTile(
          key: ValueKey<String>('settings_search_result_${entry.id}'),
          leading: Icon(entry.icon, color: colorScheme.onSurfaceVariant),
          title: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  ccConvert(entry.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                ccConvert(entry.categoryLabel),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          subtitle: Text(
            ccConvert(entry.subtitle),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            Icons.chevron_right,
            size: 20,
            color: colorScheme.onSurfaceVariant,
          ),
          onTap: () => close(context, entry),
        );
      },
    );
  }
}

/// Wraps a settings tile to apply a brief tinted highlight when deep-linked
/// from [SettingsSearchDelegate], respecting [appShouldReduceMotion].
class SettingsHighlightContainer extends StatelessWidget {
  final String settingId;
  final bool highlighted;
  final Widget child;

  const SettingsHighlightContainer({
    super.key,
    required this.settingId,
    required this.highlighted,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final reduceMotion = appShouldReduceMotion(context);
    final highlightColor = highlighted
        ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.14)
        : Colors.transparent;
    return Material(
      type: highlighted ? MaterialType.canvas : MaterialType.transparency,
      color: highlightColor,
      animationDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 280),
      child: child,
    );
  }
}
