# certhub

> 一个小到可以一眼看完的证书管家：**每天看一眼域名证书还剩几天，快到期的自动续，续完告诉你去哪儿更新。**
>
> A tiny certificate life-cycle manager for a handful of domains: check daily, renew via ACME DNS-01 when close to expiry, publish to a shared directory, then email you a one-click list of places to update.

```
清单(Toml) → 每日巡检 → acme.sh(DNS-01) 续期 → 原子写 NAS → 端口生效探查 → 邮件(带跳转链接)
```

---

## 它解决什么问题

自建服务的证书通常卡在这三件事上：

1. **没有 80/443 入站**。家用/办公宽带不开公网端口，HTTP-01 走不通，只能用 DNS-01 —— 但很多"证书面板"（Nginx Proxy Manager 之类）是为反代场景设计的，绑不进这个用法。
2. **证书要分发给多个地方**。NAS 一份、某台机器的 nginx 一份、SaaS 后台再传一份。每次续期都要人肉搬运，忘一次就是半夜的 `NET::ERR_CERT_DATE_INVALID`。
3. **到期了才知道**。没有告警，只有浏览器红锁。

certhub 的答案是：**不做面板，不做数据库集群，就做一个每天跑一次的脚本**。清单是一个 TOML 文件，续期交给 `acme.sh`，分发是一个目录，通知是一封邮件 —— 邮件里每个域名都带着"点这里去更新"的链接。

---

## 功能

| 能力 | 说明 |
|---|---|
| **到期巡检** | 读证书算剩余天数，按 30/14/7/3/1 天分档提醒，同一张证书同一档位只发一次 |
| **自动续期** | 剩余 ≤ 阈值即用 `acme.sh --dns dns_ali` 走阿里云 DNS-01 重签，**不需要 80/443 入站**，支持通配符 |
| **多目标发布** | 每张证书写成一个扁平文件（`<名字>.pem` / `<名字>.key`），落到 NAS 或任意目录 |
| **端口生效探查** | 登记端口逐个 TLS 握手，两种判定：`owned` 比对"下发的证书是否等于你刚签的那张"（续期成功 ≠ 已生效）；`watch` 只看别人自管证书的剩余天数和 SAN 覆盖（NAS、路由器、SaaS 后台） |
| **可点击的通知邮件** | 每个域名附带它的管理后台、网盘、证书目录链接，收到信就能直接去更新 |
| **安全与可回滚** | 私钥只落 `0600` 文件；先写本地留版本、再原子写目标目录；NAS 不可达时不会丢证书 |

---

## 架构

```
/etc/certhub/
├── domains.toml        # 域名清单（唯一的"后台"）
└── secrets.toml        # 阿里云 AK / SMTP 口令，0600

systemd timer (每天 02:20 UTC)
        │
        ▼
/usr/local/bin/certhub  check
        │
        ├─ 读 <nas_dir>/<域名>.pem ──► 剩余天数
        ├─ acme.sh --issue --dns dns_ali ──► 新证书（临时目录）
        ├─ 校验「证书公钥 == 私钥公钥」
        ├─ 写 /var/lib/certhub/versions/<域名>/<时间戳>.pem   （本地留档，可回滚）
        ├─ 原子写 <nas_dir>/<域名>.pem|.key （.new + rename + 回读校验）
        ├─ 对每个 probe 端口做 TLS 握手，比对指纹是否等于新证书
        └─ SMTP 发一封带链接的通知信（无变动则不发）
```

设计上刻意保持的约束：

- **单文件脚本**，只用 Python 标准库（3.11+，因为用 `tomllib`），没有 Docker、没有数据库、没有 Web 进程。
- **续期引擎用 `acme.sh`**：它在阿里云 DNS 上的 `dns_ali` 是久经使用的实现，没必要自己写 ACME 客户端。
- **证书文件是唯一真相**：状态文件只存"上次检查时间/已发过哪些提醒"，删了也能重建。
- **先本地后远端**：NAS 是 `soft` 挂载，网络抖动会直接报 I/O 错误；先写本地版本，保证"签发成功"不会变成"证书丢了"。

---

## 快速开始

### 1. 依赖

```bash
# Ubuntu/Debian，python 3.11+
sudo apt-get install -y python3 openssl git curl

# acme.sh（只读共享目录即可）
sudo git clone --depth 1 https://github.com/acmesh-official/acme.sh.git /opt/acme.sh
```

### 2. 落密钥

```bash
sudo install -d -o "$USER" -g "$USER" -m 0700 /etc/certhub
install -m 0600 examples/secrets.example.toml /etc/certhub/secrets.toml
$EDITOR /etc/certhub/secrets.toml     # 填阿里云 AK 和 SMTP
```

阿里云建议用 **RAM 子账号**，只授予这几个动作，并把资源限定到你的托管域：

```
alidns:DescribeDomainRecords
alidns:AddDomainRecord
alidns:DescribeDomainRecordInfo
alidns:DeleteDomainRecord
```

**不要**用 `AliyunDNSFullAccess`。

### 3. 写清单

```bash
install -m 0644 examples/domains.example.toml /etc/certhub/domains.toml
$EDITOR /etc/certhub/domains.toml
```

### 4. 安装并试跑

```bash
sudo ./install.sh
certhub list        # 看清单与到期
certhub probe       # 看各端口 HTTPS 实际在用什么证书
certhub issue example.com   # 立刻签一张（自己手动触发）
certhub mail-test   # 发一封测试信，确认链接可点
```

### 5. 启用定时器

```bash
sudo systemctl enable --now certhub.timer
systemctl list-timers certhub.timer
```

---

## 配置说明

`domains.toml`：

```toml
[settings]
renew_before_days = 30        # 剩余 ≤ 此值就续期
notify_days = [30,14,7,3,1]   # 提醒档位（同一张证书每档只发一次）
nas_dir = "/mnt/nas-docs/code/certs"
acme_bin = "/opt/acme.sh/acme.sh"
keylength = "ec-256"          # 或 rsa-2048
ca = "letsencrypt"
keep_versions = 5

[units]                       # deploy 字段 → 下游 systemd 单元
wiki = "wiki-cert-sync.service"

[[domain]]
name = "wiki.example.com"       # 证书主体
file = "wiki.example.com"       # 落盘文件名（默认由 name 推导，* → wildcard）
san = ["www.wiki.example.com"]  # 额外 SAN
probe = [                     # 要探查的端口，两种模式
  39070,                      #   owned（默认）：应下发本清单的证书
  { host = "10.0.0.2", port = 443, sni = "wiki.example.com", mode = "watch" },   # 别人管的证
]
home_url = "https://wiki.example.com:39070/"   # 邮件标题的跳转地址
deploy = "wiki"           # 可选：写完 NAS 后触发 [units] 里的单元
links = [                     # 邮件里的"去哪更新"
  { label = "管理后台", url = "https://example.com/admin" },
  { label = "证书目录", url = "file://nas/certs/", text = '\\nas\certs\' },
]
```

**字段速查**

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | ✅ | 证书域名，通配符写 `*.example.com`（会自动同时申请裸域） |
| `file` | | 落盘名；含 `*` 时自动替换为 `wildcard` |
| `san` | | 额外域名，会作为 `-d` 追加 |
| `probe` | | 端口（`39070`）、`host:port`，或对象 `{host,port,sni,mode,note}`；`mode="owned"` 比对指纹，`mode="watch"` 只报天数 |
| `home_url` | | 邮件里域名标题的链接 |
| `deploy` | | 触发 `[units]` 中对应的 systemd 单元 |
| `links` | | 邮件里的操作入口 |

---

## 命令

| 命令 | 用途 |
|---|---|
| `certhub check` | 每日任务：检查 → 续期 → 发布 → 探查 → 通知（无变动不发信） |
| `certhub list` | 清单 + 到期 + 生效概览 |
| `certhub probe` | 只做端口探查，输出每个端口实际下发的证书 |
| `certhub issue <域名>` | 立刻签发/续期一张 |
| `certhub mail-test` | 发测试信 |

退出码：`0` 正常，`1` 有失败（可用于 Prometheus textfile 或 cron MAILTO）。

---

## 邮件长什么样

```
[certhub] 变动 1 条 · 2026-11-24

[已续期] wiki.example.com
    剩余 12 天，已到续期阈值
    新证书有效期至 2027-02-22 17:50（北京时间），剩余 90 天
    已写 NAS：wiki.example.com.pem / wiki.example.com.key（版本 20261124-104901）
    生效：39070 ✅ 已生效（剩 90 天） · 8443 ⚠️ 仍在用旧证书（已过期 13 天）
    去哪更新：
     - NAS 网盘：http://nas.example.lan:5000/
     - 证书目录（NAS）：\\nas.example.lan\certs\
```

HTML 版本会把域名、后台地址、端口都做成可点击链接。

---

## 为什么不用现成的

| 方案 | 不选的原因 |
|---|---|
| `certbot` + 定时器 | 没有清单概念、没有到期通知、没有多端口生效检查；每加一个域名要改一次配置 |
| `nginx-proxy-manager` | 它是反向代理管理器，要求把流量交给它；DNS-01 插件对国内 DNS 支持参差 |
| `certwarden` | 架构是"服务端 + 各机器上的 agent"，且官方建议用 lego 而非 acme.sh 走 DNS-01；对"证书发文件到 NAS + 邮件提醒"这种场景过重 |
| `certmate` | 面板做得不错，但 DNS provider 列表里没有阿里云（只能自定义脚本） |
| `cert-manager` / `step-ca` | 前者是 Kubernetes 控制器，后者是私有 CA，都不解决"公网证书 + 文件分发" |

结论：**引擎用 `acme.sh`，外层只写自己真正需要的两百行**。

---

## 安全

- 密钥只在 `/etc/certhub/secrets.toml`（`0600`），不进日志、不进邮件、不进 git。
- 建议独立 RAM 子账号 + 最小策略；AK 泄露的影响面应仅限于 DNS 记录增删。
- 私钥可以不必离开服务器：邮件只发路径和链接，不做附件。
- 服务只写文件，不监听任何端口。

---

## 回滚

```bash
# 证书：从本地版本库恢复某一版
ls /var/lib/certhub/versions/<域名>/
cp /var/lib/certhub/versions/<域名>/<时间戳>.pem /path/to/<域名>.pem

# 服务：停定时器即回到"什么都不发生"
sudo systemctl disable --now certhub.timer

# 卸载
sudo rm -f /usr/local/bin/certhub /etc/systemd/system/certhub.{service,timer}
sudo systemctl daemon-reload
# /etc/certhub 与 /var/lib/certhub 可保留（含密钥与历史版本）
```

---

## 已知边界

- **只支持阿里云 DNS-01**（`dns_ali`）。换别的服务商只需改 `run_issue()` 里的一行 `--dns` 参数并调整 `secrets.toml`。
- **不做部署**：除了可选的"触发一个 systemd 单元"，它只负责把文件放到位。
- **无 Web UI**：清单就是 TOML。有意为之 —— 少一个端口、少一套鉴权、少一处攻击面。
- **时区**：内部一律 UTC 计算，邮件里转成北京时间（`CST`）。若部署在别的时区，改 `CST` 常量即可。

---

## 许可

MIT —— 见 [LICENSE](LICENSE)。
