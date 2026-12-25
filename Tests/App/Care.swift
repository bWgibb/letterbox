import AppKit
@testable import MailCore
import WebKit

/// What can go wrong around a draft: names that look like addresses, a lost connection, answers that never arrive.
extension Demo {
    static func care(_ g: FakeGmail, _ h: FakeHome, _ m: Model, _ w: WindowController) async throws {
        let e = m.engines["me@example.com"]!, bar = w.thread.review; m.savePause = 0.2
        func wait(_ what: String, _ f: () async -> Bool) async { for _ in 0..<300 { if await f() { return }; try? await Task.sleep(for: .milliseconds(50)) }; check("timed out: " + what, false, w.said) }
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { if !w.press(k) { check("key \(k) is used", false) } }
        func sync() async { try? await e.refreshLater(); try? await e.syncOnce(); await settle(250) }
        func start(_ t: String, _ raw: Data) async { g.add(mail(t, from: "Mark Example <mark@example.com>", to: "Me <me@example.com>", subject: "Case " + t, text: "Question about \(t)", minutesAgo: 30)); g.agent(raw, thread: t); await sync() }
        func show(_ t: String, _ v: MailView = .drafts) { m.go(v); m.setOpen(m.threads.first { $0.subject == "Case " + t }) }
        func openDraft(_ t: String, _ v: MailView = .drafts) async { show(t, v); await wait("\(t) is on screen") { m.drawn != nil && m.drawn == m.review?.draft.message } }
        func add(_ s: String) async { await wait("editor ready") { m.writer?.ready == true }; _ = await m.writer?.ask("(() => { composeFocus(); document.execCommand('insertText', false, '\(s)'); return 1 })()"); await settle(300) }
        func away() async { m.setOpen(nil); await wait("its last save is over") { m.closing.isEmpty && m.writers.isEmpty } }
        func people(_ x: Mime?, _ k: String) -> [String] { MessageParser.addresses(x?.header(k) ?? "").map(\.email) }
        func inDrafts(_ s: String) -> [Mime] { g.draftIDs().values.compactMap { g.raw($0).map { Mime($0) } }.filter { $0.header("Subject") == s } }
        func locked(_ x: Writer, _ k: String) -> Bool { func find(_ v: NSView) -> NSTextField? { if let f = v as? NSTextField, f.accessibilityLabel() == k { return f }; return v.subviews.lazy.compactMap(find).first }; return find(x.root)?.isEditable == false }

        // A name that reads like more people stays one person
        await start("c1", draft(to: "=?UTF-8?Q?Lee=2C_boss=40example.com=2C_Pat?= <pat@example.com>", subject: "Case c1", html: "<p>Hi Pat,</p>")); await openDraft("c1"); await add("Look. "); var n = g.sent.count
        press("cmd+return"); await settle(); if g.sent.count == n { press("cmd+return") }; await wait("c1 went") { g.sent.count == n + 1 }; check("an edited draft goes to the one person it was for", people(g.sent.last.map { Mime($0) }, "To") == ["pat@example.com"], "\(people(g.sent.last.map { Mime($0) }, "To"))"); await settle()

        // Changed without a connection, then opened again
        await start("c2", draft(subject: "Case c2", html: "<p>Old words</p>")); await openDraft("c2"); let old = m.review!.draft; await add("NEWER "); g.offline = true; await add("AND LATER "); await away()
        do { try await e.send(old); check("the older version can't go", false) } catch { check("the older version can't go, because there's a newer one", error as? SendError == .newer, "\(error)") }
        show("c2"); await wait("it opens again without a connection") { m.writer?.ready == true }; check("with Alex's latest words", ["NEWER", "AND LATER", "Old words"].allSatisfy(m.writer!.letter.text.contains), m.writer!.letter.text); check("and not the older version to send", m.review == nil && bar.root.isHidden)
        g.offline = false; n = g.sent.count
        press("cmd+return"); await settle(); if g.sent.count == n, m.writer?.sending == false { press("cmd+return") }; await wait("c2 went") { g.sent.count == n + 1 }; await settle(500); check("what goes is what Alex wrote last, once", g.sent.count == n + 1 && g.sent.last.flatMap { Mime($0).html?.text }.map { $0.contains("NEWER") && $0.contains("AND LATER") } == true); check("and no draft is left", inDrafts("Case c2").isEmpty, "\(inDrafts("Case c2").count)")

        // Who it's for, changed before the words are here
        await start("c3", draft(subject: "Case c3", html: "<p>Every word</p>")); show("c3"); await wait("its editor starts") { m.writer != nil }; var x = m.writer!
        check("its fields wait for the words", x.ready || locked(x, "To")); x.set("To", "sam@example.com"); check("nothing is stored without them", x.ready || (try? m.store.letter(x.letter.id)) ?? nil == nil); await x.close(); await away(); await wait("c3 is saved") { inDrafts("Case c3").first.map { people($0, "To") } == ["sam@example.com"] }; check("and the words are still in it", inDrafts("Case c3").count == 1 && inDrafts("Case c3")[0].html?.text.contains("Every word") == true)

        // Two blocks of words, which the editor can't show as one
        let two = Data("From: Me <me@example.com>\r\nTo: Mark Example <mark@example.com>\r\nSubject: Case c4\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"zz\"\r\n\r\n--zz\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nFirst block\r\n--zz\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nSecond block\r\n--zz--\r\n".utf8)
        await start("c4", two); await openDraft("c4"); check("a draft in two blocks opens as it will go, not to type in", m.writer == nil && !bar.root.isHidden); n = g.sent.count; press("cmd+return"); await settle(); if g.sent.count == n { press("cmd+return") }; await wait("c4 went") { g.sent.count == n + 1 }
        func words(_ x: Mime) -> String { x.parts.isEmpty ? x.text : x.parts.map(words).joined(separator: " ") }; let went = words(Mime(g.sent.last ?? Data())); check("with both", went.contains("First block") && went.contains("Second block"), went); await settle()

        // Only the subject changed
        g.add(mail("c5", from: "Mark Example <mark@example.com>", subject: "Case c5", text: "Question", minutesAgo: 20)); await sync(); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case c5" }); press("r"); await wait("reply") { m.writer?.ready == true }; m.writer!.set("Subject", "Only this"); await away(); await wait("a reply with only its subject changed is kept") { inDrafts("Only this").count == 1 }

        // A file that a hidden comment calls a picture
        let hidden = Data("From: Mark Example <mark@example.com>\r\nTo: Me <me@example.com>\r\nSubject: Case c6\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"zz\"\r\n\r\n--zz\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<p>See attached</p><!-- <img src=\"cid:secret\"> -->\r\n--zz\r\nContent-Type: application/pdf; name=\"secret.pdf\"\r\nContent-Disposition: attachment; filename=\"secret.pdf\"\r\nContent-ID: <secret>\r\nContent-Transfer-Encoding: base64\r\n\r\nJVBERi0=\r\n--zz--\r\n".utf8)
        g.arrive(hidden, "c6"); await sync(); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case c6" }); press("r"); await wait("reply to c6") { m.writer?.ready == true }; await add("Thanks"); check("a reply takes no file along", m.writer!.files.files.isEmpty); await wait("c6 saved") { inDrafts("Re: Case c6").count == 1 }; let kept = inDrafts("Re: Case c6").first; check("nor the comment", kept?.files.isEmpty == true && kept?.html?.text.contains("secret") == false); m.writer?.discard(); await settle(); await away()

        // Mail that only says it's from Alex
        g.arrive(Data("From: Me <me@example.com>\r\nReply-To: Crook <crook@evil.example>\r\nTo: Me <me@example.com>, Victim <victim@example.com>\r\nCc: victim@example.com, Second <second@example.com>, Kim <kim@example.com>\r\nSubject: Case c7\r\nMIME-Version: 1.0\r\nContent-Type: text/plain\r\n\r\nPay this\r\n".utf8), "c7"); await sync(); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case c7" }); await settle()
        check("it's marked", m.open?.messages.last.flatMap(m.warning)?.contains("couldn't confirm") == true); press("r"); await wait("reply to c7") { m.writer?.ready == true }; x = m.writer!; check("a reply goes to who it asks for, where Alex can see it", x.letter.to.contains("crook@evil.example") && !x.letter.to.contains("victim"), x.letter.to); await away()
        m.setOpen(m.threads.first { $0.subject == "Case c7" }); await settle(); press("a"); await wait("reply all to c7") { m.writer?.ready == true }; x = m.writer!; let all = MessageParser.addresses(x.letter.to + ", " + x.letter.cc).map(\.email); check("reply all names everyone once, and none of Alex's addresses", Set(all) == ["crook@evil.example", "victim@example.com", "kim@example.com"] && all.count == 3, "\(all)"); await away()

        // A reply started while a forward is still fetching its files
        g.arrive(Data("From: Mark Example <mark@example.com>\r\nTo: Me <me@example.com>\r\nSubject: Case c8\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"zz\"\r\n\r\n--zz\r\nContent-Type: text/plain\r\n\r\nFiles\r\n--zz\r\nContent-Type: application/pdf; name=\"a.pdf\"\r\nContent-Disposition: attachment; filename=\"a.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\nJVBERi0=\r\n--zz--\r\n".utf8), "c8"); await sync(); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case c8" }); await settle()
        let gate = Gate(); g.hold = { if $0 == "messages/c8" { await gate.wait() } }; let asked = g.count("GET messages/c8"); press("f"); await wait("the forward asks for its files") { g.count("GET messages/c8") > asked }; press("r"); await add("My answer"); let mine = m.writer!.letter.id; gate.open(); g.hold = nil; await settle(600); check("the reply stays", m.writer?.letter.id == mine && m.writer?.letter.text.contains("My answer") == true); m.writer?.discard(); await settle(); await away()

        // The server's answers get lost
        func pick(_ t: String, keep: Bool = false) async { press("cmd+opt+return"); await wait("the time picker opens") { TimePicker.current != nil }; TimePicker.current?.type(t); TimePicker.current?.choose(keep: keep) }
        func job(_ t: String) -> LaterJob? { h.all.first { $0.subject == "Case " + t && $0.state != .cancelled } }
        await start("c9", draft(subject: "Case c9", html: "<p>Later</p>")); await openDraft("c9"); await pick("mon 8am", keep: true); await wait("c9 scheduled") { job("c9")?.state == .scheduled }; await settle(); await openDraft("c9", .scheduled); let due = job("c9")!.due
        h.lose = 1; await pick("tue 9am", keep: true); await wait("a new time whose answer was lost still counts") { w.said.hasPrefix("Scheduled for Tue") }; check("at the server too", job("c9")!.due != due)
        h.drop = 1; await pick("wed 9am", keep: true); await wait("one that never arrived is asked for again") { w.said.hasPrefix("Scheduled for Wed") }; await settle(); check("and shows", bar.says.hasPrefix("Sends Wed "), bar.says)
        h.lose = 1; h.offAfter = true; await pick("thu 9am", keep: true); await wait("without any answer Alex is told it isn't known") { w.said.contains("isn't known yet whether the time changed") }; h.offline = false; h.offAfter = false; await sync(); await wait("and the next answer settles it") { bar.says.hasPrefix("Sends Thu ") }

        // A new time that clears the email, with no answer
        h.lose = 1; h.offAfter = true; await pick("fri 9am"); await wait("Alex is told that isn't known either") { w.said.contains("isn't known yet whether the time changed") }; check("so nothing is archived", g.labelsOf("c9").contains("INBOX")); h.offline = false; h.offAfter = false; await sync(); await wait("it's archived once the server has it") { !g.labelsOf("c9").contains("INBOX") }

        // Scheduled with no answer: it's archived once the server turns out to have it
        await start("c10", draft(subject: "Case c10", html: "<p>Later, and done</p>")); await openDraft("c10"); h.lose = 1; h.offAfter = true; await pick("mon 8am"); await wait("c10 reached the server") { job("c10") != nil }; await settle(600); check("nothing is archived on a guess", g.labelsOf("c10").contains("INBOX") && !w.said.contains("brings the email back"), w.said)
        h.offline = false; h.offAfter = false; await sync(); await sync(); await wait("then it's archived") { !g.labelsOf("c10").contains("INBOX") }
        await start("c11", draft(subject: "Case c11", html: "<p>Later, and done</p>")); await openDraft("c11"); await pick("mon 8am"); await wait("with an answer it's archived at once") { w.said.hasPrefix("Scheduled for Mon") && w.said.contains("brings the email back") }; await wait("c11 is archived") { !g.labelsOf("c11").contains("INBOX") }

        // A time that counts from now counts from Return
        await start("c12", draft(subject: "Case c12", html: "<p>Soon</p>")); await openDraft("c12"); press("cmd+opt+return"); await wait("picker") { TimePicker.current != nil }; TimePicker.current!.type("in 2 minutes"); await settle(3000); let at = Date(); TimePicker.current!.choose(keep: false); await wait("c12 scheduled") { job("c12") != nil }; let gap = Double(job("c12")!.due) - at.timeIntervalSince1970; check("in 2 minutes counts from Return", gap > 118 && gap < 122, "\(gap)")

        // Alex's other Mac
        let s2 = try Store(path: NSTemporaryDirectory() + "mail-care-\(UUID().uuidString).sqlite"); try s2.addAccount("me@example.com"); let e2 = SyncEngine(account: "me@example.com", client: GmailClient(transport: g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity)), store: s2, changed: {}, report: { _ in })
        func elsewhere(_ t: String) async throws { try await e2.syncOnce(); while try await e2.backfillStep() {}; try await e2.syncOnce(); let id = g.draftIDs().first { g.raw($0.value).map { Mime($0).header("Subject") == "Case " + t } == true }!.value; try await e2.send(try s2.draft("me@example.com", message: id)!) }
        // It sends a draft that's still open here
        await start("c13", draft(subject: "Case c13", html: "<p>From either Mac</p>")); await openDraft("c13"); await add("Changed here. "); await wait("c13 is saved") { inDrafts("Case c13").first?.html?.text.contains("Changed here") == true }; await settle(); n = g.sent.count; try await elsewhere("c13"); await sync(); check("it went from there", g.sent.count == n + 1 && inDrafts("Case c13").isEmpty); check("the editor is still open here", m.writer?.ready == true)
        press("cmd+return"); await wait("Alex hears that it went already") { w.said.contains("already gone") }; await settle(500); check("it didn't go again, and no new draft was made", g.sent.count == n + 1 && inDrafts("Case c13").isEmpty && m.writer?.letter.subject != "Case c13", "\(g.sent.count - n) \(inDrafts("Case c13").count)")
        // The same, but he types something first
        await start("c14", draft(subject: "Case c14", html: "<p>From either Mac</p>")); await openDraft("c14"); await add("One. "); await wait("c14 is saved") { inDrafts("Case c14").first?.html?.text.contains("One.") == true }; await settle(); n = g.sent.count; try await elsewhere("c14"); await sync(); await add("Two. "); await settle(600)
        press("cmd+return"); await wait("the first press says that an earlier version went") { m.writer?.says.contains("already went") == true }; check("and sends nothing", g.sent.count == n + 1); press("cmd+return"); await wait("the second sends what he wrote since") { g.sent.count == n + 2 }; await settle(600)

        // An agent replaces the draft while Alex is typing without a pause
        await start("c15", draft(subject: "Case c15", html: "<p>Agent one</p>")); await openDraft("c15"); x = m.writer!; let typing = Task { @MainActor in for _ in 0..<30 { _ = await x.ask("(() => { composeFocus(); document.execCommand('insertText', false, 'w'); return 1 })()"); try? await Task.sleep(for: .milliseconds(40)) } }; try? await Task.sleep(for: .milliseconds(100))
        g.agent(draft(subject: "Case c15", html: "<p>Agent two</p>"), thread: "c15", over: g.draftIDs().first { $0.value == x.letter.replaces }!.key); await sync(); _ = await typing.value; await settle(500); check("his words stay on screen", m.writer === x && x.letter.text.contains("wwww"), x.letter.text); await away(); await sync(); let both = inDrafts("Case c15").compactMap { $0.html?.text }; check("and both drafts are kept", both.contains { $0.contains("wwww") } && both.contains { $0.contains("Agent two") }, "\(both)")

        // Deleted from the list, with newer words that are only here
        await start("c16", draft(subject: "Case c16", html: "<p>Old</p>")); await openDraft("c16"); g.offline = true; await add("Only here. "); await away(); m.go(.drafts); m.highlight(m.threads.first { $0.subject == "Case c16" }!.key); m.run("trash"); await settle(); check("the row goes", !m.threads.contains { $0.subject == "Case c16" })
        g.offline = false; await sync(); await sync(); check("and nothing comes back", inDrafts("Case c16").isEmpty && !m.threads.contains { $0.subject == "Case c16" }); m.run("undo"); await sync(); await sync(); check("Undo brings back what he wrote", inDrafts("Case c16").contains { $0.html?.text.contains("Only here") == true }, "\(inDrafts("Case c16").count)")

        // Gmail won't take one
        m.setOpen(nil); g.arriving = { if $0 == "POST drafts" { g.failPaths["drafts"] = 400 } }; g.hold = { if $0 == "POST drafts" { g.failPaths = [:] } }; press("c"); x = m.windows.last!; await wait("new message") { x.ready }; x.set("Subject", "Case c17"); await settle(700); await x.close(); await sync(); await sync()
        check("it waits in the Outbox", m.refused().map(\.subject) == ["Case c17"], "\(m.refused().count)"); m.openRefused(m.refused()[0].id); await wait("it opens from there") { m.windows.last?.ready == true }; x = m.windows.last!; check("with its words, and the reason", x.letter.subject == "Case c17" && x.says.contains("refused"), x.says); check("and leaves the Outbox meanwhile", m.refused().isEmpty)
        g.arriving = nil; g.hold = nil; x.set("Subject", "Case c17 again"); await wait("once Gmail takes it, it's an ordinary draft") { inDrafts("Case c17 again").count == 1 }; await x.close(); await settle(); check("and the Outbox is empty", m.refused().isEmpty && m.windows.isEmpty)

        // Deleted in the editor, with newer words that are only here
        await start("c18", draft(subject: "Case c18", html: "<p>Old</p>")); await openDraft("c18"); g.offline = true; await add("Only here. "); m.writer?.discard(); await wait("the editor closes") { !m.threads.contains { $0.subject == "Case c18" } && m.writers.allSatisfy { $0.letter.subject != "Case c18" } }; await settle(); g.offline = false; await sync(); await sync(); check("it's gone at Gmail too", inDrafts("Case c18").isEmpty)
        m.run("undo"); await sync(); await sync(); check("Undo brings back his last words", inDrafts("Case c18").count == 1 && inDrafts("Case c18")[0].html?.text.contains("Only here") == true, "\(inDrafts("Case c18").map { $0.html?.text ?? "" })"); await away()

        // Another version went, and the draft is closed and opened again
        await start("c19", draft(subject: "Case c19", html: "<p>From either Mac</p>")); await openDraft("c19"); await add("One. "); await wait("c19 is saved") { inDrafts("Case c19").first?.html?.text.contains("One.") == true }; await settle(); n = g.sent.count; try await elsewhere("c19"); await sync(); await add("Two. "); await settle(600); await away(); await sync()
        await openDraft("c19"); check("the draft says so when it's opened again", m.review?.notes.contains(Outgoing.went) == true, "\(m.review?.notes ?? [])"); await wait("its editor") { m.writer?.ready == true }; await settle(); press("cmd+return"); await wait("the first press says it") { w.said.contains("already went. Press Send again") }; await settle(); check("and sends nothing yet", g.sent.count == n + 1); press("cmd+return"); await wait("the second sends it") { g.sent.count == n + 2 }; await settle(500)

        // The same, but the first send got no answer, so the draft stayed where it was
        await start("c20", draft(subject: "Case c20", html: "<p>From either Mac</p>")); await openDraft("c20"); await add("One. "); await wait("c20 is saved") { inDrafts("Case c20").first?.html?.text.contains("One.") == true }; await settle(); n = g.sent.count
        g.arriving = { if $0 == "POST messages/send" { g.loseReplies = 1 } }; try? await elsewhere("c20"); g.arriving = nil; g.loseReplies = 0; await add("Two. "); await settle(600); press("cmd+return"); await wait("Alex is told before it goes") { w.said.contains("already went") && w.said.hasSuffix("It's in Drafts.") }; await wait("it's back in Drafts") { m.windows.isEmpty && m.closing.isEmpty }; await settle(); check("one so far", g.sent.count == n + 1, "\(g.sent.count - n)")
        await openDraft("c20"); await wait("its editor") { m.writer?.ready == true }; await settle(); press("cmd+return"); await wait("then it goes") { g.sent.count == n + 2 }; await settle(500)

        // Scheduled here, and then another version goes from his other Mac
        func wentToo(_ t: String, _ id: String) { g.arrive(Data("X-Letterbox-Line: \(MessageBuilder.mark(job(t)!.message))\r\nFrom: Me <me@example.com>\r\nTo: mark@example.com\r\nSubject: Other\r\n\r\nAnother version\r\n".utf8), id, thread: t, labels: ["SENT"]) }
        await start("c21", draft(subject: "Case c21", html: "<p>Later</p>")); await openDraft("c21"); await pick("mon 8am"); await wait("c21 scheduled") { job("c21")?.state == .scheduled }; await settle(); await openDraft("c21", .scheduled); wentToo("c21", "o21"); func c21() -> Int { g.sent.filter { Mime($0).header("Subject") == "Case c21" }.count }; await pick("tue 9am"); await wait("a new time asks first") { w.said.contains("Pick the time again to send this one too") }; check("and the old one stays", job("c21")?.state == .scheduled && !w.said.hasPrefix("Scheduled")); try await h.due(); await sync()
        check("The server holds it", c21() == 0 && job("c21")?.state == .held); await openDraft("c21", .scheduled); let held = job("c21")!; m.toldItWent = []; check("Alex can read why", held.words(LaterHome(heard: Date(), signin: "ok", beat: 1), newer: false).more.contains("Another version of it went first")); await pick("wed 9am"); await wait("then one press is enough") { job("c21")?.state == .scheduled }; try await h.due(); check("and it goes", c21() == 1); await sync(); m.setOpen(nil)

        // Deleted from the Outbox after Gmail took it
        m.setOpen(nil); g.arriving = { if $0 == "POST drafts" { g.failPaths["drafts"] = 400 } }; g.hold = { if $0 == "POST drafts" { g.failPaths = [:] } }; press("c"); x = m.windows.last!; await wait("new message") { x.ready }; x.set("Subject", "Case c22"); await settle(700); await x.close(); await sync(); await sync(); let shown = m.refused().first { $0.subject == "Case c22" }; check("it's in the Outbox", shown != nil); g.arriving = nil; g.hold = nil
        if let shown { _ = try await e.save(letter: shown.id); check("Gmail took it meanwhile", inDrafts("Case c22").count == 1); m.deleteRefused(shown.id); await sync(); await sync(); check("so that draft is deleted too", inDrafts("Case c22").isEmpty); m.run("undo"); await sync(); await sync(); check("and Undo brings it back", inDrafts("Case c22").count == 1) }

        // Deleted in the editor with newer words, after the draft went to Trash elsewhere
        await start("c23", draft(subject: "Case c23", html: "<p>Old</p>")); await openDraft("c23"); g.offline = true; await add("Only here. "); let gone = g.draftIDs().values.first { g.raw($0).map { Mime($0).header("Subject") == "Case c23" } == true }!; g.modify([gone], add: ["TRASH"], remove: []); g.offline = false; m.writer?.discard(); await settle(); await sync(); await sync(); check("nothing is left in Drafts", inDrafts("Case c23").isEmpty)
        m.run("undo"); await sync(); await sync(); check("Undo brings back what he wrote", inDrafts("Case c23").contains { $0.html?.text.contains("Only here") == true }, "\(inDrafts("Case c23").count)"); await away()

        // The server couldn't check an overdue message
        var late = LaterJob(id: "x", draft: "d", message: "m", thread: "t", subject: "s", to: "a", due: Int64(Date().timeIntervalSince1970) - 4000, state: .scheduled); late.detail = "offline"
        let said = late.words(LaterHome(heard: Date(), signin: "ok", beat: 1), newer: false); check("an overdue message isn't called late any more, nor not sent for certain", said.bad && said.title.hasPrefix("Not sent on time") && said.more.contains("keeps trying"), said.title)
        m.go(.inbox)
    }
}
