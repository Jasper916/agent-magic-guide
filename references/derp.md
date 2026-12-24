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
3. 配置自动续期，续期后 deploy hook 把证书复制成 derper manual 模式要求的文件名并重启 derper。证书过期 = 中继下线，这一步不能省。

## 四、安装与服务

```bash
# tailscale 官方 apt 源安装（Debian），derper 用同版本官方方式构建
# 版本对齐是硬要求：derper -version 必须与 tailscaled version 一致
tailscale version; derper -version
```

derper 以专用系统用户 + 沙箱运行（同 deploy.md 降权口径），关键参数：

```
-hostname=derp.<你的域名> -certmode=manual -certdir=<证书目录>
-a=:3443 -http-port=-1 -stun -stun-port=3478 -verify-clients
```

> **坑**：derper 默认还要监听 HTTP 80，会与订阅服务冲突。必须显式 `-http-port=-1` 关掉。

`tailscaled` 启动后生成登录 URL，由账号本人点开批准设备入网；批准前 `--verify-clients` 无法校验客户端，这是预期状态，不要为了「先跑通」去掉该参数裸奔上线。设备入网后在管理后台关掉该设备的 **Key expiry**，免得几个月后密钥过期中继掉线。

## 五、ACL 与 derpMap

1. **可见性**：derper 靠本机 tailscaled 的 netmap 校验客户端。你的设备之间默认可见；带 tag 的受限设备（如只允许访问某台机器 SSH 的 Agent 节点）需要补一条 ACL，让它对 DERP 主机可见（只开 tcp:3443 即可），否则它连不上自建中继。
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
