# wnacg 云同步服务

这台开发机没有 Go，也没有 Rust。服务端用 Python 3.12 标准库，不安装第三方包。`your-sync-server` 上的系统 `python3` 是 3.12.3，自带 `sqlite3`。不需要交叉编译，把下面两个文件拷到服务器即可：

- `wnacg_sync.py`
- `site_verify.py`

进程只听 `127.0.0.1:8787`。官网 Cookie 只在 `POST /v1/session` 里用一次，向 `{origin}/users.html` 确认登录，然后丢掉。库里只存 Sync Token 的 SHA-256。表是 `users`、`tokens`、`blobs`、`blob_history`、`pair_codes`，没有 cookie 列，也没有 password 列。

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

存储与登录防护可通过以下环境变量或命令行参数调整（非法值启动时返回退出码 `2`）：

- `WNACG_SYNC_ALLOWED_ORIGINS`（`--allowed-origins`）：逗号分隔的允许登录来源域名或后缀（例如 `wnacg.com,*.wnacg.com` 或 `.wnacg.com`），不在白名单内的 `POST /v1/session` 会在发起上游请求前返回 `403`（`origin_not_allowed`）。留空则允许任意规范公网 HTTPS 来源。
- `WNACG_SYNC_CANONICAL_MIRROR_HOSTS`（`--canonical-mirror-hosts`）：可选，逗号分隔的额外官方同族镜像域名或后缀（`*.suffix` / `.suffix`），用于追加到内置官方 wnacg 镜像族归一化规则中（内置已默认覆盖当前与历史官方预设镜像及其 `www.`/`m.` 子域；非官方/第三方域名始终按精确 `origin` 严格隔离）。
- `WNACG_SYNC_MAX_DB_BYTES`（`--max-db-bytes`）：全局密文存储配额（默认 `536870912`，即 512 MiB；`0` 表示不限制），同时设置 SQLite `PRAGMA max_page_count`。超出配额的写入返回 `507`（`storage_quota_exceeded`），但覆盖已有桶且净体积不增加时仍允许更新或缩容。
- `WNACG_SYNC_MAX_USERS`（`--max-users`）：最大同步账号数上限（默认 `1000`；`0` 表示不限制），达到上限后新账号登录返回 `503`（`user_limit_reached`），已有账号不受影响。
- `WNACG_SYNC_HISTORY_MAX_PER_BUCKET`（`--history-max-per-bucket`）：每个 `(sync_user_id, name)` 在 `blob_history` 中保留的普通覆盖快照上限（默认 `5`；`0` 表示禁用）。
- `WNACG_SYNC_PRESHRINK_MAX_PER_BUCKET`（`--preshrink-max-per-bucket`）：旧密文 `>= 1024` 字节且新密文体积缩水超过 80% 时归档为 `pre_shrink`，独立保留最近快照数上限（默认 `3`；`0` 表示禁用），不会被后续普通小体积写入挤掉。
- `WNACG_SYNC_BACKUP_RETENTION_DAYS`（`--backup-retention-days`）：内置每日 SQLite 热备保留天数（默认 `14`；`0` 表示禁用）。备份以只读 `sqlite3.Connection.backup()` 原子写入 `<WNACG_SYNC_DATA_DIR>/backups/sync-YYYYMMDD.db`（目录 `0700`、文件 `0600`），并自动清理超期旧备份。
- `WNACG_SYNC_BACKUP_INTERVAL_SEC`（`--backup-interval-sec`）：热备后台检查周期秒数（默认 `86400`）。
- `PUT /v1/buckets/<name>` 额外施加按用户与按 IP 的上传频率限制，触发后返回 `429`（`rate_limited`）。

## 离线快照查看与恢复

运维排查或需要回滚某个被误覆盖的桶时，可使用内置只读检查与离线恢复命令（仅输出匿名化的桶名、`rev`、字节数、`reason` 与时间戳，不打印密文、用户标识或 Token）：

```
python3 /opt/wnacg-sync/wnacg_sync.py inspect-history --data-dir /var/lib/wnacg-sync
python3 /opt/wnacg-sync/wnacg_sync.py restore-history --data-dir /var/lib/wnacg-sync --history-id <ID>
```

恢复操作会先将当前桶归档为 `pre_restore`，再将指定快照写回 `blobs` 并递增 `rev`（同一事务内原子完成）。建议先停止服务或确认无并发写入后再执行离线恢复。

配对短码 6 位、5 分钟、用一次。同一账号 10 分钟内最多发 5 个短码，每个 Token 10 分钟内最多试 10 次认领。认领方必须先用自己的官网登录换成 Sync Token，成功后这个 Token 并到发码设备的 `sync_user_id`。
