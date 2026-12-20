import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

class _GatedKv implements ShelfKvStore {
  final _reads = <Completer<String>>[];
  int writes = 0;

  @override
  Future<String> read(String key) {
    expect(key, labShelfMarkersPropertyKey);
    final pending = Completer<String>();
    _reads.add(pending);
    return pending.future;
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    fail('Loading shelf markers must not write to KV');
  }
}

void main() {
  test(
    'shared shelf read failure reaches only its callers and allows retry',
    () async {
      final failure = StateError('synthetic shelf read failure');
      final escapedErrors = <Object>[];
      final finished = Completer<void>();

      Future<void> exercise() async {
        final kv = _GatedKv();
        final controller = ShelfLaterController(
          store: ShelfMarkerStore(kv: kv),
        );
        final first = controller.ensureLoaded();
        final concurrent = controller.ensureLoaded();
        expect(identical(first, concurrent), isTrue);
        expect(kv._reads, hasLength(1));

        // Both callers attach their error handlers before the shared read fails.
        final firstHandled = expectLater(first, throwsA(same(failure)));
        final concurrentHandled = expectLater(
          concurrent,
          throwsA(same(failure)),
        );
        kv._reads.single.completeError(failure);
        await Future.wait([firstHandled, concurrentHandled]);
        expect(controller.markers, isEmpty);

        final retry = controller.ensureLoaded();
        expect(kv._reads, hasLength(2));
        kv._reads.last.complete(
          '{"v":1,"items":{"42":{"rl":true,"la":17,"t":"Synthetic marker","at":17}}}',
        );
        final loaded = await retry;
        expect(loaded.keys, [42]);
        expect(loaded[42]?.titleSnapshot, 'Synthetic marker');
        expect(controller.isLaterSync(42), isTrue);
        expect(controller.markers, same(loaded));
        expect(await controller.ensureLoaded(), same(loaded));
        expect(kv._reads, hasLength(2));
        expect(kv.writes, 0);
      }

      runZonedGuarded<void>(() {
        unawaited(
          exercise().then(finished.complete, onError: finished.completeError),
        );
      }, (error, _) => escapedErrors.add(error));
      await finished.future;
      // A microtask barrier also lets the zone observe the discarded Future.
      await Future<void>.microtask(() {});
      expect(
        escapedErrors,
        isEmpty,
        reason: 'a handled read failure must not also escape the caller zone',
      );
    },
  );
}
