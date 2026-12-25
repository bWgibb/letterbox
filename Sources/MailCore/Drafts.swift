import Foundation

public struct StoredDraft: Sendable, Equatable { public var account: String, id: String, message: String, thread: String, raw: Data }
public struct SendAs: Codable, Sendable, Equatable {
    public var email: String, name: String, main: Bool
    /// As set in Gmail, in HTML.
    public var signature: String?
}
public enum SendState: String, Sendable { case sending, unknown, sent, failed, dropped }
public struct OutboxItem: Sendable, Identifiable, Equatable { public var id: String, account: String, draft: String, message: String, subject: String, to: String, state: SendState, date: Date, note: String }
/// The files stored with a message can't be read back.
public struct LostFiles: Error {}
public enum SendError: Error, Equatable, Sendable {
    /// Someone replaced the draft after Alex read it.
    case changed
    /// A send of this version is already under way, or its result isn't known.
    case already
    /// This version has gone, from here, from Alex's other Mac or from the server.
    case went
    /// Another version of this message has gone. Alex has to say that he wants this one to go too.
    case earlier
    /// Alex changed it here since, and his change hasn't reached Gmail.
    case newer
    case blocked([String])
    /// Gmail didn't take it, so nothing went.
    case refused(String)
    /// No answer. It may have gone.
    case unknown
}

extension Store {
    // The build of 2026-12-18 could mark words as saved that Gmail had refused. What it left is compared with Gmail first.
    // A deleted message that was on its way to Gmail stays for a day, because a slow save can still turn up there.
    static let draftTables = """
    CREATE TABLE IF NOT EXISTS drafts(account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, id TEXT NOT NULL, message TEXT NOT NULL, thread TEXT NOT NULL, raw BLOB NOT NULL, PRIMARY KEY(account,id));
    CREATE TABLE IF NOT EXISTS send_as(account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, email TEXT NOT NULL, info TEXT NOT NULL, PRIMARY KEY(account,email));
    CREATE TABLE IF NOT EXISTS outbox(id TEXT PRIMARY KEY, account TEXT NOT NULL, draft TEXT NOT NULL, message TEXT NOT NULL, thread TEXT NOT NULL, raw BLOB NOT NULL, subject TEXT NOT NULL, rcpt TEXT NOT NULL, after TEXT NOT NULL, state TEXT NOT NULL, created INTEGER NOT NULL, note TEXT NOT NULL DEFAULT '');
    CREATE UNIQUE INDEX IF NOT EXISTS one_send ON outbox(account,message) WHERE state IN ('sending','unknown','sent');
    CREATE TABLE IF NOT EXISTS letters(id TEXT PRIMARY KEY, account TEXT NOT NULL, body TEXT NOT NULL, files TEXT NOT NULL, saved INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS letter_files(letter TEXT PRIMARY KEY, files BLOB NOT NULL);
    UPDATE outbox SET state='unknown' WHERE state='sending';
    UPDATE letters SET saved=0, body=json_set(body,'$.doubt',json('true')) WHERE saved=1 AND json_extract(body,'$.line') IS NULL AND json_extract(body,'$.version') IS NOT NULL;
    DELETE FROM letters WHERE saved=1 OR (coalesce(json_extract(body,'$.binned'),0) AND NOT coalesce(json_extract(body,'$.unsure'),0) AND coalesce(json_extract(body,'$.triedAt'),0) < strftime('%s','now') - 86400);
    DELETE FROM letter_files WHERE letter NOT IN (SELECT id FROM letters);
    """

    // MARK: Drafts as Gmail holds them
    func draftVersions(_ a: String) throws -> [String: String] { Dictionary(try read { try $0.rows("SELECT id,message FROM drafts WHERE account=?", [a]) { ($0.text(0), $0.text(1)) } }, uniquingKeysWith: { x, _ in x }) }
    /// `old` is the version this one replaced. Gmail has destroyed it, so it goes in the same step and the draft is never missing from a list, or there twice.
    func saveDraft(_ d: StoredDraft, instead old: String? = nil) throws { try w.transaction { if let old, old != d.message { try drop([old], d.account) }; try w.run("INSERT OR REPLACE INTO drafts VALUES(?,?,?,?,?)", [d.account, d.id, d.message, d.thread, d.raw]) } }
    func forgetDrafts(_ a: String, _ ids: [String]) throws { if !ids.isEmpty { try w.transaction { for i in ids { try w.run("DELETE FROM drafts WHERE account=? AND id=?", [a, i]) } } } }
    private func one(_ a: String, _ col: String, _ v: String) throws -> StoredDraft? { try read { try $0.rows("SELECT id,message,thread,raw FROM drafts WHERE account=? AND \(col)=?", [a, v]) { StoredDraft(account: a, id: $0.text(0), message: $0.text(1), thread: $0.text(2), raw: $0.data(3)) } }.first }
    public func draft(_ a: String, id: String) throws -> StoredDraft? { try one(a, "id", id) }
    public func draft(_ a: String, message: String) throws -> StoredDraft? { try one(a, "message", message) }

    /// Whether this is still the version of its draft that counts, and not in Trash, as far as this Mac knows.
    public func live(_ a: String, message: String) -> Bool {
        (try? read { try $0.rows("SELECT 1 FROM drafts d WHERE d.account=?1 AND d.message=?2 AND NOT EXISTS(SELECT 1 FROM messages m JOIN message_labels t ON t.message=m.pk AND t.label='TRASH' WHERE m.account=d.account AND m.id=d.message)", [a, message]) { $0.int(0) } })?.isEmpty == false }

    /// As many as the Drafts list shows.
    public func draftCount(_ a: String?) -> Int { Int((try? read { try $0.rows("SELECT count(*) FROM drafts d JOIN messages m ON m.account=d.account AND m.id=d.message WHERE (?1 IS NULL OR d.account=?1) AND NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM')) AND NOT \(Self.isLater)", [a]) { $0.int(0) } })?.first ?? 0) }
    func setSendAs(_ a: String, _ l: [SendAs]) throws { try w.transaction { try w.run("DELETE FROM send_as WHERE account=?", [a]); for x in l { try w.run("INSERT OR REPLACE INTO send_as VALUES(?,?,?)", [a, x.email.lowercased(), text(x)]) } } }
    public func sendAs(_ a: String) -> [SendAs] { ((try? read { try $0.rows("SELECT info FROM send_as WHERE account=?", [a]) { Self.un($0.text(0), SendAs?.none) } }) ?? []).compactMap { $0 }.sorted { $0.main && !$1.main } }
    /// Addresses this account may send from.
    public func allowed(_ a: String) -> Set<String> { Set([a.lowercased()] + sendAs(a).map { $0.email.lowercased() }) }
    /// The name Alex last sent under, for an address that has none in Gmail's settings.
    public func sentName(_ a: String, _ email: String) -> String { ((try? read { try $0.rows("SELECT m.sender FROM messages m JOIN message_labels l ON l.message=m.pk AND l.label='SENT' WHERE m.account=? ORDER BY m.date DESC LIMIT 200", [a]) { Self.un($0.text(0), Address(name: "", email: "")) } }) ?? []).first { $0.email.lowercased() == email.lowercased() && !$0.name.isEmpty }?.name ?? "" }
    private func text<T: Encodable>(_ v: T) -> String { String(decoding: (try? JSONEncoder().encode(v)) ?? Data(), as: UTF8.self) }

    // MARK: Outbox
    /// Written to the disk for good before anything is sent. Fails if this version already has an open send.
    func beginSend(once: String, _ d: StoredDraft, raw: Data, _ o: Outgoing, after: [Change]) throws {
        try w.transaction(durable: true) {
            if try !w.rows("SELECT 1 FROM outbox WHERE account=?1 AND message=?2 AND state IN ('sending','unknown','sent') UNION ALL SELECT 1 FROM later WHERE account=?1 AND message=?2", [d.account, d.message], { $0.int(0) }).isEmpty { throw SendError.already }
            if try superseded(d.account, d.message) { throw SendError.newer }
            try w.run("INSERT INTO outbox(id,account,draft,message,thread,raw,subject,rcpt,after,state,created) VALUES(?,?,?,?,?,?,?,?,?,'sending',?)",
                      [once, d.account, d.id, d.message, d.thread, raw, o.subject, o.everyone.map(\.email).joined(separator: ", "), text(after), Int64(Date().timeIntervalSince1970)])
        }
    }
    /// It went. Removing the draft and archiving join the ordinary queue in the same step, so only they are ever repeated.
    func confirmSend(_ once: String) throws {
        try w.transaction(durable: true) {
            guard let (a, m, after) = try w.rows("SELECT account,message,after FROM outbox WHERE id=? AND state!='sent'", [once], { ($0.text(0), $0.text(1), $0.text(2)) }).first else { return }
            try w.run("UPDATE outbox SET state='sent', note='' WHERE id=?", [once])
            for c in [Change(account: a, ids: [m], add: [Label.trash], remove: [], draft: true)] + Self.un(after, [Change]()) { try queue(c) }
            // The message itself is in Sent by now. Keep the record that it went, not a second copy.
            try w.run("UPDATE outbox SET raw=x'' WHERE id=?", [once]); try w.run("DELETE FROM outbox WHERE state NOT IN ('sending','unknown') AND created<?", [Int64(Date().timeIntervalSince1970) - 30 * 86400])
        }
    }
    func endSend(_ once: String, _ s: SendState, _ note: String = "") throws { try w.transaction(durable: true) { try w.run("UPDATE outbox SET state=?, note=? WHERE id=? AND state!='sent'", [s.rawValue, note, once]) } }
    /// One that has been "sending" for minutes isn't. The Mac couldn't write down how it ended, so it shows here too.
    public func outbox(now: Date = Date()) -> [OutboxItem] {
        (try? read { try $0.rows("SELECT id,account,draft,message,subject,rcpt,state,created,note FROM outbox WHERE state='unknown' OR (state='sending' AND created<?) ORDER BY created", [Int64(now.timeIntervalSince1970) - 300]) {
            OutboxItem(id: $0.text(0), account: $0.text(1), draft: $0.text(2), message: $0.text(3), subject: $0.text(4), to: $0.text(5), state: SendState(rawValue: $0.text(6)) ?? .unknown, date: Date(timeIntervalSince1970: Double($0.int(7))), note: $0.text(8)) } }) ?? []
    }
    public func sendState(_ a: String, message: String) -> SendState? { (try? read { try $0.rows("SELECT state FROM outbox WHERE account=? AND message=? AND state IN ('sending','unknown','sent')", [a, message]) { SendState(rawValue: $0.text(0)) } })?.first ?? nil }
    /// Whether this Mac knows that this version has gone.
    func went(_ a: String, _ m: String) -> Bool { (try? read { try $0.rows("SELECT 1 FROM outbox WHERE account=?1 AND message=?2 AND state='sent' UNION ALL SELECT 1 FROM later WHERE account=?1 AND message=?2 AND state='sent'", [a, m]) { $0.int(0) } })?.isEmpty == false }
    /// It went from somewhere else. What Alex wanted done afterwards still has to happen.
    func queueAll(_ c: [Change]) throws { try w.transaction { for x in c { try queue(x) } } }
    /// Alex looked and decided. Dropping the record is what allows another try.
    public func settle(_ once: String, went: Bool) throws { if went { try confirmSend(once) } else { try endSend(once, .dropped) } }
    /// Marked as sending while nothing is, because what Gmail said couldn't be written down.
    func left(_ a: String, except now: Set<String>) throws {
        for id in try read({ try $0.rows("SELECT id FROM outbox WHERE account=? AND state='sending'", [a]) { $0.text(0) } }) where !now.contains(id) { try endSend(id, .unknown) }
    }
    /// Sends with no answer whose one-time ID has since turned up in Sent.
    func found(_ a: String) throws -> [String] {
        let open = try read { try $0.rows("SELECT id FROM outbox WHERE account=? AND state='unknown'", [a]) { $0.text(0) } }
        return try open.filter { id in try !read { try $0.rows("SELECT 1 FROM messages m JOIN message_labels l ON l.message=m.pk AND l.label='SENT' WHERE m.account=? AND json_extract(m.extra,'$.\"X-Letterbox-Send\"')=? LIMIT 1", [a, id]) { $0.int(0) } }.isEmpty }
    }

    // MARK: Letters being written
    public func keep(_ l: Letter, _ c: Carried? = nil, saved: Bool) throws { try w.transaction { try put(l, c, saved) } }
    func put(_ l: Letter, _ c: Carried?, _ saved: Bool) throws {
        try w.run("INSERT INTO letters(id,account,body,files,saved,created) VALUES(?,?,?,'',?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body, saved=excluded.saved", [l.id, l.account, text(l), saved, Int64(Date().timeIntervalSince1970)])
        // Files are kept apart from the words, so a keystroke never writes them again.
        if let c { let e = PropertyListEncoder(); e.outputFormat = .binary; try w.run("INSERT OR REPLACE INTO letter_files VALUES(?,?)", [l.id, try e.encode(c)]) }
    }
    private func current(_ id: String) throws -> Letter? { try w.rows("SELECT body FROM letters WHERE id=?", [id]) { Self.un($0.text(0), Letter?.none) }.first ?? nil }
    /// Saves what Alex typed, and his files if they changed. Where the draft lives at Gmail is the sync engine's business and is left as it is.
    /// The reading and the writing are one step, because the sync engine may be recording a save at the same moment.
    public func typed(_ l: Letter, _ c: Carried? = nil) throws {
        try w.transaction {
            guard let old = try current(l.id) else {
                // It was never stored, so this has to be all of it.
                guard let c else { throw SQLError(description: "this message isn't stored yet") }
                try put(l, c, false); return
            }
            var n = l; n.draft = old.draft; n.version = old.version; n.unsure = old.unsure; n.tried = old.tried; n.triedAt = old.triedAt; n.replaces = old.replaces; n.thread = old.thread; n.went = old.went; n.parted = old.parted; n.line = old.line; n.binned = old.binned; n.binnedAs = old.binnedAs; n.doubt = nil; n.refused = old.refused
            if n != old || c != nil { try put(n, c, false) }
        }
    }
    /// Records where the draft is, without touching words typed since. It only counts as saved if Gmail said it has it (`arrived`) and nothing was typed since.
    /// The version it took the place of goes to Trash through the ordinary queue, so that is repeated until it has worked.
    func wrote(_ l: Letter, instead old: String? = nil, arrived: Bool) throws {
        try w.transaction {
            guard var now = try current(l.id) else { return }
            if let old { try queue(Change(account: l.account, ids: [old], add: [Label.trash], remove: [], draft: true)) }
            let known = now.version; now.doubt = l.doubt
            now.draft = l.draft; now.version = l.version; now.unsure = l.unsure; now.tried = l.tried; now.triedAt = l.triedAt; now.replaces = l.replaces; now.thread = l.thread; now.went = l.went; now.parted = l.parted; now.line = l.line; now.refused = l.refused
            // Deleted while it was on its way to Gmail.
            if now.binned == true, let v = l.version, arrived || v != known { try queue(Change(account: l.account, ids: [v], add: [Label.trash], remove: [], draft: true)) }
            try put(now, nil, arrived && now == l && l.draft != nil && !l.unsure)
        }
    }
    /// Words that are only on this Mac go with their draft when Alex deletes it. Part of `perform`.
    func bin(_ a: String, _ ids: [String]) throws {
        for m in ids { try w.run("UPDATE letters SET body=json_set(body,'$.binned',json('true'),'$.binnedAs',?2) WHERE account=?1 AND saved=0 AND NOT coalesce(json_extract(body,'$.binned'),0) AND (json_extract(body,'$.version')=?2 OR json_extract(body,'$.replaces')=?2)", [a, m]) }
    }
    /// And come back if he undoes that. Returns the version each is in at Gmail now.
    func unbin(_ a: String, _ m: String) throws -> [String] {
        try w.rows("SELECT body FROM letters WHERE account=?1 AND json_extract(body,'$.binned') AND json_extract(body,'$.binnedAs')=?2", [a, m]) { Self.un($0.text(0), Letter?.none) }.compactMap { $0 }.compactMap { l in var l = l; l.binned = nil; l.binnedAs = nil; try put(l, nil, false); return l.version }
    }
    /// Deletes a message whose words are only here, and the version of it that Gmail has, also if that's in Trash already. The record stays, or a save that's still under way would bring it back.
    /// Returns what Undo has to take back.
    @discardableResult public func bin(letter id: String) throws -> [Change] {
        try w.transaction {
            guard var l = try current(id), l.binned != true else { return [] }
            l.binned = true; l.binnedAs = l.version ?? l.replaces; try put(l, nil, false)
            let c = Change(account: l.account, ids: [l.binnedAs].compactMap { $0 }, add: [Label.trash], remove: [], draft: true); try queue(c); return c.ids.isEmpty ? [] : [c]
        }
    }
    public func binned(_ id: String) -> Bool { ((try? words(id)) ?? nil)?.0.binned == true }
    /// Whether Alex deleted this version while a newer one of his own was on its way. That one goes too, so it's no news.
    func binnedHere(_ a: String, _ m: String) -> Bool { (try? read { try $0.rows("SELECT 1 FROM letters WHERE account=? AND json_extract(body,'$.binnedAs')=?", [a, m]) { $0.int(0) } })?.isEmpty == false }
    /// Deleted, but Gmail may have a version that nobody here has seen.
    func openBins(_ a: String) -> [String] { (try? read { try $0.rows("SELECT id FROM letters WHERE account=? AND json_extract(body,'$.binned') AND json_extract(body,'$.unsure')", [a]) { $0.text(0) } }) ?? [] }
    /// What Gmail won't take. It exists only on this Mac, so it has to show somewhere.
    public func refusedLetters() -> [Letter] { unsavedLetters().compactMap { ((try? words($0)) ?? nil)?.0 }.filter { $0.refused != nil && $0.leaving != true } }
    /// Goes on with a message as a new letter in another account. In one step, so a crash can't leave both or neither.
    public func move(_ id: String, to l: Letter, _ c: Carried) throws {
        try w.transaction {
            try put(l, c, false)
            if var old = try current(id) { old.leaving = true; try put(old, nil, false); try w.run("DELETE FROM letter_files WHERE letter=?", [id]) }
        }
    }
    /// What Alex made of this version of a draft, if that is only on this Mac so far.
    public func newer(_ a: String, message m: String) -> String? { (try? read { try Self.newer($0, a, m) }) ?? nil }
    private static func newer(_ db: SQLite, _ a: String, _ m: String) throws -> String? {
        try db.rows("SELECT id FROM letters WHERE account=?1 AND saved=0 AND NOT coalesce(json_extract(body,'$.leaving'),0) AND NOT coalesce(json_extract(body,'$.binned'),0) AND (json_extract(body,'$.version')=?2 OR json_extract(body,'$.replaces')=?2) ORDER BY created DESC LIMIT 1", [a, m]) { $0.text(0) }.first }
    func superseded(_ a: String, _ m: String) throws -> Bool { try Self.newer(w, a, m) != nil }
    /// Messages that went on in another account, whose draft here still has to go.
    func leavingLetters(_ a: String) -> [String] { unsavedLetters(a).filter { ((try? words($0)) ?? nil)?.0.leaving == true } }
    /// A letter without its files, which can be large.
    public func words(_ id: String) throws -> (Letter, Bool)? { try read { try $0.rows("SELECT body,saved FROM letters WHERE id=?", [id]) { (Self.un($0.text(0), Letter?.none), $0.bool(1)) } }.first.flatMap { x in x.0.map { ($0, x.1) } } }
    public func letter(_ id: String) throws -> (Letter, Carried, Bool)? {
        guard let x = try read({ try $0.rows("SELECT l.body,l.files,l.saved,f.files,f.letter IS NOT NULL FROM letters l LEFT JOIN letter_files f ON f.letter=l.id WHERE l.id=?", [id]) { (Self.un($0.text(0), Letter?.none), $0.text(1), $0.bool(2), $0.data(3), $0.bool(4)) } }).first, let l = x.0 else { return nil }
        // Files that can't be read are never taken for no files, or the message would go without them.
        if x.4 { guard let c = try? PropertyListDecoder().decode(Carried.self, from: x.3) else { throw LostFiles() }; return (l, c, x.2) }
        // Builds before milestone 3 kept the files beside the words.
        if x.1.isEmpty { return (l, Carried(), x.2) }
        guard let c = try? JSONDecoder().decode(Carried.self, from: Data(x.1.utf8)) else { throw LostFiles() }; return (l, c, x.2)
    }
    public func unsavedLetters(_ a: String? = nil) -> [String] { (try? read { try $0.rows("SELECT id FROM letters WHERE saved=0 AND NOT coalesce(json_extract(body,'$.binned'),0) AND (?1 IS NULL OR account=?1) ORDER BY created", [a]) { $0.text(0) } }) ?? [] }
    public func forget(letter id: String) throws { try w.transaction { try w.run("DELETE FROM letters WHERE id=?", [id]); try w.run("DELETE FROM letter_files WHERE letter=?", [id]) } }
    /// Anything that exists only on this Mac. Signing out waits for it.
    public func unfinished(_ a: String) -> Int { pendingCount(a) + unsavedLetters(a).count + outbox().filter { $0.account == a }.count + laterJobs(a).filter { $0.state == .asking }.count + moves(a).count }

    /// What a reply needs to know about the message it answers.
    public func replyInfo(_ a: String, _ id: String) throws -> (replyTo: [Address], messageID: String, references: String)? {
        try read { try $0.rows("SELECT reply_to,message_id,refs FROM messages WHERE account=? AND id=?", [a, id]) { (Self.un($0.text(0), []), $0.text(1), $0.text(2)) } }.first }
}

extension GmailClient {
    struct DraftList: Decodable { struct D: Decodable { var id: String; var message: GMessageRef }; var drafts: [D]?; var nextPageToken: String? }
    struct RawMessage: Codable { var id: String?; var threadId: String?; var raw: String?; var labelIds: [String]? }
    struct DraftBody: Codable { var id: String?; var message: RawMessage }
    struct SendAsList: Decodable { struct S: Decodable { var sendAsEmail: String; var displayName: String?; var isPrimary: Bool?; var verificationStatus: String?; var signature: String? }; var sendAs: [S]? }

    func drafts() async throws -> [(id: String, message: String)] {
        var out: [(String, String)] = [], page: String?
        repeat { let l: DraftList = try await get("drafts", [.init(name: "maxResults", value: "500")] + (page.map { [.init(name: "pageToken", value: $0)] } ?? []), units: 5, urgent: true); out += (l.drafts ?? []).map { ($0.id, $0.message.id) }; page = l.nextPageToken } while page != nil
        return out
    }
    func draft(_ id: String, raw: Bool, again: Bool = true) async throws -> DraftBody { try await get("drafts/\(id)", [.init(name: "format", value: raw ? "raw" : "minimal")], units: raw ? 60 : 20, urgent: true, again: again) }
    public func raw(_ id: String) async throws -> Data {
        let m: RawMessage = try await get("messages/\(id)", [.init(name: "format", value: "raw")], units: 60, urgent: true)
        guard let d = m.raw.flatMap({ Data(base64URL: $0) }) else { throw GmailError.notFound }; return d
    }
    enum Went: Sendable { case no, this, another }
    private struct Heads: Decodable { struct M: Decodable { var labelIds: [String]?; var threadId: String?; var payload: GPart? }; var messages: [M]? }
    /// Whether this very version was already sent, perhaps from Alex's other Mac, with an answer that never came, or another version of the same message. What the app sends joins the draft's own thread.
    func sent(_ d: StoredDraft, line: String? = nil, again: Bool = true) async throws -> Went {
        if d.thread.isEmpty { return .no }; let this = MessageBuilder.mark(d.message), own = line ?? Mime.head(d.raw).header(MessageBuilder.family) ?? this
        do {
            let t: Heads = try await get("threads/\(d.thread)", [.init(name: "format", value: "metadata"), .init(name: "metadataHeaders", value: MessageBuilder.from), .init(name: "metadataHeaders", value: MessageBuilder.family)], units: 40, urgent: true, again: again)
            let went = (t.messages ?? []).filter { $0.labelIds?.contains(Label.sent) == true }.map { ($0.payload?.header(MessageBuilder.from), $0.payload?.header(MessageBuilder.family)) }
            return went.contains { $0.0 == this } ? .this : went.contains { $0.0 == own || $0.1 == own } ? .another : .no
        } catch GmailError.notFound { return .no }
    }
    /// The same, for a message whose thread isn't known because the answer to its first save was lost. Gmail can't search for the mark, so each message sent since is read.
    func sent(line: String, since t: Double) async throws -> Bool {
        var page: String?
        repeat {
            let l = try await list(query: "after:\(Int(t) - 900)", label: Label.sent, pageToken: page, max: 100, urgent: true)
            for m in l.messages ?? [] {
                do { let x: Heads.M = try await get("messages/\(m.id)", [.init(name: "format", value: "metadata"), .init(name: "metadataHeaders", value: MessageBuilder.family)], units: 20, urgent: true); if x.payload?.header(MessageBuilder.family) == line { return true } } catch GmailError.notFound {}
            }
            page = l.nextPageToken
        } while page != nil
        return false
    }
    func holds(_ d: StoredDraft, again: Bool = true) async throws -> Bool {
        do { let now = try await draft(d.id, raw: false, again: again); return now.message.id == d.message && now.message.labelIds?.contains(Label.trash) != true } catch GmailError.notFound { return false }
    }
    /// Whether this version of some draft is still there.
    func present(_ message: String) async throws -> Bool {
        do { let m: RawMessage = try await get("messages/\(message)", [.init(name: "format", value: "minimal")], units: 20, urgent: true, again: false); return m.labelIds?.contains(Label.trash) != true } catch GmailError.notFound { return false }
    }
    func sendAs() async throws -> [SendAs] {
        let l: SendAsList = try await get("settings/sendAs", units: 5, urgent: true)
        return (l.sendAs ?? []).filter { $0.isPrimary == true || $0.verificationStatus == "accepted" }.map { SendAs(email: $0.sendAsEmail, name: $0.displayName ?? "", main: $0.isPrimary ?? false, signature: $0.signature) }
    }
    private func call<B: Encodable, T: Decodable>(_ method: String, _ path: String, _ b: B?, units: Double, again: Bool, by: ContinuousClock.Instant? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request(method, path, [], body: try b.map { try JSONEncoder().encode($0) } ?? Data(), units: units, urgent: true, again: again, by: by)) }
    // These three have no cost of their own here: `ready` is called before the checks they depend on, and those count until `by`.
    func createDraft(_ raw: Data, thread: String?, by: ContinuousClock.Instant? = nil) async throws -> DraftBody { try await call("POST", "drafts", DraftBody(message: RawMessage(threadId: thread, raw: raw.base64URL)), units: 0, again: false, by: by) }
    func updateDraft(_ id: String, _ raw: Data, thread: String?, by: ContinuousClock.Instant? = nil) async throws -> DraftBody { try await call("PUT", "drafts/\(id)", DraftBody(message: RawMessage(threadId: thread, raw: raw.base64URL)), units: 0, again: false, by: by) }
    /// Named by message ID, so it can only ever touch that version.
    func trash(_ message: String, undo: Bool) async throws { let _: RawMessage = try await call("POST", "messages/\(message)/\(undo ? "untrash" : "trash")", String?.none, units: 10, again: true) }
    func send(_ raw: Data, thread: String?, by: ContinuousClock.Instant? = nil) async throws -> RawMessage { try await call("POST", "messages/send", RawMessage(threadId: thread, raw: raw.base64URL), units: 0, again: false, by: by) }
}

extension SyncEngine {
    /// Keeps the exact bytes of every draft, so what's reviewed is what can be sent.
    func refreshDrafts() async throws {
        let now = try await client.drafts(), have = try store.draftVersions(account)
        try store.forgetDrafts(account, have.keys.filter { id in !now.contains { $0.id == id } })
        for d in now where have[d.id] != d.message {
            do {
                let b = try await client.draft(d.id, raw: true)
                guard let m = b.message.id, let raw = b.message.raw.flatMap({ Data(base64URL: $0) }) else { continue }
                try await fetch(try store.missing([m], account: account), urgent: true)
                let x = StoredDraft(account: account, id: d.id, message: m, thread: b.message.threadId ?? "", raw: raw); try claim(x); try store.saveDraft(x, instead: have[d.id])
            } catch GmailError.notFound { try store.forgetDrafts(account, [d.id]) }
        }
        draftsStale = false
        changed()
    }
    /// A draft that turns out to be what this Mac saved without hearing back belongs to its letter. Then newer words here keep it from being sent, and if Alex deleted them it goes as well.
    private func claim(_ d: StoredDraft) throws {
        guard let id = Mime.head(d.raw).header(MessageBuilder.edit), let (l0, _) = try store.words(id), l0.account == account, l0.unsure || l0.binned == true, l0.version != d.message, wrote(d.raw, l0) else { return }
        var l = l0; l.draft = d.id; l.version = d.message; l.thread = l.thread ?? d.thread; l.unsure = false; try store.wrote(l, arrived: false)
    }
    func refreshSendAs() async throws { let l = try await client.sendAs(); if !l.isEmpty { try store.setSendAs(account, l) } }
    func settleUnknown() throws { try store.left(account, except: sending); for id in try store.found(account) { try store.confirmSend(id); notice("Gmail has the message after all, so it was sent") } }
    public func raw(_ message: String) async throws -> Data { try await client.raw(message) }

    /// Whether Gmail still holds this version of the draft.
    public func holds(_ d: StoredDraft) async throws -> Bool {
        try await client.holds(d)
    }
    /// For requests that depend on a look at Gmail just before them. If Gmail turns one away for now, it did nothing, and what was looked at may change before the next try.
    /// So the next try starts with the look again.
    private func afresh<T: Sendable>(_ f: () async throws -> T) async throws -> T {
        var busy = 0, renewed = false
        while true {
            do { return try await f() } catch GmailError.again(let limited) {
                if !limited { if renewed { throw GmailError.signInNeeded }; renewed = true; continue }
                busy += 1; if busy > 4 { throw GmailError.rateLimited }; try await client.pause(busy)
            }
        }
    }
    /// Whether this version has gone, or another one of the same message, as far as this Mac or Gmail knows.
    private func gone(_ d: StoredDraft, line: String? = nil) async throws -> GmailClient.Went { if store.went(account, d.message) { return .this }; return try await client.sent(d, line: line, again: false) }
    /// A look at Gmail that took long says little about now, so it starts over.
    /// Returns until when it counts.
    private func still(_ began: ContinuousClock.Instant) throws -> ContinuousClock.Instant { let by = began.advanced(by: .seconds(client.fresh)); if .now > by { throw GmailError.again(limited: true) }; return by }
    /// Sends exactly the version Alex reviewed. Throws `SendError` for anything else. `again` means he knows that another version went.
    /// `accepted` runs once Gmail has it and that's written down. Fetching the mail again comes after, and nobody has to wait for that.
    public func send(_ d: StoredDraft, after: [Change] = [], again: Bool = false, accepted: (@MainActor @Sendable () -> Void)? = nil) async throws {
        await hearLater()
        do { try await exclusively { try await afresh { try await sendOnce(d, after, again) } } }
        catch SendError.went { changed(); draftsStale = true; try? await push(); throw SendError.went }
        catch let e as GmailError { throw SendError.refused(Self.why(e)) }
        changed(); draftsStale = true; await accepted?(); try? await syncOnce()
    }
    private func sendOnce(_ d: StoredDraft, _ after: [Change], _ again: Bool) async throws {
        let once = UUID().uuidString.lowercased(), raw = MessageBuilder.outgoing(d.raw, once: once, version: d.message), o = Outgoing(raw, allowed: store.allowed(account))
        guard o.problems.isEmpty else { throw SendError.blocked(o.problems) }
        if store.newer(account, message: d.message) != nil { throw SendError.newer }
        let by: ContinuousClock.Instant
        do {
            try await client.ready(100)
            let began = ContinuousClock.now, c = client; async let now = c.holds(d, again: false); let went = try await gone(d), held = try await now; by = try still(began)
            // Sending puts the draft in Trash. So whether it went comes first, or a missing draft would look like someone's change.
            if went == .this { try store.queueAll((held ? [Change(account: account, ids: [d.message], add: [Label.trash], remove: [], draft: true)] : []) + after); throw SendError.went }
            if went == .another, !again { throw SendError.earlier }
            if !held { draftsStale = true; throw SendError.changed }
        } catch let e as GmailError where e != .again(limited: true) && e != .again(limited: false) { throw SendError.refused(Self.why(e)) } catch let e as URLError { throw SendError.refused(Self.why(e)) }
        sending.insert(once); defer { sending.remove(once) }
        try store.beginSend(once: once, d, raw: raw, o, after: after)
        do { _ = try await client.send(raw, thread: d.thread.isEmpty ? nil : d.thread, by: by) }
        catch let e as GmailError where e == .again(limited: true) || e == .again(limited: false) { try store.endSend(once, .failed, "Gmail was busy"); throw e }
        catch {
            // Only an answer from Gmail, or never having reached it, proves that nothing went.
            // If that can't be written down, the record still says a send was tried, so nothing goes twice.
            if let why = Self.refusal(error) { try? store.endSend(once, .failed, why); throw SendError.refused(why) }
            try? store.endSend(once, .unknown); throw SendError.unknown
        }
        // Gmail has it. If that can't be written down, it must not look as if nothing went.
        do { try store.confirmSend(once) } catch { try? store.endSend(once, .unknown); throw SendError.unknown }
    }
    public static func reason(_ e: Error) -> String { why(e) }
    static func refusal(_ e: Error) -> String? {
        switch e {
        case GmailError.server: return nil
        case let g as GmailError: return why(g)
        case let u as URLError: return [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed].contains(u.code) ? why(u) : nil
        default: return nil }
    }
    static func why(_ e: Error) -> String {
        switch e {
        case GmailError.signInNeeded: "Sign in again first"; case GmailError.rateLimited: "Gmail asked the app to slow down. Try again in a minute"
        case GmailError.rejected(let c, let w): "Gmail refused it (\(c) \(w))"; case GmailError.notFound: "Gmail couldn't find the conversation"; case GmailError.server(let c): "Gmail had a problem (\(c))"
        case is URLError: "There's no connection to Gmail"; case SendError.went: "It already went"; case SendError.earlier: "Another version of it already went"; case SendError.newer: "Your later changes to it haven't reached Gmail yet"; case is LostFiles: "Its files can't be read on this Mac any more"; case let s as SQLError: "This Mac couldn't store it (\(s.description))"; default: "\(e)" }
    }

    /// Saves a letter as a Gmail draft and returns the version that was stored. The letter is already safe on this Mac.
    public func save(letter id: String) async throws -> StoredDraft {
        try await exclusively { try await afresh { try await saveOnce(id) } }
    }
    private func saveOnce(_ id: String) async throws -> StoredDraft {
        guard let (l0, files, saved) = try store.letter(id) else { throw GmailError.notFound }
        var l = l0; if l.leaving == true || l.binned == true { throw GmailError.notFound }   // it goes on in another account, or Alex deleted it
        if saved, let d = l.draft, let v = l.version { return StoredDraft(account: account, id: d, message: v, thread: l.thread ?? "", raw: l.raw(files)) }
        if l.doubt == true, let v = l.version {
            // What Gmail has in this version settles whether it ever got the words.
            let has: Data?; do { has = try await client.raw(v) } catch GmailError.notFound { has = nil }
            if let has, Letter.same(has, l.raw(files)) { try store.forget(letter: id); throw GmailError.notFound }
            if has == nil { l.refused = "This may not have reached Gmail, and its draft has changed since"; try store.wrote(l, arrived: false); throw GmailError.rejected(404, "NOT_FOUND") }
            l.doubt = nil
        }
        // A draft without a mark of its own is known by its first version, so both Macs say the same.
        if l.line == nil { l.line = (l.version ?? l.replaces).map(MessageBuilder.mark) ?? l.family }
        if l.draft == nil, l.unsure {
            let (d, like) = try await mine(l)
            if let d { l.draft = d.id; l.version = d.message; l.thread = l.thread ?? d.thread }
            else if let like {
                // It's there, but changed by someone else, or saved by an older build that can't be compared. Both stay, and each is known as a version of the other.
                l.parted = true; l.thread = l.thread ?? like.thread; if Mime.head(like.raw).header(MessageBuilder.family) == nil { l.line = MessageBuilder.mark(like.message) }
            } else if l.went != true, l.thread == nil, try await client.sent(line: l.family, since: l.triedAt ?? Date().timeIntervalSince1970 - 30 * 86400) { l.went = true; notice("A version of this already went, so yours is now a separate draft") }
            try store.wrote(l, arrived: false)   // finding it can take a while, so once is enough
        }
        try await client.ready(50)
        let began = ContinuousClock.now
        /// What this one was made from may have been sent meanwhile, and then this is a second message.
        func sent(_ v: String) async throws -> Bool { try await gone(StoredDraft(account: account, id: "", message: v, thread: l.thread ?? "", raw: Data()), line: l.family) != .no }
        if let d = l.draft {
            // Still the version the app wrote last?
            var ours = false
            do {
                let now = try await client.draft(d, raw: l.unsure, again: false)
                let raw = now.message.raw.flatMap { Data(base64URL: $0) }, head = raw.map(Mime.head)
                ours = now.message.labelIds?.contains(Label.trash) != true && (now.message.id == l.version || (l.unsure && raw.map { wrote($0, l) } == true))
                if !ours, let m = now.message.id, head?.header(MessageBuilder.edit) == l.id, head?.header(MessageBuilder.family) == nil { l.line = MessageBuilder.mark(m) }
                if ours { l.version = now.message.id }   // or after another failure this one would look like someone else's
            } catch GmailError.notFound {}
            if !ours {
                if l.went != true { if let v = l.version, try await sent(v) { l.went = true } else { l.parted = true } }; l.draft = nil; l.version = nil
                notice(l.went == true ? "An earlier version of this already went, so yours is now a separate draft" : "Someone else changed or removed this draft, so yours is saved as a new one")
            }
        } else if l.went != true, let v = l.replaces {
            if try await sent(v) { l.went = true; notice("The draft you changed already went as it was, so yours is now a separate one") } else if try await !client.present(v) { l.parted = true }
        }
        let by = try still(began)
        // Written down first. After a crash, or an answer that never came, the next save looks for what this one left at Gmail.
        let raw = l.raw(files); if !l.unsure || l.triedAt == nil { l.triedAt = Date().timeIntervalSince1970 }
        l.unsure = true; l.tried = Letter.fingerprint(raw); try store.wrote(l, arrived: false)
        let b: GmailClient.DraftBody
        do {
            if let d = l.draft { b = try await client.updateDraft(d, raw, thread: l.thread, by: by) }
            else { do { b = try await client.createDraft(raw, thread: l.thread, by: by) } catch GmailError.notFound where l.thread != nil { l.thread = nil; try store.wrote(l, arrived: false); try await client.ready(50); b = try await client.createDraft(raw, thread: nil) } }   // its conversation is gone, so it goes on by itself
        } catch {
            let e = error as? GmailError == .notFound && l.draft == nil ? GmailError.rejected(404, "NOT_FOUND") : error
            // Gmail still has what it had before, so these words are still only here.
            if Self.refusal(e) != nil { l.unsure = false; if case GmailError.rejected = e { l.refused = Self.why(e) }; try? store.wrote(l, arrived: false) }
            throw e
        }
        guard let d = b.id, let m = b.message.id else { throw GmailError.server(200) }
        l.draft = d; l.version = m; l.unsure = false; l.refused = nil; if l.thread == nil { l.thread = b.message.threadId }
        let old = l.replaces; l.replaces = nil; try store.wrote(l, instead: old, arrived: true)
        if old != nil { try? await pushAll() }
        draftsStale = true
        return StoredDraft(account: account, id: d, message: m, thread: b.message.threadId ?? l.thread ?? "", raw: raw)
    }
    /// Deleted while its last save had no answer. If that save did reach Gmail, what it left goes to Trash too.
    func settleBins() async throws {
        for id in store.openBins(account) { try await exclusively {
            guard var (l, _) = try store.words(id), l.binned == true, l.unsure else { return }
            let d = try await mine(l).exact; if let d { l.draft = d.id; l.version = d.message; draftsStale = true }
            l.unsure = false; try store.wrote(l, arrived: d != nil)
        } }
    }
    /// Takes away a message that Alex is now writing from another account. Its words are already safe in the new letter.
    /// Until that has worked, the record stays, and each sync tries again.
    public func abandon(letter id: String, again: Bool = false) async {
        do {
            try await exclusively {
                guard let (l, _) = try store.words(id) else { return }
                // After a save with no answer, Gmail may hold a newer version than the last one the app knows.
                if let v = l.unsure ? try await mine(l).exact?.message : l.version {
                    do { try await client.trash(v, undo: false); try store.applyRemote(account, [(v, [Label.trash], [])]) } catch GmailError.notFound { notice("Someone else changed the copy in the other account, so it's still in Drafts there") }
                    draftsStale = true
                }
                try store.forget(letter: id)
            }
        } catch { if !again { notice("The copy in the other account is still in Drafts. The app keeps trying to remove it.") } }
        writing(id, false); changed()
    }
    /// Whether these bytes are what this letter's last save sent. An agent can change a draft and keep the app's header, so the header alone doesn't say.
    private func wrote(_ raw: Data, _ l: Letter) -> Bool { Mime.head(raw).header(MessageBuilder.edit) == l.id && Letter.fingerprint(raw) == l.tried }
    /// The draft this letter is in, after a save whose answer never came. `like` is one that came from this letter and says something else by now.
    private func mine(_ l: Letter) async throws -> (exact: StoredDraft?, like: StoredDraft?) {
        let all = try await client.drafts(); if let v = l.version, let d = all.first(where: { $0.message == v }) { return (StoredDraft(account: account, id: d.id, message: v, thread: l.thread ?? "", raw: Data()), nil) }
        var like: StoredDraft?
        for d in all {
            let b: GmailClient.DraftBody; do { b = try await client.draft(d.id, raw: true) } catch GmailError.notFound { continue }
            guard let raw = b.message.raw.flatMap({ Data(base64URL: $0) }), Mime.head(raw).header(MessageBuilder.edit) == l.id else { continue }
            let x = StoredDraft(account: account, id: d.id, message: b.message.id ?? d.message, thread: b.message.threadId ?? "", raw: raw); if wrote(raw, l) { return (x, nil) }; like = x
        }
        return (nil, like)
    }
}
