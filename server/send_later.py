#!/usr/bin/env python3
"""Sends the messages Alex scheduled in Letterbox. Runs on the server, because the Mac may be asleep.

The app hands over the finished message, byte for byte, with the Gmail draft version it came from.
Rules that keep this honest:
- A job is confirmed only once it's on the disk and this machine has itself seen the draft at Gmail.
- A job moves from 'scheduled' to 'sending' in one step on the disk before Gmail is asked. A cancel and a send can't both win.
- A send is repeated only if it's certain that Gmail never took it, and only after looking at the draft and Sent again. Otherwise the job is 'unknown', and only the copy in Sent, or Alex, settles it.
- The draft is removed by its message ID, so a newer version of it always survives.
- Every message the app sends carries a mark for the draft version it came from. If that mark is already in Sent, it went from one of Alex's Macs, and it doesn't go again.
- Every version of a message also carries the same line. If another version went, this one goes only if Alex knew that when he scheduled it.
Never log subjects, addresses, message text or tokens.
"""
import base64, binascii, fcntl, hashlib, http.client, json, os, re, signal, socket, sqlite3, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlencode, urlsplit

LATE = 3600             # how long after its time a message may still go without asking Alex
CHECK = 300             # how often waiting drafts and the sign-in are checked
FRESH = 20              # how old a look at Gmail may be when a message goes
KEEP = 60 * 86400       # how long finished jobs stay listed. Unfinished ones always are.
ONCE, FROM, LINE = "X-Letterbox-Send", "X-Letterbox-Draft", "X-Letterbox-Line"
BODY_LIMIT = 60_000_000
CAN_SEND = {"https://mail.google.com/", "https://www.googleapis.com/auth/gmail.modify", "https://www.googleapis.com/auth/gmail.send", "https://www.googleapis.com/auth/gmail.compose"}


class Trouble(Exception):
    """It certainly didn't happen, and trying again later may work. `kind` is offline, busy or signin."""
    def __init__(self, kind): super().__init__(kind); self.kind = kind
class NoAnswer(Exception): """It may have happened."""
class Refused(Exception):
    """Gmail said no, and will say no again."""
    def __init__(self, code, why=""): super().__init__(f"{code} {why}".strip()); self.code = code
class Wrong(Exception):
    """The app asked for something that can't be done."""
    def __init__(self, status, error, **more): super().__init__(error); self.status = status; self.reply = {"error": error, **more}


def mark(message):
    """What a sent message says about the draft version it came from. The recipient can read it, so it's only a hash. The app makes the same one."""
    return hashlib.sha256(message.encode()).hexdigest()[:32]
def marked(raw, message):
    """The message with that mark. A build of the app from before 2026-12-18 leaves it out, and then nothing else could tell that this went."""
    first, _, rest = raw.partition(b"\r\n"); head = b"\r\n" + rest.partition(b"\r\n\r\n")[0].lower()
    return raw if f"\r\n{FROM.lower()}:".encode() in head else first + f"\r\n{FROM}: {mark(message)}\r\n".encode() + rest
def line(raw, message):
    """What all versions of this message have in common. A draft that came without it is known by its first version."""
    m = re.search(rb"\r\n" + LINE.encode() + rb":[ \t]*([\w-]{1,128})[ \t]*\r\n", b"\r\n" + raw.partition(b"\r\n\r\n")[0] + b"\r\n", re.I)
    return m[1].decode() if m else mark(message)
def log(*words): print(*words, file=sys.stderr, flush=True)


def ask(base, method, path, headers, body=None, timeout=30):
    """One request, never repeated. Failing to connect is Trouble; anything after that is NoAnswer."""
    u = urlsplit(base)
    c = (http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection)(u.hostname, u.port, timeout=timeout)
    try:
        try: c.connect()
        except OSError: raise Trouble("offline") from None
        try:
            c.request(method, u.path + path, body, headers); r = c.getresponse(); return r.status, r.read()
        except (OSError, http.client.HTTPException): raise NoAnswer() from None
    finally: c.close()


class Gmail:
    """One account, signed in with the files the agents' Gmail skill already keeps. They're only ever read here."""
    def __init__(self, files, api="https://gmail.googleapis.com", oauth="https://oauth2.googleapis.com"):
        self.files, self.api, self.oauth, self.lock, self.token, self.until = files, api, oauth, threading.Lock(), "", 0

    def access(self, fresh=False, spare=60):
        with self.lock:
            if not fresh and time.time() < self.until - spare: return self.token
            try:
                with open(self.files["client"]) as f: c = json.load(f); c = c.get("installed") or c["web"]
                with open(self.files["token"]) as f: refresh = json.load(f)["refresh_token"]
                body = urlencode({"client_id": c["client_id"], "client_secret": c["client_secret"], "refresh_token": refresh, "grant_type": "refresh_token"})
            except (OSError, ValueError, KeyError): raise Trouble("signin") from None   # missing, or being rewritten this instant
            try: status, d = ask(self.oauth, "POST", "/token", {"Content-Type": "application/x-www-form-urlencoded"}, body)
            except NoAnswer: raise Trouble("offline") from None
            if status in (400, 401): raise Trouble("signin")
            if status != 200: raise Trouble("offline")
            r = json.loads(d); self.token, self.until = r["access_token"], time.time() + r["expires_in"]; return self.token

    def call(self, method, path, body=None, harmless=True):
        data, fresh = None if body is None else json.dumps(body), False
        while True:
            # What was looked at before a send may change while the sign-in is renewed, so a send uses the one the look used.
            h = {"Authorization": "Bearer " + self.access(fresh, 60 if harmless else 0)}
            if method != "GET": h["Content-Type"] = "application/json"; data = data or "{}"
            try: status, d = ask(self.api, method, "/gmail/v1/users/me/" + path, h, data)
            except NoAnswer:
                if harmless: raise Trouble("offline") from None
                raise
            if status < 300: return json.loads(d or b"{}")
            if status == 401:
                if fresh: raise Trouble("signin")
                if not harmless: self.access(True); raise Trouble("busy")
                fresh = True; continue
            text = d[:2000].decode("utf-8", "replace")
            if status == 429 or (status == 403 and re.search(r"rate ?limit|quota", text, re.I)): raise Trouble("busy")
            if status >= 500:
                if harmless: raise Trouble("busy")
                raise NoAnswer()
            try: why = json.loads(text)["error"].get("status", "")
            except (ValueError, KeyError, AttributeError): why = ""
            raise Refused(status, why)

    def draft(self, draft, message):
        """Whether Gmail still holds the version Alex approved: ok, changed or gone."""
        try: m = self.call("GET", f"drafts/{draft}?format=minimal")["message"]
        except Refused as e:
            if e.code == 404: return "gone"
            raise
        return "gone" if "TRASH" in m.get("labelIds", []) else "ok" if m["id"] == message else "changed"

    def send(self, raw, thread):
        b = {"raw": base64.urlsafe_b64encode(raw).decode()}
        if thread: b["threadId"] = thread
        self.call("POST", "messages/send", b, harmless=False)

    def trash(self, message):
        try: self.call("POST", f"messages/{message}/trash")
        except Refused as e:
            if e.code != 404: raise

    def elsewhere(self, thread, message, line):
        """Whether this version of the draft was already sent by hand, and the IDs of other versions of it that went. What the app sends joins the draft's own thread."""
        if not thread: return False, []
        try: ms = self.call("GET", f"threads/{thread}?format=metadata&metadataHeaders={FROM}&metadataHeaders={LINE}").get("messages", [])
        except Refused as e:
            if e.code == 404: return False, []
            raise
        ms = [m for m in ms if "SENT" in m.get("labelIds", [])]
        return any(self.has(m, FROM, mark(message)) for m in ms), [m["id"] for m in ms if self.has(m, LINE, line) or self.has(m, FROM, line)]

    @staticmethod
    def has(m, name, value): return any(h["name"].lower() == name.lower() and h["value"].strip() == value for h in m.get("payload", {}).get("headers", []))

    def went(self, once, since):
        """Looks through what was sent around that time for the one-time ID. Gmail's search can't find the ID, so each message is read."""
        page = ""
        while True:
            q = urlencode({"labelIds": "SENT", "maxResults": 100, "q": f"after:{max(0, int(since) - 900)} before:{int(since) + 3600}"} | ({"pageToken": page} if page else {}))
            l = self.call("GET", "messages?" + q)
            for m in l.get("messages", []):
                try: x = self.call("GET", f"messages/{m['id']}?format=metadata&metadataHeaders={ONCE}")
                except Refused: continue
                if self.has(x, ONCE, once): return True
            page = l.get("nextPageToken")
            if not page: return False


class Callers:
    """The app proves who it is with its own Gmail token. Whoever holds one that can send already sends as Alex, so this gives nobody anything new."""
    def __init__(self, api="https://gmail.googleapis.com", oauth="https://oauth2.googleapis.com"): self.api, self.oauth, self.lock, self.known = api, oauth, threading.Lock(), {}

    def account(self, token):
        k, now = hashlib.sha256(token.encode()).digest(), time.time()
        with self.lock:
            self.known = {a: b for a, b in self.known.items() if b[1] > now}
            if k in self.known: return self.known[k][0]
        try:
            status, d = ask(self.oauth, "POST", "/tokeninfo", {"Content-Type": "application/x-www-form-urlencoded"}, urlencode({"access_token": token}))
            if status >= 500 or status == 429: raise Trouble("offline")
            if status != 200 or not CAN_SEND & set((info := json.loads(d)).get("scope", "").split()): return None
            status, d = ask(self.api, "GET", "/gmail/v1/users/me/profile", {"Authorization": "Bearer " + token})
        except NoAnswer: raise Trouble("offline") from None
        if status >= 500 or status == 429: raise Trouble("offline")
        if status != 200: return None
        who = json.loads(d)["emailAddress"].lower()
        with self.lock: self.known[k] = (who, now + min(300, int(info.get("expires_in", 0))))   # never longer than the token itself
        return who


class Jobs:
    """Everything that must survive a power cut. Each change is on the disk before the call returns."""
    SHOWN = "id,draft,message,thread,subject,rcpt,due,state,why,detail,made,changed"
    # Never the messages themselves, which can be 35 MB each. One is read only when it's about to go.
    WORK = "id,account,draft,message,thread,due,state,detail,tried,tidy,line,known"
    def __init__(self, path):
        self.lock = threading.RLock()
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None); self.db.row_factory = sqlite3.Row
        self.db.executescript("""
        PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY, account TEXT NOT NULL, draft TEXT NOT NULL, message TEXT NOT NULL, thread TEXT NOT NULL, subject TEXT NOT NULL, rcpt TEXT NOT NULL, raw BLOB NOT NULL,
          due INTEGER NOT NULL, state TEXT NOT NULL, why TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT '', made INTEGER NOT NULL, changed INTEGER NOT NULL, tried INTEGER NOT NULL DEFAULT 0, tidy INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS moves(op TEXT PRIMARY KEY, job TEXT NOT NULL, error TEXT NOT NULL, at INTEGER NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS one_send ON jobs(account,message) WHERE state IN ('scheduled','sending','unknown','sent','held');
        """)
        # `known` holds the copies in Sent that Alex knew of when he picked the time.
        have = {r["name"] for r in self.rows("PRAGMA table_info(jobs)")}
        for c in ("line", "known"):
            if c not in have: self.run(f"ALTER TABLE jobs ADD COLUMN {c} TEXT NOT NULL DEFAULT ''")
        for r in self.rows("SELECT id,message FROM jobs WHERE line='' AND raw!=x''"): self.run("UPDATE jobs SET line=? WHERE id=?", line(self.rows("SELECT raw FROM jobs WHERE id=?", r["id"])[0]["raw"], r["message"]), r["id"])
        self.left()
    def left(self):
        """Marked as sending while nothing is. The service quit while Gmail was being asked, or couldn't write down what Gmail said, so nobody knows."""
        if self.rows("SELECT 1 FROM jobs WHERE state='sending' LIMIT 1"): self.run("UPDATE jobs SET state='unknown', changed=? WHERE state='sending'", int(time.time()))

    def run(self, sql, *a):
        with self.lock: return self.db.execute(sql, a).rowcount
    def rows(self, sql, *a):
        with self.lock: return [dict(r) for r in self.db.execute(sql, a)]
    def get(self, id, account=None): return next(iter(self.rows(f"SELECT account,{self.SHOWN} FROM jobs WHERE id=? AND (? IS NULL OR account=?)", id, account, account)), None)
    def add(self, j):
        """A new job for a draft takes the place of one for an older version of it, which can't go any more. One that may have gone has to be settled first."""
        with self.lock:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                old = self.rows("SELECT id,state FROM jobs WHERE account=? AND draft=? AND message!=? AND draft!='' AND state IN ('scheduled','held','sending','unknown')", j["account"], j["draft"], j["message"]) if j["state"] == "scheduled" else []
                if bad := next((o for o in old if o["state"] in ("sending", "unknown")), None): raise Wrong(409, bad["state"])
                for o in old: self.move(o["id"], (o["state"],), "cancelled", "newer")
                self.insert(j); self.db.execute("COMMIT")
            except BaseException: self.db.execute("ROLLBACK"); raise
    def moved(self, op, id, reply=None):
        """What became of a request for a new time. The app may ask again long after its answer was lost."""
        if op: self.run("INSERT OR IGNORE INTO moves VALUES(?,?,?,?)", op, id, json.dumps(reply) if reply else "", int(time.time()))
    def retime(self, op, id, was, due, known):
        """The new time and the note that it was given, in one step."""
        with self.lock:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                did = self.move(id, ("scheduled", "held"), "scheduled", asof=was, due=due, known=known)
                if did: self.moved(op, id)
                self.db.execute("COMMIT"); return did
            except BaseException: self.db.execute("ROLLBACK"); raise
    def insert(self, j): self.db.execute("INSERT INTO jobs(id,account,draft,message,thread,subject,rcpt,raw,due,state,made,changed,line,known) VALUES(:id,:account,:draft,:message,:thread,:subject,:rcpt,:raw,:due,:state,:now,:now,:line,:known)", {"line": "", "known": ""} | j)
    def move(self, id, was, to, why="", detail="", asof=None, **more):
        """Changes the state only if it's still one of `was`, and still due at `asof` if that's given. True if this call did it."""
        more |= {"state": to, "why": why, "detail": detail, "changed": int(time.time())}
        if to in ("sent", "cancelled"): more["raw"] = b""
        return self.run(f"UPDATE jobs SET {','.join(k + '=?' for k in more)} WHERE id=? AND state IN ({','.join('?' * len(was))}) AND (? IS NULL OR due=?)", *more.values(), id, *was, asof, asof) == 1


class Service:
    def __init__(self, jobs, accounts, callers, clock=time.time):
        self.jobs, self.accounts, self.callers, self.clock = jobs, accounts, callers, clock
        self.wake, self.beat, self.alive = threading.Event(), time.time(), lambda: None
        self.home, self.checked, self.later = {}, {}, {}   # sign-in state, last check, and when to try again, by account or job
        self.turns = {}   # one lock for each draft

    # What the app asks for
    def listing(self, account):
        h = self.home.get(account, ("", 0))
        return {"jobs": self.jobs.rows(f"SELECT {Jobs.SHOWN} FROM jobs WHERE account=? AND (state NOT IN ('sent','cancelled') OR changed>?) ORDER BY due", account, int(time.time()) - KEEP),
                "now": int(time.time()), "beat": int(time.time() - self.beat), "signin": h[0], "checked": h[1]}

    def look(self, account, draft, message):
        """Asks Gmail with this machine's own sign-in, which is what will be used when the time comes."""
        try: r = self.accounts[account].draft(draft, message)
        except Trouble as e: self.home[account] = ("ended" if e.kind == "signin" else "offline", int(time.time())); raise
        self.home[account] = ("ok", int(time.time())); return r

    def ready(self, account, draft, message, thread, line, again):
        """Returns the other versions that went, if Alex knows of them (`again`). Refuses anything but the version Gmail holds now, and one that went already. Sending by hand puts the draft in Trash, so that's asked first."""
        try:
            now = self.look(account, draft, message)
            this, others = self.accounts[account].elsewhere(thread, message, line)
            if this: raise Wrong(409, "sent")
            if others and again is not True: raise Wrong(409, "another")
        except Trouble as e: raise Wrong(424 if e.kind == "signin" else 503, e.kind) from None
        except Refused as e: raise Wrong(409, "refused", detail=str(e)) from None
        if now != "ok": raise Wrong(409, now)
        return " ".join(others)

    def when(self, b):
        due = b.get("due")
        if type(due) is not int or not self.clock() + 10 <= due <= self.clock() + 366 * 86400: raise Wrong(400, "time")
        return due

    def create(self, account, id, b):
        have = self.jobs.get(id)
        if have:
            # The same request again, because its answer was lost.
            if have["account"] == account and have["message"] == b.get("message") and have["state"] != "cancelled": return have
            raise Wrong(409, "cancelled" if have["state"] == "cancelled" else "already")
        if account not in self.accounts: raise Wrong(403, "account")
        j = {k: b.get(k, "") for k in ("draft", "message", "thread", "subject", "rcpt")}
        if not all(isinstance(v, str) for v in j.values()) or not all(re.fullmatch(r"[\w-]{1,128}", j[k]) for k in ("draft", "message")) or not re.fullmatch(r"[\w-]{0,128}", j["thread"]): raise Wrong(400, "request")
        try: raw = base64.b64decode(b["raw"] + "=" * (-len(b["raw"]) % 4), altchars=b"-_", validate=True)
        except (KeyError, TypeError, ValueError, binascii.Error): raise Wrong(400, "request") from None
        if not raw.startswith(f"{ONCE}: {id}\r\n".encode()): raise Wrong(400, "request")
        due = self.when(b)
        # One at a time for each draft. Otherwise a slow request for an older version could come in last and take the newer one's place.
        try:
            with self.turns.setdefault((account, j["draft"]), threading.Lock()):
                own = line(raw, j["message"]); known = self.ready(account, j["draft"], j["message"], j["thread"], own, b.get("again"))
                self.jobs.add(j | {"line": own, "known": known, "id": id, "account": account, "raw": raw, "due": due, "state": "scheduled", "now": int(time.time())})
        except sqlite3.IntegrityError:
            have = self.jobs.get(id, account)
            if not have or have["state"] == "cancelled" or have["message"] != j["message"]: raise Wrong(409, "cancelled" if have else "already") from None
        self.wake.set(); log("scheduled"); return self.jobs.get(id)

    def cancel(self, account, id):
        if not self.jobs.get(id):
            # The app isn't sure its request arrived. This makes certain it can't count if it turns up later.
            try: self.jobs.add({"id": id, "account": account, "draft": "", "message": "", "thread": "", "subject": "", "rcpt": "", "raw": b"", "due": 0, "state": "cancelled", "now": int(time.time())})
            except sqlite3.IntegrityError: pass
        have = self.jobs.get(id, account)
        if not have: raise Wrong(404, "unknown")
        if self.jobs.move(id, ("scheduled", "held"), "cancelled"): log("cancelled")
        have = self.jobs.get(id)
        if have["state"] != "cancelled": raise Wrong(409, have["state"])
        return have

    def retime(self, account, id, b):
        have, op = self.jobs.get(id, account), b.get("op", "")
        if not have: raise Wrong(404, "unknown")
        if not isinstance(op, str) or not re.fullmatch(r"[\w-]{0,64}", op): raise Wrong(400, "request")
        # One at a time. Otherwise a second request could hear no while the first is still asking Gmail, and then the first one counts.
        with self.turns.setdefault((account, have["draft"]), threading.Lock()):
            if op and (old := self.jobs.rows("SELECT error FROM moves WHERE op=? AND job=?", op, id)):
                if old[0]["error"]: raise Wrong(409, **json.loads(old[0]["error"]))
                return self.jobs.get(id)   # it worked the first time, whatever has happened since
            try: return self.new_time(account, id, op, b)
            except Wrong as e:
                # A no that's final. The same request, if it turns up once more, gets the same answer.
                if e.status in (400, 409) and str(e) != "sending": self.jobs.moved(op, id, e.reply)
                raise
    def new_time(self, account, id, op, b):
        have = self.jobs.get(id)
        due, was = b.get("due"), b.get("was")
        # A build from before 2026-12-19 doesn't say which time Alex saw, so it could undo a newer choice. The app shows this as it is.
        if was is None: raise Wrong(409, "Letterbox needs an update on this Mac")
        if type(was) is not int: raise Wrong(400, "request")
        # The same request again from an app that doesn't name its requests. It worked the first time, even if the message has gone since.
        if have["state"] not in ("held", "cancelled") and have["due"] == due: self.jobs.moved(op, id); return have
        if have["state"] not in ("scheduled", "held"): raise Wrong(409, have["state"])
        self.when(b)
        if was != have["due"]: raise Wrong(409, "moved")
        known = self.ready(account, have["draft"], have["message"], have["thread"], self.jobs.rows("SELECT line FROM jobs WHERE id=?", id)[0]["line"], b.get("again"))
        self.when(b)   # asking Gmail can take a while
        if not self.jobs.retime(op, id, was, due, known):
            now = self.jobs.get(id); raise Wrong(409, "moved" if now["state"] in ("scheduled", "held") else now["state"])
        self.later.pop(id, None); self.wake.set(); log("new time"); return self.jobs.get(id)

    def settle(self, account, id, b):
        """Alex looked and decided."""
        if not self.jobs.get(id, account): raise Wrong(404, "unknown")
        if b.get("went") is True: self.jobs.move(id, ("unknown",), "sent", tidy=1)
        elif b.get("went") is False: self.jobs.move(id, ("unknown",), "cancelled")
        else: raise Wrong(400, "request")
        self.wake.set(); return self.jobs.get(id)

    # What happens by itself
    def hold(self, j, why, detail="", was=("scheduled",)):
        if self.jobs.move(j["id"], was, "held", why, detail, asof=j["due"]): log("not sent:", why, detail)

    def by_hand(self, j):
        """Whether this version went from a Mac, or another one that Alex didn't know of. Sending puts the draft in Trash, so ask this before saying that it's gone."""
        this, others = self.accounts[j["account"]].elsewhere(j["thread"], j["message"], j["line"])
        if this:
            if self.jobs.move(j["id"], ("scheduled",), "sent", "elsewhere", asof=j["due"], tidy=1): log("already sent from a Mac")
            return True
        if set(others) - set(j["known"].split()): self.hold(j, "another"); return True
        return False

    def wait(self, j, seconds, detail=None):
        """When to try again. Not if Alex has picked another time meanwhile."""
        with self.jobs.lock:
            if not self.jobs.rows("SELECT 1 FROM jobs WHERE id=? AND due=?", j["id"], j["due"]): return
            if detail: self.jobs.run("UPDATE jobs SET detail=? WHERE id=? AND state='scheduled'", detail, j["id"])
            self.later[j["id"]] = self.clock() + seconds

    def attempt(self, j):
        id, g = j["id"], self.accounts[j["account"]]
        began = time.monotonic()
        def again(kind): self.wait(j, 15, kind)
        try: now = self.look(j["account"], j["draft"], j["message"])
        except Trouble as e: again(e.kind); return
        except Refused as e: self.hold(j, "refused", str(e)); return
        try:
            if self.by_hand(j): return
        except Trouble as e: again(e.kind); return
        except Refused as e: self.hold(j, "refused", str(e)); return
        if now != "ok": self.hold(j, now); return
        # Asking Gmail can take a while, and the clock can be set meanwhile.
        if self.clock() < j["due"]: return
        if self.clock() > j["due"] + LATE: self.hold(j, "late", j["detail"] or "off"); return
        if time.monotonic() - began > FRESH: again("busy"); return   # too long ago to rely on
        if not self.jobs.move(id, ("scheduled",), "sending", asof=j["due"], tried=int(time.time())): return   # cancelled, or given a new time, a moment ago
        raw = marked(self.jobs.rows("SELECT raw FROM jobs WHERE id=?", id)[0]["raw"], j["message"])
        try: g.send(raw, j["thread"])
        except Trouble as e: self.jobs.move(id, ("sending",), "scheduled"); again(e.kind)
        except Refused as e: self.hold(j, "refused", str(e), ("sending",))
        except BaseException as e:
            self.jobs.move(id, ("sending",), "unknown"); log("no answer from Gmail:", type(e).__name__)
            if not isinstance(e, NoAnswer): raise
        else: self.jobs.move(id, ("sending",), "sent", tidy=1); log("sent,", int(self.clock()) - j["due"], "s after its time")

    def step(self):
        """One round of everything that's due. Trouble with one job never stops another."""
        def each(rows, f):
            for j in rows:
                self.beat = time.time(); self.alive()
                try: f(j)
                except (Trouble, NoAnswer): self.wait(j, 60)
                except Exception as e: self.wait(j, 60); log("problem:", type(e).__name__)
        self.beat = time.time(); self.alive(); now = self.clock()
        self.jobs.left()   # nothing is being sent between rounds
        waits = lambda j: self.later.get(j["id"], 0) > now
        def due(j):
            if waits(j): return
            if self.clock() <= j["due"] + LATE: self.attempt(j); return
            # It doesn't go by itself any more. It may have gone from a Mac while this machine was off, so Alex hears that it didn't only once that's known.
            try:
                if not self.by_hand(j): self.hold(j, "late", j["detail"] or "off")
            except Trouble as e: self.wait(j, 60, e.kind)
            except Refused: self.wait(j, 600, "busy")
        each(self.jobs.rows(f"SELECT {Jobs.WORK} FROM jobs WHERE state='scheduled' AND due<=? ORDER BY due", int(now)), due)
        def find(j):
            if waits(j): return
            if self.accounts[j["account"]].went(j["id"], j["tried"]): self.jobs.move(j["id"], ("unknown",), "sent", tidy=1); log("found in Sent")
            else: age = time.time() - j["tried"]; self.later[j["id"]] = now + (20 if age < 600 else 600 if age < 86400 else 3600 if age < 7 * 86400 else 21600)
        each(self.jobs.rows(f"SELECT {Jobs.WORK} FROM jobs WHERE state='unknown'"), find)
        def tidy(j):
            if not waits(j): self.accounts[j["account"]].trash(j["message"]); self.jobs.run("UPDATE jobs SET tidy=0 WHERE id=?", j["id"])
        each(self.jobs.rows(f"SELECT {Jobs.WORK} FROM jobs WHERE state='sent' AND tidy=1"), tidy)
        def check(j):
            # Early warning: a draft that changed, or a sign-in that ended, shows in the app long before the time comes.
            if self.checked.get(j["id"], 0) + CHECK > now: return
            self.checked[j["id"]] = now
            try:
                r = self.look(j["account"], j["draft"], j["message"])
                if not self.by_hand(j) and r != "ok": self.hold(j, r)
            except (Trouble, Refused): return
        each(self.jobs.rows(f"SELECT {Jobs.WORK} FROM jobs WHERE state='scheduled' AND due>?", int(now)), check)
        self.jobs.run("DELETE FROM jobs WHERE state IN ('sent','cancelled') AND tidy=0 AND changed<?", int(time.time()) - KEEP)
        self.jobs.run("DELETE FROM moves WHERE at<?", int(time.time()) - KEEP)

    def pause(self):
        """Seconds until something may need doing."""
        n = self.jobs.rows("SELECT min(due) AS d FROM jobs WHERE state='scheduled' AND due>?", int(self.clock()))[0]["d"]
        return max(0.05, min(15, (n - self.clock()) if n else 15))


def handler(service):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"; timeout = 60; server_version = "send-later"; sys_version = ""
        def log_message(self, *a): pass
        def reply(self, status, v):
            d = json.dumps(v).encode(); self.send_response(status); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(d)))
            if status >= 400: self.send_header("Connection", "close"); self.close_connection = True
            self.end_headers(); self.wfile.write(d)
        def answer(self):
            try:
                try: size = int(self.headers.get("Content-Length") or 0)
                except ValueError: raise Wrong(400, "request") from None
                if not 0 <= size <= BODY_LIMIT: raise Wrong(413, "size")
                auth = self.headers.get("Authorization", "")
                if not re.fullmatch(r"Bearer \S{1,4096}", auth): raise Wrong(401, "caller")
                try: who = service.callers.account(auth[7:])
                except Trouble: raise Wrong(503, "offline") from None
                if who not in service.accounts: raise Wrong(401, "caller")
                data = self.rfile.read(size)
                if len(data) != size: return
                try: b = json.loads(data or b"{}")
                except ValueError: raise Wrong(400, "request") from None
                if not isinstance(b, dict): raise Wrong(400, "request")
                m = re.fullmatch(r"/v1/jobs(?:/([0-9a-f-]{36})(?:/(cancel|time|settle))?)?", self.path)
                if not m: raise Wrong(404, "path")
                id, what = m.groups()
                if self.command == "GET" and not id: r = service.listing(who)
                elif self.command == "PUT" and id and not what: r = service.create(who, id, b)
                elif self.command == "POST" and what == "cancel": r = service.cancel(who, id)
                elif self.command == "POST" and what == "time": r = service.retime(who, id, b)
                elif self.command == "POST" and what == "settle": r = service.settle(who, id, b)
                else: raise Wrong(404, "path")
                r.pop("account", None); self.reply(200, r)
            except Wrong as e: self.reply(e.status, e.reply)
            except OSError: self.close_connection = True
            except Exception as e: log("problem:", type(e).__name__); self.reply(500, {"error": "server"})
        do_GET = do_PUT = do_POST = answer
    return H


class Server(ThreadingHTTPServer): daemon_threads = True; request_queue_size = 32


def tell(word):
    """Tells systemd the loop is alive, so it restarts one that hangs."""
    p = os.environ.get("NOTIFY_SOCKET")
    if p:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s: s.sendto(word.encode(), "\0" + p[1:] if p[0] == "@" else p)


def main():
    folder = os.path.expanduser(os.environ.get("SEND_LATER_DATA", "~/.local/share/letterbox-send-later")); os.umask(0o077); os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "config.json")) as f: config = json.load(f)
    lock = open(os.path.join(folder, "lock"), "w")
    try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError: sys.exit("already running")
    files = {a.lower(): {k: os.path.expanduser(p) for k, p in v.items()} for a, v in config["accounts"].items()}
    s = Service(Jobs(os.path.join(folder, "jobs.sqlite")), {a: Gmail(f) for a, f in files.items()}, Callers()); s.alive = lambda: tell("WATCHDOG=1")
    web, stop = Server(("127.0.0.1", config.get("port", 5481)), handler(s)), threading.Event()
    # A send that's under way finishes before the program ends.
    for x in (signal.SIGTERM, signal.SIGINT): signal.signal(x, lambda *_: (stop.set(), s.wake.set()))
    threading.Thread(target=web.serve_forever, daemon=True).start(); tell("READY=1"); log("ready")
    while not stop.is_set():
        s.wake.clear()
        try: s.step()
        except Exception as e: log("problem:", type(e).__name__)
        s.wake.wait(s.pause())
    web.shutdown(); log("stopped")


if __name__ == "__main__": main()
