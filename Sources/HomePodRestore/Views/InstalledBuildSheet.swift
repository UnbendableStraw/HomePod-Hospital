import SwiftUI
import AppKit
import HomePodRestoreCore

/// Sheet for "Inspect installed OS": live progress while the ramdisk boots
/// and the inspector runs, then the facts. Presented with
/// `.sheet(item: $model.installed)`. Read-only — the pod-side script mounts
/// everything `-o ro` and unmounts before it answers.
struct InstalledBuildSheet: View {
    let state: InstalledUIState
    /// Live state (the sheet item is only a presentation snapshot).
    private var current: InstalledUIState { model.installed ?? state }
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    private var subtitle: String {
        if let serial = current.report?.serial { return "HomePod • \(serial)" }
        return current.ecid == 0 ? "HomePod • booted into the ramdisk" : "HomePod • ID \(current.ecidShort)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "internaldrive").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Installed OS").font(.title2.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if current.running {
                runningView
            } else if let err = current.error {
                Label("Couldn't inspect the installed OS", systemImage: "xmark.octagon.fill")
                    .font(.headline).foregroundStyle(.red)
                Text(err).font(.callout).fixedSize(horizontal: false, vertical: true)
                if !current.log.isEmpty { logTail }
            } else if let report = current.report {
                InstalledBuildReportView(report: report)
            }

            Spacer(minLength: 0)
            HStack {
                if !current.running {
                    Text("Read-only — nothing was written to the HomePod.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(current.running ? "Cancel" : "Done") { model.dismissInstalled(); dismiss() }
                    .keyboardShortcut(current.running ? .cancelAction : .defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 640)
    }

    // MARK: running

    @ViewBuilder private var runningView: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(current.phase == .working ? "Reading NVRAM, the snapshot list and the build identity" : current.phase.title).font(.headline)
        }
        if (model.syscfgBootMode == .sshrd || model.syscfgBootMode == .diags) && current.phase <= .connecting {
            Text("The HomePod should be right-side up for this. If it's still upside down, turn it over now.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        logTail
    }

    private var logTail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(current.log.suffix(200).enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }.padding(8)
            }
            .frame(minHeight: 150)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onChange(of: current.log.count) { _ in proxy.scrollTo(min(current.log.count, 200) - 1, anchor: .bottom) }
        }
    }
}

/// The facts: summary card, update history, obliteration / setup state, the
/// boot snapshot with the live-vs-snapshot table, breadcrumbs and raw NVRAM
/// (both collapsed). Self-contained so it can be embedded outside the sheet.
struct InstalledBuildReportView: View {
    let report: InstalledBuildReport
    @EnvironmentObject var model: AppModel
    @State private var copied = false
    @State private var showBreadcrumbs = false
    @State private var showRecoveryBreadcrumbs = false
    @State private var showNVRAM = false
    @State private var showUpdateVolume = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headlineBanner

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    summaryCard
                    updateHistoryCard
                    obliterationCard
                    snapshotCard
                    breadcrumbsCard
                    nvramCard
                }
                .padding(.trailing, 4)
            }

            HStack {
                Button { saveJSON() } label: { Label("Save JSON…", systemImage: "square.and.arrow.down") }
                Button { copySummary() } label: {
                    Label(copied ? "Copied" : "Copy summary", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Spacer()
                if let t = report.timestamp {
                    Text(t.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: banner

    private var tint: Color {
        switch report.overall {
        case .pass: return .green
        case .warn: return .orange
        case .fail: return .red
        case .info: return .secondary
        }
    }

    private var bannerSymbol: String {
        switch report.overall {
        case .pass: return "checkmark.seal.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .info: return "questionmark.circle.fill"
        }
    }

    private var headlineBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: bannerSymbol).font(.title2).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(report.headline).font(.headline)
                if let note = report.note, !note.isEmpty {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.35)))
    }

    // MARK: cards

    private var summaryCard: some View {
        box("What is installed", symbol: "internaldrive") {
            ForEach(Array(report.summaryLines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let build = report.installedBuild, let guess = build.markerGuess {
                Text("Cross-check from the file-count markers: \(guess).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let sv = report.systemVolume, !sv.isMounted {
                Text(sv.tried.map { "Tried: \($0)" } ?? "The System volume could not be mounted on this boot.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var updateHistoryCard: some View {
        box("Update history (NVRAM ota-* keys)", symbol: "arrow.triangle.2.circlepath") {
            if let ota = report.lastOTA {
                row("Last OTA", ota.label)
                if let uuid = ota.uuid { row("OTA UUID", uuid) }
            } else {
                Text(report.nvramAvailable ? "No OTA is recorded in NVRAM." : "NVRAM could not be read on this boot.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            let keys = report.nvramSnapshot.otaKeys
            if !keys.isEmpty {
                Divider()
                ForEach(keys) { v in
                    row(v.name, v.value.isEmpty ? "(empty)" : v.decodedValue)
                }
            }
            Text("The Home app never shows this. `ota-original-os-version` → `ota-os-version` is the last update the pod completed; `ota-result` / `ota-outcome` is how it ended.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var obliterationCard: some View {
        if let d = report.setupDeadlock {
            box("Obliteration / setup state", symbol: "arrow.counterclockwise.circle") {
                Banner(icon: d.partiallySetUp ? "exclamationmark.triangle.fill" : "info.circle",
                       text: d.title,
                       tint: d.partiallySetUp ? .orange : .teal)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(d.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("What you can do").font(.callout.weight(.semibold))
                ForEach(Array(d.whatToDo.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(i + 1).").font(.callout).foregroundStyle(.secondary)
                        Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !d.evidence.isEmpty {
                    Divider()
                    ForEach(Array(d.evidence.enumerated()), id: \.offset) { _, e in
                        Text(e).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("Diagnosis only — this inspector writes nothing. The research off switch is a separate, Advanced-only action.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            box("Obliteration / setup state", symbol: "checkmark.circle") {
                Text(report.nvramAvailable
                     ? "No obliteration is flagged in NVRAM (oblit-begins / obliteration are absent or empty)."
                     : "NVRAM could not be read, so the obliteration flags are unknown.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var snapshotCard: some View {
        box("Boot snapshot", symbol: "camera.on.rectangle") {
            switch report.bootsFrom {
            case .snapshot(let name):
                row("Boots from", "snapshot")
                row("Snapshot", name)
            case .liveVolume:
                row("Boots from", report.rootLiveFSSet ? "live System volume (root-live-fs is set)" : "live System volume (no Apple snapshot)")
            case .unknown:
                row("Boots from", "unknown")
            }
            if let names = report.snapshots?.names, !names.isEmpty {
                row("Snapshots on volume", names.joined(separator: "\n"))
            } else if report.snapshots?.listed == true {
                row("Snapshots on volume", "none")
            } else if let note = report.snapshots?.note {
                row("Snapshots on volume", "not listed (\(note))")
            }
            if let sv = report.systemVolume, let dev = sv.device {
                row("System volume", dev + (sv.isDisk1s1 == false ? " (not disk1s1 on this boot)" : ""))
            }
            if report.live != nil || report.snapshot?.identity != nil {
                Divider()
                comparisonTable
            }
            if let differs = report.liveDiffersFromSnapshot {
                Text(differs
                     ? "The live volume and the snapshot are different builds or different states. Which one the pod boots is the row above."
                     : "Live volume and snapshot match on every marker.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if report.snapshot?.absent == true {
                Text("No Apple snapshot: the live volume is the system (this is the state after a snapshot was removed, or after an OTA settled).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let err = report.snapshot?.error {
                Text("Snapshot not measured: \(err)").font(.caption).foregroundStyle(.secondary)
            }
            if let upd = report.updateVolume {
                DisclosureGroup(isExpanded: $showUpdateVolume) {
                    if upd.mounted == true {
                        if let entries = upd.entries, !entries.isEmpty {
                            Text(entries.joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        } else {
                            Text("Empty — nothing staged.").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Not mounted: \(upd.error ?? "unknown error")").font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("Update volume (\(upd.device ?? "?"))\(upd.entryCount.map { " — \($0) entries" } ?? "")").font(.callout)
                }
            }
        }
    }

    /// Live vs snapshot on the R47.0 markers, with the 17M61 / 24K157
    /// reference figures so a glance says which era each volume is.
    private var comparisonTable: some View {
        let live = report.live
        let snap = report.snapshot?.identity
        return VStack(alignment: .leading, spacing: 4) {
            compareRow("", "Live volume", "Snapshot", "17M61 / 24K157", header: true)
            compareRow("Build", live?.buildLabel ?? "—", snap?.buildLabel ?? snapshotPlaceholder, "13.4.8 / 27.2.1")
            compareRow("/usr/libexec entries", live?.libexecCount.map(String.init) ?? "—", snap?.libexecCount.map(String.init) ?? snapshotPlaceholder, "132 / 227")
            compareRow("/sbin/launchd bytes", live?.launchdBytes.map(String.init) ?? (live?.launchdPresent == false ? "absent" : "—"), snap?.launchdBytes.map(String.init) ?? snapshotPlaceholder, "365776 / 588512")
            compareRow("Exclaves in libexec", live?.exclaves.map(String.init) ?? "—", snap?.exclaves.map(String.init) ?? snapshotPlaceholder, "0 / 2")
            compareRow("LaunchDaemons", live?.launchDaemonsCount.map(String.init) ?? "—", snap?.launchDaemonsCount.map(String.init) ?? snapshotPlaceholder, "185 / 299")
            compareRow("launchd cache", cacheLabel(live), snap.map { cacheLabel($0) } ?? snapshotPlaceholder, "mrm.plist / xpc/launchd.plist")
            compareRow("mobile_obliterator", presence(live?.obliteratorPresent, renamed: live?.obliteratorRenamed), snap.map { presence($0.obliteratorPresent, renamed: $0.obliteratorRenamed) } ?? snapshotPlaceholder, "")
            compareRow("MSUEarlyBootTask", presence(live?.msuEarlyBootPresent, renamed: live?.msuEarlyBootRenamed), snap.map { presence($0.msuEarlyBootPresent, renamed: $0.msuEarlyBootRenamed) } ?? snapshotPlaceholder, "")
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private var snapshotPlaceholder: String {
        if report.snapshot?.absent == true { return "no snapshot" }
        return "—"
    }

    private func cacheLabel(_ id: BuildIdentity?) -> String {
        guard let id else { return "—" }
        if let c = id.launchdCache {
            if c.hasSuffix("mrm.plist") { return "mrm.plist (\(id.mrmPlistBytes ?? 0) B)" }
            return "xpc/launchd.plist (\(id.xpcLaunchdPlistBytes ?? 0) B)"
        }
        return "none"
    }

    private func presence(_ present: Bool?, renamed: Bool?) -> String {
        switch (present, renamed) {
        case (true, true): return "present + .nicsfix-orig"
        case (true, _): return "present"
        case (false, true): return "renamed (.nicsfix-orig)"
        case (false, _): return "absent"
        default: return "—"
        }
    }

    private func compareRow(_ label: String, _ a: String, _ b: String, _ ref: String, header: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).frame(width: 150, alignment: .leading)
            Text(a).frame(width: 130, alignment: .leading)
            Text(b).frame(width: 130, alignment: .leading)
            Text(ref).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .fontWeight(header ? .semibold : .regular)
        .textSelection(.enabled)
    }

    @ViewBuilder private var breadcrumbsCard: some View {
        let trail = report.breadcrumbs
        let recovery = report.recoveryBreadcrumbs
        if !trail.isEmpty || !recovery.isEmpty {
            box("iBoot breadcrumbs", symbol: "point.topleft.down.curvedto.point.bottomright.up") {
                if let done = report.lastBootCompleted {
                    row("Last boot", done ? "completed (trail ends with <DONE> <COMMIT>)" : "trail does not end with <DONE>")
                }
                if report.bootsInTrail > 0 { row("Boots in trail", String(report.bootsInTrail)) }
                if !trail.isEmpty {
                    DisclosureGroup(isExpanded: $showBreadcrumbs) {
                        trailView(trail)
                    } label: { Text("boot-breadcrumbs (\(trail.count) tokens)").font(.callout) }
                }
                if !recovery.isEmpty {
                    DisclosureGroup(isExpanded: $showRecoveryBreadcrumbs) {
                        trailView(recovery)
                    } label: { Text("recovery-breadcrumbs (\(recovery.count) tokens)").font(.callout) }
                }
                Text("Best-effort decoding: image loads name their four-character type (rdsk, rkrn, sepi…); other codes are iBoot stage markers that are not decoded.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func trailView(_ entries: [BreadcrumbEntry]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(entries) { e in
                HStack(alignment: .top, spacing: 8) {
                    Text(e.raw).frame(width: 160, alignment: .leading)
                    Text(e.meaning).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
            }
        }
        .padding(.top, 4)
    }

    private var nvramCard: some View {
        box("NVRAM", symbol: "memorychip") {
            if report.nvramAvailable {
                let ours = report.nvramSnapshot.ourKeys
                if !ours.isEmpty {
                    ForEach(ours) { v in row(v.name, v.value.isEmpty ? "(empty)" : v.value) }
                    Divider()
                }
                DisclosureGroup(isExpanded: $showNVRAM) {
                    ScrollView {
                        Text(report.nvram?.raw ?? report.nvramSnapshot.text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 240)
                } label: {
                    Text("Raw nvram -p (\(report.nvram?.count ?? report.nvramSnapshot.variables.count) variables)").font(.callout)
                }
            } else {
                Text("NVRAM could not be read on this boot.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: pieces

    private func box<Content: View>(_ title: String, symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary)
                Text(title).font(.headline)
                Spacer()
            }
            Divider()
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 170, alignment: .leading)
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    // MARK: actions

    private func saveJSON() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = report.suggestedFileName + ".json"
        panel.canCreateDirectories = true
        panel.title = "Save the installed-OS report"
        if panel.runModal() == .OK, let url = panel.url {
            if let err = model.saveInstalledReport(report, to: url) {
                let alert = NSAlert()
                alert.messageText = "Couldn't save the report"
                alert.informativeText = err
                alert.runModal()
            }
        }
    }

    private func copySummary() {
        model.copyToClipboard(model.installedSummaryText(report))
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}
