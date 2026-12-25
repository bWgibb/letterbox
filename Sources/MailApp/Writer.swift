import AppKit
import MailCore
import WebKit

/// A message being written: beside the email it answers, or in its own window.
@MainActor final class Writer: NSObject, WKNavigationDelegate, WKScriptMessageHandler, NSTextFieldDelegate, NSWindowDelegate {
    let model: Model, root = Box(Ink.pane, radius: 10), web: EditorWeb, window: MailWindow?, pictures = Pictures()
    private(set) var letter: Letter
    /// While it goes, nothing here can be changed. What goes is then exactly what was checked.
    private(set) var sending = false { didSet { if sending != oldValue { freeze(sending) } } }
    /// An agent is changing this draft, which Alex has only looked at. Until that's at Gmail nothing here can be changed, so nobody's words get lost.
    private(set) var held = false { didSet { if held != oldValue { freeze(held); buttons.forEach { $0.isEnabled = !held } } } }
    private var still: Bool { sending || held }
    /// The version the agent saved, until the editor has it.
    var next: String?
    /// An agent changed what Alex had in front of him. Send asks for a second press then, because he may not have seen it.
    private var news = false, toldNews = false
    private(set) var files: Carried
    private var source: [String: Any]
    private let world = WKContentWorld.world(name: "mail"), senders = NSPopUpButton(), status = label("", 12, .regular, Ink.dim), noted = NSTextField(wrappingLabelWithString: ""), list = NSStackView(), tools = NSStackView(), quiet: Bool
    private let hints: [String: NSTextField] = Dictionary(uniqueKeysWithValues: ["To", "Cc", "Bcc"].map { ($0, label("", 12, .regular, Ink.dim)) })
    private var beside: [String: NSLayoutConstraint] = [:], tall: NSLayoutConstraint!
    private let fields: [String: FullField] = Dictionary(uniqueKeysWithValues: ["To", "Cc", "Bcc", "Subject"].map { ($0, FullField()) })
    private var begun = false, touched = false, saving: Task<StoredDraft?, Never>?, later: Task<Void, Never>?, agreed: [String] = [], buttons: [NSButton] = [], doneButton: NSButton?, gone = false
    private(set) var ready = false
    /// Alex has moved on to another email while this one was still being saved or sent.
    private(set) var detached = false
    /// This draft's row in Drafts, if it was opened there.
    var row: MailThread?
    /// Whether that row stays while this Mac has neither the old version nor the new one.
    var keepsRow: Bool { touched || held }
    /// The draft at Gmail that has Alex's words, once they were saved.
    var savedAs: String? { if touched { pull() }; return letter.draft }
    /// The signature was below the quoted mail and is shown above it, or the quote's pictures were loose files and show in it again. So what goes is this version and not the stored one.
    private var moved = false, wantsKeys = false
    /// A draft Alex has only looked at.
    var untouched: Bool { letter.kind == .edit && !touched && !sending && !gone }
    var says: String { status.stringValue }
    private var note = "" { didSet { status.stringValue = note; peek() } }
    /// Collapsed to one line, so the email has the room. Everything that isn't that line lives in `sheet`.
    private(set) var tucked = false
    private let sheet = DropBox(); private(set) var strip: DraftStrip?
    private var full: NSLayoutConstraint!, depth: NSLayoutConstraint!
    func detach() { offers.hide(); detached = true; root.removeFromSuperview() }
    func attach() { detached = false }
    /// Off the screen because Alex sent or scheduled it, and not yet known to have gone.
    private(set) var away = false
    /// Where he was when he did.
    private(set) var from: ThreadKey?
    /// It didn't go, and Alex had moved on.
    private var unsent = false
    /// People to write to, under the field Alex is typing in.
    let offers = Suggestions()
    private var froms: [(account: String, from: Address)] = [], marks: [String: IconButton] = [:]
    /// Files on their way in. Nothing is sent while one is, or it would go without it.
    private(set) var adding = 0
    /// There's something here besides the signature.
    private var said = false
    /// Files or pictures here that aren't stored on this Mac yet.
    private var unstored = true, incoming: Task<Void, Never>?, late = false, typedIn: NSTextField?, told = Date.distantPast
    /// Alex's own changes, which were only on this Mac, opened again.
    private let resumed: Bool
    /// Alex has read that another version of this already went.
    private var knowsItWent = false
    private var deleting = false
    /// The editor will never show this one.
    private var broken = false
    /// Started by a `mailto:` link. `idle` means Alex hasn't done anything with it.
    var linked = false
    var idle: Bool { !touched && !sending && !gone }
    /// Who it was to and what it was about before Alex touched it.
    private let first: [String]
    private static func heads(_ l: Letter) -> [String] { [l.to, l.cc, l.bcc].map { MessageParser.addresses($0).map(\.email).filter(Suggest.whole).joined(separator: ",").lowercased() } + [l.subject.trimmingCharacters(in: .whitespaces)] }

    init(_ m: Model, _ l: Letter, _ c: Carried, _ s: [String: Any], alone: Bool, quiet q: Bool = false, resumed again: Bool = false) {
        quiet = q; model = m; letter = l; files = c; source = s; resumed = again; first = Self.heads(l)
        let cfg = WKWebViewConfiguration(); cfg.websiteDataStore = .nonPersistent(); cfg.defaultWebpagePreferences.allowsContentJavaScript = false; cfg.setURLSchemeHandler(pictures, forURLScheme: "mailimg")
        web = EditorWeb(frame: .zero, configuration: cfg)
        window = alone ? MailWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false) : nil
        super.init()
        pictures.model = m; pictures.local = { [weak self] id in self?.files.picture(id) }; web.navigationDelegate = self; web.setValue(false, forKey: "drawsBackground"); web.allowsLinkPreview = false; web.setAccessibilityLabel("Message")
        cfg.userContentController.add(self, contentWorld: world, name: "mail"); cfg.userContentController.addUserScript(WKUserScript(source: ThreadController.resource("compose.js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        web.dropped = { [weak self] p in self?.take(p) ?? false }; sheet.dropped = web.dropped; offers.choose = { [weak self] in self?.accept() }
        if l.kind != .edit, let g = signature(l.account, l.from) { source["signature"] = g }
        touched = again; m.freshenPeople(); build(); if l.kind == .edit { fields.values.forEach { $0.isEditable = false } }   // until its words are here too
        if l.kind == .edit, m.tucked { tuck(true) }; if let e = m.engines[l.account] { let id = l.id; Task { await e.writing(id, true) } }
        web.loadHTMLString(ThreadController.resource("compose.html"), baseURL: nil)
        if let w = window {
            w.title = "New message"; w.backgroundColor = Ink.pane; w.isReleasedWhenClosed = false; w.delegate = self; w.key = { [weak self] e in self?.press(e) ?? false }
            let v = NSView(); w.contentView = v; root.frame = v.bounds; root.autoresizingMask = [.width, .height]; v.addSubview(root); w.center(); present(w); w.makeFirstResponder(fields["To"])
        }
    }
    private func build() {
        let grid = NSStackView(); grid.orientation = .vertical; grid.alignment = .leading; grid.spacing = 5
        func row(_ k: String, _ v: NSView) { let l = label(k, 12.5, .regular, Ink.dim); l.widthAnchor.constraint(equalToConstant: 52).isActive = true; let r = NSStackView(views: [l, v]); r.spacing = 6; if v !== senders { r.alignment = .firstBaseline }; grid.addArrangedSubview(r); r.widthAnchor.constraint(equalTo: grid.widthAnchor, constant: v === senders && window == nil ? -24 : 0).isActive = true; if v === senders { r.spacing = 3 } }   // a pop-up insets its words, and the collapse arrow sits beside this row
        senders.isBordered = false; senders.font = .systemFont(ofSize: 12.5); senders.refusesFirstResponder = true; senders.target = self; senders.action = #selector(hitSender); senders.setAccessibilityLabel("From")
        senders.setContentHuggingPriority(.init(200), for: .horizontal); senders.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); listSenders(); row("From", senders)
        for k in ["To", "Cc", "Bcc", "Subject"] { let f = fields[k]!; f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none; f.font = .systemFont(ofSize: 13); f.textColor = Ink.text; f.delegate = self; f.setAccessibilityLabel(k); row(k, f) }
        fields["To"]!.stringValue = letter.to; fields["Cc"]!.stringValue = letter.cc; fields["Bcc"]!.stringValue = letter.bcc; fields["Subject"]!.stringValue = letter.subject
        for (k, h) in hints {
            let f = fields[k]!; h.translatesAutoresizingMaskIntoConstraints = false; h.setContentCompressionResistancePriority(.init(200), for: .horizontal); f.superview!.addSubview(h)
            let x = h.leadingAnchor.constraint(equalTo: f.leadingAnchor); beside[k] = x; NSLayoutConstraint.activate([x, h.firstBaselineAnchor.constraint(equalTo: f.firstBaselineAnchor), h.trailingAnchor.constraint(lessThanOrEqualTo: f.trailingAnchor)]); x.priority = .init(300)   // weaker than the window holds its size, or a long list of people would push it wider than the screen
        }
        for (a, b) in [("To", "Cc"), ("Cc", "Bcc"), ("Bcc", "Subject")] { fields[a]!.nextKeyView = fields[b]! }
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 4; drawFiles()
        noted.font = .systemFont(ofSize: 12); noted.textColor = Ink.warn; noted.isHidden = true; noted.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); hint()
        func b(_ t: String, _ s: Selector) -> NSButton { let x = NSButton(title: t, target: self, action: s); x.bezelStyle = .rounded; x.refusesFirstResponder = true; buttons.append(x); return x }
        var bs = [b("Delete draft", #selector(discard))]; if letter.kind != .edit { bs.append(b("Close  Esc", #selector(hitClose))) }; if letter.thread != nil { let x = b("Send and Done  ⌘⇧↩", #selector(hitSendDone)); x.isHidden = true; doneButton = x; bs.append(x) }; if model.hasLater { bs.insert(b("Send later  ⌘⌥↩", #selector(sendLater)), at: bs.count - (letter.thread == nil ? 0 : 1)) }; let s = b("Send  ⌘↩", #selector(hitSend)); s.bezelColor = Ink.accent; bs.append(s)
        let bar = NSStackView(views: bs); bar.spacing = 8
        func t(_ id: String, _ icon: String, _ tip: String, _ go: @escaping () -> Void) -> IconButton { let x = IconButton(icon, tip, size: 13, go); x.widthAnchor.constraint(equalToConstant: 30).isActive = true; x.heightAnchor.constraint(equalToConstant: 26).isActive = true; marks[id] = x; return x }
        func c(_ id: String, _ icon: String) -> IconButton { let c = Command.all.first { $0.id == id }!, k = model.shortcuts.keys(id).first ?? ""; return t(id, icon, c.title.replacingOccurrences(of: "...", with: "") + (k.isEmpty ? "" : " (\(KeyName.pretty(k)))")) { [weak self] in self?.tool(id) } }
        for x in [c("attach", "paperclip"), t("bold", "bold", "Bold (⌘B)") { [weak self] in self?.tool("bold") }, t("italic", "italic", "Italic (⌘I)") { [weak self] in self?.tool("italic") }, t("underline", "underline", "Underline (⌘U)") { [weak self] in self?.tool("underline") }, c("bullets", "list.bullet"), c("numbers", "list.number"), c("link", "link"), status] as [NSView] { tools.addArrangedSubview(x) }
        tools.spacing = 2; tools.setCustomSpacing(10, after: marks["attach"]!); tools.setCustomSpacing(12, after: marks["link"]!); status.setContentHuggingPriority(.init(1), for: .horizontal); status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let under = NSStackView(views: [noted, list]); under.orientation = .vertical; under.alignment = .leading; under.spacing = 5
        // Weak enough that a long message never makes the window grow.
        tall = web.heightAnchor.constraint(equalToConstant: 130); tall.priority = .init(450); tall.isActive = window == nil
        let least = web.heightAnchor.constraint(greaterThanOrEqualToConstant: 90); least.priority = .init(700); least.isActive = true   // many people never hide the words, unless there's no room for both
        for v in [grid, web, under, tools, bar] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; sheet.addSubview(v) }
        sheet.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(sheet); full = sheet.bottomAnchor.constraint(equalTo: root.bottomAnchor); depth = sheet.heightAnchor.constraint(equalToConstant: 0); depth.priority = .init(900)
        NSLayoutConstraint.activate([sheet.topAnchor.constraint(equalTo: root.topAnchor), sheet.leadingAnchor.constraint(equalTo: root.leadingAnchor), sheet.trailingAnchor.constraint(equalTo: root.trailingAnchor), full])
        if window == nil { addStrip() }
        NSLayoutConstraint.activate([grid.topAnchor.constraint(equalTo: sheet.topAnchor, constant: 12), grid.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 18), grid.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -18),
            web.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 6), web.leadingAnchor.constraint(equalTo: sheet.leadingAnchor), web.trailingAnchor.constraint(equalTo: sheet.trailingAnchor), web.bottomAnchor.constraint(equalTo: under.topAnchor, constant: -4),
            under.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 18), under.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -18), list.trailingAnchor.constraint(lessThanOrEqualTo: under.trailingAnchor), under.bottomAnchor.constraint(equalTo: tools.topAnchor, constant: -4),
            tools.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 10), tools.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -18), tools.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -4),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: sheet.leadingAnchor, constant: 18), bar.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -14), bar.bottomAnchor.constraint(equalTo: sheet.bottomAnchor, constant: -10)])
    }
    private func addStrip() {
        let key = KeyName.pretty(model.shortcuts.keys("foldDraft").first ?? ""), fold = IconButton("chevron.up", "Collapse draft (\(key))", size: 12) { [weak self] in self?.tuck(true) }, s = DraftStrip("Open draft (\(key))") { [weak self] in self?.tuck(false) }
        strip = s; s.isHidden = true; sheet.addSubview(fold); root.addSubview(s); for v in [fold, s] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([fold.topAnchor.constraint(equalTo: sheet.topAnchor, constant: 6), fold.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -10), fold.widthAnchor.constraint(equalToConstant: 28), fold.heightAnchor.constraint(equalToConstant: 26),
            s.topAnchor.constraint(equalTo: root.topAnchor), s.leadingAnchor.constraint(equalTo: root.leadingAnchor), s.trailingAnchor.constraint(equalTo: root.trailingAnchor)])
        short = s.bottomAnchor.constraint(equalTo: root.bottomAnchor)
    }
    private var short: NSLayoutConstraint?
    /// Collapses the draft to one line, or opens it again. Nothing about the draft itself changes.
    func tuck(_ on: Bool) {
        guard let strip, let short, on != tucked else { return }
        tucked = on; if letter.kind == .edit, !detached { model.tucked = on }
        if on, let w = root.window, hasFocus(w.firstResponder) { w.makeFirstResponder(nil) }
        // The hidden editor keeps its height, so it comes back scrolled to the same place.
        if on { full.isActive = false; depth.constant = sheet.frame.height; depth.isActive = depth.constant > 0; short.isActive = true } else { short.isActive = false; depth.isActive = false; full.isActive = true }
        sheet.isHidden = on; strip.isHidden = !on; root.edge = on ? Ink.link : nil; peek()
    }
    private func peek() {
        guard tucked, let strip else { return }
        let names = known(), to = MessageParser.addresses([letter.to, letter.cc].filter { !$0.isEmpty }.joined(separator: ", ")).map { $0.name.isEmpty ? names[$0.email.lowercased()] ?? $0.email : $0.name }
        let date = model.open?.messages.first { $0.isDraft && $0.id == source["id"] as? String }?.date
        strip.show(to: to.joined(separator: ", "), words: letter.text.split(whereSeparator: \.isWhitespace).prefix(60).joined(separator: " "), right: note.isEmpty ? date.map(When.long) ?? "" : note)
    }
    /// Names the conversation knows, by address.
    private func known() -> [String: String] {
        guard window == nil else { return [:] }   // a message of its own has no conversation. The email behind it could put a familiar name beside a stranger's address
        let people = (model.open?.messages ?? []).flatMap { [$0.from] + $0.to + $0.cc }.filter { !$0.name.isEmpty && !$0.name.contains("@") }
        return Dictionary(people.map { ($0.email.lowercased(), $0.name) }, uniquingKeysWith: { a, _ in a })
    }
    /// Names the conversation knows for addresses that have none. Shown beside the field, because they aren't part of the message.
    private func hint() {
        let names = known()
        for (k, h) in hints {
            beside[k]?.constant = ceil((fields[k]!.stringValue as NSString).size(withAttributes: [.font: fields[k]!.font!]).width) + 16
            h.stringValue = MessageParser.addresses(fields[k]!.stringValue).filter { $0.name.isEmpty }.compactMap { names[$0.email.lowercased()] }.joined(separator: ", ")
        }
    }
    /// What to notice before a stored draft goes.
    func notice(_ r: Review?) {
        guard untouched, let r else { noted.isHidden = true; return }
        let n = (news ? ["An agent changed this draft while you had it open"] : []) + r.notes + (r.others > 0 ? ["This email has \(r.others) other draft\(r.others == 1 ? "" : "s"). Go to Drafts to see each one"] : [])
        noted.stringValue = n.map { $0 + "." }.joined(separator: " "); noted.isHidden = n.isEmpty
    }
    /// What a field says, with any name shown beside it.
    func shows(_ k: String) -> String { k == "From" ? senders.titleOfSelectedItem ?? "" : fields[k]!.stringValue + " " + (hints[k]?.stringValue ?? "") }
    /// Send and Done only shows when there's mail here to archive.
    func offerDone(_ on: Bool) { doneButton?.isHidden = !on }
    var offersDone: Bool { doneButton?.isHidden == false }
    var notices: String { noted.isHidden ? "" : noted.stringValue }
    @objc private func look(_ b: NSButton) { guard files.files.indices.contains(b.tag) else { return }; do { model.onPreview(try Model.carried(files.files[b.tag], files.names[b.tag])) } catch { model.onToast("Could not open the file: \(error.localizedDescription)") } }
    /// This draft is the one being written, so it isn't also shown for review.
    func covers(_ d: MailMessage) -> Bool { if touched { pull() }; return d.account == letter.account && (d.id == letter.version || d.id == letter.replaces || (letter.kind == .edit && d.id == source["id"] as? String) || (letter.draft != nil && (try? model.store.draft(d.account, message: d.id))??.id == letter.draft)) }
    func hasFocus(_ r: NSResponder?) -> Bool { if let t = r as? NSTextView, t.isFieldEditor { return (t.delegate as? NSView)?.isDescendant(of: root) ?? false }; return (r as? NSView)?.isDescendant(of: root) ?? false }
    func focus() { tuck(false); let w = root.window; if let window { present(window) }; if letter.to.isEmpty, letter.kind != .edit { w?.makeFirstResponder(fields["To"]) } else { w?.makeFirstResponder(web); Task { _ = await ask("composeFocus()") } } }

    // MARK: The page
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { !begun && a.request.url?.absoluteString == "about:blank" ? .allow : .cancel }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { if !ready { broken = true }; note = "The editor stopped. Close this and open the draft again."; buttons.last?.isEnabled = false }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard !begun else { return }; begun = true
        web.callAsyncJavaScript("return composeOpen(d)", arguments: ["d": source], in: nil, in: world) { r in
            guard !self.gone else { return }
            guard case .success(let v) = r, let d = v as? [String: Any] else { self.broken = true; self.note = "The editor could not open this"; return }
            let lost = self.resumed ? [] : d["lost"] as? [String] ?? []
            if self.quiet || self.news, !lost.isEmpty { if let i = self.source["id"] as? String { self.model.sealed.insert(i) }; self.finish(); return }
            if self.letter.kind == .edit, !lost.isEmpty, self.detached || !self.model.confirm("Editing changes this draft", "The editor can't keep \(lost.joined(separator: " or ")). You can still send the draft unchanged.", "Edit anyway") { self.end(); return }
            self.take(d); self.fitSignature(); self.moved = d["moved"] as? Bool ?? false || self.source["mended"] != nil; self.ready = true; if self.wantsKeys || (!self.quiet && (self.root.window?.isVisible == true || self.window == nil)) { self.focus() }
            self.fields.values.forEach { $0.isEditable = true }; self.readFields(); self.wantsKeys = false; if self.held { self.held = false; self.note = "" }
            // Nothing typed yet means nothing to save. What was typed while the editor loaded is stored only now, with the words it belongs to.
            if self.touched { self.changed() } else if !self.linked { do { try self.model.store.keep(self.letter, self.files, saved: true); self.unstored = false } catch { self.note = Self.full(error) } }
            if self.letter.kind == .edit, self.model.writer === self { self.model.drawn = self.source["id"] as? String }
            self.model.onReview()
        }
    }
    private func take(_ d: [String: Any]) { letter.html = d["html"] as? String ?? ""; letter.text = d["text"] as? String ?? ""; letter.quoteHTML = d["quoteHTML"] as? String ?? ""; letter.quoteText = d["quoteText"] as? String ?? ""; said = d["said"] as? Bool ?? true; peek() }
    func ask(_ js: String) async -> Any? { try? await web.callAsyncJavaScript("return " + js, arguments: [:], in: nil, contentWorld: world) }
    func userContentController(_ u: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let d = msg.body as? [String: Any] else { return }
        if d["type"] as? String == "height" { if let h = d["height"] as? Double { tall.constant = max(130, h) }; return }
        switch d["type"] as? String {
        case "changed": if !sending, !gone { take(d); changed() }
        case "touched": if ready, !gone { touched = true }   // the words follow when Alex pauses, but from now on nothing may replace this
        case "marks": let on = d["on"] as? [String] ?? []; for (k, b) in marks { b.on = on.contains(k) }
        case "files":
            // The page says this a moment after Alex pressed the keys, so make sure it's still the same thing.
            let p = web.pasted; web.pasted = nil
            if held { tell("An agent is changing this draft. Paste that again in a moment.") } else if sending { late = true } else if let p, p.at.timeIntervalSinceNow > -5, p.count != web.board.changeCount { tell("The clipboard changed before that was pasted. Copy it again.") } else if !gone { take(web.board) }
        case "lost": tell("Pictures don't come along with copied text. Copy each one by itself.")
        default: break }
    }
    /// Something Alex should read, so news about saving doesn't replace it at once.
    func tell(_ s: String) { note = s; told = Date() }
    private func saved(_ s: String) { if told.timeIntervalSinceNow < -6 { note = s } }
    /// Fills in a field as if Alex had typed it.
    func set(_ k: String, _ v: String) { fields[k]!.stringValue = v; readFields(); changed() }
    func controlTextDidChange(_ n: Notification) { guard !still, !gone else { return }; readFields(); changed(); offer(n.object as? NSTextField) }
    func controlTextDidEndEditing(_ n: Notification) { offers.hide() }
    private func readFields() { letter.to = fields["To"]!.stringValue; letter.cc = fields["Cc"]!.stringValue; letter.bcc = fields["Bcc"]!.stringValue; letter.subject = fields["Subject"]!.stringValue; hint(); peek() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if offers.isShown {
            switch s {
            case #selector(NSResponder.moveDown(_:)): offers.move(1); return true
            case #selector(NSResponder.moveUp(_:)): offers.move(-1); return true
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): if offers.picked != nil { accept(); return true }; offers.hide()
            case #selector(NSResponder.cancelOperation(_:)): offers.hide(); return true
            default: break }
        }
        if c === fields["Subject"], s == #selector(NSResponder.insertTab(_:)) || s == #selector(NSResponder.insertNewline(_:)) { root.window?.makeFirstResponder(web); Task { _ = await ask("composeFocus()") }; return true }
        return false
    }

    // MARK: People
    /// Offers people for the entry Alex is typing.
    private func offer(_ f: NSTextField?) {
        guard let f, let k = ["To", "Cc", "Bcc"].first(where: { fields[$0] === f }), let t = f.currentEditor() as? NSTextView else { return }
        let cursor = t.selectedRange().location, e = Suggest.entry(t.string, at: cursor), others = (t.string as NSString).replacingCharacters(in: e.range, with: "")
        let typed = e.typed.trimmingCharacters(in: .whitespacesAndNewlines)   // a space after a whole address doesn't make it half of another
        guard t.selectedRange().length == 0, !typed.isEmpty else { offers.hide(); return }
        let on = Set((["To", "Cc", "Bcc"].filter { $0 != k }.map { fields[$0]!.stringValue } + [others]).flatMap(MessageParser.addresses).map { $0.email.lowercased() } + [letter.from.email.lowercased()])
        let p = Suggest.find(typed, in: model.people, account: letter.account, without: on)
        // A whole address may belong to someone new. Only the same one is taken by Return or Tab.
        let pick = Suggest.whole(typed) ? p.firstIndex { $0.email.caseInsensitiveCompare(typed) == .orderedSame } : 0
        let at = t.firstRect(forCharacterRange: NSRange(location: e.range.location, length: 0), actualRange: nil), x = f.window.map { f.convert($0.convertPoint(fromScreen: at.origin), from: nil).x } ?? 0
        offers.show(p, pick: pick, under: f, from: max(0, min(f.bounds.width - 60, x)))
    }
    /// Puts the person in place of what Alex typed, ready for the next one.
    private func accept() {
        guard let p = offers.picked, let f = ["To", "Cc", "Bcc"].compactMap({ fields[$0] }).first(where: { $0.currentEditor() != nil }), let t = f.currentEditor() as? NSTextView else { offers.hide(); return }
        let e = Suggest.entry(t.string, at: t.selectedRange().location), more = e.range.location + e.range.length < (t.string as NSString).length
        offers.hide(); t.insertText(p.address.typed + (more ? "" : ", "), replacementRange: e.range); offers.hide()
    }

    // MARK: From and signature
    private func signature(_ a: String, _ f: Address) -> String? { model.store.sendAs(a).first { $0.email.lowercased() == f.email.lowercased() }?.signature.flatMap { $0.isEmpty ? nil : $0 } }
    /// A new message can go from any address Alex has. A reply stays in the mailbox its conversation is in.
    private func listSenders() {
        froms = (letter.kind == .new ? model.accounts : [letter.account]).flatMap { a in let all = model.store.sendAs(a); return (all.isEmpty ? [nil] : all.map { $0 }).map { (a, model.sender(a, $0)) } }
        // What the draft already says stays as it is, name and all.
        if let i = froms.firstIndex(where: { $0.account == letter.account && $0.from.email.lowercased() == letter.from.email.lowercased() }) { froms[i].from = letter.from } else { froms.insert((letter.account, letter.from), at: 0) }
        senders.removeAllItems(); for f in froms { senders.menu!.addItem(NSMenuItem(title: ReviewBar.people([f.from]), action: nil, keyEquivalent: "")) }
        senders.selectItem(at: froms.firstIndex { $0.account == letter.account && $0.from == letter.from } ?? 0); senders.isEnabled = froms.count > 1; (senders.cell as? NSPopUpButtonCell)?.arrowPosition = froms.count > 1 ? .arrowAtBottom : .noArrow
    }
    var offersFrom: [String] { froms.map(\.from.email) }
    @objc private func hitSender() { send(from: senders.indexOfSelectedItem) }
    func send(from i: Int) {
        guard froms.indices.contains(i), ready, !still, !gone else { listSenders(); return }
        let to = froms[i], was = letter; guard to.account != was.account || to.from != was.from else { return }
        let old = signature(was.account, was.from), new = signature(to.account, to.from)
        if to.account != was.account, !move(to: to.account, from: to.from) { listSenders(); return }
        letter.from = to.from; senders.selectItem(at: i); changed()
        // Only after the words are safe, because the page answers later.
        Task { if let d = await page("return composeSignature(html, add, was)", ["html": new ?? "", "add": was.kind != .edit && old == nil, "was": old ?? ""]) as? [String: Any], !gone, !sending { take(d); changed(); if d["kept"] as? Bool == true { tell("The signature was changed by hand, so it stays as it is") } } }
    }
    /// The message goes on in another mailbox, as a new draft there. The one in the first mailbox goes to Trash.
    /// False if it couldn't be stored there. Then nothing has changed.
    private func move(to a: String, from f: Address) -> Bool {
        let was = letter.id, e = model.engines[letter.account]; var l = letter
        l.id = UUID().uuidString; l.account = a; l.from = f; l.draft = nil; l.version = nil; l.unsure = false; l.thread = nil; l.line = nil; l.parted = nil
        do { try model.store.move(was, to: l, files) } catch { note = Self.full(error); model.onToast(note); return false }
        later?.cancel(); letter = l; unstored = false; let busy = saving; saving = nil
        if let n = model.engines[a] { Task { await n.writing(l.id, true) } }; Task { _ = await busy?.value; await e?.abandon(letter: was) }
        return true
    }
    /// The signature was read before Gmail said what it is, so it may have changed or only just arrived.
    private func fitSignature() { if letter.kind != .edit, (source["signature"] as? String) != signature(letter.account, letter.from) { let g = signature(letter.account, letter.from) ?? ""; Task { if let d = await page("return composeSignature(html, true, was)", ["html": g, "was": source["signature"] as? String ?? ""]) as? [String: Any], !gone, !sending { take(d) } } } }

    // MARK: Files and formatting
    private func drawFiles() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }; let names = files.names; list.isHidden = names.isEmpty
        for start in stride(from: 0, to: names.count, by: 3) {
            let row = NSStackView(); row.spacing = 2; list.addArrangedSubview(row)
            for i in start..<min(start + 3, names.count) {
                let n = names[i], x = NSButton(title: n + "  " + ByteCountFormatter.string(fromByteCount: Int64(Carried.size(files.files[i])), countStyle: .file), target: self, action: #selector(look(_:))), y = IconButton("xmark", "Remove " + n, size: 10) { [weak self] in self?.drop(file: i) }
                x.tag = i; x.bezelStyle = .rounded; x.controlSize = .small; x.refusesFirstResponder = true; x.toolTip = "Preview " + n; x.lineBreakMode = .byTruncatingMiddle; x.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                y.widthAnchor.constraint(equalToConstant: 20).isActive = true; y.heightAnchor.constraint(equalToConstant: 20).isActive = true; row.addArrangedSubview(x); row.addArrangedSubview(y); row.setCustomSpacing(8, after: y)
            }
        }
    }
    private func filesChanged() { letter.filesChanged = (letter.filesChanged ?? 0) + 1; unstored = true; drawFiles(); changed() }
    /// How much the files and the pictures still in the text come to.
    var load: Int { files.size(in: letter.html + letter.quoteHTML) }
    /// Brings in files one after another. Nothing is sent or closed until they're here and stored.
    private func bring(_ n: Int, _ f: @escaping @MainActor () async -> Void) { adding += n; let first = incoming; incoming = Task { await first?.value; if !gone { await f() }; adding -= n } }
    func drop(file i: Int) { guard files.files.indices.contains(i), !still, !gone else { return }; files.files.remove(at: i); filesChanged() }
    func attach(_ urls: [URL]) {
        guard ready, !gone, !urls.isEmpty else { return }; if held { tell(Self.wait); return }; if sending { model.onToast("Not attached. The message was already on its way."); return }
        note = urls.count == 1 ? "Adding \(urls[0].lastPathComponent)" : "Adding \(urls.count) files"
        bring(urls.count) { [self] in
            var why: [String] = [], some = false
            for u in urls {
                let room = Carried.limit - load, r = await Task.detached { Writer.read(u, room: room) }.value
                guard !gone else { return }
                // A picture may have come back into the text while this one was being read.
                if let p = r.part { if load + Carried.size(p) <= Carried.limit { files.files.append(p); drawFiles(); some = true } else { why.append(u.lastPathComponent + " doesn't fit any more") } } else { why.append(r.why) }
            }
            if some { filesChanged() }   // stored once, not once for each file
            if let w = why.first { tell(w); model.onToast(w) }
        }
    }
    /// A copied picture. Making a large one lighter takes a moment, so that happens on the side.
    func bring(picture d: Data) {
        guard ready, !gone else { return }; if held { tell(Self.wait); return }; if sending { late = true; return }
        bring(1) { [self] in
            let x = await Task.detached { Writer.prepared(d) }.value; guard !gone else { return }
            if let x { await place(x.data, type: x.type, width: x.width) } else { tell("That can't be pasted here") }
        }
    }
    /// Shows a picture in the text, where the cursor was.
    func place(_ d: Data, type: String, width: Int) async {
        guard ready, !sending, !gone else { return }
        guard load + d.count <= Carried.limit else { tell("That picture doesn't fit. Files on one message can't total more than \(Carried.limit / 1_000_000) MB."); return }
        let p = Carried.picture(d, type: type, name: "picture-\(files.inline.count + 1)." + (type == "image/jpeg" ? "jpg" : "png"))
        files.inline.append(p.part); letter.filesChanged = (letter.filesChanged ?? 0) + 1; unstored = true; changed(); if let d = await page("return composePicture(id, width)", ["id": p.id, "width": width]) as? [String: Any], !gone { take(d); changed() }
    }
    /// A button or key that works on the text.
    func tool(_ id: String) {
        guard ready, !still, !gone else { return }; if tucked { tuck(false) }
        switch id {
        case "attach":
            guard let w = root.window else { return }; let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = false; p.prompt = "Attach"
            p.beginSheetModal(for: w) { [weak self] r in if r == .OK { self?.attach(p.urls) } }
        case "link":
            Task { [weak self] in guard let self, let w = root.window else { return }; let d = await ask("composeLinked()") as? [String: Any]
                LinkBox.show(d?["href"] as? String ?? "", over: w) { [weak self] u in guard let self else { return }; root.window?.makeFirstResponder(web); Task { _ = await self.page("return composeLink(u)", ["u": u]) } } }
        default: root.window?.makeFirstResponder(web); Task { _ = await page("return composeFormat(c)", ["c": id]) }
        }
    }
    func page(_ js: String, _ a: [String: Any]) async -> Any? { try? await web.callAsyncJavaScript(js, arguments: a, in: nil, contentWorld: world) }

    // MARK: Saving
    /// On this Mac at once, and to Gmail when Alex pauses.
    private func changed() {
        touched = true; news = false; agreed = []; noted.isHidden = true; later?.cancel(); guard ready else { return }
        do { try store() } catch { note = Self.full(error); later = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled, !gone, !sending { changed() } }; return }
        saved("Saved on this Mac")
        later = Task { try? await Task.sleep(for: .seconds(model.savePause + pause)); if !Task.isCancelled { _ = await save() } }
    }
    /// Every save takes the files along again, so with large ones the app waits longer for Alex to stop.
    private var pause: Double { min(20, Double(load) / 1_000_000) }
    /// Files stay marked until they really are stored, so a full disk can't leave older ones in their place.
    private func store() throws { try model.store.typed(letter, unstored ? files : nil); unstored = false }
    static func full(_ e: Error) -> String { "Not saved. " + SyncEngine.reason(e) }
    struct Stopped: Error {}
    private static func why(_ e: Error) -> String {
        switch e { case SendError.refused(let w): w; case SendError.blocked(let p): p.first ?? ""; case is SendError: "It may already have gone"; default: SyncEngine.reason(e) }
    }
    /// Takes the last words from the page and stores everything, or throws. With `still`, the page takes no more typing.
    private func flush(still: Bool = false) async throws {
        guard ready, !gone else { return }
        let d = await ask(still ? "composeFreeze(true)" : "composeValue()") as? [String: Any]; guard !gone else { return }
        if still, d == nil { throw Stopped() }   // the page has gone, so what's on screen can't be known
        let was = letter; readFields(); if let d { take(d) }; if letter != was { touched = true }; if touched { try store() }
    }
    // MARK: An agent's change to the draft on screen
    private static let wait = "An agent is changing this draft. Try again in a moment."
    /// Keeps the editor still while an agent changes the stored draft. False if Alex has typed here, also if he did so just now. His words win.
    func hold() async -> Bool {
        for _ in 0..<100 where !ready && !broken && untouched { try? await Task.sleep(for: .milliseconds(50)) }
        guard ready, untouched, !held, !deleting, !detached, adding == 0 else { return false }
        held = true; note = "An agent is changing this draft"
        do { try await flush(still: true) } catch { release(); return false }
        guard untouched, !detached else { release(); return false }; return true
    }
    /// The change didn't happen, so the draft is as it was.
    func release() { guard held, !gone else { return }; held = false; note = ""; if touched { changed() } }
    /// Goes on with the version the agent saved, in the same place and with the cursor still here.
    func refill(_ l: Letter, _ c: Carried, _ s: [String: Any]) {
        let was = letter.id, e = model.engines[l.account]; try? model.store.forget(letter: was); Task { await e?.writing(was, false); await e?.writing(l.id, true) }
        wantsKeys = typedIn == nil && hasFocus(root.window?.firstResponder)
        letter = l; files = c; source = s; unstored = true; moved = false; agreed = []; next = nil; news = true; toldNews = false
        for (k, v) in [("To", l.to), ("Cc", l.cc), ("Bcc", l.bcc), ("Subject", l.subject)] { fields[k]!.stringValue = v }
        listSenders(); drawFiles(); hint(); ready = false; begun = false; web.loadHTMLString(ThreadController.resource("compose.html"), baseURL: nil)
    }
    /// What Alex should know before this goes. True if he has to press again.
    private func unseen(_ key: String) -> Bool {
        if held { note = Self.wait; return true }
        guard news, !toldNews else { return false }
        toldNews = true; if tucked { tuck(false) }; note = "An agent changed this draft while you had it open. Press \(key) again if it's right."; return true
    }
    private var quietly = false
    private func freeze(_ on: Bool) {
        // The keyboard stays in this message, so a key pressed now can't act on the email instead.
        if on { typedIn = fields.values.first { $0.currentEditor() != nil }; if typedIn != nil { root.window?.makeFirstResponder(web) } }
        fields.values.forEach { $0.isEditable = !on }; senders.isEnabled = !on && froms.count > 1
        if !on, !gone { let f = typedIn, quiet = quietly; quietly = false; Task { _ = await ask("composeFreeze(false, \(quiet))"); if let f, !gone { root.window?.makeFirstResponder(f) } } }
    }
    private func pull() { if let (l, _) = try? model.store.words(letter.id) { letter.draft = l.draft; letter.version = l.version; letter.unsure = l.unsure; letter.replaces = l.replaces; letter.thread = l.thread; letter.went = l.went; letter.parted = l.parted; letter.line = l.line; letter.refused = l.refused } }
    @discardableResult private func save() async -> StoredDraft? {
        if let s = saving { _ = await s.value }   // one at a time
        guard let e = model.engines[letter.account] else { return nil }
        let id = letter.id, t = Task { () -> StoredDraft? in
            // Alex may have moved it to another account meanwhile. Then this is no longer about what he sees.
            do { let d = try await e.save(letter: id); if letter.id == id { pull(); if !sending { saved("Saved to Gmail") } }; return d } catch { if letter.id == id { pull(); note = "Saved on this Mac. Gmail: " + SyncEngine.reason(error) }; return nil } }
        saving = t; let d = await t.value; if saving == t { saving = nil }
        return d
    }
    @objc private func hitSend() { send(done: false) }
    @objc private func hitSendDone() { send(done: true) }
    /// Asks for a time, showing anything Alex should notice first. Choosing one is his answer to that.
    @objc func sendLater() {
        if !gone, !sending, unseen("Send later") { return }
        guard ready, !sending, !gone else { return }; offers.hide()
        if adding > 0 { note = "Still adding a file. Try again in a moment."; return }
        if tucked { tuck(false); model.onToast("Here's the draft. Press Send later again to pick a time."); return }
        if cramped { return }
        Task { [weak self] in guard let self else { return }
            do { try await flush() } catch { note = Self.full(error); return }; guard !sending, !gone, !detached else { return }
            if letter.kind == .edit, !touched, !moved { if model.writer === self { model.laterReviewed() }; return }
            if let u = letter.unclear.first { note = "\"\(u)\" isn't a whole address"; return }
            let t = window == nil ? model.open : nil, people = t.map { $0.messages.filter { !$0.isDraft }.flatMap { [$0.from] + $0.to + $0.cc + $0.bcc }.map { $0.email.lowercased() } } ?? []
            let o = Outgoing(letter.raw(files), allowed: model.store.allowed(letter.account), known: people.isEmpty ? nil : Set(people))
            if let p = o.problems.first { note = p; return }
            model.onPickTime(o.notes, t.flatMap(model.clears), window) { [weak self, id = letter.id] d, done in guard let self else { return }; guard self.letter.id == id else { self.tell("Not scheduled. An agent changed this draft while you were choosing a time."); return }; self.agreed = o.notes; self.send(done: done, at: d) }
        }
    }
    /// Takes the keyboard as soon as the editor has loaded.
    func focusWhenReady() { if ready { focus() } else { wantsKeys = true } }
    func send(done: Bool, at date: Date? = nil) {
        if !gone, !sending, held || date == nil, unseen("Send") { return }
        guard ready, !sending, !gone, !deleting else { return }; offers.hide()
        if adding > 0 { note = "Still adding a file. Press Send again in a moment."; return }
        // Only what Alex can see goes.
        if tucked { tuck(false); model.onToast("Here's the draft. Press Send again to send it."); return }
        if date == nil, cramped { return }
        sending = true; later?.cancel(); if linked { touched = true }   // what a link filled in is Alex's once he sends it
        Task {
            let failed = date == nil ? "Not sent. " : "Not scheduled. "
            @MainActor func stop(_ why: String, _ then: String = "", quiet: Bool = false) {   // `then` is what to do next while the editor is still there
                let was = away; if was { comeBack() }
                if !quiet { model.cue(.stopped) }; tuck(false); note = why + then; sending = false; buttons.forEach { $0.isEnabled = true }
                if detached { unsent = true; if !quiet { model.onToast(why + " It's in Drafts.") }; Task { await close() } } else if was, !quiet { model.onToast(why + then) }
            }
            do { try await flush(still: true) } catch { stop(failed + (error is Stopped ? "The editor stopped. Close this and open the draft again." : SyncEngine.reason(error))); return }
            if late { late = false; stop(failed + "What you pasted hadn't come in yet. Paste it again."); return }
            // Nothing was changed, so the stored draft goes exactly as it is.
            if letter.kind == .edit, !touched {
                // Alex left for another email in the same instant. What he sees now isn't this draft, so it stays.
                guard model.writer === self else { sending = false; model.cue(.stopped); model.onToast("Not sent. You opened another email first, so it's still in Drafts."); await close(); return }
                if !moved { sending = false; if let date, let r = model.review, let t = model.open { model.scheduleReviewed(date, done: done, r, t) } else if date == nil { model.sendReviewed(done: done) }; return }
            }
            buttons.forEach { $0.isEnabled = false }
            if let u = letter.unclear.first { stop("\"\(u)\" isn't a whole address"); return }
            let t = model.open, here = window == nil && !detached && t != nil && (letter.thread == nil || t?.key.id == letter.thread) && t?.key.account == letter.account, next = t.flatMap { model.after($0.key) }, below = t.flatMap { model.below($0.key) }
            let people = here ? t!.messages.filter { !$0.isDraft }.flatMap { [$0.from] + $0.to + $0.cc + $0.bcc }.map { $0.email.lowercased() } : []
            let raw = letter.raw(files), o = Outgoing(raw, allowed: model.store.allowed(letter.account), known: people.isEmpty ? nil : Set(people))
            if let p = o.problems.first { stop(p); return }
            if raw.count > 35_000_000 { stop(failed + "The files and pictures are too large for Gmail. Take one out."); return }   // a forwarded message can bring more than fits
            if !o.notes.isEmpty, agreed != o.notes { agreed = o.notes; stop(o.notes.joined(separator: ". ") + ". Press Send again to send anyway."); return }
            let also = done && here ? model.doneChange(t!) : []
            // From here on only Gmail can stop it, and the words are on this Mac. So it leaves the screen now, and Alex hears when it has gone.
            if letter.kind != .edit, !touched { do { try model.store.keep(letter, unstored ? files : nil, saved: false); unstored = false } catch { stop(failed + SyncEngine.reason(error)); return } }
            note = date == nil ? "Sending" : "Scheduling"
            if detached { away = true } else { let row = here && t!.key.draft != nil && letter.kind == .edit; from = here ? t!.key : nil; clears = done && here && !row; away = true; model.depart(self, from: t, row: row, done: done && here, next: row ? next : below); model.onToast(note) }
            // Only the signature or the quote's pictures move here, so a version someone else saved meanwhile wins, as it does for any draft Alex hasn't changed.
            if letter.kind == .edit, !touched, let v = letter.replaces, let e = model.engines[letter.account], let d = try? model.store.draft(letter.account, message: v) {
                do { if try await !e.holds(d) { stop(failed, quiet: true); if date == nil { model.sendFailed(SendError.changed) } else { model.scheduleFailed(SendError.changed) }; try? await e.syncOnce(); model.reload(); return } } catch { stop(failed + SyncEngine.reason(error)); return }
            }
            if letter.draft == nil, !touched { do { try model.store.keep(letter, unstored ? files : nil, saved: false); unstored = false } catch { stop(failed + SyncEngine.reason(error)); return } }
            guard let d = await save(), let e = model.engines[letter.account] else { stop(failed + status.stringValue); return }
            // What Gmail now holds has to be what was checked above.
            let last = Outgoing(d.raw, allowed: model.store.allowed(letter.account), known: people.isEmpty ? nil : Set(people)); guard last.to == o.to, last.cc == o.cc, last.bcc == o.bcc, last.from == o.from, last.subject == o.subject, last.problems.isEmpty else { stop(failed + "The message changed while it was being saved. Look at it again."); return }
            // The save may have found out what became of the version before it.
            let fresh = last.notes.filter { !o.notes.contains($0) }; if !fresh.isEmpty { agreed = last.notes; stop(failed + fresh.joined(separator: ". ") + ".", " Press Send again to send this one too."); return }
            if o.notes.contains(Outgoing.went) { knowsItWent = true }
            if let date { await schedule(d, e, date, also) { stop($0, $1) }; return }
            do { try await e.send(d, after: also, again: knowsItWent) { [self] in finish(); model.peopleChanged(); model.reload(); model.sent(done, also) } }
            catch SendError.earlier { knowsItWent = true; stop("Not sent. " + Outgoing.went + ", from your other Mac or from \(Say.host).", " Press Send again to send this one too."); if detached { model.toldItWent.insert(d.message) }; return }   // the next press sends it, from Drafts too
            catch SendError.changed { await part(people); stop("Not sent. Someone else changed this draft, so yours is now a separate one.", " Press Send again to send it."); return }
            catch SendError.unknown { finish(); model.sendFailed(SendError.unknown); return }
            catch SendError.went { try? await e.syncOnce(); model.reload(); finish(); model.sendFailed(SendError.went); return }
            catch { stop("Not sent. " + Self.why(error)); return }
        }
    }
    /// Whether the thread it came from is hidden from the list meanwhile.
    private var clears = false
    private func landed() { away = false; if clears, let from { clears = false; model.clearing.remove(from) } }
    /// It didn't go, so Alex gets his words back: in its own window, or in the thread if he's still there. Neither takes the keyboard from what he's doing now.
    private func comeBack() {
        landed(); model.failures += 1; typedIn = nil; quietly = true
        if let window { if NSApp.activationPolicy() == .regular { window.orderFront(nil) } else { window.orderBack(nil) } } else { _ = model.takeBack(self) }
        model.reload()
    }
    private func schedule(_ d: StoredDraft, _ e: SyncEngine, _ date: Date, _ also: [Change], _ stop: @MainActor (String, String) -> Void) async {
        let job: LaterJob; do { job = try await e.schedule(d, at: date, after: also, again: knowsItWent) }
        catch SendError.earlier { knowsItWent = true; stop("Not scheduled. " + Outgoing.went + ", from your other Mac or from \(Say.host).", " Press Send later again to send this one too."); return }
        catch SendError.changed { await part([]); stop("Not scheduled. Someone else changed this draft, so yours is now a separate one.", " Press Send later again."); return }
        catch LaterError.unsure { try? await e.syncOnce(); finish(); model.scheduleFailed(LaterError.unsure); return }
        catch SendError.went { try? await e.syncOnce(); model.reload(); finish(); model.scheduleFailed(SendError.went); return }
        catch { stop("Not scheduled. " + { if case LaterError.no(let w) = $0 { return w + "." }; if case SendError.blocked(let p) = $0 { return p.first ?? "" }; return SyncEngine.reason($0) }(error), ""); return }
        // The list needs the version that was just saved before it can show it as scheduled.
        try? await e.syncOnce(); model.reload(); finish(); model.scheduled(date, job, also)
    }
    /// Someone else changed the stored draft, so this becomes one of its own. Alex is told, so that needs no second question.
    private func part(_ people: [String]) async { try? model.store.keep(letter, saved: false); _ = await save(); agreed = Outgoing(letter.raw(files), allowed: model.store.allowed(letter.account), known: people.isEmpty ? nil : Set(people)).notes }
    private func finish() { try? model.store.forget(letter: letter.id); end() }

    // MARK: Closing
    @objc private func hitClose() { Task { await close() } }
    /// Closes a draft nobody typed in.
    func drop() { gone = true; finish() }
    /// A link filled these in, so Alex has to have had the chance to see them all.
    private var cramped: Bool {
        guard linked, !toldCramped else { return false }; root.layoutSubtreeIfNeeded()
        guard !fits.all || squeeze else { return false }
        toldCramped = true; note = "Not everyone on this message fits in the window. Make it larger, or press again to go on."; return true
    }
    private var toldCramped = false
    /// Whether every field shows all it holds, and how many lines the longest one takes.
    var fits: (all: Bool, lines: Int) { (fields.values.allSatisfy(\.showsAll), Int(((fields.values.map(\.bounds.height).max() ?? 0) / 15).rounded())) }
    /// For tests: as if the window were too small.
    var squeeze = false
    /// Keeps the words. An untouched letter leaves nothing behind.
    func close() async {
        guard !gone, !sending, !deleting else { return }
        offers.hide(); while adding > 0 { try? await Task.sleep(for: .milliseconds(50)) }   // a file Alex chose stays with his words
        await load(); guard !gone, !sending else { return }
        if touched, !ready { gone = true; if !resumed { model.onToast("The editor didn't open, so nothing was changed"); finish() } else { end() }; return }
        later?.cancel()
        do { try await flush() } catch {
            // It stays until it's stored. Out of sight, it keeps trying.
            if note != Self.full(error) { note = Self.full(error); model.onToast(note) }
            if detached { Task { try? await Task.sleep(for: .seconds(5)); await close() } }; return
        }
        guard !gone, !sending else { return }; gone = true
        let empty = !said && files.files.isEmpty && letter.kind != .edit && letter.draft == nil && Self.heads(letter) == first
        if !touched { finish(); return }; if empty { try? model.store.bin(letter: letter.id); end(); return }   // a save may still be on its way
        if !letter.unclear.isEmpty { model.onToast("Gmail can't store \"\(letter.unclear[0])\" as an address, so the draft leaves it out") }
        let id = letter.id, e = model.engines[letter.account], m = model
        // If Alex opens this draft again he must see his changes, so they have to reach Gmail first.
        if letter.kind == .edit, window == nil { note = "Saving to Gmail"; if await save() != nil { try? await e?.syncOnce(); if !detached || row != nil { m.reload() } } }
        m.closing.insert(id); end()
        Task {
            await e?.writing(id, false); do { _ = try await e?.save(letter: id); try? m.store.forget(letter: id) } catch { m.onToast(unsent ? "Not sent. It's saved on this Mac, and goes to Drafts when there's a connection." : "Saved on this Mac. It goes to Gmail when there's a connection.") }
            m.closing.remove(id); try? await e?.syncOnce(); m.reload()
        }
    }
    /// What Alex changed while the editor was still loading can't be stored without the words it belongs to, so it waits for them.
    private func load() async { for _ in 0..<200 where touched && !ready && !broken && !gone { try? await Task.sleep(for: .milliseconds(50)) } }
    /// Words are on disk before the app quits; Gmail gets them now or at the next start.
    /// False if Alex would rather stay.
    func quit() async -> Bool {
        if sending { return true }
        for _ in 0..<400 where adding > 0 { try? await Task.sleep(for: .milliseconds(50)) }
        if adding > 0, !model.confirm("A file is still being added", "If you quit now, \"\(letter.subject)\" is kept without it.", "Quit anyway") { return false }
        await load(); do { try await flush() } catch { return model.confirm("Your last changes to \"\(letter.subject)\" can't be stored", SyncEngine.reason(error), "Quit anyway") }
        if untouched { try? model.store.forget(letter: letter.id) }; return true
    }
    @objc func discard() {
        guard !gone, !sending, !deleting else { return }; if held { note = Self.wait; return }
        if untouched { model.discardDrafts(); return }
        let has = said || !files.files.isEmpty
        if letter.draft == nil, letter.replaces == nil, touched, has, !model.confirm("Delete this message?", "It hasn't reached Gmail yet, so it can't be brought back.", "Delete") { return }
        deleting = true; later?.cancel()
        Task {
            try? await flush(still: true); gone = true   // his last words too, in case he wants it back
            if let s = saving { _ = await s.value }; pull()
            let id = letter.id, m = model
            guard let v = letter.version ?? (letter.kind == .edit ? letter.replaces : nil) else { try? m.store.bin(letter: id); end(); return }
            note = "Deleting"; try? await m.engines[letter.account]?.syncOnce()
            let k = detached ? nil : m.open?.key, next = k.flatMap { m.after($0) }, inRow = letter.kind == .edit && k?.draft != nil
            m.closing.insert(id); end(); if inRow { m.advance(to: next) }
            // Words that Gmail doesn't have go with the draft, in one step, so Undo brings them back.
            if !m.discard(letter: id) { m.perform([Change(account: letter.account, ids: [v], add: [Label.trash], remove: [], draft: true)], note: "Draft deleted"); try? m.store.forget(letter: id) }
            m.closing.remove(id); m.refreshReview(); m.onThread()
        }
    }
    private func end() { landed(); gone = true; offers.hide(); later?.cancel(); let id = letter.id; if let e = model.engines[letter.account] { Task { await e.writing(id, false) } }; window?.delegate = nil; window?.orderOut(nil); root.removeFromSuperview(); web.configuration.userContentController.removeAllScriptMessageHandlers(); model.ended(self) }
    func windowShouldClose(_ w: NSWindow) -> Bool { Task { await close() }; return false }

    func press(_ e: NSEvent) -> Bool { guard let k = WindowController.name(e) else { return false }; return e.isARepeat && k.hasSuffix("return") && k.hasPrefix("cmd") ? true : press(k) }
    func press(_ k: String) -> Bool {
        switch model.shortcuts.command(k) { case "send" where k.hasPrefix("cmd"): send(done: false); return true; case "sendDone" where k.hasPrefix("cmd"): send(done: true); return true; case "sendLater" where k.hasPrefix("cmd"): sendLater(); return true; case let id? where ["attach", "link", "bullets", "numbers"].contains(id) && k.hasPrefix("cmd"): tool(id); return true; default: break }
        if k == "esc", offers.isShown { offers.hide(); return true }
        if k == "esc", letter.kind == .edit, window == nil { model.run("back"); return true }   // a draft is an email like any other, so this goes back to the list
        if k == "esc" { Task { await close() }; return true }
        return false
    }
}

/// A draft collapsed to one line, like a closed message in the thread but marked as a draft. A click opens it.
final class DraftStrip: NSView {
    private let line = label("", 12.5), right = label("", 11.5, .regular, Ink.dim), run: () -> Void
    init(_ tip: String, _ run: @escaping () -> Void) {
        self.run = run; super.init(frame: .zero); toolTip = tip; setAccessibilityElement(true); setAccessibilityRole(.button)
        let face = Box(Ink.chip, radius: 13), pen = label("✎", 12), tag = Box(nil, radius: 5), word = label("DRAFT", 10.5, .semibold, Ink.link), mark = NSImageView(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))!)
        tag.edge = Ink.link; mark.contentTintColor = Ink.dim
        for v in [face, pen, tag, word, line, right, mark] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v); v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true }
        line.setContentCompressionResistancePriority(.init(1), for: .horizontal); line.setContentHuggingPriority(.init(1), for: .horizontal); right.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 46), face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), face.widthAnchor.constraint(equalToConstant: 26), face.heightAnchor.constraint(equalToConstant: 26), pen.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            tag.leadingAnchor.constraint(equalTo: face.trailingAnchor, constant: 9), word.leadingAnchor.constraint(equalTo: tag.leadingAnchor, constant: 6), tag.trailingAnchor.constraint(equalTo: word.trailingAnchor, constant: 6), tag.heightAnchor.constraint(equalToConstant: 18),
            line.leadingAnchor.constraint(equalTo: tag.trailingAnchor, constant: 8), right.leadingAnchor.constraint(equalTo: line.trailingAnchor, constant: 12), mark.leadingAnchor.constraint(equalTo: right.trailingAnchor, constant: 10), mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -17)])
    }
    required init?(coder: NSCoder) { fatalError() }
    var says: String { line.stringValue + " | " + right.stringValue }
    func show(to: String, words: String, right r: String) {
        let s = NSMutableAttributedString(), p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        func add(_ t: String, _ size: CGFloat, _ c: NSColor) { s.append(NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: c, .paragraphStyle: p])) }
        if to.isEmpty { add("to no one yet", 12, Ink.dim) } else { add("to ", 12, Ink.dim); add(to, 12.5, Ink.text) }; add("   " + words, 12, Ink.dim)
        line.attributedStringValue = s; right.stringValue = r; setAccessibilityLabel("Draft " + s.string)
    }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { run() } }
    override func accessibilityPerformPress() -> Bool { run(); return true }
}

/// A field that grows to show all of its text, so nothing Alex is about to send is past its edge.
final class FullField: NSTextField {
    init() { super.init(frame: .zero); isEditable = true; isSelectable = true; cell?.wraps = true; cell?.isScrollable = false; lineBreakMode = .byWordWrapping; maximumNumberOfLines = 0; setContentHuggingPriority(.init(240), for: .horizontal); setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
    required init?(coder: NSCoder) { fatalError() }
    private func high(_ w: CGFloat) -> CGFloat {
        let c = NSTextFieldCell(textCell: stringValue.isEmpty ? " " : stringValue); c.font = font; c.wraps = true; c.lineBreakMode = .byWordWrapping
        return ceil(c.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(w, 60), height: 100_000)).height)
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: high(bounds.width > 0 ? bounds.width : 600)) }
    override var stringValue: String { didSet { invalidateIntrinsicContentSize() } }
    override func textDidChange(_ n: Notification) { super.textDidChange(n); invalidateIntrinsicContentSize() }
    override func setFrameSize(_ s: NSSize) { let was = frame.width; super.setFrameSize(s); if s.width != was { invalidateIntrinsicContentSize() } }
    var showsAll: Bool { bounds.height >= high(bounds.width) - 1 }
}
