import Foundation
@testable import MailCore

let me = "me@example.com", plainOne = Data("Subject: s\r\n\r\nx".utf8)
/// A draft in the style the agents' Gmail skill produces.
func agentDraft(to: String = "Mark <mark@example.com>", extra: String = "", subject: String = "Re: Fault rating", body: String = "Hi Mark,\n\nYes, the rating is fine.\n\n- One\n- Two\n\nThanks,\nAlex") -> Data {
    let html = "<div><p style=\"margin:0 0 1em\">Hi Mark,</p>\n<p style=\"margin:0 0 1em\">" + body.replacingOccurrences(of: "\n", with: "<br>") + "</p></div>"
    return Data("From: Me <me@example.com>\r\nTo: \(to)\r\nSubject: \(subject)\r\n\(extra)MIME-Version: 1.0\r\n".utf8) + Data(MessageBuilder.join("alternative", [MessageBuilder.text("plain", body), MessageBuilder.text("html", html)])) }
func bodyOf(_ d: Data) -> Data { let r = d.range(of: Data("\r\n\r\n".utf8))!; return d[r.upperBound...] }
func version(_ r: Rig) throws -> StoredDraft { let t = try r.s.threads(.drafts)[0]; return try r.s.draft(me, message: t.draft!.id)! }
func restarted(_ r: Rig) throws -> Rig { let s = try Store(path: r.path); return Rig(g: r.g, s: s, e: SyncEngine(account: me, client: GmailClient(transport: r.g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity), retryDelay: 0.001), store: s, changed: {}, report: { _ in }), path: r.path) }
func fails(_ f: () async throws -> Void) async -> SendError? { do { try await f(); return nil } catch { return error as? SendError } }

func draftTests() async throws {
    // A draft that's saved again, on any device, is in the list the whole time
    final class Looks: @unchecked Sendable { let l = NSLock(); var all: [[String]] = []; func add(_ x: [String]) { l.withLock { all.append(x) } } }
    let looks = Looks(), sr = try rig([mail("w1")]); let ss = sr.s, sg = sr.g, look: @Sendable () -> Void = { looks.add(((try? ss.threads(.drafts)) ?? []).flatMap { t in t.messages.filter(\.isDraft).map(\.id) } + ["\(ss.draftCount(me))"]) }
    let first = sg.agent(agentDraft(), thread: "w1"), se = SyncEngine(account: me, client: GmailClient(transport: sg, tokens: FakeTokens(), retryDelay: 0.001), store: ss, changed: look, report: { _ in }); try await se.syncOnce(); look()
    let second = sg.agent(agentDraft(body: "Second"), thread: "w1", over: first.draft); looks.all = []; sg.beforeReply = { _ in look() }; try await se.syncOnce(); look(); sg.beforeReply = nil
    check("a saved draft is never missing or there twice", looks.all.allSatisfy { $0 == [first.message, "1"] || $0 == [second.message, "1"] } && looks.all.last == [second.message, "1"], "\(looks.all)"); check("nor twice in its conversation", try ss.thread(ThreadKey(account: me, id: "w1"))?.drafts == 1)
    sg.agent(agentDraft(body: "Third"), thread: "w1", over: first.draft); sg.add(mail("w2")); sg.failPaths["drafts"] = 500; _ = try? await se.syncOnce(); check("trouble with the drafts doesn't hold up new mail", try ss.threads(.inbox).contains { $0.key.id == "w2" }); sg.failPaths = [:]; try await se.syncOnce(); equal("and the draft comes back", ss.draftCount(me), 1)

    // Reading and building raw messages
    let file = Data("Content-Type: application/pdf; name=\"a b.pdf\"\r\nContent-Disposition: attachment; filename=\"a b.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\nJVBERi0=".utf8)
    var l = Letter(account: me, kind: .reply, from: Address(name: "Aléx \"B\" Example", email: me)); l.to = "Mark <mark@example.com>, \"Lee, Pat\" <pat@example.com>, half"; l.bcc = "x@example.com"
    l.subject = "Re: Café – a long subject that has to be split over more than one encoded piece ✓\r\nBcc: evil@example.com"; l.text = "Hi\n\nThere"; l.html = "<div>Hi</div>"; l.headers = [["In-Reply-To", "<a@b>"], ["References", "<a@b> <c@d>"]]
    var c = Carried(); c.files = [file]
    let m = Mime(l.raw(c)), o = Outgoing(l.raw(c), allowed: [me])
    equal("addresses survive", o.to, [Address(name: "Mark", email: "mark@example.com"), Address(name: "Lee, Pat", email: "pat@example.com")]); equal("name survives", o.from.first?.name, "Aléx \"B\" Example")
    check("a subject can't add a recipient", o.bcc.map(\.email) == ["x@example.com"] && m.all("Bcc").count == 1 && o.problems.isEmpty, "\(o.problems)"); check("subject survives", o.subject.hasPrefix("Re: Café – a long subject that has to be split over more than one encoded piece ✓"), o.subject)
    equal("half an address is reported", l.unclear, ["half"]); equal("file survives", o.files, ["a b.pdf"]); check("file is unchanged", m.files.first.map { Data($0.raw) } == file)
    check("no header line is too long", l.raw(c).split(separator: 10).allSatisfy { $0.count < 400 }); equal("text survives", m.plain?.text.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .newlines), "Hi\n\nThere")
    equal("quoted-printable", Mime(Data("Content-Transfer-Encoding: quoted-printable\r\n\r\ncaf=C3=A9 one=\r\n line=3D".utf8)).text, "café one line=")
    equal("bare line ends", Mime(Data("Subject: x\nTo: a@b.ca\n\nbody".utf8)).header("To"), "a@b.ca")
    // Checks on what goes out
    func probs(_ h: String) -> Outgoing { Outgoing(Data((h + "\r\n\r\nx").utf8), allowed: [me]) }
    check("two To lines", !probs("From: me@example.com\r\nTo: a@example.com\r\nTo: b@example.com").problems.isEmpty); check("two From lines", !probs("From: me@example.com\r\nFrom: x@example.com\r\nTo: a@example.com").problems.isEmpty)
    check("an address in a comment", !probs("From: me@example.com\r\nTo: a@example.com (b@example.com)").problems.isEmpty); check("a group", !probs("From: me@example.com\r\nTo: Team: a@example.com;").problems.isEmpty)
    check("two in one entry", !probs("From: me@example.com\r\nTo: A <a@example.com> <b@example.com>").problems.isEmpty); check("a hidden character", !probs("From: me@example.com\r\nTo: a@example.com\r\nX: a\0b").problems.isEmpty)
    check("someone else's From", !probs("From: boss@example.com\r\nTo: a@example.com").problems.isEmpty); check("nobody", !probs("From: me@example.com\r\nSubject: x").problems.isEmpty); check("a plain one passes", probs("From: Me <me@example.com>\r\nTo: \"Lee, Pat @ work\" <a@example.com>, b@example.com\r\nSubject: x").problems.isEmpty, "\(probs("From: Me <me@example.com>\r\nTo: \"Lee, Pat @ work\" <a@example.com>, b@example.com\r\nSubject: x").problems)")
    check("a missing attachment is mentioned", Outgoing(agentDraft(body: "The PO is attached."), allowed: [me]).notes.contains { $0.contains("attachment") }); 
    let asks = { (d: Data) in Outgoing(d, allowed: [me]).notes.contains { $0.contains("attachment") } }, heads = "From: me@example.com\r\nTo: a@example.com\r\nSubject: s\r\nContent-Type: text/"
    check("but not for quoted words", !asks(Data((heads + "html\r\n\r\n<div>Hi</div><div class=\"gmail_quote\">On Mon, Mark wrote: it is attached</div>").utf8)) && !asks(Data((heads + "plain\r\n\r\nHi\nOn Mon, Mark wrote:\n> it is attached").utf8)))
    check("in either kind of text", asks(Data((heads + "html\r\n\r\n<div>It is attached</div><div class=\"gmail_quote\">On Mon, Mark wrote: hi</div>").utf8)) && asks(Data((heads + "plain\r\n\r\nIt is attached\nOn Mon, Mark wrote:\n> hi").utf8)))
    equal("someone new is named", Outgoing(agentDraft(to: "mark@example.com, new@example.com"), allowed: [me], known: ["mark@example.com"]).notes, ["New to this conversation: new@example.com"])
    // Recipients Alex can change
    let tricky = "=?UTF-8?B?" + Data("boss@example.com, Pat".utf8).base64EncodedString() + "?= <a@example.com>"
    l.to = Address.field(tricky + ", Zoë <z@example.com>"); equal("a name with an address in it stays a name", MessageParser.addresses(l.to), [Address(name: "boss@example.com, Pat", email: "a@example.com"), Address(name: "Zoë", email: "z@example.com")]); equal("and is sent to nobody else", Outgoing(l.raw(Carried()), allowed: [me]).to.map(\.email), ["a@example.com", "z@example.com"]); check("one that isn't clear is left as it was", Address.field("A <a@example.com> <b@example.com>") == "A <a@example.com> <b@example.com>")
    for (t, want) in [("Pat <pat@example.com> Sam <sam@example.com>", 1), ("pat@example.com sam@example.com", 1), ("pat@example.com <sam@example.com>", 1), ("pat@example.com <pat@example.com>", 0), ("'pat@example.com' <pat@example.com>", 0), ("\"Pat, at pat@work.example\" <pat@example.com>; sam@example.com, ", 0), ("Pat <pat@example.com>, Bob", 1), ("Team: a@example.com, b@example.com;", 0)] { var x = l; x.to = t; x.bcc = ""; equal("unclear in \(t)", x.unclear.count, want) }
    // What a page really shows
    let pdf = Data("Content-Type: application/pdf; name=\"x.pdf\"\r\nContent-ID: <p1>\r\n\r\nx".utf8), pic = { (id: String) in Data("Content-Type: image/png; name=\"\(id).png\"\r\nContent-ID: <\(id)>\r\n\r\nx".utf8) }
    func page(_ h: String, _ parts: [Data]) -> Mime { Mime(Data("From: a@example.com\r\n".utf8) + Data(MessageBuilder.join("related", [MessageBuilder.text("html", h)] + parts.map { [UInt8]($0) }))) }
    do {
        let m = page("<p>Hi</p><!-- cid:p1 <img src=\"cid:p1\"> <img src=\"cid:i1\"> --><img src='cid:p1'><img alt=\"a > b\" SRC=cid:i2><p>src=\"cid:i3\"</p>", [pdf, pic("i1"), pic("i2"), pic("i3")]), reply = Carried(m, files: false), forward = Carried(m, files: true)
        equal("only a picture that shows comes with a reply", reply.inline.count, 1); check("and no file", reply.files.isEmpty && Mime(reply.inline[0]).contentID == "i2"); equal("a forward lists the rest", forward.names, ["x.pdf", "i1.png", "i3.png"])
        check("what goes out is listed the same way", Outgoing(Data(m.raw), allowed: []).files == ["x.pdf", "i1.png", "i3.png"]); var c = Carried(); c.inline = [pdf, pic("i2")]; check("nothing goes on a comment's word", c.used(in: "<!-- cid:p1 cid:i2 --><img src=\"cid:p1\">").isEmpty && c.used(in: "<img width=\"5\" src=\"cid:i2\">").count == 1)
        check("IDs are compared whole", PageImages.ids("<img src=\"cid:image10\"><img src='cid:a%40b&amp;c'>").isSuperset(of: ["image10", "a@b&c"]) && !PageImages.ids("<img src=\"cid:image10\">").contains("image1")); check("a picture behind the text shows too", PageImages.ids("<td background=\"cid:b\" style=\"background:url(cid:u)\">", backgrounds: true) == ["b", "u"])
        let big = String(repeating: "<a title=\"x\" ", count: 60_000) + "cid:", at = Date(); _ = PageImages.ids(big, backgrounds: true); check("a broken page doesn't hold things up", Date().timeIntervalSince(at) < 2, "\(Date().timeIntervalSince(at)) s")
    }
    // A quote that the Gmail connector left pointing at Gmail's own page
    do {
        func link(_ place: String, _ th: String = "abc1") -> String { "<img src=\"https://mail.google.com/mail/?ui=2&amp;ik=1&amp;attid=\(place)&amp;th=\(th)&amp;view=fimg\" width=\"90\">" }
        func part(_ n: String, _ id: String?, size: Int = 1) -> Attachment { Attachment(partId: n, attachmentId: "x", name: "a.png", mime: "image/png", size: size, contentId: id, inline: true) }
        let theirs = [part("1", "i1"), part("2.1", "a%b&c"), part("3", "i3", size: 9), part("4", "twice"), part("5", nil)]
        func mend(_ h: String, _ p: [Data]) -> String? { PageImages.mended(page(h, p)) { $0 == "abc1" ? theirs : [] } }
        let all = [pic("i1"), pic("a%b&c"), pic("i3"), pic("twice"), pic("twice"), pic("added"), pdf], both = mend("<p>Hi</p>" + link("0.2.1") + link("0.1"), all) ?? ""
        equal("each link becomes the picture it names, whatever the order", both, "<p>Hi</p><img src=\"cid:a%25b&amp;c\" width=\"90\"><img src=\"cid:i1\" width=\"90\">")
        let c = Carried(page("<p>Hi</p>" + link("0.2.1") + link("0.1"), all), files: true, html: both); equal("those pictures aren't files any more", c.inline.compactMap { Mime($0).contentID }, ["i1", "a%b&c"]); equal("the rest still are", c.names, ["i3.png", "twice.png", "twice.png", "added.png", "x.pdf"])
        for (why, h) in [("a picture of another size", link("0.3")), ("an ID two pictures have", link("0.4")), ("a part without an ID", link("0.5")), ("a part that isn't there", link("0.6")), ("a message that isn't stored", link("0.1", "abc2")), ("a comment", "<!-- " + link("0.1") + " -->"), ("a link that isn't a picture", "<a href=\"https://mail.google.com/mail/?attid=0.1&th=abc1\">x</a>"), ("another site", link("0.1").replacingOccurrences(of: "https://mail", with: "https://x.example/mail.google.com/mail/?attid=https://mail"))] { check("left alone: " + why, mend(h, all) == nil) }
        check("nor a picture Alex has taken out", mend(link("0.1") + link("0.2.1"), [pic("a%b&c")]) == link("0.1") + "<img src=\"cid:a%25b&amp;c\" width=\"90\">"); check("an ordinary draft isn't touched", mend("<img src=\"cid:i1\">", all) == nil)
    }
    // Two blocks of text aren't two versions of one
    do {
        let a = MessageBuilder.text("plain", "First block"), b = MessageBuilder.text("html", "<p>Second block</p>"), mixed = Mime(Data("From: me@example.com\r\nTo: a@example.com\r\n".utf8) + Data(MessageBuilder.join("mixed", [a, b])))
        check("both are counted", mixed.more.count == 1 && mixed.main.plain == nil && mixed.main.html?.text.contains("Second") == true && Outgoing(Data(mixed.raw), allowed: [me]).more == 1); equal("and the other one goes along", Carried(mixed, files: true).names, ["text.txt"])
        let usual = Mime(Data("A: b\r\n".utf8) + Data(MessageBuilder.join("mixed", [MessageBuilder.join("alternative", [a, b]), [UInt8](file), MessageBuilder.text("plain", " \r\n")]))); check("the usual kind has one", usual.more.isEmpty && usual.main.plain != nil && usual.main.html != nil && Carried(usual, files: true).names == ["a b.pdf"])
        check("a plain one too", Mime(plainOne).more.isEmpty && Mime(plainOne).main.plain?.text == "x")
    }
    // Plain text gains an HTML version with the same lines
    let plain = Data("Received: x\r\n by y\r\nFrom: me@example.com\r\nTo: a@example.com\r\nSubject: s\r\nDate: now\r\nMessage-ID: <q>\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n".utf8) + Data(Data("Hi,\n\n\n  - <Indented> & long\nEnd\n".utf8).base64EncodedString().utf8)
    let out = Mime(MessageBuilder.outgoing(plain, once: "ID1"))
    equal("same lines in HTML", out.html?.text, "<div>Hi,</div>\r\n<div><br></div>\r\n<div><br></div>\r\n<div>&nbsp;&nbsp;- &lt;Indented&gt; &amp; long</div>\r\n<div>End</div>"); check("plain text kept", out.plain?.text.contains("  - <Indented> & long") == true)
    check("only our headers changed", out.all("Received").isEmpty && out.all("Date").isEmpty && out.all("Message-ID").isEmpty && out.header("X-Letterbox-Send") == "ID1" && out.all("Content-Type").count == 1 && out.header("Subject") == "s")
    let withFile = Mime(MessageBuilder.outgoing(Data("From: me@example.com\r\nTo: a@example.com\r\n".utf8) + Data(MessageBuilder.join("mixed", [MessageBuilder.text("plain", "Hi"), [UInt8](file)])), once: "ID2"))
    check("plain text with a file", withFile.html?.text == "<div>Hi</div>" && withFile.files.map { Data($0.raw) } == [file] && withFile.type == "multipart/mixed")

    // An agent's draft, reviewed and sent
    func start(_ raws: [Data] = [agentDraft()]) async throws -> Rig { let r = try rig([mail("1", thread: "t", from: "Mark <mark@example.com>", subject: "Fault rating")]); for x in raws { r.g.agent(x, thread: "t") }; try await load(r); try await r.e.syncOnce(); return r }
    do {
        let r = try await start([agentDraft(), agentDraft(to: "pat@example.com", subject: "Second")])
        let rows = try r.s.threads(.drafts); equal("two drafts in one thread are two rows", rows.count, 2); check("each shows only itself", rows.allSatisfy { $0.messages.filter(\.isDraft).count == 1 && $0.messages.count == 2 })
        let d = try r.s.draft(me, message: rows.first { $0.subject != "Second" }!.draft!.id)!
        try await r.e.send(d, after: [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])])
        equal("one message went", r.g.sent.count, 1); check("body is byte for byte the same", bodyOf(r.g.sent[0]) == bodyOf(d.raw)); check("Gmail's own line is left out", Mime(r.g.sent[0]).all("Received").isEmpty)
        check("that draft is gone and the other stays", try r.s.threads(.drafts).map(\.subject) == ["Second"] && r.g.draftIDs().count == 1); check("archived with it", !r.g.labelsOf("1").contains("INBOX") && r.s.outbox().isEmpty)
        check("the same version can't go twice", await fails { try await r.e.send(d) } != nil && r.g.sent.count == 1)
    }
    // Plain-text draft on screen and sent
    do { let r = try await start([plain]); try await r.e.send(try version(r)); check("a plain draft goes with HTML", Mime(r.g.sent[0]).html != nil) }
    // An agent replaces the draft at the worst moments
    do {
        let r = try await start(), d = try version(r); r.g.agent(agentDraft(body: "Agent's second version"), over: d.id)
        equal("changed before Send", await fails { try await r.e.send(d) }, .changed); equal("nothing went", r.g.sent.count, 0); try await r.e.syncOnce(); check("the new version is shown", try version(r).message != d.message)
    }
    do {
        let r = try await start(), d = try version(r), once = Flag()
        r.g.arriving = { p in if p == "POST messages/send", once.first() { r.g.agent(agentDraft(body: "Agent's second version"), over: d.id) } }
        try await r.e.send(d); check("what Alex read is what went", bodyOf(r.g.sent[0]) == bodyOf(d.raw)); let left = r.g.draftIDs()
        check("the agent's version survives", left.count == 1 && Mime(r.g.raw(left.values.first!)!).plain?.text.contains("second version") == true); try await r.e.syncOnce(); equal("and shows in Drafts", try r.s.threads(.drafts).count, 1)
    }
    do {
        let r = try await start(), d = try version(r); _ = try r.s.perform([Change(account: me, ids: [d.message], add: [Label.trash], remove: [], draft: true)]); check("deleted at once on screen", try r.s.threads(.drafts).isEmpty)
        r.g.agent(agentDraft(body: "Agent's second version"), over: d.id); try await r.e.syncOnce(); try await r.e.syncOnce(); check("delete spares a newer version", try r.g.draftIDs().count == 1 && r.s.threads(.drafts).count == 1)
    }
    // Delete and undo
    do {
        let r = try await start(), d = try version(r), did = try r.s.perform([Change(account: me, ids: [d.message], add: [Label.trash], remove: [], draft: true)]); try await r.e.syncOnce()
        check("draft deleted at Gmail", r.g.draftIDs().isEmpty && !r.g.labelsOf("1").contains("TRASH")); _ = try r.s.perform(did.map(\.inverse)); try await r.e.syncOnce(); try await r.e.syncOnce()
        check("undo brings the same draft back", try r.g.draftIDs()[d.id] == d.message && r.s.threads(.drafts).count == 1)
    }
    // Answers that never come, and quitting at each step. Every restart reads only the disk.
    do {
        let r = try await start(), d = try version(r); r.g.arriving = { p in if p == "POST messages/send" { r.g.loseReplies = 1 } }
        equal("an unanswered send is unknown", await fails { try await r.e.send(d, after: [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])]) }, .unknown); r.g.arriving = nil; try await r.e.syncOnce()
        check("Sent settles it", r.s.outbox().isEmpty && r.g.sent.count == 1 && r.g.draftIDs().isEmpty && !r.g.labelsOf("1").contains("INBOX"))
    }
    for accepted in [false, true] {
        let r = try await start(), d = try version(r), gate = Gate(), never = Gate()
        if accepted { r.g.hold = { p in if p == "POST messages/send" { await gate.pass(); await never.pass() } } } else { r.g.arriving = { p in if p == "POST messages/send" { await gate.pass(); await never.pass() } } }
        await gate.open(); let doomed = Task { try await r.e.send(d) }; await gate.reached(); try await Task.sleep(for: .milliseconds(30))
        r.g.hold = nil; let n = try restarted(r)   // the first engine never gets any further
        equal("after quitting, the result is not known", n.s.outbox().map(\.message), [d.message]); r.g.arriving = nil; try await n.e.syncOnce()
        if accepted { check("the copy in Sent settles it", n.s.outbox().isEmpty && r.g.draftIDs().isEmpty) }
        else {
            equal("not finding it proves nothing", n.s.outbox().count, 1); equal("so it won't go again by itself", await fails { try await n.e.send(d) }, .already)
            try n.s.settle(n.s.outbox()[0].id, went: false); try await n.e.send(d)
        }
        equal("one message in all, \(accepted)", r.g.sent.count, 1); doomed.cancel()
    }
    do {   // accepted and recorded, then quit before the draft is removed and the thread archived
        let r = try await start(), d = try version(r); try r.s.beginSend(once: "q", d, raw: d.raw, Outgoing(d.raw, allowed: [me]), after: [Change(account: me, ids: ["1"], add: [], remove: [Label.inbox])]); try r.s.confirmSend("q")
        let n = try restarted(r); try await n.e.syncOnce(); check("clean-up finishes after a restart", r.g.draftIDs().isEmpty && !r.g.labelsOf("1").contains("INBOX") && r.g.sent.isEmpty)
    }
    for (code, want) in [(503, SendError.unknown), (400, .refused("Gmail refused it (400 TEST)"))] {
        let r = try await start(), d = try version(r); r.g.failPaths["messages/send"] = code; equal("answer \(code)", await fails { try await r.e.send(d) }, want); equal("asked once", r.g.count("POST messages/send"), 1)
        r.g.failPaths = [:]; if code == 400 { try await r.e.send(d); equal("a refused send can be tried again", r.g.sent.count, 1) }
    }
    do { let r = try await start(), d = try version(r); r.g.offline = true; equal("offline", await fails { try await r.e.send(d) }, .refused("There's no connection to Gmail")); check("nothing waits in the Outbox", r.s.outbox().isEmpty) }
    do { let r = try await start(), d = try version(r); async let a = fails { try await r.e.send(d) }; async let b = fails { try await r.e.send(d) }; let x = await [a, b]; check("two presses send one", r.g.sent.count == 1 && x.compactMap { $0 }.count == 1, "\(x)") }
    do { let r = try await start([agentDraft(extra: "Cc: a@example.com\r\nCc: b@example.com\r\n")]); if case .blocked = await fails({ try await r.e.send(try version(r)) }) {} else { check("a repeated Cc is blocked", false) }; equal("and stays", r.g.sent.count, 0) }

    // Writing
    func letter(_ text: String) -> Letter { var l = Letter(account: me, kind: .reply, from: Address(name: "Me", email: me)); l.to = "mark@example.com"; l.subject = "Re: Fault rating"; l.text = text; l.html = "<div>\(text)</div>"; l.thread = "t"; return l }
    func words(_ r: Rig) -> [String] { r.g.draftIDs().values.compactMap { r.g.raw($0).flatMap { Mime($0).plain?.text.trimmingCharacters(in: .whitespacesAndNewlines) } }.sorted() }
    do {
        let r = try await start([]); var l = letter("One"); try r.s.keep(l, Carried(), saved: false); let a = try await r.e.save(letter: l.id); l = try r.s.letter(l.id)!.0; l.text = "Two"; try r.s.keep(l, saved: false); let b = try await r.e.save(letter: l.id)
        check("saving again updates the same draft", a.id == b.id && a.message != b.message && words(r) == ["Two"], "\(words(r))"); try await r.e.syncOnce(); try await r.e.send(b); check("and it sends in the thread", r.g.sent.count == 1 && r.g.draftIDs().isEmpty && Mime(r.g.sent[0]).all("X-Letterbox-Edit").isEmpty)
        let shown = try r.s.thread(ThreadKey(account: me, id: "t")); check("the sent copy joins the conversation", shown?.messages.last?.labels.contains(Label.sent) == true)
    }
    do {   // Alex edits an agent's draft
        let r = try await start(), d = try version(r); var l = letter("Alex's edit"); l.kind = .edit; l.replaces = d.message; try r.s.keep(l, Carried(), saved: false); _ = try await r.e.save(letter: l.id); equal("his version replaces it", words(r), ["Alex's edit"])
        let p = try await start(), e = try version(p); l.id = "L2"; l.replaces = e.message; l.draft = nil; l.version = nil; try p.s.keep(l, Carried(), saved: false); p.g.agent(agentDraft(body: "Agent again"), over: e.id); _ = try await p.e.save(letter: l.id); equal("unless the agent changed it too", words(p).count, 2)
        l = try p.s.letter(l.id)!.0; p.g.agent(agentDraft(body: "Agent on Alex's"), over: l.draft!); l.text = "Alex more"; try p.s.keep(l, saved: false); _ = try await p.e.save(letter: l.id); check("a change to Alex's own draft is kept beside it", words(p).contains("Agent on Alex's") && words(p).contains("Alex more"), "\(words(p))")
    }
    do {   // lost answers while saving
        let r = try await start([]); var l = letter("One"); try r.s.keep(l, Carried(), saved: false); r.g.loseReplies = 1; do { _ = try await r.e.save(letter: l.id); check("lost save is reported", false) } catch {}
        let n = try restarted(r); equal("words survive quitting", n.s.unsavedLetters(), [l.id]); try await n.e.syncOnce(); equal("no second copy", words(r), ["One"]); check("and it counts as saved", n.s.unsavedLetters().isEmpty)
        l = try n.s.letter(l.id)!.0; l.text = "Two"; try n.s.keep(l, saved: false); r.g.loseReplies = 1; do { _ = try await n.e.save(letter: l.id) } catch {}; l = try n.s.letter(l.id)!.0; l.text = "Three"; try n.s.keep(l, saved: false); _ = try await n.e.save(letter: l.id); equal("a lost update isn't taken for someone else's", words(r), ["Three"])
    }
    do {   // an agent changes a draft whose save got no answer, and keeps the app's header
        let r = try await start([]); var l = letter("One"); try r.s.keep(l, Carried(), saved: false); _ = try await r.e.save(letter: l.id); l = try r.s.letter(l.id)!.0; l.text = "Two"; try r.s.keep(l, saved: false); r.g.loseReplies = 1; do { _ = try await r.e.save(letter: l.id) } catch {}
        let (id, m) = r.g.draftIDs().first!, theirs = agentDraft(extra: "X-Letterbox-Edit: \(l.id)\r\n", body: "The agent's words"); check("the app's header is there", Mime(r.g.raw(m)!).header("X-Letterbox-Edit") == l.id); r.g.agent(theirs, over: id); _ = try await r.e.save(letter: l.id); equal("both are kept", words(r), ["The agent's words", "Two"])
        let p = try await start([]); l = letter("One"); l.id = "L3"; try p.s.keep(l, Carried(), saved: false); p.g.loseReplies = 1; do { _ = try await p.e.save(letter: l.id) } catch {}; p.g.agent(agentDraft(extra: "X-Letterbox-Edit: L3\r\n", body: "The agent's words"), over: p.g.draftIDs().first!.key); _ = try await p.e.save(letter: l.id); equal("a new one too", words(p), ["One", "The agent's words"])
    }
    do {   // Gmail made the draft, and then the Mac couldn't write that down
        let r = try await start([]), l = letter("One"); try r.s.keep(l, Carried(), saved: false); try r.s.w.run("CREATE TRIGGER full BEFORE UPDATE ON letters WHEN json_extract(new.body,'$.draft') IS NOT NULL BEGIN SELECT RAISE(ABORT,'disk is full'); END"); do { _ = try await r.e.save(letter: l.id); check("that is reported", false) } catch {}
        try r.s.w.run("DROP TRIGGER full"); let n = try restarted(r); try await n.e.syncOnce(); equal("one draft all the same", words(r), ["One"]); check("and it's saved", n.s.unsavedLetters().isEmpty)
    }
    do {   // the old version can't go to Trash at once
        let r = try await start(), d = try version(r); var l = letter("Alex's edit"); l.kind = .edit; l.replaces = d.message; try r.s.keep(l, Carried(), saved: false); r.g.failPaths["messages/\(d.message)/trash"] = 500; _ = try await r.e.save(letter: l.id); equal("both are at Gmail for now", words(r).count, 2); try await r.e.refreshDrafts(); equal("but Alex sees one", try r.s.threads(.drafts).count, 1)
        r.g.failPaths = [:]; let n = try restarted(r); try await n.e.syncOnce(); equal("and the old one goes later", words(r), ["Alex's edit"])
    }
    do {   // deleting several when an agent has replaced one
        let r = try await start([agentDraft(), agentDraft(subject: "Second"), agentDraft(subject: "Third")]), all = try r.s.threads(.drafts).map { $0.draft!.id }.sorted(), first = r.g.draftIDs().first { $0.value == all[0] }!.key; _ = try r.s.perform([Change(account: me, ids: all, add: [Label.trash], remove: [], draft: true)])
        r.g.agent(agentDraft(body: "Newer"), over: first); try await r.e.syncOnce(); try await r.e.syncOnce(); check("the others still go", r.g.draftIDs().count == 1 && r.s.pendingCount() == 0, "\(r.g.draftIDs())"); equal("the newer one shows", try r.s.threads(.drafts).count, 1)
    }
    do {   // Gmail took it, and the disk is full for a while
        let r = try await start(), d = try version(r); try r.s.w.run("CREATE TRIGGER full BEFORE UPDATE ON outbox BEGIN SELECT RAISE(ABORT,'disk is full'); END"); equal("it isn't known", await fails { try await r.e.send(d) }, .unknown); check("it shows in the Outbox all the same", r.s.outbox(now: Date().addingTimeInterval(400)).count == 1 && r.s.outbox().isEmpty)
        try r.s.w.run("DROP TRIGGER full"); try await r.e.syncOnce(); check("and is settled without a restart", r.s.outbox(now: Date().addingTimeInterval(400)).isEmpty && r.g.sent.count == 1 && r.g.draftIDs().isEmpty)
    }
    do { let r = try await start([]), l = letter("Offline words"); r.g.offline = true; try r.s.keep(l, Carried(), saved: false); do { _ = try await r.e.save(letter: l.id) } catch {}; equal("sign-out waits for unsaved words", r.s.unfinished(me), 1); r.g.offline = false; try await r.e.syncOnce(); equal("offline words reach Gmail", words(r), ["Offline words"]) }
}
extension Data { func replacing(_ a: String, _ b: String) -> Data { Data(String(decoding: self, as: UTF8.self).replacingOccurrences(of: a, with: b).utf8) } }
