import Darwin
import Foundation
import Testing
@testable import NoodleCore
import NoodleModels

/// The Python stand-in for mlx-serve that `RunnerFixture` installs.
extension RunnerFixture {
    static let serverScript = #"""
    #!/usr/bin/python3
    import http.server, json, os, pathlib, signal, sys, threading, time
    args = sys.argv
    test_home = pathlib.Path(os.environ['NOODLE_HOME'])
    with open(test_home / 'starts', 'a') as starts: starts.write(str(os.getpid()) + '\n')
    # A byte per signal, because Python runs its handler once for two that arrive together.
    signal_read, signal_write = os.pipe()
    os.set_blocking(signal_write, False)
    signal.set_wakeup_fd(signal_write)
    def finish():
        # Half a second to finish, as a real server takes to save its chats.
        time.sleep(0.5)
        (test_home / 'stop-signals').write_text(str(len(os.read(signal_read, 16))))
        os._exit(0)
    signal.signal(signal.SIGTERM, lambda number, frame: threading.Thread(target=finish).start())
    def crash_on_request():
        while True:
            if (test_home / 'crash-now').exists():
                (test_home / 'crash-now').unlink()
                os._exit(1)
            time.sleep(0.02)
    threading.Thread(target=crash_on_request, daemon=True).start()
    def option(name): return args[args.index(name) + 1]
    model_dirs = [pathlib.Path(args[i+1]) for i, a in enumerate(args) if a == '--model-dir']
    key = os.environ[option('--api-key-env')]
    loaded = set()
    def context_fits():
        # The file holds the largest context this pretend Mac has room for.
        limit = test_home / 'context-limit'
        return not limit.exists() or int(option('--ctx-size')) <= int(limit.read_text())
    no_context = b'{"error":{"message":"Model load failed: SessionCreateFailed","type":"model_load_failed"}}'
    def models():
        return ([str(p.parent.relative_to(root)) for root in model_dirs for p in root.rglob('model.gguf')]
                + [p.name for root in model_dirs for p in root.iterdir() if p.is_symlink()])
    discovered = models()
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        def log_message(self, *args): pass
        def respond(self, body, status=200, content_type='application/json'):
            self.send_response(status)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        def authorized(self):
            if self.headers.get('Authorization') == 'Bearer ' + key: return True
            self.respond(b'{"error":"unauthorized"}', 401)
            return False
        def do_GET(self):
            if self.authorized(): self.respond(json.dumps({'data':[{'id':m, 'loaded':m in loaded} for m in discovered]}).encode())
        def do_POST(self):
            global discovered
            body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
            if not self.authorized(): return
            request = json.loads(body)
            model = request.get('model')
            if self.path == '/v1/models/rescan':
                discovered = models()
                self.respond(b'{}')
                return
            if self.path == '/v1/load-model':
                if model not in discovered or model == 'fail':
                    self.respond(b'{"error":"cannot load model"}', 400)
                    return
                if (test_home / 'weights-refused').exists():
                    self.respond(b'{"error":{"message":"Not enough free memory to load model","type":"out_of_memory"}}', 503)
                    return
                if not context_fits():
                    self.respond(no_context, 500)
                    return
                loaded.add(model)
                self.respond(json.dumps({'model':{'id':model, 'loaded':True}}).encode())
                return
            if self.path == '/v1/unload-model':
                loaded.discard(model)
                if (pathlib.Path(os.environ['NOODLE_HOME']) / 'reload-on-unload').exists(): loaded.add(model)
                self.respond(json.dumps({'model':{'id':model, 'loaded':False}}).encode())
                return
            if not context_fits():
                loaded.discard(model)
                self.respond(no_context, 500)
                return
            if request.get('stream'):
                first, last = b'data: {"choices":[]}\n\n', b'data: [DONE]\n\n'
                self.send_response(200)
                self.send_header('Content-Type', 'text/event-stream')
                self.send_header('Content-Length', str(len(first) + len(last)))
                self.end_headers()
                self.wfile.write(first)
                self.wfile.flush()
                home = pathlib.Path(os.environ['NOODLE_HOME'])
                (home / 'request-active').touch()
                deadline = time.monotonic() + 15
                while not (home / 'release-response').exists() and time.monotonic() < deadline: time.sleep(0.01)
                self.wfile.write(last)
                return
            self.respond(json.dumps({'choices':[{'message':{'content':'fixture reply: ' + str(model)}}]}).encode())
    http.server.ThreadingHTTPServer(('127.0.0.1', int(option('--port'))), Handler).serve_forever()
    """#
}
