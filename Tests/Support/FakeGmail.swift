import Foundation
@testable import MailCore

struct FakeTokens: TokenSource { var name = "test"; func accessToken(forceRefresh: Bool) async throws -> String { name } }

/// An in-memory Gmail that can fail on demand.
final class FakeGmail: Transport, @unchecked Sendable {
    private let l = NSLock()
    private var messages: [String: GMessage] = [:], order: [String] = [], history: [(Int, GHistory)] = [], clock = 1000
    var labels = [GLabel(id: "INBOX", name: "INBOX", type: "system"), GLabel(id: "UNREAD", name: "UNREAD", type: "system"), GLabel(id: "STARRED", name: "STARRED", type: "system"),
                  GLabel(id: "TRASH", name: "TRASH", type: "system"), GLabel(id: "SENT", name: "SENT", type: "system"), GLabel(id: "DRAFT", name: "DRAFT", type: "system"),
                  GLabel(id: "L1", name: "Agents/Needs Me", type: "user"), GLabel(id: "L2", name: "Agents/Working", type: "user"), GLabel(id: "L3", name: "Ready to archive", type: "user"), GLabel(id: "L4", name: "Receipts", type: "user")]
    var offline = false, oldestHistory = 0, failures: [Int] = [], attachments: [String: Data] = [:], email = "me@example.com"
    var failPaths: [String: Int] = [:], loseReplies = 0
    /// A label that's made again gets a new ID, never the old one.
    private var newest = 0
    var beforeReply: (@Sendable (String) -> Void)?
    /// Holds an answer Gmail has already given, so tests can choose the order in which answers arrive.
    var hold: (@Sendable (String) async -> Void)?
    var historyPage = 500
    /// How many minutes ago the next drafts were written.
    var age = 0.0
    /// Runs before Gmail does anything with a request.
    var arriving: (@Sendable (String) async -> Void)?
    private(set) var raws: [String: Data] = [:], drafts: [String: String] = [:], sent: [Data] = [], made = 0
    var aliases = [("me@example.com", "Me", true), ("me@other.example", "Me", false)]
    /// Signatures set in Gmail, by address.
    var signatures: [String: String] = [:]
    private(set) var calls: [String] = []
    /// Other people's mailboxes, by the token that opens them.
    var others: [String: FakeGmail] = [:]
    /// Answers requests meant for the server.
    var home: FakeHome?
    /// Conversations that aren't at Gmail any more.
    var lostThreads = Set<String>()

    func add(_ m: GMessage) { l.withLock { messages[m.id] = m; order.append(m.id); log(GHistory(messagesAdded: [.init(message: .init(id: m.id, threadId: m.threadId, labelIds: m.labelIds))])) } }
    func remove(_ id: String) { l.withLock { guard let m = messages.removeValue(forKey: id) else { return }; order.removeAll { $0 == id }; log(GHistory(messagesDeleted: [.init(message: .init(id: id, threadId: m.threadId))])) } }
    func modify(_ ids: [String], add: [String], remove: [String]) { l.withLock { change(ids, add, remove) } }
    /// An agent saves a draft. With `over`, it replaces the one already there.
    @discardableResult func agent(_ raw: Data, thread: String? = nil, over id: String? = nil) -> (draft: String, message: String) { l.withLock { put(raw, thread, id) } }
    /// Takes a draft away again, for a save that turns up later.
    func holdBack(_ id: String) -> Data { l.withLock { let m = drafts.removeValue(forKey: id)!; drop(m); return raws[m]! } }
    /// Mail from someone else, with its exact bytes.
    func arrive(_ raw: Data, _ id: String, thread: String? = nil, labels: [String] = ["INBOX"]) { l.withLock { store(raw, thread, labels, id) } }
    /// Whether this version of a draft was sent, as the real service finds out: by the mark in the draft's own thread.
    func went(_ m: String, _ thread: String) -> Bool { l.withLock { messages.values.contains { $0.threadId == thread && $0.labelIds?.contains("SENT") == true && $0.payload?.headers?.contains { $0.name == "X-Letterbox-Draft" && $0.value == MessageBuilder.mark(m) } == true } } }
    /// Whether another version of the same message went, in that thread.
    func another(_ line: String, _ thread: String) -> Bool { l.withLock { messages.values.contains { $0.threadId == thread && $0.labelIds?.contains("SENT") == true && $0.payload?.headers?.contains { ["X-Letterbox-Draft", "X-Letterbox-Line"].contains($0.name) && $0.value == line } == true } } }
    func draftIDs() -> [String: String] { l.withLock { drafts.filter { messages[$0.value]?.labelIds?.contains("TRASH") != true } } }
    func raw(_ m: String) -> Data? { l.withLock { raws[m] } }
    private func store(_ raw: Data, _ thread: String?, _ labels: [String], _ id: String) {
        func part(_ m: Mime, _ n: String) -> GPart {
            GPart(partId: n, mimeType: m.type, filename: m.name ?? "", headers: m.head.map { GHeader(name: $0.name, value: $0.value) }, body: m.parts.isEmpty ? (m.isText ? GBody(size: m.body.count, data: m.decoded.base64URL) : GBody(attachmentId: "AT" + id + n, size: m.decoded.count)) : nil, parts: m.parts.isEmpty ? nil : m.parts.enumerated().map { part($1, n.isEmpty ? "\($0)" : n + ".\($0)") }) }
        let p = part(Mime(raw), ""); raws[id] = raw
        messages[id] = GMessage(id: id, threadId: thread ?? id, labelIds: labels, snippet: String((Mime(raw).plain?.text ?? "").prefix(80)), historyId: "1", internalDate: String(Int64((Date().timeIntervalSince1970 - age * 60) * 1000)), payload: p); order.append(id)
        log(GHistory(messagesAdded: [.init(message: .init(id: id, threadId: thread ?? id, labelIds: labels))]))
    }
    private func put(_ raw: Data, _ thread: String?, _ over: String?) -> (String, String) {
        made += 1; let d = over ?? "r\(made)", id = "dm\(made)"; var thread = thread
        if let old = drafts[d] { thread = thread ?? messages[old]?.threadId; drop(old) }
        drafts[d] = id; store(Data("Received: by gmail\r\n".utf8) + raw.prefix(raw.count), thread, ["DRAFT"], id); return (d, id)
    }
    private func drop(_ id: String) { guard let m = messages.removeValue(forKey: id) else { return }; order.removeAll { $0 == id }; log(GHistory(messagesDeleted: [.init(message: .init(id: id, threadId: m.threadId))])) }
    func labelsOf(_ id: String) -> Set<String> { l.withLock { Set(messages[id]?.labelIds ?? []) } }
    func count(_ prefix: String) -> Int { l.withLock { calls.filter { $0.hasPrefix(prefix) }.count } }
    private func log(_ h: GHistory) { clock += 1; var h = h; h.id = String(clock); history.append((clock, h)) }
    private func change(_ ids: [String], _ add: [String], _ remove: [String]) {
        for id in ids {
            guard var m = messages[id] else { continue }
            let have = Set(m.labelIds ?? []), a = add.filter { !have.contains($0) }, r = remove.filter(have.contains)
            m.labelIds = Array(have.union(a).subtracting(r)); messages[id] = m
            if !a.isEmpty { log(GHistory(labelsAdded: [.init(message: .init(id: id), labelIds: a)])) }
            if !r.isEmpty { log(GHistory(labelsRemoved: [.init(message: .init(id: id), labelIds: r)])) }
        }
    }

    func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if r.url!.host() == FakeHome.url.host() { return try await home!.answer(r) }
        if r.url!.host() == "links.test" {
            l.withLock { calls.append("\(r.httpMethod!) \(r.url!.absoluteString)\(r.httpBody == nil && r.value(forHTTPHeaderField: "Authorization") == nil ? "" : " with more than the ID")") }
            return (Data(), HTTPURLResponse(url: r.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
        }
        if let o = others[(r.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: "")] { return try await o.send(r) }
        let u = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
        let path = u.path.replacingOccurrences(of: "/gmail/v1/users/me/", with: ""), q = Dictionary((u.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $0 + "\n" + $1 })
        await arriving?(r.httpMethod! + " " + path)
        let reply: (Int, Data) = try l.withLock {
            if offline { throw URLError(.notConnectedToInternet) }
            calls.append(r.httpMethod! + " " + path)
            if !failures.isEmpty { return (failures.removeFirst(), Data(#"{"error":{"status":"TEST"}}"#.utf8)) }
            if let code = failPaths[path] { return (code, Data(#"{"error":{"status":"TEST"}}"#.utf8)) }
            let a = try answer(r, path, q)
            // Gmail did the work, but the answer never arrives.
            if r.httpMethod != "GET", loseReplies > 0 { loseReplies -= 1; throw URLError(.networkConnectionLost) }
            return a
        }
        beforeReply?(path); await hold?(r.httpMethod == "GET" ? path : r.httpMethod! + " " + path)
        return (reply.1, HTTPURLResponse(url: r.url!, statusCode: reply.0, httpVersion: nil, headerFields: nil)!)
    }
    private func answer(_ r: URLRequest, _ path: String, _ q: [String: String]) throws -> (Int, Data) {
        func ok<T: Encodable>(_ v: T) throws -> (Int, Data) { (200, try JSONEncoder().encode(v)) }
        if path == "profile" { return try ok(GProfile(emailAddress: email, historyId: String(clock), messagesTotal: messages.count)) }
        if path == "labels", r.httpMethod == "POST" {
            let n = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: String], name = n["name"]!
            if labels.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return (409, Data(#"{"error":{"status":"ALREADY_EXISTS"}}"#.utf8)) }
            newest = max(newest + 1, labels.count); let x = GLabel(id: "N\(newest)", name: name, type: "user"); labels.append(x); return try ok(x)
        }
        if path == "labels" { return try ok(GLabelList(labels: labels)) }
        if path == "history" {
            let since = Int(q["startHistoryId"]!)!
            if since < oldestHistory { return (404, Data()) }
            let all = history.filter { $0.0 > since }.map(\.1), start = Int(q["pageToken"] ?? "0")!
            return try ok(GHistoryList(history: Array(all.dropFirst(start).prefix(historyPage)), nextPageToken: all.count > start + historyPage ? String(start + historyPage) : nil, historyId: String(clock)))
        }
        if path == "messages/batchModify" {
            let m = try JSONDecoder().decode(GBatchModify.self, from: r.httpBody!)
            // What Gmail is expected to say about a label that has been deleted. Not tried on real Gmail.
            if (m.addLabelIds + m.removeLabelIds).contains(where: { $0.hasPrefix("N") && !labels.map(\.id).contains($0) }) { return (400, Data(#"{"error":{"status":"INVALID_ARGUMENT"}}"#.utf8)) }
            change(m.ids, m.addLabelIds, m.removeLabelIds); return (204, Data())
        }
        typealias B = GmailClient.DraftBody; typealias R = GmailClient.RawMessage
        func body(_ d: String, _ raw: Bool) -> B { let m = drafts[d]!; return B(id: d, message: R(id: m, threadId: messages[m]!.threadId, raw: raw ? raws[m]!.base64URL : nil, labelIds: messages[m]!.labelIds)) }
        if path == "settings/sendAs" { return (200, try JSONSerialization.data(withJSONObject: ["sendAs": aliases.map { ["sendAsEmail": $0.0, "displayName": $0.1, "isPrimary": $0.2, "verificationStatus": "accepted", "signature": signatures[$0.0] ?? ""] as [String: Any] }])) }
        if path == "drafts", r.httpMethod == "GET" { return (200, try JSONSerialization.data(withJSONObject: ["drafts": drafts.filter { messages[$0.value]?.labelIds?.contains("TRASH") != true }.map { ["id": $0.key, "message": ["id": $0.value]] as [String: Any] }])) }
        if path == "drafts" || path.hasPrefix("drafts/") {
            let id = path == "drafts" ? nil : String(path.dropFirst(7)); if let id, drafts[id] == nil { return (404, Data()) }
            if r.httpMethod == "GET" { return try ok(body(id!, q["format"] == "raw")) }
            let b = try JSONDecoder().decode(B.self, from: r.httpBody!); if id == nil, let t = b.message.threadId, lostThreads.contains(t) { return (404, Data()) }; return try ok(body(put(Data(base64URL: b.message.raw!)!, b.message.threadId, id).0, false))
        }
        if path == "messages/send" {
            let b = try JSONDecoder().decode(R.self, from: r.httpBody!), raw = Data(base64URL: b.raw!)!; made += 1; let id = "sent\(made)"; sent.append(raw)
            store(raw, b.threadId, ["SENT"], id); return try ok(R(id: id, threadId: b.threadId ?? id))
        }
        for (end, a, x) in [("/trash", ["TRASH"], ["INBOX"]), ("/untrash", [], ["TRASH"])] where path.hasPrefix("messages/") && path.hasSuffix(end) {
            let id = String(path.dropFirst(9).dropLast(end.count)); guard messages[id] != nil else { return (404, Data()) }; change([id], a, x); return try ok(R(id: id))
        }
        if path == "messages" {
            let query = q["q"] ?? ""
            var ids = order.reversed().filter { id in
                let ls = Set(messages[id]!.labelIds ?? [])
                if !ls.isDisjoint(with: ["TRASH", "SPAM"]) && q["includeSpamTrash"] != "true" { return false }
                if let l = q["labelIds"], !ls.contains(l) { return false }
                if query.hasPrefix("after:") { return Double(messages[id]!.internalDate ?? "0")! / 1000 >= Double(query.dropFirst(6))! }
                if query.contains("in:inbox") { return ls.contains("INBOX") }
                if query.contains("in:drafts") { return ls.contains("DRAFT") }
                if query.contains("in:trash") { return ls.contains("TRASH") }
                if query.contains("is:starred") { return ls.contains("STARRED") }
                if query.contains("newer_than") || query.isEmpty { return true }
                return (messages[id]!.snippet ?? "").localizedCaseInsensitiveContains(query)
            }
            let start = Int(q["pageToken"] ?? "0")!, max = Int(q["maxResults"] ?? "100")!
            let more = ids.count > start + max
            ids = Array(ids.dropFirst(start).prefix(max))
            return try ok(GMessageList(messages: ids.map { .init(id: $0, threadId: messages[$0]!.threadId) }, nextPageToken: more ? String(start + max) : nil))
        }
        if path.hasPrefix("threads/") {
            let ms = order.compactMap { messages[$0] }.filter { $0.threadId == path.dropFirst(8) }; return ms.isEmpty ? (404, Data()) : (200, try JSONSerialization.data(withJSONObject: ["messages": ms.map { m in ["id": m.id, "labelIds": m.labelIds ?? [], "payload": ["headers": (m.payload?.headers ?? []).filter { (q["metadataHeaders"] ?? "").components(separatedBy: "\n").contains($0.name) }.map { ["name": $0.name, "value": $0.value] }]] as [String: Any] }]))
        }
        if path.contains("/attachments/") {
            guard let d = attachments[path.components(separatedBy: "/").last!] else { return (404, Data()) }
            return try ok(GBody(size: d.count, data: d.base64URL))
        }
        if path.hasPrefix("messages/"), q["format"] == "raw" { let id = String(path.dropFirst(9)); return raws[id] == nil || messages[id] == nil ? (404, Data()) : try ok(R(id: id, raw: raws[id]!.base64URL)) }
        if path.hasPrefix("messages/"), let m = messages[String(path.dropFirst(9))] { return try ok(m) }
        return (404, Data())
    }
}

/// Made-up mail.
func mail(_ id: String, thread: String? = nil, from: String = "Pat Lee <pat@example.com>", to: String = "Me <me@example.com>", cc: String? = nil, subject: String = "Hello", html: String? = nil, text: String? = "Hello there", labels: [String] = ["INBOX"], minutesAgo: Double = 5, files: [(String, String, String, String?)] = []) -> GMessage {
    var parts: [GPart] = []
    if let text { parts.append(GPart(partId: "0", mimeType: "text/plain", headers: [.init(name: "Content-Type", value: "text/plain; charset=UTF-8")], body: GBody(data: Data(text.utf8).base64URL))) }
    if let html { parts.append(GPart(partId: "1", mimeType: "text/html", headers: [.init(name: "Content-Type", value: "text/html; charset=UTF-8")], body: GBody(data: Data(html.utf8).base64URL))) }
    var top = [GPart(partId: "a", mimeType: "multipart/alternative", parts: parts)]
    for (i, f) in files.enumerated() { top.append(GPart(partId: "f\(i)", mimeType: f.1, filename: f.0, headers: f.3.map { [.init(name: "Content-ID", value: "<\($0)>")] } ?? [], body: GBody(attachmentId: f.2, size: 120_000))) }
    var h = [GHeader(name: "From", value: from), .init(name: "To", value: to), .init(name: "Subject", value: subject), .init(name: "Message-ID", value: "<\(id)@example.com>")]
    if let cc { h.append(.init(name: "Cc", value: cc)) }
    let plain = text ?? MessageParser.plain(html: html ?? "")
    return GMessage(id: id, threadId: thread ?? id, labelIds: labels, snippet: String(plain.replacingOccurrences(of: "\n", with: " ").prefix(180)), historyId: "1",
                    internalDate: String(Int64((Date().timeIntervalSince1970 - minutesAgo * 60) * 1000)), payload: GPart(partId: "", mimeType: "multipart/mixed", headers: h, parts: top))
}
