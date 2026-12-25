import AppKit
@testable import MailCore
import Network
import SwiftUI
import WebKit

/// Opens the real window on made-up mail, checks it, and saves pictures.
@MainActor enum Demo {
    static var passed = 0, failed = 0
    /// MAIL_TRACE=1 prints every step, to find one that never ends.
    static let loud = ProcessInfo.processInfo.environment["MAIL_TRACE"] != nil
    static func check(_ n: String, _ ok: Bool, _ d: String = "") { if ok { passed += 1; if loud { print("ok  ", n) } } else { failed += 1; print("FAIL", n, d) } }
    static var patience = 1500
    /// Long enough to sit out the app's own limit on requests a minute.
    static func wait(_ what: String, _ f: () async -> Bool) async { if loud { print("wait", what) }; for _ in 0..<patience { if await f() { return }; try? await Task.sleep(for: .milliseconds(50)) }; check("timed out: " + what, false) }

    static func run(_ app: AppDelegate) {
        if Play.wanted { Play.open(app); return }
        let began = Date(); setvbuf(stdout, nil, _IOLBF, 0)   // so a test that hangs still shows what failed before it
        NSApp.setActivationPolicy(.accessory); NSApp.appearance = NSAppearance(named: .darkAqua)   // whatever the Mac is set to
        UserDefaults.standard.setVolatileDomain(["layout": "full", "listWidth": 375.0, "newestFirst": false], forName: UserDefaults.argumentDomain)
        Task { do { try await go(app) } catch { check("ran to the end", false, "\(error)") }; print("app \(CommandLine.arguments.dropFirst(2).first ?? "reading"): \(passed) passed, \(failed) failed, \(Int(Date().timeIntervalSince(began))) s"); exit(failed == 0 ? 0 : 1) }
    }
    static func go(_ app: AppDelegate) async throws {
        let day = 1440.0
        let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? NSTemporaryDirectory()); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if CommandLine.arguments.dropFirst(2).first == "play" { try await playing(app, out); return }
        // Counts anything the mail manages to fetch by itself.
        let hits = Hits(), l = try NWListener(using: .tcp, on: .any); l.newConnectionHandler = { c in hits.add(); c.cancel() }; l.start(queue: .global())
        await wait("listener") { l.port != nil && l.port!.rawValue != 0 }
        let g = FakeGmail(), home = FakeHome(g); fill(g, port: Int(l.port!.rawValue))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("letterbox-demo-" + UUID().uuidString.prefix(8))
        let claude = FakeClaude()
        let m = try Model(folder: dir, transport: g, known: [AccountInfo(email: "me@example.com", name: "Work", client: ""), AccountInfo(email: "second@example.com", name: "Personal", client: "")], later: FakeHome.url, linkPage: URL(string: "https://links.test"), claude: claude, settle: 0) { a in FakeTokens(name: g.others[a] == nil ? "test" : a) }
        m.makeLimiter = { RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity) }; try m.addAccount("me@example.com"); app.start(m)
        let w = app.main!, win = w.window
        win.setFrame(NSRect(x: -4000, y: 0, width: 1320, height: 860), display: true); win.orderBack(nil)
        await wait("first load") { m.statuses["me@example.com"] == .idle && m.threads.count >= 6 }
        await wait("page ready") { await w.thread.ask("typeof mailRender") as? String == "function" }
        // Each part starts from the same mail, so they can run side by side.
        switch CommandLine.arguments.dropFirst(2).first { case "writing": try await writing(app, g, m, w, out); return; case "composing": try await composing(app, g, m, w, out); return; case "later": try await scheduling(g, home, m, w, out); return; case "trouble": try await scheduling(g, home, m, w, out, trouble: true); return; case "care": try await care(g, home, m, w); return; case "polish": try await polish(app, g, m, w, out); return; case "agents": try await agents(app, g, home, m, w, dir, out); return; case "mishaps": try await mishaps(app, g, home, m, w, dir); return; case "feel": try await feel(g, home, m, w, out); return; case "leaves": try await leaves(g, home, m, w); return; case "steady": try await steady(app, g, m, w, dir, out); return; default: break }
        func settle() async { try? await Task.sleep(for: .milliseconds(350)) }
        func js(_ s: String) async -> String { "\(await w.thread.ask(s) ?? "nil")" }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func shot(_ n: String) async { await settle(); await snap(w, out.appendingPathComponent(n + ".png")) }
        func text(_ id: String) -> String { "(() => { const b = document.querySelector('[data-id=\"\(id)\"] .body').shadowRoot; return [...b.querySelectorAll('.mailbody')].map(x => x.innerText).join('') })()" }

        check("the sidebar names each place", w.places.map(\.0) == ["Inbox", "Drafts", "Needs Me", "Set Aside", "Sent", "All mail", "Trash", "Labels"], "\(w.places)"); check("and counts the drafts", w.places[1].1 == 1, "\(w.places)")
        await shot("1-inbox")
        press("j"); press("k"); press("return"); await settle()
        check("return opens the first email", m.open?.subject == "Fault rating at CDP-100")
        let body = await js(text("a2"))
        check("message is shown", body.contains("50 kA rating"), body); check("quoted text is folded", !body.contains("Earlier history"), body)
        check("read state sent", g.labelsOf("a2").contains("UNREAD") == false)
        await wait("the draft is in the editor") { m.writer?.ready == true }; check("agent draft keeps its blank lines", "\(await m.writer?.ask("document.getElementById('own').children.length") ?? "")" == "8"); check("it opens ready to edit, without taking the keys", m.writer?.untouched == true && !m.writer!.hasFocus(win.firstResponder))
        await settle(); await snap(w, out.appendingPathComponent("2-thread.png"), also: m.writer?.web)
        _ = await w.thread.ask("document.querySelector('[data-id=\"a2\"] .fold').click()"); check("fold opens", await js(text("a2")).contains("Earlier history"))

        let under = m.threads[m.threads.firstIndex { $0.key == m.open?.key }! + 1].key; press("e"); check("done opens the email below", m.open?.key == under && m.highlighted == under && !m.threads.contains { $0.subject == "Fault rating at CDP-100" })
        await wait("done reaches Gmail") { !g.labelsOf("a2").contains("INBOX") }
        press("z"); await wait("undo reaches Gmail") { g.labelsOf("a2").contains("INBOX") }; check("undo brings it back", m.threads.contains { $0.subject == "Fault rating at CDP-100" })
        press("g d"); check("G then D shows drafts", m.view == .drafts && m.threads.count == 1, "\(m.view) \(m.threads.count)"); press("g i"); check("G then I returns to the inbox", m.view == .inbox)
        press("g n"); check("Needs Me shows archived mail too", m.threads.map(\.subject).contains("Utility data request"), "\(m.threads.map(\.subject))"); press("g i")

        // Links from outside the app
        check("a link names a thread", Model.linked(URL(string: "letterbox://thread/1a1b1b5c1a63489e")!) == "1a1b1b5c1a63489e")
        check("nothing else counts as a link", ["letterbox://send/1a", "letterbox://thread/../1a", "letterbox://thread/1a/2b", "letterbox://thread/1a?to=x@example.com", "letterbox://thread/xyz", "letterbox://thread/", "https://thread/1a"].allSatisfy { Model.linked(URL(string: $0)!) == nil })
        await m.follow("a"); check("a link opens an inbox email in the inbox", m.view == .inbox && m.open?.subject == "Fault rating at CDP-100" && m.highlighted == m.open?.key); await wait("with its draft in the editor") { m.writer?.ready == true }
        await m.follow("n1"); check("an archived email opens too", m.open?.subject == "Utility data request" && m.view == .all, "\(m.view)")
        g.add(mail("fade", from: "Pat Lee <pat@example.com>", subject: "Just saved", text: "New words", labels: [], minutesAgo: 1)); await m.follow("fade"); check("an email Gmail got a moment ago is fetched", m.open?.key.id == "fade", "\(String(describing: m.open?.key))")
        let tell = m.onToast; var told: [String] = []; m.onToast = { told.append($0); tell($0) }
        let tab = "0a1b2c3d-1111-4111-8111-111111111111", reports = { g.calls.filter { $0.contains("links.test") } }
        await m.follow(URL(string: "letterbox://thread/a")!); check("a link from no page reports to none", m.open?.key.id == "a" && reports().isEmpty)
        await m.follow(URL(string: "letterbox://thread/dead#" + tab)!); check("the page keeps its tab when the email isn't here", reports().isEmpty); told = []
        await m.follow(URL(string: "letterbox://thread/fade#../jobs")!); check("a bad tab ID opens the email and reports nothing", m.open?.key.id == "fade" && reports().isEmpty, "\(reports())")
        // The way macOS hands a link over.
        app.application(NSApp, open: [URL(string: "letterbox://thread/a#" + tab)!]); await wait("the page hears that the email is open") { !reports().isEmpty }
        check("it hears its own ID and nothing more", m.open?.key.id == "a" && reports() == ["POST https://links.test/opened/" + tab.uppercased()], "\(reports())")
        let kept = m.open?.key; await m.follow("dead"); check("a link to deleted mail says so and changes nothing", told.count == 1 && told[0].contains("deleted") && m.open?.key == kept, "\(told)"); m.onToast = tell
        press("g d"); await m.follow("a"); check("in Drafts the email opens where it is", m.view == .drafts && m.open?.key.id == "a", "\(m.view)")
        g.remove("fade"); m.go(.inbox); m.run("refresh"); await wait("that email goes") { ((try? m.store.thread(ThreadKey(account: "me@example.com", id: "fade"))) ?? nil) == nil }

        // Hostile mail
        m.setOpen(m.threads.first { $0.subject == "Hostile" }); await settle(); try await Task.sleep(for: .seconds(1))
        let dom = "document.querySelector('[data-id=\"h1\"] .body').shadowRoot"
        check("no scripts, frames or forms survive", await js("\(dom).querySelectorAll('script,iframe,form,input,object,embed,link,meta,svg,base').length") == "0")
        check("no event handlers survive", await js("[...\(dom).querySelectorAll('*')].filter(e => [...e.attributes].some(a => /^on/i.test(a.name))).length") == "0")
        check("only safe links survive", await js("[...\(dom).querySelectorAll('[data-href]')].map(a => a.dataset.href).join()") == "https://good.example.com/")
        check("mail cannot cover the app", await js("getComputedStyle(\(dom).querySelector('#cover')).position") == "static")
        check("mail styles cannot cover the sender", await js("(() => { const h = document.querySelector('[data-id=\"h1\"] .head'), r = h.getBoundingClientRect(), x = document.elementFromPoint(r.left + 60, r.top + r.height / 2); return h.contains(x) && getComputedStyle(h.querySelector('.when')).color === 'rgb(139, 143, 150)' })()") == "1")
        check("mail scripts did not run", await js("document.title") != "owned")
        check("pictures counted as blocked", await js("document.querySelector('.blocked span').textContent") == "1 outside picture blocked", await js("document.querySelector('.blocked span')?.textContent"))
        check("mail reached no server", hits.n == 0, "\(hits.n) connections")
        check("false sender is flagged", await js("document.querySelector('.warn').textContent").contains("real@example.com"))
        for bad in ["http://192.168.1.1/a.png", "http://localhost/a", "http://my-server/a", "https://x.tail0000.ts.net/a", "http://[::1]/a", "file:///etc/passwd", "http://2130706433/a"] { check("refuses " + bad, Pictures.safe(bad) == nil) }
        check("uses https for pictures", Pictures.safe("http://img.example.com/a b.png")?.absoluteString == "https://img.example.com/a%20b.png")
        await shot("3-hostile")

        m.setOpen(m.threads.first { $0.subject == "Outlook thread" }); await settle()
        let o = await js(text("o1")); check("Outlook history is folded", o.contains("See below in red") && !o.contains("Original question"), o)
        check("red text stays red", await js("(() => { const c = getComputedStyle(document.querySelector('[data-id=\"o1\"] .body').shadowRoot.querySelector('#red')).color.match(/\\d+/g).map(Number); return c[0] > c[1] * 1.4 })()") == "1")
        check("Outlook mail uses the app's font", await js("getComputedStyle(document.querySelector('[data-id=\"o1\"] .body').shadowRoot.querySelector('p')).fontFamily").contains("apple-system"))
        check("inline picture loads", await js("document.querySelector('[data-id=\"o1\"] .body').shadowRoot.querySelector('img').naturalWidth") == "2")
        await shot("4-outlook")
        m.setOpen(m.threads.first { $0.subject == "Weekly digest" }); await shot("5-newsletter"); check("designed mail stays on white", await js("document.querySelector('.body').classList.contains('designed')") == "1")

        try m.store.allowImages("news@example.com"); w.thread.show(); check("a trusted address without Gmail's proof loads no pictures", w.thread.pictures.allowed.isEmpty)
        var sure = mail("w2", from: "Industry Digest <news@example.com>", subject: "Proven digest", labels: ["INBOX"], minutesAgo: 46 * day); sure.payload!.headers!.append(.init(name: "Authentication-Results", value: "mx.google.com; dmarc=pass header.from=example.com"))
        g.add(sure); m.setActive(true); await wait("proven digest arrives") { m.threads.contains { $0.subject == "Proven digest" } }
        m.setOpen(m.threads.first { $0.subject == "Proven digest" }); await settle(); check("with proof it does", w.thread.pictures.allowed == ["w2"])
        // A reply lands in the email Alex is reading
        m.setOpen(m.threads.first { $0.subject == "Site visit on Thursday" }); await settle()
        g.add(mail("p2", thread: "p1", from: "Pat Lee <pat@example.com>", subject: "Re: Site visit on Thursday", text: "Make it 9.", labels: ["INBOX", "UNREAD"], minutesAgo: 0)); m.setActive(true)
        await wait("reply shows in the open email") { m.open?.messages.count == 2 }
        press("e"); await settle(); check("a reply Alex hasn't opened stays in the inbox", g.labelsOf("p2") == ["INBOX", "UNREAD"] && !g.labelsOf("p1").contains("INBOX") && m.threads.contains { $0.key.id == "p1" }, "\(g.labelsOf("p2"))")
        m.setOpen(m.threads.first { $0.key.id == "p1" }); press("e"); await settle(); check("opening it again lets Done finish", !g.labelsOf("p2").contains("INBOX"))
        let before = m.threads.count, hold = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "e", charactersIgnoringModifiers: "e", isARepeat: true, keyCode: 14)!
        check("holding E archives nothing more", w.press(hold) && m.threads.count == before)
        let views = NSApp.mainMenu!.items.compactMap(\.submenu).first { $0.title == "View" }!, side = views.items[0], full = views.items[1]
        func ticks() -> [Bool] { [side, full].map { _ = app.validateMenuItem($0); return $0.state == .on } }
        check("the View menu shows the layout in use", side.title == "List and Email Side by Side" && ticks() == [false, true]); app.pickLayout(side); check("and changes it", m.layout == .split && ticks() == [true, false])
        press("j"); await shot("6-split"); app.pickLayout(full); app.pickLayout(side); check("list and email are both on screen", !w.list.root.isHiddenOrHasHiddenAncestor && w.list.root.window != nil && w.thread.root.window != nil && w.list.root.frame.maxX <= w.thread.root.frame.minX + 2)
        m.search("relay"); check("search finds cached mail", m.threads.count == 1 && m.threads[0].subject == "Relay settings", "\(m.threads.map(\.subject))"); m.go(.inbox)
        g.add(mail("new1", from: "Mark Example <mark@example.com>", subject: "Just in", labels: ["INBOX", "UNREAD"], minutesAgo: 0)); m.setActive(true)
        await wait("new mail appears") { m.threads.first?.subject == "Just in" }
        let a = m.open?.messages.first { $0.hasAttachments } ?? m.threads.first { $0.subject == "Relay settings" }!.messages[0]
        let f = try await m.file(a, part: "f0"); check("attachment name is safe", f.lastPathComponent == "-..-relay settings.pdf" || !f.lastPathComponent.contains("/"), f.lastPathComponent)
        check("attachment stays in its folder", f.standardizedFileURL.path.hasPrefix(dir.standardizedFileURL.path)); check("attachment is marked as downloaded", Model.marked(f))
        var bare = f, none = URLResourceValues(); none.quarantineProperties = nil; try bare.setResourceValues(none); _ = removexattr(f.path, "com.apple.quarantine", 0); check("mark removed for the test", !Model.marked(f))
        let again = try await m.file(a, part: "f0"); check("an unmarked stored file is fetched and marked again", Model.marked(again))
        check("redirects to Alex's network are refused", await Pictures.Redirects().urlSession(.shared, task: URLSession.shared.dataTask(with: URL(string: "https://example.com")!), willPerformHTTPRedirection: HTTPURLResponse(), newRequest: URLRequest(url: URL(string: "http://192.168.1.1/x")!)) == nil)
        do { _ = try await w.thread.pictures.load(URL(string: "mailimg://web/?m=h1&u=https%3A%2F%2Fexample.com%2Fa.png")!); check("pictures need permission for that message", false) } catch { check("pictures need permission for that message", (error as? URLError)?.code == .badURL) }
        // Two new replies at once
        press("cmd+/"); m.go(.inbox); m.setOpen(m.threads.first { $0.subject == "Two questions" }); await settle(); await wait("read state reaches Gmail") { !g.labelsOf("u2").contains("UNREAD") }; await settle()
        check("every new message stays open", await js("[...document.querySelectorAll('.card')].map(c => c.classList.contains('closed')).join()") == "true,false,false", await js("[...document.querySelectorAll('.card')].map(c => c.classList.contains('closed')).join()"))
        // The order of messages
        let order = "[...document.querySelectorAll('.card')].map(c => c.dataset.id).join()"; check("newest at the bottom to start with", await js(order) == "u0,u1,u2"); let bottom = views.items[3], top = views.items[4]; app.pickOrder(top); await settle()
        _ = app.validateMenuItem(top); _ = app.validateMenuItem(bottom); let flipped = await js(order), y = await js("scrollY"); check("newest at the top when asked", flipped == "u2,u1,u0" && y == "0" && top.state == .on && bottom.state == .off, flipped); await shot("11-newest-first")
        _ = await w.thread.ask("(() => { mailExpand(); document.getElementById('thread').style.paddingBottom = '3000px'; const c = document.querySelector('[data-id=u1]'); scrollTo(0, c.offsetTop + 5); return 1 })()"); let held = await js("Math.round(document.querySelector('[data-id=u1]').getBoundingClientRect().top)")
        g.add(mail("u3", thread: "u0", from: "Pat Lee <pat@example.com>", subject: "Two questions", text: "Question 3", labels: ["INBOX", "UNREAD"], minutesAgo: 0)); m.setActive(true); await wait("a reply arrives above") { m.open?.messages.count == 4 }; await settle()
        let four = await js(order), now = await js("Math.round(document.querySelector('[data-id=u1]').getBoundingClientRect().top)"); check("a reply above doesn't move what Alex is reading", four == "u3,u2,u1,u0" && abs((Int(now) ?? 999) - (Int(held) ?? -999)) <= 1, "\(four) \(held) \(now)"); press("shift+o"); await settle(); let back = await js(order); check("the key flips it back", back == "u0,u1,u2,u3" && !m.newestFirst, back)
        _ = await w.thread.ask("document.getElementById('thread').style.paddingBottom = ''")
        // A command goes to the email on screen, not to one ticked earlier
        m.setOpen(nil); press("cmd+/"); m.checked = [m.threads.first { $0.subject == "Relay settings" }!.key]; m.setOpen(m.threads.first { $0.subject == "Two questions" }); check("ticked emails stay ticked in split view", m.targets.map(\.subject) == ["Relay settings"])
        m.runOnOpen("pin"); await settle(); check("a button above the email acts on that email", g.labelsOf("u3").contains("STARRED") && m.checked.isEmpty); m.setOpen(nil); press("cmd+/")
        let ticked = m.threads.first { $0.subject == "Relay settings" }!, shown = m.threads.first { $0.subject == "Two questions" }!
        m.checked = [ticked.key]; m.setOpen(shown); press("e"); await settle()
        check("done acts on the open email", m.threads.contains { $0.key == ticked.key } && !m.threads.contains { $0.key == shown.key }); m.checked = []; press("z")
        // Delete in Drafts must not touch the conversation
        press("g d"); m.run("trash"); await wait("the draft deletion reaches Gmail") { g.draftIDs().isEmpty }; await settle(); check("delete in Drafts takes the draft and leaves the conversation", g.draftIDs().isEmpty && !g.labelsOf("a1").contains("TRASH") && !g.labelsOf("a2").contains("TRASH")); press("z"); await wait("undo brings the draft back") { g.draftIDs().count == 1 && m.threads.count == 1 }; press("g i")
        // A reply lands just before Alex moves the email. It claims to be from Alex.
        m.setOpen(m.threads.first { $0.subject == "To be filed" }); await settle()
        g.add(mail("f2", thread: "f1", from: "Me <me@example.com>", subject: "Re: To be filed", text: "One more thing", labels: ["INBOX", "UNREAD"], minutesAgo: 0)); m.setActive(true)
        await wait("reply shows before the move") { m.open?.messages.count == 2 }
        m.moveTo("Receipts"); await settle(); check("move leaves a reply Alex hasn't opened", g.labelsOf("f2") == ["INBOX", "UNREAD"] && g.labelsOf("f1") == ["L4"], "\(g.labelsOf("f1")) \(g.labelsOf("f2"))")
        // Long lists and failed searches
        for i in 0..<450 { g.add(mail("z\(i)", subject: "Bulk \(i)", labels: [], minutesAgo: 90 * day + Double(i))) }; try m.store.save((0..<450).map { MessageParser.parse(mail("z\($0)", subject: "Bulk \($0)", labels: [], minutesAgo: 90 * day + Double($0))) }, account: "me@example.com")
        m.go(.all); check("a long list starts with one page", m.threads.count == 400); w.list.table.scrollRowToVisible(w.list.table.numberOfRows - 1); await settle(); check("and the rest follows on scrolling", m.threads.count > 440, "\(m.threads.count)")
        g.offline = true; m.search("nowhere to be found"); check("a search says it's still looking", w.list.empty.stringValue == "Searching Gmail"); await wait("search fails") { m.searching == .failed }
        check("a failed search doesn't claim there is nothing", w.list.empty.stringValue.contains("could not be searched"), w.list.empty.stringValue); g.offline = false; m.go(.inbox)
        for t in m.threads { m.checked.insert(t.key) }; press("e"); await settle(); check("done on a selection clears the inbox", m.threads.isEmpty); await shot("7-empty")
        press("z"); check("one undo brings them all back", m.threads.count >= 6)
        // Moving on after an email leaves the list, in both layouts
        for split in [false, true] {
            m.setLayout(split ? .split : .full); m.go(.inbox); let l = m.threads.map(\.key), name = split ? "split" : "full"
            m.setOpen(m.threads[1]); press("#"); check("\(name): delete opens the email below", m.open?.key == l[2] && !m.threads.contains { $0.key == l[1] }); press("z")
            check("\(name): undo brings it back above", m.threads.map(\.key) == l && m.open?.key == l[2]); press("k"); check("\(name): K goes back to it", m.open?.key == l[1])
            m.moveTo("Receipts"); check("\(name): move opens the email below", m.open?.key == l[2]); press("z")
            await settle(); let words = await js("document.querySelector('.card').dataset.id"); check("\(name): the page shows it too", m.threads.first { $0.key == l[2] }!.messages.contains { $0.id == words }, words)
            m.setOpen(m.threads.last); press("e"); check("\(name): after the last email it's back to the list", m.open == nil && m.highlighted == l[l.count - 2]); press("z")
            m.highlight(l[1]); press("e"); check("\(name): done from the list opens nothing", m.open == nil && m.highlighted == l[2]); press("z")
        }
        m.setLayout(.split); m.setOpen(m.threads[0]); let stay = m.threads[0].key; m.checked = [m.threads[2].key]; press("e"); check("done on ticked emails leaves the open one alone", m.open?.key == stay && m.highlighted == stay); press("z"); m.setLayout(.full); m.setOpen(nil); await settle()
        // Done from the list with the pointer
        for split in [false, true] {
            m.setLayout(split ? .split : .full); m.go(.inbox); await settle(); let t = w.list.table, name = split ? "split" : "full", l = m.threads.map(\.key)
            func row(_ i: Int) -> ThreadRow? { (0..<t.numberOfRows).compactMap { t.view(atColumn: 0, row: $0, makeIfNecessary: true) as? ThreadRow }[i] }
            func at(_ i: Int, _ x: CGFloat) -> NSPoint { let r = row(i)!; return r.convert(NSPoint(x: x, y: r.bounds.midY), to: nil) }
            func event(_ k: NSEvent.EventType, _ p: NSPoint, _ clicks: Int = 1, _ f: NSEvent.ModifierFlags = []) -> NSEvent { NSEvent.mouseEvent(with: k, location: p, modifierFlags: f, timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)! }
            let circle: CGFloat = split ? 31 : 83, words: CGFloat = split ? 120 : 260
            check("\(name): no row offers Done at rest", !(0..<l.count).contains { row($0)!.offersDone })
            t.mouseMoved(with: event(.mouseMoved, at(1, words))); check("\(name): only the row under the pointer offers Done", (0..<l.count).filter { row($0)!.offersDone } == [1]); await shot(split ? "20-hover-split" : "21-hover-full")
            if split { m.setOpen(m.threads[0]) }; m.checked = [l[3]]; w.list.refresh()
            let p = at(1, circle); t.mouseMoved(with: event(.mouseMoved, p)); if split { await shot("22-hover-circle") }; t.mouseDown(with: event(.leftMouseDown, p))
            check("\(name): a click on the circle archives that email alone", m.threads.map(\.key) == l.filter { $0 != l[1] } && m.checked == [l[3]] && m.open?.key == (split ? l[0] : nil))
            check("\(name): the next email offers Done under a still pointer", row(1)!.offersDone); t.mouseDown(with: event(.leftMouseDown, p, 2)); check("\(name): a double click archives one email and opens none", m.threads.count == l.count - 1 && m.open?.key == (split ? l[0] : nil))
            press("z"); check("\(name): undo brings it back", m.threads.map(\.key) == l)
            t.mouseMoved(with: event(.mouseMoved, at(3, circle))); check("\(name): a ticked row keeps its tick", !row(3)!.offersDone); m.checked = []; w.list.refresh()
            t.mouseDown(with: event(.leftMouseDown, at(2, circle), 1, .command)); check("\(name): a Command click on the circle still ticks", m.checked == [l[2]] && m.threads.count == l.count); m.checked = []; w.list.refresh()
            if split { m.setOpen(m.threads[1]); t.mouseDown(with: event(.leftMouseDown, at(1, circle))); check("split: Done on the open email opens the one below", m.open?.key == l[2] && !m.threads.contains { $0.key == l[1] }); press("z") }
            t.mouseExited(with: event(.mouseMoved, p)); check("\(name): nothing is offered once the pointer leaves", !(0..<l.count).contains { row($0)!.offersDone })
            t.mouseDown(with: event(.leftMouseDown, at(1, words))); check("\(name): a click on the words opens the email", m.open?.key == l[1] && m.threads.count == l.count); m.setOpen(nil)
            for v in [MailView.drafts, .trash, .sent] { m.go(v); for i in m.threads.indices where v != .sent || !m.threads[i].inInbox { t.mouseMoved(with: event(.mouseMoved, at(i, circle))); check("\(name): \(v) offers no Done", !row(i)!.offersDone) } }
            t.pointer = nil; m.go(.inbox)
        }
        // A list Alex has scrolled stays where it is
        do {
            let ids = (0..<60).map { "y\($0)" }, t = w.list.table, clip = w.list.scroll.contentView; for (i, id) in ids.enumerated() { g.add(mail(id, subject: "Pile \(i)", labels: ["INBOX"], minutesAgo: 60 * day + Double(i))) }; m.setActive(true); await wait("the pile arrives") { m.threads.filter { $0.subject.hasPrefix("Pile") }.count == 60 }
            for open in [false, true] {
                m.setOpen(open ? m.threads[0] : nil); m.highlight(m.threads[0].key); w.list.refresh(); await settle()
                t.scrollRowToVisible(t.numberOfRows - 20); await settle(); let y = clip.bounds.minY, k = t.rows(in: t.visibleRect), r = t.view(atColumn: 0, row: k.location + 4, makeIfNecessary: true) as! ThreadRow, n = m.threads.count
                let p = r.convert(NSPoint(x: 31, y: r.bounds.midY), to: nil), e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                t.mouseDown(with: e); await settle(); check("Done in a scrolled list doesn't move it, \(open ? "with" : "without") an email open", y > 500 && clip.bounds.minY == y && m.threads.count == n - 1, "\(y) \(clip.bounds.minY) \(n) \(m.threads.count)"); press("z"); await settle()
            }
            t.pointer = nil; m.setOpen(nil); m.checked = Set(m.threads.filter { $0.subject.hasPrefix("Pile") }.map(\.key)); press("e"); m.setLayout(.full); m.go(.inbox); await settle()
        }
        // One line per email in long threads
        do {
            let row = { (id: String, what: String) in "document.querySelector('[data-id=\"\(id)\"]')\(what)" }
            let said = ["Can we move the lift to Friday? The slab needs two more days before it can carry the crane.", "Friday works. I need the permit number first.", "Permit is C-1182. It covers Friday and Saturday.", "Crane is booked for Friday at 7. Please keep the east gate clear.", "Thanks, gate will be clear."], who = ["Maria Cole <maria@example.com>", "Tom Reyes <tom@example.com>", "Maria Cole <maria@example.com>", "Tom Reyes <tom@example.com>"]
            for i in 0..<4 { g.add(mail("c\(i)", thread: "c", from: who[i], to: "Me <me@example.com>, Tom Reyes <tom@example.com>", subject: "Crane lift", text: said[i], labels: ["INBOX"], minutesAgo: 400 - Double(i) * 60)) }
            let base = claude.asked.count; check("only long threads are sent", claude.asked.allSatisfy { $0.contains("Subject: Two questions") }, "\(claude.asked.map { $0.prefix(60) })"); claude.hold = true; m.setActive(true); await wait("Claude is asked before Alex opens the thread") { claude.asked.count == base + 1 }
            check("with this thread only", claude.asked[base].contains("C-1182") && claude.asked[base].contains("Subject: Crane lift") && !claude.asked[base].contains("CDP-100"))
            m.setOpen(m.threads.first { $0.subject == "Crane lift" }); await settle(); check("until then the preview shows", await js(row("c0", ".querySelector('.first').textContent + ['', ' lined'][+document.querySelector('[data-id=c0]').classList.contains('lined')]")) == said[0])
            let tall = await js("[...document.querySelectorAll('.card')].map(c => c.offsetTop).join()"); await shot("30-previews"); _ = await w.thread.ask("(document.querySelector('[data-id=c1]').mark = 1)")
            claude.release(); await wait("the lines appear") { await js(row("c0", ".classList.contains('lined')")) == "1" }; await settle(); await settle()
            let seen = await js("['.told', '.first'].map(s => getComputedStyle(document.querySelector('[data-id=c0] ' + s)).opacity).join()"); check("in place of the preview", seen == "1,0", "\(seen), page \(await js("document.visibilityState"))"); check("in italics, unlike the preview", await js("['.told', '.first'].map(s => getComputedStyle(document.querySelector('[data-id=c0] ' + s)).fontStyle).join()") == "italic,normal"); check("each on its own email", await js(row("c1", ".querySelector('.told').textContent")) == "Line for email 2"); check("without building the rows again", await js(row("c1", ".mark")) == "1")
            check("and nothing moves", await js("[...document.querySelectorAll('.card')].map(c => c.offsetTop).join()") == tall); check("the open email has no line", await js(row("c3", ".querySelector('.told') === null")) == "1"); await shot("31-lines")
            _ = await w.thread.ask("document.querySelector('[data-id=c0] .head').click()"); check("opening a row shows the email itself", await js(text("c0")).contains("The slab needs")); _ = await w.thread.ask("document.querySelector('[data-id=c0] .head').click()"); check("closing it brings the line back", await js(row("c0", ".querySelector('.told').textContent + ['', ' lined'][+document.querySelector('[data-id=c0]').classList.contains('lined')]")) == "Line for email 1 lined")
            g.add(mail("c4", thread: "c", from: who[0], subject: "Re: Crane lift", text: said[4], labels: ["INBOX"], minutesAgo: 0)); m.setActive(true); await wait("a new email is asked about") { claude.asked.count == base + 2 }
            check("with the earlier lines, not the earlier emails", claude.asked[base + 1].contains("Line for email 3") && claude.asked[base + 1].contains("gate will be clear") && !claude.asked[base + 1].contains("C-1182")); await wait("it is stored") { m.store.summaries(m.open!.key).count == 5 }
            m.setLayout(.split); await settle(); w.thread.tell(["c0": "Asks to move the lift to Friday; the slab needs two more days before it can carry the crane", "c1": "Friday works; needs the permit number first"]); await shot("32-lines-split"); m.setLayout(.full); m.setOpen(nil); m.setOpen(m.threads.first { $0.subject == "Crane lift" }); await settle(); check("opening it again shows them at once", await js(row("c0", ".classList.contains('lined')")) == "1"); check("without asking", claude.asked.count == base + 2)
            // A line from outside can't put anything but words on the page
            w.thread.tell(["c1": "<img src=x onerror=\"document.title='owned'\"> " + String(repeating: "long words ", count: 30)]); await settle(); check("a line is only ever text", await js("document.querySelectorAll('[data-id=c1] img').length + document.title") == "0"); check("and at most two lines tall", (Int(await js(row("c1", ".offsetHeight"))) ?? 99) <= 46, await js(row("c1", ".offsetHeight")))
            let pane = NSHostingView(rootView: SummaryOptions(s: SettingsState(m)).frame(width: 560, height: 300)), box = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 560, height: 300), styleMask: [.titled], backing: .buffered, defer: false); box.isReleasedWhenClosed = false; box.appearance = NSAppearance(named: .darkAqua); box.contentView = pane; box.orderBack(nil); await settle()
            if let r = pane.bitmapImageRepForCachingDisplay(in: pane.bounds) { pane.cacheDisplay(in: pane.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("33-settings.png")) }; box.close()
            m.summarize = false; await settle(); check("switched off, the previews are back", await js("document.querySelectorAll('.told').length") == "0"); m.summarize = true; await settle()
            claude.problem = .signedOut; for i in 0..<4 { g.add(mail("d\(i)", thread: "d", from: who[i], subject: "Gate code", text: said[i], labels: ["INBOX"], minutesAgo: 50 - Double(i))) }; m.setActive(true); await wait("a sign-in that ended is noticed") { m.summaryProblem == .signedOut }
            let n = claude.asked.count; m.setOpen(m.threads.first { $0.subject == "Gate code" }); await settle(); check("the preview stays", await js(row("d0", ".querySelector('.first').textContent")).hasPrefix("Can we move")); check("and Alex is told why", w.said.contains("sign in again"), w.said); check("without asking again and again", claude.asked.count == n, "\(claude.asked.count - n)")
            claude.problem = nil; await m.lines!.retry(); await wait("it picks up again after sign-in") { m.summaryProblem == nil && m.store.summaries(m.open!.key).count == 4 }
            m.setOpen(nil); m.checked = Set(m.threads.filter { ["Crane lift", "Gate code"].contains($0.subject) }.map(\.key)); press("e"); await settle()
        }
        // Files are at the top of an email, and a closed email says it has some
        do {
            let names = ["logo.png", "E-101 Single Line.pdf", "Specifications.pdf", "Addendum 1.pdf", "E-201 Panel Schedules.pdf", "E-301 Site Plan.pdf", "Breaker List.xlsx", "Utility Letter.pdf", "Bid Form.docx"]
            func files(_ n: [String]) -> [(String, String, String, String?)] { n.map { ($0, $0.hasSuffix("png") ? "image/png" : "application/pdf", "AP", nil) } }
            let long = "<div style='background:#fff'>" + String(repeating: "<p>Please quote the study.</p>", count: 60) + "</div>"
            for i in 0..<4 { var x = mail("k\(i)", thread: "k", from: i % 2 == 0 ? "Alex Morgan <alex@example.com>" : "Sam Porter <sam@example.com>", subject: "Operations centre", html: i == 1 ? nil : long, text: "Note \(i)", labels: ["INBOX"], minutesAgo: 400 - Double(i) * 60, files: files(i == 0 ? ["Rev A.pdf", "Photos.zip"] : i == 3 ? names : [])); if i == 3 { x.payload!.parts![1].body!.size = 6_000 }; g.add(x) }
            g.add(mail("sh0", thread: "sh", subject: "Short thread", labels: ["INBOX"], minutesAgo: 90, files: files(["Rev B.pdf"]))); g.add(mail("sh1", thread: "sh", subject: "Short thread", labels: ["INBOX"], minutesAgo: 80))
            m.setActive(true); await wait("mail with files arrives") { m.threads.first { $0.subject == "Short thread" }?.messages.count == 2 && m.threads.first { $0.subject == "Operations centre" }?.messages.count == 4 }
            let last = "document.querySelector('[data-id=k3]')", shown = "[...\(last).querySelectorAll('.file')].filter(f => !f.hidden).length", rest = "\(last).querySelector('.rest')"
            m.setOpen(m.threads.first { $0.subject == "Operations centre" }); await shot("40-files")
            check("files come before the words", await js("(() => { const c = \(last), f = c.querySelector('.files').getBoundingClientRect(), b = c.querySelector('.frame').getBoundingClientRect(); return f.height > 0 && f.bottom <= b.top && f.top >= 0 && f.bottom <= innerHeight && c.querySelectorAll('.files').length === 1 })()") == "1")
            check("a small picture goes last", await js("[...\(last).querySelectorAll('.file .n')].map(n => n.textContent).join()") == (names.dropFirst() + ["logo.png"]).joined(separator: ","))
            let some = Int(await js(shown)) ?? 0; check("files that don't fit wait behind a button", some > 1 && some < 9, "\(some)"); check("which says how many", await js(rest + ".textContent") == "+\(9 - some) more", await js(rest + ".textContent"))
            let row = "(() => { const r = \(last).querySelector('.files'); return r.scrollWidth <= r.clientWidth && r.offsetHeight < 45 })()"; check("on one row", await js(row) == "1")
            m.setLayout(.split); await shot("41-files-split"); let fewer = Int(await js(shown)) ?? 0; check("a narrower view shows fewer", fewer >= 1 && fewer < some, "\(fewer) \(some)"); check("still on one row", await js(row) == "1"); m.setLayout(.full); await settle(); check("and a wider one more", await js(shown) == "\(some)")
            _ = await w.thread.ask(rest + ".click()"); check("the button shows them all", await js(shown) == "9"); check("and then offers to show fewer", await js(rest + ".textContent") == "Show fewer"); await shot("42-files-all")
            w.thread.show(); await settle(); check("they stay on view", await js(shown) == "9"); _ = await w.thread.ask(rest + ".click()"); check("and go back", await js(shown) == "\(some)")
            check("closed emails count their files", await js("['k0', 'k1', 'k2', 'k3'].map(i => document.querySelector(`[data-id=${i}] .clip`)?.textContent ?? '-').join()") == "2,-,-,-")
            _ = await w.thread.ask("scrollTo(0, 0)"); await shot("45-paperclips")
            _ = await w.thread.ask("document.querySelector('[data-id=k0] .clip').click()"); await settle(); check("a paperclip opens its email with the sender and files in view", await js("(() => { const c = document.querySelector('[data-id=k0]'), r = c.querySelector('.files').getBoundingClientRect(); return !c.classList.contains('closed') && !c.querySelector('.clip') && c.querySelector('.rest').hidden && c.getBoundingClientRect().top >= 0 && r.bottom <= innerHeight })()") == "1"); await shot("43-files-opened")
            m.setOpen(m.threads.first { $0.subject == "Short thread" }); await shot("44-files-short"); check("short threads show the paperclip too", await js("document.querySelector('[data-id=sh0] .clip').textContent") == "1"); check("an email without files has no row", await js("document.querySelector('[data-id=sh1] .files') === null") == "1")
            m.setOpen(nil); m.checked = Set(m.threads.filter { ["Operations centre", "Short thread"].contains($0.subject) }.map(\.key)); press("e"); await settle()
        }
        // Switching accounts
        var asked = 0; m.onSignIn = { asked += 1 }; press("cmd+shift+a")
        check("with one account signed in, the button asks for the other", asked == 1 && m.account == nil && w.accountText.0 == "Work" && w.accountText.1.contains("Personal: not signed in"), "\(asked) \(w.accountText)")
        try m.addAccount("second@example.com"); check("two accounts start together", w.accountText.0 == "Both" && !w.accountText.1.contains("not signed in"), "\(w.accountText)")
        await wait("second account loads") { m.threads.contains { $0.key.account == "second@example.com" } }
        var seen: [String] = []; for _ in 0..<3 { press("cmd+shift+a"); seen.append(w.accountText.0); if let a = m.account { check("only \(a) shows", !m.threads.isEmpty && m.threads.allSatisfy { $0.key.account == a }, "\(m.threads.count)") } }
        check("the button goes through each account, then both", seen == ["Work", "Personal", "Both"] && Set(m.threads.map(\.key.account)).count == 2 && asked == 1, "\(seen)")
        check("still no connections from any mail", hits.n == 0, "\(hits.n)")
        _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(l.port!.rawValue)/")!); check("the connection counter works", hits.n > 0)
    }
    static func snap(_ w: WindowController, _ u: URL, also: WKWebView? = nil) async {
        let v = w.window.contentView!; v.layoutSubtreeIfNeeded(); guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }; v.cacheDisplay(in: v.bounds, to: rep)
        let img = NSImage(size: v.bounds.size); img.addRepresentation(rep); let webs = [w.thread.web, also].compactMap { $0 }
        for web in webs { if web.window != nil, !web.isHiddenOrHasHiddenAncestor, let s = try? await web.takeSnapshot(configuration: nil) { img.lockFocus(); s.draw(in: web.convert(web.bounds, to: v)); img.unlockFocus() } }
        if let t = img.tiffRepresentation, let b = NSBitmapImageRep(data: t) { try? b.representation(using: .png, properties: [:])?.write(to: u) }
    }
    static func fill(_ g: FakeGmail, port: Int) {
        let h = "http://127.0.0.1:\(port)", day = 1440.0
        g.add(mail("a0", thread: "a", from: "Me <me@example.com>", to: "Mark Example <mark@example.com>", subject: "Fault rating at CDP-100", text: "Hi Mark, here is the quote.", labels: ["SENT"], minutesAgo: 3 * day))
        g.add(mail("a1", thread: "a", from: "Mark Example <mark@example.com>", subject: "Re: Fault rating at CDP-100", text: "Thanks, the PO is attached.", labels: ["INBOX", "L3"], minutesAgo: 2 * day, files: [("PO 3750.pdf", "application/pdf", "AP", nil)]))
        g.add(mail("a2", thread: "a", from: "Mark Example <mark@example.com>", cc: "Sam Field <sam@example.com>", subject: "Re: Fault rating at CDP-100", html: "<div>Good morning,</div><div><br></div><div>Can you confirm the <b>50 kA rating</b> at CDP-100 is high enough? The <span style='background:yellow;color:black'>drawing is marked up</span>.</div><div><br></div><div>Thanks,<br>Mark</div><div class='gmail_quote'><div>On Mon, Me wrote:</div><blockquote>Earlier history</blockquote></div>", labels: ["INBOX", "UNREAD", "L1"], minutesAgo: 60))
        g.agent(draft(subject: "Re: Fault rating at CDP-100", html: "<div>Hi Mark,</div><div>&#160;</div><div>Yes, we can confirm this now. The rating is high enough.</div><div>&#160;</div><ul><li>Cable lengths and sizes for the marked-up single line</li><li>Photos of the main breaker nameplate</li></ul><div>Thanks,</div><div>&#160;</div><div>Alex<br>555-0100</div>"), thread: "a")
        g.add(mail("n1", from: "Utility Desk <utility@example.com>", subject: "Utility data request", text: "Form received.", labels: ["L1"], minutesAgo: 5 * day))
        g.add(mail("r1", from: "Priya Nair <priya@example.com>", subject: "Relay settings", text: "Relay settings are attached.\n\nLet me know if the pickup looks right: https://example.com/settings\n\n> older line\n> another", labels: ["INBOX", "STARRED", "L2"], minutesAgo: 2 * day, files: [("/../relay settings.pdf", "application/pdf", "AR", nil)]))
        g.attachments = ["AR": Data("%PDF-1.4".utf8), "AP": Data("%PDF-1.4".utf8), "PIC": Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANHQEDasKb6QAAAABJRU5ErkJggg==")!]
        g.add(mail("h1", from: "\"real@example.com\" <fake@bad.example>", subject: "Hostile", html: """
            <html><head><style>@import url(\(h)/css); body{background:url(\(h)/bg)} :host{position:fixed!important;top:0!important;left:0!important;width:9999px!important;height:9999px!important;z-index:99!important;contain:none!important;overflow:visible!important;background:red!important;--text:red!important} @property --dim{syntax:'<length>';inherits:true;initial-value:0px} .x{background-image:url('\(h)/x')}</style><link rel=stylesheet href='\(h)/l'><meta http-equiv=refresh content='0;url=\(h)/r'><base href='\(h)/'></head>
            <body onload="document.title='owned'" background='\(h)/b'><script>document.title='owned';fetch('\(h)/s')</script><img src=x onerror="document.title='owned'"><img src='\(h)/pic.png' width=200 height=80><img src='\(h)/track' width=1 height=1>
            <iframe src='\(h)/f'></iframe><form action='\(h)/p'><input name=password><button>Sign in</button></form><svg><image href='\(h)/svg'/><script>document.title='owned'</script></svg>
            <div id=cover style='position:fixed;top:0;left:0;width:9999px;height:9999px;background:url(\(h)/c)'>Cover</div><div class=x>Text</div><a href='javascript:alert(1)'>bad</a> <a href='file:///etc/passwd'>file</a> <a href='https://good.example.com/' onclick='x()'>good</a>
            <object data='\(h)/o'></object><video src='\(h)/v' poster='\(h)/v2'></video><math><mtext><table><mglyph><style><img src=x onerror=document.title='owned'></style></mglyph></table></mtext></math></body></html>
            """, minutesAgo: 3 * day))
        g.add(mail("o1", from: "\"Tran, Lisa\" <lisa@example.com>", subject: "Outlook thread", html: "<html><head><style>p.MsoNormal{margin:0;font-size:11pt;font-family:Calibri}</style></head><body lang=EN-CA><div class=WordSection1><p class=MsoNormal style='color:black'>Hi Alex,<o:p></o:p></p><p class=MsoNormal>&nbsp;</p><p class=MsoNormal>See below in red.</p><p class=MsoNormal><span id=red style='color:red'>The transformer is 750 kVA.</span></p><p class=MsoNormal><img src='cid:pic@1' width=40 height=40></p><div style='border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0cm 0cm 0cm'><p class=MsoNormal><b>From:</b> Me</p></div><p class=MsoNormal>Original question</p></div></body></html>", labels: ["INBOX", "L3"], minutesAgo: 40 * day, files: [("image001.png", "image/png", "PIC", "pic@1")]))
        g.add(mail("w1", from: "Industry Digest <news@example.com>", subject: "Weekly digest", html: "<body style='background:#eef2f7'><table width=600 align=center style='background:#fff'><tr><td style='background:#12355b;color:#fff;padding:24px;font-size:22px'>Weekly digest</td></tr><tr><td style='padding:20px;color:#333'>Three stories from this week, with a table.<br><br>New arc flash guidance is out for comment.</td></tr></table></body>", minutesAgo: 45 * day))
        for (i, l) in [[], ["UNREAD"], ["UNREAD"]].enumerated() { g.add(mail("u\(i)", thread: "u0", from: "Pat Lee <pat@example.com>", subject: "Two questions", text: "Question \(i)", labels: ["INBOX"] + l, minutesAgo: 4 * day - Double(i))) }
        g.add(mail("f1", from: "Pat Lee <pat@example.com>", subject: "To be filed", text: "File me.", minutesAgo: 4 * day))
        g.add(mail("p1", from: "Pat Lee <pat@example.com>", to: "Me <me@example.com>, Sam Field <sam@example.com>", subject: "Site visit on Thursday", text: "We can meet at the gate at 8.", labels: ["INBOX", "UNREAD"], minutesAgo: 1500))
    }
}
/// Answers for Claude: "Line for email n" for each one asked about.
final class FakeClaude: Summarizer, @unchecked Sendable {
    private let l = NSLock(); private var inputs: [String] = [], _hold = false, _problem: SummaryProblem?
    var installed: Bool { true }
    var asked: [String] { l.withLock { inputs } }
    var hold: Bool { get { l.withLock { _hold } } set { l.withLock { _hold = newValue } } }
    var problem: SummaryProblem? { get { l.withLock { _problem } } set { l.withLock { _problem = newValue } } }
    func release() { hold = false }
    func answer(system: String, schema: String, input: String) async throws -> Data {
        l.withLock { inputs.append(input) }; while hold { try await Task.sleep(for: .milliseconds(20)) }
        if let problem { throw problem }
        let ns = input.components(separatedBy: "Summarize these:")[1].matches(of: /(?m)^\[(\d+)\]/).map { Int($0.1)! }
        return try JSONSerialization.data(withJSONObject: ["lines": ns.map { ["n": $0, "line": "Line for email \($0)"] as [String: Any] }])
    }
}
final class Hits: @unchecked Sendable { private let l = NSLock(); private var c = 0; func add() { l.withLock { c += 1 } }; var n: Int { l.withLock { c } } }
