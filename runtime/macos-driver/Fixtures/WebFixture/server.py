#!/usr/bin/env python3
"""Local composer fixture. The receipt file is an independent, private oracle channel."""

from __future__ import annotations

import argparse
import json
import os
import stat
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

PAGE = b"""<!doctype html><meta charset=utf-8><title>Driver Web Fixture</title>
<h1>Composer fixture</h1>
<label>Secure fixture<input type=password value="private fixture password"></label>
<button id=replace>Replace draft node</button><button id=reload-frame>Reload frames</button><button id=cover>Cover frames</button><button id=uncover>Uncover frames</button><canvas width=80 height=20></canvas>
<label for=destination>Destination</label><select id=destination data-destination-context><option value=alpha>Conversation Alpha</option><option value=beta>Conversation Beta</option></select>
<label for=draft>Draft</label><div id=draft role=textbox aria-label="Message draft" contenteditable=true></div>
<button id=save>Save draft</button><button id=submit>Submit fixture message</button>
<label for=native-draft>Native form draft</label><textarea id=native-draft></textarea><button id=native-submit>Submit native form</button>
<button id=confirm-submit>Enable submit confirmation</button><button id=alert>Open alert dialog</button><button id=prompt>Open prompt dialog</button><label>Upload file<input type=file id=upload></label><a href=/download download>Download fixture file</a><output id=upload-status></output>
<button id=spa>SPA navigation</button><button id=dialog>Open confirm dialog</button><button id=popup>Open popup</button>
<output id=status>Ready</output><ol id=receipts aria-label="Accepted messages"></ol>
<fixture-shadow></fixture-shadow><iframe title="Fixture frame" src="/frame"></iframe>
<script>
let draft=document.querySelector('#draft');const status=document.querySelector('#status'),receipts=document.querySelector('#receipts');
draft.innerText=sessionStorage.getItem('draft')||'';const initialFault=new URLSearchParams(location.search).get('fault');if(initialFault)sessionStorage.setItem('fixtureFault',initialFault);
class FixtureShadow extends HTMLElement { connectedCallback(){const root=this.attachShadow({mode:'open'});root.innerHTML='<label>Shadow draft<input id=shadow-draft></label><button id=shadow-save>Save shadow draft</button>';root.querySelector('button').onclick=()=>status.value='Shadow draft saved'} }
customElements.define('fixture-shadow',FixtureShadow);
function render(rows){receipts.replaceChildren(...rows.map(x=>{const li=document.createElement('li');li.dataset.acceptanceId=x.acceptance_id;li.dataset.destination=x.destination;li.textContent=x.text;return li}))}
async function refresh(){try{const rows=await (await fetch('/receipts?destination='+encodeURIComponent(destination.value),{cache:'no-store'})).json();render(rows)}catch{}}
document.querySelector('#replace').onclick=()=>{const replacement=draft.cloneNode(true);draft.replaceWith(replacement);draft=replacement};
document.querySelector('#reload-frame').onclick=()=>document.querySelectorAll('iframe').forEach(f=>f.src=f.src.split('?')[0]+'?revision='+Date.now());
document.querySelector('#cover').onclick=()=>document.querySelectorAll('iframe').forEach(f=>{const r=f.getBoundingClientRect(),overlay=document.createElement('div');overlay.dataset.testOverlay='true';Object.assign(overlay.style,{position:'fixed',left:r.left+'px',top:r.top+'px',width:r.width+'px',height:r.height+'px',background:'gray',zIndex:9999});document.body.append(overlay)});
document.querySelector('#uncover').onclick=()=>document.querySelectorAll('[data-test-overlay]').forEach(e=>e.remove());
document.querySelector('#save').onclick=()=>{sessionStorage.setItem('draft',draft.innerText);status.value='Draft saved'};
document.querySelector('#spa').onclick=()=>{history.pushState({step:Date.now()},'', '/?view=updated');status.value='SPA view updated'};
document.querySelector('#dialog').onclick=()=>{status.value='confirm:'+confirm('Fixture confirmation?')};
document.querySelector('#alert').onclick=()=>{alert('Fixture alert');status.value='alert:closed'};
document.querySelector('#prompt').onclick=()=>{status.value='prompt:'+prompt('Fixture prompt','initial')};
document.querySelector('#upload').onchange=async e=>{const file=e.target.files[0];document.querySelector('#upload-status').value='upload:'+file.name+':'+(await file.text()).length};
document.querySelector('#popup').onclick=()=>window.open('/popup','fixture-popup','width=500,height=400');
document.querySelector('#confirm-submit').onclick=()=>sessionStorage.setItem('confirmSend','true');
async function submitDraft(value){
 if(sessionStorage.getItem('confirmSend')==='true'&&!confirm('Confirm submission?'))return;
 const requestId=crypto.randomUUID(); status.value='Submitting';
 try { const r=await fetch('/submit',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({request_id:requestId,text:value,destination:destination.value,fault:sessionStorage.getItem('fixtureFault')||''})});status.value=(await r.json()).status }
 catch{status.value='Acknowledgement lost; reconciling'} finally{await refresh()}
}
document.querySelector('#submit').onclick=()=>submitDraft(draft.innerText);
document.querySelector('#native-submit').onclick=()=>submitDraft(document.querySelector('#native-draft').value);
destination.onchange=refresh;refresh();setInterval(refresh,300);
</script>"""
FRAME = b"""<!doctype html><meta charset=utf-8><title>Fixture Frame</title><label>Frame draft<input id=frame-draft></label><button id=frame-action onclick="document.querySelector('output').textContent='Frame clicked'">Frame action</button><output>Frame ready</output>"""
POPUP = b"<!doctype html><meta charset=utf-8><title>Driver Fixture Popup</title><h1>Fixture popup</h1><label>Popup field<input id=popup-field></label>"


def append_oracle(path: Path, record: dict[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    parent = path.parent.lstat()
    if not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.getuid() or parent.st_mode & 0o077:
        raise PermissionError("oracle directory must be a private current-user-owned real directory")
    flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(path, flags, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError("oracle must be a current-user-owned private regular file")
        payload = memoryview(json.dumps(record, sort_keys=True, ensure_ascii=False).encode() + b"\n")
        while payload:
            written = os.write(fd, payload)
            if written <= 0:
                raise OSError("oracle append did not make progress")
            payload = payload[written:]
        os.fsync(fd)
    finally:
        os.close(fd)


def handler_for(oracle_path: Path):
    class Handler(BaseHTTPRequestHandler):
        server_version = "PuppetMasterWebFixture/1"

        def do_GET(self) -> None:
            if urlparse(self.path).path == "/health":
                self._reply(200, b'{"ready":true}', "application/json")
            elif urlparse(self.path).path == "/":
                self._reply(200, PAGE.replace(b'</script>', ('</script><iframe title=Cross-origin src=http://localhost:'+str(self.server.server_address[1])+'/frame></iframe>').encode()), "text/html; charset=utf-8")
            elif urlparse(self.path).path == "/download":
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Disposition", 'attachment; filename="fixture.txt"')
                self.send_header("Content-Length", "21")
                self.end_headers()
                self.wfile.write(b"phase seven download\n")
            elif urlparse(self.path).path == "/frame":
                self._reply(200, FRAME, "text/html; charset=utf-8")
            elif urlparse(self.path).path == "/popup":
                self._reply(200, POPUP, "text/html; charset=utf-8")
            elif urlparse(self.path).path == "/receipts":
                destination = (urlparse(self.path).query.split("destination=", 1)[-1] or "alpha")
                rows = [r for r in self._read_receipts() if r.get("destination") == destination]
                self._reply(200, json.dumps(rows, ensure_ascii=False).encode(), "application/json")
            else:
                self._reply(404, b"not found", "text/plain")

        def do_POST(self) -> None:
            if urlparse(self.path).path != "/submit":
                self._reply(404, b"not found", "text/plain")
                return
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 65536:
                self._reply(413, b'{"status":"rejected"}', "application/json")
                return
            try:
                body = json.loads(self.rfile.read(length))
                request_id, text = body["request_id"], body["text"]
                destination = body.get("destination", "alpha")
                fault = body.get("fault", "")
                if not isinstance(request_id, str) or not 1 <= len(request_id) <= 128 or not isinstance(text, str) or len(text) > 10000 or destination not in ("alpha", "beta"):
                    raise ValueError("invalid fields")
            except (ValueError, KeyError, TypeError, json.JSONDecodeError):
                self._reply(400, b'{"status":"rejected"}', "application/json")
                return
            acceptance_id = f"acceptance-{time.time_ns()}"
            record = {"request_id": request_id, "acceptance_id": acceptance_id, "destination": destination, "text": text, "committed_at_ns": time.time_ns()}
            append_oracle(oracle_path, record)
            if fault == "delay_ack": time.sleep(1)
            if fault == "drop_ack":
                self.close_connection = True
                return
            self._reply(200, json.dumps({"status": "accepted", "acceptance_id": acceptance_id, "destination": destination}).encode(), "application/json")

        def _read_receipts(self) -> list[dict[str, object]]:
            try:
                return [json.loads(line) for line in oracle_path.read_text(encoding="utf-8").splitlines() if line]
            except FileNotFoundError:
                return []

        def _reply(self, status: int, body: bytes, content_type: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt: str, *args: object) -> None:
            return
    return Handler


def serve(host: str, port: int, oracle_path: Path, seed_identical: bool = False) -> None:
    if host not in ("127.0.0.1", "::1", "localhost"):
        raise ValueError("fixture binds to loopback only")
    server = ThreadingHTTPServer((host, port), handler_for(oracle_path))
    server.daemon_threads = True
    try:
        if seed_identical and not oracle_path.exists():
            append_oracle(oracle_path, {"request_id": "fixture-seed", "acceptance_id": "seed-existing", "destination": "alpha", "text": "phase seven receipt", "committed_at_ns": time.time_ns()})
        print(json.dumps({"host": host, "port": server.server_address[1], "oracle_path": str(oracle_path)}, sort_keys=True), flush=True)
        server.serve_forever(poll_interval=0.1)
    finally:
        server.server_close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--oracle", type=Path, required=True)
    parser.add_argument("--seed-identical", action="store_true", help="seed an old accepted item identical to the rich-composer test draft")
    args = parser.parse_args()
    serve(args.host, args.port, args.oracle, args.seed_identical)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
