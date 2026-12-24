# 订阅分发与多人共享

## 一、什么时候需要

- 自己有 3 台以上设备（电脑 + 手机 + 平板），手改配置太烦
- 家里 2–3 人共用
- 想统一改节点、改到期时间，一处生效

只自己一台电脑用，不需要订阅服务，直接导本地 YAML 更省事。

## 二、原理

一个极简 HTTP 服务，访问 `<token>.yaml` 时返回客户端配置，并带上流量/到期响应头。客户端按 `Subscription-Userinfo` 显示已用流量和剩余天数。

```
sub-server（TCP 80）
  └── GET /<TOKEN>.yaml  →  动态生成的 Clash YAML
  └── 响应头 Subscription-Userinfo: upload=0; download=<已用>; total=<总量>; expire=<到期时间戳>
traffic.timer（每 5 分钟）
  └── 读取网卡计数，累加到 /opt/sub/traffic.json
```

## 三、最小可用骨架

> ⚠️ **先说风险再给骨架**：下面骨架默认明文 HTTP 80，订阅内容（含节点密码）明文传输，路径被扫到或同 Wi-Fi 抓包一次即永久泄露。骨架只适合快速验证；长期用至少做第四节加固第 1 项，有域名直接上 HTTPS。Token 至少 `openssl rand -hex 16`（128 位），不要用更短的。

`/opt/sub/server.py`（关键结构，完整实现需补流量读取与模板）：

```python
import http.server, datetime, json, pathlib

PORT, TOKEN = 80, "<RANDOM_TOKEN>"       # token 用 openssl rand -hex 16 生成（至少 128 位）
TOTAL = 1024 * 1024 ** 3                  # 1 TB
EXPIRE_AT = datetime.datetime(<EXPIRE_YEAR>, <EXPIRE_MONTH>, <EXPIRE_DAY>, 0, 0, 0)  # 改成你的服务器到期日
STATE = pathlib.Path("/opt/sub/traffic.json")

def used_bytes():
    return json.loads(STATE.read_text()).get("tx", 0)

def render_yaml():
    return f"""mode: rule
log-level: info
proxies:
  - {{name: "JP-TCP443", type: trojan, server: <SERVER_IP>, port: 443, password: "<TROJAN_PASSWORD>", sni: www.bing.com, skip-cert-verify: true, udp: true}}
  - {{name: "JP-VLESS8443", type: vless, server: <SERVER_IP>, port: 8443, uuid: "<VLESS_UUID>", flow: xtls-rprx-vision, tls: true, servername: www.bing.com, skip-cert-verify: true, network: tcp, udp: true}}
  - {{name: "JP-自建-443", type: hysteria2, server: <SERVER_IP>, port: 443, password: "<HY_PASSWORD>", sni: www.bing.com, skip-cert-verify: true, obfs: salamander, obfs-password: "<OBFS_PASSWORD>", alpn: [h3]}}
proxy-groups:
  - {{name: "移动自动", type: fallback, url: https://www.gstatic.com/generate_204, interval: 300, proxies: [JP-TCP443, JP-VLESS8443, JP-自建-443]}}
  - {{name: "默认出海", type: select, proxies: [移动自动, JP-TCP443, JP-VLESS8443, JP-自建-443, DIRECT]}}
  - {{name: "国内直连", type: select, proxies: [DIRECT, 默认出海]}}
rules:
  - GEOIP,CN,国内直连
  - DOMAIN-SUFFIX,alipay.com,国内直连
  - MATCH,默认出海
"""

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != f"/{TOKEN}.yaml":
            self.send_response(404); self.end_headers(); return
        body = render_yaml().encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/yaml; charset=utf-8")
        self.send_header("Subscription-Userinfo",
            f"upload=0; download={used_bytes()}; total={TOTAL}; "
            f"expire={int(EXPIRE_AT.timestamp())}")
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a): pass

http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
```

systemd 单元：`ExecStart=/usr/bin/python3 /opt/sub/server.py`，`Restart=always`。

**不要以 root 绑 80 端口**：建专用系统用户 `subserver`（nologin），单元里加 `User=subserver` + `AmbientCapabilities=CAP_NET_BIND_SERVICE` + `NoNewPrivileges=true`，状态文件目录属主给该用户；或服务改绑高端口（如 8080）由反代转发。root 裸跑一个对公网的 HTTP 服务，骨架代码一旦有漏洞就是整机沦陷。

## 四、三处安全加固（至少做第一项）

1. **Token 定期更换**：`openssl rand -hex 16` 生成新 token，改 `server.py` 后 `systemctl restart sub-server`，再逐个更新客户端订阅地址。
2. **加 Basic Auth**：订阅 URL 写成 `http://user:pass@<IP>/<token>.yaml`，服务端校验 `Authorization` 头。Clash 系客户端支持。
3. **上 HTTPS**：用 Caddy 反代 + 自己的域名，自动签证书，把明文 80 换成 443。有域名时强烈建议做。

**明文 HTTP 80 的真实风险**：路径虽然随机，但明文传输，任何人扫到一次或在同一个 Wi-Fi 抓一次包，就能永久白嫖你的流量和 IP，还可能连累 IP 被风控。

## 五、多人共享边界

**建议上限 2–3 人**，原因：

| 因素 | 现实 |
|---|---|
| 流量 | 1 TB/月，3 人各 300 GB 刚好；再加人就紧张 |
| 带宽 | 30 Mbps 峰值，多人同时看 4K 会互相拖慢 |
| IP 风险 | 人越多行为越杂，被目标服务标记的概率越高 |
| 责任 | 别人拿你的节点做什么，你不一定知道 |

给对方的话：

> 这个节点是我自己搭的，1TB 流量 3 个人分，每人控制在 300GB 以内，别下大文件别看 4K。链接不要外传，传出去等于把你的额度也给陌生人。

## 六、到期与续费控制

- 到期日写死在 `EXPIRE_AT`，过期后 `Subscription-Userinfo` 的 `expire` 会让客户端显示"已过期"，但**不会真的断网**，需要自己加判断返回空配置或 403。
- 到期前 7 天提醒用户看续费价（首购特惠续费会跳涨）。
- 流量统计每月 1 日归零：`traffic.timer` 里对比 `month` 字段，跨月重置 `tx`。
