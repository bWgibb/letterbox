import AppKit
import MailCore
import Quartz
import WebKit

/// Pictures for mail. The web view itself has no network access.
@MainActor final class Pictures: NSObject, WKURLSchemeHandler {
    weak var model: Model?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Pictures that are part of the message being written.
    var local: ((String) -> (Data, String)?)?
    /// Messages whose pictures may load now. Checked here, not just in the page.
    var allowed = Set<String>()
    private static let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.timeoutIntervalForRequest = 15; c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]; return URLSession(configuration: c) }()

    func webView(_ w: WKWebView, start t: any WKURLSchemeTask) {
        let id = ObjectIdentifier(t)
        tasks[id] = Task {
            do {
                let (d, mime) = try await load(t.request.url!)
                guard tasks.removeValue(forKey: id) != nil else { return }
                t.didReceive(URLResponse(url: t.request.url!, mimeType: mime, expectedContentLength: d.count, textEncodingName: nil)); t.didReceive(d); t.didFinish()
            } catch { if tasks.removeValue(forKey: id) != nil { t.didFailWithError(URLError(.resourceUnavailable)) } }
        }
    }
    func webView(_ w: WKWebView, stop t: any WKURLSchemeTask) { tasks.removeValue(forKey: ObjectIdentifier(t))?.cancel() }
    func load(_ u: URL) async throws -> (Data, String) {
        let c = URLComponents(url: u, resolvingAgainstBaseURL: false)!
        if c.host == "cid" {
            let p = c.percentEncodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? "" }
            if p.count == 2, let x = local?(p[1]) { return x }
            guard p.count == 2, let model else { throw URLError(.badURL) }
            return try await model.picture(p[0], cid: p[1])
        }
        guard let i = c.queryItems?.first(where: { $0.name == "m" })?.value, allowed.contains(i), let s = c.queryItems?.first(where: { $0.name == "u" })?.value, let r = Self.safe(s) else { throw URLError(.badURL) }
        return try await Self.fetch(r)
    }
    static let limit = 20_000_000
    static func fetch(_ u: URL, session: URLSession? = nil) async throws -> (Data, String) {
        let (bytes, resp) = try await (session ?? Self.session).bytes(for: URLRequest(url: u), delegate: Redirects())
        let mime = resp.mimeType ?? ""
        guard (resp as? HTTPURLResponse)?.statusCode == 200, mime.hasPrefix("image/"), mime != "image/svg+xml", resp.expectedContentLength <= Int64(limit) else { bytes.task.cancel(); throw URLError(.cannotDecodeContentData) }
        var d = Data(); for try await b in bytes { d.append(b); if d.count > limit { bytes.task.cancel(); throw URLError(.dataLengthExceedsMaximum) } }
        return (d, mime)
    }
    /// Every hop has to pass the same test as the first address.
    final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest n: URLRequest) async -> URLRequest? { n.url.flatMap { Pictures.safe($0.absoluteString) }.map { URLRequest(url: $0) } }
    }
    /// Refuses local names and numeric addresses. A public name can still lead to a machine on Alex's own network, but that machine would need a valid certificate for the name.
    nonisolated static func safe(_ s: String) -> URL? {
        guard var c = URLComponents(string: s) ?? URLComponents(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""), let h = c.host?.lowercased(), ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.port == nil || c.port == 443 || c.port == 80 else { return nil }
        if !h.contains(".") || h.hasSuffix(".local") || h.hasSuffix(".ts.net") || h.hasSuffix(".lan") || h.contains(":") || h.range(of: #"^[\d.]+$|^0x"#, options: .regularExpression) != nil { return nil }
        c.scheme = "https"; c.port = nil; return c.url
    }
}

@MainActor final class ThreadController: NSObject, WKNavigationDelegate, WKScriptMessageHandler, @preconcurrency QLPreviewPanelDataSource {
    let model: Model, root = Box(Ink.page), subject = label("", 14, .semibold), chip = Box(Ink.chip, radius: 9), chipText = label("", 11), hover = label("", 11, .regular, Ink.dim), hoverBox = Box(Ink.chip, radius: 5), web: WKWebView, none = label("No email open", 14, .regular, Ink.dim)
    let pictures = Pictures(), review: ReviewBar
    private var placed: [NSLayoutConstraint] = [], shownWriter: Writer?
    private let world = WKContentWorld.world(name: "mail")
    func isOn(_ id: String) -> Bool { buttons[id]?.on == true }
    private var ready = false, oneTime = Set<String>(), buttons: [String: IconButton] = [:], bar: NSStackView!, preview: URL?, left: NSLayoutConstraint!, barLeft: NSLayoutConstraint!
    var link: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(_ m: Model) {
        model = m; review = ReviewBar(m)
        let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false   // scripts in mail never run
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.setURLSchemeHandler(pictures, forURLScheme: "mailimg")
        web = WKWebView(frame: .zero, configuration: c); super.init()
        pictures.model = m; web.navigationDelegate = self; web.underPageBackgroundColor = Ink.page; root.turned = { [weak web] in web?.underPageBackgroundColor = Ink.page }; web.setValue(false, forKey: "drawsBackground"); web.allowsLinkPreview = false
        let uc = c.userContentController; uc.add(self, contentWorld: world, name: "mail")
        uc.addUserScript(WKUserScript(source: Self.resource("thread.js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        func b(_ id: String, _ icon: String) -> IconButton { let t = Command.all.first { $0.id == id }!.title, x = IconButton(icon, "\(t) (\(KeyName.pretty(m.shortcuts.keys(id).first ?? "")))") { m.runOnOpen(id) }; buttons[id] = x; return x }
        bar = NSStackView(views: [b("back", "arrow.left"), b("done", "checkmark"), b("setAside", "bookmark"), b("trash", "trash"), b("unread", "envelope.badge"), b("label", "tag"), b("move", "folder"), b("layout", "rectangle.split.2x1")]); bar.spacing = 6
        for x in bar.views { x.widthAnchor.constraint(equalToConstant: 32).isActive = true; x.heightAnchor.constraint(equalToConstant: 28).isActive = true }
        for v in [bar, subject, chip, chipText, web, none, review.root, hoverBox, hover] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        left = subject.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 50); barLeft = bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 44)
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([barLeft, bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 30), left, subject.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            chipText.leadingAnchor.constraint(equalTo: subject.trailingAnchor, constant: 16), chipText.centerYAnchor.constraint(equalTo: subject.centerYAnchor), chipText.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),
            chip.leadingAnchor.constraint(equalTo: chipText.leadingAnchor, constant: -7), chip.trailingAnchor.constraint(equalTo: chipText.trailingAnchor, constant: 7), chip.centerYAnchor.constraint(equalTo: chipText.centerYAnchor), chip.heightAnchor.constraint(equalToConstant: 18),
            web.leadingAnchor.constraint(equalTo: root.leadingAnchor), web.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            review.root.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), review.root.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14), review.root.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            none.centerXAnchor.constraint(equalTo: root.centerXAnchor), none.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            hover.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16), hover.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10), hover.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            hoverBox.leadingAnchor.constraint(equalTo: hover.leadingAnchor, constant: -7), hoverBox.trailingAnchor.constraint(equalTo: hover.trailingAnchor, constant: 7), hoverBox.topAnchor.constraint(equalTo: hover.topAnchor, constant: -4), hoverBox.bottomAnchor.constraint(equalTo: hover.bottomAnchor, constant: 4)])
        placed = [web.topAnchor.constraint(equalTo: subject.bottomAnchor, constant: 10), web.bottomAnchor.constraint(equalTo: root.bottomAnchor)]; NSLayoutConstraint.activate(placed)
        hover.isHidden = true; hoverBox.isHidden = true; hover.lineBreakMode = .byTruncatingMiddle
        // Nothing loads until the block on outside addresses is in place.
        let rules = #"[{"trigger":{"url-filter":"^http"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ws"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "offline", encodedContentRuleList: rules) { [weak self] l, e in
            MainActor.assumeIsolated { guard let self, let l else { m.onToast("Mail can't be shown safely: \(e?.localizedDescription ?? "no rules")"); return }; uc.add(l); self.web.loadHTMLString(Self.resource("thread.html"), baseURL: nil) }
        }
    }
    static func resource(_ n: String) -> String { (try? String(contentsOf: Bundle.main.resourceURL!.appendingPathComponent(n), encoding: .utf8)) ?? "" }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy { !ready && a.request.url?.absoluteString == "about:blank" ? .allow : .cancel }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { ready = true; show() }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { ready = false; w.loadHTMLString(Self.resource("thread.html"), baseURL: nil) }

    /// What sits beside the email: the review bar, the message being written, or nothing. A message being written is the newest, so it goes at whichever end the newest message does.
    func dock() {
        if shownWriter !== model.writer { shownWriter = model.writer }
        let w = model.open == nil ? nil : model.writer; review.root.isHidden = w != nil || model.review == nil || model.open == nil; if !review.root.isHidden { review.show() }; w?.notice(model.review); w?.offerDone(model.canArchive)
        NSLayoutConstraint.deactivate(placed); let top = subject.bottomAnchor
        if let w {
            if w.root.superview !== root { w.root.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(w.root, positioned: .below, relativeTo: hoverBox)
                // As tall as its words, until the email needs the room.
                NSLayoutConstraint.activate([w.root.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14), w.root.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14), w.root.heightAnchor.constraint(lessThanOrEqualTo: root.heightAnchor, multiplier: 0.6)]) }
            placed = model.newestFirst
                ? [w.root.topAnchor.constraint(equalTo: top, constant: 10), web.topAnchor.constraint(equalTo: w.root.bottomAnchor, constant: 8), web.bottomAnchor.constraint(equalTo: root.bottomAnchor)]
                : [web.topAnchor.constraint(equalTo: top, constant: 10), web.bottomAnchor.constraint(equalTo: w.root.topAnchor, constant: -8), w.root.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)]
        } else { placed = [web.topAnchor.constraint(equalTo: top, constant: 10), review.root.isHidden ? web.bottomAnchor.constraint(equalTo: root.bottomAnchor) : web.bottomAnchor.constraint(equalTo: review.root.topAnchor, constant: -8)] }
        NSLayoutConstraint.activate(placed)
    }
    func show() {
        dock()
        let t = model.open, split = model.layout == .split
        for v in [bar, subject, web] as [NSView] { v.isHidden = t == nil }
        none.isHidden = t != nil; chip.isHidden = t?.status == nil; chipText.isHidden = t?.status == nil
        left.constant = split ? 16 : 50; barLeft.constant = split ? 10 : 44
        pictures.allowed = []
        guard let t else { oneTime = []; setHover(""); if ready { run("mailRender({key:'',messages:[]})") }; return }
        subject.stringValue = t.subject; if let s = t.status { chipText.stringValue = s.title; chipText.textColor = Ink.status(s) }
        buttons["done"]?.isEnabled = t.inInbox || t.aside; buttons["setAside"]?.on = model.bringsBack(t); buttons["layout"]?.isHidden = split   // the list has one
        guard ready else { return }
        let last = t.messages.last { !$0.isDraft }?.id, long = model.isLong(t), lines = long ? model.store.summaries(t.key) : [:]
        let under = t.draft?.id, messages: [[String: Any]] = t.messages.filter { m in !(m.isDraft && (model.writer?.covers(m) ?? false || model.beingSaved(m) || model.leaving.contains(m.id))) }.map { m in
            let b = (try? model.store.body(m.account, m.id)) ?? MessageBody(html: nil, text: "(This message was just replaced or deleted.)", attachments: []), to = (m.to + m.cc).map { model.own.contains($0.email.lowercased()) ? "me" : $0.display }
            if oneTime.contains(m.id) || (m.verified && model.store.allowsImages(m.from.email) && model.warning(m) == nil) { pictures.allowed.insert(m.id) }
            func line(_ k: String, _ a: [Address]) -> String? { a.isEmpty ? nil : k + ": " + a.map { $0.name.isEmpty ? $0.email : "\($0.name) <\($0.email)>" }.joined(separator: ", ") }
            var o: [String: Any] = ["id": m.id, "from": m.from.display, "to": to.prefix(4).joined(separator: ", ") + (to.count > 4 ? " and \(to.count - 4) more" : ""), "when": When.long(m.date), "snippet": m.snippet, "initials": Ink.initials(m.from), "color": Ink.face(m.from).hex,
                "unread": model.fresh.contains(m.id), "draft": m.isDraft, "review": m.id == under, "open": model.fresh.contains(m.id) || m.isDraft || m.id == last, "images": pictures.allowed.contains(m.id),
                "details": [line("From", [m.from]), line("To", m.to), line("Cc", m.cc), line("Bcc", m.bcc), "Account: " + m.account].compactMap { $0 }, "warning": model.warning(m) ?? "",
                "long": long && !m.isDraft, "line": lines[m.id] ?? "",
                "files": Self.listed(b.attachments).map { ["name": $0.name, "part": $0.partId, "size": ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file)] }]
            if m.isDraft, let j = t.jobs[m.id] { let w = j.word(m.id); o["tag"] = w.uppercased(); if w == LaterJob.waits { o["due"] = When.due(j.date) } }
            if let x = model.exitButton(m, b) { o["exit"] = x }
            if let h = b.html { o["html"] = h } else { o["text"] = b.text ?? "" }
            return o
        }
        web.callAsyncJavaScript("return mailRender(d)", arguments: ["d": ["key": t.key.account + "/" + t.key.id, "split": split, "newestFirst": model.newestFirst, "icons": Self.icons, "messages": messages] as [String: Any]], in: nil, in: world) { r in switch r { case .failure(let e): self.model.onToast("Could not show this email: \(e.localizedDescription)"); case .success: self.model.shown(t.key, draft: under) } }
    }
    /// Files to show on an email, in order. Small pictures go last: most are logos from a signature, and the real documents should come first.
    static func listed(_ a: [Attachment]) -> [Attachment] {
        let files = a.filter { !$0.inline }; func small(_ f: Attachment) -> Bool { f.mime.hasPrefix("image/") && f.size < 50_000 }
        return files.filter { !small($0) } + files.filter(small)
    }
    /// The page's icons, as pictures it can use: the list's paperclip, and an open email's buttons.
    static let icons = ["clip": "paperclip", "reply": "arrowshape.turn.up.left", "all": "arrowshape.turn.up.left.2", "forward": "arrowshape.turn.up.right"].mapValues { picture($0) }
    private static func picture(_ symbol: String) -> String {
        guard let i = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 48, weight: .medium)), let t = i.tiffRepresentation, let p = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { return "" }
        return "data:image/png;base64," + p.base64EncodedString()
    }
    /// Lines for emails already on screen fade in where the previews were.
    func tell(_ lines: [String: String]) { if ready { web.callAsyncJavaScript("mailLines(l)", arguments: ["l": lines], in: nil, in: world) { _ in } } }
    func run(_ js: String) { web.evaluateJavaScript(js, in: nil, in: world) { _ in } }
    func ask(_ js: String) async -> Any? { try? await web.callAsyncJavaScript("return " + js, arguments: [:], in: nil, contentWorld: world) }
    private func setHover(_ s: String) { hover.stringValue = s; hover.isHidden = s.isEmpty; hoverBox.isHidden = s.isEmpty }

    func loadPictures(_ id: String, always: Bool) {
        if always, let m = model.open?.messages.first(where: { $0.id == id }) {
            try? model.store.allowImages(m.from.email)
            if !m.verified { model.onToast("Pictures loaded this time. Gmail couldn't confirm who sent this, so it won't happen by itself.") }
        }
        oneTime.insert(id); show()
    }
    func userContentController(_ u: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let d = msg.body as? [String: Any], let type = d["type"] as? String else { return }
        let id = d["id"] as? String ?? "", part = d["part"] as? String ?? "", m = model.open?.messages.first { $0.id == id }
        switch type {
        case "hover": setHover(d["url"] as? String ?? "")
        case "link": if let s = d["url"] as? String, let u = URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""), ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") { if u.scheme?.lowercased() != "mailto" { link(u) } else if let l = MailLink(s.trimmingCharacters(in: .whitespacesAndNewlines)) { model.compose(l, from: model.open?.key.account) } else { model.onToast(MailLink.tooLong) } }
        case "draft": model.inspected(id, cut: d["cut"] as? Int ?? 0, blocked: d["blocked"] as? Int ?? 0)
        case "write": if let k = Letter.Kind(rawValue: part) { model.write(k, message: id) }
        case "unsubscribe": model.unsubscribe(id)
        case "images": loadPictures(id, always: d["always"] as? Bool ?? false)
        case "preview", "save":
            guard let m else { return }
            model.onToast("Getting the file")
            Task { do { let u = try await model.file(m, part: part); model.onToast(""); if type == "save" { save(u) } else { look(u) } } catch { model.onToast("Could not get the file. Check the connection and try again.") } }
        default: break
        }
    }
    func look(_ u: URL) { preview = u; let p = QLPreviewPanel.shared()!; p.dataSource = self; p.reloadData(); p.makeKeyAndOrderFront(nil) }
    private func save(_ u: URL) {
        let p = NSSavePanel(); p.nameFieldStringValue = u.lastPathComponent
        p.begin { r in guard r == .OK, let to = p.url else { return }; do { if FileManager.default.fileExists(atPath: to.path) { _ = try FileManager.default.replaceItemAt(to, withItemAt: self.copy(u)) } else { try FileManager.default.copyItem(at: u, to: to) }; try Model.mark(to); self.model.onToast("Saved " + to.lastPathComponent) } catch { self.model.onToast("Could not save: \(error.localizedDescription)") } }
    }
    private func copy(_ u: URL) throws -> URL { let t = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.copyItem(at: u, to: t); return t }
    func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { preview == nil ? 0 : 1 }
    func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> (any QLPreviewItem)! { preview.map { $0 as NSURL } }
}
