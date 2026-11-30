#!/usr/bin/env python3
"""Dew Mail read tracking: a 1x1 image per tracked email, tracked links, and an API for the app.

  GET  /o/<id>.gif          the invisible image in a tracked email: logs an open
  GET  /c/<id>/<n>          a tracked link: logs a click, then sends the reader on to the link the app registered
  POST /v1/messages         (app, with the key) registers a tracked email and its links
  GET  /v1/events?since=t   (app, with the key) opens and clicks since t (seconds since 1970)
  GET  /v1/health

Opens are graded, so the app can say how sure it is: Gmail fetches the image through Google's proxy only when someone
opens the email (real open); Apple Mail's privacy protection pre-loads every image with a bare "Mozilla/5.0" (only
"delivered"); anything within 10 s of sending is the sender's own client (ignored). Clicks are always real.
Only links registered by the app redirect, so this can't be used as an open redirect.

Each open and click also records the kind of device (iphone, ipad, android, mac, pc, gmail, apple-private, unknown),
worked out from the User-Agent, which itself is never stored. Gmail and Apple Mail fetch images through their own
servers, so for those the device stays hidden ("gmail", "apple-private"); clicks come from the reader's own browser.
"""
from __future__ import annotations
import json, os, re, sqlite3, time, hmac, base64
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

KEY = os.environ["DEWMAIL_KEY"]
DB = sqlite3.connect(os.environ.get("DEWMAIL_DB", "/data/track.sqlite"), check_same_thread=False, isolation_level=None)
DB.execute("PRAGMA journal_mode=WAL")
DB.execute("CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, sent REAL, links TEXT)")
DB.execute("CREATE TABLE IF NOT EXISTS events (seq INTEGER PRIMARY KEY, id TEXT, kind TEXT, at REAL, detail TEXT)")
if "device" not in [row[1] for row in DB.execute("PRAGMA table_info(events)")]:
    DB.execute("ALTER TABLE events ADD COLUMN device TEXT")
GIF = base64.b64decode("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
ID = re.compile(r"^[A-Za-z0-9_-]{16,64}$")


def grade(agent: str, since_send: float) -> str | None:
    if since_send < 10:
        return None                      # the sender's own mail app showing what was just sent
    if "GoogleImageProxy" in agent:
        return "opened"                  # Gmail only fetches when the email is opened
    if agent.strip() == "Mozilla/5.0":
        return "delivered"               # Apple Mail Privacy Protection pre-loading
    return "opened"


def device(agent: str) -> str:
    """The kind of device behind a User-Agent (only this word is kept, never the User-Agent)."""
    a = agent.lower()
    if "googleimageproxy" in a or "ggpht.com" in a:
        return "gmail"                   # Google's image proxy: the reader's device is hidden
    if agent.strip() == "Mozilla/5.0":
        return "apple-private"           # Apple Mail Privacy Protection: hidden too
    if "ipad" in a:
        return "ipad"
    if "iphone" in a or "ipod" in a:
        return "iphone"
    if "android" in a:
        return "android"
    if "macintosh" in a or "mac os x" in a:
        return "mac"
    if "windows" in a or "linux" in a or "cros" in a or "outlook" in a or "ms-office" in a:
        return "pc"
    return "unknown"


class Handler(BaseHTTPRequestHandler):
    server_version = "dewmail"

    def log_message(self, *args):        # no access log: nothing about readers is kept beyond the events below
        pass

    def send(self, code, body=b"", kind="application/json", headers=()):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate, private")
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def authorised(self):
        given = self.headers.get("Authorization", "").removeprefix("Bearer ").strip()
        return hmac.compare_digest(given, KEY)

    def event(self, message, kind, detail=""):
        DB.execute("INSERT INTO events (id, kind, at, detail, device) VALUES (?, ?, ?, ?, ?)",
                   (message, kind, time.time(), detail, device(self.headers.get("User-Agent", ""))))

    def do_GET(self):
        url = urlparse(self.path)
        parts = url.path.strip("/").split("/")
        if parts[0] == "o" and len(parts) == 2 and parts[1].endswith(".gif"):
            message = parts[1][:-4]
            row = DB.execute("SELECT sent FROM messages WHERE id = ?", (message,)).fetchone() if ID.match(message) else None
            if row:
                kind = grade(self.headers.get("User-Agent", ""), time.time() - row[0])
                if kind:
                    self.event(message, kind)
            return self.send(200, GIF, "image/gif")
        if parts[0] == "c" and len(parts) == 3 and ID.match(parts[1]) and parts[2].isdigit():
            row = DB.execute("SELECT links FROM messages WHERE id = ?", (parts[1],)).fetchone()
            links = json.loads(row[0]) if row else []
            index = int(parts[2])
            if index < len(links):
                self.event(parts[1], "clicked", links[index])
                return self.send(302, headers=[("Location", links[index])])
            return self.send(404, b"Not found", "text/plain")
        if url.path == "/v1/health":
            return self.send(200, b'{"ok":true}')
        if url.path == "/v1/events":
            if not self.authorised():
                return self.send(401, b'{"error":"key"}')
            since = float(parse_qs(url.query).get("since", ["0"])[0])
            rows = DB.execute("SELECT id, kind, at, detail, device FROM events WHERE at > ? ORDER BY at LIMIT 1000", (since,)).fetchall()
            events = [{"id": r[0], "kind": r[1], "at": r[2], "detail": r[3], "device": r[4]} for r in rows]
            return self.send(200, json.dumps({"events": events, "now": time.time()}).encode())
        self.send(404, b"Not found", "text/plain")

    def do_POST(self):
        if self.path != "/v1/messages":
            return self.send(404, b"Not found", "text/plain")
        if not self.authorised():
            return self.send(401, b'{"error":"key"}')
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 200_000)))
            message, links = body["id"], body.get("links", [])
            if not ID.match(message) or not all(isinstance(l, str) and l.startswith(("http://", "https://")) for l in links):
                raise ValueError
        except Exception:
            return self.send(400, b'{"error":"bad request"}')
        DB.execute("INSERT OR REPLACE INTO messages (id, sent, links) VALUES (?, ?, ?)", (message, time.time(), json.dumps(links[:200])))
        self.send(200, b'{"ok":true}')


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
