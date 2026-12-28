import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/download_info_screen.dart';

const String _testHost = 'https://mirror.example.test';

/// Minimal valid 1x1 transparent PNG bytes for offline image fixtures.
final List<int> _tinyPngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsyncWithPump<T>(
    WidgetTester tester,
    Future<T> Function() action, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final stopwatch = Stopwatch()..start();
    while (!done) {
      if (stopwatch.elapsed >= timeout) {
        throw TimeoutException(
          'runRealAsyncWithPump timed out after ${stopwatch.elapsedMilliseconds}ms.',
          timeout,
        );
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      if (done) break;
      await tester.pump(const Duration(milliseconds: 20));
    }

    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final stopwatch = Stopwatch()..start();
    while (!predicate()) {
      if (stopwatch.elapsed >= timeout) {
        throw TimeoutException('pumpUntil timed out');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> drainAsyncAndPump(
    WidgetTester tester, {
    int cycles = 5,
  }) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await drainAsyncAndPump(tester, cycles: 6);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<Directory> createTempRoot(String suffix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_tr_vis_$suffix');
    tempDirs.add(dir);
    return dir;
  }

  Future<Directory> createTempRootInWidgetTest(
    WidgetTester tester,
    String suffix,
  ) {
    return runRealAsyncWithPump<Directory>(
      tester,
      () => createTempRoot(suffix),
    );
  }

  Future<void> initAppConfigs() async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.webtoon.toString(),
    );
    await initHost();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initShowViewedMark();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initWebToonScrollMode();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();
  }

  setUp(() {
    testZone = Zone.current;
    rawHttpRequests.clear();
    siteRequests.clear();
    resetComicTranslationStatusMemoryCache();

    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides((method, uri) {
      rawHttpRequests.add('$method $uri');
    });

    site.setSiteHttpClient(
      MockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline test: site HTTP disabled');
      }),
    );

    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () {
        throw const SocketException('Offline test: image HTTP disabled');
      },
    );
    configureJmIdLookupForTest(
      resolver: ({required String title, String? author}) async => null,
      loadProperty: (_) async => '',
      saveProperty: (_, _) async {},
    );

    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    resetJmIdLookupForTest();
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicTranslationStatusMemoryCache();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();

    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('detectComicTranslation - category, tags, title, Traditional/Simplified', () {
    test('detects confirmed Chinese-translated categories (real site patterns)', () {
      final cases = <({String title, List<String> labels, List<String> tags})>[
        // Live aid=413145
        (
          title: '[空色れん] 狐珠々様[06]うしろから… [zer0ller个汉]',
          labels: const ['分類：同人誌／漢化', '頁數：27P', '編號：wnacg413145'],
          tags: const ['空色れん', '狐女', '獸耳'],
        ),
        // Live aid=413143 (Japanese-only title, Chinese category!)
        (
          title: '[ゼア・ラーク] 当世の言葉をいっぱい覚えさせられちゃった利休さん',
          labels: const ['分類：同人誌／漢化', '頁數：8P'],
          tags: const ['ゼア・ラーク', '巨乳'],
        ),
        // Live aid=413044 (no [汉化] in title, only 【禁漫转载】 + category!)
        (
          title: '[サイトウヤフ] 當小三是轉正宮的開始 (全) 泥棒貓はカノジョの始まり【禁漫转载】',
          labels: const ['分類：單行本／漢化', '頁數：226P'],
          tags: const ['サイトウヤフ', '巨乳', '纯爱'],
        ),
        // Live aid=413194
        (
          title: '[無修正] [おおおおありくい] カノジョにおねがい! [死兆修会] [LKM渣嵌]',
          labels: const ['分類：雜誌&短篇／漢化', '頁數：26P'],
          tags: const ['無修正', '死兆修会'],
        ),
        // Live aid=411924 (3D&漫畫／漢化)
        (
          title: "[Lolo's dad] 网球",
          labels: const ['分類：3D&漫畫／漢化', '頁數：86P'],
          tags: const [],
        ),
        // Simplified & alternate punctuation
        (
          title: '任意标题',
          labels: const ['分类:单行本/汉化'],
          tags: const [],
        ),
        (
          title: '任意标题',
          labels: const ['同人誌 - 漢化'],
          tags: const [],
        ),
        (
          title: '任意标题',
          labels: const ['分類：同人誌／漢化／合集'],
          tags: const [],
        ),
        (
          title: '任意标题',
          labels: const ['分類：3D&漫畫／漢化／合集'],
          tags: const [],
        ),
      ];

      for (final c in cases) {
        final decision = detectComicTranslation(
          title: c.title,
          labels: c.labels,
          tags: c.tags,
        );
        expect(
          decision.status,
          ComicTranslationStatus.chineseTranslated,
          reason: 'Expected chineseTranslated for ${c.title} / ${c.labels}',
        );
        expect(decision.translationAvailable, isFalse);
      }
    });

    test('detects canonical bracketed title markers across Traditional, Simplified, Shinjitai, English', () {
      const positiveTitles = <String>[
        '(FF46) [ミルクセーキ工房] 先生と屋外戦しよう [中国語] [無修正]',
        '[鬱勃起] 城之内くん女装メス堕ち本 [中国翻訳]',
        '[Author] 作品名 [中國翻譯] [DL版]',
        '[Author] 作品名 [中国翻译]',
        '[Dochashiko] 二段ベット (COMIC ゼロス 113) [Chinese] [Decensored] [Digital]',
        '[Author] 作品名 [ZH-TW]',
        '[Author] 作品名 [zh-cn]',
        '[Author] 作品名 [CHS]',
        '[Author] 作品名 [CHT]',
        '[Author] 作品名 【繁體中文】',
        '[Author] 作品名 [简体中文]',
        '[Author] 作品名 (個人漢化)',
        '[空色れん] 狐珠々様[06] [zer0ller个汉]',
        '[黒江カオル] 卯月さん家の水泳部 [牛头大帝个人汉化]',
        '[応援チャン] 葵先輩は断れない [Amerins漢化]',
        '[どちゃしこ] 義妹のネトらせない配信 [吗喽汉化组] [DL版]',
        '[Author] 作品名 [無修正漢化]',
        '[Author] 作品名 [无修汉化]',
        '[Author] 作品名 [繁中/无修]',
        '[Author] 作品名 [官中]',
      ];

      for (final title in positiveTitles) {
        final decision = detectComicTranslation(title: title);
        expect(
          decision.status,
          ComicTranslationStatus.chineseTranslated,
          reason: 'Expected chineseTranslated for title: $title (got $decision)',
        );
        expect(decision.translationAvailable, isFalse);
      }
    });

    test('detects explicit Chinese/scanlation tags when category is neutral or absent', () {
      const positiveTagCases = <List<String>>[
        ['漢化'],
        ['汉化'],
        ['中文'],
        ['中國語'],
        ['繁體中文'],
        ['Chinese'],
        ['驴子汉化组'],
        ['白楊漢化組'],
        ['個人漢化'],
        ['zer0ller个汉'],
      ];

      for (final tags in positiveTagCases) {
        final decision = detectComicTranslation(
          title: '[银ぺんぎん] 作品名',
          labels: const ['分類：同人誌／CG畫集'],
          tags: tags,
        );
        expect(
          decision.status,
          ComicTranslationStatus.chineseTranslated,
          reason: 'Expected chineseTranslated for tags=$tags (got $decision)',
        );
        expect(decision.translationAvailable, isFalse);
      }
    });

    test('preserves AI translation for all counterexamples and unknown cases', () {
      final keepVisibleCases = <({
        String desc,
        String title,
        List<String> labels,
        List<String> tags,
        ComicTranslationStatus expectedStatus,
      })>[
        // Live aid=413125 (Japanese raw with Chinese content tags & hasMtr=1 on site)
        (
          desc: 'Japanese raw in 同人誌／日語 with Chinese content tags',
          title: '[龍企画 (龍炎狼牙)] 僕と君の付き合い方',
          labels: const ['分類：同人誌／日語', '頁數：36P'],
          tags: const ['龍炎狼牙', '龍企畫', '女性主導', '穿戴式陽具'],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        // Live aid=413118
        (
          desc: 'Japanese raw in 單行本／日語',
          title: '[アンソロジー] 二次元コミックマガジン 百合えっちコレクション [DL版]',
          labels: const ['分類：單行本／日語', '頁數：217P'],
          tags: const ['巨乳', '中出', '純女性', '熟女'],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        // Live aid=413056 (English)
        (
          desc: 'English category',
          title: '【かっさい】先生、もう逃げないで! [Kassai]',
          labels: const ['分類：雜誌&短篇／English', '頁數：26P'],
          tags: const ['巨乳'],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        // Live aid=413202 (Ordinary Chinese title in AI圖集 -> site mtr: 1!)
        (
          desc: 'Ordinary Chinese title in AI圖集',
          title: '[LeeAI] 师娘鸽天帝',
          labels: const ['分類：AI圖集', '頁數：178P'],
          tags: const ['小马拉大车', '师尊', '美母', 'LeeAI', '师娘'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        // Ordinary Chinese titles without canonical language bracket markers
        (
          desc: 'Ordinary Chinese title mentioning 汉化/中文 unbracketed',
          title: '[某某社团] 我的汉化日记与中文课堂',
          labels: const [],
          tags: const ['中出', '中国', '中华', '中国风', '旗袍', '翻译', '机翻'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        (
          desc: 'Cosplay title with [CN: xxx] and [ZH] initials',
          title: '[CN: 小明] [ZH] 泳装写真',
          labels: const ['分類：寫真 & Cosplay'],
          tags: const ['泳裝'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        // Explicit untranslated / raw markers
        (
          desc: 'Bracketed [生肉]',
          title: '[Author] 作品名 [生肉]',
          labels: const [],
          tags: const [],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        (
          desc: 'Bracketed [未漢化]',
          title: '[Author] 作品名 【未漢化】',
          labels: const [],
          tags: const [],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        (
          desc: 'Bracketed [无汉化]',
          title: '[Author] 作品名 [无汉化]',
          labels: const [],
          tags: const [],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        (
          desc: 'Bracketed [Raw]',
          title: '[Author] 作品名 [JP Raw]',
          labels: const [],
          tags: const [],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        (
          desc: 'Hard negation [生肉] overrides Chinese category label',
          title: '[Author] 作品名 [生肉]',
          labels: const ['分類：同人誌／漢化'],
          tags: const [],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        (
          desc: 'Hard negation tag 未汉化 overrides Chinese title marker',
          title: '[Author] 作品名 [Chinese]',
          labels: const [],
          tags: const ['未汉化'],
          expectedStatus: ComicTranslationStatus.untranslated,
        ),
        // AI-only translation result ("仅AI已有译文") must NOT hide AI translation button
        (
          desc: 'AI-only translation marker [仅AI已有译文]',
          title: '[Author] 日本語タイトル [仅AI已有译文]',
          labels: const ['分類：同人誌／CG畫集'],
          tags: const ['已有AI译文', 'AI翻译'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        (
          desc: 'AI-only translation marker [已有AI譯文] Traditional',
          title: '[Author] 作品名 [已有AI譯文]',
          labels: const [],
          tags: const ['AI譯文'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        // Live aid=413098 (CG畫集 without language markers)
        (
          desc: 'Neutral CG畫集 unknown language',
          title: '[銀ぺんぎん] 少子化対策で市役所から種付け相手を紹介される世界。',
          labels: const ['分類：同人誌／CG畫集'],
          tags: const ['銀ぺんぎん', '巨乳', '中出'],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
        // Completely empty / unknown metadata
        (
          desc: 'Empty unknown metadata',
          title: '',
          labels: const [],
          tags: const [],
          expectedStatus: ComicTranslationStatus.unknown,
        ),
      ];

      for (final c in keepVisibleCases) {
        final decision = detectComicTranslation(
          title: c.title,
          labels: c.labels,
          tags: c.tags,
        );
        expect(
          decision.status,
          c.expectedStatus,
          reason: 'Case "${c.desc}" got $decision',
        );
        expect(
          decision.translationAvailable,
          isTrue,
          reason: 'Case "${c.desc}" must preserve AI translation visibility',
        );
      }
    });

    test('handles series inheritance and chapter-level counterexample overrides', () {
      const zhSeriesLabels = <String>['分類：同人誌／漢化／合集'];
      const jpSeriesLabels = <String>['分類：同人誌／日語／合集'];

      // Plain chapter title inherits series Chinese category.
      final inheritedZh = detectComicTranslation(
        title: '第 1 話',
        seriesTitle: '魔导世界',
        seriesLabels: zhSeriesLabels,
      );
      expect(inheritedZh.status, ComicTranslationStatus.chineseTranslated);
      expect(inheritedZh.translationAvailable, isFalse);

      // Chapter explicit [生肉] overrides Chinese series category.
      final rawChapterInZhSeries = detectComicTranslation(
        title: '第 4 話 [生肉]',
        seriesTitle: '魔导世界',
        seriesLabels: zhSeriesLabels,
      );
      expect(rawChapterInZhSeries.status, ComicTranslationStatus.untranslated);
      expect(rawChapterInZhSeries.translationAvailable, isTrue);

      // Chapter explicit [未漢化] overrides Chinese series category.
      final untranslatedChapterInZhSeries = detectComicTranslation(
        title: '第 5 話 【未漢化】',
        seriesTitle: '魔导世界',
        seriesLabels: zhSeriesLabels,
      );
      expect(
        untranslatedChapterInZhSeries.status,
        ComicTranslationStatus.untranslated,
      );
      expect(untranslatedChapterInZhSeries.translationAvailable, isTrue);

      // Chapter explicit [中国翻訳] overrides Japanese series category.
      final zhChapterInJpSeries = detectComicTranslation(
        title: '第 2 話 [中国翻訳]',
        seriesTitle: '原版合集',
        seriesLabels: jpSeriesLabels,
      );
      expect(
        zhChapterInJpSeries.status,
        ComicTranslationStatus.chineseTranslated,
      );
      expect(zhChapterInJpSeries.translationAvailable, isFalse);

      // Plain chapter title inherits Japanese series category.
      final inheritedJp = detectComicTranslation(
        title: '第 3 話',
        seriesTitle: '原版合集',
        seriesLabels: jpSeriesLabels,
      );
      expect(inheritedJp.status, ComicTranslationStatus.untranslated);
      expect(inheritedJp.translationAvailable, isTrue);
    });

    test('handles compound brackets, category priority, raw substrings, and stray brackets', () {
      // Conflicting compound bracket markers conservatively preserve AI translation.
      expect(
        detectComicTranslation(title: '[Author] 作品 [日文/汉化]').status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [English/Chinese]').status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [生肉/汉化]').status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [生肉/DL版]').status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [生肉自汉化]').status,
        ComicTranslationStatus.chineseTranslated,
      );

      // Substring "raw" inside normal words must not trigger raw negation.
      expect(
        detectComicTranslation(title: '[Strawberry] [Draw] 作品').status,
        ComicTranslationStatus.unknown,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [No TL]').status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(title: '[Author] 作品 [韩肉]').status,
        ComicTranslationStatus.untranslated,
      );

      // Authoritative category overrides conflicting title marker; Korean manhwa variants.
      expect(
        detectComicTranslation(
          title: '[Author] 作品 [Chinese]',
          labels: const ['分類：同人誌／日語'],
        ).status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(
          title: '韩漫标题',
          labels: const ['分類：韓漫／漢化'],
        ).status,
        ComicTranslationStatus.chineseTranslated,
      );
      expect(
        detectComicTranslation(
          title: '韩漫标题',
          labels: const ['分類：韓漫／生肉'],
        ).status,
        ComicTranslationStatus.untranslated,
      );
      expect(
        detectComicTranslation(
          title: '韩漫标题',
          labels: const ['分類：韓漫'],
        ).status,
        ComicTranslationStatus.unknown,
      );

      // Unclosed stray bracket and unbracketed Chinese prose remain unknown.
      expect(
        detectComicTranslation(title: '[Author] 作品 [繁體中文').status,
        ComicTranslationStatus.unknown,
      );
      expect(
        detectComicTranslation(title: '普通中文标题 汉化版 中文版').status,
        ComicTranslationStatus.unknown,
      );
    });
  });

  group('Local status cache persistence & privacy hygiene', () {
    test('persists only status codes across restart and clears with history', () async {
      final root = await createTempRoot('cache_');
      await initStorage(root: root.path);

      await saveCachedComicTranslationStatus(
        413143,
        ComicTranslationStatus.chineseTranslated,
      );
      await saveCachedComicTranslationStatus(
        413125,
        ComicTranslationStatus.untranslated,
      );
      await saveCachedComicTranslationStatus(
        999999,
        ComicTranslationStatus.unknown,
      );

      final rawProp = await readProperty(comicTranslationStatusCachePropertyKey);
      expect(rawProp, contains('413143'));
      expect(rawProp, contains('zh'));
      expect(rawProp, contains('413125'));
      expect(rawProp, contains('raw'));
      expect(rawProp, isNot(contains('999999')));

      await closeStorage();
      resetComicTranslationStatusMemoryCache();
      await initStorage(root: root.path);

      expect(
        await loadCachedComicTranslationStatus(413143),
        ComicTranslationStatus.chineseTranslated,
      );
      expect(
        await loadCachedComicTranslationStatus(413125),
        ComicTranslationStatus.untranslated,
      );
      expect(await loadCachedComicTranslationStatus(999999), isNull);

      // clearHistoryById removes only that comic's cached status.
      await methods.clearHistoryById(413143);
      expect(await loadCachedComicTranslationStatus(413143), isNull);
      expect(
        await loadCachedComicTranslationStatus(413125),
        ComicTranslationStatus.untranslated,
      );

      // clearHistory clears all cached statuses.
      await methods.clearHistory();
      expect(await loadCachedComicTranslationStatus(413125), isNull);
    });

    test('prunes expired entries on autoClearViewLog, handles cold-start single delete, bounds size, and blocks post-clear write-back', () async {
      final root = await createTempRoot('cache_lifecycle_');
      await initStorage(root: root.path);

      // 1) autoClearViewLog prunes expired comic IDs while preserving fresh ones.
      await methods.saveViewInfo(const ComicSimple(
        id: 101,
        cover: 'https://img.example.test/101.jpg',
        title: '[Author] Expired',
        favouriteId: 0,
      ));
      await methods.saveViewInfo(const ComicSimple(
        id: 102,
        cover: 'https://img.example.test/102.jpg',
        title: '[Author] Fresh',
        favouriteId: 0,
      ));
      await saveCachedComicTranslationStatus(
        101,
        ComicTranslationStatus.chineseTranslated,
      );
      await saveCachedComicTranslationStatus(
        102,
        ComicTranslationStatus.chineseTranslated,
      );
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await db.update(
        'view_log',
        <String, Object?>{'viewed_at': nowMs - 20000},
        where: 'comic_id = ?',
        whereArgs: <Object?>[101],
      );
      await db.update(
        'view_log',
        <String, Object?>{'viewed_at': nowMs - 2000},
        where: 'comic_id = ?',
        whereArgs: <Object?>[102],
      );

      await methods.autoClearViewLog(time: 10000);
      expect(await loadCachedComicTranslationStatus(101), isNull);
      expect(
        await loadCachedComicTranslationStatus(102),
        ComicTranslationStatus.chineseTranslated,
      );

      // 2) Cold-start single delete removes target from disk and clears property when empty.
      await closeStorage();
      resetComicTranslationStatusMemoryCache();
      await initStorage(root: root.path);

      await methods.clearHistoryById(102);
      expect(await loadCachedComicTranslationStatus(102), isNull);
      expect(await readProperty(comicTranslationStatusCachePropertyKey), isEmpty);

      // 3) Stale expectedEpoch after clearHistory / clearHistoryById never writes back.
      final epochBeforeClear = comicTranslationCacheEpoch;
      await methods.clearHistory();
      await saveCachedComicTranslationStatus(
        201,
        ComicTranslationStatus.chineseTranslated,
        expectedEpoch: epochBeforeClear,
      );
      expect(await loadCachedComicTranslationStatus(201), isNull);
      expect(await readProperty(comicTranslationStatusCachePropertyKey), isEmpty);

      // Concurrent save + clear must leave cache empty on memory and disk.
      final pendingSave = saveCachedComicTranslationStatus(
        202,
        ComicTranslationStatus.chineseTranslated,
      );
      await Future.wait<void>(<Future<void>>[
        pendingSave,
        methods.clearHistory(),
      ]);
      expect(await loadCachedComicTranslationStatus(202), isNull);
      expect(await readProperty(comicTranslationStatusCachePropertyKey), isEmpty);

      // 4) syncStandaloneComicTranslationCache avoids unnecessary writes/footprint.
      await syncStandaloneComicTranslationCache(
        comic: const ComicSimple(
          id: 301,
          cover: '',
          title: '[空色れん] 作品 [zer0ller个汉]',
          favouriteId: 0,
        ),
        decision: const ComicTranslationDecision(
          status: ComicTranslationStatus.chineseTranslated,
          reason: 'comic:category_chinese',
        ),
      );
      await syncStandaloneComicTranslationCache(
        comic: const ComicSimple(
          id: 302,
          cover: '',
          title: '[龍企画] 生肉作品',
          favouriteId: 0,
        ),
        decision: const ComicTranslationDecision(
          status: ComicTranslationStatus.untranslated,
          reason: 'comic:category_non_chinese',
        ),
      );
      expect(await readProperty(comicTranslationStatusCachePropertyKey), isEmpty);

      // Standalone Chinese comic with unknown title DOES persist, and is removed if flipped.
      const nonChineseTitleComic = ComicSimple(
        id: 303,
        cover: '',
        title: '[ゼア・ラーク] 日本語タイトル',
        favouriteId: 0,
      );
      await syncStandaloneComicTranslationCache(
        comic: nonChineseTitleComic,
        decision: const ComicTranslationDecision(
          status: ComicTranslationStatus.chineseTranslated,
          reason: 'comic:category_chinese',
        ),
      );
      expect(
        await loadCachedComicTranslationStatus(303),
        ComicTranslationStatus.chineseTranslated,
      );
      await syncStandaloneComicTranslationCache(
        comic: nonChineseTitleComic,
        decision: const ComicTranslationDecision(
          status: ComicTranslationStatus.untranslated,
          reason: 'comic:category_non_chinese',
        ),
      );
      expect(await loadCachedComicTranslationStatus(303), isNull);
      expect(await readProperty(comicTranslationStatusCachePropertyKey), isEmpty);

      // 5) Bounded small LRU cap (<= 32 entries, never 500-entry JSON bloat).
      for (var id = 1000; id < 1050; id++) {
        await saveCachedComicTranslationStatus(
          id,
          ComicTranslationStatus.chineseTranslated,
        );
      }
      expect(await loadCachedComicTranslationStatus(1000), isNull);
      expect(
        await loadCachedComicTranslationStatus(1049),
        ComicTranslationStatus.chineseTranslated,
      );
      final boundedRaw = await readProperty(comicTranslationStatusCachePropertyKey);
      expect(boundedRaw.length, lessThan(600));
    });
  });

  group('Outer-layer reader integration (online, series, offline, direct quick resume)', () {
    testWidgets(
      'ComicInfoScreen passes detail metadata to ComicReaderScreen (standalone + continue read) without extra requests',
      (tester) async {
        final root = await createTempRootInWidgetTest(
          tester,
          'comic_info_standalone_',
        );
        const zhAid = 413143;
        const zhTitle = '[ゼア・ラーク] 当世の言葉をいっぱい覚えさせられちゃった利休さん';
        const rawAid = 413202;
        const rawTitle = '[LeeAI] 师娘鸽天帝';

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/photos-index-aid-$zhAid.html') {
              return _utf8Html(_detailHtml(labels: const ['分類：同人誌／漢化', '頁數：2P']));
            }
            if (request.url.path == '/photos-item-aid-$zhAid.html') {
              return _utf8Html(_pagesHtml(zhAid, const [
                'https://img5.wnimg2.cfd/data/4131/43/01.webp',
              ]));
            }
            if (request.url.path == '/photos-index-aid-$rawAid.html') {
              return _utf8Html(_detailHtml(labels: const ['分類：AI圖集', '頁數：2P']));
            }
            if (request.url.path == '/photos-item-aid-$rawAid.html') {
              return _utf8Html(_pagesHtml(rawAid, const [
                'https://img5.wnimg2.cfd/data/4132/02/01.webp',
              ]));
            }
            throw SocketException('Unexpected request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
          await methods.updateViewLog(zhAid, 1);
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: zhAid,
                cover: 'https://t4.wnimg2.cfd/data/t/4131/43/cover.webp',
                title: zhTitle,
                favouriteId: 0,
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );

        // Exactly 1 detail GET (zero duplicate/extra requests).
        expect(
          siteRequests.where((u) => u.path == '/photos-index-aid-$zhAid.html').length,
          1,
        );

        // Wait for CONTINUE_READ_BUTTON FAB (since view_log last_page == 1).
        final continueFab = find.descendant(
          of: find.byKey(const Key('CONTINUE_READ_BUTTON')),
          matching: find.byType(FloatingActionButton),
        );
        await pumpUntil(
          tester,
          () => continueFab.evaluate().isNotEmpty,
        );
        // Tap CONTINUE_READ_BUTTON first -> consistent translationAvailable == false.
        await tester.tap(continueFab);
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        final continueReader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(continueReader.translationAvailable, isFalse);
        await pumpUntil(
          tester,
          () => find.byType(AiReaderScope).evaluate().isNotEmpty,
        );
        expect(
          tester.widget<AiReaderScope>(find.byType(AiReaderScope)).translationAvailable,
          isFalse,
        );

        // Pop back and tap READ_BUTTON -> ComicReaderScreen resolves translationAvailable == false.
        Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty,
        );
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        final zhReader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(zhReader.translationAvailable, isFalse);
        expect(
          zhReader.translationDecision.status,
          ComicTranslationStatus.chineseTranslated,
        );
        // Online reader still mounts AiReaderScope with translationAvailable=false
        // so AI translation is hidden while AI colorization stays intact.
        await pumpUntil(
          tester,
          () => find.byType(AiReaderScope).evaluate().isNotEmpty,
        );
        final zhScope = tester.widget<AiReaderScope>(
          find.byType(AiReaderScope),
        );
        expect(zhScope.aid, zhAid);
        expect(zhScope.translationAvailable, isFalse);
        expect(find.byType(AiReaderButton), findsOneWidget);
        final zhButton = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(AiReaderButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(zhButton.tooltip, 'AI 上色');

        // Ordinary Chinese title in AI圖集 -> translationAvailable == true.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: rawAid,
                cover: 'https://t4.wnimg2.cfd/data/t/4132/02/cover.webp',
                title: rawTitle,
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        final rawReader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(rawReader.translationAvailable, isTrue);
        await pumpUntil(
          tester,
          () => find.byType(AiReaderScope).evaluate().isNotEmpty,
        );
        final rawScope = tester.widget<AiReaderScope>(
          find.byType(AiReaderScope),
        );
        expect(rawScope.aid, rawAid);
        expect(rawScope.translationAvailable, isTrue);
        final rawButton = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(AiReaderButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(rawButton.tooltip, 'AI 翻译与上色');

        await unmountAndFlush(tester);
        expect(rawHttpRequests, isEmpty);
      },
    );

    testWidgets(
      'ComicInfoScreen series propagates seriesInfo to chapters and next-chapter transitions honor counterexamples',
      (tester) async {
        final root = await createTempRootInWidgetTest(
          tester,
          'series_chapters_',
        );
        const seriesId = 412516;
        const ch1Id = 335099;
        const ch2Id = 335100;

        bool isSettledChapterReader(int expectedId) {
          final readers = find.byType(ComicReaderScreen).evaluate();
          if (readers.length != 1) return false;
          final reader = readers.single.widget as ComicReaderScreen;
          if (reader.comic.id != expectedId) return false;
          final route = ModalRoute.of(readers.single);
          return route != null &&
              route.isCurrent &&
              route.animation?.status == AnimationStatus.completed;
        }

        List<String> requestedTargets() => siteRequests
            .map(
              (u) => '${u.path}${u.hasQuery ? '?${u.query}' : ''}',
            )
            .toList();

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/photos-index-aid-$seriesId.html') {
              return _utf8Html(_seriesDetailHtml(
                seriesId: seriesId,
                labels: const ['分類：3D&漫畫／漢化／合集', '章節：2 話'],
                chapters: const [
                  (id: ch1Id, title: '魔导世界 第1话'),
                  (id: ch2Id, title: '魔导世界 第2话 [生肉]'),
                ],
              ));
            }
            if (request.url.path == '/photos-index-aid-$ch1Id.html') {
              // First-chapter preview metadata (one GET, maxPages: 1).
              return _utf8Html(_detailHtml(
                labels: const ['分類：同人誌／日語', '頁數：1P'],
              ));
            }
            if (request.url.path == '/photos-item-aid-$ch1Id.html') {
              return _utf8Html(_pagesHtml(ch1Id, const [
                'https://img5.wnimg2.cfd/data/3350/99/01.webp',
              ]));
            }
            if (request.url.path == '/photos-item-aid-$ch2Id.html') {
              return _utf8Html(_pagesHtml(ch2Id, const [
                'https://img5.wnimg2.cfd/data/3351/00/01.webp',
              ]));
            }
            throw SocketException('Unexpected request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: seriesId,
                cover: 'https://t4.wnimg2.cfd/data/t/4125/16/cover.webp',
                title: '魔导世界',
                favouriteId: 0,
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );

        // Exactly the series detail GET followed by the first-chapter preview
        // metadata GET (no duplicate detail/preview requests).
        await pumpUntil(
          tester,
          () => siteRequests.any(
            (u) => u.path == '/photos-index-aid-$ch1Id.html',
          ),
        );
        await drainAsyncAndPump(tester);
        expect(
          requestedTargets(),
          equals(<String>[
            '/photos-index-aid-$seriesId.html',
            '/photos-index-aid-$ch1Id.html',
          ]),
        );

        // Open chapter 1 via READ_BUTTON (series starts at chapter 0) ->
        // inherits series 漢化 => translationAvailable == false.
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => isSettledChapterReader(ch1Id),
        );
        final ch1Reader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(ch1Reader.comic.id, ch1Id);
        expect(ch1Reader.seriesInfo?.labels, contains('分類：3D&漫畫／漢化／合集'));
        expect(ch1Reader.translationAvailable, isFalse);
        await pumpUntil(
          tester,
          () => find.byType(AiReaderScope).evaluate().isNotEmpty,
        );
        expect(
          tester.widget<AiReaderScope>(find.byType(AiReaderScope)).translationAvailable,
          isFalse,
        );
        // Opening chapter 1 adds only its pages GET (no extra detail GETs).
        expect(
          requestedTargets(),
          equals(<String>[
            '/photos-index-aid-$seriesId.html',
            '/photos-index-aid-$ch1Id.html',
            '/photos-item-aid-$ch1Id.html',
          ]),
        );

        // Tap next-chapter action inside reader (chapter 2 has [生肉]) ->
        // seriesInfo is forwarded and chapter counterexample overrides series => true.
        final nextChapterBtn = find.byKey(
          const ValueKey<String>('reader_bottom_next_chapter'),
        );
        await pumpUntil(
          tester,
          () =>
              nextChapterBtn.evaluate().isNotEmpty ||
              find.byType(ComicReaderScreen).evaluate().isEmpty,
        );
        if (nextChapterBtn.evaluate().isNotEmpty) {
          await pumpUntil(tester, () {
            if (nextChapterBtn.evaluate().isEmpty) return false;
            final rect = tester.getRect(nextChapterBtn);
            final logicalSize =
                tester.view.physicalSize / tester.view.devicePixelRatio;
            return rect.left >= 0 &&
                rect.top >= 0 &&
                rect.right <= logicalSize.width &&
                rect.bottom <= logicalSize.height;
          });
          await tester.tap(nextChapterBtn);
        } else {
          Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
          await pumpUntil(
            tester,
            () => find.byType(ComicReaderScreen).evaluate().isEmpty,
          );
          await tester.pumpAndSettle();
          // The detail page can contain nested Scrollables (e.g. text fields);
          // target the main CustomScrollView that hosts the chapter list.
          final detailScroll = find
              .descendant(
                of: find
                    .descendant(
                      of: find.byType(ComicInfoScreen),
                      matching: find.byType(CustomScrollView),
                    )
                    .first,
                matching: find.byType(Scrollable),
              )
              .first;
          // The chapter list is folded by default; expand it explicitly.
          final chapterToggle = find.byKey(comicInfoChapterToggleKey);
          await tester.scrollUntilVisible(
            chapterToggle,
            200,
            scrollable: detailScroll,
          );
          await tester.pump();
          await tester.tap(chapterToggle);
          await tester.pumpAndSettle();
          final chapter = find.text('魔导世界 第2话 [生肉]');
          await tester.scrollUntilVisible(chapter, 200, scrollable: detailScroll);
          await tester.pump();
          expect(chapter, findsOneWidget);
          await tester.tap(chapter);
        }
        await pumpUntil(
          tester,
          () => isSettledChapterReader(ch2Id),
        );
        final ch2Reader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(ch2Reader.comic.id, ch2Id);
        expect(ch2Reader.seriesInfo?.labels, contains('分類：3D&漫畫／漢化／合集'));
        expect(ch2Reader.translationAvailable, isTrue);
        await pumpUntil(
          tester,
          () => find.byType(AiReaderScope).evaluate().isNotEmpty,
        );
        expect(
          tester.widget<AiReaderScope>(find.byType(AiReaderScope)).translationAvailable,
          isTrue,
        );
        await pumpUntil(
          tester,
          () => find.byType(AiReaderButton).evaluate().isNotEmpty,
        );
        final ch2Button = tester.widget<IconButton>(
          find.descendant(
            of: find.byType(AiReaderButton),
            matching: find.byType(IconButton),
          ),
        );
        expect(ch2Button.tooltip, 'AI 翻译与上色');

        // Exact request path/order/count: series detail, first-chapter preview
        // metadata once, then only the two chapter pages GETs. No extra
        // requests on reading or chapter switching.
        expect(
          requestedTargets(),
          equals(<String>[
            '/photos-index-aid-$seriesId.html',
            '/photos-index-aid-$ch1Id.html',
            '/photos-item-aid-$ch1Id.html',
            '/photos-item-aid-$ch2Id.html',
          ]),
        );
        await unmountAndFlush(tester);
        expect(rawHttpRequests, isEmpty);
      },
    );

    testWidgets(
      'Direct Quick Resume stays consistent for standalone (cached), series, and offline entries with zero extra requests',
      (tester) async {
        final root = await createTempRootInWidgetTest(
          tester,
          'quick_resume_consistency_',
        );
        const zhAid = 413143;
        const zhTitle = '[ゼア・ラーク] 当世の言葉をいっぱい覚えさせられちゃった利休さん';
        const seriesId = 412870;
        const ch1Id = 260970;
        const offlineAid = 500001;

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/photos-item-aid-$zhAid.html') {
              return _utf8Html(_pagesHtml(zhAid, const [
                'https://img5.wnimg2.cfd/data/4131/43/01.webp',
                'https://img5.wnimg2.cfd/data/4131/43/02.webp',
                'https://img5.wnimg2.cfd/data/4131/43/03.webp',
              ]));
            }
            if (request.url.path == '/photos-index-aid-$seriesId.html') {
              return _utf8Html(_seriesDetailHtml(
                seriesId: seriesId,
                labels: const ['分類：同人誌／漢化／合集', '章節：1 話'],
                chapters: const [
                  (id: ch1Id, title: '第 1 話'),
                ],
              ));
            }
            if (request.url.path == '/photos-item-aid-$ch1Id.html') {
              return _utf8Html(_pagesHtml(ch1Id, const [
                'https://img5.wnimg2.cfd/data/2609/70/01.webp',
              ]));
            }
            throw SocketException('Unexpected request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();

          // 1) Standalone quick resume with cached status (simulates prior ComicInfoScreen visit).
          await methods.saveViewInfo(const ComicSimple(
            id: zhAid,
            cover: 'https://t4.wnimg2.cfd/data/t/4131/43/cover.webp',
            title: zhTitle,
            favouriteId: 0,
          ));
          await methods.updateViewLog(zhAid, 2);
          await saveCachedComicTranslationStatus(
            zhAid,
            ComicTranslationStatus.chineseTranslated,
          );
        });

        final standaloneSnap = await runRealAsyncWithPump<QuickResumeSnapshot?>(
          tester,
          loadQuickResumeSnapshot,
        );
        expect(standaloneSnap, isNotNull);
        final standaloneTarget =
            await runRealAsyncWithPump<QuickResumeResolvedTarget>(
          tester,
          () => resolveOnlineQuickResume(standaloneSnap!),
        );
        final standaloneReader = buildQuickResumeReaderScreen(standaloneTarget);
        expect(standaloneReader.translationAvailable, isFalse);
        // Zero extra detail GETs on standalone fast path: only 1 comicPages GET!
        expect(
          siteRequests.map((u) => u.path).toList(),
          equals(<String>['/photos-item-aid-$zhAid.html']),
        );

        // 2) Series quick resume fetches single /photos-index-aid + chapter pages, zero extra requests.
        siteRequests.clear();
        await runRealAsyncWithPump<void>(tester, () async {
          await methods.clearHistory();
          await methods.saveViewInfo(const ComicSimple(
            id: seriesId,
            cover: 'https://t4.wnimg2.cfd/data/t/4128/70/cover.webp',
            title: '義妹ちゃん 系列',
            favouriteId: 0,
          ));
          await methods.saveChapterProgress(ch1Id, 0);
        });
        final seriesSnap = await runRealAsyncWithPump<QuickResumeSnapshot?>(
          tester,
          loadQuickResumeSnapshot,
        );
        final seriesTarget =
            await runRealAsyncWithPump<QuickResumeResolvedTarget>(
          tester,
          () => resolveOnlineQuickResume(seriesSnap!),
        );
        final seriesReader = buildQuickResumeReaderScreen(seriesTarget);
        expect(seriesReader.seriesInfo?.labels, contains('分類：同人誌／漢化／合集'));
        expect(seriesReader.translationAvailable, isFalse);
        expect(
          siteRequests.map((u) => u.path).toList(),
          equals(<String>[
            '/photos-index-aid-$seriesId.html',
            '/photos-item-aid-$ch1Id.html',
          ]),
        );

        // 3) Offline download & DownloadInfoScreen + offline quick resume: 0 network requests.
        siteRequests.clear();
        await runRealAsyncWithPump<void>(tester, () async {
          await methods.clearHistory();
          final pageFile = File(p.join(dataDir.path, 'downloads', '$offlineAid', 'p0.png'));
          await pageFile.parent.create(recursive: true);
          await pageFile.writeAsBytes(_tinyPngBytes, flush: true);

          final now = DateTime.now().millisecondsSinceEpoch;
          await db.insert('downloads', <String, Object?>{
            'id': offlineAid,
            'host': _testHost,
            'cover': 'https://t4.wnimg2.cfd/data/t/5000/01/cover.webp',
            'title': '[Author] 日本語タイトル',
            'status': downloads_backend.downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 1,
            'page_down': 1,
            'deleting': 0,
            'cover_path': pageFile.path,
            'labels_json': jsonEncode(const ['分類：單行本／漢化']),
            'tags_json': jsonEncode(const ['巨乳']),
            'description': '',
            'created_at': now,
            'updated_at': now,
          });
          await db.insert('download_pages', <String, Object?>{
            'comic_id': offlineAid,
            'page_index': 0,
            'width': 1,
            'height': 1,
            'format': 'png',
            'path': pageFile.path,
            'url': 'https://img5.wnimg2.cfd/data/5000/01/01.png',
            'caption': '01.png',
            'status': downloads_backend.downloadStatusSuccess,
          });
          await methods.updateViewLog(offlineAid, 0);
        });

        final offlineSnap = await runRealAsyncWithPump<QuickResumeSnapshot?>(
          tester,
          loadQuickResumeSnapshot,
        );
        final offlineTarget =
            await runRealAsyncWithPump<QuickResumeResolvedTarget?>(
          tester,
          () => tryResolveOfflineQuickResume(offlineSnap!),
        );
        expect(offlineTarget, isNotNull);
        final offlineQuickReader = buildQuickResumeReaderScreen(offlineTarget!);
        expect(offlineQuickReader.translationAvailable, isFalse);
        expect(siteRequests, isEmpty);

        // Also open via DownloadInfoScreen -> ComicReaderScreen.
        final dlList = await runRealAsyncWithPump<ComicDownloadsRes>(
          tester,
          methods.downloads,
        );
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: DownloadInfoScreen(dlList.downloads.first),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        final dlReader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(dlReader.translationAvailable, isFalse);
        expect(find.byType(AiReaderScope), findsNothing);
        await unmountAndFlush(tester);
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
      },
    );

    testWidgets(
      'End-to-end ComicReaderScreen AI panel hides only AI translation on Chinese comic while preserving AI colorization',
      (tester) async {
        final root = await createTempRootInWidgetTest(tester, 'ai_panel_e2e_');
        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
        });

        // 1) Chinese-translated comic: AI panel hides translation switch, keeps color switch, zero mtr_ requests.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 413145,
                cover: 'https://t4.wnimg2.cfd/data/t/4131/45/cover.webp',
                title: '[空色れん] 狐珠々様[06] [zer0ller个汉]',
                favouriteId: 0,
              ),
              comicInfo: const ComicInfo(
                labels: ['分類：同人誌／漢化', '頁數：27P'],
                tags: ['空色れん', '狐女'],
                description: '',
              ),
              loadResult: () async => const ComicPagesResult(
                pages: [
                  ComicPage(
                    caption: '01.webp',
                    url: 'https://img5.wnimg2.cfd/data/4131/45/01.webp',
                  ),
                ],
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(AiReaderButton).evaluate().isNotEmpty,
        );
        await tester.tap(find.byType(AiReaderButton));
        await pumpUntil(
          tester,
          () => find.byKey(const ValueKey<String>('ai_switch_color')).evaluate().isNotEmpty,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_switch_color')),
          findsOneWidget,
        );
        expect(
          rawHttpRequests.where((r) => r.contains('mtr_')),
          isEmpty,
        );

        // 2) Japanese raw comic: AI panel displays both AI translation and AI colorization switches.
        rawHttpRequests.clear();
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 413125,
                cover: 'https://t4.wnimg2.cfd/data/t/4131/25/cover.webp',
                title: '[龍企画 (龍炎狼牙)] 僕と君の付き合い方',
                favouriteId: 0,
              ),
              comicInfo: const ComicInfo(
                labels: ['分類：同人誌／日語', '頁數：36P'],
                tags: ['龍炎狼牙', '女性主導'],
                description: '',
              ),
              loadResult: () async => const ComicPagesResult(
                pages: [
                  ComicPage(
                    caption: '01.webp',
                    url: 'https://img5.wnimg2.cfd/data/4131/25/01.webp',
                  ),
                ],
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(AiReaderButton).evaluate().isNotEmpty,
        );
        await tester.tap(find.byType(AiReaderButton));
        await pumpUntil(
          tester,
          () =>
              find.byKey(const ValueKey<String>('ai_switch_translation')).evaluate().isNotEmpty &&
              find.byKey(const ValueKey<String>('ai_switch_color')).evaluate().isNotEmpty,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_switch_translation')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('ai_switch_color')),
          findsOneWidget,
        );

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'ComicInfoScreen does not write back translation cache after clearHistory or unmount during in-flight detail load',
      (tester) async {
        final root = await createTempRootInWidgetTest(
          tester,
          'post_clear_no_writeback_',
        );
        const aid1 = 413801;
        const aid2 = 413802;
        final detailGate1 = Completer<http.Response>();
        final detailGate2 = Completer<http.Response>();

        site.setSiteHttpClient(
          MockClient((request) {
            siteRequests.add(request.url);
            if (request.url.path == '/photos-index-aid-$aid1.html') {
              return detailGate1.future;
            }
            if (request.url.path == '/photos-index-aid-$aid2.html') {
              return detailGate2.future;
            }
            throw SocketException('Unexpected request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
        });

        // Case 1: clearHistory() happens while comicDetail is in flight on mounted screen.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: aid1,
                cover: 'https://t4.wnimg2.cfd/data/t/4138/01/cover.webp',
                title: '[Author] 日本語タイトル1',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => siteRequests.any((u) => u.path == '/photos-index-aid-$aid1.html'),
        );
        await runRealAsyncWithPump<void>(tester, () => methods.clearHistory());
        detailGate1.complete(
          _utf8Html(_detailHtml(labels: const ['分類：同人誌／漢化'])),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester);
        expect(
          await runRealAsyncWithPump<ComicTranslationStatus?>(
            tester,
            () => loadCachedComicTranslationStatus(aid1),
          ),
          isNull,
        );
        expect(
          await runRealAsyncWithPump<String>(
            tester,
            () => readProperty(comicTranslationStatusCachePropertyKey),
          ),
          isEmpty,
        );

        // Case 2: ComicInfoScreen is unmounted before comicDetail finishes.
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: aid2,
                cover: 'https://t4.wnimg2.cfd/data/t/4138/02/cover.webp',
                title: '[Author] 日本語タイトル2',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => siteRequests.any((u) => u.path == '/photos-index-aid-$aid2.html'),
        );
        await unmountAndFlush(tester);
        await runRealAsyncWithPump<void>(tester, () => methods.clearHistory());
        detailGate2.complete(
          _utf8Html(_detailHtml(labels: const ['分類：同人誌／漢化'])),
        );
        await drainAsyncAndPump(tester);
        expect(
          await runRealAsyncWithPump<ComicTranslationStatus?>(
            tester,
            () => loadCachedComicTranslationStatus(aid2),
          ),
          isNull,
        );
        expect(
          await runRealAsyncWithPump<bool>(
            tester,
            () => methods.hasViewLog(aid2),
          ),
          isFalse,
        );
        expect(rawHttpRequests, isEmpty);
      },
    );
  });
}

String _detailHtml({
  required List<String> labels,
  List<String> tags = const <String>[],
}) {
  final labelHtml = labels.map((l) => '<label>$l</label>').join();
  final tagHtml = tags
      .map((t) => '<a class="tagshow" href="/albums-index-tag-$t.html">$t</a>')
      .join();
  return '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      $labelHtml
      <div class="addtags">$tagHtml</div>
      <p>簡介：测试作品</p>
    </div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
</body>
</html>
''';
}

String _seriesDetailHtml({
  required int seriesId,
  required List<String> labels,
  required List<({int id, String title})> chapters,
}) {
  final labelHtml = labels.map((l) => '<label>$l</label>').join();
  final links = chapters
      .map(
        (ch) => '<a class="tagshow" data-chid="${ch.id}" '
            'href="/photos-slide-aid-${ch.id}-sid-$seriesId.html" '
            'title="${ch.title}">${ch.title}</a>',
      )
      .join('\n');
  return '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      $labelHtml
      <p>簡介：测试合集</p>
    </div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="${chapters.length}" data-per="12" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    $links
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';
}

String _pagesHtml(int aid, List<String> urls) {
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': List<String>.generate(urls.length, (i) => '0${i + 1}.webp'),
    'page_url': urls,
  });
  return '<!doctype html><html><body><script>mReader.initData($payload);</script></body></html>';
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

class _RejectAllHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _RejectAllHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _RejectHttpClient(onRequest);
  }
}

class _RejectHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _RejectHttpClient(this.onRequest);

  Never _reject(String method, Uri uri) {
    onRequest(method, uri);
    throw SocketException('Offline test rejected $method $uri');
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future<HttpClientRequest>.error(_reject(method, url));

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
