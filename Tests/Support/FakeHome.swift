import Foundation
@testable import MailCore

/// Stands in for the Send Later service. The real one has its own tests in `server/`.
final class FakeHome: @unchecked Sendable {
    static let url = URL(string: "https://home.test")!
    private let l = NSLock(), g: FakeGmail
    private(set) var jobs: [String: (job: LaterJob, raw: Data)] = [:]
    /// `lose` does the work and drops the answer; `drop` never gets the request.
    var offline = false, offAfter = false, lose = 0, drop = 0, says: (Int, String)?, signin = "ok", beat = 1, asked = 0
    /// Seconds this clock is ahead of the Mac's.
    var ahead: Int64 = 0
    /// Jobs whose time was picked by someone who knew that another version went.
    private var knew = Set<String>()
    /// What became of each request for a new time.
    private var ops: [String: (Int, String)?] = [:]
    /// Runs once the answer is ready but before it's given.
    var hold: (@Sendable (String) async -> Void)?
    init(_ g: FakeGmail) { self.g = g; g.home = self }
    func state(_ message: String) -> LaterJob.State? { l.withLock { jobs.values.first { $0.job.message == message && $0.job.state != .cancelled }?.job.state } }
    var all: [LaterJob] { l.withLock { jobs.values.map(\.job) } }
    func set(_ id: String, _ s: LaterJob.State, why: String = "", detail: String = "") { l.withLock { jobs[id]!.job.state = s; jobs[id]!.job.why = why; jobs[id]!.job.detail = detail } }
    func forget(_ id: String) { l.withLock { jobs[id] = nil } }
    /// The time has come for everything that's waiting, or only for what's due by then.
    func due(by t: Int64? = nil) async throws {
        for j in all where j.state == .scheduled && (t == nil || j.due <= t!) {
            if g.went(j.message, j.thread) { set(j.id, .sent, why: "elsewhere"); g.modify([j.message], add: ["TRASH"], remove: []); continue }
            if l.withLock({ !knew.contains(j.id) && g.another(line(jobs[j.id]!.raw, j.message), j.thread) }) { set(j.id, .held, why: "another"); continue }
            guard let m = g.draftIDs()[j.draft] else { set(j.id, .held, why: "gone"); continue }
            guard m == j.message else { set(j.id, .held, why: "changed"); continue }
            var r = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")!); r.httpMethod = "POST"
            r.httpBody = try JSONEncoder().encode(GmailClient.RawMessage(threadId: j.thread, raw: l.withLock { jobs[j.id]!.raw }.base64URL)); _ = try await g.send(r)
            set(j.id, .sent); g.modify([m], add: ["TRASH"], remove: [])
        }
    }
    private func line(_ raw: Data, _ m: String) -> String { Mime.head(raw).header("X-Letterbox-Line") ?? MessageBuilder.mark(m) }
    func answer(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let a: (Int, Data) = try l.withLock {
            asked += 1; if offline { throw URLError(.cannotConnectToHost) }
            if drop > 0 { drop -= 1; throw URLError(.timedOut) }
            if let says { return (says.0, Data(says.1.utf8)) }
            let a = try work(r); if lose > 0 { lose -= 1; offline = offAfter; throw URLError(.networkConnectionLost) }; return a
        }
        await hold?(r.httpMethod! + " " + r.url!.path); return (a.1, HTTPURLResponse(url: r.url!, statusCode: a.0, httpVersion: nil, headerFields: nil)!)
    }
    private func work(_ r: URLRequest) throws -> (Int, Data) {
        func no(_ c: Int, _ e: String) -> (Int, Data) { (c, Data("{\"error\":\"\(e)\"}".utf8)) }
        func ok(_ j: LaterJob) throws -> (Int, Data) { (200, try JSONEncoder().encode(j)) }
        let p = r.url!.path.split(separator: "/").map(String.init), b = r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        guard r.value(forHTTPHeaderField: "Authorization") == "Bearer test" else { return no(401, "caller") }
        if r.httpMethod == "GET" { let list = try jobs.values.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0.job)) }; return (200, try JSONSerialization.data(withJSONObject: ["jobs": list, "now": 0, "beat": beat, "signin": signin, "checked": 0])) }
        let id = p[2], due = (b["due"] as? NSNumber)?.int64Value ?? 0
        func fitsTime() -> Bool { let now = Int64(Date().timeIntervalSince1970) + ahead; return due >= now + 10 && due <= now + 366 * 86400 }
        func went(_ raw: Data, _ m: String, _ t: String) -> String? { g.went(m, t) ? "sent" : b["again"] as? Bool != true && g.another(line(raw, m), t) ? "another" : nil }
        func fits(_ d: String, _ m: String) -> String? { let now = g.draftIDs()[d]; return now == m ? nil : now == nil ? "gone" : "changed" }
        if r.httpMethod == "PUT" {
            if let j = jobs[id]?.job { return j.state == .cancelled ? no(409, "cancelled") : try ok(j) }
            let s = { (k: String) in b[k] as! String }, raw = Data(base64URL: s("raw"))!
            guard String(decoding: raw.prefix(60), as: UTF8.self).hasPrefix("X-Letterbox-Send: \(id)\r\n") else { return no(400, "request") }
            if !fitsTime() { return no(400, "time") }; if let w = went(raw, s("message"), s("thread")) { return no(409, w) }
            if let w = fits(s("draft"), s("message")) { return no(409, w) }
            // One waiting job for each draft, as in the real one.
            let old = jobs.values.map(\.job).filter { $0.draft == s("draft") && [.scheduled, .held, .sending, .unknown].contains($0.state) }
            if let o = old.first(where: { $0.message == s("message") }) { return no(409, o.id == id ? "cancelled" : "already") }
            if let o = old.first(where: { [.sending, .unknown].contains($0.state) }) { return no(409, o.state.rawValue) }
            for o in old { jobs[o.id]!.job.state = .cancelled; jobs[o.id]!.job.why = "newer" }
            let j = LaterJob(id: id, draft: s("draft"), message: s("message"), thread: s("thread"), subject: s("subject"), to: s("rcpt"), due: due, state: .scheduled); jobs[id] = (j, raw); if b["again"] as? Bool == true { knew.insert(id) }; return try ok(j)
        }
        if jobs[id] == nil, p[3] == "cancel" { jobs[id] = (LaterJob(id: id, draft: "", message: "", thread: "", subject: "", to: "", due: 0, state: .cancelled), Data()) }
        guard let j = jobs[id]?.job else { return no(404, "unknown") }
        switch p[3] {
        case "cancel": guard [.scheduled, .held, .cancelled].contains(j.state) else { return no(409, j.state.rawValue) }; jobs[id]!.job.state = .cancelled
        case "time":
            let op = b["op"] as! String; if let old = ops[op] { if let old { return no(old.0, old.1) }; return try ok(j) }
            func say(_ c: Int, _ e: String) -> (Int, Data) { if e != "sending" { ops[op] = .some((c, e)) }; return no(c, e) }
            if ![.held, .cancelled].contains(j.state), j.due == due { ops[op] = .some(nil); return try ok(j) }; guard [.scheduled, .held].contains(j.state) else { return say(409, j.state.rawValue) }
            if !fitsTime() { return say(400, "time") }
            if let was = (b["was"] as? NSNumber)?.int64Value, was != j.due { return say(409, "moved") }; if let w = went(jobs[id]!.raw, j.message, j.thread) { return say(409, w) }
            if let w = fits(j.draft, j.message) { return say(409, w) }; jobs[id]!.job.state = .scheduled; jobs[id]!.job.due = due; jobs[id]!.job.why = ""; ops[op] = .some(nil); if b["again"] as? Bool == true { knew.insert(id) }
        default: jobs[id]!.job.state = b["went"] as! Bool ? .sent : .cancelled; if b["went"] as! Bool { g.modify([j.message], add: ["TRASH"], remove: []) } }
        return try ok(jobs[id]!.job)
    }
}
