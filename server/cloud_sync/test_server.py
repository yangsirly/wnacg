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
from unittest import mock
import urllib.error
import urllib.request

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
        self.routes = {}
        self.calls = []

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

    def call(self, method, path, body=None, token=None, if_match=None, timeout=30):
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
            names = [row[0] for row in tables]
            self.assertEqual(names, ["blobs", "pair_codes", "tokens", "users"])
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

        guesses = []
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
            raw = f"cipher-{name}".encode("utf-8")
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
            self.assertEqual(base64.b64decode(saved["ciphertext"]), raw)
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
        self.assertEqual(status, 200, None if status == 200 else payload)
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
        self.assertEqual(status, 200, None if status == 200 else payload)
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

    def test_logout_only_page_uses_fallback_name(self) -> None:
        payload = self.login(html="<html><body><a href=\"/users-logout\">退出</a></body></html>")
        self.assertEqual(payload["nicename"], "已登录用户")
        self.assert_secret_absent(SENTINEL, payload["token"])


class HelperTest(unittest.TestCase):
    def test_read_capped_and_origin(self) -> None:
        exact = site_verify.read_capped(io.BytesIO(b"abc").read, 3)
        self.assertEqual(exact, b"abc")
        with self.assertRaises(site_verify.VerifyError) as raised:
            site_verify.read_capped(io.BytesIO(b"abcd").read, 3)
        self.assertEqual(raised.exception.code, "upstream_too_large")
        self.assertEqual(site_verify.parse_origin("https://Example.COM:443/"), "https://example.com")
        with self.assertRaises(site_verify.VerifyError):
            site_verify.parse_origin("https://example.com/users.html")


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
        self.assertIn("WNACG_SYNC_VERIFY_PROXY", readme)
        self.assertIn("CONNECT", readme)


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
        box = {"connect": b"", "request": b"", "accepted": 0}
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

        box = {"connect": b"", "request": b"", "accepted": 0}
        port, thread, server = _proxy_server(box, "ok")
        transport = site_verify.HttpsTransport(f"http://127.0.0.1:{port}")
        try:
            with mock.patch("site_verify.socket.getaddrinfo", _public_and_lan):
                with self.assertRaises(site_verify.VerifyError) as blocked:
                    transport.exchange("https://example.com/users.html", PROXY_COOKIE, 1)
        finally:
            server.close()
            thread.join(2)
        self.assertEqual(blocked.exception.code, "bad_origin")
        self.assertEqual(box["accepted"], 0)

    def test_proxy_reject_and_ssrf_hide_secrets(self) -> None:
        box = {"connect": b"", "request": b"", "accepted": 0}
        port, thread, server = _proxy_server(box, "reject")
        transport = site_verify.HttpsTransport(f"http://user:supersecret@127.0.0.1:{port}")
        try:
            with mock.patch("site_verify.socket.getaddrinfo", _public_and_special):
                with self.assertRaises(OSError) as raised:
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


if __name__ == "__main__":
    unittest.main()
