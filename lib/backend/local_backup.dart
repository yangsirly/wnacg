import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show compute, debugPrint, visibleForTesting;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/lab/recommend/discovery_state_codec.dart'
    show isValidDiscoveryStateMap, mergeDiscoveryStateMaps;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show recommendAccountScopeId, recommendStorageKeyForScope;

/// Portable, versioned and deliberately narrow local backup format.
const int localBackupFormatVersion = 1;

/// Explicit categories supported by local backup export and restore.
enum LocalBackupCategory {
  readingHistory,
  localPreferences,
  shelfMarkers,
  readingLists,
  discoverRules,
  recommendStyles,
}

/// All six local backup categories.
const Set<LocalBackupCategory> allLocalBackupCategories = <LocalBackupCategory>{
  LocalBackupCategory.readingHistory,
  LocalBackupCategory.localPreferences,
  LocalBackupCategory.shelfMarkers,
  LocalBackupCategory.readingLists,
  LocalBackupCategory.discoverRules,
  LocalBackupCategory.recommendStyles,
};

/// Generates a unique timestamped local backup filename in the format
/// `wnacg-backup-YYYYMMDD-HHMMSS.json`.
String formatLocalBackupFilename(DateTime timestamp) {
  final local = timestamp.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final year = local.year.toString().padLeft(4, '0');
  return 'wnacg-backup-$year${two(local.month)}${two(local.day)}-'
      '${two(local.hour)}${two(local.minute)}${two(local.second)}.json';
}

const String _readingListMetaKey = 'lab_shared_reading_lists_meta_v1';

const Set<String> _shelfMarkerProperties = <String>{portableShelfKey};

const Set<String> _readingListProperties = <String>{
  portableListsKey,
  _readingListMetaKey,
};

const Set<String> _discoverRuleProperties = <String>{
  portableDiscoverEnabledKey,
  portableDiscoverFeedExclusionsEnabledKey,
  portableDiscoverUpdatesKey,
  portableDiscoverRankKey,
  portableCreatorWatchKey,
  portableDiscoveryStateKey,
};

const Set<String> _recommendStyleProperties = <String>{portableRecommendKey};

const Set<String> _allowedProperties = <String>{
  ...portableSettingsKeys,
  ...portableThemeKeys,
  ...deviceLocalBackupPropertyKeys,
  ..._shelfMarkerProperties,
  ..._readingListProperties,
  ..._discoverRuleProperties,
  ..._recommendStyleProperties,
};

@visibleForTesting
const Set<String> localBackupAllowedPropertyKeys = _allowedProperties;

@visibleForTesting
const Set<String> localBackupRecommendV1RootKeys = recommendSchemaV1RootKeys;

@visibleForTesting
const Set<String> localBackupRecommendV2RootKeys = recommendSchemaV2RootKeys;

@visibleForTesting
const Set<String> localBackupRecommendV2StyleKeys = recommendSchemaV2StyleKeys;

const Set<String> _labJsonProperties = <String>{
  portableShelfKey,
  portableListsKey,
  _readingListMetaKey,
  portableDiscoverUpdatesKey,
  portableDiscoverRankKey,
  portableCreatorWatchKey,
  portableDiscoveryStateKey,
};

const int _maxPropertyChars = 512 * 1024;
const int _maxLocalRecommendChars = LocalBackupEngine.maxBackupBytes;
const int _maxHistoryRows = 100000;
const int _maxHistoryTitleChars = 400;
const int _maxProperties = 80;

Set<String> _propertyKeysForCategories(Set<LocalBackupCategory> categories) {
  final keys = <String>{};
  if (categories.contains(LocalBackupCategory.localPreferences)) {
    for (final key in _allowedProperties) {
      if (!_shelfMarkerProperties.contains(key) &&
          !_readingListProperties.contains(key) &&
          !_discoverRuleProperties.contains(key) &&
          !_recommendStyleProperties.contains(key)) {
        keys.add(key);
      }
    }
  }
  if (categories.contains(LocalBackupCategory.shelfMarkers)) {
    keys.addAll(_shelfMarkerProperties);
  }
  if (categories.contains(LocalBackupCategory.readingLists)) {
    keys.addAll(_readingListProperties);
  }
  if (categories.contains(LocalBackupCategory.discoverRules)) {
    keys.addAll(_discoverRuleProperties);
  }
  if (categories.contains(LocalBackupCategory.recommendStyles)) {
    keys.addAll(_recommendStyleProperties);
  }
  return keys;
}

bool _isLocalPreferenceKey(String key) =>
    _allowedProperties.contains(key) &&
    !_shelfMarkerProperties.contains(key) &&
    !_readingListProperties.contains(key) &&
    !_discoverRuleProperties.contains(key) &&
    !_recommendStyleProperties.contains(key);

/// One explicit user action is required between preview and restore.
class LocalBackupEngine {
  final String? Function()? _scopeProvider;

  const LocalBackupEngine({String? Function()? scopeProvider})
    : _scopeProvider = scopeProvider;

  String? _activeScope() => (_scopeProvider ?? account.activeAccountScope)();

  static const int maxBackupBytes = 8 * 1024 * 1024;

  Future<Uint8List> exportBackup({
    Set<LocalBackupCategory>? categories,
    List<String>? warnings,
  }) async {
    final selected = categories ?? allLocalBackupCategories;
    if (selected.isEmpty) {
      throw ArgumentError.value(categories, 'categories', '至少选择一个备份分类');
    }

    final history = selected.contains(LocalBackupCategory.readingHistory)
        ? await storage.readBackupHistory()
        : const <storage.StorageBackupHistoryEntry>[];
    if (history.length > _maxHistoryRows) {
      throw const FormatException('本地阅读历史过大，无法备份');
    }

    final activeScope = _activeScope();
    final logicalKeys = _propertyKeysForCategories(selected);
    final physicalToLogical = physicalToLogicalPropertyKeyMap(
      logicalKeys,
      accountScope: activeScope,
    );
    final rawProperties = physicalToLogical.isEmpty
        ? const <String, String>{}
        : await storage.readBackupProperties(physicalToLogical.keys.toSet());
    final properties = <String, String>{};
    for (final entry in rawProperties.entries) {
      final logicalKey = physicalToLogical[entry.key] ?? entry.key;
      if (logicalKey == portableRecommendKey) {
        if (entry.value.length > _maxLocalRecommendChars) {
          continue;
        }
        final sanitized = _sanitizeRecommend(entry.value);
        if (sanitized != null &&
            sanitized.isNotEmpty &&
            sanitized.length <= _maxPropertyChars) {
          properties[logicalKey] = sanitized;
        }
      } else if (entry.value.length <= _maxPropertyChars &&
          _isSafePropertyPayload(logicalKey, entry.value)) {
        properties[logicalKey] = entry.value;
      } else if (entry.value.trim().isNotEmpty) {
        final warning = '已跳过异常或超限配置：$logicalKey';
        warnings?.add(warning);
        debugPrint('LocalBackupEngine.exportBackup skipped $logicalKey');
      }
    }

    final payload = <String, Object?>{
      'format': 'wnacg-local-backup',
      'v': localBackupFormatVersion,
      'createdAt': DateTime.now().toUtc().millisecondsSinceEpoch,
      'history': <Map<String, Object?>>[
        for (final row in history)
          <String, Object?>{
            'id': row.comicId,
            'title': row.title.length > _maxHistoryTitleChars
                ? row.title.substring(0, _maxHistoryTitleChars)
                : row.title,
            'page': row.lastPage,
            'at': row.viewedAt,
          },
      ],
      'properties': properties,
    };
    final encoded = await compute(_encodeBackupJson, payload);
    final bytes = Uint8List.fromList(utf8.encode(encoded));
    if (bytes.length > maxBackupBytes) {
      throw const FormatException('本地备份过大，无法导出');
    }
    return bytes;
  }

  Future<LocalBackupPreview> previewBackup(List<int> bytes) async {
    if (bytes.length > maxBackupBytes) {
      throw const FormatException('本地备份过大，已拒绝读取');
    }
    final String text;
    try {
      text = utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw const FormatException('本地备份编码无效，已拒绝读取');
    }
    if (text.isEmpty) {
      throw const FormatException('本地备份为空，已拒绝读取');
    }
    final decoded = await compute(_decodeBackupJson, text);
    final snapshot = _validateBackup(decoded);
    final counts = <String, int>{
      'history': snapshot.history.length,
      'properties': snapshot.properties.keys
          .where(_isLocalPreferenceKey)
          .length,
      'shelfItems': _countJsonItems(snapshot.properties[portableShelfKey]),
      'readingLists': _countJsonItems(snapshot.properties[portableListsKey]),
      'discoverRules': _countDiscoverRules(snapshot.properties),
      'recommendStyles': _countRecommendStyles(
        snapshot.properties[portableRecommendKey],
      ),
    };
    return LocalBackupPreview._(
      snapshot: snapshot,
      formatVersion: localBackupFormatVersion,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        snapshot.createdAt,
        isUtc: true,
      ),
      counts: Map<String, int>.unmodifiable(counts),
      replacementScope:
          '恢复备份中的本地设置、书架标记、清单与发现规则。推荐样式按条目合并（保留导入标签规则与显式反馈，跳过重名或超限样式，冲突时保留本机名称与较新反馈）。阅读历史只合并更新的记录。',
      refreshNotice: '恢复完成后将立即重载本地设置与实验室状态，无需重启应用。',
    );
  }

  Future<LocalBackupRestoreResult> restoreBackup(
    LocalBackupPreview preview, {
    required bool confirmed,
    Set<LocalBackupCategory>? categories,
  }) async {
    if (!confirmed) {
      throw StateError('未确认恢复本地备份');
    }
    final selected = categories ?? allLocalBackupCategories;
    if (selected.isEmpty) {
      throw ArgumentError.value(categories, 'categories', '至少选择一个恢复分类');
    }

    final selectedHistory =
        selected.contains(LocalBackupCategory.readingHistory)
        ? preview._snapshot.history
              .map(
                (row) => storage.StorageBackupHistoryEntry(
                  comicId: row.id,
                  title: row.title,
                  lastPage: row.page,
                  viewedAt: row.at,
                ),
              )
              .toList(growable: false)
        : const <storage.StorageBackupHistoryEntry>[];

    final activeScope = _activeScope();
    final activeScopeId = recommendAccountScopeId(activeScope);
    final activeRecommendKey = recommendStorageKeyForScope(activeScope);
    final activeDiscoveryStateKey = physicalPropertyKeyForLogical(
      portableDiscoveryStateKey,
      accountScope: activeScope,
    );
    final allowedKeys = _propertyKeysForCategories(selected);
    final selectedProperties = <String, String>{
      for (final entry in preview._snapshot.properties.entries)
        if (allowedKeys.contains(entry.key))
          physicalPropertyKeyForLogical(entry.key, accountScope: activeScope):
              entry.value,
    };

    final recommendMergeWarnings = <String>[];
    final mergeProperties = <String, String? Function(String?, String)>{
      if (selected.contains(LocalBackupCategory.recommendStyles))
        activeRecommendKey: (currentRaw, incomingRaw) =>
            _mergeRecommendForRestore(
              currentRaw,
              incomingRaw,
              warnings: recommendMergeWarnings,
            ),
      if (selected.contains(LocalBackupCategory.discoverRules))
        activeDiscoveryStateKey: _mergeDiscoveryStateForRestore,
    };

    final result = await storage.applyBackup(
      history: selectedHistory,
      properties: selectedProperties,
      mergeProperties: mergeProperties,
      recommendPropertyKey: activeRecommendKey,
      recommendAccountScope: activeScopeId,
    );

    await reloadRestoredConfigs(
      reloadPreferences: selected.contains(
        LocalBackupCategory.localPreferences,
      ),
      reloadDiscover: selected.contains(LocalBackupCategory.discoverRules),
      reloadRecommend: selected.contains(LocalBackupCategory.recommendStyles),
    );

    final warnings = <String>[];
    var recommendSkipped = false;
    var otherSkipped = 0;
    for (final skippedKey in result.skippedProperties) {
      if (skippedKey == activeRecommendKey) {
        recommendSkipped = true;
        warnings.add('推荐风格未能合并（本地数据异常或超出容量限制），已保留当前本地推荐数据。');
      } else if (skippedKey == activeDiscoveryStateKey) {
        warnings.add('发现状态未能合并，已保留当前本地发现状态。');
      } else {
        otherSkipped++;
      }
    }
    if (!recommendSkipped && recommendMergeWarnings.isNotEmpty) {
      warnings.addAll(recommendMergeWarnings);
    }
    if (otherSkipped > 0) {
      warnings.add('有 $otherSkipped 项配置未能合并，已保留当前本地数据。');
    }
    final refreshNotice = warnings.isEmpty
        ? '恢复完成，已立即重载本地设置与实验室状态，无需重启应用。'
        : '恢复完成，已立即重载本地设置与实验室状态，无需重启应用。\n注意：${warnings.join(' ')}';

    return LocalBackupRestoreResult(
      historyImported: result.imported,
      historyPreserved: result.preserved,
      propertiesReplaced: result.replaced,
      propertiesSkipped: result.skippedProperties.length,
      warnings: List<String>.unmodifiable(warnings),
      refreshNotice: refreshNotice,
    );
  }
}

class LocalBackupPreview {
  final _BackupSnapshot _snapshot;
  final int formatVersion;
  final DateTime createdAt;
  final Map<String, int> counts;
  final String replacementScope;
  final String refreshNotice;

  LocalBackupPreview._({
    required _BackupSnapshot snapshot,
    required this.formatVersion,
    required this.createdAt,
    required this.counts,
    required this.replacementScope,
    required this.refreshNotice,
  }) : _snapshot = snapshot;
}

class LocalBackupRestoreResult {
  final int historyImported;
  final int historyPreserved;
  final int propertiesReplaced;
  final int propertiesSkipped;
  final List<String> warnings;
  final String refreshNotice;

  const LocalBackupRestoreResult({
    required this.historyImported,
    required this.historyPreserved,
    required this.propertiesReplaced,
    this.propertiesSkipped = 0,
    this.warnings = const <String>[],
    required this.refreshNotice,
  });
}

class _BackupHistoryRow {
  final int id;
  final String title;
  final int page;
  final int at;

  const _BackupHistoryRow({
    required this.id,
    required this.title,
    required this.page,
    required this.at,
  });
}

class _BackupSnapshot {
  final int createdAt;
  final List<_BackupHistoryRow> history;
  final Map<String, String> properties;

  const _BackupSnapshot({
    required this.createdAt,
    required this.history,
    required this.properties,
  });
}

String _encodeBackupJson(Map<String, Object?> payload) => jsonEncode(payload);

Object? _decodeBackupJson(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    throw const FormatException('本地备份格式无效，已拒绝读取');
  }
}

_BackupSnapshot _validateBackup(Object? decoded) {
  if (decoded is! Map || decoded.length != 5) {
    throw const FormatException('本地备份结构无效，已拒绝读取');
  }
  const rootKeys = <String>{
    'format',
    'v',
    'createdAt',
    'history',
    'properties',
  };
  if (decoded.keys.any((key) => key is! String || !rootKeys.contains(key))) {
    throw const FormatException('本地备份含未知字段，已拒绝读取');
  }
  if (decoded['format'] != 'wnacg-local-backup' ||
      decoded['v'] != localBackupFormatVersion ||
      decoded['createdAt'] is! int ||
      (decoded['createdAt'] as int) < 0 ||
      decoded['history'] is! List ||
      decoded['properties'] is! Map) {
    throw const FormatException('本地备份版本或结构无效，已拒绝读取');
  }
  final rawHistory = decoded['history'] as List;
  if (rawHistory.length > _maxHistoryRows) {
    throw const FormatException('本地备份阅读历史过大，已拒绝读取');
  }
  final history = <_BackupHistoryRow>[];
  final seenIds = <int>{};
  for (final raw in rawHistory) {
    if (raw is! Map ||
        raw.length != 4 ||
        raw.keys.any(
          (key) =>
              key is! String || !{'id', 'title', 'page', 'at'}.contains(key),
        )) {
      throw const FormatException('本地备份历史记录无效，已拒绝读取');
    }
    final id = raw['id'];
    final title = raw['title'];
    final page = raw['page'];
    final at = raw['at'];
    if (id is! int ||
        id <= 0 ||
        !seenIds.add(id) ||
        title is! String ||
        title.length > _maxHistoryTitleChars ||
        page is! int ||
        page < 0 ||
        at is! int ||
        at < 0) {
      throw const FormatException('本地备份历史记录无效，已拒绝读取');
    }
    history.add(_BackupHistoryRow(id: id, title: title, page: page, at: at));
  }

  final rawProperties = decoded['properties'] as Map;
  if (rawProperties.length > _maxProperties) {
    throw const FormatException('本地备份设置过多，已拒绝读取');
  }
  final properties = <String, String>{};
  for (final entry in rawProperties.entries) {
    if (entry.key is! String ||
        !_allowedProperties.contains(entry.key) ||
        entry.value is! String ||
        (entry.value as String).length > _maxPropertyChars) {
      throw const FormatException('本地备份含未知或危险设置，已拒绝读取');
    }
    final key = entry.key as String;
    final value = entry.value as String;
    if (key == portableRecommendKey) {
      final sanitized = _sanitizeRecommend(value);
      if (sanitized == null) {
        throw const FormatException('本地备份含未知或危险设置，已拒绝读取');
      }
      properties[key] = sanitized;
    } else {
      if (!_isSafePropertyPayload(key, value)) {
        throw const FormatException('本地备份含未知或危险设置，已拒绝读取');
      }
      properties[key] = value;
    }
  }
  return _BackupSnapshot(
    createdAt: decoded['createdAt'] as int,
    history: List<_BackupHistoryRow>.unmodifiable(history),
    properties: Map<String, String>.unmodifiable(properties),
  );
}

bool _isSafePropertyPayload(String key, String value) {
  if (key == portableRecommendKey) {
    return _sanitizeRecommend(value) != null;
  }
  if (!_labJsonProperties.contains(key)) {
    return value.length <= _maxPropertyChars &&
        !value.contains('\u0000') &&
        !value.contains('\uFFFD');
  }
  try {
    final decoded = jsonDecode(value);
    if (decoded is! Map || decoded['v'] != 1) return false;
    if (key == portableShelfKey) {
      final items = decoded['items'];
      if (decoded.keys.any(
            (item) => item is! String || !{'v', 'items'}.contains(item),
          ) ||
          items is! Map ||
          items.length > 10000) {
        return false;
      }
      for (final entry in items.entries) {
        if (entry.key is! String ||
            int.tryParse(entry.key as String) == null ||
            entry.value is! Map ||
            !_safeShelfItem(entry.value as Map)) {
          return false;
        }
      }
      return true;
    }
    if (key == portableListsKey) {
      final lists = decoded['lists'];
      if (decoded.keys.any(
            (item) => item is! String || !{'v', 'lists'}.contains(item),
          ) ||
          lists is! List ||
          lists.length > 100) {
        return false;
      }
      return lists.every(
        (item) =>
            item is Map &&
            item.length == 3 &&
            item.keys.every(
              (field) => {'id', 'name', 'works'}.contains(field),
            ) &&
            item['id'] is String &&
            (item['id'] as String).length <= 100 &&
            item['name'] is String &&
            (item['name'] as String).length <= 80 &&
            item['works'] is String &&
            (item['works'] as String).length <= 550000,
      );
    }
    if (key == _readingListMetaKey) {
      final lists = decoded['lists'];
      if (decoded.keys.any(
            (item) => item is! String || !{'v', 'lists'}.contains(item),
          ) ||
          lists is! Map ||
          lists.length > 100) {
        return false;
      }
      for (final entry in lists.entries) {
        if (entry.key is! String ||
            (entry.key as String).isEmpty ||
            (entry.key as String).length > 128 ||
            entry.value is! Map) {
          return false;
        }
        final listMeta = entry.value as Map;
        if (listMeta.keys.any(
          (field) => field is! String || !{'batch', 'works'}.contains(field),
        )) {
          return false;
        }
        if (listMeta.containsKey('batch')) {
          final batch = listMeta['batch'];
          if (batch is! Map ||
              batch.keys.any(
                (f) => f is! String || !{'at', 'src', 'lbl'}.contains(f),
              )) {
            return false;
          }
          if (batch.containsKey('at') &&
              (batch['at'] is! int || (batch['at'] as int) < 0)) {
            return false;
          }
          if (batch.containsKey('src') &&
              (batch['src'] is! String || (batch['src'] as String).length > 64)) {
            return false;
          }
          if (batch.containsKey('lbl') &&
              (batch['lbl'] is! String ||
                  (batch['lbl'] as String).length > 120)) {
            return false;
          }
        }
        if (listMeta.containsKey('works')) {
          final works = listMeta['works'];
          if (works is! Map || works.length > 10000) {
            return false;
          }
          for (final workEntry in works.entries) {
            if (workEntry.key is! String ||
                (workEntry.key as String).isEmpty ||
                (workEntry.key as String).length > 128 ||
                workEntry.value is! Map) {
              return false;
            }
            final wm = workEntry.value as Map;
            if (wm.keys.any(
              (f) =>
                  f is! String ||
                  !{'c', 'h', 'at', 'p', 't', 'd', 'b'}.contains(f),
            )) {
              return false;
            }
            if (wm.containsKey('c') &&
                (wm['c'] is! String || (wm['c'] as String).length > 1024)) {
              return false;
            }
            if (wm.containsKey('h') &&
                (wm['h'] is! String || (wm['h'] as String).length > 256)) {
              return false;
            }
            if (wm.containsKey('at') &&
                (wm['at'] is! int || (wm['at'] as int) < 0)) {
              return false;
            }
            if (wm.containsKey('p') &&
                (wm['p'] is! int || (wm['p'] as int) < 0)) {
              return false;
            }
            if (wm.containsKey('d') &&
                (wm['d'] is! String || (wm['d'] as String).length > 32)) {
              return false;
            }
            if (wm.containsKey('b') &&
                (wm['b'] is! String || (wm['b'] as String).length > 120)) {
              return false;
            }
            if (wm.containsKey('t')) {
              final tags = wm['t'];
              if (tags is! List ||
                  tags.length > 24 ||
                  !tags.every((tag) => tag is String && tag.length <= 64)) {
                return false;
              }
            }
          }
        }
      }
      return true;
    }
    if (key == portableCreatorWatchKey) {
      final authors = decoded['authors'];
      final hits = decoded['hits'];
      final deletedAuthors = decoded['deletedAuthors'];
      if (decoded.keys.any(
            (item) =>
                item is! String ||
                !{'v', 'authors', 'hits', 'deletedAuthors'}.contains(item),
          ) ||
          authors is! List ||
          authors.length > 40 ||
          (hits != null && (hits is! List || hits.length > 240)) ||
          (deletedAuthors != null &&
              !_isSafeStringStampMap(
                deletedAuthors,
                maxEntries: 200,
                maxKeyChars: 100,
              ))) {
        return false;
      }
      return authors.every(
        (item) =>
            item is Map &&
            item['name'] is String &&
            (item['name'] as String).trim().isNotEmpty &&
            (item['name'] as String).length <= 100 &&
            (!item.containsKey('aliases') ||
                (item['aliases'] is List &&
                    (item['aliases'] as List).length <= 12 &&
                    (item['aliases'] as List).every(
                      (a) => a is String && a.length <= 100,
                    ))) &&
            (!item.containsKey('updatedAt') ||
                (item['updatedAt'] is int && (item['updatedAt'] as int) >= 0)),
      );
    }
    if (key == portableDiscoveryStateKey) {
      return _isSafeDiscoveryStateMap(decoded);
    }
    final rules = decoded['rules'];
    final deletedAt = decoded['deletedAt'];
    if (decoded.keys.any(
          (item) =>
              item is! String || !{'v', 'rules', 'deletedAt'}.contains(item),
        ) ||
        rules is! List ||
        rules.length > 500 ||
        (deletedAt != null &&
            !_isSafeStringStampMap(
              deletedAt,
              maxEntries: 500,
              maxKeyChars: 128,
            ))) {
      return false;
    }
    return rules.every(
      (item) =>
          item is Map &&
          item.length >= 3 &&
          item.keys.every(
            (field) => {
              'id',
              'kind',
              'keyword',
              'note',
              'target',
              'updatedAt',
            }.contains(field),
          ) &&
          item['id'] is String &&
          (item['id'] as String).length <= 128 &&
          item['kind'] is String &&
          {'subscribe', 'exclude', 'keep_exception'}.contains(item['kind']) &&
          item['keyword'] is String &&
          (item['keyword'] as String).length <= 200 &&
          (!item.containsKey('note') || item['note'] is String) &&
          (!item.containsKey('updatedAt') ||
              (item['updatedAt'] is int && (item['updatedAt'] as int) >= 0)) &&
          (!item.containsKey('target') ||
              (item['target'] is String &&
                  {
                    'title',
                    'tag',
                    'uploader',
                    'completed',
                    'work_dislike',
                    'series_dislike',
                  }.contains(item['target']))),
    );
  } on FormatException {
    return false;
  }
}

bool _safeShelfItem(Map item) {
  const fields = <String>{'rl', 'la', 't', 'c', 'tags', 'n', 'at'};
  if (item.keys.any((key) => key is! String || !fields.contains(key))) {
    return false;
  }
  if (item.containsKey('rl') && item['rl'] is! bool) return false;
  if (item.containsKey('la') &&
      (item['la'] is! int || (item['la'] as int) < 0)) {
    return false;
  }
  if (item.containsKey('at') &&
      (item['at'] is! int || (item['at'] as int) < 0)) {
    return false;
  }
  if (item.containsKey('t') &&
      (item['t'] is! String || (item['t'] as String).length > 120)) {
    return false;
  }
  if (item.containsKey('c') &&
      (item['c'] is! String || (item['c'] as String).length > 512)) {
    return false;
  }
  if (item.containsKey('n') &&
      (item['n'] is! String || (item['n'] as String).length > 500)) {
    return false;
  }
  if (item.containsKey('tags')) {
    final tags = item['tags'];
    if (tags is! List ||
        tags.length > 20 ||
        !tags.every((tag) => tag is String && tag.length <= 24)) {
      return false;
    }
  }
  return true;
}

bool _isSafeStringStampMap(
  Object? raw, {
  required int maxEntries,
  required int maxKeyChars,
}) {
  if (raw is! Map || raw.length > maxEntries) {
    return false;
  }
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String ||
        key.trim().isEmpty ||
        key.length > maxKeyChars ||
        value is! int ||
        value <= 0) {
      return false;
    }
  }
  return true;
}

bool _isSafeDiscoveryStateMap(Map decoded) => isValidDiscoveryStateMap(decoded);

String? _mergeDiscoveryStateForRestore(String? currentRaw, String incomingRaw) {
  if (currentRaw == null || currentRaw.trim().isEmpty) return incomingRaw;
  if (currentRaw.length > _maxPropertyChars) return null;
  try {
    final current = jsonDecode(currentRaw);
    final incoming = jsonDecode(incomingRaw);
    if (current is! Map ||
        incoming is! Map ||
        !_isSafeDiscoveryStateMap(current) ||
        !_isSafeDiscoveryStateMap(incoming)) {
      return null;
    }
    final merged = mergeDiscoveryStateMaps(current, incoming);
    final encoded = jsonEncode(merged);
    return encoded.length <= _maxPropertyChars ? encoded : null;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

String? _mergeRecommendForRestore(
  String? currentRaw,
  String incomingRaw, {
  List<String>? warnings,
}) {
  if (currentRaw == null || currentRaw.trim().isEmpty) return incomingRaw;
  if (currentRaw.length > _maxLocalRecommendChars) return null;

  try {
    final current = jsonDecode(currentRaw);
    final incoming = jsonDecode(incomingRaw);
    if (current is! Map ||
        incoming is! Map ||
        (current['v'] != 1 && current['v'] != 2) ||
        (incoming['v'] != 1 && incoming['v'] != 2)) {
      return null;
    }
    if (incoming['v'] == 1) {
      final merged = Map<String, Object?>.from(current);
      merged['enabled'] = incoming['enabled'] == true;
      if (merged['v'] == 1) {
        if (incoming['imp'] is bool) {
          merged['imp'] = incoming['imp'];
        }
        final mergedImported = _mergeBackupImported(
          merged['imported'],
          incoming['imported'],
        );
        if (mergedImported != null) {
          merged['imported'] = mergedImported;
        }
        final mergedFeedback = _mergeBackupFeedback(
          merged['feedback'],
          incoming['feedback'],
        );
        if (mergedFeedback != null) {
          merged['feedback'] = mergedFeedback;
        }
      } else if (merged['v'] == 2 && merged['styles'] is List) {
        final updatedStyles = <Object?>[];
        for (final style in merged['styles'] as List) {
          if (style is Map && style['id'] == 'default') {
            final copy = Map<String, Object?>.from(style);
            if (!copy.containsKey('imp') && incoming['imp'] is bool) {
              copy['imp'] = incoming['imp'];
            }
            final mergedImported = _mergeBackupImported(
              copy['imported'],
              incoming['imported'],
            );
            if (mergedImported != null) {
              copy['imported'] = mergedImported;
            }
            final mergedFeedback = _mergeBackupFeedback(
              copy['feedback'],
              incoming['feedback'],
            );
            if (mergedFeedback != null) {
              copy['feedback'] = mergedFeedback;
            }
            updatedStyles.add(copy);
          } else {
            updatedStyles.add(style);
          }
        }
        merged['styles'] = updatedStyles;
      }
      final encoded = jsonEncode(merged);
      return encoded.length <= _maxLocalRecommendChars ? encoded : null;
    }

    final backupStyles = (incoming['styles'] as List).cast<Map>();
    if (current['v'] == 1) {
      if (current.keys.any(
            (key) => key is! String || !recommendSchemaV1RootKeys.contains(key),
          ) ||
          (current.containsKey('imp') && current['imp'] is! bool)) {
        return null;
      }
      final defaultStyle = <String, Object?>{
        'id': 'default',
        'name': '综合',
        for (final key in const <String>[
          'feedback',
          'folder',
          'imported',
          'imp',
          'at',
        ])
          if (current.containsKey(key)) key: current[key],
      };
      final styles = <Map<String, Object?>>[];
      for (final style in backupStyles) {
        if (style['id'] == 'default') {
          final mergedDefault = Map<String, Object?>.from(defaultStyle);
          if (!mergedDefault.containsKey('imp') && style['imp'] is bool) {
            mergedDefault['imp'] = style['imp'];
          }
          final mergedImported = _mergeBackupImported(
            mergedDefault['imported'],
            style['imported'],
          );
          if (mergedImported != null) {
            mergedDefault['imported'] = mergedImported;
          }
          final mergedFeedback = _mergeBackupFeedback(
            mergedDefault['feedback'],
            style['feedback'],
          );
          if (mergedFeedback != null) {
            mergedDefault['feedback'] = mergedFeedback;
          }
          styles.add(mergedDefault);
        } else {
          styles.add(Map<String, Object?>.from(style));
        }
      }
      final serials = <int>[
        for (final style in styles)
          if ((style['id'] as String).startsWith('s'))
            int.tryParse((style['id'] as String).substring(1)) ?? 0,
      ];
      final merged = <String, Object?>{
        'v': 2,
        'enabled': incoming['enabled'] == true,
        'activeStyleId': incoming['activeStyleId'],
        'seq':
            (serials.isEmpty ? 0 : serials.reduce((a, b) => a > b ? a : b)) + 1,
        if (current.containsKey('at')) 'at': current['at'],
        'styles': styles,
      };
      final encoded = jsonEncode(merged);
      return encoded.length <= _maxLocalRecommendChars ? encoded : null;
    }

    if (current.keys.any(
          (key) => key is! String || !recommendSchemaV2RootKeys.contains(key),
        ) ||
        current['styles'] is! List ||
        (current['styles'] as List).isEmpty ||
        (current['styles'] as List).length > 12) {
      return null;
    }
    final localStyles = (current['styles'] as List).cast<Map>();
    final byId = <String, Map<String, Object?>>{};
    final names = <String, String>{};
    for (final style in localStyles) {
      if (style.keys.any(
            (key) =>
                key is! String || !recommendSchemaV2StyleKeys.contains(key),
          ) ||
          style['id'] is! String ||
          !_validRecommendStyleId(style['id'] as String) ||
          style['name'] is! String ||
          !_validRecommendStyleName(style['name'] as String) ||
          (style.containsKey('imp') && style['imp'] is! bool)) {
        return null;
      }
      final id = style['id'] as String;
      final name = style['name'] as String;
      if (byId.containsKey(id) || names.containsKey(name.toLowerCase())) {
        return null;
      }
      byId[id] = Map<String, Object?>.from(style);
      names[name.toLowerCase()] = id;
    }
    final localWarnings = <String>[];
    var skippedOverCap = false;
    for (final backupStyle in backupStyles) {
      final id = backupStyle['id'] as String;
      final name = backupStyle['name'] as String;
      final local = byId[id];
      if (local != null) {
        if (local['name'] != name) {
          localWarnings.add(
            '推荐风格「$name」与本机同 ID 风格名称不同，已保留本机名称「${local['name']}」并合并其偏好规则。',
          );
        }
        if (!local.containsKey('imp') && backupStyle['imp'] is bool) {
          local['imp'] = backupStyle['imp'];
        }
        final mergedImported = _mergeBackupImported(
          local['imported'],
          backupStyle['imported'],
        );
        if (mergedImported != null) {
          local['imported'] = mergedImported;
        }
        final mergedFeedback = _mergeBackupFeedback(
          local['feedback'],
          backupStyle['feedback'],
        );
        if (mergedFeedback != null) {
          local['feedback'] = mergedFeedback;
        }
        continue;
      }
      final nameOwner = names[name.toLowerCase()];
      if (nameOwner != null && nameOwner != id) {
        localWarnings.add('推荐风格「$name」与本机已有风格重名，已跳过该风格。');
        continue;
      }
      if (byId.length >= 12) {
        if (!skippedOverCap) {
          skippedOverCap = true;
          localWarnings.add('推荐风格已达 12 个上限，已跳过多余的备份风格。');
        }
        continue;
      }
      byId[id] = Map<String, Object?>.from(backupStyle);
      names[name.toLowerCase()] = id;
    }
    final incomingActive = incoming['activeStyleId'] as String;
    final localActive = current['activeStyleId'] is String
        ? current['activeStyleId'] as String
        : '';
    final active = byId.containsKey(incomingActive)
        ? incomingActive
        : (byId.containsKey(localActive) ? localActive : 'default');
    final merged = Map<String, Object?>.from(current)
      ..['enabled'] = incoming['enabled'] == true
      ..['activeStyleId'] = active
      ..['styles'] = byId.values.toList(growable: false);
    var maxSerial = 0;
    for (final id in byId.keys) {
      if (id.startsWith('s')) {
        final serial = int.tryParse(id.substring(1)) ?? 0;
        if (serial > maxSerial) maxSerial = serial;
      }
    }
    final localSeq = current['seq'] is int && (current['seq'] as int) > 0
        ? current['seq'] as int
        : 0;
    final incomingSeq = incoming['seq'] is int && (incoming['seq'] as int) > 0
        ? incoming['seq'] as int
        : 0;
    final minSeq = maxSerial + 1;
    merged['seq'] = <int>[
      localSeq,
      incomingSeq,
      minSeq,
    ].reduce((a, b) => a > b ? a : b);
    final encoded = jsonEncode(merged);
    if (encoded.length > _maxLocalRecommendChars) {
      return null;
    }
    warnings?.addAll(localWarnings);
    return encoded;
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}

const int _maxBackupOrderedTags = 50;
const int _maxBackupExcludedTags = 100;
const int _maxBackupFeedbackPerStyle = 500;

Map<String, Object?>? _sanitizeBackupImported(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  if (raw is! Map) return null;
  for (final key in raw.keys) {
    if (key is! String || (key != 'ord' && key != 'exc' && key != 'at')) {
      return null;
    }
  }
  final ord = _sanitizeBackupTagList(raw['ord'], _maxBackupOrderedTags);
  if (ord == null) return null;
  final exc = _sanitizeBackupTagList(raw['exc'], _maxBackupExcludedTags);
  if (exc == null) return null;
  final rawAt = raw['at'];
  if (rawAt != null && (rawAt is! int || rawAt < 0)) {
    return null;
  }
  final at = rawAt is int ? rawAt : 0;
  if (ord.isEmpty && exc.isEmpty) {
    return const <String, Object?>{};
  }
  return <String, Object?>{
    if (ord.isNotEmpty) 'ord': ord,
    if (exc.isNotEmpty) 'exc': exc,
    if (at > 0) 'at': at,
  };
}

List<String>? _sanitizeBackupTagList(Object? raw, int cap) {
  if (raw == null) return const <String>[];
  if (raw is! List) return null;
  final out = <String>[];
  final seen = <String>{};
  for (final item in raw) {
    if (item is! String) return null;
    final trimmed = item.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 100 ||
        RegExp(r'[\x00-\x1F\x7F-\x9F]').hasMatch(trimmed)) {
      return null;
    }
    if (seen.add(trimmed)) {
      out.add(trimmed);
      if (out.length >= cap) break;
    }
  }
  return out;
}

Map<String, Object?>? _sanitizeBackupFeedback(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  if (raw is! Map) return null;
  final entries = <String, Map<String, Object?>>{};
  for (final entry in raw.entries) {
    if (entry.key is! String) return null;
    final key = entry.key as String;
    final workId = int.tryParse(key);
    if (workId == null || workId <= 0) return null;
    final value = entry.value;
    if (value is! Map) return null;
    for (final k in value.keys) {
      if (k is! String || (k != 'v' && k != 'tags' && k != 'at')) {
        return null;
      }
    }
    final vote = value['v'];
    if (vote != 1 && vote != -1) return null;
    final rawTags = value['tags'];
    if (rawTags is! List) return null;
    final tags = _sanitizeBackupTagList(rawTags, 100);
    if (tags == null) return null;
    if (vote == 1 && tags.isEmpty) return null;
    final rawAt = value['at'];
    if (rawAt != null && (rawAt is! int || rawAt < 0)) return null;
    final at = rawAt is int ? rawAt : 0;
    entries['$workId'] = <String, Object?>{
      'v': vote,
      'tags': tags,
      if (at > 0) 'at': at,
    };
  }
  if (entries.length <= _maxBackupFeedbackPerStyle) {
    return entries;
  }
  final ranked = entries.entries.toList()
    ..sort((a, b) {
      final aAt = a.value['at'] is int ? a.value['at'] as int : 0;
      final bAt = b.value['at'] is int ? b.value['at'] as int : 0;
      final cmp = bAt.compareTo(aAt);
      if (cmp != 0) return cmp;
      return a.key.compareTo(b.key);
    });
  return <String, Object?>{
    for (final entry in ranked.take(_maxBackupFeedbackPerStyle))
      entry.key: entry.value,
  };
}

Map<String, Object?>? _mergeBackupImported(
  Object? localRaw,
  Object? backupRaw,
) {
  final localMap = localRaw is Map ? localRaw : null;
  final backupMap = backupRaw is Map ? backupRaw : null;
  if (localMap == null && backupMap == null) return null;
  List<String> unionTags(Object? a, Object? b, int cap) {
    final out = <String>[];
    final seen = <String>{};
    for (final list in <Object?>[a, b]) {
      if (list is! List) continue;
      for (final item in list) {
        if (item is! String) continue;
        final trimmed = item.trim();
        if (trimmed.isEmpty || !seen.add(trimmed)) continue;
        out.add(trimmed);
        if (out.length >= cap) return out;
      }
    }
    return out;
  }

  final ord = unionTags(
    localMap?['ord'],
    backupMap?['ord'],
    _maxBackupOrderedTags,
  );
  final exc = unionTags(
    localMap?['exc'],
    backupMap?['exc'],
    _maxBackupExcludedTags,
  );
  if (ord.isEmpty && exc.isEmpty) return null;
  final localAt = localMap?['at'] is int ? localMap!['at'] as int : 0;
  final backupAt = backupMap?['at'] is int ? backupMap!['at'] as int : 0;
  final maxAt = localAt > backupAt ? localAt : backupAt;
  return <String, Object?>{
    if (ord.isNotEmpty) 'ord': ord,
    if (exc.isNotEmpty) 'exc': exc,
    if (maxAt > 0) 'at': maxAt,
  };
}

Map<String, Object?>? _mergeBackupFeedback(
  Object? localRaw,
  Object? backupRaw,
) {
  final localMap = localRaw is Map ? localRaw : null;
  final backupMap = backupRaw is Map ? backupRaw : null;
  if (localMap == null && backupMap == null) return null;
  if (backupMap == null || backupMap.isEmpty) {
    return localMap == null
        ? null
        : <String, Object?>{
            for (final entry in localMap.entries)
              entry.key.toString(): entry.value,
          };
  }
  final merged = <String, Object?>{
    if (localMap != null)
      for (final entry in localMap.entries) entry.key.toString(): entry.value,
  };
  for (final entry in backupMap.entries) {
    final key = entry.key.toString();
    final incoming = entry.value;
    if (incoming is! Map) continue;
    final existing = merged[key];
    if (existing == null) {
      merged[key] = Map<String, Object?>.from(incoming);
      continue;
    }
    if (existing is Map) {
      final localAt = existing['at'] is int ? existing['at'] as int : 0;
      final incomingAt = incoming['at'] is int ? incoming['at'] as int : 0;
      if (incomingAt > localAt) {
        merged[key] = Map<String, Object?>.from(incoming);
      }
    }
  }
  if (merged.length <= _maxBackupFeedbackPerStyle) {
    return merged.isEmpty ? null : merged;
  }
  final allCanonical = merged.values.every((v) => v is Map);
  if (!allCanonical) {
    return merged;
  }
  final ranked = merged.entries.toList()
    ..sort((a, b) {
      final aMap = a.value as Map;
      final bMap = b.value as Map;
      final aAt = aMap['at'] is int ? aMap['at'] as int : 0;
      final bAt = bMap['at'] is int ? bMap['at'] as int : 0;
      final cmp = bAt.compareTo(aAt);
      if (cmp != 0) return cmp;
      return a.key.compareTo(b.key);
    });
  return <String, Object?>{
    for (final entry in ranked.take(_maxBackupFeedbackPerStyle))
      entry.key: entry.value,
  };
}

String? _sanitizeRecommend(String raw) {
  try {
    if (raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map ||
        decoded['v'] is! int ||
        (decoded['v'] != 1 && decoded['v'] != 2)) {
      return null;
    }
    final enabled = decoded['enabled'];
    if (enabled != null && enabled is! bool) return null;
    if (decoded['v'] == 1) {
      final imp = decoded['imp'];
      if (imp != null && imp is! bool) return null;
      final imported = _sanitizeBackupImported(decoded['imported']);
      if (imported == null) return null;
      final feedback = _sanitizeBackupFeedback(decoded['feedback']);
      if (feedback == null) return null;
      return jsonEncode(<String, Object?>{
        'v': 1,
        'enabled': enabled == true,
        if (feedback.isNotEmpty) 'feedback': feedback,
        if (imported.isNotEmpty) 'imported': imported,
        if (imp is bool) 'imp': imp,
      });
    }

    final active = decoded['activeStyleId'];
    final styles = decoded['styles'];
    if (active is! String ||
        !_validRecommendStyleId(active) ||
        styles is! List ||
        styles.isEmpty ||
        styles.length > 12) {
      return null;
    }
    final safeStyles = <Map<String, Object?>>[];
    final seenIds = <String>{};
    final seenNames = <String>{};
    var hasDefault = false;
    for (final style in styles) {
      if (style is! Map || style['id'] is! String || style['name'] is! String) {
        return null;
      }
      final imp = style['imp'];
      if (imp != null && imp is! bool) {
        return null;
      }
      final id = style['id'] as String;
      final name = style['name'] as String;
      if (!_validRecommendStyleId(id) ||
          !_validRecommendStyleName(name) ||
          !seenIds.add(id) ||
          !seenNames.add(name.toLowerCase())) {
        return null;
      }
      if (id == 'default') {
        if (name != '综合') return null;
        hasDefault = true;
      }
      final imported = _sanitizeBackupImported(style['imported']);
      if (imported == null) return null;
      final feedback = _sanitizeBackupFeedback(style['feedback']);
      if (feedback == null) return null;
      safeStyles.add(<String, Object?>{
        'id': id,
        'name': name,
        if (feedback.isNotEmpty) 'feedback': feedback,
        if (imported.isNotEmpty) 'imported': imported,
        if (imp is bool) 'imp': imp,
      });
    }
    if (!hasDefault || !seenIds.contains(active)) return null;
    return jsonEncode(<String, Object?>{
      'v': 2,
      'enabled': enabled == true,
      'activeStyleId': active,
      'styles': safeStyles,
    });
  } on FormatException {
    return null;
  }
}

bool _validRecommendStyleId(String id) =>
    id.isNotEmpty &&
    id == id.trim() &&
    id.length <= 64 &&
    !RegExp(r'[\x00-\x1F\x7F-\x9F]').hasMatch(id);

bool _validRecommendStyleName(String name) =>
    name.isNotEmpty &&
    name == name.trim() &&
    name.runes.length <= 24 &&
    !RegExp(r'[\x00-\x1F\x7F-\x9F]').hasMatch(name);

int _countJsonItems(String? raw) {
  if (raw == null) return 0;
  try {
    final value = jsonDecode(raw);
    final items = value is Map ? value['items'] ?? value['lists'] : null;
    return items is List || items is Map ? items.length : 0;
  } on FormatException {
    return 0;
  }
}

int _countDiscoverRules(Map<String, String> properties) {
  var count = 0;
  for (final key in const <String>[
    portableDiscoverUpdatesKey,
    portableDiscoverRankKey,
  ]) {
    final raw = properties[key];
    if (raw == null) continue;
    try {
      final rules = (jsonDecode(raw) as Map)['rules'];
      if (rules is List) count += rules.length;
    } on FormatException {
      // The full preview validator already rejects malformed rule payloads.
    }
  }
  return count;
}

int _countRecommendStyles(String? raw) {
  if (raw == null) return 0;
  try {
    final styles = (jsonDecode(raw) as Map)['styles'];
    return styles is List ? styles.length : 0;
  } on FormatException {
    return 0;
  }
}
