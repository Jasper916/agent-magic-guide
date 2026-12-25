# Changelog

本项目遵循「未发布变更先记在这里、打标签时归档」的简单约定。
版本号与标签由维护者在发布时确定；标签之前的历史以 git log 为准。

## Unreleased

- 安全修复：含明文密码的服务端配置文件与配置目录权限收紧（600/700）；
  `deploy.sh` 重跑默认复用现有凭据，轮换须显式 `ROTATE=1`；
  `leak-scan.py` 补 UUID/IPv6/JSON 密码/个人路径/域名等规则，
  路径不存在时非零退出，pre-commit 只扫暂存区内容。
- 文档：README 安装方式统一为复制整个仓库；DERP 章补齐安装与 systemd 单元；
  订阅骨架首次运行不崩、加固顺序按防护效果重排。
- 工程化：CI 增加 leak-scan 负例、文档一致性与模板解析检查；新增 Issue 模板。
- P2 收尾（2026-12-25）：README 排障条数/步骤顺序/架构图/目录树校正，表述降到可兑现；
  clients iOS 首选与详解对齐、管理员运行改条件式、分享链接参数名差异标注需实测；
  client.yaml 补 fallback-filter 说明与 CGNAT 直连；deploy 凭据口径改三协议四凭据、
  占位符统一、hysteria 单元补 Restart/LimitNOFILE（脚本同步）；
  regions/SKILL 排除口径统一，triage 价格口径对齐、游戏结论补出口；
  CI checkout pin SHA（v4.4.0）、负例补 URL token；新增 CONTRIBUTING；
  SECURITY 响应时限改尽力表述并注明私密报告开关需在 GitHub 设置开启。
