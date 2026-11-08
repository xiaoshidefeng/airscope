# AirScope

原生 macOS 菜单栏应用：监控整个局域网的设备与流量，无需频繁登录路由器后台。

当前适配：**TP-Link TL-XDR3010 易展版**（hw 3.0 / fw 1.0.2，stok 协议，只读）。

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-black) ![swift](https://img.shields.io/badge/swift-6-blue)

## 功能

- **菜单栏常驻**：Wi-Fi 图标 + 在线设备数，点开即见路由器状态、实时上下行速率、迷你趋势图、活跃设备
- **设备列表**：在线/离线分组、搜索（名称/IP/MAC）、每台设备实时速率与频段（2.4G/5G）、随机 MAC 标记
- **设备详情**：自定义别名（Keychain 级隐私：路由器主机名变化不覆盖）、连接方式、会话累计流量
- **流量页**：WAN 趋势图（Swift Charts）+ 设备排行
- **Wi-Fi 页**：双频电台状态 + 无线客户端
- **事件页**：设备上下线、WAN 断连恢复
- **Keychain 存密码**，SQLite 本地存历史，零云端、零遥测、**全部操作只读**

## 快速开始

```bash
# 构建
swift build -c release

# 运行调试 CLI（密码经环境变量）
AIRSCOPE_ROUTER_PASSWORD=你的密码 swift run airscope-probe verify

# 打包并启动 App（首次用 App 自身身份种入 Keychain）
./Scripts/make-app.sh
open build/AirScope.app --args -seedPassword 你的密码
```

> 密码只进 macOS Keychain。`-seedPassword` 仅为开发便利：让 App 自己写 Keychain，
> 避免其他二进制创建的条目触发 ACL 授权弹窗。也可在 App 设置页手动输入。

## 项目结构

```
Sources/AirScopeKit/        协议无关核心库
  TPLink/                   TP-Link stok 协议（TPSecurity/TPClient/TPModels/TPLinkAdapter）
  RouterAdapter 协议 + MockRouterAdapter
  DeviceRegistry            设备去重/别名/离线判定
  TrafficAccumulator        速率→累计流量积分
  Storage/SQLiteStore       sqlite3 薄封装
  KeychainStore
Sources/airscope-probe/     调试探针 CLI（login/info/devices/wifi/watch/verify）
Sources/AirScopeApp/        SwiftUI 菜单栏 + 主窗口
docs/tplink/                逆向文档：协议、认证算法、接口清单、样例响应
Scripts/make-app.sh         .app 打包
```

## TP-Link 协议要点（详见 docs/tplink/）

- 登录 `POST /`：`{"method":"do","login":{"password":<securityEncode 编码>}}` → `stok`
- 数据 `POST /stok=<stok>/ds`：`{"method":"get",...}`（合并多域一次取回）
- 密码编码为固定盐+固定字母表的混淆（非加密），黄金测试向量见 `authentication.md`
- **该固件不提供累计流量计数器**——App 以 3s 采样速率自行积分，UI 如实标注

## 免责与安全

- 仅向用户配置的路由器地址发送请求；所有数据请求为只读 `get`
- 修改 WiFi、重启、禁用设备等管理操作不在本应用能力范围内（协议层也未实现）
- 请勿将 `docs/tplink/sample-responses/raw/`（含真实 MAC/IP）提交或分享
