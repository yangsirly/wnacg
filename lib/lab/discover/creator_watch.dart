import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/convert.dart' show ZhConverter;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/serial_async_queue.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId, recommendGuestAccountScope;

const creatorWatchMaxAuthors = 40;
const creatorWatchMaxHits = 240;
const _maxName = 100;
const _maxTitle = 1000;

/// Bounded additive boost for a work whose title matches a user-confirmed
/// [WatchedArtist] via an explicit artist marker (e.g. `[Circle (Artist)]`).
const double creatorWatchMarkerBoost = 0.35;

/// Bounded additive boost for a work whose title matches a user-confirmed
/// [WatchedArtist] via unstructured title text or non-marker bracket candidate.
const double creatorWatchTitleBoost = 0.20;

ZhConverter? Function()? _sharedCreatorWatchZhConverterProvider;

/// Registers a lazy, non-blocking provider for the shared OpenCC `t2s`
/// converter without creating a circular import with `discover_matcher.dart`.
void registerCreatorWatchZhConverterProvider(
  ZhConverter? Function()? provider,
) {
  _sharedCreatorWatchZhConverterProvider = provider;
}

String _normalizeLowerTerm(String lowerTerm, ZhConverter? zhConverter) =>
    zhConverter == null || lowerTerm.isEmpty
    ? lowerTerm
    : zhConverter.convert(lowerTerm);

String _normalizeCreatorText(String text, ZhConverter? zhConverter) =>
    _normalizeLowerTerm(text.toLowerCase(), zhConverter);

/// Names are explicitly confirmed by the user, never inferred from an uploader.
class WatchedArtist {
  final String name;
  final List<String> aliases;
  final List<String> _terms;
  final List<String> _lowerTerms;

  factory WatchedArtist({
    required String name,
    List<String> aliases = const [],
  }) {
    name = name.trim();
    if (name.isEmpty || name.length > _maxName || aliases.length > 12) {
      throw const FormatException('名称限 1–100 字，别名最多 12 个');
    }
    final unique = <String>{name.toLowerCase()};
    final clean = <String>[];
    for (final alias in aliases) {
      final value = alias.trim();
      if (value.isEmpty) continue;
      if (value.length > _maxName) throw const FormatException('别名最多 100 字');
      if (unique.add(value.toLowerCase())) clean.add(value);
    }
    return WatchedArtist._(name, List.unmodifiable(clean));
  }

  WatchedArtist._(this.name, this.aliases)
    : _terms = List.unmodifiable([name, ...aliases]),
      _lowerTerms = List.unmodifiable(
        [name, ...aliases].map((e) => e.toLowerCase()),
      );
  List<String> get terms => _terms;
  Map<String, Object?> toJson() => {'name': name, 'aliases': aliases};
}

class _TitlePart {
  final String text;
  final bool bracket;
  final int start;
  final int end;
  const _TitlePart(this.text, this.bracket, this.start, this.end);
}

// Fixed delimiters only. User text is never evaluated as a regular expression.
Iterable<_TitlePart> _titleParts(String title) sync* {
  var start = 0;
  var index = 0;
  while (index < title.length) {
    final open = title[index];
    final close = open == '[' ? ']' : (open == '【' ? '】' : null);
    if (close == null) {
      index++;
      continue;
    }
    final end = title.indexOf(close, index + 1);
    if (end < 0) break;
    if (start < index) {
      yield _TitlePart(title.substring(start, index), false, start, index);
    }
    yield _TitlePart(title.substring(index + 1, end), true, index + 1, end);
    start = end + 1;
    index = start;
  }
  if (start < title.length) {
    yield _TitlePart(title.substring(start), false, start, title.length);
  }
}

enum CreatorCandidateKind {
  bracketPrefix('方括号前项'),
  parenAliasCandidate('圆括号别名候选'),
  explicitAuthor('显式作者标记'),
  bareBracket('方括号候选');

  final String label;
  const CreatorCandidateKind(this.label);
}

/// Unverified candidate extracted from a title. Never auto-confirmed or saved.
class CreatorTitleCandidate {
  final String value;
  final CreatorCandidateKind kind;
  final int start;
  final int end;
  final int groupIndex;
  final String sourceText;

  const CreatorTitleCandidate({
    required this.value,
    required this.kind,
    required this.start,
    required this.end,
    required this.groupIndex,
    required this.sourceText,
  });

  String get label => kind.label;
}

({
  String prefix,
  int prefixStart,
  int prefixEnd,
  String inner,
  int innerStart,
  int innerEnd,
})?
_splitParenthesizedPair(String raw, int baseOffset) {
  final leading = raw.length - raw.trimLeft().length;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final trimmedBase = baseOffset + leading;
  final openHalf = trimmed.indexOf('(');
  final openFull = trimmed.indexOf('（');
  final open = (openHalf >= 0 && openFull >= 0)
      ? (openHalf < openFull ? openHalf : openFull)
      : (openHalf >= 0 ? openHalf : openFull);
  if (open <= 0) return null;
  final closeChar = trimmed[open] == '(' ? ')' : '）';
  if (!trimmed.endsWith(closeChar)) return null;
  if (trimmed.indexOf('(', open + 1) >= 0 ||
      trimmed.indexOf('（', open + 1) >= 0) {
    return null;
  }
  final close = trimmed.indexOf(closeChar, open + 1);
  if (close != trimmed.length - 1) return null;

  final prefixRaw = trimmed.substring(0, open);
  final prefixLead = prefixRaw.length - prefixRaw.trimLeft().length;
  final prefix = prefixRaw.trim();
  final innerRaw = trimmed.substring(open + 1, close);
  final innerLead = innerRaw.length - innerRaw.trimLeft().length;
  final inner = innerRaw.trim();
  if (prefix.isEmpty ||
      prefix.length > _maxName ||
      inner.isEmpty ||
      inner.length > _maxName) {
    return null;
  }
  return (
    prefix: prefix,
    prefixStart: trimmedBase + prefixLead,
    prefixEnd: trimmedBase + prefixLead + prefix.length,
    inner: inner,
    innerStart: trimmedBase + open + 1 + innerLead,
    innerEnd: trimmedBase + open + 1 + innerLead + inner.length,
  );
}

({String value, int start, int end})? _explicitAuthorSpan(
  String raw,
  int baseOffset,
) {
  final leading = raw.length - raw.trimLeft().length;
  final text = raw.trim();
  final lower = text.toLowerCase();
  const prefixes = ['author:', 'author：', 'artist:', 'artist：', '作者:', '作者：'];
  for (final prefix in prefixes) {
    if (!lower.startsWith(prefix)) continue;
    final after = text.substring(prefix.length);
    final innerLead = after.length - after.trimLeft().length;
    final artist = after.trim();
    if (artist.isEmpty || artist.length > _maxName) return null;
    final start = baseOffset + leading + prefix.length + innerLead;
    return (value: artist, start: start, end: start + artist.length);
  }
  return null;
}

String? _parenthesizedArtist(String marker) {
  final text = marker.replaceAll('（', '(').replaceAll('）', ')').trim();
  final open = text.indexOf('(');
  if (open <= 0 ||
      !text.endsWith(')') ||
      text.indexOf('(', open + 1) >= 0 ||
      text.indexOf(')') != text.length - 1) {
    return null;
  }
  final artist = text.substring(open + 1, text.length - 1).trim();
  return artist.isEmpty || artist.length > _maxName ? null : artist;
}

String? _explicitAuthor(String marker) {
  final text = marker.trim();
  final lower = text.toLowerCase();
  const prefixes = ['author:', 'author：', 'artist:', 'artist：', '作者:', '作者：'];
  for (final prefix in prefixes) {
    if (!lower.startsWith(prefix)) continue;
    final artist = text.substring(prefix.length).trim();
    return artist.isEmpty || artist.length > _maxName ? null : artist;
  }
  return null;
}

bool _otherRole(String marker) {
  final value = marker.toLowerCase();
  return const [
    'uploader',
    'uploaded',
    '上传',
    '上傳',
    '搬运',
    '搬運',
    '翻译',
    '翻譯',
    '汉化',
    '漢化',
    '翻訳',
    'translator',
    'translated',
    'uploader:',
    'uploader：',
    'uploaded by',
    '上传者',
    '上傳者',
    '上传:',
    '上传：',
    '上傳:',
    '上傳：',
    'circle:',
    'circle：',
    'translator:',
    'translator：',
  ].any(value.contains);
}

/// Suggest only the artist portion, not the circle. Never saves automatically.
String? suggestArtistFromTitle(String title) {
  if (title.length > _maxTitle) return null;
  for (final part in _titleParts(title)) {
    if (_otherRole(part.text)) continue;
    final artist = part.bracket
        ? (_parenthesizedArtist(part.text) ?? _explicitAuthor(part.text))
        : _explicitAuthor(part.text);
    if (artist != null) return artist;
  }
  return null;
}

/// Extract structured title candidates with exact source offsets for user review.
/// For `[xxx(yyy)]` (and fullwidth equivalents), keeps both `xxx` and `yyy`
/// labeled as `方括号前项` and `圆括号别名候选` without auto-confirming either.
/// Bare brackets are returned as `方括号候选` for review; excluded role markers
/// (uploader, translator, etc.) are skipped. Multi-alias strings are kept intact.
List<CreatorTitleCandidate> parseCreatorTitleCandidates(String title) {
  if (title.length > _maxTitle) return const [];
  final result = <CreatorTitleCandidate>[];
  var groupIndex = 0;
  for (final part in _titleParts(title)) {
    if (_otherRole(part.text)) continue;
    final explicit = _explicitAuthorSpan(part.text, part.start);
    if (explicit != null) {
      result.add(
        CreatorTitleCandidate(
          value: explicit.value,
          kind: CreatorCandidateKind.explicitAuthor,
          start: explicit.start,
          end: explicit.end,
          groupIndex: groupIndex++,
          sourceText: part.text,
        ),
      );
      continue;
    }
    if (!part.bracket) continue;
    final pair = _splitParenthesizedPair(part.text, part.start);
    if (pair != null) {
      final group = groupIndex++;
      result.add(
        CreatorTitleCandidate(
          value: pair.prefix,
          kind: CreatorCandidateKind.bracketPrefix,
          start: pair.prefixStart,
          end: pair.prefixEnd,
          groupIndex: group,
          sourceText: part.text,
        ),
      );
      result.add(
        CreatorTitleCandidate(
          value: pair.inner,
          kind: CreatorCandidateKind.parenAliasCandidate,
          start: pair.innerStart,
          end: pair.innerEnd,
          groupIndex: group,
          sourceText: part.text,
        ),
      );
      continue;
    }
    final leading = part.text.length - part.text.trimLeft().length;
    final bare = part.text.trim();
    if (bare.isEmpty || bare.length > _maxName) continue;
    final start = part.start + leading;
    result.add(
      CreatorTitleCandidate(
        value: bare,
        kind: CreatorCandidateKind.bareBracket,
        start: start,
        end: start + bare.length,
        groupIndex: groupIndex++,
        sourceText: part.text,
      ),
    );
  }
  return List.unmodifiable(result);
}

CreatorArtistMatch? _matchStructuredBracketCandidate(
  String title,
  WatchedArtist artist, {
  ZhConverter? zhConverter,
}) {
  final candidates = parseCreatorTitleCandidates(title);
  if (candidates.isEmpty) return null;
  final terms = artist.terms;
  for (final candidate in candidates) {
    if (candidate.kind != CreatorCandidateKind.bracketPrefix &&
        candidate.kind != CreatorCandidateKind.parenAliasCandidate &&
        candidate.kind != CreatorCandidateKind.bareBracket) {
      continue;
    }
    final normalizedValue = _normalizeCreatorText(candidate.value, zhConverter);
    for (var i = 0; i < terms.length; i++) {
      final normalizedTerm = _normalizeLowerTerm(
        artist._lowerTerms[i],
        zhConverter,
      );
      if (normalizedValue == normalizedTerm) {
        return CreatorArtistMatch(terms[i], CreatorTitleEvidence.titleOnly);
      }
    }
  }
  return null;
}

bool _boundary(String text, int at) =>
    at < 0 ||
    at >= text.length ||
    ' \t\r\n[](){}【】（）「」『』《》〈〉.,，。:：;；!！?？/\\|+＝=~～·・—–-"“”‘’'.contains(
      text[at],
    );

bool _literalMatch(String lowerText, String lowerTerm) {
  if (lowerTerm.isEmpty) return false;
  var from = 0;
  while (from < lowerText.length) {
    final at = lowerText.indexOf(lowerTerm, from);
    if (at < 0) return false;
    if (_boundary(lowerText, at - 1) &&
        _boundary(lowerText, at + lowerTerm.length)) {
      return true;
    }
    from = at + 1;
  }
  return false;
}

enum CreatorTitleEvidence { artistMarker, titleOnly }

class CreatorArtistMatch {
  final String alias;
  final CreatorTitleEvidence evidence;
  const CreatorArtistMatch(this.alias, this.evidence);
}

/// Title evidence only; never uses tags, uploader identity, or series metadata.
/// `[Circle (Artist)]` matches Artist, NOT Circle. Unstructured text is weaker
/// evidence. Both kinds remain unverified candidates, not confirmed attribution.
CreatorArtistMatch? matchCreatorTitle(
  String title,
  WatchedArtist artist, {
  ZhConverter? zhConverter,
}) {
  if (title.length > _maxTitle) return null;
  CreatorArtistMatch? weak;
  final terms = artist.terms;
  for (final part in _titleParts(title)) {
    if (_otherRole(part.text)) continue;
    final marked = part.bracket
        ? (_parenthesizedArtist(part.text) ?? _explicitAuthor(part.text))
        : _explicitAuthor(part.text);
    // Bracket-only labels have no reliable creator role; avoid guessing at a
    // circle, translator, uploader or arbitrary category tag.
    if (part.bracket && marked == null) continue;
    final normalizedMarked = marked != null
        ? _normalizeCreatorText(marked, zhConverter)
        : null;
    final normalizedPart = marked == null
        ? _normalizeCreatorText(part.text, zhConverter)
        : '';
    for (var i = 0; i < terms.length; i++) {
      final term = terms[i];
      final normalizedTerm = _normalizeLowerTerm(
        artist._lowerTerms[i],
        zhConverter,
      );
      if (normalizedMarked != null) {
        if (normalizedMarked == normalizedTerm) {
          return CreatorArtistMatch(term, CreatorTitleEvidence.artistMarker);
        }
      } else if (_literalMatch(normalizedPart, normalizedTerm)) {
        weak ??= CreatorArtistMatch(term, CreatorTitleEvidence.titleOnly);
      }
    }
  }
  return weak;
}

/// Matches [title] against [artist] using [matchCreatorTitle], falling back to
/// structured and bare bracket candidates (`bracketPrefix`,
/// `parenAliasCandidate`, `bareBracket`) so Creator Watch, Discover, and Wide
/// Discovery match the same watched artists consistently.
CreatorArtistMatch? matchWatchedCreatorTitle(
  String title,
  WatchedArtist artist, {
  ZhConverter? zhConverter,
}) =>
    matchCreatorTitle(title, artist, zhConverter: zhConverter) ??
    _matchStructuredBracketCandidate(title, artist, zhConverter: zhConverter);

class _ParsedCreatorTitle {
  static final _ParsedCreatorTitle empty = _ParsedCreatorTitle._(
    rawMarkers: const <String>[],
    rawUnstructuredParts: const <String>[],
    rawBracketCandidates: const <String>[],
    zhConverter: null,
  );

  final List<String> _rawMarkers;
  final List<String> _rawUnstructuredParts;
  final List<String> _rawBracketCandidates;
  final ZhConverter? _zhConverter;

  List<String>? _normalizedMarkers;
  List<String>? _normalizedUnstructuredParts;
  List<String>? _normalizedBracketCandidates;
  Map<String, String>? _normalizedCache;

  _ParsedCreatorTitle._({
    required List<String> rawMarkers,
    required List<String> rawUnstructuredParts,
    required List<String> rawBracketCandidates,
    required ZhConverter? zhConverter,
  }) : _rawMarkers = rawMarkers,
       _rawUnstructuredParts = rawUnstructuredParts,
       _rawBracketCandidates = rawBracketCandidates,
       _zhConverter = zhConverter;

  String _normalizeOnce(String text) {
    final lower = text.toLowerCase();
    final converter = _zhConverter;
    if (converter == null || lower.isEmpty) {
      return lower;
    }
    final cache = _normalizedCache ??= <String, String>{};
    return cache.putIfAbsent(lower, () => converter.convert(lower));
  }

  factory _ParsedCreatorTitle.parse(String title, ZhConverter? zhConverter) {
    if (title.isEmpty || title.length > _maxTitle) {
      return empty;
    }
    final rawMarkers = <String>[];
    final rawUnstructuredParts = <String>[];
    final rawBracketCandidates = <String>[];
    for (final part in _titleParts(title)) {
      if (_otherRole(part.text)) continue;
      final explicit = _explicitAuthor(part.text);
      final marked = part.bracket
          ? (_parenthesizedArtist(part.text) ?? explicit)
          : explicit;
      if (marked != null) {
        rawMarkers.add(marked);
      } else if (!part.bracket) {
        rawUnstructuredParts.add(part.text);
      }
      if (explicit != null || !part.bracket) {
        continue;
      }
      final pair = _splitParenthesizedPair(part.text, part.start);
      if (pair != null) {
        rawBracketCandidates.add(pair.prefix);
        rawBracketCandidates.add(pair.inner);
        continue;
      }
      final bare = part.text.trim();
      if (bare.isNotEmpty && bare.length <= _maxName) {
        rawBracketCandidates.add(bare);
      }
    }
    if (rawMarkers.isEmpty &&
        rawUnstructuredParts.isEmpty &&
        rawBracketCandidates.isEmpty) {
      return empty;
    }
    return _ParsedCreatorTitle._(
      rawMarkers: rawMarkers,
      rawUnstructuredParts: rawUnstructuredParts,
      rawBracketCandidates: rawBracketCandidates,
      zhConverter: zhConverter,
    );
  }

  bool get isEmpty =>
      _rawMarkers.isEmpty &&
      _rawUnstructuredParts.isEmpty &&
      _rawBracketCandidates.isEmpty;

  List<String> get normalizedMarkers =>
      _normalizedMarkers ??= _rawMarkers.isEmpty
      ? const <String>[]
      : <String>[for (final marker in _rawMarkers) _normalizeOnce(marker)];

  List<String> get normalizedUnstructuredParts =>
      _normalizedUnstructuredParts ??= _rawUnstructuredParts.isEmpty
      ? const <String>[]
      : <String>[
          for (final part in _rawUnstructuredParts) _normalizeOnce(part),
        ];

  List<String> get normalizedBracketCandidates =>
      _normalizedBracketCandidates ??= _rawBracketCandidates.isEmpty
      ? const <String>[]
      : <String>[
          for (final candidate in _rawBracketCandidates)
            _normalizeOnce(candidate),
        ];
}

class _PreparedWatchedArtist {
  final WatchedArtist artist;
  final String trimmedName;
  final String lowerName;
  final Map<String, String> exactTermMap;
  final List<({String folded, String original})> foldedTerms;

  const _PreparedWatchedArtist._({
    required this.artist,
    required this.trimmedName,
    required this.lowerName,
    required this.exactTermMap,
    required this.foldedTerms,
  });

  factory _PreparedWatchedArtist.prepare(
    WatchedArtist artist,
    ZhConverter? zhConverter,
  ) {
    final exactTermMap = <String, String>{};
    final foldedTerms = <({String folded, String original})>[];
    final terms = artist.terms;
    for (var i = 0; i < terms.length; i++) {
      final normalizedTerm = _normalizeLowerTerm(
        artist._lowerTerms[i],
        zhConverter,
      );
      if (!exactTermMap.containsKey(normalizedTerm)) {
        exactTermMap[normalizedTerm] = terms[i];
        foldedTerms.add((folded: normalizedTerm, original: terms[i]));
      }
    }
    final trimmedName = artist.name.trim();
    return _PreparedWatchedArtist._(
      artist: artist,
      trimmedName: trimmedName,
      lowerName: trimmedName.toLowerCase(),
      exactTermMap: exactTermMap,
      foldedTerms: foldedTerms,
    );
  }

  CreatorArtistMatch? matchParsed(_ParsedCreatorTitle parsed) {
    for (final marker in parsed.normalizedMarkers) {
      final alias = exactTermMap[marker];
      if (alias != null) {
        return CreatorArtistMatch(alias, CreatorTitleEvidence.artistMarker);
      }
    }
    for (final part in parsed.normalizedUnstructuredParts) {
      for (final term in foldedTerms) {
        if (_literalMatch(part, term.folded)) {
          return CreatorArtistMatch(
            term.original,
            CreatorTitleEvidence.titleOnly,
          );
        }
      }
    }
    for (final candidate in parsed.normalizedBracketCandidates) {
      final alias = exactTermMap[candidate];
      if (alias != null) {
        return CreatorArtistMatch(alias, CreatorTitleEvidence.titleOnly);
      }
    }
    return null;
  }
}

/// Pre-folded matcher for a `(watchedArtists, zhConverter)` batch that parses
/// each comic title once and folds each watched artist term once.
class PreparedCreatorWatchMatcher {
  final ZhConverter? _zhConverter;
  final List<_PreparedWatchedArtist> _artists;

  PreparedCreatorWatchMatcher(
    List<WatchedArtist> watchedArtists, {
    ZhConverter? zhConverter,
  }) : _zhConverter = zhConverter,
       _artists = watchedArtists.isEmpty
           ? const <_PreparedWatchedArtist>[]
           : List<_PreparedWatchedArtist>.unmodifiable(<_PreparedWatchedArtist>[
               for (final artist in watchedArtists)
                 _PreparedWatchedArtist.prepare(artist, zhConverter),
             ]);

  bool get isEmpty => _artists.isEmpty;

  /// Matches [title] against the prepared artists in order, returning the first
  /// artist match or `null` when none match.
  ({WatchedArtist artist, CreatorArtistMatch match})? matchFirst(String title) {
    if (title.isEmpty || _artists.isEmpty) {
      return null;
    }
    final parsed = _ParsedCreatorTitle.parse(title, _zhConverter);
    if (parsed.isEmpty) {
      return null;
    }
    for (final artist in _artists) {
      final match = artist.matchParsed(parsed);
      if (match != null) {
        return (artist: artist.artist, match: match);
      }
    }
    return null;
  }

  /// Computes the bounded watched-creator boost (`+0.35` artist marker /
  /// `+0.20` title or bracket candidate) and deduplicated matched creator names
  /// for [title].
  ({double boost, List<String> matchedCreators}) scoreBoost(String title) {
    if (title.isEmpty || _artists.isEmpty) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    final parsed = _ParsedCreatorTitle.parse(title, _zhConverter);
    if (parsed.isEmpty) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    var best = 0.0;
    final markerMatched = <String>[];
    final titleMatched = <String>[];
    final seen = <String>{};
    for (final artist in _artists) {
      final match = artist.matchParsed(parsed);
      if (match == null) {
        continue;
      }
      final isMarker = match.evidence == CreatorTitleEvidence.artistMarker;
      final boost = isMarker ? creatorWatchMarkerBoost : creatorWatchTitleBoost;
      if (boost > best) {
        best = boost;
      }
      if (artist.trimmedName.isNotEmpty && seen.add(artist.lowerName)) {
        if (isMarker) {
          markerMatched.add(artist.trimmedName);
        } else {
          titleMatched.add(artist.trimmedName);
        }
      }
    }
    if (best <= 0.0) {
      return (boost: 0.0, matchedCreators: const <String>[]);
    }
    return (
      boost: best,
      matchedCreators: List<String>.unmodifiable(<String>[
        ...markerMatched,
        ...titleMatched,
      ]),
    );
  }
}

/// Computes the bounded watched-creator boost (`+0.35` artist marker / `+0.20`
/// title or bracket candidate) and deduplicated matched creator names for
/// [title] against [watchedArtists].
({double boost, List<String> matchedCreators}) scoreWatchedCreatorBoost(
  String title,
  List<WatchedArtist> watchedArtists, {
  ZhConverter? zhConverter,
}) {
  if (title.isEmpty || watchedArtists.isEmpty) {
    return (boost: 0.0, matchedCreators: const <String>[]);
  }
  return PreparedCreatorWatchMatcher(
    watchedArtists,
    zhConverter: zhConverter,
  ).scoreBoost(title);
}

class CreatorWatchHit {
  final int id;
  final String title;
  final String artist;
  final String matchedAlias;
  final CreatorTitleEvidence evidence;
  final bool seen;
  const CreatorWatchHit({
    required this.id,
    required this.title,
    required this.artist,
    required this.matchedAlias,
    required this.evidence,
    this.seen = false,
  });

  CreatorWatchHit asSeen() => CreatorWatchHit(
    id: id,
    title: title,
    artist: artist,
    matchedAlias: matchedAlias,
    evidence: evidence,
    seen: true,
  );
  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'alias': matchedAlias,
    'evidence': evidence.name,
    'seen': seen,
  };
}

class CreatorWatchState {
  final List<WatchedArtist> authors;
  final List<CreatorWatchHit> hits;
  CreatorWatchState({
    List<WatchedArtist> authors = const [],
    List<CreatorWatchHit> hits = const [],
  }) : authors = List.unmodifiable(authors.take(creatorWatchMaxAuthors)),
       hits = List.unmodifiable(hits.take(creatorWatchMaxHits));

  CreatorWatchState withAuthor(WatchedArtist author) {
    final index = authors.indexWhere(
      (a) => a.name.toLowerCase() == author.name.toLowerCase(),
    );
    if (index < 0 && authors.length >= creatorWatchMaxAuthors) {
      throw const FormatException('最多关注 40 位画师，请先删除不需要的关注');
    }
    final next = [...authors];
    if (index < 0) {
      next.add(author);
    } else {
      if (listEquals(authors[index].aliases, author.aliases)) return this;
      next[index] = WatchedArtist(
        name: authors[index].name,
        aliases: author.aliases,
      );
    }
    return CreatorWatchState(authors: next, hits: hits);
  }

  CreatorWatchState withoutAuthor(String name) {
    if (!authors.any((a) => a.name == name)) return this;
    return CreatorWatchState(
      authors: authors.where((a) => a.name != name).toList(),
      hits: hits.where((h) => h.artist != name).toList(),
    );
  }

  CreatorWatchState markSeen(int id) {
    if (!hits.any((h) => h.id == id && !h.seen)) return this;
    return CreatorWatchState(
      authors: authors,
      hits: hits.map((h) => h.id == id ? h.asSeen() : h).toList(),
    );
  }

  /// Called on fetch completion, never in build/scroll. One row per positive ID.
  /// Scan at most 200 cards; retain bounded evidence across application releases.
  CreatorWatchState observe(
    Iterable<ComicSimple> comics, {
    ZhConverter? zhConverter,
  }) {
    if (authors.isEmpty) return this;
    final next = [...hits];
    final known = next.map((e) => e.id).toSet();
    PreparedCreatorWatchMatcher? preparedMatcher;
    var changed = false;
    for (final comic in comics.take(200)) {
      if (comic.id <= 0 || known.contains(comic.id)) continue;
      preparedMatcher ??= PreparedCreatorWatchMatcher(
        authors,
        zhConverter: zhConverter,
      );
      final hit = preparedMatcher.matchFirst(comic.title);
      if (hit == null) continue;
      next.insert(
        0,
        CreatorWatchHit(
          id: comic.id,
          title: comic.title,
          artist: hit.artist.name,
          matchedAlias: hit.match.alias,
          evidence: hit.match.evidence,
        ),
      );
      known.add(comic.id);
      changed = true;
    }
    return changed ? CreatorWatchState(authors: authors, hits: next) : this;
  }
}

/// Derives the per-account `properties` KV key for [CreatorWatchRepository].
String creatorWatchStorageKeyForScope(String? verifiedAccountScope) {
  final scopeId = recommendAccountScopeId(verifiedAccountScope);
  if (scopeId == recommendGuestAccountScope) {
    return CreatorWatchRepository.storageKey;
  }
  return '${CreatorWatchRepository.storageKey}_$scopeId';
}

/// Existing local properties KV, no server writes or network. Unknown/corrupt
/// schemas fail visibly, rather than silently overwriting existing user data.
class CreatorWatchRepository {
  static const storageKey = 'lab_creator_watch_v1';
  final Future<String> Function(String) _read;
  final Future<void> Function(String, String) _write;
  final String? Function() _scopeProvider;
  CreatorWatchRepository({
    Future<String> Function(String)? read,
    Future<void> Function(String, String)? write,
    String? Function()? scopeProvider,
  }) : _read = read ?? ((key) => methods.loadProperty(k: key)),
       _write =
           write ?? ((key, value) => methods.saveProperty(k: key, v: value)),
       _scopeProvider = scopeProvider ?? account.activeAccountScope;

  String get currentStorageKey =>
      creatorWatchStorageKeyForScope(_scopeProvider());

  Future<CreatorWatchState> load() async {
    final raw = await _read(currentStorageKey);
    if (raw.trim().isEmpty) return CreatorWatchState();
    if (raw.length > 512000) throw const FormatException('关注数据过大');
    final decoded = jsonDecode(raw);
    if (decoded is! Map ||
        decoded['v'] != 1 ||
        decoded['authors'] is! List ||
        decoded['hits'] is! List) {
      throw const FormatException('无法识别关注数据');
    }
    final authors = <WatchedArtist>[];
    final names = <String>{};
    for (final item in (decoded['authors'] as List).take(
      creatorWatchMaxAuthors,
    )) {
      if (item is! Map || item['name'] is! String || item['aliases'] is! List) {
        throw const FormatException('画师记录损坏');
      }
      final artist = WatchedArtist(
        name: item['name'] as String,
        aliases: (item['aliases'] as List).cast<String>(),
      );
      if (names.add(artist.name.toLowerCase())) authors.add(artist);
    }
    final hits = <CreatorWatchHit>[];
    final ids = <int>{};
    for (final item in (decoded['hits'] as List).take(creatorWatchMaxHits)) {
      if (item is! Map ||
          item['id'] is! int ||
          (item['id'] as int) <= 0 ||
          item['title'] is! String ||
          (item['title'] as String).length > _maxTitle ||
          item['artist'] is! String ||
          item['alias'] is! String ||
          item['seen'] is! bool ||
          !CreatorTitleEvidence.values.any((e) => e.name == item['evidence'])) {
        throw const FormatException('候选记录损坏');
      }
      if (!names.contains((item['artist'] as String).toLowerCase()) ||
          !ids.add(item['id'] as int))
        continue;
      hits.add(
        CreatorWatchHit(
          id: item['id'] as int,
          title: item['title'] as String,
          artist: item['artist'] as String,
          matchedAlias: item['alias'] as String,
          evidence: CreatorTitleEvidence.values.firstWhere(
            (e) => e.name == item['evidence'],
          ),
          seen: item['seen'] == true,
        ),
      );
    }
    return CreatorWatchState(authors: authors, hits: hits);
  }

  Future<void> save(CreatorWatchState state) => _write(
    currentStorageKey,
    jsonEncode({
      'v': 1,
      'authors': state.authors.map((e) => e.toJson()).toList(),
      'hits': state.hits.map((e) => e.toJson()).toList(),
    }),
  );
}

class _ObservationRequest {
  final List<ComicSimple> page;
  final Completer<void> completion = Completer<void>();

  _ObservationRequest(this.page);

  void complete() {
    if (!completion.isCompleted) completion.complete();
  }
}

/// Lazily loaded and serialized: observation, edits and explicit entry cannot
/// race and overwrite each other. A failed write leaves the last good state.
class CreatorWatchController extends ChangeNotifier {
  static const _maxObservedIds = 1000;
  final CreatorWatchRepository repository;
  final ZhConverter? Function()? _zhConverterProvider;
  CreatorWatchState? _state;
  String? _loadedStorageKey;
  CreatorWatchState? get state =>
      _loadedStorageKey == repository.currentStorageKey ? _state : null;
  final SerialAsyncQueue _queue = SerialAsyncQueue();
  final Set<int> _observedIds = <int>{};
  final List<_ObservationRequest> _observationQueue = <_ObservationRequest>[];
  final Map<int, _ObservationRequest> _queuedObservations =
      <int, _ObservationRequest>{};
  bool _observationWorkerRunning = false;
  Object? _loadFailure;
  StackTrace? _loadFailureStack;
  int _cacheEpoch = 0;
  bool _disposed = false;

  CreatorWatchController({
    CreatorWatchRepository? repository,
    ZhConverter? Function()? zhConverterProvider,
  }) : repository = repository ?? CreatorWatchRepository(),
       _zhConverterProvider = zhConverterProvider;

  void _clearPendingObservations() {
    if (_observationQueue.isNotEmpty) {
      final pending = List<_ObservationRequest>.of(_observationQueue);
      _observationQueue.clear();
      for (final request in pending) {
        request.complete();
      }
    }
    if (_queuedObservations.isNotEmpty) {
      final queued = _queuedObservations.values.toSet();
      _queuedObservations.clear();
      for (final request in queued) {
        request.complete();
      }
    }
  }

  void _resetMemoryState({String? nextStorageKey}) {
    _cacheEpoch++;
    _loadedStorageKey = nextStorageKey;
    _state = null;
    _loadFailure = null;
    _loadFailureStack = null;
    _observedIds.clear();
    _clearPendingObservations();
  }

  /// Resets in-memory state on account switch or logout without disk I/O so
  /// prior account watches, failures, and observed IDs never leak across
  /// scopes.
  Future<void> handleAccountSessionChanged() async {
    _resetMemoryState();
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<CreatorWatchState> _read({bool forceRetry = false}) async {
    final storageKey = repository.currentStorageKey;
    if (_loadedStorageKey != null && _loadedStorageKey != storageKey) {
      _resetMemoryState(nextStorageKey: storageKey);
    } else if (_loadedStorageKey == null) {
      _loadedStorageKey = storageKey;
    }
    if (forceRetry && _loadFailure != null) {
      _loadFailure = null;
      _loadFailureStack = null;
    }
    final state = _state;
    if (state != null) return state;
    final failure = _loadFailure;
    if (failure != null) {
      Error.throwWithStackTrace(
        failure,
        _loadFailureStack ?? StackTrace.current,
      );
    }
    final epoch = _cacheEpoch;
    try {
      final loaded = await repository.load();
      if (repository.currentStorageKey != storageKey || _cacheEpoch != epoch) {
        return loaded;
      }
      _loadedStorageKey = storageKey;
      return _state = loaded;
    } catch (error, stack) {
      if (repository.currentStorageKey == storageKey && _cacheEpoch == epoch) {
        _loadedStorageKey = storageKey;
        _loadFailure = error;
        _loadFailureStack = stack;
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Explicit feature entry loads once per controller; failures stay cached so
  /// repeated page completions cannot create a retry storm unless [forceRetry]
  /// is requested by an explicit user action.
  Future<CreatorWatchState> load({bool forceRetry = false}) =>
      _queue.run(() => _read(forceRetry: forceRetry));

  /// Invalidates in-memory state after external storage writes (such as local
  /// backup restore or cloud sync) and reloads the active scope from storage.
  Future<CreatorWatchState> reloadAfterExternalStorageWrite() =>
      _queue.run(() async {
        _resetMemoryState();
        final loaded = await _read(forceRetry: true);
        if (!_disposed) {
          notifyListeners();
        }
        return loaded;
      });

  /// Resets cached state if the active account scope changed and reloads the
  /// active scope's watched creators.
  Future<CreatorWatchState> reloadForScopeChange() => _queue.run(() async {
    final storageKey = repository.currentStorageKey;
    if (_loadedStorageKey != storageKey) {
      _resetMemoryState(nextStorageKey: storageKey);
    }
    final loaded = await _read();
    if (!_disposed) {
      notifyListeners();
    }
    return loaded;
  });

  Future<void> _update(
    CreatorWatchState Function(CreatorWatchState) change, {
    bool resetObservation = false,
  }) => _queue.run(() async {
    final before = await _read();
    final next = change(before);
    if (identical(before, next)) return;
    await repository.save(next);
    _state = next;
    if (resetObservation) _observedIds.clear();
    notifyListeners();
  });

  Future<void> saveArtist(WatchedArtist artist) =>
      _update((s) => s.withAuthor(artist), resetObservation: true);

  Future<void> deleteArtist(String name) =>
      _update((s) => s.withoutAuthor(name));

  /// Only call after the user explicitly opens a candidate, never on rendering.
  Future<void> enterHit(int id) => _update((s) => s.markSeen(id));

  /// Observation is best effort and deliberately does not load storage. The
  /// returned future completes when this page has been admitted and scanned;
  /// persistence may still be pending. Feed callers can remain unawaited.
  Future<void> observeLoaded(Iterable<ComicSimple> comics) {
    if (_disposed) {
      return Future<void>.value();
    }
    final storageKey = repository.currentStorageKey;
    if (_loadedStorageKey != null && _loadedStorageKey != storageKey) {
      _resetMemoryState();
    }
    final state = _state;
    if (_loadFailure != null || state?.authors.isEmpty == true) {
      return Future<void>.value();
    }
    final page = comics
        .take(200)
        .where((comic) => comic.id > 0)
        .toList(growable: false);
    if (page.isEmpty) return Future<void>.value();

    final unique = <int>{};
    final candidates = page
        .where(
          (comic) =>
              unique.add(comic.id) &&
              !_observedIds.contains(comic.id) &&
              !_queuedObservations.containsKey(comic.id),
        )
        .toList(growable: false);
    if (candidates.isEmpty) {
      for (final comic in page) {
        final pending = _queuedObservations[comic.id];
        if (pending != null) return pending.completion.future;
      }
      return Future<void>.value();
    }
    final available = _maxObservedIds - _queuedObservations.length;
    if (available <= 0) return Future<void>.value();
    final request = _ObservationRequest(
      candidates.take(available).toList(growable: false),
    );
    if (request.page.isEmpty) return Future<void>.value();
    _observationQueue.add(request);
    for (final comic in request.page) {
      _queuedObservations[comic.id] = request;
    }
    _scheduleObservationDrain();
    return request.completion.future;
  }

  void _scheduleObservationDrain() {
    if (_observationWorkerRunning || _disposed) return;
    _observationWorkerRunning = true;
    unawaited(_drainObservationQueue());
  }

  Future<void> _drainObservationQueue() async {
    try {
      while (_observationQueue.isNotEmpty) {
        final request = _observationQueue.removeAt(0);
        await _processObservation(request);
      }
    } finally {
      _observationWorkerRunning = false;
      if (_observationQueue.isNotEmpty) _scheduleObservationDrain();
    }
  }

  Future<void> _processObservation(_ObservationRequest request) async {
    var successful = false;
    final processed = <int>[];
    try {
      await _queue.run(() async {
        try {
          if (_disposed) return;
          final storageKey = repository.currentStorageKey;
          final before = await _read();
          final epoch = _cacheEpoch;
          if (repository.currentStorageKey != storageKey) return;
          final fresh = request.page
              .where((comic) => !_observedIds.contains(comic.id))
              .toList(growable: false);
          if (fresh.isEmpty || before.authors.isEmpty) return;
          processed.addAll(fresh.map((comic) => comic.id));
          final next = before.observe(
            fresh,
            zhConverter:
                _zhConverterProvider?.call() ??
                _sharedCreatorWatchZhConverterProvider?.call(),
          );
          request.complete();
          if (!identical(before, next)) {
            await repository.save(next);
            if (repository.currentStorageKey != storageKey ||
                _cacheEpoch != epoch) {
              return;
            }
            _state = next;
            successful = true;
            if (!_disposed) notifyListeners();
          } else {
            successful = true;
          }
        } finally {
          request.complete();
          for (final id in request.page.map((comic) => comic.id)) {
            if (identical(_queuedObservations[id], request)) {
              _queuedObservations.remove(id);
            }
          }
          if (successful) {
            for (final id in processed) {
              _observedIds.add(id);
              if (_observedIds.length > _maxObservedIds) {
                _observedIds.remove(_observedIds.first);
              }
            }
          }
        }
      });
    } catch (_) {
      // Observation must never invalidate the successful page fetch. A load
      // failure is cached by _read, so repeated completions do not retry it.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

// Construction does not read disk. The first opt-in observation lazily loads
// one KV in the background; loaded-empty and failed states then fast-return.
final creatorWatchController = CreatorWatchController();

/// Non-blocking hook for already-loaded results, not build/scroll. Even legacy
/// callers that await it do not wait for observation or persistence.
Future<void> observeLoadedCreatorPage(
  Iterable<ComicSimple> comics, {
  CreatorWatchController? controller,
}) => (controller ?? creatorWatchController).observeLoaded(comics);
