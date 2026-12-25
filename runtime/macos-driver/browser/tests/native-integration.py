#!/usr/bin/env python3
"""Owned AX form qualification; reports a blocked verdict before launch if AX is unavailable."""
import json, os, plistlib, shutil, subprocess, tempfile, time, signal, uuid
from pathlib import Path
from integration import BINARY, PACKAGE, request, expect_error, native_request

def run():
    doctor=json.loads(subprocess.check_output([str(BINARY),"doctor"],text=True))["result"]
    if not doctor["accessibility_trusted"]:
        print(json.dumps({"case":"native-form@1/accessibility","verdict":"blocked","reason":"runtime_accessibility_permission_required","executed":False,"os_version":doctor["os_version"]}))
        return
    app=PACKAGE/".build/DriverFixture.app"
    executable=app/"Contents/MacOS/macos-driver-fixture"
    executable.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(PACKAGE/".build/debug/macos-driver-fixture",executable)
    bundle="org.puppetmaster.DriverFixture."+uuid.uuid4().hex
    with (app/"Contents/Info.plist").open("wb") as out:
        plistlib.dump({"CFBundleIdentifier":bundle,"CFBundleExecutable":"macos-driver-fixture","CFBundleName":"DriverFixture","CFBundlePackageType":"APPL"},out)
    with tempfile.TemporaryDirectory(prefix="driver-native-") as scratch:
        root=Path(scratch);state=root/"state";state.mkdir(mode=0o700);oracle=root/"oracle.jsonl"
        env=os.environ|{"MACOS_DRIVER_STATE_DIR":str(state),"MACOS_DRIVER_FIXTURE_ORACLE_PATH":str(oracle)}
        process_id=None
        subprocess.run(["open","-n","-a",str(app),"--env",f"MACOS_DRIVER_FIXTURE_ORACLE_PATH={oracle}"],check=True)
        def owned_apps():
            return [a for a in json.loads(subprocess.check_output([str(BINARY),"apps","--json"],text=True))["result"] if a["bundle_id"]==bundle]
        try:
            deadline=time.monotonic()+10
            while True:
                try:
                    apps=owned_apps()
                    assert len(apps)==1,apps
                    process_id=apps[0]["pid"]
                    observation=native_request(BINARY,env,"native.observe",{"bundle_id":bundle,"pid":process_id,"window_title":"macOS Driver Fixture","include_values":True,"max_nodes":1500,"max_depth":24})["result"]
                    break
                except AssertionError:
                    if time.monotonic()>deadline:raise
                    time.sleep(.2)
            prepared=request(BINARY,env,"profile.native.prepare",{"bundle_id":bundle,"pid":process_id,"window_title":"macOS Driver Fixture","text":"owned AX receipt","destination":"Fixture inbox","allow_foreground":True,"allow_replace":True,"idempotency_key":"native-prepare"})["result"]
            before=[json.loads(line) for line in oracle.read_text().splitlines()] if oracle.exists() else []
            assert not any(r["operation"] in ("submit","acceptance") for r in before), "preparation submitted the draft"
            assert before, "independent fixture model oracle must be active before submission"
            submitted=request(BINARY,env,"profile.native.submit",{"prepare_token":prepared["prepare_token"],"allow_foreground":True,"idempotency_key":"native-submit"})["result"]
            result={};deadline=time.monotonic()+5
            while time.monotonic()<deadline:
                result=request(BINARY,env,"profile.native.reconcile",{"prepare_token":prepared["prepare_token"]})["result"]
                if result.get("state")=="accepted":break
                time.sleep(.1)
            assert result.get("state")=="accepted",(result, request(BINARY,env,"ui.observe",{"bundle_id":bundle,"pid":process_id,"window_title":"macOS Driver Fixture","include_values":True})["result"],oracle.read_text() if oracle.exists() else "no oracle")
            records=[json.loads(line) for line in oracle.read_text().splitlines()]
            assert len([r for r in records if r["operation"]=="submit"])==1,records
            assert any(result["acceptance_id"].endswith(r["value"]) for r in records if r["operation"]=="acceptance"),records
            expect_error(BINARY,env,"profile.native.submit",{"prepare_token":prepared["prepare_token"],"allow_foreground":True,"idempotency_key":"new-key"},"PREPARE_EXPIRED")
            print(json.dumps({"case":"native-form@1/accessibility","verdict":"pass","new_commits":1,"acceptance":result,"submission":submitted}))
        finally:
            for app in owned_apps():
                os.kill(app["pid"],signal.SIGTERM)
if __name__=="__main__":run()
