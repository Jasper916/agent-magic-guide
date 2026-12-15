# Agent 魔法指引手册

> 面向 AI Agent 的自建海外网络节点操作手册：从需求分诊到部署、接入、验收、排障的完整流程。

**本项目只包含技术文档与部署脚本，不提供任何现成节点、订阅链接或代部署服务。**

## 合规声明

本项目面向**合法的跨境办公、学术研究与技术学习**场景，内容为 Linux 服务器运维与网络协议配置的技术整理。

- 使用者应自行确认并遵守所在地法律法规，以及所购买云服务商的服务条款。
- 作者不提供、不推荐、不协助任何规避当地监管的用途。
- 因不当使用产生的任何后果，由使用者自行承担。

## 它能解决什么

大多数人搭节点的失败点不在技术，而在**一开始选错了方向**：为了注册一个账号去买服务器、在 AI 服务不支持的地区买机器、把 UDP 被限速误判成节点坏了。

这个手册把决策放在命令前面：

| 步骤 | 产出 |
|---|---|
| 需求分诊 | 判断你该买机场还是自建，避免花冤枉钱 |
| 地区选择 | 用目标服务支持地区反推机房位置 |
| 部署 | Debian 12 上 Hysteria2 ×2 + Trojan 三入口并存 |
| 客户端 | Clash Verge Rev / FlClash / Hiddify / v2rayN |
| 验收 | 5 项硬指标，不过不交付 |
| 排障 | 20 条真实故障的判定与处置 |

## 安装到你的 Agent

内容只维护一份（`SKILL.md`），其余入口文件都是指路牌。

| 你用哪个 Agent | 安装方式 |
|---|---|
| 豆包 | 复制整个目录到 `workspace/.user_skills/` |
| Claude Code | 复制到 `~/.claude/skills/` |
| Codex / Windsurf 等 | 把 `AGENTS.md` 放到项目根目录 |
| Cursor | 复制 `.cursor/rules/` 到项目根目录 |
| GitHub Copilot | 复制 `.github/copilot-instructions.md` 到项目 |
| 不支持 Skills 的 Agent | 直接读 `references/`，命令可复制执行 |

安装后在对话里说"我想搭个梯子""我要自建节点"，Agent 会自动进入分诊流程。

## 目录结构

```
agent-magic-guide/
├── SKILL.md                        主流程（Agent 入口）
├── AGENTS.md                       通用 Agent 入口
├── CLAUDE.md                       Claude Code 入口
├── .cursor/rules/magic-guide.mdc   Cursor 入口
├── .github/copilot-instructions.md Copilot 入口
├── references/
│   ├── triage.md                   需求分诊与决策表
│   ├── regions.md                  地区选择
│   ├── providers.md                服务商对比
│   ├── deploy.md                   服务端部署
│   ├── clients.md                  客户端配置
│   ├── troubleshoot.md             排障矩阵
│   └── subscription.md             订阅分发与共享边界
├── scripts/
│   ├── deploy.sh                   一键部署（需逐段核对）
│   ├── node-check.sh               服务端自检
│   └── client.yaml                 客户端配置模板
└── tools/
    ├── leak-scan.py                提交前泄露扫描
    └── pre-commit                  钩子模板
```

## 快速验证

部署完成后在服务器执行：

```bash
bash scripts/node-check.sh
```

8 项全绿才算完成：服务状态、监听端口、证书权限、拥塞控制、资源、出口 IP/地区、订阅可达、错误日志。

## 已知边界

- `scripts/deploy.sh` 的配置生成部分已用官方二进制验证，**完整装机链路未在全新机器上端到端回归**，首次使用请逐段执行。
- 各地区对 AI 服务的支持名单会变化，`references/regions.md` 要求每次任务前核对官方页面，而非依赖文档里的历史结论。
- 服务商价格与套餐经常调整，文档中的价格为编写时口径，下单前请自行核对。

## 许可

- 代码（`scripts/`、`tools/`）：MIT
- 文档（`SKILL.md`、`references/`、本 README）：CC BY-NC-SA 4.0（禁止商用）

详见 [LICENSE](LICENSE)。

## 安全

不接受节点、订阅、代部署类请求。发现问题请读 [SECURITY.md](SECURITY.md)。
