#!/usr/bin/env python3
"""Loopback-only bounded echo peer for the resource worker's network phase."""

from __future__ import annotations

import argparse
import socketserver


class EchoHandler(socketserver.BaseRequestHandler):
    def handle(self) -> None:
        data = self.request.recv(4096)
        if data:
            self.request.sendall(data)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    with socketserver.ThreadingTCPServer(("127.0.0.1", args.port), EchoHandler) as server:
        server.daemon_threads = True
        print(server.server_address[1], flush=True)
        server.serve_forever(poll_interval=0.1)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
