import Foundation

public struct AccountInfo: Codable, Sendable { public var email: String, name: String, client: String
    public init(email: String, name: String, client: String) { self.email = email; self.name = name; self.client = client } }

/// Everything that depends on whose app this is. `config.example.json` shows each setting. All are optional.
/// The tests never read a file, so they run on the defaults below.
public struct Config: Decodable, Sendable {
    public struct Labels: Decodable, Sendable {
        /// Gmail labels that agents set. The part after the last / is what the app shows.
        public var needsUser = "Agents/Needs Me", working = "Agents/Working", ready = "Ready to archive"
        enum Key: String, CodingKey { case needsUser, working, ready }
        public init() {}
        public init(from d: any Decoder) throws { let c = try d.container(keyedBy: Key.self)
            needsUser = try c.decodeIfPresent(String.self, forKey: .needsUser) ?? needsUser; working = try c.decodeIfPresent(String.self, forKey: .working) ?? working; ready = try c.decodeIfPresent(String.self, forKey: .ready) ?? ready }
    }
    public var accounts: [AccountInfo] = [], labels = Labels()
    /// More addresses of the user's own, besides the accounts and what Gmail lets them send from.
    public var ownAddresses: [String] = []
    /// What agents and summaries call the person whose mail this is, and what the app calls the machine that runs Send Later.
    public var user = "the user", serverName = "the server"
    /// The Send Later service. Without it there's no Send Later, and no Gmail token leaves for anywhere but Google.
    public var sendLater: URL?
    /// A web page that passes links on to this app, told when one has opened.
    public var linkPage: URL?
    /// Whether summaries start switched on. They send long threads to Anthropic, so it takes a yes.
    public var summaries = false

    enum Key: String, CodingKey { case accounts, labels, ownAddresses, user, serverName, sendLater, linkPage, summaries }
    public init() {}
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: Key.self)
        accounts = try c.decodeIfPresent([AccountInfo].self, forKey: .accounts) ?? accounts; labels = try c.decodeIfPresent(Labels.self, forKey: .labels) ?? labels
        ownAddresses = try c.decodeIfPresent([String].self, forKey: .ownAddresses) ?? ownAddresses
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? user; serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? serverName
        sendLater = try c.decodeIfPresent(URL.self, forKey: .sendLater); linkPage = try c.decodeIfPresent(URL.self, forKey: .linkPage)
        summaries = try c.decodeIfPresent(Bool.self, forKey: .summaries) ?? summaries
    }
    /// What's wrong with a file that can be read, in words.
    public struct Wrong: Error, CustomStringConvertible { public var description: String }
    /// Refuses what would later act on the wrong account, or send a Gmail token somewhere unsafe.
    mutating func check() throws {
        var seen = Set<String>()
        for a in accounts {
            guard a.email.contains("@"), !a.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Wrong(description: "Each account needs an address and a name.") }
            for n in Set([a.email.lowercased(), a.name.lowercased()]) where !seen.insert(n).inserted { throw Wrong(description: "Two accounts are called \(n). Each address and name can be used once.") }
        }
        let l = [labels.needsUser, labels.working, labels.ready].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard !l.contains(""), Set(l).count == 3 else { throw Wrong(description: "The three labels need different names.") }
        if let u = sendLater {
            guard var p = URLComponents(url: u, resolvingAgainstBaseURL: false), p.scheme?.lowercased() == "https", p.host?.isEmpty == false, p.user == nil, p.password == nil, p.query == nil, p.fragment == nil else { throw Wrong(description: "sendLater has to be a plain https address, because the app sends it your Gmail token.") }
            while p.path.hasSuffix("/") { p.path.removeLast() }; sendLater = p.url
        }
    }
    /// Set once, before anything else runs.
    nonisolated(unsafe) public static var shared = Config()
    /// The first of these files that exists. One that can't be read is an error, so the app never quietly forgets an account.
    public static func read(_ files: [URL?]) throws -> Config {
        guard let f = files.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return Config() }
        var c = try JSONDecoder().decode(Config.self, from: Data(contentsOf: f)); try c.check(); return c
    }
}

/// Those names in a sentence. The ones with a capital begin one.
public enum Say {
    public static var user: String { Config.shared.user }
    public static var User: String { start(user) }
    public static var host: String { Config.shared.serverName }
    public static var Host: String { start(host) }
    private static func start(_ s: String) -> String { s.hasPrefix("the ") ? "T" + s.dropFirst() : s }
}
