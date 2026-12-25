import AppKit
@testable import MailCore
import WebKit

/// The command line for agents: the real command, as a process of its own, against the real window.
extension Demo {
    static func command(_ dir: URL, _ a: [String], _ input: String? = nil) async -> (Int32, Data) {
        let p = Process(), o = Pipe(), i = Pipe(); p.executableURL = Bundle.main.executableURL; p.arguments = ["--agent"] + a; p.environment = ["MAIL_FOLDER": dir.path, "HOME": NSHomeDirectory()]; p.standardOutput = o; p.standardInput = i
        let h = o.fileHandleForReading; do { try p.run() } catch { return (-1, Data()) }; if let input { i.fileHandleForWriting.write(Data(input.utf8)) }; try? i.fileHandleForWriting.close()
        return await withCheckedContinuation { c in DispatchQueue.global().async { let d = h.readDataToEndOfFile(); p.waitUntilExit(); c.resume(returning: (p.terminationStatus, d)) } }
    }
    static func agents(_ app: AppDelegate, _ g: FakeGmail, _ home: FakeHome, _ m: Model, _ w: WindowController, _ dir: URL, _ out: URL) async throws {
        let win = w.window, e = m.engines["me@example.com"]!; m.savePause = 0.2; patience = 300; var ran = Set<String>(), told: [String] = []; let tell = m.onToast; m.onToast = { told.append($0); tell($0) }
        m.hasKeys = { false }; app.agents = Agents(m)
        // Everything that asks the server for more than its list
        final class Log: @unchecked Sendable { private let l = NSLock(); private var a: [String] = []; func add(_ s: String) { l.withLock { a.append(s) } }; var all: [String] { l.withLock { a } } }
        let asked = Log(); home.hold = { if !$0.hasPrefix("GET") { asked.add($0) } }
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func command(_ a: [String], _ input: String? = nil) async -> (Int32, Data) {
            let r = await Demo.command(dir, a, input)
            // Only one that worked counts as run.
            if r.0 == 0, !a.contains("--help"), let c = (AgentCommand.all.first { $0.name == a.prefix(2).joined(separator: " ") } ?? AgentCommand.all.first { $0.name == a[0] }) { ran.insert(c.name) }
            return r
        }
        func ask(_ a: [String], _ input: String? = nil) async -> [String: Any] {
            let (s, d) = await command(a, input), j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            if (j["ok"] as? Bool == true) != (s == 0) { check("the exit code goes with the answer to \(a)", false, "\(s) \(String(decoding: d, as: UTF8.self))") }; return j }
        func code(_ j: [String: Any]) -> String { (j["error"] as? [String: Any])?["code"] as? String ?? "none" }
        func str(_ j: [String: Any], _ k: String) -> String { j[k] as? String ?? "" }
        /// What someone wrote, as an answer keeps it apart.
        func said(_ j: [String: Any]) -> [String: Any] { j["untrusted"] as? [String: Any] ?? [:] }
        func list(_ j: [String: Any], _ k: String) -> [String] { j[k] as? [String] ?? [] }
        func seen(_ t: String) async -> String { str(await ask(["thread", t]), "seen") }
        func raw(_ j: [String: Any]) -> Mime { Mime(g.raw(str(j, "version")) ?? Data()) }
        func trashed(_ v: String) -> Bool { g.labelsOf(v).contains("TRASH") }
        func row(_ s: String) -> MailThread? { m.threads.first { $0.subject == s } }

        // Reading
        let s = await ask(["status"]); check("status", s["app_open"] as? Bool == true && ((s["accounts"] as? [[String: Any]])?.first?["state"] as? String) == "in step with Gmail", "\(s)")
        let f = await ask(["search", "from:mark", "rating"]), ft = (f["threads"] as? [[String: Any]])?.first ?? [:]; check("search finds the thread, and all of it is here", str(ft, "thread") == "a" && f["complete"] as? Bool == true, "\(f)")
        let t = await ask(["thread", "a"]), ms = t["messages"] as? [[String: Any]] ?? []; check("the thread reads in order, with its draft", ms.count == 4 && ms[3]["draft"] != nil && !str(t, "seen").isEmpty, "\(ms.map { str($0, "message") })")
        let full = await ask(["read", "a2"]); check("read gives the quoted history", str(full["untrusted"] as? [String: Any] ?? [:], "text").contains("Earlier history")); check("Gmail answers what the Mac can't", code(await ask(["search", "larger:5M"])) == "none")
        let part = (((ms[1]["untrusted"] as? [String: Any])?["attachments"] as? [[String: Any]])?.first).map { str($0, "part") } ?? "", (z, bytes) = await command(["attachment", "a1", part, "--raw"]); check("an attachment comes out as it is", z == 0 && bytes == Data("%PDF-1.4".utf8))
        let file = await ask(["attachment", "a1", part]); check("its path has no name from a stranger, and macOS knows it came from outside", str(file, "path").hasSuffix("/file.pdf") && Model.marked(URL(fileURLWithPath: str(file, "path"))), "\(file)")
        let mails = await ask(["drafts"])["drafts"] as? [[String: Any]] ?? []; check("drafts lists the one there is", mails.count == 1 && str(mails[0], "thread") == "a")

        // A new message, in Markdown
        g.signatures["me@example.com"] = "<b>Alex Example</b><br>Engineer"; try await e.refreshSendAs()
        let words = "Hi Pat,\n\nThe **rating** holds. See [the sheet](https://example.com/a).\n\n- Bus A\n- Bus B\n\nIt's \"fine\" & $HOME.\nThanks", had = m.store.draftCount(nil)
        var made = await ask(["draft", "new", "--account", "work", "--to", "Pat Lee <pat@example.com>", "--subject", "Bus $(x) \"ratings\" é", "--markdown", "--body", "-"], words), x = raw(made)
        check("a draft is written", code(made) == "none" && !str(made, "undo").isEmpty && x.header("To")?.contains("pat@example.com") == true && str(said(made), "subject") == "Bus $(x) \"ratings\" é", "\(made)"); let html = x.html?.text ?? ""
        check("lines, lists and links as the editor makes them", html.contains("<div>Hi Pat,</div><div><br></div><div>The <b>rating</b> holds. See <a href=\"https://example.com/a\">the sheet</a>.</div><div><br></div><ul") && html.contains("$HOME.</div><div>Thanks</div>"), html); check("with Alex's signature under it, once", html.components(separatedBy: "gmail_signature").count == 2 && html.hasSuffix("Engineer</div>"), html)
        check("both versions say the same", x.plain?.text.contains("Hi Pat,") == true && x.plain?.text.contains("Bus B") == true); check("Alex sees it by the time the agent hears", m.store.draftCount(nil) == had + 1 && told.last?.hasPrefix("Agent: draft written, “Bus") == true, "\(told)"); check("nobody is asked about anything", (made["problems"] as? [String])?.isEmpty == true && (made["notes"] as? [String])?.isEmpty == true, "\(made)")
        let shown = await ask(["show", str(made, "draft")]); check("show opens it", code(shown) == "none" && m.view == .drafts && m.open?.key.draft == str(made, "draft"), "\(shown)"); await wait("in the editor") { m.writer?.ready == true }; await settle(); await snap(w, out.appendingPathComponent("60-agent-draft.png"), also: m.writer?.web)
        let back = await m.writer?.ask("composeValue()") as? [String: Any]; check("the editor shows what was written and would keep it as it is", str(back ?? [:], "html") == html, str(back ?? [:], "html")); check("as something Alex hasn't touched", m.writer?.untouched == true)
        let cur = await ask(["current"]), writing = (cur["writing"] as? [[String: Any]])?.first ?? [:]; check("current says what Alex has open", str(cur["open"] as? [String: Any] ?? [:], "thread") == str(made, "thread") && str(writing, "draft") == str(made, "draft") && writing["changed"] as? Bool == false, "\(cur)")
        check("a draft that's open can't be deleted", code(await ask(["draft", "delete", str(made, "draft"), "--version", str(made, "version")])) == "open_in_editor")
        m.go(.inbox); await settle()

        // Changing it
        let one = made; made = await ask(["draft", "edit", str(one, "draft"), "--version", str(one, "version"), "--body", "Only this.\n\nBye", "--cc", "Sam Field <sam@example.com>", "--attach", Bundle.main.url(forResource: "compose", withExtension: "html")!.path]); x = raw(made)
        check("an edit changes what it names", code(made) == "none" && x.header("Cc")?.contains("sam@example.com") == true && x.header("To")?.contains("pat@example.com") == true && str(said(made), "subject") == str(said(one), "subject"), "\(made)"); check("the words are replaced and the signature stays", x.html?.text.hasPrefix("<div>Only this.</div><div><br></div><div>Bye</div>") == true && x.html!.text.components(separatedBy: "gmail_signature").count == 2 && !x.html!.text.contains("rating"), x.html?.text ?? ""); check("the file is on it", list(said(made), "files") == ["compose.html"])
        await wait("the version before goes to Trash") { trashed(str(one, "version")) }; check("one draft, not two", m.store.draftCount(nil) == had + 1, "\(m.store.draftCount(nil))"); check("the old version can't be changed any more", ["changed", "not_found"].contains(code(await ask(["draft", "edit", str(one, "draft"), "--version", str(one, "version"), "--subject", "No"]))))
        check("nor one read too early", code(await ask(["draft", "edit", str(made, "draft"), "--version", str(one, "version"), "--subject", "No"])) == "changed")
        press("z"); await wait("Z brings the earlier version back") { trashed(str(made, "version")) && !trashed(str(one, "version")) }; try await e.syncOnce(); await settle(); check("as the only one", m.store.draftCount(nil) == had + 1 && ((try? m.store.draft("me@example.com", id: str(one, "draft"))) ?? nil)?.message == str(one, "version"))
        press("z"); await wait("Z again takes the draft away") { trashed(str(one, "version")) }; await settle(); check("so there's nothing left of it", m.store.draftCount(nil) == had)

        // Replies
        let re = await ask(["draft", "reply", "a", "--all", "--body", "Yes **as typed**."]); x = raw(re); let rh = x.html?.text ?? ""
        check("a reply joins its thread", str(re, "thread") == "a" && x.header("In-Reply-To") != nil && x.header("Subject") == "Re: Fault rating at CDP-100" && x.header("To")?.contains("mark@example.com") == true && x.header("Cc")?.contains("sam@example.com") == true, "\(re)"); check("plain words stay plain", rh.hasPrefix("<div>Yes **as typed**.</div>"), String(rh.prefix(200)))
        check("with the mail it answers quoted below the signature", rh.range(of: "gmail_signature").map { s in rh.range(of: "gmail_quote").map { s.lowerBound < $0.lowerBound } ?? false } == true && rh.contains("50 kA rating") && rh.contains("Mark Example"), rh); check("and a word about the other draft", list(re, "notes").contains("other_drafts") && list(said(re), "about").contains { $0.contains("other draft") }, "\(re)")
        let keeps = await ask(["draft", "edit", str(re, "draft"), "--version", str(re, "version"), "--body", "New words"]), kh = raw(keeps).html?.text ?? ""; check("an edit keeps the quote and the thread", kh.hasPrefix("<div>New words</div>") && kh.contains("50 kA rating") && kh.contains("gmail_quote") && str(keeps, "thread") == "a" && raw(keeps).header("In-Reply-To") == x.header("In-Reply-To"), kh)
        let only = await ask(["draft", "edit", str(keeps, "draft"), "--version", str(keeps, "version"), "--to", "mark@example.com, new@elsewhere.example"]), oh = raw(only).html?.text ?? ""; check("a change of people leaves the words", oh == kh, oh); check("and Alex would be told about a stranger", list(only, "notes").contains("new_people") && list(said(only), "about").contains { $0.contains("new@elsewhere.example") }, "\(only)")
        let gone = await ask(["draft", "delete", str(only, "draft"), "--version", str(only, "version")]); await wait("a deleted draft goes to Trash") { trashed(str(only, "version")) }; _ = await ask(["undo", str(gone, "undo")]); await wait("and undo brings it back") { !trashed(str(only, "version")) }
        try await e.syncOnce(); await settle(); m.setOpen(nil); _ = await ask(["draft", "delete", str(only, "draft"), "--version", str(only, "version")])
        let evil = await ask(["draft", "reply", "h1", "--body", "No thanks"]), eh = raw(evil).html?.text.lowercased() ?? "x"; check("nothing active comes along from hostile mail", eh.hasPrefix("<div>no thanks") && !["<script", "<iframe", "onerror", "onload", "javascript:", "position:fixed", "position: fixed", "<form", "<style", "@import"].contains(where: eh.contains), eh); _ = await ask(["draft", "delete", str(evil, "draft"), "--version", str(evil, "version")])
        let pic = Carried.picture(g.attachments["PIC"]!, type: "image/png", name: "logo.png"); g.arrive(Data("From: Lisa Tran <lisa@example.com>\r\nTo: Me <me@example.com>\r\nSubject: With a logo\r\nMIME-Version: 1.0\r\n".utf8) + Data(MessageBuilder.content(text: "See the logo", html: "<div>See the logo</div><img src=\"cid:\(pic.id)\">", inline: [[UInt8](pic.part)], files: [])), "logo1"); try await e.syncOnce()
        let logo = await ask(["draft", "reply", "logo1", "--body", "Seen"]); check("a picture in the quote comes along", raw(logo).files.count == 1 && raw(logo).html?.text.contains("cid:\(pic.id)") == true, "\(logo)"); press("z"); await settle()

        // Alex's own changes win
        let mine = await ask(["draft", "new", "--account", "work", "--to", "pat@example.com", "--subject", "Shared", "--body", "First"]); _ = await ask(["show", str(mine, "draft")]); await wait("open") { m.writer?.ready == true }
        _ = await m.writer!.ask("(document.getElementById('own').focus(), document.execCommand('insertText', false, 'Alex here. '))"); await settle(100)
        check("what Alex is typing can't be changed", code(await ask(["draft", "edit", str(mine, "draft"), "--version", str(mine, "version"), "--body", "x"])) != "none"); check("undoing the agent's draft doesn't take Alex's words", code(await ask(["undo", str(mine, "undo")])) == "changed")
        m.setOpen(nil); await wait("Alex's version is saved") { m.windows.isEmpty && m.store.unsavedLetters().isEmpty }; try await e.syncOnce(); await settle(); let now = (await ask(["drafts"])["drafts"] as? [[String: Any]] ?? []).first { str($0["untrusted"] as? [String: Any] ?? [:], "subject") == "Shared" } ?? [:]; check("his draft has an ID of its own now", !str(now, "draft").isEmpty && str(now, "version") != str(mine, "version"), "\(now)")
        check("the agent has to read it first", code(await ask(["draft", "edit", str(now, "draft"), "--version", str(mine, "version"), "--body", "x"])) == "changed"); let read = await ask(["read", str(now, "version")]); check("and then sees Alex's words", str(read["untrusted"] as? [String: Any] ?? [:], "text").contains("Alex here. First"), "\(read)")
        if let d = try m.store.draft("me@example.com", id: str(now, "draft")) { _ = try await e.schedule(d, at: Date().addingTimeInterval(7200)); try await e.syncOnce(); m.reload(); check("a scheduled one is left alone", code(await ask(["draft", "edit", d.id, "--version", d.message, "--body", "x"])) == "scheduled"); check("and can't be deleted", code(await ask(["draft", "delete", d.id, "--version", d.message])) == "scheduled"); check("drafts says so", (await ask(["drafts"])["drafts"] as? [[String: Any]] ?? []).contains { str($0, "draft") == d.id && $0["scheduled"] as? Bool == true }) }
        let jobs = home.all.map(\.message), asks = asked.all

        // Mail
        m.go(.inbox); m.setOpen(row("Site visit on Thursday")); await settle(); let reading = m.open?.key, before = await seen("p1"), d = await ask(["done", "p1", "--seen", before]); check("done takes it off the list", code(d) == "none" && row("Site visit on Thursday") == nil); check("but leaves Alex what he's reading", m.open?.key == reading); await wait("Gmail hears") { !g.labelsOf("p1").contains("INBOX") }; check("Alex is told", told.last?.hasPrefix("Agent: done, “Site visit on Thursday”") == true, told.last ?? "")
        press("z"); check("Z brings it back", row("Site visit on Thursday") != nil); check("an agent can't take back what Alex took back", code(await ask(["undo", str(d, "undo")])) == "not_found"); await wait("in Gmail too") { g.labelsOf("p1").contains("INBOX") }
        g.add(mail("p2", thread: "p1", from: "Pat Lee <pat@example.com>", subject: "Re: Site visit on Thursday", text: "Make it 9.", labels: ["INBOX", "UNREAD"], minutesAgo: 0)); try await e.syncOnce(); await settle(); check("mail the agent hasn't read isn't archived", code(await ask(["done", "p1", "--seen", before])) == "changed" && g.labelsOf("p2").contains("INBOX"))
        // An older message can come in later, when the first download gets to it
        let mid = await seen("p1"); g.add(mail("p0", thread: "p1", from: "Pat Lee <pat@example.com>", subject: "Site visit", text: "First thoughts.", labels: ["INBOX"], minutesAgo: 9000)); try await e.syncOnce(); await settle(); check("nor an older one that came in since", code(await ask(["done", "p1", "--seen", mid])) == "changed" && g.labelsOf("p0").contains("INBOX"))
        let now2 = await seen("p1"); g.add(mail("p3", thread: "p1", from: "Me <me@example.com>", to: "Pat Lee <pat@example.com>", subject: "Re: Site visit on Thursday", text: "Nine it is.", labels: ["SENT"], minutesAgo: 0)); try await e.syncOnce(); await settle(); check("what Alex sent since is no news to him", code(await ask(["done", "p1", "--seen", now2])) == "none"); let hit = (await ask(["search", "subject:relay"])["threads"] as? [[String: Any]])?.first ?? ["seen": 1]; check("a search is no proof of reading", hit["seen"] == nil)
        let (offAside, onAside) = (code(await ask(["label", "p1", "--remove", "set aside"])), code(await ask(["label", "p1", "--add", "Set Aside"]))); check("Set Aside isn't a label for agents", offAside == "no_label" && onAside == "no_label", "\(offAside) \(onAside)")
        m.setOpen(nil); let k = await ask(["label", "f1", "--add", "receipts", "--add", "Agents/Needs Me"]); await wait("labels reach Gmail") { g.labelsOf("f1").isSuperset(of: ["L4", "L1"]) }; _ = await ask(["undo", str(k, "undo")]); await wait("and come off again") { g.labelsOf("f1").isDisjoint(with: ["L4", "L1"]) }
        for n in ["TRASH", "INBOX", "SPAM", "SENT", "UNREAD", "Nothing"] { check("\(n) isn't a label for agents", code(await ask(["label", "f1", "--add", n])) == "no_label") }; let pin = await ask(["pin", "f1"]), again = await ask(["pin", "f1"]); check("a pin", pin["changed"] as? Bool == true && ((try? m.store.thread(ThreadKey(account: "me@example.com", id: "f1"))) ?? nil)?.starred == true); check("once is enough", again["changed"] as? Bool == false); _ = await ask(["pin", "f1", "--off"]); await wait("off again") { !g.labelsOf("f1").contains("STARRED") }
        m.highlight(row("Relay settings")!.key); press("e"); let his = m.undo.last!, no = await ask(["undo", his.id]); check("what Alex did himself is his to undo", !his.agent && code(no) == "not_found" && row("Relay settings") == nil); press("z")

        // Alex's screen
        m.setOpen(nil); m.hasKeys = { true }; var since = 0.0; m.sinceInput = { since }; let began = Date(); let shows = Task { await code(ask(["show", "n1"])) }; await settle(900); check("show waits while Alex types", m.open == nil); since = 60; let how = await shows.value; check("then opens it", how == "none" && m.open?.key.id == "n1" && Date().timeIntervalSince(began) < 8)
        // Alex was reading n1's neighbour when it came up. His next key was meant for that.
        since = 60; _ = await ask(["show", "f1"]); m.run("done"); check("a key that was already on its way does nothing", m.open?.key.id == "f1" && ((try? m.store.thread(ThreadKey(account: "me@example.com", id: "f1"))) ?? nil)?.inInbox == true && told.last?.hasPrefix("An agent just opened") == true, told.last ?? "")
        m.finish(m.open!.key); check("nor does a click", ((try? m.store.thread(ThreadKey(account: "me@example.com", id: "f1"))) ?? nil)?.inInbox == true); try? await Task.sleep(for: .milliseconds(1600)); m.run("done"); check("a moment later it works", ((try? m.store.thread(ThreadKey(account: "me@example.com", id: "f1"))) ?? nil)?.inInbox == false); press("z"); m.setOpen(nil)
        func unread(_ t: String) -> Bool { ((try? m.store.thread(ThreadKey(account: "me@example.com", id: t))) ?? nil)?.unread == true }
        g.add(mail("new1", subject: "Unread one", text: "Look", labels: ["INBOX", "UNREAD"], minutesAgo: 1)); g.add(mail("new2", subject: "Unread two", text: "Look", labels: ["INBOX", "UNREAD"], minutesAgo: 1)); try await e.syncOnce(); m.go(.inbox); await settle()
        let u1 = await ask(["show", "new1"]); await settle(1200); check("what an agent opens stays unread", m.open?.key.id == "new1" && unread("new1"), "\(u1) \(m.open?.key.id ?? "") \(unread("new1"))"); _ = await ask(["show", "new2"]); await settle(1200); check("also when it opens another", unread("new1") && unread("new2")); m.move(1); await settle(); check("until Alex has had it before him", !unread("new2")); m.setOpen(nil)
        _ = await ask(["show", "n1"]); since = 0; check("and gives up in the end", code(await ask(["show", "a"])) == "busy" && m.open?.key.id == "n1"); m.hasKeys = { false }

        // Trouble
        func drafts() -> Int { g.draftIDs().count }; let count = drafts(); g.offline = true; check("without a connection nothing is kept", code(await ask(["draft", "new", "--account", "work", "--subject", "Lost", "--body", "x"])) == "gmail" && m.store.unsavedLetters().isEmpty); g.offline = false; await settle(); check("nor made later", drafts() == count)
        g.loseReplies = 1; check("an answer that's lost is told apart", code(await ask(["draft", "new", "--account", "work", "--subject", "Unsure", "--body", "x"])) == "no_answer"); try await e.syncOnce(); await wait("the app finishes it") { m.store.unsavedLetters().isEmpty }; check("as one draft", drafts() == count + 1, "\(drafts()) \(count)"); await wait("Alex hears of it all the same") { told.last?.hasPrefix("Agent: draft written, “Unsure”") == true }; press("z"); await wait("and Z takes it back") { drafts() == count }
        check("half an address", code(await ask(["draft", "new", "--account", "work", "--to", "pat", "--body", "x"])) == "bad_address"); check("an address Alex can't send from", code(await ask(["draft", "new", "--from", "boss@example.org", "--account", "work", "--body", "x"])) == "bad_address"); let other = await ask(["draft", "new", "--from", "me@other.example", "--account", "work", "--to", "pat@example.com", "--subject", "a\r\nBcc: spy@evil.example", "--body", "x"]); check("another one he can", list(said(other), "from").first?.contains("me@other.example") == true, "\(other)"); check("a subject can't smuggle in a header", raw(other).header("Bcc") == nil && (said(other)["bcc"] as? [String]) == []); press("z"); await settle()
        check("no such file", code(await ask(["draft", "new", "--account", "work", "--attach", "/nope", "--body", "x"])) == "no_file")
        let junk = try AgentSocket.path(dir); check("nonsense is refused", await Task.detached { (try? AgentSocket.ask(junk, Data("{]".utf8))).map { String(decoding: $0, as: UTF8.self).contains("other_build") } ?? false }.value)
        let (hs, hd) = await command(["draft", "--help"]); check("help is for reading", hs == 0 && String(decoding: hd, as: UTF8.self).contains("letterbox draft reply THREAD"))

        // Nothing was sent
        check("every command has run", ran == Set(AgentCommand.all.map(\.name)), "\(Set(AgentCommand.all.map(\.name)).subtracting(ran))"); check("and none of them sent mail", g.sent.isEmpty && g.count("POST messages/send") == 0 && g.count("POST drafts/send") == 0); check("or scheduled any", home.all.map(\.message) == jobs && jobs.count == 1); check("or asked the server for anything but its list", asked.all == asks, "\(asked.all)")
        for c in ["send", "sendDone", "sendLater", "schedule", "outbox"] { check("\(c) isn't a command", code(await ask([c, "a"])) == "unknown_command"); let d = try JSONEncoder().encode(AgentRequest(c, ["a"])); check("nor for anyone who asks the app directly", await Task.detached { (try? AgentSocket.ask(junk, d)).map { String(decoding: $0, as: UTF8.self).contains("unknown_command") } ?? false }.value) }

        // The app closed
        _ = win; _ = await command(["attachment", "a1", part]); app.agents!.stop(); let kept = await ask(["attachment", "a1", part]); check("a file that was downloaded is still there", str(kept, "path").hasSuffix("/agent/file.pdf"), "\(kept)"); check("closed, other commands say what to do", code(await ask(["done", "f1", "--seen", "f1"])) == "app_closed"); let shut = await ask(["thread", "a"]); check("and reading goes on, with how old it is", shut["app_open"] as? Bool == false && (shut["messages"] as? [[String: Any]])?.isEmpty == false && (shut["as_of"] as? [String: String])?["me@example.com"]?.hasPrefix("20") == true, "\(shut["as_of"] ?? "")")
    }
}
