import AppKit

/// Motion, only for things that turn up by themselves. What Alex does with a key or a click changes at once, and nothing here ever delays it.
/// The rules, and where they come from, are in docs/HOW-IT-WORKS.md under "Motion and sound".
@MainActor enum Motion {
    static let enter = 0.18, leave = 0.12
    /// Starts fast and settles, so it reads as quick.
    private static let out = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    private static let key = "feel"
    private static func run(_ v: NSView, _ all: [(String, CGFloat, CGFloat)], _ time: Double, stays: Bool = false) {
        let g = CAAnimationGroup(); g.animations = all.map { let a = CABasicAnimation(keyPath: $0.0); a.fromValue = $0.1; a.toValue = $0.2; return a }
        g.duration = time; g.timingFunction = out; if stays { g.fillMode = .forwards; g.isRemovedOnCompletion = false }
        v.wantsLayer = true; v.layer?.add(g, forKey: key)
    }
    /// macOS's Reduce Motion setting: things may fade, but not travel.
    private static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// From `up` points above its place, or below it if negative. Some layers count from the top and some from the bottom.
    private static func travel(_ v: NSView, _ up: CGFloat) -> [(String, CGFloat, CGFloat)] { v.wantsLayer = true; return up == 0 || still ? [] : [("transform.translation.y", v.layer?.superlayer?.contentsAreFlipped() == true ? -up : up, 0)] }
    /// Fades in. The view is already in place, so a click on it works from the start.
    static func arrive(_ v: NSView, from up: CGFloat = 0) { run(v, [("opacity", 0, 1)] + travel(v, up), enter) }
    /// Travels to where it is now from where it was.
    static func shift(_ v: NSView, from up: CGFloat) { let t = travel(v, up); if !t.isEmpty { run(v, t, enter) } }
    /// Fades out and stays that way until `stop`, so the caller has to hide it.
    static func fade(_ v: NSView) { run(v, [("opacity", 1, 0)], leave, stays: true) }
    static func stop(_ v: NSView) { v.layer?.removeAnimation(forKey: key) }
    /// How far above its place it starts from, for the tests.
    static func start(_ v: NSView) -> CGFloat {
        guard let g = v.layer?.animation(forKey: key) as? CAAnimationGroup, let a = g.animations?.compactMap({ $0 as? CABasicAnimation }).first(where: { $0.keyPath == "transform.translation.y" }), let l = v.layer, let up = l.superlayer, let root = v.window?.contentView?.layer, let y = a.fromValue as? CGFloat else { return 0 }
        return up.convert(CGPoint(x: 0, y: l.position.y + y), to: root).y - up.convert(CGPoint(x: 0, y: l.position.y), to: root).y
    }
    static func on(_ v: NSView) -> Bool { v.layer?.animation(forKey: key) != nil }
}

/// What Alex hears after Done, Send or Send Later. Each one says what happened, so none plays before it's known. `done` answers the key itself.
enum Cue { case sent, scheduled, stopped, done }
@MainActor final class Sounds {
    /// Apple's own sound for Send Later, played from where macOS keeps it. The app holds no copy. If macOS drops it, it's silent.
    static let files: [Cue: String] = [.scheduled: "/System/Library/PrivateFrameworks/IMDaemonCore.framework/Versions/A/Resources/Sent Scheduled Message.caf"]
    /// Sounds kept in the app. Done is "Cinematic Woosh SFX-010" by AudioPapkin, public domain (CC0), https://freesound.org/people/AudioPapkin/sounds/648729/ (trimmed and made quieter).
    static var bundled: [Cue: String] { [Cue.done: "done", .sent: "sent"].compactMapValues { Bundle.main.path(forResource: $0, ofType: "wav") } }
    /// A few of each, so a run of Done lets one sound finish while the next begins. Cutting one short makes a click.
    private let ready = files.merging(bundled) { _, b in b }.mapValues { f in (0..<4).compactMap { _ in NSSound(contentsOfFile: f, byReference: false) } }
    /// `stopped` is the alert sound Alex has chosen in macOS.
    func play(_ c: Cue) { if c == .stopped { NSSound.beep() } else { (ready[c]?.first { !$0.isPlaying })?.play() } }
}
