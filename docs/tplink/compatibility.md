# Compatibility · 固件/型号兼容性

## 已验证

| 型号 | 硬件 | 固件 | 协议 | 结果 |
|---|---|---|---|---|
| TL-XDR3010 易展版 | 3.0 | 1.0.2 Build 220408 Rel.61706n | stok + `/ds` JSON（本文档所述） | ✅ 全部只读端点可用 |

## 同协议其他型号（未验证，仅线索）

以下设备的公开逆向项目使用了**相同族**的 stok/`/ds` 协议（登录体、securityEncode 常量一致），
AirScope 的 TPLinkAdapter 预计可直接工作，但**每个字段都必须重新验证**（见 Spec：不盲用他型号接口）：

- TL-XDR5430 / TL-XDR6088 等国产 XDR 系列（同代易展固件）
- Archer 国行部分型号（AX 系列国行）

## 明确不同协议（不可复用本 Adapter）

- 国行老界面（`cgi-bin/`，XDR 之前的 WDR 系列）
- 海外 Archer 新 UI（Archer AX21 等，Basic/Switch API + RSA/AES 加密登录）
- Omada 商用系列（控制器协议）

## 升级固件后的再验证清单

1. 重跑 `airscope-probe verify`（登录取 stok → 逐端点 get → diff sample-responses）
2. 检查 `device_info.info.sw_version` 是否变化 → 更新 router-profile.md
3. 若 `-40101` 增多：前端 JS 改版，重新抓 `web-static/dynaform/uci.js` 对比域名/字段
4. 更新本表 + api-catalog 状态列

## 探测策略（Adapter 内建）

`TPLinkAdapter.probe()` 依次：
1. `GET /` → 页面含 `proName="TL-…"` → 国产 dynaform UI → 本协议
2. 登录成功后请求 B1（device_info）→ 成功则标记 `capabilities.routerInfo = true`
3. 逐个探测 C1/C2/D1/E1 → 生成 `RouterCapabilities`，UI 只展示 true 的能力
