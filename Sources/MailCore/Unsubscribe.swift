import Foundation

/// The ways out of the mailing list an email came from. The sender names them in headers made for this (RFC 2369 and RFC 8058), never in the text.
public struct ListExit: Sendable, Equatable {
    /// Takes one request and nothing else. Only set if the sender says so.
    public var ask: URL?
    /// Opens in the browser.
    public var page: URL?
    /// A `mailto:` link that can be used.
    public var mail: String?
    /// Which list this is. One sender can have several.
    public var list: String

    public init?(_ h: [String: String], from: String) {
        guard let raw = h["List-Unsubscribe"].map(MessageParser.decodeWords) else { return nil }
        let links = Self.links(raw), web = links.filter { ["http", "https"].contains(Self.scheme($0)) }.compactMap { URL(string: $0) }.filter { !($0.host() ?? "").isEmpty }
        // Some senders write other things here. Only these exact words promise that one request is enough.
        let promised = h["List-Unsubscribe-Post"]?.filter { !$0.isWhitespace }.lowercased() == "list-unsubscribe=one-click"
        ask = promised ? web.first { $0.scheme?.lowercased() == "https" } : nil; page = ask ?? web.first
        mail = links.first { MailLink($0).map { !$0.to.isEmpty } ?? false }
        guard page != nil || mail != nil else { return nil }
        let id = h["List-Id"] ?? ""; list = from.lowercased() + "\n" + (Self.links(id, bare: false).last ?? id).trimmingCharacters(in: .whitespaces).lowercased()
    }
    private static func scheme(_ s: String) -> String { s.prefix { $0 != ":" }.lowercased() }
    /// Each address stands in angle brackets. A few senders leave those out. One cut short has no closing bracket and doesn't count.
    private static func links(_ s: String, bare: Bool = true) -> [String] {
        func whole(_ x: some StringProtocol) -> String { String(x).filter { !$0.isWhitespace } }   // a long header is folded over several lines
        if s.contains("<") { return s.matches(of: /<([^<>]*)>/).map { whole($0.1) } }
        return bare ? s.split(separator: /,\s*(?=(?i:https?:|mailto:))/).map { whole($0) } : []
    }

    /// Asks to be taken off the list and returns the server's answer. It carries no cookies and says nothing about Alex beyond what the sender put in the address.
    /// A redirect isn't followed: senders aren't allowed to use one here, and it could lead into Alex's own network.
    public static func post(_ u: URL) async throws -> Int {
        var r = URLRequest(url: u); r.httpMethod = "POST"; r.httpBody = Data("List-Unsubscribe=One-Click".utf8); r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (page, answer) = try await session.bytes(for: r, delegate: Stay()); page.task.cancel()   // only the status matters
        guard let h = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }; return h.statusCode
    }
    private static let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.timeoutIntervalForRequest = 30; c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]; return URLSession(configuration: c) }()
    private final class Stay: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest) async -> URLRequest? { nil }
    }
}

extension Store {
    static let leftTable = """
    CREATE TABLE IF NOT EXISTS left_lists(account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, list TEXT NOT NULL, at INTEGER NOT NULL, PRIMARY KEY(account,list));
    """
    /// When the sender last confirmed that Alex is off this list.
    public func left(_ a: String, _ list: String) -> Date? { (try? read { try $0.rows("SELECT at FROM left_lists WHERE account=? AND list=?", [a, list]) { Date(timeIntervalSince1970: Double($0.int(0))) } })?.first }
    public func leave(_ a: String, _ list: String, at d: Date = Date()) throws { try w.transaction { try w.run("INSERT OR REPLACE INTO left_lists VALUES(?,?,?)", [a, list, Int64(d.timeIntervalSince1970)]) } }
}
