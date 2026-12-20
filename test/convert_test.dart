import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';

bool _hasLoneSurrogate(String value) {
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= value.length) return true;
      final next = value.codeUnitAt(i + 1);
      if (next < 0xDC00 || next > 0xDFFF) return true;
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_convert_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    resetContentConvertForTest();
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('ZhConverter algorithm', () {
    test(
      'enforces longest match, first candidate, phrase priority, and non-BMP',
      () {
        final converter = ZhConverter.fromDictionaries(
          phrasesText:
              '\uFEFF# comment\r\n'
              '测\t詞 备选\r\n'
              '皇后\t皇后 皇後\n'
              '头发\t頭髮\n'
              '头发丝\t頭髮絲\n'
              '𠀀测试\t𠀂測試\n',
          charactersText:
              '测\t字\n'
              '后\t後 后\n'
              '发\t發 髮\n'
              '丝\t絲\n'
              '𠀀\t𠀁\n',
        );

        // Phrase overrides character for equal length (1 char) & multi-char.
        expect(converter.convert('测'), '詞');
        expect(converter.convert('发'), '發');
        expect(converter.convert('皇后以后'), '皇后以後');
        expect(converter.convert('皇后'), '皇后');

        // Longest match chooses 3-char phrase over 2-char phrase.
        expect(converter.convert('头发丝'), '頭髮絲');
        expect(converter.convert('头发'), '頭髮');

        // Non-BMP single char, non-BMP phrase, and adjacent emoji.
        expect(converter.convert('𠀀'), '𠀁');
        expect(converter.convert('😀𠀀测试🔥𠀀'), '😀𠀂測試🔥𠀁');
        expect(_hasLoneSurrogate(converter.convert('😀𠀀测试🔥𠀀')), isFalse);
      },
    );

    test('caps in-memory cache at 4000 entries', () {
      final converter = ZhConverter.fromDictionaries(
        phrasesText: '简体\t簡體\n',
        charactersText: '体\t體\n',
      );

      for (var i = 0; i < 4050; i++) {
        expect(converter.convert('简体_$i'), '簡體_$i');
      }
      expect(converter.cacheLength, ZhConverter.defaultCacheLimit);
      expect(converter.cacheLength, 4000);

      converter.clearCache();
      expect(converter.cacheLength, 0);
    });

    test('throws FormatException when dictionaries have no valid entries', () {
      expect(
        () => ZhConverter.fromDictionaries(
          phrasesText: '# empty\n\n',
          charactersText: 'invalid_line_without_tab\n',
        ),
        throwsFormatException,
      );
    });
  });

  group('Real OpenCC 1.1.9 dictionaries', () {
    test('loads only requested direction assets via rootBundle', () async {
      final requested = <String>[];
      Future<String> spyLoader(String assetPath) {
        requested.add(assetPath);
        return rootBundle.loadString(assetPath, cache: false);
      }

      final s2t = await loadZhConverter(
        ConvertDirection.s2t,
        assetLoader: spyLoader,
      );
      expect(
        requested,
        unorderedEquals(<String>[s2tPhrasesAsset, s2tCharactersAsset]),
      );
      expect(s2t.convert('简体中文'), '簡體中文');

      requested.clear();

      final t2s = await loadZhConverter(
        ConvertDirection.t2s,
        assetLoader: spyLoader,
      );
      expect(
        requested,
        unorderedEquals(<String>[t2sPhrasesAsset, t2sCharactersAsset]),
      );
      expect(t2s.convert('簡體中文'), '简体中文');
    });

    test('converts s2t and t2s with ambiguity, raw text, and emoji', () async {
      final s2t = await loadZhConverter(ConvertDirection.s2t);
      final t2s = await loadZhConverter(ConvertDirection.t2s);

      // s2t bidirectional & disambiguation
      expect(s2t.convert('简体中文'), '簡體中文');
      expect(s2t.convert('繁简转换'), '繁簡轉換');
      expect(s2t.convert('漫画阅读器'), '漫畫閱讀器');
      expect(s2t.convert('发现头发'), '發現頭髮');
      expect(s2t.convert('皇后以后'), '皇后以後');
      expect(s2t.convert('干燥的干部不干涉'), '乾燥的幹部不干涉');
      // OpenCC ver.1.1.9 STPhrases.txt maps 面条 -> 麪條.
      expect(s2t.convert('表面面条'), '表面麪條');

      // t2s bidirectional & disambiguation
      expect(t2s.convert('簡體中文'), '简体中文');
      expect(t2s.convert('繁簡轉換'), '繁简转换');
      expect(t2s.convert('漫畫閱讀器'), '漫画阅读器');
      expect(t2s.convert('頭髮與發現'), '头发与发现');
      expect(t2s.convert('皇后以後'), '皇后以后');
      expect(t2s.convert('乾燥的乾隆與乾坤'), '干燥的乾隆与乾坤');
      // OpenCC ver.1.1.9 TSCharacters.txt maps both 麪 and 麵 back to 面.
      expect(t2s.convert('表面麪條'), '表面面条');
      expect(t2s.convert('表面麵條'), '表面面条');

      // Original / untouched ASCII & empty
      expect(s2t.convert(''), '');
      expect(s2t.convert('Hello, Wnacg 123!'), 'Hello, Wnacg 123!');
      expect(t2s.convert('Hello, Wnacg 123!'), 'Hello, Wnacg 123!');

      // Emoji, ZWJ sequences, flags, skin tones, and non-BMP CJK
      const s2tEmojiInput = '😀发现头发👨‍👩‍👧‍👦简体中文🇯🇵👍🏽';
      final s2tEmojiOutput = s2t.convert(s2tEmojiInput);
      expect(s2tEmojiOutput, '😀發現頭髮👨‍👩‍👧‍👦簡體中文🇯🇵👍🏽');
      expect(_hasLoneSurrogate(s2tEmojiOutput), isFalse);

      const t2sEmojiInput = '😀頭髮與發現👨‍👩‍👧‍👦簡體中文🇯🇵👍🏽';
      final t2sEmojiOutput = t2s.convert(t2sEmojiInput);
      expect(t2sEmojiOutput, '😀头发与发现👨‍👩‍👧‍👦简体中文🇯🇵👍🏽');
      expect(_hasLoneSurrogate(t2sEmojiOutput), isFalse);

      final s2tNonBmpCjk = s2t.convert('𠀀简体中文𠀁');
      expect(s2tNonBmpCjk, contains('簡體中文'));
      expect(_hasLoneSurrogate(s2tNonBmpCjk), isFalse);
    });
  });

  group('content_convert config, persistence, and UI', () {
    test('persists contentConvertMode as off/s2t/t2s and loads on demand', () async {
      final root = await createTempRoot('persist_');
      await initStorage(root: root.path);

      final loadedAssets = <String>[];
      Future<String> spyLoader(String assetPath) {
        loadedAssets.add(assetPath);
        return rootBundle.loadString(assetPath, cache: false);
      }

      resetContentConvertForTest(assetLoader: spyLoader);

      // Default mode is off and loads zero dictionary assets.
      await initContentConvert();
      expect(currentContentConvertMode, ContentConvertMode.off);
      expect(loadedAssets, isEmpty);
      expect(ccConvert('发现头发'), '发现头发');

      // Switch to s2t -> persists 's2t' and loads only ST* assets.
      expect(await setContentConvertMode(ContentConvertMode.s2t), isTrue);
      expect(await readProperty(contentConvertPropertyKey), 's2t');
      expect(
        loadedAssets,
        unorderedEquals(<String>[s2tPhrasesAsset, s2tCharactersAsset]),
      );
      expect(ccConvert('发现头发'), '發現頭髮');

      // Restart with persisted 's2t'.
      loadedAssets.clear();
      resetContentConvertForTest(assetLoader: spyLoader);
      await initContentConvert();
      expect(currentContentConvertMode, ContentConvertMode.s2t);
      expect(
        loadedAssets,
        unorderedEquals(<String>[s2tPhrasesAsset, s2tCharactersAsset]),
      );
      expect(ccConvert('皇后以后'), '皇后以後');

      // Switch to t2s -> persists 't2s' and loads only TS* assets.
      loadedAssets.clear();
      expect(await setContentConvertMode(ContentConvertMode.t2s), isTrue);
      expect(await readProperty(contentConvertPropertyKey), 't2s');
      expect(
        loadedAssets,
        unorderedEquals(<String>[t2sPhrasesAsset, t2sCharactersAsset]),
      );
      expect(ccConvert('乾燥的乾隆'), '干燥的乾隆');

      // Switch back to off -> persists 'off' and returns raw text.
      loadedAssets.clear();
      expect(await setContentConvertMode(ContentConvertMode.off), isTrue);
      expect(await readProperty(contentConvertPropertyKey), 'off');
      expect(loadedAssets, isEmpty);
      expect(ccConvert('乾燥的乾隆'), '乾燥的乾隆');
    });

    test(
      'initContentConvert falls back to raw text without overwriting saved mode',
      () async {
        final root = await createTempRoot('init_fail_');
        await initStorage(root: root.path);
        await writeProperty(contentConvertPropertyKey, 's2t');

        resetContentConvertForTest(
          assetLoader: (path) async => throw StateError('Missing $path'),
        );

        await initContentConvert();
        expect(currentContentConvertMode, ContentConvertMode.off);
        expect(contentConvertLoadError, contentConvertLoadFailedMessage);
        expect(ccConvert('简体中文'), '简体中文');
        expect(await readProperty(contentConvertPropertyKey), 's2t');
      },
    );

    testWidgets(
      'falls back to original text with user notice when loading fails',
      (WidgetTester tester) async {
        Future<String> failingLoader(String assetPath) async {
          throw StateError('Missing asset: $assetPath');
        }

        resetContentConvertForTest(assetLoader: failingLoader);
        final ok = await setContentConvertMode(
          ContentConvertMode.s2t,
          persist: false,
        );

        expect(ok, isFalse);
        expect(currentContentConvertMode, ContentConvertMode.off);
        expect(contentConvertLoadError, contentConvertLoadFailedMessage);
        expect(ccConvert('简体中文'), '简体中文');

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  contentConvertSetting(),
                  const CcText('简体中文'),
                ],
              ),
            ),
          ),
        );

        expect(find.text('繁简转换'), findsOneWidget);
        expect(
          find.textContaining(contentConvertLoadFailedMessage),
          findsOneWidget,
        );
        expect(find.text('简体中文'), findsOneWidget);
      },
    );

    testWidgets(
      'CcText, CcSelectableText, and CcBuilder rebuild on mode change',
      (WidgetTester tester) async {
        resetContentConvertForTest();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const CcText('发现头发 / 乾燥的乾隆'),
                  const CcSelectableText('皇后以后'),
                  CcBuilder((context) => Text(ccConvert('😀简体中文🔥'))),
                ],
              ),
            ),
          ),
        );

        expect(find.text('发现头发 / 乾燥的乾隆'), findsOneWidget);
        expect(find.text('皇后以后'), findsOneWidget);
        expect(find.text('😀简体中文🔥'), findsOneWidget);

        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.s2t, persist: false),
        );
        await tester.pump();

        expect(find.text('發現頭髮 / 乾燥的乾隆'), findsOneWidget);
        expect(find.text('皇后以後'), findsOneWidget);
        expect(find.text('😀簡體中文🔥'), findsOneWidget);

        await tester.runAsync(
          () => setContentConvertMode(ContentConvertMode.t2s, persist: false),
        );
        await tester.pump();

        expect(find.text('发现头发 / 干燥的乾隆'), findsOneWidget);
        expect(find.text('皇后以后'), findsOneWidget);
        expect(find.text('😀简体中文🔥'), findsOneWidget);

        await setContentConvertMode(ContentConvertMode.off, persist: false);
        await tester.pump();

        expect(find.text('发现头发 / 乾燥的乾隆'), findsOneWidget);
        expect(find.text('皇后以后'), findsOneWidget);
        expect(find.text('😀简体中文🔥'), findsOneWidget);
      },
    );
  });
}
