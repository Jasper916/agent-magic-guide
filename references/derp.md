# 自建 DERP 中继（Tailscale 场景）

> 适用：你已经用 Tailscale 组网（云端 Agent / 多设备互联），但官方 DERP 中继绕远路（如国内设备被分到纽约中继），SSH 慢、传文件易断。把 DERP 自建到你自己的海外服务器上，中继延迟可从两百多毫秒降到几十毫秒。本章是网络层能力，与节点部署共用同一台机器、互不干扰。

## 一、原理与边界

- DERP 是 Tailscale 的加密中继：直连打不通时，流量经 DERP 转发，内容仍是 WireGuard 加密，中继看不到明文。
- 自建 DERP 需要：**域名 + 正规 HTTPS 证书**（自签不被接受）、一个 TCP 端口、一个 UDP STUN 端口。
- 官方把自定义 DERP 标为 alpha：**保留官方区域作兜底**（不要 OmitDefaultRegions），自建挂了自动回落官方，不会断网。
- 必须开 `--verify-clients`，否则知道地址的人都能拿你的服务器当公共中继蹭流量。开它要求本机同时跑 `tailscaled` 并加入你的 tailnet，且 derper 与 tailscaled **同版本**。

## 二、端口规划（避开节点入口）

| 用途 | 端口 |
|---|---|
| DERP HTTPS | TCP 3443 |
| STUN | UDP 3478 |

不要占用 TCP443（Trojan 主力）与 TCP80（订阅）。云控制台防火墙放行 TCP3443、UDP3478。

## 三、域名与证书

1. 给子域名（如 `derp.<你的域名>`）加 A 记录指向服务器，**DNS only，不要开 CDN 代理**（橙云会挡 DERP 协议）。
2. 证书用 DNS-01 挑战签发（不需要占用 80/443）：certbot + DNS 服务商插件，API token 只给该域名 DNS 编辑权限、存服务器 root-only 文件（600），不要经过聊天/工单传递。
3. derper manual 模式要求证书目录里文件名恰为 `<主机名>.crt` 与 `<主机名>.key`（如 `derp.<你的域名>.crt` / `.key`），certbot 的 `fullchain.pem`/`privkey.pem` 不能直接用。配置自动续期，续期后 deploy hook 复制成上述文件名（私钥 600、属主 derper 用户）并重启 derper。证书过期 = 中继下线，这一步不能省：

```bash
# /etc/letsencrypt/renewal-hooks/deploy/derper.sh（chmod +x）
#!/bin/sh
install -o derper -g derper -m 644 /etc/letsencrypt/live/derp.<你的域名>/fullchain.pem /etc/derper/derp.<你的域名>.crt
install -o derper -g derper -m 600 /etc/letsencrypt/live/derp.<你的域名>/privkey.pem  /etc/derper/derp.<你的域名>.key
systemctl restart derper
```

## 四、安装与服务

```bash
# 1) tailscale 本体：按官方 apt 源安装（Debian），装完先入网（见下）
#    官方说明：https://tailscale.com/download/linux
systemctl enable --now tailscaled
tailscale up            # 输出登录 URL，由账号本人点开批准这台设备入网
tailscale version       # 记下版本号，derper 必须同版本

# 2) derper 没有现成 apt 包，用 Go 按 tailscaled 的版本构建（需先装 Go 工具链，
#    版本要求随 tailscale 版本走，构建报错先升级 Go；构建在 root 下做、产物装到 /usr/local/bin）
TSVER=$(tailscale version | head -n 1)
GOFLAGS=-buildvcs=false go install "tailscale.com/cmd/derper@v${TSVER}"
install -m 755 "$(go env GOPATH)/bin/derper" /usr/local/bin/derper
derper -version         # 必须与 tailscale version 一致，不一致不要上线

# 3) 专用用户与目录（证书目录只给 derper 读）
useradd -r -s /usr/sbin/nologin derper 2>/dev/null || true
install -d -o derper -g derper -m 700 /etc/derper /var/lib/derper
```

systemd 单元 `/etc/systemd/system/derper.service`：

```ini
[Unit]
Description=Tailscale DERP relay (self-hosted)
Wants=network-online.target tailscaled.service
After=network-online.target tailscaled.service

[Service]
Type=simple
ExecStart=/usr/local/bin/derper -c /var/lib/derper/derper.key -hostname=derp.<你的域名> -certmode=manual -certdir=/etc/derper -a=:3443 -http-port=-1 -stun -stun-port=3478 -verify-clients
User=derper
Group=derper
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadOnlyPaths=/etc/derper
ReadWritePaths=/var/lib/derper
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
```

```bash
systemctl daemon-reload && systemctl enable --now derper
systemctl is-active derper && ss -tulnp | grep -E ':(3443|3478)\s'
```

> **非 root 跑 derper 的 socket 权限**：`--verify-clients` 要连本机 tailscaled 的本地 socket 校验客户端。derper 以专用用户运行时若日志报连不上 tailscaled，先确认 tailscaled 已入网，再检查 socket 权限（`ls -l /run/tailscale/tailscaled.sock`）；不要图省事把 derper 改回 root 裸跑，也不要去掉 `--verify-clients`。不同 tailscale 版本的 socket 权限口径可能变化，以本机日志为准。

> **坑**：derper 默认还要监听 HTTP 80，会与订阅服务冲突。必须显式 `-http-port=-1` 关掉。

`tailscaled` 启动后生成登录 URL，由账号本人点开批准设备入网；批准前 `--verify-clients` 无法校验客户端，这是预期状态，不要为了「先跑通」去掉该参数裸奔上线。设备入网后在管理后台关掉该设备的 **Key expiry**，免得几个月后密钥过期中继掉线。

## 五、ACL 与 derpMap

1. **可见性**：derper 靠本机 tailscaled 的 netmap 校验客户端。你的设备之间默认可见；带 tag 的受限设备（如只允许访问某台机器 SSH 的 Agent 节点）需要补一条 ACL，让它对 DERP 主机可见（只开 tcp:3443 即可），否则它连不上自建中继。示例（把 tag 与主机名换成你的；新版后台用 `grants`，旧版 `acls` 字段名不同，以后台编辑器校验为准）：

```json
"grants": [
  { "src": ["tag:agent"], "dst": ["<DERP 主机在 tailnet 里的名字>"], "ip": ["tcp:3443"] }
]
```
2. **derpMap**：在 Tailscale 管理后台 Access controls 的 JSON 里加自定义区域（ID 用 900–999），保留默认区域兜底：

```json
"derpMap": {
  "Regions": {
    "900": {
      "RegionID": 900,
      "RegionCode": "tokyo-self",
      "RegionName": "Tokyo (self-hosted)",
      "Nodes": [{
        "Name": "900a",
        "RegionID": 900,
        "HostName": "derp.<你的域名>",
        "DERPPort": 3443,
        "STUNPort": 3478
      }]
    }
  }
}
```

回滚 = 删掉这段 derpMap，设备自动回落官方中继。

## 六、验收

| 指标 | 方法 | 参考 |
|---|---|---|
| 最近中继切换 | 客户端 `tailscale netcheck` | Nearest DERP 为自建区域 |
| 中继延迟 | 同上 DERP latency 表 | 实测自建 59ms vs 纽约 259ms（国内电脑→东京，2026-12） |
| SSH 体感 | 连续几次 `ssh <设备> echo ok` 计时 | 实测约 5s → 约 2.8s |
| 传文件 | 600KB / 3MB 传输 + 哈希校验 | 实测 36s / 138s，哈希一致（白天数据，晚高峰需另测） |

如实标注边界：自建 DERP 治的是中继绕路；如果你的云端 Agent 出口本身在海外（如美国），它那一段的绕路 DERP 治不了，收益打折——先测再决定值不值得维护。
