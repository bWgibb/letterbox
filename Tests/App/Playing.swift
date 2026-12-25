import AppKit
import SwiftUI
@testable import MailCore

/// Two made-up mailboxes and a made-up the server, so Alex can try the app by hand. Nothing here reaches the network.
/// Mail sent to either address arrives there. Anything else is taken and goes nowhere.
final class PlayMail: Transport, @unchecked Sendable {
    static let work = "work@example.com", home = "home@example.com"
    let boxes: [String: FakeGmail], homes: [FakeHome]
    private let l = NSLock(); private var _refuse = false, made = 0
    /// Gmail says no to the next message.
    var refuse: Bool { get { l.withLock { _refuse } } set { l.withLock { _refuse = newValue } } }
    var offline = false { didSet { boxes.values.forEach { $0.offline = offline }; homes.forEach { $0.offline = offline } } }
    /// How long Gmail takes over a message, about as in real life.
    var pause = 0.9
    init() {
        let a = FakeGmail(), b = FakeGmail(); a.email = Self.work; b.email = Self.home; a.aliases = [(Self.work, "Alex Tester", true)]; b.aliases = [(Self.home, "Alex Tester", true)]
        a.signatures = [Self.work: "<div>Alex Tester<div>Example Engineering, 555-0100</div></div>"]; boxes = [Self.work: a, Self.home: b]; homes = [FakeHome(a), FakeHome(b)]
    }
    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let who = (r.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: ""); guard let g = boxes[who] else { throw URLError(.notConnectedToInternet) }
        var r = r; r.setValue("Bearer test", forHTTPHeaderField: "Authorization"); let sends = r.url!.path.hasSuffix("/messages/send")
        if sends { try? await Task.sleep(for: .seconds(pause)); if !offline, refuse { refuse = false; return (Data(#"{"error":{"status":"INVALID_ARGUMENT","message":"Made up for testing"}}"#.utf8), HTTPURLResponse(url: r.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!) } }
        let a = try await g.send(r); if sends, a.1.statusCode == 200, let raw = g.sent.last { deliver(raw, from: who) }; return a
    }
    func deliver(_ raw: Data, from who: String) {
        let to = ["To", "Cc", "Bcc"].compactMap { Mime.head(raw).header($0)?.lowercased() }.joined(separator: ",")
        for (a, g) in boxes where to.contains(a) { let id = l.withLock { made += 1; return "in\(made)" }; g.arrive(Data("Received: by example\r\n".utf8) + raw, id, labels: ["INBOX", "UNREAD"]) }
    }
    /// The server sends what has come due, or everything.
    func due(all: Bool = false) async { if !offline { for (h, who) in zip(homes, [Self.work, Self.home]) { let g = boxes[who]!, n = g.sent.count; try? await h.due(by: all ? nil : Int64(Date().timeIntervalSince1970)); g.sent.dropFirst(n).forEach { deliver($0, from: who) } } } }
    func news() {
        let n = l.withLock { made += 1; return made }, all = [("Mark Example <mark@example.com>", "Quick question about the panel", "Is the spare breaker in MCC-2 still free? I'd like to use it for the sump pump."), ("Dana Cole <dana@example.com>", "Lunch on Friday?", "The new place by the river has a table at noon. Shall I take it?"), ("Priya Nair <priya@example.com>", "Updated cable schedule", "I corrected the lengths for feeders 3 and 4. Nothing else changed.")], x = all[n % all.count]
        boxes[Self.work]!.add(mail("new\(n)", from: x.0, to: Self.work, subject: x.1, text: x.2, labels: ["INBOX", "UNREAD"], minutesAgo: 0))
    }

    @MainActor func fill() {
        let a = boxes[Self.work]!, b = boxes[Self.home]!, h = 60.0, day = 1440.0, me = "Alex Tester <\(Self.work)>", mine = "Alex Tester <\(Self.home)>", pdf = Self.pdf("Made-up drawing E-101")
        a.attachments = ["PDF": pdf, "CSV": Data("Breaker,Frame,Trip\nB1,400,250\nB2,225,150\n".utf8)]
        let drawing = ("E-101 Single Line.pdf", "application/pdf", "PDF", String?.none), list = ("Breaker list.csv", "text/csv", "CSV", String?.none)
        // A conversation with a draft waiting
        a.add(mail("a0", thread: "a", from: me, to: "Mark Example <mark@example.com>", subject: "Fault rating at CDP-100", text: "Hi Mark,\n\nThe study is under way. I'll send the first results this week.\n\nAlex", labels: ["SENT"], minutesAgo: 3 * day))
        a.add(mail("a1", thread: "a", from: "Mark Example <mark@example.com>", to: me, subject: "Re: Fault rating at CDP-100", text: "Thanks. The latest drawing is attached.\n\nMark", minutesAgo: 2 * day, files: [drawing]))
        a.add(mail("a2", thread: "a", from: "Mark Example <mark@example.com>", to: me, cc: "Sam Field <sam@example.com>", subject: "Re: Fault rating at CDP-100", html: "<p>Good morning,</p><p>Can you confirm that the <b>50 kA rating</b> at CDP-100 is high enough? We have to order by Friday.</p><p>Thanks,<br>Mark</p>", text: nil, labels: ["INBOX", "UNREAD"], minutesAgo: 25))
        a.age = 5; a.agent(Demo.draft(from: me, to: "Mark Example <mark@example.com>", extra: "Cc: Sam Field <sam@example.com>\r\n", subject: "Re: Fault rating at CDP-100", html: "<p>Hi Mark,</p><p>Yes, 50 kA is enough. The highest fault level we found there is 38 kA.</p><p>Alex</p>"), thread: "a")
        // A long one
        for (i, t) in ["Can we move the shutdown to the 14th?", "The 14th works for us if the crane is free.", "The crane is booked until the 15th. How about the 16th?", "The 16th is fine. I'll tell the operators.", "Confirmed for the 16th at 7:00. Please bring your lockout tags."].enumerated() { let who = ["Priya Nair <priya@example.com>", "Sam Field <sam@example.com>"][i % 2]; a.add(mail("s\(i)", thread: "s", from: who, to: me, cc: i % 2 == 0 ? "Sam Field <sam@example.com>" : "Priya Nair <priya@example.com>", subject: (i == 0 ? "" : "Re: ") + "Shutdown date", text: "Hi all,\n\n\(t)\n\n\(who.prefix { $0 != " " })", labels: i == 4 ? ["INBOX", "UNREAD"] : ["INBOX"], minutesAgo: (10 - Double(i) * 2) * h)) }
        let single: [(String, String, String, [String], Double, [(String, String, String, String?)])] = [
            ("Priya Nair <priya@example.com>", "Relay settings for review", "The proposed settings are attached. Let me know whether the pickup on feeder 2 looks right.\n\nPriya", ["UNREAD", "STARRED"], 2 * h, [drawing, list]),
            ("Dana Cole <dana@example.com>", "Site visit on Thursday", "We can meet at the main gate at 8:00. Hard hat and boots are required.\n\nDana", ["UNREAD"], 4 * h, []),
            ("Utility Desk <utility@example.com>", "Your fault data request", "We have your request. The usual time for an answer is ten working days.", ["L1"], 7 * h, []),
            ("Sam Field <sam@example.com>", "Photos of the nameplates", "I took these this morning. The one for T-2 is hard to read, so I wrote it down: 750 kVA, 5.75 %.\n\nSam", [], day + 2 * h, []),
            ("Accounts <accounts@example.com>", "Invoice 1042 has been paid", "Payment for invoice 1042 went out today. No reply is needed.", ["L3"], day + 5 * h, []),
            ("Lisa Tran <lisa@example.com>", "Can you quote a coordination study?", "Hi Alex,\n\nWe have a small plant with one transformer and about 20 breakers. Could you send a price?\n\nLisa", ["UNREAD"], day + 6 * h, [drawing]),
            ("Pat Lee <pat@example.com>", "Minutes from Monday", "Three actions for you:\n\n1. Confirm the cable sizes\n2. Send the label template\n3. Book the next call\n\nPat", [], 3 * day, []),
            ("Dana Cole <dana@example.com>", "Old labels in the warehouse", "Can these be thrown out? They're from before the upgrade.", [], 5 * day, []),
            ("Pat Lee <pat@example.com>", "Parking at the new office", "Use the north lot. The south one is closed until spring.", [], 9 * day, []),
            ("Sam Field <sam@example.com>", "Spare fuses", "There are six left on the shelf. Do we need more?", [], 40 * day, [])]
        for (i, x) in single.enumerated() { a.add(mail("w\(i)", from: x.0, to: me, subject: x.1, text: x.2, labels: ["INBOX"] + x.3, minutesAgo: x.4, files: x.5)) }
        a.add(mail("d1", from: "Industry Digest <news@example.com>", to: me, subject: "Weekly digest", html: "<body style='background:#eef2f7'><table width=600 align=center style='background:#fff'><tr><td style='background:#12355b;color:#fff;padding:24px;font-size:22px'>Weekly digest</td></tr><tr><td style='padding:20px;color:#333'>Three made-up stories from this week.<br><br>New arc flash guidance is out for comment.</td></tr></table></body>", text: nil, minutesAgo: 2 * day + h))
        for i in 0..<12 { a.add(mail("z\(i)", from: "Pat Lee <pat@example.com>", to: me, subject: "Daily report \(12 - i)", text: "Nothing unusual on site today.", labels: [], minutesAgo: Double(i + 1) * day)) }
        // Drafts to send, schedule or delete
        for (i, x) in [("Test: send this to yourself", Self.work, "It should arrive in this inbox a moment after you send it."), ("Test: send this to your other account", Self.home, "It should arrive in Test Home."), ("Test: schedule this one", "Dana Cole <dana@example.com>", "Press Send later and pick a time. Scheduled then appears in the sidebar."), ("Test: a spare draft", "Priya Nair <priya@example.com>", "Do what you like with this one.")].enumerated() { a.age = Double(10 + i); a.agent(Demo.draft(from: me, to: x.1, subject: x.0, html: "<p>Hi,</p><p>\(x.2)</p><p>Alex</p>")) }
        a.age = 0
        for (i, x) in [("Dana Cole <dana@example.com>", "Dinner on Saturday", "We're eating at six. Bring nothing but yourselves.", ["UNREAD"], 3 * h), ("City Library <library@example.com>", "Two books are due next week", "You can renew them once online.", [], day), ("Hockey League <league@example.com>", "New ice times", "Practice moves to 5:30 on Tuesdays, from January.", ["UNREAD"], 2 * day)].enumerated() { b.add(mail("h\(i)", from: x.0, to: mine, subject: x.1, text: x.2, labels: ["INBOX"] + x.3, minutesAgo: x.4)) }
    }
    private static func pdf(_ s: String) -> Data {
        let d = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 612, height: 396); guard let c = CGContext(consumer: CGDataConsumer(data: d)!, mediaBox: &box, nil) else { return Data() }
        c.beginPDFPage(nil); let was = NSGraphicsContext.current; NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 28)]).draw(at: NSPoint(x: 60, y: 300)); NSBezierPath(rect: NSRect(x: 60, y: 80, width: 490, height: 180)).stroke()
        NSGraphicsContext.current = was; c.endPDFPage(); c.closePDF(); return d as Data
    }
}

/// The app Alex opens to try things: "Letterbox Test". It starts with the same mail each time.
@MainActor final class Play: NSObject, NSMenuItemValidation {
    static var current: Play?
    static var wanted: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".play") == true }
    let mail = PlayMail(), model: Model
    init(_ app: AppDelegate, folder: URL, later: Bool = true) throws {
        try? FileManager.default.removeItem(at: folder); mail.fill()   // what the last run left
        let t = mail; model = try Model(folder: folder, transport: t, known: [AccountInfo(email: PlayMail.work, name: "Test Work", client: ""), AccountInfo(email: PlayMail.home, name: "Test Home", client: "")], later: later ? FakeHome.url : nil) { FakeTokens(name: $0) }
        super.init()
        model.makeLimiter = { RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity) }; model.postExit = { _ in 200 }
        for a in [PlayMail.work, PlayMail.home] { try model.addAccount(a) }; app.start(model)
        let i = NSMenuItem(), menu = NSMenu(title: "Test"); i.submenu = menu; NSApp.mainMenu?.addItem(i)
        for (s, a) in [("New Mail Arrives", #selector(news)), ("Send Scheduled Mail Now", #selector(due)), ("Refuse the Next Send", #selector(refuse)), ("No Connection", #selector(offline))] { let x = NSMenuItem(title: s, action: a, keyEquivalent: ""); x.target = self; menu.addItem(x) }
    }
    func sync() async { for e in model.engines.values { try? await e.refreshLater(); try? await e.syncOnce() } }
    @objc func news() { mail.news(); Task { await sync() } }
    @objc func due() { Task { await mail.due(all: true); await sync() } }
    @objc func refuse() { mail.refuse.toggle() }
    @objc func offline() { mail.offline.toggle(); model.setActive(true) }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.state = i.action == #selector(refuse) && mail.refuse || i.action == #selector(offline) && mail.offline ? .on : .off; return true }

    static func open(_ app: AppDelegate) {
        NSApp.setActivationPolicy(.regular); UserDefaults.standard.register(defaults: ["layout": "split", "listWidth": 420.0, "newestFirst": true])
        do {
            let p = try Play(app, folder: FileManager.default.temporaryDirectory.appendingPathComponent("letterbox-play")), s = Sounds(), w = app.main.window; current = p; p.model.onCue = { s.play($0) }
            w.title = "Letterbox Test"; w.titleVisibility = .visible; NSApp.dockTile.badgeLabel = "TEST"; w.setFrameAutosaveName("main"); if !w.setFrameUsingName("main") { w.center() }
            w.makeKeyAndOrderFront(nil); NSApp.activate()
            Task { while true { try? await Task.sleep(for: .seconds(5)); await p.mail.due() } }
        } catch { let a = NSAlert(); a.messageText = "Letterbox Test can't open"; a.informativeText = "\(error)"; a.runModal(); NSApp.terminate(nil) }
    }
}
extension Demo {
    /// The test app itself, before Alex gets it.
    static func playing(_ app: AppDelegate, _ out: URL) async throws {
        patience = 200; let p = try Play(app, folder: FileManager.default.temporaryDirectory.appendingPathComponent("letterbox-play-check-" + UUID().uuidString.prefix(8))), m = p.model, w = app.main!; p.mail.pause = 0.1; m.sounds = true; var heard: [Cue] = []; m.onCue = { heard.append($0) }
        m.setLayout(.split); w.window.setFrame(NSRect(x: -4000, y: 0, width: 1320, height: 860), display: true); w.window.orderBack(nil)
        func inbox(_ a: String) -> [String] { m.go(.inbox); return m.threads.filter { $0.key.account == a }.map(\.subject) }
        func open(_ s: String) async { m.setOpen(nil); m.go(.drafts); m.setOpen(m.threads.first { $0.subject == s }); await wait("\(s) is ready") { m.writer?.ready == true && m.drawn == m.review?.draft.message } }
        await wait("both mailboxes load") { inbox(PlayMail.work).count == 13 && inbox(PlayMail.home).count == 3 }; await wait("the drafts too") { m.draftCount == 5 }
        m.setOpen(m.threads.first { $0.subject == "Relay settings for review" }); try? await Task.sleep(for: .milliseconds(600)); await snap(w, out.appendingPathComponent("90-play.png"))
        await open("Test: send this to yourself"); m.writer!.send(done: false); await wait("sent") { heard == [.sent] }; await p.sync(); await wait("it arrives") { inbox(PlayMail.work).contains("Test: send this to yourself") }; heard = []
        await open("Test: send this to your other account"); p.mail.refuse = true; m.writer!.send(done: false); await wait("refused once") { heard == [.stopped] }; heard = []; await open("Test: send this to your other account"); m.writer!.send(done: false); await wait("then taken") { heard == [.sent] }; await p.sync(); await wait("it arrives there") { inbox(PlayMail.home).contains("Test: send this to your other account") }; heard = []
        await open("Test: schedule this one"); _ = w.press("cmd+opt+return"); await wait("the time picker opens") { TimePicker.current != nil }; TimePicker.current!.type("mon 8am"); TimePicker.current!.choose(keep: false); await wait("scheduled") { heard == [.scheduled] && w.scheduledPlace.shown }
        await p.mail.due(); check("nothing goes before its time", p.mail.boxes[PlayMail.work]!.sent.count == 2); await p.mail.due(all: true); await p.sync(); await wait("sent from the menu") { p.mail.boxes[PlayMail.work]!.sent.count == 3 && !w.scheduledPlace.shown }
        let n = inbox(PlayMail.work).count; p.news(); await wait("new mail") { inbox(PlayMail.work).count == n + 1 }
        p.offline(); await wait("no connection") { m.statuses[PlayMail.work] == .offline }; p.offline(); await wait("and back") { m.statuses[PlayMail.work] == .idle }
        try await bare(app, out)
    }
    /// The app as someone new finds it: no accounts named, and no server for Send Later.
    static func bare(_ app: AppDelegate, _ out: URL) async throws {
        func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("letterbox-bare-" + UUID().uuidString.prefix(8)) }
        let none = try Model(folder: folder(), transport: PlayMail(), known: Config().accounts) { _ in nil }, view = NSHostingView(rootView: SettingsView(s: SettingsState(none))); view.frame = NSRect(x: 0, y: 0, width: 560, height: 520); view.layoutSubtreeIfNeeded()
        check("no accounts, and settings still open", none.accounts.isEmpty && !none.hasLater && none.lines == nil && view.fittingSize.height > 0)
        try none.store.addAccount("gone@example.com"); check("one that's only signed in still shows, to sign out", none.strays.map(\.email) == ["gone@example.com"])
        if let r = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: r); try r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("91-no-accounts.png")) }
        let p = try Play(app, folder: folder(), later: false), m = p.model, w = app.main!; p.mail.pause = 0.1; w.window.setFrame(NSRect(x: -4000, y: 0, width: 1320, height: 860), display: true); w.window.orderBack(nil)
        await wait("mail loads without a server") { m.draftCount == 5 }; m.go(.drafts); m.setOpen(m.threads.first { $0.subject == "Test: schedule this one" }); await wait("the draft is ready") { m.writer?.ready == true && m.drawn == m.review?.draft.message }
        _ = w.press("cmd+opt+return"); await wait("it says why not") { w.said.hasPrefix("Send Later isn't set up") }; check("and asks for no time", TimePicker.current == nil); try? await Task.sleep(for: .milliseconds(500)); await snap(w, out.appendingPathComponent("92-no-server.png"))
    }
}
