# 服务端部署（Debian 12）

> 全部参数取自 2026-12 已验证的东京实例。版本号是当时跑通的版本，装新版前先看 release notes。

## 零、目标拓扑

| 节点名 | 协议 | 监听 | 作用 |
|---|---|---|---|
| `<地区>-自建` | Hysteria2 | UDP 24443 | 主力，延迟低、抗丢包 |
| `<地区>-自建-443` | Hysteria2 | UDP 443 | 24443 被针对时换口 |
| `<地区>-TCP443` | Trojan + TLS（sing-box） | TCP 443 | UDP 被压 / 公司网 / 手机热点时保底 |

UDP 443 与 TCP 443 可以共存，不冲突。三个服务互相独立，任一挂了另两个还能用。

## 一、前置信息（先收集齐）

- 公网 IP：`<SERVER_IP>`
- SSH 密钥（不要把 root 密码发给任何 Agent 或第三方；远程代部署用专用可撤销用户 + 密钥，见 SKILL.md 第 3 步）
- 腾讯云控制台账号（要改防火墙）
- 服务器到期日（写进交付卡）

## 二、系统初始化

```bash
apt update && apt upgrade -y
apt install -y curl wget vim unzip openssl
timedatectl set-timezone Asia/Shanghai
```

**如果脚本是在 Windows 上编辑后传上去的，先去掉换行符，否则 bash 报 `$'\r': command not found`：**

```bash
sed -i 's/\r$//' /root/*.sh
```

## 三、开 BBR（提速必做）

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

## 四、防火墙（两处都要改）

**腾讯云控制台 → 防火墙**，加这 6 条：

| 协议 | 端口 | 用途 |
|---|---|---|
| TCP | 22 | SSH |
| TCP | 80 | 订阅服务（不用订阅可不加） |
| TCP | 443 | Trojan |
| UDP | 443 | Hysteria2 备用口 |
| UDP | 24443 | Hysteria2 主口 |
| ICMP | — | 延迟测试 |

**系统内**默认不开 ufw，若已开需同步放行：

```bash
ufw allow 22,80,443/tcp
ufw allow 443,24443/udp
```

## 五、用户与目录

```bash
id hysteria >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin hysteria
mkdir -p /etc/hysteria /etc/sing-box
```

> **头号坑**：systemd 单元里写 `WorkingDirectory=~` 时，如果 hysteria 用户家目录不存在，服务会以 `status=200/CHDIR` 启动失败。部署后必须执行：
>
> ```bash
> usermod -d /etc/hysteria -s /usr/sbin/nologin hysteria
> ```

## 六、自签证书（SNI 伪装成 bing）

```bash
openssl ecparam -genkey -name prime256v1 -out /etc/hysteria/key.pem
openssl req -new -x509 -days 3650 \
  -key /etc/hysteria/key.pem -out /etc/hysteria/cert.pem \
  -subj "/CN=www.bing.com"
# 两个服务各一份私钥副本、各自属主、各自 600，不共用一份靠放宽权限
install -o hysteria -g hysteria -m 600 /etc/hysteria/key.pem /etc/hysteria/key.pem.tmp && mv /etc/hysteria/key.pem.tmp /etc/hysteria/key.pem
install -o root -g root -m 600 /etc/hysteria/key.pem /etc/sing-box/key.pem
install -m 644 /etc/hysteria/cert.pem /etc/sing-box/cert.pem
chown hysteria:hysteria /etc/hysteria/cert.pem
chmod 644 /etc/hysteria/cert.pem
```

**私钥一律 600**（排障表同此口径）：`key.pem` 任何本地用户可读等于私钥公开。证书 `cert.pem` 是公开信息，644 无妨。

## 七、安装 Hysteria2

固定版本 + 官方 sha256 校验，校验不过不要执行（本手册验证版本 v2.14.0）：

```bash
HY_VERSION=v2.14.0
curl -fsSLo /tmp/hysteria "https://github.com/apernet/hysteria/releases/download/app/${HY_VERSION}/hysteria-linux-amd64"
echo "fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2  /tmp/hysteria" | sha256sum -c -
install -m 755 /tmp/hysteria /usr/local/bin/hysteria
```

> ⚠️ 不要用 `bash <(curl -fsSL https://get.hy2.sh/)` 这类下载即执行写法：脚本内容在传输中被篡改或上游被攻陷时，你的 root 权限直接交出去，且无从审计执行了什么。ARM 机器换 `hysteria-linux-arm64`，校验值取官方 release 的 `hashes.txt` 对应行。

写主配置 `/etc/hysteria/config.yaml`（UDP 24443）：

```yaml
listen: :24443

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

复制一份改端口做备用配置 `/etc/hysteria/config-443.yaml`：把 `listen: :24443` 改成 `listen: :443`，其余不动。

**`ignoreClientBandwidth: true` 必须保留**，否则客户端填了带宽会触发 Brutal 加速，丢包时越推越堵，几分钟内速度崩到几十 KB/s。

## 八、systemd 单元

`/etc/systemd/system/hysteria-server.service`：

```ini
[Unit]
Description=Hysteria Server (UDP 24443)
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/hysteria server --config /etc/hysteria/config.yaml
WorkingDirectory=~
User=hysteria
Group=hysteria
Environment=HYSTERIA_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
```

`/etc/systemd/system/hysteria-server-443.service`：同样内容，把 Description 改成 `UDP 443`，`--config` 改成 `/etc/hysteria/config-443.yaml`。

## 九、安装 sing-box（Trojan / TCP 443）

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
    }
  ],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
```

`/etc/systemd/system/sing-box-trojan.service`：

```ini
[Unit]
Description=sing-box Trojan (TCP 443)
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=3
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
```

> 用 deb 包安装 sing-box 时它会自带 `sing-box.service`，先 `systemctl disable --now sing-box` 再启用自定义单元，避免两个抢 443。

## 十、启动与自检

```bash
systemctl daemon-reload
usermod -d /etc/hysteria -s /usr/sbin/nologin hysteria
systemctl enable --now hysteria-server hysteria-server-443 sing-box-trojan
systemctl daemon-reexec
systemctl restart hysteria-server hysteria-server-443

for s in hysteria-server hysteria-server-443 sing-box-trojan; do
  printf "%-22s %s\n" "$s" "$(systemctl is-active $s)"
done
ss -tulnp | grep -E ':(443|24443)\s'
```

三个服务都 `active`、监听端口与预期一致，服务端即完成。客户端接入读 `clients.md`。

## 十一、密码策略

**两个协议用两个独立密码**（`scripts/deploy.sh` 默认即如此）：一处泄露不连带另一处，轮换也互不影响。不要共用同一密码。

```bash
# 生成两个随机密码
openssl rand -base64 18   # 给 Hysteria2
openssl rand -base64 18   # 给 Trojan
```

改完 `systemctl restart hysteria-server hysteria-server-443 sing-box-trojan`，并同步更新客户端配置。
