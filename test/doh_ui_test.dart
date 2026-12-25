import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/doh.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/doh_picker_sheet.dart';
import 'package:wnacg/screens/settings_screen.dart';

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
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'Settings account category shows DoH tile, opens preset picker sheet with WebView note, and persists selection',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: const SettingsCategoryScreen(
            category: SettingsCategory.account,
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
}
