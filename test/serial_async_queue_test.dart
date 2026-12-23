import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/serial_async_queue.dart';

void main() {
  group('SerialAsyncQueue', () {
    test('executes queued actions strictly in FIFO order', () async {
      final queue = SerialAsyncQueue();
      final events = <String>[];
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();

      final f1 = queue.run(() async {
        events.add('start-1');
        await firstGate.future;
        events.add('end-1');
        return 1;
      });
      final f2 = queue.run(() async {
        events.add('start-2');
        await secondGate.future;
        events.add('end-2');
        return 2;
      });
      final f3 = queue.run(() async {
        events.add('start-3');
        events.add('end-3');
        return 3;
      });

      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['start-1']);

      firstGate.complete();
      expect(await f1, 1);
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['start-1', 'end-1', 'start-2']);

      secondGate.complete();
      expect(await f2, 2);
      expect(await f3, 3);
      expect(events, <String>[
        'start-1',
        'end-1',
        'start-2',
        'end-2',
        'start-3',
        'end-3',
      ]);
      expect(queue.pending, isNull);
    });

    test('isolates errors so subsequent actions still run', () async {
      final queue = SerialAsyncQueue();
      final firstGate = Completer<void>();

      final failing = queue.run<int>(() async {
        await firstGate.future;
        throw StateError('boom');
      });
      final succeeding = queue.run<int>(() async => 42);

      firstGate.complete();
      await expectLater(failing, throwsA(isA<StateError>()));
      expect(await succeeding, 42);
      expect(queue.pending, isNull);
    });

    test(
      'exposes pending snapshot without enqueueing new work and clears when idle',
      () async {
        final queue = SerialAsyncQueue();
        expect(queue.pending, isNull);

        final firstGate = Completer<void>();
        final secondGate = Completer<void>();

        final f1 = queue.run(() => firstGate.future);
        final snapshotAfterFirst = queue.pending;
        expect(snapshotAfterFirst, isNotNull);

        final f2 = queue.run(() => secondGate.future);
        final snapshotAfterSecond = queue.pending;
        expect(snapshotAfterSecond, isNotNull);
        expect(identical(snapshotAfterFirst, snapshotAfterSecond), isFalse);

        var firstSnapshotDone = false;
        unawaited(snapshotAfterFirst!.then((_) => firstSnapshotDone = true));
        var secondSnapshotDone = false;
        unawaited(snapshotAfterSecond!.then((_) => secondSnapshotDone = true));

        firstGate.complete();
        await f1;
        await Future<void>.delayed(Duration.zero);
        expect(firstSnapshotDone, isTrue);
        expect(secondSnapshotDone, isFalse);
        expect(queue.pending, isNotNull);

        secondGate.complete();
        await f2;
        await Future<void>.delayed(Duration.zero);
        expect(secondSnapshotDone, isTrue);
        expect(queue.pending, isNull);
      },
    );
  });

  group('KeyedSerialAsyncQueue', () {
    test(
      'serializes per key while allowing independent keys in parallel',
      () async {
        final queue = KeyedSerialAsyncQueue<String>();
        final events = <String>[];
        final a1Gate = Completer<void>();
        final b1Gate = Completer<void>();

        final a1 = queue.run('a', () async {
          events.add('a1-start');
          await a1Gate.future;
          events.add('a1-end');
        });
        final a2 = queue.run('a', () async {
          events.add('a2-start');
          events.add('a2-end');
        });
        final b1 = queue.run('b', () async {
          events.add('b1-start');
          await b1Gate.future;
          events.add('b1-end');
        });

        await Future<void>.delayed(Duration.zero);
        expect(events, <String>['a1-start', 'b1-start']);
        expect(queue.activeKeyCount, 2);
        expect(queue.pendingFor('a'), isNotNull);
        expect(queue.pendingFor('b'), isNotNull);
        expect(queue.pendingFor('c'), isNull);

        b1Gate.complete();
        await b1;
        expect(queue.pendingFor('b'), isNull);
        expect(queue.activeKeyCount, 1);

        a1Gate.complete();
        await Future.wait(<Future<void>>[a1, a2]);
        expect(events, <String>[
          'a1-start',
          'b1-start',
          'b1-end',
          'a1-end',
          'a2-start',
          'a2-end',
        ]);
        expect(queue.pendingFor('a'), isNull);
        expect(queue.activeKeyCount, 0);
      },
    );

    test(
      'evicts keys cleanly after errors and allows subsequent work on the same key',
      () async {
        final queue = KeyedSerialAsyncQueue<String>();
        final gate = Completer<void>();

        final failing = queue.run<void>('k', () async {
          await gate.future;
          throw ArgumentError('failed');
        });
        final recovery = queue.run<String>('k', () async => 'ok');

        gate.complete();
        await expectLater(failing, throwsA(isA<ArgumentError>()));
        expect(await recovery, 'ok');
        expect(queue.pendingFor('k'), isNull);
        expect(queue.activeKeyCount, 0);
      },
    );
  });
}
