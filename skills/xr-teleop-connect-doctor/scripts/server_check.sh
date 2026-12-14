#!/usr/bin/env bash
# server_check.sh - read-only health snapshot of an Isaac Lab XR teleop server.
#
# Written against Isaac Lab main (December 2026): the OVXR path
# (`isaaclab teleop run ... --ovxr`), Isaac Capture 1.7, CloudXR runtime 6.4.
#
# Run it ON the GPU machine (Ubuntu). It changes nothing: no restarts, no
# firewall edits, no packet capture. It prints one line per check, prefixed
# with OK / WARN / FAIL / INFO, and exits 1 if any FAIL was printed.
#
# Usage:
#   bash server_check.sh
#   ssh user@server 'bash -s' < server_check.sh         # without copying it over
#   CXR_DIR=/path/to/.cloudxr bash server_check.sh      # non-default install dir
#   NO_EXTERNAL=1 bash server_check.sh                  # skip the public-IP lookup
#
# What a web client (Quest, Pico, desktop browser) needs from outside:
#   48322/tcp  WSS proxy: certificate page, hosted web client, signaling
#   47998/udp  media
# The runtime's own signaling port (49100/tcp) is reached by the proxy on the
# same machine; it does not have to be open to the internet.

set -u

CXR_DIR="${CXR_DIR:-$HOME/.cloudxr}"
APP_PATTERN="${APP_PATTERN:-isaaclab teleop|isaaclab_teleop|record_demos|teleop_se3_agent}"
PROXY_PORT="${PROXY_PORT:-48322}"
MEDIA_PORT="${MEDIA_PORT:-47998}"
MIN_DRIVER_MAJOR="${MIN_DRIVER_MAJOR:-580}"
REC_DRIVER_MAJOR="${REC_DRIVER_MAJOR:-595}"
fails=0

say()  { printf '%-5s %s\n' "$1" "$2"; }
ok()   { say OK "$1"; }
warn() { say WARN "$1"; }
fail() { say FAIL "$1"; fails=$((fails + 1)); }
info() { say INFO "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
section() { printf '\n== %s\n' "$1"; }
strip_colors() { sed -E 's/\x1b\[[0-9;]*m//g'; }
is_private() {
  case "$1" in
    10.*|127.*|192.168.*|169.254.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*|*.local|fe80:*|::1) return 0 ;;
    *) return 1 ;;
  esac
}

section "GPU and driver"
if have nvidia-smi; then
  gpu_line="$(timeout 15 nvidia-smi --query-gpu=name,driver_version,memory.total,memory.used,utilization.gpu --format=csv,noheader 2>/dev/null | head -n 1)"
  if [ -n "$gpu_line" ]; then
    info "GPU: $gpu_line"
    drv="$(printf '%s' "$gpu_line" | awk -F', *' '{print $2}')"
    major="${drv%%.*}"
    case "$major" in
      ''|*[!0-9]*) warn "could not parse the driver version ($drv)" ;;
      *) if [ "$major" -lt "$MIN_DRIVER_MAJOR" ]; then
           warn "driver $drv is below $MIN_DRIVER_MAJOR, the minimum NVIDIA's capability check accepts"
         elif [ "$major" -lt "$REC_DRIVER_MAJOR" ]; then
           info "driver $drv is accepted; NVIDIA recommends 595.58.03 or newer for this stack"
         else
           ok "driver $drv is on or above the recommended 595 branch"
         fi ;;
    esac
    # encoder.stats.averageFps reads 0 during a healthy stream, so only count sessions.
    enc="$(timeout 15 nvidia-smi --query-gpu=encoder.stats.sessionCount --format=csv,noheader 2>/dev/null | head -n 1 | tr -d ' ')"
    case "$enc" in
      ''|*[!0-9]*) info "encoder session count not available" ;;
      0) info "0 video encoder sessions: no client is receiving video right now" ;;
      *) ok "$enc video encoder session(s): a client is receiving video" ;;
    esac
  else
    fail "nvidia-smi is installed but returned nothing: the driver is not loaded"
  fi
else
  fail "nvidia-smi not found: no NVIDIA driver on this machine"
fi

section "CPU and memory"
if have lscpu; then
  cores="$(lscpu -p=CORE,SOCKET 2>/dev/null | grep -v '^#' | sort -u | wc -l | tr -d ' ')"
  case "${cores:-}" in
    ''|*[!0-9]*) : ;;
    *) if [ "$cores" -lt 8 ]; then
         warn "$cores physical CPU cores: NVIDIA's own check asks for 8. Teleop runs, but IK and CPU physics are single-thread bound, so expect a lower frame rate"
       else
         ok "$cores physical CPU cores"
       fi ;;
  esac
fi
if have free; then
  avail_gb="$(free -g | awk '/^Mem:/ {print $7}')"
  total_gb="$(free -g | awk '/^Mem:/ {print $2}')"
  info "RAM: ${avail_gb:-?} GiB available of ${total_gb:-?} GiB"
  case "${avail_gb:-}" in
    ''|*[!0-9]*) : ;;
    *) [ "$avail_gb" -lt 8 ] && warn "under 8 GiB available: a teleop application start may swap or stall" ;;
  esac
fi

section "Teleop application and CloudXR runtime"
app_user=""
app_count=0
if have pgrep; then
  # List by PID. Never pkill by pattern over ssh: the pattern can match your own command line.
  for p in $(pgrep -f "$APP_PATTERN" 2>/dev/null | head -n 30); do
    [ "$p" = "$$" ] && continue
    line="$(ps -o pid=,user=,pcpu=,rss=,etime=,comm= -p "$p" 2>/dev/null)"
    [ -n "$line" ] || continue
    rss_kb="$(printf '%s' "$line" | awk '{print $4}')"
    # Shells and launchers also match; only count processes that hold a scene.
    [ "${rss_kb:-0}" -ge 500000 ] 2>/dev/null || continue
    app_count=$((app_count + 1))
    app_user="$(printf '%s' "$line" | awk '{print $2}')"
    info "application: $(printf '%s' "$line" | awk '{printf "pid=%s user=%s cpu=%s%% rss=%.1fGiB up=%s %s", $1,$2,$3,$4/1048576,$5,$6}')"
  done
fi
if [ "$app_count" -eq 0 ]; then
  warn "no teleop application is running (pattern: $APP_PATTERN). A runtime alone gives the client nothing to show"
elif [ "$app_count" -gt 1 ]; then
  warn "$app_count teleop applications: one CloudXR runtime serves one application at a time"
else
  ok "one teleop application is running"
fi
if [ -n "$app_user" ] && [ "$app_user" != "$(id -un)" ] && [ "$CXR_DIR" = "$HOME/.cloudxr" ]; then
  warn "the application runs as '$app_user' but this script runs as '$(id -un)': its logs are in that user's ~/.cloudxr. Rerun as that user or set CXR_DIR, otherwise the checks below read the wrong directory"
fi

run_dir="$CXR_DIR/run"
runtime_alive=0
if [ -d "$run_dir" ]; then
  pid_file="$run_dir/cloudxr.pid"
  if [ -r "$pid_file" ]; then
    rpid="$(tr -cd '0-9' < "$pid_file")"
    if [ -n "$rpid" ] && kill -0 "$rpid" 2>/dev/null; then
      runtime_alive=1
      ok "CloudXR runtime process is alive (pid $rpid)"
    elif [ -n "$rpid" ] && [ -d "/proc/$rpid" ]; then
      runtime_alive=1
      ok "CloudXR runtime process is alive (pid $rpid, another user's)"
    else
      info "leftover state files from a runtime that is gone (pid ${rpid:-?}). Harmless: the next start replaces them"
    fi
  else
    info "no runtime state in $run_dir: the runtime has not been started by this user"
  fi
  [ -e "$run_dir/eula_accepted" ] || info "the NVIDIA CloudXR licence has not been accepted for this user yet: the first start asks for it"
else
  info "no $run_dir: CloudXR has never run as $(id -un) (set CXR_DIR if it lives elsewhere)"
fi

section "Runtime configuration"
log_dir="$CXR_DIR/logs"
rt_log=""
profile=""; endpoint=""; media_cfg=""; sig_port="49100"; rt_version=""
if [ -d "$log_dir" ] && [ -r "$log_dir" ]; then
  rt_log="$(ls -t "$log_dir"/cxr_server.*.log 2>/dev/null | head -n 1)"
fi
if [ -n "$rt_log" ]; then
  age_min="$(( ( $(date +%s) - $(stat -c %Y "$rt_log" 2>/dev/null || echo 0) ) / 60 ))"
  info "newest runtime log: $rt_log (last written ${age_min} min ago)"
  cfg() { grep -m 1 -E "^#  $1: " "$rt_log" 2>/dev/null | sed -E "s/^#  $1: //; s/[[:space:]]*#[[:space:]]*$//"; }
  rt_version="$(grep -m 1 -o -E "Runtime '[0-9.]+'" "$rt_log" 2>/dev/null | tr -d "'" | awk '{print $2}')"
  profile="$(cfg deviceProfile)"; endpoint="$(cfg endpointIP)"; media_cfg="$(cfg mediaPort)"
  sp="$(cfg serverPort)"; [ -n "$sp" ] && sig_port="$sp"
  [ "$endpoint" = "<empty>" ] && endpoint=""
  info "CloudXR runtime ${rt_version:-?}, device profile '${profile:-?}', signaling port $sig_port, endpointIP '${endpoint:-not set}', mediaPort ${media_cfg:-?}"
  case "$profile" in
    *native*) warn "the runtime was started with a native profile ('$profile', used for Apple Vision Pro). Web clients (Quest, Pico, desktop browser) cannot connect to it: they get a generic streaming error. For web clients start the application with --cloudxr_env cloudxrjs" ;;
  esac
  if [ "$age_min" -gt 30 ] && [ "$runtime_alive" -eq 0 ]; then
    info "this log is from an earlier run: the values above describe that run, not a live one"
  fi
elif [ -d "$log_dir" ] && [ ! -r "$log_dir" ]; then
  warn "cannot read $log_dir as $(id -un): an empty result here would be a permissions trap, not a clean log"
else
  warn "no runtime log in $log_dir (set CXR_DIR if CloudXR lives elsewhere, or run as the user that owns the application)"
fi

section "Listening ports"
if have ss; then
  listen="$(ss -H -ltnu 2>/dev/null)"
  has_tcp() { printf '%s\n' "$listen" | awk '$1=="tcp"' | grep -Eq "[:.]$1[[:space:]]"; }
  has_udp() { printf '%s\n' "$listen" | awk '$1=="udp"' | grep -Eq "[:.]$1[[:space:]]"; }
  if has_tcp "$PROXY_PORT"; then
    ok "tcp/$PROXY_PORT is listening (WSS proxy, certificate page, hosted web client)"
  else
    fail "tcp/$PROXY_PORT is not listening: the WSS proxy is not up. Start the teleop application and wait for 'WSS proxy listening on port $PROXY_PORT'"
  fi
  if has_tcp "$sig_port"; then
    ok "tcp/$sig_port is listening (runtime signaling)"
  else
    fail "tcp/$sig_port is not listening: the CloudXR runtime is not serving. The proxy would answer the client and then find nothing behind it"
  fi
  if has_udp "$MEDIA_PORT"; then
    ok "udp/$MEDIA_PORT is bound (media)"
  else
    info "udp/$MEDIA_PORT is not bound yet: with the default settings the runtime opens it when a client starts streaming"
  fi
else
  warn "'ss' not found: cannot list listening ports"
fi

section "Host firewall"
if have ufw; then
  ufw_out="$(sudo -n ufw status 2>/dev/null || true)"
  if [ -z "$ufw_out" ]; then
    info "ufw is installed, but reading its status needs sudo; run: sudo ufw status"
  elif printf '%s' "$ufw_out" | grep -qi 'inactive'; then
    ok "ufw is inactive (the cloud firewall or security group is the only filter)"
  else
    printf '%s' "$ufw_out" | grep -Eq "(^|[^0-9])$PROXY_PORT(/tcp|[^0-9/])" && ok "ufw allows $PROXY_PORT/tcp" || fail "ufw is active and does not list $PROXY_PORT/tcp"
    printf '%s' "$ufw_out" | grep -Eq "(^|[^0-9])$MEDIA_PORT/udp" && ok "ufw allows $MEDIA_PORT/udp" || fail "ufw is active and does not list $MEDIA_PORT/udp"
  fi
else
  info "ufw not installed"
fi
if have iptables; then
  drops="$(sudo -n iptables -S 2>/dev/null | grep -E -- '-j (DROP|REJECT)' | grep -E -- "--dports? [0-9,:]*($PROXY_PORT|$MEDIA_PORT)" || true)"
  if [ -n "$drops" ]; then
    printf '%s\n' "$drops" | while IFS= read -r rule; do say FAIL "iptables rule blocks a teleop port: $rule"; done
    fails=$((fails + 1))
  fi
fi
info "this script cannot see the cloud provider's firewall: confirm inbound tcp/$PROXY_PORT and udp/$MEDIA_PORT there"

section "Addresses the client is told to use"
local_ips="$(hostname -I 2>/dev/null | tr -s ' ' | sed 's/ $//')"
[ -n "$local_ips" ] && info "addresses on this machine: $local_ips"
pub=""
if [ "${NO_EXTERNAL:-0}" != "1" ] && have curl; then
  pub="$(curl -s -m 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]')"
  [ -n "$pub" ] && info "public address: $pub (it changes after a stop/start unless it is a reserved address)"
fi
behind_nat=0
if [ -n "$pub" ]; then
  case " $local_ips " in
    *" $pub "*) ok "the public address is on a local interface: no address translation between client and server" ;;
    *) behind_nat=1; info "the public address is not on any local interface: this machine sits behind address translation (normal for cloud instances)" ;;
  esac
fi

ws_log=""
[ -d "$log_dir" ] && [ -r "$log_dir" ] && ws_log="$(ls -t "$log_dir"/wss.*.log 2>/dev/null | head -n 1)"
advertised=""
if [ -n "$ws_log" ]; then
  advertised="$(grep 'backend->client' "$ws_log" 2>/dev/null | grep -o -E 'candidate:[0-9]+ [0-9]+ udp [0-9]+ [^ ]+ [0-9]+ typ [a-z]+' | awk '{print $5}' | sort -u | tr '\n' ' ' | sed 's/ $//')"
fi
public_advertised=0
for a in $advertised; do is_private "$a" || public_advertised=1; done
fix_server="put NV_CXR_ENDPOINT_IP=<public address> and NV_CXR_MEDIA_PORT=$MEDIA_PORT in an env file (start from the stock cloudxrjs one) and start the application with --cloudxr_env <that file>"
fix_client="or, without touching the server, add &mediaAddress=<public address>&mediaPort=$MEDIA_PORT to the web client URL"
if [ -n "$advertised" ]; then
  info "media addresses the runtime offered to the last client(s): $advertised"
  if [ "$public_advertised" -eq 1 ]; then
    ok "a public media address is offered: a client outside this network can reach the stream"
  elif [ "$behind_nat" -eq 1 ]; then
    warn "only private addresses are offered, and this machine is behind address translation: a client outside this network cannot open the media stream (web client error 0xC0F22226, 'connectivity checks ... no response'). Fix: $fix_server; $fix_client"
  else
    info "only private addresses are offered: fine for a headset on the same network, not across the internet"
  fi
elif [ "$behind_nat" -eq 1 ] && [ -n "$rt_log" ]; then
  if [ -n "$endpoint" ] && [ "${media_cfg:-0}" != "0" ]; then
    ok "the runtime is configured with public endpoint $endpoint and fixed media port $media_cfg"
  elif [ -n "$endpoint" ]; then
    warn "NV_CXR_ENDPOINT_IP is set but the media port is 0: the public address is then not offered to clients. Add NV_CXR_MEDIA_PORT=$MEDIA_PORT"
  else
    warn "behind address translation with no public endpoint configured: the runtime will offer only private addresses and a remote client will not get video. Fix: $fix_server; $fix_client"
  fi
fi

section "Connection attempts"
# The proxy log is written immediately. The runtime log is written in blocks and can
# lag a live session by minutes, so attempts are counted from the proxy log.
if [ -n "$ws_log" ]; then
  signins="$(grep 'Proxying ' "$ws_log" 2>/dev/null | grep -c -v 'reconnect=1' || true)"
  streams="$(grep 'Proxying ' "$ws_log" 2>/dev/null | grep -c 'reconnect=1' || true)"
  orphan="$(grep -c 'No CloudXR runtime at' "$ws_log" 2>/dev/null || true)"
  info "WSS proxy log: $ws_log"
  info "${signins:-0} sign-in(s) forwarded to the runtime, ${streams:-0} went on to open a stream"
  if [ "${orphan:-0}" -gt 0 ]; then
    warn "$orphan sign-in(s) found no runtime behind the proxy ('No CloudXR runtime at ...'): the runtime is down or runs with a native profile on another port"
  fi
  if [ "${signins:-0}" -eq 0 ] && [ "${orphan:-0}" -eq 0 ]; then
    info "no client has reached this server since the proxy started. If someone tried, the problem is before the server: wrong address, certificate not accepted in the headset browser, or tcp/$PROXY_PORT closed in the cloud firewall"
  elif [ "${signins:-0}" -gt 0 ] && [ "${streams:-0}" -eq 0 ]; then
    fail "clients reach signaling, but no attempt opened a stream: the media path (UDP) never came up. Restarting the server does not fix this. Check, in order: the addresses offered to clients (section above), inbound udp/$MEDIA_PORT in the cloud firewall, the client's own network (guest Wi-Fi, VPN, corporate firewall)"
  elif [ "${signins:-0}" -gt "${streams:-0}" ]; then
    warn "$(( signins - streams )) of $signins sign-in(s) did not open a stream. Every client retry is a sign-in, so read the order in the log: failures before the first stream usually mean the address or firewall was fixed along the way; failures after it point at the client's network dropping UDP"
  elif [ "${streams:-0}" -gt 0 ]; then
    ok "every sign-in opened a stream"
  fi
else
  info "no WSS proxy log found in $log_dir"
fi
if [ -n "$rt_log" ]; then
  # Lines the runtime logs at ERROR level during normal operation or after a client drops.
  benign='Making device configuration|was already disconnected|nvstPushStreamData\(\) failed|sendTrackedControllerHaptics failed|Did not find pose for frame|Audio capture is currently only supported|Ignoring streaming dimensions'
  other="$(grep -E 'ERROR' "$rt_log" 2>/dev/null | strip_colors | grep -v -E "$benign" | sed -E 's/^[^E]*ERROR/ERROR/' | cut -c1-160 | sort | uniq -c | sort -rn | head -n 5)"
  if [ -n "$other" ]; then
    warn "runtime ERROR lines this script does not recognise (most frequent first):"
    printf '%s\n' "$other" | sed 's/^/        /'
  else
    ok "no unrecognised ERROR lines in the runtime log (it can lag a live session by minutes)"
  fi
fi

section "Result"
if [ "$fails" -gt 0 ]; then
  say FAIL "$fails check(s) failed"
  exit 1
fi
say OK "no failed checks (WARN lines still deserve a look)"
exit 0
