import AppKit
@testable import MailCore
import SwiftUI

/// Motion and sound: what moves, what never does, and one sound per message, once it's known what became of it.
extension Demo {
    static func feel(_ g: FakeGmail, _ h: FakeHome, _ m: Model, _ w: WindowController, _ out: URL) async throws {
        let e = m.engines["me@example.com"]!; m.savePause = 0.2; patience = 200
        m.sounds = true; var heard: [Cue] = []; m.onCue = { heard.append($0) }
        func settle(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func press(_ k: String) { for x in k.split(separator: " ") { if !w.press(String(x)) { check("key \(x) is used", false) } } }
        func open(_ t: String) async {
            g.add(mail(t, from: "Mark Example <mark@example.com>", to: "Me <me@example.com>", subject: "Case " + t, text: "Question about \(t)", minutesAgo: 30)); g.agent(draft(subject: "Case " + t, html: "<p>Hi Mark,</p><p>Yes.</p>"), thread: t)
            try? await e.syncOnce(); await settle(); m.go(.drafts); m.setOpen(m.threads.first { $0.subject == "Case " + t }); await wait("\(t) is ready") { m.writer?.ready == true && m.drawn == m.review?.draft.message } }
        func finds(_ t: String) -> Bool { g.sent.contains { Mime($0).header("Subject") == "Case " + t } }

        // The note
        check("nothing moves at the start", !w.noteMoves && w.placesMove.isEmpty, "\(w.placesMove)"); m.setOpen(nil); m.go(.inbox)
        press("j"); press("k"); check("J and K move nothing", !w.noteMoves && w.placesMove.isEmpty)
        let n = m.threads.count; press("e"); check("and it doesn't wait", heard == [.done]); check("Done takes the row away at once", m.threads.count == n - 1 && w.list.items.filter { if case .thread = $0 { return true }; return false }.count == n - 1); check("and only the note comes in", w.noteMoves && w.placesMove.isEmpty)
        check("from below, as it sits at the bottom", w.noteFrom == -8, "\(w.noteFrom)"); await wait("then it's still") { !w.noteMoves }; press("e"); check("a second note only changes the words", !w.noteMoves && w.said.contains("done")); press("z"); press("z"); check("so does Undo", !w.noteMoves && m.threads.count == n)
        press("g d"); press("g i"); check("going somewhere moves nothing", !w.noteMoves && w.placesMove.isEmpty, "\(w.placesMove)")
        check("the note stays its five seconds", w.noteShown); await wait("and then goes") { !w.noteShown }; check("and leaves nothing running", !w.noteMoves); check("Done has a sound, at once and once each, and Undo has none", heard == [.done, .done], "\(heard)"); heard = []
        m.onToast("Getting the file"); m.onToast(""); check("a note that's called off goes at once", !w.noteShown && !w.noteMoves)

        // Sent
        await open("feel1"); let gate = Gate(); g.arriving = { if $0.contains("send") { await gate.wait() } }; m.writer!.send(done: false); await settle(600); check("no sound while it's on its way", heard.isEmpty && !finds("feel1"), "\(heard)")
        gate.open(); g.arriving = nil; await wait("sent") { finds("feel1") && !heard.isEmpty }; await settle(); check("one sound when Gmail has it", heard == [.sent], "\(heard)"); heard = []
        await open("feel2"); _ = await m.writer!.ask("(document.getElementById('own').focus(), document.execCommand('insertText', false, 'More. '))"); await settle(); m.writer!.send(done: false); await wait("an edited one is sent") { finds("feel2") && !heard.isEmpty }; await settle(); check("the same for one Alex changed", heard == [.sent], "\(heard)"); heard = []

        // Not sent
        await open("feel3"); m.onToast(""); m.onToast("Test"); check("with the draft at the bottom, the note comes in from the top", w.noteFrom == 8, "\(w.noteFrom)"); g.failPaths["messages/send"] = 400; m.writer!.send(done: false); await wait("refused") { w.said.hasPrefix("Not sent") }; await settle(); check("the alert sound when it didn't go", heard == [.stopped] && !finds("feel3"), "\(heard)"); g.failPaths = [:]; heard = []
        await open("feel4"); m.writer!.set("To", "mark@"); await settle(); m.writer!.send(done: false); await wait("turned down") { !heard.isEmpty }; await settle(); check("and when an address isn't whole", heard == [.stopped] && !finds("feel4"), "\(heard)"); heard = []

        // Scheduled
        await open("feel5"); check("no place for Scheduled yet", !w.scheduledPlace.shown); var moved: [String: CGFloat] = [:]; let status = m.onStatus, list = m.onList; m.onStatus = { status(); moved.merge(w.placesMove) { a, _ in a } }; m.onList = { list(); moved.merge(w.placesMove) { a, _ in a } }
        press("cmd+opt+return"); await wait("the time picker opens") { TimePicker.current != nil }; TimePicker.current!.type("mon 8am"); TimePicker.current!.choose(keep: false); await wait("scheduled") { w.scheduledPlace.shown && !heard.isEmpty }; await settle()
        check("scheduling has a sound of its own", heard == [.scheduled], "\(heard)"); check("Scheduled comes in, and the places below make room", Set(moved.keys) == ["Scheduled", "Needs Me", "Set Aside", "Sent", "All mail", "Trash", "Labels"] && moved["Scheduled"] == 0 && moved.values.filter { $0 == 50 }.count == 6, "\(moved)"); heard = []; await settle(); check("then they're still", w.placesMove.isEmpty)
        moved = [:]; press("g h"); press("g i"); check("going there and back moves nothing", moved.isEmpty, "\(moved)")

        // Turned off
        m.sounds = false; await open("feel6"); m.writer!.send(done: false); await wait("sent") { finds("feel6") && w.said.hasPrefix("Sent") }; await settle(); check("no sound when Alex has turned them off", heard.isEmpty, "\(heard)"); m.sounds = true
        for c in [Cue.done, .sent] { check("the app has the sound for \(c)", Sounds.bundled[c].flatMap { NSSound(contentsOfFile: $0, byReference: true) } != nil) }
        for (c, f) in Sounds.files { check("macOS still has the sound for \(c)", NSSound(contentsOfFile: f, byReference: true) != nil, f) }

        let s = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(s: SettingsState(m)))); s.isReleasedWhenClosed = false; s.setFrameOrigin(NSPoint(x: -6000, y: 0)); s.orderBack(nil); await settle()
        func tabs(_ v: NSView) -> NSSegmentedControl? { (v as? NSSegmentedControl) ?? v.subviews.lazy.compactMap(tabs).first }
        let v = s.contentView!; if let t = tabs(v) { check("every page of Settings has room for its name", t.fittingSize.width <= v.bounds.width, "\(t.fittingSize.width)"); if let i = (0..<t.segmentCount).first(where: { t.label(forSegment: $0) == "Sounds" }) { t.selectedSegment = i; t.sendAction(t.action, to: t.target); await settle() } }
        if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("80-settings.png")) }
    }
}
