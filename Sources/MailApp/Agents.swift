import AppKit
import MailCore
import WebKit

/// Answers the `letterbox` command. Everything here goes through the same model, store and undo list as Alex's own keys.
/// Nothing here may send or schedule mail. That's Alex's alone, and the tests run every command to prove it.
@MainActor final class Agents {
    private let model: Model, socket: AgentSocket?
    init(_ m: Model) {
        model = m
        do { socket = try AgentSocket(path: AgentSocket.path(m.folder)) { [weak m] d in
            // Reading a large request happens here, so the window never waits for it.
            guard let r = try? JSONDecoder().decode(AgentRequest.self, from: d) else { return AgentAnswer.data(AgentError("other_build", "The command and the app are different builds. Ask \(Say.user) to quit Letterbox and open it again.")) }
            return await Agents.answer(m, r) } }
        catch { socket = nil; m.onToast("Agents can't reach the app. The letterbox command won't work until it's opened again.") }
    }
    func stop() { socket?.stop(); model.saveSynced() }
    private static func answer(_ m: Model?, _ r: AgentRequest) async -> Data {
        guard let m else { return AgentAnswer.data(AgentError("app_closed", "Letterbox is closing.")) }
        do { return AgentAnswer.data(try await m.agent(r)) } catch { return AgentAnswer.data(error) }
    }
    /// What `letterbox` does in Terminal or over SSH.
    nonisolated static func command(_ args: [String]) -> Never {
        var dir = Main.folder
        #if DEMO
        if let d = ProcessInfo.processInfo.environment["MAIL_FOLDER"] { dir = URL(fileURLWithPath: d) }
        #endif
        AgentCLI.run(args, folder: dir, names: Dictionary(Config.shared.accounts.map { ($0.email, $0.name) }, uniquingKeysWith: { a, _ in a }), broken: Main.broken)
    }
}

/// The editor's own page, out of sight. An agent's words, the signature and the quoted mail get the same cleaning and spacing as Alex's.
@MainActor private final class Scribe: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let web: WKWebView, world = WKContentWorld.world(name: "mail"), pictures = Pictures()
    private var loaded = false, stopped = false
    private init(_ m: Model, _ c: Carried) {
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .nonPersistent(); cfg.defaultWebpagePreferences.allowsContentJavaScript = false; cfg.setURLSchemeHandler(pictures, forURLScheme: "mailimg")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 560), configuration: cfg); super.init()
        pictures.model = m; pictures.local = { c.picture($0) }; web.navigationDelegate = self; cfg.userContentController.add(self, contentWorld: world, name: "mail")
        cfg.userContentController.addUserScript(WKUserScript(source: ThreadController.resource("compose.js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        web.loadHTMLString(ThreadController.resource("compose.html"), baseURL: nil)
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { !loaded && a.request.url?.absoluteString == "about:blank" ? .allow : .cancel }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { stopped = true }
    func userContentController(_ u: WKUserContentController, didReceive msg: WKScriptMessage) {}
    /// Fills in the letter's text. Returns what the editor can't keep.
    static func write(_ m: Model, _ l: inout Letter, _ c: Carried, _ source: [String: Any]) async throws -> [String] {
        let s = Scribe(m, c), end = Date().addingTimeInterval(15); while !s.loaded, !s.stopped, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        defer { s.web.configuration.userContentController.removeAllScriptMessageHandlers() }
        guard s.loaded, let d = try? await s.web.callAsyncJavaScript("return composeOpen(d)", arguments: ["d": source], in: nil, contentWorld: s.world) as? [String: Any], let html = d["html"] as? String else { throw AgentError("failed", "The editor couldn't write this draft. Nothing was changed. Try again.") }
        l.html = html; l.text = d["text"] as? String ?? ""; l.quoteHTML = d["quoteHTML"] as? String ?? ""; l.quoteText = d["quoteText"] as? String ?? ""; return d["lost"] as? [String] ?? []
    }
}

extension Model {
    private var reader: AgentReader { AgentReader(store, names: Dictionary(known.map { ($0.email, $0.name) }, uniquingKeysWith: { a, _ in a })) }
    private func engine(_ a: String) throws -> SyncEngine { guard let e = engines[a] else { throw AgentError("sign_in", "That account isn't signed in. Ask \(Say.user) to sign in under Settings > Accounts.") }; return e }
    private func gmail(_ e: any Error, _ what: String) -> AgentError { AgentError("gmail", "\(what) \(AgentAnswer.reason(e)).") }

    func agent(_ r: AgentRequest) async throws -> [String: Any] {
        _ = try r.spec(); var d: [String: Any]
        switch r.command {
        case "status":
            d = try reader.status(); d["accounts"] = (d["accounts"] as? [[String: Any]])?.map { x in var x = x; let a = x["email"] as? String ?? ""
                x["state"] = switch statuses[a] { case .idle: "in step with Gmail"; case .loading: "downloading"; case .offline: "no connection"; case .signInNeeded: "needs \(Say.user) to sign in"; case .problem: "trouble"; case nil: "unknown" }
                if let t = syncedAt[a] { x["as_of"] = AgentAnswer.time(t) }; return x }
        case "search": d = try await look(r)
        case "attachment":
            let (m, x) = try reader.attachment(r)
            _ = try engine(m.account); let u: URL; do { u = try await file(m, part: x.partId) } catch { throw gmail(error, "The file couldn't be downloaded.") }
            d = ["path": try AgentReader.neutral(u).path]
        case "draft new": d = try await draftNew(r)
        case "draft reply": d = try await draftReply(r)
        case "draft edit": d = try await draftEdit(r)
        case "draft delete":
            try await knows(draft(r).0.account)
            let (s, m, _) = try draft(r); d = try changed([Change(account: s.account, ids: [m.id], add: [Label.trash], remove: [], draft: true)], "draft deleted", m.subject)
        case "done": d = try archive(r)
        case "label": d = try label(r)
        case "pin":
            let t = try reader.find(thread: r.words[0], r), off = r.on("off"), ids = off ? t.messages.map(\.id) : t.starred ? [] : t.messages.last { !$0.isDraft }.map { [$0.id] } ?? []
            d = try changed([Change(account: t.key.account, ids: ids, add: off ? [] : [Label.starred], remove: off ? [Label.starred] : [])], off ? "unpinned" : "pinned", t.subject)
        case "undo":
            func step() throws -> Step { guard let s = agentStep(r.words[0]) else { throw AgentError("not_found", "There's no such change to undo. It may be undone already, or the app was opened again since. Changes \(Say.user) made can't be undone here.") }; return s }
            for a in Set(wouldTrash(try step()).map(\.account)) { try await knows(a); if wouldTrash(try step()).contains(where: { !store.live($0.account, message: $0.message) }) { try? await engine(a).syncOnce() } }
            do { if let id = try takeBack(try step()) { d = ["changed": true, "undo": id] } else { d = ["changed": false] } } catch let e as AgentError where e.code != "not_found" { throw AgentError(e.code, e.message + ". Nothing was undone. Read it again.") }
        case "show": d = try await show(r)
        case "current": d = now()
        default: guard let x = try reader.answer(r) else { throw AgentError("unknown_command", "There's no such command. See letterbox --help.") }; d = x }
        d["app_open"] = true; return d
    }

    // MARK: Reading
    private func look(_ r: AgentRequest) async throws -> [String: Any] {
        _ = try reader.limit(r); if try reader.enough(r) { return try reader.found(r, complete: true) }
        let q = SearchQuery(r.words[0]); var all: [MailThread] = [], whole = !q.spam
        for a in try reader.accounts(r) {
            let g: (ids: [String], more: Bool); do { g = try await engine(a).search(r.words[0]) } catch let e as AgentError { throw e } catch { throw gmail(error, "Gmail has to answer that search, and it couldn't be asked.") }
            whole = whole && !g.more; let t = try store.threads(withMessages: g.ids, account: a, trash: q.trash), have = Set(t.map(\.key))
            all += t; if q.local { all += try store.threads(.search(r.words[0]), account: a, limit: 101).filter { !have.contains($0.key) } }
        }
        return try reader.found(r, all, complete: whole)
    }
    /// What Alex has in front of him.
    private func now() -> [String: Any] {
        func one(_ w: Writer) -> [String: Any] {
            let l = w.letter; var d: [String: Any] = ["account": reader.name(l.account), "changed": !w.untouched, "own_window": w.window != nil]
            if let v = l.version ?? l.replaces { d["version"] = v; if let s = (try? store.draft(l.account, message: v)) ?? nil { d["draft"] = s.id } }; if let t = l.thread { d["thread"] = t }; return d
        }
        var d: [String: Any] = ["view": view.title, "ticked": threads.filter { checked.contains($0.key) }.map(\.key.id), "writing": writers.map(one), "app_in_front": hasKeys()]
        if case .search = view { d["search"] = query }
        if let o = open { d["open"] = ["thread": o.key.id, "account": reader.name(o.key.account), "link": "letterbox://thread/\(o.key.id)", "untrusted": ["subject": o.subject]] as [String: Any] }
        return d
    }

    // MARK: Changes
    /// Makes a change with a step Alex can take back with Z, and tells him what it was.
    private func changed(_ c: [Change], _ what: String, _ subject: String) throws -> [String: Any] {
        guard let id = done(try store.perform(c.filter { !$0.ids.isEmpty }), note: note(what, subject), agent: true) else { return ["changed": false] }
        return ["changed": true, "undo": id]
    }
    private func note(_ what: String, _ subject: String) -> String { let s = subject.isEmpty ? "(no subject)" : subject; return "Agent: \(what), “\(s.count > 50 ? String(s.prefix(49)) + "…" : s)”" }
    private func archive(_ r: AgentRequest) throws -> [String: Any] {
        let t = try reader.find(thread: r.words[0], r), all = t.messages.filter { !$0.isDraft }
        guard AgentReader.saw(r["seen"] ?? "", t) else { throw AgentError("changed", "The thread has a message you weren't given yet, so nothing was archived. Read the thread again and use its new \"seen\".") }
        // The list moves up under Alex, but what he's reading stays in front of him.
        if open == nil, highlighted == t.key, let b = below(t.key) { highlight(b) }
        return try changed([Change(account: t.key.account, ids: all.map(\.id), add: [], remove: [Label.inbox] + (store.labelID(t.key.account, Label.aside).map { [$0] } ?? []))], "done", t.subject)
    }
    private func label(_ r: AgentRequest) throws -> [String: Any] {
        let t = try reader.find(thread: r.words[0], r), a = t.key.account, add = r.options["add"] ?? [], off = r.options["remove"] ?? []
        guard !(add + off).isEmpty else { throw AgentError("usage", "Say what to --add or --remove.") }
        guard !(add + off).contains(where: { $0.caseInsensitiveCompare(Label.aside) == .orderedSame }) else { throw AgentError("no_label", "Set Aside is a place and not a label here. done takes an email out of it.") }
        // Only labels Alex made. Trash, Spam and the inbox are labels to Gmail too, and they aren't for this command.
        func id(_ n: String) throws -> String { guard let i = store.labelID(a, n) else { throw AgentError("no_label", "That account has no label called that. \"labels\" has the ones there are.", ["labels": store.labels().filter { $0.account == a && $0.user }.map(\.name)]) }; return i }
        let on = try add.map(id), gone = try off.map(id); guard Set(on).isDisjoint(with: gone) else { throw AgentError("usage", "The same label can't be added and removed.") }
        return try changed([Change(account: a, ids: t.messages.filter { !$0.isDraft }.map(\.id), add: on, remove: gone)], (add.map { "added " + $0 } + off.map { "removed " + $0 }).joined(separator: ", "), t.subject)
    }

    // MARK: Drafts
    private func people(_ r: AgentRequest, _ l: inout Letter) throws {
        if let v = r["to"] { l.to = v }; if let v = r["cc"] { l.cc = v }; if let v = r["bcc"] { l.bcc = v }
        if let v = r["subject"] { l.subject = v.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        guard r["to"] ?? r["cc"] ?? r["bcc"] == nil || l.unclear.isEmpty else { throw AgentError("bad_address", "Someone in To, Cc or Bcc isn't one whole address. Write each as name@example.com or Name <name@example.com>, with commas between them. A name with a comma goes in double quotes.") }
    }
    /// The words as the editor's page takes them, or nil if there are none.
    private func words(_ r: AgentRequest) throws -> String? {
        guard let b = r["body"] else { return nil }
        guard b.count <= AgentWords.limit else { throw AgentError("too_large", "The body is longer than \(AgentWords.limit) characters.") }
        return AgentWords.html(b, markdown: r.on("markdown"))
    }
    private func attach(_ r: AgentRequest, _ l: Letter, _ c: inout Carried) throws {
        c.files += r.files.map { Carried.part($0.data, name: $0.name) }
        guard r.files.isEmpty || c.size(in: l.html + l.quoteHTML) <= Carried.limit else { throw AgentError("too_large", "Files on one message can't total more than \(Carried.limit / 1_000_000) MB.") }
    }
    private func from(_ r: AgentRequest, _ a: String) throws -> Address? {
        guard let f = r["from"]?.lowercased() else { return nil }; let all = store.sendAs(a)
        if let s = all.first(where: { $0.email.lowercased() == f }) { return sender(a, s) }; if all.isEmpty, f == a.lowercased() { return sender(a, nil) }
        throw AgentError("bad_address", "That account can't send from that address. status lists the ones it can, as send_from.")
    }
    private func signature(_ l: Letter) -> String? { store.sendAs(l.account).first { $0.email.lowercased() == l.from.email.lowercased() }?.signature.flatMap { $0.isEmpty ? nil : $0 } }

    private func draftNew(_ r: AgentRequest) async throws -> [String: Any] {
        var a = try reader.accounts(r)
        if a.count > 1, let f = r["from"]?.lowercased() { a = a.filter { store.allowed($0).contains(f) } }
        guard a.count == 1 else { throw AgentError("usage", "Say which account it goes from: --account \(accounts.map(reader.name).joined(separator: " or --account ")).") }
        var l = Letter(account: a[0], kind: .new, from: try from(r, a[0]) ?? sender(a[0], store.sendAs(a[0]).first)), c = Carried(); try people(r, &l)
        var s: [String: Any] = ["mode": "new", "words": try words(r) ?? ""]; if !r.on("no-signature"), let g = signature(l) { s["signature"] = g }
        _ = try await Scribe.write(self, &l, c, s); try attach(r, l, &c); return try await keep(l, c, "draft written", nil)
    }
    private func draftReply(_ r: AgentRequest) async throws -> [String: Any] {
        let t = try reader.find(thread: r.words[0], r); var m = t.messages.last { !$0.isDraft }
        if let id = r["message"] { m = t.messages.first { $0.id == id && !$0.isDraft } }
        guard let m, let b = try store.body(m.account, m.id), var (l, s) = answer(r.on("all") ? .all : .reply, m, b) else { throw AgentError("not_found", "There's no such message in that thread to answer.") }
        if let f = try from(r, m.account) { l.from = f }; try people(r, &l)
        var c = Carried(); if b.attachments.contains(where: \.inline) { do { c = Carried(Mime(try await engine(m.account).raw(m.id)), files: false) } catch let e as AgentError { throw e } catch { throw gmail(error, "The pictures in the mail to quote couldn't be fetched.") } }
        s["words"] = try words(r) ?? ""; if !r.on("no-signature"), let g = signature(l) { s["signature"] = g }
        _ = try await Scribe.write(self, &l, c, s); try attach(r, l, &c); return try await keep(l, c, "reply drafted", nil)
    }
    private func draftEdit(_ r: AgentRequest) async throws -> [String: Any] {
        guard !r.files.isEmpty || ["to", "cc", "bcc", "subject", "body", "from"].contains(where: r.on) || r.on("no-signature") else { throw AgentError("usage", "Say what to change: --to, --cc, --bcc, --subject, --body or --attach.") }
        guard r["body"] != nil || !r.on("no-signature") && !r.on("markdown") else { throw AgentError("usage", "--markdown and --no-signature go with --body.") }
        try await knows(draft(r, open: true).0.account)
        let (d, x, _) = try draft(r, open: true), out = Outgoing(d.raw, allowed: store.allowed(d.account)), no = "Nothing was changed. Write a new draft and delete this one, or leave it to \(Say.user)."
        guard out.more == 0 else { throw AgentError("cant_edit", "This draft has a part the editor can't show, which a change would lose. " + no) }
        // Alex's editor doesn't open one that can be read in two ways either.
        guard Set(out.problemCodes).isSubset(of: ["no_recipients", "from_not_allowed"]) else { throw AgentError("cant_edit", "This draft has an address line or a part that isn't clear, and a change would have to guess. " + no, ["problems": out.problemCodes]) }
        var (l, c, s) = reopened(d, out); try people(r, &l); if let w = try words(r) { s["words"] = w; s["unsigned"] = r.on("no-signature") }
        let lost = try await Scribe.write(self, &l, c, s); guard lost.isEmpty else { throw AgentError("cant_edit", "The editor can't keep \(lost.joined(separator: " or ")) in this draft. " + no) }
        try attach(r, l, &c)
        guard Letter.keeps(d.raw, in: l.raw(c), but: Set(["to", "cc", "bcc", "subject"].filter(r.on))) else { throw AgentError("cant_edit", "This draft has an address, a header or a file that a change would lose. " + no) }
        // Alex may have opened it, or it may have changed, while the words were written out.
        guard let w = writer, w.covers(x) else { return try await keep(l, c, "draft changed", d) { _ = try self.draft(r) } }
        // It's on his screen. With the cursor in it he may be about to type, and then those keys would be lost.
        let end = Date().addingTimeInterval(10); while w.untouched, hasKeys(), w.hasFocus(keyWindow()?.firstResponder), sinceInput() < 2 { guard Date() < end else { throw AgentError("busy", "\(Say.User) is working in this draft, so nothing was changed. Try again later.") }; try await Task.sleep(for: .milliseconds(200)) }
        guard await w.hold() else { throw typed }
        do { return try await keep(l, c, "draft changed", d, w) { _ = try self.draft(r, held: w) } } catch { if w.next == nil { w.release() }; throw error }
    }
    /// Before a draft is changed or deleted, the server is asked what's scheduled, in case Alex did that on his other Mac a moment ago.
    private func knows(_ a: String) async throws { guard await (try engine(a)).knowsLater() else { throw AgentError("unknown_schedule", "\(Say.Host) can't be reached, so it isn't known whether \(Say.user) has scheduled this draft. Nothing was changed. Try again later.") } }
    /// The draft a request names, if it's still the version the agent read and nobody is busy with it.
    /// With `open` it may be on Alex's screen, as long as he hasn't typed in it. `held` is the editor that keeps still for this change.
    private func draft(_ r: AgentRequest, open: Bool = false, held: Writer? = nil) throws -> (StoredDraft, MailMessage, MailThread) {
        let all = try reader.accounts(r).compactMap { try store.draft($0, id: r.words[0]) }
        guard let d = all.first, let m = try store.threads(withMessages: [d.message], account: d.account).first, let x = m.messages.first(where: { $0.id == d.message }) else { throw AgentError("not_found", "There's no draft with that ID. A draft gets a new ID when \(Say.user) or an agent first changes it. Find it with drafts.") }
        guard all.count == 1 else { throw AgentError("ambiguous", "Both accounts have a draft with that ID. Add --account.") }
        guard d.message == r["version"] else { throw AgentError("changed", "This draft has changed since you read it. Read it again and use its new version.") }
        if store.sendState(d.account, message: d.message) != nil || leaving.contains(d.message) { throw AgentError("sending", "\(Say.User) has sent this draft, or is sending it now. Leave it.") }
        if store.later(d.account, draft: d.id, message: d.message) != nil { throw AgentError("scheduled", "\(Say.User) has scheduled this draft, so it stays as it is. Ask \(Say.user) to cancel that first.") }
        let on = writers.filter { $0.covers(x) }, mine = on.allSatisfy { $0 === writer && $0.untouched && (open || $0 === held) }
        if store.newer(d.account, message: d.message) != nil || beingSaved(x) || !mine { throw on.contains { !$0.untouched } || on.isEmpty ? typed : AgentError("open_in_editor", "\(Say.User) has this draft open right now, so that can't be done from here. A change with draft edit can.") }
        return (d, x, m)
    }
    private var typed: AgentError { AgentError("open_in_editor", "\(Say.User) has typed in this draft, and it's still open or being saved, so nothing was changed. Once \(Say.user) has gone to another email, read it again and use its new version.") }
    /// Saves to Gmail and answers with what Alex would see. `old` is the version this one takes the place of. It goes to Trash, so Undo can bring it back.
    /// `still` runs last before it's stored, and throws if this mustn't happen any more.
    private func keep(_ l: Letter, _ c: Carried, _ what: String, _ old: StoredDraft?, _ w: Writer? = nil, _ still: () throws -> Void = {}) async throws -> [String: Any] {
        guard l.raw(c).count <= 35_000_000 else { throw AgentError("too_large", "With its files and pictures, this is too large for Gmail.") }
        let e = try engine(l.account), said = note(what, l.subject); await e.writing(l.id, true); let d: StoredDraft
        do { try still(); try store.keep(l, c, saved: false) } catch { try? store.forget(letter: l.id); await e.writing(l.id, false); throw error }
        // Until Gmail answers, this belongs to the agent. If Alex opens the draft now, he waits for it, as he does for a save of his own. So he never types in words that are taken away again when the save fails.
        closing.insert(l.id)
        func free() async { closing.remove(l.id); await e.writing(l.id, false); if let w, w.next == nil { w.release() }; if let old, open?.messages.contains(where: { $0.id == old.message }) == true { refreshReview(); onThread() } }
        do { d = try await e.save(letter: l.id) } catch {
            // With no answer, Gmail may have it. The app keeps looking and finishes it, so trying again would make two.
            if ((try? store.words(l.id)) ?? nil)?.0.unsure == true { unheard(l.id, l.account, old: old?.message, note: said); if let w, writer === w { writer = nil; w.drop() }; await free(); throw AgentError("no_answer", "Gmail didn't answer, so it isn't known whether this was saved. The app finishes it by itself. Look at drafts in a few minutes before you try again.") }
            try? store.forget(letter: l.id); await free(); throw gmail(error, "Nothing was saved.")
        }
        w?.next = d.message
        let id = saved(l.account, d.message, old: old?.message, note: said, draft: old.map { ($0.id, d.id) }); await free(); try? await e.syncOnce(); reload()
        let t = try store.thread(ThreadKey(account: l.account, id: d.thread)), known = t?.messages.filter { !$0.isDraft }.flatMap { [$0.from] + $0.to + $0.cc + $0.bcc }.map { $0.email.lowercased() } ?? []
        let o = Outgoing(d.raw, allowed: store.allowed(l.account), known: known.isEmpty ? nil : Set(known)), others = (t?.drafts ?? 1) - 1
        var a = reader.written(d, o, others: others); a["undo"] = id; return a
    }

    // MARK: Alex's screen
    /// Alex is in the middle of something a change of email would spoil: his next keys would go to another one.
    private var busy: Bool { guard hasKeys() else { return false }; if sinceInput() < 2 { return true }; guard let f = keyWindow()?.firstResponder else { return false }; return f is NSTextView || writers.contains { $0.hasFocus(f) } }
    private func show(_ r: AgentRequest) async throws -> [String: Any] {
        let id = r.words[0], d = try reader.accounts(r).compactMap { try store.draft($0, id: id) }.first, t = try d == nil ? reader.find(thread: id, r) : nil
        let end = Date().addingTimeInterval(10); while busy { guard Date() < end else { throw AgentError("busy", "\(Say.User) is busy in Letterbox, so nothing was opened. Try again later, or give \(Say.user) the link.") }; try await Task.sleep(for: .milliseconds(200)) }
        // Nothing below waits, so Alex can't have begun something meanwhile.
        if let d {
            let k = ThreadKey(account: d.account, id: d.thread, draft: d.id); guard store.live(d.account, message: d.message), let it = try store.thread(k) else { throw AgentError("not_found", "That draft isn't there any more. Find it with drafts.") }
            offer {
                if let a = account, a != d.account { setAccount(nil) }
                let place = store.later(d.account, draft: d.id, message: d.message) == nil ? MailView.drafts : .scheduled; if view != place { go(place) } else { reload() }
                // The list can be shorter than all there is, so it opens even without a row.
                if open?.key != k { setOpen(threads.first { $0.key == k } ?? it); onList() }
            }
        } else if let t { offer { visit(t) } }
        onFront(); return ["shown": open?.key.id ?? ""]
    }
}
