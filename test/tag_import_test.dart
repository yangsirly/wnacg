import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/tag_import.dart';

/// Helper: runs [parseTagImport], returning the error message instead of
/// throwing. Never prints input content itself.
String errorMessageOf(String input) {
  try {
    parseTagImport(input);
  } on FormatException catch (error) {
    return error.message;
  }
  fail('expected FormatException for input of length ${input.length}');
}

/// Helper: expects a [FormatException] with a fixed, content-free message.
void expectRejected(String input) {
  final message = errorMessageOf(input);
  // The message must be a fixed Chinese sentence: it may not contain any
  // fragment of the rejected payload (URLs, keys, salts, tags, etc.).
  expect(message, isNotEmpty);
  expect(message.contains('http'), isFalse);
  expect(message.contains('salt'), isFalse);
  expect(message.contains('ciphertext'), isFalse);
  expect(message.contains('evilTag'), isFalse);
}

void main() {
  group('newline-separated tags', () {
    test('parses ordered tags, skipping blank lines and trimming', () {
      final result = parseTagImport('  前辈  \n\n纯爱\n\r\n全彩\r\n');
      expect(result.orderedTags, <String>['前辈', '纯爱', '全彩']);
      expect(result.excludedTags, isEmpty);
    });

    test('single line without newline still works', () {
      final result = parseTagImport('单行标签');
      expect(result.orderedTags, <String>['单行标签']);
      expect(result.excludedTags, isEmpty);
    });

    test('deduplicates exactly, keeping first occurrence order', () {
      final result = parseTagImport('Alpha\nBeta\nAlpha\n Beta \nGamma');
      expect(result.orderedTags, <String>['Alpha', 'Beta', 'Gamma']);
    });

    test('empty input is rejected', () {
      expectRejected('');
      expectRejected('   \n \r\n\t ');
    });

    test('URLs are rejected without echoing the URL', () {
      expectRejected('https://evil.example.com/tag');
      expectRejected('普通\nhttp://x.test/a');
      expectRejected('WWW.WNACG.TEST/tag');
      expectRejected('ftp://files.test/pub');
    });

    test('control characters are rejected', () {
      expectRejected('标签\u0000名');
      expectRejected('标签\u0007名');
      expectRejected('标签\u007F名');
    });

    test('oversized input is rejected', () {
      // > 64 KiB total.
      final big = List<String>.generate(
        900,
        (i) => '标签标签标签标签标签标签标签标签$i',
      ).join('\n');
      expect(big.codeUnits.length, greaterThan(1024));
      expectRejected(big);
      // Single tag over 100 chars.
      expectRejected('字' * 101);
    });

    test('lone surrogates in input are rejected', () {
      // String.raw construct via codeUnits to embed a lone surrogate.
      final lone = String.fromCharCodes(<int>[0x61, 0xD800, 0x62]);
      expectRejected(lone);
    });

    test('JSON array at top level is rejected', () {
      expectRejected('["a","b"]');
    });
  });

  group('strict JSON import', () {
    test('parses both lists in field order given', () {
      final result = parseTagImport(
        '{"excludedTags":["重口"],"orderedTags":["纯爱","全彩"]}',
      );
      expect(result.orderedTags, <String>['纯爱', '全彩']);
      expect(result.excludedTags, <String>['重口']);
    });

    test('allows either field to be missing and empty arrays', () {
      expect(parseTagImport('{}').orderedTags, isEmpty);
      expect(parseTagImport('{}').excludedTags, isEmpty);
      final onlyExcluded = parseTagImport('{"excludedTags":["X"]}');
      expect(onlyExcluded.orderedTags, isEmpty);
      expect(onlyExcluded.excludedTags, <String>['X']);
      final empty = parseTagImport('{"orderedTags":[],"excludedTags":[]}');
      expect(empty.orderedTags, isEmpty);
      expect(empty.excludedTags, isEmpty);
    });

    test('tolerates whitespace between tokens', () {
      final result = parseTagImport(
        ' { "orderedTags" : [ "A" , "B" ] , "excludedTags" : [ ] } \n',
      );
      expect(result.orderedTags, <String>['A', 'B']);
    });

    test('unescapes escapes, strips empty entries and dedups', () {
      final result = parseTagImport(
        '{"orderedTags":["A\\u59B9","A妹","","A妹"]}',
      );
      expect(result.orderedTags, <String>['A妹']);
    });

    test('unknown fields are rejected without echo', () {
      expectRejected('{"orderedTags":["A"],"evilTag":["B"]}');
      expectRejected('{"displayTagCount":50}');
      expectRejected('{"favoriteTagCounts":{"A":3}}');
      expectRejected('{"nested":{"orderedTags":["A"]}}');
    });

    test('full backup envelopes are rejected with dedicated message', () {
      final v6 = '{"version":6,"salt":"QUJD","nonce":"REVG",'
          '"ciphertext":"R0hJSg=="}';
      expect(errorMessageOf(v6), contains('暂不支持'));
      expectRejected('{"meta":{},"data":{"readingPreference":{}}}');
      expectRejected('{"readingPreference":{"orderedTags":["A"]}}');
      expectRejected('{"comicCache":{"groups":[]}}');
    });

    test('non-object or wrong shapes are rejected', () {
      expectRejected('[]');
      expectRejected('"just a string"');
      expectRejected('null');
      expectRejected('{"orderedTags":"A"}');
      expectRejected('{"orderedTags":[1,2]}');
      expectRejected('{"orderedTags":[null]}');
      expectRejected('{"orderedTags":["A"],}');
      expectRejected('{"orderedTags":["A"] "excludedTags":[]}');
      expectRejected('{"orderedTags":["A"]} trailing');
      expectRejected('{"orderedTags":["A"');
      expectRejected('{"orderedTags":["A\\q"]}');
      expectRejected('{"orderedTags":["A\\u00"]}');
      expectRejected('{"orderedTags":["A\u0001B"]}'); // raw control char
      expectRejected('{"orderedTags":["A\\ud83d"]}'); // lone high surrogate
      expectRejected('{"orderedTags":["A\\udc80B"]}'); // lone low surrogate
    });

    test('duplicate JSON keys are rejected', () {
      expectRejected('{"orderedTags":["A"],"orderedTags":["B"]}');
    });
  });

  group('shared tag rules', () {
    test('negative wins: ordered tags dropped when excluded', () {
      final json = parseTagImport(
        '{"orderedTags":["纯爱","全彩","姐姐"],"excludedTags":["全彩","纯爱"]}',
      );
      expect(json.orderedTags, <String>['姐姐']);
      expect(json.excludedTags, <String>['全彩', '纯爱']);

      final lines = parseTagImport('姐姐\n全彩');
      // Plain-line form has no exclusions; both survive in order.
      expect(lines.orderedTags, <String>['姐姐', '全彩']);
    });

    test('negative wins applies after dedup within excluded list', () {
      final result = parseTagImport(
        '{"orderedTags":["A","B"],"excludedTags":["A","A","B"]}',
      );
      expect(result.orderedTags, isEmpty);
      expect(result.excludedTags, <String>['A', 'B']);
    });

    test('total unique tag count is bounded', () {
      final names = List<String>.generate(501, (i) => '标签$i');
      final ordered = names.take(400).toList();
      final excluded = names.sublist(400); // 101 more unique -> 501 total
      final payload = '{"orderedTags":[${ordered.map((t) => '"$t"').join(',')}'
          '],"excludedTags":[${excluded.map((t) => '"$t"').join(',')}]}';
      expectRejected(payload);

      // Exactly at the bound is fine.
      final okNames = List<String>.generate(500, (i) => '标签$i');
      final ok = parseTagImport(
        '{"orderedTags":[${okNames.map((t) => '"$t"').join(',')}]}',
      );
      expect(ok.orderedTags.length, 500);
    });

    test('per-tag length is bounded in both forms', () {
      expectRejected('{"orderedTags":["${'字' * 101}"]}');
      expect(parseTagImport('{"orderedTags":["${'字' * 100}"]}').orderedTags
          .length, 1);
    });

    test('results are unmodifiable', () {
      final result = parseTagImport('A\nB');
      expect(
        () => result.orderedTags.add('C'),
        throwsUnsupportedError,
      );
      expect(
        () => result.excludedTags.add('C'),
        throwsUnsupportedError,
      );
    });

    test('error messages never contain input fragments', () {
      final secret = 'token=supersecret123';
      final message = errorMessageOf('{"orderedTags":["A"],"$secret":1}');
      expect(message.contains(secret), isFalse);
      expect(errorMessageOf('https://leak.test/$secret').contains(secret),
          isFalse);
    });
  });
}
