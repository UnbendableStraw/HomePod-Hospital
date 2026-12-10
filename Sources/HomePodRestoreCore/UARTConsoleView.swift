#if canImport(SwiftUI) && os(macOS)
import AppKit
import Foundation
import SwiftUI

// MARK: - UART Console
//
// A live view of a HomePod's serial console with the opaque `<fileid>:<line>`
// lines decoded in place.
//
// The one rule this screen is built around: the raw line is always on screen,
// exactly as it arrived, and the decode is an annotation underneath it. This is
// a debugging tool — a translation that replaced the original would hide the
// very thing you are trying to read, and the tables only cover the images we
// have analysed, so a decode can be absent or (for a build we do not hold)
// merely file-level. "Raw only" turns the annotations off entirely; there is no
// mode that turns the raw text off.
//
// Self-contained on purpose: it owns its reader and its model, so it can be
// dropped into the sidebar with `UARTConsoleView()` and nothing else.

/// Reads a serial port (or a saved capture) and publishes decoded lines.
@MainActor
public final class UARTConsoleModel: ObservableObject {
    /// Decoded lines, oldest first. The raw text of each is kept verbatim.
    @Published public private(set) var lines: [UARTConsoleLine] = []
    @Published public private(set) var isRunning = false
    @Published public private(set) var status: String = "Not connected."
    @Published public private(set) var error: String?
    /// nil when the shipped tag tables could not be found at all.
    @Published public private(set) var tablesMissing = false
    @Published public private(set) var coverage: String = ""

    @Published public var selectedPort: String = ""
    @Published public var availablePorts: [String] = []
    @Published public var baudRate: Int = 115200
    @Published public var showDecode = true
    @Published public var onlyUndecoded = false
    @Published public var autoscroll = true
    /// The console cannot read CPFM over the wire. Every retail pod is
    /// production-fused (CPFM:03); the box is here to turn the silence note
    /// off when listening to a development unit whose kernel does talk.
    @Published public var productionPod = true
    /// Seconds of nothing after `End of iBootStage2 serial output` — the
    /// silence note shows once this passes `silenceNoteAfter`. Refreshed by
    /// `tick()`, which the view calls every couple of seconds.
    @Published public private(set) var silenceSinceHandoff: TimeInterval?
    public let silenceNoteAfter: TimeInterval = 8

    /// Everything received, untouched, for copying out or saving.
    private let transcript = UARTRawTranscript()
    private var stream: UARTConsoleStream?
    private var reader: Task<Void, Never>?
    private var port: SerialPort?

    /// Keeps the list bounded on a long restore. Nothing is lost silently:
    /// `trimmedLines` is shown, and the raw transcript keeps the text.
    private let maxLines = 100_000
    @Published public private(set) var trimmedLines = 0

    public init() {
        if let s = UARTConsoleStream.bundled() {
            stream = s
            var bits = ["\(s.tagCount) file ids from " + s.coveredImages.joined(separator: ", ")]
            if s.hasContextNotes { bits.append("context notes loaded") }
            if s.hasFatalTable { bits.append("panic sites marked") }
            coverage = bits.joined(separator: " · ")
        } else {
            tablesMissing = true
            coverage = "The tag tables are missing from this build, so lines will pass through undecoded."
            stream = UARTConsoleStream(index: BootLogTagIndex(sites: [:], subsystems: [:], images: []))
        }
        refreshPorts()
    }

    public var displayedLines: [UARTConsoleLine] {
        guard onlyUndecoded else { return lines }
        return lines.filter { line in
            line.tags.contains { $0.match != .exact }
        }
    }

    public var rawText: String { transcript.text }

    /// The note the research turned into a reading rule (R38.3, R46.1): on a
    /// production pod the kernel's serial console is off whatever boot-args
    /// says, so silence after the hand-off is a successful boot. Shown while
    /// the console has been quiet since the marker. nil otherwise.
    public var silenceNote: String? {
        guard productionPod, let quiet = silenceSinceHandoff, quiet >= silenceNoteAfter else { return nil }
        return BootLogDecoder.silenceAfterStage2Note
            + " (Quiet for \(Int(quiet)) s since the hand-off. The console can't see USB — check the "
            + "Restore page or `ioreg` for an AudioAccessory with a 40-hex serial.)"
    }

    /// Build-identity and other alarm lines seen this session, newest last.
    public var alarms: [UARTConsoleLine] { lines.filter { $0.isAlarm } }

    /// Re-evaluates the silence clock. Cheap; the view calls it on a timer.
    public func tick() {
        let quiet = stream?.silenceSinceHandoff()
        if quiet != silenceSinceHandoff { silenceSinceHandoff = quiet }
    }

    public var tagStats: (exact: Int, fileOnly: Int, unplaced: Int) {
        var e = 0, f = 0, u = 0
        for l in lines {
            for t in l.tags {
                switch t.match {
                case .exact: e += 1
                case .fileKnown: f += 1
                case .unknown: u += 1
                }
            }
        }
        return (e, f, u)
    }

    public func refreshPorts() {
        availablePorts = SerialPort.availablePorts()
        if selectedPort.isEmpty || !availablePorts.contains(selectedPort) {
            selectedPort = availablePorts.first ?? ""
        }
    }

    public func clear() {
        lines.removeAll()
        trimmedLines = 0
        transcript.clear()
        error = nil
        stream?.resetBootState()
        silenceSinceHandoff = nil
    }

    /// Opens a saved capture (a `screen` log, a paste) and decodes all of it.
    ///
    /// A UART capture is not always valid UTF-8 — a pod powering on emits a
    /// burst of garbage first — so Latin-1 is the fallback: it maps every byte
    /// to a character and therefore cannot fail or drop anything.
    public func load(capture url: URL) {
        var text: String?
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            text = utf8
        } else if let data = try? Data(contentsOf: url) {
            text = String(data: data, encoding: .isoLatin1)
        }
        guard let text else {
            error = "Could not read \(url.lastPathComponent)."
            return
        }
        ingest(text, resetFirst: true)
        status = "Loaded \(url.lastPathComponent) — \(lines.count) lines."
    }

    public func start() {
        guard !isRunning else { return }
        guard !selectedPort.isEmpty else {
            error = "No serial port selected. Plug in a USB-to-serial adapter and press Rescan."
            return
        }
        error = nil
        let p = SerialPort(path: selectedPort, baudRate: baudRate)
        do {
            try p.open()
        } catch {
            self.error = "Could not open \(selectedPort): \(error.localizedDescription)"
            return
        }
        port = p
        isRunning = true
        status = "Listening on \(selectedPort) at \(baudRate) baud."
        reader = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                var chunk = ""
                do {
                    chunk = try p.readAvailable(wait: 0.25)
                } catch {
                    let message = error.localizedDescription
                    await MainActor.run { self?.readerFailed(message) }
                    return
                }
                if chunk.isEmpty { continue }
                await MainActor.run { self?.ingest(chunk, resetFirst: false) }
            }
        }
    }

    public func stop() {
        reader?.cancel()
        reader = nil
        port?.close()
        port = nil
        if let tail = stream?.flush() { append([tail]) }
        isRunning = false
        status = lines.isEmpty ? "Not connected." : "Stopped — \(lines.count) lines captured."
    }

    private func readerFailed(_ message: String) {
        error = "The serial port stopped: \(message)"
        stop()
    }

    private func ingest(_ text: String, resetFirst: Bool) {
        if resetFirst { clear() }
        transcript.append(text)
        append(stream?.append(text) ?? [])
        if resetFirst, let tail = stream?.flush() { append([tail]) }
    }

    private func append(_ new: [UARTConsoleLine]) {
        guard !new.isEmpty else { return }
        lines.append(contentsOf: new)
        if lines.count > maxLines {
            let drop = lines.count - maxLines
            lines.removeFirst(drop)
            trimmedLines += drop
        }
        tick()
    }
}

/// The console itself: raw text always, decode alongside.
@MainActor
public struct UARTConsoleView: View {
    @StateObject private var model = UARTConsoleModel()
    @State private var expanded: Set<Int> = []

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            controls
            Divider()
            if let error = model.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            readingNotes
            console
        }
        .task {
            while !Task.isCancelled {
                model.refreshPorts()
                model.tick()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("UART Console").font(.title2.bold())
            Text("The serial console of a RELEASE HomePod, with its `<file id>:<line>` "
                 + "lines decoded in place. The raw line is always kept — the decode is "
                 + "only ever added underneath it.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.coverage)
                .font(.caption)
                .foregroundStyle(model.tablesMissing ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("A tagged line is a log call, not a fault — a healthy boot prints dozens. "
                 + "No source FILENAME is ever shown: the id identifies a file, but the "
                 + "path-to-id function has not been recovered, so naming one would be a guess.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(BootLogDecoder.hashLineLegend)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help(BootLogDecoder.hashLineLegend)
            Text("On a production pod (CPFM:03) the kernel never writes to this console, so the "
                 + "capture ends at “\(BootLogDecoder.endOfIBootStage2Marker)” on every good boot. "
                 + "Confirm the boot on USB, not here.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: Notes that change how the capture reads

    @ViewBuilder
    private var readingNotes: some View {
        if let note = model.silenceNote {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(note)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color.green.opacity(0.08))
        }
        if let alarm = model.alarms.last?.notable {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alarm.title).font(.callout.weight(.semibold))
                    Text(alarm.explanation)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Color.orange.opacity(0.10))
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Port", selection: $model.selectedPort) {
                    if model.availablePorts.isEmpty { Text("none found").tag("") }
                    ForEach(model.availablePorts, id: \.self) { p in
                        Text((p as NSString).lastPathComponent).tag(p)
                    }
                }
                .frame(maxWidth: 260)
                .disabled(model.isRunning)

                Picker("Baud", selection: $model.baudRate) {
                    ForEach([115200, 921600, 57600, 9600], id: \.self) { Text("\($0)").tag($0) }
                }
                .frame(maxWidth: 160)
                .disabled(model.isRunning)

                Button(model.isRunning ? "Stop" : "Listen") {
                    if model.isRunning { model.stop() } else { model.start() }
                }
                .keyboardShortcut(.defaultAction)

                Button("Rescan") { model.refreshPorts() }.disabled(model.isRunning)
                Spacer()
            }
            HStack(spacing: 14) {
                Toggle("Show decode", isOn: $model.showDecode)
                Toggle("Only lines I can’t place exactly", isOn: $model.onlyUndecoded)
                Toggle("Follow", isOn: $model.autoscroll)
                Toggle("Production pod (CPFM:03)", isOn: $model.productionPod)
                    .help("Retail pods are production-fused: their kernel never prints to the serial console, "
                          + "so silence after the iBoot hand-off is a good boot. Turn this off for a "
                          + "development unit whose kernel does talk.")
                Spacer()
                Button("Copy raw") { copyRaw() }.disabled(model.rawText.isEmpty)
                Button("Clear") { model.clear() }.disabled(model.lines.isEmpty)
            }
            .toggleStyle(.checkbox)
            .font(.callout)
            HStack(spacing: 12) {
                Text(model.status).font(.caption).foregroundStyle(.secondary)
                let s = model.tagStats
                if s.exact + s.fileOnly + s.unplaced > 0 {
                    Text("tags: \(s.exact) exact · \(s.fileOnly) file only · \(s.unplaced) unplaced")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.trimmedLines > 0 {
                    Text("\(model.trimmedLines) earliest lines scrolled out of the list "
                         + "(still in “Copy raw”)")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: Console

    private var console: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.displayedLines) { line in
                        row(line)
                            .id(line.id)
                    }
                    Color.clear.frame(height: 1).id(-1)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: model.lines.count) { _ in
                guard model.autoscroll else { return }
                withAnimation(.linear(duration: 0.1)) { proxy.scrollTo(-1, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func row(_ line: UARTConsoleLine) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            // THE RAW LINE. Always present, never rewritten.
            Text(line.raw.isEmpty ? " " : line.raw)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(line.isFatal ? Color.red
                                 : (line.isAlarm ? Color.orange
                                    : (line.isBanner ? Color.secondary : Color.primary)))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if model.showDecode, let notable = line.notable {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: notable.isAlarm ? "exclamationmark.triangle.fill" : "flag.checkered")
                        .font(.caption2)
                        .foregroundStyle(notable.isAlarm ? Color.orange : Color.green)
                    Text(notable.title + " — " + notable.explanation)
                        .font(.caption)
                        .foregroundStyle(notable.isAlarm ? Color.orange : Color.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 18)
            }

            if model.showDecode {
                ForEach(line.tags.indices, id: \.self) { i in
                    let tag = line.tags[i]
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: icon(for: tag))
                                .font(.caption2)
                                .foregroundStyle(colour(for: tag))
                            Text(tag.summary)
                                .font(.caption)
                                .foregroundStyle(colour(for: tag))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note = tag.note, !note.sentence.isEmpty {
                            Text(note.sentence)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if expanded.contains(line.id), !tag.exactSites.isEmpty {
                            Text("call sites: " + tag.exactSites.prefix(4)
                                    .map { "\($0.image)@\($0.address)" }
                                    .joined(separator: ", "))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.leading, 18)
                }
                if !line.tags.isEmpty, line.tags.contains(where: { !$0.exactSites.isEmpty }) {
                    Button(expanded.contains(line.id) ? "hide addresses" : "show addresses") {
                        if expanded.contains(line.id) { expanded.remove(line.id) }
                        else { expanded.insert(line.id) }
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                    .padding(.leading, 18)
                }
            }
        }
        .padding(.vertical, line.hasDecode && model.showDecode ? 3 : 0)
    }

    private func icon(for tag: UARTConsoleTag) -> String {
        if tag.isFatal { return "exclamationmark.octagon.fill" }
        if tag.isTooWideForATag { return "questionmark.circle" }
        switch tag.match {
        case .exact: return "arrow.turn.down.right"
        case .fileKnown: return "doc.text"
        case .unknown: return "questionmark.circle"
        }
    }

    private func colour(for tag: UARTConsoleTag) -> Color {
        if tag.isFatal { return .red }
        switch tag.match {
        case .exact: return .accentColor
        case .fileKnown: return .orange
        case .unknown: return .secondary
        }
    }

    private func copyRaw() {
        #if canImport(AppKit)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(model.rawText, forType: .string)
        #endif
    }
}
#endif
