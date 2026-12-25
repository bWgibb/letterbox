"""Send Later against a fake Gmail: python3 server/test_send_later.py"""
import base64, http.client, json, os, re, socket, sqlite3, tempfile, threading, time, unittest, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit
import send_later as s

s.log = lambda *a: None
ME, OTHER = "me@example.com", "other@example.com"


class FakeGmail:
    """`lose` drops the connection after doing the work; `drop` drops it before. `on` runs as a request arrives."""
    def __init__(self):
        self.drafts, self.messages, self.sent, self.calls, self.n, self.lasts = {}, {}, [], [], 0, 3600
        self.lose, self.drop, self.codes, self.on, self.signedOut = set(), set(), {}, {}, False
        self.tokens = {"app-me": (ME, "https://www.googleapis.com/auth/gmail.modify"), "app-other": (OTHER, "https://www.googleapis.com/auth/gmail.modify"), "reader": (ME, "https://www.googleapis.com/auth/gmail.readonly")}
        fake = self
        class H(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            def log_message(self, *a): pass
            def go(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0)); u = urlsplit(self.path); path = u.path.replace("/gmail/v1/users/me/", ""); key = self.command + " " + path.split("/")[0] + ("/send" if path == "messages/send" else "/trash" if path.endswith("/trash") else "")
                fake.calls.append(key)
                if f := fake.on.get(key): f()
                if key in fake.drop: self.connection.shutdown(socket.SHUT_RDWR); self.close_connection = True; return
                status, r = (fake.codes[key], {"error": {"status": "TEST"}}) if key in fake.codes else fake.answer(self.command, path, u, body, self.headers.get("Authorization", ""))
                if key in fake.lose: self.connection.shutdown(socket.SHUT_RDWR); self.close_connection = True; return
                d = json.dumps(r).encode(); self.send_response(status); self.send_header("Content-Length", str(len(d))); self.end_headers(); self.wfile.write(d)
            do_GET = do_POST = go
        self.web = ThreadingHTTPServer(("127.0.0.1", 0), H); self.web.daemon_threads = True; self.url = f"http://127.0.0.1:{self.web.server_port}"
        threading.Thread(target=self.web.serve_forever, args=(0.01,), daemon=True).start()
    def draft(self, id=None):
        self.n += 1; id = id or f"r{self.n}"
        if id in self.drafts: self.messages.pop(self.drafts[id], None)
        m = f"m{self.n}"; self.drafts[id] = m; self.messages[m] = {"labels": ["DRAFT"]}; return id, m
    def answer(self, method, path, u, body, auth):
        if path == "/token": return (400, {"error": "invalid_grant"}) if self.signedOut else (200, {"access_token": "server", "expires_in": 3600})
        if path == "/tokeninfo":
            t = self.tokens.get(parse_qs(body.decode())["access_token"][0]); return (200, {"scope": t[1], "expires_in": self.lasts}) if t else (400, {})
        if path == "profile": t = self.tokens.get(auth[7:]); return (200, {"emailAddress": t[0]}) if t else (401, {})
        if auth != "Bearer server": return 401, {}
        if path.startswith("drafts/"):
            m = self.drafts.get(path[7:]); return (200, {"id": path[7:], "message": {"id": m, "labelIds": self.messages[m]["labels"]}}) if m in self.messages else (404, {})
        if path == "messages/send":
            b = json.loads(body); raw = base64.urlsafe_b64decode(b["raw"]); self.n += 1; self.sent.append((raw, b.get("threadId"))); self.messages[f"s{self.n}"] = {"labels": ["SENT"], "raw": raw, "at": time.time(), "thread": b.get("threadId")}; return 200, {"id": f"s{self.n}"}
        if path.endswith("/trash"):
            m = path.split("/")[1]
            if m not in self.messages: return 404, {}
            self.messages[m]["labels"] = ["TRASH"]; return 200, {"id": m}
        heads = lambda m, i="": {"id": i, "internalDate": str(int(m["at"] * 1000)), "labelIds": m["labels"], "payload": {"headers": [dict(zip(("name", "value"), l.split(": ", 1))) for l in m["raw"].split(b"\r\n\r\n")[0].decode().split("\r\n")]}}
        if path.startswith("threads/"):
            ms = [heads(m, i) for i, m in self.messages.items() if m.get("thread") == path[8:]]; return (200, {"messages": ms}) if ms else (404, {})
        if path == "messages":
            q = parse_qs(u.query); lo, hi = re.fullmatch(r"after:(\d+) before:(\d+)", q["q"][0]).groups(); at = int(q.get("pageToken", ["0"])[0])
            l = [i for i, m in reversed(self.messages.items()) if "SENT" in m["labels"] and int(lo) <= m["at"] < int(hi)]
            return 200, {"messages": [{"id": i} for i in l[at:at + 2]]} | ({"nextPageToken": str(at + 2)} if len(l) > at + 2 else {})   # two at a time
        return 200, heads(self.messages[path.split("/")[1]])


class Tests(unittest.TestCase):
    def setUp(self):
        self.g, self.dir, self.ahead = FakeGmail(), tempfile.TemporaryDirectory(), 0
        for n, v in (("client", {"installed": {"client_id": "a", "client_secret": "b"}}), ("token", {"refresh_token": "c"})):
            with open(os.path.join(self.dir.name, n), "w") as f: json.dump(v, f)
        self.web = None; self.start()
    def tearDown(self): self.web.shutdown(); self.web.server_close(); self.g.web.shutdown(); self.g.web.server_close(); self.s.jobs.db.close(); self.dir.cleanup()
    def start(self):
        """Starts the service from the disk alone, as after a restart."""
        if self.web: self.web.shutdown(); self.web.server_close()
        f = {k: os.path.join(self.dir.name, k) for k in ("client", "token")}
        self.s = s.Service(s.Jobs(os.path.join(self.dir.name, "jobs")), {a: s.Gmail(f, self.g.url, self.g.url) for a in (ME, OTHER)}, s.Callers(self.g.url, self.g.url), clock=lambda: time.time() + self.ahead)
        self.web = s.Server(("127.0.0.1", 0), s.handler(self.s)); threading.Thread(target=self.web.serve_forever, args=(0.01,), daemon=True).start()
    def ask(self, method, path, body=None, token="app-me"):
        c = http.client.HTTPConnection("127.0.0.1", self.web.server_port, timeout=10); c.request(method, "/v1/jobs" + path, None if body is None else json.dumps(body), {"Authorization": "Bearer " + token}); r = c.getresponse(); v = json.loads(r.read()); c.close(); return r.status, v
    def body(self, id, d, m, after=600, pad="", **more): return {"draft": d, "message": m, "thread": "t1", "subject": "S", "rcpt": "x@example.com", "due": int(time.time() + self.ahead + after), "raw": base64.urlsafe_b64encode(f"{s.ONCE}: {id}\r\nTo: x@example.com\r\n\r\nHi é{pad}".encode()).decode().rstrip("=")} | more
    def make(self, after=600):
        id, (d, m) = str(uuid.uuid4()), self.g.draft(); status, r = self.ask("PUT", "/" + id, self.body(id, d, m, after)); self.assertEqual((status, r["state"]), (200, "scheduled"), r); return id, d, m
    def new_time(self, id, after): return self.ask("POST", f"/{id}/time", {"due": int(time.time() + self.ahead + after), "was": self.s.jobs.get(id)["due"]})
    def state(self, id): j = self.s.jobs.get(id); return (j["state"], j["why"]) if j["why"] else j["state"]
    def later(self, seconds): self.ahead += seconds; self.s.step()

    def test_goes_once_on_time(self):
        id, d, m = self.make(); self.s.step(); self.assertEqual(self.g.sent, [])
        self.later(601); self.later(60); self.s.step()
        self.assertEqual(len(self.g.sent), 1); self.assertEqual(self.g.sent[0], (f"{s.ONCE}: {id}\r\n{s.FROM}: {s.mark(m)}\r\nTo: x@example.com\r\n\r\nHi é".encode(), "t1"))
        self.assertEqual(self.state(id), "sent"); self.assertEqual(self.g.messages[m]["labels"], ["TRASH"]); self.assertEqual(self.s.jobs.rows("SELECT raw FROM jobs")[0]["raw"], b"")
        status, l = self.ask("GET", ""); self.assertEqual((status, l["jobs"][0]["state"], l["signin"]), (200, "sent", "ok")); self.assertNotIn("raw", l["jobs"][0])
    def test_every_length_arrives_whole(self):
        for pad in ("", "x", "xx"):   # the app leaves off base64's padding
            id, (d, m) = str(uuid.uuid4()), self.g.draft(); self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m, pad=pad))[0], 200); self.later(601); self.assertTrue(self.g.sent[-1][0].endswith(("Hi é" + pad).encode()))
    def test_survives_a_restart(self):
        id, *_ = self.make(); self.start(); self.assertEqual(self.state(id), "scheduled"); self.later(601); self.assertEqual(len(self.g.sent), 1)
    def test_cancel(self):
        id, d, m = self.make(); self.assertEqual(self.ask("POST", f"/{id}/cancel")[0], 200); self.assertEqual(self.ask("POST", f"/{id}/cancel")[0], 200)
        self.later(601); self.assertEqual(self.g.sent, []); self.assertEqual(self.g.messages[m]["labels"], ["DRAFT"])
        again = str(uuid.uuid4()); self.assertEqual(self.ask("PUT", "/" + again, self.body(again, d, m))[0], 200)
    def test_cancel_at_the_moment_of_sending(self):
        # After Gmail's check but before the send: the cancel wins.
        id, *_ = self.make(); self.g.on["GET drafts"] = lambda: self.assertEqual(self.ask("POST", f"/{id}/cancel")[0], 200); self.later(601); self.assertEqual((self.g.sent, self.state(id)), ([], "cancelled"))
        # While Gmail is being asked: the send wins, and the cancel is told so.
        self.g.on = {}; id, *_ = self.make(); got = []; self.g.on["POST messages/send"] = lambda: got.append(self.ask("POST", f"/{id}/cancel")); self.later(601)
        self.assertEqual(got, [(409, {"error": "sending"})]); self.assertEqual((len(self.g.sent), self.state(id)), (1, "sent")); self.assertEqual(self.ask("POST", f"/{id}/cancel"), (409, {"error": "sent"}))
    def test_draft_changed_or_gone(self):
        for what, do in (("changed", lambda d, m: self.g.draft(d)), ("gone", lambda d, m: self.g.drafts.pop(d)), ("gone", lambda d, m: self.g.messages[m].update(labels=["TRASH"]))):
            id, d, m = self.make(); do(d, m); self.later(601); self.assertEqual(self.state(id), ("held", what)); self.assertEqual(self.g.sent, [])
            self.assertEqual(self.new_time(id, 600), (409, {"error": what}))
    def test_change_is_noticed_early(self):
        id, d, _ = self.make(99999); self.g.draft(d); self.later(s.CHECK + 1); self.assertEqual(self.state(id), ("held", "changed"))
    def test_changed_version_survives_the_send(self):
        id, d, m = self.make(); self.g.on["POST messages/send"] = lambda: self.g.draft(d); self.later(601); self.assertEqual((len(self.g.sent), self.state(id)), (1, "sent")); self.assertEqual(self.g.messages[self.g.drafts[d]]["labels"], ["DRAFT"])
        self.assertEqual(self.s.jobs.rows("SELECT tidy FROM jobs")[0]["tidy"], 0)
    def test_sign_in_ended(self):
        id, d, m = self.make(99999); self.g.signedOut = True; self.s.accounts[ME].until = 0; self.later(s.CHECK + 1); self.assertEqual(self.ask("GET", "")[1]["signin"], "ended")
        two, (d2, m2) = str(uuid.uuid4()), self.g.draft(); self.assertEqual(self.ask("PUT", "/" + two, self.body(two, d2, m2)), (424, {"error": "signin"})); self.assertIsNone(self.s.jobs.get(two))
        self.later(99999 - s.CHECK); self.assertEqual(self.state(id), "scheduled"); self.g.signedOut = False; self.later(30); self.assertEqual(self.state(id), "sent")
    def test_sign_in_file_half_written(self):
        id, *_ = self.make(); f = self.s.accounts[ME].files["token"]; open(f, "w").close(); self.s.accounts[ME].until = 0; self.later(601); self.assertEqual(self.state(id), "scheduled")
        with open(f, "w") as x: json.dump({"refresh_token": "c"}, x)
        self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_late(self):
        id, *_ = self.make(); self.later(600 + s.LATE - 5); self.assertEqual(self.state(id), "sent")
        id, *_ = self.make(); self.later(600 + s.LATE + 5); j = self.s.jobs.get(id); self.assertEqual((j["state"], j["why"], j["detail"]), ("held", "late", "off")); self.assertEqual(len(self.g.sent), 1)
        self.assertEqual(self.new_time(id, 60)[0], 200); self.later(61); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 2))
    def test_offline_then_back(self):
        id, *_ = self.make(); self.g.drop.add("GET drafts"); self.later(601); self.later(600); self.assertEqual(self.state(id), "scheduled"); self.g.drop.clear(); self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
        id, *_ = self.make(); self.g.drop.add("GET drafts"); self.later(601); self.later(s.LATE); j = self.s.jobs.get(id); self.assertEqual((j["state"], j["detail"]), ("held", "offline"))
    def test_no_answer(self):
        id, _, m = self.make(); self.g.lose.add("POST messages/send"); self.later(601); self.assertEqual(self.state(id), "sent"); self.assertEqual((len(self.g.sent), self.g.messages[m]["labels"]), (1, ["TRASH"]))   # found in Sent
        id, *_ = self.make(); self.g.lose.clear(); self.g.drop.add("POST messages/send"); self.later(601); self.g.drop.clear(); n = self.g.calls.count("POST messages/send")
        for _ in range(5): self.later(700)
        self.assertEqual(self.state(id), "unknown"); self.assertEqual(self.g.calls.count("POST messages/send"), n); self.assertEqual(self.ask("POST", f"/{id}/cancel"), (409, {"error": "unknown"}))
        self.assertEqual(self.ask("POST", f"/{id}/settle", {"went": False})[1]["state"], "cancelled"); self.assertEqual(len(self.g.sent), 1)
    def test_server_error_is_never_repeated(self):
        id, *_ = self.make(); self.g.codes["POST messages/send"] = 503; self.later(601); self.later(600); self.assertEqual((self.state(id), self.g.calls.count("POST messages/send")), ("unknown", 1))
    def test_refusals(self):
        id, *_ = self.make(); self.g.codes["POST messages/send"] = 400; self.later(601); j = self.s.jobs.get(id); self.assertEqual((j["state"], j["why"], j["detail"]), ("held", "refused", "400 TEST"))
        id, *_ = self.make(); self.g.codes["POST messages/send"] = 429; self.later(601); self.assertEqual(self.state(id), "scheduled"); self.g.codes.clear(); self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_killed_while_sending(self):
        for accepted in (False, True):
            id, _, m = self.make(); self.s.jobs.move(id, ("scheduled",), "sending", tried=int(time.time())); n = len(self.g.sent)
            if accepted: self.s.accounts[ME].send(self.s.jobs.rows("SELECT raw FROM jobs WHERE id=?", id)[0]["raw"], "t1")
            self.start(); self.assertEqual(self.state(id), "unknown"); self.later(601); self.later(60)
            self.assertEqual(self.state(id), "sent" if accepted else "unknown"); self.assertEqual(len(self.g.sent) - n, int(accepted)); self.assertEqual(self.g.messages[m]["labels"], ["TRASH"] if accepted else ["DRAFT"])
    def test_tidying_is_repeated(self):
        id, _, m = self.make(); self.g.codes["POST messages/trash"] = 503; self.later(601); self.assertEqual((self.state(id), self.g.messages[m]["labels"]), ("sent", ["DRAFT"])); self.g.codes.clear(); self.start(); self.later(61); self.assertEqual((len(self.g.sent), self.g.messages[m]["labels"]), (1, ["TRASH"]))
    def test_asking_twice(self):
        id, (d, m) = str(uuid.uuid4()), self.g.draft(); b = self.body(id, d, m); self.assertEqual(self.ask("PUT", "/" + id, b)[0], 200); self.assertEqual(self.ask("PUT", "/" + id, b)[0], 200)
        other = str(uuid.uuid4()); self.assertEqual(self.ask("PUT", "/" + other, self.body(other, d, m)), (409, {"error": "already"})); self.later(601); self.assertEqual(len(self.g.sent), 1)
    def test_cancel_before_the_request_arrives(self):
        id, (d, m) = str(uuid.uuid4()), self.g.draft(); self.assertEqual(self.ask("POST", f"/{id}/cancel")[0], 200); self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m)), (409, {"error": "cancelled"})); self.later(601); self.assertEqual(self.g.sent, [])
    def test_new_time(self):
        id, *_ = self.make(); self.assertEqual(self.new_time(id, 5000)[0], 200); self.later(601); self.assertEqual(self.g.sent, []); self.later(4400); self.assertEqual(len(self.g.sent), 1)
        id, *_ = self.make()
        for due in (int(time.time()) - 5, "soon", None, True, 1e12): self.assertEqual(self.ask("POST", f"/{id}/time", {"due": due, "was": self.s.jobs.get(id)["due"]}), (400, {"error": "time"}))
    def test_new_time_at_the_moment_of_sending(self):
        id, *_ = self.make()
        def again(): self.g.on = {}; self.assertEqual(self.new_time(id, 5000)[0], 200)
        self.g.on["GET drafts"] = again; self.later(601); self.assertEqual((self.g.sent, self.state(id)), ([], "scheduled")); self.later(5001); self.assertEqual((len(self.g.sent), self.state(id)), (1, "sent"))
    def by_hand(self, d, m, thread="t1", labels=("SENT",)):
        """One of Alex's Macs sent this version itself."""
        self.g.n += 1; self.g.messages[f"s{self.g.n}"] = {"labels": list(labels), "raw": f"{s.ONCE}: x\r\n{s.FROM}: {s.mark(m)}\r\n\r\nHi".encode(), "at": time.time(), "thread": thread}
    def test_already_sent_from_a_mac(self):
        # The Mac got no answer, so the draft is still there. The copy in Sent says it went.
        id, d, m = self.make(); self.by_hand(d, m); self.later(601); self.assertEqual((self.state(id), self.g.sent, self.g.messages[m]["labels"]), (("sent", "elsewhere"), [], ["TRASH"]))
        for what in ({"labels": ("DRAFT",)}, {"thread": "t2"}): id, d, m = self.make(); self.by_hand(d, m, **what); n = len(self.g.sent); self.later(601); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", n + 1))
        id, d, m = self.make(); self.by_hand(d, "another version"); self.g.codes["GET threads"] = 503; n = len(self.g.sent); self.later(601); self.assertEqual((self.state(id), len(self.g.sent)), ("scheduled", n)); self.g.codes.clear(); self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", n + 1))
    def test_already_sent_from_a_mac_that_tidied_up(self):
        # Sending by hand moves the draft to Trash. It still went, so Alex mustn't hear that it didn't.
        id, d, m = self.make(); self.by_hand(d, m); self.g.messages[m]["labels"] = ["TRASH"]; self.later(601); self.assertEqual((self.state(id), self.g.sent), (("sent", "elsewhere"), []))
        id, d, m = self.make(); self.g.messages[m]["labels"] = ["TRASH"]; self.later(601); self.assertEqual((self.state(id), self.g.sent), (("held", "gone"), []))
    def test_already_sent_from_a_mac_long_before_its_time(self):
        id, d, m = self.make(9000); self.by_hand(d, m); self.g.messages[m]["labels"] = ["TRASH"]; self.g.codes["GET threads"] = 503; self.later(301); self.assertEqual(self.state(id), "scheduled")   # no verdict without an answer
        self.g.codes.clear(); self.later(301); self.assertEqual((self.state(id), self.g.sent), (("sent", "elsewhere"), []))
        id, d, m = self.make(9000); self.g.messages[m]["labels"] = ["TRASH"]; self.later(301); self.assertEqual(self.state(id), ("held", "gone"))
    def test_already_sent_from_a_mac_while_this_was_off(self):
        id, d, m = self.make(); self.by_hand(d, m); self.later(600 + s.LATE + 5); self.assertEqual((self.state(id), self.g.sent), (("sent", "elsewhere"), []))
        id, d, m = self.make(); self.by_hand(d, m); self.g.codes["GET threads"] = 503; self.later(600 + s.LATE + 5); self.assertEqual((self.state(id), self.s.jobs.get(id)["detail"]), ("scheduled", "busy"))   # not known yet
        for _ in range(3): self.later(61)
        self.assertEqual(self.state(id), "scheduled"); self.g.codes.clear(); self.later(61); self.assertEqual((self.state(id), self.g.sent), (("sent", "elsewhere"), []))
        id, d, m = self.make(); self.g.codes["GET threads"] = 503; self.later(600 + s.LATE + 5); self.g.codes.clear(); self.later(61); self.assertEqual((self.state(id), self.g.sent), (("held", "late"), []))   # known, and it doesn't go an hour late
    def test_already_sent_is_not_scheduled(self):
        # The app must hear that it went, and not that the draft is gone. It would save the words as a new draft.
        for labels in (["DRAFT"], ["TRASH"]):
            id, (d, m) = str(uuid.uuid4()), self.g.draft(); self.by_hand(d, m); self.g.messages[m]["labels"] = labels; self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m)), (409, {"error": "sent"})); self.assertIsNone(self.s.jobs.get(id))
        id, d, m = self.make(); self.by_hand(d, m); self.assertEqual(self.new_time(id, 5000), (409, {"error": "sent"}))
    def test_the_mark(self):
        for h in ("", f"{s.FROM}: x\r\n", f"{s.FROM.upper()}: x\r\n"):   # an older app leaves it out
            raw = f"{s.ONCE}: 1\r\n{h}To: a\r\n\r\nbody\r\n{s.FROM}: y".encode(); out = s.marked(raw, "m1"); self.assertEqual(out, raw if h else f"{s.ONCE}: 1\r\n{s.FROM}: {s.mark('m1')}\r\nTo: a\r\n\r\nbody\r\n{s.FROM}: y".encode())
    def test_slow_request_for_an_older_version(self):
        # The older version passes Gmail's check, and then its answer takes a while. Meanwhile a newer one is scheduled.
        d, m = self.g.draft(); old, new, got, go = str(uuid.uuid4()), str(uuid.uuid4()), {}, threading.Event()
        first = self.body(old, d, m)
        def slow():
            self.g.on.clear(); m2 = self.g.draft(d)[1]
            threading.Thread(target=lambda: (got.update(new=self.ask("PUT", "/" + new, self.body(new, d, m2))), go.set())).start(); go.wait(0.4)
        self.g.on["GET threads"] = slow; got["old"] = self.ask("PUT", "/" + old, first); self.assertTrue(go.wait(5))
        self.assertEqual(got["new"][0], 200, got); self.assertEqual(self.state(new), "scheduled"); self.later(601); self.assertEqual([r[0].split(b"\r\n")[0] for r in self.g.sent], [f"{s.ONCE}: {new}".encode()])
    def test_new_time_asked_twice(self):
        id, *_ = self.make(); a = self.s.jobs.get(id)["due"]; b, c = a + 1000, a + 2000
        for _ in range(2): self.assertEqual(self.ask("POST", f"/{id}/time", {"due": b, "was": a})[1]["due"], b)   # its answer was lost
        self.assertEqual(self.ask("POST", f"/{id}/time", {"due": c, "was": b})[0], 200); self.assertEqual(self.ask("POST", f"/{id}/time", {"due": b, "was": a}), (409, {"error": "moved"})); self.assertEqual(self.s.jobs.get(id)["due"], c)   # held up on the way
        self.assertEqual(self.ask("POST", f"/{id}/time", {"due": b, "was": "x"}), (400, {"error": "request"})); self.later(2601); self.assertEqual(self.state(id), "sent"); self.assertEqual(self.ask("POST", f"/{id}/time", {"due": c, "was": b})[1]["state"], "sent"); self.assertEqual(self.ask("POST", f"/{id}/time", {"due": c + 99, "was": c})[1]["error"], "sent")
    def test_a_rejected_sign_in_is_not_repeated_blindly(self):
        # Gmail rejects the sign-in at the send. While it's renewed, an agent replaces the draft.
        id, d, m = self.make(); self.g.codes["POST messages/send"] = 401
        def renewed(): self.g.codes.clear(); self.g.on.clear(); self.g.draft(d)
        self.g.on["POST messages/send"] = lambda: self.g.on.update({"POST ": renewed}); self.later(601); self.assertEqual(self.g.sent, []); self.later(16); self.assertEqual((self.state(id), self.g.sent), (("held", "changed"), []))
        id, *_ = self.make(); self.g.codes["POST messages/send"] = 401; self.later(601); self.assertEqual(self.state(id), "scheduled"); self.g.codes.clear(); self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_an_old_look_does_not_count(self):
        id, *_ = self.make(); was, s.FRESH = s.FRESH, 0.05; self.addCleanup(setattr, s, "FRESH", was)
        self.g.on["GET threads"] = lambda: time.sleep(0.1); self.later(601); self.assertEqual((self.state(id), self.g.sent), ("scheduled", [])); self.g.on.clear(); s.FRESH = was; self.later(16); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_new_time_while_the_first_request_is_slow(self):
        # The first request is still asking Gmail when the app asks again, with too little time left for a new one.
        id, *_ = self.make(); j = self.s.jobs.get(id); b = {"due": int(time.time()) + 30, "was": j["due"], "op": "a"}; got, busy, go = {}, threading.Event(), threading.Event()
        def slow(): self.g.on.clear(); busy.set(); go.wait(5)
        self.g.on["GET threads"] = slow; one = threading.Thread(target=lambda: got.update(one=self.ask("POST", f"/{id}/time", b))); one.start(); self.assertTrue(busy.wait(5))
        two = threading.Thread(target=lambda: got.update(two=self.ask("POST", f"/{id}/time", b))); two.start(); time.sleep(0.2); self.assertNotIn("two", got); go.set(); one.join(5); two.join(5)
        self.assertEqual([got[k][1].get("due") for k in ("one", "two")], [b["due"]] * 2, got)
    def test_what_became_of_a_new_time(self):
        id, d, m = self.make(); a = self.s.jobs.get(id)["due"]; ask = lambda due, was, op: self.ask("POST", f"/{id}/time", {"due": due, "was": was, "op": op})
        self.assertEqual(ask(a + 100, a, "one")[0], 200); self.s.jobs.move(id, ("scheduled",), "held", "changed"); self.start(); r = ask(a + 100, a, "one"); self.assertEqual((r[0], r[1]["state"], r[1]["due"]), (200, "held", a + 100))   # it did get that time
        # A no stays a no, also when the same request turns up once more and would fit by then.
        self.assertEqual(ask(a + 200, a, "two"), (409, {"error": "moved"})); self.assertEqual(ask(a, a + 100, "three")[0], 200); self.assertEqual(ask(a + 200, a, "two"), (409, {"error": "moved"})); self.assertEqual(self.s.jobs.get(id)["due"], a)
        # Gmail being out of reach isn't a no.
        self.g.codes["GET drafts"] = 503; self.assertEqual(ask(a + 300, a, "four")[0], 503); self.g.codes.clear(); self.assertEqual(ask(a + 300, a, "four")[1]["due"], a + 300)
        self.assertEqual(ask(a, a + 300, "x" * 65), (400, {"error": "request"})); self.assertEqual(ask(a, a + 300, 5), (400, {"error": "request"}))
        self.s.jobs.run("UPDATE moves SET at=at-?", s.KEEP + 9); self.s.step(); self.assertEqual(self.s.jobs.rows("SELECT * FROM moves"), [])
    def test_another_version_went(self):
        # Alex's first change to a draft made a second one, and that went while the first was waiting here.
        def other(line, n): self.g.messages[n] = {"labels": ["SENT"], "raw": f"{s.ONCE}: x\r\n{s.FROM}: y\r\n{s.LINE}: {line}\r\n\r\nHi".encode(), "at": time.time(), "thread": "t1"}
        id, d, m = self.make(); other(s.mark(m), "o1"); self.later(601); self.assertEqual((self.state(id), self.g.sent, self.g.messages[m]["labels"]), (("held", "another"), [], ["DRAFT"]))
        self.assertEqual(self.new_time(id, 600), (409, {"error": "another"})); ok = {"due": int(time.time() + self.ahead + 600), "was": self.s.jobs.get(id)["due"], "again": True}; self.assertEqual(self.ask("POST", f"/{id}/time", ok)[0], 200); self.later(601); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))   # now he knows
        # The same, long before its time, and once more after he said so.
        id, (d, m) = str(uuid.uuid4()), self.g.draft(); raw = lambda: base64.urlsafe_b64encode(f"{s.ONCE}: {id}\r\n{s.LINE}: abc\r\nTo: x@example.com\r\n\r\nHi".encode()).decode(); other("abc", "o2")
        self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m, 9000, raw=raw())), (409, {"error": "another"})); self.assertIsNone(self.s.jobs.get(id)); self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m, 9000, raw=raw(), again=True))[0], 200)
        self.start(); self.later(301); self.assertEqual(self.state(id), "scheduled"); other("abc", "o3"); self.later(301); self.assertEqual(self.state(id), ("held", "another"))
    def test_jobs_from_before_the_line(self):
        id, d, m = self.make(); self.s.jobs.run("ALTER TABLE jobs DROP COLUMN line"); self.s.jobs.run("ALTER TABLE jobs DROP COLUMN known"); self.start(); self.assertEqual(self.s.jobs.rows("SELECT line,known FROM jobs"), [{"line": s.mark(m), "known": ""}]); self.later(601); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_a_refusal_is_remembered_with_its_reason(self):
        id, *_ = self.make(); a = self.s.jobs.get(id)["due"]; b = {"due": a + 100, "was": a, "op": "x"}; self.g.codes["GET drafts"] = 400; r = self.ask("POST", f"/{id}/time", b); self.assertEqual(r, (409, {"error": "refused", "detail": "400 TEST"})); self.g.codes.clear(); self.assertEqual(self.ask("POST", f"/{id}/time", b), r)
    def test_an_app_that_does_not_say_what_it_saw(self):
        id, *_ = self.make(); a = self.s.jobs.get(id)["due"]; self.assertEqual(self.ask("POST", f"/{id}/time", {"due": a + 100})[0], 409); self.assertEqual(self.s.jobs.get(id)["due"], a)
    def test_new_time_while_an_overdue_one_is_looked_up(self):
        id, *_ = self.make(); self.ahead += 600 + s.LATE + 5; n = []
        def picked(): self.g.on.clear(); n.append(self.new_time(id, 100)[0]); self.g.codes["GET threads"] = 400
        self.g.on["GET threads"] = picked; self.s.step(); self.g.codes.clear(); self.assertEqual((n, self.state(id)), ([200], "scheduled")); self.later(101); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_waiting_jobs_are_always_listed(self):
        ids = [self.make(s.KEEP + 9999)[0] for _ in range(4)]; self.s.jobs.move(ids[1], ("scheduled",), "held", "late"); self.s.jobs.move(ids[2], ("scheduled",), "unknown"); self.s.jobs.move(ids[3], ("scheduled",), "cancelled"); self.s.jobs.run("UPDATE jobs SET changed=changed-?", s.KEEP + 99)
        self.assertEqual({j["id"] for j in self.ask("GET", "")[1]["jobs"]}, set(ids[:3])); self.s.step(); self.assertIsNone(self.s.jobs.get(ids[3])); self.assertEqual(self.state(ids[0]), "scheduled")
    def test_newer_version_takes_over(self):
        for was in ("scheduled", "held"):
            id, d, m = self.make(); self.s.jobs.move(id, ("scheduled",), was); _, m2 = self.g.draft(d); two = str(uuid.uuid4()); self.assertEqual(self.ask("PUT", "/" + two, self.body(two, d, m2))[0], 200); self.assertEqual((self.state(id), self.state(two)), (("cancelled", "newer"), "scheduled"))
            n = len(self.g.sent); self.later(601); self.assertEqual(len(self.g.sent), n + 1)
        id, d, m = self.make(); self.s.jobs.move(id, ("scheduled",), "unknown"); _, m2 = self.g.draft(d); two = str(uuid.uuid4()); self.assertEqual(self.ask("PUT", "/" + two, self.body(two, d, m2)), (409, {"error": "unknown"})); self.assertEqual((self.state(id), self.s.jobs.get(two)), ("unknown", None))
        self.assertEqual(self.ask("PUT", "/" + str(uuid.uuid4()), self.body(str(uuid.uuid4()), d, m2))[0], 400); self.make()   # a refusal leaves nothing half done
    def test_the_clock_moves_while_gmail_is_asked(self):
        id, *_ = self.make(); self.g.on["GET drafts"] = lambda: setattr(self, "ahead", self.ahead + s.LATE); self.later(601); self.assertEqual((self.state(id), self.g.sent), (("held", "late"), []))
        self.g.on = {}; id, *_ = self.make(); self.g.on["GET drafts"] = lambda: setattr(self, "ahead", self.ahead - 300); self.later(601); self.assertEqual((self.state(id), self.g.sent), ("scheduled", [])); self.g.on = {}; self.later(301); self.assertEqual((self.state(id), len(self.g.sent)), ("sent", 1))
    def test_disk_full_after_the_send(self):
        id, _, m = self.make(); move = self.s.jobs.move
        def full(i, was, to, *a, **k):
            if "sending" in was: raise sqlite3.OperationalError("database or disk is full")
            return move(i, was, to, *a, **k)
        self.s.jobs.move = full; self.later(601); self.assertEqual((self.state(id), len(self.g.sent)), ("sending", 1)); self.s.jobs.move = move; self.later(61); self.later(61); self.assertEqual((self.state(id), len(self.g.sent), self.g.messages[m]["labels"]), ("sent", 1, ["TRASH"]))
    def test_messages_stay_on_the_disk_until_they_go(self):
        self.make(99999); seen = []; rows = self.s.jobs.rows
        def watch(sql, *a): r = rows(sql, *a); seen.extend(x.get("raw") for x in r); return r
        self.s.jobs.rows = watch; self.later(s.CHECK + 1); self.assertEqual([x for x in seen if x], []); self.later(99999); self.assertEqual(len([x for x in seen if x]), 1)
    def test_found_after_a_long_time_among_many(self):
        id, _, m = self.make(); self.g.lose.add("POST messages/send"); self.g.codes["GET messages"] = 503; self.later(601); self.assertEqual(self.state(id), "unknown"); self.g.codes.clear()
        for i in range(7): self.g.messages[f"x{i}"] = {"labels": ["SENT"], "raw": b"To: x\r\n\r\nHi", "at": time.time()}
        self.s.jobs.run("UPDATE jobs SET tried=tried-?", 30 * 86400); self.later(700); self.assertEqual(self.state(id), "unknown")   # not sent then
        for x in self.g.messages.values():
            if "at" in x: x["at"] -= 30 * 86400
        self.later(21601); self.assertEqual((self.state(id), self.g.messages[m]["labels"]), ("sent", ["TRASH"]))
    def test_a_callers_token_that_ended(self):
        self.g.lasts = 0; self.assertEqual(self.ask("GET", "")[0], 200); del self.g.tokens["app-me"]; self.assertEqual(self.ask("GET", "")[0], 401)
        self.g.tokens["app-me"] = (ME, "https://www.googleapis.com/auth/gmail.modify"); self.g.lasts = 3600; self.ask("GET", ""); n = len(self.g.calls); self.ask("GET", ""); self.assertEqual(len(self.g.calls), n)   # asked once while it lasts
    def test_only_the_owner(self):
        id, d, m = self.make()
        for t in ("nobody", "reader", ""): self.assertEqual(self.ask("GET", "", token=t)[0], 401, t)
        self.assertEqual(self.ask("GET", "", token="app-other")[1]["jobs"], [])
        for p in ("cancel", "time", "settle"): self.assertEqual(self.ask("POST", f"/{id}/{p}", {"due": int(time.time()) + 99, "went": True}, token="app-other")[0], 404)
        self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m), token="app-other")[0], 409); self.assertEqual(self.state(id), "scheduled")
        self.g.codes["POST "] = 500; self.assertEqual(self.ask("GET", "", token="new")[0], 503)
    def test_bad_requests(self):
        id, (d, m) = str(uuid.uuid4()), self.g.draft()
        for more in ({"raw": "!!"}, {"raw": base64.b64encode(b"To: x\r\n\r\nHi").decode()}, {"draft": "../x"}, {"message": 5}, {"draft": ""}): self.assertEqual(self.ask("PUT", "/" + id, self.body(id, d, m) | more)[0], 400, more)
        self.assertEqual(self.ask("GET", "/../x")[0], 404); self.assertIsNone(self.s.jobs.get(id))


if __name__ == "__main__": unittest.main()
