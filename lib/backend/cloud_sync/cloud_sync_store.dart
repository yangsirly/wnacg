import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/storage.dart' as storage;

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
  Future<String?> read(String suffix) async => values[cloudSyncStorageKey(suffix)];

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
  Future<CloudSyncLocalSnapshot> read();
  Future<void> writeProperties(Map<String, String> properties);
  Future<void> writeHistory(List<CloudSyncHistoryRow> history);
}

class MemoryCloudSyncLocalStore implements CloudSyncLocalStore {
  final Map<String, String> properties = <String, String>{};
  final List<CloudSyncHistoryRow> history = <CloudSyncHistoryRow>[];

  @override
  Future<CloudSyncLocalSnapshot> read() async {
    return CloudSyncLocalSnapshot(
      properties: Map<String, String>.from(properties),
      history: List<CloudSyncHistoryRow>.from(history),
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
  Future<CloudSyncLocalSnapshot> read() async {
    final activeScope = _scopeProvider();
    final physicalToLogical = <String, String>{
      for (final logicalKey in cloudSyncReadablePropertyKeys)
        cloudSyncPhysicalPropertyKeyForLogical(
          logicalKey,
          accountScope: activeScope,
        ): logicalKey,
    };
    final rawProperties = await storage.readBackupProperties(
      physicalToLogical.keys.toSet(),
    );
    final properties = <String, String>{
      for (final entry in rawProperties.entries)
        physicalToLogical[entry.key] ?? entry.key: entry.value,
    };
    final history = await storage.readBackupHistory();
    return CloudSyncLocalSnapshot(
      properties: properties,
      history: <CloudSyncHistoryRow>[
        for (final row in history)
          CloudSyncHistoryRow(
            id: row.comicId,
            title: row.title,
            page: row.lastPage,
            at: row.viewedAt,
          ),
      ],
    );
  }

  @override
  Future<void> writeProperties(Map<String, String> properties) async {
    final activeScope = _scopeProvider();
    for (final entry in properties.entries) {
      final physicalKey = cloudSyncPhysicalPropertyKeyForLogical(
        entry.key,
        accountScope: activeScope,
      );
      await storage.writeProperty(physicalKey, entry.value);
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
