import Foundation
@testable import MailCore

func summaryTests() async throws {
    func own(_ t: String? = nil, html: String? = nil) -> String { Summary.own(MessageBody(html: html, text: t, attachments: [])) }
    // Only what the email itself says
    equal("Gmail history is left out", own("Yes, go ahead.\r\n\r\nOn Mon, Jan 12, 2026 at 9:15 AM Pat Lee <pat@example.com>\r\nwrote:\r\n\r\n> Can we start?\r\n> Pat\r\n"), "Yes, go ahead.")
    equal("Outlook history is left out", own("Approved.\n\nFrom: Pat Lee <pat@example.com>\nSent: Monday, January 12, 2026 9:15 AM\nTo: Me\nSubject: Start\n\nCan we start?"), "Approved.")
    equal("an older Outlook divider too", own("Approved.\n-----Original Message-----\nCan we start?"), "Approved.")
    equal("answers between quoted lines are kept", own("See below.\n\nOn Mon, Pat wrote:\n> Which day?\nFriday.\n> Which gate?\nEast."), "See below.\n\nFriday.\nEast.")
    equal("a sentence that starts with On stays", own("On Friday we pour the slab.\nFrom: gate 2 to gate 4."), "On Friday we pour the slab.\nFrom: gate 2 to gate 4.")
    equal("HTML history is left out", own(html: "<style>p{}</style><div>Yes&nbsp;please.<br>Tuesday.</div><div class=\"gmail_quote\">On Mon, Pat wrote:<blockquote>Old</blockquote></div>"), "Yes please.\nTuesday.")
    equal("and Outlook's", own(html: "<p>Fine.</p><div style='border:none;border-top:solid #E1E1E1 1.0pt'><p><b>From:</b> Pat</p></div><p>Old</p>"), "Fine.")
    equal("an empty text part falls back to the HTML", own(" \n", html: "<p>Here.</p>"), "Here.")

    // What Claude is asked, and what is kept of the answer
    let r = try rig((0..<5).map { i in mail("t\(i)", thread: "t", subject: i == 0 ? "Lift" : "Re: Lift", text: "Words \(i)", minutesAgo: 600 - Double(i) * 60, files: i == 2 ? [("plan.pdf", "application/pdf", "A", nil)] : []) } + [mail("s0", thread: "s"), mail("s1", thread: "s")])
    r.g.agent(Data("From: Me <me@example.com>\r\nTo: pat@example.com\r\nSubject: Re: Lift\r\n\r\nUnsent words".utf8), thread: "t"); try await load(r)
    let k = ThreadKey(account: "me@example.com", id: "t"), t = try r.s.thread(k)!, emails = t.messages.filter { !$0.isDraft }
    let q = Summary.request(subject: t.subject, emails: emails, lines: ["t0": "Asks for Friday", "t1": "Agrees"]) { try? r.s.body($0.account, $0.id) }!
    check("new emails go whole", q.text.contains("Words 2") && q.text.contains("Files: plan.pdf") && q.text.contains("Words 4")); check("earlier ones go as their line", q.text.contains("Asks for Friday") && !q.text.contains("Words 0") && !q.text.contains("Words 1")); equal("numbers match the emails", q.ids, [3: "t2", 4: "t3", 5: "t4"])
    check("nothing to do, nothing to ask", Summary.request(subject: "", emails: emails, lines: Dictionary(uniqueKeysWithValues: emails.map { ($0.id, "x") }), body: { _ in nil }) == nil)
    equal("an answer is tidied, and strays are dropped", Summary.lines(Data(#"{"lines":[{"n":3,"line":" Sends\n the plan "},{"n":9,"line":"Nobody asked"},{"n":4,"line":" "}]}"#.utf8), q.ids), ["t2": "Sends the plan"])
    equal("nonsense gives no lines", Summary.lines(Data("hello".utf8), q.ids), [:])

    // Storage
    equal("only the long thread needs lines", try r.s.unsummarized(since: .distantPast), [k]); equal("an old one waits until Alex opens it", try r.s.unsummarized(since: Date()), [])
    try r.s.saveSummaries("me@example.com", ["t0": "A", "t1": "B", "gone": "C"]); equal("lines are stored for mail that exists", r.s.summaries(k), ["t0": "A", "t1": "B"])
    try r.s.delete(["t0"], account: "me@example.com"); equal("a line goes with its email", r.s.summaries(k), ["t1": "B"])
    equal("lines survive a restart", try Store(path: r.path).summaries(k), ["t1": "B"])

    // When it asks
    final class Fake: Summarizer, @unchecked Sendable {
        let l = NSLock(); var inputs: [String] = [], plan: [Result<String, SummaryProblem>] = []; var installed: Bool { true }
        var count: Int { l.withLock { inputs.count } }
        func answer(system: String, schema: String, input: String) async throws -> Data {
            let a = l.withLock { inputs.append(input); return plan.isEmpty ? nil : plan.removeFirst() }
            if let a { return Data(try a.get().utf8) }
            let ns = input.components(separatedBy: "Summarize these:")[1].matches(of: /(?m)^\[(\d+)\]/).map { Int($0.1)! }
            return try JSONSerialization.data(withJSONObject: ["lines": ns.map { ["n": $0, "line": "L\($0)"] as [String: Any] }])
        }
    }
    func until(_ what: String, _ f: () -> Bool) async { for _ in 0..<400 { if f() { return }; try? await Task.sleep(for: .milliseconds(10)) }; check("timed out: " + what, false) }
    func thread(_ n: Int, minutesAgo: Double) throws -> Store { let s = try rig().s; try s.save((0..<n).map { MessageParser.parse(mail("m\($0)", thread: "m", text: "Words \($0)", minutesAgo: minutesAgo + Double(n - $0))) }, account: "me@example.com"); return s }
    let m = ThreadKey(account: "me@example.com", id: "m")
    func queue(_ s: Store, _ f: Fake, on: Bool = true, settle: Double = 0, rest: Double = 0.05) -> SummaryQueue { SummaryQueue(store: s, claude: f, on: on, settle: settle, rest: rest, wrote: { _, _ in }, report: { _ in }) }
    do { let s = try thread(70, minutesAgo: 5), f = Fake(), q = queue(s, f); await q.changed(); await until("a very long thread") { s.summaries(m).count == 70 }; equal("a very long thread goes in parts", f.count, 3) }
    do { let s = try thread(4, minutesAgo: 0), f = Fake(), q = queue(s, f, settle: 1.5); try s.save([MessageParser.parse(mail("m9", thread: "m", text: "Just in", minutesAgo: 0))], account: "me@example.com"); await q.changed(); try await Task.sleep(for: .milliseconds(300)); equal("a fresh reply is given time", f.count, 0); await q.opened(m); await until("opening it") { s.summaries(m).count == 5 }; equal("unless Alex opens it", f.count, 1) }
    do { let s = try thread(4, minutesAgo: 20 * 1440), f = Fake(), q = queue(s, f); await q.changed(); try await Task.sleep(for: .milliseconds(150)); equal("old threads aren't asked about by themselves", f.count, 0); await q.opened(ThreadKey(account: "me@example.com", id: "m", draft: "d")); await until("an old thread") { s.summaries(m).count == 4 } }
    do { let s = try thread(4, minutesAgo: 5), f = Fake(), q = queue(s, f, on: false); await q.changed(); await q.opened(m); try await Task.sleep(for: .milliseconds(150)); equal("off means nothing is sent", f.count, 0); await q.turn(true); await until("turned on") { s.summaries(m).count == 4 } }
    do { let s = try thread(4, minutesAgo: 5), f = Fake(), q = queue(s, f); f.plan = [.failure(.failed), .failure(.signedOut)]; await q.changed(); await until("after two failures") { s.summaries(m).count == 4 }; equal("a failed call is tried again later", f.count, 3) }
    do { let s = try thread(4, minutesAgo: 5), f = Fake(), q = queue(s, f); f.plan = [.success("{}"), .success("{}"), .success("{}")]; await q.changed(); try await Task.sleep(for: .milliseconds(300)); equal("an email Claude won't label is left alone after two tries", f.count, 2) }

    // Running Claude Code itself, with a stand-in that reports what it was given
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mail-claude-" + UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func script(_ s: String) throws -> URL { let u = dir.appendingPathComponent(UUID().uuidString); try Data(("#!/bin/sh\n" + s).utf8).write(to: u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path); return u }
    func ask(_ s: String, input: String = "in", seconds: Double = 10) async -> Result<String, SummaryProblem> {
        do { return .success(String(decoding: try await ClaudeCode(folder: dir.appendingPathComponent("empty"), candidates: [script(s)], seconds: seconds).answer(system: "S", schema: "{}", input: input), as: UTF8.self)) } catch { return .failure(error as? SummaryProblem ?? .failed) } }
    setenv("ANTHROPIC_API_KEY", "key", 1); setenv("ANTHROPIC_AUTH_TOKEN", "key", 1); setenv("CLAUDE_CODE_USE_BEDROCK", "1", 1)
    equal("no key from the environment is passed on", await ask(#"printf '{"structured_output":{"keys":%s}}' "$(env | grep -c 'ANTHROPIC\|BEDROCK')""#), .success(#"{"keys":0}"#))
    equal("it gets no tools and keeps no record", await ask(#"t=0; n=0; while [ $# -gt 0 ]; do [ "$1" = --tools ] && [ -z "$2" ] && t=1; [ "$1" = --no-session-persistence ] && n=1; shift; done; printf '{"structured_output":{"ok":%s}}' "$t$n""#), .success(#"{"ok":11}"#))
    let big = String(repeating: "a", count: 300_000); equal("a long thread gets through", await ask(#"printf '{"structured_output":{"n":%d}}' "$(wc -c)""#, input: big), .success(#"{"n":300000}"#))
    equal("quitting before it reads is a failure, not a crash", await ask("exit 1", input: big), .failure(.failed)); equal("one that hangs is stopped", await ask("exec sleep 30", seconds: 0.3), .failure(.failed))
    equal("an ended sign-in is recognised", await ask(#"echo '{"is_error":true,"result":"Failed to authenticate: this login reached its time limit and cannot be renewed."}'; exit 1"#), .failure(.signedOut)); equal("so is a spent plan", await ask(#"echo '{"is_error":true,"api_error_status":429,"result":"You have hit your limit"}'"#), .failure(.limit))
    do { _ = try await ClaudeCode(folder: dir, candidates: []).answer(system: "", schema: "", input: ""); check("a missing program is noticed", false) } catch { check("a missing program is noticed", error as? SummaryProblem == .notInstalled) }
    for k in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK"] { unsetenv(k) }
}
