import AppKit

/// Brings a window forward. The tests run as a background app, so their windows stay off the screen and never take the keyboard from Alex.
@MainActor func present(_ w: NSWindow) {
    if NSApp.activationPolicy() == .regular { w.makeKeyAndOrderFront(nil) } else { w.setFrameOrigin(NSPoint(x: -6000, y: 0)); w.orderBack(nil) }
}
import MailCore

extension NSColor {
    convenience init(hex: UInt32) { self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
    /// One colour for dark mode and one for light. It follows the window it's drawn in.
    static func pair(_ dark: UInt32, _ light: UInt32) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? NSColor(hex: light) : NSColor(hex: dark) } }
    var hex: String { let c = usingColorSpace(.sRGB) ?? self; return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255)) }
}
enum Ink {
    static let sidebar = NSColor.pair(0x141414, 0xe6e8eb), page = NSColor.pair(0x1f2124, 0xf3f4f6), pane = NSColor.pair(0x282a2e, 0xffffff), chip = NSColor.pair(0x2f3237, 0xe8eaed), selected = NSColor.pair(0x193350, 0xd5e5fb), hover = NSColor.pair(0x303339, 0xeef0f3), raised = NSColor.pair(0x3a3e45, 0xdfe2e7)
    static let text = NSColor.pair(0xe8e9eb, 0x1d1f23), soft = NSColor.pair(0xb8bbc0, 0x41464e), dim = NSColor.pair(0x8b8f96, 0x5c6169), accent = NSColor(hex: 0x0a5bd8), link = NSColor.pair(0x5aa2f5, 0x0b5fd0), warn = NSColor.pair(0xe5a13a, 0x8f5200), edge = NSColor.pair(0x4a4e55, 0xc5c9cf), trouble = NSColor.pair(0x46331a, 0xfdecd0)
    static let faces: [NSColor] = [0xd9480f, 0x2b8a3e, 0x1971c2, 0x7048e8, 0xc2255c, 0x0c8599, 0xe67700, 0x5c940d, 0x9c36b5, 0x3b5bdb].map { NSColor(hex: $0) }
    /// The same person always gets the same colour.
    static func face(_ a: Address) -> NSColor { faces[Int(a.email.lowercased().utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) } % UInt32(faces.count))] }
    static func initials(_ a: Address) -> String {
        let w = a.display.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return a.name.isEmpty || w.count < 2 ? String(a.display.prefix(1)).uppercased() : (String(w[0].prefix(1)) + String(w[w.count - 1].prefix(1))).uppercased()
    }
    static func status(_ s: Status) -> NSColor { switch s { case .needsUser: warn; case .working: link; case .ready: dim } }
}
enum When {
    private static func f(_ s: String) -> DateFormatter { let d = DateFormatter(); d.locale = Locale(identifier: "en_CA"); d.dateFormat = s; d.amSymbol = "AM"; d.pmSymbol = "PM"; return d }
    nonisolated(unsafe) private static let time = f("h:mm a"), day = f("d MMM"), year = f("d MMM yyyy"), full = f("d MMM, h:mm a"), fullYear = f("d MMM yyyy, h:mm a"), quoted = f("EEE, MMM d, yyyy 'at' h:mm a"), month = f("LLLL"), monthYear = f("LLLL yyyy")
    static func short(_ d: Date) -> String { let c = Calendar.current; return c.isDateInToday(d) ? time.string(from: d) : c.isDate(d, equalTo: Date(), toGranularity: .year) ? day.string(from: d) : year.string(from: d) }
    static func long(_ d: Date) -> String { Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? full.string(from: d) : fullYear.string(from: d) }
    private static let due = f("EEE d MMM, h:mm a"), dueYear = f("EEE d MMM yyyy, h:mm a")
    /// A time to send, always with its day.
    static func due(_ d: Date) -> String { (Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? due : dueYear).string(from: d).replacingOccurrences(of: ".", with: "") }
    /// For mail that others will read later, so always with the year.
    static func quote(_ d: Date) -> String { quoted.string(from: d).replacingOccurrences(of: ".", with: "") }
    static func group(_ d: Date) -> String { let c = Calendar.current; return c.isDateInToday(d) ? "Today" : c.isDateInYesterday(d) ? "Yesterday" : c.isDate(d, equalTo: Date(), toGranularity: .year) ? month.string(from: d) : monthYear.string(from: d) }
}
final class Box: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0
    var edge: NSColor? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    init(_ c: NSColor?, radius: CGFloat = 0) { super.init(frame: .zero); fill = c; self.radius = radius }
    required init?(coder: NSCoder) { fatalError() }
    /// Runs when the system goes from dark to light or back.
    var turned: () -> Void = {}
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; turned() }
    override func draw(_ r: NSRect) {
        if let fill { fill.setFill(); NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
        if let edge { edge.setStroke(); NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius).stroke() }
    }
}
/// A flat icon button with a tooltip that includes the shortcut.
final class IconButton: NSButton {
    var on = false { didSet { needsDisplay = true } }
    private var hover = false, run: () -> Void = {}
    convenience init(_ symbol: String, _ tip: String, size: CGFloat = 14, _ run: @escaping () -> Void) {
        self.init(frame: NSRect(x: 0, y: 0, width: 30, height: 28)); self.run = run
        isBordered = false; imagePosition = .imageOnly; target = self; action = #selector(hit); setSymbol(symbol, size); toolTip = tip; setAccessibilityLabel(tip); refusesFirstResponder = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    func setSymbol(_ s: String, _ size: CGFloat = 14) { image = NSImage(systemSymbolName: s, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular)) }
    @objc private func hit() { run() }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }
    override func draw(_ r: NSRect) {
        if on || hover { (on ? Ink.accent : Ink.chip).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill() }
        contentTintColor = on ? .white : isEnabled ? (hover ? Ink.text : Ink.dim) : Ink.dim.withAlphaComponent(0.4); super.draw(r)
    }
}
/// A place in the sidebar, by name.
final class SideButton: NSButton {
    var on = false { didSet { needsDisplay = true } }
    var count = 0 { didSet { if count != oldValue { needsDisplay = true; setAccessibilityLabel(count > 0 ? "\(name), \(count)" : name) } } }
    var name: String { didSet { needsDisplay = true; setAccessibilityLabel(name) } }
    /// Something here went wrong.
    var bad = false { didSet { needsDisplay = true } }
    private var hover = false, symbol: String, run: () -> Void
    init(_ symbol: String, _ name: String, _ tip: String, _ run: @escaping () -> Void) {
        self.symbol = symbol; self.name = name; self.run = run; super.init(frame: NSRect(x: 0, y: 0, width: 70, height: 46))
        isBordered = false; title = ""; target = self; action = #selector(hit); toolTip = tip; setAccessibilityLabel(name); refusesFirstResponder = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    func setSymbol(_ s: String) { symbol = s; needsDisplay = true }
    @objc private func hit() { run() }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }
    override func draw(_ r: NSRect) {
        if on || hover { (on ? Ink.accent : Ink.chip).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill() }
        let quiet: NSColor = on ? .white : bad ? Ink.warn : Ink.dim, mid = bounds.midX
        if let i = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular).applying(.init(paletteColors: [quiet]))) { i.draw(in: NSRect(x: mid - i.size.width / 2, y: 16 - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; p.alignment = .center
        NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: on ? .semibold : .regular), .foregroundColor: on ? .white : Ink.text, .paragraphStyle: p]).draw(in: NSRect(x: 1, y: 28, width: bounds.width - 2, height: 15))
        guard count > 0 else { return }
        let n = NSAttributedString(string: "\(count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]), z = n.size(), w = max(16, z.width + 8)
        let b = NSRect(x: mid + 10, y: 3, width: w, height: 15); (on ? NSColor.white.withAlphaComponent(0.28) : bad ? NSColor(hex: 0xb4690e) : Ink.accent).setFill(); NSBezierPath(roundedRect: b, xRadius: 7.5, yRadius: 7.5).fill(); n.draw(at: NSPoint(x: b.midX - z.width / 2, y: b.midY - z.height / 2))
    }
}
@MainActor func label(_ s: String = "", _ size: CGFloat = 13, _ w: NSFont.Weight = .regular, _ c: NSColor = Ink.text) -> NSTextField {
    let l = NSTextField(labelWithString: s); l.font = .systemFont(ofSize: size, weight: w); l.textColor = c; l.lineBreakMode = .byTruncatingTail; l.maximumNumberOfLines = 1; l.cell?.truncatesLastVisibleLine = true; return l
}
