import 'dart:async';
import 'dart:convert';

import '../../backend/storage.dart' as backend;
import 'reading_list_codec.dart';

/// An immutable snapshot of a locally saved reading list.
class SavedReadingList {
  SavedReadingList({
    required this.id,
    required this.name,
    required List<SharedWork> works,
  }) : works = List<SharedWork>.unmodifiable(works);

  final String id;
  final String name;
  final List<SharedWork> works;
}

/// Persistent local store for saved reading lists.
///
/// Every operation is serialized globally and shares one scoped kv entry.
class ReadingListStore {
  ReadingListStore({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) : _read = read ?? _defaultRead,
       _write = write ?? _defaultWrite;

  static const String storageKey = 'lab_shared_reading_lists_v1';
  static const int maxSavedLists = 100;
  static const int maxTotalWorks = 10000;
  static const int maxStoredChars = 256 * 1024;
  static const int maxNameLength = 80;

  static final ReadingListStore instance = ReadingListStore();

  static Future<void>? _tail;
  static int _idCounter = 0;
  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  static Future<String?> _defaultRead(String key) async {
    return await backend.readProperty(key);
  }

  static Future<void> _defaultWrite(String key, String value) async {
    await Future<void>.sync(() => backend.writeProperty(key, value));
  }

  /// Loads all saved lists, throwing [FormatException] on corrupt or oversized data.
  Future<List<SavedReadingList>> load() {
    return _serialized(() async {
      final entries = await _readEntries();
      return List<SavedReadingList>.unmodifiable(
        entries.map((entry) => entry.toPublic()),
      );
    });
  }

  /// Saves a normalized copy of [works].
  ///
  /// Re-saving the same works returns the existing list (and renames it when a
  /// different explicit [name] is given) instead of creating a duplicate.
  Future<SavedReadingList> save(List<SharedWork> works, {String? name}) async {
    if (works.isEmpty) {
      throw const FormatException('阅读列表不能为空');
    }
    if (works.length > maxSharedWorks) {
      throw const FormatException('阅读列表内容过多');
    }
    final snapshot = List<SharedWork>.of(works);

    return _serialized(() async {
      final encodedWorks = encodeReadingList(snapshot);
      final normalizedWorks = decodeReadingList(encodedWorks);
      if (normalizedWorks.isEmpty) {
        throw const FormatException('阅读列表不能为空');
      }
      final entries = await _readEntries();
      final existingIndex = entries.indexWhere(
        (entry) => _sameWorks(entry.works, normalizedWorks),
      );
      if (existingIndex >= 0) {
        final existing = entries[existingIndex];
        if (name == null) {
          return existing.toPublic();
        }
        final resolvedName = _normalizeName(name);
        if (resolvedName == existing.name) {
          return existing.toPublic();
        }
        final updated = existing.withName(resolvedName);
        final next = List<_StoredList>.of(entries)..[existingIndex] = updated;
        await _writeEntries(next);
        return updated.toPublic();
      }

      final resolvedName = name == null
          ? _nextDefaultName(entries)
          : _normalizeName(name);
      if (entries.length >= maxSavedLists) {
        throw const FormatException('保存的阅读列表数量已达上限');
      }
      var totalWorks = 0;
      for (final entry in entries) {
        totalWorks += entry.works.length;
      }
      if (totalWorks + normalizedWorks.length > maxTotalWorks) {
        throw const FormatException('保存的阅读列表内容已达上限');
      }
      final added = _StoredList(
        id: _newId(entries),
        name: resolvedName,
        encodedWorks: encodedWorks,
        works: List<SharedWork>.unmodifiable(normalizedWorks),
      );
      await _writeEntries(<_StoredList>[...entries, added]);
      return added.toPublic();
    });
  }

  /// Removes the list with [id]. The caller UI must confirm deletion first.
  Future<void> remove(String id) {
    return _serialized(() async {
      final entries = await _readEntries();
      final index = entries.indexWhere((entry) => entry.id == id);
      if (index < 0) {
        return;
      }
      final next = List<_StoredList>.of(entries)..removeAt(index);
      await _writeEntries(next);
    });
  }

  Future<T> _serialized<T>(Future<T> Function() action) async {
    final previous = _tail;
    final done = Completer<void>();
    final current = done.future;
    _tail = current;
    try {
      if (previous != null) {
        await previous;
      }
      return await action();
    } finally {
      if (identical(_tail, current)) {
        _tail = null;
      }
      if (!done.isCompleted) {
        done.complete();
      }
    }
  }

  Future<List<_StoredList>> _readEntries() async {
    final raw = await _read(storageKey);
    if (raw == null || raw.isEmpty) {
      return <_StoredList>[];
    }
    if (raw.length > maxStoredChars) {
      throw const FormatException('阅读列表数据过大');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('阅读列表数据损坏');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 2 ||
        decoded['v'] is! int ||
        decoded['v'] != 1 ||
        decoded['lists'] is! List) {
      throw const FormatException('阅读列表数据损坏');
    }
    final lists = decoded['lists'] as List;
    if (lists.length > maxSavedLists) {
      throw const FormatException('保存的阅读列表数量已达上限');
    }
    final entries = <_StoredList>[];
    final ids = <String>{};
    var totalWorks = 0;
    for (final item in lists) {
      if (item is! Map<String, dynamic> || item.length != 3) {
        throw const FormatException('阅读列表数据损坏');
      }
      final id = item['id'];
      final name = item['name'];
      final worksText = item['works'];
      if (id is! String ||
          name is! String ||
          worksText is! String ||
          !_isValidStoredId(id) ||
          !_isValidStoredName(name) ||
          worksText.isEmpty ||
          !ids.add(id)) {
        throw const FormatException('阅读列表数据损坏');
      }
      final List<SharedWork> works;
      try {
        works = decodeReadingList(worksText);
      } on FormatException {
        throw const FormatException('阅读列表数据损坏');
      }
      totalWorks += works.length;
      if (totalWorks > maxTotalWorks) {
        throw const FormatException('保存的阅读列表内容已达上限');
      }
      entries.add(
        _StoredList(
          id: id,
          name: name,
          encodedWorks: worksText,
          works: List<SharedWork>.unmodifiable(works),
        ),
      );
    }
    return entries;
  }

  Future<void> _writeEntries(List<_StoredList> entries) async {
    final encoded = jsonEncode(<String, Object>{
      'v': 1,
      'lists': <Map<String, String>>[
        for (final entry in entries)
          <String, String>{
            'id': entry.id,
            'name': entry.name,
            'works': entry.encodedWorks,
          },
      ],
    });
    if (encoded.length > maxStoredChars) {
      throw const FormatException('阅读列表总大小已达上限');
    }
    await _write(storageKey, encoded);
  }

  static String _normalizeName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('列表名称不能为空');
    }
    if (trimmed.length > maxNameLength) {
      throw const FormatException('列表名称过长');
    }
    if (_controlChars.hasMatch(trimmed)) {
      throw const FormatException('列表名称包含无效字符');
    }
    return trimmed;
  }

  static String _nextDefaultName(List<_StoredList> entries) {
    final used = <String>{for (final entry in entries) entry.name};
    for (var i = 1; ; i++) {
      final candidate = '阅读列表 $i';
      if (!used.contains(candidate)) {
        return candidate;
      }
    }
  }

  static String _newId(List<_StoredList> entries) {
    final used = <String>{for (final entry in entries) entry.id};
    while (true) {
      final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final counter = (_idCounter++).toRadixString(36);
      final candidate = 'rl_${stamp}_$counter';
      if (!used.contains(candidate)) {
        return candidate;
      }
    }
  }

  static bool _sameWorks(List<SharedWork> left, List<SharedWork> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var i = 0; i < left.length; i++) {
      if (left[i].id != right[i].id || left[i].title != right[i].title) {
        return false;
      }
    }
    return true;
  }

  static bool _isValidStoredId(String id) {
    return id.isNotEmpty &&
        id.length <= 128 &&
        id == id.trim() &&
        !_controlChars.hasMatch(id);
  }

  static bool _isValidStoredName(String name) {
    return name.isNotEmpty &&
        name.length <= maxNameLength &&
        name == name.trim() &&
        !_controlChars.hasMatch(name);
  }
}

class _StoredList {
  _StoredList({
    required this.id,
    required this.name,
    required this.encodedWorks,
    required List<SharedWork> works,
  }) : works = List<SharedWork>.unmodifiable(works);

  final String id;
  final String name;
  final String encodedWorks;
  final List<SharedWork> works;

  SavedReadingList toPublic() {
    return SavedReadingList(id: id, name: name, works: works);
  }

  _StoredList withName(String newName) {
    return _StoredList(
      id: id,
      name: newName,
      encodedWorks: encodedWorks,
      works: works,
    );
  }
}
