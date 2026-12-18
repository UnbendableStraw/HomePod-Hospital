import Foundation

/// idevicerestore processes an earlier run of the app left behind.
///
/// The app ends its tools when it quits (`RunningTools.stopAll`), but a crash or a force quit
/// gives it no chance to, and versions before 2026-12-16 never did. A child whose parent is gone
/// belongs to launchd (parent process 1) and, in idevicerestore's case, runs until the Mac
/// restarts. `sweep` ends those at the next launch.
///
/// It is deliberately narrow. A process is only touched when all of this holds:
///   - it is idevicerestore;
///   - it was started by this app: its arguments carry the app's own restore cache folder
///     (`-C <cache>`), which nothing else uses;
///   - its parent is gone (parent process 1), so no running copy of the app is driving it;
///   - it has been running for at least an hour. A restore takes a fraction of that, so
///     nothing that old can still be doing a HomePod any good.
public enum LeftoverTools {
    public struct Proc: Sendable, Equatable {
        public var pid: Int32
        public var parent: Int32
        /// Seconds since it was started.
        public var elapsed: TimeInterval
        public var command: String

        public init(pid: Int32, parent: Int32, elapsed: TimeInterval, command: String) {
            self.pid = pid; self.parent = parent; self.elapsed = elapsed; self.command = command
        }
    }

    /// What `ps` is asked for: every process, one per line, no header, and (`-ww`) the whole
    /// command line. Without `-ww` and with no terminal, ps cuts each line at 79 columns.
    public static let psArguments = ["-A", "-ww", "-o", "pid=,ppid=,etime=,command="]

    /// `ps` elapsed time, `[[dd-]hh:]mm:ss`, in seconds.
    public static func seconds(etime: String) -> TimeInterval? {
        var rest = Substring(etime)
        var days = 0.0
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        let n = parts.compactMap { $0 }
        let hms = n.count == 3 ? n[0] * 3600 + n[1] * 60 + n[2] : n[0] * 60 + n[1]
        return days * 86400 + hms
    }

    /// The lines `ps` prints for `psArguments`.
    public static func parse(ps output: String) -> [Proc] {
        output.split(whereSeparator: \.isNewline).compactMap { raw in
            let fields = raw.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
                  let elapsed = seconds(etime: String(fields[2])) else { return nil }
            return Proc(pid: pid, parent: parent, elapsed: elapsed, command: String(fields[3]))
        }
    }

    /// The ones `sweep` would end (see the rules at the top).
    public static func leftovers(in procs: [Proc], cache: String, olderThan age: TimeInterval = 3600) -> [Proc] {
        procs.filter { p in
            p.parent == 1 && p.elapsed >= age
                && (p.command.hasPrefix("idevicerestore ") || p.command.contains("/idevicerestore "))
                && p.command.contains(" -C \(cache) ")
        }
    }

    /// Ends the leftovers and returns them. SIGKILL: idevicerestore catches the politer signals
    /// and only notes them, and an orphan has nothing worth saving.
    @discardableResult
    public static func sweep(cache: URL = AppPaths.restoreCache, olderThan age: TimeInterval = 3600) async -> [Proc] {
        let ps = ProcessRunner(executable: URL(fileURLWithPath: "/bin/ps"), arguments: psArguments)
        guard let listing = try? await ps.run(onLine: { _ in }), listing.exitCode == 0 else { return [] }
        let found = leftovers(in: parse(ps: listing.output), cache: cache.path, olderThan: age)
        for p in found { kill(p.pid, SIGKILL) }
        return found
    }
}
