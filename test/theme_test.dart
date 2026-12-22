import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/custom_theme.dart';
import 'package:wnacg/configs/themes.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_explicit_pink_');
    await initStorage(root: root.path);
    await writeProperty('theme.light', 'pink');
    await initTheme();
  });

  tearDown(() async {
    await closeStorage();
    await root.delete(recursive: true);
  });

  testWidgets('pink titles stay white and dividers stay hairline', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: Scaffold(
          appBar: AppBar(title: const Text('标题')),
          body: const Column(children: [Divider(), Text('正文')]),
        ),
      ),
    );

    final title = tester.widget<RichText>(
      find.descendant(of: find.text('标题'), matching: find.byType(RichText)),
    );
    expect(title.text.style?.color, Colors.white);

    final context = tester.element(find.byType(Divider));
    final side = Divider.createBorderSide(context);
    expect(Theme.of(context).useMaterial3, isFalse);
    expect(side.width, 0);
    expect(side.color, Colors.grey.shade200);
  });

  test('dark custom theme uses dark colorScheme defaults and keeps custom colors',
      () {
    const customPrimary = Color(0xFF33AAFF);
    const customScaffold = Color(0xFF101216);
    const customCard = Color(0xFF1A1E24);
    const customAppBar = Color(0xFF151920);
    const customAppBarFg = Color(0xFFEAEFF5);
    const customBottomBg = Color(0xFF12151A);
    const customBottomSel = Color(0xFF55CCFF);
    const customBottomUnsel = Color(0xFF8892A0);
    const customDivider = Color(0xFF2B313B);

    final theme = CustomTheme(
      id: 'dark-custom',
      name: 'Dark Custom',
      isDark: true,
      colors: const CustomThemeColors(
        primary: customPrimary,
        scaffoldBackground: customScaffold,
        cardColor: customCard,
        appBarColor: customAppBar,
        appBarForeground: customAppBarFg,
        bottomNavBackground: customBottomBg,
        bottomNavSelected: customBottomSel,
        bottomNavUnselected: customBottomUnsel,
        dividerColor: customDivider,
      ),
    );

    final built = buildCustomThemeData(theme, ThemeData.light());
    expect(built.brightness, Brightness.dark);
    expect(built.colorScheme.brightness, Brightness.dark);
    expect(built.colorScheme.onSurface, ColorScheme.dark().onSurface);
    expect(built.colorScheme.primary, customPrimary);
    expect(built.colorScheme.secondary, customPrimary);
    expect(built.colorScheme.surface, customCard);
    expect(built.scaffoldBackgroundColor, customScaffold);
    expect(built.cardColor, customCard);
    expect(built.appBarTheme.backgroundColor, customAppBar);
    expect(built.appBarTheme.foregroundColor, customAppBarFg);
    expect(built.dividerColor, customDivider);
  });
}
