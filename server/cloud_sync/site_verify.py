"""One-shot login check against a canonical https origin.

The Cookie header exists only for the outbound users.html request. Callers
must not store it, and this module never writes it to a log or a result.
"""

from __future__ import annotations

import base64
import http.client
import ipaddress
import re
import socket
import ssl
import time
import urllib.parse
from dataclasses import dataclass
from html.parser import HTMLParser

MAX_PAGE_BYTES = 1024 * 1024
MAX_REDIRECTS = 3
FETCH_TIMEOUT_SECONDS = 8.0

_CHALLENGE_MARKERS = (
    b"cf-browser-verification",
    b"/cdn-cgi/challenge-platform/",
    b"attention required! | cloudflare",
    b"just a moment...",
    b"checking your browser before accessing",
    b"_cf_chl_opt",
)

_GENERIC = {
    "会员中心",
    "會員中心",
    "用户中心",
    "用戶中心",
    "个人中心",
    "個人中心",
    "我的主页",
    "我的主頁",
    "我的收藏",
    "收藏夹",
    "收藏夾",
    "修改密码",
    "修改密碼",
    "修改昵称",
    "修改暱稱",
    "登录",
    "登入",
    "登錄",
    "注册",
    "註冊",
    "退出",
    "登出",
    "首页",
    "首頁",
    "返回首页",
    "返回首頁",
    "点击这里登录",
    "點擊這裡登錄",
    "點擊這裡登入",
    "会员登录",
    "會員登錄",
    "我的书架",
    "我的書架",
    "书架管理",
    "書架管理",
    "已登录用户",
}

_NICENAME_CLASSES = {
    "nikename_p",
    "nickname",
    "user_name",
    "username",
    "u_name",
}
_NAME_ANCESTORS = {
    "userinfo",
    "user-info",
    "user_info",
    "user_info_area",
    "userwrap",
    "user_mm",
    "uinfo",
}
_LOGOUT_TEXTS = {
    "退出",
    "登出",
    "退出登录",
    "退出登入",
    "退出登錄",
    "退出账号",
    "退出帳號",
    "退出賬號",
    "登出账号",
    "登出帳號",
    "登出賬號",
    "注销",
    "註銷",
    "安全退出",
}
_VOID = {
    "area",
    "base",
    "br",
    "col",
    "embed",
    "hr",
    "img",
    "input",
    "link",
    "meta",
    "source",
    "track",
    "wbr",
}
_WELCOME = re.compile(
    r"(?:欢迎回来|歡迎回來|欢迎您|歡迎您|您好)[：:，,\s]+([^\s<,，|()（）]{1,40})"
)
_LABEL = re.compile(
    r"(?:用户名|用戶名|昵称|暱稱|账号|帳號|賬號|会员名|會員名)[：:\s]+([^\s<,，|()（）]{1,40})"
)


class VerifyError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


@dataclass(frozen=True)
class Exchange:
    status: int
    headers: dict[str, str]
    body: bytes


@dataclass(frozen=True)
class VerifiedLogin:
    origin: str
    nicename: str


@dataclass(frozen=True)
class _Fetched:
    status: int
    headers: dict[str, str]
    body: bytes


def _remaining_timeout(deadline: float) -> float:
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("timeout")
    return remaining


def read_capped(read, limit: int, deadline: float | None = None, sock=None) -> bytes:
    """Read at most limit bytes. One extra byte distinguishes overflow."""
    chunks: list[bytes] = []
    left = limit + 1
    while left > 0:
        if deadline is not None:
            remaining = _remaining_timeout(deadline)
            if sock is not None:
                sock.settimeout(remaining)
        chunk = read(min(65536, left))
        if not chunk:
            break
        chunks.append(chunk)
        left -= len(chunk)
    data = b"".join(chunks)
    if len(data) > limit:
        raise VerifyError("upstream_too_large")
    return data


def parse_allowed_origins(raw: str | None) -> tuple[str, ...]:
    """Parse comma-separated hostnames or domain suffixes (.example.com / *.example.com)."""
    if raw is None:
        return ()
    if not isinstance(raw, str):
        raise ValueError("bad_allowed_origins")  # noqa: TRY004
    stripped = raw.strip()
    if stripped == "":
        return ()
    rules: list[str] = []
    for part in stripped.split(","):
        entry = part.strip().lower()
        if entry == "":
            raise ValueError("bad_allowed_origins")
        if any(ch.isspace() for ch in entry) or any(ch in entry for ch in "/\\:?#@"):
            raise ValueError("bad_allowed_origins")
        if entry.startswith("*."):
            suffix = entry[2:]
            if not suffix or "*" in suffix or suffix.startswith(".") or suffix.endswith(".") or ".." in suffix:
                raise ValueError("bad_allowed_origins")
            rules.append(f"*.{suffix}")
        elif entry.startswith("."):
            suffix = entry[1:]
            if not suffix or "*" in suffix or suffix.startswith(".") or suffix.endswith(".") or ".." in suffix:
                raise ValueError("bad_allowed_origins")
            rules.append(f".{suffix}")
        else:
            if "*" in entry or entry.startswith(".") or entry.endswith(".") or ".." in entry:
                raise ValueError("bad_allowed_origins")
            rules.append(entry)
    return tuple(rules)


def is_origin_allowed(origin: str, allowed_origins: tuple[str, ...] | None) -> bool:
    """Return True if origin matches the allowlist, or if no allowlist is configured."""
    if not allowed_origins:
        return True
    parts = urllib.parse.urlsplit(origin)
    host = (parts.hostname or "").lower()
    if not host:
        return False
    for rule in allowed_origins:
        if rule.startswith("*."):
            if host.endswith(rule[1:]):
                return True
        elif rule.startswith("."):
            if host == rule[1:] or host.endswith(rule):
                return True
        elif host == rule:
            return True
    return False


_OFFICIAL_MIRROR_APEX_HOSTS = frozenset(
    {
        "wnacg.buzz",
        "wnacg.site",
        "wnacg.com",
        "wnacg.org",
        "wnacg.ru",
        "wnacg.cc",
        "wnacg05.cc",
        "wn01.cfd",
        "wn01.shop",
        "wn07.ru",
        "cloudwn.shop",
        "wnmanga.shop",
        "wnacg01.link",
        "wnacg02.link",
    }
)


def parse_canonical_mirror_hosts(raw: str | None) -> tuple[str, ...]:
    """Parse comma-separated extra official mirror hostnames or suffixes (*.suffix / .suffix)."""
    try:
        return parse_allowed_origins(raw)
    except ValueError as exc:
        raise ValueError("bad_canonical_mirror_hosts") from exc


def is_official_wnacg_mirror_origin(
    origin: object,
    extra_mirror_hosts: tuple[str, ...] | None = None,
) -> bool:
    """Return True if origin is a canonical https origin in the official wnacg mirror family."""
    if not isinstance(origin, str):
        return False
    trimmed = origin.strip()
    if trimmed == "" or any(ch.isspace() for ch in trimmed) or "\\" in trimmed:
        return False
    parts = urllib.parse.urlsplit(trimmed)
    if parts.scheme != "https" or not parts.hostname:
        return False
    if parts.username or parts.password or parts.query or parts.fragment:
        return False
    if parts.path not in ("", "/"):
        return False
    try:
        port = parts.port
    except ValueError:
        return False
    if port is not None and port != 443:
        return False
    host = parts.hostname.lower()
    canonical = f"https://{host}"
    if extra_mirror_hosts and is_origin_allowed(canonical, extra_mirror_hosts):
        return True
    base = host
    if base.startswith("www."):
        base = base[4:]
    elif base.startswith("m."):
        base = base[2:]
    return base in _OFFICIAL_MIRROR_APEX_HOSTS


def parse_origin(raw: object, allowed_origins: tuple[str, ...] | None = None) -> str:
    """Return a canonical https origin, or raise VerifyError('bad_origin' / 'origin_not_allowed')."""
    if not isinstance(raw, str):
        raise VerifyError("bad_origin")
    trimmed = raw.strip()
    if trimmed == "" or any(ch.isspace() for ch in trimmed) or "\\" in trimmed:
        raise VerifyError("bad_origin")
    parts = urllib.parse.urlsplit(trimmed)
    if parts.scheme != "https" or not parts.hostname:
        raise VerifyError("bad_origin")
    if parts.username or parts.password or parts.query or parts.fragment:
        raise VerifyError("bad_origin")
    if parts.path not in ("", "/"):
        raise VerifyError("bad_origin")
    host = parts.hostname
    if ":" in host:
        host = f"[{host}]"
    try:
        port = parts.port
    except ValueError as exc:
        raise VerifyError("bad_origin") from exc
    if port is not None and port != 443:
        raise VerifyError("bad_origin")
    canonical = f"https://{host}"
    if allowed_origins and not is_origin_allowed(canonical, allowed_origins):
        raise VerifyError("origin_not_allowed")
    return canonical


def origin_key(url: str) -> tuple[str, str, int]:
    parts = urllib.parse.urlsplit(url)
    port = parts.port
    if port is None:
        port = 443 if parts.scheme == "https" else 80
    return (parts.scheme, (parts.hostname or "").lower(), port)


def parse_verify_proxy(raw: object) -> str | None:
    """Normalize an operator HTTP proxy, or None when unset.

    This value comes from WNACG_SYNC_VERIFY_PROXY, never from a client request.
    Loopback is allowed: the local proxy listens there. A blank value means a
    direct connection.
    """
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise ValueError("bad proxy")  # noqa: TRY004
    text = raw.strip()
    if text == "":
        return None
    if any(ch.isspace() for ch in text) or "\\" in text:
        raise ValueError("bad proxy")
    parts = urllib.parse.urlsplit(text)
    if parts.scheme != "http" or not parts.hostname:
        raise ValueError("bad proxy")
    if parts.query or parts.fragment or parts.path not in ("", "/"):
        raise ValueError("bad proxy")
    try:
        port = parts.port or 80
    except ValueError as exc:
        raise ValueError("bad proxy") from exc
    if port < 1 or port > 65535:
        raise ValueError("bad proxy")
    host = parts.hostname
    display = f"[{host}]" if ":" in host else host
    auth = ""
    if parts.username is not None:
        try:
            f"{parts.username}:{parts.password or ''}".encode("ascii")
        except UnicodeEncodeError as exc:
            raise ValueError("bad proxy") from exc
        user = urllib.parse.quote(parts.username, safe="")
        if parts.password is not None:
            auth = user + ":" + urllib.parse.quote(parts.password, safe="") + "@"
        else:
            auth = user + "@"
    return f"http://{auth}{display}:{port}"


def open_http_tunnel(
    proxy_url: str,
    host: str,
    port: int,
    timeout: float,
    deadline: float | None = None,
) -> socket.socket:
    """Open a CONNECT tunnel. The cookie is not sent on this hop."""
    parts = urllib.parse.urlsplit(proxy_url)
    if parts.scheme != "http" or not parts.hostname:
        raise OSError("bad proxy")
    effective_deadline = time.monotonic() + float(timeout) if deadline is None else deadline
    try:
        sock = socket.create_connection(
            (parts.hostname, parts.port or 80),
            _remaining_timeout(effective_deadline),
        )
    except TimeoutError as exc:
        raise TimeoutError("proxy") from exc
    try:
        sock.settimeout(_remaining_timeout(effective_deadline))
        target = _authority(host, port)
        lines = [f"CONNECT {target} HTTP/1.1", f"Host: {target}"]
        if parts.username is not None:
            token = base64.b64encode(
                f"{parts.username}:{parts.password or ''}".encode("ascii")
            ).decode("ascii")
            lines.append(f"Proxy-Authorization: Basic {token}")
        sock.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("ascii"))
        head = _read_until(sock, b"\r\n\r\n", 8192, deadline=effective_deadline)
        if _proxy_status(head) != 200:
            raise OSError("proxy rejected tunnel")
        return sock
    except Exception:
        sock.close()
        raise


def _authority(host: str, port: int) -> str:
    bare = host.strip("[]")
    if ":" in bare:
        return f"[{bare}]:{port}"
    return f"{bare}:{port}"


def _read_until(
    sock: socket.socket,
    marker: bytes,
    limit: int,
    deadline: float | None = None,
) -> bytes:
    data = b""
    while marker not in data:
        if len(data) >= limit:
            raise OSError("proxy response too large")
        if deadline is not None:
            sock.settimeout(_remaining_timeout(deadline))
        chunk = sock.recv(min(1024, limit - len(data)))
        if not chunk:
            raise OSError("proxy closed")
        data += chunk
    head, extra = data.split(marker, 1)
    if extra:
        raise OSError("proxy response too large")
    return head + marker


def _proxy_status(head: bytes) -> int:
    line = head.split(b"\r\n", 1)[0]
    parts = line.split()
    if len(parts) < 2 or not parts[1].isdigit():
        raise OSError("proxy bad status")
    return int(parts[1])


def verify_login(
    origin: object,
    cookie: object,
    transport,
    timeout: float = FETCH_TIMEOUT_SECONDS,
    max_bytes: int = MAX_PAGE_BYTES,
    allowed_origins: tuple[str, ...] | None = None,
) -> VerifiedLogin:
    canonical = parse_origin(origin, allowed_origins=allowed_origins)
    if not isinstance(cookie, str) or cookie.strip() == "":
        raise VerifyError("cookie_missing")
    try:
        fetched = fetch_users_page(canonical, cookie, transport, timeout, max_bytes)
    finally:
        # Drop the only local copy before parsing or returning.
        cookie = ""
        del cookie
    return _interpret(canonical, fetched)


def fetch_users_page(origin, cookie, transport, timeout, max_bytes) -> _Fetched:
    url = origin.rstrip("/") + "/users.html"
    seen: set[str] = set()
    deadline = time.monotonic() + float(timeout)
    for hop in range(MAX_REDIRECTS + 1):
        if url in seen:
            raise VerifyError("redirect_rejected")
        seen.add(url)
        if hop == 0:
            hop_timeout = timeout
        else:
            hop_timeout = deadline - time.monotonic()
            if hop_timeout <= 0:
                raise VerifyError("timeout")
        try:
            exchange = transport.exchange(url, cookie, hop_timeout)
        except TimeoutError:
            raise VerifyError("timeout")
        except VerifyError:
            raise
        except OSError:
            raise VerifyError("upstream")
        headers = {str(key).lower(): str(value) for key, value in exchange.headers.items()}
        status = int(exchange.status)
        if 300 <= status < 400:
            if hop == MAX_REDIRECTS:
                raise VerifyError("redirect_rejected")
            location = headers.get("location", "").strip()
            if location == "":
                raise VerifyError("redirect_rejected")
            nxt = urllib.parse.urljoin(url, location)
            nxt = urllib.parse.urldefrag(nxt).url
            parts = urllib.parse.urlsplit(nxt)
            if parts.scheme != "https" or origin_key(nxt) != origin_key(origin):
                raise VerifyError("cross_origin")
            url = nxt
            continue
        body = exchange.body if isinstance(exchange.body, bytes) else bytes(exchange.body)
        if len(body) > max_bytes:
            raise VerifyError("upstream_too_large")
        return _Fetched(status, headers, body)
    raise VerifyError("redirect_rejected")


def _reject_private_host(hostname: str, port: int) -> list[tuple[int, str, int]]:
    """Block SSRF to loopback, private, link-local, multicast, or reserved IPs.

    Returns the list of validated public (family, ip, port) endpoints so
    callers can dial a resolved address directly without a second DNS lookup.
    """
    host = hostname.strip("[]")
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        except OSError as exc:
            raise VerifyError("upstream") from exc
        if not infos:
            raise VerifyError("upstream")
        endpoints: list[tuple[int, str, int]] = []
        seen: set[tuple[int, str, int]] = set()
        for info in infos:
            addr = ipaddress.ip_address(info[4][0])
            if _is_blocked_ip(addr):
                raise VerifyError("bad_origin")
            endpoint = (info[0], str(addr), port)
            if endpoint not in seen:
                seen.add(endpoint)
                endpoints.append(endpoint)
        return endpoints
    if _is_blocked_ip(ip):
        raise VerifyError("bad_origin")
    family = socket.AF_INET6 if isinstance(ip, ipaddress.IPv6Address) else socket.AF_INET
    return [(family, str(ip), port)]


def _is_blocked_ip(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return (
        not ip.is_global
        or ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_multicast
        or ip.is_reserved
        or ip.is_unspecified
    )


_LAN_V4 = (
    ipaddress.ip_network("0.0.0.0/8"),
    ipaddress.ip_network("10.0.0.0/8"),
    ipaddress.ip_network("100.64.0.0/10"),
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("169.254.0.0/16"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.168.0.0/16"),
    ipaddress.ip_network("240.0.0.0/4"),
)
_LAN_V6 = (
    ipaddress.ip_network("::1/128"),
    ipaddress.ip_network("fc00::/7"),
    ipaddress.ip_network("fe80::/10"),
)


def _is_lan_ip(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    """Addresses a proxy must not be given a chance to dial."""
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    if ip.is_loopback or ip.is_link_local or ip.is_unspecified or ip.is_multicast:
        return True
    nets = _LAN_V4 if isinstance(ip, ipaddress.IPv4Address) else _LAN_V6
    return any(ip in net for net in nets)


def assert_proxy_hostname(hostname: str, port: int) -> None:
    """Allow a hostname through the operator proxy, or raise bad_origin.

    The CONNECT line keeps the hostname so the local proxy can route on it.
    A literal private address is rejected. A name is rejected when any answer
    is loopback, link-local, or LAN, and also when none of the answers is a
    public address. A non-routable special answer, such as 2001::/23 beside a
    public A record, does not by itself block the name.
    """
    host = hostname.strip("[]")
    try:
        literal = ipaddress.ip_address(host)
    except ValueError:
        literal = None
    if literal is not None:
        if _is_blocked_ip(literal):
            raise VerifyError("bad_origin")
        return
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise VerifyError("upstream") from exc
    if not infos:
        raise VerifyError("upstream")
    saw_public = False
    for info in infos:
        addr = ipaddress.ip_address(info[4][0])
        if _is_lan_ip(addr):
            raise VerifyError("bad_origin")
        if not _is_blocked_ip(addr):
            saw_public = True
    if not saw_public:
        raise VerifyError("bad_origin")


class HttpsTransport:
    """Production fetch. The cookie is a request header and is not retained.

    proxy is an operator HTTP proxy such as http://127.0.0.1:8080. It is not
    taken from the client. The tunnel target is a public address only.
    """

    def __init__(self, proxy: str | None = None) -> None:
        self.proxy = parse_verify_proxy(proxy)

    def exchange(self, url: str, cookie: str, timeout: float) -> Exchange:
        parts = urllib.parse.urlsplit(url)
        if parts.scheme != "https" or not parts.hostname:
            raise VerifyError("cross_origin")
        port = parts.port or 443
        deadline = time.monotonic() + float(timeout)
        conn = None
        try:
            conn = self._connection(parts.hostname, port, timeout, deadline=deadline)
            path = parts.path or "/"
            if parts.query:
                path = f"{path}?{parts.query}"
            if conn.sock is not None:
                conn.sock.settimeout(_remaining_timeout(deadline))
            conn.request(
                "GET",
                path,
                headers={
                    "Accept": "text/html,application/xhtml+xml",
                    "User-Agent": "wnacg-sync",
                    "Cache-Control": "no-store",
                    "Cookie": cookie,
                },
            )
            if conn.sock is not None:
                conn.sock.settimeout(_remaining_timeout(deadline))
            resp = conn.getresponse()
            headers = {key.lower(): value for key, value in resp.getheaders()}
            status = resp.status
            read_fn = getattr(resp, "read1", resp.read)
            if 300 <= status < 400:
                try:
                    read_capped(read_fn, 65536, deadline=deadline, sock=conn.sock)
                except VerifyError:
                    pass
                return Exchange(status, headers, b"")
            body = read_capped(read_fn, MAX_PAGE_BYTES, deadline=deadline, sock=conn.sock)
            return Exchange(status, headers, body)
        except TimeoutError as exc:
            raise TimeoutError(str(exc.__class__.__name__)) from None
        finally:
            if conn is not None:
                conn.close()

    def _connection(self, host: str, port: int, timeout: float, deadline: float | None = None):
        effective_deadline = time.monotonic() + float(timeout) if deadline is None else deadline
        if self.proxy is None:
            endpoints = _reject_private_host(host, port)
            return self._open_direct(host, endpoints, port, timeout, deadline=effective_deadline)
        assert_proxy_hostname(host, port)
        return self._open_tunneled(host, host, port, timeout, deadline=effective_deadline)

    def _open_direct(
        self,
        host: str,
        endpoints: list[tuple[int, str, int]],
        port: int,
        timeout: float,
        deadline: float | None = None,
    ):
        effective_deadline = time.monotonic() + float(timeout) if deadline is None else deadline
        sock = self._dial_pinned(endpoints, timeout, deadline=effective_deadline)
        try:
            sock.settimeout(_remaining_timeout(effective_deadline))
            tls = self._wrap_tls(sock, host)
        except Exception:
            sock.close()
            raise
        remaining = _remaining_timeout(effective_deadline)
        conn = http.client.HTTPSConnection(host, port, timeout=remaining)
        conn.sock = tls
        return conn

    def _dial_pinned(
        self,
        endpoints: list[tuple[int, str, int]],
        timeout: float,
        deadline: float | None = None,
    ) -> socket.socket:
        effective_deadline = time.monotonic() + float(timeout) if deadline is None else deadline
        last_error: OSError | None = None
        for family, ip, ep_port in endpoints:
            remaining = _remaining_timeout(effective_deadline)
            sock = socket.socket(family, socket.SOCK_STREAM)
            try:
                sock.settimeout(remaining)
                sock.connect((ip, ep_port))
                return sock
            except OSError as exc:
                sock.close()
                last_error = exc
        assert last_error is not None
        raise last_error

    def _open_tunneled(
        self,
        host: str,
        target: str,
        port: int,
        timeout: float,
        deadline: float | None = None,
    ):
        effective_deadline = time.monotonic() + float(timeout) if deadline is None else deadline
        proxy = self.proxy
        if proxy is None:
            raise RuntimeError("proxy required for tunneled connection")
        sock = open_http_tunnel(proxy, target, port, timeout, deadline=effective_deadline)
        try:
            sock.settimeout(_remaining_timeout(effective_deadline))
            tls = self._wrap_tls(sock, host)
        except Exception:
            sock.close()
            raise
        remaining = _remaining_timeout(effective_deadline)
        conn = http.client.HTTPSConnection(host, port, timeout=remaining)
        conn.sock = tls
        return conn

    def _wrap_tls(self, sock: socket.socket, host: str):
        context = ssl.create_default_context()
        return context.wrap_socket(sock, server_hostname=host.strip("[]"))


def _interpret(origin: str, fetched: _Fetched) -> VerifiedLogin:
    if _header_challenge(fetched.headers):
        raise VerifyError("cloudflare")
    signals = _parse_html(fetched.body, origin)
    if _body_challenge(fetched.body) and not signals.login_form:
        raise VerifyError("cloudflare")
    if _meta_cross_origin(origin, fetched.body):
        raise VerifyError("cross_origin")
    if fetched.status == 429:
        raise VerifyError("cloudflare")
    if fetched.status == 403 and not signals.login_form:
        raise VerifyError("cloudflare")
    if 500 <= fetched.status < 600:
        raise VerifyError("upstream")
    if fetched.status != 200:
        raise VerifyError("not_logged_in")
    if signals.nicename:
        return VerifiedLogin(origin, signals.nicename)
    raise VerifyError("not_logged_in")


def _header_challenge(headers: dict[str, str]) -> bool:
    for key, value in headers.items():
        name = key.lower()
        lowered = value.lower()
        if name in ("cf-mitigated", "cf-chl-bypass") or name.startswith("cf-challenge"):
            return True
        if name.startswith("cf-") and "challenge" in lowered:
            return True
    return False


def _body_challenge(body: bytes) -> bool:
    lowered = body.lower()
    return any(marker in lowered for marker in _CHALLENGE_MARKERS)


def _meta_cross_origin(origin: str, body: bytes) -> bool:
    text = body.decode("utf-8", "replace")
    if "refresh" not in text.lower():
        return False
    for match in re.finditer(r"<meta\b[^>]*>", text, flags=re.IGNORECASE):
        tag = match.group(0)
        if not re.search(r"http-equiv\s*=\s*['\"]?\s*refresh", tag, flags=re.IGNORECASE):
            continue
        quoted = re.search(r"content\s*=\s*(['\"])(.*?)\1", tag, flags=re.IGNORECASE)
        if quoted:
            raw = quoted.group(2)
        else:
            bare = re.search(r"content\s*=\s*([^\s>]+)", tag, flags=re.IGNORECASE)
            raw = bare.group(1) if bare else ""
        found = re.search(r"url\s*=\s*['\"]?([^'\"\s>]+)", raw, flags=re.IGNORECASE)
        if not found:
            continue
        absolute = urllib.parse.urljoin(origin + "/", found.group(1))
        parts = urllib.parse.urlsplit(absolute)
        if parts.scheme != "https" or origin_key(absolute) != origin_key(origin):
            return True
    return False


@dataclass
class _Signals:
    nicename: str | None = None
    logout: bool = False
    login_form: bool = False


class _PageParser(HTMLParser):
    def __init__(self, origin: str) -> None:
        super().__init__(convert_charrefs=True)
        self.origin = origin
        self.signals = _Signals()
        self._stack: list[dict] = []
        self._text: list[str] = []
        self._capture_depth: int | None = None
        self._capture: list[str] = []
        self._anchor: dict | None = None
        self._form: dict | None = None
        self._skip_depth: int | None = None
        self._anchors: list[dict] = []

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag.lower() not in _VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        tag = tag.lower()
        if tag in _VOID or not self._stack:
            return
        if self._skip_depth is not None:
            if len(self._stack) < self._skip_depth:
                return
            if len(self._stack) == self._skip_depth and tag in ("script", "style"):
                self._skip_depth = None
                self._stack.pop()
            elif len(self._stack) > self._skip_depth:
                self._stack.pop()
            return
        if tag == "a" and self._anchor is not None:
            self._finish_anchor()
            self._anchor = None
        if tag == "form" and self._form is not None:
            form = self._form
            self._form = None
            if form["password"] and ("login" in form["action"] or form["user"]):
                self.signals.login_form = True
        if self._capture_depth is not None and len(self._stack) == self._capture_depth:
            self._take_capture()
        self._stack.pop()

    def handle_data(self, data):
        if self._skip_depth is not None:
            return
        self._text.append(data)
        if self._capture_depth is not None:
            self._capture.append(data)
        if self._anchor is not None:
            self._anchor["text"].append(data)

    def close(self):
        super().close()
        if self._capture_depth is not None:
            self._take_capture()
        if self.signals.nicename is None:
            self.signals.nicename = self._nicename_from_text() or self._nicename_from_links()

    def _note_input(self, attr: dict) -> None:
        form = self._form
        if form is None:
            return
        name = attr.get("name", "").lower()
        kind = attr.get("type", "").lower()
        if kind == "password" or "pass" in name:
            form["password"] = True
        if any(part in name for part in ("login", "user", "account", "name")):
            form["user"] = True

    def handle_starttag(self, tag, attrs):
        tag = tag.lower()
        attr = {str(key).lower(): (value or "") for key, value in attrs if key}
        classes = [part for part in attr.get("class", "").split() if part]
        if tag in _VOID:
            if tag == "input" and self._form is not None:
                self._note_input(attr)
            return
        node = {"tag": tag, "classes": classes, "id": attr.get("id", "")}
        self._stack.append(node)
        if tag in ("script", "style"):
            if self._skip_depth is None:
                self._skip_depth = len(self._stack)
            return
        if self._skip_depth is not None:
            return
        if tag == "form":
            self._form = {
                "action": attr.get("action", "").lower(),
                "password": False,
                "user": False,
            }
        elif tag == "a":
            self._anchor = {
                "href": attr.get("href", ""),
                "onclick": attr.get("onclick", ""),
                "classes": classes,
                "text": [],
            }
        if (
            self.signals.nicename is None
            and self._capture_depth is None
            and self._matches_nicename(node)
        ):
            self._capture_depth = len(self._stack)
            self._capture = []

    def _matches_nicename(self, node: dict) -> bool:
        classes = {item.lower() for item in node["classes"]}
        if node["id"].lower() == "username" or classes & _NICENAME_CLASSES:
            return True
        if "name" in classes:
            for ancestor in self._stack[:-1]:
                ancestor_classes = {item.lower() for item in ancestor["classes"]}
                if ancestor_classes & _NAME_ANCESTORS:
                    return True
        return False

    def _take_capture(self) -> None:
        text = _clean("".join(self._capture))
        self._capture_depth = None
        self._capture = []
        accepted = _accept_name(text)
        if accepted and self.signals.nicename is None:
            self.signals.nicename = accepted

    def _finish_anchor(self) -> None:
        anchor = self._anchor
        if anchor is None:
            return
        href = anchor["href"]
        onclick = anchor["onclick"]
        classes = anchor["classes"]
        text = _clean("".join(anchor["text"]))
        record = {"href": href, "text": text}
        self._anchors.append(record)
        if not _href_allowed(self.origin, href):
            return
        if _onclick_foreign(self.origin, onclick):
            return
        href_l = href.lower()
        onclick_l = onclick.lower()
        class_l = {item.lower() for item in classes}
        interactive = href.strip() != "" or onclick.strip() != ""
        href_logout = any(
            part in href_l
            for part in ("users-logout", "users_logout", "/logout", "logout.html", "act=logout")
        )
        click_logout = any(
            part in onclick_l for part in ("users-logout", "users_logout", "act=logout")
        )
        class_logout = ("logoutbtn" in class_l) and interactive and "login" not in href_l
        text_logout = text in _LOGOUT_TEXTS and interactive
        if href_logout or click_logout or class_logout or text_logout:
            self.signals.logout = True

    def _nicename_from_text(self) -> str | None:
        text = _clean("".join(self._text))
        for pattern in (_WELCOME, _LABEL):
            match = pattern.search(text)
            if not match:
                continue
            accepted = _accept_name(match.group(1))
            if accepted:
                return accepted
        return None

    def _nicename_from_links(self) -> str | None:
        for anchor in self._anchors:
            href = anchor["href"]
            if not _href_allowed(self.origin, href):
                continue
            absolute = urllib.parse.urljoin(self.origin + "/", href.strip() or "/")
            path = urllib.parse.urlsplit(absolute).path.lower()
            if "users.html" not in path and "users-index" not in path:
                continue
            accepted = _accept_name(anchor["text"])
            if accepted:
                return accepted
        return None


def _parse_html(body: bytes, origin: str) -> _Signals:
    parser = _PageParser(origin)
    parser.feed(body.decode("utf-8", "replace"))
    parser.close()
    return parser.signals


def _accept_name(text: str) -> str | None:
    cleaned = _clean(text)
    if cleaned == "" or cleaned in _GENERIC or len(cleaned) > 80:
        return None
    return cleaned


def _clean(value: str) -> str:
    return re.sub(r"\s+", " ", value).strip()


def _href_allowed(origin: str, href: str) -> bool:
    raw = href.strip()
    if raw == "" or raw.startswith("#") or raw.lower().startswith("javascript:"):
        return True
    absolute = urllib.parse.urljoin(origin + "/", raw)
    return origin_key(absolute) == origin_key(origin)


def _onclick_foreign(origin: str, onclick: str) -> bool:
    for match in re.findall(r"https?://[^\s'\"`<>)]+", onclick, flags=re.IGNORECASE):
        if origin_key(match) != origin_key(origin):
            return True
    return False
