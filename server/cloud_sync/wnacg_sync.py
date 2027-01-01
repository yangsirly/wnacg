"""Minimal wnacg cloud-sync service.

Python 3.12 standard library only. Go and Rust are not installed on the
machine that owns this tree, so the Ubuntu host runs this file with its
system Python. Listen address defaults to 127.0.0.1:8787.

The site cookie is accepted on POST /v1/session, used once to read
{origin}/users.html, then discarded. SQLite stores a SHA-256 of the sync
token and never a cookie or password column. WNACG_SYNC_VERIFY_PROXY, when
set, sends only that login check through an HTTP CONNECT proxy.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import collections
import hashlib
import io
import ipaddress
import json
import os
import re
import secrets
import sqlite3
import sys
import threading
import time
import urllib.parse
from datetime import date, datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, cast

import site_verify

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8787
DEFAULT_TRUSTED_PROXIES = "127.0.0.1,::1"
DEFAULT_ALLOWED_ORIGINS = ""
DEFAULT_CANONICAL_MIRROR_HOSTS = ""
DEFAULT_MAX_DB_BYTES = 512 * 1024 * 1024
DEFAULT_MAX_USERS = 1000
DEFAULT_HISTORY_MAX_PER_BUCKET = 5
DEFAULT_PRESHRINK_MAX_PER_BUCKET = 3
PRESHRINK_MIN_OLD_BYTES = 1024
DEFAULT_BACKUP_RETENTION_DAYS = 14
DEFAULT_BACKUP_INTERVAL_SEC = 86400
BACKUP_POLL_MAX_SECONDS = 3600
_BACKUP_NAME_RE = re.compile(r"^sync-(\d{8})\.db$")
TOKEN_BYTES = 32
TOKEN_TTL_SECONDS = 90 * 24 * 60 * 60
TOKEN_REFRESH_INTERVAL_SECONDS = 24 * 60 * 60
PAIR_TTL_SECONDS = 300
PAIR_CODE_LIMIT = 5
PAIR_CODE_WINDOW = 600
REDEEM_LIMIT = 10
REDEEM_WINDOW = 600
REDEEM_IP_LIMIT = 30
SESSION_IP_LIMIT = 20
SESSION_IP_WINDOW = 600
UPLOAD_USER_LIMIT = 30
UPLOAD_IP_LIMIT = 60
UPLOAD_WINDOW = 600
REQUEST_TIMEOUT_SECONDS = 5
UPLOAD_BODY_DEADLINE_SECONDS = 45.0
DOWNLOAD_BODY_DEADLINE_SECONDS = 45.0
WORKER_ACQUIRE_TIMEOUT_SECONDS = 1.0
UPLOAD_GATE_TIMEOUT_SECONDS = 5.0
DOWNLOAD_GATE_TIMEOUT_SECONDS = 5.0
MAX_CONCURRENT_CONNECTIONS = 16
HISTORY_UPLOAD_CONCURRENCY = 1
BUCKET_UPLOAD_CONCURRENCY = 2
HISTORY_DOWNLOAD_CONCURRENCY = 2
BUCKET_DOWNLOAD_CONCURRENCY = 4
# Multiple of 3 bytes so each base64 chunk is 64 KiB with no intermediate padding.
BUCKET_STREAM_CHUNK_BYTES = 48 * 1024
AUDIT_LOG_MAX_LINES = 1000
RATE_LIMITER_MAX_KEYS = 4096
PAIR_BLOB_LIMIT = 4096
SESSION_BODY_LIMIT = 32 * 1024
PAIR_BODY_LIMIT = 64 * 1024
# Client plaintext caps. The uploaded bytes are a gzip envelope around that
# plaintext, so the stored ciphertext may be a little larger.
PLAIN_BUCKET_LIMIT = 2 * 1024 * 1024
PLAIN_HISTORY_LIMIT = 4 * 1024 * 1024
CIPHERTEXT_SLACK = 64 * 1024
BUCKET_LIMIT = PLAIN_BUCKET_LIMIT + CIPHERTEXT_SLACK
HISTORY_LIMIT = PLAIN_HISTORY_LIMIT + CIPHERTEXT_SLACK
BUCKETS = (
    "settings",
    "themes",
    "recommend",
    "recommend_folder",
    "lists",
    "shelf",
    "history",
    "discover",
)
BUCKET_SET = set(BUCKETS)
_RETIRED_FALLBACK_NICENAME = "已登录用户"
_OFFICIAL_MIRROR_CANONICAL_SCOPE = "wnacg-official"

VERIFY_STATUS = {
    "bad_origin": 400,
    "cookie_missing": 400,
    "not_logged_in": 401,
    "origin_not_allowed": 403,
    "cloudflare": 403,
    "cross_origin": 403,
    "redirect_rejected": 403,
    "timeout": 504,
    "upstream_too_large": 502,
    "upstream": 502,
}


class UserLimitError(Exception):
    pass


def now_ms(clock) -> int:
    return int(clock() * 1000)


def json_body_limit(cipher_limit: int) -> int:
    return 4 * ((cipher_limit + 2) // 3) + 4096


def ensure_private_dir(path: str) -> None:
    os.makedirs(path, mode=0o700, exist_ok=True)
    if os.name != "nt":
        os.chmod(path, 0o700)


def token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def code_hash(code: str) -> str:
    return hashlib.sha256(code.encode("ascii")).hexdigest()


class Store:
    def __init__(
        self,
        data_dir: str,
        max_db_bytes: int = DEFAULT_MAX_DB_BYTES,
        max_users: int = DEFAULT_MAX_USERS,
        history_max_per_bucket: int = DEFAULT_HISTORY_MAX_PER_BUCKET,
        preshrink_max_per_bucket: int = DEFAULT_PRESHRINK_MAX_PER_BUCKET,
        canonical_mirror_hosts: tuple[str, ...] = (),
    ) -> None:
        if int(max_db_bytes) < 0:
            raise ValueError("bad_max_db_bytes")
        if int(max_users) < 0:
            raise ValueError("bad_max_users")
        if int(history_max_per_bucket) < 0:
            raise ValueError("bad_history_max_per_bucket")
        if int(preshrink_max_per_bucket) < 0:
            raise ValueError("bad_preshrink_max_per_bucket")
        ensure_private_dir(data_dir)
        self.data_dir = data_dir
        self.path = os.path.join(data_dir, "sync.db")
        self.max_db_bytes = int(max_db_bytes)
        self.max_users = int(max_users)
        self.history_max_per_bucket = int(history_max_per_bucket)
        self.preshrink_max_per_bucket = int(preshrink_max_per_bucket)
        self.canonical_mirror_hosts = tuple(canonical_mirror_hosts)
        self._lock = threading.Lock()
        self._reader_local = threading.local()
        self._reader_lock = threading.Lock()
        self._closed = False
        self._reader_conns: dict[int, tuple[threading.Thread, sqlite3.Connection]] = {}
        self._conn = sqlite3.connect(self.path, check_same_thread=False, isolation_level=None)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._conn.execute("PRAGMA synchronous=NORMAL")
        self._conn.execute("PRAGMA foreign_keys=ON")
        self._conn.execute("PRAGMA busy_timeout=3000")
        self._conn.execute("PRAGMA cache_size=-256")
        self._conn.execute("PRAGMA mmap_size=0")
        self._migrate()
        if self.max_db_bytes > 0:
            page_size = int(self._conn.execute("PRAGMA page_size").fetchone()[0])
            current_pages = int(self._conn.execute("PRAGMA page_count").fetchone()[0])
            target_pages = max(
                current_pages + 32,
                (self.max_db_bytes + page_size - 1) // page_size,
            )
            self._conn.execute(f"PRAGMA max_page_count = {target_pages}")
        self._blob_sizes: dict[tuple[str, str], int] = {}
        self._total_blob_bytes = 0
        for row in self._conn.execute(
            "SELECT sync_user_id, name, LENGTH(ciphertext) AS size FROM blobs"
        ):
            size = int(row["size"])
            self._blob_sizes[(row["sync_user_id"], row["name"])] = size
            self._total_blob_bytes += size
        if os.name != "nt":
            os.chmod(self.path, 0o600)

    def _reader_conn(self) -> sqlite3.Connection:
        if self._closed:
            raise sqlite3.ProgrammingError("Cannot operate on a closed database.")
        conn = getattr(self._reader_local, "conn", None)
        if conn is not None:
            return conn
        tid = threading.get_ident()
        stale_conns: list[sqlite3.Connection] = []
        with self._reader_lock:
            if self._closed:
                raise sqlite3.ProgrammingError("Cannot operate on a closed database.")
            stale_ids = [
                key
                for key, (thread, _) in self._reader_conns.items()
                if key == tid or not thread.is_alive()
            ]
            for key in stale_ids:
                stale_conns.append(self._reader_conns.pop(key)[1])
        for stale in stale_conns:
            try:
                stale.close()
            except sqlite3.Error:
                pass
        conn = sqlite3.connect(self.path, check_same_thread=False, isolation_level=None)
        try:
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA query_only=ON")
            conn.execute("PRAGMA busy_timeout=3000")
            conn.execute("PRAGMA cache_size=-256")
            conn.execute("PRAGMA mmap_size=0")
        except Exception:
            conn.close()
            raise
        with self._reader_lock:
            if self._closed:
                conn.close()
                raise sqlite3.ProgrammingError("Cannot operate on a closed database.")
            self._reader_conns[tid] = (threading.current_thread(), conn)
        self._reader_local.conn = conn
        return conn

    def close_thread_reader(self) -> None:
        tid = threading.get_ident()
        local_conn = getattr(self._reader_local, "conn", None)
        if local_conn is not None:
            self._reader_local.conn = None
        with self._reader_lock:
            entry = self._reader_conns.pop(tid, None)
        tracked_conn = entry[1] if entry is not None else None
        for conn in (tracked_conn, local_conn):
            if conn is None:
                continue
            try:
                conn.close()
            except sqlite3.Error:
                pass

    def close(self) -> None:
        with self._lock:
            with self._reader_lock:
                self._closed = True
                reader_conns = [conn for _, conn in self._reader_conns.values()]
                self._reader_conns.clear()
            if getattr(self._reader_local, "conn", None) is not None:
                self._reader_local.conn = None
            for conn in reader_conns:
                try:
                    conn.close()
                except sqlite3.Error:
                    pass
            self._conn.close()

    def checkpoint(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA wal_checkpoint(FULL)")

    def hot_backup(
        self,
        backup_dir: str,
        day: date,
        retention_days: int = DEFAULT_BACKUP_RETENTION_DAYS,
    ) -> str:
        ensure_private_dir(backup_dir)
        stamp = day.strftime("%Y%m%d")
        final_path = os.path.join(backup_dir, f"sync-{stamp}.db")
        tmp_path = os.path.join(backup_dir, f".sync-{stamp}.db.tmp")
        try:
            if os.path.exists(tmp_path):
                os.unlink(tmp_path)
        except OSError:
            pass
        src: sqlite3.Connection | None = None
        dst: sqlite3.Connection | None = None
        try:
            src_uri = f"{Path(self.path).resolve().as_uri()}?mode=ro"
            src = sqlite3.connect(src_uri, uri=True, check_same_thread=False)
            src.execute("PRAGMA busy_timeout=3000")
            src.execute("PRAGMA cache_size=-256")
            src.execute("PRAGMA mmap_size=0")
            dst = sqlite3.connect(tmp_path, check_same_thread=False)
            dst.execute("PRAGMA cache_size=-256")
            dst.execute("PRAGMA mmap_size=0")
            src.backup(dst, pages=64, sleep=0.05)
        except Exception:
            if dst is not None:
                try:
                    dst.close()
                except sqlite3.Error:
                    pass
                dst = None
            if src is not None:
                try:
                    src.close()
                except sqlite3.Error:
                    pass
                src = None
            try:
                if os.path.exists(tmp_path):
                    os.unlink(tmp_path)
            except OSError:
                pass
            raise
        finally:
            if dst is not None:
                try:
                    dst.close()
                except sqlite3.Error:
                    pass
            if src is not None:
                try:
                    src.close()
                except sqlite3.Error:
                    pass
        if os.name != "nt":
            os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, final_path)
        if retention_days > 0:
            prune_old_backups(backup_dir, day, retention_days)
        return final_path

    def _migrate(self) -> None:
        self._conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS users (
                sync_user_id TEXT PRIMARY KEY,
                origin TEXT NOT NULL,
                nicename TEXT NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS tokens (
                token_hash TEXT PRIMARY KEY,
                sync_user_id TEXT NOT NULL,
                expires_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                FOREIGN KEY (sync_user_id) REFERENCES users(sync_user_id)
            );
            CREATE TABLE IF NOT EXISTS blobs (
                sync_user_id TEXT NOT NULL,
                name TEXT NOT NULL,
                rev INTEGER NOT NULL,
                ciphertext BLOB NOT NULL,
                sha256 TEXT NOT NULL,
                updated_at INTEGER NOT NULL,
                PRIMARY KEY (sync_user_id, name),
                FOREIGN KEY (sync_user_id) REFERENCES users(sync_user_id)
            );
            CREATE TABLE IF NOT EXISTS pair_codes (
                code_hash TEXT PRIMARY KEY,
                sync_user_id TEXT NOT NULL,
                blob BLOB,
                expires_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                FOREIGN KEY (sync_user_id) REFERENCES users(sync_user_id)
            );
            CREATE TABLE IF NOT EXISTS blob_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                sync_user_id TEXT NOT NULL,
                name TEXT NOT NULL,
                rev INTEGER NOT NULL,
                ciphertext BLOB NOT NULL,
                sha256 TEXT NOT NULL,
                updated_at INTEGER NOT NULL,
                archived_at INTEGER NOT NULL,
                reason TEXT NOT NULL,
                FOREIGN KEY (sync_user_id) REFERENCES users(sync_user_id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_blob_history_lookup
                ON blob_history (sync_user_id, name, reason, id);
            """
        )

    def _is_official_mirror(self, origin: str) -> bool:
        return site_verify.is_official_wnacg_mirror_origin(
            origin,
            self.canonical_mirror_hosts,
        )

    def _find_official_mirror_user_locked(self, nicename_key: str) -> str | None:
        rows = self._conn.execute(
            "SELECT sync_user_id, origin, nicename, created_at FROM users"
        ).fetchall()
        matches = [
            row
            for row in rows
            if str(row["nicename"]).strip().lower() == nicename_key
            and self._is_official_mirror(str(row["origin"]))
        ]
        if not matches:
            return None
        if len(matches) == 1:
            return str(matches[0]["sync_user_id"])
        best_rank: tuple[int, int, int, int, int, str] | None = None
        best_uid: str | None = None
        for row in matches:
            uid = str(row["sync_user_id"])
            created_at = int(row["created_at"])
            blob_stats = self._conn.execute(
                """
                SELECT COUNT(*) AS cnt, COALESCE(MAX(updated_at), -1) AS max_updated
                FROM blobs
                WHERE sync_user_id = ?
                """,
                (uid,),
            ).fetchone()
            blob_count = int(blob_stats["cnt"])
            max_blob_updated = int(blob_stats["max_updated"])
            if blob_count > 0:
                rank = (0, -blob_count, -max_blob_updated, 0, created_at, uid)
            else:
                hist_stats = self._conn.execute(
                    """
                    SELECT COUNT(*) AS cnt,
                           COALESCE(MAX(archived_at), -1) AS max_archived,
                           COALESCE(MAX(id), -1) AS max_id
                    FROM blob_history
                    WHERE sync_user_id = ?
                    """,
                    (uid,),
                ).fetchone()
                hist_count = int(hist_stats["cnt"])
                if hist_count > 0:
                    rank = (
                        1,
                        0,
                        -int(hist_stats["max_archived"]),
                        -int(hist_stats["max_id"]),
                        created_at,
                        uid,
                    )
                else:
                    rank = (2, 0, 0, 0, created_at, uid)
            if best_rank is None or rank < best_rank:
                best_rank = rank
                best_uid = uid
        return best_uid

    def ensure_user(self, origin: str, nicename: str, moment_ms: int) -> str:
        if not isinstance(nicename, str):
            raise ValueError("invalid nicename")  # noqa: TRY004
        cleaned = nicename.strip()
        if not cleaned or cleaned == _RETIRED_FALLBACK_NICENAME:
            raise ValueError("invalid nicename")
        is_official = self._is_official_mirror(origin)
        nicename_key = cleaned.lower()
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                if is_official:
                    existing_id = self._find_official_mirror_user_locked(nicename_key)
                    if existing_id is not None:
                        self._conn.execute(
                            """
                            UPDATE users
                            SET origin = ?, nicename = ?
                            WHERE sync_user_id = ?
                            """,
                            (origin, nicename, existing_id),
                        )
                        self._conn.execute("COMMIT")
                        return existing_id
                    user_id = hashlib.sha256(
                        f"{_OFFICIAL_MIRROR_CANONICAL_SCOPE}\n{nicename_key}".encode()
                    ).hexdigest()
                else:
                    user_id = hashlib.sha256(f"{origin}\n{nicename}".encode()).hexdigest()
                if self.max_users > 0:
                    exists = self._conn.execute(
                        "SELECT 1 FROM users WHERE sync_user_id = ?",
                        (user_id,),
                    ).fetchone()
                    if exists is None:
                        user_count = int(
                            self._conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
                        )
                        if user_count >= self.max_users:
                            self._conn.execute("ROLLBACK")
                            raise UserLimitError("user_limit_reached")
                self._conn.execute(
                    """
                    INSERT INTO users (sync_user_id, origin, nicename, created_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(sync_user_id) DO UPDATE SET
                        origin = excluded.origin,
                        nicename = excluded.nicename
                    """,
                    (user_id, origin, nicename, moment_ms),
                )
                self._conn.execute("COMMIT")
            except UserLimitError:
                raise
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
        return user_id

    def save_token(self, token: str, user_id: str, moment_ms: int) -> None:
        digest = token_hash(token)
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                self._conn.execute(
                    """
                    INSERT INTO tokens (token_hash, sync_user_id, expires_at, created_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    (digest, user_id, moment_ms + TOKEN_TTL_SECONDS * 1000, moment_ms),
                )
                self._conn.execute("COMMIT")
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def authenticate(self, token: str, moment_ms: int, refresh: bool = True):
        digest = token_hash(token)
        row = self._reader_conn().execute(
            "SELECT token_hash, sync_user_id, expires_at FROM tokens WHERE token_hash = ?",
            (digest,),
        ).fetchone()
        if row is None:
            return None
        expires = int(row["expires_at"])
        refresh_threshold_ms = (TOKEN_TTL_SECONDS - TOKEN_REFRESH_INTERVAL_SECONDS) * 1000
        needs_delete = expires <= moment_ms
        needs_refresh = (
            not needs_delete and refresh and expires - moment_ms <= refresh_threshold_ms
        )
        if not needs_delete and not needs_refresh:
            return {
                "token_hash": digest,
                "sync_user_id": row["sync_user_id"],
                "expires_at": expires,
            }
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    "SELECT token_hash, sync_user_id, expires_at FROM tokens WHERE token_hash = ?",
                    (digest,),
                ).fetchone()
                if row is None:
                    self._conn.execute("ROLLBACK")
                    return None
                expires = int(row["expires_at"])
                if expires <= moment_ms:
                    self._conn.execute("DELETE FROM tokens WHERE token_hash = ?", (digest,))
                    self._conn.execute("COMMIT")
                    return None
                if refresh and expires - moment_ms <= refresh_threshold_ms:
                    expires = moment_ms + TOKEN_TTL_SECONDS * 1000
                    self._conn.execute(
                        "UPDATE tokens SET expires_at = ? WHERE token_hash = ?",
                        (expires, digest),
                    )
                    self._conn.execute("COMMIT")
                else:
                    self._conn.execute("ROLLBACK")
                return {
                    "token_hash": digest,
                    "sync_user_id": row["sync_user_id"],
                    "expires_at": expires,
                }
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def delete_token(self, token: str) -> bool:
        digest = token_hash(token)
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                cur = self._conn.execute("DELETE FROM tokens WHERE token_hash = ?", (digest,))
                self._conn.execute("COMMIT")
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
            return cur.rowcount > 0

    def get_blob(self, user_id: str, name: str):
        row = self._reader_conn().execute(
            """
            SELECT rev, ciphertext, sha256, updated_at
            FROM blobs WHERE sync_user_id = ? AND name = ?
            """,
            (user_id, name),
        ).fetchone()
        if row is None:
            return None
        return {
            "rev": int(row["rev"]),
            "ciphertext": bytes(row["ciphertext"]),
            "sha256": row["sha256"],
            "updated_at": int(row["updated_at"]),
        }

    def _history_limit_for_reason(self, reason: str) -> int:
        if reason == "pre_shrink":
            return self.preshrink_max_per_bucket
        return self.history_max_per_bucket

    def _archive_current_blob_locked(
        self,
        user_id: str,
        name: str,
        archived_at: int,
        reason: str,
    ) -> None:
        limit = self._history_limit_for_reason(reason)
        if limit <= 0:
            return
        self._conn.execute(
            """
            INSERT INTO blob_history
                (sync_user_id, name, rev, ciphertext, sha256, updated_at, archived_at, reason)
            SELECT sync_user_id, name, rev, ciphertext, sha256, updated_at, ?, ?
            FROM blobs
            WHERE sync_user_id = ? AND name = ?
            """,
            (archived_at, reason, user_id, name),
        )
        self._conn.execute(
            """
            DELETE FROM blob_history
            WHERE sync_user_id = ? AND name = ? AND reason = ?
              AND id NOT IN (
                  SELECT id FROM blob_history
                  WHERE sync_user_id = ? AND name = ? AND reason = ?
                  ORDER BY id DESC
                  LIMIT ?
              )
            """,
            (user_id, name, reason, user_id, name, reason, limit),
        )

    def put_blob(self, user_id: str, name: str, if_match: int, ciphertext: bytes, digest: str, moment_ms: int):
        new_size = len(ciphertext)
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    """
                    SELECT rev
                    FROM blobs WHERE sync_user_id = ? AND name = ?
                    """,
                    (user_id, name),
                ).fetchone()
                if row is None:
                    if if_match != 0:
                        self._conn.execute("ROLLBACK")
                        return "missing", None
                    old_size = 0
                    projected = self._total_blob_bytes + new_size
                    if self.max_db_bytes > 0 and projected > self.max_db_bytes:
                        self._conn.execute("ROLLBACK")
                        return "quota_exceeded", None
                    rev = 1
                    self._conn.execute(
                        """
                        INSERT INTO blobs (sync_user_id, name, rev, ciphertext, sha256, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (user_id, name, rev, ciphertext, digest, moment_ms),
                    )
                    saved = {
                        "rev": rev,
                        "sha256": digest,
                        "updated_at": moment_ms,
                    }
                else:
                    current_rev = int(row["rev"])
                    if current_rev != if_match:
                        conflict_row = self._conn.execute(
                            """
                            SELECT rev, ciphertext, sha256, updated_at
                            FROM blobs WHERE sync_user_id = ? AND name = ?
                            """,
                            (user_id, name),
                        ).fetchone()
                        current = {
                            "rev": int(conflict_row["rev"]),
                            "ciphertext": bytes(conflict_row["ciphertext"]),
                            "sha256": conflict_row["sha256"],
                            "updated_at": int(conflict_row["updated_at"]),
                        }
                        self._conn.execute("ROLLBACK")
                        return "conflict", current
                    old_size = self._blob_sizes.get((user_id, name), 0)
                    projected = self._total_blob_bytes - old_size + new_size
                    if self.max_db_bytes > 0 and new_size > old_size and projected > self.max_db_bytes:
                        self._conn.execute("ROLLBACK")
                        return "quota_exceeded", None
                    reason = (
                        "pre_shrink"
                        if old_size >= PRESHRINK_MIN_OLD_BYTES and new_size * 5 < old_size
                        else "overwrite"
                    )
                    self._archive_current_blob_locked(user_id, name, moment_ms, reason)
                    rev = current_rev + 1
                    self._conn.execute(
                        """
                        UPDATE blobs
                        SET rev = ?, ciphertext = ?, sha256 = ?, updated_at = ?
                        WHERE sync_user_id = ? AND name = ?
                        """,
                        (rev, ciphertext, digest, moment_ms, user_id, name),
                    )
                    saved = {
                        "rev": rev,
                        "sha256": digest,
                        "updated_at": moment_ms,
                    }
                self._conn.execute("COMMIT")
                self._blob_sizes[(user_id, name)] = new_size
                self._total_blob_bytes = projected
            except sqlite3.OperationalError as exc:
                self._conn.execute("ROLLBACK")
                if "full" in str(exc).lower():
                    return "quota_exceeded", None
                raise
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
        return "ok", saved

    def delete_blob(self, user_id: str, name: str, moment_ms: int) -> bool:
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    "SELECT 1 FROM blobs WHERE sync_user_id = ? AND name = ?",
                    (user_id, name),
                ).fetchone()
                if row is None:
                    self._conn.execute("ROLLBACK")
                    return False
                self._archive_current_blob_locked(user_id, name, moment_ms, "delete")
                self._conn.execute(
                    "DELETE FROM blobs WHERE sync_user_id = ? AND name = ?",
                    (user_id, name),
                )
                self._conn.execute("COMMIT")
                removed = self._blob_sizes.pop((user_id, name), 0)
                self._total_blob_bytes = max(0, self._total_blob_bytes - removed)
                return True
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def delete_user(self, user_id: str) -> bool:
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                self._conn.execute("DELETE FROM pair_codes WHERE sync_user_id = ?", (user_id,))
                self._conn.execute("DELETE FROM tokens WHERE sync_user_id = ?", (user_id,))
                self._conn.execute("DELETE FROM blob_history WHERE sync_user_id = ?", (user_id,))
                self._conn.execute("DELETE FROM blobs WHERE sync_user_id = ?", (user_id,))
                cur = self._conn.execute("DELETE FROM users WHERE sync_user_id = ?", (user_id,))
                self._conn.execute("COMMIT")
                removed_keys = [key for key in self._blob_sizes if key[0] == user_id]
                for key in removed_keys:
                    self._total_blob_bytes = max(
                        0, self._total_blob_bytes - self._blob_sizes.pop(key)
                    )
                return cur.rowcount > 0
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def restore_blob_from_history(self, history_id: int, moment_ms: int) -> dict[str, Any]:
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                hist = self._conn.execute(
                    """
                    SELECT sync_user_id, name, rev, ciphertext, sha256,
                           LENGTH(ciphertext) AS size
                    FROM blob_history
                    WHERE id = ?
                    """,
                    (int(history_id),),
                ).fetchone()
                if hist is None:
                    self._conn.execute("ROLLBACK")
                    raise LookupError("history_not_found")
                user_id = str(hist["sync_user_id"])
                name = str(hist["name"])
                hist_rev = int(hist["rev"])
                ciphertext = bytes(hist["ciphertext"])
                digest = str(hist["sha256"])
                new_size = int(hist["size"])
                current = self._conn.execute(
                    """
                    SELECT rev, LENGTH(ciphertext) AS size
                    FROM blobs
                    WHERE sync_user_id = ? AND name = ?
                    """,
                    (user_id, name),
                ).fetchone()
                if current is not None:
                    current_rev = int(current["rev"])
                    old_size = self._blob_sizes.get((user_id, name), int(current["size"]))
                    self._archive_current_blob_locked(user_id, name, moment_ms, "pre_restore")
                    new_rev = max(current_rev, hist_rev) + 1
                    self._conn.execute(
                        """
                        UPDATE blobs
                        SET rev = ?, ciphertext = ?, sha256 = ?, updated_at = ?
                        WHERE sync_user_id = ? AND name = ?
                        """,
                        (new_rev, ciphertext, digest, moment_ms, user_id, name),
                    )
                else:
                    old_size = 0
                    new_rev = hist_rev + 1
                    self._conn.execute(
                        """
                        INSERT INTO blobs
                            (sync_user_id, name, rev, ciphertext, sha256, updated_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        (user_id, name, new_rev, ciphertext, digest, moment_ms),
                    )
                self._conn.execute("COMMIT")
                self._blob_sizes[(user_id, name)] = new_size
                self._total_blob_bytes = max(0, self._total_blob_bytes - old_size + new_size)
                return {
                    "restored_from_id": int(history_id),
                    "bucket": name,
                    "rev": new_rev,
                    "bytes": new_size,
                    "updated_at": int(moment_ms),
                }
            except LookupError:
                raise
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def create_pair(self, user_id: str, moment_ms: int):
        expires = moment_ms + PAIR_TTL_SECONDS * 1000
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                self._conn.execute("DELETE FROM pair_codes WHERE expires_at <= ?", (moment_ms,))
                for _ in range(8):
                    code = f"{secrets.randbelow(1_000_000):06d}"
                    digest = code_hash(code)
                    taken = self._conn.execute(
                        "SELECT 1 FROM pair_codes WHERE code_hash = ?",
                        (digest,),
                    ).fetchone()
                    if taken:
                        continue
                    self._conn.execute(
                        """
                        INSERT INTO pair_codes
                            (code_hash, sync_user_id, blob, expires_at, created_at)
                        VALUES (?, ?, NULL, ?, ?)
                        """,
                        (digest, user_id, expires, moment_ms),
                    )
                    self._conn.execute("COMMIT")
                    return code, expires
                self._conn.execute("ROLLBACK")
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
        raise RuntimeError("pair_exhausted")

    def offer_pair(self, user_id: str, code: str, blob: bytes, moment_ms: int) -> str:
        digest = code_hash(code)
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    "SELECT sync_user_id, expires_at FROM pair_codes WHERE code_hash = ?",
                    (digest,),
                ).fetchone()
                if row is None or int(row["expires_at"]) <= moment_ms:
                    if row is not None:
                        self._conn.execute("DELETE FROM pair_codes WHERE code_hash = ?", (digest,))
                    self._conn.execute("COMMIT")
                    return "missing"
                if row["sync_user_id"] != user_id:
                    self._conn.execute("ROLLBACK")
                    return "forbidden"
                self._conn.execute(
                    "UPDATE pair_codes SET blob = ? WHERE code_hash = ?",
                    (blob, digest),
                )
                self._conn.execute("COMMIT")
                return "ok"
            except Exception:
                self._conn.execute("ROLLBACK")
                raise

    def redeem_pair(self, token_digest: str, user_id: str, code: str, moment_ms: int):
        digest = code_hash(code)
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    """
                    SELECT sync_user_id, blob, expires_at
                    FROM pair_codes WHERE code_hash = ?
                    """,
                    (digest,),
                ).fetchone()
                if row is None or int(row["expires_at"]) <= moment_ms:
                    if row is not None:
                        self._conn.execute("DELETE FROM pair_codes WHERE code_hash = ?", (digest,))
                    self._conn.execute("COMMIT")
                    return "missing", None, None
                if row["blob"] is None:
                    self._conn.execute("ROLLBACK")
                    return "empty", None, None
                owner = row["sync_user_id"]
                blob = bytes(row["blob"])
                self._conn.execute("DELETE FROM pair_codes WHERE code_hash = ?", (digest,))
                if owner != user_id:
                    self._conn.execute(
                        "UPDATE tokens SET sync_user_id = ? WHERE token_hash = ?",
                        (owner, token_digest),
                    )
                self._conn.execute("COMMIT")
                return "ok", blob, owner
            except Exception:
                self._conn.execute("ROLLBACK")
                raise


class RateLimiter:
    def __init__(self, max_keys: int = RATE_LIMITER_MAX_KEYS) -> None:
        self._lock = threading.Lock()
        self._max_keys = max(1, max_keys)
        self._hits: dict[str, list[float]] = {}
        self._expires: dict[str, float] = {}

    def _prune(self, moment: float) -> None:
        expired = [key for key, expires_at in self._expires.items() if expires_at <= moment]
        for key in expired:
            self._hits.pop(key, None)
            self._expires.pop(key, None)

    def allow(self, key: str, limit: int, window: float, moment: float) -> bool:
        with self._lock:
            if len(self._hits) >= self._max_keys:
                self._prune(moment)
            hits = [item for item in self._hits.get(key, []) if moment - item < window]
            if len(hits) >= limit:
                if hits:
                    self._hits[key] = hits
                    self._expires[key] = max(hits) + window
                else:
                    self._hits.pop(key, None)
                    self._expires.pop(key, None)
                return False
            if key not in self._hits and len(self._hits) >= self._max_keys:
                oldest = next(iter(self._hits))
                self._hits.pop(oldest, None)
                self._expires.pop(oldest, None)
            hits.append(moment)
            if hits:
                self._hits[key] = hits
                self._expires[key] = max(hits) + window
            else:
                self._hits.pop(key, None)
                self._expires.pop(key, None)
            return True


class AuditLog:
    def __init__(self, maxlen: int = AUDIT_LOG_MAX_LINES) -> None:
        self._lock = threading.Lock()
        self.lines: collections.deque[str] = collections.deque(maxlen=maxlen)

    def event(self, method: str, path: str, status: int) -> None:
        line = f"{method} {path} {status}"
        with self._lock:
            self.lines.append(line)

    def text(self) -> str:
        with self._lock:
            return "\n".join(self.lines)


def prune_old_backups(backup_dir: str, today: date, retention_days: int) -> list[str]:
    if retention_days <= 0 or not os.path.isdir(backup_dir):
        return []
    removed: list[str] = []
    for entry in os.listdir(backup_dir):
        match = _BACKUP_NAME_RE.match(entry)
        if match is None:
            continue
        try:
            file_day = datetime.strptime(match.group(1), "%Y%m%d").replace(
                tzinfo=timezone.utc
            ).date()
        except ValueError:
            continue
        if (today - file_day).days >= retention_days:
            target = os.path.join(backup_dir, entry)
            try:
                os.unlink(target)
                removed.append(entry)
            except OSError:
                pass
    return removed


class BackupScheduler:
    def __init__(
        self,
        store: Store,
        now,
        retention_days: int = DEFAULT_BACKUP_RETENTION_DAYS,
        interval_sec: float = DEFAULT_BACKUP_INTERVAL_SEC,
        backup_dir: str | None = None,
        on_error=None,
    ) -> None:
        if int(retention_days) < 0:
            raise ValueError("bad_backup_retention_days")
        if float(interval_sec) <= 0:
            raise ValueError("bad_backup_interval_sec")
        self.store = store
        self.now = now
        self.retention_days = int(retention_days)
        self.interval_sec = float(interval_sec)
        self.backup_dir = backup_dir or os.path.join(store.data_dir, "backups")
        self._on_error = on_error
        self._stop_event = threading.Event()
        self._run_lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self.last_error: str | None = None

    def start(self) -> None:
        if self.retention_days <= 0:
            return
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop_event.clear()
        self._thread = threading.Thread(
            target=self._loop,
            name="wnacg-sync-backup",
            daemon=True,
        )
        self._thread.start()

    def stop(self, timeout: float = 5.0) -> None:
        self._stop_event.set()
        thread = self._thread
        if thread is not None:
            thread.join(timeout=timeout)
            self._thread = None

    def backup_if_needed(self) -> str | None:
        with self._run_lock:
            if self.retention_days <= 0 or self.store._closed:
                return None
            today = datetime.fromtimestamp(float(self.now()), tz=timezone.utc).date()
            target = os.path.join(self.backup_dir, f"sync-{today.strftime('%Y%m%d')}.db")
            if os.path.exists(target):
                prune_old_backups(self.backup_dir, today, self.retention_days)
                return None
            return self.store.hot_backup(
                self.backup_dir,
                today,
                retention_days=self.retention_days,
            )

    def _loop(self) -> None:
        wait_sec = min(self.interval_sec, float(BACKUP_POLL_MAX_SECONDS))
        while not self._stop_event.is_set():
            try:
                self.backup_if_needed()
            except Exception as exc:  # noqa: BLE001
                err_name = type(exc).__name__
                self.last_error = err_name
                if self._on_error is not None:
                    try:
                        self._on_error(err_name)
                    except Exception:  # noqa: BLE001
                        pass
            self._stop_event.wait(wait_sec)


class App:
    def __init__(
        self,
        data_dir: str,
        transport=None,
        now=None,
        timeout: float = site_verify.FETCH_TIMEOUT_SECONDS,
        verify_proxy: str | None = None,
        trusted_proxies=None,
        allowed_origins=None,
        canonical_mirror_hosts=None,
        max_db_bytes: int = DEFAULT_MAX_DB_BYTES,
        max_users: int = DEFAULT_MAX_USERS,
        history_max_per_bucket: int = DEFAULT_HISTORY_MAX_PER_BUCKET,
        preshrink_max_per_bucket: int = DEFAULT_PRESHRINK_MAX_PER_BUCKET,
        backup_retention_days: int = DEFAULT_BACKUP_RETENTION_DAYS,
        backup_interval_sec: float = DEFAULT_BACKUP_INTERVAL_SEC,
        auto_start_backup: bool = True,
    ) -> None:
        chosen = transport or site_verify.HttpsTransport(verify_proxy)
        if trusted_proxies is None:
            parsed_proxies = parse_trusted_proxies(DEFAULT_TRUSTED_PROXIES)
        elif isinstance(trusted_proxies, str):
            parsed_proxies = parse_trusted_proxies(trusted_proxies)
        else:
            parsed_proxies = tuple(
                item
                if isinstance(item, (ipaddress.IPv4Network, ipaddress.IPv6Network))
                else ipaddress.ip_network(item, strict=False)
                for item in trusted_proxies
            )
        parsed_allowed_origins: tuple[str, ...]
        if allowed_origins is None:
            parsed_allowed_origins = ()
        elif isinstance(allowed_origins, str):
            parsed_allowed_origins = site_verify.parse_allowed_origins(allowed_origins)
        else:
            items = list(allowed_origins)
            parsed_allowed_origins = (
                site_verify.parse_allowed_origins(",".join(items)) if items else ()
            )
        parsed_canonical_mirror_hosts: tuple[str, ...]
        if canonical_mirror_hosts is None:
            parsed_canonical_mirror_hosts = ()
        elif isinstance(canonical_mirror_hosts, str):
            parsed_canonical_mirror_hosts = site_verify.parse_canonical_mirror_hosts(
                canonical_mirror_hosts
            )
        else:
            mirror_items = list(canonical_mirror_hosts)
            parsed_canonical_mirror_hosts = (
                site_verify.parse_canonical_mirror_hosts(",".join(mirror_items))
                if mirror_items
                else ()
            )
        self.store = Store(
            data_dir,
            max_db_bytes=max_db_bytes,
            max_users=max_users,
            history_max_per_bucket=history_max_per_bucket,
            preshrink_max_per_bucket=preshrink_max_per_bucket,
            canonical_mirror_hosts=parsed_canonical_mirror_hosts,
        )
        self.transport = chosen
        self.now = now or time.time
        self.timeout = timeout
        self.trusted_proxies = parsed_proxies
        self.allowed_origins = parsed_allowed_origins
        self.canonical_mirror_hosts = parsed_canonical_mirror_hosts
        self.limiter = RateLimiter()
        self.log = AuditLog()
        self.backup_scheduler = BackupScheduler(
            self.store,
            self.now,
            retention_days=backup_retention_days,
            interval_sec=backup_interval_sec,
            on_error=lambda _err: self.log.event("BACKUP", "/internal/backup", 500),
        )
        if auto_start_backup and backup_retention_days > 0:
            self.backup_scheduler.start()

    def close(self) -> None:
        self.backup_scheduler.stop()
        self.store.close()

    def moment_ms(self) -> int:
        return now_ms(self.now)

    def open_session(self, origin, cookie) -> dict:
        verified = site_verify.verify_login(
            origin,
            cookie,
            self.transport,
            timeout=self.timeout,
            allowed_origins=self.allowed_origins,
        )
        moment = self.moment_ms()
        user_id = self.store.ensure_user(verified.origin, verified.nicename, moment)
        token = secrets.token_hex(TOKEN_BYTES)
        self.store.save_token(token, user_id, moment)
        return {
            "token": token,
            "sync_user_id": user_id,
            "nicename": verified.nicename,
        }


class SyncHTTPServer(ThreadingHTTPServer):
    # Bounded worker concurrency + upload/download gates keep memory inside the 128MB cap
    # without letting slow logins or idle sockets block other requests.
    allow_reuse_address = True
    daemon_threads = True
    block_on_close = False
    request_queue_size = 16

    def __init__(
        self,
        address,
        app: App,
        max_workers: int = MAX_CONCURRENT_CONNECTIONS,
        history_upload_concurrency: int = HISTORY_UPLOAD_CONCURRENCY,
        bucket_upload_concurrency: int = BUCKET_UPLOAD_CONCURRENCY,
        worker_acquire_timeout: float = WORKER_ACQUIRE_TIMEOUT_SECONDS,
        upload_gate_timeout: float = UPLOAD_GATE_TIMEOUT_SECONDS,
        history_download_concurrency: int = HISTORY_DOWNLOAD_CONCURRENCY,
        bucket_download_concurrency: int = BUCKET_DOWNLOAD_CONCURRENCY,
        download_gate_timeout: float = DOWNLOAD_GATE_TIMEOUT_SECONDS,
    ) -> None:
        self.app = app
        self.max_workers = max(1, int(max_workers))
        self.worker_acquire_timeout = max(0.0, float(worker_acquire_timeout))
        self.upload_gate_timeout = max(0.0, float(upload_gate_timeout))
        self.download_gate_timeout = max(0.0, float(download_gate_timeout))
        self._worker_slots = threading.BoundedSemaphore(self.max_workers)
        self.history_upload_gate = threading.BoundedSemaphore(
            max(1, int(history_upload_concurrency))
        )
        self.bucket_upload_gate = threading.BoundedSemaphore(
            max(1, int(bucket_upload_concurrency))
        )
        self.history_download_gate = threading.BoundedSemaphore(
            max(1, int(history_download_concurrency))
        )
        self.bucket_download_gate = threading.BoundedSemaphore(
            max(1, int(bucket_download_concurrency))
        )
        self._closing = threading.Event()
        super().__init__(address, Handler)

    def _reject_overloaded(self, request) -> None:
        body = b'{"error":"overloaded"}'
        response = (
            b"HTTP/1.1 503 Service Unavailable\r\n"
            b"Content-Type: application/json; charset=utf-8\r\n"
            + f"Content-Length: {len(body)}\r\n".encode("ascii")
            + b"Connection: close\r\n"
            b"Cache-Control: no-store\r\n"
            b"X-Content-Type-Options: nosniff\r\n\r\n"
            + body
        )
        try:
            request.settimeout(0.5)
            request.sendall(response)
        except OSError:
            pass
        finally:
            self.shutdown_request(request)

    def process_request(self, request, client_address) -> None:
        deadline = time.monotonic() + self.worker_acquire_timeout
        acquired = False
        while True:
            if self._closing.is_set():
                self.shutdown_request(request)
                return
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                acquired = self._worker_slots.acquire(blocking=False)
                break
            if self._worker_slots.acquire(timeout=min(0.1, remaining)):
                acquired = True
                break
        if not acquired:
            self._reject_overloaded(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception:
            self._worker_slots.release()
            self.shutdown_request(request)
            raise

    def process_request_thread(self, request, client_address) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            try:
                self.app.store.close_thread_reader()
            finally:
                self._worker_slots.release()

    def shutdown(self) -> None:
        self._closing.set()
        super().shutdown()

    def server_close(self) -> None:
        self._closing.set()
        super().server_close()

    def handle_error(self, request, client_address) -> None:
        # Do not print tracebacks. They can contain a request that carried a cookie.
        return


class _DeadlineFile:
    """Wrap rfile so header and body reads tighten the socket timeout to a wall-clock deadline."""

    def __init__(self, raw, conn, get_deadline) -> None:
        self._raw = raw
        self._conn = conn
        self._get_deadline = get_deadline

    def _apply(self) -> None:
        deadline = self._get_deadline()
        if deadline is None:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("request_timeout")
        self._conn.settimeout(remaining)

    def readline(self, size: int = -1) -> bytes:
        self._apply()
        return self._raw.readline(size)

    def read(self, size: int = -1) -> bytes:
        self._apply()
        return self._raw.read(size)

    def read1(self, size: int = -1) -> bytes:
        self._apply()
        read_fn = getattr(self._raw, "read1", self._raw.read)
        return read_fn(size)

    def __getattr__(self, name: str):
        return getattr(self._raw, name)


class Handler(BaseHTTPRequestHandler):
    server: SyncHTTPServer
    protocol_version = "HTTP/1.1"
    server_version = "wnacg-sync"
    sys_version = ""
    timeout = REQUEST_TIMEOUT_SECONDS
    upload_timeout = UPLOAD_BODY_DEADLINE_SECONDS
    download_timeout = DOWNLOAD_BODY_DEADLINE_SECONDS

    def setup(self) -> None:
        self._request_deadline: float | None = None
        self._body_deadline: float | None = None
        super().setup()
        if self.timeout is not None:
            self.connection.settimeout(self.timeout)
        self.rfile = cast(
            io.BufferedIOBase,
            _DeadlineFile(self.rfile, self.connection, self._active_deadline),
        )

    def _active_deadline(self) -> float | None:
        if self._body_deadline is not None:
            return self._body_deadline
        return self._request_deadline

    def _apply_deadline(self, deadline: float | None) -> None:
        if deadline is None:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("request_timeout")
        self.connection.settimeout(remaining)

    def log_message(self, fmt, *args):
        return

    def log_error(self, fmt, *args):
        return

    def handle_one_request(self):
        self._sent = False
        self._body_deadline = None
        base_timeout = (
            float(self.timeout)
            if self.timeout is not None
            else float(REQUEST_TIMEOUT_SECONDS)
        )
        self._request_deadline = time.monotonic() + base_timeout
        try:
            self._apply_deadline(self._request_deadline)
            super().handle_one_request()
        except (ConnectionError, TimeoutError):
            self.close_connection = True
        except Exception:  # noqa: BLE001
            self.close_connection = True
            if not self._sent:
                try:
                    self._json(500, {"error": "internal"})
                except Exception:  # noqa: BLE001
                    self.close_connection = True

    def send_error(self, code, message=None, explain=None):
        self._json(code, {"error": "bad_request"})

    def do_GET(self):
        self._guard(self._get)

    def do_HEAD(self):
        self._guard(self._head)

    def do_PUT(self):
        self._guard(self._put)

    def do_POST(self):
        self._guard(self._post)

    def do_DELETE(self):
        self._guard(self._delete)

    def _head(self) -> None:
        path = self._route()
        if path is None:
            return
        if path == "/healthz":
            self._write(200, b"", "application/json; charset=utf-8")
            return
        self._write(404, b"", "application/json; charset=utf-8")

    def _guard(self, method) -> None:
        try:
            method()
        except (ConnectionError, TimeoutError):
            raise
        except site_verify.VerifyError as exc:
            self._json(VERIFY_STATUS.get(exc.code, 502), {"error": exc.code})
        except Exception:  # noqa: BLE001
            if not self._sent:
                self._json(500, {"error": "internal"})

    def _get(self) -> None:
        path = self._route()
        if path is None:
            return
        if path == "/healthz":
            self._json(200, {"ok": True})
            return
        name = _bucket_name(path)
        if name is None:
            self._json(404, {"error": "not_found"})
            return
        if name not in BUCKET_SET:
            self._json(400, {"error": "bad_bucket"})
            return
        session = self._session()
        if session is None:
            return
        gate = (
            self.server.history_download_gate
            if name == "history"
            else self.server.bucket_download_gate
        )
        if not gate.acquire(timeout=self.server.download_gate_timeout):
            self.close_connection = True
            self._json(503, {"error": "download_busy"})
            return
        row = None
        try:
            row = self.server.app.store.get_blob(session["sync_user_id"], name)
            if row is None:
                self._json(404, {"error": "not_found"})
                return
            self._write_bucket_json(200, row)
        finally:
            if row is not None:
                row.clear()
                row = None
            gate.release()

    def _put(self) -> None:
        path = self._route()
        if path is None:
            return
        name = _bucket_name(path)
        if name is None:
            self.close_connection = True
            self._json(404, {"error": "not_found"})
            return
        if name not in BUCKET_SET:
            self.close_connection = True
            self._json(400, {"error": "bad_bucket"})
            return
        limit = HISTORY_LIMIT if name == "history" else BUCKET_LIMIT
        session = self._session(close_on_fail=True)
        if session is None:
            return
        app = self.server.app
        moment = app.now()
        ip = self._client_ip()
        if not app.limiter.allow(
            f"put-user:{session['sync_user_id']}",
            UPLOAD_USER_LIMIT,
            UPLOAD_WINDOW,
            moment,
        ) or not app.limiter.allow(
            f"put-ip:{ip}",
            UPLOAD_IP_LIMIT,
            UPLOAD_WINDOW,
            moment,
        ):
            self.close_connection = True
            self._json(429, {"error": "rate_limited"})
            return
        if_match = _parse_if_match(self.headers.get("If-Match"))
        if if_match is None:
            self.close_connection = True
            if self.headers.get("If-Match") is None:
                self._json(428, {"error": "if_match_required"})
            else:
                self._json(400, {"error": "bad_if_match"})
            return
        gate = (
            self.server.history_upload_gate
            if name == "history"
            else self.server.bucket_upload_gate
        )
        if not gate.acquire(timeout=self.server.upload_gate_timeout):
            self.close_connection = True
            self._json(503, {"error": "upload_busy"})
            return
        try:
            self._body_deadline = time.monotonic() + float(self.upload_timeout)
            raw = self._read_limited(json_body_limit(limit))
            if raw is None:
                return
            payload = _decode_object(raw)
            del raw
            if payload is None:
                self._json(400, {"error": "bad_json"})
                return
            parsed = _parse_ciphertext(payload, limit)
            del payload
            if isinstance(parsed, str):
                status = 413 if parsed == "too_large" else 400
                self._json(status, {"error": parsed})
                return
            ciphertext, digest = parsed
            del parsed
            outcome, row = app.store.put_blob(
                session["sync_user_id"],
                name,
                if_match,
                ciphertext,
                digest,
                app.moment_ms(),
            )
            del ciphertext
            if outcome == "quota_exceeded":
                self._json(507, {"error": "storage_quota_exceeded"})
                return
            if outcome == "conflict":
                try:
                    self._write_bucket_json(409, row)
                finally:
                    row.clear()
                    row = None
                return
            if outcome == "missing":
                self._json(412, {"error": "precondition_failed"})
                return
            self._json(200, _bucket_meta_json(row))
        finally:
            self._body_deadline = None
            gate.release()

    def _post(self) -> None:
        path = self._route()
        if path is None:
            return
        if path == "/v1/session":
            self._post_session()
            return
        if path == "/v1/pair":
            self._post_pair()
            return
        self.close_connection = True
        self._json(404, {"error": "not_found"})

    def _delete(self) -> None:
        path = self._route()
        if path is None:
            return
        if path != "/v1/session":
            self._json(404, {"error": "not_found"})
            return
        token = _bearer(self.headers.get("Authorization"))
        if token is None:
            self._json(401, {"error": "unauthorized"})
            return
        session = self.server.app.store.authenticate(
            token,
            self.server.app.moment_ms(),
            refresh=False,
        )
        if session is None:
            self._json(401, {"error": "unauthorized"})
            return
        self.server.app.store.delete_token(token)
        self._empty(204)

    def _post_session(self) -> None:
        app = self.server.app
        ip = self._client_ip()
        if not app.limiter.allow(
            f"session-ip:{ip}",
            SESSION_IP_LIMIT,
            SESSION_IP_WINDOW,
            app.now(),
        ):
            self._json(429, {"error": "rate_limited"})
            return
        raw = self._read_limited(SESSION_BODY_LIMIT)
        if raw is None:
            return
        payload = _decode_object(raw)
        if payload is None:
            self._json(400, {"error": "bad_json"})
            return
        origin = payload.pop("origin", None)
        cookie = payload.pop("cookie", None)
        payload.clear()
        del payload
        try:
            if not isinstance(cookie, str) or cookie.strip() == "":
                self._json(400, {"error": "cookie_missing"})
                return
            try:
                body = self.server.app.open_session(origin, cookie)
            except site_verify.VerifyError as exc:
                self._json(VERIFY_STATUS.get(exc.code, 502), {"error": exc.code})
                return
            except UserLimitError:
                self._json(503, {"error": "user_limit_reached"})
                return
            self._json(200, body)
        finally:
            cookie = ""
            del cookie

    def _post_pair(self) -> None:
        raw = self._read_limited(PAIR_BODY_LIMIT)
        if raw is None:
            return
        session = self._session()
        if session is None:
            return
        payload = _decode_object(raw)
        if payload is None:
            self._json(400, {"error": "bad_json"})
            return
        action = payload.get("action")
        app = self.server.app
        moment = app.now()
        if action == "create":
            if not app.limiter.allow(
                f"create:{session['sync_user_id']}",
                PAIR_CODE_LIMIT,
                PAIR_CODE_WINDOW,
                moment,
            ):
                self._json(429, {"error": "rate_limited"})
                return
            code, expires = app.store.create_pair(session["sync_user_id"], app.moment_ms())
            self._json(200, {"code": code, "expires_at": expires})
            return
        code = payload.get("code")
        if not isinstance(code, str) or len(code) != 6 or not code.isdigit():
            self._json(400, {"error": "bad_code"})
            return
        if action == "offer":
            blob = _decode_blob(payload.get("blob"), PAIR_BLOB_LIMIT)
            if isinstance(blob, str):
                status = 413 if blob == "too_large" else 400
                self._json(status, {"error": blob})
                return
            result = app.store.offer_pair(session["sync_user_id"], code, blob, app.moment_ms())
            if result == "forbidden":
                self._json(403, {"error": "forbidden"})
                return
            if result != "ok":
                self._json(404, {"error": "pair_not_found"})
                return
            self._json(200, {"ok": True})
            return
        if action == "redeem":
            ip = self._client_ip()
            if not app.limiter.allow(
                f"redeem:{session['token_hash']}",
                REDEEM_LIMIT,
                REDEEM_WINDOW,
                moment,
            ) or not app.limiter.allow(
                f"redeem-ip:{ip}",
                REDEEM_IP_LIMIT,
                REDEEM_WINDOW,
                moment,
            ):
                self._json(429, {"error": "rate_limited"})
                return
            result, blob, owner = app.store.redeem_pair(
                session["token_hash"],
                session["sync_user_id"],
                code,
                app.moment_ms(),
            )
            if result == "empty":
                self._json(409, {"error": "pair_not_ready"})
                return
            if result != "ok" or blob is None:
                self._json(404, {"error": "pair_not_found"})
                return
            self._json(
                200,
                {
                    "ok": True,
                    "blob": base64.b64encode(blob).decode("ascii"),
                    "sync_user_id": owner,
                },
            )
            return
        self._json(400, {"error": "bad_action"})

    def _client_ip(self) -> str:
        peer_raw = self.client_address[0] if self.client_address else ""
        peer = _parse_ip(peer_raw)
        if peer is None:
            return peer_raw
        trusted = self.server.app.trusted_proxies
        if not _is_trusted_proxy(peer, trusted):
            return str(peer)
        xff_headers = self.headers.get_all("X-Forwarded-For") or []
        if xff_headers:
            entries = [part.strip() for header in xff_headers for part in header.split(",")]
            for entry in reversed(entries):
                addr = _parse_ip(entry)
                if addr is None:
                    break
                if not _is_trusted_proxy(addr, trusted):
                    return str(addr)
        real_ip = _parse_ip(self.headers.get("X-Real-IP"))
        if real_ip is not None:
            return str(real_ip)
        return str(peer)

    def _session(self, close_on_fail: bool = False):
        token = _bearer(self.headers.get("Authorization"))
        if token is None:
            if close_on_fail:
                self.close_connection = True
            self._json(401, {"error": "unauthorized"})
            return None
        session = self.server.app.store.authenticate(token, self.server.app.moment_ms())
        if session is None:
            if close_on_fail:
                self.close_connection = True
            self._json(401, {"error": "unauthorized"})
            return None
        return session

    def _route(self):
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.query or parsed.fragment:
            self.close_connection = True
            self._json(400, {"error": "bad_request"})
            return None
        path = urllib.parse.unquote(parsed.path)
        if path.startswith("//") or "\\" in path or ".." in path.split("/"):
            self.close_connection = True
            self._json(400, {"error": "bad_request"})
            return None
        return path

    def _read_limited(self, limit: int):
        header = self.headers.get("Content-Length")
        if header is None:
            self.close_connection = True
            self._json(411, {"error": "length_required"})
            return None
        try:
            length = int(header)
        except ValueError:
            self.close_connection = True
            self._json(400, {"error": "bad_length"})
            return None
        if length < 0 or length > limit:
            self.close_connection = True
            self._json(413, {"error": "too_large"})
            return None
        deadline = self._active_deadline()
        chunks: list[bytes] = []
        remaining_bytes = length
        read_fn = getattr(self.rfile, "read1", self.rfile.read)
        try:
            while remaining_bytes > 0:
                self._apply_deadline(deadline)
                chunk = read_fn(min(65536, remaining_bytes))
                if not chunk:
                    break
                chunks.append(chunk)
                remaining_bytes -= len(chunk)
        except TimeoutError:
            self.close_connection = True
            if not self._sent:
                try:
                    self.connection.settimeout(1.0)
                    self._json(408, {"error": "request_timeout"})
                except OSError:
                    pass
            return None
        data = b"".join(chunks)
        if len(data) != length:
            self.close_connection = True
            self._json(400, {"error": "bad_length"})
            return None
        return data

    def _json(self, status: int, obj: dict) -> None:
        if self._sent:
            return
        self._sent = True
        raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self._write(status, raw, "application/json; charset=utf-8")

    def _empty(self, status: int) -> None:
        if self._sent:
            return
        self._sent = True
        self._write(status, b"", "application/json; charset=utf-8")

    def _write_bucket_json(self, status: int, row: dict) -> None:
        if self._sent:
            return
        self._sent = True
        ciphertext = row["ciphertext"]
        prefix = f'{{"rev":{int(row["rev"])},"ciphertext":"'.encode("ascii")
        b64_len = ((len(ciphertext) + 2) // 3) * 4
        suffix = (
            f'","sha256":{json.dumps(row["sha256"], ensure_ascii=False)},'
            f'"updated_at":{int(row["updated_at"])}}}'
        ).encode()
        content_length = len(prefix) + b64_len + len(suffix)
        deadline = time.monotonic() + float(self.download_timeout)
        self.close_connection = True
        self._apply_deadline(deadline)
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(content_length))
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        view = memoryview(ciphertext)
        try:
            self._apply_deadline(deadline)
            self.wfile.write(prefix)
            for offset in range(0, len(view), BUCKET_STREAM_CHUNK_BYTES):
                self._apply_deadline(deadline)
                chunk = base64.b64encode(view[offset : offset + BUCKET_STREAM_CHUNK_BYTES])
                self.wfile.write(chunk)
            self._apply_deadline(deadline)
            self.wfile.write(suffix)
        finally:
            view.release()
        self._log_event(status)

    def _write(self, status: int, raw: bytes, content_type: str) -> None:
        self.close_connection = True
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if raw:
            self.wfile.write(raw)
        self._log_event(status)

    def _log_event(self, status: int) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if len(path) > 128:
            path = path[:128]
        self.server.app.log.event(self.command, path, status)


def _bucket_name(path: str):
    prefix = "/v1/buckets/"
    if not path.startswith(prefix):
        return None
    name = path[len(prefix) :]
    if name == "" or "/" in name or not name.isascii():
        return None
    return name


def _bearer(header):
    if not isinstance(header, str):
        return None
    if len(header) < 8 or header[:7].lower() != "bearer ":
        return None
    token = header[7:].strip()
    if token == "" or any(ch.isspace() for ch in token):
        return None
    return token


def _decode_object(raw: bytes):
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError):
        return None
    if not isinstance(value, dict):
        return None
    return value


def _parse_if_match(raw):
    if raw is None:
        return None
    value = raw.strip()
    if value.startswith(("W/", "w/")):
        return None
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
        value = value[1:-1]
    if value == "" or len(value) > 18 or not value.isdigit():
        return None
    return int(value)


def _parse_ciphertext(payload: dict, limit: int):
    claimed = payload.get("sha256")
    encoded = payload.get("ciphertext")
    if not isinstance(claimed, str) or len(claimed) != 64:
        return "bad_sha256"
    try:
        int(claimed, 16)
    except ValueError:
        return "bad_sha256"
    raw = _decode_b64(encoded)
    if raw is None:
        return "bad_ciphertext"
    if len(raw) == 0:
        return "bad_ciphertext"
    if len(raw) > limit:
        return "too_large"
    digest = hashlib.sha256(raw).hexdigest()
    if claimed.lower() != digest:
        return "sha256_mismatch"
    return raw, digest


def _decode_blob(value, limit: int):
    raw = _decode_b64(value)
    if raw is None or len(raw) == 0:
        return "bad_blob"
    if len(raw) > limit:
        return "too_large"
    return raw


def _decode_b64(value):
    if not isinstance(value, str) or value.strip() == "":
        return None
    padded = value + ("=" * ((4 - len(value) % 4) % 4))
    try:
        return base64.b64decode(padded, validate=True)
    except (ValueError, binascii.Error):
        try:
            return base64.urlsafe_b64decode(padded)
        except (ValueError, binascii.Error):
            return None


def parse_trusted_proxies(
    raw: str | None,
) -> tuple[ipaddress.IPv4Network | ipaddress.IPv6Network, ...]:
    if raw is None:
        return ()
    if not isinstance(raw, str):
        raise ValueError("bad_trusted_proxies")  # noqa: TRY004
    stripped = raw.strip()
    if stripped == "":
        return ()
    networks = []
    for part in stripped.split(","):
        entry = part.strip()
        if entry == "":
            raise ValueError("bad_trusted_proxies")
        networks.append(ipaddress.ip_network(entry, strict=False))
    return tuple(networks)


def _parse_ip(raw: str | None):
    if not isinstance(raw, str):
        return None
    value = raw.strip()
    if value == "":
        return None
    try:
        addr = ipaddress.ip_address(value)
    except ValueError:
        return None
    if isinstance(addr, ipaddress.IPv6Address) and addr.ipv4_mapped is not None:
        return addr.ipv4_mapped
    return addr


def _is_trusted_proxy(addr, networks) -> bool:
    return any(addr.version == net.version and addr in net for net in networks)


def _bucket_json(row: dict) -> dict:
    return {
        "rev": int(row["rev"]),
        "ciphertext": base64.b64encode(row["ciphertext"]).decode("ascii"),
        "sha256": row["sha256"],
        "updated_at": int(row["updated_at"]),
    }


def _bucket_meta_json(row: dict) -> dict:
    return {
        "rev": int(row["rev"]),
        "sha256": row["sha256"],
        "updated_at": int(row["updated_at"]),
    }


def inspect_db_history(db_path: str) -> dict[str, Any]:
    if not os.path.isfile(db_path):
        raise FileNotFoundError("db_not_found")
    uri = f"{Path(db_path).resolve().as_uri()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    try:
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA query_only=ON")
        conn.execute("PRAGMA busy_timeout=3000")
        tables = {
            str(row["name"])
            for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
        }
        blobs: list[dict[str, Any]] = []
        if "blobs" in tables:
            for row in conn.execute(
                """
                SELECT name, rev, LENGTH(ciphertext) AS size, updated_at
                FROM blobs
                ORDER BY name ASC, rev DESC, updated_at DESC
                """
            ):
                blobs.append(
                    {
                        "bucket": str(row["name"]),
                        "rev": int(row["rev"]),
                        "bytes": int(row["size"]),
                        "updated_at": int(row["updated_at"]),
                    }
                )
        history: list[dict[str, Any]] = []
        if "blob_history" in tables:
            for row in conn.execute(
                """
                SELECT id, name, rev, LENGTH(ciphertext) AS size, reason, updated_at, archived_at
                FROM blob_history
                ORDER BY id DESC
                """
            ):
                history.append(
                    {
                        "id": int(row["id"]),
                        "bucket": str(row["name"]),
                        "rev": int(row["rev"]),
                        "bytes": int(row["size"]),
                        "reason": str(row["reason"]),
                        "updated_at": int(row["updated_at"]),
                        "archived_at": int(row["archived_at"]),
                    }
                )
        return {"blobs": blobs, "history": history}
    finally:
        conn.close()


def restore_db_history(
    data_dir: str,
    history_id: int,
    moment_ms: int | None = None,
) -> dict[str, Any]:
    db_path = os.path.join(data_dir, "sync.db")
    if not os.path.isfile(db_path):
        raise FileNotFoundError("db_not_found")
    store = Store(data_dir)
    try:
        ts = int(time.time() * 1000) if moment_ms is None else int(moment_ms)
        return store.restore_blob_from_history(history_id, ts)
    finally:
        store.close()


def _main_inspect_history(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="wnacg-sync inspect-history")
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("WNACG_SYNC_DATA_DIR", "wnacg-sync-data"),
    )
    parser.add_argument("--db", default=None)
    args = parser.parse_args(argv)
    db_path = args.db or os.path.join(args.data_dir, "sync.db")
    try:
        summary = inspect_db_history(db_path)
    except (FileNotFoundError, sqlite3.Error):
        return 2
    sys.stdout.write(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return 0


def _main_restore_history(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="wnacg-sync restore-history")
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("WNACG_SYNC_DATA_DIR", "wnacg-sync-data"),
    )
    parser.add_argument("--history-id", type=int, required=True)
    args = parser.parse_args(argv)
    if args.history_id <= 0:
        return 2
    try:
        result = restore_db_history(args.data_dir, args.history_id)
    except (FileNotFoundError, LookupError, sqlite3.Error):
        return 2
    sys.stdout.write(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return 0


def main(argv: list[str] | None = None) -> int:
    raw_argv = sys.argv[1:] if argv is None else list(argv)
    if raw_argv and raw_argv[0] == "inspect-history":
        return _main_inspect_history(raw_argv[1:])
    if raw_argv and raw_argv[0] == "restore-history":
        return _main_restore_history(raw_argv[1:])

    parser = argparse.ArgumentParser(prog="wnacg-sync")
    parser.add_argument("--host", default=os.environ.get("WNACG_SYNC_HOST", DEFAULT_HOST))
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("WNACG_SYNC_PORT", str(DEFAULT_PORT))),
    )
    parser.add_argument(
        "--data-dir",
        default=os.environ.get("WNACG_SYNC_DATA_DIR", "wnacg-sync-data"),
    )
    parser.add_argument(
        "--trusted-proxies",
        default=os.environ.get("WNACG_SYNC_TRUSTED_PROXIES", DEFAULT_TRUSTED_PROXIES),
    )
    parser.add_argument(
        "--allowed-origins",
        default=os.environ.get("WNACG_SYNC_ALLOWED_ORIGINS", DEFAULT_ALLOWED_ORIGINS),
    )
    parser.add_argument(
        "--canonical-mirror-hosts",
        default=os.environ.get(
            "WNACG_SYNC_CANONICAL_MIRROR_HOSTS", DEFAULT_CANONICAL_MIRROR_HOSTS
        ),
    )
    parser.add_argument(
        "--max-db-bytes",
        default=os.environ.get("WNACG_SYNC_MAX_DB_BYTES", str(DEFAULT_MAX_DB_BYTES)),
    )
    parser.add_argument(
        "--max-users",
        default=os.environ.get("WNACG_SYNC_MAX_USERS", str(DEFAULT_MAX_USERS)),
    )
    parser.add_argument(
        "--history-max-per-bucket",
        default=os.environ.get(
            "WNACG_SYNC_HISTORY_MAX_PER_BUCKET", str(DEFAULT_HISTORY_MAX_PER_BUCKET)
        ),
    )
    parser.add_argument(
        "--preshrink-max-per-bucket",
        default=os.environ.get(
            "WNACG_SYNC_PRESHRINK_MAX_PER_BUCKET", str(DEFAULT_PRESHRINK_MAX_PER_BUCKET)
        ),
    )
    parser.add_argument(
        "--backup-retention-days",
        default=os.environ.get(
            "WNACG_SYNC_BACKUP_RETENTION_DAYS", str(DEFAULT_BACKUP_RETENTION_DAYS)
        ),
    )
    parser.add_argument(
        "--backup-interval-sec",
        default=os.environ.get(
            "WNACG_SYNC_BACKUP_INTERVAL_SEC", str(DEFAULT_BACKUP_INTERVAL_SEC)
        ),
    )
    args = parser.parse_args(raw_argv)
    if args.port < 1 or args.port > 65535:
        return 2
    try:
        verify_proxy = site_verify.parse_verify_proxy(os.environ.get("WNACG_SYNC_VERIFY_PROXY"))
        trusted_proxies = parse_trusted_proxies(args.trusted_proxies)
        allowed_origins = site_verify.parse_allowed_origins(args.allowed_origins)
        canonical_mirror_hosts = site_verify.parse_canonical_mirror_hosts(
            args.canonical_mirror_hosts
        )
        max_db_bytes = int(args.max_db_bytes)
        max_users = int(args.max_users)
        history_max_per_bucket = int(args.history_max_per_bucket)
        preshrink_max_per_bucket = int(args.preshrink_max_per_bucket)
        backup_retention_days = int(args.backup_retention_days)
        backup_interval_sec = float(args.backup_interval_sec)
        if (
            max_db_bytes < 0
            or max_users < 0
            or history_max_per_bucket < 0
            or preshrink_max_per_bucket < 0
            or backup_retention_days < 0
            or backup_interval_sec <= 0
        ):
            raise ValueError("invalid_limit")
    except ValueError:
        return 2
    app = App(
        args.data_dir,
        verify_proxy=verify_proxy,
        trusted_proxies=trusted_proxies,
        allowed_origins=allowed_origins,
        canonical_mirror_hosts=canonical_mirror_hosts,
        max_db_bytes=max_db_bytes,
        max_users=max_users,
        history_max_per_bucket=history_max_per_bucket,
        preshrink_max_per_bucket=preshrink_max_per_bucket,
        backup_retention_days=backup_retention_days,
        backup_interval_sec=backup_interval_sec,
    )
    httpd = SyncHTTPServer((args.host, args.port), app)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        return 0
    finally:
        httpd.server_close()
        app.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
