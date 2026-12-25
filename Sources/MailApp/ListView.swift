import AppKit
import MailCore

final class ThreadRow: NSTableCellView {
    /// The colours of the round badge and what is in it.
    var badge: (NSColor?, NSColor) { (face.fill, initials.textColor ?? .clear) }
    private let face = Box(nil, radius: 13), initials = label("", 10, .semibold, .white), dot = Box(Ink.link, radius: 3.5), names = label("", 13, .semibold), chip = Box(Ink.chip, radius: 9), chipText = label("", 11), subject = label("", 13), count = label("", 10.5, .medium, Ink.dim), countBox = Box(Ink.chip, radius: 4), pin = NSImageView(), clip = NSImageView(), preview = label("", 13, .regular, Ink.dim), time = label("", 11, .medium, Ink.dim), back = Box(nil, radius: 9)
    private var split = false
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        initials.alignment = .center; count.alignment = .center; time.alignment = .right; chipText.alignment = .center
        clip.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: "Has attachments"); clip.contentTintColor = Ink.dim
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned"); pin.contentTintColor = Ink.warn
        for i in [clip, pin] { i.symbolConfiguration = .init(pointSize: 10.5, weight: .regular) }
        for v in [back, dot, face, initials, names, chip, chipText, subject, countBox, count, pin, clip, preview, time] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    /// `done` is set while the pointer is on a row that can be archived: the circle offers Done. `aimed` means the pointer is on the circle itself.
    func show(_ t: MailThread, own: Set<String>, split: Bool, highlighted: Bool, open: Bool, checked: Bool, done: String?, aimed: Bool, later: LaterJob? = nil) {
        self.split = split
        let lit = done != nil && !open && !checked
        back.fill = checked ? Ink.selected : open ? Ink.selected : lit ? (split ? Ink.hover : Ink.pane) : highlighted ? (split ? Ink.page : Ink.pane) : nil
        let f = t.face, n = t.names(own: own)
        face.fill = checked ? Ink.accent : t.hasDraft ? Ink.chip : Ink.face(f); initials.stringValue = checked ? "✓" : t.later != nil ? "◷" : t.hasDraft ? "✎" : Ink.initials(f)
        face.edge = nil; face.toolTip = done; initials.font = .systemFont(ofSize: done == nil ? 10 : 13, weight: .semibold)
        if done != nil { face.fill = aimed ? Ink.accent : nil; face.edge = aimed ? nil : Ink.text; initials.stringValue = "✓" }
        initials.textColor = done != nil ? (aimed ? .white : Ink.text) : t.hasDraft && !checked ? Ink.text : .white
        chip.fill = lit && split ? Ink.raised : Ink.chip; countBox.fill = chip.fill
        names.stringValue = Self.line(n); names.font = .systemFont(ofSize: 13, weight: t.unread ? .bold : .medium); dot.isHidden = !t.unread
        subject.stringValue = Self.line(t.subject); subject.font = .systemFont(ofSize: 13, weight: t.unread ? .semibold : .regular)
        chip.isHidden = t.status == nil; chipText.isHidden = t.status == nil
        if let s = t.status { chipText.stringValue = s.title; chipText.textColor = Ink.status(s) }
        count.stringValue = String(t.messages.count); count.isHidden = t.messages.count < 2; countBox.isHidden = count.isHidden
        clip.isHidden = !t.hasAttachments; pin.isHidden = !t.starred; preview.stringValue = Self.line(t.snippet); time.stringValue = t.laterWord == LaterJob.waits ? When.due(t.later!.date) : When.short(t.date)
        if let j = later { time.stringValue = When.due(j.date); let bad = j.failed || j.state == .asking; chip.isHidden = !bad; chipText.isHidden = !bad; if bad { chipText.stringValue = j.state == .held || j.state == .lost ? "Not sent" : "Not known"; chipText.textColor = Ink.warn } }
        setAccessibilityLabel("\(t.unread ? "Unread. " : "")\(n). \(t.subject). \(t.status?.title ?? "")"); needsLayout = true
    }
    /// Line breaks and runs of spaces become one space. A label draws every line it's given, over the rest of the row.
    private static func line(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    var offersDone: Bool { face.toolTip != nil }
    /// What the row says, with the time on its right.
    var says: String { (accessibilityLabel() ?? "") + " " + time.stringValue }
    /// A little larger than the circle, so a near miss doesn't open the email.
    func onCircle(_ p: NSPoint) -> Bool { face.frame.insetBy(dx: -4, dy: -4).contains(p) }
    private func place(_ v: NSTextField, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) { let h = v.fittingSize.height; v.frame = NSRect(x: x, y: y - h / 2, width: max(0, w), height: h) }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        back.frame = split ? NSRect(x: 6, y: 1, width: w - 12, height: h - 2) : NSRect(x: 26, y: 1, width: w - 52, height: h - 2)
        let chipW = chip.isHidden ? 0 : ceil(chipText.fittingSize.width) + 14, countW = count.isHidden ? 0 : ceil(count.fittingSize.width) + 9
        func marks(_ start: CGFloat, _ y: CGFloat) -> CGFloat {
            var x = start
            if countW > 0 { countBox.frame = NSRect(x: x, y: y - 7.5, width: countW, height: 15); place(count, x, y, countW); x += countW + 6 }
            for i in [pin, clip] where !i.isHidden { i.frame = NSRect(x: x, y: y - 7, width: 14, height: 14); x += 19 }
            return x
        }
        let marksW = (countW > 0 ? countW + 6 : 0) + (pin.isHidden ? 0 : 19) + (clip.isHidden ? 0 : 19)
        if split {
            face.frame = NSRect(x: 18, y: h / 2 - 13, width: 26, height: 26); dot.frame = NSRect(x: 9, y: h / 2 - 3.5, width: 7, height: 7)
            let x: CGFloat = 53, r = w - 16, tw = time.fittingSize.width
            place(time, r - tw, 17, tw); place(names, x, 17, r - tw - 8 - x)
            let sw = min(subject.fittingSize.width, r - x - marksW - 6); place(subject, x, 35, sw); _ = marks(x + sw + 7, 35)
            if chipW > 0 { chip.frame = NSRect(x: r - chipW, y: 53 - 9, width: chipW, height: 18); place(chipText, r - chipW, 53, chipW) }
            place(preview, x, 53, r - x - (chipW > 0 ? chipW + 8 : 0))
        } else {
            let m = h / 2, left: CGFloat = 70, r = w - 70
            face.frame = NSRect(x: left, y: m - 13, width: 26, height: 26); dot.frame = NSRect(x: left - 15, y: m - 3.5, width: 7, height: 7)
            let nx = left + 37, nw = min(max(150, w * 0.17), 290); place(names, nx, m, nw - 12)
            var x = nx + nw; let tw = max(60, time.fittingSize.width); place(time, r - tw, m, tw)
            if chipW > 0 { chip.frame = NSRect(x: x, y: m - 9, width: chipW, height: 18); place(chipText, x, m, chipW); x += chipW + 7 }
            let end = r - tw - 18, sw = min(subject.fittingSize.width, max(60, end - x - marksW)); place(subject, x, m, sw)
            x = marks(x + sw + 8, m) + 5; place(preview, x, m, end - x)
        }
        initials.frame = face.frame.offsetBy(dx: 0, dy: (26 - initials.fittingSize.height) / 2)
    }
}

final class MailTable: NSTableView {
    var pick: (Int, NSEvent.ModifierFlags) -> Void = { _, _ in }
    override var acceptsFirstResponder: Bool { false }
    /// Where the pointer was last seen, in the window. Nil once it leaves the list.
    var pointer: NSPoint? { didSet { if pointer != oldValue { aim() } } }
    var aim: () -> Void = {}, done: (NSEvent) -> Bool = { _ in false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(where: { $0.owner === self && $0.options.contains(.mouseMoved) }) { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    }
    override func mouseEntered(with e: NSEvent) { pointer = e.locationInWindow }
    override func mouseMoved(with e: NSEvent) { pointer = e.locationInWindow }
    override func mouseExited(with e: NSEvent) { pointer = nil }
    override func viewWillMove(toWindow w: NSWindow?) {
        super.viewWillMove(toWindow: w); pointer = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let w { NotificationCenter.default.addObserver(self, selector: #selector(lostKeys), name: NSWindow.didResignKeyNotification, object: w) }
    }
    @objc private func lostKeys() { pointer = nil }
    override func mouseDown(with e: NSEvent) { pointer = e.locationInWindow; if done(e) { return }; let r = row(at: convert(e.locationInWindow, from: nil)); if r >= 0 { pick(r, e.modifierFlags) } }
}

@MainActor final class ListController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Item: Equatable { case group(String), thread(ThreadKey) }
    let model: Model, root = Box(Ink.page), table = MailTable(), scroll = NSScrollView(), title = label("Inbox", 14, .semibold), sub = label("", 11, .regular, Ink.dim), field = NSSearchField(), empty = label("", 14, .regular, Ink.dim)
    private(set) var items: [Item] = []
    private var byKey: [ThreadKey: MailThread] = [:], jobs: [ThreadKey: LaterJob] = [:], buttons: [IconButton] = [], archived: IconButton!, lastPick: Int?
    private var splitNow = false, hovered: ThreadKey?, aimed = false, cleared = false, place: Place?
    /// What the list is showing. When any of it changes, the highlighted row scrolls into view.
    private struct Place: Equatable { let view: MailView, account: String?, archived: Bool, split: Bool, highlighted: ThreadKey? }
    init(_ m: Model) {
        model = m; super.init()
        archived = IconButton("archivebox", "Show archived mail (⌘E)") { m.run("archived") }
        buttons = [archived, IconButton("magnifyingglass", "Search (/)") { m.run("search") }, IconButton("rectangle.split.2x1", "Side by side or full width (⌘/)") { m.run("layout") }]
        table.addTableColumn(NSTableColumn(identifier: .init("c"))); table.headerView = nil; table.backgroundColor = .clear; table.style = .plain; table.intercellSpacing = .zero; table.selectionHighlightStyle = .none; table.dataSource = self; table.delegate = self; table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.pick = { [weak self] r, f in self?.picked(r, f) }
        table.aim = { [weak self] in self?.aim() }; table.done = { [weak self] e in self?.finish(e) ?? false }
        scroll.contentView.postsBoundsChangedNotifications = true; NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.documentView = table; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.automaticallyAdjustsContentInsets = false
        field.placeholderString = "Search all mail, such as from:mark has:attachment"; field.isHidden = true; field.delegate = self; field.sendsSearchStringImmediately = false; field.focusRingType = .none
        empty.alignment = .center
        for v in [title, sub, field, empty, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        let bar = NSStackView(views: buttons); bar.spacing = 4; bar.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(bar)
        left = title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 70); right = bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -66)
        for b in buttons { b.widthAnchor.constraint(equalToConstant: 30).isActive = true; b.heightAnchor.constraint(equalToConstant: 28).isActive = true }
        NSLayoutConstraint.activate([left, right, title.topAnchor.constraint(equalTo: root.topAnchor, constant: 34), sub.leadingAnchor.constraint(equalTo: title.leadingAnchor), sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1), sub.trailingAnchor.constraint(lessThanOrEqualTo: bar.leadingAnchor, constant: -8),
            bar.centerYAnchor.constraint(equalTo: title.bottomAnchor), field.leadingAnchor.constraint(equalTo: title.leadingAnchor), field.centerYAnchor.constraint(equalTo: bar.centerYAnchor), field.trailingAnchor.constraint(equalTo: bar.leadingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 78), scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: root.centerXAnchor), empty.centerYAnchor.constraint(equalTo: root.centerYAnchor)])
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    private var left: NSLayoutConstraint!, right: NSLayoutConstraint!

    func refresh() {
        let split = model.layout == .split
        root.fill = split ? Ink.pane : Ink.page; left.constant = split ? 18 : 70; right.constant = split ? -10 : -66
        title.stringValue = model.view.title; let note = model.view == .scheduled ? model.laterNote : searchNote; sub.stringValue = note + (note.isEmpty || model.account == nil ? "" : ", ") + (model.showArchived ? "With archived mail" : "") + (model.account.map { (model.showArchived ? ", " : "") + model.accountName($0) } ?? "")
        archived.on = model.showArchived
        if case .search = model.view {} else if !field.isHidden && field.currentEditor() == nil { closeSearch() }
        // Otherwise it's only kept in view, so a list Alex has scrolled doesn't jump under his pointer.
        let now = Place(view: model.view, account: model.account, archived: model.showArchived, split: split, highlighted: model.highlighted)
        let follow = now != place || model.highlighted.flatMap { items.firstIndex(of: .thread($0)) }.map { table.visibleRect.contains(table.rect(ofRow: $0)) } ?? false
        place = now
        var new: [Item] = [], last = ""
        jobs = model.view != .scheduled ? [:] : Dictionary(model.threads.compactMap { t in t.later.map { (t.key, $0) } }, uniquingKeysWith: { a, _ in a })
        for t in model.threads { let g = model.view != .scheduled ? When.group(model.placed(t)) : jobs[t.key].map { $0.failed ? "Not sent" : "Waiting" } ?? "Waiting"; if g != last { new.append(.group(g)); last = g }; new.append(.thread(t.key)) }
        byKey = Dictionary(model.threads.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        if new != items || split != splitNow { let y = scroll.contentView.bounds.origin.y; splitNow = split; items = new; table.reloadData(); table.layoutSubtreeIfNeeded(); scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, table.frame.height - scroll.contentSize.height)))); scroll.reflectScrolledClipView(scroll.contentView) }
        else { table.enumerateAvailableRowViews { _, r in if let c = self.table.view(atColumn: 0, row: r, makeIfNecessary: false) as? ThreadRow { self.fill(c, r) } } }
        if follow, let h = model.highlighted, let r = items.firstIndex(of: .thread(h)) { table.scrollRowToVisible(r == 1 ? 0 : r) }
        aim()
        empty.isHidden = !items.isEmpty
        empty.stringValue = model.accounts.isEmpty ? "Sign in under Letterbox > Settings (⌘,)" : model.view == .inbox ? "Inbox zero" : { if case .search = model.view { return model.searching == .asking ? "Searching Gmail" : model.searching == .failed ? "Nothing in stored mail, and Gmail could not be searched" : spamOnly ? "Letterbox doesn't keep Spam. Look for it in Gmail." : "Nothing found" }; return model.view == .scheduled ? "Nothing is scheduled" : model.view == .setAside ? "Nothing is set aside" : "Nothing here" }()
    }
    private var spamOnly: Bool { SearchQuery(model.query).spam }
    private var searchNote: String {
        guard case .search = model.view else { return "" }
        switch model.searching {
        case .asking: return "Searching Gmail"
        case .failed: return "Stored mail only; Gmail could not be searched"
        case .partial: return "First 50 matches from Gmail, plus stored mail"
        case .done: return spamOnly ? "Spam not included" : "" }
    }
    private func fill(_ c: ThreadRow, _ r: Int) { if case .thread(let k) = items[r], let t = byKey[k] { c.show(t, own: model.own, split: splitNow, highlighted: model.highlighted == k, open: model.open?.key == k, checked: model.checked.contains(k), done: hovered == k ? doneTip : nil, aimed: aimed && hovered == k, later: jobs[k]) } }
    private var doneTip: String { "Done" + (model.shortcuts.keys("done").first.map { " (\(KeyName.pretty($0)))" } ?? "") }
    private func row(_ k: ThreadKey) -> (Int, ThreadRow)? { items.firstIndex(of: .thread(k)).flatMap { r in (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? ThreadRow).map { (r, $0) } } }
    @objc private func scrolled() { aim() }
    /// Works out which email the pointer is on. Rows also move under a still pointer, so this runs after a scroll or a refresh too.
    private func aim() {
        var k: ThreadKey?, on = false
        if let w = table.pointer {
            let p = table.convert(w, from: nil), r = table.visibleRect.contains(p) ? table.row(at: p) : -1
            // A ticked row keeps its tick: there, the check mark means selected.
            if items.indices.contains(r), case .thread(let x) = items[r], let t = byKey[x], model.canFinish(t), !model.checked.contains(x) { k = x; on = row(x).map { $1.onCircle($1.convert(w, from: nil)) } ?? false }
        }
        guard k != hovered || on != aimed else { return }
        let was = hovered; hovered = k; aimed = on
        for x in Set([was, k].compactMap { $0 }) { if let (r, c) = row(x) { fill(c, r) } }
    }
    /// A click on the circle. The next email slides under the pointer, so the rest of a double click must not archive or open that one.
    private func finish(_ e: NSEvent) -> Bool {
        if e.clickCount > 1, cleared { return true }
        cleared = false
        guard aimed, let k = hovered, e.modifierFlags.isDisjoint(with: [.command, .shift, .control]) else { return false }
        cleared = true; lastPick = nil; model.finish(k); return true
    }
    private func picked(_ r: Int, _ f: NSEvent.ModifierFlags) {
        guard items.indices.contains(r), case .thread(let k) = items[r], let t = byKey[k] else { return }
        if f.contains(.command) { if model.checked.remove(k) == nil { model.checked.insert(k) }; model.highlight(k) }
        else if f.contains(.shift) { for i in min(lastPick ?? r, r)...max(lastPick ?? r, r) where items.indices.contains(i) { if case .thread(let x) = items[i] { model.checked.insert(x) } } }
        else { model.checked = []; model.setOpen(t) }
        lastPick = r; refresh()
    }
    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, heightOfRow r: Int) -> CGFloat { if case .group = items[r] { return splitNow ? 28 : 34 }; return splitNow ? 70 : 38 }
    func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { false }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        if case .group(let s) = items[r] {
            let v = NSTableCellView(), l = label(s, 12, .regular, Ink.dim); l.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: splitNow ? 18 : 70), l.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -6)]); return v
        }
        if r > items.count - 40 { Task { model.more() } }
        let c = t.makeView(withIdentifier: .init("row"), owner: nil) as? ThreadRow ?? { let n = ThreadRow(frame: .zero); n.identifier = .init("row"); return n }()
        fill(c, r); return c
    }

    // MARK: Search box
    func openSearch() { field.isHidden = false; title.isHidden = true; sub.isHidden = true; field.window?.makeFirstResponder(field) }
    private func closeSearch() { field.isHidden = true; field.stringValue = ""; title.isHidden = false; sub.isHidden = false }
    func controlTextDidChange(_ n: Notification) { model.search(field.stringValue) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.cancelOperation(_:)) { field.window?.makeFirstResponder(nil); closeSearch(); model.go(.inbox); return true }
        if s == #selector(NSResponder.insertNewline(_:)) || s == #selector(NSResponder.moveDown(_:)) { field.window?.makeFirstResponder(nil); refresh(); return true }
        return false
    }
}
