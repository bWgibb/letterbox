import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A raw message or one part of it. Nothing is thrown away, so a part can be carried into another message untouched.
public struct Mime: Sendable {
    public struct Line: Sendable { public var name: String, value: String, raw: [UInt8] }
    public var head: [Line], body: [UInt8], parts: [Mime], raw: [UInt8]

    public init(_ d: Data) { self.init([UInt8](d)) }
    /// Only the headers of a part, so a large file isn't read through just for its name.
    static func head(_ d: Data) -> Mime { Mime(Data(d.prefix(start(d)))) }
    /// Where a part's contents begin.
    static func start(_ d: Data) -> Int { [Data("\r\n\r\n".utf8), Data("\n\n".utf8)].compactMap { d.range(of: $0)?.upperBound }.min().map { $0 - d.startIndex } ?? d.count }
    init(_ b: [UInt8], depth: Int = 0) {
        raw = b; head = []; parts = []
        var i = 0, start = 0
        // Header lines, with their continuation lines, up to the first empty one.
        while i < b.count {
            start = i
            while i < b.count, b[i] != 10 { i += 1 }
            i = min(i + 1, b.count)
            let line = Array(b[start..<i]), text = line.filter { $0 != 13 && $0 != 10 }
            if text.isEmpty { break }
            if text[0] == 32 || text[0] == 9, !head.isEmpty { head[head.count - 1].raw += line; head[head.count - 1].value += Mime.words(text) }
            else { let c = text.firstIndex(of: 58) ?? text.count; head.append(Line(name: Mime.words(Array(text[..<c])).trimmingCharacters(in: .whitespaces), value: c < text.count ? Mime.words(Array(text[(c + 1)...])) : "", raw: line)) }
        }
        for k in head.indices { head[k].value = head[k].value.trimmingCharacters(in: .whitespaces) }
        body = Array(b[i...])
        if type.hasPrefix("multipart/"), depth < 20, let mark = param("boundary"), !mark.isEmpty { parts = Mime.split(body, Array(("--" + mark).utf8)).map { Mime($0, depth: depth + 1) } }
    }
    private static func words(_ b: [UInt8]) -> String { String(bytes: b, encoding: .utf8) ?? String(bytes: b, encoding: .windowsCP1252) ?? String(decoding: b, as: UTF8.self) }
    private static func split(_ b: [UInt8], _ mark: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = [], from: Int?, i = 0
        while i < b.count {
            var e = i; while e < b.count, b[e] != 10 { e += 1 }
            if e - i >= mark.count, b[i..<(i + mark.count)].elementsEqual(mark) {
                let rest = b[(i + mark.count)..<e].filter { $0 != 13 && $0 != 32 && $0 != 9 }, last = rest.elementsEqual([45, 45])
                if rest.isEmpty || last {
                    if let f = from { var end = i; if end > f, b[end - 1] == 10 { end -= 1; if end > f, b[end - 1] == 13 { end -= 1 } }; out.append(Array(b[f..<max(f, end)])) }
                    from = last ? nil : min(e + 1, b.count)
                    if last { return out }
                }
            }
            i = e + 1
        }
        if let f = from, f < b.count { out.append(Array(b[f...])) }
        return out
    }

    public func all(_ name: String) -> [String] { head.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value) }
    public func header(_ name: String) -> String? { all(name).first }
    public var type: String { (header("Content-Type") ?? "text/plain").prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased() }
    public func param(_ p: String, of name: String = "Content-Type") -> String? {
        guard let v = header(name), let r = v.range(of: #";\s*"# + p + #"\s*=\s*("((?:[^"\\]|\\.)*)"|[^;\s]+)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let x = v[r].split(separator: "=", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
        return x.hasPrefix("\"") ? String(x.dropFirst().dropLast()).replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression) : x
    }
    public var name: String? { (param("filename", of: "Content-Disposition") ?? param("name")).map(MessageParser.decodeWords) ?? param(#"filename\*"#, of: "Content-Disposition").map { String($0.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false).last ?? "").removingPercentEncoding ?? $0 } }
    public var contentID: String? { header("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }
    public var isText: Bool { parts.isEmpty && ["text/plain", "text/html"].contains(type) && name == nil && header("Content-Disposition")?.lowercased().hasPrefix("attachment") != true }
    public var decoded: Data {
        switch header("Content-Transfer-Encoding")?.lowercased() {
        case "base64": return Data(base64Encoded: Data(body), options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable":
            var o: [UInt8] = [], i = 0
            while i < body.count {
                if body[i] == 61 {
                    if i + 2 < body.count, let v = UInt8(String(decoding: body[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) { o.append(v); i += 3; continue }
                    while i < body.count, body[i] != 10 { i += 1 }   // a line end that isn't part of the text
                    i += 1; continue
                }
                o.append(body[i]); i += 1
            }
            return Data(o)
        default: return Data(body) }
    }
    public var text: String { MessageParser.decode(decoded, contentType: header("Content-Type") ?? "") }
    /// Every part that isn't a container.
    public var leaves: [Mime] { parts.isEmpty ? [self] : parts.flatMap(\.leaves) }
    public var files: [Mime] { leaves.filter { !$0.isText } }
    public var html: Mime? { leaves.first { $0.isText && $0.type == "text/html" } }
    public var plain: Mime? { leaves.first { $0.isText && $0.type == "text/plain" } }
    /// The text an editor can show, in each format it's in. Only the formats in one "alternative" say the same thing.
    public var main: (html: Mime?, plain: Mime?) {
        if parts.isEmpty { if !isText { return (nil, nil) }; if type == "text/html" { return (self, nil) }; return (nil, self) }
        if type == "multipart/alternative" { return (html, plain) }
        var found: (html: Mime?, plain: Mime?) = (nil, nil)
        for p in parts { let m = p.main; if m.html != nil { return m }; if found.plain == nil { found = m } }
        return found
    }
    /// Text beside that, such as a second block or a mailing list's footer.
    public var more: [Mime] {
        let m = main; var known: [[UInt8]] = [m.html, m.plain].compactMap { $0?.raw }, out: [Mime] = []
        for p in leaves where p.isText {
            if let i = known.firstIndex(of: p.raw) { known.remove(at: i); continue }
            let words = p.type == "text/html" ? MessageParser.plain(html: p.text) : p.text
            if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(p) }
        }
        return out
    }
    /// A picture that this page shows. Anything else is a file, whatever ID it carries.
    func isShown(_ ids: Set<String>) -> Bool { contentID.map { PageImages.are(type, name ?? "") && PageImages.has(ids, $0) } ?? false }
}

/// Finds the pictures that come with a message and are shown in its text.
public enum PageImages {
    static func are(_ type: String, _ name: String) -> Bool { type.hasPrefix("image/") || (type == "application/octet-stream" && UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true) }
    static func has(_ ids: Set<String>, _ id: String) -> Bool { ids.contains(id) || ids.contains(id.removingPercentEncoding ?? id) }
    /// The IDs a page uses in its picture tags. A comment, or words that only look like a tag, don't count. With `backgrounds`, pictures behind the text do.
    static func ids(_ html: String, backgrounds: Bool = false) -> Set<String> {
        guard html.range(of: "cid:", options: .caseInsensitive) != nil else { return [] }
        let h = html.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression), ns = h as NSString; var out = Set<String>()
        let inTag = #"<[a-z](?:[^<>"']|"[^"]*"|'[^']*')*?[\s"']"#, value = #"\s*=\s*(?:"\s*cid:([^"]*)"|'\s*cid:([^']*)'|cid:([^\s>"']+))"#
        for p in [#"<img(?=[\s/])(?:[^<>"']|"[^"]*"|'[^']*')*?[\s"'/]src"# + value] + (backgrounds ? [inTag + "background" + value, #"url\(\s*(?:&quot;|["'])?\s*cid:([^"')&\s]+)"#] : []) {
            guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { continue }
            for m in re.matches(in: h, range: NSRange(location: 0, length: ns.length)) { for g in 1..<m.numberOfRanges where m.range(at: g).location != NSNotFound {
                let i = MessageParser.unescape(ns.substring(with: m.range(at: g))).trimmingCharacters(in: .whitespaces); out.insert(i); out.insert(i.removingPercentEncoding ?? i) } }
        }
        return out
    }
    /// The Gmail connector carries a quote's pictures along, but leaves the quote pointing at Gmail's own web page, which only Alex can open. Nothing shows them then, so they'd go as loose files.
    /// This is the draft's text pointing at the pictures it carries, or nil if there's nothing to mend. `parts` lists the parts of a stored message.
    /// A link names the message it quotes and the part's place in it. Unless that part's ID and size are those of exactly one picture here, the link stays as it is.
    public static func mended(_ m: Mime, parts: (String) -> [Attachment]) -> String? {
        guard let html = m.main.html?.text, html.contains("mail.google.com/mail/"), html.contains("attid=") else { return nil }
        let have = Dictionary(grouping: m.files.filter { $0.contentID != nil && are($0.type, $0.name ?? "") }) { $0.contentID! }; if have.isEmpty { return nil }
        // A comment is matched whole and passed over.
        guard let re = try? NSRegularExpression(pattern: #"<!--[\s\S]*?-->|<img(?=[\s/])(?:[^<>"']|"[^"]*"|'[^']*')*?[\s"'/]src\s*=\s*("[^"]*"|'[^']*'|[^\s>"']+)"#, options: .caseInsensitive) else { return nil }
        var known: [String: [Attachment]] = [:]; let ns = html as NSString, out = NSMutableString(string: html)
        for r in re.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed() where r.range(at: 1).location != NSNotFound {
            let link = MessageParser.unescape(ns.substring(with: r.range(at: 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
            guard let u = URLComponents(string: link), u.scheme == "https", u.host == "mail.google.com", u.path.hasPrefix("/mail/"), let q = u.queryItems,
                  let source = q.first(where: { $0.name == "th" })?.value, let place = q.first(where: { $0.name == "attid" })?.value else { continue }
            let all = known[source] ?? parts(source); known[source] = all
            guard let a = all.first(where: { "0." + $0.partId == place }), let id = a.contentId, let p = have[id], p.count == 1, p[0].decoded.count == a.size else { continue }
            out.replaceCharacters(in: r.range(at: 1), with: "\"cid:" + MessageParser.escape(id.replacingOccurrences(of: "%", with: "%25")) + "\"")
        }
        return out.isEqual(to: html) ? nil : out as String
    }
}

/// What a message will do once it's sent, read back from its exact bytes.
public struct Outgoing: Sendable, Equatable {
    public var from: [Address] = [], to: [Address] = [], cc: [Address] = [], bcc: [Address] = [], replyTo: [Address] = [], subject = ""
    public var files: [String] = []
    /// Blocks of text beside the main one. The editor shows only one.
    public var more = 0
    /// Reasons it can't be sent.
    public var problems: [String] = []
    /// Things to notice first. Alex can send anyway.
    public var notes: [String] = []
    /// What each problem and note is, in words that never change and hold nothing from the message. For agents.
    public var problemCodes: [String] = [], noteCodes: [String] = []
    private mutating func problem(_ code: String, _ s: String) { problems.append(s); problemCodes.append(code) }
    private mutating func note(_ code: String, _ s: String) { notes.append(s); noteCodes.append(code) }
    public var everyone: [Address] { to + cc + bcc }
    public static let went = "Another version of this already went", parted = "The draft this was made from was changed or removed somewhere else, so this is a separate one"

    /// `allowed` is the account's send-from addresses; `known` is everyone already in the conversation.
    public init(_ raw: Data, allowed: Set<String>, known: Set<String>? = nil) {
        let m = Mime(raw)
        func read(_ n: String) -> [Address] {
            let v = m.all(n)
            if v.count > 1 { problem("repeated_header", "It has more than one \(n) line") }
            guard let one = v.first, !one.isEmpty else { return [] }
            let a = MessageParser.addresses(one)
            if !Outgoing.clear(one, a) { problem("unclear_address", "The \(n) line isn't clear: \(String(one.prefix(120)))") }
            return a
        }
        from = read("From"); to = read("To"); cc = read("Cc"); bcc = read("Bcc"); replyTo = read("Reply-To"); _ = read("Sender")
        subject = MessageParser.decodeWords(m.header("Subject") ?? "")
        for h in m.head where h.value.unicodeScalars.contains(where: { $0.value < 32 && $0.value != 9 }) { problem("hidden_character", "The \(h.name) line contains a hidden character") }
        if m.all("Subject").count > 1 { problem("repeated_header", "It has more than one Subject line") }
        if everyone.isEmpty { problem("no_recipients", "There's nobody to send it to") }
        if from.count != 1 { problem("from_missing", "It needs exactly one From address") } else if !allowed.contains(from[0].email.lowercased()) { problem("from_not_allowed", "This account can't send from \(from[0].email)") }
        let shown = PageImages.ids(m.html?.text ?? ""); files = m.files.filter { !$0.isShown(shown) }.map { $0.name ?? ($0.type == "text/calendar" ? "invite.ics" : $0.type == "message/rfc822" ? "message.eml" : $0.type) }
        more = m.more.count
        if m.leaves.contains(where: { $0.type.hasPrefix("multipart/") }) { problem("unreadable_part", "Part of it can't be read") }
        switch m.header(MessageBuilder.earlier) { case "sent": note("another_version_sent", Outgoing.went); case "changed": note("changed_elsewhere", Outgoing.parted); default: break }
        if subject.trimmingCharacters(in: .whitespaces).isEmpty { note("no_subject", "There's no subject") }
        if files.isEmpty, Outgoing.own(m).range(of: #"\b(attached|attachments?|attaching|enclosed)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { note("mentions_attachment", "It mentions an attachment, but there isn't one") }
        if let known { let new = everyone.filter { !known.contains($0.email.lowercased()) && !allowed.contains($0.email.lowercased()) }; if !new.isEmpty { note("new_people", "New to this conversation: " + new.map(\.email).joined(separator: ", ")) } }
        if let f = from.first { let r = replyTo.map(\.email).filter { $0.caseInsensitiveCompare(f.email) != .orderedSame }; if !r.isEmpty { note("replies_elsewhere", "Replies will \(r.count < replyTo.count ? "also " : "")go to " + r.joined(separator: ", ")) } }
    }
    /// The sender's own words, without his signature or the quoted mail below them. A signature may talk about attachments in every email.
    private static func own(_ m: Mime) -> String {
        if let h = m.html?.text { return MessageParser.plain(html: h.range(of: #"<[^>]*class="?[^">]*gmail_(quote|signature)"#, options: [.regularExpression, .caseInsensitive]).map { String(h[..<$0.lowerBound]) } ?? h) }
        return (m.plain?.text ?? "").components(separatedBy: .newlines).prefix { !$0.hasPrefix(">") && $0.range(of: #"^On .+wrote:$"#, options: .regularExpression) == nil }.joined(separator: "\n")
    }
    /// Stricter than reading mail: one plain address per entry, and nothing that two programs could read differently.
    static func clear(_ raw: String, _ a: [Address]) -> Bool {
        let bare = raw.replacingOccurrences(of: #""(?:[^"\\]|\\.)*""#, with: "", options: .regularExpression)
        return !a.isEmpty && a.allSatisfy { $0.email.range(of: #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}$"#, options: .regularExpression) != nil }
            && !bare.contains("(") && !bare.contains(":") && !bare.contains(";") && bare.filter { $0 == "@" }.count == a.count && bare.filter { $0 == "<" }.count <= a.count
    }
}

public enum MessageBuilder {
    static let once = "X-Letterbox-Send", edit = "X-Letterbox-Edit", from = "X-Letterbox-Draft"
    /// Says which draft version a sent message came from, so it can't go again from another Mac or from the server. Recipients can read it, so it's only a hash. The service makes the same one.
    public static func mark(_ message: String) -> String { String(SHA256.hash(data: Data(message.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)) }
    /// Stays the same through every version of one message, on both Macs, and goes along when it's sent. So a copy in Sent shows that some version went, also one whose save never got an answer.
    public static let family = "X-Letterbox-Line"
    /// Only in drafts: what Alex has to hear before this one goes.
    static let earlier = "X-Letterbox-Earlier"
    static func boundary() -> String { "mm_" + UUID().uuidString.replacingOccurrences(of: "-", with: "") }
    private static func line(_ s: String) -> String { s.components(separatedBy: .controlCharacters).joined(separator: " ") }
    static func wrapped(_ d: Data) -> String { d.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) }
    /// RFC 2047, in pieces short enough for a header line.
    static func encoded(_ s: String) -> String {
        let s = line(s); if s.allSatisfy({ $0.isASCII }) && !s.contains("=?") { return s }
        var out: [String] = [], cur = ""
        for c in s { if cur.utf8.count + String(c).utf8.count > 42 { out.append(cur); cur = "" }; cur.append(c) }
        if !cur.isEmpty { out.append(cur) }
        return out.map { "=?UTF-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }.joined(separator: "\r\n ")
    }
    static func address(_ a: Address) -> String {
        let e = line(a.email); if a.name.isEmpty { return e }
        let n = line(a.name)
        return (n.allSatisfy { $0.isASCII } ? "\"" + n.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" : encoded(n)) + " <" + e + ">"
    }
    static func list(_ a: [Address]) -> String { a.map(address).joined(separator: ",\r\n ") }
    static func text(_ kind: String, _ s: String) -> [UInt8] {
        Array("Content-Type: text/\(kind); charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n\(wrapped(Data(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n").utf8)))".utf8) }
    static func join(_ kind: String, _ parts: [[UInt8]]) -> [UInt8] {
        let m = boundary(); var o = Array("Content-Type: multipart/\(kind); boundary=\"\(m)\"\r\n\r\n".utf8)
        for p in parts { o += Array("--\(m)\r\n".utf8) + p + [13, 10] }
        return o + Array("--\(m)--\r\n".utf8)
    }
    /// Headers for a body part, then the body. Carried parts go in exactly as they were.
    static func content(text t: String, html h: String, inline: [[UInt8]], files: [[UInt8]]) -> [UInt8] {
        var b = join("alternative", [text("plain", t), text("html", h)])
        if !inline.isEmpty { b = join("related", [b] + inline) }
        return files.isEmpty ? b : join("mixed", [b] + files)
    }
    /// Headers that say how the body is written down, so they're made again with it. Its language isn't one of those.
    public static func isBodyHeader(_ n: String) -> Bool { let n = n.lowercased(); return n.hasPrefix("content-") && n != "content-language" || n == "mime-version" }

    /// Plain text as HTML with the same lines and spaces.
    static func html(plain s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression).components(separatedBy: "\n").map { l in
            if l.trimmingCharacters(in: .whitespaces).isEmpty { return "<div><br></div>" }
            var t = MessageParser.escape(l).replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "  ", with: " &nbsp;")
            if t.hasPrefix(" ") { t = "&nbsp;" + t.dropFirst() }
            return "<div>" + t + "</div>"
        }.joined(separator: "\r\n")
    }
    /// Turns a stored draft into the message that goes out. The body stays byte for byte as it was,
    /// except that a draft with only plain text gains an HTML version, because Gmail breaks long plain lines.
    public static func outgoing(_ raw: Data, once id: String, version: String = "") -> Data {
        let m = Mime(raw), drop: Set<String> = ["received", "return-path", "date", "message-id", once.lowercased(), edit.lowercased(), from.lowercased(), earlier.lowercased()]
        let kept = m.head.filter { !drop.contains($0.name.lowercased()) }
        func lines(_ l: [Mime.Line]) -> [UInt8] { l.flatMap(\.raw) }
        let first = Array(("\(once): \(id)\r\n" + (version.isEmpty ? "" : "\(from): \(mark(version))\r\n")).utf8)
        if m.html == nil, let b = withHTML(m, top: true) { return Data(first + lines(kept.filter { !isBodyHeader($0.name) }) + Array("MIME-Version: 1.0\r\n".utf8) + b) }
        return Data(first + lines(kept) + [13, 10] + m.body)
    }
    /// The part with its first plain text replaced by both versions, or nil if it has none.
    private static func withHTML(_ m: Mime, top: Bool) -> [UInt8]? {
        if m.parts.isEmpty { return m.isText && m.type == "text/plain" ? join("alternative", [text("plain", m.text), text("html", html(plain: m.text))]) : nil }
        for (i, p) in m.parts.enumerated() { if let b = withHTML(p, top: false) { var all = m.parts.map(\.raw); all[i] = b; return join(String(m.type.dropFirst(10)), all) } }
        return nil
    }
}

/// A message Alex is writing. The quoted mail is kept apart from his own words.
public struct Letter: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case new, reply, all, forward, edit }
    public var id = UUID().uuidString, account: String, kind: Kind
    public var from: Address, to = "", cc = "", bcc = "", subject = ""
    public var html = "", text = "", quoteHTML = "", quoteText = ""
    /// Other headers to keep, such as In-Reply-To.
    public var headers: [[String]] = []
    public var thread: String?
    /// The Gmail draft it's saved as, and the version the app wrote last.
    public var draft: String?, version: String?
    /// A draft someone else wrote. It's replaced by Alex's own the first time he changes it.
    public var replaces: String?
    /// The last save got no answer, so Gmail may hold a version the app hasn't seen.
    public var unsure = false
    /// What that save held, so a draft an agent has changed since isn't taken for it, and when it was.
    var tried: String?, triedAt: Double?
    /// The same for every version of this message. See `MessageBuilder.family`.
    public var line: String?
    /// The draft this was made from was changed or removed by someone else, perhaps after they sent it.
    public var parted: Bool?
    /// Goes up when Alex adds or removes a file, so a save that was already under way isn't taken for the latest. Optional, because older builds didn't store it.
    public var filesChanged: Int?
    /// Alex went on with this message in another account. All that's left is to take its draft away here.
    var leaving: Bool?
    /// An earlier version of this has been sent, so this one is a message of its own.
    public var went: Bool?
    /// Alex deleted the draft it belongs to. The words stay until the app quits, so he can undo that.
    var binned: Bool?
    /// The version he deleted. A save that was under way may have made a newer one since, and Undo names this one.
    var binnedAs: String?
    /// The build of 2026-12-18 marked it as saved, and that build could be wrong.
    var doubt: Bool?
    var family: String { line ?? MessageBuilder.mark(id) }
    /// Gmail won't take it, and why.
    public var refused: String?
    public init(account: String, kind: Kind, from: Address) { self.account = account; self.kind = kind; self.from = from }

    /// Anything typed as a recipient that isn't one whole address, or that holds more than the address the app would use.
    public var unclear: [String] {
        [to, cc, bcc].flatMap(Letter.entries).compactMap { e in
            let a = MessageParser.addresses(e); guard a.count == 1, Outgoing.clear(a[0].email, [Address(name: "", email: a[0].email)]) else { return a.first { !Outgoing.clear($0.email, [$0]) }?.email ?? e }
            // Outside quotes there may be no second address, unless it's the same one again.
            let rest = e.replacingOccurrences(of: #""(?:[^"\\]|\\.)*""#, with: "", options: .regularExpression).replacingOccurrences(of: a[0].email, with: "", options: .caseInsensitive)
            return rest.contains("@") || rest.filter { $0 == "<" }.count > 1 ? e : nil
        }
    }
    /// The entries between commas and semicolons that aren't inside quotes.
    static func entries(_ s: String) -> [String] {
        var out = [""], quoted = false, skip = false
        for c in s { if skip { skip = false } else if c == "\\", quoted { skip = true } else if c == "\"" { quoted.toggle() } else if c == "," || c == ";", !quoted { out.append(""); continue }; out[out.count - 1].append(c) }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    /// One save, whatever headers Gmail adds to it. Each save has boundaries of its own, so no two are alike.
    /// Every other header counts, because an agent may change only where replies go.
    static func fingerprint(_ raw: Data) -> String {
        let h = Mime.head(raw); var body = raw.dropFirst(Mime.start(raw)); while let l = body.last, l == 10 || l == 13 { body.removeLast() }
        // What Gmail adds to a draft, and nothing else.
        let added: Set<String> = ["received", "return-path", "date", "message-id", "delivered-to"], people: Set<String> = ["from", "to", "cc", "bcc"]
        let lines = h.head.compactMap { x -> String? in
            let n = x.name.lowercased(); if added.contains(n) || ["x-gm-", "x-google-", "x-received"].contains(where: n.hasPrefix) { return nil }
            if n == "subject" { return n + ":" + MessageParser.decodeWords(x.value) }
            // Gmail may write the same people differently, so they count and not the spelling.
            if people.contains(n) { return n + ":" + MessageParser.addresses(x.value).map { (n == "from" ? "" : $0.name + " ") + $0.email.lowercased() }.joined(separator: ",") }
            return n + ":" + x.value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var s = SHA256(); s.update(data: Data(lines.sorted().joined(separator: "\n").utf8)); s.update(data: body)
        return s.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Whether two messages say the same to the same people, however they're written down.
    static func same(_ a: Data, _ b: Data) -> Bool {
        func all(_ d: Data) -> [String] { let m = Mime(d); return [m.html?.text ?? "", m.plain?.text ?? "", MessageParser.decodeWords(m.header("Subject") ?? "")] + ["To", "Cc", "Bcc"].map { MessageParser.addresses(m.header($0) ?? "").map { $0.email.lowercased() }.joined(separator: ",") } }
        return all(a) == all(b) && Mime(a).files.map(\.decoded) == Mime(b).files.map(\.decoded)
    }
    /// Whether a rebuilt draft still says all that the stored one did: the same people, every other header and every file. `but` names the headers that were meant to change.
    public static func keeps(_ old: Data, in new: Data, but meant: Set<String>) -> Bool {
        let made: Set<String> = ["received", "return-path", "date", "message-id", "delivered-to"], people: Set<String> = ["from", "to", "cc", "bcc"]
        func lines(_ m: Mime) -> [String] {
            m.head.compactMap { x in
                let n = x.name.lowercased(); if made.contains(n) || meant.contains(n) || MessageBuilder.isBodyHeader(n) || ["x-gm-", "x-google-", "x-received", "x-letterbox-"].contains(where: n.hasPrefix) { return nil }
                let v = people.contains(n) ? MessageParser.addresses(x.value).map { $0.name + " " + $0.email.lowercased() }.joined(separator: ",") : n == "subject" ? MessageParser.decodeWords(x.value) : x.value
                let t = v.split(whereSeparator: \.isWhitespace).joined(separator: " "); return t.isEmpty ? nil : n + ":" + t
            }.sorted()
        }
        let a = Mime(old), b = Mime(new); var files = b.files.map(\.decoded)
        guard lines(a) == lines(b) else { return false }
        for f in a.files.map(\.decoded) { guard let i = files.firstIndex(of: f) else { return false }; files.remove(at: i) }
        return true
    }
    public func raw(_ files: Carried) -> Data {
        func f(_ s: String) -> [Address] { MessageParser.addresses(s) }
        var h = "\(MessageBuilder.edit): \(id)\r\n\(MessageBuilder.family): \(family)\r\n" + (went == true ? "\(MessageBuilder.earlier): sent\r\n" : parted == true ? "\(MessageBuilder.earlier): changed\r\n" : "") + "From: \(MessageBuilder.address(from))\r\n"
        // Gmail refuses a draft with half an address in it, so that waits on the Mac until it's finished.
        for (n, v) in [("To", f(to)), ("Cc", f(cc)), ("Bcc", f(bcc))].map({ ($0.0, $0.1.filter { Outgoing.clear($0.email, [$0]) }) }) where !v.isEmpty { h += "\(n): \(MessageBuilder.list(v))\r\n" }
        h += "Subject: \(MessageBuilder.encoded(subject))\r\n"
        for x in headers where x.count == 2 { h += "\(x[0]): \(x[1].components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: "\r\n "))\r\n" }
        return Data(Array((h + "MIME-Version: 1.0\r\n").utf8) + MessageBuilder.content(text: text + (quoteText.isEmpty ? "" : "\n\n" + quoteText), html: html + quoteHTML, inline: files.used(in: html + quoteHTML).map { [UInt8]($0) }, files: files.files.map { [UInt8]($0) }))
    }
}
/// Parts taken unchanged from another message.
public struct Carried: Codable, Sendable, Equatable {
    public var inline: [Data] = [], files: [Data] = []
    public init() {}
    /// Keeps pictures the text shows, and the files if asked. `html` is the text if it has changed since.
    public init(_ m: Mime, files keep: Bool, html: String? = nil) {
        let shown = PageImages.ids(html ?? m.main.html?.text ?? "")
        for p in m.files { if p.isShown(shown) { inline.append(Data(p.raw)) } else if keep { files.append(Data(p.raw)) } }
        // Text beyond the part being edited, such as a second text block, goes along as it is.
        if keep { files += m.more.map { Data($0.raw) } }
    }
    public var names: [String] { files.map { let m = Mime.head($0); return m.name ?? (m.type == "text/calendar" ? "invite.ics" : !m.isText ? m.type : m.type == "text/html" ? "text.html" : "text.txt") } }
}
