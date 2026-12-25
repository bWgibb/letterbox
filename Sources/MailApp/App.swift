import AppKit
import MailCore
import SwiftUI

@main struct Main {
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("letterbox")
    /// The settings have a mistake. Only the agent command gets this far then.
    nonisolated(unsafe) static var broken = false
    /// The user's own file wins over one that was built in.
    static var settings: [URL?] { [folder.appendingPathComponent("config.json"), Bundle.main.url(forResource: "config", withExtension: "json")] }
    @MainActor static func main() {
        #if !DEMO
        do { Config.shared = try Config.read(Main.settings) } catch {
            if CommandLine.arguments.dropFirst().first == "--agent" { Main.broken = true } else { let a = NSAlert(); a.messageText = "Letterbox can't read its settings"; a.informativeText = "Nothing was changed. Look at config.json.\n\n\(error)"; a.runModal(); exit(1) }
        }
        #endif
        // The command line for agents. It never becomes an app: it passes the request on, prints the answer and ends.
        if CommandLine.arguments.dropFirst().first == "--agent" { Agents.command(Array(CommandLine.arguments.dropFirst(2))) }
        Spelling.on()
        let app = NSApplication.shared, d = AppDelegate(); app.delegate = d
        withExtendedLifetime(d) { app.run() }
    }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    var main: WindowController!, settings: NSWindow?, agents: Agents?
    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEMO
        Demo.run(self); return
        #else
        // Two copies would both send the same waiting changes.
        if let id = Bundle.main.bundleIdentifier, let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current }) { other.activate(); NSApp.terminate(nil); return }
        let t = URLSessionTransport(), dir = Main.folder, c = Config.shared
        do {
            let m = try Model(folder: dir, transport: t, known: c.accounts, later: c.sendLater, linkPage: c.linkPage, claude: ClaudeCode(folder: dir.appendingPathComponent("Claude")), summaries: c.summaries) { a in Keychain.load(account: a).map { GoogleTokens(credential: $0, transport: t) } }
            start(m); let s = Sounds(); m.onCue = { s.play($0) }; agents = Agents(m); main.window.setFrameAutosaveName("main"); if !main.window.setFrameUsingName("main") { main.window.center() }
            main.window.makeKeyAndOrderFront(nil); NSApp.activate()
            if m.accounts.isEmpty { showSettings() }
            if let u = waiting { waiting = nil; show(u) }
        } catch { let a = NSAlert(); a.messageText = "Letterbox can't open its mail store"; a.informativeText = "\(error)"; a.runModal(); NSApp.terminate(nil) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        #endif
    }
    /// Links that started the app arrive before there is a window to show them in.
    private var waiting: URL?
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.last(where: { Model.linked($0) != nil || MailLink.matches($0.absoluteString) }) else { return }
        guard main != nil else { waiting = u; return }; show(u)
    }
    private func show(_ u: URL) {
        if NSApp.activationPolicy() == .regular { NSApp.activate() }
        if MailLink.matches(u.absoluteString) { if let l = MailLink(u.absoluteString) { main.model.compose(l) } else { main.model.onToast(MailLink.tooLong) }; return }
        guard Model.linked(u) != nil else { return }
        if main.window.isMiniaturized { main.window.deminiaturize(nil) }
        main.window.makeKeyAndOrderFront(nil); Task { await main.model.follow(u) }
    }
    func start(_ m: Model) { main = WindowController(m); m.onSignIn = { [weak self] in self?.showSettings() }; NSApp.mainMenu = menu() }
    private var leaving = false
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let m = main?.model, !m.writers.isEmpty || m.going, !leaving else { return .terminateNow }
        leaving = true; Task { let ok = await m.quit(); if !ok { leaving = false }; a.reply(toApplicationShouldTerminate: ok) }; return .terminateLater
    }
    func applicationWillTerminate(_ n: Notification) { agents?.stop() }
    @objc private func wake() { main?.model.setActive(NSApp.isActive) }
    func applicationDidBecomeActive(_ n: Notification) { main?.model.setActive(true) }
    func applicationDidResignActive(_ n: Notification) { main?.model.setActive(false) }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows v: Bool) -> Bool { if !v { main?.window.makeKeyAndOrderFront(nil) }; return true }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }
    @objc func showSettings() {
        if settings == nil { let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(s: SettingsState(main.model)))); w.title = "Settings"; w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false; w.center(); settings = w }
        settings?.makeKeyAndOrderFront(nil)
    }
    @objc func pickLayout(_ i: NSMenuItem) { if let l = (i.representedObject as? String).flatMap(MailLayout.init) { main.model.setLayout(l) } }
    @objc func pickOrder(_ i: NSMenuItem) { main.model.setNewestFirst(i.tag == 1) }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { if i.action == #selector(runCommand(_:)) { return Command.all.first { $0.id == i.representedObject as? String }.map(main.model.offers) ?? true }; if i.action == #selector(pickOrder(_:)) { i.state = (i.tag == 1) == main.model.newestFirst ? .on : .off }; if i.action == #selector(pickLayout(_:)) { i.state = i.representedObject as? String == main.model.layout.rawValue ? .on : .off }; return true }
    @objc func runCommand(_ i: NSMenuItem) { if let id = i.representedObject as? String { main.model.runMenu(id) } }
    private func menu() -> NSMenu {
        let bar = NSMenu()
        func sub(_ t: String, _ items: [NSMenuItem]) { let i = NSMenuItem(), m = NSMenu(title: t); items.forEach(m.addItem); i.submenu = m; bar.addItem(i) }
        func sys(_ t: String, _ s: Selector, _ k: String, _ f: NSEvent.ModifierFlags = .command) -> NSMenuItem { let i = NSMenuItem(title: t, action: s, keyEquivalent: k); i.keyEquivalentModifierMask = f; return i }
        let prefs = sys("Settings...", #selector(showSettings), ","); prefs.target = self
        sub("Letterbox", [prefs, .separator(), sys("Hide Letterbox", #selector(NSApplication.hide(_:)), "h"), sys("Quit Letterbox", #selector(NSApplication.terminate(_:)), "q")])
        sub("Edit", [sys("Undo", Selector(("undo:")), "z"), sys("Cut", #selector(NSText.cut(_:)), "x"), sys("Copy", #selector(NSText.copy(_:)), "c"), sys("Paste", #selector(NSText.paste(_:)), "v"), sys("Select All", #selector(NSText.selectAll(_:)), "a")])
        for g in ["Email", "Write", "Go to", "App"] {
            let layouts: [NSMenuItem] = g != "App" ? [] : MailLayout.allCases.map { l in let i = NSMenuItem(title: l.title, action: #selector(pickLayout(_:)), keyEquivalent: ""); i.target = self; i.representedObject = l.rawValue; return i } + [NSMenuItem.separator()] + ["Newest Message at the Bottom", "Newest Message at the Top"].enumerated().map { n, t in let i = NSMenuItem(title: t, action: #selector(pickOrder(_:)), keyEquivalent: ""); i.target = self; i.tag = n; return i } + [NSMenuItem.separator()]
            sub(g == "App" ? "View" : g, layouts + Command.all.filter { $0.group == g }.map { c in
                // Keys are handled by the window, so the menu only names them.
                let i = NSMenuItem(title: "\(c.title)   \(main.model.shortcuts.keys(c.id).first.map(KeyName.pretty) ?? "")", action: #selector(runCommand(_:)), keyEquivalent: ""); i.target = self; i.representedObject = c.id; return i })
        }
        sub("Window", [sys("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), sys("Close", #selector(NSWindow.performClose(_:)), "w")])
        return bar
    }
}
