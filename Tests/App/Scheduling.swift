import AppKit
@testable import MailCore
import WebKit

/// Send Later, in the real window, against a made-up the server. `trouble` is the second half, which runs beside the first in an app of its own.
extension Demo {
    static func scheduling(_ g: FakeGmail, _ h: FakeHome, _ m: Model, _ w: WindowController, _ out: URL, trouble: Bool = false) async throws {
        let win = w.window, e = m.engines["me@example.com"]!, bar = w.thread.review; m.savePause = 0.2
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func sync() async { try? await e.refreshLater(); try? await e.syncOnce(); await settle(250) }
        @discardableResult func start(_ t: String, html: String = "<p>Hi Mark,</p><p>Monday works.</p><p>Alex</p>") async -> (draft: String, message: String) {
            g.add(mail(t, from: "Mark Example <mark@example.com>", to: "Me <me@example.com>", subject: "Case " + t, text: "Question about \(t)", minutesAgo: 30)); let d = g.agent(draft(subject: "Case " + t, html: html), thread: t); await sync(); return d }
        func open(_ t: String, _ v: MailView = .drafts) async { m.go(v); m.setOpen(m.threads.first { $0.subject == "Case " + t }); await wait("\(t) is on screen in \(v)") { m.drawn != nil && m.drawn == m.review?.draft.message } }
        func rows(_ v: MailView) -> [String] { m.go(v); return m.threads.map(\.subject) }
        func picker(_ how: String = "cmd+opt+return") async { if !how.isEmpty { press(how) }; await wait("the time picker opens") { TimePicker.current != nil } }
        func pick(_ t: String, keep: Bool = false) async { await picker(); TimePicker.current?.type(t); TimePicker.current?.choose(keep: keep) }
        /// How the list shows this email: its names, as read aloud, and the time on the right.
        func line(_ t: String) -> String { w.list.refresh(); return (0..<w.list.table.numberOfRows).compactMap { w.list.table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? ThreadRow }.map(\.says).first { $0.contains("Case \(t).") } ?? "" }
        func tag() async -> String { await w.thread.ask("[...document.querySelectorAll('.tag')].map(t => t.parentNode.innerText).join('|')") as? String ?? "" }
        func job(_ t: String) -> LaterJob? { h.all.first { $0.subject == "Case " + t && $0.state != .cancelled } }
        func shot(_ n: String) async { await settle(); await snap(w, out.appendingPathComponent(n + ".png"), also: m.writer?.web) }
        func shotPicker(_ n: String) { guard let v = win.childWindows?.first?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { check("a picture of the picker", false); return }; v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(n + ".png")) }

        if !trouble {
        // Choosing a time
        check("nothing scheduled, so no place for it", !w.scheduledPlace.shown); await start("l1"); await open("l1"); check("a draft opens in the editor", m.writer?.untouched == true); await shot("50-editor")
        await picker(); check("it offers times with their days", TimePicker.current!.says.contains("Tomorrow morning ") && TimePicker.current!.says.contains("8:00 AM") && TimePicker.current!.says.contains("Choose a date..."), TimePicker.current!.says); shotPicker("51-picker")
        TimePicker.current!.type("mon 8am"); check("a typed time is spelled out", TimePicker.current!.says.hasPrefix("Send Mon ") && TimePicker.current!.says.contains("8:00 AM"), TimePicker.current!.says); shotPicker("52-picker-typed")
        TimePicker.current!.type("soonish"); check("it doesn't guess", TimePicker.current!.says.contains("Try mon 8am"), TimePicker.current!.says); TimePicker.current!.choose(keep: false); check("and Return does nothing", TimePicker.current != nil && h.all.isEmpty)
        TimePicker.current!.close(); check("closing schedules nothing", TimePicker.current == nil && h.all.isEmpty)
        await pick("mon 8am"); await wait("The server has it") { job("l1")?.state == .scheduled }; await wait("Alex is told") { w.said.hasPrefix("Scheduled for Mon ") }; await settle()
        check("it's out of Drafts and in Scheduled", !rows(.drafts).contains("Case l1") && rows(.scheduled) == ["Case l1"]); await wait("and out of the Inbox") { !g.labelsOf("l1").contains("INBOX") }; check("Alex can bring it back", w.said.contains("brings the email back"), w.said); _ = rows(.all); check("elsewhere it says Scheduled and when", line("l1").hasPrefix("Scheduled, Mark Example. Case l1.") && line("l1").hasSuffix(When.due(job("l1")!.date)), line("l1")); await shot("53a-scheduled-all"); m.go(.scheduled); check("which now has a place", w.scheduledPlace == ("Scheduled", 1, true), "\(w.scheduledPlace)"); check("the list says how the server is", m.laterNote == "The server answered just now", m.laterNote); await shot("53-scheduled-list")

        // The scheduled message itself
        await open("l1", .scheduled); check("it shows as it will go, not to type in", m.writer == nil && !bar.root.isHidden); check("with when, and who holds it", bar.says.hasPrefix("Sends Mon ") && bar.says.contains("this Mac can be closed"), bar.says); check("and what Alex can do", bar.offers == ["Delete draft", "Cancel and edit", "Change time", "Send now"], "\(bar.offers)"); await shot("54-scheduled-open")
        press("cmd+opt+return"); await picker(""); TimePicker.current!.type("tue 9am"); TimePicker.current!.choose(keep: false); await wait("the new time shows") { bar.says.hasPrefix("Sends Tue ") }; check("one job, not two", h.all.count == 1); check("and it stays on screen", m.open?.subject == "Case l1")
        g.modify(["l1"], add: ["UNREAD", "INBOX"], remove: []); m.go(.inbox); await sync(); m.setOpen(m.threads.first { $0.subject == "Case l1" }); await wait("the conversation shows it too") { bar.says.hasPrefix("Sends Tue ") && !bar.root.isHidden }; check("not as something to type in", m.writer == nil)
        check("back in the Inbox it says Scheduled, not Draft", line("l1").contains("Scheduled, Mark Example. Case l1.") && line("l1").hasSuffix(When.due(job("l1")!.date)), line("l1")); await wait("and so does the message") { let t = await tag(); return t.hasPrefix("SCHEDULED") && t.hasSuffix("for " + When.due(job("l1")!.date)) }; await shot("54a-scheduled-inbox"); m.setLayout(.split); await shot("54b-scheduled-split"); m.setLayout(.full); await settle()
        let l1 = m.open!.key, next = m.below(l1); await pick("wed 9am"); await wait("a new time clears it too") { !g.labelsOf("l1").contains("INBOX") && !m.threads.contains { $0.key == l1 } }; await settle(); check("and the email below is open", m.open?.key == next && w.said.hasPrefix("Scheduled for Wed "), w.said); m.run("undo"); await wait("Z brings it back") { g.labelsOf("l1").contains("INBOX") }; check("still scheduled", job("l1")?.state == .scheduled)
        await open("l1", .scheduled); press("d"); await wait("D cancels and opens the editor") { m.writer?.ready == true }; check("The server has let go", h.all.allSatisfy { $0.state == .cancelled }); check("it's a draft again", m.store.laterJobs().isEmpty && m.store.draftCount(nil) == 2); _ = rows(.all); check("and says so", line("l1").hasPrefix("Draft, Mark Example."), line("l1"))
        m.go(.drafts); await settle(); check("and the place has gone", !w.scheduledPlace.shown)

        // On time
        await open("l1"); await pick("in 2 hours"); await wait("scheduled again") { job("l1")?.state == .scheduled }; await settle(); var n = g.sent.count; let raw = m.store.laterJobs()[0].message
        try await h.due(); await sync(); check("it goes once", g.sent.count == n + 1 && bodyOf(g.sent.last!) == bodyOf(g.raw(raw)!)); check("Alex is told", w.said.hasPrefix("Sent as scheduled"), w.said); check("and it leaves both lists", rows(.scheduled).isEmpty && !rows(.drafts).contains("Case l1") && !w.scheduledPlace.shown); check("the email stays out of the Inbox", !g.labelsOf("l1").contains("INBOX"))

        // From the Inbox, and kept there
        await start("l2"); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case l2" }); await wait("draft in the inbox") { m.drawn != nil && m.drawn == m.review?.draft.message }; await picker(); check("he can keep it there", TimePicker.current!.says.contains("Schedule and Keep in Inbox"), TimePicker.current!.says); shotPicker("52a-picker-keep"); TimePicker.current!.type("mon 8am"); let under = m.below(m.open!.key); TimePicker.current!.choose(keep: false)
        await wait("archived") { !g.labelsOf("l2").contains("INBOX") }; check("but only once the server had it", job("l2")?.state == .scheduled); check("and the email below is open", m.open?.key == under)
        await start("l2k"); await open("l2k"); await pick("mon 8am", keep: true); await wait("l2k scheduled") { job("l2k")?.state == .scheduled }; await settle(500); check("kept, it stays in the Inbox", g.labelsOf("l2k").contains("INBOX") && rows(.inbox).contains("Case l2k")); check("and nothing is there to bring back", w.said.hasPrefix("Scheduled for Mon ") && !w.said.contains("brings"), w.said); check("marked as scheduled", line("l2k").hasPrefix("Scheduled, Mark Example."), line("l2k")); check("cancelled", await m.unschedule(m.store.laterJobs().first { $0.subject == "Case l2k" }!)); await sync()
        // Set Aside is a list to clear too
        await start("l2s"); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Case l2s" }); await settle(); m.setOpen(nil); m.highlight(m.threads.first { $0.subject == "Case l2s" }!.key); m.run("setAside"); await wait("l2s is set aside") { !g.labelsOf("l2s").contains("INBOX") }; await sync(); await open("l2s", .setAside); await picker(); check("there it offers to keep it there", TimePicker.current!.says.contains("Schedule and Keep in Set Aside"), TimePicker.current!.says); TimePicker.current!.type("mon 8am"); TimePicker.current!.choose(keep: false); await wait("l2s scheduled") { job("l2s")?.state == .scheduled }; await settle(); check("or clears it", !rows(.setAside).contains("Case l2s")); check("cancelled", await m.unschedule(m.store.laterJobs().first { $0.subject == "Case l2s" }!)); await sync()

        // Words typed first, then scheduled
        await start("l3"); await open("l3"); _ = await m.writer!.ask("(() => { composeFocus(); document.execCommand('insertText', false, 'Typed first. '); return 1 })()"); await settle(); await pick("mon 8am"); await wait("the edited version is scheduled") { job("l3")?.state == .scheduled && !m.writers.contains { $0.letter.subject == "Case l3" } }; await settle()
        check("with the words in it", job("l3").map { Mime(g.raw($0.message)!).plain?.text.contains("Typed first.") == true } == true); check("no draft left beside it", !rows(.drafts).contains("Case l3") && rows(.scheduled).filter { $0 == "Case l3" }.count == 1, "\(m.threads.map(\.subject))")

        // Send now, and delete
        await open("l3", .scheduled); n = g.sent.count; press("cmd+return"); await wait("Send now sends it") { g.sent.count == n + 1 }; await settle(500); check("and the server won't", job("l3") == nil); try await h.due(); check("l2 goes on its own", g.sent.count == n + 2); await sync()
        await start("l4"); await open("l4"); await pick("mon 8am"); await wait("l4 scheduled") { job("l4")?.state == .scheduled }; await settle(); await open("l4", .scheduled); h.offline = true; m.run("trash"); await settle(); check("no delete while the server can't be told", m.store.laterJobs().count == 1 && w.said.hasPrefix("Not cancelled"), w.said)
        n = g.sent.count; press("cmd+return"); await settle(600); check("nor Send now", g.sent.count == n && w.said.hasPrefix("Not cancelled"), w.said); h.offline = false; await open("l4", .scheduled); m.run("trash"); await wait("deleted") { !g.draftIDs().values.contains { Mime(g.raw($0)!).header("Subject") == "Case l4" } }; check("and cancelled", job("l4") == nil)

        return }

        var n = 0
        // The server can't take it
        await start("l5"); await open("l5"); h.offline = true; await pick("mon 8am"); await wait("Alex is told at once") { w.said.hasPrefix("Not scheduled. The server can't be reached") }; await settle(); check("the draft stays in Drafts", rows(.drafts).contains("Case l5") && m.store.laterJobs().isEmpty); h.offline = false
        await open("l5"); h.lose = 1; h.offAfter = true; await pick("mon 8am"); await wait("no answer") { w.said.contains("isn't known yet whether this is scheduled") }; await settle(); await open("l5", .scheduled); check("it says it isn't known", bar.says.hasPrefix("Not known yet") , bar.says); await shot("55-asking"); h.offline = false; h.offAfter = false; await sync(); check("then it's known", bar.says.hasPrefix("Sends Mon "), bar.says)

        // Not sent: it has to be plain the next time Alex looks
        let d5 = m.review!.draft; g.agent(draft(subject: "Case l5", html: "<p>Newer words</p>"), over: d5.id); try await h.due(); await sync(); m.setOpen(nil); m.go(.inbox); await settle(); check("the sidebar says so in every view", w.scheduledPlace == ("Not sent", 1, true), "\(w.scheduledPlace)"); await shot("56-not-sent-inbox"); _ = rows(.all); check("and so does its row", line("l5").hasPrefix("Not sent, "), line("l5"))
        press("g h"); check("G then H goes there", m.view == .scheduled && m.threads.map(\.subject) == ["Case l5"]); await shot("57-not-sent-list"); await open("l5", .scheduled); check("and the message says why", bar.says.hasPrefix("Not sent. It was due") && bar.says.contains("changed after you scheduled it"), bar.says); await shot("58-not-sent-open")
        n = g.sent.count; press("cmd+return"); await wait("Send now sends the newer version") { g.sent.count == n + 1 }; check("which is what went", Mime(g.sent.last!).plain?.text.contains("Newer words") == true); await settle(500); check("and the warning has gone", !w.scheduledPlace.shown || m.view == .scheduled && w.scheduledPlace.count == 0, "\(w.scheduledPlace)")
        for (why, detail, words) in [("late", "off", "The server was off"), ("late", "offline", "couldn't reach Gmail"), ("late", "signin", "sign-in had ended"), ("refused", "400 invalid", "Gmail refused it (400 invalid)")] {
            let j = LaterJob(id: "x", draft: "d", message: "m", thread: "", subject: "", to: "", due: 1_790_000_000, state: .held, why: why, detail: detail), t = j.words(nil, newer: false); check("\(why) \(detail) in words", t.title.hasPrefix("Not sent") && t.more.contains(words) && t.bad, t.more) }

        // It isn't known whether it went
        await start("l6", html: "<style>p{color:red}</style><p>Styled</p>"); await open("l6"); check("a card offers Send later too", m.writer == nil && bar.offers.contains("Send later"), "\(bar.offers)"); await pick("mon 8am"); await wait("l6 scheduled") { job("l6")?.state == .scheduled }; await settle(); h.set(job("l6")!.id, .unknown); await sync(); await open("l6", .scheduled)
        check("only looking settles it", bar.says.hasPrefix("Not known whether this went") && bar.offers == ["It didn't go", "It went"], "\(bar.says) \(bar.offers)"); await shot("59-unknown"); n = g.sent.count; press("cmd+return"); await settle(); check("it can't be sent again", g.sent.count == n); m.settleLater(m.review!.later!, went: true); await wait("settled") { m.store.laterJobs().isEmpty }

        // A draft that's gone has no row, so it shows in the Outbox
        let l7 = await start("l7"); await open("l7"); await pick("mon 8am"); await wait("l7 scheduled") { job("l7")?.state == .scheduled }; await settle(); g.modify([l7.message], add: ["TRASH"], remove: []); try await h.due(); await sync(); check("a deleted draft's message is kept", m.store.laterStrays().map(\.subject) == ["Case l7"]); _ = await m.unschedule(m.store.laterStrays()[0]); check("until Alex has seen it", m.store.laterStrays().isEmpty)

        // A new message in its own window
        m.setOpen(nil); press("c"); await wait("a new window") { m.windows.last?.ready == true }; let x = m.windows.last!; x.set("To", "sam@example.com"); x.set("Subject", "Case new"); _ = await x.ask("(() => { composeFocus(); document.execCommand('insertText', false, 'Hello Sam'); return 1 })()"); await settle()
        check("its window takes the shortcut", x.press("cmd+opt+return")); await wait("the picker opens over it") { TimePicker.current != nil }; TimePicker.current!.type("dec 24 noon"); let set = TimePicker.current!.says; TimePicker.current!.choose(keep: false); await wait("new message scheduled") { job("new")?.state == .scheduled }; await wait("its window closes") { m.windows.isEmpty }
        check("as chosen", set.contains("12:00 PM") && rows(.scheduled) == ["Case new"], "\(set) \(m.threads.map(\.subject))"); check("nothing was sent by it", !g.sent.contains { Mime($0).header("Subject") == "Case new" })
        // Holding the key down, or pressing twice, makes one job
        await start("l8"); await open("l8"); await picker(); TimePicker.current!.type("mon 8am"); let p = TimePicker.current!; p.choose(keep: false); p.choose(keep: false); await wait("l8 scheduled") { job("l8")?.state == .scheduled }; await settle(500); check("pressing twice makes one job", h.all.filter { $0.subject == "Case l8" }.count == 1)

        // Choosing a day and time with the mouse, or typing into the clock. Real events, as Alex's would arrive
        func inside<V: NSView>(_ t: V.Type, _ v: NSView) -> [V] { (v as? V).map { [$0] } ?? v.subviews.flatMap { inside(t, $0) } }
        func panel() -> NSWindow { win.childWindows!.first! }
        func click(_ v: NSView, _ p: NSPoint) { let at = v.convert(p, to: nil), x = v.window!
            func e(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: x.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
            NSApp.postEvent(e(.leftMouseUp), atStart: true); x.sendEvent(e(.leftMouseDown)) }
        func key(_ c: String, _ code: UInt16) { for t in [NSEvent.EventType.keyDown, .keyUp] { win.childWindows?.first?.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.childWindows?.first?.windowNumber ?? 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!) } }
        func foot() -> String { String(TimePicker.current!.says.components(separatedBy: " / ")[1]) }
        func button(_ t: String) -> NSButton? { inside(NSButton.self, panel().contentView!).first { $0.title.hasPrefix(t + "  ") } }
        func calendar() async { await picker(); for _ in 0..<4 { key("\u{F701}", 125) }; check("Choose a date can't be scheduled yet", button("Schedule")?.isEnabled == false); key("\r", 36); await settle(100); check("it shows the calendar", pickers().allSatisfy { !$0.isHidden }) }
        func pickers() -> [NSDatePicker] { inside(NSDatePicker.self, panel().contentView!) }
        await start("l9"); await open("l9"); await calendar(); shotPicker("5a-picker-calendar")
        check("it starts at 8 tomorrow", foot().hasSuffix(", 8:00 AM") && button("Schedule")?.isEnabled == true, foot())
        let first = foot(); panel().makeFirstResponder(pickers()[0]); key("\u{F703}", 124); await settle(100); check("the arrow keys change the day, and it shows", foot() != first && foot() == "Sends " + When.due(Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!)!), foot()); panel().makeFirstResponder(pickers()[1])
        key("1", 18); key("0", 29); key("\t", 48); check("the time typed is the one shown", foot().hasSuffix(", 10:00 AM"), foot()); shotPicker("5b-picker-clock")
        key("3", 20); key("\r", 36); check("a digit the clock kept back is shown before it counts", foot().hasSuffix(", 10:03 AM") && job("l9") == nil, foot()); let shown = foot()
        if let b = button("Schedule") { click(b, NSPoint(x: b.bounds.midX, y: b.bounds.midY)) } else { check("there's a Schedule button", false) }
        await wait("a click on Schedule schedules it") { job("l9")?.state == .scheduled }; check("for the time shown", shown == "Sends " + When.due(job("l9")!.date), shown)
    }
}
