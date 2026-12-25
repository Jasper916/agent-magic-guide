#!/usr/bin/env bash
# 服务端自检：在服务器上以 root 执行（Debian 12；配置目录 700，非 root 读不到权限信息）
# 用法: bash node-check.sh
# 订阅 token 不要放命令行参数（进进程列表与 shell history），用环境变量或交互输入:
#   SUB_TOKEN=<token> bash node-check.sh    # 或 SUB_TOKEN_PROMPT=1 bash node-check.sh
# 输出含出口 IP 与监听信息，贴到公开渠道前先脱敏。
set -uo pipefail

TOKEN="${SUB_TOKEN:-}"
export -n SUB_TOKEN 2>/dev/null || true
if [[ -n "${1:-}" ]]; then
  echo "WARN: 命令行参数里的 token 会进进程列表与 history，已忽略；请改用 SUB_TOKEN 环境变量" >&2
fi
if [[ "${SUB_TOKEN_PROMPT:-}" == "1" && -z "$TOKEN" ]]; then
  read -rsp "订阅 token（不回显）: " TOKEN; echo
fi
if [[ -n "$TOKEN" && ! "$TOKEN" =~ ^[A-Za-z0-9_-]{8,128}$ ]]; then
  echo "FAIL 订阅 token 格式不合规（仅字母数字与 _ -）"; exit 1
fi
# 路径可经环境变量覆盖（离线测试用），默认即生产路径
HY_CONFIG="${HY_CONFIG:-/etc/hysteria/config.yaml}"
SB_CONFIG="${SB_CONFIG:-/etc/sing-box/config.json}"
HY_DIR="${HY_DIR:-/etc/hysteria}"
SB_DIR="${SB_DIR:-/etc/sing-box}"
FAIL_COUNT=0
ok(){ printf "  \033[32mOK\033[0m   %s\n" "$1"; }
bad(){ printf "  \033[31mFAIL\033[0m %s\n" "$1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
warn(){ printf "  \033[33mWARN\033[0m %s\n" "$1"; }
# 配置文件含明文密码：必须是 600 且属主为服务用户，否则报错
check_config_perm() {  # $1=文件 $2=期望属主
  local f="$1" owner="$2" mode actual_owner
  if [[ ! -f "$f" ]]; then bad "$f 缺失"; return; fi
  mode=$(stat -c '%a' "$f")
  actual_owner=$(stat -c '%U' "$f")
  if [[ "$mode" != "600" ]]; then
    bad "$f 权限 $mode（应为 600，含明文密码；修复: chown $owner $f && chmod 600 $f）"
  elif [[ "$actual_owner" != "$owner" ]]; then
    bad "$f 属主 $actual_owner（应为 $owner，否则服务读不到或权限过宽）"
  else
    ok "$f 权限 600 属主 $owner"
  fi
}
check_dir_perm() {  # $1=目录：其他用户不得有任何权限
  local d="$1" mode
  if [[ ! -d "$d" ]]; then bad "$d 缺失"; return; fi
  mode=$(stat -c '%a' "$d")
  if (( (8#$mode & 8#007) != 0 )); then
    bad "$d 权限 $mode（其他用户可访问，应收紧到 700；修复: chmod 700 $d）"
  else
    ok "$d 权限 $mode（其他用户不可访问）"
  fi
}

echo "== 1. 服务状态 =="
for s in hysteria-server sing-box-trojan; do
  case "$(systemctl is-active "$s" 2>/dev/null)" in
    active) ok "$s";;
    *) bad "$s ($(systemctl is-active "$s" 2>/dev/null))";;
  esac
done
if [[ -n "$TOKEN" ]]; then
  if systemctl is-active --quiet sub-server; then ok "sub-server"; else bad "sub-server"; fi
fi

echo "== 2. 监听端口 =="
LISTEN=$(ss -tulnp 2>/dev/null)
for want in "tcp 443" "tcp 8443" "udp 443"; do
  proto="${want%% *}"; port="${want##* }"
  if grep -qE "^${proto}.*:${port}[[:space:]]" <<<"$LISTEN"; then ok "$proto/$port 监听中"; else bad "$proto/$port 未监听"; fi
done
if [[ -n "$TOKEN" ]]; then
  if grep -qE '^tcp.*:80[[:space:]]' <<<"$LISTEN"; then ok "tcp/80 监听中"; else warn "tcp/80 未监听（订阅服务）"; fi
fi

echo "== 3. 配置文件权限与证书 =="
check_config_perm "$HY_CONFIG" hysteria
check_config_perm "$SB_CONFIG" singbox
check_dir_perm "$HY_DIR"
check_dir_perm "$SB_DIR"
for f in /etc/hysteria/cert.pem /etc/sing-box/cert.pem; do
  if [[ -f "$f" ]]; then ok "$f 存在 $(stat -c '%U:%G %a' "$f")"; else bad "$f 缺失"; fi
done
check_config_perm /etc/hysteria/key.pem hysteria
check_config_perm /etc/sing-box/key.pem singbox
if [[ -f /etc/hysteria/cert.pem ]]; then
  if openssl x509 -in /etc/hysteria/cert.pem -noout -checkend 2592000 >/dev/null 2>&1; then
    ok "证书 30 天内不过期"
  else
    bad "证书已过期或 30 天内到期（客户端会全断；重签需同步更新客户端，见 operations.md）"
  fi
fi
openssl x509 -in /etc/hysteria/cert.pem -noout -subject -enddate 2>/dev/null | sed 's/^/  /'

echo "== 4. 内核与拥塞控制 =="
CC=$(sysctl -n net.ipv4.tcp_congestion_control)
if [[ "$CC" == "bbr" ]]; then ok "BBR 已启用"; else warn "当前拥塞控制: $CC（建议 bbr）"; fi

echo "== 5. 资源 =="
free -h | awk 'NR<=2{print "  "$0}'
df -h / | awk 'NR==2{print "  磁盘 "$3"/"$2" 已用 "$5}'
DISK_USE=$(df -P / | awk 'NR==2{gsub(/%/,"",$5); print $5}')
if [[ "$DISK_USE" =~ ^[0-9]+$ ]] && (( DISK_USE >= 90 )); then
  bad "根分区已用 ${DISK_USE}%（>=90%，日志/备份会先把服务拖死）"
elif [[ "$DISK_USE" =~ ^[0-9]+$ ]]; then
  ok "根分区已用 ${DISK_USE}%"
fi

echo "== 6. 本机出口 =="
curl -fsS --max-time 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
  | grep -E '^(ip|loc)=' | sed 's/^/  /' || warn "无法访问 cdn-cgi/trace"

echo "== 7. 订阅（可选）=="
if [[ -z "$TOKEN" ]]; then
  echo "  未提供 SUB_TOKEN，跳过订阅检查（本组不计入通过判定）"
fi
if [[ -n "$TOKEN" ]]; then
  # token 经 curl 配置从 stdin 传入，不进进程列表
  code=$(printf 'url = "http://127.0.0.1/%s.yaml"\n' "$TOKEN" \
    | curl -s -K - -o /dev/null -w '%{http_code}' --max-time 8)
  if [[ "$code" == "200" ]]; then ok "本机订阅 HTTP $code"; else bad "本机订阅 HTTP $code"; fi
fi

echo "== 8. 近期错误日志 =="
ERR_LOG=$(journalctl -u hysteria-server -u sing-box-trojan --since "10 min ago" -p err --no-pager 2>/dev/null | grep -v '^-- No entries' | tail -n 10 || true)
if [[ -n "$ERR_LOG" ]]; then
  warn "近 10 分钟有错误日志（不自动判 FAIL，请人工看）："
  printf '%s\n' "$ERR_LOG" | sed 's/^/  /'
else
  ok "近 10 分钟无错误日志"
fi

if [[ "$FAIL_COUNT" -ne 0 ]]; then
  echo "自检未通过：$FAIL_COUNT 项 FAIL"
  exit 1
fi
echo "自检通过：无 FAIL 项"
