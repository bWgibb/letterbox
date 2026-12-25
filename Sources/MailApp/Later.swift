import AppKit
import MailCore

/// Asks when to send. Alex types a time or picks one, and always sees the exact day and time before he presses Return.
@MainActor final class TimePicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSDatePickerCellDelegate {
    private final class Panel: NSPanel {
        var key: (NSEvent) -> Bool = { _ in false }
        override var canBecomeKey: Bool { true }
        override func sendEvent(_ e: NSEvent) { if e.type == .keyDown, key(e) { return }; super.sendEvent(e) }
    }
    private let panel: Panel, field = NSTextField(), table = NSTableView(), scroll = NSScrollView(), calendar = NSDatePicker(), clock = NSDatePicker(), foot = label("", 12, .regular, Ink.dim), go = NSButton(), goKeep = NSButton(), done: (Date, Bool) -> Void, place: String?
    private var rows: [(name: String, date: Date?)] = [], exact = false, shown: Date?
    private(set) static var current: TimePicker?
    /// Scheduling clears the email from `clears`, the list it's in, unless Alex chooses to keep it there. `done` hears whether to clear it.
    static func show(_ notes: [String], clears: String?, over w: NSWindow, _ done: @escaping (Date, Bool) -> Void) { current?.close(); current = TimePicker(notes, clears, w, done) }

    private init(_ notes: [String], _ clears: String?, _ w: NSWindow, _ done: @escaping (Date, Bool) -> Void) {
        self.done = done; place = clears
        let warn = NSTextField(wrappingLabelWithString: notes.map { $0 + "." }.joined(separator: " ")), width: CGFloat = 400; warn.font = .systemFont(ofSize: 12); warn.textColor = Ink.warn; warn.preferredMaxLayoutWidth = width - 32
        let extra = notes.isEmpty ? 0 : ceil(warn.sizeThatFits(NSSize(width: width - 32, height: 400)).height) + 8, height = 266 + extra
        panel = Panel(contentRect: NSRect(x: w.frame.midX - width / 2, y: w.frame.midY - height / 2, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        let v = Box(Ink.pane, radius: 12); v.edge = Ink.edge; panel.contentView = v; panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        // Box counts from the top.
        field.frame = NSRect(x: 16, y: 13, width: width - 32, height: 24); field.placeholderString = "Send when? Such as mon 8am, or in 2 hours"; field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none; field.font = .systemFont(ofSize: 15); field.delegate = self; field.setAccessibilityLabel("Send when")
        table.addTableColumn(NSTableColumn(identifier: .init("c"))); table.headerView = nil; table.backgroundColor = .clear; table.rowHeight = 30; table.dataSource = self; table.delegate = self; table.target = self; table.action = #selector(clicked); table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        scroll.frame = NSRect(x: 6, y: 44, width: width - 12, height: 148); scroll.documentView = table; scroll.drawsBackground = false
        for (p, style, e, f) in [(calendar, NSDatePicker.Style.clockAndCalendar, NSDatePicker.ElementFlags.yearMonthDay, NSRect(x: 16, y: 44, width: 180, height: 148)), (clock, .textFieldAndStepper, .hourMinute, NSRect(x: 230, y: 60, width: 130, height: 26))] {
            p.datePickerStyle = style; p.datePickerElements = e; p.frame = f; p.isBordered = style == .textFieldAndStepper; p.drawsBackground = false; p.target = self; p.action = #selector(turned); p.delegate = self; p.isHidden = true; v.addSubview(p) }
        foot.frame = NSRect(x: 16, y: 200, width: width - 32, height: 18); warn.frame = NSRect(x: 16, y: 222, width: width - 32, height: extra)
        var right = width - 12
        for (b, t, a) in [(go, "Schedule  ↩", #selector(hitGo)), (goKeep, "Schedule and Keep in \(clears ?? "")  ⇧↩", #selector(hitGoKeep))] where b === go || clears != nil {
            b.title = t; b.target = self; b.action = a; b.bezelStyle = .rounded; b.refusesFirstResponder = true; b.sizeToFit()
            right -= b.frame.width; b.frame.origin = NSPoint(x: right, y: 226 + extra); right -= 8; v.addSubview(b) }
        go.bezelColor = Ink.accent
        for x in [field, scroll, foot, warn] as [NSView] { v.addSubview(x) }
        fill(); w.addChildWindow(panel, ordered: .above)
        if NSApp.activationPolicy() == .regular { panel.makeKeyAndOrderFront(nil) }
        panel.makeFirstResponder(field)
        panel.key = { [weak self] e in
            guard let self, let k = WindowController.name(e) else { return false }
            switch k { case "return": if !e.isARepeat { self.choose(keep: false) }; return true; case "shift+return": if !e.isARepeat { self.choose(keep: true) }; return true; case "esc": self.close(); return true; default: return k.hasPrefix("cmd+") && k.hasSuffix("return") }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(lost), name: NSWindow.didResignKeyNotification, object: panel)
    }
    @objc private func lost() { close() }
    func close() { NotificationCenter.default.removeObserver(self); panel.parent?.removeChildWindow(panel); panel.orderOut(nil); if Self.current === self { Self.current = nil } }

    /// Fills in the box as if Alex had typed it.
    func type(_ s: String) { field.stringValue = s; fill() }
    private func fill() {
        let s = field.stringValue.trimmingCharacters(in: .whitespaces); var pick = 0
        if s.isEmpty { let o = LaterTime.offers(); rows = o.list.map { ($0.name, $0.date) } + [("Choose a date...", nil)]; pick = o.pick }
        else if let d = LaterTime.read(s) { rows = [("Send", d)] } else { rows = [] }
        table.reloadData(); if !rows.isEmpty { table.selectRowIndexes([pick], byExtendingSelection: false) }; tell()
    }
    private func tell() {
        let d = chosen; shown = d; go.isEnabled = d != nil; goKeep.isEnabled = d != nil
        foot.stringValue = d.map { "Sends " + When.due($0) } ?? (exact ? "That time has passed, or the clocks skip it" : rows.isEmpty ? "Try mon 8am, tomorrow 2:30pm, dec 24 noon or in 2 hours" : "↩ Pick the day and time")
    }
    var says: String { rows.map { $0.name + ($0.date.map { " " + When.due($0) } ?? "") }.joined(separator: " | ") + " / " + foot.stringValue + (place != nil ? " / " + goKeep.title : "") }
    private var chosen: Date? {
        if exact { let c = Calendar.current, t = c.dateComponents([.hour, .minute], from: clock.dateValue); return LaterTime.at(t.hour!, t.minute!, on: calendar.dateValue, calendar: c).flatMap { LaterTime.still($0) } }
        return rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].date : nil
    }
    func choose(keep: Bool) {
        if !exact, rows.indices.contains(table.selectedRow), rows[table.selectedRow].date == nil { showCalendar(); return }
        // The clock keeps back a digit until Alex leaves that part of it. If that changes the time, he sees the new one before it counts.
        if exact { let was = shown; if panel.firstResponder === clock { panel.makeFirstResponder(nil); panel.makeFirstResponder(clock) }; if chosen != was { tell(); return } }
        // A list left open for a while may offer a time that has passed.
        // "in 5 minutes" counts from the moment Alex presses Return.
        let typed = field.stringValue.trimmingCharacters(in: .whitespaces), counts = !exact && typed.lowercased().hasPrefix("in ")
        guard let d = (counts ? LaterTime.read(typed) : chosen).flatMap({ LaterTime.still($0) }) else { if !exact { fill() } else { tell() }; return }
        close(); done(d, place != nil && !keep)
    }
    private func showCalendar() {
        exact = true; let c = Calendar.current, next = c.date(byAdding: .day, value: 1, to: Date())!
        calendar.minDate = Date(); calendar.maxDate = c.date(byAdding: .day, value: 364, to: Date()); calendar.dateValue = next; clock.dateValue = c.date(bySettingHour: 8, minute: 0, second: 0, of: next)!
        scroll.isHidden = true; field.isHidden = true; calendar.isHidden = false; clock.isHidden = false; panel.makeFirstResponder(clock); tell()
    }
    @objc private func turned() { tell() }
    /// The calendar says nothing when the arrow keys change its day, only that it's about to.
    nonisolated func datePickerCell(_ c: NSDatePickerCell, validateProposedDateValue v: AutoreleasingUnsafeMutablePointer<NSDate>, timeInterval: UnsafeMutablePointer<TimeInterval>?) { DispatchQueue.main.async { [weak self] in self?.tell() } }
    @objc private func hitGo() { choose(keep: false) }
    @objc private func hitGoKeep() { choose(keep: true) }
    func tableViewSelectionDidChange(_ n: Notification) { tell() }
    @objc private func clicked() { if table.clickedRow >= 0 { choose(keep: NSEvent.modifierFlags.contains(.shift)) } }
    func controlTextDidChange(_ n: Notification) { fill() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        guard s == #selector(NSResponder.moveDown(_:)) || s == #selector(NSResponder.moveUp(_:)) else { return false }
        if !rows.isEmpty { table.selectRowIndexes([max(0, min(rows.count - 1, table.selectedRow + (s == #selector(NSResponder.moveDown(_:)) ? 1 : -1)))], byExtendingSelection: false) }
        return true
    }
    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let v = NSTableCellView(), a = label(rows[r].name), b = label(rows[r].date.map(When.due) ?? "", 13, .regular, Ink.dim); b.alignment = .right
        a.frame = NSRect(x: 8, y: 6, width: 150, height: 18); b.frame = NSRect(x: 150, y: 6, width: 204, height: 18); v.addSubview(a); v.addSubview(b); return v
    }
}

extension LaterJob {
    /// What to tell Alex about it. `newer` means the draft on screen isn't the version he scheduled.
    func words(_ home: LaterHome?, newer: Bool, now: Date = Date()) -> (title: String, more: String, bad: Bool) {
        let at = When.due(date)
        switch state {
        case .asking: return ("Not known yet whether this is scheduled", "\(Say.Host) didn't answer. This Mac keeps asking.", true)
        case .sending: return ("Being sent now", "", false)
        case .sent: return ("Sent", "", false)
        case .cancelled: return ("Cancelled", "", false)
        case .lost: return ("Not scheduled any more. It was due \(at)", "\(Say.Host) no longer has it.", true)
        case .unknown: return ("Not known whether this went", "Gmail didn't answer when \(Say.host) sent it \(at). Look in Sent before you send it again.", true)
        case .held:
            let reason = switch why {
            case "changed": "The draft was changed after you scheduled it." + (newer ? " This is the newer version." : "")
            case "gone": "Its draft was deleted, or sent from somewhere else."
            case "another": "Another version of it went first, from one of your Macs. Pick a new time to send this one too."
            case "refused": "Gmail refused it (\(detail))."
            case "late": switch detail { case "offline", "busy": "\(Say.Host) couldn't reach Gmail for an hour after that."; case "signin": "\(Say.Host)'s Gmail sign-in had ended."; default: "\(Say.Host) was off until more than an hour after that." }
            default: "\(Say.Host) didn't say why." }
            return ("Not sent. It was due \(at)", reason, true)
        case .scheduled:
            if newer { return ("Won't be sent. It was due \(at)", "The draft was changed after you scheduled it. This is the newer version.", true) }
            let title = "Sends \(at)"
            guard let home else { return (title, "Held by \(Say.host), so this Mac can be closed.", false) }
            if now.timeIntervalSince(home.heard) > 600 { return (title, "This Mac last reached \(Say.host) \(When.long(home.heard)). It can still go on time without this Mac.", false) }
            if home.heard > date.addingTimeInterval(3600) { return ("Not sent on time. It was due \(at)", "It won't go by itself any more. \(Say.Host) can't reach Gmail to see whether it went from one of your Macs, and keeps trying.", true) }
            if !home.alive { return (title, "The part of \(Say.host) that sends has stopped, so this may not go on time.", true) }
            if home.signin == "ended" { return (title, "\(Say.Host)'s Gmail sign-in has ended, so this can't go until you sign in again there.", true) }
            if home.signin == "offline" { return (title, "\(Say.Host) can't reach Gmail right now. It keeps trying.", true) }
            if now > date.addingTimeInterval(90) { return (title, "It's a little late. \(Say.Host) is still trying.", true) }
            return (title, "Held by \(Say.host), so this Mac can be closed.", false)
        }
    }
}

extension Model {
    /// How the list of scheduled mail is doing, in one line.
    var laterNote: String {
        let homes = accounts.filter { account == nil || account == $0 }.compactMap { a in store.laterHome(a).map { (a, $0) } }
        guard let last = homes.map(\.1.heard).min() else { return "\(Say.Host) hasn't answered yet" }
        if let bad = homes.first(where: { $0.1.signin == "ended" }) { return "\(Say.Host) needs a new Gmail sign-in for \(accountName(bad.0))" }
        if homes.contains(where: { !$0.1.alive }) { return "\(Say.Host) isn't sending" }
        if homes.contains(where: { $0.1.signin == "offline" }) { return "\(Say.Host) can't reach Gmail right now" }
        return Date().timeIntervalSince(last) < 120 ? "\(Say.Host) answered just now" : "\(Say.Host) last answered " + When.long(last)
    }
    func saidNo(_ e: Error) -> String { switch e { case LaterError.no(let w): w; case LaterError.unsure: "\(Say.Host) didn't answer"; default: SyncEngine.reason(e) } }

    /// The time picker for the stored draft on screen.
    func laterReviewed() {
        guard let t = open, let r = review else { onToast(open == nil && view == .drafts && !threads.isEmpty ? "Open the draft first" : "There's no draft here to send"); return }
        guard drawn == r.draft.message, !leaving.contains(r.draft.message) else { return }
        if let p = r.out.problems.first { onToast("Can't send: " + p); return }
        if r.state != nil { onToast("It isn't known whether this already went. See the Outbox."); openOutbox(); return }
        if let j = r.later, j.busy { onToast(j.state == .sending ? "It's being sent right now" : "First say whether it went"); return }
        onPickTime(r.notes, clears(t), nil) { [weak self] d, done in self?.scheduleReviewed(d, done: done, r, t) }
    }
    /// The list that scheduling takes this email out of.
    func clears(_ t: MailThread) -> String? { let c = doneChange(t); return c.isEmpty ? nil : c.contains { $0.remove.contains(Label.inbox) } ? "Inbox" : Label.aside }
    /// What was on screen when Alex picked the time is what's scheduled, even if it was replaced while he chose.
    func scheduleReviewed(_ date: Date, done: Bool, _ r: Review, _ t: MailThread) {
        let id = r.draft.message
        guard let e = engines[t.key.account], !leaving.contains(id) else { return }
        guard review?.draft == r.draft, writer?.held != true else { onToast("Not scheduled. The draft changed while you were choosing a time."); cue(.stopped); return }
        // A new time for something the server already has stays on screen, unless this clears it from the list it's in.
        if let j = r.later, j.message == id, [.scheduled, .held].contains(j.state) {
            let also = done ? doneChange(t) : [], next = below(t.key); onToast("Scheduling")
            Task {
                @MainActor func retimed() { filed(also); cue(.scheduled); if !also.isEmpty, open?.key == t.key, t.key.draft == nil { advance(to: next) }; onToast("Scheduled for " + When.due(date) + (also.isEmpty ? "" : undoDone)); onStatus() }
                do { try await e.move(j, to: date, after: also, again: knowsItWent(r)); retimed() }
                catch SendError.earlier { toldItWent.insert(id); cue(.stopped); onToast("The time is unchanged. \(Outgoing.went). Pick the time again to send this one too.") } catch {
                    // No answer doesn't mean no change. Asking again for the same time settles it, now or in a later round.
                    try? await e.refreshLater()
                    if error as? LaterError != .unsure { cue(.stopped); onToast("The time is unchanged. \(saidNo(error)).") }
                    else if store.moving(j.id) { cue(.stopped); onToast("\(Say.Host) didn't answer, so it isn't known yet whether the time changed. This Mac keeps asking.") }
                    else if store.later(id: j.id)?.due == Int64(date.timeIntervalSince1970) { retimed() }   // or the engine has said why not
                }
                reload(); if open?.key == t.key { refreshReview(); onThread() } }
            return
        }
        let also = done ? doneChange(t) : [], next = after(t.key), under = done ? below(t.key) : nil, clears = done && t.key.draft == nil
        onToast("Scheduling"); leaving.insert(id); if clears { clearing.insert(t.key) }
        if t.key.draft != nil { advance(to: view == .scheduled ? nil : next) } else if done { advance(to: under) } else { refreshReview(); onThread() }
        Task {
            do {
                if let j = r.later { try await e.cancel(j) }
                let job = try await e.schedule(r.draft, at: date, after: also, again: knowsItWent(r))
                scheduled(date, job, also)
            } catch { if [.changed, .went].contains(error as? SendError) { try? await e.syncOnce() }; if error as? SendError == .earlier { toldItWent.insert(id) }; scheduleFailed(error) }
            leaving.remove(id); if clears { clearing.remove(t.key) }; reload(); if open?.key == t.key { refreshReview(); onThread() }
        }
    }
    /// Offers the email back only if the archiving is in the queue for Gmail. Otherwise it follows with the server's next answer.
    func scheduled(_ date: Date, _ j: LaterJob, _ also: [Change]) { let did = !also.isEmpty && !store.waitsToArchive(j.id); if did { filed(also) }; cue(.scheduled); onToast("Scheduled for " + When.due(date) + (did ? undoDone : "")); onStatus() }
    func scheduleFailed(_ e: Error) {
        if e as? SendError != .went { failures += 1; cue(.stopped) }
        switch e {
        case LaterError.no(let why): onToast("Not scheduled. \(why). The draft is still here.")
        case LaterError.unsure: onToast("\(Say.Host) didn't answer, so it isn't known yet whether this is scheduled. This Mac keeps asking.")
        case SendError.changed: onToast("Not scheduled. Someone changed that draft after you read it. The new version is in Drafts.")
        case SendError.went: onToast(Self.wentAlready)
        case SendError.earlier: onToast("Not scheduled. \(Outgoing.went), from your other Mac or from \(Say.host). Open it and press Send later again to send this one too.")
        case SendError.already: onToast("Not scheduled. That version has already gone, or is already scheduled.")
        case SendError.blocked(let p): onToast("Not scheduled: " + (p.first ?? ""))
        default: onToast("Not scheduled. \(SyncEngine.reason(e))") }
        onStatus()
    }
    /// Takes a message back from the server. The draft is an ordinary one again only if this says yes.
    func unschedule(_ j: LaterJob) async -> Bool {
        guard let e = engines[j.account] else { onToast("Sign in to \(accountName(j.account)) first"); return false }
        do { try await e.cancel(j); return true } catch { onToast(error as? LaterError == .unsure ? "\(Say.Host) didn't answer, so it isn't known yet whether that was cancelled. This Mac keeps asking." : "Not cancelled. \(saidNo(error))."); try? await e.refreshLater(); reload(); return false }
    }
    /// Cancels, then opens the draft to type in.
    func cancelAndEdit() {
        guard let j = review?.later, let k = open?.key else { return }
        if j.busy { onToast(j.state == .sending ? "It's being sent right now" : "First say whether it went"); return }
        onToast("Cancelling"); Task { if await unschedule(j) { reload(); if open?.key == k { refreshReview(); onThread(); writer?.focusWhenReady() }; onToast("Not scheduled any more. It's back in Drafts.") } }
    }
    /// Alex looked in Sent and says whether it went.
    func settleLater(_ j: LaterJob, went: Bool) {
        guard let e = engines[j.account] else { return }
        if !went, !confirm("Check Sent first", "If Gmail did take it, sending it again means they get it twice.", "It's not in Sent") { return }
        Task { do { try await e.settle(j, went: went) } catch { onToast("\(Say.Host) has to be told first. \(saidNo(error)).") }; reload(); if open != nil { refreshReview(); onThread() }; onStatus() }
    }
}
extension LaterJob {
    /// Past the point where it can be cancelled or changed.
    var busy: Bool { state == .sending || state == .unknown }
}
