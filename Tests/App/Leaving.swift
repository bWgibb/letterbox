import AppKit
@testable import MailCore

/// Send takes the message off the screen at once. Gmail hears of it in the background, and nothing is lost if it says no.
extension Demo {
    static func leaves(_ g: FakeGmail, _ h: FakeHome, _ m: Model, _ w: WindowController) async throws {
        let e = m.engines["me@example.com"]!; m.savePause = 60; patience = 200; m.sounds = true; var heard: [Cue] = [], shown: [[String]] = []; m.onCue = { heard.append($0) }
        let list = m.onList; m.onList = { list(); shown.append(m.threads.map(\.subject)) }
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func sync() async { try? await e.syncOnce(); await settle(250) }
        func ask(_ t: String, draft d: Bool = false) { g.add(mail(t, from: "Mark Example <mark@example.com>", to: "Me <me@example.com>", subject: "Case " + t, text: "Question about \(t)", minutesAgo: 30)); if d { g.agent(draft(subject: "Case " + t, html: "<p>Hi Mark,</p><p>Yes.</p>"), thread: t) } }
        @Sendable nonisolated func sent(_ t: String) -> [Mime] { g.sent.map { Mime($0) }.filter { ($0.header("Subject") ?? "").hasSuffix("Case " + t) } }
        func type(_ x: Writer, _ s: String) async { await wait("editor ready") { x.ready }; _ = await x.ask("(composeFocus(), document.execCommand('insertText', false, '\(s) '))"); await settle(200) }
        func open(_ t: String) async { m.go(.drafts); m.setOpen(m.threads.first { $0.subject == "Case " + t }); await wait("\(t) is ready") { m.writer?.ready == true && m.drawn == m.review?.draft.message } }
        func reply(_ t: String, _ s: String) async -> Writer { m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case " + t }); await settle(150); press("r"); await wait("reply to \(t)") { m.writer?.ready == true }; let x = m.writer!; await type(x, s); return x }
        func block(_ p: String) -> Gate { let q = Gate(); g.arriving = { if $0.contains(p) { await q.wait() } }; return q }
        func free(_ q: Gate) { g.arriving = nil; q.open() }
        /// How long until the message is off the screen.
        func quick(_ what: String, _ k: String = "cmd+return", _ gone: () -> Bool) async { let t = ContinuousClock.now; press(k); while !gone(), t.duration(to: .now) < .seconds(5) { try? await Task.sleep(for: .milliseconds(2)) }; let d = t.duration(to: .now); print("     \(what) left after \(d.formatted(.units(allowed: [.milliseconds]))))"); check("\(what) leaves while Gmail hasn't answered", d < .milliseconds(500), "\(d)"); shown = [] }

        for t in ["l1", "l2", "l3", "l4", "l6", "l7"] { ask(t, draft: true) }; for t in ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8"] { ask(t) }; await sync()

        // A draft Alex changed. Saving it comes first, and that's where it used to wait.
        await open("l1"); await type(m.writer!, "More."); let count = m.draftCount; var q = block("POST drafts"); heard = []
        await quick("a changed draft") { m.writer?.letter.subject != "Case l1" && m.open?.subject != "Case l1" }
        check("the next draft is open", m.open?.key.draft != nil, m.open?.subject ?? "none"); check("the note says so", w.said == "Sending", w.said); check("no sound yet", heard.isEmpty && sent("l1").isEmpty); check("it's still on its way", m.going)
        await settle(); free(q); await wait("it's sent") { sent("l1").count == 1 && !heard.isEmpty }; check("one sound, and the note", heard == [.sent] && w.said == "Sent", "\(heard) \(w.said)"); await sync()
        check("with his words", sent("l1").first?.plain?.text.contains("More.") == true); check("its row never came back", !shown.contains { $0.contains("Case l1") }); check("and one draft fewer", m.draftCount == count - 1 && !m.going && m.windows.isEmpty, "\(m.draftCount)")

        // A reply. The conversation stays, and a second press does nothing.
        heard = []; _ = await reply("v1", "First reply."); q = block("POST messages/send"); await quick("a reply") { m.writer == nil }
        check("the conversation stays open", m.open?.subject == "Case v1" && m.review == nil); press("cmd+return"); press("cmd+shift+return"); await settle(); check("a second press does nothing", w.said == "Sending" && m.open?.subject == "Case v1" && m.writer == nil && m.review == nil, w.said)
        free(q); await wait("it's sent") { !heard.isEmpty }; await sync(); check("it went once", sent("v1").count == 1 && heard == [.sent], "\(sent("v1").count) \(heard)")

        // Send and Done, and the sound doesn't wait for the app to fetch mail
        heard = []; _ = await reply("v2", "Second."); q = block("POST messages/send"); await quick("a reply with Done", "cmd+shift+return") { m.writer == nil && m.open?.subject != "Case v2" }
        check("its email is off the list", !m.threads.contains { $0.subject == "Case v2" }); check("but still in the Inbox at Gmail", g.labelsOf("v2").contains("INBOX"))
        let after = Gate(), q2 = q; g.arriving = { if $0.contains("messages/send") { await q2.wait() } else if sent("v2").count == 1 { await after.wait() } }; q.open(); await wait("sound") { !heard.isEmpty }; check("the sound comes before the app fetches mail", heard == [.sent] && w.said.hasPrefix("Sent and done") && m.going == false, "\(heard) \(w.said)")
        free(after); await wait("archived") { !g.labelsOf("v2").contains("INBOX") }; await settle(); check("its row never came back", !shown.contains { $0.contains("Case v2") }); press("z"); await wait("undo") { m.threads.contains { $0.subject == "Case v2" } }; await sync(); check("Undo brings the email back", g.labelsOf("v2").contains("INBOX"))
        heard = []; await open("l2"); q = block("messages/send"); await quick("an unchanged draft") { m.open?.subject != "Case l2" }; let more = Gate(), q3 = q; g.arriving = { if $0.contains("messages/send") { await q3.wait() } else if sent("l2").count == 1 { await more.wait() } }; q.open(); await wait("sound") { !heard.isEmpty }; check("the same for one he didn't change", heard == [.sent] && w.said == "Sent" && !m.going, "\(heard) \(w.said)"); free(more); await wait("done") { !m.going }; await sync()

        // A new message
        heard = []; m.setOpen(nil); press("c"); var x = m.windows.last!; await type(x, "Hello."); x.set("To", "sam@example.com"); x.set("Subject", "Case n1"); q = block("POST messages/send")
        let t0 = ContinuousClock.now; _ = x.press("cmd+return"); while x.window?.isVisible == true, t0.duration(to: .now) < .seconds(5) { try? await Task.sleep(for: .milliseconds(2)) }; check("a new message's window goes at once", t0.duration(to: .now) < .milliseconds(500) && heard.isEmpty, "\(t0.duration(to: .now))")
        m.go(.drafts); await settle(); check("Drafts doesn't show it", !m.threads.contains { $0.subject == "Case n1" }); free(q); await wait("sent") { sent("n1").count == 1 && m.windows.isEmpty }; check("one sound", heard == [.sent], "\(heard)")

        // Gmail says no. Alex is still there, so the editor comes back with his words.
        heard = []; x = await reply("v3", "Third."); g.failPaths["messages/send"] = 400; press("cmd+return"); await wait("refused") { !heard.isEmpty }; await settle()
        check("the editor is back in its place", m.writer === x && !x.away && !x.detached && x.root.window === w.window && m.windows.isEmpty); check("it says why, twice", x.says.hasPrefix("Not sent") && w.said.hasPrefix("Not sent"), x.says + " | " + w.said); check("it leaves the keyboard alone", !x.hasFocus(w.window.firstResponder), String(describing: w.window.firstResponder)); check("the alert sound", heard == [.stopped], "\(heard)")
        g.failPaths = [:]; heard = []; await type(x, "Again."); press("cmd+return"); await wait("sent") { !heard.isEmpty }; await sync(); check("pressing again sends it, once", sent("v3").count == 1 && sent("v3")[0].plain?.text.contains("Third.") == true && sent("v3")[0].plain?.text.contains("Again.") == true && !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject")?.hasSuffix("Case v3") == true })

        // Alex has moved on, and is writing something else
        heard = []; _ = await reply("v4", "Fourth."); q = block("POST messages/send"); g.failPaths["messages/send"] = 400; press("cmd+shift+return"); await settle(); let other = await reply("v5", "Fifth."); free(q); await wait("refused") { !heard.isEmpty }; await wait("saved") { m.windows.isEmpty && m.closing.isEmpty }; await sync()
        check("what he's writing now stays", m.writer === other && m.open?.subject == "Case v5"); check("the email is back on the list", m.threads.contains { $0.subject == "Case v4" } && m.clearing.isEmpty && g.labelsOf("v4").contains("INBOX")); check("he's told where it is", heard == [.stopped] && w.said.hasPrefix("Not sent") && w.said.contains("Drafts"), w.said); check("and it is there", g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Fourth.") == true } && sent("v4").isEmpty)
        g.failPaths = [:]; press("cmd+return"); await wait("sent") { sent("v5").count == 1 && !m.going }

        heard = []; await open("l3"); await type(m.writer!, "Kept."); g.failPaths["messages/send"] = 400; press("cmd+return"); await wait("refused") { !heard.isEmpty }; await wait("saved") { m.windows.isEmpty && m.closing.isEmpty }; await sync(); m.go(.drafts); check("a refused draft is back in Drafts", m.threads.filter { $0.subject == "Case l3" }.count == 1 && sent("l3").isEmpty); g.failPaths = [:]
        await open("l3"); check("with his words", await (m.writer!.ask("document.getElementById('own').textContent") as? String)?.contains("Kept.") == true)

        heard = []; m.setOpen(nil); press("c"); x = m.windows.last!; await type(x, "Hello again."); x.set("To", "sam@example.com"); x.set("Subject", "Case n2"); g.failPaths["messages/send"] = 400; _ = x.press("cmd+return"); await wait("refused") { !heard.isEmpty }; await settle()
        check("a refused new message comes back in its window", x.window?.isVisible == true && !x.away && x.says.hasPrefix("Not sent"), x.says); g.failPaths = [:]; heard = []; _ = x.press("cmd+return"); await wait("sent") { sent("n2").count == 1 && m.windows.isEmpty }; check("and goes the next time", heard == [.sent], "\(heard)")

        // No connection
        heard = []; await open("l4"); await type(m.writer!, "Offline."); g.offline = true; press("cmd+return"); await wait("no connection") { !heard.isEmpty }; await wait("kept") { m.windows.isEmpty && m.closing.isEmpty }; check("without a connection he's told it didn't go", w.said.hasPrefix("Not sent") && w.said.contains("saved on this Mac"), w.said); check("and the words are on the Mac", m.store.unsavedLetters().count == 1)
        g.offline = false; await sync(); await sync(); check("they reach Gmail as a draft, and nothing goes by itself", sent("l4").isEmpty && g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Offline.") == true })

        // Scheduling
        heard = []; await open("l6"); await type(m.writer!, "Later."); press("cmd+opt+return"); await wait("the time picker opens") { TimePicker.current != nil }; q = block("POST drafts"); TimePicker.current!.type("mon 8am"); TimePicker.current!.choose(keep: false); await settle(300)
        check("a scheduled one leaves at once too", m.open?.subject != "Case l6" && w.said == "Scheduling" && heard.isEmpty, "\(m.open?.subject ?? "none") \(w.said)"); check("and off the list", !m.threads.contains { $0.subject == "Case l6" }); free(q); await wait("scheduled") { heard == [.scheduled] && w.scheduledPlace.shown }; check("Alex hears when", w.said.hasPrefix("Scheduled for"), w.said); m.go(.scheduled); check("it's in Scheduled", m.threads.contains { $0.subject == "Case l6" })
        heard = []; await open("l7"); await type(m.writer!, "Later too."); press("cmd+opt+return"); await wait("the time picker opens") { TimePicker.current != nil }; h.says = (400, #"{"error":"time"}"#); TimePicker.current!.type("mon 8am"); TimePicker.current!.choose(keep: false); await wait("turned down") { !heard.isEmpty }; h.says = nil; await wait("saved") { m.windows.isEmpty && m.closing.isEmpty }; await sync(); m.go(.drafts); check("one the server turns down is in Drafts", heard == [.stopped] && m.threads.filter { $0.subject == "Case l7" }.count == 1, "\(heard) \(w.said)")

        // Quitting
        heard = []; _ = await reply("v6", "Sixth."); q = block("POST messages/send"); press("cmd+return"); await settle(200); var answer: Bool?; let quitting = Task { answer = await m.quit() }; await settle(); check("quitting waits for a message on its way", answer == nil && sent("v6").isEmpty); free(q); await quitting.value; check("and goes on once it's sent", answer == true && sent("v6").count == 1)
        await wait("quiet") { !m.going }; _ = await reply("v7", "Seventh."); q = block("POST messages/send"); g.failPaths["messages/send"] = 400; press("cmd+return"); await settle(200); let second = Task { answer = await m.quit() }; await settle(200); free(q); await second.value; check("it doesn't quit when the message didn't go", answer == false && m.writer?.says.hasPrefix("Not sent") == true, m.writer?.says ?? "none"); g.failPaths = [:]; press("esc"); await wait("closed") { m.windows.isEmpty && m.closing.isEmpty && m.writer?.letter.kind != .reply }; m.setOpen(nil); await settle(); check("the reply is kept as a draft", g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains("Seventh.") == true } && sent("v7").isEmpty)
        _ = await reply("v8", "Eighth."); q = block("POST messages/send"); press("cmd+return"); await settle(200); let was = m.confirm; var asked = 0; m.confirm = { _, _, _ in asked += 1; return false }; check("without an answer it asks", await m.quit(patience: 0.2) == false && asked == 1); m.confirm = was; free(q); await wait("sent") { sent("v8").count == 1 && !m.going }; check("nothing is left over", m.windows.isEmpty && m.clearing.isEmpty && m.leaving.isEmpty && m.store.outbox().isEmpty)
    }
}
