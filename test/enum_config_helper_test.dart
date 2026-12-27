import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/enum_config_helper.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_background.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_orientation.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';

enum _SampleMode { alpha, beta, gamma }

String _sampleLabel(_SampleMode mode) {
  switch (mode) {
    case _SampleMode.alpha:
      return '选项 Alpha';
    case _SampleMode.beta:
      return '选项 Beta';
    case _SampleMode.gamma:
      return '选项 Gamma';
  }
}

Future<void> _flushStorage(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => db.rawQuery('SELECT 1'));
  await tester.pumpAndSettle();
}

void main() {
  group('tryParseEnumValue and parseEnumValue', () {
    test('matches full enum string, short name, and trimmed input', () {
      expect(
        tryParseEnumValue('_SampleMode.beta', _SampleMode.values),
        _SampleMode.beta,
      );
      expect(tryParseEnumValue('gamma', _SampleMode.values), _SampleMode.gamma);
      expect(
        tryParseEnumValue('  _SampleMode.alpha \n', _SampleMode.values),
        _SampleMode.alpha,
      );
      expect(
        tryParseEnumValue('\t beta  ', _SampleMode.values),
        _SampleMode.beta,
      );
    });

    test('returns null or fallback for empty and unknown values', () {
      expect(tryParseEnumValue('', _SampleMode.values), isNull);
      expect(tryParseEnumValue('   ', _SampleMode.values), isNull);
      expect(tryParseEnumValue('unknown', _SampleMode.values), isNull);
      expect(
        parseEnumValue('unknown', _SampleMode.values, _SampleMode.alpha),
        _SampleMode.alpha,
      );
      expect(
        parseEnumValue('  ', _SampleMode.values, _SampleMode.gamma),
        _SampleMode.gamma,
      );
    });
  });

  group('chooseAndSaveEnumConfig', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_enum_helper_test_');
      await initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await closeStorage();
      if (tempDir.existsSync()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets(
      'persists selection, invokes onSelected, and broadcasts event',
      (tester) async {
        const propertyKey = 'test_sample_mode';
        final notifier = ValueNotifier<int>(0);
        addTearDown(notifier.dispose);
        var broadcastCount = 0;
        void listener() => broadcastCount++;
        notifier.addListener(listener);
        addTearDown(() => notifier.removeListener(listener));

        var current = _SampleMode.alpha;
        _SampleMode? returned;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    returned = await chooseAndSaveEnumConfig<_SampleMode>(
                      context,
                      title: '请选择测试模式',
                      propertyKey: propertyKey,
                      values: _SampleMode.values,
                      labelBuilder: _sampleLabel,
                      currentValue: current,
                      onlySaveOnChange: true,
                      onSelected: (target) => current = target,
                      notify: () => notifier.value++,
                    );
                  },
                  child: const Text('打开选择'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开选择'));
        await tester.pumpAndSettle();

        expect(find.text('请选择测试模式'), findsOneWidget);
        await tester.tap(find.text('选项 Beta'));
        await _flushStorage(tester);

        expect(returned, _SampleMode.beta);
        expect(current, _SampleMode.beta);
        expect(broadcastCount, 1);
        expect(
          await tester.runAsync(() => readProperty(propertyKey)),
          '${_SampleMode.beta}',
        );
      },
    );

    testWidgets(
      'respects onlySaveOnChange true vs false and dialog dismissal',
      (tester) async {
        const propertyKey = 'test_sample_change_mode';
        final notifier = ValueNotifier<int>(0);
        addTearDown(notifier.dispose);
        var broadcastCount = 0;
        var callbackCount = 0;
        void listener() => broadcastCount++;
        notifier.addListener(listener);
        addTearDown(() => notifier.removeListener(listener));

        var onlySaveOnChange = true;
        var current = _SampleMode.alpha;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    await chooseAndSaveEnumConfig<_SampleMode>(
                      context,
                      title: '选择模式',
                      propertyKey: propertyKey,
                      values: _SampleMode.values,
                      labelBuilder: _sampleLabel,
                      currentValue: current,
                      onlySaveOnChange: onlySaveOnChange,
                      onSelected: (target) {
                        callbackCount++;
                        current = target;
                      },
                      notify: () => notifier.value++,
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );

        // Selecting the same value with onlySaveOnChange: true does nothing.
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('选项 Alpha'));
        await tester.pumpAndSettle();

        expect(callbackCount, 0);
        expect(broadcastCount, 0);
        expect(await tester.runAsync(() => readProperty(propertyKey)), isEmpty);

        // Dismissing dialog does nothing.
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
        await tester.pumpAndSettle();

        expect(callbackCount, 0);
        expect(broadcastCount, 0);
        expect(await tester.runAsync(() => readProperty(propertyKey)), isEmpty);

        // With onlySaveOnChange: false, selecting the same value persists.
        onlySaveOnChange = false;
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('选项 Alpha'));
        await _flushStorage(tester);

        expect(callbackCount, 1);
        expect(broadcastCount, 1);
        expect(
          await tester.runAsync(() => readProperty(propertyKey)),
          '${_SampleMode.alpha}',
        );
      },
    );

    testWidgets('supports custom serialize function', (tester) async {
      const propertyKey = 'test_sample_custom_serialize';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  await chooseAndSaveEnumConfig<_SampleMode>(
                    context,
                    title: '选择序列化',
                    propertyKey: propertyKey,
                    values: _SampleMode.values,
                    labelBuilder: _sampleLabel,
                    serialize: (value) => value.name,
                  );
                },
                child: const Text('打开序列化'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开序列化'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('选项 Gamma'));
      await _flushStorage(tester);

      expect(await tester.runAsync(() => readProperty(propertyKey)), 'gamma');
    });
  });

  group('EventSettingListTile', () {
    testWidgets(
      'subscribes to multiple events, toggles enabled state, and unsubscribes on dispose',
      (tester) async {
        final notifierA = ValueNotifier<int>(0);
        final notifierB = ValueNotifier<int>(0);
        addTearDown(notifierA.dispose);
        addTearDown(notifierB.dispose);
        var enabled = false;
        var label = '初始值';
        var tapCount = 0;
        const tileKey = ValueKey<String>('test_event_tile');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EventSettingListTile(
                listenables: [notifierA, notifierB],
                tileKey: tileKey,
                title: '测试设置',
                enabledBuilder: () => enabled,
                subtitleBuilder: () => label,
                onTap: (_) {
                  tapCount++;
                },
              ),
            ),
          ),
        );

        expect(find.byKey(tileKey), findsOneWidget);
        expect(find.text('测试设置'), findsOneWidget);
        expect(find.text('初始值'), findsOneWidget);
        expect(tester.widget<ListTile>(find.byKey(tileKey)).enabled, isFalse);
        expect(tester.widget<ListTile>(find.byKey(tileKey)).onTap, isNull);

        await tester.tap(find.byKey(tileKey));
        await tester.pump();
        expect(tapCount, 0);

        // Notify first listenable to enable tile.
        enabled = true;
        label = '已启用';
        notifierA.value++;
        await tester.pump();

        expect(find.text('已启用'), findsOneWidget);
        expect(tester.widget<ListTile>(find.byKey(tileKey)).enabled, isTrue);

        await tester.tap(find.byKey(tileKey));
        await tester.pump();
        expect(tapCount, 1);

        // Notify second listenable to update subtitle.
        label = '第二次更新';
        notifierB.value++;
        await tester.pump();
        expect(find.text('第二次更新'), findsOneWidget);

        // Unmount widget and verify notifying after dispose does not throw.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();

        notifierA.value++;
        notifierB.value++;
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('guards mounted when disposed while async onTap is in flight', (
      tester,
    ) async {
      final notifier = ValueNotifier<int>(0);
      addTearDown(notifier.dispose);
      final completer = Completer<void>();
      const tileKey = ValueKey<String>('async_tile');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EventSettingListTile(
              listenables: [notifier],
              tileKey: tileKey,
              title: '异步设置',
              subtitleBuilder: () => '等待中',
              onTap: (_) => completer.future,
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(tileKey));
      await tester.pump();

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();

      completer.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('Refactored config modules compatibility', () {
    late Directory tempDir;

    setUp(() async {
      await Directory('build').create(recursive: true);
      tempDir = await Directory('build').createTemp('wnacg_cfg_compat_test_');
      await initStorage(root: tempDir.path);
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
      'refactored modules parse trimmed short and full enum names with fallbacks',
      () async {
        await writeProperty('pager_view_mode', '  titleInCover  ');
        await initPagerViewMode();
        expect(currentPagerViewMode, PagerViewMode.titleInCover);

        await writeProperty('pager_controller_mode', ' pager ');
        await initPagerControllerMode();
        expect(currentPagerControllerMode, PagerControllerMode.pager);

        await writeProperty('twoPageDirection', ' rightToLeft ');
        await initTwoPageDirection();
        expect(currentTwoPageDirection, TwoPageDirection.rightToLeft);

        await writeProperty('readerTwoPageDirection', ' eachCentered ');
        await initReaderTwoPageDirection();
        expect(
          currentReaderTwoPageDirection,
          ReaderTwoPageDirection.eachCentered,
        );

        await writeProperty('webtoonScrollMode', ' screen ');
        await initWebToonScrollMode();
        expect(currentWebToonScrollMode, WebToonScrollMode.screen);

        await writeProperty('reader_slider_position', ' left ');
        await initReaderSliderPosition();
        expect(currentReaderSliderPosition, ReaderSliderPosition.left);

        await writeProperty(readerDirectionPropertyName, ' rightToLeft ');
        await initReaderDirection();
        expect(currentReaderDirection, ReaderDirection.rightToLeft);
        expect(
          tryParseReaderDirection('  leftToRight '),
          ReaderDirection.leftToRight,
        );
        expect(tryParseReaderDirection('invalid'), isNull);

        await writeProperty('reader_controller_type', ' threeArea ');
        await initReaderControllerType();
        expect(currentReaderControllerType, ReaderControllerType.threeArea);
        expect(currentReaderControllerTypeName(), isNotEmpty);

        await writeProperty('full_screen_page_number_position', ' topLeft ');
        await initFullScreenPageNumber();
        expect(
          fullScreenPageNumberPosition,
          FullScreenPageNumberPosition.topLeft,
        );

        await writeProperty('appOrientation', ' landscape ');
        await initAppOrientation();
        expect(currentAppOrientation, AppOrientation.landscape);

        await writeProperty(readerOrientationProperty, ' lockedLandscape ');
        await initReaderOrientation();
        expect(currentReaderOrientation, ReaderOrientation.lockedLandscape);

        await writeProperty(readerOrientationProperty, 'invalid_orientation');
        await initReaderOrientation();
        expect(currentReaderOrientation, ReaderOrientation.free);

        await writeProperty(readerBackgroundProperty, '  white  ');
        await initReaderBackground();
        expect(currentReaderBackground, ReaderBackgroundColor.white);
      },
    );

    testWidgets(
      'pagerColumnNumberSetting reacts to both pageColumnEvent and currentPagerViewModeEvent',
      (tester) async {
        await tester.runAsync(() async {
          await writeProperty('pager_view_mode', 'info');
          await initPagerViewMode();
          await writeProperty('pager_column_number', '2');
          await initPagerColumnCount();
        });

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: pagerColumnNumberSetting())),
        );

        expect(find.byKey(settingsPagerColumnNumberKey), findsOneWidget);
        expect(
          tester
              .widget<ListTile>(find.byKey(settingsPagerColumnNumberKey))
              .enabled,
          isFalse,
        );
        expect(find.text('详情模式固定单列（网格模式支持自动或 1-6 列）'), findsOneWidget);

        // Switch view mode to cover and broadcast.
        await tester.runAsync(() async {
          await writeProperty('pager_view_mode', 'cover');
          await initPagerViewMode();
        });
        currentPagerViewModeEvent.value++;
        await tester.pump();

        expect(
          tester
              .widget<ListTile>(find.byKey(settingsPagerColumnNumberKey))
              .enabled,
          isTrue,
        );
        expect(find.text('2 列'), findsOneWidget);

        // Update column count and notify.
        await tester.runAsync(() async {
          await writeProperty('pager_column_number', '3');
          await initPagerColumnCount();
        });
        pageColumnEvent.value++;
        await tester.pump();

        expect(find.text('3 列'), findsOneWidget);
      },
    );
  });
}
