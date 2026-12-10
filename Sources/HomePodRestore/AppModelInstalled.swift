import Foundation
import HomePodRestoreCore

// MARK: - "Inspect installed OS" (what is actually installed)
//
// Same shape as AppModelDiagnostics.swift: build a controller, publish a
// UI-state struct, run the work in a Task, hop back to the main actor for
// every state change. Read-only on the pod — the script mounts the System,
// snapshot and Update volumes read-only and unmounts them before it answers.
//
// Wired in (see INTEGRATION.md): `installed` / `installedTask` live in
// AppModel.swift, the buttons are in HealthView.swift (`HealthDeviceCard` for
// a pod in DFU, `BootedPodCard` for one already in the ramdisk), and
// HealthView presents `InstalledBuildSheet`.

/// UI state for an installed-OS inspection shown in `InstalledBuildSheet`.
struct InstalledUIState: Identifiable {
    var id: UInt32 { locationID }
    var locationID: UInt32
    var ecid: UInt64
    var phase: SysCfgPhase
    var log: [String]
    var report: InstalledBuildReport?
    var done: Bool
    var error: String?
    var running: Bool

    var ecidShort: String { "…" + String(format: "%016llX", ecid).suffix(6) }
}

@MainActor
extension AppModel {

    // MARK: Run on a pod in DFU (the app boots the ramdisk)

    func inspectInstalled(on device: ConnectedDevice) {
        guard let ecid = device.iboot?.ecid else { return }
        let loc = device.locationID

        // A pod on this card is in DFU, so the ramdisk has to be BOOTED first —
        // always the booting booter, exactly like `runFullDiagnostics(on:)`.
        let (maybeBooter, setupError) = makeDFUBooter(ecid: ecid)
        guard let booter = maybeBooter else {
            installed = InstalledUIState(locationID: loc, ecid: ecid, phase: .bootingRamdisk, log: [],
                                         report: nil, done: false, error: setupError, running: false)
            return
        }

        installed = InstalledUIState(locationID: loc, ecid: ecid, phase: .unlocking,
                                     log: ["Ensure the HomePod is right-side up — it will reboot during this process."],
                                     report: nil, done: false, error: nil, running: true)
        startInstalled(InstalledBuildController(booter: booter, scripts: installedScripts()), ecid: ecid)
    }

    // MARK: Run on a pod already booted into the ramdisk
    //
    // Not a DFU device, so the USB scanner can't list it — same sentinel
    // location/ecid convention as `runFullDiagnosticsBooted()`.

    func inspectInstalledBooted() {
        installed = InstalledUIState(locationID: 0, ecid: 0, phase: .connecting, log: [],
                                     report: nil, done: false, error: nil, running: true)
        let cfg = PreBootedBooter.Config(sshTool: URL(fileURLWithPath: "/usr/bin/ssh"),
                                         sshpass: bestSSHpass())
        let controller = InstalledBuildController(booter: PreBootedBooter(config: cfg, forwarder: bestIproxy()),
                                                  scripts: installedScripts())
        startInstalled(controller, ecid: 0)
    }

    private func startInstalled(_ controller: InstalledBuildController, ecid: UInt64) {
        installedTask?.cancel()
        installedTask = Task { [weak self] in
            let outcome = await controller.run(
                ecid: ecid,
                onPhase: { p in Task { @MainActor in self?.installed?.phase = p } },
                onLog: { line in Task { @MainActor in self?.appendInstalledLog(line) } })
            await MainActor.run {
                guard var st = self?.installed else { return }
                st.running = false
                switch outcome {
                case .ok(let report): st.report = report; st.done = true; st.phase = .done
                case .failed(let msg): st.error = msg
                }
                self?.installed = st
            }
        }
    }

    func dismissInstalled() {
        installedTask?.cancel()
        installedTask = nil
        installed = nil
    }

    // MARK: Export

    /// Write the report as JSON to a file the tech chooses. Returns an error
    /// message, or nil on success (same convention as `saveFullDiagnostics`).
    func saveInstalledReport(_ report: InstalledBuildReport, to url: URL) -> String? {
        do {
            try report.exportJSON().write(to: url, options: .atomic)
            return nil
        } catch { return error.localizedDescription }
    }

    /// The summary card as plain text, for "Copy summary".
    func installedSummaryText(_ report: InstalledBuildReport) -> String {
        var text = report.summaryText
        text += "\n\nHomePod Hospital \(appVersion)"
        return text
    }

    // MARK: Helpers

    /// Only `hpdiag-installed` from the shipped overlay: this run pushes one
    /// script and nothing else.
    private func installedScripts() -> [DiagScript] {
        bundledDiagScripts().filter { $0.name == InstalledBuildController.scriptName }
    }

    private func appendInstalledLog(_ line: String) {
        guard var st = installed else { return }
        st.log.append(line)
        if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
        installed = st
    }
}
