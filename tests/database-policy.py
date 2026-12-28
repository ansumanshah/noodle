#!/usr/bin/env python3
"""Change the debug profile between sending a query and receiving a ClickHouse reply."""
import json
import os
from pathlib import Path
import plistlib
import socket
import subprocess
import sys
import tempfile
import uuid


def headers(peer):
    incoming = bytearray()
    while b"\r\n\r\n" not in incoming:
        chunk = peer.recv(4096)
        if not chunk or len(incoming) > 16384:
            raise RuntimeError("Missing request header")
        incoming.extend(chunk)
    return incoming.partition(b"\r\n\r\n")


def check(opener, policy):
    with tempfile.TemporaryDirectory(dir="/tmp") as home, socket.socket(socket.AF_UNIX) as listener:
        path = str(Path(home) / "engine.sock")
        profile = Path(home) / "profile.plist"
        listener.bind(path)
        listener.listen()
        listener.settimeout(6)
        request = dict(action="query", opener=opener, socketPath=path, name="qa", sql="select 42", limit=1, zone="UTC",
                       containers=[dict(id="a" * 64, name="qa", image="clickhouse", command=[],
                                        environment=["CLICKHOUSE_PASSWORD=" + uuid.uuid4().hex],
                                        ports=[dict(inside=8123, outside=41823, address="127.0.0.1")])])
        env = dict(os.environ, NOODLE_HOME=home, NOODLE_COMPANY_SETTINGS=str(profile))
        with subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env=env) as helper:
            try:
                helper.stdin.write(json.dumps(request).encode())
                helper.stdin.close()
                with listener.accept()[0] as peer:
                    peer.settimeout(5)
                    headers(peer)
                    peer.sendall(b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: noodle-database\r\n\r\n")
                    _, _, body = headers(peer)
                    while len(body) < len(request["sql"]):
                        more = peer.recv(4096)
                        if not more:
                            raise RuntimeError("Missing query")
                        body += more
                    profile.write_bytes(plistlib.dumps(policy))
                    result = b'{"meta":[{"name":"amount"}],"data":[[42]]}'
                    peer.sendall(b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: %d\r\n\r\n" % len(result) + result)
                    helper.wait(timeout=6)
                reply = json.load(helper.stdout)
            finally:
                if helper.poll() is None:
                    helper.kill()
        if policy:
            return "company" in reply.get("error", "") and not (reply["columns"] or reply["rows"] or reply["tables"] or reply["description"])
        return reply["columns"] == ["amount"] and reply["rows"] == [[42]]


if __name__ == "__main__":
    if not check("command", {}):
        sys.exit("FAIL allowed query did not return the fixture")
    ok = True
    for caller, settings in [("agent", {"AllowedDatabases": []}), ("command", {"DisableDatabaseCommands": True})]:
        passed = check(caller, settings)
        print("ok" if passed else "FAIL", caller, "discards a reply after access is revoked")
        ok &= passed
    sys.exit(0 if ok else 1)
