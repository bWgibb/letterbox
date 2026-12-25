import AppKit
import MailCore
import UniformTypeIdentifiers
import WebKit

/// The people offered under To, Cc or Bcc. The field keeps the keyboard, so Alex can go on typing.
@MainActor final class Suggestions: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { false } }
    private final class List: NSTableView { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }; override var acceptsFirstResponder: Bool { false } }
    private let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true), table = List(), scroll = NSScrollView(), high: CGFloat = 28
    private(set) var people: [Person] = []
    var choose: () -> Void = {}
    override init() {
        super.init()
        let v = Box(Ink.chip, radius: 9); v.edge = Ink.edge; panel.contentView = v; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        table.addTableColumn(NSTableColumn(identifier: .init("c"))); table.headerView = nil; table.backgroundColor = .clear; table.style = .plain; table.rowHeight = high; table.intercellSpacing = .zero; table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(clicked); table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle; table.setAccessibilityLabel("People")
        scroll.documentView = table; scroll.drawsBackground = false; scroll.verticalScrollElasticity = .none; v.addSubview(scroll)
    }
    var isShown: Bool { panel.isVisible }
    /// The one Return or Tab takes, or nil if Alex has to point at one first.
    var picked: Person? { isShown && people.indices.contains(table.selectedRow) ? people[table.selectedRow] : nil }
    func show(_ p: [Person], pick: Int?, under f: NSView, from x: CGFloat) {
        guard !p.isEmpty, let w = f.window else { hide(); return }
        people = p; let size = NSSize(width: 440, height: CGFloat(p.count) * high + 10), at = w.convertPoint(toScreen: f.convert(NSPoint(x: 0, y: f.isFlipped ? f.bounds.maxY : 0), to: nil))
        let right = w.frame.maxX - size.width - 10
        panel.setFrame(NSRect(x: max(w.frame.minX + 6, min(right, at.x + x - 10)), y: at.y - size.height - 4, width: size.width, height: size.height), display: false); scroll.frame = NSRect(x: 5, y: 5, width: size.width - 10, height: size.height - 10); table.sizeLastColumnToFit()
        table.reloadData(); if let pick { table.selectRowIndexes([pick], byExtendingSelection: false) } else { table.deselectAll(nil) }
        if panel.parent !== w { panel.parent?.removeChildWindow(panel); w.addChildWindow(panel, ordered: .above) }
        panel.contentView?.needsDisplay = true
    }
    func hide() { guard panel.isVisible || panel.parent != nil else { return }; panel.parent?.removeChildWindow(panel); panel.orderOut(nil); people = []; table.reloadData() }
    func move(_ step: Int) { guard !people.isEmpty else { return }; let r = table.selectedRow < 0 ? (step > 0 ? 0 : people.count - 1) : max(0, min(people.count - 1, table.selectedRow + step)); table.selectRowIndexes([r], byExtendingSelection: false) }
    @objc private func clicked() { if people.indices.contains(table.clickedRow) { table.selectRowIndexes([table.clickedRow], byExtendingSelection: false); choose() } }
    func numberOfRows(in t: NSTableView) -> Int { people.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        guard people.indices.contains(r) else { return nil }   // the table may still ask about a list that has just gone
        let v = NSTableCellView(), p = people[r], name = label(p.name, 13), mail = label(p.email, 13, .regular, p.name.isEmpty ? Ink.text : Ink.soft), room: CGFloat = 408, gap: CGFloat = p.name.isEmpty ? 0 : 10
        // The address comes first when there's little room, so the wrong one of two Marks is easy to spot.
        let m = min(ceil(mail.intrinsicContentSize.width), room), n = min(ceil(name.intrinsicContentSize.width), max(0, room - m - gap))
        name.lineBreakMode = .byTruncatingTail; mail.lineBreakMode = .byTruncatingMiddle; name.frame = NSRect(x: 8, y: 6, width: p.name.isEmpty ? 0 : n, height: 17); mail.frame = NSRect(x: 8 + (p.name.isEmpty ? 0 : n + gap), y: 6, width: m, height: 17)
        for x in [name, mail] { v.addSubview(x); x.setAccessibilityElement(false) }; v.toolTip = p.address.typed; v.setAccessibilityElement(true); v.setAccessibilityRole(.staticText); v.setAccessibilityLabel(p.address.typed); return v
    }
    /// The keyboard stays in the field, so VoiceOver has to be told which one is marked.
    func tableViewSelectionDidChange(_ n: Notification) {
        guard let p = picked, NSWorkspace.shared.isVoiceOverEnabled, let w = panel.parent else { return }
        NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [.announcement: p.address.typed, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// Red lines under misspelled words in the editor. WebKit reads these settings once, so they're set before the first page loads.
enum Spelling {
    static func on(_ d: UserDefaults = .standard) {
        // Alex's Mac turns this off for every app. A default for this app can't overrule that, so it's stored as this app's own setting.
        d.set(true, forKey: "NSAllowContinuousSpellChecking")
        // Defaults only, so what Alex picks in the right-click menu still wins. Nothing changes his words, and grammar isn't marked.
        d.register(defaults: ["WebContinuousSpellCheckingEnabled": true, "WebAutomaticSpellingCorrectionEnabled": false, "WebGrammarCheckingEnabled": false])
    }
}

/// The editor, which also takes files and pictures dropped on it.
final class EditorWeb: WKWebView {
    var dropped: (NSPasteboard) -> Bool = { _ in false }
    var board = NSPasteboard.general
    /// What was on the clipboard when Alex last pasted.
    var pasted: (count: Int, at: Date)?
    /// Files and pictures are taken here and now, before the clipboard can change. WebKit does the rest, but doesn't offer its `paste:` to Swift.
    @objc(paste:) func pasteHere(_ s: AnyObject?) {
        let p = board; if ours(p) { _ = dropped(p); return }
        pasted = (p.changeCount, Date()); let name = NSSelectorFromString("paste:"); guard let m = class_getInstanceMethod(WKWebView.self, name) else { return }
        unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, AnyObject?) -> Void).self)(self, name, s)
    }
    private func ours(_ p: NSPasteboard) -> Bool { Writer.holds(p) }
    override func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { ours(s.draggingPasteboard) ? .copy : super.draggingEntered(s) }
    override func draggingUpdated(_ s: any NSDraggingInfo) -> NSDragOperation { ours(s.draggingPasteboard) ? .copy : super.draggingUpdated(s) }
    override func prepareForDragOperation(_ s: any NSDraggingInfo) -> Bool { ours(s.draggingPasteboard) || super.prepareForDragOperation(s) }
    override func performDragOperation(_ s: any NSDraggingInfo) -> Bool { ours(s.draggingPasteboard) ? dropped(s.draggingPasteboard) : super.performDragOperation(s) }
}
/// The rest of the message, so a file can be dropped anywhere on it.
final class DropBox: NSView {
    var dropped: (NSPasteboard) -> Bool = { _ in false }
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ s: any NSDraggingInfo) -> NSDragOperation { Writer.holds(s.draggingPasteboard) ? .copy : [] }
    override func performDragOperation(_ s: any NSDraggingInfo) -> Bool { dropped(s.draggingPasteboard) }
}

/// Asks for the address of a link.
@MainActor final class LinkBox: NSObject, NSTextFieldDelegate {
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private let panel: Panel, field = NSTextField(), foot = label("", 12, .regular, Ink.dim), had: Bool, done: (String) -> Void
    private(set) static var current: LinkBox?
    /// `done` gets a whole address, or nothing to take the link away.
    static func show(_ href: String, over w: NSWindow, _ done: @escaping (String) -> Void) { current?.close(); current = LinkBox(href, w, done) }
    private init(_ href: String, _ w: NSWindow, _ done: @escaping (String) -> Void) {
        self.done = done; had = !href.isEmpty
        panel = Panel(contentRect: NSRect(x: w.frame.midX - 210, y: w.frame.midY - 36, width: 420, height: 72), styleMask: [.borderless], backing: .buffered, defer: false); super.init()
        let v = Box(Ink.pane, radius: 12); v.edge = Ink.edge; panel.contentView = v; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        field.frame = NSRect(x: 16, y: 13, width: 388, height: 24); field.stringValue = href; field.placeholderString = "Link to, such as example.com"; field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = .systemFont(ofSize: 15); field.delegate = self; field.cell?.isScrollable = true; field.setAccessibilityLabel("Link to")
        foot.frame = NSRect(x: 16, y: 44, width: 388, height: 18); for x in [field, foot] { v.addSubview(x) }; tell()
        w.addChildWindow(panel, ordered: .above); if NSApp.activationPolicy() == .regular { panel.makeKeyAndOrderFront(nil) }; panel.makeFirstResponder(field)
        NotificationCenter.default.addObserver(self, selector: #selector(close), name: NSWindow.didResignKeyNotification, object: panel)
    }
    @objc func close() { NotificationCenter.default.removeObserver(self); let w = panel.parent; w?.removeChildWindow(panel); panel.orderOut(nil); if Self.current === self { Self.current = nil; if NSApp.activationPolicy() == .regular, NSApp.isActive { w?.makeKey() } } }
    private func tell() { let s = field.stringValue.trimmingCharacters(in: .whitespaces); foot.stringValue = s.isEmpty ? (had ? "↩ Remove the link" : "Paste or type an address") : linkAddress(s).map { "↩ Link to " + $0 } ?? "That isn't a whole web or email address yet" }
    var says: String { foot.stringValue }
    func type(_ s: String) { field.stringValue = s; tell() }
    func choose() { let s = field.stringValue.trimmingCharacters(in: .whitespaces); if s.isEmpty, !had { close(); return }; guard let u = s.isEmpty ? "" : linkAddress(s) else { tell(); return }; close(); done(u) }
    func controlTextDidChange(_ n: Notification) { tell() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.insertNewline(_:)) { choose(); return true }; if s == #selector(NSResponder.cancelOperation(_:)) { close(); return true }; return false
    }
}

// MARK: Files and pictures
extension Writer {
    /// Whether this is something to attach or show, and not words.
    nonisolated static func holds(_ p: NSPasteboard) -> Bool { let t = p.types ?? []; return t.contains(.fileURL) || (!t.contains(.string) && !t.contains(.html) && !t.contains(.rtf) && (t.contains(.png) || t.contains(.tiff))) }
    /// Copied or dropped. Files are attached; a picture that isn't a file goes in the text.
    @discardableResult func take(_ p: NSPasteboard) -> Bool {
        if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { attach(u); return true }
        guard let d = p.data(forType: .png) ?? p.data(forType: .tiff) else { tell("That can't be pasted here"); return false }
        bring(picture: d); return true
    }
    /// A picture ready to send: as it is if it's small enough, and otherwise made lighter. `width` is how wide it looks on the Mac it came from.
    nonisolated static func prepared(_ d: Data) -> (data: Data, type: String, width: Int)? {
        guard let r = NSBitmapImageRep(data: d), r.pixelsWide > 0, r.size.width > 0 else { return nil }
        let width = min(700, Int(r.size.width.rounded())), png = d.starts(with: [0x89, 0x50, 0x4e, 0x47]) ? d : r.representation(using: .png, properties: [:])
        if let png, png.count < 3_000_000 { return (png, "image/png", width) }
        let scale = min(1, 2400 / CGFloat(max(r.pixelsWide, r.pixelsHigh))), w = Int(CGFloat(r.pixelsWide) * scale), h = Int(CGFloat(r.pixelsHigh) * scale)
        guard let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let c = NSGraphicsContext(bitmapImageRep: small) else { return nil }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = c; c.imageInterpolation = .high; NSColor.white.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        r.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil); NSGraphicsContext.restoreGraphicsState()
        return small.representation(using: .jpeg, properties: [.compressionFactor: 0.85]).map { ($0, "image/jpeg", width) }
    }
    /// Reads a file to attach, or says why it can't be.
    nonisolated static func read(_ u: URL, room: Int) -> (part: Data?, why: String) {
        let n = u.lastPathComponent, v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if v?.isDirectory == true { return (nil, "“\(n)” is a folder, and mail can't carry those. Compress it first.") }
        let full = "\(n) doesn't fit. Files on one message can't total more than \(Carried.limit / 1_000_000) MB."
        if let s = v?.fileSize, s > room { return (nil, full) }
        guard let d = try? Data(contentsOf: u) else { return (nil, "Could not read \(n)") }
        return d.count > room ? (nil, full) : (Carried.part(d, name: n), "")
    }
}
