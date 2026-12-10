import SwiftUI
import AppKit
import HomePodRestoreCore

/// Research-pod switches (experimental). Advanced only. Two things, both
/// WRITES to the pod's System volume, both confirmed before they run and both
/// read back afterwards:
///
/// 1. The switches (item 9 and R61): obliteration and the software-update
///    early-boot task off, by renaming their programs to `.nicsfix-orig`
///    (R47.1 — benign for boot tasks without RequireRun, reversible); the
///    three OTA daemons off the same way, all or nothing (R61.4, [I] — not
///    yet run on a pod); and NVRAM `root-live-fs=1` (force-synced, R61.1) so
///    the pod boots its live volume with the snapshot kept as fallback.
/// 2. "Let it update" (item 8): the two-stage experiment from R51.0/R61.4 as
///    a checklist — stage 1 arms root-live-fs=1 (non-destructive), stage 2,
///    only if stage 1 was null, deletes the snapshot. The Delete button is
///    enabled only when status shows the snapshot present AND the live volume
///    complete.
///
/// Sits inside `HealthDeviceCard` (a pod in DFU) and `BootedPodCard` (a pod
/// already in the ramdisk). Shows nothing unless `model.showAdvanced`.
struct ResearchPodSection: View {
    enum Target {
        case dfu(ConnectedDevice)
        case booted
    }

    let target: Target
    @EnvironmentObject var model: AppModel

    @State private var pendingSwitch: ResearchPodSwitch?
    @State private var pendingEnabled = false
    @State private var confirmSwitch = false
    @State private var confirmDelete = false
    @State private var showPlan = false
    @State private var showLog = false

    private var locationID: UInt32 {
        switch target {
        case .dfu(let device): return device.locationID
        case .booted: return 0
        }
    }

    /// This card's state only (the model holds one at a time).
    private var state: ResearchPodUIState? {
        guard let st = model.researchPod, st.locationID == locationID else { return nil }
        return st
    }
    private var status: ResearchPodStatus? { state?.status }
    private var running: Bool { model.researchPod?.running == true }

    private var canStart: Bool {
        if running { return false }
        switch target {
        case .dfu(let device): return device.mode == .dfu && device.iboot?.ecid != nil
        case .booted: return true
        }
    }

    var body: some View {
        if model.showAdvanced {
            Card(tint: .purple) {
                header
                Banner(icon: "wifi.slash",
                       text: "Keep this pod off Wi-Fi. A 13.4.8 pod with network updated itself to 24K157 in 17 minutes (R47.0, R51.0) — the research build is gone the moment it joins a network.",
                       tint: .orange)

                HStack {
                    Button { readStatus() } label: { Label("Read status", systemImage: "doc.text.magnifyingglass") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStart)
                    if let st = state, st.running {
                        ProgressView().controlSize(.small)
                        Text("\(st.operation) — \(st.phase.title)").font(.callout).foregroundStyle(.secondary)
                    } else if let st = state {
                        // Identity read (rule d). Only the serial's tail is shown.
                        Text("Pod \(st.ecidShort)" + (st.serial.map { " · serial …\($0.suffix(4))" } ?? " · serial not read"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if state != nil {
                        Button("Clear") { model.dismissResearchPod() }.controlSize(.small).disabled(running)
                    }
                }

                if let status {
                    statusRows(status)
                    Divider()
                    switches(status)
                    Divider()
                } else {
                    Text("Read status first. Nothing here changes the pod until you confirm a specific rename or delete; status is a read-only mount of the System volume.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }

                letItUpdate

                if let change = state?.lastChange {
                    Label(change.summary, systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
                }
                if let err = state?.error {
                    Label(err, systemImage: "xmark.octagon.fill")
                        .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let st = state, !st.log.isEmpty {
                    DisclosureGroup("Log (\(st.log.count) lines)", isExpanded: $showLog) { logTail(st.log) }
                        .font(.callout)
                }
            }
            .alert(switchAlertTitle, isPresented: $confirmSwitch) {
                Button(switchAlertButton, role: .destructive) { performPendingSwitch() }
                Button("Cancel", role: .cancel) { pendingSwitch = nil }
            } message: {
                Text(switchAlertMessage)
            }
            .alert("Delete boot snapshot \(status?.bootSnapshotName ?? "")?", isPresented: $confirmDelete) {
                Button("Delete the snapshot", role: .destructive) { performDelete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteAlertMessage)
            }
        }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "flask").foregroundStyle(.purple)
                Text("Research pod switches (experimental)").font(.headline)
            }
            Text("Research only. These switches rename launchd programs on the live System volume (reversible), set or clear NVRAM root-live-fs (reversible) and, as the last stage of the \"let it update\" experiment, delete Apple's boot snapshot (not reversible — a restore replaces it). Every change is confirmed first, logged, and read back from the pod afterwards.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func statusRows(_ s: ResearchPodStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Volume", volumeText(s))
            row("Live volume", s.liveVolumeLooksComplete
                ? "complete (\(s.libexecCount ?? 0) /usr/libexec entries, launchd present)"
                : "NOT complete (\(s.libexecCount ?? 0) entries, launchd \(s.launchdPresent == true ? "present" : "absent")) — a stock restore boots its snapshot; one normal boot fills the live volume (jobs 606/607)")
            row("Boot snapshot", s.bootSnapshotName ?? (s.appleSnapshotCount == 0 ? "none (the pod boots its live volume)" : "\(s.appleSnapshotCount ?? 0) Apple snapshots — expected exactly one"))
            row("Boots from", bootsFromText(s))
            if let note = s.note { row("Note", note) }
        }
        .font(.callout)
    }

    private func volumeText(_ s: ResearchPodStatus) -> String {
        guard let sysvol = s.looksLikeSystemVolume else { return "unknown" }
        if sysvol {
            let build = s.productBuildVersion ?? (s.launchdSize == ResearchPodStatus.launchdSize17M61 ? "17M61 by launchd size" : "unknown build")
            return "\(s.volume ?? "disk1s1") is the System volume, build \(build)" + (s.buildLooksLike17M61 ? "" : " — writes are refused: only 17M61 was verified (R47.4)")
        }
        return "\(s.volume ?? "disk1s1") does not look like the System volume (no SystemVersion.plist / launchd / usr/libexec) — a sparse stock-restore live volume, or another volume at this disk number (BSD numbers move: 2026-11-24). Nothing can be written."
    }

    private func bootsFromText(_ s: ResearchPodStatus) -> String {
        switch s.bootsFromSnapshot {
        case .some(true): return "the snapshot (root-live-fs not set — R41). A rename on the live volume takes effect only when the pod boots the live volume; the \"Boot the live System volume\" switch changes that without deleting anything (R61.4)."
        case .some(false): return s.bootSnapshotName == nil ? "the live volume (no Apple snapshot)" : "the live volume (root-live-fs = \(s.rootLiveFSValue ?? "?"); the snapshot is kept as the fallback)"
        case .none: return "unknown (nvram not readable on this ramdisk)"
        }
    }

    @ViewBuilder private func switches(_ s: ResearchPodStatus) -> some View {
        ForEach(ResearchPodSwitch.allCases, id: \.rawValue) { sw in
            let st = s.state(of: sw)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(sw.title).font(.callout.weight(.semibold))
                            if sw.evidenceTag != "[V]" {
                                // Not measured yet: say so where the toggle is.
                                Text(sw.evidenceTag + " untested on a pod")
                                    .font(.caption2.weight(.bold)).foregroundStyle(.orange)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.orange.opacity(0.15)))
                            }
                        }
                        Text("Status: \(sw.describe(st))").font(.caption).foregroundStyle(stateColor(st))
                    }
                    Spacer()
                    // ON = the thing named is enabled (program present / root-live-fs=1).
                    Toggle(sw.toggleLabel, isOn: Binding(
                        get: { st == .enabled },
                        set: { wantEnabled in
                            pendingSwitch = sw
                            pendingEnabled = wantEnabled
                            confirmSwitch = true
                        }))
                    .toggleStyle(.switch)
                    .disabled(running || !(st == .enabled || st == .disabled) || !(s.looksLikeSystemVolume ?? false) || !s.buildLooksLike17M61
                              || (sw == .bootLiveVolume && st == .disabled && !s.liveVolumeLooksComplete))
                    .help(toggleHelp(sw, state: st, status: s))
                }
                Text(sw.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggleHelp(_ sw: ResearchPodSwitch, state: ResearchPodStatus.SwitchState, status: ResearchPodStatus) -> String {
        if !(status.looksLikeSystemVolume ?? false) { return "The volume at disk1s1 is not a complete System volume; nothing can be changed." }
        if !status.buildLooksLike17M61 { return "Only verified on 13.4.8 (17M61). Later builds seal the System volume (R41.1)." }
        switch (sw.kind, state) {
        case (.nvramFlag, .disabled):
            return status.liveVolumeLooksComplete
                ? "On = nvram -s root-live-fs=1 (force-synced). The pod boots its live volume; the snapshot stays as the fallback. Off again = the force-synced delete."
                : "The live volume is not complete; pointing the boot at it would be job 560's brick. Boot the pod normally once first."
        case (.nvramFlag, .enabled): return "Off = nvram -s -d root-live-fs (force-synced delete). The pod boots its snapshot again."
        case (.renameProgramSet, .enabled): return "Off = rename all three to .nicsfix-orig in one go (all or nothing). Undo by turning it back on."
        case (.renameProgramSet, .disabled): return "On = rename all three .nicsfix-orig files back."
        case (.renameProgram, .enabled): return "Off = rename \(sw.programPath) to \(sw.backupPath). Undo by turning it back on."
        case (.renameProgram, .disabled): return "On = rename \(sw.backupPath) back to \(sw.programPath)."
        case (_, .absent): return "Nothing on the live volume to rename / set. Absent is benign for the boot tasks (R47.1)."
        case (_, .inconsistent): return "Not a state this tool will touch: \(sw.describe(.inconsistent))."
        case (_, .unknown): return "Read status first."
        }
    }

    private func stateColor(_ st: ResearchPodStatus.SwitchState) -> Color {
        switch st {
        case .enabled: return .secondary
        case .disabled: return .orange
        case .absent: return .secondary
        case .inconsistent: return .red
        case .unknown: return .secondary
        }
    }

    private var letItUpdate: some View {
        DisclosureGroup(isExpanded: $showPlan) {
            // ViewBuilder takes at most ten children per container, so the
            // plan is split into its two stages.
            VStack(alignment: .leading, spacing: 10) {
                Text("\(LetItUpdatePlan.evidenceTag) HYPOTHESIS — an experiment for a SECOND unit, not a repair. \(LetItUpdatePlan.hypothesis)")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(LetItUpdatePlan.whyLiveBootFirst).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Sources: \(LetItUpdatePlan.citation).").font(.caption).foregroundStyle(.secondary)
                stageOne
                Divider()
                stageTwo
                Text(LetItUpdatePlan.caveat).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)
        } label: {
            Label(LetItUpdatePlan.title, systemImage: "arrow.triangle.2.circlepath")
                .font(.callout.weight(.semibold))
        }
    }

    private var stageOne: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stage 1 — one non-destructive variable: boot the live volume").font(.callout.weight(.semibold))
            planSteps(LetItUpdatePlan.steps, icons: stageOneIcon)
            HStack {
                Button { armForExperiment() } label: {
                    Label("Arm root-live-fs=1 (stage 1, step 4)…", systemImage: "bolt.horizontal")
                }
                .disabled(!armEnabled)
                Text(armHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Expected outcome: \(LetItUpdatePlan.expectedOutcome)").font(.callout.weight(.semibold))
            criteria
        }
    }

    private var stageTwo: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LetItUpdatePlan.secondStageTitle).font(.callout.weight(.semibold)).foregroundStyle(.orange)
            planSteps(LetItUpdatePlan.secondStage, icons: stageTwoIcon)
            HStack {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Delete boot snapshot (stage 2, step 2)…", systemImage: "trash")
                }
                .disabled(!deleteEnabled)
                Text(deleteHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func planSteps(_ steps: [LetItUpdatePlan.Step], icons: @escaping (Int) -> String) -> some View {
        ForEach(steps) { step in
            VStack(alignment: .leading, spacing: 2) {
                StepRow(number: step.id, icon: icons(step.id), title: step.title, detail: step.detail)
                if let o = step.observable {
                    Label("Watch: \(o)", systemImage: "eye").font(.caption).foregroundStyle(.secondary).padding(.leading, 42)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let stop = step.stopIf {
                    Label("Stop if: \(stop)", systemImage: "hand.raised").font(.caption).foregroundStyle(.orange).padding(.leading, 42)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var criteria: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Success means all of:").font(.caption.weight(.semibold))
            ForEach(Array(LetItUpdatePlan.successCriteria.enumerated()), id: \.offset) { _, c in
                Label(c, systemImage: "checkmark").font(.caption)
            }
            Text("Stop when:").font(.caption.weight(.semibold)).padding(.top, 4)
            ForEach(Array(LetItUpdatePlan.stopConditions.enumerated()), id: \.offset) { _, c in
                Label(c, systemImage: "xmark").font(.caption)
            }
        }
    }

    private func stageOneIcon(_ id: Int) -> String {
        switch id {
        case 1: return "arrow.counterclockwise.circle"
        case 2: return "power"
        case 3: return "doc.text.magnifyingglass"
        case 4: return "bolt.horizontal"
        case 5: return "wifi"
        case 6: return "clock"
        default: return "checkmark.seal"
        }
    }

    private func stageTwoIcon(_ id: Int) -> String {
        switch id {
        case 1: return "doc.text.magnifyingglass"
        case 2: return "trash"
        default: return "wifi"
        }
    }

    /// Stage 1's button is the "Boot the live System volume" switch, on.
    private var armEnabled: Bool {
        guard !running, canStart, let s = status else { return false }
        return s.state(of: .bootLiveVolume) == .disabled && s.liveVolumeLooksComplete
            && (s.looksLikeSystemVolume ?? false) && s.buildLooksLike17M61
    }

    private var armHint: String {
        guard let s = status else { return "Read status first." }
        switch s.state(of: .bootLiveVolume) {
        case .enabled: return "Already armed (root-live-fs = 1). Cold boot with network next."
        case .unknown: return "NVRAM could not be read on this ramdisk."
        case .inconsistent: return "root-live-fs holds a value this tool won't touch."
        default: break
        }
        if !s.liveVolumeLooksComplete { return "Live volume not complete: the pod would boot a volume that cannot boot (job 560). Boot it normally once first." }
        if !s.buildLooksLike17M61 { return "Only verified on 17M61." }
        if !(s.looksLikeSystemVolume ?? false) { return "Not the System volume." }
        return "Runs nvram -s root-live-fs=1 and reads it back. The snapshot stays."
    }

    private func armForExperiment() {
        pendingSwitch = .bootLiveVolume
        pendingEnabled = true
        confirmSwitch = true
    }

    /// Enabled only when status shows the snapshot present AND the live
    /// volume complete (job 608's precondition), on a verified build.
    private var deleteEnabled: Bool {
        guard !running, canStart, let s = status else { return false }
        return s.bootSnapshotName != nil && s.appleSnapshotCount == 1 && s.liveVolumeLooksComplete
            && (s.looksLikeSystemVolume ?? false) && s.buildLooksLike17M61
    }

    private var deleteHint: String {
        guard let s = status else { return "Read status first." }
        if s.bootSnapshotName == nil { return "No Apple snapshot on this pod — nothing to delete (or it was already deleted)." }
        if !s.liveVolumeLooksComplete { return "Live volume not complete: deleting now would leave nothing bootable (job 560). Boot the pod normally once first." }
        if !s.buildLooksLike17M61 { return "Only verified on 17M61." }
        if !(s.looksLikeSystemVolume ?? false) { return "Not the System volume." }
        return "Stage 2 only. Will delete \(s.bootSnapshotName ?? "") after re-checking the name and the live volume on the pod."
    }

    private func logTail(_ log: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(log.suffix(200).enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }.padding(8)
            }
            .frame(minHeight: 100, maxHeight: 220)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onChange(of: log.count) { _ in proxy.scrollTo(min(log.count, 200) - 1, anchor: .bottom) }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Confirmations (name the exact change and the undo)

    private var switchAlertTitle: String {
        guard let sw = pendingSwitch else { return "" }
        switch sw.kind {
        case .nvramFlag: return pendingEnabled ? "Set root-live-fs = 1 (boot the live volume)?" : "Clear root-live-fs (boot the snapshot again)?"
        case .renameProgramSet: return pendingEnabled ? "Rename the three OTA daemons back?" : "Switch the three OTA daemons off?"
        case .renameProgram: return pendingEnabled ? "Turn \(sw.bootTaskName) back on?" : "Switch \(sw.bootTaskName) off?"
        }
    }

    private var switchAlertButton: String {
        guard let sw = pendingSwitch else { return "OK" }
        switch sw.kind {
        case .nvramFlag: return pendingEnabled ? "Set it" : "Clear it"
        case .renameProgramSet: return pendingEnabled ? "Rename them back" : "Rename all three"
        case .renameProgram: return pendingEnabled ? "Rename it back" : "Rename it"
        }
    }

    private var switchAlertMessage: String {
        guard let sw = pendingSwitch else { return "" }
        var text: String
        switch sw.kind {
        case .nvramFlag:
            text = pendingEnabled
                ? "This runs exactly one NVRAM write on the pod:\n\nnvram -s root-live-fs=1\n\n(force-synced — the only form that reaches NOR, R59.0/R60) and reads the value back. The pod will boot its live System volume on the next boot; Apple's snapshot stays as the fallback (R61.1, R61.4). The live volume is checked to be complete first.\n\nUndo: switch it off here (nvram -s -d root-live-fs, force-synced)."
                : "This runs exactly one NVRAM write on the pod:\n\nnvram -s -d root-live-fs\n\n(force-synced delete) and reads it back. The pod will boot its snapshot again on the next boot.\n\nUndo: switch it on again here."
        case .renameProgramSet:
            let pairs = zip(pendingEnabled ? sw.backupPaths : sw.programPaths, pendingEnabled ? sw.programPaths : sw.backupPaths)
                .map { "\($0)\n→ \($1)" }.joined(separator: "\n\n")
            text = "On the pod's live System volume this runs three renames, all or nothing (a failed one puts the done ones back):\n\n\(pairs)\n\n"
            text += pendingEnabled ? "Undo: switch them off again here." : "Undo: turn them back on here (the reverse renames), or restore the pod."
            text += "\n\n\(sw.evidenceTag) \(sw.warning)"
        case .renameProgram:
            let from = pendingEnabled ? sw.backupPath : sw.programPath
            let to = pendingEnabled ? sw.programPath : sw.backupPath
            text = "On the pod's live System volume this runs exactly one rename:\n\n\(from)\n→ \(to)\n\n"
            text += pendingEnabled
                ? "Undo: switch it off again here (the reverse rename)."
                : "Undo: turn it back on here (the reverse rename), or restore the pod."
            text += "\n\n\(sw.warning)"
        }
        if sw.kind != .nvramFlag {
            text += "\n\nThe pod is mounted read-only and checked by content first, then remounted read-write; the result is read back from a fresh mount."
        }
        text += " Serial read: \(state?.serial.map { _ in "yes" } ?? "will be read first")."
        return text
    }

    private var deleteAlertMessage: String {
        let name = status?.bootSnapshotName ?? "?"
        return "This deletes the APFS snapshot\n\n\(name)\n\nfrom the pod's System volume with snaputil -d, after the pod re-checks that this exact name is the only Apple snapshot and that the live volume is complete (\(status?.libexecCount ?? 0) /usr/libexec entries, launchd present). The pod will then boot its live volume (job 608).\n\nThis is STAGE 2 of the \"let it update\" experiment — only if the root-live-fs=1 run was null — on a second unit, with no other change in the same run. It cannot be undone except by restoring the pod. Not a repair."
    }

    // MARK: Actions

    private func readStatus() {
        switch target {
        case .dfu(let device): model.researchPodStatus(on: device)
        case .booted: model.researchPodStatusBooted()
        }
    }

    private func performPendingSwitch() {
        guard let sw = pendingSwitch else { return }
        pendingSwitch = nil
        switch target {
        case .dfu(let device): model.setResearchSwitch(sw, enabled: pendingEnabled, on: device)
        case .booted: model.setResearchSwitchBooted(sw, enabled: pendingEnabled)
        }
    }

    private func performDelete() {
        guard let name = status?.bootSnapshotName else { return }
        switch target {
        case .dfu(let device): model.letItUpdate(on: device, expectedSnapshot: name)
        case .booted: model.letItUpdateBooted(expectedSnapshot: name)
        }
    }
}
