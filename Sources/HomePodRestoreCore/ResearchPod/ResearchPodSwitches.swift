import Foundation

// MARK: - Research-pod switches and "let it update"
//
// The WRITE operations of the research backlog (items 8 and 9), driven
// through the same boot-once-then-probe shape as `DiagnosticsController` and
// `FullDiagnosticsController`, with one pod-side script (`hpdiag-research`)
// doing the work.
//
// Item 9 — boot-task renames. `finish-obliteration` runs
// `/usr/libexec/mobile_obliterator --init` with `RebootOnExitCode 89` and no
// `RequireRun`; `MSUEarlyBootTask` runs `/usr/libexec/MSUEarlyBootTask` with
// no flags at all (R47.1, parsed from launchd's own signed configuration).
// launchd's verified exit handling (R39.2 case 5) says an ABSENT program is
// "optional boot task not present" and the boot continues. So renaming the
// program to `<name>.nicsfix-orig` is the benign, reversible off switch. It
// is benign ONLY for boot tasks without RequireRun, and never by substitution:
// anything executable AT a boot-task path kills PID 1 (R39.1).
//
// The OTA daemons (R61.4, [I]). On 17M61 the update machinery is three
// ordinary LaunchDaemons — `sucontrollerd`, `softwareupdated`, `mobileassetd`
// — with no RequireRun / RequireSuccess / RebootOnExitCode in the signed MRM
// cache. R61.4 states renaming them is benign and reversible; it has NOT yet
// been run on a pod, and R39.2 recorded that launchd panics on a missing
// CACHED executable, so this switch carries the [I] tag until a boot proves
// it. All three or nothing.
//
// The boot root (R41, R61.1, R61.4). NVRAM `root-live-fs != 0` -> the LIVE
// volume, else the boot snapshot. `root-live-fs` is an ordinary persistent
// variable (job 624: written with `nvram -s` it survived a cold boot), and
// only `-s` (FORCESYNCNOW) reaches NOR — a plain set never does (R59.0/R60,
// controlled A/B jobs 623/624). Arming it makes the pod boot its live volume
// while Apple's snapshot stays as the known-good fallback, so it is the
// non-destructive first variable of the "let it update" experiment.
//
// Item 8 — "let it update". The bench pod self-updated 17M61 -> 24K157 in
// ~17 minutes (R47.0) AFTER both job 608's snapshot delete AND job 614's
// `-s root-live-fs=1`; either could be the cause (R51.0, [U]). The plan
// therefore tries the live-boot variable first and keeps the snapshot delete
// as a clearly separate second stage. The delete is gated on the live volume
// being complete (job 606: a stock restore's live volume is sparse and the
// snapshot IS the system; job 560: deleting it in that state left nothing
// bootable; job 608: with live complete the pod booted fine).
//
// Every write re-reads `status` afterwards and hands back before/after, so the
// app can show that the VALUE changed (R57.5), not just that a command ran.

/// One of the research-pod switches. Raw values are the keys in the script's
/// `tasks` object (for the single-program ones) and the mode-name stems.
public enum ResearchPodSwitch: String, CaseIterable, Sendable, Codable {
    /// `finish-obliteration` — the obliteration loop's engine. [V]
    case obliteration
    /// `MSUEarlyBootTask` — MobileSoftwareUpdate's early-boot task. [V]
    case softwareUpdateEarlyBoot
    /// The three OTA LaunchDaemons, renamed all-or-nothing. [I]
    case otaDaemons
    /// NVRAM `root-live-fs=1`: boot the live System volume. [V]
    case bootLiveVolume

    /// What the switch does on the pod.
    public enum Kind: Sendable, Equatable {
        /// Rename one boot-task program to `.nicsfix-orig` (off) and back (on).
        case renameProgram
        /// Rename a set of programs, all or nothing.
        case renameProgramSet
        /// Set / delete one NVRAM variable, force-synced.
        case nvramFlag
    }

    /// Suffix the script keeps an original under. The "on" direction is the
    /// exact reverse rename.
    public static let backupSuffix = ".nicsfix-orig"

    public var kind: Kind {
        switch self {
        case .obliteration, .softwareUpdateEarlyBoot: return .renameProgram
        case .otaDaemons: return .renameProgramSet
        case .bootLiveVolume: return .nvramFlag
        }
    }

    /// Evidence tag from the backlog's scheme: [V] measured, [I] inferred,
    /// one experiment away. The UI shows anything that is not [V].
    public var evidenceTag: String {
        switch self {
        case .otaDaemons: return "[I]"
        // The rename itself is verified; that it survives a boot is not, since
        // R62.0 showed the boot reverting the live volume.
        case .obliteration, .softwareUpdateEarlyBoot: return "[I]"
        default: return "[V]"
        }
    }

    public var title: String {
        switch self {
        case .obliteration: return "Obliteration (finish-obliteration)"
        case .softwareUpdateEarlyBoot: return "Software update early-boot task (MSUEarlyBootTask)"
        case .otaDaemons: return "Over-the-air update daemons"
        case .bootLiveVolume: return "Boot the live System volume"
        }
    }

    /// Short label for the toggle. The toggle is ON when the thing named is
    /// enabled: the boot task / daemons present, or `root-live-fs=1` set.
    public var toggleLabel: String {
        switch self {
        case .obliteration: return "Obliteration enabled"
        case .softwareUpdateEarlyBoot: return "MSU early-boot task enabled"
        case .otaDaemons: return "OTA daemons enabled"
        case .bootLiveVolume: return "root-live-fs = 1"
        }
    }

    /// The boot task's / daemon set's name in launchd's configuration, or the
    /// NVRAM variable (R47.2 table, R61.4, R61.1).
    public var bootTaskName: String {
        switch self {
        case .obliteration: return "finish-obliteration"
        case .softwareUpdateEarlyBoot: return "MSUEarlyBootTask"
        case .otaDaemons: return "sucontrollerd, softwareupdated, mobileassetd"
        case .bootLiveVolume: return "root-live-fs"
        }
    }

    /// Every program the switch renames. Hardcoded in `hpdiag-research` too;
    /// these are the ONLY paths the script will rename. Empty for the NVRAM
    /// switch.
    public var programPaths: [String] {
        switch self {
        case .obliteration: return ["/usr/libexec/mobile_obliterator"]
        case .softwareUpdateEarlyBoot: return ["/usr/libexec/MSUEarlyBootTask"]
        case .otaDaemons: return [
            "/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd",
            "/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated",
            "/usr/libexec/mobileassetd",
        ]
        case .bootLiveVolume: return []
        }
    }

    /// The single program of a `.renameProgram` switch ("" otherwise).
    public var programPath: String { kind == .renameProgram ? (programPaths.first ?? "") : "" }
    /// Where the original goes when a rename switch is off.
    public var backupPath: String { programPath.isEmpty ? "" : programPath + Self.backupSuffix }
    public var backupPaths: [String] { programPaths.map { $0 + Self.backupSuffix } }

    /// The NVRAM variable of the `.nvramFlag` switch.
    public var nvramVariable: String? { self == .bootLiveVolume ? "root-live-fs" : nil }

    /// Why the change is safe, in the user's words, with the finding.
    public var explanation: String {
        switch self {
        case .obliteration:
            return "finish-obliteration is a launchd boot task that runs \(programPath) --init and reboots on exit code 89. It has no RequireRun flag, so when the program is missing launchd logs \"optional boot task not present\" and carries on (R47.1, R39.2 case 5). A partially set-up pod otherwise loops: obliterate, reboot, fail setup, repeat."
        case .softwareUpdateEarlyBoot:
            return "MSUEarlyBootTask is MobileSoftwareUpdate's early-boot task. It is a boot task with no flags at all, so a missing program is the benign branch (R47.1, R39.2 case 5). The update daemons themselves are a separate switch below, with its own evidence tag."
        case .otaDaemons:
            return "[I] Stated benign in R61.4, not yet run on a pod. On 17M61 the over-the-air update machinery is three ordinary LaunchDaemons — sucontrollerd, softwareupdated and mobileassetd — with no RequireRun, RequireSuccess or RebootOnExitCode in the signed MRM cache (R61.4). Switching them off renames all three to .nicsfix-orig in one go (all or nothing; a failed rename puts the done ones back). R39.2 recorded that launchd panics on a missing CACHED executable, which is why this stays [I] until one boot with them renamed has been watched."
        case .bootLiveVolume:
            return "The boot root is chosen as NVRAM root-live-fs != 0 -> the live System volume, else Apple's boot snapshot (R41, R61.1). root-live-fs is an ordinary persistent variable, not a one-shot: written with nvram -s it survived a cold boot (R61.1, job 624). Only -s (force sync) reaches NOR — a plain set never does (R59.0, R60) — so both the set and the delete here are force-synced and read back by value. The snapshot stays as the known-good fallback (R61.4)."
        }
    }

    /// R62.0 (2026-11-27, jobs 626/627 and 600): the BOOT reverts the live
    /// System volume — four planted files, verified across an unmount/remount,
    /// were gone after one normal boot with the volume otherwise complete.
    /// Mechanism not yet identified (R62.1). Until it is, no rename made on the
    /// live volume can be assumed to survive a boot; the controller's same-
    /// session read-back proves the write, not its persistence.
    public static let bootRevertCaveat = "R62.0: the pod's boot has been observed to REVERT the live System volume (files planted from the ramdisk were gone after one normal boot, jobs 600 and 626/627; mechanism unknown). The read-back after this change proves the write landed, not that it survives a boot — read status again after the next boot before concluding anything."

    /// What the user must know before flipping it.
    public var warning: String {
        switch self {
        case .obliteration:
            return "Research pods only. The rename lives on the live System volume: it takes effect only when the pod boots that volume (no Apple snapshot, or root-live-fs set — R41). It is undone by the exact reverse rename, and a restore replaces the volume anyway. Never substitute a file at this path (R39.1). " + Self.bootRevertCaveat
        case .softwareUpdateEarlyBoot:
            return "Research pods only. This does not block the update at the network: a 13.4.8 pod with Wi-Fi self-updated to 24K157 in 17 minutes (R47.0, R51.0). Keep the pod off Wi-Fi. Undone by the exact reverse rename; a restore replaces the volume anyway. " + Self.bootRevertCaveat
        case .otaDaemons:
            return "Research pods only, and an experiment: [I] no pod has booted with these three renamed yet. If the pod panics or loops after the rename, boot the ramdisk and turn the switch back on (the exact reverse renames); a restore replaces the volume anyway. Like the other renames it only matters when the pod boots the live volume (R41). " + Self.bootRevertCaveat
        case .bootLiveVolume:
            return "Research pods only. Refused while the live volume is sparse — a stock restore's live volume cannot boot (job 560 / job 606); one normal boot fills it. Reversible: switching it off deletes the variable (force-synced) and the pod boots its snapshot again. Keep the pod off Wi-Fi unless the experiment calls for network."
        }
    }

    /// Script mode for the direction. `enabled` is the state of the thing
    /// the switch names: boot task / daemons present (Apple's default), or
    /// `root-live-fs=1` set (NOT Apple's default).
    func mode(enabled: Bool) -> String {
        switch self {
        case .obliteration: return enabled ? "oblit-on" : "oblit-off"
        case .softwareUpdateEarlyBoot: return enabled ? "msu-on" : "msu-off"
        case .otaDaemons: return enabled ? "ota-on" : "ota-off"
        case .bootLiveVolume: return enabled ? "rootlive-on" : "rootlive-off"
        }
    }

    /// The state in this switch's own words.
    public func describe(_ state: ResearchPodStatus.SwitchState) -> String {
        switch (self, state) {
        case (.bootLiveVolume, .enabled): return "set to 1 (the pod boots its live volume)"
        case (.bootLiveVolume, .disabled): return "not set (the pod boots its snapshot)"
        case (.bootLiveVolume, .absent): return "not set"
        case (.bootLiveVolume, .inconsistent): return "set to something other than 1 — not touching it"
        case (.otaDaemons, .enabled): return "all three present (daemons enabled)"
        case (.otaDaemons, .disabled): return "all three off (renamed to .nicsfix-orig)"
        case (.otaDaemons, .absent): return "absent on the live volume (no backups either)"
        case (.otaDaemons, .inconsistent): return "mixed — not all three in the same state; not touching them"
        case (_, .enabled): return "present (boot task enabled)"
        case (_, .disabled): return "off (renamed to .nicsfix-orig)"
        case (_, .absent): return "absent on the live volume"
        case (_, .inconsistent): return "inconsistent — not touching it"
        case (_, .unknown): return "unknown — read status first"
        }
    }
}

/// What `hpdiag-research status` reports. Read-only; one mount of the System
/// volume (read-only), one `nvram` read.
public struct ResearchPodStatus: Codable, Sendable, Equatable {
    /// One program on the live System volume.
    public struct BootTask: Codable, Sendable, Equatable {
        public var path: String
        /// `file`, `symlink`, `dir`, `other` or `absent`. Only `file` is ever renamed.
        public var kind: String
        /// A regular file is at `path`.
        public var present: Bool
        public var size: Int?
        /// A regular file is at `path.nicsfix-orig` (the switch is off).
        public var renamedBackupPresent: Bool
        public var backupSize: Int?

        public init(path: String, kind: String, present: Bool, size: Int? = nil,
                    renamedBackupPresent: Bool, backupSize: Int? = nil) {
            self.path = path; self.kind = kind; self.present = present; self.size = size
            self.renamedBackupPresent = renamedBackupPresent; self.backupSize = backupSize
        }
    }

    /// The states the UI shows per switch (`ResearchPodSwitch.describe` words them).
    public enum SwitchState: String, Sendable, Equatable {
        /// The thing the switch names is enabled: program(s) at their path,
        /// or `root-live-fs=1`.
        case enabled
        /// Switched off: program(s) renamed to `.nicsfix-orig`, or the
        /// variable unset / 0 / empty.
        case disabled
        /// Neither file: nothing to rename. Benign for the boot tasks
        /// (R47.1) and expected on a sparse stock-restore live volume (job 606).
        case absent
        /// Both files, not a regular file, a mixed daemon set, or an NVRAM
        /// value this tool won't interpret: hands off.
        case inconsistent
        /// No status read yet, or the item could not be inspected.
        case unknown
    }

    public var tool: String
    public var mode: String?
    public var ok: Bool
    public var verdict: String?
    public var volume: String?
    /// The volume at the expected disk number had SystemVersion.plist, launchd
    /// and /usr/libexec. False on a sparse live volume or when BSD numbering
    /// moved (2026-11-24: disk1s1 was once the Recovery volume).
    public var looksLikeSystemVolume: Bool?
    /// Keyed by `ResearchPodSwitch` raw value, for the single-program switches.
    public var tasks: [String: BootTask]?
    /// The three OTA daemons, in `ResearchPodSwitch.otaDaemons.programPaths` order.
    public var daemons: [BootTask]?
    /// Raw `snaputil -l` lines.
    public var snapshots: [String]?
    public var appleSnapshotCount: Int?
    /// The `com.apple.os.update-<40 hex>` snapshot, when exactly one exists.
    public var bootSnapshotName: String?
    public var libexecCount: Int?
    public var launchdPresent: Bool?
    public var launchdSize: Int?
    /// 17M61's launchd job cache (`Caches/com.apple.xpc.launchd/mrm.plist`);
    /// 24K157 has `/System/Library/xpc/launchd.plist` instead (R47.0).
    public var mrmPlistPresent: Bool?
    /// `ProductBuildVersion` from the live volume's SystemVersion.plist.
    public var productBuildVersion: String?
    /// The script's own verdict on completeness (same rule as the computed
    /// property below; the pod-side one gates the writes).
    public var liveVolumeLooksCompleteReported: Bool?
    public var nvramTool: Bool?
    /// The variable exists (R57.5: presence and value are reported apart).
    public var rootLiveFSPresent: Bool?
    /// Its value when present ("1" after `rootlive-on`; may be "" or "0").
    public var rootLiveFS: String?
    public var note: String?
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case tool, mode, ok, verdict, volume, looksLikeSystemVolume, tasks, daemons, snapshots
        case appleSnapshotCount, bootSnapshotName, libexecCount, launchdPresent, launchdSize
        case mrmPlistPresent, productBuildVersion
        case liveVolumeLooksCompleteReported = "liveVolumeLooksComplete"
        case nvramTool, rootLiveFSPresent, rootLiveFS, note, error
    }

    /// Fewer `/usr/libexec` entries than this is the sparse stock-restore
    /// shape (49 in job 606); complete is 132 (17M61) or 227 (24K157).
    public static let libexecCompleteMinimum = 100
    /// `/sbin/launchd` on 17M61 (R47.0 table) — the build-identity fallback
    /// when SystemVersion.plist cannot be read.
    public static let launchdSize17M61 = 365_776

    /// The live volume can boot on its own: at least 100 `/usr/libexec`
    /// entries AND `/sbin/launchd` present. This is the condition under which
    /// pointing the boot at the live volume (`root-live-fs=1`) or deleting
    /// Apple's snapshot is survivable (job 608) rather than a brick (job 560).
    public var liveVolumeLooksComplete: Bool {
        (libexecCount ?? 0) >= Self.libexecCompleteMinimum && (launchdPresent ?? false)
    }

    /// `root-live-fs` by VALUE: nil when NVRAM was not read or the variable
    /// is absent, else the string (possibly empty).
    public var rootLiveFSValue: String? {
        guard nvramTool ?? false, rootLiveFSPresent ?? false else { return nil }
        return rootLiveFS ?? ""
    }

    /// The boot-root rule (R41, R61.1): `root-live-fs != 0` -> live volume.
    public var rootLiveFSArmed: Bool? {
        guard nvramTool ?? false else { return nil }
        guard let value = rootLiveFSValue else { return false }
        return !value.isEmpty && value != "0"
    }

    /// `true` when the pod will boot its snapshot rather than the live volume.
    /// `nil` when NVRAM could not be read.
    public var bootsFromSnapshot: Bool? {
        guard bootSnapshotName != nil else { return false }
        guard let armed = rootLiveFSArmed else { return nil }
        return !armed
    }

    /// The live volume looks like 13.4.8/17M61, the only build these writes
    /// were verified on (R47.4). Later builds seal the System volume (R41.1:
    /// SSV arrives with apfs-1677), and a rename there has not been tested.
    public var buildLooksLike17M61: Bool {
        if let build = productBuildVersion, !build.isEmpty { return build == "17M61" }
        if let size = launchdSize, size > 0 { return size == Self.launchdSize17M61 }
        return mrmPlistPresent ?? false
    }

    public func task(_ s: ResearchPodSwitch) -> BootTask? {
        switch s.kind {
        case .renameProgram: return tasks?[s.rawValue]
        case .renameProgramSet, .nvramFlag: return nil
        }
    }

    /// What the files / the variable say. A sparse stock-restore live volume
    /// fails the system-volume check but can still be inspected, so this does
    /// not gate on `looksLikeSystemVolume` — the write gate does.
    public func state(of s: ResearchPodSwitch) -> SwitchState {
        switch s.kind {
        case .renameProgram:
            guard let t = task(s) else { return .unknown }
            return Self.state(for: t)
        case .renameProgramSet:
            guard let set = daemons, set.count == s.programPaths.count,
                  Set(set.map(\.path)) == Set(s.programPaths) else { return .unknown }
            let states = Set(set.map { Self.state(for: $0) })
            guard states.count == 1, let one = states.first else { return .inconsistent }
            return one
        case .nvramFlag:
            guard let armed = rootLiveFSArmed else { return .unknown }
            if !armed { return .disabled }
            return rootLiveFSValue == "1" ? .enabled : .inconsistent
        }
    }

    static func state(for t: BootTask) -> SwitchState {
        switch (t.kind, t.renamedBackupPresent) {
        case ("file", false): return .enabled
        case ("absent", true): return .disabled
        case ("absent", false): return .absent
        default: return .inconsistent
        }
    }

    /// Decode the script's framed output.
    public static func decode(from output: String) throws -> ResearchPodStatus {
        try DiagParsers.decode(ResearchPodStatus.self, from: output)
    }
}

/// What a write mode of `hpdiag-research` reports. `ok == false` carries the
/// refusal in `error`, and means nothing was changed (or the change did not
/// verify — the message says which).
public struct ResearchPodWriteResult: Codable, Sendable, Equatable {
    /// One rename of an all-or-nothing set.
    public struct Rename: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var mvRC: Int?
        public var verified: Bool?
    }

    public var tool: String
    public var mode: String?
    public var ok: Bool
    public var verdict: String?
    /// `rename`, `rename-set`, `nvram` or `snapshot-delete`.
    public var action: String?
    public var direction: String?
    public var from: String?
    public var to: String?
    public var mvRC: Int?
    public var sourceGone: Bool?
    public var targetPresent: Bool?
    public var targetSize: Int?
    public var renames: [Rename]?
    public var rolledBack: [String]?
    public var rollbackFailed: [String]?
    public var variable: String?
    public var nvramRC: Int?
    public var readbackPresent: Bool?
    public var readback: String?
    public var snapshot: String?
    public var deleteRC: Int?
    public var snapshotGone: Bool?
    public var snapshotsAfter: [String]?
    public var umountRC: Int?
    public var verified: Bool?
    public var note: String?
    public var error: String?

    public static func decode(from output: String) throws -> ResearchPodWriteResult {
        try DiagParsers.decode(ResearchPodWriteResult.self, from: output)
    }
}

/// A status read, with the identity the pod gave up on the way.
public struct ResearchPodReport: Sendable, Equatable {
    public var status: ResearchPodStatus
    /// From the SysCfg read (nil when the chip had no serial). Writes refuse
    /// without one — rule (d): never write to a pod whose identity was not read.
    public var serial: String?
    public init(status: ResearchPodStatus, serial: String?) { self.status = status; self.serial = serial }
}

/// A completed write: what was asked, and the VALUE before and after, read
/// with two separate mounts of the volume.
public struct ResearchPodChange: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case setSwitch(ResearchPodSwitch, enabled: Bool)
        case deleteBootSnapshot(String)

        public var title: String {
            switch self {
            case .setSwitch(let s, let enabled): return (enabled ? "Switched on " : "Switched off ") + s.title
            case .deleteBootSnapshot(let name): return "Deleted boot snapshot \(name)"
            }
        }
    }
    public var action: Action
    public var serial: String?
    public var before: ResearchPodStatus
    public var result: ResearchPodWriteResult
    public var after: ResearchPodStatus

    public init(action: Action, serial: String?, before: ResearchPodStatus,
                result: ResearchPodWriteResult, after: ResearchPodStatus) {
        self.action = action; self.serial = serial; self.before = before
        self.result = result; self.after = after
    }

    /// One line: "<switch>: <before> -> <after>".
    public var summary: String {
        switch action {
        case .setSwitch(let s, _):
            return "\(s.title): \(s.describe(before.state(of: s))) -> \(s.describe(after.state(of: s)))"
        case .deleteBootSnapshot(let name):
            return "boot snapshot: \(before.bootSnapshotName ?? "none") -> \(after.bootSnapshotName ?? "none") (asked to delete \(name))"
        }
    }
}

// MARK: - Controller

/// Boots (or is handed) a pod in the SSH ramdisk, pushes `hpdiag-research`,
/// and runs its modes. Same shape as `DiagnosticsController`: an instance
/// method boots through the booter and tears down; a static variant runs on a
/// `BootedPod` someone else owns.
public final class ResearchPodController: @unchecked Sendable {
    let booter: RamdiskBooter
    /// The scripts the app carries (`hpdiag-research` must be among them, or
    /// baked into the ramdisk).
    public var scripts: [DiagScript]
    /// The writes were verified on 13.4.8/17M61 only (R47.4). Off by default:
    /// a write on a later build is refused with the reason, until someone
    /// turns this on deliberately. The UI does not expose it today.
    public var allowUnverifiedBuild = false

    public static let scriptName = "hpdiag-research"
    public static let verifiedBuilds: Set<String> = ["17M61"]

    public init(booter: RamdiskBooter, scripts: [DiagScript] = []) {
        self.booter = booter
        self.scripts = scripts
    }

    public enum Outcome<Value: Sendable>: Sendable {
        case ok(Value)
        case failed(String)
    }

    // MARK: Booting wrappers

    /// Boot the pod, run `body` on it, tear down.
    private func booted<Value: Sendable>(ecid: UInt64,
                                         onPhase: @escaping @Sendable (SysCfgPhase) -> Void,
                                         onLog: @escaping @Sendable (String) -> Void,
                                         _ body: (BootedPod) async -> Outcome<Value>) async -> Outcome<Value> {
        onPhase(.unlocking)
        let pod: BootedPod
        do {
            onPhase(.bootingRamdisk)
            pod = try await booter.boot(ecid: ecid, onLog: onLog)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer { Task { await pod.teardown() } }
        onPhase(.working)
        let outcome = await body(pod)
        onPhase(.done)
        return outcome
    }

    public func status(ecid: UInt64,
                       onPhase: @escaping @Sendable (SysCfgPhase) -> Void = { _ in },
                       onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodReport> {
        let scripts = self.scripts
        return await booted(ecid: ecid, onPhase: onPhase, onLog: onLog) { pod in
            await Self.status(on: pod, scripts: scripts, onLog: onLog)
        }
    }

    public func set(_ s: ResearchPodSwitch, enabled: Bool, ecid: UInt64,
                    onPhase: @escaping @Sendable (SysCfgPhase) -> Void = { _ in },
                    onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodChange> {
        let scripts = self.scripts
        let allow = allowUnverifiedBuild
        return await booted(ecid: ecid, onPhase: onPhase, onLog: onLog) { pod in
            await Self.set(s, enabled: enabled, on: pod, scripts: scripts, allowUnverifiedBuild: allow, onLog: onLog)
        }
    }

    public func deleteBootSnapshot(ecid: UInt64, expectedName: String,
                                   onPhase: @escaping @Sendable (SysCfgPhase) -> Void = { _ in },
                                   onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodChange> {
        let scripts = self.scripts
        let allow = allowUnverifiedBuild
        return await booted(ecid: ecid, onPhase: onPhase, onLog: onLog) { pod in
            await Self.deleteBootSnapshot(on: pod, expectedName: expectedName, scripts: scripts,
                                          allowUnverifiedBuild: allow, onLog: onLog)
        }
    }

    // MARK: On a booted pod

    /// Identify the unit through the SysCfg read. Best-effort for `status`,
    /// mandatory for a write.
    static func readSerial(_ pod: BootedPod, onLog: @escaping @Sendable (String) -> Void) async -> String? {
        do {
            let blob = try await pod.transport.readRawBlob()
            let parsed = SysCfgParser.parse(blob)
            onLog("serial \(parsed.serialNumber ?? "not found").")
            return parsed.serialNumber
        } catch {
            onLog("couldn't read SysCfg for the serial: \(error.localizedDescription)")
            return nil
        }
    }

    /// Push the scripts (never fatal — a baked-in copy may still answer).
    static func prepare(_ pod: BootedPod, scripts: [DiagScript],
                        onLog: @escaping @Sendable (String) -> Void) async -> RamdiskShell? {
        guard let shell = pod.shell else { return nil }
        if !scripts.isEmpty {
            if case .failed(_, let message) = await FullDiagnosticsController.pushDiagnosticScripts(scripts, via: shell, onLog: onLog) {
                onLog("script push failed (\(message)); relying on what the ramdisk carries.")
            }
        }
        return shell
    }

    /// Run one mode of the script and hand back its raw output.
    static func run(mode: String, via shell: RamdiskShell,
                    onLog: @escaping @Sendable (String) -> Void) async throws -> String {
        onLog("running \(scriptName) \(mode)…")
        return try await shell.run(DiagCommands.invocation("\(scriptName) \(mode)"))
    }

    static func readStatus(via shell: RamdiskShell,
                           onLog: @escaping @Sendable (String) -> Void) async -> Outcome<ResearchPodStatus> {
        let output: String
        do { output = try await run(mode: "status", via: shell, onLog: onLog) }
        catch { return .failed("couldn't run \(scriptName) status: \(error.localizedDescription)") }
        let status: ResearchPodStatus
        do { status = try ResearchPodStatus.decode(from: output) }
        catch { return .failed("couldn't read the status report: \(error.localizedDescription)") }
        if let note = status.note { onLog("status: \(note)") }
        return .ok(status)
    }

    public static func status(on pod: BootedPod, scripts: [DiagScript] = [],
                              onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodReport> {
        guard let shell = await prepare(pod, scripts: scripts, onLog: onLog) else {
            return .failed("This booter doesn't expose a shell.")
        }
        let serial = await readSerial(pod, onLog: onLog)
        switch await readStatus(via: shell, onLog: onLog) {
        case .failed(let message): return .failed(message)
        case .ok(let status):
            onLog(describe(status))
            return .ok(ResearchPodReport(status: status, serial: serial))
        }
    }

    /// One log line that says what the status means.
    static func describe(_ s: ResearchPodStatus) -> String {
        var parts: [String] = []
        parts.append("system volume: \(s.looksLikeSystemVolume == true ? "yes" : "no")")
        for sw in ResearchPodSwitch.allCases { parts.append("\(sw.bootTaskName): \(s.state(of: sw).rawValue)") }
        parts.append("snapshot: \(s.bootSnapshotName ?? "none")")
        parts.append("live complete: \(s.liveVolumeLooksComplete) (libexec \(s.libexecCount ?? 0), launchd \(s.launchdPresent == true ? "present" : "absent"))")
        if let build = s.productBuildVersion { parts.append("build \(build)") }
        if let v = s.rootLiveFSValue { parts.append("root-live-fs=\(v)") }
        if let snap = s.bootsFromSnapshot { parts.append(snap ? "boots the snapshot" : "boots the live volume") }
        return parts.joined(separator: "; ")
    }

    /// The checks every write shares, before anything is sent to the pod.
    static func writeGate(status: ResearchPodStatus, serial: String?, allowUnverifiedBuild: Bool) -> String? {
        guard serial != nil else {
            return "This pod's identity (serial) couldn't be read from SysCfg, so nothing will be written to it."
        }
        guard status.looksLikeSystemVolume ?? false else {
            return "\(status.volume ?? "The volume") doesn't look like the System volume (SystemVersion.plist, /sbin/launchd and /usr/libexec were not all there). On a stock restore the live volume is sparse and the pod boots its snapshot (job 606); boot it normally once first. Nothing was changed."
        }
        if !allowUnverifiedBuild, !status.buildLooksLike17M61 {
            let build = status.productBuildVersion ?? "unknown (launchd \(status.launchdSize ?? 0) bytes)"
            return "These writes were verified on 13.4.8 (17M61) only; this pod's live volume reports build \(build). Later builds seal the System volume (R41.1) and a rename there has not been tested. Nothing was changed."
        }
        return nil
    }

    /// Why a switch cannot be moved to `enabled` from `state`, or nil when it can.
    static func switchGate(_ s: ResearchPodSwitch, enabled: Bool, status: ResearchPodStatus) -> String? {
        let state = status.state(of: s)
        switch (enabled, state) {
        case (false, .enabled), (true, .disabled): break
        case (false, .disabled): return "\(s.title) is already off (\(s.describe(.disabled))). Nothing was changed."
        case (true, .enabled): return "\(s.title) is already on (\(s.describe(.enabled))). Nothing was changed."
        case (_, .absent):
            if s.kind == .nvramFlag { return "root-live-fs is not set. Nothing was changed." }
            return "Neither \(s.programPaths.joined(separator: ", ")) nor the .nicsfix-orig backup is on the live volume — absent is the benign branch (R47.1), but there is nothing to rename. Nothing was changed."
        case (_, .inconsistent):
            if s.kind == .nvramFlag { return "root-live-fs is set to \"\(status.rootLiveFSValue ?? "")\", which this tool won't interpret. Clear it by hand from the ramdisk. Nothing was changed." }
            return "\(s.title): \(s.describe(.inconsistent)) (\(s.programPaths.joined(separator: ", "))). Fix it by hand from the ramdisk. Nothing was changed."
        case (_, .unknown): return "Couldn't tell the state of \(s.title). Nothing was changed."
        }
        // Pointing the boot at a volume that cannot boot is job 560's brick.
        if s == .bootLiveVolume, enabled, !status.liveVolumeLooksComplete {
            return "The live volume isn't complete (\(status.libexecCount ?? 0) /usr/libexec entries, launchd \(status.launchdPresent == true ? "present" : "absent")). root-live-fs=1 would point the boot at a volume that cannot boot (job 560). Boot the pod normally once, then read status again. Nothing was changed."
        }
        return nil
    }

    public static func set(_ s: ResearchPodSwitch, enabled: Bool, on pod: BootedPod,
                           scripts: [DiagScript] = [], allowUnverifiedBuild: Bool = false,
                           onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodChange> {
        guard let shell = await prepare(pod, scripts: scripts, onLog: onLog) else {
            return .failed("This booter doesn't expose a shell.")
        }
        let serial = await readSerial(pod, onLog: onLog)

        // Before: a fresh read, never a cached one.
        let before: ResearchPodStatus
        switch await readStatus(via: shell, onLog: onLog) {
        case .failed(let message): return .failed(message)
        case .ok(let status): before = status
        }
        onLog("before: " + describe(before))
        if let refusal = writeGate(status: before, serial: serial, allowUnverifiedBuild: allowUnverifiedBuild) {
            return .failed(refusal)
        }
        if let refusal = switchGate(s, enabled: enabled, status: before) {
            return .failed(refusal)
        }

        // The write.
        let mode = s.mode(enabled: enabled)
        let output: String
        do { output = try await run(mode: mode, via: shell, onLog: onLog) }
        catch { return .failed("couldn't run \(scriptName) \(mode): \(error.localizedDescription). Read status again before trusting the pod's state.") }
        let result: ResearchPodWriteResult
        do { result = try ResearchPodWriteResult.decode(from: output) }
        catch { return .failed("couldn't read the result of \(mode): \(error.localizedDescription). Read status again before trusting the pod's state.") }
        if let note = result.note { onLog("\(mode): \(note)") }
        guard result.ok else {
            var message = result.error ?? "\(mode) was refused by the pod-side script."
            if let rolled = result.rolledBack, !rolled.isEmpty { message += " Rolled back: \(rolled.joined(separator: ", "))." }
            if let failed = result.rollbackFailed, !failed.isEmpty { message += " ROLLBACK FAILED for: \(failed.joined(separator: ", ")) — fix by hand before booting." }
            return .failed(message)
        }
        switch s.kind {
        case .renameProgram:
            onLog("\(mode): \(result.from ?? "?") -> \(result.to ?? "?"), umount rc \(result.umountRC.map(String.init) ?? "?").")
        case .renameProgramSet:
            onLog("\(mode): \(result.renames?.count ?? 0) renames verified, umount rc \(result.umountRC.map(String.init) ?? "?").")
        case .nvramFlag:
            onLog("\(mode): nvram rc \(result.nvramRC.map(String.init) ?? "?"), read back \(result.readbackPresent == true ? "\"\(result.readback ?? "")\"" : "not set").")
        }

        // After: a second read, the VALUE check that survives the umount (R56.0).
        let after: ResearchPodStatus
        switch await readStatus(via: shell, onLog: onLog) {
        case .failed(let message): return .failed("\(mode) reported success but the follow-up status read failed: \(message)")
        case .ok(let status): after = status
        }
        onLog("after: " + describe(after))
        let wanted: ResearchPodStatus.SwitchState = enabled ? .enabled : .disabled
        guard after.state(of: s) == wanted else {
            return .failed("\(mode) ran, but the follow-up read shows \(s.title) as \(s.describe(after.state(of: s))), not \(s.describe(wanted)). Don't boot the pod until this is understood.")
        }
        return .ok(ResearchPodChange(action: .setSwitch(s, enabled: enabled), serial: serial,
                                     before: before, result: result, after: after))
    }

    /// `com.apple.os.update-<40 hex>` and nothing else gets spliced into a command.
    public static func isValidSnapshotName(_ name: String) -> Bool {
        name.range(of: "^com\\.apple\\.os\\.update-[0-9A-Fa-f]{40}$", options: .regularExpression) != nil
    }

    public static func deleteBootSnapshot(on pod: BootedPod, expectedName: String,
                                          scripts: [DiagScript] = [], allowUnverifiedBuild: Bool = false,
                                          onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome<ResearchPodChange> {
        guard isValidSnapshotName(expectedName) else {
            return .failed("\"\(expectedName)\" is not a com.apple.os.update-<40 hex> snapshot name. Nothing was changed.")
        }
        guard let shell = await prepare(pod, scripts: scripts, onLog: onLog) else {
            return .failed("This booter doesn't expose a shell.")
        }
        let serial = await readSerial(pod, onLog: onLog)

        let before: ResearchPodStatus
        switch await readStatus(via: shell, onLog: onLog) {
        case .failed(let message): return .failed(message)
        case .ok(let status): before = status
        }
        onLog("before: " + describe(before))
        if let refusal = writeGate(status: before, serial: serial, allowUnverifiedBuild: allowUnverifiedBuild) {
            return .failed(refusal)
        }
        guard let current = before.bootSnapshotName else {
            return .failed("There is no com.apple.os.update-* snapshot on this pod (\(before.appleSnapshotCount ?? 0) found). Nothing was changed.")
        }
        guard before.appleSnapshotCount == 1 else {
            return .failed("Expected exactly one com.apple.os.update-* snapshot, found \(before.appleSnapshotCount ?? 0). Nothing was changed.")
        }
        guard current == expectedName else {
            return .failed("The snapshot on this pod is \(current), not the one shown (\(expectedName)) — a different pod, or the state changed. Read status again. Nothing was changed.")
        }
        guard before.liveVolumeLooksComplete else {
            return .failed("The live volume isn't complete (\(before.libexecCount ?? 0) /usr/libexec entries, launchd \(before.launchdPresent == true ? "present" : "absent")). With the snapshot gone nothing would boot (job 560 vs job 608). Boot the pod normally once, then read status again. Nothing was changed.")
        }

        let mode = "snapshot-delete \(expectedName)"
        let output: String
        do { output = try await run(mode: mode, via: shell, onLog: onLog) }
        catch { return .failed("couldn't run \(scriptName) snapshot-delete: \(error.localizedDescription). Read status again before trusting the pod's state.") }
        let result: ResearchPodWriteResult
        do { result = try ResearchPodWriteResult.decode(from: output) }
        catch { return .failed("couldn't read the result of snapshot-delete: \(error.localizedDescription). Read status again before trusting the pod's state.") }
        if let note = result.note { onLog("snapshot-delete: \(note)") }
        guard result.ok else {
            return .failed(result.error ?? "snapshot-delete was refused by the pod-side script.")
        }
        onLog("snapshot-delete: \(result.snapshot ?? expectedName) gone: \(result.snapshotGone.map(String.init) ?? "?"), umount rc \(result.umountRC.map(String.init) ?? "?").")

        let after: ResearchPodStatus
        switch await readStatus(via: shell, onLog: onLog) {
        case .failed(let message): return .failed("the delete reported success but the follow-up status read failed: \(message)")
        case .ok(let status): after = status
        }
        onLog("after: " + describe(after))
        guard after.bootSnapshotName != expectedName else {
            return .failed("snapshot-delete ran, but \(expectedName) is still listed on the follow-up read. Don't boot the pod until this is understood.")
        }
        guard after.liveVolumeLooksComplete else {
            return .failed("The snapshot is gone but the live volume no longer looks complete (\(after.libexecCount ?? 0) entries, launchd \(after.launchdPresent == true ? "present" : "absent")). Do NOT boot this pod; restore it.")
        }
        return .ok(ResearchPodChange(action: .deleteBootSnapshot(expectedName), serial: serial,
                                     before: before, result: result, after: after))
    }
}

// MARK: - The "let it update" experiment, as data

/// The protocol for testing R51.0's hypothesis on a SECOND unit, rendered by
/// the app as a checklist. This is an EXPERIMENT, not a repair: the evidence
/// tag is [U] (hypothesis) until a clean run confirms it.
///
/// Two stages. Stage 1 changes ONE non-destructive thing: NVRAM
/// `root-live-fs=1` (force-synced), so the pod boots its complete live volume
/// while Apple's snapshot stays as the fallback (R61.1, R61.4). Stage 2 — only
/// if stage 1 was null — deletes the snapshot, which is what job 608 did.
public struct LetItUpdatePlan: Sendable {
    public struct Step: Identifiable, Sendable, Equatable {
        public let id: Int
        public let title: String
        public let detail: String
        /// What to watch, and where.
        public let observable: String?
        /// When to stop and restore instead of carrying on.
        public let stopIf: String?
        public init(id: Int, title: String, detail: String, observable: String? = nil, stopIf: String? = nil) {
            self.id = id; self.title = title; self.detail = detail; self.observable = observable; self.stopIf = stopIf
        }
    }

    /// Evidence tag from the backlog's scheme: [U] = hypothesis.
    public static let evidenceTag = "[U]"
    public static let isHypothesis = true
    public static let title = "Let it update (experiment)"
    public static let citation = "R51.0 (hypothesis), R47.0 (the observed 17-minute OTA), R61.1/R61.4 (root-live-fs is persistent with -s; the snapshot can stay), jobs 606 / 608 / 614 / 624"

    public static let hypothesis = "A 13.4.8 (17M61) pod updates itself once it boots its complete live System volume instead of Apple's sealed snapshot. The bench pod self-updated to 24K157 — the first 13.x self-update seen since OS 17 — but it had BOTH changes at the time (job 608 deleted the snapshot, job 614 armed root-live-fs=1), so either could be the cause. Untested in isolation; run it on a second unit with ONE variable at a time."

    /// Why stage 1 is the non-destructive live boot, not the delete.
    public static let whyLiveBootFirst = "root-live-fs is an ordinary persistent NVRAM variable (R61.1: written with -s it survived a cold boot, job 624), and root-live-fs != 0 already selects the live volume (R41, R61.4) — so the pod can be made to boot live WITHOUT deleting the snapshot, keeping it as the known-good fallback and the change reversible. The bench pod's OTA (R47.0) came after both job 608's snapshot delete and job 614's -s root-live-fs=1; the live-boot variable is cheaper and reversible, so it goes first."

    /// Stage 1, from restore to readout, in order. The one variable is step 4.
    public static let steps: [Step] = [
        Step(id: 1, title: "Restore 13.4.8 (17M61) on a second unit",
             detail: "Firmware -> Build your own, the 17M61 recipe (check the donor is b238a, not the Apple TV j42d IPSW). No setup, no Wi-Fi, no plants, no NVRAM changes, nothing else.",
             observable: "Restore finishes; the pod reaches the setup screen or boots to the light ring."),
        Step(id: 2, title: "Boot it normally once, off Wi-Fi",
             detail: "On a stock restore the live volume is sparse (49 /usr/libexec entries) and the snapshot is the system (job 606). One normal boot repopulated the live volume to 132 entries (job 607). Do not complete setup.",
             observable: "Status afterwards: live volume complete = yes, snapshot present = yes, launchd present, root-live-fs not set.",
             stopIf: "Status still shows the live volume sparse: a live boot would have nothing to boot (job 560)."),
        Step(id: 3, title: "Read status and note the snapshot name and the build",
             detail: "Read status from DFU. Expect build 17M61, exactly one com.apple.os.update-* snapshot, libexec >= 100, launchd present, root-live-fs not set. Also read the NVRAM ota-* values as the baseline (TEST-PLAN hpr-nvram-ota.sh).",
             observable: "bootSnapshotName = com.apple.os.update-<40 hex>; liveVolumeLooksComplete = true; productBuildVersion = 17M61."),
        Step(id: 4, title: "Arm root-live-fs=1 with -s — the only variable (stage 1)",
             detail: "Switch \"Boot the live System volume\" on. The script checks the live volume is complete (read-only mount, then released), runs nvram -s root-live-fs=1 (FORCESYNCNOW — the only form that reaches NOR, R59.0/R60) and reads it back by value. The snapshot stays as the fallback. No rename, no delete, no other NVRAM write.",
             observable: "After-status: root-live-fs = 1, snapshot still present, live volume still complete, \"boots from: the live volume\".",
             stopIf: "The read-back is not \"1\": stop; nothing else is worth doing until NVRAM persistence on this unit is understood."),
        Step(id: 5, title: "Cold boot, right-side up, give it network and uptime",
             detail: "Unplug, pod right-side up, plug in. Join Wi-Fi via setup (or a known network) and leave it alone. Nothing else changes.",
             observable: "Device Log: boot marker present (SoundBoard bootargs / iBoot version), MobileSoftwareUpdate activity, revert_to_snapshot / handle_snapshot_mount lines. NANDInfo boot count goes up on each reboot.",
             stopIf: "No boot at all within 3 minutes: back to DFU, switch root-live-fs off (the pod boots its snapshot again) and record a negative for the live boot."),
        Step(id: 6, title: "Expected outcome: 17M61 -> 24K157 within about 20 minutes",
             detail: "The bench pod did it in 17 minutes of uptime with network (R47.0). Allow 30 before calling it a null.",
             observable: "Device Log shows the OTA download / apply and a self-reboot; NANDInfo boot count +1 or +2."),
        Step(id: 7, title: "Tell success from failure",
             detail: "Back in DFU, read status and NVRAM. Success = NVRAM ota-result success, ota-os-version 24K157, build 24K157 on the live volume (227 /usr/libexec entries, launchd 588,512 bytes, a new com.apple.os.update-* snapshot). Null = still 17M61 after 30 minutes with network — go to stage 2. Brick = no boot (switch root-live-fs off from the ramdisk, or restore; nothing here is irreversible).",
             observable: "ota-result, ota-os-version, ota-original-os-version (17M61), productBuildVersion, launchd size.",
             stopIf: "The pod does not boot at all: switch root-live-fs off, or back to DFU and restore 17M61."),
    ]

    public static let secondStageTitle = "Stage 2 — only if stage 1 was null: delete Apple's snapshot"
    /// The destructive variant, kept separate. Reproduces job 608's state.
    public static let secondStage: [Step] = [
        Step(id: 1, title: "Confirm stage 1 was null and the pod is back in DFU",
             detail: "Status: still 17M61, root-live-fs = 1, the same snapshot name, live volume complete. If stage 1 updated the pod, stage 2 is not needed — the live boot alone was the cause.",
             observable: "productBuildVersion 17M61, ota-* unchanged from the baseline."),
        Step(id: 2, title: "Delete the snapshot (the Delete button in this section)",
             detail: "With root-live-fs still armed, this reproduces the bench pod's state before its OTA (jobs 608 + 614). The script re-checks the exact name, that it is the only Apple snapshot and that the live volume is complete, then snaputil -d <name>, lists again, sync; umount. Not reversible except by a restore.",
             observable: "After-status: snapshot = none, live volume still complete.",
             stopIf: "After-status shows the live volume incomplete: do NOT boot; restore."),
        Step(id: 3, title: "Cold boot with network and uptime, same observables as stage 1",
             detail: "Same 30-minute window, same Device Log / NANDInfo / NVRAM readout. If this updates and stage 1 did not, the delete (with live boot) was needed. To separate the delete from the live boot entirely, a third unit (or a re-restore) with root-live-fs cleared and only the delete is the clean follow-up.",
             observable: "ota-result success + build 24K157 = success; still 17M61 = the hypothesis is wrong for this unit.",
             stopIf: "The pod does not boot: back to DFU and restore 17M61 — the experiment is over for this unit."),
    ]

    public static let expectedOutcome = "17M61 -> 24K157 within ~20 minutes of uptime with network (R47.0: 17 minutes)."
    public static let successCriteria = [
        "NVRAM ota-result = success and ota-outcome = success",
        "NVRAM ota-os-version = 24K157 (ota-original-os-version stays 17M61)",
        "Live volume build 24K157: 227 /usr/libexec entries, /sbin/launchd 588,512 bytes, exclaves present",
        "A new com.apple.os.update-* snapshot exists (MSU sealed its own)",
    ]
    public static let stopConditions = [
        "Live volume not complete before arming root-live-fs or deleting the snapshot (sparse: fewer than 100 /usr/libexec entries or no launchd) — do neither",
        "root-live-fs read-back after the set is not \"1\" — stop; NVRAM persistence on this unit is not understood",
        "After the delete the live volume looks incomplete — do not boot; restore",
        "The pod does not boot after a change — stage 1: switch root-live-fs off from the ramdisk; stage 2: restore 17M61",
        "Any other variable crept in (a rename, a plant, boot-args, another NVRAM write) — the result does not count",
    ]
    /// What the experiment does NOT establish, so the app never calls it a repair.
    public static let caveat = "A single success on one unit confirms the mechanism exists, not that it is a repair. The bench observation was confounded: research plants, repeated obliteration, and both the snapshot delete and root-live-fs=1 were in place (R51.0, R61.4). R62.0 adds that the boot reverts the live volume (mechanism unknown), so what \"boots live\" actually means on this build is itself open. Until a clean run on a second unit succeeds with one variable, this stays an experiment."
}
