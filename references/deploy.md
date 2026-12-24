# 服务端部署（Debian 12）

> 全部参数取自 2026-12 已验证的东京实例。版本号是当时跑通的版本，装新版前先看 release notes。

## 零、目标拓扑

| 节点名 | 协议 | 监听 | 作用 |
|---|---|---|---|
| `<地区>-TCP443` | Trojan + TLS（sing-box） | TCP 443 | **主力**：移动网络、公司网、热点下最稳 |
| `<地区>-VLESS8443` | VLESS + Vision + TLS（sing-box） | TCP 8443 | 第二 TCP 入口，主力被针对时切换 |
| `<地区>-自建-443` | Hysteria2 | UDP 443 | 辅助：普通宽带/WiFi、非高峰时延迟低 |

订阅 fallback 顺序：**TCP443 → VLESS8443 → UDP443**（理由见下「移动网络专题」）。

> 历史注：早期版本以 Hysteria2 UDP 24443 为主力。移动网络实测后该口已停用并从防火墙删除——UDP 在中国移动数据面近乎不可用（见专题），高位 UDP 口没有保留价值。UDP 443 与 TCP 443 可以共存，不冲突；三个入口互相独立，任一挂了另两个还能用。

## 一、前置信息（先收集齐）

- 公网 IP：`<SERVER_IP>`
- SSH 密钥（不要把 root 密码发给任何 Agent 或第三方；远程代部署用专用可撤销用户 + 密钥，见 SKILL.md 第 3 步）
- 腾讯云控制台账号（要改防火墙）
- 服务器到期日（写进交付卡）

## 二、主机加固（装协议之前先做）

顺序不能反：先把登录与更新面收紧，再装对外服务。

1. **专用可撤销用户 + 密钥登录**：建专用用户（如 `deploy`），装你的公钥，给最小 sudo；验证新用户能登录后，再关密码登录。不要把 root 密码发给任何 Agent 或第三方；远程代部署同理（见 SKILL.md 第 3 步）。
2. **关密码登录**（确认密钥登录可用后再改，改前备份）：

```bash
cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak
cat > /etc/ssh/sshd_config.d/99-hardening.conf <<'EOF'
PasswordAuthentication no
PermitRootLogin without-password
EOF
sshd -t && systemctl reload ssh
sshd -T | grep -Ei 'passwordauthentication|permitrootlogin'   # 应为 no / without-password
```

   救援路径：云控制台网页终端用 root 密码本地登录，删掉该 drop-in 并 reload 即可恢复密码登录。
3. **自动安全更新**：

```bash
apt update && apt install -y unattended-upgrades
systemctl enable --now unattended-upgrades
```

4. **防火墙最小放行**：只开下表端口；SSH 如能限定来源 IP 就限定。
5. **UDP 缓冲区**（Hysteria2 辅助口用）：

```bash
cat > /etc/sysctl.d/99-udp-buffer.conf <<'EOF'
net.core.rmem_max=16777216
net.core.wmem_max=16777216
EOF
sysctl --system
```

## 三、系统初始化

```bash
apt update && apt upgrade -y
apt install -y curl wget vim unzip openssl
timedatectl set-timezone Asia/Shanghai
```

**如果脚本是在 Windows 上编辑后传上去的，先去掉换行符，否则 bash 报 `$'\r': command not found`：**

```bash
sed -i 's/\r$//' /root/*.sh
```

## 四、开 BBR（提速必做）

Debian 12 的 `tcp_bbr` 是模块，**默认不加载**，直接写 sysctl 会静默不生效（表现为 `sysctl net.ipv4.tcp_congestion_control` 仍是 `cubic`，`tcp_available_congestion_control` 里没有 bbr）。

```bash
modprobe tcp_bbr
echo tcp_bbr > /etc/modules-load.d/bbr.conf      # 开机自动加载
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl --system
sysctl net.ipv4.tcp_available_congestion_control   # 应包含 bbr
sysctl net.ipv4.tcp_congestion_control             # 应输出 bbr
```

若输出仍是 `cubic`：先确认 `modprobe tcp_bbr` 无报错，再看 `lsmod | grep bbr`。BBR 不生效时 Trojan/TCP 节点在丢包场景下吞吐会明显偏低。

## 五、防火墙（两处都要改）

**腾讯云控制台 → 防火墙**，加这 6 条：

| 协议 | 端口 | 用途 |
|---|---|---|
| TCP | 22 | SSH |
| TCP | 80 | 订阅服务（不用订阅可不加） |
| TCP | 443 | Trojan（主力） |
| TCP | 8443 | VLESS + Vision（第二入口） |
| UDP | 443 | Hysteria2（辅助） |
| ICMP | — | 延迟测试 |

**系统内**默认不开 ufw，若已开需同步放行：

```bash
ufw allow 22,80,443,8443/tcp
ufw allow 443/udp
```

## 六、用户与目录

```bash
id hysteria >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin hysteria
id singbox  >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin singbox
mkdir -p /etc/hysteria /etc/sing-box
chown hysteria:hysteria /etc/hysteria
chown singbox:singbox /etc/sing-box
```

> **头号坑（已从源头消除）**：systemd 单元里写 `WorkingDirectory=~` 时，如果服务用户家目录不存在，服务会以 `status=200/CHDIR` 启动失败。不要靠改家目录绕：一律写绝对路径 `WorkingDirectory=/etc/hysteria`（sing-box 同理 `/etc/sing-box`），整类故障直接消失。

## 七、自签证书（SNI 伪装成 bing）

```bash
openssl ecparam -genkey -name prime256v1 -out /etc/hysteria/key.pem
openssl req -new -x509 -days 3650 \
  -key /etc/hysteria/key.pem -out /etc/hysteria/cert.pem \
  -subj "/CN=www.bing.com"
# 两个服务各一份私钥副本、各自属主、各自 600，不共用一份靠放宽权限
install -o hysteria -g hysteria -m 600 /etc/hysteria/key.pem /etc/hysteria/key.pem.tmp && mv /etc/hysteria/key.pem.tmp /etc/hysteria/key.pem
install -o singbox -g singbox -m 600 /etc/hysteria/key.pem /etc/sing-box/key.pem
install -m 644 /etc/hysteria/cert.pem /etc/sing-box/cert.pem
chown hysteria:hysteria /etc/hysteria/cert.pem
chmod 644 /etc/hysteria/cert.pem
```

**私钥一律 600**（排障表同此口径）：`key.pem` 任何本地用户可读等于私钥公开。证书 `cert.pem` 是公开信息，644 无妨。

## 八、安装 Hysteria2

固定版本 + 官方 sha256 校验，校验不过不要执行（本手册验证版本 v2.14.0）：

```bash
HY_VERSION=v2.14.0
curl -fsSLo /tmp/hysteria "https://github.com/apernet/hysteria/releases/download/app/${HY_VERSION}/hysteria-linux-amd64"
echo "fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2  /tmp/hysteria" | sha256sum -c -
install -m 755 /tmp/hysteria /usr/local/bin/hysteria
```

> ⚠️ 不要用 `bash <(curl -fsSL https://get.hy2.sh/)` 这类下载即执行写法：脚本内容在传输中被篡改或上游被攻陷时，你的 root 权限直接交出去，且无从审计执行了什么。ARM 机器换 `hysteria-linux-arm64`，校验值取官方 release 的 `hashes.txt` 对应行。

写配置 `/etc/hysteria/config.yaml`（UDP 443，辅助口）：

```yaml
listen: :443

tls:
  cert: /etc/hysteria/cert.pem
  key: /etc/hysteria/key.pem

auth:
  type: password
  password: <PASSWORD>

masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com/
    rewriteHost: true

bandwidth:
  up: 30 mbps
  down: 30 mbps

obfs:
  type: salamander
  salamander:
    password: <OBFS_PASSWORD>

ignoreClientBandwidth: true
```


**`ignoreClientBandwidth: true` 必须保留**，否则客户端填了带宽会触发 Brutal 加速，丢包时越推越堵，几分钟内速度崩到几十 KB/s。

## 九、systemd 单元

`/etc/systemd/system/hysteria-server.service`：

```ini
[Unit]
Description=Hysteria Server (UDP 443)
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/hysteria server --config /etc/hysteria/config.yaml
WorkingDirectory=/etc/hysteria
User=hysteria
Group=hysteria
Environment=HYSTERIA_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadOnlyPaths=/etc/hysteria

[Install]
WantedBy=multi-user.target
```

## 十、安装 sing-box（Trojan TCP 443 + VLESS TCP 8443）

固定版本 + sha256 校验（本手册验证版本 v1.14.8，校验值为官方 release 资产实测）：

```bash
SB_VERSION=1.14.8
curl -fsSLo /tmp/sb.tar.gz "https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-amd64.tar.gz"
echo "6e8f1df4be5a483351e55a2e6ab24e21b7a2c804d2d787a7899c7a969ee9f9b7  /tmp/sb.tar.gz" | sha256sum -c -
tar xzf /tmp/sb.tar.gz -C /tmp
install -m 755 /tmp/sing-box-*/sing-box /usr/local/bin/sing-box
```

ARM 机器换 `linux-arm64` 包，sha256 校验值 `26f6c5b2d0b5aa6d7397e55dfe594bdcd4cdb2a40e196bbe01c2acacd111fd70`。

`/etc/sing-box/config.json`：

```json
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "trojan",
      "tag": "trojan-tls",
      "listen": "::",
      "listen_port": 443,
      "users": [{ "password": "<TROJAN_PASSWORD>" }],
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "certificate_path": "/etc/sing-box/cert.pem",
        "key_path": "/etc/sing-box/key.pem"
      },
      "multiplex": { "enabled": true, "padding": true }
    },
    {
      "type": "vless",
      "tag": "vless-tls",
      "listen": "::",
      "listen_port": 8443,
      "users": [{ "uuid": "<VLESS_UUID>", "flow": "xtls-rprx-vision" }],
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "certificate_path": "/etc/sing-box/cert.pem",
        "key_path": "/etc/sing-box/key.pem"
      }
    }
  ],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
```

`/etc/systemd/system/sing-box-trojan.service`：

```ini
[Unit]
Description=sing-box Trojan+VLESS (TCP 443/8443)
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
WorkingDirectory=/etc/sing-box
User=singbox
Group=singbox
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadOnlyPaths=/etc/sing-box
Restart=on-failure
RestartSec=3
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
```

> 用 deb 包安装 sing-box 时它会自带 `sing-box.service`，先 `systemctl disable --now sing-box` 再启用自定义单元，避免两个抢 443。

## 十一、启动与自检

```bash
systemctl daemon-reload
systemctl enable --now hysteria-server sing-box-trojan

for s in hysteria-server sing-box-trojan; do
  printf "%-22s %s\n" "$s" "$(systemctl is-active $s)"
done
ss -tulnp | grep -E ':(443|8443)\s'   # 应见 tcp/443、tcp/8443、udp/443
```

两个服务都 `active`、三个入口都在监听、监听端口与预期一致，服务端即完成。客户端接入读 `clients.md`。

## 十二、密码策略

**两个协议用两个独立密码**（`scripts/deploy.sh` 默认即如此）：一处泄露不连带另一处，轮换也互不影响。不要共用同一密码。

```bash
# 生成两个随机密码
openssl rand -base64 18   # 给 Hysteria2
openssl rand -base64 18   # 给 Trojan
```

VLESS 用独立 UUID（`cat /proc/sys/kernel/random/uuid` 生成），与两个密码互不相关。

改完 `systemctl restart hysteria-server sing-box-trojan`，并同步更新客户端配置。轮换流程见 `operations.md`。

## 十三、移动网络专题（为什么 TCP 是主力）

中国移动数据面实测（2026-12，东京实例）：

| 入口 | 稳定窗口吞吐 | 结论 |
|---|---|---|
| Trojan TCP443 | 约 2.7 MB/s | 主力 |
| VLESS TCP8443 | 约 3.0 MB/s | 第二入口 |
| Hysteria2 UDP443 | 约 0.022 MB/s | 数据面近乎不可用，只作宽带/WiFi 辅助 |

晚高峰（22:18–00:17）480 轮采样结论：卡死是**移动路径真实拥塞/丢包**，旧 TCP 连接拥塞窗口被压到 `cwnd=1` 后长时间不恢复；16/92 条连接严重卡死，服务器侧健康。**与协议无关**：多个入口共享同一条上行，换协议/换端口绕不过物理拥塞。处置只有三类：① 客户端 fallback 顺序把 TCP 双入口放前面（已默认）；② 晚高峰预期管理（1080p 勉强、别指望 4K）；③ 真要根治只能加第二条线路/第二节点做路径多样性，单机调参无解。

判定自己是不是这个情况：同一时段宽带 WiFi 正常、移动数据卡死，且切三个入口都卡 → 是路径拥塞，不是节点坏了，不要反复重装。
