# wnacg 云同步服务

这台开发机没有 Go，也没有 Rust。服务端用 Python 3.12 标准库，不安装第三方包。`your-sync-server` 上的系统 `python3` 是 3.12.3，自带 `sqlite3`。不需要交叉编译，把下面两个文件拷到服务器即可：

- `wnacg_sync.py`
- `site_verify.py`

进程只听 `127.0.0.1:8787`。官网 Cookie 只在 `POST /v1/session` 里用一次，向 `{origin}/users.html` 确认登录，然后丢掉。库里只存 Sync Token 的 SHA-256。表是 `users`、`tokens`、`blobs`、`pair_codes`，没有 cookie 列，也没有 password 列。

普通桶密文上限是 2MB 再加 64KB，`history` 是 4MB 再加 64KB。多出来的 64KB 用来装下客户端在明文上限处生成的 gzip 信封。再大返回 413。修订号用 `If-Match`，不一致返回 409，正文是云端当前的 `rev`、`ciphertext`、`sha256`、`updated_at`（毫秒）。

## 本机测试

在仓库根目录：

```
python -m unittest discover -s server/cloud_sync -v
```

## root 一次性部署

```
install -d -o root -g root -m 0755 /opt/wnacg-sync
install -m 0644 wnacg_sync.py site_verify.py /opt/wnacg-sync/
id wnacg-sync >/dev/null 2>&1 || useradd --system --home /var/lib/wnacg-sync --shell /usr/sbin/nologin wnacg-sync
install -d -o wnacg-sync -g wnacg-sync -m 0700 /var/lib/wnacg-sync
install -m 0644 wnacg-sync.service /etc/systemd/system/wnacg-sync.service
systemctl daemon-reload
systemctl enable --now wnacg-sync.service
curl -fsS http://127.0.0.1:8787/healthz
```

`curl` 应返回 `{"ok":true}`。数据文件是 `/var/lib/wnacg-sync/sync.db`，目录保持 `0700`。单元里已经写了 `MemoryMax=128M` 和 `Nice=10`，并用独立用户 `wnacg-sync`。

登录校验可以走本机 HTTP 代理。单元里的 `# Environment=WNACG_SYNC_VERIFY_PROXY=http://127.0.0.1:8080` 默认注释，取消注释后只作用于 `POST /v1/session` 那一次 `{origin}/users.html` 请求，方式是 HTTP CONNECT。Cookie 在 TLS 里面，不写进代理的 CONNECT 请求，也不入库、不进日志。目标 origin 仍须是规范 `https://`。字面内网、回环地址仍然拒绝。解析结果里只要有局域网或回环地址也拒绝。检查通过后，CONNECT 仍用原来的主机名，本机代理才能按域名选路。代理地址只读这个环境变量，请求体改不了它。留空则直连。这里要填 HTTP 代理，不能填 SOCKS。

更新代码时覆盖 `/opt/wnacg-sync` 里的两个 py 文件，然后 `systemctl restart wnacg-sync`。

## 反代

443 交给 Caddy 或 nginx，只转发 `/healthz` 和 `/v1/` 到 `127.0.0.1:8787`。示例见 `Caddyfile.example` 和 `nginx.conf.example`。不要记录请求体，不要把浏览器 Cookie 头转给同步进程。`nginx.conf.example` 会在 `/v1/` 传递 `X-Real-IP` 和 `X-Forwarded-For`，Caddy 会自动设置 `X-Forwarded-For`。

配对认领的按 IP 限流通过 `WNACG_SYNC_TRUSTED_PROXIES`（或命令行 `--trusted-proxies`）识别反代来源，默认信任本机回环 `127.0.0.1,::1`，支持逗号分隔的 IP 或 CIDR；设为空字符串则忽略转发头、直接使用对端地址。只有对端属于受信任反代时才会从右向左读取 `X-Forwarded-For` 中第一个非受信任代理地址（否则回退到 `X-Real-IP` 和对端地址）。启动时若配置了非法 IP/CIDR，进程会以退出码 `2` 立即退出。

配对短码 6 位、5 分钟、用一次。同一账号 10 分钟内最多发 5 个短码，每个 Token 10 分钟内最多试 10 次认领。认领方必须先用自己的官网登录换成 Sync Token，成功后这个 Token 并到发码设备的 `sync_user_id`。
