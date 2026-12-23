import 'dart:convert';

import '../basic/methods.dart';

const String searchHistoryPropertyKey = 'search_history';
const int searchHistoryMaxItems = 20;

List<String> parseSearchHistory(String raw) {
  final trimmedRaw = raw.trim();
  if (trimmedRaw.isEmpty) {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(trimmedRaw);
    if (decoded is! List) {
      return const <String>[];
    }
    final result = <String>[];
    final seen = <String>{};
    for (final entry in decoded) {
      if (entry is! String) continue;
      final normalized = entry.trim();
      if (normalized.isEmpty || !seen.add(normalized)) continue;
      result.add(normalized);
      if (result.length >= searchHistoryMaxItems) break;
    }
    return result;
  } catch (_) {
    return const <String>[];
  }
}

Future<List<String>> loadSearchHistory() async {
  try {
    final raw = await methods.loadProperty(k: searchHistoryPropertyKey);
    return parseSearchHistory(raw);
  } catch (_) {
    return const <String>[];
  }
}

Future<List<String>> addSearchHistory(
  String query, {
  List<String>? current,
}) async {
  final normalized = query.trim();
  final base = List<String>.of(current ?? await loadSearchHistory());
  if (normalized.isEmpty) {
    return base;
  }
  base.remove(normalized);
  base.insert(0, normalized);
  if (base.length > searchHistoryMaxItems) {
    base.removeRange(searchHistoryMaxItems, base.length);
  }
  try {
    await methods.saveProperty(
      k: searchHistoryPropertyKey,
      v: jsonEncode(base),
    );
  } catch (_) {
    // Ignore storage failures so search navigation never blocks.
  }
  return base;
}

Future<List<String>> removeSearchHistoryItem(
  String query, {
  List<String>? current,
}) async {
  final base = List<String>.of(current ?? await loadSearchHistory());
  base.remove(query);
  try {
    await methods.saveProperty(
      k: searchHistoryPropertyKey,
      v: jsonEncode(base),
    );
  } catch (_) {
    // Ignore storage failures.
  }
  return base;
}

Future<void> clearSearchHistory() async {
  try {
    await methods.saveProperty(
      k: searchHistoryPropertyKey,
      v: '[]',
    );
  } catch (_) {
    // Ignore storage failures.
  }
}
