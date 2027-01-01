import 'dart:convert';

import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/site.dart';

import 'title_match.dart';

const String favoriteImportCheckpointKey = 'favorite_import_checkpoint_v1';

/// Gap between site writes and searches. Inside the 1–1.5s window.
const Duration favoriteImportGap = Duration(milliseconds: 1200);

enum ImportItemPhase { pending, high, review, miss, saved, skipped, failed }

class ImportCandidate {
  const ImportCandidate({
    required this.id,
    required this.title,
    this.exact = false,
    this.cover = '',
  });

  final int id;
  final String title;
  final bool exact;
  final String cover;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    if (exact) 'exact': true,
    if (cover.trim().isNotEmpty) 'cover': cover.trim(),
  };

  static ImportCandidate? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! int || id <= 0 || title is! String || title.trim().isEmpty) {
      return null;
    }
    final cover = raw['cover'] is String ? (raw['cover'] as String).trim() : '';
    return ImportCandidate(
      id: id,
      title: title,
      exact: raw['exact'] == true,
      cover: cover,
    );
  }
}

class ImportItem {
  const ImportItem({
    required this.externalId,
    required this.title,
    this.author,
    this.phase = ImportItemPhase.pending,
    this.query = '',
    this.queryOverride = '',
    this.wnacgId,
    this.choiceCleared = false,
    this.candidates = const <ImportCandidate>[],
  });

  final String externalId;
  final String title;
  final String? author;
  final ImportItemPhase phase;
  final String query;
  final String queryOverride;
  final int? wnacgId;
  final bool choiceCleared;
  final List<ImportCandidate> candidates;

  ImportItem copyWith({
    ImportItemPhase? phase,
    String? query,
    String? queryOverride,
    int? wnacgId,
    bool clearWnacgId = false,
    bool? choiceCleared,
    List<ImportCandidate>? candidates,
  }) {
    return ImportItem(
      externalId: externalId,
      title: title,
      author: author,
      phase: phase ?? this.phase,
      query: query ?? this.query,
      queryOverride: queryOverride ?? this.queryOverride,
      wnacgId: clearWnacgId ? null : (wnacgId ?? this.wnacgId),
      choiceCleared: choiceCleared ?? this.choiceCleared,
      candidates: candidates ?? this.candidates,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'externalId': externalId,
    'title': title,
    if (author != null && author!.isNotEmpty) 'author': author,
    'phase': phase.name,
    if (query.isNotEmpty) 'query': query,
    if (queryOverride.isNotEmpty) 'queryOverride': queryOverride,
    if (wnacgId != null) 'wnacgId': wnacgId,
    if (choiceCleared) 'choiceCleared': true,
    if (candidates.isNotEmpty)
      'candidates': candidates.map((c) => c.toJson()).toList(),
  };

  static ImportItem? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final externalId = raw['externalId'];
    final title = raw['title'];
    if (externalId is! String ||
        externalId.trim().isEmpty ||
        title is! String ||
        title.trim().isEmpty) {
      return null;
    }
    final phaseName = raw['phase'];
    final phase = ImportItemPhase.values.where((p) => p.name == phaseName);
    final candidates = <ImportCandidate>[];
    final rawCandidates = raw['candidates'];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        final parsed = ImportCandidate.fromJson(item);
        if (parsed != null) {
          candidates.add(parsed);
        }
      }
    }
    final wnacgId = raw['wnacgId'];
    return ImportItem(
      externalId: externalId.trim(),
      title: title.trim(),
      author: raw['author'] is String ? (raw['author'] as String).trim() : null,
      phase: phase.isEmpty ? ImportItemPhase.pending : phase.first,
      query: raw['query'] is String ? raw['query'] as String : '',
      queryOverride: raw['queryOverride'] is String
          ? raw['queryOverride'] as String
          : '',
      wnacgId: wnacgId is int && wnacgId > 0 ? wnacgId : null,
      choiceCleared: raw['choiceCleared'] == true,
      candidates: candidates,
    );
  }
}

class ImportCheckpoint {
  const ImportCheckpoint({
    required this.source,
    required this.listName,
    this.items = const <ImportItem>[],
    this.nextPage = 1,
    this.pullComplete = false,
    this.paused = false,
    this.pauseReason = '',
  });

  final String source;
  final String listName;
  final List<ImportItem> items;
  final int nextPage;
  final bool pullComplete;
  final bool paused;
  final String pauseReason;

  ImportCheckpoint copyWith({
    List<ImportItem>? items,
    int? nextPage,
    bool? pullComplete,
    bool? paused,
    String? pauseReason,
    String? listName,
  }) {
    return ImportCheckpoint(
      source: source,
      listName: listName ?? this.listName,
      items: items ?? this.items,
      nextPage: nextPage ?? this.nextPage,
      pullComplete: pullComplete ?? this.pullComplete,
      paused: paused ?? this.paused,
      pauseReason: pauseReason ?? this.pauseReason,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source,
    'listName': listName,
    'nextPage': nextPage,
    'pullComplete': pullComplete,
    'paused': paused,
    if (pauseReason.isNotEmpty) 'pauseReason': pauseReason,
    'items': items.map((item) => item.toJson()).toList(),
  };

  String encode() => jsonEncode(toJson());

  static ImportCheckpoint? decode(String raw) {
    if (raw.trim().isEmpty) {
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }
    final source = decoded['source'];
    final listName = decoded['listName'];
    if (source is! String || source.isEmpty || listName is! String) {
      return null;
    }
    final items = <ImportItem>[];
    final rawItems = decoded['items'];
    if (rawItems is List) {
      for (final item in rawItems) {
        final parsed = ImportItem.fromJson(item);
        if (parsed != null) {
          items.add(parsed);
        }
      }
    }
    final rawPage = decoded['nextPage'];
    // E-Hentai favorites.php is 0-based. Page 0 must survive a resume.
    final fallback = source == 'eh' ? 0 : 1;
    final nextPage = rawPage is int && rawPage >= 0 ? rawPage : fallback;
    return ImportCheckpoint(
      source: source,
      listName: listName.trim().isEmpty ? '外部收藏' : listName.trim(),
      items: items,
      nextPage: nextPage,
      pullComplete: decoded['pullComplete'] == true,
      paused: decoded['paused'] == true,
      pauseReason: decoded['pauseReason'] is String
          ? decoded['pauseReason'] as String
          : '',
    );
  }
}

class ImportCheckpointStore {
  ImportCheckpointStore({
    required this.read,
    required this.write,
    this.storageKey = favoriteImportCheckpointKey,
  });

  final Future<String> Function(String key) read;
  final Future<void> Function(String key, String value) write;
  final String storageKey;

  Future<ImportCheckpoint?> load() async {
    final raw = await read(storageKey);
    return ImportCheckpoint.decode(raw);
  }

  Future<void> save(ImportCheckpoint checkpoint) {
    return write(storageKey, checkpoint.encode());
  }

  Future<void> clear() => write(storageKey, '');
}

ImportCheckpoint mergePulledPage({
  required ImportCheckpoint checkpoint,
  required List<({String externalId, String title, String? author})> pageItems,
  required int page,
  required bool lastPage,
}) {
  final items = List<ImportItem>.of(checkpoint.items);
  final seen = <String>{for (final item in items) item.externalId};
  for (final incoming in pageItems) {
    final id = incoming.externalId.trim();
    final title = incoming.title.trim();
    if (id.isEmpty || title.isEmpty || !seen.add(id)) {
      continue;
    }
    items.add(
      ImportItem(externalId: id, title: title, author: incoming.author),
    );
  }
  return checkpoint.copyWith(
    items: items,
    nextPage: lastPage ? page : page + 1,
    pullComplete: lastPage,
    paused: false,
    pauseReason: '',
  );
}

ImportItem applyTitleMatch(ImportItem item, TitleMatch match) {
  final candidates = <ImportCandidate>[
    for (final hit in match.hits.take(5))
      ImportCandidate(
        id: hit.id,
        title: hit.title,
        exact: hit.exact,
        cover: hit.cover,
      ),
  ];
  switch (match.confidence) {
    case MatchConfidence.high:
      final exact = match.hits.where((hit) => hit.exact);
      return item.copyWith(
        phase: ImportItemPhase.high,
        query: match.query,
        wnacgId: exact.isEmpty ? null : exact.first.id,
        choiceCleared: false,
        candidates: candidates,
      );
    case MatchConfidence.review:
      return item.copyWith(
        phase: ImportItemPhase.review,
        query: match.query,
        wnacgId: candidates.isEmpty ? null : candidates.first.id,
        clearWnacgId: candidates.isEmpty,
        choiceCleared: false,
        candidates: candidates,
      );
    case MatchConfidence.miss:
      return item.copyWith(
        phase: ImportItemPhase.miss,
        query: match.query,
        clearWnacgId: true,
        choiceCleared: false,
        candidates: candidates,
      );
  }
}

ImportItem chooseCandidate(ImportItem item, int wnacgId) {
  final known = item.candidates.any((c) => c.id == wnacgId);
  if (!known || item.phase != ImportItemPhase.review) {
    return item;
  }
  return item.copyWith(wnacgId: wnacgId, choiceCleared: false);
}

ImportItem clearCandidateChoice(ImportItem item) {
  if (item.phase != ImportItemPhase.review ||
      (item.wnacgId == null && item.choiceCleared)) {
    return item;
  }
  return item.copyWith(clearWnacgId: true, choiceCleared: true);
}

/// Auto-selects the first candidate for legacy review items that have no
/// saved selection and were not explicitly unchecked by the user.
ImportCheckpoint applyDefaultReviewSelections(ImportCheckpoint checkpoint) {
  var changed = false;
  final nextItems = <ImportItem>[];
  for (final item in checkpoint.items) {
    if (item.phase == ImportItemPhase.review &&
        item.wnacgId == null &&
        !item.choiceCleared &&
        item.candidates.isNotEmpty) {
      changed = true;
      nextItems.add(
        item.copyWith(wnacgId: item.candidates.first.id, choiceCleared: false),
      );
    } else {
      nextItems.add(item);
    }
  }
  if (!changed) {
    return checkpoint;
  }
  return checkpoint.copyWith(items: nextItems);
}

/// Selects the first candidate for every review item that has candidates.
ImportCheckpoint selectFirstForAllReview(ImportCheckpoint checkpoint) {
  var changed = false;
  final nextItems = <ImportItem>[];
  for (final item in checkpoint.items) {
    if (item.phase == ImportItemPhase.review &&
        item.candidates.isNotEmpty &&
        (item.wnacgId != item.candidates.first.id || item.choiceCleared)) {
      changed = true;
      nextItems.add(
        item.copyWith(wnacgId: item.candidates.first.id, choiceCleared: false),
      );
    } else {
      nextItems.add(item);
    }
  }
  if (!changed) {
    return checkpoint;
  }
  return checkpoint.copyWith(items: nextItems);
}

/// Unselects all review items and marks them as explicitly cleared.
ImportCheckpoint clearAllReviewSelections(ImportCheckpoint checkpoint) {
  var changed = false;
  final nextItems = <ImportItem>[];
  for (final item in checkpoint.items) {
    if (item.phase == ImportItemPhase.review &&
        (item.wnacgId != null || !item.choiceCleared)) {
      changed = true;
      nextItems.add(clearCandidateChoice(item));
    } else {
      nextItems.add(item);
    }
  }
  if (!changed) {
    return checkpoint;
  }
  return checkpoint.copyWith(items: nextItems);
}

ImportItem retryWithQuery(ImportItem item, String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) {
    return item;
  }
  return item.copyWith(
    phase: ImportItemPhase.pending,
    queryOverride: trimmed,
    clearWnacgId: true,
    choiceCleared: false,
    candidates: const <ImportCandidate>[],
  );
}

class SavePlan {
  const SavePlan({required this.toSave, required this.items});

  final List<ImportItem> toSave;
  final List<ImportItem> items;
}

/// Marks works already in the list as skipped and returns the rest to insert.
SavePlan planListSave(List<ImportItem> items, Set<int> existingIds) {
  final seen = <int>{...existingIds};
  final next = <ImportItem>[];
  final toSave = <ImportItem>[];
  for (final item in items) {
    final selected =
        item.phase == ImportItemPhase.review && item.wnacgId != null;
    final ready = item.phase == ImportItemPhase.high || selected;
    final id = item.wnacgId;
    if (!ready || id == null || id <= 0) {
      next.add(item);
      continue;
    }
    if (!seen.add(id)) {
      next.add(item.copyWith(phase: ImportItemPhase.skipped, wnacgId: id));
      continue;
    }
    next.add(item);
    toSave.add(item);
  }
  return SavePlan(toSave: toSave, items: next);
}

List<ImportItem> markSaved(List<ImportItem> items, Set<int> savedIds) {
  return <ImportItem>[
    for (final item in items)
      if (item.wnacgId != null &&
          savedIds.contains(item.wnacgId) &&
          (item.phase == ImportItemPhase.high ||
              item.phase == ImportItemPhase.review))
        item.copyWith(phase: ImportItemPhase.saved)
      else
        item,
  ];
}

bool isImportChallenge(Object error) {
  if (error is SiteChallengeException) {
    return true;
  }
  if (error is AccountException &&
      error.stage == AccountFailureStage.challengeOrBlocked) {
    return true;
  }
  final text = error.toString().toLowerCase();
  return text.contains('cloudflare') || text.contains('challenge');
}

Duration? importRetryAfter(Object error) {
  if (error is SiteHttpException) {
    return error.retryAfter;
  }
  if (error is AccountException) {
    return error.retryAfter;
  }
  return null;
}

Duration paceDelay({Duration? retryAfter, Duration gap = favoriteImportGap}) {
  if (retryAfter != null && retryAfter > gap) {
    return retryAfter;
  }
  return gap;
}

/// True when [error] is the favorite writer's "already saved" refusal.
bool isAlreadyFavoritedSignal(Object error) {
  final text = error.toString();
  return text.contains('已收藏') ||
      text.contains('请勿重复') ||
      text.contains('請勿重複') ||
      text.contains('重复操作') ||
      text.contains('重複操作');
}
