#!/usr/bin/env python3
"""提交前泄露扫描：发现真实 IP、密钥、凭据、邮箱、手机号就拦下提交。

用法:
    python tools/leak-scan.py .            # 扫描整个仓库
    python tools/leak-scan.py SKILL.md     # 扫描单个文件

退出码 0 = 干净，1 = 发现问题。
"""
import os
import re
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
EMAIL_ALLOW = ("noreply@github.com", "@users.noreply.github.com", "example.com")

RE_IPV4 = re.compile(r"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])")
RE_PRIVKEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
RE_PASSWORD = re.compile(r"""(?i)(?<![A-Za-z_])password\s*[:=]\s*["']?([^"'\s,}]+)""")
RE_EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
RE_PHONE = re.compile(r"(?<!\d)1[3-9]\d{9}(?!\d)")
RE_TOKEN = re.compile(r"\b(gh[pousr]_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})\b")
RE_B64 = re.compile(r"\b[A-Za-z0-9+/]{40,}={0,2}\b")

PLACEHOLDER = ("<", ">", "xxxx", "change", "your", "test", "example", "placeholder",
               "${", "$(", "{{", "…", "...")


def is_placeholder(value: str) -> bool:
    v = value.strip().strip('"').strip("'").lower()
    return any(p in v for p in PLACEHOLDER)


def ip_allowed(ip: str) -> bool:
    if ip in IP_ALLOW:
        return True
    if ip.startswith(IP_DOC_RANGES) or ip.startswith(IP_PRIVATE):
        return True
    parts = ip.split(".")
    return not all(0 <= int(p) <= 255 for p in parts)


def scan_file(path: str):
    problems = []
    try:
        text = open(path, encoding="utf-8", errors="ignore").read()
    except OSError as exc:
        return [(path, 0, f"无法读取: {exc}")]
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith(("//", ">", "#!")) and "PRIVATE KEY" not in line:
            continue  # 注释行降低噪音
        for ip in RE_IPV4.findall(line):
            if not ip_allowed(ip):
                problems.append((path, lineno, "疑似真实公网 IP（值已隐藏）"))
        if RE_PRIVKEY.search(line):
            problems.append((path, lineno, "私钥内容"))
        m = RE_PASSWORD.search(line)
        if m and not is_placeholder(m.group(1)):
            problems.append((path, lineno, "疑似明文密码（值已隐藏）"))
        for email in RE_EMAIL.findall(line):
            if not any(a in email.lower() for a in EMAIL_ALLOW):
                problems.append((path, lineno, "疑似真实邮箱（值已隐藏）"))
        for phone in RE_PHONE.findall(line):
            problems.append((path, lineno, "疑似手机号（值已隐藏）"))
        if RE_TOKEN.search(line):
            problems.append((path, lineno, "疑似访问令牌"))
        if "PRIVATE KEY" not in line and "://" not in line and "http" not in line.lower() and "sha256" not in line.lower():  # 校验和不是凭据
            for b64 in RE_B64.findall(line):
                if not is_placeholder(b64) and not b64.isalpha():
                    problems.append((path, lineno, "疑似密钥/凭据串（值已隐藏）"))
    return problems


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
    target = sys.argv[1] if len(sys.argv) > 1 else "."
    findings = []
    for path in iter_files(target):
        findings.extend(scan_file(path))
    if not findings:
        print(f"leak-scan: 干净，未发现敏感信息（扫描 {target}）")
        return 0
    print(f"leak-scan: 发现 {len(findings)} 处可疑内容\n")
    for path, lineno, reason in findings:
        print(f"  {path}:{lineno}  {reason}")
    print("\n请把上述内容替换为占位符后重新提交。")
    return 1


if __name__ == "__main__":
    sys.exit(main())
