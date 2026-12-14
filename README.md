# xr-teleop-doctor

Two agent skills for one specific problem: a VR headset that will not connect to, or shows
nothing from, an NVIDIA Isaac Lab teleoperation session running on a cloud GPU.

The Isaac Lab and Isaac Capture guides get you from zero to a working session when the headset and
the workstation share a router. Move the workstation to a cloud region, follow the same steps, and
the client signs in, waits sixteen seconds and reports that its connectivity checks got no
response. The server looks healthy, the ports are open, and restarting changes nothing. The cause
is that a cloud instance advertises only its private addresses for video.

NVIDIA does document this case, in the CloudXR SDK's
[network setup page](https://docs.nvidia.com/cloudxr-sdk/latest/requirement/network_setup.html) (sections on NAT and on STUN for cloud deployments), in terms of
runtime properties. What this repository adds is the Isaac Lab side of it: what the failure looks
like in the client and in the logs, the two lines in the CloudXR env file that fixed it in our run,
and a script that shows which addresses the server offered. These skills give a coding agent a way
to find that, and the other usual suspects, before restarting anything.

Everything here was reproduced on a live cloud server on 2026-12-14, on the current stack: Isaac
Lab `main`, the OVXR path, Isaac Capture 1.7.135 and CloudXR runtime 6.4.1. Older releases are
out of scope on purpose.

![Path from a cloud GPU to a VR headset, and the five places it breaks](docs/architecture.svg)

## What is in it

| Skill | Use it when |
|---|---|
| `xr-teleop-connect-doctor` | A session is failing: connect fails after "connecting", an error code in the web client, black screen, drops mid-session. |
| `xr-teleop-cloud-preflight` | You are about to set up a cloud GPU for headset teleop, or about to put a remote operator in a headset for the first time. |

The doctor skill ships three small scripts, all read-only, standard library only:

- `server_check.sh` runs on the GPU server and prints an OK / WARN / FAIL line per check: driver,
  CPU cores, application and runtime processes, device profile, listening ports, host firewall,
  which media addresses the runtime offered to the last client, and how many sign-ins went on to
  open a stream.
- `net_probe.py` runs on a laptop on the headset's network and tests TCP, TLS, the certificate
  page and the hosted web client, and, with `udp_echo.py` on the server, UDP end to end.

Neither skill installs Isaac Lab. NVIDIA ships its own install skills inside the repository; the
preflight skill points to them and adds the cloud-only steps.

## The finding in one screen

On a cloud instance, with a default install, `server_check.sh` prints:

```
== Addresses the client is told to use
INFO  the public address is not on any local interface: this machine sits behind address translation
INFO  media addresses the runtime offered to the last client(s): 127.0.0.1 172.17.0.1 <private address>
WARN  only private addresses are offered ... a client outside this network cannot open the media stream

== Connection attempts
INFO  1 sign-in(s) forwarded to the runtime, 0 went on to open a stream
FAIL  clients reach signaling, but no attempt opened a stream: the media path (UDP) never came up
```

The fix is two lines in the CloudXR env file (`NV_CXR_ENDPOINT_IP` and `NV_CXR_MEDIA_PORT`), or
two parameters in the web client URL. After it:

```
OK    a public media address is offered: a client outside this network can reach the stream
OK    1 video encoder session(s): a client is receiving video
OK    every sign-in opened a stream
```

## Install

Claude Code:

```
/plugin marketplace add mikhailkats/xr-teleop-doctor
/plugin install xr-teleop-doctor@simxr-tools
```

Any agent that reads the Agent Skills format (Claude Code, Codex, Cursor and others):

```
npx skills add mikhailkats/xr-teleop-doctor
```

## Example prompts

- "My Quest 3 connects to the Isaac Lab teleop server on AWS and fails after about fifteen seconds with error 0xC0F22226. The ports are open."
- "Set up Isaac Lab VR teleop on a cloud GPU and check it before I put the headset on."
- "Which ports do I need in the security group for CloudXR with a Quest, and how do I test that UDP gets through?"
- "The web client says 'unexpected streaming error 0xF22300' the moment I press Connect."
- "Test the teleop server without a headset."

## What this is based on

| | |
|---|---|
| Reproduced live, 2026-12-14 | Isaac Lab `main` at `c208a4dd`, Isaac Capture 1.7.135, CloudXR runtime 6.4.1, OVXR 0.2.0, on an AWS L40S instance |
| Client | NVIDIA's Isaac Teleop web client 1.7 in desktop Chrome, where it emulates a Quest 3 |
| Scripts run on | Ubuntu with the stack above (server check); macOS with Python 3.14 (network probe, written for Python 3.8+) |

The method was the same for every row of the symptom table: start a healthy session, break one
thing, record what the client says and what each log shows, restore it, confirm the stream comes
back. [The notes](skills/xr-teleop-connect-doctor/references/symptoms.md) give the exact messages
and log lines.

Known limits, stated plainly:

- No physical headset was used. The emulated client exercises the real sign-in and WebRTC path,
  but not a headset's optics, Wi-Fi or browser quirks.
- One server, one cloud, one release. Home-network conditions on the operator's side (guest
  Wi-Fi, VPN, carrier NAT) were not reproduced.
- Apple Vision Pro and Pico rows come from NVIDIA's documentation.
- The stack changes monthly. If a message or log line in your install differs from what is
  written here, please open an issue with the lines and your versions. That is the most useful
  contribution.

## Safety

The scripts do not restart, kill, install or reconfigure anything. The skills tell the agent to ask
before restarting an application, changing firewall rules, accepting a licence, or starting a paid
instance. See [PRIVACY.md](PRIVACY.md) for what the scripts read and the single outbound request
they make.

## License

MIT. See [LICENSE](LICENSE).

Not affiliated with or endorsed by NVIDIA. NVIDIA, Isaac, Omniverse and CloudXR are trademarks of
NVIDIA Corporation. Meta Quest, Pico and Apple Vision Pro are trademarks of their respective owners.
