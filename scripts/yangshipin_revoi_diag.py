#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
央视频 revoi 诊断脚本

目标:判定视频加扰的解扰密钥到底在哪一步 ——
  是服务端(revoi 非空才给明文流),还是客户端(WASM/JS 解扰)。

做法:只抓 CCTV1 一个频道,把整条链路的关键响应体全部 dump:
  ① /v1/player/auth            ->  token / ts
  ② /v1/player/get_live_info   ->  playurl / chanll / formats
  ③ chanll.code(Base64 JS)     ->  解码出 JS,再 Runtime.evaluate 拿到 revoi
  ④ 最终 .m3u8 URL 里的 revoi= 参数,与 ③ 的 revoi 对比

输出:
  /tmp/ysp_capture.json   所有响应体
  /tmp/ysp_chanll_code.js 解码后的 chanll.code
  /tmp/ysp_revoi.txt      eval 得到的 revoi
  /tmp/ysp_m3u8_url.txt   抓到的 m3u8 URL
"""

import argparse
import base64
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


class CDP:
    def __init__(self, ws_url):
        self.ws = websocket.create_connection(ws_url, timeout=30)
        self._id = 0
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
            self._dispatch(msg)

    def _dispatch(self, msg):
        self.events.append(msg)
        m = msg.get("method")
        if m == "Network.responseReceived":
            self.on_response_received(msg["params"])
        elif m == "Network.loadingFinished":
            self.on_loading_finished(msg["params"])

    def on_response_received(self, params):
        pass

    def on_loading_finished(self, params):
        pass

    def close(self):
        try:
            self.ws.close()
        except Exception:
            pass


class DiagGrabber(CDP):
    """抓 get_live_info / auth 响应体 + m3u8 URL。"""

    def __init__(self, ws_url):
        super().__init__(ws_url)
        self.m3u8_urls = {}          # pid -> m3u8 url
        self.req_url = {}            # requestId -> url(从 responseReceived 记录)
        self.captured = {}           # url 分类 -> [body, ...]
        self._pending_reqids = set()

    def on_response_received(self, params):
        rid = params.get("requestId")
        url = params.get("response", {}).get("url", "")
        self.req_url[rid] = url
        if ".m3u8" in url:
            m = re.search(r"[?&]pid=(\d+)", url)
            pid = m.group(1) if m else url
            self.m3u8_urls[pid] = url
        if any(k in url for k in ("get_live_info", "/player/auth", "get_video_info")):
            self._pending_reqids.add(rid)

    def on_loading_finished(self, params):
        rid = params.get("requestId")
        if rid in self._pending_reqids:
            self._pending_reqids.discard(rid)
            url = self.req_url.get(rid, "?")
            try:
                body = self.send("Network.getResponseBody", {"requestId": rid})
                self.captured[url] = body.get("body", "")
            except Exception as e:
                self.captured[url] = f"<getResponseBody 失败: {e}>"

    def drain(self, seconds):
        """纯等事件,不主动发命令。"""
        end = time.time() + seconds
        while time.time() < end:
            try:
                self.ws.settimeout(0.3)
                self._dispatch(json.loads(self.ws.recv()))
            except Exception:
                pass


def launch_chrome(port):
    profile = tempfile.mkdtemp(prefix="ysp_diag_")
    args = [
        CHROME_DEFAULT, "--headless=new", "--disable-gpu", "--no-first-run",
        "--no-default-browser-check", "--mute-audio",
        "--autoplay-policy=no-user-gesture-required",
        "--remote-allow-origins=*",
        f"--user-data-dir={profile}",
        f"--remote-debugging-port={port}", "about:blank",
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


def js_eval(grabber, expr):
    r = grabber.send("Runtime.evaluate", {"expression": expr, "returnByValue": True})
    v = r.get("result", {}).get("value")
    if "exceptionDetails" in r:
        return {"__exception__": json.dumps(r["exceptionDetails"])}
    return v


def main():
    global CHROME_DEFAULT
    ap = argparse.ArgumentParser()
    ap.add_argument("--chrome", default=CHROME_DEFAULT)
    ap.add_argument("--channel", default="CCTV1")
    args = ap.parse_args()
    CHROME_DEFAULT = args.chrome

    port = 9600 + random.randint(0, 300)
    proc, profile = launch_chrome(port)
    g = None
    try:
        wait_debug(port)
        g = DiagGrabber(new_tab(port))
        g.send("Network.enable")
        g.send("Page.enable")
        g.send("Runtime.enable")

        print("[1/5] 打开直播页 ...", file=sys.stderr)
        g.send("Page.navigate", {"url": HOME_URL})
        g.drain(9)

        print("[2/5] 点击『电视』tab ...", file=sys.stderr)
        js_eval(g, "(()=>{const e=[...document.querySelectorAll('*')].find("
                    "e=>e.children.length===0&&/^\\s*电视\\s*$/.test(e.textContent));"
                    "if(e){e.click();return true;}return false;})()")
        g.drain(5)

        print("[3/5] 点频道(默认起播 CCTV1) ...", file=sys.stderr)
        kw = args.channel
        js_eval(g, f"(()=>{{const kw={json.dumps(kw)};"
                    "const el=[...document.querySelectorAll('.tv-main-con-r-list-left-imga span')]"
                    ".find(s=>s.textContent.trim()===kw||s.textContent.trim().includes(kw));"
                    "if(el){el.click();return true;}return false;})()")
        g.drain(8)

        print("[4/5] 汇总抓取结果 ...", file=sys.stderr)
        # 保存原始响应体
        with open("/tmp/ysp_capture.json", "w", encoding="utf-8") as f:
            json.dump(g.captured, f, ensure_ascii=False, indent=2)

        # 找 get_live_info 响应
        live_body = None
        for url, body in g.captured.items():
            if "get_live_info" in url:
                live_body = body
        auth_body = None
        for url, body in g.captured.items():
            if "/player/auth" in url:
                auth_body = body

        print("\n===== 抓到的 m3u8 URL =====", file=sys.stderr)
        for pid, u in g.m3u8_urls.items():
            print(f"  pid={pid}\n    {u}", file=sys.stderr)
            with open("/tmp/ysp_m3u8_url.txt", "w", encoding="utf-8") as f:
                f.write(u + "\n")

        print("\n===== auth 响应 =====", file=sys.stderr)
        print(auth_body or "<未抓到>", file=sys.stderr)

        # 解析 get_live_info
        if live_body:
            print("\n===== get_live_info 响应 =====", file=sys.stderr)
            try:
                info = json.loads(live_body)
                data = info.get("data", {}).get("data", info.get("data", {}))
                # 打印关键字段
                keys = ["playurl", "chanll", "extended_param", "formats", "stream"]
                slim = {k: data.get(k) for k in keys if k in data}
                print(json.dumps(slim, ensure_ascii=False, indent=2)[:4000], file=sys.stderr)

                chanll = data.get("chanll")
                if chanll:
                    try:
                        chanll_obj = json.loads(chanll) if isinstance(chanll, str) else chanll
                        code_b64 = chanll_obj.get("code")
                        print(f"\nchanll.code(Base64, 前 200 字符): {str(code_b64)[:200]}", file=sys.stderr)
                        if code_b64:
                            code_js = base64.b64decode(code_b64).decode("utf-8", "replace")
                            with open("/tmp/ysp_chanll_code.js", "w", encoding="utf-8") as f:
                                f.write(code_js)
                            print(f"\nchanll.code 解码后 JS(前 2000 字符):\n{code_js[:2000]}", file=sys.stderr)
                            # 在浏览器上下文里 eval 它
                            revoi = js_eval(g, code_js)
                            print(f"\neval(chanll.code) -> revoi = {revoi!r}", file=sys.stderr)
                            with open("/tmp/ysp_revoi.txt", "w", encoding="utf-8") as f:
                                f.write(str(revoi))
                    except Exception as e:
                        print(f"\n解析 chanll 失败: {e}", file=sys.stderr)
            except Exception as e:
                print(f"\n解析 get_live_info JSON 失败: {e}", file=sys.stderr)
                print(live_body[:2000], file=sys.stderr)
        else:
            print("\n<未抓到 get_live_info 响应体>", file=sys.stderr)

        print("\n[5/5] 完成,产物见 /tmp/ysp_*.json|.js|.txt", file=sys.stderr)
    finally:
        if g:
            g.close()
        try:
            proc.terminate()
        except Exception:
            pass


if __name__ == "__main__":
    main()
