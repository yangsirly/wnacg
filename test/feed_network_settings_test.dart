import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_foreground_notice.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> tapAndWaitForPreference(
    WidgetTester tester,
    Finder setting,
    bool value,
  ) async {
    // Start the async onChanged callback in the real zone as well as waiting
    // there: pumpAndSettle only drains frames, not SQLite's FFI I/O.
    await tester.runAsync(() async {
      await tester.tap(setting);
      final expected = value.toString();
      final watch = Stopwatch()..start();
      var saved = await readProperty('allow_mobile_preload');
      while (saved != expected && watch.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        saved = await readProperty('allow_mobile_preload');
      }
      expect(saved, expected, reason: 'The settings toggle must finish saving');
    });
    await tester.pumpAndSettle();
  }

  testWidgets('mobile preload setting persists and applies on mobile data', (
    WidgetTester tester,
  ) async {
    final scratch = await tester.runAsync(() async {
      final base = Directory('build/coord43');
      await base.create(recursive: true);
      return base.createTemp('feed_network_settings_');
    });
    if (scratch == null) fail('Could not create isolated settings storage');
    addTearDown(() async {
      feedNetwork.debugSetKind(null);
      try {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await feedNetwork.setAllowMobilePreload(false);
          await closeStorage();
          if (await scratch.exists()) await scratch.delete(recursive: true);
        });
      } finally {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      }
    });

    await tester.runAsync(() async {
      await initStorage(root: scratch.path);
      await writeProperty('host', 'https://feed-settings.invalid');
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initNoReaderAnime();
      await initFullScreenPageNumber();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
      await initDownloadForegroundNotice();
      await initViewLogClean();
      await initAutoCleanConfig();
      if (Platform.isAndroid || Platform.isIOS) await initAppOrientation();
      if (Platform.isAndroid) await initVolumeController();
      await writeProperty('allow_mobile_preload', 'false');
      await feedNetwork.setAllowMobilePreload(false);
      await feedNetwork.ensureInitialized();
      expect(feedNetwork.allowMobilePreload, isFalse);
      expect(await readProperty('allow_mobile_preload'), 'false');
    });
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    feedNetwork.debugSetKind(FeedNetworkKind.mobile);
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;

    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(settingsCategoryAccountKey));
    await tester.pumpAndSettle();
    expect(find.textContaining('feed-settings.invalid'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(settingsCategoryStorageKey));
    await tester.pumpAndSettle();

    final setting = find.byKey(const Key('allow_mobile_preload_setting'));
    await tester.scrollUntilVisible(
      setting,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(setting);
    await tester.pumpAndSettle();
    expect(setting, findsOneWidget);
    expect(
      find.text('Wi-Fi 下自动预加载。开启后，使用移动数据时也会提前加载列表和封面，可能增加流量消耗。'),
      findsOneWidget,
    );
    expect(feedNetwork.eager, isFalse);

    await tapAndWaitForPreference(tester, setting, true);
    expect(feedNetwork.allowMobilePreload, isTrue);
    expect(feedNetwork.eager, isTrue);
    expect(
      await tester.runAsync(() => readProperty('allow_mobile_preload')),
      'true',
    );

    await tapAndWaitForPreference(tester, setting, false);
    expect(feedNetwork.allowMobilePreload, isFalse);
    expect(feedNetwork.eager, isFalse);

    // Wi-Fi always allows preload, while retaining the user's mobile-data choice.
    feedNetwork.debugSetKind(FeedNetworkKind.wifi);
    expect(feedNetwork.eager, isTrue);
    expect(feedNetwork.allowMobilePreload, isFalse);

    // Download Wi-Fi-only setting defaults to true, persists false/true, and gates canRunDownloads.
    feedNetwork.debugSetKind(FeedNetworkKind.mobile);
    final downloadWifiSetting = find.byKey(
      const Key('download_only_wifi_setting'),
    );
    await tester.scrollUntilVisible(
      downloadWifiSetting,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(downloadWifiSetting);
    await tester.pumpAndSettle();
    expect(downloadWifiSetting, findsOneWidget);
    expect(feedNetwork.downloadOnlyWifi, isTrue);
    expect(feedNetwork.canRunDownloads, isFalse);

    await tester.tap(downloadWifiSetting);
    await tester.pumpAndSettle();
    expect(feedNetwork.downloadOnlyWifi, isFalse);
    expect(feedNetwork.canRunDownloads, isTrue);
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        if (await readProperty('download_only_wifi') == 'false') break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(
      await tester.runAsync(() => readProperty('download_only_wifi')),
      'false',
    );

    await tester.tap(downloadWifiSetting);
    await tester.pumpAndSettle();
    expect(feedNetwork.downloadOnlyWifi, isTrue);
    expect(feedNetwork.canRunDownloads, isFalse);
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        if (await readProperty('download_only_wifi') == 'true') break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(
      await tester.runAsync(() => readProperty('download_only_wifi')),
      'true',
    );
  });
}
