import Foundation
import HomePodRestoreCore

// MARK: - Recovery-mode parking and hands-free exits (backlog item 6)
//
// Same shape as the SysCfg read and the diagnostics pull in
// AppModelSysCfg.swift: build a Core object, publish a UI-state struct, run the
// work in a Task, hop back to the main actor for every state change.
//
// Wired in: `recovery` / `recoveryTask` live in AppModel.swift (see
// INTEGRATION.md); the buttons are in Views/RecoverySection.swift, placed in
// `HealthDeviceCard` (a pod in DFU or recovery) and `BootedPodCard` (a pod in
// the ramdisk).
//
// The Core side (`RecoveryControl`) does the USB work and says what it saw;
// this file only adds the one thing Core can't do — watch `devices` for the
// pod coming back as AudioAccessory (0x12AC / 0x12B0, R46.2/R46.3).

/// UI state for one recovery/reboot operation.
struct RecoveryUIState: Identifiable {
    enum Kind: String {
        case rebootHandsFree, leaveRecovery, park, unpark
        var title: String {
            switch self {
            case .rebootHandsFree: return "Reboot to audioOS (hands-free)"
            case .leaveRecovery: return "Leave recovery"
            case .park: return "Park in recovery"
            case .unpark: return "Unpark"
            }
        }
    }

    var id: UInt32 { locationID }
    /// 0 for the booted-ramdisk card (not a USB-listed device).
    var locationID: UInt32
    var kind: Kind
    /// Free-text phase for the row under the buttons.
    var phase: String
    var log: [String]
    /// What irecovery last saw, when known.
    var mode: IRecoveryState.Mode?
    var error: String?
    var running: Bool
    var done: Bool
}

@MainActor
extension AppModel {

    // MARK: Building the Core object

    /// gaster / irecovery like `makeBooter(.sshrd)`: the SSHRD Darwin/ copies
    /// first (the versions proven on-device), then the app-located tools.
    /// The layout is optional — only the hands-free reboot needs iBSS/iBEC.
    func makeRecoveryControl(needsBootFiles: Bool) -> (RecoveryControl?, String?) {
        let layout = SSHRDLayout.discover()
        if needsBootFiles {
            guard let layout else {
                return (nil, "No SSHRD_Script checkout found (looked in ~/SSHRD_Script). The hands-free reboot sends iBSS and iBEC from its built ramdisk to get the pod from DFU into recovery.")
            }
            guard layout.hasBuiltRamdisk else {
                return (nil, "Found SSHRD at \(layout.root.path) but no built ramdisk yet. Run its create step once (e.g. ./sshrd.sh ota \(RamdiskFirmware.pinnedVersion)), then try again.")
            }
        }
        guard let gaster = layout?.tool("gaster", fallback: ToolLocator.locate(.gaster)?.url) ?? ToolLocator.locate(.gaster)?.url else {
            return (nil, "gaster isn't available (not in the SSHRD Darwin/ folder or installed). Open Setup to install the tools.")
        }
        guard let irecovery = layout?.tool("irecovery", fallback: ToolLocator.locate(.irecovery)?.url) ?? ToolLocator.locate(.irecovery)?.url else {
            return (nil, "irecovery isn't available (not in the SSHRD Darwin/ folder or installed).")
        }
        let cfg = RecoveryControl.Config(gaster: gaster, irecovery: irecovery, layout: layout)
        return (RecoveryControl(config: cfg), nil)
    }

    // MARK: Pod in ROM DFU → normal boot, no hands

    /// Job 514: pwn → reset → iBSS → iBEC → `irecovery -c reboot`, then watch
    /// USB for AudioAccessory (about 45–60 s). If NVRAM holds auto-boot=false
    /// the pod lands in recovery instead — that is what "park" relies on.
    func rebootPodHandsFree(from device: ConnectedDevice) {
        let loc = device.locationID
        let (maybeControl, setupError) = makeRecoveryControl(needsBootFiles: true)
        guard let control = maybeControl else {
            recovery = RecoveryUIState(locationID: loc, kind: .rebootHandsFree, phase: "Not started", log: [],
                                       mode: nil, error: setupError, running: false, done: false)
            return
        }
        if let ib = device.iboot, ib.cpid != nil, !ib.isBootROM {
            recovery = RecoveryUIState(locationID: loc, kind: .rebootHandsFree, phase: "Not started", log: [],
                                       mode: .dfu, error: RecoveryControlError.notInBootROMDFU("a boot loader's DFU, no SRTG").localizedDescription,
                                       running: false, done: false)
            return
        }
        recovery = RecoveryUIState(locationID: loc, kind: .rebootHandsFree, phase: "Unlocking (checkm8) and sending iBSS/iBEC",
                                   log: ["Keep the HomePod right-side up — it boots audioOS at the end of this."],
                                   mode: .dfu, error: nil, running: true, done: false)
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            do {
                try await control.rebootFromDFUHandsFree(onLog: { line in Task { @MainActor in self?.appendRecoveryLog(line) } })
            } catch {
                await MainActor.run { self?.finishRecovery(error: error.localizedDescription) }
                return
            }
            await MainActor.run { self?.recovery?.phase = "Reboot sent — waiting for audioOS on USB" }
            await self?.watchForAudioOS(seconds: 90)
        }
    }

    /// Poll `devices` for an AudioAccessory (0x12AC/0x12B0) with a UDID serial.
    /// Coded against the product id directly so it compiles with or without a
    /// `.audioOS` case in `DeviceMode`. Also notices a pod that came up in
    /// recovery instead (auto-boot=false): that is "parked", not a failure.
    private func watchForAudioOS(seconds: Int) async {
        let pids = RecoveryControl.audioOSProductIDs
        for second in 1...max(1, seconds) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            if let pod = devices.first(where: { pids.contains($0.productID) }) {
                let udid = RecoveryControl.isAudioOSSerial(pod.serial)
                appendRecoveryLog("AudioAccessory (0x\(String(pod.productID, radix: 16, uppercase: true))) is on USB after \(second) s"
                                  + (udid ? " with a UDID serial — audioOS is up." : " — serial isn't a UDID, so this may be a ramdisk rather than audioOS."))
                recovery?.mode = IRecoveryState.Mode.none
                finishRecovery(error: nil, phase: "Booted audioOS")
                return
            }
            if second % 5 == 0, let pod = devices.first(where: { $0.mode == .recovery }) {
                appendRecoveryLog("The HomePod is in recovery mode (port \(pod.portLabel)) after \(second) s — NVRAM auto-boot=false is holding it there. That is the parked state; Leave recovery lets it boot.")
                recovery?.mode = .recovery
                finishRecovery(error: nil, phase: "Parked in recovery")
                return
            }
            if second % 15 == 0 { appendRecoveryLog("still waiting for audioOS (\(second) s)…") }
        }
        finishRecovery(error: "No AudioAccessory appeared within \(seconds) s. The reboot went out; if the HomePod is in recovery, NVRAM auto-boot=false is holding it there (use Leave recovery). Otherwise power-cycle it right-side up.")
    }

    // MARK: Pod in recovery → normal boot

    /// The workflow win: `setenv auto-boot true`, `saveenv`, `reset`; then
    /// watch USB for audioOS.
    func leaveRecovery(on device: ConnectedDevice) {
        let loc = device.locationID
        let (maybeControl, setupError) = makeRecoveryControl(needsBootFiles: false)
        guard let control = maybeControl else {
            recovery = RecoveryUIState(locationID: loc, kind: .leaveRecovery, phase: "Not started", log: [],
                                       mode: .recovery, error: setupError, running: false, done: false)
            return
        }
        recovery = RecoveryUIState(locationID: loc, kind: .leaveRecovery, phase: "Telling iBoot to boot normally",
                                   log: ["Keep the HomePod right-side up — it boots audioOS now."],
                                   mode: .recovery, error: nil, running: true, done: false)
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            do {
                try await control.leaveRecovery(onLog: { line in Task { @MainActor in self?.appendRecoveryLog(line) } })
            } catch {
                await MainActor.run { self?.finishRecovery(error: error.localizedDescription) }
                return
            }
            await MainActor.run { self?.recovery?.phase = "Left recovery — waiting for audioOS on USB" }
            await self?.watchForAudioOS(seconds: 90)
        }
    }

    // MARK: Pod booted into the ramdisk: park / unpark (Advanced)

    /// `nvram -s auto-boot=false`, read back by value, reboot. The pod drops
    /// off USB and shows up in DFU (job 513) — see `RecoveryControl.parkNote`.
    func parkInRecoveryBooted() {
        runOnBootedPod(kind: .park, phase: "Writing auto-boot=false, then rebooting") { control, shell, log in
            try await control.parkInRecovery(shell: shell, onLog: log)
        }
    }

    /// `nvram -s auto-boot=true`, read back by value. No reboot.
    func unparkBooted() {
        runOnBootedPod(kind: .unpark, phase: "Writing auto-boot=true") { control, shell, log in
            try await control.unparkFromRamdisk(shell: shell, onLog: log)
        }
    }

    /// Connect to the pod already in the ramdisk (PreBootedBooter, like
    /// `readSysCfgBooted`), run one operation on its shell, tear down.
    private func runOnBootedPod(kind: RecoveryUIState.Kind, phase: String,
                                _ operation: @escaping @Sendable (RecoveryControl, RamdiskShell, @escaping @Sendable (String) -> Void) async throws -> Void) {
        let (maybeControl, setupError) = makeRecoveryControl(needsBootFiles: false)
        guard let control = maybeControl else {
            recovery = RecoveryUIState(locationID: 0, kind: kind, phase: "Not started", log: [], mode: nil,
                                       error: setupError, running: false, done: false)
            return
        }
        recovery = RecoveryUIState(locationID: 0, kind: kind, phase: phase, log: [], mode: nil,
                                   error: nil, running: true, done: false)
        let cfg = PreBootedBooter.Config(sshTool: URL(fileURLWithPath: "/usr/bin/ssh"), sshpass: bestSSHpass())
        let booter = PreBootedBooter(config: cfg, forwarder: bestIproxy())
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            let log: @Sendable (String) -> Void = { line in Task { @MainActor in self?.appendRecoveryLog(line) } }
            let pod: BootedPod
            do { pod = try await booter.boot(ecid: 0, onLog: log) }
            catch {
                await MainActor.run { self?.finishRecovery(error: error.localizedDescription) }
                return
            }
            defer { Task { await pod.teardown() } }
            guard let shell = pod.shell else {
                await MainActor.run { self?.finishRecovery(error: "This connection doesn't expose a shell on the pod.") }
                return
            }
            do {
                try await operation(control, shell, log)
                await MainActor.run {
                    self?.finishRecovery(error: nil, phase: kind == .park ? "Parked — expect DFU next, then the hands-free reboot" : "auto-boot=true is set")
                }
            } catch {
                await MainActor.run { self?.finishRecovery(error: error.localizedDescription) }
            }
        }
    }

    // MARK: Helpers

    func dismissRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recovery = nil
    }

    private func finishRecovery(error: String?, phase: String? = nil) {
        guard var st = recovery else { return }
        st.running = false
        st.error = error
        st.done = error == nil
        if let phase { st.phase = phase } else if error != nil { st.phase = "Stopped" }
        recovery = st
    }

    private func appendRecoveryLog(_ line: String) {
        guard var st = recovery else { return }
        st.log.append(line)
        if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
        recovery = st
    }
}
