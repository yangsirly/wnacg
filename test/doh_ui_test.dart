import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/doh.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/doh_picker_sheet.dart';
import 'package:wnacg/screens/components/error_types.dart';
import 'package:wnacg/screens/settings_screen.dart';

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_doh_ui_');
    await initStorage(root: root.path);
    await initHost();
    await initDoh();
    await initNumericSearchSource();
    await initTheme();
  });

  tearDown(() async {
    activeDohProvider = DohProvider.off;
    defaultDohResolver.clearCache();
    defaultDohResolver.close(force: true);
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'Settings network category shows DoH tile, opens preset picker sheet with WebView note, and persists selection',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: const SettingsCategoryScreen(
            category: SettingsCategory.network,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(settingsDohTileKey), findsOneWidget);
      expect(find.text('加密 DNS (DoH)'), findsOneWidget);
      expect(find.text('关闭 (默认)'), findsOneWidget);

      await tester.tap(find.byKey(settingsDohTileKey));
      await tester.pumpAndSettle();

      expect(find.byKey(dohPickerSheetKey), findsOneWidget);
      expect(find.byKey(dohPickerWebViewNoteKey), findsOneWidget);
      for (final provider in DohProvider.values) {
        expect(find.byKey(dohProviderRowKey(provider)), findsOneWidget);
      }

      await tester.tap(find.byKey(dohProviderRowKey(DohProvider.cloudflare)));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(dohPickerSheetKey), findsNothing);
      expect(currentDohProvider, DohProvider.cloudflare);
      expect(find.text('Cloudflare'), findsOneWidget);
    },
  );

  testWidgets(
    'ContentError shows encrypted DNS button on network errors and refreshes after provider change',
    (tester) async {
      var refreshCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: const SocketException('Failed host lookup'),
              stackTrace: StackTrace.empty,
              onRefresh: () async {
                refreshCount++;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
      expect(find.byKey(contentErrorDohButtonKey), findsOneWidget);
      expect(find.text('加密 DNS'), findsOneWidget);

      await tester.tap(find.byKey(contentErrorDohButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(dohPickerSheetKey), findsOneWidget);
      await tester.tap(find.byKey(dohProviderRowKey(DohProvider.quad9)));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(currentDohProvider, DohProvider.quad9);
      expect(refreshCount, 1);
    },
  );

  testWidgets(
    'ContentError hides encrypted DNS button for non-network storage or challenge errors',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: const account.AccountStorageException(),
              stackTrace: StackTrace.empty,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(contentErrorDohButtonKey), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: account.AccountException.network(
                'challenge',
                stage: account.AccountFailureStage.challengeOrBlocked,
              ),
              stackTrace: StackTrace.empty,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(contentErrorDohButtonKey), findsNothing);
    },
  );

  test(
    'errorType and ContentError helpers classify DohException and wrapped DoH errors',
    () {
      const typedError = DohException('DoH resolution failed for example.com');
      const stringifiedError =
          'DohException: DoH resolution failed for example.com';
      final wrappedAccountError = account.AccountException.network(
        'DoH error: DoH returned no valid public IP addresses for example.com',
      );

      expect(errorType(stringifiedError), errorTypeDoh);
      expect(errorType('$typedError'), errorTypeDoh);
      expect(errorType('$wrappedAccountError'), errorTypeDoh);

      for (final Object error in <Object>[
        typedError,
        stringifiedError,
        wrappedAccountError,
      ]) {
        expect(isDohError(error), isTrue);
        expect(isDohRecoverableError(error), isTrue);
        expect(isMirrorSwitchableError(error), isTrue);
        final copy = firstLoadFailureCopy(error);
        expect(copy, isNotNull);
        expect(copy!.isNetwork, isTrue);
        expect(copy.message, '加密 DNS 解析失败，请切换或关闭加密 DNS 后重试');
      }

      // Challenge errors stay classified as challenge even if message mentions DoH.
      final challengeError = account.AccountException.network(
        'DoH error: blocked',
        stage: account.AccountFailureStage.challengeOrBlocked,
      );
      expect(isDohError(challengeError), isFalse);
      expect(isDohRecoverableError(challengeError), isFalse);
    },
  );

  testWidgets(
    'ContentError shows DoH copy, dns icon, no raw English detail, and primary filled DNS button before outlined mirror button',
    (tester) async {
      await tester.runAsync(() => applyDohProvider(DohProvider.cloudflare));
      var refreshCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: const DohException(
                'DoH resolution failed for example.com',
              ),
              stackTrace: StackTrace.empty,
              onRefresh: () async {
                refreshCount++;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('加密 DNS 解析失败，请切换或关闭加密 DNS 后重试'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);
      expect(find.textContaining('DohException'), findsNothing);
      expect(find.textContaining('DoH resolution failed'), findsNothing);
      expect(find.textContaining('example.com'), findsNothing);

      // Large header icon + button icon both use Icons.dns_outlined.
      expect(find.byIcon(Icons.dns_outlined), findsNWidgets(2));
      expect(find.byIcon(Icons.wifi_off_rounded), findsNothing);

      final dohButtonFinder = find.byKey(contentErrorDohButtonKey);
      final mirrorButtonFinder = find.byKey(contentErrorSwitchMirrorButtonKey);
      expect(dohButtonFinder, findsOneWidget);
      expect(mirrorButtonFinder, findsOneWidget);
      expect(tester.widget(dohButtonFinder), isA<FilledButton>());
      expect(tester.widget(mirrorButtonFinder), isA<OutlinedButton>());

      final dohRect = tester.getRect(dohButtonFinder);
      final mirrorRect = tester.getRect(mirrorButtonFinder);
      expect(dohRect.left, lessThan(mirrorRect.left));
      expect(dohRect.width, greaterThanOrEqualTo(48));
      expect(dohRect.height, greaterThanOrEqualTo(44));
      expect(mirrorRect.width, greaterThanOrEqualTo(48));
      expect(mirrorRect.height, greaterThanOrEqualTo(44));

      // Tapping primary 加密 DNS opens sheet and refreshes after switching provider.
      await tester.tap(dohButtonFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(dohPickerSheetKey), findsOneWidget);

      await tester.tap(find.byKey(dohProviderRowKey(DohProvider.quad9)));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(currentDohProvider, DohProvider.quad9);
      expect(refreshCount, 1);
    },
  );

  testWidgets(
    'ContentError keeps both buttons outlined for general network errors and promotes DNS button for stringified DohException',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: const SocketException('Failed host lookup'),
              stackTrace: StackTrace.empty,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mirrorFinder = find.byKey(contentErrorSwitchMirrorButtonKey);
      final dohFinder = find.byKey(contentErrorDohButtonKey);
      expect(tester.widget(mirrorFinder), isA<OutlinedButton>());
      expect(tester.widget(dohFinder), isA<OutlinedButton>());
      expect(
        tester.getRect(mirrorFinder).left,
        lessThan(tester.getRect(dohFinder).left),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: 'DohException: DoH resolution failed for example.com',
              stackTrace: StackTrace.empty,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('加密 DNS 解析失败，请切换或关闭加密 DNS 后重试'), findsOneWidget);
      expect(find.textContaining('example.com'), findsNothing);
      expect(tester.widget(dohFinder), isA<FilledButton>());
      expect(tester.widget(mirrorFinder), isA<OutlinedButton>());
      expect(
        tester.getRect(dohFinder).left,
        lessThan(tester.getRect(mirrorFinder).left),
      );
    },
  );

  testWidgets(
    'AccountService wraps DohException as AccountErrorKind.network and ContentError surfaces inline DoH recovery',
    (tester) async {
      final store = _InMemorySessionStore();
      await store.writeCookie('https://mirror.example', 'PHPSESSID=test123');
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          throw const DohException('DoH resolution failed for mirror.example');
        }),
      );

      account.AccountException? caught;
      try {
        await service.loginUser(host: 'https://mirror.example');
      } on account.AccountException catch (e) {
        caught = e;
      }

      expect(caught, isNotNull);
      expect(caught!.kind, account.AccountErrorKind.network);
      expect(isDohError(caught), isTrue);
      expect(isDohRecoverableError(caught), isTrue);
      expect(isMirrorSwitchableError(caught), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: ContentError(
              error: caught,
              stackTrace: StackTrace.empty,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('加密 DNS 解析失败，请切换或关闭加密 DNS 后重试'), findsOneWidget);
      expect(find.textContaining('mirror.example'), findsNothing);
      expect(find.textContaining('DohException'), findsNothing);
      expect(
        tester.widget(find.byKey(contentErrorDohButtonKey)),
        isA<FilledButton>(),
      );
      expect(
        tester.widget(find.byKey(contentErrorSwitchMirrorButtonKey)),
        isA<OutlinedButton>(),
      );
    },
  );

  testWidgets(
    'SettingsScreen network hub tile subtitle mentions encrypted DNS and account subtitle omits it',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(theme: lightTheme, home: const SettingsScreen()),
      );
      await tester.pumpAndSettle();

      final networkTile = find.byKey(settingsCategoryNetworkKey);
      expect(networkTile, findsOneWidget);
      expect(
        find.descendant(
          of: networkTile,
          matching: find.text('分流地址、加密 DNS、搜索来源、网络策略与验证重置'),
        ),
        findsOneWidget,
      );

      final accountTile = find.byKey(settingsCategoryAccountKey);
      expect(accountTile, findsOneWidget);
      expect(
        find.descendant(of: accountTile, matching: find.text('登录状态、云同步与本地备份')),
        findsOneWidget,
      );
    },
  );
}
