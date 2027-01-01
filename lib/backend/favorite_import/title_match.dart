import 'package:wnacg/backend/jm_title_query.dart';

enum MatchConfidence { high, review, miss }

class MatchHit {
  const MatchHit({
    required this.id,
    required this.title,
    required this.exact,
    this.cover = '',
  });

  final int id;
  final String title;
  final bool exact;
  final String cover;
}

class TitleMatch {
  const TitleMatch({
    required this.confidence,
    required this.query,
    required this.hits,
    this.authorRetry,
  });

  final MatchConfidence confidence;
  final String query;
  final List<MatchHit> hits;

  /// Optional manual retry. Never used as an automatic search.
  final String? authorRetry;
}

final RegExp _eventToken = RegExp(
  r'^(?:c\d{1,3}|comic1\d{0,2})$',
  caseSensitive: false,
);

final RegExp _bilingualSeparator = RegExp(r'\s*[|｜]\s*');
final RegExp _cjkChar = RegExp(
  r'[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]',
);

const Set<String> _dropWords = <String>{
  '同人展',
  '同人志',
  '汉化',
  '汉化组',
  '汉化組',
};

/// Returns cleaned search query candidates for [title].
///
/// For bilingual E-Hentai titles separated by `|` or `｜`, each segment is
/// cleaned individually, deduplicated, filtered for very short noise, and
/// CJK-containing segments are prioritized first while preserving order.
List<String> favoriteSearchQueries(
  String title, {
  String? author,
  String Function(String text)? fold,
}) {
  if (!_bilingualSeparator.hasMatch(title)) {
    final single = _cleanSingleTitleQuery(title, author: author, fold: fold);
    return single.isEmpty ? const <String>[] : <String>[single];
  }
  final parts = title.split(_bilingualSeparator);
  final cjk = <String>[];
  final other = <String>[];
  final seen = <String>{};
  for (final part in parts) {
    final cleaned = _cleanSingleTitleQuery(part, author: author, fold: fold);
    if (cleaned.isEmpty) {
      continue;
    }
    if (parts.length > 1 && cleaned.runes.length < 2) {
      continue;
    }
    final key = cleaned.toLowerCase();
    if (!seen.add(key)) {
      continue;
    }
    if (_cjkChar.hasMatch(cleaned)) {
      cjk.add(cleaned);
    } else {
      other.add(cleaned);
    }
  }
  final ordered = <String>[...cjk, ...other];
  if (ordered.isNotEmpty) {
    return ordered;
  }
  final fallback = _cleanSingleTitleQuery(title, author: author, fold: fold);
  return fallback.isEmpty ? const <String>[] : <String>[fallback];
}

/// Search query aligned with WNACG's JM bridge: [jmTitleQuery] strips scanlator
/// and author parentheses, then leftover event tokens are dropped here.
String favoriteSearchQuery(
  String title, {
  String? author,
  String Function(String text)? fold,
}) {
  final candidates = favoriteSearchQueries(title, author: author, fold: fold);
  if (candidates.isEmpty) {
    return '';
  }
  return candidates.first;
}

String _cleanSingleTitleQuery(
  String title, {
  String? author,
  String Function(String text)? fold,
}) {
  final core = jmTitleQuery(title, author: author);
  final folded = _fold(core, fold);
  final words = folded
      .split(' ')
      .where((word) => word.isNotEmpty && !_dropToken(word))
      .toList(growable: false);
  if (words.isEmpty) {
    return folded.trim();
  }
  return words.join(' ');
}

/// Ranks one search page. High confidence requires exactly one folded-title
/// equality. Author text only fills [TitleMatch.authorRetry].
TitleMatch rankSearchHits({
  required String externalTitle,
  String? author,
  required List<({int id, String title})> hits,
  Map<int, String>? coversById,
  String Function(String text)? fold,
  String? queryOverride,
}) {
  final hasOverride = (queryOverride ?? '').trim().isNotEmpty;
  final candidates = hasOverride
      ? <String>[_fold(queryOverride!.trim(), fold)]
      : favoriteSearchQueries(externalTitle, author: author, fold: fold);
  final query = candidates.isEmpty ? '' : candidates.first;
  final matchKeys = <String>{
    for (final candidate in candidates)
      if (candidate.isNotEmpty) candidate.toLowerCase(),
  };
  final ranked = <MatchHit>[];
  var exactCount = 0;
  for (final hit in hits) {
    if (hit.id <= 0 || hit.title.trim().isEmpty) {
      continue;
    }
    final hitCandidates = favoriteSearchQueries(hit.title, fold: fold);
    final exact = hitCandidates.any(
      (cleaned) => matchKeys.contains(cleaned.toLowerCase()),
    );
    if (exact) {
      exactCount++;
    }
    final cover = (coversById?[hit.id] ?? '').trim();
    ranked.add(
      MatchHit(id: hit.id, title: hit.title, exact: exact, cover: cover),
    );
  }
  final confidence = _confidence(query, ranked, exactCount);
  return TitleMatch(
    confidence: confidence,
    query: query,
    hits: ranked,
    authorRetry: jmRelatedQuery(externalTitle, author),
  );
}

MatchConfidence _confidence(String query, List<MatchHit> ranked, int exactCount) {
  if (query.isEmpty || ranked.isEmpty) {
    return MatchConfidence.miss;
  }
  if (exactCount == 1) {
    return MatchConfidence.high;
  }
  if (exactCount > 1) {
    return MatchConfidence.review;
  }
  if (ranked.length > 5) {
    return MatchConfidence.miss;
  }
  final longEnough = query.runes.length >= 4;
  final contains = longEnough &&
      ranked.any((hit) {
        final cleaned = hit.title.toLowerCase();
        return cleaned.contains(query.toLowerCase());
      });
  if (contains || ranked.length <= 5) {
    return ranked.isEmpty ? MatchConfidence.miss : MatchConfidence.review;
  }
  return MatchConfidence.miss;
}

bool _dropToken(String word) {
  if (_eventToken.hasMatch(word)) {
    return true;
  }
  return _dropWords.contains(word.toLowerCase()) || _dropWords.contains(word);
}

String _fold(String text, String Function(String text)? fold) {
  final folded = fold == null ? text : fold(text);
  return folded.trim().replaceAll(RegExp(r'\s+'), ' ');
}
