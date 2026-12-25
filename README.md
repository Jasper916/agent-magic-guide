# Agent 魔法指引手册

> 面向 AI Agent 的自建海外网络节点操作手册：从需求分诊到部署、接入、验收、排障的完整流程。
>
> 文档版本：Unreleased（2026-12-25 核对；版本标签待推送发布时打，见 CHANGELOG.md）。
>
> 作者：Jasper916。姊妹仓 [agent-bridge](https://github.com/Jasper916/agent-bridge) 解决云端 Agent 受控操作本地电脑，本仓解决网络出口与中继。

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
| 买机 | 服务商对比与退款窗口（已有 VPS 可跳过） |
| 部署 | Debian 12 上 Trojan 主力 + VLESS 第二入口 + Hysteria2 辅助，三入口并存（脚本只装协议层，主机加固按手册做） |
| 客户端 | Clash Verge Rev / FlClash / Hiddify / v2rayN（iOS 见 Shadowrocket） |
| 验收 | 5 项硬指标，不过不交付 |
| 排障 | 22 条故障条目的判定与处置（连不上/慢/服务端/客户端/验证五类） |
| 交付与运维 | 节点信息卡、监控巡检、升级、轮换、备份、到期、卸载闭环 |
| 中继（可选） | Tailscale 自建 DERP，治官方中继绕远路 |

## 安装到你的 Agent

内容只维护一份（`SKILL.md`），其余入口文件都是指路牌。

| 你用哪个 Agent | 安装方式 |
|---|---|
| 豆包 | 复制整个目录到 `workspace/.user_skills/` |
| Claude Code | 复制到 `~/.claude/skills/` |
| Codex / Windsurf 等 | 复制整个仓库到项目根目录（`AGENTS.md` 入口与 `SKILL.md` 须同级） |
| Cursor | 复制整个仓库到项目根目录（`.cursor/rules/` 入口与 `SKILL.md` 须保持相对结构） |
| GitHub Copilot | 复制整个仓库到项目根目录（`.github/copilot-instructions.md` 入口与 `SKILL.md` 须保持相对结构） |
| 不支持 Skills 的 Agent | 直接读 `references/`，命令可复制执行 |

入口文件（`AGENTS.md`、`.cursor/rules/`、`.github/copilot-instructions.md` 等）只是指路牌，内容全在 `SKILL.md` 与 `references/` 里：**必须复制整个仓库并保持相对结构，单独复制入口文件会断链**（Agent 找不到 `SKILL.md`）。

安装后在对话里说"我要自建节点"，Agent 会自动进入分诊流程。

## 目录结构

```
agent-magic-guide/
├── SKILL.md                        主流程（Agent 入口）
├── README.md                       本文件
├── CHANGELOG.md                    变更记录（Unreleased）
├── CONTRIBUTING.md                 贡献说明（最小版）
├── SECURITY.md                     安全报告方式
├── LICENSE                         代码许可（MIT）
├── LICENSE-docs                    文档许可（CC BY-NC-SA 4.0）
├── AGENTS.md                       通用 Agent 入口
├── CLAUDE.md                       Claude Code 入口
├── .cursor/rules/magic-guide.mdc   Cursor 入口
├── .github/copilot-instructions.md Copilot 入口
├── .github/workflows/ci.yml        CI（泄露扫描/文档一致性/模板解析）
├── .github/ISSUE_TEMPLATE/         Issue 模板
├── references/
│   ├── triage.md                   需求分诊与决策表
│   ├── regions.md                  地区选择
│   ├── providers.md                服务商对比
│   ├── deploy.md                   服务端部署
│   ├── clients.md                  客户端配置
│   ├── troubleshoot.md             排障矩阵
│   ├── subscription.md             订阅分发与共享边界
│   ├── operations.md               运维闭环
│   └── derp.md                     自建 DERP 中继
├── scripts/
│   ├── deploy.sh                   协议层部署脚本（需逐段核对）
│   ├── node-check.sh               服务端自检
│   └── client.yaml                 客户端配置模板
└── tools/
    ├── leak-scan.py                提交前泄露扫描
    ├── check-docs.py               文档一致性检查（CI）
    └── pre-commit                  钩子模板
```

## 架构

```mermaid
flowchart LR
    subgraph 客户端
        A[电脑 Clash Verge Rev]
        B[手机 FlClash]
    end
    subgraph 海外服务器 Debian 12
        T[Trojan TCP443 主力]
        V[VLESS+Vision TCP8443 第二入口]
        H[Hysteria2 UDP443 辅助]
        S[订阅服务 TCP80 可选]
        D[DERP 中继 TCP3443/UDP3478 可选]
    end
    A -->|fallback: TCP443→VLESS8443→UDP443| T
    A --> V
    B -->|移动网络优先 TCP| T
    B --> V
    B --> H
    A -.订阅更新.-> S
    A -.Tailscale 中继.-> D
```

设计取向：**TCP 双入口为主力**（移动网络 UDP 数据面实测近乎不可用）、协议服务（hysteria/sing-box）以专用用户加 systemd 沙箱运行（订阅、DERP 等可选组件的沙箱程度见各自章节，不一概而论）、凭据四者独立（Trojan/Hysteria2/混淆/VLESS UUID）；手册要求写操作先确认、改配置先备份——这是流程约定，由执行者落实，不是脚本强制门禁。自签证书 + 客户端跳过校验意味着不验证服务器身份（中间人风险边界见 `references/deploy.md` 证书节）。[agent-bridge](https://github.com/Jasper916/agent-bridge)（云端 Agent 经 Tailscale+SSH 受控操作本地电脑）解决 Agent 的手脚与权限边界，本仓库解决网络出口与中继；其 DERP 章节即本仓 `references/derp.md`。

## 实测数据（注明条件，不夸大）

2026-12，东京实例（2C2G/30Mbps 峰值），中国北方出发：

| 项目 | 数据 | 条件 |
|---|---|---|
| 东京延迟 | 66ms | 宽带 ping |
| 移动数据吞吐 | Trojan TCP443 约 2.7 MB/s、VLESS 约 3.0 MB/s、Hysteria2 UDP443 约 0.022 MB/s | 中国移动稳定窗口 |
| 晚高峰 | 480 轮采样：路径真实拥塞、旧连接 cwnd=1 卡死，与协议无关 | 移动数据 22:18–00:17 |
| 自建 DERP 中继延迟 | 59ms（官方纽约中继 259ms） | 国内电脑 tailscale netcheck |
| DERP 后 SSH echo | 约 5s → 约 2.8s | 云端 Agent→本地电脑 |
| DERP 后传文件 | 600KB 36s、3MB 138s，哈希一致 | 白天数据，晚高峰另测 |

## 快速验证

部署完成后在服务器执行：

```bash
bash scripts/node-check.sh
```

8 个检查组无 FAIL 才算完成：服务状态、监听端口（tcp/443、tcp/8443、udp/443）、配置文件/私钥权限与证书过期、拥塞控制、资源（含磁盘）、出口 IP/地区、订阅可达（需 `SUB_TOKEN` 环境变量，未提供时该组跳过、不计入判定）、错误日志（WARN 需人工看，不自动判 FAIL）。脚本有 FAIL 时非零退出，可进监控。

## 已知边界

- `scripts/deploy.sh` 的配置生成部分已用官方二进制验证，**完整装机链路未在全新机器上端到端回归**，首次使用请逐段执行。
- 各地区对 AI 服务的支持名单会变化，`references/regions.md` 要求每次任务前核对官方页面，而非依赖文档里的历史结论。
- 服务商价格与套餐经常调整，文档中的价格为编写时口径，下单前请自行核对。

## 许可

- 代码（`scripts/`、`tools/`、`.github/workflows/`）：MIT，见 [LICENSE](LICENSE)
- 文档（`SKILL.md`、`references/`、本 README、入口文件、`SECURITY.md`）：CC BY-NC-SA 4.0（禁止商用），见 [LICENSE-docs](LICENSE-docs)
- 配置模板（`scripts/client.yaml`）：随代码按 MIT 使用（填入你自己的值后即为你的配置）

## 安全

不接受节点、订阅、代部署类请求。发现问题请读 [SECURITY.md](SECURITY.md)。
