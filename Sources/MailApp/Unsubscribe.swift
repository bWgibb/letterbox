import AppKit
import MailCore

/// Leaving a mailing list from the top of an email, as in Gmail.
extension Model {
    /// The way out this email offers. Only if Gmail confirmed the sender: an answer to anyone else would only tell them that the address is read.
    func exit(_ m: MailMessage, _ b: MessageBody?) -> ListExit? {
        guard let x = b?.exit, m.verified, !m.isDraft, !m.labels.contains(Label.sent), !own.contains(m.from.email.lowercased()), warning(m) == nil else { return nil }; return x
    }
    /// Where one request is enough. An address on Alex's own network never is; that one can only open in the browser, like any link.
    private func oneClick(_ x: ListExit, _ k: String) -> URL? { refusedExit.contains(k) ? nil : x.ask.flatMap { Pictures.safe($0.absoluteString) } }
    private func key(_ m: MailMessage, _ x: ListExit) -> String { m.account + "\n" + x.list }
    /// What the button says, and whether it can be pressed.
    func exitButton(_ m: MailMessage, _ b: MessageBody?) -> [String: Any]? {
        guard let x = exit(m, b) else { return nil }; let k = key(m, x)
        if askingExit.contains(k) { return ["word": "Unsubscribing...", "tip": "", "off": true] }
        if let d = store.left(m.account, x.list) { return ["word": "Unsubscribed", "tip": "Since \(When.long(d)). Click to ask again.", "off": false, "done": true] }
        if oneClick(x, k) != nil { return ["word": "Unsubscribe", "tip": "Takes you off this mailing list. Asks you first.", "off": false] }
        return x.page.map { ["word": "Unsubscribe ↗", "tip": "Opens \($0.host() ?? "a page") in your browser", "off": false] } ?? ["word": "Unsubscribe", "tip": "Opens a message for you to send", "off": false]
    }
    /// Without an ID, the newest message in the open email that can be unsubscribed from.
    func unsubscribe(_ id: String? = nil) {
        guard let o = open else { onToast("Open an email first"); return }
        var found: (m: MailMessage, x: ListExit)?
        for m in o.messages.reversed() where id == nil || m.id == id { if let x = exit(m, (try? store.body(m.account, m.id)) ?? nil) { found = (m, x); break } }
        guard let (m, x) = found else { onToast("This email doesn't offer a way to unsubscribe"); return }
        let who = m.from.display, k = key(m, x); guard !askingExit.contains(k) else { return }
        if let u = oneClick(x, k) {
            let before = store.left(m.account, x.list).map { " It already said yes on \(When.long($0))." } ?? ""
            guard confirm("Unsubscribe from \(who)?", "Letterbox will ask \(m.from.email) to take you off this list. Undo can't take that back." + before, "Unsubscribe") else { return }
            askingExit.insert(k); onThread(); let send = postExit
            Task {
                let answer = try? await send(u); askingExit.remove(k)
                if let answer, (200..<300).contains(answer) { try? store.leave(m.account, x.list); onToast("Unsubscribed from \(who). It can take a few days to stop.") }
                else if answer != nil { refusedExit.insert(k); onToast("\(who) didn't confirm that. Click Unsubscribe again to open its web page instead.") }
                else { onToast("No answer from \(who), so you may still be subscribed. Check the connection and try again.") }
                onThread()
            }
        } else if let u = x.page { onToast("Finish unsubscribing in your browser"); openPage(u) }
        else if let l = x.mail.flatMap({ MailLink($0) }) { compose(l, from: m.account); if l.hidden.isEmpty { windows.last?.tell("Send this to unsubscribe from \(who).") } }
    }
}
