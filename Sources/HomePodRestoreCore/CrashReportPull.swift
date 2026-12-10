import Foundation

// Pulling a booted HomePod's crash reports over USB and reading the one line
// in each that answers "what killed it".
//
// Why this exists (2026-11-26 04:50, R46.4): the only positive, unambiguous
// readout for "AMFI killed my binary" is a crash report whose termination
// namespace is CODESIGNING. Inferring the same thing from a process being
// absent in the log was wrong twice in one night — once because `syslog
// collect` lags the boot and had not flushed the lines yet. Crash reports
// persist on the pod's Data volume and do not depend on os_log at all, so they
// are an independent instrument; libimobiledevice's `idevicecrashreport`
// copies them out over lockdown's crash-report mover.
//
// Two file shapes come back:
//   * modern `.ips` (bug_type 109, 309, 210, 298, …): a JSON header on the
//     first line (`app_name`, `timestamp`, `bug_type`, `os_version`), then a
//     body that is either a second JSON object (309 and later: `termination`
//     {`namespace`, `indicator`}, `exception` {`type`, `signal`}) or the older
//     text report (109: `Termination Reason: Namespace CODESIGNING, Code 0x2`,
//     `Exception Type: EXC_BAD_ACCESS (SIGKILL (Code Signature Invalid))`);
//   * `.crash` / `.panic` text, as `-e` extracts from a `.plist` report.
// Both are read with the same tolerant scan: anything it cannot parse is still
// listed, with what little the file name says, so a report is never silently
// skipped.

/// One crash report, reduced to what the bench needs to know.
public struct CrashReportSummary: Identifiable, Equatable, Sendable {
    /// The pulled file on this Mac.
    public let file: URL
    /// `app_name` / `procName` / `Process:` — the thing that died.
    public let process: String
    /// The report's own timestamp text, as written (not parsed: the pod's
    /// clock can be 1969 before it has set its time, and that is itself
    /// worth seeing).
    public let timestamp: String
    /// `bug_type`: 109/309 crash, 210 panic, 298 jetsam, 327 EXC_RESOURCE…
    public let bugType: String
    /// `termination.namespace` (`CODESIGNING`, `SIGNAL`, `JETSAM`,
    /// `EXC_RESOURCE`…), or what the text report called it.
    public let namespace: String
    /// `termination.indicator` (`Invalid Page`, `Code Signature Invalid`…) or
    /// the exception type/subtype line.
    public let indicator: String
    /// The positive readout: AMFI (or the kernel's code-signing enforcement)
    /// killed this process. `terminationReasonNamespace: CODESIGNING`.
    public let isCodeSigning: Bool
    /// One line for the list.
    public let headline: String

    public var id: String { file.path }

    public init(file: URL, process: String, timestamp: String, bugType: String, namespace: String,
                indicator: String, isCodeSigning: Bool, headline: String) {
        self.file = file
        self.process = process
        self.timestamp = timestamp
        self.bugType = bugType
        self.namespace = namespace
        self.indicator = indicator
        self.isCodeSigning = isCodeSigning
        self.headline = headline
    }

    /// Kinds worth a word in the list besides code signing.
    public var isPanic: Bool { bugType == "210" || namespace.uppercased().contains("PANIC") || file.pathExtension == "panic" }
    public var isJetsam: Bool { bugType == "298" || namespace.uppercased().contains("JETSAM") || process.lowercased().hasPrefix("jetsamevent") }
    public var isResourceLimit: Bool { namespace.uppercased().contains("EXC_RESOURCE") || indicator.uppercased().contains("EXC_RESOURCE") }
    public var isBadAccess: Bool { indicator.uppercased().contains("EXC_BAD_ACCESS") || namespace.uppercased().contains("EXC_BAD_ACCESS") }
}

public enum CrashReportParser {
    /// Files `idevicecrashreport` leaves that are worth reading.
    public static let reportExtensions: Set<String> = ["ips", "crash", "panic", "synced"]

    /// Reads one report. Never returns nil: an unreadable file is listed as such.
    public static func summarize(file: URL) -> CrashReportSummary {
        let data = (try? Data(contentsOf: file)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        return summarize(text: text, file: file)
    }

    public static func summarize(text: String, file: URL) -> CrashReportSummary {
        var process = ""
        var timestamp = ""
        var bugType = ""
        var namespace = ""
        var indicator = ""

        // 1. The JSON header line (modern .ips).
        var body = Substring(text)
        if let firstBreak = text.firstIndex(where: \.isNewline) {
            let head = text[..<firstBreak]
            if head.hasPrefix("{"), let obj = json(String(head)) {
                process = string(obj["app_name"]) ?? string(obj["name"]) ?? ""
                timestamp = string(obj["timestamp"]) ?? ""
                bugType = string(obj["bug_type"]) ?? ""
                body = text[text.index(after: firstBreak)...]
            }
        } else if text.hasPrefix("{"), let obj = json(text) {
            process = string(obj["app_name"]) ?? string(obj["name"]) ?? ""
            timestamp = string(obj["timestamp"]) ?? ""
            bugType = string(obj["bug_type"]) ?? ""
            body = ""
        }

        // 2. A JSON body (bug_type 309-style).
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBody.hasPrefix("{"), let obj = json(trimmedBody) {
            if process.isEmpty { process = string(obj["procName"]) ?? string(obj["processName"]) ?? "" }
            if let term = obj["termination"] as? [String: Any] {
                namespace = string(term["namespace"]) ?? ""
                indicator = string(term["indicator"]) ?? string(term["reasons"]) ?? ""
                if indicator.isEmpty, let reasons = term["reasons"] as? [Any] {
                    indicator = reasons.compactMap { string($0) }.joined(separator: "; ")
                }
            }
            if let exc = obj["exception"] as? [String: Any] {
                let type = string(exc["type"]) ?? ""
                let signal = string(exc["signal"]) ?? ""
                let subtype = string(exc["subtype"]) ?? ""
                let excText = [type, signal.isEmpty ? "" : "(\(signal))", subtype].filter { !$0.isEmpty }.joined(separator: " ")
                if indicator.isEmpty { indicator = excText } else if !excText.isEmpty { indicator += " — " + excText }
            }
            // Jetsam reports (298) say why in `reason`.
            if namespace.isEmpty, bugType == "298" || obj["largestProcess"] != nil {
                namespace = "JETSAM"
                if indicator.isEmpty { indicator = string(obj["reason"]) ?? "" }
            }
            // Panics (210) carry the panic string.
            if namespace.isEmpty, let panic = string(obj["panicString"]) {
                namespace = "PANIC"
                if indicator.isEmpty { indicator = String(panic.split(whereSeparator: \.isNewline).first ?? "") }
            }
        } else if !trimmedBody.isEmpty {
            // 3. The text report (bug_type 109, .crash, .panic).
            for raw in trimmedBody.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if process.isEmpty, let v = value(of: "Process:", in: line) {
                    // "CrashHousekeeping [52]"
                    process = String(v.split(separator: " ").first ?? Substring(v))
                } else if timestamp.isEmpty, let v = value(of: "Date/Time:", in: line) {
                    timestamp = v
                } else if namespace.isEmpty, let v = value(of: "Termination Reason:", in: line) {
                    // "Namespace CODESIGNING, Code 0x2"
                    let parts = v.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                    if let ns = parts.first {
                        namespace = ns.hasPrefix("Namespace ") ? String(ns.dropFirst("Namespace ".count)) : ns
                    }
                    if parts.count > 1 { indicator = indicator.isEmpty ? parts[1] : indicator + " — " + parts[1] }
                } else if let v = value(of: "Termination Description:", in: line) {
                    indicator = indicator.isEmpty ? v : indicator + " — " + v
                } else if let v = value(of: "Exception Type:", in: line) {
                    indicator = indicator.isEmpty ? v : v + " — " + indicator
                } else if let v = value(of: "Exception Subtype:", in: line) {
                    indicator = indicator.isEmpty ? v : indicator + " — " + v
                } else if namespace.isEmpty, line.hasPrefix("panic(") {
                    namespace = "PANIC"
                    if indicator.isEmpty { indicator = line }
                }
            }
        }

        if process.isEmpty {
            // "CrashHousekeeping-1969-12-31-160024.000.ips" → "CrashHousekeeping"
            let stem = file.deletingPathExtension().lastPathComponent
            process = String(stem.split(separator: "-").first ?? Substring(stem))
        }
        if timestamp.isEmpty {
            let stem = file.deletingPathExtension().lastPathComponent
            if let dash = stem.firstIndex(of: "-") { timestamp = String(stem[stem.index(after: dash)...]) }
        }

        let upper = (namespace + " " + indicator + " " + trimmedBody.prefix(4000)).uppercased()
        let isCodeSigning = namespace.uppercased() == "CODESIGNING"
            || upper.contains("TERMINATIONREASONNAMESPACE\":\"CODESIGNING")
            || upper.contains("NAMESPACE CODESIGNING")
            || upper.contains("CODE SIGNATURE INVALID")

        var what = isCodeSigning ? "killed by code signing (CODESIGNING)" : ""
        if what.isEmpty, !namespace.isEmpty {
            what = namespace + (indicator.isEmpty ? "" : ": " + indicator)
        } else if what.isEmpty, !indicator.isEmpty {
            what = indicator
        }
        if what.isEmpty {
            what = bugType.isEmpty ? "no termination reason found in the report" : "bug_type \(bugType)"
        }
        let headline = "\(process) — \(what)" + (timestamp.isEmpty ? "" : " (\(timestamp))")

        return CrashReportSummary(file: file, process: process, timestamp: timestamp, bugType: bugType,
                                  namespace: namespace, indicator: indicator,
                                  isCodeSigning: isCodeSigning, headline: headline)
    }

    /// Every report under `directory`, most recent file first (by name, which
    /// for Apple's reports carries the date), CODESIGNING kills ahead of the
    /// rest so the readout that matters is at the top.
    public static func scan(directory: URL) -> [CrashReportSummary] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                         options: [.skipsHiddenFiles]) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            guard reportExtensions.contains(url.pathExtension.lowercased()) else { continue }
            files.append(url)
        }
        let summaries = files.map(summarize(file:))
        return summaries.sorted { a, b in
            if a.isCodeSigning != b.isCodeSigning { return a.isCodeSigning }
            return a.file.lastPathComponent > b.file.lastPathComponent
        }
    }

    // MARK: helpers

    private static func json(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func string(_ any: Any?) -> String? {
        if let s = any as? String { return s.isEmpty ? nil : s }
        if let n = any as? NSNumber { return n.stringValue }
        return nil
    }

    private static func value(of key: String, in line: String) -> String? {
        guard line.hasPrefix(key) else { return nil }
        return line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
    }
}

/// What a pull came back with.
public struct CrashReportPullResult: Equatable, Sendable {
    /// `AppPaths.logs/crashreports/<udid>/<timestamp>/`
    public let directory: URL
    public let summaries: [CrashReportSummary]
    /// How many files `idevicecrashreport` reported copying.
    public let copied: Int
    public var codeSigningCount: Int { summaries.filter(\.isCodeSigning).count }

    public init(directory: URL, summaries: [CrashReportSummary], copied: Int) {
        self.directory = directory
        self.summaries = summaries
        self.copied = copied
    }
}

/// Runs `idevicecrashreport` and reads what it pulled.
public final class CrashReportPull: @unchecked Sendable {
    public enum Outcome: Sendable {
        case ok(CrashReportPullResult)
        case failed(String)
    }

    private let lock = NSLock()
    private var runner: ProcessRunner?

    public init() {}

    /// libimobiledevice's crash-report mover, found the way `iproxy` is.
    public static func locateIdevicecrashreport() -> URL? {
        DeviceLogStreamer.locateLibimobiledeviceTool("idevicecrashreport")
    }

    public static let notInstalled =
        "idevicecrashreport isn't installed. It comes with libimobiledevice (brew install libimobiledevice), "
        + "and app builds made with the tools inside include it."

    /// Where pulls for one pod go: `~/Library/Logs/HomePod Hospital/crashreports/<udid>/<yyyyMMdd-HHmmss>/`.
    public static func destination(udid: String?, now: Date = Date()) -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let who = udid.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown-udid"
        return AppPaths.logs
            .appendingPathComponent("crashreports", isDirectory: true)
            .appendingPathComponent(who, isDirectory: true)
            .appendingPathComponent(f.string(from: now), isDirectory: true)
    }

    /// Pulls the reports. `keepOnDevice` (the default) passes `-k`, so the
    /// pod keeps its copies: a diagnostic read must not change what it reads.
    /// `-e` extracts the plain-text `.crash` beside any `.plist` report.
    public func pull(udid: String?, keepOnDevice: Bool = true,
                     onLog: @escaping @Sendable (String) -> Void) async -> Outcome {
        guard let tool = CrashReportPull.locateIdevicecrashreport() else {
            return .failed(CrashReportPull.notInstalled)
        }
        let dir = CrashReportPull.destination(udid: udid)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return .failed("Couldn't create \(dir.path): \(error.localizedDescription)")
        }
        var args: [String] = []
        if let udid, !udid.isEmpty { args += ["-u", udid] }
        args += ["-e"]
        if keepOnDevice { args += ["-k"] }
        args += [dir.path]
        let runner = ProcessRunner(executable: tool, arguments: args)
        lock.sync { self.runner = runner }
        onLog("$ " + runner.commandLine)
        let copied = CounterBox()
        do {
            let result = try await runner.run { line in
                onLog(line)
                if line.hasPrefix("Copy:") || line.hasPrefix("Move:") { copied.increment() }
            }
            if result.wasCancelled { return .failed("Cancelled.") }
            if result.exitCode != 0 {
                return .failed(CrashReportPull.explain(output: result.output))
            }
        } catch {
            return .failed("Couldn't run idevicecrashreport: \(error.localizedDescription)")
        }
        let summaries = CrashReportParser.scan(directory: dir)
        onLog("\(summaries.count) report(s) read from \(dir.path)")
        return .ok(CrashReportPullResult(directory: dir, summaries: summaries, copied: copied.value))
    }

    public func cancel() {
        lock.sync { runner }?.cancel()
    }

    static func explain(output: String) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.contains("no device found") || lower.contains("no device") {
            return "No HomePod answered over USB. It has to be fully booted into audioOS (not DFU, recovery "
                + "or the SSH ramdisk) with the USB adapter attached."
        }
        if lower.contains("lockdown") || lower.contains("pair") || lower.contains("could not connect") {
            return "The HomePod didn't accept a lockdown connection from this Mac. Wait until it has finished "
                + "starting up, unplug and replug USB, then try again."
        }
        if lower.contains("could not start crash report mover") || lower.contains("crashreportmover")
            || lower.contains("crash_report") {
            return "The pod's crash-report mover service wouldn't start. That happens early in a boot — "
                + "wait a minute and try again."
        }
        let first = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "no output"
        return "idevicecrashreport failed: \(first)"
    }
}

/// A counter usable from the process reader thread.
final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.sync { count } }
}
