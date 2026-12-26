import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/lab/discover/discover_reload.dart'
    show reloadDiscoverAfterExternalStorageWrite;
import 'package:wnacg/lab/recommend/recommend_controller.dart'
    show labTagRecommendController;
import 'package:wnacg/lab/recommend/recommend_store.dart'
    show inspectRecommendPayload, recommendAccountScopeId;

/// Separate from `wnacg.account.session.v1.`, which holds site cookies.
const String cloudSyncSecretPrefix = 'wnacg.cloud_sync.v1.';
const String cloudSyncDataKeyName = 'data_key';
const String cloudSyncWrappedKeyName = 'wrapped_key';
const String cloudSyncTokenName = 'token';

String cloudSyncStorageKey(String suffix) => '$cloudSyncSecretPrefix$suffix';

abstract class CloudSyncSecretStore {
  Future<String?> read(String suffix);
  Future<void> write(String suffix, String value);
  Future<void> delete(String suffix);
}

class MemoryCloudSyncSecretStore implements CloudSyncSecretStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String suffix) async =>
      values[cloudSyncStorageKey(suffix)];

  @override
  Future<void> write(String suffix, String value) async {
    values[cloudSyncStorageKey(suffix)] = value;
  }

  @override
  Future<void> delete(String suffix) async {
    values.remove(cloudSyncStorageKey(suffix));
  }
}

class FlutterCloudSyncSecretStore implements CloudSyncSecretStore {
  FlutterCloudSyncSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String suffix) {
    return _storage.read(key: cloudSyncStorageKey(suffix));
  }

  @override
  Future<void> write(String suffix, String value) {
    return _storage.write(key: cloudSyncStorageKey(suffix), value: value);
  }

  @override
  Future<void> delete(String suffix) {
    return _storage.delete(key: cloudSyncStorageKey(suffix));
  }
}

class CloudSyncLocalSnapshot {
  const CloudSyncLocalSnapshot({
    required this.properties,
    required this.history,
  });

  final Map<String, String> properties;
  final List<CloudSyncHistoryRow> history;
}

abstract class CloudSyncLocalStore {
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets});
  Future<void> writeProperties(Map<String, String> properties);
  Future<void> writeHistory(List<CloudSyncHistoryRow> history);
}

class MemoryCloudSyncLocalStore implements CloudSyncLocalStore {
  final Map<String, String> properties = <String, String>{};
  final List<CloudSyncHistoryRow> history = <CloudSyncHistoryRow>[];

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) async {
    if (buckets == null) {
      return CloudSyncLocalSnapshot(
        properties: Map<String, String>.from(properties),
        history: List<CloudSyncHistoryRow>.from(history),
      );
    }
    final allowedKeys = cloudSyncPropertyKeysForBuckets(buckets);
    final filteredProperties = <String, String>{
      for (final entry in properties.entries)
        if (allowedKeys.contains(entry.key)) entry.key: entry.value,
    };
    final filteredHistory = cloudSyncBucketsNeedHistory(buckets)
        ? List<CloudSyncHistoryRow>.from(history)
        : const <CloudSyncHistoryRow>[];
    return CloudSyncLocalSnapshot(
      properties: filteredProperties,
      history: filteredHistory,
    );
  }

  @override
  Future<void> writeProperties(Map<String, String> values) async {
    properties.addAll(values);
  }

  @override
  Future<void> writeHistory(List<CloudSyncHistoryRow> rows) async {
    final byId = <int, CloudSyncHistoryRow>{
      for (final row in history) row.id: row,
    };
    for (final row in rows) {
      final current = byId[row.id];
      if (current == null || row.at > current.at) {
        byId[row.id] = row;
      }
    }
    history
      ..clear()
      ..addAll(byId.values);
  }
}

class StorageCloudSyncLocalStore implements CloudSyncLocalStore {
  final String? Function() _scopeProvider;

  StorageCloudSyncLocalStore({String? Function()? scopeProvider})
    : _scopeProvider = scopeProvider ?? account.activeAccountScope;

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) async {
    final activeScope = _scopeProvider();
    final logicalKeys = cloudSyncPropertyKeysForBuckets(buckets);
    final properties = <String, String>{};
    if (logicalKeys.isNotEmpty) {
      final physicalToLogical = physicalToLogicalPropertyKeyMap(
        logicalKeys,
        accountScope: activeScope,
      );
      final rawProperties = await storage.readBackupProperties(
        physicalToLogical.keys.toSet(),
      );
      for (final entry in rawProperties.entries) {
        properties[physicalToLogical[entry.key] ?? entry.key] = entry.value;
      }
    }
    final historyRows = cloudSyncBucketsNeedHistory(buckets)
        ? <CloudSyncHistoryRow>[
            for (final row in await storage.readBackupHistory())
              CloudSyncHistoryRow(
                id: row.comicId,
                title: row.title,
                page: row.lastPage,
                at: row.viewedAt,
              ),
          ]
        : const <CloudSyncHistoryRow>[];
    return CloudSyncLocalSnapshot(properties: properties, history: historyRows);
  }

  @override
  Future<void> writeProperties(Map<String, String> properties) async {
    if (properties.isEmpty) {
      return;
    }
    final activeScope = _scopeProvider();
    final activeScopeId = recommendAccountScopeId(activeScope);
    final physicalProperties = <String, String>{};
    ({String physicalKey, String value})? recommendEntry;
    for (final entry in properties.entries) {
      final physicalKey = cloudSyncPhysicalPropertyKeyForLogical(
        entry.key,
        accountScope: activeScope,
      );
      if (entry.key == portableRecommendKey) {
        recommendEntry = (physicalKey: physicalKey, value: entry.value);
      } else {
        physicalProperties[physicalKey] = entry.value;
      }
    }
    final reloadDiscoverEnabledFlag = properties.containsKey(
      portableDiscoverEnabledKey,
    );
    final clearDiscoverFeedRulesFlag =
        properties.containsKey(portableDiscoverUpdatesKey) ||
        properties.containsKey(portableDiscoverRankKey);
    final reloadCreatorWatchFlag = properties.containsKey(
      portableCreatorWatchKey,
    );
    if (physicalProperties.isNotEmpty) {
      await storage.writeProperties(physicalProperties);
    }
    if (reloadDiscoverEnabledFlag ||
        clearDiscoverFeedRulesFlag ||
        reloadCreatorWatchFlag) {
      await reloadDiscoverAfterExternalStorageWrite(
        reloadEnabled: reloadDiscoverEnabledFlag,
        clearFeedRules: clearDiscoverFeedRulesFlag,
        reloadCreatorWatch: reloadCreatorWatchFlag,
      );
    }
    if (recommendEntry != null) {
      final inspection = inspectRecommendPayload(recommendEntry.value);
      if (inspection.issue != null) {
        throw inspection.issue!;
      }
      await storage.writeRecommendPropertyAndSyncFeedback(
        propertyKey: recommendEntry.physicalKey,
        value: recommendEntry.value,
        accountScope: activeScopeId,
      );
      await labTagRecommendController.reloadAfterExternalStorageWrite();
    }
  }

  @override
  Future<void> writeHistory(List<CloudSyncHistoryRow> history) async {
    if (history.isEmpty) {
      return;
    }
    await storage.applyBackup(
      history: <storage.StorageBackupHistoryEntry>[
        for (final row in history)
          storage.StorageBackupHistoryEntry(
            comicId: row.id,
            title: row.title,
            lastPage: row.page,
            viewedAt: row.at,
          ),
      ],
      properties: const <String, String>{},
    );
  }
}

Map<String, Object?> decodeCloudSyncMeta(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return <String, Object?>{'v': 1};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return <String, Object?>{
        for (final entry in decoded.entries) entry.key.toString(): entry.value,
      };
    }
  } on FormatException {
    return <String, Object?>{'v': 1};
  }
  return <String, Object?>{'v': 1};
}
