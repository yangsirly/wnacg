import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/android_display_mode.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/image_cache_clean.dart';
import 'package:wnacg/configs/image_cache_limit.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_cache_ui_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllSettingsConfigs() async {
    resetLoginStateForTest();
    await initVersion();
    await initTheme();
    await initHost();
    await initPagerColumnCount();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initContentConvert();
    await initNoReaderAnime();
    await initVolumeController();
    await initFullScreenPageNumber();
    await initShowViewedMark();
    await initAppOrientation();
    await initViewLogClean();
    await initAutoCleanConfig();
    await initImageCacheLimitConfig();
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    int maxPumps = 80,
    Duration step = const Duration(milliseconds: 25),
  }) async {
    for (var i = 0; i < maxPumps; i++) {
      if (condition()) {
        return;
      }
      await tester.runAsync(() => Future<void>.delayed(step));
      await tester.pump();
    }
    fail('Condition not satisfied within $maxPumps pumps.');
  }

  Future<void> scrollSettingsTo(
    WidgetTester tester,
    Finder target, {
    double delta = 200,
  }) async {
    final scrollable = find.descendant(
      of: find.byType(SettingsCategoryScreen),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
    await tester.pump();
  }

  Future<void> cleanupTempDirs() async {
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort temp cleanup.
        }
      }
    }
    tempDirs.clear();
  }

  tearDown(() {
    ToastManager().dismissAll();
    resetAndroidDisplayModeForTest();
    resetLoginStateForTest();
    resetImageCacheForTest();
    resetImageCacheLimitForTest();
  });

  group('formatImageCacheSize & backend imageCacheSizeBytes', () {
    test('formats byte sizes cleanly across units', () {
      expect(formatImageCacheSize(-5), '0 B');
      expect(formatImageCacheSize(0), '0 B');
      expect(formatImageCacheSize(512), '512 B');
      expect(formatImageCacheSize(1536), '1.5 KB');
      expect(formatImageCacheSize(2 * 1024 * 1024 + 512 * 1024), '2.50 MB');
      expect(
        formatImageCacheSize(1024 * 1024 * 1024 + 512 * 1024 * 1024),
        '1.50 GB',
      );
    });

    test(
      'imageCacheSizeBytes counts only files directly in image_cache and ignores downloads/db/subdirs',
      () async {
        final root = await createTempRoot('size_scope_');
        try {
          await initStorage(root: root.path);

          final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
          // Before directory exists: returns 0 without creating the directory.
          expect(await cacheDir.exists(), isFalse);
          expect(await methods.imageCacheSizeBytes(), 0);
          expect(await cacheDir.exists(), isFalse);

          // Create downloads, DB properties, legacy root file, and foreign subdir inside image_cache.
          await writeProperty('keep_prop', 'yes');
          final downloadFile = File(
            p.join(dataDir.path, 'downloads', '99', '001.jpg'),
          );
          await downloadFile.parent.create(recursive: true);
          await downloadFile.writeAsBytes(
            List<int>.filled(8192, 0xAB),
            flush: true,
          );

          final legacyFile = File(p.join(root.path, 'legacy.bin'));
          await legacyFile.writeAsBytes(
            List<int>.filled(4096, 0xCD),
            flush: true,
          );

          final foreignSubdirFile = File(
            p.join(cacheDir.path, 'nested', 'keep.bin'),
          );
          await foreignSubdirFile.parent.create(recursive: true);
          await foreignSubdirFile.writeAsBytes(
            List<int>.filled(2048, 0xEF),
            flush: true,
          );

          // Only regular files directly inside image_cache are counted.
          expect(await methods.imageCacheSizeBytes(), 0);

          final imgA = File(p.join(cacheDir.path, 'a.png'));
          final metaA = File(p.join(cacheDir.path, 'a.meta.json'));
          final imgB = File(p.join(cacheDir.path, 'b.jpg'));
          await imgA.writeAsBytes(List<int>.filled(3000, 1), flush: true);
          await metaA.writeAsBytes(
            utf8.encode('{"file":"a.png"}'),
            flush: true,
          );
          await imgB.writeAsBytes(List<int>.filled(1500, 2), flush: true);

          final expectedBytes =
              await imgA.length() + await metaA.length() + await imgB.length();
          expect(await methods.imageCacheSizeBytes(), expectedBytes);

          // cleanAllCache clears only direct regular files in image_cache.
          await methods.cleanAllCache();
          expect(await methods.imageCacheSizeBytes(), 0);
          expect(await imgA.exists(), isFalse);
          expect(await metaA.exists(), isFalse);
          expect(await imgB.exists(), isFalse);
          expect(await downloadFile.exists(), isTrue);
          expect(await legacyFile.exists(), isTrue);
          expect(await foreignSubdirFile.exists(), isTrue);
          expect(await readProperty('keep_prop'), 'yes');
        } finally {
          await closeStorage();
          await cleanupTempDirs();
        }
      },
    );
  });

  group('ImageCacheCleanSetting on-demand loading & rebuild safety', () {
    testWidgets(
      'defers size calculation post-frame, avoids rescanning on rebuilds, and guards stale scans',
      (WidgetTester tester) async {
        var loadCalls = 0;
        var clearCalls = 0;
        final initialScan = Completer<int>();
        final postCleanScan = Completer<int>();

        final controller = ImageCacheCleanController(
          loadSizeBytes: () {
            loadCalls++;
            if (loadCalls == 1) {
              return initialScan.future;
            }
            return postCleanScan.future;
          },
          clearCache: () async {
            clearCalls++;
          },
        );
        addTearDown(controller.dispose);

        var parentTick = 0;
        var loadCallsDuringInitialBuild = -1;
        late StateSetter rebuildParent;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  rebuildParent = setState;
                  if (loadCallsDuringInitialBuild == -1) {
                    loadCallsDuringInitialBuild = loadCalls;
                  }
                  return Column(
                    children: [
                      Text('tick:$parentTick'),
                      ImageCacheCleanSetting(controller: controller),
                    ],
                  );
                },
              ),
            ),
          ),
        );

        // Frame 0 build finishes before post-frame disk scan starts, then runs once post-frame.
        expect(loadCallsDuringInitialBuild, 0);
        expect(find.text('清理图片缓存'), findsOneWidget);
        expect(find.text('正在计算...'), findsOneWidget);
        expect(loadCalls, 1);

        // Repeated parent rebuilds must not trigger additional scans.
        for (var i = 0; i < 4; i++) {
          rebuildParent(() => parentTick++);
          await tester.pump();
        }
        expect(loadCalls, 1);

        // Tapping Clean before initial scan finishes still works and ignores stale scan result.
        await tester.tap(find.text('清理图片缓存'));
        await tester.pumpAndSettle();
        expect(find.textContaining('不会删除已下载的漫画和阅读历史记录'), findsOneWidget);

        await tester.tap(find.text('确定'));
        await tester.pump();
        expect(clearCalls, 1);
        expect(find.text('正在清理...'), findsOneWidget);

        // Complete the stale initial scan first -> must be ignored.
        initialScan.complete(500 * 1024);
        await tester.pump();
        expect(find.text('当前缓存：500.0 KB'), findsNothing);

        // Complete the post-clean scan -> updates cleanly to 0 B.
        postCleanScan.complete(0);
        await tester.pump();
        expect(find.text('当前缓存：0 B'), findsOneWidget);

        // Drain toast timer cleanly.
        ToastManager().dismissAll();
        await tester.pump(const Duration(seconds: 5));
      },
    );
  });

  group('SettingsScreen end-to-end cache cleanup, cancellation & preservation', () {
    testWidgets(
      'preserves staged transition & refresh entry, confirms cancel/clean, updates size, and retains downloads & history',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1080, 2376);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final root = await tester.runAsync(
          () => createTempRoot('settings_e2e_'),
        );
        late File cachedImgFile;
        late File cachedMetaFile;
        late File downloadPageFile;
        late int seededCacheBytes;

        try {
          await tester.runAsync(() async {
            await initStorage(root: root!.path);
            await initAllSettingsConfigs();

            // Seed real image_cache files (image + metadata).
            final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
            await cacheDir.create(recursive: true);
            cachedImgFile = File(p.join(cacheDir.path, 'sample_cover.png'));
            cachedMetaFile = File(
              p.join(cacheDir.path, 'sample_cover.meta.json'),
            );
            await cachedImgFile.writeAsBytes(
              List<int>.filled(4096, 0x33),
              flush: true,
            );
            await cachedMetaFile.writeAsBytes(
              utf8.encode(
                '{"file":"sample_cover.png","width":10,"height":10,"size":4096,"updatedAt":1,"accessedAt":1,"fileMtime":1}',
              ),
              flush: true,
            );
            seededCacheBytes =
                await cachedImgFile.length() + await cachedMetaFile.length();

            // Seed real reading history record (view_log).
            await methods.saveViewInfo(
              const ComicSimple(
                id: 7001,
                title: '历史保留测试漫画',
                cover: 'https://img4.wnimg2.cfd/data/cover.png',
                favouriteId: 0,
              ),
            );
            await methods.updateViewLog(7001, 5);

            // Seed real downloaded comic record + offline page file.
            downloadPageFile = File(
              p.join(dataDir.path, 'downloads', '8001', '001.jpg'),
            );
            await downloadPageFile.parent.create(recursive: true);
            await downloadPageFile.writeAsBytes(const <int>[
              0xFF,
              0xD8,
              0xFF,
              0xD9,
            ], flush: true);
            await db.insert('downloads', <String, Object?>{
              'id': 8001,
              'host': 'https://www.cloudwn.shop',
              'cover': 'https://img4.wnimg2.cfd/data/d_cover.png',
              'title': '下载保留测试漫画',
              'status': 1,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': 1,
              'page_down': 1,
              'deleting': 0,
              'cover_path': 'downloads/8001/001.jpg',
              'labels_json': '[]',
              'tags_json': '[]',
              'description': 'desc',
              'created_at': 1000,
              'updated_at': 1000,
            });
            await db.insert('download_pages', <String, Object?>{
              'comic_id': 8001,
              'page_index': 0,
              'width': 100,
              'height': 150,
              'format': 'jpg',
              'path': 'downloads/8001/001.jpg',
              'url': 'https://img4.wnimg2.cfd/data/8001/001.jpg',
              'caption': '',
              'status': 1,
            });
            await writeProperty('custom_user_flag', 'keep_intact');
          });

          // Enable Android display-mode hooks to confirm high-refresh entry stays intact.
          resetAndroidDisplayModeForTest(
            hooks: AndroidDisplayModePlatformHooks(
              isAndroid: () => true,
              getAndroidVersion: () => 36,
              loadProperty: (_) async => 'auto',
              saveProperty: (_, _) async {},
              setAndroidMode: (_) async => const {
                'sdkInt': 36,
                'supportedHz': [60, 90, 120],
                'currentHz': 120.0,
                'appliedStrategy': 'arr_auto',
                'arrSupported': true,
                'requestedMode': 'auto',
              },
              loadAndroidDisplayState: () async => const {},
              loadAndroidModes: () async => const [],
            ),
          );
          await tester.runAsync(() async {
            await initAndroidDisplayMode();
            await waitForAndroidDisplayModeSyncForTest();
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme!.copyWith(platform: TargetPlatform.android),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsScreen(),
                        ),
                      );
                    },
                    child: const Text('OpenSettings'),
                  ),
                ),
              ),
            ),
          );

          // Push SettingsScreen with animations enabled: hub renders the 6 categories immediately.
          await tester.tap(find.text('OpenSettings'));
          await tester.pump();
          expect(
            find.byType(SettingsScreen, skipOffstage: false),
            findsOneWidget,
          );
          await tester.pumpAndSettle();

          // High-refresh entry remains intact under 外观与显示.
          await tester.tap(find.byKey(settingsCategoryAppearanceKey));
          await tester.pumpAndSettle();
          final refreshTile = find.widgetWithText(ListTile, '屏幕刷新率(安卓)');
          await scrollSettingsTo(tester, refreshTile);
          expect(refreshTile, findsOneWidget);

          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          // Open 下载与存储 and scroll to auto-clean and manual image cache clean.
          await tester.tap(find.byKey(settingsCategoryStorageKey));
          await tester.pumpAndSettle();
          final cleanTile = find.widgetWithText(ListTile, '清理图片缓存');
          await scrollSettingsTo(tester, cleanTile);
          expect(cleanTile, findsOneWidget);
          expect(find.widgetWithText(ListTile, '图片缓存自动清理'), findsOneWidget);

          final expectedSizeLabel =
              '当前缓存：${formatImageCacheSize(seededCacheBytes)}';
          await pumpUntil(
            tester,
            () => find.text(expectedSizeLabel).evaluate().isNotEmpty,
          );
          expect(
            find.descendant(
              of: cleanTile,
              matching: find.text(expectedSizeLabel),
            ),
            findsOneWidget,
          );

          // 1. Tap -> confirmation dialog explicitly states downloads and history are preserved -> tap 取消.
          await tester.tap(cleanTile);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.textContaining('下载'), findsWidgets);
          expect(find.textContaining('历史'), findsWidgets);
          expect(find.textContaining('不会删除已下载的漫画和阅读历史记录'), findsOneWidget);

          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();

          // Cancellation keeps files and reported size untouched.
          expect(await tester.runAsync(() => cachedImgFile.exists()), isTrue);
          expect(await tester.runAsync(() => cachedMetaFile.exists()), isTrue);
          expect(
            await tester.runAsync(() => methods.imageCacheSizeBytes()),
            seededCacheBytes,
          );
          expect(find.text(expectedSizeLabel), findsOneWidget);

          // 2. Tap -> confirm 确定 -> clears image cache, updates size to 0 B, retains downloads & history.
          await tester.tap(cleanTile);
          await tester.pumpAndSettle();
          await tester.tap(find.text('确定'));
          await pumpUntil(
            tester,
            () => find.text('当前缓存：0 B').evaluate().isNotEmpty,
          );

          expect(
            find.descendant(of: cleanTile, matching: find.text('当前缓存：0 B')),
            findsOneWidget,
          );

          // Disk image cache is actually emptied.
          expect(await tester.runAsync(() => cachedImgFile.exists()), isFalse);
          expect(await tester.runAsync(() => cachedMetaFile.exists()), isFalse);
          expect(await tester.runAsync(() => methods.imageCacheSizeBytes()), 0);
          expect(
            debugHasResolvedImageInMemoryCache(
              'https://img4.wnimg2.cfd/data/cover.png',
            ),
            isFalse,
          );

          // Downloads, reading history, and user properties remain intact.
          expect(
            await tester.runAsync(() => downloadPageFile.exists()),
            isTrue,
          );
          expect(
            await tester.runAsync(() => downloadPageFile.readAsBytes()),
            equals(const <int>[0xFF, 0xD8, 0xFF, 0xD9]),
          );
          final downloadsRes = await tester.runAsync(() => methods.downloads());
          expect(downloadsRes!.downloads.map((e) => e.id), contains(8001));

          final historyRes = await tester.runAsync(
            () => methods.fetchHistory(0),
          );
          expect(historyRes!.comics.map((e) => e.id), contains(7001));
          expect(await tester.runAsync(() => methods.loadViewLog(7001)), 5);
          expect(
            await tester.runAsync(() => readProperty('custom_user_flag')),
            'keep_intact',
          );

          // Leave and re-enter 下载与存储 -> keeps 0 B cleanly.
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(settingsCategoryStorageKey));
          await tester.pumpAndSettle();
          await scrollSettingsTo(tester, cleanTile, delta: 300);
          await pumpUntil(
            tester,
            () => find
                .descendant(of: cleanTile, matching: find.text('当前缓存：0 B'))
                .evaluate()
                .isNotEmpty,
          );
          expect(
            find.descendant(of: cleanTile, matching: find.text('当前缓存：0 B')),
            findsOneWidget,
          );

          // Drain toast timer cleanly before teardown.
          ToastManager().dismissAll();
          await tester.pump(const Duration(seconds: 5));
        } finally {
          ToastManager().dismissAll();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            await closeStorage();
            await cleanupTempDirs();
          });
        }
      },
    );
  });

  group('ImageCacheLimit config & setting tile', () {
    test(
      'persists preset, falls back to 256 MB on missing/corrupt/non-positive values, and rejects invalid apply',
      () async {
        final root = await createTempRoot('cap_config_');
        try {
          await initStorage(root: root.path);

          // Missing property -> default 256 MB.
          await initImageCacheLimitConfig();
          expect(currentImageCacheLimitMb, defaultImageCacheLimitMb);
          expect(currentImageCacheMaxBytes(), 256 * 1024 * 1024);

          // Corrupt property -> fallback 256 MB.
          await writeProperty('imageCacheMaxMb', 'not-a-number');
          await reloadImageCacheLimitConfig();
          expect(currentImageCacheLimitMb, defaultImageCacheLimitMb);
          expect(currentImageCacheMaxBytes(), 256 * 1024 * 1024);

          // Non-positive property -> fallback 256 MB.
          await writeProperty('imageCacheMaxMb', '0');
          await reloadImageCacheLimitConfig();
          expect(currentImageCacheLimitMb, defaultImageCacheLimitMb);
          expect(currentImageCacheMaxBytes(), 256 * 1024 * 1024);

          // Valid apply persists and updates backend cap.
          await applyImageCacheLimitMb(512, triggerTrim: false);
          expect(currentImageCacheLimitMb, 512);
          expect(currentImageCacheMaxBytes(), 512 * 1024 * 1024);
          expect(await readProperty('imageCacheMaxMb'), '512');

          // Reload restores persisted 512 MB.
          resetImageCacheLimitForTest();
          expect(currentImageCacheLimitMb, 256);
          await reloadImageCacheLimitConfig();
          expect(currentImageCacheLimitMb, 512);
          expect(currentImageCacheMaxBytes(), 512 * 1024 * 1024);

          // Invalid apply throws ArgumentError.
          await expectLater(applyImageCacheLimitMb(0), throwsArgumentError);
          await expectLater(applyImageCacheLimitMb(-128), throwsArgumentError);
        } finally {
          await closeStorage();
          await cleanupTempDirs();
        }
      },
    );

    testWidgets(
      'renders usage-vs-cap subtitle, shows 5 presets with scope note, and updates persisted cap on selection',
      (WidgetTester tester) async {
        final root = await tester.runAsync(() => createTempRoot('cap_widget_'));
        final controller = ImageCacheCleanController(
          loadSizeBytes: () async => 10 * 1024 * 1024,
          clearCache: () async {},
        );
        addTearDown(controller.dispose);

        try {
          await tester.runAsync(() async {
            await initStorage(root: root!.path);
            await initImageCacheLimitConfig();
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              home: Scaffold(
                body: imageCacheLimitSetting(controller: controller),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('图片缓存上限'), findsOneWidget);
          expect(find.text('当前已用 10.00 MB / 上限 256 MB'), findsOneWidget);

          await tester.tap(find.text('图片缓存上限'));
          await tester.pumpAndSettle();

          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text('仅限制临时图片缓存，不影响已下载漫画与阅读历史。'), findsOneWidget);
          expect(find.text('128 MB'), findsOneWidget);
          expect(find.text('256 MB（默认）'), findsOneWidget);
          expect(find.text('512 MB'), findsOneWidget);
          expect(find.text('1 GB'), findsOneWidget);
          expect(find.text('2 GB'), findsOneWidget);

          await tester.tap(find.text('1 GB'));
          await pumpUntil(tester, () => currentImageCacheLimitMb == 1024);
          await tester.pumpAndSettle();

          expect(currentImageCacheLimitMb, 1024);
          expect(currentImageCacheMaxBytes(), 1024 * 1024 * 1024);
          expect(find.text('当前已用 10.00 MB / 上限 1 GB'), findsOneWidget);
          expect(
            await tester.runAsync(() => readProperty('imageCacheMaxMb')),
            '1024',
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            await closeStorage();
            await cleanupTempDirs();
          });
        }
      },
    );
  });
}
