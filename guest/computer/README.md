# noodle-computer for Linux machines

The desktop helper for Linux machines (ADR 0035). Same line protocol and tree format as the macOS helper in `Sources/NoodleComputer`. Linux machines have no display device, so the desktop is a virtual X server (Xvfb) and input goes through XTEST.

Inside an Ubuntu machine (`noodle machine create dev`, then `noodle machine shell dev`):

```sh
sudo apt-get install -y xvfb openbox at-spi2-core python3-gi gir1.2-atspi-2.0 xdotool imagemagick
export DISPLAY=:1 GTK_MODULES=gail:atk-bridge NO_AT_BRIDGE=0
Xvfb :1 -screen 0 1440x900x24 &
dbus-run-session -- sh -c 'openbox & /usr/libexec/at-spi-bus-launcher --launch-immediately & python3 noodle-computer.py'
```

Then `touch ~/.noodle/machines/<name>/desktop` on the Mac and restart the machine: only machines with that file get a desktop socket. Apps started from that session (`gnome-text-editor`, `firefox`) show up in `machine_tree`. The host bridges `~/.noodle/machines/<name>/computer` to vsock port 1040, so the MCP tools find the machine by name.

Tests: `python3 -m unittest discover -s guest/computer`.
