#!/usr/bin/env python3
"""Dew Mail read tracking: a 1x1 image per tracked email, tracked links, and an API for the app.

  GET  /o/<id>.gif          the invisible image in a tracked email: logs an open
  GET  /c/<id>/<n>          a tracked link: logs a click, then sends the reader on to the link the app registered
  POST /v1/messages         (app, with the key) registers a tracked email, its links, and (to be told) its alerts
  POST /v1/devices          (app, with the key) an iPhone's push address, for those alerts
  POST /v1/gmail            (app, with the key) turns new-mail alerts on (a header-only Gmail grant) or off
  GET  /v1/events?since=t   (app, with the key) opens and clicks since t (seconds since 1970)
  POST /v1/tracked          (app, with the key) the shared record of a tracked sent email (see below)
  GET  /v1/tracked?since=t  (app, with the key) tracked emails new or changed since t, each with its news
  POST /v1/senders          (app, with the key) block or mute a sender, or neither again
  GET  /v1/senders          (app, with the key) every blocked and muted sender
  GET  /v1/health

Alerts: when an email you asked to be told about is first opened, or a link in it first clicked, every registered
iPhone gets a push at once (through Apple's push service, with the team's key in APNS_KEY_FILE), even when locked and
with Dew Mail closed. The wording comes from the app, so the server never needs to know more than that.

New mail: with new-mail alerts on, the server asks Gmail every 20 seconds what's arrived (with a grant that can only
see headers: who from, the subject, labels; never what an email says) and pushes each new unread inbox email that
isn't from you. Nothing about the emails is kept, beyond which ones it has already told you about.

Opens are graded, so the app can say how sure it is: Gmail fetches the image through Google's proxy only when someone
opens the email (real open); Apple Mail's privacy protection pre-loads every image with a bare "Mozilla/5.0" (only
"delivered"); anything within 10 s of sending is the sender's own client (ignored). Clicks are always real.
Only links registered by the app redirect, so this can't be used as an open redirect.

The shared record: every device (Mac, iPhone, Windows) tells the server about each tracked email once Gmail has given
it an ID, and reads them all back from here, so they all show the same thing. POST one record, or {"records": [...]}:
  {"message": Gmail message ID, "thread": Gmail thread ID, "track": the email's tracking ID, "subject": "...",
   "to": "Sarah Mitchell, Tom" (as shown), "notify": true/false, "sent": seconds since 1970,
   "people": [{"track": tracking ID, "name": "...", "email": "..."}]  (tracked per person: one copy each)}
or {"message": ..., "gone": true} to forget one everywhere. A record sent again replaces the last (sent time and
thread are kept if left out). GET /v1/tracked?since=t answers {"records": [...], "next": t2, "more": false}: ask
again with since=t2 (at once while "more"); since=0 is everything. Each record comes back with "pushes" (the server
alerts the iPhone itself) and "tracking", worked out here from the opens and clicks:
  {"status": 0 sent / 1 delivered / 2 opened / 3 clicked, "opens": n, "openedAt": t or null, "clicked": last link's
   last part or null, "notify": bool, "events": newest 30 [{"kind", "at", "detail", "device", "who": person's email}],
   "recipients": per person [{"trackID", "name", "email", "status", "opens", "openedAt"}] or null}
A record's "updated" changes when it's sent again or something happens to it, which is what "since" looks at.

Your other accounts: POST /v1/watch {"accounts": [...], "keep": [keys]} watches each account given (replacing what it
had for that key) and stops watching any not given or kept. One account:
  {"key": "ab12cd", "kind": "imap", "host": "imap.mail.me.com", "port": 993, "user": "...", "password": app password,
   "me": [your addresses]}   (iCloud and other mailboxes: the inbox is watched with IMAP IDLE, so alerts come at once)
  {"key": "ab12cd", "kind": "gmail", "refresh": a header-only grant, "client": "...", "me": [...]}   (more Google
   accounts, asked like the main one)
Passwords and grants are kept encrypted with a key made from DEWMAIL_KEY. GET /v1/watch lists the keys watched and
how each is doing (never the passwords). Each alert names its account the way the app does ("~ab12cd~…" IDs) and
carries the account in "filter-criteria", so a Focus that leaves an account out keeps its alerts quiet; the main
Gmail account's are "main". For IMAP, only the headers are read to say who it's from and what about, and the start of
the text for the preview line; nothing is kept beyond which emails it has already told you about.

Focus: POST /v1/focus {"accounts": [keys] or null} from the iPhone when a Focus with a Dew Mail filter comes on or
goes off ("main" for the main Gmail account). While it's on, alerts for the other accounts are sent quietly (to
Notification Centre, without a sound or banner): the same as iOS does with the "filter-criteria", for when it doesn't.

Blocked and muted senders, shared by every device: {"address": "bob@example.com", "rule": "block" | "mute" | null}
(null: neither any more), or {"senders": [...]} for several. GET answers {"senders": {"bob@example.com": "block", ...}}.
Each app does what the rule means with whichever email provider the account is on (blocked: straight to the Bin;
muted: no alert, not on the badge); the server leaves both out of its new-mail alerts.

Each open and click also records the kind of device (iphone, ipad, android, mac, pc, gmail, apple-private, unknown),
worked out from the User-Agent, which itself is never stored. Gmail and Apple Mail fetch images through their own
servers, so for those the device stays hidden ("gmail", "apple-private"); clicks come from the reader's own browser.
"""
from __future__ import annotations
import html, json, os, re, sqlite3, time, hmac, base64, threading
from email.utils import parseaddr
from email.header import decode_header, make_header
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

KEY = os.environ["DEWMAIL_KEY"]
DB = sqlite3.connect(os.environ.get("DEWMAIL_DB", "/data/track.sqlite"), check_same_thread=False, isolation_level=None)
DB.execute("PRAGMA journal_mode=WAL")
DB.execute("CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, sent REAL, links TEXT)")
DB.execute("CREATE TABLE IF NOT EXISTS events (seq INTEGER PRIMARY KEY, id TEXT, kind TEXT, at REAL, detail TEXT)")
if "device" not in [row[1] for row in DB.execute("PRAGMA table_info(events)")]:
    DB.execute("ALTER TABLE events ADD COLUMN device TEXT")
if "alert" not in [row[1] for row in DB.execute("PRAGMA table_info(messages)")]:
    DB.execute("ALTER TABLE messages ADD COLUMN alert TEXT")   # {"opened": "...", "clicked": "..."} if you're told
DB.execute("CREATE TABLE IF NOT EXISTS devices (token TEXT PRIMARY KEY, env TEXT, added REAL)")
DB.execute("CREATE TABLE IF NOT EXISTS pushed (id TEXT, kind TEXT, PRIMARY KEY (id, kind))")
DB.execute("CREATE TABLE IF NOT EXISTS gmail (one INTEGER PRIMARY KEY CHECK (one = 1), client TEXT, refresh TEXT, "
           "me TEXT, history TEXT)")
DB.execute("CREATE TABLE IF NOT EXISTS tracked (message TEXT PRIMARY KEY, thread TEXT, track TEXT, subject TEXT, "
           "recipient TEXT, people TEXT, notify INTEGER, sent REAL, updated REAL, gone INTEGER NOT NULL DEFAULT 0)")
DB.execute("CREATE INDEX IF NOT EXISTS tracked_updated ON tracked (updated)")
DB.execute("CREATE TABLE IF NOT EXISTS tracked_ids (track TEXT PRIMARY KEY, message TEXT)")   # every copy's ID → email
DB.execute("CREATE INDEX IF NOT EXISTS events_id ON events (id)")
DB.execute("CREATE TABLE IF NOT EXISTS senders (address TEXT PRIMARY KEY, rule TEXT NOT NULL, updated REAL)")
DB.execute("CREATE TABLE IF NOT EXISTS focus (one INTEGER PRIMARY KEY CHECK (one = 1), accounts TEXT, updated REAL)")
DB.execute("CREATE TABLE IF NOT EXISTS watches (key TEXT PRIMARY KEY, kind TEXT NOT NULL, secret BLOB NOT NULL, "
           "state TEXT, problem TEXT, added REAL)")   # your other accounts (secret: encrypted settings and password)
LOCK = threading.Lock()   # one connection shared by the request threads
GIF = base64.b64decode("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")
ID = re.compile(r"^[A-Za-z0-9_-]{16,64}$")
# A sent email's (or conversation's) ID as the app names it: Gmail's own for the main account; "~<account>~…" for the
# others ("~ab12cd~m~3fv7ya18hlxxh" in iCloud, "~ab12cd~1a26…" in another Google account).
GMAIL_ID = re.compile(r"^[A-Za-z0-9_~-]{6,160}$")
STATUS = {"sent": 0, "delivered": 1, "opened": 2, "clicked": 3}


# Apple's push service: the team's key signs a short-lived token for each batch of pushes.
APNS_KEY_FILE = os.environ.get("APNS_KEY_FILE", "")
APNS_KEY_ID = os.environ.get("APNS_KEY_ID", "")
APNS_TEAM_ID = os.environ.get("APNS_TEAM_ID", "")
APNS_TOPIC = os.environ.get("APNS_TOPIC", "com.automate.dewmail")
TOKEN = re.compile(r"^[0-9a-f]{64,200}$")
_jwt = {"value": "", "made": 0.0}


def apns_token() -> str:
    import jwt                           # PyJWT (with cryptography for ES256)
    if time.time() - _jwt["made"] > 40 * 60:   # Apple wants a fresh one at least hourly, and not more than every 20 min
        with open(APNS_KEY_FILE) as f:
            secret = f.read()
        _jwt["value"] = jwt.encode({"iss": APNS_TEAM_ID, "iat": int(time.time())}, secret, algorithm="ES256",
                                   headers={"kid": APNS_KEY_ID})
        _jwt["made"] = time.time()
    return _jwt["value"]


def push(message: str, kind: str, body: str):
    """A tracking alert: an email of yours opened, or a link in it clicked."""
    send_push({"aps": {"alert": {"title": "Link clicked" if kind == "clicked" else "Email read", "body": body},
                       "sound": "default", "thread-id": "tracking"}, "track": message}, f"{message}.{kind}")


def send_push(payload: dict, collapse: str, background: bool = False):
    """Sends an alert to every registered iPhone; forgets ones Apple says are gone. `background`: a silent push that
    wakes the app briefly instead (Apple wants it marked as such, at low priority)."""
    if not (APNS_KEY_FILE and APNS_KEY_ID and APNS_TEAM_ID):
        return
    import httpx                         # HTTP/2, which Apple's push service requires
    with LOCK:
        devices = DB.execute("SELECT token, env FROM devices").fetchall()
    try:
        with httpx.Client(http2=True, timeout=10) as client:
            for token, env in devices:
                host = "api.sandbox.push.apple.com" if env == "sandbox" else "api.push.apple.com"
                reply = client.post(f"https://{host}/3/device/{token}", json=payload, headers={
                    "authorization": f"bearer {apns_token()}", "apns-topic": APNS_TOPIC,
                    "apns-push-type": "background" if background else "alert",
                    "apns-priority": "5" if background else "10", "apns-collapse-id": collapse[:64]})
                if reply.status_code == 410 or (reply.status_code == 400 and "BadDeviceToken" in reply.text):
                    with LOCK:
                        DB.execute("DELETE FROM devices WHERE token = ?", (token,))
                elif reply.status_code != 200:
                    print("push", reply.status_code, reply.text[:200])
    except Exception as error:           # never let a push problem get in the way of tracking
        print("push failed:", error)


# New mail: Gmail asked every 20 seconds, with a header-only grant.
GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me"
_google = {"token": "", "until": 0.0}


class MainGmail:
    """The Google account you sign in with: its grant and place are in the gmail table. Its IDs have no prefix."""
    prefix, focus = "", "main"

    def __init__(self):
        self.cache = _google

    def grant(self):
        with LOCK:
            row = DB.execute("SELECT client, refresh, me, history FROM gmail").fetchone()
        return None if not row else {"client": row[0], "refresh": row[1], "me": json.loads(row[2] or "[]"), "history": row[3]}

    def save_history(self, history):
        with LOCK:
            DB.execute("UPDATE gmail SET history = ?", (history,))

    def withdrawn(self):
        with LOCK:
            DB.execute("DELETE FROM gmail")


def gmail_get(client, source, path: str, params=None):
    grant = source.grant()
    if not grant:
        return None
    if time.time() > source.cache["until"]:
        reply = client.post("https://oauth2.googleapis.com/token", data={
            "client_id": grant["client"], "refresh_token": grant["refresh"], "grant_type": "refresh_token"})
        if reply.status_code != 200:
            print("gmail sign-in:", source.focus, reply.status_code, reply.text[:200])
            if "invalid_grant" in reply.text:   # withdrawn: stop until the app turns it on again
                source.withdrawn()
            return None
        source.cache["token"] = reply.json()["access_token"]
        source.cache["until"] = time.time() + reply.json().get("expires_in", 3600) - 120
    return client.get(GMAIL + path, params=params, headers={"authorization": "Bearer " + source.cache["token"]})


def header(message: dict, name: str) -> str:
    for h in message.get("payload", {}).get("headers", []):
        if h.get("name", "").lower() == name.lower():
            try:
                return str(make_header(decode_header(h.get("value", ""))))
            except Exception:
                return h.get("value", "")
    return ""


def preview(snippet: str) -> str:
    """Gmail's preview line as text: it comes HTML-escaped, sometimes twice ("&amp;#128522;" for 😊), so it's undone
    until it stops changing; then cut to 180 characters without splitting an emoji."""
    for _ in range(2):
        plain = html.unescape(snippet)
        if plain == snippet:
            break
        snippet = plain
    snippet = snippet.replace("\xa0", " ").strip()
    if len(snippet) > 180:
        cut = 180
        # Don't leave half an emoji: skin tones, joins (‍) and variation selectors belong to the character before.
        while cut > 0 and (0xFE00 <= ord(snippet[cut]) <= 0xFE0F or 0x1F3FB <= ord(snippet[cut]) <= 0x1F3FF
                           or snippet[cut] == "\u200d" or snippet[cut - 1] == "\u200d"):
            cut -= 1
        snippet = snippet[:cut].rstrip() + "…"
    return snippet


def check_mail(client, source):
    grant = source.grant()
    if not grant:
        return
    me = set(grant["me"])
    if not grant["history"]:             # first time: start from now, without telling you about old mail
        profile = gmail_get(client, source, "/profile")
        if profile is not None and profile.status_code == 200:
            source.save_history(profile.json()["historyId"])
        return
    # New mail, and mail dealt with anywhere (read, archived, deleted, spam), so the iPhone can clear its alerts.
    reply = gmail_get(client, source, "/history", [("startHistoryId", grant["history"]), ("historyTypes", "messageAdded"),
                                                   ("historyTypes", "labelRemoved"), ("historyTypes", "labelAdded"),
                                                   ("historyTypes", "messageDeleted")])
    if reply is None:
        return
    if reply.status_code == 404:         # too far back for Gmail: start again from now
        source.save_history(None)
        return
    if reply.status_code != 200:
        print("gmail history:", source.focus, reply.status_code, reply.text[:200])
        return
    data = reply.json()
    history = data.get("history", [])
    added = [m["message"] for h in history for m in h.get("messagesAdded", [])]
    for new in added:
        labels = set(new.get("labelIds", []))
        if "INBOX" not in labels or "UNREAD" not in labels or labels & {"SENT", "DRAFT", "SPAM", "TRASH"}:
            continue
        with LOCK:
            fresh = DB.execute("INSERT OR IGNORE INTO pushed (id, kind) VALUES (?, 'mail')",
                               (source.prefix + new["id"],)).rowcount == 1
        if not fresh:
            continue
        full = gmail_get(client, source, f"/messages/{new['id']}", [("format", "metadata"), ("metadataHeaders", "From"),
                                                                     ("metadataHeaders", "Subject")])
        if full is None or full.status_code != 200:
            continue
        message = full.json()
        name, address = parseaddr(header(message, "From"))
        if address.lower() in me:
            continue
        if quiet_sender(address):            # blocked or muted: no alert
            continue
        thread = message.get("threadId", new.get("threadId", ""))
        mail_alert(source.focus, source.prefix + thread, source.prefix + new["id"], name or address,
                   header(message, "Subject"), preview(message.get("snippet") or ""))
    tidy_alerts(history, source.prefix)
    if data.get("historyId"):
        source.save_history(data["historyId"])


def quiet_sender(address: str) -> bool:
    with LOCK:
        return DB.execute("SELECT 1 FROM senders WHERE address = ?", (address.lower(),)).fetchone() is not None


def mail_alert(focus: str, thread: str, message: str, sender: str, subject: str, snippet: str):
    """A new email's alert. "filter-criteria": its account, for Focus filters; "category": the app's Archive, Mark as
    Read and Reply buttons."""
    alert = {"title": sender or "New email", "body": subject or "(No subject)"}
    if snippet:
        alert["subtitle"], alert["body"] = alert["body"], snippet
    aps = {"alert": alert, "sound": "default", "thread-id": thread, "category": "mail", "filter-criteria": focus}
    if not in_focus(focus):
        # Outside the Focus that's on: into Notification Centre quietly, no sound, banner or lit screen.
        aps["interruption-level"] = "passive"
        del aps["sound"]
        print("quiet alert:", focus, "is outside the Focus")
    send_push({"aps": aps, "thread": thread, "message": message}, "mail." + message[-50:])


def in_focus(account: str) -> bool:
    """Whether the Focus that's on shows this account (every account when there's no Focus filter)."""
    with LOCK:
        row = DB.execute("SELECT accounts FROM focus").fetchone()
    shown = json.loads(row[0]) if row and row[0] else None
    return shown is None or account in shown


def tidy_alerts(history: list, prefix: str = ""):
    """Conversations you were alerted about and have since dealt with (read, archived, deleted, marked as spam, here
    or on any device): a silent push tells the iPhone, which takes their alerts off the lock screen."""
    dealt = [m["message"] for h in history for m in h.get("labelsRemoved", [])
             if set(m.get("labelIds", [])) & {"UNREAD", "INBOX"}]
    dealt += [m["message"] for h in history for m in h.get("labelsAdded", [])
              if set(m.get("labelIds", [])) & {"TRASH", "SPAM"}]
    dealt += [m["message"] for h in history for m in h.get("messagesDeleted", [])]
    threads = set()
    for message in dealt:
        with LOCK:
            alerted = DB.execute("SELECT 1 FROM pushed WHERE id = ? AND kind = 'mail'",
                                 (prefix + message.get("id", ""),)).fetchone()
        if alerted and message.get("threadId"):
            threads.add(prefix + message["threadId"])
    tidy(threads)


def tidy(threads):
    if threads:
        send_push({"aps": {"content-available": 1}, "tidy": sorted(threads)}, "tidy", background=True)


def watch_mail():
    import httpx
    main = MainGmail()
    with httpx.Client(timeout=20) as client:
        while True:
            for source in [main] + google_watches():
                try:
                    check_mail(client, source)
                except Exception as error:   # keep going: a bad moment with Gmail shouldn't stop the alerts
                    print("gmail check failed:", source.focus, error)
            time.sleep(20)


# Your other accounts. Their settings (with the password or grant) are sealed with AES-GCM under a key made from
# DEWMAIL_KEY, so a copy of the database alone gives nothing away.
def _box():
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    import hashlib
    return AESGCM(hashlib.sha256(b"dewmail watch\0" + KEY.encode()).digest())


def seal(settings: dict) -> bytes:
    nonce = os.urandom(12)
    return nonce + _box().encrypt(nonce, json.dumps(settings).encode(), None)


def unseal(blob: bytes) -> dict:
    return json.loads(_box().decrypt(blob[:12], blob[12:], None))


def watch_rows(kind: str):
    with LOCK:
        rows = DB.execute("SELECT key, secret, added FROM watches WHERE kind = ?", (kind,)).fetchall()
    found = []
    for key, secret, added in rows:
        try:
            found.append((key, unseal(secret), added))
        except Exception as error:
            print("watch", key, "can't be read:", error)
    return found


def watch_state(key: str) -> dict:
    with LOCK:
        row = DB.execute("SELECT state FROM watches WHERE key = ?", (key,)).fetchone()
    return json.loads(row[0]) if row and row[0] else {}


def save_watch_state(key: str, state: dict, problem: str | None = None):
    with LOCK:
        DB.execute("UPDATE watches SET state = ?, problem = ? WHERE key = ?", (json.dumps(state), problem, key))


_google_tokens: dict[str, dict] = {}


class OtherGmail:
    """Another Google account, through its own header-only grant. Its IDs start "~<key>~", as in the app."""

    def __init__(self, key: str, settings: dict):
        self.key, self.settings = key, settings
        self.prefix, self.focus = f"~{key}~", key
        self.cache = _google_tokens.setdefault(key + settings.get("refresh", "")[-12:], {"token": "", "until": 0.0})

    def grant(self):
        if not self.settings.get("refresh"):
            return None
        return {"client": self.settings.get("client", ""), "refresh": self.settings["refresh"],
                "me": self.settings.get("me", []), "history": watch_state(self.key).get("history")}

    def save_history(self, history):
        state = watch_state(self.key)
        state["history"] = history
        save_watch_state(self.key, state)

    def withdrawn(self):
        save_watch_state(self.key, {}, "Google withdrew the grant: turn instant alerts on again in Dew Mail.")
        self.settings["refresh"] = ""
        with LOCK:
            DB.execute("DELETE FROM watches WHERE key = ?", (self.key,))


def google_watches():
    return [OtherGmail(key, settings) for key, settings, _ in watch_rows("gmail")]


def fnv(text: str) -> str:
    """The app's short name for an email or conversation (FNV-1a, in base 36), so a tap opens the right one."""
    value = 0xcbf29ce484222325
    for byte in text.encode():
        value = ((value ^ byte) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    out = ""
    while True:
        value, rest = divmod(value, 36)
        out = digits[rest] + out
        if not value:
            return out


MESSAGE_IDS = re.compile(r"<[^<>]*>")


def mail_text(raw: bytes) -> str:
    """The start of an email's words, for the preview line: its plain text, else its HTML without the tags."""
    import email, email.policy
    try:
        message = email.message_from_bytes(raw, policy=email.policy.default)
        part = message.get_body(preferencelist=("plain", "html"))
        if part is None:
            return ""
        # Decoded here rather than by get_content(), which gives up on text cut off part-way (as it is here).
        raw_text = part.get_payload(decode=False)
        raw_text = raw_text if isinstance(raw_text, str) else ""
        encoding = str(part.get("Content-Transfer-Encoding", "")).strip().lower()
        if encoding == "base64":
            letters = re.sub(r"[^A-Za-z0-9+/]", "", raw_text)
            data = base64.b64decode(letters[:len(letters) // 4 * 4])
        else:
            data = part.get_payload(decode=True) or b""
        charset = part.get_content_charset() or "utf-8"
        try:
            words = data.decode("cp1252" if charset in ("iso-8859-1", "latin-1", "us-ascii") else charset, "replace")
        except LookupError:
            words = data.decode("utf-8", "replace")
        if part.get_content_type() == "text/html":
            words = re.sub(r"(?is)<(style|script|head)\b.*?(</\1>|$)", " ", words)
            words = html.unescape(re.sub(r"<[^>]+>", " ", words))
        # Quoted replies and signatures' dashes aren't news.
        lines = [line for line in words.splitlines() if not line.lstrip().startswith(">")]
        words = re.sub(r"[-_=*~]{4,}", " ", " ".join(lines))   # rules drawn with dashes aren't words
        return re.sub(r"\s+", " ", words).strip()
    except Exception:
        return ""


class IMAPWatch(threading.Thread):
    """Watches one account's inbox: IMAP IDLE tells it the moment something changes; then it looks for new unread
    email to alert you about, and for ones it alerted you about that you've since read or moved, to tidy away."""

    def __init__(self, key: str, settings: dict, added: float):
        super().__init__(daemon=True)
        self.key, self.settings, self.added = key, settings, added
        self.stopped = False
        self.imap = None

    def stop(self):
        self.stopped = True
        try:
            if self.imap:
                self.imap.shutdown()
        except Exception:
            pass

    def run(self):
        wait = 5
        while not self.stopped:
            try:
                self.watch()
                wait = 5
            except Exception as error:
                if self.stopped:
                    break
                problem = str(error)[:200] or type(error).__name__
                print("imap", self.key, "-", problem)
                save_watch_state(self.key, watch_state(self.key), problem)
                # Wrong password: no point asking again soon.
                time.sleep(1800 if "AUTHENTICATIONFAILED" in problem.upper() or "LOGIN" in problem.upper() else wait)
                wait = min(wait * 2, 300)

    def watch(self):
        import imaplib, ssl
        s = self.settings
        port = int(s.get("port") or 993)
        if port == 993:
            self.imap = imaplib.IMAP4_SSL(s["host"], port, ssl_context=ssl.create_default_context(), timeout=60)
        else:
            self.imap = imaplib.IMAP4(s["host"], port, timeout=60)
            self.imap.starttls(ssl.create_default_context())
        try:
            self.imap.login(s["user"], s["password"])
            self.gmail = b"X-GM-EXT-1" in b" ".join(c.encode() if isinstance(c, str) else c for c in self.imap.capabilities)
            self.imap.select("INBOX", readonly=True)
            self.validity = int((self.imap.response("UIDVALIDITY")[1] or [b"0"])[-1] or 0)
            save_watch_state(self.key, watch_state(self.key), None)
            while not self.stopped:
                self.check()
                # IDLE until something happens (or 9 minutes, to keep the connection fresh), then look again.
                with self.imap.idle(duration=9 * 60) as idler:
                    for _ in idler.burst(interval=2):
                        pass
        finally:
            try:
                self.imap.logout()
            except Exception:
                pass

    def fetch(self, uids: list[int], items: str) -> dict[int, dict]:
        """{uid: {"meta": b"...", "data": b"..."}} for a FETCH ("data": its sections' text, one after the other)."""
        typ, data = self.imap.uid("FETCH", ",".join(map(str, uids)), items)
        found, current = {}, None
        for item in data or []:
            # With a section's text it's (meta, text); without, the line alone. A second section's meta doesn't
            # repeat the UID: it belongs to the email before.
            meta, text = item if isinstance(item, tuple) else (item, b"")
            uid = re.search(rb"UID (\d+)", meta or b"")
            if uid:
                current = int(uid.group(1))
                found[current] = {"meta": meta, "data": b""}
            if current is not None and isinstance(item, tuple):
                found[current]["data"] += text
                if b"X-GM-THRID" in (meta or b"") and not uid:
                    found[current]["meta"] += meta
        return found

    def check(self):
        state = watch_state(self.key)
        validity = self.validity
        if state.get("validity") != validity or "last" not in state:
            # First time (or the inbox was rebuilt): start from now, without telling you about old mail.
            typ, data = self.imap.uid("SEARCH", "ALL")
            uids = [int(u) for u in (data[0] or b"").split()] if typ == "OK" else []
            state = {"validity": validity, "last": max(uids, default=0), "alerted": []}
            save_watch_state(self.key, state)
            return
        last = state["last"]
        typ, data = self.imap.uid("SEARCH", f"UID {last + 1}:*")
        new = sorted(u for u in (int(x) for x in (data[0] or b"").split()) if u > last) if typ == "OK" else []
        alerted = state.get("alerted", [])
        if new:
            state["last"] = new[-1]
            me = {a.lower() for a in self.settings.get("me", [])}
            sizes = self.fetch(new[-20:], "(UID FLAGS)")
            for uid in new[-20:]:
                meta = sizes.get(uid, {}).get("meta", b"")
                if not meta or b"\\Seen" in meta:
                    continue
                # The headers and the start of the text (enough for the preview line, without the pictures).
                got = self.fetch([uid], f"(UID{' X-GM-THRID' if self.gmail else ''} BODY.PEEK[HEADER] BODY.PEEK[TEXT]<0.30000>)").get(uid)
                if not got:
                    continue
                import email, email.policy
                headers = email.message_from_bytes(got["data"], policy=email.policy.default)
                name, address = parseaddr(str(headers.get("From", "")))
                if address.lower() in me or quiet_sender(address):
                    continue
                own = str(headers.get("Message-ID", "")).strip() or f"<INBOX/{validity}/{uid}@{self.key}>"
                chain = MESSAGE_IDS.findall(str(headers.get("References", ""))) + MESSAGE_IDS.findall(str(headers.get("In-Reply-To", "")))
                gmail_thread = re.search(rb"X-GM-THRID (\d+)", got["meta"])
                # The same names the app gives them (its first guess, when it hasn't seen the conversation).
                thread = f"~{self.key}~t~" + (gmail_thread.group(1).decode() if gmail_thread else fnv(chain[0] if chain else own))
                message = f"~{self.key}~m~" + fnv(own)
                with LOCK:
                    fresh = DB.execute("INSERT OR IGNORE INTO pushed (id, kind) VALUES (?, 'mail')", (message,)).rowcount == 1
                if not fresh:
                    continue
                snippet = preview(html.escape(mail_text(got["data"])))
                mail_alert(self.key, thread, message, name or address, str(headers.get("Subject", "")), snippet)
                alerted.append([uid, thread, time.time()])
        # Alerted emails you've since read, or moved out of the inbox (anywhere): their alerts can go.
        alerted = [a for a in alerted if time.time() - a[2] < 3 * 86400][-200:]
        if alerted:
            typ, data = self.imap.uid("SEARCH", "UID " + ",".join(str(a[0]) for a in alerted) + " UNSEEN")
            waiting = {int(x) for x in (data[0] or b"").split()} if typ == "OK" else {a[0] for a in alerted}
            dealt = [a for a in alerted if a[0] not in waiting]
            tidy({a[1] for a in dealt})
            alerted = [a for a in alerted if a[0] in waiting]
        state["alerted"] = alerted
        save_watch_state(self.key, state)


def watch_imap():
    """Keeps one IMAPWatch running for each IMAP account (a fresh one when its settings change)."""
    running: dict[str, tuple[IMAPWatch, float]] = {}
    while True:
        try:
            wanted = {key: (settings, added) for key, settings, added in watch_rows("imap")}
            for key, (watcher, added) in list(running.items()):
                if key not in wanted or wanted[key][1] != added:
                    watcher.stop()
                    del running[key]
            for key, (settings, added) in wanted.items():
                if key not in running:
                    watcher = IMAPWatch(key, settings, added)
                    watcher.start()
                    running[key] = (watcher, added)
        except Exception as error:
            print("imap watches:", error)
        time.sleep(15)


def text(value, limit: int) -> str | None:
    return str(value)[:limit] if isinstance(value, (str, int, float)) and str(value) else None


def store_tracked(item: dict, now: float):
    """Saves one shared record (called with LOCK held). Raises ValueError if it isn't one."""
    message = item.get("message")
    if not isinstance(message, str) or not GMAIL_ID.match(message):
        raise ValueError
    if item.get("gone"):
        DB.execute("INSERT INTO tracked (message, updated, gone) VALUES (?, ?, 1) ON CONFLICT(message) DO UPDATE SET "
                   "updated = excluded.updated, gone = 1", (message, now))
        DB.execute("DELETE FROM tracked_ids WHERE message = ?", (message,))
        return
    track, thread = item.get("track"), item.get("thread")
    if not isinstance(track, str) or not ID.match(track) or (thread is not None and not (isinstance(thread, str) and GMAIL_ID.match(thread))):
        raise ValueError
    people = []
    for person in (item.get("people") or [])[:100]:
        if not isinstance(person, dict) or not isinstance(person.get("track"), str) or not ID.match(person["track"]):
            raise ValueError
        people.append({"track": person["track"], "name": text(person.get("name"), 200) or "", "email": text(person.get("email"), 500) or ""})
    sent = item.get("sent")
    if not isinstance(sent, (int, float)):
        row = DB.execute("SELECT sent FROM messages WHERE id = ?", (track,)).fetchone()   # when it was registered
        sent = row[0] if row else None
    DB.execute("INSERT INTO tracked (message, thread, track, subject, recipient, people, notify, sent, updated, gone) "
               "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0) ON CONFLICT(message) DO UPDATE SET "
               "thread = COALESCE(excluded.thread, tracked.thread), track = excluded.track, subject = excluded.subject, "
               "recipient = excluded.recipient, people = excluded.people, notify = excluded.notify, "
               "sent = COALESCE(tracked.sent, excluded.sent), updated = excluded.updated, gone = 0",
               (message, thread, track, text(item.get("subject"), 500), text(item.get("to"), 1000),
                json.dumps(people) if people else None, 1 if item.get("notify") else 0, sent, now))
    DB.execute("DELETE FROM tracked_ids WHERE message = ?", (message,))
    for one in {track, *(p["track"] for p in people)}:
        DB.execute("INSERT OR REPLACE INTO tracked_ids (track, message) VALUES (?, ?)", (one, message))


def last_part(link: str | None) -> str | None:
    if not link:
        return None
    parts = [p for p in urlparse(link).path.split("/") if p]
    return parts[-1] if parts else "/"


def tracked_json(row) -> dict:
    """One shared record with its news, worked out from its opens and clicks (called with LOCK held)."""
    message, thread, track, subject, to, people, notify, sent, updated, gone = row
    if gone:
        return {"message": message, "gone": True, "updated": updated}
    people = json.loads(people) if people else []
    ids = list(dict.fromkeys([track] + [p["track"] for p in people]))
    marks = ",".join("?" * len(ids))
    whose = {p["track"]: p["email"] for p in people}
    total = {"status": 0, "opens": 0, "openedAt": None, "clicked": None, "notify": bool(notify)}
    each = {p["track"]: {"trackID": p["track"], "name": p["name"], "email": p["email"], "status": 0, "opens": 0,
                         "openedAt": None} for p in people}
    events = []
    for one, kind, at, detail, dev in DB.execute(f"SELECT id, kind, at, detail, device FROM events WHERE id IN ({marks}) "
                                                 "ORDER BY at", ids):
        if kind not in STATUS:
            continue
        for tally in [total] + ([each[one]] if one in each else []):
            tally["status"] = max(tally["status"], STATUS[kind])
            if kind == "opened":
                tally["opens"] += 1
            if kind != "delivered":
                tally["openedAt"] = min(tally["openedAt"] or at, at)
        if kind == "clicked":
            total["clicked"] = last_part(detail)
        events.append({"kind": kind, "at": at, "detail": detail or None, "device": dev, "who": whose.get(one)})
    total["events"] = events[-30:]
    total["recipients"] = [each[p["track"]] for p in people] if people else None
    pushes = DB.execute(f"SELECT 1 FROM messages WHERE id IN ({marks}) AND alert IS NOT NULL LIMIT 1", ids).fetchone() is not None
    return {"message": message, "thread": thread, "track": track, "subject": subject, "to": to, "notify": bool(notify),
            "pushes": pushes, "sent": sent, "updated": updated, "tracking": total}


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
        with LOCK:
            now = time.time()
            DB.execute("INSERT INTO events (id, kind, at, detail, device) VALUES (?, ?, ?, ?, ?)",
                       (message, kind, now, detail, device(self.headers.get("User-Agent", ""))))
            # Its shared record has news.
            DB.execute("UPDATE tracked SET updated = ? WHERE message IN (SELECT message FROM tracked_ids WHERE track = ?)",
                       (now, message))
            if kind not in ("opened", "clicked"):
                return
            row = DB.execute("SELECT alert FROM messages WHERE id = ?", (message,)).fetchone()
            alert = json.loads(row[0]) if row and row[0] else {}
            # Told once per email: its first open and its first click.
            first = alert.get(kind) and DB.execute("INSERT OR IGNORE INTO pushed (id, kind) VALUES (?, ?)", (message, kind)).rowcount == 1
        if first:
            threading.Thread(target=push, args=(message, kind, alert[kind]), daemon=True).start()

    def do_GET(self):
        url = urlparse(self.path)
        parts = url.path.strip("/").split("/")
        if parts[0] == "o" and len(parts) == 2 and parts[1].endswith(".gif"):
            message = parts[1][:-4]
            with LOCK:
                row = DB.execute("SELECT sent FROM messages WHERE id = ?", (message,)).fetchone() if ID.match(message) else None
            if row:
                kind = grade(self.headers.get("User-Agent", ""), time.time() - row[0])
                if kind:
                    self.event(message, kind)
            return self.send(200, GIF, "image/gif")
        if parts[0] == "c" and len(parts) == 3 and ID.match(parts[1]) and parts[2].isdigit():
            with LOCK:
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
            with LOCK:
                rows = DB.execute("SELECT id, kind, at, detail, device FROM events WHERE at > ? ORDER BY at LIMIT 1000", (since,)).fetchall()
            events = [{"id": r[0], "kind": r[1], "at": r[2], "detail": r[3], "device": r[4]} for r in rows]
            return self.send(200, json.dumps({"events": events, "now": time.time()}).encode())
        if url.path == "/v1/watch":
            if not self.authorised():
                return self.send(401, b'{"error":"key"}')
            with LOCK:
                rows = DB.execute("SELECT key, kind, problem, added FROM watches").fetchall()
            watching = [{"key": k, "kind": kind, "problem": p, "since": a} for k, kind, p, a in rows]
            return self.send(200, json.dumps({"accounts": watching}).encode())
        if url.path == "/v1/senders":
            if not self.authorised():
                return self.send(401, b'{"error":"key"}')
            with LOCK:
                rows = DB.execute("SELECT address, rule FROM senders").fetchall()
            return self.send(200, json.dumps({"senders": {a: r for a, r in rows}}).encode())
        if url.path == "/v1/tracked":
            if not self.authorised():
                return self.send(401, b'{"error":"key"}')
            try:
                since = float(parse_qs(url.query).get("since", ["0"])[0])
            except ValueError:
                return self.send(400, b'{"error":"bad request"}')
            with LOCK:
                now = time.time()
                rows = DB.execute("SELECT message, thread, track, subject, recipient, people, notify, sent, updated, gone "
                                  "FROM tracked WHERE updated > ? ORDER BY updated LIMIT 300", (since,)).fetchall()
                records = [tracked_json(row) for row in rows]
            more = len(rows) == 300
            # Ties at the cut-off are sent again next time rather than missed.
            after = (rows[-1][8] - 0.000001) if more else now
            return self.send(200, json.dumps({"records": records, "next": after, "more": more}).encode())
        self.send(404, b"Not found", "text/plain")

    def do_POST(self):
        if self.path not in ("/v1/messages", "/v1/devices", "/v1/gmail", "/v1/tracked", "/v1/senders", "/v1/watch", "/v1/focus"):
            return self.send(404, b"Not found", "text/plain")
        if not self.authorised():
            return self.send(401, b'{"error":"key"}')
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 4_000_000)))
        except Exception:
            return self.send(400, b'{"error":"bad request"}')
        if self.path == "/v1/gmail":
            with LOCK:
                DB.execute("DELETE FROM gmail")
                _google["until"] = 0
                if body.get("refresh") and body.get("client"):
                    me = [str(a).lower() for a in body.get("me", []) if isinstance(a, str)][:50]
                    DB.execute("INSERT INTO gmail (one, client, refresh, me, history) VALUES (1, ?, ?, ?, NULL)",
                               (str(body["client"]), str(body["refresh"]), json.dumps(me)))
            return self.send(200, b'{"ok":true}')
        if self.path == "/v1/focus":
            shown = body.get("accounts") if isinstance(body, dict) else None
            if shown is not None and (not isinstance(shown, list) or len(shown) > 50
                                      or not all(isinstance(k, str) and re.match(r"^[A-Za-z0-9]{1,32}$", k) for k in shown)):
                return self.send(400, b'{"error":"bad request"}')
            with LOCK:
                DB.execute("INSERT OR REPLACE INTO focus (one, accounts, updated) VALUES (1, ?, ?)",
                           (json.dumps(shown) if shown else None, time.time()))
            print("focus:", ",".join(shown) if shown else "off")
            return self.send(200, b'{"ok":true}')
        if self.path == "/v1/watch":
            accounts, keep = body.get("accounts", []), body.get("keep", [])
            if not isinstance(accounts, list) or not isinstance(keep, list) or len(accounts) > 50:
                return self.send(400, b'{"error":"bad request"}')
            watches = []
            for item in accounts:
                if not isinstance(item, dict) or not re.match(r"^[A-Za-z0-9]{1,32}$", str(item.get("key", ""))):
                    return self.send(400, b'{"error":"bad request"}')
                me = [str(a).lower() for a in item.get("me", []) if isinstance(a, str)][:50]
                if item.get("kind") == "imap" and all(isinstance(item.get(f), str) and item.get(f) for f in ("host", "user", "password")):
                    settings = {"host": item["host"], "port": int(item.get("port") or 993), "user": item["user"],
                                "password": item["password"], "me": me}
                elif item.get("kind") == "gmail" and isinstance(item.get("refresh"), str) and item["refresh"]:
                    settings = {"refresh": item["refresh"], "client": str(item.get("client", "")), "me": me}
                else:
                    return self.send(400, b'{"error":"bad request"}')
                watches.append((str(item["key"]), item["kind"], seal(settings)))
            wanted = {k for k, _, _ in watches} | {str(k) for k in keep}
            with LOCK:
                now = time.time()
                for key, kind, secret in watches:
                    DB.execute("INSERT OR REPLACE INTO watches (key, kind, secret, state, problem, added) VALUES (?, ?, ?, NULL, NULL, ?)",
                               (key, kind, secret, now))
                for (key,) in DB.execute("SELECT key FROM watches").fetchall():
                    if key not in wanted:
                        DB.execute("DELETE FROM watches WHERE key = ?", (key,))
            return self.send(200, json.dumps({"ok": True, "watching": sorted(wanted)}).encode())
        if self.path == "/v1/senders":
            items = body.get("senders") if isinstance(body, dict) and "senders" in body else [body]
            if not isinstance(items, list) or len(items) > 1000:
                return self.send(400, b'{"error":"bad request"}')
            changes = []
            for item in items:
                address = item.get("address") if isinstance(item, dict) else None
                rule = item.get("rule") if isinstance(item, dict) else None
                if not isinstance(address, str) or "@" not in address or len(address) > 320 or rule not in ("block", "mute", None):
                    return self.send(400, b'{"error":"bad request"}')
                changes.append((address.strip().lower(), rule))
            with LOCK:
                now = time.time()
                for address, rule in changes:
                    if rule:
                        DB.execute("INSERT OR REPLACE INTO senders (address, rule, updated) VALUES (?, ?, ?)", (address, rule, now))
                    else:
                        DB.execute("DELETE FROM senders WHERE address = ?", (address,))
            return self.send(200, json.dumps({"ok": True, "saved": len(changes)}).encode())
        if self.path == "/v1/tracked":
            items = body.get("records") if isinstance(body, dict) and "records" in body else [body]
            if not isinstance(items, list) or len(items) > 500:
                return self.send(400, b'{"error":"bad request"}')
            try:
                with LOCK:
                    DB.execute("BEGIN")
                    try:
                        now = time.time()
                        skipped = 0
                        for item in items:
                            # One that isn't a record is left out (and said so), not the reason the rest are refused:
                            # the app sends what's waiting together, and would otherwise send the same batch forever.
                            try:
                                store_tracked(item if isinstance(item, dict) else {}, now)
                            except ValueError:
                                skipped += 1
                                print("tracked: left out", str(item.get("message") if isinstance(item, dict) else item)[:80])
                        DB.execute("COMMIT")
                    except Exception:
                        DB.execute("ROLLBACK")
                        raise
            except ValueError:
                return self.send(400, b'{"error":"bad request"}')
            return self.send(200, json.dumps({"ok": True, "saved": len(items) - skipped, "skipped": skipped}).encode())
        if self.path == "/v1/devices":
            token, env = str(body.get("token", "")).lower(), body.get("env")
            if not TOKEN.match(token) or env not in ("sandbox", "production"):
                return self.send(400, b'{"error":"bad request"}')
            with LOCK:
                DB.execute("INSERT OR REPLACE INTO devices (token, env, added) VALUES (?, ?, ?)", (token, env, time.time()))
            return self.send(200, b'{"ok":true}')
        try:
            message, links = body["id"], body.get("links", [])
            if not ID.match(message) or not all(isinstance(l, str) and l.startswith(("http://", "https://")) for l in links):
                raise ValueError
            alert = body.get("alert") or {}
            alert = {k: str(v)[:300] for k, v in alert.items() if k in ("opened", "clicked") and v} if isinstance(alert, dict) else {}
        except Exception:
            return self.send(400, b'{"error":"bad request"}')
        with LOCK:
            DB.execute("INSERT OR REPLACE INTO messages (id, sent, links, alert) VALUES (?, ?, ?, ?)",
                       (message, time.time(), json.dumps(links[:200]), json.dumps(alert) if alert else None))
        self.send(200, b'{"ok":true}')


if __name__ == "__main__":
    threading.Thread(target=watch_mail, daemon=True).start()
    threading.Thread(target=watch_imap, daemon=True).start()
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
