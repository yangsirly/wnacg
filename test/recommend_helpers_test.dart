import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/recommend_helpers.dart';

void main() {
  group('quantizeRecommendScore', () {
    test('normalizes non-finite and signed zeros to positive zero', () {
      for (final value in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
        0.0,
        -0.0,
        -1e-12,
        1e-12,
      ]) {
        final result = quantizeRecommendScore(value);
        expect(result, 0.0);
        expect(result.isNegative, isFalse);
      }
    });

    test('rounds deterministically at 1e9 precision', () {
      expect(quantizeRecommendScore(1.2345678904), 1.23456789);
      expect(quantizeRecommendScore(1.2345678906), 1.234567891);
      expect(quantizeRecommendScore(-0.0000000014), -0.000000001);
      expect(quantizeRecommendScore(-0.0000000016), -0.000000002);
    });
  });

  group('clampRetryAfter', () {
    test('handles null, negative, within cap, and above cap', () {
      const cap = Duration(seconds: 30);
      expect(clampRetryAfter(null, cap), isNull);
      expect(clampRetryAfter(const Duration(seconds: -5), cap), Duration.zero);
      expect(
        clampRetryAfter(const Duration(seconds: 12), cap),
        const Duration(seconds: 12),
      );
      expect(clampRetryAfter(const Duration(seconds: 90), cap), cap);
    });
  });

  group('formatRetryAfterLabel', () {
    test('formats sub-second, exact second, and fractional durations', () {
      expect(formatRetryAfterLabel(const Duration(milliseconds: 500)), '不足 1 秒');
      expect(formatRetryAfterLabel(const Duration(seconds: 3)), '3 秒');
      expect(
        formatRetryAfterLabel(const Duration(milliseconds: 2500)),
        '约 2.5 秒',
      );
    });
  });

  group('sanitizeRecommendTags', () {
    test('trims, skips empties, deduplicates by first occurrence, and caps', () {
      final raw = <String>[
        '  alpha  ',
        '',
        '   ',
        'beta',
        'alpha',
        'gamma',
        ' beta ',
        'delta',
      ];
      expect(sanitizeRecommendTags(raw, maxCount: 0), isEmpty);
      expect(sanitizeRecommendTags(raw, maxCount: 2), <String>['alpha', 'beta']);
      expect(
        sanitizeRecommendTags(raw, maxCount: 50),
        <String>['alpha', 'beta', 'gamma', 'delta'],
      );
      expect(
        sanitizeRecommendTags(raw, maxCount: 80),
        <String>['alpha', 'beta', 'gamma', 'delta'],
      );
    });

    test('truncates at explicit caller limits', () {
      final tags = List<String>.generate(100, (i) => 'tag_$i');
      expect(sanitizeRecommendTags(tags, maxCount: 50).length, 50);
      expect(sanitizeRecommendTags(tags, maxCount: 80).length, 80);
    });
  });
}
