import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart';
import 'package:wnacg/lab/comments/comments_parser.dart';

void main() {
  final base = Uri.parse('https://www.wnacg.buzz/');
  const image = '<img src="//t4.wnimg2.cfd/data/t/11.webp">';
  const path = '/photos-index-aid-11.html';
  const card = '''<li><a class="ImgA" href="$path">$image</a>
    <a class="txtA">完整的測試作品</a><span class="info">32張圖片，創建於2026-01-02</span></li>''';
  const grid =
      '<div class="imgBox"><ul id="classify_container">$card</ul></div>';
  const detail = '''<div class="Introduct_Sub">
    <div id="Cover"><img src="////t4.wnimg2.cfd/data/t/11.webp"></div>
    <div class="sub_r"><p><a class="introName" href="/albums-user-uid-7.html">作者</a></p>
    <a href="/albums-index-cate-1.html">分類甲</a>
    <span class="date">32P · 收藏 100</span></div></div>
    <div id="mo-tags-wrap"><a class="dv-tag" href="/albums-index-tag-A.html">A</a>
    <a class="dv-tag" href="https://example.org/albums-index-tag-B.html">B</a>
    <a href="#">編輯</a></div><div class="dv-desc-text">測試簡介</div>''';

  test('mobile home and albums keep titles, counts, dates and pagination', () {
    for (final html in [
      grid,
      grid.replaceFirst('id="classify_container"', 'class="col_3_2"'),
    ]) {
      final result = parseComicListHtml(
        '''$html<div class="block-pagination"><div class="page">
        <a href="/albums-index-page-90.html">90</a></div></div>''',
        baseUri: base,
        pageNumber: 1,
        includeListedDate: true,
      );
      expect(result.maxPage, 90);
      final c = result.comics.single;
      expect(c.title, '完整的測試作品');
      expect(c.id, 11);
      expect(c.cover, 'https://t4.wnimg2.cfd/data/t/11.webp');
      expect(c.pageCount, 32);
      expect(c.listedDate, DateTime.utc(2026, 1, 2));
    }
  });

  test(
    'mobile search distinguishes overlay text from badges and empty results',
    () {
      const html =
          '''<div class="imgBox"><ul id="classify_container">
      <li><a class="ImgA" href="$path">$image<span>排名</span><span>完整的搜索標題</span></a></li>
      <li><a class="ImgA" href="https://example.org$path">$image<span>其他站點</span></a></li>
      </ul></div>''';
      expect(
        parseSearchComicListHtml(
          html,
          baseUri: base,
          pageNumber: 1,
        ).page.comics.single.title,
        '完整的搜索標題',
      );
      expect(
        parseSearchComicListHtml(
          grid.replaceFirst(card, ''),
          baseUri: base,
          pageNumber: 1,
        ).page.comics,
        isEmpty,
      );
    },
  );

  test(
    'mobile rank ignores ordinal and uploader, preserves official count',
    () {
      final c = parseComicListHtml(
        '''<div class="UpdateList"><div class="itemBox">
      <div class="itemImg"><a title="完整榜單標題" href="$path">$image</a></div>
      <div class="itemTxt"><p class="txtItme"><a>作者</a></p><p class="txtItme">共42張</p></div>
      <span>1</span></div></div>''',
        baseUri: base,
        pageNumber: 1,
      ).comics.single;
      expect(c.title, '完整榜單標題');
      expect(c.pageCount, 42);
    },
  );

  test('mobile uploader only follows a matching cursor', () {
    final page = parseUploaderComicListHtml(
      '''$grid<div class="block-pagination"><div class="page">
      <span class="next"><a href="/albums-user-uid-7-cursor-11.html">後頁</a></span></div></div>''',
      baseUri: base,
      pageNumber: 1,
      currentPath: '/albums-user-uid-7.html',
    );
    expect(page.nextPagePath, '/albums-user-uid-7-cursor-11.html');
  });

  test(
    'mobile detail normalizes cover and keeps only real tags and metadata',
    () async {
      final result = await comicDetail(
        host: base.host,
        id: 11,
        client: MockClient(
          (_) async => http.Response(
            detail,
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      expect(result.info.uploader.uid, '7');
      expect(result.info.uploader.name, '作者');
      final info = result.info.comicInfo;
      expect(info.tags, ['A']);
      expect(info.labels.first, '分類：分類甲');
      expect(info.description, '測試簡介');
      expect(info.pageCount, 32);
      expect(info.favoriteCount, 100);
      expect(result.preview?.coverUrl, 'https://t4.wnimg2.cfd/data/t/11.webp');
      expect(result.preview?.thumbnails, isEmpty);
    },
  );

  test('mobile series uses chapter title, rejects a mismatched child id', () {
    final series = detail.replaceFirst('32P', '2 話');
    final html = '''$series<ul id="dv-ch-list">
      <li data-chid="22"><a href="/photos-slide-aid-22-sid-11.html" title="完整章節名稱"><span>第1話</span></a></li>
      <li data-chid="23"><a href="/photos-slide-aid-24-sid-11.html">第2話</a></li></ul>''';
    expect(parseComicInfoHtml(html, baseUri: base).comicInfo.pageCount, isNull);
    expect(
      parseComicChaptersHtml(
        html,
        comicId: 11,
        baseUri: base,
      ).comics.single.title,
      '完整章節名稱',
    );
  });

  test('sticker-only comments retain text without arbitrary image labels', () {
    final node = parseFragment(
      '''<div class="plText"><img class="cmt-st cmt-st-solo" alt="[微笑]">
      <img alt="[廣告]"><img class="cmt-st" alt="link"></div>''',
    ).querySelector('.plText');
    expect(extractPlainText(node), '[微笑]');
  });
}
