import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_binding.dart'
    show handleCloudSyncAccountSessionChanged;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/serial_async_queue.dart';

import '../discover/creator_watch.dart' show creatorWatchController;
import '../discover/feed_exclusions.dart' show discoverFeedRuleCache;
import 'folder_analysis_task.dart' show folderAnalysisTaskStore;
import 'recommend_controller.dart' show labTagRecommendController;
import 'recommend_models.dart';
import 'recommend_store.dart';

/// Optional capability on an OfficialFolderSource. The account owner may supply
/// a stable verified account/site scope. The value is hashed before persistence;
/// it must never be a cookie, URL, credential, or display field. Return null
/// when unverified or logged out. Rotate it on account-data reset.
abstract class FolderTagCheckpointScopeSource {
  String? get verifiedFolderTagCheckpointScope;
}

const String folderTagCheckpointPropertyPrefix = 'lab_folder_tags_v52';
const String _folderTagCheckpointScopeProperty =
    '${folderTagCheckpointPropertyPrefix}_scope';
const int folderTagCheckpointBatchSize = 16;
const int _bucketCount = 32;
const int _bucketByteLimit = 64 * 1024;
const int _bucketEntryLimit = 4096;
const int _maxAgeMs = 7 * 24 * 60 * 60 * 1000;
final RegExp _opaqueId = RegExp(r'^[0-9a-f]{64}$');

String? _newCheckpointScope() {
  try {
    final random = Random.secure();
    return List<String>.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  } catch (_) {
    return null;
  }
}

String? folderTagCheckpointScopeKey({
  required String? verifiedAccountSiteScope,
  required String styleId,
  required int folderId,
  required int? maxBooks,
}) {
  if (verifiedAccountSiteScope == null ||
      verifiedAccountSiteScope.trim().isEmpty ||
      styleId.isEmpty ||
      styleId.length > 64 ||
      folderId < 0 ||
      (maxBooks != null && (maxBooks < 1 || maxBooks > maxWholeFolderWorks))) {
    return null;
  }
  // Only this composite digest is persisted, never raw identity/site data.
  return sha256
      .convert(
        utf8.encode(
          jsonEncode(<Object?>[
            verifiedAccountSiteScope,
            styleId,
            folderId,
            maxBooks,
          ]),
        ),
      )
      .toString();
}

// Detect card edits/re-additions without persisting titles, covers or URLs.
String _revision(ComicSimple comic) => sha256
    .convert(
      utf8.encode(
        jsonEncode(<Object?>[
          comic.id,
          comic.title,
          comic.favouriteId,
          comic.favouriteRecordId,
          comic.listedDate?.millisecondsSinceEpoch,
        ]),
      ),
    )
    .toString();

class _TagEntry {
  final int id;
  final String revision;
  final int at;
  final List<String> tags;

  const _TagEntry(this.id, this.revision, this.at, this.tags);

  int get bytes => 128 + estimateRecommendFetchedTagEntryBytes(id, tags);
  List<Object?> toJson() => <Object?>[id, revision, at, tags];
}

/// A single latest scope, in 32 bounded properties rows (at most 2 MiB plus
/// envelope overhead). Only dirty buckets are written, every 16 successful
/// fetches and explicitly on exit. No timers, eager reads or background work.
/// Oldest entries in a full bucket are evicted; eviction only causes refetch.
/// The app-storage owner must call [clear] on logout/reset, using this SAME
/// instance so an in-flight write is drained before clearing.
class FolderTagCheckpointStore {
  final RecommendKvStore _kv;
  final SerialAsyncQueue _queue = SerialAsyncQueue();
  int _generation = 0;
  bool _sessionResetFailed = false;

  FolderTagCheckpointStore({RecommendKvStore? kv})
    : _kv = kv ?? const StorageRecommendKvStore();

  Future<Map<String, String>> _readMany(Iterable<String> keys) async {
    final keyList = keys.toList(growable: false);
    if (keyList.isEmpty) {
      return <String, String>{};
    }
    final kv = _kv;
    if (kv is BatchRecommendKvStore) {
      return kv.readBatch(keyList);
    }
    final result = <String, String>{};
    for (final key in keyList) {
      final value = await kv.read(key);
      if (value.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  Future<void> _writeMany(Map<String, String> entries) async {
    if (entries.isEmpty) {
      return;
    }
    final kv = _kv;
    if (kv is BatchRecommendKvStore) {
      await kv.writeBatch(entries);
      return;
    }
    for (final entry in entries.entries) {
      await kv.write(entry.key, entry.value);
    }
  }

  Future<void> resetSession() {
    _generation++;
    _sessionResetFailed = false;
    return _queue.run(() async {
      try {
        final scope = _newCheckpointScope();
        final entries = <String, String>{
          folderTagCheckpointPropertyPrefix: '',
          for (var bucket = 0; bucket < _bucketCount; bucket++)
            _bucketKey(bucket): '',
          _folderTagCheckpointScopeProperty: scope ?? '',
        };
        await _writeMany(entries);
      } catch (_) {
        _sessionResetFailed = true;
        rethrow;
      }
    });
  }

  Future<void> clear() => resetSession();

  Future<FolderTagCheckpoint> open({
    required String scopeKey,
    required void Function() checkScope,
    required int Function() nowMs,
  }) => _queue.run(() async {
    if (!_opaqueId.hasMatch(scopeKey)) {
      throw ArgumentError('Invalid opaque checkpoint scope');
    }
    checkScope();
    final generation = _generation;
    // A failed explicit reset disables disk reuse for this process. Browsing
    // and scanning still work; no account/credential reads are needed here.
    if (_sessionResetFailed) {
      return FolderTagCheckpoint._(this, scopeKey, nowMs, generation, false);
    }
    final meta = await _readMany(const <String>[
      _folderTagCheckpointScopeProperty,
      folderTagCheckpointPropertyPrefix,
    ]);
    checkScope();
    if (generation != _generation) {
      throw StateError('Checkpoint session changed');
    }
    var nonce = meta[_folderTagCheckpointScopeProperty] ?? '';
    var active = meta[folderTagCheckpointPropertyPrefix] ?? '';
    if (!_opaqueId.hasMatch(nonce)) {
      final created = _newCheckpointScope();
      if (created == null) {
        return FolderTagCheckpoint._(this, scopeKey, nowMs, generation, false);
      }
      await _kv.write(_folderTagCheckpointScopeProperty, created);
      nonce = created;
      active = '';
    }
    checkScope();
    if (generation != _generation) {
      throw StateError('Checkpoint session changed');
    }
    final localScopeKey = sha256
        .convert(utf8.encode('$nonce|$scopeKey'))
        .toString();
    final checkpoint = FolderTagCheckpoint._(
      this,
      localScopeKey,
      nowMs,
      generation,
      true,
    );
    if (active != localScopeKey) return checkpoint;
    final bucketValues = await _readMany(<String>[
      for (var bucket = 0; bucket < _bucketCount; bucket++) _bucketKey(bucket),
    ]);
    checkScope();
    if (generation != _generation) {
      throw StateError('Checkpoint session changed');
    }
    final now = nowMs();
    for (var bucket = 0; bucket < _bucketCount; bucket++) {
      checkScope();
      final raw = bucketValues[_bucketKey(bucket)] ?? '';
      // Length first: never parse an unbounded/corrupt stored payload.
      if (raw.isEmpty || raw.length > _bucketByteLimit) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map ||
            decoded['s'] != localScopeKey ||
            decoded['v'] != 1 ||
            decoded['e'] is! List) {
          continue;
        }
        final entries = decoded['e'] as List;
        if (entries.length > _bucketEntryLimit) continue;
        var bytes = 128;
        final retained = <int, _TagEntry>{};
        for (final value in entries) {
          if (value is! List || value.length != 4) continue;
          final id = value[0];
          final revision = value[1];
          final at = value[2];
          final tags = value[3];
          if (id is! int ||
              id <= 0 ||
              id % _bucketCount != bucket ||
              revision is! String ||
              !_opaqueId.hasMatch(revision) ||
              at is! int ||
              at <= 0 ||
              at > now ||
              now - at >= _maxAgeMs ||
              tags is! List ||
              tags.isEmpty ||
              tags.length > 64 ||
              tags.any((tag) => tag is! String || tag.length > 256)) {
            continue;
          }
          final normalized = _safeTags(tags.cast<String>());
          if (normalized.isEmpty || retained.containsKey(id)) continue;
          final entry = _TagEntry(id, revision, at, normalized);
          bytes += entry.bytes;
          if (bytes > _bucketByteLimit) break;
          retained[id] = entry;
        }
        checkpoint._buckets[bucket] = retained;
      } on FormatException {
        // Disposable cache corruption never invalidates successful results.
      }
    }
    return checkpoint;
  });

  static String _bucketKey(int bucket) =>
      '${folderTagCheckpointPropertyPrefix}_$bucket';

  Future<void> _save(
    FolderTagCheckpoint checkpoint,
    void Function() checkScope,
  ) => _queue.run(() async {
    void checkCurrent() {
      checkScope();
      if (checkpoint._generation != _generation) {
        throw StateError('Checkpoint session changed');
      }
    }

    checkCurrent();
    if (!checkpoint._persistent || _sessionResetFailed) return;
    final dirtyBuckets = checkpoint._dirty.toList(growable: false);
    if (dirtyBuckets.isEmpty) {
      checkpoint._pending = 0;
      return;
    }
    final entries = <String, String>{
      folderTagCheckpointPropertyPrefix: checkpoint.scopeKey,
    };
    for (final bucket in dirtyBuckets) {
      checkCurrent();
      final payload = jsonEncode(<String, Object?>{
        'v': 1,
        's': checkpoint.scopeKey,
        'e': checkpoint._buckets[bucket]!.values
            .map((entry) => entry.toJson())
            .toList(),
      });
      // Accounting is conservative, including non-ASCII JSON string bytes.
      if (utf8.encode(payload).length > _bucketByteLimit) {
        throw StateError('Checkpoint bucket exceeds byte limit');
      }
      entries[_bucketKey(bucket)] = payload;
    }
    checkCurrent();
    await _writeMany(entries);
    checkpoint._dirty.removeAll(dirtyBuckets);
    checkpoint._pending = 0;
    checkScope();
  });
}

List<String> _safeTags(Iterable<String> tags) => normalizeRecommendTagList(
  tags.where(
    (tag) => !tag.contains('://') && !tag.toLowerCase().startsWith('www.'),
  ),
);

class FolderTagCheckpoint {
  final FolderTagCheckpointStore _store;
  final String scopeKey;
  final int Function() _nowMs;
  final int _generation;
  final bool _persistent;
  final Map<int, Map<int, _TagEntry>> _buckets = <int, Map<int, _TagEntry>>{};
  final Map<int, String> _revisions = <int, String>{};
  final Set<int> _dirty = <int>{};
  int _pending = 0;

  FolderTagCheckpoint._(
    this._store,
    this.scopeKey,
    this._nowMs,
    this._generation,
    this._persistent,
  );

  /// Called only for cards found in freshly validated pages of this scan.
  /// Removed works never enter the result; new/reordered cards follow the
  /// website's current order and recent-N cutoff, not an old page cursor.
  List<String>? lookup(ComicSimple comic) {
    final revision = _revision(comic);
    _revisions[comic.id] = revision;
    final entry = _buckets[comic.id % _bucketCount]?[comic.id];
    final now = _nowMs();
    if (entry == null ||
        entry.revision != revision ||
        entry.at > now ||
        now - entry.at >= _maxAgeMs) {
      return null;
    }
    return entry.tags;
  }

  Future<void> record(
    int id,
    List<String> tags, {
    required void Function() checkScope,
  }) async {
    checkScope();
    final revision = _revisions[id];
    final normalized = _safeTags(tags);
    final now = _nowMs();
    if (revision == null || normalized.isEmpty || now <= 0) {
      return;
    }
    final bucket = id % _bucketCount;
    final entries = _buckets.putIfAbsent(bucket, () => <int, _TagEntry>{});
    entries.remove(id);
    entries[id] = _TagEntry(id, revision, now, normalized);
    var bytes = 128;
    for (final entry in entries.values) {
      bytes += entry.bytes;
    }
    while (entries.length > _bucketEntryLimit || bytes > _bucketByteLimit) {
      bytes -= entries.remove(entries.keys.first)!.bytes;
    }
    _dirty.add(bucket);
    _pending++;
    if (_pending >= folderTagCheckpointBatchSize) {
      await flush(checkScope: checkScope);
    }
  }

  Future<void> flush({required void Function() checkScope}) async {
    if (_dirty.isEmpty) return;
    checkScope();
    await _store._save(this, checkScope);
  }
}

/// Registers only callbacks; no storage I/O occurs until login verification or
/// an explicit cache reset. The nonce is app-local and never derived from the
/// credential, nickname, URL, or cookie.
void registerFolderTagCheckpointAccountHooks() {
  account.registerSessionCheckpointInvalidator(
    folderTagCheckpointStore.resetSession,
  );
  account.addScopedSessionCheckpointInvalidator((
    previousScope,
    nextScope,
  ) async {
    final outgoingScopeId = recommendAccountScopeId(previousScope);
    final incomingScopeId = recommendAccountScopeId(nextScope);
    if (outgoingScopeId != recommendGuestAccountScope &&
        incomingScopeId == recommendGuestAccountScope) {
      await folderAnalysisTaskStore.clearScope(previousScope);
    }
  }, key: 'folder_analysis_task');
  account.addScopedSessionCheckpointInvalidator(
    (previousScope, nextScope) =>
        labTagRecommendController.handleAccountSessionChanged(
          nextScope: nextScope,
          useExplicitNextScope: true,
        ),
    key: 'recommend_controller',
  );
  account.addSessionCheckpointInvalidator(
    () async => discoverFeedRuleCache.clear(),
    key: 'discover_feed_rule_cache',
  );
  account.addSessionCheckpointInvalidator(
    creatorWatchController.handleAccountSessionChanged,
    key: 'creator_watch',
  );
  account.addScopedSessionCheckpointInvalidator(
    handleCloudSyncAccountSessionChanged,
    key: 'cloud_sync',
  );
}

final FolderTagCheckpointStore folderTagCheckpointStore =
    FolderTagCheckpointStore();
