#!/usr/bin/env python3
"""Run the repository's native macOS driver without shell interpolation."""
from __future__ import annotations

import os
import hashlib
import json
import platform
import subprocess
import sys
from pathlib import Path


def runtime_root() -> Path | None:
    configured = os.environ.get("MACOS_DRIVER_ROOT")
    if configured:
        root = Path(configured).expanduser()
        if root.is_absolute() and (root / "runtime/macos-driver/Package.swift").is_file():
            return root
        return None

    this_file = Path(__file__).resolve()
    for candidate in this_file.parents:
        if (candidate / "runtime/macos-driver/Package.swift").is_file():
            return candidate
    return None


def verify_binary(binary: Path) -> None:
    """Read-only handshake before forwarding any request; stdout remains the result only."""
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    expected = os.environ.get("MACOS_DRIVER_BINARY_SHA256")
    if expected and digest != expected:
        raise ValueError("MACOS_DRIVER_BINARY_SHA256 does not match the selected executable.")
    result = subprocess.run([str(binary), "binary-info"], capture_output=True, text=True,
                            timeout=5, check=False)
    if result.returncode or len(result.stdout) > 16384:
        raise ValueError("Runtime binary identity handshake failed; rebuild the current runtime.")
    try:
        envelope = json.loads(result.stdout)
        identity = envelope["result"]
        if (envelope["schema"] != "macos.driver.binary_identity" or envelope["schema_version"] != 1
                or identity["build_version"] != "0.1.0"
                or identity["native_request_schema_version"] != "2"
                or identity["native_protocol_version"] != "1"
                or identity["executable_sha256"] != digest):
            raise ValueError("Runtime executable/version identity mismatch.")
    except (KeyError, TypeError, json.JSONDecodeError) as error:
        raise ValueError("Malformed runtime binary identity response.") from error


def forward(binary: Path, arguments: list[str]) -> int:
    try:
        verify_binary(binary)
        return subprocess.run([str(binary), *arguments], check=False).returncode
    except (ValueError, OSError, subprocess.TimeoutExpired) as error:
        print(str(error), file=sys.stderr)
        return 2


def select_binary() -> tuple[Path | None, str]:
    """Return the runtime to use, or None and the reason there is none."""
    if platform.system() != "Darwin":
        return None, "macos-driver requires macOS."

    configured_binary = os.environ.get("MACOS_DRIVER_BINARY")
    if configured_binary:
        binary = Path(configured_binary).expanduser()
        if not binary.is_absolute() or not binary.is_file() or not os.access(binary, os.X_OK):
            return None, "MACOS_DRIVER_BINARY must name an absolute executable file."
        return binary, ""

    root = runtime_root()
    if root is None:
        return None, "Runtime sources are unavailable. Set MACOS_DRIVER_ROOT to the Puppet Master checkout."

    package = root / "runtime/macos-driver"
    binaries = [
        package / ".build/release/macos-driver",
        package / ".build/debug/macos-driver",
    ]
    # A stale release build must not hide a more recent debug implementation.
    candidates = [path for path in binaries if path.is_file() and os.access(path, os.X_OK)]
    binary = max(candidates, key=lambda path: path.stat().st_mtime_ns, default=None)
    if binary is None:
        return None, f"macos-driver is not built. Run: swift build --package-path {package} -c release"

    inputs = [package / "Package.swift", * (package / "Sources").rglob("*.swift"),
              * (package / "Schemas").glob("*.json")]
    if any(path.stat().st_mtime_ns > binary.stat().st_mtime_ns for path in inputs):
        return None, "Runtime binary predates current sources/schema; rebuild before forwarding requests."
    return binary, ""


def main() -> int:
    binary, problem = select_binary()
    if binary is None:
        print(problem, file=sys.stderr)
        return 2
    return forward(binary, sys.argv[1:])


if __name__ == "__main__":
    raise SystemExit(main())
