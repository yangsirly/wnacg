import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/app_update.dart';
import 'package:wnacg/configs/app_update_state.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/settings_screen.dart';
import 'package:wnacg/screens/settings_search.dart';

AppUpdateRelease _makeRelease({
  bool critical = false,
  String tag = 'v1.4.0+80',
  String releaseName = '1.4.0',
  int apkSize = 26 * 1024 * 1024,
  String releaseNotes = '• 新增隐私遮罩开关\n• 优化更新检查体验',
}) {
  final base =
      'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download/$tag';
  return AppUpdateRelease(
    isCritical: critical,
    version: ReleaseVersion.parse(tag),
    tagName: tag,
    releaseName: releaseName,
    apkUri: Uri.parse('$base/wnacg-$releaseName-arm64.apk'),
    checksumUri: Uri.parse('$base/SHA256SUMS.txt'),
    apkName: 'wnacg-$releaseName-arm64.apk',
    apkSize: apkSize,
    releaseNotes: releaseNotes,
  );
}

class _StubUpdateService extends AppUpdateService {
  _StubUpdateService({
    required this.onCheck,
    AppChannel channel = AppChannel.stable,
    Future<ReleaseVersion> Function()? installed,
  }) : super(appChannel: channel, currentVersion: installed);

  final Future<AppUpdateCheckResult> Function() onCheck;
  int checkCount = 0;

  @override
  Future<AppUpdateCheckResult> checkForUpdate() {
    checkCount++;
    return onCheck();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_proactive_update_');
    await initStorage(root: root.path);
    await initVersion();
    await initTheme();
    appUpdateState.resetForTest(channel: AppChannel.stable);
  });

  tearDown(() async {
    resetPendingApkInstallForTest();
    appUpdateState.resetForTest();
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('Release notes sanitization & parsing', () {
    test('strips Markdown/HTML and bounds long notes cleanly', () {
      const raw = '''
<!-- hidden comment -->
## 更新内容
- **修复** [分流镜像](https://example.com) 连接失败
* `新增` <div>隐私保护开关</div>
''';
      final cleaned = sanitizeReleaseNotes(raw);
      expect(cleaned, contains('更新内容'));
      expect(cleaned, contains('• 修复 分流镜像 连接失败'));
      expect(cleaned, contains('• 新增 隐私保护开关'));
      expect(cleaned, isNot(contains('<!--')));
      expect(cleaned, isNot(contains('<div>')));
      expect(cleaned, isNot(contains('https://example.com')));

      final manyLines = List<String>.generate(40, (i) => '- 条目 $i').join('\n');
      final bounded = sanitizeReleaseNotes(
        manyLines,
        maxLines: 5,
        maxChars: 200,
      );
      expect(bounded.split('\n').length, lessThanOrEqualTo(5));
      expect(bounded.endsWith('…'), isTrue);
    });

    test('AppUpdateService parses GitHub release body into releaseNotes', () async {
      final base =
          'https://github.com/$githubRepositoryOwner/$githubRepositoryName/releases/download/v1.4.0+80';
      final payload = <String, dynamic>{
        'tag_name': 'v1.4.0+80',
        'name': 'v1.4.0',
        'draft': false,
        'prerelease': false,
        'body':
            '<!-- wnacg-update: critical -->\n### Highlights\n- Fixed parser timeout\n- Added changelog view',
        'assets': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'wnacg-v1.4.0-arm64.apk',
            'browser_download_url': '$base/wnacg-v1.4.0-arm64.apk',
            'size': 2048,
          },
          <String, dynamic>{
            'name': 'SHA256SUMS.txt',
            'browser_download_url': '$base/SHA256SUMS.txt',
          },
        ],
      };
      final service = AppUpdateService(
        client: MockClient(
          (_) async => http.Response(jsonEncode(payload), 200),
        ),
        appChannel: AppChannel.stable,
        currentVersion: () async => ReleaseVersion.parse('1.3.0+70'),
      );
      addTearDown(service.close);

      final result = await service.checkForUpdate();
      expect(result.release, isNotNull);
      expect(result.release!.isCritical, isTrue);
      expect(result.release!.releaseNotes, isNot(contains('<!--')));
      expect(result.release!.releaseNotes, contains('Highlights'));
      expect(result.release!.releaseNotes, contains('• Fixed parser timeout'));
    });
  });

  test('critical markers and bold spans preserve visible text', () {
    for (final token in [
      '[重要修复]',
      '【重要修复】',
      '[严重修复]',
      '【严重修复】',
      '紧急修复',
      '[CrItIcAl]',
    ]) {
      expect(isCriticalUpdate('$token 书架', null), isTrue);
      expect(isCriticalUpdate('', '- $token 书架'), isTrue);
    }
    expect(isCriticalUpdate('优化', '修复小问题'), isFalse);
    final notes = sanitizeReleaseNotes(
      '<!-- hidden -->修复**书架**与**搜索**',
      preserveBold: true,
    );
    final span = updateNotesSpan(notes);
    expect(span.toPlainText(), '修复书架与搜索');
    expect(
      span.children!
          .where((s) => s.style?.fontWeight == FontWeight.bold)
          .length,
      2,
    );
  });

  test('cached download rejects another channel and invalid asset hosts', () {
    final raw = _makeRelease().toCache(AppChannel.stable);
    expect(
      () => AppUpdateRelease.fromCache(raw, AppChannel.beta),
      throwsFormatException,
    );
    expect(
      () => AppUpdateRelease.fromCache(
        raw.replaceAll('github.com', 'example.org'),
        AppChannel.stable,
      ),
      throwsA(isA<AppUpdateException>()),
    );
  });

  testWidgets(
    'barrier dismissal still persists ordinary prompt without ignoring settings',
    (tester) async {
      final release = _makeRelease();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      late Future<void> dialog;
      await tester.runAsync(() async {
        await appUpdateState.recordCheckResult(
          AppUpdateCheckResult(channel: AppChannel.stable, release: release),
        );
        dialog = openDiscoveredAppUpdate(
          tester.element(find.byType(Scaffold)),
          release: release,
          channel: AppChannel.stable,
          startup: true,
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.4.0'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await dialog;
        expect(await appUpdateState.startupPrompt(), isNull);
        expect(appUpdateState.value.showSettingsBanner, isTrue);
      });
    },
  );

  for (final critical in [false, true]) {
    test(
      'cold launches, cooldown, disable and upgrade critical=$critical',
      () async {
        var installed = ReleaseVersion.parse('1.3.0+70');
        var remote = _makeRelease(critical: critical);
        final service = _StubUpdateService(
          installed: () async => installed,
          onCheck: () async =>
              AppUpdateCheckResult(channel: AppChannel.stable, release: remote),
        );
        addTearDown(service.close);
        var clock = DateTime(2027);
        Future<AppUpdateRelease?> launch() async {
          appUpdateState.resetForTest();
          await initAppUpdateConfig();
          await runStartupUpdateCheckIfDue(
            isAndroidOverride: true,
            serviceFactory: () => service,
            now: () => clock,
          );
          return appUpdateState.startupPrompt();
        }

        final first = await launch();
        expect(first, same(remote));
        await appUpdateState.recordPromptShown(first!);
        final second = await launch();
        expect(second?.tagName, critical ? remote.tagName : null);
        expect(service.checkCount, 1);
        if (critical) {
          expect(second!.apkUri, remote.apkUri);
          expect(second.checksumUri, remote.checksumUri);
          expect(second.releaseNotes, remote.releaseNotes);
          expect(
            await methods.loadProperty(k: appUpdateLastPromptedProperty),
            isEmpty,
          );
          await appUpdateState.ignoreRelease(second);
          expect(appUpdateState.value.ignoredVersionTag, isEmpty);
        }
        await appUpdateState.setAutoCheckEnabled(false);
        expect(await launch(), isNull);
        expect(service.checkCount, 1);
        await appUpdateState.setAutoCheckEnabled(true);
        clock = clock.add(const Duration(days: 1));
        remote = _makeRelease(tag: 'v1.5.0+85', critical: critical);
        expect(await launch(), same(remote));
        installed = remote.version;
        expect(await launch(), isNull);
        expect(
          await methods.loadProperty(k: appUpdateCachedReleaseProperty),
          isEmpty,
        );
        expect(service.checkCount, 2);
      },
    );

    testWidgets(
      'startup dialog narrow large text, all themes critical=$critical',
      (tester) async {
        tester.view.physicalSize = const Size(320, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final dark = ThemeData.dark();
        for (final theme in [
          ThemeData.light(),
          dark,
          dark.copyWith(
            colorScheme: dark.colorScheme.copyWith(
              surface: Colors.black,
              surfaceContainerHigh: Colors.black,
            ),
          ),
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (_, child) => MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 600),
                  textScaler: TextScaler.linear(2),
                ),
                child: child!,
              ),
              home: const Scaffold(),
            ),
          );
          await tester.pumpAndSettle();
          final future = showStartupUpdateDialog(
            tester.element(find.byType(Scaffold)),
            _makeRelease(critical: critical, releaseNotes: '修复**书架**\n' * 30),
          );
          await tester.pumpAndSettle();
          expect(
            find.text(critical ? '重要修复更新 v1.4.0' : '发现新版本 v1.4.0'),
            findsOneWidget,
          );
          expect(find.text('重要修复'), critical ? findsOneWidget : findsNothing);
          if (critical) {
            expect(find.byIcon(Icons.priority_high_rounded), findsOneWidget);
            expect(
              tester
                  .widget<Text>(find.textContaining('本次更新修复'))
                  .style!
                  .fontWeight,
              FontWeight.bold,
            );
          }
          expect(find.text('立即更新'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text(critical ? '本次暂不更新' : '稍后再说（不再提醒此版本）'));
          await tester.pumpAndSettle();
          expect(await future, AppUpdateDialogAction.later);
        }
      },
    );
  }

  group('Startup throttled update check', () {
    test(
      'skips non-Android, throttles within 24h, and respects autoCheck toggle',
      () async {
        final release = _makeRelease();
        final service = _StubUpdateService(
          onCheck: () async => AppUpdateCheckResult(
            channel: AppChannel.stable,
            release: release,
          ),
        );
        var clock = DateTime(2026, 12, 30, 12, 0);

        // Non-Android skips check completely.
        final nonAndroidRan = await runStartupUpdateCheckIfDue(
          isAndroidOverride: false,
          serviceFactory: () => service,
          now: () => clock,
        );
        expect(nonAndroidRan, isFalse);
        expect(service.checkCount, 0);

        // First Android run executes and records state.
        final firstRan = await runStartupUpdateCheckIfDue(
          isAndroidOverride: true,
          serviceFactory: () => service,
          now: () => clock,
        );
        expect(firstRan, isTrue);
        expect(service.checkCount, 1);
        expect(appUpdateState.value.hasUnignoredUpdate, isTrue);
        expect(appUpdateState.value.lastCheckedAt, clock);

        // Within 24 hours: throttled.
        clock = clock.add(const Duration(hours: 23, minutes: 59));
        final throttledRan = await runStartupUpdateCheckIfDue(
          isAndroidOverride: true,
          serviceFactory: () => service,
          now: () => clock,
        );
        expect(throttledRan, isFalse);
        expect(service.checkCount, 1);

        // After 24 hours: runs again.
        clock = clock.add(const Duration(minutes: 2));
        final secondRan = await runStartupUpdateCheckIfDue(
          isAndroidOverride: true,
          serviceFactory: () => service,
          now: () => clock,
        );
        expect(secondRan, isTrue);
        expect(service.checkCount, 2);

        // Disabling auto-check persists across reload and blocks startup checks.
        await appUpdateState.setAutoCheckEnabled(false);
        appUpdateState.resetForTest();
        await reloadRestoredConfigs(
          reloadPreferences: true,
          reloadDiscover: false,
          reloadRecommend: false,
        );
        expect(appUpdateState.value.autoCheckEnabled, isFalse);

        clock = clock.add(const Duration(days: 2));
        final disabledRan = await runStartupUpdateCheckIfDue(
          isAndroidOverride: true,
          serviceFactory: () => service,
          now: () => clock,
        );
        expect(disabledRan, isFalse);
        expect(service.checkCount, 2);
      },
    );

    test(
      'fails silently without throwing when background check fails',
      () async {
        final failingService = _StubUpdateService(
          onCheck: () async => throw const SocketException('offline'),
        );
        final ran = await runStartupUpdateCheckIfDue(
          isAndroidOverride: true,
          serviceFactory: () => failingService,
        );
        expect(ran, isFalse);
        expect(failingService.checkCount, 1);
        expect(await appUpdateState.startupPrompt(), isNull);
      },
    );
  });

  group('Update badges, Settings banner, changelog dialog, and Ignore flow', () {
    testWidgets(
      'shows badge on main tab Settings icon, banner and About badge on SettingsScreen, and hides all on Ignore until newer version',
      (WidgetTester tester) async {
        final release = _makeRelease(
          tag: 'v1.4.0+80',
          releaseName: '1.4.0',
          releaseNotes: '• 修复站点解析问题\n• 新增更新日志查看',
        );
        await tester.runAsync(
          () => appUpdateState.recordCheckResult(
            AppUpdateCheckResult(channel: AppChannel.stable, release: release),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: Builder(
              builder: (context) => Scaffold(
                appBar: buildMainTabAppBar(
                  context: context,
                  title: const Text('首页'),
                ),
                body: const SizedBox.shrink(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Main tab header shows update badge dot on Settings icon.
        expect(find.byKey(mainTabSettingsUpdateBadgeKey), findsOneWidget);

        // Tap Settings icon to open SettingsScreen.
        await tester.tap(find.byKey(mainTabSettingsActionKey));
        await tester.pumpAndSettle();

        // Settings hub displays top update banner card and About badge.
        expect(find.byKey(settingsUpdateBannerKey), findsOneWidget);
        expect(find.text('发现新版本 1.4.0'), findsOneWidget);
        expect(find.textContaining('26.0 MB'), findsOneWidget);
        expect(find.textContaining('修复站点解析问题'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(settingsAboutUpdateBadgeKey),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.byKey(settingsAboutUpdateBadgeKey), findsOneWidget);

        // Scroll back to top and dismiss banner: hides only the banner, keeping About badge.
        await tester.drag(find.byType(ListView).first, const Offset(0, 400));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsUpdateBannerDismissKey));
        await tester.pumpAndSettle();
        expect(find.byKey(settingsUpdateBannerKey), findsNothing);
        await tester.scrollUntilVisible(
          find.byKey(settingsAboutUpdateBadgeKey),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.byKey(settingsAboutUpdateBadgeKey), findsOneWidget);

        // Re-record a newer version to restore banner and test changelog dialog + Ignore.
        final newer = _makeRelease(
          tag: 'v1.4.1+81',
          releaseName: '1.4.1',
          releaseNotes: '• 紧急修复镜像回退\n• 改进阅读器缓存',
        );
        await tester.runAsync(
          () => appUpdateState.recordCheckResult(
            AppUpdateCheckResult(channel: AppChannel.stable, release: newer),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView).first, const Offset(0, 400));
        await tester.pumpAndSettle();
        expect(find.byKey(settingsUpdateBannerKey), findsOneWidget);

        // Tap View Update to open changelog dialog.
        await tester.tap(find.byKey(settingsUpdateBannerViewKey));
        await tester.pumpAndSettle();

        expect(find.text('发现 1.4.1'), findsOneWidget);
        expect(find.text('更新日志'), findsOneWidget);
        expect(find.byKey(appUpdateChangelogScrollKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(appUpdateChangelogScrollKey),
            matching: find.textContaining('紧急修复镜像回退'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(appUpdateIgnoreButtonKey), findsOneWidget);
        expect(find.text('稍后'), findsOneWidget);
        expect(find.text('下载更新'), findsOneWidget);

        // Tap Ignore this version: hides banner, About badge, and main tab badge.
        await tester.tap(find.byKey(appUpdateIgnoreButtonKey));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(settingsUpdateBannerKey), findsNothing);
        expect(find.byKey(settingsAboutUpdateBadgeKey), findsNothing);

        // Pop back to main tab and confirm badge dot is gone.
        Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byKey(mainTabSettingsUpdateBadgeKey), findsNothing);

        // Re-checking the same version keeps badges hidden; a higher version restores them.
        await tester.runAsync(
          () => appUpdateState.recordCheckResult(
            AppUpdateCheckResult(channel: AppChannel.stable, release: newer),
          ),
        );
        await tester.pump();
        expect(find.byKey(mainTabSettingsUpdateBadgeKey), findsNothing);

        final evenNewer = _makeRelease(tag: 'v1.5.0+85', releaseName: '1.5.0');
        await tester.runAsync(
          () => appUpdateState.recordCheckResult(
            AppUpdateCheckResult(
              channel: AppChannel.stable,
              release: evenNewer,
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(mainTabSettingsUpdateBadgeKey), findsOneWidget);
      },
    );

    testWidgets(
      'VersionInfo displays tap-to-check copy and last-checked status, and About exposes auto-check toggle',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const SettingsCategoryScreen(
              category: SettingsCategory.about,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('软件版本'), findsOneWidget);
        expect(find.textContaining('点击检查更新'), findsOneWidget);
        expect(find.textContaining('上次检查：尚未检查'), findsOneWidget);
        expect(find.byKey(settingsAutoUpdateCheckKey), findsOneWidget);

        // Toggle auto-check off via switch.
        await tester.tap(find.byKey(settingsAutoUpdateCheckKey));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(appUpdateState.value.autoCheckEnabled, isFalse);

        // Settings search indexes the auto-check toggle.
        final matches = filterSettingsSearchEntries(
          '自动更新',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        ).map((e) => e.id);
        expect(matches, contains('about_auto_update_check'));
      },
    );

    Future<void> waitUntil(
      WidgetTester tester,
      bool Function() condition, {
      int maxAttempts = 100,
    }) async {
      for (var i = 0; i < maxAttempts && !condition(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets(
      'openDiscoveredAppUpdate resumes pending APK install once on AppLifecycleState.resumed and cleans observer',
      (WidgetTester tester) async {
        final apkFile = File('${root.path}${Platform.pathSeparator}update.apk')
          ..writeAsBytesSync(const <int>[1, 2, 3, 4], flush: true);
        final release = _makeRelease();
        final downloadGate = Completer<void>();
        final service = _PendingInstallStubUpdateService(
          release: release,
          apkPath: apkFile.path,
          canInstallOnResume: true,
          downloadGate: downloadGate.future,
        );
        addTearDown(service.close);

        await tester.pumpWidget(
          MaterialApp(theme: lightTheme, home: const Scaffold()),
        );
        final flow = openDiscoveredAppUpdate(
          tester.element(find.byType(Scaffold)),
          release: release,
          channel: AppChannel.stable,
          updateServiceFactory: () => service,
          isAndroidOverride: true,
          startup: true,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('立即更新'));
        await waitUntil(tester, () => service.isDownloadStarted);
        expect(service.isDownloadStarted, isTrue);
        await tester.pump(const Duration(milliseconds: 50));
        downloadGate.complete();
        await tester.pumpAndSettle();
        await flow;

        expect(service.installCalls, <String>[apkFile.path]);
        expect(hasPendingApkInstallForTest, isTrue);
        expect(isPendingApkInstallObservingForTest, isTrue);

        // Return from Android unknown-sources settings: resumes install once.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitUntil(tester, () => service.isResumeCompleted);
        await tester.pumpAndSettle();

        expect(service.installCalls, <String>[apkFile.path, apkFile.path]);
        expect(hasPendingApkInstallForTest, isFalse);
        expect(isPendingApkInstallObservingForTest, isFalse);
        expect(find.textContaining('已交给系统安装'), findsOneWidget);

        // Subsequent resume must not re-trigger the installer.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();

        expect(service.installCalls, hasLength(2));
      },
    );

    testWidgets(
      'VersionInfo reuses unified pending install observer without double-triggering and handles denied permission cleanly',
      (WidgetTester tester) async {
        final apkFile = File('${root.path}${Platform.pathSeparator}about.apk')
          ..writeAsBytesSync(const <int>[5, 6, 7, 8], flush: true);
        final release = _makeRelease();
        final versionGate = Completer<void>();
        final service = _PendingInstallStubUpdateService(
          release: release,
          apkPath: apkFile.path,
          canInstallOnResume: true,
          downloadGate: versionGate.future,
        );
        addTearDown(service.close);

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: Scaffold(
              body: VersionInfo(
                isAndroidOverride: true,
                updateServiceFactory: () => service,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(VersionInfo));
        await waitUntil(tester, () => find.text('下载更新').evaluate().isNotEmpty);
        expect(find.text('下载更新'), findsOneWidget);
        await tester.tap(find.text('下载更新'));
        await waitUntil(tester, () => service.isDownloadStarted);
        expect(service.isDownloadStarted, isTrue);
        await tester.pump(const Duration(milliseconds: 50));
        versionGate.complete();
        await tester.pumpAndSettle();

        expect(service.installCalls, <String>[apkFile.path]);
        expect(hasPendingApkInstallForTest, isTrue);
        expect(isPendingApkInstallObservingForTest, isTrue);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitUntil(tester, () => service.isResumeCompleted);
        await tester.pumpAndSettle();

        // Triggered exactly once on resume (no duplicate from VersionInfo).
        expect(service.installCalls, <String>[apkFile.path, apkFile.path]);
        expect(hasPendingApkInstallForTest, isFalse);
        expect(isPendingApkInstallObservingForTest, isFalse);

        // Permission still denied on resume gives clear feedback and cleans observer.
        final deniedGate = Completer<void>();
        final deniedService = _PendingInstallStubUpdateService(
          release: release,
          apkPath: apkFile.path,
          canInstallOnResume: false,
          downloadGate: deniedGate.future,
        );
        addTearDown(deniedService.close);

        await tester.pumpWidget(
          MaterialApp(theme: lightTheme, home: const Scaffold()),
        );
        final deniedFlow = openDiscoveredAppUpdate(
          tester.element(find.byType(Scaffold)),
          release: release,
          channel: AppChannel.stable,
          updateServiceFactory: () => deniedService,
          isAndroidOverride: true,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('下载更新'));
        await waitUntil(tester, () => deniedService.isDownloadStarted);
        expect(deniedService.isDownloadStarted, isTrue);
        await tester.pump(const Duration(milliseconds: 50));
        deniedGate.complete();
        await tester.pumpAndSettle();
        await deniedFlow;

        expect(deniedService.installCalls, <String>[apkFile.path]);
        expect(isPendingApkInstallObservingForTest, isTrue);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitUntil(tester, () => deniedService.isResumeCompleted);
        await tester.pumpAndSettle();

        expect(deniedService.installCalls, hasLength(1));
        expect(hasPendingApkInstallForTest, isFalse);
        expect(isPendingApkInstallObservingForTest, isFalse);
        expect(find.textContaining('尚未允许安装未知应用'), findsOneWidget);
      },
    );
  });
}

class _PendingInstallStubUpdateService extends AppUpdateService {
  _PendingInstallStubUpdateService({
    required this.release,
    required this.apkPath,
    required this.canInstallOnResume,
    required this.downloadGate,
  }) : super(appChannel: AppChannel.stable);

  final AppUpdateRelease release;
  final String apkPath;
  final bool canInstallOnResume;
  final Future<void> downloadGate;
  final List<String> installCalls = <String>[];
  bool isDownloadStarted = false;
  bool isResumeCompleted = false;

  @override
  Future<AppChannel> currentChannel() async => AppChannel.stable;

  @override
  Future<AppUpdateCheckResult> checkForUpdate() async =>
      AppUpdateCheckResult(channel: AppChannel.stable, release: release);

  @override
  Future<AppUpdateDownloadResult> downloadOrReuseVerifiedApk(
    AppUpdateRelease release, {
    void Function(int received, int? total)? onProgress,
    void Function()? onReused,
    void Function(AppUpdateDownloadPhase phase)? onPhaseChanged,
    AppUpdateCancelToken? cancelToken,
  }) async {
    isDownloadStarted = true;
    await downloadGate;
    return AppUpdateDownloadResult(path: apkPath, reused: false);
  }

  @override
  Future<bool> canInstallPackages() async {
    if (!canInstallOnResume) {
      isResumeCompleted = true;
    }
    return canInstallOnResume;
  }

  @override
  Future<AppInstallResult> installApk(String path) async {
    installCalls.add(path);
    if (installCalls.length == 1) {
      return AppInstallResult.needsUnknownSourcesPermission;
    }
    isResumeCompleted = true;
    return AppInstallResult.started;
  }
}
