import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';

final RegExp _whitespaceSplitPattern = RegExp(r'\s+');

/// Parsed search query separating positive remote keywords from local tag
/// exclusion tokens (`-tag` and `-"multi word"`).
class ParsedSearchQuery {
  final String positiveQuery;
  final List<String> excludedTags;

  const ParsedSearchQuery({
    required this.positiveQuery,
    required this.excludedTags,
  });

  bool get hasExclusions => excludedTags.isNotEmpty;

  bool get isEmpty => positiveQuery.isEmpty && excludedTags.isEmpty;

  bool get isPureExclusion => positiveQuery.isEmpty && excludedTags.isNotEmpty;

  String format() =>
      formatSearchQueryWithExclusions(positiveQuery, excludedTags);
}

/// Parses whitespace-separated `-tag` and `-"multi word"` exclusion tokens from
/// [raw] while keeping positive keywords intact for remote WNACG search.
ParsedSearchQuery parseSearchQuery(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const ParsedSearchQuery(positiveQuery: '', excludedTags: <String>[]);
  }

  final positiveTokens = <String>[];
  final excludedTags = <String>[];
  final seenExcluded = <String>{};

  void addExcluded(String candidate) {
    final cleaned = candidate.trim().replaceAll(_whitespaceSplitPattern, ' ');
    if (cleaned.isEmpty) return;
    final dedupKey = cleaned.toLowerCase();
    if (seenExcluded.add(dedupKey)) {
      excludedTags.add(cleaned);
    }
  }

  var i = 0;
  final len = trimmed.length;
  while (i < len) {
    while (i < len && _isWhitespace(trimmed.codeUnitAt(i))) {
      i++;
    }
    if (i >= len) break;

    if (trimmed.codeUnitAt(i) == 0x2D /* '-' */ ) {
      final next = i + 1;
      if (next < len &&
          (trimmed.codeUnitAt(next) == 0x22 /* '"' */ ||
              trimmed.codeUnitAt(next) == 0x27 /* "'" */ )) {
        final quote = trimmed.codeUnitAt(next);
        var end = next + 1;
        while (end < len && trimmed.codeUnitAt(end) != quote) {
          end++;
        }
        final inner = trimmed.substring(next + 1, end);
        addExcluded(inner);
        i = end < len ? end + 1 : len;
        continue;
      }

      var end = next;
      while (end < len && !_isWhitespace(trimmed.codeUnitAt(end))) {
        end++;
      }
      final token = trimmed.substring(next, end);
      if (token.isNotEmpty && !token.startsWith('-')) {
        addExcluded(token);
      } else if (token.isNotEmpty) {
        // Preserve tokens like `--foo` as positive literal text.
        positiveTokens.add(trimmed.substring(i, end));
      }
      i = end;
      continue;
    }

    var end = i;
    while (end < len && !_isWhitespace(trimmed.codeUnitAt(end))) {
      end++;
    }
    positiveTokens.add(trimmed.substring(i, end));
    i = end;
  }

  return ParsedSearchQuery(
    positiveQuery: positiveTokens.join(' ').trim(),
    excludedTags: List<String>.unmodifiable(excludedTags),
  );
}

bool _isWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D ||
    codeUnit == 0x3000;

/// Formats [positiveQuery] and [excludedTags] back into a canonical search
/// string that preserves inline `-tag` / `-"multi word"` syntax for history.
String formatSearchQueryWithExclusions(
  String positiveQuery,
  Iterable<String> excludedTags,
) {
  final parts = <String>[];
  final trimmedPositive = positiveQuery.trim();
  if (trimmedPositive.isNotEmpty) {
    parts.add(trimmedPositive);
  }
  final seen = <String>{};
  for (final rawTag in excludedTags) {
    final tag = rawTag.trim().replaceAll(_whitespaceSplitPattern, ' ');
    if (tag.isEmpty || !seen.add(tag.toLowerCase())) continue;
    if (tag.contains(' ')) {
      final escaped = tag.replaceAll('"', '');
      parts.add('-"$escaped"');
    } else {
      parts.add('-$tag');
    }
  }
  return parts.join(' ');
}

/// Deduplicates and normalizes a list of excluded tags while preserving order.
List<String> normalizeExcludedTags(Iterable<String> tags) {
  final result = <String>[];
  final seen = <String>{};
  for (final raw in tags) {
    var cleaned = raw.trim().replaceAll(_whitespaceSplitPattern, ' ');
    while (cleaned.startsWith('-')) {
      cleaned = cleaned.substring(1).trim();
    }
    if (cleaned.length >= 2 &&
        ((cleaned.startsWith('"') && cleaned.endsWith('"')) ||
            (cleaned.startsWith("'") && cleaned.endsWith("'")))) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }
    if (cleaned.isEmpty) continue;
    if (seen.add(cleaned.toLowerCase())) {
      result.add(cleaned);
    }
  }
  return List<String>.unmodifiable(result);
}

/// Pre-normalizes [excludedTags] once with [matcher] (or the current
/// [discoverMatcherProvider] matcher) for repeated matching across many comics.
List<String> prepareExcludedTagsForMatching(
  List<String> excludedTags, {
  DiscoverTextMatcher? matcher,
}) {
  if (excludedTags.isEmpty) return const <String>[];
  final effectiveMatcher = matcher ?? discoverMatcherProvider.current;
  final normalizedExcludes = <String>[];
  for (final tag in excludedTags) {
    final folded = effectiveMatcher.normalizeFolded(tag);
    if (folded.isNotEmpty) {
      normalizedExcludes.add(folded);
    }
  }
  return List<String>.unmodifiable(normalizedExcludes);
}

/// Returns `true` when [comic] matches at least one already-normalized tag in
/// [normalizedExcludedTags] using its title or locally cached detail
/// [cachedTags].
bool comicMatchesPreNormalizedExcludedTags({
  required ComicSimple comic,
  required List<String> normalizedExcludedTags,
  Iterable<String>? cachedTags,
  DiscoverTextMatcher? matcher,
}) {
  if (normalizedExcludedTags.isEmpty) return false;
  final effectiveMatcher = matcher ?? discoverMatcherProvider.current;

  final normalizedTitle = effectiveMatcher.normalizeFolded(comic.title);
  if (normalizedTitle.isNotEmpty) {
    for (final excluded in normalizedExcludedTags) {
      if (normalizedTitle.contains(excluded)) {
        return true;
      }
    }
  }

  if (cachedTags != null) {
    for (final rawTag in cachedTags) {
      final normalizedTag = effectiveMatcher.normalizeFolded(rawTag);
      if (normalizedTag.isEmpty) continue;
      for (final excluded in normalizedExcludedTags) {
        if (normalizedTag == excluded || normalizedTag.contains(excluded)) {
          return true;
        }
      }
    }
  }

  return false;
}

/// Returns `true` when [comic] matches at least one tag in [excludedTags]
/// using its title or locally cached detail [cachedTags].
///
/// Comics with neither a matching title nor matching local [cachedTags] are
/// always retained (`false`) with zero extra network requests.
bool comicMatchesExcludedTags({
  required ComicSimple comic,
  required List<String> excludedTags,
  Iterable<String>? cachedTags,
  DiscoverTextMatcher? matcher,
}) {
  if (excludedTags.isEmpty) return false;
  final effectiveMatcher = matcher ?? discoverMatcherProvider.current;
  final normalizedExcludes = prepareExcludedTagsForMatching(
    excludedTags,
    matcher: effectiveMatcher,
  );
  if (normalizedExcludes.isEmpty) return false;
  return comicMatchesPreNormalizedExcludedTags(
    comic: comic,
    normalizedExcludedTags: normalizedExcludes,
    cachedTags: cachedTags,
    matcher: effectiveMatcher,
  );
}

/// Result of filtering a list of loaded search comics locally.
class FilteredSearchComics {
  final List<ComicSimple> visible;
  final int hiddenCount;

  const FilteredSearchComics({
    required this.visible,
    required this.hiddenCount,
  });
}

/// Filters [comics] locally against [excludedTags] using title text and
/// already-cached [cachedTagsByComicId].
FilteredSearchComics filterSearchComics({
  required List<ComicSimple> comics,
  required List<String> excludedTags,
  Map<int, List<String>> cachedTagsByComicId = const <int, List<String>>{},
  DiscoverTextMatcher? matcher,
}) {
  if (excludedTags.isEmpty || comics.isEmpty) {
    return FilteredSearchComics(visible: comics, hiddenCount: 0);
  }
  final effectiveMatcher = matcher ?? discoverMatcherProvider.current;
  final normalizedExcludes = prepareExcludedTagsForMatching(
    excludedTags,
    matcher: effectiveMatcher,
  );
  if (normalizedExcludes.isEmpty) {
    return FilteredSearchComics(visible: comics, hiddenCount: 0);
  }
  final visible = <ComicSimple>[];
  var hidden = 0;
  for (final comic in comics) {
    final matched = comicMatchesPreNormalizedExcludedTags(
      comic: comic,
      normalizedExcludedTags: normalizedExcludes,
      cachedTags: comic.id > 0 ? cachedTagsByComicId[comic.id] : null,
      matcher: effectiveMatcher,
    );
    if (matched) {
      hidden++;
    } else {
      visible.add(comic);
    }
  }
  return FilteredSearchComics(
    visible: List<ComicSimple>.unmodifiable(visible),
    hiddenCount: hidden,
  );
}
