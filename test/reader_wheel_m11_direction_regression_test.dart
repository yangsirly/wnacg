import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/reader_wheel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> scrollTick(
    WidgetTester tester,
    ReaderWheel wheel,
    double dy,
  ) async {
    wheel.onScroll(
      PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        scrollDelta: Offset(0, dy),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'M11: alternating wheel directions do not accumulate across reversals when eventsPerPage >= 2',
    (tester) async {
      final turns = <int>[];
      var eventsPerPage = 2;
      final wheel = ReaderWheel(
        turnPage: (direction) async {
          turns.add(direction);
        },
        readOffset: () => 0.0,
        jumpOffset: (_) {},
        viewport: () => 800.0,
        limits: () => const ReaderWheelRange(0.0, 2000.0),
        pageMode: () => true,
        eventsPerPage: () => eventsPerPage,
        stepFraction: () => 0.5,
        noAnimation: () => true,
      );
      addTearDown(wheel.dispose);

      // Alternating +1 / -1 must never trigger a page turn at eventsPerPage = 2.
      await scrollTick(tester, wheel, 120);
      await scrollTick(tester, wheel, -120);
      await scrollTick(tester, wheel, 120);
      await scrollTick(tester, wheel, -120);
      expect(turns, isEmpty);

      // Second consecutive upward tick completes the -1 turn.
      await scrollTick(tester, wheel, -120);
      expect(turns, equals(<int>[-1]));

      // Two consecutive downward ticks complete a +1 turn.
      await scrollTick(tester, wheel, 120);
      expect(turns, equals(<int>[-1]));
      await scrollTick(tester, wheel, 120);
      expect(turns, equals(<int>[-1, 1]));

      // Reversal at eventsPerPage = 3 resets progress to 1 in the new direction.
      eventsPerPage = 3;
      await scrollTick(tester, wheel, 120);
      await scrollTick(tester, wheel, 120);
      await scrollTick(tester, wheel, -120);
      await scrollTick(tester, wheel, -120);
      expect(turns, equals(<int>[-1, 1]));
      await scrollTick(tester, wheel, -120);
      expect(turns, equals(<int>[-1, 1, -1]));
    },
  );

  testWidgets(
    'M11: switching to distance mode clears partial page ticks and eventsPerPage = 1 still turns immediately',
    (tester) async {
      final turns = <int>[];
      var offset = 0.0;
      var inPageMode = true;
      var eventsPerPage = 2;
      final wheel = ReaderWheel(
        turnPage: (direction) async {
          turns.add(direction);
        },
        readOffset: () => offset,
        jumpOffset: (next) {
          offset = next;
        },
        viewport: () => 1000.0,
        limits: () => const ReaderWheelRange(0.0, 2000.0),
        pageMode: () => inPageMode,
        eventsPerPage: () => eventsPerPage,
        stepFraction: () => 0.25,
        noAnimation: () => true,
      );
      addTearDown(wheel.dispose);

      // Accumulate 1 tick in page mode, switch to distance mode, then switch back.
      await scrollTick(tester, wheel, 120);
      expect(turns, isEmpty);

      inPageMode = false;
      await scrollTick(tester, wheel, 120);
      expect(offset, equals(250.0));
      expect(turns, isEmpty);

      inPageMode = true;
      await scrollTick(tester, wheel, 120);
      expect(turns, isEmpty);
      await scrollTick(tester, wheel, 120);
      expect(turns, equals(<int>[1]));

      // eventsPerPage = 1 turns on every single tick in either direction.
      eventsPerPage = 1;
      await scrollTick(tester, wheel, -120);
      await scrollTick(tester, wheel, 120);
      expect(turns, equals(<int>[1, -1, 1]));
    },
  );
}
