#!/usr/bin/env bash
# 自建节点协议层部署（Debian 12）：只装 Trojan/VLESS/Hysteria2 三入口，
# 不做主机加固（专用用户/关密码登录/自动更新/UDP 缓冲区见 references/deploy.md 二、五节），
# 不装订阅服务与 DERP，不改云控制台防火墙。
#
# 用法:
#   bash deploy.sh <PUBLIC_IP> [NODE_PREFIX]
# 示例:
#   bash deploy.sh 203.0.113.10 JP
#
# 密码不走命令行参数（会进 shell history 与进程列表）:
#   首次部署生成独立随机密码（Hysteria2 / Trojan / 混淆各一）+ VLESS UUID；
#   重跑默认复用现有配置里的凭据，已接入客户端不断连。
#   轮换全部凭据必须显式: ROTATE=1 bash deploy.sh <PUBLIC_IP>（覆盖前会打印警告）
#   也可预先用环境变量注入: HY_PASSWORD / TROJAN_PASSWORD / OBFS_PASSWORD / VLESS_UUID，
#   或交互输入: PROMPT_PASSWORDS=1 bash deploy.sh <PUBLIC_IP>
#   凭据写入 /root/node-credentials.txt（600），终端不回显。
#   环境变量注入注意：写在命令行里会进 shell history，先 `read -s` 读入再 export，
#   或用 PROMPT_PASSWORDS=1 交互输入。脚本会取消这些变量的 export 属性，子进程不继承。
#   可选: TIMEZONE=Asia/Shanghai（默认；TIMEZONE=skip 不改时区）
#         BANDWIDTH_MBPS=30（Hysteria2 带宽上限，按你的套餐峰值改）
#
# ⚠️ 本脚本由一台已验证的东京实例抽象而来，未在全新机器上完整回归。
#    首次执行请逐段核对，或先在一台按小时计费的测试机上跑通。
#
# 部署内容: Trojan TCP443(主力) + VLESS+Vision TCP8443(第二入口, sing-box) + Hysteria2 UDP443(辅助)
# 幂等: 已有配置先备份到 /root/node-backup-<时间戳>/，已有证书与凭据默认复用不重签/不轮换
#       （重签/轮换都会让客户端全断）；含明文密码的配置文件 600、配置目录 700
set -euo pipefail

PUBLIC_IP="${1:?用法: bash deploy.sh <PUBLIC_IP> [NODE_PREFIX]}"
PREFIX="${2:-NODE}"
HY_PASSWORD="${HY_PASSWORD:-}"
TROJAN_PASSWORD="${TROJAN_PASSWORD:-}"
OBFS_PASSWORD="${OBFS_PASSWORD:-}"
VLESS_UUID="${VLESS_UUID:-}"
HY_VERSION="v2.14.0"
SB_VERSION="1.14.8"
SNI="www.bing.com"
HY_CONFIG=/etc/hysteria/config.yaml
SB_CONFIG=/etc/sing-box/config.json
ROTATE="${ROTATE:-0}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"
BANDWIDTH_MBPS="${BANDWIDTH_MBPS:-30}"
export -n HY_PASSWORD TROJAN_PASSWORD OBFS_PASSWORD VLESS_UUID 2>/dev/null || true
# 入参校验：IP/PREFIX 会写进凭据文件与终端输出，拒绝换行/控制字符注入
if [[ ! "$PUBLIC_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  echo "PUBLIC_IP 格式不合规（需 IPv4，如 203.0.113.10）"; exit 1
fi
IFS=. read -r _o1 _o2 _o3 _o4 <<<"$PUBLIC_IP"
for _o in "$_o1" "$_o2" "$_o3" "$_o4"; do
  (( 10#$_o <= 255 )) || { echo "PUBLIC_IP 每段须在 0-255"; exit 1; }
done
unset _o1 _o2 _o3 _o4 _o
[[ "$PREFIX" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || { echo "NODE_PREFIX 仅允许字母数字与 _ -（1-32 位）"; exit 1; }
[[ "$BANDWIDTH_MBPS" =~ ^[0-9]{1,6}$ ]] || { echo "BANDWIDTH_MBPS 须为正整数"; exit 1; }

# 从已有配置解析凭据（幂等复用的依据）。参数为配置文件路径，便于离线测试。
# 解析不到输出空串，由调用方决定报错还是生成，绝不静默轮换。
parse_hy_auth_password() {  # $1=config.yaml，取 auth 段的 password
  [[ -f "$1" ]] || return 0
  awk '/^auth:/{in_s=1;next} /^[^[:space:]#]/{in_s=0}
       in_s && /^[[:space:]]+password[[:space:]]*:/{print $2; exit}' "$1" | tr -d "\"'"
}
parse_hy_obfs_password() {  # $1=config.yaml，取 obfs 段的 password
  [[ -f "$1" ]] || return 0
  awk '/^obfs:/{in_s=1;next} /^[^[:space:]#]/{in_s=0}
       in_s && /^[[:space:]]+password[[:space:]]*:/{print $2; exit}' "$1" | tr -d "\"'"
}
parse_sb_trojan_password() {  # $1=config.json，取第一个 password
  [[ -f "$1" ]] || return 0
  { grep -o '"password"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" || true; } \
    | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/'
}
parse_sb_vless_uuid() {  # $1=config.json，取第一个 uuid
  [[ -f "$1" ]] || return 0
  { grep -o '"uuid"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" || true; } \
    | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/'
}

[[ $EUID -eq 0 ]] || { echo "请用 root 执行"; exit 1; }

echo "==> 1/9 凭据解析与校验（先校验，后动系统；校验失败不留半成品）"
# 凭据来源优先级: 环境变量/交互输入（显式指定）> 已有配置复用（默认，幂等）
#                 > 随机生成（仅首次，或 ROTATE=1 时）
EXISTING_HY_PASSWORD=$(parse_hy_auth_password "$HY_CONFIG")
EXISTING_OBFS_PASSWORD=$(parse_hy_obfs_password "$HY_CONFIG")
EXISTING_TROJAN_PASSWORD=$(parse_sb_trojan_password "$SB_CONFIG")
EXISTING_VLESS_UUID=$(parse_sb_vless_uuid "$SB_CONFIG")
if [[ "$ROTATE" == "1" && ( -f "$HY_CONFIG" || -f "$SB_CONFIG" ) ]]; then
  echo "    ⚠️ ROTATE=1：将轮换全部凭据并覆盖现有配置，已接入客户端将立即断连，"
  echo "       必须同步更新全部客户端配置后才能恢复！"
elif [[ -f "$HY_CONFIG" || -f "$SB_CONFIG" ]]; then
  echo "    检测到已有配置：默认复用现有凭据（轮换请显式 ROTATE=1）"
fi
if [[ "${PROMPT_PASSWORDS:-}" == "1" ]]; then
  [[ -n "$HY_PASSWORD" ]] || { read -rsp "Hysteria2 密码（回车复用现有/随机生成）: " HY_PASSWORD; echo; }
  [[ -n "$TROJAN_PASSWORD" ]] || { read -rsp "Trojan 密码（回车复用现有/随机生成）: " TROJAN_PASSWORD; echo; }
  [[ -n "$OBFS_PASSWORD" ]] || { read -rsp "混淆密码（回车复用现有/随机生成）: " OBFS_PASSWORD; echo; }
fi
# 显式指定与现有不同 = 定向轮换该凭据，覆盖前警告
for _pair in "Hysteria2 密码:$HY_PASSWORD:$EXISTING_HY_PASSWORD" \
             "混淆密码:$OBFS_PASSWORD:$EXISTING_OBFS_PASSWORD" \
             "Trojan 密码:$TROJAN_PASSWORD:$EXISTING_TROJAN_PASSWORD" \
             "VLESS UUID:$VLESS_UUID:$EXISTING_VLESS_UUID"; do
  _name="${_pair%%:*}"; _rest="${_pair#*:}"
  _new="${_rest%%:*}"; _old="${_rest#*:}"
  if [[ -n "$_new" && -n "$_old" && "$_new" != "$_old" ]]; then
    echo "    ⚠️ 显式指定的${_name}与现有配置不同，将覆盖（使用旧值的客户端会断连）"
  fi
done
unset _pair _name _rest _new _old
if [[ "$ROTATE" != "1" ]]; then
  [[ -n "$HY_PASSWORD" ]]     || HY_PASSWORD="$EXISTING_HY_PASSWORD"
  [[ -n "$OBFS_PASSWORD" ]]   || OBFS_PASSWORD="$EXISTING_OBFS_PASSWORD"
  [[ -n "$TROJAN_PASSWORD" ]] || TROJAN_PASSWORD="$EXISTING_TROJAN_PASSWORD"
  [[ -n "$VLESS_UUID" ]]      || VLESS_UUID="$EXISTING_VLESS_UUID"
fi
# 已有配置却解析不到凭据时拒绝静默轮换，停下来让人决定
if [[ -z "$HY_PASSWORD" && -f "$HY_CONFIG" && "$ROTATE" != "1" ]]; then
  echo "错误: 已有 $HY_CONFIG 但解析不到 Hysteria2 密码，拒绝静默轮换。"
  echo "请检查配置格式，或显式 ROTATE=1 轮换 / 用 HY_PASSWORD= 指定新密码。"
  exit 1
fi
if [[ -z "$OBFS_PASSWORD" && -f "$HY_CONFIG" && "$ROTATE" != "1" ]]; then
  echo "错误: 已有 $HY_CONFIG 但解析不到混淆密码，拒绝静默轮换。"
  echo "请检查配置格式，或显式 ROTATE=1 轮换 / 用 OBFS_PASSWORD= 指定新密码。"
  exit 1
fi
if [[ -z "$TROJAN_PASSWORD" && -f "$SB_CONFIG" && "$ROTATE" != "1" ]]; then
  echo "错误: 已有 $SB_CONFIG 但解析不到 Trojan 密码，拒绝静默轮换。"
  echo "请检查配置格式，或显式 ROTATE=1 轮换 / 用 TROJAN_PASSWORD= 指定新密码。"
  exit 1
fi
if [[ -z "$VLESS_UUID" && -f "$SB_CONFIG" && "$ROTATE" != "1" ]]; then
  echo "错误: 已有 $SB_CONFIG 但解析不到 VLESS UUID，拒绝静默轮换。"
  echo "请检查配置格式，或显式 ROTATE=1 轮换 / 用 VLESS_UUID= 指定新 UUID。"
  exit 1
fi
[[ -n "$HY_PASSWORD" ]]     || HY_PASSWORD=$(openssl rand -hex 16)
[[ -n "$TROJAN_PASSWORD" ]] || TROJAN_PASSWORD=$(openssl rand -hex 16)
[[ -n "$OBFS_PASSWORD" ]]   || OBFS_PASSWORD=$(openssl rand -hex 16)
[[ -n "$VLESS_UUID" ]]      || VLESS_UUID=$(cat /proc/sys/kernel/random/uuid)
[[ "$VLESS_UUID" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "VLESS_UUID 格式不合规"; exit 1; }
# 字符集限制：密码要拼进 YAML/JSON，限制为安全字符防坏配置与注入
for _pw in "$HY_PASSWORD" "$TROJAN_PASSWORD" "$OBFS_PASSWORD"; do
  [[ "$_pw" =~ ^[A-Za-z0-9._~+/@-]{12,128}$ ]] || {
    echo "密码不合规：需 12-128 位，仅允许字母数字与 . _ ~ + / @ -（复用/指定的凭据同样须合规）"; exit 1; }
done
unset _pw

echo "==> 2/9 基础环境 + 开启 BBR"
apt update -y
apt install -y curl openssl tar
if [[ "$TIMEZONE" != "skip" ]]; then
  timedatectl set-timezone "$TIMEZONE" || echo "    WARN: 时区设置失败（容器/无 systemd 时常见），不影响节点"
fi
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

echo "==> 3/9 备份已有配置 + 用户与目录"
if [[ -f /etc/sing-box/config.json || -f /etc/hysteria/config.yaml ]]; then
  BK=$(mktemp -d "/root/node-backup-$(date +%Y%m%d%H%M%S)-XXXXXX"); chmod 700 "$BK"
  cp -a /etc/sing-box /etc/hysteria "$BK/" 2>/dev/null || true
  echo "    已有配置已备份到 $BK（回滚: 拷回覆盖后 systemctl restart hysteria-server sing-box-trojan）"
fi
id hysteria >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin hysteria
id singbox  >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin singbox
mkdir -p /etc/hysteria /etc/sing-box
chown hysteria:hysteria /etc/hysteria
chown singbox:singbox /etc/sing-box
# 配置文件含明文密码：目录 700（属主为服务用户，服务可进；其他本地用户不可读不可进）
chmod 700 /etc/hysteria /etc/sing-box

echo "==> 4/9 自签证书 (CN=$SNI)"
if [[ -f /etc/hysteria/key.pem && -f /etc/hysteria/cert.pem ]]; then
  echo "    已有证书，复用不重签（重签会让现有客户端全断）"
elif [[ -f /etc/hysteria/key.pem || -f /etc/hysteria/cert.pem ]]; then
  echo "错误: 证书/私钥只剩一个（key.pem 与 cert.pem 不成对），拒绝静默整对重签"
  echo "      （重签会让现有客户端全断）。请从备份恢复缺失文件，或确认后手动删掉残存文件再重跑。"
  exit 1
else
  # umask 077 生成私钥，避免落盘瞬间全局可读（中断也不会留下可读私钥）
  ( umask 077; openssl ecparam -genkey -name prime256v1 -out /etc/hysteria/key.pem )
  openssl req -new -x509 -days 3650 -key /etc/hysteria/key.pem \
    -out /etc/hysteria/cert.pem -subj "/CN=${SNI}"
fi
# 两服务各一份私钥副本、各自属主、各自 600，不共用靠放宽权限
install -o singbox -g singbox -m 600 /etc/hysteria/key.pem /etc/sing-box/key.pem
install -m 644 /etc/hysteria/cert.pem /etc/sing-box/cert.pem
chown hysteria:hysteria /etc/hysteria/key.pem /etc/hysteria/cert.pem
chmod 600 /etc/hysteria/key.pem
chmod 644 /etc/hysteria/cert.pem

echo "==> 5/9 安装 Hysteria2 $HY_VERSION"
# systemd 单元写死 /usr/local/bin/hysteria：只认这个路径，且版本须与固定版一致，
# PATH 里有旧版/异地版不算装好（重跑即按固定版升级/降级对齐）
if [[ ! -x /usr/local/bin/hysteria ]] || ! /usr/local/bin/hysteria version 2>/dev/null | grep -qF "${HY_VERSION#v}"; then
  [[ -x /usr/local/bin/hysteria ]] && echo "    现有 hysteria 版本与固定版 $HY_VERSION 不一致，按固定版重装"
  case "$(uname -m)" in
    x86_64)  ARCH=amd64; HY_SHA256=fc25edff9948708cb00a4ff01f3bccde677660aca050133bb1ad46c6860362d2 ;;
    aarch64) ARCH=arm64; HY_SHA256=e7c52241299fe85aba11e9d36e85d8d88ddbb5799ac0e33d272219d20e313bab ;;
    *) echo "不支持的架构: $(uname -m)，请手动放置 /usr/local/bin/hysteria"; exit 1 ;;
  esac
  HY_TMP=$(mktemp)  # 不用可预测的 /tmp 固定名，防符号链接预埋
  curl -fsSL --connect-timeout 10 --max-time 300 --retry 3 -o "$HY_TMP" \
    "https://github.com/apernet/hysteria/releases/download/app/${HY_VERSION}/hysteria-linux-${ARCH}" \
    || { echo "下载失败（断网/被墙时先修网络再重跑，配置未被改动）"; rm -f "$HY_TMP"; exit 1; }
  echo "${HY_SHA256}  $HY_TMP" | sha256sum -c - \
    || { echo "Hysteria2 校验失败，拒绝执行"; rm -f "$HY_TMP"; exit 1; }
  install -m 755 "$HY_TMP" /usr/local/bin/hysteria
  rm -f "$HY_TMP"
fi
/usr/local/bin/hysteria version | head -n 1

echo "==> 6/9 安装 sing-box $SB_VERSION（双二进制都就绪后才写配置，下载失败不留半成品）"
if [[ ! -x /usr/local/bin/sing-box ]] || ! /usr/local/bin/sing-box version 2>/dev/null | grep -qF "$SB_VERSION"; then
  [[ -x /usr/local/bin/sing-box ]] && echo "    现有 sing-box 版本与固定版 $SB_VERSION 不一致，按固定版重装"
  case "$(uname -m)" in
    x86_64)  SB_ARCH=amd64; SB_SHA256=6e8f1df4be5a483351e55a2e6ab24e21b7a2c804d2d787a7899c7a969ee9f9b7 ;;
    aarch64) SB_ARCH=arm64; SB_SHA256=26f6c5b2d0b5aa6d7397e55dfe594bdcd4cdb2a40e196bbe01c2acacd111fd70 ;;
    *) echo "不支持的架构: $(uname -m)，请手动放置 /usr/local/bin/sing-box"; exit 1 ;;
  esac
  TMP=$(mktemp -d)
  curl -fsSL --connect-timeout 10 --max-time 300 --retry 3 -o "$TMP/sb.tar.gz" \
    "https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/sing-box-${SB_VERSION}-linux-${SB_ARCH}.tar.gz" \
    || { echo "下载失败（断网/被墙时先修网络再重跑，配置未被改动）"; rm -rf "$TMP"; exit 1; }
  echo "${SB_SHA256}  $TMP/sb.tar.gz" | sha256sum -c - \
    || { echo "sing-box 校验失败，拒绝执行"; rm -rf "$TMP"; exit 1; }
  tar xzf "$TMP/sb.tar.gz" -C "$TMP"
  install -m 755 "$TMP"/sing-box-*/sing-box /usr/local/bin/sing-box
  rm -rf "$TMP"
fi
/usr/local/bin/sing-box version | head -n 1

write_hy_config() {
  local port="$1" out="$2"
  cat > "$out" <<EOF
listen: :${port}

tls:
  cert: /etc/hysteria/cert.pem
  key: /etc/hysteria/key.pem

auth:
  type: password
  password: '${HY_PASSWORD}'

masquerade:
  type: proxy
  proxy:
    url: https://${SNI}/
    rewriteHost: true

bandwidth:
  up: ${BANDWIDTH_MBPS} mbps
  down: ${BANDWIDTH_MBPS} mbps

obfs:
  type: salamander
  salamander:
    password: '${OBFS_PASSWORD}'

ignoreClientBandwidth: true
EOF
}
echo "==> 7/9 写配置与 systemd 单元（hysteria UDP443 辅助口）"
# 原子写：先写同目录临时文件（umask 077 + 600）再 mv 覆盖，
# 中途中断/断电不留截断的半份配置；旧配置已在第 3 步备份
HY_TMP_CONFIG=$(mktemp /etc/hysteria/.config.yaml.XXXXXX)
umask 077
write_hy_config 443 "$HY_TMP_CONFIG"
umask 022
chown hysteria:hysteria "$HY_TMP_CONFIG"
chmod 600 "$HY_TMP_CONFIG"
mv "$HY_TMP_CONFIG" "$HY_CONFIG"
cat > /etc/systemd/system/hysteria-server.service <<'EOF'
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
Restart=on-failure
RestartSec=3
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF

SB_TMP_CONFIG=$(mktemp /etc/sing-box/.config.json.XXXXXX)
umask 077
cat > "$SB_TMP_CONFIG" <<EOF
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
    },
    {
      "type": "vless",
      "tag": "vless-tls",
      "listen": "::",
      "listen_port": 8443,
      "users": [{ "uuid": "${VLESS_UUID}", "flow": "xtls-rprx-vision" }],
      "tls": {
        "enabled": true,
        "server_name": "${SNI}",
        "certificate_path": "/etc/sing-box/cert.pem",
        "key_path": "/etc/sing-box/key.pem"
      }
    }
  ],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
EOF
umask 022
chown singbox:singbox "$SB_TMP_CONFIG"
chmod 600 "$SB_TMP_CONFIG"
mv "$SB_TMP_CONFIG" "$SB_CONFIG"
# 重启前先验配置，验不过不重启（旧服务继续用内存里的旧配置跑，不被坏配置拖下线）
/usr/local/bin/sing-box check -c "$SB_CONFIG" \
  || { echo "错误: sing-box 配置校验未过，未重启服务；旧配置备份见第 3 步目录"; exit 1; }

cat > /etc/systemd/system/sing-box-trojan.service <<'EOF'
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
EOF

echo "==> 8/9 写入凭据文件并启动"
# 先写凭据再重启：启动失败时凭据也已落盘，不会只剩配置文件一份。
# 凭据只落盘 600 文件，终端不回显明文。
CRED_TMP=$(mktemp /root/.node-credentials.XXXXXX)
umask 077
cat > "$CRED_TMP" <<CRED
服务器 IP        : ${PUBLIC_IP}
Hysteria2 密码   : ${HY_PASSWORD}
Trojan 密码      : ${TROJAN_PASSWORD}
VLESS UUID       : ${VLESS_UUID}
混淆密码         : ${OBFS_PASSWORD}
SNI              : ${SNI}
CRED
chmod 600 "$CRED_TMP"
mv "$CRED_TMP" /root/node-credentials.txt
umask 022
systemctl daemon-reload
if systemctl cat sing-box.service >/dev/null 2>&1; then
  echo "    ⚠️ 检测到发行版 sing-box.service，将停用它避免与 sing-box-trojan 抢 443"
  echo "       （若它在跑你自己的其它配置，先 Ctrl-C 中止并手动处理）"
  systemctl disable --now sing-box || true
fi
systemctl enable hysteria-server sing-box-trojan \
  || { echo "错误: systemctl enable 失败（服务不会开机自启），部署未完成"; exit 1; }
systemctl restart hysteria-server sing-box-trojan || true
# 轮询等 active（最长约 15 秒），不靠固定 sleep 猜启动速度
for _i in $(seq 1 15); do
  if systemctl is-active --quiet hysteria-server && systemctl is-active --quiet sing-box-trojan; then
    break
  fi
  sleep 1
done
unset _i

FAILED=0
for s in hysteria-server sing-box-trojan; do
  state=$(systemctl is-active "$s" 2>/dev/null || true)
  printf "    %-24s %s\n" "$s" "$state"
  [[ "$state" == "active" ]] || FAILED=1
done
echo "    监听:"
ss -tulnp | grep -E ':(443|8443)[[:space:]]' || true
if [[ "$FAILED" -ne 0 ]]; then
  echo "错误: 服务未全部 active，部署未完成（凭据已写入 /root/node-credentials.txt，600）。"
  echo "排查: journalctl -u hysteria-server -u sing-box-trojan -n 50 --no-pager"
  exit 1
fi

echo "==> 9/9 完成"
cat <<TXT

服务器 IP : ${PUBLIC_IP}
SNI       : ${SNI}
凭据已写入 /root/node-credentials.txt（600），请妥善保管、勿外传，终端不回显明文。

节点清单（客户端）:
  ${PREFIX}-TCP443    trojan     tcp/${PUBLIC_IP}:443   (主力)
  ${PREFIX}-VLESS8443 vless      tcp/${PUBLIC_IP}:8443  (第二入口)
  ${PREFIX}-自建-443  hysteria2  udp/${PUBLIC_IP}:443   (辅助)

⚠️ 还差一步: 到云控制台防火墙放行
   TCP 22 / TCP 443 / TCP 8443 / UDP 443 / ICMP
   （另装订阅服务时再加 TCP 80）

⚠️ 客户端注意: skip-cert-verify 必须为 true；不要填 up/down 带宽。
TXT
