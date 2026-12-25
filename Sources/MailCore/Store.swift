import Foundation

public enum Label {
    public static let inbox = "INBOX", unread = "UNREAD", starred = "STARRED", trash = "TRASH", spam = "SPAM", sent = "SENT", draft = "DRAFT"
    /// The name of the label, which Gmail gives an ID of its own in each account.
    public static let aside = "Set Aside"
}
/// Set by Alex's agents. The order is the order of importance when messages disagree.
public enum Status: String, CaseIterable, Sendable {
    case needsUser, working, ready
    /// The label in Gmail.
    public var label: String { let l = Config.shared.labels; return switch self { case .needsUser: l.needsUser; case .working: l.working; case .ready: l.ready } }
    public var title: String { label.split(separator: "/").last.map(String.init) ?? label }
}
public enum MailView: Hashable, Sendable {
    case inbox, needsUser, setAside, drafts, scheduled, pinned, sent, trash, all, label(String), search(String)
    public var title: String {
        switch self { case .inbox: "Inbox"; case .needsUser: Status.needsUser.title; case .setAside: Label.aside; case .drafts: "Drafts"; case .scheduled: "Scheduled"; case .pinned: "Pinned"; case .sent: "Sent"; case .trash: "Trash"; case .all: "All mail"; case .label(let n): n; case .search: "Search" }
    }
}
/// `draft` is set in Drafts, where each draft has its own row even when two sit in one conversation.
public struct ThreadKey: Hashable, Sendable { public var account: String, id: String, draft: String?
    public init(account: String, id: String, draft: String? = nil) { self.account = account; self.id = id; self.draft = draft } }

public struct MailMessage: Identifiable, Sendable, Equatable {
    public var account: String, id: String, threadId: String, date: Date
    public var from: Address, to: [Address], cc: [Address], bcc: [Address]
    public var subject: String, snippet: String, labels: Set<String>, hasAttachments: Bool
    /// Gmail confirmed the sender's domain. Without this, anyone could have typed the address.
    public var verified: Bool
    public var isDraft: Bool { labels.contains(Label.draft) }
    public var isUnread: Bool { labels.contains(Label.unread) }
}
public struct MailThread: Identifiable, Sendable, Equatable {
    public var key: ThreadKey, messages: [MailMessage]
    public var status: Status?
    /// Alex has put it away for later.
    public var aside = false
    /// Drafts here that the server has, by the message ID of the version this Mac shows.
    public var jobs: [String: LaterJob] = [:]
    public var id: ThreadKey { key }
    public var last: MailMessage { messages[messages.count - 1] }
    /// The draft under review: the row's own in Drafts, otherwise the newest.
    public var draft: MailMessage? { messages.last { $0.isDraft } }
    public var drafts: Int { messages.filter(\.isDraft).count }
    private var row: MailMessage? { key.draft == nil ? nil : draft }
    public var date: Date { (row ?? last).date }
    public var subject: String { if let r = row { return r.subject.isEmpty ? "(no subject)" : r.subject }; return messages.first { !$0.subject.isEmpty }?.subject ?? "(no subject)" }
    public var unread: Bool { messages.contains { $0.isUnread } }
    public var starred: Bool { messages.contains { $0.labels.contains(Label.starred) } }
    public var inInbox: Bool { messages.contains { $0.labels.contains(Label.inbox) } }
    public var hasDraft: Bool { messages.contains { $0.isDraft } }
    /// Set only if every draft here is scheduled, so there's nothing left to finish. Trouble comes first, then the soonest.
    private var waiting: (version: String, job: LaterJob)? {
        let ds = messages.filter(\.isDraft).map { ($0.id, jobs[$0.id]) }; guard ds.allSatisfy({ $0.1 != nil }) else { return nil }
        return ds.map { (version: $0.0, job: $0.1!) }.min { a, b in let x = a.job.word(a.version) == LaterJob.waits, y = b.job.word(b.version) == LaterJob.waits; return x != y ? y : a.job.due < b.job.due }
    }
    public var later: LaterJob? { waiting?.job }
    /// What became of the scheduled draft, in a word or two.
    public var laterWord: String? { waiting.map { $0.job.word($0.version) } }
    public var hasAttachments: Bool { messages.contains { $0.hasAttachments } }
    /// The preview comes from the last message that was actually sent.
    public var snippet: String { (row ?? messages.last { !$0.isDraft } ?? last).snippet }
    public func names(own: Set<String>) -> String {
        if let r = row { return r.to.isEmpty ? "To: nobody yet" : "To: " + r.to.prefix(3).map(\.display).joined(separator: ", ") }
        var seen = Set<String>(), out: [Address] = []
        for m in messages where !m.isDraft && !own.contains(m.from.email.lowercased()) && seen.insert(m.from.email.lowercased()).inserted { out.append(m.from) }
        let people: String
        if out.isEmpty {
            let to = messages.flatMap(\.to).filter { !own.contains($0.email.lowercased()) && seen.insert($0.email.lowercased()).inserted }
            people = to.isEmpty ? "Me" : "To: " + to.prefix(3).map(\.display).joined(separator: ", ")
        } else { people = out.count == 1 ? out[0].display : out.suffix(3).map(\.first).joined(separator: ", ") }
        return hasDraft ? (laterWord ?? "Draft") + ", " + people : people
    }
    public var face: Address { row?.to.first ?? (messages.last { !$0.isDraft } ?? last).from }
}
public struct MessageBody: Sendable { public var html: String?; public var text: String?; public var attachments: [Attachment]
    /// How to leave the mailing list it came from.
    public var exit: ListExit?
    public init(html: String?, text: String?, attachments: [Attachment]) { self.html = html; self.text = text; self.attachments = attachments } }
public struct StoredLabel: Sendable, Hashable { public var account: String, id: String, name: String, user: Bool }
public struct Change: Codable, Hashable, Sendable {
    public var account: String, ids: [String], add: [String], remove: [String]
    /// The IDs are draft versions. Gmail's bulk call answers as if it worked on a version that's gone, so these go one at a time.
    public var draft: Bool?
    /// Where this puts the mail. Gmail is then asked for all of `add`, even what this Mac thinks is there already. Alex's other Mac may just have taken that away, and the mail would end up nowhere.
    public enum Place: String, Codable, Sendable { case aside, inbox }
    public var to: Place?
    public init(account: String, ids: [String], add: [String], remove: [String], draft: Bool? = nil, to: Place? = nil) { self.account = account; self.ids = ids; self.add = add; self.remove = remove; self.draft = draft; self.to = to }
    public var inverse: Change { Change(account: account, ids: ids, add: remove, remove: add, draft: draft) }
    func same(as c: Change) -> Bool { account == c.account && ids == c.ids && add == c.add && remove == c.remove && draft == c.draft }
}
/// With `refused`, Gmail won't take the change and only its own version of this mail still has to be fetched.
struct PendingChange { var id: Int64; var change: Change; var refused = false }

public final class Store: Sendable {
    let w: SQLite, r: SQLite

    public init(path: String) throws {
        w = try SQLite(path: path)
        try Self.upgrade(w)
        try w.script("""
        CREATE TABLE IF NOT EXISTS accounts(id TEXT PRIMARY KEY, history TEXT, phase INTEGER NOT NULL DEFAULT 0, page TEXT, checked INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS messages(pk INTEGER PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, id TEXT NOT NULL, thread TEXT NOT NULL, date INTEGER NOT NULL,
          sender TEXT NOT NULL, rcpt TEXT NOT NULL, cc TEXT NOT NULL, bcc TEXT NOT NULL, reply_to TEXT NOT NULL, subject TEXT NOT NULL, snippet TEXT NOT NULL, html TEXT, text TEXT,
          message_id TEXT NOT NULL, refs TEXT NOT NULL, extra TEXT NOT NULL, verified INTEGER NOT NULL, files INTEGER NOT NULL, UNIQUE(account,id));
        CREATE INDEX IF NOT EXISTS by_thread ON messages(account,thread,date);
        CREATE INDEX IF NOT EXISTS by_date ON messages(date);
        CREATE TABLE IF NOT EXISTS labels(account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, id TEXT NOT NULL, name TEXT NOT NULL, user INTEGER NOT NULL, PRIMARY KEY(account,id));
        CREATE TABLE IF NOT EXISTS message_labels(message INTEGER NOT NULL REFERENCES messages(pk) ON DELETE CASCADE, label TEXT NOT NULL, PRIMARY KEY(message,label)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS by_label ON message_labels(label,message);
        CREATE TABLE IF NOT EXISTS attachments(message INTEGER NOT NULL REFERENCES messages(pk) ON DELETE CASCADE, part TEXT NOT NULL, info TEXT NOT NULL, PRIMARY KEY(message,part));
        CREATE TABLE IF NOT EXISTS pending(id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, change TEXT NOT NULL, sending INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS image_senders(address TEXT PRIMARY KEY);
        CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(subject, people, body, content='', contentless_delete=1, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        UPDATE pending SET sending=2 WHERE sending=1;
        """ + Self.draftTables + Self.summaryTable + Self.laterTable + Self.leftTable)
        if try w.rows("SELECT 1 FROM pragma_table_info('later_moves') WHERE name='again'", [], { $0.int(0) }).isEmpty { try w.script("ALTER TABLE later_moves ADD COLUMN again INTEGER NOT NULL DEFAULT 0") }
        r = try SQLite(path: path)
    }
    /// Reads stored mail while the app is closed. It changes nothing, not even the layout of an older file.
    public init(reading path: String) throws {
        w = try SQLite(path: path, reading: true); r = w
        guard try w.rows("PRAGMA user_version", [], { $0.int(0) }).first == Self.version else { throw SQLError(description: "this mail was stored by another version of the app") }
    }
    static let version: Int64 = 3
    /// Mail can always be downloaded again, so a new layout drops it and starts over. Waiting changes and picture senders exist only here and are kept.
    private static func upgrade(_ w: SQLite) throws {
        let had = try w.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard had != version else { return }
        guard had < version else { throw SQLError(description: "this mail was stored by a newer version of the app") }
        try w.transaction {
            // Version 2 only added tables, so mail stored by version 1 stays. Version 3 moved the files of unsaved messages to a table of their own, where version 2 would miss them.
            if had < 1, try !w.rows("SELECT 1 FROM sqlite_master WHERE name='messages'", [], { $0.int(0) }).isEmpty {
                try w.script("DROP TABLE message_labels; DROP TABLE attachments; DROP TABLE search; DROP TABLE messages; UPDATE accounts SET history=NULL, phase=0, page=NULL, checked=0;")
            }
            try w.script("PRAGMA user_version=\(version)")
        }
    }
    func read<T>(_ f: (SQLite) throws -> T) rethrows -> T { r.lock.lock(); defer { r.lock.unlock() }; return try f(r) }
    private func json<T: Encodable>(_ v: T) -> String { String(decoding: (try? JSONEncoder().encode(v)) ?? Data("[]".utf8), as: UTF8.self) }
    static func un<T: Decodable>(_ s: String, _ d: T) -> T { (try? JSONDecoder().decode(T.self, from: Data(s.utf8))) ?? d }
    private func marks(_ n: Int) -> String { Array(repeating: "?", count: n).joined(separator: ",") }

    // MARK: Accounts
    public func accounts() -> [String] { (try? read { try $0.rows("SELECT id FROM accounts ORDER BY rowid") { $0.text(0) } }) ?? [] }
    public func addAccount(_ id: String) throws { try w.transaction { try w.run("INSERT OR IGNORE INTO accounts(id) VALUES(?)", [id]) } }
    public func removeAccount(_ id: String) throws {
        try w.transaction {
            try w.run("DELETE FROM search WHERE rowid IN (SELECT pk FROM messages WHERE account=?)", [id])
            try w.run("DELETE FROM pending WHERE account=?", [id]); try w.run("DELETE FROM accounts WHERE id=?", [id])
        }
    }
    struct SyncState { var history: String?; var phase: Int; var page: String?; var checked: Int64 }
    func state(_ a: String) throws -> SyncState {
        try read { try $0.rows("SELECT history,phase,page,checked FROM accounts WHERE id=?", [a]) { SyncState(history: $0.optText(0), phase: Int($0.int(1)), page: $0.optText(2), checked: $0.int(3)) } }.first ?? SyncState(history: nil, phase: 0, page: nil, checked: 0) }
    func setHistory(_ a: String, _ h: String) throws { try w.transaction { try w.run("UPDATE accounts SET history=? WHERE id=?", [h, a]) } }
    func setPhase(_ a: String, _ p: Int, _ page: String?) throws { try w.transaction { try w.run("UPDATE accounts SET phase=?, page=? WHERE id=?", [p, page, a]) } }
    func setChecked(_ a: String, _ t: Int64) throws { try w.transaction { try w.run("UPDATE accounts SET checked=? WHERE id=?", [t, a]) } }
    public func messageCount(_ a: String) -> Int { Int((try? read { try $0.rows("SELECT count(*) FROM messages WHERE account=?", [a]) { $0.int(0) } })?.first ?? 0) }

    // MARK: Labels
    func setLabels(_ a: String, _ ls: [GLabel]) throws {
        try w.transaction {
            try w.run("DELETE FROM labels WHERE account=?", [a])
            for l in ls { try w.run("INSERT INTO labels VALUES(?,?,?,?)", [a, l.id, l.name, l.type == "user"]) }
        }
    }
    public func labels() -> [StoredLabel] { (try? read { try $0.rows("SELECT account,id,name,user FROM labels ORDER BY name COLLATE NOCASE") { StoredLabel(account: $0.text(0), id: $0.text(1), name: $0.text(2), user: $0.bool(3)) } }) ?? [] }

    /// Gmail sees "Set aside" and "set Aside" as one label.
    public func labelID(_ a: String, _ name: String) -> String? { labels().first { $0.account == a && $0.user && $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }

    // MARK: Writing messages
    func save(_ list: [ParsedMessage], account a: String, replace: Bool = false) throws {
        guard !list.isEmpty else { return }
        try w.transaction {
            for m in list {
                let body = m.text ?? m.html.map(MessageParser.plain(html:)) ?? ""
                var pk = try w.rows("SELECT pk FROM messages WHERE account=? AND id=?", [a, m.id]) { $0.int(0) }.first
                if let pk {
                    // Stored mail never changes except for labels, and a background fetch may carry older ones.
                    if !replace { continue }
                    try w.run("DELETE FROM message_labels WHERE message=?", [pk])
                } else {
                    try w.run("INSERT INTO messages(account,id,thread,date,sender,rcpt,cc,bcc,reply_to,subject,snippet,html,text,message_id,refs,extra,verified,files) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                              [a, m.id, m.threadId, m.date, json(m.from), json(m.to), json(m.cc), json(m.bcc), json(m.replyTo), m.subject, m.snippet, m.html, m.text, m.messageId, m.references, json(m.extra), m.verified, m.attachments.contains { !$0.inline }])
                    pk = w.lastID
                    for (i, t) in m.attachments.enumerated() { try w.run("INSERT OR REPLACE INTO attachments VALUES(?,?,?)", [pk, t.partId.isEmpty ? "x\(i)" : t.partId, json(t)]) }
                    let people = ([m.from] + m.to + m.cc + m.bcc).map { $0.name + " " + $0.email }.joined(separator: " ")
                    try w.run("INSERT INTO search(rowid,subject,people,body) VALUES(?,?,?,?)", [pk, m.subject, people, String(body.prefix(200_000)) + " " + m.attachments.map(\.name).joined(separator: " ")])
                }
                for l in m.labels { try w.run("INSERT OR IGNORE INTO message_labels VALUES(?,?)", [pk, l]) }
            }
            try reapply(a, ids: Set(list.map(\.id)))
        }
    }
    func delete(_ ids: [String], account a: String) throws {
        guard !ids.isEmpty else { return }
        try w.transaction { try drop(ids, a) }
    }
    /// The same inside a transaction that's already open.
    func drop(_ ids: [String], _ a: String) throws {
        for i in ids {
            try w.run("DELETE FROM search WHERE rowid IN (SELECT pk FROM messages WHERE account=? AND id=?)", [a, i])
            try w.run("DELETE FROM messages WHERE account=? AND id=?", [a, i])
        }
    }
    /// Label changes reported by Gmail. Changes of ours that are still waiting go back on top.
    func applyRemote(_ a: String, _ changes: [(id: String, add: [String], remove: [String])]) throws {
        guard !changes.isEmpty else { return }
        try w.transaction {
            for c in changes { try change(a, [c.id], add: c.add, remove: c.remove) }
            try reapply(a, ids: Set(changes.map(\.id)))
        }
    }
    func change(_ a: String, _ ids: [String], add: [String], remove: [String]) throws {
        for i in ids {
            for l in add { try w.run("INSERT OR IGNORE INTO message_labels SELECT pk,? FROM messages WHERE account=? AND id=?", [l, a, i]) }
            for l in remove { try w.run("DELETE FROM message_labels WHERE label=? AND message=(SELECT pk FROM messages WHERE account=? AND id=?)", [l, a, i]) }
        }
    }
    private func reapply(_ a: String, ids: Set<String>) throws {
        for p in try pendingRows(a) where !p.refused {
            let hit = p.change.ids.filter(ids.contains)
            if !hit.isEmpty { try change(a, hit, add: p.change.add, remove: p.change.remove) }
        }
    }
    private func pendingRows(_ a: String) throws -> [PendingChange] {
        try w.rows("SELECT id,change,sending FROM pending WHERE account=? ORDER BY id", [a]) { PendingChange(id: $0.int(0), change: Self.un($0.text(1), Change(account: a, ids: [], add: [], remove: [])), refused: $0.int(2) == 3) } }

    // MARK: Alex's actions
    /// Applies a change on screen and queues it for Gmail in one step. Returns what really changed, for undo.
    public func perform(_ changes: [Change]) throws -> [Change] {
        try w.transaction {
            var done: [Change] = []
            for c in changes {
                var groups: [[[String]]: [String]] = [:], ids = c.ids
                if c.draft == true, c.remove.contains(Label.trash) {
                    for id in c.ids { for v in try unbin(c.account, id) where v != id {
                        // A save that was under way went on after the deletion. What comes back is the version it made.
                        let x = Change(account: c.account, ids: [v], add: [], remove: [Label.trash], draft: true); try queue(x); done.append(x); ids.removeAll { $0 == id }
                    } }
                }
                for id in ids {
                    let have = Set(try w.rows("SELECT label FROM message_labels WHERE message=(SELECT pk FROM messages WHERE account=? AND id=?)", [c.account, id]) { $0.text(0) })
                    // A version saved a moment ago may not be stored here yet. Its ID is enough for Gmail.
                    let new = try c.draft == true && have.isEmpty && w.rows("SELECT 1 FROM messages WHERE account=? AND id=?", [c.account, id], { $0.int(0) }).isEmpty
                    let add = new ? c.add : c.add.filter { !have.contains($0) }, remove = new ? c.remove : c.remove.filter(have.contains)
                    if !add.isEmpty || !remove.isEmpty { groups[[add, remove], default: []].append(id) }
                }
                for (k, ids) in groups {
                    let real = Change(account: c.account, ids: ids, add: k[0], remove: k[1], draft: c.draft)
                    try change(c.account, ids, add: k[0], remove: k[1])
                    if c.draft == true, k[0].contains(Label.trash) { try bin(c.account, ids) }
                    // Undo of something never sent just cancels it. Once tried, Gmail may have done it even if no answer came back,
                    // so undo must be sent as well. sending: 0 never tried, 1 on its way, 2 tried with no answer, 3 refused.
                    var ask = real; if c.to != nil { ask.add = c.add; ask.to = c.to }
                    if let twin = try w.rows("SELECT id,change FROM pending WHERE account=? AND sending=0 ORDER BY id DESC LIMIT 1", [c.account], { ($0.int(0), Self.un($0.text(1), real)) }).first, twin.1.same(as: real.inverse) {
                        try w.run("DELETE FROM pending WHERE id=?", [twin.0])
                    } else { try w.run("INSERT INTO pending(account,change) VALUES(?,?)", [c.account, json(ask)]) }
                    done.append(real)
                }
            }
            return done
        }
    }
    /// Applies and queues one change inside a transaction that's already open.
    func queue(_ c: Change) throws { guard !c.ids.isEmpty else { return }; try change(c.account, c.ids, add: c.add, remove: c.remove); try w.run("INSERT INTO pending(account,change) VALUES(?,?)", [c.account, json(c)]) }
    func nextPending(_ a: String) throws -> PendingChange? {
        try w.transaction {
            guard let p = try pendingRows(a).first else { return nil }
            if !p.refused { try w.run("UPDATE pending SET sending=1 WHERE id=?", [p.id]) }; return p
        }
    }
    func releasePending(_ id: Int64) throws { try w.transaction { try w.run("UPDATE pending SET sending=2 WHERE id=? AND sending!=3", [id]) } }
    /// Gmail won't take it. It stays on the list until Gmail's version of these messages is stored, so losing the connection now can't leave one hidden.
    func refuse(_ p: PendingChange, _ ids: [String]) throws { var c = p.change; c.ids = ids; try w.transaction { try w.run("UPDATE pending SET sending=3, change=? WHERE id=?", [json(c), p.id]) } }
    func finishPending(_ id: Int64) throws { try w.transaction { try w.run("DELETE FROM pending WHERE id=?", [id]) } }
    public func pendingCount(_ a: String? = nil) -> Int { Int((try? read { try $0.rows("SELECT count(*) FROM pending WHERE ?1 IS NULL OR account=?1", [a]) { $0.int(0) } })?.first ?? 0) }

    // MARK: Full comparison with Gmail
    func allIDs(_ a: String) throws -> Set<String> { Set(try read { try $0.rows("SELECT id FROM messages WHERE account=?", [a]) { $0.text(0) } }) }
    func ids(_ a: String, label: String) throws -> Set<String> {
        Set(try read { try $0.rows("SELECT m.id FROM messages m JOIN message_labels l ON l.message=m.pk WHERE m.account=? AND l.label=?", [a, label]) { $0.text(0) } }) }
    func missing(_ ids: [String], account a: String) throws -> [String] { let have = try allIDs(a); return ids.filter { !have.contains($0) } }

    // MARK: Reading
    public func threads(_ view: MailView, account: String? = nil, limit: Int = 400) throws -> [MailThread] {
        if case .search(let q) = view { return try search(q, account: account, limit: limit) }
        if view == .drafts {
            return try load(keys: try read { try $0.rows("SELECT d.account,m.thread,d.id FROM drafts d JOIN messages m ON m.account=d.account AND m.id=d.message WHERE (?1 IS NULL OR d.account=?1) AND NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM')) AND NOT \(Self.isLater) ORDER BY m.date DESC, m.pk DESC LIMIT ?2", [account, limit]) { ThreadKey(account: $0.text(0), id: $0.text(1), draft: $0.text(2)) } }, trash: false)
        }
        if view == .scheduled {
            return try load(keys: try read { try $0.rows("SELECT d.account,m.thread,d.id FROM later j JOIN drafts d ON d.account=j.account AND d.id=j.draft JOIN messages m ON m.account=d.account AND m.id=d.message WHERE j.state!='sent' AND (?1 IS NULL OR d.account=?1) AND NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM')) GROUP BY d.account,m.thread,d.id ORDER BY min(j.state NOT IN ('held','unknown','lost')), min(j.due), m.pk LIMIT ?2", [account, limit]) { ThreadKey(account: $0.text(0), id: $0.text(1), draft: $0.text(2)) } }, trash: false)
        }
        let need: String, trash = view == .trash
        switch view {
        case .inbox: need = Label.inbox; case .drafts: need = Label.draft; case .pinned: need = Label.starred
        case .sent: need = Label.sent; case .trash: need = Label.trash
        default: need = "" }
        var sql = "SELECT m.account, m.thread, max(m.date) d FROM messages m", args: [Any?] = []
        if !need.isEmpty { sql += " JOIN message_labels l ON l.message=m.pk AND l.label=?"; args.append(need) }
        else if view != .all {
            let name: String; if case .label(let n) = view { name = n } else { name = view == .setAside ? Label.aside : Status.needsUser.label }
            sql += " JOIN message_labels l ON l.message=m.pk JOIN labels n ON n.account=m.account AND n.id=l.label AND n.name=? COLLATE NOCASE"; args.append(name)
        }
        sql += " WHERE (? IS NULL OR m.account=?)"; args += [account, account]
        if !trash { sql += " AND NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM'))" }
        sql += " GROUP BY m.account, m.thread ORDER BY d DESC LIMIT ?"; args.append(limit)
        return try load(keys: try read { try $0.rows(sql, args) { ThreadKey(account: $0.text(0), id: $0.text(1)) } }, trash: trash)
    }
    public func thread(_ k: ThreadKey, trash: Bool = false) throws -> MailThread? { try load(keys: [k], trash: trash).first }
    public func threads(withMessages ids: [String], account a: String, trash: Bool = false) throws -> [MailThread] {
        guard !ids.isEmpty else { return [] }
        let keys = try read { try $0.rows("SELECT DISTINCT thread FROM messages WHERE account=? AND id IN (\(marks(ids.count)))", [a] + ids.map { $0 as Any? }) { ThreadKey(account: a, id: $0.text(0)) } }
        return try load(keys: keys, trash: trash)
    }

    private func load(keys: [ThreadKey], trash: Bool) throws -> [MailThread] {
        guard !keys.isEmpty else { return [] }
        let names = Dictionary(labels().compactMap { l in Status.allCases.first { $0.label.lowercased() == l.name.lowercased() }.map { (l.account + "|" + l.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let aside = Dictionary(Set(keys.map(\.account)).compactMap { a in labelID(a, Label.aside).map { (a, $0) } }, uniquingKeysWith: { a, _ in a })
        var found: [ThreadKey: [MailMessage]] = [:], jobs: [String: LaterJob] = [:]
        try read { db in
            jobs = try laterVersions(db)
            for (acct, group) in Dictionary(grouping: keys, by: \.account) {
                for start in stride(from: 0, to: group.count, by: 400) {
                    let part = Array(group[start..<min(start + 400, group.count)])
                    let rows = try db.rows("SELECT m.bcc,m.id,m.thread,m.date,m.sender,m.rcpt,m.cc,m.subject,m.snippet,m.files,(SELECT group_concat(label,char(10)) FROM message_labels WHERE message=m.pk),m.verified FROM messages m WHERE m.account=? AND m.thread IN (\(marks(part.count))) ORDER BY m.date, m.pk", [acct] + part.map { $0.id as Any? }) {
                        MailMessage(account: acct, id: $0.text(1), threadId: $0.text(2), date: Date(timeIntervalSince1970: Double($0.int(3)) / 1000),
                                    from: Self.un($0.text(4), Address(name: "", email: "")), to: Self.un($0.text(5), []), cc: Self.un($0.text(6), []), bcc: Self.un($0.text(0), []), subject: $0.text(7), snippet: $0.text(8),
                                    labels: Set($0.text(10).split(separator: "\n").map(String.init)), hasAttachments: $0.bool(9), verified: $0.bool(11))
                    }
                    for m in rows where trash || (!m.labels.contains(Label.trash) && !m.labels.contains(Label.spam)) { found[ThreadKey(account: acct, id: m.threadId), default: []].append(m) }
                }
            }
        }
        let versions = Dictionary(uniqueKeysWithValues: try Set(keys.filter { $0.draft != nil }.map(\.account)).map { ($0, try draftVersions($0)) })
        return keys.compactMap { k in
            guard var ms = found[ThreadKey(account: k.account, id: k.id)], !ms.isEmpty else { return nil }
            if let d = k.draft { guard let v = versions[k.account]?[d], ms.contains(where: { $0.id == v }) else { return nil }; ms.removeAll { $0.isDraft && $0.id != v } }
            let have = Set(ms.flatMap { m in m.labels.compactMap { names[k.account + "|" + $0] } })
            // Only the newest labelled message counts, unless an older one still needs Alex.
            let newest = ms.last { m in m.labels.contains { names[k.account + "|" + $0] != nil } }
            let latest = Status.allCases.first { s in newest?.labels.contains { names[k.account + "|" + $0] == s } ?? false }
            return MailThread(key: k, messages: ms, status: have.contains(.needsUser) ? .needsUser : have.contains(.working) ? .working : latest, aside: aside[k.account].map { a in ms.contains { $0.labels.contains(a) } } ?? false,
                              jobs: Dictionary(ms.filter(\.isDraft).compactMap { m in jobs[m.account + "|" + m.id].map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a }))
        }
    }
    /// Looked up by Gmail's own ID, which is never reused. A row number can be, and would put one message's words under another's name.
    public func body(_ account: String, _ id: String) throws -> MessageBody? {
        try read { db in
            try db.rows("SELECT html,text,(SELECT json_group_array(json(info)) FROM (SELECT info FROM attachments WHERE message=m.pk ORDER BY part)),extra,sender FROM messages m WHERE account=? AND id=?", [account, id]) {
                var b = MessageBody(html: $0.optText(0), text: $0.optText(1), attachments: Self.un($0.text(2), []))
                b.exit = ListExit(Self.un($0.text(3), [String: String]()), from: Self.un($0.text(4), Address(name: "", email: "")).email); return b }.first
        }
    }

    // MARK: Search of cached mail
    public func search(_ q: String, account: String?, limit: Int = 400) throws -> [MailThread] {
        let s = SearchQuery(q)
        guard !s.isEmpty else { return [] }
        var sql = "SELECT m.account, m.thread, max(m.date) d FROM messages m", w = ["(? IS NULL OR m.account=?)"], args: [Any?] = [account, account]
        if !s.match.isEmpty { w.append("m.pk IN (SELECT rowid FROM search WHERE search MATCH ?)"); args.append(s.match) }
        for l in s.has { w.append("EXISTS(SELECT 1 FROM message_labels x WHERE x.message=m.pk AND x.label=?)"); args.append(l) }
        for l in s.lacks { w.append("NOT EXISTS(SELECT 1 FROM message_labels x WHERE x.message=m.pk AND x.label=?)"); args.append(l) }
        for n in s.named { w.append("EXISTS(SELECT 1 FROM message_labels x JOIN labels n ON n.id=x.label AND n.account=m.account WHERE x.message=m.pk AND replace(replace(lower(n.name),' ','-'),'/','-')=?)"); args.append(n) }
        for f in s.from { w.append("m.sender LIKE ? ESCAPE '\\'"); args.append(like(f)) }
        for t in s.to { w.append("(m.rcpt LIKE ? ESCAPE '\\' OR m.cc LIKE ? ESCAPE '\\')"); args += [like(t), like(t)] }
        if s.files { w.append("m.files=1") }
        if let a = s.after { w.append("m.date>=?"); args.append(Int64(a.timeIntervalSince1970 * 1000)) }
        if let b = s.before { w.append("m.date<?"); args.append(Int64(b.timeIntervalSince1970 * 1000)) }
        let trash = s.trash
        if !trash { w.append("NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM'))") }
        sql += " WHERE " + w.joined(separator: " AND ") + " GROUP BY m.account, m.thread ORDER BY d DESC LIMIT ?"; args.append(limit)
        return try load(keys: try read { try $0.rows(sql, args) { ThreadKey(account: $0.text(0), id: $0.text(1)) } }, trash: trash)
    }
    private func like(_ s: String) -> String { "%" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%" }

    // MARK: Senders allowed to load pictures
    public func allowsImages(_ address: String) -> Bool { ((try? read { try $0.rows("SELECT 1 FROM image_senders WHERE address=?", [address.lowercased()]) { $0.int(0) } }) ?? []).isEmpty == false }
    public func allowImages(_ address: String) throws { try w.transaction { try w.run("INSERT OR IGNORE INTO image_senders VALUES(?)", [address.lowercased()]) } }
}

/// The parts of Gmail's search language that cached mail can answer. Gmail itself answers the rest.
public struct SearchQuery: Sendable {
    public var match = "", has: [String] = [], lacks: [String] = [], named: [String] = [], from: [String] = [], to: [String] = [], files = false, after: Date?, before: Date?
    /// False when the query uses something only Gmail understands, so local results would be wrong.
    public var local = true
    /// Trash is left out unless the query asks for it, as in Gmail.
    public var anywhere = false
    public var trash: Bool { anywhere || has.contains(Label.trash) }
    /// The app never stores Spam, so it has to say so instead of finding nothing.
    public var spam = false
    public var isEmpty: Bool { !anywhere && match.isEmpty && has.isEmpty && lacks.isEmpty && named.isEmpty && from.isEmpty && to.isEmpty && !files && after == nil && before == nil }

    public init(_ q: String, now: Date = Date()) {
        var words: [String] = [], cur = "", quoted = false
        for c in q { if c == "\"" { quoted.toggle(); cur.append(c) } else if c == " " && !quoted { if !cur.isEmpty { words.append(cur) }; cur = "" } else { cur.append(c) } }
        if !cur.isEmpty { words.append(cur) }
        var terms: [String] = []
        func fts(_ s: String, _ col: String = "") -> String? {
            let clean = s.replacingOccurrences(of: "\"", with: "")
            guard clean.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return (col.isEmpty ? "" : col + " : ") + "\"" + clean + "\"" + (s.hasSuffix("\"") ? "" : "*")
        }
        for w in words {
            let parts = w.split(separator: ":", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                let v = parts[1].replacingOccurrences(of: "\"", with: ""), k = parts[0].lowercased()
                var known = true
                switch k {
                case "from": from.append(v); case "to", "cc": to.append(v)
                case "subject": if let t = fts(parts[1], "subject") { terms.append(t) }
                case "has" where v == "attachment": files = true
                case "is" where v == "unread": has.append(Label.unread); case "is" where v == "read": lacks.append(Label.unread)
                case "is" where v == "starred" || v == "pinned": has.append(Label.starred)
                case "in" where v == "anywhere": anywhere = true; spam = true
                case "in": switch v { case "inbox": has.append(Label.inbox); case "sent": has.append(Label.sent); case "drafts", "draft": has.append(Label.draft); case "trash": has.append(Label.trash); case "spam": spam = true; known = false; default: known = false }
                case "label": named.append(v.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-"))
                case "newer_than": after = Self.ago(v, now); known = after != nil
                case "older_than": before = Self.ago(v, now); known = before != nil
                default: known = false }
                if known { continue }
                if ["in", "is", "has", "after", "before", "larger", "smaller", "filename", "category", "newer_than", "older_than", "deliveredto", "list", "rfc822msgid"].contains(where: { k == $0 || k == "-" + $0 }) { local = false; continue }
            }
            if w == "OR" || w == "AROUND" || w.hasPrefix("-") || w.hasPrefix("{") || w.hasPrefix("(") { local = false; continue }
            if let t = fts(w) { terms.append(t) }
        }
        match = terms.joined(separator: " AND ")
    }
    private static func ago(_ s: String, _ now: Date) -> Date? {
        guard let unit = s.last, let n = Int(s.dropLast()) else { return nil }
        let c: Calendar.Component
        switch unit { case "d": c = .day; case "m": c = .month; case "y": c = .year; default: return nil }
        return Calendar.current.date(byAdding: c, value: -n, to: now)
    }
}

extension Store {
    /// Full names Alex has written to, with the addresses he used.
    public func contacts() -> [String: Set<String>] {
        let lists = (try? read { try $0.rows("SELECT m.rcpt, m.cc FROM messages m JOIN message_labels l ON l.message=m.pk AND l.label='SENT'") { ($0.text(0), $0.text(1)) } }) ?? []
        var out: [String: Set<String>] = [:]
        for (a, b) in lists { for x in Self.un(a, [Address]()) + Self.un(b, [Address]()) where x.name.contains(" ") { out[x.name.lowercased(), default: []].insert(x.email.lowercased()) } }
        return out
    }
}
