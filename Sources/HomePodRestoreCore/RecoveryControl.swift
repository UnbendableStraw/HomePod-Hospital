import Foundation

// MARK: - Recovery-mode parking and hands-free exits
//
// Two things the bench learned in jobs 513/514 and the 2026-11-24 "workflow
// win" (research log FINDINGS-2026-11-23.md, L2992), turned into reusable
// operations so nobody has to touch the pod:
//
//   1. A pod in ROM DFU can be brought to a NORMAL boot with no hands on it:
//      gaster pwn → gaster reset → irecovery -f iBSS → iBEC (the pod is now in
//      recovery, 0x1281) → `irecovery -c reboot`. Job 514: recovery ~10 s after
//      iBEC, AudioAccessory 0x12B0 on USB 45 s after the reboot command.
//   2. NVRAM `auto-boot=false` holds a pod in recovery mode, where it is fully
//      USB-controllable with irecovery; `setenv auto-boot true` + `saveenv` +
//      `reset` lets it boot normally again (the workflow win; the control test
//      that night did exactly that from iBoot and the pod booted audioOS).
//
// Facts this code is built on, with where they come from:
//   - The ramdisk's own `reboot` does NOT reset the SoC on this pod (job 513:
//     the ramdisk kernel stayed up with USB down; mode "none" at +100 s). The
//     pod was in ROM DFU when job 514 started 11 minutes later. So "park"
//     from the ramdisk is: set the variable, reboot, and expect to see the pod
//     in DFU (or nothing) first — then the hands-free reboot, or a power cycle
//     right-side up, lets iBoot read auto-boot=false and stay in recovery.
//     That last link is [I] inferred (513/514 + the workflow-win entry; the
//     entry does not pin whether auto-boot=false was written from the ramdisk
//     or from iBoot), and the log line says so.
//   - `nvram` writes on the ramdisk need `-s` (FORCESYNCNOW); a plain set may
//     never reach NOR (R56.4). `nvram -c` deletes every variable — never.
//   - A presence check tests the VALUE, not the name (R57.5): `nvram auto-boot`
//     prints `auto-boot<TAB>false`, and `auto-boot<TAB>` (empty) is a failure.
//   - gaster only works in the boot ROM's DFU; a boot loader's DFU looks the
//     same on USB but has no SRTG in its banner (`IBootSerial.isBootROM`), and
//     gaster hangs there. The hands-free reboot refuses to start on one.
//   - A send after pwn without `gaster reset` is silently ignored (job 451,
//     backlog item 18): the step order below is data, and a test pins it.
//   - Orientation: right-side up to boot the ramdisk; upside down at power-up
//     = ROM DFU in ~5 s; a Kasa cycle with the pod upside down gives ROM DFU
//     (research "unattended", 2026-11-26 05:10).

/// What `irecovery -q` said about the pod on USB.
public struct IRecoveryState: Sendable, Equatable {
    public enum Mode: String, Sendable, Equatable {
        /// `MODE: DFU` — the boot ROM's or a boot loader's DFU (see `isBootROM`).
        case dfu
        /// `MODE: Recovery` — iBoot/iBEC, product id 0x1281.
        case recovery
        /// irecovery found no device (a booted pod is not an irecovery device).
        case none
        /// Some other MODE value (WTF, Port DFU…), kept in `modeText`.
        case other
    }

    public var mode: Mode
    public var modeText: String?
    public var cpid: UInt32?
    public var ecid: UInt64?
    /// Boot ROM name, e.g. `iBoot-1704.10`; only the boot ROM prints it.
    public var srtg: String?
    public var ibfl: UInt32?
    public var nonce: String?
    /// `checkm8` once gaster has pwned the boot ROM.
    public var pwnd: String?
    /// Every `KEY: VALUE` line, keys upper-cased; `N/A` values are left out.
    public var fields: [String: String]
    public var raw: String

    public init(mode: Mode, modeText: String? = nil, cpid: UInt32? = nil, ecid: UInt64? = nil, srtg: String? = nil,
                ibfl: UInt32? = nil, nonce: String? = nil, pwnd: String? = nil, fields: [String: String] = [:], raw: String = "") {
        self.mode = mode; self.modeText = modeText; self.cpid = cpid; self.ecid = ecid; self.srtg = srtg
        self.ibfl = ibfl; self.nonce = nonce; self.pwnd = pwnd; self.fields = fields; self.raw = raw
    }

    /// No device answered.
    public static let none = IRecoveryState(mode: .none)

    /// The chip's own DFU (SRTG present), where gaster works. An iBoot DFU
    /// has the same product id but no SRTG (R "15:47"; `ConnectedDevice.isBootLoaderDFU`).
    public var isBootROM: Bool { srtg != nil }
    public var isPwned: Bool { pwnd != nil }
    public var ecidString: String? { ecid.map { String(format: "0x%016llX", $0) } }

    /// Parse `irecovery -q` output. A non-zero exit, or output without a
    /// `MODE:` line, means no device.
    public static func parse(_ output: String, exitCode: Int32 = 0) -> IRecoveryState {
        var fields: [String: String] = [:]
        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            guard !key.isEmpty, !key.contains(" ") else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
            if value.isEmpty || value == "N/A" { continue }
            fields[key] = value
        }
        guard exitCode == 0, let modeText = fields["MODE"] else {
            return IRecoveryState(mode: .none, fields: fields, raw: output)
        }
        let mode: Mode
        switch modeText.lowercased() {
        case "dfu": mode = .dfu
        case "recovery": mode = .recovery
        default: mode = .other
        }
        func hex32(_ key: String) -> UInt32? {
            fields[key].flatMap { UInt32($0.hasPrefix("0x") ? String($0.dropFirst(2)) : $0, radix: 16) }
        }
        let ecid = fields["ECID"].flatMap { UInt64($0.hasPrefix("0x") ? String($0.dropFirst(2)) : $0, radix: 16) }
        return IRecoveryState(mode: mode, modeText: modeText, cpid: hex32("CPID"), ecid: ecid, srtg: fields["SRTG"],
                              ibfl: hex32("IBFL"), nonce: fields["NONC"], pwnd: fields["PWND"], fields: fields, raw: output)
    }

    /// One line for logs: `recovery (ECID …60A6)`, `DFU, boot ROM iBoot-1704.10, pwned`.
    public var summary: String {
        switch mode {
        case .none: return "no device"
        case .other: return modeText ?? "unknown mode"
        case .dfu:
            var s = isBootROM ? "DFU (boot ROM \(srtg ?? ""))" : "DFU (a boot loader's, no SRTG)"
            if isPwned { s += ", pwned" }
            return s
        case .recovery:
            return "recovery mode" + (ecid.map { " (ECID …" + String(format: "%016llX", $0).suffix(6) + ")" } ?? "")
        }
    }
}

public enum RecoveryControlError: Error, LocalizedError, Equatable {
    case notInRecovery(String)
    case notInBootROMDFU(String)
    case noRamdiskLayout
    case missingBootFile(String)
    case stepFailed(String)
    case recoveryNotReached(String)
    case stillInRecovery(Int)
    case nvramNotSet(name: String, expected: String, got: String?)

    public var errorDescription: String? {
        switch self {
        case .notInRecovery(let seen):
            return "The HomePod isn't in recovery mode (irecovery sees: \(seen)). Leave recovery only applies to a pod iBoot is holding in recovery."
        case .notInBootROMDFU(let seen):
            return "No HomePod in the boot ROM's DFU (irecovery sees: \(seen)). This needs ROM DFU: with power and USB connected, turn the pod upside down and re-plug power (ROM DFU in about 5 s), then turn it right-side up. A boot loader's DFU (no SRTG) won't do — gaster hangs there."
        case .noRamdiskLayout:
            return "No built SSH ramdisk (SSHRD_Script/sshramdisk with iBSS.img4 and iBEC.img4) was found. The hands-free reboot needs those two files to get the pod from DFU into recovery."
        case .missingBootFile(let path):
            return "Missing \(path). Rebuild the SSH ramdisk (SSHRD create step)."
        case .stepFailed(let what):
            return what
        case .recoveryNotReached(let seen):
            return "After sending iBSS and iBEC the HomePod didn't come up in recovery mode (irecovery sees: \(seen)). Power-cycle it upside down for ROM DFU and try again."
        case .stillInRecovery(let seconds):
            return "The HomePod is still in recovery mode \(seconds) s after reset. Its NVRAM may still say auto-boot=false — try once more, or check with `irecovery -c \"printenv auto-boot\"`."
        case .nvramNotSet(let name, let expected, let got):
            return "NVRAM \(name) did not take: expected \"\(expected)\", read back \(got.map { "\"\($0)\"" } ?? "nothing"). The pod was NOT rebooted."
        }
    }
}

public struct RecoveryControl: Sendable {
    public struct Config: Sendable {
        public var gaster: URL
        public var irecovery: URL
        /// Where iBSS.img4 / iBEC.img4 come from (the built SSH ramdisk set).
        /// Only the hands-free reboot needs it.
        public var layout: SSHRDLayout?
        /// Bounded wait for a pod in ROM DFU before pwning.
        public var dfuWaitSeconds: Int
        /// Bounded wait for recovery to appear after iBEC, and for a pod to
        /// leave recovery after `reset`.
        public var recoveryWaitSeconds: Int

        public init(gaster: URL, irecovery: URL, layout: SSHRDLayout? = nil,
                    dfuWaitSeconds: Int = 60, recoveryWaitSeconds: Int = 30) {
            self.gaster = gaster; self.irecovery = irecovery; self.layout = layout
            self.dfuWaitSeconds = dfuWaitSeconds; self.recoveryWaitSeconds = recoveryWaitSeconds
        }
    }

    public let config: Config
    public init(config: Config) { self.config = config }

    // MARK: Facts for the UI

    /// Shown next to the buttons. Every sentence is a measured fact (backlog
    /// item 6, research "unattended" and 2026-11-26 05:10).
    public static let orientationNote =
        "Orientation matters: the HomePod must be RIGHT-SIDE UP to boot the ramdisk or audioOS. " +
        "Upside down when power arrives = the boot ROM's DFU in about 5 seconds (a smart-plug power cycle with the pod upside down does the same). " +
        "Left upside down, a ramdisk boot falls back to DFU and never answers on SSH."

    /// What "park" really does on this pod, in one paragraph for the UI.
    public static let parkNote =
        "Park writes auto-boot=false to NVRAM (nvram -s, read back by value) and reboots. " +
        "The ramdisk's reboot does not reset the chip on this pod (job 513): expect the pod to drop off USB and show up in DFU, not in recovery. " +
        "From DFU, Reboot to audioOS (hands-free) — or a power cycle right-side up — lets iBoot read auto-boot=false and stay in recovery, where Leave recovery undoes it. " +
        "That last step is inferred from jobs 513/514 and the Nov-24 workflow note, not yet measured as one chain."

    /// USB product ids of a booted audioOS (R46.2/R46.3). The SSH ramdisk is
    /// also 0x12B0; the OS's serial is a 40-hex UDID, the ramdisk's a build date.
    public static let audioOSProductIDs: [Int] = [0x12AC, 0x12B0]

    /// A booted audioOS presents its UDID (40 hex digits) as the USB serial.
    public static func isAudioOSSerial(_ serial: String) -> Bool {
        serial.count == 40 && serial.allSatisfy { $0.isHexDigit }
    }

    // MARK: Plans (data, so tests can pin the order)

    public enum StepKind: Sendable, Equatable {
        case gaster([String])
        case irecovery([String])
        /// Poll `irecovery -q` until the pod is in this mode (bounded).
        case expect(IRecoveryState.Mode)
    }

    public struct Step: Sendable, Equatable {
        public var kind: StepKind
        public var label: String
        public var pauseAfterSeconds: Double
        /// A non-zero exit is logged but does not stop the plan (used for
        /// commands that make the device go away, like `reset` and `reboot`).
        public var tolerateFailure: Bool

        public init(_ kind: StepKind, _ label: String, pause: Double = 0, tolerateFailure: Bool = false) {
            self.kind = kind; self.label = label; self.pauseAfterSeconds = pause; self.tolerateFailure = tolerateFailure
        }
    }

    /// Job 514, step for step: pwn → reset → iBSS (3 s) → iBEC (5 s) →
    /// confirm recovery → reboot. No send before the reset (job 451).
    public static func handsFreeRebootPlan(iBSS: URL, iBEC: URL) -> [Step] {
        [
            Step(.gaster(["pwn"]), "gaster pwn (checkm8)"),
            Step(.gaster(["reset"]), "gaster reset", pause: 2, tolerateFailure: true),
            Step(.irecovery(["-f", iBSS.path]), "sending iBSS", pause: 3),
            Step(.irecovery(["-f", iBEC.path]), "sending iBEC", pause: 5),
            Step(.expect(.recovery), "waiting for recovery mode (0x1281)"),
            Step(.irecovery(["-c", "reboot"]), "irecovery -c reboot (iBoot reboots the SoC into a normal boot)", tolerateFailure: true),
        ]
    }

    /// The workflow win: `setenv auto-boot true` → `saveenv` → `reset`.
    public static let leaveRecoveryPlan: [Step] = [
        Step(.irecovery(["-c", "setenv auto-boot true"]), "setenv auto-boot true"),
        Step(.irecovery(["-c", "saveenv"]), "saveenv (iBoot writes NVRAM to NOR)"),
        Step(.irecovery(["-c", "reset"]), "reset", tolerateFailure: true),
    ]

    // MARK: Pod-side commands (ramdisk)

    static let podPath = "PATH=\(DiagCommands.basePath); export PATH; "

    /// `nvram -s name=value`: `-s` selects FORCESYNCNOW, the only form proven
    /// to reach NOR (R56.4).
    public static func nvramSetCommand(_ name: String, _ value: String) -> String {
        podPath + "nvram -s \(name)=\(value)"
    }
    /// `nvram name` prints `name<TAB>value`.
    public static func nvramReadCommand(_ name: String) -> String {
        podPath + "nvram \(name) 2>&1"
    }
    /// The proven reboot line from route2/reboot.sh (job 513): detached so the
    /// SSH session ends cleanly before the kernel goes down.
    public static let rebootCommand = podPath + "(sleep 1; reboot || /sbin/reboot || halt) >/dev/null 2>&1 & echo rebooting"

    /// The VALUE printed for `name` by `nvram name` (R57.5: a line that only
    /// has the name is an empty value, returned as "", not as "set"). nil when
    /// the variable isn't in the output at all.
    public static func nvramValue(in output: String, name: String) -> String? {
        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(name) else { continue }
            let rest = line.dropFirst(name.count)
            // The name must end here: `auto-boot` must not match `auto-boot-x`.
            guard rest.isEmpty || rest.first == "\t" || rest.first == " " || rest.first == "=" else { continue }
            return rest.drop { $0 == "\t" || $0 == " " || $0 == "=" }.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// True only when `name` reads back as exactly `expected`.
    public static func nvramHasValue(_ output: String, name: String, expected: String) -> Bool {
        nvramValue(in: output, name: name) == expected
    }

    // MARK: Operations

    /// What irecovery sees right now. Never throws: no device = `.none`.
    public func queryMode(onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> IRecoveryState {
        guard let r = try? await ProcessRunner(executable: config.irecovery, arguments: ["-q"],
                                               environment: ToolEnvironment.standard).run(onLine: { _ in }) else {
            return .none
        }
        return IRecoveryState.parse(r.output, exitCode: r.exitCode)
    }

    /// Pod held in recovery by auto-boot=false: tell iBoot to boot normally
    /// again, then watch it leave. Returns the last state seen (usually `.none`
    /// while audioOS boots; the app watches USB for AudioAccessory after that).
    @discardableResult
    public func leaveRecovery(onLog: @escaping @Sendable (String) -> Void = { _ in }) async throws -> IRecoveryState {
        try await UnlockCoordinator.shared.run {
            let state = await queryMode()
            onLog("irecovery sees: \(state.summary).")
            guard state.mode == .recovery else { throw RecoveryControlError.notInRecovery(state.summary) }
            try await runPlan(Self.leaveRecoveryPlan, onLog: onLog)
            onLog("waiting for the HomePod to leave recovery mode…")
            for second in 1...max(1, config.recoveryWaitSeconds) {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let now = await queryMode()
                if now.mode != .recovery {
                    onLog("left recovery after \(second) s (irecovery sees: \(now.summary)). audioOS should enumerate as AudioAccessory within about 60 s.")
                    return now
                }
            }
            throw RecoveryControlError.stillInRecovery(config.recoveryWaitSeconds)
        }
    }

    /// Pod in ROM DFU: bring it to a normal boot with no hands on it (job
    /// 514). Returns once `irecovery -c reboot` has gone out; the caller
    /// watches USB for AudioAccessory 0x12AC/0x12B0 (~45–60 s). If NVRAM says
    /// auto-boot=false the same sequence ends in recovery instead — which is
    /// the point of "park".
    public func rebootFromDFUHandsFree(onLog: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard let layout = config.layout else { throw RecoveryControlError.noRamdiskLayout }
        let iBSS = layout.img4("iBSS.img4"), iBEC = layout.img4("iBEC.img4")
        for f in [iBSS, iBEC] where !FileManager.default.fileExists(atPath: f.path) {
            throw RecoveryControlError.missingBootFile(f.path)
        }
        try await UnlockCoordinator.shared.run {
            onLog("waiting for the HomePod in the boot ROM's DFU…")
            var seen = IRecoveryState.none
            var ready = false
            for _ in 0..<max(1, config.dfuWaitSeconds) {
                seen = await queryMode()
                if seen.mode == .dfu {
                    if seen.isBootROM { ready = true; break }
                    // A boot loader's DFU never turns into ROM DFU by itself.
                    throw RecoveryControlError.notInBootROMDFU(seen.summary)
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard ready else { throw RecoveryControlError.notInBootROMDFU(seen.summary) }
            onLog("irecovery sees: \(seen.summary)\(seen.ecidString.map { ", ECID " + $0 } ?? "").")
            try await runPlan(Self.handsFreeRebootPlan(iBSS: iBSS, iBEC: iBEC), onLog: onLog)
            onLog("reboot sent. The HomePod should show up as AudioAccessory (0x12AC/0x12B0) within about 60 s (job 514: 45 s) — unless NVRAM auto-boot=false holds it in recovery.")
        }
    }

    /// Pod booted into the ramdisk: write auto-boot=false (nvram -s), prove it
    /// by value, reboot. See `parkNote` for what happens next.
    public func parkInRecovery(shell: RamdiskShell, onLog: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await setNVRAM(name: "auto-boot", value: "false", shell: shell, onLog: onLog)
        onLog("rebooting the pod. [I] What follows is inferred from jobs 513/514 and the 2026-11-24 workflow note (which does not say which side wrote auto-boot=false): the ramdisk's reboot does not reset the chip, so expect DFU (or nothing on USB) first; then Reboot to audioOS (hands-free), or a power cycle right-side up, should land in recovery and stay there.")
        _ = try? await shell.run(Self.rebootCommand)
        onLog("reboot issued. Watch the device list: DFU first; recovery after the hands-free reboot or a right-side-up power cycle.")
    }

    /// Pod booted into the ramdisk: auto-boot=true again, proven by value.
    /// Does not reboot — the pod stays in the ramdisk.
    public func unparkFromRamdisk(shell: RamdiskShell, onLog: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await setNVRAM(name: "auto-boot", value: "true", shell: shell, onLog: onLog)
        onLog("auto-boot=true is in NVRAM; the pod will boot normally at its next reset.")
    }

    // MARK: Internals

    func setNVRAM(name: String, value: String, shell: RamdiskShell, onLog: @escaping @Sendable (String) -> Void) async throws {
        onLog("nvram -s \(name)=\(value) (FORCESYNCNOW, R56.4)…")
        do { _ = try await shell.run(Self.nvramSetCommand(name, value)) }
        catch { throw RecoveryControlError.stepFailed("nvram -s \(name)=\(value) failed on the pod: \(error.localizedDescription)") }
        let back = (try? await shell.run(Self.nvramReadCommand(name))) ?? ""
        let got = Self.nvramValue(in: back, name: name)
        guard got == value else { throw RecoveryControlError.nvramNotSet(name: name, expected: value, got: got) }
        onLog("read back by value (R57.5): \(name) = \(value).")
    }

    func runPlan(_ plan: [Step], onLog: @escaping @Sendable (String) -> Void) async throws {
        for step in plan {
            onLog(step.label + "…")
            switch step.kind {
            case .gaster(let args):
                let r = try await ProcessRunner(executable: config.gaster, arguments: args,
                                                environment: ToolEnvironment.standard).run(onLine: { onLog("  " + $0) })
                if r.exitCode != 0, !step.tolerateFailure {
                    throw RecoveryControlError.stepFailed("gaster \(args.joined(separator: " ")) failed (exit \(r.exitCode)). Is the pod in the boot ROM's DFU?")
                }
            case .irecovery(let args):
                let r = try await ProcessRunner(executable: config.irecovery, arguments: args,
                                                environment: ToolEnvironment.standard).run(onLine: { onLog("  " + $0) })
                if r.exitCode != 0 {
                    if step.tolerateFailure { onLog("  (irecovery exited \(r.exitCode) — expected when the device goes away)") }
                    else { throw RecoveryControlError.stepFailed("irecovery \(args.joined(separator: " ")) failed (exit \(r.exitCode)).") }
                }
            case .expect(let mode):
                var last = IRecoveryState.none
                var ok = false
                for _ in 0..<max(1, config.recoveryWaitSeconds) {
                    last = await queryMode()
                    if last.mode == mode { ok = true; break }
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                guard ok else { throw RecoveryControlError.recoveryNotReached(last.summary) }
                onLog("  irecovery sees: \(last.summary).")
            }
            if step.pauseAfterSeconds > 0 {
                try await Task.sleep(nanoseconds: UInt64(step.pauseAfterSeconds * 1_000_000_000))
            }
        }
    }
}
