import Foundation
import UniformTypeIdentifiers

/// Someone Alex has written to.
public struct Person: Sendable, Equatable {
    public var name: String, email: String
    /// How often and how lately Alex wrote to them, by the account he used.
    var weight: [String: Double]
    /// Everything a search may start with, best first: the name, the address, then the company.
    let names: [String], mail: [String], place: [String]
    init(name: String, email: String, weight: [String: Double]) {
        self.name = name; self.email = email; self.weight = weight
        let e = Suggest.fold(email), local = String(e.prefix { $0 != "@" }), domain = String(e.dropFirst(local.count + 1)), parts = { (s: String) in s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        names = parts(Suggest.fold(name)); mail = [e] + parts(local); place = [domain] + domain.split(separator: ".").dropLast().map(String.init)
    }
    public var address: Address { Address(name: name, email: email) }
}
extension Address {
    /// As it would be typed into a To field, so reading it back gives the same person.
    public var typed: String {
        let n = name.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: ""), plain = n.range(of: #"^[\p{L}\p{N} '-]+$"#, options: .regularExpression) != nil
        return n.isEmpty ? email : (plain ? n : "\"\(n)\"") + " <\(email)>"
    }
}

extension Address {
    /// What a stored To, Cc or Bcc line says, ready to change. A name may hold a comma or an address, so it's taken apart first and never read as more people.
    public static func field(_ header: String) -> String { let a = MessageParser.addresses(header); return Outgoing.clear(header, a) ? a.map(\.typed).joined(separator: ", ") : header }
}

/// Finds people as Alex types in To, Cc or Bcc.
public enum Suggest {
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased() }
    /// The entry the cursor is in, between commas that aren't inside a quoted name. Positions count the way text fields do.
    public static func entry(_ s: String, at cursor: Int) -> (range: NSRange, typed: String) {
        let u = Array(s.utf16), c = max(0, min(cursor, u.count)); var start = 0, quoted = false, i = 0
        while i < c { if u[i] == 34 { quoted.toggle() } else if u[i] == 44 || u[i] == 59, !quoted { start = i + 1 }; i += 1 }
        var end = c; while end < u.count { if u[end] == 34 { quoted.toggle() } else if u[end] == 44 || u[end] == 59, !quoted { break }; end += 1 }
        while start < c, u[start] == 32 { start += 1 }
        return (NSRange(location: start, length: end - start), String(decoding: u[start..<c], as: UTF16.self))
    }
    public static func whole(_ s: String) -> Bool { Outgoing.clear(s, [Address(name: "", email: s)]) }
    /// Every word typed has to start a word of the name, the address or the company. People already on the message are left out.
    public static func find(_ typed: String, in people: [Person], account: String, without: Set<String> = [], limit: Int = 6) -> [Person] {
        let q = fold(typed.replacingOccurrences(of: "\"", with: "")).trimmingCharacters(in: .whitespaces), words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, !q.contains("<") else { return [] }
        var hits: [(Person, Double)] = []
        for p in people where !without.contains(p.email.lowercased()) {
            var worth = 1.0, all = true
            for w in words {
                if p.names.contains(where: { $0.hasPrefix(w) }) || p.mail.contains(where: { $0.hasPrefix(w) }) { continue }
                // A company name matches everyone who works there, so it counts for less.
                if p.place.contains(where: { $0.hasPrefix(w) }) { worth *= 0.2 } else { all = false; break }
            }
            guard all else { continue }
            let here = p.weight[account] ?? 0, others = p.weight.values.reduce(0, +) - here
            hits.append((p, worth * (here + others * 0.3)))
        }
        return hits.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.email < $1.0.email }.prefix(limit).map(\.0)
    }
}
extension Store {
    /// Everyone in To, Cc or Bcc of mail Alex sent. A message counts half as much after two months.
    public func people(now: Date = Date()) -> [Person] {
        let sent = (try? read { try $0.rows("SELECT m.account,m.date,m.rcpt,m.cc,m.bcc FROM messages m JOIN message_labels l ON l.message=m.pk AND l.label='SENT' ORDER BY m.date DESC") { ($0.text(0), $0.int(1), [$0.text(2), $0.text(3), $0.text(4)]) } }) ?? []
        var found: [String: (name: String, email: String, weight: [String: Double])] = [:], order: [String] = []
        for (a, date, lists) in sent {
            let w = pow(0.5, max(0, now.timeIntervalSince1970 - Double(date) / 1000) / (60 * 86400))
            for x in lists.flatMap({ $0 == "[]" ? [] : Self.un($0, [Address]()) }) where Suggest.whole(x.email) {
                let k = x.email.lowercased(), name = x.name.contains("@") ? "" : x.name
                if found[k] == nil { found[k] = (name, x.email, [:]); order.append(k) } else if found[k]!.name.isEmpty { found[k]!.name = name }
                found[k]!.weight[a, default: 0] += w
            }
        }
        return order.map { let f = found[$0]!; return Person(name: f.name, email: f.email, weight: f.weight) }
    }
}

extension Carried {
    /// Gmail's own limit for the files on one message.
    public static let limit = 25_000_000
    /// The end of the ID of a picture Alex put in the text here.
    static let ours = "@pic.letterbox"
    /// A file as a part of a message.
    public static func part(_ d: Data, name: String) -> Data {
        let t = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? ""
        // A message or a set of parts may not be packed the way other files are, so it goes as a plain file. macOS calls every .bin file "macbinary", which it isn't.
        let type = t.isEmpty || t == "application/macbinary" || t.hasPrefix("message/") || t.hasPrefix("multipart/") ? "application/octet-stream" : t
        return build(d, type, name, "attachment", "")
    }
    /// A picture shown in the text, and the ID the text uses for it.
    public static func picture(_ d: Data, type: String, name: String) -> (part: Data, id: String) {
        let id = UUID().uuidString.lowercased() + ours; return (build(d, type, name, "inline", "Content-ID: <\(id)>\r\nX-Attachment-Id: \(id)\r\n"), id) }
    private static func build(_ d: Data, _ type: String, _ name: String, _ how: String, _ more: String) -> Data {
        // The Mac may store an accent as a separate character, which other systems show apart from its letter.
        let n = MessageBuilder.encoded(name.precomposedStringWithCanonicalMapping).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return Data("Content-Type: \(type); name=\"\(n)\"\r\nContent-Disposition: \(how); filename=\"\(n)\"\r\n\(more)Content-Transfer-Encoding: base64\r\n\r\n\(MessageBuilder.wrapped(d))".utf8)
    }
    /// The size of the file itself, without its headers or the third that mail adds to carry it.
    public static func size(_ part: Data) -> Int {
        let n = part.count - Mime.start(part); guard n > 0, Mime.head(part).header("Content-Transfer-Encoding")?.lowercased() == "base64" else { return max(0, n) }
        // Lines of 76 characters and a line end, with up to two = signs last.
        let chars = n - n / 78 * 2; return chars / 4 * 3 - part.suffix(4).filter { $0 == 61 }.count
    }
    /// What goes along with this text.
    public func size(in html: String) -> Int { (used(in: html) + files).reduce(0) { $0 + Self.size($1) } }
    /// Only the pictures the text still shows. One that Alex took out can't go along unseen, whichever app put it in.
    func used(in html: String) -> [Data] { let ids = PageImages.ids(html); return ids.isEmpty ? [] : inline.filter { Mime.head($0).isShown(ids) } }
    public func picture(_ id: String) -> (Data, String)? { inline.first { let h = Mime.head($0); return h.contentID == id && h.type.hasPrefix("image/") }.map { let m = Mime($0); return (m.decoded, m.type) } }
}
/// What Alex types as a link, as a full address. Nil if it can't be one.
public func linkAddress(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines); if t.isEmpty || t.contains(where: \.isWhitespace) { return nil }
    if Suggest.whole(t) { return "mailto:" + t }
    let full = t.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:(?!\d)"#, options: .regularExpression) == nil ? "https://" + t : t
    guard let u = URL(string: full), let k = u.scheme?.lowercased() else { return nil }
    if k == "mailto" { return Suggest.whole(String(full.dropFirst(7).prefix { $0 != "?" })) ? full : nil }
    return ["http", "https"].contains(k) && (u.host() ?? "").range(of: #"^[^.]+(\.[^.]+)+$|^localhost$"#, options: .regularExpression) != nil ? full : nil
}
/// What a `mailto:` link asks for. Any web page or email can offer one, so only what shows in the window is taken: no Bcc, files or other headers.
public struct MailLink: Sendable, Equatable {
    public var to: [String] = [], cc: [String] = [], subject = "", body = "", hidden: [String] = []
    /// Whether this is an email link at all, even one that can't be used.
    public static func matches(_ s: String) -> Bool { s.prefix(7).lowercased() == "mailto:" }
    public static let tooLong = "That email link is too long to open"
    public init?(_ s: String) {
        guard s.count < 100_000, Self.matches(s) else { return nil }
        let rest = s.dropFirst(7).prefix { $0 != "#" }, cut = rest.firstIndex(of: "?") ?? rest.endIndex
        // Addresses alone, never a name, because the link could give a familiar name to a stranger's address.
        func people(_ v: Substring, _ into: inout [String]) {
            for p in v.split(separator: ",") { if let a = String(p).removingPercentEncoding?.trimmingCharacters(in: .whitespaces), a.count < 255, Suggest.whole(a), !into.contains(where: { $0.lowercased() == a.lowercased() }), into.count < 50 { into.append(a) } }
        }
        /// Without characters that can't be seen or that turn text around. The joiners stay, because emoji and some scripts need them.
        func text(_ v: Substring, lines: Bool) -> String {
            let t = (String(v).removingPercentEncoding ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
            return String(String.UnicodeScalarView(t.unicodeScalars.compactMap { c -> Unicode.Scalar? in
                if c == "\n" || c == "\t" { return lines ? c : " " }
                return [.control, .format].contains(c.properties.generalCategory) && ![0x200C, 0x200D].contains(c.value) ? nil : c }))
        }
        people(rest[..<cut], &to)
        for f in rest[cut...].dropFirst().replacingOccurrences(of: "&amp;", with: "&").split(separator: "&") {
            let i = f.firstIndex(of: "=") ?? f.endIndex, v = f[i...].dropFirst()
            switch f[..<i].lowercased() {
            case "to": people(v, &to); case "cc": people(v, &cc); case "bcc": people(v, &hidden)
            case "subject": subject = String(text(v, lines: false).prefix(500)); case "body": body = String(text(v, lines: true).prefix(50_000))
            default: break }
        }
    }
}
