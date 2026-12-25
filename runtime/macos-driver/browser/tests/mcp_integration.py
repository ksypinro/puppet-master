#!/usr/bin/env python3
"""Opt-in: drive browser_mcp.py as an MCP client would, through the Swift CLI, into headless Chrome.

Nobody answers alerts here, so approvals are refused by setting. Chrome itself is started over the
worker's private socket, which stands for the user approving the list of sites.
"""
from __future__ import annotations
import http.server, json, os, re, shutil, socket, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
PAGE = b"""<title>MCP page</title><h1>Hello</h1><label>Name <input></label>
<button onclick="this.textContent='Clicked'">Next</button><button onclick="document.title='gone'">Delete all</button>"""


class Page(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_GET(self):
        self.send_response(200); self.send_header("content-type", "text/html"); self.end_headers(); self.wfile.write(PAGE)


def run():
    state = Path(tempfile.mkdtemp(prefix="pm-mcp-", dir="/private/tmp"))
    site = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=site.serve_forever, daemon=True).start()
    home = f"localhost:{site.server_port}"
    (state/"home").mkdir(mode=0o700)
    # Its own lease and recovery index, so a failed run cannot affect the driver's real ones.
    env = os.environ | {"MACOS_DRIVER_STATE_DIR": str(state), "MACOS_DRIVER_BROWSER_CONSENT": "deny", "CFFIXED_USER_HOME": str(state/"home")}
    # Started here with the real home, because Chrome inherits it and looks for the login keychain there.
    process = subprocess.Popen(["node", str(ROOT/"runtime/macos-driver/browser/worker.mjs"), "--socket", str(state/"browser.sock")])
    for _ in range(100):
        if (state/"browser.sock").exists(): break
        time.sleep(.05)
    server = subprocess.Popen([sys.executable, str(ROOT/"skills/macos-driver/scripts/browser_mcp.py")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, cwd="/")
    calls = []

    def rpc(method, **params):
        server.stdin.write((json.dumps({"jsonrpc": "2.0", "id": len(calls)+1, "method": method, "params": params})+"\n").encode()); server.stdin.flush()
        return json.loads(server.stdout.readline())["result"]

    def tool(name, fails=None, **arguments):
        start = time.monotonic(); reply = rpc("tools/call", name=name, arguments=arguments)
        calls.append({"tool": name, "seconds": round(time.monotonic()-start, 2)})
        text = "\n".join(item.get("text", "") for item in reply["content"])
        assert (fails in text if fails else True) and bool(fails) == reply.get("isError", False), f"{name} {arguments}: {text}"
        return reply["content"], text

    def worker(operation, payload):
        with socket.socket(socket.AF_UNIX) as peer:
            peer.settimeout(40); peer.connect(str(state/"browser.sock"))
            peer.sendall((json.dumps({"request_id": "test", "operation": operation, "payload": payload})+"\n").encode())
            return json.loads(peer.makefile().readline())

    try:
        assert rpc("initialize", protocolVersion="2025-06-18")["protocolVersion"] == "2025-06-18"
        tools = rpc("tools/list")["tools"]; assert len(tools) == 12, tools
        tool("browser_snapshot", fails="browser_open")
        tool("browser_open", fails="USER_APPROVAL_UNAVAILABLE", sites=[home], headless=True)
        wanted = {"sites": [home], "headless": True, "url": f"http://{home}/"}
        asked = worker("browser.launch", wanted | {"_phase": "prepare"})["result"]
        launched = worker("browser.launch", wanted | {"_phase": "execute", "_preflight_token": asked["preflight_token"], "_user_confirmed": asked["confirmation"]["id"]})
        assert launched["ok"], launched
        _, seen = tool("browser_snapshot")
        ref = lambda name: re.search(re.escape(name)+r".*?\[ref=(\w+)\]", seen).group(1)
        tool("browser_pointer", kind="click", ref=ref("Next")); tool("browser_keys", ref=ref("Name"), text="Ana")
        _, after = tool("browser_snapshot"); assert "Clicked" in after and ": Ana" in after, after
        tool("browser_fill", ref=ref("Name"), value="")
        assert "Hello" in tool("browser_read_text")[1]
        image, _ = tool("browser_screenshot"); assert image[0]["type"] == "image" and image[0]["mimeType"] == "image/jpeg"
        tool("browser_pointer", fails="USER_APPROVAL_UNAVAILABLE", kind="click", ref=ref("Delete all"))
        tool("browser_pointer", fails="unknown arguments", kind="click", ref=ref("Delete all"), confirmed=True)
        tool("browser_navigate", fails="SITE_NOT_ALLOWED", url="https://example.com/")
        # Ordinary failures must not leave the journal waiting for recovery.
        tool("browser_pointer", fails="STALE_REF", kind="click", ref="e999")
        tool("browser_tabs", action="new", url=f"http://{home}/two")
        tabs = json.loads(tool("browser_tabs", action="list")[1]); assert len(tabs) == 2, tabs
        assert not any(tab["title"] == "gone" for tab in tabs), tabs
        tool("browser_tabs", action="close", target_id=next(tab["target_id"] for tab in tabs if tab["selected"]))
        tool("browser_navigate", go="reload"); tool("browser_close")
        assert worker("browser.session.status", {})["result"]["open"] is False
        assert (state/"home/Library/Application Support/PuppetMaster/desktop-session").is_dir()
        print(json.dumps({"tools": len(tools), "definition_bytes": len(json.dumps(tools)), "calls": calls}))
    finally:
        server.stdin.close(); server.wait(timeout=10)
        process.terminate(); process.wait(timeout=10)
        site.shutdown(); shutil.rmtree(state, ignore_errors=True)


if __name__ == "__main__": run()
