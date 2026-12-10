import Foundation

// Getting the device log out of a HomePod (or out of a saved capture) and into
// entries, with the reconnection behaviour a repair bench needs: a pod that is
// restoring or rebooting drops off USB all the time, which is normal and not an
// error, so the live stream waits for it and picks up again by itself.
//
// `pymobiledevice3` is driven as a command-line tool here; its text output is
// understood by DeviceLogParser, which is checked against 64 MB of real
// `syslog live` output. tools/podlog prefers the pymobiledevice3 *library* when
// it is importable (no text to parse at all) — the app cannot, because it is
// Swift and would have to go through a Python interpreter either way.

public enum DeviceLogSource: Equatable, Sendable {
    /// Live from a pod over USB. `udid` picks one when several are attached.
    case live(udid: String?)
    /// A saved .logarchive, read back through Apple's `log` tool.
    case archive(URL)
    /// A saved text capture of `syslog live` (or of `log show`).
    case text(URL)

    public var isLive: Bool { if case .live = self { return true }; return false }

    public var title: String {
        switch self {
        case .live: return "Live from the HomePod"
        case .archive(let url): return url.lastPathComponent
        case .text(let url): return url.lastPathComponent
        }
    }
}

public enum DeviceLogStreamStatus: Equatable, Sendable {
    case idle
    case starting
    case streaming
    /// Not an error: no pod on USB (or it went away mid-restore). Retrying.
    case waiting(String)
    case finished
    /// Something that will not fix itself; the text says what to do.
    case failed(String)

    public var isRunning: Bool {
        switch self {
        case .starting, .streaming, .waiting: return true
        case .idle, .finished, .failed: return false
        }
    }
}

/// Which tool is delivering the live stream. Two are supported because they
/// fail differently: on 2026-11-27 (R46.4) `pymobiledevice3 syslog` reported
/// "Device is not connected" while libimobiledevice's `ideviceinfo` was
/// answering fine on the same cable — the two stacks keep separate pairing
/// records and usbmux views. The status line always says which one is in use,
/// so a reading is never attributed to the wrong instrument.
public enum DeviceLogBackend: String, Equatable, Sendable {
    case pymobiledevice3
    case idevicesyslog

    /// What the status line shows while streaming.
    public var title: String {
        switch self {
        case .pymobiledevice3: return "pymobiledevice3 syslog live"
        case .idevicesyslog: return "idevicesyslog (libimobiledevice)"
        }
    }

    /// Why this backend is the one running, for the status line.
    public var note: String {
        switch self {
        case .pymobiledevice3:
            return "Streaming through pymobiledevice3."
        case .idevicesyslog:
            return "Streaming through libimobiledevice's idevicesyslog — pymobiledevice3 couldn't see the pod "
                + "(or isn't installed) while lockdownd was answering libimobiledevice (R46.4). "
                + "Same lines, syslog_relay timestamps (no year, no microseconds)."
        }
    }
}

/// Plain-words explanations for the ways talking to a pod fails.
public enum DeviceLogTrouble {
    public static let notInstalled = """
        Neither pymobiledevice3 nor idevicesyslog was found on this Mac. Install one: \
        `python3 -m pip install --user pymobiledevice3` (or `brew install pymobiledevice3`), \
        then check it with `pymobiledevice3 usbmux list`; or `brew install libimobiledevice` \
        for idevicesyslog. A saved .logarchive can still be opened.
        """

    /// pymobiledevice3's way of saying its usbmux layer has no device, which
    /// (R46.4) is not the same as there being no device: check with
    /// libimobiledevice before believing it.
    public static func looksLikeNotConnected(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("device is not connected") || text.contains("nodeviceconnected")
            || text.contains("no device") || text.contains("device not found")
    }

    /// Turn whatever the tool printed into something worth reading. `backend`
    /// picks which tool's commands the advice names.
    public static func explain(output: String, deviceListed: Bool?,
                               backend: DeviceLogBackend = .pymobiledevice3) -> String {
        let text = output.lowercased()
        let listCommand = backend == .idevicesyslog ? "idevice_id -l" : "pymobiledevice3 usbmux list"
        let pairCommand = backend == .idevicesyslog ? "idevicepair pair" : "pymobiledevice3 lockdown pair"
        if text.contains("nodeviceconnected") || text.contains("no device")
            || text.contains("device not found") || text.contains("is not connected") || deviceListed == false {
            return """
                No HomePod is attached over USB. Check the cable and that the pod is powered and \
                fully booted, then try again. `\(listCommand)` in Terminal shows what \
                this Mac can see. (A pod in DFU or in the SSH ramdisk does not speak lockdown — \
                only a booted audioOS does.)
                """
        }
        if text.contains("pair") || text.contains("password") || text.contains("invaliddevice")
            || text.contains("lockdown") {
            return """
                The HomePod is attached but this Mac is not paired with it. Run \
                `\(pairCommand)` in Terminal. A 1st-gen HomePod pairs without a \
                prompt once it is fully booted; if pairing fails, let it finish booting and retry.
                """
        }
        if text.contains("usbmux") || text.contains("connectionfailed") || text.contains("muxexception") {
            return """
                Could not talk to usbmuxd (the USB multiplexer Apple installs with iTunes/Finder). \
                Replug the pod and try again.
                """
        }
        if text.contains("os_trace") || text.contains("invalidservice") {
            return """
                The pod is paired but would not start its log service yet. That is usual early in a \
                boot or during a restore — waiting for it.
                """
        }
        let tail = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return tail.isEmpty ? "The pod stopped sending log lines. Waiting for it to come back." : tail
    }
}

public final class DeviceLogStreamer: @unchecked Sendable {
    public let source: DeviceLogSource
    /// Where the complete, unfiltered stream is being kept (live only).
    public private(set) var rawLogURL: URL?

    private let onBatch: @Sendable ([DeviceLogEntry]) -> Void
    private let onStatus: @Sendable (DeviceLogStreamStatus) -> Void

    private let lock = NSLock()
    private var buffer: [DeviceLogEntry] = []
    private var flushTimer: DispatchSourceTimer?
    private var runner: ProcessRunner?
    private var task: Task<Void, Never>?
    private var stopped = false
    private var currentBackend: DeviceLogBackend?
    /// Once the idevicesyslog fallback has delivered lines, keep using it for
    /// the rest of this stream rather than failing through pymobiledevice3
    /// on every reconnect.
    private var preferFallback = false
    private let queue = DispatchQueue(label: "DeviceLogStreamer")

    /// Which tool is (or was last) delivering a live stream. Set before the
    /// `.streaming` status is reported, so a status handler can read it.
    public var backend: DeviceLogBackend? { lock.sync { currentBackend } }

    private func setBackend(_ b: DeviceLogBackend?) { lock.sync { currentBackend = b } }

    /// `onBatch` and `onStatus` are called off the main thread; hop yourself.
    public init(source: DeviceLogSource,
                onBatch: @escaping @Sendable ([DeviceLogEntry]) -> Void,
                onStatus: @escaping @Sendable (DeviceLogStreamStatus) -> Void) {
        self.source = source
        self.onBatch = onBatch
        self.onStatus = onStatus
    }

    // MARK: Lifecycle

    public func start() {
        guard task == nil else { return }
        startFlushTimer()
        onStatus(.starting)
        task = Task.detached(priority: .utility) { [weak self] in
            await self?.loop()
        }
    }

    public func stop() {
        lock.sync { stopped = true }
        runner?.cancel()
        task?.cancel()
        task = nil
        flushTimer?.cancel()
        flushTimer = nil
        flush()
        onStatus(.idle)
    }

    private var isStopped: Bool { lock.sync { stopped } }

    private func startFlushTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(120), repeating: .milliseconds(120))
        timer.setEventHandler { [weak self] in self?.flush() }
        timer.resume()
        flushTimer = timer
    }

    private func emit(_ entry: DeviceLogEntry) {
        var batch: [DeviceLogEntry]?
        lock.lock()
        buffer.append(entry)
        // Hand over early when a burst arrives, so the UI stays close to live.
        if buffer.count >= 400 {
            batch = buffer
            buffer.removeAll(keepingCapacity: true)
        }
        lock.unlock()
        if let batch { onBatch(batch) }
    }

    private func flush() {
        lock.lock()
        let batch = buffer
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
        if !batch.isEmpty { onBatch(batch) }
    }

    // MARK: The read loop

    private func loop() async {
        var backoff: UInt64 = 1
        while !isStopped, !Task.isCancelled {
            let outcome = await runOnce()
            flush()
            if isStopped || Task.isCancelled { break }
            switch outcome {
            case .ended:
                guard source.isLive else { onStatus(.finished); return }
                onStatus(.waiting("The HomePod went away. Waiting for it to come back — "
                                  + "that is normal while it reboots or restores."))
            case .trouble(let message, let fatal):
                guard source.isLive, !fatal else { onStatus(.failed(message)); return }
                onStatus(.waiting(message))
            }
            // Wait a little before trying again (1s, doubling to 10s).
            try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
            backoff = min(backoff * 2, 10)
        }
    }

    private enum Outcome {
        case ended
        case trouble(String, fatal: Bool)
    }

    private func runOnce() async -> Outcome {
        switch source {
        case .live(let udid):
            return await runLive(udid: udid)

        case .archive(let url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                return .trouble("There is no log archive at \(url.path).", fatal: true)
            }
            let log = URL(fileURLWithPath: "/usr/bin/log")
            let args = ["show", "--archive", url.path, "--style", "compact", "--info", "--debug"]
            setBackend(nil)
            return await runTool(log, args, rawLog: nil, live: false).outcome

        case .text(let url):
            setBackend(nil)
            return await readTextFile(url)
        }
    }

    /// One attempt at a live stream, with the R46.4 fallback:
    ///   1. pymobiledevice3 if it is installed;
    ///   2. if it says "Device is not connected" (or isn't installed) but
    ///      libimobiledevice can see the pod, `idevicesyslog -u <udid>` instead.
    /// The backend in use is published before `.streaming` is reported.
    private func runLive(udid: String?) async -> Outcome {
        let pmd3 = DeviceLogStreamer.locatePymobiledevice3()
        let isl = DeviceLogStreamer.locateIdevicesyslog()
        guard pmd3 != nil || isl != nil else {
            return .trouble(DeviceLogTrouble.notInstalled, fatal: true)
        }
        if rawLogURL == nil { rawLogURL = DeviceLogStreamer.makeRawLogURL() }
        let wanted = (udid?.isEmpty == false) ? udid : nil

        if lock.sync({ preferFallback }), let isl {
            return await runIdevicesyslog(isl, udid: wanted)
        }
        if let pmd3 {
            var args: [String] = []
            if let wanted { args += ["--udid", wanted] }
            args += ["syslog", "live"]
            setBackend(.pymobiledevice3)
            let run = await runTool(pmd3, args, rawLog: rawLogURL, live: true)
            guard case .trouble = run.outcome, !run.sawLine, let isl,
                  DeviceLogTrouble.looksLikeNotConnected(run.output),
                  await DeviceLogStreamer.libimobiledeviceSees(udid: wanted) == true else {
                return run.outcome
            }
            // pymobiledevice3's usbmux layer has no device, but lockdownd is
            // answering libimobiledevice on the same cable (R46.4). Say so, then
            // use the stack that works.
            onStatus(.waiting("pymobiledevice3 says the pod is not connected, but libimobiledevice can see it. "
                              + "Switching to idevicesyslog."))
            return await runIdevicesyslog(isl, udid: wanted)
        }
        guard let isl else { return .trouble(DeviceLogTrouble.notInstalled, fatal: true) }
        return await runIdevicesyslog(isl, udid: wanted)
    }

    private func runIdevicesyslog(_ tool: URL, udid: String?) async -> Outcome {
        // --no-colors: plain text for the parser (idevicesyslog 1.3.0+).
        // -x: exit when the pod drops off USB, so this loop's own reconnect
        // handling and status text apply to both backends alike.
        var args = ["--no-colors", "-x"]
        if let udid { args += ["-u", udid] }
        setBackend(.idevicesyslog)
        let run = await runTool(tool, args, rawLog: rawLogURL, live: true)
        if run.sawLine { lock.sync { preferFallback = true } }
        return run.outcome
    }

    /// What one tool run came to, with the raw output kept for the caller
    /// that has to decide whether to try another tool.
    private struct ToolRun {
        let outcome: Outcome
        let output: String
        let sawLine: Bool
    }

    private func runTool(_ tool: URL, _ args: [String], rawLog: URL?, live: Bool) async -> ToolRun {
        let parser = ParserBox()
        let sawLine = FlagBox()
        let runner = ProcessRunner(executable: tool, arguments: args, logFile: rawLog)
        self.runner = runner
        onStatus(.streaming)
        do {
            let result = try await runner.run { [weak self] line in
                guard let self else { return }
                sawLine.set()
                if let entry = parser.consume(line) { self.emit(entry) }
            }
            if let last = parser.flush() { emit(last) }
            flush()
            if result.wasCancelled || isStopped {
                return ToolRun(outcome: .ended, output: result.output, sawLine: sawLine.value)
            }
            if result.exitCode != 0, !sawLine.value {
                var listed: Bool?
                let which = backend ?? .pymobiledevice3
                if live {
                    switch which {
                    case .idevicesyslog: listed = await DeviceLogStreamer.libimobiledeviceSees(udid: nil)
                    case .pymobiledevice3: listed = await DeviceLogStreamer.deviceIsListed(tool)
                    }
                }
                return ToolRun(outcome: .trouble(DeviceLogTrouble.explain(output: result.output, deviceListed: listed,
                                                                          backend: which),
                                                 fatal: false),
                               output: result.output, sawLine: false)
            }
            return ToolRun(outcome: .ended, output: result.output, sawLine: sawLine.value)
        } catch {
            return ToolRun(outcome: .trouble("Could not run \(tool.lastPathComponent): \(error.localizedDescription)",
                                             fatal: !live),
                           output: "", sawLine: false)
        }
    }

    /// A saved text capture. Read in chunks so a 140 MB dump does not have to
    /// fit in memory all at once.
    private func readTextFile(_ url: URL) async -> Outcome {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .trouble("Could not open \(url.lastPathComponent).", fatal: true)
        }
        defer { try? handle.close() }
        onStatus(.streaming)
        var parser = DeviceLogParser()
        var remainder = Data()
        while !isStopped, !Task.isCancelled {
            let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if chunk.isEmpty { break }
            remainder.append(chunk)
            while let idx = remainder.firstIndex(of: 0x0A) {
                let lineData = remainder[remainder.startIndex..<idx]
                remainder.removeSubrange(remainder.startIndex...idx)
                let line = String(decoding: lineData, as: UTF8.self)
                if let entry = parser.consume(line) { emit(entry) }
            }
            // Let the UI breathe between chunks.
            await Task.yield()
        }
        if !remainder.isEmpty {
            let line = String(decoding: remainder, as: UTF8.self)
            if let entry = parser.consume(line) { emit(entry) }
        }
        if let last = parser.flush() { emit(last) }
        flush()
        return .ended
    }

    // MARK: Finding the tool

    /// pymobiledevice3 is a Python console script, so it turns up in a pip
    /// --user bin directory as often as in Homebrew's.
    public static func locatePymobiledevice3() -> URL? {
        let fm = FileManager.default
        var candidates: [String] = ToolEnvironment.searchPaths
        let home = NSHomeDirectory()
        candidates += [
            home + "/.local/bin",
            home + "/Library/Python/3.13/bin",
            home + "/Library/Python/3.12/bin",
            home + "/Library/Python/3.11/bin",
            home + "/Library/Python/3.10/bin",
            home + "/Library/Python/3.9/bin",
            home + "/venv/bin",
            "/opt/homebrew/opt/pymobiledevice3/bin",
        ]
        for dir in candidates {
            let u = URL(fileURLWithPath: dir).appendingPathComponent("pymobiledevice3")
            if fm.isExecutableFile(atPath: u.path) { return u }
        }
        return nil
    }

    /// The directories a libimobiledevice tool can be in: the copies bundled
    /// inside the app and the installer's folder first (the same order
    /// AppModel.locateOnPath uses for iproxy), then the standard search paths.
    static var libimobiledeviceSearchDirectories: [URL] {
        var dirs: [URL] = []
        if let bundled = ToolLocator.bundledToolsDirectory { dirs.append(bundled) }
        dirs.append(ToolLocator.userToolsDirectory)
        dirs += ToolEnvironment.searchPaths.map { URL(fileURLWithPath: $0) }
        return dirs
    }

    /// Finds one of libimobiledevice's tools (`idevicesyslog`, `idevice_id`,
    /// `ideviceinfo`, `idevicecrashreport`) the way the app finds `iproxy`.
    public static func locateLibimobiledeviceTool(_ name: String) -> URL? {
        let fm = FileManager.default
        for dir in libimobiledeviceSearchDirectories {
            let u = dir.appendingPathComponent(name)
            if fm.isExecutableFile(atPath: u.path) { return u }
        }
        return nil
    }

    /// libimobiledevice's live log reader: the fallback when pymobiledevice3
    /// cannot see a pod that lockdownd is answering (R46.4).
    public static func locateIdevicesyslog() -> URL? {
        locateLibimobiledeviceTool("idevicesyslog")
    }

    /// Whether libimobiledevice can see a device — the given UDID, or any
    /// device when `udid` is nil. Uses `idevice_id -l` (one UDID per line);
    /// falls back to `ideviceinfo -k ProductType` when idevice_id isn't there.
    /// nil when neither tool is installed, so the caller can't mistake "can't
    /// check" for "not there".
    public static func libimobiledeviceSees(udid: String?) async -> Bool? {
        if let lister = locateLibimobiledeviceTool("idevice_id") {
            guard let out = await captureOutput(lister, ["-l"], timeout: 8) else { return nil }
            let ids = out.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.allSatisfy { $0.isHexDigit || $0 == "-" } }
            if let udid { return ids.contains { $0.caseInsensitiveCompare(udid) == .orderedSame } }
            return !ids.isEmpty
        }
        if let info = locateLibimobiledeviceTool("ideviceinfo") {
            var args: [String] = []
            if let udid { args += ["-u", udid] }
            args += ["-k", "ProductType"]
            guard let out = await captureOutput(info, args, timeout: 8) else { return nil }
            let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !trimmed.lowercased().contains("no device found")
                && !trimmed.lowercased().contains("error")
        }
        return nil
    }

    /// Runs a short query tool and returns what it printed, or nil if it could
    /// not be run or did not finish in `timeout` seconds.
    static func captureOutput(_ tool: URL, _ args: [String], timeout: UInt64) async -> String? {
        let runner = ProcessRunner(executable: tool, arguments: args)
        let work = Task { try? await runner.run(onLine: { _ in }) }
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
            runner.cancel()
        }
        let result = await work.value
        watchdog.cancel()
        guard let result, !result.wasCancelled else { return nil }
        return result.output
    }

    /// True when `pymobiledevice3 usbmux list` can see a device at all — which
    /// is how "nothing attached" is told apart from "attached but not paired".
    static func deviceIsListed(_ tool: URL) async -> Bool? {
        let runner = ProcessRunner(executable: tool, arguments: ["usbmux", "list"])
        let work = Task { try? await runner.run(onLine: { _ in }) }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            runner.cancel()
        }
        let result = await work.value
        timeout.cancel()
        guard let out = result?.output else { return nil }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "[]" { return false }
        // The list prints one entry per device; "Identifier"/"UniqueDeviceID"
        // appears for each. Fall back to "there is some output" being a yes.
        return trimmed.contains("Identifier") || trimmed.contains("UniqueDeviceID")
            || trimmed.contains("ConnectionType") || trimmed.count > 20
    }

    static func makeRawLogURL() -> URL? {
        let dir = AppPaths.logs.appendingPathComponent("podlog", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let url = dir.appendingPathComponent("\(f.string(from: Date()))-live.log")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return nil }
        return url
    }
}

/// The parser, behind a lock, so the process reader thread can drive it.
final class ParserBox: @unchecked Sendable {
    private var parser = DeviceLogParser()
    private let lock = NSLock()

    func consume(_ line: String) -> DeviceLogEntry? {
        lock.lock(); defer { lock.unlock() }
        return parser.consume(line)
    }

    func flush() -> DeviceLogEntry? {
        lock.lock(); defer { lock.unlock() }
        return parser.flush()
    }
}

/// A set-once flag usable from the process reader thread.
final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.sync { flag } }
}
