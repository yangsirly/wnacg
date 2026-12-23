import 'dart:convert';

import '../basic/methods.dart';
import 'reader_direction.dart';
import 'reader_type.dart';
import 'two_page_single_cover.dart';

const String comicReaderOverridesPropertyName = 'comicReaderOverridesV1';
const int comicReaderOverridesSchemaVersion = 1;
const int maxComicReaderOverrides = 500;

class ComicReaderOverride {
  final ReaderDirection? direction;
  final ReaderType? type;
  final bool? twoPageSingleCover;
  final int updatedAt;

  const ComicReaderOverride({
    this.direction,
    this.type,
    this.twoPageSingleCover,
    required this.updatedAt,
  });

  bool get isEmpty =>
      direction == null && type == null && twoPageSingleCover == null;

  Map<String, Object> toJson() {
    final map = <String, Object>{'updatedAt': updatedAt};
    if (direction != null) {
      map['direction'] = direction!.name;
    }
    if (type != null) {
      map['type'] = type!.name;
    }
    if (twoPageSingleCover != null) {
      map['twoPageSingleCover'] = twoPageSingleCover!;
    }
    return map;
  }
}

class EffectiveReaderSettings {
  final ReaderDirection direction;
  final ReaderType type;
  final bool twoPageSingleCover;
  final bool hasOverride;

  const EffectiveReaderSettings({
    required this.direction,
    required this.type,
    this.twoPageSingleCover = false,
    required this.hasOverride,
  });
}

final Map<int, ComicReaderOverride> _overrides = <int, ComicReaderOverride>{};
Future<void> _writeChain = Future<void>.value();

ReaderDirection? _parseDirectionValue(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  for (final value in ReaderDirection.values) {
    if (value.name == raw || value.toString() == raw) {
      return value;
    }
  }
  return null;
}

ReaderType? _parseTypeValue(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  for (final value in ReaderType.values) {
    if (value.name == raw || value.toString() == raw) {
      return value;
    }
  }
  return null;
}

Map<int, ComicReaderOverride> _decodeOverrides(
  String raw, {
  int maxEntries = maxComicReaderOverrides,
}) {
  final result = <int, ComicReaderOverride>{};
  if (raw.trim().isEmpty) return result;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return result;
    final version = decoded['version'];
    if (version is int && version != comicReaderOverridesSchemaVersion) {
      return result;
    }
    final entries = decoded['entries'];
    if (entries is! Map) return result;

    final parsed = <MapEntry<int, ComicReaderOverride>>[];
    var orderIndex = 0;
    for (final entry in entries.entries) {
      final comicId = int.tryParse('${entry.key}');
      if (comicId == null) continue;
      final value = entry.value;
      if (value is! Map) continue;
      final direction = _parseDirectionValue(value['direction']);
      final type = _parseTypeValue(value['type']);
      final rawSingleCover = value['twoPageSingleCover'];
      final singleCover = rawSingleCover is bool ? rawSingleCover : null;
      if (direction == null && type == null && singleCover == null) continue;
      final rawUpdatedAt = value['updatedAt'];
      final updatedAt = rawUpdatedAt is int ? rawUpdatedAt : orderIndex;
      parsed.add(
        MapEntry(
          comicId,
          ComicReaderOverride(
            direction: direction,
            type: type,
            twoPageSingleCover: singleCover,
            updatedAt: updatedAt,
          ),
        ),
      );
      orderIndex++;
    }

    parsed.sort((a, b) => a.value.updatedAt.compareTo(b.value.updatedAt));
    final start = parsed.length > maxEntries ? parsed.length - maxEntries : 0;
    for (var i = start; i < parsed.length; i++) {
      final item = parsed[i];
      result.remove(item.key);
      result[item.key] = item.value;
    }
  } catch (_) {
    // Ignore malformed JSON and fall back cleanly to global defaults.
    return <int, ComicReaderOverride>{};
  }
  return result;
}

String _encodeOverrides(Map<int, ComicReaderOverride> map) {
  if (map.isEmpty) return '';
  final entries = <String, Object>{};
  for (final entry in map.entries) {
    if (entry.value.isEmpty) continue;
    entries['${entry.key}'] = entry.value.toJson();
  }
  if (entries.isEmpty) return '';
  return jsonEncode(<String, Object>{
    'version': comicReaderOverridesSchemaVersion,
    'entries': entries,
  });
}

void _evictOverflow(
  Map<int, ComicReaderOverride> map, {
  int maxEntries = maxComicReaderOverrides,
}) {
  while (map.length > maxEntries) {
    map.remove(map.keys.first);
  }
}

Future<void> initComicReaderOverrides() async {
  final raw = await methods.loadProperty(k: comicReaderOverridesPropertyName);
  final loaded = _decodeOverrides(raw);
  _overrides
    ..clear()
    ..addAll(loaded);
}

bool hasComicReaderOverride(int comicId) => _overrides.containsKey(comicId);

int get comicReaderOverrideCount => _overrides.length;

EffectiveReaderSettings resolveReaderSettingsForComic(int comicId) {
  final override = _overrides.remove(comicId);
  if (override != null) {
    _overrides[comicId] = override;
  }
  final direction = override?.direction ?? currentReaderDirection;
  final type = override?.type ?? readerTypeForDirection(direction);
  final singleCover = override?.twoPageSingleCover ?? twoPageSingleCover;
  return EffectiveReaderSettings(
    direction: direction,
    type: type,
    twoPageSingleCover: singleCover,
    hasOverride: override != null,
  );
}

Future<void> _enqueueMutation(
  void Function(Map<int, ComicReaderOverride> draft) mutate,
) {
  final operation = _writeChain.then((_) async {
    final draft = Map<int, ComicReaderOverride>.of(_overrides);
    mutate(draft);
    _evictOverflow(draft);
    final encoded = _encodeOverrides(draft);
    await methods.saveProperty(k: comicReaderOverridesPropertyName, v: encoded);
    _overrides
      ..clear()
      ..addAll(draft);
  });
  _writeChain = operation.catchError((_) {});
  return operation;
}

Future<void> setComicReaderDirectionOverride(
  int comicId,
  ReaderDirection direction, {
  int? nowMs,
}) {
  return _enqueueMutation((draft) {
    final existing = draft.remove(comicId);
    final previousDirection = existing?.direction ?? currentReaderDirection;
    final nextType = previousDirection == direction ? existing?.type : null;
    draft[comicId] = ComicReaderOverride(
      direction: direction,
      type: nextType,
      twoPageSingleCover: existing?.twoPageSingleCover,
      updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  });
}

Future<void> setComicReaderTypeOverride(
  int comicId,
  ReaderType type, {
  ReaderDirection? fallbackDirection,
  int? nowMs,
}) {
  return _enqueueMutation((draft) {
    final existing = draft.remove(comicId);
    final resolvedDirection =
        existing?.direction ?? fallbackDirection ?? currentReaderDirection;
    draft[comicId] = ComicReaderOverride(
      direction: resolvedDirection,
      type: type,
      twoPageSingleCover: existing?.twoPageSingleCover,
      updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  });
}

Future<void> setComicReaderTwoPageSingleCoverOverride(
  int comicId,
  bool singleCover, {
  int? nowMs,
}) {
  return _enqueueMutation((draft) {
    final existing = draft.remove(comicId);
    draft[comicId] = ComicReaderOverride(
      direction: existing?.direction,
      type: existing?.type,
      twoPageSingleCover: singleCover,
      updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  });
}

Future<void> clearComicReaderOverride(int comicId) {
  return _enqueueMutation((draft) {
    draft.remove(comicId);
  });
}

void resetComicReaderOverridesForTest() {
  _overrides.clear();
  _writeChain = Future<void>.value();
}
