import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';

Future<String> _syntheticDictLoader(String assetPath) async {
  switch (assetPath) {
    case s2tPhrasesAsset:
      return '简体中文\t簡體中文\n';
    case s2tCharactersAsset:
      return '体\t體\n简\t簡\n';
    case t2sPhrasesAsset:
      return '簡體中文\t简体中文\n';
    case t2sCharactersAsset:
      return '體\t体\n簡\t简\n';
    default:
      throw StateError('Unexpected dictionary asset: $assetPath');
  }
}

http.Response _syntheticReaderPagesResponse({
  required int aid,
  required List<String> urls,
}) {
  final captions = List<String>.generate(
    urls.length,
    (index) => '${(index + 1).toString().padLeft(3, '0')}.png',
  );
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': captions,
    'page_url': urls,
  });
  final html =
      '''
<!doctype html>
<html>
<body>
<script>
mReader.initData($payload);
</script>
</body>
</html>
''';
  return http.Response.bytes(
    utf8.encode(html),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(WidgetTester tester, String prefix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_q6_$prefix'),
    );
    tempDirs.add(dir!);
    return dir;
  }

  Future<void> flushSqliteAndMicrotasks(
    WidgetTester tester, {
    int rounds = 1,
  }) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump();
      await tester.runAsync(() => db.rawQuery('SELECT 1'));
      await tester.pump();
    }
  }

  Future<void> pumpUntilWithSqliteBarrier(
    WidgetTester tester,
    bool Function() condition, {
    int maxRounds = 10,
  }) async {
    for (var round = 0; round < maxRounds && !condition(); round++) {
      await tester.pump();
      if (condition()) {
        return;
      }
      await tester.runAsync(() => db.rawQuery('SELECT 1'));
      await tester.pump();
    }
  }

  Future<void> waitForPropertyValue(
    WidgetTester tester,
    String key,
    String expected, {
    int maxRounds = 10,
  }) async {
    String? current;
    for (var round = 0; round < maxRounds; round++) {
      await flushSqliteAndMicrotasks(tester);
      current = await tester.runAsync(() => readProperty(key));
      if (current == expected) {
        await tester.pump();
        return;
      }
    }
    fail(
      'Property "$key" did not become "$expected" after $maxRounds SQLite '
      'flush rounds (last value: "$current").',
    );
  }

  tearDown(() async {
    resetContentConvertForTest();
    login_state.resetLoginStateForTest();
    site.setSiteHttpClient(null);
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('U02: content_convert load vs persistence failure isolation', () {
    Finder convertSettingTile() =>
        find.descendant(of: find.byType(ListTile), matching: find.text('繁简转换'));

    Finder convertDialogOption(String label) => find.descendant(
      of: find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListTile),
      ),
      matching: find.text(label),
    );

    Finder convertSettingSubtitle(String label) =>
        find.descendant(of: find.byType(ListTile), matching: find.text(label));

    testWidgets(
      'save failure preserves active mode, shows save error toast, and keeps direction selectable',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'u02_');
        await tester.runAsync(() => initStorage(root: root.path));
        resetContentConvertForTest(assetLoader: _syntheticDictLoader);

        final initialOk = await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.s2t),
        );
        expect(initialOk, isTrue);
        expect(currentContentConvertMode, ContentConvertMode.s2t);
        expect(ccConvert('简体中文'), '簡體中文');

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: contentConvertSetting())),
        );
        expect(convertSettingSubtitle('简转繁'), findsOneWidget);

        // Close storage so dictionary load succeeds while saveProperty throws.
        await tester.runAsync(closeStorage);

        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        expect(convertDialogOption('繁转简'), findsOneWidget);

        await tester.tap(convertDialogOption('繁转简'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text(contentConvertSaveFailedMessage), findsOneWidget);
        expect(find.text(contentConvertLoadFailedMessage), findsNothing);
        expect(currentContentConvertMode, ContentConvertMode.s2t);
        expect(contentConvertLoadError, isNull);
        expect(ccConvert('简体中文'), '簡體中文');

        // Flush defaultToast timer before continuing.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        // Re-opening picker still offers 繁转简, and retry succeeds once storage returns.
        await tester.runAsync(() => initStorage(root: root.path));
        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        expect(convertDialogOption('繁转简'), findsOneWidget);

        await tester.tap(convertDialogOption('繁转简'));
        await tester.pump();
        await waitForPropertyValue(tester, contentConvertPropertyKey, 't2s');
        await tester.pumpAndSettle();

        expect(currentContentConvertMode, ContentConvertMode.t2s);
        expect(contentConvertLoadError, isNull);
        expect(convertSettingSubtitle('繁转简'), findsOneWidget);
        expect(ccConvert('簡體中文'), '简体中文');
      },
    );

    test(
      'switching back to off preserves active mode when persistence fails',
      () async {
        final root = await Directory.systemTemp.createTemp('wnacg_q6_u02_off_');
        tempDirs.add(root);
        await initStorage(root: root.path);
        resetContentConvertForTest(assetLoader: _syntheticDictLoader);

        expect(await setContentConvertMode(ContentConvertMode.s2t), isTrue);
        expect(ccConvert('简体中文'), '簡體中文');

        await closeStorage();

        expect(await setContentConvertMode(ContentConvertMode.off), isFalse);
        expect(currentContentConvertMode, ContentConvertMode.s2t);
        expect(contentConvertLoadError, isNull);
        expect(ccConvert('简体中文'), '簡體中文');
      },
    );

    testWidgets(
      'superseded conversion request does not emit stale or duplicate failure toast',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'u02_stale_');
        await tester.runAsync(() => initStorage(root: root.path));

        Completer<void>? s2tGate;
        Future<String> controlledLoader(String assetPath) async {
          if (assetPath == s2tPhrasesAsset || assetPath == s2tCharactersAsset) {
            final gate = s2tGate;
            if (gate != null) {
              await gate.future;
            }
          }
          return _syntheticDictLoader(assetPath);
        }

        resetContentConvertForTest(assetLoader: controlledLoader);

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: contentConvertSetting())),
        );

        // Prime a prior failure, then flush its toast.
        await tester.runAsync(closeStorage);
        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        await tester.tap(convertDialogOption('繁转简'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(contentConvertSaveFailedMessage), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        // Re-open storage; start a slow s2t switch, then supersede it with t2s.
        await tester.runAsync(() => initStorage(root: root.path));
        final firstGate = Completer<void>();
        s2tGate = firstGate;

        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        await tester.tap(convertDialogOption('简转繁'));
        await tester.pumpAndSettle();

        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        await tester.tap(convertDialogOption('繁转简'));
        await tester.pump();
        await waitForPropertyValue(tester, contentConvertPropertyKey, 't2s');
        await tester.pumpAndSettle();
        expect(currentContentConvertMode, ContentConvertMode.t2s);
        expect(convertSettingSubtitle('繁转简'), findsOneWidget);

        // Stale s2t completes after being superseded: must not show any toast.
        firstGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(contentConvertSaveFailedMessage), findsNothing);
        expect(find.text(contentConvertLoadFailedMessage), findsNothing);
        expect(currentContentConvertMode, ContentConvertMode.t2s);

        // Start another slow s2t switch, supersede it with a failing t2s save,
        // flush that single toast, then fail the stale s2t load: must not pop
        // a second toast or disable s2t.
        final secondGate = Completer<void>();
        s2tGate = secondGate;
        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        await tester.tap(convertDialogOption('简转繁'));
        await tester.pumpAndSettle();

        await tester.runAsync(closeStorage);
        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        await tester.tap(convertDialogOption('繁转简'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(contentConvertSaveFailedMessage), findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        secondGate.completeError(StateError('stale s2t load error'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text(contentConvertSaveFailedMessage), findsNothing);
        expect(find.text(contentConvertLoadFailedMessage), findsNothing);
        expect(currentContentConvertMode, ContentConvertMode.t2s);
        expect(convertSettingSubtitle('繁转简'), findsOneWidget);

        await tester.tap(convertSettingTile());
        await tester.pumpAndSettle();
        expect(convertDialogOption('简转繁'), findsOneWidget);
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
        await tester.pumpAndSettle();
      },
    );
  });

  group('U04: stale logout completion across mirror switch', () {
    test(
      'delayed logout from mirror A does not overwrite mirror B login state',
      () async {
        final clearMirrorACompleter = Completer<void>();
        var currentUser = const LoginUser(nicename: 'UserA');
        var clearCalls = 0;

        login_state.resetLoginStateForTest(
          loginUserLoader: () async => currentUser,
          sessionClearer: () {
            clearCalls++;
            return clearMirrorACompleter.future;
          },
        );
        host_config.host = _mirrorA;

        await login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'UserA');

        // Start mirror A logout, paused while clearing local session.
        final logoutFuture = login_state.logout();
        expect(clearCalls, 1);

        // Switch to mirror B and complete B's verification while A is still clearing.
        currentUser = const LoginUser(nicename: 'UserB');
        host_config.host = _mirrorB;
        host_config.hostEvent.value++;
        await login_state.activeLoginCheckFuture;

        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'UserB');

        var broadcastsAfterB = 0;
        void listener() => broadcastsAfterB++;
        login_state.loginEvent.addListener(listener);
        addTearDown(() => login_state.loginEvent.removeListener(listener));

        // Finish mirror A cleanup; mirror B state must remain untouched.
        clearMirrorACompleter.complete();
        await logoutFuture;

        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'UserB');
        expect(broadcastsAfterB, 0);
      },
    );

    test(
      'uncontested logout transitions to noLogin and broadcasts once',
      () async {
        login_state.resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'UserA'),
          sessionClearer: () async {},
        );
        host_config.host = _mirrorA;

        await login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.success);

        var broadcasts = 0;
        void listener() => broadcasts++;
        login_state.loginEvent.addListener(listener);
        addTearDown(() => login_state.loginEvent.removeListener(listener));

        await login_state.logout();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(login_state.loginUserInfo, isNull);
        expect(broadcasts, 1);
      },
    );
  });

  group('U05: SiteLoginScreen save-in-flight dialog & route guards', () {
    testWidgets(
      'disables security dialog during save and pops true once on completion',
      (WidgetTester tester) async {
        SiteLoginWebViewTestBridge? bridge;
        final saveCompleter = Completer<void>();
        bool? routeResult;
        var reloadCalls = 0;

        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            reloadCalls++;
            return const LoginUser(nicename: 'AuthedUser');
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    final ok = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => SiteLoginScreen(
                          operatingSystemOverride: 'android',
                          hostOverride: _mirrorA,
                          clearOriginCookiesForTest: (_) async {},
                          readOriginCookiesForTest: (_) async => 'sid=valid_1',
                          saveCookiesForTest: (_) => saveCompleter.future,
                          webViewBuilderForTest: (_, b) {
                            bridge = b;
                            return const ColoredBox(color: Colors.white);
                          },
                        ),
                      ),
                    );
                    routeResult = ok;
                    if (ok == true) {
                      await login_state.reloadLogin();
                    }
                  },
                  child: const Text('打开登录页'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开登录页'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();
        expect(find.text('验证中…'), findsOneWidget);

        // Security info button must be disabled while saving.
        final securityButton = tester.widget<IconButton>(
          find.byKey(const ValueKey('site_login_security_button')),
        );
        expect(securityButton.onPressed, isNull);
        await tester.tap(
          find.byKey(const ValueKey('site_login_security_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('site_login_security_dialog')),
          findsNothing,
        );

        // Complete save -> pops login route once with true and refreshes login once.
        saveCompleter.complete();
        await tester.pumpAndSettle();

        expect(routeResult, isTrue);
        expect(find.text('打开登录页'), findsOneWidget);
        expect(find.byType(SiteLoginScreen), findsNothing);
        expect(reloadCalls, 1);
      },
    );

    testWidgets(
      'delayed save completing during back transition syncs login state without popping underlying route',
      (WidgetTester tester) async {
        SiteLoginWebViewTestBridge? bridge;
        final saveCompleter = Completer<void>();
        bool? routeResult;
        var reloadCalls = 0;

        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            reloadCalls++;
            return const LoginUser(nicename: 'BackCommittedUser');
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (rootContext) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.of(rootContext).push<void>(
                      MaterialPageRoute(
                        builder: (settingsContext) => Scaffold(
                          body: Column(
                            children: [
                              const Text('设置页占位'),
                              ElevatedButton(
                                onPressed: () async {
                                  routeResult =
                                      await Navigator.of(
                                        settingsContext,
                                      ).push<bool>(
                                        MaterialPageRoute(
                                          builder: (_) => SiteLoginScreen(
                                            operatingSystemOverride: 'android',
                                            hostOverride: _mirrorA,
                                            clearOriginCookiesForTest:
                                                (_) async {},
                                            readOriginCookiesForTest:
                                                (_) async => 'sid=valid_2',
                                            saveCookiesForTest: (_) =>
                                                saveCompleter.future,
                                            webViewBuilderForTest: (_, b) {
                                              bridge = b;
                                              return const ColoredBox(
                                                color: Colors.white,
                                              );
                                            },
                                          ),
                                        ),
                                      );
                                },
                                child: const Text('去登录'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('根页面'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('根页面'));
        await tester.pumpAndSettle();
        expect(find.text('设置页占位'), findsOneWidget);

        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();
        expect(find.text('验证中…'), findsOneWidget);

        // User initiates back navigation; SiteLoginScreen is still mounted mid-transition.
        final loginElement = tester.element(find.byType(SiteLoginScreen));
        Navigator.of(loginElement).pop();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(SiteLoginScreen), findsOneWidget);

        // Late save completes during the exit animation; must not pop 设置页占位
        // and must sync login state once without surfacing credentials.
        saveCompleter.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(routeResult, isNull);
        expect(find.byType(SiteLoginScreen), findsNothing);
        expect(find.text('设置页占位'), findsOneWidget);
        expect(find.text('根页面'), findsNothing);
        expect(find.textContaining('valid_2'), findsNothing);
        expect(reloadCalls, 1);
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'BackCommittedUser');
      },
    );

    testWidgets(
      'delayed save completing after login screen dispose still syncs login state once',
      (WidgetTester tester) async {
        SiteLoginWebViewTestBridge? bridge;
        final saveCompleter = Completer<void>();
        var reloadCalls = 0;

        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            reloadCalls++;
            return const LoginUser(nicename: 'DisposedCommittedUser');
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('设置页占位'),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push<bool>(
                          MaterialPageRoute(
                            builder: (_) => SiteLoginScreen(
                              operatingSystemOverride: 'android',
                              hostOverride: _mirrorA,
                              clearOriginCookiesForTest: (_) async {},
                              readOriginCookiesForTest: (_) async =>
                                  'sid=valid_disposed',
                              saveCookiesForTest: (_) => saveCompleter.future,
                              webViewBuilderForTest: (_, b) {
                                bridge = b;
                                return const ColoredBox(color: Colors.white);
                              },
                            ),
                          ),
                        );
                      },
                      child: const Text('去登录'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();

        // Back out completely so SiteLoginScreen is disposed before save finishes.
        Navigator.of(tester.element(find.byType(SiteLoginScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(SiteLoginScreen), findsNothing);
        expect(reloadCalls, 0);

        saveCompleter.complete();
        await tester.pump();
        await login_state.activeLoginCheckFuture;
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('设置页占位'), findsOneWidget);
        expect(find.textContaining('valid_disposed'), findsNothing);
        expect(reloadCalls, 1);
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'DisposedCommittedUser');
      },
    );

    testWidgets(
      'delayed save completing while another dialog is on top keeps dialog, syncs state, and shows saved status',
      (WidgetTester tester) async {
        SiteLoginWebViewTestBridge? bridge;
        final saveCompleter = Completer<void>();
        var reloadCalls = 0;

        login_state.resetLoginStateForTest(
          loginUserLoader: () async {
            reloadCalls++;
            return const LoginUser(nicename: 'OverlayCommittedUser');
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => SiteLoginScreen(
                          operatingSystemOverride: 'android',
                          hostOverride: _mirrorA,
                          clearOriginCookiesForTest: (_) async {},
                          readOriginCookiesForTest: (_) async => 'sid=valid_3',
                          saveCookiesForTest: (_) => saveCompleter.future,
                          webViewBuilderForTest: (_, b) {
                            bridge = b;
                            return const ColoredBox(color: Colors.white);
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('打开登录'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开登录'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();
        expect(find.text('验证中…'), findsOneWidget);

        // Simulate a dialog appearing above SiteLoginScreen before save resolves.
        final loginContext = tester.element(find.byType(SiteLoginScreen));
        unawaited(
          showDialog<void>(
            context: loginContext,
            builder: (_) => const AlertDialog(title: Text('上层提示弹窗')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('上层提示弹窗'), findsOneWidget);

        saveCompleter.complete();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('上层提示弹窗'), findsOneWidget);
        expect(find.byType(SiteLoginScreen), findsOneWidget);
        expect(reloadCalls, 1);
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'OverlayCommittedUser');

        // Dismiss the overlaid dialog and confirm saved status & disabled resubmit.
        Navigator.of(tester.element(find.text('上层提示弹窗'))).pop();
        await tester.pumpAndSettle();
        expect(find.text('当前分流登录态已保存，可直接返回'), findsOneWidget);
        expect(find.textContaining('valid_3'), findsNothing);
        final finishButton = tester.widget<TextButton>(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        expect(finishButton.onPressed, isNull);
      },
    );
  });

  group('R06: QuickResumeLoadingScreen late result during back animation', () {
    testWidgets(
      'does not pushReplacement or write view_log when resolution finishes while popping',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'r06_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await db.insert('view_log', <String, Object?>{
            'comic_id': 61001,
            'title': '续读返回竞态测试本',
            'cover': 'https://img.example.test/cover.png',
            'favourite_id': 0,
            'last_page': 2,
            'viewed_at': 1000,
          });
        });

        host_config.host = _mirrorA;
        final pageRequestStarted = Completer<void>();
        final pageResponseGate = Completer<void>();
        var pageRequestCount = 0;

        site.setSiteHttpClient(
          MockClient((request) async {
            pageRequestCount++;
            if (!pageRequestStarted.isCompleted) {
              pageRequestStarted.complete();
            }
            await pageResponseGate.future;
            return _syntheticReaderPagesResponse(
              aid: 61001,
              urls: const <String>[
                'https://img.example.test/1.png',
                'https://img.example.test/2.png',
                'https://img.example.test/3.png',
              ],
            );
          }),
        );

        const snapshot = QuickResumeSnapshot(
          history: QuickResumeHistoryEntry(
            comicId: 61001,
            title: '续读返回竞态测试本',
            cover: 'https://img.example.test/cover.png',
            favouriteId: 0,
            lastPage: 2,
            viewedAt: 1000,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('首页占位'),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const QuickResumeLoadingScreen(
                              initialSnapshot: snapshot,
                            ),
                          ),
                        );
                      },
                      child: const Text('进入续读'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('进入续读'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);

        // QuickResumeLoadingScreen starts _resolve in FakeAsync and first
        // queries SQLite via sqflite_common_ffi; alternate FIFO SQLite barriers
        // with zero-duration pumps so FakeAsync microtasks reach MockClient.
        await pumpUntilWithSqliteBarrier(
          tester,
          () => pageRequestStarted.isCompleted,
        );
        expect(pageRequestStarted.isCompleted, isTrue);
        expect(pageRequestCount, 1);

        // Press back and pause mid-animation while loading screen is still mounted.
        final loadingContext = tester.element(
          find.byType(QuickResumeLoadingScreen),
        );
        Navigator.of(loadingContext).pop();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);

        // Deliver late response while keeping the back animation paused at 50ms
        // so resolveOnlineQuickResume completes while the route is still mounted.
        pageResponseGate.complete();
        await flushSqliteAndMicrotasks(tester, rounds: 3);
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);
        expect(find.byType(ContentError), findsNothing);
        expect(find.byType(ComicReaderScreen), findsNothing);

        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('首页占位'), findsOneWidget);
        expect(find.byType(QuickResumeLoadingScreen), findsNothing);
        expect(find.byType(ComicReaderScreen), findsNothing);

        final rows = await tester.runAsync(
          () => db.query(
            'view_log',
            where: 'comic_id = ?',
            whereArgs: const <Object>[61001],
          ),
        );
        expect(rows, hasLength(1));
        expect(rows!.first['viewed_at'], 1000);
        expect(rows.first['last_page'], 2);
      },
    );

    testWidgets(
      'does not show ContentError or navigate when resolution fails while popping',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'r06_late_failure_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await db.insert('view_log', <String, Object?>{
            'comic_id': 62001,
            'title': '续读失败返回竞态测试本',
            'cover': 'https://img.example.test/cover_failure.png',
            'favourite_id': 0,
            'last_page': 2,
            'viewed_at': 1000,
          });
        });

        host_config.host = _mirrorA;
        final pageRequestStarted = Completer<void>();
        final pageFailureGate = Completer<void>();
        var pageRequestCount = 0;
        var failureThrown = false;

        site.setSiteHttpClient(
          MockClient((request) async {
            pageRequestCount++;
            if (!pageRequestStarted.isCompleted) {
              pageRequestStarted.complete();
            }
            await pageFailureGate.future;
            failureThrown = true;
            throw const SocketException('Synthetic late failure');
          }),
        );

        const snapshot = QuickResumeSnapshot(
          history: QuickResumeHistoryEntry(
            comicId: 62001,
            title: '续读失败返回竞态测试本',
            cover: 'https://img.example.test/cover_failure.png',
            favouriteId: 0,
            lastPage: 2,
            viewedAt: 1000,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('首页占位'),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const QuickResumeLoadingScreen(
                              initialSnapshot: snapshot,
                            ),
                          ),
                        );
                      },
                      child: const Text('进入续读'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('进入续读'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);

        await pumpUntilWithSqliteBarrier(
          tester,
          () => pageRequestStarted.isCompleted,
        );
        expect(pageRequestStarted.isCompleted, isTrue);
        expect(pageRequestCount, 1);

        // Press back and pause mid-animation while loading screen is mounted.
        final loadingContext = tester.element(
          find.byType(QuickResumeLoadingScreen),
        );
        Navigator.of(loadingContext).pop();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);

        // Deliver the failure while the reverse transition is paused at 50ms.
        pageFailureGate.complete();
        await flushSqliteAndMicrotasks(tester, rounds: 3);
        expect(failureThrown, isTrue);
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);
        expect(find.byType(ContentError), findsNothing);
        expect(find.byType(ComicReaderScreen), findsNothing);

        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(ContentError), findsNothing);
        expect(find.byType(ComicReaderScreen), findsNothing);

        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('首页占位'), findsOneWidget);
        expect(find.byType(QuickResumeLoadingScreen), findsNothing);
        expect(find.byType(ContentError), findsNothing);
        expect(find.byType(ComicReaderScreen), findsNothing);

        final rows = await tester.runAsync(
          () => db.query(
            'view_log',
            where: 'comic_id = ?',
            whereArgs: const <Object>[62001],
          ),
        );
        expect(rows, hasLength(1));
        expect(rows!.first['viewed_at'], 1000);
        expect(rows.first['last_page'], 2);
      },
    );

    testWidgets(
      'still shows retryable ContentError when resolution fails on the active route',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'r06_active_failure_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await db.insert('view_log', <String, Object?>{
            'comic_id': 62002,
            'title': '续读失败停留测试本',
            'cover': 'https://img.example.test/cover_active.png',
            'favourite_id': 0,
            'last_page': 1,
            'viewed_at': 1000,
          });
        });

        host_config.host = _mirrorA;
        final pageRequestStarted = Completer<void>();
        final pageFailureGate = Completer<void>();
        var failureThrown = false;

        site.setSiteHttpClient(
          MockClient((request) async {
            if (!pageRequestStarted.isCompleted) {
              pageRequestStarted.complete();
            }
            await pageFailureGate.future;
            failureThrown = true;
            throw const SocketException('Synthetic active failure');
          }),
        );

        const snapshot = QuickResumeSnapshot(
          history: QuickResumeHistoryEntry(
            comicId: 62002,
            title: '续读失败停留测试本',
            cover: 'https://img.example.test/cover_active.png',
            favouriteId: 0,
            lastPage: 1,
            viewedAt: 1000,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('首页占位'),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => const QuickResumeLoadingScreen(
                              initialSnapshot: snapshot,
                            ),
                          ),
                        );
                      },
                      child: const Text('进入续读'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('进入续读'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await pumpUntilWithSqliteBarrier(
          tester,
          () => pageRequestStarted.isCompleted,
        );
        expect(pageRequestStarted.isCompleted, isTrue);

        pageFailureGate.complete();
        await flushSqliteAndMicrotasks(tester, rounds: 3);
        expect(failureThrown, isTrue);
        expect(find.byType(QuickResumeLoadingScreen), findsOneWidget);
        expect(find.byType(ContentError), findsOneWidget);
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(tester.takeException(), isNull);

        final rows = await tester.runAsync(
          () => db.query(
            'view_log',
            where: 'comic_id = ?',
            whereArgs: const <Object>[62002],
          ),
        );
        expect(rows, hasLength(1));
        expect(rows!.first['viewed_at'], 1000);
        expect(rows.first['last_page'], 1);
      },
    );
  });

  group('R08: settings switches unmounted during async persistence', () {
    testWidgets(
      'showViewedMarkSetting updates global state without setState-after-dispose when scrolled away',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'r08_viewed_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initShowViewedMark();
        });
        expect(showViewedMark, isFalse);

        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView.builder(
                controller: controller,
                cacheExtent: 0,
                addAutomaticKeepAlives: false,
                itemCount: 40,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return showViewedMarkSetting();
                  }
                  return SizedBox(
                    height: 80,
                    child: Center(child: Text('占位 $index')),
                  );
                },
              ),
            ),
          ),
        );

        await tester.tap(find.text('显示看过标识'));
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump();

        expect(find.text('显示看过标识'), findsNothing);
        expect(showViewedMark, isFalse);

        await waitForPropertyValue(tester, 'showViewedMark', 'true');
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(showViewedMark, isTrue);

        controller.jumpTo(0);
        await tester.pump();
        final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
        expect(tile.value, isTrue);
      },
    );

    testWidgets(
      'fullScreenPageNumberSetting toggle and position update safely when scrolled away',
      (WidgetTester tester) async {
        final root = await createTempRoot(tester, 'r08_fullscreen_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initFullScreenPageNumber();
        });
        expect(fullScreenShowPageNumber, isFalse);
        expect(
          fullScreenPageNumberPosition,
          FullScreenPageNumberPosition.bottomRight,
        );

        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView.builder(
                controller: controller,
                cacheExtent: 0,
                addAutomaticKeepAlives: false,
                itemCount: 40,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return fullScreenPageNumberSetting();
                  }
                  return SizedBox(
                    height: 80,
                    child: Center(child: Text('占位 $index')),
                  );
                },
              ),
            ),
          ),
        );

        // Toggle switch, then scroll off-screen before SQLite persistence completes.
        await tester.tap(find.text('全屏时仍然显示页数'));
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump();

        expect(find.text('全屏时仍然显示页数'), findsNothing);
        expect(fullScreenShowPageNumber, isFalse);

        await waitForPropertyValue(
          tester,
          'full_screen_show_page_number',
          'true',
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(fullScreenShowPageNumber, isTrue);

        controller.jumpTo(0);
        await tester.pump();
        expect(
          tester
              .widget<SwitchListTile>(
                find.widgetWithText(SwitchListTile, '全屏时仍然显示页数'),
              )
              .value,
          isTrue,
        );
        expect(find.text('全屏时显示页数位置'), findsOneWidget);
        expect(find.text('右下'), findsOneWidget);

        // Pick position, then scroll off-screen while persistence is in flight.
        await tester.tap(find.text('全屏时显示页数位置'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('左上'),
          ),
        );
        await tester.pump();

        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump();

        expect(find.text('全屏时显示页数位置'), findsNothing);
        expect(
          fullScreenPageNumberPosition,
          FullScreenPageNumberPosition.bottomRight,
        );

        await waitForPropertyValue(
          tester,
          'full_screen_page_number_position',
          FullScreenPageNumberPosition.topLeft.toString(),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          fullScreenPageNumberPosition,
          FullScreenPageNumberPosition.topLeft,
        );

        controller.jumpTo(0);
        await tester.pump();
        expect(find.text('左上'), findsOneWidget);
      },
    );
  });
}
