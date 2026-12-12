#!/usr/bin/env python3
"""A small SOCKS5 server for the proxy e2e checks. No dependencies.

usage: socks5-server.py PORT LOGFILE [USER:PASSWORD]

Every connection appends one line to LOGFILE: `CONNECT <name|ip> <port> <name|ip-literal> user=<user|-> auth=<ok|none|denied>`
(the third word says whether the client sent a domain name or an address). The password is never logged.
"""
import select, socket, socketserver, struct, sys, threading

PORT, LOG = int(sys.argv[1]), sys.argv[2]
WANT = sys.argv[3].split(":", 1) if len(sys.argv) > 3 else None
LOCK = threading.Lock()


def log(line):
    with LOCK, open(LOG, "a") as f:
        f.write(line + "\n")


def read(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        c = self.request
        try:
            _, n = read(c, 2)
            methods = read(c, n)
            user, auth = "-", "none"
            if WANT:
                if 2 not in methods:
                    c.sendall(b"\x05\xff")
                    return
                c.sendall(b"\x05\x02")
                read(c, 1)
                user = read(c, read(c, 1)[0]).decode()
                password = read(c, read(c, 1)[0]).decode()
                if [user, password] != WANT:
                    log("DENIED user=%s" % user)
                    c.sendall(b"\x01\x01")
                    return
                c.sendall(b"\x01\x00")
                auth = "ok"
            else:
                c.sendall(b"\x05\x00")
            _, cmd, _, atyp = read(c, 4)
            if atyp == 3:
                host, kind = read(c, read(c, 1)[0]).decode(), "name"
            elif atyp == 1:
                host, kind = socket.inet_ntoa(read(c, 4)), "ip"
            else:
                host, kind = socket.inet_ntop(socket.AF_INET6, read(c, 16)), "ip"
            port = struct.unpack(">H", read(c, 2))[0]
            log("CONNECT %s %d %s user=%s auth=%s" % (host, port, kind, user, auth))
            # Names in the e2e checks map to the loopback registry; real names resolve normally.
            target = "127.0.0.1" if host.endswith((".socks.test", ".localhost")) else host
            try:
                upstream = socket.create_connection((target, port), timeout=10)
            except OSError:
                c.sendall(b"\x05\x04\x00\x01\x00\x00\x00\x00\x00\x00")
                return
            c.sendall(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
            pump(c, upstream)
        except (EOFError, OSError):
            pass


def pump(a, b):
    socks = [a, b]
    while True:
        ready, _, _ = select.select(socks, [], [], 60)
        if not ready:
            return
        for s in ready:
            data = s.recv(65536)
            if not data:
                return
            (b if s is a else a).sendall(data)


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


Server(("127.0.0.1", PORT), Handler).serve_forever()
