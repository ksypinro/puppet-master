#!/usr/bin/env python3
"""Opt-in owned-profile integration for the pinned CDP worker and Swift CLI."""
from __future__ import annotations
import hashlib, json, os, signal, socket, subprocess, tempfile, time, urllib.request
import re, shutil, sys
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
PACKAGE = ROOT / "runtime/macos-driver"
BINARY = Path(os.environ.get("MACOS_DRIVER_TEST_BINARY", str(PACKAGE / ".build/debug/macos-driver"))).resolve()
CHROME = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
FIXTURE = PACKAGE / "Fixtures/WebFixture/server.py"


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class DriverRequestFailure(AssertionError):
    def __init__(self, message: str, code: str | None = None):
        super().__init__(message)
        self.code = code


def request(binary: Path, env: dict[str, str], operation: str, payload: dict) -> dict:
    data = {"schema":"macos.driver.request","schema_version":1,"request_id":f"browser-test-{time.time_ns()}","operation":operation,"payload":payload}
    p = subprocess.run([str(binary), "request", "--stdin"], input=json.dumps(data), text=True, capture_output=True, env=env, timeout=15)
    try: output = json.loads(p.stdout)
    except Exception as e: raise DriverRequestFailure(f"invalid driver output: {p.stdout!r} {p.stderr!r}") from e
    if p.returncode:
        code = output.get("result", {}).get("code") if isinstance(output, dict) else None
        raise DriverRequestFailure(f"{output}\nworker log: {(Path(env['MACOS_DRIVER_STATE_DIR'])/'browser-worker.log').read_text() if (Path(env['MACOS_DRIVER_STATE_DIR'])/'browser-worker.log').exists() else 'missing'}", code)
    return output


def native_request(binary: Path, env: dict[str, str], operation: str, payload: dict) -> dict:
    data={"schema":"macos.driver.native_request","schema_version":2,
          "request_id":f"native-test-{time.time_ns()}","operation":operation,"payload":payload}
    process=subprocess.run([str(binary),"request","--stdin"],input=json.dumps(data),text=True,
                           capture_output=True,env=env,timeout=15)
    try: output=json.loads(process.stdout)
    except Exception as error: raise DriverRequestFailure(f"invalid native output: {process.stdout!r} {process.stderr!r}") from error
    if process.returncode:
        raise DriverRequestFailure(str(output),output.get("result",{}).get("code"))
    assert output["schema_version"]==(1 if operation.startswith("native.session.") else 2),output
    return output


def expect_error(binary: Path, env: dict[str,str], operation: str, payload: dict, code: str) -> None:
    data={"schema":"macos.driver.request","schema_version":1,"request_id":f"browser-negative-{time.time_ns()}","operation":operation,"payload":payload}
    p=subprocess.run([str(binary),"request","--stdin"],input=json.dumps(data),text=True,capture_output=True,env=env,timeout=15)
    result=json.loads(p.stdout).get("result",{})
    assert p.returncode and result.get("code")==code,(code,result,p.stderr)

def ready(url: str, timeout: float = 10) -> None:
    end = time.monotonic()+timeout
    while time.monotonic()<end:
        try:
            with urllib.request.urlopen(url, timeout=0.3) as r:
                if r.status == 200: return
        except Exception: time.sleep(0.05)
    raise TimeoutError(url)


def exercise_surfaces(env, root, target_id):
    root=root.resolve()
    sequence=0
    def action_named(name, kind="click", frame_id=None):
        nonlocal sequence
        payload={"frame_id":frame_id} if frame_id else {}
        snapshot=request(BINARY,env,"browser.observe",payload)["result"]
        element=next(e for e in snapshot["elements"] if e.get("name")==name)
        sequence+=1
        return request(BINARY,env,"browser.action",{"kind":kind,"ref":element["ref"],"idempotency_key":f"surface-{sequence}"})["result"]
    def poll(operation):
        deadline=time.monotonic()+3
        while time.monotonic()<deadline:
            rows=request(BINARY,env,operation,{})["result"]
            if rows and (operation!="browser.downloads.list" or rows[0].get("complete")):return rows
            time.sleep(.05)
        raise AssertionError(f"No event from {operation}")
    privacy=request(BINARY,env,"browser.observe",{"include_values":True})["result"]
    secure=next(e for e in privacy["elements"] if e["name"]=="Secure fixture")
    assert "value" not in secure,secure
    expect_error(BINARY,env,"browser.action",{"kind":"fill","ref":secure["ref"],"text":"denied","idempotency_key":"secure-denied"},"SECURE_FIELD")
    expect_error(BINARY,env,"browser.wait",{"ref":secure["ref"],"predicate":"value_equals","value":"denied","timeout_ms":50},"SECURE_FIELD")
    for name,decision,prompt in [("Open confirm dialog","dismiss",None),("Open alert dialog","accept",None),("Open prompt dialog","accept","fixture reply")]:
        action_named(name)
        dialogs=poll("browser.dialog.list")
        assert len(dialogs)==1 and dialogs[0]["target_id"]==target_id,dialogs
        expect_error(BINARY,env,"browser.observe",{},"DIALOG_PENDING")
        payload={"dialog_id":dialogs[0]["dialog_id"],"decision":decision,"idempotency_key":f"dialog-{sequence}"}
        if prompt:payload["prompt_text"]=prompt
        request(BINARY,env,"browser.dialog.handle",payload)
        assert request(BINARY,env,"browser.dialog.list",{})["result"]==[]
    frames=request(BINARY,env,"browser.frames.list",{})["result"]
    for frame in [f for f in frames if not f["main"]]:
        snapshot=request(BINARY,env,"browser.observe",{"frame_id":frame["frame_id"]})["result"]
        draft=next(e for e in snapshot["elements"] if e["name"]=="Frame draft")
        sequence+=1
        request(BINARY,env,"browser.action",{"kind":"fill","ref":draft["ref"],"text":"frame wait","idempotency_key":f"frame-{sequence}"})
        request(BINARY,env,"browser.wait",{"ref":draft["ref"],"predicate":"value_equals","value":"frame wait","timeout_ms":1000})
        action_named("Frame action",frame_id=frame["frame_id"])
        snapshot=request(BINARY,env,"browser.observe",{"frame_id":frame["frame_id"]})["result"]
        assert any(e["name"]=="Frame clicked" for e in snapshot["elements"]),snapshot
    action_named("Cover frames")
    frame=next(f for f in request(BINARY,env,"browser.frames.list",{})["result"] if not f["main"])
    snapshot=request(BINARY,env,"browser.observe",{"frame_id":frame["frame_id"]})["result"]
    covered=next(e for e in snapshot["elements"] if e["name"]=="Frame action")
    expect_error(BINARY,env,"browser.action",{"kind":"click","ref":covered["ref"],"idempotency_key":"covered-click"},"NOT_ACTIONABLE")
    action_named("Uncover frames")
    action_named("Reload frames")
    time.sleep(.2)
    expect_error(BINARY,env,"browser.observe",{"frame_id":frame["frame_id"]},"STALE_REF")
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    old_draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
    replacement=next(e for e in snapshot["elements"] if e["name"]=="Replace draft node")
    request(BINARY,env,"browser.action",{"kind":"click","ref":replacement["ref"],"idempotency_key":"replace-node"})
    expect_error(BINARY,env,"browser.action",{"kind":"fill","ref":old_draft["ref"],"text":"wrong replacement","idempotency_key":"stale-clone"},"STALE_REF")
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
    prepare={"ref":draft["ref"],"text":"unsent revision","destination":"alpha","profile":"rich-composer@1","submit_mode":"button","idempotency_key":"revision-prepare"}
    expect_error(BINARY,env,"profile.prepare",prepare,"DRAFT_EXISTS")
    prepared=request(BINARY,env,"profile.prepare",prepare|{"allow_replace":True})["result"]
    # Switching destinations changes application context without navigating.
    # Use an existing observed ref so observing does not expire the prepare ref.
    destination=next(e for e in snapshot["elements"] if e["name"]=="Destination")
    request(BINARY,env,"browser.action",{"kind":"select","ref":destination["ref"],"text":"beta","idempotency_key":"destination-beta"})
    expect_error(BINARY,env,"profile.submit",{"prepare_token":prepared["prepare_token"],"idempotency_key":"wrong-context-submit"},"DESTINATION_MISMATCH")
    request(BINARY,env,"browser.action",{"kind":"select","ref":destination["ref"],"text":"alpha","idempotency_key":"destination-alpha"})
    # A fresh observation intentionally expires the original prepared draft ref.
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
    prepare["ref"]=draft["ref"];prepare["idempotency_key"]="concurrent-prepare"
    prepared=request(BINARY,env,"profile.prepare",prepare|{"allow_replace":True})["result"]
    request(BINARY,env,"browser.action",{"kind":"fill","ref":draft["ref"],"text":"concurrent edit","idempotency_key":"edit-draft"})
    expect_error(BINARY,env,"profile.submit",{"prepare_token":prepared["prepare_token"],"idempotency_key":"changed-draft-submit"},"DRAFT_CONFLICT")
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    waiter_ref=next(e for e in snapshot["elements"] if e["name"]=="Shadow draft")["ref"]
    waiting={"schema":"macos.driver.request","schema_version":1,"request_id":"cancel-wait","operation":"browser.wait","payload":{"ref":waiter_ref,"predicate":"value_equals","value":"never arrives","timeout_ms":5000}}
    waiter=subprocess.Popen([str(BINARY),"request","--stdin"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env)
    waiter.stdin.write(json.dumps(waiting));waiter.stdin.close();waiter.stdin=None
    try:
        time.sleep(.2)
        cancelled=request(BINARY,env,"browser.cancel",{"request_id":"cancel-wait"})["result"]
        output,_=waiter.communicate(timeout=5)
        assert cancelled["cancelled"] and json.loads(output)["result"]["code"]=="CANCELLED",(cancelled,output)
    finally:
        if waiter.poll() is None:waiter.kill();waiter.wait()
    action_named("Open popup")
    popups=poll("browser.popups.list")
    popup=popups[0]
    expect_error(BINARY,env,"browser.tabs.select",{"target_id":popup["target_id"]},"SCOPE_DENIED")
    request(BINARY,env,"browser.popups.authorize",{"target_id":popup["target_id"],"opener_target_id":target_id})
    request(BINARY,env,"browser.tabs.select",{"target_id":popup["target_id"]})
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    assert any(e["name"]=="Popup field" for e in snapshot["elements"]),snapshot
    request(BINARY,env,"browser.tabs.select",{"target_id":target_id})
    request(BINARY,env,"browser.tabs.activate",{"target_id":target_id,"allow_foreground":True,"idempotency_key":"activate-original-tab"})
    doctor=request(BINARY,env,"system.doctor",{})["result"]
    if not doctor["accessibility_trusted"]:
        expect_error(BINARY,env,"browser.handoff.prepare",{"bundle_id":"com.google.Chrome"},"PERMISSION_REQUIRED")
    if env.get("MACOS_DRIVER_NATIVE_HANDOFF") == "1":
        handoff=request(BINARY,env,"browser.handoff.prepare",{"bundle_id":"com.google.Chrome"})["result"]
        observation=handoff["native_observation"]
        def title(node):
            return next((a.get("value",{}).get("value") for a in node["attributes"]
                         if a["name"]=="AXTitle" and a["availability"]=="available"), None)
        def press_native(observation, node, key):
            assert isinstance(node.get("ref"),dict), "v2 worker-issued reference required"
            result=native_request(BINARY,env,"native.action",{"kind":"press","ref":node["ref"],
                "idempotency_key":key,"timeout_ms":5000,
                "delivery":{"delivery":"semantic_ax","allow_foreground":True}})["result"]
            receipt=result.get("historical_dispatch_receipt",result)
            assert receipt["dispatch"]=="dispatched",result
        native_pid=handoff["browser_pid"]
        native_title=handoff["native_identity"]["window_title"]
        try:
            choices=[node for node in observation["nodes"] if node["role"]=="AXButton" and title(node) in ("Choose File","Choose file","Choose Files","Upload file","Upload file: No file chosen")]
            assert len(choices)==1,("native file control must resolve uniquely",choices,observation)
            press_native(observation,choices[0],"native-picker-open")
            deadline=time.monotonic()+15
            while True:
                try:
                    fresh=native_request(BINARY,env,"native.observe",{"bundle_id":"com.google.Chrome","pid":native_pid,"window_title":native_title,"include_values":False,"max_nodes":1500,"max_depth":24})["result"]
                except AssertionError as error:
                    if time.monotonic()>deadline or not any(code in str(error) for code in ("OBSERVATION_UNAVAILABLE","TARGET_LOST")):raise
                    time.sleep(.1)
                    continue
                cancel=[node for node in fresh["nodes"] if node["role"]=="AXButton" and title(node)=="Cancel"]
                if len(cancel)==1:break
                if time.monotonic()>deadline:raise AssertionError("owned native picker Cancel control unavailable or ambiguous")
                time.sleep(.1)
            press_native(fresh,cancel[0],"native-picker-cancel")
            deadline=time.monotonic()+10
            while True:
                try:
                    request(BINARY,env,"browser.handoff.complete",{"handoff_token":handoff["handoff_token"]})
                    break
                except AssertionError as error:
                    if time.monotonic()>deadline or not any(code in str(error) for code in ("OBSERVATION_UNAVAILABLE","NATIVE_WINDOW_NOT_FOCUSED","NATIVE_TAB_NOT_ACTIVE")):raise
                    time.sleep(.1)
        except Exception:
            request(BINARY,env,"browser.handoff.cancel",{"handoff_token":handoff["handoff_token"]})
            raise
    source=root/"upload.txt";source.write_text("authorized fixture upload")
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    field=next(e for e in snapshot["elements"] if e["name"]=="Upload file")
    upload={"ref":field["ref"],"source_root":str(root),"path":str(source),"sha256":hashlib.sha256(source.read_bytes()).hexdigest(),"idempotency_key":"upload-1"}
    expect_error(BINARY,env,"browser.files.upload",upload|{"sha256":"0"*64},"FILE_HASH_MISMATCH")
    link=root/"upload-link.txt";link.symlink_to(source)
    expect_error(BINARY,env,"browser.files.upload",upload|{"path":str(link)},"FILE_SCOPE_DENIED")
    receipt=request(BINARY,env,"browser.files.upload",upload)["result"]
    assert receipt["sha256"]==upload["sha256"]
    action_named("Download fixture file")
    download=poll("browser.downloads.list")[0]
    saved=request(BINARY,env,"browser.downloads.save",{"download_id":download["download_id"],"output_dir":str(root),"filename":"received.txt"})["result"]
    assert (root/"received.txt").read_bytes()==b"phase seven download\n",saved
    assert saved["sha256"]==hashlib.sha256((root/"received.txt").read_bytes()).hexdigest()
    action_named("Require a second step")
    snapshot=request(BINARY,env,"browser.observe",{})["result"]
    draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
    prepared=request(BINARY,env,"profile.prepare",{"ref":draft["ref"],"text":"confirmed submission","destination":"alpha","profile":"rich-composer@1","submit_mode":"button","allow_replace":True,"idempotency_key":"confirm-prepare"})["result"]
    request(BINARY,env,"profile.submit",{"prepare_token":prepared["prepare_token"],"idempotency_key":"confirm-submit"})
    modal=poll("browser.dialog.list")[0]
    request(BINARY,env,"browser.dialog.handle",{"dialog_id":modal["dialog_id"],"decision":"accept","idempotency_key":"confirm-dialog"})
    deadline=time.monotonic()+5
    while time.monotonic()<deadline:
        accepted=request(BINARY,env,"profile.reconcile",{"prepare_token":prepared["prepare_token"]})["result"]
        if accepted.get("state")=="accepted":break
        time.sleep(.1)
    assert accepted.get("state")=="accepted",accepted
    return {"dialogs":4,"frames":len(frames)-1,"popup":True,"upload":True,"download":True,"overlay_refusal":True,"replaced_node_refusal":True,"frame_reload_refusal":True,"draft_context_checks":True,"wait_cancellation":True,"secure_field_refusal":True,"upload_symlink_refusal":True,"native_picker_handoff":env.get("MACOS_DRIVER_NATIVE_HANDOFF")=="1"}

def fault_submission(env, prepared, oracle, session_payload, target_id):
    point=env["MACOS_DRIVER_BROWSER_FAULT"]
    payload={"prepare_token":prepared["prepare_token"],"idempotency_key":"fault-submit"}
    data={"schema":"macos.driver.request","schema_version":1,"request_id":"fault-request","operation":"profile.submit","payload":payload}
    failed=subprocess.run([str(BINARY),"request","--stdin"],input=json.dumps(data),text=True,capture_output=True,env=env,timeout=15)
    assert failed.returncode != 0,(point,failed.stdout)
    status=request(BINARY,env,"browser.session.status",{})["result"]
    if not status["open"]:request(BINARY,env,"browser.session.open",session_payload)
    request(BINARY,env,"browser.tabs.select",{"target_id":target_id})
    committed=point in {"after_input","before_response","before_outcome"}
    deadline=time.monotonic()+4
    result={}
    while time.monotonic()<deadline:
        result=request(BINARY,env,"profile.reconcile",{"prepare_token":prepared["prepare_token"]})["result"]
        if result.get("state")=="accepted" or not committed:break
        time.sleep(.1)
    time.sleep(.3)
    rows=[json.loads(line) for line in oracle.read_text().splitlines()]
    assert len(rows)==(2 if committed else 1),(point,rows,result)
    assert (result.get("state")=="accepted")==committed,(point,result)
    if point != "before_intent":
        expected="PREPARE_EXPIRED" if committed else "JOURNAL_RECOVERY_REQUIRED"
        expect_error(BINARY,env,"profile.submit",payload|{"idempotency_key":"fresh-key-cannot-repeat"},expected)
    print(json.dumps({"fault_cut":point,"verdict":"pass","new_commits":len(rows)-1,"reconciliation":result.get("state"),"replayed":False}))

@contextmanager
def owned_scratch():
    root=Path(tempfile.mkdtemp(prefix="p4b-"))
    try:
        yield str(root)
    except BaseException:
        print("Retained owned browser regression scratch: "+str(root),file=sys.stderr)
        raise
    else:
        artifacts=os.environ.get("MACOS_DRIVER_TEST_ARTIFACT_DIR")
        if artifacts:
            destination=Path(artifacts);destination.mkdir(mode=0o700,parents=True,exist_ok=True)
            for name in ['oracle.jsonl','fixture.log']:
                source=root/name
                if source.is_file():
                    shutil.copy2(source,destination/name);(destination/name).chmod(0o600)
        shutil.rmtree(root)


def run() -> None:
    if not BINARY.exists(): subprocess.run(["swift","build","--package-path",str(PACKAGE)],check=True)
    if not CHROME.exists(): raise RuntimeError("Installed Chrome application is unavailable")
    with owned_scratch() as tmp:
        root=Path(tmp); state=root/"state"; state.mkdir(mode=0o700); profile=root/"profile"; profile.mkdir(mode=0o700)
        oracle=root/"oracle.jsonl"; fixture_port=free_port(); fixture_log=root/"fixture.log"
        with fixture_log.open("w") as log:
            fixture=subprocess.Popen(["python3",str(FIXTURE),"--port",str(fixture_port),"--oracle",str(oracle),"--seed-identical"],stdout=log,stderr=log)
        browser=None
        env=os.environ|{"MACOS_DRIVER_STATE_DIR":str(state),"MACOS_DRIVER_BROWSER_CONSENT":"deny"}
        # A crash cut leaves an unresolved action, and browser actions have no abandon command. Only this
        # test's own Chrome receives input, so the lease and recovery index are its own too. Native
        # handoff sends real desktop input and therefore keeps the shared ones.
        if not os.environ.get("MACOS_DRIVER_NATIVE_HANDOFF"):
            home=root/"home";home.mkdir(mode=0o700);env["CFFIXED_USER_HOME"]=str(home)
        try:
            ready(f"http://127.0.0.1:{fixture_port}/health")
            cdp_port=free_port()
            browser=subprocess.Popen(["node",str(PACKAGE/"browser/tests/owned-chrome.mjs"),str(CHROME),str(profile),f"http://127.0.0.1:{fixture_port}/?fault=drop_ack",str(cdp_port)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
            line=browser.stdout.readline()
            started=json.loads(line)
            if "error" in started: raise RuntimeError(started["error"])
            port=cdp_port; target_ids=started["target_ids"]
            pages=json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list"))
            assert len(target_ids)>=2,target_ids
            page=next(t for t in pages if t.get("id")==target_ids[0])
            download_root=root.resolve()/"downloads";download_root.mkdir(mode=0o700)
            session_payload={"endpoint":started["endpoint"],"target_ids":[page["id"]],"download_dir":str(download_root),"download_scope":"default_context","prior_download_behavior":"default"}
            opened=request(BINARY,env,"browser.session.open",session_payload)["result"]
            request(BINARY,env,"browser.tabs.select",{"target_id":page["id"]})
            tabs=request(BINARY,env,"browser.tabs.list",{})["result"]
            assert len(tabs)==1 and tabs[0]["target_id"]==page["id"],tabs
            snapshot=request(BINARY,env,"browser.observe",{})["result"]
            assert "child_frames_require_explicit_selection" in snapshot["coverage"]["unsupported"],snapshot["coverage"]
            assert snapshot["coverage"]["open_shadow_roots"] >= 1,snapshot["coverage"]
            assert all("value" not in e for e in snapshot["elements"]),"field values must be omitted by default"
            snapshot=request(BINARY,env,"browser.observe",{"include_values":True})["result"]
            assert all("value" in e for e in snapshot["elements"] if e["name"]!="Secure fixture"),"explicit non-secure value inclusion was not honored"
            shadow_draft=next(e for e in snapshot["elements"] if e.get("name")=="Shadow draft")
            request(BINARY,env,"browser.action",{"kind":"fill","ref":shadow_draft["ref"],"text":"shadow scoped","idempotency_key":"shadow-fill"})
            snapshot=request(BINARY,env,"browser.observe",{})["result"]
            frames=request(BINARY,env,"browser.frames.list",{})["result"]
            same_origin_frame=next(f for f in frames if not f["main"] and f["url_origin"]==f"http://127.0.0.1:{fixture_port}")
            frame_snapshot=request(BINARY,env,"browser.observe",{"frame_id":same_origin_frame["frame_id"]})["result"]
            frame_draft=next(e for e in frame_snapshot["elements"] if e["name"]=="Frame draft")
            request(BINARY,env,"browser.action",{"kind":"fill","ref":frame_draft["ref"],"text":"frame scoped","idempotency_key":"frame-fill"})
            snapshot=request(BINARY,env,"browser.observe",{})["result"]
            draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
            submit=next(e for e in snapshot["elements"] if e["name"]=="Submit fixture message")
            expect_error(BINARY,env,"browser.action",{"kind":"click","ref":submit["ref"],"idempotency_key":"raw-submit"},"SUBMIT_REQUIRES_PROFILE")
            # The newer route reaches the same button, so there the user is asked. This run refuses.
            seen=request(BINARY,env,"browser.snapshot",{"view":"controls","query":"Submit fixture message"})["result"]["snapshot"]
            core_ref=re.search(r"\[ref=(\w+)\]",seen).group(1)
            expect_error(BINARY,env,"browser.pointer",{"kind":"click","ref":core_ref,"idempotency_key":"core-submit"},"USER_APPROVAL_UNAVAILABLE")
            expect_error(BINARY,env,"profile.prepare",{"ref":draft["ref"],"text":"phase seven receipt","destination":"beta","submit_mode":"button","profile":"rich-composer@1","idempotency_key":"wrong-destination"},"DESTINATION_MISMATCH")
            spa=next(e for e in snapshot["elements"] if e["name"]=="SPA navigation")
            request(BINARY,env,"browser.action",{"kind":"click","ref":spa["ref"],"idempotency_key":"spa-nav"})
            expect_error(BINARY,env,"profile.prepare",{"ref":draft["ref"],"text":"stale","destination":"alpha","submit_mode":"button","profile":"rich-composer@1","idempotency_key":"stale-ref"},"STALE_REF")
            snapshot=request(BINARY,env,"browser.observe",{})["result"]
            draft=next(e for e in snapshot["elements"] if e["name"]=="Message draft")
            prepared=request(BINARY,env,"profile.prepare",{"ref":draft["ref"],"text":"phase seven receipt","destination":"alpha","submit_mode":"button","profile":"rich-composer@1","idempotency_key":"prepare-1"})["result"]
            old_receipt=request(BINARY,env,"profile.reconcile",{"prepare_token":prepared["prepare_token"]})["result"]
            assert old_receipt.get("state")=="prepared",old_receipt
            if env.get("MACOS_DRIVER_BROWSER_FAULT"):
                fault_submission(env,prepared,oracle,session_payload,page["id"])
                request(BINARY,env,"browser.session.close",{})
                return
            sent=request(BINARY,env,"profile.submit",{"prepare_token":prepared["prepare_token"],"idempotency_key":"submit-1"})["result"]
            worker=request(BINARY,env,"browser.session.status",{})["result"]
            os.kill(worker["worker_pid"],signal.SIGTERM)
            time.sleep(.2)
            restarted=request(BINARY,env,"browser.session.status",{})["result"]
            assert restarted["open"] is False,restarted
            reopened=request(BINARY,env,"browser.session.open",session_payload)["result"]
            request(BINARY,env,"browser.tabs.select",{"target_id":page["id"]})
            deadline=time.monotonic()+5; reconciled={}
            while time.monotonic()<deadline:
                reconciled=request(BINARY,env,"profile.reconcile",{"prepare_token":prepared["prepare_token"]})["result"]
                if reconciled.get("state")=="accepted": break
                time.sleep(.2)
            records=[json.loads(line) for line in oracle.read_text().splitlines()]
            assert sent["dispatched"] is True, sent
            assert reconciled.get("state")=="accepted", reconciled
            assert reconciled["destination"]=="alpha", reconciled
            assert len(records)==2 and records[0]["acceptance_id"]=="seed-existing" and any(r["text"]=="phase seven receipt" and r["acceptance_id"]!="seed-existing" for r in records), records
            events=request(BINARY,env,"journal.list",{"limit":100})["result"]
            assert any(e["event_type"]=="browser.action.reconciled" for e in events),events
            expect_error(BINARY,env,"profile.prepare",{"ref":draft["ref"],"text":"phase seven receipt","destination":"alpha","submit_mode":"button","profile":"rich-composer@1","idempotency_key":"prepare-1"},"BROWSER_REPLAY_REFUSED")
            native_snapshot=request(BINARY,env,"browser.observe",{})["result"]
            native_draft=next(e for e in native_snapshot["elements"] if e["name"]=="Native form draft")
            native_prepared=request(BINARY,env,"profile.prepare",{"ref":native_draft["ref"],"text":"native form receipt","destination":"alpha","submit_mode":"button","profile":"native-form@1","idempotency_key":"native-prepare"})["result"]
            native_sent=request(BINARY,env,"profile.submit",{"prepare_token":native_prepared["prepare_token"],"idempotency_key":"native-submit"})["result"]
            native_result={}
            deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                native_result=request(BINARY,env,"profile.reconcile",{"prepare_token":native_prepared["prepare_token"]})["result"]
                if native_result.get("state")=="accepted":break
                time.sleep(.2)
            assert native_result.get("state")=="accepted",native_result
            records=[json.loads(line) for line in oracle.read_text().splitlines()]
            assert len(records)==3 and {x["text"] for x in records}=={"phase seven receipt","native form receipt"} and sum(x["text"]=="phase seven receipt" for x in records)==2,records
            surfaces=exercise_surfaces(env,root,page["id"])
            records=[json.loads(line) for line in oracle.read_text().splitlines()]
            assert len(records)==4 and sum(r["text"]=="confirmed submission" for r in records)==1,records
            print(json.dumps({"surfaces":surfaces,"session":opened,"submission":sent,"worker_restarted":reopened["connection_generation"],"reconciliation":reconciled,"native_form":native_result,"oracle_count":len(records)},indent=2))
            request(BINARY,env,"browser.session.close",{})
            assert browser.poll() is None, "borrowed browser was closed by session disconnect"
            remaining=json.load(urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list"))
            assert any(t.get("id")==page["id"] for t in remaining),"borrowed tab was not preserved"
        finally:
            # Stop only the worker created in this test's private state directory.
            try:
                with socket.socket(socket.AF_UNIX) as peer:
                    peer.settimeout(1);peer.connect(str(state/"browser.sock"))
                    peer.sendall(b'{"request_id":"cleanup","operation":"browser.session.status","payload":{}}\n')
                    reply=json.loads(peer.makefile().readline())
                    os.kill(reply["result"]["worker_pid"],signal.SIGTERM)
            except (OSError,ValueError,KeyError):pass
            if browser and browser.poll() is None:
                try: browser.stdin.write("close\n");browser.stdin.flush();browser.wait(timeout=10)
                except Exception: browser.terminate();browser.wait(timeout=5)
            fixture.terminate(); fixture.wait(timeout=5)
            if (state/"native-service.owned").exists():
                status=native_request(BINARY,env,"native.session.status",{})["result"]
                if status.get("session_id"):
                    closed=native_request(BINARY,env,"native.session.close",{"session_id":status["session_id"]})["result"]
                    assert closed.get("state")=="stopped" and not closed.get("close_refused"),closed

if __name__ == "__main__": run()
