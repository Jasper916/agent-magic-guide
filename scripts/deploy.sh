#!/usr/bin/env bash
# 自建节点一键部署（Debian 12）
#
# 用法:
#   bash deploy.sh <PUBLIC_IP> <PASSWORD> [OBFS_PASSWORD] [NODE_PREFIX]
# 示例:
#   bash deploy.sh 203.0.113.10 'ChangeMe123' 'obfsKey' JP
#
# ⚠️ 本脚本由一台已验证的东京实例抽象而来，未在全新机器上完整回归。
#    首次执行请逐段核对，或先在一台按小时计费的测试机上跑通。
#
# 部署内容: Hysteria2(UDP 24443) + Hysteria2(UDP 443) + Trojan/TCP443(sing-box)
set -euo pipefail

PUBLIC_IP="${1:?用法: bash deploy.sh <PUBLIC_IP> <PASSWORD> [OBFS_PASSWORD] [NODE_PREFIX]}"
PASSWORD="${2:?缺少密码}"
OBFS_PASSWORD="${3:-}"
PREFIX="${4:-NODE}"
HY_VERSION="v2.14.0"
SB_VERSION="1.14.8"
SNI="www.bing.com"

[[ $EUID -eq 0 ]] || { echo "请用 root 执行"; exit 1; }

echo "==> 1/9 基础环境"
apt update -y
apt install -y curl wget openssl unzip tar
timedatectl set-timezone Asia/Shanghai || true
[[ -n "$OBFS_PASSWORD" ]] || OBFS_PASSWORD=$(openssl rand -hex 8)

echo "==> 2/9 开启 BBR"
modprobe tcp_bbr 2>/dev/null || true
echo tcp_bbr > /etc/modules-load.d/bbr.conf
cat > /etc/sysctl.d/99-bbr.conf <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
sysctl --system >/dev/null 2>&1 || true
CC=$(sysctl -n net.ipv4.tcp_congestion_control)
echo "    拥塞控制: ${CC}"
[[ "$CC" == "bbr" ]] || echo "    WARN: BBR 未生效，检查 lsmod | grep bbr"

echo "==> 3/9 用户与目录"
id hysteria >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin hysteria
mkdir -p /etc/hysteria /etc/sing-box
usermod -d /etc/hysteria -s /usr/sbin/nologin hysteria

echo "==> 4/9 自签证书 (CN=$SNI)"
openssl ecparam -genkey -name prime256v1 -out /etc/hysteria/key.pem
openssl req -new -x509 -days 3650 -key /etc/hysteria/key.pem \
  -out /etc/hysteria/cert.pem -subj "/CN=${SNI}"
cp /etc/hysteria/cert.pem /etc/hysteria/key.pem /etc/sing-box/
chown -R hysteria:hysteria /etc/hysteria
chmod 644 /etc/hysteria/cert.pem /etc/hysteria/key.pem
chmod 644 /etc/sing-box/cert.pem
chmod 600 /etc/sing-box/key.pem

echo "==> 5/9 安装 Hysteria2 $HY_VERSION"
if ! command -v hysteria >/dev/null 2>&1; then
  ARCH=$(uname -m); [[ "$ARCH" == "x86_64" ]] && ARCH="amd64"
  curl -fsSL -o /usr/local/bin/hysteria \
    "https://github.com/apernet/hysteria/releases/download/app/${HY_VERSION}/hysteria-linux-${ARCH}" \
    || { echo "下载失败，请手动放置 /usr/local/bin/hysteria"; exit 1; }
  chmod +x /usr/local/bin/hysteria
fi
hysteria version | head -n 1

write_hy_config() {
  local port="$1" out="$2"
  cat > "$out" <<EOF
listen: :${port}

tls:
  cert: /etc/hysteria/cert.pem
  key: /etc/hysteria/key.pem

auth:
  type: password
  password: ${PASSWORD}

masquerade:
  type: proxy
  proxy:
    url: https://${SNI}/
    rewriteHost: true

bandwidth:
  up: 30 mbps
  down: 30 mbps

obfs:
  type: salamander
  salamander:
    password: ${OBFS_PASSWORD}

ignoreClientBandwidth: true
EOF
}
write_hy_config 24443 /etc/hysteria/config.yaml
write_hy_config 443   /etc/hysteria/config-443.yaml

echo "==> 6/9 systemd: hysteria ×2"
cat > /etc/systemd/system/hysteria-server.service <<'EOF'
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
EOF
sed 's#config.yaml#config-443.yaml#; s#UDP 24443#UDP 443#' \
  /etc/systemd/system/hysteria-server.service \
  > /etc/systemd/system/hysteria-server-443.service

echo "==> 7/9 安装 sing-box $SB_VERSION"
if [[ ! -x /usr/local/bin/sing-box ]]; then
  TMP=$(mktemp -d)
  curl -fsSL -o "$TMP/sb.tar.gz" \
    "https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-amd64.tar.gz"
  tar xzf "$TMP/sb.tar.gz" -C "$TMP"
  install -m 755 "$TMP"/sing-box-*/sing-box /usr/local/bin/sing-box
  rm -rf "$TMP"
fi
/usr/local/bin/sing-box version | head -n 1

cat > /etc/sing-box/config.json <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "inbounds": [
    {
      "type": "trojan",
      "tag": "trojan-tls",
      "listen": "::",
      "listen_port": 443,
      "users": [{ "password": "${PASSWORD}" }],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "certificate_path": "/etc/sing-box/cert.pem",
        "key_path": "/etc/sing-box/key.pem"
      },
      "multiplex": { "enabled": true, "padding": true }
    }
  ],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
EOF

cat > /etc/systemd/system/sing-box-trojan.service <<'EOF'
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
EOF

echo "==> 8/9 启动"
systemctl daemon-reload
systemctl disable --now sing-box 2>/dev/null || true
systemctl enable --now hysteria-server hysteria-server-443 sing-box-trojan
sleep 3

for s in hysteria-server hysteria-server-443 sing-box-trojan; do
  printf "    %-24s %s\n" "$s" "$(systemctl is-active "$s")"
done
echo "    监听:"
ss -tulnp | grep -E ':(443|24443)[[:space:]]' || true

echo "==> 9/9 完成"
cat <<TXT

服务器 IP : ${PUBLIC_IP}
密码      : ${PASSWORD}
混淆密码  : ${OBFS_PASSWORD}
SNI       : ${SNI}

节点清单（客户端）:
  ${PREFIX}-自建      hysteria2  udp/${PUBLIC_IP}:24443
  ${PREFIX}-自建-443  hysteria2  udp/${PUBLIC_IP}:443
  ${PREFIX}-TCP443    trojan     tcp/${PUBLIC_IP}:443

⚠️ 还差一步: 到云控制台防火墙放行
   TCP 22 / TCP 443 / UDP 443 / UDP 24443 / ICMP
   （另装订阅服务时再加 TCP 80）

⚠️ 客户端注意: skip-cert-verify 必须为 true；不要填 up/down 带宽。
TXT
