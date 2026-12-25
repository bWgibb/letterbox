import Foundation
@testable import MailCore

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") { if ok { passed += 1 } else { failed += 1; print("FAIL", name, detail()) } }
func equal<T: Equatable>(_ name: String, _ a: T, _ b: T) { check(name, a == b, "got \(a), wanted \(b)") }

struct Rig { var g: FakeGmail, s: Store, e: SyncEngine, path: String }
func rig(_ mails: [GMessage] = []) throws -> Rig {
    let g = FakeGmail(); for m in mails { g.add(m) }
    let path = NSTemporaryDirectory() + "mail-test-\(UUID().uuidString).sqlite"
    let s = try Store(path: path); try s.addAccount("me@example.com")
    let c = GmailClient(transport: g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity), retryDelay: 0.001)
    return Rig(g: g, s: s, e: SyncEngine(account: "me@example.com", client: c, store: s, changed: {}, report: { _ in }), path: path)
}
func load(_ r: Rig) async throws { try await r.e.syncOnce(); while try await r.e.backfillStep() {} }
func archive(_ t: MailThread) -> [Change] { [Change(account: t.key.account, ids: t.messages.map(\.id), add: [], remove: [Label.inbox])] }

// The suites run side by side, each in a process of its own. Without a name, the rest of this file runs.
let suites: [(String, () async throws -> Void)] = [("draft", draftTests), ("composing", composingTests), ("summary", summaryTests), ("later", laterTests), ("recovery", recoveryTests), ("polish", polishTests), ("agent", agentTests)]
if let name = CommandLine.arguments.dropFirst().first, name != "basics" {
    guard let s = suites.first(where: { $0.0 == name }) else { print("no such part:", name); exit(2) }
    try await s.1(); print("unit \(name): \(passed) passed, \(failed) failed"); exit(failed == 0 ? 0 : 1)
}

// Reading messages
let a = MessageParser.addresses(#""Lee, Pat" <pat@example.com>, Sam O'Neil <sam@example.com>; plain@example.com, "a@b.c" <a@b.c>"#)
equal("address count", a.count, 4); equal("comma in a name", a[0].name, "Lee, Pat"); equal("first name of Last, First", a[0].first, "Pat"); equal("name same as address", a[3].name, "")
equal("encoded word", MessageParser.decodeWords("=?UTF-8?Q?Caf=C3=A9_bill?= =?UTF-8?B?IPCfmYI=?="), "Café bill 🙂")
equal("old charset", MessageParser.decode(Data([0x93, 0x68, 0x69, 0x94]), contentType: "text/html; charset=windows-1252"), "“hi”")
let p1 = MessageParser.parse(mail("1", html: "<p>Hi <img src=\"cid:pic1\"></p>", files: [("logo.png", "image/png", "A1", "pic1"), ("SLD.pdf", "application/pdf", "A2", "other")]))
equal("inline picture found", p1.attachments.map(\.inline), [true, false])
check("html and text both kept", p1.html != nil && p1.text != nil)

// Addresses with comments and groups
equal("a comment is not an address", MessageParser.addresses("Alex <alex@example.org> (office <other@example.org>)"), [Address(name: "Alex", email: "alex@example.org")])
equal("a comment in front", MessageParser.addresses("(was <old@example.org>) alex@example.org").map(\.email), ["alex@example.org"])
equal("a bracket in a quoted name", MessageParser.addresses("\"a <x@example.org>\" <real@example.org>").map(\.email), ["real@example.org"])
equal("a group is its members", MessageParser.addresses("Team: a@example.org, B <b@example.org>;, c@example.org").map(\.email), ["a@example.org", "b@example.org", "c@example.org"])
equal("an empty group is nobody", MessageParser.addresses("undisclosed-recipients:;").count, 0)
// Parts that are not alternatives of each other
func part(_ mime: String, _ s: String, name: String? = nil, id: String = "9", headers: [GHeader] = []) -> GPart { GPart(partId: id, mimeType: mime, filename: name, headers: headers, body: GBody(size: s.utf8.count, data: Data(s.utf8).base64URL)) }
func whole(_ parts: [GPart]) -> ParsedMessage { var m = mail("x"); m.payload!.parts = parts; return MessageParser.parse(m) }
let mixed = whole([part("text/html", "<p>Intro</p>"), part("text/plain", "Pay <b> & wait")])
check("text after an HTML part is shown", mixed.html?.contains("Intro") == true && mixed.html?.contains("Pay &lt;b&gt; &amp; wait") == true, mixed.html ?? "nil")
check("and can be found by search", mixed.text?.contains("Intro") == true && mixed.text?.contains("Pay <b> & wait") == true, mixed.text ?? "nil")
equal("alternatives are shown once", whole([GPart(mimeType: "multipart/alternative", parts: [part("text/plain", "Same"), part("text/html", "<p>Same</p>")])]).html, "<p>Same</p>")
equal("a file Gmail sends in line is listed", whole([part("text/plain", "Hi"), part("text/calendar", "BEGIN:VCALENDAR", id: "2"), part("text/plain", "a,b", name: "list.csv", id: "3")]).attachments.map(\.name), ["invite.ics", "list.csv"])

// Shortcuts
var keys = Shortcuts(), reader = KeyReader()
equal("single key", reader.press("e", keys), .command("done"))
equal("first of two", reader.press("g", keys), .waiting); equal("second of two", reader.press("d", keys), .command("goDrafts"))
_ = reader.press("g", keys); equal("too slow", reader.press("n", keys, now: Date().addingTimeInterval(5)), .none)
equal("hash key", KeyName.name(characters: "#", unmodified: "#", cmd: false, shift: true, opt: false, ctrl: false), "#")
equal("shift letter", KeyName.name(characters: "I", unmodified: "I", cmd: false, shift: true, opt: false, ctrl: false), "shift+i")
equal("command slash", KeyName.name(characters: "/", unmodified: "/", cmd: true, shift: false, opt: false, ctrl: false), "cmd+/")
equal("clash found", keys.clash("e", except: "pin")?.id, "done")
equal("clash with a sequence", keys.clash("g", except: "pin")?.id, "goInbox")
for c in Command.all { for k in c.keys { check("default \(k) is unique", keys.clash(k, except: c.id) == nil) } }
try keys.set("done", ["y"]); equal("changed key works", keys.command("y"), "done"); check("old key is free", keys.command("e") == nil)

// Search language
let q = SearchQuery("from:pat has:attachment \"fault current\" CDP-100")
equal("search from", q.from, ["pat"]); check("search files", q.files); equal("search words", q.match, "\"fault current\" AND \"CDP-100\"*"); check("cached mail can answer", q.local)
check("unknown operator goes to Gmail", !SearchQuery("larger:5M pat").local); check("exclusion goes to Gmail", !SearchQuery("pat -sam").local)

// First load and reading
do {
    let r = try rig([mail("1", thread: "t", subject: "Job", text: "Alpha", labels: ["INBOX", "L3"], minutesAgo: 90), mail("2", thread: "t", from: "Me <me@example.com>", subject: "Re: Job", text: "Beta", labels: ["SENT"], minutesAgo: 60),
                     mail("3", thread: "t", subject: "Re: Job", text: "Gamma fault current", labels: ["INBOX", "UNREAD", "L1"], minutesAgo: 30), mail("4", subject: "Old", labels: [], minutesAgo: 99999), mail("5", labels: ["TRASH"])])
    try await load(r)
    let t = try r.s.threads(.inbox)
    equal("inbox threads", t.count, 1); equal("messages in order", t[0].messages.map(\.id), ["1", "2", "3"]); equal("Needs Me wins", t[0].status, .needsUser); check("unread", t[0].unread)
    equal("names leave me out", t[0].names(own: ["me@example.com"]), "Pat Lee")
    equal("all mail hides trash", try r.s.threads(.all).count, 2); equal("trash view", try r.s.threads(.trash).map(\.key.id), ["5"])
    equal("search words", try r.s.threads(.search("gamm")).map(\.key.id), ["t"]); equal("search label", try r.s.threads(.search("label:agents-needs-me")).count, 1)
    equal("search miss", try r.s.threads(.search("from:nobody")).count, 0)
    _ = try r.s.perform(archive(t[0]))
    equal("needs Alex survives archiving", try r.s.threads(.needsUser).map(\.key.id), ["t"])
}
// Done, undo and offline
do {
    let r = try rig([mail("1", thread: "t"), mail("2", thread: "t", labels: []), mail("9")]); try await load(r)
    let t = try r.s.thread(ThreadKey(account: "me@example.com", id: "t"))!
    let did = try r.s.perform(archive(t))
    equal("only real changes recorded", did.flatMap(\.ids), ["1"])
    check("gone from screen before Gmail hears", try r.s.threads(.inbox).map(\.key.id) == ["9"] && r.g.labelsOf("1").contains("INBOX"))
    _ = try r.s.perform(did.map(\.inverse)); equal("undo cancels the waiting change", r.s.pendingCount(), 0)
    _ = try r.s.perform(archive(t)); try await r.e.push(); check("archive reaches Gmail", !r.g.labelsOf("1").contains("INBOX"))
    _ = try r.s.perform(did.map(\.inverse)); try await r.e.push()
    check("undo after sending restores only what changed", r.g.labelsOf("1").contains("INBOX") && !r.g.labelsOf("2").contains("INBOX"))

    r.g.offline = true
    for (i, l) in ["STARRED", "L1", "L2", "L3", "L4"].enumerated() { _ = try r.s.perform([Change(account: "me@example.com", ids: ["9"], add: [l], remove: i == 0 ? [Label.inbox] : [])]) }
    do { try await r.e.syncOnce(); check("offline reported", false) } catch { check("offline reported", error is URLError) }
    equal("offline changes kept", r.s.pendingCount(), 5)
    let again = try Store(path: r.path); equal("kept after a restart", again.pendingCount(), 5)
    r.g.offline = false; try await r.e.syncOnce()
    equal("all reach Gmail", r.g.labelsOf("9"), ["STARRED", "L1", "L2", "L3", "L4"]); equal("queue empty", r.s.pendingCount(), 0)
}
// A reply that lands while Alex archives
do {
    let r = try rig([mail("1", thread: "t")]); try await load(r)
    let seen = try r.s.threads(.inbox)[0]
    r.g.add(mail("2", thread: "t", text: "Just arrived", labels: ["INBOX", "UNREAD"], minutesAgo: 0))
    _ = try r.s.perform(archive(seen)); try await r.e.syncOnce()
    equal("new reply stays in the inbox", r.g.labelsOf("2"), ["INBOX", "UNREAD"]); equal("and on screen", try r.s.threads(.inbox).first?.last.id, "2")
}
// Alex acts while news is loading
do {
    let r = try rig([mail("1")]); try await load(r)
    r.g.modify(["1"], add: ["L1"], remove: [])
    let s = r.s, once = Flag()
    r.g.beforeReply = { p in if p == "history", once.first() { _ = try? s.perform([Change(account: "me@example.com", ids: ["1"], add: [], remove: [Label.inbox])]) } }
    try await r.e.pull(); r.g.beforeReply = nil
    check("change made during a fetch holds", try r.s.threads(.inbox).isEmpty && !r.s.threads(.needsUser).isEmpty)
    async let x: Void = r.e.push(); async let y: Void = r.e.pull(); _ = try await (x, y); try await r.e.syncOnce()
    equal("and reaches Gmail", r.g.labelsOf("1"), ["L1"]); check("and still holds", try r.s.threads(.inbox).isEmpty)
}
// Changes made elsewhere
do {
    let r = try rig([mail("1"), mail("d1", thread: "1", labels: ["DRAFT"]), mail("3")]); try await load(r)
    r.g.remove("d1"); r.g.add(mail("d2", thread: "1", text: "Second version", labels: ["DRAFT"])); r.g.modify(["3"], add: ["TRASH"], remove: ["INBOX"])
    try await r.e.syncOnce()
    equal("an agent's new draft replaces the old", try r.s.thread(ThreadKey(account: "me@example.com", id: "1"))?.messages.map(\.id), ["1", "d2"])
    equal("deleted elsewhere", try r.s.threads(.inbox).map(\.key.id), ["1"])
    r.g.labels.append(GLabel(id: "L9", name: "New label", type: "user")); r.g.modify(["1"], add: ["L9"], remove: []); try await r.e.syncOnce()
    equal("new label appears", try r.s.threads(.label("New label")).count, 1)
}
// Saved point too old
do {
    let r = try rig([mail("1"), mail("2"), mail("3")]); try await load(r)
    _ = try r.s.perform([Change(account: "me@example.com", ids: ["1"], add: [Label.starred], remove: [])])
    r.g.remove("2"); r.g.modify(["3"], add: ["L1"], remove: ["INBOX"]); r.g.add(mail("4")); r.g.oldestHistory = 999_999_0
    try await r.e.syncOnce()
    equal("full comparison repairs the copy", Set(try r.s.threads(.inbox).map(\.key.id)), ["1", "4"]); equal("labels repaired", try r.s.threads(.needsUser).map(\.key.id), ["3"]); check("own change kept", r.g.labelsOf("1").contains("STARRED"))
}
// Errors
do {
    let r = try rig([mail("1")]); try await load(r)
    r.g.failures = [503, 429]; _ = try r.s.perform([Change(account: "me@example.com", ids: ["1"], add: [], remove: [Label.inbox])]); try await r.e.push()
    check("retries after a server error", !r.g.labelsOf("1").contains("INBOX"))
    r.g.failures = [400]; _ = try r.s.perform([Change(account: "me@example.com", ids: ["1"], add: ["L1"], remove: [])]); try await r.e.push()
    check("a refused change is taken off the screen", try r.s.threads(.needsUser).isEmpty && r.s.pendingCount() == 0)
    r.g.failures = [401, 401]
    do { try await r.e.pull(); check("sign-in needed", false) } catch { equal("sign-in needed", error as? GmailError, .signInNeeded) }
}
// Gmail archives, but the answer is lost, and Alex presses Undo
for restart in [false, true] {
    let r = try rig([mail("1")]); try await load(r)
    let did = try r.s.perform(archive(try r.s.threads(.inbox)[0]))
    r.g.loseReplies = 1; do { try await r.e.push() } catch {}
    check("archive happened at Gmail", !r.g.labelsOf("1").contains("INBOX"))
    let s = restart ? try Store(path: r.path) : r.s
    let e = restart ? SyncEngine(account: "me@example.com", client: await r.e.client, store: s, changed: {}, report: { _ in }) : r.e
    _ = try s.perform(did.map(\.inverse)); try await e.syncOnce(); try await e.syncOnce()
    check("undo after a lost answer\(restart ? " and a restart" : "")", try r.g.labelsOf("1").contains("INBOX") && s.threads(.inbox).count == 1, "Gmail has \(r.g.labelsOf("1"))")
}
// Away so long during the first load that Gmail forgets the saved point
do {
    let r = try rig((0..<150).map { mail("m\($0)", labels: [], minutesAgo: Double($0 + 10)) } + [mail("i1")])
    try await r.e.syncOnce(); while try r.s.state("me@example.com").phase < 3 { _ = try await r.e.backfillStep() }
    r.g.add(mail("i2", subject: "Arrived while away", minutesAgo: 1)); r.g.oldestHistory = 999_999
    try await r.e.syncOnce(); r.g.oldestHistory = 0
    _ = try await r.e.backfillStep()
    equal("inbox mail from the gap appears at once", Set(try r.s.threads(.inbox).map(\.key.id)), ["i1", "i2"])
    while try await r.e.backfillStep() {}; equal("and the first load still finishes", r.s.messageCount("me@example.com"), 152)
}
// Gmail keeps failing to accept a change
do {
    let r = try rig([mail("1")]); try await load(r)
    _ = try r.s.perform(archive(try r.s.threads(.inbox)[0])); r.g.failPaths["messages/batchModify"] = 503
    r.g.add(mail("2", minutesAgo: 0)); var failed = false; do { try await r.e.syncOnce() } catch { failed = true }
    equal("new mail arrives while a change is stuck", try r.s.threads(.inbox).map(\.key.id), ["2"]); check("the stuck change is kept and reported", failed && r.s.pendingCount() == 1)
}
// Interrupted first load
do {
    let r = try rig((0..<250).map { mail("m\($0)", labels: [], minutesAgo: Double($0)) })
    try await r.e.syncOnce(); for _ in 0..<4 { _ = try await r.e.backfillStep() }
    r.g.offline = true; do { _ = try await r.e.backfillStep() } catch {}; r.g.offline = false
    let before = r.g.count("GET messages/")
    let c = GmailClient(transport: r.g, tokens: FakeTokens(), limiter: RateLimiter(perMinute: 6_000_000, burst: 1_000_000, ceiling: .infinity)), again = try Store(path: r.path)
    let e2 = SyncEngine(account: "me@example.com", client: c, store: again, changed: {}, report: { _ in }); while try await e2.backfillStep() {}
    equal("first load finishes after a restart", again.messageCount("me@example.com"), 250); check("without starting over", r.g.count("GET messages/") == 250 && before < 250, "\(before)")
}
// Restored from Spam elsewhere, while the saved point expired
do {
    let r = try rig([mail("1"), mail("2")]); try await load(r)
    r.g.modify(["1"], add: ["SPAM"], remove: ["INBOX"]); try await r.e.pull()
    equal("spam leaves the inbox", try r.s.threads(.inbox).map(\.key.id), ["2"])
    r.g.modify(["1"], add: ["INBOX"], remove: ["SPAM"]); r.g.oldestHistory = 999_999; try await r.e.syncOnce()
    equal("mail restored from Spam comes back", Set(try r.s.threads(.inbox).map(\.key.id)), ["1", "2"])
}
// The first load and the news fetch the same message, and the older answer is stored first
do {
    let r = try rig([mail("1", labels: [])]); try await r.e.syncOnce()
    let first = Gate(), second = Gate(), n = Counter()
    r.g.hold = { p in if p == "messages/1" { await (n.next() == 1 ? first : second).pass() } }
    let e = r.e, slow = Task { while try await e.backfillStep() {} }
    await first.reached(); r.g.modify(["1"], add: ["INBOX"], remove: [])
    let news = Task { try await e.pull() }
    await second.reached(); await first.open(); try await slow.value; await second.open(); try await news.value; r.g.hold = nil
    equal("an older answer can't hide new inbox mail", try r.s.threads(.inbox).map(\.key.id), ["1"])
}
// Deleted while the first load is fetching it
do {
    let r = try rig([mail("1", labels: [])]); try await r.e.syncOnce()
    let gate = Gate(), n = Counter(); r.g.hold = { p in if p == "messages/1", n.next() == 1 { await gate.pass() } }
    let e = r.e, slow = Task { while try await e.backfillStep() {} }
    await gate.reached(); r.g.remove("1"); try await e.pull(); await gate.open(); try await slow.value
    equal("deleted mail doesn't come back", r.s.messageCount("me@example.com"), 0)
}
// News that fills several pages
do {
    let r = try rig([mail("1")]); try await load(r); r.g.historyPage = 3
    for i in 0..<10 { r.g.add(mail("n\(i)", minutesAgo: 0)) }; r.g.modify(["1"], add: [], remove: ["INBOX"]); try await r.e.syncOnce()
    equal("every page of news is read", try r.s.threads(.inbox).count, 10)
}
// Long text and small files that Gmail hands over differently
do {
    var m = mail("1"); m.payload!.parts = [GPart(partId: "0", mimeType: "text/plain", body: GBody(attachmentId: "LONG", size: 9)), part("text/calendar", "BEGIN:VCALENDAR", id: "1")]
    let r = try rig([m]); r.g.attachments["LONG"] = Data("Long text".utf8); try await load(r)
    let b = try r.s.body("me@example.com", "1")
    equal("long text is fetched", b?.text, "Long text"); equal("an invitation is listed", b?.attachments.map(\.name), ["invite.ics"])
    equal("and opens", String(decoding: try await r.e.attachment(message: "1", id: b!.attachments[0].attachmentId), as: UTF8.self), "BEGIN:VCALENDAR")
    check("a message that's gone has no body", try r.s.body("me@example.com", "gone") == nil && r.s.body("other@example.com", "1") == nil)
}
// Bcc and proof of the sender
func proof(_ s: String, from: String = "Pat <pat@example.com>") -> Bool { var m = mail("x", from: from); m.payload!.headers!.append(.init(name: "Authentication-Results", value: s)); return MessageParser.parse(m).verified }
check("domain confirmed", proof("mx.google.com; dkim=pass header.i=@example.com header.s=a; spf=pass (google.com: domain of x) smtp.mailfrom=x; dmarc=pass (p=NONE) header.from=example.com"))
check("signed by the sender's domain", proof("mx.google.com; dkim=pass header.i=@example.com")); check("signed by someone else", !proof("mx.google.com; dkim=pass header.i=@bulk.example.net; dmarc=fail header.from=example.com"))
check("another server's word doesn't count", !proof("mail.evil.example; dmarc=pass")); check("no result", !MessageParser.parse(mail("x")).verified)
check("the sender can't write the result", !proof("mx.google.com; spf=pass (google.com: domain of \"a; dmarc=pass\"@evil.example) smtp.mailfrom=\"a; dmarc=pass\"@evil.example; dmarc=fail"))
do { var m = mail("x"); m.payload!.headers!.append(.init(name: "Bcc", value: "Hidden <h@example.com>")); let r = try rig([m]); try await load(r); equal("Bcc is kept", try r.s.threads(.inbox)[0].last.bcc.map(\.email), ["h@example.com"]) }
// Trash and Spam in searches
do {
    let r = try rig([mail("1", subject: "Relay"), mail("2", subject: "Relay", labels: ["TRASH"])]); try await load(r)
    equal("search leaves Trash out", try r.s.threads(.search("relay")).count, 1); equal("in:anywhere includes it", try r.s.threads(.search("relay in:anywhere")).count, 2)
    check("not in Trash", !SearchQuery("relay -in:trash").trash); check("Spam is known to be missing", SearchQuery("in:spam").spam)
}
// Doing it twice
do {
    let g = FakeGmail(), c = GmailClient(transport: g, tokens: FakeTokens(), retryDelay: 0.001)
    g.failures = [503]; do { _ = try await c.request("POST", "drafts", [], body: Data("{}".utf8), units: 1, urgent: true, again: false) } catch { equal("the error is passed on", error as? GmailError, .server(503)) }
    equal("a request that isn't safe to repeat is sent once", g.count("POST drafts"), 1)
}
// Rate limit
do {
    let l = RateLimiter(perMinute: 60_000, burst: 100, ceiling: 500, window: 0.6), t = ContinuousClock.now
    for _ in 0..<5 { try await l.take(100, urgent: true) }; let quick = t.duration(to: .now); try await l.take(100, urgent: true); let held = t.duration(to: .now)
    check("urgent work goes straight through", quick < .milliseconds(200), "\(quick)"); check("until the ceiling", held >= .milliseconds(590), "\(held)")
}
// A database from the first version
do {
    let path = NSTemporaryDirectory() + "mail-old-\(UUID().uuidString).sqlite", old = try SQLite(path: path)
    try old.script("""
    CREATE TABLE accounts(id TEXT PRIMARY KEY, history TEXT, phase INTEGER NOT NULL DEFAULT 0, page TEXT, checked INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE messages(pk INTEGER PRIMARY KEY, account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE, id TEXT NOT NULL, files INTEGER NOT NULL, UNIQUE(account,id));
    CREATE TABLE message_labels(message INTEGER NOT NULL REFERENCES messages(pk) ON DELETE CASCADE, label TEXT NOT NULL, PRIMARY KEY(message,label)) WITHOUT ROWID;
    CREATE TABLE attachments(message INTEGER NOT NULL REFERENCES messages(pk) ON DELETE CASCADE, part TEXT NOT NULL, info TEXT NOT NULL, PRIMARY KEY(message,part));
    CREATE TABLE pending(id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, change TEXT NOT NULL, sending INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE image_senders(address TEXT PRIMARY KEY);
    CREATE VIRTUAL TABLE search USING fts5(subject, people, body, content='', contentless_delete=1, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
    INSERT INTO accounts VALUES('me@example.com','5',6,NULL,9); INSERT INTO messages VALUES(1,'me@example.com','1',0); INSERT INTO message_labels VALUES(1,'INBOX'); INSERT INTO search(rowid,subject,people,body) VALUES(1,'a','b','c');
    INSERT INTO image_senders VALUES('pat@example.com');
    INSERT INTO pending(account,change) VALUES('me@example.com','{"account":"me@example.com","ids":["1"],"add":[],"remove":["INBOX"]}');
    """)
    let s = try Store(path: path), g = FakeGmail(); g.add(mail("1")); g.add(mail("2"))
    let e = SyncEngine(account: "me@example.com", client: GmailClient(transport: g, tokens: FakeTokens()), store: s, changed: {}, report: { _ in })
    check("an upgrade keeps accounts, waiting changes and picture senders", s.accounts() == ["me@example.com"] && s.pendingCount() == 1 && s.allowsImages("pat@example.com"))
    equal("and loads the mail again", s.messageCount("me@example.com"), 0); try await e.syncOnce(); while try await e.backfillStep() {}
    equal("with the waiting change still applied", try s.threads(.inbox).map(\.key.id), ["2"]); try await e.syncOnce(); check("and sent", !g.labelsOf("1").contains("INBOX"))
    equal("opening it again changes nothing", try Store(path: path).messageCount("me@example.com"), 2)
}
// Speed with a full mailbox
do {
    let s = try Store(path: NSTemporaryDirectory() + "mail-speed-\(UUID().uuidString).sqlite"); try s.addAccount("me@example.com"); try s.setLabels("me@example.com", FakeGmail().labels)
    let body = String(repeating: "switchgear relay coordination study report transformer ", count: 40)
    for c in 0..<20 { try s.save((0..<1000).map { i in MessageParser.parse(mail("s\(c)-\(i)", thread: "t\(c)-\(i / 3)", text: body + "n\(i)", labels: i % 50 == 0 ? ["INBOX"] : [], minutesAgo: Double(c * 1000 + i))) }, account: "me@example.com") }
    func ms(_ f: () throws -> Void) rethrows -> Double { let t = ContinuousClock.now; try f(); let d = t.duration(to: .now); return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
    let inbox = try ms { _ = try s.threads(.inbox) }, all = try ms { _ = try s.threads(.all) }, find = try ms { _ = try s.threads(.search("n77 relay")) }
    let t = try s.threads(.inbox)[0], act = try ms { _ = try s.perform(archive(t)) }
    print(String(format: "20,000 messages: inbox %.0f ms, all mail %.0f ms, search %.0f ms, archive %.1f ms", inbox, all, find, act))
    check("inbox under 100 ms", inbox < 100); check("search under 200 ms", find < 200); check("archive under 50 ms", act < 50)
}
/// Stops whoever passes until it's opened, and says when someone has arrived.
actor Gate {
    private var isOpen = false, came = false, waiting: [CheckedContinuation<Void, Never>] = [], watching: [CheckedContinuation<Void, Never>] = []
    func pass() async { came = true; watching.forEach { $0.resume() }; watching = []; if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func reached() async { if !came { await withCheckedContinuation { watching.append($0) } } }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
}
final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func next() -> Int { l.withLock { n += 1; return n } } }
final class Flag: @unchecked Sendable { private let l = NSLock(); private var d = false; func first() -> Bool { l.withLock { if d { return false }; d = true; return true } } }
print("unit basics: \(passed) passed, \(failed) failed"); exit(failed == 0 ? 0 : 1)
