import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show LicenseRegistry, Uint8List;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodCall, SystemChannels, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/diagnostic_log.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/android_version.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_foreground_notice.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/third_party_licenses.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/settings_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart';

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Settings license test is strictly offline');
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready, {
  String reason = 'condition not met',
}) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 5)) {
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail(reason);
}

void _resetLicenses({LicenseAssetLoader? assetLoader}) {
  LicenseRegistry.reset();
  resetBundledThirdPartyLicensesForTest(assetLoader: assetLoader);
}

final Map<String, String> _accountPageProperties = <String, String>{};

void _resetLoginStateForTest({
  Future<LoginUser> Function()? loginUserLoader,
  Future<void> Function()? sessionClearer,
  Future<void> Function(String origin)? webViewCookieCleaner,
  Future<String> Function(String key)? propertyReader,
  Future<void> Function(String key, String value)? propertyWriter,
}) {
  resetLoginStateForTest(
    loginUserLoader: loginUserLoader,
    sessionClearer: sessionClearer,
    webViewCookieCleaner: webViewCookieCleaner,
    propertyReader:
        propertyReader ?? (key) async => _accountPageProperties[key] ?? '',
    propertyWriter:
        propertyWriter ??
        (key, value) async {
          if (value.isEmpty) {
            _accountPageProperties.remove(key);
          } else {
            _accountPageProperties[key] = value;
          }
        },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Directory? tempStorageRoot;
  HttpOverrides? originalOverrides;

  setUpAll(() async {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides();
    tempStorageRoot = await Directory.systemTemp.createTemp(
      'wnacg_settings_licenses_test_',
    );
    await initStorage(root: tempStorageRoot!.path);
    _resetLoginStateForTest();
    await initAndroidVersion();
    await initHost();
    await initContentConvert();
    await initNoReaderAnime();
    await initFullScreenPageNumber();
    await initShowViewedMark();
    await initViewLogClean();
    await initAutoCleanConfig();
    if (Platform.isAndroid || Platform.isIOS) {
      await initAppOrientation();
    }
    if (Platform.isAndroid) {
      await initVolumeController();
      await initDownloadForegroundNotice();
    }
    await initTheme();
  });

  tearDownAll(() async {
    _resetLicenses();
    _resetLoginStateForTest();
    await closeStorage();
    HttpOverrides.global = originalOverrides;
    final root = tempStorageRoot;
    tempStorageRoot = null;
    if (root != null && await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  setUp(() {
    _resetLicenses();
    _accountPageProperties.clear();
    _resetLoginStateForTest();
  });

  group('Bundled third-party license registration', () {
    test(
      'registers lazily without eager asset IO and avoids duplicate entries',
      () async {
        final loadedPaths = <String>[];
        _resetLicenses(
          assetLoader: (String assetPath) {
            loadedPaths.add(assetPath);
            return rootBundle.loadString(assetPath, cache: false);
          },
        );

        expect(areBundledThirdPartyLicensesRegistered, isFalse);
        registerBundledThirdPartyLicenses();
        registerBundledThirdPartyLicenses();
        registerBundledThirdPartyLicenses();

        expect(areBundledThirdPartyLicensesRegistered, isTrue);
        expect(loadedPaths, isEmpty);

        final entries = await LicenseRegistry.licenses.toList();
        expect(loadedPaths, const <String>[
          openCcLicenseAsset,
          jmComicApiLicenseAsset,
          jsoupLicenseAsset,
          slf4jLicenseAsset,
          commonsLangNoticeAsset,
          apacheLicenseAsset,
        ]);
        expect(entries, hasLength(6));

        final byPackage = <String, String>{
          for (final entry in entries)
            for (final package in entry.packages)
              package: entries
                  .where((candidate) => candidate.packages.contains(package))
                  .expand((candidate) => candidate.paragraphs)
                  .map((p) => p.text)
                  .join('\n'),
        };
        expect(byPackage.keys, contains(openCcLicensePackage));
        expect(byPackage.containsKey('wnacg'), isFalse);
        expect(
          byPackage.keys,
          unorderedEquals(<String>[
            openCcLicensePackage,
            'jmcomic-api',
            'jmcomic-core',
            'jmcomic-android-support',
            'jsoup',
            'slf4j-api',
            'slf4j-nop',
            'commons-lang3',
            'okhttp',
            'okhttp-urlconnection',
            'okio',
            'okio-jvm',
            'gson',
            'error_prone_annotations',
            'kotlin-stdlib',
            'kotlin-stdlib-common',
            'kotlin-stdlib-jdk7',
            'kotlin-stdlib-jdk8',
            'annotations',
            'desugar_jdk_libs_nio',
          ]),
        );
        for (final package in <String>[
          'jmcomic-api',
          'jmcomic-core',
          'jmcomic-android-support',
        ]) {
          expect(byPackage[package], contains('Copyright (c) 2025 JUKOMU'));
          expect(byPackage[package], contains('JMComic-Api-Java v1.1.15'));
        }
        expect(byPackage['jsoup'], contains('Jonathan Hedley'));
        for (final package in <String>['slf4j-api', 'slf4j-nop']) {
          expect(byPackage[package], contains('QOS.ch Sarl'));
        }
        final commonsEntries = entries
            .where((entry) => entry.packages.contains('commons-lang3'))
            .toList();
        expect(commonsEntries, hasLength(2));
        expect(commonsEntries.first.packages, <String>['commons-lang3']);
        final noticeText = commonsEntries.first.paragraphs
            .map((p) => p.text)
            .join('\n');
        expect(noticeText, contains('Apache Commons Lang NOTICE'));
        expect(noticeText, contains('Copyright 2001-2025'));
        expect(noticeText, isNot(contains('TERMS AND CONDITIONS')));
        for (final package in entries.last.packages) {
          expect(byPackage[package], contains('Version 2.0, January 2004'));
          expect(byPackage[package], contains('END OF TERMS AND CONDITIONS'));
        }

        final openCcText = byPackage[openCcLicensePackage]!;
        expect(openCcText, contains('OpenCC (Open Chinese Convert)'));
        expect(openCcText, contains('ver.1.1.9'));
        expect(openCcText, contains('https://github.com/BYVoid/OpenCC'));
        expect(openCcText, contains('Apache License'));
        expect(openCcText, contains('Version 2.0'));
      },
    );

    test('one unreadable asset does not block the remaining notices', () async {
      _resetLicenses(
        assetLoader: (String assetPath) async {
          if (assetPath == openCcLicenseAsset) {
            throw StateError('simulated missing asset');
          }
          return rootBundle.loadString(assetPath, cache: false);
        },
      );

      registerBundledThirdPartyLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      expect(entries, hasLength(5));
      expect(entries.first.packages, const <String>[
        'jmcomic-api',
        'jmcomic-core',
        'jmcomic-android-support',
      ]);
      expect(
        entries.expand((entry) => entry.packages),
        isNot(contains(openCcLicensePackage)),
      );
      expect(entries.last.packages, contains('desugar_jdk_libs_nio'));
      expect(
        entries.last.paragraphs.map((p) => p.text).join('\n'),
        contains('END OF TERMS AND CONDITIONS'),
      );
    });
  });

  group('SettingsScreen license viewer and locked logout dialog', () {
    testWidgets(
      'mounts without eager license IO, opens standard LicensePage offline, and avoids duplicates on reopen',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final loadedPaths = <String>[];
        _resetLicenses(
          assetLoader: (String assetPath) {
            loadedPaths.add(assetPath);
            return rootBundle.loadString(assetPath, cache: false);
          },
        );

        await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
        await tester.pumpAndSettle();

        expect(areBundledThirdPartyLicensesRegistered, isFalse);
        expect(loadedPaths, isEmpty);

        await tester.tap(find.byKey(settingsCategoryAboutKey));
        await tester.pumpAndSettle();

        final licenseTile = find.byKey(settingsThirdPartyLicensesKey);
        expect(licenseTile, findsOneWidget);

        expect(find.text('第三方许可'), findsOneWidget);
        expect(find.text('查看随应用附带的第三方组件许可与声明'), findsOneWidget);
        expect(loadedPaths, isEmpty);

        await tester.tap(licenseTile);
        await _waitFor(
          tester,
          () =>
              find.byType(LicensePage).evaluate().isNotEmpty &&
              find.text(openCcLicensePackage).evaluate().isNotEmpty,
          reason: 'LicensePage should load bundled OpenCC notices',
        );
        await tester.pumpAndSettle();

        expect(find.text('wnacg'), findsOneWidget);
        expect(find.text(currentVersion()), findsOneWidget);
        expect(find.text('本页仅展示第三方组件许可与声明，不构成本应用整体授权。'), findsOneWidget);

        final openCcTile = find.ancestor(
          of: find.text(openCcLicensePackage),
          matching: find.byType(ListTile),
        );
        expect(
          find.descendant(of: openCcTile, matching: find.text('1 license.')),
          findsOneWidget,
        );

        await tester.tap(find.text(openCcLicensePackage));
        await _waitFor(
          tester,
          () => find
              .textContaining('https://github.com/BYVoid/OpenCC')
              .evaluate()
              .isNotEmpty,
          reason: 'OpenCC license detail text should render offline',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Apache License'), findsWidgets);

        // Return all the way to SettingsScreen and reopen to verify no duplicate registration.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text(openCcLicensePackage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(settingsThirdPartyLicensesKey), findsOneWidget);

        await tester.tap(find.byKey(settingsThirdPartyLicensesKey));
        await _waitFor(
          tester,
          () =>
              find.byType(LicensePage).evaluate().isNotEmpty &&
              find.text(openCcLicensePackage).evaluate().isNotEmpty,
          reason: 'Reopening LicensePage should load bundled notices again',
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: openCcTile, matching: find.text('1 license.')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'account menu opens My Homepage only for the still-valid session',
      (WidgetTester tester) async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {},
        );
        await reloadLogin();
        expect(loginState, LoginState.success);

        var openCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LoginStateSetting(
                accountPageOpener: (_) async {
                  openCalls++;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('我的主页'), findsOneWidget);

        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('我的主页'));
        await tester.pumpAndSettle();
        expect(openCalls, 1);

        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await reloadLogin();
        await tester.pump();
        await tester.tap(find.text('我的主页'));
        await tester.pumpAndSettle();
        expect(openCalls, 1);
      },
    );

    testWidgets(
      'logout confirmation stays bound to captured origin and session version',
      (WidgetTester tester) async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        var clearCalls = 0;
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {
            clearCalls++;
          },
        );
        await reloadLogin();
        expect(loginState, LoginState.success);

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: LoginStateSetting())),
        );
        await tester.pumpAndSettle();

        // 1. Origin changes while dialog is open -> confirm logout does nothing.
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('账号会话'), findsOneWidget);

        host = 'https://www.wnacg.site';
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(clearCalls, 0);
        expect(loginState, LoginState.success);

        // 2. Session version changes while dialog is open -> confirm logout does nothing.
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('账号会话'), findsOneWidget);

        await reloadLogin();
        await tester.pump();
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(clearCalls, 0);
        expect(loginState, LoginState.success);

        // 3. Unchanged origin and session version -> confirm logout clears once.
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(find.byKey(logoutConfirmDialogKey), findsOneWidget);
        await tester.tap(find.byKey(logoutConfirmSubmitKey));
        await tester.pumpAndSettle();
        expect(clearCalls, 1);
        expect(loginState, LoginState.noLogin);
      },
    );

    test(
      'successful logout clears only the captured origin WebView cookies',
      () async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        final clearedOrigins = <String>[];
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {},
          webViewCookieCleaner: (origin) async => clearedOrigins.add(origin),
        );

        await reloadLogin();
        expect(clearedOrigins, isEmpty);
        await logout();

        expect(clearedOrigins, <String>['https://www.wnacg.buzz']);
        expect(loginState, LoginState.noLogin);
      },
    );

    test(
      'stale logout does not clean WebView cookies after a mirror switch',
      () async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        final clearCompleter = Completer<void>();
        final clearedOrigins = <String>[];
        var currentUser = const LoginUser(nicename: 'ReaderA');
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => currentUser,
          sessionClearer: () => clearCompleter.future,
          webViewCookieCleaner: (origin) async => clearedOrigins.add(origin),
        );
        await reloadLogin();

        final logoutFuture = logout();
        currentUser = const LoginUser(nicename: 'ReaderB');
        host = 'https://www.wnacg.site';
        hostEvent.value++;
        await activeLoginCheckFuture;
        clearCompleter.complete();
        await logoutFuture;

        expect(clearedOrigins, isEmpty);
        expect(loginState, LoginState.success);
        expect(loginUserInfo?.nicename, 'ReaderB');
      },
    );

    testWidgets(
      'aborted relogin blocks the saved session account page until success',
      (WidgetTester tester) async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        var allowRelogin = false;
        var loginAttempts = 0;
        var accountPageOpens = 0;
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {},
        );
        await reloadLogin();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LoginStateSetting(
                accountPageOpener: (_) async => accountPageOpens++,
                loginOpener: (_, _) async {
                  loginAttempts++;
                  return allowRelogin;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();
        expect(loginAttempts, 1);
        expect(loginState, LoginState.success);
        expect(loginUserInfo?.nicename, 'ReaderA');

        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsNothing);
        expect(find.text('重新登录'), findsOneWidget);
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
        await tester.pumpAndSettle();
        expect(accountPageOpens, 0);

        // A guard on mirror A must not affect mirror B or be cleared by B's
        // explicit logout. Reset in-memory login state to model a process restart.
        host = 'https://www.wnacg.site';
        await reloadLogin();
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsOneWidget);
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(find.byKey(logoutConfirmDialogKey), findsOneWidget);
        await tester.tap(find.byKey(logoutConfirmSubmitKey));
        await tester.pumpAndSettle();
        expect(loginState, LoginState.noLogin);

        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {},
        );
        await reloadLogin();
        await tester.pumpAndSettle();
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsNothing);
        expect(find.text('重新登录'), findsOneWidget);
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
        await tester.pumpAndSettle();

        allowRelogin = true;
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsOneWidget);
      },
    );

    for (final covered in <bool>[false, true]) {
      final mode = covered ? 'covered' : 'normal';
      testWidgets(
        '$mode successful save verifies once and restores the account menu',
        (WidgetTester tester) async {
          final previousHost = host;
          addTearDown(() => host = previousHost);
          final saveCompleter = Completer<void>();
          const guardKey = 'blocked_account_page_https%3A%2F%2Fwww.wnacg.buzz';
          var reloadCalls = 0;
          var saveCalls = 0;
          var accountPageOpens = 0;
          host = 'https://www.wnacg.buzz';
          _resetLoginStateForTest(
            loginUserLoader: () async {
              reloadCalls++;
              return const LoginUser(nicename: 'ReaderA');
            },
            sessionClearer: () async {},
          );
          await reloadLogin();
          expect(reloadCalls, 1);
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: LoginStateSetting(
                  accountPageOpener: (_) async => accountPageOpens++,
                  siteLoginScreenBuilderForTest: (path, onCoveredSave) =>
                      SiteLoginScreen(
                        path: path,
                        operatingSystemOverride: 'android',
                        readOriginCookiesForTest: (_) async => 'sid=valid',
                        saveCookiesForTest: (cookies) {
                          expect(cookies, 'sid=valid');
                          expect(_accountPageProperties[guardKey], '1');
                          saveCalls++;
                          return saveCompleter.future;
                        },
                        onCoveredSave: onCoveredSave,
                        webViewBuilderForTest: (_, bridge) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            bridge.markWebViewReady();
                          });
                          return const SizedBox.shrink();
                        },
                      ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(LoginStateSetting));
          await tester.pumpAndSettle();
          await tester.tap(find.text('重新登录'));
          await tester.pumpAndSettle();
          expect(_accountPageProperties.values, contains('1'));
          expect(_accountPageProperties[guardKey], '1');
          expect(find.byType(SiteLoginScreen), findsOneWidget);

          await tester.tap(
            find.byKey(const ValueKey('site_login_complete_button')),
          );
          await tester.pump();
          expect(saveCompleter.isCompleted, isFalse);
          expect(saveCalls, 1);
          expect(reloadCalls, 1);
          if (covered) {
            unawaited(
              Navigator.of(
                tester.element(find.byType(SiteLoginScreen)),
              ).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('save cover')),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }
          saveCompleter.complete();
          await tester.pumpAndSettle();

          expect(loginState, LoginState.success);
          expect(loginUserInfo?.nicename, 'ReaderA');
          expect(reloadCalls, 2);
          expect(_accountPageProperties.containsKey(guardKey), isFalse);
          if (covered) {
            expect(find.text('save cover'), findsOneWidget);
            Navigator.of(tester.element(find.text('save cover'))).pop();
            await tester.pumpAndSettle();
            expect(find.byType(SiteLoginScreen), findsOneWidget);
            Navigator.of(tester.element(find.byType(SiteLoginScreen))).pop();
            await tester.pumpAndSettle();
          }
          expect(find.byType(SiteLoginScreen), findsNothing);

          await tester.tap(find.byType(LoginStateSetting));
          await tester.pumpAndSettle();
          expect(find.text('账号会话'), findsOneWidget);
          expect(find.text('我的主页'), findsOneWidget);
          await tester.tap(find.text('我的主页'));
          await tester.pumpAndSettle();
          expect(accountPageOpens, 1);
          expect(saveCalls, 1);
          // Returning from the covered login and reopening the menu must not
          // trigger a second verification after the successful save.
          expect(reloadCalls, 2);
          expect(_accountPageProperties.containsKey(guardKey), isFalse);
        },
      );
    }

    testWidgets('late logout cannot clear a newer same-origin re-login guard', (
      WidgetTester tester,
    ) async {
      final previousHost = host;
      addTearDown(() => host = previousHost);
      final clearCompleter = Completer<void>();
      host = 'https://www.wnacg.buzz';
      _resetLoginStateForTest(
        loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
        sessionClearer: () => clearCompleter.future,
      );
      await reloadLogin();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoginStateSetting(loginOpener: (_, _) async => false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final logoutFuture = logout();
      await tester.tap(find.byType(LoginStateSetting));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新登录'));
      await tester.pumpAndSettle();
      expect(
        _accountPageProperties['blocked_account_page_https%3A%2F%2Fwww.wnacg.buzz'],
        '1',
      );

      await reloadLogin();
      clearCompleter.complete();
      await logoutFuture;

      // The stale logout must not clear the guard written by the newer
      // same-origin re-login attempt.
      expect(
        _accountPageProperties['blocked_account_page_https%3A%2F%2Fwww.wnacg.buzz'],
        '1',
      );
      expect(loginState, LoginState.success);
    });

    testWidgets('stale guard write does not open shared login WebView', (
      WidgetTester tester,
    ) async {
      final previousHost = host;
      addTearDown(() => host = previousHost);
      final guardWrite = Completer<void>();
      var openerCalls = 0;
      var writerStarted = false;
      host = 'https://www.wnacg.buzz';
      _resetLoginStateForTest(
        loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
        sessionClearer: () async {},
        propertyWriter: (_, value) async {
          if (value == '1') {
            writerStarted = true;
            await guardWrite.future;
          }
        },
      );
      await reloadLogin();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoginStateSetting(
              loginOpener: (_, _) async {
                openerCalls++;
                return false;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LoginStateSetting));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新登录'));
      await tester.pump();
      expect(writerStarted, isTrue);

      host = 'https://www.wnacg.site';
      await reloadLogin();
      guardWrite.complete();
      await tester.pumpAndSettle();

      expect(openerCalls, 0);
      expect(loginState, LoginState.success);
      expect(loginUserInfo?.nicename, 'ReaderA');
    });

    testWidgets('account menu is not shown after guard read becomes stale', (
      WidgetTester tester,
    ) async {
      final previousHost = host;
      addTearDown(() => host = previousHost);
      final guardRead = Completer<String>();
      var readStarted = false;
      host = 'https://www.wnacg.buzz';
      _resetLoginStateForTest(
        loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
        sessionClearer: () async {},
        propertyReader: (_) {
          readStarted = true;
          return guardRead.future;
        },
      );
      await reloadLogin();
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: LoginStateSetting())),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(LoginStateSetting));
      await tester.pump();
      expect(readStarted, isTrue);

      host = 'https://www.wnacg.site';
      await reloadLogin();
      guardRead.complete('');
      await tester.pumpAndSettle();

      expect(find.text('账号会话'), findsNothing);
      expect(loginState, LoginState.success);
    });

    testWidgets(
      'failed guard clear after successful relogin stays fail-closed',
      (WidgetTester tester) async {
        final previousHost = host;
        addTearDown(() => host = previousHost);
        var allowRelogin = false;
        var openerCalls = 0;
        host = 'https://www.wnacg.buzz';
        _resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async {},
          propertyWriter: (_, value) async {
            if (value.isEmpty)
              throw StateError('simulated guard clear failure');
            _accountPageProperties['guard'] = value;
          },
        );
        await reloadLogin();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LoginStateSetting(
                accountPageOpener: (_) async => openerCalls++,
                loginOpener: (_, _) async {
                  openerCalls++;
                  return allowRelogin;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();
        allowRelogin = true;
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();

        expect(openerCalls, 2);
        expect(loginState, LoginState.success);
        await tester.tap(find.byType(LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsNothing);
        expect(find.text('重新登录'), findsOneWidget);
      },
    );

    testWidgets(
      'About diagnostic log sheet disables actions when empty and supports save, copy, and clear',
      (WidgetTester tester) async {
        diagnosticLog.resetForTest();
        await tester.runAsync(() => diagnosticLog.attachStorage());
        addTearDown(() {
          resetDiagnosticLogFileSaverForTest();
          diagnosticLog.resetForTest();
        });

        String? copiedClipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (
              MethodCall call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<Object?, Object?>;
                copiedClipboardText = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        String? savedFileName;
        String? savedContent;
        configureDiagnosticLogFileSaverForTest(({
          required String fileName,
          required Uint8List bytes,
          required String dialogTitle,
        }) async {
          savedFileName = fileName;
          savedContent = utf8.decode(bytes);
          return '/tmp/$fileName';
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: SettingsCategoryScreen(category: SettingsCategory.about),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(settingsDiagnosticLogKey), findsOneWidget);
        await tester.tap(find.byKey(settingsDiagnosticLogKey));
        await tester.pumpAndSettle();

        expect(find.byKey(settingsDiagnosticLogSheetKey), findsOneWidget);
        expect(find.text('暂无本地诊断日志'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(find.byKey(settingsDiagnosticLogSaveKey))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(find.byKey(settingsDiagnosticLogCopyKey))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.byKey(settingsDiagnosticLogClearKey))
              .onPressed,
          isNull,
        );

        // Close sheet, record an error, reopen sheet, and test Save/Copy/Clear.
        Navigator.of(
          tester.element(find.byKey(settingsDiagnosticLogSheetKey)),
        ).pop();
        await tester.pumpAndSettle();

        await tester.runAsync(() async {
          diagnosticLog.recordError(
            StateError('network failure cookie=secret_cookie'),
            StackTrace.current,
            source: 'flutter',
          );
          await diagnosticLog.flush();
        });

        await tester.tap(find.byKey(settingsDiagnosticLogKey));
        await tester.pumpAndSettle();
        expect(find.text('已记录 1 条本地诊断日志'), findsOneWidget);

        await tester.tap(find.byKey(settingsDiagnosticLogSaveKey));
        await tester.pumpAndSettle();
        expect(savedFileName, startsWith('wnacg-diagnostic-'));
        expect(savedFileName, endsWith('.txt'));
        expect(savedContent, contains('network failure'));
        expect(savedContent, isNot(contains('secret_cookie')));
        expect(find.text('诊断日志已保存。'), findsOneWidget);

        await tester.tap(find.byKey(settingsDiagnosticLogCopyKey));
        await tester.pumpAndSettle();
        expect(copiedClipboardText, contains('network failure'));
        expect(copiedClipboardText, isNot(contains('secret_cookie')));
        expect(find.text('已复制脱敏诊断日志到剪贴板。'), findsOneWidget);

        await tester.tap(find.byKey(settingsDiagnosticLogClearKey));
        await _waitFor(
          tester,
          () => find.text('已清理本地诊断日志。').evaluate().isNotEmpty,
          reason:
              'Clearing diagnostic log should finish and update status text',
        );
        await tester.pumpAndSettle();
        expect(diagnosticLog.entryCount, 0);
        expect(find.text('暂无本地诊断日志'), findsOneWidget);
        expect(find.text('已清理本地诊断日志。'), findsOneWidget);
      },
    );
  });
}
