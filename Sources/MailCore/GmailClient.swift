import Foundation

public protocol Transport: Sendable { func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) }

public final class URLSessionTransport: Transport {
    private let session: URLSession, patient: URLSession
    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30; c.waitsForConnectivity = false; c.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: c, delegate: Stay(), delegateQueue: nil)
        // A message with large files takes a while to go up, and Gmail answers only when it has all of it.
        c.timeoutIntervalForRequest = 240; patient = URLSession(configuration: c, delegate: Stay(), delegateQueue: nil)
    }
    public func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (d, resp) = try await ((r.httpBody?.count ?? 0) > 1_000_000 ? patient : session).data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (d, h)
    }
}

/// These requests carry a Gmail token, so they never follow a redirect to another address.
final class Stay: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest) async -> URLRequest? { nil }
}

public enum GmailError: Error, Equatable, Sendable {
    case signInNeeded, notFound, rateLimited, server(Int), rejected(Int, String)
    /// Gmail turned it away for now and did nothing. Only for requests that mustn't simply be repeated, because what was checked before them may have changed.
    case again(limited: Bool)
}

public protocol TokenSource: Sendable { func accessToken(forceRefresh: Bool) async throws -> String }

/// Google allows 6,000 units a minute. The agents' Gmail skill shares it, so stay at 4,800 on average.
public actor RateLimiter {
    private let perSecond: Double, burst: Double, ceiling: Double, window: Double
    private var available: Double, last = ContinuousClock.now, spent: [(at: ContinuousClock.Instant, units: Double)] = []
    public init(perMinute: Double = 4800, burst: Double = 900, ceiling: Double = 5700, window: Double = 60) { perSecond = perMinute / 60; self.burst = burst; available = burst; self.ceiling = ceiling; self.window = window }
    /// Work Alex is waiting for goes ahead of background work, which pays it back. Only the ceiling for any one minute holds it up.
    public func take(_ units: Double, urgent: Bool) async throws {
        refill()
        while !urgent && available < units {
            try await Task.sleep(for: .seconds(max(0.05, (units - available) / perSecond)))
            refill()
        }
        while true {
            let start = ContinuousClock.now.advanced(by: .seconds(-window)); spent.removeAll { $0.at < start }
            guard let oldest = spent.first, spent.reduce(0, { $0 + $1.units }) + units > ceiling else { break }
            try await Task.sleep(for: max(.milliseconds(20), start.duration(to: oldest.at)))
        }
        spent.append((.now, units)); available -= units
    }
    private func refill() {
        let now = ContinuousClock.now, d = last.duration(to: now); last = now
        available = min(burst, available + (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * perSecond)
    }
}

public final class GmailClient: Sendable {
    let transport: any Transport, tokens: any TokenSource, limiter: RateLimiter, retryDelay: Double
    /// How old a look at Gmail may be, in seconds, when something depends on it.
    let fresh: Double
    private let base = "https://gmail.googleapis.com/gmail/v1/users/me/"
    public init(transport: any Transport, tokens: any TokenSource, limiter: RateLimiter = RateLimiter(), retryDelay: Double = 1, fresh: Double = 10) {
        self.transport = transport; self.tokens = tokens; self.limiter = limiter; self.retryDelay = retryDelay; self.fresh = fresh }

    public func profile() async throws -> GProfile { try await get("profile", units: 5, urgent: true) }
    public func labels() async throws -> [GLabel] { (try await get("labels", units: 5, urgent: true) as GLabelList).labels ?? [] }
    /// Gmail refuses a second label with the same name, so trying twice can't make two.
    func makeLabel(_ name: String) async throws { _ = try await request("POST", "labels", [], body: JSONEncoder().encode(["name": name, "labelListVisibility": "labelShow", "messageListVisibility": "show"]), units: 5, urgent: true, again: true) }
    public func list(query: String? = nil, label: String? = nil, pageToken: String? = nil, max: Int = 500, spamTrash: Bool = false, urgent: Bool = false) async throws -> GMessageList {
        var q = [URLQueryItem(name: "maxResults", value: String(max))]
        if let query, !query.isEmpty { q.append(.init(name: "q", value: query)) }
        if let label { q.append(.init(name: "labelIds", value: label)) }
        if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
        if spamTrash { q.append(.init(name: "includeSpamTrash", value: "true")) }
        return try await get("messages", q, units: 5, urgent: urgent)
    }
    public func message(_ id: String, urgent: Bool = false) async throws -> GMessage {
        var m: GMessage = try await get("messages/\(id)", [.init(name: "format", value: "full")], units: 60, urgent: urgent)
        if let p = m.payload { m.payload = try await filled(p, message: id) }
        return m
    }
    /// Gmail may hand over long text as a separate download. Without it the message would look empty.
    private func filled(_ p: GPart, message: String) async throws -> GPart {
        var p = p
        if let parts = p.parts, !parts.isEmpty { var out: [GPart] = []; for x in parts { out.append(try await filled(x, message: message)) }; p.parts = out; return p }
        if MessageParser.isBody(p), p.body?.data?.isEmpty != false, let a = p.body?.attachmentId { p.body?.data = try await attachment(message: message, id: a).base64URL }
        return p
    }
    public func history(since: String, pageToken: String? = nil) async throws -> GHistoryList {
        var q = [URLQueryItem(name: "startHistoryId", value: since), .init(name: "maxResults", value: "500")]
        if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
        return try await get("history", q, units: 2, urgent: true)
    }
    public func attachment(message: String, id: String) async throws -> Data {
        if id.hasPrefix(MessageParser.inMessage) {
            let want = String(id.dropFirst(MessageParser.inMessage.count))
            func find(_ p: GPart) -> GPart? { p.partId == want && p.parts?.isEmpty != false ? p : p.parts?.lazy.compactMap(find).first }
            let m: GMessage = try await get("messages/\(message)", [.init(name: "format", value: "full")], units: 60, urgent: true)
            guard let d = m.payload.flatMap(find)?.body?.data.flatMap({ Data(base64URL: $0) }) else { throw GmailError.notFound }
            return d
        }
        let b: GBody = try await get("messages/\(message)/attachments/\(id)", units: 20, urgent: true)
        guard let d = b.data.flatMap({ Data(base64URL: $0) }) else { throw GmailError.notFound }
        return d
    }
    public func modify(_ m: GBatchModify) async throws {
        _ = try await request("POST", "messages/batchModify", [], body: JSONEncoder().encode(m), units: 50, urgent: true, again: true) }

    func get<T: Decodable>(_ path: String, _ q: [URLQueryItem] = [], units: Double, urgent: Bool = false, again: Bool = true) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request("GET", path, q, body: nil, units: units, urgent: urgent, again: again))
    }

    /// `again` says whether doing it twice is harmless. Creating or sending a message is not: after a server error, Gmail may already have done it.
    /// Nor is repeating a look that something else depends on. That starts over with all of it.
    /// Waits its turn and renews the sign-in now, so that neither comes between a check and the request that depends on it.
    func ready(_ units: Double) async throws { try await limiter.take(units, urgent: true); _ = try await tokens.accessToken(forceRefresh: false) }
    func pause(_ attempt: Int) async throws { try await Task.sleep(for: .seconds(retryDelay * pow(2, Double(attempt)) * Double.random(in: 0.7...1.3))) }
    func request(_ method: String, _ path: String, _ q: [URLQueryItem], body: Data?, units: Double, urgent: Bool, again: Bool, by: ContinuousClock.Instant? = nil) async throws -> Data {
        var comps = URLComponents(string: base + path)!
        if !q.isEmpty { comps.queryItems = q; comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") }
        var refreshed = false, attempt = 0
        while true {
            if units > 0 { try await limiter.take(units, urgent: urgent) }
            var r = URLRequest(url: comps.url!)
            r.httpMethod = method; r.httpBody = body
            r.setValue("Bearer " + (try await tokens.accessToken(forceRefresh: false)), forHTTPHeaderField: "Authorization")
            if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            // Renewing the sign-in can take a while. After `by`, what this request depends on has to be looked at again.
            if let by, .now > by { throw GmailError.again(limited: true) }
            let (d, resp) = try await transport.send(r)
            switch resp.statusCode {
            case 200..<300: return d
            case 401:
                if refreshed { throw GmailError.signInNeeded }
                refreshed = true; _ = try await tokens.accessToken(forceRefresh: true); if !again { throw GmailError.again(limited: false) }; continue
            case 404: throw GmailError.notFound
            case 403, 429, 500...599:
                let text = String(decoding: d.prefix(2000), as: UTF8.self)
                let limited = resp.statusCode == 429 || (resp.statusCode == 403 && text.range(of: "rate ?limit|quota", options: [.regularExpression, .caseInsensitive]) != nil)
                if resp.statusCode == 403 && !limited { throw GmailError.rejected(403, reason(d)) }
                if !again { throw limited || method == "GET" ? GmailError.again(limited: true) : GmailError.server(resp.statusCode) }
                attempt += 1
                if attempt > 4 { throw limited ? GmailError.rateLimited : GmailError.server(resp.statusCode) }
                try await pause(attempt)
            default: throw GmailError.rejected(resp.statusCode, reason(d))
            }
        }
    }
    private func reason(_ d: Data) -> String {
        struct E: Decodable { struct I: Decodable { var status: String? }; var error: I }
        return (try? JSONDecoder().decode(E.self, from: d))?.error.status ?? "unknown"
    }
}
