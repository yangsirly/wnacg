import 'dart:collection';
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// Supported Chinese script conversion directions.
enum ConvertDirection {
  /// Simplified Chinese to Traditional Chinese (OpenCC s2t).
  s2t,

  /// Traditional Chinese to Simplified Chinese (OpenCC t2s).
  t2s,
}

/// Asset loader abstraction; defaults to Flutter [rootBundle.loadString].
typedef DictAssetLoader = Future<String> Function(String assetPath);

const String s2tPhrasesAsset = 'lib/assets/STPhrases.txt';
const String s2tCharactersAsset = 'lib/assets/STCharacters.txt';
const String t2sPhrasesAsset = 'lib/assets/TSPhrases.txt';
const String t2sCharactersAsset = 'lib/assets/TSCharacters.txt';

/// Pure-Dart OpenCC dictionary converter using forward longest-match over
/// Unicode code points (safe for non-BMP CJK characters and emoji).
class ZhConverter {
  /// Maximum number of converted strings retained in the in-memory LRU cache.
  static const int defaultCacheLimit = 4000;

  final Map<int, String> _singleMap;
  final Map<String, String> _multiMap;
  final Map<int, int> _maxMultiLen;
  final int cacheLimit;
  final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  ZhConverter._({
    required Map<int, String> singleMap,
    required Map<String, String> multiMap,
    required Map<int, int> maxMultiLen,
    required this.cacheLimit,
  }) : _singleMap = singleMap,
       _multiMap = multiMap,
       _maxMultiLen = maxMultiLen;

  /// Builds a converter from raw OpenCC TSV dictionary texts.
  ///
  /// Phrase entries are loaded first so phrases always take priority over
  /// single-character mappings when keys collide. For each line, only the
  /// first space-delimited candidate after the tab delimiter is kept.
  factory ZhConverter.fromDictionaries({
    required String phrasesText,
    required String charactersText,
    int cacheLimit = defaultCacheLimit,
  }) {
    if (cacheLimit < 0) {
      throw RangeError.value(cacheLimit, 'cacheLimit', 'Must be non-negative');
    }
    final singleMap = <int, String>{};
    final multiMap = <String, String>{};
    final maxMultiLen = <int, int>{};

    final phraseCount = _parseEntries(
      phrasesText,
      singleMap,
      multiMap,
      maxMultiLen,
    );
    final charCount = _parseEntries(
      charactersText,
      singleMap,
      multiMap,
      maxMultiLen,
    );

    if (phraseCount + charCount == 0) {
      throw const FormatException('OpenCC dictionary contains no valid entries');
    }

    return ZhConverter._(
      singleMap: singleMap,
      multiMap: multiMap,
      maxMultiLen: maxMultiLen,
      cacheLimit: cacheLimit,
    );
  }

  /// Number of entries currently stored in the conversion cache.
  int get cacheLength => _cache.length;

  /// Clears all cached conversion results.
  void clearCache() => _cache.clear();

  /// Converts [input] using longest-match rules and a bounded LRU cache.
  String convert(String input) {
    if (input.isEmpty) {
      return input;
    }
    if (cacheLimit > 0) {
      final cached = _cache.remove(input);
      if (cached != null) {
        _cache[input] = cached;
        return cached;
      }
    }

    final converted = _convertUncached(input);

    if (cacheLimit > 0) {
      if (_cache.length >= cacheLimit) {
        _cache.remove(_cache.keys.first);
      }
      _cache[input] = converted;
    }
    return converted;
  }

  String _convertUncached(String input) {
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

    if (buffer == null) {
      return input;
    }
    if (copyStart < input.length) {
      buffer.write(input.substring(copyStart));
    }
    return buffer.toString();
  }

  static int _parseEntries(
    String content,
    Map<int, String> singleMap,
    Map<String, String> multiMap,
    Map<int, int> maxMultiLen,
  ) {
    if (content.isEmpty) {
      return 0;
    }
    final normalized =
        content.codeUnitAt(0) == 0xFEFF ? content.substring(1) : content;
    var added = 0;

    for (final line in LineSplitter.split(normalized)) {
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      final tabIndex = line.indexOf('\t');
      if (tabIndex <= 0 || tabIndex + 1 >= line.length) {
        continue;
      }

      final key = line.substring(0, tabIndex);
      final rest = line.substring(tabIndex + 1).trimLeft();
      if (key.isEmpty || rest.isEmpty) {
        continue;
      }

      final spaceIndex = rest.indexOf(' ');
      final value =
          spaceIndex < 0 ? rest.trimRight() : rest.substring(0, spaceIndex);
      if (value.isEmpty) {
        continue;
      }

      final iterator = key.runes.iterator;
      if (!iterator.moveNext()) {
        continue;
      }
      final firstRune = iterator.current;
      var runeCount = 1;
      while (iterator.moveNext()) {
        runeCount++;
      }

      if (runeCount == 1) {
        if (!singleMap.containsKey(firstRune)) {
          singleMap[firstRune] = value;
          added++;
        }
      } else {
        if (!multiMap.containsKey(key)) {
          multiMap[key] = value;
          final prevMax = maxMultiLen[firstRune];
          if (prevMax == null || runeCount > prevMax) {
            maxMultiLen[firstRune] = runeCount;
          }
          added++;
        }
      }
    }

    return added;
  }
}

/// Returns the `(phrasesAsset, charactersAsset)` paths for [direction].
(String phrasesAsset, String charactersAsset) dictAssetsForDirection(
  ConvertDirection direction,
) {
  switch (direction) {
    case ConvertDirection.s2t:
      return (s2tPhrasesAsset, s2tCharactersAsset);
    case ConvertDirection.t2s:
      return (t2sPhrasesAsset, t2sCharactersAsset);
  }
}

/// Loads only the OpenCC dictionaries required for [direction] on demand.
Future<ZhConverter> loadZhConverter(
  ConvertDirection direction, {
  DictAssetLoader? assetLoader,
  int cacheLimit = ZhConverter.defaultCacheLimit,
}) async {
  final load =
      assetLoader ?? ((String path) => rootBundle.loadString(path, cache: false));
  final (phrasesAsset, charactersAsset) = dictAssetsForDirection(direction);
  final texts = await Future.wait<String>([
    load(phrasesAsset),
    load(charactersAsset),
  ]);
  return ZhConverter.fromDictionaries(
    phrasesText: texts[0],
    charactersText: texts[1],
    cacheLimit: cacheLimit,
  );
}
