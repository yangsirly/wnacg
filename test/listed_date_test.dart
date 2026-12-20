import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/basic/entities.dart';

const String _host = 'https://mirror.example.test';

String _cardHtml({
  required int id,
  String infoColsHtml = '',
  String extraInfoHtml = '',
  String title = '示例作品',
  String picAnchorHtml = '',
}) {
  return '''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$title">
      <img src="//t4.mirror.example.test/data/t/$id/cover.webp" />
      $picAnchorHtml
    </a>
  </div>
  <div class="info">
    <div class="title">
      <a href="/photos-index-aid-$id.html" title="$title">$title</a>
    </div>
    $infoColsHtml
    $extraInfoHtml
  </div>
</li>
''';
}

String _listHtml(List<String> cards, {String extraDom = ''}) {
  return '''
<!doctype html>
<html>
<body>
  <div id="bodywrap">
    <div class="gallary_wrap">
      <ul class="cc">
        ${cards.join('\n')}
      </ul>
    </div>
    <div class="paginator"><span class="thispage">1</span></div>
    $extraDom
  </div>
</body>
</html>
''';
}

List<ComicSimple> _parse(
  String html, {
  bool includeListedDate = true,
  int pageNumber = 1,
}) {
  return parseComicListHtml(
    html,
    baseUri: Uri.parse(_host),
    pageNumber: pageNumber,
    includeListedDate: includeListedDate,
  ).comics;
}

void main() {
  group('ComicSimple listedDate contract', () {
    test('existing constructor defaults to null and equality ignores date', () {
      const plain = ComicSimple(
        id: 7,
        cover: 'https://mirror.example.test/c.webp',
        title: 't',
        favouriteId: 0,
      );
      final dated = ComicSimple(
        id: 7,
        cover: 'https://mirror.example.test/c.webp',
        title: 't',
        favouriteId: 0,
        listedDate: DateTime.utc(2024, 2, 29),
      );
      expect(plain.listedDate, isNull);
      expect(dated, equals(plain));
      expect(dated.hashCode, equals(plain.hashCode));
    });
  });

  group('parseComicListHtml listedDate opt-in', () {
    test('default off leaves listedDate null for dated tag-style cards', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 101,
            infoColsHtml: '<div class="info_col">2026-12-01</div>',
          ),
          _cardHtml(
            id: 102,
            infoColsHtml: '<div class="info_col">2012-07-04</div>',
          ),
        ]),
        includeListedDate: false,
      );
      expect(cards.map((c) => c.id).toList(), <int>[101, 102]);
      expect(cards.map((c) => c.listedDate).toList(), <DateTime?>[
        null,
        null,
      ]);
    });

    test('adjacent synthetic cards each keep their own UTC date', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 201,
            infoColsHtml: '<div class="info_col">2026-12-03</div>',
          ),
          _cardHtml(
            id: 202,
            infoColsHtml: '<div class="info_col"> 2024-02-29 </div>',
          ),
          _cardHtml(
            id: 203,
            infoColsHtml: '<div class="info_col">2012-07-04</div>',
          ),
        ]),
      );
      expect(cards.map((c) => c.id).toList(), <int>[201, 202, 203]);
      expect(cards.map((c) => c.listedDate).toList(), <DateTime?>[
        DateTime.utc(2026, 12, 3),
        DateTime.utc(2024, 2, 29),
        DateTime.utc(2012, 7, 4),
      ]);
      for (final comic in cards) {
        expect(comic.listedDate!.isUtc, isTrue);
        expect(comic.listedDate!.hour, 0);
        expect(comic.listedDate!.minute, 0);
        expect(comic.listedDate!.second, 0);
        expect(comic.listedDate!.millisecond, 0);
      }
    });

    test('malformed, out-of-range, and non-leap dates become null', () {
      final cases = <int, String>{
        301: '2023-02-29',
        302: '2024-02-30',
        303: '2024-04-31',
        304: '2024-13-01',
        305: '2024-00-10',
        306: '2024-01-00',
        307: '2024-1-02',
        308: '2024-01-2',
        309: '2024/01/02',
        310: '2024.01.02',
        311: '1899-12-31',
        312: '2100-01-01',
        313: '12024-01-02',
        314: '2024-01-023',
        315: '12:30',
        316: 'not a date',
      };
      final cards = _parse(
        _listHtml([
          for (final entry in cases.entries)
            _cardHtml(
              id: entry.key,
              infoColsHtml: '<div class="info_col">${entry.value}</div>',
            ),
        ]),
      );
      expect(cards.length, cases.length);
      for (final comic in cards) {
        expect(comic.listedDate, isNull, reason: 'id=${comic.id}');
      }
    });

    test('leap day valid but non-leap day invalid', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 401,
            infoColsHtml: '<div class="info_col">2000-02-29</div>',
          ),
          _cardHtml(
            id: 402,
            infoColsHtml: '<div class="info_col">1900-02-29</div>',
          ),
        ]),
      );
      expect(cards[0].listedDate, DateTime.utc(2000, 2, 29));
      expect(cards[1].listedDate, isNull);
    });

    test('missing info_col or empty label becomes null', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(id: 501),
          _cardHtml(id: 502, infoColsHtml: '<div class="info_col"></div>'),
          _cardHtml(
            id: 503,
            infoColsHtml: '<div class="info_col">暂无日期</div>',
          ),
          _cardHtml(
            id: 504,
            infoColsHtml: '<div class="info_col"><span></span></div>',
          ),
        ]),
      );
      expect(cards.length, 4);
      expect(cards.every((c) => c.listedDate == null), isTrue);
    });

    test('disagreeing dates across occurrences or info_col become null', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 601,
            infoColsHtml: '<div class="info_col">2024-01-02</div>',
            extraInfoHtml: '<div class="info_col">2024-01-03</div>',
          ),
          _cardHtml(
            id: 602,
            infoColsHtml:
                '<div class="info_col">2024-01-02 / 2024-01-03</div>',
          ),
          _cardHtml(
            id: 603,
            infoColsHtml:
                '<div class="info_col">2024-01-02 and 2024-02-30</div>',
          ),
          _cardHtml(
            id: 604,
            infoColsHtml:
                '<div class="info_col">2024-01-02</div>'
                '<div class="info_col">2024-01-02</div>',
          ),
        ]),
      );
      expect(cards[0].listedDate, isNull);
      expect(cards[1].listedDate, isNull);
      expect(cards[2].listedDate, isNull);
      expect(cards[3].listedDate, DateTime.utc(2024, 1, 2));
    });

    test('dates in titles, anchors, and non-info_col fields are ignored', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 701,
            title: '作品 2030-09-09',
            infoColsHtml: '<div class="info_col">2024-05-06</div>',
          ),
          _cardHtml(id: 702, title: '作品 2030-09-09'),
          _cardHtml(
            id: 703,
            extraInfoHtml: '<div class="info_date">2030-09-09</div>',
          ),
          _cardHtml(
            id: 704,
            extraInfoHtml:
                '<div class="info"><a href="/photos-index-aid-704.html">2030-09-09</a></div>',
          ),
          _cardHtml(
            id: 705,
            infoColsHtml:
                '<div class="info_col"><span class="title">2030-09-09</span></div>',
          ),
          _cardHtml(
            id: 706,
            title: '无日期作品',
            picAnchorHtml: '<span>2030-09-09</span>',
          ),
        ], extraDom: '''
          <div class="unrelated">2030-09-09</div>
          <li class="gallary_item promo">
            <div class="pic_box">
              <a href="/photos-index-aid-799.html" title="推广 2030-09-09">
                <img src="//t4.mirror.example.test/data/t/799/cover.webp" />
              </a>
            </div>
            <div class="info"><div class="info_col">2030-09-09</div></div>
          </li>
        '''),
      );
      expect(cards.map((c) => c.id).toList(), <int>[
        701,
        702,
        703,
        704,
        705,
        706,
      ]);
      expect(cards[0].listedDate, DateTime.utc(2024, 5, 6));
      for (final comic in cards.skip(1)) {
        expect(comic.listedDate, isNull, reason: 'id=${comic.id}');
      }
    });

    test('script, hidden, and unrelated descendants inside info_col are ignored', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 801,
            infoColsHtml:
                '<div class="info_col">'
                '<script>var d = "2030-09-09";</script>'
                '2024-06-07'
                '</div>',
          ),
          _cardHtml(
            id: 802,
            infoColsHtml:
                '<div class="info_col">'
                '<span style="display: none">2030-09-09</span>'
                '2024-06-08'
                '</div>',
          ),
          _cardHtml(
            id: 803,
            infoColsHtml:
                '<div class="info_col">'
                '<span hidden>2030-09-09</span>'
                '2024-06-09'
                '</div>',
          ),
          _cardHtml(
            id: 804,
            infoColsHtml:
                '<div class="info_col">'
                '<span aria-hidden="true">2030-09-09</span>'
                '2024-06-10'
                '</div>',
          ),
          _cardHtml(
            id: 805,
            infoColsHtml:
                '<div class="info_col"><script>var d = "2024-06-11";</script></div>',
          ),
          _cardHtml(
            id: 806,
            infoColsHtml:
                '<div class="info_col"><noscript>2024-06-12</noscript></div>',
          ),
          _cardHtml(
            id: 807,
            infoColsHtml:
                '<div class="info_col"><span style="display:none">2024-06-13</span></div>',
          ),
          _cardHtml(
            id: 808,
            infoColsHtml:
                '<div class="title">2030-09-09</div><div class="info_col">2024-06-14</div>',
          ),
        ]),
      );
      expect(cards.length, 8);
      expect(cards[0].listedDate, DateTime.utc(2024, 6, 7));
      expect(cards[1].listedDate, DateTime.utc(2024, 6, 8));
      expect(cards[2].listedDate, DateTime.utc(2024, 6, 9));
      expect(cards[3].listedDate, DateTime.utc(2024, 6, 10));
      expect(cards[4].listedDate, isNull);
      expect(cards[5].listedDate, isNull);
      expect(cards[6].listedDate, isNull);
      expect(cards[7].listedDate, DateTime.utc(2024, 6, 14));
    });

    test('hidden ancestor around info_col suppresses its date', () {
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 901,
            infoColsHtml:
                '<div hidden><div class="info_col">2024-07-01</div></div>',
          ),
          _cardHtml(
            id: 902,
            infoColsHtml:
                '<div style="display: none"><div class="info_col">2024-07-02</div></div>',
          ),
          _cardHtml(
            id: 903,
            infoColsHtml:
                '<div class="extra"><div class="info_col">2024-07-03</div></div>',
          ),
        ]),
      );
      expect(cards[0].listedDate, isNull);
      expect(cards[1].listedDate, isNull);
      expect(cards[2].listedDate, DateTime.utc(2024, 7, 3));
    });

    test('blocked-ad descendants inside info_col are ignored', () {
      final deepOpen = '<div>' * 40;
      final deepClose = '</div>' * 40;
      final shallowOpen = '<span>' * 10;
      final shallowClose = '</span>' * 10;
      final cards = _parse(
        _listHtml([
          _cardHtml(
            id: 1101,
            infoColsHtml:
                '<div class="info_col">'
                '<div class="ad">2030-09-09</div>'
                '2024-09-01'
                '</div>',
          ),
          _cardHtml(
            id: 1102,
            infoColsHtml:
                '<div class="info_col">'
                '<div data-adxad-v3="1">2030-09-09</div>'
                '</div>',
          ),
          _cardHtml(
            id: 1103,
            infoColsHtml:
                '<div class="info_col">'
                '<span class="ad_item">2030-09-09</span>'
                '</div>',
          ),
          _cardHtml(
            id: 1104,
            infoColsHtml:
                '<div class="info_col">'
                '<div id="ad-slot"><span>2030-09-09</span></div>'
                '</div>',
          ),
          _cardHtml(
            id: 1105,
            infoColsHtml:
                '<div class="info_col">'
                '<span class="title">2030-09-09</span>'
                '</div>',
          ),
          _cardHtml(
            id: 1106,
            infoColsHtml:
                '<div class="info_col">'
                '$deepOpen'
                '2024-09-06'
                '$deepClose'
                '</div>',
          ),
          _cardHtml(
            id: 1107,
            infoColsHtml:
                '<div class="info_col">'
                '$shallowOpen'
                '2024-09-07'
                '$shallowClose'
                '</div>',
          ),
        ]),
      );
      expect(cards.length, 7);
      expect(cards[0].listedDate, DateTime.utc(2024, 9, 1));
      expect(cards[1].listedDate, isNull);
      expect(cards[2].listedDate, isNull);
      expect(cards[3].listedDate, isNull);
      expect(cards[4].listedDate, isNull);
      expect(cards[5].listedDate, isNull);
      expect(cards[6].listedDate, DateTime.utc(2024, 9, 7));
    });

    test('other listing parsers keep listedDate null', () {
      final html = _listHtml([
        _cardHtml(
          id: 1001,
          infoColsHtml: '<div class="info_col">2024-08-09</div>',
        ),
      ]);
      final uploader = parseUploaderComicListHtml(
        html,
        baseUri: Uri.parse(_host),
        pageNumber: 1,
        currentPath: '/albums-user-uid-1234.html',
      );
      expect(uploader.page.comics.single.listedDate, isNull);

      final search = parseSearchComicListHtml(
        html,
        baseUri: Uri.parse(_host),
        pageNumber: 1,
      );
      expect(search.page.comics.single.listedDate, isNull);
    });
  });
}
