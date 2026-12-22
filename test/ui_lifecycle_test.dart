import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/configs/custom_theme.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/components/favorite_feedback_button.dart';
import 'package:wnacg/screens/custom_theme_edit_screen.dart';

void main() {
  group('displayTextInputDialog', () {
    testWidgets('preserves initial value, returns edit, cancels to null',
        (tester) async {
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
      await tester.tap(find.text('确认'));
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
      await tester.tap(find.text('确认'));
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
          matching: find.text('确认'),
        ),
      );
      await tester.pumpAndSettle();
      expect(await innerFuture, 'inner-edited');

      // Outer dialog keeps its own text undisturbed.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(AlertDialog, 'Outer'),
          matching: find.text('确认'),
        ),
      );
      await tester.pumpAndSettle();
      expect(await outerFuture, 'outer-edited');
    });
  });

  group('ContentLoading', () {
    testWidgets('renders inside unbounded ListView without layout error',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: const [ContentLoading(label: '加载中')],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('加载中'), findsOneWidget);
    });

    testWidgets('renders on narrow width with large text scale without overflow',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(2.0),
            ),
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
    });
  });

  group('FavoriteFeedbackButton', () {
    testWidgets('animates with reduceMotion false without listener errors',
        (tester) async {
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

  group('CustomThemeEditScreen', () {
    testWidgets('unmounting before color picker returns does not throw',
        (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final theme = CustomTheme(
        id: 't1',
        name: 'Test',
        isDark: false,
        colors: const CustomThemeColors(
          primary: Colors.blue,
          scaffoldBackground: Colors.white,
          cardColor: Colors.white,
          appBarColor: Colors.blue,
          appBarForeground: Colors.white,
          bottomNavBackground: Colors.white,
          bottomNavSelected: Colors.blue,
          bottomNavUnselected: Colors.grey,
          dividerColor: Colors.black12,
        ),
      );
      final editRoute = MaterialPageRoute<bool>(
        builder: (_) => CustomThemeEditScreen(theme: theme),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('Root')),
        ),
      );
      navKey.currentState!.push(editRoute);
      await tester.pumpAndSettle();

      // Open the color picker for the first color tile.
      await tester.tap(find.byType(ListTile).at(2));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      // Remove the underlying edit screen while the dialog stays open.
      navKey.currentState!.removeRoute(editRoute);
      await tester.pump();

      // Confirm the color picker dialog after edit screen is unmounted.
      final actions = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(MaterialButton),
      );
      await tester.tap(actions.last);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
