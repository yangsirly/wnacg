import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';

const _tagKey = Key('synthetic detail tag');
const _rawTag = '标签';
const _label = '標籤';

class _NoHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Network is not allowed for this fixture');
  }
}

class _Clipboard {
  final writes = <Object?>[];
  final searches = <String>[];
  Future<void>? completion;
  String? contents;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'Clipboard.setData':
        final label = (call.arguments as Map<Object?, Object?>)['text'];
        writes.add(label);
        await completion;
        contents = label as String;
        return null;
      case 'Clipboard.getData':
        return {'text': contents};
      default:
        throw MissingPluginException(
          'Unexpected platform call: ${call.method}',
        );
    }
  }

  Widget build() {
    return MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => ComicDetailTagChip(
              key: _tagKey,
              tag: _rawTag,
              label: _label,
              onSearch: (rawTag) {
                searches.add(rawTag);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(body: Text('结果:$rawTag')),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

void _guarded(
  String name,
  Future<void> Function(WidgetTester tester, _Clipboard fixture) verify,
) {
  testWidgets(name, (tester) async {
    final guard = _NoHttp();
    final fixture = _Clipboard();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      fixture.handle,
    );
    try {
      await HttpOverrides.runWithHttpOverrides(() async {
        expect(HttpOverrides.current, same(guard));
        await tester.pumpWidget(fixture.build());
        await verify(tester, fixture);
      }, guard);
    } finally {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      expect(guard.attempts, 0);
    }
  });
}

void main() {
  final tag = find.byKey(_tagKey);

  _guarded('tag exposes tap and long-press and searches only the raw tag', (
    tester,
    fixture,
  ) async {
    final gesture = find.descendant(
      of: tag,
      matching: find.byType(GestureDetector),
    );
    final data = tester.getSemantics(gesture).getSemanticsData();
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.hasAction(SemanticsAction.longPress), isTrue);
    expect(find.text(_label), findsOneWidget);
    await tester.tap(tag);
    await tester.pumpAndSettle();
    expect(fixture.searches, [_rawTag]);
    expect(find.text('结果:$_rawTag'), findsOneWidget);
    expect(fixture.writes, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  _guarded('long press copies only the displayed text, then confirms', (
    tester,
    fixture,
  ) async {
    final completed = Completer<void>();
    fixture.completion = completed.future;
    await tester.longPress(tag);
    await tester.pump();
    expect(fixture.writes, [_label]);
    expect(fixture.searches, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    completed.complete();
    await tester.pumpAndSettle();
    final copied = await Clipboard.getData(Clipboard.kTextPlain);
    expect(copied?.text, _label);
    expect(find.text('已复制标签'), findsOneWidget);
  });

  _guarded('canceled pointer neither copies nor searches', (
    tester,
    fixture,
  ) async {
    final finger = await tester.startGesture(tester.getCenter(tag));
    await tester.pump(const Duration(milliseconds: 100));
    await finger.cancel();
    await tester.pump(kLongPressTimeout);
    expect(fixture.searches, isEmpty);
    expect(fixture.writes, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  _guarded('clipboard failure does not claim success or search', (
    tester,
    fixture,
  ) async {
    final completed = Completer<void>();
    fixture.completion = completed.future;
    await tester.longPress(tag);
    await tester.pump();
    completed.completeError(PlatformException(code: 'unavailable'));
    await tester.pumpAndSettle();
    expect(fixture.writes, [_label]);
    expect(fixture.contents, isNull);
    expect(find.text('无法复制标签'), findsOneWidget);
    expect(find.text('已复制标签'), findsNothing);
    expect(fixture.searches, isEmpty);
  });

  _guarded('a pending clipboard completion cannot notify a covered route', (
    tester,
    fixture,
  ) async {
    final completed = Completer<void>();
    fixture.completion = completed.future;
    await tester.longPress(tag);
    await tester.pump();
    await tester.tap(tag);
    await tester.pumpAndSettle();
    expect(find.text('结果:$_rawTag'), findsOneWidget);
    expect(tag.hitTestable(), findsNothing);
    completed.complete();
    await tester.pumpAndSettle();
    expect(fixture.writes, [_label]);
    expect(fixture.searches, [_rawTag]);
    expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(tag.hitTestable(), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  _guarded('a pending clipboard completion cannot notify a removed tag', (
    tester,
    fixture,
  ) async {
    final completed = Completer<void>();
    fixture.completion = completed.future;
    await tester.longPress(tag);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    completed.complete();
    await tester.pump();
    expect(fixture.writes, [_label]);
    expect(find.byType(SnackBar), findsNothing);
    expect(fixture.searches, isEmpty);
  });

  testWidgets(
    'long-press action sheet shows clear scope subtitles for all three exclusion actions',
    (tester) async {
      final excluded = <String>[];
      final templated = <String>[];
      final preferred = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: ComicDetailTagChip(
                key: _tagKey,
                tag: _rawTag,
                label: _label,
                onSearch: (_) {},
                onExcludeTag: excluded.add,
                onAddToExclusionTemplate: templated.add,
                onExcludeInPreferences: preferred.add,
              ),
            ),
          ),
        ),
      );

      await tester.longPress(find.byKey(_tagKey));
      await tester.pumpAndSettle();

      expect(find.byKey(comicDetailTagSheetKey), findsOneWidget);
      expect(find.byKey(comicDetailTagSheetExcludeKey), findsOneWidget);
      expect(find.text('仅在本次搜索结果中排除'), findsOneWidget);
      expect(find.byKey(comicDetailTagSheetAddTemplateKey), findsOneWidget);
      expect(find.text('保存到本地快捷模板，供搜索时复用'), findsOneWidget);
      expect(
        find.byKey(comicDetailTagSheetExcludeRecommendKey),
        findsOneWidget,
      );
      expect(find.text('全局隐藏，自动生效于发现与搜索列表'), findsOneWidget);

      await tester.tap(find.byKey(comicDetailTagSheetExcludeKey));
      await tester.pumpAndSettle();
      expect(excluded, [_rawTag]);
    },
  );
}
