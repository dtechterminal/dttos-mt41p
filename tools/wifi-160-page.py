#!/usr/bin/env python3
"""The other end of the 160 MHz test (notes/wifi-160-test.md): runs on a PC on the
cable. The phone opens one page and leaves it open; the transfers start from here.

  wifi-160-page.py serve ADDRESS [PORT]     the page, on the PC's address of the cable
  wifi-160-page.py go "round 1" [DOWN UP]   seconds each way, 60 60 when left out
  wifi-160-page.py state                    is the page open, and what came out

Nothing is stored on the phone. The speeds are counted here, without the first
3 seconds of each way.
"""
import json, os, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIR = os.environ.get('W160_PAGE', '/tmp/w160-page')
JOB, SEEN, OUT = (os.path.join(DIR, n) for n in ('job', 'seen', 'results'))
SKIP, STREAMS = 3, 4
PIECE = 8		# MB in one answer: the browser is slow with a stream
BLOCK = os.urandom(1 << 20)
lock = threading.Lock()
count = {}		# (job, way) -> [first second, bytes after SKIP, the last time counted]

PAGE = '''<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width">
<title>WiFi test</title><style>body{font:22px sans-serif;text-align:center;margin:15vh 1em}
#s{font-size:30px;font-weight:bold}</style><p id=s>Connecting</p><p id=t></p>
<p>Leave this page open and the screen on.</p><script>
const S = document.getElementById('s'), T = document.getElementById('t'), N = ''' + str(STREAMS) + ''';
const say = (s, t) => { S.textContent = s; T.textContent = t || ''; };
const sleep = ms => new Promise(r => setTimeout(r, ms));
let last = null;
async function way(job, name, secs) {
	const stop = new AbortController(), end = Date.now() + secs * 1000;
	const timer = setTimeout(() => stop.abort(), secs * 1000), u = '/' + name + '?' + job;
	const body = new Blob([new Uint8Array(4 << 20)]);
	await Promise.all(Array.from({ length: N }, async () => {
		while (Date.now() < end) try {
			if (name == 'up') { await fetch(u, { method: 'POST', body, signal: stop.signal }); continue; }
			await (await fetch(u, { signal: stop.signal })).arrayBuffer();
		} catch (e) { if (Date.now() < end) await sleep(300); }
	}));
	clearTimeout(timer);
}
(async () => { for (;; await sleep(1000)) try {
	const j = await (await fetch('/job', { signal: AbortSignal.timeout(4000) })).json();
	if (last === null) last = j.id;		// not one from before the page was opened
	if (j.id == last) { say('Ready', 'The next transfer starts by itself.'); continue; }
	last = j.id;
	say('Download', j.name); await way(j.id, 'down', j.down);
	say('Upload', j.name); await way(j.id, 'up', j.up);
} catch (e) { say('No connection', 'It goes on by itself when WiFi is back.'); } })();
</script>'''


def read(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write(path, what):
    with open(path + '.new', 'w') as f:
        json.dump(what, f)
    os.replace(path + '.new', path)


def add(key, n):
    now = time.monotonic()
    with lock:
        c = count.setdefault(key, [now, 0, now])
        if now - c[0] >= SKIP:
            c[1] += n
        c[2] = now


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def answer(self, body, kind):
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path, _, job = self.path.partition('?')
        if path == '/':
            return self.answer(PAGE.encode(), 'text/html; charset=utf-8')
        if path == '/job':
            write(SEEN, time.time())
            return self.answer(json.dumps(read(JOB, {'id': 0})).encode(), 'application/json')
        if path != '/down' or not job.isdigit():
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(PIECE * len(BLOCK)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        try:
            for _ in range(PIECE):
                self.wfile.write(BLOCK)
                add((int(job), 'down'), len(BLOCK))
        except OSError:
            self.close_connection = True

    def do_POST(self):
        path, _, job = self.path.partition('?')
        left = int(self.headers.get('Content-Length') or 0)
        if path != '/up' or not job.isdigit() or left > 1 << 26:
            self.close_connection = True
            return self.send_error(404)
        try:
            while left > 0:
                b = self.rfile.read1(min(left, 1 << 18))
                if not b:
                    self.close_connection = True
                    return
                left -= len(b)
                add((int(job), 'up'), len(b))
            self.answer(b'', 'text/plain')
        except OSError:
            self.close_connection = True


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, *a):		# the phone went away
        pass


def results():
    while True:
        time.sleep(1)
        with lock:
            write(OUT, {f'{j} {w}': round(b * 8 / (t - t0 - SKIP) / 1e6)
                        for (j, w), (t0, b, t) in count.items() if t - t0 > SKIP})


def main(a):
    os.makedirs(DIR, exist_ok=True)
    if a[:1] == ['serve'] and len(a) in (2, 3):
        port = int(a[2]) if len(a) == 3 else 8160
        s = Server((a[1], port), Handler)
        threading.Thread(target=results, daemon=True).start()
        print(f'open on the phone: http://{a[1]}:{port}', flush=True)
        s.serve_forever()
    elif a[:1] == ['go'] and len(a) in (2, 4):
        down, up = (int(x) for x in a[2:]) if len(a) == 4 else (60, 60)
        if time.time() - read(SEEN, 0) > 5:
            sys.exit('the page is not open on the phone')
        job = {'id': int(time.time()), 'name': a[1], 'down': down, 'up': up}
        write(JOB, job)
        time.sleep(down + up + 5)
        r = read(OUT, {})
        print('{}: down {} Mbit/s, up {} Mbit/s'.format(
            a[1], *(r.get(f"{job['id']} {w}", '-') for w in ('down', 'up'))))
    elif a == ['state']:
        print('the page is open' if time.time() - read(SEEN, 0) < 5 else 'the page is not open')
        print(json.dumps(read(OUT, {})))
    else:
        sys.exit(__doc__)


main(sys.argv[1:])
