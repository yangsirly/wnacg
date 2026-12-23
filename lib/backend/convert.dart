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

class _TrieNode {
  String? replacement;
  Map<int, _TrieNode>? children;
}

/// Pure-Dart OpenCC dictionary converter using forward longest-match over
/// Unicode code points (safe for non-BMP CJK characters and emoji).
class ZhConverter {
  /// Maximum number of converted strings retained in the in-memory LRU cache.
  static const int defaultCacheLimit = 4000;

  final _TrieNode _root;
  final int cacheLimit;
  final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  ZhConverter._({required _TrieNode root, required this.cacheLimit})
    : _root = root;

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
    final root = _TrieNode();

    final phraseCount = _parseEntries(phrasesText, root);
    final charCount = _parseEntries(charactersText, root);

    if (phraseCount + charCount == 0) {
      throw const FormatException(
        'OpenCC dictionary contains no valid entries',
      );
    }

    return ZhConverter._(root: root, cacheLimit: cacheLimit);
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
    final rootChildren = _root.children;
    if (rootChildren == null) {
      return input;
    }

    final length = input.length;
    StringBuffer? buffer;
    var copyStart = 0;
    var i = 0;

    while (i < length) {
      final firstUnit = input.codeUnitAt(i);
      final firstNode = rootChildren[firstUnit];
      if (firstNode == null) {
        i += _codePointStep(input, i, firstUnit, length);
        continue;
      }

      var node = firstNode;
      String? matchedReplacement;
      var matchedEnd = i;
      var j = i;
      var unit = firstUnit;

      while (true) {
        final replacement = node.replacement;
        if (replacement != null &&
            !_isSplitSurrogatePair(input, j, unit, length)) {
          matchedReplacement = replacement;
          matchedEnd = j + 1;
        }
        final children = node.children;
        final nextIndex = j + 1;
        if (children == null || nextIndex >= length) {
          break;
        }
        final nextUnit = input.codeUnitAt(nextIndex);
        final nextNode = children[nextUnit];
        if (nextNode == null) {
          break;
        }
        node = nextNode;
        j = nextIndex;
        unit = nextUnit;
      }

      if (matchedReplacement != null) {
        final unchanged =
            matchedReplacement.length == (matchedEnd - i) &&
            input.startsWith(matchedReplacement, i);
        if (!unchanged) {
          buffer ??= StringBuffer();
          if (i > copyStart) {
            buffer.write(input.substring(copyStart, i));
          }
          buffer.write(matchedReplacement);
          copyStart = matchedEnd;
        }
        i = matchedEnd;
      } else {
        i += _codePointStep(input, i, firstUnit, length);
      }
    }

    if (buffer == null) {
      return input;
    }
    if (copyStart < length) {
      buffer.write(input.substring(copyStart));
    }
    return buffer.toString();
  }

  static bool _isSplitSurrogatePair(
    String input,
    int index,
    int unit,
    int length,
  ) {
    if (unit < 0xD800 || unit > 0xDBFF || index + 1 >= length) {
      return false;
    }
    final next = input.codeUnitAt(index + 1);
    return next >= 0xDC00 && next <= 0xDFFF;
  }

  static int _codePointStep(String input, int index, int unit, int length) {
    return _isSplitSurrogatePair(input, index, unit, length) ? 2 : 1;
  }

  static int _parseEntries(String content, _TrieNode root) {
    if (content.isEmpty) {
      return 0;
    }
    final normalized = content.codeUnitAt(0) == 0xFEFF
        ? content.substring(1)
        : content;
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
      final value = spaceIndex < 0
          ? rest.trimRight()
          : rest.substring(0, spaceIndex);
      if (value.isEmpty) {
        continue;
      }

      var node = root;
      for (var i = 0; i < key.length; i++) {
        final unit = key.codeUnitAt(i);
        final children = node.children ??= <int, _TrieNode>{};
        node = children.putIfAbsent(unit, _TrieNode.new);
      }

      if (node.replacement == null) {
        node.replacement = value;
        added++;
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
      assetLoader ??
      ((String path) => rootBundle.loadString(path, cache: false));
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
