import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart'
    show
        s2tCharactersAsset,
        s2tPhrasesAsset,
        t2sCharactersAsset,
        t2sPhrasesAsset;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/content_convert.dart'
    show ContentConvertMode, resetContentConvertForTest, setContentConvertMode;
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/comic_detail_selectable_title.dart';
import 'package:wnacg/screens/components/images.dart' as images;

const _cover = ValueKey('synthetic cover');
const _title = ValueKey('synthetic title');
const _uploader = ValueKey('synthetic uploader');
const _firstRow = ValueKey('synthetic first preview row');
const _longTitle = '如何让一个非常长的标题正常换行并完整显示而不缩小封面';
const _veryLongTitle =
    '超长极端标题回归测试第一段用于验证手机端详情头部左侧封面与右侧标题元数据上传者底部严格对齐且不会撑高整页布局'
    '超长极端标题回归测试第二段用于验证点击后在原标题位置浮层展开完整标题并支持自然关闭与长按全选复制';
const _lastLine = '完整显示而不缩小封面';
const _coverRatio = images.coverHeight / images.coverWidth;

class _RejectHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('The detail geometry test does not use HTTP.');
  }
}

Future<String> _syntheticDictLoader(String assetPath) async {
  switch (assetPath) {
    case s2tPhrasesAsset:
      return '分类\t分類\n章节\t章節\n页数\t頁數\n';
    case s2tCharactersAsset:
      return '话\t話\n志\t誌\n汉\t漢\n';
    case t2sPhrasesAsset:
      return '同人誌\t同人志\n漢化\t汉化\n';
    case t2sCharactersAsset:
      return '話\t话\n頁\t页\n數\t数\n';
    default:
      throw StateError('Unexpected dictionary asset: $assetPath');
  }
}

Future<void> _mount(
  WidgetTester tester, {
  required Size size,
  double scale = 1,
  bool legacy = false,
  bool withUploader = true,
  bool useSelectableTitle = false,
  String uploaderName = '合成名称',
  String title = '合成标题',
  List<String> labels = const <String>[],
  int chapterCount = 0,
  double? coverWidthOverride,
  ThemeData? theme,
  ScrollController? scrollController,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetPadding);
  final coverWidth = coverWidthOverride ?? detailCoverWidth(size);
  final cover = SizedBox(
    key: _cover,
    width: coverWidth,
    height: coverWidth * _coverRatio,
    child: const ColoredBox(color: Colors.blue),
  );
  final Widget titleWidget = useSelectableTitle
      ? ComicDetailSelectableTitle(title, key: _title)
      : Text(title, key: _title, style: const TextStyle(fontSize: 18));
  final uploader = Text('上传者：$uploaderName', key: _uploader);
  const supplementary = SizedBox(height: 600);
  final firstRow = SizedBox(
    key: _firstRow,
    height: 10 + ((size.width - 56) / 3) * 1.38,
  );

  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        appBar: AppBar(title: const Text('合成详情')),
        body: SingleChildScrollView(
          controller: scrollController,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (legacy) ...[
                const SizedBox(height: 20),
                Center(child: cover),
                const SizedBox(height: 20),
                titleWidget,
                if (withUploader) uploader,
                supplementary,
                firstRow,
              ] else ...[
                ComicDetailOverview(
                  coverWidth: coverWidth,
                  cover: cover,
                  title: titleWidget,
                  uploader: withUploader ? uploader : null,
                  labels: labels,
                  chapterCount: chapterCount,
                ),
                firstRow,
                supplementary,
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _RejectHttp guard;
  HttpOverrides? prior;
  setUp(() {
    prior = HttpOverrides.current;
    guard = _RejectHttp();
    HttpOverrides.global = guard;
    expect(HttpOverrides.current, same(guard));
  });
  tearDown(() {
    try {
      expect(HttpOverrides.current, same(guard));
      expect(guard.attempts, 0);
      debugPrint('DETAIL_LAYOUT_HTTP_ATTEMPTS=${guard.attempts}');
    } finally {
      HttpOverrides.global = prior;
    }
  });

  test(
    'detailCoverWidth stays moderate on Android widths and caps tablets',
    () {
      for (final width in [320.0, 360.0, 390.0, 412.0, 430.0]) {
        final result = detailCoverWidth(Size(width, width * 2));
        expect(result, inInclusiveRange(width * 0.39, width * 0.44));
        expect(result, lessThan(width / 2));
      }
      expect(
        detailCoverWidth(const Size(640, 360)),
        closeTo(detailCoverWidth(const Size(360, 640)), .001),
      );
      expect(detailCoverWidth(const Size(800, 1280)), 220.0);
      expect(detailCoverWidth(Size.zero), 0.0);
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(360, 640),
    const Size(390, 844),
    const Size(430, 932),
    const Size(640, 360),
  ]) {
    testWidgets('$size places metadata below title beside moderate cover', (
      tester,
    ) async {
      await _mount(tester, size: size, legacy: true);
      final baselineCover = tester.getSize(find.byKey(_cover));
      final baselineFirstRowY = tester.getTopLeft(find.byKey(_firstRow)).dy;

      await _mount(
        tester,
        size: size,
        labels: const ['分類：同人誌／漢化', '章節：9 話', '收藏：128'],
        chapterCount: 9,
      );
      final cover = tester.getRect(find.byKey(_cover));
      final title = tester.getRect(find.byKey(_title));
      final metadata = tester.getRect(
        find.byKey(comicDetailOverviewMetadataKey),
      );
      final categoryRow = tester.getRect(
        find.byKey(comicDetailOverviewCategoryRowKey),
      );
      final chapterRow = tester.getRect(
        find.byKey(comicDetailOverviewChapterRowKey),
      );
      final favoriteRow = tester.getRect(
        find.byKey(comicDetailOverviewFavoriteRowKey),
      );
      final uploader = tester.getRect(find.byKey(_uploader));
      final firstRow = tester.getRect(find.byKey(_firstRow));

      expect(cover.width, closeTo(baselineCover.width, .001));
      expect(cover.width, closeTo(detailCoverWidth(size), .001));
      expect(cover.height / cover.width, inInclusiveRange(1.10, 1.62));
      expect(title.left, greaterThan(cover.right));
      expect(title.top, closeTo(cover.top, .001));
      expect(metadata.left, closeTo(title.left, .001));
      expect(metadata.top, greaterThanOrEqualTo(title.bottom + 8 - .001));
      expect(categoryRow.top, lessThan(chapterRow.top));
      expect(chapterRow.top, lessThan(favoriteRow.top));
      expect(uploader.left, closeTo(title.left, .001));
      expect(uploader.top, greaterThan(metadata.bottom));
      expect(cover.bottom, closeTo(uploader.bottom, 0.5));
      expect(firstRow.top, greaterThanOrEqualTo(cover.bottom));
      expect(firstRow.top, lessThan(baselineFirstRowY));
      if (size.width < size.height) {
        final viewport = tester.getRect(find.byType(SingleChildScrollView));
        expect(firstRow.bottom, lessThanOrEqualTo(viewport.bottom - 16));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    '320dp at 2× stacks and keeps long title and metadata untruncated',
    (tester) async {
      await _mount(
        tester,
        size: const Size(320, 568),
        scale: 2,
        title: _longTitle,
        labels: const ['分類：雜誌&短篇／English', '章節：12 話', '收藏：45'],
      );
      final cover = tester.getRect(find.byKey(_cover));
      final title = tester.getRect(find.byKey(_title));
      final metadata = tester.getRect(
        find.byKey(comicDetailOverviewMetadataKey),
      );
      final uploader = tester.getRect(find.byKey(_uploader));
      final expectedWidth = detailCoverWidth(const Size(320, 568));
      expect(cover.width, closeTo(expectedWidth, .001));
      expect(cover.height, closeTo(expectedWidth * _coverRatio, .001));
      expect(title.left, closeTo(cover.left, .001));
      expect(title.top, greaterThan(cover.bottom));
      expect(metadata.top, greaterThan(title.bottom));
      expect(uploader.top, greaterThan(metadata.bottom));

      final titleParagraph = tester.renderObject<RenderParagraph>(
        find.byKey(_title),
      );
      expect(titleParagraph.didExceedMaxLines, isFalse);
      expect(tester.widget<Text>(find.byKey(_title)).data, endsWith(_lastLine));

      final categoryValue = find.text('雜誌&短篇／English');
      expect(categoryValue, findsOneWidget);
      final categoryParagraph = tester.renderObject<RenderParagraph>(
        categoryValue,
      );
      expect(categoryParagraph.didExceedMaxLines, isFalse);

      await tester.ensureVisible(find.byKey(_firstRow));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      expect(tester.getRect(find.byKey(_firstRow)).overlaps(viewport), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('omitted optional params preserve backward-compatible layout', (
    tester,
  ) async {
    await _mount(
      tester,
      size: const Size(360, 640),
      withUploader: false,
      coverWidthOverride: 180,
    );
    expect(find.byKey(comicDetailOverviewMetadataKey), findsNothing);
    expect(find.byKey(_uploader), findsNothing);
    expect(find.byKey(_title), findsOneWidget);
    final cover = tester.getRect(find.byKey(_cover));
    final title = tester.getRect(find.byKey(_title));
    expect(cover.width, 180);
    expect(title.left, greaterThan(cover.right));
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    expect(tester.getRect(find.byKey(_firstRow)).overlaps(viewport), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cleans prefixes, orders slots, deduplicates, and preserves extra real info',
    (tester) async {
      await _mount(
        tester,
        size: const Size(360, 640),
        labels: const [
          '頁數：24P',
          '收藏：128',
          '同人誌／漢化',
          '分類：分類：同人誌／漢化',
          '分类: 同人志/汉化',
          '章節：9 話',
          '章节：9 话',
          '页数: 24P',
          '時間：2024-05-01',
          '全彩',
          '全彩',
        ],
        chapterCount: 9,
      );

      expect(find.text('分類：同人誌／漢化'), findsNothing);
      expect(find.text('同人誌／漢化'), findsOneWidget);
      expect(find.text('9 話'), findsOneWidget);
      expect(find.text('9 话'), findsNothing);
      expect(find.text('128'), findsOneWidget);
      expect(find.text('24P'), findsOneWidget);
      expect(find.text('2024-05-01'), findsOneWidget);
      expect(find.text('全彩'), findsOneWidget);

      final catY = tester.getTopLeft(find.text('同人誌／漢化')).dy;
      final chapY = tester.getTopLeft(find.text('9 話')).dy;
      final favY = tester.getTopLeft(find.text('128')).dy;
      final pagesY = tester.getTopLeft(find.text('24P')).dy;
      final timeY = tester.getTopLeft(find.text('2024-05-01')).dy;
      final extraY = tester.getTopLeft(find.text('全彩')).dy;
      expect(catY, lessThan(chapY));
      expect(chapY, lessThan(favY));
      expect(favY, lessThan(pagesY));
      expect(pagesY, lessThan(timeY));
      expect(timeY, lessThan(extraY));

      final metaGroup = find.byKey(comicDetailOverviewMetadataKey);
      expect(
        find.descendant(of: metaGroup, matching: find.byType(InkWell)),
        findsNothing,
      );
      expect(
        find.descendant(of: metaGroup, matching: find.byType(GestureDetector)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'derives chapter count only when known and never invents favorite counts',
    (tester) async {
      await _mount(
        tester,
        size: const Size(360, 640),
        labels: const ['分類：單行本／漢化', '頁數：24P'],
        chapterCount: 0,
      );
      expect(find.byKey(comicDetailOverviewCategoryRowKey), findsOneWidget);
      expect(find.byKey(comicDetailOverviewChapterRowKey), findsNothing);
      expect(find.byKey(comicDetailOverviewFavoriteRowKey), findsNothing);
      expect(find.text('24P'), findsOneWidget);

      await _mount(
        tester,
        size: const Size(360, 640),
        labels: const ['分類：單行本', '收藏', '收藏：', '加入收藏'],
        chapterCount: 9,
      );
      expect(find.byKey(comicDetailOverviewCategoryRowKey), findsOneWidget);
      expect(find.byKey(comicDetailOverviewChapterRowKey), findsOneWidget);
      expect(find.text('9 话'), findsOneWidget);
      expect(find.byKey(comicDetailOverviewFavoriteRowKey), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'local HTML labels reach ordered overview rows beside the cover',
    (tester) async {
      // Same .uwconn/.uwuinfo structure as site_test.dart; no HTTP involved.
      final baseUri = Uri.parse('https://metadata.example.test');
      for (final sample in [
        (
          category:
              '分類：<a href="/albums-index-cate-1.html">同人誌</a>'
              ' &amp; <a href="/albums-index-cate-2.html">漢化</a>',
          categoryLabel: '分類：同人誌 & 漢化',
          categoryValue: '同人誌 & 漢化',
          chapter: '章節：2 話',
          chapterValue: '2 話',
          favorite: '收藏人數：<span>1,280 人</span>',
          favoriteLabel: '收藏人數：1,280 人',
          favoriteValue: '1,280 人',
        ),
        (
          category: '分类: <a href="/albums-index-cate-2.html">汉化</a>',
          categoryLabel: '分类: 汉化',
          categoryValue: '汉化',
          chapter: '章节数: 3 话',
          chapterValue: '3 话',
          favorite: '收藏数: <span>0</span>',
          favoriteLabel: '收藏数: 0',
          favoriteValue: '0',
        ),
      ]) {
        final info = site.parseComicInfoHtml('''
<div class="uwconn">
  <label>${sample.category}</label><label>${sample.chapter}</label>
  <label>${sample.favorite}</label><label>頁數：24P</label>
  <label hidden>收藏：999</label>
  <a href="/users-users_fav.html">加入收藏</a>
</div>
<div class="uwuinfo"><p>本地上传者</p></div>
''', baseUri: baseUri);
        expect(info.comicInfo.labels, [
          sample.categoryLabel,
          sample.chapter,
          sample.favoriteLabel,
          '頁數：24P',
        ]);
        expect(info.uploader.name, '本地上传者');
        await _mount(
          tester,
          size: const Size(360, 640),
          labels: site.filterVisibleComicLabels(info.comicInfo.labels),
          chapterCount: 9, // Explicit source label takes precedence.
          uploaderName: info.uploader.name,
        );
        for (final entry in [
          (comicDetailOverviewCategoryRowKey, sample.categoryValue),
          (comicDetailOverviewChapterRowKey, sample.chapterValue),
          (comicDetailOverviewFavoriteRowKey, sample.favoriteValue),
        ]) {
          expect(
            find.descendant(
              of: find.byKey(entry.$1),
              matching: find.text(entry.$2),
            ),
            findsOneWidget,
          );
        }
        final cover = tester.getRect(find.byKey(_cover));
        final title = tester.getRect(find.byKey(_title));
        final metadata = tester.getRect(
          find.byKey(comicDetailOverviewMetadataKey),
        );
        expect(title.left, greaterThan(cover.right));
        expect(metadata.left, closeTo(title.left, .001));
        expect(metadata.top, greaterThanOrEqualTo(title.bottom + 8 - .001));
        final rows = [
          comicDetailOverviewCategoryRowKey,
          comicDetailOverviewChapterRowKey,
          comicDetailOverviewFavoriteRowKey,
        ];
        expect(
          tester.getTopLeft(find.byKey(rows[0])).dy,
          lessThan(tester.getTopLeft(find.byKey(rows[1])).dy),
        );
        expect(
          tester.getTopLeft(find.byKey(rows[1])).dy,
          lessThan(tester.getTopLeft(find.byKey(rows[2])).dy),
        );
        expect(find.text('上传者：本地上传者'), findsOneWidget);
        final uploaderRect = tester.getRect(find.byKey(_uploader));
        expect(uploaderRect.top, greaterThan(metadata.bottom));
        expect(cover.bottom, closeTo(uploaderRect.bottom, 0.5));
        expect(find.text('999'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'local parent and leaf HTML never invent missing chapter or favorite counts',
    (tester) async {
      final baseUri = Uri.parse('https://metadata.example.test');
      for (final isSeries in [true, false]) {
        final html =
            '''
<div class="uwconn"><label>分類：單行本</label><label>頁數：24P</label>
  <button>收藏 (128)</button>
</div>
<div class="uwuinfo"><p>本地上传者</p></div>
${isSeries ? '''
<div class="sr_compact">
  <a href="/photos-slide-aid-700001-sid-700000.html">第1話</a>
  <a href="/photos-slide-aid-700002-sid-700000.html">第2話</a>
</div>''' : ''}
''';
        final info = site.parseComicInfoHtml(html, baseUri: baseUri);
        final chapters = site
            .parseComicChaptersHtml(html, comicId: 700000, baseUri: baseUri)
            .comics;
        expect(info.comicInfo.labels, ['分類：單行本', '頁數：24P']);
        expect(chapters.length, isSeries ? 2 : 0);
        await _mount(
          tester,
          size: const Size(360, 640),
          labels: info.comicInfo.labels,
          chapterCount: chapters.length,
          uploaderName: info.uploader.name,
        );
        expect(find.byKey(comicDetailOverviewCategoryRowKey), findsOneWidget);
        expect(
          find.byKey(comicDetailOverviewChapterRowKey),
          isSeries ? findsOneWidget : findsNothing,
        );
        expect(find.text('2 话'), isSeries ? findsOneWidget : findsNothing);
        expect(find.byKey(comicDetailOverviewFavoriteRowKey), findsNothing);
        expect(find.text('24P'), findsOneWidget);
        expect(find.text('上传者：本地上传者'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('local labeled favorite actions are not counts', (tester) async {
    for (final action in ['加入收藏', '添加到收藏', '請先登入', '收藏 (128)']) {
      final info = site.parseComicInfoHtml('''
<div class="uwconn"><label>分類：單行本</label>
  <label>收藏：<button>$action</button></label>
</div>
''', baseUri: Uri.parse('https://metadata.example.test'));
      // The shared parser passes this visible label through unchanged.
      expect(info.comicInfo.labels, ['分類：單行本', '收藏：$action']);
      await _mount(
        tester,
        size: const Size(360, 640),
        labels: info.comicInfo.labels,
        withUploader: false,
      );
      expect(find.byKey(comicDetailOverviewCategoryRowKey), findsOneWidget);
      expect(find.byKey(comicDetailOverviewFavoriteRowKey), findsNothing);
      expect(find.text(action), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'applies reactive script conversion across off, t2s, and s2t in dark theme',
    (tester) async {
      resetContentConvertForTest(assetLoader: _syntheticDictLoader);
      addTearDown(resetContentConvertForTest);

      await _mount(
        tester,
        size: const Size(360, 640),
        theme: ThemeData.dark(useMaterial3: false),
        labels: const ['分類：同人誌／漢化', '章節：9 話', '頁數：24P'],
      );
      expect(find.text('分类'), findsOneWidget);
      expect(find.text('同人誌／漢化'), findsOneWidget);
      expect(find.text('章节'), findsOneWidget);
      expect(find.text('9 話'), findsOneWidget);
      expect(find.text('页数'), findsOneWidget);

      await setContentConvertMode(ContentConvertMode.t2s, persist: false);
      await tester.pump();
      expect(find.text('同人志／汉化'), findsOneWidget);
      expect(find.text('9 话'), findsOneWidget);

      await setContentConvertMode(ContentConvertMode.s2t, persist: false);
      await tester.pump();
      expect(find.text('分類'), findsOneWidget);
      expect(find.text('章節'), findsOneWidget);
      expect(find.text('頁數'), findsOneWidget);
      expect(find.text('同人誌／漢化'), findsOneWidget);
      expect(find.text('9 話'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '320dp and 360dp align cover and uploader bottoms across short, medium, very long titles, and text scales',
    (tester) async {
      final cases = <(Size, double)>[
        (const Size(320, 568), 1.0),
        (const Size(320, 568), 1.3),
        (const Size(360, 640), 1.0),
        (const Size(360, 640), 1.3),
        (const Size(360, 640), 1.5),
      ];
      const titles = <String>['短标题', '中等长度标题在右侧栏自动排布', _veryLongTitle];
      for (final (size, scale) in cases) {
        for (final title in titles) {
          await _mount(
            tester,
            size: size,
            scale: scale,
            useSelectableTitle: true,
            title: title,
            labels: const ['分類：同人誌／漢化', '章節：12 話', '收藏：1,280'],
            chapterCount: 12,
          );
          final cover = tester.getRect(find.byKey(_cover));
          final titleRect = tester.getRect(find.byKey(_title));
          final metadata = tester.getRect(
            find.byKey(comicDetailOverviewMetadataKey),
          );
          final uploader = tester.getRect(find.byKey(_uploader));
          final overviewSize = tester.getSize(find.byType(ComicDetailOverview));

          expect(titleRect.left, greaterThan(cover.right));
          expect(titleRect.top, closeTo(cover.top, 0.5));
          expect(
            metadata.top,
            greaterThanOrEqualTo(titleRect.bottom + 8 - 0.5),
          );
          expect(uploader.top, greaterThan(metadata.bottom));
          expect(cover.bottom, closeTo(uploader.bottom, 0.5));
          expect(cover.height / cover.width, inInclusiveRange(1.10, 1.62));
          expect(find.text('展开'), findsNothing);
          if (title == _veryLongTitle) {
            expect(
              find.byKey(comicDetailTitleTruncationFadeKey),
              findsOneWidget,
            );
            expect(
              overviewSize.height,
              lessThanOrEqualTo(cover.width * 1.62 + 16.5),
            );
          }
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'very long title with extra metadata rows aligns bottoms without blank space under cover',
    (tester) async {
      await _mount(
        tester,
        size: const Size(360, 640),
        useSelectableTitle: true,
        title: _veryLongTitle,
        labels: const [
          '分類：同人誌／漢化',
          '章節：12 話',
          '收藏：1,280',
          '頁數：24P',
          '時間：2026-01-01',
        ],
        chapterCount: 12,
      );
      final cover = tester.getRect(find.byKey(_cover));
      final titleRect = tester.getRect(find.byKey(_title));
      final metadata = tester.getRect(
        find.byKey(comicDetailOverviewMetadataKey),
      );
      final uploader = tester.getRect(find.byKey(_uploader));

      expect(titleRect.left, greaterThan(cover.right));
      expect(metadata.top, greaterThanOrEqualTo(titleRect.bottom + 8 - 0.5));
      expect(uploader.top, greaterThan(metadata.bottom));
      expect(cover.bottom, closeTo(uploader.bottom, 0.5));
      expect(cover.height / cover.width, inInclusiveRange(1.10, 1.62));
      expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
      expect(find.text('展开'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'floating full-title layer preserves exact overview geometry before, expanded, and after dismissal',
    (tester) async {
      for (final (size, theme) in <(Size, ThemeData?)>[
        (const Size(320, 568), null),
        (const Size(360, 640), ThemeData.dark()),
      ]) {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await _mount(
          tester,
          size: size,
          theme: theme,
          useSelectableTitle: true,
          scrollController: scrollController,
          title: _veryLongTitle,
          labels: const ['分類：同人誌／漢化', '章節：9 話', '收藏：128'],
          chapterCount: 9,
        );

        final coverBefore = tester.getRect(find.byKey(_cover));
        final titleBefore = tester.getRect(find.byKey(_title));
        final metaBefore = tester.getRect(
          find.byKey(comicDetailOverviewMetadataKey),
        );
        final uploaderBefore = tester.getRect(find.byKey(_uploader));
        final firstRowBefore = tester.getRect(find.byKey(_firstRow));
        final overviewBefore = tester.getSize(find.byType(ComicDetailOverview));

        void expectUnchangedGeometry() {
          expect(tester.getRect(find.byKey(_cover)), coverBefore);
          expect(tester.getRect(find.byKey(_title)), titleBefore);
          expect(
            tester.getRect(find.byKey(comicDetailOverviewMetadataKey)),
            metaBefore,
          );
          expect(tester.getRect(find.byKey(_uploader)), uploaderBefore);
          expect(tester.getRect(find.byKey(_firstRow)), firstRowBefore);
          expect(
            tester.getSize(find.byType(ComicDetailOverview)),
            overviewBefore,
          );
          expect(scrollController.offset, 0.0);
        }

        expect(coverBefore.bottom, closeTo(uploaderBefore.bottom, 0.5));
        expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(find.text('展开'), findsNothing);

        await tester.tap(find.byKey(_title));
        await tester.pumpAndSettle();

        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        final floatingRect = tester.getRect(
          find.byKey(comicDetailTitleFloatingLayerKey),
        );
        expect(floatingRect.height, greaterThan(titleBefore.height));
        expect(floatingRect.left, greaterThanOrEqualTo(0));
        expect(floatingRect.top, greaterThanOrEqualTo(0));
        expect(floatingRect.right, lessThanOrEqualTo(size.width));
        expect(floatingRect.bottom, lessThanOrEqualTo(size.height));
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        expect(editable.controller.text, _veryLongTitle);
        expectUnchangedGeometry();

        // Dismiss via outside tap.
        await tester.tapAt(Offset(20, size.height - 40));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expectUnchangedGeometry();

        // Re-open and dismiss via Back without popping the page.
        await tester.tap(find.byKey(_title));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        await Navigator.of(tester.element(find.byKey(_title))).maybePop();
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(find.byType(ComicDetailOverview), findsOneWidget);
        expectUnchangedGeometry();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'jmId copy chip renders JM<id>, copies JM<id> on tap and long-press, keeps cover and right column bottom-aligned, and hides when absent or invalid',
    (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(
              (call.arguments as Map<Object?, Object?>)['text'] as String,
            );
            return null;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      const coverKey = Key('ALIGN_TEST_COVER');
      const uploaderKey = Key('ALIGN_TEST_UPLOADER');

      for (final scale in [1.0, 2.0]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 640);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ComicDetailOverview(
                  coverWidth: detailCoverWidth(const Size(360, 640)),
                  cover: const ColoredBox(key: coverKey, color: Colors.blue),
                  title: const Text('测试标题', style: TextStyle(fontSize: 16)),
                  labels: const ['分类：同人志', '章节：3 话'],
                  chapterCount: 3,
                  jmId: '412345',
                  uploader: const Text('上传者：测试', key: uploaderKey),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final chipFinder = find.byKey(comicDetailOverviewJmIdChipKey);
        expect(chipFinder, findsOneWidget);
        expect(find.text('JM412345'), findsOneWidget);
        expect(find.textContaining('#'), findsNothing);
        expect(tester.takeException(), isNull);

        final chipSize = tester.getSize(chipFinder);
        expect(
          chipSize.width,
          greaterThanOrEqualTo(48.0),
          reason: 'JM chip width must meet 48dp touch target at scale $scale',
        );
        expect(
          chipSize.height,
          greaterThanOrEqualTo(48.0),
          reason: 'JM chip height must meet 48dp touch target at scale $scale',
        );

        final coverRect = tester.getRect(find.byKey(coverKey));
        final chipRect = tester.getRect(chipFinder);
        expect(
          chipRect.top,
          greaterThanOrEqualTo(coverRect.bottom - 0.5),
          reason: 'JM chip must sit in dedicated strip below overview header',
        );

        if (scale == 1.0) {
          final uploaderBottom = tester
              .getBottomRight(find.byKey(uploaderKey))
              .dy;
          expect(
            (coverRect.bottom - uploaderBottom).abs(),
            lessThanOrEqualTo(0.5),
            reason:
                'Cover bottom and uploader bottom must align with JM chip below header',
          );
        }

        await tester.tap(chipFinder);
        await tester.pumpAndSettle();
        expect(copied.last, 'JM412345');

        await tester.longPress(chipFinder);
        await tester.pumpAndSettle();
        expect(copied.last, 'JM412345');
      }

      // Verify strict bottom alignment when JM chip is hidden (with uploader).
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicDetailOverview(
              coverWidth: detailCoverWidth(const Size(360, 640)),
              cover: const ColoredBox(key: coverKey, color: Colors.blue),
              title: const Text('无 JM 号标题', style: TextStyle(fontSize: 16)),
              labels: const ['分类：同人志', '章节：3 话'],
              chapterCount: 3,
              uploader: const Text('上传者：测试', key: uploaderKey),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);
      final coverRectNoJm = tester.getRect(find.byKey(coverKey));
      final uploaderBottomNoJm = tester
          .getBottomRight(find.byKey(uploaderKey))
          .dy;
      expect(
        (coverRectNoJm.bottom - uploaderBottomNoJm).abs(),
        lessThanOrEqualTo(0.5),
        reason: 'Cover bottom and uploader bottom must align without JM chip',
      );

      // Verify JM chip sits below header with 48dp hit target when uploader is absent.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicDetailOverview(
              coverWidth: detailCoverWidth(const Size(360, 640)),
              cover: const ColoredBox(key: coverKey, color: Colors.blue),
              title: const Text('无上传者但有 JM 号', style: TextStyle(fontSize: 16)),
              labels: const ['分类：同人志', '章节：3 话'],
              chapterCount: 3,
              jmId: '654321',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final soloChip = find.byKey(comicDetailOverviewJmIdChipKey);
      expect(soloChip, findsOneWidget);
      final coverRectSoloJm = tester.getRect(find.byKey(coverKey));
      final soloChipRect = tester.getRect(soloChip);
      expect(soloChipRect.width, greaterThanOrEqualTo(48.0));
      expect(soloChipRect.height, greaterThanOrEqualTo(48.0));
      expect(
        soloChipRect.top,
        greaterThanOrEqualTo(coverRectSoloJm.bottom - 0.5),
        reason:
            'JM chip must sit in dedicated strip below cover when uploader is absent',
      );

      // Invalid jmId hides the chip and does not reserve empty space.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicDetailOverview(
              coverWidth: 140,
              cover: ColoredBox(key: coverKey, color: Colors.blue),
              title: Text('无效编号'),
              jmId: '0',
              reserveJmIdSlot: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);
      final invalidOverviewHeight = tester
          .getSize(find.byType(ComicDetailOverview))
          .height;
      final invalidCoverBottom = tester.getRect(find.byKey(coverKey)).bottom;
      expect(
        (invalidOverviewHeight - invalidCoverBottom).abs(),
        lessThanOrEqualTo(0.5),
        reason: 'Invalid jmId must not reserve an empty 48dp strip',
      );
    },
  );

  testWidgets(
    'reserving JM-ID slot prevents layout shift and preserves side-by-side header when jmId arrives asynchronously',
    (tester) async {
      const coverKey = Key('RESERVED_JM_COVER');
      const titleKey = Key('RESERVED_JM_TITLE');
      const uploaderKey = Key('RESERVED_JM_UPLOADER');
      const belowSiblingKey = Key('RESERVED_JM_BELOW_SIBLING');

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      Widget buildSubject({String? jmId, required bool reserveJmIdSlot}) {
        return MaterialApp(
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ComicDetailOverview(
                  coverWidth: detailCoverWidth(const Size(360, 640)),
                  cover: const ColoredBox(key: coverKey, color: Colors.blue),
                  title: const Text(
                    '夏日祭典同人合集 第一卷 很长的标题测试换行稳定',
                    key: titleKey,
                    style: TextStyle(fontSize: 16),
                  ),
                  labels: const ['分类：同人志', '章节：3 话', '收藏：1280'],
                  chapterCount: 3,
                  jmId: jmId,
                  reserveJmIdSlot: reserveJmIdSlot,
                  uploader: const Text('上传者：星海汉化组', key: uploaderKey),
                ),
                const SizedBox(key: belowSiblingKey, height: 48),
              ],
            ),
          ),
        );
      }

      await tester.pumpWidget(buildSubject(jmId: null, reserveJmIdSlot: true));
      await tester.pumpAndSettle();

      expect(find.byKey(comicDetailOverviewJmIdChipKey), findsNothing);
      final coverRectBefore = tester.getRect(find.byKey(coverKey));
      final titleRectBefore = tester.getRect(find.byKey(titleKey));
      final uploaderRectBefore = tester.getRect(find.byKey(uploaderKey));
      final overviewHeightBefore = tester
          .getSize(find.byType(ComicDetailOverview))
          .height;
      final belowTopBefore = tester.getTopLeft(find.byKey(belowSiblingKey)).dy;

      // Verify side-by-side header layout and bottom alignment before arrival.
      expect(titleRectBefore.left, greaterThan(coverRectBefore.right));
      expect(
        (coverRectBefore.bottom - uploaderRectBefore.bottom).abs(),
        lessThanOrEqualTo(0.5),
      );

      // Transition to resolved JM-ID (simulating async lookup completion).
      await tester.pumpWidget(
        buildSubject(jmId: '412345', reserveJmIdSlot: false),
      );
      await tester.pump();

      expect(
        tester.getTopLeft(find.byKey(belowSiblingKey)).dy,
        closeTo(belowTopBefore, 0.01),
        reason: 'Zero vertical shift on first frame of JM-ID arrival',
      );

      await tester.pumpAndSettle();

      final coverRectAfter = tester.getRect(find.byKey(coverKey));
      final titleRectAfter = tester.getRect(find.byKey(titleKey));
      final uploaderRectAfter = tester.getRect(find.byKey(uploaderKey));
      final overviewHeightAfter = tester
          .getSize(find.byType(ComicDetailOverview))
          .height;
      final belowTopAfter = tester.getTopLeft(find.byKey(belowSiblingKey)).dy;
      final chipFinder = find.byKey(comicDetailOverviewJmIdChipKey);

      expect(chipFinder, findsOneWidget);
      expect(tester.getSize(chipFinder).width, greaterThanOrEqualTo(48.0));
      expect(tester.getSize(chipFinder).height, greaterThanOrEqualTo(48.0));
      expect(titleRectAfter.left, greaterThan(coverRectAfter.right));
      expect(coverRectAfter, equals(coverRectBefore));
      expect(uploaderRectAfter, equals(uploaderRectBefore));
      expect(overviewHeightAfter, closeTo(overviewHeightBefore, 0.01));
      expect(belowTopAfter, closeTo(belowTopBefore, 0.01));
      expect(tester.takeException(), isNull);
    },
  );
}
