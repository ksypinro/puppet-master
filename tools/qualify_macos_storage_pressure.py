#!/usr/bin/env python3
"""Exercise capture failure on a bounded, disposable sparse disk image.

The backing image is capped (128 MiB by default), attached only for this run,
filled until the filesystem reports ENOSPC, then detached and removed. No host
volume quota or global storage setting is changed.
"""
from __future__ import annotations

import argparse
import datetime
import errno
import hashlib
import json
import os
import plistlib
import platform
import shutil
import signal
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

from phase10_integrated_smoke import BINARY, PACKAGE, request


class Blocked(RuntimeError):
    pass


def run(command: list[str], timeout: int = 60) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(command, check=True, capture_output=True, timeout=timeout)
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        detail = getattr(error, "stderr", b"") or b""
        if isinstance(detail, bytes):
            detail = detail.decode("utf-8", "replace")
        raise Blocked(f"{Path(command[0]).name} could not complete: {str(detail)[:500] or type(error).__name__}") from None


def fill_to_enospc(path: Path, chunk_size: int = 1024 * 1024) -> dict:
    """Fill one pre-created file until the mounted filesystem returns ENOSPC."""
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    written = 0
    full_errno = None
    try:
        while True:
            block = os.urandom(chunk_size)
            offset = 0
            while offset < len(block):
                try:
                    count = os.write(descriptor, block[offset:])
                except OSError as error:
                    if error.errno == errno.ENOSPC:
                        full_errno = error.errno
                        break
                    raise
                if count <= 0:
                    raise OSError(errno.EIO, "short write without progress")
                offset += count
                written += count
            if full_errno is not None:
                break
        try:
            os.fsync(descriptor)
        except OSError as error:
            if error.errno != errno.ENOSPC:
                raise
            full_errno = error.errno
    finally:
        os.close(descriptor)
    return {"bytes_written": written, "full_errno": full_errno,
            "full_error": os.strerror(full_errno) if full_errno else None}


def artifact_rows(binary: Path, env: dict[str, str]) -> list:
    return request(binary, env, "journal.artifacts", {"limit": 100})["result"]


def qualify(run_dir: Path, size_mib: int = 128) -> dict:
    if platform.system() != "Darwin":
        raise Blocked("This qualification requires macOS hdiutil and the native fixture runtime.")
    if not 64 <= size_mib <= 512:
        raise ValueError("size_mib must be between 64 and 512 to keep the test volume bounded")
    hdiutil = shutil.which("hdiutil")
    fixture_binary = PACKAGE / ".build/debug/macos-driver-fixture"
    if not hdiutil or not BINARY.is_file() or not fixture_binary.is_file():
        raise Blocked("hdiutil and the already-built macOS driver/fixture are required; build or install nothing automatically.")

    run_dir.mkdir(mode=0o700, parents=True, exist_ok=False)
    os.umask(0o077)
    retained_captures = run_dir / "captured-successful"
    retained_captures.mkdir(mode=0o700)
    result = {
        "schema": "macos.driver.phase10.storage_pressure",
        "version": 1,
        "recorded_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "host": {"platform": platform.platform(), "architecture": platform.machine()},
        "bounded_volume_mib": size_mib,
        "scope": "one owned native screenshot write on an isolated, size-capped sparse image; no host-volume exhaustion",
        "verdict": "fail",
    }
    source_paths = [Path(__file__).resolve(), BINARY, fixture_binary]
    input_hashes = {str(path.relative_to(Path(__file__).resolve().parents[1])): hashlib.sha256(path.read_bytes()).hexdigest()
                    for path in source_paths}
    result["input_sha256"] = input_hashes

    temp_root = Path(tempfile.mkdtemp(prefix="macos-phase10-storage-")).resolve()
    image = run_dir / "bounded-pressure.sparseimage"
    mountpoint = run_dir / "mount"
    mountpoint.mkdir(mode=0o700)
    device = None
    attached_volume = False
    app_pid = None
    bundle = "org.puppetmaster.DriverFixture.Pressure." + uuid.uuid4().hex
    fixture = temp_root / "DriverFixture.app"
    executable = fixture / "Contents/MacOS/macos-driver-fixture"
    state = run_dir / "state"
    state.mkdir(mode=0o700)
    env = os.environ | {"MACOS_DRIVER_STATE_DIR": str(state)}
    result["bundle_id"] = bundle
    cleanup = {"fixture_terminated": False, "volume_detached": False,
               "image_removed": False, "mountpoint_removed": False}
    cleanup["volume_detached"] = True
    result["cleanup"] = cleanup

    def owned_apps() -> list[dict]:
        raw = subprocess.check_output([str(BINARY), "apps", "--json"], text=True, env=env, timeout=15)
        apps = json.loads(raw)["result"]
        return [app for app in apps if app.get("bundle_id") == bundle]

    try:
        run([hdiutil, "create", "-size", f"{size_mib}m", "-fs", "Journaled HFS+",
             "-volname", "PuppetMasterPressure", "-type", "SPARSE", str(image)], timeout=120)
        attached = run([hdiutil, "attach", "-plist", "-nobrowse", "-mountpoint", str(mountpoint), str(image)], timeout=60)
        attached_volume = True
        cleanup["volume_detached"] = False
        attachment = plistlib.loads(attached.stdout)
        entities = attachment.get("system-entities", [])
        device = next((entry.get("dev-entry") for entry in entities if entry.get("dev-entry")), None)
        if not device:
            raise Blocked("hdiutil did not return an owned device node for the bounded image.")
        result["volume"] = {"filesystem": "Journaled HFS+", "device": device,
                            "size_bytes": shutil.disk_usage(mountpoint).total}

        (mountpoint / "captures").mkdir()
        filler = fill_to_enospc(mountpoint / "capacity-filler.bin")
        usage = shutil.disk_usage(mountpoint)
        result["capacity_fill"] = {**filler, "free_bytes_before_capture": usage.free,
                                   "total_bytes": usage.total,
                                   "reached_enospc": filler["full_errno"] == errno.ENOSPC}
        if filler["full_errno"] != errno.ENOSPC or usage.free > min(2 * 1024 * 1024, usage.total // 100):
            raise AssertionError("The bounded filesystem did not reach the predeclared near-full condition.")

        executable.parent.mkdir(mode=0o700, parents=True)
        shutil.copy2(fixture_binary, executable)
        import plistlib as _plistlib
        with (fixture / "Contents/Info.plist").open("wb") as output:
            _plistlib.dump({"CFBundleIdentifier": bundle, "CFBundleExecutable": "macos-driver-fixture",
                            "CFBundleName": "DriverFixture", "CFBundlePackageType": "APPL"}, output)
        subprocess.run(["open", "-n", "-a", str(fixture), "--env",
                        f"MACOS_DRIVER_STATE_DIR={state}"], check=True, timeout=20)
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            apps = owned_apps()
            if len(apps) == 1:
                app_pid = apps[0]["pid"]
                break
            time.sleep(.2)
        if app_pid is None:
            raise Blocked("The owned fixture app did not launch in the current GUI session.")

        before = artifact_rows(BINARY, env)
        successful = []
        attempts = []
        failed_output = None
        failure_message = None
        max_attempts = 8
        for index in range(max_attempts):
            output = mountpoint / "captures" / f"capacity-{index:02d}.png"
            capture_error = None
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                try:
                    receipt = request(BINARY, env, "capture.screenshot", {
                        "bundle_id": bundle, "pid": app_pid, "window_title": "macOS Driver Fixture",
                        "output_path": str(output)})["result"]
                    capture_error = None
                    retained_copy = retained_captures / f"capacity-{index:02d}.png"
                    shutil.copy2(output, retained_copy)
                    successful.append({"path": str(output), "retained_copy": str(retained_copy),
                                       "artifact_id": receipt["artifact_id"], "sha256": receipt["sha256"],
                                       "bytes": output.stat().st_size,
                                       "file_hash_matches_receipt": hashlib.sha256(output.read_bytes()).hexdigest() == receipt["sha256"],
                                       "retained_copy_hash_matches": hashlib.sha256(retained_copy.read_bytes()).hexdigest() == receipt["sha256"]})
                    attempts.append({"index": index, "verdict": "capture_succeeded", "bytes": output.stat().st_size})
                    break
                except AssertionError as error:
                    capture_error = getattr(error, "code", None)
                    response_message = str(error)[:1200]
                    request_log = run_dir / "requests.jsonl"
                    if request_log.exists():
                        for line in reversed(request_log.read_text().splitlines()):
                            try:
                                event = json.loads(line)
                                if event.get("request", {}).get("operation") != "capture.screenshot":
                                    continue
                                response_result = json.loads(event.get("stdout", "{}")).get("result", {})
                                response_message = str(response_result.get("message", response_message))[:1200]
                                break
                            except (ValueError, TypeError):
                                continue
                    if capture_error in {"TARGET_LOST", "AMBIGUOUS_TARGET"}:
                        time.sleep(.2)
                        continue
                    if capture_error in {"CAPTURE_UNAVAILABLE", "ACCESSIBILITY_PERMISSION_REQUIRED"}:
                        raise Blocked(f"The screenshot permission/session precondition was unavailable: {capture_error}.") from None
                    attempts.append({"index": index, "verdict": "capture_failed", "error_code": capture_error})
                    failed_output = output
                    failure_message = response_message
                    break
            if failed_output is not None:
                break
            if capture_error in {"TARGET_LOST", "AMBIGUOUS_TARGET"}:
                raise Blocked(f"The owned fixture window did not resolve before the deadline: {capture_error}.")

        after = artifact_rows(BINARY, env)
        actual_ids = {row.get("artifact_id") for row in after}
        expected_ids = {row["artifact_id"] for row in successful} | {row.get("artifact_id") for row in before}
        result["capture_attempt"] = {
            "attempts": attempts,
            "successful_captures_before_full_failure": successful,
            "error_code": attempts[-1].get("error_code") if attempts else None,
            "error_message": failure_message,
            "expected_error_code": "CAPTURE_WRITE_FAILED",
            "output_parent_exists": (failed_output.parent.is_dir() if failed_output else False),
            "output_parent_realpath": os.path.realpath(failed_output.parent) if failed_output else None,
            "output_parent_is_symlink": failed_output.parent.is_symlink() if failed_output else None,
            "failed_output_exists": failed_output.exists() if failed_output else None,
            "manifest_contains_only_prior_and_successful_artifacts": actual_ids == expected_ids,
            "artifact_rows_before": len(before),
            "artifact_rows_after": len(after),
            "attempt_limit": max_attempts,
        }
        if (not attempts or attempts[-1].get("error_code") != "CAPTURE_WRITE_FAILED"
                or failed_output is None or failed_output.exists()
                or not result["capture_attempt"]["manifest_contains_only_prior_and_successful_artifacts"]
                or not all(row["file_hash_matches_receipt"] and row["retained_copy_hash_matches"] for row in successful)):
            raise AssertionError("Full-volume capture did not fail atomically without publishing a false artifact receipt.")
        result["verdict"] = "pass"
    except Blocked as error:
        result["verdict"] = "blocked"
        result["reason"] = str(error)
    except Exception as error:
        result["verdict"] = "fail"
        result["failure"] = {"error_class": type(error).__name__, "message": str(error)[:1000]}
    finally:
        try:
            for app in owned_apps():
                try:
                    os.kill(app["pid"], signal.SIGTERM)
                except ProcessLookupError:
                    pass
            deadline = time.monotonic() + 5
            while owned_apps() and time.monotonic() < deadline:
                time.sleep(.1)
            cleanup["fixture_terminated"] = not owned_apps()
        except Exception as error:
            cleanup["fixture_cleanup_error"] = type(error).__name__
        if attached_volume:
            detach_target = device or str(mountpoint)
            try:
                run([hdiutil, "detach", detach_target], timeout=60)
                cleanup["volume_detached"] = True
            except Blocked as error:
                cleanup["detach_error"] = str(error)
                try:
                    run([hdiutil, "detach", "-force", detach_target], timeout=60)
                    cleanup["volume_detached"] = True
                except Blocked as force_error:
                    cleanup["force_detach_error"] = str(force_error)
        cleanup["image_removed"] = False
        if image.exists() and cleanup["volume_detached"]:
            image.unlink(missing_ok=True)
            cleanup["image_removed"] = not image.exists()
        elif not image.exists():
            cleanup["image_removed"] = True
        if cleanup["volume_detached"]:
            try:
                mountpoint.rmdir()
                cleanup["mountpoint_removed"] = True
            except OSError:
                cleanup["mountpoint_removed"] = False
        else:
            cleanup["mountpoint_preserved_for_manual_detach"] = str(mountpoint)
        shutil.rmtree(temp_root, ignore_errors=True)
        cleanup["temporary_root_removed"] = not temp_root.exists()
        unchanged = all(hashlib.sha256(path.read_bytes()).hexdigest() == digest
                        for path in source_paths for digest in [input_hashes[str(path.relative_to(Path(__file__).resolve().parents[1]))]])
        result["inputs_unchanged"] = unchanged
        cleanup["complete"] = (cleanup["fixture_terminated"] and cleanup["volume_detached"]
                                and cleanup["image_removed"] and cleanup["mountpoint_removed"]
                                and cleanup.get("temporary_root_removed", False))
        if not unchanged or not cleanup["complete"]:
            result["verdict"] = "fail"

    (run_dir / "report.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-dir", type=Path, required=True)
    parser.add_argument("--size-mib", type=int, default=128)
    args = parser.parse_args()
    try:
        result = qualify(args.run_dir.resolve(), args.size_mib)
    except (Blocked, ValueError) as error:
        print(json.dumps({"verdict": "blocked", "reason": str(error)}))
        return 2
    print(json.dumps({"verdict": result["verdict"], "report": str(args.run_dir.resolve() / "report.json")}))
    return 0 if result["verdict"] == "pass" else 2 if result["verdict"] == "blocked" else 1


if __name__ == "__main__":
    raise SystemExit(main())
