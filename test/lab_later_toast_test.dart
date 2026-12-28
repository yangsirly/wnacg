import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'support/shelf_fakes.dart';

class _ControllableKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  Completer<void>? nextWriteGate;
  Duration writeDelay = Duration.zero;
  bool failNextWrite = false;

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    final gate = nextWriteGate;
    if (gate != null) {
      nextWriteGate = null;
      await gate.future;
    }
    if (writeDelay > Duration.zero) {
      await Future<void>.delayed(writeDelay);
    }
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('simulated kv write failure');
    }
    data[key] = value;
  }
}

class _LocalShelfRepository extends FakeShelfRepository {
  final ShelfLaterController controller;

  _LocalShelfRepository(this.controller);

  static const history = ShelfHistoryRecord(
    comicId: 1001,
    title: '测试作品甲',
    cover: '',
    lastPage: 0,
    viewedAt: 1734200000000,
  );

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    final markers = await controller.ensureLoaded(forceReload: true);
    final histories = <ShelfHistoryRecord>[history];
    return ShelfSnapshot(
      histories: histories,
      downloads: const <ShelfDownloadRecord>[],
      markers: markers,
      items: mergeShelfItems(
        histories: histories,
        downloads: const <ShelfDownloadRecord>[],
        markers: markers,
      ),
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) => controller.setLater(
        comicId,
        readLater,
        titleSnapshot: titleSnapshot,
      );

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) => controller.undoLaterMutation(mutation);

  @override
  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) =>
      controller.setTags(comicId, tags);

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) =>
      controller.removeMarker(comicId);

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() =>
      controller.clearAllLater();

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() =>
      controller.clearAllMarkers();

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) => controller.setLaterBatch(
        comicIds,
        readLater,
        titleSnapshots: titleSnapshots,
      );

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) => controller.undoBatchLaterMutation(mutation);

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) => controller.updateTagsBatch(
        comicIds,
        addTags: addTags,
        removeTags: removeTags,
      );

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) =>
      controller.removeMarkersBatch(comicIds);
}

Widget _buildHostApp({
  required ShelfLaterController controller,
  required List<ComicSimple> comics,
  bool accessibleNavigation = false,
  bool darkTheme = true,
  double textScale = 1.0,
}) {
  return MaterialApp(
    theme: darkTheme
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true),
    builder: (context, child) {
      final base = MediaQuery.of(context);
      return MediaQuery(
        data: base.copyWith(
          accessibleNavigation: accessibleNavigation,
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      );
    },
    home: Scaffold(
      body: Builder(
        builder: (context) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final comic in comics)
              TextButton(
                key: ValueKey<String>('toggle_${comic.id}'),
                onPressed: () {
                  unawaited(
                    toggleLaterWithFeedback(
                      context,
                      comic,
                      controller: controller,
                    ),
                  );
                },
                child: Text('切换 ${comic.id}'),
              ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  const comicA = ComicSimple(
    id: 1001,
    cover: 'wnacg-download://cover/0',
    title: '测试作品甲',
    favouriteId: 0,
  );
  const comicB = ComicSimple(
    id: 1002,
    cover: 'wnacg-download://cover/0',
    title: '测试作品乙',
    favouriteId: 0,
  );

  group('稍后再看 SnackBar 自动消失、撤销、无障碍与连续操作', () {
    testWidgets(
      '本地书架加入/移出提示会自动消失，移出后仍可撤销',
      (tester) async {
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(
            kv: _ControllableKvStore(),
            nowMs: () => 1734200000000,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              repositoryForTest: _LocalShelfRepository(controller),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final bookmark =
            find.byKey(const ValueKey<String>('shelf_read_later_1001'));

        // Exercise the actual local shelf card and its repository-backed marker.
        await tester.tap(bookmark);
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);

        await tester.pump(const Duration(milliseconds: 3100));
        await tester.pumpAndSettle();
        expect(find.text('已加入稍后再看'), findsNothing);

        // Removing also auto-dismisses instead of remaining indefinitely.
        await tester.tap(bookmark);
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isFalse);
        expect(find.text('已移出稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);
        await tester.pump(const Duration(milliseconds: 3100));
        await tester.pumpAndSettle();
        expect(find.text('已移出稍后再看'), findsNothing);

        // A fresh removal keeps Undo actionable until its 3s timeout.
        await tester.tap(bookmark);
        await tester.pumpAndSettle();
        await tester.tap(bookmark);
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isFalse);
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(find.text('已撤销'), findsOneWidget);
      },
    );

    testWidgets(
      'add and remove SnackBars with Undo auto-dismiss after 3 seconds in normal mode (dark + 320px narrow)',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final kv = _ControllableKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          _buildHostApp(controller: controller, comics: const [comicA]),
        );
        await tester.pumpAndSettle();

        // 1. Add -> shows SnackBar with Undo and persist == false.
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(controller.isLaterSync(1001), isTrue);
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        final addSnackBar = tester.widget<SnackBar>(find.byType(SnackBar));
        expect(addSnackBar.persist, isFalse);
        expect(addSnackBar.duration, const Duration(seconds: 3));
        expect(addSnackBar.showCloseIcon, isFalse);

        // Still visible at 2.5s.
        await tester.pump(const Duration(milliseconds: 2500));
        expect(find.text('已加入稍后再看'), findsOneWidget);

        // Auto-dismisses once the 3s timer fires and exit animation completes.
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('已加入稍后再看'), findsNothing);

        // 2. Remove -> shows SnackBar with Undo and also auto-dismisses after 3s.
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();

        expect(controller.isLaterSync(1001), isFalse);
        expect(find.text('已移出稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        final removeSnackBar = tester.widget<SnackBar>(find.byType(SnackBar));
        expect(removeSnackBar.persist, isFalse);
        expect(removeSnackBar.duration, const Duration(seconds: 3));

        await tester.pump(const Duration(milliseconds: 2500));
        expect(find.text('已移出稍后再看'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('已移出稍后再看'), findsNothing);
      },
    );

    testWidgets(
      'Undo reverts add and remove within 3s and confirmation toast auto-dismisses after 2s',
      (tester) async {
        final kv = _ControllableKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          _buildHostApp(controller: controller, comics: const [comicA]),
        );
        await tester.pumpAndSettle();

        // Add -> tap Undo at 1s -> reverts to false, shows '已撤销', auto-dismisses after 2s.
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('撤销'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isFalse);
        expect(find.text('已撤销'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 1500));
        expect(find.text('已撤销'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);

        // Add, let it stay, then remove -> tap Undo -> restores to true.
        await controller.setLater(1001, true, titleSnapshot: comicA.title);
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isFalse);
        expect(find.text('已移出稍后再看'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(find.text('已撤销'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    testWidgets(
      'accessible navigation keeps Undo SnackBar persistent with close icon and no overflow on 320px dark screen at 2.0x scale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final kv = _ControllableKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          _buildHostApp(
            controller: controller,
            comics: const [comicA],
            accessibleNavigation: true,
            darkTheme: true,
            textScale: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);
        expect(find.byIcon(Icons.close), findsOneWidget);

        final snackBar = tester.widget<SnackBar>(find.byType(SnackBar));
        expect(snackBar.persist, isTrue);
        expect(snackBar.showCloseIcon, isTrue);

        // Even after 10 seconds, accessible Undo SnackBar remains available.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('撤销'), findsOneWidget);

        // User can dismiss explicitly via close icon.
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);

        // Trigger remove under accessible navigation and verify Undo still works.
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();
        expect(find.text('已移出稍后再看'), findsOneWidget);
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(find.text('已撤销'), findsOneWidget);

        // Informational '已撤销' without action auto-dismisses after 2s.
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    testWidgets(
      'rapid consecutive toggles replace SnackBar without backlog, reset 3s timer, and Undo targets latest mutation',
      (tester) async {
        final kv = _ControllableKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          _buildHostApp(
            controller: controller,
            comics: const [comicA, comicB],
          ),
        );
        await tester.pumpAndSettle();

        // Tap 1: add A.
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pumpAndSettle();
        expect(find.text('已加入稍后再看'), findsOneWidget);

        // Advance 2s (within first 3s window), then rapid-fire remove A -> add B within 50ms.
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1002')));
        await tester.pumpAndSettle();

        expect(controller.isLaterSync(1001), isFalse);
        expect(controller.isLaterSync(1002), isTrue);
        // Only the latest SnackBar ('已加入稍后再看' for B) is displayed; no queued '已移出稍后再看'.
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('已移出稍后再看'), findsNothing);

        // 2s after the latest tap (>4s since first tap), the latest SnackBar must still be visible.
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('已加入稍后再看'), findsOneWidget);

        // 1.1s later (3.1s after latest tap), it auto-dismisses with zero queued SnackBars behind it.
        await tester.pump(const Duration(milliseconds: 1100));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);

        // Repeat quick sequence A(add) -> B(remove), then tap Undo -> only reverts B(remove).
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pump(const Duration(milliseconds: 30));
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1002')));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(controller.isLaterSync(1002), isFalse);
        expect(find.text('已移出稍后再看'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(controller.isLaterSync(1001), isTrue);
        expect(controller.isLaterSync(1002), isTrue);
        expect(find.text('已撤销'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      },
    );

    testWidgets(
      'overlapping async toggles and in-flight undo do not let stale SnackBars overwrite newer feedback',
      (tester) async {
        final kv = _ControllableKvStore();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
        );

        await tester.pumpWidget(
          _buildHostApp(
            controller: controller,
            comics: const [comicA, comicB],
          ),
        );
        await tester.pumpAndSettle();

        // Hold first write in-flight while user fires a second toggle on the same comic.
        final firstGate = Completer<void>();
        kv.nextWriteGate = firstGate;
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1001')));
        await tester.pump();

        // Release first write -> both finish in FIFO order (add then remove).
        firstGate.complete();
        await tester.pumpAndSettle();

        // Only final remove feedback is shown; suppressed add feedback never queued.
        expect(controller.isLaterSync(1001), isFalse);
        expect(find.text('已移出稍后再看'), findsOneWidget);
        expect(find.text('已加入稍后再看'), findsNothing);

        // Tap Undo while holding undo write in-flight, then immediately toggle comic B.
        final undoGate = Completer<void>();
        kv.nextWriteGate = undoGate;
        await tester.tap(find.text('撤销'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('toggle_1002')));
        await tester.pump();

        undoGate.complete();
        await tester.pumpAndSettle();

        // Comic A was restored by undo, comic B was added, and latest toast is B's add (not stale '已撤销').
        expect(controller.isLaterSync(1001), isTrue);
        expect(controller.isLaterSync(1002), isTrue);
        expect(find.text('已加入稍后再看'), findsOneWidget);
        expect(find.text('已撤销'), findsNothing);

        // And that latest toast still auto-dismisses cleanly after 3s.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  });
}
