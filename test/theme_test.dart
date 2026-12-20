import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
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
}
