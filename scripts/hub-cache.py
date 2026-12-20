#!/usr/bin/env python3
"""Docker Hub pull cache for the test suites, on 127.0.0.1 only.

  hub-cache.py --ensure <folder>   start it if it is not running, then print its address
  hub-cache.py --self-test

Blobs and manifests named by digest are kept for good. A tag is looked up again after a day. When Hub refuses (429 or
unreachable) a tag's older copy is served, else Google's public Hub mirror answers. It exits after 15 idle minutes.
shortcut: the folder is never pruned, delete it when it grows too large.
"""
import hashlib, http.client, http.server, json, os, re, subprocess, sys, tempfile, threading, time, urllib.error, urllib.request

PORT = int(os.environ.get("HUB_CACHE_PORT", "18390"))
TAG_AGE = 24 * 3600
IDLE = 15 * 60
ACCEPT = ", ".join(["application/vnd.oci.image.index.v1+json", "application/vnd.oci.image.manifest.v1+json",
                    "application/vnd.docker.distribution.manifest.list.v2+json", "application/vnd.docker.distribution.manifest.v2+json"])
NAME = re.compile(r"/v2/([a-z0-9]+(?:[._/-]+[a-z0-9]+)*)/(manifests|blobs)/([A-Za-z0-9_][A-Za-z0-9_.-]{0,127}|sha256:[0-9a-f]{64})")
last_used = time.time()
active = 0
guard = threading.Lock()
locks, tokens = {}, {}


def lock_for(key):
    with guard:
        return locks.setdefault(key, threading.Lock())


def token(repo):
    value, expires = tokens.get(repo, ("", 0))
    if expires < time.time():
        url = f"https://auth.docker.io/token?service=registry.docker.io&scope=repository:{repo}:pull"
        with urllib.request.urlopen(url, timeout=30) as r:
            body = json.load(r)
        value = body["token"]
        tokens[repo] = (value, time.time() + body.get("expires_in", 60) - 20)
    return value


def upstream(path, repo):
    """Open `path` on Hub, or on Google's mirror when Hub refuses. Other HTTP errors are Hub's own answer."""
    try:
        req = urllib.request.Request("https://registry-1.docker.io" + path, headers={"Accept": ACCEPT})
        req.add_unredirected_header("Authorization", "Bearer " + token(repo))
        return urllib.request.urlopen(req, timeout=60)
    except urllib.error.HTTPError as e:
        if e.code != 429 and e.code < 500:
            raise
        refused = e
    except OSError as e:
        refused = e
    print("hub refused", path, refused, flush=True)
    try:
        return urllib.request.urlopen(urllib.request.Request("https://mirror.gcr.io" + path, headers={"Accept": ACCEPT}), timeout=60)
    except OSError:
        raise refused


def save(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    os.replace(tmp, path)


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    root = ""

    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        global last_used, active
        with guard:
            active += 1
        try:
            self.answer()
        except urllib.error.HTTPError as e:
            self.reply(e.code, e.headers.get("Content-Type", "application/json"), e.read())
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except (OSError, ValueError, KeyError) as e:
            self.reply(502, "application/json", json.dumps({"errors": [{"code": "UNAVAILABLE", "message": str(e)}]}).encode())
        finally:
            with guard:
                active -= 1
                last_used = time.time()

    def answer(self):
        path = self.path.split("?")[0]
        if path == "/v2/":
            return self.reply(200, "application/json", b"{}")
        m = NAME.fullmatch(path)
        if not m or ".." in path:
            return self.reply(404, "application/json", b'{"errors":[{"code":"NAME_UNKNOWN","message":"not found"}]}')
        repo, kind, ref = m.groups()
        if kind == "manifests":
            data, media = self.manifest(path, repo, ref)
            return self.reply(200, media, data, {"Docker-Content-Digest": "sha256:" + hashlib.sha256(data).hexdigest()})
        if not ref.startswith("sha256:"):
            return self.reply(404, "application/json", b"{}")
        self.blob(path, repo, ref[7:])

    def manifest(self, path, repo, ref):
        pinned = ref.startswith("sha256:")
        file = os.path.join(self.root, "manifests", repo, ref.replace("sha256:", "@"))
        with lock_for(file):
            held = os.path.exists(file)
            if not held or not pinned and time.time() - os.path.getmtime(file) > TAG_AGE:
                try:
                    with upstream(path, repo) as r:
                        data, media = r.read(), r.headers.get("Content-Type", "").split(";")[0]
                    if pinned and "sha256:" + hashlib.sha256(data).hexdigest() != ref:
                        raise ValueError("manifest does not match its digest")
                    save(file, media.encode() + b"\n" + data)
                except (OSError, ValueError):
                    if not held:
                        raise
            with open(file, "rb") as f:
                media, data = f.read().split(b"\n", 1)
            return data, media.decode()

    def blob(self, path, repo, digest):
        file = os.path.join(self.root, "blobs", digest)
        with lock_for(file):
            if not os.path.exists(file):
                if self.fetch(path, repo, digest, file):
                    return
        size, start = os.path.getsize(file), 0
        wanted = re.fullmatch(r"bytes=(\d+)-", self.headers.get("Range", ""))
        if wanted:
            start = int(wanted[1])
            if start >= size:
                return self.reply(416, "application/json", b"{}")
        self.send_response(206 if wanted else 200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(size - start))
        if wanted:
            self.send_header("Content-Range", f"bytes {start}-{size - 1}/{size}")
        self.end_headers()
        if self.command == "GET":
            with open(file, "rb") as f:
                f.seek(start)
                while chunk := f.read(1 << 20):
                    self.wfile.write(chunk)

    def fetch(self, path, repo, digest, file):
        """Download into the cache, passing bytes on as they arrive. True when the client was answered here."""
        os.makedirs(os.path.dirname(file), exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(file))
        try:
            with os.fdopen(fd, "wb") as out, upstream(path, repo) as r:
                length = r.headers.get("Content-Length")
                live = started = self.command == "GET" and "Range" not in self.headers and length is not None
                if started:
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", length)
                    self.end_headers()
                sha = hashlib.sha256()
                try:
                    while chunk := r.read(1 << 18):
                        sha.update(chunk)
                        out.write(chunk)
                        if live:
                            try:
                                self.wfile.write(chunk)
                            except OSError:
                                live = False  # the client left; finish for the next one
                                self.close_connection = True
                except Exception:
                    if not started:
                        raise
                    self.close_connection = True  # headers are out: cut the connection so the client retries
                    return True
            if sha.hexdigest() != digest:
                if not started:
                    raise ValueError("blob does not match its digest")
                self.close_connection = True
                return True
            os.replace(tmp, file)
            return started
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)

    def reply(self, status, media, data, headers=None):
        self.send_response(status)
        self.send_header("Content-Type", media)
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 128


def serve(root, port=PORT):
    Handler.root = root
    server = Server(("127.0.0.1", port), Handler)

    def watch():
        while active or time.time() - last_used < IDLE:
            time.sleep(5)
        server.shutdown()

    threading.Thread(target=watch, daemon=True).start()
    return server


def up():
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}/v2/", timeout=2) as r:
            return r.read() == b"{}"
    except (OSError, http.client.HTTPException):
        return False


def ensure(root):
    os.makedirs(root, exist_ok=True)
    if not up():
        # Its own session with no inherited files: it must outlive this run and not hold the run's locks.
        with open(os.path.join(root, "log"), "ab") as log:
            subprocess.Popen([sys.executable, os.path.abspath(__file__), "--serve", root], stdin=subprocess.DEVNULL,
                             stdout=log, stderr=log, start_new_session=True, close_fds=True)
        for _ in range(100):
            if up():
                break
            time.sleep(0.1)
        else:
            sys.exit("hub-cache: did not start, see " + os.path.join(root, "log"))
    print(f"127.0.0.1:{PORT}")


def self_test():
    global upstream
    import io
    body, calls = b"x" * 700000, []
    digest = hashlib.sha256(body).hexdigest()
    limited = False

    def fake(path, repo):
        calls.append(path)
        if limited:
            raise urllib.error.HTTPError(path, 429, "limit", {}, io.BytesIO(b"{}"))
        if path.endswith("/nope"):
            raise urllib.error.HTTPError(path, 404, "missing", {}, io.BytesIO(b"{}"))
        data = b"wrong" if path.endswith("f" * 64) else body if "/blobs/" in path else b'{"a":1}'
        r = io.BytesIO(data)
        r.headers = {"Content-Type": "application/x", "Content-Length": str(len(data))}
        return r

    upstream = fake
    with tempfile.TemporaryDirectory() as root:
        server = serve(root, 0)
        threading.Thread(target=server.serve_forever, daemon=True).start()

        def get(path, **headers):
            req = urllib.request.Request(f"http://127.0.0.1:{server.server_port}/v2/{path}", headers=headers)
            try:
                with urllib.request.urlopen(req) as r:
                    return r.status, r.read()
            except urllib.error.HTTPError as e:
                return e.code, e.read()

        for _ in range(2):
            assert get("library/a/manifests/1") == (200, b'{"a":1}')
            assert get("library/a/blobs/sha256:" + digest) == (200, body)
        assert len(calls) == 2, "the second read comes from the cache"
        assert get("library/a/blobs/sha256:" + digest, Range="bytes=699990-") == (206, b"x" * 10)
        assert get("library/a/manifests/nope")[0] == 404
        try:
            get("library/a/blobs/sha256:" + "f" * 64)
        except OSError:
            pass
        assert not os.path.exists(os.path.join(root, "blobs", "f" * 64)), "a wrong blob is never kept"
        limited = True
        tag = os.path.join(root, "manifests", "library/a", "1")
        os.utime(tag, (1, 1))
        assert get("library/a/manifests/1") == (200, b'{"a":1}'), "an old tag is served while Hub refuses"
        assert get("library/b/manifests/1")[0] == 429
        assert get("../../etc/manifests/x")[0] == 404
        server.shutdown()
    print("hub-cache: self-test ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
    elif len(sys.argv) == 3 and sys.argv[1] == "--ensure":
        ensure(os.path.abspath(sys.argv[2]))
    elif len(sys.argv) == 3 and sys.argv[1] == "--serve":
        try:
            server = serve(sys.argv[2])
        except OSError as e:
            sys.exit(f"hub-cache: {e}")  # another run started it first
        server.serve_forever()
    else:
        sys.exit(__doc__)
