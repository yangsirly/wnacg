import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/jm_title_query.dart';

void main() {
  group('jmTitleQuery', () {
    test('removes external author and translation markers', () {
      expect(jmTitleQuery('【作者：Sample】春の旅（中文翻訳）'), '春の旅');
    });

    test('handles nested and full-width brackets without losing chapters', () {
      expect(jmTitleQuery('作品（第２巻（後編））[イベント配布]'), '作品 第2巻 後編');
    });

    test('keeps meaningful parenthesized title and chapter text', () {
      expect(jmTitleQuery('星の記録 (After Story 第3話)'), '星の記録 After Story 第3話');
    });

    test('keeps numeric identifiers and year/volume tokens', () {
      expect(jmTitleQuery('作品 2024 Vol. 02 #1173049'), '作品 2024 Vol 02 1173049');
    });

    test('normalizes punctuation, spaces, and full-width ASCII', () {
      expect(jmTitleQuery('  ＡＢＣ—新刊！  第１話  '), 'ABC 新刊 第1話');
    });

    test('falls back when the title is only removable brackets', () {
      expect(jmTitleQuery('[中文翻訳]'), '中文翻訳');
    });

    test('preserves a genuine wholly bracketed title', () {
      expect(jmTitleQuery('[Seventh Story]'), 'Seventh Story');
    });

    test('strips extra square metadata and trailing tags without dropping digits', () {
      expect(jmTitleQuery('作品 [Circle A] [scanlation]（第3巻） 中文翻译'),
          '作品 第3巻');
      expect(jmTitleQuery('作品 [1173049]'), '作品 1173049');
    });

    test('does not treat an ASCII marker substring as metadata', () {
      expect(jmTitleQuery('作品 (Seventh Garden)'), '作品 Seventh Garden');
    });

    test('removes an exact leading author after removable metadata', () {
      expect(
        jmTitleQuery('[汉化] (Sample Circle) 作品 第3巻', author: 'Sample Circle'),
        '作品 第3巻',
      );
      expect(
        jmTitleQuery('[汉化]（Sample Circle）作品 第4巻', author: 'Sample Circle'),
        '作品 第4巻',
      );
      expect(
        jmTitleQuery('[汉化] (Sample Circle) 作品 第3巻', author: 'Sample'),
        'Sample Circle 作品 第3巻',
      );
      expect(
        jmTitleQuery('[汉化] (Other Circle) 作品 第3巻', author: 'Sample Circle'),
        'Other Circle 作品 第3巻',
      );
    });

    test('keeps an exact author block when it is not leading', () {
      expect(
        jmTitleQuery('作品 (After Story) (Sample Circle)',
            author: 'Sample Circle'),
        '作品 After Story Sample Circle',
      );
    });

    test('removes a leading exact author without metadata-like words', () {
      expect(
        jmTitleQuery('[汉化] (Quiet Garden) 作品 第3巻', author: 'Quiet Garden'),
        '作品 第3巻',
      );
    });

    test('keeps generic circle and artist words in parenthesized subtitles', () {
      expect(jmTitleQuery('作品 (Full Circle) 第3巻'), '作品 Full Circle 第3巻');
      expect(
        jmTitleQuery('作品 (Artist’s Promise) 第4巻'),
        '作品 Artist s Promise 第4巻',
      );
    });

    test('removes explicit English metadata labels in parentheses', () {
      expect(jmTitleQuery('作品 (Circle: Sample Circle) 第3巻'), '作品 第3巻');
      expect(jmTitleQuery('作品 (Artist: Sample) 第4巻'), '作品 第4巻');
      expect(jmTitleQuery('作品 (Scanlation: Team A) 第5巻'), '作品 第5巻');
    });

    test('keeps trailing tags after supplementary CJK letters', () {
      expect(jmTitleQuery('\u{20000}digital'), '\u{20000}digital');
    });

    test('falls back to punctuation rather than returning an empty query', () {
      expect(jmTitleQuery('!?—'), '!?—');
    });
  });

  group('jmRelatedQuery', () {
    test('combines one author with a distinctive title word', () {
      expect(jmRelatedQuery('春の旅 第3巻', 'Sample Circle'), 'Sample Circle 春の旅');
    });

    test('uses only the first author from a multi-author list', () {
      expect(jmRelatedQuery('Star Garden Vol. 2', 'Alpha & Beta, Gamma'),
          'Alpha Garden');
    });

    test('returns null for missing author or a title with no distinctive word', () {
      expect(jmRelatedQuery('第3巻', 'Alpha'), isNull);
      expect(jmRelatedQuery('Vol. 2', 'Alpha'), isNull);
      expect(jmRelatedQuery('Alpha 2', 'Alpha'), isNull);
      expect(jmRelatedQuery('Star Garden', '  '), isNull);
      expect(jmRelatedQuery('Star Garden', null), isNull);
    });

    test('does not return an unchanged core query', () {
      expect(jmRelatedQuery('Star Garden', 'Star Garden'), isNull);
    });
  });
}
