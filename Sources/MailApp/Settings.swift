import AppKit
import MailCore
import SwiftUI

@MainActor final class SettingsState: ObservableObject {
    let model: Model
    @Published var busy: String?
    @Published var message = ""
    @Published var tick = 0
    init(_ m: Model) { model = m }
    func signIn(_ a: AccountInfo) {
        busy = a.email; message = "Finish signing in with your browser."
        Task {
            defer { busy = nil; tick += 1 }
            do {
                let client = try OAuthClient.load(URL(fileURLWithPath: (a.client as NSString).expandingTildeInPath))
                let (cred, who) = try await SignIn.run(client: client, hint: a.email, transport: model.transport) { u in Task { @MainActor in NSWorkspace.shared.open(u) } }
                guard who.lowercased() == a.email.lowercased() else { message = "That was \(who). Sign in as \(a.email)."; return }
                try Keychain.save(cred, account: a.email); try model.addAccount(a.email); message = "Signed in to \(a.name). Your inbox loads first, then older mail."
                NSApp.activate()
            } catch is CocoaError { message = "The Google client file is missing: \(a.client)" } catch { message = "Sign-in didn't finish. Try again. (\(error))" }
        }
    }
}
struct SettingsView: View {
    @ObservedObject var s: SettingsState
    var body: some View {
        TabView {
            Form {
                ForEach(s.model.known + s.model.strays, id: \.email) { a in
                    let stray = !s.model.known.contains { $0.email == a.email }
                    HStack {
                        VStack(alignment: .leading) { Text(a.name); Text(stray ? "Not in config.json any more, but still signed in" : a.email).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if s.busy == a.email { ProgressView().controlSize(.small) }
                        let here = s.model.accounts.contains(a.email), bad = s.model.statuses[a.email] == .signInNeeded
                        if here && (!bad || stray) { Button("Sign out") { let n = s.model.store.unfinished(a.email); if n > 0 { s.message = "\(n) changes or messages haven't reached Gmail yet. Try again when you're online." } else { try? s.model.removeAccount(a.email); s.tick += 1 } } }
                        else { Button(bad ? "Sign in again" : "Sign in") { s.signIn(a) }.disabled(s.busy != nil) }
                    }
                }
                if s.model.known.isEmpty && s.model.strays.isEmpty {
                    Text("No accounts yet. Copy config.example.json to config.json in the folder below, fill it in, then open Letterbox again. The README explains each step.").foregroundStyle(.secondary)
                    Button("Open the folder") { NSWorkspace.shared.open(s.model.folder) }
                }
                if !s.message.isEmpty { Text(s.message).foregroundStyle(.secondary) }
            }.formStyle(.grouped).tabItem { Label("Accounts", systemImage: "person.2") }
            LayoutOptions(s: s).tabItem { Label("Layout", systemImage: "rectangle.split.2x1") }
            SoundOptions(s: s).tabItem { Label("Sounds", systemImage: "speaker.wave.2") }
            LinkOptions(s: s).tabItem { Label("Email links", systemImage: "link") }
            if s.model.lines != nil { SummaryOptions(s: s).tabItem { Label("Summaries", systemImage: "text.line.first.and.arrowtriangle.forward") } }
            ShortcutList(s: s).tabItem { Label("Shortcuts", systemImage: "keyboard") }
        }.frame(width: 560, height: 520)
    }
}
struct LayoutOptions: View {
    @ObservedObject var s: SettingsState
    var body: some View {
        let now = Binding<MailLayout>(get: { s.model.layout }, set: { s.model.setLayout($0); s.tick += 1 }), key = s.model.shortcuts.keys("layout").first.map(KeyName.pretty) ?? "the layout shortcut"
        Form {
            SwiftUI.Picker("Show mail", selection: now) { ForEach(MailLayout.allCases, id: \.self) { l in Text(l.title).tag(l) } }.pickerStyle(.radioGroup)
            Text("Press \(key) to switch at any time. Drag the line between the list and the email to change their widths.").foregroundStyle(.secondary)
            SwiftUI.Picker("Inside an email", selection: Binding<Bool>(get: { s.model.newestFirst }, set: { s.model.setNewestFirst($0); s.tick += 1 })) { Text("Newest message at the bottom").tag(false); Text("Newest message at the top").tag(true) }.pickerStyle(.radioGroup)
        }.formStyle(.grouped)
    }
}
struct SoundOptions: View {
    @ObservedObject var s: SettingsState
    var body: some View {
        Form {
            Toggle("Play a sound after Done, Send and Send Later", isOn: Binding(get: { s.model.sounds }, set: { s.model.sounds = $0; s.model.cue(.sent); s.tick += 1 }))
            Text("A soft whoosh when you press Done, one sound when Gmail has taken your message, another when it's scheduled, and your Mac's alert sound if it didn't go. New mail makes no sound.").foregroundStyle(.secondary)
        }.formStyle(.grouped)
    }
}
struct LinkOptions: View {
    @ObservedObject var s: SettingsState
    @State private var note = ""
    /// The app that opens email addresses now.
    private var now: URL? { NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:")!) }
    var body: some View {
        let mine = now?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
        Form {
            HStack { Text(mine ? "Email addresses on web pages open in Letterbox." : "Email addresses on web pages open in \(now.map { FileManager.default.displayName(atPath: $0.path) } ?? "no app")."); Spacer()
                if !mine { Button("Use Letterbox") { Task { do { try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "mailto"); note = "" } catch { note = "macOS didn't change it." }; s.tick += 1 } } } }
            Text("Clicking one starts a new message that you can see before anything is sent or saved. Addresses in emails always open here.").foregroundStyle(.secondary)
            if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
        }.formStyle(.grouped)
    }
}
struct SummaryOptions: View {
    @ObservedObject var s: SettingsState
    private var state: String {
        switch s.model.summaryProblem {
        case nil: "On."
        case .notInstalled: "Off, because Claude Code isn't installed on this Mac."
        case .signedOut: "Paused. Claude needs you to sign in again. In Terminal, run: claude auth login"
        case .limit: "Paused. Your Claude plan has reached its limit for now. The app tries again by itself."
        case .failed: "Paused. Claude couldn't be reached. The app tries again by itself."
        }
    }
    var body: some View {
        Form {
            Toggle("Show a one-line summary for each email in long threads", isOn: Binding(get: { s.model.summarize }, set: { s.model.summarize = $0; s.tick += 1 }))
            Text("In threads of \(Summary.least) or more emails, collapsed emails show what each one said instead of its first words. Claude writes the lines through your subscription, so those threads are sent to Anthropic.").foregroundStyle(.secondary)
            if s.model.summarize { HStack { Text(state).textSelection(.enabled); Spacer(); if s.model.summaryProblem != nil { Button("Try again") { let q = s.model.lines; Task { await q?.retry(); try? await Task.sleep(for: .seconds(6)); s.tick += 1 } } } } }
        }.formStyle(.grouped)
    }
}
struct ShortcutList: View {
    @ObservedObject var s: SettingsState
    @State private var editing: String?
    @State private var typed: [String] = []
    @State private var note = "Click a shortcut, then press the new key or keys."
    @State private var monitor: Any?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(Command.all) { c in
                HStack {
                    Text(c.title); Spacer()
                    if s.model.shortcuts.changes[c.id] != nil { Button("Reset") { stop(); try? s.model.shortcuts.set(c.id, nil); s.tick += 1 }.buttonStyle(.link) }
                    Button { start(c) } label: { Text(editing == c.id ? (typed.isEmpty ? "Press keys" : KeyName.pretty(typed.joined(separator: " "))) : keys(c.id)).frame(minWidth: 130) }
                }
            }
            Text(note).foregroundStyle(.secondary).padding(.horizontal).padding(.bottom, 10)
        }.onDisappear { stop() }
    }
    private func keys(_ id: String) -> String { let k = s.model.shortcuts.keys(id); return k.isEmpty ? "Not set" : k.map(KeyName.pretty).joined(separator: "  or  ") }
    private func start(_ c: Command) {
        stop(); editing = c.id; typed = []; note = "Press the keys for \(c.title), such as E, or G then I. Press Esc to cancel."
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let k = WindowController.name(e) else { return nil }
            if k == "esc" { stop(); return nil }
            typed.append(k); let n = typed.count
            Task { if n == 1 { try? await Task.sleep(for: .milliseconds(900)) }; if editing == c.id && typed.count == n { finish(c) } }
            return nil
        }
    }
    private func finish(_ c: Command) {
        let k = typed.prefix(2).joined(separator: " "); stop()
        if let x = s.model.shortcuts.clash(k, except: c.id) { note = "\(KeyName.pretty(k)) is already used by \(x.title). Change that one first."; return }
        do { try s.model.shortcuts.set(c.id, [k]); note = "\(c.title) is now \(KeyName.pretty(k))." } catch { note = "Could not save the shortcut." }
        s.tick += 1
    }
    private func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; editing = nil; typed = [] }
}
