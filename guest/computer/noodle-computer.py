#!/usr/bin/env python3
"""noodle-computer for Linux machines (ADR 0035): the desktop helper, same protocol as the macOS one.

Listens on vsock port 1040 only (never the machine's network) and answers only the host (CID 2).
One JSON object per line each way. Tree and actions through AT-SPI; input through XTEST (xdotool) on the
machine's virtual X display; screenshots through ImageMagick. Python 3 stdlib plus python3-gi on the machine.
"""
import base64
import json
import os
import socket
import struct
import subprocess
import sys
import threading

PORT = 1040
MAX_REQUEST = 1 << 20
FOLDED = {"panel", "filler", "scroll pane", "viewport", "layered pane", "section", "unknown", "split pane", "list", "tree", "table"}
KEYS = {
    "return": "Return", "enter": "Return", "tab": "Tab", "space": "space", "delete": "BackSpace", "backspace": "BackSpace",
    "escape": "Escape", "esc": "Escape", "forwarddelete": "Delete", "home": "Home", "end": "End", "pageup": "Prior",
    "pagedown": "Next", "left": "Left", "right": "Right", "up": "Up", "down": "Down",
    "-": "minus", "=": "equal", "[": "bracketleft", "]": "bracketright", ";": "semicolon", "'": "apostrophe",
    ",": "comma", ".": "period", "/": "slash", "\\": "backslash", "`": "grave",
}
MODIFIERS = {"cmd": "super", "command": "super", "meta": "super", "super": "super", "shift": "shift",
             "option": "alt", "opt": "alt", "alt": "alt", "control": "ctrl", "ctrl": "ctrl"}


class HelperError(Exception):
    pass


# MARK: - Pure parts (tested on any machine)

def clean(text):
    if not text:
        return None
    flat = " ".join(str(text).replace('"', "'").split())
    if not flat:
        return None
    return flat if len(flat) <= 120 else flat[:119] + "…"


def tree_line(ref, depth, role, name, value, extents):
    line = "  " * depth + f"[{ref}] " + role.replace(" ", "")
    if clean(name):
        line += f' "{clean(name)}"'
    if clean(value) and clean(value) != clean(name):
        line += f' = "{clean(value)}"'
    if extents and extents[2] > 0 and extents[3] > 0:
        x, y, w, h = (int(v) for v in extents)
        line += f" {x},{y} {w}x{h}"
    return line


def is_plain_container(role, name, value):
    return clean(name) is None and clean(value) is None and role in FOLDED


def xdotool_key(spec):
    """cmd+shift+t -> super+shift+t. None for anything unknown."""
    parts = [p.strip() for p in spec.lower().split("+")]
    if not parts[-1]:
        return None
    mods = []
    for part in parts[:-1]:
        if part not in MODIFIERS:
            return None
        mods.append(MODIFIERS[part])
    last = parts[-1]
    if last in KEYS:
        key = KEYS[last]
    elif len(last) == 1 and last.isalnum():
        key = last
    elif last[0] == "f" and last[1:].isdigit() and 1 <= int(last[1:]) <= 12:
        key = last.upper()
    else:
        return None
    return "+".join(mods + [key])


def parse_request(line):
    if len(line) > MAX_REQUEST:
        raise HelperError("The request is over 1 MB.")
    try:
        request = json.loads(line)
    except ValueError:
        request = None
    if not isinstance(request, dict) or not isinstance(request.get("op"), str):
        raise HelperError('Send one JSON object per line with an "op".')
    return request


def target(request):
    ref = request.get("ref")
    if isinstance(ref, str):
        ref = ref.strip("[] ")
        ref = int(ref) if ref.isdigit() else None
    if isinstance(ref, (int, float)) and not isinstance(ref, bool):
        return ("ref", int(ref))
    if isinstance(request.get("x"), (int, float)) and isinstance(request.get("y"), (int, float)):
        return ("point", (request["x"], request["y"]))
    raise HelperError("Give a ref from machine_tree, or x and y.")


def png_size(data):
    return struct.unpack(">II", data[16:24]) if data[:8] == b"\x89PNG\r\n\x1a\n" else (0, 0)


# MARK: - Desktop (AT-SPI and X)

class Desktop:
    def __init__(self):
        self.refs = []

    def run(self, *argv, data=False):
        try:
            done = subprocess.run(argv, capture_output=True, timeout=10, check=True)
        except (OSError, subprocess.SubprocessError) as error:
            raise HelperError(f"{argv[0]} failed: {error}") from None
        return done.stdout if data else done.stdout.decode(errors="replace")

    def handle(self, request):
        op = request["op"]
        if op == "hello":
            return {"text": f"noodle-computer 1 (Linux), display {os.environ.get('DISPLAY', 'unset')}."}
        if op == "tree":
            return {"text": self.tree(request.get("app"), int(request.get("limit") or 400))}
        if op == "screenshot":
            png = self.run("import", "-window", "root", "png:-", data=True)
            width, height = png_size(png)
            return {"png": base64.b64encode(png).decode(), "text": f"Screenshot {width}x{height}. Click coordinates are these pixels."}
        if op == "click":
            return {"text": self.click(target(request), request.get("button") or "left", int(request.get("count") or 1))}
        if op == "type":
            text = request.get("text")
            if not isinstance(text, str) or not text:
                raise HelperError("Give the text to type.")
            self.run("xdotool", "type", "--delay", "0", "--", text)
            return {"text": f"Typed {len(text)} characters."}
        if op == "key":
            key = xdotool_key(str(request.get("key") or ""))
            if not key:
                raise HelperError("Unknown key. Use names like return, escape, tab, left, f5, ctrl+n, ctrl+shift+t.")
            times = max(1, min(int(request.get("repeat") or 1), 50))
            self.run("xdotool", "key", "--repeat", str(times), key)
            return {"text": f"Pressed {request['key']}."}
        if op == "scroll":
            x, y = self.point(target(request))
            dy, dx = int(request.get("dy") or 0), int(request.get("dx") or 0)
            self.run("xdotool", "mousemove", str(x), str(y))
            for button, count in ((5 if dy > 0 else 4, abs(dy)), (7 if dx > 0 else 6, abs(dx))):
                if count:
                    self.run("xdotool", "click", "--repeat", str(min(count, 100)), str(button))
            return {"text": f"Scrolled {dy} lines down, {dx} right at {x},{y}."}
        raise HelperError(f"Unknown op {op}.")

    def tree(self, name, limit):
        from gi.repository import Atspi  # noqa: PLC0415 -- only on machines with a desktop
        desktop = Atspi.get_desktop(0)
        apps = [desktop.get_child_at_index(i) for i in range(desktop.get_child_count())]
        apps = [a for a in apps if a is not None]
        if name:
            chosen = next((a for a in apps if (a.get_name() or "").lower() == name.lower()), None)
        else:
            chosen = next((a for a in apps for w in self.children(a) if w.get_state_set().contains(Atspi.StateType.ACTIVE)), None)
            chosen = chosen or (apps[0] if apps else None)
        if chosen is None:
            raise HelperError(f"No running app called {name}. Running: {', '.join(sorted(a.get_name() or '?' for a in apps))}.")
        self.refs = []
        lines = [f"app {chosen.get_name()} (pid {chosen.get_process_id()})"]
        budget = [max(20, min(limit, 2000))]
        for window in self.children(chosen):
            self.walk(window, 0, lines, budget, Atspi)
        if budget[0] <= 0:
            lines.append(f"[Cut at {limit} elements; ask for one app or close windows.]")
        return "\n".join(lines)

    @staticmethod
    def children(node):
        return [c for c in (node.get_child_at_index(i) for i in range(min(node.get_child_count(), 200))) if c is not None]

    def walk(self, node, depth, lines, budget, atspi):
        if budget[0] <= 0 or depth >= 40:
            return
        role, name = node.get_role_name() or "unknown", node.get_name()
        text = node.get_text_iface()
        value = text.get_text(0, min(text.get_character_count(), 200)) if text else None
        child_depth = depth
        if not is_plain_container(role, name, value):
            self.refs.append(node)
            budget[0] -= 1
            box = node.get_extents(atspi.CoordType.SCREEN) if node.get_component_iface() else None
            extents = (box.x, box.y, box.width, box.height) if box else None
            lines.append(tree_line(len(self.refs), depth, role, name, value, extents))
            child_depth += 1
        for child in self.children(node):
            self.walk(child, child_depth, lines, budget, atspi)

    def element(self, ref):
        if not 1 <= ref <= len(self.refs):
            raise HelperError(f"No element [{ref}]. Ask machine_tree again; refs last until the next tree.")
        return self.refs[ref - 1]

    def point(self, where):
        if where[0] == "point":
            return int(where[1][0]), int(where[1][1])
        from gi.repository import Atspi  # noqa: PLC0415
        box = self.element(where[1]).get_extents(Atspi.CoordType.SCREEN)
        if box.width <= 0:
            raise HelperError(f"Element [{where[1]}] has no position on screen.")
        return box.x + box.width // 2, box.y + box.height // 2

    def click(self, where, button, count):
        count = max(1, min(count, 3))
        if where[0] == "ref" and button == "left" and count == 1:
            action = self.element(where[1]).get_action_iface()
            names = [action.get_action_name(i) for i in range(action.get_n_actions())] if action else []
            for i, name in enumerate(names):
                if name in ("click", "press", "activate", "jump"):
                    action.do_action(i)
                    return f"Pressed [{where[1]}] ({name})."
        x, y = self.point(where)
        self.run("xdotool", "mousemove", str(x), str(y), "click", "--repeat", str(count), "3" if button == "right" else "1")
        return f"Clicked {button} at {x},{y}."


# MARK: - Server

LOCK = threading.Lock()


def reply(desktop, line):
    try:
        request = parse_request(line)
        with LOCK:
            answer = desktop.handle(request)
        answer["ok"] = True
    except Exception as error:  # noqa: BLE001 -- every failure is a reply, never a dropped connection
        answer = {"ok": False, "error": str(error)}
    return (json.dumps(answer) + "\n").encode()


def serve(desktop, client):
    with client:
        pending = b""
        while True:
            chunk = client.recv(65536)
            if not chunk:
                return
            pending += chunk
            while b"\n" in pending:
                line, pending = pending.split(b"\n", 1)
                client.sendall(reply(desktop, line))
            if len(pending) > MAX_REQUEST:
                return


def main():
    os.environ.setdefault("DISPLAY", ":1")
    listener = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    listener.bind((socket.VMADDR_CID_ANY, int(sys.argv[1]) if len(sys.argv) > 1 else PORT))
    listener.listen(8)
    desktop = Desktop()
    while True:
        client, (cid, _) = listener.accept()
        if cid != socket.VMADDR_CID_HOST:
            client.close()
            continue
        threading.Thread(target=serve, args=(desktop, client), daemon=True).start()


if __name__ == "__main__":
    main()
