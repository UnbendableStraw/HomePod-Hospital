import Foundation

// Filtering for the device log, and the named filter sets ("profiles") the
// Log Viewer and tools/podlog share.
//
// The rule that shapes all of this: filtering must never silently lose data.
//   * nothing is thrown away — an entry that a filter hides is still in the
//     unfiltered buffer and in the raw copy on disk;
//   * what was hidden is counted, by rule and by process, and shown;
//   * a highlighted entry (panic, abort, AMFI/codesigning, sandbox denial,
//     obliteration, setup teardown, build-identity alarm, boot task, APFS,
//     MSU, error, fault) survives an exclude rule unless `strict` is set, so a
//     filter can never be the reason the one line explaining a failure was not
//     seen.

public enum DeviceLogField: String, Codable, Sendable, CaseIterable {
    case process, image, subsystem, category, message, any

    public var title: String {
        switch self {
        case .process: return "Process"
        case .image: return "Library"
        case .subsystem: return "Subsystem"
        case .category: return "Category"
        case .message: return "Message"
        case .any: return "Anywhere"
        }
    }
}

/// One include or exclude test. `pattern` is a regular expression by default
/// (as on the command line); plain words and `^anchored$` patterns are turned
/// into direct string comparisons, which is a lot faster over a whole archive.
public struct DeviceLogRule: Codable, Sendable, Hashable {
    public let field: DeviceLogField
    public let pattern: String
    public let isRegex: Bool

    private enum CodingKeys: String, CodingKey { case field, pattern, regex }

    public init(_ field: DeviceLogField, _ pattern: String, isRegex: Bool = true) {
        self.field = field
        self.pattern = pattern
        self.isRegex = isRegex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = (try? c.decode(DeviceLogField.self, forKey: .field)) ?? .any
        pattern = try c.decode(String.self, forKey: .pattern)
        isRegex = (try? c.decode(Bool.self, forKey: .regex)) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(field, forKey: .field)
        try c.encode(pattern, forKey: .pattern)
        try c.encode(isRegex, forKey: .regex)
    }

    public var label: String { "\(field.title) \(pattern)" }
}

/// A rule compiled into the cheapest test that still means the same thing.
struct DeviceLogMatcher {
    enum Kind {
        case exact(String)          // ^word$
        case prefix(String)         // ^word
        case substring(String)      // word
        case regex(NSRegularExpression)
        case never
    }

    let field: DeviceLogField
    let kind: Kind
    let rule: DeviceLogRule

    init(_ rule: DeviceLogRule) {
        self.rule = rule
        self.field = rule.field
        if !rule.isRegex {
            kind = .substring(rule.pattern.lowercased())
            return
        }
        let p = rule.pattern
        let plainBody = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-. ")
        func isPlain(_ s: Substring) -> Bool {
            !s.isEmpty && s.unicodeScalars.allSatisfy { plainBody.contains($0) }
        }
        if p.hasPrefix("^"), p.hasSuffix("$"), p.count > 2 {
            let body = p[p.index(after: p.startIndex)..<p.index(before: p.endIndex)]
            if isPlain(body) { kind = .exact(String(body).lowercased()); return }
        }
        if p.hasPrefix("^"), p.count > 1 {
            let body = p.dropFirst()
            if isPlain(body) { kind = .prefix(String(body).lowercased()); return }
        }
        if isPlain(Substring(p)) {
            kind = .substring(p.lowercased())
            return
        }
        if let rx = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) {
            kind = .regex(rx)
        } else {
            // A pattern that will not compile must not quietly match nothing in
            // an exclude rule and nothing in an include rule: treat it as never
            // matching and let the UI report it.
            kind = .never
        }
    }

    var isValid: Bool {
        if case .never = kind { return false }
        return true
    }

    func matches(_ entry: DeviceLogEntry) -> Bool {
        switch field {
        case .process: return test(entry.process)
        case .image: return test(entry.image)
        case .subsystem:
            // On this device the emitting library ({CoreBrightness}, (apfs)) is
            // usually what you mean by "subsystem", so both are matched.
            return test(entry.subsystem) || test(entry.image)
        case .category: return test(entry.category)
        case .message: return test(entry.body)
        case .any: return test(entry.haystack)
        }
    }

    private func test(_ value: String) -> Bool {
        switch kind {
        case .never: return false
        case .exact(let want): return value.lowercased() == want
        case .prefix(let want): return value.lowercased().hasPrefix(want)
        case .substring(let want): return value.lowercased().contains(want)
        case .regex(let rx):
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return rx.firstMatch(in: value, options: [], range: range) != nil
        }
    }
}

public enum DeviceLogVerdict: Sendable, Equatable {
    case show
    /// Hidden, with a short reason for the "what am I not seeing" readout.
    case hidden(String)
}

/// Not Sendable on purpose: it holds compiled regexes and is used on the main
/// actor, where the view model does the filtering.
public struct DeviceLogFilter {
    public var include: [DeviceLogRule]
    public var exclude: [DeviceLogRule]
    public var minLevel: DeviceLogLevel?
    public var onlyMarked: Bool
    /// Free text from the search box (plain substring, case-insensitive).
    public var search: String
    /// Let exclude rules drop highlighted lines too.
    public var strict: Bool

    private var includeMatchers: [DeviceLogMatcher]
    private var excludeMatchers: [DeviceLogMatcher]
    private var needle: String

    public init(include: [DeviceLogRule] = [], exclude: [DeviceLogRule] = [],
                minLevel: DeviceLogLevel? = nil, onlyMarked: Bool = false,
                search: String = "", strict: Bool = false) {
        self.include = include
        self.exclude = exclude
        self.minLevel = minLevel
        self.onlyMarked = onlyMarked
        self.search = search
        self.strict = strict
        self.includeMatchers = include.map(DeviceLogMatcher.init)
        self.excludeMatchers = exclude.map(DeviceLogMatcher.init)
        self.needle = search.trimmingCharacters(in: .whitespaces).lowercased()
    }

    public var isEmpty: Bool {
        include.isEmpty && exclude.isEmpty && minLevel == nil && !onlyMarked && needle.isEmpty
    }

    /// Patterns that would not compile, so the UI can say so instead of
    /// pretending they matched nothing.
    public var brokenPatterns: [String] {
        (includeMatchers + excludeMatchers).filter { !$0.isValid }.map(\.rule.pattern)
    }

    public func verdict(for entry: DeviceLogEntry) -> DeviceLogVerdict {
        // The search box is the one thing taken literally: if he typed it, he
        // wants only that, highlighted or not.
        if !needle.isEmpty, !entry.haystack.contains(needle) {
            return .hidden("search")
        }
        let rescue = !entry.marks.isEmpty && !strict
        if onlyMarked, entry.marks.isEmpty {
            return .hidden("not highlighted")
        }
        if let minLevel, entry.level.rank < minLevel.rank, !rescue {
            return .hidden("below \(minLevel.rawValue)")
        }
        if !includeMatchers.isEmpty, !includeMatchers.contains(where: { $0.matches(entry) }) {
            if rescue, !onlyMarked { return .show }
            return .hidden("not in filter")
        }
        for m in excludeMatchers where m.matches(entry) {
            if rescue { return .show }
            return .hidden(m.rule.label)
        }
        return .show
    }

    public func shows(_ entry: DeviceLogEntry) -> Bool { verdict(for: entry) == .show }
}

// MARK: - Profiles

/// A named filter set. Saved as JSON in
/// `~/Library/Application Support/HomePod Hospital/LogProfiles`, in the same
/// format `tools/podlog` reads and writes, so a profile saved in either place
/// works in the other.
public struct DeviceLogProfile: Codable, Identifiable, Sendable, Hashable {
    public var name: String
    public var summary: String
    public var include: [DeviceLogRule]
    public var exclude: [DeviceLogRule]
    /// Stored as the numeric rank podlog uses, so both tools read one file.
    public var minLevelRank: Int?
    public var onlyMarked: Bool
    /// False for a profile loaded from disk.
    public var isBuiltIn: Bool

    public var id: String { name }

    public var minLevel: DeviceLogLevel? {
        guard let minLevelRank else { return nil }
        return DeviceLogLevel.allCases.first { $0.rank == minLevelRank }
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, include, exclude
        case minLevelRank = "min_level"
        case onlyMarked = "only_marked"
    }

    public init(name: String, summary: String, include: [DeviceLogRule] = [],
                exclude: [DeviceLogRule] = [], minLevelRank: Int? = nil,
                onlyMarked: Bool = false, isBuiltIn: Bool = false) {
        self.name = name
        self.summary = summary
        self.include = include
        self.exclude = exclude
        self.minLevelRank = minLevelRank
        self.onlyMarked = onlyMarked
        self.isBuiltIn = isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        summary = (try? c.decode(String.self, forKey: .description)) ?? ""
        include = (try? c.decode([DeviceLogRule].self, forKey: .include)) ?? []
        exclude = (try? c.decode([DeviceLogRule].self, forKey: .exclude)) ?? []
        minLevelRank = try? c.decodeIfPresent(Int.self, forKey: .minLevelRank)
        onlyMarked = (try? c.decode(Bool.self, forKey: .onlyMarked)) ?? false
        isBuiltIn = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(summary, forKey: .description)
        try c.encode(include, forKey: .include)
        try c.encode(exclude, forKey: .exclude)
        try c.encodeIfPresent(minLevelRank, forKey: .minLevelRank)
        try c.encode(onlyMarked, forKey: .onlyMarked)
    }
}

public enum DeviceLogProfiles {
    // The noise lists are measurements, not guesses: the loudest processes and
    // libraries across the captures in ~/homepod/multipod/route2
    // (boot12…boot15.logarchive, 1.3–1.6 M lines each, and setup-live.txt,
    // 394 k lines of `syslog live` from a booted pod). Kept in step with the
    // same tables in tools/podlog.
    //
    //   SoundBoard{MiniDisplay}       31 % of the live stream
    //   SoundBoard{CoreBrightness}    19 %
    //   {CoreMotion} + PMRD: kernel spam   ~5 %
    //   then identityservicesd, geod, homed, apsd, mDNSResponder, medialibraryd,
    //   bluetoothd, cloudd, mobileassetd, locationd, securityd, nsurlsessiond,
    //   assistantd, TrustedPeersHelper, itunescloudd, rapportd, sharingd

    static let displayNoise: [DeviceLogRule] = [
        .init(.image, "^MiniDisplay$"),
        .init(.image, "^CoreBrightness$"),
        .init(.image, "^CoreMotion$"),
        .init(.message, "^PMRD: "),
        .init(.message, "setElementAtIndex:red:green:blue:"),
    ]

    static let cloudNoise: [DeviceLogRule] = [
        "^identityservicesd$", "^geod$", "^homed$", "^apsd$", "^medialibraryd$", "^cloudd$",
        "^itunescloudd$", "^TrustedPeersHelper$", "^rapportd$", "^sharingd$", "^assistantd$",
        "^accountsd$", "^AirPodcasts$", "^dasd$", "^aggregated$", "^symptomsd$", "^rtcreportingd$",
    ].map { DeviceLogRule(.process, $0) } + [DeviceLogRule(.image, "^CloudKit")]

    static let bootProcesses: [DeviceLogRule] = [
        "^kernel$", "^launchd$", "^runningboardd$", "^UserEventAgent$", "^configd$", "^powerd$",
        "^watchdogd$", "^fseventsd$", "^keybagd$", "^containermanagerd$", "^mobileactivationd$",
        "^DumpPanic$", "^ReportCrash$", "^OTACrashCopier$", "^diagnosticextensionsd$",
        "^mobile_diagnostics_relay$", "^SoundBoard$",
    ].map { DeviceLogRule(.process, $0) }

    static let restoreRules: [DeviceLogRule] =
        ["^softwareupdated$", "MobileSoftwareUpdate", "UpdateBrainService", "^NRDUpdated$",
         "NRD\\.", "^mobileassetd$", "StreamingUnzipService", "^mobileactivationd$", "^restored",
         "^kernel$"].map { DeviceLogRule(.process, $0) }
        + [DeviceLogRule(.subsystem, "MobileSoftwareUpdate"),
           DeviceLogRule(.message, "\\bMSU\\b|UpdateBrain|personaliz|\\basr\\b|APFS Container")]

    static let storageRules: [DeviceLogRule] = [
        .init(.image, "^apfs$"),
        .init(.image, "^RTBuddy$"),
        .init(.image, "^ASPSupportNodes$"),
        .init(.image, "^IOFlash|^AppleANS|^ANS"),
        .init(.message, "\\bapfs|/dev/disk0|\\bdisk0s\\d|\\bANS\\b|\\bnand\\b|fsck|nx_mount|mount_apfs"),
    ]

    static let wirelessRules: [DeviceLogRule] =
        ["^wifid$", "^mDNSResponder$", "^configd$", "^bluetoothd$", "^airportd$", "^sharingd$"]
            .map { DeviceLogRule(.process, $0) }
        + ["^IO80211Family$", "^AppleBCMWLANCore$", "^corecapture$", "^WiFi"]
            .map { DeviceLogRule(.image, $0) }
        + [DeviceLogRule(.message, "\\bAirPlay\\b|\\bRAOP\\b|\\bAWDL\\b|awdl0|\\bWoW\\b")]

    static let audioRules: [DeviceLogRule] =
        ["^mediaserverd$", "^AirMusic$", "^soundautoconfigservice"].map { DeviceLogRule(.process, $0) }
        + ["^AudioToolbox$", "^PuffinPlugin$", "^AppleARMIISAudio$", "^AppleEmbeddedAudioLibs$",
           "^MediaPlaybackCore$"].map { DeviceLogRule(.image, $0) }

    // MARK: Profiles from the Nov 23–27 research (backlog item 5)
    //
    // Each of these is a question the bench kept failing to answer because
    // the lines were never looked for. The patterns are the exact strings the
    // research log recorded, not guesses; `isRegex: false` where the string
    // has characters a regex would misread.

    /// 2026-11-26 04:10: a partially set-up pod runs the teardown path
    /// (`disassociateNetworkAndSignoutOfAllAccounts`) on every setup attempt;
    /// AppleID answers -1001 (no network), the cleanup drops Wi-Fi anyway, and
    /// no phone can finish setup. R46.0: the obliterator then wipes Data
    /// because the pod is "partially-setup", and the loop repeats.
    static let setupDeadlockRules: [DeviceLogRule] = [
        .init(.any, "disassociateNetworkAndSignoutOfAllAccounts", isRegex: false),
        .init(.any, "AppleID.Error Code=-1001", isRegex: false),
        .init(.any, "signoutOfAllAccounts", isRegex: false),
        .init(.any, "mobile_obliterator", isRegex: false),
        .init(.any, "partially-setup", isRegex: false),
    ]

    /// R47.0: the pod OTA'd itself 17M61 → 24K157 inside a 17-minute boot.
    /// `revert_to_snapshot` / `handle_snapshot_mount` are APFS doing the
    /// snapshot swap, `ramrod` is the update's own installer.
    static let otaRules: [DeviceLogRule] = [
        .init(.any, "MobileSoftwareUpdate", isRegex: false),
        .init(.any, "revert_to_snapshot", isRegex: false),
        .init(.any, "handle_snapshot_mount", isRegex: false),
        .init(.any, "softwareupdated", isRegex: false),
        .init(.any, "mobileassetd", isRegex: false),
        .init(.any, "ota-", isRegex: false),
        .init(.any, "ramrod", isRegex: false),
    ]

    /// R46.0 / R47.1: `finish-obliteration` runs `mobile_obliterator --init`
    /// with `RebootOnExitCode 89`; `oblit-begins` in NVRAM names the reason.
    static let obliterationRules: [DeviceLogRule] = [
        .init(.any, "mobile_obliterator", isRegex: false),
        .init(.any, "obliterat", isRegex: false),
        .init(.any, "oblit-begins", isRegex: false),
        .init(.any, "RebootOnExitCode", isRegex: false),
    ]

    /// R48: the platform profile denies `process-exec-interpreter`
    /// unconditionally on 13.4.8 — no `#!` script runs on the booted OS.
    static let sandboxRules: [DeviceLogRule] = [
        .init(.any, "Sandbox:", isRegex: false),
        .init(.any, "deny(1)", isRegex: false),
        .init(.any, "process-exec-interpreter", isRegex: false),
        .init(.any, "deny(1) process-exec", isRegex: false),
    ]

    /// R47.1 / R47.2: launchd's boot tasks. "optional boot task not present"
    /// is the benign branch for a task with no RequireRun whose program is
    /// absent — the verified-benign obliteration off switch logs exactly that.
    static let bootTaskRules: [DeviceLogRule] = [
        .init(.any, "boot task", isRegex: false),
        .init(.any, "optional boot task not present", isRegex: false),
        .init(.any, "RequireRun", isRegex: false),
        .init(.any, "finish-obliteration", isRegex: false),
        .init(.any, "MSUEarlyBootTask", isRegex: false),
        .init(.any, "launchd[1]", isRegex: false),
    ]

    /// 2026-11-26 04:50: AMFI kills a codesign-invalid binary with
    /// `terminationReasonNamespace: CODESIGNING`. That line, and the crash
    /// report behind it, is the positive readout — never infer from absence.
    static let amfiRules: [DeviceLogRule] = [
        .init(.any, "AMFI", isRegex: false),
        .init(.any, "CODESIGNING", isRegex: false),
        .init(.any, "amfid", isRegex: false),
        .init(.any, "code signature", isRegex: false),
        .init(.any, "Killed: 9", isRegex: false),
    ]

    public static let builtIn: [DeviceLogProfile] = [
        .init(name: "quiet",
              summary: "Everything except the display/brightness/accelerometer firehose — about 55% of a live stream.",
              exclude: displayNoise, isBuiltIn: true),
        .init(name: "focus",
              summary: "quiet, plus the iCloud / IDS / HomeKit / Siri chatter off.",
              exclude: displayNoise + cloudNoise, isBuiltIn: true),
        .init(name: "boot",
              summary: "Boot diagnosis: kernel, launchd/runningboard, powerd, watchdog, activation, crash collectors.",
              include: bootProcesses, exclude: displayNoise, isBuiltIn: true),
        .init(name: "restore",
              summary: "Restore and software update: softwareupdated, MSU + UpdateBrain, assets, activation, APFS container work.",
              include: restoreRules, isBuiltIn: true),
        .init(name: "storage",
              summary: "NAND and filesystem: apfs, ANS/RTBuddy, disk0, fsck, mounts.",
              include: storageRules, isBuiltIn: true),
        .init(name: "wireless",
              summary: "Wi-Fi, Bluetooth, mDNS and AirPlay.",
              include: wirelessRules, isBuiltIn: true),
        .init(name: "audio",
              summary: "Audio path: mediaserverd, AudioToolbox, Puffin amp plugin, IIS audio.",
              include: audioRules, isBuiltIn: true),
        .init(name: "trouble",
              summary: "Only the highlighted lines: panics, aborts, AMFI/codesigning, sandbox, obliteration, setup, boot tasks, APFS, MSU, errors, faults.",
              onlyMarked: true, isBuiltIn: true),
        .init(name: "setup-deadlock",
              summary: "Setup teardown deadlock. A hit means the pod is partially set up and tearing down accounts/Wi-Fi on every setup attempt (AppleID -1001 = no network), so no phone can finish setup — fix with a full restore followed straight away by setup.",
              include: setupDeadlockRules, isBuiltIn: true),
        .init(name: "ota",
              summary: "OTA / software update. A hit means the pod is updating itself: MSU, snapshot revert/mount, assets, ramrod. If you expected 13.4.8 to stay put, it didn't (R47.0).",
              include: otaRules, isBuiltIn: true),
        .init(name: "obliteration",
              summary: "Obliteration. A hit means mobile_obliterator is wiping the Data volume (reason in oblit-begins); nothing else in that boot is a steady-state measurement (R46.0).",
              include: obliterationRules, isBuiltIn: true),
        .init(name: "sandbox",
              summary: "Sandbox denials. A hit names what the platform profile refused; deny(1) process-exec-interpreter means a #! script was blocked, which 13.4.8 does unconditionally (R48).",
              include: sandboxRules, isBuiltIn: true),
        .init(name: "boot-tasks",
              summary: "launchd boot tasks. A hit shows a boot task starting, failing or being skipped; “optional boot task not present” is the benign branch for a task with no RequireRun (R47.1).",
              include: bootTaskRules, isBuiltIn: true),
        .init(name: "amfi",
              summary: "Code signing / AMFI. A hit with CODESIGNING or Killed: 9 means AMFI killed a binary whose signature it would not accept — the positive readout, never infer it from a missing process.",
              include: amfiRules, isBuiltIn: true),
    ]

    /// Where the tech's own profiles live (shared with tools/podlog).
    public static var directory: URL {
        AppPaths.support.appendingPathComponent("LogProfiles", isDirectory: true)
    }

    public static func saved() -> [DeviceLogProfile] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var out: [DeviceLogProfile] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  var p = try? JSONDecoder().decode(DeviceLogProfile.self, from: data) else { continue }
            if p.name.isEmpty { p.name = String(name.dropLast(5)) }
            out.append(p)
        }
        return out
    }

    /// Built-ins, then saved profiles; a saved profile shadows a built-in of
    /// the same name (that is how you adjust one).
    public static func all() -> [DeviceLogProfile] {
        var byName: [String: DeviceLogProfile] = [:]
        var order: [String] = []
        for p in builtIn + saved() {
            if byName[p.name] == nil { order.append(p.name) }
            byName[p.name] = p
        }
        return order.compactMap { byName[$0] }
    }

    @discardableResult
    public static func save(_ profile: DeviceLogProfile) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = profile.name.map { c -> Character in
            c.isLetter || c.isNumber || c == "-" || c == "_" || c == "." ? c : "_"
        }
        let url = directory.appendingPathComponent(String(safe) + ".json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: url, options: .atomic)
        return url
    }

    /// One filter out of several profiles plus whatever the UI adds on top.
    public static func filter(profiles: [DeviceLogProfile], search: String = "",
                              extraExclude: [DeviceLogRule] = [], onlyMarked: Bool = false,
                              minLevel: DeviceLogLevel? = nil) -> DeviceLogFilter {
        var include: [DeviceLogRule] = []
        var exclude: [DeviceLogRule] = []
        var marked = onlyMarked
        var rank: Int? = minLevel?.rank
        for p in profiles {
            include += p.include
            exclude += p.exclude
            marked = marked || p.onlyMarked
            if let r = p.minLevelRank, rank == nil { rank = r }
        }
        exclude += extraExclude
        let level = rank.flatMap { r in DeviceLogLevel.allCases.first { $0.rank == r } }
        return DeviceLogFilter(include: include, exclude: exclude, minLevel: level,
                               onlyMarked: marked, search: search)
    }
}
