# 运维闭环：搭完之后的日子

> 部署只是一次性的，运维才是长期的。这一章把监控、升级、轮换、备份、到期、卸载写成可执行清单。原则：**脚本盯着，人只处理告警**；自动修复只限无风险动作，改配置/重启整机/动订阅先经人确认。

## 一、监控巡检

分三层，成本从低到高：

| 层 | 做什么 | 频率 |
|---|---|---|
| 本机自检 | `scripts/node-check.sh`：服务、监听、证书权限、BBR、资源、出口、订阅、错误日志 | 改动后必跑；平时每周 |
| 外部巡检脚本 | 从另一台机器测三入口建连延迟、SSH 可达、订阅 HTTP 状态，结果落日志（**设计要求，本仓未提供现成脚本**，需自写或用现成监控） | 每 2 分钟 |
| 趋势与告警 | 延迟保留 7 天曲线；状态翻转（正常→故障、故障→恢复）才发告警，不刷屏 | 持续 |

要点：

- **告警只报翻转**：连续 2 轮失败才判故障，避免抖动误报；恢复也要报，闭环才算完。
- **自动修复白名单**：服务挂了且 SSH 还通 → 自动重启该服务，限频（如每小时最多 3 次）；日志过大 → vacuum 到上限。**不自动**改配置、不自动重启整机、不自动动订阅——这三类只告警等人。
- **延迟解读**：外部巡检测的是巡检机→服务器这一段，不是你手机→服务器。面板正常但你卡，瓶颈在你的接入路径（见 deploy.md 移动网络专题）；面板也尖峰/掉线，才是服务器侧问题。
- 巡检脚本本身用 SSH 深查时注意频率：云厂商主机安全可能把高频异地 SSH 判为异常登录发短信。深查降频或在厂商告警里只关短信/语音、保留站内信与邮件（别关欠费/到期通知）。

## 二、流量与到期跟踪

- 流量：订阅服务读网卡计数累加（出向计费口径先确认厂商规则），响应头带 `Subscription-Userinfo`，客户端直接显示已用/总量/到期。
- 到期：到期日写进交付卡并设提前 7 天提醒；**不要开自动续费**除非确认长期用，首购特惠续费价会跳涨，提醒时一起看续费价再决定。
- 月流量用到 80% 时告警一次，避免月底被限速才发现。

## 三、升级

1. 先看 release notes，确认配置格式有无破坏性变化。
2. 备份当前二进制与配置（见第五节）。
3. 固定版本 + sha256 校验下载（同 deploy.md 口径，校验不过不执行）。
4. 替换二进制后 `systemctl restart <服务>`，跑 `node-check.sh`，客户端实测三入口。
5. 异常立即回滚旧二进制，不要在生产节点上现场调试新版。

系统包靠 `unattended-upgrades` 自动安全更新（deploy.md 主机加固已装）；大版本升级（如 Debian 跨版本）单独排期、先快照。

## 四、密码与凭据轮换

触发：怀疑泄露、共享成员退出、订阅链接外传、每 6–12 个月例行。

1. 生成新凭据：Hysteria2/Trojan/混淆（obfs）各 `openssl rand -hex 16`，VLESS 换新 UUID，四者互不相关（独立凭据的意义就在这里：只轮换泄露的那一个；混淆密码泄露同样要换，别漏）。也可 `ROTATE=1 bash scripts/deploy.sh <PUBLIC_IP>` 一次全轮换（会断开全部已接入客户端，须同步更新）。
2. 改服务端配置 → 重启对应服务 → 更新订阅模板/客户端配置 → 实测。
3. 订阅 token 泄露时按 subscription.md 第四节换 token 并逐个更新客户端地址。
4. SSH 密钥泄露：删专用用户公钥即可撤销，不影响其他登录方式——这正是专用可撤销用户的价值。

## 五、备份与迁移

备份清单（改配置前、升级前、每月各一次）：

```
/etc/hysteria/  /etc/sing-box/        # 协议配置与证书
/etc/systemd/system/hysteria-server.service
/etc/systemd/system/sing-box-trojan.service
/etc/ssh/sshd_config.d/00-hardening.conf
订阅服务目录（如 /opt/sub/，含流量状态）
```

打包加密后存到本地，不要只留在服务器上（机器被回收就全没）。备份含明文密码与私钥，**必须加密再离开服务器**，例如（任选其一，口令单独保管、不要和备份放一起）：

```bash
tar czf - /etc/hysteria /etc/sing-box /etc/systemd/system/hysteria-server.service \
  /etc/systemd/system/sing-box-trojan.service /etc/ssh/sshd_config.d/00-hardening.conf \
  | age -p -o node-backup-$(date +%F).tar.gz.age        # 或 gpg -c -o node-backup-$(date +%F).tar.gz.gpg
```

恢复前先在测试目录解开核对文件清单，再覆盖到生产路径。迁移到新机：装系统 → 主机加固 → 解包覆盖 → 改防火墙 → 客户端换 IP/订阅地址 → 全项验收。证书一并迁移可免客户端改 `skip-cert-verify` 相关设置。

## 六、卸载

```bash
systemctl disable --now hysteria-server sing-box-trojan sub-server derper 2>/dev/null
rm -f /etc/systemd/system/hysteria-server.service /etc/systemd/system/sing-box-trojan.service \
      /etc/systemd/system/sub-server.service /etc/systemd/system/derper.service
systemctl daemon-reload
rm -rf /etc/hysteria /etc/sing-box /opt/sub /usr/local/bin/hysteria /usr/local/bin/sing-box /usr/local/bin/derper
rm -f /root/node-credentials.txt
rm -rf /root/node-backup-*          # 历史备份含凭据，卸载时一并清
rm -f /etc/sysctl.d/99-bbr.conf /etc/sysctl.d/99-udp-buffer.conf /etc/modules-load.d/bbr.conf
# sshd 加固与自动更新是主机级设置：确认不再需要后再删，不要顺手删掉把自己锁在门外
# rm -f /etc/ssh/sshd_config.d/00-hardening.conf && systemctl reload ssh
# DERP 证书与 DNS token 文件（见 derp.md）按其存放路径手动删；tailscale 本体按需 tailscale down 后卸载
userdel hysteria; userdel singbox; userdel subserver 2>/dev/null; userdel derper 2>/dev/null
# 云控制台防火墙删 TCP443/8443、UDP443（及订阅 TCP80、DERP TCP3443/UDP3478）规则
# 订阅 token 随 /opt/sub 删除而失效；已分发的订阅链接与客户端节点手动删
```

卸载后确认 `ss -tulnp` 无残留监听，客户端删掉对应节点与订阅，避免流量误走死节点。

## 七、月度清单（贴墙版）

- [ ] `node-check.sh` 无 FAIL 项（WARN 逐条看过）
- [ ] 流量用量与到期日看一眼
- [ ] 备份包拉回本地一份
- [ ] 巡检告警通道发一条测试，确认真收到（接口返回成功 ≠ 人收到）
- [ ] 共享成员名单与凭据是否需要轮换
