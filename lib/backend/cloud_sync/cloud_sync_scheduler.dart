import 'package:wnacg/backend/cloud_sync/cloud_sync_activity.dart';

/// Clock and network inputs are injectable so debounce and backoff tests
/// do not wait on real time.
abstract class CloudSyncClock {
  DateTime now();
}

class SystemCloudSyncClock implements CloudSyncClock {
  const SystemCloudSyncClock();

  @override
  DateTime now() => DateTime.now();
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

abstract class CloudSyncConnectivity {
  bool get onWifi;
  bool get lowBattery;
}

class CloudSyncConnectivitySnapshot implements CloudSyncConnectivity {
  const CloudSyncConnectivitySnapshot({
    required this.onWifi,
    this.lowBattery = false,
  });

  @override
  final bool onWifi;

  @override
  final bool lowBattery;
}

const Set<String> cloudSyncLargeBuckets = <String>{
  'history',
  'recommend_folder',
};

/// Debounces local writes, stays silent while a reader is open, backs off
/// after a failure, and holds the two large buckets for unmetered power.
class CloudSyncScheduler {
  CloudSyncScheduler({
    required this.clock,
    required this.connectivity,
    this.debounce = const Duration(seconds: 45),
    this.backoff = const Duration(minutes: 15),
    this.foregroundPullAfter = const Duration(hours: 6),
  });

  final CloudSyncClock clock;
  final CloudSyncConnectivity connectivity;
  final Duration debounce;
  final Duration backoff;
  final Duration foregroundPullAfter;

  final Map<String, DateTime> _dirtyAt = <String, DateTime>{};
  final Map<String, DateTime> _retryNotBefore = <String, DateTime>{};
  bool readerActiveOverride = false;

  bool get readerSilent =>
      readerActiveOverride || CloudSyncActivity.readerActive;

  void noteWrite(String bucket, {DateTime? at}) {
    _dirtyAt[bucket] = at ?? clock.now();
  }

  void noteFailure(String bucket, {DateTime? at}) {
    final now = at ?? clock.now();
    _retryNotBefore[bucket] = now.add(backoff);
  }

  void noteSuccess(String bucket) {
    _dirtyAt.remove(bucket);
    _retryNotBefore.remove(bucket);
  }

  bool allowsUpload(String bucket) {
    if (!cloudSyncLargeBuckets.contains(bucket)) {
      return true;
    }
    return connectivity.onWifi && !connectivity.lowBattery;
  }

  /// Buckets whose debounce has elapsed and which are allowed on this network.
  /// Returns nothing while a reader is active. Pending writes stay queued.
  List<String> dueBuckets({DateTime? now, bool ignoreReader = false}) {
    if (!ignoreReader && readerSilent) {
      return const <String>[];
    }
    final time = now ?? clock.now();
    final due = <String>[];
    for (final entry in _dirtyAt.entries) {
      final retryAt = _retryNotBefore[entry.key];
      if (retryAt != null && time.isBefore(retryAt)) {
        continue;
      }
      if (time.isBefore(entry.value.add(debounce))) {
        continue;
      }
      if (!allowsUpload(entry.key)) {
        continue;
      }
      due.add(entry.key);
    }
    return due;
  }

  bool shouldPull({
    required DateTime? lastSuccess,
    required bool localAhead,
    DateTime? now,
  }) {
    if (localAhead) {
      return true;
    }
    if (lastSuccess == null) {
      return false;
    }
    final time = now ?? clock.now();
    return !time.isBefore(lastSuccess.add(foregroundPullAfter));
  }
}
