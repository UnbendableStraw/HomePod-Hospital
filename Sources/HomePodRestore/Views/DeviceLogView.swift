import SwiftUI
import AppKit
import HomePodRestoreCore

/// Log Viewer: the pod's own device log, live over USB or read back from a
/// saved .logarchive, with the same filter profiles tools/podlog uses.
///
/// The counts under the filter bar are the point of the screen as much as the
/// lines are: a diagnostic filter you cannot see the shape of is a filter you
/// cannot trust. Everything hidden is still in the buffer and in the raw file,
/// and "Show everything" is one click away.
struct DeviceLogView: View {
    @ObservedObject private var log = DeviceLogModel.shared
    @EnvironmentObject var model: AppModel
    @State private var savingProfile = false
    @State private var newProfileName = ""

    /// The pods on USB that are booted into audioOS (0x12AC / 0x12B0 with a
    /// UDID serial, R46.2) — the only ones a lockdown log can come from.
    private var bootedPods: [ConnectedDevice] { log.bootedPods(in: model.devices) }
    private var udidToUse: String? { log.udidToUse(from: model.devices) }

    var body: some View {
        // Same shape as every other page: a vertical ScrollView around a
        // leading VStack. The log pane itself has a fixed height (see logCard)
        // so nothing on this page asks the split view for an unbounded size —
        // that was what pushed the whole page out of view.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Device Log",
                           subtitle: "Watch a booted HomePod's log over USB, or open a saved .logarchive.") {
                    HStack {
                        if log.isRunning {
                            Button("Stop") { log.stop() }
                        } else {
                            if bootedPods.count > 1 {
                                Picker("Pod", selection: $log.selectedUDID) {
                                    ForEach(bootedPods) { pod in
                                        Text(podLabel(pod)).tag(pod.udid)
                                    }
                                }
                                .frame(maxWidth: 260)
                                .help("Which booted HomePod to watch. Each is named by the short form of its UDID.")
                            }
                            Button {
                                log.startLive(udid: udidToUse)
                            } label: {
                                Label("Watch live", systemImage: "dot.radiowaves.left.and.right")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Button { log.pullCrashReports(udid: udidToUse) } label: {
                            Label("Pull crash reports", systemImage: "ladybug")
                        }
                        .disabled(log.crashReports?.running == true)
                        .help("Copy the pod's crash reports to this Mac (idevicecrashreport, keeping the pod's copies) "
                              + "and read each one's termination reason. CODESIGNING = AMFI killed it.")
                        Button { log.openSavedCapture() } label: {
                            Label("Open saved log…", systemImage: "folder")
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    statusCard
                    if log.showsBootCoverageWarning {
                        Banner(icon: "exclamationmark.triangle.fill", text: log.bootCoverage.note, tint: .orange)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    if let note = log.note {
                        Banner(icon: "info.circle.fill", text: note, tint: .blue,
                               actionTitle: "OK", action: { log.note = nil })
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    filterCard
                    logCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
                .sheet(item: $log.crashReports) { _ in CrashReportSheet() }
            }
        }
        .sheet(isPresented: $savingProfile) { saveProfileSheet }
        .onAppear { log.reloadProfiles() }
    }

    /// "AudioAccessory 0x12AC …c827f9dd (USB 20-1)"
    private func podLabel(_ pod: ConnectedDevice) -> String {
        var s = pod.productName
        s += String(format: " 0x%04lX", pod.productID)
        if let short = pod.udidShort { s += " " + short }
        s += " (" + pod.portLabel + ")"
        return s
    }

    // MARK: Status

    private var statusCard: some View {
        Card(tint: statusTint) {
            HStack(spacing: 12) {
                Circle().fill(log.statusColor).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(log.statusTitle).font(.headline)
                    if let detail = log.statusDetail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if let raw = log.rawLogURL {
                    Button { log.revealRawLog() } label: {
                        Label("Raw copy", systemImage: "doc.text.magnifyingglass")
                    }
                    .help("Every line, unfiltered, as it arrived: \(raw.path)")
                }
            }
            if let note = log.backendNote {
                Text(note)
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            podsRow
            if case .idle = log.status, log.entries.isEmpty {
                Text("The pod has to be booted into audioOS and paired with this Mac "
                     + "(`pymobiledevice3 lockdown pair`, or libimobiledevice's `idevicepair pair` for the "
                     + "idevicesyslog fallback). A pod in DFU or in the SSH ramdisk "
                     + "doesn't speak lockdown — use the DIAGS Shell or the serial console for those.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What the USB monitor sees right now, so "no pod" and "pod in the wrong
    /// mode" are told apart before anything is pressed. A booted pod is named
    /// by product ID and the short form of its UDID (R46.2/R46.3).
    @ViewBuilder private var podsRow: some View {
        let pods = bootedPods
        if pods.isEmpty {
            let others = model.devices.filter { !$0.mode.isBootedOS }
            if !others.isEmpty {
                Text("On USB: " + others.map { "\($0.mode.displayName) (\($0.portLabel))" }.joined(separator: ", ")
                     + " — none of these is booted into audioOS, so there is no lockdown log to read yet.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "hifispeaker.fill").foregroundStyle(Color.accentColor)
                Text("Booted: " + pods.map(podLabel).joined(separator: " · "))
                    .lineLimit(2)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(pods.map { "\($0.mode.displayName) — UDID \($0.udid ?? "?")" }.joined(separator: "\n"))
        }
    }

    private var statusTint: Color? {
        switch log.status {
        case .streaming: return .green
        case .failed: return .red
        case .waiting: return .orange
        default: return nil
        }
    }

    // MARK: Filters

    private var filterCard: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.secondary)
                TextField("Search everything in the buffer", text: $log.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Picker("Level", selection: $log.minLevel) {
                    Text("Every level").tag(DeviceLogLevel?.none)
                    ForEach([DeviceLogLevel.info, .notice, .error, .fault], id: \.self) { level in
                        Text(level.title + " and up").tag(DeviceLogLevel?.some(level))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
                Toggle("Only highlighted", isOn: $log.onlyMarked)
                    .toggleStyle(.checkbox)
                Spacer()
                Button { savingProfile = true } label: {
                    Label("Save as profile…", systemImage: "square.and.arrow.down")
                }
                .disabled(log.selectedProfiles.isEmpty && log.search.isEmpty && !log.onlyMarked)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(log.profiles) { profile in
                        ProfileChip(profile: profile,
                                    selected: log.selectedProfiles.contains(profile.name)) {
                            log.toggleProfile(profile.name)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            countsRow
        }
    }

    private var countsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("\(log.visible.count.formatted()) shown")
                    .fontWeight(.semibold)
                Text("·").foregroundStyle(.secondary)
                Text("\(log.hiddenLines.formatted()) hidden")
                    .foregroundStyle(log.hiddenLines > 0 ? Color.orange : Color.secondary)
                if !log.hiddenByProcess.isEmpty {
                    Text("(" + log.hiddenByProcess.map { "\($0.id) ×\($0.count.formatted())" }
                        .joined(separator: ", ") + ")")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("Show everything", isOn: $log.showEverything)
                    .toggleStyle(.switch)
                    .help("Ignore every filter and show the raw buffer. Nothing was thrown away.")
            }
            .font(.callout)
            HStack(spacing: 8) {
                Text("\(log.markedLines.formatted()) highlighted")
                Text("·")
                Text("\(log.bufferedLines.formatted()) lines in the buffer of \(log.lifetimeLines.formatted()) seen")
                if log.rolledOff > 0 {
                    Text("· \(log.rolledOff.formatted()) older entries rolled out of memory"
                         + (log.rawLogURL == nil ? "" : " (still in the raw copy)"))
                }
                if log.notDrawn > 0 {
                    Text("· \(log.notDrawn.formatted()) matching lines above the \(log.displayLimit.formatted()) drawn — Save… writes them all")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !log.hiddenByRule.isEmpty && log.hiddenLines > 0 {
                Text("hidden by: " + log.hiddenByRule.map { "\($0.id) ×\($0.count.formatted())" }
                    .joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Text("A line that matters — panic, abort, AMFI or codesigning, sandbox denial, obliteration, "
                 + "setup teardown, build-identity alarm, launchd boot task, APFS mount, MSU, error or fault — "
                 + "is kept even when a filter would hide it.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    // MARK: The log itself

    private var logCard: some View {
        Card {
            HStack {
                Text(log.source?.title ?? "Log").font(.headline)
                Spacer()
                Toggle("Follow", isOn: $log.autoScroll).toggleStyle(.checkbox)
                    .help("Keep scrolling to the newest line")
                Button { log.copyFiltered() } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .disabled(log.entries.isEmpty)
                Button { log.saveFiltered() } label: { Label("Save…", systemImage: "square.and.arrow.down") }
                    .disabled(log.entries.isEmpty)
                Button { log.clear() } label: { Label("Clear", systemImage: "trash") }
                    .disabled(log.entries.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if log.visible.isEmpty {
                            Text(emptyText)
                                .font(.callout).foregroundStyle(.secondary)
                                .padding(8)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(log.visible) { entry in
                            DeviceLogRow(entry: entry).id(entry.id)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 480)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onChange(of: log.visible.last?.id) { newValue in
                    guard log.autoScroll, let newValue else { return }
                    proxy.scrollTo(newValue, anchor: .bottom)
                }
            }
        }
    }

    private var emptyText: String {
        if log.entries.isEmpty {
            return "Nothing yet. Press “Watch live” with a booted, paired HomePod on USB, "
                + "or open a saved .logarchive."
        }
        return "Every line in the buffer is hidden by the filter. "
            + "Turn on “Show everything”, clear the search box, or drop a profile."
    }

    // MARK: Saving a profile

    private var saveProfileSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save this filter as a profile").font(.headline)
            Text("It goes in ~/Library/Application Support/HomePod Hospital/LogProfiles, "
                 + "which tools/podlog reads too, so `podlog --profile <name>` gets the same filter.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name, e.g. nand-swap", text: $newProfileName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { savingProfile = false }
                Button("Save") {
                    log.saveCurrentAsProfile(named: newProfileName)
                    newProfileName = ""
                    savingProfile = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// The result of a crash-report pull: every report with its termination
/// reason, CODESIGNING kills first and badged, and the folder one click away.
private struct CrashReportSheet: View {
    @ObservedObject private var log = DeviceLogModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Crash reports").font(.headline)
                if let udid = log.crashReports?.udid {
                    Text("…" + String(udid.suffix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .help("UDID " + udid)
                }
                Spacer()
                if log.crashReports?.running == true {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { log.cancelCrashReportPull() }
                }
            }
            Text("Pulled with idevicecrashreport -k -e: the pod keeps its copies. A report whose termination "
                 + "namespace is CODESIGNING means AMFI (or the kernel's code-signing enforcement) killed that "
                 + "process — the positive readout for \"did my binary get rejected\". Never infer that from a "
                 + "process being absent in the log.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let state = log.crashReports {
                if let error = state.error {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let result = state.result {
                    resultView(result)
                } else if let last = state.log.last {
                    Text(last).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }

            HStack {
                if let result = log.crashReports?.result {
                    Button { log.revealCrashReports() } label: {
                        Label("Open in Finder", systemImage: "folder")
                    }
                    .help(result.directory.path)
                }
                Spacer()
                Button("Close") { log.dismissCrashReports() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .frame(minHeight: 260)
    }

    @ViewBuilder private func resultView(_ result: CrashReportPullResult) -> some View {
        HStack(spacing: 8) {
            Text("\(result.summaries.count) report\(result.summaries.count == 1 ? "" : "s")")
                .fontWeight(.semibold)
            if result.codeSigningCount > 0 {
                Text("\(result.codeSigningCount) killed by code signing")
                    .fontWeight(.semibold)
                    .foregroundStyle(.purple)
            } else {
                Text("none killed by code signing").foregroundStyle(.secondary)
            }
            Text("· \(result.copied) file\(result.copied == 1 ? "" : "s") copied")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        if result.summaries.isEmpty {
            Text("The pod had no crash reports to give (or they were already moved off it). "
                 + "On a pod that has just been restored that is normal.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.summaries) { report in
                        CrashReportRow(report: report) { log.openCrashReport(report) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
        }
    }
}

private struct CrashReportRow: View {
    let report: CrashReportSummary
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if report.isCodeSigning {
                Text("CODESIGNING")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.25)))
                    .help("terminationReasonNamespace CODESIGNING: AMFI rejected this binary's signature and killed it.")
            } else if report.isPanic {
                badge("PANIC", .red)
            } else if report.isJetsam {
                badge("JETSAM", .orange)
            } else if report.isResourceLimit {
                badge("RESOURCE", .orange)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(report.headline)
                    .font(.callout)
                    .foregroundStyle(report.isCodeSigning ? Color.purple : Color.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(report.file.lastPathComponent + (report.bugType.isEmpty ? "" : " · bug_type \(report.bugType)"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Open", action: open)
                .controlSize(.small)
                .help(report.file.path)
        }
    }

    private func badge(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(tint.opacity(0.25)))
    }
}

private struct ProfileChip: View {
    let profile: DeviceLogProfile
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark").font(.caption2) }
                Text(profile.name)
                if !profile.isBuiltIn {
                    Image(systemName: "person.crop.circle").font(.caption2)
                        .help("Your own profile")
                }
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(selected ? Color.accentColor.opacity(0.22)
                                                : Color.secondary.opacity(0.12)))
            .overlay(Capsule().strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear))
        }
        .buttonStyle(.plain)
        .help(profile.summary)
    }
}

private struct DeviceLogRow: View {
    let entry: DeviceLogEntry

    /// One very long Text is slow to lay out; Copy and Save… have it all.
    private static let messageLimit = 2_000

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.clock)
                .foregroundStyle(.secondary)
            Text(entry.level.tag)
                .foregroundStyle(levelColor)
            Text(who)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
            if !entry.marks.isEmpty {
                Text(entry.marks.labels.joined(separator: "/"))
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3)
                        .fill((entry.marks.tint ?? .secondary).opacity(0.22)))
            }
            Text(shownMessage)
                .foregroundStyle(entry.marks.tint ?? .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private var who: String {
        let name = entry.process.isEmpty ? "—" : entry.process
        if entry.image.isEmpty || entry.image == entry.process { return name }
        return "\(name){\(entry.image)}"
    }

    private var shownMessage: String {
        let body = entry.body
        if body.count <= Self.messageLimit { return body }
        return String(body.prefix(Self.messageLimit))
            + "… (\(body.count - Self.messageLimit) more characters — Copy/Save have the lot)"
    }

    private var levelColor: Color {
        switch entry.level {
        case .fault, .error: return .red
        case .info: return .teal
        case .debug: return .secondary
        default: return .primary
        }
    }
}

extension DeviceLogMark {
    /// Colour for the most serious thing this line is.
    var tint: Color? {
        if contains(.panic) || contains(.fault) { return .red }
        if contains(.abort) || contains(.error) { return .orange }
        if contains(.codeSigning) || contains(.sandbox) { return .purple }
        if contains(.obliteration) || contains(.buildIdentity) { return .pink }
        if contains(.setup) { return .indigo }
        if contains(.bootTask) { return .teal }
        if contains(.apfs) { return .yellow }
        if contains(.softwareUpdate) { return .green }
        return nil
    }
}
