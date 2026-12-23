#!/usr/bin/env python3
"""Bounded owned-process fixture for CPU, memory, file and loopback workload sampling."""

from __future__ import annotations

import argparse
import json
import os
import socket
import tempfile
import time
from pathlib import Path


def run(mode: str, duration: float, output: Path | None = None, port: int | None = None) -> dict[str, object]:
    start = time.monotonic()
    operations = 0
    allocation: bytearray | None = None
    temp_path: Path | None = None
    if mode == "memory":
        allocation = bytearray(16 * 1024 * 1024)
        for offset in range(0, len(allocation), 4096):
            allocation[offset] = (offset // 4096) % 256
    elif mode == "file":
        handle = tempfile.NamedTemporaryFile(prefix="macos-driver-worker-", dir=output, delete=False)
        temp_path = Path(handle.name)
        with handle:
            handle.write(os.urandom(1024 * 1024))
            handle.flush()
            os.fsync(handle.fileno())
    elif mode == "network" and port is None:
        raise ValueError("network mode requires a loopback port")

    while time.monotonic() - start < duration:
        if mode == "cpu":
            operations += sum(i * i for i in range(500))
        elif mode == "network":
            with socket.create_connection(("127.0.0.1", int(port)), timeout=1) as client:
                client.sendall(b"fixture-ping")
                client.recv(64)
            operations += 1
        else:
            operations += 1
            time.sleep(0.02)
    if temp_path:
        temp_path.unlink(missing_ok=True)
    return {"mode": mode, "duration_seconds": round(time.monotonic() - start, 4),
            "operations": operations, "pid": os.getpid(), "temporary_file_removed": temp_path is None or not temp_path.exists()}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["idle", "cpu", "memory", "file", "network"], required=True)
    parser.add_argument("--duration", type=float, default=2.0)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--port", type=int)
    args = parser.parse_args()
    if not 0.1 <= args.duration <= 60:
        parser.error("duration must be between 0.1 and 60 seconds")
    result = run(args.mode, args.duration, args.output_dir, args.port)
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
