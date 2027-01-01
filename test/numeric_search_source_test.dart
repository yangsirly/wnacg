import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    await Directory('build').create(recursive: true);
    tempDir = await Directory('build').createTemp('wnacg_num_source_test_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    await initTheme();
    await initNumericSearchSource();
  });

  tearDown(() async {
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'has exactly three options, defaults to both, and persists selection',
    () async {
      expect(NumericSearchSource.values, [
        NumericSearchSource.wnacgOnly,
        NumericSearchSource.jmOnly,
        NumericSearchSource.both,
      ]);
      expect(numericSearchSource, NumericSearchSource.both);
      expect(numericSearchSourceLabels.length, 3);
      expect(
        numericSearchSourceLabels[NumericSearchSource.wnacgOnly],
        '仅 WNACG',
      );
      expect(
        numericSearchSourceLabels[NumericSearchSource.jmOnly],
        'JM 标题转搜 WNACG',
      );
      expect(
        numericSearchSourceLabels[NumericSearchSource.both],
        '两者（数字也查 JM，自动转搜标题）',
      );
      expect(
        numericSearchSourceLabels.values.join(),
        isNot(contains('无结果后提示')),
      );

      await setNumericSearchSource(NumericSearchSource.jmOnly);
      expect(numericSearchSource, NumericSearchSource.jmOnly);
      expect(
        await readProperty(numericSearchSourcePropertyKey),
        NumericSearchSource.jmOnly.toString(),
      );

      // Reload from storage confirms persistence.
      await setNumericSearchSource(NumericSearchSource.wnacgOnly);
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.jmOnly.toString(),
      );
      await initNumericSearchSource();
      expect(numericSearchSource, NumericSearchSource.jmOnly);

      // Invalid stored values fall back to default (both).
      await writeProperty(numericSearchSourcePropertyKey, 'invalid_mode');
      await initNumericSearchSource();
      expect(numericSearchSource, NumericSearchSource.both);
    },
  );

  test(
    'reloadRestoredConfigs reloads numeric_search_source and notifies listeners',
    () async {
      await setNumericSearchSource(NumericSearchSource.both);
      final beforeEvent = numericSearchSourceEvent.value;
      var notifications = 0;
      void listener() => notifications++;
      numericSearchSourceEvent.addListener(listener);
      addTearDown(() => numericSearchSourceEvent.removeListener(listener));

      // Simulate backup restore / cloud sync writing storage directly.
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.jmOnly.toString(),
      );
      expect(numericSearchSource, NumericSearchSource.both);

      await reloadRestoredConfigs(
        reloadPreferences: true,
        reloadDiscover: false,
        reloadRecommend: false,
      );
      expect(numericSearchSource, NumericSearchSource.jmOnly);
      expect(numericSearchSourceEvent.value, beforeEvent + 1);
      expect(notifications, 1);

      // Reloading again without a stored change does not spuriously notify.
      await reloadRestoredConfigs(
        reloadPreferences: true,
        reloadDiscover: false,
        reloadRecommend: false,
      );
      expect(numericSearchSource, NumericSearchSource.jmOnly);
      expect(numericSearchSourceEvent.value, beforeEvent + 1);
      expect(notifications, 1);

      // initRestorablePreferenceConfigs also keeps numericSearchSource in sync.
      await writeProperty(
        numericSearchSourcePropertyKey,
        NumericSearchSource.wnacgOnly.toString(),
      );
      await initRestorablePreferenceConfigs();
      expect(numericSearchSource, NumericSearchSource.wnacgOnly);
      expect(numericSearchSourceEvent.value, beforeEvent + 2);
      expect(notifications, 2);
    },
  );

  testWidgets(
    'SettingsScreen displays Chinese label/options and persists choice',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(settingsCategoryNetworkKey));
      await tester.pumpAndSettle();

      final tile = find.byKey(settingsNumericSearchSourceKey);
      expect(tile, findsOneWidget);
      expect(find.text('纯数字搜索来源'), findsOneWidget);
      expect(
        find.text(numericSearchSourceLabels[NumericSearchSource.both]!),
        findsOneWidget,
      );

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(find.text('请选择纯数字搜索来源'), findsOneWidget);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      for (final label in numericSearchSourceLabels.values) {
        expect(
          find.descendant(of: dialog, matching: find.text(label)),
          findsOneWidget,
        );
      }

      await tester.tap(
        find.descendant(
          of: dialog,
          matching: find.text(
            numericSearchSourceLabels[NumericSearchSource.wnacgOnly]!,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(numericSearchSource, NumericSearchSource.wnacgOnly);
      expect(
        await tester.runAsync(
          () => readProperty(numericSearchSourcePropertyKey),
        ),
        NumericSearchSource.wnacgOnly.toString(),
      );
      expect(
        find.text(numericSearchSourceLabels[NumericSearchSource.wnacgOnly]!),
        findsOneWidget,
      );
    },
  );
}
