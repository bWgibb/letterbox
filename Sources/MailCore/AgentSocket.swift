import Darwin
import Foundation

/// The line between the command and the running app: a socket file in the app's own folder, which only Alex's user can open.
/// One request and one answer for each connection. Each side says it's finished by closing its half.
public final class AgentSocket: Sendable {
    public static func path(_ folder: URL) -> String { folder.appendingPathComponent("agent.sock").path }
    private let fd: Int32, path: String
    private static func address(_ p: String) throws -> sockaddr_un {
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); let b = Array(p.utf8)
        guard b.count < MemoryLayout.size(ofValue: a.sun_path) else { throw SQLError(description: "the socket's path is too long") }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }; return a
    }
    private static func with<T>(_ a: sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T { withUnsafePointer(to: a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } }
    private static func ready(_ s: Int32) { var on: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) }
    /// Lets the next call wait until `by` and no longer. A side that sends a little now and then gets no extra time. False once the time is up.
    private static func wait(_ s: Int32, _ o: Int32, _ by: ContinuousClock.Instant) -> Bool {
        let left = ContinuousClock.now.duration(to: by).components, us = left.seconds * 1_000_000 + left.attoseconds / 1_000_000_000_000; if us <= 0 { return false }
        var t = timeval(tv_sec: Int(us / 1_000_000), tv_usec: Int32(us % 1_000_000)); return setsockopt(s, SOL_SOCKET, o, &t, socklen_t(MemoryLayout<timeval>.size)) == 0 || errno == EINVAL   // the Mac says so when the other side has left, and then nothing waits
    }
    private static func send(_ s: Int32, _ d: Data, by: ContinuousClock.Instant) -> Bool {
        d.withUnsafeBytes { p in
            var at = 0
            while at < p.count { guard wait(s, SO_SNDTIMEO, by) else { return false }; let n = Darwin.write(s, p.baseAddress! + at, min(65536, p.count - at)); if n > 0 { at += n } else if errno != EINTR { return false } }
            return true }
    }
    /// Everything until the other side is finished, or nil if it stopped halfway or went on too long.
    private static func all(_ s: Int32, limit: Int, by: ContinuousClock.Instant) -> Data? {
        var out = Data(), b = [UInt8](repeating: 0, count: 65536)
        while true {
            guard wait(s, SO_RCVTIMEO, by) else { return nil }
            let n = Darwin.read(s, &b, b.count)
            if n == 0 { return out }; if n < 0 { if errno == EINTR { continue }; return nil }
            out.append(contentsOf: b[0..<n]); if out.count > limit { return nil }
        }
    }

    static let full = AgentError("busy", "The app is busy with other commands. Try again in a minute.")
    /// Starts listening. A file left by an app that quit badly is replaced. `patience` is how many seconds a request may take to come in, and `room` how many are answered at once.
    public init(path p: String, patience: Double = 30, room slots: Int = 16, answer: @escaping @Sendable (Data) async -> Data) throws {
        let a = try Self.address(p), s = socket(AF_UNIX, SOCK_STREAM, 0); guard s >= 0 else { throw SQLError(description: "no socket") }
        unlink(p)
        guard Self.with(a, { bind(s, $0, $1) }) == 0, chmod(p, 0o600) == 0, listen(s, 128) == 0 else { let why = String(cString: strerror(errno)); close(s); throw SQLError(description: why) }
        fd = s; path = p
        let room = DispatchSemaphore(value: slots)
        Thread.detachNewThread {
            while true {
                let c = accept(s, nil, nil); if c < 0 { if errno == EINTR || errno == ECONNABORTED { continue }; return }
                Self.ready(c)
                // One that finds no room is told so, or it would take the app for closed.
                if room.wait(timeout: .now() + 2) == .timedOut { _ = Self.send(c, AgentAnswer.data(Self.full), by: .now + .seconds(1)); shutdown(c, SHUT_WR); close(c); continue }
                DispatchQueue.global(qos: .userInitiated).async {
                    let end: @Sendable () -> Void = { close(c); room.signal() }
                    var who = uid_t.max, group = gid_t.max; guard getpeereid(c, &who, &group) == 0, who == getuid() else { end(); return }
                    guard let d = Self.all(c, limit: AgentRequest.limit, by: .now + .seconds(patience)) else { _ = Self.send(c, AgentAnswer.data(AgentError("too_large", "That request was too large, or it stopped halfway.")), by: .now + .seconds(2)); end(); return }
                    Task { let r = await answer(d); DispatchQueue.global(qos: .userInitiated).async { _ = Self.send(c, r, by: .now + .seconds(patience)); end() } }
                }
            }
        }
    }
    public func stop() { unlink(path); close(fd) }

    public enum Trouble: Error { case closed, silent }
    /// Asks the app. `closed` means nobody is listening. `silent` means it took the question and gave no answer.
    public static func ask(_ path: String, _ d: Data, wait: Int = 150) throws -> Data {
        let a = try address(path), s = socket(AF_UNIX, SOCK_STREAM, 0); guard s >= 0 else { throw Trouble.closed }; defer { close(s) }
        guard with(a, { connect(s, $0, $1) }) == 0 else { throw Trouble.closed }
        let by = ContinuousClock.now + .seconds(wait); ready(s); _ = send(s, d, by: min(by, .now + .seconds(30))); shutdown(s, SHUT_WR)
        // An app that turns a request away may stop reading early, but it still says why.
        guard let r = all(s, limit: 200_000_000, by: by), !r.isEmpty else { throw Trouble.silent }; return r
    }
}

/// The command itself. It holds no sign-in and never talks to Gmail: it asks the app, or reads stored mail while the app is closed.
public enum AgentCLI {
    /// When each account was last in step with Gmail. The app writes it, for the time when it's closed.
    public static func times(_ folder: URL) -> URL { folder.appendingPathComponent("synced.json") }
    public static func run(_ args: [String], folder: URL, names: [String: String], broken: Bool = false) -> Never {
        func say(_ d: Data) { FileHandle.standardOutput.write(d + Data("\n".utf8)) }
        signal(SIGPIPE, SIG_DFL)
        do {
            switch try AgentCommand.parse(args) {
            case .help(let s): say(Data(s.utf8)); exit(0)
            case .ask(var r):
                guard !broken else { throw AgentError("invalid_config", "The app's config.json has a mistake, so nothing was done. Ask \(Say.user) to open Letterbox, which says what's wrong.") }
                if r["body"] == "-" { r.options["body"] = [String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)] }
                for p in r.options.removeValue(forKey: "attach") ?? [] { r.files.append(try file(p)) }
                guard r.files.reduce(0, { $0 + $1.data.count }) <= Carried.limit else { throw AgentError("too_large", "Files on one message can't total more than \(Carried.limit / 1_000_000) MB.") }
                let raw = r.on("raw"), a: Data
                do { a = try AgentSocket.ask(AgentSocket.path(folder), JSONEncoder().encode(r)) }
                catch AgentSocket.Trouble.silent { throw AgentError("no_answer", "The app didn't answer in time. It may still have done this, so look before you try again.") }
                catch AgentSocket.Trouble.closed { a = AgentAnswer.data(try closed(r, folder, names)) }
                // An app that quits halfway leaves part of an answer, and that says nothing about what was done.
                guard let j = try? JSONSerialization.jsonObject(with: a) as? [String: Any], let ok = j["ok"] as? Bool else { throw AgentError("no_answer", "The app stopped in the middle of its answer. It may still have done this, so look before you try again.") }
                if raw, ok, let p = j["path"] as? String { FileHandle.standardOutput.write(try Data(contentsOf: URL(fileURLWithPath: p))); exit(0) }
                say(a); exit(ok ? 0 : 1)
            }
        } catch { say(AgentAnswer.data(error)); exit((error as? AgentError).map { ["usage", "unknown_command"].contains($0.code) } == true ? 2 : 1) }
    }
    private static func file(_ p: String) throws -> AgentRequest.File {
        let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath), v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard v?.isRegularFile == true else { throw AgentError("no_file", "One of the files to attach isn't on the Mac. From \(Say.host), copy it first: scp FILE mac:/tmp/") }
        guard (v?.fileSize ?? 0) <= Carried.limit, let d = try? Data(contentsOf: u) else { throw AgentError("too_large", "One of the files to attach can't be read, or is larger than \(Carried.limit / 1_000_000) MB.") }
        return .init(name: u.lastPathComponent, data: d)
    }
    /// Answers from stored mail while the app is closed, and says how old that is.
    static func closed(_ r: AgentRequest, _ folder: URL, _ names: [String: String]) throws -> [String: Any] {
        let c = try r.spec(), open = "Ask \(Say.user) to open Letterbox. If it's open already, it's an older build: ask \(Say.user) to quit it and open it again."
        guard c.offline else { throw AgentError("app_closed", "Letterbox isn't open, so this can't be done now. " + open) }
        let s: Store; do { s = try Store(reading: folder.appendingPathComponent("mail.sqlite").path) } catch { throw AgentError("app_closed", "Letterbox isn't open and its stored mail can't be read by this command. " + open) }
        let a = AgentReader(s, names: names); var d: [String: Any]
        if r.command == "attachment" {
            let (m, x) = try a.attachment(r), u = folder.appendingPathComponent("Attachments/\(m.account)/\(m.id)-\(x.partId)/\(Attachment.safeName(x.name))")
            guard FileManager.default.fileExists(atPath: u.path), u.quarantined else { throw AgentError("app_closed", "That file hasn't been downloaded, and Letterbox isn't open. " + open) }
            d = ["path": try AgentReader.neutral(u).path]
        } else { guard let x = try a.answer(r) else { throw AgentError("app_closed", open) }; d = x }
        let t = (try? JSONDecoder().decode([String: Double].self, from: Data(contentsOf: times(folder)))) ?? [:], all = s.accounts()
        d["app_open"] = false; d["as_of"] = Dictionary(uniqueKeysWithValues: all.map { (a.name($0), t[$0].map { AgentAnswer.time(Date(timeIntervalSince1970: $0)) } ?? "unknown") })
        d["stale"] = "Letterbox is closed, so this is the mail it had at the times in \"as_of\"."; return d
    }
}
