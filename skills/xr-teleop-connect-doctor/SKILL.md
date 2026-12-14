---
name: xr-teleop-connect-doctor
description: >
  Diagnose a VR headset that will not connect to, or shows nothing from, an NVIDIA Isaac Lab
  teleoperation session (Isaac Capture, formerly Isaac Teleop, with the CloudXR runtime and the
  OVXR path) running on a remote or cloud GPU. Use when a Meta Quest 3, Pico 4 Ultra, Apple Vision
  Pro or the desktop browser emulator fails after "connecting", reports WebRTC connectivity checks
  with no response, shows error 0xC0F22226, 0xC0F22213, 0xF22202 or 0xF22300, cannot open the
  certificate page, gets a black screen, or drops mid-session; when someone asks which ports
  CloudXR needs on AWS, Brev or another cloud, or how to set the public address of a server behind
  NAT; or when a teleop server "says ready" but the operator sees nothing. Works from evidence: a
  read-only server snapshot, a network probe from the headset's side, and a table of symptom, log
  signature, cause and fix, each reproduced on a live cloud server.
  Not for installing Isaac Lab (use NVIDIA's own install skills and docs for that).
license: MIT
compatibility: >
  Needs ssh access to the Linux GPU server and Python 3.8+ on a machine on the headset's network.
  Scripts are read-only and use only bash and the Python standard library.
metadata:
  version: "0.2.1"
  verified-live: "2026-12-14: Isaac Lab main (c208a4dd), Isaac Capture 1.7.135, CloudXR runtime 6.4.1, OVXR 0.2.0, AWS L40S, Ubuntu, NVIDIA web client 1.7 with Quest 3 emulation"
---

# XR teleop connection doctor

A headset session to a cloud GPU crosses five things that fail independently: the teleop
application, the CloudXR runtime, the WSS proxy, the cloud firewall and address translation, and
the operator's own network. Most lost hours come from fixing the wrong one. This skill finds which
one is broken before anything is restarted.

Scope: the current stack only. Isaac Lab `main` from December 2026 on, where
`isaaclab teleop run ... --ovxr` starts the application, the CloudXR runtime and the WSS proxy in
one process tree, and no Isaac Sim install is involved. The older Kit XR path (`--xr`) was removed
from `main` and is not covered. Every row tagged **[live]** below was reproduced on the versions in
the front matter; **[docs]** rows come from NVIDIA's documentation for the same release.

It does not install anything. To prepare a fresh cloud box for its first headset session, use the
companion skill `xr-teleop-cloud-preflight`.

## Rules while diagnosing

1. **Look before you restart.** A restart destroys the evidence and kicks out a connected operator.
   Ask before restarting anything while someone is in the headset.
2. **The proxy log is live, the runtime log is late.** `~/.cloudxr/logs/wss.<time>.log` is written
   as things happen. `cxr_server.<time>.log` is written in blocks and can lag a session by minutes.
   Read the proxy log first.
3. **A media failure is not a server failure.** If sign-ins reach the proxy and no stream opens,
   restarting the server changes nothing. The cause is an address or a UDP path.
4. **Stop processes by PID, not by pattern.** Over ssh, `pkill -f <pattern>` also matches the ssh
   command that carries the pattern and kills your own session. List with `pgrep -af`, then
   `kill -INT <pid>`.
5. **Read logs as the user that runs the application.** CloudXR state lives in that user's
   `~/.cloudxr`. Run as another user and you read an older run, or nothing.

## Step 1 - Pin down three facts

- **Which client.** Quest or Pico browser and the desktop emulator are web clients: from outside
  they need tcp/48322 and udp/47998. Apple Vision Pro uses a native app, another device profile and
  other ports (tcp/48010, tcp/48322, udp 47998-48000, 48002, 48005, 48008, 48012).
- **What the client says.** The web client prints an error code and a sentence. Get both; the code
  maps almost one-to-one to a cause (Step 4).
- **Where the server is.** Same network as the headset, or a cloud instance with a public address
  that is translated to a private one. The second case needs one extra setting that the default
  install does not have.

## Step 2 - Take the server snapshot

Run the read-only check on the GPU server, as the user that runs the application. Nothing needs to
be copied there:

```bash
ssh <user>@<server> 'bash -s' < scripts/server_check.sh
```

Each `FAIL` and `WARN` line names its own next step. The sections that decide most cases:

- **Runtime configuration**: device profile, signaling port, `endpointIP`, `mediaPort`.
- **Addresses the client is told to use**: the media addresses the runtime offered to the last
  client, read from the proxy log. Only private addresses on a cloud instance is the most common
  reason a remote headset never gets video.
- **Connection attempts**: how many sign-ins reached the runtime and how many opened a stream.

NVIDIA's own status command adds the client URL and log paths. Run it in the application's Python
environment, from the Isaac Lab checkout:

```bash
uv run --no-sync python -m isaaccapture.cloudxr.service status
```

## Step 3 - Probe from the headset's side

Run this on a laptop on the same network as the affected headset, with the same VPN state. If one
remote operator fails and others do not, the probe has to run from that operator's network:

```bash
python3 scripts/net_probe.py --host <server-public-address>
```

It checks tcp/48322, the certificate page and the hosted web client. On some clouds a port with
nothing listening times out exactly like a firewalled port, so a timeout alone does not tell them
apart; the server snapshot does **[live]**.

The media stream is UDP, and TCP success says nothing about it. To test UDP end to end, run
`python3 scripts/udp_echo.py` on the server while no client is streaming, then
`net_probe.py --host <address> --udp-echo` from the headset's network. The web client also has a
built-in pre-stream network test: add `&streamTestMode=warn` to its URL.

To try the whole connect path without a headset, open the web client in desktop Chrome. It loads a
Quest 3 emulator by itself: `https://<address>:48322/client/` after accepting the certificate at
`https://<address>:48322/`.

## Step 4 - Match the symptom

| What the operator sees | Evidence on the server | Cause | Fix |
|---|---|---|---|
| "Connecting" for about 16 s, then *"The browser sent WebRTC connectivity checks but received no response from the server"* (0xC0F22226). Every retry the same | Proxy log: sign-in forwarded, heartbeats, `Connection closed` about 16 s later, never a sign-in with `reconnect=1`. Offered media addresses are all private | Cloud instance behind address translation. The runtime offers only the addresses on its own interfaces **[live]** | Server side: `NV_CXR_ENDPOINT_IP=<public address>` and `NV_CXR_MEDIA_PORT=47998` in a custom env file passed with `--cloudxr_env` (see below). Or client side: add `&mediaAddress=<public address>&mediaPort=47998` to the web client URL |
| Same 0xC0F22226, but the public address is already offered | Same proxy signature; snapshot shows a public media address | UDP does not arrive: udp/47998 closed in the cloud firewall, or the operator's network drops UDP **[live]** | Open inbound udp/47998. If it is open, test from the operator's network with the UDP echo; try a phone hotspot |
| Stream was running, then *"An unexpected streaming error occurred"* (0xF22202), retries end in 0xC0F22226 | Application still running; runtime log later shows `nvstPushStreamData() failed` and stream disconnects | The UDP path was cut mid-session **[live]** | Network between operator and server. Nothing to restart on the server; press Connect again once UDP flows |
| *"An unexpected streaming error occurred"* (0xF22300) immediately on connect | Proxy log: `No CloudXR runtime at ws://localhost:49100 (connection refused)`. Runtime config: profile `auto-native`, signaling port 48010 | The application was started with the Apple Vision Pro profile and a web client is connecting **[live]** | Restart the application with `--cloudxr_env cloudxrjs` (the default with `--ovxr`) for Quest, Pico and browsers; `avp` only for Vision Pro |
| "Reconnecting", then *"The signaling WebSocket connection timed out"* (0xC0F22213) | No application process; tcp/48322 not listening | The teleop application exited or was killed. Its embedded runtime goes with it **[live]** | Read the end of the application log, then start it again. Leftover files in `~/.cloudxr/run` are harmless |
| Certificate page: "This site can't be reached" | `net_probe.py` fails on tcp/48322 | Port closed in the cloud or host firewall, or the application is not up yet **[docs]** **[live]** | Open tcp/48322 in both layers; wait for `WSS proxy listening on port 48322` |
| Nothing to connect to for minutes after launch | Application log: `Still preparing the OVXR renderer (N s)` | Cold start. First start after boot took 264 s on an L40S; a restart took 21 s **[live]** | Connect only after `OVXR renderer ready` and `WSS proxy listening` |
| Application exits at startup: `A CloudXR runtime is already serving ~/.cloudxr/run` | A detached CloudXR service is running | One runtime per host; an application started with `--ovxr` wants to own it **[live]** **[docs]** | `python -m isaaccapture.cloudxr.service stop`, then start the application |
| A second viewer presses Connect and nothing happens | Proxy log: a second sign-in that never opens a stream | One runtime streams to one client. The first client is not disturbed **[live]** | Disconnect the first client before another one connects |
| Client warns *"Workstation below recommended spec"*; stream is slower than the headset's refresh rate | Snapshot: fewer than 8 physical CPU cores | CPU, not network: IK and CPU physics are single-thread bound. A 4-core cloud instance streamed 54-56 fps on an idle humanoid scene **[live]** | Run NVIDIA's capability check (preflight skill). Pick an instance with 8 or more physical cores |
| Video but the robot does not follow | Task expects hand tracking and the operator holds controllers, or the reverse | Each task expects one input mode **[docs]** | Check the task's control scheme in NVIDIA's task table |
| Tracking works, no video | Host has several GPUs or runs in a container | GPU index differs between host and container **[docs]** | Set `NV_GPU_INDEX` for the runtime |
| Application log: `XR_ERROR_INSTANCE_LOST in xrPollEvent` | Runtime process is gone | The runtime exited before the application **[docs]** | Restart the application (and the service, if it runs separately) |
| Pico 4 Ultra will not connect after one failed attempt | - | Client state **[docs]** | Refresh the page in the headset browser |

### Lines that look like errors and are not **[live]**

All of these appear in sessions that stream correctly:

- `ERROR [processSystemInfo] Making device configuration` on every successful connect.
- `ERROR [create] Audio capture is currently only supported on Windows platforms`.
- `WARN ... Client connection event unknown '0x0005' (code: 227)`.
- `The GPU with device ID ... is not white-listed` in `cxr_streamsdk.*.log` (seen on an L40S).
- `ERROR [streamDisconnected] Stream '...' was already disconnected!` after an attempt that failed
  for another reason. It is a consequence, not a cause.
- `nvidia-smi` encoder "average FPS" reads 0 during a working stream. Count encoder sessions.

OpenXR error text is hidden by default; set `OXR_NO_PRINTING=false` before launch to see it
**[docs]**.

## The public-address fix in full

Copy the stock web-client profile, add two lines, start the application with it:

```bash
cd <IsaacLab checkout>
cp "$(uv run --no-sync python -c 'from isaaclab_teleop import CLOUDXR_JS_ENV; print(CLOUDXR_JS_ENV)')" ~/cloud-cloudxr.env
printf 'NV_CXR_ENDPOINT_IP=%s\nNV_CXR_MEDIA_PORT=47998\n' "<public address>" >> ~/cloud-cloudxr.env
uv run --extra ovxr isaaclab teleop run --task <task> --device cpu physics=ovphysx --ovxr \
    --cloudxr_env ~/cloud-cloudxr.env
```

Both lines are needed. With the address alone the runtime logs
`Using public endpoint: <address> with fixed media port 0` and still offers only private
addresses **[live]**. After the change the runtime log shows `endpointIP: <address>` and
`mediaPort: 47998`, and the proxy log shows the public address among the offered candidates.

NVIDIA documents this case for the CloudXR SDK, not for Isaac Lab: the network setup page
(https://docs.nvidia.com/cloudxr-sdk/latest/requirement/network_setup.html) names the runtime properties `endpoint-ip` and `media-port` for a runtime behind NAT, and
a STUN server (`stun-server-ip`) for cloud deployments **[docs]**. The STUN route was not tried
here. The same page says a client-side `mediaAddress` requires ICE to be disabled on the runtime;
in our run the URL parameters worked with ICE on **[live]**, so treat them as a quick test and
the server-side lines as the fix.

The public address of a cloud instance changes after stop/start unless it is reserved. The env file
then points at a dead address: use a reserved address, or regenerate the file at boot.

## Step 5 - Fix one thing and verify

Change one thing, then repeat the step that showed the fault. To restart the application cleanly:

```bash
pgrep -af 'isaaclab teleop'      # find the PID
kill -INT <pid>                  # the embedded runtime and proxy stop with it
# start it again, wait for "WSS proxy listening on port 48322", then connect
```

A failed client does not need a page reload: pressing Connect again after the fix is enough
**[live]**. Then rerun `server_check.sh`; a healthy session reads "every sign-in opened a stream"
and "1 video encoder session".

## When the application is gone

Find out why before starting it again. Read the end of its log, then ask the kernel:

```bash
sudo dmesg -T | grep -i -E 'out of memory|killed process|NVRM: Xid' | tail -n 20
```

`Killed process` means the machine ran out of RAM (the application held up to 17 GiB on a humanoid
scene); `NVRM: Xid` is a GPU fault reported by the driver. Neither is fixed by reconnecting.

## When the table does not match

Report what was measured rather than guessing: the server snapshot, the probe result, the client's
error code and sentence, the proxy log around the failed attempt, the launch command, and the
client type. More detail on each row is in [references/symptoms.md](references/symptoms.md).
NVIDIA's [CloudXR network setup guide](https://docs.nvidia.com/cloudxr-sdk/latest/requirement/network_setup.html)
covers router cases this skill does not.
