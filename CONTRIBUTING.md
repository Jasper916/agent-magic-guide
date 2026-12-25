# Contributing

个人维护的文档与脚本项目，欢迎纠错与补充实测数据。

## 接受的贡献

- 文档错误、过期价格/版本/支持地区名单的更正（请附官方来源链接与核对日期）
- 脚本缺陷修复（`scripts/`、`tools/`）
- 新的真实故障排障条目（现象、判定方法、处置，注明实测条件）

## 不接受

- 现成节点、订阅链接、代部署请求（见 SECURITY.md）
- 未注明来源的「实测」数据、无法核实的校验值/哈希
- 把真实 IP、密码、UUID、订阅路径写进任何文件（占位符用 `<...>` 形式）

## 提交前自检

```bash
python3 tools/leak-scan.py .
python3 tools/check-docs.py
bash -n scripts/*.sh tools/pre-commit
```

CI 会跑同样的检查（另含 leak-scan 负例与模板解析）。改动价格、版本、地区名单时，请在文中标注核对日期；改动流程顺序时，同步核对 README 步骤表与 SKILL.md 主流程。

## 许可

提交即表示同意：代码按 MIT、文档按 CC BY-NC-SA 4.0 授权（见 LICENSE / LICENSE-docs）。
