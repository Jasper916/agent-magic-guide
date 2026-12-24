#!/usr/bin/env bash
# 自建节点一键部署（Debian 12）
#
# 用法:
#   bash deploy.sh <PUBLIC_IP> [NODE_PREFIX]
# 示例:
#   bash deploy.sh 203.0.113.10 JP
#
# 密码不走命令行参数（会进 shell history 与进程列表）:
#   默认生成两个独立随机密码（Hysteria2 / Trojan 各一）+ 随机混淆密码，
#   写入 /root/node-credentials.txt（600），终端不回显。
#   也可预先用环境变量注入: HY_PASSWORD / TROJAN_PASSWORD / OBFS_PASSWORD，
#   或交互输入: PROMPT_PASSWORDS=1 bash deploy.sh <PUBLIC_IP>
#
# ⚠️ 本脚本由一台已验证的东京实例抽象而来，未在全新机器上完整回归。
#    首次执行请逐段核对，或先在一台按小时计费的测试机上跑通。
#
# 部署内容: Hysteria2(UDP 24443) + Hysteria2(UDP 443) + Trojan/TCP443(sing-box)
set -euo pipefail

PUBLIC_IP="${1:?用法: bash deploy.sh <PUBLIC_IP> [NODE_PREFIX]}"
PREFIX="${2:-NODE}"
HY_PASSWORD="${HY_PASSWORD:-}"
TROJAN_PASSWORD="${TROJAN_PASSWORD:-}"
OBFS_PASSWORD="${OBFS_PASSWORD:-}"
HY_VERSION="v2.14.0"
SB_VERSION="1.14.8"
SNI="www.bing.com"

[[ $EUID -eq 0 ]] || { echo "请用 root 执行"; exit 1; }

echo "==> 1/9 基础环境"
apt update -y
apt install -y curl wget openssl unzip tar
timedatectl set-timezone Asia/Shanghai || true
# 密码获取：环境变量 > 交互输入(PROMPT_PASSWORDS=1) > 随机生成；两协议独立
if [[ "${PROMPT_PASSWORDS:-}" == "1" ]]; then
  [[ -n "$HY_PASSWORD" ]] || { read -rsp "Hysteria2 密码（回车随机生成）: " HY_PASSWORD; echo; }
  [[ -n "$TROJAN_PASSWORD" ]] || { read -rsp "Trojan 密码（回车随机生成）: " TROJAN_PASSWORD; echo; }
fi
[[ -n "$HY_PASSWORD" ]] || HY_PASSWORD=$(openssl rand -hex 16)
[[ -n "$TROJAN_PASSWORD" ]] || TROJAN_PASSWORD=$(openssl rand -hex 16)
[[ -n "$OBFS_PASSWORD" ]] || OBFS_PASSWORD=$(openssl rand -hex 16)
# 字符集限制：密码要拼进 YAML/JSON，限制为安全字符防坏配置与注入
for _pw in "$HY_PASSWORD" "$TROJAN_PASSWORD" "$OBFS_PASSWORD"; do
  [[ "$_pw" =~ ^[A-Za-z0-9._~+/@-]{12,128}$ ]] || {
    echo "密码不合规：需 12-128 位，仅允许字母数字与 . _ ~ + / @ -"; exit 1; }
done
unset _pw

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
# 两服务各一份私钥副本、各自属主、各自 600，不共用靠放宽权限
install -o root -g root -m 600 /etc/hysteria/key.pem /etc/sing-box/key.pem
install -m 644 /etc/hysteria/cert.pem /etc/sing-box/cert.pem
chown hysteria:hysteria /etc/hysteria/key.pem /etc/hysteria/cert.pem
chmod 600 /etc/hysteria/key.pem
chmod 644 /etc/hysteria/cert.pem

echo "==> 5/9 安装 Hysteria2 $HY_VERSION"
if ! command -v hysteria >/dev/null 2>&1; then
  case "$(uname -m)" in
    x86_64)  ARCH=amd64; HY_SHA256=fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2 ;;
    aarch64) ARCH=arm64; HY_SHA256=e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab ;;
    *) echo "不支持的架构: $(uname -m)，请手动放置 /usr/local/bin/hysteria"; exit 1 ;;
  esac
  curl -fsSL -o /tmp/hysteria.dl \
    "https://github.com/apernet/hysteria/releases/download/app/${HY_VERSION}/hysteria-linux-${ARCH}" \
    || { echo "下载失败，请手动放置 /usr/local/bin/hysteria"; exit 1; }
  echo "${HY_SHA256}  /tmp/hysteria.dl" | sha256sum -c - \
    || { echo "Hysteria2 校验失败，拒绝执行"; rm -f /tmp/hysteria.dl; exit 1; }
  install -m 755 /tmp/hysteria.dl /usr/local/bin/hysteria
  rm -f /tmp/hysteria.dl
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
  password: ${HY_PASSWORD}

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
  case "$(uname -m)" in
    x86_64)  SB_ARCH=amd64; SB_SHA256=6e8f1df4be5a483351e55a2e6ab24e21b7a2c804d2d787a7899c7a969ee9f9b7 ;;
    aarch64) SB_ARCH=arm64; SB_SHA256=26f6c5b2d0b5aa6d7397e55dfe594bdcd4cdb2a40e196bbe01c2acacd111fd70 ;;
    *) echo "不支持的架构: $(uname -m)，请手动放置 /usr/local/bin/sing-box"; exit 1 ;;
  esac
  TMP=$(mktemp -d)
  curl -fsSL -o "$TMP/sb.tar.gz" \
    "https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-${SB_ARCH}.tar.gz"
  echo "${SB_SHA256}  $TMP/sb.tar.gz" | sha256sum -c - \
    || { echo "sing-box 校验失败，拒绝执行"; rm -rf "$TMP"; exit 1; }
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
      "users": [{ "password": "${TROJAN_PASSWORD}" }],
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
# 凭据只落盘 600 文件，终端不回显明文
umask 077
cat > /root/node-credentials.txt <<CRED
服务器 IP        : ${PUBLIC_IP}
Hysteria2 密码   : ${HY_PASSWORD}
Trojan 密码      : ${TROJAN_PASSWORD}
混淆密码         : ${OBFS_PASSWORD}
SNI              : ${SNI}
CRED
chmod 600 /root/node-credentials.txt
cat <<TXT

服务器 IP : ${PUBLIC_IP}
SNI       : ${SNI}
凭据已写入 /root/node-credentials.txt（600），请妥善保管、勿外传，终端不回显明文。

节点清单（客户端）:
  ${PREFIX}-自建      hysteria2  udp/${PUBLIC_IP}:24443
  ${PREFIX}-自建-443  hysteria2  udp/${PUBLIC_IP}:443
  ${PREFIX}-TCP443    trojan     tcp/${PUBLIC_IP}:443

⚠️ 还差一步: 到云控制台防火墙放行
   TCP 22 / TCP 443 / UDP 443 / UDP 24443 / ICMP
   （另装订阅服务时再加 TCP 80）

⚠️ 客户端注意: skip-cert-verify 必须为 true；不要填 up/down 带宽。
TXT
