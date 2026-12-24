import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/commons.dart';

void main() {
  Widget buildHost({
    required Future<void> Function(BuildContext context) onOpen,
    bool disableAnimations = false,
  }) {
    return MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => onOpen(context),
              child: const Text('打开选择器'),
            ),
          ),
        ),
      ),
    );
  }

  group('shared picker dialogs', () {
    testWidgets(
      'chooseEntity highlights currentValue, renders tips, returns selection, and supports Cancel',
      (tester) async {
        Entity<String>? result;
        await tester.pumpWidget(
          buildHost(
            onOpen: (context) async {
              result = await chooseEntity<String>(
                context,
                '选择刷新率',
                <Entity<String>>[
                  Entity('60 Hz', 'hz:60'),
                  Entity('120 Hz', 'hz:120'),
                  Entity('144 Hz', 'hz:144'),
                ],
                currentValue: 'hz:120',
                tips: '提示：仅用于测试',
              );
            },
          ),
        );

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('选择刷新率'), findsOneWidget);
        expect(find.text('提示：仅用于测试'), findsOneWidget);
        expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);

        final tiles = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .toList();
        expect(tiles.length, 3);
        expect(tiles[0].selected, isFalse);
        expect(tiles[0].trailing, isNull);
        expect(tiles[1].selected, isTrue);
        expect(tiles[1].trailing, isA<Icon>());
        expect((tiles[1].trailing as Icon).icon, Icons.check);
        expect(tiles[2].selected, isFalse);
        expect(tiles[2].trailing, isNull);

        await tester.tap(find.widgetWithText(TextButton, '取消'));
        await tester.pumpAndSettle();
        expect(result, isNull);
        expect(find.byType(AlertDialog), findsNothing);

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('144 Hz'));
        await tester.pumpAndSettle();
        expect(result?.value, 'hz:144');
      },
    );

    testWidgets(
      'chooseMapDialog highlights currentValue, supports Cancel, and respects reduced motion',
      (tester) async {
        String? result = 'initial';
        await tester.pumpWidget(
          buildHost(
            disableAnimations: true,
            onOpen: (context) async {
              result = await chooseMapDialog<String>(
                context,
                title: '选择主题',
                values: const <String, String>{
                  '默认黑白': 'monochrome',
                  '经典浅色': 'origin',
                  '樱花粉': 'pink',
                },
                currentValue: 'monochrome',
              );
            },
          ),
        );

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          ModalRoute.of(
            tester.element(find.byType(AlertDialog)),
          )!.transitionDuration,
          Duration.zero,
        );

        final checkIcons = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byIcon(Icons.check),
        );
        expect(checkIcons, findsOneWidget);

        await tester.tap(find.widgetWithText(TextButton, '取消'));
        await tester.pumpAndSettle();
        expect(result, isNull);

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('樱花粉'));
        await tester.pumpAndSettle();
        expect(result, 'pink');
      },
    );

    testWidgets(
      'chooseListDialog omits checkmarks when currentValue is null and shows checkmark when provided',
      (tester) async {
        String? actionResult;
        await tester.pumpWidget(
          buildHost(
            disableAnimations: true,
            onOpen: (context) async {
              actionResult = await chooseListDialog<String>(
                context,
                title: '账号会话',
                values: const <String>['我的主页', '重新登录', '退出登录'],
                tips: '无选中态菜单',
              );
            },
          ),
        );

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.byIcon(Icons.check), findsNothing);
        expect(find.text('无选中态菜单'), findsOneWidget);
        expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
        expect(
          ModalRoute.of(
            tester.element(find.byType(AlertDialog)),
          )!.transitionDuration,
          Duration.zero,
        );

        await tester.tap(find.text('重新登录'));
        await tester.pumpAndSettle();
        expect(actionResult, '重新登录');

        int? countResult;
        await tester.pumpWidget(
          buildHost(
            onOpen: (context) async {
              countResult = await chooseListDialog<int>(
                context,
                title: '分页每行漫画数',
                values: const <int>[1, 2, 3],
                currentValue: 2,
              );
            },
          ),
        );

        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.check), findsOneWidget);
        final tiles = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .toList();
        expect(tiles[1].selected, isTrue);
        await tester.tap(find.text('3'));
        await tester.pumpAndSettle();
        expect(countResult, 3);
      },
    );
  });
}
