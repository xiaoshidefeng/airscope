# Authentication · TP-Link 国产 stok 协议（TL-XDR3010 易展版）

> 状态：**VERIFIED**（2026-11-08 真机登录成功 + curl 复现）

## 流程

```
1. POST http://192.168.1.1/
   Content-Type: application/json; charset=UTF-8
   Body: {"method":"do","login":{"password":"<securityEncode 编码后的密码>"}}
   → 200 {"error_code":0, "stok":"<URL编码的令牌>"}

2. 后续所有请求（数据 / 页面）走带 stok 前缀的路径：
   POST http://192.168.1.1/stok=<stok>/ds
   Body: {"method":"get", ...}
```

## 密码编码（securityEncode）

前端实现（提取自 `/web-static/dynaform/class.js`，与运行时一致）：

```js
// 运行时实际调用（注意参数顺序：常量在前，密码在后）
orgAuthPwd = (pwd) => securityEncode("RDpbLfCPsJZ7fiv", pwd, KEY3)

securityEncode = function(a, b, c) {
  var e = "", g = a.length, h = b.length, k = c.length;
  var f = g > h ? g : h;
  for (var p = 0; p < f; p++) {
    var l = 187, n = 187;
    if (p >= g)      n = b.charCodeAt(p);
    else if (p >= h) l = a.charCodeAt(p);
    else             { l = a.charCodeAt(p); n = b.charCodeAt(p); }
    e += c.charAt((l ^ n) % k);
  }
  return e;
}
```

KEY3（275 字符固定字母表，一字不差）：

```
yLwVl0zKqws7LgKPRQ84Mdt708T1qQ3Ha7xv3H7NyU84p21BriUWBU43odz3iP4rBL3cD02KZciXTysVXiV8ngg6vL48rPJyAUw0HurW20xqxv9aYb4M9wK1Ae0wlro510qXeU07kV57fQMc8L6aLgMLwygtc0F10a0Dg70TOoouyFhdysuRMO51yY5ZlOZZLEal1h0t9YQW0Ko7oBwmCAHoic4HYbUyVeU3sfQ1xtXcPcf1aT303wAQhv66qzW
```

**黄金测试向量**（真机抓包验证 + node 原版比对；真实密码向量仅存 gitignored 的 raw/）：

```
plaintext : AirScope-Demo-2026
encoded   : 42wiBwWUJKr4wDD7VQ   （19 字符 = max(len(常量15), len(密码19))）

admin      → WaQ7xbhc9TefbwK
p@ssw0rd!2024 → xlVQ3giBVAx0VwK
（空字符串）  → tyWcQbhc9TefbwK
```

> 注意：这只是混淆编码，不是加密——任何人拿到固件 JS 都能编码任意密码。
> 安全性由"仅限局域网 + 仅 HTTP"的现实约束决定，AirScope 不夸大其强度。

## stok 处理规则（实测）

1. 响应中的 `stok` 是 **URL 编码形态**（如 `%7C%21...`）。
2. 前端行为：`session = decodeURIComponent(stok)`，拼路径时再 `encodeURIComponent(session)`。
3. Swift 复刻：**decode 后按 JS `encodeURIComponent` 规则重编码**。JS 不编码的字符：
   `A-Za-z0-9 - _ . ! ~ * ' ( )`——与 Swift `URLComponents` 默认集不同，必须手写编码函数。
4. 错误响应：`{"error_code":-40401, ...}` → 会话失效，**静默重登录一次**后重放请求。
5. 多客户端：同一主机重复登录返回相同 stok，多客户端共享会话无互踢（实测）。

## 请求头要点

- `Content-Type: application/json; charset=UTF-8`（登录与 /ds 均是）
- 无 Cookie、无自定义签名头；鉴权完全依赖路径中的 stok。
- 响应体为 JSON；个别字段值是 URL 编码字符串（hostname、ssid、wlan_bs.key），需逐字段 decode。

## 安全红线（Adapter 实现必须遵守）

- 密码只存 macOS Keychain；日志/数据库/诊断导出中禁止出现明文密码、编码密码、stok。
- 登录仅由用户配置的地址触发，禁止跟随重定向到其他主机。
- `wlan_bs.key`（WiFi 密码）字段：解析时跳过或置空，绝不入库存展示。
