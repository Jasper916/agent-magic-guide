# 排障矩阵

> 顺序：先判断"连没连上"，再判断"连上但慢"，最后才动服务端。90% 的问题在客户端。

## 一、连不上 / 能连上但打不开

| 现象 | 最可能原因 | 判定 | 处置 |
|---|---|---|---|
| 显示已连接，页面一直转圈 | DNS 没配对 | 客户端日志出现 `dial tcp4 198.18.x.x: timeout` | FlClash 改 `fake-ip` + 开 DNS 劫持；Clash 检查 `dns.enhanced-mode: fake-ip` |
| 所有节点全红 / 超时 | 服务器或防火墙 | 本机 `ping <IP>`、`nc -vz <IP> 443` | 不通就查云控制台防火墙规则（TCP443/8443、UDP443）、服务是否 `active` |
| 只有某个 App 连不上 | 该 App 不读系统代理 | 浏览器正常、App 报错 | 给它设 `HTTP_PROXY`/`HTTPS_PROXY` 环境变量 |
| 公司网/手机热点连不上 | UDP 被封 | 切到 TCP443 节点立刻恢复 | 长期用 TCP443 或换端口 |
| 手机能连、电脑不能 | 电脑代理开关没生效 | `Get-ItemProperty ...Internet Settings` 看 `ProxyEnable` | 关掉重开会话，或换 TUN 模式试 |

## 二、连上但慢

### 2.1 晚高峰掉到几 Mbps 甚至 0 —— 先分清整形还是路径拥塞

**判定**（同一小时同一条线路对比）：

```bash
# 服务器侧看 TCP 重传率与拥塞窗口
timeout 10 ss -tin state established '( sport = :443 )'
```

- TCP 干净、只有 UDP 慢 → UDP 被策略限制/数据面不可用，**切 TCP443 主力入口**（移动网络常态，见 deploy.md 移动网络专题）
- 三个入口都卡、重传率高、连接 `cwnd=1` 长时间不恢复 → **接入路径真实拥塞**，与协议无关，换端口/换协议无解

实测（2026-12）：香港机房晚高峰 UDP 3.6Mbps、TCP 15Mbps（整形型）；东京实例中国移动晚高峰 480 轮采样为路径拥塞型，旧连接 cwnd=1 卡死、服务器健康。处置：fallback 顺序 TCP443→VLESS8443→UDP443、降低晚高峰预期，根治需第二条线路。

### 2.2 用几分钟从 2MB/s 崩到 80KB/s —— Brutal 自我崩塌

原因：客户端填了 `up`/`down` 带宽，触发 Hysteria2 的 Brutal 拥塞控制，丢包时越推越堵。

**处置**：客户端配置删掉 `up:` 和 `down:` 两行；服务端确认 `ignoreClientBandwidth: true`。

### 2.3 全程速度只有本地出口水平

先直连测一次同文件，如果直连也只有 1–2MB/s，瓶颈在本地网络，不是节点。

## 三、服务端起不来

| 报错 | 原因 | 修复 |
|---|---|---|
| `status=203/EXEC` | 可执行文件不存在 | 检查 `/usr/local/bin/hysteria`；迁移时最容易漏备份二进制 |
| `status=200/CHDIR` | `WorkingDirectory=~` 指向不存在目录 | 改源头：单元写绝对路径 `WorkingDirectory=/etc/hysteria` 后 `systemctl daemon-reload && systemctl restart ...`，不要靠改家目录绕 |
| `status=226/NAMESPACE` | 权限/能力不足 | 检查 systemd 单元里的 `AmbientCapabilities` |
| 端口被占 | 两个服务抢同一 TCP 端口 | `ss -tulnp \| grep 443` 找出占用者；UDP 443 与 TCP 443 不冲突 |
| 证书读取失败 | 属主或权限不对 | `chown hysteria:hysteria /etc/hysteria/*`，`chmod 644` 证书、`600` 私钥与 `config.yaml`（含明文密码）、目录 `700` |

## 四、客户端自身问题

| 现象 | 原因 | 修复 |
|---|---|---|
| Clash Verge 启动报 DACL | Windows 权限 bug | 以管理员运行，或按 clients.md 永久提权 |
| 强杀后提示"已有实例" | 单实例锁残留 | 删 `%APPDATA%\io.github.clash-verge-rev.clash-verge-rev\singleton-instance.lock` |
| 重启后代理自动关闭 | `enable_system_proxy` 被重置 | 检查注册表 `ProxyEnable`，重开会话 |
| 改了节点名后全部超时 | 节点名、分组名、规则引用三处没同步 | 用脚本统一替换，别用 sed 处理中文 |
| 订阅更新后配置丢失 | 远程订阅覆盖了本地改动 | 改"合并配置"或改用本地文件 |
| 首次导入报 `can't download MMDB` / 配置加载失败 | 内核工作目录缺 Country.mmdb，且拉不到 GeoIP 数据 | 手动把 `Country.mmdb` 放进内核工作目录；或先注释 `GEOIP,CN` 规则，连通后再打开 |

## 五、验证类坑

- **别用 `ip.sb` 首页验证出口 IP**：它的 IP 是二次 JS 请求拿的，接口被拦时页面能开但数字为空。用 `https://www.cloudflare.com/cdn-cgi/trace`，纯文本、`ip=` 和 `loc=` 直接读。
- **状态码 200 不等于能用**：OpenAI 登录页 200 但登录报错，说明 IP 被风控标记，换 IP 或换机房，调配置没用。
- **国内服务变慢**：支付宝、微信、国内视频站走了代理。加 `GEOIP,CN,DIRECT` 和对应域名进 DIRECT 分组。注意 AlipayHK 接口在新加坡，走香港反而更慢，单独设直连。

## 六、排障顺序（贴在墙上）

1. 换入口（TCP443 / VLESS8443 / UDP443）快速定位是入口问题还是客户端问题
2. 浏览器开 `cdn-cgi/trace` 看 `ip` 和 `loc`
3. Clash 测延迟，全红 → 上服务器
4. `systemctl status` 两个服务 + `ss -tulnp`（tcp/443、tcp/8443、udp/443）
5. 腾讯云防火墙规则是否齐全
6. 只有单个 App 异常 → 环境变量或该 App 的代理设置
