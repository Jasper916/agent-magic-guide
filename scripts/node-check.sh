#!/usr/bin/env bash
# 服务端自检：在服务器上执行（Debian 12）
# 用法: bash node-check.sh [订阅token]
set -uo pipefail

TOKEN="${1:-}"
ok(){ printf "  \033[32mOK\033[0m   %s\n" "$1"; }
bad(){ printf "  \033[31mFAIL\033[0m %s\n" "$1"; }
warn(){ printf "  \033[33mWARN\033[0m %s\n" "$1"; }

echo "== 1. 服务状态 =="
for s in hysteria-server hysteria-server-443 sing-box-trojan; do
  case "$(systemctl is-active "$s" 2>/dev/null)" in
    active) ok "$s";;
    *) bad "$s ($(systemctl is-active "$s" 2>/dev/null))";;
  esac
done
[[ -n "$TOKEN" ]] && { systemctl is-active --quiet sub-server && ok "sub-server" || bad "sub-server"; }

echo "== 2. 监听端口 =="
LISTEN=$(ss -tulnp 2>/dev/null)
for want in "udp 24443" "udp 443" "tcp 443"; do
  set -- $want
  if echo "$LISTEN" | grep -qE "^$1.*:$2[[:space:]]"; then ok "$1/$2 监听中"; else bad "$1/$2 未监听"; fi
done
[[ -n "$TOKEN" ]] && { echo "$LISTEN" | grep -qE '^tcp.*:80[[:space:]]' && ok "tcp/80 监听中" || warn "tcp/80 未监听（订阅服务）"; }

echo "== 3. 证书 =="
for f in /etc/hysteria/cert.pem /etc/hysteria/key.pem /etc/sing-box/cert.pem /etc/sing-box/key.pem; do
  if [[ -f "$f" ]]; then ok "$f 存在 $(stat -c '%U:%G %a' "$f")"; else bad "$f 缺失"; fi
done
openssl x509 -in /etc/hysteria/cert.pem -noout -subject 2>/dev/null | sed 's/^/  /'

echo "== 4. 内核与拥塞控制 =="
CC=$(sysctl -n net.ipv4.tcp_congestion_control)
[[ "$CC" == "bbr" ]] && ok "BBR 已启用" || warn "当前拥塞控制: $CC（建议 bbr）"

echo "== 5. 资源 =="
free -h | awk 'NR<=2{print "  "$0}'
df -h / | awk 'NR==2{print "  磁盘 "$3"/"$2" 已用 "$5}'

echo "== 6. 本机出口 =="
curl -fsS --max-time 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
  | grep -E '^(ip|loc)=' | sed 's/^/  /' || warn "无法访问 cdn-cgi/trace"

echo "== 7. 订阅（可选）=="
if [[ -n "$TOKEN" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1/${TOKEN}.yaml")
  [[ "$code" == "200" ]] && ok "本机订阅 HTTP $code" || bad "本机订阅 HTTP $code"
fi

echo "== 8. 近期错误日志 =="
journalctl -u hysteria-server -u hysteria-server-443 -u sing-box-trojan --since "10 min ago" -p err --no-pager 2>/dev/null | tail -n 10 || true
