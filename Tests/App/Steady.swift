import AppKit
@testable import MailCore

extension Demo {
    /// The rows in Drafts stay where they are while Alex writes, with the pauses of the real Gmail.
    static func steady(_ app: AppDelegate, _ g: FakeGmail, _ m: Model, _ w: WindowController, _ dir: URL, _ out: URL) async throws {
        let e = m.engines["me@example.com"]!; m.savePause = 0.2; m.setLayout(.split)
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func sync() async { try? await e.syncOnce(); await settle() }
        for (s, days) in [("One", 1.0), ("Two", 9), ("Three", 40), ("Four", 41), ("Five", 80)] { g.age = days * 1440; g.agent(draft(subject: "Row " + s, html: "<p>Hi Mark,</p>")) }; g.age = 0
        await sync(); m.go(.drafts); await settle()
        func name(_ k: ThreadKey) -> String { m.threads.first { $0.key == k }?.subject ?? "?" }
        /// The list as it's drawn: headings, rows and which row is lit, then the count in the sidebar.
        func drawn() -> String { w.list.items.map { if case .thread(let k) = $0 { return name(k) + (m.highlighted == k ? "*" : "") }; if case .group(let s) = $0 { return "[\(s)]" }; return "" }.joined(separator: " ") + " | \(w.places.first { $0.0 == "Drafts" }!.1)" }
        var seen: [String] = []; let list = m.onList; m.onList = { list(); let d = drawn(); if seen.last != d { seen.append(d) } }
        g.hold = { p in if !p.hasPrefix("POST") { try? await Task.sleep(for: .milliseconds(250)) } }
        func open(_ s: String) async { m.setOpen(m.threads.first { $0.subject == "Row " + s }); m.onList(); await wait("\(s) is open") { m.writer?.ready == true } }
        func type(_ s: String) async { _ = await m.writer!.ask("(document.getElementById('own').focus(), document.execCommand('insertText', false, '\(s)'))") }
        func atGmail(_ s: String) async { await wait("\(s) is at Gmail") { g.draftIDs().values.contains { Mime(g.raw($0)!).plain?.text.contains(s) == true } } }
        func still(_ what: String, _ from: String) { check(what, seen.allSatisfy { $0 == from }, "\n  was " + from + seen.filter { $0 != from }.map { "\n  now " + $0 }.joined()); seen = [] }

        await open("Three"); var was = drawn(); seen = []
        await type("Alpha. "); await atGmail("Alpha."); m.reload(); await settle(); still("the first save of an agent's draft moves nothing", was)
        await sync(); still("nor does fetching it", was); check("the open row is the open draft", m.open.map { name($0.key) } == "Row Three" && m.highlighted == m.open?.key)
        await type("Beta. "); await atGmail("Beta."); await sync(); still("later saves move nothing", was)
        await type("Gamma. "); await open("Four"); was = drawn(); seen = []; await atGmail("Gamma."); await wait("closed") { m.windows.isEmpty && m.closing.isEmpty }; await sync(); still("nor does going to another draft at once", was)
        await type("Delta. "); await open("Five"); was = drawn(); seen = []; await atGmail("Delta."); await wait("closed") { m.windows.isEmpty && m.closing.isEmpty }; await sync(); still("also if nothing had been saved yet", was)
        await snap(w, out.appendingPathComponent("70-steady.png"), also: m.writer?.web)

        // Someone else saves a draft, such as an agent or Alex's phone
        let two = m.threads.first { $0.subject == "Row Two" }!; g.agent(draft(subject: "Row Two", html: "<p>Changed</p>"), over: two.key.draft); seen = []; await sync()
        check("a draft changed elsewhere never drops out", !seen.isEmpty && seen.allSatisfy { $0.contains("Row Two") && $0.hasSuffix(" 6") }, seen.joined(separator: "\n")); check("and moves up, as it's new", m.threads.first?.subject == "Row Two", drawn())

        m.hasKeys = { false }; app.agents = Agents(m); func agent(_ s: String, _ body: String) async -> Int32 { let k = m.threads.first { $0.subject == "Row " + s }!.key; return await command(dir, ["draft", "edit", k.draft!, "--version", (try? m.store.draft(k.account, id: k.draft!))??.message ?? "", "--body", body], nil).0 }
        seen = []; check("an agent changes a draft that isn't open", await agent("Four", "Agent one") == 0); await sync(); check("it never drops out either", !seen.isEmpty && seen.allSatisfy { $0.contains("Row Four") && $0.hasSuffix(" 6") }, seen.joined(separator: "\n"))
        await open("One"); was = drawn(); seen = []; check("an agent changes the one that is", await agent("One", "Agent two") == 0); await sync(); still("that one stays in its place", was); check("and stays open", m.open?.subject == "Row One" && m.writer?.letter.html.contains("Agent two") == true)

        // Rows still go when they should
        await open("Three"); m.writer!.send(done: false); await wait("it's sent") { g.sent.count == 1 }; await wait("and leaves the list") { !m.threads.contains { $0.subject == "Row Three" } }; await sync(); check("for good", !drawn().contains("Three"), drawn())
        await open("One"); await type("Epsilon. "); await atGmail("Epsilon."); m.writer!.send(done: false); await wait("an edited one is sent") { g.sent.count == 2 }; await wait("and leaves too") { !m.threads.contains { $0.subject == "Row One" } }; await sync(); check("for good", !drawn().contains("One"), drawn())
        await open("Five"); await type("Zeta. "); await atGmail("Zeta."); m.writer!.discard(); await wait("a deleted one leaves") { !m.threads.contains { $0.subject == "Row Five" } }; await sync(); check("for good", !drawn().contains("Five"), drawn())
        m.go(.inbox); m.go(.drafts); check("coming back to Drafts puts the newest first", m.threads.map(\.date) == m.threads.map(\.date).sorted(by: >) && m.threads.first?.subject == "Row Four" && m.threads.dropFirst().first?.subject == "Row Two", drawn())
        g.hold = nil
    }
}
