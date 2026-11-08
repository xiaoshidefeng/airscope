# Router Profile · TP-Link TL-XDR3010 易展版

> 状态：**VERIFIED**（2026-11-08 实测于真机）
> 本文件是 AirScope TPLinkAdapter 的首要依据。

## 基本信息（来自 `device_info` 实测响应）

| 项目 | 值 | 数据源字段 |
|---|---|---|
| 型号 | TL-XDR3010 易展版 | `device_info.info.device_model` |
| 完整名称 | TP-LINK Wireless Router TL-XDR3010易展版 | `device_info.info.device_name` |
| 硬件版本 | TL-XDR3010易展版 3.0 | `device_info.info.hw_version` |
| 固件版本 | 1.0.2 Build 220408 Rel.61706n | `device_info.info.sw_version` |
| 管理域名 | tplogin.cn | `device_info.info.domain_name` |
| 产品 ID | 806395939（脱敏前后一致的风险低，仍视作敏感） | `device_info.info.product_id` |
| 管理地址 | `http://192.168.1.1/`（HTTP，无 HTTPS） | 用户配置 |
| 登录方式 | 仅密码（`gUsernameSupport=false`），无用户名 | 登录页 JS |

## 能力矩阵（实测结论）

| 能力 | 可用性 | 端点/说明 |
|---|---|---|
| 设备列表（含离线已知设备） | ✅ | `hosts_info` `table=host_info` |
| 仅在线设备列表 | ✅ | `hosts_info` `table=online_host` |
| 每设备实时上/下行速率 | ✅ | `up_speed` / `down_speed`，**单位 B/s（字节每秒，经 PS5 11.8MB/s 与 UI 显示比对确认）** |
| 设备频段 | ✅ | `wifi_mode`：`0`=2.4G，`1`=5G |
| 设备连接类型 | ✅ | `type`：`0`=有线，`1`=主人 WiFi，`2`=访客 WiFi |
| 设备所连 AP（易展节点） | ✅ | `parent_mac`（单机场景全部指向本机 MAC） |
| 全局 WAN 实时速率 | ✅ | `network.wan_status.up_speed/down_speed` ⚠️ 单位疑似 **KB/s**（与设备字节数单位不一致，见 api-catalog 注记，Adapter 中分开建模） |
| WAN 连接状态 | ✅ | `wan_status.link_status/phy_status/proto/ipaddr/up_time` |
| 双频 WiFi 信息 | ✅ | `wireless` `wlan_host_2g` / `wlan_host_5g`（ssid/channel/bandwidth/enable） |
| 易展统一 SSID | ✅ | `wireless.wlan_bs`（⚠️ 响应含 WiFi 密码 `key`，**严禁记录/展示**） |
| 易展拓扑 | ✅ | `hyfi` `table=connected_ext`（单机时为空数组） |
| 累计流量计数器 | ❌ | 全部 UCI 域中不存在；App 需自行用速率采样累积 |
| 每设备历史流量 | ❌ | 同上 |

## 行为特征

- **会话**：stok 令牌制；同主机重复登录返回**同一个 stok**（实测浏览器 + curl 并发使用同一 token 均成功，不存在互踢）。
- **认证错误码**：`-40401`（未授权/会话失效）；参数错误 `-40101`。
- **hostname**：URL 编码（如 `chuangmi%2Dplug%2D...`），需 decodeURIComponent；随机 MAC 设备可能为空串。
- **随机化 MAC**：本机 iPhone/Mac 等呈现本地管理位地址（如 `06-…`/`8a-…`），跨网络不可作为稳定身份，AirScope 已按 Spec 处理。
- **速率波动**：单次采样可能为 0，UI 显示需要平滑/容忍零样本。

## 固件依赖警告

本档案仅适用于 `1.0.2 Build 220408` + 硬件 3.0。TP-Link 各固件间接口无兼容承诺，
升级后必须重新执行 api-catalog 中的验证流程再使用。
