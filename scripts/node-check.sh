#!/usr/bin/env bash
# 服务端自检：在服务器上执行（Debian 12）
# 用法: bash node-check.sh [订阅token]
set -uo pipefail

TOKEN="${1:-}"
ok(){ printf "  \033[32mOK\033[0m   %s\n" "$1"; }
bad(){ printf "  \033[31mFAIL\033[0m %s\n" "$1"; }
warn(){ printf "  \033[33mWARN\033[0m %s\n" "$1"; }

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

echo "== 3. 证书 =="
for f in /etc/hysteria/cert.pem /etc/hysteria/key.pem /etc/sing-box/cert.pem /etc/sing-box/key.pem; do
  if [[ -f "$f" ]]; then ok "$f 存在 $(stat -c '%U:%G %a' "$f")"; else bad "$f 缺失"; fi
done
openssl x509 -in /etc/hysteria/cert.pem -noout -subject 2>/dev/null | sed 's/^/  /'

echo "== 4. 内核与拥塞控制 =="
CC=$(sysctl -n net.ipv4.tcp_congestion_control)
if [[ "$CC" == "bbr" ]]; then ok "BBR 已启用"; else warn "当前拥塞控制: $CC（建议 bbr）"; fi

echo "== 5. 资源 =="
free -h | awk 'NR<=2{print "  "$0}'
df -h / | awk 'NR==2{print "  磁盘 "$3"/"$2" 已用 "$5}'

echo "== 6. 本机出口 =="
curl -fsS --max-time 8 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null \
  | grep -E '^(ip|loc)=' | sed 's/^/  /' || warn "无法访问 cdn-cgi/trace"

echo "== 7. 订阅（可选）=="
if [[ -n "$TOKEN" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1/${TOKEN}.yaml")
  if [[ "$code" == "200" ]]; then ok "本机订阅 HTTP $code"; else bad "本机订阅 HTTP $code"; fi
fi

echo "== 8. 近期错误日志 =="
journalctl -u hysteria-server -u sing-box-trojan --since "10 min ago" -p err --no-pager 2>/dev/null | tail -n 10 || true
