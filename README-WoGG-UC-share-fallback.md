# 网盘 Share 播放兜底链 —— 完整改造流程与实操记录

> 本文档记录一次完整的技术改造:让 WoGG(玩偶,`fty.jar`)里被 `Ud.v()` 门控
> 的**单电影 UC 分享**能返回真实播放数据。全部结论来自实测(下载/运行/抓包/curl),
> 不靠猜。日期:2026-08-13。涉及代码仅在 `tvbox-worker/worker-android/`,网关未改。

---

## 1. 目标

用真实登录 cookie 测试真实 UC 分享,直到 detailContent 返回可播放数据:

```
detailContent("https://drive.uc.cn/s/70021f396e664")   # 【台影】器子,单电影
  → 期望 vod_play_from = "优汐原"
  → 期望 vod_play_url  = "器子.2025.1080p国语中字.mp4$<可播流URL>"
```

## 2. 根因(逐条实证)

| # | 现象 | 根因 |
|---|---|---|
| 1 | jar 走完 walk 但 `filesCount=0`、`vod_play_url=""` | fty.jar 的 `Ud.v(String)` 只放行带剧集标记(第N集/E01/年份…)的文件;**单电影被整个丢弃**。jar 自己永远给不出该分享的播放流 |
| 2 | jar 的 detailContent 偶发 `SSLHandshakeException: connection closed` / NPE | jar 内 OkHttp 在 worker 环境网络不稳;且异常会让整次请求死掉 |
| 3 | 兜底链的 `file/sort`、`save` 全部返 `401 require login [guest]` | **决定性根因**:`SHARED_CLIENT` 挂了 `MEMORY_JAR` cookieJar,扫码换码流程缓存了 `pc-api.uc.cn` 的 `_UP_*` cookie;OkHttp `BridgeInterceptor` 会用 cookieJar 的 cookie **整体替换**手动设置的 `Cookie` 头 → 真实 `__pus` 登录态被顶掉。同样请求从宿主 curl 是 200(无 cookieJar),worker 里 401,唯一差异就是 client 配置 |

## 3. 改造方案:worker 侧通用兜底链

**通用、不特判源**。触发条件(全满足才介入):
1. jar 的 detailContent 返回空 `vod_play_url`(或非 JSON / 抛异常);
2. `ids[0]` 是 UC/Quark 分享链接(`detectDrive` 识别);
3. `savedCookies` 里已有该网盘的登录态(由扫码/推送/启动恢复写入)。

兜底链自跑(复刻 jar 已 curl 实证的全链):

```
token(POST sharepage/token,无需 cookie) → stoken
  → detail 下钻(depth≤3,取 obj_category=video / format=video/* 里 size 最大的)
  → 查自有盘根 file/sort(按 file_name+size 匹配已转存副本)→ ownerFid
      └─ 没副本 → save_as → task 轮询(task_id)取 save_as_top_fids[0]
  → play(v2/play,ownerFid)→ 流URL + 捕获 Set-Cookie 的 Video-Auth / __puus
```

产出:
- **detailContent 注入**:`vod_play_from=优汐原`、`vod_play_url=<名>$<流URL>`;
- **playerContent 拦截**:`id` 是兜底产出的流URL → 直接回
  `{url, header:{Cookie:"Video-Auth=…; __puus=…", Referer:"https://drive.uc.cn/", User-Agent:<浏览器UA>}}`。
  流URL 有 auth_key 时效,缓存按流URL key,>20 分钟用 ownerFid 重新 `panPlay` 刷新。

## 4. 代码改动(全部在 `worker-android/app/src/main/java/com/github/tvbox/osc/server/RemoteServer.java`)

### 4.1 新增:网盘 share 兜底块(插在 `injectPlayerContent` 之后)

| 方法 | 作用 |
|---|---|
| `PanSession`(内部类)+ `panSessions` | 按流URL缓存一次解析会话(drive/shareId/ownerFid/streamUrl/videoAuth/puus/updatedAt) |
| `panDetailFallback(result, ids)` | detailContent 兜底入口:容忍 jar 返回空串/非 JSON;满足触发条件就跑链注入 |
| `panPlayerFallback(id)` | playerContent 兜底:命中缓存直接回 header;>20 分钟重取刷新 |
| `panSharePlay(shareUrl, drive)` | 完整链编排,返回 `{url,ownerFid,shareId,videoAuth,puus,name}` |
| `panToken` | POST `sharepage/token` → stoken |
| `panFindVideo` | 递归下钻找最大视频文件(depth≤3) |
| `panFindInDrive` | 自有盘根 `file/sort` 按 file_name+size 匹配已转存副本 |
| `panSaveAs` + `panPollTask` | 转存 + task 轮询取 top_fids(save 响应也可能直接带 `task_sync:task_resp`) |
| `panPlay` | `v2/play` → 流URL + 解析 Set-Cookie 里的 Video-Auth/__puus |
| `panGetAuth/panPostAuth/panPostAuthFull/panExecute` | 带登录态 HTTP(全走 `PAN_CLIENT`) |
| `applyPanAuthHeaders` | UA + Referer + Cookie 头 |

### 4.2 新增:`PAN_CLIENT`(不带 cookieJar)

```java
/** 网盘兜底链专用 client:不带 cookieJar。
 *  SHARED_CLIENT 的 MEMORY_JAR 会缓存建码/换码时 pc-api.uc.cn 的 _UP_* cookie,
 *  OkHttp BridgeInterceptor 会用 cookieJar 的 cookie 整体替换手动设置的 Cookie 头
 *  → 真实 __pus 登录态被顶掉 → 401 require login [guest]。兜底链自己管理 Cookie 头,不用 jar。 */
private static final OkHttpClient PAN_CLIENT = new OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .build();
```

**这是本次最关键的修复**。`panGetAuth / panPostAuth / panPostAuthFull` 全部从
`execute()`(走 SHARED_CLIENT)改为走 `PAN_CLIENT`。

### 4.3 修改:`dispatch` 的 detailContent 分支

jar 抛异常不再杀掉整次请求,留空给兜底链:

```java
if (method.equals("detailContent")) {
    List<String> ids = toStringList(req.optJSONArray("ids"));
    String result;
    try {
        result = sp.detailContent(ids);
    } catch (Throwable th) {
        SpiderDebug.log(th);
        result = "";
    }
    String fb = panDetailFallback(result, ids);
    return fb != null ? fb : result;
}
```

### 4.4 修改:detailContent 方法级超时放宽到 90s

```java
// detailContent 可能触发网盘兜底链(token→detail→save_as→task轮询→play),
// 慢于普通 20s;网关/iOS 读超时是 120s,这里放宽到 90s 对齐。
long methodTimeout = method.equals("detailContent") ? 90 : WorkerExecutor.TIMEOUT_SECONDS;
```

### 4.5 修改:`/debug/pan` 加 savedCookies 测试钩子

`?cookie=` 除了注入 jar 字段外,同时 `savedCookies.put(drive, cookie)`,让测试时
真实 cookie 也进兜底链读取的 map。

### 4.6 调试日志

链上每步打 `[PANFB]` 标记(token 状态 / 找到的视频 / inDrive / saveAs / play / chain
概要),stage 级别,便于线上排查;响应大 JSON 只打失败/概要。

## 5. 构建 / 安装 / 起服(实际执行命令)

```bash
cd tvbox-worker/worker-android
./gradlew assembleDebug                                   # 编译(报错即修,见下)

APK=app/build/outputs/apk/debug/app-debug.apk
adb -s emulator-5554 install -r "$APK"                    # 装机
adb -s emulator-5554 shell am start -n com.tvbox.worker/.LauncherActivity
adb -s emulator-5554 forward tcp:9090 tcp:9090            # 端口转发
curl -s http://127.0.0.1:9090/health                      # 等 "OK"
```

编译期踩的两个坑(均已修):
- `Response` 名字冲突:文件里 `Response` 默认是 NanoHTTPD 的 → `panPostAuthFull` 里
  显式写 `okhttp3.Response`;
- `panSharePlay` 里 `play.put("name", …)` 在 try 块外 → 包一层 try/catch。

## 6. E2E 验证(真实 cookie,全链路)

测试 cookie:`/tmp/uc_cookie.txt`(513 字符的真实 UC 登录态)。

### 6.1 注入 cookie + 观察 jar 内部 walk(确认根因)

```bash
COOKIE=$(cat /tmp/uc_cookie.txt)
Q=$(python3 -c 'import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))' "$COOKIE")
curl -s "http://127.0.0.1:9090/debug/pan?jar=https://raw.liucn.cc/box/fty.jar&share=https%3A%2F%2Fdrive.uc.cn%2Fs%2F70021f396e664&cookie=$Q"
# → filesCount=0, productionDetailVideo.vod_play_url=""  (jar 门控实证)
```

### 6.2 detailContent → 拿到播放数据

```bash
curl -s -m 110 -X POST http://127.0.0.1:9090/api/spider/detailContent \
  -H "Content-Type: application/json" \
  -d '{"jarUrl":"https://raw.liucn.cc/box/fty.jar","sourceKey":"玩偶","api":"csp_WoGG","ext":"","ids":["https://drive.uc.cn/s/70021f396e664"]}'
# → vod_play_from = 优汐原
# → vod_play_url  = 器子.2025.1080p国语中字.mp4$https://video-play-c-zb.drive.uc.cn/...
```

链上日志(`[PANFB]`)：
```
token stoken=wWDnavNdaioX…
video=器子.2025.1080p国语中字.mp4/4254728828
inDrive=50a55f9ad5e64738aba3a4d216d7b8b6        # 命中预存副本,绕开 2GB 容量限制的 save_as
play=<流URL>  videoAuth=<…>  puus=<…>
```

### 6.3 playerContent → 返回 header

```bash
URL=$(从上面 vod_play_url 取 $ 后半段)
curl -s -X POST http://127.0.0.1:9090/api/spider/playerContent \
  -H "Content-Type: application/json" \
  -d "{\"jarUrl\":\"https://raw.liucn.cc/box/fty.jar\",\"sourceKey\":\"玩偶\",\"api\":\"csp_WoGG\",\"ext\":\"\",\"flag\":\"优汐原\",\"id\":\"$URL\",\"vipFlags\":[]}"
# → { url: <流URL>, header: { Cookie: "Video-Auth=…; __puus=…", Referer: "https://drive.uc.cn/", User-Agent: <浏览器UA> } }
```

### 6.4 拉流 → 206 + 有效 MP4

```bash
curl -s -m 30 -r 0-1048575 -o /tmp/stream_seg.bin \
  -H "Cookie: $COOKIE" -H "Referer: https://drive.uc.cn/" -H "User-Agent: $UA" "$URL"
# → HTTP 206 | 1048576 bytes | ~1.9 MB/s;file: ISO Media, MP4 Base Media
```

### 6.5 网关链路(8090)同样通过

detailContent / playerContent 经网关转发返回一致结果(网关只转发,worker 已内置新代码)。

## 7. 关键结论 / 经验

1. **单电影被 jar 门控是无解的(jar 逻辑)**,worker 侧兜底是唯一路径。
2. **流URL 必须带 play 响应的 Set-Cookie(`Video-Auth` + `__puus`)双 cookie + Referer + 浏览器 UA**,缺一即 403/412。
3. **OkHttp cookieJar 会顶掉手动 Cookie 头** → 需要显式登录态的请求走无 cookieJar 的 client(见 `PAN_CLIENT` 注释)。
4. **save_as 受账号容量限制**(本测试账号 2GB < 文件 4.2GB)→ 优先查自有盘 `file/sort` 命中预存副本,避免转存失败。
5. **detailContent 方法级超时从 20s 放宽到 90s**,与网关 WorkerClient readTimeout 120s、iOS postJSON 120s 对齐。
6. 通用原则:兜底只按「URL 是 uc/quark 分享 + 空 play_url + 有登录态」触发,不特判任何源。

## 8. 相关记忆(项目内)

- `worker-pan-share-fallback-chain` —— 兜底链触发条件、端点、会话缓存/刷新
- `worker-pan-fallback-okhttp-cookiejar` —— cookieJar 顶掉手动 Cookie 头的教训
- `wogg-uc-cookie-dual-path` —— jar 内部 cookie 双路径(推送不写请求侧字段)
- `worker-two-phase-timeout` —— 加载级 90s / 方法级 20s 对齐

---

## 9. 延伸修复:jar 分类卡 id(普通 vod_id)的兜底 —— 2026-08-13

> 上文的兜底链只认「ids[0] 是 UC/Quark **分享链接**」。实测发现 iOS 从分类进的
> 卡片 `ids[0]` 是 jar 内部数字 id(如 `109468`),兜底链不触发,详情页无集数。
> 本次让兜底链从 **jar walk 实际访问过的 share** 里补上这个缺口。全部改动仍在
> `worker-android/`,网关未改。

### 9.1 问题现象

iOS 点「玩偶电影」分类里的【台影】器子 → 详情页加载成功 → 点「立即播放」**无响应**。
用户定位:DetailViewController.swift:610
`guard index < info.currentEpisodes.count else { return }` 直接返回 —— `currentEpisodes` 空。

### 9.2 根因(证据链,不靠猜)

网关加 info 日志实测(iOS 实际请求):

```
[DETAIL] sourceKey=玩偶 jar=…/fty.jar api=csp_WoGG ids=[109468]
[DETAIL] resp={"list":[{vod_id:"109468", vod_name:"器子", …只有元数据,
        无 vod_play_from / vod_play_url}]}
```

worker 端日志坐实:

```
[DETAIL] ids=[109468] jarRaw={"list":[{…}]}   len=590   ← jar 只有元数据
[DETAIL] fb=NULL                                        ← 兜底不触发
```

- iOS 从分类点卡片,`ids[0]` = jar 分类卡 id `109468`(纯数字),**不是分享链接**;
- jar `detailContent(["109468"])` 把卡 id 解析成多个 UC/Quark share 并 walk,
  但 `Ud.v()` 剧集门控(单电影无剧集标记)把所有文件丢弃 → 返回无 play_url;
- 兜底链触发条件 `detectDrive("109468")` = null(非 URL)→ 返回 null 不兜底;
- iOS `parseDetail` 拿不到 play_url → `playUrlMap[playFlag]` 空 → guard 610 直接返回。

额外实证:jar 的 `playerContent("", "109468")` 也返回空串 —— 走播放兜底路线同样不通。

### 9.3 关键发现:jar walk 已经访问过这些 share

jar walk 109468 时,`installHttpLogging` 拦截器(改前已存在)打到 logcat 的出站请求:

```
JarHTTP: >> GET https://drive-pc.quark.cn/…/sharepage/detail?…&pwd_id=f2134902cff3…   ×27
JarHTTP: >> GET …&pwd_id=e67ab3a248af…   ×18
JarHTTP: >> GET …&pwd_id=dfbf73fd3747…   ×18
JarHTTP: >> GET https://pc-api.uc.cn/…&pwd_id=70021f396e664…   ×18   ← UC 分享,有登录态
```

**jar 内部把 109468 关联到多个 UC/Quark share 并 walk 过** —— 这就是「id → share」映射的
现成来源,worker 只要记下来就能复跑分享链。

### 9.4 修复:jarWalkShares 兜底(通用,不特判源)

`RemoteServer.java` 四处改动:

**9.4.1 新增字段**(panSessions 旁)

```java
/** 本次 detailContent 期间 jar walk 访问过的网盘 share(「drive|pwd」去重,保持访问顺序)。… */
private static final java.util.LinkedHashSet<String> jarWalkShares = new java.util.LinkedHashSet<>();
```

**9.4.2 installHttpLogging 拦截器收集**(取 `sharepage/detail` 的 `pwd_id`,按 host 分 drive)

```java
if (u.contains("sharepage/detail") && u.contains("pwd_id=")) {
    int pi = u.indexOf("pwd_id=") + 7;
    int pj = u.indexOf('&', pi);
    String pwd = pj < 0 ? u.substring(pi) : u.substring(pi, pj);
    if (pwd != null && !pwd.isEmpty()) {
        jarWalkShares.add((u.contains("quark") ? "quark" : "uc") + "|" + pwd);
    }
}
```

**9.4.3 detailContent 分支前清空**(避免跨请求串扰)

```java
jarWalkShares.clear();   // 记录本次 jar walk 访问的 share,兜底用
```

**9.4.4 panDetailFallback 重构:两步找 share**

第一步保持原逻辑:`ids[0]` 本身是 uc/quark share 且 cookie 有效 → 直接 `panSharePlay`;
第二步补缺口:否则遍历 `jarWalkShares`,跳过 `ali`/无 cookie 的 drive,用
`https://drive.uc.cn/s/{pwd}` / `https://pan.quark.cn/s/{pwd}` 复跑,取第一个出流成功的。

```java
if (chain == null) {
    for (String ds : jarWalkShares) {
        String d = ds.substring(0, ds.indexOf('|'));
        String pwd = ds.substring(ds.indexOf('|') + 1);
        if ("ali".equals(d)) continue;
        String cookie = savedCookies.get(d);
        if (cookie == null || cookie.isEmpty()) continue;
        String sUrl = "uc".equals(d) ? "https://drive.uc.cn/s/" + pwd : "https://pan.quark.cn/s/" + pwd;
        SpiderDebug.log("[PANFB] try-walk share=" + sUrl + " drive=" + d + " cookie=len" + cookie.length());
        JSONObject c = panSharePlay(sUrl, d);
        if (c != null && !c.optString("url", "").isEmpty()) { chain = c; break; }
    }
}
```

注入逻辑(补 `list[0]` + `vod_play_from=优汐原` + `vod_play_url`)与 §4 相同,`vod_id` 用 `ids[0]`。

### 9.5 验证(worker 直连)

```bash
curl -s -m 120 -XPOST http://127.0.0.1:9090/api/spider/detailContent \
  -d '{"jarUrl":"https://raw.liucn.cc/box/fty.jar","sourceKey":"玩偶","api":"csp_WoGG","ext":"","ids":["109468"]}'
# → list[0].vod_play_from = 优汐原
# → list[0].vod_play_url  = 器子.2025.1080p国语中字.mp4$https://video-play-c-zb.drive.uc.cn/…
#   (2.7s,含 jar 首次加载)
```

worker 日志确认走了第二步,并用已有 uc cookie 命中预存副本:

```
[PANFB] try-walk share=https://drive.uc.cn/s/70021f396e664 drive=uc cookie=len513
[PANFB] chain=ownerFid=50a55f9ad5e64738aba3a4d216d7b8b6 url-len=513
```

playerContent(流URL)→ 命中 panSessions,回 `{url, header:{Video-Auth, __puus, Referer, UA}}`。

### 9.6 iOS 端到端

- 详情页出现集数「器子.2025.1080p…」(`currentEpisodes` 有 1 条,guard 不再挡);
- 点「立即播放」发出真实请求(网关日志):

```
playerContent: sourceKey=玩偶, flag=优汐原, id=https://video-play-c-zb.drive.uc.cn/…
```

不再「点击无响应」。

### 9.7 关键结论

1. **jar 对分类卡 id 的 detailContent 同样会被剧集门控丢弃** —— 不是只针对分享链接。
2. **jar walk 期间访问过的 sharepage pwd_id 是现成的「id → share」映射**,拦截器记录即可,
   无需理解 jar 内部如何解析卡 id。
3. 通用原则:兜底触发从「ids[0] 是分享 URL」放宽为「jar 本次 walk 碰过任何有登录态的
   uc/quark share」,不特判源。
4. 复用已有 uc 登录态 + 预存副本即可出流,无需再扫码。

## 10. 延伸修复:Quark-only 单电影(无 Quark cookie)→ 授权占位 + playerContent 出流 —— 2026-08-13

> §9 的兜底**跳过无 cookie 的 drive**。实测「器子」有 UC share + UC cookie 能出流,
> 但**其余单电影**(地缚煞星 `129872`、阿松与阿暖 `126408`)的 share 是 **Quark-only**
> (无 Quark cookie)→ 兜底第二步 `continue` 跳过 → 依旧「待补链」占位,没播放源。
> 本次:注入「网盘授权」占位集数(URL=分享页,免登录可达),iOS 登录 Quark 后
> playerContent 直接解析分享页出流。仍是通用改动,不特判源。

### 10.1 问题现象

用户:「只有器子这个视频有播放源,其他的还是没有」。实测 `129872`(地缚煞星)
worker detailContent 返回 `vod_play_from=待补链` / `vod_play_url=此线路失效`,
无真实 play_url。

### 10.2 根因(证据链)

jar walk 129872 访问过的 share(`installHttpLogging` logcat):

```
JarHTTP: >> https://drive-pc.quark.cn/…/sharepage/detail?…&pwd_id=6bcae7a3e7e0…   ← Quark share
JarHTTP: >> https://pan.baidu.com/…/share…                                            ← baidu(未接入)
```

- 该电影是 **Quark-only share**(无 UC share),本地只有 **UC cookie**,无 Quark cookie;
- §9 兜底第二步 `if (cookie == null || cookie.isEmpty()) continue;` → 跳过 Quark → chain=NULL
  → jar 原样返回「待补链」占位;
- Quark 分享**不存在免登录播放端点**(sharepage/download/play/video/file/session 全 404,
  网页确认:分享播放必须 save_as 到自己盘,需登录)——所以跳过的驱动永远出不了流。

### 10.3 修复(RemoteServer.java,三处)

**10.3.1 playerContent 增加分享 URL 解析**(登录后重试的关键,避免 iOS 死循环)

```java
if (method.equals("playerContent")) {
    String flag = req.optString("flag", "");
    String id = req.optString("id", "");
    String direct = panPlayerFallback(id);               // ① 真实流URL → panSessions
    if (direct != null) return injectPlayerContent(direct, id, sourceKey, flag);
    PanSession shareSess = panShareSession(id);          // ② 分享页URL + cookie → 出流
    if (shareSess != null) {
        return injectPlayerContent(panPlayerJson(shareSess), id, sourceKey, flag);
    }
    List<String> vipFlags = toStringList(req.optJSONArray("vipFlags"));
    String json = sp.playerContent(flag, id, vipFlags);
    return injectPlayerContent(json, id, sourceKey, flag);
}
```

> 关键:**授权占位集数的 URL 就是分享页链接**。登录前 → 无 cookie → 落 ③ 进 jar → 空响应
> → iOS 回退原文 → 弹授权。登录后重试同一个 URL → 命中 ② → 直接出流,不再弹(否则死循环)。

**10.3.2 `panShareSession` — 分享页 + 有 cookie → 直接出流**

```java
private PanSession panShareSession(String id) {
    if (id == null || id.isEmpty()) return null;
    if (!id.contains("pan.quark.cn/s/") && !id.contains("drive.uc.cn/s/")) return null;
    String drive = detectDrive(id);
    if (drive == null || "ali".equals(drive)) return null;
    String cookie = savedCookies.get(drive);
    if (cookie == null || cookie.isEmpty()) return null;
    return runPanShare(id, drive);   // token→下钻→save_as/自有盘→play,注册 PanSession
}
```

> `detectDrive("drive.uc.cn/…")` 会误匹配 **CDN 流**(`*.drive.uc.cn` 无 `/s/`)——所以
> 用显式 `/s/` guard 排除;CDN 流在 ① `panPlayerFallback` 已先处理。

**10.3.3 panDetailFallback 第二步不再跳过无 cookie drive,改注入授权占位**

第二步遍历 jarWalkShares 时,跳过 ali/空 pwd;有 cookie 的 drive 照旧 `runPanShare`
(`chain == null` 时 `continue`);**全部无 cookie 时返回 `injectAuthPlaceholder`**:

```java
private String injectAuthPlaceholder(JSONObject r, String vodId) {
    for (String ds : jarWalkShares) {
        String d = ds.substring(0, ds.indexOf('|'));
        if ("ali".equals(d)) continue;
        String pwd = ds.substring(ds.indexOf('|') + 1);
        if (pwd.isEmpty()) continue;
        String cookie = savedCookies.get(d);
        if (cookie != null && !cookie.isEmpty()) continue;   // 有 cookie 的上面已试过
        String sUrl = "uc".equals(d) ? "https://drive.uc.cn/s/" + pwd
                                     : "https://pan.quark.cn/s/" + pwd;
        String name = panShareVideoName(sUrl, d);            // 免登录 walk 拿真实文件名
        if (name == null || name.isEmpty()) name = "网盘未登录 · 点击授权";
        first.put("vod_play_from", "网盘授权");
        first.put("vod_play_url", name + "$" + sUrl);
        r.put("vod_play_from", "网盘授权");
        r.put("vod_play_url", name + "$" + sUrl);
        SpiderDebug.log("[PANFB] auth-placeholder share=" + sUrl + " drive=" + d + " name=" + name);
        return r.toString();
    }
    return null;
}
```

`PanSession` 加 `String name;`(详情注入的集数名)。`panShareVideoName` = 免登录
`panToken → panFindVideo` 拿 `file_name`(失败返回「网盘未登录 · 点击授权」)。
`runPanShare` = 原 `panSharePlay` 的封装 + 注册 PanSession + 存 `name`/`updatedAt`。

### 10.4 验证(全部实证)

**worker 直连** `ids=["129872"]` → 占位完整:

```bash
# list[0].vod_play_from = 网盘授权
# list[0].vod_play_url  = The Boy from Below .2026.1080p.中英字幕.mp4$https://pan.quark.cn/s/6bcae7a3e7e0
# worker 日志: [PANFB] auth-placeholder share=…/6bcae7a3e7e0 drive=quark
#             name=The Boy from Below .2026.1080p.中英字幕.mp4
```

**回归**:`ids=["109468"]`(器子,UC share + UC cookie)→ 仍走 §9 第二步 → 优汐原 + 真实流。

**playerContent 分享 URL**(模拟登录后重试):UC `drive.uc.cn/s/1372e0837d6b4` + UC cookie
→ 真实 m3u8 + `Cookie:Video-Auth…/Referer/User-Agent`;Quark 分享 URL 无 cookie → 空(jar),
预期 → iOS 弹授权。

**iOS 端到端**(模拟器,冷重启自动恢复地缚煞星详情):
- 详情加载 → `autoPresentAuthIfNeeded` 自动弹 **夸克网盘扫码授权** UIAlertController
  (标题「饭：请输入夸克cookie(会员高速 非会员限速)」/ 输入框 / 扫码授权 / 确定 / 取消);
- 网关日志链路:detailContent(占位)→ playerContent(quark 分享 URL)→ authData(quark QR);
- 取消后集数列表保留「The Boy from..」占位(即 `currentEpisodes` 非空,guard 不再挡)。

**UC 登录后完整出流**已在此前 §6/§9 端到端验证,与 Quark 走同一段 `panShareSession` 代码。

### 10.5 用户实际操作

1. 详情页点集数 → 自动弹「夸克网盘扫码授权」;
2. 点「扫码授权」用夸克 App 扫码,或直接粘贴夸克 Cookie 到输入框 → 确定;
3. worker 存 cookie(`savedCookies["quark"]`,持久化 SharedPreferences)→ 重试 playerContent
   → 命中 `panShareSession` → 出流播放。

### 10.6 关键结论

1. **Quark 分享没有免登录播放端点**,无 cookie 的 drive 永远出不了流 → 必须走授权 UI,
   而不是静默跳过(静默跳过=用户以为没播放源)。
2. **授权占位集数的 URL 就是分享页链接**,天然把「登录前占位」和「登录后重试出流」串起来,
   playerContent 分流(`/s/` guard 排除 CDN 流),iOS 无需改动,规避授权死循环。
3. 通用原则:对任何无 cookie 的 drive,注入占位而非放弃,把「要不要登录」的决定交给用户。

---

## 11. Quark cookie `+` 被空格破坏 → 扫码「成功」重试仍弹授权 —— 2026-08-13

**用户现象**:夸克网盘扫码显示登录成功,但重新点「立即播放」仍弹「请输入 cookie」授权弹窗。

**根因**(`+` 空格化 + 二次换票):
1. `__pus` 等 UC/Quark cookie 值是 **base64**,合法值**不含空格**。
2. 同一 `service_ticket` 换第二次票时,服务端返回**被重置/异常**的 `__pus`(实测值里
   空格化:`WiHMz TlKQL`);iOS 轮询会并发/重复发相同 token 的 `authPoll` → worker 对同一
   token **二次兑换** → 空格版 `__pus` **覆盖**了内存 + 持久化的有效登录态。
3. 用户重试 → 空格 cookie 发往 quark → `401 guest`/`500 inner error` → iOS 认为未授权
   → 反复弹窗。
4. 实测验证:空格 cookie curl → `500 inner error`;还原成 `+` → `200 OK`。

**修复**(worker `RemoteServer.java`,通用不特判源):
- **`authorizedTokens`(Set)幂等**:同 token 已成功换票 → `authPoll` 直接回 `ok` + 已存
  cookie,不再二次换票,从源头杜绝二次兑换破坏。
- **`normalizeCookie()` 防御**:对所有写入 `savedCookies` 的 cookie(换票返回、iOS 推送、
  磁盘恢复、httpSetCookie)做 `value 空格→+` 还原,幂等安全。应用点:
  - `handleAuthPoll` 成功交换点(换票后)
  - `injectPushedCookie`(iOS 推送)
  - `loadSavedCookies`(重启恢复)
  - `httpSetCookie`(account/info 换票返回值)
- **拦截器无条件安装**:`injectCookiesToJar` 原来在 `savedCookies.isEmpty()` 时提前返回
  → 清 cookie 后(用户重新扫码)拦截器不装 → `jarWalkShares` 空 → 授权占位注入不了,
  兜底链断裂。改为无条件 `installHttpLogging`(先装拦截器收集 share,再注入 cookie)。
- **死链文案不再挡兜底**:jar 对 Quark-only 电影返回「此线路失效，可前往 WoGG.link…」
  (无 `://`)作为 `vod_play_url`,原 `if (!pu.isEmpty()) return null` 把它当「有播放数据」
  → 占位注入被跳过。改为 `pu.contains("://")` 才算真有播放数据,死链文案继续走兜底链。

**验证**(清 cookie 后 worker 直打):
- `ids=["129872"]`(地缚煞星,Quark-only)→ `play_from=网盘授权`、
  `play_url=The Boy from Below…mp4$https://pan.quark.cn/s/6bcae7a3e7e0`(授权占位,登录后
  重试同 URL → `panShareSession` 出流)。
- 恢复 cookie(之前实测):`video-play-h-zb.drive.quark.cn/…` 真实流可播。

**用户测试步骤**(cookie 已清,worker 已重建安装):
1. 打开电影详情 → 应自动弹夸克扫码授权弹窗。
2. 扫码登录 → authPoll 成功(幂等保护,不会再被二次换票覆盖)。
3. 重新点「立即播放」→ 应直接出流播放,不再弹授权。

---

## 12. 「云盘配置」5 张功能卡逐卡复刻(iOS + worker 新端点)—— 2026-08-13

**用户现象**:WoGG「云盘配置」tab 5 张卡(清除阿里Token/清除夸克Cookie/清除UC盘Cookie/
自定网盘排序/推送网盘授权)安卓端行为各不相同(清卡直接 toast「清除成功」、排序弹列表、
推送弹二维码),iOS 上一版统一 toast「已执行「卡名」」不符。

**根因**:被点卡片 `video.id` 即 jar 内 C0011.m255 分派串(`Token`/`Quark`/`UC`/`panSort`/
`pushCk`);jar 在 detailContent 时已执行副作用,但 worker 的 `savedCookies`+`auth_cookies.xml`
不清会复活;排序数据在 jar `Pan` 字符串表(`decrypt(f41short,{830,8,418})`=`优汐｜夸父｜阿狸`)。

**worker 改动**(`RemoteServer.java`,新增两个 `/proxy` 的 `do=` 路由,均走网关直接转发):
- `do=clearCookie&drive=ali|quark|uc`:清 `savedCookies` + prefs `.remove().apply()`,返回
  `{"status":"ok","msg":"清除成功"}`。
- `do=panSortData&jarUrl=…`:`jarLoader.loadUrl` → 反射 `Pan.stringTable` → `decrypt({830,8,418})`
  → 返回 `base`/`drives`/`orders`(优汐不末尾 4 排列)。
- `do=input&_jar=<md5>`:既有 pushCk 输入页(`_jar` 路由靠网关 `appendJarParam`,任务 #54)。

**iOS 改动**(`DetailViewController.swift` + `SpiderAuthOverlayView.swift` + `Models.swift`):
`handleCloudDriveConfigCard()` 按 `video.id` 分派 5 卡(见 FIX_LOG);`qrImage(from:)` 改 static
(修复 `static member 'qrImage' cannot be used on instance` 构建错误);`HawkConfig.PAN_SORT_ORDER`。

**验证**:worker `assembleDebug` + 装机(emulator-5554);clearCookie 三 drive 经网关均返回
「清除成功」且 `auth_cookies.xml` 实证变 `<map />`;panSortData 返回 base/4 orders;input 页
零 `fec0`/`:9978`/`android-worker` 泄漏;iOS 构建 BUILD SUCCEEDED + 装机;md5 实证 iOS 与 worker
`_jar` 逐字节一致(`531d8185fcf3609ccf31bda56e059efc`)。

详见根目录 `/Users/yung/Documents/Coding/iOS/TVBox-iOS/FIX_LOG.md` 2026-08-13「WoGG「云盘配置」
5 张功能卡逐卡复刻安卓行为」。iOS 端判别/分派细节见 memory `wogg-function-cards-generic-handling`。

---

## 13. 功能卡通用化:do=cardUi 契约(换源零改动)—— 2026-08-13

**动机**:iOS 逐卡 switch 换源换卡必须改 iOS;「每张卡点一下执行什么」本质源相关,收敛为
**worker 配数据映射、iOS 纯渲染**。

**契约**:`GET /proxy?do=cardUi&jarUrl=<url>&cardId=<卡id>&name=<卡名>` → `{type,drive,msg,title,items,caption,path}`:
- `clear` — `{type:"clear", drive:"ali"|"quark"|"uc", msg:"清除成功"}` → iOS 再清 `do=clearCookie&drive=X` + 弹 msg
- `sort`  — `{type:"sort", title:"网盘排序", items:[4 串]}` → iOS 弹选择列表,顺序与安卓弹窗一致
- `qr`    — `{type:"qr", caption:"使用微信扫码推送 Cookie 或 Token", path:"/proxy?do=input&_jar=<md5>"}` → iOS 拼 `proxyUrl+path` 弹二维码
- `unknown` — 未识别卡 → iOS 通用「已执行」toast(副作用照常执行,仅 UI 降级)

**worker 实现**(`RemoteServer.java`),解析链 = 精确 → 启发式 → unknown:
- `exactCardUi(cardId)` 精确表:Token/token/ali/alipan→ali、Quark/quark→quark、UC/uc/udrive/ucdrive→uc、
  panSort/sort/pan_sort→sort、pushCk/push/pushck→qr。
- `heuristicCardUi(cardId, name)` 启发式(卡 id + 卡名全为 jar 自身返回的可见数据,换 jar 零配置):
  排序→sort;推送/授权/扫码→qr;清除/clear+盘关键词(阿里/token/ali、夸克/quark、uc盘/uc)→clear:对应盘。
- `sortOrders(ClassLoader)`:**由该 jar 自身 Pan 表 base 生成** 4 排列(`Pan.stringTable()` + `decrypt(830,8,418)`
  =base;drives[0] 不位于末尾,中位顺序 parts[2]→parts[1] 与 WoGG 实测弹窗一致)。取不到返回空 → 降级
  unknown,不把别 jar 的排序硬塞给新 jar。**实证陷阱:`merge.kR$N.f61short` 字段名是混淆后的,
  jadx 改名 ≠ 运行时真名,`getDeclaredField("f61short")` 拿不到**——排序顺序只能走 base 生成。
- `do=panSortData` 旧端点改调 `sortOrders`;`pushCk` 的 `_jar=MD5.encode(jarUrl)`(与 iOS md5Hex 一致)。

**iOS 实现**(`DetailViewController.swift`):`handleCloudDriveConfigCard()` GET cardUi(带 `name=video.name` 卡名)→
`renderFunctionCard` 按 type 纯渲染(clear/sort/qr/unknown),删旧 `presentPanSortDialog`/`presentPushCKQR`,
`panSortFallbackOrders` 同步 jar 真实顺序。

**换 jar**:通常零配置(启发式按卡名判定);不认识的卡加一行 `exactCardUi` 或接受 unknown 兜底;iOS 零改动。

**不做的路线**:不 shadow jar 自带混淆 `Init`/`AlertDialog`(worker 真实 Android 下 `Init.show`
真弹 Toast,shadow 整个 Init 风险高);契约式转发是该架构下的通用解。

**验证**:worker `assembleDebug` 装机;worker 直打 + 经网关 8090 5 卡/unknown 全通过,panSort
items 顺序已对,`/proxy?do=input&_jar=531d…` 输入页可达;iOS `build-app.sh` BUILD SUCCEEDED 装机。

