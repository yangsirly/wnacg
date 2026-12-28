import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/history.dart'
    show notifyHistoryChangedAfterExternalWrite;
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/configs/config_reload.dart' show reloadRestoredConfigs;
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

/// Namespaces a Cloud Sync secret suffix under [accountScope] when present.
String cloudSyncScopedSecretSuffix(String suffix, {String? accountScope}) {
  final trimmed = accountScope?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    return suffix;
  }
  return '$trimmed.$suffix';
}

abstract class CloudSyncSecretStore {
  Future<String?> read(String suffix);
  Future<void> write(String suffix, String value);
  Future<void> delete(String suffix);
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
  Future<String?> readDeviceMeta();
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets});
  Future<void> writeProperties(
    Map<String, String> properties, {
    String? expectedAccountScope,
  });
  Future<void> writeHistory(
    List<CloudSyncHistoryRow> history, {
    String? expectedAccountScope,
  });
}

class StorageCloudSyncLocalStore implements CloudSyncLocalStore {
  final String? Function() _scopeProvider;

  StorageCloudSyncLocalStore({String? Function()? scopeProvider})
    : _scopeProvider = scopeProvider ?? account.activeAccountScope;

  @override
  Future<String?> readDeviceMeta() async {
    final activeScope = _scopeProvider();
    final physicalKey = cloudSyncPhysicalPropertyKeyForLogical(
      cloudSyncDeviceMetaKey,
      accountScope: activeScope,
    );
    final value = await storage.readProperty(physicalKey);
    if (value.trim().isNotEmpty) {
      return value;
    }
    final trimmedScope = activeScope?.trim();
    if (trimmedScope != null &&
        trimmedScope.isNotEmpty &&
        physicalKey != cloudSyncDeviceMetaKey) {
      final legacyMeta = await storage.readProperty(cloudSyncDeviceMetaKey);
      if (legacyMeta.trim().isNotEmpty) {
        await storage.runWithSuppressedCloudSyncWriteNotifications(() async {
          await storage.writeProperties(<String, String>{
            physicalKey: legacyMeta,
            cloudSyncDeviceMetaKey: '',
          });
        });
        return legacyMeta;
      }
    }
    return value.isEmpty ? null : value;
  }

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
      final trimmedScope = activeScope?.trim();
      if (trimmedScope != null &&
          trimmedScope.isNotEmpty &&
          logicalKeys.contains(cloudSyncDeviceMetaKey) &&
          (properties[cloudSyncDeviceMetaKey] ?? '').trim().isEmpty) {
        final legacyMeta = await storage.readProperty(cloudSyncDeviceMetaKey);
        if (legacyMeta.trim().isNotEmpty) {
          final scopedMetaKey = cloudSyncPhysicalPropertyKeyForLogical(
            cloudSyncDeviceMetaKey,
            accountScope: trimmedScope,
          );
          if (scopedMetaKey != cloudSyncDeviceMetaKey) {
            await storage.runWithSuppressedCloudSyncWriteNotifications(
              () async {
                await storage.writeProperties(<String, String>{
                  scopedMetaKey: legacyMeta,
                  cloudSyncDeviceMetaKey: '',
                });
              },
            );
          }
          properties[cloudSyncDeviceMetaKey] = legacyMeta;
        }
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

  bool _matchesExpectedScope(
    String? expectedAccountScope,
    String? activeScope,
  ) {
    if (expectedAccountScope == null) {
      return true;
    }
    return recommendAccountScopeId(expectedAccountScope) ==
        recommendAccountScopeId(activeScope);
  }

  @override
  Future<void> writeProperties(
    Map<String, String> properties, {
    String? expectedAccountScope,
  }) async {
    if (properties.isEmpty) {
      return;
    }
    final activeScope = _scopeProvider();
    if (!_matchesExpectedScope(expectedAccountScope, activeScope)) {
      return;
    }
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
    final reloadDiscoverFeedExclusionsFlag = properties.containsKey(
      portableDiscoverFeedExclusionsEnabledKey,
    );
    final clearDiscoverFeedRulesFlag =
        properties.containsKey(portableDiscoverUpdatesKey) ||
        properties.containsKey(portableDiscoverRankKey);
    final reloadCreatorWatchFlag = properties.containsKey(
      portableCreatorWatchKey,
    );
    final reloadDiscoveryStateFlag = properties.containsKey(
      portableDiscoveryStateKey,
    );
    final reloadPreferencesFlag = properties.keys.any(
      (key) =>
          portableSettingsKeys.contains(key) || portableThemeKeys.contains(key),
    );
    if (physicalProperties.isNotEmpty) {
      await storage.runWithSuppressedCloudSyncWriteNotifications(
        () => storage.writeProperties(physicalProperties),
      );
      if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
        return;
      }
    }
    if (reloadDiscoverEnabledFlag ||
        reloadDiscoverFeedExclusionsFlag ||
        clearDiscoverFeedRulesFlag ||
        reloadCreatorWatchFlag ||
        reloadDiscoveryStateFlag) {
      await reloadDiscoverAfterExternalStorageWrite(
        reloadEnabled: reloadDiscoverEnabledFlag,
        reloadFeedExclusions: reloadDiscoverFeedExclusionsFlag,
        clearFeedRules: clearDiscoverFeedRulesFlag,
        reloadCreatorWatch: reloadCreatorWatchFlag,
        reloadDiscoveryState: reloadDiscoveryStateFlag,
      );
      if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
        return;
      }
    }
    if (reloadPreferencesFlag) {
      await reloadRestoredConfigs(
        reloadPreferences: true,
        reloadDiscover: false,
        reloadRecommend: false,
      );
      if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
        return;
      }
    }
    if (recommendEntry != null) {
      final inspection = inspectRecommendPayload(recommendEntry.value);
      if (inspection.issue != null) {
        throw inspection.issue!;
      }
      if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
        return;
      }
      await storage.runWithSuppressedCloudSyncWriteNotifications(
        () => storage.writeRecommendPropertyAndSyncFeedback(
          propertyKey: recommendEntry!.physicalKey,
          value: recommendEntry.value,
          accountScope: activeScopeId,
        ),
      );
      if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
        return;
      }
      await labTagRecommendController.reloadAfterExternalStorageWrite();
    }
  }

  @override
  Future<void> writeHistory(
    List<CloudSyncHistoryRow> history, {
    String? expectedAccountScope,
  }) async {
    if (history.isEmpty) {
      return;
    }
    if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
      return;
    }
    final result = await storage.runWithSuppressedCloudSyncWriteNotifications(
      () => storage.applyBackup(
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
      ),
    );
    if (!_matchesExpectedScope(expectedAccountScope, _scopeProvider())) {
      return;
    }
    if (result.imported > 0) {
      notifyHistoryChangedAfterExternalWrite();
      try {
        await labTagRecommendController.reloadAfterExternalStorageWrite();
      } catch (error) {
        debugPrint(
          'Live recommend reload after history sync failed: '
          '${error.runtimeType}',
        );
      }
    }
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
