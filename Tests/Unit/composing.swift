import Foundation
@testable import MailCore

func composingTests() async throws {
    // The entry the cursor is in
    func entry(_ s: String, _ c: Int? = nil) -> String { let e = Suggest.entry(s, at: c ?? s.utf16.count); return "\(e.range.location)+\(e.range.length) \(e.typed)" }
    equal("a first entry", entry("mar"), "0+3 mar"); equal("after a comma", entry("Sam <sam@example.com>, mar"), "23+3 mar"); equal("a comma in quotes doesn't count", entry("\"Lee, Pa"), "0+8 \"Lee, Pa")
    equal("after a quoted name", entry("\"Lee, Pat\" <pat@example.com>, jo"), "30+2 jo"); equal("in the middle", entry("ab, mar, cd", 6), "4+3 ma"); equal("nothing yet", entry("Sam <sam@example.com>, "), "23+0 "); equal("an accent counts as the field counts it", entry("é😀, mar"), "5+3 mar")

    // Who is offered, and in what order
    let now = Date(), other = "second@example.com"
    func sent(_ id: String, _ to: String, cc: String? = nil, days: Double, labels: [String] = ["SENT"]) -> GMessage { mail(id, from: "Me <me@example.com>", to: to, cc: cc, labels: labels, minutesAgo: days * 1440) }
    var r = try rig([sent("p1", "Mark Example <mark@example.com>", cc: "\"Lee, Pat\" <pat@utility.example.org>", days: 2), sent("p2", "mark@example.com", days: 1), sent("p3", "Mark Old <mark@old.example>", days: 400), sent("p4", "Mark Old <mark@old.example>", days: 410), sent("p5", "Zoë Marsh <zoe@example.com>", days: 1),
                     mail("p6", from: "Marketing <markets@spam.example>"), sent("p7", "Marvin Draft <marvin@example.com>", days: 1, labels: ["DRAFT"]), sent("p8", "half", days: 1)])
    try await load(r); let all = r.s.people(now: now); func find(_ q: String, _ without: Set<String> = []) -> [String] { Suggest.find(q, in: all, account: me, without: without).map(\.email) }
    equal("often and lately comes first; strangers and unsent mail don't come at all", find("mar"), ["mark@example.com", "zoe@example.com", "mark@old.example"]); equal("a name is found when the last email had only an address", all.first { $0.email == "mark@example.com" }?.name, "Mark Example")
    equal("by last name", find("lee"), ["pat@utility.example.org"]); equal("in either order", find("pat lee"), ["pat@utility.example.org"]); equal("by address", find("zoe@ex"), ["zoe@example.com"]); equal("without the accent", find("zoe m"), ["zoe@example.com"]); equal("by company", find("utility"), ["pat@utility.example.org"])
    equal("not from the middle of a word", find("ark"), []); equal("not someone already there", find("mark", ["mark@example.com"]), ["mark@old.example"]); equal("nothing for nothing", find("  "), []); equal("nothing inside a whole entry", find("Mark <ma"), [])
    let two = [Person(name: "Jo A", email: "a@x.example", weight: [other: 4]), Person(name: "Jo B", email: "b@x.example", weight: [me: 2])]
    equal("the account he's writing from counts for more", [me, other].map { Suggest.find("jo", in: two, account: $0)[0].email }, ["b@x.example", "a@x.example"])
    for a in [Address(name: "Lee, Pat", email: "p@x.example"), Address(name: "Zoë O'Neil-Roy", email: "z@x.example"), Address(name: "", email: "n@x.example"), Address(name: "A \"B\" <c@evil.example>", email: "q@x.example")] {
        var l = Letter(account: me, kind: .new, from: Address(name: "", email: me)); l.to = a.typed + ", "; let o = Outgoing(l.raw(Carried()), allowed: [me]); check("what is put in is who gets it: \(a.email)", o.to.map(\.email) == [a.email] && l.unclear.isEmpty && o.problems.isEmpty, "\(l.to) \(o.problems)") }

    // Files
    var l = Letter(account: me, kind: .new, from: Address(name: "Me", email: me)); l.to = "mark@example.com"; l.subject = "Files"; l.text = "See attached"
    let bytes = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }), names = ["Plan A.pdf", "Re\u{301}sume\u{301} – fault \"study\" for the north switchgear room.xlsx", "notes.txt", "mail.eml", "no extension"]
    var c = Carried(); c.files = names.map { Carried.part(bytes, name: $0) }; let pic = Carried.picture(Data([1, 2, 3]), type: "image/png", name: "picture-1.png"); c.inline = [pic.part]; l.html = "<div>See <img src=\"cid:\(pic.id)\" width=\"40\"></div>"
    var m = Mime(l.raw(c)), o = Outgoing(l.raw(c), allowed: [me]); equal("every file goes by its name", o.files, names.map(\.precomposedStringWithCanonicalMapping)); check("and arrives whole", m.files.filter { $0.contentID == nil }.allSatisfy { $0.decoded == bytes }); check("nothing to warn about", o.notes.isEmpty && o.problems.isEmpty, "\(o)")
    equal("each has its type", m.files.map(\.type), ["image/png", "application/pdf", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "text/plain", "application/octet-stream", "application/octet-stream"]); equal("a text file isn't mistaken for the message", m.plain?.text.trimmingCharacters(in: .newlines), "See attached")
    equal("a picture goes beside the text that shows it", m.type + " " + m.parts[0].type, "multipart/mixed multipart/related"); equal("and can be shown here", c.picture(pic.id)?.0, Data([1, 2, 3])); equal("its size is exact", (0..<200).map { Carried.size(Carried.part(bytes.prefix($0), name: "a.pdf")) }, Array(0..<200)); equal("for a large one too", Carried.size(c.files[0]), 100_000)
    let again = Carried(m, files: true); equal("a draft read back has the same files", [again.files.count, again.inline.count], [5, 1]); check("to the byte", again.files == c.files && again.inline == c.inline)
    l.html = "<div>See</div>"; m = Mime(l.raw(c)); check("a picture taken out of the text doesn't go along", !m.files.contains { $0.contentID != nil }); check("no line is too long", l.raw(c).split(separator: 10).allSatisfy { $0.count < 998 })
    // A picture another app put in the draft
    do {
        let theirs = { (id: String) in Data("Content-Type: image/png; name=\"\(id).png\"\r\nContent-ID: <\(id)>\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID".utf8) }; var t = Carried(), x = l; t.inline = ["image1", "image10", "a&b@x"].map(theirs); x.html = "<img src=\"cid:image10\"><img src=\"cid:a&amp;b@x\">"
        equal("one Alex took out doesn't go either", Mime(x.raw(t)).files.compactMap(\.contentID), ["image10", "a&b@x"]); equal("nor does it count", t.size(in: x.html), 6); x.html = ""; x.quoteHTML = "<img src=\"cid:image1\">"; equal("one in the quoted mail goes", Mime(x.raw(t)).files.compactMap(\.contentID), ["image1"])
    }
    check("a .bin file goes as a plain file", Mime(Carried.part(Data([1]), name: "a.bin")).type == "application/octet-stream")
    check("a name can't add a header", Mime(Carried.part(Data([1]), name: "a\r\nBcc: x@evil.example\r\n.pdf")).all("Bcc").isEmpty)
    // A signature that talks about attachments in every email
    l.html = "<div>Hello</div><div class=\"gmail_signature\">Any attachments are confidential</div>"; check("a signature doesn't ask for a file", Outgoing(l.raw(Carried()), allowed: [me]).notes.isEmpty); l.html = "<div>It's attached</div><div class=\"gmail_signature\">Me</div>"; check("the words above it do", !Outgoing(l.raw(Carried()), allowed: [me]).notes.isEmpty)

    // Links
    for (a, b) in [("example.com", "https://example.com"), ("http://x.example/a?b=c", "http://x.example/a?b=c"), (" https://a.example/x y ", nil), ("pat@example.com", "mailto:pat@example.com"), ("mailto:pat@example.com", "mailto:pat@example.com"), ("javascript:alert(1)", nil), ("file:///etc/passwd", nil), ("word", nil), ("", nil), ("data:text/html,x", nil), ("localhost:3000/a", "https://localhost:3000/a"), ("example.com:8080", "https://example.com:8080")] as [(String, String?)] { equal("link \(a)", linkAddress(a), b) }

    // Stored with the letter
    func words(_ r: Rig) -> [Mime] { r.g.draftIDs().values.compactMap { r.g.raw($0).map { Mime($0) } } }
    do {
        r = try rig([]); try await load(r); l = Letter(account: me, kind: .new, from: Address(name: "Me", email: me)); l.to = "mark@example.com"; l.subject = "Files"; l.text = "One"; l.html = "<div>One</div>"; try r.s.keep(l, Carried(), saved: false)
        var f = Carried(); f.files = [c.files[0]]; l.filesChanged = 1; try r.s.typed(l, f); l.text = "Two"; try r.s.typed(l); let n = try restarted(r); equal("files survive quitting", try n.s.letter(l.id)?.1, f); equal("with the words", try n.s.letter(l.id)?.0.text, "Two")
        try await n.e.syncOnce(); equal("and reach Gmail", words(r).first?.files.count, 1)
        // A file added while a save is on its way
        l = try n.s.letter(l.id)!.0; l.text = "Three"; try n.s.typed(l); let once = Flag(), s = n.s, now = l, was = f, extra = c.files[2]; r.g.arriving = { p in if p.hasPrefix("PUT drafts"), once.first() { var l = now, g = was; g.files.append(extra); l.filesChanged = 2; try? s.typed(l, g) } }
        _ = try await n.e.save(letter: l.id); check("a file added meanwhile still has to go", n.s.unsavedLetters() == [l.id]); _ = try await n.e.save(letter: l.id); equal("and goes with the next save", words(r).first?.files.count, 2); check("then it's saved", n.s.unsavedLetters().isEmpty)
        try n.s.forget(letter: l.id); equal("no files stay behind", try n.s.read { try $0.rows("SELECT count(*) FROM letter_files") { $0.int(0) } }, [0])
        // Words kept by the build before this one
        l.id = "OLD"; l.filesChanged = nil; let old = String(decoding: try JSONEncoder().encode(l), as: UTF8.self), oldFiles = String(decoding: try JSONEncoder().encode(f), as: UTF8.self); check("the test is honest", !old.contains("filesChanged"))
        try n.s.w.run("INSERT INTO letters(id,account,body,files,saved,created) VALUES('OLD',?,?,?,0,1)", [me, old, oldFiles]); equal("an older build's letter keeps its file", try n.s.letter("OLD")?.1, f); equal("and its words", try n.s.letter("OLD")?.0.text, "Three")
    }
    // Typing while the engine records a save
    do {
        r = try rig([]); l = Letter(account: me, kind: .new, from: Address(name: "Me", email: me)); l.text = "0"; try r.s.keep(l, Carried(), saved: false); let s = r.s, from = l, rounds = 400
        async let typing: Void = Task.detached { var x = from; for i in 1...rounds { x.text = "\(i)"; try? s.typed(x) } }.value
        async let saving: Void = Task.detached { for i in 1...rounds { if var x = try? s.words(from.id)?.0 { x.draft = "d"; x.version = "v\(i)"; try? s.wrote(x, arrived: true) } } }.value
        _ = await (typing, saving); let end = try s.words(l.id)!; equal("no word is lost", end.0.text, "\(rounds)"); equal("nor what Gmail holds", end.0.version, "v\(rounds)")
        var y = end.0; y.text = "last"; try s.typed(y); try s.wrote(end.0, arrived: true); check("words typed since aren't taken as saved", try s.words(l.id)!.0.text == "last" && !s.words(l.id)!.1)
        // Files that can't be read back
        var f = Carried(); f.files = [c.files[0]]; try await load(r); y = try s.words(l.id)!.0; y.text = "With a file"; try s.typed(y, f); try s.w.run("UPDATE letter_files SET files=x'00ff00' WHERE letter=?", [l.id]); var lost = false; do { _ = try s.letter(l.id) } catch is LostFiles { lost = true }; check("broken files aren't taken for none", lost)
        let made = r.g.draftIDs().count; try await r.e.syncOnce(); check("so the message doesn't go to Gmail without them, and mail still comes in", r.g.draftIDs().count == made && s.unsavedLetters() == [l.id])
        do { var z = y; z.id = "NEW"; try s.typed(z); check("words that were never stored can't pass for stored", false) } catch {}
        // An older build would miss the files
        try s.w.script("PRAGMA user_version=\(Store.version + 1)"); do { _ = try Store(path: r.path); check("an older build refuses newer mail", false) } catch {}; check("this one counts as newer than the last", Store.version > 2)
    }
    // A disk that fills up in the middle of a send
    do {
        r = try rig([]); try await load(r); l = Letter(account: me, kind: .new, from: Address(name: "Me", email: me)); l.to = "mark@example.com"; l.text = "Full"; l.html = "<div>Full</div>"; try r.s.keep(l, Carried(), saved: false); var d = try await r.e.save(letter: l.id)
        try r.s.w.script("CREATE TRIGGER full BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT,'disk full'); END"); do { try await r.e.send(d); check("it can't be sent unrecorded", false) } catch { check("a send that can't be recorded doesn't start", error is SQLError && r.g.sent.isEmpty) }; try r.s.w.script("DROP TRIGGER full")
        try r.s.w.script("CREATE TRIGGER full BEFORE UPDATE ON outbox WHEN NEW.state='sent' BEGIN SELECT RAISE(ABORT,'disk full'); END"); let e = await fails { try await r.e.send(d) }; check("one that went but can't be recorded isn't called unsent", e == .unknown && r.g.sent.count == 1 && r.s.outbox().count == 1); try r.s.w.script("DROP TRIGGER full")
        check("nor can it go twice", await fails { try await r.e.send(d) } == .went && r.g.sent.count == 1); try await r.e.syncOnce(); check("and Sent settles it", r.s.outbox().isEmpty); d.raw = Data()
    }
    // Writing goes on from another account
    do {
        r = try rig([]); try await load(r); l = Letter(account: me, kind: .new, from: Address(name: "Me", email: me)); l.to = "mark@example.com"; l.text = "Moved"; try r.s.keep(l, Carried(), saved: false); _ = try await r.e.save(letter: l.id); equal("a draft is there", words(r).count, 1)
        // The save that replaced it got no answer
        l = try r.s.words(l.id)!.0; l.text = "Moved again"; try r.s.typed(l); r.g.loseReplies = 1; _ = try? await r.e.save(letter: l.id); check("Gmail has a version the app hasn't seen", try r.s.words(l.id)!.0.unsure && !r.g.draftIDs().values.contains(l.version!))
        // No connection just then, and the app quits
        var to = l; to.id = "THERE"; to.account = "second@example.com"; to.draft = nil; to.version = nil; try r.s.addAccount(to.account); try r.s.move(l.id, to: to, c); r.g.offline = true; await r.e.abandon(letter: l.id); r.g.offline = false; equal("it isn't forgotten while it's still there", r.s.leavingLetters(me), [l.id])
        equal("the new one has the files", try r.s.letter("THERE")?.1, c); let q = try restarted(r); try await q.e.syncOnce(); check("the next start finishes the move", words(q).isEmpty && q.s.leavingLetters(me).isEmpty, "\(words(q).count)"); equal("and the new one still waits", q.s.unsavedLetters(to.account), ["THERE"]); try q.s.forget(letter: "THERE")
        l.id = "L1"; l.draft = nil; l.version = nil; l.unsure = false; try r.s.keep(l, Carried(), saved: false); _ = try await r.e.save(letter: l.id); let kept0 = try r.s.words("L1")!.0
        do { try r.s.w.script("CREATE TRIGGER full BEFORE INSERT ON letter_files BEGIN SELECT RAISE(ABORT,'disk full'); END"); do { try r.s.move("L1", to: to, c); check("a move that can't be stored fails", false) } catch {}; equal("and leaves the first as it was", try r.s.words("L1")?.0, kept0); check("with nothing half made", try r.s.words("THERE") == nil); try r.s.w.script("DROP TRIGGER full") }
        await r.e.abandon(letter: l.id); let kept = try r.s.letter(l.id); check("the first account lets go of it", words(r).isEmpty && kept == nil); try await r.e.syncOnce(); check("and nothing brings it back", words(r).isEmpty)
        l.id = "L2"; try r.s.keep(l, Carried(), saved: false); r.g.loseReplies = 1; _ = try? await r.e.save(letter: l.id); equal("a save with no answer", words(r).count, 1); await r.e.abandon(letter: l.id); check("is found and taken away too", words(r).isEmpty)
    }
    // Signatures
    r = try rig([]); r.g.signatures = [me: "<div dir=\"ltr\">Me<div>555-0100</div></div>"]; try await load(r); equal("signatures come with the addresses", r.s.sendAs(me).map(\.signature), ["<div dir=\"ltr\">Me<div>555-0100</div></div>", ""])
    equal("addresses stored by an older build still read", Store.un(#"{"email":"a@x.example","name":"A","main":true}"#, SendAs?.none)?.email, "a@x.example")
    // As large as Gmail takes
    do {
        var big = Carried(); big.files = [Carried.part(Data(count: Carried.limit), name: "big.bin")]; let t = Date(); let raw = l.raw(big), o = Outgoing(raw, allowed: [me]), s = Date().timeIntervalSince(t); check("the largest file fits in what Gmail was seen to take", raw.count < 35_000_000 && o.files == ["big.bin"], "\(raw.count)"); print("a 25 MB file: built and checked in \(Int(s * 1000)) ms")
        try r.s.keep(l, big, saved: false); let k = Date(); for i in 0..<20 { l.text = "key \(i)"; try r.s.typed(l) }; let each = Date().timeIntervalSince(k) * 50; check("typing beside it stays quick", each < 10, "\(each) ms"); let b = Date(); try r.s.typed(l, big); _ = big.names; let store = Date().timeIntervalSince(b) * 1000; print("storing it again: \(Int(store)) ms"); check("storing it is no long stop", store < 400, "\(store) ms")
    }
}
