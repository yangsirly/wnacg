import 'dart:async';
import 'dart:io'
    show HttpClient, HttpOverrides, SecurityContext, SocketException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/images.dart';

const String _testHost = 'https://mirror.example.test';

class _RejectingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in widget test');
  }
}

class _PlatformClipboard {
  _PlatformClipboard({this.text});

  String? text;
  final List<String> writes = <String>[];
  int reads = 0;
  bool failWrites = false;
  bool failReads = false;

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          if (failWrites) {
            throw PlatformException(code: 'CLIPBOARD_WRITE_FAILED');
          }
          final args = call.arguments as Map<Object?, Object?>;
          writes.add(args['text']! as String);
          return null;
        case 'Clipboard.getData':
          reads++;
          if (failReads) {
            throw PlatformException(code: 'CLIPBOARD_READ_FAILED');
          }
          final current = text;
          if (current == null) {
            return null;
          }
          return <String, dynamic>{'text': current};
        case 'Clipboard.hasStrings':
          return <String, dynamic>{'value': text != null};
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
  }
}

class _FakeKv {
  final Map<String, String> values = <String, String>{};
  int writes = 0;

  Future<String?> read(String key) async => values[key];

  Future<void> write(String key, String value) async {
    writes++;
    values[key] = value;
  }

  ReadingListStore store() => ReadingListStore(read: read, write: write);
}

/// Captures routes pushed by [openReadingLists] without mounting the screen,
/// so the route wiring can be checked without touching the real storage.
class _RecordingNavigator extends Navigator {
  const _RecordingNavigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _RecordingNavigatorState();
}

class _RecordingNavigatorState extends NavigatorState {
  bool capturePushes = false;
  final List<Route<dynamic>> pushedRoutes = <Route<dynamic>>[];

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (!capturePushes) {
      return super.push<T>(route);
    }
    pushedRoutes.add(route);
    return Future<T?>.value();
  }
}

Future<void> _pumpListsScreen(
  WidgetTester tester, {
  required ReadingListStore store,
  bool showImport = false,
  ReadingListWorkOpener? openWork,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ReadingListsScreen(
        showImport: showImport,
        storeForTest: store,
        openWorkForTest: openWork,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectingHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  testWidgets(
    'copyReadingList encodes works and writes the mocked platform clipboard '
    'with safe success and encode-error feedback',
    (tester) async {
      final clipboard = _PlatformClipboard()..install();
      const works = <SharedWork>[
        SharedWork(id: 301, title: '作品甲'),
        SharedWork(id: 302, title: '作品乙'),
        SharedWork(id: 301, title: '重复项'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    key: const Key('COPY_VALID'),
                    onPressed: () => unawaited(copyReadingList(context, works)),
                    child: const Text('copy valid'),
                  ),
                  TextButton(
                    key: const Key('COPY_INVALID'),
                    onPressed: () => unawaited(
                      copyReadingList(
                        context,
                        const <SharedWork>[SharedWork(id: 0, title: 'bad')],
                      ),
                    ),
                    child: const Text('copy invalid'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);

      await tester.tap(find.byKey(const Key('COPY_VALID')));
      await tester.pumpAndSettle();
      expect(clipboard.writes, hasLength(1));
      expect(clipboard.writes.single, encodeReadingList(works));
      final decoded = decodeReadingList(clipboard.writes.single);
      expect(decoded.map((work) => work.id).toList(), [301, 302]);
      expect(decoded.map((work) => work.title).toList(), ['作品甲', '作品乙']);
      expect(find.text('已复制到剪贴板'), findsOneWidget);
      expect(clipboard.reads, 0);

      await tester.tap(find.byKey(const Key('COPY_INVALID')));
      await tester.pumpAndSettle();
      expect(clipboard.writes, hasLength(1));
      expect(find.text('编号无效'), findsOneWidget);
      expect(find.textContaining('WNACG1:'), findsNothing);
      expect(find.textContaining('FormatException'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'copyReadingList reports clipboard write failure safely without throwing',
    (tester) async {
      final clipboard = _PlatformClipboard()..install();
      clipboard.failWrites = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: const Key('COPY_FAIL'),
                onPressed: () => unawaited(
                  copyReadingList(
                    context,
                    const <SharedWork>[SharedWork(id: 7, title: '测试')],
                  ),
                ),
                child: const Text('copy'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('COPY_FAIL')));
      await tester.pumpAndSettle();
      expect(clipboard.writes, isEmpty);
      expect(clipboard.reads, 0);
      expect(find.text('复制失败，请重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'openReadingLists opens the local home and shows the import form only '
    'when requested',
    (tester) async {
      final clipboard = _PlatformClipboard()..install();
      final routeNavKey = GlobalKey<_RecordingNavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          home: _RecordingNavigator(
            key: routeNavKey,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) => Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    children: [
                      TextButton(
                        key: const Key('OPEN_HOME'),
                        onPressed: () => unawaited(openReadingLists(context)),
                        child: const Text('home'),
                      ),
                      TextButton(
                        key: const Key('OPEN_IMPORT'),
                        onPressed: () => unawaited(
                          openReadingLists(context, showImport: true),
                        ),
                        child: const Text('import'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      routeNavKey.currentState!.capturePushes = true;

      final routeProbeContext = tester.element(
        find.byKey(const Key('OPEN_HOME')),
      );
      await tester.tap(find.byKey(const Key('OPEN_HOME')));
      await tester.pump();
      final homeRoute =
          routeNavKey.currentState!.pushedRoutes.single
              as MaterialPageRoute<void>;
      final homePage = homeRoute.builder(routeProbeContext);
      expect(homePage, isA<ReadingListsScreen>());
      expect((homePage as ReadingListsScreen).showImport, isFalse);
      expect(clipboard.reads, 0);

      routeNavKey.currentState!.pushedRoutes.clear();
      await tester.tap(find.byKey(const Key('OPEN_IMPORT')));
      await tester.pump();
      final importRoute =
          routeNavKey.currentState!.pushedRoutes.single
              as MaterialPageRoute<void>;
      final importPage = importRoute.builder(routeProbeContext);
      expect(importPage, isA<ReadingListsScreen>());
      expect((importPage as ReadingListsScreen).showImport, isTrue);
      expect(clipboard.reads, 0);

      final kv = _FakeKv();
      final store = kv.store();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    key: const Key('OPEN_HOME'),
                    onPressed: () => unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => ReadingListsScreen(
                            storeForTest: store,
                          ),
                        ),
                      ),
                    ),
                    child: const Text('home'),
                  ),
                  TextButton(
                    key: const Key('OPEN_IMPORT'),
                    onPressed: () => unawaited(
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => ReadingListsScreen(
                            showImport: true,
                            storeForTest: store,
                          ),
                        ),
                      ),
                    ),
                    child: const Text('import'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('OPEN_HOME')));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListScreenKey), findsOneWidget);
      expect(find.byKey(readingListImportFieldKey), findsNothing);
      expect(find.byKey(readingListImportButtonKey), findsOneWidget);
      expect(clipboard.reads, 0);
      expect(kv.writes, 0);

      await tester.tap(find.byKey(readingListImportButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      expect(clipboard.reads, 0);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(readingListScreenKey), findsNothing);

      await tester.tap(find.byKey(const Key('OPEN_IMPORT')));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListScreenKey), findsOneWidget);
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      expect(find.byType(ComicInfoScreen), findsNothing);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);
      expect(kv.writes, 0);
      expect(kv.values, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'no implicit clipboard read on open, resume, manual entry, or returning '
    'from a saved list; manual preview keeps order and does not open details',
    (tester) async {
      final clipboard = _PlatformClipboard(
        text: encodeReadingList(
          const <SharedWork>[SharedWork(id: 999, title: '剪贴板内容')],
        ),
      )..install();
      final kv = _FakeKv();
      final store = kv.store();
      final seeded = await store.save(
        const <SharedWork>[SharedWork(id: 900, title: '已存作品')],
        name: '本地清单',
      );
      kv.writes = 0;

      await _pumpListsScreen(tester, store: store);
      expect(find.byKey(readingListSavedCardKey(seeded.id)), findsOneWidget);
      expect(clipboard.reads, 0);
      expect(kv.writes, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(clipboard.reads, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(clipboard.reads, 0);

      await _tap(tester, find.byKey(readingListViewSavedKey(seeded.id)));
      expect(find.text('已存作品'), findsOneWidget);
      expect(clipboard.reads, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(clipboard.reads, 0);

      await _tap(tester, find.byKey(readingListImportButtonKey));
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      const works = <SharedWork>[
        SharedWork(id: 111, title: '预览甲'),
        SharedWork(id: 222, title: '预览乙'),
      ];
      await tester.enterText(
        find.byKey(readingListImportFieldKey),
        encodeReadingList(works),
      );
      await _tap(tester, find.byKey(readingListPasteAndViewKey));

      expect(clipboard.reads, 0);
      expect(find.text('本地预览：2 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(111)), findsOneWidget);
      expect(find.byKey(readingListWorkKey(222)), findsOneWidget);
      final firstTop = tester.getTopLeft(find.byKey(readingListWorkKey(111))).dy;
      final secondTop = tester
          .getTopLeft(find.byKey(readingListWorkKey(222)))
          .dy;
      expect(firstTop, lessThan(secondTop));
      expect(find.byType(ComicInfoScreen), findsNothing);
      expect(kv.writes, 0);
      expect(clipboard.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit paste previews in order without persistence until save; copy '
    'and save use the real codec and injected KV',
    (tester) async {
      const works = <SharedWork>[
        SharedWork(id: 401, title: '作品 一 😀'),
        SharedWork(id: 402, title: '<b>纯文本</b>'),
      ];
      final payload = encodeReadingList(works);
      final clipboard = _PlatformClipboard(text: payload)..install();
      final kv = _FakeKv();
      final store = kv.store();

      await _pumpListsScreen(tester, store: store, showImport: true);
      expect(clipboard.reads, 0);
      expect(find.text('还没有保存的清单'), findsOneWidget);
      expect(find.text('本地预览：2 部作品'), findsNothing);

      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 1);
      final field = tester.widget<TextField>(
        find.byKey(readingListImportFieldKey),
      );
      expect(field.controller?.text, payload);
      expect(field.controller?.selection.baseOffset, payload.length);
      expect(find.text('本地预览：2 部作品'), findsOneWidget);
      expect(find.text(works[0].title), findsOneWidget);
      expect(find.text(works[1].title), findsOneWidget);
      final firstTop = tester.getTopLeft(find.byKey(readingListWorkKey(401))).dy;
      final secondTop = tester
          .getTopLeft(find.byKey(readingListWorkKey(402)))
          .dy;
      expect(firstTop, lessThan(secondTop));
      expect(find.byType(ComicInfoScreen), findsNothing);
      expect(kv.writes, 0);
      expect(kv.values, isEmpty);
      expect(clipboard.writes, isEmpty);

      await _tap(tester, find.byKey(readingListCopyPreviewKey));
      expect(clipboard.writes, [payload]);
      expect(clipboard.reads, 1);
      expect(find.text('已复制到剪贴板'), findsOneWidget);
      expect(kv.writes, 0);
      expect(find.text('还没有保存的清单'), findsOneWidget);

      await _tap(tester, find.byKey(readingListSavePreviewKey));
      expect(kv.writes, 1);
      expect(kv.values.keys, [ReadingListStore.storageKey]);
      final saved = (await store.load()).single;
      expect(saved.name, '阅读列表 1');
      expect(saved.works.map((work) => work.id).toList(), [401, 402]);
      expect(saved.works.map((work) => work.title).toList(), [
        works[0].title,
        works[1].title,
      ]);
      expect(find.byKey(readingListSavedCardKey(saved.id)), findsOneWidget);
      expect(find.text('已保存的清单（1）'), findsOneWidget);
      expect(find.text('还没有保存的清单'), findsNothing);
      final saveButton = tester.widget<FilledButton>(
        find.byKey(readingListSavePreviewKey),
      );
      expect(saveButton.onPressed, isNull);
      expect(find.text('已保存到我的清单'), findsWidgets);
      expect(clipboard.reads, 1);
      expect(find.byType(ComicInfoScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'invalid text, empty clipboard, and clipboard read failure show safe '
    'feedback without preview or writes',
    (tester) async {
      final clipboard = _PlatformClipboard()..install();
      final kv = _FakeKv();
      final store = kv.store();
      await _pumpListsScreen(tester, store: store, showImport: true);
      final fieldFinder = find.byKey(readingListImportFieldKey);

      await tester.enterText(fieldFinder, 'WNACG1:!!!!');
      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 0);
      expect(find.text('分享内容无效'), findsOneWidget);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(kv.writes, 0);

      await tester.enterText(fieldFinder, 'WNACG2:W10=');
      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 0);
      expect(find.text('版本不支持'), findsOneWidget);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(kv.writes, 0);

      await tester.enterText(fieldFinder, '   ');
      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 1);
      expect(find.text('剪贴板为空，请手动粘贴'), findsOneWidget);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(kv.writes, 0);

      clipboard.failReads = true;
      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 2);
      expect(find.text('无法读取剪贴板，请手动粘贴'), findsOneWidget);
      expect(find.textContaining('本地预览：'), findsNothing);
      expect(kv.writes, 0);
      expect(clipboard.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saved list opens locally, copies with the real codec, and deletes only '
    'after explicit confirmation',
    (tester) async {
      final clipboard = _PlatformClipboard()..install();
      final kv = _FakeKv();
      final store = kv.store();
      const works = <SharedWork>[
        SharedWork(id: 601, title: '清单甲'),
        SharedWork(id: 602, title: '清单乙'),
      ];
      final seeded = await store.save(works, name: '我的清单');
      kv.writes = 0;
      final opened = <String>[];

      await _pumpListsScreen(
        tester,
        store: store,
        openWork: (context, work) {
          opened.add('${work.id}:${work.title}');
        },
      );
      expect(find.byKey(readingListSavedCardKey(seeded.id)), findsOneWidget);
      expect(find.text('已保存的清单（1）'), findsOneWidget);
      expect(find.byKey(readingListImportFieldKey), findsNothing);
      expect(clipboard.reads, 0);

      await _tap(tester, find.byKey(readingListViewSavedKey(seeded.id)));
      expect(opened, isEmpty);
      expect(find.text('清单甲'), findsOneWidget);
      expect(find.text('清单乙'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(
        tester.getTopLeft(find.byKey(readingListWorkKey(601))).dy,
        lessThan(tester.getTopLeft(find.byKey(readingListWorkKey(602))).dy),
      );
      await tester.tap(find.byKey(readingListWorkKey(601)));
      await tester.pumpAndSettle();
      expect(opened, ['601:清单甲']);
      expect(clipboard.reads, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await _tap(tester, find.byKey(readingListCopySavedKey(seeded.id)));
      expect(clipboard.writes, [encodeReadingList(works)]);
      expect(clipboard.reads, 0);
      expect(kv.writes, 0);

      await _tap(tester, find.byKey(readingListDeleteSavedKey(seeded.id)));
      expect(find.text('删除阅读清单？'), findsOneWidget);
      expect(find.textContaining('仅从本机删除「我的清单」'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('删除阅读清单？'), findsNothing);
      expect(find.byKey(readingListSavedCardKey(seeded.id)), findsOneWidget);
      expect((await store.load()).single.id, seeded.id);
      expect(kv.writes, 0);

      await _tap(tester, find.byKey(readingListDeleteSavedKey(seeded.id)));
      await tester.tap(find.byKey(readingListConfirmDeleteKey));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListSavedCardKey(seeded.id)), findsNothing);
      expect(find.text('还没有保存的清单'), findsOneWidget);
      expect(await store.load(), isEmpty);
      expect(kv.writes, 1);
      expect(find.text('已从我的清单删除'), findsOneWidget);
      expect(clipboard.reads, 0);
      expect(clipboard.writes, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'tapping a preview work opens the real ComicInfoScreen; paste itself '
    'makes no remote request',
    (tester) async {
      host_config.host = _testHost;
      final siteRequests = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          siteRequests.add(request.url.path);
          throw const SocketException('Offline test');
        }),
      );
      addTearDown(() {
        site.setSiteHttpClient(null);
        site.closeSiteHttpClient();
        clearResolvedImageMemoryCache();
      });
      final clipboard = _PlatformClipboard(
        text: encodeReadingList(const <SharedWork>[
          SharedWork(id: 501, title: '真实详情作品'),
        ]),
      )..install();
      final kv = _FakeKv();
      final store = kv.store();

      await _pumpListsScreen(tester, store: store, showImport: true);
      expect(siteRequests, isEmpty);
      expect(find.byType(ComicInfoScreen), findsNothing);

      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(siteRequests, isEmpty);
      expect(find.byType(ComicInfoScreen), findsNothing);
      expect(find.byKey(readingListWorkKey(501)), findsOneWidget);
      expect(clipboard.reads, 1);

      await tester.tap(find.byKey(readingListWorkKey(501)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();

      expect(find.byType(ComicInfoScreen), findsOneWidget);
      final screen = tester.widget<ComicInfoScreen>(
        find.byType(ComicInfoScreen),
      );
      expect(screen.comicSimple.id, 501);
      expect(screen.comicSimple.title, '真实详情作品');
      expect(screen.comicSimple.cover, '');
      expect(screen.comicSimple.favouriteId, 0);
      expect(siteRequests, ['/photos-index-aid-501.html']);
      expect(clipboard.reads, 1);
      expect(kv.writes, 0);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'import form, preview, and saved lists fit 320px width without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final clipboard = _PlatformClipboard(
        text: encodeReadingList(
          const <SharedWork>[
            SharedWork(id: 801, title: '一个用于窄屏换行检查的较长作品标题'),
          ],
        ),
      )..install();
      final kv = _FakeKv();
      final store = kv.store();
      final seeded = await store.save(
        const <SharedWork>[SharedWork(id: 700, title: '预设本地作品')],
        name: '窄屏预设清单',
      );
      kv.writes = 0;

      await _pumpListsScreen(tester, store: store, showImport: true);
      expect(tester.takeException(), isNull);
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      expect(find.byKey(readingListSavedCardKey(seeded.id)), findsOneWidget);

      Future<void> revealByUserScroll(Finder target, Offset step) async {
        for (var i = 0; i < 16; i++) {
          await tester.pumpAndSettle();
          if (target.hitTestable().evaluate().isNotEmpty) {
            return;
          }
          await tester.dragFrom(const Offset(4, 280), step);
          await tester.pumpAndSettle();
        }
        expect(target.hitTestable(), findsOneWidget);
      }

      await _tap(tester, find.byKey(readingListPasteAndViewKey));
      expect(clipboard.reads, 1);
      expect(tester.takeException(), isNull);
      final previewWork = find.byKey(readingListWorkKey(801));
      await revealByUserScroll(previewWork, const Offset(0, -100));
      expect(tester.takeException(), isNull);
      expect(find.byKey(readingListWorkKey(801)), findsOneWidget);
      expect(previewWork.hitTestable(), findsOneWidget);
      expect(kv.writes, 0);

      final saveButton = find.byKey(readingListSavePreviewKey);
      await revealByUserScroll(saveButton, const Offset(0, 100));
      expect(saveButton.hitTestable(), findsOneWidget);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(kv.writes, 1);
      expect((await store.load()).length, 2);
      final savedCountHeader = find.text('已保存的清单（2）');
      await revealByUserScroll(savedCountHeader, const Offset(0, -100));
      expect(savedCountHeader, findsOneWidget);
      expect(savedCountHeader.hitTestable(), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ReadingListsScreen), findsOneWidget);
      expect(clipboard.reads, 1);
    },
  );
}
