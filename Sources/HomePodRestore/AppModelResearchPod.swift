import Foundation
import HomePodRestoreCore

// MARK: - Research-pod switches and "let it update" (experimental, Advanced only)
//
// Same shape as AppModelDiagnostics.swift: build a controller, publish a
// UI-state struct, run the work in a Task, hop back to the main actor for every
// state change. The difference is that these are WRITES to the pod's System
// volume, so every operation is confirmed in the view first
// (ResearchPodSection.swift), re-reads the pod afterwards, and logs everything
// into the state's log. The pod-side script is `hpdiag-research`
// (scripts/ssh-ramdisk-overlay/usr/local/bin), pushed like the other hpdiag-*
// scripts. Rationale and the R-numbers are in
// HomePodRestoreCore/ResearchPod/ResearchPodSwitches.swift.
//
// Wired in: `researchPod` / `researchPodTask` live in AppModel.swift (see
// INTEGRATION.md); `ResearchPodSection` sits inside `HealthDeviceCard` (a pod
// in DFU) and `BootedPodCard` (a pod already in the ramdisk), both behind
// `showAdvanced`.

/// UI state for the research-pod section. One at a time: the section on the
/// card whose `locationID` matches shows it (0 = the "already booted" card).
struct ResearchPodUIState: Identifiable {
    var id: UInt32 { locationID }
    var locationID: UInt32
    var ecid: UInt64
    var phase: SysCfgPhase
    var log: [String]
    /// What is running (or last ran): "Reading status", "Switching off …".
    var operation: String
    /// The latest status read — after a write, the write's own after-read.
    var report: ResearchPodReport?
    /// The last completed write: before/after, so the view can show the value changed.
    var lastChange: ResearchPodChange?
    var error: String?
    var running: Bool

    var status: ResearchPodStatus? { report?.status }
    var serial: String? { report?.serial }
    var ecidShort: String { ecid == 0 ? "booted pod" : "…" + String(format: "%016llX", ecid).suffix(6) }
}

@MainActor
extension AppModel {

    /// The three things the section can ask for.
    private enum ResearchWork: Sendable {
        case status
        case setSwitch(ResearchPodSwitch, enabled: Bool)
        case deleteBootSnapshot(expectedName: String)

        var title: String {
            switch self {
            case .status: return "Reading status"
            case .setSwitch(let s, let enabled): return (enabled ? "Switching on " : "Switching off ") + s.title
            case .deleteBootSnapshot(let name): return "Deleting boot snapshot \(name)"
            }
        }
    }

    // MARK: Pod in DFU (the app boots the ramdisk)

    func researchPodStatus(on device: ConnectedDevice) {
        runResearch(.status, on: device)
    }

    /// `enabled` is the state of the thing the switch names: for the rename
    /// switches false = rename the program(s) to .nicsfix-orig and true = the
    /// reverse; for "Boot the live System volume" true = `nvram -s root-live-fs=1`
    /// and false = the force-synced delete.
    func setResearchSwitch(_ s: ResearchPodSwitch, enabled: Bool, on device: ConnectedDevice) {
        runResearch(.setSwitch(s, enabled: enabled), on: device)
    }

    /// Stage 2 of `LetItUpdatePlan` (only if the live-boot stage was null):
    /// delete Apple's boot snapshot, by the exact name the section showed. The
    /// controller refuses if the pod's current name differs or the live volume
    /// is not complete. Stage 1's variable is `setResearchSwitch(.bootLiveVolume, enabled: true, …)`.
    func letItUpdate(on device: ConnectedDevice, expectedSnapshot: String) {
        runResearch(.deleteBootSnapshot(expectedName: expectedSnapshot), on: device)
    }

    private func runResearch(_ work: ResearchWork, on device: ConnectedDevice) {
        guard let ecid = device.iboot?.ecid else { return }
        let loc = device.locationID
        // A pod on this card is in DFU, so the ramdisk has to be BOOTED first —
        // always the booting booter, exactly like `runFullDiagnostics(on:)`.
        let (maybeBooter, setupError) = makeDFUBooter(ecid: ecid)
        guard let booter = maybeBooter else {
            researchPod = ResearchPodUIState(locationID: loc, ecid: ecid, phase: .bootingRamdisk, log: [],
                                             operation: work.title, report: researchPodReport(for: loc),
                                             lastChange: nil, error: setupError, running: false)
            return
        }
        startResearch(work, controller: ResearchPodController(booter: booter, scripts: bundledDiagScripts()),
                      locationID: loc, ecid: ecid)
    }

    // MARK: Pod already booted into the ramdisk
    //
    // Not a DFU device, so the USB scanner can't list it — same sentinel
    // location/ecid convention as `runFullDiagnosticsBooted()`.

    func researchPodStatusBooted() {
        runResearchBooted(.status)
    }

    func setResearchSwitchBooted(_ s: ResearchPodSwitch, enabled: Bool) {
        runResearchBooted(.setSwitch(s, enabled: enabled))
    }

    func letItUpdateBooted(expectedSnapshot: String) {
        runResearchBooted(.deleteBootSnapshot(expectedName: expectedSnapshot))
    }

    private func runResearchBooted(_ work: ResearchWork) {
        let cfg = PreBootedBooter.Config(sshTool: URL(fileURLWithPath: "/usr/bin/ssh"),
                                         sshpass: bestSSHpass())
        let controller = ResearchPodController(booter: PreBootedBooter(config: cfg, forwarder: bestIproxy()),
                                               scripts: bundledDiagScripts())
        startResearch(work, controller: controller, locationID: 0, ecid: 0)
    }

    // MARK: Shared runner

    /// Keep the last status for this card across operations, so the switch
    /// states stay on screen while the next one runs.
    private func researchPodReport(for locationID: UInt32) -> ResearchPodReport? {
        guard let st = researchPod, st.locationID == locationID else { return nil }
        return st.report
    }

    private func startResearch(_ work: ResearchWork, controller: ResearchPodController,
                               locationID: UInt32, ecid: UInt64) {
        if researchPod?.running == true { return }
        let previous = researchPod?.locationID == locationID ? researchPod : nil
        var st = ResearchPodUIState(locationID: locationID, ecid: ecid,
                                    phase: ecid == 0 ? .connecting : .unlocking,
                                    log: previous?.log ?? [],
                                    operation: work.title, report: previous?.report,
                                    lastChange: previous?.lastChange, error: nil, running: true)
        st.log.append("--- \(work.title) ---")
        if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
        researchPod = st

        researchPodTask?.cancel()
        researchPodTask = Task { [weak self] in
            let onPhase: @Sendable (SysCfgPhase) -> Void = { p in Task { @MainActor in self?.researchPod?.phase = p } }
            let onLog: @Sendable (String) -> Void = { line in Task { @MainActor in self?.appendResearchPodLog(line) } }

            var report: ResearchPodReport?
            var change: ResearchPodChange?
            var failure: String?
            switch work {
            case .status:
                switch await controller.status(ecid: ecid, onPhase: onPhase, onLog: onLog) {
                case .ok(let r): report = r
                case .failed(let why): failure = why
                }
            case .setSwitch(let s, let enabled):
                switch await controller.set(s, enabled: enabled, ecid: ecid, onPhase: onPhase, onLog: onLog) {
                case .ok(let c): change = c; report = ResearchPodReport(status: c.after, serial: c.serial)
                case .failed(let why): failure = why
                }
            case .deleteBootSnapshot(let name):
                switch await controller.deleteBootSnapshot(ecid: ecid, expectedName: name, onPhase: onPhase, onLog: onLog) {
                case .ok(let c): change = c; report = ResearchPodReport(status: c.after, serial: c.serial)
                case .failed(let why): failure = why
                }
            }

            let finalReport = report, finalChange = change, finalFailure = failure
            await MainActor.run {
                guard var st = self?.researchPod else { return }
                st.running = false
                st.phase = .done
                if let finalReport { st.report = finalReport }
                if let finalChange {
                    st.lastChange = finalChange
                    st.log.append("done: \(finalChange.summary)")
                }
                if let finalFailure {
                    st.error = finalFailure
                    st.log.append("failed: \(finalFailure)")
                } else if finalReport != nil, finalChange == nil {
                    st.log.append("status read.")
                }
                if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
                self?.researchPod = st
            }
        }
    }

    func dismissResearchPod() {
        researchPodTask?.cancel()
        researchPodTask = nil
        researchPod = nil
    }

    private func appendResearchPodLog(_ line: String) {
        guard var st = researchPod else { return }
        st.log.append(line)
        if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
        researchPod = st
    }
}
