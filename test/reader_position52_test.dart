import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/screens/components/reader_position.dart';

void main() {
  test('normalizes a settled leading edge into a bounded page fraction', () {
    expect(
      readerPositionFraction(
        leadingEdge: -0.5,
        viewportExtent: 100,
        pageExtent: 200,
      ),
      0.25,
    );
    expect(
      readerPositionFraction(
        leadingEdge: -5,
        viewportExtent: 100,
        pageExtent: 200,
      ),
      1.0,
    );
    expect(
      readerPositionOffset(
        pixels: 100,
        leadingEdge: 0,
        viewportExtent: 100,
        pageExtent: 200,
        fraction: 0.5,
        minExtent: 0,
        maxExtent: 500,
      ),
      200,
    );
    expect(
      readerPositionOffset(
        pixels: 100,
        leadingEdge: 0,
        viewportExtent: 100,
        pageExtent: 200,
        fraction: 0.5,
        minExtent: 0,
        maxExtent: 150,
      ),
      150,
    );
  });

  test('only vertical continuous reader modes participate', () {
    expect(
      readerPositionModeEligible(
        readerType: ReaderType.webtoon,
        readerDirection: ReaderDirection.topToBottom,
      ),
      isTrue,
    );
    expect(
      readerPositionModeEligible(
        readerType: ReaderType.gallery,
        readerDirection: ReaderDirection.topToBottom,
      ),
      isFalse,
    );
    expect(
      readerPositionModeEligible(
        readerType: ReaderType.webToonFreeZoom,
        readerDirection: ReaderDirection.leftToRight,
      ),
      isFalse,
    );
  });

  test('stale and explicit page state never overrides the public page', () {
    const saved = ReaderPosition(chapterId: 7, page: 4, fraction: 0.6);
    expect(
      shouldRestoreReaderPosition(
        saved: saved,
        chapterId: 7,
        startPage: 4,
        modeEligible: true,
        explicitPageJump: false,
      ),
      isTrue,
    );
    expect(
      shouldRestoreReaderPosition(
        saved: saved,
        chapterId: 7,
        startPage: 5,
        modeEligible: true,
        explicitPageJump: false,
      ),
      isFalse,
    );
    expect(
      shouldRestoreReaderPosition(
        saved: saved,
        chapterId: 7,
        startPage: 4,
        modeEligible: true,
        explicitPageJump: true,
      ),
      isFalse,
    );
  });

  test('position values round-trip and preview work is one-shot', () {
    const position = ReaderPosition(chapterId: 9, page: 2, fraction: 0.35);
    expect(ReaderPosition.decode(position.encode()), equals(position));

    final gate = ReaderPreviewGate();
    expect(gate.tryEnter(), isTrue);
    expect(gate.isBusy, isTrue);
    expect(gate.tryEnter(), isFalse);
    gate.leave();
    expect(gate.tryEnter(), isTrue);
  });
}
