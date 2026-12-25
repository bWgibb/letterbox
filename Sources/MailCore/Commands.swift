import Foundation

public struct Command: Sendable, Identifiable {
    public var id: String, title: String, keys: [String], group: String
    public static let all: [Command] = [
        .init(id: "next", title: "Next email", keys: ["j", "down"], group: "List"),
        .init(id: "previous", title: "Previous email", keys: ["k", "up"], group: "List"),
        .init(id: "open", title: "Open email", keys: ["o", "return"], group: "List"),
        .init(id: "back", title: "Back to list", keys: ["u", "esc"], group: "List"),
        .init(id: "select", title: "Select email", keys: ["x"], group: "List"),
        .init(id: "done", title: "Done", keys: ["e"], group: "Email"),
        .init(id: "inbox", title: "Move back to inbox", keys: ["shift+e"], group: "Email"),
        .init(id: "trash", title: "Delete", keys: ["#", "delete"], group: "Email"),
        .init(id: "undo", title: "Undo", keys: ["z", "cmd+z"], group: "Email"),
        .init(id: "pin", title: "Pin or unpin", keys: ["s"], group: "Email"),
        .init(id: "setAside", title: "Set aside, or bring back", keys: ["b"], group: "Email"),
        .init(id: "read", title: "Mark as read", keys: ["shift+i"], group: "Email"),
        .init(id: "unread", title: "Mark as unread", keys: ["shift+u"], group: "Email"),
        .init(id: "label", title: "Add or remove label...", keys: ["l"], group: "Email"),
        .init(id: "move", title: "Move to...", keys: ["v"], group: "Email"),
        .init(id: "reply", title: "Reply", keys: ["r"], group: "Write"),
        .init(id: "replyAll", title: "Reply all", keys: ["a"], group: "Write"),
        .init(id: "forward", title: "Forward", keys: ["f"], group: "Write"),
        .init(id: "compose", title: "New message", keys: ["c", "cmd+n"], group: "Write"),
        .init(id: "edit", title: "Edit draft", keys: ["d"], group: "Write"),
        .init(id: "foldDraft", title: "Collapse or open the draft", keys: ["h"], group: "Write"),
        .init(id: "send", title: "Send", keys: ["cmd+return"], group: "Write"),
        .init(id: "sendDone", title: "Send and Done", keys: ["cmd+shift+return"], group: "Write"),
        .init(id: "sendLater", title: "Send later...", keys: ["cmd+opt+return"], group: "Write"),
        .init(id: "attach", title: "Attach files...", keys: ["cmd+opt+a"], group: "Write"),
        .init(id: "link", title: "Add or change a link...", keys: ["cmd+k"], group: "Write"),
        .init(id: "bullets", title: "Bulleted list", keys: ["cmd+shift+8"], group: "Write"),
        .init(id: "numbers", title: "Numbered list", keys: ["cmd+shift+7"], group: "Write"),
        .init(id: "discard", title: "Delete draft", keys: ["shift+d"], group: "Write"),
        .init(id: "expand", title: "Expand or collapse all messages", keys: [";"], group: "Email"),
        .init(id: "images", title: "Load pictures", keys: ["shift+p"], group: "Email"),
        .init(id: "unsubscribe", title: "Unsubscribe...", keys: ["cmd+shift+u"], group: "Email"),
        .init(id: "goInbox", title: "Go to Inbox", keys: ["g i", "cmd+1"], group: "Go to"),
        .init(id: "goDrafts", title: "Go to Drafts", keys: ["g d", "cmd+2"], group: "Go to"),
        .init(id: "goScheduled", title: "Go to Scheduled", keys: ["g h"], group: "Go to"),
        .init(id: "goNeedsUser", title: "Go to \(Status.needsUser.title)", keys: ["g n", "cmd+3"], group: "Go to"),
        .init(id: "goSetAside", title: "Go to Set Aside", keys: ["g b"], group: "Go to"),
        .init(id: "goPinned", title: "Go to Pinned", keys: ["g s"], group: "Go to"),
        .init(id: "goSent", title: "Go to Sent", keys: ["g t"], group: "Go to"),
        .init(id: "goTrash", title: "Go to Trash", keys: ["g #"], group: "Go to"),
        .init(id: "goAll", title: "Go to All mail", keys: ["g a"], group: "Go to"),
        .init(id: "goOutbox", title: "Open Outbox", keys: ["g o"], group: "Go to"),
        .init(id: "goLabel", title: "Go to label...", keys: ["g l", "cmd+g"], group: "Go to"),
        .init(id: "search", title: "Search", keys: ["/", "cmd+f"], group: "App"),
        .init(id: "layout", title: "Switch between side by side and full width", keys: ["cmd+/"], group: "App"),
        .init(id: "order", title: "Flip the order of messages in an email", keys: ["shift+o"], group: "App"),
        .init(id: "archived", title: "Show or hide archived mail", keys: ["cmd+e"], group: "App"),
        .init(id: "account", title: "Switch account filter", keys: ["cmd+shift+a"], group: "App"),
        .init(id: "refresh", title: "Check for mail", keys: ["cmd+r"], group: "App"),
        .init(id: "shortcuts", title: "Keyboard shortcuts", keys: ["?"], group: "App"),
    ]
}

public enum KeyName {
    /// One key press as text, such as "e", "shift+i", "#", "cmd+shift+a" or "return".
    public static func name(characters: String, unmodified: String, cmd: Bool, shift: Bool, opt: Bool, ctrl: Bool) -> String? {
        guard let c = unmodified.unicodeScalars.first else { return nil }
        var key = "", named = true
        switch c.value {
        case 0xF700: key = "up"; case 0xF701: key = "down"; case 0xF702: key = "left"; case 0xF703: key = "right"
        case 0x0D, 0x03: key = "return"; case 0x1B: key = "esc"; case 0x7F, 0xF728: key = "delete"; case 0x20: key = "space"; case 0x09, 0x19: key = "tab"
        default: named = false; key = unmodified.lowercased()
        }
        if !named && c.value >= 0xF700 { return nil }
        let letter = key.count == 1 && key.first!.isLetter
        if !cmd && !ctrl && !opt && !named && !letter { return characters.isEmpty ? key : characters }
        return (cmd ? "cmd+" : "") + (ctrl ? "ctrl+" : "") + (opt ? "opt+" : "") + (shift && (named || letter || cmd || ctrl || opt) ? "shift+" : "") + key
    }
    public static func pretty(_ s: String) -> String {
        s.split(separator: " ").map { stroke in
            if stroke == "+" { return "+" }
            return stroke.split(separator: "+").map { p in
                switch p { case "cmd": "⌘"; case "shift": "⇧"; case "opt": "⌥"; case "ctrl": "⌃"; case "return": "↩"; case "esc": "Esc"; case "delete": "⌫"; case "up": "↑"; case "down": "↓"; case "left": "←"; case "right": "→"; case "space": "Space"; default: p.uppercased() }
            }.joined()
        }.joined(separator: " then ")
    }
}

/// Keys to commands. Only Alex's changes are saved, so new defaults still reach him.
public struct Shortcuts: Sendable {
    public private(set) var changes: [String: [String]] = [:]
    private var map: [String: String] = [:], prefixes = Set<String>(), file: URL?
    public init(file: URL? = nil) { self.file = file; reload() }
    public mutating func reload() {
        if let file, let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode([String: [String]].self, from: d) { changes = c }
        rebuild()
    }
    private mutating func rebuild() {
        map = [:]; prefixes = []
        for c in Command.all { for k in keys(c.id) { map[k] = c.id; let p = k.split(separator: " "); if p.count > 1 { prefixes.insert(String(p[0])) } } }
    }
    /// A key Alex chose beats the same one in the defaults, so a new command can't take it over.
    public func keys(_ id: String) -> [String] { changes[id] ?? (Command.all.first { $0.id == id }?.keys ?? []).filter { k in !changes.contains { c in c.key != id && c.value.contains { Self.block(k, $0) } } } }
    /// Two keys that can't both work: the same one, or one that starts the other.
    private static func block(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + " ") || b.hasPrefix(a + " ") }
    public func command(_ k: String) -> String? { map[k] }
    public func isPrefix(_ k: String) -> Bool { prefixes.contains(k) }
    /// The command already using this key, or whose sequence it would block.
    public func clash(_ key: String, except id: String) -> Command? {
        let first = key.split(separator: " ").first.map(String.init) ?? key
        return Command.all.first { c in c.id != id && keys(c.id).contains { k in
            k == key || (key.contains(" ") && k == first) || (!key.contains(" ") && k.hasPrefix(key + " ")) } }
    }
    public mutating func set(_ id: String, _ keys: [String]?) throws {
        if let keys { changes[id] = keys } else { changes[id] = nil }
        rebuild()
        guard let file else { return }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(changes).write(to: file, options: .atomic)
    }
}
public struct KeyReader: Sendable {
    private var held: String?, at = Date.distantPast
    public init() {}
    public enum Result: Equatable, Sendable { case command(String), waiting, none }
    public mutating func press(_ key: String, _ s: Shortcuts, now: Date = Date()) -> Result {
        if let h = held, now.timeIntervalSince(at) < 1.5 { held = nil; if let c = s.command(h + " " + key) { return .command(c) } }
        held = nil
        if s.isPrefix(key) { held = key; at = now; return .waiting }
        return s.command(key).map { .command($0) } ?? .none
    }
}
