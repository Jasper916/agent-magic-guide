#!/usr/bin/env python3
"""文档一致性检查（CI 用，纯标准库）：

- Markdown 相对链接指向的文件存在；
- 正文里以反引号引用的 references/、scripts/、tools/ 路径存在；
- ```json 代码块（完整对象/数组）可解析；片段式 JSON（derpMap 等）跳过；
- ```bash 代码块可通过 bash -n；
- ```python 代码块在占位符替换后可编译。

退出码 0 = 通过，1 = 有问题。只查结构，不查内容对错。
"""
import json
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROBLEMS = []


def check_file(path: pathlib.Path):
    text = path.read_text(encoding="utf-8")
    rel = path.relative_to(ROOT)
    for target in re.findall(r"\]\(([^)]+)\)", text):
        target = target.split("#", 1)[0].strip()
        if not target or "://" in target or target.startswith(("mailto:", "#")):
            continue
        if not (path.parent / target).exists():
            PROBLEMS.append(f"{rel}: 链接目标不存在: {target}")
    for target in re.findall(r"`((?:references|scripts|tools)/[A-Za-z0-9_.\-/]+)`", text):
        if not (ROOT / target).exists():
            PROBLEMS.append(f"{rel}: 引用的仓库路径不存在: {target}")
    for lang, block in re.findall(r"```(\w+)\n(.*?)```", text, re.S):
        if lang == "json" and block.lstrip()[:1] in "{[":
            try:
                json.loads(block)
            except ValueError as exc:
                PROBLEMS.append(f"{rel}: JSON 代码块解析失败: {exc}")
        elif lang == "bash":
            scrubbed = re.sub(r"<[^<>\s]+>", "PLACEHOLDER", block)
            with tempfile.NamedTemporaryFile(
                    "w", suffix=".sh", delete=False, encoding="utf-8") as fh:
                fh.write(scrubbed)
                name = fh.name
            result = subprocess.run(["bash", "-n", name],
                                    capture_output=True, text=True)
            pathlib.Path(name).unlink(missing_ok=True)
            if result.returncode != 0:
                PROBLEMS.append(
                    f"{rel}: bash 代码块语法错误: {result.stderr.strip()[:200]}")
        elif lang == "python":
            scrubbed = re.sub(r"<[A-Z][A-Z0-9_]*>", "1", block)
            try:
                compile(scrubbed, f"{rel}:python-block", "exec")
            except SyntaxError as exc:
                PROBLEMS.append(f"{rel}: python 代码块语法错误: {exc}")


def main() -> int:
    for path in sorted(ROOT.rglob("*.md")):
        if ".git" in path.parts:
            continue
        check_file(path)
    if PROBLEMS:
        print("check-docs: 发现问题")
        for problem in PROBLEMS:
            print(f"  {problem}")
        return 1
    print("check-docs: 通过（链接/引用路径/JSON/bash/python 代码块）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
