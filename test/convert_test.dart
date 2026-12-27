import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';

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

class _ReferenceBackwardMatcher {
  final Map<int, String> _singleMap;
  final Map<String, String> _multiMap;
  final Map<int, int> _maxMultiLen;

  _ReferenceBackwardMatcher._(
    this._singleMap,
    this._multiMap,
    this._maxMultiLen,
  );

  factory _ReferenceBackwardMatcher.fromDictionaries({
    required String phrasesText,
    required String charactersText,
  }) {
    final singleMap = <int, String>{};
    final multiMap = <String, String>{};
    final maxMultiLen = <int, int>{};
    _parseEntries(phrasesText, singleMap, multiMap, maxMultiLen);
    _parseEntries(charactersText, singleMap, multiMap, maxMultiLen);
    return _ReferenceBackwardMatcher._(singleMap, multiMap, maxMultiLen);
  }

  String convert(String input) {
    if (input.isEmpty) return input;
    final runes = <int>[];
    final offsets = <int>[];
    var utf16Index = 0;
    for (final rune in input.runes) {
      runes.add(rune);
      offsets.add(utf16Index);
      utf16Index += rune > 0xFFFF ? 2 : 1;
    }
    offsets.add(utf16Index);

    final totalRunes = runes.length;
    StringBuffer? buffer;
    var copyStart = 0;
    var i = 0;

    while (i < totalRunes) {
      final rune = runes[i];
      String? replacement;
      var matchedRunes = 1;

      final maxLen = _maxMultiLen[rune];
      if (maxLen != null) {
        final limit = i + maxLen <= totalRunes ? maxLen : totalRunes - i;
        for (var len = limit; len >= 2; len--) {
          final slice = input.substring(offsets[i], offsets[i + len]);
          final hit = _multiMap[slice];
          if (hit != null) {
            replacement = hit;
            matchedRunes = len;
            break;
          }
        }
      }

      replacement ??= _singleMap[rune];

      if (replacement != null) {
        final startUtf16 = offsets[i];
        final endUtf16 = offsets[i + matchedRunes];
        final unchanged =
            replacement.length == (endUtf16 - startUtf16) &&
            input.startsWith(replacement, startUtf16);
        if (!unchanged) {
          buffer ??= StringBuffer();
          if (startUtf16 > copyStart) {
            buffer.write(input.substring(copyStart, startUtf16));
          }
          buffer.write(replacement);
          copyStart = endUtf16;
        }
        i += matchedRunes;
      } else {
        i += 1;
      }
    }

    if (buffer == null) return input;
    if (copyStart < input.length) {
      buffer.write(input.substring(copyStart));
    }
    return buffer.toString();
  }

  static void _parseEntries(
    String content,
    Map<int, String> singleMap,
    Map<String, String> multiMap,
    Map<int, int> maxMultiLen,
  ) {
    if (content.isEmpty) return;
    final normalized = content.codeUnitAt(0) == 0xFEFF
        ? content.substring(1)
        : content;
    for (final line in LineSplitter.split(normalized)) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final tabIndex = line.indexOf('\t');
      if (tabIndex <= 0 || tabIndex + 1 >= line.length) continue;
      final key = line.substring(0, tabIndex);
      final rest = line.substring(tabIndex + 1).trimLeft();
      if (key.isEmpty || rest.isEmpty) continue;
      final spaceIndex = rest.indexOf(' ');
      final value = spaceIndex < 0
          ? rest.trimRight()
          : rest.substring(0, spaceIndex);
      if (value.isEmpty) continue;
      final iterator = key.runes.iterator;
      if (!iterator.moveNext()) continue;
      final firstRune = iterator.current;
      var runeCount = 1;
      while (iterator.moveNext()) {
        runeCount++;
      }
      if (runeCount == 1) {
        singleMap.putIfAbsent(firstRune, () => value);
      } else if (!multiMap.containsKey(key)) {
        multiMap[key] = value;
        final prevMax = maxMultiLen[firstRune];
        if (prevMax == null || runeCount > prevMax) {
          maxMultiLen[firstRune] = runeCount;
        }
      }
    }
  }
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
    setZhTrieParseRunnerForTest(null);
    setDefaultZhAssetLoaderForTest(null);
    resetZhConverterCacheForTest();
    discoverMatcherProvider.resetForTest();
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

    test(
      'handles overlapping prefixes, fallback, priority, and untouched identity',
      () {
        final converter = ZhConverter.fromDictionaries(
          phrasesText:
              'a\tA1\n'
              'a\tA2\n'
              'ab\tAB\n'
              'abcd\tABCD\n'
              'abce\tABCE\n'
              'xy\tXY\n'
              '皇后\t皇后\n',
          charactersText:
              'a\tCHAR_A\n'
              'a\tCHAR_A2\n'
              'c\tC\n'
              'z\tZ\n',
          cacheLimit: 0,
        );

        // First-entry-wins and phrase-over-character priority.
        expect(converter.convert('a'), 'A1');

        // Deepest valid prefix fallback when a longer trie branch fails mid-way
        // (branch 'abc' has no replacement, so 'abcx' falls back to 'ab' + 'c' + 'x').
        expect(converter.convert('abcx'), 'ABCx');
        expect(converter.convert('abcd'), 'ABCD');
        expect(converter.convert('abce'), 'ABCE');
        expect(converter.convert('ax'), 'A1x');

        // Prefix miss with no shorter replacement advances by one code point.
        expect(converter.convert('xz'), 'xZ');
        expect(converter.convert('xy'), 'XY');

        // Untouched inputs and identity-mapped spans return the original string instance.
        const untouched = 'hello_123';
        expect(identical(converter.convert(untouched), untouched), isTrue);
        const identityMapped = '皇后';
        expect(
          identical(converter.convert(identityMapped), identityMapped),
          isTrue,
        );
      },
    );

    test(
      'preserves non-BMP characters, emoji ZWJ sequences, and lone surrogates',
      () {
        final converter = ZhConverter.fromDictionaries(
          phrasesText:
              '头发\t頭髮\n'
              '𠀀测试\t𠀂測試\n',
          charactersText:
              '测\t測\n'
              '𠀀\t𠀁\n',
          cacheLimit: 0,
        );

        // Non-BMP char sharing the same high surrogate (0xD840) as '𠀀' must
        // advance by a full surrogate pair on miss without splitting it.
        const sharedHighSurrogateMiss = '𠀅头发𠀀测试𠀅';
        final nonBmpOut = converter.convert(sharedHighSurrogateMiss);
        expect(nonBmpOut, '𠀅頭髮𠀂測試𠀅');
        expect(_hasLoneSurrogate(nonBmpOut), isFalse);

        // Emoji ZWJ sequences, flags, and skin tone modifiers remain intact.
        const zwjInput = '👨‍👩‍👧‍👦头发👩‍🔬🇯🇵👍🏽𠀀';
        final zwjOut = converter.convert(zwjInput);
        expect(zwjOut, '👨‍👩‍👧‍👦頭髮👩‍🔬🇯🇵👍🏽𠀁');
        expect(_hasLoneSurrogate(zwjOut), isFalse);

        // Lone high surrogates, lone low surrogates, and reversed pairs do not throw
        // and stay intact while adjacent text still converts.
        expect(converter.convert('\uD800'), '\uD800');
        expect(converter.convert('\uDC00'), '\uDC00');
        expect(converter.convert('\uD800测'), '\uD800測');
        expect(converter.convert('测\uD800'), '測\uD800');
        expect(converter.convert('\uDC00头发\uD83D'), '\uDC00頭髮\uD83D');
        expect(converter.convert('\uD840头发\uDC00'), '\uD840頭髮\uDC00');
        expect(converter.convert('\uDC00\uD800测'), '\uDC00\uD800測');
      },
    );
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

    test(
      'matches reference backward matcher across ST and TS dictionaries',
      () async {
        final stPhrases = await rootBundle.loadString(
          s2tPhrasesAsset,
          cache: false,
        );
        final stChars = await rootBundle.loadString(
          s2tCharactersAsset,
          cache: false,
        );
        final tsPhrases = await rootBundle.loadString(
          t2sPhrasesAsset,
          cache: false,
        );
        final tsChars = await rootBundle.loadString(
          t2sCharactersAsset,
          cache: false,
        );

        final s2tTrie = ZhConverter.fromDictionaries(
          phrasesText: stPhrases,
          charactersText: stChars,
          cacheLimit: 0,
        );
        final s2tRef = _ReferenceBackwardMatcher.fromDictionaries(
          phrasesText: stPhrases,
          charactersText: stChars,
        );

        final t2sTrie = ZhConverter.fromDictionaries(
          phrasesText: tsPhrases,
          charactersText: tsChars,
          cacheLimit: 0,
        );
        final t2sRef = _ReferenceBackwardMatcher.fromDictionaries(
          phrasesText: tsPhrases,
          charactersText: tsChars,
        );

        final samples = <String>[
          '',
          'Hello, Wnacg 123!',
          '简体中文繁简转换漫画阅读器',
          '发现头发丝皇后以后干燥的干部不干涉表面面条',
          '頭髮與發現皇后以後乾燥的乾隆與乾坤表面麪條表面麵條',
          '😀发现头发👨‍👩‍👧‍👦简体中文🇯🇵👍🏽𠀀𠀅',
          '😀頭髮與發現👨‍👩‍👧‍👦簡體中文🇯🇵👍🏽𠀀𠀅',
          '\uD800发现头发\uDC00简体中文\uD840\uD83D',
        ];

        // Add sampled phrase keys and truncated prefixes from both phrase dictionaries.
        void collectSampleKeys(String text) {
          var count = 0;
          for (final line in LineSplitter.split(text)) {
            if (line.isEmpty || line.startsWith('#')) continue;
            final tab = line.indexOf('\t');
            if (tab <= 0) continue;
            if (count % 97 == 0) {
              final key = line.substring(0, tab);
              samples.add(key);
              samples.add('前$key后');
              if (key.length > 2) {
                samples.add('${key.substring(0, key.length - 1)}测试');
              }
            }
            count++;
          }
        }

        collectSampleKeys(stPhrases);
        collectSampleKeys(tsPhrases);

        for (final sample in samples) {
          expect(
            s2tTrie.convert(sample),
            s2tRef.convert(sample),
            reason: 's2t mismatch for: $sample',
          );
          expect(
            t2sTrie.convert(sample),
            t2sRef.convert(sample),
            reason: 't2s mismatch for: $sample',
          );
        }
      },
    );
  });

  group('content_convert config, persistence, and UI', () {
    test(
      'persists contentConvertMode as off/s2t/t2s and loads on demand',
      () async {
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
      },
    );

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
                children: [contentConvertSetting(), const CcText('简体中文')],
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

    testWidgets('CcText and CcBuilder rebuild on mode change', (
      WidgetTester tester,
    ) async {
      resetContentConvertForTest();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                const CcText('发现头发 / 乾燥的乾隆'),
                CcBuilder((context) => Text(ccConvert('😀简体中文🔥'))),
              ],
            ),
          ),
        ),
      );

      expect(find.text('发现头发 / 乾燥的乾隆'), findsOneWidget);
      expect(find.text('😀简体中文🔥'), findsOneWidget);

      await tester.runAsync(
        () => setContentConvertMode(ContentConvertMode.s2t, persist: false),
      );
      await tester.pump();

      expect(find.text('發現頭髮 / 乾燥的乾隆'), findsOneWidget);
      expect(find.text('😀簡體中文🔥'), findsOneWidget);

      await tester.runAsync(
        () => setContentConvertMode(ContentConvertMode.t2s, persist: false),
      );
      await tester.pump();

      expect(find.text('发现头发 / 干燥的乾隆'), findsOneWidget);
      expect(find.text('😀简体中文🔥'), findsOneWidget);

      await setContentConvertMode(ContentConvertMode.off, persist: false);
      await tester.pump();

      expect(find.text('发现头发 / 乾燥的乾隆'), findsOneWidget);
      expect(find.text('😀简体中文🔥'), findsOneWidget);
    });
  });

  group('OpenCC isolate offload and shared trie cache', () {
    test(
      'concurrent loadZhConverter calls for same direction share one asset load and one trie build with independent LRU caches',
      () async {
        resetZhConverterCacheForTest();
        var assetLoads = 0;
        var parseCalls = 0;
        final gate = Completer<void>();

        setDefaultZhAssetLoaderForTest((String assetPath) async {
          assetLoads++;
          await gate.future;
          if (assetPath == s2tPhrasesAsset) {
            return '发现\t發現\n头发\t頭髮\n';
          }
          if (assetPath == s2tCharactersAsset) {
            return '体\t體\n简\t簡\n';
          }
          throw StateError('Unexpected asset: $assetPath');
        });

        setZhTrieParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          parseCalls++;
          return task(request);
        });

        final futureA = loadZhConverter(ConvertDirection.s2t, cacheLimit: 10);
        final futureB = loadZhConverter(ConvertDirection.s2t, cacheLimit: 20);
        gate.complete();

        final results = await Future.wait<ZhConverter>([futureA, futureB]);
        final convA = results[0];
        final convB = results[1];

        expect(assetLoads, 2); // phrases + characters loaded once total
        expect(parseCalls, 1); // single trie build shared by both callers
        expect(sharesZhTrieForTest(convA, convB), isTrue);
        expect(convA.cacheLimit, 10);
        expect(convB.cacheLimit, 20);

        expect(convA.convert('发现头发'), '發現頭髮');
        expect(convA.cacheLength, 1);
        expect(convB.cacheLength, 0);

        expect(convB.convert('简体'), '簡體');
        expect(convB.cacheLength, 1);
        convA.clearCache();
        expect(convA.cacheLength, 0);
        expect(convB.cacheLength, 1);
      },
    );

    test(
      'switching s2t -> off -> s2t reuses cached trie without reloading assets or reparsing',
      () async {
        resetZhConverterCacheForTest();
        var assetLoads = 0;
        var parseCalls = 0;

        setDefaultZhAssetLoaderForTest((String assetPath) async {
          assetLoads++;
          if (assetPath == s2tPhrasesAsset) {
            return '发现\t發現\n头发\t頭髮\n';
          }
          if (assetPath == s2tCharactersAsset) {
            return '简\t簡\n体\t體\n';
          }
          throw StateError('Unexpected asset: $assetPath');
        });

        setZhTrieParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          parseCalls++;
          return task(request);
        });

        resetContentConvertForTest();

        expect(
          await setContentConvertMode(ContentConvertMode.s2t, persist: false),
          isTrue,
        );
        expect(ccConvert('发现头发'), '發現頭髮');
        expect(assetLoads, 2);
        expect(parseCalls, 1);

        expect(
          await setContentConvertMode(ContentConvertMode.off, persist: false),
          isTrue,
        );
        expect(ccConvert('发现头发'), '发现头发');

        expect(
          await setContentConvertMode(ContentConvertMode.s2t, persist: false),
          isTrue,
        );
        expect(ccConvert('发现头发'), '發現頭髮');
        expect(assetLoads, 2);
        expect(parseCalls, 1);
      },
    );

    test(
      'DiscoverMatcherProvider and FavoriteImportScreen t2s loader share one t2s trie with independent LRU caches',
      () async {
        resetZhConverterCacheForTest();
        discoverMatcherProvider.resetForTest();
        var assetLoads = 0;
        var parseCalls = 0;

        setDefaultZhAssetLoaderForTest((String assetPath) async {
          assetLoads++;
          if (assetPath == t2sPhrasesAsset) {
            return '乾燥\t干燥\n乾隆\t乾隆\n';
          }
          if (assetPath == t2sCharactersAsset) {
            return '體\t体\n簡\t简\n';
          }
          throw StateError('Unexpected asset: $assetPath');
        });

        setZhTrieParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          parseCalls++;
          return task(request);
        });

        final matcher = await discoverMatcherProvider.ensureLoaded();
        final discoverConverter = matcher.t2sConverter;
        expect(discoverConverter, isNotNull);
        expect(discoverConverter!.cacheLimit, 2000);

        // Matches FavoriteImportScreen._ensureFold() call to loadZhConverter(ConvertDirection.t2s).
        final favoriteImportConverter = await loadZhConverter(
          ConvertDirection.t2s,
        );
        expect(
          favoriteImportConverter.cacheLimit,
          ZhConverter.defaultCacheLimit,
        );

        expect(assetLoads, 2);
        expect(parseCalls, 1);
        expect(
          sharesZhTrieForTest(discoverConverter, favoriteImportConverter),
          isTrue,
        );

        expect(discoverConverter.convert('乾燥的乾隆'), '干燥的乾隆');
        expect(discoverConverter.cacheLength, 1);
        expect(favoriteImportConverter.cacheLength, 0);

        expect(favoriteImportConverter.convert('簡體'), '简体');
        expect(favoriteImportConverter.cacheLength, 1);
        discoverConverter.clearCache();
        expect(discoverConverter.cacheLength, 0);
        expect(favoriteImportConverter.cacheLength, 1);
      },
    );

    test(
      'custom assetLoader bypasses global trie cache and failed default load stays retryable',
      () async {
        resetZhConverterCacheForTest();
        var shouldFail = true;
        var defaultLoads = 0;

        setDefaultZhAssetLoaderForTest((String assetPath) async {
          defaultLoads++;
          if (shouldFail) {
            throw StateError('Transient asset error');
          }
          return '简体\t簡體\n';
        });

        await expectLater(
          loadZhConverter(ConvertDirection.s2t),
          throwsStateError,
        );
        expect(defaultLoads, 2);

        shouldFail = false;
        final cachedConv = await loadZhConverter(ConvertDirection.s2t);
        expect(cachedConv.convert('简体'), '簡體');
        expect(defaultLoads, 4);

        final customConv = await loadZhConverter(
          ConvertDirection.s2t,
          assetLoader: (path) async => '简体\t自定義\n',
        );
        expect(customConv.convert('简体'), '自定義');
        expect(sharesZhTrieForTest(cachedConv, customConv), isFalse);
      },
    );

    test(
      'real OpenCC s2t and t2s dictionaries offload parsing and match synchronous fromDictionaries',
      () async {
        resetZhConverterCacheForTest();
        final offloadFlags = <bool>[];
        setZhTrieParseRunnerForTest(<Q, R>(
          R Function(Q request) task,
          Q request, {
          required bool offload,
        }) async {
          offloadFlags.add(offload);
          return task(request);
        });

        await loadZhConverter(ConvertDirection.s2t);
        await loadZhConverter(ConvertDirection.t2s);
        expect(offloadFlags, <bool>[true, true]);

        // Now verify real Isolate.run path (default runner, no override).
        setZhTrieParseRunnerForTest(null);
        resetZhConverterCacheForTest();
        final s2t = await loadZhConverter(ConvertDirection.s2t);
        final t2s = await loadZhConverter(ConvertDirection.t2s);
        expect(s2t.convert('发现头发 皇后以后'), '發現頭髮 皇后以後');
        expect(t2s.convert('乾燥的乾隆 發現頭髮'), '干燥的乾隆 发现头发');
      },
    );
  });
}
