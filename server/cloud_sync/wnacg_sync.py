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
import ipaddress
import json
import os
import secrets
import sqlite3
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import site_verify


DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 8787
DEFAULT_TRUSTED_PROXIES = "127.0.0.1,::1"
TOKEN_BYTES = 32
TOKEN_TTL_SECONDS = 90 * 24 * 60 * 60
PAIR_TTL_SECONDS = 300
PAIR_CODE_LIMIT = 5
PAIR_CODE_WINDOW = 600
REDEEM_LIMIT = 10
REDEEM_WINDOW = 600
REDEEM_IP_LIMIT = 30
SESSION_IP_LIMIT = 20
SESSION_IP_WINDOW = 600
REQUEST_TIMEOUT_SECONDS = 5
MAX_CONCURRENT_CONNECTIONS = 16
HISTORY_UPLOAD_CONCURRENCY = 1
BUCKET_UPLOAD_CONCURRENCY = 2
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

VERIFY_STATUS = {
    "bad_origin": 400,
    "cookie_missing": 400,
    "not_logged_in": 401,
    "cloudflare": 403,
    "cross_origin": 403,
    "redirect_rejected": 403,
    "timeout": 504,
    "upstream_too_large": 502,
    "upstream": 502,
}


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
    def __init__(self, data_dir: str) -> None:
        ensure_private_dir(data_dir)
        self.data_dir = data_dir
        self.path = os.path.join(data_dir, "sync.db")
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(self.path, check_same_thread=False, isolation_level=None)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._conn.execute("PRAGMA synchronous=NORMAL")
        self._conn.execute("PRAGMA foreign_keys=ON")
        self._conn.execute("PRAGMA busy_timeout=3000")
        self._conn.execute("PRAGMA cache_size=-256")
        self._conn.execute("PRAGMA mmap_size=0")
        self._migrate()
        if os.name != "nt":
            os.chmod(self.path, 0o600)

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def checkpoint(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA wal_checkpoint(FULL)")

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
            """
        )

    def ensure_user(self, origin: str, nicename: str, moment_ms: int) -> str:
        if not isinstance(nicename, str):
            raise ValueError("invalid nicename")
        cleaned = nicename.strip()
        if not cleaned or cleaned == _RETIRED_FALLBACK_NICENAME:
            raise ValueError("invalid nicename")
        user_id = hashlib.sha256(f"{origin}\n{nicename}".encode("utf-8")).hexdigest()
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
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

    def authenticate(self, token: str, moment_ms: int):
        digest = token_hash(token)
        with self._lock:
            row = self._conn.execute(
                "SELECT token_hash, sync_user_id, expires_at FROM tokens WHERE token_hash = ?",
                (digest,),
            ).fetchone()
            if row is None:
                return None
            if int(row["expires_at"]) <= moment_ms:
                self._conn.execute("BEGIN IMMEDIATE")
                try:
                    self._conn.execute("DELETE FROM tokens WHERE token_hash = ?", (digest,))
                    self._conn.execute("COMMIT")
                except Exception:
                    self._conn.execute("ROLLBACK")
                    raise
                return None
            expires = moment_ms + TOKEN_TTL_SECONDS * 1000
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                self._conn.execute(
                    "UPDATE tokens SET expires_at = ? WHERE token_hash = ?",
                    (expires, digest),
                )
                self._conn.execute("COMMIT")
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
            return {"token_hash": digest, "sync_user_id": row["sync_user_id"], "expires_at": expires}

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
        with self._lock:
            row = self._conn.execute(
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

    def put_blob(self, user_id: str, name: str, if_match: int, ciphertext: bytes, digest: str, moment_ms: int):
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
            except Exception:
                self._conn.execute("ROLLBACK")
                raise
        return "ok", saved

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


class App:
    def __init__(
        self,
        data_dir: str,
        transport=None,
        now=None,
        timeout: float = site_verify.FETCH_TIMEOUT_SECONDS,
        verify_proxy: str | None = None,
        trusted_proxies=None,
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
        self.store = Store(data_dir)
        self.transport = chosen
        self.now = now or time.time
        self.timeout = timeout
        self.trusted_proxies = parsed_proxies
        self.limiter = RateLimiter()
        self.log = AuditLog()

    def close(self) -> None:
        self.store.close()

    def moment_ms(self) -> int:
        return now_ms(self.now)

    def open_session(self, origin, cookie) -> dict:
        verified = site_verify.verify_login(
            origin,
            cookie,
            self.transport,
            timeout=self.timeout,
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
    # Bounded worker concurrency + upload gates keep memory inside the 128MB cap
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
    ) -> None:
        self.app = app
        self.max_workers = max(1, int(max_workers))
        self._worker_slots = threading.BoundedSemaphore(self.max_workers)
        self.history_upload_gate = threading.BoundedSemaphore(
            max(1, int(history_upload_concurrency))
        )
        self.bucket_upload_gate = threading.BoundedSemaphore(
            max(1, int(bucket_upload_concurrency))
        )
        self._closing = threading.Event()
        super().__init__(address, Handler)

    def process_request(self, request, client_address) -> None:
        while not self._worker_slots.acquire(timeout=0.1):
            if self._closing.is_set():
                self.shutdown_request(request)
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


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "wnacg-sync"
    sys_version = ""
    timeout = REQUEST_TIMEOUT_SECONDS

    def setup(self) -> None:
        super().setup()
        if self.timeout is not None:
            self.connection.settimeout(self.timeout)

    def log_message(self, fmt, *args):
        return

    def log_error(self, fmt, *args):
        return

    def handle_one_request(self):
        self._sent = False
        try:
            super().handle_one_request()
        except (ConnectionError, TimeoutError):
            self.close_connection = True
        except Exception:
            self.close_connection = True
            if not self._sent:
                try:
                    self._json(500, {"error": "internal"})
                except Exception:
                    self.close_connection = True

    def send_error(self, code, message=None, explain=None):
        self._json(code, {"error": "bad_request"})

    def do_GET(self):
        self._guard(self._get)

    def do_PUT(self):
        self._guard(self._put)

    def do_POST(self):
        self._guard(self._post)

    def do_DELETE(self):
        self._guard(self._delete)

    def _guard(self, method) -> None:
        try:
            method()
        except (ConnectionError, TimeoutError):
            raise
        except site_verify.VerifyError as exc:
            self._json(VERIFY_STATUS.get(exc.code, 502), {"error": exc.code})
        except Exception:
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
        row = self.server.app.store.get_blob(session["sync_user_id"], name)
        if row is None:
            self._json(404, {"error": "not_found"})
            return
        self._json(200, _bucket_json(row))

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
        gate = (
            self.server.history_upload_gate
            if name == "history"
            else self.server.bucket_upload_gate
        )
        with gate:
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
            if_match = _parse_if_match(self.headers.get("If-Match"))
            if if_match is None:
                if self.headers.get("If-Match") is None:
                    self._json(428, {"error": "if_match_required"})
                else:
                    self._json(400, {"error": "bad_if_match"})
                return
            outcome, row = self.server.app.store.put_blob(
                session["sync_user_id"],
                name,
                if_match,
                ciphertext,
                digest,
                self.server.app.moment_ms(),
            )
            del ciphertext
            if outcome == "conflict":
                self._json(409, _bucket_json(row))
                return
            if outcome == "missing":
                self._json(412, {"error": "precondition_failed"})
                return
            self._json(200, _bucket_meta_json(row))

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
        session = self.server.app.store.authenticate(token, self.server.app.moment_ms())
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
        data = self.rfile.read(length)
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
    if value.startswith("W/") or value.startswith("w/"):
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
        raise ValueError("bad_trusted_proxies")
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


def main(argv: list[str] | None = None) -> int:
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
    args = parser.parse_args(argv)
    if args.port < 1 or args.port > 65535:
        return 2
    try:
        verify_proxy = site_verify.parse_verify_proxy(os.environ.get("WNACG_SYNC_VERIFY_PROXY"))
        trusted_proxies = parse_trusted_proxies(args.trusted_proxies)
    except ValueError:
        return 2
    app = App(args.data_dir, verify_proxy=verify_proxy, trusted_proxies=trusted_proxies)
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
