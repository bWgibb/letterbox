import AppKit
import MailCore

enum MailLayout: String, CaseIterable { case split, full; var title: String { self == .split ? "List and Email Side by Side" : "One at a Time, Full Width" } }
/// How far a search got, so an empty list never claims more than it knows.
enum SearchState { case done, asking, partial, failed }

/// What the app is showing, and every command Alex can run.
@MainActor final class Model {
    let store: Store, transport: any Transport, known: [AccountInfo], folder: URL
    var shortcuts: Shortcuts
    private(set) var engines: [String: SyncEngine] = [:], statuses: [String: SyncStatus] = [:]
    private(set) var threads: [MailThread] = [], open: MailThread?, contacts: [String: Set<String>] = [:], highlighted: ThreadKey?
    private(set) var view = MailView.inbox, account: String?, showArchived = false, query = ""
    var layout: MailLayout { didSet { UserDefaults.standard.set(layout.rawValue, forKey: "layout") } }
    /// The order of the messages inside an email.
    private(set) var newestFirst = UserDefaults.standard.bool(forKey: "newestFirst")
    func setNewestFirst(_ on: Bool) { guard on != newestFirst else { return }; newestFirst = on; UserDefaults.standard.set(on, forKey: "newestFirst"); onThread() }
    var checked = Set<ThreadKey>()
    var sounds = UserDefaults.standard.object(forKey: "sounds") as? Bool ?? true { didSet { UserDefaults.standard.set(sounds, forKey: "sounds") } }
    /// Only the real app plays them; the tests listen here instead.
    var onCue: (Cue) -> Void = { _ in }
    func cue(_ c: Cue) { if sounds { onCue(c) } }
    /// One thing Z takes back.
    struct Step { var id = String(UUID().uuidString.prefix(8)).lowercased(), note: String, did: [Change], agent = false
        /// The draft that this one put in place of another.
        var draft: (old: String, new: String)?
        /// The messages and labels it changed.
        var touched: Set<String> { Set(did.flatMap { c in c.ids.flatMap { i in (c.add + c.remove).map { c.account + "\n" + i + "\n" + $0 } } }) }
    }
    private(set) var undo: [Step] = []
    /// Versions an agent just saved that this Mac hasn't fetched yet, and the draft IDs before and after.
    private var coming: [String: (account: String, draft: (old: String, new: String)?)] = [:]
    /// The date each draft had when Alex opened it in Drafts. Saving gives it a new one, but its row stays where it was until he leaves Drafts.
    private var places: [ThreadKey: Date] = [:]
    /// The draft that an agent's change left in place of another, so an email Alex has open goes on with it.
    private var moved: [String: String] = [:]
    /// Agents' saves that got no answer, by letter. The app finishes them by itself, and then Alex hears of them and can undo them like any other.
    private var unheard: [String: (account: String, note: String, old: String?)] = [:]
    /// The email an agent put on the screen, until Alex does something with it.
    private var offered: (key: ThreadKey, at: Date)?
    private var reloadQueued = false, found: [String: [String]] = [:], seen = Set<String>()
    /// Messages that were new when Alex opened the email. They stay open and marked until he leaves it.
    private(set) var fresh = Set<String>()
    private let pageSize = 400
    private var limit = 400
    private var searchTask: Task<Void, Never>?
    private(set) var searching = SearchState.done
    /// The draft on screen, the version that has finished drawing, and the one whose warnings Alex has read.
    var review: Review?, drawn: String?, agreed: String?, looked: [String: (Int, Int)] = [:]
    /// Drafts on their way out. They leave the list at once and come back if they couldn't go.
    var leaving = Set<String>()
    /// Threads that Send and Done is clearing from the list. They come back if the message doesn't go.
    var clearing = Set<ThreadKey>()
    /// Whether a message Alex has sent or scheduled is still on its way.
    var going: Bool { !leaving.isEmpty || windows.contains(where: \.away) }
    /// How many messages didn't go. Quitting waits for the ones on their way, and stops if one of them fails.
    var failures = 0
    /// Drafts Alex was told about: another version of them already went.
    var toldItWent = Set<String>()
    /// Drafts the editor can't show whole. They open as a card, with buttons below.
    var sealed = Set<String>()
    /// Messages whose window has closed and whose last save is still on its way.
    var closing = Set<String>()
    /// The reply or forward that is waiting for an email's files.
    var composing: UUID?
    /// Mailing lists being asked to let Alex go, and those that didn't say yes.
    var askingExit = Set<String>(), refusedExit = Set<String>()
    /// Sends that request, and opens a page in the browser. Tests answer for both.
    var postExit: @Sendable (URL) async throws -> Int = { try await ListExit.post($0) }, openPage: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var writer: Writer?, windows: [Writer] = [], outboxWindow: NSWindow?
    /// Alex collapsed the draft in this email. It stays that way until he opens it or leaves, even if its editor is replaced meanwhile.
    var tucked = false
    var savePause = 2.0
    weak var mainWindow: NSWindow?
    /// How fast Gmail may be asked. The tests do more in a minute than Gmail would take.
    var makeLimiter: () -> RateLimiter = { RateLimiter() }
    var keyWindow: () -> NSWindow? = { NSApp.keyWindow }
    /// Asks before something is lost. Tests answer for Alex.
    var confirm: (String, String, String) -> Bool = { t, d, yes in let a = NSAlert(); a.messageText = t; a.informativeText = d; a.addButton(withTitle: yes); a.addButton(withTitle: "Cancel"); return a.runModal() == .alertFirstButtonReturn }
    var seenNow: Set<String> { seen }
    /// Puts the window in front without taking the keyboard from whatever Alex is doing.
    var onFront: () -> Void = {}
    /// Whether this app has the keyboard, and the seconds since Alex last pressed a key or used the mouse. Tests answer for him.
    var hasKeys: () -> Bool = { NSApp.isActive }, sinceInput: () -> Double = { [CGEventType.keyDown, .leftMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0 }
    /// Where the server takes messages to send later.
    private let later: URL?
    /// Whether there's a server to send later.
    var hasLater: Bool { later != nil }
    /// The web page that passes links from other apps on to this app.
    private let linkPage: URL?
    private let makeTokens: (String) -> (any TokenSource)?
    /// Writes one line per email in long threads.
    private(set) var lines: SummaryQueue?, summaryProblem: SummaryProblem?
    private var toldPaused = false
    var summarize: Bool { didSet { UserDefaults.standard.set(summarize, forKey: "summaries"); let on = summarize; Task { await lines?.turn(on) }; onThread() } }

    /// The window listens here.
    var onList: () -> Void = {}, onThread: () -> Void = {}, onStatus: () -> Void = {}, onReview: () -> Void = {}, onToast: (String) -> Void = { _ in }, onCommand: (String) -> Bool = { _ in false }, onPreview: (URL) -> Void = { _ in }, onLines: ([String: String]) -> Void = { _ in }, onSignIn: () -> Void = {}
    /// Asks Alex when to send. Takes what he should notice first, the list that scheduling clears the email from, and the window to show it over.
    var onPickTime: ([String], String?, NSWindow?, @escaping (Date, Bool) -> Void) -> Void = { _, _, _, _ in }

    init(folder: URL, transport: any Transport, known: [AccountInfo], later: URL? = nil, linkPage: URL? = nil, claude: (any Summarizer)? = nil, summaries: Bool = true, settle: Double = 30, tokens: @escaping (String) -> (any TokenSource)?) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.folder = folder; self.transport = transport; self.known = known; makeTokens = tokens; self.later = later; self.linkPage = linkPage
        store = try Store(path: folder.appendingPathComponent("mail.sqlite").path)
        shortcuts = Shortcuts(file: folder.appendingPathComponent("shortcuts.json"))
        layout = MailLayout(rawValue: UserDefaults.standard.string(forKey: "layout") ?? "") ?? .full
        summarize = claude != nil && UserDefaults.standard.object(forKey: "summaries") as? Bool ?? summaries
        lines = claude.map { c in SummaryQueue(store: store, claude: c, on: summarize, settle: settle,
            wrote: { [weak self] k, l in Task { @MainActor in guard let self, let o = self.open, o.key.account == k.account, o.key.id == k.id else { return }; self.onLines(l) } },
            report: { [weak self] p in Task { @MainActor in self?.summaryProblem = p; self?.sayPaused() } }) }
        for a in store.accounts() { startEngine(a) }
        reload(); loadContacts()
    }
    var own: Set<String> { Set(known.map { $0.email.lowercased() } + store.accounts().map { $0.lowercased() } + Config.shared.ownAddresses.map { $0.lowercased() } + accounts.flatMap { store.sendAs($0).map { $0.email.lowercased() } }) }
    var accounts: [String] { store.accounts() }
    /// Signed in, but no longer in the settings file. They still sync, so Settings has to show them.
    var strays: [AccountInfo] { accounts.filter { a in !known.contains { $0.email.lowercased() == a.lowercased() } }.map { AccountInfo(email: $0, name: $0, client: "") } }
    func accountName(_ a: String) -> String { known.first { $0.email == a }?.name ?? a }

    // MARK: Accounts
    private func startEngine(_ a: String) {
        guard let t = makeTokens(a) else { statuses[a] = .signInNeeded; return }
        let e = SyncEngine(account: a, client: GmailClient(transport: transport, tokens: t, limiter: makeLimiter()), store: store, later: later.map { LaterClient(base: $0, transport: transport, tokens: t) },
            changed: { [weak self] in Task { @MainActor in self?.storeChanged() } },
            report: { [weak self] s in Task { @MainActor in guard let self else { return }; if s == .idle { self.synced(a) }; guard self.statuses[a] != s else { return }; self.statuses[a] = s; self.onStatus() } },
            notice: { [weak self] s in Task { @MainActor in self?.onToast(s) } })
        engines[a] = e; statuses[a] = .idle
        Task { await e.start() }
    }
    func addAccount(_ a: String) throws { try store.addAccount(a); if let e = engines[a] { Task { await e.stop() } }; startEngine(a); onStatus(); reload() }
    func removeAccount(_ a: String) throws {
        if let e = engines.removeValue(forKey: a) { Task { await e.stop() } }
        statuses[a] = nil; Keychain.delete(account: a); try store.removeAccount(a); if account == a { account = nil }; setOpen(nil); reload(); onStatus()
    }
    func setActive(_ on: Bool) { if on { attend() }; for e in engines.values { Task { await e.setActive(on) } }; if on { shortcuts.reload() } }
    /// Everyone Alex has written to, for To, Cc and Bcc.
    private(set) var people: [Person] = []
    private var peopleAt = Date.distantPast
    private func loadContacts() {
        let s = store; peopleAt = Date()
        Task.detached { let c = s.contacts(), p = s.people(); await MainActor.run { self.contacts = c; self.people = p } }
    }
    /// Called when Alex starts to write.
    func freshenPeople() { if people.isEmpty || Date().timeIntervalSince(peopleAt) > 300 { loadContacts() } }
    func peopleChanged() { peopleAt = .distantPast }

    // MARK: Showing mail
    func storeChanged() {
        guard !reloadQueued else { return }
        reloadQueued = true
        Task { try? await Task.sleep(for: .milliseconds(120)); reloadQueued = false; reload() }
    }
    func reload() {
        hearSaves(); coming = coming.filter { !store.live($0.value.account, message: $0.key) }; let before = threads
        do {
            if view == .inbox, showArchived { threads = try store.threads(.all, account: account, limit: limit) }
            else if case .search = view {
                var all = SearchQuery(query).local ? try store.threads(.search(query), account: account, limit: limit) : []
                var have = Set(all.map(\.key))
                for (a, ids) in found { for t in try store.threads(withMessages: ids, account: a, trash: SearchQuery(query).trash) where (account == nil || account == a) && have.insert(t.key).inserted { all.append(t) } }
                threads = all.sorted { $0.date > $1.date }
            } else { threads = try store.threads(view, account: account, limit: limit) }
            let sent = windows.filter(\.away)
            if !leaving.isEmpty || !sent.isEmpty { threads.removeAll { t in t.key.draft != nil && t.draft.map { d in leaving.contains(d.id) || sent.contains { $0.covers(d) } } == true } }
            if !clearing.isEmpty, view == .setAside || view == .inbox && !showArchived { threads.removeAll { clearing.contains($0.key) } }
            if view == .drafts { try keepRows(before) }
            if let o = open {
                var k = o.key; if k.draft != nil, let d = writer?.letter.draft, writer?.letter.kind == .edit { k.draft = d } else if let n = k.draft.flatMap({ moved[$0] }), let d = try store.draft(k.account, id: n), store.live(k.account, message: d.message) { k.draft = n }
                let found = try store.thread(k, trash: showsTrash), now = found ?? (writer.map { !$0.untouched } ?? false || due(k) ? o : nil)
                if now != o {
                    if now == nil { setOpen(nil) } else if k != o.key { let old = seen, was = fresh; open = now; seen = old; fresh = was; highlighted = k; refreshReview(); onThread() } else {
                        if let new = now!.messages.last(where: { m in !m.isDraft && !o.messages.contains { $0.id == m.id } }), !own.contains(new.from.email.lowercased()) { onToast("New reply from " + new.from.display) }
                        fresh.formUnion(now!.messages.filter { m in m.isUnread && !o.messages.contains { $0.id == m.id } }.map(\.id))
                        open = now; refreshReview(); onThread()
                    }
                } else { let was = review?.later; refreshReview(); if was != review?.later { onThread() } }
            }
        } catch { onToast("Could not read stored mail: \(error)") }
        let keys = Set(threads.map(\.key)); checked.formIntersection(keys)
        if let h = highlighted, !keys.contains(h) { highlighted = nil }
        if highlighted == nil { highlighted = threads.first?.key }
        onList(); if let lines { Task { await lines.changed() } }
    }
    /// The date that decides where a row goes.
    func placed(_ t: MailThread) -> Date { places[t.key] ?? t.date }
    /// Keeps the rows in Drafts still. The first change to a draft that someone else wrote saves a new draft and puts the old one in Trash, and until the new one is fetched neither is in the list.
    private func keepRows(_ before: [MailThread]) throws {
        func at(_ k: ThreadKey) -> MailThread? { threads.first { $0.key == k } }
        for w in writers {
            guard !w.away, let r = w.row, let was = r.key.draft else { continue }
            var k = r.key; k.draft = w.savedAs ?? moved[was] ?? was
            if let t = at(k) {
                if k != r.key { if places[k] == nil { places[k] = places[r.key] }; if highlighted == r.key { highlighted = k }; if checked.remove(r.key) != nil { checked.insert(k) } }
                w.row = t
            } else if at(r.key) == nil, w.keepsRow, account == nil || account == k.account, try store.thread(k) == nil { threads.append(r) }
        }
        for c in coming.values { if let d = c.draft, let t = before.first(where: { $0.key.account == c.account && $0.key.draft == d.old }), at(t.key) == nil, try store.draft(c.account, id: d.new) == nil { threads.append(t) } }
        threads.sort { placed($0) > placed($1) }
    }
    /// As many as Drafts shows, with those that are between two versions.
    var draftCount: Int {
        func missing(_ a: String, _ id: String) -> Bool { (account == nil || account == a) && ((try? store.draft(a, id: id)) ?? nil) == nil }
        return store.draftCount(account) + writers.filter { w in w.keepsRow && w.letter.kind == .edit && w.savedAs.map { missing(w.letter.account, $0) } ?? false }.count + coming.values.filter { c in c.draft.map { missing(c.account, $0.new) } ?? false }.count
    }
    /// Whether this thread gets lines in place of previews.
    func isLong(_ t: MailThread) -> Bool { summarize && t.messages.filter { !$0.isDraft }.count >= Summary.least }
    /// Said once, when Alex opens a thread that should have had lines.
    private func sayPaused() {
        guard summaryProblem == .signedOut, !toldPaused, let o = open, isLong(o) else { return }
        toldPaused = true; onToast("Email summaries are paused because Claude needs you to sign in again. See Settings > Summaries.")
    }
    /// Gmail has a newer version of this draft that the app is about to fetch, so the email stays open for it.
    private func due(_ k: ThreadKey) -> Bool { k.draft.map { moved[$0] != nil || (try? store.draft(k.account, id: $0)) ?? nil != nil } ?? false }
    private var showsTrash: Bool { if case .search = view { return SearchQuery(query).trash }; return view == .trash }
    /// Reads the next stretch of a long list as Alex scrolls towards its end.
    func more() { if threads.count >= limit { limit += pageSize; reload() } }
    func go(_ v: MailView) {
        limit = pageSize; view = v; checked = []; highlighted = nil; undoSearch(); showArchived = false; setOpen(nil); places = [:]; reload(); onStatus()
    }
    private func undoSearch() { searchTask?.cancel(); if case .search = view {} else { query = ""; found = [:]; searching = .done } }
    func search(_ q: String) {
        query = q; found = [:]; limit = pageSize; searching = .asking; searchTask?.cancel()
        if q.trimmingCharacters(in: .whitespaces).isEmpty { searching = .done; view = .inbox; setOpen(nil); reload(); return }
        view = .search(q); setOpen(nil); reload()
        // Cached mail answers at once. Gmail fills in what isn't cached.
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            var partial = false, failed = false
            for a in accounts where account == nil || account == a {
                let r: (ids: [String], more: Bool)?; if let e = engines[a] { r = try? await e.search(q) } else { r = nil }
                guard !Task.isCancelled, query == q else { return }
                if let r { found[a] = r.ids; partial = partial || r.more } else { failed = true }
                reload()
            }
            guard !Task.isCancelled, query == q else { return }
            searching = failed ? .failed : partial ? .partial : .done; onList()
        }
    }
    func setAccount(_ a: String?) {
        account = a; limit = pageSize; setOpen(nil); highlighted = nil; places = [:]
        if case .search = view { search(query) } else { reload() }
        onStatus()
    }
    func setLayout(_ l: MailLayout) { guard l != layout else { return }; layout = l; onThread(); onList() }
    func highlight(_ k: ThreadKey) { highlighted = k }
    func setOpen(_ t: MailThread?) {
        if let o = offered, open?.key == o.key, t?.key != o.key { attend() }   // Alex had it before him and moved on
        if let w = writer, t?.key != open?.key { writer = nil; w.detach(); windows.append(w); Task { await w.close() } }
        if t?.key != open?.key { tucked = false }
        if t?.key != open?.key { drawnOnce = false }
        if let t, view == .drafts, t.key.draft != nil, places[t.key] == nil { places[t.key] = t.date }
        open = t; drawn = nil; agreed = nil; refreshReview(); seen = Set(t?.messages.map(\.id) ?? []); fresh = Set(t?.messages.filter(\.isUnread).map(\.id) ?? []); if let t { highlighted = t.key }
        onThread(); if let lines { let k = t?.key; Task { await lines.opened(k) }; sayPaused() }
    }
    /// The thread a `letterbox://thread/<Gmail thread ID>` link names. Any web page can offer such a link, so it can only ever show an email.
    nonisolated static func linked(_ u: URL) -> String? {
        guard u.scheme?.lowercased() == "letterbox", u.host() == "thread", u.query() == nil, u.pathComponents.count == 2 else { return nil }
        let id = u.pathComponents[1]; return id.wholeMatch(of: /[0-9a-f]{1,20}/) == nil ? nil : id
    }
    /// Starts the message a `mailto:` link asks for, in a window of its own. Nothing is stored until Alex types or sends.
    func compose(_ l: MailLink, from a: String? = nil) {
        // A page that keeps offering links gets one window, not a pile of them.
        for w in windows where w.linked && w.idle { Task { await w.close() } }
        guard let w = startNew(l, from: a) else { onToast("Sign in to an account first"); return }
        if !l.hidden.isEmpty { w.tell("The link also asked for a hidden copy to \(l.hidden.joined(separator: ", ")). That was left out.") }
    }
    /// Opens what a `letterbox:` link names, then tells the page that sent it, which closes its tab. The page's ID comes after a `#`, which older builds ignore.
    func follow(_ u: URL) async {
        guard let id = Self.linked(u), await follow(id), let linkPage, let tab = u.fragment().flatMap(UUID.init(uuidString:)) else { return }
        var r = URLRequest(url: linkPage.appending(path: "opened").appending(path: tab.uuidString), timeoutInterval: 10); r.httpMethod = "POST"
        _ = try? await transport.send(r)   // if it doesn't get there, the tab stays open
    }
    /// Shows the email a link names, with its draft in the editor if it has one. False if it can't be found.
    @discardableResult func follow(_ id: String) async -> Bool {
        func find() -> MailThread? { for a in accounts { if let t = (try? store.thread(ThreadKey(account: a, id: id))) ?? nil { return t } }; return nil }
        var t = find(), reached = true
        if t == nil {
            // An agent may have saved the draft seconds ago.
            for e in engines.values { do { try await e.syncOnce() } catch { reached = false } }
            t = find()
        }
        guard let t else { onToast(reached ? "That email isn't here. It may have been deleted." : "Can't find that email, and Gmail can't be reached to look for it"); return false }
        visit(t); return true
    }
    /// Opens this email, in a list that has it.
    func visit(_ t: MailThread) {
        if let a = account, a != t.key.account { setAccount(nil) }
        func row() -> MailThread? { threads.first { $0.key.account == t.key.account && $0.key.id == t.key.id } }
        if row() == nil { go(t.inInbox ? .inbox : t.messages.allSatisfy { $0.labels.contains(Label.trash) } ? .trash : .all) }
        // The list can be shorter than the mailbox, so the email opens even without a row.
        let to = row() ?? t; if open?.key != to.key { setOpen(to) }; onList()
    }
    /// Opens an email because an agent asked. It stays unread, and Alex's keys don't act on it at once, because he may have meant the one that was there.
    func offer(_ work: () -> Void) { let was = open?.key; offered = nil; work(); if let k = open?.key, k != was { offered = (k, Date()) } }
    /// Alex does something, so what an agent opened has his attention now.
    func attend() { guard let o = offered else { return }; offered = nil; if open?.key == o.key, drawnOnce { shown(o.key, draft: drawn) } }
    private var drawnOnce = false
    /// Whether an agent changed what's on the screen so short ago that Alex can't have seen it.
    private func tooSoon() -> Bool { guard let o = offered, open?.key == o.key, Date().timeIntervalSince(o.at) < 1.5 else { return false }; onToast("An agent just opened this email. Press again if you mean this one."); return true }
    /// Called once the email is really on screen. A reply that arrived since stays unread.
    func shown(_ k: ThreadKey, draft: String?) {
        guard let o = open, o.key == k else { return }
        if writer?.letter.kind != .edit, drawn != draft { drawn = draft; onReview() }   // the editor says when it has drawn a draft
        drawnOnce = true; if offered?.key == k { return }
        let ids = o.messages.filter { $0.isUnread && seen.contains($0.id) }.map(\.id)
        if !ids.isEmpty { perform([Change(account: k.account, ids: ids, add: [], remove: [Label.unread])], note: nil) }
    }
    func move(_ step: Int) {
        guard !threads.isEmpty else { return }
        let i = highlighted.flatMap { h in threads.firstIndex { $0.key == h } } ?? (step > 0 ? -1 : 0)
        let t = threads[max(0, min(threads.count - 1, i + step))]
        highlighted = t.key
        if open != nil || layout == .split { if open?.key != t.key { setOpen(t) } }
        onList()
    }

    // MARK: Actions
    /// The email filling the window always wins over ones ticked in a list Alex can't see.
    var targets: [MailThread] {
        if let open, layout == .full { return [open] }
        if !checked.isEmpty { return threads.filter { checked.contains($0.key) } }
        if let open { return [open] }
        return threads.filter { $0.key == highlighted }
    }
    private func change(_ ts: [MailThread], add: [String], remove: [String], note: String?, ids: ((MailThread) -> [String])? = nil) {
        // Only the messages Alex can see now. A reply that lands meanwhile is left alone.
        perform(ts.map { t in Change(account: t.key.account, ids: ids?(t) ?? t.messages.map(\.id), add: add, remove: remove) }, note: note)
    }
    func perform(_ changes: [Change], note: String?) { do { _ = done(try store.perform(changes.filter { !$0.ids.isEmpty }), note: note) } catch { onToast("That didn't work: \(error)") } }
    /// What follows any change that's in the queue for Gmail. Returns the undo step's ID.
    @discardableResult func done(_ did: [Change], note: String?, agent: Bool = false, draft: (old: String, new: String)? = nil) -> String? {
        var id: String?
        if let note, !did.isEmpty { let s = Step(note: note, did: did, agent: agent, draft: draft); undo.append(s); id = s.id; onToast(note + "  ·  " + KeyName.pretty(shortcuts.keys("undo").first ?? "") + " to undo") }
        for a in Set(did.map(\.account)) { if let e = engines[a] { let d = did.contains { $0.draft == true }; Task { do { try await d ? e.syncOnce() : e.push() } catch {} } } }
        reload(); return id
    }
    /// The draft versions that taking this step back would put in Trash.
    func wouldTrash(_ s: Step) -> [(account: String, message: String)] { s.did.map(\.inverse).filter { $0.draft == true && $0.add.contains(Label.trash) }.flatMap { c in c.ids.map { (c.account, $0) } } }
    /// Takes this step back and returns what that changed. A draft that Alex has changed, scheduled or sent since is never put in Trash by it, whatever kind of step this is.
    private func back(_ s: Step) throws -> [Change] {
        for (a, m) in wouldTrash(s) {
            if store.sendState(a, message: m) != nil || leaving.contains(m) { throw AgentError("sending", "That draft has been sent, or is being sent now") }
            if store.laterJobs(a).contains(where: { $0.message == m }) { throw AgentError("scheduled", "That draft is scheduled, so it stays as it is") }
            if !store.live(a, message: m) && coming[m] == nil || store.newer(a, message: m) != nil || writers.contains(where: { w in !w.untouched && (w.letter.replaces == m || w.letter.version == m) }) { throw AgentError("changed", "That draft has changed since, so it stays as it is") }
        }
        let did = try store.perform(s.did.reversed().map(\.inverse)); if let d = s.draft { moved[d.new] = d.old; moved[d.old] = nil }; done(did, note: nil); return did
    }
    /// A step that an agent made and that's still there to take back.
    func agentStep(_ id: String) -> Step? { undo.first { $0.id == id && $0.agent } }
    /// Takes back one change an agent made. That can be undone too, with the ID this returns. Nil if there was nothing left to change.
    func takeBack(_ s: Step) throws -> String? {
        guard let i = undo.firstIndex(where: { $0.id == s.id }) else { return nil }
        // A later change to the same thing is the one that counts, and it's often Alex's.
        if undo[(i + 1)...].contains(where: { !$0.touched.isDisjoint(with: s.touched) }) { throw AgentError("changed", "Something later changed the same mail, so this can't be undone by itself") }
        let did = try back(s); undo.removeAll { $0.id == s.id }; guard !did.isEmpty else { return nil }
        let x = Step(note: "Agent: undid “\(s.note)”", did: did, agent: true, draft: s.draft.map { ($0.new, $0.old) }); undo.append(x); onToast(x.note); return x.id
    }
    /// An agent's draft is at Gmail. Alex hears of it and can take it back, whether or not this Mac has fetched it yet. `old` is the version it took the place of.
    func saved(_ a: String, _ version: String, old: String?, note: String, draft: (old: String, new: String)? = nil) -> String {
        if let draft { moved[draft.old] = draft.new; moved[draft.new] = nil }
        if !store.live(a, message: version) { coming[version] = (a, draft) }
        return done((old.map { [Change(account: a, ids: [$0], add: [Label.trash], remove: [], draft: true)] } ?? []) + [Change(account: a, ids: [version], add: [], remove: [Label.trash], draft: true)], note: note, agent: true, draft: draft) ?? ""
    }
    func unheard(_ id: String, _ a: String, old: String?, note: String) { unheard[id] = (a, note, old) }
    private func hearSaves() {
        for (id, x) in unheard {
            let l = (try? store.words(id)) ?? nil
            // Once Alex has it open the words are his, and so is the draft.
            if l == nil || store.binned(id) || writers.contains(where: { $0.letter.id == id }) { unheard[id] = nil } else if l!.1, let v = l!.0.version { unheard[id] = nil; _ = saved(x.account, v, old: x.old, note: x.note) }
        }
    }
    /// When each account was last in step with Gmail. Written down at most once a minute, for agents that read while the app is closed.
    private(set) var syncedAt: [String: Date] = [:]
    private var syncedSaved = Date.distantPast
    private func synced(_ a: String) {
        coming = coming.filter { $0.value.account != a }; syncedAt[a] = Date(); guard Date().timeIntervalSince(syncedSaved) > 60 || syncedAt.count == 1 else { return }
        syncedSaved = Date(); saveSynced()
    }
    func saveSynced() { if let d = try? JSONEncoder().encode(syncedAt.mapValues(\.timeIntervalSince1970)) { try? d.write(to: AgentCLI.times(folder), options: .atomic) } }
    /// Send and Done has put this mail away. The message has gone, but the email it answers can still come back.
    func filed(_ did: [Change]) { if !did.isEmpty { undo.append(Step(note: "archiving. What you sent or scheduled stays that way", did: did)) } }
    var undoDone: String { "  ·  " + KeyName.pretty(shortcuts.keys("undo").first ?? "") + " brings the email back" }
    /// Deletes a message Alex was writing, with the words that are only here. False if there are none, so the draft at Gmail is all there is.
    func discard(letter id: String) -> Bool {
        guard let x = try? store.words(id), !x.1 else { return false }
        do { _ = done(try store.bin(letter: id), note: "Draft deleted") } catch { onToast("That didn't work: \(error)") }; return true
    }
    private func count(_ n: Int) -> String { n == 1 ? "1 email" : "\(n) emails" }
    private let lateNote = "A new reply just arrived, so this email stays in your inbox"
    /// A reply that arrived after Alex opened the email stays in the inbox until he opens it again.
    private func withoutLate(_ ts: [MailThread]) -> ([MailThread], Bool) {
        guard let o = open, let i = ts.firstIndex(where: { $0.key == o.key }) else { return (ts, false) }
        var ts = ts; let n = ts[i].messages.count
        ts[i].messages.removeAll { !seen.contains($0.id) && !$0.labels.contains(Label.sent) }
        return (ts, ts[i].messages.count < n)
    }
    /// Runs `work`, which takes these emails off the list, then moves on. If Alex was reading one, the email below opens; after the last one he's back at the list. Nothing above opens, as he has passed it and opening marks it read.
    private func moveOn(from keys: Set<ThreadKey>, _ work: () -> Void) {
        let last = threads.lastIndex { keys.contains($0.key) }, below = last.flatMap { threads[($0 + 1)...].first?.key }, above = last.flatMap { threads[..<$0].last { !keys.contains($0.key) }?.key }
        let reading = open.map { keys.contains($0.key) } ?? false
        checked = []; if reading { setOpen(nil) }
        if open == nil, let k = below ?? above { highlighted = k }   // before the list redraws, so it doesn't scroll to the top and back
        work()
        if reading, let below, let t = threads.first(where: { $0.key == below }) { setOpen(t); onList() }
        else if open == nil, let k = below ?? above, threads.contains(where: { $0.key == k }) { highlighted = k; onList() }
    }
    /// The email under this one, if there is one.
    func below(_ k: ThreadKey) -> ThreadKey? { threads.firstIndex { $0.key == k }.flatMap { threads[($0 + 1)...].first?.key } }
    /// `what` says which labels to add and remove in an account, because a label's ID in one can be another label's in the next.
    private func clear(_ ts: [MailThread], note: String, to: Change.Place? = nil, _ what: (String) -> (add: [String], remove: [String])) {
        guard !ts.isEmpty else { return }
        let (ts, late) = withoutLate(ts)
        moveOn(from: Set(ts.map(\.key))) { perform(ts.map { t in let w = what(t.key.account); return Change(account: t.key.account, ids: t.messages.filter { !$0.isDraft }.map(\.id), add: w.add, remove: w.remove, to: to) }, note: note) }
        if late { onToast(lateNote) }
    }
    private func asideID(_ a: String) -> [String] { store.labelID(a, Label.aside).map { [$0] } ?? [] }
    /// Done takes an email out of Set Aside as well as out of the inbox.
    private func finish(_ ts: [MailThread]) { if !ts.isEmpty { cue(.done) }; clear(ts, note: count(ts.count) + " done") { (add: [], remove: [Label.inbox] + asideID($0)) } }
    private var labelling = false
    /// Whether B would bring this email back. One with a new reply is in the inbox again, so there B puts it away like any other.
    func bringsBack(_ t: MailThread) -> Bool { t.aside && (view == .setAside || !t.inInbox) }
    /// Puts these emails away for later, or back in the inbox if they all are already.
    private func setAside() {
        let t = targets.filter { $0.messages.contains { !$0.isDraft } }
        if inDrafts || view == .trash || t.isEmpty { if !targets.isEmpty { onToast(view == .trash ? "Move it back to the inbox first" : "Drafts can't be set aside") }; return }
        if t.allSatisfy(bringsBack) { backToInbox(t); return }
        func put() { clear(t, note: count(t.count) + " set aside", to: .aside) { (add: asideID($0), remove: [Label.inbox]) } }
        let without = Set(t.map(\.key.account)).filter { asideID($0).isEmpty }; if without.isEmpty { put(); return }
        // The first time in each account, Gmail has to make the label.
        guard !labelling else { return }; labelling = true
        Task { defer { labelling = false }
            do { for a in without { guard let e = engines[a] else { throw GmailError.signInNeeded }; _ = try await e.label(Label.aside) }; put() } catch { onToast("Not set aside. Gmail has to make a label for it first. \(SyncEngine.reason(error)).") } }
    }
    private func backToInbox(_ ts: [MailThread]) {
        func work() {
            perform(ts.flatMap { t -> [Change] in
                let a = t.key.account, all = t.messages.filter { !$0.isDraft }, got = all.filter { !$0.labels.contains(Label.sent) }, back = got.isEmpty && t.aside ? all : got
                return [Change(account: a, ids: back.map(\.id), add: [Label.inbox], remove: [Label.trash] + asideID(a), to: .inbox), Change(account: a, ids: all.filter { m in !back.contains { $0.id == m.id } }.map(\.id), add: [], remove: asideID(a))]
            }, note: "Moved to inbox")
        }
        if view == .setAside { moveOn(from: Set(ts.map(\.key)), work) } else { work() }
    }
    /// Whether Done in the list would do anything for this row.
    func canFinish(_ t: MailThread) -> Bool { (t.inInbox || t.aside) && !inDrafts && view != .trash }
    /// Done for one row in the list, whatever is open or ticked elsewhere.
    func finish(_ k: ThreadKey) {
        guard !tooSoon(), let t = threads.first(where: { $0.key == k }), canFinish(t) else { return }
        let ticks = checked
        finish([t])
        checked = ticks.intersection(threads.map(\.key)).subtracting([k]); onList()
    }
    func setLabel(_ name: String, on: Bool, for ts: [MailThread]? = nil) {
        let ids = Dictionary(store.labels().filter { $0.name == name }.map { ($0.account, $0.id) }, uniquingKeysWith: { a, _ in a })
        perform((ts ?? targets).compactMap { t in ids[t.key.account].map { Change(account: t.key.account, ids: t.messages.filter { !$0.isDraft }.map(\.id), add: on ? [$0] : [], remove: on ? [] : [$0]) } }, note: (on ? "Added " : "Removed ") + name)
    }
    func moveTo(_ name: String, for given: [MailThread]? = nil) {
        let ids = Dictionary(store.labels().filter { $0.name == name }.map { ($0.account, $0.id) }, uniquingKeysWith: { a, _ in a }), (ts, late) = withoutLate(given ?? targets)
        moveOn(from: Set(ts.map(\.key).filter { ids[$0.account] != nil })) { perform(ts.compactMap { t in ids[t.key.account].map { Change(account: t.key.account, ids: t.messages.filter { !$0.isDraft }.map(\.id), add: [$0], remove: [Label.inbox] + asideID(t.key.account).filter { $0 != ids[t.key.account] }) } }, note: "Moved to " + name) }
        if late { onToast(lateNote) }
    }

    /// For the buttons above an email: they act on that email, whatever is ticked in the list.
    func runOnOpen(_ id: String) { if layout == .split, open != nil, !checked.isEmpty { checked = []; onList() }; run(id) }
    /// A draft's row stands for the draft, so commands that would remove the conversation behind it stay off there.
    private var inDrafts: Bool { if case .search = view { return SearchQuery(query).has.contains(Label.draft) }; return view == .drafts || view == .scheduled }
    func run(_ id: String) {
        if let c = Command.all.first(where: { $0.id == id }), ["Email", "Write"].contains(c.group), c.id != "compose", tooSoon() { return }
        attend(); if onCommand(id) { return }
        switch id {
        case "next": move(1)
        case "previous": move(-1)
        case "open" where open != nil && review?.later != nil: onToast("This is scheduled. Press \(KeyName.pretty(shortcuts.keys("edit").first ?? "D")) to cancel it and edit.")
        case "open" where open != nil && (review != nil || writer?.tucked == true): write(.edit)
        case "open": if let h = highlighted, let t = threads.first(where: { $0.key == h }) { setOpen(t); onList() }
        case "back": if let w = writer, w.letter.kind != .edit { Task { await w.close() } } else if open != nil { setOpen(nil); onList() } else if !checked.isEmpty { checked = []; onList() } else if view != .inbox { go(.inbox) }
        case "select": if let h = highlighted { if checked.remove(h) == nil { checked.insert(h) }; onList() }
        case "done": let t = targets.filter { $0.inInbox || $0.aside }; if t.isEmpty { if !targets.isEmpty { onToast("Already archived") } } else { finish(t) }
        case "inbox": backToInbox(targets)
        case "setAside": setAside()
        case "trash":
            let t = targets.filter { $0.messages.contains { !$0.isDraft } }
            if view == .trash { onToast("Already in Trash") } else if inDrafts || t.isEmpty { discardOpen() } else { clear(t, note: count(t.count) + " deleted") { _ in (add: [Label.trash], remove: [Label.inbox]) } }
        case "discard": discardOpen()
        case "reply": write(.reply)
        case "replyAll": write(.all)
        case "forward": write(.forward)
        case "compose": write(.new)
        case "edit": write(.edit)
        case "foldDraft": if let w = writer { w.tuck(!w.tucked) } else { onToast("There's no open draft here to collapse") }
        case "send": if let w = writer { w.send(done: false) } else { sendReviewed(done: false) }
        case "sendDone": if let w = writer { w.send(done: true) } else { sendReviewed(done: true) }
        case "sendLater": if let w = writer { w.sendLater() } else { laterReviewed() }
        case "attach", "link", "bullets", "numbers": if let w = writer { w.tool(id) } else { onToast("Open a draft or start a message first") }
        case "goScheduled": go(.scheduled)
        case "goOutbox": openOutbox()
        case "undo":
            guard let s = undo.last else { onToast("Nothing to undo"); return }
            do { _ = try back(s); undo.removeAll { $0.id == s.id }; onToast("Undone: " + s.note) }
            catch let e as AgentError { undo.removeAll { $0.id == s.id }; onToast(e.message) }   // or it would stand in the way of everything before it
            catch { onToast("That couldn't be undone: \(error)") }
        case "pin":
            let t = targets; guard !t.isEmpty else { return }
            if t.allSatisfy(\.starred) { change(t, add: [], remove: [Label.starred], note: "Unpinned") } else { change(t, add: [Label.starred], remove: [], note: "Pinned") { [$0.messages.last { !$0.isDraft }?.id].compactMap { $0 } } }
        case "read": change(targets, add: [], remove: [Label.unread], note: "Marked as read")
        case "unread":
            let t = targets; if open != nil { setOpen(nil) }
            change(t, add: [Label.unread], remove: [], note: "Marked as unread") { [$0.messages.last { !$0.isDraft }?.id].compactMap { $0 } }
        case "goInbox": go(.inbox); case "goDrafts": go(.drafts); case "goNeedsUser": go(.needsUser); case "goSetAside": go(.setAside); case "goPinned": go(.pinned); case "goSent": go(.sent); case "goTrash": go(.trash); case "goAll": go(.all)
        case "layout": setLayout(layout == .full ? .split : .full)
        case "order": setNewestFirst(!newestFirst); onToast(newestFirst ? "Newest message at the top" : "Newest message at the bottom")
        case "archived": if view != .inbox { go(.inbox) }; showArchived.toggle(); reload()
        case "account":
            guard accounts.count > 1 else {
                if let a = known.first(where: { !accounts.contains($0.email) }) { onToast("\(a.name) isn't signed in. Sign in under Settings > Accounts."); onSignIn() }
                return
            }
            let all: [String?] = [nil] + accounts.map { $0 }; setAccount(all[((all.firstIndex { $0 == account } ?? 0) + 1) % all.count]); onToast(account.map(accountName) ?? "Both accounts")
        case "unsubscribe": unsubscribe()
        case "refresh": setActive(true); onToast("Checking for mail")
        default: break
        }
    }

    // MARK: Files
    func file(_ m: MailMessage, part: String) async throws -> URL {
        guard let a = try store.body(m.account, m.id)?.attachments.first(where: { $0.partId == part }), let e = engines[m.account] else { throw GmailError.notFound }
        let dir = folder.appendingPathComponent("Attachments/\(m.account)/\(m.id)-\(part)")
        let url = dir.appendingPathComponent(Attachment.safeName(a.name))
        if FileManager.default.fileExists(atPath: url.path) { if Self.marked(url) { return url }; try FileManager.default.removeItem(at: url) }
        let d = try await e.attachment(message: m.id, id: a.attachmentId)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The file only gets its real name once macOS knows it came from outside.
        let part = dir.appendingPathComponent(".part-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: part) }
        try d.write(to: part); try Self.mark(part); try? FileManager.default.removeItem(at: url); try FileManager.default.moveItem(at: part, to: url)
        return url
    }
    /// A file that goes with a message being written, for a look before it's sent.
    static func carried(_ part: Data, _ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), u = dir.appendingPathComponent(Attachment.safeName(name))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try Mime(part).decoded.write(to: u); try mark(u); return u
    }
    static func marked(_ u: URL) -> Bool { u.quarantined }
    static func mark(_ u: URL) throws {
        var u = u, v = URLResourceValues()
        v.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment, kLSQuarantineAgentNameKey as String: "Letterbox"]
        try u.setResourceValues(v)
        guard marked(u) else { throw CocoaError(.fileWriteUnknown) }
    }
    func picture(_ message: String, cid: String) async throws -> (Data, String) {
        guard let m = open?.messages.first(where: { $0.id == message }), let a = try store.body(m.account, m.id)?.attachments.first(where: { $0.contentId == cid }) else { throw GmailError.notFound }
        return (try Data(contentsOf: try await file(m, part: a.partId)), a.mime)
    }
    /// Says so when a familiar name comes with an address Alex has never written to.
    func warning(_ m: MailMessage) -> String? {
        let f = m.from; if own.contains(f.email.lowercased()) { return m.verified || m.labels.contains(Label.sent) || m.isDraft ? nil : "This says it's from you, but Gmail couldn't confirm that." }
        if let r = f.name.range(of: #"[\w.+-]+@[\w-]+\.[\w.-]+"#, options: .regularExpression), f.name[r].lowercased() != f.email.lowercased() { return "The name shows \(f.name[r]), but this came from \(f.email)." }
        guard let k = contacts[f.name.lowercased()], !k.contains(f.email.lowercased()), let e = k.sorted().first else { return nil }
        return "You usually write to \(f.name) at \(e). This came from \(f.email)."
    }
}
