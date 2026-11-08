# API Catalog · TL-XDR3010 易展版（fw 1.0.2 Build 220408, hw 3.0）

> 所有条目均于 2026-11-08 对真机验证。**AirScope 只允许调用 status=VERIFIED 且 method=get 的条目。**
> 样例见 `sample-responses/sanitized/`（入库）/ `sample-responses/raw/`（gitignore，含真实 MAC/IP）。

## 通用约定

- Base: `http://192.168.1.1`
- 数据请求：`POST /stok=<stok>/ds`，JSON 体，`"method":"get"` 结尾
- 响应顶层 `error_code`：`0`=成功；`-40401`=未授权（重新登录）；`-40101`=请求形状错误
- 一条 /ds 请求可**并行查询多个域**（UI 即如此），AirScope 也采用合并查询降低轮询压力

## A. 认证

| # | 端点 | 方法 | 状态 |
|---|---|---|---|
| A1 | `POST /` body `{"method":"do","login":{"password":"<encoded>"}}` | POST | VERIFIED |

成功 → `{"error_code":0,"stok":"..."}`。详见 authentication.md。

## B. 路由器信息

| # | 请求体 | 状态 | 关键响应字段 |
|---|---|---|---|
| B1 | `{"device_info":{"name":"info"},"method":"get"}` | VERIFIED | `device_model` `device_name` `hw_version` `sw_version` `device_info` `domain_name` |
| B2 | `{"network":{"name":["wan_status","wan_status_2"]},"method":"get"}` | VERIFIED | 见下 |

`wan_status` 字段：`link_status`(1=连) `phy_status`(1=插线) `proto`(dhcp/pppoe/…) `ipaddr` `gateway` `pri_dns` `up_time`(秒)
**⚠️ 单位注记**：`wan_status.up_speed/down_speed` 与设备速率单位不一致——实测 PS5 以 11.8MB/s 下载时设备字段为 `11802570`（B/s），WAN 字段为 `~12000`（KB/s 推断）。Adapter 中 WAN 速率按 KB/s 建模，并在 watch 模式持续复核；两口径**绝不在同一加总中使用**。

## C. 设备（核心）

| # | 请求体 | 状态 | 说明 |
|---|---|---|---|
| C1 | `{"hosts_info":{"table":"online_host"},"method":"get"}` | VERIFIED | 仅当前在线设备 |
| C2 | `{"hosts_info":{"table":"host_info","name":"cap_host_num"},"network":{"name":"iface_mac"},"hyfi":{"table":["connected_ext"]},"method":"get"}` | VERIFIED | 设备管理页同款：全部已知设备 + 路由器 MAC + 易展节点 |

**host_info 条目结构**（每条包裹在 `{"host_info_<n>": {...}}` 数组里）：

| 字段 | 含义 | 实测值示例 |
|---|---|---|
| `mac` | 设备 MAC（主键，小写连字符） | `aa-bb-cc-dd-ee-ff` |
| `ip` | 当前 IP | `192.168.1.x` |
| `hostname` | 主机名，**URL 编码**，可为空 | `chuangmi%2Dplug%2D...` |
| `type` | 连接类型：`0`有线 `1`主人WiFi `2`访客WiFi | `1` |
| `wifi_mode` | 频段：`0`=2.4G `1`=5G（有线时为 `0`，需按 type 区分） | `1` |
| `parent_mac` | 所连 AP/易展节点的 MAC | `ec-…`（=本机） |
| `is_mesh` | 是否易展子节点 | `0` |
| `up_speed` / `down_speed` | **实时速率，B/s** | `11802570` |
| `up_limit` / `down_limit` | 限速配置（0=未限） | `0` |
| `blocked` | 是否被禁用上网 | `0` |
| `is_cur_host` | 是否本机（运行 AirScope 的 Mac） | `1` |
| `ssid` | 所连 SSID（易展多 AP 时有意义） | `""` |

> `host_info`（全部已知）与 `online_host`（在线）的差集 = 已离线设备。
> 实测 `host_info` 条目无显式在线标志，**在线状态以 online_host 集合为准**。

## D. WiFi

| # | 请求体 | 状态 | 关键字段 |
|---|---|---|---|
| D1 | `{"wireless":{"name":["wlan_host_2g","wlan_host_5g","wlan_bs"]},"method":"get"}` | VERIFIED | 见下 |

- `wlan_host_2g` / `wlan_host_5g`：`enable` `ssid`(URL编码) `channel`(`0`=auto) `bandwidth` `power` `mode` `twt` `ofdma`
- `wlan_bs`（易展统一 SSID）：`ssid` `wifi_enable` `key`(**WiFi 密码——解析层必须丢弃，禁止入库/日志/UI**)

## E. 易展拓扑

| # | 请求体 | 状态 | 说明 |
|---|---|---|---|
| E1 | `{"hyfi":{"table":"connected_ext"},"method":"get"}` | VERIFIED | 子节点列表；单机部署为空数组。可并入 C2 查询 |

## F. 不可用 / 禁用

| 能力 | 结论 |
|---|---|
| 累计流量计数器（整机/每设备） | **不存在**。UI 仅显示实时速率。AirScope 自行采样累积（TrafficAccumulator） |
| 信道扫描/周边 AP 列表 | 未在菜单暴露，**不追** |
| 一切 `method:"do"`（重启/改配置/禁用设备/测速…） | **禁止**（Spec 只读红线） |

## AirScope 轮询计划（单一合并请求）

```
POST /stok=<stok>/ds
{
  "hosts_info": {"table": "online_host"},
  "network":    {"name": ["wan_status"]},
  "wireless":   {"name": ["wlan_host_2g", "wlan_host_5g", "wlan_bs"]},
  "method": "get"
}
```

- 设备 + 速率：每 3–10s（前台 3s，后台 10s）
- 全量已知设备（含离线差集）：每 60s 一次（C2）
- 路由器信息（B1）：连接建立时 + 每 15min
