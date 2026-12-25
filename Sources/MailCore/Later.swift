import Foundation

/// A message the server sends at a set time. The server's word is final; this Mac keeps a copy to show.
public struct LaterJob: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        /// Only on this Mac: the request got no answer, so the server may or may not have it.
        case asking
        case scheduled, sending, unknown, sent, held, cancelled
        /// Only on this Mac: The server had it and no longer does.
        case lost
    }
    public var id: String, account = "", draft: String, message: String, thread: String, subject: String, to: String, due: Int64, state: State, why = "", detail = ""
    public var date: Date { Date(timeIntervalSince1970: Double(due)) }
    /// Not waiting any more, and not sent.
    public var failed: Bool { [.held, .unknown, .lost].contains(state) }
    public static let waits = "Scheduled"
    /// How it is, in a word or two. `version` is the draft's message as this Mac shows it, which may be newer than what was scheduled. Then the server won't send it.
    public func word(_ version: String) -> String {
        switch state { case .scheduled: message == version ? Self.waits : "Not sent"; case .sending: "Sending"; case .asking, .unknown: "Not known"; case .held, .lost: "Not sent"; case .sent: "Sent"; case .cancelled: "Draft" }
    }
    enum CodingKeys: String, CodingKey { case id, draft, message, thread, subject, to = "rcpt", due, state, why, detail }
}
/// A new time that the server hasn't confirmed yet, and what to archive once it has.
/// `again` means Alex knows that another version went. `op` names the request, so the server can say what became of it, also long after.
struct LaterMove: Sendable { var id: String, due: Int64, was: Int64, after: [Change], op = UUID().uuidString.lowercased(), again = false }
/// What the server last said about itself.
public struct LaterHome: Sendable, Equatable { public var heard: Date, signin: String, beat: Int
    /// The part that sends has been round lately.
    public var alive: Bool { beat < 300 } }
public enum LaterError: Error, Equatable, Sendable {
    /// It didn't happen. The text says why.
    case no(String)
    /// No answer, so it may have happened.
    case unsure
}

/// Talks to the Send Later service on the server (`server/send_later.py`). Alex's own Gmail token says who is asking.
public struct LaterClient: Sendable {
    let base: URL, transport: any Transport, tokens: any TokenSource
    public init(base: URL, transport: any Transport, tokens: any TokenSource) { self.base = base; self.transport = transport; self.tokens = tokens }
    struct Listing: Decodable { var jobs: [LaterJob]; var beat: Int; var signin: String }
    struct New: Encodable { var draft: String, message: String, thread: String, subject: String, rcpt: String, due: Int64, raw: String, again: Bool }
    struct Time: Encodable { var due: Int64, was: Int64, op: String, again: Bool }
    struct Settled: Encodable { var went: Bool }
    /// The server answered, and the answer was no.
    struct Said: Error { var error: String, detail: String }
    private struct Reply: Decodable { var error: String; var detail: String? }

    func list() async throws -> Listing { try await call("GET", "", String?.none) }
    func create(_ id: String, _ n: New) async throws -> LaterJob { try await call("PUT", "/" + id, n) }
    func cancel(_ id: String) async throws { let _: LaterJob = try await call("POST", "/\(id)/cancel", String?.none) }
    /// Asking twice does no harm. `was` is the time this Mac knows, so a request that's held up can't undo a newer one.
    func time(_ m: LaterMove) async throws -> LaterJob { try await call("POST", "/\(m.id)/time", Time(due: m.due, was: m.was, op: m.op, again: m.again)) }
    func settle(_ id: String, went: Bool) async throws -> LaterJob { try await call("POST", "/\(id)/settle", Settled(went: went)) }

    private func call<B: Encodable, T: Decodable>(_ method: String, _ path: String, _ body: B?) async throws -> T {
        var fresh = false
        while true {
            let token: String
            do { token = try await tokens.accessToken(forceRefresh: fresh) } catch { throw LaterError.no(SyncEngine.why(error)) }
            var r = URLRequest(url: URL(string: base.absoluteString + "/v1/jobs" + path)!); r.httpMethod = method; r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            if method != "GET" { r.httpBody = try body.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let d: Data, h: HTTPURLResponse
            do { (d, h) = try await transport.send(r) } catch { if SyncEngine.refusal(error) != nil { throw LaterError.no("\(Say.Host) can't be reached") }; throw LaterError.unsure }
            if h.statusCode == 200 { do { return try JSONDecoder().decode(T.self, from: d) } catch { throw LaterError.unsure } }
            // Anything that isn't the service's own answer, such as one from the network in front of it, proves nothing.
            guard let e = try? JSONDecoder().decode(Reply.self, from: d), e.error != "server" else { throw LaterError.unsure }
            if h.statusCode == 401, !fresh { fresh = true; continue }
            throw Said(error: e.error, detail: e.detail ?? "")
        }
    }
    /// The server's reasons, in words.
    static func words(_ s: Said) -> String {
        switch s.error {
        case "signin": "\(Say.Host)'s Gmail sign-in has ended"; case "offline", "busy": "\(Say.Host) can't reach Gmail right now"; case "time": "That time has passed, or is too far away"
        case "sending": "It's being sent right now"; case "sent": "It has already been sent"; case "unknown": "It isn't known whether it already went"; case "refused": "Gmail refused it (\(s.detail))"
        case "size": "It's too big for \(Say.host)"; case "caller", "account": "\(Say.Host) didn't accept this account"; case "gone": "Its draft is gone"; case "changed": "Its draft has changed"; case "moved": "It was given another time meanwhile"; case "another": Outgoing.went; case "cancelled": "It was cancelled"; default: "\(Say.Host) refused it (\(s.error))" }
    }
}

extension Store {
    static let laterTable = """
    CREATE TABLE IF NOT EXISTS later(id TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, draft TEXT NOT NULL, message TEXT NOT NULL, thread TEXT NOT NULL, subject TEXT NOT NULL, rcpt TEXT NOT NULL, due INTEGER NOT NULL, state TEXT NOT NULL, why TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT '');
    CREATE INDEX IF NOT EXISTS later_draft ON later(account,draft);
    CREATE TABLE IF NOT EXISTS later_after(id TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, change TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS later_move(id TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, due INTEGER NOT NULL, was INTEGER NOT NULL, change TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS later_moves(id TEXT PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, due INTEGER NOT NULL, was INTEGER NOT NULL, change TEXT NOT NULL, op TEXT NOT NULL);
    INSERT OR IGNORE INTO later_moves(id,account,due,was,change,op) SELECT id,account,due,was,change,lower(hex(randomblob(16))) FROM later_move; DELETE FROM later_move;
    CREATE TABLE IF NOT EXISTS later_home(account TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE, heard INTEGER NOT NULL, signin TEXT NOT NULL, beat INTEGER NOT NULL);
    """
    /// A draft row `d` that the server has, or has just sent. A newer version of a sent draft is a draft of its own.
    static let isLater = "EXISTS(SELECT 1 FROM later j WHERE j.account=d.account AND j.draft=d.id AND (j.state!='sent' OR j.message=d.message))"
    private static let cols = "id,account,draft,message,thread,subject,rcpt,due,state,why,detail"
    private static func job(_ r: Row) -> LaterJob { LaterJob(id: r.text(0), account: r.text(1), draft: r.text(2), message: r.text(3), thread: r.text(4), subject: r.text(5), to: r.text(6), due: r.int(7), state: LaterJob.State(rawValue: r.text(8)) ?? .unknown, why: r.text(9), detail: r.text(10)) }
    private func put(_ j: LaterJob) throws { try w.run("INSERT OR REPLACE INTO later(\(Self.cols)) VALUES(?,?,?,?,?,?,?,?,?,?,?)", [j.id, j.account, j.draft, j.message, j.thread, j.subject, j.to, j.due, j.state.rawValue, j.why, j.detail]) }

    public func later(id: String) -> LaterJob? { (try? read { try $0.rows("SELECT \(Self.cols) FROM later WHERE id=?", [id], Self.job) })?.first }
    /// The job for a draft. One for an older version still counts, because the server won't send it and Alex has to know.
    public func later(_ a: String, draft: String, message: String) -> LaterJob? { (try? read { try $0.rows("SELECT \(Self.cols) FROM later WHERE account=?1 AND draft=?2 AND (state!='sent' OR message=?3) ORDER BY message=?3 DESC, due DESC LIMIT 1", [a, draft, message], Self.job) })?.first }
    /// The job of every draft that has one, by account and the version stored here. The same choice as `later(_:draft:message:)`.
    func laterVersions(_ db: SQLite) throws -> [String: LaterJob] {
        Dictionary(try db.rows("SELECT \(Self.cols),(SELECT d.message FROM drafts d WHERE d.account=later.account AND d.id=later.draft) v FROM later WHERE state!='sent' ORDER BY message=v, due", []) { ($0.text(1) + "|" + $0.text(11), Self.job($0)) }, uniquingKeysWith: { _, b in b })
    }
    /// Everything not yet sent.
    public func laterJobs(_ a: String? = nil) -> [LaterJob] { (try? read { try $0.rows("SELECT \(Self.cols) FROM later WHERE state!='sent' AND (?1 IS NULL OR account=?1) ORDER BY due", [a], Self.job) }) ?? [] }
    /// Trouble with a message whose draft is gone, so there's no row in Scheduled to show it on.
    public func laterStrays() -> [LaterJob] { (try? read { try $0.rows("SELECT \(Self.cols) FROM later j WHERE state IN ('held','unknown') AND NOT EXISTS(SELECT 1 FROM drafts d JOIN messages m ON m.account=d.account AND m.id=d.message WHERE d.account=j.account AND d.id=j.draft AND NOT EXISTS(SELECT 1 FROM message_labels t WHERE t.message=m.pk AND t.label IN ('TRASH','SPAM'))) ORDER BY due", [], Self.job) }) ?? [] }
    public func laterHome(_ a: String) -> LaterHome? { (try? read { try $0.rows("SELECT heard,signin,beat FROM later_home WHERE account=?", [a]) { LaterHome(heard: Date(timeIntervalSince1970: Double($0.int(0))), signin: $0.text(1), beat: Int($0.int(2))) } })?.first }

    /// On the disk before the server is asked, so this version can't also be sent from here.
    /// `after` is what to archive, and waits here until the server has the message.
    func beginLater(_ j: LaterJob, after: [Change] = []) throws {
        try w.transaction(durable: true) {
            if try !w.rows("SELECT 1 FROM outbox WHERE account=?1 AND message=?2 AND state IN ('sending','unknown','sent') UNION ALL SELECT 1 FROM later WHERE account=?1 AND message=?2", [j.account, j.message], { $0.int(0) }).isEmpty { throw SendError.already }
            if try superseded(j.account, j.message) { throw SendError.newer }
            try put(j); if !after.isEmpty { try w.run("INSERT OR REPLACE INTO later_after VALUES(?,?,?)", [j.id, j.account, String(decoding: JSONEncoder().encode(after), as: UTF8.self)]) }
        }
    }
    func setLater(_ j: LaterJob) throws { try w.transaction(durable: true) { try put(j); try archive(j.account) } }
    public func forgetLater(_ id: String) throws { try w.transaction(durable: true) { try drop(id) } }
    private func drop(_ id: String) throws { try w.run("DELETE FROM later WHERE id=?", [id]); try w.run("DELETE FROM later_after WHERE id=?", [id]); try w.run("DELETE FROM later_moves WHERE id=?", [id]) }
    func beginMove(_ a: String, _ m: LaterMove) throws { try w.transaction(durable: true) { try w.run("INSERT OR REPLACE INTO later_moves(id,account,due,was,change,op,again) VALUES(?,?,?,?,?,?,?)", [m.id, a, m.due, m.was, String(decoding: JSONEncoder().encode(m.after), as: UTF8.self), m.op, m.again]) } }
    func moves(_ a: String) -> [LaterMove] { (try? read { try $0.rows("SELECT id,due,was,change,op,again FROM later_moves WHERE account=?", [a]) { LaterMove(id: $0.text(0), due: $0.int(1), was: $0.int(2), after: Self.un($0.text(3), [Change]()), op: $0.text(4), again: $0.bool(5)) } }) ?? [] }
    /// Whether it isn't known yet if the server took a new time.
    public func moving(_ id: String) -> Bool { (try? read { try $0.rows("SELECT 1 FROM later_moves WHERE id=?", [id]) { $0.int(0) } })?.isEmpty == false }
    /// The server answered. With a job, it has the new time, and what Alex wanted archived goes in the same step.
    func endMove(_ m: LaterMove, _ j: LaterJob?) throws {
        try w.transaction(durable: true) {
            if let j { if j.state == .scheduled { try put(j) }; for c in m.after { try queue(c) } }   // if it has gone since, the next list says so
            try w.run("DELETE FROM later_moves WHERE id=?", [m.id])
        }
    }
    /// Whether the server has the message and its conversation still has to be archived.
    public func waitsToArchive(_ id: String) -> Bool { (try? read { try $0.rows("SELECT 1 FROM later_after WHERE id=?", [id]) { $0.int(0) } })?.isEmpty == false }
    /// Archives the conversation of a message that was just scheduled, in the same step that records that the server has the message.
    @discardableResult private func archive(_ a: String) throws -> Bool {
        let ready = try w.rows("SELECT x.id,x.change FROM later_after x JOIN later j ON j.id=x.id WHERE x.account=? AND j.state NOT IN ('asking','lost','cancelled')", [a]) { ($0.text(0), Self.un($0.text(1), [Change]())) }
        for (id, changes) in ready { for c in changes { try queue(c) }; try w.run("DELETE FROM later_after WHERE id=?", [id]) }
        return !ready.isEmpty
    }
    /// Takes over the server's list. Returns what Alex should hear about, whether anything changed, and requests the server never got.
    func takeLater(_ a: String, _ l: LaterClient.Listing, now: Date = Date()) throws -> (news: [LaterJob], changed: Bool, unsure: [String]) {
        try w.transaction {
            var mine = Dictionary(try w.rows("SELECT \(Self.cols) FROM later WHERE account=?", [a], Self.job).map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x }), news: [LaterJob] = [], unsure: [String] = [], changed = false
            for var j in l.jobs {
                j.account = a; let was = mine.removeValue(forKey: j.id)
                if j.state == .cancelled { if was != nil { try drop(j.id); changed = true }; continue }
                guard was != j else { continue }
                try put(j); changed = true
                // The draft is on its way to Trash at Gmail, so it leaves the screen now.
                if j.state == .sent { try change(a, [j.message], add: [Label.trash], remove: []) }
                if was?.state != j.state, (j.state == .sent && was != nil) || (j.failed && (was != nil || now.timeIntervalSince(j.date) < 86400)) { news.append(j) }
            }
            for j in mine.values {
                if j.state == .asking { unsure.append(j.id); continue }
                // The server has lost it. That matters only while the draft is still here.
                if j.state != .sent, try !w.rows("SELECT 1 FROM drafts WHERE account=? AND message=?", [a, j.message], { $0.int(0) }).isEmpty {
                    if j.state != .lost { var x = j; x.state = .lost; try put(x); news.append(x); changed = true }
                } else { try drop(j.id); changed = true }
            }
            if try archive(a) { changed = true }
            let had = try w.rows("SELECT signin, beat<300 FROM later_home WHERE account=?", [a]) { $0.text(0) + $0.text(1) }.first
            try w.run("INSERT OR REPLACE INTO later_home VALUES(?,?,?,?)", [a, Int64(now.timeIntervalSince1970), l.signin, Int64(l.beat)])
            return (news, changed || had != l.signin + (l.beat < 300 ? "1" : "0"), unsure)
        }
    }
}

extension SyncEngine {
    /// Requests to the server take turns, so an old list can't overwrite the answer to a newer request.
    private func inTurn<T: Sendable>(_ f: (LaterClient) async throws -> T) async throws -> T {
        guard let later else { throw LaterError.no("Send Later isn't set up") }
        if laterBusy { await withCheckedContinuation { laterWaiting.append($0) } } else { laterBusy = true }
        defer { if laterWaiting.isEmpty { laterBusy = false } else { laterWaiting.removeFirst().resume() } }
        return try await f(later)
    }
    /// Hands the version Alex approved to the server. Returns only once the server has it on its disk and has seen the draft at Gmail itself.
    /// `after` is archived once the server has it, also when this Mac only hears so later.
    @discardableResult public func schedule(_ d: StoredDraft, at date: Date, after: [Change] = [], again: Bool = false) async throws -> LaterJob {
        let job: LaterJob
        do { job = try await place(d, at: date, after: after, again: again) } catch SendError.went {
            // Nothing is left to do but what would have followed.
            try? store.queueAll([Change(account: account, ids: [d.message], add: [Label.trash], remove: [], draft: true)] + after); draftsStale = true; changed(); try? await push(); throw SendError.went
        }
        changed(); if !after.isEmpty { Task { try? await push() } }; return job
    }
    private func place(_ d: StoredDraft, at date: Date, after: [Change], again: Bool) async throws -> LaterJob {
        try await inTurn { c in
            let once = UUID().uuidString.lowercased(), raw = MessageBuilder.outgoing(d.raw, once: once, version: d.message), o = Outgoing(raw, allowed: store.allowed(account))
            guard o.problems.isEmpty else { throw SendError.blocked(o.problems) }
            var j = LaterJob(id: once, account: account, draft: d.id, message: d.message, thread: d.thread, subject: o.subject, to: o.everyone.map(\.email).joined(separator: ", "), due: Int64(date.timeIntervalSince1970), state: .asking)
            try store.beginLater(j, after: after)
            do { var r = try await c.create(once, .init(draft: j.draft, message: j.message, thread: j.thread, subject: j.subject, rcpt: j.to, due: j.due, raw: raw.base64URL, again: again)); r.account = account; j = r }
            catch let s as LaterClient.Said {
                try store.forgetLater(once)
                if s.error == "sent" { throw SendError.went }; if s.error == "another" { throw SendError.earlier }
                if s.error == "changed" || s.error == "gone" {
                    draftsStale = true
                    // Sending puts the draft in Trash, so a missing one may have gone. The words must not be saved again as a new draft then.
                    do { if store.went(account, d.message) { throw SendError.went }; if try await client.sent(d) == .this { throw SendError.went } } catch let e where !(e is SendError) { throw LaterError.no("Its draft isn't there any more, and it can't be checked whether it went") }
                    throw SendError.changed
                }
                if s.error == "already" { throw SendError.already }
                throw LaterError.no(LaterClient.words(s))
            } catch let e as LaterError { if e != .unsure { try store.forgetLater(once) }; throw e }
            // The server has it now, whatever happens here. If this Mac can't write that down, the record still says it asked, and the next list puts it right.
            try? store.setLater(j); return j
        }
    }
    /// Takes it back. When this returns, the server will not send it.
    public func cancel(_ j: LaterJob) async throws {
        try await inTurn { c in
            do { try await c.cancel(j.id) } catch let s as LaterClient.Said { throw LaterError.no(LaterClient.words(s)) }
            try store.forgetLater(j.id)
        }
        changed()
    }
    /// `after` is archived once the server has the new time. Without an answer, each round asks again until there is one.
    public func move(_ j: LaterJob, to date: Date, after: [Change] = [], again: Bool = false) async throws {
        try await inTurn { c in
            // An earlier new time without an answer comes first, or it isn't known what this one replaces.
            // What Alex saw is what he wants changed. Anything newer is from his other Mac, and the server says so.
            var was = j.due
            for m in store.moves(account) where m.id == j.id { do { try await finish(m, c, again: true); was = m.due } catch LaterError.unsure { throw LaterError.unsure } catch {} }
            let m = LaterMove(id: j.id, due: Int64(date.timeIntervalSince1970), was: was, after: after, again: again); try store.beginMove(account, m); try await finish(m, c, again: false)
        }
        changed(); if !after.isEmpty { Task { try? await push() } }
    }
    /// `again` means an earlier request got no answer and may still be on its way. Then only a no that would also stop that one counts.
    private func finish(_ m: LaterMove, _ c: LaterClient, again: Bool) async throws {
        do { var r = try await c.time(m); r.account = account; try? store.endMove(m, r) }   // if that can't be written down, the next round asks again
        catch let s as LaterClient.Said {
            if again, !["changed", "gone", "sent", "moved", "cancelled", "time", "unknown", "refused", "another"].contains(s.error) { throw LaterError.unsure }
            if s.error == "changed" || s.error == "gone" { draftsStale = true }; try store.endMove(m, nil); if s.error == "another" { throw SendError.earlier }; throw LaterError.no(LaterClient.words(s))
        } catch let e as LaterError { if again { throw LaterError.unsure }; if e != .unsure { try store.endMove(m, nil) }; throw e }
    }
    /// Alex looked and decided whether a message with no answer went.
    public func settle(_ j: LaterJob, went: Bool) async throws {
        try await inTurn { c in do { _ = try await c.settle(j.id, went: went) } catch let s as LaterClient.Said { throw LaterError.no(LaterClient.words(s)) } }
        try await refreshLater()
    }
    /// Asks the server what became of everything.
    public func refreshLater() async throws {
        guard later != nil else { return }
        let (news, any) = try await inTurn { c in
            var settled = false
            for m in store.moves(account) {
                let what = store.later(id: m.id).map { "\"\($0.subject)\"" } ?? "a message"
                do { try await finish(m, c, again: true); notice("\(Say.Host) has the new time for " + what); settled = true }
                catch LaterError.no(let why) { if !store.moving(m.id) { notice("The time of \(what) is unchanged. \(why)."); settled = true } }
                catch SendError.earlier { notice("The time of \(what) is unchanged. \(Outgoing.went)."); settled = true } catch {}
            }
            let l: LaterClient.Listing
            do { l = try await c.list() } catch let s as LaterClient.Said { throw LaterError.no(LaterClient.words(s)) }
            let t = try store.takeLater(account, l); laterHeard = .now
            // The server answers but doesn't have it. Cancelling first means a request still on its way can't count.
            for id in t.unsure { do { try await c.cancel(id) } catch { continue }; try store.forgetLater(id); notice("Not scheduled after all. \(Say.Host) never got it, so it's still in Drafts.") }
            return (t.news, t.changed || !t.unsure.isEmpty || settled)
        }
        for j in news {
            let what = j.subject.isEmpty ? "the email to " + j.to : "\"\(j.subject)\""
            notice(j.why == "elsewhere" ? "Already sent from one of your Macs, so it didn't go again: " + what : j.state == .sent ? "Sent as scheduled: " + what : j.state == .unknown ? "It isn't known whether \(what) went. See Not sent." : "Not sent: " + what)
        }
        if news.contains(where: { $0.state == .sent || $0.why == "changed" || $0.why == "gone" }) { draftsStale = true }
        if any { changed(); try? await push() }
    }
    /// Before something goes from here, asks what the server has, in case Alex scheduled it on his other Mac a moment ago. Never waits long.
    func hearLater() async {
        guard later != nil else { return }
        let n = laterRounds; Task { try? await refreshLater(); laterRounds += 1 }
        for _ in 0..<60 where laterRounds == n { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

extension SyncEngine {
    /// Whether what this Mac knows of the schedule was just confirmed. Alex may have scheduled something on his other Mac a moment ago. True where there's no Send Later.
    public func knowsLater() async -> Bool {
        guard later != nil else { return store.laterJobs(account).isEmpty }   // taken out of the settings while something was still scheduled
        let began = ContinuousClock.now; await hearLater(); return laterHeard.map { $0 >= began } ?? false
    }
}

/// Reads times the way Alex types them, such as "mon 8am", "tomorrow 2:30pm", "dec 24 noon" or "in 2 hours".
public enum LaterTime {
    static let least = 60.0
    private static let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"], months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static func index(_ t: String, _ l: [String], _ full: [String]) -> Int? { guard t.count >= 3 else { return nil }; return l.indices.first { full[$0].hasPrefix(t) || (t == "tues" && l[$0] == "tue") || (t == "thurs" && l[$0] == "thu") } }
    private static let dayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"], monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// Nil for anything unclear or already past, never a guess at words it doesn't know.
    public static func read(_ s: String, now: Date = Date(), calendar c: Calendar = .current) -> Date? {
        guard s.allSatisfy({ !$0.isNumber || $0.isASCII }) else { return nil }
        var t = s.lowercased().replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: #"(\d)\s+([ap])\.?m?\.?(?=\s|$)"#, with: "$1$2m", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if let m = t.wholeMatch(of: /in\s+(\d{1,4}|an?)\s*([a-z]+)/) {
            let n = Int(m.1) ?? 1, unit: Calendar.Component
            switch m.2 { case "m", "min", "mins", "minute", "minutes": unit = .minute; case "h", "hr", "hrs", "hour", "hours": unit = .hour; case "d", "day", "days": unit = .day; case "w", "week", "weeks": unit = .weekOfYear; default: return nil }
            return c.date(byAdding: unit, value: n, to: now).flatMap { ok($0, now) }
        }
        if let m = t.firstMatch(of: /\b(20\d\d)-(\d\d?)-(\d\d?)\b/), let mo = Int(m.2), (1...12).contains(mo) { t.replaceSubrange(m.range, with: "\(months[mo - 1]) \(m.3) \(m.1)") }
        var day: Date?, time: (Int, Int)?, usual: Int?, month: Int?, bare: [Int] = [], year: Int?, weekday: Int?, exact = false
        func set(_ h: Int, _ m: Int) -> Bool { guard time == nil, (0...23).contains(h), (0...59).contains(m) else { return false }; time = (h, m); return true }
        for w in t.split(whereSeparator: \.isWhitespace).map(String.init) {
            if ["at", "on", "the", "next", "this", "of"].contains(w) { continue }
            if let m = w.wholeMatch(of: /(\d{1,2})(?::(\d\d))?([ap])m?/), let h = Int(m.1), (1...12).contains(h) { guard set(h % 12 + (m.3 == "p" ? 12 : 0), m.2.flatMap { Int($0) } ?? 0) else { return nil }; exact = true }
            else if let m = w.wholeMatch(of: /(\d{1,2}):(\d\d)/), let h = Int(m.1), let min = Int(m.2) { guard set(h, min) else { return nil } }
            else if let m = w.wholeMatch(of: /(\d{1,4})(?:st|nd|rd|th)?/), let n = Int(m.1) { if n >= 2020, year == nil { year = n } else { bare.append(n) } }
            else if w == "noon" { guard set(12, 0) else { return nil }; exact = true } else if usual == nil, let h = ["morning": 8, "afternoon": 13, "evening": 18][w] { usual = h }
            else if day == nil, weekday == nil, w == "today" { day = now } else if day == nil, weekday == nil, w == "tonight" { day = now; usual = 18 }
            else if day == nil, weekday == nil, ["tomorrow", "tmrw", "tmr", "tom"].contains(w) { day = c.date(byAdding: .day, value: 1, to: now) }
            else if day == nil, weekday == nil, let i = index(w, days, dayNames) { weekday = i + 1 } else if month == nil, let i = index(w, months, monthNames) { month = i + 1 }
            else { return nil }
        }
        var named: Int?; if month != nil { guard let d = bare.first, (1...31).contains(d) else { return nil }; named = d; bare.removeFirst() } else if year != nil { return nil }
        // A lone number is an hour in the working day: 7 to 11 is morning, 12 is noon, 1 to 6 is afternoon. "tonight 9" is 9 PM.
        if let h = bare.first { guard time == nil, (1...12).contains(h) else { return nil }; time = (usual == nil && h < 7 ? h + 12 : h, 0); bare.removeFirst() }
        // "morning", "afternoon" and "evening" say which half of the day a time is in. One that doesn't fit isn't guessed at.
        if let u = usual, let t = time { let part = u == 8 ? 0..<12 : u == 13 ? 12..<19 : 16..<24, h = !exact && u != 8 && t.0 < 12 ? t.0 + 12 : t.0; guard part.contains(h) else { return nil }; time = (h, t.1) }
        guard bare.isEmpty, month == nil || (day == nil && weekday == nil) else { return nil }
        if time == nil, let usual { time = (usual, 0) }
        func on(_ d: Date) -> Date? { at(time?.0 ?? 8, time?.1 ?? 0, on: d, calendar: c) }
        if let month, let named {
            let from = year ?? c.component(.year, from: now)
            for y in from...(year ?? from + 1) { if let d = c.date(from: DateComponents(year: y, month: month, day: named)), c.component(.day, from: d) == named, let r = on(d).flatMap({ ok($0, now) }) { return r } }
            return nil
        }
        if let weekday { let ahead = (weekday - c.component(.weekday, from: now) + 7) % 7; for n in [ahead, ahead + 7] { if let r = c.date(byAdding: .day, value: n, to: now).flatMap(on).flatMap({ ok($0, now) }) { return r } }; return nil }
        if let day { return time == nil && c.isDate(day, inSameDayAs: now) ? nil : on(day).flatMap { ok($0, now) } }
        guard time != nil else { return nil }
        return on(now).flatMap { ok($0, now) } ?? c.date(byAdding: .day, value: 1, to: now).flatMap(on)
    }
    /// Nil for a time that the clocks skip that day.
    public static func at(_ h: Int, _ m: Int, on d: Date, calendar c: Calendar = .current) -> Date? { c.date(bySettingHour: h, minute: m, second: 0, of: d).flatMap { c.component(.hour, from: $0) == h && c.component(.minute, from: $0) == m ? $0 : nil } }
    /// Far enough ahead to offer, and no more than a year.
    public static func ok(_ d: Date, _ now: Date = Date()) -> Date? { let s = d.timeIntervalSince(now); return s >= least && s <= 365 * 86400 ? d : nil }
    /// Still far enough ahead for the server to take it. Less than `ok` asks for, because Alex needs a moment to press Return.
    public static func still(_ d: Date, _ now: Date = Date()) -> Date? { d.timeIntervalSince(now) >= 20 ? d : nil }

    /// The times offered first, and which of them is picked to start with.
    public static func offers(now: Date = Date(), calendar c: Calendar = .current) -> (list: [(name: String, date: Date)], pick: Int) {
        let h = c.component(.hour, from: now), next = c.date(byAdding: .day, value: 1, to: now)!, wd = c.component(.weekday, from: next)
        var l: [(String, Date)] = []
        func add(_ n: String, _ d: Date, _ hour: Int) { if let x = c.date(bySettingHour: hour, minute: 0, second: 0, of: d).flatMap({ ok($0, now) }) { l.append((n, x)) } }
        if h < 12 { add("This afternoon", now, 13) }; if h < 17 { add("This evening", now, 18) }
        let first = l.count; add("Tomorrow morning", next, 8)
        if wd != 2 { add("Monday morning", c.date(byAdding: .day, value: (9 - wd) % 7, to: next)!, 8) }
        return (l, wd == 1 || wd == 7 ? l.count - 1 : first)
    }
}
