#!/usr/bin/env python3
"""net_probe.py - can a client on THIS network reach an Isaac Lab XR teleop server?

Run it on a laptop that sits on the same network as the headset (same Wi-Fi,
same VPN state). It needs only the Python standard library.

    python3 net_probe.py --host 203.0.113.10
    python3 net_probe.py --host 203.0.113.10 --udp-echo      # needs udp_echo.py on the server
    python3 net_probe.py --host 203.0.113.10 --avp           # Apple Vision Pro signaling port too

What it checks:
  1. TCP connect time to the WSS proxy port (a stand-in for ping, because cloud
     firewalls usually drop ICMP).
  2. TLS handshake on that port, then the two pages a web client needs from it:
     the certificate page and the hosted web client.
  3. With --udp-echo: whether UDP datagrams reach the server's media port and
     come back. This is the check that separates "server is broken" from "the
     network between headset and server drops UDP".

A web client needs tcp/48322 and udp/47998 from outside. The runtime's own
signaling port (tcp/49100) sits behind the proxy; it is probed for information
only and never fails the run.

Exit code 0 when every requested check passed, 1 otherwise.
"""

from __future__ import annotations

import argparse
import http.client
import os
import socket
import ssl
import statistics
import sys
import time

WEB_TCP_PORTS = [48322]
INFO_TCP_PORTS = [49100]
AVP_TCP_PORTS = [48010]


def tcp_rtt(host: str, port: int, timeout: float, tries: int) -> tuple[list[float], str]:
    """Return (connect times in ms, error text for the last failure)."""
    times: list[float] = []
    error = ""
    for _ in range(tries):
        start = time.perf_counter()
        try:
            with socket.create_connection((host, port), timeout=timeout):
                times.append((time.perf_counter() - start) * 1000.0)
        except OSError as exc:  # refused, timed out, unreachable
            error = type(exc).__name__ if not str(exc) else str(exc)
        time.sleep(0.05)
    return times, error


def tls_summary(host: str, port: int, timeout: float) -> tuple[bool, str]:
    """Handshake without verification (the server uses a self-signed certificate)."""
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    try:
        with socket.create_connection((host, port), timeout=timeout) as raw:
            with ctx.wrap_socket(raw, server_hostname=host) as tls:
                der = tls.getpeercert(binary_form=True)
                size = len(der) if der else 0
                return True, f"{tls.version()}, certificate of {size} bytes presented"
    except (OSError, ssl.SSLError) as exc:
        return False, str(exc) or type(exc).__name__


def https_get(host: str, port: int, path: str, timeout: float) -> tuple[int, int]:
    """Return (HTTP status, body length); status 0 means the request failed."""
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    conn = http.client.HTTPSConnection(host, port, timeout=timeout, context=ctx)
    try:
        conn.request("GET", path, headers={"User-Agent": "xr-teleop-doctor"})
        response = conn.getresponse()
        return response.status, len(response.read())
    except (OSError, ssl.SSLError, http.client.HTTPException):
        return 0, 0
    finally:
        conn.close()


def udp_echo(host: str, port: int, timeout: float, count: int) -> tuple[int, list[float]]:
    """Send datagrams and count the ones echoed back by udp_echo.py."""
    received = 0
    times: list[float] = []
    family = socket.AF_INET6 if ":" in host else socket.AF_INET
    with socket.socket(family, socket.SOCK_DGRAM) as sock:
        sock.settimeout(timeout)
        for i in range(count):
            payload = b"xr-teleop-doctor " + str(i).encode() + b" " + os.urandom(8).hex().encode()
            start = time.perf_counter()
            try:
                sock.sendto(payload, (host, port))
                data, _ = sock.recvfrom(2048)
            except OSError:
                continue
            if data == payload:
                received += 1
                times.append((time.perf_counter() - start) * 1000.0)
    return received, times


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--host", required=True, help="public address of the teleop server")
    parser.add_argument("--avp", action="store_true", help="also probe the Apple Vision Pro signaling port")
    parser.add_argument("--tcp-ports", type=int, nargs="*", help="override the TCP ports to probe")
    parser.add_argument("--udp-echo", action="store_true", help="probe UDP against udp_echo.py running on the server")
    parser.add_argument("--udp-port", type=int, default=47998, help="UDP media port (default 47998)")
    parser.add_argument("--tls-port", type=int, default=48322, help="WSS proxy port (default 48322)")
    parser.add_argument("--timeout", type=float, default=3.0)
    parser.add_argument("--tries", type=int, default=5)
    args = parser.parse_args()

    ports = args.tcp_ports if args.tcp_ports else WEB_TCP_PORTS + (AVP_TCP_PORTS if args.avp else [])
    failed = False

    print(f"== TCP reachability to {args.host}")
    for port in ports:
        times, error = tcp_rtt(args.host, port, args.timeout, args.tries)
        if times:
            print(f"OK    tcp/{port}: {len(times)}/{args.tries} connects, median {statistics.median(times):.0f} ms")
        else:
            failed = True
            if "refused" in error.lower():
                hint = ("The server answered and refused: the firewalls let this port through, "
                        "but nothing is listening. Start the teleop application or the CloudXR service")
            else:
                hint = ("No answer. Either a firewall drops it (check the cloud firewall AND the host "
                        "firewall) or nothing is listening: on some clouds a closed port also times out "
                        "instead of refusing, so check the server snapshot before blaming the firewall")
            print(f"FAIL  tcp/{port}: no connection ({error}). {hint}")
    if not args.tcp_ports:
        for port in INFO_TCP_PORTS:
            times, _ = tcp_rtt(args.host, port, args.timeout, 2)
            state = "reachable" if times else "not reachable from here"
            print(f"INFO  tcp/{port} (runtime signaling) is {state}. Web clients do not need it: "
                  f"they sign in through the proxy on tcp/{WEB_TCP_PORTS[0]}")

    print(f"\n== TLS and pages on tcp/{args.tls_port}")
    good, text = tls_summary(args.host, args.tls_port, args.timeout)
    if good:
        print(f"OK    {text}")
        status, size = https_get(args.host, args.tls_port, "/", args.timeout + 5)
        if status == 200:
            print(f"OK    certificate page answers. Open https://{args.host}:{args.tls_port}/ in the headset "
                  "browser and accept the self-signed certificate once")
        else:
            failed = True
            print(f"FAIL  certificate page returned HTTP {status or 'no answer'}")
        status, size = https_get(args.host, args.tls_port, "/client/", args.timeout + 5)
        if status == 200 and size > 1000:
            print(f"OK    hosted web client answers at https://{args.host}:{args.tls_port}/client/")
            print(f"INFO  cloud server? If connect fails with error 0xC0F22226, use "
                  f"https://{args.host}:{args.tls_port}/client/?serverIP={args.host}"
                  f"&mediaAddress={args.host}&mediaPort={args.udp_port}")
        else:
            print(f"WARN  no hosted web client at /client/ (HTTP {status or 'no answer'}): "
                  "use the web client NVIDIA publishes for your Isaac Capture release instead")
    else:
        failed = True
        print(f"FAIL  TLS handshake failed: {text}")

    if args.udp_echo:
        print(f"\n== UDP echo on udp/{args.udp_port}")
        received, times = udp_echo(args.host, args.udp_port, args.timeout, args.tries)
        if received == args.tries:
            print(f"OK    {received}/{args.tries} datagrams echoed, median {statistics.median(times):.0f} ms. "
                  "UDP passes between this network and the server")
        elif received:
            print(f"WARN  {received}/{args.tries} datagrams echoed: UDP passes but is lossy")
        else:
            failed = True
            print(f"FAIL  0/{args.tries} datagrams echoed. Either udp_echo.py is not running on the server, "
                  f"the cloud firewall does not allow inbound udp/{args.udp_port}, or this network blocks "
                  "outbound UDP (common on corporate and guest Wi-Fi and some VPNs)")
    else:
        print("\nINFO  UDP not probed. A media stream needs UDP; rerun with --udp-echo while udp_echo.py "
              "runs on the server (no client streaming at that moment) to test it")

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
