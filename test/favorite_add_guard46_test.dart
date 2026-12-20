// Offline tests for lightweight in-memory favorite-add collision prevention.
// Synthetic tokens only; no account, network, disk, or credentials.
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_membership.dart' as fm;

const String _originA = 'https://add-guard-a.example.test';
const String _originB = 'https://add-guard-b.example.test';
const String _originC = 'https://add-guard-c.example.test';

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _SessionGuard {
  final Set<account.AccountSessionToken> active =
      <account.AccountSessionToken>{};

  bool isCurrent(account.AccountSessionToken token) => active.contains(token);
}

account.AccountSessionToken _token(
  String origin, [
  account.AccountService? service,
]) {
  final owner = service ?? account.AccountService(store: _MemorySessionStore());
  return owner.currentSessionToken(host: origin);
}

void main() {
  test('stale tokens and invalid ids return stale without recording attempts', () {
    final guard = _SessionGuard();
    final token = _token(_originA);
    guard.active.add(token);
    final m = fm.FavoriteMembership(isCurrentSession: guard.isCurrent);

    expect(m.beginAdd(token, 0, 5), fm.FavoriteAddStart.stale);
    expect(m.beginAdd(token, -1, 5), fm.FavoriteAddStart.stale);
    expect(m.beginAdd(token, 5, 0), fm.FavoriteAddStart.stale);
    expect(m.beginAdd(token, 5, -2), fm.FavoriteAddStart.stale);

    expect(m.beginAdd(token, 5, 3), fm.FavoriteAddStart.fresh);
    m.endAdd(token, 5, 3);

    guard.active.remove(token);
    expect(m.beginAdd(token, 5, 3), fm.FavoriteAddStart.stale);
    expect(m.beginAdd(token, 6, 3), fm.FavoriteAddStart.stale);
    // endAdd for a stale session or an unstarted lock is a safe no-op.
    m.endAdd(token, 5, 3);
    m.endAdd(token, 6, 3);

    // Pruning the stale session also discarded its locks and prior attempts.
    guard.active.add(token);
    expect(m.beginAdd(token, 5, 3), fm.FavoriteAddStart.fresh);
    m.endAdd(token, 5, 3);
  });

  test('concurrent attempts collide across routes while unrelated keys are independent', () {
    final guard = _SessionGuard();
    final service = account.AccountService(store: _MemorySessionStore());
    final tokenA = _token(_originA, service);
    final tokenB = _token(_originB, service);
    final tokenAOtherOwner = _token(_originA);
    guard.active.addAll(<account.AccountSessionToken>[
      tokenA,
      tokenB,
      tokenAOtherOwner,
    ]);
    final m = fm.FavoriteMembership(isCurrentSession: guard.isCurrent);

    expect(m.beginAdd(tokenA, 7, 1), fm.FavoriteAddStart.fresh);
    // Second route attempting the same token/work/folder is busy.
    expect(m.beginAdd(tokenA, 7, 1), fm.FavoriteAddStart.busy);
    // Different folder, work, origin, or session token stays independent.
    expect(m.beginAdd(tokenA, 7, 2), fm.FavoriteAddStart.fresh);
    expect(m.beginAdd(tokenA, 8, 1), fm.FavoriteAddStart.fresh);
    expect(m.beginAdd(tokenB, 7, 1), fm.FavoriteAddStart.fresh);
    expect(m.beginAdd(tokenAOtherOwner, 7, 1), fm.FavoriteAddStart.fresh);

    m.endAdd(tokenA, 7, 1);
    // Releasing the lock exposes the recorded previous attempt.
    expect(m.beginAdd(tokenA, 7, 1), fm.FavoriteAddStart.recheck);
    expect(m.beginAdd(tokenA, 7, 1), fm.FavoriteAddStart.busy);
    m.endAdd(tokenA, 7, 1);
    m.endAdd(tokenA, 7, 2);
    m.endAdd(tokenA, 8, 1);
    m.endAdd(tokenB, 7, 1);
    m.endAdd(tokenAOtherOwner, 7, 1);
  });

  test('same-folder repeat is recheck after any outcome and ignores time elapsed', () {
    final guard = _SessionGuard();
    final token = _token(_originA);
    guard.active.add(token);
    var now = DateTime(2026, 1, 1);
    final m = fm.FavoriteMembership(
      isCurrentSession: guard.isCurrent,
      now: () => now,
      ttl: const Duration(milliseconds: 5),
    );

    expect(m.beginAdd(token, 42, 3), fm.FavoriteAddStart.fresh);
    m.endAdd(token, 42, 3);

    // A later detail screen in the same session sees the prior attempt even
    // after the membership TTL elapsed; freshness is not timing based.
    now = now.add(const Duration(days: 30));
    expect(m.beginAdd(token, 42, 3), fm.FavoriteAddStart.recheck);
    m.endAdd(token, 42, 3);

    // A different folder for the same work is an independent first attempt.
    expect(m.beginAdd(token, 42, 4), fm.FavoriteAddStart.fresh);
    m.endAdd(token, 42, 4);
    expect(m.beginAdd(token, 42, 3), fm.FavoriteAddStart.recheck);
    m.endAdd(token, 42, 3);
  });

  test('confirmed removal clears only that comic flags under that session', () {
    final guard = _SessionGuard();
    final service = account.AccountService(store: _MemorySessionStore());
    final tokenA = _token(_originA, service);
    final tokenB = _token(_originB, service);
    final tokenAOtherOwner = _token(_originA);
    guard.active.addAll(<account.AccountSessionToken>[
      tokenA,
      tokenB,
      tokenAOtherOwner,
    ]);
    final m = fm.FavoriteMembership(isCurrentSession: guard.isCurrent);

    m.beginAdd(tokenA, 50, 1);
    m.endAdd(tokenA, 50, 1);
    m.beginAdd(tokenA, 50, 2);
    m.endAdd(tokenA, 50, 2);
    m.beginAdd(tokenA, 51, 1);
    m.endAdd(tokenA, 51, 1);
    m.beginAdd(tokenB, 50, 1);
    m.endAdd(tokenB, 50, 1);
    m.beginAdd(tokenAOtherOwner, 50, 1);
    m.endAdd(tokenAOtherOwner, 50, 1);

    expect(m.beginAdd(tokenA, 50, 1), fm.FavoriteAddStart.recheck);
    m.endAdd(tokenA, 50, 1);

    m.removed(tokenA, 50);

    // Both folders for the removed comic start fresh again.
    expect(m.beginAdd(tokenA, 50, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenA, 50, 1);
    expect(m.beginAdd(tokenA, 50, 2), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenA, 50, 2);
    // Other works and other session tokens keep their prior attempts.
    expect(m.beginAdd(tokenA, 51, 1), fm.FavoriteAddStart.recheck);
    m.endAdd(tokenA, 51, 1);
    expect(m.beginAdd(tokenB, 50, 1), fm.FavoriteAddStart.recheck);
    m.endAdd(tokenB, 50, 1);
    expect(m.beginAdd(tokenAOtherOwner, 50, 1), fm.FavoriteAddStart.recheck);
    m.endAdd(tokenAOtherOwner, 50, 1);
  });

  test('retained attempts and sessions stay bounded', () {
    final guard = _SessionGuard();
    final tokenA = _token(_originA);
    final tokenB = _token(_originB);
    final tokenC = _token(_originC);
    guard.active.addAll(<account.AccountSessionToken>[tokenA, tokenB, tokenC]);
    final m = fm.FavoriteMembership(
      isCurrentSession: guard.isCurrent,
      maxSessions: 2,
      maxEntriesPerSession: 3,
    );

    for (final comicId in <int>[1, 2, 3, 4]) {
      expect(m.beginAdd(tokenA, comicId, 1), fm.FavoriteAddStart.fresh);
      m.endAdd(tokenA, comicId, 1);
    }
    // Attempts are LRU-bounded: 1 was evicted, 4 remains.
    expect(m.beginAdd(tokenA, 1, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenA, 1, 1);
    expect(m.beginAdd(tokenA, 4, 1), fm.FavoriteAddStart.recheck);
    m.endAdd(tokenA, 4, 1);
    // 2 was evicted by the newer attempts.
    expect(m.beginAdd(tokenA, 2, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenA, 2, 1);

    // Sessions are bounded by the existing LRU session cap.
    expect(m.beginAdd(tokenB, 10, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenB, 10, 1);
    expect(m.beginAdd(tokenC, 10, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenC, 10, 1);
    expect(m.beginAdd(tokenA, 1, 1), fm.FavoriteAddStart.fresh);
    m.endAdd(tokenA, 1, 1);
  });
}
