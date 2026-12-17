// 央视频(yangshipin.cn)直播 m3u8 抓取脚本
//
// 原理:用本机无头 Chrome 打开 https://www.yangshipin.cn/#/tv/home ,
// 点击"电视" tab,让官方页面自己走完 auth -> get_live_info -> 拿到
// 带签名(ysign/ytime)的明文 HLS 地址,再从 CDP 网络日志里把它截下来。
//
// 依赖:本机已装 Google Chrome;Node >= 18;npm install ws(见下方说明)。
//
// 用法:
//   cd scripts
//   npm install ws            # 首次运行前
//   node yangshipin_live.mjs [频道关键词]   # 默认 CCTV1
//     例: node yangshipin_live.mjs "CCTV5"
//
// 输出:m3u8 地址(最后一行,stdout)。该地址带防盗链签名,约几分钟后过期,
// 每次播放前重新运行本脚本获取新地址即可。
//
// 说明:脚本只是"复现一个普通浏览器发起的官方请求",不逆向、不破解任何签名。

import WebSocket from "ws";
import { spawn } from "node:child_process";
import { mkdirSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const CHROME = process.env.CHROME_PATH ||
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const KEYWORD = process.argv[2] || "CCTV1";

const PORT = 9300 + Math.floor(Math.random() * 500);
const USERDIR = path.join(os.tmpdir(), `ysp_live_${PORT}`);

mkdirSync(USERDIR, { recursive: true });

const chrome = spawn(CHROME, [
  "--headless=new", "--disable-gpu", "--no-first-run",
  "--no-default-browser-check", "--mute-audio",
  "--autoplay-policy=no-user-gesture-required",
  `--user-data-dir=${USERDIR}`,
  `--remote-debugging-port=${PORT}`,
  "about:blank",
], { stdio: "ignore" });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitDebug() {
  for (let i = 0; i < 40; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${PORT}/json/version`);
      if (r.ok) return;
    } catch {}
    await sleep(500);
  }
  throw new Error("Chrome 调试端口未就绪");
}

await waitDebug();

const target = await (
  await fetch(
    `http://127.0.0.1:${PORT}/json/new?${encodeURIComponent("about:blank")}`,
    { method: "PUT" },
  )
).json();

const ws = new WebSocket(target.webSocketDebuggerUrl);
let mid = 0;
const pending = new Map();
const m3u8s = [];

function send(method, params = {}) {
  const id = ++mid;
  ws.send(JSON.stringify({ id, method, params }));
  return new Promise((res) => pending.set(id, res));
}

ws.on("message", (buf) => {
  const m = JSON.parse(buf.toString());
  if (m.id && pending.has(m.id)) {
    pending.get(m.id)(m.result);
    pending.delete(m.id);
    return;
  }
  if (m.method === "Network.responseReceived") {
    const u = m.params?.response?.url || "";
    if (/\.m3u8/.test(u)) m3u8s.push(u);
  }
});

ws.on("open", async () => {
  await send("Network.enable");
  await send("Page.enable");
  await send("Runtime.enable");

  await send("Page.navigate", { url: "https://www.yangshipin.cn/#/tv/home" });
  await sleep(9000);

  // 点"电视"tab
  await send("Runtime.evaluate", {
    expression: `(()=>{const e=[...document.querySelectorAll('*')].find(e=>e.children.length===0&&/^\\s*电视\\s*$/.test(e.textContent));if(e){e.click();return true;}return false;})()`,
  });
  await sleep(4000);

  // 按关键词点频道(默认点第一个 = CCTV1)
  await send("Runtime.evaluate", {
    expression: `(()=>{const kw=${JSON.stringify(KEYWORD)};const el=[...document.querySelectorAll('div,li,span')].find(e=>e.children.length===0&&e.textContent.trim()===kw);if(el){el.click();return true;}const first=[...document.querySelectorAll('.tv-main-con-r-list-left')][0];if(first){first.click();return true;}return false;})()`,
  });
  await sleep(6000);

  const uniq = [...new Set(m3u8s)];
  for (const u of uniq) console.log(u);
  if (!uniq.length) {
    console.error("未捕获到 m3u8(频道可能未自动起播,或未找到频道项)");
    process.exitCode = 1;
  }
  ws.close();
  process.exit(0);
});

ws.on("error", (e) => { console.error("WS 错误:", e.message); process.exit(1); });
setTimeout(() => { console.error("超时"); process.exit(2); }, 35000);
