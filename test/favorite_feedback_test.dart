import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/favorite_feedback_button.dart';

void main() {
  testWidgets('favorite feedback keeps a stable footprint and announces state',
      (WidgetTester tester) async {
    var busy = true;
    var confirmed = false;

    Widget buildButton() {
      return FavoriteFeedbackButton(
        buttonKey: const Key('FAVORITE_FEEDBACK_ACTION'),
        tooltip: busy ? '正在加载收藏夹' : '已收藏（点击选择收藏夹）',
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        icon: busy
            ? const Icon(Icons.hourglass_top, key: Key('BUSY_ICON'))
            : const Icon(Icons.favorite, key: Key('CONFIRMED_ICON')),
        busy: busy,
        confirmed: confirmed,
        reduceMotion: true,
        onPressed: busy ? null : () {},
      );
    }

    Widget buildTestApp() => MaterialApp(
          home: Scaffold(
            body: Center(child: buildButton()),
          ),
        );

    await tester.pumpWidget(buildTestApp());
    final initialSize = tester.getSize(
      find.byKey(const Key('FAVORITE_FEEDBACK_ACTION')),
    );
    expect(initialSize, const Size(56, 56));
    expect(find.byKey(const Key('BUSY_ICON')), findsOneWidget);
    expect(find.bySemanticsLabel('正在加载收藏夹'), findsOneWidget);

    busy = false;
    confirmed = true;
    await tester.pumpWidget(buildTestApp());
    expect(find.byKey(const Key('CONFIRMED_ICON')), findsOneWidget);
    expect(find.bySemanticsLabel('已收藏（点击选择收藏夹）'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('FAVORITE_FEEDBACK_ACTION'))),
      initialSize,
    );
  });
}
