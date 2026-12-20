import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/reader_trim_detector.dart';

void main() {
  List<int> sample(int border) {
    const width = 32;
    const height = 24;
    return List<int>.generate(width * height, (index) {
      final x = index % width;
      return x < 3 || x >= width - 3 ? border : 100;
    });
  }

  test('paired near-white and near-black borders yield matching geometry', () {
    final white = detectPairedWhiteMargins(
      grayscale: sample(255), width: 32, height: 24,
    );
    final black = detectPairedWhiteMargins(
      grayscale: sample(0), width: 32, height: 24,
    );
    expect(white, isNotNull);
    expect(black, isNotNull);
    expect(white!.left, closeTo(3 / 32, 0.001));
    expect(black!.right, closeTo(3 / 32, 0.001));
  });

  test('allows one-column tolerance but rejects larger asymmetry', () {
    final tolerated = List<int>.generate(32 * 24, (index) {
      final x = index % 32;
      return x < 3 || x >= 30 ? 255 : 100;
    });
    final toleratedResult = detectPairedWhiteMargins(
      grayscale: tolerated, width: 32, height: 24,
    );
    expect(toleratedResult, isNotNull);
    expect(toleratedResult!.left, closeTo(3 / 32, 0.001));
    expect(toleratedResult.right, closeTo(2 / 32, 0.001));

    final asymmetric = List<int>.generate(32 * 24, (index) {
      final x = index % 32;
      return x < 4 || x >= 30 ? 255 : 100;
    });
    expect(detectPairedWhiteMargins(
      grayscale: asymmetric, width: 32, height: 24,
    ), isNull);
  });

  test('oversized inputs do not crop', () {
    expect(detectPairedWhiteMargins(
      grayscale: sample(255), width: 65, height: 24,
    ), isNull);
  });
}
