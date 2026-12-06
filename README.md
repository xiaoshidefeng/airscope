# AirScope

原生 macOS 菜单栏应用：监控整个局域网的设备与流量，无需频繁登录路由器后台。

当前适配：**TP-Link TL-XDR3010 易展版**（hw 3.0 / fw 1.0.2，stok 协议，只读）。

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-black) ![swift](https://img.shields.io/badge/swift-6-blue)

## 功能

- **菜单栏常驻**：Wi-Fi 图标（多态：已连接 / 需网页认证⚠ / 外网受限⚠ / 未连接✕）+ 实时上下行指示箭头（↓下行蓝 / ↑上行绿，有流量的一侧点亮）；图标旁显示内容可在设置切换——在线设备数 / 实时速率（↓52K ↑372K）/ 会话累计（↓1.2G ↑340M，本次运行观测值）；弹出面板即看 hero 速率（下行蓝/上行绿大数字）、迷你趋势、活跃设备行（点击直达设备详情）、连接异常时内嵌真实原因与修复入口（设置管理密码 / 立即重试 / 改为仅观测本机）
- **公共/酒店 Wi-Fi 模式（非受管网络自动切换）**：检测到网页认证门户（DHCP Option 114 / 系统 CaptiveNetwork / HTTP 302/511 探测）或离开受管路由器网段时，自动切为**本机观测**——概览给出认证状态与"打开认证页"一键入口、代理/VPN 冲突提醒、Wi-Fi 链路质量（RSSI/SNR/协商速率，无需定位权限）、本机网卡实时速率与会话累计（内核 64 位计数器）、公共网络安全体检（开放网络/随机 MAC/网段规模/DNS/代理）、DHCP 租约与认证门户线索；回到家庭网络自动恢复受管模式，也可在设置中固定模式
- **连接失败分流（不空转、不刷计数）**：每次失败先归因再定节奏——超时/重启/会话过期等瞬时故障指数退避重连（6s→60s 封顶）；密码未设置/不正确、管理地址不是路由器后台等配置问题第一次就进入「需处理」态，重试放慢到 10 分钟封顶。界面写明真实原因、已持续多久、下次何时自动重试，并给出修复入口（设置管理密码 / 立即重试 / 改为仅观测本机）；自动模式下路由器不可用时降级为本机观测，后台继续低速探测，恢复后自动切回。断连超过宽限期后，设备数与速率标注为过期数据，不再冒充实时值
- **品牌侧栏**：主窗口侧栏顶部常驻 logo + 实时连接状态（受管/非受管模式各自状态文案），任何页面一眼确认当前链路
- **设备列表**：在线/离线分组、搜索（名称/IP/MAC，无结果有引导空态）、排序（名称/实时速率/会话累计）、着色图标块 + 每台设备实时速率与频段（2.4G/5G）、随机 MAC 标记；非受管模式下诚实说明原因并展示本机档案与历史受管设备归档
- **设备详情（下钻）**：任意页面点击设备即可进入——流量概况（实时速率、会话累计、占 WAN 比重）、流量历史（1 小时/24 小时/7 天，区间累计/峰值/均值，SQLite 采样）、连接信息（IP/MAC 点击即复制）、命名与图标、相关事件
- **全局动线**：概览/流量排行/Wi-Fi 客户端/事件页的设备行均可点击下钻；卡片右上角"查看全部"直达对应页面；连不上路由器时概览与菜单栏内嵌重连/检查设置按钮
- **概览页**：网络状态 hero（WAN IP 徽标 + 运行时长）+ 设备三联统计 + 实时流量大数字 + 趋势图 + 活跃设备（占比条显示"谁在吃带宽"）+ 最近事件
- **流量页**：WAN 实时速率 hero + 趋势图 + 设备排行（会话累计/实时速率双口径切换，名次 + 占比条，点击下钻）
- **Wi-Fi 页**：双频电台面板（每频段 SSID/信道）+ 无线客户端（点击下钻）
- **事件页**：设备上下线、WAN 断连恢复，按天分组（今天/昨天/更早），设备事件可点击跳转详情
- **诊断页**：自检清单（路由器连接/WAN/密码/数据库/采样管线/事件流）、WAN 可用性（在线率/断连次数/累计断连，事件表统计）、24h 每小时 WAN 流量分布、双频分布、频繁掉线设备、24h 新面孔、管理口延迟探测（HTTP→TCP53→TCP443 三级探测，绕过本地代理）；非受管模式下为公共网络自检（接口/认证/加密/代理/租约）+ 当前网关延迟 + 网络参数与门户线索 + 安全与隐私体检
- **Keychain 存密码**，SQLite 本地存历史，零云端、零遥测、**全部操作只读**

## 公共/酒店 Wi-Fi（非受管网络）工作方式

酒店、机场、咖啡馆的网页认证 Wi-Fi 无法管理路由器，AirScope 会自动切入**本机观测模式**，只看 macOS 本地系统状态与本机网卡，不向路由器后台发请求：

| 用户痛点 | AirScope 的呈现 |
|---|---|
| 到底有没有网？是不是要重新认证？ | 外网探测（Apple 标准探测地址 + RFC 8908 门户 API）区分「已在线 / 需网页认证 / 外网不可达」，状态进菜单栏与侧栏 |
| 认证页弹不出来 / 过期被踢 | 系统与 DHCP Option 114 提取门户地址，一键"打开认证页"；探测被拦原因（HTTP 302/511/注入页）；认证有效期与 DHCP 租约剩余时间提醒 |
| 登录页白屏、一直转圈 | 检测系统代理/VPN 开启并提醒"先临时关闭代理完成认证"；外网探测绕过本地代理，反映链路真实状态 |
| 网速慢是谁的问题？ | Wi-Fi 链路质量（RSSI/SNR/协商速率）+ 网关延迟：信号好但出口慢 → 酒店上游带宽/限速；信号差 → 换位置 |
| 这个网络安全吗 | 安全体检：开放无加密告警、随机 MAC 状态、/19 大网段共享提醒（关文件共享/隔空投送）、DNS 由网关代管提示 |
| 我用了多少流量 | 本机网卡 64 位计数器差分：实时速率、趋势图、会话累计（如实标注"仅本机，非全网 WAN"） |

模式判定：`设置 → 监控模式`，默认**自动识别**（门户/异网段特征 → 本机观测；路由器连不上 → 降级为本机观测并后台探测，恢复后自动切回；回到家庭网段 → 自动恢复受管轮询），可固定为「仅受管路由器」或「仅本机观测」。门户判定只认强信号（系统等待网页登录 / DHCP 下发门户 API）——家庭网络的系统门户阶段也可能停在 `Evaluate`，不能据此把家里当成酒店。隐私边界：本机观测只读系统本地状态；唯一的外部请求是 Apple 标准认证探测地址与当前网络 DHCP 下发的门户 API，可在设置中关闭。

## 开发验收钩子（可选启动参数）

`-useMock 1`（Mock 数据源）、`-page <overview|devices|traffic|wifi|alerts|diagnostics>`（启动直达某页）、
`-openDevice <n>`（首批设备出现后自动下钻第 n 台在线设备）、`-snapshot <path>`（渲染主窗口为 PNG 后退出，无屏幕录制权限依赖）、
`-snapshotPopover <path>`（渲染菜单栏弹出面板为 PNG，离屏 NSPanel 方式）、
`-openSettings`（验证设置窗口能否弹出后退出）、
`-storePath <path>`（把数据库指到别处，截图/模拟运行不往真实事件库里写测试事件）、
`-simulateHotel 1`（模拟酒店网页认证 Wi-Fi 未认证态）、`-simulateHotelOnline 1`（模拟酒店已认证态）。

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
  TPLink/                   TP-Link stok 协议（TPSecurity/TPEncoding/TPClient/TPModels/TPLinkAdapter）
  LocalNetwork/             非受管/公共 Wi-Fi 本机观测（InternetProbe 认证探测、HostEnvironment
                            环境快照、InterfaceTrafficSampler 网卡 64 位计数器）
  RouterAdapter 协议 + MockRouterAdapter
  DeviceRegistry            设备去重/别名/离线判定
  TrafficAccumulator        速率→累计流量积分（实时侧）
  TrafficMath               梯形积分/小时分桶/WAN 可用性（统计侧，与实时侧共用断流口径）
  Storage/SQLiteStore       sqlite3 薄封装（异步写/事务/绑定参数）
  KeychainStore
Sources/airscope-probe/     调试探针 CLI（login/info/devices/wifi/watch/verify/all/dsdebug/keychain-set/keychain-clear）
Sources/AirScopeApp/        SwiftUI 菜单栏 + 主窗口（AppModel 轮询与本机观测轮询、LatencyProbe、导航与各页面视图）
docs/tplink/                逆向文档：协议、认证算法、接口清单、样例响应
Scripts/make-app.sh         .app 打包
Resources/logo.png          App 图标：打包脚本生成 AppIcon.icns 用；侧栏品牌头/菜单栏弹窗
                            通过 Sources/AirScopeApp/Resources/logo.png（同图拷贝）进 SwiftPM target
```

## TP-Link 协议要点（详见 docs/tplink/）

- 登录 `POST /`：`{"method":"do","login":{"password":<securityEncode 编码>}}` → `stok`
- 数据 `POST /stok=<stok>/ds`：`{"method":"get",...}`（合并多域一次取回）
- 密码编码为固定盐+固定字母表的混淆（非加密），黄金测试向量见 `authentication.md`
- **该固件不提供累计流量计数器**——App 以 3s 采样速率自行积分，UI 如实标注

## 免责与安全

- 仅向用户配置的路由器地址发送请求；所有数据请求为只读 `get`
- 非受管（公共 Wi-Fi）模式下唯一的外部请求是 Apple 标准认证探测地址（`captive.apple.com`）与当前网络 DHCP 下发的门户 API（RFC 8908/8910），均可在设置中关闭；其余全部数据来自 macOS 本地系统状态
- 修改 WiFi、重启、禁用设备等管理操作不在本应用能力范围内（协议层也未实现）
- 请勿将 `docs/tplink/sample-responses/raw/`（含真实 MAC/IP）提交或分享

## 许可证

[MIT](LICENSE)
