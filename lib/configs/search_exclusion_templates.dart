import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;

import '../backend/search_query.dart';
import '../basic/methods.dart';

const String searchExclusionTemplatesPropertyKey =
    'search_exclusion_templates_v1';

/// A locally stored named preset of excluded search tags.
class SearchExclusionTemplate {
  final String id;
  final String name;
  final List<String> tags;
  final int updatedAtMs;

  const SearchExclusionTemplate({
    required this.id,
    required this.name,
    required this.tags,
    required this.updatedAtMs,
  });

  SearchExclusionTemplate copyWith({
    String? id,
    String? name,
    List<String>? tags,
    int? updatedAtMs,
  }) {
    return SearchExclusionTemplate(
      id: id ?? this.id,
      name: name ?? this.name,
      tags: tags != null ? List<String>.unmodifiable(tags) : this.tags,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'tags': tags,
    'updatedAtMs': updatedAtMs,
  };

  static SearchExclusionTemplate? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final rawId = raw['id'];
    final rawName = raw['name'];
    if (rawId is! String || rawName is! String) {
      return null;
    }
    final id = rawId.trim();
    final name = rawName.trim();
    if (id.isEmpty || name.isEmpty) {
      return null;
    }
    final rawTags = raw['tags'];
    final tagCandidates = <String>[];
    if (rawTags is List) {
      for (final item in rawTags) {
        if (item is String) {
          tagCandidates.add(item);
        }
      }
    }
    final normalizedTags = normalizeExcludedTags(tagCandidates);
    final rawUpdatedAt = raw['updatedAtMs'];
    final updatedAtMs = rawUpdatedAt is int
        ? rawUpdatedAt
        : rawUpdatedAt is num
        ? rawUpdatedAt.toInt()
        : 0;
    return SearchExclusionTemplate(
      id: id,
      name: name,
      tags: normalizedTags,
      updatedAtMs: updatedAtMs < 0 ? 0 : updatedAtMs,
    );
  }
}

/// Outcome of adding a single tag to an existing [SearchExclusionTemplate].
enum AddTagToTemplateStatus { added, alreadyExists, invalidTag, notFound }

/// Result of [addTagToSearchExclusionTemplate].
class AddTagToTemplateResult {
  final AddTagToTemplateStatus status;
  final SearchExclusionTemplate? template;

  const AddTagToTemplateResult({required this.status, this.template});
}

List<SearchExclusionTemplate> _templates = const <SearchExclusionTemplate>[];
bool _loaded = false;
int _idSequence = 0;

/// Broadcasts whenever the in-memory exclusion template list changes.
final ValueNotifier<int> searchExclusionTemplatesEvent = ValueNotifier<int>(0);

/// Current in-memory list of saved search exclusion templates.
List<SearchExclusionTemplate> get searchExclusionTemplates => _templates;

/// Whether templates have been loaded from SQLite `properties` at least once.
bool get searchExclusionTemplatesLoaded => _loaded;

/// Parses raw JSON stored under [searchExclusionTemplatesPropertyKey].
List<SearchExclusionTemplate> parseSearchExclusionTemplates(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const <SearchExclusionTemplate>[];
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return const <SearchExclusionTemplate>[];
    }
    final result = <SearchExclusionTemplate>[];
    final seenIds = <String>{};
    for (final entry in decoded) {
      final parsed = SearchExclusionTemplate.fromJson(entry);
      if (parsed == null || !seenIds.add(parsed.id)) {
        continue;
      }
      result.add(parsed);
    }
    return List<SearchExclusionTemplate>.unmodifiable(result);
  } catch (_) {
    return const <SearchExclusionTemplate>[];
  }
}

String _encodeSearchExclusionTemplates(
  List<SearchExclusionTemplate> templates,
) {
  return jsonEncode(<Map<String, Object?>>[
    for (final template in templates) template.toJson(),
  ]);
}

String _generateTemplateId(int nowMs) {
  _idSequence++;
  return 'tpl_${nowMs}_$_idSequence';
}

Future<void> _persistTemplates(List<SearchExclusionTemplate> next) async {
  final immutable = List<SearchExclusionTemplate>.unmodifiable(next);
  _templates = immutable;
  _loaded = true;
  try {
    await methods.saveProperty(
      k: searchExclusionTemplatesPropertyKey,
      v: _encodeSearchExclusionTemplates(immutable),
    );
  } catch (_) {
    // Best-effort local persistence; keep in-memory state consistent.
  }
  searchExclusionTemplatesEvent.value++;
}

/// Loads saved exclusion templates from SQLite `properties` into memory.
Future<List<SearchExclusionTemplate>> initSearchExclusionTemplates() async {
  try {
    final raw = await methods.loadProperty(
      k: searchExclusionTemplatesPropertyKey,
    );
    _templates = parseSearchExclusionTemplates(raw);
  } catch (_) {
    _templates = const <SearchExclusionTemplate>[];
  }
  _loaded = true;
  searchExclusionTemplatesEvent.value++;
  return _templates;
}

/// Reloads exclusion templates after a local backup restore.
Future<List<SearchExclusionTemplate>> reloadSearchExclusionTemplates() {
  return initSearchExclusionTemplates();
}

/// Creates and persists a new exclusion template.
///
/// Returns `null` when [name] is blank after trimming.
Future<SearchExclusionTemplate?> createSearchExclusionTemplate({
  required String name,
  required Iterable<String> tags,
  DateTime? now,
}) async {
  final trimmedName = name.trim();
  if (trimmedName.isEmpty) {
    return null;
  }
  if (!_loaded) {
    await initSearchExclusionTemplates();
  }
  final timestampMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final created = SearchExclusionTemplate(
    id: _generateTemplateId(timestampMs),
    name: trimmedName,
    tags: normalizeExcludedTags(tags),
    updatedAtMs: timestampMs,
  );
  await _persistTemplates(<SearchExclusionTemplate>[..._templates, created]);
  return created;
}

/// Updates an existing exclusion template's display [name] and/or [tags].
///
/// Returns `null` if the template does not exist or [name] is blank.
Future<SearchExclusionTemplate?> updateSearchExclusionTemplate({
  required String id,
  String? name,
  Iterable<String>? tags,
  DateTime? now,
}) async {
  if (!_loaded) {
    await initSearchExclusionTemplates();
  }
  final index = _templates.indexWhere((item) => item.id == id);
  if (index < 0) {
    return null;
  }
  final existing = _templates[index];
  final nextName = name != null ? name.trim() : existing.name;
  if (nextName.isEmpty) {
    return null;
  }
  final nextTags = tags != null ? normalizeExcludedTags(tags) : existing.tags;
  final timestampMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final updated = existing.copyWith(
    name: nextName,
    tags: nextTags,
    updatedAtMs: timestampMs,
  );
  final next = List<SearchExclusionTemplate>.of(_templates);
  next[index] = updated;
  await _persistTemplates(next);
  return updated;
}

/// Merges a single [tag] into the template identified by [id].
Future<AddTagToTemplateResult> addTagToSearchExclusionTemplate({
  required String id,
  required String tag,
  DateTime? now,
}) async {
  final normalizedInput = normalizeExcludedTags(<String>[tag]);
  if (normalizedInput.isEmpty) {
    return const AddTagToTemplateResult(
      status: AddTagToTemplateStatus.invalidTag,
    );
  }
  if (!_loaded) {
    await initSearchExclusionTemplates();
  }
  final index = _templates.indexWhere((item) => item.id == id);
  if (index < 0) {
    return const AddTagToTemplateResult(
      status: AddTagToTemplateStatus.notFound,
    );
  }
  final existing = _templates[index];
  final merged = normalizeExcludedTags(<String>[
    ...existing.tags,
    ...normalizedInput,
  ]);
  if (merged.length == existing.tags.length) {
    return AddTagToTemplateResult(
      status: AddTagToTemplateStatus.alreadyExists,
      template: existing,
    );
  }
  final timestampMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final updated = existing.copyWith(tags: merged, updatedAtMs: timestampMs);
  final next = List<SearchExclusionTemplate>.of(_templates);
  next[index] = updated;
  await _persistTemplates(next);
  return AddTagToTemplateResult(
    status: AddTagToTemplateStatus.added,
    template: updated,
  );
}

/// Deletes the template identified by [id]. Returns `true` if removed.
Future<bool> deleteSearchExclusionTemplate(String id) async {
  if (!_loaded) {
    await initSearchExclusionTemplates();
  }
  final next = _templates
      .where((item) => item.id != id)
      .toList(growable: false);
  if (next.length == _templates.length) {
    return false;
  }
  await _persistTemplates(next);
  return true;
}

/// Restores a previously deleted [template] with its original id and tags.
///
/// When [index] is supplied, reinserts at that position (clamped to bounds);
/// otherwise appends to the end. If a template with the same id already
/// exists, returns the existing entry without duplicating it.
Future<SearchExclusionTemplate?> restoreSearchExclusionTemplate(
  SearchExclusionTemplate template, {
  int? index,
}) async {
  final trimmedId = template.id.trim();
  final trimmedName = template.name.trim();
  if (trimmedId.isEmpty || trimmedName.isEmpty) {
    return null;
  }
  if (!_loaded) {
    await initSearchExclusionTemplates();
  }
  final existingIndex = _templates.indexWhere((item) => item.id == trimmedId);
  if (existingIndex >= 0) {
    return _templates[existingIndex];
  }
  final restored = SearchExclusionTemplate(
    id: trimmedId,
    name: trimmedName,
    tags: normalizeExcludedTags(template.tags),
    updatedAtMs: template.updatedAtMs < 0 ? 0 : template.updatedAtMs,
  );
  final next = List<SearchExclusionTemplate>.of(_templates);
  if (index != null) {
    final targetIndex = index.clamp(0, next.length);
    next.insert(targetIndex, restored);
  } else {
    next.add(restored);
  }
  await _persistTemplates(next);
  return restored;
}

@visibleForTesting
void resetSearchExclusionTemplatesForTest() {
  _templates = const <SearchExclusionTemplate>[];
  _loaded = false;
  _idSequence = 0;
  searchExclusionTemplatesEvent.value++;
}
