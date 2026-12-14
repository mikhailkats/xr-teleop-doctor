# Privacy

This plugin is a set of instructions and three local scripts. It has no server, no account, no
analytics and no telemetry, and its authors receive nothing when you use it.

What the scripts do on your machines:

- `server_check.sh` reads local state on the server you run it on (GPU, CPU, processes, listening
  ports, firewall status, CloudXR log files) and prints it to your terminal. The CloudXR proxy log
  it reads contains the addresses of clients that connected; the script prints only the media
  addresses the server offered, not client addresses. It makes one outbound
  request, to `https://checkip.amazonaws.com`, to learn the server's public address. Set
  `NO_EXTERNAL=1` to skip it.
- `net_probe.py` opens TCP, TLS and optional UDP connections to the host you name and prints
  timings.
- `udp_echo.py` listens on one UDP port for up to two minutes and returns each datagram to its
  sender.

Nothing is written to disk and nothing is sent anywhere else. Whatever your AI assistant does with
the output is governed by that assistant's own privacy terms.

Questions: open an issue in this repository.
