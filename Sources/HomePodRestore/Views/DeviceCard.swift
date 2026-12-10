import SwiftUI
import AppKit
import HomePodRestoreCore

struct DeviceCard: View {
    let slot: Slot
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let job = slot.job {
            JobCard(slot: slot, state: job)
        } else if let device = slot.device {
            IdleDeviceCard(device: device)
        }
    }
}

/// Header line shared by all card states.
struct DeviceHeader: View {
    let device: ConnectedDevice?
    let locationID: UInt32
    var jobRunning = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hifispeaker.fill").font(.title2).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("HomePod").font(.headline)
                HStack(spacing: 6) {
                    if let d = device {
                        Text(d.mode.displayName)
                        Text("•")
                        Text(d.portLabel)
                    } else {
                        Text(jobRunning ? "Reconnecting… (normal during a restore)" : "Unplugged")
                    }
                    if let ecid = device?.iboot?.ecid {
                        Text("•")
                        Text("ID …" + String(format: "%016llX", ecid).suffix(6))
                            .help("ECID " + String(format: "0x%016llX", ecid))
                    }
                    // A booted pod has no ECID on USB; its 40-hex UDID is the serial (R46.3).
                    if let short = device?.udidShort {
                        Text("•")
                        Text("UDID " + short)
                            .help("UDID " + (device?.udid ?? ""))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

// MARK: - Idle (connected, nothing running)

struct IdleDeviceCard: View {
    let device: ConnectedDevice
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card {
            DeviceHeader(device: device, locationID: device.locationID)
            switch device.mode {
            case .dfu:
                dfuContent
            case .recovery:
                Text("This HomePod is in recovery mode.").font(.callout)
                // One-click exit (RecoveryControl: setenv auto-boot true, saveenv, reset).
                HStack {
                    Button { model.leaveRecovery(on: device) } label: {
                        Label("Leave recovery", systemImage: "arrow.uturn.forward")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.recovery?.running == true)
                    if let st = model.recovery, st.locationID == device.locationID {
                        if st.running { ProgressView().controlSize(.small) }
                        Text(st.error ?? st.phase).font(.caption).foregroundStyle(st.error == nil ? Color.secondary : Color.red)
                    }
                }
                Text("Sets NVRAM auto-boot=true, saves it and resets; the HomePod boots audioOS (keep it right-side up).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(DFUInstructions.fromRunning)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DFUGuideButton(action: "Restore", preferredLocation: device.locationID,
                               blocker: { model.blocker(for: $0, kind: .restore) },
                               start: { model.startJob(.restore, on: $0) })
                    .controlSize(.small)
            case .audioOS:
                Text("This HomePod is running audioOS and talking to this Mac over USB.").font(.callout)
                Text("Its UDID is in the USB serial, so the Device Log page can watch its log and pull its crash "
                     + "reports, and NAND health can be read below. To restore it: " + DFUInstructions.fromRunning)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DFUGuideButton(action: "Restore", preferredLocation: device.locationID,
                               blocker: { model.blocker(for: $0, kind: .restore) },
                               start: { model.startJob(.restore, on: $0) })
                    .controlSize(.small)
                NANDHealthSection(device: device)
            case .restore, .unknown:
                Text("This HomePod is running (not in DFU mode).").font(.callout)
                Text("To restore it: " + DFUInstructions.fromRunning)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DFUGuideButton(action: "Restore", preferredLocation: device.locationID,
                               blocker: { model.blocker(for: $0, kind: .restore) },
                               start: { model.startJob(.restore, on: $0) })
                    .controlSize(.small)
                NANDHealthSection(device: device)
            }
        }
    }

    private func pickAndRestoreSysCfg(_ device: ConnectedDevice) {
        let panel = NSOpenPanel()
        panel.title = "Choose a SysCfg dump"
        panel.allowedContentTypes = []
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            // A 0-byte "baseline" was once mistaken for a backup on the bench
            // (R55.4); refuse it before the model even sees it.
            let verdict = SysCfgBackupFile.inspect(at: url)
            guard verdict.isUsable else {
                let alert = NSAlert()
                alert.messageText = "That file can't be used as a SysCfg backup"
                alert.informativeText = verdict.summary
                alert.runModal()
                return
            }
            model.restoreSysCfg(on: device, from: url)
        }
    }

    @ViewBuilder private var dfuContent: some View {
        let ib = device.iboot
        if let ib, !ib.isA8 {
            Label("This doesn't look like a 1st-gen HomePod (chip \(ib.cpid.map { String(format: "0x%X", $0) } ?? "?")). This app only restores the original HomePod.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        } else if let ib, let why = A8BoardGate.bootBlocker(ib) {
            // Same A8 chip, different product (or a board id we don't know).
            Label(why, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        } else if let record = model.healthRecord(for: device),
                  record.assessment == .partiallyFunctional || record.assessment == .partsOnly {
            // Board has known hardware issues — show tailored UI
            healthAwareDFUContent(record: record)
        } else {
            normalDFUContent
        }
    }

    /// Normal DFU content for healthy / unknown boards.
    @ViewBuilder private var normalDFUContent: some View {
        if let ib = device.iboot, let note = A8BoardGate.boardNote(ib) {
            Label(note, systemImage: "info.circle.fill")
                .foregroundStyle(.orange).font(.callout)
        }
        if device.speed == 0 || device.speed == 1 {
            Label("Connected at USB full speed. That usually means the adapter isn't sitting flat — the restore may fail. Try re-seating it.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        }
        Label("Turn the HomePod right-side up before you click Restore — it reboots during the restore.",
              systemImage: "arrow.uturn.up.circle.fill")
            .foregroundStyle(.orange).font(.callout)
        let blocker = model.blocker(for: device, kind: .restore)
        Text(blocker ?? "Ready to restore. This erases the HomePod and installs \(model.selectedFirmware?.info.productVersion ?? "the selected") software.")
            .font(.callout)
            .foregroundStyle(blocker == nil ? Color.primary : Color.orange)
        HStack {
            Button {
                model.startJob(.restore, on: device)
            } label: {
                Label("Restore", systemImage: "arrow.counterclockwise")
                    .frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(blocker != nil)

            Menu("Check health") {
                Button("Quick check (30 seconds)") { model.startJob(.quickCheck, on: device) }
                    .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                Button("Boot test — doesn't erase (2–3 minutes)") { model.startJob(.bootTest, on: device) }
                    .disabled(model.blocker(for: device, kind: .bootTest) != nil)
                Divider()
                Button("Pull diagnostics (panic log)…") { model.pullDiagnostics(on: device) }
                    .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                if model.showAdvanced {
                    Divider()
                    Picker("Boot mode", selection: $model.syscfgBootMode) {
                        ForEach(SysCfgBootMode.allCases.filter(\.isVisible)) { Text($0.title).tag($0) }
                    }
                    Text(model.syscfgBootMode.blurb)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if model.syscfgBootMode.usesSSH {
                        Button("Read SysCfg (SSH)") { model.readSysCfg(on: device) }
                            .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                        Button("Restore SysCfg from dump…") { pickAndRestoreSysCfg(device) }
                            .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                    } else {
                        Button("Boot Factory DIAGS") { model.bootFactoryDiags(on: device) }
                            .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                        Text("After DIAGS boots, open DIAGS Shell in the sidebar\nand connect your USB-to-serial adapter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                    Button("Boot Nicotine (Linux)") { model.bootNicotine(reveal: true) }
                        .disabled(model.nicotine.isBusy)
                }
            }
            .fixedSize()
            .controlSize(.large)

            DFUGuideButton(action: "Restore", preferredLocation: device.locationID,
                           blocker: { model.blocker(for: $0, kind: .restore) },
                           start: { model.startJob(.restore, on: $0) })
                .controlSize(.large)
        }
    }

    /// DFU content for boards with known hardware faults — shows available boot
    /// options and explains what's going on in plain language.
    @ViewBuilder private func healthAwareDFUContent(record: BoardHealthRecord) -> some View {
        // Plain-language summary of what's wrong
        VStack(alignment: .leading, spacing: 6) {
            if record.sep == .dead && (record.nand == .failed || record.nand == .degraded) {
                Label("This HomePod's security chip and storage both have problems", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text("It can't run normal HomePod software, but it can still boot into diagnostics or run Linux from memory.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if record.sep == .dead {
                Label("This HomePod's security chip isn't working", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text("Normal HomePod software can't be installed because the security chip (SEP) rejects its firmware. But DFU, diagnostics, SSH, and Linux still work.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if record.nand == .failed {
                Label("This HomePod's storage chip has failed", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text("The flash storage isn't responding. Anything that needs to save data won't work, but you can still boot into diagnostics or run Linux from memory.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if record.nand == .degraded {
                Label("This HomePod's storage has errors", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text("The flash storage is showing errors but may still be partially usable. A restore with reformatting might work.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }

        Divider()

        // Boot options based on health
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Available options").font(.callout.weight(.semibold))
                Spacer()
                DFUGuideButton(action: "Restore or Boot", preferredLocation: device.locationID).controlSize(.small)
            }
            let options = record.bootOptions
            ForEach(options) { opt in
                BootOptionRow(option: opt, device: device)
            }
        }

        Divider()

        // Always offer re-check and advanced menu
        HStack {
            Menu("Re-check health") {
                Button("Quick check (30 seconds)") { model.startJob(.quickCheck, on: device) }
                    .disabled(model.blocker(for: device, kind: .quickCheck) != nil)
                Button("Boot test (2-3 minutes)") { model.startJob(.bootTest, on: device) }
                    .disabled(model.blocker(for: device, kind: .bootTest) != nil)
                Divider()
                Button("Clear diagnosis and start fresh") {
                    if let ecid = device.iboot?.ecid {
                        model.clearBoardHealth(ecid: ecid)
                    }
                }
            }
            .controlSize(.small)

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: "wrench.adjustable.fill").font(.caption)
                Link("Nic's Fix can repair this", destination: Links.website)
            }
            .font(.caption)
        }
    }
}

/// A single boot option row with an action button.
struct BootOptionRow: View {
    let option: BootOption
    let device: ConnectedDevice
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: option.icon)
                .foregroundStyle(option.available ? Color.accentColor : Color.secondary)
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(option.available ? .primary : .secondary)
                Text(option.available ? option.description : (option.unavailableReason ?? option.description))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if option.available {
                Button(actionLabel) { performAction() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canPerform)
            } else {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .help(option.unavailableReason ?? "Not available")
            }
        }
        .padding(.vertical, 2)
    }

    private var actionLabel: String {
        switch option.id {
        case "restore", "restore-reformat": return "Restore"
        case "sshrd":   return "Boot"
        case "diags":   return "Boot"
        case "linux":   return "Boot"
        default:        return "Start"
        }
    }

    private var canPerform: Bool {
        switch option.id {
        case "restore", "restore-reformat":
            return model.blocker(for: device, kind: .restore) == nil
        case "sshrd":
            return model.blocker(for: device, kind: .quickCheck) == nil
        case "diags":
            return model.blocker(for: device, kind: .quickCheck) == nil
        case "linux":
            // Anything in the way is explained on the Nicotine page.
            return !model.nicotine.isBusy
        default:
            return true
        }
    }

    private func performAction() {
        switch option.id {
        case "restore":
            model.startJob(.restore, on: device)
        case "restore-reformat":
            model.startJob(.restore, on: device)
        case "sshrd":
            model.readSysCfg(on: device)
        case "diags":
            model.bootFactoryDiags(on: device)
        case "linux":
            // Nicotine: boot-linux.sh run natively (AppModelNicotine.swift). The
            // progress and the running pod are shown on the Nicotine page.
            model.bootNicotine(reveal: true)
        default:
            break
        }
    }
}

// MARK: - Job running / finished

struct JobCard: View {
    let slot: Slot
    @ObservedObject var state: JobState
    @EnvironmentObject var model: AppModel
    @State private var showLog = false
    @State private var confirmCancel = false
    @State private var copied = false

    private var snap: RestoreJob.Snapshot { state.snapshot }

    var body: some View {
        Card(tint: tint) {
            DeviceHeader(device: slot.device, locationID: slot.locationID, jobRunning: state.isRunning)
            switch snap.outcome {
            case .running: running
            case .succeeded: succeeded
            case .failed(_, let message): failed(message)
            case .cancelled: cancelled
            }
            HStack {
                Button { showLog = true } label: { Label("Log", systemImage: "text.alignleft") }
                Button {
                    model.copyToClipboard(model.supportReport(for: slot))
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: { Label(copied ? "Copied!" : "Copy support info", systemImage: copied ? "checkmark" : "doc.on.doc") }
                Spacer()
                if state.isRunning {
                    Button("Stop", role: .destructive) { confirmCancel = true }
                } else {
                    if slot.device?.mode == .dfu {
                        if snap.kind != .restore {
                            Button("Restore now") { model.retry(slot, as: .restore) }
                                .buttonStyle(.borderedProminent)
                        }
                        Button(snap.outcome == .succeeded ? "Run again" : "Try again") { model.retry(slot) }
                    }
                    Button("Dismiss") { model.dismiss(slot) }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .sheet(isPresented: $showLog) { LogSheet(slot: slot, state: state) }
        .confirmationDialog("Stop this \(snap.kind.title.lowercased())?", isPresented: $confirmCancel) {
            Button("Stop", role: .destructive) { model.cancel(state) }
        } message: {
            Text("The HomePod won't be damaged, but you'll need to start over.")
        }
    }

    private var tint: Color? {
        switch snap.outcome {
        case .succeeded: return .green
        case .failed: return .red
        default: return nil
        }
    }

    // MARK: running

    @ViewBuilder private var running: some View {
        HStack {
            Text(snap.kind == .restore ? snap.phase.title : snap.kind.title).font(.title3.weight(.semibold))
            Spacer()
            Text(elapsed).monospacedDigit().foregroundStyle(.secondary).font(.caption)
        }
        if snap.phase == .waiting, let fw = state.job.firmware, let p = model.preparing[fw.id] {
            ProgressView(value: p)
            Text("Unpacking firmware — one time only, about a minute (\(Int(p * 100))%)")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            ProgressView(value: snap.overallProgress)
            Text(snap.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        if snap.kind != .quickCheck {
            PhaseChecklist(snapshot: snap)
        }
        if snap.phase >= .booting {
            Label("Don't touch the HomePod, adapter or cable until this finishes.", systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(.orange)
        }
        let notes = snap.issues.filter { $0.severity == .normal }
        if !notes.isEmpty {
            ForEach(notes) { n in
                Label("\(n.title): \(n.explanation)", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var elapsed: String {
        let end = snap.finishedAt ?? Date()
        return ByteFormat.duration(end.timeIntervalSince(snap.startedAt))
    }

    // MARK: finished

    @ViewBuilder private var succeeded: some View {
        switch snap.kind {
        case .restore:
            Label("Restore complete!", systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold)).foregroundStyle(.green)
            Text("It may look like it's boot-looping right now — that's expected. Finish up in this order:")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Label("Unplug power from the HomePod", systemImage: "1.circle.fill")
                Label("Unplug the USB cable", systemImage: "2.circle.fill")
                Label("Remove the adapter", systemImage: "3.circle.fill")
                Label("Plug in power and set it up in the Home app", systemImage: "4.circle.fill")
            }
            .font(.callout)
            Text("Tip: after setup, let the HomePod update itself from the Home app.")
                .font(.caption).foregroundStyle(.secondary)
            if state.job.firmware?.info.buildVersion == IPSWBuilder13.build {
                // R47.0 / R51.0: a 13.4.8 pod with network OTA'd itself to
                // 24K157 in 17 minutes. For a research pod the tip above is
                // the wrong advice, so say the opposite right under it.
                Banner(icon: "wifi.slash", text: IPSWBuilder13.researchNote, tint: .orange)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            HardwareSummary(hardware: snap.hardware)
        case .quickCheck:
            Label("Quick check passed", systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold)).foregroundStyle(.green)
            HealthChecklist(device: slot.device, snapshot: snap)
        case .bootTest:
            Label("Boot test passed", systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold)).foregroundStyle(.green)
            HealthChecklist(device: slot.device, snapshot: snap)
            Text("Nothing was erased. Unplug power to leave restore mode.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func failed(_ message: String) -> some View {
        let issue = snap.primaryIssue
        Label(issue?.title ?? "Something went wrong", systemImage: "xmark.octagon.fill")
            .font(.title3.weight(.semibold)).foregroundStyle(.red)
        Text(issue?.explanation ?? message).font(.callout)
        if let issue, !issue.suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("What to try:").font(.callout.weight(.semibold))
                ForEach(Array(issue.suggestions.enumerated()), id: \.offset) { _, s in
                    Label(s, systemImage: "arrow.right.circle").font(.callout)
                }
            }
        }
        if issue?.isHardware == true {
            // Show what the user CAN do with this board based on detected faults
            let ecid = state.job.ecid
            if let record = model.boardHealth[ecid],
               record.assessment != .unknown && record.assessment != .fullyFunctional {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("What you can still do with this HomePod:").font(.callout.weight(.semibold))
                    ForEach(record.bootOptions.filter(\.available)) { opt in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: opt.icon).foregroundStyle(.green).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(opt.title).font(.callout.weight(.medium))
                                Text(opt.description).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("Dismiss this card and reconnect in DFU to see these options.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Image(systemName: "wrench.adjustable.fill")
                Text("Looks like a hardware problem.")
                Link("Nic's Fix can repair it →", destination: Links.website)
            }
            .font(.callout)
        }
        Text("Stopped at: \(snap.phase.title)").font(.caption).foregroundStyle(.secondary)
        HStack {
            Text("Still stuck?").font(.caption)
            Link("Ask on Discord", destination: model.discordURL).font(.caption)
            Text("— click “Copy support info” and paste it in your message.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var cancelled: some View {
        Label("Stopped", systemImage: "stop.circle.fill").font(.title3.weight(.semibold))
        Text("Unplug power, then USB. Reconnect (USB first, then power) to try again.")
            .font(.callout).foregroundStyle(.secondary)
    }
}

/// ✓/• list of the restore steps.
struct PhaseChecklist: View {
    let snapshot: RestoreJob.Snapshot

    var steps: [RestorePhase] {
        snapshot.kind == .bootTest ? [.unlocking, .preparing, .booting] : RestorePhase.visibleSteps
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(steps, id: \.self) { p in
                HStack(spacing: 8) {
                    if p < snapshot.phase {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if p == snapshot.phase {
                        ProgressView().controlSize(.mini).frame(width: 14)
                    } else {
                        Image(systemName: "circle").foregroundStyle(.tertiary)
                    }
                    Text(p.title)
                        .foregroundStyle(p > snapshot.phase ? .secondary : .primary)
                    if p == snapshot.phase, let pp = snapshot.phaseProgress {
                        Text("\(Int(pp * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
        }
    }
}

struct HardwareSummary: View {
    let hardware: HardwareInfo
    var body: some View {
        if !hardware.isEmpty {
            DisclosureGroup("Hardware details") {
                VStack(alignment: .leading, spacing: 2) {
                    if let b = hardware.boardID { Text("Board ID: \(b)\(b == 56 ? " (HomePod)" : "")") }
                    if let c = hardware.chipID { Text("Chip ID: \(c)\(c == 0x7000 ? " (A8)" : "")") }
                    if let p = hardware.productionMode { Text("Production mode: \(p ? "yes" : "no")") }
                    if let n = hardware.nandWaitSeconds { Text("Storage (NAND) responded in \(Int(n))s") }
                }
                .font(.caption.monospaced())
                .padding(.top, 4)
            }
            .font(.caption)
        }
    }
}

struct LogSheet: View {
    let slot: Slot
    @ObservedObject var state: JobState
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(state.snapshot.kind.title) log").font(.title2.weight(.semibold))
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.snapshot.logURL]) }
                Button("Copy support info") { model.copyToClipboard(model.supportReport(for: slot)) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Repeated “ReverseProxy” and “No data to read” lines are normal.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(state.snapshot.recentLines.enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(for: line))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }
                    .padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onAppear { proxy.scrollTo(state.snapshot.recentLines.count - 1, anchor: .bottom) }
                .onChange(of: state.snapshot.recentLines.count) { n in proxy.scrollTo(n - 1, anchor: .bottom) }
            }
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 520)
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("ERROR") { return .red }
        if line.hasPrefix("Status:") || line.hasSuffix(")") && line.first?.isUppercase == true { return .accentColor }
        return .primary
    }
}
