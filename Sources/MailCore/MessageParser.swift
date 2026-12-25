import Foundation

public struct Address: Codable, Hashable, Sendable {
    public var name: String; public var email: String
    public init(name: String, email: String) { self.name = name; self.email = email }
    public var display: String { name.isEmpty ? email : name }
    public var first: String {
        if name.isEmpty { return email.split(separator: "@").first.map(String.init) ?? email }
        if name.contains(","), let f = name.split(separator: ",").last?.trimmingCharacters(in: .whitespaces).split(separator: " ").first { return String(f) }
        return name.split(separator: " ").first.map(String.init) ?? name
    }
}

extension URL {
    /// Whether macOS knows that this file came from outside.
    public var quarantined: Bool { var u = self; u.removeAllCachedResourceValues(); return (try? u.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil }
}
public struct Attachment: Codable, Hashable, Sendable {
    public var partId: String; public var attachmentId: String; public var name: String
    public var mime: String; public var size: Int; public var contentId: String?; public var inline: Bool
    /// A name for it on the disk. The name comes from a stranger, so it can't be allowed to point anywhere else.
    public static func safeName(_ s: String) -> String {
        let n = s.components(separatedBy: CharacterSet(charactersIn: "/:\\\0").union(.newlines)).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return n.isEmpty ? "attachment" : String(n.suffix(200))
    }
    /// What agents call this part. In a message that is nothing but a file, Gmail gives it no ID.
    public var part: String { partId.isEmpty ? "whole" : partId }
}

public struct ParsedMessage: Sendable {
    public var id: String, threadId: String, labels: [String], date: Int64
    public var from: Address, to: [Address], cc: [Address], bcc: [Address], replyTo: [Address]
    public var subject: String, snippet: String
    public var html: String?
    public var text: String?
    public var messageId: String, references: String
    /// Headers kept for later, so a new feature doesn't mean downloading the mailbox again.
    public var extra: [String: String]
    /// Gmail confirmed that the sender's domain really sent it.
    public var verified: Bool
    public var attachments: [Attachment]
}

public enum MessageParser {
    public static func parse(_ m: GMessage) -> ParsedMessage {
        let p = m.payload ?? GPart()
        var atts: [Attachment] = []
        let pieces = walk(p, &atts), html = pieces.contains { $0.html != nil } ? shown(pieces) : nil
        // Pictures the HTML actually shows are part of the text, not files to list.
        let ids = PageImages.ids(html ?? "", backgrounds: true)
        for i in atts.indices { atts[i].inline = atts[i].contentId.map { PageImages.are(atts[i].mime.lowercased(), atts[i].name) && PageImages.has(ids, $0) } ?? false }
        return ParsedMessage(
            id: m.id, threadId: m.threadId, labels: m.labelIds ?? [], date: Int64(m.internalDate ?? "0") ?? 0,
            from: addresses(p.header("From") ?? "").first ?? Address(name: "", email: ""),
            to: addresses(p.header("To") ?? ""), cc: addresses(p.header("Cc") ?? ""), bcc: addresses(p.header("Bcc") ?? ""), replyTo: addresses(p.header("Reply-To") ?? ""),
            subject: decodeWords(p.header("Subject") ?? ""), snippet: unescape(m.snippet ?? ""),
            html: html, text: pieces.contains { $0.text != nil } ? words(pieces) : nil,
            messageId: p.header("Message-ID") ?? "", references: p.header("References") ?? "", extra: kept(p), verified: verified(p), attachments: atts)
    }

    static let keep = ["Authentication-Results", "Delivered-To", "In-Reply-To", "List-Id", "List-Unsubscribe", "List-Unsubscribe-Post", "Sender", "X-Letterbox-Send"]
    private static func kept(_ p: GPart) -> [String: String] { Dictionary(keep.compactMap { k in p.header(k).map { (k, String($0.prefix(4000))) } }, uniquingKeysWith: { a, _ in a }) }

    /// Reads only the result Gmail itself put at the top. The sender controls parts of it, so quoted text and comments don't count.
    static func verified(_ p: GPart) -> Bool {
        guard var r = p.header("Authentication-Results"), let from = addresses(p.header("From") ?? "").first?.email.lowercased().split(separator: "@").last.map(String.init), from.contains(".") else { return false }
        for x in [#""[^"]*""#, #"\([^()]*\)"#, #"\([^()]*\)"#] { r = r.replacingOccurrences(of: x, with: " ", options: .regularExpression) }
        let results = r.lowercased().split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard results.first == "mx.google.com" else { return false }
        return results.dropFirst().contains { x in
            if x.hasPrefix("dmarc=pass") { return true }
            guard x.hasPrefix("dkim=pass"), let i = x.range(of: "header.i=@") else { return false }
            let d = String(x[i.upperBound...].prefix { !$0.isWhitespace })
            return d.contains(".") && (from == d || from.hasSuffix("." + d))
        }
    }

    /// One stretch of the message. Alternatives of the same content share one piece; anything else gets its own and is always shown.
    private struct Piece { var html: String?, text: String? }
    private static func shown(_ p: [Piece]) -> String {
        p.enumerated().map { i, x in
            let h = x.html ?? "<div style=\"white-space:pre-wrap\">" + escape(x.text ?? "") + "</div>"
            return i == 0 ? h : "<hr><div class=\"mail-part\">" + h + "</div>"
        }.joined()
    }
    private static func words(_ p: [Piece]) -> String { p.map { $0.text ?? plain(html: $0.html ?? "") }.joined(separator: "\n\n") }
    static func escape(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }

    private static func walk(_ p: GPart, _ atts: inout [Attachment]) -> [Piece] {
        let mime = (p.mimeType ?? "").lowercased(), name = p.filename ?? ""
        if let parts = p.parts, !parts.isEmpty, !(mime == "message/rfc822" && p.body?.attachmentId != nil) {
            let each = parts.map { walk($0, &atts) }
            if mime != "multipart/alternative" { return each.flatMap { $0 } }
            // The last HTML version is the fullest one the sender made.
            let h = each.last { $0.contains { $0.html != nil } }, t = each.first { !$0.isEmpty && $0.allSatisfy { $0.html == nil } }
            return h == nil && t == nil ? [] : [Piece(html: h.map(shown), text: (t ?? h).map(words))]
        }
        if isBody(p), let d = p.body?.data, let bytes = Data(base64URL: d) {
            let s = decode(bytes, contentType: p.header("Content-Type") ?? "")
            return [mime == "text/html" ? Piece(html: s, text: nil) : Piece(html: nil, text: s)]
        }
        // Gmail sends some small files, such as invitations, inside the message instead of giving them an ID.
        guard let aid = p.body?.attachmentId ?? (p.body?.data?.isEmpty == false ? inMessage + (p.partId ?? "") : nil) else { return [] }
        let cid = (p.header("Content-ID") ?? p.header("X-Attachment-Id"))?.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        atts.append(Attachment(partId: p.partId ?? "", attachmentId: aid, name: name.isEmpty ? fallbackName(mime) : decodeWords(name), mime: mime, size: p.body?.size ?? 0, contentId: cid, inline: false))
        return []
    }
    static let inMessage = "part:"
    static func isBody(_ p: GPart) -> Bool { (p.filename ?? "").isEmpty && !(p.header("Content-Disposition") ?? "").lowercased().hasPrefix("attachment") && ["text/html", "text/plain"].contains((p.mimeType ?? "").lowercased()) }

    private static func fallbackName(_ mime: String) -> String {
        switch mime { case "text/calendar": "invite.ics"; case "message/rfc822": "message.eml"; default: "attachment" }
    }

    static func decode(_ d: Data, contentType: String) -> String {
        if let s = String(data: d, encoding: .utf8) { return s }
        if let r = contentType.range(of: "charset=", options: .caseInsensitive) {
            let cs = contentType[r.upperBound...].prefix { $0 != ";" }.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if let s = decode(d, charset: cs) { return s }
        }
        return String(data: d, encoding: .windowsCP1252) ?? String(decoding: d, as: UTF8.self)
    }
    static func decode(_ d: Data, charset: String) -> String? {
        let e = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        guard e != kCFStringEncodingInvalidId else { return nil }
        return String(data: d, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(e)))
    }

    /// RFC 2047 encoded words, in case Gmail hands them over undecoded.
    public static func decodeWords(_ s: String) -> String {
        guard s.contains("=?"), let re = try? NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#) else { return s }
        let joined = s.replacingOccurrences(of: #"\?=\s+=\?"#, with: "?==?", options: .regularExpression)
        let ns = joined as NSString
        var out = "", last = 0
        for m in re.matches(in: joined, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let cs = ns.substring(with: m.range(at: 1)), kind = ns.substring(with: m.range(at: 2)).lowercased(), body = ns.substring(with: m.range(at: 3))
            var data = Data()
            if kind == "b" { data = Data(base64Encoded: body) ?? Data() } else {
                let u = Array(body.utf8); var i = 0
                while i < u.count {
                    if u[i] == 0x3D, i + 2 < u.count, let v = UInt8(String(decoding: u[(i+1)...(i+2)], as: UTF8.self), radix: 16) { data.append(v); i += 3 }
                    else { data.append(u[i] == 0x5F ? 0x20 : u[i]); i += 1 }
                }
            }
            out += decode(data, charset: cs) ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// RFC 5322 address lists. Comments never count as addresses, and a group counts as its members.
    public static func addresses(_ raw: String) -> [Address] {
        let c = Array(raw); var out: [Address] = [], i = 0
        var name = "", bare = "", comment = "", angle: String?
        func close(_ from: Int, _ end: Character) -> Int? {   // the matching end of a quote or comment
            var k = from + 1, depth = 1
            while k < c.count { if c[k] == "\\" { k += 2; continue }; if c[k] == end { depth -= 1; if depth == 0 { return k } } else if end == ")" && c[k] == "(" { depth += 1 }; k += 1 }
            return nil
        }
        func plain(_ a: Int, _ b: Int) -> String { var s = "", k = a; while k < b { if c[k] == "\\", k + 1 < b { k += 1 }; s.append(c[k]); k += 1 }; return s }
        func flush() {
            defer { name = ""; bare = ""; comment = ""; angle = nil }
            let n = decodeWords(name.trimmingCharacters(in: .whitespacesAndNewlines)), b = bare.trimmingCharacters(in: .whitespacesAndNewlines)
            if var e = angle?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if e.hasPrefix("@"), let r = e.lastIndex(of: ":") { e = String(e[e.index(after: r)...]) }
                out.append(Address(name: n.caseInsensitiveCompare(e) == .orderedSame ? "" : n, email: e))
            } else if !b.isEmpty { out.append(Address(name: decodeWords(comment.trimmingCharacters(in: .whitespaces)), email: b)) }
        }
        while i < c.count {
            switch c[i] {
            case "\"": if let e = close(i, "\"") { name += plain(i + 1, e); bare += String(c[i...e]); i = e } else { name.append(c[i]); bare.append(c[i]) }
            case "(": if let e = close(i, ")") { comment = plain(i + 1, e); i = e } else { name.append(c[i]); bare.append(c[i]) }
            case "<":
                if let a = angle { name += "<" + a + ">" }   // two in one entry is malformed, so keep the first in sight
                var k = i + 1, a = ""
                while k < c.count, c[k] != ">" { if c[k] == "\"", let e = close(k, "\"") { a += String(c[k...e]); k = e } else if c[k] == "(", let e = close(k, ")") { k = e } else { a.append(c[k]) }; k += 1 }
                angle = a; i = k
            case ":" where !bare.contains("@") && angle == nil: name = ""; bare = ""; comment = ""
            case ",", ";": flush()
            default: name.append(c[i]); bare.append(c[i])
            }
            i += 1
        }
        flush(); return out
    }

    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Words for the search index. Display uses the real HTML.
    public static func plain(html: String) -> String {
        var s = html.replacingOccurrences(of: #"(?is)<(style|script|head)\b.*?</\1>"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?s)<[^>]+>"#, with: " ", options: .regularExpression)
        return unescape(s).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
}
