import 'dart:collection';

import 'package:flutter/foundation.dart' show ChangeNotifier, visibleForTesting;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart' show FetchComicResult;

/// Read-only shelf fetcher matching [account.favoriteList].
typedef FavoriteListFetcher =
    Future<FetchComicResult> Function({
      required String host,
      required int partitionId,
      required int page,
      account.AccountSessionToken? expectedSession,
    });

/// Optional read-only single-work authenticated lookup used only when page-1
/// shelf evidence is incomplete (`maxPage > 1`) for works on page 2+.
/// Must return `true` (favorited), `false` (confirmed absent), or `null`
/// (unknown / unverified), and must NEVER call mutation endpoints.
typedef FavoriteItemProbe =
    Future<bool?> Function(account.AccountSessionToken token, int comicId);

/// Process-wide favorite membership store. Callers must not call [dispose].
final FavoriteMembership favorites = FavoriteMembership(
  itemProbe: _defaultItemProbe,
);

Future<bool?> _defaultItemProbe(
  account.AccountSessionToken token,
  int comicId,
) async {
  try {
    return await account.favoriteStatus(
      host: token.origin,
      comicId: comicId,
      expectedSession: token,
    );
  } catch (_) {
    return null;
  }
}

@visibleForTesting
void resetFavoriteMembershipForTest() {
  favorites
    ..itemProbe = _defaultItemProbe
    ..resetForTest();
}

/// Outcome of starting a favorite-add attempt for a (work, folder) pair.
enum FavoriteAddStart { fresh, recheck, busy, stale }

typedef _Entry = ({bool value, DateTime expiresAt, int seq, int removalSeq});
typedef _Page1Outcome = ({int seq, bool complete});

class _Session {
  final LinkedHashMap<int, _Entry> entries = LinkedHashMap<int, _Entry>();
  final Map<int, Future<bool?>> inFlightItems = <int, Future<bool?>>{};
  final LinkedHashMap<(int, int), bool> addAttempts =
      LinkedHashMap<(int, int), bool>();
  final Set<(int, int)> activeAdds = <(int, int)>{};
  Future<_Page1Outcome?>? inFlightPage1;
  DateTime? page1Until;
  bool page1Complete = false;
  int page1Seq = 0;
  int writeSeq = 0;
  int evictedSeq = 0;
  bool active = true;

  void noteEvicted(int seq) {
    if (seq > evictedSeq) evictedSeq = seq;
  }

  bool wasWrittenAfter(int comicId, int seq) {
    final cur = entries[comicId];
    return cur != null ? cur.seq > seq : evictedSeq > seq;
  }

  void put(int comicId, _Entry entry, int maxEntries) {
    entries.remove(comicId);
    entries[comicId] = entry;
    while (entries.length > maxEntries) {
      final oldest = entries.remove(entries.keys.first)!;
      noteEvicted(oldest.seq);
      page1Until = null;
    }
  }

  void recordAddAttempt((int, int) key, int maxEntries) {
    addAttempts.remove(key);
    addAttempts[key] = true;
    while (addAttempts.length > maxEntries) {
      addAttempts.remove(addAttempts.keys.first);
    }
  }

  void clearAddAttemptsForComic(int comicId) {
    addAttempts.removeWhere((key, _) => key.$1 == comicId);
  }

  void disposeBucket() {
    active = false;
    inFlightPage1 = null;
    inFlightItems.clear();
    addAttempts.clear();
    activeAdds.clear();
  }
}

/// Bounded, in-memory, session-scoped favorite membership store.
///
/// Keyed by [account.AccountSessionToken], guarded by [account.isCurrentSession],
/// bounded by session/entry caps and TTL, and never persisted to storage.
class FavoriteMembership extends ChangeNotifier {
  final bool Function(account.AccountSessionToken token) _isCurrentSession;
  final FavoriteListFetcher _fetchFavoriteList;
  final DateTime Function() _now;
  final Duration _ttl;
  final int _maxSessions;
  final int _maxEntries;

  /// Optional read-only authenticated lookup for page 2+ works when page 1 is
  /// incomplete (`maxPage > 1`). Defaults to `null` (leaves page 2+ unknown).
  FavoriteItemProbe? itemProbe;

  final LinkedHashMap<account.AccountSessionToken, _Session> _sessions =
      LinkedHashMap<account.AccountSessionToken, _Session>();

  int _revision = 0;
  int _seq = 0;

  FavoriteMembership({
    bool Function(account.AccountSessionToken token)? isCurrentSession,
    FavoriteListFetcher? fetchFavoriteList,
    this.itemProbe,
    DateTime Function()? now,
    Duration ttl = const Duration(minutes: 5),
    int maxSessions = 4,
    int maxEntriesPerSession = 512,
  }) : _isCurrentSession = isCurrentSession ?? account.isCurrentSession,
       _fetchFavoriteList = fetchFavoriteList ?? account.favoriteList,
       _now = now ?? DateTime.now,
       _ttl = ttl,
       _maxSessions = maxSessions < 1 ? 1 : maxSessions,
       _maxEntries = maxEntriesPerSession < 1 ? 1 : maxEntriesPerSession;

  /// Increments only on explicit [added] or [removed] calls for an active
  /// session. Listeners are also notified on shelf page and probe updates.
  int get revision => _revision;

  /// `true` if confirmed favorited, `false` if known absent, or `null` if
  /// unknown, expired, or [token] is stale.
  bool? contains(account.AccountSessionToken token, int comicId) {
    _pruneStale();
    if (comicId <= 0 || !_isCurrentSession(token)) return null;
    final bucket = _sessions.remove(token);
    if (bucket == null) return null;
    _sessions[token] = bucket;
    return _validEntry(bucket, comicId, _now(), touch: true)?.value;
  }

  /// Monotonic stamp of the last confirmed explicit removal of [comicId] under
  /// [token], or `0` when none is recorded. Read-only probe/page writes and
  /// [added] clear it, so fresh read-only negatives never advance this stamp.
  int explicitRemovalStamp(account.AccountSessionToken token, int comicId) {
    _pruneStale();
    if (comicId <= 0 || !_isCurrentSession(token)) return 0;
    final bucket = _sessions[token];
    if (bucket == null) return 0;
    return _validEntry(bucket, comicId, _now())?.removalSeq ?? 0;
  }

  /// Records positive membership evidence from an authenticated shelf page.
  /// Never marks absent works `false` and never changes [revision].
  void recordPage(account.AccountSessionToken token, Iterable<int> comicIds) {
    _pruneStale();
    if (!_isCurrentSession(token)) return;
    final now = _now();
    _Session? bucket;
    var changed = false;

    for (final id in comicIds) {
      if (id <= 0) continue;
      bucket ??= _obtain(token);
      final prev = _validEntry(bucket, id, now);
      final seq = ++_seq;
      bucket.writeSeq = seq;
      bucket.put(
        id,
        (
          value: true,
          expiresAt: now.add(_ttl),
          seq: seq,
          removalSeq: 0,
        ),
        _maxEntries,
      );
      if (prev?.value != true) {
        if (bucket.page1Complete) bucket.page1Until = null;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Records a confirmed favorite addition, bumping [revision] and notifying.
  void added(account.AccountSessionToken token, int comicId) =>
      _mutate(token, comicId, true);

  /// Records a confirmed favorite removal, bumping [revision] and notifying.
  void removed(account.AccountSessionToken token, int comicId) =>
      _mutate(token, comicId, false);

  /// Starts an add attempt for [comicId] into [folderId] under [token].
  ///
  /// Returns [FavoriteAddStart.stale] for invalid input or a non-current
  /// session, [FavoriteAddStart.busy] while another attempt for the same
  /// token/work/folder is active, [FavoriteAddStart.recheck] when this session
  /// already attempted the same pair, and [FavoriteAddStart.fresh] otherwise.
  FavoriteAddStart beginAdd(
    account.AccountSessionToken token,
    int comicId,
    int folderId,
  ) {
    _pruneStale();
    if (comicId <= 0 || folderId <= 0 || !_isCurrentSession(token)) {
      return FavoriteAddStart.stale;
    }
    final bucket = _obtain(token);
    final key = (comicId, folderId);
    if (bucket.activeAdds.contains(key)) return FavoriteAddStart.busy;
    final recheck = bucket.addAttempts.containsKey(key);
    bucket.activeAdds.add(key);
    bucket.recordAddAttempt(key, _maxEntries);
    return recheck ? FavoriteAddStart.recheck : FavoriteAddStart.fresh;
  }

  /// Releases the active add attempt for [comicId]/[folderId] if one exists.
  /// Safe to call in `finally` for a stale session or an unstarted attempt.
  void endAdd(
    account.AccountSessionToken token,
    int comicId,
    int folderId,
  ) {
    _pruneStale();
    if (!_isCurrentSession(token)) return;
    _sessions[token]?.activeAdds.remove((comicId, folderId));
  }

  void _mutate(account.AccountSessionToken token, int comicId, bool value) {
    _pruneStale();
    if (comicId <= 0 || !_isCurrentSession(token)) return;
    final bucket = _obtain(token);
    if (!value) bucket.clearAddAttemptsForComic(comicId);
    final seq = ++_seq;
    bucket.writeSeq = seq;
    bucket.page1Until = null;
    bucket.put(
      comicId,
      (
        value: value,
        expiresAt: _now().add(_ttl),
        seq: seq,
        removalSeq: value ? 0 : seq,
      ),
      _maxEntries,
    );
    _revision++;
    notifyListeners();
  }

  /// Optional bounded, read-only async recheck for [comicId] under [token].
  ///
  /// Reuses cached evidence and a fresh page-1 snapshot first, then coalesces
  /// onto one page-1 fetch (`partitionId: 0, page: 1`) guarded by
  /// `expectedSession`. When page 1 is incomplete (`maxPage > 1`) and
  /// [itemProbe] is set, runs a coalesced single-work lookup. Never calls
  /// mutations, never crawls shelf pages, and never infers `false` on partial
  /// or failed results.
  Future<bool?> probe(account.AccountSessionToken token, int comicId) async {
    _pruneStale();
    if (comicId <= 0 || !_isCurrentSession(token)) return null;

    final cached = contains(token, comicId);
    if (cached != null) return cached;

    final bucket = _obtain(token);
    final now = _now();
    final until = bucket.page1Until;
    if (until != null) {
      if (!now.isBefore(until)) {
        bucket.page1Until = null;
      } else if (!bucket.wasWrittenAfter(comicId, bucket.page1Seq)) {
        if (bucket.page1Complete) {
          _storeProbe(bucket, comicId, false, now, bucket.page1Seq);
          return false;
        }
        return _probeItem(token, bucket, comicId);
      }
    }

    final req = bucket.inFlightPage1 ?? _startPage1(token, bucket);
    final outcome = await req;
    if (!bucket.active ||
        !identical(_sessions[token], bucket) ||
        !_isCurrentSession(token)) {
      _pruneStale();
      return null;
    }

    final resolved = contains(token, comicId);
    if (resolved != null) return resolved;
    if (outcome == null || bucket.wasWrittenAfter(comicId, outcome.seq)) {
      return null;
    }
    if (outcome.complete) {
      _storeProbe(bucket, comicId, false, _now(), outcome.seq);
      return false;
    }
    return _probeItem(token, bucket, comicId);
  }

  Future<_Page1Outcome?> _startPage1(
    account.AccountSessionToken token,
    _Session bucket,
  ) {
    final startSeq = ++_seq;
    var done = false;
    var registered = false;
    late final Future<_Page1Outcome?> future;
    future = () async {
      try {
        final page = await _fetchFavoriteList(
          host: token.origin,
          partitionId: 0,
          page: 1,
          expectedSession: token,
        );
        if (!bucket.active ||
            !identical(_sessions[token], bucket) ||
            !_isCurrentSession(token)) {
          _pruneStale();
          return null;
        }
        final now = _now();
        final seen = <int>{};
        var truncated = false;
        var changed = false;
        for (final comic in page.comics) {
          final id = comic.id;
          if (id <= 0 || !seen.add(id)) continue;
          if (seen.length > _maxEntries) {
            truncated = true;
            continue;
          }
          if (bucket.wasWrittenAfter(id, startSeq)) continue;
          final prev = _validEntry(bucket, id, now);
          bucket.put(
            id,
            (
              value: true,
              expiresAt: now.add(_ttl),
              seq: startSeq,
              removalSeq: 0,
            ),
            _maxEntries,
          );
          if (prev?.value != true) changed = true;
        }
        final complete =
            page.currentPage == 1 && page.maxPage == 1 && !truncated;
        if (bucket.writeSeq <= startSeq && !truncated) {
          bucket.page1Seq = startSeq;
          bucket.page1Complete = complete;
          bucket.page1Until = now.add(_ttl);
        }
        if (registered && identical(bucket.inFlightPage1, future)) {
          bucket.inFlightPage1 = null;
        }
        if (changed) notifyListeners();
        return (seq: startSeq, complete: complete);
      } catch (_) {
        if (registered && identical(bucket.inFlightPage1, future)) {
          bucket.inFlightPage1 = null;
        }
        if (!_isCurrentSession(token)) _pruneStale();
        return null;
      } finally {
        done = true;
      }
    }();
    if (!done) {
      bucket.inFlightPage1 = future;
      registered = true;
    }
    return future;
  }

  Future<bool?> _probeItem(
    account.AccountSessionToken token,
    _Session bucket,
    int comicId,
  ) {
    final hook = itemProbe;
    if (hook == null ||
        !bucket.active ||
        !identical(_sessions[token], bucket) ||
        !_isCurrentSession(token)) {
      return Future<bool?>.value(null);
    }
    final existing = bucket.inFlightItems[comicId];
    if (existing != null) return existing;

    final startSeq = ++_seq;
    var done = false;
    final future = () async {
      try {
        final result = await hook(token, comicId);
        if (!bucket.active ||
            !identical(_sessions[token], bucket) ||
            !_isCurrentSession(token)) {
          _pruneStale();
          return null;
        }
        if (bucket.wasWrittenAfter(comicId, startSeq)) {
          return contains(token, comicId);
        }
        if (result == null) return null;
        _storeProbe(bucket, comicId, result, _now(), startSeq);
        return result;
      } catch (_) {
        if (!_isCurrentSession(token)) _pruneStale();
        return null;
      } finally {
        done = true;
        bucket.inFlightItems.remove(comicId);
      }
    }();
    if (!done) bucket.inFlightItems[comicId] = future;
    return future;
  }

  void _storeProbe(
    _Session bucket,
    int comicId,
    bool value,
    DateTime now,
    int seq,
  ) {
    final prev = _validEntry(bucket, comicId, now);
    bucket.put(
      comicId,
      (
        value: value,
        expiresAt: now.add(_ttl),
        seq: seq,
        removalSeq: 0,
      ),
      _maxEntries,
    );
    if (prev?.value != value) notifyListeners();
  }

  void _pruneStale() {
    if (_sessions.isEmpty) return;
    final stale = _sessions.keys
        .where((token) => !_isCurrentSession(token))
        .toList(growable: false);
    for (final token in stale) {
      _sessions.remove(token)?.disposeBucket();
    }
  }

  _Session _obtain(account.AccountSessionToken token) {
    final bucket = _sessions.remove(token) ?? _Session();
    _sessions[token] = bucket;
    while (_sessions.length > _maxSessions) {
      _sessions.remove(_sessions.keys.first)?.disposeBucket();
    }
    return bucket;
  }

  _Entry? _validEntry(
    _Session bucket,
    int comicId,
    DateTime now, {
    bool touch = false,
  }) {
    final entry = bucket.entries[comicId];
    if (entry == null) return null;
    if (!now.isBefore(entry.expiresAt)) {
      bucket.entries.remove(comicId);
      bucket.noteEvicted(entry.seq);
      bucket.page1Until = null;
      return null;
    }
    if (touch) {
      bucket.entries.remove(comicId);
      bucket.entries[comicId] = entry;
    }
    return entry;
  }

  @visibleForTesting
  void resetForTest({bool resetRevision = true}) {
    for (final bucket in _sessions.values) {
      bucket.disposeBucket();
    }
    _sessions.clear();
    _seq = 0;
    if (resetRevision) _revision = 0;
  }

  @visibleForTesting
  int get debugSessionCount => _sessions.length;

  @visibleForTesting
  int debugEntryCountFor(account.AccountSessionToken token) =>
      _sessions[token]?.entries.length ?? 0;
}
