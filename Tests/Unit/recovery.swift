import Foundation
@testable import MailCore

/// Two Macs, the server and an agent on the same mail, with answers that are refused, slow or lost.
func recoveryTests() async throws {
    func engine(_ g: FakeGmail, _ s: Store, _ said: Notes = Notes(), fresh: Double = 10) -> SyncEngine { SyncEngine(account: me, client: GmailClient(transport: g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity), retryDelay: 0.001, fresh: fresh), store: s, later: g.home == nil ? nil : LaterClient(base: FakeHome.url, transport: g, tokens: FakeTokens()), changed: {}, report: { _ in }, notice: { said.add($0) }) }
    func start(home: Bool = false, _ said: Notes = Notes()) async throws -> (Rig, StoredDraft) { var r = try rig([mail("1", thread: "t", from: "Mark <mark@example.com>", subject: "Fault rating")]); if home { _ = FakeHome(r.g) }; r.e = engine(r.g, r.s, said); r.g.agent(agentDraft(), thread: "t"); try await load(r); try await r.e.syncOnce(); return (r, try version(r)) }
    func second(_ r: Rig) async throws -> Rig { let s = try Store(path: NSTemporaryDirectory() + "mail-test-\(UUID().uuidString).sqlite"); try s.addAccount(me); let x = Rig(g: r.g, s: s, e: engine(r.g, s), path: ""); try await load(x); try await x.e.syncOnce(); return x }
    @Sendable func fails(_ f: () async throws -> Void) async -> String { do { try await f(); return "" } catch { return "\(error)" } }
    func letter(_ text: String, id: String = UUID().uuidString) -> Letter { var l = Letter(account: me, kind: .reply, from: Address(name: "Me", email: me)); l.id = id; l.to = "mark@example.com"; l.subject = "Re: Fault rating"; l.text = text; l.html = "<div>\(text)</div>"; l.thread = "t"; return l }
    func words(_ r: Rig) -> [String] { r.g.draftIDs().values.compactMap { r.g.raw($0).flatMap { Mime($0).plain?.text.trimmingCharacters(in: .whitespacesAndNewlines) } }.sorted() }
    func edit(_ r: Rig, _ id: String, _ t: String) throws { var l = try r.s.letter(id)!.0; l.text = t; l.html = t; try r.s.typed(l) }
    let archive = [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])]

    for (code, what) in [(400, "refused"), (429, "busy")] {   // Gmail turns a save away
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try edit(r, l.id, "Two")
        r.g.arriving = { p in if p.hasPrefix("PUT drafts/") { r.g.failPaths["drafts/\(a.id)"] = code } }; r.g.hold = { p in if p.hasPrefix("PUT drafts/") { r.g.failPaths = [:] } }
        check("a save that's \(what) is reported", await !fails { _ = try await r.e.save(letter: l.id) }.isEmpty); equal("the words aren't taken as saved, \(what)", r.s.unsavedLetters(), [l.id]); r.g.arriving = nil; r.g.hold = nil
        let n = try restarted(r); equal("they survive a restart, \(what)", try n.s.letter(l.id)?.0.text, "Two"); _ = try await n.e.save(letter: l.id); check("and reach Gmail in the same draft, \(what)", words(r).contains("Two") && !words(r).contains("One") && r.g.draftIDs()[a.id] != nil, "\(words(r))")
    }
    do {   // sent from the other Mac, which then puts the draft in Trash
        let (r, d) = try await start(), b = try await second(r); try await b.e.send(d); check("it's in Trash", r.g.draftIDs().isEmpty); equal("the first Mac hears that it went, not that it changed", await fails { try await r.e.send(d, after: archive) }, "went")
        check("one message, no new draft, and still archived", r.g.sent.count == 1 && r.g.draftIDs().isEmpty && !r.g.labelsOf("1").contains("INBOX")); equal("home or not, it's known afterwards", await fails { try await b.e.send(d) }, "went")
    }
    do {   // the same, with words typed since
        let said = Notes(), (r, _) = try await start(said), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let one = try await r.e.save(letter: l.id); try await r.e.syncOnce(); let b = try await second(r); try await b.e.send(try b.s.draft(me, message: one.message)!)
        try edit(r, l.id, "One, and more"); _ = try await r.e.save(letter: l.id); check("the new words are a separate draft that says so", try r.s.letter(l.id)?.0.went == true && words(r).contains("One, and more") && said.all.contains { $0.contains("already went") }, "\(words(r)) \(said.all)")
        let (p, d) = try await start(), c = try await second(p); var x = letter("Mine"); x.kind = .edit; x.replaces = d.message; try p.s.keep(x, Carried(), saved: false); try await c.e.send(d); _ = try await p.e.save(letter: x.id); check("so is the first change to an agent's draft that went", try p.s.letter(x.id)?.0.went == true && words(p) == ["Mine"])
    }
    do {   // sent by hand, then scheduled from the other Mac
        let (r, d) = try await start(home: true), b = try await second(r); r.g.home!.offline = true; try await b.e.send(d); r.g.home!.offline = false; equal("The server doesn't take what went", await fails { _ = try await r.e.schedule(d, at: Date().addingTimeInterval(9999)) }, "went"); check("and nothing waits", r.g.home!.all.isEmpty && r.s.laterJobs().isEmpty && r.g.draftIDs().isEmpty)
        let (p, x) = try await start(home: true), c = try await second(p); try await c.e.send(x); p.g.home!.says = (409, #"{"error":"gone"}"#); equal("nor is it called changed if the server only says it's gone", await fails { _ = try await p.e.schedule(x, at: Date().addingTimeInterval(9999)) }, "went")
    }
    for code in [429, 401] {   // Gmail puts a request off, and something happens before the next try
        let (r, d) = try await start(), b = try await second(r), once = Flag()
        r.g.arriving = { p in if p == "POST messages/send", once.first() { r.g.failPaths["messages/send"] = code } }; r.g.hold = { p in if p == "POST messages/send", r.g.failPaths["messages/send"] != nil { r.g.failPaths = [:]; try? await b.e.send(d) } }
        equal("a send that was put off looks again first, \(code)", await fails { try await r.e.send(d) }, "went"); equal("one message, \(code)", r.g.sent.count, 1); check("nothing left in the Outbox", r.s.outbox(now: Date().addingTimeInterval(999)).isEmpty)
        let (p, _) = try await start(), l = letter("One"), again = Flag(); try p.s.keep(l, Carried(), saved: false); let a = try await p.e.save(letter: l.id); try edit(p, l.id, "Two")
        p.g.arriving = { q in if q == "PUT drafts/\(a.id)", again.first() { p.g.failPaths["drafts/\(a.id)"] = code } }; p.g.hold = { q in if q == "PUT drafts/\(a.id)", p.g.failPaths["drafts/\(a.id)"] != nil { p.g.failPaths = [:]; p.g.agent(agentDraft(body: "The agent's words"), over: a.id) } }
        _ = try await p.e.save(letter: l.id); check("so does a save, \(code)", words(p).contains("The agent's words") && words(p).contains("Two"), "\(words(p))")
        let (q, x) = try await start(), o = Flag(); q.g.arriving = { z in if z == "POST messages/send" { q.g.failPaths["messages/send"] = o.first() ? code : nil } }; try await q.e.send(x); check("with nothing in the way it goes, once, \(code)", q.g.sent.count == 1 && q.g.draftIDs().isEmpty)
    }
    do {   // where replies go
        func notes(_ h: String) -> [String] { Outgoing(Data("From: Me <me@example.com>\r\nTo: a@example.com\r\nSubject: s\r\n\(h)\r\nx".utf8), allowed: [me]).notes }
        equal("someone beside Alex is named", notes("Reply-To: me@example.com, Other <other@example.com>\r\n"), ["Replies will also go to other@example.com"]); equal("so is everyone", notes("Reply-To: a@example.com, b@example.com\r\n"), ["Replies will go to a@example.com, b@example.com"]); check("Alex alone isn't news", notes("Reply-To: ME@example.com\r\n").isEmpty)
    }
    do {   // deleting a draft whose newer words are only here
        let (r, d) = try await start(); var l = letter("Offline words"); l.kind = .edit; l.replaces = d.message; try r.s.keep(l, Carried(), saved: false); let trash = Change(account: me, ids: [d.message], add: [Label.trash], remove: [], draft: true)
        let did = try r.s.perform([trash]); check("the words go too", r.s.unsavedLetters().isEmpty && r.s.newer(me, message: d.message) == nil); _ = try r.s.perform(did.map(\.inverse)); equal("and come back with Undo", r.s.newer(me, message: d.message), l.id)
        let done = try r.s.perform([trash]); try await r.e.syncOnce(); try await r.e.syncOnce(); check("nothing returns from the dead", r.g.draftIDs().isEmpty, "\(words(r))"); _ = try r.s.perform(done.map(\.inverse)); try await r.e.syncOnce(); try await r.e.syncOnce(); equal("Undo works after that too", words(r), ["Offline words"])
        l.id = "L9"; let v = try version(r); l.replaces = v.message; try r.s.keep(l, Carried(), saved: false); _ = try r.s.perform([Change(account: me, ids: [v.message], add: [Label.trash], remove: [], draft: true)]); check("a restart clears them away", try restarted(r).s.letter("L9") == nil)
    }
    do {   // deleted while the save is on its way
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try await r.e.syncOnce(); try edit(r, l.id, "Two"); let once = Flag()
        r.g.arriving = { p in if p == "PUT drafts/\(a.id)", once.first() { _ = try? r.s.perform([Change(account: me, ids: [a.message], add: [Label.trash], remove: [], draft: true)]) } }; _ = try await r.e.save(letter: l.id); try await r.e.syncOnce(); try await r.e.syncOnce(); check("the new version goes to Trash as well", r.g.draftIDs()[a.id] == nil, "\(words(r))")
    }
    do {   // an agent keeps the words of an unanswered save and changes where replies go
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try edit(r, l.id, "Two"); r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }
        let now = r.g.raw(r.g.draftIDs()[a.id]!)!; r.g.agent(now.replacing("MIME-Version: 1.0", "Reply-To: office@example.com\r\nMIME-Version: 1.0"), over: a.id); _ = try await r.e.save(letter: l.id); check("that draft is the agent's", r.g.draftIDs().values.contains { r.g.raw($0).map { Mime($0).header("Reply-To") == "office@example.com" } == true } && words(r).filter { $0 == "Two" }.count == 2)
        let (p, _) = try await start(); var x = letter("One"); try p.s.keep(x, Carried(), saved: false); let b = try await p.e.save(letter: x.id); x = try p.s.letter(x.id)!.0; x.text = "Two"; x.unsure = true; x.tried = nil; try p.s.keep(x, saved: false); p.g.agent(agentDraft(extra: "X-Letterbox-Edit: \(x.id)\r\n", body: "The agent's words"), over: b.id); _ = try await p.e.save(letter: x.id); check("an older build's unanswered save proves nothing", words(p).contains("The agent's words") && words(p).contains("Two"), "\(words(p))")
    }
    do {   // one letter Gmail never takes
        let said = Notes(), (r, _) = try await start(said), n = Counter(); try r.s.keep(letter("Bad", id: "A"), Carried(), saved: false); try r.s.w.run("UPDATE letters SET created=1"); try r.s.keep(letter("Good", id: "B"), Carried(), saved: false)
        r.g.arriving = { p in if p == "POST drafts" { r.g.failPaths["drafts"] = n.next() == 1 ? 400 : nil } }; r.g.hold = { p in if p == "POST drafts" { r.g.failPaths = [:] } }
        try await r.e.syncOnce(); check("the next one is saved", words(r).contains("Good") && r.s.unsavedLetters() == ["A"]); check("and Alex can see the first", r.s.refusedLetters().map(\.id) == ["A"] && r.s.refusedLetters()[0].refused?.contains("400") == true && said.all.contains { $0.contains("Outbox") })
        let asked = r.g.count("POST drafts"); try await r.e.syncOnce(); equal("it isn't sent up again every few seconds", r.g.count("POST drafts"), asked); _ = try await r.e.save(letter: "A"); check("once Gmail takes it, it's an ordinary draft", r.s.refusedLetters().isEmpty && words(r).contains("Bad"))
        let (p, _) = try await start(); try p.s.keep(letter("Slow", id: "A"), Carried(), saved: false); try p.s.w.run("UPDATE letters SET created=1"); try p.s.keep(letter("Good", id: "B"), Carried(), saved: false); let k = Counter(); p.g.arriving = { q in if q == "POST drafts", k.next() == 1 { p.g.loseReplies = 1 } }
        check("one without an answer is reported", await !fails { try await p.e.syncOnce() }.isEmpty); check("and holds up nobody", words(p).contains("Good") && p.s.unsavedLetters() == ["A"]); try await p.e.syncOnce(); equal("then it's found", words(p).filter { $0 == "Slow" }.count, 1)
    }
    do {   // too long away for Gmail to say what changed
        let (r, d) = try await start(); r.g.agent(agentDraft(subject: "While away")); r.g.agent(agentDraft(body: "Newer"), over: d.id); r.g.oldestHistory = 999_999; try await r.e.syncOnce(); r.g.oldestHistory = 0
        equal("new and changed drafts show", try r.s.threads(.drafts).count, 2); check("in their newest version", try r.s.draft(me, id: d.id)?.message != d.message)
    }
    for arrived in [true, false] {   // a new time, and no answer
        let said = Notes(), (r, d) = try await start(home: true, said), h = r.g.home!, at = Date().addingTimeInterval(9999), j = try await r.e.schedule(d, at: at), want = j.due + 3600
        if arrived { h.lose = 1 } else { h.drop = 1 }; h.offAfter = true; equal("no answer isn't a no", await fails { try await r.e.move(j, to: at.addingTimeInterval(3600), after: archive) }, "unsure"); h.offline = true; try? await r.e.refreshLater(); check("not while the server can't be reached either", r.s.moving(j.id) && !said.all.contains { $0.contains("unchanged") } && r.g.labelsOf("1").contains("INBOX"))
        h.offline = false; h.says = (503, #"{"error":"offline"}"#); try? await r.e.refreshLater(); check("nor while the server can't reach Gmail", r.s.moving(j.id)); h.says = nil
        let s = Store.reopened(r), e = engine(r.g, s, said); try await e.refreshLater(); try await e.push(); check("after a restart it's settled, and archived, \(arrived)", h.all[0].due == want && s.later(id: j.id)?.due == want && !s.moving(j.id) && !r.g.labelsOf("1").contains("INBOX"), "\(h.all[0].due - want)")
    }
    do {   // the first request is still on its way when the list is read, and then the server sends it
        let (r, d) = try await start(home: true), h = r.g.home!, at = Date().addingTimeInterval(9999), j = try await r.e.schedule(d, at: at); h.lose = 1; h.offAfter = true; _ = await fails { try await r.e.move(j, to: at.addingTimeInterval(60), after: archive) }; h.offline = false; try await h.due(); try await r.e.refreshLater(); try await r.e.push()
        check("gone at its new time, so archived", !r.g.labelsOf("1").contains("INBOX") && !r.s.moving(j.id) && r.s.later(id: j.id)?.state == .sent)
        let (p, x) = try await start(home: true), k = p.g.home!, y = try await p.e.schedule(x, at: at); k.drop = 1; _ = await fails { try await p.e.move(y, to: at.addingTimeInterval(60)) }; try await p.e.move(y, to: at.addingTimeInterval(120)); equal("a second new time waits for the first to be settled", k.all[0].due, y.due + 120)
    }
    @Sendable func trash(_ m: String) -> Change { Change(account: me, ids: [m], add: [Label.trash], remove: [], draft: true) }
    func rounds(_ r: Rig) async throws { for _ in 0..<3 { try await r.e.syncOnce() } }
    for first in [true, false] {   // a save reaches Gmail, its answer is lost, and the other Mac sends what it left
        for reply in [true, false] {
            let what = "\(first ? "first save" : "later save"), \(reply ? "reply" : "new message")", (r, _) = try await start(); var l = letter("One"); if !reply { l.kind = .new; l.thread = nil }; try r.s.keep(l, Carried(), saved: false)
            if !first { _ = try await r.e.save(letter: l.id); try edit(r, l.id, "Two") }; r.g.loseReplies = 1; check("no answer, \(what)", await !fails { _ = try await r.e.save(letter: l.id) }.isEmpty)
            let b = try await second(r), id = r.g.draftIDs().values.first { r.g.raw($0).map { Mime($0).header("X-Letterbox-Edit") == l.id } == true }!; try await b.e.send(try b.s.draft(me, message: id)!); equal("it went from there, \(what)", r.g.sent.count, 1)
            let d = try await r.e.save(letter: l.id), told = Outgoing(d.raw, allowed: [me]).notes.contains(Outgoing.went), stopped = await fails { try await r.e.send(d) } == "earlier"; check("Alex hears of it before the same words go again, \(what)", told || stopped, "\(told) \(stopped)")
            if stopped { equal("nothing went meanwhile, \(what)", r.g.sent.count, 1); try await r.e.send(d, again: true); equal("and it goes if he wants, \(what)", r.g.sent.count, 2) }
        }
    }
    do {   // the look at the draft is put off, and the other Mac sends meanwhile
        let (r, d) = try await start(), b = try await second(r), once = Flag(), path = "drafts/\(d.id)"
        r.g.arriving = { p in if p == "GET " + path, once.first() { r.g.failPaths[path] = 429 } }; r.g.hold = { p in if p == path, r.g.failPaths[path] != nil { r.g.failPaths = [:]; r.g.loseReplies = 1; _ = await fails { try await b.e.send(d) } } }
        equal("both looks start over", await fails { try await r.e.send(d) }, "went"); equal("so it goes once", r.g.sent.count, 1)
        let (p, x) = try await start(), slow = engine(p.g, p.s, fresh: 0.25), n = Counter(); p.g.arriving = { q in if q.hasPrefix("GET threads/"), n.next() < 3 { try? await Task.sleep(for: .milliseconds(300)) } }; try await slow.send(x); check("a look that took long is done again", n.next() == 4 && p.g.sent.count == 1)
        let (q, y) = try await start(), never = engine(q.g, q.s, fresh: 0.02); q.g.arriving = { z in if z.hasPrefix("GET threads/") { try? await Task.sleep(for: .milliseconds(40)) } }; check("and if it always does, nothing goes", await fails { try await never.send(y) }.contains("slow down") && q.g.sent.isEmpty && q.s.outbox(now: Date().addingTimeInterval(999)).isEmpty)
    }
    do {   // sent from the other Mac without an answer, so the draft is still there, and Alex types on
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id), b = try await second(r); r.g.loseReplies = 1; _ = await fails { try await b.e.send(try b.s.draft(me, message: a.message)!) }; try edit(r, l.id, "One, and more"); let d = try await r.e.save(letter: l.id); equal("it's the same draft", d.id, a.id); equal("Alex hears that a version went", await fails { try await r.e.send(d) }, "earlier"); equal("one message so far", r.g.sent.count, 1)
        // On the other Mac too, and after he closed it.
        try await b.e.syncOnce(); try r.s.forget(letter: l.id); try await r.e.syncOnce(); for x in [r, b] { equal("wherever it's opened", await fails { try await x.e.send(try x.s.draft(me, message: d.message)!) }, "earlier") }
    }
    do {   // the warning stays with the draft, and not with what goes
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id), b = try await second(r); try await b.e.send(try b.s.draft(me, message: a.message)!); try edit(r, l.id, "Two"); let d = try await r.e.save(letter: l.id); try await b.e.syncOnce()
        check("the other Mac shows it", try Outgoing(b.s.draft(me, message: d.message)!.raw, allowed: [me]).notes.contains(Outgoing.went)); try await b.e.send(try b.s.draft(me, message: d.message)!, again: true); check("whoever gets it doesn't see that", Mime(r.g.sent.last!).header("X-Letterbox-Earlier") == nil && Mime(r.g.sent.last!).header("X-Letterbox-Edit") == nil && Mime(r.g.sent.last!).header("X-Letterbox-Line") != nil)
    }
    do {   // changed on the other Mac and sent from there
        let (r, d) = try await start(), b = try await second(r); var x = letter("From the other Mac"); x.kind = .edit; x.replaces = d.message; x.line = MessageBuilder.mark(d.message); try b.s.keep(x, Carried(), saved: false); try await b.e.send(try await b.e.save(letter: x.id))
        var l = letter("From here"); l.kind = .edit; l.replaces = d.message; l.line = MessageBuilder.mark(d.message); try r.s.keep(l, Carried(), saved: false); let mine = try await r.e.save(letter: l.id); equal("another version counts as well", await fails { try await r.e.send(mine) }, "earlier"); check("in words", Outgoing(mine.raw, allowed: [me]).notes.contains(Outgoing.went))
        let (p, y) = try await start(); var k = letter("Mine"); k.kind = .edit; k.replaces = y.message; try p.s.keep(k, Carried(), saved: false); p.g.agent(agentDraft(body: "The agent's words"), over: y.id); let own = try await p.e.save(letter: k.id); check("a draft someone replaced is pointed out too", Outgoing(own.raw, allowed: [me]).notes.contains(Outgoing.parted) && words(p).contains("The agent's words"), "\(words(p))")
        let (q, z) = try await start(home: true), c = try await second(q); q.g.loseReplies = 1; _ = await fails { try await c.e.send(z) }; var n = letter("Later"); n.kind = .edit; n.replaces = z.message; n.line = MessageBuilder.mark(z.message); try q.s.keep(n, Carried(), saved: false); let v = try await q.e.save(letter: n.id); equal("scheduling asks the same", await fails { _ = try await q.e.schedule(v, at: Date().addingTimeInterval(9999)) }, "earlier"); check("and leaves nothing behind", q.s.laterJobs().isEmpty && q.g.home!.all.isEmpty); _ = try await q.e.schedule(v, at: Date().addingTimeInterval(9999), again: true); equal("until he says so", q.g.home!.all.count, 1)
    }
    do {   // deleted while the save is on its way, and then Undo
        for lost in [false, true] {
            let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try await r.e.syncOnce(); try edit(r, l.id, "Two"); let once = Flag(), did = Holder<[Change]>([])
            r.g.arriving = { p in if p == "PUT drafts/\(a.id)", once.first() { did.v = (try? r.s.perform([trash(a.message)])) ?? []; if lost { r.g.loseReplies = 1 } } }; _ = await fails { _ = try await r.e.save(letter: l.id) }; try await rounds(r)
            check("all of it is in Trash, lost \(lost)", r.g.draftIDs()[a.id] == nil && r.s.unsavedLetters().isEmpty, "\(words(r))"); _ = try r.s.perform(did.v.map(\.inverse)); try await rounds(r); check("Undo brings back what he wrote last, lost \(lost)", words(r).contains("Two") && !words(r).contains("One"), "\(words(r))")
        }
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try await r.e.syncOnce(); try edit(r, l.id, "Two"); r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }; _ = try r.s.perform([trash(a.message)]); let n = try restarted(r); try await rounds(n); check("also if the app quits before it's known", r.g.draftIDs()[a.id] == nil, "\(words(r))"); check("and then nothing is left of it", try restarted(n).s.letter(l.id) == nil)
    }
    do {   // a new message deleted while its first save is on its way
        for lost in [false, true] {
            let (r, _) = try await start(), l = letter("Two"); try r.s.keep(l, Carried(), saved: false); let n = r.g.draftIDs().count, once = Flag(); r.g.arriving = { p in if p == "POST drafts", once.first() { _ = try? r.s.bin(letter: l.id); if lost { r.g.loseReplies = 1 } } }
            _ = await fails { _ = try await r.e.save(letter: l.id) }; equal("Gmail did take it", r.g.draftIDs().count, n + 1); try await rounds(r); equal("so it goes to Trash, lost \(lost)", r.g.draftIDs().count, n)
        }
    }
    do {   // deleted before this Mac has heard of the version it just saved
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); let did = try r.s.perform([trash(a.message)]); equal("its ID is enough", did.count, 1); let was = r.s.pendingCount(); _ = try r.s.perform(did.map(\.inverse)); check("and Undo takes that back", r.s.pendingCount() == was - 1); try await rounds(r); check("so it's still there", words(r).contains("One"))
    }
    do {   // an answer that was lost, and then Gmail is busy
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try edit(r, l.id, "Two"); r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }
        r.g.arriving = { p in if p.hasPrefix("PUT drafts/") { r.g.failPaths["drafts/\(a.id)"] = 400 } }; r.g.hold = { p in if p.hasPrefix("PUT drafts/") { r.g.failPaths = [:] } }; _ = await fails { _ = try await r.e.save(letter: l.id) }; r.g.arriving = nil; r.g.hold = nil; let d = try await r.e.save(letter: l.id); check("it's still the same draft", d.id == a.id && words(r).filter { $0 == "Two" }.count == 1, "\(words(r))")
    }
    do {   // an agent changes only what the body is read as, or adds a second line for the same thing
        for (from, to) in [("MIME-Version: 1.0", "Content-Language: fr\r\nMIME-Version: 1.0"), ("MIME-Version: 1.0", "Cc: office@example.com\r\nMIME-Version: 1.0"), ("mark@example.com", "Mark Two <mark@example.com>")] {
            let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try edit(r, l.id, "Two"); r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }
            let now = r.g.draftIDs()[a.id]!; let theirs = r.g.agent(r.g.raw(now)!.replacing(from, to), over: a.id); _ = try await r.e.save(letter: l.id); check("that's the agent's: \(to.prefix(16))", r.g.draftIDs()[a.id] == theirs.message)
        }
    }
    do {   // its conversation was deleted for good
        let (r, _) = try await start(), l = letter("Still here"); r.g.lostThreads = ["t"]; try r.s.keep(l, Carried(), saved: false); try await r.e.syncOnce(); check("it's saved by itself", words(r).contains("Still here") && r.s.unsavedLetters().isEmpty, "\(words(r))")
        let (p, _) = try await start(); p.g.failPaths["drafts"] = nil; try p.s.keep(letter("Nowhere", id: "A"), Carried(), saved: false); p.g.arriving = { q in if q == "POST drafts" { p.g.failPaths["drafts"] = 404 } }; p.g.hold = { q in if q == "POST drafts" { p.g.failPaths = [:] } }; try await p.e.syncOnce(); equal("if that fails as well, it shows in the Outbox", p.s.refusedLetters().map(\.id), ["A"])
    }
    do {   // words that the build of 2026-12-18 marked as saved, though Gmail had refused them
        let (r, _) = try await start(); for id in ["A", "B"] { try r.s.keep(letter("One " + id, id: id), Carried(), saved: false); _ = try await r.e.save(letter: id) }; try await r.e.syncOnce()
        for id in ["A", "B"] { var l = try r.s.letter(id)!.0; l.text = "Two " + id; l.html = l.text; if id == "A" { l.line = nil }; try r.s.keep(l, saved: true) }; let n = try restarted(r); try await rounds(n); check("they reach Gmail after all", words(r).contains("Two A") && !words(r).contains("One A"), "\(words(r))"); check("this build's own record is believed", words(r).contains("One B"))
    }
    do {   // a new time that the server took, and then something else happened
        let (r, d) = try await start(home: true), h = r.g.home!, at = Date().addingTimeInterval(9999), j = try await r.e.schedule(d, at: at); h.lose = 1; h.offAfter = true; _ = await fails { try await r.e.move(j, to: at.addingTimeInterval(60), after: archive) }; h.offline = false; h.offAfter = false; h.set(j.id, .held, why: "changed"); try await r.e.refreshLater(); try await r.e.push()
        check("held since, but it did get that time, so it's archived", !r.g.labelsOf("1").contains("INBOX") && !r.s.moving(j.id) && r.s.later(id: j.id)?.state == .held)
        // The other Mac gave it another time while the picker was open here.
        let (p, x) = try await start(home: true), k = p.g.home!, b = try await second(p), seen = try await p.e.schedule(x, at: at); try await b.e.refreshLater(); try await b.e.move(b.s.later(id: seen.id)!, to: at.addingTimeInterval(500)); try await p.e.refreshLater(); check("a newer time stays", await fails { try await p.e.move(seen, to: at.addingTimeInterval(900)) }.contains("meanwhile") && k.all[0].due == seen.due + 500)
        let now = p.s.later(id: seen.id)!; try await p.e.move(now, to: at.addingTimeInterval(900)); equal("once Alex has seen it, he can change it", k.all[0].due, seen.due + 900)
        k.lose = 1; try? await p.e.move(p.s.later(id: seen.id)!, to: Date().addingTimeInterval(15)); let n = k.all[0].due; k.ahead = 100; try await p.e.refreshLater(); check("what became of it is known by its name", k.all[0].due == n && !p.s.moving(seen.id))
    }
    func went(_ r: Rig, line: String, _ id: String = "s1") { r.g.arrive(Data("X-Letterbox-Line: \(line)\r\nFrom: Me <me@example.com>\r\nTo: mark@example.com\r\nSubject: Re: Fault rating\r\n\r\nAnother version\r\n".utf8), id, thread: "t", labels: ["SENT"]) }
    do {   // scheduled, and then another version goes from a Mac
        let said = Notes(), (r, d) = try await start(home: true, said), h = r.g.home!, at = Date().addingTimeInterval(9999), j = try await r.e.schedule(d, at: at); went(r, line: MessageBuilder.mark(d.message)); try await h.due(); try await r.e.refreshLater()
        check("it's held, and says why", r.g.sent.isEmpty && r.s.later(id: j.id)?.state == .held && r.s.later(id: j.id)?.why == "another"); equal("a new time asks first", await fails { try await r.e.move(j, to: at.addingTimeInterval(60)) }, "earlier"); check("and then nothing is pending", !r.s.moving(j.id) && h.all[0].state == .held)
        h.drop = 1; h.offAfter = false; _ = await fails { try await r.e.move(j, to: at.addingTimeInterval(60), again: true) }; check("his yes is kept until the server has it", r.s.moves(me).first?.again == true); let e = engine(r.g, Store.reopened(r), said); try await e.refreshLater(); check("also after a restart", h.all[0].state == .scheduled && h.all[0].due == j.due + 60); try await h.due(); equal("and then it goes", r.g.sent.count, 1)
        let (p, x) = try await start(home: true, said), k = p.g.home!, y = try await p.e.schedule(x, at: at); k.drop = 1; _ = await fails { try await p.e.move(y, to: at.addingTimeInterval(60)) }; went(p, line: MessageBuilder.mark(x.message)); try await p.e.refreshLater(); check("a time that was still on its way is settled too", !p.s.moving(y.id) && k.all[0].due == y.due && said.all.contains { $0.contains("unchanged") && $0.contains(Outgoing.went) }, "\(said.all)")
        try p.s.w.script("ALTER TABLE later_moves DROP COLUMN again"); let old = Store.reopened(p); try old.beginMove(me, LaterMove(id: y.id, due: 1, was: 2, after: [], again: true)); check("a store from before this is brought up to date", old.moves(me).first?.again == true)
    }
    do {   // The server's recorded answer to a request whose first answer was lost
        let said = Notes(), (r, d) = try await start(home: true, said), h = r.g.home!, at = Date().addingTimeInterval(9999), j = try await r.e.schedule(d, at: at); h.drop = 1; _ = await fails { try await r.e.move(j, to: at.addingTimeInterval(60)) }; check("not known yet", r.s.moving(j.id)); h.says = (409, #"{"error":"refused","detail":"400 TEST"}"#); try? await r.e.refreshLater(); h.says = nil; check("a no from Gmail ends it", !r.s.moving(j.id) && said.all.contains { $0.contains("400 TEST") }, "\(said.all)"); try await r.e.move(j, to: at.addingTimeInterval(120)); equal("so the next time Alex picks counts", h.all[0].due, j.due + 120)
        h.drop = 1; _ = await fails { try await r.e.move(r.s.later(id: j.id)!, to: at.addingTimeInterval(180)) }; h.ahead = 99_999; try await r.e.refreshLater(); check("a time that passed before it arrived ends it too", !r.s.moving(j.id) && h.all[0].due == j.due + 120 && said.all.contains { $0.contains("has passed") }, "\(said.all)")
    }
    for known in [false, true] {   // an older build's save got no answer, and this build can't compare it
        let (r, _) = try await start(); var l = letter("One"); try r.s.keep(l, Carried(), saved: false); if known { _ = try await r.e.save(letter: l.id); try edit(r, l.id, "Two") }; r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }
        let at = r.g.draftIDs().first { r.g.raw($0.value).map { Mime($0).header("X-Letterbox-Edit") == l.id } == true }!, raw = r.g.raw(at.value)!, line = Mime(raw).header("X-Letterbox-Line")!; let left = r.g.agent(raw.replacing("X-Letterbox-Line: \(line)\r\n", ""), over: at.key)
        l = try r.s.letter(l.id)!.0; l.tried = "older"; l.line = nil; try r.s.put(l, nil, false); let d = try await r.e.save(letter: l.id); check("both stay, known \(known)", r.g.draftIDs()[at.key] == left.message && d.id != at.key); check("Alex is told there are two", Outgoing(d.raw, allowed: [me]).notes.contains(Outgoing.parted)); equal("and each is a version of the other", Mime(d.raw).header("X-Letterbox-Line"), MessageBuilder.mark(left.message))
        let b = try await second(r); try await b.e.send(try b.s.draft(me, message: left.message)!); equal("so if one goes, the other asks first, known \(known)", await fails { try await r.e.send(d) }, "earlier")
    }
    do {   // Gmail turns out to have a save with no answer, and there are newer words here
        for first in [true, false] {
            let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); if !first { _ = try await r.e.save(letter: l.id); try edit(r, l.id, "One, and more") }; r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }; try edit(r, l.id, "Two"); try await r.e.refreshDrafts()
            let id = r.g.draftIDs().values.first { r.g.raw($0).map { Mime($0).header("X-Letterbox-Edit") == l.id } == true }!, d = try r.s.draft(me, message: id)!; equal("what Gmail has can't go without them, first \(first)", await fails { try await r.e.send(d) }, "newer"); check("nothing went", r.g.sent.isEmpty)
            let n = r.g.draftIDs().count, did = try r.s.perform([trash(id)]); try await rounds(r); check("deleting it deletes them as well, first \(first)", r.g.draftIDs().count == n - 1 && r.s.unsavedLetters().isEmpty, "\(words(r))"); _ = try r.s.perform(did.map(\.inverse)); try await rounds(r); check("and Undo brings them back, first \(first)", words(r).contains("Two"), "\(words(r))")
        }
    }
    do {   // what the build of 2026-12-18 marked as saved is compared with Gmail
        let (r, _) = try await start(); for id in ["A", "B"] { try r.s.keep(letter("One " + id, id: id), Carried(), saved: false); let d = try await r.e.save(letter: id); var l = try r.s.letter(id)!.0; l.line = nil; if id == "B" { l.text = "Two B"; l.html = l.text; r.g.agent(agentDraft(body: "The agent's words"), over: d.id) }; try r.s.put(l, nil, true) }
        try r.s.w.run("DELETE FROM drafts"); let puts = r.g.count("PUT drafts/") + r.g.count("POST drafts"), n = try restarted(r); try await rounds(n); check("what Gmail has isn't saved again", try n.s.letter("A") == nil && r.g.count("PUT drafts/") + r.g.count("POST drafts") == puts && words(r).contains("One A"), "\(words(r))")
        check("if that can't be told, it waits in the Outbox", n.s.refusedLetters().map(\.id) == ["B"] && !words(r).contains("Two B"), "\(words(r))"); check("and survives a restart", try restarted(n).s.refusedLetters().map(\.id) == ["B"]); try n.s.typed(try n.s.letter("B")!.0); _ = try await n.e.save(letter: "B"); check("Alex can still keep it", words(r).contains("Two B") && words(r).contains("The agent's words") && n.s.refusedLetters().isEmpty, "\(words(r))")
    }
    do {   // its conversation is gone, and the answer to the second try is lost
        let (r, _) = try await start(), l = letter("Still here"), n = Counter(); r.g.lostThreads = ["t"]; try r.s.keep(l, Carried(), saved: false); r.g.arriving = { p in if p == "POST drafts", n.next() == 2 { r.g.loseReplies = 1 } }; _ = await fails { _ = try await r.e.save(letter: l.id) }; r.g.arriving = nil; check("Gmail has it", words(r).contains("Still here")); check("and it's known to be by itself", try r.s.letter(l.id)?.0.thread == nil)
        let b = try await second(r), id = r.g.draftIDs().values.first { r.g.raw($0).map { Mime($0).header("X-Letterbox-Edit") == l.id } == true }!; try await b.e.send(try b.s.draft(me, message: id)!); let d = try await r.e.save(letter: l.id); check("so Alex hears that it went from the other Mac", Outgoing(d.raw, allowed: [me]).notes.contains(Outgoing.went))
    }
    do {   // the sign-in is renewed after the last look, and that takes a while
        let (r, d) = try await start(), b = try await second(r), once = Flag(), s = r.s, tokens = HeldTokens { if !s.outbox(now: Date().addingTimeInterval(999)).isEmpty, once.first() { try? await b.e.send(d); try? await Task.sleep(for: .milliseconds(450)) } }
        let e = SyncEngine(account: me, client: GmailClient(transport: r.g, tokens: tokens, limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity), retryDelay: 0.001, fresh: 0.4), store: s, later: nil, changed: {}, report: { _ in }, notice: { _ in }); equal("it looks again", await fails { try await e.send(d) }, "went"); check("so it goes once", r.g.sent.count == 1 && !once.first() && s.outbox(now: Date().addingTimeInterval(999)).isEmpty)
    }
    do {   // deleted, and only then does a slow save turn up at Gmail
        for restart in [false, true] {
            var (r, _) = try await start(); let l = letter("Two"), n = r.g.draftIDs().count; try r.s.keep(l, Carried(), saved: false); r.g.loseReplies = 1; let before = Set(r.g.draftIDs().keys); _ = await fails { _ = try await r.e.save(letter: l.id) }; let raw = r.g.holdBack(r.g.draftIDs().keys.first { !before.contains($0) }!); try r.s.bin(letter: l.id); try await rounds(r); if restart { r = try restarted(r) }; r.g.agent(raw, thread: "t"); equal("it's there, restart \(restart)", r.g.draftIDs().count, n + 1); try await rounds(r); equal("and goes to Trash, restart \(restart)", r.g.draftIDs().count, n)
        }
        // Deleted just as the app finds what an earlier save left, and then Gmail refuses the next one.
        let (r, _) = try await start(), l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); try await r.e.syncOnce(); try edit(r, l.id, "Two"); r.g.loseReplies = 1; _ = await fails { _ = try await r.e.save(letter: l.id) }; try edit(r, l.id, "Three"); let once = Flag()
        r.g.hold = { p in if p == "drafts/\(a.id)", once.first() { _ = try? r.s.perform([trash(a.message)]); r.g.failPaths["drafts/\(a.id)"] = 400 } }; _ = await fails { _ = try await r.e.save(letter: l.id) }; r.g.hold = nil; r.g.failPaths = [:]; check("it was deleted meanwhile", !once.first()); try await rounds(r); check("that version goes to Trash too", r.g.draftIDs()[a.id] == nil, "\(words(r))")
    }
    do {   // deleted here with newer words, after the draft went to Trash elsewhere
        let (r, d) = try await start(); var l = letter("Only here"); l.kind = .edit; l.replaces = d.message; try r.s.keep(l, Carried(), saved: false); r.g.modify([d.message], add: ["TRASH"], remove: []); try r.s.applyRemote(me, [(d.message, [Label.trash], [])]); let did = try r.s.bin(letter: l.id); equal("there's something to undo", did.count, 1); check("once", try r.s.bin(letter: l.id).isEmpty); try await rounds(r); check("it stays away", words(r).isEmpty, "\(words(r))"); _ = try r.s.perform(did.map(\.inverse)); try await rounds(r); check("until Undo brings the words back", words(r).contains("Only here"), "\(words(r))")
        // What the Outbox showed is from before Gmail took it.
        let (p, _) = try await start(), n = p.g.draftIDs().count; try p.s.keep(letter("Late"), Carried(), saved: false); let id = p.s.unsavedLetters()[0], v = try await p.e.save(letter: id); try edit(p, id, "Later"); equal("the version that's there now is deleted", try p.s.bin(letter: id).first?.ids, [v.message]); try await rounds(p); equal("so nothing stays behind", p.g.draftIDs().count, n)
    }
}
/// A sign-in that does something before it answers.
struct HeldTokens: TokenSource { var first: @Sendable () async -> Void; func accessToken(forceRefresh: Bool) async throws -> String { await first(); return "test" } }
final class Holder<T>: @unchecked Sendable { var v: T; init(_ v: T) { self.v = v } }
