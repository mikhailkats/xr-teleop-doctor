# What was reproduced, and how

Every note here was produced on one live cloud server on 2026-12-14. Nothing is carried over from
older releases.

**Stack.** Isaac Lab `main` at commit `c208a4dd` (2026-12-13), installed with
`uv sync --python 3.12 --locked --extra ovxr`: Isaac Capture 1.7.135, CloudXR runtime 6.4.1,
OVXR 0.2.0, OVRTX 0.7.0, OVPhysX 0.8.1. No Isaac Sim. Launch command:

```bash
uv run --extra ovxr isaaclab teleop run --task IsaacContrib-PickPlace-Locomanipulation-G1-Abs \
    --device cpu physics=ovphysx --ovxr
```

**Server.** AWS g6e.2xlarge: one L40S (48 GB), 8 vCPU (4 physical cores), 60 GiB RAM, driver
595.84, Ubuntu. Public address translated to a private one, as on any cloud instance. Security
group open for tcp/48322, tcp/49100 and udp/47998; no host firewall.

**Client.** NVIDIA's Isaac Teleop web client 1.7 served by the server itself at
`https://<address>:48322/client/`, in desktop Chrome, where it emulates a Quest 3 (IWER). The
client was about 50-110 ms away from the server by TCP connect time. No physical headset was used:
controller poses and the WebRTC path are real, the optics are not.

**Method.** Start healthy, break one thing, record what the client says and what each log shows,
restore, confirm the stream comes back.

## 1. Default install on a cloud instance: no video for remote clients

Client enters XR, shows "Connecting", then about 16 s later:

> The browser sent WebRTC connectivity checks but received no response from the server. Check
> first: allow and forward the configured UDP media port (47998 by default). Then verify the
> advertised server address is reachable by the client. Finally, check NAT, VPN, and LAN isolation
> or configure TURN when a direct path is unavailable. (Error code: 0xC0F22226)

Proxy log (`wss.<time>.log`, written immediately):

```
Proxying ('<client>', 54872) -> ws://localhost:49100/sign_in?peer_id=...&version=2&peer_role=1
backend->client ... "candidate:... 1 udp ... 127.0.0.1 47998 typ host"
backend->client ... "candidate:... 1 udp ... 172.17.0.1 47998 typ host"
backend->client ... "candidate:... 1 udp ... <private address> 47998 typ host"
backend->client text (8 chars): {"hb":1}        (repeats every 2 s)
Connection closed: /sign_in?peer_id=...            (about 16 s after the sign-in)
```

The runtime offers the addresses of its own interfaces, including Docker bridges, and none of them
is reachable from the internet. The UDP port was open the whole time: a UDP echo test on the same
port passed 5 of 5 a few minutes earlier.

Runtime log (`cxr_server.<time>.log`, appeared minutes later):

```
Client connecting to signaling channel (code: 220)
Client connection (code: 207)
Client diconnected from signaling channel (code: 202)
ERROR [streamDisconnected] Stream 'custom_message' was already disconnected!
Client connection RTSP teardown success (code: 217)
```

A successful attempt reads `220, 207, 215`, then `Client connected to signaling channel (code: 200)`.

**Two fixes, both confirmed.**

- Client side: add `&mediaAddress=<public address>&mediaPort=47998` to the web client URL. The
  stream started within a second: `Stream started with codec(s): AV1`, `Session state: Connected`,
  `Received server info: 6.4.1`.
- Server side: `NV_CXR_ENDPOINT_IP=<public address>` and `NV_CXR_MEDIA_PORT=47998` in an env file
  passed with `--cloudxr_env`. The proxy log then lists a fifth candidate with the public address,
  and a client with a plain URL connects.

`NV_CXR_ENDPOINT_IP` alone is not enough. The runtime logs
`Using public endpoint: <address> with fixed media port 0`, offers the same four private
candidates, and the client fails as before.

## 2. What a successful connect looks like in the proxy log

```
Proxying (...) -> ws://localhost:49100/sign_in?peer_id=peer-X&version=2&peer_role=1
... offer, answer, candidates ...
client->backend closed: code=4001
Connection closed: /sign_in?peer_id=peer-X...
Proxying (...) -> ws://localhost:49100/sign_in?peer_id=peer-X&version=2&peer_role=1&reconnect=1
client->backend binary (13561 bytes)                (every 5 s while streaming)
```

Once media is up, the client closes the first signaling socket and signs in again with
`reconnect=1`. `server_check.sh` counts those to tell opened streams from attempts. Five
successful and about ten failed attempts all fit this pattern.

## 3. UDP cut in the middle of a session

Inbound udp/47998 was dropped on the server while a client was streaming. After about 13 s:

> An unexpected streaming error occurred. Retry once. If it repeats, capture this error code, the
> browser console, and the CloudXR Runtime log before reporting it. (code: 0xF22202)

The client then retried three times (its default), each ending in 0xC0F22226 after 16 s, and
stopped. Runtime log, later: `InputStream: nvstPushStreamData() failed: NVST_R_INVALID_OPERATION`,
`VideoStream: nvstPushStreamData() failed: NVST_R_BUSY`, then the disconnect sequence. After the
drop rule was removed, pressing Connect in the same page (no reload) restored the stream in under
a second.

## 4. Wrong device profile

Application started with `--cloudxr_env avp`, web client connecting:

> An unexpected streaming error occurred. ... (Error code: 0xF22300)

The runtime starts with `deviceProfile: auto-native`, `backendMode: nvst-native` and listens on
tcp/48010; nothing listens on 49100. The proxy still serves the certificate page and the client,
so everything looks reachable. Proxy log:

```
[WARNING] No CloudXR runtime at ws://localhost:49100 (connection refused) for path /sign_in?...
```

## 5. Application killed during a session

`kill -9` on the application while a client was streaming. The embedded runtime died with it, all
three ports closed, GPU memory dropped from about 9 GB to under 1 GB. The client showed
"Reconnecting" and then:

> The signaling WebSocket connection timed out. Check first: confirm the proxy or CloudXR Runtime
> is listening at the configured address and port. ... (0xC0F22213)

`~/.cloudxr/run` kept `cloudxr.pid`, `ipc_cloudxr` and `runtime_started`. They did not block the
next start.

## 6. A runtime is already serving

With a detached service running (`python -m isaaccapture.cloudxr.service start`), starting the
application with `--ovxr` failed after about 20 s:

```
RuntimeError: A CloudXR runtime is already serving ~/.cloudxr/run, so run_embedded cannot own one.
  To own the runtime here, stop the running service first:
    python -m isaaccapture.cloudxr.service stop
```

After `service stop` the application started normally. The detached service also holds udp/47998
from the moment it starts, so the UDP echo test cannot run beside it.

## 7. Only two ports are needed from outside

With tcp/49100 dropped for everything except loopback, a web client still connected and streamed.
The proxy on 48322 forwards sign-ins to 49100 on the same machine. NVIDIA's guide lists 49100 for
web clients as well; opening it is harmless, not opening it did not break anything here.

## 8. A closed port can look like a firewalled port

With no application running and the security group open, TCP connects to 48322 and 49100 from
outside timed out instead of being refused. With a temporary listener on the same ports they
connected in under 250 ms. So "timed out" from the probe means either a firewall or nothing
listening; the server snapshot separates the two.

## 9. Start-up times

| | Time to `WSS proxy listening on port 48322` |
|---|---|
| First start after the instance booted | about 6 minutes (`OVXR renderer ready after 264 s`) |
| Restart on the same boot | 21 s (`OVXR renderer ready after 1 s`) |

Until that line the proxy port is closed and the client has nothing to reach.

## 10. A second client

With one emulator connected, a second page pressed Connect. Its sign-in reached the proxy and
never opened a stream; the first client kept streaming with no error. Tested once, with two tabs
of the same browser.

## 11. A four-core instance

NVIDIA's capability check on this machine:

```
[WARN] CPU single-thread   0.72 of reference (need >= 0.80)
[WARN] CPU physical cores  4 (need >= 8)
  ok   GPU memory 48 GB, GPU compute 8.9, driver 595.84, system memory 61 GiB
```

The web client repeated it after connecting ("Workstation below recommended spec. Teleoperation
may run below the 45 FPS target"). Its performance panel read Streaming FPS 54-56 and
Pose-to-Render 118-136 ms with the humanoid standing idle. That is one scene, one emulated client
and no manipulation; treat it as an order of magnitude, not a benchmark.

## Not tested

- A physical Quest, Pico or Apple Vision Pro. Vision Pro rows come from NVIDIA's documentation.
- Home Wi-Fi conditions: packet loss, guest networks, VPNs, carrier-grade NAT on the operator side.
- A TURN relay, which the client's error text suggests when no direct path exists.
- A STUN server on the runtime, which NVIDIA's CloudXR SDK network setup page gives as the route
  for cloud deployments (https://docs.nvidia.com/cloudxr-sdk/latest/requirement/network_setup.html). We used a fixed public endpoint instead.
- Why the client-side `mediaAddress` parameter worked while the runtime had ICE enabled, when the
  same page says it needs ICE disabled.
- Recording (`isaaclab teleop record`), Docker installs, multi-GPU hosts.
- Any release other than the one listed at the top.
