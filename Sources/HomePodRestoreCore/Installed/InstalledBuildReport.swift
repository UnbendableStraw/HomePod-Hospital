import Foundation

// MARK: - "What is actually installed" report
//
// Decodes the JSON that `hpdiag-installed` prints on the pod and derives the
// facts the Health card shows. Backlog items 3, 7 and 11; research log R41
// (boot-root resolution), R47.0 (build-identity markers, OTA keys), R47.1 /
// R46.0 (the obliteration loop), R57.5 (test values, not names), R30.3 (the
// breadcrumb 4CCs).
//
// Everything in here is pure: JSON in, facts out. The pod-side `verdict` and
// `bootsFrom` strings are decoded but NOT trusted — `bootsFrom`, `installedBuild`,
// `liveDiffersFromSnapshot` and the summary are recomputed here so the logic
// lives in one testable place.

/// Build identity of one root: the live System volume or the mounted boot
/// snapshot. The markers are R47.0's table: 17M61 has 132 `/usr/libexec`
/// entries, a 365,776-byte launchd, no exclaves and `mrm.plist`; 24K157 has
/// 227, 588,512, 2 and `/System/Library/xpc/launchd.plist`.
public struct BuildIdentity: Codable, Sendable, Equatable {
    public var root: String?
    public var productBuildVersion: String?
    public var productVersion: String?
    /// `xml`, `bplist`, `unknown` or `missing`.
    public var systemVersionFormat: String?
    public var systemVersionBytes: Int?
    /// Printable runs from SystemVersion.plist, so the build can be re-read
    /// on the Mac if the pod-side heuristic missed it.
    public var systemVersionRaw: [String]?
    public var libexecCount: Int?
    public var libexecMissing: Bool?
    public var launchDaemonsCount: Int?
    public var launchdBytes: Int?
    public var launchdPresent: Bool?
    public var mrmPlistBytes: Int?
    public var xpcLaunchdPlistBytes: Int?
    /// Which launchd job cache exists (path), if either does.
    public var launchdCache: String?
    public var exclaves: Int?
    public var obliteratorPresent: Bool?
    public var obliteratorRenamed: Bool?
    public var msuEarlyBootPresent: Bool?
    public var msuEarlyBootRenamed: Bool?
    public var binCount: Int?
    public var sbinCount: Int?

    public init(root: String? = nil, productBuildVersion: String? = nil, productVersion: String? = nil,
                systemVersionFormat: String? = nil, systemVersionBytes: Int? = nil, systemVersionRaw: [String]? = nil,
                libexecCount: Int? = nil, libexecMissing: Bool? = nil, launchDaemonsCount: Int? = nil,
                launchdBytes: Int? = nil, launchdPresent: Bool? = nil, mrmPlistBytes: Int? = nil,
                xpcLaunchdPlistBytes: Int? = nil, launchdCache: String? = nil, exclaves: Int? = nil,
                obliteratorPresent: Bool? = nil, obliteratorRenamed: Bool? = nil,
                msuEarlyBootPresent: Bool? = nil, msuEarlyBootRenamed: Bool? = nil,
                binCount: Int? = nil, sbinCount: Int? = nil) {
        self.root = root; self.productBuildVersion = productBuildVersion; self.productVersion = productVersion
        self.systemVersionFormat = systemVersionFormat; self.systemVersionBytes = systemVersionBytes
        self.systemVersionRaw = systemVersionRaw; self.libexecCount = libexecCount; self.libexecMissing = libexecMissing
        self.launchDaemonsCount = launchDaemonsCount; self.launchdBytes = launchdBytes; self.launchdPresent = launchdPresent
        self.mrmPlistBytes = mrmPlistBytes; self.xpcLaunchdPlistBytes = xpcLaunchdPlistBytes; self.launchdCache = launchdCache
        self.exclaves = exclaves; self.obliteratorPresent = obliteratorPresent; self.obliteratorRenamed = obliteratorRenamed
        self.msuEarlyBootPresent = msuEarlyBootPresent; self.msuEarlyBootRenamed = msuEarlyBootRenamed
        self.binCount = binCount; self.sbinCount = sbinCount
    }

    enum CodingKeys: String, CodingKey {
        case root, productBuildVersion, productVersion, systemVersionFormat, systemVersionBytes, systemVersionRaw
        case libexecCount, libexecMissing, launchDaemonsCount, launchdBytes, launchdPresent
        case mrmPlistBytes, xpcLaunchdPlistBytes, launchdCache, exclaves
        case obliteratorPresent, obliteratorRenamed, msuEarlyBootPresent, msuEarlyBootRenamed, binCount, sbinCount
    }

    /// The script's `jnum` prints a number for plain decimals and a quoted
    /// string otherwise, so every count is decoded leniently.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        root = try c.decodeIfPresent(String.self, forKey: .root)
        productBuildVersion = try c.decodeIfPresent(String.self, forKey: .productBuildVersion)
        productVersion = try c.decodeIfPresent(String.self, forKey: .productVersion)
        systemVersionFormat = try c.decodeIfPresent(String.self, forKey: .systemVersionFormat)
        systemVersionBytes = InstalledDecoding.lenientInt(c, .systemVersionBytes)
        systemVersionRaw = try c.decodeIfPresent([String].self, forKey: .systemVersionRaw)
        libexecCount = InstalledDecoding.lenientInt(c, .libexecCount)
        libexecMissing = try c.decodeIfPresent(Bool.self, forKey: .libexecMissing)
        launchDaemonsCount = InstalledDecoding.lenientInt(c, .launchDaemonsCount)
        launchdBytes = InstalledDecoding.lenientInt(c, .launchdBytes)
        launchdPresent = try c.decodeIfPresent(Bool.self, forKey: .launchdPresent)
        mrmPlistBytes = InstalledDecoding.lenientInt(c, .mrmPlistBytes)
        xpcLaunchdPlistBytes = InstalledDecoding.lenientInt(c, .xpcLaunchdPlistBytes)
        launchdCache = try c.decodeIfPresent(String.self, forKey: .launchdCache)
        exclaves = InstalledDecoding.lenientInt(c, .exclaves)
        obliteratorPresent = try c.decodeIfPresent(Bool.self, forKey: .obliteratorPresent)
        obliteratorRenamed = try c.decodeIfPresent(Bool.self, forKey: .obliteratorRenamed)
        msuEarlyBootPresent = try c.decodeIfPresent(Bool.self, forKey: .msuEarlyBootPresent)
        msuEarlyBootRenamed = try c.decodeIfPresent(Bool.self, forKey: .msuEarlyBootRenamed)
        binCount = InstalledDecoding.lenientInt(c, .binCount)
        sbinCount = InstalledDecoding.lenientInt(c, .sbinCount)
    }

    /// Short label: "24K157 (27.2.1)", "24K157", or nil when the build was not read.
    public var buildLabel: String? {
        guard let b = productBuildVersion, !b.isEmpty else { return nil }
        if let v = productVersion, !v.isEmpty { return "\(b) (\(v))" }
        return b
    }

    /// The build this looks like from the R47.0 markers alone, independent of
    /// SystemVersion.plist: a cross-check for the plist heuristic.
    public var markerGuess: String? {
        guard let n = libexecCount else { return nil }
        if n < 100 { return "sparse volume (\(n) libexec entries)" }
        if n == 132 || launchdBytes == 365_776 || (mrmPlistBytes != nil && xpcLaunchdPlistBytes == nil) {
            return "17M61-era (13.4.8) markers"
        }
        if n >= 200 || (exclaves ?? 0) > 0 || xpcLaunchdPlistBytes != nil {
            return "modern (audioOS 26/27-era) markers"
        }
        return nil
    }

    /// A stock live volume is SPARSE right after a restore (job 606: 49
    /// `/usr/libexec` entries, no launchd); the snapshot is the real system.
    public var isSparse: Bool {
        (libexecCount ?? 0) < 100 || launchdPresent == false
    }
}

/// The boot snapshot's identity: `BuildIdentity` plus whether it exists and
/// could be mounted.
public struct SnapshotIdentity: Codable, Sendable, Equatable {
    /// True when `snaputil -l` listed no `com.apple.os.update-*` snapshot —
    /// the pod boots its live volume (job 608).
    public var absent: Bool?
    public var mounted: Bool?
    public var name: String?
    public var error: String?
    public var identity: BuildIdentity?

    public init(absent: Bool? = nil, mounted: Bool? = nil, name: String? = nil, error: String? = nil, identity: BuildIdentity? = nil) {
        self.absent = absent; self.mounted = mounted; self.name = name; self.error = error; self.identity = identity
    }

    enum CodingKeys: String, CodingKey { case absent, mounted, name, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        absent = try c.decodeIfPresent(Bool.self, forKey: .absent)
        mounted = try c.decodeIfPresent(Bool.self, forKey: .mounted)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        // The identity fields sit beside these in the same object.
        if mounted == true {
            identity = try BuildIdentity(from: decoder)
        } else {
            identity = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(absent, forKey: .absent)
        try c.encodeIfPresent(mounted, forKey: .mounted)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(error, forKey: .error)
        if let identity { try identity.encode(to: encoder) }
    }
}

/// Where the boot root comes from (R41.2 precedence, as the kernel runs it).
public enum BootSource: Sendable, Equatable {
    /// NVRAM `root-live-fs` has a non-zero value, or there is no Apple snapshot.
    case liveVolume
    /// The sealed `com.apple.os.update-<hash>` snapshot named.
    case snapshot(String)
    /// Neither NVRAM nor the snapshot list could be read.
    case unknown
}

/// The last OTA as NVRAM records it (R47.0): `ota-original-os-version` →
/// `ota-os-version`, with `ota-result` / `ota-outcome`.
public struct OTARecord: Sendable, Equatable {
    public let from: String
    public let to: String
    public let result: String
    public let uuid: String?

    public init(from: String, to: String, result: String, uuid: String? = nil) {
        self.from = from; self.to = to; self.result = result; self.uuid = uuid
    }

    /// "17M61 → 24K157, success"
    public var label: String { "\(from) → \(to), \(result)" }
}

/// One token of an iBoot breadcrumb trail, best-effort decoded.
public struct BreadcrumbEntry: Sendable, Equatable, Identifiable {
    public let index: Int
    public let raw: String
    /// `<BOOT>` / `<DONE>` / `<COMMIT>` markers, or the hex code before `(`.
    public let code: String
    /// The parenthesised argument, if any.
    public let argument: String?
    /// The argument read as a four-character code, when it is one.
    public let fourCC: String?
    public let meaning: String
    public var id: Int { index }
}

/// Item 7: the setup-deadlock / obliteration-loop state, in plain English.
public struct SetupDeadlockDiagnosis: Sendable, Equatable {
    public let title: String
    /// The NVRAM reason text (from `oblit-begins`), as recorded.
    public let reason: String?
    public let explanation: String
    public let whatToDo: [String]
    public let evidence: [String]
    /// True when the recorded reason is the "partially-setup state" one.
    public let partiallySetUp: Bool
}

/// Decoded `hpdiag-installed` output plus the derived facts.
public struct InstalledBuildReport: Codable, Sendable, Equatable {
    public struct NVRAMSection: Codable, Sendable, Equatable {
        public var available: Bool?
        public var count: Int?
        public var vars: [String: String]?
        public var allNames: [String]?
        public var raw: String?
        public init(available: Bool? = nil, count: Int? = nil, vars: [String: String]? = nil, allNames: [String]? = nil, raw: String? = nil) {
            self.available = available; self.count = count; self.vars = vars; self.allNames = allNames; self.raw = raw
        }
    }

    public struct SystemVolume: Codable, Sendable, Equatable {
        /// `mounted` or `not-system`.
        public var state: String?
        public var device: String?
        public var isDisk1s1: Bool?
        public var mountedBy: String?
        public var detail: String?
        public var tried: String?
        public init(state: String? = nil, device: String? = nil, isDisk1s1: Bool? = nil, mountedBy: String? = nil, detail: String? = nil, tried: String? = nil) {
            self.state = state; self.device = device; self.isDisk1s1 = isDisk1s1; self.mountedBy = mountedBy; self.detail = detail; self.tried = tried
        }
        public var isMounted: Bool { state == "mounted" }
    }

    public struct Snapshots: Codable, Sendable, Equatable {
        public var listed: Bool?
        public var names: [String]?
        public var bootSnapshot: String?
        public var note: String?
        public var raw: String?
        public init(listed: Bool? = nil, names: [String]? = nil, bootSnapshot: String? = nil, note: String? = nil, raw: String? = nil) {
            self.listed = listed; self.names = names; self.bootSnapshot = bootSnapshot; self.note = note; self.raw = raw
        }
    }

    public struct UpdateVolume: Codable, Sendable, Equatable {
        public var device: String?
        public var mounted: Bool?
        public var entries: [String]?
        public var entryCount: Int?
        public var error: String?
        public init(device: String? = nil, mounted: Bool? = nil, entries: [String]? = nil, entryCount: Int? = nil, error: String? = nil) {
            self.device = device; self.mounted = mounted; self.entries = entries; self.entryCount = entryCount; self.error = error
        }
    }

    public var tool: String?
    public var ok: Bool?
    /// The pod-side verdict string (informational; recomputed in `overall`).
    public var verdict: String?
    public var note: String?
    public var error: String?
    public var nvram: NVRAMSection?
    public var systemVolume: SystemVolume?
    public var snapshots: Snapshots?
    public var live: BuildIdentity?
    public var snapshot: SnapshotIdentity?
    public var updateVolume: UpdateVolume?
    /// Pod-side resolution (`live` / `snapshot`); recomputed in `bootsFrom`.
    public var podBootsFrom: String?
    public var rootLiveFSPresent: Bool?
    public var rootLiveFS: String?
    public var obliterationFlagged: Bool?

    /// Filled in by the controller after decoding (not printed by the script).
    public var serial: String?
    public var timestamp: Date?

    enum CodingKeys: String, CodingKey {
        case tool, ok, verdict, note, error, nvram, systemVolume, snapshots, live, snapshot, updateVolume
        case podBootsFrom = "bootsFrom"
        case rootLiveFSPresent, rootLiveFS, obliterationFlagged, serial, timestamp
    }

    public init(tool: String? = "installed", ok: Bool? = true, verdict: String? = nil, note: String? = nil, error: String? = nil,
                nvram: NVRAMSection? = nil, systemVolume: SystemVolume? = nil, snapshots: Snapshots? = nil,
                live: BuildIdentity? = nil, snapshot: SnapshotIdentity? = nil, updateVolume: UpdateVolume? = nil,
                podBootsFrom: String? = nil, rootLiveFSPresent: Bool? = nil, rootLiveFS: String? = nil,
                obliterationFlagged: Bool? = nil, serial: String? = nil, timestamp: Date? = nil) {
        self.tool = tool; self.ok = ok; self.verdict = verdict; self.note = note; self.error = error
        self.nvram = nvram; self.systemVolume = systemVolume; self.snapshots = snapshots
        self.live = live; self.snapshot = snapshot; self.updateVolume = updateVolume
        self.podBootsFrom = podBootsFrom; self.rootLiveFSPresent = rootLiveFSPresent; self.rootLiveFS = rootLiveFS
        self.obliterationFlagged = obliterationFlagged; self.serial = serial; self.timestamp = timestamp
    }

    // MARK: Decoding helpers

    /// Decode the pod's JSON (the bytes between the HPDIAG sentinels).
    public static func decode(_ data: Data) throws -> InstalledBuildReport {
        try JSONDecoder().decode(InstalledBuildReport.self, from: data)
    }

    /// Pretty-printed JSON for "Save JSON…".
    public func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Read a file written by `exportJSON()` (ISO-8601 timestamp).
    public static func importJSON(_ data: Data) throws -> InstalledBuildReport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(InstalledBuildReport.self, from: data)
    }

    /// `homepod-installed-<serial>-<timestamp>`.
    public var suggestedFileName: String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        let stamp = f.string(from: timestamp ?? Date()).replacingOccurrences(of: ":", with: "-")
        return "homepod-installed-\(serial ?? "unknown")-\(stamp)"
    }

    // MARK: Derived: NVRAM

    /// The NVRAM variables: parsed from the raw text when the script carried
    /// it, else rebuilt from the name → value map (in `allNames` order).
    public var nvramSnapshot: NVRAMSnapshot {
        if let raw = nvram?.raw, !raw.isEmpty {
            let parsed = NVRAMSnapshot.parse(raw)
            if !parsed.variables.isEmpty { return parsed }
        }
        guard let vars = nvram?.vars, !vars.isEmpty else { return .empty }
        let order = nvram?.allNames ?? []
        var out: [NVRAMSnapshot.Variable] = []
        for name in order where vars[name] != nil { out.append(.init(name: name, value: vars[name]!)) }
        for (name, value) in vars.sorted(by: { $0.key < $1.key }) where !order.contains(name) {
            out.append(.init(name: name, value: value))
        }
        return NVRAMSnapshot(variables: out)
    }

    public var nvramAvailable: Bool { nvram?.available == true && !nvramSnapshot.variables.isEmpty }

    /// Value lookup that prefers the script's own map (values there are not
    /// shortened), falling back to the raw text.
    public func nvramValue(_ name: String) -> String? {
        if let v = nvram?.vars?[name] { return v }
        return nvramSnapshot.value(name)
    }

    /// Non-empty VALUE (R57.5).
    public func nvramIsSet(_ name: String) -> Bool {
        guard let v = nvramValue(name) else { return false }
        return !v.isEmpty
    }

    // MARK: Derived: boot root

    /// `root-live-fs` with a non-zero value — the kernel then roots the live
    /// volume and never looks at the snapshot (R41.2).
    public var rootLiveFSSet: Bool {
        guard let v = nvramValue("root-live-fs")?.trimmingCharacters(in: .whitespaces).lowercased(), !v.isEmpty else { return false }
        return !["0", "0x0", "false", "no"].contains(v)
    }

    /// R41.2 precedence: `root-live-fs != 0` → live; else the
    /// `com.apple.os.update-*` snapshot if one exists; else live.
    public var bootsFrom: BootSource {
        if rootLiveFSSet { return .liveVolume }
        if let name = snapshots?.bootSnapshot, !name.isEmpty { return .snapshot(name) }
        if snapshots?.listed == true { return .liveVolume }
        return .unknown
    }

    /// The identity of what the pod actually boots: the snapshot block when
    /// it boots from the snapshot and that was measured, else the live volume.
    public var installedBuild: BuildIdentity? {
        if case .snapshot = bootsFrom, let s = snapshot, s.mounted == true, let id = s.identity { return id }
        return live
    }

    /// "24K157 (27.2.1)" for the build the pod boots, if readable.
    public var installedBuildLabel: String? {
        installedBuild?.buildLabel ?? live?.buildLabel ?? snapshot?.identity?.buildLabel
    }

    /// nil when only one side was measured; otherwise whether any R47.0
    /// marker (libexec count, launchd size, exclaves, build) disagrees.
    public var liveDiffersFromSnapshot: Bool? {
        guard let l = live, let s = snapshot, s.mounted == true, let si = s.identity else { return nil }
        return Self.differences(live: l, snapshot: si) != nil
    }

    /// The disagreeing markers, as "libexec 49 vs 132", or nil when they match.
    public static func differences(live l: BuildIdentity, snapshot s: BuildIdentity) -> [String]? {
        var out: [String] = []
        if let a = l.libexecCount, let b = s.libexecCount, a != b { out.append("libexec entries \(a) vs \(b)") }
        if l.launchdBytes != s.launchdBytes {
            out.append("launchd \(l.launchdBytes.map(String.init) ?? "absent") vs \(s.launchdBytes.map(String.init) ?? "absent") bytes")
        }
        if let a = l.exclaves, let b = s.exclaves, a != b { out.append("exclaves \(a) vs \(b)") }
        if let a = l.productBuildVersion, let b = s.productBuildVersion, a != b { out.append("build \(a) vs \(b)") }
        return out.isEmpty ? nil : out
    }

    // MARK: Derived: OTA history

    /// The last OTA from the `ota-*` keys, or nil when none is recorded.
    public var lastOTA: OTARecord? {
        guard let to = firstSet("ota-os-version", "ota-brain-version") else { return nil }
        guard let from = firstSet("ota-original-os-version", "ota-original-base-os-version") else { return nil }
        let result = firstSet("ota-result", "ota-outcome") ?? "result not recorded"
        return OTARecord(from: from, to: to, result: result, uuid: firstSet("ota-uuid"))
    }

    private func firstSet(_ names: String...) -> String? {
        for n in names {
            if let v = nvramValue(n)?.trimmingCharacters(in: .whitespaces), !v.isEmpty { return v }
        }
        return nil
    }

    // MARK: Derived: obliteration / setup deadlock (items 3 and 7)

    /// `oblit-begins` / `obliteration` with a non-empty VALUE (R57.5). A
    /// present-but-empty variable does not count.
    public var obliterationLoop: Bool {
        nvramIsSet("oblit-begins") || nvramIsSet("obliteration")
    }

    /// The recorded reason, e.g. "OblitType: ObliterateDataPartition. Reason:
    /// Device was left in a partially-setup state".
    public var obliterationReason: String? {
        guard let v = nvramValue("oblit-begins")?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        return NVRAMSnapshot.percentDecoded(v).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Short form for the summary: "device was left in a partially-setup state".
    public var obliterationReasonShort: String? {
        guard let r = obliterationReason else { return nil }
        if let range = r.range(of: "Reason:") {
            let tail = r[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { return tail.prefix(1).lowercased() + tail.dropFirst() }
        }
        return r
    }

    /// True when NVRAM says the last obliteration ran because setup never
    /// finished — the state behind "won't connect to Wi-Fi" (2026-11-26 04:10).
    public var partiallySetUp: Bool {
        obliterationReason?.lowercased().contains("partially") == true
            || obliterationReason?.lowercased().contains("setup") == true
    }

    public var setupDeadlock: SetupDeadlockDiagnosis? {
        guard obliterationLoop else { return nil }
        var evidence: [String] = []
        if let r = obliterationReason { evidence.append("NVRAM oblit-begins: \(r)") }
        if let o = nvramValue("obliteration"), !o.isEmpty {
            evidence.append("NVRAM obliteration: \(NVRAMSnapshot.percentDecoded(o).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if let live, live.obliteratorRenamed == true {
            evidence.append("The obliterator on the live volume is renamed (mobile_obliterator.nicsfix-orig) — the research off switch is already applied there.")
        }
        if partiallySetUp {
            return SetupDeadlockDiagnosis(
                title: "Stuck in setup: the pod erases itself on every boot",
                reason: obliterationReason,
                explanation: "NVRAM records that this HomePod last erased its Data partition because it was left in a partially-set-up state. That puts it in a loop: every setup attempt first runs a teardown (sign out of iCloud and iTunes, then forget the Wi-Fi network). The sign-out needs the internet, Wi-Fi is not up yet, so AppleID fails with a timeout (error -1001) and the teardown drops Wi-Fi anyway. No phone or hotspot can finish setup from there. On each boot the obliterator boot task runs again and reboots the pod on its exit code 89 until setup completes. To the customer this looks like \"won't connect to Wi-Fi\"; it is not a Wi-Fi fault and not a hardware fault.",
                whatToDo: [
                    "Try to complete setup with the Home app on an iPhone that is on the same Wi-Fi network the pod was last on, and give the pod a few minutes of uptime between attempts.",
                    "If setup still cannot finish, restore the pod (Restore tab). A restore replaces the System volume and clears the partially-set-up state; set it up immediately afterwards, before it is left idle.",
                    "Research pods only (Advanced): the obliterator is a launchd boot task without RequireRun, so renaming /usr/libexec/mobile_obliterator to mobile_obliterator.nicsfix-orig from the ramdisk stops the loop (R47.1). That is a write and is not done by this inspector.",
                ],
                evidence: evidence,
                partiallySetUp: true)
        }
        return SetupDeadlockDiagnosis(
            title: "An obliteration (factory erase) is recorded in NVRAM",
            reason: obliterationReason,
            explanation: "NVRAM carries the obliteration flags, so the pod has erased its Data partition at least once. The variables are written when the erase runs and are not cleared afterwards, so this may be history rather than a loop that is still running. If the pod keeps coming back in setup mode, treat it as the setup deadlock.",
            whatToDo: [
                "Boot the pod normally and watch whether it stays set up. If it returns to setup mode every boot, restore it and set it up immediately afterwards.",
            ],
            evidence: evidence,
            partiallySetUp: false)
    }

    // MARK: Derived: breadcrumbs (item 11)

    /// `boot-breadcrumbs`, decoded token by token.
    public var breadcrumbs: [BreadcrumbEntry] {
        guard let trail = nvramValue("boot-breadcrumbs"), !trail.isEmpty else { return [] }
        return Self.decodeBreadcrumbs(trail)
    }

    /// `recovery-breadcrumbs`, decoded the same way.
    public var recoveryBreadcrumbs: [BreadcrumbEntry] {
        guard let trail = nvramValue("recovery-breadcrumbs"), !trail.isEmpty else { return [] }
        return Self.decodeBreadcrumbs(trail)
    }

    /// Number of `<BOOT>` markers in the boot trail (iBoot keeps a few boots).
    public var bootsInTrail: Int { breadcrumbs.filter { $0.code == "<BOOT>" }.count }

    /// True when the trail ends with `<DONE> <COMMIT>` — the last boot handed
    /// off to the kernel (R30.3).
    public var lastBootCompleted: Bool? {
        let codes = breadcrumbs.map(\.code)
        guard !codes.isEmpty else { return nil }
        let tail = codes.suffix(2)
        return tail.contains("<DONE>")
    }

    /// Image-type four-character codes seen in iBoot breadcrumbs (R30.3, R11
    /// manifest types). Best-effort wording; the raw token is always kept.
    public static let fourCCMeanings: [String: String] = [
        "rdsk": "restore ramdisk",
        "rdtr": "restore device tree",
        "rfta": "restore firmware table (AP)",
        "rfts": "restore firmware table (SEP)",
        "rkrn": "restore kernelcache",
        "rosi": "restore OS image",
        "rsep": "restore SEP firmware",
        "rtsc": "restore trust cache",
        "rlgo": "restore logo",
        "sepi": "SEP firmware",
        "trst": "static trust cache",
        "krnl": "kernelcache",
        "dtre": "device tree",
        "ibot": "iBoot",
        "ibec": "iBEC",
        "ibss": "iBSS",
        "illb": "LLB",
        "ftap": "firmware table (AP)",
        "ftsp": "firmware table (SEP)",
        "logo": "boot logo",
        "lpol": "local policy",
        "snon": "SEP nonce",
        "srvn": "SEP restore version",
    ]

    /// Split a trail into tokens and name what each one is, best-effort.
    public static func decodeBreadcrumbs(_ trail: String) -> [BreadcrumbEntry] {
        let tokens = NVRAMSnapshot.percentDecoded(trail)
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            .map(String.init)
        var out: [BreadcrumbEntry] = []
        for (i, tok) in tokens.enumerated() {
            out.append(decodeBreadcrumb(tok, index: i))
        }
        return out
    }

    static func decodeBreadcrumb(_ tok: String, index: Int) -> BreadcrumbEntry {
        switch tok {
        case "<BOOT>":
            return BreadcrumbEntry(index: index, raw: tok, code: tok, argument: nil, fourCC: nil, meaning: "iBoot started a boot (new trail segment)")
        case "<DONE>":
            return BreadcrumbEntry(index: index, raw: tok, code: tok, argument: nil, fourCC: nil, meaning: "iBoot finished — handed off to the kernel")
        case "<COMMIT>":
            return BreadcrumbEntry(index: index, raw: tok, code: tok, argument: nil, fourCC: nil, meaning: "trail written to NVRAM")
        default:
            break
        }
        var code = tok
        var argument: String?
        if let open = tok.firstIndex(of: "("), tok.hasSuffix(")") {
            code = String(tok[..<open])
            argument = String(tok[tok.index(after: open)..<tok.index(before: tok.endIndex)])
        }
        var fourCC: String?
        if let arg = argument, arg.count == 8, let v = UInt32(arg, radix: 16) {
            let bytes = [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]
            if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) { fourCC = String(decoding: bytes, as: UTF8.self) }
        }
        let meaning: String
        if let fourCC {
            if let known = fourCCMeanings[fourCC] {
                meaning = "image '\(fourCC)' (\(known)) — breadcrumb \(code)"
            } else {
                meaning = "image or tag '\(fourCC)' — breadcrumb \(code)"
            }
        } else if let argument {
            meaning = "breadcrumb \(code), value \(argument) (not decoded)"
        } else {
            meaning = "breadcrumb \(code) (not decoded)"
        }
        return BreadcrumbEntry(index: index, raw: tok, code: code, argument: argument, fourCC: fourCC, meaning: meaning)
    }

    // MARK: Derived: summary

    /// Shortened snapshot name: "com.apple.os.update-2207559B…".
    public static func shortSnapshotName(_ name: String) -> String {
        let prefix = "com.apple.os.update-"
        guard name.hasPrefix(prefix), name.count > prefix.count + 8 else { return name }
        return prefix + name.dropFirst(prefix.count).prefix(8) + "…"
    }

    /// The Health card text, one sentence per line.
    public var summaryLines: [String] {
        var lines: [String] = []

        if let label = installedBuildLabel {
            lines.append("Installed: \(label).")
        } else if systemVolume?.isMounted != true {
            lines.append("Installed build: not readable — \(systemVolume?.detail ?? "the System volume could not be mounted").")
        } else {
            lines.append("Installed build: not readable from SystemVersion.plist\(installedBuild?.markerGuess.map { " (\($0))" } ?? "").")
        }

        switch bootsFrom {
        case .snapshot(let name):
            lines.append("Boots from snapshot \(Self.shortSnapshotName(name)).")
        case .liveVolume:
            if rootLiveFSSet {
                lines.append("Boots from the live System volume (NVRAM root-live-fs is set\(snapshots?.bootSnapshot != nil ? "; the Apple snapshot is ignored" : "")).")
            } else {
                lines.append("Boots from the live System volume (no Apple snapshot on the System volume).")
            }
        case .unknown:
            lines.append("Boot source: unknown (NVRAM and the snapshot list could not both be read).")
        }

        if let differs = liveDiffersFromSnapshot {
            if differs, let l = live, let s = snapshot?.identity, let d = Self.differences(live: l, snapshot: s) {
                lines.append("Live volume differs from snapshot: yes (\(d.joined(separator: ", "))).")
            } else {
                lines.append("Live volume differs from snapshot: no.")
            }
        } else if snapshot?.absent == true {
            lines.append("Live volume differs from snapshot: no snapshot to compare — the live volume is the system.")
        } else if let err = snapshot?.error {
            lines.append("Live volume vs snapshot: not compared (\(err)).")
        }

        if let ota = lastOTA {
            lines.append("Last OTA: \(ota.label).")
        } else if nvramAvailable {
            lines.append("Last OTA: none recorded in NVRAM.")
        } else {
            lines.append("Update history: NVRAM could not be read.")
        }

        if obliterationLoop {
            if let short = obliterationReasonShort {
                lines.append("Obliteration loop: active (\(short)).")
            } else {
                lines.append("Obliteration loop: flagged (obliteration recorded in NVRAM, no reason text).")
            }
        } else if nvramAvailable {
            lines.append("Obliteration loop: not flagged.")
        }

        if let sv = systemVolume, sv.isMounted, sv.isDisk1s1 == false, let dev = sv.device {
            lines.append("Note: the System volume was \(dev) on this boot, not disk1s1.")
        }
        return lines
    }

    /// One-line headline for the sheet.
    public var headline: String {
        if ok == false { return "The inspector could not run on the pod" }
        if systemVolume?.isMounted != true { return "Could not read the installed build" }
        if setupDeadlock?.partiallySetUp == true { return "Stuck in setup — the pod erases itself on every boot" }
        if obliterationLoop { return "An obliteration is recorded — check whether setup completes" }
        if liveDiffersFromSnapshot == true { return "Live volume and boot snapshot disagree" }
        if let label = installedBuildLabel { return "Installed: \(label)" }
        return "Installed build read, but SystemVersion.plist was not readable"
    }

    /// Verdict for the banner tint, recomputed on the Mac.
    public var overall: DiagVerdict {
        if ok == false || systemVolume?.isMounted != true { return .info }
        if setupDeadlock?.partiallySetUp == true { return .warn }
        if obliterationLoop || liveDiffersFromSnapshot == true { return .warn }
        return .pass
    }

    /// Plain-text version of the card for the clipboard.
    public var summaryText: String {
        var lines = ["HomePod installed-OS inspection"]
        if let serial { lines.append("Serial: \(serial)") }
        if let timestamp { lines.append("Run: \(ISO8601DateFormatter().string(from: timestamp))") }
        lines.append(contentsOf: summaryLines)
        if let d = setupDeadlock {
            lines.append("")
            lines.append(d.title)
            lines.append(d.explanation)
        }
        return lines.joined(separator: "\n")
    }
}

/// Lenient number decoding shared by the installed-build types: the script's
/// `jnum` prints decimals bare and anything else as a string.
enum InstalledDecoding {
    static func lenientInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if let i = Int(t) { return i }
            if t.hasPrefix("0x"), let i = Int(t.dropFirst(2), radix: 16) { return i }
        }
        return nil
    }
}
