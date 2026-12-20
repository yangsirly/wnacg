import 'dart:async';
import 'dart:io'
    show HttpClient, HttpOverrides, SecurityContext, SocketException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart'
    show
        readingListImportButtonKey,
        readingListImportFieldKey,
        readingListPasteAndViewKey,
        readingListSavedCardKey,
        readingListScreenKey,
        readingListViewSavedKey,
        readingListWorkKey;
import 'package:wnacg/lab/share/shelf_lists.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';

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

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          final args = call.arguments as Map<Object?, Object?>;
          writes.add(args['text']! as String);
          return null;
        case 'Clipboard.getData':
          reads++;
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

Widget _extractRoutePage(Route<dynamic> route, BuildContext context) {
  if (route is MaterialPageRoute<dynamic>) {
    return route.builder(context);
  }
  if (route is PageRouteBuilder<dynamic>) {
    return route.pageBuilder(
      context,
      kAlwaysCompleteAnimation,
      kAlwaysDismissedAnimation,
    );
  }
  fail('Unexpected route type: ${route.runtimeType}');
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
    'openShelfLists routes to ReadingListsScreen and respects low motion without clipboard reads',
    (tester) async {
      final clipboard = _PlatformClipboard(text: 'WNACG1:W10=')..install();
      final navKey = GlobalKey<_RecordingNavigatorState>();

      Future<void> pumpLauncher({required bool disableAnimations}) async {
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: disableAnimations,
              ),
              child: child!,
            ),
            home: _RecordingNavigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (context) => Scaffold(
                  body: Column(
                    children: [
                      TextButton(
                        key: const Key('OPEN_DEFAULT'),
                        onPressed: () => unawaited(openShelfLists(context)),
                        child: const Text('default'),
                      ),
                      TextButton(
                        key: const Key('OPEN_IMPORT'),
                        onPressed: () => unawaited(
                          openShelfLists(context, showImport: true),
                        ),
                        child: const Text('import'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        navKey.currentState!.capturePushes = true;
      }

      await pumpLauncher(disableAnimations: false);
      final probeContext = tester.element(find.byKey(const Key('OPEN_DEFAULT')));

      await tester.tap(find.byKey(const Key('OPEN_DEFAULT')));
      await tester.pump();
      final defaultRoute = navKey.currentState!.pushedRoutes.single;
      expect(defaultRoute, isA<MaterialPageRoute<void>>());
      final defaultPage = _extractRoutePage(defaultRoute, probeContext);
      expect(defaultPage, isA<ReadingListsScreen>());
      expect((defaultPage as ReadingListsScreen).showImport, isFalse);

      navKey.currentState!.pushedRoutes.clear();
      await tester.tap(find.byKey(const Key('OPEN_IMPORT')));
      await tester.pump();
      final importRoute = navKey.currentState!.pushedRoutes.single;
      final importPage = _extractRoutePage(importRoute, probeContext);
      expect(importPage, isA<ReadingListsScreen>());
      expect((importPage as ReadingListsScreen).showImport, isTrue);

      await pumpLauncher(disableAnimations: true);
      navKey.currentState!.pushedRoutes.clear();
      final lowMotionContext = tester.element(
        find.byKey(const Key('OPEN_DEFAULT')),
      );
      await tester.tap(find.byKey(const Key('OPEN_DEFAULT')));
      await tester.pump();
      final lowMotionRoute = navKey.currentState!.pushedRoutes.single;
      expect(lowMotionRoute, isA<PageRouteBuilder<void>>());
      final pageRoute = lowMotionRoute as PageRouteBuilder<void>;
      expect(pageRoute.transitionDuration, Duration.zero);
      expect(pageRoute.reverseTransitionDuration, Duration.zero);
      final lowMotionPage = _extractRoutePage(pageRoute, lowMotionContext);
      expect(lowMotionPage, isA<ReadingListsScreen>());
      expect((lowMotionPage as ReadingListsScreen).showImport, isFalse);

      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '我的清单 pins 稍后再看 first and 标签整理 second, keeps saved lists accessible, and reads clipboard only on explicit paste',
    (tester) async {
      final clipboardPayload = encodeReadingList(const <SharedWork>[
        SharedWork(id: 4899, title: '剪贴板作品'),
      ]);
      final clipboard = _PlatformClipboard(text: clipboardPayload)..install();
      final kv = _FakeKv();
      final store = kv.store();
      final saved = await store.save(const <SharedWork>[
        SharedWork(id: 4801, title: '已存作品甲'),
        SharedWork(id: 4802, title: '已存作品乙'),
      ], name: '周末合集');
      kv.writes = 0;
      final openedWorks = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            storeForTest: store,
            openWorkForTest: (context, work) {
              openedWorks.add('${work.id}:${work.title}');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(readingListScreenKey), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('我的清单')),
        findsOneWidget,
      );

      final readLater = find.byKey(shelfListsReadLaterEntryKey);
      final tags = find.byKey(shelfListsTagsEntryKey);
      final importButton = find.byKey(readingListImportButtonKey);
      final savedCard = find.byKey(readingListSavedCardKey(saved.id));

      expect(readLater, findsOneWidget);
      expect(
        find.descendant(of: readLater, matching: find.text('稍后再看')),
        findsOneWidget,
      );
      expect(tags, findsOneWidget);
      expect(
        find.descendant(of: tags, matching: find.text('标签整理')),
        findsOneWidget,
      );
      expect(importButton, findsOneWidget);
      expect(find.byKey(readingListImportFieldKey), findsNothing);
      expect(savedCard, findsOneWidget);
      expect(find.text('已保存的清单（1）'), findsOneWidget);
      expect(find.text('周末合集'), findsOneWidget);

      final readLaterTop = tester.getTopLeft(readLater).dy;
      final tagsTop = tester.getTopLeft(tags).dy;
      final importTop = tester.getTopLeft(importButton).dy;
      final savedTop = tester.getTopLeft(savedCard).dy;
      expect(readLaterTop, lessThan(tagsTop));
      expect(tagsTop, lessThan(importTop));
      expect(importTop, lessThan(savedTop));
      expect(clipboard.reads, 0);
      expect(kv.writes, 0);

      // Saved lists remain accessible and respect back navigation.
      final viewButton = find.byKey(readingListViewSavedKey(saved.id));
      await tester.ensureVisible(viewButton);
      await tester.pumpAndSettle();
      await tester.tap(viewButton);
      await tester.pumpAndSettle();

      expect(find.text('已存作品甲'), findsOneWidget);
      expect(find.text('已存作品乙'), findsOneWidget);
      await tester.tap(find.byKey(readingListWorkKey(4801)));
      await tester.pumpAndSettle();
      expect(openedWorks, <String>['4801:已存作品甲']);
      expect(clipboard.reads, 0);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(readingListScreenKey), findsOneWidget);
      expect(find.byKey(readingListSavedCardKey(saved.id)), findsOneWidget);
      expect(clipboard.reads, 0);

      // Expanding the import card still does not read the clipboard.
      await tester.ensureVisible(importButton);
      await tester.pumpAndSettle();
      await tester.tap(importButton);
      await tester.pumpAndSettle();
      expect(find.byKey(readingListImportFieldKey), findsOneWidget);
      expect(clipboard.reads, 0);

      // Only the deliberate paste action reads the clipboard.
      final pasteButton = find.byKey(readingListPasteAndViewKey);
      await tester.ensureVisible(pasteButton);
      await tester.pumpAndSettle();
      await tester.tap(pasteButton);
      await tester.pumpAndSettle();

      expect(clipboard.reads, 1);
      expect(find.text('本地预览：1 部作品'), findsOneWidget);
      expect(find.byKey(readingListWorkKey(4899)), findsOneWidget);
      expect(kv.writes, 0);
      expect(clipboard.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pinned 稍后再看 and 标签整理 push ShelfScreen(laterOnly/collectionOnly) and respect low motion',
    (tester) async {
      final clipboard = _PlatformClipboard(text: 'WNACG1:W10=')..install();
      final kv = _FakeKv();
      final store = kv.store();

      Future<void> verifyPinnedRoutes({required bool disableAnimations}) async {
        final navKey = GlobalKey<_RecordingNavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: disableAnimations,
              ),
              child: child!,
            ),
            home: _RecordingNavigator(
              key: navKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => ReadingListsScreen(storeForTest: store),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        navKey.currentState!.capturePushes = true;

        final probeContext = tester.element(
          find.byKey(shelfListsReadLaterEntryKey),
        );

        await tester.tap(find.byKey(shelfListsReadLaterEntryKey));
        await tester.pump();
        final laterRoute = navKey.currentState!.pushedRoutes.single;
        if (disableAnimations) {
          expect(laterRoute, isA<PageRouteBuilder<void>>());
          final zeroRoute = laterRoute as PageRouteBuilder<void>;
          expect(zeroRoute.transitionDuration, Duration.zero);
          expect(zeroRoute.reverseTransitionDuration, Duration.zero);
        } else {
          expect(laterRoute, isA<MaterialPageRoute<void>>());
        }
        final laterPage = _extractRoutePage(laterRoute, probeContext);
        expect(laterPage, isA<ShelfScreen>());
        final laterShelf = laterPage as ShelfScreen;
        expect(laterShelf.laterOnly, isTrue);
        expect(laterShelf.collectionOnly, isFalse);
        expect(laterShelf.historyOnly, isFalse);

        navKey.currentState!.pushedRoutes.clear();
        await tester.tap(find.byKey(shelfListsTagsEntryKey));
        await tester.pump();
        final tagsRoute = navKey.currentState!.pushedRoutes.single;
        if (disableAnimations) {
          expect(tagsRoute, isA<PageRouteBuilder<void>>());
          final zeroRoute = tagsRoute as PageRouteBuilder<void>;
          expect(zeroRoute.transitionDuration, Duration.zero);
          expect(zeroRoute.reverseTransitionDuration, Duration.zero);
        } else {
          expect(tagsRoute, isA<MaterialPageRoute<void>>());
        }
        final tagsPage = _extractRoutePage(tagsRoute, probeContext);
        expect(tagsPage, isA<ShelfScreen>());
        final tagsShelf = tagsPage as ShelfScreen;
        expect(tagsShelf.laterOnly, isFalse);
        expect(tagsShelf.collectionOnly, isTrue);
        expect(tagsShelf.historyOnly, isFalse);
      }

      await verifyPinnedRoutes(disableAnimations: false);
      await verifyPinnedRoutes(disableAnimations: true);

      expect(clipboard.reads, 0);
      expect(clipboard.writes, isEmpty);
      expect(kv.writes, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
