import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';

String _fieldText(WidgetTester tester) {
  return tester
      .widget<TextField>(find.byKey(readingListImportFieldKey))
      .controller!
      .text;
}

Future<void> _tapPaste(WidgetTester tester) async {
  final button = find.byKey(readingListPasteAndViewKey);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'explicit paste skips unrelated clipboard text, re-reads fresh clipboard, '
    'and manual input clears preview without reads or writes',
    (tester) async {
      const unrelated = 'https://example.invalid/not-a-share';
      const worksA = <SharedWork>[
        SharedWork(id: 7301, title: '剪贴板甲一'),
        SharedWork(id: 7302, title: '剪贴板甲二'),
      ];
      const worksB = <SharedWork>[SharedWork(id: 7401, title: '剪贴板乙一')];
      const worksC = <SharedWork>[
        SharedWork(id: 7501, title: '手输作品一'),
        SharedWork(id: 7502, title: '手输作品二'),
      ];
      final payloadA = encodeReadingList(worksA);
      final payloadB = encodeReadingList(worksB);
      final payloadC = encodeReadingList(worksC);

      final stored = <String, String>{};
      var storeWrites = 0;
      final store = ReadingListStore(
        read: (key) async => stored[key],
        write: (key, value) async {
          storeWrites++;
          stored[key] = value;
        },
      );

      var clipboardText = unrelated;
      var clipboardReads = 0;
      Future<String?> readClipboard() async {
        clipboardReads++;
        return clipboardText;
      }

      final clipboardWrites = <String>[];
      Future<void> writeClipboard(String text) async {
        clipboardWrites.add(text);
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            showImport: true,
            storeForTest: store,
            clipboardReaderForTest: readClipboard,
            clipboardWriterForTest: writeClipboard,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(readingListScreenKey), findsOneWidget);
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      expect(_fieldText(tester), isEmpty);
      expect(clipboardReads, 0);
      expect(storeWrites, 0);
      expect(clipboardWrites, isEmpty);
      expect(stored, isEmpty);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(find.byKey(readingListSavePreviewKey), findsNothing);

      // Unrelated clipboard text is rejected without being copied into the field.
      await _tapPaste(tester);
      expect(clipboardReads, 1);
      expect(_fieldText(tester), isEmpty);
      expect(find.text(unrelated), findsNothing);
      expect(find.text('分享内容无效'), findsOneWidget);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(find.byKey(readingListCopyPreviewKey), findsNothing);
      expect(find.byKey(readingListSavePreviewKey), findsNothing);
      expect(find.byKey(readingListWorkKey(7301)), findsNothing);
      expect(find.byKey(readingListWorkKey(7302)), findsNothing);
      expect(storeWrites, 0);
      expect(clipboardWrites, isEmpty);

      // Next explicit tap reads the current clipboard list.
      clipboardText = payloadA;
      await _tapPaste(tester);
      expect(clipboardReads, 2);
      expect(_fieldText(tester), payloadA);
      expect(find.text('分享内容无效'), findsNothing);
      expect(find.text('本地预览：2 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7301)), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7302)), findsOneWidget);
      expect(find.text('剪贴板甲一'), findsOneWidget);
      expect(find.text('剪贴板甲二'), findsOneWidget);
      expect(find.byKey(readingListSavePreviewKey), findsOneWidget);
      expect(storeWrites, 0);
      expect(clipboardWrites, isEmpty);

      // A repeated explicit tap re-reads the clipboard despite the auto-filled field.
      clipboardText = payloadB;
      await _tapPaste(tester);
      expect(clipboardReads, 3);
      expect(_fieldText(tester), payloadB);
      expect(find.text('本地预览：2 部作品'), findsNothing);
      expect(find.text('本地预览：1 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7301)), findsNothing);
      expect(find.byKey(readingListWorkKey(7302)), findsNothing);
      expect(find.text('剪贴板甲一'), findsNothing);
      expect(find.text('剪贴板甲二'), findsNothing);
      expect(find.byKey(readingListWorkKey(7401)), findsOneWidget);
      expect(find.text('剪贴板乙一'), findsOneWidget);
      expect(find.byKey(readingListSavePreviewKey), findsOneWidget);
      expect(storeWrites, 0);
      expect(clipboardWrites, isEmpty);

      // Manual typing clears the old preview and save control without a read.
      await tester.enterText(
        find.byKey(readingListImportFieldKey),
        payloadC,
      );
      await tester.pumpAndSettle();
      expect(clipboardReads, 3);
      expect(_fieldText(tester), payloadC);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(find.byKey(readingListWorkKey(7401)), findsNothing);
      expect(find.text('剪贴板乙一'), findsNothing);
      expect(find.byKey(readingListCopyPreviewKey), findsNothing);
      expect(find.byKey(readingListSavePreviewKey), findsNothing);
      expect(find.text('分享内容无效'), findsNothing);
      expect(storeWrites, 0);
      expect(clipboardWrites, isEmpty);

      // Viewing the manual payload uses the field text, not the clipboard.
      await _tapPaste(tester);
      expect(clipboardReads, 3);
      expect(find.text('本地预览：2 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7501)), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7502)), findsOneWidget);
      expect(find.text('手输作品一'), findsOneWidget);
      expect(find.text('手输作品二'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7401)), findsNothing);
      expect(find.text('剪贴板乙一'), findsNothing);
      final saveButton = tester.widget<FilledButton>(
        find.byKey(readingListSavePreviewKey),
      );
      expect(saveButton.onPressed, isNotNull);
      expect(clipboardReads, 3);
      expect(storeWrites, 0);
      expect(stored, isEmpty);
      expect(clipboardWrites, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale async clipboard read does not overwrite a manual edit',
    (tester) async {
      const worksA = <SharedWork>[SharedWork(id: 7601, title: '剪贴板旧甲')];
      const worksB = <SharedWork>[SharedWork(id: 7602, title: '手输新乙')];
      final payloadA = encodeReadingList(worksA);
      final payloadB = encodeReadingList(worksB);

      final stored = <String, String>{};
      final store = ReadingListStore(
        read: (key) async => stored[key],
        write: (key, value) async {
          stored[key] = value;
        },
      );

      final gate = Completer<String?>();
      var clipboardReads = 0;
      Future<String?> readClipboard() {
        clipboardReads++;
        return gate.future;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            showImport: true,
            storeForTest: store,
            clipboardReaderForTest: readClipboard,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pasteButton = find.byKey(readingListPasteAndViewKey);
      await tester.ensureVisible(pasteButton);
      await tester.tap(pasteButton);
      await tester.pump();
      expect(clipboardReads, 1);
      expect(tester.widget<FilledButton>(pasteButton).onPressed, isNull);

      // Manual input during the pending read supersedes it.
      await tester.enterText(
        find.byKey(readingListImportFieldKey),
        payloadB,
      );
      await tester.pump();
      expect(_fieldText(tester), payloadB);

      gate.complete(payloadA);
      await tester.pumpAndSettle();

      expect(_fieldText(tester), payloadB);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(find.byKey(readingListWorkKey(7601)), findsNothing);
      expect(find.text('剪贴板旧甲'), findsNothing);
      expect(find.text('分享内容无效'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<FilledButton>(pasteButton).onPressed, isNotNull);
      expect(stored, isEmpty);

      // The manual text still views without another clipboard read.
      await tester.tap(pasteButton);
      await tester.pumpAndSettle();
      expect(clipboardReads, 1);
      expect(find.text('本地预览：1 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7602)), findsOneWidget);
      expect(find.text('手输新乙'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7601)), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale earlier save merges the saved list without marking the new preview '
    'or showing a success snackbar',
    (tester) async {
      const worksA = <SharedWork>[SharedWork(id: 7701, title: '旧清单作品甲')];
      const worksB = <SharedWork>[SharedWork(id: 7702, title: '新预览作品乙')];
      final payloadA = encodeReadingList(worksA);
      final payloadB = encodeReadingList(worksB);

      final stored = <String, String>{};
      Completer<void>? writeGate;
      var storeWrites = 0;
      final store = ReadingListStore(
        read: (key) async => stored[key],
        write: (key, value) async {
          storeWrites++;
          if (writeGate != null) {
            await writeGate.future;
          }
          stored[key] = value;
        },
      );

      var clipboardText = payloadA;
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            showImport: true,
            storeForTest: store,
            clipboardReaderForTest: () async => clipboardText,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapPaste(tester);
      expect(find.text('本地预览：1 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7701)), findsOneWidget);

      writeGate = Completer<void>();
      final saveButton = find.byKey(readingListSavePreviewKey);
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump();
      expect(storeWrites, 1);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNull);

      // Repaste a different list while the earlier save is still pending.
      clipboardText = payloadB;
      await _tapPaste(tester);
      expect(find.byKey(readingListWorkKey(7702)), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7701)), findsNothing);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNull);

      writeGate.complete();
      writeGate = null;
      await tester.pumpAndSettle();

      // The earlier list is merged into saved cards.
      expect(storeWrites, 1);
      expect(stored[ReadingListStore.storageKey], isNotNull);
      expect(find.text('已保存的清单（1）'), findsOneWidget);
      expect(find.text('阅读列表 1'), findsOneWidget);

      // The new preview stays unsaved and usable.
      expect(find.byKey(readingListWorkKey(7702)), findsOneWidget);
      expect(find.text('新预览作品乙'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7701)), findsNothing);
      expect(find.text('已保存到我的清单'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull);
      expect(find.text('保存为阅读清单'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale earlier save failure shows no error feedback over the new preview',
    (tester) async {
      const worksA = <SharedWork>[SharedWork(id: 7801, title: '旧清单作品甲')];
      const worksB = <SharedWork>[SharedWork(id: 7802, title: '新预览作品乙')];
      final payloadA = encodeReadingList(worksA);
      final payloadB = encodeReadingList(worksB);

      final stored = <String, String>{};
      final writeGate = Completer<void>();
      var storeWrites = 0;
      final store = ReadingListStore(
        read: (key) async => stored[key],
        write: (key, value) async {
          storeWrites++;
          await writeGate.future;
          throw StateError('kv write failed');
        },
      );

      var clipboardText = payloadA;
      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            showImport: true,
            storeForTest: store,
            clipboardReaderForTest: () async => clipboardText,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapPaste(tester);
      final saveButton = find.byKey(readingListSavePreviewKey);
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump();
      expect(storeWrites, 1);

      clipboardText = payloadB;
      await _tapPaste(tester);
      expect(find.byKey(readingListWorkKey(7802)), findsOneWidget);

      writeGate.complete();
      await tester.pumpAndSettle();

      expect(stored, isEmpty);
      expect(find.text('已保存的清单（0）'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(7802)), findsOneWidget);
      expect(find.text('新预览作品乙'), findsOneWidget);
      expect(find.text('保存失败，请重试'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull);
      expect(find.text('保存为阅读清单'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '101 ordered imported works at 320dp and 2.0x text scale keep the last '
    'three-digit ordinal single-line and the title readable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const workCount = 101;
      final works = List<SharedWork>.generate(workCount, (index) {
        final order = index + 1;
        return SharedWork(
          id: 9000 + order,
          title: order == workCount ? '末项作品' : '清单作品 $order',
        );
      });
      final payload = encodeReadingList(works);

      final stored = <String, String>{};
      var storeWrites = 0;
      final store = ReadingListStore(
        read: (key) async => stored[key],
        write: (key, value) async {
          storeWrites++;
          stored[key] = value;
        },
      );

      var clipboardReads = 0;
      final clipboardWrites = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2.0),
            ),
            child: child!,
          ),
          home: ReadingListsScreen(
            showImport: true,
            storeForTest: store,
            clipboardReaderForTest: () async {
              clipboardReads++;
              return payload;
            },
            clipboardWriterForTest: (text) async {
              clipboardWrites.add(text);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(clipboardReads, 0);
      expect(storeWrites, 0);
      expect(find.textContaining('本地预览：'), findsNothing);

      await _tapPaste(tester);
      expect(clipboardReads, 1);
      expect(clipboardWrites, isEmpty);
      expect(storeWrites, 0);
      expect(stored, isEmpty);
      expect(tester.takeException(), isNull);

      final heading = find.text('本地预览：$workCount 部作品');
      expect(heading, findsOneWidget);
      await tester.ensureVisible(heading);
      await tester.pumpAndSettle();
      expect(heading.hitTestable(), findsOneWidget);
      final saveButton = find.byKey(readingListSavePreviewKey);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull);
      expect(find.byKey(readingListCopyPreviewKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      final scrollableState = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      for (var i = 0; i < 2; i++) {
        final position = scrollableState.position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);

      final lastRow = find.byKey(readingListWorkKey(9000 + workCount));
      expect(lastRow, findsOneWidget);
      expect(lastRow.hitTestable(), findsOneWidget);

      final ordinalFinder = find.descendant(
        of: lastRow,
        matching: find.text('$workCount'),
      );
      expect(ordinalFinder, findsOneWidget);
      final ordinalWidget = tester.widget<Text>(ordinalFinder);
      expect(ordinalWidget.maxLines, 1);
      final ordinalParagraph = tester.renderObject<RenderParagraph>(
        ordinalFinder,
      );
      expect(ordinalParagraph.didExceedMaxLines, isFalse);
      final ordinalBoxes = ordinalParagraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: '$workCount'.length),
      );
      expect(ordinalBoxes, isNotEmpty);
      final ordinalFirstTop = ordinalBoxes.first.top;
      for (final box in ordinalBoxes) {
        expect(box.top, closeTo(ordinalFirstTop, 0.01));
        expect(box.left, greaterThanOrEqualTo(0));
        expect(
          box.right,
          lessThanOrEqualTo(ordinalParagraph.size.width + 0.01),
        );
        expect(box.bottom, greaterThan(box.top));
      }
      final ordinalRect = tester.getRect(ordinalFinder);
      final ordinalContext = tester.element(ordinalFinder);
      final textScaler = MediaQuery.textScalerOf(ordinalContext);
      expect(textScaler.scale(14), closeTo(28, 0.001));
      final ordinalPainter = TextPainter(
        text: TextSpan(text: '$workCount', style: ordinalWidget.style),
        textDirection: Directionality.of(ordinalContext),
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      expect(ordinalPainter.computeLineMetrics(), hasLength(1));
      expect(
        ordinalRect.width,
        greaterThanOrEqualTo(ordinalPainter.width - 0.01),
      );
      expect(
        ordinalRect.height,
        greaterThanOrEqualTo(ordinalPainter.height - 0.01),
      );
      expect(ordinalRect.left, greaterThanOrEqualTo(0));
      expect(ordinalRect.right, lessThanOrEqualTo(320));

      final titleFinder = find.descendant(
        of: lastRow,
        matching: find.text('末项作品'),
      );
      expect(titleFinder, findsOneWidget);
      expect(titleFinder.hitTestable(), findsOneWidget);
      final titleParagraph = tester.renderObject<RenderParagraph>(titleFinder);
      expect(titleParagraph.didExceedMaxLines, isFalse);
      final titleRect = tester.getRect(titleFinder);
      expect(titleRect.left, greaterThanOrEqualTo(0));
      expect(titleRect.right, lessThanOrEqualTo(320));
      expect(titleRect.top, greaterThanOrEqualTo(0));
      expect(titleRect.bottom, lessThanOrEqualTo(568));
      expect(tester.takeException(), isNull);
      expect(clipboardReads, 1);
      expect(clipboardWrites, isEmpty);
      expect(storeWrites, 0);
      expect(stored, isEmpty);
    },
  );
}
