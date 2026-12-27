import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';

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

class MemoryCloudSyncLocalStore implements CloudSyncLocalStore {
  final Map<String, String> properties = <String, String>{};
  final List<CloudSyncHistoryRow> history = <CloudSyncHistoryRow>[];

  @override
  Future<String?> readDeviceMeta() async => properties[cloudSyncDeviceMetaKey];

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

class ManualCloudSyncClock implements CloudSyncClock {
  ManualCloudSyncClock(DateTime start) : current = start;

  DateTime current;

  @override
  DateTime now() => current;

  void advance(Duration duration) {
    current = current.add(duration);
  }
}
