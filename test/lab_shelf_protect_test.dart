import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/shelf/later_button.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

class _RecordingKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    data[key] = value;
  }
}

void main() {
  group('ShelfMarkerStore corruption & version protection (F1)', () {
    test('truncated/corrupt JSON blocks all mutations and never overwrites or clears KV', () async {
      const corruptRaw = '{"v":1,"items":{"10":{"rl":true';
      final kv = _RecordingKvStore()
        ..data[labShelfMarkersPropertyKey] = corruptRaw;
      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000);

      // Compatibility read does not throw and does not touch KV.
      expect(await store.loadMarkers(), isEmpty);
      expect(kv.writeCount, 0);
      expect(kv.data[labShelfMarkersPropertyKey], corruptRaw);

      final inspection = await store.inspectMarkers();
      expect(inspection.isHealthy, isFalse);
      expect(inspection.issue?.kind, ShelfMarkerStorageErrorKind.corruptJson);

      await expectLater(
        store.loadMarkersStrict(),
        throwsA(
          isA<ShelfMarkerStorageException>().having(
            (e) => e.kind,
            'kind',
            ShelfMarkerStorageErrorKind.corruptJson,
          ),
        ),
      );

      // Every write path must refuse to overwrite and perform 0 writes.
      await expectLater(
        store.toggleReadLater(101, titleSnapshot: '新作品'),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.setReadLater(101, true, titleSnapshot: '新作品'),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.setTags(101, const <String>['标签']),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.removeMarker(10),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.saveMarkers(const <int, ShelfMarker>{
          101: ShelfMarker(readLater: true, updatedAt: 1),
        }),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.clearAllReadLater(),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.clearAllMarkers(),
        throwsA(isA<ShelfMarkerStorageException>()),
      );

      expect(kv.writeCount, 0);
      expect(kv.data[labShelfMarkersPropertyKey], corruptRaw);
    });

    test('unknown/future schema version and invalid root structure are never overwritten', () async {
      final cases = <({String raw, ShelfMarkerStorageErrorKind kind})>[
        (
          raw: '{"v":2,"items":{"1":{"rl":true}}}',
          kind: ShelfMarkerStorageErrorKind.unsupportedVersion,
        ),
        (
          raw: '{"v":"2","items":{}}',
          kind: ShelfMarkerStorageErrorKind.unsupportedVersion,
        ),
        (
          raw: '{"v":0,"items":{}}',
          kind: ShelfMarkerStorageErrorKind.unsupportedVersion,
        ),
        (
          raw: '[]',
          kind: ShelfMarkerStorageErrorKind.invalidStructure,
        ),
        (
          raw: '{"v":1}',
          kind: ShelfMarkerStorageErrorKind.invalidStructure,
        ),
        (
          raw: '{"v":1,"items":[]}',
          kind: ShelfMarkerStorageErrorKind.invalidStructure,
        ),
        (
          raw: '{"v":1,"items":{},"futureMeta":{"k":1}}',
          kind: ShelfMarkerStorageErrorKind.invalidStructure,
        ),
      ];

      for (final c in cases) {
        final kv = _RecordingKvStore()
          ..data[labShelfMarkersPropertyKey] = c.raw;
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000);

        final inspection = await store.inspectMarkers();
        expect(inspection.issue?.kind, c.kind, reason: 'raw=${c.raw}');
        expect(inspection.markers, isEmpty);

        await expectLater(
          store.toggleReadLater(88, titleSnapshot: '测试'),
          throwsA(
            isA<ShelfMarkerStorageException>()
                .having((e) => e.kind, 'kind', c.kind),
          ),
        );
        expect(kv.writeCount, 0, reason: 'raw=${c.raw}');
        expect(kv.data[labShelfMarkersPropertyKey], c.raw);
      }
    });

    test('partially corrupted items remain readable read-only while blocking destructive writes', () async {
      const partialRaw =
          '{"v":1,"items":{'
          '"10":{"rl":true,"t":"可读作品","tags":["完结"],"at":1700000000000},'
          '"bad_id":{"rl":true},'
          '"20":"not-an-object",'
          '"30":{"rl":"yes"},'
          '"40":{"rl":true,"unknownField":"keep-me"}'
          '}}';
      final kv = _RecordingKvStore()
        ..data[labShelfMarkersPropertyKey] = partialRaw;
      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000);

      final inspection = await store.inspectMarkers();
      expect(inspection.markers.keys, <int>[10]);
      expect(inspection.markers[10]?.readLater, isTrue);
      expect(inspection.markers[10]?.titleSnapshot, '可读作品');
      expect(inspection.markers[10]?.tags, <String>['完结']);
      expect(
        inspection.issue?.kind,
        ShelfMarkerStorageErrorKind.partialCorruption,
      );
      expect(inspection.issue?.corruptedEntryCount, 4);

      // Compatibility read returns readable entry without touching KV.
      final loaded = await store.loadMarkers();
      expect(loaded.keys, <int>[10]);

      // Writes are blocked so broken/unrecognized entries are not silently lost.
      await expectLater(
        store.toggleReadLater(99, titleSnapshot: '新增'),
        throwsA(
          isA<ShelfMarkerStorageException>().having(
            (e) => e.kind,
            'kind',
            ShelfMarkerStorageErrorKind.partialCorruption,
          ),
        ),
      );
      await expectLater(
        store.setTags(10, const <String>['改标签']),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      await expectLater(
        store.clearAllMarkers(),
        throwsA(isA<ShelfMarkerStorageException>()),
      );
      expect(kv.writeCount, 0);
      expect(kv.data[labShelfMarkersPropertyKey], partialRaw);
    });

    test('readable legacy formats remain fully readable and writable without data loss', () async {
      // Legacy format without `v` key and without `la`/`t`.
      const legacyNoVersion =
          '{"items":{"7":{"rl":true,"tags":["经典"],"at":1700000000000}}}';
      final kv = _RecordingKvStore()
        ..data[labShelfMarkersPropertyKey] = legacyNoVersion;
      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200001000);

      final inspection = await store.inspectMarkers();
      expect(inspection.isHealthy, isTrue);
      expect(inspection.markers[7]?.readLater, isTrue);
      expect(inspection.markers[7]?.tags, <String>['经典']);
      expect(inspection.markers[7]?.effectiveLaterAddedAt, 1700000000000);

      // Subsequent write preserves legacy #7 alongside new #8.
      await store.toggleReadLater(8, titleSnapshot: '新加入');
      final after = await store.loadMarkersStrict();
      expect(after.keys.toSet(), <int>{7, 8});
      expect(after[7]?.tags, <String>['经典']);
      expect(after[8]?.titleSnapshot, '新加入');
    });
  });

  group('UI protection feedback and zero auto-clear', () {
    testWidgets('LaterButton displays explicit protection feedback on corrupt KV without overwriting', (tester) async {
      const corruptRaw = '{"v":2,"items":{"1":{"rl":true}}}';
      final kv = _RecordingKvStore()
        ..data[labShelfMarkersPropertyKey] = corruptRaw;
      final controller = ShelfLaterController(
        store: ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            appBar: AppBar(
              actions: [
                LaterButton(
                  comic: const ComicSimple(
                    id: 101,
                    cover: 'wnacg-download://cover/0',
                    title: '详情测试',
                    favouriteId: 0,
                  ),
                  controllerForTest: controller,
                ),
              ],
            ),
            body: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(LaterButton));
      await tester.pumpAndSettle();

      expect(find.textContaining('版本不受支持'), findsOneWidget);
      expect(find.textContaining('已保护原数据并阻止覆盖写入'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_border), findsOneWidget);
      expect(kv.writeCount, 0);
      expect(kv.data[labShelfMarkersPropertyKey], corruptRaw);
    });

    testWidgets('ShelfScreen shows warning banner on partial corruption, keeps readable item read-only, blocks overwrite, dark & 320px narrow screen', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const partialRaw =
          '{"v":1,"items":{'
          '"10":{"rl":true,"t":"可读稍后再看作品","at":1700000000000},'
          '"broken":{"rl":true}'
          '}}';

      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wnacg_shelf_protect_'),
      );
      try {
        await tester.runAsync(() async {
          await storage.initStorage(root: tempDir!.path);
          await storage.writeProperty(labShelfMarkersPropertyKey, partialRaw);
          labShelfLaterController.resetForTest();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const ShelfScreen(laterOnly: true),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(shelfStorageIssueBannerKey), findsOneWidget);
        expect(find.textContaining('不会自动清空原数据'), findsOneWidget);
        expect(find.text('可读稍后再看作品'), findsOneWidget);

        // Attempting to remove the readable item must be blocked with clear feedback.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_read_later_10')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('已保护原数据并阻止覆盖写入'), findsOneWidget);
        expect(find.text('可读稍后再看作品'), findsOneWidget);

        // Underlying SQLite KV must remain byte-for-byte untouched.
        final persisted = await tester.runAsync(
          () => storage.readProperty(labShelfMarkersPropertyKey),
        );
        expect(persisted, partialRaw);
      } finally {
        labShelfLaterController.resetForTest();
        await tester.runAsync(() async {
          await storage.closeStorage();
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
      }
    });
  });
}
