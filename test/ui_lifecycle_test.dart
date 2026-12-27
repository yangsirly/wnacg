import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/components/favorite_feedback_button.dart';

void main() {
  group('displayTextInputDialog', () {
    testWidgets('preserves initial value, returns edit, cancels to null', (
      tester,
    ) async {
      String? result = 'unset';
      late BuildContext hostContext;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      // Confirm unchanged preserves initial text.
      final unchangedFuture = displayTextInputDialog(
        hostContext,
        title: '编辑',
        src: 'initial-text',
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      result = await unchangedFuture;
      expect(result, 'initial-text');

      // Cancel returns null.
      final cancelFuture = displayTextInputDialog(
        hostContext,
        title: '编辑',
        src: 'keep-me',
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'discarded');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      result = await cancelFuture;
      expect(result, isNull);

      // Edit returns updated text and respects obscureText.
      final pwdFuture = displayTextInputDialog(
        hostContext,
        title: '密码',
        src: 'old',
        isPasswd: true,
      );
      await tester.pumpAndSettle();
      final textField = tester.widget<TextField>(
        find.descendant(
          of: find.byType(TextFormField),
          matching: find.byType(TextField),
        ),
      );
      expect(textField.obscureText, isTrue);
      await tester.enterText(find.byType(TextFormField), 'new-secret');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(await pwdFuture, 'new-secret');
    });

    testWidgets('nested dialogs keep independent input state', (tester) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final outerFuture = displayTextInputDialog(
        hostContext,
        title: 'Outer',
        src: 'outer-src',
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'outer-edited');

      final innerFuture = displayTextInputDialog(
        hostContext,
        title: 'Inner',
        src: 'inner-src',
      );
      await tester.pumpAndSettle();

      // Only the topmost dialog field is edited.
      final innerField = find.descendant(
        of: find.widgetWithText(AlertDialog, 'Inner'),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(innerField, 'inner-edited');
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(AlertDialog, 'Inner'),
          matching: find.text('确定'),
        ),
      );
      await tester.pumpAndSettle();
      expect(await innerFuture, 'inner-edited');

      // Outer dialog keeps its own text undisturbed.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(AlertDialog, 'Outer'),
          matching: find.text('确定'),
        ),
      );
      await tester.pumpAndSettle();
      expect(await outerFuture, 'outer-edited');
    });
  });

  group('ContentLoading', () {
    testWidgets('renders inside unbounded ListView without layout error', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(children: const [ContentLoading(label: '加载中')]),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('加载中'), findsOneWidget);
    });

    testWidgets(
      'renders on narrow width with large text scale without overflow',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
              child: const Scaffold(
                body: SizedBox(
                  width: 120,
                  height: 220,
                  child: ContentLoading(label: '正在加载内容'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      },
    );
  });

  group('FavoriteFeedbackButton', () {
    testWidgets('animates with reduceMotion false without listener errors', (
      tester,
    ) async {
      var confirmed = false;
      Widget buildApp() {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: FavoriteFeedbackButton(
                buttonKey: const Key('FAV_BTN'),
                tooltip: confirmed ? '已收藏' : '收藏',
                backgroundColor: Colors.blue,
                foregroundColor: Colors.white,
                icon: confirmed
                    ? const Icon(Icons.favorite, key: Key('ICON_ON'))
                    : const Icon(Icons.favorite_border, key: Key('ICON_OFF')),
                busy: false,
                confirmed: confirmed,
                reduceMotion: false,
                onPressed: () {},
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildApp());
      final initialSize = tester.getSize(find.byKey(const Key('FAV_BTN')));
      confirmed = true;
      await tester.pumpWidget(buildApp());
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('ICON_ON')), findsOneWidget);
      expect(tester.getSize(find.byKey(const Key('FAV_BTN'))), initialSize);
    });
  });

  group('showColorPickerDialog, confirmDialog, confirmCopy & defaultToast', () {
    testWidgets(
      'showColorPickerDialog uses TextButton/FilledButton and returns chosen color',
      (tester) async {
        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        final colorFuture = showColorPickerDialog(
          hostContext,
          initial: Colors.blue,
          title: '自定义强调色',
        );
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(TextButton, '取消'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, '确定'),
          ),
          findsOneWidget,
        );

        await tester.enterText(find.byType(TextField), '#336699');
        await tester.tap(find.widgetWithText(FilledButton, '确定'));
        await tester.pumpAndSettle();
        expect(await colorFuture, const Color(0xFF336699));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'showColorPickerDialog formats #RRGGBB, validates inline, disables confirm on invalid hex, and renders seeded preview',
      (tester) async {
        late BuildContext hostContext;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: false),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        final colorFuture = showColorPickerDialog(
          hostContext,
          initial: const Color(0x801976D2),
          title: '自定义强调色',
        );
        await tester.pumpAndSettle();

        // Initializes with 6-digit #RRGGBB (stripping alpha) and #RRGGBB hint.
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller?.text, '#1976D2');
        expect(field.decoration?.hintText, '#RRGGBB');
        expect(field.decoration?.errorText, isNull);

        // Seeded preview renders primary, onPrimary, primaryContainer, and secondaryContainer tokens.
        final initialSeeded = ColorScheme.fromSeed(
          seedColor: const Color(0xFF1976D2),
          brightness: Brightness.light,
        );
        final previewAppBar = tester.widget<Container>(
          find.byKey(const ValueKey<String>('color_picker_preview_appbar')),
        );
        expect(previewAppBar.color, initialSeeded.primary);
        final previewButton = tester.widget<Container>(
          find.byKey(const ValueKey<String>('color_picker_preview_button')),
        );
        expect(
          (previewButton.decoration as BoxDecoration).color,
          initialSeeded.primary,
        );
        final previewPrimaryChip = tester.widget<Container>(
          find.byKey(
            const ValueKey<String>('color_picker_preview_chip_primary'),
          ),
        );
        expect(
          (previewPrimaryChip.decoration as BoxDecoration).color,
          initialSeeded.primaryContainer,
        );
        final previewSecondaryChip = tester.widget<Container>(
          find.byKey(
            const ValueKey<String>('color_picker_preview_chip_secondary'),
          ),
        );
        expect(
          (previewSecondaryChip.decoration as BoxDecoration).color,
          initialSeeded.secondaryContainer,
        );
        expect(find.text('书架'), findsOneWidget);
        expect(find.text('阅读'), findsOneWidget);
        expect(find.text('全彩'), findsOneWidget);
        expect(find.text('汉化'), findsOneWidget);

        // Invalid hex (#ZZZ and #12345) shows inline error and disables 确定.
        for (final invalid in const <String>['#ZZZ', '#12345', '#1976G']) {
          await tester.enterText(find.byType(TextField), invalid);
          await tester.pump();
          final updatedField = tester.widget<TextField>(find.byType(TextField));
          expect(updatedField.decoration?.errorText, isNotNull);
          final confirmBtn = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, '确定'),
          );
          expect(confirmBtn.onPressed, isNull);
        }

        // Tapping a preset swatch clears error, formats 6-digit hex, and re-enables 确定.
        final firstSwatch = find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(InkWell),
            )
            .first;
        await tester.tap(firstSwatch);
        await tester.pump();

        final expectedPreset = accentColorPickerPresets.first.withAlpha(0xFF);
        final recoveredField = tester.widget<TextField>(find.byType(TextField));
        expect(recoveredField.decoration?.errorText, isNull);
        expect(recoveredField.controller?.text, colorToHex(expectedPreset));
        expect(recoveredField.controller?.text.length, 7);
        final enabledConfirmBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, '确定'),
        );
        expect(enabledConfirmBtn.onPressed, isNotNull);

        await tester.tap(find.widgetWithText(FilledButton, '确定'));
        await tester.pumpAndSettle();
        expect(await colorFuture, expectedPreset);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'confirmDialog styles destructive FilledButton with error colors',
      (tester) async {
        late BuildContext hostContext;
        final theme = ThemeData.light(useMaterial3: false);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        final destructiveFuture = confirmDialog(
          hostContext,
          '确认删除',
          '确定删除吗？',
          isDestructive: true,
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(TextButton, '取消'),
          ),
          findsOneWidget,
        );
        final confirmBtn = tester.widget<FilledButton>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, '确定'),
          ),
        );
        expect(
          confirmBtn.style?.backgroundColor?.resolve(<WidgetState>{}),
          theme.colorScheme.error,
        );
        expect(
          confirmBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          theme.colorScheme.onError,
        );

        await tester.tap(find.widgetWithText(FilledButton, '确定'));
        await tester.pumpAndSettle();
        expect(await destructiveFuture, isTrue);
      },
    );

    testWidgets(
      'confirmCopy copies immediately without opening confirmDialog',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = (call.arguments as Map)['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => confirmCopy(context, '测试标题'),
                  child: const Text('Copy'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Copy'));
        await tester.pump();
        expect(find.byType(AlertDialog), findsNothing);
        expect(copiedText, '测试标题');
        expect(find.text('已复制到剪切板'), findsOneWidget);

        // Flush 2s default toast timer cleanly.
        await tester.pump(const Duration(seconds: 3));
        expect(find.text('已复制到剪切板'), findsNothing);
      },
    );

    testWidgets('confirmCopy skips Clipboard.setData when content is empty', (
      tester,
    ) async {
      var setDataCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              setDataCalls++;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => confirmCopy(context, ''),
                child: const Text('CopyEmpty'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('CopyEmpty'));
      await tester.pump();
      expect(setDataCalls, 0);
      expect(find.text('已复制到剪切板'), findsOneWidget);

      // Flush 2s default toast timer cleanly.
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('已复制到剪切板'), findsNothing);
    });

    testWidgets(
      'defaultToast positions at bottom, defaults to 2s, and respects reduce motion',
      (tester) async {
        // 1. Standard motion: bottom fade toast, 2s default duration.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => defaultToast(context, '底部提示'),
                  child: const Text('ShowToast'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('ShowToast'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final toastFinder = find.text('底部提示');
        expect(toastFinder, findsOneWidget);

        // Positioned in the lower half of the 600px viewport (bottom toast, not center).
        expect(tester.getCenter(toastFinder).dy, greaterThan(350));
        expect(
          find.ancestor(of: toastFinder, matching: find.byType(FadeTransition)),
          findsWidgets,
        );
        expect(
          find.ancestor(
            of: toastFinder,
            matching: find.byType(ScaleTransition),
          ),
          findsNothing,
        );

        // Still visible at 1s, dismissed after 2s default duration.
        await tester.pump(const Duration(seconds: 1));
        expect(toastFinder, findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1200));
        expect(toastFinder, findsNothing);

        // 2. Reduced motion: disables toast animations and preserves explicit duration override.
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () =>
                        defaultToast(context, '无动画提示', duration: 4),
                    child: const Text('ShowReducedToast'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('ShowReducedToast'));
        await tester.pump();
        final reducedFinder = find.text('无动画提示');
        expect(reducedFinder, findsOneWidget);
        expect(tester.getCenter(reducedFinder).dy, greaterThan(350));
        expect(
          find.ancestor(
            of: reducedFinder,
            matching: find.byType(FadeTransition),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: reducedFinder,
            matching: find.byType(ScaleTransition),
          ),
          findsNothing,
        );

        // Explicit 4s duration override is preserved.
        await tester.pump(const Duration(milliseconds: 2500));
        expect(reducedFinder, findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        expect(reducedFinder, findsNothing);
      },
    );
  });
}
