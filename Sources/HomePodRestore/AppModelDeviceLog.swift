import Foundation
import SwiftUI
import AppKit
import HomePodRestoreCore

// The Log Viewer's state. Deliberately its own object rather than more
// properties on AppModel: the stream has to keep running while the tech looks
// at another page, and nothing else in the app needs to see it.
//
// Three rules from the bench shape this:
//   * Filtering never loses data. Everything that arrives stays in the
//     unfiltered buffer (and, live, in a raw file on disk), what a filter hides
//     is counted and shown, and "Show everything" is one click away.
//   * A pod mid-restore drops off USB constantly. That is not an error: the
//     streamer waits and reconnects, and the view says so plainly.
//   * Silence is not evidence. A capture that lacks the boot's own marker
//     lines is flagged (archive lag, 2026-11-26 04:50), the backend that
//     produced the lines is named (R46.4), and "did AMFI kill it" is answered
//     by pulling the crash report, not by noticing a process is missing.

/// "SoundBoard × 217,570" — a line of the "what am I not seeing" readout.
struct DeviceLogHiddenCount: Identifiable, Hashable {
    let id: String
    let count: Int
}

/// One crash-report pull (`idevicecrashreport`), for the sheet. The pull is
/// the positive readout for "did AMFI kill my binary": a report whose
/// termination namespace is CODESIGNING (2026-11-26 04:50, R46.4).
struct CrashReportUIState: Identifiable {
    let id = UUID()
    var running = true
    var udid: String?
    var result: CrashReportPullResult?
    var error: String?
    var log: [String] = []
}

@MainActor
final class DeviceLogModel: ObservableObject {
    /// One per app run, so switching pages does not kill the stream.
    static let shared = DeviceLogModel()

    // MARK: Stream

    @Published private(set) var status: DeviceLogStreamStatus = .idle
    @Published private(set) var source: DeviceLogSource?
    @Published private(set) var rawLogURL: URL?
    /// Which tool is delivering a live stream (pymobiledevice3, or the
    /// idevicesyslog fallback of R46.4). The status line names it.
    @Published private(set) var backend: DeviceLogBackend?
    /// Which booted pod the tech picked when more than one is on USB (its
    /// UDID). nil = whichever lockdown tool finds first.
    @Published var selectedUDID: String?

    // MARK: Boot coverage (the archive-lag rule)
    //
    // Until one of the boot's own markers (`SoundBoard … bootargs is`,
    // `kernel … iBoot version:`) is in the buffer, the view must not let a
    // boot be called quiet: `syslog collect` lags the boot by 5+ minutes and
    // omits its first ~45 s, and a live stream started after the boot has the
    // same hole (2026-11-26 04:50). Accumulated per batch, so it survives the
    // buffer rolling off.

    @Published private(set) var bootCoverage = DeviceLogBootCoverage.empty

    /// The crash-report pull in progress or just finished, for the sheet.
    @Published var crashReports: CrashReportUIState?
    private var crashPuller: CrashReportPull?

    // MARK: Buffers
    //
    // `entries` is the unfiltered buffer; `visible` is what the filter lets
    // through, trimmed to the last `displayLimit` for the list's sake.

    @Published private(set) var entries: [DeviceLogEntry] = []
    @Published private(set) var visible: [DeviceLogEntry] = []

    /// Lines that have arrived since the stream started (buffer roll-off included).
    @Published private(set) var lifetimeLines = 0
    /// Entries dropped off the front of the buffer (still in the raw file).
    @Published private(set) var rolledOff = 0
    /// Counts for what is in the buffer right now, under the current filter.
    @Published private(set) var bufferedLines = 0
    @Published private(set) var hiddenLines = 0
    @Published private(set) var markedLines = 0
    @Published private(set) var hiddenByProcess: [DeviceLogHiddenCount] = []
    @Published private(set) var hiddenByRule: [DeviceLogHiddenCount] = []
    /// Matching entries not drawn because the list is trimmed.
    @Published private(set) var notDrawn = 0

    // MARK: Filter controls

    @Published var selectedProfiles: Set<String> = ["quiet"] { didSet { rebuildFilter() } }
    @Published var search = "" { didSet { rebuildFilter() } }
    @Published var onlyMarked = false { didSet { rebuildFilter() } }
    @Published var minLevel: DeviceLogLevel? = nil { didSet { rebuildFilter() } }
    /// The escape hatch: ignore every filter and show the raw buffer.
    @Published var showEverything = false { didSet { rebuildFilter() } }
    @Published var autoScroll = true
    @Published private(set) var profiles: [DeviceLogProfile] = DeviceLogProfiles.all()
    /// Something worth telling the tech (a saved profile, a bad pattern…).
    @Published var note: String?

    /// How many entries are kept in memory. The raw file on disk keeps the lot.
    private let bufferLimit = 60_000
    /// How many rows the list draws at once.
    let displayLimit = 4_000

    private var filter = DeviceLogProfiles.filter(profiles: DeviceLogProfiles.builtIn.filter { $0.name == "quiet" })
    private var streamer: DeviceLogStreamer?

    private init() {}

    // MARK: Starting and stopping

    var isRunning: Bool { status.isRunning }

    func startLive(udid: String? = nil) {
        start(.live(udid: udid))
    }

    /// Watch one particular pod. A booted pod's USB serial is its UDID
    /// (R46.3), which is what both log tools take as `--udid` / `-u`.
    func startLive(on device: ConnectedDevice) {
        selectedUDID = device.udid
        start(.live(udid: device.udid))
    }

    /// The pods on USB that can deliver a log: booted into audioOS (product
    /// ID 0x12AC or 0x12B0 with a UDID serial, R46.2). DFU, recovery and the
    /// SSH ramdisk don't speak lockdown and are left out.
    func bootedPods(in devices: [ConnectedDevice]) -> [ConnectedDevice] {
        devices.filter { $0.mode.isBootedOS }
    }

    /// The pod `identity` names — a UDID, an ECID or a device serial
    /// (`ConnectedDevice.matches(identity:)`), so a pod can be picked the way
    /// the bench runner's `only` line picks it.
    func device(matching identity: String, in devices: [ConnectedDevice]) -> ConnectedDevice? {
        devices.first { $0.matches(identity: identity) }
    }

    /// The UDID "Watch live" and "Pull crash reports" should use: the picked
    /// pod if it is still on USB, else the only booted pod, else nil (let the
    /// tool choose).
    func udidToUse(from devices: [ConnectedDevice]) -> String? {
        let pods = bootedPods(in: devices)
        if let selectedUDID, pods.contains(where: { $0.udid == selectedUDID }) { return selectedUDID }
        if pods.count == 1 { return pods[0].udid }
        return nil
    }

    func start(_ source: DeviceLogSource) {
        stop()
        clear()
        self.source = source
        self.backend = nil
        let streamer = DeviceLogStreamer(
            source: source,
            onBatch: { [weak self] batch in
                Task { @MainActor [weak self] in self?.append(batch) }
            },
            onStatus: { [weak self] status in
                Task { @MainActor [weak self] in
                    self?.status = status
                    self?.rawLogURL = self?.streamer?.rawLogURL
                    self?.backend = self?.streamer?.backend
                }
            })
        self.streamer = streamer
        status = .starting
        streamer.start()
    }

    func stop() {
        streamer?.stop()
        streamer = nil
        if status.isRunning { status = .idle }
    }

    // MARK: Crash reports

    /// Pulls the pod's crash reports with `idevicecrashreport -k -e` (keep
    /// them on the pod; extract the text of .plist reports) into
    /// `~/Library/Logs/HomePod Hospital/crashreports/<udid>/<timestamp>/`
    /// and reads each one for its termination reason.
    func pullCrashReports(udid: String?) {
        if crashReports?.running == true { return }
        crashReports = CrashReportUIState(udid: udid)
        let puller = CrashReportPull()
        crashPuller = puller
        Task {
            let outcome = await puller.pull(udid: udid) { [weak self] line in
                Task { @MainActor [weak self] in self?.crashReports?.log.append(line) }
            }
            switch outcome {
            case .ok(let result):
                crashReports?.result = result
            case .failed(let why):
                crashReports?.error = why
            }
            crashReports?.running = false
            crashPuller = nil
        }
    }

    func cancelCrashReportPull() {
        crashPuller?.cancel()
    }

    func dismissCrashReports() {
        crashPuller?.cancel()
        crashPuller = nil
        crashReports = nil
    }

    func revealCrashReports() {
        guard let dir = crashReports?.result?.directory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    func openCrashReport(_ report: CrashReportSummary) {
        NSWorkspace.shared.open(report.file)
    }

    func clear() {
        entries.removeAll()
        visible.removeAll()
        lifetimeLines = 0
        rolledOff = 0
        bufferedLines = 0
        hiddenLines = 0
        markedLines = 0
        hiddenByProcess = []
        hiddenByRule = []
        hiddenProcessCounts = [:]
        hiddenRuleCounts = [:]
        shownEntryCount = 0
        notDrawn = 0
        bootCoverage = .empty
    }

    /// Pick a saved capture: a .logarchive bundle, or a text dump of
    /// `pymobiledevice3 syslog live` / `log show`.
    func openSavedCapture() {
        let panel = NSOpenPanel()
        panel.title = "Open a saved HomePod log"
        panel.message = "Choose a .logarchive, or a text file saved from `pymobiledevice3 syslog live`."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        if url.pathExtension.lowercased() == "logarchive" {
            start(.archive(url))
        } else {
            start(.text(url))
        }
    }

    // MARK: Incoming entries

    private func append(_ batch: [DeviceLogEntry]) {
        guard !batch.isEmpty else { return }
        bootCoverage = bootCoverage.merged(with: DeviceLogBootMarkers.coverage(of: batch),
                                           isLive: source?.isLive ?? false)
        for entry in batch {
            lifetimeLines += entry.lineCount
            bufferedLines += entry.lineCount
            if !entry.marks.isEmpty { markedLines += entry.lineCount }
            entries.append(entry)
            switch filter.verdict(for: entry) {
            case .show:
                shownEntryCount += 1
                visible.append(entry)
            case .hidden(let reason):
                hiddenLines += entry.lineCount
                bump(&hiddenProcessCounts, entry.process.isEmpty ? "(none)" : entry.process, entry.lineCount)
                bump(&hiddenRuleCounts, reason, entry.lineCount)
            }
        }
        if entries.count > bufferLimit {
            let drop = entries.count - bufferLimit + bufferLimit / 10
            rolledOff += drop
            entries.removeFirst(min(drop, entries.count))
            recount()
        }
        if visible.count > displayLimit {
            visible.removeFirst(visible.count - displayLimit)
        }
        notDrawn = max(0, shownEntryCount - visible.count)
        publishHiddenTables()
    }

    private var hiddenProcessCounts: [String: Int] = [:]
    private var hiddenRuleCounts: [String: Int] = [:]
    /// Entries in the buffer the filter lets through (more than are drawn).
    private var shownEntryCount = 0

    private func bump(_ table: inout [String: Int], _ key: String, _ by: Int) {
        table[key, default: 0] += by
    }

    private func publishHiddenTables() {
        hiddenByProcess = hiddenProcessCounts.sorted { $0.value > $1.value }.prefix(6)
            .map { DeviceLogHiddenCount(id: $0.key, count: $0.value) }
        hiddenByRule = hiddenRuleCounts.sorted { $0.value > $1.value }.prefix(4)
            .map { DeviceLogHiddenCount(id: $0.key, count: $0.value) }
    }

    // MARK: Filtering

    private func rebuildFilter() {
        let chosen = profiles.filter { selectedProfiles.contains($0.name) }
        if showEverything {
            filter = DeviceLogFilter()
        } else {
            filter = DeviceLogProfiles.filter(profiles: chosen, search: search,
                                              onlyMarked: onlyMarked, minLevel: minLevel)
            let broken = filter.brokenPatterns
            if !broken.isEmpty {
                note = "These filter patterns don't make sense, so they match nothing: "
                    + broken.joined(separator: ", ")
            }
        }
        recount()
    }

    /// Re-run the filter over the whole buffer. Counts always describe the
    /// buffer as it stands, so they can be trusted when read next to it.
    private func recount() {
        var shown: [DeviceLogEntry] = []
        shown.reserveCapacity(min(entries.count, displayLimit * 2))
        hiddenProcessCounts = [:]
        hiddenRuleCounts = [:]
        hiddenLines = 0
        markedLines = 0
        bufferedLines = 0
        for entry in entries {
            bufferedLines += entry.lineCount
            if !entry.marks.isEmpty { markedLines += entry.lineCount }
            switch filter.verdict(for: entry) {
            case .show:
                shown.append(entry)
            case .hidden(let reason):
                hiddenLines += entry.lineCount
                bump(&hiddenProcessCounts, entry.process.isEmpty ? "(none)" : entry.process, entry.lineCount)
                bump(&hiddenRuleCounts, reason, entry.lineCount)
            }
        }
        shownEntryCount = shown.count
        visible = shown.count > displayLimit ? Array(shown.suffix(displayLimit)) : shown
        notDrawn = max(0, shownEntryCount - visible.count)
        publishHiddenTables()
    }

    // MARK: Profiles

    func toggleProfile(_ name: String) {
        if selectedProfiles.contains(name) {
            selectedProfiles.remove(name)
        } else {
            selectedProfiles.insert(name)
        }
    }

    func reloadProfiles() {
        profiles = DeviceLogProfiles.all()
        rebuildFilter()
    }

    /// Save what is on screen as a named profile, for next time and for
    /// tools/podlog, which reads the same folder.
    func saveCurrentAsProfile(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let chosen = profiles.filter { selectedProfiles.contains($0.name) }
        var include: [DeviceLogRule] = []
        var exclude: [DeviceLogRule] = []
        for p in chosen {
            include += p.include
            exclude += p.exclude
        }
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
            include.append(DeviceLogRule(.any, search.trimmingCharacters(in: .whitespaces), isRegex: false))
        }
        let profile = DeviceLogProfile(
            name: trimmed,
            summary: "Saved from the Log Viewer on "
                + DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none),
            include: include, exclude: exclude,
            minLevelRank: minLevel?.rank,
            onlyMarked: onlyMarked || chosen.contains(where: { $0.onlyMarked }))
        do {
            let url = try DeviceLogProfiles.save(profile)
            note = "Saved “\(trimmed)”. It's in \(url.deletingLastPathComponent().path) — "
                + "podlog --profile \(trimmed) uses the same file."
            reloadProfiles()
            selectedProfiles = [trimmed]
        } catch {
            note = "Couldn't save that profile: \(error.localizedDescription)"
        }
    }

    // MARK: Getting log text out

    /// Everything the filter is letting through, whole messages included.
    func filteredText() -> String {
        var out = ""
        for entry in entries where filter.shows(entry) {
            out += entry.exportLine
            out += "\n"
        }
        return out
    }

    func unfilteredText() -> String {
        entries.map(\.exportLine).joined(separator: "\n") + "\n"
    }

    func copyFiltered() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(filteredText(), forType: .string)
    }

    func saveFiltered() {
        let panel = NSSavePanel()
        panel.title = "Save the filtered log"
        panel.nameFieldStringValue = suggestedFileName()
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try filteredText().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            note = "Couldn't save that: \(error.localizedDescription)"
        }
    }

    private func suggestedFileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return "homepod-log-\(f.string(from: Date())).txt"
    }

    func revealRawLog() {
        guard let rawLogURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([rawLogURL])
    }

    // MARK: Words for the view

    var statusTitle: String {
        switch status {
        case .idle: return source == nil ? "Not watching" : "Stopped"
        case .starting: return "Starting…"
        case .streaming: return source?.isLive == true ? "Watching the HomePod" : "Reading"
        case .waiting: return "Waiting for the HomePod"
        case .finished: return "Finished"
        case .failed: return "Can't read the log"
        }
    }

    var statusDetail: String? {
        switch status {
        case .waiting(let why): return why
        case .failed(let why): return why
        case .streaming, .starting:
            guard let source else { return nil }
            guard source.isLive else { return source.title }
            var detail = backend?.title ?? "starting the log reader"
            if case .live(let udid?) = source, !udid.isEmpty { detail += " · " + udid }
            return detail
        case .finished:
            return source.map(\.title)
        case .idle:
            return nil
        }
    }

    /// Why the fallback backend is the one running — shown under the status
    /// only when it is the fallback, so the tech knows which instrument
    /// produced the lines (R46.4).
    var backendNote: String? {
        guard status.isRunning, source?.isLive == true, backend == .idevicesyslog else { return nil }
        return backend?.note
    }

    /// Show the archive-lag banner: something is in the buffer and none of
    /// it is the start of a boot.
    var showsBootCoverageWarning: Bool {
        !entries.isEmpty && !bootCoverage.hasBootStart && !bootCoverage.note.isEmpty
    }

    var statusColor: Color {
        switch status {
        case .streaming: return .green
        case .starting: return .yellow
        case .waiting: return .orange
        case .failed: return .red
        case .finished, .idle: return .secondary
        }
    }
}
