#!/usr/bin/env python3
"""udp_echo.py - temporary UDP echo responder for testing the media path.

Run it ON the teleop server, on the media port, while no client is streaming
(the CloudXR runtime owns that port during a stream, and a detached CloudXR
service owns it all the time). Then run
`net_probe.py --host <public-address> --udp-echo` from the headset's network.

    python3 udp_echo.py                 # udp/47998, exits after 120 s
    python3 udp_echo.py --port 47998 --seconds 300

It answers each datagram with the same bytes, prints who it heard from, and
exits on its own. It needs only the Python standard library and no root.
If the port is busy, a client is streaming or a detached CloudXR service is
running. Watch real traffic instead with:  sudo tcpdump -ni any udp port 47998 -c 10
"""

from __future__ import annotations

import argparse
import errno
import socket
import sys
import time


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=47998)
    parser.add_argument("--bind", default="0.0.0.0")
    parser.add_argument("--seconds", type=float, default=120.0, help="exit after this long (default 120)")
    args = parser.parse_args()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind((args.bind, args.port))
    except OSError as exc:
        if exc.errno == errno.EADDRINUSE:
            print(f"udp/{args.port} is in use: a client is streaming or a CloudXR service holds the port. Use "
                  f"'sudo tcpdump -ni any udp port {args.port} -c 10' to watch a real connection attempt instead.")
            return 2
        print(f"cannot bind udp/{args.port}: {exc}")
        return 2

    print(f"echoing on udp/{args.port} for {args.seconds:.0f} s; now run net_probe.py --udp-echo from the headset's network")
    deadline = time.monotonic() + args.seconds
    seen: dict[str, int] = {}
    sock.settimeout(1.0)
    try:
        while time.monotonic() < deadline:
            try:
                data, peer = sock.recvfrom(2048)
            except socket.timeout:
                continue
            sock.sendto(data, peer)
            if peer[0] not in seen:
                print(f"first datagram from {peer[0]}")
            seen[peer[0]] = seen.get(peer[0], 0) + 1
    except KeyboardInterrupt:
        pass
    finally:
        sock.close()

    if seen:
        for host, count in seen.items():
            print(f"{host}: {count} datagram(s) echoed")
        print("UDP reaches this server from the networks listed above.")
        return 0
    print(f"no datagrams arrived on udp/{args.port}. If the probe ran, the cloud firewall or the client network drops UDP.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
