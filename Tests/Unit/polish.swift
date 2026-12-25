import Foundation
import Network
@testable import MailCore

/// Set Aside, and what a `mailto:` link may ask for.
func polishTests() async throws {
    // The label
    let r = try rig([mail("s1", thread: "s"), mail("s2", thread: "s"), mail("t1")]); try await load(r)
    check("no label to start with", r.s.labelID(me, Label.aside) == nil); check("nothing is set aside", try r.s.threads(.setAside).isEmpty)
    r.g.offline = true; var failed = false; do { _ = try await r.e.label(Label.aside) } catch { failed = true }; check("without a connection there's no label", failed && r.s.labelID(me, Label.aside) == nil); r.g.offline = false
    r.g.loseReplies = 1; _ = try? await r.e.label(Label.aside); let id = try await r.e.label(Label.aside); equal("a lost answer, then trying again, makes one label", r.g.labels.filter { $0.name == Label.aside }.count, 1); equal("and it's known", r.s.labelID(me, "set aside"), id)
    let posts = r.g.count("POST labels"); equal("asking again asks nobody", try await r.e.label(Label.aside), id); equal("no more requests", r.g.count("POST labels"), posts)
    _ = try r.s.perform([Change(account: me, ids: ["s1", "s2"], add: [id], remove: [Label.inbox])])
    equal("it shows in Set Aside", try r.s.threads(.setAside).map(\.key.id), ["s"]); equal("and has left the inbox", try r.s.threads(.inbox).map(\.key.id), ["t1"]); check("the conversation knows", try r.s.threads(.setAside)[0].aside && !r.s.threads(.inbox)[0].aside)
    try await r.e.syncOnce(); equal("Gmail has the label, so the phone shows it", r.g.labelsOf("s1"), [id])
    r.g.add(mail("s3", thread: "s")); try await r.e.syncOnce(); equal("a new reply brings it to the inbox too", try r.s.threads(.inbox).map(\.key.id).sorted(), ["s", "t1"]); equal("still set aside", try r.s.threads(.setAside).count, 1)

    // The label another Mac or Alex's phone made, spelled its own way
    let o = try rig([mail("x1")]); try await load(o); o.g.labels.append(GLabel(id: "N77", name: "Set aside", type: "user")); equal("one made elsewhere is used", try await o.e.label(Label.aside), "N77"); equal("not a second one", o.g.labels.filter { $0.name.lowercased() == "set aside" }.count, 1)
    _ = try o.s.perform([Change(account: me, ids: ["x1"], add: ["N77"], remove: [Label.inbox])]); equal("and its mail shows", try o.s.threads(.setAside).count, 1)
    // Deleted in Gmail meanwhile
    o.g.labels.removeAll { $0.id == "N77" }; try await o.e.syncOnce(); check("a label deleted in Gmail is noticed", o.s.labelID(me, Label.aside) == nil); equal("and the email is back in the inbox, not lost", try o.s.threads(.inbox).map(\.key.id), ["x1"])

    // Renamed in Gmail, which the app doesn't hear about until it asks
    final class Told: @unchecked Sendable { var all: [String] = [] }; let told = Told()
    let n = try rig([mail("y1"), mail("y2"), mail("y3", thread: "y3")]); let ne = SyncEngine(account: me, client: GmailClient(transport: n.g, tokens: FakeTokens(), retryDelay: 0.001), store: n.s, changed: {}, report: { _ in }, notice: { told.all.append($0) }); try await ne.syncOnce(); while try await ne.backfillStep() {}
    let old = try await ne.label(Label.aside); _ = try n.s.perform([Change(account: me, ids: ["y1"], add: [old], remove: [Label.inbox], to: .aside)]); try await ne.syncOnce(); equal("set aside as usual", n.g.labelsOf("y1"), [old])
    n.g.labels[n.g.labels.firstIndex { $0.id == old }!].name = "Old pile"; _ = try n.s.perform([Change(account: me, ids: ["y2"], add: [old], remove: [Label.inbox], to: .aside)])
    try await ne.syncOnce(); check("nothing goes under the new name", n.g.labelsOf("y2") == ["INBOX"], "\(n.g.labelsOf("y2"))"); check("the email is back in the inbox", try n.s.threads(.inbox).contains { $0.key.id == "y2" }); check("and Alex is told", told.all.last?.hasPrefix("Not set aside") == true); equal("nothing is left waiting", n.s.pendingCount(me), 0)
    let new = try await ne.label(Label.aside); check("the next B makes a new one", new != old && n.g.labels.contains { $0.name == Label.aside })
    // Refused, and then the connection goes before the app has Gmail's version again
    _ = try n.s.perform([Change(account: me, ids: ["y3"], add: [new], remove: [Label.inbox])]); n.g.labels.removeAll { $0.id == new }; n.g.failPaths["messages/y3"] = 500
    _ = try? await ne.syncOnce(); check("it still has to be looked at again", n.s.pendingCount(me) == 1); let asked = n.g.count("POST messages/batchModify"); n.g.failPaths = [:]; try await ne.syncOnce()
    check("a refused change never leaves mail hidden", try n.s.threads(.inbox).contains { $0.key.id == "y3" } && n.s.pendingCount(me) == 0); equal("and Gmail isn't asked for it twice", n.g.count("POST messages/batchModify"), asked)
    // The other Mac takes the label away, or archives, while this one still shows both
    let d = try rig([mail("w1"), mail("w2")]); try await load(d); let w = try await d.e.label(Label.aside); for i in ["w1", "w2"] { d.g.modify([i], add: [w], remove: []) }; try await d.e.syncOnce(); check("both show in both places", try d.s.threads(.setAside).count == 2 && d.s.threads(.inbox).count == 2)
    d.g.modify(["w1"], add: [], remove: [w]); _ = try d.s.perform([Change(account: me, ids: ["w1"], add: [w], remove: [Label.inbox], to: .aside)]); d.g.modify(["w2"], add: [], remove: [Label.inbox]); _ = try d.s.perform([Change(account: me, ids: ["w2"], add: [Label.inbox], remove: [w], to: .inbox)]); try await d.e.syncOnce()
    check("it ends where Alex put it, not nowhere", d.g.labelsOf("w1") == [w] && d.g.labelsOf("w2") == ["INBOX"], "\(d.g.labelsOf("w1")) \(d.g.labelsOf("w2"))"); equal("here as well", [try d.s.threads(.setAside).map(\.key.id), try d.s.threads(.inbox).map(\.key.id)], [["w1"], ["w2"]])
    d.g.offline = true; let did = try d.s.perform([Change(account: me, ids: ["w2"], add: [w], remove: [Label.inbox], to: .aside)]); _ = try d.s.perform(did.map(\.inverse)); equal("undo before it went leaves nothing to send", d.s.pendingCount(me), 0); d.g.offline = false

    // Settings. The tests run where the source is, so the files they read are the real ones
    let none = try Config.read([nil, URL(fileURLWithPath: "/nowhere/config.json")]); check("no file means no accounts and nothing sent elsewhere", none.accounts.isEmpty && none.sendLater == nil && !none.summaries)
    let sample = try Config.read([URL(fileURLWithPath: "config.example.json")]); check("the example can be used as it is", sample.accounts.count == 2 && sample.sendLater == nil && !sample.summaries); equal("and matches the defaults", [sample.labels.needsUser, sample.labels.working, sample.labels.ready], Status.allCases.map(\.label))
    let own = "Resources/config.json"; if FileManager.default.fileExists(atPath: own) { check("the built-in settings can be read", try !Config.read([URL(fileURLWithPath: own)]).accounts.isEmpty) }
    let bad = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).json"); try Data(#"{"accounts":[{"email":"a@example.com"}]}"#.utf8).write(to: bad); var said = false; do { _ = try Config.read([bad, URL(fileURLWithPath: "config.example.json")]) } catch { said = true }; check("one with a mistake is an error, not skipped", said); try FileManager.default.removeItem(at: bad)
    func refused(_ s: String) -> Bool { let u = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).json"); defer { try? FileManager.default.removeItem(at: u) }; do { try Data(s.utf8).write(to: u); _ = try Config.read([u]); return false } catch { return true } }
    func two(_ a: String, _ b: String) -> String { "{\"accounts\":[{\"email\":\"a@example.com\",\"name\":\"\(a)\",\"client\":\"\"},{\"email\":\"b@example.com\",\"name\":\"\(b)\",\"client\":\"\"}]}" }
    check("two accounts can't share a name", refused(two("Work", "work")) && refused(two("Work", "A@example.com")) && !refused(two("Work", "Home"))); check("nor two labels", refused(#"{"labels":{"working":"ready to archive"}}"#) && refused(#"{"labels":{"ready":" "}}"#))
    for u in ["http://a.example", "a.example", "https://", "https://u:p@a.example", "https://a.example?x=1", "https://a.example#x"] { check("no token goes to \(u)", refused("{\"sendLater\":\"\(u)\"}")) }
    let slash = FileManager.default.temporaryDirectory.appendingPathComponent("config-\(UUID().uuidString).json"); try Data(#"{"sendLater":"https://a.example:5444/"}"#.utf8).write(to: slash); equal("a slash at the end is fine", try Config.read([slash]).sendLater?.absoluteString, "https://a.example:5444"); try FileManager.default.removeItem(at: slash)
    equal("a label shows its last part", Status.allCases.map(\.title), ["Needs Me", "Working", "Ready to archive"]); equal("and starts a sentence well", [Say.host, Say.Host], ["the server", "The server"])

    // Alex's own keys win over new defaults
    let keys = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString).json"); try Data(#"{"pin":["b"],"goDrafts":["g b"],"read":["y"]}"#.utf8).write(to: keys); let sc = Shortcuts(file: keys)
    equal("a key he chose stays his", [sc.command("b"), sc.command("g b"), sc.command("y")], ["pin", "goDrafts", "read"]); check("the new command has none, and says so", sc.keys("setAside").isEmpty && sc.keys("goSetAside").isEmpty); equal("others keep theirs", Shortcuts().command("b"), "setAside"); try? FileManager.default.removeItem(at: keys)

    // Links
    func l(_ s: String) -> MailLink { MailLink(s)! }
    equal("an address", l("mailto:pat@example.com").to, ["pat@example.com"]); equal("in any case", l("MAILTO:pat@example.com").to, ["pat@example.com"]); equal("an empty one starts a message", l("mailto:"), l("mailto:?"))
    let full = l("mailto:pat@example.com,sam%40example.com?to=zoe@example.com&cc=lee@example.com&subject=Site%20visit%20%26%20more&body=Hi%20Pat,%0D%0A%0D%0AThursday%3F")
    equal("everyone it names", full.to, ["pat@example.com", "sam@example.com", "zoe@example.com"]); equal("copies", full.cc, ["lee@example.com"]); equal("subject", full.subject, "Site visit & more"); equal("body", full.body, "Hi Pat,\n\nThursday?")
    equal("a plus stays a plus", l("mailto:pat+site@example.com?subject=1+1").subject + l("mailto:pat+site@example.com").to[0], "1+1pat+site@example.com"); equal("HTML's way of writing &", l("mailto:a@example.com?subject=A&amp;body=B").body, "B")
    check("other links aren't these", ["https://example.com", "mailtoo:a@example.com", "", "javascript:mailto:a@example.com"].allSatisfy { MailLink($0) == nil })
    // Hostile ones
    let h = l("mailto:pat@example.com?bcc=spy@evil.example&attach=/etc/passwd&attachment=file:///etc/passwd&from=boss@example.com&reply-to=spy@evil.example&in-reply-to=%3Cx%3E&BCC=two@evil.example")
    equal("a hidden copy is left out, and can be told", h.hidden, ["spy@evil.example", "two@evil.example"]); equal("nothing else comes in", [h.to, h.cc, [h.subject, h.body]], [["pat@example.com"], [], ["", ""]])
    let split = l("mailto:pat@example.com%0D%0ABcc:spy@evil.example?subject=Hi%0D%0ABcc:%20spy@evil.example&cc=a@example.com%0ABcc:spy@evil.example"); check("a line break can't start a header", !split.subject.contains { $0.isNewline } && split.cc.isEmpty && split.to.isEmpty, "\(split)")
    var letter = Letter(account: me, kind: .new, from: Address(name: "", email: me)); letter.to = "pat@example.com"; letter.subject = split.subject; let out = Outgoing(letter.raw(Carried()), allowed: [me]); check("nor in what is sent", out.bcc.isEmpty && out.to.count == 1)
    equal("a name can't pose as someone", l("mailto:Boss%20%3Cspy@evil.example%3E,%22pat@example.com%22%20%3Cspy@evil.example%3E").to, []); equal("a comma inside one isn't two people", l("mailto:a@example.com%2Cspy@evil.example").to, [])
    equal("text that turns around is put straight", l("mailto:?subject=%E2%80%AEabc%E2%81%A6&body=a%00b%07c").subject + l("mailto:?body=a%00b%07c").body, "abcabc")
    equal("nothing unseen comes in", l("mailto:?subject=a%E2%80%8Fb%E2%80%8Bc%E2%80%A8d%C2%ADe%EF%BB%BFf").subject + "|" + l("mailto:?body=a%E2%80%8Eb%E2%80%A9c%F3%A0%81%81").body, "abc def|ab\nc"); equal("joined emoji stay whole", l("mailto:?subject=%F0%9F%91%A9%E2%80%8D%F0%9F%94%A7").subject, "👩‍🔧")
    check("nor inside an address", l("mailto:pat%E2%80%8B@example.com,sam@exam%E2%80%8Eple.com").to.isEmpty, "\(l("mailto:pat%E2%80%8B@example.com,sam@exam%E2%80%8Eple.com").to)"); check("one too long is still known for what it is", MailLink.matches("MAILTO:?body=" + String(repeating: "a", count: 200_000)) && !MailLink.matches("https://example.com"))
    check("bad escapes do no harm", l("mailto:%ZZ?subject=%ZZ&body=%").to.isEmpty); equal("the same person once", l("mailto:a@example.com,A@Example.com?to=a@example.com").to.count, 1)
    equal("no crowd", l("mailto:" + (0..<500).map { "p\($0)@example.com" }.joined(separator: ",")).to.count, 50); check("no book", MailLink("mailto:?body=" + String(repeating: "a", count: 200_000)) == nil && l("mailto:?body=" + String(repeating: "a", count: 90_000)).body.count == 50_000)

    // Ways off a mailing list
    func way(_ u: String, post: String? = nil, list: String? = nil) -> ListExit? { ListExit(["List-Unsubscribe": u, "List-Unsubscribe-Post": post, "List-Id": list].compactMapValues { $0 }, from: "News@Example.com") }
    let one = "List-Unsubscribe=One-Click", both = way("<mailto:off@example.com?subject=off>, <https://example.com/u?a=1,2&b=3>", post: one)
    equal("one request is enough if the sender says so", both?.ask?.absoluteString, "https://example.com/u?a=1,2&b=3"); equal("the page is the same address", both?.page, both?.ask); equal("and there's an address to write to", both?.mail, "mailto:off@example.com?subject=off")
    check("without those words it's only a page", way("<https://example.com/u>")?.ask == nil && way("<https://example.com/u>")?.page != nil); check("other words don't count", way("<https://example.com/u>", post: "List-Unsubscribe=One-Click-Unsubscribe")?.ask == nil); check("nor does an unprotected address", way("<http://example.com/u>", post: one)?.ask == nil && way("<http://example.com/u>", post: one)?.page != nil)
    equal("folded over lines", way("<https://example.com/\r\n u>", post: " list-unsubscribe=ONE-CLICK ")?.ask?.absoluteString, "https://example.com/u"); equal("without brackets", way("https://example.com/u, mailto:off@example.com", post: one)?.ask?.absoluteString, "https://example.com/u"); equal("and the second one", way("https://example.com/u, mailto:off@example.com")?.mail, "mailto:off@example.com")
    check("nothing usable, no way out", ["", "<>", "<javascript:alert(1)>", "<file:///etc/passwd>", "<https://>", "<mailto:>", "<https://example.com/cut-sho", "Unsubscribe here"].allSatisfy { way($0, post: one) == nil } && ListExit([:], from: "a@example.com") == nil)
    equal("two lists of one sender are two", Set(["<a.example.com>", "Name <b.example.com>", nil].map { way("<https://example.com/u>", list: $0)!.list }).count, 3); equal("however the list is written", way("<https://example.com/u>", list: "News <A.example.com>")?.list, way("<https://example.com/u>", list: "<a.example.com>")?.list)
    var news = mail("li"); news.payload!.headers! += [.init(name: "List-Unsubscribe", value: "<https://example.com/u>"), .init(name: "List-Unsubscribe-Post", value: one)]
    let q = try rig([news, mail("no")]); try await load(q); check("stored mail knows", try q.s.body(me, "li")?.exit?.ask != nil && q.s.body(me, "no")?.exit == nil)
    let when = Date(timeIntervalSince1970: 1_800_000_000); check("not left yet", q.s.left(me, "x") == nil); try q.s.leave(me, "x"); try q.s.leave(me, "x", at: when); equal("the last time counts", q.s.left(me, "x"), when); check("in that account only", q.s.left("other@example.com", "x") == nil)
    equal("it's kept after a restart", try Store(path: q.path).left(me, "x"), when)
    // The request itself, against a real server
    let web = try TinyWeb(); let base = try await web.start()
    equal("a yes", try await ListExit.post(URL(string: base + "/ok?u=1")!), 200); let first = web.asked[0]
    check("it's exactly what the standard asks for", first.hasPrefix("POST /ok?u=1 HTTP/1.1\r\n") && first.hasSuffix("\r\n\r\nList-Unsubscribe=One-Click") && first.lowercased().contains("content-type: application/x-www-form-urlencoded"), first)
    equal("a redirect is an answer, not a yes", try await ListExit.post(URL(string: base + "/away")!), 302); equal("and isn't followed", web.asked.count, 2)
    _ = try await ListExit.post(URL(string: base + "/ok")!); check("no cookies come back", web.asked.count == 3 && !web.asked[2].lowercased().contains("cookie"), web.asked.last ?? ""); equal("a no", try await ListExit.post(URL(string: base + "/gone")!), 404)
    web.stop(); var silent = false; do { _ = try await ListExit.post(URL(string: base + "/ok")!) } catch { silent = true }; check("no server, no answer", silent)
}
/// A web server that sets a cookie, and answers yes, elsewhere or no.
final class TinyWeb: @unchecked Sendable {
    private let l: NWListener, lock = NSLock(); private var got: [String] = []
    var asked: [String] { lock.withLock { got } }
    init() throws { l = try NWListener(using: .tcp, on: .any) }
    func start() async throws -> String {
        l.newConnectionHandler = { [weak self] c in c.start(queue: .global()); self?.read(c, "") }; l.start(queue: .global())
        for _ in 0..<200 { if let p = l.port, p.rawValue != 0 { return "http://127.0.0.1:\(p.rawValue)" }; try await Task.sleep(for: .milliseconds(10)) }; throw URLError(.cannotConnectToHost)
    }
    func stop() { l.cancel() }
    private func read(_ c: NWConnection, _ had: String) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] d, _, end, e in
            let s = had + String(decoding: d ?? Data(), as: UTF8.self)
            guard s.hasSuffix("One-Click") else { if end || e != nil { c.cancel() } else { read(c, s) }; return }
            lock.withLock { got.append(s) }
            let status = s.contains("/ok") ? "200 OK" : s.contains("/away") ? "302 Found\r\nLocation: /elsewhere" : "404 Not Found"
            c.send(content: Data("HTTP/1.1 \(status)\r\nSet-Cookie: id=1\r\nContent-Length: 2\r\nConnection: close\r\n\r\nhi".utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}
