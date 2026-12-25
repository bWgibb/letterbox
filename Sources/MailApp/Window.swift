import AppKit
import MailCore

/// A short list to choose a label from.
@MainActor final class Picker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let panel: NSPanel, field = NSTextField(), table = NSTableView(), items: [(String, Bool)], done: (String, Bool) -> Void
    private var shown: [(String, Bool)] = []
    private static var current: Picker?
    static func show(_ prompt: String, _ items: [(String, Bool)], over w: NSWindow, _ done: @escaping (String, Bool) -> Void) { current?.close(); current = Picker(prompt, items, w, done) }
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private init(_ prompt: String, _ items: [(String, Bool)], _ w: NSWindow, _ done: @escaping (String, Bool) -> Void) {
        self.items = items; self.done = done
        panel = Panel(contentRect: NSRect(x: w.frame.midX - 190, y: w.frame.midY - 40, width: 380, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        let v = Box(Ink.pane, radius: 12); v.edge = Ink.edge
        panel.contentView = v; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        field.frame = NSRect(x: 14, y: 264, width: 352, height: 24); field.autoresizingMask = [.minYMargin]; field.placeholderString = prompt; field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = .systemFont(ofSize: 15); field.delegate = self
        // Box counts from the top, so the field goes first.
        field.frame.origin.y = 12
        table.addTableColumn(NSTableColumn(identifier: .init("c"))); table.headerView = nil; table.backgroundColor = .clear; table.rowHeight = 28; table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(clicked); table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let s = NSScrollView(frame: NSRect(x: 6, y: 44, width: 368, height: 250)); s.documentView = table; s.drawsBackground = false; s.hasVerticalScroller = true
        v.addSubview(field); v.addSubview(s); filter(); w.addChildWindow(panel, ordered: .above); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(field)
        NotificationCenter.default.addObserver(self, selector: #selector(lost), name: NSWindow.didResignKeyNotification, object: panel)
    }
    @objc private func lost() { close() }
    private func close() { NotificationCenter.default.removeObserver(self); panel.parent?.removeChildWindow(panel); panel.orderOut(nil); if Self.current === self { Self.current = nil } }
    private func filter() { let q = field.stringValue.lowercased(); shown = items.filter { q.isEmpty || $0.0.lowercased().contains(q) }; table.reloadData(); if !shown.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) } }
    private func choose() { let r = table.selectedRow; guard shown.indices.contains(r) else { return }; let i = shown[r]; close(); done(i.0, i.1) }
    @objc private func clicked() { choose() }
    func controlTextDidChange(_ n: Notification) { filter() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)): let r = max(0, min(shown.count - 1, table.selectedRow + (s == #selector(NSResponder.moveDown(_:)) ? 1 : -1))); if !shown.isEmpty { table.selectRowIndexes([r], byExtendingSelection: false); table.scrollRowToVisible(r) }
        case #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false }
        return true
    }
    func numberOfRows(in t: NSTableView) -> Int { shown.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? { let v = NSTableCellView(), l = label((shown[r].1 ? "✓  " : "     ") + shown[r].0); l.frame = NSRect(x: 8, y: 5, width: 330, height: 18); v.addSubview(l); return v }
}

final class MailWindow: NSWindow {
    /// Returns true when the key was used.
    var key: (NSEvent) -> Bool = { _ in false }
    override func sendEvent(_ e: NSEvent) { if e.type == .keyDown, key(e) { return }; super.sendEvent(e) }
}

@MainActor final class WindowController: NSObject, NSWindowDelegate, NSSplitViewDelegate {
    let model: Model, window: MailWindow, list: ListController, thread: ThreadController
    private var keys = KeyReader(), side: [(MailView?, SideButton)] = [], accountButton: SideButton!, outbox: SideButton!, scheduled: SideButton!, statusDot = Box(nil, radius: 3.5), toast = label("", 12.5), toastBox = Box(Ink.chip, radius: 9), toastTask: Task<Void, Never>?
    private let split = NSSplitView(), body = NSView(), help = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: true)
    private var was: MailLayout?, wasOpen = false
    private final class Split: NSSplitView { override var dividerColor: NSColor { Ink.page } }

    init(_ m: Model) {
        model = m; list = ListController(m); thread = ThreadController(m)
        window = MailWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Letterbox"; window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden; window.backgroundColor = Ink.page; window.minSize = NSSize(width: 760, height: 640); window.isReleasedWhenClosed = false; window.delegate = self; window.isMovableByWindowBackground = false
        window.key = { [weak self] e in self?.press(e) ?? false }; m.mainWindow = window
        build()
        m.onList = { [weak self] in self?.list.refresh(); self?.countDrafts(); self?.arrange() }
        m.onThread = { [weak self] in self?.thread.show(); self?.arrange() }
        m.onStatus = { [weak self] in self?.showStatus() }
        m.onReview = { [weak self] in self?.thread.dock() }
        m.onLines = { [weak self] l in self?.thread.tell(l) }
        m.onFront = { [weak self] in guard let w = self?.window, NSApp.activationPolicy() == .regular else { return }; if w.isMiniaturized { w.deminiaturize(nil) }; w.orderFrontRegardless() }
        m.onPreview = { [weak self] u in self?.thread.look(u) }
        m.onPickTime = { [weak self] notes, clears, over, pick in if let self { guard self.model.hasLater else { self.model.onToast("Send Later isn't set up. It needs a server of your own"); return }; TimePicker.show(notes, clears: clears, over: over ?? self.window, pick) } }
        m.onToast = { [weak self] s in self?.say(s) }
        m.onCommand = { [weak self] id in self?.command(id) ?? false }
        arrange(); list.refresh(); showStatus()
    }
    private func build() {
        let bar = Box(Ink.sidebar), root = NSView(); window.contentView = root
        func tip(_ id: String) -> String { "\(Command.all.first { $0.id == id }!.title) (\(KeyName.pretty(model.shortcuts.keys(id).first ?? "")))" }
        func add(_ v: MailView?, _ icon: String, _ name: String, _ id: String) -> SideButton { let b = SideButton(icon, name, tip(id)) { [model] in model.run(id) }; side.append((v, b)); return b }
        top = NSStackView(views: [add(.inbox, "tray.full", "Inbox", "goInbox"), add(.drafts, "square.and.pencil", "Drafts", "goDrafts"), add(.needsUser, "exclamationmark.bubble", Status.needsUser.title, "goNeedsUser"), add(.setAside, "bookmark", "Set Aside", "goSetAside"), add(.sent, "paperplane", "Sent", "goSent"), add(.all, "archivebox", "All mail", "goAll"), add(.trash, "trash", "Trash", "goTrash"), add(nil, "tag", "Labels", "goLabel")])
        top.orientation = .vertical; top.spacing = 4
        // Only here while something is waiting, or didn't go.
        scheduled = SideButton("clock", "Scheduled", tip("goScheduled")) { [model] in model.run("goScheduled") }; scheduled.isHidden = true; top.insertArrangedSubview(scheduled, at: 2)
        accountButton = SideButton("person.2", "Both", "Switch account (⌘⇧A)") { [model] in model.run("account") }
        outbox = SideButton("exclamationmark.arrow.triangle.2.circlepath", "Outbox", "Mail that needs a look (G then O)") { [model] in model.run("goOutbox") }; outbox.isHidden = true
        for b in side.map(\.1) + [accountButton!, outbox!, scheduled!] { b.widthAnchor.constraint(equalToConstant: 70).isActive = true; b.heightAnchor.constraint(equalToConstant: 46).isActive = true }
        for v in [bar, body, toastBox, toast] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        for v in [top, outbox!, accountButton!, statusDot] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; bar.addSubview(v) }
        for v in [list.root, thread.root] { v.translatesAutoresizingMaskIntoConstraints = true; v.autoresizingMask = [.width, .height] }
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.topAnchor.constraint(equalTo: root.topAnchor), bar.bottomAnchor.constraint(equalTo: root.bottomAnchor), bar.widthAnchor.constraint(equalToConstant: 82),
            top.centerXAnchor.constraint(equalTo: bar.centerXAnchor), top.topAnchor.constraint(equalTo: bar.topAnchor, constant: 44), accountButton.centerXAnchor.constraint(equalTo: bar.centerXAnchor), accountButton.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -14),
            outbox.centerXAnchor.constraint(equalTo: bar.centerXAnchor), outbox.bottomAnchor.constraint(equalTo: accountButton.topAnchor, constant: -8),
            statusDot.trailingAnchor.constraint(equalTo: accountButton.trailingAnchor, constant: -14), statusDot.topAnchor.constraint(equalTo: accountButton.topAnchor, constant: 6), statusDot.widthAnchor.constraint(equalToConstant: 7), statusDot.heightAnchor.constraint(equalToConstant: 7),
            body.leadingAnchor.constraint(equalTo: bar.trailingAnchor), body.topAnchor.constraint(equalTo: root.topAnchor), body.bottomAnchor.constraint(equalTo: root.bottomAnchor), body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toast.centerXAnchor.constraint(equalTo: body.centerXAnchor), toast.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -60),
            toastBox.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: -14), toastBox.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: 14), toastBox.topAnchor.constraint(equalTo: toast.topAnchor, constant: -8), toastBox.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: 8)])
        toastLow = toast.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -26); toastHigh = toast.topAnchor.constraint(equalTo: root.topAnchor, constant: 36); toastLow.isActive = true
        toast.isHidden = true; toastBox.isHidden = true
    }
    var said: String { toast.stringValue }
    /// Whether the note, and each place in the sidebar, is moving or fading.
    var noteMoves: Bool { Motion.on(toast) }
    var noteShown: Bool { !toast.isHidden }
    var noteFrom: CGFloat { Motion.start(toast) }
    var placesMove: [String: CGFloat] { Dictionary((top.arrangedSubviews + [outbox!]).compactMap { $0 as? SideButton }.filter { !$0.isHidden && Motion.on($0) }.map { ($0.name, Motion.start($0)) }, uniquingKeysWith: { a, _ in a }) }
    private var top: NSStackView!, shownView: MailView?
    private var toastLow: NSLayoutConstraint!, toastHigh: NSLayoutConstraint!
    private let divider = Split()
    /// Full width shows one thing at a time; split shows both.
    private func arrange() {
        let open = model.open != nil
        if was == model.layout && wasOpen == open && !body.subviews.isEmpty { return }
        if was == .split && model.layout == .split { wasOpen = open; return }
        was = model.layout; wasOpen = open
        for v in body.subviews { v.removeFromSuperview() }
        if model.layout == .split {
            divider.isVertical = true; divider.dividerStyle = .thin; divider.delegate = self; divider.frame = body.bounds; divider.autoresizingMask = [.width, .height]
            for v in [list.root, thread.root] { v.removeFromSuperview(); divider.addArrangedSubview(v) }
            body.addSubview(divider); let w = UserDefaults.standard.double(forKey: "listWidth"); divider.setPosition(w > 0 ? w : 375, ofDividerAt: 0)
        } else { for v in [list.root, thread.root] { v.removeFromSuperview() }; let v = open ? thread.root : list.root; v.frame = body.bounds; body.addSubview(v) }
        // Moving views can leave the web view holding the keyboard.
        if !(window.firstResponder is NSText) { window.makeFirstResponder(nil) }
    }
    func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 280 }
    func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { min(620, s.bounds.width - 420) }
    func splitView(_ s: NSSplitView, shouldAdjustSizeOfSubview v: NSView) -> Bool { v !== list.root }
    func splitViewDidResizeSubviews(_ n: Notification) { if n.userInfo?["NSSplitViewDividerIndex"] != nil, model.layout == .split { UserDefaults.standard.set(list.root.frame.width, forKey: "listWidth") } }

    /// Scheduled and Outbox come and go by themselves, so the places make room for them. They don't when Alex goes somewhere: that's instant.
    private func countDrafts() {
        let all: [NSView] = top.arrangedSubviews + [outbox!], was = all.map { $0.isHidden ? nil : height($0) }, here = shownView == model.view && window.isVisible; shownView = model.view
        count(); guard here, zip(all, was).contains(where: { $0.isHidden != ($1 == nil) }) else { return }
        top.superview?.layoutSubtreeIfNeeded()
        for (v, y) in zip(all, was) where !v.isHidden { if let y { if abs(y - height(v)) > 0.5 { Motion.shift(v, from: y - height(v)) } } else { Motion.arrive(v) } }
    }
    /// How high it is in the window. Inside the stack, positions count from its own bottom, which moves when a place is added.
    private func height(_ v: NSView) -> CGFloat { v.convert(v.bounds, to: nil).minY }
    private func count() {
        side.first { $0.0 == .drafts }?.1.count = model.draftCount
        let strays = model.store.laterStrays(), ids = Set(strays.map(\.id)), jobs = model.store.laterJobs(model.account).filter { !ids.contains($0.id) }, bad = jobs.filter(\.failed).count
        scheduled.isHidden = jobs.isEmpty && model.view != .scheduled; scheduled.count = bad > 0 ? bad : jobs.count; scheduled.bad = bad > 0; scheduled.name = bad > 0 ? "Not sent" : "Scheduled"; scheduled.setSymbol(bad > 0 ? "exclamationmark.triangle" : "clock"); scheduled.on = model.view == .scheduled
        let stuck = model.store.outbox().count + strays.count + model.refused().count; outbox.isHidden = stuck == 0; outbox.count = stuck
    }
    var scheduledPlace: (name: String, count: Int, shown: Bool) { (scheduled.name, scheduled.count, !scheduled.isHidden) }
    var accountText: (String, String) { (accountButton.name, accountButton.toolTip ?? "") }
    var places: [(String, Int)] { side.map { ($0.1.name, $0.1.count) } }
    private func showStatus() {
        countDrafts()
        for (v, b) in side { b.on = v == model.view }
        if case .label = model.view { side.last?.1.on = true }
        accountButton.setSymbol(model.account == nil ? "person.2" : "person.fill"); accountButton.name = model.account.map(model.accountName) ?? (model.accounts.count == 1 ? model.accountName(model.accounts[0]) : "Both")
        var lines: [String] = [], c: NSColor?
        for a in model.accounts {
            let s: String
            switch model.statuses[a] ?? .idle { case .idle: s = "up to date"; case .loading(let n, let t): s = "loading older mail, \(n) of \(max(n, t))"; c = c ?? Ink.link; case .offline: s = "offline"; c = Ink.warn; case .signInNeeded: s = "sign in needed (⌘,)"; c = .systemRed; case .problem(let p): s = p; c = Ink.warn }
            lines.append(model.accountName(a) + ": " + s)
        }
        for a in model.known where !model.accounts.contains(a.email) { lines.append(a.name + ": not signed in (⌘,)") }
        statusDot.fill = c; accountButton.toolTip = (["Switch account (⌘⇧A)"] + lines).joined(separator: "\n")
    }
    private func say(_ s: String) {
        // The buttons for a draft sit at the bottom, so the note goes to the top then.
        let up = model.open != nil && (model.writer != nil ? !model.newestFirst : model.review != nil), comes = toast.isHidden || toastHigh.isActive != up; (up ? toastLow : toastHigh).isActive = false; (up ? toastHigh : toastLow).isActive = true
        toastTask?.cancel(); toast.stringValue = s; let both = [toastBox, toast] as [NSView]; both.forEach { $0.isHidden = s.isEmpty; Motion.stop($0) }; if s.isEmpty { return }
        // It comes in from the nearest edge. A new note over an old one only changes the words, or a run of Done would keep it moving.
        if comes { both.forEach { Motion.arrive($0, from: up ? 8 : -8) } }
        toastTask = Task {
            // One that says a message didn't go has to last until Alex looks. One about a message on its way stays until it's known what became of it.
            try? await Task.sleep(for: .seconds(s.hasPrefix("Not ") ? 12 : 5)); while ["Sending", "Scheduling"].contains(s), model.going, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            if Task.isCancelled { return }; both.forEach { Motion.fade($0) }
            try? await Task.sleep(for: .seconds(Motion.leave)); if Task.isCancelled { return }; both.forEach { $0.isHidden = true; Motion.stop($0) }
        }
    }

    // MARK: Keys
    static func name(_ e: NSEvent) -> String? {
        let f = e.modifierFlags, digit = f.contains(.command) && f.contains(.shift) ? e.characters(byApplyingModifiers: []).flatMap { $0.count == 1 && $0.first!.isNumber ? $0 : nil } : nil
        return KeyName.name(characters: e.characters ?? "", unmodified: digit ?? e.charactersIgnoringModifiers ?? "", cmd: f.contains(.command), shift: f.contains(.shift), opt: f.contains(.option), ctrl: f.contains(.control))
    }
    func press(_ e: NSEvent) -> Bool {
        if let w = model.writer, w.hasFocus(window.firstResponder) { return w.press(e) }
        guard let k = Self.name(e) else { return false }
        // Holding a key down may move or scroll, but must never archive or delete one email after another.
        if e.isARepeat, !(window.firstResponder is NSText), let id = model.shortcuts.command(k), !["next", "previous"].contains(id), !["up", "down"].contains(k) { return true }
        if window.firstResponder is NSText && !k.hasPrefix("cmd+") { return false }
        if window.firstResponder is NSText && ["cmd+z", "cmd+shift+a"].contains(k) { return false }
        return press(k)
    }
    func press(_ k: String) -> Bool {
        if model.open != nil {
            // With one email filling the window, arrows scroll it; J and K change email.
            let page: [String: Double] = ["space": 0.85, "shift+space": -0.85], arrows: [String: Double] = model.layout == .full ? ["down": 0.1, "up": -0.1] : [:]
            if let f = page[k] ?? arrows[k] {
                model.attend()
                // The draft is what Alex is reading, so it scrolls first.
                if let w = model.writer, !w.tucked { Task { if await w.ask("composeScroll(\(f))") as? Bool != true { thread.run("mailScroll(\(f))") } } } else { thread.run("mailScroll(\(f))") }
                return true
            }
        }
        switch keys.press(k, model.shortcuts) { case .command(let id): model.run(id); return true; case .waiting: return true; case .none: return false }
    }
    private func command(_ id: String) -> Bool {
        let names = Array(Set(model.store.labels().filter { l in l.user && (model.account == nil || l.account == model.account) }.map(\.name))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        switch id {
        case "search": if model.layout == .full, model.open != nil { model.setOpen(nil) }; list.openSearch()
        case "goLabel": Picker.show("Go to label", names.map { ($0, false) }, over: window) { [model] n, _ in model.go(.label(n)) }
        case "label", "move":
            let t = model.targets; guard !t.isEmpty else { return true }
            let accounts = Set(t.map(\.key.account)), all = model.store.labels().filter { $0.user && accounts.contains($0.account) }
            let on = Set(all.filter { l in t.filter { $0.key.account == l.account }.allSatisfy { $0.messages.contains { $0.labels.contains(l.id) } } }.map(\.name))
            let offer = Array(Set(all.map(\.name))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            Picker.show(id == "label" ? "Add or remove label" : "Move to", offer.map { ($0, id == "label" && on.contains($0)) }, over: window) { [model] n, was in id == "label" ? model.setLabel(n, on: !was, for: t) : model.moveTo(n, for: t) }
        case "expand": if model.open != nil { thread.run("mailExpand()") }
        case "images": Task { if let i = await thread.ask("mailBlockedID()") as? String { thread.loadPictures(i, always: false) } }
        case "shortcuts": showHelp()
        default: return false }
        return true
    }
    private func showHelp() {
        let t = NSTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 560)), s = NSMutableAttributedString(), tabs = NSMutableParagraphStyle(); tabs.tabStops = [NSTextTab(textAlignment: .left, location: 260)]; tabs.lineSpacing = 4
        for g in ["List", "Email", "Write", "Go to", "App"] {
            s.append(NSAttributedString(string: g + "\n", attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: Ink.text, .paragraphStyle: tabs]))
            for c in Command.all where c.group == g { s.append(NSAttributedString(string: "\(c.title)\t\(model.shortcuts.keys(c.id).map(KeyName.pretty).joined(separator: "   or   "))\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Ink.dim, .paragraphStyle: tabs])) }
            s.append(NSAttributedString(string: "\n"))
        }
        t.textStorage?.setAttributedString(s); t.isEditable = false; t.backgroundColor = Ink.pane; t.textContainerInset = NSSize(width: 22, height: 20); t.autoresizingMask = [.width]
        let sc = NSScrollView(); sc.documentView = t; sc.hasVerticalScroller = true; help.contentView = sc; help.title = "Keyboard shortcuts"; help.isReleasedWhenClosed = false; help.center(); present(help)
    }
}
