# 央视频(yangshipin.cn)直播 m3u8 地址生成逻辑

> 本文档记录 `https://www.yangshipin.cn/tv/home` 网页端"如何从频道 ID 拿到可播放的 HLS(m3u8)地址"的完整链路。
> 依据:2026-08 从官网 `chunk-vendors.86ef4b5a.js` / `app.aa260297.js` 逆向还原。
> 所有常量均为**生产环境(prod)**取值,`test=on` / `prerelease=on` 分支已剔除。

---

## 0. 结论速览

直播 m3u8 **不是静态地址**,而是按请求即时签发的短时会话:

```text
频道列表(capi.yangshipin.cn)
   │  得到 livepid(频道 PID) + cnlid(栏目/频道号)
   ▼
① POST /v1/player/auth           → 拿 yspPlayerToken(短时 token)
   │
   ▼
② 组装 get_live_info 请求体(含 cKey + signature)
   │
   ▼
③ POST /v1/player/get_live_info  → 拿 playurl + chanll.code
   │
   ▼
④ 解码 chanll.code → eval → revoi
   │
   ▼
最终地址 = playurl + "&revoi=" + revoi   (+ extended_param)
```

四个自定义算法里,**①③的 `signature` 与 guid 可直接复刻**,`cKey` 与 `chanll.code` 依赖官方 bundle 内的混淆代码,无法静态照抄(见 §6)。

---

## 1. 固定常量(生产环境)

| 名称 | 值 | 用途 |
|---|---|---|
| `PLATFORM` (`tu`) | `5910204` | 请求体 `platform` / cKey 入参 |
| `CHANNEL` (`Ec`) | `ysp_tx` | 请求体 `channel` |
| `YSP_APPID` (`Oc`) | `519748109` | 请求头 `yspappid` |
| `APP_VER` (`Pc`) | `V1.0.0` | 请求体 `appVer` / `app_version` |
| 盐 `Tc` | `0f$IVHi9Qno?G` | `get_live_info` 的 `signature` |
| 盐 `Ac` | `n@7QKk%YeSjfw%22` | `/v1/player/auth` 的 `signature` |
| `LIVE_BASE` (`Zc`) | `https://player-api.yangshipin.cn/` | 播放接口基址 |

---

## 2. 可复刻的通用工具函数

### 2.1 guid 生成

官网逻辑:优先读 localStorage/cookie 里的 `guid`,没有则用
`时间戳(36进制) + "_" + 随机数(36进制,去掉前导 "0.")` 生成并写回。

```python
import time, random

def gen_guid():
    t = int(time.time() * 1000)
    e = base36(t)                       # 十进制 -> 36 进制字符串
    n = base36(random.randint(0, 10**16))  # 随机数 36 进制(去掉前导 "0.")
    return f"{e}_{n}"
```

> 生产上 guid 是会话级缓存值;每次请求可复用同一个 guid,不必每次新造。

### 2.2 rand_str 生成

10 位随机字符串,字符集 `ABCDEFGHIJKlMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789`
(注意大写 `I` 后紧跟小写 `l`)。

```python
import random
CHARS = "ABCDEFGHIJKlMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
def rand_str(n=10):
    return "".join(random.choice(CHARS) for _ in range(n))
```

### 2.3 signature(可复刻,MD5)

签名算法 = **把参数字典按键名排序 → 拼成 `k=v&k=v` → 末尾直接追加盐 → MD5(hex)**。
直播接口里 `au`(盐 `Tc`)和 `su`(盐 `Ac`)都是这个算法,只是盐不同。

```python
import hashlib

def sign(params: dict, salt: str) -> str:
    parts = []
    for k in sorted(params.keys()):
        v = params[k]
        if isinstance(v, (list, tuple)):
            v = ",".join(str(x) for x in v)
        parts.append(f"{k}={v}")
    s = "&".join(parts) + salt
    return hashlib.md5(s.encode("utf-8")).hexdigest()
```

> 参考(bundle 里的 `au`/`su`):`n.sort()` 后 `e += n+"="+decodeURI(v)`,最后 `hex_md5(e + salt)`。

---

## 3. 完整请求流程

### 3.1 输入

- `livepid`:直播频道 PID(首页每个频道有 `pid`,如 CCTV-1 常为 `600001859` 一类)
- `cnlid`:频道栏目号,与 `livepid` 一起从频道列表接口拿到
- `guid`、`version = "V1.0.0"`、`ts = int(time.time())`

### 3.2 ① 前置鉴权 `/v1/player/auth`

```text
POST https://player-api.yangshipin.cn/v1/player/auth
Content-Type: application/x-www-form-urlencoded;charset=UTF-8
yspappid: 519748109
```

请求体(auth 请求体):

```python
auth_body = {
    "pid":      livepid,
    "guid":     guid,
    "appid":    "ysp_pc",
    "rand_str": rand_str(),
}
auth_body["signature"] = sign(auth_body, AC)   # 盐 Ac = n@7QKk%YeSjfw%22
```

响应取:

```python
token = resp["data"]["data"]["token"]   # -> 请求头 yspPlayerToken
ts_   = resp["data"]["data"]["ts"]      # -> 传给 yspticket 生成
```

### 3.3 ② 组装 `get_live_info` 请求体

```python
body = {
    "cnlid":       cnlid,
    "livepid":     livepid,
    "stream":      "2",          # 默认码流
    "guid":        guid,
    "cKey":        ckey,         # 见 §6,暂不可静态复刻
    "adjust":      "0",
    "sphttps":     "1",
    "platform":    "5910204",
    "cmd":         "2",
    "encryptVer":  "8.1",
    "dtype":       "1",
    "devid":       "devid",
    "otype":       "ojson",
    "appVer":      "V1.0.0",
    "app_version": "V1.0.0",
    "channel":     "ysp_tx",
    # defn 可选,清晰度
}
body["rand_str"]  = rand_str()
body["signature"] = sign(body, TC)          # 盐 Tc = 0f$IVHi9Qno?G
```

请求头:

```python
headers = {
    "yspappid":      "519748109",
    "Content-Type":  "application/json;charset=UTF-8",
    "yspPlayerToken": token,                 # 来自 ①
    # "yspticket": ticket,                   # 来自 §6,见下
}
```

### 3.4 ③ 请求并解析

```text
POST https://player-api.yangshipin.cn/v1/player/get_live_info
```

响应 `data.data`(iretcode == 0 时)关键字段:

```python
playurl        # 基础 HLS 地址
chanll         # JSON 字符串,内含混淆代码 o.code
extended_param # 追加参数(可选)
formats[]      # 多清晰度列表,每项 {fn, defnrate, defnname}
```

### 3.5 ④ 解码 chanll.code → revoi

```text
chanll = json.loads(resp["chanll"])
code   = Base64Decode(chanll["code"])        # 官方 Xc = Base64
revoi  = eval(code)                          # 浏览器里 window.eval(code)
```

### 3.6 ⑤ 拼最终 m3u8 地址

```python
final_url = playurl + "&revoi=" + revoi
if extended_param:
    final_url += extended_param
```

`final_url` 即交给播放器(以系统 `AVPlayer` 为例)的 HLS 地址。

---

## 4. 点播 `get_video_info`(同源,备用)

点播走同一条签名套路,端点与参数如下:

```text
POST https://player-api.yangshipin.cn/v1/player/get_video_info
yspappid: 519748109
```

```python
body = {
    "vid":          vid,
    "platform":     "5910204",
    "guid":         guid,
    "cKey":         ckey,            # qc(vid, ts, version, guid, platform)
    "encryptVer":   "8.1",
    "dtype":        "3",
    "sphttps":      "1",
    "otype":        "ojson",
    "appVer":       "V1.0.0",
    "app_version":  "V1.0.0",
    "channel":      "ysp_tx",
    "rand_str":     rand_str(),
}
body["signature"] = sign(body, "0f$IVHi9Qno?G")
```

响应地址:优先取 `vl.vi[0].ul.ui[0].url + ...`(`dltype==1` 走 `?vkey=`,否则走 `hls.pt`),再追加 `extended_param`。

---

## 4.1 已验证可用的抓取方式(无头浏览器复现官方请求)

上面的 `cKey`/`yspticket`/`revoi` 需要官方 bundle 现场执行。最简单、最不易失效的做法是:
**用无头 Chrome 打开官方直播页,让它自己走完整个链路,再从网络日志里截下最终 m3u8**。

仓库已提供脚本:`scripts/yangshipin_live.mjs`。

```bash
cd scripts
npm install ws          # 首次运行前
node yangshipin_live.mjs           # 默认 CCTV1
node yangshipin_live.mjs "CCTV5"   # 指定频道
```

脚本原理:CDP 连接 → `Page.navigate` 到 `https://www.yangshipin.cn/#/tv/home` →
点击"电视" tab → 点频道 → 监听 `Network.responseReceived` → 输出 `.m3u8` 地址。

### 实测抓到的完整链路(CCTV1,pid=600001859)

```text
① POST /v1/player/auth
   body: pid=600001859&guid=mt8rfmlw_b227amedkmu&appid=ysp_pc
         &rand_str=C1wtr17FDD&signature=41f0724d00f8c3cea29b662f55070d82
② POST /v1/player/get_live_info
   body: {"cnlid":"2024078201","livepid":"600001859","stream":"2",
          "guid":"mt8rfmlw_b227amedkmu","cKey":"--01F53...A2406",
          "adjust":1,"sphttps":"1","platform":"5910204","cmd":"2",
          "encryptVer":"8.1","dtype":"1","devid":"devid","otype":"ojson",
          "appVer":"V1.0.0","app_version":"V1.0.0","channel":"ysp_tx",
          "defn":"fhd","rand_str":"YhljRwcCQB","signature":"c4326138..."}
③ 最终地址(明文 HLS,无 EXT-X-KEY / 无 DRM):
   https://hlslive-tx-cdn.ysp.cctv.cn/<hash>/2024078203_web.m3u8
     ?from=player&svrtime=1787668182&pid=600001859&cdn=5510&revoi=
     &app_id=519748109&guid=mt8rh1y2_scdux6nvv9l
     &ysign=de2232a0c4f7b2c0a89725201788a69e&ytime=1787668182&ytype=1
```

### 实测确认的结论

- playlist 是标准 **`#EXTM3U` + `#EXT-X-VERSION:3` + `.ts` 分片**,无 `EXT-X-KEY`,AVPlayer 可直接播;
- 单个分片约 2~3MB,是真实 MPEG-TS 视频流;
- 地址带 `ysign`/`ytime`(签发于 `ytime` 时刻),**几分钟后会过期** → 播放前要重新获取;
- CCTV1~CCTV17 基本频道免费可播;风云剧场/VIP 频道走另一套付费校验,此法不适用;
- 移动 UA 会跳转 `m.yangshipin.cn`,脚本用桌面 headless,不受影响。

---

## 5. 与项目现有能力的对照

本项目播放层已具备,无需新增播放器:

- 系统引擎 `AVPlayer` 可直接播标准 HLS(§3.6 的 `final_url`);
- 若需携带 Referer/UA,`TVBoxShared/.../PlaybackEngines.swift` 的
  `VLCPlaybackEngine`(L201)/`IJKPlaybackEngine`(L316)/`TVSystemPlaybackEngine`(L124)
  已支持 `:http-referrer` / `:http-user-agent` / `AVURLAssetHTTPHeaderFieldsKey`;
- 网络层 `NetworkManager.getString(_:headers:)`(`TVBoxCore/Services/NetworkManager.swift` L43)
  已支持自定义 headers,可直接用于上面的 POST。

---

## 6. 尚不能静态复刻、需要执行官方 bundle 的两处

以下两处是**运行时生成的私有签名**,不能从 bundle 文本直接抄成常量,只能
在 Node/浏览器环境加载官方 `chunk-vendors.js` + `app.js` 后调用其导出函数:

1. **`cKey`(直播 `sc` / 点播 `qc`)**
   - 直播调用点:`sc(cnlid, ts, version, guid, platform)`(bundle 内 `sc` 被别名成 `ts`);
   - 点播调用点:`qc(vid, ts, version, guid, platform)`;
   - 静态只能确定入参签名,内部实现为混淆函数。

2. **`yspticket`**
   - 调用点:`_c(pid, ts, cnlid, guid, appId, appVer)`,生成后放进
     `get_live_info` 的 `yspticket` 请求头。

3. **`chanll.code` 的 `revoi`**
   - 该段为 Base64 后的 JS 字符串,必须 `eval` 后才能得到 `revoi`。

执行官方 bundle 的典型姿势(参考,`app.js` + `chunk-vendors.js` 需补齐浏览器环境):

```js
window = global;
Object.defineProperty(window, "location", { value: {
  href: "https://www.yangshipin.cn/#/tv/home",
  hostname: "www.yangshipin.cn", host: "www.yangshipin.cn",
  hash: "#/tv/home", search: "", port: "", protocol: "https",
}});
Object.defineProperty(window, "navigator", { value: {
  userAgent: "<你的 UA>", platform: "Win32", appName: "Netscape", appCodeName: "Mozilla",
}});
Object.defineProperty(window, "document", { value: {
  URL: "https://www.yangshipin.cn/#/tv/home", referrer: "",
  createElement: () => ({ setAttribute: () => {}, pathname: "/", href: "https://www.yangshipin.cn/#/tv/home", hostname: "www.yangshipin.cn", hash: "#/tv/home", host: "www.yangshipin.cn", search: "", port: "", protocol: "https" }),
}});
Object.defineProperty(window.document, "currentScript", { value: { src: "https://www.yangshipin.cn/js/app.js" } });

// 加载 chunk-vendors.js 与 app.js,将生成 cKey 的函数绑定到 window 后调用。
```

---

## 7. 落地建议(与项目现状对齐)

- **签名/过期刷新不要放在客户端**:上面的 `token`、`yspticket`、`cKey` 都是短时会话,过期即失效;
  更稳的做法是让服务端(`tvbox-worker` 或独立网关)持有这套逻辑,App 通过
  现有直播配置(M3U 或 `lives[].channels`)消费最终 `final_url`。
- 若一定要在 App 内实现,复用 §5 的 `NetworkManager`(带 headers)发起 §3 的请求,
  再用系统引擎播放 `final_url`。
