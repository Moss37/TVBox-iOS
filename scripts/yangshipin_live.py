#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
央视频(yangshipin.cn)直播源 -> M3U 文件生成脚本

原理:启动本机无头 Chrome,打开 https://www.yangshipin.cn/#/tv/home ,
点击"电视" tab,逐个频道点击,让官方页面自己走完
auth -> get_live_info -> 拿到带签名(ysign/ytime)的明文 HLS 地址,
再从 Chrome DevTools 网络日志里把每个频道的 .m3u8 地址截下来,拼成 M3U。

依赖:
  - Google Chrome(默认路径 /Applications/Google Chrome.app/...)
  - Python 3.8+
  - pip install websocket-client

用法:
  python3 yangshipin_live.py                 # 输出 ./yangshipin_live.m3u8
  python3 yangshipin_live.py -o /tmp/cctv.m3u8
  python3 yangshipin_live.py --limit 5       # 只抓前 5 个频道(调试用)

说明:
  - 生成的是"当前时刻"有效、约几分钟后过期的短时地址;过期后重新运行即可。
  - 免费基本频道(CCTV1~17、CGTN 等)可抓;风云/VIP 频道会失败并被跳过。
  - 本脚本只是复现一个普通浏览器发起的官方请求,不逆向、不破解任何签名。
"""

import argparse
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
import urllib.parse

try:
    import websocket  # websocket-client
except ImportError:
    sys.exit("缺少依赖:请先运行  pip install websocket-client")

CHROME_DEFAULT = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HOME_URL = "https://www.yangshipin.cn/#/tv/home"


# ---------------------------------------------------------------- CDP 小工具
class CDP:
    """最小化的 Chrome DevTools Protocol 客户端(只用到 Page/Runtime/Network)。"""

    def __init__(self, ws_url):
        self.ws = websocket.create_connection(ws_url, timeout=30)
        self._id = 0
        self._pending = {}
        self.events = []

    def send(self, method, params=None):
        self._id += 1
        mid = self._id
        self.ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
        while True:
            msg = json.loads(self.ws.recv())
            if msg.get("id") == mid:
                if "error" in msg:
                    raise RuntimeError(f"{method}: {msg['error']}")
                return msg.get("result", {})
            # 非本命令的事件先存起来,交给 on_event 处理
            self._dispatch(msg)

    def _dispatch(self, msg):
        self.events.append(msg)
        m = msg.get("method")
        if m == "Network.responseReceived":
            self.on_response(msg["params"]["response"].get("url", ""))
        elif m == "Network.requestWillBeSent":
            self.on_request(msg["params"]["request"])

    # 子类覆盖以下两个回调即可
    def on_response(self, url):
        pass

    def on_request(self, request):
        pass

    def close(self):
        try:
            self.ws.close()
        except Exception:
            pass


class LiveGrabber(CDP):
    def __init__(self, ws_url):
        super().__init__(ws_url)
        self.m3u8_seen = {}   # 频段名 -> 最新 m3u8 url(按 pid 去重)

    # 用 send() 时若同时有事件进来,send 内部的 recv 循环会顺手 dispatch
    def send_and_drain(self, method, params=None, wait=0.0):
        r = self.send(method, params)
        if wait:
            end = time.time() + wait
            while time.time() < end:
                # 短轮询读事件:recv 有 timeout,读不到就 break
                try:
                    self.ws.settimeout(0.3)
                    msg = json.loads(self.ws.recv())
                    self._dispatch(msg)
                except Exception:
                    pass
        return r

    def on_response(self, url):
        if ".m3u8" in url:
            # 从 query 里解析 pid
            m = re.search(r"[?&]pid=(\d+)", url)
            pid = m.group(1) if m else url
            self.m3u8_seen[pid] = url

    def on_request(self, request):
        pass


def launch_chrome(port):
    profile = tempfile.mkdtemp(prefix="ysp_live_")
    args = [
        CHROME_DEFAULT,
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        "--mute-audio",
        "--autoplay-policy=no-user-gesture-required",
        "--remote-allow-origins=*",
        f"--user-data-dir={profile}",
        f"--remote-debugging-port={port}",
        "about:blank",
    ]
    proc = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return proc, profile


def wait_debug(port, timeout=30):
    end = time.time() + timeout
    while time.time() < end:
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=2) as r:
                if r.status == 200:
                    return
        except Exception:
            time.sleep(0.5)
    raise RuntimeError("Chrome 调试端口未就绪")


def new_tab(port):
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/json/new?{urllib.parse.quote('about:blank')}",
        method="PUT",
    )
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read().decode())["webSocketDebuggerUrl"]


def js_eval_text(grabber, expr):
    r = grabber.send("Runtime.evaluate", {"expression": expr, "returnByValue": True})
    v = r.get("result", {}).get("value")
    return v


def main():
    global CHROME_DEFAULT
    ap = argparse.ArgumentParser(description="生成央视频直播 M3U 文件")
    ap.add_argument("-o", "--output", default="yangshipin_live.m3u8")
    ap.add_argument("--limit", type=int, default=0, help="只抓前 N 个频道(0=全部)")
    ap.add_argument("--chrome", default=CHROME_DEFAULT)
    ap.add_argument("--group", default="央视")
    args = ap.parse_args()

    CHROME_DEFAULT = args.chrome

    port = 9300 + random.randint(0, 500)
    proc, profile = launch_chrome(port)
    grabber = None
    try:
        wait_debug(port)
        ws_url = new_tab(port)
        grabber = LiveGrabber(ws_url)
        grabber.send("Network.enable")
        grabber.send("Page.enable")
        grabber.send("Runtime.enable")

        print("[1/4] 打开央视频直播页 ...", file=sys.stderr)
        grabber.send("Page.navigate", {"url": HOME_URL})
        time.sleep(9)

        print("[2/4] 点击『电视』tab ...", file=sys.stderr)
        js_eval_text(
            grabber,
            "(()=>{const e=[...document.querySelectorAll('*')].find("
            "e=>e.children.length===0&&/^\\s*电视\\s*$/.test(e.textContent));"
            "if(e){e.click();return true;}return false;})()",
        )
        time.sleep(5)

        print("[3/4] 读取频道列表 ...", file=sys.stderr)
        channels = js_eval_text(
            grabber,
            "JSON.stringify([...document.querySelectorAll('.tv-main-con-r-list-left-imga span')]"
            ".map(s=>s.textContent.trim()).filter(t=>t&&t.length<20))",
        )
        channels = [c for c in json.loads(channels or "[]") if c]
        # 去重、保持顺序
        seen, ordered = set(), []
        for c in channels:
            if c not in seen:
                seen.add(c)
                ordered.append(c)
        channels = ordered
        print(f"     找到 {len(channels)} 个频道: {', '.join(channels)}", file=sys.stderr)
        if args.limit:
            channels = channels[: args.limit]

        print("[4/4] 逐个频道抓取 m3u8 ...", file=sys.stderr)

        def wait_new_m3u8(before, timeout=6.0):
            """轮询等待出现一个新的 m3u8(返回新 url 或 None)。"""
            end = time.time() + timeout
            while time.time() < end:
                grabber.ws.settimeout(0.3)
                try:
                    msg = json.loads(grabber.ws.recv())
                    grabber._dispatch(msg)
                except Exception:
                    pass
                new = [u for u in grabber.m3u8_seen.values() if u not in before]
                if new:
                    return new[-1]
            return None

        results = []  # (name, url)
        known = set(grabber.m3u8_seen.values())

        # 页面进入电视 tab 后默认起播第一个频道(CCTV1),先收下它的 m3u8
        first_url = wait_new_m3u8(known, timeout=5.0)
        if first_url and channels:
            results.append((channels[0], first_url))
            known.add(first_url)
            print(f"     [默认] {channels[0]:>10} -> OK", file=sys.stderr)
        else:
            # 兜底:默认频道可能没自动起播。切到别的频道再切回来,强制它请求一次
            if len(channels) > 1:
                js_eval_text(grabber,
                    f"(()=>{{const kw={json.dumps(channels[1])};"
                    "const el=[...document.querySelectorAll('.tv-main-con-r-list-left-imga span')]"
                    ".find(s=>s.textContent.trim().includes(kw));"
                    "if(el){el.click();return true;}return false;})()")
                time.sleep(1.5)
                before = set(grabber.m3u8_seen.values())
                js_eval_text(grabber,
                    f"(()=>{{const kw={json.dumps(channels[0])};"
                    "const el=[...document.querySelectorAll('.tv-main-con-r-list-left-imga span')]"
                    ".find(s=>s.textContent.trim().includes(kw));"
                    "if(el){el.click();return true;}return false;})()")
                fb_url = wait_new_m3u8(before, timeout=6.0)
                if fb_url and channels:
                    results.append((channels[0], fb_url))
                    known.add(fb_url)
                    print(f"     [兜底] {channels[0]:>10} -> OK", file=sys.stderr)

        # 其余频道逐个点击
        for i, name in enumerate(channels[1:], 2):
            before = set(grabber.m3u8_seen.values())
            js_eval_text(
                grabber,
                f"(()=>{{const kw={json.dumps(name)};"
                "const el=[...document.querySelectorAll('.tv-main-con-r-list-left-imga span')]"
                ".find(s=>s.textContent.trim()===kw||s.textContent.trim().includes(kw));"
                "if(el){el.click();return true;}return false;})()",
            )
            new_url = wait_new_m3u8(before, timeout=6.0)
            if new_url:
                results.append((name, new_url))
                known.add(new_url)
                print(f"     [{i:>2}/{len(channels)}] {name:>10} -> OK", file=sys.stderr)
            else:
                print(f"     [{i:>2}/{len(channels)}] {name:>10} -> 跳过(无播放地址,可能 VIP/需登录)", file=sys.stderr)

        if not results:
            print("\n未抓取到任何频道。", file=sys.stderr)
            sys.exit(1)

        # 写 M3U
        out = args.output
        with open(out, "w", encoding="utf-8") as f:
            f.write("#EXTM3U\n")
            for name, url in results:
                safe = name.replace(" ", "")
                f.write(f'#EXTINF:-1 tvg-id="{safe}" group-title="{args.group}",{name}\n')
                f.write(url + "\n")
        print(f"\n完成:写入 {len(results)} 个频道到 {os.path.abspath(out)}", file=sys.stderr)
        print(os.path.abspath(out))
    finally:
        if grabber:
            grabber.close()
        try:
            proc.terminate()
        except Exception:
            pass


if __name__ == "__main__":
    main()
