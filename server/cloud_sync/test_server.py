"""Server tests. They mock the official site and never open a public network."""

from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import socket
import sqlite3
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from typing import Any
from unittest import mock

import site_verify
import wnacg_sync

SENTINEL = "sessionid=wnacg_cookie_SENTINEL_4f91c2e8b7; Path=/"
ORIGIN = "https://example.com"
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


class ScriptedTransport:
    def __init__(self) -> None:
        self.routes: dict[str, dict[str, Any]] = {}
        self.calls: list[dict[str, Any]] = []

    def add(self, url, status=200, headers=None, body=b"", error=None) -> None:
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.routes[url] = {
            "status": status,
            "headers": headers or {},
            "body": body,
            "error": error,
        }

    def exchange(self, url, cookie, timeout):
        self.calls.append({"url": url, "cookie": cookie, "timeout": timeout})
        route = self.routes.get(url)
        if route is None:
            raise site_verify.VerifyError("upstream")
        if route["error"] is not None:
            raise route["error"]
        headers = {key.lower(): value for key, value in route["headers"].items()}
        return site_verify.Exchange(route["status"], headers, route["body"])


def users_url(origin: str) -> str:
    return origin.rstrip("/") + "/users.html"


def logged_in_html(name: str = "alice") -> str:
    return (
        "<!DOCTYPE html><html><body>"
        f"<p class=\"nikename_p\">{name}</p>"
        "<a href=\"/users-logout\">退出</a>"
        "</body></html>"
    )


def logged_out_html() -> str:
    return (
        "<!DOCTYPE html><html><body>"
        "<form action=\"/login\" method=\"post\">"
        "<input name=\"login\" type=\"text\">"
        "<input type=\"password\" name=\"pass\">"
        "</form><p>请先登录</p></body></html>"
    )


def bucket_body(raw: bytes, sha: str | None = None) -> dict:
    digest = hashlib.sha256(raw).hexdigest() if sha is None else sha
    return {"sha256": digest, "ciphertext": base64.b64encode(raw).decode("ascii")}


class ServerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.clock = {"now": 1_700_000_000}
        self.transport = ScriptedTransport()
        self.app = wnacg_sync.App(
            self.tmp.name,
            transport=self.transport,
            now=lambda: self.clock["now"],
        )
        try:
            self.httpd = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), self.app)
            self.port = self.httpd.server_address[1]
            self.db = os.path.join(self.tmp.name, "sync.db")
            self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
            self.thread.start()
            self.addCleanup(self.stop)
        except Exception:
            self.app.close()
            raise
        deadline = time.time() + 3
        while True:
            try:
                status, payload = self.call("GET", "/healthz", timeout=0.5)
            except (urllib.error.URLError, TimeoutError, ConnectionError):
                status, payload = 0, {}
            if status == 200 and payload.get("ok") is True:
                break
            if time.time() > deadline:
                self.fail("server did not accept health checks")
            time.sleep(0.02)

    def stop(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(5)
        self.app.close()

    def call(self, method, path, body=None, token=None, if_match=None, timeout=30, headers=None):
        url = f"http://127.0.0.1:{self.port}{path}"
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Accept", "application/json")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        if token is not None:
            request.add_header("Authorization", f"Bearer {token}")
        if if_match is not None:
            request.add_header("If-Match", str(if_match))
        if headers:
            for key, value in headers.items():
                request.add_header(key, value)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                raw = response.read()
                status = response.status
        except urllib.error.HTTPError as exc:
            try:
                raw = exc.read()
                status = exc.code
            finally:
                exc.close()
        if not raw:
            return status, {}
        return status, json.loads(raw.decode("utf-8"))

    def login(self, origin=ORIGIN, cookie=SENTINEL, html=None, name="alice"):
        self.transport.add(users_url(origin), 200, {}, html or logged_in_html(name))
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": origin, "cookie": cookie},
        )
        self.assertEqual(status, 200, payload)
        return payload

    def query(self, sql, args=()):
        self.app.store.checkpoint()
        connection = sqlite3.connect(self.db)
        try:
            return connection.execute(sql, args).fetchall()
        finally:
            connection.close()

    def data_bytes(self) -> bytes:
        self.app.store.checkpoint()
        blob = b""
        with self.app.backup_scheduler._run_lock:
            for dirpath, _, names in os.walk(self.tmp.name):
                for name in names:
                    with open(os.path.join(dirpath, name), "rb") as handle:
                        blob += handle.read()
        return blob

    def assert_secret_absent(self, *values: str) -> None:
        raw = self.data_bytes()
        log = self.app.log.text()
        for value in values:
            self.assertNotIn(value.encode("utf-8"), raw)
            self.assertNotIn(value, log)

    def test_healthz_and_listen_defaults(self) -> None:
        self.assertEqual(wnacg_sync.DEFAULT_HOST, "127.0.0.1")
        self.assertEqual(wnacg_sync.DEFAULT_PORT, 8787)
        self.assertEqual(wnacg_sync.BUCKETS, BUCKETS)
        self.assertEqual(wnacg_sync.PLAIN_BUCKET_LIMIT, 2 * 1024 * 1024)
        self.assertEqual(wnacg_sync.PLAIN_HISTORY_LIMIT, 4 * 1024 * 1024)
        status, payload = self.call("GET", "/healthz")
        self.assertEqual(status, 200)
        self.assertEqual(payload, {"ok": True})
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}/healthz", method="HEAD")
        with urllib.request.urlopen(req, timeout=5) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.read(), b"")
        req_missing = urllib.request.Request(f"http://127.0.0.1:{self.port}/missing", method="HEAD")
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(req_missing, timeout=5)
        self.assertEqual(ctx.exception.code, 404)
        ctx.exception.close()

    def test_login_success_stores_token_hash_only(self) -> None:
        payload = self.login()
        token = payload["token"]
        self.assertRegex(token, r"^[0-9a-f]{64}$")
        self.assertEqual(payload["nicename"], "alice")
        self.assertRegex(payload["sync_user_id"], r"^[0-9a-f]{64}$")
        self.assertEqual(len(self.transport.calls), 1)
        self.assertEqual(self.transport.calls[0]["cookie"], SENTINEL)
        self.assertEqual(self.transport.calls[0]["timeout"], site_verify.FETCH_TIMEOUT_SECONDS)
        digest = hashlib.sha256(token.encode("utf-8")).hexdigest()
        self.assertEqual(self.query("SELECT token_hash FROM tokens")[0][0], digest)
        self.assertNotEqual(digest, token)
        self.assert_secret_absent(SENTINEL, token)
        self.assertNotIn(SENTINEL, json.dumps(payload))

    def test_login_failure_cloudflare_and_redirects(self) -> None:
        self.transport.add(users_url(ORIGIN), 200, {}, logged_out_html())
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 401, payload)
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)

        self.transport.add(
            users_url(ORIGIN),
            200,
            {},
            "<html><title>Just a moment...</title><body>Checking your browser before accessing</body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cloudflare")

        self.transport.add(
            users_url(ORIGIN),
            200,
            {"cf-mitigated": "challenge"},
            logged_in_html(),
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cloudflare")

        self.transport.add(
            users_url(ORIGIN),
            302,
            {"Location": "https://evil.example/users.html"},
            b"",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cross_origin")
        self.assertEqual([call["url"] for call in self.transport.calls], [users_url(ORIGIN)] * 4)
        self.assertTrue(all(call["cookie"] == SENTINEL for call in self.transport.calls))
        self.assert_secret_absent(SENTINEL)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)

    def test_custom_waf_403_429_and_5xx_are_not_misclassified_as_not_logged_in(self) -> None:
        # Custom Cloudflare WAF 403 page without cf-mitigated or standard challenge markers.
        self.transport.add(
            users_url(ORIGIN),
            403,
            {"server": "cloudflare", "cf-ray": "a7316835ed5326db-SIN"},
            "<!doctype html><html><head><title>403 · Access Denied</title></head>"
            "<body><h1>ACCESS DENIED</h1><p>Blocked by WAF</p></body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cloudflare")

        # HTTP 403 with an explicit login form still fails as not_logged_in.
        self.transport.add(
            users_url(ORIGIN),
            403,
            {"server": "cloudflare"},
            logged_out_html(),
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 401, payload)
        self.assertEqual(payload["error"], "not_logged_in")

        # HTTP 429 rate-limit must not report not_logged_in.
        self.transport.add(
            users_url(ORIGIN),
            429,
            {"server": "cloudflare", "retry-after": "30"},
            "<html><body>Too Many Requests</body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cloudflare")

        # Upstream 5xx must report upstream (502), not not_logged_in (401).
        self.transport.add(
            users_url(ORIGIN),
            503,
            {},
            "<html><body>Service Temporarily Unavailable</body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 502, payload)
        self.assertEqual(payload["error"], "upstream")

        # HTTP 401 still reports not_logged_in.
        self.transport.add(
            users_url(ORIGIN),
            401,
            {},
            "<html><body>Unauthorized</body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 401, payload)
        self.assertEqual(payload["error"], "not_logged_in")
        self.assert_secret_absent(SENTINEL)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)

    def test_scheme_relative_and_downgrade_redirects_are_rejected(self) -> None:
        self.transport.add(users_url(ORIGIN), 302, {"Location": "//evil.example/users.html"}, b"")
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual([call["url"] for call in self.transport.calls], [users_url(ORIGIN)])

        self.transport.calls.clear()
        self.transport.add(users_url(ORIGIN), 302, {"Location": "http://example.com/users.html"}, b"")
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cross_origin")
        self.assertEqual([call["url"] for call in self.transport.calls], [users_url(ORIGIN)])

    def test_same_origin_redirect_can_log_in(self) -> None:
        nxt = "https://example.com/home/users.html"
        self.transport.add(users_url(ORIGIN), 302, {"Location": "/home/users.html"}, b"")
        self.transport.add(nxt, 200, {}, logged_in_html())
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 200, payload)
        self.assertEqual(payload["nicename"], "alice")
        self.assertEqual([call["url"] for call in self.transport.calls], [users_url(ORIGIN), nxt])
        self.assert_secret_absent(SENTINEL, payload["token"])

    def test_meta_refresh_and_redirect_loop(self) -> None:
        html = (
            "<html><head><meta http-equiv=\"refresh\" "
            "content=\"0;url=https://evil.example/steal\"></head>"
            "<body><p class=\"nikename_p\">alice</p></body></html>"
        )
        self.transport.add(users_url(ORIGIN), 200, {}, html)
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "cross_origin")

        chain = [users_url(ORIGIN)]
        for index in range(1, 5):
            chain.append(f"https://example.com/r{index}")
        for index, url in enumerate(chain[:-1]):
            self.transport.add(url, 302, {"Location": chain[index + 1]}, b"")
        self.transport.add(chain[-1], 200, {}, logged_in_html())
        self.transport.calls.clear()
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 403, payload)
        self.assertEqual(payload["error"], "redirect_rejected")
        self.assertNotIn(chain[-1], [call["url"] for call in self.transport.calls])

    def test_timeout_and_oversized_site_page(self) -> None:
        self.transport.add(users_url(ORIGIN), error=TimeoutError())
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 504, payload)

        self.transport.add(users_url(ORIGIN), 200, {}, b"a" * (site_verify.MAX_PAGE_BYTES + 1))
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 502, payload)
        self.assertEqual(payload["error"], "upstream_too_large")
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)
        self.assert_secret_absent(SENTINEL)

    def test_origin_must_be_canonical_https(self) -> None:
        rejected = [
            "http://example.com",
            "https://user:pass@example.com",
            "https://example.com/users.html",
            "https://example.com?a=1",
            "https://example.com#frag",
            "https://example.com/extra",
            "https://example.com:8443",
            "https://example.com:80",
            "https://example.com:notaport",
            "https://rebind-port.invalid:8443",
        ]
        for origin in rejected:
            status, payload = self.call(
                "POST",
                "/v1/session",
                {"origin": origin, "cookie": SENTINEL},
            )
            self.assertEqual(status, 400, origin)
            self.assertEqual(payload["error"], "bad_origin")
        self.assertEqual(self.transport.calls, [])
        status, payload = self.call("POST", "/v1/session", {"origin": ORIGIN, "cookie": "   "})
        self.assertEqual(status, 400, payload)
        self.assertEqual(self.transport.calls, [])

    def test_schema_has_no_cookie_or_password_and_uses_wal(self) -> None:
        self.login()
        self.app.store.checkpoint()
        connection = sqlite3.connect(self.db)
        try:
            tables = connection.execute(
                "SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name"
            ).fetchall()
            names = [row[0] for row in tables if not row[0].startswith("sqlite_")]
            self.assertEqual(names, ["blob_history", "blobs", "pair_codes", "tokens", "users"])
            for name, sql in tables:
                lowered = (sql or "").lower()
                self.assertNotIn("cookie", lowered)
                self.assertNotIn("password", lowered)
                columns = [row[1].lower() for row in connection.execute(f"PRAGMA table_info({name})")]
                self.assertTrue(all("cookie" not in column and "password" not in column for column in columns))
            mode = connection.execute("PRAGMA journal_mode").fetchone()[0]
            self.assertEqual(mode.lower(), "wal")
        finally:
            connection.close()
        if os.name != "nt":
            self.assertEqual(os.stat(self.tmp.name).st_mode & 0o777, 0o700)

    def test_pair_binds_the_same_sync_user_and_is_single_use(self) -> None:
        alice = self.login(origin="https://alice.example", name="alice")
        bob = self.login(origin="https://bob.example", name="bob")
        self.assertNotEqual(alice["sync_user_id"], bob["sync_user_id"])
        status, created = self.call("POST", "/v1/pair", {"action": "create"}, token=alice["token"])
        self.assertEqual(status, 200, created)
        self.assertRegex(created["code"], r"^\d{6}$")
        self.assertIsInstance(created["expires_at"], int)
        code = created["code"]
        stored = self.query("SELECT code_hash FROM pair_codes")[0][0]
        self.assertEqual(stored, hashlib.sha256(code.encode("ascii")).hexdigest())
        status, payload = self.call(
            "POST",
            "/v1/pair",
            {"action": "offer", "code": code, "blob": base64.b64encode(b"nope").decode("ascii")},
            token=bob["token"],
        )
        self.assertEqual(status, 403, payload)
        status, payload = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": code},
            token=bob["token"],
        )
        self.assertEqual(status, 409, payload)
        blob = b"wrapped-data-key"
        status, payload = self.call(
            "POST",
            "/v1/pair",
            {"action": "offer", "code": code, "blob": base64.b64encode(blob).decode("ascii")},
            token=alice["token"],
        )
        self.assertEqual(status, 200, payload)
        status, first = self.call("PUT", "/v1/buckets/settings", bucket_body(b"from-alice"), token=alice["token"], if_match=0)
        self.assertEqual(status, 200, first)
        status, missing = self.call("GET", "/v1/buckets/settings", token=bob["token"])
        self.assertEqual(status, 404, missing)
        status, redeemed = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": code},
            token=bob["token"],
        )
        self.assertEqual(status, 200, redeemed)
        self.assertEqual(base64.b64decode(redeemed["blob"]), blob)
        self.assertEqual(redeemed["sync_user_id"], alice["sync_user_id"])
        status, seen = self.call("GET", "/v1/buckets/settings", token=bob["token"])
        self.assertEqual(status, 200, seen)
        self.assertEqual(base64.b64decode(seen["ciphertext"]), b"from-alice")
        status, saved = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"from-bob"),
            token=bob["token"],
            if_match=seen["rev"],
        )
        self.assertEqual(status, 200, saved)
        status, alice_seen = self.call("GET", "/v1/buckets/settings", token=alice["token"])
        self.assertEqual(base64.b64decode(alice_seen["ciphertext"]), b"from-bob")
        status, again = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": code},
            token=bob["token"],
        )
        self.assertEqual(status, 404, again)
        self.assertEqual(self.query("SELECT COUNT(*) FROM pair_codes")[0][0], 0)
        self.assert_secret_absent(SENTINEL, alice["token"], bob["token"])

    def test_pair_rate_limit_and_expiry(self) -> None:
        alice = self.login()
        codes = []
        for _ in range(wnacg_sync.PAIR_CODE_LIMIT):
            status, payload = self.call("POST", "/v1/pair", {"action": "create"}, token=alice["token"])
            self.assertEqual(status, 200, payload)
            codes.append(payload["code"])
        status, payload = self.call("POST", "/v1/pair", {"action": "create"}, token=alice["token"])
        self.assertEqual(status, 429, payload)
        self.assertEqual(self.query("SELECT COUNT(*) FROM pair_codes")[0][0], wnacg_sync.PAIR_CODE_LIMIT)

        guesses: list[str] = []
        number = 0
        while len(guesses) < wnacg_sync.REDEEM_LIMIT + 1:
            candidate = f"{number:06d}"
            number += 1
            if candidate not in codes:
                guesses.append(candidate)
        statuses = []
        for candidate in guesses:
            status, payload = self.call(
                "POST",
                "/v1/pair",
                {"action": "redeem", "code": candidate},
                token=alice["token"],
            )
            statuses.append(status)
        self.assertEqual(statuses[: wnacg_sync.REDEEM_LIMIT], [404] * wnacg_sync.REDEEM_LIMIT)
        self.assertEqual(statuses[-1], 429)

        self.clock["now"] += wnacg_sync.PAIR_CODE_WINDOW
        status, created = self.call("POST", "/v1/pair", {"action": "create"}, token=alice["token"])
        self.assertEqual(status, 200, created)
        status, payload = self.call(
            "POST",
            "/v1/pair",
            {
                "action": "offer",
                "code": created["code"],
                "blob": base64.b64encode(b"k").decode("ascii"),
            },
            token=alice["token"],
        )
        self.assertEqual(status, 200, payload)
        self.clock["now"] += wnacg_sync.PAIR_TTL_SECONDS + 1
        status, payload = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": created["code"]},
            token=alice["token"],
        )
        self.assertEqual(status, 404, payload)

    def test_buckets_round_trip_conflict_and_limits(self) -> None:
        grant = self.login()
        token = grant["token"]
        status, payload = self.call("PUT", "/v1/buckets/lists", bucket_body(b"z"), token=token)
        self.assertEqual(status, 428, payload)
        status, payload = self.call(
            "PUT",
            "/v1/buckets/shelf",
            bucket_body(b"z"),
            token=token,
            if_match=5,
        )
        self.assertEqual(status, 412, payload)
        for name in BUCKETS:
            status, missing = self.call("GET", f"/v1/buckets/{name}", token=token)
            self.assertEqual(status, 404, missing)
            raw = f"cipher-{name}".encode()
            status, saved = self.call(
                "PUT",
                f"/v1/buckets/{name}",
                bucket_body(raw),
                token=token,
                if_match=0,
            )
            self.assertEqual(status, 200, saved)
            self.assertEqual(saved["rev"], 1)
            self.assertIsInstance(saved["rev"], int)
            self.assertNotIsInstance(saved["rev"], bool)
            self.assertEqual(saved["updated_at"], int(self.clock["now"] * 1000))
            self.assertEqual(saved["sha256"], hashlib.sha256(raw).hexdigest())
            self.assertNotIn("ciphertext", saved)
            self.assertEqual(set(saved.keys()), {"rev", "sha256", "updated_at"})
            status, loaded = self.call("GET", f"/v1/buckets/{name}", token=token)
            self.assertEqual(loaded["rev"], 1)
            self.assertEqual(base64.b64decode(loaded["ciphertext"]), raw)
            self.assertEqual(loaded["sha256"], hashlib.sha256(raw).hexdigest())

        status, payload = self.call("GET", "/v1/buckets/nope", token=token)
        self.assertEqual(status, 400, payload)
        status, payload = self.call("GET", "/v1/buckets/settings/extra", token=token)
        self.assertEqual(status, 404, payload)

        status, conflict = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"newer"),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 409, conflict)
        self.assertEqual(conflict["rev"], 1)
        self.assertEqual(base64.b64decode(conflict["ciphertext"]), b"cipher-settings")
        self.assertEqual(conflict["sha256"], hashlib.sha256(b"cipher-settings").hexdigest())
        status, saved = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"newer"),
            token=token,
            if_match=1,
        )
        self.assertEqual(status, 200, saved)
        self.assertEqual(saved["rev"], 2)
        self.assertEqual(saved["sha256"], hashlib.sha256(b"newer").hexdigest())
        self.assertEqual(saved["updated_at"], int(self.clock["now"] * 1000))
        self.assertNotIn("ciphertext", saved)
        self.assertEqual(set(saved.keys()), {"rev", "sha256", "updated_at"})

        status, payload = self.call(
            "PUT",
            "/v1/buckets/themes",
            bucket_body(b"x", sha="0" * 64),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 400, payload)
        self.assertEqual(payload["error"], "sha256_mismatch")
        status, missing = self.call("GET", "/v1/buckets/discover", token=token)
        self.assertEqual(status, 200, missing)

    def test_put_blob_lazy_conflict_read(self) -> None:
        grant = self.login()
        user_id = grant["sync_user_id"]
        first = b"initial-ciphertext"
        first_sha = hashlib.sha256(first).hexdigest()
        outcome, saved = self.app.store.put_blob(user_id, "history", 0, first, first_sha, 1000)
        self.assertEqual(outcome, "ok")
        self.assertEqual(saved, {"rev": 1, "sha256": first_sha, "updated_at": 1000})

        second = b"updated-ciphertext"
        second_sha = hashlib.sha256(second).hexdigest()
        queries: list[str] = []
        self.app.store._conn.set_trace_callback(queries.append)
        try:
            outcome, saved = self.app.store.put_blob(user_id, "history", 1, second, second_sha, 2000)
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertEqual(outcome, "ok")
        self.assertEqual(saved, {"rev": 2, "sha256": second_sha, "updated_at": 2000})
        selects = [q for q in queries if q.lstrip().upper().startswith("SELECT")]
        self.assertTrue(selects)
        self.assertTrue(all("ciphertext" not in q.lower() for q in selects), selects)

        conflict_queries: list[str] = []
        self.app.store._conn.set_trace_callback(conflict_queries.append)
        try:
            outcome, current = self.app.store.put_blob(user_id, "history", 1, b"stale", hashlib.sha256(b"stale").hexdigest(), 3000)
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertEqual(outcome, "conflict")
        self.assertEqual(
            current,
            {
                "rev": 2,
                "ciphertext": second,
                "sha256": second_sha,
                "updated_at": 2000,
            },
        )
        conflict_selects = [q for q in conflict_queries if q.lstrip().upper().startswith("SELECT")]
        self.assertEqual(len(conflict_selects), 2, conflict_selects)
        self.assertNotIn("ciphertext", conflict_selects[0].lower())
        self.assertIn("ciphertext", conflict_selects[1].lower())

    def test_oversize_ciphertext_is_rejected(self) -> None:
        grant = self.login()
        token = grant["token"]
        ordinary = b"a" * wnacg_sync.PLAIN_BUCKET_LIMIT
        status, saved = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(ordinary),
            token=token,
            if_match=0,
            timeout=60,
        )
        self.assertEqual(status, 200, None if status == 200 else saved)
        too_big = b"b" * (wnacg_sync.BUCKET_LIMIT + 1)
        status, payload = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(too_big),
            token=token,
            if_match=1,
            timeout=60,
        )
        self.assertEqual(status, 413, payload)
        status, loaded = self.call("GET", "/v1/buckets/settings", token=token)
        self.assertEqual(base64.b64decode(loaded["ciphertext"]), ordinary)

        history = b"h" * wnacg_sync.PLAIN_HISTORY_LIMIT
        status, saved = self.call(
            "PUT",
            "/v1/buckets/history",
            bucket_body(history),
            token=token,
            if_match=0,
            timeout=90,
        )
        self.assertEqual(status, 200, None if status == 200 else saved)
        history_too_big = b"H" * (wnacg_sync.HISTORY_LIMIT + 1)
        status, payload = self.call(
            "PUT",
            "/v1/buckets/history",
            bucket_body(history_too_big),
            token=token,
            if_match=1,
            timeout=90,
        )
        self.assertEqual(status, 413, payload)
        status, loaded = self.call("GET", "/v1/buckets/history", token=token, timeout=90)
        self.assertEqual(len(base64.b64decode(loaded["ciphertext"])), wnacg_sync.PLAIN_HISTORY_LIMIT)

    def test_delete_session_and_sliding_expiry(self) -> None:
        first = self.login()
        self.transport.add(users_url(ORIGIN), 200, {}, logged_in_html())
        status, second = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(second["sync_user_id"], first["sync_user_id"])
        status, saved = self.call(
            "PUT",
            "/v1/buckets/discover",
            bucket_body(b"keep"),
            token=first["token"],
            if_match=0,
        )
        self.assertEqual(status, 200, saved)
        status, loaded = self.call("GET", "/v1/buckets/discover", token=second["token"])
        self.assertEqual(base64.b64decode(loaded["ciphertext"]), b"keep")

        status, payload = self.call("DELETE", "/v1/session", token=first["token"])
        self.assertEqual(status, 204, payload)
        status, payload = self.call("GET", "/v1/buckets/discover", token=first["token"])
        self.assertEqual(status, 401, payload)
        self.assertEqual(
            self.query("SELECT COUNT(*) FROM tokens WHERE token_hash = ?", (hashlib.sha256(first["token"].encode()).hexdigest(),))[0][0],
            0,
        )
        status, payload = self.call("DELETE", "/v1/session", token=first["token"])
        self.assertEqual(status, 401, payload)

        started = self.clock["now"]
        self.clock["now"] = started + wnacg_sync.TOKEN_TTL_SECONDS
        status, payload = self.call("GET", "/v1/buckets/discover", token=second["token"])
        self.assertEqual(status, 401, payload)

        fresh = self.login()
        self.clock["now"] = started + wnacg_sync.TOKEN_TTL_SECONDS - 1
        status, payload = self.call("GET", "/v1/buckets/lists", token=fresh["token"])
        self.assertEqual(status, 404, payload)
        expires = self.query(
            "SELECT expires_at FROM tokens WHERE token_hash = ?",
            (hashlib.sha256(fresh["token"].encode()).hexdigest(),),
        )[0][0]
        self.clock["now"] = expires / 1000
        status, payload = self.call("GET", "/v1/buckets/discover", token=fresh["token"])
        self.assertEqual(status, 401, payload)

    def test_authenticate_throttles_expiry_writes_until_refresh_interval(self) -> None:
        grant = self.login()
        token = grant["token"]
        digest = hashlib.sha256(token.encode()).hexdigest()
        started = self.clock["now"]
        initial_expires = (started + wnacg_sync.TOKEN_TTL_SECONDS) * 1000

        # Active session uploading all 8 buckets within the refresh window commits once per bucket.
        put_queries: list[str] = []
        self.app.store._conn.set_trace_callback(put_queries.append)
        try:
            for name in BUCKETS:
                status, saved = self.call(
                    "PUT",
                    f"/v1/buckets/{name}",
                    bucket_body(f"payload-{name}".encode()),
                    token=token,
                    if_match=0,
                )
                self.assertEqual(status, 200, saved)
        finally:
            self.app.store._conn.set_trace_callback(None)
        put_commits = [q for q in put_queries if q.strip().upper() == "COMMIT"]
        self.assertEqual(len(put_commits), len(BUCKETS), put_queries)
        self.assertFalse(any("UPDATE tokens" in q for q in put_queries), put_queries)

        # Repeated GETs within the refresh window trigger zero SQLite write commits.
        self.clock["now"] = started + wnacg_sync.TOKEN_REFRESH_INTERVAL_SECONDS - 1
        read_queries: list[str] = []
        self.app.store._conn.set_trace_callback(read_queries.append)
        try:
            for name in ("settings", "discover", "history"):
                status, loaded = self.call("GET", f"/v1/buckets/{name}", token=token)
                self.assertEqual(status, 200, loaded)
            session = self.app.store.authenticate(token, self.app.moment_ms())
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertIsNotNone(session)
        self.assertEqual(session["expires_at"], initial_expires)
        self.assertFalse(
            any(q.lstrip().upper().startswith(("BEGIN", "UPDATE", "COMMIT")) for q in read_queries),
            read_queries,
        )
        stored_expires = self.query(
            "SELECT expires_at FROM tokens WHERE token_hash = ?",
            (digest,),
        )[0][0]
        self.assertEqual(stored_expires, initial_expires)

        # Once the refresh interval elapses, authentication extends expires_at in a single commit.
        self.clock["now"] = started + wnacg_sync.TOKEN_REFRESH_INTERVAL_SECONDS
        expected_renewed = (self.clock["now"] + wnacg_sync.TOKEN_TTL_SECONDS) * 1000
        renew_queries: list[str] = []
        self.app.store._conn.set_trace_callback(renew_queries.append)
        try:
            session = self.app.store.authenticate(token, self.app.moment_ms())
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertIsNotNone(session)
        self.assertEqual(session["expires_at"], expected_renewed)
        renew_commits = [q for q in renew_queries if q.strip().upper() == "COMMIT"]
        self.assertEqual(len(renew_commits), 1, renew_queries)
        self.assertEqual(
            self.query("SELECT expires_at FROM tokens WHERE token_hash = ?", (digest,))[0][0],
            expected_renewed,
        )

        # Immediate follow-up GET after renewal skips writes again.
        followup_queries: list[str] = []
        self.app.store._conn.set_trace_callback(followup_queries.append)
        try:
            status, loaded = self.call("GET", "/v1/buckets/settings", token=token)
            self.assertEqual(status, 200, loaded)
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertFalse(
            any(q.lstrip().upper().startswith(("BEGIN", "UPDATE", "COMMIT")) for q in followup_queries),
            followup_queries,
        )

    def test_delete_session_skips_expiry_refresh_and_commits_once(self) -> None:
        grant = self.login()
        token = grant["token"]
        digest = hashlib.sha256(token.encode()).hexdigest()

        # Advance past the refresh interval so a regular authenticated request would update expires_at.
        self.clock["now"] += wnacg_sync.TOKEN_REFRESH_INTERVAL_SECONDS + 60
        delete_queries: list[str] = []
        self.app.store._conn.set_trace_callback(delete_queries.append)
        try:
            status, payload = self.call("DELETE", "/v1/session", token=token)
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertEqual(status, 204, payload)
        delete_commits = [q for q in delete_queries if q.strip().upper() == "COMMIT"]
        self.assertEqual(len(delete_commits), 1, delete_queries)
        self.assertFalse(any("UPDATE tokens" in q for q in delete_queries), delete_queries)
        self.assertEqual(
            self.query("SELECT COUNT(*) FROM tokens WHERE token_hash = ?", (digest,))[0][0],
            0,
        )

        # Deleting an invalid token triggers zero write commits and returns 401.
        invalid_queries: list[str] = []
        self.app.store._conn.set_trace_callback(invalid_queries.append)
        try:
            status, payload = self.call("DELETE", "/v1/session", token=token)
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertEqual(status, 401, payload)
        self.assertFalse(
            any(q.lstrip().upper().startswith(("BEGIN", "DELETE", "UPDATE", "COMMIT")) for q in invalid_queries),
            invalid_queries,
        )

        # Deleting an expired token cleans it up in one write commit and returns 401.
        expiring = self.login()
        expiring_digest = hashlib.sha256(expiring["token"].encode()).hexdigest()
        self.clock["now"] += wnacg_sync.TOKEN_TTL_SECONDS
        expired_queries: list[str] = []
        self.app.store._conn.set_trace_callback(expired_queries.append)
        try:
            status, payload = self.call("DELETE", "/v1/session", token=expiring["token"])
        finally:
            self.app.store._conn.set_trace_callback(None)
        self.assertEqual(status, 401, payload)
        expired_commits = [q for q in expired_queries if q.strip().upper() == "COMMIT"]
        self.assertEqual(len(expired_commits), 1, expired_queries)
        self.assertEqual(
            self.query("SELECT COUNT(*) FROM tokens WHERE token_hash = ?", (expiring_digest,))[0][0],
            0,
        )

    def test_http_worker_closes_thread_reader_after_request(self) -> None:
        grant = self.login()
        token = grant["token"]
        status, saved = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"wal-reader-cleanup"),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 200, saved)
        for _ in range(4):
            status, loaded = self.call("GET", "/v1/buckets/settings", token=token)
            self.assertEqual(status, 200, loaded)
            self.assertEqual(base64.b64decode(loaded["ciphertext"]), b"wal-reader-cleanup")
        deadline = time.monotonic() + 2.0
        while time.monotonic() < deadline:
            with self.app.store._reader_lock:
                remaining = len(self.app.store._reader_conns)
            if remaining == 0:
                break
            time.sleep(0.01)
        with self.app.store._reader_lock:
            self.assertEqual(len(self.app.store._reader_conns), 0)

    def test_unauthenticated_put_rejected_before_body_read(self) -> None:
        status, payload = self.call(
            "PUT",
            "/v1/buckets/history",
            {"sha256": "0" * 64, "ciphertext": "AA=="},
        )
        self.assertEqual(status, 401, payload)

    def test_ssrf_blocks_loopback_and_private_ips(self) -> None:
        for host in ("127.0.0.1", "10.0.0.1", "169.254.169.254", "::1", "::ffff:127.0.0.1"):
            with self.assertRaises(site_verify.VerifyError) as raised:
                site_verify._reject_private_host(host, 443)
            self.assertEqual(raised.exception.code, "bad_origin")

    def test_logout_only_page_fails_closed(self) -> None:
        self.transport.add(
            users_url(ORIGIN),
            200,
            {},
            "<html><body><a href=\"/users-logout\">退出</a></body></html>",
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 401, payload)
        self.assertEqual(payload["error"], "not_logged_in")
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)
        self.assert_secret_absent(SENTINEL)

        self.transport.add(
            users_url(ORIGIN),
            200,
            {},
            logged_in_html("已登录用户"),
        )
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 401, payload)
        self.assertEqual(payload["error"], "not_logged_in")
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)
        self.assert_secret_absent(SENTINEL)

    def test_logout_only_distinct_cookies_cannot_collide_or_overwrite_buckets(self) -> None:
        logout_only = "<!DOCTYPE html><html><body><a href=\"/users-logout.html\">退出</a></body></html>"
        self.transport.add(users_url(ORIGIN), 200, {}, logout_only)
        cookie_a = "session=user_a_inert"
        cookie_b = "session=user_b_inert"

        status_a, res_a = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": cookie_a},
        )
        status_b, res_b = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": cookie_b},
        )
        self.assertEqual(status_a, 401, res_a)
        self.assertEqual(res_a["error"], "not_logged_in")
        self.assertEqual(status_b, 401, res_b)
        self.assertEqual(res_b["error"], "not_logged_in")
        self.assertNotIn("sync_user_id", res_a)
        self.assertNotIn("sync_user_id", res_b)
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)
        self.assertEqual(self.query("SELECT COUNT(*) FROM tokens")[0][0], 0)
        self.assertEqual(self.query("SELECT COUNT(*) FROM blobs")[0][0], 0)
        self.assert_secret_absent(cookie_a, cookie_b)

    def test_ensure_user_rejects_empty_and_retired_fallback_nicename(self) -> None:
        for bad_name in ("", "   ", "已登录用户", " 已登录用户 "):
            with self.assertRaises(ValueError):
                self.app.store.ensure_user(ORIGIN, bad_name, self.app.moment_ms())
        self.assertEqual(self.query("SELECT COUNT(*) FROM users")[0][0], 0)

    def test_partial_body_times_out_and_does_not_hang_server(self) -> None:
        self.assertIsNotNone(wnacg_sync.Handler.timeout)
        self.assertGreater(wnacg_sync.Handler.timeout, 0)
        self.assertLessEqual(wnacg_sync.Handler.timeout, 5)
        with mock.patch.object(wnacg_sync.Handler, "timeout", 0.2):
            stalled = socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
            try:
                stalled.sendall(
                    b"POST /v1/session HTTP/1.1\r\n"
                    b"Host: localhost\r\n"
                    b"Content-Length: 64\r\n\r\n"
                )
                started = time.monotonic()
                status, payload = self.call("GET", "/healthz", timeout=2.0)
                elapsed = time.monotonic() - started
                self.assertEqual(status, 200, payload)
                self.assertEqual(payload, {"ok": True})
                self.assertLess(elapsed, 1.5)
            finally:
                stalled.close()
        self.assert_secret_absent(SENTINEL)

    def test_http11_closes_connection_after_response(self) -> None:
        client = socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
        try:
            client.sendall(b"GET /healthz HTTP/1.1\r\nHost: localhost\r\n\r\n")
            response = b""
            while True:
                chunk = client.recv(4096)
                if not chunk:
                    break
                response += chunk
            self.assertIn(b"HTTP/1.1 200 OK\r\n", response)
            self.assertIn(b"Connection: close\r\n", response)
            self.assertIn(b'{"ok":true}', response)
            status, payload = self.call("GET", "/healthz", timeout=1.0)
            self.assertEqual(status, 200, payload)
            self.assertEqual(payload, {"ok": True})
        finally:
            client.close()

    def test_audit_log_is_bounded(self) -> None:
        total = wnacg_sync.AUDIT_LOG_MAX_LINES + 250
        for index in range(total):
            self.app.log.event("GET", f"/healthz/{index}", 200)
        self.assertEqual(len(self.app.log.lines), wnacg_sync.AUDIT_LOG_MAX_LINES)
        text = self.app.log.text()
        self.assertNotIn("GET /healthz/0 200", text)
        self.assertIn(f"GET /healthz/{total - 1} 200", text)

    def test_session_endpoint_rate_limited_per_ip(self) -> None:
        self.transport.add(users_url(ORIGIN), 200, {}, logged_in_html())
        for _ in range(wnacg_sync.SESSION_IP_LIMIT):
            status, payload = self.call(
                "POST",
                "/v1/session",
                {"origin": ORIGIN, "cookie": SENTINEL},
            )
            self.assertEqual(status, 200, payload)
        calls_before = len(self.transport.calls)
        with mock.patch("site_verify.verify_login", wraps=site_verify.verify_login) as verify_spy:
            status, payload = self.call(
                "POST",
                "/v1/session",
                {"origin": ORIGIN, "cookie": SENTINEL},
            )
            self.assertEqual(status, 429, payload)
            self.assertEqual(payload, {"error": "rate_limited"})
            verify_spy.assert_not_called()
        self.assertEqual(len(self.transport.calls), calls_before)
        self.assert_secret_absent(SENTINEL)

        self.clock["now"] += wnacg_sync.SESSION_IP_WINDOW
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
        )
        self.assertEqual(status, 200, payload)

    def test_session_rate_limit_isolates_clients_behind_trusted_proxy(self) -> None:
        self.transport.add(users_url(ORIGIN), 200, {}, logged_in_html())
        client_a = {"X-Forwarded-For": "198.51.100.21"}
        client_b = {"X-Forwarded-For": "198.51.100.22"}
        for _ in range(wnacg_sync.SESSION_IP_LIMIT):
            status, payload = self.call(
                "POST",
                "/v1/session",
                {"origin": ORIGIN, "cookie": SENTINEL},
                headers=client_a,
            )
            self.assertEqual(status, 200, payload)
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
            headers=client_a,
        )
        self.assertEqual(status, 429, payload)
        self.assertEqual(payload, {"error": "rate_limited"})
        status, payload = self.call(
            "POST",
            "/v1/session",
            {"origin": ORIGIN, "cookie": SENTINEL},
            headers=client_b,
        )
        self.assertEqual(status, 200, payload)
        self.assert_secret_absent(SENTINEL)

    def test_pair_rate_limit_isolates_clients_behind_trusted_proxy(self) -> None:
        attacker_tokens = [self.login(name="attacker")["token"] for _ in range(4)]
        victim_owner = self.login(origin="https://victim-a.example", name="victim-a")
        victim_device = self.login(origin="https://victim-b.example", name="victim-b")

        status, created = self.call(
            "POST",
            "/v1/pair",
            {"action": "create"},
            token=victim_owner["token"],
        )
        self.assertEqual(status, 200, created)
        code = created["code"]
        blob = b"victim-wrapped-key"
        status, offered = self.call(
            "POST",
            "/v1/pair",
            {
                "action": "offer",
                "code": code,
                "blob": base64.b64encode(blob).decode("ascii"),
            },
            token=victim_owner["token"],
        )
        self.assertEqual(status, 200, offered)

        attacker_headers = {
            "X-Forwarded-For": "198.51.100.10",
            "X-Real-IP": "198.51.100.10",
        }
        guess = 0
        for token in attacker_tokens[:3]:
            for _ in range(wnacg_sync.REDEEM_LIMIT):
                candidate = f"{guess:06d}"
                guess += 1
                if candidate == code:
                    candidate = f"{guess:06d}"
                    guess += 1
                status, payload = self.call(
                    "POST",
                    "/v1/pair",
                    {"action": "redeem", "code": candidate},
                    token=token,
                    headers=attacker_headers,
                )
                self.assertEqual(status, 404, payload)

        status, blocked = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "999999"},
            token=attacker_tokens[3],
            headers=attacker_headers,
        )
        self.assertEqual(status, 429, blocked)
        self.assertEqual(blocked["error"], "rate_limited")

        victim_headers = {
            "X-Forwarded-For": "203.0.113.20",
            "X-Real-IP": "203.0.113.20",
        }
        status, redeemed = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": code},
            token=victim_device["token"],
            headers=victim_headers,
        )
        self.assertEqual(status, 200, redeemed)
        self.assertTrue(redeemed["ok"])
        self.assertEqual(base64.b64decode(redeemed["blob"]), blob)
        self.assertEqual(redeemed["sync_user_id"], victim_owner["sync_user_id"])

    def test_pair_rate_limit_ignores_spoofed_headers_from_untrusted_peer(self) -> None:
        self.app.trusted_proxies = ()
        tokens = [self.login()["token"] for _ in range(4)]
        attempt = 0
        for token in tokens[:3]:
            for _ in range(wnacg_sync.REDEEM_LIMIT):
                spoofed = f"198.51.100.{attempt + 1}"
                attempt += 1
                status, payload = self.call(
                    "POST",
                    "/v1/pair",
                    {"action": "redeem", "code": f"{attempt:06d}"},
                    token=token,
                    headers={"X-Forwarded-For": spoofed, "X-Real-IP": spoofed},
                )
                self.assertEqual(status, 404, payload)

        status, blocked = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "999999"},
            token=tokens[3],
            headers={"X-Forwarded-For": "203.0.113.99", "X-Real-IP": "203.0.113.99"},
        )
        self.assertEqual(status, 429, blocked)
        self.assertEqual(blocked["error"], "rate_limited")

    def test_pair_rate_limit_walks_xff_right_to_left_and_normalizes_ipv6(self) -> None:
        self.app.trusted_proxies = wnacg_sync.parse_trusted_proxies("127.0.0.1,10.0.0.0/8")
        tokens = [self.login()["token"] for _ in range(4)]
        attempt = 0
        for token in tokens[:3]:
            for _ in range(wnacg_sync.REDEEM_LIMIT):
                attempt += 1
                xff = f"1.2.3.{attempt}, 198.51.100.10, 10.0.0.5"
                status, payload = self.call(
                    "POST",
                    "/v1/pair",
                    {"action": "redeem", "code": f"{attempt:06d}"},
                    token=token,
                    headers={"X-Forwarded-For": xff},
                )
                self.assertEqual(status, 404, payload)

        status, blocked = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "999999"},
            token=tokens[3],
            headers={"X-Forwarded-For": "9.9.9.9, 198.51.100.10"},
        )
        self.assertEqual(status, 429, blocked)
        self.assertEqual(blocked["error"], "rate_limited")

        ipv6_tokens = [self.login()["token"] for _ in range(4)]
        forms = ("2001:0db8:0000:0000::0001", "2001:db8::1")
        for idx, token in enumerate(ipv6_tokens[:3]):
            for j in range(wnacg_sync.REDEEM_LIMIT):
                status, payload = self.call(
                    "POST",
                    "/v1/pair",
                    {"action": "redeem", "code": f"{idx * 100 + j:06d}"},
                    token=token,
                    headers={"X-Forwarded-For": forms[(idx + j) % 2]},
                )
                self.assertEqual(status, 404, payload)

        status, blocked_v6 = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "888888"},
            token=ipv6_tokens[3],
            headers={"X-Forwarded-For": "2001:0db8::1"},
        )
        self.assertEqual(status, 429, blocked_v6)
        self.assertEqual(blocked_v6["error"], "rate_limited")

    def test_pair_rate_limit_malformed_forwarded_headers_fall_back_to_peer_ip(self) -> None:
        tokens = [self.login()["token"] for _ in range(5)]
        attempt = 0
        for token in tokens[:3]:
            for _ in range(wnacg_sync.REDEEM_LIMIT):
                attempt += 1
                status, payload = self.call(
                    "POST",
                    "/v1/pair",
                    {"action": "redeem", "code": f"{attempt:06d}"},
                    token=token,
                    headers={"X-Forwarded-For": "not-an-ip"},
                )
                self.assertEqual(status, 404, payload)

        status, blocked = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "999999"},
            token=tokens[3],
            headers={"X-Real-IP": "also-not-an-ip"},
        )
        self.assertEqual(status, 429, blocked)
        self.assertEqual(blocked["error"], "rate_limited")

        status, fallback_real_ip = self.call(
            "POST",
            "/v1/pair",
            {"action": "redeem", "code": "777777"},
            token=tokens[4],
            headers={"X-Forwarded-For": "garbage", "X-Real-IP": "203.0.113.20"},
        )
        self.assertEqual(status, 404, fallback_real_ip)

    def test_healthz_responsive_during_slow_session_login(self) -> None:
        self.transport.add(users_url(ORIGIN), 200, {}, logged_in_html())
        entered = threading.Event()
        original_exchange = self.transport.exchange

        def slow_exchange(url, cookie, timeout):
            entered.set()
            time.sleep(0.3)
            return original_exchange(url, cookie, timeout)

        session_result: dict = {}

        def run_session() -> None:
            session_result["status"], session_result["payload"] = self.call(
                "POST",
                "/v1/session",
                {"origin": ORIGIN, "cookie": SENTINEL},
                timeout=5.0,
            )

        with mock.patch.object(self.transport, "exchange", side_effect=slow_exchange):
            worker = threading.Thread(target=run_session, daemon=True)
            worker.start()
            self.assertTrue(entered.wait(2.0), "POST /v1/session did not start")
            started = time.perf_counter()
            status, payload = self.call("GET", "/healthz", timeout=1.0)
            elapsed = time.perf_counter() - started
            worker.join(5.0)

        self.assertEqual(status, 200, payload)
        self.assertEqual(payload, {"ok": True})
        self.assertLess(elapsed, 0.05)
        self.assertEqual(session_result.get("status"), 200, session_result)
        self.assertEqual(session_result["payload"]["nicename"], "alice")
        self.assert_secret_absent(SENTINEL)

    def test_idle_keepalive_connection_does_not_block_healthz(self) -> None:
        idle = socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
        try:
            idle.sendall(b"GET /healthz HTTP/1.1\r\nConnection: keep-alive\r\n")
            time.sleep(0.05)
            started = time.perf_counter()
            status, payload = self.call("GET", "/healthz", timeout=0.5)
            elapsed = time.perf_counter() - started
            self.assertEqual(status, 200, payload)
            self.assertEqual(payload, {"ok": True})
            self.assertLess(elapsed, 0.2)
        finally:
            idle.close()

    def test_idle_connection_closes_after_socket_timeout(self) -> None:
        with mock.patch.object(wnacg_sync.Handler, "timeout", 0.2):
            idle = socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
            try:
                idle.settimeout(1.5)
                started = time.perf_counter()
                data = idle.recv(16)
                elapsed = time.perf_counter() - started
                self.assertEqual(data, b"")
                self.assertGreaterEqual(elapsed, 0.15)
                self.assertLess(elapsed, 1.2)
            finally:
                idle.close()
        status, payload = self.call("GET", "/healthz", timeout=1.0)
        self.assertEqual(status, 200, payload)
        self.assertEqual(payload, {"ok": True})

    def test_concurrent_history_uploads_are_serialized_by_upload_gate(self) -> None:
        u1 = self.login(origin="https://u1.example", name="user1")
        u2 = self.login(origin="https://u2.example", name="user2")
        tracker_lock = threading.Lock()
        active_reads = 0
        max_active_reads = 0
        first_entered = threading.Event()
        original_read_limited = wnacg_sync.Handler._read_limited

        def tracked_read_limited(handler_self, limit):
            nonlocal active_reads, max_active_reads
            is_history = handler_self.path == "/v1/buckets/history"
            if is_history:
                with tracker_lock:
                    active_reads += 1
                    max_active_reads = max(max_active_reads, active_reads)
                first_entered.set()
                time.sleep(0.15)
            try:
                return original_read_limited(handler_self, limit)
            finally:
                if is_history:
                    with tracker_lock:
                        active_reads -= 1

        results: dict[str, tuple[int, dict]] = {}

        def do_put(label: str, token: str, payload_bytes: bytes) -> None:
            results[label] = self.call(
                "PUT",
                "/v1/buckets/history",
                bucket_body(payload_bytes),
                token=token,
                if_match=0,
                timeout=10.0,
            )

        with mock.patch.object(wnacg_sync.Handler, "_read_limited", tracked_read_limited):
            t1 = threading.Thread(target=do_put, args=("u1", u1["token"], b"hist-1" * 1024), daemon=True)
            t2 = threading.Thread(target=do_put, args=("u2", u2["token"], b"hist-2" * 1024), daemon=True)
            t1.start()
            t2.start()
            self.assertTrue(first_entered.wait(2.0), "first history upload did not reach _read_limited")
            hz_status, hz_payload = self.call("GET", "/healthz", timeout=1.0)
            t1.join(10.0)
            t2.join(10.0)

        self.assertEqual(hz_status, 200, hz_payload)
        self.assertEqual(hz_payload, {"ok": True})
        self.assertEqual(max_active_reads, 1)
        self.assertEqual(results["u1"][0], 200, results["u1"])
        self.assertEqual(results["u2"][0], 200, results["u2"])

    def test_worker_pool_bounds_concurrent_connections_and_shuts_down_cleanly(self) -> None:
        entered_count = 0
        entered_lock = threading.Lock()
        both_entered = threading.Event()
        release = threading.Event()

        class BlockingTransport:
            def exchange(self, url, cookie, timeout):
                nonlocal entered_count
                with entered_lock:
                    entered_count += 1
                    if entered_count == 2:
                        both_entered.set()
                release.wait(5.0)
                return site_verify.Exchange(200, {}, logged_in_html("bounded").encode("utf-8"))

        with tempfile.TemporaryDirectory() as tmp:
            app = wnacg_sync.App(tmp, transport=BlockingTransport())
            server = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), app, max_workers=2)
            port = server.server_address[1]
            serve_thread = threading.Thread(target=server.serve_forever, daemon=True)
            serve_thread.start()
            try:
                def post_session(out: list) -> None:
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}/v1/session",
                        data=json.dumps({"origin": ORIGIN, "cookie": SENTINEL}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5.0) as resp:
                        out.append(resp.status)

                def get_healthz(out: list) -> None:
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=5.0) as resp:
                        out.append(resp.status)

                s1: list[int] = []
                s2: list[int] = []
                hz: list[int] = []
                t1 = threading.Thread(target=post_session, args=(s1,), daemon=True)
                t2 = threading.Thread(target=post_session, args=(s2,), daemon=True)
                t1.start()
                t2.start()
                self.assertTrue(both_entered.wait(2.0), "worker slots did not fill")
                self.assertFalse(server._worker_slots.acquire(blocking=False))

                t3 = threading.Thread(target=get_healthz, args=(hz,), daemon=True)
                t3.start()
                time.sleep(0.05)
                self.assertEqual(hz, [])

                release.set()
                t1.join(5.0)
                t2.join(5.0)
                t3.join(5.0)
                self.assertEqual(s1, [200])
                self.assertEqual(s2, [200])
                self.assertEqual(hz, [200])
            finally:
                release.set()
                server.shutdown()
                server.server_close()
                serve_thread.join(5.0)
                app.close()

    def test_allowed_origins_rejects_untrusted_before_upstream_and_supports_suffixes(self) -> None:
        self.app.allowed_origins = site_verify.parse_allowed_origins(
            "wnacg.com, *.wnacg.com, .mirror.example"
        )
        for bad in (
            "https://untrusted-probe.example",
            "https://evilwnacg.com",
            "https://notmirror.example",
        ):
            status, payload = self.call(
                "POST",
                "/v1/session",
                {"origin": bad, "cookie": SENTINEL},
            )
            self.assertEqual(status, 403, (bad, payload))
            self.assertEqual(payload, {"error": "origin_not_allowed"})
        self.assertEqual(self.transport.calls, [])

        for ok in (
            "https://wnacg.com",
            "https://www.wnacg.com",
            "https://mirror.example",
            "https://sub.mirror.example",
        ):
            grant = self.login(origin=ok, name="alice")
            self.assertEqual(grant["nicename"], "alice")

    def test_storage_quota_enforced_with_net_delta_and_max_page_count(self) -> None:
        with self.app.store._lock:
            page_cap = self.app.store._conn.execute("PRAGMA max_page_count").fetchone()[0]
        self.assertLess(page_cap, 1_000_000)

        with tempfile.TemporaryDirectory() as tmp:
            transport = ScriptedTransport()
            transport.add(users_url(ORIGIN), 200, {}, logged_in_html("quota-user"))
            app = wnacg_sync.App(tmp, transport=transport, max_db_bytes=2048)
            server = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), app)
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                def call_local(method, path, body=None, token=None, if_match=None):
                    data = None if body is None else json.dumps(body).encode("utf-8")
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}{path}",
                        data=data,
                        method=method,
                    )
                    if data is not None:
                        req.add_header("Content-Type", "application/json")
                    if token is not None:
                        req.add_header("Authorization", f"Bearer {token}")
                    if if_match is not None:
                        req.add_header("If-Match", str(if_match))
                    try:
                        with urllib.request.urlopen(req, timeout=5.0) as resp:
                            return resp.status, json.loads(resp.read().decode("utf-8"))
                    except urllib.error.HTTPError as err:
                        return err.code, json.loads(err.read().decode("utf-8"))

                status, session = call_local(
                    "POST",
                    "/v1/session",
                    {"origin": ORIGIN, "cookie": SENTINEL},
                )
                self.assertEqual(status, 200, session)
                token = session["token"]

                status, payload = call_local(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(b"a" * 1500),
                    token=token,
                    if_match=0,
                )
                self.assertEqual(status, 200, payload)

                # Exceeds global 2048-byte quota (1500 + 1000 = 2500).
                status, payload = call_local(
                    "PUT",
                    "/v1/buckets/themes",
                    bucket_body(b"b" * 1000),
                    token=token,
                    if_match=0,
                )
                self.assertEqual(status, 507, payload)
                self.assertEqual(payload, {"error": "storage_quota_exceeded"})

                # Updating existing bucket within net delta (1800 <= 2048) succeeds.
                status, payload = call_local(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(b"c" * 1800),
                    token=token,
                    if_match=1,
                )
                self.assertEqual(status, 200, payload)

                # Growing existing bucket past quota (2100 > 2048) fails with 507.
                status, payload = call_local(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(b"d" * 2100),
                    token=token,
                    if_match=2,
                )
                self.assertEqual(status, 507, payload)

                # Shrinking existing bucket always succeeds.
                status, payload = call_local(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(b"e" * 500),
                    token=token,
                    if_match=2,
                )
                self.assertEqual(status, 200, payload)
            finally:
                server.shutdown()
                server.server_close()
                thread.join(5.0)
                app.close()

            reopened = wnacg_sync.Store(tmp, max_db_bytes=2048)
            try:
                self.assertEqual(reopened._total_blob_bytes, 500)
            finally:
                reopened.close()

    def test_max_users_cap_rejects_new_users_but_allows_existing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            transport = ScriptedTransport()
            transport.add(users_url("https://u1.example"), 200, {}, logged_in_html("u1"))
            transport.add(users_url("https://u2.example"), 200, {}, logged_in_html("u2"))
            transport.add(users_url("https://u3.example"), 200, {}, logged_in_html("u3"))
            app = wnacg_sync.App(tmp, transport=transport, max_users=2)
            server = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), app)
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                def post_session(origin: str):
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}/v1/session",
                        data=json.dumps({"origin": origin, "cookie": SENTINEL}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    try:
                        with urllib.request.urlopen(req, timeout=5.0) as resp:
                            return resp.status, json.loads(resp.read().decode("utf-8"))
                    except urllib.error.HTTPError as err:
                        return err.code, json.loads(err.read().decode("utf-8"))

                self.assertEqual(post_session("https://u1.example")[0], 200)
                self.assertEqual(post_session("https://u2.example")[0], 200)
                status, payload = post_session("https://u3.example")
                self.assertEqual(status, 503, payload)
                self.assertEqual(payload, {"error": "user_limit_reached"})
                # Existing user can still log in.
                self.assertEqual(post_session("https://u1.example")[0], 200)
            finally:
                server.shutdown()
                server.server_close()
                thread.join(5.0)
                app.close()

    def test_put_upload_rate_limited_per_user_and_per_ip(self) -> None:
        u1 = self.login(origin="https://up1.example", name="up1")
        u2 = self.login(origin="https://up2.example", name="up2")
        u3 = self.login(origin="https://up3.example", name="up3")

        with (
            mock.patch.object(wnacg_sync, "UPLOAD_USER_LIMIT", 3),
            mock.patch.object(wnacg_sync, "UPLOAD_IP_LIMIT", 5),
        ):
            for rev in range(3):
                status, payload = self.call(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(f"v{rev}".encode()),
                    token=u1["token"],
                    if_match=rev,
                    headers={"X-Forwarded-For": "198.51.100.50"},
                )
                self.assertEqual(status, 200, payload)

            # 4th upload by same user hits per-user limit.
            status, payload = self.call(
                "PUT",
                "/v1/buckets/settings",
                bucket_body(b"v3"),
                token=u1["token"],
                if_match=3,
                headers={"X-Forwarded-For": "198.51.100.50"},
            )
            self.assertEqual(status, 429, payload)
            self.assertEqual(payload, {"error": "rate_limited"})

            # 2 more uploads from u2 on the same IP reach the per-IP limit (5).
            for rev in range(2):
                status, payload = self.call(
                    "PUT",
                    "/v1/buckets/settings",
                    bucket_body(f"u2-{rev}".encode()),
                    token=u2["token"],
                    if_match=rev,
                    headers={"X-Forwarded-For": "198.51.100.50"},
                )
                self.assertEqual(status, 200, payload)

            # u3 from the same IP is blocked by per-IP limit.
            status, payload = self.call(
                "PUT",
                "/v1/buckets/settings",
                bucket_body(b"u3-0"),
                token=u3["token"],
                if_match=0,
                headers={"X-Forwarded-For": "198.51.100.50"},
            )
            self.assertEqual(status, 429, payload)
            self.assertEqual(payload, {"error": "rate_limited"})

            # u3 from a different IP succeeds.
            status, payload = self.call(
                "PUT",
                "/v1/buckets/settings",
                bucket_body(b"u3-other-ip"),
                token=u3["token"],
                if_match=0,
                headers={"X-Forwarded-For": "203.0.113.51"},
            )
            self.assertEqual(status, 200, payload)

            # Advancing window restores u1.
            self.clock["now"] += wnacg_sync.UPLOAD_WINDOW
            status, payload = self.call(
                "PUT",
                "/v1/buckets/settings",
                bucket_body(b"after-window"),
                token=u1["token"],
                if_match=3,
                headers={"X-Forwarded-For": "198.51.100.50"},
            )
            self.assertEqual(status, 200, payload)

    def test_slow_trickle_session_sockets_time_out_without_blocking_healthz(self) -> None:
        header = (
            b"POST /v1/session HTTP/1.1\r\n"
            b"Host: 127.0.0.1\r\n"
            b"Content-Length: 64\r\n\r\n"
        )
        with mock.patch.object(wnacg_sync.Handler, "timeout", 0.35):
            sockets = [
                socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
                for _ in range(wnacg_sync.MAX_CONCURRENT_CONNECTIONS)
            ]
            try:
                for sock in sockets:
                    sock.sendall(header)
                for _ in range(5):
                    time.sleep(0.1)
                    for sock in sockets:
                        try:
                            sock.sendall(b" ")
                        except OSError:
                            pass
                started = time.monotonic()
                status, payload = self.call("GET", "/healthz", timeout=2.0)
                elapsed = time.monotonic() - started
                self.assertEqual(status, 200, payload)
                self.assertEqual(payload, {"ok": True})
                self.assertLess(elapsed, 1.5)
            finally:
                for sock in sockets:
                    sock.close()

    def test_worker_exhaustion_fails_fast_with_503_instead_of_stalling_accept_loop(self) -> None:
        entered = threading.Event()
        release = threading.Event()

        class BlockingTransport:
            def exchange(self, url, cookie, timeout):
                entered.set()
                release.wait(5.0)
                return site_verify.Exchange(200, {}, logged_in_html("one").encode("utf-8"))

        with tempfile.TemporaryDirectory() as tmp:
            app = wnacg_sync.App(tmp, transport=BlockingTransport())
            server = wnacg_sync.SyncHTTPServer(
                ("127.0.0.1", 0),
                app,
                max_workers=1,
                worker_acquire_timeout=0.15,
            )
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                first_result: list[int] = []

                def run_first() -> None:
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}/v1/session",
                        data=json.dumps({"origin": ORIGIN, "cookie": SENTINEL}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5.0) as resp:
                        first_result.append(resp.status)

                worker = threading.Thread(target=run_first, daemon=True)
                worker.start()
                self.assertTrue(entered.wait(2.0))

                started = time.monotonic()
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=2.0)
                    self.fail("expected HTTP 503 when worker pool is saturated")
                except urllib.error.HTTPError as err:
                    elapsed = time.monotonic() - started
                    body = json.loads(err.read().decode("utf-8"))
                    self.assertEqual(err.code, 503)
                    self.assertEqual(body, {"error": "overloaded"})
                    self.assertLess(elapsed, 1.0)
                finally:
                    release.set()
                    worker.join(5.0)
                self.assertEqual(first_result, [200])
            finally:
                release.set()
                server.shutdown()
                server.server_close()
                thread.join(5.0)
                app.close()

    def test_slow_history_upload_does_not_starve_other_upload_indefinitely(self) -> None:
        u1 = self.login(origin="https://slow1.example", name="slow1")
        u2 = self.login(origin="https://slow2.example", name="slow2")
        with (
            mock.patch.object(wnacg_sync.Handler, "upload_timeout", 0.45),
            mock.patch.object(self.httpd, "upload_gate_timeout", 0.15),
        ):
            slow = socket.create_connection(("127.0.0.1", self.port), timeout=2.0)
            try:
                slow.sendall(
                    (
                        "PUT /v1/buckets/history HTTP/1.1\r\n"
                        "Host: 127.0.0.1\r\n"
                        f"Authorization: Bearer {u1['token']}\r\n"
                        "If-Match: 0\r\n"
                        "Content-Type: application/json\r\n"
                        "Content-Length: 256\r\n\r\n{"
                    ).encode("ascii")
                )
                time.sleep(0.05)

                # Second upload fails fast with 503 instead of hanging indefinitely.
                started = time.monotonic()
                status, payload = self.call(
                    "PUT",
                    "/v1/buckets/history",
                    bucket_body(b"from-u2"),
                    token=u2["token"],
                    if_match=0,
                    timeout=2.0,
                )
                elapsed = time.monotonic() - started
                self.assertEqual(status, 503, payload)
                self.assertEqual(payload, {"error": "upload_busy"})
                self.assertLess(elapsed, 0.8)

                # Keep trickling slow client until upload_timeout expires.
                import select

                response = b""
                for _ in range(6):
                    readable, _, _ = select.select([slow], [], [], 0.09)
                    if readable:
                        break
                    try:
                        slow.sendall(b" ")
                    except OSError:
                        break
                slow.settimeout(1.0)
                try:
                    while True:
                        chunk = slow.recv(4096)
                        if not chunk:
                            break
                        response += chunk
                except OSError:
                    pass
                self.assertIn(b"408", response)
            finally:
                slow.close()

            # Once the slow upload times out and releases the gate, u2 succeeds.
            status, payload = self.call(
                "PUT",
                "/v1/buckets/history",
                bucket_body(b"from-u2-after-timeout"),
                token=u2["token"],
                if_match=0,
                timeout=2.0,
            )
            self.assertEqual(status, 200, payload)

    def test_write_bucket_json_matches_bucket_json_byte_for_byte(self) -> None:
        self.assertEqual(wnacg_sync.BUCKET_STREAM_CHUNK_BYTES % 3, 0)

        class _FakeConn:
            def __init__(self) -> None:
                self.timeouts: list[float] = []

            def settimeout(self, value: float) -> None:
                self.timeouts.append(value)

        cases = [
            ("empty", b""),
            ("len_mod_1", b"a"),
            ("len_mod_2", b"ab"),
            ("len_mod_0", b"abc"),
            ("chunk_plus_1", bytes(range(256)) * 192 + b"x"),
            ("chunk_plus_2", b"m" * (wnacg_sync.BUCKET_STREAM_CHUNK_BYTES + 2)),
            ("bucket_limit", b"b" * wnacg_sync.BUCKET_LIMIT),
            ("history_limit", b"h" * wnacg_sync.HISTORY_LIMIT),
        ]
        for label, ciphertext in cases:
            row = {
                "rev": 7,
                "ciphertext": ciphertext,
                "sha256": hashlib.sha256(ciphertext).hexdigest(),
                "updated_at": 1_700_000_000_123,
            }
            expected = json.dumps(
                wnacg_sync._bucket_json(row),
                ensure_ascii=False,
                separators=(",", ":"),
            ).encode("utf-8")

            handler = wnacg_sync.Handler.__new__(wnacg_sync.Handler)
            handler._sent = False
            handler.close_connection = False
            handler.request_version = "HTTP/1.1"
            handler.requestline = "GET /v1/buckets/history HTTP/1.1"
            handler.command = "GET"
            handler.path = "/v1/buckets/history"
            handler.server = self.httpd
            handler.connection = _FakeConn()
            handler.wfile = io.BytesIO()
            handler._headers_buffer = []  # type: ignore[attr-defined]

            handler._write_bucket_json(200, row)

            raw_http = handler.wfile.getvalue()
            head, body = raw_http.split(b"\r\n\r\n", 1)
            self.assertEqual(body, expected, label)
            header_lines = head.decode("iso-8859-1").split("\r\n")
            self.assertTrue(header_lines[0].startswith("HTTP/1.1 200"), label)
            parsed_headers = {}
            for line in header_lines[1:]:
                key, value = line.split(": ", 1)
                parsed_headers[key.lower()] = value
            self.assertEqual(parsed_headers["content-length"], str(len(expected)), label)
            self.assertEqual(parsed_headers["content-type"], "application/json; charset=utf-8", label)
            self.assertEqual(parsed_headers["connection"], "close", label)
            self.assertEqual(parsed_headers["cache-control"], "no-store", label)
            self.assertEqual(parsed_headers["x-content-type-options"], "nosniff", label)
            self.assertTrue(handler.connection.timeouts, label)

        # End-to-end HTTP GET and 409 Conflict wire equivalence on a multi-chunk blob.
        grant = self.login(origin="https://stream.example", name="stream")
        token = grant["token"]
        payload_bytes = bytes((index * 31) % 256 for index in range(wnacg_sync.BUCKET_STREAM_CHUNK_BYTES * 2 + 1))
        status, saved = self.call(
            "PUT",
            "/v1/buckets/history",
            bucket_body(payload_bytes),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 200, saved)
        expected_row = {
            "rev": saved["rev"],
            "ciphertext": payload_bytes,
            "sha256": saved["sha256"],
            "updated_at": saved["updated_at"],
        }
        expected_wire = json.dumps(
            wnacg_sync._bucket_json(expected_row),
            ensure_ascii=False,
            separators=(",", ":"),
        ).encode("utf-8")

        get_req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/v1/buckets/history",
            headers={"Accept": "application/json", "Authorization": f"Bearer {token}"},
            method="GET",
        )
        with urllib.request.urlopen(get_req, timeout=10) as resp:
            self.assertEqual(resp.status, 200)
            self.assertEqual(resp.headers.get("Content-Length"), str(len(expected_wire)))
            self.assertEqual(resp.headers.get("Content-Type"), "application/json; charset=utf-8")
            self.assertEqual(resp.headers.get("Connection"), "close")
            self.assertEqual(resp.headers.get("Cache-Control"), "no-store")
            self.assertEqual(resp.headers.get("X-Content-Type-Options"), "nosniff")
            self.assertEqual(resp.read(), expected_wire)

        put_req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/v1/buckets/history",
            data=json.dumps(bucket_body(b"stale")).encode("utf-8"),
            headers={
                "Accept": "application/json",
                "Content-Type": "application/json",
                "Authorization": f"Bearer {token}",
                "If-Match": "0",
            },
            method="PUT",
        )
        with self.assertRaises(urllib.error.HTTPError) as conflict_err:
            urllib.request.urlopen(put_req, timeout=10)
        try:
            self.assertEqual(conflict_err.exception.code, 409)
            self.assertEqual(conflict_err.exception.headers.get("Content-Length"), str(len(expected_wire)))
            self.assertEqual(conflict_err.exception.headers.get("Content-Type"), "application/json; charset=utf-8")
            self.assertEqual(conflict_err.exception.headers.get("Connection"), "close")
            self.assertEqual(conflict_err.exception.read(), expected_wire)
        finally:
            conflict_err.exception.close()

    def test_download_gates_limit_concurrency_and_isolate_history_from_buckets(self) -> None:
        self.assertEqual(wnacg_sync.HISTORY_DOWNLOAD_CONCURRENCY, 2)
        self.assertEqual(wnacg_sync.BUCKET_DOWNLOAD_CONCURRENCY, 4)
        self.assertEqual(wnacg_sync.DOWNLOAD_GATE_TIMEOUT_SECONDS, 5.0)
        self.assertEqual(wnacg_sync.DOWNLOAD_BODY_DEADLINE_SECONDS, 45.0)

        grant = self.login(origin="https://gate.example", name="gate")
        token = grant["token"]
        status, saved_hist = self.call(
            "PUT",
            "/v1/buckets/history",
            bucket_body(b"history-data"),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 200, saved_hist)
        status, saved_settings = self.call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"settings-data"),
            token=token,
            if_match=0,
        )
        self.assertEqual(status, 200, saved_settings)

        with mock.patch.object(self.httpd, "download_gate_timeout", 0.15):
            # Saturate history_download_gate (2 slots).
            for _ in range(wnacg_sync.HISTORY_DOWNLOAD_CONCURRENCY):
                self.assertTrue(self.httpd.history_download_gate.acquire(blocking=False))
            try:
                self.assertFalse(self.httpd.history_download_gate.acquire(blocking=False))
                started = time.monotonic()
                req = urllib.request.Request(
                    f"http://127.0.0.1:{self.port}/v1/buckets/history",
                    headers={"Authorization": f"Bearer {token}"},
                    method="GET",
                )
                with self.assertRaises(urllib.error.HTTPError) as err:
                    urllib.request.urlopen(req, timeout=2.0)
                elapsed = time.monotonic() - started
                try:
                    self.assertEqual(err.exception.code, 503)
                    self.assertEqual(err.exception.headers.get("Connection"), "close")
                    self.assertEqual(
                        json.loads(err.exception.read().decode("utf-8")),
                        {"error": "download_busy"},
                    )
                finally:
                    err.exception.close()
                self.assertLess(elapsed, 0.8)

                # Non-history buckets remain unaffected while history gate is saturated.
                status, payload = self.call("GET", "/v1/buckets/settings", token=token, timeout=2.0)
                self.assertEqual(status, 200, payload)
                self.assertEqual(base64.b64decode(payload["ciphertext"]), b"settings-data")

                # 409 Conflict on PUT uses the upload gate only (no nested download gate deadlock).
                status, conflict = self.call(
                    "PUT",
                    "/v1/buckets/history",
                    bucket_body(b"stale-put"),
                    token=token,
                    if_match=0,
                    timeout=2.0,
                )
                self.assertEqual(status, 409, conflict)
                self.assertEqual(base64.b64decode(conflict["ciphertext"]), b"history-data")
            finally:
                for _ in range(wnacg_sync.HISTORY_DOWNLOAD_CONCURRENCY):
                    self.httpd.history_download_gate.release()

            # After release, history GET succeeds again.
            status, payload = self.call("GET", "/v1/buckets/history", token=token, timeout=2.0)
            self.assertEqual(status, 200, payload)
            self.assertEqual(base64.b64decode(payload["ciphertext"]), b"history-data")

            # Saturate bucket_download_gate (4 slots).
            for _ in range(wnacg_sync.BUCKET_DOWNLOAD_CONCURRENCY):
                self.assertTrue(self.httpd.bucket_download_gate.acquire(blocking=False))
            try:
                self.assertFalse(self.httpd.bucket_download_gate.acquire(blocking=False))
                started = time.monotonic()
                status, payload = self.call("GET", "/v1/buckets/settings", token=token, timeout=2.0)
                elapsed = time.monotonic() - started
                self.assertEqual(status, 503, payload)
                self.assertEqual(payload, {"error": "download_busy"})
                self.assertLess(elapsed, 0.8)

                # History download remains unaffected while bucket gate is saturated.
                status, payload = self.call("GET", "/v1/buckets/history", token=token, timeout=2.0)
                self.assertEqual(status, 200, payload)
                self.assertEqual(base64.b64decode(payload["ciphertext"]), b"history-data")
            finally:
                for _ in range(wnacg_sync.BUCKET_DOWNLOAD_CONCURRENCY):
                    self.httpd.bucket_download_gate.release()

            status, payload = self.call("GET", "/v1/buckets/settings", token=token, timeout=2.0)
            self.assertEqual(status, 200, payload)

    def test_download_gate_releases_slot_on_disconnect_and_write_deadline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            transport = ScriptedTransport()
            transport.add(users_url(ORIGIN), 200, {}, logged_in_html("dl"))
            app = wnacg_sync.App(tmp, transport=transport)
            server = wnacg_sync.SyncHTTPServer(
                ("127.0.0.1", 0),
                app,
                history_download_concurrency=1,
                download_gate_timeout=0.15,
            )
            port = server.server_address[1]
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                def call_local(method: str, path: str, body=None, token=None, if_match=None, timeout=5.0):
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}{path}",
                        data=None if body is None else json.dumps(body).encode("utf-8"),
                        method=method,
                    )
                    if body is not None:
                        req.add_header("Content-Type", "application/json")
                    if token is not None:
                        req.add_header("Authorization", f"Bearer {token}")
                    if if_match is not None:
                        req.add_header("If-Match", str(if_match))
                    try:
                        with urllib.request.urlopen(req, timeout=timeout) as resp:
                            return resp.status, json.loads(resp.read().decode("utf-8"))
                    except urllib.error.HTTPError as err:
                        try:
                            return err.code, json.loads(err.read().decode("utf-8"))
                        finally:
                            err.close()

                status, session = call_local("POST", "/v1/session", {"origin": ORIGIN, "cookie": SENTINEL})
                self.assertEqual(status, 200, session)
                token = session["token"]

                # Multi-chunk blob (> 3 chunks) so streaming pauses deterministically mid-stream.
                blob = b"d" * (wnacg_sync.BUCKET_STREAM_CHUNK_BYTES * 4 + 17)
                status, saved = call_local("PUT", "/v1/buckets/history", bucket_body(blob), token=token, if_match=0)
                self.assertEqual(status, 200, saved)

                # 1. Mid-stream client disconnect releases the history download gate.
                entered_chunk = threading.Event()
                resume_chunk = threading.Event()
                real_b64encode = wnacg_sync.base64.b64encode
                chunk_calls = {"count": 0}

                def pausing_b64encode(data):
                    chunk_calls["count"] += 1
                    if chunk_calls["count"] == 2:
                        entered_chunk.set()
                        resume_chunk.wait(5.0)
                    return real_b64encode(data)

                raw_sock = socket.create_connection(("127.0.0.1", port), timeout=2.0)
                try:
                    with mock.patch.object(wnacg_sync.base64, "b64encode", side_effect=pausing_b64encode):
                        raw_sock.sendall(
                            (
                                "GET /v1/buckets/history HTTP/1.1\r\n"
                                "Host: 127.0.0.1\r\n"
                                f"Authorization: Bearer {token}\r\n\r\n"
                            ).encode("ascii")
                        )
                        self.assertTrue(entered_chunk.wait(2.0))
                        # While first download is mid-stream, second hits 503 download_busy.
                        busy_status, busy_body = call_local("GET", "/v1/buckets/history", token=token, timeout=2.0)
                        self.assertEqual(busy_status, 503, busy_body)
                        self.assertEqual(busy_body, {"error": "download_busy"})

                        # Disconnect the first client mid-stream and resume server writes.
                        raw_sock.close()
                        resume_chunk.set()

                        # Wait briefly for the disconnected handler to unwind and release the gate.
                        deadline = time.monotonic() + 2.0
                        while True:
                            ok_status, ok_body = call_local("GET", "/v1/buckets/history", token=token, timeout=2.0)
                            if ok_status == 200:
                                break
                            if time.monotonic() > deadline:
                                self.fail(f"download gate did not release after disconnect: {ok_status} {ok_body}")
                            time.sleep(0.05)
                        self.assertEqual(base64.b64decode(ok_body["ciphertext"]), blob)
                finally:
                    resume_chunk.set()
                    raw_sock.close()

                # 2. Download write deadline aborts stalled stream and releases the gate.
                stalled_calls = {"count": 0}

                def stalling_b64encode(data):
                    stalled_calls["count"] += 1
                    if stalled_calls["count"] == 2:
                        time.sleep(0.28)
                    return real_b64encode(data)

                with (
                    mock.patch.object(wnacg_sync.Handler, "download_timeout", 0.2),
                    mock.patch.object(wnacg_sync.base64, "b64encode", side_effect=stalling_b64encode),
                ):
                    sock = socket.create_connection(("127.0.0.1", port), timeout=2.0)
                    try:
                        sock.sendall(
                            (
                                "GET /v1/buckets/history HTTP/1.1\r\n"
                                "Host: 127.0.0.1\r\n"
                                f"Authorization: Bearer {token}\r\n\r\n"
                            ).encode("ascii")
                        )
                        received = b""
                        while True:
                            part = sock.recv(65536)
                            if not part:
                                break
                            received += part
                    finally:
                        sock.close()
                    # Server aborted mid-stream before delivering the full body.
                    self.assertIn(b"HTTP/1.1 200", received)
                    self.assertLess(len(received), len(blob))

                # Gate is released after the deadline abort; next GET succeeds cleanly.
                status, loaded = call_local("GET", "/v1/buckets/history", token=token, timeout=5.0)
                self.assertEqual(status, 200, loaded)
                self.assertEqual(base64.b64decode(loaded["ciphertext"]), blob)
            finally:
                server.shutdown()
                server.server_close()
                thread.join(5.0)
                app.close()


class HelperTest(unittest.TestCase):
    def test_rate_limiter_prunes_expired_and_bounds_keys(self) -> None:
        limiter = wnacg_sync.RateLimiter(max_keys=64)
        for index in range(64):
            self.assertTrue(limiter.allow(f"old:{index}", 5, 60.0, 100.0))
        self.assertEqual(len(limiter._hits), 64)
        # After the window expires, inserting a new key prunes expired entries.
        self.assertTrue(limiter.allow("fresh:0", 5, 60.0, 200.0))
        self.assertEqual(len(limiter._hits), 1)
        self.assertIn("fresh:0", limiter._hits)
        # Even when all keys are active within the same window, key count stays capped.
        for index in range(1, 200):
            self.assertTrue(limiter.allow(f"active:{index}", 5, 60.0, 200.0))
        self.assertLessEqual(len(limiter._hits), 64)

    def test_read_capped_and_origin(self) -> None:
        exact = site_verify.read_capped(io.BytesIO(b"abc").read, 3)
        self.assertEqual(exact, b"abc")
        with self.assertRaises(site_verify.VerifyError) as raised:
            site_verify.read_capped(io.BytesIO(b"abcd").read, 3)
        self.assertEqual(raised.exception.code, "upstream_too_large")
        self.assertEqual(site_verify.parse_origin("https://Example.COM:443/"), "https://example.com")
        self.assertEqual(
            site_verify.parse_origin("https://[2606:2800:220:1:248:1893:25c8:1946]:443/"),
            "https://[2606:2800:220:1:248:1893:25c8:1946]",
        )
        for bad in (
            "https://example.com/users.html",
            "https://example.com:8443",
            "https://example.com:80",
            "https://example.com:0",
            "https://example.com:abc",
            "https://example.com:99999",
            "https://[2606:2800:220:1:248:1893:25c8:1946]:8443",
        ):
            with self.assertRaises(site_verify.VerifyError) as bad_origin:
                site_verify.parse_origin(bad)
            self.assertEqual(bad_origin.exception.code, "bad_origin", bad)

    def test_trusted_proxies_parsing_and_startup_validation(self) -> None:
        self.assertEqual(wnacg_sync.parse_trusted_proxies(None), ())
        self.assertEqual(wnacg_sync.parse_trusted_proxies(""), ())
        self.assertEqual(wnacg_sync.parse_trusted_proxies("   "), ())
        parsed = wnacg_sync.parse_trusted_proxies("127.0.0.1, ::1, 10.0.0.0/8")
        self.assertEqual([str(net) for net in parsed], ["127.0.0.1/32", "::1/128", "10.0.0.0/8"])
        for bad in ("not-an-ip", "127.0.0.1/33", "127.0.0.1,", ",", "::1/129"):
            with self.assertRaises(ValueError):
                wnacg_sync.parse_trusted_proxies(bad)
        code = wnacg_sync.main(
            [
                "--host",
                "127.0.0.1",
                "--port",
                "9",
                "--data-dir",
                "unused",
                "--trusted-proxies",
                "not-an-ip",
            ]
        )
        self.assertEqual(code, 2)
        with mock.patch.dict(os.environ, {"WNACG_SYNC_TRUSTED_PROXIES": "127.0.0.1/33"}):
            code = wnacg_sync.main(["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused"])
        self.assertEqual(code, 2)

    def test_allowed_origins_and_quota_startup_validation(self) -> None:
        self.assertEqual(site_verify.parse_allowed_origins(None), ())
        self.assertEqual(site_verify.parse_allowed_origins(""), ())
        self.assertEqual(
            site_verify.parse_allowed_origins("WNACG.com, *.wnacg.org, .mirror.net"),
            ("wnacg.com", "*.wnacg.org", ".mirror.net"),
        )
        for bad in ("*", "*.", ".", "a.*.com", "https://wnacg.com", "wnacg.com/path", "wnacg.com,"):
            with self.assertRaises(ValueError, msg=bad):
                site_verify.parse_allowed_origins(bad)
        self.assertEqual(
            wnacg_sync.main(
                ["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused", "--allowed-origins", "*"]
            ),
            2,
        )
        self.assertEqual(
            wnacg_sync.main(
                ["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused", "--max-db-bytes", "-1"]
            ),
            2,
        )
        self.assertEqual(
            wnacg_sync.main(
                ["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused", "--max-users", "abc"]
            ),
            2,
        )

    def test_site_verify_enforces_wall_clock_deadline_on_trickling_body_and_redirects(self) -> None:
        def slow_reader(size: int) -> bytes:
            time.sleep(0.08)
            return b"a"

        started = time.monotonic()
        with self.assertRaises(TimeoutError):
            site_verify.read_capped(slow_reader, 1024, deadline=time.monotonic() + 0.2)
        self.assertLess(time.monotonic() - started, 0.8)

        # Redirect hops must share one total deadline instead of multiplying timeout.
        class SlowRedirectTransport:
            def __init__(self) -> None:
                self.timeouts: list[float] = []

            def exchange(self, url, cookie, timeout):
                self.timeouts.append(timeout)
                time.sleep(0.12)
                if url.endswith("/users.html"):
                    return site_verify.Exchange(302, {"location": "/r1"}, b"")
                if url.endswith("/r1"):
                    return site_verify.Exchange(302, {"location": "/r2"}, b"")
                return site_verify.Exchange(200, {}, logged_in_html("late").encode("utf-8"))

        redirect_transport = SlowRedirectTransport()
        with self.assertRaises(site_verify.VerifyError) as raised:
            site_verify.fetch_users_page(ORIGIN, SENTINEL, redirect_transport, 0.2, 65536)
        self.assertEqual(raised.exception.code, "timeout")
        self.assertEqual(len(redirect_transport.timeouts), 2)
        self.assertLess(redirect_transport.timeouts[1], redirect_transport.timeouts[0])

        # Slow-trickling upstream body over a real socket aborts at the total deadline.
        listener = _REAL_SOCKET(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        port = listener.getsockname()[1]

        def trickle_proxy() -> None:
            try:
                conn, _ = listener.accept()
            except OSError:
                return
            try:
                conn.settimeout(2.0)
                _recv_headers(conn)
                conn.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                _recv_headers(conn)
                conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n")
                for _ in range(20):
                    time.sleep(0.06)
                    try:
                        conn.sendall(b"x")
                    except OSError:
                        break
            finally:
                conn.close()

        thread = threading.Thread(target=trickle_proxy, daemon=True)
        thread.start()
        try:
            transport = _PlainTunnel(f"http://127.0.0.1:{port}")
            started = time.monotonic()
            with (
                mock.patch("site_verify.socket.getaddrinfo", _public_and_special),
                self.assertRaises(TimeoutError),
            ):
                transport.exchange("https://example.com/users.html", PROXY_COOKIE, 0.25)
            elapsed = time.monotonic() - started
            self.assertLess(elapsed, 1.0)
        finally:
            listener.close()
            thread.join(3.0)


class DeployTemplateTest(unittest.TestCase):
    def test_templates_pin_loopback_and_memory(self) -> None:
        root = os.path.join(os.path.dirname(__file__), "deploy")

        def read(name: str) -> str:
            with open(os.path.join(root, name), encoding="utf-8") as handle:
                return handle.read()

        service = read("wnacg-sync.service")
        caddy = read("Caddyfile.example")
        nginx = read("nginx.conf.example")
        readme = read("README.md")
        self.assertIn("MemoryMax=128M", service)
        self.assertIn("Nice=10", service)
        self.assertIn("User=wnacg-sync", service)
        for text in (service, caddy, nginx, readme):
            self.assertIn("127.0.0.1:8787", text)
            self.assertNotIn("203.0.113.10", text)
        for text in (caddy, nginx):
            self.assertIn("/healthz", text)
            self.assertIn("/v1/", text)
        self.assertIn("python3", readme.lower())
        self.assertIn("MemoryMax", readme)
        self.assertIn("# Environment=WNACG_SYNC_VERIFY_PROXY=http://127.0.0.1:8080", service)
        self.assertIn("# Environment=WNACG_SYNC_TRUSTED_PROXIES=127.0.0.1,::1", service)
        self.assertIn("# Environment=WNACG_SYNC_ALLOWED_ORIGINS=wnacg.com,*.wnacg.com", service)
        self.assertIn("# Environment=WNACG_SYNC_MAX_DB_BYTES=536870912", service)
        self.assertIn("# Environment=WNACG_SYNC_MAX_USERS=1000", service)
        self.assertIn("WNACG_SYNC_VERIFY_PROXY", readme)
        self.assertIn("WNACG_SYNC_TRUSTED_PROXIES", readme)
        self.assertIn("WNACG_SYNC_ALLOWED_ORIGINS", readme)
        self.assertIn("WNACG_SYNC_MAX_DB_BYTES", readme)
        self.assertIn("WNACG_SYNC_MAX_USERS", readme)
        self.assertIn("CONNECT", readme)
        self.assertIn("proxy_set_header X-Real-IP $remote_addr;", nginx)
        self.assertIn("proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;", nginx)


PROXY_COOKIE = "proxy_cookie=SENTINEL_b7e1"
PUBLIC_IP = "93.184.216.34"


_REAL_GETADDRINFO = socket.getaddrinfo


def _answered(host, port, rows):
    if host not in ("example.com", "www.wnacg.com"):
        return _REAL_GETADDRINFO(host, port)
    return rows


def _public_and_special(host, port, *args, **kwargs):
    return _answered(
        host,
        port,
        [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", (PUBLIC_IP, port)),
            (socket.AF_INET6, socket.SOCK_STREAM, 6, "", ("2001:db8::1", port, 0, 0)),
        ],
    )


def _public_and_lan(host, port, *args, **kwargs):
    return _answered(
        host,
        port,
        [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", (PUBLIC_IP, port)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("10.1.2.3", port)),
        ],
    )


class ProxyTest(unittest.TestCase):
    def test_proxy_value_is_operator_config(self) -> None:
        self.assertIsNone(site_verify.parse_verify_proxy(None))
        self.assertIsNone(site_verify.parse_verify_proxy("  "))
        self.assertEqual(
            site_verify.parse_verify_proxy("http://127.0.0.1:8080/"),
            "http://127.0.0.1:8080",
        )
        for raw in (
            "socks5://127.0.0.1:8080",
            "https://127.0.0.1:8080",
            "http://127.0.0.1:8080/path",
            "http://127.0.0.1:8080?a=1",
            15,
        ):
            with self.assertRaises(ValueError):
                site_verify.parse_verify_proxy(raw)
        with tempfile.TemporaryDirectory() as tmp:
            app = wnacg_sync.App(tmp, verify_proxy="http://127.0.0.1:15732")
            try:
                self.assertEqual(app.transport.proxy, "http://127.0.0.1:15732")
            finally:
                app.close()
        with mock.patch.dict(os.environ, {"WNACG_SYNC_VERIFY_PROXY": "socks5://127.0.0.1:7891"}):
            code = wnacg_sync.main(["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused"])
        self.assertEqual(code, 2)

    def test_connect_tunnel_hides_cookie_and_forwards_get(self) -> None:
        box: dict[str, Any] = {"connect": b"", "request": b"", "accepted": 0}
        port, thread, server = _proxy_server(box, "ok")
        transport = _PlainTunnel(f"http://127.0.0.1:{port}")
        try:
            with mock.patch("site_verify.socket.getaddrinfo", _public_and_special):
                exchange = transport.exchange(
                    "https://example.com/users.html",
                    PROXY_COOKIE,
                    3,
                )
        finally:
            server.close()
            thread.join(3)
        self.assertEqual(exchange.status, 200)
        self.assertIn(b"ada", exchange.body)
        self.assertIn(b"CONNECT example.com:443", box["connect"])
        self.assertNotIn(PUBLIC_IP.encode("ascii"), box["connect"])
        self.assertNotIn(b"10.1.2.3", box["connect"])
        self.assertNotIn(PROXY_COOKIE.encode("ascii"), box["connect"])
        self.assertIn(b"GET /users.html", box["request"])
        self.assertIn(PROXY_COOKIE.encode("ascii"), box["request"])

    def test_proxy_blocks_lan_and_allows_special_beside_public(self) -> None:
        with mock.patch("site_verify.socket.getaddrinfo", _public_and_special):
            site_verify.assert_proxy_hostname("www.wnacg.com", 443)
            with self.assertRaises(site_verify.VerifyError) as raised:
                site_verify._reject_private_host("www.wnacg.com", 443)
        self.assertEqual(raised.exception.code, "bad_origin")

        box: dict[str, Any] = {"connect": b"", "request": b"", "accepted": 0}
        port, thread, server = _proxy_server(box, "ok")
        transport = site_verify.HttpsTransport(f"http://127.0.0.1:{port}")
        try:
            with (
                mock.patch("site_verify.socket.getaddrinfo", _public_and_lan),
                self.assertRaises(site_verify.VerifyError) as blocked,
            ):
                transport.exchange("https://example.com/users.html", PROXY_COOKIE, 1)
        finally:
            server.close()
            thread.join(2)
        self.assertEqual(blocked.exception.code, "bad_origin")
        self.assertEqual(box["accepted"], 0)

    def test_proxy_reject_and_ssrf_hide_secrets(self) -> None:
        box: dict[str, Any] = {"connect": b"", "request": b"", "accepted": 0}
        port, thread, server = _proxy_server(box, "reject")
        transport = site_verify.HttpsTransport(f"http://user:supersecret@127.0.0.1:{port}")
        try:
            with (
                mock.patch("site_verify.socket.getaddrinfo", _public_and_special),
                self.assertRaises(OSError) as raised,
            ):
                transport.exchange("https://example.com/users.html", PROXY_COOKIE, 3)
        finally:
            server.close()
            thread.join(3)
        message = str(raised.exception)
        self.assertNotIn("supersecret", message)
        self.assertNotIn(PROXY_COOKIE, message)
        self.assertNotIn(PROXY_COOKIE.encode("ascii"), box["connect"])
        self.assertIn(b"Proxy-Authorization: Basic ", box["connect"])
        blocked = {"accepted": 0}
        other_port, other_thread, other = _proxy_server(blocked, "ok")
        try:
            direct = site_verify.HttpsTransport(f"http://127.0.0.1:{other_port}")
            for url in ("https://127.0.0.1/users.html", "https://10.1.2.3/users.html"):
                with self.assertRaises(site_verify.VerifyError) as raised_origin:
                    direct.exchange(url, PROXY_COOKIE, 1)
                self.assertEqual(raised_origin.exception.code, "bad_origin")
        finally:
            other.close()
            other_thread.join(2)
        self.assertEqual(blocked["accepted"], 0)

    def test_proxy_blocks_cgnat_and_reserved_ips(self) -> None:
        for ip in ("100.64.0.1", "240.0.0.1"):
            with self.assertRaises(site_verify.VerifyError) as raised:
                site_verify.assert_proxy_hostname(ip, 443)
            self.assertEqual(raised.exception.code, "bad_origin", ip)
            with self.assertRaises(site_verify.VerifyError) as direct_raised:
                site_verify._reject_private_host(ip, 443)
            self.assertEqual(direct_raised.exception.code, "bad_origin", ip)

        for blocked_ip in ("100.64.0.1", "240.0.0.1"):
            def stub_dns(host, port, *args, _blocked=blocked_ip, **kwargs):
                return _answered(
                    host,
                    port,
                    [
                        (socket.AF_INET, socket.SOCK_STREAM, 6, "", (PUBLIC_IP, port)),
                        (socket.AF_INET, socket.SOCK_STREAM, 6, "", (_blocked, port)),
                    ],
                )

            with (
                mock.patch("site_verify.socket.getaddrinfo", stub_dns),
                self.assertRaises(site_verify.VerifyError) as raised,
            ):
                site_verify.assert_proxy_hostname("example.com", 443)
            self.assertEqual(raised.exception.code, "bad_origin", blocked_ip)


_REAL_SOCKET = socket.socket


def _real_socketpair() -> tuple[socket.socket, socket.socket]:
    listener = _REAL_SOCKET(socket.AF_INET, socket.SOCK_STREAM)
    try:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        addr = listener.getsockname()
        client = _REAL_SOCKET(socket.AF_INET, socket.SOCK_STREAM)
        try:
            client.connect(addr)
            server, _ = listener.accept()
            return client, server
        except Exception:
            client.close()
            raise
    finally:
        listener.close()


class _PinnedSocketHarness:
    """Intercepts socket.socket() in site_verify so direct connects use a local socketpair."""

    def __init__(self, fail_first: int = 0, passthrough_port: int | None = None) -> None:
        self.fail_first = fail_first
        self.passthrough_port = passthrough_port
        self.dialed: list[tuple[int, tuple]] = []
        self.requests: list[bytes] = []
        self._threads: list[threading.Thread] = []

    def make_socket(self, family=socket.AF_INET, sock_type=socket.SOCK_STREAM, *args, **kwargs):
        if len(args) >= 2 or "fileno" in kwargs:
            return _REAL_SOCKET(family, sock_type, *args, **kwargs)
        harness = self

        class _SocketProxy:
            def __init__(self) -> None:
                self._family = family
                self._sock_type = sock_type
                self._timeout = None
                self._client: socket.socket | None = None

            def settimeout(self, value) -> None:
                self._timeout = value
                if self._client is not None:
                    self._client.settimeout(value)

            def setsockopt(self, *opt_args, **opt_kwargs) -> None:
                if self._client is not None:
                    self._client.setsockopt(*opt_args, **opt_kwargs)

            def connect(self, address) -> None:
                if (
                    harness.passthrough_port is not None
                    and address == ("127.0.0.1", harness.passthrough_port)
                ):
                    real = _REAL_SOCKET(self._family, self._sock_type)
                    if self._timeout is not None:
                        real.settimeout(self._timeout)
                    real.connect(address)
                    self._client = real
                    return
                harness.dialed.append((self._family, address))
                if harness.fail_first > 0:
                    harness.fail_first -= 1
                    raise OSError("simulated connect failure")
                client, server = _real_socketpair()
                if self._timeout is not None:
                    client.settimeout(self._timeout)
                self._client = client

                def serve() -> None:
                    try:
                        server.settimeout(4)
                        raw = _recv_headers(server)
                        harness.requests.append(raw)
                        body = logged_in_html("ada").encode("utf-8")
                        server.sendall(
                            b"HTTP/1.1 200 OK\r\nContent-Length: "
                            + str(len(body)).encode("ascii")
                            + b"\r\n\r\n"
                            + body
                        )
                    finally:
                        server.close()

                thread = threading.Thread(target=serve, daemon=True)
                harness._threads.append(thread)
                thread.start()

            def close(self) -> None:
                if self._client is not None:
                    self._client.close()

            def __getattr__(self, name):
                return getattr(self._client, name)

        return _SocketProxy()

    def join(self) -> None:
        for thread in self._threads:
            thread.join(3)


class DirectTransportPinningTest(unittest.TestCase):
    def test_direct_exchange_pins_validated_ip_against_dns_rebinding(self) -> None:
        calls: dict[str, int] = {}
        sni_hosts: list[str] = []
        harness = _PinnedSocketHarness()

        def stub_getaddrinfo(host, port, *args, **kwargs):
            calls[host] = calls.get(host, 0) + 1
            ip = PUBLIC_IP if calls[host] == 1 else "127.0.0.1"
            return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (ip, int(port)))]

        class _FakeContext:
            def wrap_socket(self, sock, server_hostname=None):
                sni_hosts.append(server_hostname)
                return sock

        transport = site_verify.HttpsTransport()
        try:
            with (
                mock.patch("site_verify.socket.getaddrinfo", stub_getaddrinfo),
                mock.patch("site_verify.socket.socket", harness.make_socket),
                mock.patch("site_verify.ssl.create_default_context", return_value=_FakeContext()),
            ):
                exchange = transport.exchange("https://rebind-443.invalid/users.html", SENTINEL, 3)
        finally:
            harness.join()

        self.assertEqual(exchange.status, 200)
        self.assertIn(b"ada", exchange.body)
        self.assertEqual(calls, {"rebind-443.invalid": 1})
        self.assertEqual(harness.dialed, [(socket.AF_INET, (PUBLIC_IP, 443))])
        self.assertEqual(sni_hosts, ["rebind-443.invalid"])
        self.assertEqual(len(harness.requests), 1)
        self.assertIn(b"Host: rebind-443.invalid\r\n", harness.requests[0])

    def test_direct_exchange_dual_stack_fallback_and_ipv6_literal(self) -> None:
        ipv6_public = "2606:2800:220:1:248:1893:25c8:1946"
        calls: dict[str, int] = {}
        sni_hosts: list[str] = []
        harness = _PinnedSocketHarness(fail_first=1)

        def stub_dual_stack(host, port, *args, **kwargs):
            calls[host] = calls.get(host, 0) + 1
            return [
                (socket.AF_INET6, socket.SOCK_STREAM, 6, "", (ipv6_public, int(port), 0, 0)),
                (socket.AF_INET, socket.SOCK_STREAM, 6, "", (PUBLIC_IP, int(port))),
            ]

        class _FakeContext:
            def wrap_socket(self, sock, server_hostname=None):
                sni_hosts.append(server_hostname)
                return sock

        transport = site_verify.HttpsTransport()
        try:
            with (
                mock.patch("site_verify.socket.getaddrinfo", stub_dual_stack),
                mock.patch("site_verify.socket.socket", harness.make_socket),
                mock.patch("site_verify.ssl.create_default_context", return_value=_FakeContext()),
            ):
                exchange = transport.exchange("https://dual.invalid/users.html", SENTINEL, 3)
        finally:
            harness.join()

        self.assertEqual(exchange.status, 200)
        self.assertEqual(calls, {"dual.invalid": 1})
        self.assertEqual(
            harness.dialed,
            [
                (socket.AF_INET6, (ipv6_public, 443)),
                (socket.AF_INET, (PUBLIC_IP, 443)),
            ],
        )
        self.assertEqual(sni_hosts, ["dual.invalid"])

        sni_hosts.clear()
        v6_harness = _PinnedSocketHarness()
        try:
            with (
                mock.patch("site_verify.socket.getaddrinfo", side_effect=AssertionError("unexpected DNS lookup")),
                mock.patch("site_verify.socket.socket", v6_harness.make_socket),
                mock.patch("site_verify.ssl.create_default_context", return_value=_FakeContext()),
            ):
                v6_exchange = transport.exchange(f"https://[{ipv6_public}]/users.html", SENTINEL, 3)
        finally:
            v6_harness.join()

        self.assertEqual(v6_exchange.status, 200)
        self.assertEqual(v6_harness.dialed, [(socket.AF_INET6, (ipv6_public, 443))])
        self.assertEqual(sni_hosts, [ipv6_public])
        self.assertIn(f"Host: [{ipv6_public}]\r\n".encode("ascii"), v6_harness.requests[0])

    def test_post_session_pins_ip_and_rejects_non_443_port(self) -> None:
        calls: dict[str, int] = {}

        def stub_getaddrinfo(host, port, *args, **kwargs):
            if host == "127.0.0.1":
                return _REAL_GETADDRINFO(host, port, *args, **kwargs)
            calls[host] = calls.get(host, 0) + 1
            ip = PUBLIC_IP if calls[host] == 1 else "127.0.0.1"
            return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (ip, int(port)))]

        class _FakeContext:
            def wrap_socket(self, sock, server_hostname=None):
                return sock

        with tempfile.TemporaryDirectory() as tmp:
            app = wnacg_sync.App(tmp, transport=site_verify.HttpsTransport())
            server = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), app)
            port = server.server_address[1]
            harness = _PinnedSocketHarness(passthrough_port=port)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                def post_session(origin: str):
                    req = urllib.request.Request(
                        f"http://127.0.0.1:{port}/v1/session",
                        data=json.dumps({"origin": origin, "cookie": SENTINEL}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    try:
                        with urllib.request.urlopen(req, timeout=5) as resp:
                            return resp.status, json.loads(resp.read().decode("utf-8"))
                    except urllib.error.HTTPError as err:
                        return err.code, json.loads(err.read().decode("utf-8"))

                with (
                    mock.patch("site_verify.socket.getaddrinfo", stub_getaddrinfo),
                    mock.patch("site_verify.socket.socket", harness.make_socket),
                    mock.patch("site_verify.ssl.create_default_context", return_value=_FakeContext()),
                ):
                    status_bad, body_bad = post_session("https://rebind-port.invalid:8443")
                    self.assertEqual(status_bad, 400, body_bad)
                    self.assertEqual(body_bad["error"], "bad_origin")
                    self.assertEqual(calls, {})
                    self.assertEqual(harness.dialed, [])

                    status_ok, body_ok = post_session("https://rebind-443.invalid")
                    self.assertEqual(status_ok, 200, body_ok)
                    self.assertEqual(body_ok["nicename"], "ada")
                    self.assertEqual(calls, {"rebind-443.invalid": 1})
                    self.assertEqual(harness.dialed, [(socket.AF_INET, (PUBLIC_IP, 443))])
            finally:
                harness.join()
                server.shutdown()
                server.server_close()
                thread.join(3)
                app.close()


class _PlainTunnel(site_verify.HttpsTransport):
    def _wrap_tls(self, sock, host):
        return sock


def _recv_headers(conn: socket.socket) -> bytes:
    data = b""
    while b"\r\n\r\n" not in data:
        if len(data) > 16384:
            break
        chunk = conn.recv(1024)
        if not chunk:
            break
        data += chunk
    return data


def _proxy_server(box: dict, mode: str):
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    server.settimeout(4)
    port = server.getsockname()[1]

    def run() -> None:
        try:
            conn, _ = server.accept()
        except OSError:
            return
        box["accepted"] = box.get("accepted", 0) + 1
        try:
            conn.settimeout(4)
            box["connect"] = _recv_headers(conn)
            if mode == "reject":
                conn.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
                return
            conn.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            box["request"] = _recv_headers(conn)
            body = logged_in_html("ada").encode("utf-8")
            conn.sendall(
                b"HTTP/1.1 200 OK\r\nContent-Length: "
                + str(len(body)).encode("ascii")
                + b"\r\n\r\n"
                + body
            )
            try:
                conn.recv(16)
            except OSError:
                pass
        finally:
            conn.close()

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    return port, thread, server


class StoreReaderWalTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.store = wnacg_sync.Store(self.tmp.name)
        self.base_ms = 1_700_000_000_000
        self.user_id = self.store.ensure_user(ORIGIN, "ada", self.base_ms)
        self.token = "t" * 64
        self.store.save_token(self.token, self.user_id, self.base_ms)

    def tearDown(self) -> None:
        self.store.close()
        self.tmp.cleanup()

    def test_reader_connection_is_query_only_and_configured(self) -> None:
        conn = self.store._reader_conn()
        self.assertIsNot(conn, self.store._conn)
        self.assertEqual(conn.execute("PRAGMA query_only").fetchone()[0], 1)
        self.assertEqual(conn.execute("PRAGMA busy_timeout").fetchone()[0], 3000)
        self.assertEqual(conn.execute("PRAGMA cache_size").fetchone()[0], -256)
        self.assertEqual(conn.execute("PRAGMA mmap_size").fetchone()[0], 0)
        with self.assertRaises(sqlite3.OperationalError):
            conn.execute(
                "INSERT INTO users (sync_user_id, origin, nicename, created_at) VALUES (?, ?, ?, ?)",
                ("u2", ORIGIN, "bob", self.base_ms),
            )

    def test_reads_do_not_block_behind_store_write_lock(self) -> None:
        payload = b"hello-wal-reader"
        digest = hashlib.sha256(payload).hexdigest()
        outcome, saved = self.store.put_blob(
            self.user_id, "settings", 0, payload, digest, self.base_ms
        )
        self.assertEqual(outcome, "ok", saved)

        results: dict[str, object] = {}
        errors: list[BaseException] = []

        def read_worker() -> None:
            try:
                results["session"] = self.store.authenticate(self.token, self.base_ms + 1000)
                results["blob"] = self.store.get_blob(self.user_id, "settings")
                results["missing"] = self.store.get_blob(self.user_id, "themes")
            except BaseException as exc:  # noqa: BLE001
                errors.append(exc)
            finally:
                self.store.close_thread_reader()

        with self.store._lock:
            worker = threading.Thread(target=read_worker)
            worker.start()
            worker.join(timeout=2.0)
            self.assertFalse(worker.is_alive(), "read worker blocked on Store._lock")

        self.assertEqual(errors, [])
        session = results["session"]
        blob = results["blob"]
        self.assertIsNotNone(session)
        assert isinstance(session, dict)
        assert isinstance(blob, dict)
        self.assertEqual(session["sync_user_id"], self.user_id)
        self.assertEqual(blob["ciphertext"], payload)
        self.assertEqual(blob["sha256"], digest)
        self.assertEqual(blob["rev"], 1)
        self.assertIsNone(results["missing"])

    def test_concurrent_reads_during_4mib_put_blob_writes(self) -> None:
        small = b"settings-payload"
        small_sha = hashlib.sha256(small).hexdigest()
        outcome, _ = self.store.put_blob(
            self.user_id, "settings", 0, small, small_sha, self.base_ms
        )
        self.assertEqual(outcome, "ok")

        chunk_a = b"A" * (4 * 1024 * 1024)
        chunk_b = b"B" * (4 * 1024 * 1024)
        sha_a = hashlib.sha256(chunk_a).hexdigest()
        sha_b = hashlib.sha256(chunk_b).hexdigest()
        outcome, _ = self.store.put_blob(
            self.user_id, "history", 0, chunk_a, sha_a, self.base_ms
        )
        self.assertEqual(outcome, "ok")

        stop = threading.Event()
        errors: list[BaseException] = []
        read_counts = [0, 0, 0, 0]

        def reader(idx: int) -> None:
            try:
                while not stop.is_set():
                    session = self.store.authenticate(self.token, self.base_ms + 1000)
                    self.assertIsNotNone(session)
                    row = self.store.get_blob(self.user_id, "settings")
                    self.assertIsNotNone(row)
                    self.assertEqual(row["sha256"], small_sha)
                    hist = self.store.get_blob(self.user_id, "history")
                    self.assertIsNotNone(hist)
                    self.assertIn(hist["sha256"], (sha_a, sha_b))
                    self.assertEqual(hashlib.sha256(hist["ciphertext"]).hexdigest(), hist["sha256"])
                    read_counts[idx] += 1
            except BaseException as exc:  # noqa: BLE001
                errors.append(exc)
            finally:
                self.store.close_thread_reader()

        readers = [threading.Thread(target=reader, args=(i,)) for i in range(4)]
        for t in readers:
            t.start()
        try:
            for rev in range(1, 7):
                data, digest = (chunk_b, sha_b) if rev % 2 == 1 else (chunk_a, sha_a)
                outcome, saved = self.store.put_blob(
                    self.user_id, "history", rev, data, digest, self.base_ms + rev * 1000
                )
                self.assertEqual(outcome, "ok", saved)
        finally:
            stop.set()
            for t in readers:
                t.join(timeout=10.0)
                self.assertFalse(t.is_alive())

        self.assertEqual(errors, [])
        self.assertGreater(sum(read_counts), 0)
        with self.store._reader_lock:
            self.assertEqual(len(self.store._reader_conns), 0)

    def test_authenticate_concurrent_delete_refresh_and_rebind_races(self) -> None:
        refresh_ms = self.base_ms + wnacg_sync.TOKEN_REFRESH_INTERVAL_SECONDS * 1000

        # 1) Token deleted concurrently between fast-path read and acquiring _lock.
        deleted_token = "d" * 64
        self.store.save_token(deleted_token, self.user_id, self.base_ms)
        del_result: dict[str, object] = {}

        def auth_deleted() -> None:
            try:
                del_result["value"] = self.store.authenticate(deleted_token, refresh_ms)
            finally:
                self.store.close_thread_reader()

        with self.store._lock:
            t_del = threading.Thread(target=auth_deleted)
            t_del.start()
            time.sleep(0.05)
            self.store._conn.execute("BEGIN IMMEDIATE")
            self.store._conn.execute(
                "DELETE FROM tokens WHERE token_hash = ?",
                (wnacg_sync.token_hash(deleted_token),),
            )
            self.store._conn.execute("COMMIT")
        t_del.join(timeout=3.0)
        self.assertFalse(t_del.is_alive())
        self.assertIsNone(del_result["value"])

        # 2) Two threads race to refresh the same token -> single UPDATE / COMMIT.
        race_token = "r" * 64
        self.store.save_token(race_token, self.user_id, self.base_ms)
        race_results: list[dict[str, Any] | None] = [None, None]

        def auth_refresh(slot: int) -> None:
            try:
                race_results[slot] = self.store.authenticate(race_token, refresh_ms)
            finally:
                self.store.close_thread_reader()

        queries: list[str] = []
        self.store._conn.set_trace_callback(queries.append)
        try:
            with self.store._lock:
                t1 = threading.Thread(target=auth_refresh, args=(0,))
                t2 = threading.Thread(target=auth_refresh, args=(1,))
                t1.start()
                t2.start()
                time.sleep(0.05)
            t1.join(timeout=3.0)
            t2.join(timeout=3.0)
        finally:
            self.store._conn.set_trace_callback(None)

        self.assertFalse(t1.is_alive())
        self.assertFalse(t2.is_alive())
        expected_expires = refresh_ms + wnacg_sync.TOKEN_TTL_SECONDS * 1000
        first_race, second_race = race_results[0], race_results[1]
        assert first_race is not None
        assert second_race is not None
        self.assertEqual(first_race["expires_at"], expected_expires)
        self.assertEqual(second_race["expires_at"], expected_expires)
        updates = [q for q in queries if "UPDATE tokens" in q]
        commits = [q for q in queries if q.strip().upper() == "COMMIT"]
        self.assertEqual(len(updates), 1, queries)
        self.assertEqual(len(commits), 1, queries)

        # 3) Token rebound via redeem_pair before refresh -> returns updated sync_user_id.
        rebound_token = "b" * 64
        self.store.save_token(rebound_token, self.user_id, self.base_ms)
        owner_id = self.store.ensure_user(ORIGIN, "owner-bob", self.base_ms)
        rebind_result: dict[str, dict[str, Any] | None] = {}

        def auth_rebound() -> None:
            try:
                rebind_result["value"] = self.store.authenticate(rebound_token, refresh_ms)
            finally:
                self.store.close_thread_reader()

        with self.store._lock:
            t_rebind = threading.Thread(target=auth_rebound)
            t_rebind.start()
            time.sleep(0.05)
            self.store._conn.execute("BEGIN IMMEDIATE")
            self.store._conn.execute(
                "UPDATE tokens SET sync_user_id = ? WHERE token_hash = ?",
                (owner_id, wnacg_sync.token_hash(rebound_token)),
            )
            self.store._conn.execute("COMMIT")
        t_rebind.join(timeout=3.0)
        self.assertFalse(t_rebind.is_alive())
        rebound = rebind_result["value"]
        self.assertIsNotNone(rebound)
        assert rebound is not None
        self.assertEqual(rebound["sync_user_id"], owner_id)
        self.assertEqual(rebound["expires_at"], expected_expires)

    def test_reader_lifecycle_close_thread_reader_pruning_and_store_close(self) -> None:
        # 1) close_thread_reader closes and untracks the current thread's handle.
        explicit_conn: list[sqlite3.Connection] = []

        def explicit_worker() -> None:
            conn = self.store._reader_conn()
            explicit_conn.append(conn)
            self.assertIsNone(self.store.get_blob(self.user_id, "settings"))
            self.store.close_thread_reader()

        t_explicit = threading.Thread(target=explicit_worker)
        t_explicit.start()
        t_explicit.join(timeout=3.0)
        self.assertEqual(len(explicit_conn), 1)
        with self.assertRaises(sqlite3.ProgrammingError):
            explicit_conn[0].execute("SELECT 1")
        with self.store._reader_lock:
            self.assertEqual(len(self.store._reader_conns), 0)

        # 2) Exited thread reader is pruned when another thread opens a reader.
        leaked_conn: list[sqlite3.Connection] = []

        def exiting_worker() -> None:
            leaked_conn.append(self.store._reader_conn())

        t_exit = threading.Thread(target=exiting_worker)
        t_exit.start()
        t_exit.join(timeout=3.0)
        self.assertEqual(len(leaked_conn), 1)

        def pruning_worker() -> None:
            self.store._reader_conn()
            self.store.close_thread_reader()

        t_prune = threading.Thread(target=pruning_worker)
        t_prune.start()
        t_prune.join(timeout=3.0)
        with self.assertRaises(sqlite3.ProgrammingError):
            leaked_conn[0].execute("SELECT 1")

        # 3) Store.close closes active reader connections from other threads cleanly.
        ready = threading.Event()
        release = threading.Event()
        live_conn: list[sqlite3.Connection] = []
        post_close_error: list[BaseException] = []

        def live_worker() -> None:
            live_conn.append(self.store._reader_conn())
            ready.set()
            release.wait(timeout=5.0)
            try:
                self.store.get_blob(self.user_id, "settings")
            except BaseException as exc:  # noqa: BLE001
                post_close_error.append(exc)

        t_live = threading.Thread(target=live_worker)
        t_live.start()
        self.assertTrue(ready.wait(timeout=3.0))
        self.store.close()
        with self.store._reader_lock:
            self.assertEqual(len(self.store._reader_conns), 0)
        with self.assertRaises(sqlite3.ProgrammingError):
            live_conn[0].execute("SELECT 1")
        release.set()
        t_live.join(timeout=3.0)
        self.assertEqual(len(post_close_error), 1)
        self.assertIsInstance(post_close_error[0], sqlite3.ProgrammingError)
        with self.assertRaises(sqlite3.ProgrammingError):
            self.store.get_blob(self.user_id, "settings")
        with self.assertRaises(sqlite3.ProgrammingError):
            self.store.authenticate(self.token, self.base_ms + 1000)


class BlobHistoryAndBackupTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base_ms = 1_700_000_000_000

    def _put(
        self,
        store: wnacg_sync.Store,
        user_id: str,
        name: str,
        if_match: int,
        payload: bytes,
        moment_ms: int,
    ) -> dict[str, Any]:
        digest = hashlib.sha256(payload).hexdigest()
        outcome, saved = store.put_blob(user_id, name, if_match, payload, digest, moment_ms)
        self.assertEqual(outcome, "ok", saved)
        assert saved is not None
        return saved

    def test_legacy_db_migration_preserves_data_and_creates_blob_history(self) -> None:
        db_path = os.path.join(self.tmp.name, "sync.db")
        legacy_payload = b"legacy-ciphertext-payload"
        legacy_sha = hashlib.sha256(legacy_payload).hexdigest()
        conn = sqlite3.connect(db_path)
        try:
            conn.executescript(
                """
                CREATE TABLE users (
                    sync_user_id TEXT PRIMARY KEY,
                    origin TEXT NOT NULL,
                    nicename TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE tokens (
                    token_hash TEXT PRIMARY KEY,
                    sync_user_id TEXT NOT NULL,
                    expires_at INTEGER NOT NULL,
                    created_at INTEGER NOT NULL
                );
                CREATE TABLE blobs (
                    sync_user_id TEXT NOT NULL,
                    name TEXT NOT NULL,
                    rev INTEGER NOT NULL,
                    ciphertext BLOB NOT NULL,
                    sha256 TEXT NOT NULL,
                    updated_at INTEGER NOT NULL,
                    PRIMARY KEY (sync_user_id, name)
                );
                CREATE TABLE pair_codes (
                    code_hash TEXT PRIMARY KEY,
                    sync_user_id TEXT NOT NULL,
                    blob BLOB,
                    expires_at INTEGER NOT NULL,
                    created_at INTEGER NOT NULL
                );
                """
            )
            conn.execute(
                "INSERT INTO users VALUES (?, ?, ?, ?)",
                ("u-legacy", ORIGIN, "alice", self.base_ms),
            )
            conn.execute(
                "INSERT INTO blobs VALUES (?, ?, ?, ?, ?, ?)",
                ("u-legacy", "settings", 3, legacy_payload, legacy_sha, self.base_ms),
            )
            conn.commit()
        finally:
            conn.close()

        store = wnacg_sync.Store(self.tmp.name)
        self.addCleanup(store.close)

        existing = store.get_blob("u-legacy", "settings")
        self.assertIsNotNone(existing)
        assert existing is not None
        self.assertEqual(existing["rev"], 3)
        self.assertEqual(existing["ciphertext"], legacy_payload)

        # Updating migrated row archives the legacy blob into blob_history.
        self._put(store, "u-legacy", "settings", 3, b"updated-after-migrate", self.base_ms + 1000)
        rows = store._conn.execute(
            "SELECT rev, ciphertext, reason FROM blob_history WHERE sync_user_id = ?",
            ("u-legacy",),
        ).fetchall()
        self.assertEqual(len(rows), 1)
        self.assertEqual(int(rows[0]["rev"]), 3)
        self.assertEqual(bytes(rows[0]["ciphertext"]), legacy_payload)
        self.assertEqual(rows[0]["reason"], "overwrite")

    def test_overwrite_archiving_and_pruning_keeps_latest_five(self) -> None:
        store = wnacg_sync.Store(self.tmp.name)
        self.addCleanup(store.close)
        uid = store.ensure_user(ORIGIN, "alice", self.base_ms)
        other_uid = store.ensure_user(ORIGIN, "bob", self.base_ms)

        self._put(store, other_uid, "settings", 0, b"bob-v1", self.base_ms)
        self._put(store, other_uid, "settings", 1, b"bob-v2", self.base_ms + 1)

        # 1 initial insert + 7 overwrites -> revs 1..8; archived revs should be 3..7 (5 rows).
        for rev in range(8):
            self._put(
                store,
                uid,
                "settings",
                rev,
                f"alice-v{rev + 1}".encode(),
                self.base_ms + rev * 1000,
            )

        rows = store._conn.execute(
            """
            SELECT rev, ciphertext, reason
            FROM blob_history
            WHERE sync_user_id = ? AND name = 'settings'
            ORDER BY id ASC
            """,
            (uid,),
        ).fetchall()
        self.assertEqual([int(r["rev"]) for r in rows], [3, 4, 5, 6, 7])
        self.assertEqual([r["reason"] for r in rows], ["overwrite"] * 5)
        self.assertEqual(bytes(rows[0]["ciphertext"]), b"alice-v3")
        self.assertEqual(bytes(rows[-1]["ciphertext"]), b"alice-v7")

        # Bob's history is unaffected.
        bob_rows = store._conn.execute(
            "SELECT rev FROM blob_history WHERE sync_user_id = ?",
            (other_uid,),
        ).fetchall()
        self.assertEqual([int(r["rev"]) for r in bob_rows], [1])

    def test_preshrink_detection_boundary_and_independent_retention(self) -> None:
        store = wnacg_sync.Store(self.tmp.name)
        self.addCleanup(store.close)
        uid = store.ensure_user(ORIGIN, "alice", self.base_ms)

        # Boundary: old_size < 1024 -> overwrite, not pre_shrink.
        self._put(store, uid, "themes", 0, b"x" * 1023, self.base_ms)
        self._put(store, uid, "themes", 1, b"y" * 10, self.base_ms + 10)
        theme_reasons = [
            r["reason"]
            for r in store._conn.execute(
                "SELECT reason FROM blob_history WHERE sync_user_id = ? AND name = 'themes'",
                (uid,),
            ).fetchall()
        ]
        self.assertEqual(theme_reasons, ["overwrite"])

        # Boundary: old_size == 1024, new_size == 205 (205 >= 204.8) -> overwrite;
        # then old_size == 1024, new_size == 204 (204 < 204.8) -> pre_shrink.
        self._put(store, uid, "shelf", 0, b"S" * 1024, self.base_ms)
        self._put(store, uid, "shelf", 1, b"s" * 205, self.base_ms + 10)
        self._put(store, uid, "shelf", 2, b"S" * 1024, self.base_ms + 20)
        self._put(store, uid, "shelf", 3, b"s" * 204, self.base_ms + 30)
        shelf_reasons = [
            (int(r["rev"]), r["reason"])
            for r in store._conn.execute(
                "SELECT rev, reason FROM blob_history WHERE sync_user_id = ? AND name = 'shelf' ORDER BY id",
                (uid,),
            ).fetchall()
        ]
        self.assertEqual(shelf_reasons, [(1, "overwrite"), (2, "overwrite"), (3, "pre_shrink")])

        # Independent retention: 10 small overwrites must NEVER evict pre_shrink snapshot.
        big_payload = b"H" * 4096
        self._put(store, uid, "history", 0, big_payload, self.base_ms)
        self._put(store, uid, "history", 1, b"tiny-1", self.base_ms + 100)
        for step in range(2, 12):
            self._put(store, uid, "history", step, f"tiny-{step}".encode(), self.base_ms + step * 100)

        preshrink_rows = store._conn.execute(
            """
            SELECT rev, ciphertext FROM blob_history
            WHERE sync_user_id = ? AND name = 'history' AND reason = 'pre_shrink'
            """,
            (uid,),
        ).fetchall()
        overwrite_rows = store._conn.execute(
            """
            SELECT rev FROM blob_history
            WHERE sync_user_id = ? AND name = 'history' AND reason = 'overwrite'
            ORDER BY id ASC
            """,
            (uid,),
        ).fetchall()
        self.assertEqual(len(preshrink_rows), 1)
        self.assertEqual(int(preshrink_rows[0]["rev"]), 1)
        self.assertEqual(bytes(preshrink_rows[0]["ciphertext"]), big_payload)
        self.assertEqual(len(overwrite_rows), 5)

        # Trigger 4 more shrink events -> only latest 3 pre_shrink snapshots retained.
        rev = 12
        for idx in range(4):
            self._put(store, uid, "history", rev, bytes([65 + idx]) * 2048, self.base_ms + 5000 + idx * 20)
            rev += 1
            self._put(store, uid, "history", rev, b"small", self.base_ms + 5010 + idx * 20)
            rev += 1
        preshrink_revs = [
            int(r["rev"])
            for r in store._conn.execute(
                """
                SELECT rev FROM blob_history
                WHERE sync_user_id = ? AND name = 'history' AND reason = 'pre_shrink'
                ORDER BY id ASC
                """,
                (uid,),
            ).fetchall()
        ]
        self.assertEqual(len(preshrink_revs), 3)
        self.assertEqual(preshrink_revs, [15, 17, 19])

    def test_delete_blob_archives_and_delete_user_clears_all_history(self) -> None:
        store = wnacg_sync.Store(self.tmp.name)
        self.addCleanup(store.close)
        alice = store.ensure_user(ORIGIN, "alice", self.base_ms)
        bob = store.ensure_user(ORIGIN, "bob", self.base_ms)
        store.save_token("a" * 64, alice, self.base_ms)
        store.create_pair(alice, self.base_ms)

        self._put(store, alice, "settings", 0, b"A" * 2048, self.base_ms)
        self._put(store, alice, "settings", 1, b"tiny", self.base_ms + 10)
        self._put(store, bob, "settings", 0, b"B" * 2048, self.base_ms)
        self._put(store, bob, "settings", 1, b"bob-v2", self.base_ms + 10)

        # Single-bucket delete archives current row before deletion.
        self.assertTrue(store.delete_blob(alice, "settings", self.base_ms + 20))
        self.assertIsNone(store.get_blob(alice, "settings"))
        self.assertFalse(store.delete_blob(alice, "settings", self.base_ms + 30))
        alice_reasons = [
            r["reason"]
            for r in store._conn.execute(
                "SELECT reason FROM blob_history WHERE sync_user_id = ? ORDER BY id",
                (alice,),
            ).fetchall()
        ]
        self.assertEqual(alice_reasons, ["pre_shrink", "delete"])

        # Account deletion removes user, tokens, pair_codes, blobs, and all blob_history.
        self.assertTrue(store.delete_user(alice))
        self.assertFalse(store.delete_user(alice))
        for table in ("users", "tokens", "pair_codes", "blobs", "blob_history"):
            count = store._conn.execute(
                f"SELECT COUNT(*) FROM {table} WHERE sync_user_id = ?",
                (alice,),
            ).fetchone()[0]
            self.assertEqual(count, 0, table)

        # Bob's data and history remain untouched.
        self.assertIsNotNone(store.get_blob(bob, "settings"))
        bob_hist = store._conn.execute(
            "SELECT COUNT(*) FROM blob_history WHERE sync_user_id = ?",
            (bob,),
        ).fetchone()[0]
        self.assertEqual(bob_hist, 1)

    def test_offline_inspect_and_restore_history_cli_and_store(self) -> None:
        store = wnacg_sync.Store(self.tmp.name)
        alice = store.ensure_user(ORIGIN, "secret-nicename", self.base_ms)
        token = "t" * 64
        store.save_token(token, alice, self.base_ms)
        big = b"SECRET_CIPHERTEXT_FULL_HISTORY_" + (b"Z" * 2048)
        small = b"SMALL_OVERWRITE"
        self._put(store, alice, "history", 0, big, self.base_ms)
        self._put(store, alice, "history", 1, small, self.base_ms + 5000)
        store.close()

        # Offline read-only CLI inspection must be strictly anonymized.
        buf = io.StringIO()
        with mock.patch("sys.stdout", buf):
            rc = wnacg_sync.main(["inspect-history", "--data-dir", self.tmp.name])
        self.assertEqual(rc, 0)
        out_text = buf.getvalue()
        self.assertNotIn(alice, out_text)
        self.assertNotIn("secret-nicename", out_text)
        self.assertNotIn("SECRET_CIPHERTEXT", out_text)
        self.assertNotIn(token, out_text)
        self.assertNotIn(hashlib.sha256(big).hexdigest(), out_text)

        summary = json.loads(out_text)
        self.assertEqual(len(summary["blobs"]), 1)
        self.assertEqual(summary["blobs"][0]["bucket"], "history")
        self.assertEqual(summary["blobs"][0]["rev"], 2)
        self.assertEqual(summary["blobs"][0]["bytes"], len(small))
        self.assertEqual(len(summary["history"]), 1)
        hist_entry = summary["history"][0]
        self.assertEqual(hist_entry["bucket"], "history")
        self.assertEqual(hist_entry["rev"], 1)
        self.assertEqual(hist_entry["bytes"], len(big))
        self.assertEqual(hist_entry["reason"], "pre_shrink")

        # Offline CLI restore: rev increments, ciphertext restored, current small row archived.
        restore_buf = io.StringIO()
        with mock.patch("sys.stdout", restore_buf):
            rc = wnacg_sync.main(
                [
                    "restore-history",
                    "--data-dir",
                    self.tmp.name,
                    "--history-id",
                    str(hist_entry["id"]),
                ]
            )
        self.assertEqual(rc, 0)
        restore_text = restore_buf.getvalue()
        self.assertNotIn(alice, restore_text)
        self.assertNotIn("SECRET_CIPHERTEXT", restore_text)
        restored = json.loads(restore_text)
        self.assertEqual(restored["restored_from_id"], hist_entry["id"])
        self.assertEqual(restored["bucket"], "history")
        self.assertEqual(restored["rev"], 3)
        self.assertEqual(restored["bytes"], len(big))

        reopened = wnacg_sync.Store(self.tmp.name)
        self.addCleanup(reopened.close)
        current = reopened.get_blob(alice, "history")
        assert current is not None
        self.assertEqual(current["rev"], 3)
        self.assertEqual(current["ciphertext"], big)
        self.assertEqual(current["sha256"], hashlib.sha256(big).hexdigest())

        reasons = [
            (int(r["rev"]), r["reason"], bytes(r["ciphertext"]))
            for r in reopened._conn.execute(
                "SELECT rev, reason, ciphertext FROM blob_history ORDER BY id ASC"
            ).fetchall()
        ]
        self.assertEqual(
            reasons,
            [(1, "pre_shrink", big), (2, "pre_restore", small)],
        )

        # Non-existent history ID fails cleanly with exit code 2.
        self.assertEqual(
            wnacg_sync.main(
                ["restore-history", "--data-dir", self.tmp.name, "--history-id", "999999"]
            ),
            2,
        )

    def test_builtin_daily_hot_backup_integrity_prune_and_disable(self) -> None:
        # 2023-11-14T22:13:20Z -> 20231114
        clock = {"now": 1_700_000_000.0}
        backup_dir = os.path.join(self.tmp.name, "backups")
        os.makedirs(backup_dir, exist_ok=True)
        # Seed old backups (14 and 20 days ago -> should be pruned) and recent (5 days ago -> kept)
        # plus an unrelated file that must never be deleted.
        for name in (
            "sync-20231025.db",
            "sync-20231031.db",
            "sync-20231109.db",
            "notes.txt",
        ):
            with open(os.path.join(backup_dir, name), "wb") as handle:
                handle.write(b"placeholder")

        app = wnacg_sync.App(
            self.tmp.name,
            transport=ScriptedTransport(),
            now=lambda: clock["now"],
            backup_retention_days=14,
            backup_interval_sec=0.05,
            auto_start_backup=False,
        )
        self.addCleanup(app.close)
        uid = app.store.ensure_user(ORIGIN, "alice", self.base_ms)
        self._put(app.store, uid, "settings", 0, b"S" * 2048, self.base_ms)
        self._put(app.store, uid, "settings", 1, b"small", self.base_ms + 10)

        app.backup_scheduler.start()
        today_file = os.path.join(backup_dir, "sync-20231114.db")
        expired_files = (
            os.path.join(backup_dir, "sync-20231025.db"),
            os.path.join(backup_dir, "sync-20231031.db"),
        )
        deadline = time.time() + 5.0
        while (
            not os.path.exists(today_file)
            or any(os.path.exists(path) for path in expired_files)
        ) and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(today_file))

        # No lingering .tmp files.
        entries = set(os.listdir(backup_dir))
        self.assertFalse(any(name.endswith(".tmp") for name in entries), entries)
        self.assertNotIn("sync-20231025.db", entries)
        self.assertNotIn("sync-20231031.db", entries)
        self.assertIn("sync-20231109.db", entries)
        self.assertIn("notes.txt", entries)
        if os.name != "nt":
            self.assertEqual(os.stat(backup_dir).st_mode & 0o777, 0o700)
            self.assertEqual(os.stat(today_file).st_mode & 0o777, 0o600)

        # Backup passes PRAGMA integrity_check and contains both blobs and blob_history.
        bconn = sqlite3.connect(today_file)
        try:
            self.assertEqual(bconn.execute("PRAGMA integrity_check").fetchall(), [("ok",)])
            self.assertEqual(bconn.execute("SELECT COUNT(*) FROM blobs").fetchone()[0], 1)
            self.assertEqual(bconn.execute("SELECT COUNT(*) FROM blob_history").fetchone()[0], 1)
        finally:
            bconn.close()

        # Advance clock by 1 day -> next daily backup is created automatically.
        clock["now"] += 86400.0
        next_file = os.path.join(backup_dir, "sync-20231115.db")
        deadline = time.time() + 5.0
        while not os.path.exists(next_file) and time.time() < deadline:
            time.sleep(0.02)
        self.assertTrue(os.path.exists(next_file))
        app.close()

        # Retention=0 disables built-in hot backup completely.
        with tempfile.TemporaryDirectory() as disabled_dir:
            disabled_app = wnacg_sync.App(
                disabled_dir,
                transport=ScriptedTransport(),
                now=lambda: clock["now"],
                backup_retention_days=0,
                backup_interval_sec=0.05,
            )
            try:
                time.sleep(0.12)
                self.assertIsNone(disabled_app.backup_scheduler._thread)
                self.assertFalse(os.path.exists(os.path.join(disabled_dir, "backups")))
            finally:
                disabled_app.close()

    def test_backup_scheduler_error_isolation_and_cli_validation(self) -> None:
        # Invalid history/backup CLI flags exit with code 2.
        for bad_args in (
            ["--history-max-per-bucket", "-1"],
            ["--preshrink-max-per-bucket", "-2"],
            ["--backup-retention-days", "-1"],
            ["--backup-interval-sec", "0"],
            ["--backup-interval-sec", "-5"],
        ):
            rc = wnacg_sync.main(["--host", "127.0.0.1", "--port", "9", "--data-dir", "unused", *bad_args])
            self.assertEqual(rc, 2, bad_args)

        # Backup errors are caught, logged without sensitive details, and shutdown is clean.
        app = wnacg_sync.App(
            self.tmp.name,
            transport=ScriptedTransport(),
            now=lambda: 1_700_000_000.0,
            backup_retention_days=7,
            backup_interval_sec=0.05,
            auto_start_backup=False,
        )
        self.addCleanup(app.close)
        with mock.patch.object(
            app.store,
            "hot_backup",
            side_effect=OSError("simulated /secret/path failure"),
        ):
            app.backup_scheduler.start()
            deadline = time.time() + 3.0
            while app.backup_scheduler.last_error is None and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(app.backup_scheduler.last_error, "OSError")
            log_text = app.log.text()
            self.assertIn("BACKUP /internal/backup 500", log_text)
            self.assertNotIn("/secret/path", log_text)
            app.backup_scheduler.stop(timeout=2.0)
            self.assertIsNone(app.backup_scheduler._thread)


class OfficialMirrorCompatTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.clock = {"now": 1_700_000_000}
        self.transport = ScriptedTransport()
        self.app = wnacg_sync.App(
            self.tmp.name,
            transport=self.transport,
            now=lambda: self.clock["now"],
            backup_retention_days=0,
        )
        self.httpd = wnacg_sync.SyncHTTPServer(("127.0.0.1", 0), self.app)
        self.port = self.httpd.server_address[1]
        self.db = os.path.join(self.tmp.name, "sync.db")
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self._stop)

    def _stop(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(5)
        self.app.close()

    def _call(self, method, path, body=None, token=None, if_match=None):
        url = f"http://127.0.0.1:{self.port}{path}"
        data = None if body is None else json.dumps(body).encode("utf-8")
        request = urllib.request.Request(url, data=data, method=method)
        request.add_header("Accept", "application/json")
        if data is not None:
            request.add_header("Content-Type", "application/json")
        if token is not None:
            request.add_header("Authorization", f"Bearer {token}")
        if if_match is not None:
            request.add_header("If-Match", str(if_match))
        try:
            with urllib.request.urlopen(request, timeout=15) as response:
                raw = response.read()
                status = response.status
        except urllib.error.HTTPError as exc:
            try:
                raw = exc.read()
                status = exc.code
            finally:
                exc.close()
        return status, (json.loads(raw.decode("utf-8")) if raw else {})

    def _login(self, origin: str, name: str, cookie: str = SENTINEL) -> dict[str, Any]:
        self.transport.add(users_url(origin), 200, {}, logged_in_html(name))
        status, payload = self._call(
            "POST",
            "/v1/session",
            {"origin": origin, "cookie": cookie},
        )
        self.assertEqual(status, 200, payload)
        return payload

    def _seed_legacy_user(self, origin: str, nicename: str, created_at: int) -> str:
        uid = hashlib.sha256(f"{origin}\n{nicename}".encode()).hexdigest()
        with self.app.store._lock:
            self.app.store._conn.execute(
                "INSERT INTO users (sync_user_id, origin, nicename, created_at) VALUES (?, ?, ?, ?)",
                (uid, origin, nicename, created_at),
            )
        return uid

    def _seed_blob(self, uid: str, name: str, raw: bytes, updated_at: int) -> None:
        digest = hashlib.sha256(raw).hexdigest()
        outcome, _ = self.app.store.put_blob(uid, name, 0, raw, digest, updated_at)
        self.assertEqual(outcome, "ok")

    def test_official_mirror_switch_hits_populated_legacy_row_despite_empty_new_row(self) -> None:
        # Real-world production incident: legacy wnacg.site row has blobs,
        # while a newer empty 0-blob wnacg.buzz row already exists.
        site_uid = self._seed_legacy_user("https://www.wnacg.site", "alice", 1_700_000_000_000)
        buzz_empty_uid = self._seed_legacy_user(
            "https://www.wnacg.buzz", "alice", 1_700_000_100_000
        )
        self.assertNotEqual(site_uid, buzz_empty_uid)
        self._seed_blob(site_uid, "settings", b"legacy-settings-cipher", 1_700_000_050_000)
        self._seed_blob(site_uid, "shelf", b"legacy-shelf-cipher", 1_700_000_060_000)

        # Retired preset mirror user (wn01.cfd) also has blobs and an empty buzz row.
        retired_uid = self._seed_legacy_user("https://www.wn01.cfd", "bob", 1_700_000_000_000)
        self._seed_legacy_user("https://www.wnacg.buzz", "bob", 1_700_000_200_000)
        self._seed_blob(retired_uid, "lists", b"retired-lists-cipher", 1_700_000_070_000)

        alice_sess = self._login("https://www.wnacg.buzz", "alice")
        self.assertEqual(alice_sess["sync_user_id"], site_uid)
        status, settings_row = self._call("GET", "/v1/buckets/settings", token=alice_sess["token"])
        self.assertEqual(status, 200, settings_row)
        self.assertEqual(base64.b64decode(settings_row["ciphertext"]), b"legacy-settings-cipher")
        status, shelf_row = self._call("GET", "/v1/buckets/shelf", token=alice_sess["token"])
        self.assertEqual(status, 200, shelf_row)
        self.assertEqual(base64.b64decode(shelf_row["ciphertext"]), b"legacy-shelf-cipher")

        bob_sess = self._login("https://www.wnacg.buzz", "bob")
        self.assertEqual(bob_sess["sync_user_id"], retired_uid)
        status, lists_row = self._call("GET", "/v1/buckets/lists", token=bob_sess["token"])
        self.assertEqual(status, 200, lists_row)
        self.assertEqual(base64.b64decode(lists_row["ciphertext"]), b"retired-lists-cipher")

    def test_official_mirror_case_insensitive_nicename_compatibility(self) -> None:
        legacy_uid = self._seed_legacy_user("https://www.wnacg.site", "Alice", 1_700_000_000_000)
        self._seed_blob(legacy_uid, "themes", b"alice-theme-data", 1_700_000_010_000)

        sess = self._login("https://m.wnacg.buzz", "alice")
        self.assertEqual(sess["sync_user_id"], legacy_uid)
        status, row = self._call("GET", "/v1/buckets/themes", token=sess["token"])
        self.assertEqual(status, 200, row)
        self.assertEqual(base64.b64decode(row["ciphertext"]), b"alice-theme-data")

    def test_new_official_mirror_user_canonical_id_and_quota_reuse(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            transport = ScriptedTransport()
            app = wnacg_sync.App(
                td,
                transport=transport,
                now=lambda: 1_700_000_000,
                max_users=1,
                backup_retention_days=0,
            )
            try:
                for origin in (
                    "https://www.wnacg.buzz",
                    "https://www.wnacg.site",
                    "https://m.wnacg05.cc",
                ):
                    transport.add(users_url(origin), 200, {}, logged_in_html("Charlie"))
                first = app.open_session("https://www.wnacg.buzz", SENTINEL)
                expected_canonical = hashlib.sha256(b"wnacg-official\ncharlie").hexdigest()
                self.assertEqual(first["sync_user_id"], expected_canonical)
                raw = b"charlie-settings"
                outcome, _ = app.store.put_blob(
                    first["sync_user_id"],
                    "settings",
                    0,
                    raw,
                    hashlib.sha256(raw).hexdigest(),
                    1_700_000_001_000,
                )
                self.assertEqual(outcome, "ok")

                # Switching to other official mirrors reuses the same canonical row and quota slot.
                second = app.open_session("https://www.wnacg.site", SENTINEL)
                third = app.open_session("https://m.wnacg05.cc", SENTINEL)
                self.assertEqual(second["sync_user_id"], expected_canonical)
                self.assertEqual(third["sync_user_id"], expected_canonical)
                user_count = app.store._conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]
                self.assertEqual(user_count, 1)
                blob = app.store.get_blob(second["sync_user_id"], "settings")
                assert blob is not None
                self.assertEqual(blob["ciphertext"], raw)

                # A genuinely new user still hits max_users=1.
                transport.add(users_url("https://www.wnacg.buzz"), 200, {}, logged_in_html("dave"))
                with self.assertRaises(wnacg_sync.UserLimitError):
                    app.open_session("https://www.wnacg.buzz", SENTINEL)
            finally:
                app.close()

    def test_official_mirror_lookup_priority_blobs_history_and_earliest(self) -> None:
        store = self.app.store
        # 1) Most blobs wins; tie breaks by latest blobs.updated_at, then earliest users.created_at.
        u_one = self._seed_legacy_user("https://www.wn01.shop", "p1", 1000)
        u_two_old = self._seed_legacy_user("https://www.wnacg.site", "p1", 2000)
        u_two_new = self._seed_legacy_user("https://www.wnacg.buzz", "p1", 3000)
        self._seed_blob(u_one, "settings", b"one", 9000)
        self._seed_blob(u_two_old, "settings", b"old-1", 4000)
        self._seed_blob(u_two_old, "shelf", b"old-2", 5000)
        self._seed_blob(u_two_new, "settings", b"new-1", 4000)
        self._seed_blob(u_two_new, "shelf", b"new-2", 6000)
        self.assertEqual(store.ensure_user("https://www.wnacg.com", "p1", 10_000), u_two_new)

        # Tie on blob count & max updated_at -> earliest created_at wins.
        u_tie_early = self._seed_legacy_user("https://www.wn01.cfd", "p2", 1000)
        u_tie_late = self._seed_legacy_user("https://www.wnacg.site", "p2", 2000)
        self._seed_blob(u_tie_early, "settings", b"e", 5000)
        self._seed_blob(u_tie_late, "settings", b"l", 5000)
        self.assertEqual(store.ensure_user("https://www.wnacg.buzz", "p2", 10_000), u_tie_early)

        # 2) All blobs empty, one has blob_history -> latest history wins.
        u_empty = self._seed_legacy_user("https://www.wnacg.buzz", "p3", 1000)
        u_hist_old = self._seed_legacy_user("https://www.wnacg.site", "p3", 2000)
        u_hist_new = self._seed_legacy_user("https://www.wn07.ru", "p3", 3000)
        self._seed_blob(u_hist_old, "settings", b"h1", 2100)
        self.assertTrue(store.delete_blob(u_hist_old, "settings", 2200))
        self._seed_blob(u_hist_new, "settings", b"h2", 3100)
        self.assertTrue(store.delete_blob(u_hist_new, "settings", 3200))
        self.assertEqual(store.ensure_user("https://www.wnacg.buzz", "p3", 10_000), u_hist_new)
        self.assertNotEqual(u_empty, u_hist_new)

        # 3) Multiple empty rows (0 blobs, 0 history) -> earliest created_at reused, no new row.
        u_e1 = self._seed_legacy_user("https://www.cloudwn.shop", "p4", 1000)
        self._seed_legacy_user("https://www.wnmanga.shop", "p4", 2000)
        before = store._conn.execute(
            "SELECT COUNT(*) FROM users WHERE lower(trim(nicename)) = 'p4'"
        ).fetchone()[0]
        self.assertEqual(store.ensure_user("https://www.wnacg.buzz", "p4", 10_000), u_e1)
        after = store._conn.execute(
            "SELECT COUNT(*) FROM users WHERE lower(trim(nicename)) = 'p4'"
        ).fetchone()[0]
        self.assertEqual(before, after)

    def test_unofficial_origin_strictly_isolated_from_official_mirror_family(self) -> None:
        official_sess = self._login("https://www.wnacg.site", "alice")
        status, _ = self._call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"official-secret"),
            token=official_sess["token"],
            if_match=0,
        )
        self.assertEqual(status, 200)

        for third_party in (
            "https://evil.example",
            "https://other-site.example",
            "https://sub.wnacg.buzz",
            "https://wn01.evil.example",
            "https://wn09.xyz",
            "https://wn01.click",
            "https://www.wn01.click",
        ):
            evil_sess = self._login(third_party, "alice")
            expected_isolated = hashlib.sha256(f"{third_party}\nalice".encode()).hexdigest()
            self.assertEqual(evil_sess["sync_user_id"], expected_isolated)
            self.assertNotEqual(evil_sess["sync_user_id"], official_sess["sync_user_id"])
            status, payload = self._call(
                "GET", "/v1/buckets/settings", token=evil_sess["token"]
            )
            self.assertEqual(status, 404, (third_party, payload))

        # Conversely, a third-party user is never matched by an official mirror login.
        third_only = self._login("https://evil.example", "outsider")
        self._call(
            "PUT",
            "/v1/buckets/settings",
            bucket_body(b"outsider-data"),
            token=third_only["token"],
            if_match=0,
        )
        official_outsider = self._login("https://www.wnacg.buzz", "outsider")
        self.assertNotEqual(official_outsider["sync_user_id"], third_only["sync_user_id"])
        status, _ = self._call(
            "GET", "/v1/buckets/settings", token=official_outsider["token"]
        )
        self.assertEqual(status, 404)

    def test_canonical_mirror_hosts_matching_and_cli_validation(self) -> None:
        for origin in (
            "https://www.wnacg.buzz",
            "https://m.wnacg.buzz",
            "https://wnacg.buzz",
            "https://www.wnacg.site",
            "https://www.wnacg.com",
            "https://www.wnacg.org",
            "https://m.wnacg.ru",
            "https://wnacg.cc",
            "https://www.cloudwn.shop",
            "https://www.wnmanga.shop",
            "https://www.wnacg05.cc",
            "https://www.wn01.cfd",
            "https://www.wn01.shop",
            "https://www.wn07.ru",
            "https://www.wnacg01.link",
            "https://m.wnacg02.link",
        ):
            self.assertTrue(site_verify.is_official_wnacg_mirror_origin(origin), origin)

        for non_official in (
            "https://evil.example",
            "https://other-site.example",
            "https://sub.wnacg.buzz",
            "https://www.m.wnacg.buzz",
            "https://wn01.evil.example",
            "https://wn01.example",
            "https://wn09.xyz",
            "https://m.wn09.xyz",
            "https://wn01.click",
            "https://www.wn01.click",
            "https://wnacg00.cc",
            "http://www.wnacg.buzz",
            "https://www.wnacg.buzz:8443",
        ):
            self.assertFalse(
                site_verify.is_official_wnacg_mirror_origin(non_official), non_official
            )

        extra = site_verify.parse_canonical_mirror_hosts("extra-mirror.net,*.wnmirror.org")
        self.assertTrue(
            site_verify.is_official_wnacg_mirror_origin("https://extra-mirror.net", extra)
        )
        self.assertTrue(
            site_verify.is_official_wnacg_mirror_origin("https://www.wnmirror.org", extra)
        )
        self.assertFalse(
            site_verify.is_official_wnacg_mirror_origin("https://evil.example", extra)
        )

        # App respects canonical_mirror_hosts for cross-mirror continuity.
        with tempfile.TemporaryDirectory() as td:
            transport = ScriptedTransport()
            app = wnacg_sync.App(
                td,
                transport=transport,
                now=lambda: 1_700_000_000,
                canonical_mirror_hosts="extra-mirror.net,*.wnmirror.org",
                backup_retention_days=0,
            )
            try:
                transport.add(users_url("https://www.wnacg.buzz"), 200, {}, logged_in_html("eve"))
                transport.add(
                    users_url("https://www.wnmirror.org"), 200, {}, logged_in_html("eve")
                )
                s1 = app.open_session("https://www.wnacg.buzz", SENTINEL)
                s2 = app.open_session("https://www.wnmirror.org", SENTINEL)
                self.assertEqual(s1["sync_user_id"], s2["sync_user_id"])
            finally:
                app.close()

        # Invalid CLI/env value fails fast with exit code 2.
        rc = wnacg_sync.main(
            [
                "--host",
                "127.0.0.1",
                "--port",
                "9",
                "--data-dir",
                "unused",
                "--canonical-mirror-hosts",
                "https://bad.example",
            ]
        )
        self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
