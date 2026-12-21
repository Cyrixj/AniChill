#!/usr/bin/env python3
"""Serves Fixtures/media for the simulator tests, with byte ranges.

/guarded/<file> answers 403 unless the request carries the expected Referer.
/slow/<file> sends data slowly, so a download can be paused midway.
"""
import http.server, os, re, sys, time

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'Fixtures', 'media')
TYPES = {'.m3u8': 'application/vnd.apple.mpegurl', '.ts': 'video/mp2t', '.mp4': 'video/mp4', '.vtt': 'text/vtt'}

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_HEAD(self): self.serve(False)
    def do_GET(self): self.serve(True)

    def fail(self, code):
        self.send_response(code); self.send_header('Content-Length', '0'); self.end_headers()

    def serve(self, body):
        path = self.path.split('?')[0].lstrip('/')
        mode = ''
        for prefix in ('guarded', 'slow'):
            if path.startswith(prefix + '/'): mode, path = prefix, path[len(prefix) + 1:]
        if mode == 'guarded' and self.headers.get('Referer') != 'https://fixtures.example/': return self.fail(403)
        file = os.path.join(ROOT, os.path.basename(path))
        if not os.path.isfile(file): return self.fail(404)
        data = open(file, 'rb').read()
        start, end, code = 0, len(data) - 1, 200
        match = re.match(r'bytes=(\d*)-(\d*)$', self.headers.get('Range', ''))
        if match and any(match.groups()):
            a, b = match.groups()
            start = int(a) if a else max(0, len(data) - int(b))
            end = min(int(b), end) if a and b else end
            if start > end: return self.fail(416)
            code = 206
        self.send_response(code)
        self.send_header('Content-Type', TYPES.get(os.path.splitext(file)[1], 'application/octet-stream'))
        self.send_header('Accept-Ranges', 'bytes'); self.send_header('ETag', '"%d"' % len(data))
        self.send_header('Content-Length', str(end - start + 1))
        if code == 206: self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, end, len(data)))
        self.end_headers()
        if not body: return
        part = data[start:end + 1]
        try:
            if mode == 'slow':
                for i in range(0, len(part), 32768): self.wfile.write(part[i:i + 32768]); time.sleep(.15)
            else: self.wfile.write(part)
        except (BrokenPipeError, ConnectionResetError): pass

    def log_message(self, *args): pass

http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 8123), Handler).serve_forever()
