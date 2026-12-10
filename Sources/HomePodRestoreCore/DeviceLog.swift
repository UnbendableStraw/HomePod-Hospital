import Foundation

// A HomePod's device log, as it arrives from `pymobiledevice3 syslog live` or
// as a saved .logarchive reads back through `log show --style compact`.
//
// Three text shapes have to be understood. The first two come from real
// captures (~/homepod/multipod/route2); the third is libimobiledevice's
// `idevicesyslog`, the fallback for when pymobiledevice3 cannot see a pod that
// lockdownd is plainly answering (R46.4):
//
//   live    2026-11-25 20:08:39.542385 SoundBoard{CoreBrightness}[68] <DEBUG>: Min scaler: 1.0
//   compact 2026-11-25 20:07:26.595 Df kernel[0:1a6] (apfs) apfs_module_start:1689: load: …
//           2026-11-25 20:07:25.490 I  softwareupdated[42:2ab] [com.apple.MobileSoftwareUpdate:Info] 0115e040 : MSU …
//   relay   Nov 27 01:03:46 SoundBoard(CoreBrightness)[68] <Notice>: Min scaler: 1.0
//
// (idevicesyslog re-prints the syslog_relay header without the device name:
// a 16-character `Mmm dd HH:MM:SS ` stamp with no year, `process(library)[pid]`
// and one of `<Notice>` `<Error>` `<Warning>` `<Debug>`.)
//
// Messages can run over several lines; a continuation line carries no
// timestamp. Continuations stay attached to the entry they belong to, so a
// filter decision is made once, for the whole message, and no part of a
// multi-line message can be orphaned.

public enum DeviceLogLevel: String, Codable, Sendable, CaseIterable {
    case debug, activity, info, notice, error, fault, unknown

    /// Higher means more serious. Used by "hide anything below this level".
    public var rank: Int {
        switch self {
        case .debug: return 0
        case .activity: return 1
        case .info: return 2
        case .notice: return 3
        case .unknown: return 3
        case .error: return 4
        case .fault: return 5
        }
    }

    /// One letter for the gutter.
    public var tag: String {
        switch self {
        case .debug: return "D"
        case .activity: return "A"
        case .info: return "I"
        case .notice: return "·"
        case .unknown: return "?"
        case .error: return "E"
        case .fault: return "F"
        }
    }

    public var title: String {
        switch self {
        case .notice: return "Notice (default)"
        default: return rawValue.capitalized
        }
    }

    /// `<DEBUG>` / `<NOTICE>` / `<ERROR>` … as the live stream spells it.
    /// pymobiledevice3 sometimes prints `<private>` where the level is redacted.
    public static func fromLive(_ s: String) -> DeviceLogLevel {
        switch s.lowercased() {
        case "debug": return .debug
        case "info": return .info
        case "notice", "default": return .notice
        case "error", "warning": return .error
        case "fault", "critical": return .fault
        case "activity": return .activity
        default: return .unknown
        }
    }

    /// The two-letter type code `log show --style compact` prints.
    public static func fromCompactType(_ s: String) -> DeviceLogLevel {
        switch s {
        case "Db": return .debug
        case "Df": return .notice
        case "I": return .info
        case "E": return .error
        case "F": return .fault
        case "A", "Sd", "Ts", "UA": return .activity
        default: return .unknown
        }
    }

    static func isCompactTypeCode(_ s: Substring) -> Bool {
        switch s {
        case "Db", "Df", "I", "E", "F", "A", "Sd", "Ts", "UA": return true
        default: return false
        }
    }
}

/// Why a line is worth looking at on a pod that is mid-boot or mid-restore.
public struct DeviceLogMark: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let panic          = DeviceLogMark(rawValue: 1 << 0)
    public static let abort          = DeviceLogMark(rawValue: 1 << 1)
    public static let codeSigning    = DeviceLogMark(rawValue: 1 << 2)
    public static let bootTask       = DeviceLogMark(rawValue: 1 << 3)
    public static let apfs           = DeviceLogMark(rawValue: 1 << 4)
    public static let softwareUpdate = DeviceLogMark(rawValue: 1 << 5)
    public static let error          = DeviceLogMark(rawValue: 1 << 6)
    public static let fault          = DeviceLogMark(rawValue: 1 << 7)
    /// A sandbox denial. `deny(1) process-exec-interpreter` is the one that
    /// matters on 13.4.8: the platform profile denies it unconditionally, so
    /// no `#!` script runs on the booted OS (R48).
    public static let sandbox        = DeviceLogMark(rawValue: 1 << 8)
    /// The setup teardown loop: a partially set-up pod runs
    /// `disassociateNetworkAndSignoutOfAllAccounts` on every setup attempt and
    /// AppleID answers -1001, so no phone can finish setup (2026-11-26 04:10).
    public static let setup          = DeviceLogMark(rawValue: 1 << 9)
    /// mobile_obliterator at work: the pod is wiping its Data volume because it
    /// judged itself partially set up (R46.0, R47.1). While this is happening
    /// nothing else in the boot is interpretable.
    public static let obliteration   = DeviceLogMark(rawValue: 1 << 10)
    /// "built for tvOS 27.2 which is newer than running OS": the System volume
    /// carries binaries from a newer build than the one booting — the sign of
    /// an OTA that landed without anyone noticing (R57.6).
    public static let buildIdentity  = DeviceLogMark(rawValue: 1 << 11)

    public static let all: [(mark: DeviceLogMark, label: String)] = [
        (.panic, "PANIC"), (.abort, "ABORT"), (.codeSigning, "SIGN"), (.sandbox, "SANDBOX"),
        (.obliteration, "OBLIT"), (.setup, "SETUP"), (.buildIdentity, "BUILD"), (.bootTask, "BOOT"),
        (.apfs, "APFS"), (.softwareUpdate, "MSU"), (.fault, "FAULT"), (.error, "ERROR"),
    ]

    /// Short labels, most serious first.
    public var labels: [String] { DeviceLogMark.all.filter { contains($0.mark) }.map(\.label) }
    public var isEmpty: Bool { rawValue == 0 }
}

public struct DeviceLogEntry: Identifiable, Sendable {
    /// Arrival order. Stable for the lifetime of one stream, which is all
    /// SwiftUI needs and cheaper than hashing the text.
    public let id: UInt64
    public let timestamp: Date?
    public let level: DeviceLogLevel
    public let process: String
    /// The emitting library: `{CoreBrightness}` live, `(apfs)` in an archive.
    public let image: String
    public let subsystem: String
    public let category: String
    public let pid: String
    public let message: String
    /// The line exactly as it arrived (what the raw copy on disk holds).
    public let raw: String
    /// 2nd..nth lines of a multi-line message.
    public let continuation: [String]
    public let marks: DeviceLogMark
    /// Lowercased haystack, built once, for filtering and the search box.
    public let haystack: String

    /// How many lines of the original stream this entry stands for.
    public var lineCount: Int { 1 + continuation.count }

    public init(id: UInt64, timestamp: Date?, level: DeviceLogLevel, process: String, image: String,
                subsystem: String, category: String, pid: String, message: String, raw: String,
                continuation: [String]) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.process = process
        self.image = image
        self.subsystem = subsystem
        self.category = category
        self.pid = pid
        self.message = message
        self.raw = raw
        self.continuation = continuation
        let body = continuation.isEmpty ? message : message + "\n" + continuation.joined(separator: "\n")
        self.haystack = ([process, image, subsystem, category, body].joined(separator: "\u{1}")).lowercased()
        self.marks = DeviceLogMarker.marks(haystack: self.haystack, level: level)
    }

    /// The whole message, continuation lines included.
    public var body: String {
        continuation.isEmpty ? message : message + "\n" + continuation.joined(separator: "\n")
    }

    /// `HH:MM:SS.mmm`, or dashes when the line carried no timestamp.
    public var clock: String {
        guard let timestamp else { return "--:--:--.---" }
        return DeviceLogFormat.clock.string(from: timestamp)
    }

    /// One line for Copy / Save.
    public var exportLine: String {
        ([raw] + continuation).joined(separator: "\n")
    }
}

enum DeviceLogFormat {
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// syslog month abbreviations, as idevicesyslog prints them.
    static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]
}

// MARK: - Highlighting

/// Decides which lines matter. The patterns are the ones that actually appear
/// in the captured boot archives, kept in step with tools/podlog.
public enum DeviceLogMarker {
    static let panicNeedles = ["panic", "dumppanic", "mach reboot", "reportcrash",
                               "reportmemoryexception", "crashed", "crash report", "core dump",
                               "watchdogd"]
    static let abortNeedles = ["abort", "assertion fail", "fatal error", "terminated with signal",
                               "exited abnormally", "killed by", "exc_bad", "deadlock"]
    // "codesign" also catches CODESIGNING, the termination namespace AMFI
    // uses when it kills a binary (2026-11-26 04:50); "killed: 9" is what the
    // spawning daemon logs for the same event.
    static let signNeedles = ["amfi", "amfid", "trust cache", "codesign", "code sign", "cs_invalid",
                              "invalid signature", "library validation", "entitlement", "deny(1)",
                              "killed: 9"]
    // launchd's boot-task vocabulary comes from R47.1/R47.2: "optional boot
    // task not present" is the benign branch for a boot task whose program is
    // absent and has no RequireRun; RebootOnExitCode is the obliteration
    // loop's engine.
    static let bootNeedles = ["boot-task", "boottask", "boot task", "launchd job", "existing launchd jobs",
                              "com.apple.runningboard:job", "system boot:", "iboot version",
                              "boot args", "boot-args", "bootargs is", "first boot",
                              "optional boot task not present", "requirerun", "rebootonexitcode",
                              "finish-obliteration", "msuearlyboottask"]
    static let apfsNeedles = ["apfs", "nx_mount", "mount_apfs", "mounted volume", "fsck",
                              "/dev/disk0", "disk0s", "snapshot", "unmount"]
    static let msuNeedles = ["mobilesoftwareupdate", "softwareupdate", "updatebrain", "nrdupdate",
                             "cleanuppreparepath", "personaliz", "restore bundle",
                             "revert_to_snapshot", "handle_snapshot_mount", "mobileassetd", "ramrod"]
    // R48: the platform sandbox profile maps process-exec-interpreter straight
    // to DENY. "sandbox:" + "deny(" is the general shape of a denial line.
    static let sandboxNeedles = ["process-exec-interpreter", "deny(1) process-exec"]
    // The setup teardown deadlock, 2026-11-26 04:10: every setup attempt on a
    // partially set-up pod starts by signing out of everything, which needs
    // the network the pod is about to disassociate from.
    static let setupNeedles = ["disassociatenetworkandsignoutofallaccounts", "signoutofallaccounts",
                               "appleid.error code=-1001", "partially-setup", "partially setup"]
    // R46.0/R47.1: `oblit-begins` / `obliteration` NVRAM keys, the obliterator
    // itself, and the launchd flag that reboots on its exit code 89.
    static let obliterationNeedles = ["mobile_obliterator", "obliterat", "oblit-begins", "rebootonexitcode"]
    /// R57.6: a cross-volume exec reporting a newer OS than the one running.
    static let buildIdentityNeedles = ["which is newer than running os"]

    public static func marks(haystack: String, level: DeviceLogLevel) -> DeviceLogMark {
        var marks = DeviceLogMark()
        if contains(haystack, panicNeedles)
            || (haystack.contains("watchdog")
                && (haystack.contains("expire") || haystack.contains("timeout") || haystack.contains("bite"))) {
            marks.insert(.panic)
        }
        if contains(haystack, abortNeedles)
            || (haystack.contains("jetsam") && (haystack.contains("kill") || haystack.contains("terminat"))) {
            marks.insert(.abort)
        }
        let sandboxDenial = haystack.contains("sandbox") && haystack.contains("deny")
        if contains(haystack, signNeedles) || sandboxDenial {
            marks.insert(.codeSigning)
        }
        if sandboxDenial || contains(haystack, sandboxNeedles) { marks.insert(.sandbox) }
        if contains(haystack, setupNeedles) { marks.insert(.setup) }
        if contains(haystack, obliterationNeedles) { marks.insert(.obliteration) }
        if contains(haystack, buildIdentityNeedles) { marks.insert(.buildIdentity) }
        if contains(haystack, bootNeedles) { marks.insert(.bootTask) }
        if contains(haystack, apfsNeedles) { marks.insert(.apfs) }
        if contains(haystack, msuNeedles) || containsWord(haystack, "msu") || containsWord(haystack, "asr") {
            marks.insert(.softwareUpdate)
        }
        switch level {
        case .error: marks.insert(.error)
        case .fault: marks.insert(.fault)
        default: break
        }
        return marks
    }

    static func contains(_ haystack: String, _ needles: [String]) -> Bool {
        for n in needles where haystack.contains(n) { return true }
        return false
    }

    /// Substring match that will not fire inside a longer word (for short
    /// needles like "msu" and "asr").
    static func containsWord(_ haystack: String, _ needle: String) -> Bool {
        var search = haystack.startIndex..<haystack.endIndex
        while let r = haystack.range(of: needle, range: search) {
            let beforeOK = r.lowerBound == haystack.startIndex
                || !isWordChar(haystack[haystack.index(before: r.lowerBound)])
            let afterOK = r.upperBound == haystack.endIndex || !isWordChar(haystack[r.upperBound])
            if beforeOK && afterOK { return true }
            guard r.upperBound < haystack.endIndex else { return false }
            search = r.upperBound..<haystack.endIndex
        }
        return false
    }

    private static func isWordChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }
}

// MARK: - Parsing

/// Feeds lines in, gets entries out. An entry is only complete once the next
/// one starts (its message may run over several lines), so `consume` hands back
/// the *previous* entry; call `flush()` at the end of the stream.
public struct DeviceLogParser {
    private var pending: Pending?
    private var next: UInt64 = 0
    // Timestamps come in waves of the same second, so parsing one second's
    // worth of date components once is enough.
    private var cachedSecond: String = ""
    private var cachedSecondDate: Date?
    private let calendar: Calendar

    private struct Pending {
        var id: UInt64
        var timestamp: Date?
        var level: DeviceLogLevel
        var process: String
        var image: String
        var subsystem: String
        var category: String
        var pid: String
        var message: String
        var raw: String
        var continuation: [String] = []
    }

    public init() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        self.calendar = cal
    }

    public mutating func consume(_ line: String) -> DeviceLogEntry? {
        // `log show`'s column header.
        if line.hasPrefix("Timestamp  ") { return nil }
        guard var parsed = parse(line) else {
            if pending != nil {
                pending!.continuation.append(line)
                return nil
            }
            // Not parseable and belongs to nothing: pass it through rather than
            // drop it. Unexplained output is still evidence.
            let id = nextID()
            return DeviceLogEntry(id: id, timestamp: nil, level: .unknown, process: "", image: "",
                                  subsystem: "", category: "", pid: "", message: line, raw: line,
                                  continuation: [])
        }
        parsed.id = nextID()
        let finished = pending.map(entry(from:))
        pending = parsed
        return finished
    }

    /// The last entry of a stream, if any.
    public mutating func flush() -> DeviceLogEntry? {
        guard let p = pending else { return nil }
        pending = nil
        return entry(from: p)
    }

    private mutating func nextID() -> UInt64 {
        next += 1
        return next
    }

    private func entry(from p: Pending) -> DeviceLogEntry {
        DeviceLogEntry(id: p.id, timestamp: p.timestamp, level: p.level, process: p.process,
                       image: p.image, subsystem: p.subsystem, category: p.category, pid: p.pid,
                       message: p.message, raw: p.raw, continuation: p.continuation)
    }

    // MARK: line → fields

    private mutating func parse(_ line: String) -> Pending? {
        let s = Substring(line)
        guard let (stamp, afterStamp) = scanTimestamp(s) else { return nil }
        // Live style first: it is the shape with `{library}` and `<LEVEL>:`, and
        // it refuses a compact line (whose second token is a type code followed
        // by a space, never a `[pid]`), so the two cannot be confused.
        if var p = parseLive(s, from: afterStamp) {
            p.timestamp = stamp
            p.raw = line
            return p
        }
        // Compact style (a .logarchive read back) has a type code next:
        // "Df", "I", "E", "F", "A", "Ts"…
        if let (code, afterCode) = scanToken(s, from: afterStamp), DeviceLogLevel.isCompactTypeCode(code) {
            if var p = parseCompact(s, from: afterCode, level: .fromCompactType(String(code))) {
                p.timestamp = stamp
                p.raw = line
                return p
            }
        }
        return nil
    }

    /// "YYYY-MM-DD HH:MM:SS[.ffffff]" at the start of the line, or the
    /// syslog_relay shape idevicesyslog prints, "Mmm dd HH:MM:SS".
    private mutating func scanTimestamp(_ s: Substring) -> (Date?, Substring.Index)? {
        let chars = s
        // Cheaper than count on a long line: just make sure 16 characters exist
        // (the shortest stamp, "Nov 27 01:03:46 ").
        guard chars.index(chars.startIndex, offsetBy: 16, limitedBy: chars.endIndex) != nil else { return nil }
        var i = chars.startIndex
        func digit(_ idx: Substring.Index) -> Bool { chars[idx].isNumber }
        if chars[i].isLetter {
            return scanRelayTimestamp(chars)
        }
        guard chars.index(chars.startIndex, offsetBy: 19, limitedBy: chars.endIndex) != nil else { return nil }
        // yyyy-mm-dd
        for offset in 0..<10 {
            let idx = chars.index(i, offsetBy: offset)
            let c = chars[idx]
            if offset == 4 || offset == 7 {
                if c != "-" { return nil }
            } else if !c.isNumber {
                return nil
            }
        }
        i = chars.index(i, offsetBy: 10)
        guard chars[i] == " " else { return nil }
        i = chars.index(after: i)
        // hh:mm:ss
        for offset in 0..<8 {
            let idx = chars.index(i, offsetBy: offset)
            guard idx < chars.endIndex else { return nil }
            let c = chars[idx]
            if offset == 2 || offset == 5 {
                if c != ":" { return nil }
            } else if !digit(idx) {
                return nil
            }
        }
        let secondEnd = chars.index(i, offsetBy: 8)
        let secondKey = String(chars[chars.startIndex..<secondEnd])
        var end = secondEnd
        var fraction: Double = 0
        if end < chars.endIndex, chars[end] == "." {
            var j = chars.index(after: end)
            var digits = ""
            while j < chars.endIndex, chars[j].isNumber {
                digits.append(chars[j])
                j = chars.index(after: j)
            }
            if !digits.isEmpty, let value = Double(digits) {
                fraction = value / pow(10, Double(digits.count))
            }
            end = j
        }
        // Skip the whitespace after the timestamp.
        var rest = end
        while rest < chars.endIndex, chars[rest] == " " { rest = chars.index(after: rest) }
        guard rest < chars.endIndex else { return nil }

        var base: Date?
        if secondKey == cachedSecond {
            base = cachedSecondDate
        } else {
            base = makeDate(secondKey)
            cachedSecond = secondKey
            cachedSecondDate = base
        }
        return (base.map { $0.addingTimeInterval(fraction) }, rest)
    }

    /// `Nov 27 01:03:46 ` — the first 16 characters of an idevicesyslog line
    /// (fixed width: the day is space-padded, "Nov  7 01:03:46 "). The relay
    /// carries no year; it is assumed to be the one the line is read in,
    /// stepping back a year if that would put the stamp in the future, so a
    /// capture read on 2 January still dates December's lines correctly.
    private mutating func scanRelayTimestamp(_ chars: Substring) -> (Date?, Substring.Index)? {
        let start = chars.startIndex
        func at(_ n: Int) -> Character { chars[chars.index(start, offsetBy: n)] }
        guard at(3) == " ", at(6) == " ", at(15) == " ", at(9) == ":", at(12) == ":" else { return nil }
        let monthName = String(chars[start..<chars.index(start, offsetBy: 3)]).lowercased()
        guard let month = DeviceLogFormat.months[monthName] else { return nil }
        let dayText = String(chars[chars.index(start, offsetBy: 4)..<chars.index(start, offsetBy: 6)])
            .trimmingCharacters(in: .whitespaces)
        guard let day = Int(dayText) else { return nil }
        for n in [7, 8, 10, 11, 13, 14] where !at(n).isNumber { return nil }
        guard let h = Int(String([at(7), at(8)])), let mi = Int(String([at(10), at(11)])),
              let sec = Int(String([at(13), at(14)])) else { return nil }
        var rest = chars.index(start, offsetBy: 16)
        while rest < chars.endIndex, chars[rest] == " " { rest = chars.index(after: rest) }
        guard rest < chars.endIndex else { return nil }

        let secondKey = String(chars[start..<chars.index(start, offsetBy: 15)])
        var base: Date?
        if secondKey == cachedSecond {
            base = cachedSecondDate
        } else {
            let now = Date()
            var c = DateComponents()
            c.year = calendar.component(.year, from: now)
            c.month = month; c.day = day; c.hour = h; c.minute = mi; c.second = sec
            if let d = calendar.date(from: c), d.timeIntervalSince(now) > 36 * 3600 {
                c.year = c.year! - 1
            }
            base = calendar.date(from: c)
            cachedSecond = secondKey
            cachedSecondDate = base
        }
        return (base, rest)
    }

    private func makeDate(_ secondKey: String) -> Date? {
        // "2026-11-25 20:07:26"
        let digits = secondKey.compactMap { $0.isNumber ? $0 : nil }
        guard digits.count == 14 else { return nil }
        func number(_ from: Int, _ count: Int) -> Int? {
            Int(String(digits[from..<(from + count)]))
        }
        guard let y = number(0, 4), let mo = number(4, 2), let d = number(6, 2),
              let h = number(8, 2), let mi = number(10, 2), let sec = number(12, 2) else { return nil }
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = sec
        return calendar.date(from: c)
    }

    private func scanToken(_ s: Substring, from: Substring.Index) -> (Substring, Substring.Index)? {
        var i = from
        while i < s.endIndex, s[i] != " " { i = s.index(after: i) }
        guard i > from else { return nil }
        var rest = i
        while rest < s.endIndex, s[rest] == " " { rest = s.index(after: rest) }
        return (s[from..<i], rest)
    }

    /// `process{image}[pid] <LEVEL>: message` (pymobiledevice3), or
    /// `process(image)[pid] <Level>: message` (idevicesyslog / syslog_relay).
    private func parseLive(_ s: Substring, from: Substring.Index) -> Pending? {
        var i = from
        var name = ""
        var image = ""
        while i < s.endIndex, s[i] != "[", s[i] != "{", s[i] != "(", s[i] != " " {
            name.append(s[i]); i = s.index(after: i)
        }
        if i < s.endIndex, s[i] == "{" || s[i] == "(" {
            let close: Character = s[i] == "{" ? "}" : ")"
            i = s.index(after: i)
            while i < s.endIndex, s[i] != close { image.append(s[i]); i = s.index(after: i) }
            guard i < s.endIndex else { return nil }
            i = s.index(after: i)
        }
        guard i < s.endIndex, s[i] == "[" else { return nil }
        i = s.index(after: i)
        var pid = ""
        while i < s.endIndex, s[i] != "]" { pid.append(s[i]); i = s.index(after: i) }
        guard i < s.endIndex else { return nil }
        i = s.index(after: i)
        while i < s.endIndex, s[i] == " " { i = s.index(after: i) }
        guard i < s.endIndex, s[i] == "<" else { return nil }
        i = s.index(after: i)
        var level = ""
        while i < s.endIndex, s[i] != ">" { level.append(s[i]); i = s.index(after: i) }
        guard i < s.endIndex else { return nil }
        i = s.index(after: i)
        if i < s.endIndex, s[i] == ":" { i = s.index(after: i) }
        if i < s.endIndex, s[i] == " " { i = s.index(after: i) }
        var p = Pending(id: 0, timestamp: nil, level: .fromLive(level), process: name, image: image,
                        subsystem: "", category: "", pid: pid, message: String(s[i...]), raw: "")
        liftLabel(&p)
        return p
    }

    /// `process[pid:tid] (image) [subsystem:category] message`
    private func parseCompact(_ s: Substring, from: Substring.Index,
                              level: DeviceLogLevel) -> Pending? {
        var i = from
        var name = ""
        while i < s.endIndex, s[i] != "[", s[i] != " " { name.append(s[i]); i = s.index(after: i) }
        guard i < s.endIndex, s[i] == "[" else { return nil }
        i = s.index(after: i)
        var pidtid = ""
        while i < s.endIndex, s[i] != "]" { pidtid.append(s[i]); i = s.index(after: i) }
        guard i < s.endIndex else { return nil }
        i = s.index(after: i)
        let pid = pidtid.split(separator: ":").first.map(String.init) ?? pidtid
        while i < s.endIndex, s[i] == " " { i = s.index(after: i) }
        var image = ""
        if i < s.endIndex, s[i] == "(" {
            var j = s.index(after: i)
            var captured = ""
            while j < s.endIndex, s[j] != ")", s[j] != " " { captured.append(s[j]); j = s.index(after: j) }
            if j < s.endIndex, s[j] == ")" {
                image = captured
                i = s.index(after: j)
                while i < s.endIndex, s[i] == " " { i = s.index(after: i) }
            }
        }
        var subsystem = ""
        var category = ""
        if i < s.endIndex, s[i] == "[" {
            var j = s.index(after: i)
            var captured = ""
            while j < s.endIndex, s[j] != "]", s[j] != " " { captured.append(s[j]); j = s.index(after: j) }
            if j < s.endIndex, s[j] == "]" {
                let parts = captured.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                subsystem = parts.first.map(String.init) ?? ""
                category = parts.count > 1 ? String(parts[1]) : ""
                i = s.index(after: j)
                if i < s.endIndex, s[i] == " " { i = s.index(after: i) }
            }
        }
        var p = Pending(id: 0, timestamp: nil, level: level, process: name, image: image,
                        subsystem: subsystem, category: category, pid: pid,
                        message: String(s[i...]), raw: "")
        if p.subsystem.isEmpty { liftLabel(&p) }
        return p
    }

    /// A message that starts with `[com.apple.foo:bar]` carries its own label.
    private func liftLabel(_ p: inout Pending) {
        guard p.message.hasPrefix("[com.apple."),
              let close = p.message.firstIndex(of: "]") else { return }
        let inside = p.message[p.message.index(after: p.message.startIndex)..<close]
        guard !inside.contains(" ") else { return }
        let parts = inside.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        p.subsystem = parts.first.map(String.init) ?? ""
        p.category = parts.count > 1 ? String(parts[1]) : ""
        var rest = p.message.index(after: close)
        while rest < p.message.endIndex, p.message[rest] == " " { rest = p.message.index(after: rest) }
        p.message = String(p.message[rest...])
    }
}

// MARK: - Does this capture include the start of a boot?

/// How much of a boot a set of entries actually covers.
///
/// The rule this exists for (methodology entry 2026-11-26 04:50): `syslog
/// collect` pulls what logd has flushed to disk. The most recent few minutes —
/// including the first ~45 s of a boot — are still in memory and simply not in
/// the archive, so an archive collected soon after a reboot has NO early-boot
/// lines, and an absence in it means nothing. Two conclusions were drawn from
/// that silence before the lag was understood ("never launched", "io=0x3f
/// negative"); both were wrong. A live stream started after the boot has the
/// same hole for the same reason: nobody was listening.
public struct DeviceLogBootCoverage: Equatable, Sendable {
    /// One of the boot's own markers is in the capture, so lines from the
    /// start of the boot are there to be read (or genuinely absent).
    public let hasBootStart: Bool
    public let firstTimestamp: Date?
    public let lastTimestamp: Date?
    /// How many entries were looked at.
    public let entryCount: Int
    /// What the reader should know, in plain words. Empty when the capture is
    /// fine to read as a whole boot.
    public let note: String

    public init(hasBootStart: Bool, firstTimestamp: Date?, lastTimestamp: Date?, entryCount: Int, note: String) {
        self.hasBootStart = hasBootStart
        self.firstTimestamp = firstTimestamp
        self.lastTimestamp = lastTimestamp
        self.entryCount = entryCount
        self.note = note
    }

    /// Nothing to say: the boot's start is in the capture.
    public var isComplete: Bool { hasBootStart }

    /// No entries seen yet.
    public static let empty = DeviceLogBootCoverage(hasBootStart: false, firstTimestamp: nil, lastTimestamp: nil,
                                                    entryCount: 0, note: "")

    /// This coverage plus a later batch's, so a live stream can keep one
    /// running answer without rescanning its buffer (and keeps "boot start
    /// seen" even after the buffer rolls those entries off).
    public func merged(with later: DeviceLogBootCoverage, isLive: Bool) -> DeviceLogBootCoverage {
        let hasStart = hasBootStart || later.hasBootStart
        var first = firstTimestamp
        if let t = later.firstTimestamp, first == nil || t < first! { first = t }
        var last = lastTimestamp
        if let t = later.lastTimestamp, last == nil || t > last! { last = t }
        let count = entryCount + later.entryCount
        return DeviceLogBootCoverage(hasBootStart: hasStart, firstTimestamp: first, lastTimestamp: last,
                                     entryCount: count,
                                     note: DeviceLogBootMarkers.note(hasBootStart: hasStart, entryCount: count, isLive: isLive))
    }

    /// Wall-clock span of the capture, when both ends are known.
    public var span: TimeInterval? {
        guard let firstTimestamp, let lastTimestamp else { return nil }
        return lastTimestamp.timeIntervalSince(firstTimestamp)
    }
}

public enum DeviceLogBootMarkers {
    /// Lines only the start of a boot prints. `SoundBoard … bootargs is` is
    /// logged ~9 s into every boot; `kernel … iBoot version:` is the kernel's
    /// own banner, within the first second. Either one in a capture proves the
    /// capture reaches back to the boot (2026-11-26 04:50, R5 method notes).
    public static let bootStartMarkers = ["bootargs is", "iBoot version:"]

    /// Lowercased, for matching against `DeviceLogEntry.haystack`.
    static let lowercasedMarkers = bootStartMarkers.map { $0.lowercased() }

    /// True when this one entry is one of the boot's own markers.
    public static func isBootStart(_ entry: DeviceLogEntry) -> Bool {
        for m in lowercasedMarkers where entry.haystack.contains(m) { return true }
        return false
    }

    /// The warning the Device Log shows until a boot marker turns up.
    public static let missingBootStartNote =
        "This capture doesn't include the start of a boot (syslog collect lags the boot by 5+ minutes "
        + "and omits the first ~45 s). Don't read silence as a quiet boot."

    /// The note for a capture in this state. Empty when there is nothing to
    /// warn about (no entries yet, or the boot's start is present).
    public static func note(hasBootStart: Bool, entryCount: Int, isLive: Bool) -> String {
        if entryCount == 0 || hasBootStart { return "" }
        if isLive {
            return "This live stream started after the pod booted, so the first ~45 s of the boot "
                + "aren't in it. Don't read silence as a quiet boot — restart the stream before the "
                + "next reboot to see the start of one."
        }
        return missingBootStartNote
    }

    /// Walks the entries once. `isLive` only changes the wording of the note.
    public static func coverage(of entries: [DeviceLogEntry], isLive: Bool = false) -> DeviceLogBootCoverage {
        var hasStart = false
        var first: Date?
        var last: Date?
        for e in entries {
            if !hasStart, isBootStart(e) { hasStart = true }
            if let t = e.timestamp {
                if first == nil || t < first! { first = t }
                if last == nil || t > last! { last = t }
            }
        }
        return DeviceLogBootCoverage(hasBootStart: hasStart, firstTimestamp: first, lastTimestamp: last,
                                     entryCount: entries.count,
                                     note: note(hasBootStart: hasStart, entryCount: entries.count, isLive: isLive))
    }
}
