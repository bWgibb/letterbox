import CryptoKit
import Foundation
import Network
import Security

public struct OAuthClient: Codable, Sendable {
    public var id: String, secret: String
    /// Reads the client file Google gives out for desktop apps.
    public static func load(_ url: URL) throws -> OAuthClient {
        struct Inner: Decodable { var client_id: String; var client_secret: String }
        let all = try JSONDecoder().decode([String: Inner].self, from: Data(contentsOf: url))
        guard let c = all["installed"] ?? all["web"] else { throw CocoaError(.fileReadCorruptFile) }
        return OAuthClient(id: c.client_id, secret: c.client_secret)
    }
}
public struct Credential: Codable, Sendable { public var client: OAuthClient; public var refreshToken: String }

public enum Keychain {
    static let service = "io.github.bwgibb.letterbox"
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }
    public static func save(_ c: Credential, account: String) throws {
        SecItemDelete(query(account) as CFDictionary)
        var q = query(account); q[kSecValueData as String] = try JSONEncoder().encode(c)
        let s = SecItemAdd(q as CFDictionary, nil)
        if s != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(s)) }
    }
    public static func load(account: String) -> Credential? {
        var q = query(account); q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Credential.self, from: d)
    }
    public static func delete(account: String) { SecItemDelete(query(account) as CFDictionary) }
}

struct TokenReply: Decodable { var access_token: String; var expires_in: Double; var refresh_token: String? }

func tokenRequest(_ transport: any Transport, _ fields: [String: String]) async throws -> TokenReply {
    var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
    r.httpMethod = "POST"; r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
    r.httpBody = Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok)!)" }.joined(separator: "&").utf8)
    let (d, resp) = try await transport.send(r)
    if resp.statusCode == 400 || resp.statusCode == 401 { throw GmailError.signInNeeded }
    guard resp.statusCode == 200 else { throw GmailError.server(resp.statusCode) }
    return try JSONDecoder().decode(TokenReply.self, from: d)
}

public actor GoogleTokens: TokenSource {
    private let credential: Credential, transport: any Transport
    private var token = "", expires = Date.distantPast, running: Task<TokenReply, Error>?
    public init(credential: Credential, transport: any Transport) { self.credential = credential; self.transport = transport }
    public func accessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, expires > Date().addingTimeInterval(60) { return token }
        let c = credential, t = transport
        let task = running ?? Task { try await tokenRequest(t, ["client_id": c.client.id, "client_secret": c.client.secret, "refresh_token": c.refreshToken, "grant_type": "refresh_token"]) }
        running = task
        defer { running = nil }
        let r = try await task.value
        token = r.access_token; expires = Date().addingTimeInterval(r.expires_in)
        return token
    }
}

/// Browser sign-in that comes back to a one-time address on this Mac.
public enum SignIn {
    static func random() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL }

    public static func run(client: OAuthClient, hint: String, transport: any Transport, open: @escaping @Sendable (URL) -> Void) async throws -> (Credential, String) {
        let verifier = random(), state = random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        defer { listener.cancel() }
        let replies = AsyncStream<String> { cont in
            listener.newConnectionHandler = { c in
                c.start(queue: .global())
                c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { d, _, _, _ in
                    let line = String(decoding: d ?? Data(), as: UTF8.self).split(separator: "\r\n").first.map(String.init) ?? ""
                    let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let good = path.hasPrefix("/?")
                    let page = "<meta charset=utf-8><body style='font:16px system-ui;padding:3em'>" + (good ? "You can close this tab and go back to the app." : "")
                    c.send(content: Data("HTTP/1.1 \(good ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)".utf8), completion: .contentProcessed { _ in c.cancel() })
                    if good { cont.yield(path) }
                }
            }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { k in
            let once = Once()
            listener.stateUpdateHandler = { s in
                switch s {
                case .ready: if once.first() { k.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let e): if once.first() { k.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: .global())
        }
        let redirect = "http://127.0.0.1:\(port)/"
        var u = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        u.queryItems = ["client_id": client.id, "redirect_uri": redirect, "response_type": "code", "scope": "https://www.googleapis.com/auth/gmail.modify",
                        "access_type": "offline", "prompt": "consent", "login_hint": hint, "state": state, "code_challenge": challenge, "code_challenge_method": "S256"].map { URLQueryItem(name: $0.key, value: $0.value) }
        open(u.url!)
        let path: String? = try await withThrowingTaskGroup(of: String?.self) { g in
            g.addTask { for await p in replies where URLComponents(string: p)?.queryItems?.first(where: { $0.name == "state" })?.value == state { return p }; return nil }
            g.addTask { try await Task.sleep(for: .seconds(300)); return nil }
            defer { g.cancelAll() }
            return try await g.next() ?? nil
        }
        guard let code = path.flatMap({ URLComponents(string: $0)?.queryItems?.first { $0.name == "code" }?.value }) else { throw GmailError.signInNeeded }
        let r = try await tokenRequest(transport, ["client_id": client.id, "client_secret": client.secret, "code": code, "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code"])
        guard let refresh = r.refresh_token else { throw GmailError.signInNeeded }
        let cred = Credential(client: client, refreshToken: refresh)
        let who = try await GmailClient(transport: transport, tokens: GoogleTokens(credential: cred, transport: transport)).profile().emailAddress
        return (cred, who)
    }
}
final class Once: @unchecked Sendable { private let l = NSLock(); private var done = false
    func first() -> Bool { l.withLock { if done { return false }; done = true; return true } } }
