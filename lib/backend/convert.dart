import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart'
    show kDebugMode, kIsWeb, visibleForTesting;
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

/// Executes a pure-Dart OpenCC trie parse task, offloading to a background
/// isolate when [offload] is true.
typedef ZhTrieParseRunner =
    Future<R> Function<Q, R>(
      R Function(Q request) task,
      Q request, {
      required bool offload,
    });

/// Minimum combined dictionary UTF-16 code-unit length at or above which
/// [loadZhConverter] offloads trie parsing to a background isolate via
/// [Isolate.run]. Real OpenCC dictionaries (`t2s` ~14k, `s2t` ~350k code units)
/// always exceed this threshold, while tiny synthetic test fixtures stay inline.
const int defaultZhTrieIsolateOffloadChars = 4096;

const String s2tPhrasesAsset = 'lib/assets/STPhrases.txt';
const String s2tCharactersAsset = 'lib/assets/STCharacters.txt';
const String t2sPhrasesAsset = 'lib/assets/TSPhrases.txt';
const String t2sCharactersAsset = 'lib/assets/TSCharacters.txt';

class _TrieNode {
  String? replacement;
  Map<int, _TrieNode>? children;
}

/// Immutable parsed OpenCC trie shared safely across [ZhConverter] instances.
class _ZhTrie {
  final _TrieNode root;

  const _ZhTrie(this.root);
}

typedef _DictParseRequest = ({String phrasesText, String charactersText});

_ZhTrie _parseZhTrie(_DictParseRequest request) {
  final root = _TrieNode();
  final phraseCount = ZhConverter._parseEntries(request.phrasesText, root);
  final charCount = ZhConverter._parseEntries(request.charactersText, root);
  if (phraseCount + charCount == 0) {
    throw const FormatException('OpenCC dictionary contains no valid entries');
  }
  return _ZhTrie(root);
}

ZhTrieParseRunner? _zhTrieParseRunner;
DictAssetLoader? _defaultZhAssetLoaderOverride;
final Map<ConvertDirection, _ZhTrie> _sharedTrieCache =
    <ConvertDirection, _ZhTrie>{};
final Map<ConvertDirection, Future<_ZhTrie>> _inFlightTrieLoads =
    <ConvertDirection, Future<_ZhTrie>>{};
int _trieCacheGeneration = 0;

/// Sets a test override for how OpenCC trie parse tasks are dispatched (inline
/// vs background isolate). Passing `null` restores the default [Isolate.run]
/// runner.
@visibleForTesting
void setZhTrieParseRunnerForTest(ZhTrieParseRunner? runner) {
  _zhTrieParseRunner = runner;
}

/// Sets a test override for the default OpenCC dictionary asset loader used
/// when [loadZhConverter] is called without an explicit `assetLoader`.
/// Passing `null` restores [rootBundle.loadString].
@visibleForTesting
void setDefaultZhAssetLoaderForTest(DictAssetLoader? loader) {
  _defaultZhAssetLoaderOverride = loader;
}

/// Clears the process-wide shared OpenCC trie cache and detaches any in-flight
/// loads for deterministic tests.
@visibleForTesting
void resetZhConverterCacheForTest() {
  _trieCacheGeneration++;
  _sharedTrieCache.clear();
  _inFlightTrieLoads.clear();
}

/// Returns whether two [ZhConverter] instances share the same underlying
/// immutable OpenCC trie while maintaining independent LRU caches.
@visibleForTesting
bool sharesZhTrieForTest(ZhConverter a, ZhConverter b) =>
    identical(a._trie, b._trie);

bool _isRunningInFakeAsyncZone() {
  final probe = Timer(Duration.zero, () {});
  final isFake = probe.runtimeType.toString().contains('Fake');
  probe.cancel();
  return isFake;
}

Future<R> _defaultZhTrieParseRunner<Q, R>(
  R Function(Q request) task,
  Q request, {
  required bool offload,
}) async {
  if (offload && !kIsWeb && !(kDebugMode && _isRunningInFakeAsyncZone())) {
    try {
      return await Isolate.run(() => task(request));
    } on UnsupportedError {
      return task(request);
    }
  }
  return task(request);
}

/// Returns `true` when [phrasesText] and [charactersText] meet the offload
/// threshold for background isolate trie parsing.
bool shouldOffloadZhTrieParse(
  String phrasesText,
  String charactersText, [
  int thresholdChars = defaultZhTrieIsolateOffloadChars,
]) {
  if (thresholdChars <= 0) {
    return true;
  }
  return phrasesText.length + charactersText.length >= thresholdChars;
}

Future<String> _defaultZhAssetLoader(String path) =>
    rootBundle.loadString(path, cache: false);

Future<_ZhTrie> _loadAndParseZhTrie(
  ConvertDirection direction,
  DictAssetLoader loader,
) async {
  final (phrasesAsset, charactersAsset) = dictAssetsForDirection(direction);
  final texts = await Future.wait<String>([
    loader(phrasesAsset),
    loader(charactersAsset),
  ]);
  final phrasesText = texts[0];
  final charactersText = texts[1];
  final offload = shouldOffloadZhTrieParse(phrasesText, charactersText);
  final runner = _zhTrieParseRunner ?? _defaultZhTrieParseRunner;
  return runner(_parseZhTrie, (
    phrasesText: phrasesText,
    charactersText: charactersText,
  ), offload: offload);
}

/// Pure-Dart OpenCC dictionary converter using forward longest-match over
/// Unicode code points (safe for non-BMP CJK characters and emoji).
class ZhConverter {
  /// Maximum number of converted strings retained in the in-memory LRU cache.
  static const int defaultCacheLimit = 4000;

  final _ZhTrie _trie;
  final int cacheLimit;
  final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  ZhConverter._({required _ZhTrie trie, required this.cacheLimit})
    : _trie = trie;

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
    final trie = _parseZhTrie((
      phrasesText: phrasesText,
      charactersText: charactersText,
    ));
    return ZhConverter._(trie: trie, cacheLimit: cacheLimit);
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
    final rootChildren = _trie.root.children;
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
///
/// When using the default asset loader (`assetLoader == null`), parsed tries
/// are cached and concurrent in-flight loads for the same [direction] are
/// deduplicated process-wide while each returned [ZhConverter] retains its own
/// independent LRU cache. Passing a custom [assetLoader] bypasses the shared
/// trie cache so tests remain isolated.
Future<ZhConverter> loadZhConverter(
  ConvertDirection direction, {
  DictAssetLoader? assetLoader,
  int cacheLimit = ZhConverter.defaultCacheLimit,
}) async {
  if (cacheLimit < 0) {
    throw RangeError.value(cacheLimit, 'cacheLimit', 'Must be non-negative');
  }

  if (assetLoader != null) {
    final trie = await _loadAndParseZhTrie(direction, assetLoader);
    return ZhConverter._(trie: trie, cacheLimit: cacheLimit);
  }

  final cached = _sharedTrieCache[direction];
  if (cached != null) {
    return ZhConverter._(trie: cached, cacheLimit: cacheLimit);
  }

  final inFlight = _inFlightTrieLoads[direction];
  if (inFlight != null) {
    final trie = await inFlight;
    return ZhConverter._(trie: trie, cacheLimit: cacheLimit);
  }

  final generation = _trieCacheGeneration;
  final loader = _defaultZhAssetLoaderOverride ?? _defaultZhAssetLoader;
  final future = _loadAndParseZhTrie(direction, loader);
  _inFlightTrieLoads[direction] = future;
  try {
    final trie = await future;
    if (generation == _trieCacheGeneration) {
      _sharedTrieCache[direction] = trie;
    }
    return ZhConverter._(trie: trie, cacheLimit: cacheLimit);
  } finally {
    if (identical(_inFlightTrieLoads[direction], future)) {
      _inFlightTrieLoads.remove(direction);
    }
  }
}
