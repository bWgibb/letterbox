import Foundation

public enum SyncStatus: Equatable, Sendable { case idle, loading(Int, Int), offline, signInNeeded, problem(String) }

/// Keeps one account's copy in step with Gmail.
public actor SyncEngine {
    public let account: String
    let client: GmailClient, store: Store, later: LaterClient?
    var laterBusy = false, laterWaiting: [CheckedContinuation<Void, Never>] = []
    private var asking: Task<Void, Never>?
    let changed: @Sendable () -> Void, notice: @Sendable (String) -> Void
    private let report: @Sendable (SyncStatus) -> Void
    /// Drafts may have changed since their exact bytes were last fetched.
    var draftsStale = true
    /// Sends that are under way now, by their one-time IDs.
    var sending = Set<String>()
    var laterRounds = 0
    /// When the server last gave its list.
    var laterHeard: ContinuousClock.Instant?
    private var sendAsAt = Date.distantPast
    private var loop: Task<Void, Never>?, backfill: Task<Void, Never>?, total = 0
    private var busy = false, waiting: [CheckedContinuation<Void, Never>] = []
    private var active = true
    /// Deleted at Gmail. A download that was already on its way must not bring one back.
    private var deleted = Set<String>()
    /// Letters open in a window. Those are saved from there.
    private var writing = Set<String>(), lostFiles = Set<String>()
    /// Letters Gmail won't take, and when it last said so.
    private var refused: [String: Date] = [:]
    public func writing(_ id: String, _ on: Bool) { if on { writing.insert(id) } else { writing.remove(id) } }

    /// Newest and most useful mail first, then everything else.
    static let phases = ["in:inbox", "in:drafts", "newer_than:30d", "is:starred", "in:trash newer_than:30d", ""]

    public init(account: String, client: GmailClient, store: Store, later: LaterClient? = nil, changed: @escaping @Sendable () -> Void, report: @escaping @Sendable (SyncStatus) -> Void, notice: @escaping @Sendable (String) -> Void = { _ in }) {
        self.account = account; self.client = client; self.store = store; self.later = later; self.changed = changed; self.report = report; self.notice = notice }

    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.tick() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }
    public func stop() { loop?.cancel(); backfill?.cancel(); loop = nil; backfill = nil }
    public func setActive(_ a: Bool) async { active = a; if a { _ = await tick() } }

    private func tick() async -> Double {
        // On its own, so a server that can't be reached never holds up mail.
        if later != nil, asking == nil { asking = Task { try? await self.refreshLater(); self.asking = nil } }
        do {
            try await syncOnce()
            if backfill == nil, try store.state(account).phase < Self.phases.count { backfill = Task { await self.runBackfill() } }
            if backfill == nil { report(.idle) }
            return active ? 15 : 60
        } catch { return handle(error) }
    }
    private func handle(_ e: Error) -> Double {
        switch e {
        case GmailError.signInNeeded: report(.signInNeeded); return 300
        case is URLError: report(.offline); return 15
        case is CancellationError: return 15
        case GmailError.rateLimited: report(.problem("Gmail asked the app to slow down")); return 120
        default: report(.problem("Sync failed: \(e)")); return 60
        }
    }

    /// Asks Gmail what changed, then sends waiting changes.
    public func syncOnce() async throws {
        if try store.state(account).history == nil {
            let p = try await client.profile()
            total = p.messagesTotal ?? 0
            try store.setLabels(account, try await client.labels())
            // Saved before any mail is listed, so nothing that arrives meanwhile is missed.
            try store.setHistory(account, p.historyId)
        }
        // Reading comes first, so a change Gmail won't take can't hold back new mail.
        try await pull()
        try settleUnknown()
        try await settleBins()
        try await push()
        if draftsStale { try await exclusively { try await refreshDrafts() } }
        if Date().timeIntervalSince(sendAsAt) > 86400 { try await refreshSendAs(); sendAsAt = Date() }
        let leaving = store.leavingLetters(account); for id in leaving where !writing.contains(id) { await abandon(letter: id, again: true) }
        // Each letter by itself, so one that Gmail won't take doesn't keep the others from being saved.
        var trouble: Error?
        for id in store.unsavedLetters(account) where !writing.contains(id) && !leaving.contains(id) && (refused[id].map { Date().timeIntervalSince($0) > 600 } ?? true) {
            do { _ = try await save(letter: id); refused[id] = nil }
            catch is LostFiles { if lostFiles.insert(id).inserted { notice("A message you were writing can't be saved to Gmail, because its files can't be read on this Mac any more") } }
            catch GmailError.rejected { if refused.updateValue(Date(), forKey: id) == nil { notice("Gmail won't take a message you were writing. It's in the Outbox."); changed() } }
            catch GmailError.notFound { draftsStale = true }   // changed while it was being saved, or deleted here. The next round looks again
            catch let e where e is SQLError || e as? GmailError == .signInNeeded || e as? GmailError == .rateLimited || (e is URLError && Self.refusal(e) != nil) { throw e }
            catch { trouble = error }
        }
        if try store.state(account).phase >= Self.phases.count, Date().timeIntervalSince1970 - Double(try store.state(account).checked) > 86400 { try await exclusively { try await compare() } }
        if let trouble { throw trouble }
    }

    /// Sending and fetching take turns. If they overlapped, news from just before a change could undo it on screen.
    func exclusively<T: Sendable>(_ f: () async throws -> T) async throws -> T {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        defer { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
        return try await f()
    }

    // MARK: Out
    public func push() async throws { try await exclusively { try await pushAll() } }
    func pushAll() async throws {
        while let p = try store.nextPending(account) {
            if p.refused { try await lookAgain(p); continue }
            do {
                // A label keeps its ID when it's renamed, so Gmail would file the mail under whatever Set Aside is called now.
                if p.change.to == .aside {
                    try store.setLabels(account, try await client.labels())
                    if !p.change.add.contains(where: { $0 == store.labelID(account, Label.aside) }) { try store.refuse(p, p.change.ids); notice("Not set aside. That label was renamed or deleted in Gmail. Set it aside again to make a new one."); continue }
                }
                if p.change.draft == true {
                    // Each draft by itself, so one that an agent has replaced doesn't keep the others from going.
                    var missed: [String] = [], replaced = false
                    for id in p.change.ids {
                        do { try await client.trash(id, undo: !p.change.add.contains(Label.trash)) } catch GmailError.notFound { missed.append(id); if !store.binnedHere(account, id) { replaced = true } }
                        catch GmailError.rejected(let code, let why) { missed.append(id); report(.problem("Gmail refused a change (\(code) \(why))")) }
                    }
                    draftsStale = true; if replaced { notice("That draft had changed, so the newer version is still in Drafts") }
                    if missed.isEmpty { try store.finishPending(p.id) } else { try store.refuse(p, missed) }
                    continue
                } else { for s in stride(from: 0, to: p.change.ids.count, by: 1000) {
                    try await client.modify(GBatchModify(ids: Array(p.change.ids[s..<min(s + 1000, p.change.ids.count)]), addLabelIds: p.change.add, removeLabelIds: p.change.remove)) } }
                try store.finishPending(p.id)
            } catch GmailError.rejected(let code, let why) {
                // Gmail will never accept this one, so its own version is shown again.
                try store.refuse(p, p.change.ids); report(.problem("Gmail refused a change (\(code) \(why))"))
            } catch GmailError.notFound {
                try store.refuse(p, p.change.ids)
            } catch { try store.releasePending(p.id); throw error }
        }
    }
    /// Shows Gmail's version of mail it wouldn't change. The labels come too, because one of them may have been deleted in Gmail.
    private func lookAgain(_ p: PendingChange) async throws {
        do { try store.setLabels(account, try await client.labels()); try await fetch(p.change.ids, urgent: true, replace: true) } catch GmailError.rejected {}   // asking once more won't help, and the rest of the list has to go on
        try store.finishPending(p.id); changed()
    }

    // MARK: In
    public func pull() async throws { try await exclusively { try await pullOnce() } }
    private func pullOnce() async throws {
        guard let since = try store.state(account).history else { return }
        var page: String?, newest = since, records: [GHistory] = []
        do {
            repeat {
                let h = try await client.history(since: since, pageToken: page)
                records += h.history ?? []; newest = h.historyId ?? newest; page = h.nextPageToken
            } while page != nil
        } catch GmailError.notFound {
            let p = try await client.profile()
            try await compare(); try store.setHistory(account, p.historyId)
            // Mid-way through the first load, start the list again so inbox mail from the gap comes first.
            if try store.state(account).phase < Self.phases.count { try store.setPhase(account, 0, nil) }
            return
        }
        if records.isEmpty { if newest != since { try store.setHistory(account, newest) }; return }
        let known = Set(store.labels().filter { $0.account == account }.map(\.id))
        var added: [String] = [], gone = Set<String>(), labels: [(id: String, add: [String], remove: [String])] = []
        for r in records {
            for m in r.messagesAdded ?? [] where m.message.labelIds?.contains(Label.spam) != true { added.append(m.message.id); gone.remove(m.message.id) }
            for m in r.messagesDeleted ?? [] { gone.insert(m.message.id) }
            for m in r.labelsAdded ?? [] { labels.append((m.message.id, m.labelIds ?? [], [])) }
            for m in r.labelsRemoved ?? [] { labels.append((m.message.id, [], m.labelIds ?? [])) }
        }
        if labels.contains(where: { $0.add.contains { !known.contains($0) } }) { try store.setLabels(account, try await client.labels()) }
        // Mail that left Spam, or that the first load hasn't reached, isn't stored yet.
        let held = Set(try store.draftVersions(account).values), newDraft = records.contains { ($0.messagesAdded ?? []).contains { $0.message.labelIds?.contains(Label.draft) == true } }
        if newDraft || !gone.isDisjoint(with: held) || labels.contains(where: { $0.add.contains(Label.trash) || $0.remove.contains(Label.trash) }) { draftsStale = true }
        // Saving a draft puts a new message in place of the old one. The new one goes in first, or the draft would leave every list until it's fetched.
        // If that fails, new mail doesn't wait for it: the next look at the drafts brings it back.
        // A deletion whose last save got no answer is settled first (`settleBins`), so then this waits for its usual turn.
        if !gone.isDisjoint(with: held), store.openBins(account).isEmpty { try? await refreshDrafts() }
        let wanted = try store.missing(Array(Set(added + labels.map(\.id))).filter { !gone.contains($0) }, account: account)
        // The first load may have stored an older answer meanwhile, so this one replaces its labels.
        try await fetch(wanted, urgent: true, replace: true)
        // A message fetched just now already has its current labels; replaying old changes would undo them.
        let fresh = Set(wanted)
        try store.applyRemote(account, labels.filter { !fresh.contains($0.id) })
        deleted.formUnion(gone); deleted.subtract(added.filter { !gone.contains($0) })
        try store.delete(Array(gone), account: account)
        try store.setHistory(account, newest)
        changed()
    }

    func fetch(_ ids: [String], urgent: Bool, replace: Bool = false) async throws {
        for s in stride(from: 0, to: ids.count, by: 20) {
            let part = Array(ids[s..<min(s + 20, ids.count)]), c = client
            let got = try await withThrowingTaskGroup(of: GMessage?.self) { g in
                var it = part.makeIterator(), out: [GMessage] = []
                func next() { if let id = it.next() { g.addTask { do { return try await c.message(id, urgent: urgent) } catch GmailError.notFound { return nil } } } }
                for _ in 0..<5 { next() }
                while let r = try await g.next() { if let r { out.append(r) }; next() }
                return out
            }
            try store.save(got.filter { $0.labelIds?.contains(Label.spam) != true && !deleted.contains($0.id) }.map(MessageParser.parse), account: account, replace: replace)
            changed()
        }
    }

    // MARK: First load
    private func runBackfill() async {
        defer { backfill = nil }
        while !Task.isCancelled {
            do { if try await backfillStep() == false { try store.setChecked(account, Int64(Date().timeIntervalSince1970)); report(.idle); return } }
            catch { let w = handle(error); try? await Task.sleep(for: .seconds(w)) }
        }
    }
    /// One page. The place is saved after each, so quitting never starts over.
    func backfillStep() async throws -> Bool {
        let s = try store.state(account)
        guard s.phase < Self.phases.count else { return false }
        let q = Self.phases[s.phase]
        let l = try await client.list(query: q, pageToken: s.page, max: 100, spamTrash: q.contains("trash"))
        try await fetch(try store.missing((l.messages ?? []).map(\.id), account: account), urgent: s.phase < 2)
        // If the load was restarted meanwhile, this page must not move it on.
        let now = try store.state(account)
        if now.phase == s.phase, now.page == s.page { try store.setPhase(account, l.nextPageToken == nil ? s.phase + 1 : s.phase, l.nextPageToken) }
        if total == 0 { total = try await client.profile().messagesTotal ?? 0 }
        report(.loading(store.messageCount(account), total))
        return try store.state(account).phase < Self.phases.count
    }

    // MARK: Full comparison
    func compare() async throws {
        draftsStale = true   // the list of drafts is a separate one, and may have missed the same news
        func all(label: String? = nil) async throws -> Set<String> {
            var out = Set<String>(), page: String?
            repeat { let l = try await client.list(label: label, pageToken: page, spamTrash: label == Label.trash); out.formUnion((l.messages ?? []).map(\.id)); page = l.nextPageToken } while page != nil
            return out
        }
        try store.setLabels(account, try await client.labels())
        let trash = try await all(label: Label.trash), server = try await all().union(trash)
        let local = try store.allIDs(account)
        // During the first load most mail is meant to be missing.
        if try store.state(account).phase >= Self.phases.count { try await fetch(Array(server.subtracting(local)), urgent: false) }
        let gone = local.subtracting(server)
        try store.delete(Array(gone), account: account)
        let mine = store.labels().filter { $0.account == account && ($0.user || [Label.inbox, Label.unread, Label.starred, Label.sent].contains($0.id)) }.map(\.id)
        // Gmail's list leaves Spam out, so anything on it is no longer Spam.
        for l in mine + [Label.trash, Label.spam] {
            let there = l == Label.trash ? trash : l == Label.spam ? [] : try await all(label: l), here = try store.ids(account, label: l)
            try store.applyRemote(account, there.subtracting(here).map { (id: $0, add: [l], remove: []) } + here.subtracting(there).map { (id: $0, add: [], remove: [l]) })
        }
        try store.setChecked(account, Int64(Date().timeIntervalSince1970))
        changed()
    }

    /// Asks Gmail, stores whatever isn't cached, and returns the matching message IDs.
    public func search(_ q: String) async throws -> (ids: [String], more: Bool) {
        let l = try await client.list(query: q, max: 50, spamTrash: SearchQuery(q).trash, urgent: true)
        let ids = (l.messages ?? []).map(\.id)
        try await fetch(try store.missing(ids, account: account), urgent: true)
        return (ids, l.nextPageToken != nil)
    }
    /// The ID of this label, which is made if Gmail doesn't have it yet.
    public func label(_ name: String) async throws -> String {
        if let id = store.labelID(account, name) { return id }
        do { try await client.makeLabel(name) } catch GmailError.rejected(409, _) {}   // made elsewhere, such as on Alex's other Mac
        try store.setLabels(account, try await client.labels())
        guard let id = store.labelID(account, name) else { throw GmailError.notFound }; return id
    }
    public func attachment(message: String, id: String) async throws -> Data { try await client.attachment(message: message, id: id) }
}
