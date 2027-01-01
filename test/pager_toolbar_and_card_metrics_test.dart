import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/comic_info_card.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    PagerControllerMode controllerMode = PagerControllerMode.stream,
    PagerViewMode viewMode = PagerViewMode.titleAndCover,
    int columns = 3,
    String lightCode = 'pink',
    String darkCode = 'dark',
  }) async {
    final root = Directory.systemTemp.createTempSync(prefix);
    addTearDown(() async {
      await tester.runAsync(() async {
        await downloads.stopDownloads();
        await closeStorage();
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      });
    });
    await tester.runAsync(() async {
      await initStorage(root: root.path);
      host_config.host = 'https://www.wnacg.buzz';
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await initPagerControllerMode();
      await writeProperty('pager_view_mode', viewMode.toString());
      await initPagerViewMode();
      await writeProperty('pager_column_number', '$columns');
      await initPagerColumnCount();
      await writeProperty('theme.light', lightCode);
      await writeProperty('theme.dark', darkCode);
      await initTheme();
    });
  }

  final sampleComics = List<ComicSimple>.generate(
    6,
    (index) => ComicSimple(
      id: 1000 + index,
      cover: 'https://img.example.test/${1000 + index}.jpg',
      title: '超级非常特别长的一部测试漫画作品标题用来验证两行省略号与系统大字号缩放不溢出第${index + 1}话',
      pageCount: 24 + index,
      favouriteId: 0,
    ),
  );

  group('Unified pager toolbar and shared numeric jump dialog', () {
    for (final mode in const <PagerControllerMode>[
      PagerControllerMode.stream,
      PagerControllerMode.pager,
    ]) {
      testWidgets(
        '${mode.name}: renders 44dp toolbar with theme divider, interactive pill, and shared numeric jump dialog',
        (tester) async {
          await initEnv(
            tester,
            'pager_toolbar_${mode.name}_',
            controllerMode: mode,
            viewMode: PagerViewMode.info,
          );
          final requested = <int>[];
          await tester.pumpWidget(
            MaterialApp(
              theme: darkTheme,
              home: Scaffold(
                body: ComicPager(
                  showViewedMark: false,
                  onPage: (page) async {
                    requested.add(page);
                    return FetchComicResult(
                      comics: sampleComics.take(2).toList(),
                      currentPage: page,
                      maxPage: 120,
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final preferredSize = tester.widget<PreferredSize>(
            find.byType(PreferredSize).first,
          );
          expect(preferredSize.preferredSize.height, equals(44.0));

          final barContainer = tester
              .widgetList<Container>(
                find.descendant(
                  of: find.byType(PreferredSize).first,
                  matching: find.byType(Container),
                ),
              )
              .firstWhere((c) => c.decoration is BoxDecoration);
          final border =
              (barContainer.decoration! as BoxDecoration).border! as Border;
          expect(border.bottom.color, equals(darkTheme!.dividerColor));

          // Outside selection mode, no disabled 下载 button is shown in either mode.
          expect(find.text('下载'), findsNothing);
          expect(find.text('选择'), findsOneWidget);
          expect(find.byType(MaterialButton), findsNothing);

          // Interactive page counter pill renders trailing chevron.
          expect(
            find.byIcon(Icons.keyboard_arrow_down_rounded),
            findsOneWidget,
          );
          final counterLabel = mode == PagerControllerMode.stream
              ? '已加载 1 / 120 页'
              : '第 1 / 120 页';
          expect(find.text(counterLabel), findsOneWidget);

          // Enter selection mode -> active 下载 action appears.
          await tester.tap(find.text('选择'));
          await tester.pumpAndSettle();
          expect(find.text('下载'), findsOneWidget);
          final downloadAction = tester.widget<InkWell>(
            find.ancestor(of: find.text('下载'), matching: find.byType(InkWell)),
          );
          expect(downloadAction.onTap, isNotNull);

          // Exit selection mode.
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.text('下载'), findsNothing);

          // Tap page pill to open shared numeric jump dialog.
          await tester.tap(find.text(counterLabel));
          await tester.pumpAndSettle();

          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text('跳转页码'), findsOneWidget);
          expect(find.text('有效范围：1 - 120 页'), findsOneWidget);

          final field = tester.widget<TextField>(find.byType(TextField));
          expect(field.autofocus, isTrue);
          expect(field.keyboardType, equals(TextInputType.number));
          expect(field.textInputAction, equals(TextInputAction.done));
          expect(field.controller?.text, equals('1'));

          // Out-of-range input keeps dialog open with inline validation error.
          await tester.enterText(find.byType(TextField), '999');
          await tester.tap(find.text('确定'));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text('请输入 1 - 120 之间的页码'), findsOneWidget);

          // Non-digit input is filtered out by digitsOnly formatter.
          await tester.enterText(find.byType(TextField), 'abc15xyz');
          await tester.pump();
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller?.text,
            equals('15'),
          );

          // Submit via 确定 button.
          await tester.tap(find.text('确定'));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(requested.last, equals(15));

          // Re-open and submit via keyboard done action.
          final afterJumpLabel = mode == PagerControllerMode.stream
              ? '已加载 15 / 120 页'
              : '第 15 / 120 页';
          await tester.tap(find.text(afterJumpLabel));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), '42');
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(requested.last, equals(42));

          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets(
        '${mode.name}: sequentialOnly renders plain non-interactive page text without chevron',
        (tester) async {
          await initEnv(
            tester,
            'pager_seq_${mode.name}_',
            controllerMode: mode,
            viewMode: PagerViewMode.info,
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: lightTheme,
              home: Scaffold(
                body: ComicPager(
                  showViewedMark: false,
                  sequentialOnly: true,
                  onPage: (page) async => FetchComicResult(
                    comics: sampleComics.take(2).toList(),
                    currentPage: page,
                    maxPage: 5,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final seqLabel = mode == PagerControllerMode.stream
              ? '已加载 1 页'
              : '第 1 页';
          expect(find.text(seqLabel), findsOneWidget);
          expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsNothing);

          await tester.tap(find.text(seqLabel));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  });

  group('Theme card clipping and text-scaled grid metrics', () {
    testWidgets(
      'all built-in themes configure CardThemeData with Clip.antiAlias',
      (tester) async {
        await initEnv(tester, 'theme_card_clip_');
        for (final entry in const <({String light, String dark})>[
          (light: '', dark: ''),
          (light: 'origin', dark: 'dark'),
          (light: 'pink', dark: 'dark'),
        ]) {
          await tester.runAsync(() async {
            await writeProperty('theme.light', entry.light);
            await writeProperty('theme.dark', entry.dark);
            await initTheme();
          });
          expect(lightTheme!.cardTheme.clipBehavior, equals(Clip.antiAlias));
          expect(darkTheme!.cardTheme.clipBehavior, equals(Clip.antiAlias));
        }
      },
    );

    for (final scale in const <double>[1.0, 1.3, 1.8]) {
      for (final mode in const <PagerViewMode>[
        PagerViewMode.titleAndCover,
        PagerViewMode.titleInCover,
        PagerViewMode.info,
      ]) {
        testWidgets(
          '${mode.name} at ${scale}x text scale: clips cards, wraps info titles, limits grid titles, zero overflow, synced scroll geometry',
          (tester) async {
            await initEnv(
              tester,
              'card_metrics_${mode.name}_${scale}_',
              viewMode: mode,
              columns: 3,
            );
            late BuildContext capturedContext;

            await tester.pumpWidget(
              MaterialApp(
                theme: darkTheme,
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(390, 844),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Scaffold(
                    body: Builder(
                      builder: (context) {
                        capturedContext = context;
                        return ComicList(data: sampleComics);
                      },
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            expect(tester.takeException(), isNull);

            // Every rendered Card has Clip.antiAlias.
            final cards = tester.widgetList<Card>(find.byType(Card)).toList();
            expect(cards, isNotEmpty);
            for (final card in cards) {
              expect(card.clipBehavior, equals(Clip.antiAlias));
            }

            // Info rows grow with their content. Grid cells retain two lines.
            final titleTexts = tester
                .widgetList<Text>(find.text(sampleComics.first.title))
                .toList();
            expect(titleTexts, isNotEmpty);
            for (final text in titleTexts) {
              if (mode == PagerViewMode.info) {
                expect(text.maxLines, isNull);
                expect(text.overflow, isNull);
              } else {
                expect(text.maxLines, equals(2));
                expect(text.overflow, equals(TextOverflow.ellipsis));
              }
            }

            if (mode == PagerViewMode.titleAndCover) {
              final grid = tester.widget<GridView>(find.byType(GridView));
              final delegate =
                  grid.gridDelegate
                      as SliverGridDelegateWithFixedCrossAxisCount;
              final expectedRowOffset =
                  comicListOffsetAtIndex(capturedContext, 3) -
                  comicListOffsetAtIndex(capturedContext, 0);
              expect(
                delegate.mainAxisExtent,
                closeTo(expectedRowOffset - 10.0, 0.01),
              );
              if (scale > 1.0) {
                expect(
                  comicListTitleAndCoverTitleHeight(capturedContext),
                  greaterThan(50.0),
                );
              }
            }

            if (mode == PagerViewMode.info) {
              expect(find.byType(ComicInfoCard), findsWidgets);
            }

            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  });
}
