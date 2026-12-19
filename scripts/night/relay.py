#!/usr/bin/env python3
"""relay.py <upstream> <dir>: local HTTP relay that RECORDS what bob answers.

Why (2026-12-09): OpenCode batches of the night swell to 4–12 GiB within
a few seconds, right after a short answer from qwen4, without asking bob
anything more (memory-guard.sh kills them now). Neither OpenCode nor Ollama
keeps the text of that answer. The relay sits between OpenCode and bob,
passes everything through unchanged, and writes each exchange:

  <dir>/<batch>/<n>.req.json.gz   the request (the whole context: enough to replay it)
  <dir>/<batch>/<n>.resp          the raw answer (the SSE stream as is)

<batch> is read from <dir>/current on each request; session.sh writes it before
each batch and afterwards deletes the directory of a batch that ended normally:
only the batches the guard killed remain.

Writes the listening port on stdout, then serves until killed.
Standard library only; upstream over http:// (bob on the LAN).
"""
import gzip
import http.client
import os
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UPSTREAM = urllib.parse.urlsplit(sys.argv[1].rstrip("/"))
DIR = sys.argv[2]
lock = threading.Lock()
counter = [0]
SKIP = {"connection", "keep-alive", "transfer-encoding", "content-length", "host"}


def current_batch():
    try:
        with open(os.path.join(DIR, "current")) as f:
            return os.path.basename(f.read().strip()) or "no-batch"
    except OSError:
        return "no-batch"


class Relay(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"  # one answer = one connection: the end of the stream is the close

    def log_message(self, *a):
        pass

    def _relay(self, method):
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else None
        with lock:
            counter[0] += 1
            num = counter[0]
        trace = None
        if method == "POST":
            d = os.path.join(DIR, current_batch())
            os.makedirs(d, exist_ok=True)
            base = os.path.join(d, "%04d" % num)
            with gzip.open(base + ".req.json.gz", "wb") as f:
                f.write(body or b"")
            trace = open(base + ".resp", "wb")
        headers = {k: v for k, v in self.headers.items() if k.lower() not in SKIP}
        c = http.client.HTTPConnection(UPSTREAM.hostname, UPSTREAM.port or 80, timeout=1800)
        try:
            c.request(method, self.path, body=body, headers=headers)
            r = c.getresponse()
            self.send_response(r.status, r.reason)
            for k, v in r.getheaders():
                if k.lower() not in SKIP:
                    self.send_header(k, v)
            self.send_header("Connection", "close")
            self.end_headers()
            while True:
                chunk = r.read1(65536)
                if not chunk:
                    break
                if trace:
                    trace.write(chunk)
                    trace.flush()
                self.wfile.write(chunk)
                self.wfile.flush()
        except (OSError, http.client.HTTPException) as e:
            if trace:
                trace.write(("\n[relay] error: %r\n" % e).encode())
            try:
                self.send_error(502, "relay: %s" % e)
            except OSError:
                pass
        finally:
            c.close()
            if trace:
                trace.close()

    def do_GET(self):
        self._relay("GET")

    def do_POST(self):
        self._relay("POST")


server = ThreadingHTTPServer(("127.0.0.1", 0), Relay)
server.daemon_threads = True
print(server.server_address[1], flush=True)
server.serve_forever()
