import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart';

const String _testHost = 'https://mirror.example.test';
const String _tag = '漢化';
const String _encodedTag = '%E6%BC%A2%E5%8C%96';

http.Response _utf8Response(
  String body, {
  int statusCode = 200,
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html'},
  );
}

String _tagListHtml({
  int comicId = 420001,
  String title = '',
  String extraBody = '',
  String paginatorHtml = '',
}) {
  return '''
<!doctype html>
<html>
<head><title>$title</title></head>
<body>
  $extraBody
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$comicId.html" title="示例作品">
            <img src="//t4.mirror.example.test/data/t/$comicId/01.webp" />
          </a>
        </div>
      </li>
    </ul>
  </div>
  $paginatorHtml
</body>
</html>
''';
}

String _markerPaginator(int page) {
  return '<div class="f_left paginator">'
      '<span class="thispage">$page</span>'
      '</div>';
}

void main() {
  group('fetchComic tag page identity', () {
    test('propagates clamped .thispage marker instead of requested page',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(
          _tagListHtml(
            comicId: 420003,
            paginatorHtml: _markerPaginator(3),
          ),
        );
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 5,
        client: client,
      );

      expect(requestedPaths, <String>[
        '/albums-index-page-5-tag-$_encodedTag.html',
      ]);
      expect(result.currentPage, 3);
      expect(result.comics.single.id, 420003);
    });

    test('accepts matching .thispage marker for a normal deep page', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/albums-index-page-2-tag-$_encodedTag.html');
        return _utf8Response(
          _tagListHtml(
            comicId: 420002,
            paginatorHtml: _markerPaginator(2),
          ),
        );
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 2,
        client: client,
      );

      expect(result.currentPage, 2);
      expect(result.comics.single.id, 420002);
    });

    test('falls back to requested page when .thispage marker is missing',
        () async {
      final client = MockClient((request) async {
        return _utf8Response(
          _tagListHtml(
            paginatorHtml: '<div class="f_left paginator">'
                '<a href="/albums-index-page-1-tag-$_encodedTag.html">1</a>'
                '<a href="/albums-index-page-4-tag-$_encodedTag.html">4</a>'
                '</div>',
          ),
        );
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 3,
        client: client,
      );

      expect(result.currentPage, 3);
    });

    test('does not infer page identity from title or body text', () async {
      final client = MockClient((request) async {
        return _utf8Response(
          _tagListHtml(
            title: '第9頁 - 漢化',
            extraBody: '<h1>第9頁</h1><p>page 9 of 20</p>',
            paginatorHtml: '<div class="f_left paginator">'
                '<a href="/albums-index-page-1-tag-$_encodedTag.html">1</a>'
                '</div>',
          ),
        );
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 2,
        client: client,
      );

      expect(result.currentPage, 2);
    });

    test('fails closed on conflicting .thispage markers across decks',
        () async {
      final client = MockClient((request) async {
        return _utf8Response(
          _tagListHtml(
            paginatorHtml: '${_markerPaginator(2)}'
                '<div class="f_right paginator">'
                '<span class="thispage">3</span>'
                '</div>',
          ),
        );
      });

      await expectLater(
        fetchComic(
          host: _testHost,
          filterName: 'tag',
          filterValue: _tag,
          pageNumber: 2,
          client: client,
        ),
        throwsA(isA<SiteParseException>()),
      );
    });

    test('accepts agreeing .thispage markers across decks', () async {
      final client = MockClient((request) async {
        return _utf8Response(
          _tagListHtml(
            paginatorHtml: '${_markerPaginator(4)}'
                '<div class="f_right paginator">'
                '<span class="thispage">4</span>'
                '</div>',
          ),
        );
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 2,
        client: client,
      );

      expect(result.currentPage, 4);
    });

    test('uses same-tag final response URL page when marker is absent',
        () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        if (request.url.path ==
            '/albums-index-page-5-tag-$_encodedTag.html') {
          return http.Response('', 302, headers: const <String, String>{
            'location': '/albums-index-page-3-tag-$_encodedTag.html',
          });
        }
        if (request.url.path ==
            '/albums-index-page-3-tag-$_encodedTag.html') {
          return _utf8Response(_tagListHtml(comicId: 420003));
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 5,
        client: client,
      );

      expect(requestedPaths, <String>[
        '/albums-index-page-5-tag-$_encodedTag.html',
        '/albums-index-page-3-tag-$_encodedTag.html',
      ]);
      expect(result.currentPage, 3);
      expect(result.comics.single.id, 420003);
    });

    test('treats same-tag page-1 shorthand final URL as page 1', () async {
      final client = MockClient((request) async {
        if (request.url.path ==
            '/albums-index-page-4-tag-$_encodedTag.html') {
          return http.Response('', 302, headers: const <String, String>{
            'location': '/albums-index-tag-$_encodedTag.html',
          });
        }
        if (request.url.path == '/albums-index-tag-$_encodedTag.html') {
          return _utf8Response(_tagListHtml(comicId: 420001));
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 4,
        client: client,
      );

      expect(result.currentPage, 1);
    });

    test('ignores final response URL mismatch for a different tag', () async {
      final client = MockClient((request) async {
        if (request.url.path ==
            '/albums-index-page-4-tag-$_encodedTag.html') {
          return http.Response('', 302, headers: const <String, String>{
            'location':
                '/albums-index-page-1-tag-%E5%85%B6%E4%BB%96.html',
          });
        }
        if (request.url.path ==
            '/albums-index-page-1-tag-%E5%85%B6%E4%BB%96.html') {
          return _utf8Response(_tagListHtml(comicId: 420010));
        }
        return _utf8Response('not found', statusCode: 404);
      });

      final result = await fetchComic(
        host: _testHost,
        filterName: 'tag',
        filterValue: _tag,
        pageNumber: 4,
        client: client,
      );

      expect(result.currentPage, 4);
    });

    test('non-tag listings ignore tag markers and marker conflicts', () async {
      final requestedPaths = <String>[];
      final client = MockClient((request) async {
        requestedPaths.add(request.url.path);
        return _utf8Response(
          _tagListHtml(
            paginatorHtml: '${_markerPaginator(1)}'
                '<div class="f_right paginator">'
                '<span class="thispage">2</span>'
                '</div>',
          ),
        );
      });

      final category = await fetchComic(
        host: _testHost,
        filterName: 'cate',
        filterValue: '5',
        pageNumber: 4,
        client: client,
      );
      final all = await fetchComic(
        host: _testHost,
        filterName: '',
        filterValue: '',
        pageNumber: 3,
        client: client,
      );

      expect(requestedPaths, <String>[
        '/albums-index-page-4-cate-5.html',
        '/albums-index-page-3.html',
      ]);
      expect(category.currentPage, 4);
      expect(all.currentPage, 3);
    });
  });
}
