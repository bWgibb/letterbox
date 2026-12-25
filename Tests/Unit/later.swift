import Foundation
@testable import MailCore

func laterTests() async throws {
    // Reading times. Friday 18 December 2026, 4:12 PM.
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Costa_Rica")!
    let now = c.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 16, minute: 12))!
    let f = DateFormatter(); f.calendar = c; f.timeZone = c.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
    for (s, want) in [("mon 8am", "2026-12-21 08:00"), ("Monday at 8:30 a.m.", "2026-12-21 08:30"), ("monday", "2026-12-21 08:00"), ("tomorrow 2:30pm", "2026-12-19 14:30"), ("tomorrow 9", "2026-12-19 09:00"), ("tue 3", "2026-12-22 15:00"), ("fri 5pm", "2026-12-18 17:00"), ("fri 9am", "2026-12-25 09:00"),
                      ("6pm", "2026-12-18 18:00"), ("9am", "2026-12-19 09:00"), ("tonight", "2026-12-18 18:00"), ("tonight 9pm", "2026-12-18 21:00"), ("tonight at 9", "2026-12-18 21:00"), ("mon afternoon", "2026-12-21 13:00"), ("this evening", "2026-12-18 18:00"), ("dec 24 noon", "2026-12-24 12:00"), ("24 dec, 14:30", "2026-12-24 14:30"), ("jan 4th", "2027-01-04 08:00"), ("4 jan 2027 10am", "2027-01-04 10:00"), ("2026-12-24 8am", "2026-12-24 08:00"),
                      ("in 2 hours", "2026-12-18 18:12"), ("in 45 min", "2026-12-18 16:57"), ("in an hour", "2026-12-18 17:12"), ("in 3 days", "2026-12-21 16:12"), ("tomorrow morning", "2026-12-19 08:00"), ("12am sat", "2026-12-19 00:00"), ("12pm tue", "2026-12-22 12:00"), ("thurs 10", "2026-12-24 10:00"),
                      ("tomorrow morning 6", "2026-12-19 06:00"), ("tomorrow evening 8:00", "2026-12-19 20:00"), ("mon afternoon 2:30", "2026-12-21 14:30"), ("mon evening 7pm", "2026-12-21 19:00"), ("6 tomorrow evening", "2026-12-19 18:00"), ("mon 18:30 evening", "2026-12-21 18:30"), ("in 1 minute", "2026-12-18 16:13")] {
        equal("reads \"\(s)\"", LaterTime.read(s, now: now, calendar: c).map(f.string) ?? "nothing", want) }
    for s in ["", "today", "today 3pm", "soon", "mon 25:00", "8am 9am", "feb 30", "mon tue", "13pm", "in 0 min", "2 years", "dec", "mon 14", "5 6", "in 900 days", "lunch mon", "2020-01-01", "mon 7:３０", "mon ７:30", "in ３ hours", "mon morning 3pm", "mon evening 8am", "mon 14:00 morning", "mon evening 2", "mon morning 12"] { check("doesn't guess at \"\(s)\"", LaterTime.read(s, now: now, calendar: c) == nil, "\(String(describing: LaterTime.read(s, now: now, calendar: c).map(f.string)))") }
    do {   // New York's clocks skip from 2 to 3 on 14 March 2027
        var n = Calendar(identifier: .gregorian); n.timeZone = TimeZone(identifier: "America/New_York")!; let eve = n.date(from: DateComponents(year: 2027, month: 3, day: 13, hour: 12))!
        check("a time the clocks skip isn't moved", LaterTime.read("tomorrow 2:30am", now: eve, calendar: n) == nil); check("the next one counts", LaterTime.read("tomorrow 3:30am", now: eve, calendar: n).map { $0.timeIntervalSince(eve) } == 14.5 * 3600)
        check("a moment to press Return", LaterTime.still(eve.addingTimeInterval(55), eve) != nil && LaterTime.still(eve.addingTimeInterval(5), eve) == nil)
    }
    func offers(_ day: Int, _ h: Int) -> String { let o = LaterTime.offers(now: c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))!, calendar: c); return o.list.map { $0.name + " " + f.string(from: $0.date).suffix(11) }.joined(separator: ", ") + " > " + o.list[o.pick].name }
    equal("Friday afternoon offers", offers(18, 16), "This evening 12-18 18:00, Tomorrow morning 12-19 08:00, Monday morning 12-21 08:00 > Monday morning")
    equal("Sunday offers", offers(20, 20), "Tomorrow morning 12-21 08:00 > Tomorrow morning"); equal("Tuesday morning offers", offers(22, 9), "This afternoon 12-22 13:00, This evening 12-22 18:00, Tomorrow morning 12-23 08:00, Monday morning 12-28 08:00 > Tomorrow morning")
    equal("Saturday offers", offers(19, 10), "This afternoon 12-19 13:00, This evening 12-19 18:00, Tomorrow morning 12-20 08:00, Monday morning 12-21 08:00 > Monday morning")

    // Scheduling, against a fake Gmail and a fake the server
    let monday = Date().addingTimeInterval(3 * 86400), said = Notes()
    func engine(_ g: FakeGmail, _ s: Store) -> SyncEngine { SyncEngine(account: me, client: GmailClient(transport: g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity), retryDelay: 0.001), store: s, later: LaterClient(base: FakeHome.url, transport: g, tokens: FakeTokens()), changed: {}, report: { _ in }, notice: { said.add($0) }) }
    func start() async throws -> (Rig, FakeHome, StoredDraft) { var r = try rig([mail("1", thread: "t", from: "Mark <mark@example.com>", subject: "Fault rating")]); let h = FakeHome(r.g); r.e = engine(r.g, r.s); r.g.agent(agentDraft(), thread: "t"); try await load(r); try await r.e.syncOnce(); return (r, h, try version(r)) }
    func fails(_ f: () async throws -> Void) async -> String { do { try await f(); return "" } catch { return "\(error)" } }
    func waiting(_ r: Rig) throws -> [String] { try [r.s.threads(.drafts).count, r.s.threads(.scheduled).count].map(String.init) }
    do {
        let (r, h, d) = try await start(), j = try await r.e.schedule(d, at: monday)
        check("The server has it", h.state(d.message) == .scheduled && j.state == .scheduled && r.s.later(me, draft: d.id, message: d.message) == j); equal("it moves from Drafts to Scheduled", try waiting(r), ["0", "1"]); equal("and isn't counted as a draft", r.s.draftCount(nil), 0)
        func name() throws -> String { try r.s.threads(.inbox)[0].names(own: [me]) }; equal("in the Inbox it says Scheduled", try name(), "Scheduled, Mark"); equal("with its time", try r.s.threads(.inbox)[0].later?.due, j.due)
        for (s, want) in [("held", "Not sent, Mark"), ("lost", "Not sent, Mark"), ("unknown", "Not known, Mark"), ("asking", "Not known, Mark"), ("sending", "Sending, Mark"), ("scheduled", "Scheduled, Mark")] { try r.s.w.run("UPDATE later SET state=?", [s]); equal("\(s) in the Inbox", try name(), want) }
        var two = try r.s.threads(.inbox)[0], extra = two.draft!; extra.id = "other"; two.messages.append(extra); equal("one that's still unfinished comes first", two.names(own: [me]), "Draft, Mark"); check("and shows no time", two.later == nil)
        two.jobs["other"] = LaterJob(id: "o", draft: "o", message: "other", thread: "t", subject: "", to: "", due: j.due - 60, state: .scheduled); equal("of two scheduled, the sooner shows", two.later?.id, "o"); two.jobs["other"]!.message = "older"; equal("one that was changed since won't go", two.names(own: [me]), "Not sent, Mark")
        check("it can't be sent from here", await fails { try await r.e.send(d) } == "already" && r.g.sent.isEmpty); check("or scheduled twice", await fails { try await r.e.schedule(d, at: monday) } == "already" && h.all.count == 1)
        let n = Store.reopened(r); check("a restart remembers", n.later(me, draft: d.id, message: d.message)?.state == .scheduled)
        try await h.due(); try await r.e.refreshLater(); equal("once sent it leaves both lists", try waiting(r), ["0", "0"]); check("it went once, byte for byte", r.g.sent.count == 1 && bodyOf(r.g.sent[0]) == bodyOf(d.raw)); check("Alex hears about it", said.all.last?.hasPrefix("Sent as scheduled") == true)
        try await r.e.syncOnce(); do { let w = await fails { try await r.e.send(d) }; check("it still can't go twice", w == "went" && r.g.sent.count == 1, w) }; try await r.e.refreshLater(); equal("and he hears once", said.all.filter { $0.hasPrefix("Sent as") }.count, 1)
    }
    do {   // cancel, then send by hand; a new time
        let (r, h, d) = try await start(); var j = try await r.e.schedule(d, at: monday); try await r.e.move(j, to: monday.addingTimeInterval(3600)); equal("new time", r.s.later(id: j.id)?.due, j.due + 3600)
        try await r.e.cancel(j); equal("back in Drafts", try waiting(r), ["1", "0"]); check("and a draft in the Inbox again", try r.s.threads(.inbox)[0].names(own: [me]).hasPrefix("Draft, ")); try await h.due(); try await r.e.send(d); equal("sent once, by hand", r.g.sent.count, 1)
        let (p, k, e) = try await start(); j = try await p.e.schedule(e, at: monday); k.offline = true; equal("no cancel without the server", await fails { try await p.e.cancel(j) }, "no(\"The server can\\'t be reached\")"); check("so no sending by hand either", await fails { try await p.e.send(e) } == "already" && p.g.sent.isEmpty)
        k.offline = false; k.set(j.id, .sending); equal("too late to cancel", await fails { try await p.e.cancel(j) }, "no(\"It\\'s being sent right now\")"); check("it stays held here", p.s.later(id: j.id) != nil)
    }
    do {   // taken out of the settings while something is scheduled
        let (r, _, d) = try await start(); func bare() -> SyncEngine { SyncEngine(account: me, client: GmailClient(transport: r.g, tokens: FakeTokens()), store: r.s, changed: {}, report: { _ in }) }
        check("without a server nothing can be scheduled", await bare().knowsLater()); _ = try await r.e.schedule(d, at: monday); check("unless something still is", await !bare().knowsLater())
    }
    do {   // The server can't take it
        let (r, h, d) = try await start(); h.offline = true; equal("The server is off", await fails { try await r.e.schedule(d, at: monday) }, "no(\"The server can\\'t be reached\")"); equal("the draft stays a draft", try waiting(r), ["1", "0"]); h.offline = false
        for (c, b, want) in [(424, #"{"error":"signin"}"#, "no(\"The server\\'s Gmail sign-in has ended\")"), (401, #"{"error":"caller"}"#, "no(\"The server didn\\'t accept this account\")"), (409, #"{"error":"changed"}"#, "changed")] { h.says = (c, b); equal("The server says \(c)", await fails { try await r.e.schedule(d, at: monday) }, want); check("nothing is left behind", r.s.laterJobs().isEmpty) }
        h.says = nil; r.g.agent(agentDraft(body: "Newer"), over: d.id); equal("an agent replaced it", await fails { try await r.e.schedule(d, at: monday) }, "changed"); try await r.e.syncOnce(); check("the new version is shown", try version(r).message != d.message)
    }
    for arrived in [true, false] {   // no answer
        let (r, h, d) = try await start(); if arrived { h.lose = 1 } else { h.drop = 1 }
        equal("no answer is not known", await fails { try await r.e.schedule(d, at: monday) }, "unsure"); h.offline = true; check("meanwhile it can't be sent", await fails { try await r.e.send(d) } == "already"); equal("sign-out waits", r.s.unfinished(me), 1); h.offline = false
        let s = Store.reopened(r), e = engine(r.g, s); try await e.refreshLater()
        if arrived { equal("The server had it", s.later(me, draft: d.id, message: d.message)?.state, .scheduled) } else { check("The server never got it", s.laterJobs().isEmpty && said.all.last?.hasPrefix("Not scheduled after all") == true); check("and won't take it late", h.all.map(\.state) == [.cancelled]); try await e.send(d); equal("so it can go by hand", r.g.sent.count, 1) }
    }
    for (c, b) in [(502, "Bad Gateway"), (500, #"{"error":"server"}"#), (200, "<html>")] { let (r, h, d) = try await start(); h.says = (c, b); equal("answer \(c) proves nothing", await fails { try await r.e.schedule(d, at: monday) }, "unsure"); equal("so it's still held", r.s.laterJobs().map(\.state), [.asking]) }
    do {   // not sent
        let (r, h, d) = try await start(), j = try await r.e.schedule(d, at: monday); r.g.agent(agentDraft(body: "Newer"), over: d.id); try await h.due(); try await r.e.refreshLater(); try await r.e.syncOnce()
        let v = r.s.later(me, draft: d.id, message: try r.s.threads(.scheduled)[0].draft!.id); check("a changed draft shows as not sent", v?.state == .held && v?.why == "changed" && v?.failed == true && r.g.sent.isEmpty); equal("it isn't a stray", r.s.laterStrays().count, 0); check("Alex hears about it", said.all.last?.hasPrefix("Not sent") == true)
        try await r.e.cancel(j); equal("the newer version is a draft again", try waiting(r), ["1", "0"])
        let (p, k, e) = try await start(); _ = try await p.e.schedule(e, at: monday); p.g.modify([e.message], add: ["TRASH"], remove: []); try await k.due(); try await p.e.refreshLater(); try await p.e.syncOnce(); equal("one whose draft is gone is kept apart", p.s.laterStrays().map(\.why), ["gone"])
        let (q, m, x) = try await start(), y = try await q.e.schedule(x, at: monday); m.forget(y.id); try await q.e.refreshLater(); equal("The server losing it isn't quiet", q.s.later(id: y.id)?.state, .lost); check("and it's said once", said.all.last?.hasPrefix("Not sent") == true); let n = said.all.count; try await q.e.refreshLater(); equal("only once", said.all.count, n); try await q.e.cancel(y); try await q.e.send(x); equal("it can then go by hand", q.g.sent.count, 1)
    }
    do {   // not known, and Alex decides
        for went in [true, false] { let (r, h, d) = try await start(), j = try await r.e.schedule(d, at: monday); h.set(j.id, .unknown); try await r.e.refreshLater(); check("it can't be sent again", await fails { try await r.e.send(d) } == "already"); try await r.e.settle(r.s.later(id: j.id)!, went: went); equal("settled, \(went)", try waiting(r), [went ? "0" : "1", "0"]) }
    }
    do {   // Alex's other Mac
        let (r, h, d) = try await start(), j = try await r.e.schedule(d, at: monday), s = try Store(path: NSTemporaryDirectory() + "mail-test-\(UUID().uuidString).sqlite"); try s.addAccount(me); let e = engine(r.g, s); let two = Rig(g: r.g, s: s, e: e, path: ""); try await load(two); try await e.syncOnce(); try await e.refreshLater()
        equal("the other Mac shows it as scheduled", try waiting(two), ["0", "1"]); check("and can't send it", await fails { try await e.send(d) } == "already"); try await e.cancel(j); try await r.e.refreshLater(); equal("cancelled there, it's a draft here", try waiting(r), ["1", "0"]); _ = h
    }
    func second(_ r: Rig) async throws -> Rig { let s = try Store(path: NSTemporaryDirectory() + "mail-test-\(UUID().uuidString).sqlite"); try s.addAccount(me); let x = Rig(g: r.g, s: s, e: engine(r.g, s), path: ""); try await load(x); try await x.e.syncOnce(); return x }
    do {   // two Macs and one version
        let (r, h, d) = try await start(), b = try await second(r); try await r.e.schedule(d, at: monday)
        check("the other Mac asks before it sends", await fails { try await b.e.send(d) } == "already" && r.g.sent.isEmpty && h.all.count == 1)
        let (p, k, x) = try await start(), c = try await second(p); k.offline = true; p.g.arriving = { q in if q == "POST messages/send" { p.g.loseReplies = 1 } }
        equal("one Mac's send gets no answer", await fails { try await c.e.send(x) }, "unknown"); p.g.arriving = nil; equal("the other doesn't send it again", await fails { try await p.e.send(x) }, "went"); equal("one message", p.g.sent.count, 1)
        let m = Mime(p.g.sent[0]); check("what the recipient can read gives nothing away", m.header("X-Letterbox-Draft") == MessageBuilder.mark(x.message) && MessageBuilder.mark("abc") == "ba7816bf8f01cfea414140de5dae2223" && m.all("X-Letterbox-Draft").count == 1)
        let (q, _, y) = try await start(); q.g.failPaths["threads/t"] = 500; check("if Sent can't be checked, nothing goes", await fails { try await q.e.send(y) }.hasPrefix("refused") && q.g.sent.isEmpty)
    }
    do {   // two jobs for one draft, from two Macs
        let (r, h, d) = try await start(), j = try await r.e.schedule(d, at: monday); let n = r.g.agent(agentDraft(body: "Newer"), over: d.id); h.set(j.id, .held, why: "changed"); try await r.e.syncOnce(); let v = try r.s.draft(me, id: d.id)!
        try r.s.beginLater(LaterJob(id: "z", account: me, draft: v.id, message: n.message, thread: "t", subject: "", to: "", due: j.due - 60, state: .scheduled)); try await r.e.syncOnce()
        equal("one row in Scheduled", try r.s.threads(.scheduled).count, 1); equal("about the version on screen", r.s.later(me, draft: v.id, message: n.message)?.id, "z")
    }
    do {   // The server has it, but this Mac can't write that down
        let (r, h, d) = try await start(); try r.s.w.run("CREATE TRIGGER full BEFORE INSERT ON later WHEN new.state='scheduled' BEGIN SELECT RAISE(ABORT,'disk is full'); END"); let j = try await r.e.schedule(d, at: monday, after: [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])])
        check("that isn't a failure", j.state == .scheduled && r.s.laterJobs().map(\.state) == [.asking] && r.s.waitsToArchive(j.id) && r.g.labelsOf("1").contains("INBOX")); try r.s.w.run("DROP TRIGGER full"); try await r.e.refreshLater(); check("the next answer puts it right, and archives", r.s.laterJobs().map(\.state) == [.scheduled] && !r.s.waitsToArchive(j.id) && !r.g.labelsOf("1").contains("INBOX")); _ = h
    }
    for arrived in [true, false] {   // Scheduled, and no answer
        let (r, h, d) = try await start(); if arrived { h.lose = 1 } else { h.drop = 1 }; _ = await fails { try await r.e.schedule(d, at: monday, after: [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])]) }; try await r.e.push(); check("nothing is archived on a guess", r.g.labelsOf("1").contains("INBOX"))
        let s = Store.reopened(r), e = engine(r.g, s); try await e.refreshLater(); try await e.push(); equal("archived only if the server has it, \(arrived)", r.g.labelsOf("1").contains("INBOX"), !arrived); check("and only once", try s.w.rows("SELECT 1 FROM later_after") { $0.int(0) }.isEmpty)
    }
    do {   // changed here without a connection
        let (r, h, d) = try await start(); var l = Letter(account: me, kind: .edit, from: Address(name: "", email: me)); l.to = "mark@example.com"; l.subject = "S"; l.text = "Later words"; l.html = "Later words"; l.replaces = d.message; try r.s.keep(l, Carried(), saved: false)
        equal("the older version can't be sent", await fails { try await r.e.send(d) }, "newer"); equal("or scheduled", await fails { try await r.e.schedule(d, at: monday) }, "newer"); check("and nothing went", r.g.sent.isEmpty && h.all.isEmpty); equal("it's known which words are newer", r.s.newer(me, message: d.message), l.id)
        let n = try await r.e.save(letter: l.id); try await r.e.syncOnce(); check("once saved it can go", r.s.newer(me, message: n.message) == nil); try await r.e.send(n); check("with the later words", r.g.sent.count == 1 && Mime(r.g.sent[0]).plain?.text.contains("Later words") == true)
    }
    do {   // an old list must not undo a newer answer
        let (r, h, d) = try await start(), gate = Gate(); h.hold = { p in if p == "GET /v1/jobs" { await gate.pass() } }; let old = Task { try await r.e.refreshLater() }; await gate.reached(); let new = Task { try await r.e.schedule(d, at: monday) }; try await Task.sleep(for: .milliseconds(50)); await gate.open(); try await old.value; _ = try await new.value
        equal("a list asked for earlier changes nothing", r.s.laterJobs().map(\.state), [.scheduled]); equal("how the server is doing", r.s.laterHome(me)?.signin, "ok")
    }
}
final class Notes: @unchecked Sendable { private let l = NSLock(); private var n: [String] = []; func add(_ s: String) { l.withLock { n.append(s) } }; var all: [String] { l.withLock { n } } }
extension Store { static func reopened(_ r: Rig) -> Store { try! Store(path: r.path) } }
