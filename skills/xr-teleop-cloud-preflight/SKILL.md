---
name: xr-teleop-cloud-preflight
description: >
  Prepare a cloud GPU instance (AWS, NVIDIA Brev or similar) so that a remote VR headset can
  teleoperate a robot in NVIDIA Isaac Lab through CloudXR on the current OVXR path, and check it
  before an operator puts the headset on. Use when someone wants to set up Isaac Lab with VR teleop
  in the cloud, asks which GPU, CPU, ports, firewall or security group rules CloudXR needs, how to
  make a server behind NAT advertise its public address, wants to test a teleop server without a
  headset, or is about to run a first remote Quest 3, Pico or Apple Vision Pro session. It routes
  installation to NVIDIA's current tooling and adds the cloud-specific steps NVIDIA's workstation
  guides leave out: the public media address, two firewall layers, UDP reachability, a
  headset-free smoke test and a session checklist. For a session that is already failing, use
  xr-teleop-connect-doctor instead.
license: MIT
compatibility: >
  Linux x86-64 GPU server reachable by ssh. Cloud CLI access (for example aws) helps but is optional.
metadata:
  version: "0.2.1"
  verified-live: "2026-12-14: Isaac Lab main (c208a4dd), Isaac Capture 1.7.135, CloudXR runtime 6.4.1, OVXR 0.2.0, AWS L40S"
---

# XR teleop cloud preflight

The Isaac Lab and Isaac Capture guides assume the headset and the workstation share a room and a
router (the CloudXR SDK documentation has a separate network setup page for NAT and cloud). Put the
workstation in a cloud region and the operator at home, and four new things can break: the address
the server advertises for video, the cloud firewall, UDP across the internet, and nobody near the
machine to look at its screen. This skill covers those. It does not repeat the install steps,
because NVIDIA maintains them and they change with every release.

Scope: Isaac Lab `main` from December 2026 on. Teleoperation there runs on OVXR
(`isaaclab teleop run ... --ovxr`) and needs no Isaac Sim install; the older Kit XR path (`--xr`)
is gone from `main`. Steps marked **[live]** were run end to end on the versions in the front
matter.

Before spending money, tell the user the instance type and hourly price and wait for a yes. Stop
the instance when the session ends.

## 1. Choose the machine

What NVIDIA's capability check asks for: 24 GB of GPU memory, an Ada-generation GPU or newer,
driver 580 or newer (595.58.03 is the recommended one), 60 GiB of RAM, 8 physical CPU cores, and
single-thread speed within 80 % of a Threadripper 7960X. The CPU lines are the ones cloud
instances fail. A 4-core L40S instance passed every GPU line and failed both
CPU lines; teleop ran on it at 54-56 fps on an idle humanoid scene, below the headset's refresh
rate **[live]**. Prefer an instance type with 8 or more physical cores (16 vCPU or more).

Choose the region closest to the operator. `ping` is usually filtered, so measure with a TCP
connect; the doctor skill's `net_probe.py` does that.

Ask the provider one question before committing: can this instance accept inbound UDP on a port
you choose, on a public address? An HTTP or TCP tunnel is not enough for the media stream.

## 2. Install with NVIDIA's own tooling

Versions move fast; check the release before copying a command from anywhere, including from
here. In order of preference:

- The agent skills that ship inside the Isaac Lab repository (`install-isaac-lab`,
  `setup-troubleshooting`). They match the checked-out version. See
  [Isaac Lab agent skills](https://isaac-sim.github.io/IsaacLab/main/source/developer-tools/agent_skills.html).
- The how-to pages: [CloudXR and XR devices](https://isaac-sim.github.io/IsaacLab/main/source/how-to/cloudxr_teleoperation.html)
  and [OVXR teleoperation](https://isaac-sim.github.io/IsaacLab/main/source/how-to/ovxr_teleoperation.html).

What the install amounted to on a fresh disk **[live]**: `uv`, a checkout of Isaac Lab, then

```bash
sudo apt-get install -y libvulkan1 libbsd0
uv sync --python 3.12 --locked --extra ovxr      # about 90 s, 14 GB
```

Then run NVIDIA's capability check and read every WARN:

```bash
uv run --extra teleop python -c "from isaaclab_teleop import check_system_requirements; print(check_system_requirements().format_table())"
```

Pick an image that already has a current NVIDIA driver and confirm with `nvidia-smi`. Do not start
with a driver upgrade.

The first start asks to accept the NVIDIA CloudXR licence. Show the user the prompt and let them
decide; do not accept it on their behalf.

## 3. Open the path in both layers

A packet from the headset passes the cloud firewall, then the host firewall. Both must allow it.

| Client | TCP | UDP |
|---|---|---|
| Quest, Pico, desktop browser (web client) | 48322 (WSS proxy: certificate page, hosted client, sign-in) | 47998 |
| Apple Vision Pro (native app) | 48010, 48322 | 47998-48000, 48002, 48005, 48008, 48012 |

NVIDIA's guide also lists tcp/49100 for web clients. The proxy on 48322 forwards to it on the same
machine, and a web client connected with 49100 closed from outside **[live]**. Opening fewer ports
is the safer default.

Host firewall, if `ufw` is active:

```bash
sudo ufw allow 48322/tcp
sudo ufw allow 47998/udp
```

AWS security group, web clients (replace the group id; narrow the CIDR if the operator's address
is known and fixed):

```bash
aws ec2 authorize-security-group-ingress --group-id <sg-id> --protocol tcp --port 48322 --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id <sg-id> --protocol udp --port 47998 --cidr 0.0.0.0/0
```

Changing firewall rules is a security change: show the user the exact rules and get a yes first.
Home operators have changing addresses, so a wide CIDR is common, but it exposes the service to
the internet, and the sign-in has no password by default. Close the ports or stop the instance
between sessions.

Give the instance a reserved public address (an Elastic IP on AWS). Otherwise the address changes
on every stop and start.

## 4. Make the server advertise its public address

This is the step the Isaac Lab and Isaac Capture guides do not have, and without it a remote
client never gets video **[live]**. NVIDIA describes the same need in the CloudXR SDK network
setup page (https://docs.nvidia.com/cloudxr-sdk/latest/requirement/network_setup.html) as the runtime properties `endpoint-ip` and `media-port`, with a STUN server as
the alternative for cloud deployments **[docs]**; the env-file form below is the one we ran. A cloud instance does not see its public address on any interface, so the
CloudXR runtime offers the client only private addresses. The client signs in, waits 16 seconds
and reports that its connectivity checks got no response (error 0xC0F22226).

Copy the stock web-client profile, add the public address and a fixed media port, and launch with
it:

```bash
cd <IsaacLab checkout>
cp "$(uv run --no-sync python -c 'from isaaclab_teleop import CLOUDXR_JS_ENV; print(CLOUDXR_JS_ENV)')" ~/cloud-cloudxr.env
printf 'NV_CXR_ENDPOINT_IP=%s\nNV_CXR_MEDIA_PORT=47998\n' "<public address>" >> ~/cloud-cloudxr.env
```

Both lines are required; the address without the port changes nothing. If you cannot change the
server, the web client accepts the same information in its URL:
`...&mediaAddress=<public address>&mediaPort=47998`. That worked in our run with ICE left on;
NVIDIA's page says a client-side media address needs ICE disabled on the runtime, so prefer the
server-side lines and treat the URL form as a quick test.

## 5. Start the session and wait for the ready lines

```bash
uv run --extra ovxr isaaclab teleop run --task IsaacContrib-PickPlace-Locomanipulation-G1-Abs \
    --device cpu physics=ovphysx --ovxr --cloudxr_env ~/cloud-cloudxr.env
```

Run it under `tmux` so it survives the ssh session. This one command starts the application, the
CloudXR runtime and the WSS proxy. The lines to wait for:

```
OVXR renderer ready after N s. An XR client can connect once the CloudXR WSS proxy is listening.
CloudXR runtime ready
WSS proxy listening on port 48322
```

The first start after a boot took about six minutes on an L40S; a restart took 21 seconds
**[live]**. Until the last line the port is closed and there is nothing to connect to.

Pick the task by the operator's input device: some tasks expect controllers, others hand
tracking. NVIDIA's teleoperation page has the table.

## 6. Prove the path before anyone wears a headset

Use the scripts in the `scripts/` folder of the `xr-teleop-connect-doctor` skill (same plugin).

```bash
ssh <user>@<server> 'bash -s' < server_check.sh        # server state, read-only
python3 net_probe.py --host <public address>           # from the operator's network
```

The server check should show a public endpoint configured and no `FAIL`. For UDP, run
`python3 udp_echo.py` on the server before the application starts (or while no client is
streaming) and `net_probe.py --host <public address> --udp-echo` from the operator's network.

Then connect without a headset. Open `https://<public address>:48322/` in desktop Chrome and
accept the certificate, then open `https://<public address>:48322/client/`. The page emulates a
Quest 3 by itself. Select VR, press Connect. A healthy result **[live]**:

- the client reports `Stream started` and `Session state: Connected`;
- its performance panel shows a Streaming FPS number;
- `server_check.sh` reports "1 video encoder session" and "every sign-in opened a stream".

Disconnect the emulator before the operator connects. One runtime streams to one client.

## 7. Session checklist

Server side:

1. The application printed `WSS proxy listening on port 48322`; the operator connects after that.
2. `server_check.sh` shows no `FAIL`, and a public media address is configured.
3. The public address is the one the operator has, and the one in the env file.
4. No other client or emulator tab is connected.
5. If recording, each run writes to its own file name.

Operator side:

1. Headset software is current. Pico 4 Ultra needs Pico OS 15.4.4U or newer.
2. Certificate accepted at `https://<public address>:48322/` in the headset browser.
3. Hands or controllers, according to the task.
4. Not on a guest network or VPN that blocks UDP. A phone hotspot is a quick way to rule this out.

If any step fails, switch to `xr-teleop-connect-doctor`. When the session ends, stop the
application with `kill -INT <pid>` and stop the instance.
