import AppKit
@testable import MailCore
import WebKit

/// Reviewing, sending and writing, in the real window.
extension Demo {
    static func draft(from: String = "Me <me@example.com>", to: String = "Mark Example <mark@example.com>", extra: String = "", subject: String, html: String, files: [[UInt8]] = []) -> Data {
        Data("From: \(from)\r\nTo: \(to)\r\nSubject: \(subject)\r\n\(extra)MIME-Version: 1.0\r\n".utf8) + Data(MessageBuilder.content(text: MessageParser.plain(html: html), html: html, inline: [], files: files)) }
    static func bodyOf(_ d: Data) -> Data { let r = d.range(of: Data("\r\n\r\n".utf8))!; return d[r.upperBound...] }

    static func writing(_ app: AppDelegate, _ g: FakeGmail, _ m: Model, _ w: WindowController, _ out: URL) async throws {
        let win = w.window, e = m.engines["me@example.com"]!, bar = w.thread.review; m.savePause = 0.2
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func sync() async { try? await e.syncOnce(); await settle(250) }
        func start(_ t: String, _ raws: [Data], from: String = "Mark Example <mark@example.com>", to: String = "Me <me@example.com>", cc: String? = nil) async -> [(draft: String, message: String)] {
            g.add(mail(t, from: from, to: to, cc: cc, subject: "Case " + t, text: "Question about \(t)", minutesAgo: 30)); let d = raws.map { g.agent($0, thread: t) }; await sync(); return d }
        func openDraft(_ subject: String) async { m.go(.drafts); m.setOpen(m.threads.first { $0.subject == subject }); await wait("\(subject) is ready to send") { m.drawn != nil && m.drawn == m.review?.draft.message } }
        func sentSince(_ n: Int) -> [Mime] { g.sent.dropFirst(n).map { Mime($0) } }
        func type(_ s: String) async { await wait("editor ready") { m.writer?.ready == true || m.windows.last?.ready == true }; let x = m.writer ?? m.windows.last!; _ = await x.ask("(() => { composeFocus(); document.execCommand('insertText', false, '\(s)'); return 1 })()"); await settle(300) }
        func snapWriter(_ n: String) async { await settle(); await snap(w, out.appendingPathComponent(n + ".png"), also: m.writer?.web) }

        // What the bar shows, and two drafts sent one after the other
        let page = "<p style='margin:0 0 1em'>Hi Mark,</p><p style='margin:0 0 1em'>First line.<br>Second line.</p><ul><li>One</li><li>Two</li></ul><p>Alex</p>"
        _ = await start("s1", [draft(from: "Me <me@other.example>", extra: "Cc: Sam Field <sam@example.com>\r\nBcc: boss@example.com\r\nReply-To: elsewhere@example.com\r\n", subject: "Case s1", html: page)])
        _ = await start("s2", [draft(subject: "Case s2", html: "<p>Hi Mark,</p><p>Second.</p>")])
        await openDraft("Case s1"); await snap(w, out.appendingPathComponent("8-review.png"))
        let shown = ["From", "To", "Cc", "Bcc"].map { m.writer!.shows($0) }.joined(separator: " ") + m.writer!.notices; check("the draft shows every address", ["me@other.example", "mark@example.com", "sam@example.com", "boss@example.com", "elsewhere@example.com"].allSatisfy(shown.contains), shown)
        check("a draft opens in the editor", bar.root.isHidden && m.writer?.untouched == true)
        let before = g.sent.count, raw = m.review!.draft.raw, held = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: 36)!
        press("cmd+return"); await settle(); check("the first press shows what to notice", g.sent.count == before && m.open?.subject == "Case s1")
        _ = w.press(held); await settle(); check("holding the key sends nothing", g.sent.count == before)
        press("cmd+return"); await wait("the next draft opens") { m.open != nil && m.open?.subject != "Case s1" }; check("it is a draft", m.open?.key.draft != nil); await wait("sent") { g.sent.count == before + 1 }; await settle(500)
        check("what went is what Alex read", bodyOf(g.sent.last!) == bodyOf(raw)); check("it left Drafts and its conversation stayed", !m.threads.contains { $0.subject == "Case s1" } && g.labelsOf("s1").contains("INBOX"))
        await openDraft("Case s2"); press("cmd+shift+return"); await wait("sent and done") { g.sent.count == before + 2 && !g.labelsOf("s2").contains("INBOX") }

        // Pictures from the web: only the ones in the new words need a warning. They're counted when a draft is drawn as a card, so a style sheet keeps this one out of the editor.
        do {
            func pic(_ n: String) -> String { "<img src=\"https://img.example.com/\(n).png\" width=\"200\" height=\"40\">" }
            let old = "<div class=\"gmail_quote\">On Tue, Mark wrote:<br><blockquote class=\"gmail_quote\"><p>Question</p>\(pic("logo"))<blockquote class=\"gmail_quote\">\(pic("banner"))</blockquote></blockquote></div>"
            _ = await start("s20", [draft(subject: "Case s20", html: "<style>p{margin:0}</style><p>Answer.</p>" + old)]); await openDraft("Case s20"); await wait("its pictures are counted") { m.looked[m.review?.draft.message ?? ""] != nil }
            check("quoted pictures bring no warning", m.writer == nil && m.review?.webPictures == 0 && !bar.text.stringValue.contains("from the web"), bar.text.stringValue)
            let k = g.sent.count; press("cmd+return"); await wait("a reply to mail with pictures goes") { g.sent.count == k + 1 }; check("with its quoted pictures", Mime(g.sent.last!).html?.text.contains("banner.png") == true); await settle(500)
            _ = await start("s21", [draft(subject: "Case s21", html: "<p>Answer.</p>\(pic("chart"))" + old + "<div class=\"gmail_signature\">Alex</div>")]); await openDraft("Case s21")
            check("a new picture is counted alone", m.review?.webPictures == 1 && bar.text.stringValue.contains("It has 1 picture from the web that you haven't seen"), bar.text.stringValue)
            press("cmd+return"); await settle(); check("and holds the first press", g.sent.count == k + 1 && m.open?.subject == "Case s21"); press("cmd+return"); await wait("the second sends it") { g.sent.count == k + 2 }; await settle(500)
        }

        // An agent changes the draft while it's on screen
        var n = g.sent.count; let d3 = await start("s3", [draft(subject: "Case s3", html: "<p>Version one</p>")]); await openDraft("Case s3")
        g.agent(draft(subject: "Case s3", html: "<p>Version two</p>"), over: d3[0].draft); press("cmd+return"); await wait("Send has left the screen") { m.open?.subject != "Case s3" }; await wait("the row comes back") { m.leaving.isEmpty && m.threads.contains { $0.subject == "Case s3" } }
        check("a changed draft isn't sent", g.sent.count == n); await openDraft("Case s3"); check("the new version is shown", Mime(m.review!.draft.raw).plain?.text.contains("Version two") == true)
        g.agent(draft(subject: "Case s3", html: "<p>Version three</p>"), over: d3[0].draft); await sync(); await wait("version three is drawn") { m.drawn == m.review?.draft.message && Mime(m.review!.draft.raw).plain?.text.contains("three") == true }
        m.drawn = nil; m.onReview(); let w3 = m.writer!; press("cmd+return"); await settle(); check("nothing goes before it's drawn", g.sent.count == n, "sent \(sentSince(n).map { ($0.header("Subject") ?? "") + " | " + ($0.html?.text ?? "") }), drawn \(m.drawn ?? "nil"), untouched \(w3.untouched), same \(m.writer === w3), says \(w3.says), open \(m.open?.subject ?? "nil")"); m.drawn = m.review?.draft.message

        // Editing an agent's draft keeps its layout
        _ = await start("s4", [draft(extra: "In-Reply-To: <s4@example.com>\r\nReferences: <s4@example.com>\r\n", subject: "Case s4", html: "<div>" + page + "</div>")]); await openDraft("Case s4"); press("d"); await type("Edited. ")
        check("the bar makes way for the editor", bar.root.isHidden && m.writer != nil); await snapWriter("9-edit")
        await wait("edit reaches Gmail") { g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Edited. ") == true } }
        check("one draft, not two", g.draftIDs().values.filter { Mime(g.raw($0)!).header("Subject") == "Case s4" }.count == 1)
        press("esc"); check("esc goes back to the list", m.open == nil && m.writer == nil); await wait("the row is back") { m.windows.isEmpty && m.threads.contains { $0.subject == "Case s4" } }; await openDraft("Case s4")
        let h = Mime(m.review?.draft.raw ?? Data()).html?.text ?? "", t = Mime(m.review?.draft.raw ?? Data()).plain?.text.replacingOccurrences(of: "\r", with: "") ?? ""
        check("paragraphs, line breaks and list survive", h.components(separatedBy: "<li>").count == 3 && h.components(separatedBy: "margin").count >= 3 && h.contains("First line.<br>Second line."), h); check("plain version keeps its blank lines", t.contains("Hi Mark,\n\nFirst line.\nSecond line."), t)
        check("opening it again shows the edit", "\(await m.writer?.ask("document.getElementById('own').innerText") ?? "")".contains("Edited. ")); n = g.sent.count; press("cmd+return"); await wait("edited draft goes") { g.sent.count == n + 1 }; await settle()
        check("still a reply", sentSince(n).first?.header("In-Reply-To") == "<s4@example.com>" && sentSince(n).first?.header("X-Letterbox-Edit") == nil); check("and gone from Drafts", !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Case s4" })

        // Reply all, from the address it came to, with hostile mail quoted
        g.arrive(draft(from: "Pat Lee <pat@example.com>", to: "Me <me@other.example>, Sam Field <sam@example.com>", extra: "Cc: kim@example.com\r\nReply-To: Pat <pat@reply.example>\r\nMessage-ID: <q1@example.com>\r\n", subject: "Case q1", html: "<style>#own{display:none}</style><script>document.title='owned'</script><p onclick='x()' style='position:fixed;top:0'>Quoted words</p><form action='http://127.0.0.1:1/p'><input name=a></form><img src='http://127.0.0.1:1/x.png'><iframe src='http://127.0.0.1:1/f'></iframe><script>document.title='owned'</script>"), "q1"); await sync()
        m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case q1" }); await settle(); press("a"); await type("Answer")
        let l = m.writer!.letter; check("reply all goes to the right people", l.to.contains("pat@reply.example") && !l.to.contains("pat@example.com") && l.cc.contains("sam@example.com") && l.cc.contains("kim@example.com") && !l.cc.contains("me@other.example") && l.bcc.isEmpty, "\(l.to) | \(l.cc)")
        check("it comes from the address it was sent to", l.from.email == "me@other.example"); check("the editor is untouched by the quoted mail", "\(await m.writer!.ask("getComputedStyle(document.getElementById('own')).display + document.title") ?? "")" == "block"); await snapWriter("10-reply")
        n = g.sent.count; press("cmd+return"); await settle(); press("cmd+return"); await wait("reply goes") { g.sent.count == n + 1 }
        let q = sentSince(n).first?.html?.text ?? ""; check("the quote is clean", q.contains("Quoted words") && q.range(of: #"On \w{3}, \w{3} \d+, 20\d\d at \d+:\d\d [AP]M, Pat Lee &lt;pat@example.com&gt; wrote:"#, options: .regularExpression) != nil && q.hasPrefix("<div>Answer") && !["<script", "onclick", "<iframe", "127.0.0.1", "<style", "owned", "display:none", "<form", "<input", "position"].contains(where: q.contains), q)
        check("it's threaded", sentSince(n).first?.header("In-Reply-To") == "<q1@example.com>"); await wait("editor closes") { m.writer == nil }

        // Forward takes the file along
        let pdf = [UInt8]("Content-Type: application/pdf; name=\"plan.pdf\"\r\nContent-Disposition: attachment; filename=\"plan.pdf\"\r\nContent-Transfer-Encoding: base64\r\n\r\nJVBERi0=".utf8)
        g.arrive(draft(from: "Pat Lee <pat@example.com>", to: "me@example.com", extra: "Message-ID: <q2@example.com>\r\n", subject: "Case q2", html: "<p>See the plan.</p>", files: [pdf]), "q2"); await sync()
        m.setOpen(m.threads.first { $0.subject == "Case q2" }); await settle(); press("f"); await type("FYI"); n = g.sent.count; press("cmd+return"); await settle(); check("nobody to send it to yet", g.sent.count == n && m.writer != nil)
        m.writer!.set("To", "sam@example.com"); press("cmd+return"); await settle(); press("cmd+return"); await wait("forward goes") { g.sent.count == n + 1 }
        check("file and headings go along", sentSince(n).first?.files.first.map(\.raw) == pdf && sentSince(n).first?.header("Subject") == "Fwd: Case q2" && sentSince(n).first?.html?.text.contains("Forwarded message") == true); await wait("closed") { m.writer == nil }

        // Words are kept when Alex moves on or closes
        m.setOpen(m.threads.first { $0.subject == "Case q2" }); await settle(); press("r"); await type("Half a thought"); m.setOpen(m.threads.first { $0.subject == "Case q1" }); check("the next email isn't covered", m.writer == nil)
        await wait("the words became a draft") { g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Half a thought") == true } }; await wait("nothing left open") { m.windows.isEmpty }
        m.setOpen(m.threads.first { $0.subject == "Case q1" }); await settle(); let count = g.draftIDs().count; press("r"); await wait("editor ready") { m.writer?.ready == true }; press("esc"); await wait("closed") { m.writer == nil }; await sync(); check("an untouched reply leaves nothing behind", g.draftIDs().count == count && m.store.unsavedLetters().isEmpty)
        g.offline = true; press("r"); await type("Written offline"); _ = await m.writer!.ask("document.execCommand('insertText', false, 'Last words. ')"); await m.writer!.quit(); check("quitting keeps the last words typed", try m.store.letter(m.writer!.letter.id)?.0.text.contains("Last words") == true); press("esc"); await wait("closed offline") { m.writer == nil }; check("offline words are on the Mac", m.store.unsavedLetters().count == 1); g.offline = false; await sync(); check("and reach Gmail later", g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Written offline") == true })

        // A new message in its own window
        m.setOpen(nil); press("c"); await type("Hello Sam"); let x = m.windows.last!; x.set("To", "sam@example.com"); x.set("Subject", "Brand new"); n = g.sent.count; check("the window takes the shortcut", x.press("cmd+return")); await wait("new message goes") { g.sent.count == n + 1 }; check("no complaint", m.windows.isEmpty || x.says == "Sending", x.says); check("as written", sentSince(n).first?.header("Subject") == "Brand new" && sentSince(n).first?.header("To") == "sam@example.com" && sentSince(n).first?.plain?.text.contains("Hello Sam") == true); await wait("window closes") { m.windows.isEmpty }

        // No answer from Gmail. The app's own check every minute stops for this, or it could find the message in Sent before the test looks.
        await e.stop(); _ = await start("s5", [draft(subject: "Case s5", html: "<p>Maybe</p>")]); await openDraft("Case s5"); n = g.sent.count; g.arriving = { p in if p == "POST messages/send" { g.loseReplies = 1 } }; press("cmd+return"); await wait("it's in the Outbox") { m.store.outbox().count == 1 && m.leaving.isEmpty }; g.arriving = nil
        await openDraft("Case s5"); check("it can't be sent again from here", !bar.canSend && bar.text.stringValue.contains("isn't known")); press("cmd+return"); await settle(); check("not even with the key", g.sent.count == n + 1); m.outboxWindow?.orderOut(nil)
        await sync(); await e.start(); check("Gmail's copy settles it", m.store.outbox().isEmpty && !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Case s5" })
        // The Gmail connector puts the signature below the quoted mail
        let quoted = "<div>Hi Mark,</div><div>&#160;</div><div>Short answer.</div><div>&#160;</div><div>Thanks,</div><div class=\"gmail_extra\"><div>On Tue, Dec 15, 2026 12:00 PM, Mark Example &lt;mark@example.com&gt; wrote:<br><blockquote class=\"gmail_quote\" style=\"margin:0 0 0 .8ex;border-left:1px #ccc solid;padding-left:1ex\"><style>p{margin:0}</style><div>Old question</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On Mon, Dec 14, 2026, Me wrote:</div><blockquote class=\"gmail_quote\">Older words</blockquote></div></blockquote></div><br><div><br><div><br></div>--<br><div class=\"gmail_signature\"><div dir=\"ltr\">Alex Example<div>555-0100</div></div></div></div></div>"
        let s7 = await start("s7", [draft(to: "mark@example.com", subject: "Case s7", html: quoted, files: [pdf])]); await openDraft("Case s7"); await snapWriter("12-signature")
        let words = "\(await m.writer!.ask("document.getElementById('own').innerText") ?? "")"; check("the signature is above the fold", words.contains("Thanks,") && words.contains("Alex Example") && !words.contains("wrote:") && !words.contains("Old question"), words)
        check("the quote is folded", "\(await m.writer!.ask("document.getElementById('frame').hidden && !document.getElementById('fold').hidden") ?? "")" == "1"); check("a bare address gets its name beside it", m.writer!.shows("To") == "mark@example.com Mark Example", m.writer!.shows("To"))
        check("a file can be looked at", try Data(contentsOf: Model.carried(Data(pdf), "../plan.pdf")) == Data("%PDF-".utf8))
        press("esc"); await settle(); await sync(); check("looking changes nothing at Gmail", g.draftIDs()[s7[0].draft] == s7[0].message && m.store.unsavedLetters().isEmpty && m.windows.isEmpty)
        await openDraft("Case s7"); n = g.sent.count; press("cmd+return"); await wait("it goes") { g.sent.count == n + 1 }; await wait("its draft goes") { !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Case s7" } }
        let s7h = sentSince(n).first?.html?.text ?? "", at = ["Thanks,", "Alex Example", "wrote:", "Old question", "Older words"].map { s7h.range(of: $0)?.lowerBound }; check("it goes as shown, with the signature first", !at.contains(nil) && at.compactMap { $0 } == at.compactMap { $0 }.sorted() && s7h.components(separatedBy: "Alex Example").count == 2, s7h)
        check("with its file, and only once", sentSince(n).first?.files.first.map(\.raw) == pdf && !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Case s7" }, "files \(sentSince(n).first?.files.map { String(decoding: $0.raw, as: UTF8.self) } ?? []) sent \(g.sent.count - n) left \(g.draftIDs().values.filter { Mime(g.raw($0)!).header("Subject") == "Case s7" }.count)")
        // The connector carries the quote's pictures along but leaves the quote pointing at Gmail's own page
        do {
            let logo = Carried.picture(g.attachments["PIC"]!, type: "image/png", name: "logo.png"), photo = Carried.picture(g.attachments["PIC"]!, type: "image/png", name: "photo.png"), inline = [logo, photo].map { [UInt8]($0.part) }
            g.arrive(Data("From: Mark Example <mark@example.com>\r\nTo: Me <me@example.com>\r\nSubject: Case s22\r\nMIME-Version: 1.0\r\n".utf8) + Data(MessageBuilder.content(text: "See these", html: "<p>See these</p><img src=\"cid:\(photo.id)\"><img src=\"cid:\(logo.id)\">", inline: inline, files: [])), "s22"); await sync()
            let theirs = try m.store.body("me@example.com", "s22")!.attachments; func link(_ id: String) -> String { "<img src=\"https://mail.google.com/mail/?ui=2&amp;attid=0.\(theirs.first { $0.contentId == id }!.partId)&amp;th=s22&amp;view=fimg\">" }
            let page = "<div>Thanks Mark.</div><br><div class=\"gmail_quote\">On Tue, Dec 15, 2026, Mark Example wrote:<br><blockquote class=\"gmail_quote\"><p>See these</p>\(link(photo.id))\(link(logo.id))</blockquote></div>"
            let d = g.agent(draft(subject: "Re: Case s22", html: page, files: inline + [pdf]), thread: "s22"); await sync(); await openDraft("Re: Case s22")
            check("only the real file is listed", m.writer!.files.names == ["plan.pdf"] && m.writer!.files.inline.count == 2, "\(m.writer!.files.names)"); await snapWriter("19-quoted-pictures")
            let page2 = m.writer!; for i in [photo.id, logo.id] { check("the quote can show its picture", page2.files.picture(i) != nil && page2.letter.quoteHTML.contains("cid:" + i), page2.letter.quoteHTML) }
            m.setOpen(nil); await settle(); await sync(); check("looking changes nothing at Gmail", g.draftIDs()[d.draft] == d.message && m.store.unsavedLetters().isEmpty)
            await openDraft("Re: Case s22"); n = g.sent.count; press("cmd+return"); await wait("one press sends it") { g.sent.count == n + 1 }; await wait("its draft goes") { !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Re: Case s22" } }
            let went = g.sent.last!, html = Mime(went).html?.text ?? ""; check("the pictures go in the quote", Outgoing(went, allowed: ["me@example.com"]).files == ["plan.pdf"] && html.contains("cid:" + photo.id) && html.contains("cid:" + logo.id) && !html.contains("mail.google.com"), html)
            check("unchanged, with the file", Mime(went).files.map(\.raw) == inline + [pdf]); await settle(500)
        }
        // The same after another editor has dropped Gmail's marks, and with Alex's own words below the quote
        func opened(_ h: String) async -> String { let d = String(decoding: try! JSONSerialization.data(withJSONObject: ["mode": "edit", "id": "x", "html": h]), as: UTF8.self); return "\(await m.writer!.ask("(() => { const r = composeOpen(\(d)); return r.moved + '|' + document.getElementById('own').innerText + '|' + r.quoteText })()") ?? "")" }
        let bare = quoted.replacingOccurrences(of: #" class="[^"]*""#, with: "", options: .regularExpression)
        _ = await start("s12", [draft(subject: "Case s12", html: "<p>x</p>")]); await openDraft("Case s12"); let plainer = await opened(bare).components(separatedBy: "|"); check("a quote without Gmail's marks is still folded", plainer.count == 3 && plainer[0] == "true" && plainer[1].contains("Alex Example") && !plainer[1].contains("Old question") && plainer[2].hasPrefix("On Tue"), "\(plainer)")
        let below = await opened(bare.replacingOccurrences(of: "--<br>", with: "Please read this too.<br>")).components(separatedBy: "|"); check("words below a quote stay in view, where they were", below[0] == "false" && below[1].contains("Old question") && below[1].contains("Please read this too."), "\(below)"); m.setOpen(nil)
        // The editor goes where the newest message does, and is as tall as its words
        _ = await start("s13", [draft(subject: "Case s13", html: "<p>Short</p><p>Alex</p>")]); await openDraft("Case s13"); await settle(); let pane = w.thread.root, email = w.thread.web
        func box(_ v: NSView) -> NSRect { pane.layoutSubtreeIfNeeded(); let r = v.convert(v.bounds, to: pane); return pane.isFlipped ? NSRect(x: r.minX, y: pane.bounds.height - r.maxY, width: r.width, height: r.height) : r }
        let size = win.frame.size, low = box(m.writer!.root), lowMail = box(email); check("newest at the bottom: the draft is below the email", low.maxY <= lowMail.minY && low.minY < 20, "\(low) \(lowMail)")
        let fits = "\(await m.writer!.ask("document.documentElement.scrollHeight <= innerHeight") ?? "")"; check("a short draft leaves the room to the email", low.height < pane.bounds.height * 0.5 && fits == "1", "\(low.height) of \(pane.bounds.height)")
        await snapWriter("14-draft-bottom"); press("shift+o"); await settle(); let high = box(m.writer!.root), highMail = box(email)
        check("newest at the top: the draft is above the email", high.minY >= highMail.maxY && high.maxY <= box(w.thread.subject).minY && highMail.minY == 0, "\(high) \(highMail)"); check("moving it changes nothing else", m.writer!.untouched && abs(high.height - low.height) < 1); await snapWriter("15-draft-top")
        // Collapsed to one line, so the email has the room
        let d13 = m.writer!, sentBefore = g.sent.count; press("h"); await settle(); check("H collapses the draft to a line", d13.tucked && box(d13.root).height == 46 && box(email).height > highMail.height + 60, "\(box(d13.root)) \(box(email))"); check("which says who it's for and what it says", d13.strip!.says.contains("to Mark Example   Short Alex | "), d13.strip!.says); await snapWriter("17-collapsed-top")
        press("cmd+return"); await settle(); check("Send opens it instead of sending unseen", !d13.tucked && g.sent.count == sentBefore && m.open?.subject == "Case s13" && abs(box(d13.root).height - high.height) < 1, "\(box(d13.root))")
        press("h"); press("shift+o"); await settle(); check("it collapses at the bottom too", box(d13.root).height == 46 && box(d13.root).maxY <= box(email).minY); await snapWriter("18-collapsed-bottom"); press("shift+o")
        g.agent(draft(subject: "Case s13", html: "<p>Shorter</p><p>Alex</p>"), over: g.draftIDs().first { Mime(g.raw($0.value)!).header("Subject") == "Case s13" }!.key); await sync(); await wait("the new version is ready") { m.writer !== d13 && m.writer?.ready == true }
        check("an agent's new version stays collapsed", m.writer!.tucked && m.writer!.strip!.says.contains("Shorter") && m.writer!.untouched, m.writer!.strip!.says); press("return"); await settle(); check("return opens it to type in", !m.writer!.tucked && m.writer!.hasFocus(win.firstResponder)); m.run("foldDraft"); check("collapsing gives the keys back to the email", !m.writer!.hasFocus(win.firstResponder)); _ = m.writer!.strip!.accessibilityPerformPress(); check("a click opens it without taking the keys", !m.writer!.tucked && !m.writer!.hasFocus(win.firstResponder)); await settle()
        _ = await m.writer!.ask("(() => { composeFocus(); for (let i = 0; i < 4; i++) document.execCommand('insertParagraph'); return 1 })()"); await settle(); let more = box(m.writer!.root).height; check("it grows with the words", more > high.height + 40, "\(high.height) \(more)")
        _ = await m.writer!.ask("(() => { for (let i = 0; i < 80; i++) document.execCommand('insertParagraph'); return 1 })()"); await settle(); let full = box(m.writer!.root).height; let over = "\(await m.writer!.ask("document.documentElement.scrollHeight > innerHeight") ?? "")"; check("up to a point, then it scrolls", abs(full - pane.bounds.height * 0.6) < 2 && over == "1", "\(full) of \(pane.bounds.height)"); check("and the window keeps its size", win.frame.size == size, "\(size) \(win.frame.size)")
        m.setOpen(nil); await wait("long draft saved") { m.windows.isEmpty && m.leaving.isEmpty }; g.add(mail("s14", from: "Mark Example <mark@example.com>", to: "Me <me@example.com>", cc: nil, subject: "Case s14", text: "No draft here", minutesAgo: 20)); await sync(); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case s14" }); await settle(); press("r"); await wait("reply ready") { m.writer?.ready == true }; await settle()
        press("h"); await settle(); check("a reply collapses too", m.writer!.tucked && m.writer!.strip!.says.contains("to Mark Example") && box(m.writer!.root).height == 46, m.writer!.strip!.says); press("h"); await settle(); check("a new reply goes to the top too", box(m.writer!.root).minY >= box(email).maxY); await snapWriter("16-reply-top"); press("shift+o"); await settle(); check("and back to the bottom", box(m.writer!.root).maxY <= box(email).minY); press("esc"); await wait("reply closed") { m.writer == nil }; await settle(); check("the email has the whole pane again", box(email).minY == 0 && abs(box(email).maxY - (box(w.thread.subject).minY - 10)) < 1)
        // Send, and gone to another email before the app could look
        let s10 = await start("s10", [draft(subject: "Case s10", html: "<p>Hold on</p>")]); await openDraft("Case s10"); n = g.sent.count; press("cmd+return"); m.setOpen(nil); await settle(600); check("a draft left in the same instant isn't sent", g.sent.count == n && g.draftIDs()[s10[0].draft] == s10[0].message && m.windows.isEmpty)
        // An agent replaces a draft whose signature is about to move
        let s11 = await start("s11", [draft(subject: "Case s11", html: quoted)]); await openDraft("Case s11"); g.agent(draft(subject: "Case s11", html: "<p>Newer words</p>"), over: s11[0].draft); press("cmd+return"); await wait("the newer version shows") { m.drawn != s11[0].message && m.drawn != nil && m.drawn == m.review?.draft.message }
        check("the old one wasn't sent and no copy was made", g.sent.count == n && g.draftIDs().values.filter { Mime(g.raw($0)!).header("Subject") == "Case s11" }.count == 1)
        // Reply with a draft open starts a reply and leaves the draft alone
        let s8 = await start("s8", [draft(subject: "Case s8", html: "<style>p{color:red}</style><p>Styled</p>")]); await openDraft("Case s8"); check("a draft the editor can't show whole opens as a card", m.writer == nil && !bar.root.isHidden && bar.canSend && bar.text.stringValue.contains("mark@example.com")); await snap(w, out.appendingPathComponent("13-card.png")); m.run("trash"); await wait("the card's draft is deleted") { g.draftIDs()[s8[0].draft] == nil }
        let s9 = await start("s9", [draft(subject: "Case s9", html: "<p>Leave me</p>")]); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case s9" }); await wait("draft in the editor") { m.writer?.ready == true }; press("r"); check("R starts a reply", m.writer?.letter.kind == .reply); await wait("reply ready") { m.writer?.ready == true }; press("esc"); await wait("the draft is back") { m.writer?.untouched == true && m.writer?.ready == true }; check("the draft was left alone", g.draftIDs()[s9[0].draft] == s9[0].message)
        press("shift+d"); await wait("delete takes the draft and its editor") { m.writer == nil && g.draftIDs()[s9[0].draft] == nil }; check("the conversation stays", m.open?.subject == "Case s9"); press("z"); await wait("undo opens it again") { m.writer?.ready == true }; press("shift+d"); await settle()
        // Send and Done is offered only when there's something to archive
        _ = await start("s15", [draft(subject: "Case s15", html: "<p>Reply</p>")]); await openDraft("Case s15"); check("a reply to mail in the Inbox offers Send and Done", m.writer?.offersDone == true)
        g.modify(["s15"], add: [], remove: ["INBOX"]); await sync(); check("archived elsewhere, it goes away", m.open?.subject == "Case s15" && m.writer?.offersDone == false)
        g.modify(["s15"], add: ["INBOX"], remove: []); await sync(); check("and comes back with the mail", m.writer?.offersDone == true); m.run("trash"); await settle()
        g.agent(draft(subject: "Case s16", html: "<p>Brand new</p>")); await sync(); await openDraft("Case s16"); check("a new message has nothing to archive", m.writer?.offersDone == false); await snapWriter("19-new-draft"); n = g.sent.count; press("cmd+return"); await wait("it still sends") { g.sent.count == n + 1 }; await settle()
        g.agent(draft(subject: "Case s17", html: "<style>p{color:red}</style><p>Styled</p>")); await sync(); await openDraft("Case s17"); check("nor does a new one on a card", m.writer == nil && bar.canSend && !bar.offersDone); m.run("trash"); await settle()
        // Send and Done moves on to the next email, from the bar and from a reply
        _ = await start("s6", [draft(subject: "Case s6", html: "<p>Going</p>")]); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case s6" }); await wait("draft drawn in the inbox") { m.drawn != nil && m.drawn == m.review?.draft.message }
        var under = m.below(m.open!.key); n = g.sent.count; press("cmd+shift+return"); await wait("send and done opens the email below") { under != nil && m.open?.key == under }; await wait("it went and is done") { g.sent.count == n + 1 && !g.labelsOf("s6").contains("INBOX") }; await settle(); check("and Alex stays there", m.open?.key == under)
        m.setOpen(m.threads.first { $0.subject == "Case q1" }); await settle(); under = m.below(m.open!.key); n = g.sent.count; press("r"); await type("All done"); press("cmd+shift+return"); await wait("the reply went and is done") { g.sent.count == n + 1 && m.writer == nil && !g.labelsOf("q1").contains("INBOX") }
        await settle(); check("a reply sent and done opens the email below", under != nil && m.open?.key == under, "\(m.open?.subject ?? "list")")
        m.go(.inbox)
    }
}
