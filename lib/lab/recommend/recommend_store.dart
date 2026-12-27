import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/serial_async_queue.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/shelf/shelf_models.dart'
    show maxShelfTagLength, maxShelfTagsPerItem;

import 'recommend_models.dart';
import 'tag_engine.dart';

/// Independent SQLite `properties` KV key for the opt-in reading preference
/// experiment. Strictly isolated from `lab_shelf_markers_v1`.
const String labTagRecommendPropertyKey = 'lab_tag_recommend_v1';

/// Isolated scope identifier used when logged out (guest mode).
const String recommendGuestAccountScope = 'guest';

/// Property key prefix recording that a legacy v1.2.0 origin-scoped
/// [RecommendStore] payload has been claimed by a specific v1.3.0 account scope.
const String recommendLegacyOriginClaimedKeyPrefix =
    'recommend_legacy_origin_claimed_v1_';

/// Independent property key prefix recording that legacy v1.2.0 feedback
/// records (from both KV payload and SQLite `recommend_feedback`) have been
/// losslessly merged into a v1.3.x account scope.
///
/// Separate from [recommendLegacyOriginClaimedKeyPrefix] so users who already
/// upgraded through v1.3.0–v1.3.2 (where the v1 claim marker is already set)
/// still recover any missed feedback records on the next launch.
const String recommendLegacyFeedbackRecoveredKeyPrefix =
    'recommend_legacy_feedback_recovered_v2_';

/// Per-account KV property key prefix storing bounded tombstones for retracted
/// explicit feedback votes and deleted styles so v2 legacy recovery does not
/// resurrect intentionally removed items.
const String recommendTombstonesKeyPrefix = 'recommend_tombstones_v1_';

const int _maxRecommendTombstoneWorkIdsPerStyle = 500;
const int _maxRecommendTombstoneStyles = 64;

/// Computes the legacy v1.2.0 origin-based `RecommendStore` scope ID
/// (`sha256(sha256(canonicalOrigin))`) for an HTTPS [origin].
String recommendLegacyOriginScopeId(String origin) {
  final originHash = sha256.convert(utf8.encode(origin)).toString();
  return recommendAccountScopeId(originHash);
}

/// Returns candidate v1.2.0 origin-based scope IDs derived from the active
/// host (first), active presets, and retired preset hosts.
List<String> defaultLegacyRecommendOriginScopes() {
  final origins = <String>{
    ...host_config.presetHostMap.keys,
    ...host_config.retiredPresetHosts,
  };
  final ordered = <String>[];
  try {
    final normalized = host_config.normalizeValidHttpsHost(host_config.host);
    if (normalized != null) {
      ordered.add(normalized);
    }
  } catch (_) {
    // Late `host_config.host` may be uninitialized in headless unit tests.
  }
  for (final origin in origins) {
    if (!ordered.contains(origin)) {
      ordered.add(origin);
    }
  }
  return ordered
      .map(recommendLegacyOriginScopeId)
      .toSet()
      .toList(growable: false);
}

/// Returns `'guest'` when [verifiedAccountScope] is null/blank, or its
/// SHA-256 hex digest when verified. Never returns raw scope strings, cookies,
/// nicknames, or URLs.
String recommendAccountScopeId(String? verifiedAccountScope) {
  final trimmed = verifiedAccountScope?.trim() ?? '';
  if (trimmed.isEmpty) {
    return recommendGuestAccountScope;
  }
  return sha256.convert(utf8.encode(trimmed)).toString();
}

/// Derives the per-account `properties` KV key for [RecommendStore].
///
/// Guest/unscoped callers use [labTagRecommendPropertyKey] so existing
/// single-scope storage and local backups keep working, while verified
/// logged-in accounts always use an isolated hashed key and never auto-migrate
/// legacy unscoped data.
String recommendStorageKeyForScope(String? verifiedAccountScope) {
  final scopeId = recommendAccountScopeId(verifiedAccountScope);
  if (scopeId == recommendGuestAccountScope) {
    return labTagRecommendPropertyKey;
  }
  return '${labTagRecommendPropertyKey}_$scopeId';
}

const int _schemaVersion = 1;
const int _schemaVersionStyles = 2;

/// Cold parses at or above this payload size run in a one-shot isolate so
/// large multi-style values do not block the UI thread.
const int _largePayloadComputeThreshold = 128 * 1024;

/// Canonical schema key contract for `lab_tag_recommend_v1` payloads shared
/// across [RecommendStore], local backup, and cloud sync.
const Set<String> recommendSchemaV1RootKeys = <String>{
  'v',
  'enabled',
  'feedback',
  'folder',
  'imported',
  'imp',
  'at',
};

/// Canonical v2 root schema key contract for `lab_tag_recommend_v1` payloads.
const Set<String> recommendSchemaV2RootKeys = <String>{
  'v',
  'enabled',
  'activeStyleId',
  'styles',
  'at',
  'rev',
  'seq',
};

/// Canonical v2 style entry schema key contract for `lab_tag_recommend_v1`.
const Set<String> recommendSchemaV2StyleKeys = <String>{
  'id',
  'name',
  'feedback',
  'folder',
  'imported',
  'imp',
  'at',
};

const Set<String> _knownRootKeys = recommendSchemaV1RootKeys;
const Set<String> _knownRootKeysV2 = recommendSchemaV2RootKeys;
const Set<String> _knownStyleKeys = recommendSchemaV2StyleKeys;
const Set<String> _knownFeedbackKeys = <String>{'v', 'tags', 'at'};
const Set<String> _knownFolderKeys = <String>{
  'fid',
  'name',
  'ids',
  'uids',
  'miss',
  'fp',
  'mp',
  'at',
  'whole',
  'lim',
  'ftags',
};
const Set<String> _knownImportedKeys = <String>{'ord', 'exc', 'at'};

/// Category of local preference KV payload corruption or incompatibility.
enum RecommendStorageErrorKind {
  corruptJson,
  invalidStructure,
  unsupportedVersion,
  partialCorruption,
}

/// Explicit exception raised when `lab_tag_recommend_v1` is corrupted or uses
/// an unsupported schema version.
class RecommendStorageException implements Exception {
  final RecommendStorageErrorKind kind;
  final String detail;
  final Object? foundVersion;
  final int corruptedEntryCount;

  const RecommendStorageException({
    required this.kind,
    required this.detail,
    this.foundVersion,
    this.corruptedEntryCount = 0,
  });

  String get userMessage {
    switch (kind) {
      case RecommendStorageErrorKind.corruptJson:
        return '阅读偏好本地数据损坏，已保护原数据并阻止覆盖写入';
      case RecommendStorageErrorKind.invalidStructure:
        return '阅读偏好本地数据格式异常，已保护原数据并阻止覆盖写入';
      case RecommendStorageErrorKind.unsupportedVersion:
        final ver = foundVersion == null ? '' : '（v=$foundVersion）';
        return '阅读偏好本地数据版本不受支持$ver，已保护原数据并阻止覆盖写入';
      case RecommendStorageErrorKind.partialCorruption:
        final suffix = corruptedEntryCount > 0
            ? '（$corruptedEntryCount 条异常）'
            : '';
        return '阅读偏好本地数据存在部分异常$suffix，已保护原数据并阻止覆盖写入';
    }
  }

  @override
  String toString() => 'RecommendStorageException(${kind.name}): $detail';
}

/// Result of inspecting the raw KV payload without modifying it.
class RecommendStateInspection {
  final RecommendStoredState state;
  final RecommendStorageException? issue;

  const RecommendStateInspection({required this.state, required this.issue});

  bool get isHealthy => issue == null;
}

/// Minimal key-value interface backed by the app's existing `properties` table.
abstract class RecommendKvStore {
  Future<String> read(String key);
  Future<void> write(String key, String value);
}

/// Optional batched key-value interface for multi-key reads and transactional
/// multi-key writes against `properties`.
abstract class BatchRecommendKvStore implements RecommendKvStore {
  Future<Map<String, String>> readBatch(Iterable<String> keys);
  Future<void> writeBatch(Map<String, String> entries);
}

/// Default KV implementation using `lib/backend/storage.dart`.
class StorageRecommendKvStore implements BatchRecommendKvStore {
  const StorageRecommendKvStore();

  @override
  Future<String> read(String key) => storage.readProperty(key);

  @override
  Future<void> write(String key, String value) =>
      storage.writeProperty(key, value);

  @override
  Future<Map<String, String>> readBatch(Iterable<String> keys) =>
      storage.readProperties(keys);

  @override
  Future<void> writeBatch(Map<String, String> entries) =>
      storage.writeProperties(entries);
}

/// Result of a serialized explicit feedback mutation, carrying previous state
/// for deterministic, race-safe undo.
class RecommendFeedbackMutationResult {
  final int workId;
  final RecommendFeedbackEntry? previousEntry;
  final RecommendFeedbackEntry? currentEntry;
  final RecommendStoredState state;

  const RecommendFeedbackMutationResult({
    required this.workId,
    required this.previousEntry,
    required this.currentEntry,
    required this.state,
  });
}

/// Persists opt-in reading preference state in an account-scoped KV key
/// (plus indexed SQLite tables when backed by [StorageRecommendKvStore]),
/// serialized via a FIFO queue and protected against silent overwrite on
/// corrupt payloads.
class RecommendStore {
  final RecommendKvStore _kv;
  final int Function() _nowMs;
  final String? Function()? _scopeProvider;
  final List<String> Function()? _legacyOriginScopesProvider;

  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  String? _cachedRaw;
  String? _cachedStorageKey;
  Database? _cachedDb;
  int _cachedFeedbackSyncEpoch = -1;
  RecommendStoredState? _cachedState;
  bool _cachedStateIsCanonical = false;
  Database? _legacyCheckedDb;
  final Set<String> _legacyCheckedScopes = <String>{};

  RecommendStore({
    RecommendKvStore? kv,
    int Function()? nowMs,
    String? Function()? scopeProvider,
    List<String> Function()? legacyOriginScopesProvider,
  }) : _kv = kv ?? const StorageRecommendKvStore(),
       _nowMs = nowMs ?? _defaultNowMs,
       _scopeProvider = scopeProvider,
       _legacyOriginScopesProvider =
           legacyOriginScopesProvider ??
           ((kv == null || kv is StorageRecommendKvStore)
               ? defaultLegacyRecommendOriginScopes
               : null);

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;

  bool get _useSqliteTables =>
      _kv is StorageRecommendKvStore && storage.isStorageReady;

  /// Hashed verified account scope ID (`'guest'` when logged out).
  String get currentAccountScope =>
      recommendAccountScopeId(_scopeProvider?.call());

  /// Active account-scoped `properties` KV key.
  String get currentStorageKey =>
      recommendStorageKeyForScope(_scopeProvider?.call());

  /// Clears in-memory cached snapshots (e.g. on logout or account switch).
  void invalidateMemoryCache() {
    _clearCachedSnapshot();
    _legacyCheckedDb = null;
    _legacyCheckedScopes.clear();
  }

  Future<RecommendStateInspection> inspectState() => _readInspectedPayload();

  void _clearCachedSnapshot() {
    _cachedRaw = null;
    _cachedStorageKey = null;
    _cachedDb = null;
    _cachedFeedbackSyncEpoch = -1;
    _cachedState = null;
    _cachedStateIsCanonical = false;
  }

  bool _isEmptyRecommendShell(RecommendStoredState state) =>
      state.feedback.isEmpty &&
      state.folderSnapshot == null &&
      state.importedTags.isEmpty &&
      !state.usesStyleProfiles &&
      state.styleSequence <= 1 &&
      state.styleNames.length <= 1 &&
      state.otherStyles.isEmpty &&
      state.activeStyleId == recommendDefaultStyleId;

  bool _canAttemptLegacyMigration(String accountScope, Database? currentDb) {
    if (_legacyOriginScopesProvider == null ||
        accountScope == recommendGuestAccountScope) {
      return false;
    }
    if (!identical(currentDb, _legacyCheckedDb)) {
      _legacyCheckedDb = currentDb;
      _legacyCheckedScopes.clear();
    }
    return !_legacyCheckedScopes.contains(accountScope);
  }

  /// Always reads KV; reuses the single immutable snapshot only when the exact
  /// raw payload, storage key, and database handle are unchanged. External
  /// writes and read errors stay visible.
  Future<RecommendStateInspection> _readInspectedPayload({
    bool allowLegacyMigration = true,
  }) async {
    final storageKey = currentStorageKey;
    final accountScope = currentAccountScope;
    final currentDb = _useSqliteTables ? storage.db : null;
    final currentFeedbackSyncEpoch = _useSqliteTables
        ? storage.recommendFeedbackSyncEpoch
        : -1;
    final String raw;
    try {
      raw = await _kv.read(storageKey);
    } catch (_) {
      _clearCachedSnapshot();
      rethrow;
    }
    if (raw.trim().isEmpty) {
      if (allowLegacyMigration &&
          _canAttemptLegacyMigration(accountScope, currentDb)) {
        final migrated = await _mutationQueue.run(
          () => _tryMigrateLegacyOriginStateUnlocked(
            accountScope: accountScope,
            storageKey: storageKey,
            currentDb: currentDb,
            currentState: RecommendStoredState.disabledEmpty,
          ),
        );
        if (migrated != null) {
          return RecommendStateInspection(state: migrated, issue: null);
        }
      }
      _clearCachedSnapshot();
      return const RecommendStateInspection(
        state: RecommendStoredState.disabledEmpty,
        issue: null,
      );
    }
    final cachedState = _cachedState;
    if (cachedState != null &&
        raw == _cachedRaw &&
        storageKey == _cachedStorageKey &&
        identical(currentDb, _cachedDb) &&
        currentFeedbackSyncEpoch == _cachedFeedbackSyncEpoch) {
      return RecommendStateInspection(state: cachedState, issue: null);
    }
    final RecommendStateInspection inspection;
    if (raw.length >= _largePayloadComputeThreshold) {
      // Pure top-level parse: only the raw string crosses the isolate, with no
      // controller, KV store, user data or closures captured. One-shot.
      inspection = await compute(_inspectRawPayload, raw);
    } else {
      inspection = _inspectRawPayload(raw);
    }
    if (inspection.issue == null) {
      var effectiveState = inspection.state;
      if (_useSqliteTables) {
        effectiveState = await _overlaySqliteFeedbackIfMigrated(
          effectiveState,
          accountScope: accountScope,
        );
      }
      if (allowLegacyMigration &&
          _canAttemptLegacyMigration(accountScope, currentDb)) {
        final migrated = await _mutationQueue.run(
          () => _tryMigrateLegacyOriginStateUnlocked(
            accountScope: accountScope,
            storageKey: storageKey,
            currentDb: currentDb,
            currentState: effectiveState,
          ),
        );
        if (migrated != null) {
          return RecommendStateInspection(state: migrated, issue: null);
        }
      }
      _cachedRaw = raw;
      _cachedStorageKey = storageKey;
      _cachedDb = currentDb;
      _cachedFeedbackSyncEpoch = currentFeedbackSyncEpoch;
      _cachedState = effectiveState;
      _cachedStateIsCanonical = false;
      return RecommendStateInspection(state: effectiveState, issue: null);
    } else {
      _clearCachedSnapshot();
    }
    return inspection;
  }

  Future<
    ({Map<String, Map<int, RecommendFeedbackEntry>> byStyle, int latestAt})
  >
  _readAllSqliteFeedbackByStyle(String accountScope) async {
    final rows = await storage.readRecommendFeedbackRows(accountScope);
    final byStyle = <String, Map<int, RecommendFeedbackEntry>>{};
    var latestAt = 0;
    for (final row in rows) {
      if (row.workId <= 0 || (row.vote != 1 && row.vote != -1)) {
        continue;
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(row.tagsJson);
      } catch (_) {
        continue;
      }
      if (decoded is! List) {
        continue;
      }
      final tags = normalizeRecommendTagList(
        decoded.whereType<String>(),
        maxCount: maxRecommendTagsPerWork,
      );
      final vote = row.vote == 1
          ? TagFeedbackVote.like
          : TagFeedbackVote.dislike;
      if (tags.isEmpty && vote != TagFeedbackVote.dislike) {
        continue;
      }
      final at = row.updatedAt < 0 ? 0 : row.updatedAt;
      if (at > latestAt) {
        latestAt = at;
      }
      final bucket = byStyle.putIfAbsent(
        row.styleId,
        () => <int, RecommendFeedbackEntry>{},
      );
      bucket[row.workId] = RecommendFeedbackEntry(
        workId: row.workId,
        vote: vote,
        tags: tags,
        updatedAtMs: at,
      );
    }
    return (byStyle: byStyle, latestAt: latestAt);
  }

  Future<RecommendStoredState> _overlaySqliteFeedbackIfMigrated(
    RecommendStoredState state, {
    required String accountScope,
  }) async {
    final flag = await _kv.read(
      '${storage.recommendFeedbackMigratedKeyPrefix}$accountScope',
    );
    if (flag != '1') {
      return state;
    }
    final sqlite = await _readAllSqliteFeedbackByStyle(accountScope);
    final byStyle = sqlite.byStyle;
    final activeFeedback = Map<int, RecommendFeedbackEntry>.unmodifiable(
      byStyle[state.activeStyleId] ?? const <int, RecommendFeedbackEntry>{},
    );
    final nextOtherStyles = <String, RecommendStyleData>{};
    for (final entry in state.otherStyles.entries) {
      final styleFb = Map<int, RecommendFeedbackEntry>.unmodifiable(
        byStyle[entry.key] ?? const <int, RecommendFeedbackEntry>{},
      );
      nextOtherStyles[entry.key] = RecommendStyleData(
        id: entry.value.id,
        feedback: styleFb,
        folderSnapshot: entry.value.folderSnapshot,
        importedTags: entry.value.importedTags,
        updatedAtMs: entry.value.updatedAtMs,
        includeImplicitHistory: entry.value.includeImplicitHistory,
      );
    }
    return RecommendStoredState(
      enabled: state.enabled,
      feedback: activeFeedback,
      folderSnapshot: state.folderSnapshot,
      importedTags: state.importedTags,
      updatedAtMs: state.updatedAtMs,
      activeStyleId: state.activeStyleId,
      styleNames: state.styleNames,
      otherStyles: Map<String, RecommendStyleData>.unmodifiable(
        nextOtherStyles,
      ),
      styleSequence: state.styleSequence,
      rev: state.rev,
      usesStyleProfiles: state.usesStyleProfiles,
      includeImplicitHistory: state.includeImplicitHistory,
    );
  }

  Future<void> _syncStateFeedbackToSqliteUnlocked(
    String accountScope,
    RecommendStoredState state,
  ) async {
    final rows = <storage.RecommendFeedbackRow>[];
    void collectStyle(
      String styleId,
      Map<int, RecommendFeedbackEntry> feedback,
    ) {
      for (final entry in feedback.values) {
        if (!entry.isValid) continue;
        rows.add(
          storage.RecommendFeedbackRow(
            accountScope: accountScope,
            styleId: styleId,
            workId: entry.workId,
            vote: entry.vote == TagFeedbackVote.like ? 1 : -1,
            tagsJson: jsonEncode(entry.tags),
            updatedAt: entry.updatedAtMs,
          ),
        );
      }
    }

    collectStyle(state.activeStyleId, state.feedback);
    for (final other in state.otherStyles.values) {
      collectStyle(other.id, other.feedback);
    }
    await storage.replaceRecommendFeedbackScope(accountScope, rows);
  }

  Future<void> _ensureFeedbackMigratedUnlocked(
    String accountScope,
    RecommendStoredState current,
  ) async {
    final flag = await _kv.read(
      '${storage.recommendFeedbackMigratedKeyPrefix}$accountScope',
    );
    if (flag == '1') {
      return;
    }
    await _syncStateFeedbackToSqliteUnlocked(accountScope, current);
  }

  /// Idempotent, non-destructive recovery and lossless merge of v1.2.0
  /// origin-scoped [RecommendStore] state (`sha256(sha256(origin))`) and SQLite
  /// `recommend_feedback` rows into the active v1.3.x mirror-independent
  /// account scope.
  ///
  /// Uses a per-legacy-scope claim marker
  /// (`recommend_legacy_origin_claimed_v1_<legacyScopeId>`) rather than
  /// checking whether the target key is empty, so users who already re-enabled
  /// the switch and started a partial new analysis on v1.3.0/v1.3.1 still
  /// recover all legacy preferences without losing any newer data. Never
  /// touches the guest key, never steals a bucket already claimed by another
  /// account, and leaves legacy rows intact.
  Future<RecommendStoredState?> _tryMigrateLegacyOriginStateUnlocked({
    required String accountScope,
    required String storageKey,
    required Database? currentDb,
    required RecommendStoredState currentState,
  }) async {
    final provider = _legacyOriginScopesProvider;
    if (provider == null ||
        accountScope == recommendGuestAccountScope ||
        currentAccountScope != accountScope ||
        currentStorageKey != storageKey) {
      return null;
    }
    if (!identical(currentDb, _legacyCheckedDb)) {
      _legacyCheckedDb = currentDb;
      _legacyCheckedScopes.clear();
    }
    if (_legacyCheckedScopes.contains(accountScope)) {
      return null;
    }

    final latestRaw = await _kv.read(storageKey);
    var latestState = currentState;
    if (latestRaw.trim().isNotEmpty) {
      final latestInspection = latestRaw.length >= _largePayloadComputeThreshold
          ? await compute(_inspectRawPayload, latestRaw)
          : _inspectRawPayload(latestRaw);
      if (latestInspection.issue != null) {
        _legacyCheckedScopes.add(accountScope);
        return null;
      }
      latestState = latestInspection.state;
      if (_useSqliteTables) {
        latestState = await _overlaySqliteFeedbackIfMigrated(
          latestState,
          accountScope: accountScope,
        );
      }
    }

    var mergedState = latestState;
    final claimedV1Keys = <String>[];
    final claimedV2Keys = <String>[];
    var didMergeAny = false;

    for (final legacyScopeId in provider()) {
      if (legacyScopeId.isEmpty ||
          legacyScopeId == recommendGuestAccountScope ||
          legacyScopeId == accountScope) {
        continue;
      }
      final claimKeyV1 = '$recommendLegacyOriginClaimedKeyPrefix$legacyScopeId';
      final claimKeyV2 =
          '$recommendLegacyFeedbackRecoveredKeyPrefix$legacyScopeId';
      final claimedByV1 = (await _kv.read(claimKeyV1)).trim();
      final claimedByV2 = (await _kv.read(claimKeyV2)).trim();
      // Strict multi-account isolation: never steal a bucket claimed by a
      // different account via either the v1 or v2 marker.
      if (claimedByV1.isNotEmpty && claimedByV1 != accountScope) {
        continue;
      }
      if (claimedByV2.isNotEmpty && claimedByV2 != accountScope) {
        continue;
      }
      if (claimedByV1 == accountScope) {
        // Already claimed by this account in v1.3.0-v1.3.2. Run the
        // independent v2 feedback recovery pass once without resurrecting a
        // scope the user has explicitly cleared and disabled.
        if (claimedByV2.isNotEmpty) {
          continue;
        }
        if (latestRaw.trim().isEmpty) {
          claimedV2Keys.add(claimKeyV2);
          continue;
        }
        final legacyState = await _loadLegacyOriginScopeState(legacyScopeId);
        if (legacyState != null && _hasAnyRecommendFeedback(legacyState)) {
          final tombstones = await _loadTombstonesUnlocked(accountScope);
          final withFeedback = _mergeLegacyFeedbackOnly(
            current: mergedState,
            legacy: legacyState,
            nowMs: _nowMs(),
            tombstones: tombstones,
          );
          if (withFeedback != null) {
            mergedState = withFeedback;
            didMergeAny = true;
          }
        }
        claimedV2Keys.add(claimKeyV2);
        continue;
      }

      final legacyState = await _loadLegacyOriginScopeState(legacyScopeId);
      if (legacyState == null || !legacyState.hasAnyData) {
        continue;
      }
      if (_isEmptyRecommendShell(mergedState)) {
        mergedState = legacyState.copyWith(
          enabled: mergedState.enabled || legacyState.enabled,
          updatedAtMs: legacyState.updatedAtMs > 0
              ? legacyState.updatedAtMs
              : _nowMs(),
        );
      } else {
        mergedState = _mergeLegacyRecommendState(
          current: mergedState,
          legacy: legacyState,
          nowMs: _nowMs(),
        );
      }
      claimedV1Keys.add(claimKeyV1);
      claimedV2Keys.add(claimKeyV2);
      didMergeAny = true;
    }

    if (!didMergeAny) {
      for (final claimKey in claimedV2Keys) {
        await _kv.write(claimKey, accountScope);
      }
      _legacyCheckedScopes.add(accountScope);
      return null;
    }

    final saved = await _writeStateUnlocked(mergedState);
    if (_useSqliteTables) {
      await _syncStateFeedbackToSqliteUnlocked(accountScope, saved);
    }
    for (final claimKey in claimedV1Keys) {
      await _kv.write(claimKey, accountScope);
    }
    for (final claimKey in claimedV2Keys) {
      await _kv.write(claimKey, accountScope);
    }
    _legacyCheckedScopes.add(accountScope);
    return saved;
  }

  Future<RecommendStoredState?> _loadLegacyOriginScopeState(
    String legacyScopeId,
  ) async {
    final legacyKey = '${labTagRecommendPropertyKey}_$legacyScopeId';
    final legacyRaw = await _kv.read(legacyKey);
    RecommendStoredState? legacyState;
    if (legacyRaw.trim().isNotEmpty) {
      final legacyInspection = legacyRaw.length >= _largePayloadComputeThreshold
          ? await compute(_inspectRawPayload, legacyRaw)
          : _inspectRawPayload(legacyRaw);
      if (legacyInspection.issue == null) {
        legacyState = legacyInspection.state;
      }
    }
    if (!_useSqliteTables) {
      return legacyState;
    }
    // Always read SQLite `recommend_feedback` rows for the legacy scope
    // regardless of the `lab_tag_recommend_v2_fb_` flag, and losslessly union
    // them with any KV feedback (including SQLite rows whose style_id is not
    // listed in the legacy KV `styleNames`).
    final sqlite = await _readAllSqliteFeedbackByStyle(legacyScopeId);
    final byStyle = sqlite.byStyle;
    final latestAt = sqlite.latestAt;
    if (byStyle.isEmpty) {
      return legacyState;
    }
    if (legacyState == null) {
      final styleNames = <String, String>{
        recommendDefaultStyleId: recommendDefaultStyleName,
      };
      final otherStyles = <String, RecommendStyleData>{};
      var nextSeq = 1;
      for (final styleId in byStyle.keys) {
        if (styleId == recommendDefaultStyleId) continue;
        styleNames[styleId] = styleId;
        otherStyles[styleId] = RecommendStyleData(
          id: styleId,
          feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
            byStyle[styleId]!,
          ),
          updatedAtMs: latestAt,
        );
        if (styleId.startsWith('s')) {
          final parsed = int.tryParse(styleId.substring(1));
          if (parsed != null && parsed >= nextSeq) {
            nextSeq = parsed + 1;
          }
        }
      }
      return RecommendStoredState(
        enabled: true,
        feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
          byStyle[recommendDefaultStyleId] ??
              const <int, RecommendFeedbackEntry>{},
        ),
        updatedAtMs: latestAt,
        activeStyleId: recommendDefaultStyleId,
        styleNames: Map<String, String>.unmodifiable(styleNames),
        otherStyles: Map<String, RecommendStyleData>.unmodifiable(otherStyles),
        styleSequence: nextSeq,
        usesStyleProfiles: styleNames.length > 1,
      );
    }
    return _unionSqliteFeedbackIntoLegacyState(
      legacyState: legacyState,
      sqliteByStyle: byStyle,
      sqliteLatestAt: latestAt,
    );
  }

  /// Writes the single KV row. Cache updates happen only after a successful
  /// write and only for a caller-verified canonical round-trip snapshot.
  Future<void> _writePayloadUnlocked(
    String payload, {
    RecommendStoredState? cacheState,
  }) async {
    final storageKey = currentStorageKey;
    final currentDb = _useSqliteTables ? storage.db : null;
    try {
      await _kv.write(storageKey, payload);
    } catch (_) {
      _clearCachedSnapshot();
      rethrow;
    }
    if (payload.isEmpty || cacheState == null) {
      _clearCachedSnapshot();
      return;
    }
    _cachedRaw = payload;
    _cachedStorageKey = storageKey;
    _cachedDb = currentDb;
    _cachedFeedbackSyncEpoch = _useSqliteTables
        ? storage.recommendFeedbackSyncEpoch
        : -1;
    _cachedState = cacheState;
    _cachedStateIsCanonical = true;
  }

  Future<RecommendStoredState> _loadValidatedForWriteUnlocked() async {
    final inspection = await _readInspectedPayload(allowLegacyMigration: false);
    if (inspection.issue != null) {
      throw inspection.issue!;
    }
    var state = inspection.state;
    final accountScope = currentAccountScope;
    final currentDb = _useSqliteTables ? storage.db : null;
    if (_canAttemptLegacyMigration(accountScope, currentDb)) {
      final migrated = await _tryMigrateLegacyOriginStateUnlocked(
        accountScope: accountScope,
        storageKey: currentStorageKey,
        currentDb: currentDb,
        currentState: state,
      );
      if (migrated != null) {
        state = migrated;
      }
    }
    return state;
  }

  /// Re-checks enabled state inside the serialized lock before persisting
  /// opt-in data, so queued saves cannot repopulate after clear/disable.
  Future<RecommendStoredState> _loadEnabledForWriteUnlocked() async {
    final current = await _loadValidatedForWriteUnlocked();
    if (!current.enabled) {
      throw StateError('阅读偏好尚未开启，已阻止写入本地偏好');
    }
    return current;
  }

  Future<RecommendStoredState> _writeStateUnlocked(
    RecommendStoredState state,
  ) async {
    final trustedState = _cachedStateIsCanonical ? _cachedState : null;
    final activeFolderTrusted =
        trustedState != null &&
        identical(state.folderSnapshot, trustedState.folderSnapshot);
    final cleanedActive = _cleanStyleContent(
      feedback: state.feedback,
      folderSnapshot: state.folderSnapshot,
      importedTags: state.importedTags,
      trustFolder: activeFolderTrusted,
    );
    var stylesCanonical =
        _isCanonicalFeedback(cleanedActive.feedback) &&
        (activeFolderTrusted ||
            _isCanonicalFolder(cleanedActive.folderSnapshot)) &&
        _isCanonicalImported(cleanedActive.importedTags);
    final activeId = state.activeStyleId;
    final writeV2 =
        state.usesStyleProfiles ||
        state.styleSequence > 1 ||
        state.styleNames.length > 1 ||
        state.otherStyles.isNotEmpty ||
        activeId != recommendDefaultStyleId;
    final cleanedOtherStyles = <String, RecommendStyleData>{};
    for (final entry in state.styleNames.entries) {
      if (entry.key == activeId) continue;
      final data =
          state.otherStyles[entry.key] ?? RecommendStyleData(id: entry.key);
      final trustedOther = trustedState?.otherStyles[entry.key];
      final otherFolderTrusted =
          trustedState != null &&
          (identical(data.folderSnapshot, trustedOther?.folderSnapshot) ||
              identical(data.folderSnapshot, trustedState.folderSnapshot));
      // Inactive styles originate from validated KV reads and stay immutable.
      // Skip cleaning only when already bounded, canonical, and sorted; large,
      // unsorted, v1-migrated, or otherwise non-canonical data still cleans.
      if (data.id == entry.key &&
          (identical(data, trustedOther) ||
              (otherFolderTrusted &&
                  data.updatedAtMs >= 0 &&
                  _isCanonicalFeedback(data.feedback) &&
                  _isCanonicalImported(data.importedTags)) ||
              _isCanonicalStyleData(data))) {
        cleanedOtherStyles[entry.key] = data;
        continue;
      }
      final cleaned = _cleanStyleContent(
        feedback: data.feedback,
        folderSnapshot: data.folderSnapshot,
        importedTags: data.importedTags,
        trustFolder: otherFolderTrusted,
      );
      if (stylesCanonical) {
        stylesCanonical =
            _isCanonicalFeedback(cleaned.feedback) &&
            (otherFolderTrusted ||
                _isCanonicalFolder(cleaned.folderSnapshot)) &&
            _isCanonicalImported(cleaned.importedTags);
      }
      cleanedOtherStyles[entry.key] = RecommendStyleData(
        id: entry.key,
        feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
          cleaned.feedback,
        ),
        folderSnapshot: cleaned.folderSnapshot,
        importedTags: cleaned.importedTags,
        updatedAtMs: data.updatedAtMs < 0 ? 0 : data.updatedAtMs,
        includeImplicitHistory: data.includeImplicitHistory,
      );
    }
    final nextRev = writeV2 ? state.rev + 1 : state.rev;
    final cleanedState = RecommendStoredState(
      enabled: state.enabled,
      feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
        cleanedActive.feedback,
      ),
      folderSnapshot: cleanedActive.folderSnapshot,
      importedTags: cleanedActive.importedTags,
      updatedAtMs: state.updatedAtMs < 0 ? 0 : state.updatedAtMs,
      includeImplicitHistory: state.includeImplicitHistory,
      activeStyleId: activeId,
      styleNames: Map<String, String>.unmodifiable(state.styleNames),
      otherStyles: Map<String, RecommendStyleData>.unmodifiable(
        cleanedOtherStyles,
      ),
      styleSequence: state.styleSequence,
      rev: nextRev,
      usesStyleProfiles: writeV2,
    );

    if (!cleanedState.hasAnyData) {
      await _writePayloadUnlocked('');
      return RecommendStoredState.disabledEmpty;
    }

    if (!writeV2) {
      final feedbackJson = <String, Object?>{
        for (final entry in cleanedState.feedback.entries)
          '${entry.key}': entry.value.toJson(),
      };
      final payloadMap = <String, Object?>{
        'v': _schemaVersion,
        'enabled': cleanedState.enabled,
        if (feedbackJson.isNotEmpty) 'feedback': feedbackJson,
        if (cleanedState.folderSnapshot != null)
          'folder': cleanedState.folderSnapshot!.toCanonicalJson(),
        if (cleanedState.importedTags.isNotEmpty)
          'imported': cleanedState.importedTags.toJson(),
        if (cleanedState.includeImplicitHistory !=
            defaultIncludeImplicitHistoryForStyle(recommendDefaultStyleId))
          'imp': cleanedState.includeImplicitHistory,
        if (cleanedState.updatedAtMs > 0) 'at': cleanedState.updatedAtMs,
      };
      final payload = _shouldOffloadEncode(cleanedState)
          ? await compute(_encodeJsonPayload, payloadMap)
          : jsonEncode(payloadMap);
      final cacheable = stylesCanonical && _isCanonicalV1Envelope(cleanedState);
      await _writePayloadUnlocked(
        payload,
        cacheState: cacheable ? cleanedState : null,
      );
      return cleanedState;
    }

    final stylesJson = <Map<String, Object?>>[];
    for (final entry in cleanedState.styleNames.entries) {
      final id = entry.key;
      final isActive = id == cleanedState.activeStyleId;
      final data = isActive ? null : cleanedState.otherStyles[id];
      final feedback = isActive
          ? cleanedState.feedback
          : (data?.feedback ?? const <int, RecommendFeedbackEntry>{});
      final folder = isActive
          ? cleanedState.folderSnapshot
          : data?.folderSnapshot;
      final imported = isActive
          ? cleanedState.importedTags
          : (data?.importedTags ?? RecommendImportedTags.empty);
      final atMs = isActive
          ? cleanedState.updatedAtMs
          : (data?.updatedAtMs ?? 0);
      final includeImplicit = isActive
          ? cleanedState.includeImplicitHistory
          : (data?.includeImplicitHistory ??
                defaultIncludeImplicitHistoryForStyle(id));
      final feedbackJson = <String, Object?>{
        for (final item in feedback.entries) '${item.key}': item.value.toJson(),
      };
      stylesJson.add(<String, Object?>{
        'id': id,
        'name': entry.value,
        if (feedbackJson.isNotEmpty) 'feedback': feedbackJson,
        if (folder != null) 'folder': folder.toCanonicalJson(),
        if (imported.isNotEmpty) 'imported': imported.toJson(),
        if (includeImplicit != defaultIncludeImplicitHistoryForStyle(id))
          'imp': includeImplicit,
        if (atMs > 0) 'at': atMs,
      });
    }
    final payloadMap = <String, Object?>{
      'v': _schemaVersionStyles,
      'enabled': cleanedState.enabled,
      'activeStyleId': cleanedState.activeStyleId,
      'styles': stylesJson,
      if (cleanedState.updatedAtMs > 0) 'at': cleanedState.updatedAtMs,
      'rev': nextRev,
      'seq': cleanedState.styleSequence,
    };
    final payload = _shouldOffloadEncode(cleanedState)
        ? await compute(_encodeJsonPayload, payloadMap)
        : jsonEncode(payloadMap);
    final cacheable = stylesCanonical && _isCanonicalV2Envelope(cleanedState);
    await _writePayloadUnlocked(
      payload,
      cacheState: cacheable ? cleanedState : null,
    );
    return cleanedState;
  }

  /// Explicitly enables or disables the local reading preference experiment.
  Future<RecommendStoredState> setEnabled(bool enabled) {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final next = current.copyWith(enabled: enabled, updatedAtMs: _nowMs());
      return _writeStateUnlocked(next);
    });
  }

  String _tombstonesKey(String accountScope) =>
      '$recommendTombstonesKeyPrefix$accountScope';

  Future<_RecommendTombstones> _loadTombstonesUnlocked(
    String accountScope,
  ) async {
    try {
      final raw = await _kv.read(_tombstonesKey(accountScope));
      return _RecommendTombstones.fromJsonString(raw);
    } catch (_) {
      return _RecommendTombstones.empty;
    }
  }

  Future<void> _updateTombstonesUnlocked(
    String accountScope,
    _RecommendTombstones Function(_RecommendTombstones current) transform,
  ) async {
    try {
      final current = await _loadTombstonesUnlocked(accountScope);
      final next = transform(current);
      if (identical(next, current)) {
        return;
      }
      await _kv.write(
        _tombstonesKey(accountScope),
        next.isEmpty ? '' : next.toJsonString(),
      );
    } catch (_) {
      // Tombstone persistence must never block user feedback or style edits.
    }
  }

  /// Records explicit like/dislike feedback for a tagged work, or retracts
  /// feedback when [vote] is [TagFeedbackVote.neutral].
  ///
  /// When backed by SQLite, updates only the single target row in
  /// `recommend_feedback` without rewriting folder tag payloads.
  ///
  /// Throws [ArgumentError] if [workId] <= 0 or if a non-neutral vote has no
  /// usable tags (untagged works must never be recorded as feedback).
  Future<RecommendFeedbackMutationResult> setFeedback({
    required int workId,
    required TagFeedbackVote vote,
    required Iterable<String> tags,
  }) {
    if (workId <= 0) {
      throw ArgumentError.value(workId, 'workId', 'must be > 0');
    }
    final normalizedTags = normalizeRecommendTagList(
      tags,
      maxCount: maxRecommendTagsPerWork,
    );
    if (vote == TagFeedbackVote.like && normalizedTags.isEmpty) {
      throw ArgumentError.value(
        tags,
        'tags',
        'cannot record explicit like feedback for an untagged work',
      );
    }
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      final accountScope = currentAccountScope;
      final previousEntry = current.feedback[workId];
      final nextFeedback = Map<int, RecommendFeedbackEntry>.of(
        current.feedback,
      );
      final now = _nowMs();
      RecommendFeedbackEntry? nextEntry;
      if (vote == TagFeedbackVote.neutral) {
        nextFeedback.remove(workId);
      } else {
        nextEntry = RecommendFeedbackEntry(
          workId: workId,
          vote: vote,
          tags: normalizedTags,
          updatedAtMs: now,
        );
        nextFeedback[workId] = nextEntry;
      }
      if (_useSqliteTables) {
        await _ensureFeedbackMigratedUnlocked(accountScope, current);
        if (nextEntry == null) {
          await storage.deleteRecommendFeedbackRow(
            accountScope: accountScope,
            styleId: current.activeStyleId,
            workId: workId,
          );
        } else {
          await storage.upsertRecommendFeedbackRow(
            storage.RecommendFeedbackRow(
              accountScope: accountScope,
              styleId: current.activeStyleId,
              workId: workId,
              vote: nextEntry.vote == TagFeedbackVote.like ? 1 : -1,
              tagsJson: jsonEncode(nextEntry.tags),
              updatedAt: nextEntry.updatedAtMs,
            ),
          );
        }
        final cleanedFeedback = _cleanFeedbackMap(nextFeedback);
        if (cleanedFeedback.length < nextFeedback.length) {
          for (final evictedId in nextFeedback.keys) {
            if (!cleanedFeedback.containsKey(evictedId)) {
              await storage.deleteRecommendFeedbackRow(
                accountScope: accountScope,
                styleId: current.activeStyleId,
                workId: evictedId,
              );
            }
          }
        }
        final saved = current.copyWith(
          feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
            cleanedFeedback,
          ),
          updatedAtMs: now,
        );
        _cachedState = saved;
        _cachedStorageKey = currentStorageKey;
        _cachedDb = storage.db;
        _cachedFeedbackSyncEpoch = storage.recommendFeedbackSyncEpoch;
        await _updateTombstonesUnlocked(
          accountScope,
          (t) => nextEntry == null
              ? t.recordRetractedFeedback(
                  styleId: current.activeStyleId,
                  workId: workId,
                  atMs: now,
                )
              : t.clearRetractedFeedback(
                  styleId: current.activeStyleId,
                  workId: workId,
                ),
        );
        return RecommendFeedbackMutationResult(
          workId: workId,
          previousEntry: previousEntry,
          currentEntry: saved.feedback[workId],
          state: saved,
        );
      }
      final saved = await _writeStateUnlocked(
        current.copyWith(feedback: nextFeedback, updatedAtMs: now),
      );
      await _updateTombstonesUnlocked(
        accountScope,
        (t) => nextEntry == null
            ? t.recordRetractedFeedback(
                styleId: current.activeStyleId,
                workId: workId,
                atMs: now,
              )
            : t.clearRetractedFeedback(
                styleId: current.activeStyleId,
                workId: workId,
              ),
      );
      return RecommendFeedbackMutationResult(
        workId: workId,
        previousEntry: previousEntry,
        currentEntry: saved.feedback[workId],
        state: saved,
      );
    });
  }

  /// Reverts a previous feedback mutation without clobbering concurrent edits
  /// to other works, folder snapshot, or imported tags.
  Future<RecommendStoredState> undoFeedbackMutation(
    RecommendFeedbackMutationResult mutation,
  ) {
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (mutation.state.activeStyleId != current.activeStyleId) {
        throw StateError('当前风格已切换，已阻止撤销旧风格的反馈');
      }
      final nextFeedback = Map<int, RecommendFeedbackEntry>.of(
        current.feedback,
      );
      final prev = mutation.previousEntry;
      if (prev == null || !prev.isValid) {
        nextFeedback.remove(mutation.workId);
      } else {
        nextFeedback[mutation.workId] = prev;
      }
      final now = _nowMs();
      if (_useSqliteTables) {
        final accountScope = currentAccountScope;
        await _ensureFeedbackMigratedUnlocked(accountScope, current);
        if (prev == null || !prev.isValid) {
          await storage.deleteRecommendFeedbackRow(
            accountScope: accountScope,
            styleId: current.activeStyleId,
            workId: mutation.workId,
          );
        } else {
          await storage.upsertRecommendFeedbackRow(
            storage.RecommendFeedbackRow(
              accountScope: accountScope,
              styleId: current.activeStyleId,
              workId: mutation.workId,
              vote: prev.vote == TagFeedbackVote.like ? 1 : -1,
              tagsJson: jsonEncode(prev.tags),
              updatedAt: prev.updatedAtMs,
            ),
          );
        }
        final cleanedFeedback = _cleanFeedbackMap(nextFeedback);
        if (cleanedFeedback.length < nextFeedback.length) {
          for (final evictedId in nextFeedback.keys) {
            if (!cleanedFeedback.containsKey(evictedId)) {
              await storage.deleteRecommendFeedbackRow(
                accountScope: accountScope,
                styleId: current.activeStyleId,
                workId: evictedId,
              );
            }
          }
        }
        final saved = current.copyWith(
          feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(
            cleanedFeedback,
          ),
          updatedAtMs: now,
        );
        _cachedState = saved;
        _cachedStorageKey = currentStorageKey;
        _cachedDb = storage.db;
        _cachedFeedbackSyncEpoch = storage.recommendFeedbackSyncEpoch;
        await _updateTombstonesUnlocked(
          accountScope,
          (t) => prev != null && prev.isValid
              ? t.clearRetractedFeedback(
                  styleId: current.activeStyleId,
                  workId: mutation.workId,
                )
              : t.recordRetractedFeedback(
                  styleId: current.activeStyleId,
                  workId: mutation.workId,
                  atMs: now,
                ),
        );
        return saved;
      }
      final saved = await _writeStateUnlocked(
        current.copyWith(feedback: nextFeedback, updatedAtMs: now),
      );
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => prev != null && prev.isValid
            ? t.clearRetractedFeedback(
                styleId: current.activeStyleId,
                workId: mutation.workId,
              )
            : t.recordRetractedFeedback(
                styleId: current.activeStyleId,
                workId: mutation.workId,
                atMs: now,
              ),
      );
      return saved;
    });
  }

  /// Persists a user-confirmed read-only official folder snapshot (intersected
  /// tagged work IDs and missing count only).
  ///
  /// When [expectedStyleId] is provided, verifies inside the serialized lock
  /// that the active style still matches [expectedStyleId] to prevent
  /// cross-style commits.
  Future<RecommendStoredState> saveFolderSnapshot(
    RecommendFolderSnapshot snapshot, {
    String? expectedStyleId,
  }) {
    final limitError = validateWholeFolderSnapshotLimits(snapshot);
    if (limitError != null) {
      throw ArgumentError(limitError);
    }
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (expectedStyleId != null && current.activeStyleId != expectedStyleId) {
        throw StateError('当前风格已切换，已阻止跨风格写入收藏夹快照');
      }
      final now = _nowMs();
      final stamped = snapshot.capturedAtMs > 0
          ? snapshot
          : RecommendFolderSnapshot(
              folderId: snapshot.folderId,
              folderName: snapshot.folderName,
              taggedWorkIds: snapshot.taggedWorkIds,
              untaggedWorkIds: snapshot.untaggedWorkIds,
              missingTagCount: snapshot.missingTagCount,
              fetchedPages: snapshot.fetchedPages,
              maxPage: snapshot.maxPage,
              capturedAtMs: now,
              wholeFolder: snapshot.wholeFolder,
              maxBooks: snapshot.maxBooks,
              fetchedTags: snapshot.fetchedTags,
            );
      final saved = await _writeStateUnlocked(
        current.copyWith(folderSnapshot: stamped, updatedAtMs: now),
      );
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => t.clearFolderCleared(styleId: current.activeStyleId),
      );
      return saved;
    });
  }

  /// Clears only the saved official folder snapshot.
  Future<RecommendStoredState> clearFolderSnapshot() {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final now = _nowMs();
      final saved = await _writeStateUnlocked(
        current.copyWith(clearFolderSnapshot: true, updatedAtMs: now),
      );
      if (_useSqliteTables) {
        await storage.deleteRecommendFolderSnapshotForStyle(
          accountScope: currentAccountScope,
          styleId: current.activeStyleId,
        );
      }
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => t.recordFolderCleared(styleId: current.activeStyleId, atMs: now),
      );
      return saved;
    });
  }

  /// Persists confirmed normalized imported tags (never raw pasted text).
  Future<RecommendStoredState> saveImportedTags({
    required Iterable<String> orderedTags,
    required Iterable<String> excludedTags,
    TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
  }) {
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      final now = _nowMs();
      final normalized = RecommendImportedTags.normalized(
        orderedTags: orderedTags,
        excludedTags: excludedTags,
        updatedAtMs: now,
        canonicalizer: canonicalizer,
      );
      final removedOrd = current.importedTags.orderedTags
          .where((tag) => !normalized.orderedTags.contains(tag))
          .toList(growable: false);
      final removedExc = current.importedTags.excludedTags
          .where((tag) => !normalized.excludedTags.contains(tag))
          .toList(growable: false);
      final saved = await _writeStateUnlocked(
        current.copyWith(importedTags: normalized, updatedAtMs: now),
      );
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => t.updateImportedTagTombstones(
          styleId: current.activeStyleId,
          addedOrd: normalized.orderedTags,
          removedOrd: removedOrd,
          addedExc: normalized.excludedTags,
          removedExc: removedExc,
          atMs: now,
        ),
      );
      return saved;
    });
  }

  /// Clears only the confirmed imported tags.
  Future<RecommendStoredState> clearImportedTags() {
    return _mutationQueue.run(() async {
      final current = await _loadValidatedForWriteUnlocked();
      final now = _nowMs();
      final removedOrd = current.importedTags.orderedTags;
      final removedExc = current.importedTags.excludedTags;
      final saved = await _writeStateUnlocked(
        current.copyWith(
          importedTags: RecommendImportedTags.empty,
          updatedAtMs: now,
        ),
      );
      if (removedOrd.isNotEmpty || removedExc.isNotEmpty) {
        await _updateTombstonesUnlocked(
          currentAccountScope,
          (t) => t.updateImportedTagTombstones(
            styleId: current.activeStyleId,
            addedOrd: const <String>[],
            removedOrd: removedOrd,
            addedExc: const <String>[],
            removedExc: removedExc,
            atMs: now,
          ),
        );
      }
      return saved;
    });
  }

  String _validatedStyleName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('风格名称不能为空');
    }
    if (RegExp(r'[\x00-\x1F\x7F-\x9F]').hasMatch(trimmed)) {
      throw ArgumentError('风格名称不能包含控制字符');
    }
    if (trimmed.runes.length > maxRecommendStyleNameCodePoints) {
      throw ArgumentError('风格名称最多 $maxRecommendStyleNameCodePoints 个字');
    }
    return trimmed;
  }

  void _ensureUniqueStyleName(
    RecommendStoredState state,
    String name, {
    String? ignoreId,
  }) {
    final key = name.toLowerCase();
    for (final entry in state.styleNames.entries) {
      if (entry.key == ignoreId) continue;
      if (entry.value.toLowerCase() == key) {
        throw StateError('已存在同名风格');
      }
    }
  }

  /// Updates whether the active style includes local implicit reading history
  /// and completed download signals.
  Future<RecommendStoredState> setIncludeImplicitHistory(bool include) {
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (current.includeImplicitHistory == include) {
        return current;
      }
      return _writeStateUnlocked(
        current.copyWith(
          includeImplicitHistory: include,
          updatedAtMs: _nowMs(),
        ),
      );
    });
  }

  RecommendStyleData _activeStyleData(RecommendStoredState state) {
    return RecommendStyleData(
      id: state.activeStyleId,
      feedback: state.feedback,
      folderSnapshot: state.folderSnapshot,
      importedTags: state.importedTags,
      updatedAtMs: state.updatedAtMs,
      includeImplicitHistory: state.includeImplicitHistory,
    );
  }

  /// Creates a new empty named taste style and activates it in one write.
  Future<RecommendStoredState> createStyle(String name) {
    final trimmedName = _validatedStyleName(name);
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      _ensureUniqueStyleName(current, trimmedName);
      if (current.styleNames.length >= maxRecommendStyles) {
        throw StateError('最多保留 $maxRecommendStyles 个风格');
      }
      var serial = current.styleSequence < 1 ? 1 : current.styleSequence;
      while (current.styleNames.containsKey('s$serial')) {
        serial++;
      }
      final newId = 's$serial';
      final now = _nowMs();
      final otherStyles = <String, RecommendStyleData>{
        ...current.otherStyles,
        current.activeStyleId: _activeStyleData(current),
      };
      final styleNames = <String, String>{
        ...current.styleNames,
        newId: trimmedName,
      };
      final next = RecommendStoredState(
        enabled: current.enabled,
        activeStyleId: newId,
        feedback: const <int, RecommendFeedbackEntry>{},
        folderSnapshot: null,
        importedTags: RecommendImportedTags.empty,
        updatedAtMs: now,
        styleNames: Map<String, String>.unmodifiable(styleNames),
        otherStyles: Map<String, RecommendStyleData>.unmodifiable(otherStyles),
        styleSequence: serial + 1,
        rev: current.rev,
        usesStyleProfiles: true,
      );
      final saved = await _writeStateUnlocked(next);
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => t.clearDeletedStyle(styleId: newId, styleName: trimmedName),
      );
      return saved;
    });
  }

  /// Switches the active style to [id] without touching any style's data.
  Future<RecommendStoredState> switchStyle(String id) {
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (!current.styleNames.containsKey(id)) {
        throw StateError('风格不存在');
      }
      if (id == current.activeStyleId) {
        return current;
      }
      final otherStyles = <String, RecommendStyleData>{
        ...current.otherStyles,
        current.activeStyleId: _activeStyleData(current),
      };
      final target = otherStyles.remove(id) ?? RecommendStyleData(id: id);
      final next = RecommendStoredState(
        enabled: current.enabled,
        activeStyleId: id,
        feedback: target.feedback,
        folderSnapshot: target.folderSnapshot,
        importedTags: target.importedTags,
        updatedAtMs: _nowMs(),
        includeImplicitHistory: target.includeImplicitHistory,
        styleNames: current.styleNames,
        otherStyles: Map<String, RecommendStyleData>.unmodifiable(otherStyles),
        styleSequence: current.styleSequence,
        rev: current.rev,
        usesStyleProfiles: true,
      );
      return _writeStateUnlocked(next);
    });
  }

  /// Renames a non-default style. The reserved default style keeps `综合`.
  Future<RecommendStoredState> renameStyle(String id, String name) {
    final trimmedName = _validatedStyleName(name);
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (id == recommendDefaultStyleId) {
        throw StateError('默认风格不可重命名');
      }
      if (!current.styleNames.containsKey(id)) {
        throw StateError('风格不存在');
      }
      _ensureUniqueStyleName(current, trimmedName, ignoreId: id);
      final styleNames = <String, String>{
        ...current.styleNames,
        id: trimmedName,
      };
      final next = RecommendStoredState(
        enabled: current.enabled,
        activeStyleId: current.activeStyleId,
        feedback: current.feedback,
        folderSnapshot: current.folderSnapshot,
        importedTags: current.importedTags,
        updatedAtMs: _nowMs(),
        includeImplicitHistory: current.includeImplicitHistory,
        styleNames: Map<String, String>.unmodifiable(styleNames),
        otherStyles: current.otherStyles,
        styleSequence: current.styleSequence,
        rev: current.rev,
        usesStyleProfiles: true,
      );
      final saved = await _writeStateUnlocked(next);
      await _updateTombstonesUnlocked(
        currentAccountScope,
        (t) => t.clearDeletedStyle(styleName: trimmedName),
      );
      return saved;
    });
  }

  /// Deletes a non-default style; deleting the active style returns to default.
  Future<RecommendStoredState> deleteStyle(String id) {
    return _mutationQueue.run(() async {
      final current = await _loadEnabledForWriteUnlocked();
      if (id == recommendDefaultStyleId) {
        throw StateError('默认风格不可删除');
      }
      if (!current.styleNames.containsKey(id)) {
        throw StateError('风格不存在');
      }
      final deletedName = current.styleNames[id] ?? '';
      final now = _nowMs();
      final styleNames = <String, String>{...current.styleNames}..remove(id);
      final otherStyles = <String, RecommendStyleData>{...current.otherStyles};
      final RecommendStoredState next;
      if (id == current.activeStyleId) {
        final fallback =
            otherStyles.remove(recommendDefaultStyleId) ??
            const RecommendStyleData(id: recommendDefaultStyleId);
        next = RecommendStoredState(
          enabled: current.enabled,
          activeStyleId: recommendDefaultStyleId,
          feedback: fallback.feedback,
          folderSnapshot: fallback.folderSnapshot,
          importedTags: fallback.importedTags,
          updatedAtMs: now,
          includeImplicitHistory: fallback.includeImplicitHistory,
          styleNames: Map<String, String>.unmodifiable(styleNames),
          otherStyles: Map<String, RecommendStyleData>.unmodifiable(
            otherStyles,
          ),
          styleSequence: current.styleSequence,
          rev: current.rev,
          usesStyleProfiles: true,
        );
      } else {
        otherStyles.remove(id);
        next = RecommendStoredState(
          enabled: current.enabled,
          activeStyleId: current.activeStyleId,
          feedback: current.feedback,
          folderSnapshot: current.folderSnapshot,
          importedTags: current.importedTags,
          updatedAtMs: now,
          includeImplicitHistory: current.includeImplicitHistory,
          styleNames: Map<String, String>.unmodifiable(styleNames),
          otherStyles: Map<String, RecommendStyleData>.unmodifiable(
            otherStyles,
          ),
          styleSequence: current.styleSequence,
          rev: current.rev,
          usesStyleProfiles: true,
        );
      }
      final saved = await _writeStateUnlocked(next);
      final accountScope = currentAccountScope;
      if (_useSqliteTables) {
        await storage.deleteRecommendFeedbackForStyle(
          accountScope: accountScope,
          styleId: id,
        );
        await storage.deleteRecommendFolderSnapshotForStyle(
          accountScope: accountScope,
          styleId: id,
        );
      }
      await _updateTombstonesUnlocked(
        accountScope,
        (t) => t.recordDeletedStyle(
          styleId: id,
          styleName: deletedName,
          atMs: now,
        ),
      );
      return saved;
    });
  }

  /// Clears all persisted reading preference state (feedback, folder snapshot,
  /// imported tags) and disables the experiment back to default OFF.
  Future<RecommendStoredState> clearAndDisable() {
    return _mutationQueue.run(() async {
      final accountScope = currentAccountScope;
      if (_useSqliteTables) {
        await storage.deleteRecommendFeedbackForScope(accountScope);
        await storage.deleteRecommendFolderSnapshotsForScope(accountScope);
      }
      await _writePayloadUnlocked('');
      try {
        final tombstonesKey = _tombstonesKey(accountScope);
        if ((await _kv.read(tombstonesKey)).isNotEmpty) {
          await _kv.write(tombstonesKey, '');
        }
      } catch (_) {
        // Best-effort tombstone cleanup.
      }
      return RecommendStoredState.disabledEmpty;
    });
  }
}

/// Pure top-level JSON encoder used with `compute()` for large payloads.
String _encodeJsonPayload(Map<String, Object?> data) => jsonEncode(data);

int _estimateFolderBytes(RecommendFolderSnapshot? folder) {
  if (folder == null) return 0;
  var bytes =
      64 + folder.taggedWorkIds.length * 8 + folder.untaggedWorkIds.length * 8;
  for (final entry in folder.fetchedTags.entries) {
    bytes += estimateRecommendFetchedTagEntryBytes(entry.key, entry.value);
  }
  return bytes;
}

bool _shouldOffloadEncode(RecommendStoredState state) {
  var estimatedBytes =
      128 +
      state.feedback.length * 96 +
      state.importedTags.orderedTags.length * 24 +
      state.importedTags.excludedTags.length * 24 +
      _estimateFolderBytes(state.folderSnapshot);
  if (estimatedBytes >= _largePayloadComputeThreshold) return true;
  for (final style in state.otherStyles.values) {
    estimatedBytes +=
        64 +
        style.feedback.length * 96 +
        style.importedTags.orderedTags.length * 24 +
        style.importedTags.excludedTags.length * 24 +
        _estimateFolderBytes(style.folderSnapshot);
    if (estimatedBytes >= _largePayloadComputeThreshold) return true;
  }
  return false;
}

/// Whether [tag] is already a fixed point of `normalizeRecommendTag`.
///
/// Accepts ordinary non-whitespace text and single interior ASCII spaces;
/// rejects control/Unicode whitespace and over-limit text so the round-trip
/// check can skip allocation-heavy normalization safely.
bool _isCanonicalTag(String tag) {
  if (tag.isEmpty || tag.length > maxShelfTagLength) return false;
  var previousWasSpace = false;
  for (var i = 0; i < tag.length; i++) {
    final unit = tag.codeUnitAt(i);
    if (unit == 0x20) {
      if (i == 0 || i == tag.length - 1 || previousWasSpace) return false;
      previousWasSpace = true;
      continue;
    }
    previousWasSpace = false;
    if (unit <= 0x1F || unit == 0x7F) return false;
    if (unit >= 0x80 &&
        (unit <= 0x9F ||
            unit == 0xA0 ||
            unit == 0x1680 ||
            (unit >= 0x2000 && unit <= 0x200A) ||
            unit == 0x2028 ||
            unit == 0x2029 ||
            unit == 0x202F ||
            unit == 0x205F ||
            unit == 0x3000 ||
            unit == 0xFEFF)) {
      return false;
    }
  }
  return true;
}

bool _isCanonicalFeedback(Map<int, RecommendFeedbackEntry> feedback) {
  if (feedback.length > maxRecommendFeedbackEntries) return false;
  var previousWorkId = 0;
  for (final entry in feedback.entries) {
    final workId = entry.key;
    if (workId <= previousWorkId || workId <= 0) return false;
    final item = entry.value;
    if (item.workId != workId || !item.isValid || item.updatedAtMs < 0) {
      return false;
    }
    final tags = item.tags;
    if ((tags.isEmpty && item.vote != TagFeedbackVote.dislike) ||
        tags.length > maxShelfTagsPerItem) {
      return false;
    }
    for (final tag in tags) {
      if (!_isCanonicalTag(tag)) return false;
    }
    previousWorkId = workId;
  }
  return true;
}

bool _isCanonicalFolder(RecommendFolderSnapshot? folder) {
  if (folder == null) return true;
  if (folder.folderId < 0 ||
      folder.missingTagCount < 0 ||
      folder.fetchedPages < 1 ||
      folder.maxPage < folder.fetchedPages ||
      folder.capturedAtMs < 0) {
    return false;
  }
  if (sanitizeRecommendFolderName(
        folder.folderName,
        folderId: folder.folderId,
      ) !=
      folder.folderName) {
    return false;
  }
  final ids = folder.taggedWorkIds;
  final idLimit = folder.wholeFolder
      ? maxWholeFolderWorks
      : maxRecommendFolderWorkIds;
  if (ids.length > idLimit) return false;
  if (folder.maxBooks != null &&
      (folder.maxBooks! < 1 || folder.maxBooks! > maxWholeFolderWorks)) {
    return false;
  }
  if (!folder.wholeFolder && folder.maxBooks != null) return false;
  if (folder.wholeFolder) {
    if (folder.missingTagCount > maxWholeFolderWorks ||
        ids.length + folder.missingTagCount > maxWholeFolderWorks ||
        (folder.maxBooks != null &&
            ids.length + folder.missingTagCount > folder.maxBooks!)) {
      return false;
    }
  }
  var previousId = 0;
  for (final id in ids) {
    if (id <= previousId) return false;
    previousId = id;
  }
  final uids = folder.untaggedWorkIds;
  if (uids.length > maxRecommendUntaggedFolderExclusionIds) return false;
  if (uids.isNotEmpty) {
    final idSet = ids.toSet();
    var previousUid = 0;
    for (final uid in uids) {
      if (uid <= previousUid || idSet.contains(uid)) return false;
      previousUid = uid;
    }
  }
  final fetched = folder.fetchedTags;
  if (fetched.isNotEmpty) {
    if (fetched.length > ids.length) return false;
    var previousKey = 0;
    var idIndex = 0;
    for (final entry in fetched.entries) {
      final key = entry.key;
      if (key <= previousKey) return false;
      previousKey = key;
      while (idIndex < ids.length && ids[idIndex] < key) {
        idIndex++;
      }
      if (idIndex >= ids.length || ids[idIndex] != key) return false;
      idIndex++;
      final tags = entry.value;
      if (tags.isEmpty || tags.length > maxShelfTagsPerItem) return false;
      for (final tag in tags) {
        if (!_isCanonicalTag(tag)) return false;
      }
      if (tags.length == 2) {
        if (tags[0].toLowerCase() == tags[1].toLowerCase()) return false;
      } else if (tags.length > 2) {
        final seen = <String>{};
        for (final tag in tags) {
          if (!seen.add(tag.toLowerCase())) return false;
        }
      }
    }
  }
  return true;
}

bool _isCanonicalImported(RecommendImportedTags imported) {
  if (imported.updatedAtMs < 0) return false;
  if (imported.orderedTags.length > maxRecommendOrderedTags ||
      imported.excludedTags.length > maxRecommendExcludedTags) {
    return false;
  }
  for (final tag in imported.orderedTags) {
    if (!_isCanonicalTag(tag)) return false;
  }
  for (final tag in imported.excludedTags) {
    if (!_isCanonicalTag(tag)) return false;
  }
  return true;
}

bool _isCanonicalStyleContent({
  required Map<int, RecommendFeedbackEntry> feedback,
  required RecommendFolderSnapshot? folderSnapshot,
  required RecommendImportedTags importedTags,
}) {
  return _isCanonicalFeedback(feedback) &&
      _isCanonicalFolder(folderSnapshot) &&
      _isCanonicalImported(importedTags);
}

bool _isCanonicalStyleData(RecommendStyleData data) {
  return data.updatedAtMs >= 0 &&
      _isCanonicalStyleContent(
        feedback: data.feedback,
        folderSnapshot: data.folderSnapshot,
        importedTags: data.importedTags,
      );
}

bool _isCanonicalV1Envelope(RecommendStoredState state) {
  return !state.usesStyleProfiles &&
      state.activeStyleId == recommendDefaultStyleId &&
      state.styleNames.length == 1 &&
      state.styleNames[recommendDefaultStyleId] == recommendDefaultStyleName &&
      state.otherStyles.isEmpty &&
      state.styleSequence == 1 &&
      state.rev == 0 &&
      state.updatedAtMs >= 0;
}

bool _isCanonicalV2Envelope(RecommendStoredState state) {
  if (!state.usesStyleProfiles) return false;
  if (state.rev < 0 || state.updatedAtMs < 0 || state.styleSequence < 1) {
    return false;
  }
  final activeId = state.activeStyleId;
  if (!_isValidStyleId(activeId)) return false;
  final names = state.styleNames;
  if (names.isEmpty || names.length > maxRecommendStyles) return false;
  var hasDefault = false;
  var maxSerialSuffix = 0;
  final seenNames = <String>{};
  for (final entry in names.entries) {
    final id = entry.key;
    final name = entry.value;
    if (!_isValidStyleId(id) || !isValidRecommendStyleName(name)) {
      return false;
    }
    if (id == recommendDefaultStyleId) {
      if (name != recommendDefaultStyleName) return false;
      hasDefault = true;
    }
    if (!seenNames.add(name.toLowerCase())) return false;
    if (id.startsWith('s')) {
      final serial = int.tryParse(id.substring(1));
      if (serial != null && serial > maxSerialSuffix) {
        maxSerialSuffix = serial;
      }
    }
  }
  if (!hasDefault || !names.containsKey(activeId)) return false;
  if (state.styleSequence <= maxSerialSuffix) return false;
  if (state.otherStyles.length != names.length - 1) return false;
  for (final entry in state.otherStyles.entries) {
    final id = entry.key;
    if (id == activeId || !names.containsKey(id)) return false;
    final data = entry.value;
    if (data.id != id || data.updatedAtMs < 0) return false;
  }
  return true;
}

/// Inspects a raw recommendation JSON payload using [RecommendStore]'s
/// canonical schema validation rules without modifying storage.
RecommendStateInspection inspectRecommendPayload(String raw) =>
    _inspectRawPayload(raw);

RecommendStateInspection _inspectRawPayload(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: null,
    );
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (error) {
    return RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.corruptJson,
        detail: 'JSON decode failed: $error',
      ),
    );
  }

  if (decoded is! Map) {
    return RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.invalidStructure,
        detail:
            'Root JSON value must be an object, got ${decoded.runtimeType}.',
      ),
    );
  }

  if (!decoded.containsKey('v')) {
    return const RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.invalidStructure,
        detail: 'Missing required schema version "v".',
      ),
    );
  }

  final rawVersion = decoded['v'];
  if (rawVersion is! int ||
      (rawVersion != _schemaVersion && rawVersion != _schemaVersionStyles)) {
    return RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.unsupportedVersion,
        detail: 'Unsupported recommend schema version: $rawVersion.',
        foundVersion: rawVersion,
      ),
    );
  }
  if (rawVersion == _schemaVersion) {
    return _inspectV1Payload(decoded);
  }
  return _inspectV2Payload(decoded);
}

RecommendStateInspection _invalidStructureInspection(String detail) {
  return RecommendStateInspection(
    state: RecommendStoredState.disabledEmpty,
    issue: RecommendStorageException(
      kind: RecommendStorageErrorKind.invalidStructure,
      detail: detail,
    ),
  );
}

RecommendStateInspection _inspectV1Payload(Map<dynamic, dynamic> decoded) {
  for (final key in decoded.keys) {
    if (key is! String || !_knownRootKeys.contains(key)) {
      return _invalidStructureInspection('Unrecognized root key "$key".');
    }
  }

  if (decoded.containsKey('enabled') && decoded['enabled'] is! bool) {
    return _invalidStructureInspection('Field "enabled" must be boolean.');
  }
  final enabled = decoded['enabled'] == true;

  if (decoded.containsKey('at')) {
    final rawAt = decoded['at'];
    if (rawAt is! int || rawAt < 0) {
      return _invalidStructureInspection(
        'Field "at" must be a non-negative integer.',
      );
    }
  }
  final updatedAtMs = decoded['at'] is int ? decoded['at'] as int : 0;

  if (decoded.containsKey('imp') && decoded['imp'] is! bool) {
    return _invalidStructureInspection('Field "imp" must be boolean.');
  }
  final includeImplicitHistory = decoded.containsKey('imp')
      ? decoded['imp'] as bool
      : defaultIncludeImplicitHistoryForStyle(recommendDefaultStyleId);

  final parsed = _parseStyleContentFields(decoded);
  if (parsed.fatalIssue != null) {
    return RecommendStateInspection(
      state: RecommendStoredState.disabledEmpty,
      issue: parsed.fatalIssue,
    );
  }

  final state = RecommendStoredState(
    enabled: enabled,
    feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(parsed.feedback),
    folderSnapshot: parsed.folderSnapshot,
    importedTags: parsed.importedTags,
    updatedAtMs: updatedAtMs,
    includeImplicitHistory: includeImplicitHistory,
  );

  if (parsed.corruptedEntries > 0) {
    return RecommendStateInspection(
      state: state,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.partialCorruption,
        detail:
            parsed.firstCorruptDetail ??
            'Partial corruption in feedback entries.',
        corruptedEntryCount: parsed.corruptedEntries,
      ),
    );
  }

  return RecommendStateInspection(state: state, issue: null);
}

final RegExp _styleIdControlCharsPattern = RegExp(r'[\x00-\x1F\x7F-\x9F]');

bool _isValidStyleId(String id) {
  return id.isNotEmpty &&
      id == id.trim() &&
      id.runes.length <= 64 &&
      !_styleIdControlCharsPattern.hasMatch(id);
}

RecommendStateInspection _inspectV2Payload(Map<dynamic, dynamic> decoded) {
  for (final key in decoded.keys) {
    if (key is! String || !_knownRootKeysV2.contains(key)) {
      return _invalidStructureInspection('Unrecognized root key "$key".');
    }
  }

  if (decoded.containsKey('enabled') && decoded['enabled'] is! bool) {
    return _invalidStructureInspection('Field "enabled" must be boolean.');
  }
  final enabled = decoded['enabled'] == true;

  if (decoded.containsKey('at')) {
    final rawAt = decoded['at'];
    if (rawAt is! int || rawAt < 0) {
      return _invalidStructureInspection(
        'Field "at" must be a non-negative integer.',
      );
    }
  }
  final rootAt = decoded['at'] is int ? decoded['at'] as int : 0;

  if (decoded.containsKey('rev')) {
    final rawRev = decoded['rev'];
    if (rawRev is! int || rawRev < 0) {
      return _invalidStructureInspection(
        'Field "rev" must be a non-negative integer.',
      );
    }
  }
  final rev = decoded['rev'] is int ? decoded['rev'] as int : 0;

  int? persistedSeq;
  if (decoded.containsKey('seq')) {
    final rawSeq = decoded['seq'];
    if (rawSeq is! int || rawSeq < 1) {
      return _invalidStructureInspection(
        'Field "seq" must be a positive integer.',
      );
    }
    persistedSeq = rawSeq;
  }

  final rawActiveId = decoded['activeStyleId'];
  if (rawActiveId is! String || !_isValidStyleId(rawActiveId)) {
    return _invalidStructureInspection(
      'Field "activeStyleId" must be a valid style ID.',
    );
  }
  final activeStyleId = rawActiveId;

  final rawStyles = decoded['styles'];
  if (rawStyles is! List || rawStyles.isEmpty) {
    return _invalidStructureInspection(
      'Field "styles" must be a non-empty list.',
    );
  }
  if (rawStyles.length > maxRecommendStyles) {
    return _invalidStructureInspection('Too many styles: ${rawStyles.length}.');
  }

  var corruptedEntries = 0;
  String? firstCorruptDetail;
  final styleNames = <String, String>{};
  final parsedStyles = <String, RecommendStyleData>{};
  final seenNames = <String>{};
  var hasDefault = false;
  var maxSerialSuffix = 0;

  for (final rawStyle in rawStyles) {
    if (rawStyle is! Map) {
      return _invalidStructureInspection('Each style entry must be an object.');
    }
    for (final key in rawStyle.keys) {
      if (key is! String || !_knownStyleKeys.contains(key)) {
        return _invalidStructureInspection(
          'Style contains unrecognized key "$key".',
        );
      }
    }
    final rawId = rawStyle['id'];
    if (rawId is! String || !_isValidStyleId(rawId)) {
      return _invalidStructureInspection('Style has an invalid "id".');
    }
    final id = rawId;
    if (parsedStyles.containsKey(id)) {
      return _invalidStructureInspection('Duplicate style id "$id".');
    }
    final rawName = rawStyle['name'];
    if (rawName is! String || !isValidRecommendStyleName(rawName)) {
      return _invalidStructureInspection('Style "$id" has an invalid "name".');
    }
    final name = rawName;
    if (id == recommendDefaultStyleId) {
      if (name != recommendDefaultStyleName) {
        return _invalidStructureInspection(
          'Default style must keep its reserved name.',
        );
      }
      hasDefault = true;
    }
    if (!seenNames.add(name.toLowerCase())) {
      return _invalidStructureInspection('Duplicate style name "$name".');
    }
    var styleAt = 0;
    if (rawStyle.containsKey('at')) {
      final rawAt = rawStyle['at'];
      if (rawAt is! int || rawAt < 0) {
        return _invalidStructureInspection('Style "$id" has invalid "at".');
      }
      styleAt = rawAt;
    }
    if (rawStyle.containsKey('imp') && rawStyle['imp'] is! bool) {
      return _invalidStructureInspection('Style "$id" has non-boolean "imp".');
    }
    final includeImplicitHistory = rawStyle.containsKey('imp')
        ? rawStyle['imp'] as bool
        : defaultIncludeImplicitHistoryForStyle(id);
    if (id.startsWith('s')) {
      final serial = int.tryParse(id.substring(1));
      if (serial != null && serial > maxSerialSuffix) {
        maxSerialSuffix = serial;
      }
    }
    final parsed = _parseStyleContentFields(rawStyle, prefix: 'Style "$id": ');
    if (parsed.fatalIssue != null) {
      return RecommendStateInspection(
        state: RecommendStoredState.disabledEmpty,
        issue: parsed.fatalIssue,
      );
    }
    corruptedEntries += parsed.corruptedEntries;
    firstCorruptDetail ??= parsed.firstCorruptDetail;
    styleNames[id] = name;
    parsedStyles[id] = RecommendStyleData(
      id: id,
      feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(parsed.feedback),
      folderSnapshot: parsed.folderSnapshot,
      importedTags: parsed.importedTags,
      updatedAtMs: styleAt,
      includeImplicitHistory: includeImplicitHistory,
    );
  }

  if (!hasDefault) {
    return _invalidStructureInspection('Missing reserved default style.');
  }
  if (!parsedStyles.containsKey(activeStyleId)) {
    return _invalidStructureInspection(
      'Active style "$activeStyleId" does not exist in styles.',
    );
  }
  final styleSequence = persistedSeq ?? (maxSerialSuffix + 1);
  if (styleSequence <= maxSerialSuffix) {
    return _invalidStructureInspection(
      'Field "seq" must exceed existing style serials.',
    );
  }
  final active = parsedStyles[activeStyleId]!;
  final otherStyles = <String, RecommendStyleData>{
    for (final entry in parsedStyles.entries)
      if (entry.key != activeStyleId) entry.key: entry.value,
  };
  final state = RecommendStoredState(
    enabled: enabled,
    feedback: active.feedback,
    folderSnapshot: active.folderSnapshot,
    importedTags: active.importedTags,
    updatedAtMs: rootAt > 0 ? rootAt : active.updatedAtMs,
    includeImplicitHistory: active.includeImplicitHistory,
    activeStyleId: activeStyleId,
    styleNames: Map<String, String>.unmodifiable(styleNames),
    otherStyles: Map<String, RecommendStyleData>.unmodifiable(otherStyles),
    styleSequence: styleSequence,
    rev: rev,
    usesStyleProfiles: true,
  );
  if (corruptedEntries > 0) {
    return RecommendStateInspection(
      state: state,
      issue: RecommendStorageException(
        kind: RecommendStorageErrorKind.partialCorruption,
        detail: firstCorruptDetail ?? 'Partial corruption in style data.',
        corruptedEntryCount: corruptedEntries,
      ),
    );
  }
  return RecommendStateInspection(state: state, issue: null);
}

class _ParsedStyleContent {
  final Map<int, RecommendFeedbackEntry> feedback;
  final RecommendFolderSnapshot? folderSnapshot;
  final RecommendImportedTags importedTags;
  final int corruptedEntries;
  final String? firstCorruptDetail;
  final RecommendStorageException? fatalIssue;

  const _ParsedStyleContent({
    this.feedback = const <int, RecommendFeedbackEntry>{},
    this.folderSnapshot,
    this.importedTags = RecommendImportedTags.empty,
    this.corruptedEntries = 0,
    this.firstCorruptDetail,
    this.fatalIssue,
  });
}

/// Shared strict validation for v1 root fields and each v2 style entry.
_ParsedStyleContent _parseStyleContentFields(
  Map<dynamic, dynamic> decoded, {
  String prefix = '',
}) {
  var corruptedEntries = 0;
  String? firstCorruptDetail;
  void recordCorrupt(String detail) {
    corruptedEntries++;
    firstCorruptDetail ??= detail;
  }

  final validFeedback = <int, RecommendFeedbackEntry>{};
  if (decoded.containsKey('feedback')) {
    final rawFeedback = decoded['feedback'];
    if (rawFeedback is! Map) {
      return _ParsedStyleContent(
        fatalIssue: RecommendStorageException(
          kind: RecommendStorageErrorKind.invalidStructure,
          detail: '${prefix}Field "feedback" must be an object.',
        ),
      );
    }
    for (final entry in rawFeedback.entries) {
      final keyStr = entry.key is String ? (entry.key as String).trim() : '';
      final workId = int.tryParse(keyStr);
      if (entry.key is! String || workId == null || workId <= 0) {
        recordCorrupt('Invalid feedback workId "${entry.key}".');
        continue;
      }
      final val = entry.value;
      if (val is! Map) {
        recordCorrupt('Feedback for work $workId is not an object.');
        continue;
      }
      final err = _validateFeedbackMap(workId, val);
      if (err != null) {
        recordCorrupt(err);
        continue;
      }
      final typed = val.map<String, Object?>(
        (k, v) => MapEntry<String, Object?>('$k', v),
      );
      final parsed = RecommendFeedbackEntry.fromJson(workId, typed);
      if (parsed.isValid) {
        validFeedback[workId] = parsed;
      } else {
        recordCorrupt('Feedback for work $workId is missing tags or vote.');
      }
    }
  }

  RecommendFolderSnapshot? folderSnapshot;
  if (decoded.containsKey('folder')) {
    final rawFolder = decoded['folder'];
    if (rawFolder is! Map) {
      return _ParsedStyleContent(
        fatalIssue: RecommendStorageException(
          kind: RecommendStorageErrorKind.invalidStructure,
          detail: '${prefix}Field "folder" must be an object.',
        ),
      );
    }
    final err = _validateFolderMap(rawFolder);
    if (err != null) {
      return _ParsedStyleContent(
        fatalIssue: RecommendStorageException(
          kind: RecommendStorageErrorKind.invalidStructure,
          detail: err,
        ),
      );
    }
    folderSnapshot = RecommendFolderSnapshot.fromJson(
      rawFolder.map<String, Object?>(
        (k, v) => MapEntry<String, Object?>('$k', v),
      ),
    );
  }

  var importedTags = RecommendImportedTags.empty;
  if (decoded.containsKey('imported')) {
    final rawImported = decoded['imported'];
    if (rawImported is! Map) {
      return _ParsedStyleContent(
        fatalIssue: RecommendStorageException(
          kind: RecommendStorageErrorKind.invalidStructure,
          detail: '${prefix}Field "imported" must be an object.',
        ),
      );
    }
    final err = _validateImportedMap(rawImported);
    if (err != null) {
      return _ParsedStyleContent(
        fatalIssue: RecommendStorageException(
          kind: RecommendStorageErrorKind.invalidStructure,
          detail: err,
        ),
      );
    }
    importedTags = RecommendImportedTags.fromJson(
      rawImported.map<String, Object?>(
        (k, v) => MapEntry<String, Object?>('$k', v),
      ),
    );
  }

  return _ParsedStyleContent(
    feedback: validFeedback,
    folderSnapshot: folderSnapshot,
    importedTags: importedTags,
    corruptedEntries: corruptedEntries,
    firstCorruptDetail: firstCorruptDetail,
  );
}

class _CleanedStyleContent {
  final Map<int, RecommendFeedbackEntry> feedback;
  final RecommendFolderSnapshot? folderSnapshot;
  final RecommendImportedTags importedTags;

  const _CleanedStyleContent({
    required this.feedback,
    required this.folderSnapshot,
    required this.importedTags,
  });
}

Map<int, RecommendFeedbackEntry> _cleanFeedbackMap(
  Map<int, RecommendFeedbackEntry> feedback,
) {
  final validEntries = <RecommendFeedbackEntry>[];
  for (final entry in feedback.entries) {
    final workId = entry.key;
    final item = entry.value;
    if (workId <= 0 || !item.isValid) continue;
    final normalizedTags = normalizeRecommendTagList(
      item.tags,
      maxCount: maxRecommendTagsPerWork,
    );
    if (normalizedTags.isEmpty && item.vote != TagFeedbackVote.dislike) {
      continue;
    }
    validEntries.add(
      RecommendFeedbackEntry(
        workId: workId,
        vote: item.vote,
        tags: normalizedTags,
        updatedAtMs: item.updatedAtMs < 0 ? 0 : item.updatedAtMs,
      ),
    );
  }
  if (validEntries.length > maxRecommendFeedbackEntries) {
    validEntries.sort((a, b) {
      final byTime = b.updatedAtMs.compareTo(a.updatedAtMs);
      if (byTime != 0) return byTime;
      return b.workId.compareTo(a.workId);
    });
    validEntries.removeRange(maxRecommendFeedbackEntries, validEntries.length);
  }
  validEntries.sort((a, b) => a.workId.compareTo(b.workId));
  return <int, RecommendFeedbackEntry>{
    for (final item in validEntries) item.workId: item,
  };
}

_CleanedStyleContent _cleanStyleContent({
  required Map<int, RecommendFeedbackEntry> feedback,
  required RecommendFolderSnapshot? folderSnapshot,
  required RecommendImportedTags importedTags,
  bool trustFolder = false,
}) {
  final cleanedFeedback = _cleanFeedbackMap(feedback);

  final cleanedImported = RecommendImportedTags.normalized(
    orderedTags: importedTags.orderedTags,
    excludedTags: importedTags.excludedTags,
    updatedAtMs: importedTags.updatedAtMs,
  );

  final folder = folderSnapshot;
  RecommendFolderSnapshot? cleanedFolder;
  if (folder != null) {
    if (trustFolder || _isCanonicalFolder(folder)) {
      cleanedFolder = folder;
    } else {
      final limitError = validateWholeFolderSnapshotLimits(folder);
      if (limitError != null) {
        throw ArgumentError(limitError);
      }
      final fid = folder.folderId < 0 ? 0 : folder.folderId;
      final idSet = <int>{
        for (final id in folder.taggedWorkIds)
          if (id > 0) id,
      };
      final sortedIds = idSet.toList()..sort();
      final keepAllIds =
          folder.wholeFolder || sortedIds.length <= maxRecommendFolderWorkIds;
      final finalIds = keepAllIds
          ? sortedIds
          : sortedIds.sublist(0, maxRecommendFolderWorkIds);
      final allowedIds = keepAllIds ? idSet : finalIds.toSet();
      final untaggedSet = <int>{
        for (final uid in folder.untaggedWorkIds)
          if (uid > 0 && !allowedIds.contains(uid)) uid,
      };
      final sortedUntagged = untaggedSet.toList()..sort();
      final finalUntagged =
          sortedUntagged.length <= maxRecommendUntaggedFolderExclusionIds
          ? sortedUntagged
          : sortedUntagged.sublist(0, maxRecommendUntaggedFolderExclusionIds);
      final cleanedFetchedTags = folder.fetchedTags.isEmpty
          ? const <int, List<String>>{}
          : sanitizeRecommendFolderFetchedTags(
              folder.fetchedTags,
              allowedWorkIds: allowedIds,
            );
      final safeFp = folder.fetchedPages < 1 ? 1 : folder.fetchedPages;
      final safeMp = folder.maxPage < safeFp ? safeFp : folder.maxPage;
      cleanedFolder = RecommendFolderSnapshot(
        folderId: fid,
        folderName: sanitizeRecommendFolderName(
          folder.folderName,
          folderId: fid,
        ),
        taggedWorkIds: List<int>.unmodifiable(finalIds),
        untaggedWorkIds: List<int>.unmodifiable(finalUntagged),
        missingTagCount: folder.missingTagCount < 0
            ? 0
            : folder.missingTagCount,
        fetchedPages: safeFp,
        maxPage: safeMp,
        capturedAtMs: folder.capturedAtMs < 0 ? 0 : folder.capturedAtMs,
        wholeFolder: folder.wholeFolder,
        maxBooks: folder.maxBooks,
        fetchedTags: cleanedFetchedTags,
      );
    }
  }

  return _CleanedStyleContent(
    feedback: cleanedFeedback,
    folderSnapshot: cleanedFolder,
    importedTags: cleanedImported,
  );
}

String? _validateFeedbackMap(int workId, Map<dynamic, dynamic> value) {
  for (final key in value.keys) {
    if (key is! String || !_knownFeedbackKeys.contains(key)) {
      return 'Feedback $workId contains unrecognized key "$key".';
    }
  }
  final vote = value['v'];
  if (vote is! int || (vote != 1 && vote != -1)) {
    return 'Feedback $workId has invalid vote "$vote".';
  }
  final rawTags = value['tags'];
  if (rawTags is! List || (rawTags.isEmpty && vote != -1)) {
    return 'Feedback $workId has missing or non-list "tags".';
  }
  for (final tag in rawTags) {
    if (tag is! String) {
      return 'Feedback $workId has non-string tag.';
    }
  }
  if (value.containsKey('at')) {
    final at = value['at'];
    if (at is! int || at < 0) {
      return 'Feedback $workId has invalid "at".';
    }
  }
  return null;
}

String? _validateFolderMap(Map<dynamic, dynamic> value) {
  for (final key in value.keys) {
    if (key is! String || !_knownFolderKeys.contains(key)) {
      return 'Folder snapshot contains unrecognized key "$key".';
    }
  }
  final fid = value['fid'];
  if (fid is! int || fid < 0) {
    return 'Folder snapshot has invalid "fid".';
  }
  if (value.containsKey('name') && value['name'] is! String) {
    return 'Folder snapshot has non-string "name".';
  }
  if (value.containsKey('whole') && value['whole'] is! bool) {
    return 'Folder snapshot has non-boolean "whole".';
  }
  final isWhole = value['whole'] == true;
  final rawLimit = value['lim'];
  if (rawLimit != null &&
      (rawLimit is! int || rawLimit < 1 || rawLimit > maxWholeFolderWorks)) {
    return 'Folder snapshot has invalid "lim".';
  }
  if (!isWhole && rawLimit != null) {
    return 'Quick folder snapshot cannot contain "lim".';
  }
  final maxBooks = rawLimit is int ? rawLimit : null;
  final ids = value['ids'];
  if (ids is! List) {
    return 'Folder snapshot has non-list "ids".';
  }
  if (isWhole && ids.length > maxWholeFolderWorks) {
    return 'Whole-folder snapshot "ids" (${ids.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
  }
  var previousId = 0;
  var uniqueCount = 0;
  Set<int>? seenIds;
  for (var i = 0; i < ids.length; i++) {
    final id = ids[i];
    if (id is! int || id <= 0) {
      return 'Folder snapshot contains invalid work ID "$id".';
    }
    if (isWhole) {
      if (seenIds == null) {
        if (id > previousId) {
          previousId = id;
          uniqueCount++;
        } else {
          seenIds = <int>{};
          for (var j = 0; j < i; j++) {
            seenIds.add(ids[j] as int);
          }
          if (seenIds.add(id)) {
            uniqueCount++;
          }
        }
      } else if (seenIds.add(id)) {
        uniqueCount++;
      }
    }
  }
  if (value.containsKey('uids')) {
    final uids = value['uids'];
    if (uids is! List) {
      return 'Folder snapshot has non-list "uids".';
    }
    if (uids.length > maxRecommendUntaggedFolderExclusionIds) {
      return 'Folder snapshot "uids" (${uids.length}) exceeds maxRecommendUntaggedFolderExclusionIds ($maxRecommendUntaggedFolderExclusionIds).';
    }
    for (final uid in uids) {
      if (uid is! int || uid <= 0) {
        return 'Folder snapshot "uids" contains invalid work ID "$uid".';
      }
    }
  }
  final miss = value['miss'];
  if (miss is! int || miss < 0) {
    return 'Folder snapshot has invalid "miss".';
  }
  if (isWhole) {
    if (miss > maxWholeFolderWorks) {
      return 'Whole-folder snapshot "miss" ($miss) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
    }
    if (uniqueCount + miss > maxWholeFolderWorks) {
      return 'Whole-folder snapshot total works (${uniqueCount + miss}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
    }
    if (maxBooks != null && uniqueCount + miss > maxBooks) {
      return 'Capped whole-folder snapshot total works (${uniqueCount + miss}) exceeds maxBooks ($maxBooks).';
    }
  }
  final fp = value['fp'];
  if (fp is! int || fp < 1) {
    return 'Folder snapshot has invalid "fp".';
  }
  final mp = value['mp'];
  if (mp is! int || mp < fp) {
    return 'Folder snapshot has invalid "mp".';
  }
  if (value.containsKey('at')) {
    final at = value['at'];
    if (at is! int || at < 0) {
      return 'Folder snapshot has invalid "at".';
    }
  }
  if (value.containsKey('ftags')) {
    final rawFtags = value['ftags'];
    if (rawFtags is! Map) {
      return 'Folder snapshot "ftags" must be an object.';
    }
    if (rawFtags.length > maxWholeFolderWorks) {
      return 'Folder snapshot "ftags" (${rawFtags.length}) exceeds maxWholeFolderWorks ($maxWholeFolderWorks).';
    }
    final validIds = rawFtags.isEmpty
        ? const <int>{}
        : (seenIds ?? <int>{for (final id in ids) id as int});
    var fetchedTagBytes = 0;
    for (final entry in rawFtags.entries) {
      final rawKey = entry.key;
      final workId = rawKey is String ? int.tryParse(rawKey) : null;
      if (rawKey is! String ||
          workId == null ||
          workId <= 0 ||
          '$workId' != rawKey) {
        return 'Folder snapshot "ftags" contains invalid work ID "$rawKey".';
      }
      if (!validIds.contains(workId)) {
        return 'Folder snapshot "ftags" contains orphan work ID "$workId".';
      }
      final rawTags = entry.value;
      if (rawTags is! List) {
        return 'Folder snapshot "ftags" for work $workId must be a list.';
      }
      for (final tag in rawTags) {
        if (tag is! String) {
          return 'Folder snapshot "ftags" for work $workId contains non-string tag.';
        }
      }
      fetchedTagBytes += estimateRecommendFetchedTagEntryBytes(
        workId,
        rawTags.cast<String>(),
      );
      if (fetchedTagBytes > maxWholeFolderFetchedTagBytes) {
        return 'Folder snapshot fetched tag metadata exceeds the $maxWholeFolderFetchedTagBytes-byte safety budget.';
      }
    }
  }
  return null;
}

String? _validateImportedMap(Map<dynamic, dynamic> value) {
  for (final key in value.keys) {
    if (key is! String || !_knownImportedKeys.contains(key)) {
      return 'Imported tags contain unrecognized key "$key".';
    }
  }
  for (final listKey in const <String>['ord', 'exc']) {
    if (value.containsKey(listKey)) {
      final rawList = value[listKey];
      if (rawList is! List) {
        return 'Imported "$listKey" must be a list.';
      }
      for (final item in rawList) {
        if (item is! String) {
          return 'Imported "$listKey" contains non-string element.';
        }
      }
    }
  }
  if (value.containsKey('at')) {
    final at = value['at'];
    if (at is! int || at < 0) {
      return 'Imported tags have invalid "at".';
    }
  }
  return null;
}

RecommendStyleData _styleDataOf(RecommendStoredState state, String id) {
  if (id == state.activeStyleId) {
    return RecommendStyleData(
      id: id,
      feedback: state.feedback,
      folderSnapshot: state.folderSnapshot,
      importedTags: state.importedTags,
      updatedAtMs: state.updatedAtMs,
      includeImplicitHistory: state.includeImplicitHistory,
    );
  }
  return state.otherStyles[id] ?? RecommendStyleData(id: id);
}

int _initLegacyMergeNextSeq(
  RecommendStoredState current,
  RecommendStoredState legacy,
) {
  var nextSeq = current.styleSequence > legacy.styleSequence
      ? current.styleSequence
      : legacy.styleSequence;
  if (nextSeq < 1) nextSeq = 1;
  return nextSeq;
}

String? _findMatchingMergedStyleId(
  Map<String, String> mergedNames, {
  required String legacyId,
  required String legacyName,
}) {
  final hasCurrentId = mergedNames.containsKey(legacyId);
  if (legacyId == recommendDefaultStyleId ||
      (hasCurrentId &&
          mergedNames[legacyId]!.toLowerCase() == legacyName.toLowerCase())) {
    return legacyId;
  }
  final lowerLegacyName = legacyName.toLowerCase();
  for (final existingEntry in mergedNames.entries) {
    if (existingEntry.value.toLowerCase() == lowerLegacyName) {
      return existingEntry.key;
    }
  }
  return null;
}

({String targetId, int nextSeq}) _allocateLegacyStyleId(
  Map<String, String> mergedNames, {
  required String legacyId,
  required int nextSeq,
}) {
  var targetId = legacyId;
  var updatedNextSeq = nextSeq;
  if (mergedNames.containsKey(legacyId) || targetId.isEmpty) {
    while (mergedNames.containsKey('s$updatedNextSeq')) {
      updatedNextSeq++;
    }
    targetId = 's$updatedNextSeq';
    updatedNextSeq++;
  } else if (targetId.startsWith('s')) {
    final parsed = int.tryParse(targetId.substring(1));
    if (parsed != null && parsed >= updatedNextSeq) {
      updatedNextSeq = parsed + 1;
    }
  }
  return (targetId: targetId, nextSeq: updatedNextSeq);
}

RecommendStoredState _assembleMergedLegacyState({
  required RecommendStoredState current,
  required RecommendStoredState legacy,
  required Map<String, String> mergedNames,
  required Map<String, RecommendStyleData> mergedData,
  required int nextSeq,
  required int nowMs,
  required bool enabled,
  required bool includeLegacyUsesStyleProfiles,
}) {
  final activeId = mergedNames.containsKey(current.activeStyleId)
      ? current.activeStyleId
      : recommendDefaultStyleId;
  final activeData =
      mergedData.remove(activeId) ?? RecommendStyleData(id: activeId);
  final maxUpdatedAt = current.updatedAtMs >= legacy.updatedAtMs
      ? current.updatedAtMs
      : legacy.updatedAtMs;
  final usesProfiles =
      current.usesStyleProfiles ||
      (includeLegacyUsesStyleProfiles && legacy.usesStyleProfiles) ||
      mergedNames.length > 1 ||
      activeId != recommendDefaultStyleId ||
      nextSeq > 1;

  return RecommendStoredState(
    enabled: enabled,
    feedback: activeData.feedback,
    folderSnapshot: activeData.folderSnapshot,
    importedTags: activeData.importedTags,
    updatedAtMs: maxUpdatedAt > 0 ? maxUpdatedAt : nowMs,
    includeImplicitHistory: activeData.includeImplicitHistory,
    activeStyleId: activeId,
    styleNames: Map<String, String>.unmodifiable(mergedNames),
    otherStyles: Map<String, RecommendStyleData>.unmodifiable(mergedData),
    styleSequence: nextSeq,
    rev: current.rev,
    usesStyleProfiles: usesProfiles,
  );
}

RecommendStoredState _mergeLegacyRecommendState({
  required RecommendStoredState current,
  required RecommendStoredState legacy,
  required int nowMs,
}) {
  final mergedNames = <String, String>{...current.styleNames};
  final mergedData = <String, RecommendStyleData>{
    for (final id in current.styleNames.keys) id: _styleDataOf(current, id),
  };
  var nextSeq = _initLegacyMergeNextSeq(current, legacy);

  for (final entry in legacy.styleNames.entries) {
    final legacyId = entry.key;
    final legacyName = entry.value;
    final legacyStyle = _styleDataOf(legacy, legacyId);
    final matchedId = _findMatchingMergedStyleId(
      mergedNames,
      legacyId: legacyId,
      legacyName: legacyName,
    );
    if (matchedId != null) {
      final existing =
          mergedData[matchedId] ?? RecommendStyleData(id: matchedId);
      mergedData[matchedId] = _mergeStyleData(
        id: matchedId,
        current: existing,
        legacy: legacyStyle,
      );
      continue;
    }
    if (legacyStyle.isEmpty && mergedNames.containsKey(legacyId)) {
      continue;
    }
    if (mergedNames.length >= maxRecommendStyles) {
      final fallback =
          mergedData[recommendDefaultStyleId] ??
          const RecommendStyleData(id: recommendDefaultStyleId);
      mergedData[recommendDefaultStyleId] = _mergeStyleData(
        id: recommendDefaultStyleId,
        current: fallback,
        legacy: legacyStyle,
      );
      continue;
    }
    final allocated = _allocateLegacyStyleId(
      mergedNames,
      legacyId: legacyId,
      nextSeq: nextSeq,
    );
    final targetId = allocated.targetId;
    nextSeq = allocated.nextSeq;
    mergedNames[targetId] = legacyName;
    mergedData[targetId] = RecommendStyleData(
      id: targetId,
      feedback: legacyStyle.feedback,
      folderSnapshot: legacyStyle.folderSnapshot,
      importedTags: legacyStyle.importedTags,
      updatedAtMs: legacyStyle.updatedAtMs,
      includeImplicitHistory: legacyStyle.includeImplicitHistory,
    );
  }

  return _assembleMergedLegacyState(
    current: current,
    legacy: legacy,
    mergedNames: mergedNames,
    mergedData: mergedData,
    nextSeq: nextSeq,
    nowMs: nowMs,
    enabled: current.enabled || legacy.enabled,
    includeLegacyUsesStyleProfiles: true,
  );
}

RecommendStyleData _mergeStyleData({
  required String id,
  required RecommendStyleData current,
  required RecommendStyleData legacy,
}) {
  if (legacy.isEmpty) {
    return current;
  }
  if (current.isEmpty) {
    return RecommendStyleData(
      id: id,
      feedback: legacy.feedback,
      folderSnapshot: legacy.folderSnapshot,
      importedTags: legacy.importedTags,
      updatedAtMs: legacy.updatedAtMs,
      includeImplicitHistory: legacy.includeImplicitHistory,
    );
  }
  final mergedFeedback = <int, RecommendFeedbackEntry>{...current.feedback};
  for (final entry in legacy.feedback.entries) {
    final incoming = entry.value;
    if (!incoming.isValid) continue;
    final existing = mergedFeedback[entry.key];
    if (existing == null || incoming.updatedAtMs > existing.updatedAtMs) {
      mergedFeedback[entry.key] = incoming;
    }
  }
  final mergedImported = _mergeImportedTags(
    current: current.importedTags,
    legacy: legacy.importedTags,
  );
  final mergedFolder = _mergeFolderSnapshots(
    current: current.folderSnapshot,
    legacy: legacy.folderSnapshot,
  );
  final updatedAt = current.updatedAtMs >= legacy.updatedAtMs
      ? current.updatedAtMs
      : legacy.updatedAtMs;
  return RecommendStyleData(
    id: id,
    feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(mergedFeedback),
    folderSnapshot: mergedFolder,
    importedTags: mergedImported,
    updatedAtMs: updatedAt,
    includeImplicitHistory: current.includeImplicitHistory,
  );
}

RecommendImportedTags _mergeImportedTags({
  required RecommendImportedTags current,
  required RecommendImportedTags legacy,
}) {
  if (legacy.isEmpty) return current;
  if (current.isEmpty) return legacy;
  final currentIsNewer = current.updatedAtMs >= legacy.updatedAtMs;
  final primary = currentIsNewer ? current : legacy;
  final secondary = currentIsNewer ? legacy : current;
  final plan = primary.planImport(
    newOrderedTags: primary.orderedTags,
    newExcludedTags: <String>[
      ...primary.excludedTags,
      ...secondary.excludedTags,
    ],
    replace: true,
  );
  final combined = plan.tags.planImport(
    newOrderedTags: <String>[...primary.orderedTags, ...secondary.orderedTags],
    newExcludedTags: const <String>[],
    replace: false,
  );
  final mergedAt = currentIsNewer ? current.updatedAtMs : legacy.updatedAtMs;
  return RecommendImportedTags(
    orderedTags: combined.tags.orderedTags,
    excludedTags: combined.tags.excludedTags,
    updatedAtMs: mergedAt,
  );
}

RecommendFolderSnapshot? _mergeFolderSnapshots({
  required RecommendFolderSnapshot? current,
  required RecommendFolderSnapshot? legacy,
}) {
  if (legacy == null) return current;
  if (current == null) return legacy;
  final currentIsNewer = current.capturedAtMs >= legacy.capturedAtMs;
  final primary = currentIsNewer ? current : legacy;
  final secondary = currentIsNewer ? legacy : current;
  if (current.folderId != legacy.folderId) {
    return primary;
  }
  final mergedWholeFolder = primary.wholeFolder || secondary.wholeFolder;
  final idLimit = mergedWholeFolder
      ? maxWholeFolderWorks
      : maxRecommendFolderWorkIds;
  final taggedSet = <int>{...primary.taggedWorkIds, ...secondary.taggedWorkIds};
  final mergedTagged = taggedSet.toList()..sort();
  final cappedTagged = mergedTagged.length <= idLimit
      ? mergedTagged
      : mergedTagged.sublist(mergedTagged.length - idLimit);
  final cappedTaggedSet = cappedTagged.toSet();

  final untaggedSet = <int>{
    ...primary.untaggedWorkIds,
    ...secondary.untaggedWorkIds,
  }..removeWhere(cappedTaggedSet.contains);
  final mergedUntagged = untaggedSet.toList()..sort();
  final cappedUntagged =
      mergedUntagged.length <= maxRecommendUntaggedFolderExclusionIds
      ? mergedUntagged
      : mergedUntagged.sublist(
          mergedUntagged.length - maxRecommendUntaggedFolderExclusionIds,
        );

  final mergedFetchedTags = <int, List<String>>{};
  var fetchedBytes = 0;
  void addFetched(int workId, List<String> tags) {
    if (!cappedTaggedSet.contains(workId) ||
        mergedFetchedTags.containsKey(workId) ||
        tags.isEmpty) {
      return;
    }
    final nextBytes =
        fetchedBytes + estimateRecommendFetchedTagEntryBytes(workId, tags);
    if (nextBytes > maxWholeFolderFetchedTagBytes) return;
    mergedFetchedTags[workId] = tags;
    fetchedBytes = nextBytes;
  }

  for (final id in cappedTagged) {
    final pTags = primary.fetchedTags[id];
    if (pTags != null && pTags.isNotEmpty) {
      addFetched(id, pTags);
      continue;
    }
    final sTags = secondary.fetchedTags[id];
    if (sTags != null && sTags.isNotEmpty) {
      addFetched(id, sTags);
    }
  }

  final maxMissing = primary.missingTagCount >= secondary.missingTagCount
      ? primary.missingTagCount
      : secondary.missingTagCount;
  final mergedMaxPage = primary.maxPage >= secondary.maxPage
      ? primary.maxPage
      : secondary.maxPage;
  final mergedFetchedPages = primary.fetchedPages >= secondary.fetchedPages
      ? primary.fetchedPages
      : secondary.fetchedPages;
  int? mergedMaxBooks;
  if (mergedWholeFolder) {
    final pMax = primary.maxBooks;
    final sMax = secondary.maxBooks;
    if (pMax != null || sMax != null) {
      final candidate = (pMax ?? 0) >= (sMax ?? 0) ? (pMax ?? 0) : (sMax ?? 0);
      final minNeeded = cappedTagged.length + maxMissing;
      final effective = candidate >= minNeeded ? candidate : minNeeded;
      mergedMaxBooks = effective <= maxWholeFolderWorks ? effective : null;
    }
  }

  return RecommendFolderSnapshot(
    folderId: primary.folderId,
    folderName: primary.folderName,
    taggedWorkIds: cappedTagged,
    untaggedWorkIds: cappedUntagged,
    missingTagCount: maxMissing,
    fetchedPages: mergedFetchedPages,
    maxPage: mergedMaxPage >= mergedFetchedPages
        ? mergedMaxPage
        : mergedFetchedPages,
    capturedAtMs: primary.capturedAtMs,
    wholeFolder: mergedWholeFolder,
    maxBooks: mergedMaxBooks,
    fetchedTags: mergedFetchedTags,
  );
}

bool _hasAnyRecommendFeedback(RecommendStoredState state) {
  if (state.feedback.isNotEmpty) {
    return true;
  }
  for (final other in state.otherStyles.values) {
    if (other.feedback.isNotEmpty) {
      return true;
    }
  }
  return false;
}

RecommendStoredState _unionSqliteFeedbackIntoLegacyState({
  required RecommendStoredState legacyState,
  required Map<String, Map<int, RecommendFeedbackEntry>> sqliteByStyle,
  required int sqliteLatestAt,
}) {
  Map<int, RecommendFeedbackEntry> unionFeedback(
    Map<int, RecommendFeedbackEntry> kvFeedback,
    Map<int, RecommendFeedbackEntry>? sqliteFeedback,
  ) {
    if (sqliteFeedback == null || sqliteFeedback.isEmpty) {
      return kvFeedback;
    }
    final merged = <int, RecommendFeedbackEntry>{...kvFeedback};
    for (final entry in sqliteFeedback.entries) {
      final incoming = entry.value;
      if (!incoming.isValid) continue;
      final existing = merged[entry.key];
      if (existing == null || incoming.updatedAtMs >= existing.updatedAtMs) {
        merged[entry.key] = incoming;
      }
    }
    return Map<int, RecommendFeedbackEntry>.unmodifiable(merged);
  }

  final nextStyleNames = <String, String>{...legacyState.styleNames};
  final nextOtherStyles = <String, RecommendStyleData>{};
  var nextSeq = legacyState.styleSequence;
  if (nextSeq < 1) nextSeq = 1;

  final nextActiveFeedback = unionFeedback(
    legacyState.feedback,
    sqliteByStyle[legacyState.activeStyleId],
  );
  for (final entry in legacyState.otherStyles.entries) {
    final styleId = entry.key;
    final data = entry.value;
    nextOtherStyles[styleId] = RecommendStyleData(
      id: data.id,
      feedback: unionFeedback(data.feedback, sqliteByStyle[styleId]),
      folderSnapshot: data.folderSnapshot,
      importedTags: data.importedTags,
      updatedAtMs: data.updatedAtMs,
      includeImplicitHistory: data.includeImplicitHistory,
    );
  }

  var overflowDefaultFeedback = nextActiveFeedback;
  for (final entry in sqliteByStyle.entries) {
    final styleId = entry.key;
    if (styleId == legacyState.activeStyleId ||
        nextOtherStyles.containsKey(styleId)) {
      continue;
    }
    if (entry.value.isEmpty) {
      continue;
    }
    if (nextStyleNames.length >= maxRecommendStyles) {
      if (legacyState.activeStyleId == recommendDefaultStyleId) {
        overflowDefaultFeedback = unionFeedback(
          overflowDefaultFeedback,
          entry.value,
        );
      } else {
        final fallback =
            nextOtherStyles[recommendDefaultStyleId] ??
            const RecommendStyleData(id: recommendDefaultStyleId);
        nextOtherStyles[recommendDefaultStyleId] = RecommendStyleData(
          id: recommendDefaultStyleId,
          feedback: unionFeedback(fallback.feedback, entry.value),
          folderSnapshot: fallback.folderSnapshot,
          importedTags: fallback.importedTags,
          updatedAtMs: fallback.updatedAtMs >= sqliteLatestAt
              ? fallback.updatedAtMs
              : sqliteLatestAt,
          includeImplicitHistory: fallback.includeImplicitHistory,
        );
      }
      continue;
    }
    nextStyleNames[styleId] = styleId;
    nextOtherStyles[styleId] = RecommendStyleData(
      id: styleId,
      feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(entry.value),
      updatedAtMs: sqliteLatestAt,
    );
    if (styleId.startsWith('s')) {
      final parsed = int.tryParse(styleId.substring(1));
      if (parsed != null && parsed >= nextSeq) {
        nextSeq = parsed + 1;
      }
    }
  }

  final maxUpdatedAt = legacyState.updatedAtMs >= sqliteLatestAt
      ? legacyState.updatedAtMs
      : sqliteLatestAt;
  final usesProfiles =
      legacyState.usesStyleProfiles ||
      nextStyleNames.length > 1 ||
      legacyState.activeStyleId != recommendDefaultStyleId ||
      nextSeq > 1;
  return RecommendStoredState(
    enabled: legacyState.enabled,
    feedback: overflowDefaultFeedback,
    folderSnapshot: legacyState.folderSnapshot,
    importedTags: legacyState.importedTags,
    updatedAtMs: maxUpdatedAt,
    includeImplicitHistory: legacyState.includeImplicitHistory,
    activeStyleId: legacyState.activeStyleId,
    styleNames: Map<String, String>.unmodifiable(nextStyleNames),
    otherStyles: Map<String, RecommendStyleData>.unmodifiable(nextOtherStyles),
    styleSequence: nextSeq,
    rev: legacyState.rev,
    usesStyleProfiles: usesProfiles,
  );
}

/// Bounded per-account tombstone record preventing legacy recovery and Cloud
/// Sync merges from resurrecting intentionally retracted feedback votes,
/// deleted styles, removed imported tags, or cleared folder snapshots.
class _RecommendTombstones {
  final Map<String, List<int>> retractedFeedbackByStyle;
  final Map<String, Map<int, int>> retractedFeedbackAtByStyle;
  final List<String> deletedStyleIds;
  final Map<String, int> deletedStyleAtById;
  final List<String> deletedStyleNamesLower;
  final Map<String, Map<String, int>> removedOrdTagsAtByStyle;
  final Map<String, Map<String, int>> removedExcTagsAtByStyle;
  final Map<String, int> folderClearedAtByStyle;

  const _RecommendTombstones({
    this.retractedFeedbackByStyle = const <String, List<int>>{},
    this.retractedFeedbackAtByStyle = const <String, Map<int, int>>{},
    this.deletedStyleIds = const <String>[],
    this.deletedStyleAtById = const <String, int>{},
    this.deletedStyleNamesLower = const <String>[],
    this.removedOrdTagsAtByStyle = const <String, Map<String, int>>{},
    this.removedExcTagsAtByStyle = const <String, Map<String, int>>{},
    this.folderClearedAtByStyle = const <String, int>{},
  });

  static const _RecommendTombstones empty = _RecommendTombstones();

  bool get isEmpty =>
      retractedFeedbackByStyle.isEmpty &&
      retractedFeedbackAtByStyle.isEmpty &&
      deletedStyleIds.isEmpty &&
      deletedStyleAtById.isEmpty &&
      deletedStyleNamesLower.isEmpty &&
      removedOrdTagsAtByStyle.isEmpty &&
      removedExcTagsAtByStyle.isEmpty &&
      folderClearedAtByStyle.isEmpty;

  bool isStyleDeleted({required String styleId, required String styleName}) {
    if (styleId.isNotEmpty &&
        (deletedStyleIds.contains(styleId) ||
            deletedStyleAtById.containsKey(styleId))) {
      return true;
    }
    final normalizedName = styleName.trim().toLowerCase();
    if (normalizedName.isNotEmpty &&
        deletedStyleNamesLower.contains(normalizedName)) {
      return true;
    }
    return false;
  }

  bool isFeedbackRetracted({required String styleId, required int workId}) {
    if (styleId.isEmpty || workId <= 0) {
      return false;
    }
    final map = retractedFeedbackAtByStyle[styleId];
    if (map != null && map.containsKey(workId)) {
      return true;
    }
    final list = retractedFeedbackByStyle[styleId];
    return list != null && list.contains(workId);
  }

  _RecommendTombstones recordRetractedFeedback({
    required String styleId,
    required int workId,
    int? atMs,
  }) {
    if (styleId.isEmpty || workId <= 0) {
      return this;
    }
    final stamp = (atMs != null && atMs > 0)
        ? atMs
        : DateTime.now().millisecondsSinceEpoch;
    final nextByStyle = <String, List<int>>{
      for (final entry in retractedFeedbackByStyle.entries)
        entry.key: List<int>.of(entry.value),
    };
    final list = nextByStyle.putIfAbsent(styleId, () => <int>[]);
    list.remove(workId);
    list.add(workId);
    if (list.length > _maxRecommendTombstoneWorkIdsPerStyle) {
      list.removeRange(0, list.length - _maxRecommendTombstoneWorkIdsPerStyle);
    }
    while (nextByStyle.length > _maxRecommendTombstoneStyles) {
      nextByStyle.remove(nextByStyle.keys.first);
    }
    final nextAtByStyle = <String, Map<int, int>>{
      for (final entry in retractedFeedbackAtByStyle.entries)
        entry.key: Map<int, int>.of(entry.value),
    };
    final atMap = nextAtByStyle.putIfAbsent(styleId, () => <int, int>{});
    atMap[workId] = stamp;
    _trimIntStampMap(atMap, _maxRecommendTombstoneWorkIdsPerStyle);
    while (nextAtByStyle.length > _maxRecommendTombstoneStyles) {
      nextAtByStyle.remove(nextAtByStyle.keys.first);
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle:
          Map<String, List<int>>.unmodifiable(<String, List<int>>{
            for (final entry in nextByStyle.entries)
              entry.key: List<int>.unmodifiable(entry.value),
          }),
      retractedFeedbackAtByStyle:
          Map<String, Map<int, int>>.unmodifiable(<String, Map<int, int>>{
            for (final entry in nextAtByStyle.entries)
              entry.key: Map<int, int>.unmodifiable(entry.value),
          }),
      deletedStyleIds: deletedStyleIds,
      deletedStyleAtById: deletedStyleAtById,
      deletedStyleNamesLower: deletedStyleNamesLower,
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: folderClearedAtByStyle,
    );
  }

  _RecommendTombstones clearRetractedFeedback({
    required String styleId,
    required int workId,
  }) {
    if (!isFeedbackRetracted(styleId: styleId, workId: workId)) {
      return this;
    }
    final nextByStyle = <String, List<int>>{
      for (final entry in retractedFeedbackByStyle.entries)
        entry.key: List<int>.of(entry.value),
    };
    final list = nextByStyle[styleId];
    if (list != null) {
      list.remove(workId);
      if (list.isEmpty) {
        nextByStyle.remove(styleId);
      }
    }
    final nextAtByStyle = <String, Map<int, int>>{
      for (final entry in retractedFeedbackAtByStyle.entries)
        entry.key: Map<int, int>.of(entry.value),
    };
    final atMap = nextAtByStyle[styleId];
    if (atMap != null) {
      atMap.remove(workId);
      if (atMap.isEmpty) {
        nextAtByStyle.remove(styleId);
      }
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle:
          Map<String, List<int>>.unmodifiable(<String, List<int>>{
            for (final entry in nextByStyle.entries)
              entry.key: List<int>.unmodifiable(entry.value),
          }),
      retractedFeedbackAtByStyle:
          Map<String, Map<int, int>>.unmodifiable(<String, Map<int, int>>{
            for (final entry in nextAtByStyle.entries)
              entry.key: Map<int, int>.unmodifiable(entry.value),
          }),
      deletedStyleIds: deletedStyleIds,
      deletedStyleAtById: deletedStyleAtById,
      deletedStyleNamesLower: deletedStyleNamesLower,
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: folderClearedAtByStyle,
    );
  }

  _RecommendTombstones recordDeletedStyle({
    required String styleId,
    required String styleName,
    int? atMs,
  }) {
    final stamp = (atMs != null && atMs > 0)
        ? atMs
        : DateTime.now().millisecondsSinceEpoch;
    final nextIds = List<String>.of(deletedStyleIds);
    final nextIdAt = Map<String, int>.of(deletedStyleAtById);
    final nextNames = List<String>.of(deletedStyleNamesLower);
    final cleanId = styleId.trim();
    if (cleanId.isNotEmpty && cleanId != recommendDefaultStyleId) {
      nextIds.remove(cleanId);
      nextIds.add(cleanId);
      if (nextIds.length > _maxRecommendTombstoneStyles) {
        nextIds.removeRange(0, nextIds.length - _maxRecommendTombstoneStyles);
      }
      nextIdAt[cleanId] = stamp;
      _trimStringStampMap(nextIdAt, _maxRecommendTombstoneStyles);
    }
    final cleanName = styleName.trim().toLowerCase();
    if (cleanName.isNotEmpty) {
      nextNames.remove(cleanName);
      nextNames.add(cleanName);
      if (nextNames.length > _maxRecommendTombstoneStyles) {
        nextNames.removeRange(
          0,
          nextNames.length - _maxRecommendTombstoneStyles,
        );
      }
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle: retractedFeedbackByStyle,
      retractedFeedbackAtByStyle: retractedFeedbackAtByStyle,
      deletedStyleIds: List<String>.unmodifiable(nextIds),
      deletedStyleAtById: Map<String, int>.unmodifiable(nextIdAt),
      deletedStyleNamesLower: List<String>.unmodifiable(nextNames),
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: folderClearedAtByStyle,
    );
  }

  _RecommendTombstones clearDeletedStyle({String? styleId, String? styleName}) {
    final cleanId = styleId?.trim() ?? '';
    final cleanName = styleName?.trim().toLowerCase() ?? '';
    final hasId =
        cleanId.isNotEmpty &&
        (deletedStyleIds.contains(cleanId) ||
            deletedStyleAtById.containsKey(cleanId));
    final hasName =
        cleanName.isNotEmpty && deletedStyleNamesLower.contains(cleanName);
    if (!hasId && !hasName) {
      return this;
    }
    final nextIds = List<String>.of(deletedStyleIds);
    final nextIdAt = Map<String, int>.of(deletedStyleAtById);
    if (hasId) {
      nextIds.remove(cleanId);
      nextIdAt.remove(cleanId);
    }
    final nextNames = List<String>.of(deletedStyleNamesLower);
    if (hasName) {
      nextNames.remove(cleanName);
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle: retractedFeedbackByStyle,
      retractedFeedbackAtByStyle: retractedFeedbackAtByStyle,
      deletedStyleIds: List<String>.unmodifiable(nextIds),
      deletedStyleAtById: Map<String, int>.unmodifiable(nextIdAt),
      deletedStyleNamesLower: List<String>.unmodifiable(nextNames),
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: folderClearedAtByStyle,
    );
  }

  _RecommendTombstones recordFolderCleared({
    required String styleId,
    required int atMs,
  }) {
    final cleanId = styleId.trim();
    if (cleanId.isEmpty || atMs <= 0) {
      return this;
    }
    final next = Map<String, int>.of(folderClearedAtByStyle);
    next[cleanId] = atMs;
    _trimStringStampMap(next, _maxRecommendTombstoneStyles);
    return _RecommendTombstones(
      retractedFeedbackByStyle: retractedFeedbackByStyle,
      retractedFeedbackAtByStyle: retractedFeedbackAtByStyle,
      deletedStyleIds: deletedStyleIds,
      deletedStyleAtById: deletedStyleAtById,
      deletedStyleNamesLower: deletedStyleNamesLower,
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: Map<String, int>.unmodifiable(next),
    );
  }

  _RecommendTombstones clearFolderCleared({required String styleId}) {
    final cleanId = styleId.trim();
    if (cleanId.isEmpty || !folderClearedAtByStyle.containsKey(cleanId)) {
      return this;
    }
    final next = Map<String, int>.of(folderClearedAtByStyle)..remove(cleanId);
    return _RecommendTombstones(
      retractedFeedbackByStyle: retractedFeedbackByStyle,
      retractedFeedbackAtByStyle: retractedFeedbackAtByStyle,
      deletedStyleIds: deletedStyleIds,
      deletedStyleAtById: deletedStyleAtById,
      deletedStyleNamesLower: deletedStyleNamesLower,
      removedOrdTagsAtByStyle: removedOrdTagsAtByStyle,
      removedExcTagsAtByStyle: removedExcTagsAtByStyle,
      folderClearedAtByStyle: Map<String, int>.unmodifiable(next),
    );
  }

  _RecommendTombstones updateImportedTagTombstones({
    required String styleId,
    required Iterable<String> addedOrd,
    required Iterable<String> removedOrd,
    required Iterable<String> addedExc,
    required Iterable<String> removedExc,
    required int atMs,
  }) {
    final cleanId = styleId.trim();
    if (cleanId.isEmpty || atMs <= 0) {
      return this;
    }
    final nextOrd = _updateTagTombstoneMap(
      removedOrdTagsAtByStyle,
      styleId: cleanId,
      added: addedOrd,
      removed: removedOrd,
      atMs: atMs,
    );
    final nextExc = _updateTagTombstoneMap(
      removedExcTagsAtByStyle,
      styleId: cleanId,
      added: addedExc,
      removed: removedExc,
      atMs: atMs,
    );
    if (identical(nextOrd, removedOrdTagsAtByStyle) &&
        identical(nextExc, removedExcTagsAtByStyle)) {
      return this;
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle: retractedFeedbackByStyle,
      retractedFeedbackAtByStyle: retractedFeedbackAtByStyle,
      deletedStyleIds: deletedStyleIds,
      deletedStyleAtById: deletedStyleAtById,
      deletedStyleNamesLower: deletedStyleNamesLower,
      removedOrdTagsAtByStyle: nextOrd,
      removedExcTagsAtByStyle: nextExc,
      folderClearedAtByStyle: folderClearedAtByStyle,
    );
  }

  static Map<String, Map<String, int>> _updateTagTombstoneMap(
    Map<String, Map<String, int>> current, {
    required String styleId,
    required Iterable<String> added,
    required Iterable<String> removed,
    required int atMs,
  }) {
    var changed = false;
    final next = <String, Map<String, int>>{
      for (final entry in current.entries)
        entry.key: Map<String, int>.of(entry.value),
    };
    final map = next[styleId] ?? <String, int>{};
    for (final tag in added) {
      if (map.remove(tag) != null) {
        changed = true;
      }
    }
    for (final tag in removed) {
      if (tag.isNotEmpty) {
        map[tag] = atMs;
        changed = true;
      }
    }
    if (!changed) {
      return current;
    }
    if (map.isEmpty) {
      next.remove(styleId);
    } else {
      _trimStringStampMap(map, 150);
      next[styleId] = map;
      while (next.length > _maxRecommendTombstoneStyles) {
        next.remove(next.keys.first);
      }
    }
    return Map<String, Map<String, int>>.unmodifiable(
      <String, Map<String, int>>{
        for (final entry in next.entries)
          entry.key: Map<String, int>.unmodifiable(entry.value),
      },
    );
  }

  static void _trimIntStampMap(Map<int, int> map, int cap) {
    if (map.length <= cap) {
      return;
    }
    final ranked = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    map
      ..clear()
      ..addEntries(ranked.take(cap));
  }

  static void _trimStringStampMap(Map<String, int> map, int cap) {
    if (map.length <= cap) {
      return;
    }
    final ranked = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    map
      ..clear()
      ..addEntries(ranked.take(cap));
  }

  String toJsonString() {
    return jsonEncode(<String, Object?>{
      'v': 1,
      if (retractedFeedbackByStyle.isNotEmpty) 'fb': retractedFeedbackByStyle,
      if (retractedFeedbackAtByStyle.isNotEmpty)
        'fbAt': <String, Map<String, int>>{
          for (final entry in retractedFeedbackAtByStyle.entries)
            entry.key: <String, int>{
              for (final item in entry.value.entries) '${item.key}': item.value,
            },
        },
      if (deletedStyleIds.isNotEmpty) 'sids': deletedStyleIds,
      if (deletedStyleAtById.isNotEmpty) 'sidsAt': deletedStyleAtById,
      if (deletedStyleNamesLower.isNotEmpty) 'snames': deletedStyleNamesLower,
      if (removedOrdTagsAtByStyle.isNotEmpty) 'ordAt': removedOrdTagsAtByStyle,
      if (removedExcTagsAtByStyle.isNotEmpty) 'excAt': removedExcTagsAtByStyle,
      if (folderClearedAtByStyle.isNotEmpty) 'fclrAt': folderClearedAtByStyle,
    });
  }

  static _RecommendTombstones fromJsonString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return empty;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return empty;
    }
    if (decoded is! Map) {
      return empty;
    }
    final byStyle = <String, List<int>>{};
    final fbAtByStyle = <String, Map<int, int>>{};
    final rawFb = decoded['fb'];
    if (rawFb is Map) {
      for (final entry in rawFb.entries) {
        if (byStyle.length >= _maxRecommendTombstoneStyles) {
          break;
        }
        final styleId = entry.key is String ? (entry.key as String).trim() : '';
        final rawIds = entry.value;
        if (styleId.isEmpty || rawIds is! List) {
          continue;
        }
        final seen = <int>{};
        final ids = <int>[];
        for (final item in rawIds) {
          if (item is int && item > 0 && seen.add(item)) {
            ids.add(item);
          }
        }
        if (ids.length > _maxRecommendTombstoneWorkIdsPerStyle) {
          ids.removeRange(
            0,
            ids.length - _maxRecommendTombstoneWorkIdsPerStyle,
          );
        }
        if (ids.isNotEmpty) {
          byStyle[styleId] = List<int>.unmodifiable(ids);
        }
      }
    }
    final rawFbAt = decoded['fbAt'];
    if (rawFbAt is Map) {
      for (final entry in rawFbAt.entries) {
        if (fbAtByStyle.length >= _maxRecommendTombstoneStyles) {
          break;
        }
        final styleId = entry.key is String ? (entry.key as String).trim() : '';
        final rawMap = entry.value;
        if (styleId.isEmpty || rawMap is! Map) {
          continue;
        }
        final map = <int, int>{};
        for (final item in rawMap.entries) {
          final workId = int.tryParse(item.key.toString());
          final at = item.value is int ? item.value as int : null;
          if (workId != null && workId > 0 && at != null && at > 0) {
            map[workId] = at;
          }
        }
        _trimIntStampMap(map, _maxRecommendTombstoneWorkIdsPerStyle);
        if (map.isNotEmpty) {
          fbAtByStyle[styleId] = Map<int, int>.unmodifiable(map);
          byStyle.putIfAbsent(styleId, () => List<int>.unmodifiable(map.keys));
        }
      }
    }
    final sids = <String>[];
    final seenSids = <String>{};
    final rawSids = decoded['sids'];
    if (rawSids is List) {
      for (final item in rawSids) {
        if (item is String) {
          final clean = item.trim();
          if (clean.isNotEmpty &&
              clean != recommendDefaultStyleId &&
              seenSids.add(clean)) {
            sids.add(clean);
          }
        }
      }
      if (sids.length > _maxRecommendTombstoneStyles) {
        sids.removeRange(0, sids.length - _maxRecommendTombstoneStyles);
      }
    }
    final sidsAt = <String, int>{};
    final rawSidsAt = decoded['sidsAt'];
    if (rawSidsAt is Map) {
      for (final entry in rawSidsAt.entries) {
        final clean = entry.key.toString().trim();
        final at = entry.value is int ? entry.value as int : null;
        if (clean.isNotEmpty &&
            clean != recommendDefaultStyleId &&
            at != null &&
            at > 0) {
          sidsAt[clean] = at;
          if (seenSids.add(clean)) {
            sids.add(clean);
          }
        }
      }
      _trimStringStampMap(sidsAt, _maxRecommendTombstoneStyles);
      if (sids.length > _maxRecommendTombstoneStyles) {
        sids.removeRange(0, sids.length - _maxRecommendTombstoneStyles);
      }
    }
    final snames = <String>[];
    final seenSnames = <String>{};
    final rawSnames = decoded['snames'];
    if (rawSnames is List) {
      for (final item in rawSnames) {
        if (item is String) {
          final clean = item.trim().toLowerCase();
          if (clean.isNotEmpty && seenSnames.add(clean)) {
            snames.add(clean);
          }
        }
      }
      if (snames.length > _maxRecommendTombstoneStyles) {
        snames.removeRange(0, snames.length - _maxRecommendTombstoneStyles);
      }
    }
    Map<String, Map<String, int>> parseTagStampMap(Object? raw) {
      if (raw is! Map) {
        return const <String, Map<String, int>>{};
      }
      final out = <String, Map<String, int>>{};
      for (final entry in raw.entries) {
        if (out.length >= _maxRecommendTombstoneStyles) {
          break;
        }
        final styleId = entry.key.toString().trim();
        final inner = entry.value;
        if (styleId.isEmpty || inner is! Map) {
          continue;
        }
        final tags = <String, int>{};
        for (final item in inner.entries) {
          final tag = item.key.toString();
          final at = item.value is int ? item.value as int : null;
          if (tag.isNotEmpty && at != null && at > 0) {
            tags[tag] = at;
          }
        }
        _trimStringStampMap(tags, 150);
        if (tags.isNotEmpty) {
          out[styleId] = Map<String, int>.unmodifiable(tags);
        }
      }
      return Map<String, Map<String, int>>.unmodifiable(out);
    }

    final ordAt = parseTagStampMap(decoded['ordAt']);
    final excAt = parseTagStampMap(decoded['excAt']);
    final fclrAt = <String, int>{};
    final rawFclrAt = decoded['fclrAt'];
    if (rawFclrAt is Map) {
      for (final entry in rawFclrAt.entries) {
        final styleId = entry.key.toString().trim();
        final at = entry.value is int ? entry.value as int : null;
        if (styleId.isNotEmpty && at != null && at > 0) {
          fclrAt[styleId] = at;
        }
      }
      _trimStringStampMap(fclrAt, _maxRecommendTombstoneStyles);
    }
    if (byStyle.isEmpty &&
        fbAtByStyle.isEmpty &&
        sids.isEmpty &&
        sidsAt.isEmpty &&
        snames.isEmpty &&
        ordAt.isEmpty &&
        excAt.isEmpty &&
        fclrAt.isEmpty) {
      return empty;
    }
    return _RecommendTombstones(
      retractedFeedbackByStyle: Map<String, List<int>>.unmodifiable(byStyle),
      retractedFeedbackAtByStyle: Map<String, Map<int, int>>.unmodifiable(
        fbAtByStyle,
      ),
      deletedStyleIds: List<String>.unmodifiable(sids),
      deletedStyleAtById: Map<String, int>.unmodifiable(sidsAt),
      deletedStyleNamesLower: List<String>.unmodifiable(snames),
      removedOrdTagsAtByStyle: ordAt,
      removedExcTagsAtByStyle: excAt,
      folderClearedAtByStyle: Map<String, int>.unmodifiable(fclrAt),
    );
  }
}

/// Merges ONLY missing legacy feedback entries into [current] without
/// overwriting any existing v1.3.x feedback entry, folder snapshot, imported
/// tags, or switch state. Returns `null` if nothing new was added.
RecommendStoredState? _mergeLegacyFeedbackOnly({
  required RecommendStoredState current,
  required RecommendStoredState legacy,
  required int nowMs,
  _RecommendTombstones tombstones = _RecommendTombstones.empty,
}) {
  final mergedNames = <String, String>{...current.styleNames};
  final mergedData = <String, RecommendStyleData>{
    for (final id in current.styleNames.keys) id: _styleDataOf(current, id),
  };
  var nextSeq = _initLegacyMergeNextSeq(current, legacy);
  var addedAny = false;

  void mergeFeedbackInto(
    String targetId,
    String legacyId,
    Map<int, RecommendFeedbackEntry> incomingFeedback,
  ) {
    if (incomingFeedback.isEmpty) return;
    final existing = mergedData[targetId] ?? RecommendStyleData(id: targetId);
    final nextFeedback = <int, RecommendFeedbackEntry>{...existing.feedback};
    var styleChanged = false;
    for (final entry in incomingFeedback.entries) {
      final incoming = entry.value;
      if (!incoming.isValid) continue;
      // Preserve any feedback entry already present in v1.3.x.
      if (nextFeedback.containsKey(entry.key)) {
        continue;
      }
      if (tombstones.isFeedbackRetracted(
            styleId: targetId,
            workId: entry.key,
          ) ||
          tombstones.isFeedbackRetracted(
            styleId: legacyId,
            workId: entry.key,
          )) {
        continue;
      }
      nextFeedback[entry.key] = incoming;
      styleChanged = true;
      addedAny = true;
    }
    if (styleChanged) {
      mergedData[targetId] = RecommendStyleData(
        id: targetId,
        feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(nextFeedback),
        folderSnapshot: existing.folderSnapshot,
        importedTags: existing.importedTags,
        updatedAtMs: existing.updatedAtMs,
        includeImplicitHistory: existing.includeImplicitHistory,
      );
    }
  }

  for (final entry in legacy.styleNames.entries) {
    final legacyId = entry.key;
    final legacyName = entry.value;
    final legacyStyle = _styleDataOf(legacy, legacyId);
    if (legacyStyle.feedback.isEmpty) {
      continue;
    }
    if (legacyId != recommendDefaultStyleId &&
        tombstones.isStyleDeleted(styleId: legacyId, styleName: legacyName)) {
      continue;
    }
    final matchedId = _findMatchingMergedStyleId(
      mergedNames,
      legacyId: legacyId,
      legacyName: legacyName,
    );
    if (matchedId != null) {
      mergeFeedbackInto(matchedId, legacyId, legacyStyle.feedback);
      continue;
    }
    if (mergedNames.length >= maxRecommendStyles) {
      mergeFeedbackInto(
        recommendDefaultStyleId,
        legacyId,
        legacyStyle.feedback,
      );
      continue;
    }
    final allocated = _allocateLegacyStyleId(
      mergedNames,
      legacyId: legacyId,
      nextSeq: nextSeq,
    );
    final targetId = allocated.targetId;
    nextSeq = allocated.nextSeq;
    final filteredFeedback = <int, RecommendFeedbackEntry>{
      for (final fbEntry in legacyStyle.feedback.entries)
        if (fbEntry.value.isValid &&
            !tombstones.isFeedbackRetracted(
              styleId: targetId,
              workId: fbEntry.key,
            ) &&
            !tombstones.isFeedbackRetracted(
              styleId: legacyId,
              workId: fbEntry.key,
            ))
          fbEntry.key: fbEntry.value,
    };
    if (filteredFeedback.isEmpty) {
      continue;
    }
    mergedNames[targetId] = legacyName;
    mergedData[targetId] = RecommendStyleData(
      id: targetId,
      feedback: Map<int, RecommendFeedbackEntry>.unmodifiable(filteredFeedback),
      updatedAtMs: legacyStyle.updatedAtMs,
    );
    addedAny = true;
  }

  if (!addedAny) {
    return null;
  }

  return _assembleMergedLegacyState(
    current: current,
    legacy: legacy,
    mergedNames: mergedNames,
    mergedData: mergedData,
    nextSeq: nextSeq,
    nowMs: nowMs,
    enabled: current.enabled,
    includeLegacyUsesStyleProfiles: false,
  );
}
