# 客户端选择与配置

> 只推用户当前设备需要的，不要一次列四个。下载页给 GitHub releases，用户自己选最新版。价格与版本口径核对日期 2026-12-25，以各官网/App Store 为准。

## 一、速选

| 设备 | 首选 | 备选 |
|---|---|---|
| Windows | Clash Verge Rev | FlClash / v2rayN |
| macOS | Clash Verge Rev | FlClash / Hiddify |
| Android | FlClash | Hiddify |
| iPhone / iPad | Shadowrocket（付费，2026-12-25 口径 $2.99，以 App Store 为准） | Hiddify / sing-box |
| 新手、只想点两下 | Hiddify | FlClash |

## 二、四个客户端详解（桌面/Android）

速选表里 iOS 首选 Shadowrocket 不在本节详解内，其导入方式见第五节「iOS 用 Shadowrocket」；本节四款为 Windows/macOS/Android 常用客户端。

### 1. Clash Verge Rev

- 下载：`https://github.com/clash-verge-rev/clash-verge-rev/releases`
- 平台：Windows / macOS / Linux
- 优点：界面现代、规则分流强、订阅管理完善、可视化看连接
- 缺点：Windows 上有权限 bug（见下），占用比 FlClash 大

**必做**：

1. **Windows 若启动报 DACL 错误，再以管理员身份运行**（部分机器/版本触发，非所有安装必需；没报此错不要默认提权）。报错形如 `failed to persist singleton instance record: current-user file DACL is not protected`。可永久提权：
   ```powershell
   Set-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\AppCompatFlags\Layers" `
     -Name "<安装路径>\clash-verge.exe" -Value "~ RUNASADMIN"
   ```
   仅在确需提权时才做永久提权；提权状态下**不要开开机自启**（自启不会提权，必然失败）。
2. 系统代理开关有一定概率被重置为关，重启后检查：`ProxyEnable = 1` 才算开。
3. 强杀进程后若提示"已有实例"，先删 `%APPDATA%\io.github.clash-verge-rev.clash-verge-rev\singleton-instance.lock` 再启动。

### 2. FlClash

- 下载：`https://github.com/chen08209/FlClash/releases`
- 平台：Windows / macOS / Linux / Android
- 优点：跨平台同一套配置、内存占用小、崩溃率低
- 缺点：设置项多，默认值不适合国内网络，必须按下面改

**必改（不改会"能连上但页面一直转圈"）**：

| 设置项 | 改成 |
|---|---|
| DNS 模式 | `fake-ip` |
| DNS 劫持 | 开 |
| 系统代理（手机） | 关 |
| 允许应用绕过 VPN | 关 |
| Nameserver | 覆写为 `223.5.5.5`、`119.29.29.29` |
| MTU | 1400 |
| TCP 拥塞控制 | `bbr` |

模式选「规则」，不要「全局」。

### 3. Hiddify

- 下载：`https://github.com/hiddify/hiddify-app/releases`
- 平台：全平台（含 iOS）
- 优点：小白友好、粘贴链接即导、协议支持最全、界面简单
- 缺点：高级分流能力弱，不适合复杂规则

适合"不想研究设置"的用户。导入后默认能跑，基本不用改。

### 4. v2rayN

- 下载：`https://github.com/2dust/v2rayN/releases`
- 平台：Windows（需 .NET 8 桌面运行时）
- 优点：经典稳定、Xray 内核、协议最全、社区大
- 缺点：界面老旧、纯 Windows、对新手不友好

需要从链接导入或手动填节点，不支持 Clash 的 YAML 订阅格式（要转换）。

## 三、导入方式

**方式 A：订阅链接（推荐）**

`配置 → 从 URL 导入`，填订阅地址，设置自动更新间隔（建议 24 小时）。

**方式 B：手动 YAML**

把 `scripts/client.yaml` 里的占位符替换成真实值，保存为 `.yaml`，`配置 → 从本地文件导入`。

## 四、验证是否生效

浏览器打开 `https://www.cloudflare.com/cdn-cgi/trace`：

```
ip=<你的服务器IP>
loc=JP        # 目标国家代码
warp=off
```

`ip` 不对说明没走代理；`loc` 不对说明节点地区不对；页面打不开说明 DNS 或连接有问题，转 `troubleshoot.md`。

## 五、常见误区

- **不要同时开系统代理和 TUN**，会互相干扰，二选一。
- **不要给 Hysteria2 填 up/down 带宽**，会触发 Brutal 越推越堵（详见 troubleshoot）。
- **公司电脑**有终端安全软件时优先系统代理，TUN 模式容易被拦截。
- **iOS 用 Shadowrocket** 需外区 Apple ID 购买，导入分享链接即可，拼装格式（密码/UUID 先 URL 编码，节点名 `#` 后）：

  ```
  trojan://<TROJAN_PASSWORD>@<SERVER_IP>:443?sni=www.bing.com&allowInsecure=1#<地区>-TCP443
  vless://<VLESS_UUID>@<SERVER_IP>:8443?encryption=none&flow=xtls-rprx-vision&security=tls&sni=www.bing.com&allowInsecure=1&type=tcp#<地区>-VLESS8443
  hysteria2://<HY_PASSWORD>@<SERVER_IP>:443?sni=www.bing.com&insecure=1&obfs=salamander&obfs-password=<OBFS_PASSWORD>#<地区>-自建-443
  ```

  注意三条链接跳过证书校验的参数名不一致（Trojan/VLESS 用 `allowInsecure=1`、Hysteria2 用 `insecure=1`，是不同协议/客户端的惯例差异）：导入后务必在目标客户端实测该参数是否被识别，未识别时在节点设置里手动打开「跳过证书校验」，不要假设链接参数一定生效。
  分享链接含明文凭据，只发给自己设备，不要发群聊/公开渠道。
