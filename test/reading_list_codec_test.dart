import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/share/reading_list_codec.dart';

String _rawJsonPayload(String json) =>
    'WNACG1:${base64Url.encode(utf8.encode(json))}';

String _payload(Object? value) => _rawJsonPayload(jsonEncode(value));

void _expectInvalid(String text) {
  expect(() => decodeReadingList(text), throwsA(isA<FormatException>()));
}

Matcher _formatError(String message) => throwsA(
  isA<FormatException>().having((error) => error.message, 'message', message),
);

void main() {
  test('encodes a compact single-line versioned id and title payload', () {
    const works = [
      SharedWork(id: 1001, title: '作品 一'),
      SharedWork(id: 1002, title: r'Quote " and \ slash /'),
    ];
    final encoded = encodeReadingList(works);
    expect(encoded, startsWith('WNACG1:'));
    expect(encoded.contains('\n'), isFalse);
    expect(encoded.trim(), encoded);

    final body = encoded.substring('WNACG1:'.length);
    expect(RegExp(r'^[A-Za-z0-9_-]+={0,2}$').hasMatch(body), isTrue);
    expect(jsonDecode(utf8.decode(base64Url.decode(body))), [
      [1001, '作品 一'],
      [1002, r'Quote " and \ slash /'],
    ]);

    final decoded = decodeReadingList(encoded);
    expect(decoded.length, 2);
    expect(decoded[0].id, 1001);
    expect(decoded[0].title, '作品 一');
    expect(decoded[1].id, 1002);
    expect(decoded[1].title, r'Quote " and \ slash /');
  });

  test('round-trips recommendation and shelf sources with stable dedupe', () {
    const recommendations = [
      SharedWork(id: 11, title: '推荐甲'),
      SharedWork(id: 22, title: '推荐乙'),
      SharedWork(id: 33, title: '推荐丙'),
      SharedWork(id: 22, title: '推荐重复'),
    ];
    const shelf = [
      SharedWork(id: 33, title: '书架重复'),
      SharedWork(id: 44, title: '书架丁'),
      SharedWork(id: 55, title: '书架戊'),
    ];

    final combined = <SharedWork>[...recommendations, ...shelf];
    final decoded = decodeReadingList(encodeReadingList(combined));
    expect(decoded.map((work) => work.id).toList(), [11, 22, 33, 44, 55]);
    expect(decoded.map((work) => work.title).toList(), [
      '推荐甲',
      '推荐乙',
      '推荐丙',
      '书架丁',
      '书架戊',
    ]);
  });

  test('round-trips empty list in canonical form', () {
    expect(encodeReadingList(const []), 'WNACG1:W10=');
    expect(decodeReadingList('WNACG1:W10='), isEmpty);
  });

  test('accepts maxSharedWorks and rejects explicit overflow', () {
    final works = List.generate(
      maxSharedWorks,
      (index) => SharedWork(id: index + 1, title: '作品${index + 1}'),
    );
    final decoded = decodeReadingList(encodeReadingList(works));
    expect(decoded.length, maxSharedWorks);
    expect(decoded.first.id, 1);
    expect(decoded.last.id, maxSharedWorks);
    expect(
      decoded.map((work) => work.id).toSet(),
      works.map((work) => work.id).toSet(),
    );

    expect(
      () =>
          encodeReadingList([...works, const SharedWork(id: 501, title: '超限')]),
      _formatError('列表过大'),
    );
    expect(
      () => decodeReadingList(
        _payload([
          for (var id = 1; id <= maxSharedWorks + 1; id++) [id, 'w$id'],
        ]),
      ),
      _formatError('列表过大'),
    );
    expect(
      () => decodeReadingList(
        _payload([
          for (var i = 0; i <= maxSharedWorks; i++) [1, 'w$i'],
        ]),
      ),
      _formatError('列表过大'),
    );
  });

  test('rejects oversized input before parsing', () {
    _expectInvalid('WNACG1:${'A' * 600000}');
    _expectInvalid('A' * 600000);
  });

  test('rejects unsupported versions, wrappers, and outer whitespace', () {
    final valid = encodeReadingList(const [SharedWork(id: 7, title: '测试')]);
    final body = valid.substring('WNACG1:'.length);

    for (final text in [
      '',
      'WNACG2:$body',
      'WNACG0:$body',
      'WNACG10:$body',
      'WNACG:',
      'wnacg1:$body',
      'WNACG1',
      ' $valid',
      '$valid ',
      '$valid\n',
      '\t$valid',
      '清单：$valid',
      '$valid 复制',
      '"$valid"',
      '`$valid`',
      '$valid$valid',
      'WNACG1: $body',
      'WNACG1:${body.substring(0, 2)} ${body.substring(2)}',
      'WNACG1:${body.substring(0, 2)}\n${body.substring(2)}',
    ]) {
      _expectInvalid(text);
    }
  });

  test('rejects malformed base64 and malformed UTF-8 or JSON bytes', () {
    for (final text in [
      'WNACG1:',
      'WNACG1:W10',
      'WNACG1:W10==',
      'WNACG1:!!!!',
      'WNACG1:QR==',
      'WNACG1:AAAA',
      'WNACG1:${base64Url.encode(utf8.encode('not json'))}',
      'WNACG1:${base64Url.encode(utf8.encode('[] trailing'))}',
      'WNACG1:${base64Url.encode(const [0xFF, 0xFE, 0xFD])}',
    ]) {
      _expectInvalid(text);
    }
  });

  test('rejects nested objects, nulls, wrong shapes, and extra fields', () {
    for (final value in <Object?>[
      null,
      1,
      'text',
      <String, Object?>{},
      {'id': 1, 'title': 'x'},
      [
        {'id': 1, 'title': 'x'},
      ],
      [null],
      [<Object?>[]],
      [
        [1],
      ],
      [
        [1, 'x', 'extra'],
      ],
      [
        ['1', 'x'],
      ],
      [
        [1.0, 'x'],
      ],
      [
        [1, 2],
      ],
      [
        [1, null],
      ],
      [
        [null, 'x'],
      ],
      [
        [true, 'x'],
      ],
      [
        [
          [1, 'x'],
        ],
      ],
      [1, 'x'],
    ]) {
      _expectInvalid(_payload(value));
    }

    final deep = '${'[' * 5000}${']' * 5000}';
    _expectInvalid(_rawJsonPayload(deep));
  });

  test('rejects non-finite JSON numbers in canonical transport', () {
    for (final json in [
      '[1e400]',
      '[-1e400]',
      '[[1e400,"x"]]',
      '[[-1e400,"x"]]',
    ]) {
      expect(
        () => decodeReadingList(_rawJsonPayload(json)),
        _formatError('分享内容无效'),
      );
    }
  });

  test('requires canonical JSON without internal whitespace or escapes', () {
    _expectInvalid(_rawJsonPayload(' [ [ 1 , "x" ] ] '));
    _expectInvalid(_rawJsonPayload(r'[[1,"\u0041"]]'));
    _expectInvalid(_rawJsonPayload('[[1,"x"]]\n'));
  });

  test('enforces WNACG id ranges on encode and decode', () {
    final decoded = decodeReadingList(
      encodeReadingList(const [
        SharedWork(id: 1, title: '最小'),
        SharedWork(id: 0x7FFFFFFF, title: '最大'),
      ]),
    );
    expect(decoded.map((work) => work.id).toList(), [1, 0x7FFFFFFF]);

    for (final badId in [0, -1, 0x80000000, 2147483648, 1 << 40]) {
      expect(
        () => encodeReadingList([SharedWork(id: badId, title: 'x')]),
        throwsA(isA<FormatException>()),
      );
      _expectInvalid(
        _payload([
          [badId, 'x'],
        ]),
      );
    }
  });

  test('treats titles solely as untrusted text and rounds them verbatim', () {
    const titles = [
      '普通标题',
      '日本語タイトル 😀 e\u0301 𠀀',
      '<b>untrusted</b> "quotes" \\ and /',
      'https://example.invalid/a?b=c',
      '  spaced  ',
    ];
    for (var i = 0; i < titles.length; i++) {
      final title = titles[i];
      final decoded = decodeReadingList(
        encodeReadingList([SharedWork(id: 12345 + i, title: title)]),
      );
      expect(decoded.single.id, 12345 + i);
      expect(decoded.single.title, title);
    }
  });

  test('bounds Unicode titles by runes and rejects bad text', () {
    final emoji200 = '😀' * 200;
    final cjk200 = '漢' * 200;
    for (final title in [emoji200, cjk200]) {
      final decoded = decodeReadingList(
        encodeReadingList([SharedWork(id: 1, title: title)]),
      );
      expect(decoded.single.title, title);
      expect(decoded.single.title.runes.length, 200);
    }

    expect(
      () => encodeReadingList([SharedWork(id: 1, title: '😀' * 201)]),
      _formatError('标题过长'),
    );
    expect(
      () => encodeReadingList([SharedWork(id: 1, title: 'a' * 201)]),
      _formatError('标题过长'),
    );
    _expectInvalid(
      _payload([
        [1, 'a' * 201],
      ]),
    );

    for (final badTitle in [
      '',
      '   ',
      '\n',
      'a\nb',
      '\u0000',
      '\u007f',
      '\u0085',
      '\u2028',
      '\u2029',
      String.fromCharCode(0xD800),
      String.fromCharCode(0xDC00),
      'a${String.fromCharCode(0xD800)}b',
    ]) {
      expect(
        () => encodeReadingList([SharedWork(id: 1, title: badTitle)]),
        throwsA(isA<FormatException>()),
      );
      _expectInvalid(
        _payload([
          [1, badTitle],
        ]),
      );
    }

    _expectInvalid(_rawJsonPayload(r'[[1,"\ud800"]]'));
    _expectInvalid(_rawJsonPayload(r'[[1,"\udc00"]]'));
  });

  test('handles a fully loaded max-size Unicode list within bounds', () {
    final maxTitle = '😀' * 200;
    final works = List.generate(
      maxSharedWorks,
      (index) => SharedWork(id: index + 1, title: maxTitle),
    );
    final encoded = encodeReadingList(works);
    final decoded = decodeReadingList(encoded);
    expect(decoded.length, maxSharedWorks);
    expect(decoded.every((work) => work.title == maxTitle), isTrue);
    expect(decoded.first.id, 1);
    expect(decoded.last.id, maxSharedWorks);
  });

  test('encodes and decodes WNACG3 host-aware cross-site same-id works', () {
    const works = [
      SharedWork(id: 100, title: '站点A作品', sourceHost: 'https://A.Example'),
      SharedWork(id: 100, title: '站点B作品', sourceHost: 'b.example'),
      SharedWork(id: 100, title: '站点A重复', sourceHost: 'a.example'),
      SharedWork(id: 101, title: '无站点旧条目'),
    ];
    final encoded = encodeReadingList(works);
    expect(encoded, startsWith('WNACG3:'));

    final decoded = decodeReadingList(encoded);
    expect(decoded, hasLength(3));
    expect(decoded[0].id, 100);
    expect(decoded[0].title, '站点A作品');
    expect(decoded[0].sourceHost, 'a.example');
    expect(decoded[1].id, 100);
    expect(decoded[1].title, '站点B作品');
    expect(decoded[1].sourceHost, 'b.example');
    expect(decoded[2].id, 101);
    expect(decoded[2].title, '无站点旧条目');
    expect(decoded[2].sourceHost, isEmpty);

    // Rejects non-canonical host or wrong tuple length in WNACG3.
    final badHost =
        'WNACG3:${base64Url.encode(utf8.encode(jsonEncode([
          [1, 't', 'UPPER.EXAMPLE'],
        ])))}';
    _expectInvalid(badHost);
    final badLen =
        'WNACG3:${base64Url.encode(utf8.encode(jsonEncode([
          [1, 't'],
        ])))}';
    _expectInvalid(badLen);
  });

  test(
    'encodeReadingListWithNormalizedWorks matches encode+decode for V1, V3, and empty lists',
    () {
      final cases = <List<SharedWork>>[
        const <SharedWork>[],
        const <SharedWork>[
          SharedWork(id: 10, title: '作品A'),
          SharedWork(id: 20, title: '作品B'),
          SharedWork(id: 10, title: '重复A'),
        ],
        const <SharedWork>[
          SharedWork(id: 100, title: '站点A', sourceHost: 'https://A.Example/'),
          SharedWork(id: 100, title: '站点B', sourceHost: 'b.example'),
          SharedWork(id: 100, title: '站点A重复', sourceHost: 'a.example'),
          SharedWork(id: 101, title: '无站点'),
        ],
      ];

      for (final input in cases) {
        final singlePass = encodeReadingListWithNormalizedWorks(input);
        final legacyEncoded = encodeReadingList(input);
        final legacyDecoded = decodeReadingList(legacyEncoded);

        expect(singlePass.encoded, legacyEncoded);
        expect(singlePass.works, hasLength(legacyDecoded.length));
        for (var i = 0; i < legacyDecoded.length; i++) {
          expect(singlePass.works[i].id, legacyDecoded[i].id);
          expect(singlePass.works[i].title, legacyDecoded[i].title);
          expect(singlePass.works[i].sourceHost, legacyDecoded[i].sourceHost);
        }
        expect(
          () => singlePass.works.add(const SharedWork(id: 999, title: 'x')),
          throwsA(isA<UnsupportedError>()),
        );
      }
    },
  );
}
