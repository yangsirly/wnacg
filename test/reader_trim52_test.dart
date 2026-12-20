import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/reader_trim.dart';
import 'package:wnacg/screens/components/reader_trim_detector.dart';

void main() {
  testWidgets('setting starts disabled by default', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ReaderTrimSetting())),
    );
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
  });

  test('detects paired white side borders conservatively', () {
    const width = 32;
    const height = 48;
    final pixels = List<int>.filled(width * height, 80);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < 3; x++) {
        pixels[y * width + x] = 255;
        pixels[y * width + width - 1 - x] = 255;
      }
    }

    final result = detectPairedWhiteMargins(
      grayscale: pixels,
      width: width,
      height: height,
    );
    expect(result, isNotNull);
    expect(result!.left, closeTo(3 / width, 0.001));
    expect(result.right, closeTo(3 / width, 0.001));
  });

  test('protects near-white content and rejects one-sided borders', () {
    const width = 32;
    const height = 48;
    final nearWhite = List<int>.filled(width * height, 250);
    expect(
      detectPairedWhiteMargins(
        grayscale: nearWhite,
        width: width,
        height: height,
      ),
      isNull,
    );

    final oneSided = List<int>.filled(width * height, 80);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < 5; x++) {
        oneSided[y * width + x] = 255;
      }
    }
    expect(
      detectPairedWhiteMargins(
        grayscale: oneSided,
        width: width,
        height: height,
      ),
      isNull,
    );
  });

  test('rejects thumbnails outside the bounded analysis size', () {
    expect(
      detectPairedWhiteMargins(
        grayscale: List<int>.filled(65 * 48, 80),
        width: 65,
        height: 48,
      ),
      isNull,
    );
  });
}
