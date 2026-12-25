#!/usr/bin/env python3
"""提交前泄露扫描：发现真实 IP、密钥、凭据、邮箱、手机号、个人路径/域名就拦下提交。

用法:
    python3 tools/leak-scan.py .            # 扫描整个仓库
    python3 tools/leak-scan.py SKILL.md     # 扫描单个文件

退出码 0 = 干净，1 = 发现问题。报告只给位置与类别，绝不回显疑似密钥值。

设计取向：宁可误报让人确认，不可漏报给虚假保证。
- 注释行、引用行（>、// 开头）同样扫描，密钥藏在注释里一样是泄露。
- URL 只豁免其本身的长串结构，URL 里的订阅 token、userinfo 密码照样查；
  URL 之外的长串照样查。
- 占位符必须整值匹配（<PASSWORD>、${VAR}、your-xxx 等），
  值里仅仅含有 test/example 子串不放行。
- 域名走白名单：文档示例域名与已知合法链接放行，其余域名一律报出
  请提交者确认非个人域名；确认合法后把域名加进 DOMAIN_ALLOW_SUFFIX。
- 已知局限（绿灯不是绝对保证）：不扫二进制文件（图片/PDF/zip 的元数据与
  内嵌文本）、不扫 git 提交元数据（author 邮箱）、拆行/编码过的凭据、
  纯字母长串与内网 IP 段（示例常用）可能放行。提交前仍需人工过目 diff。
"""
import ipaddress
import os
import re
import subprocess
import sys

SKIP_DIRS = {".git", "__pycache__", "node_modules", ".venv", "dist", "build"}
SKIP_EXT = {".png", ".jpg", ".jpeg", ".gif", ".ico", ".zip", ".gz", ".exe", ".pdf"}

# 允许出现的 IP（公共 DNS 与文档示例段）
IP_ALLOW = {
    "127.0.0.1", "0.0.0.0", "255.255.255.255",
    "1.1.1.1", "8.8.8.8", "8.8.4.4", "9.9.9.9",
    "223.5.5.5", "223.6.6.6", "119.29.29.29", "114.114.114.114",
}
IP_DOC_RANGES = ("192.0.2.", "198.51.100.", "203.0.113.")
IP_PRIVATE = ("10.", "127.", "172.16.", "172.17.", "172.18.", "172.19.",
              "172.20.", "172.21.", "172.22.", "172.23.", "172.24.", "172.25.",
              "172.26.", "172.27.", "172.28.", "172.29.", "172.30.", "172.31.",
              "192.168.", "198.18.", "198.19.")

# 允许出现的邮箱

# 允许出现的域名（后缀匹配，含其子域名）：文档示例 + 本仓合法外链。
# 新增合法外链域名时加到这里；个人域名不要加，用占位符代替。
DOMAIN_ALLOW_SUFFIX = (
    "example.com", "example.org", "example.net", "example.invalid", "localhost",
    "github.com", "githubusercontent.com", "bing.com", "cloudflare.com",
    "google.com", "google.dev", "googleapis.com", "gstatic.com",
    "openai.com", "anthropic.com", "chatgpt.com", "claude.ai",
    "antigravity.google", "alipay.com", "creativecommons.org",
    "hy2.sh", "ip.sb", "recaptcha.net", "debian.org", "tailscale.com",
)
# 占位域名标签（整标签匹配）：derp.your-domain.com 之类
DOMAIN_PLACEHOLDER_LABELS = {"example", "your-domain", "yourdomain", "placeholder"}

# 个人路径里允许的通用用户名
PATH_USER_ALLOW = {"user", "username", "youruser", "your-user", "example",
                   "public", "default", "runner", "deploy", "admin", "ubuntu", "debian"}

RE_IPV4 = re.compile(r"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])")
RE_PRIVKEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
RE_UUID = re.compile(
    r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
RE_SECRET = re.compile(
    r"""(?i)(?<![A-Za-z_])["']?(?:password|passwd|pwd|token|secret|api[_-]?key|access[_-]?key|private[_-]?key)["']?"""
    r"""\s*[:=]\s*["']?([^"'\s,}\]&;#`]+)""")
# IPv6 候选（压缩与完整式），再用 ipaddress 校验真伪，避免误报时间/版本号
RE_IPV6_CAND = re.compile(r"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?![0-9A-Fa-f:])")
RE_WIN_NUMERIC_PATH = re.compile(r"(?i)\b[A-Za-z]:[\\/]\d{4,}(?=[\\/]|\s|$)")
RE_EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
RE_PHONE = re.compile(r"(?<!\d)1[3-9]\d{9}(?!\d)")
RE_TOKEN = re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})\b")
RE_B64 = re.compile(r"\b[A-Za-z0-9+/]{40,}={0,2}\b")
RE_HEX = re.compile(r"\b[0-9a-fA-F]{32,}\b")
RE_URL = re.compile(r"https?://[^\s\"'`)>\]]+")
RE_DOMAIN = re.compile(
    r"(?<![A-Za-z0-9_.@-])(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+"
    r"(?:com|net|org|io|dev|cn|xyz|top|site|online|cloud|me|cc|info|biz|app|ai|sb|google|fun|link|live|wang|icu|store|tech|club|vip|pro|mobi|asia|gov|edu|mil|int|travel|blog|shop|website|network|systems|solutions|love|video|games|international|technology|fashion)"
    r"(?![A-Za-z0-9-])")
RE_HOME_PATH = re.compile(r"/(?:home|Users)/([A-Za-z0-9._-]+)(?=/|[\s\"'`]|$)")
RE_WIN_PATH = re.compile(r"(?i)\b[A-Za-z]:[\\/]Users[\\/]([A-Za-z0-9._-]+)(?=[\\/]|[\s\"'`]|$)")

# 占位符整值：精确词或整值模式。含 test/example 子串但整值不是占位符的，不放行。
PLACEHOLDER_EXACT = {
    "test", "example", "placeholder", "changeme", "change-me", "password",
    "passwd", "redacted", "todo", "none", "null", "true", "false",
    "required", "optional", "...", "…", "*",
}
PLACEHOLDER_RE = re.compile(
    r"""(?ix)^(?:
        <[^>]*>                      # <PASSWORD>
        | \$\{[^}]*\}?               # ${VAR}（捕获可能截掉右括号）
        | \$\([^)]*\)?               # $(cmd)
        | \{\{[^}]*\}\}?             # {{var}}
        | x{3,} | \*{3,} | \.{3,} | …+
        | (?:your|example|placeholder|change[-_ ]?me)[-_]  # your-xxx / example_xxx
          [A-Za-z0-9._~-]*
        | [A-Za-z0-9._~-]*[-_](?:example|placeholder)
    )$""")


def is_placeholder(value: str) -> bool:
    v = value.strip().strip('"').strip("'").strip("`").lower()
    if v in PLACEHOLDER_EXACT:
        return True
    return bool(PLACEHOLDER_RE.match(v))


def ip_allowed(ip: str) -> bool:
    if ip in IP_ALLOW:
        return True
    if ip.startswith(IP_DOC_RANGES) or ip.startswith(IP_PRIVATE):
        return True
    parts = ip.split(".")
    if not all(0 <= int(p) <= 255 for p in parts):
        return True
    # 100.64.0.0/10 CGNAT 共享地址空间（含 Tailscale 网段），非公网 IP
    return parts[0] == "100" and 64 <= int(parts[1]) <= 127


def email_allowed(email: str) -> bool:
    local, _, domain = email.lower().rpartition("@")
    if domain in ("example.com", "example.org", "example.net"):
        return True
    # github noreply：整域名精确匹配，子串命中（伪装成示例域名的长域名）不放行
    return (domain == "users.noreply.github.com"
            or (domain == "github.com" and local == "noreply"))


def ipv6_problems(line: str):
    out = []
    for cand in RE_IPV6_CAND.findall(line):
        if cand.count(":") < 2:
            continue
        # APT::Periodic、C++ 作用域等代码语法不是 IPv6：要求含数字，
        # 或为完整式（7 个冒号）。纯字母压缩式 IPv6 可能漏报，已知局限。
        if not any(c.isdigit() for c in cand) and cand.count(":") < 7:
            continue
        try:
            addr = ipaddress.IPv6Address(cand)
        except ValueError:
            continue
        if addr.is_loopback or addr.is_link_local or addr.is_private \
                or addr.is_unspecified or addr in ipaddress.IPv6Network("2001:db8::/32"):
            continue
        out.append(cand)
    return out


def domain_allowed(domain: str) -> bool:
    d = domain.lower().rstrip(".")
    labels = d.split(".")
    if any(label in DOMAIN_PLACEHOLDER_LABELS or label.startswith("your-")
           for label in labels):
        return True
    return any(d == suffix or d.endswith("." + suffix)
               for suffix in DOMAIN_ALLOW_SUFFIX)


def uuid_is_placeholder(uuid: str) -> bool:
    if uuid.lower() in ("123e4567-e89b-12d3-a456-426614174000",):  # RFC 示例 UUID
        return True
    hex_digits = uuid.replace("-", "").lower()
    return len(set(hex_digits)) == 1  # 全零 UUID 等重复字符占位


def url_problems(url: str):
    """查 URL 内部：主机域名、userinfo 密码、路径/查询里的长 token。"""
    problems = []
    rest = url.split("://", 1)[1]
    host, _, tail = rest.partition("/")
    if "@" in host:
        userinfo, _, host = host.rpartition("@")
        if ":" in userinfo:
            _, _, pw = userinfo.partition(":")
            if pw and not is_placeholder(pw) and pw.lower() not in (
                    "pass", "password", "passwd"):
                problems.append("URL 里疑似明文密码（值已隐藏）")
    host = host.split(":")[0].strip("<>[]")
    if host and not RE_IPV4.fullmatch(host) and "." in host \
            and not domain_allowed(host):
        problems.append("URL 主机为未在白名单的域名（请确认非个人域名，值已隐藏）")
    for seg in re.split(r"[/\?&#=]", tail):
        seg = re.sub(r"\.(yaml|yml|json|txt|html?)$", "", seg)
        if re.fullmatch(r"[0-9a-fA-F]{24,}", seg):
            problems.append("URL 里疑似订阅/访问 token（值已隐藏）")
            break
        if len(seg) >= 32 and re.fullmatch(r"[A-Za-z0-9+/=_-]+", seg) \
                and any(c.isdigit() for c in seg) \
                and any(c.isalpha() for c in seg) \
                and not is_placeholder(seg):
            problems.append("URL 里疑似订阅/访问 token（值已隐藏）")
            break
    return problems


def scan_text(path: str, text: str):
    problems = []
    for lineno, line in enumerate(text.splitlines(), 1):
        # 不跳过注释/引用行：密钥藏在注释里一样是泄露
        for ip in RE_IPV4.findall(line):
            if not ip_allowed(ip):
                problems.append((path, lineno, "疑似真实公网 IP（值已隐藏）"))
        for _v6 in ipv6_problems(line):
            problems.append((path, lineno, "疑似真实公网 IPv6（值已隐藏）"))
        if RE_WIN_NUMERIC_PATH.search(line):
            problems.append((path, lineno, "疑似个人路径（值已隐藏）"))
        if RE_PRIVKEY.search(line):
            problems.append((path, lineno, "私钥内容"))
        for uuid in RE_UUID.findall(line):
            if not uuid_is_placeholder(uuid):
                problems.append((path, lineno, "疑似 UUID 凭据（值已隐藏）"))
        for m in RE_SECRET.finditer(line):
            value = m.group(1)
            if len(value) >= 6 and not is_placeholder(value):
                problems.append((path, lineno, "疑似明文密码/令牌（值已隐藏）"))
        for email in RE_EMAIL.findall(line):
            if not email_allowed(email):
                problems.append((path, lineno, "疑似真实邮箱（值已隐藏）"))
        for phone in RE_PHONE.findall(line):
            problems.append((path, lineno, "疑似手机号（值已隐藏）"))
        if RE_TOKEN.search(line):
            problems.append((path, lineno, "疑似访问令牌"))
        for pattern in (RE_HOME_PATH, RE_WIN_PATH):
            for user in pattern.findall(line):
                if user.lower() not in PATH_USER_ALLOW \
                        and not is_placeholder(user):
                    problems.append((path, lineno, "疑似个人路径（值已隐藏）"))
        # URL：只豁免 URL 本身的长串结构，内部 token/密码/域名照查；
        # URL 之外的文本继续查长串与裸域名。
        urls = RE_URL.findall(line)
        for url in urls:
            for reason in url_problems(url):
                problems.append((path, lineno, reason))
        rest = line
        for url in urls:
            rest = rest.replace(url, " ")
        for domain in RE_DOMAIN.findall(rest):
            if not domain_allowed(domain):
                problems.append(
                    (path, lineno, "未在白名单的域名（请确认非个人域名，值已隐藏）"))
        # 长串：校验和上下文里的 64/128 位十六进制是 sha256/sha512，不是凭据
        cleaned = RE_UUID.sub(" ", rest)
        # 仅当行内确为校验和赋值/校验命令时才豁免 64/128 位十六进制，
        # 行里随手写个 sha256 字样不能给同行密钥开后门
        # GitHub Actions 的 uses: owner/repo@<40位commit SHA> 是公开 pin，不是凭据
        cleaned = re.sub(r"(uses:\s*[\w.-]+/[\w.-]+@)[0-9a-fA-F]{40}\b",
                         r"\1PINNED", cleaned)
        if re.search(r"(?i)(sha256|sha512|checksum)[a-z0-9_]*\s*[:=]|sha256sum|sha512sum", line):
            cleaned = re.sub(r"\b[0-9a-fA-F]{64}\b|\b[0-9a-fA-F]{128}\b",
                             " ", cleaned)
        seen = set()
        for hex_str in RE_HEX.findall(cleaned):
            seen.add(hex_str)
            if not is_placeholder(hex_str):
                problems.append((path, lineno, "疑似长十六进制凭据串（值已隐藏）"))
        for b64 in RE_B64.findall(cleaned):
            if b64 in seen:
                continue
            if not is_placeholder(b64) and not b64.isalpha():
                problems.append((path, lineno, "疑似密钥/凭据串（值已隐藏）"))
    return problems


def decode_bytes(raw: bytes) -> str:
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")) or b"\x00" in raw[:4096]:
        return raw.decode("utf-16", errors="ignore")
    return raw.decode("utf-8", errors="ignore")


def scan_file(path: str):
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
    except OSError as exc:
        return [(path, 0, f"无法读取: {exc}")]
    return scan_text(path, decode_bytes(raw))


def scan_staged():
    """只扫暂存区内容（git show :path），工作区改干净也藏不住已暂存的泄露。"""
    out = subprocess.run(
        ["git", "diff", "--cached", "--name-only", "-z",
         "--diff-filter=ACM"],
        capture_output=True)
    if out.returncode != 0:
        print("leak-scan: 不在 git 仓库内，无法扫描暂存区", file=sys.stderr)
        return None
    findings = []
    for name in out.stdout.decode("utf-8", "surrogateescape").split("\x00"):
        if not name or os.path.splitext(name)[1].lower() in SKIP_EXT:
            continue
        blob = subprocess.run(["git", "show", f":{name}"],
                              capture_output=True)
        if blob.returncode != 0:
            findings.append((name, 0, "无法读取暂存内容"))
            continue
        findings.extend(scan_text(name, decode_bytes(blob.stdout)))
    return findings


def iter_files(target: str):
    if os.path.isfile(target):
        yield target
        return
    for root, dirs, files in os.walk(target):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in files:
            if os.path.splitext(name)[1].lower() in SKIP_EXT:
                continue
            yield os.path.join(root, name)


def main() -> int:
    args = sys.argv[1:]
    if args and args[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    if args and args[0] == "--staged":
        if len(args) > 1:
            print("leak-scan: --staged 不接受额外参数", file=sys.stderr)
            return 2
        findings = scan_staged()
        if findings is None:
            return 2
        target = "暂存区"
    else:
        if len(args) > 1:
            print("leak-scan: 只接受一个路径参数", file=sys.stderr)
            return 2
        target = args[0] if args else "."
        if not os.path.exists(target):
            # 路径打错绝不能报干净：假绿灯比误报危险
            print(f"leak-scan: 路径不存在: {target}", file=sys.stderr)
            return 2
        findings = []
        for path in iter_files(target):
            findings.extend(scan_file(path))
    if not findings:
        print(f"leak-scan: 干净，未发现敏感信息（扫描 {target}）")
        return 0
    print(f"leak-scan: 发现 {len(findings)} 处可疑内容\n")
    for path, lineno, reason in findings:
        print(f"  {path}:{lineno}  {reason}")
    print("\n请把上述内容替换为占位符后重新提交；合法外链域名请加进 "
          "tools/leak-scan.py 的 DOMAIN_ALLOW_SUFFIX。")
    return 1


if __name__ == "__main__":
    sys.exit(main())
