import AppKit
import MailCore
import SwiftUI

/// The draft on screen, and what will happen if Alex sends it.
struct Review: Equatable {
    var draft: StoredDraft, out: Outgoing, others = 0
    var state: SendState?
    /// The server has this draft, or had it.
    var later: LaterJob?
    /// What the page couldn't show.
    var cut = 0, webPictures = 0
    var notes: [String] {
        var n = out.notes
        if cut > 0 { n.append("It has \(cut) part\(cut == 1 ? "" : "s") that can't be shown here") }
        if webPictures > 0 { n.append("It has \(webPictures) picture\(webPictures == 1 ? "" : "s") from the web that you haven't seen") }
        return n
    }
}

extension Model {
    // MARK: The draft under review
    func refreshReview() {
        // An agent is changing the draft on screen. The editor stays as it is until this Mac has the new version, and then goes on with that.
        if let w = writer, w.held {
            guard let n = w.next, let d = open?.draft, d.id != w.letter.replaces else { onReview(); return }
            if d.id != n || job(d) != nil || leaving.contains(n) { writer = nil; w.drop() } else if beingSaved(d) { onReview(); return }
        }
        // Scheduled, perhaps on Alex's other Mac, so it's shown as it will go and not as something to type in.
        if let w = writer, !w.held, w.untouched, let t = open, let d = t.draft, job(d) != nil { writer = nil; w.drop() }
        // The draft was replaced, sent or deleted before Alex typed in it, so its editor goes too.
        if let w = writer, !w.held, w.untouched, open?.draft?.id != w.letter.replaces || leaving.contains(w.letter.replaces ?? "") { writer = nil; w.drop() }
        if writer == nil, let t = open, let d = t.draft, !leaving.contains(d.id), !beingSaved(d), resume(d) { review = nil; onReview(); return }
        guard let t = open, let d = t.draft, !leaving.contains(d.id), !beingSaved(d), writer.map({ $0.untouched || !$0.covers(d) }) ?? true else { review = nil; onReview(); return }
        guard let s = try? store.draft(d.account, message: d.id) else { review = nil; onReview(); return }
        let state = store.sendState(d.account, message: d.id), later = store.later(d.account, draft: s.id, message: s.message)
        if review?.draft == s { review!.state = state; review!.later = later; review!.others = t.drafts - 1; openEditor(t); onReview(); return }
        let people = t.messages.filter { !$0.isDraft }.flatMap { [$0.from] + $0.to + $0.cc + $0.bcc }.map { $0.email.lowercased() }
        review = Review(draft: s, out: Outgoing(s.raw, allowed: store.allowed(d.account), known: people.isEmpty ? nil : Set(people)), others: t.drafts - 1, state: state, later: later)
        if let k = looked[d.id] { review!.cut = k.0; review!.webPictures = k.1 }
        openEditor(t); onReview()
    }
    /// A draft opens ready to type in. One the editor can't show whole, or that can't go as it is, opens as a card.
    private func openEditor(_ t: MailThread) {
        let w = writer; guard w == nil || w!.next != nil else { return }
        if let r = review, r.state == nil, r.later == nil, r.out.problems.isEmpty, r.out.more == 0, !sealed.contains(r.draft.message) { drawn = nil; editDraft(t, quiet: true) } else if let w { writer = nil; w.drop() }
    }
    private func job(_ d: MailMessage) -> LaterJob? { ((try? store.draft(d.account, message: d.id)) ?? nil).flatMap { store.later(d.account, draft: $0.id, message: $0.message) } }
    /// Alex left this draft a moment ago and his changes are still on their way to Gmail. Until then the stored version is out of date.
    func beingSaved(_ d: MailMessage) -> Bool { windows.contains { $0.detached && $0.covers(d) } || store.newer(d.account, message: d.id).map(closing.contains) ?? false }
    /// Alex changed this draft without a connection, or the app quit before the change reached Gmail. His version opens, and not the older one Gmail has.
    private func resume(_ d: MailMessage) -> Bool {
        guard let id = store.newer(d.account, message: d.id), !writers.contains(where: { $0.letter.id == id }) else { return false }
        guard let x = try? store.letter(id) else { return false }   // its files can't be read, so nothing goes until Alex decides
        var l = x.0; l.kind = .edit; drawn = nil
        begin(l, x.1, ["mode": "edit", "id": d.id, "html": l.html + l.quoteHTML, "quoteText": l.quoteText], quiet: true, resumed: true); return true
    }
    /// The page has this version's contents ready. Sending waits for `shown`, which comes after it.
    func inspected(_ id: String, cut: Int, blocked: Int) { looked[id] = (cut, blocked); if review?.draft.message == id { review!.cut = cut; review!.webPictures = blocked; onReview() } }

    /// Alex pressed Send and nothing here stands in its way, so the message leaves the screen at once. Gmail hears of it in the background.
    func depart(_ w: Writer, from t: MailThread?, row: Bool, done: Bool, next: ThreadKey?) {
        if done, !row, let t { clearing.insert(t.key) }
        if let x = w.window { x.orderOut(nil); return }
        writer = nil; w.detach(); windows.append(w); if row || done { advance(to: next) } else { refreshReview(); onThread(); onList() }
    }
    /// It didn't go. If Alex is still where he wrote it, the editor opens there again. The keyboard stays where it is.
    func takeBack(_ w: Writer) -> Bool {
        guard writer == nil, let t = open, t.key.draft == nil, t.key == w.from else { return false }
        windows.removeAll { $0 === w }; w.attach(); writer = w; refreshReview(); onThread(); return writer === w
    }
    /// Before the app quits: messages on their way get time to arrive, and words are on disk. False if Alex has to see something first, or would rather stay.
    func quit(patience: Double = 15) async -> Bool {
        let n = failures, by = Date().addingTimeInterval(patience)
        while going, failures == n, Date() < by { try? await Task.sleep(for: .milliseconds(50)) }
        if failures != n { return false }
        if going, !confirm("A message is still on its way", "Gmail hasn't answered yet. If you quit now, it may not go. It will be in Drafts or the Outbox next time.", "Quit anyway") { return false }
        for w in writers { if await !w.quit() { return false } }; return true
    }

    func sendReviewed(done: Bool) {
        if review == nil, let k = open?.key, windows.contains(where: { $0.away && $0.from == k }) { return }   // a second press, while the first is on its way
        guard let t = open, let r = review else { if !threads.isEmpty, view == .drafts, open == nil { onToast("Open the draft first") } else { onToast("There's no draft here to send") }; return }
        let id = r.draft.message
        guard drawn == id else { return }   // not fully on screen yet
        if let p = r.out.problems.first { onToast("Can't send: " + p); cue(.stopped); return }
        if r.state != nil { onToast("It isn't known whether this already went. See the Outbox."); openOutbox(); return }
        if let j = r.later, j.busy { onToast(j.state == .sending ? "It's being sent right now" : "First say whether it went"); return }
        if !r.notes.isEmpty, agreed != id { agreed = id; onReview(); onToast(r.notes[0] + ". Press Send again to send anyway."); cue(.stopped); return }
        guard let e = engines[t.key.account], !leaving.contains(id) else { return }
        let also = done ? doneChange(t) : []
        let under = done ? below(t.key) : nil, next = after(t.key), clears = done && t.key.draft == nil; leaving.insert(id); if clears { clearing.insert(t.key) }
        if t.key.draft != nil { advance(to: next) } else if done { advance(to: under) } else { refreshReview(); onThread() }
        onToast("Sending")
        @MainActor func settled() { leaving.remove(id); if clears { clearing.remove(t.key) }; reload(); if open?.key == t.key { refreshReview(); onThread() } }
        Task {
            // The server has to let go of it first. Otherwise it could go twice.
            if let j = r.later, await !unschedule(j) { failures += 1; cue(.stopped); settled(); return }
            do { try await e.send(r.draft, after: also, again: knowsItWent(r)) { settled(); self.sent(done, also) } }
            catch { if [.changed, .went].contains(error as? SendError) { try? await e.syncOnce() }; if error as? SendError == .earlier { toldItWent.insert(id) }; sendFailed(error); settled() }
        }
    }
    /// Gmail has it.
    func sent(_ done: Bool, _ also: [Change]) { filed(also); cue(.sent); onToast(also.isEmpty ? done ? "Sent and done" : "Sent" : "Sent and done" + undoDone) }
    /// Alex has read that another version of this already went, and sends this one all the same.
    func knowsItWent(_ r: Review) -> Bool { r.notes.contains(Outgoing.went) || toldItWent.contains(r.draft.message) || r.later?.why == "another" }
    static let wentAlready = "It had already gone, from your other Mac or from \(Say.host), so it didn't go again."
    func sendFailed(_ e: Error) {
        if e as? SendError != .went { failures += 1; cue(.stopped) }
        switch e as? SendError {
        case .changed: onToast("Not sent. Someone changed that draft after you read it. The new version is in Drafts.")
        case .already: onToast("Not sent again. That version has already gone, is scheduled, or its result isn't known yet.")
        case .went: onToast(Self.wentAlready)
        case .earlier: onToast("Not sent. \(Outgoing.went), from your other Mac or from \(Say.host). Open it and press Send again to send this one too.")
        case .newer: onToast("Not sent. \(SyncEngine.reason(SendError.newer)).")
        case .blocked(let p): onToast("Not sent: " + (p.first ?? ""))
        case .refused(let why): onToast("Not sent. \(why). The draft is still here.")
        case nil: onToast("Not sent. \(SyncEngine.reason(e)). The draft is still here.")
        case .unknown: onToast("Gmail didn't answer, so it isn't known whether this went. It's in the Outbox.") }
        onStatus()
    }
    /// Archives what Alex has seen. A reply that lands meanwhile stays.
    /// Each change names only labels its messages have, so undoing it gives back exactly those.
    func doneChange(_ t: MailThread) -> [Change] {
        let off = [Label.inbox] + (store.labelID(t.key.account, Label.aside).map { [$0] } ?? [])
        return Dictionary(grouping: t.messages.filter { !$0.isDraft && seenNow.contains($0.id) }) { m in off.filter(m.labels.contains) }.filter { !$0.key.isEmpty }.map { Change(account: t.key.account, ids: $0.value.map(\.id), add: [], remove: $0.key) }
    }
    /// Whether Send and Done would archive anything in the open email.
    var canArchive: Bool { open.map { !doneChange($0).isEmpty } ?? false }
    /// The row to go to when this one leaves the list.
    func after(_ k: ThreadKey) -> ThreadKey? { let i = threads.firstIndex { $0.key == k } ?? 0; return (threads[min(i + 1, threads.count)...].first ?? threads[..<min(i, threads.count)].last)?.key }
    /// Closes the open draft and opens the next one, or goes back to the list after the last.
    func advance(to next: ThreadKey?) { setOpen(nil); reload(); if let next, let t = threads.first(where: { $0.key == next }) { setOpen(t) }; onList() }
    func discardOpen() { if let w = writer, w.letter.kind == .edit, !w.untouched { w.discard() } else { discardDrafts() } }
    func discardDrafts() {
        if let w = writer, w.held { w.discard(); return }
        let ts: [MailThread] = open.map { [$0] } ?? targets, ds = ts.compactMap(\.draft).filter { store.sendState($0.account, message: $0.id) == nil }
        guard !ds.isEmpty else { onToast("There's no draft here to delete"); return }
        let jobs = ds.compactMap(job)
        if !jobs.isEmpty {
            if jobs.contains(where: \.busy) { onToast("It may already have gone, so it can't be deleted yet"); return }
            Task { for j in jobs { if await !unschedule(j) { return } }; reload(); discard(ts, ds) }
        } else { discard(ts, ds) }
    }
    private func discard(_ ts: [MailThread], _ ds: [MailMessage]) {
        let k = open?.key; checked = []
        if let k, k.draft != nil, ts.contains(where: { $0.key == k }) { let next = after(k); leaving.formUnion(ds.map(\.id)); advance(to: next); ds.forEach { leaving.remove($0.id) } }
        perform(Dictionary(grouping: ds, by: \.account).map { Change(account: $0.key, ids: $0.value.map(\.id), add: [Label.trash], remove: [], draft: true) }, note: ds.count == 1 ? "Draft deleted" : "\(ds.count) drafts deleted")
    }

    // MARK: Writing
    func write(_ kind: Letter.Kind, message id: String? = nil) {
        if kind == .new { startNew(); return }
        if kind == .edit, writer == nil, review?.later != nil { cancelAndEdit(); return }
        if let w = writer, kind == .edit || !w.untouched { w.focus(); return }
        guard let t = open else { onToast("Open an email first"); return }
        if kind == .edit { editDraft(t); return }
        guard let m = id.flatMap({ i in t.messages.first { $0.id == i } }) ?? t.messages.last(where: { !$0.isDraft }), let b = try? store.body(m.account, m.id), let (l, source) = answer(kind, m, b) else { onToast("There's nothing here to answer"); return }
        let needs = b.attachments.contains { kind == .forward || $0.inline }, ask = UUID(); composing = ask
        if !needs { begin(l, Carried(), source); return }
        onToast("Getting the files")
        Task { do { guard let e = engines[m.account] else { return }; let raw = try await e.raw(m.id); guard composing == ask, open?.key == t.key, writer?.untouched ?? true else { return }   // Alex has started something else meanwhile
            onToast(""); do { begin(l, Carried(Mime(raw), files: kind == .forward), source) } } catch { onToast("Could not get this email's files. Check the connection and try again.") } }
    }
    /// The letter that answers or forwards this message, and what the editor starts from.
    func answer(_ kind: Letter.Kind, _ m: MailMessage, _ b: MessageBody) -> (Letter, [String: Any])? {
        guard let info = try? store.replyInfo(m.account, m.id) else { return nil }
        let all = store.sendAs(m.account), was = m.to + m.cc
        let chosen = all.first { s in was.contains { $0.email.lowercased() == s.email.lowercased() } || m.from.email.lowercased() == s.email.lowercased() } ?? all.first
        var l = Letter(account: m.account, kind: kind, from: sender(m.account, chosen))
        if kind != .forward {
            // Only Gmail's own mark says Alex sent it. Anyone can write his address in the From line.
            let fromMe = m.labels.contains(Label.sent), every = fromMe ? m.to : info.replyTo.isEmpty ? [m.from] : info.replyTo, mine = own.union(store.allowed(m.account))
            var seen = Set<String>(); let once = every.filter { seen.insert($0.email.lowercased()).inserted }, others = once.filter { !mine.contains($0.email.lowercased()) }, to = others.isEmpty ? once : others
            seen.formUnion(mine); l.to = to.map(\.typed).joined(separator: ", ")
            if kind == .all { l.cc = ((fromMe ? [] : m.to) + m.cc).filter { seen.insert($0.email.lowercased()).inserted }.map(\.typed).joined(separator: ", ") }
            l.thread = m.threadId
            if !info.messageID.isEmpty { l.headers = [["In-Reply-To", info.messageID], ["References", (info.references + " " + info.messageID).trimmingCharacters(in: .whitespaces)]] }
        }
        let re = m.subject.range(of: kind == .forward ? #"^(fwd?|tr):"# : #"^re:"#, options: [.regularExpression, .caseInsensitive]) != nil
        l.subject = re ? m.subject : (kind == .forward ? "Fwd: " : "Re: ") + m.subject
        let who = { (a: Address) in a.name.isEmpty ? a.email : "\(a.name) <\(a.email)>" }
        let head = kind == .forward ? ["---------- Forwarded message ---------", "From: " + who(m.from), "Date: " + When.quote(m.date), "Subject: " + m.subject, "To: " + m.to.map(who).joined(separator: ", ")] + (m.cc.isEmpty ? [] : ["Cc: " + m.cc.map(who).joined(separator: ", ")]) : ["On \(When.quote(m.date)), \(who(m.from)) wrote:"]
        var source: [String: Any] = ["mode": kind == .forward ? "forward" : "reply", "id": m.id, "head": head]
        if let h = b.html { source["html"] = h } else { source["text"] = b.text ?? "" }
        return (l, source)
    }
    func sender(_ a: String, _ s: SendAs?) -> Address { let e = s?.email ?? a, n = s?.name ?? ""; return Address(name: n.isEmpty ? store.sentName(a, e) : n, email: e) }
    private func editDraft(_ t: MailThread, quiet: Bool = false) {
        guard let r = review, r.state == nil, t.draft != nil else { onToast("There's no draft here to edit"); return }
        let (l, c, source) = reopened(r.draft, r.out); if let w = writer, w.next != nil { w.refill(l, c, source) } else { begin(l, c, source, quiet: quiet) }
    }
    /// A stored draft as a letter that can be changed, and what the editor starts from.
    func reopened(_ d: StoredDraft, _ out: Outgoing) -> (Letter, Carried, [String: Any]) {
        let m = Mime(d.raw); var l = Letter(account: d.account, kind: .edit, from: out.from.first ?? sender(d.account, nil))
        let people = { (n: String) in Address.field(m.header(n) ?? "") }
        l.to = people("To"); l.cc = people("Cc"); l.bcc = people("Bcc"); l.subject = MessageParser.decodeWords(m.header("Subject") ?? ""); l.thread = d.thread; l.replaces = d.message
        l.line = m.header(MessageBuilder.family) ?? MessageBuilder.mark(d.message); l.went = out.notes.contains(Outgoing.went) ? true : nil; l.parted = out.notes.contains(Outgoing.parted) ? true : nil
        let own: Set<String> = ["from", "to", "cc", "bcc", "subject", "date", "message-id", "received", "return-path", "x-letterbox-edit", "x-letterbox-send", "x-letterbox-draft", "x-letterbox-line", "x-letterbox-earlier", "x-gm-message-state", "x-google-smtp-source"]
        l.headers = m.head.filter { !own.contains($0.name.lowercased()) && !MessageBuilder.isBodyHeader($0.name) }.map { [$0.name, $0.value] }
        var source: [String: Any] = ["mode": "edit", "id": d.message]
        let mended = PageImages.mended(m) { ((try? store.body(d.account, $0)) ?? nil)?.attachments ?? [] }
        if let mended { source["html"] = mended; source["mended"] = true } else if let h = m.main.html { source["html"] = h.text } else { source["text"] = m.main.plain?.text ?? "" }
        return (l, Carried(m, files: true, html: mended), source)
    }
    @discardableResult func startNew(_ link: MailLink? = nil, from: String? = nil) -> Writer? {
        let a = from ?? account ?? accounts.first ?? ""; guard !a.isEmpty else { return nil }
        var l = Letter(account: a, kind: .new, from: sender(a, store.sendAs(a).first)); if let link { l.to = link.to.joined(separator: ", "); l.cc = link.cc.joined(separator: ", "); l.subject = link.subject }
        let w = Writer(self, l, Carried(), ["mode": "new", "text": link?.body ?? ""], alone: true); w.linked = link != nil; windows.append(w); return w
    }
    private func begin(_ l: Letter, _ c: Carried, _ source: [String: Any], quiet: Bool = false, resumed: Bool = false) { composing = nil; if let w = writer, w.untouched { writer = nil; w.drop() }; writer = Writer(self, l, c, source, alone: false, quiet: quiet, resumed: resumed); if view == .drafts, l.kind == .edit, open?.key.draft != nil { writer!.row = open }; onThread() }
    func ended(_ w: Writer) { windows.removeAll { $0 === w }; if w.row != nil, w.keepsRow { storeChanged() }; if writer === w { writer = nil; refreshReview(); onThread() } else if w.detached, w.letter.kind == .edit, let d = open?.draft, w.covers(d) { refreshReview(); onThread() } }
    enum Front { case letter(Writer), main, other }
    /// What a menu acts on. A box over a window, such as the one for links, belongs to that window.
    var front: Front {
        guard var w = keyWindow() else { return .main }; while let p = w.parent ?? w.sheetParent { w = p }
        if let x = windows.first(where: { $0.window === w }) { return .letter(x) }; return w === mainWindow ? .main : .other
    }
    /// Whether a menu command makes sense for the window in front. One about an email never reaches an email behind another window.
    func offers(_ c: Command) -> Bool {
        switch front {
        case .main: true
        case .letter: ["send", "sendDone", "sendLater", "discard", "attach", "link", "bullets", "numbers", "compose"].contains(c.id) || !["Email", "Write"].contains(c.group)
        case .other: c.id == "compose" || !["Email", "Write"].contains(c.group) }
    }
    func runMenu(_ id: String) {
        guard let c = Command.all.first(where: { $0.id == id }), offers(c) else { return }
        guard case .letter(let w) = front else { run(id); return }
        switch id {
        case "send": w.send(done: false); case "sendDone": w.send(done: true); case "sendLater": w.sendLater(); case "discard": w.discard()
        case "attach", "link", "bullets", "numbers": w.tool(id)
        default: run(id) }
    }
    var writers: [Writer] { windows + (writer.map { [$0] } ?? []) }
    /// Messages Gmail won't take, apart from any that's open now.
    func refused() -> [Letter] { store.refusedLetters().filter { l in !writers.contains { $0.letter.id == l.id } && !closing.contains(l.id) } }
    /// What's stored now counts, not what the Outbox showed. Gmail may have taken it since, and then that draft goes to Trash.
    func deleteRefused(_ id: String) {
        if !discard(letter: id), let l = ((try? store.words(id)) ?? nil)?.0, let v = l.version { perform([Change(account: l.account, ids: [v], add: [Label.trash], remove: [], draft: true)], note: "Draft deleted") }; onStatus()
    }
    func openRefused(_ id: String) {
        guard let x = try? store.letter(id) else { onToast("Its files can't be read on this Mac any more"); return }
        var l = x.0; l.kind = .edit; let w = Writer(self, l, x.1, ["mode": "edit", "id": "", "html": l.html + l.quoteHTML, "quoteText": l.quoteText], alone: true, resumed: true); windows.append(w); if let f = l.refused { w.tell(f + ". Take something out and it's saved again.") }; onStatus()
    }
    func openOutbox() {
        if outboxWindow == nil { let w = NSWindow(contentViewController: NSHostingController(rootView: OutboxView(model: self))); w.title = "Outbox"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.center(); outboxWindow = w }
        (outboxWindow?.contentViewController as? NSHostingController<OutboxView>)?.rootView = OutboxView(model: self); present(outboxWindow!)
    }
}

/// Everything about the draft that a glance must catch, in Mac controls that mail can't touch.
@MainActor final class ReviewBar: NSObject {
    let root = Box(Ink.pane, radius: 10), text = NSTextField(wrappingLabelWithString: ""), model: Model
    private var buttons: [String: NSButton] = [:], asks: [NSButton] = [], band = Box(Ink.selected, radius: 8), head = label("", 13, .semibold), more = NSTextField(wrappingLabelWithString: ""), open: NSLayoutConstraint!, shut: NSLayoutConstraint!
    init(_ m: Model) {
        model = m; super.init()
        func b(_ id: String, _ t: String) -> NSButton { let x = NSButton(title: t + "  " + KeyName.pretty(m.shortcuts.keys(id).first ?? ""), target: self, action: #selector(hit(_:))); x.identifier = .init(id); x.bezelStyle = .rounded; x.refusesFirstResponder = true; buttons[id] = x; return x }
        func w(_ t: String, _ s: Selector) -> NSButton { let x = NSButton(title: t, target: self, action: s); x.bezelStyle = .rounded; x.refusesFirstResponder = true; asks.append(x); return x }
        let row = NSStackView(views: [w("It didn't go", #selector(didnt)), w("It went", #selector(went)), b("discard", "Delete draft"), b("edit", "Edit"), b("sendLater", "Send later"), b("sendDone", "Send and Done"), b("send", "Send")]); row.spacing = 8; buttons["send"]!.bezelColor = Ink.accent
        text.isSelectable = true; text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        more.font = .systemFont(ofSize: 12); more.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [head, more] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; band.addSubview(v); NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: band.leadingAnchor, constant: 12), v.trailingAnchor.constraint(lessThanOrEqualTo: band.trailingAnchor, constant: -12)]) }
        NSLayoutConstraint.activate([head.topAnchor.constraint(equalTo: band.topAnchor, constant: 8), more.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 2), more.bottomAnchor.constraint(equalTo: band.bottomAnchor, constant: -8)])
        open = text.topAnchor.constraint(equalTo: band.bottomAnchor, constant: 10); shut = text.topAnchor.constraint(equalTo: root.topAnchor, constant: 10)
        for v in [band, text, row] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([band.topAnchor.constraint(equalTo: root.topAnchor, constant: 10), band.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10), band.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10), shut, text.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18), text.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: text.bottomAnchor, constant: 8), row.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14), row.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)])
    }
    @objc private func hit(_ b: NSButton) { if let id = b.identifier?.rawValue { model.run(id) } }
    @objc private func went() { if let j = model.review?.later { model.settleLater(j, went: true) } }
    @objc private func didnt() { if let j = model.review?.later { model.settleLater(j, went: false) } }
    /// What the bar says about a scheduled message.
    var says: String { band.isHidden ? "" : head.stringValue + ". " + more.stringValue }
    var offers: [String] { (asks + ["discard", "edit", "sendLater", "sendDone", "send"].compactMap { buttons[$0] }).filter { !$0.isHidden && $0.isEnabled }.map { $0.title.components(separatedBy: "  ")[0] } }
    static func people(_ a: [Address]) -> String { a.map { $0.name.isEmpty ? $0.email : "\($0.name) <\($0.email)>" }.joined(separator: ", ") }
    func show() {
        guard let r = model.review else { return }
        let s = NSMutableAttributedString(), p = NSMutableParagraphStyle(); p.tabStops = [NSTextTab(textAlignment: .left, location: 46)]; p.headIndent = 46; p.lineSpacing = 2
        func line(_ k: String, _ v: String, _ c: NSColor = Ink.text) { if s.length > 0 { s.append(NSAttributedString(string: "\n")) }; s.append(NSAttributedString(string: k + "\t", attributes: [.foregroundColor: Ink.dim])); s.append(NSAttributedString(string: v, attributes: [.foregroundColor: c])) }
        line("From", Self.people(r.out.from)); line("To", Self.people(r.out.to))
        if !r.out.cc.isEmpty { line("Cc", Self.people(r.out.cc)) }; if !r.out.bcc.isEmpty { line("Bcc", Self.people(r.out.bcc), Ink.warn) }
        if !r.out.files.isEmpty { line("Files", r.out.files.joined(separator: ", ")) }
        for x in r.out.problems { line("", "Can't send. \(x).", .systemRed) }; for x in r.notes { line("", x + ".", Ink.warn) }
        if r.state != nil { line("", "Gmail didn't answer when this was sent, so it isn't known whether it went. See the Outbox.", Ink.warn) }
        if r.others > 0 { line("", "This email has \(r.others) other draft\(r.others == 1 ? "" : "s"). Go to Drafts to see each one.") }
        s.addAttributes([.font: NSFont.systemFont(ofSize: 12.5), .paragraphStyle: p], range: NSRange(location: 0, length: s.length)); text.attributedStringValue = s
        let ready = model.drawn == r.draft.message && r.out.problems.isEmpty && r.state == nil && !model.leaving.contains(r.draft.message)
        let j = r.later, busy = j?.busy ?? false
        buttons["sendDone"]!.isHidden = !model.canArchive || j != nil; buttons["sendLater"]!.isHidden = !model.hasLater
        for k in ["send", "sendDone", "sendLater"] { buttons[k]!.isEnabled = ready && !busy }; for k in ["edit", "discard"] { buttons[k]!.isEnabled = r.state == nil && !busy }
        for x in asks { x.isHidden = j?.state != .unknown }; for (k, t, u) in [("edit", "Edit", "Cancel and edit"), ("sendLater", "Send later", "Change time"), ("send", "Send", "Send now")] { buttons[k]!.title = (j == nil || (k != "send" && j!.state == .lost) ? t : u) + "  " + KeyName.pretty(model.shortcuts.keys(k).first ?? "") }
        band.isHidden = j == nil; open.isActive = false; shut.isActive = false; (j == nil ? shut : open)!.isActive = true
        if let j { let w = j.words(model.store.laterHome(j.account), newer: j.message != r.draft.message); head.stringValue = w.title; more.stringValue = w.more; more.textColor = w.bad ? Ink.warn : Ink.soft; band.fill = w.bad ? Ink.trouble : Ink.selected }
    }
    var canSend: Bool { buttons["send"]!.isEnabled }
    var offersDone: Bool { !buttons["sendDone"]!.isHidden }
}

struct OutboxView: View {
    let model: Model
    @State private var items: [OutboxItem] = []
    @State private var strays: [LaterJob] = []
    @State private var asking: OutboxItem?
    @State private var refused: [Letter] = []
    @State private var deleting: Letter?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if items.isEmpty && strays.isEmpty && refused.isEmpty { Text("Nothing is waiting. Every email you sent was confirmed by Gmail.").foregroundStyle(.secondary) }
            else if !items.isEmpty { Text("Gmail never answered when these were sent. The app keeps looking for them in Sent and never sends one again by itself.").foregroundStyle(.secondary) }
            ForEach(items) { i in
                HStack { VStack(alignment: .leading) { Text(i.subject.isEmpty ? "(no subject)" : i.subject); Text("To \(i.to), \(When.long(i.date))").font(.caption).foregroundStyle(.secondary) }; Spacer()
                    Button("It went") { settle(i, true) }; Button("It didn't go") { asking = i } }
            }
            if !refused.isEmpty { Text("Gmail won't take these as drafts. They're only on this Mac.").foregroundStyle(.secondary) }
            ForEach(refused, id: \.id) { l in row(l) }
            if !strays.isEmpty { Text("These were scheduled, and their drafts are gone.").foregroundStyle(.secondary) }
            ForEach(strays) { j in
                let w = j.words(nil, newer: false)
                HStack { VStack(alignment: .leading) { Text(j.subject.isEmpty ? "(no subject)" : j.subject); Text("To \(j.to)").font(.caption).foregroundStyle(.secondary); Text(w.title + ". " + w.more).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }; Spacer()
                    if j.state == .unknown { Button("It went") { model.settleLater(j, went: true); later() }; Button("It didn't go") { model.settleLater(j, went: false); later() } } else { Button("OK") { Task { _ = await model.unschedule(j); model.reload(); later() } } } }
            }
            Spacer()
        }.padding(20).frame(width: 560, height: 300).onAppear { items = model.store.outbox(); strays = model.store.laterStrays(); refused = model.refused() }
        .alert("Check Sent first", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { i in Button("It's not in Sent, let me send it again") { settle(i, false) }; Button("Cancel", role: .cancel) {} } message: { _ in Text("If Gmail did take it, sending again means they get it twice.") }
    }
    /// One that Gmail won't take.
    private func row(_ l: Letter) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(l.subject.isEmpty ? "(no subject)" : l.subject); Text(l.to.isEmpty ? "To nobody yet" : "To \(l.to)").font(.caption).foregroundStyle(.secondary); Text(l.refused ?? "").font(.caption).foregroundStyle(.orange) }
            Spacer(); Button("Open") { model.openRefused(l.id); refused = model.refused() }; Button("Delete") { deleting = l }
        }.alert("Delete this message?", isPresented: Binding(get: { deleting?.id == l.id }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { model.deleteRefused(l.id); refused = model.refused() }; Button("Cancel", role: .cancel) {}
        } message: { Text(l.version ?? l.replaces == nil ? "It never reached Gmail, so it can't be brought back." : "The older version in Drafts goes to Trash with it.") }
    }
    private func later() { Task { try? await Task.sleep(for: .milliseconds(600)); strays = model.store.laterStrays() } }
    private func settle(_ i: OutboxItem, _ went: Bool) { try? model.store.settle(i.id, went: went); items = model.store.outbox(); if let e = model.engines[i.account] { Task { try? await e.syncOnce() } }; model.reload(); model.refreshReview(); model.onStatus() }
}
