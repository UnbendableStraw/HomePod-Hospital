import Foundation

// MARK: - Installed-OS inspector controller
//
// Same shape as `DiagnosticsController` / `FullDiagnosticsController`: boot
// the pod (per the booter), push the one script this feature needs, run it,
// decode, tear down. Read-only on the pod: `hpdiag-installed` mounts the
// System, snapshot and Update volumes with `-o ro` and unmounts them before
// it prints; the only bytes written are the script itself, into the
// ramdisk's RAM-backed /private/var/tmp (`DiagCommands.pushDirectory`).
//
// Why a separate controller rather than another `DiagTool`: `DiagTool` and
// `FullDiagnosticsReport` are not this package's files, and the result here
// is a different kind of document (facts about the installed OS, not a
// pass/fail checklist). It reuses the same plumbing so a future merge into
// the full run is a few lines.

public final class InstalledBuildController: @unchecked Sendable {
    /// The pod-side script this controller runs.
    public static let scriptName = "hpdiag-installed"

    let booter: RamdiskBooter
    /// The scripts the app carries. Only `hpdiag-installed` is pushed; the
    /// rest are filtered out so this run never touches the others.
    public var scripts: [DiagScript]

    public init(booter: RamdiskBooter, scripts: [DiagScript] = []) {
        self.booter = booter
        self.scripts = scripts
    }

    public enum Outcome: Sendable {
        case ok(InstalledBuildReport)
        case failed(String)
    }

    /// Boot the pod (per the booter), inspect, tear down.
    public func run(ecid: UInt64,
                    onPhase: @escaping @Sendable (SysCfgPhase) -> Void = { _ in },
                    onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome {
        onPhase(.unlocking)
        let pod: BootedPod
        do {
            onPhase(.bootingRamdisk)
            pod = try await booter.boot(ecid: ecid, onLog: onLog)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer { Task { await pod.teardown() } }

        onPhase(.working)
        let outcome = await Self.run(on: pod, scripts: scripts, onLog: onLog)
        onPhase(.done)
        return outcome
    }

    /// Inspect a pod that is already booted. Does not tear the pod down —
    /// whoever booted it owns that. Usable from other controllers on the same
    /// boot (the mounts are released before the script returns).
    public static func run(on pod: BootedPod,
                           scripts: [DiagScript] = [],
                           onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome {
        guard let shell = pod.shell else {
            return .failed("This booter doesn't expose a shell to inspect the installed OS.")
        }

        // Identify the unit first (best-effort, like the full run): the serial
        // goes into the saved report's file name and header.
        var serial: String?
        onLog("identifying the unit (SysCfg read)…")
        do {
            let blob = try await pod.transport.readRawBlob()
            serial = SysCfgParser.parse(blob).serialNumber
            onLog("serial \(serial ?? "not found").")
        } catch {
            onLog("couldn't read SysCfg for the serial: \(error.localizedDescription)")
        }

        if Task.isCancelled { return .failed("The inspection was cancelled.") }

        // Push only our script. A ramdisk built before it existed doesn't
        // carry it, and the pushed directory is first on PATH so the app's
        // current copy always wins (see DiagCommands.path).
        let mine = scripts.filter { $0.name == scriptName }
        if mine.isEmpty {
            onLog("the app has no copy of \(scriptName) to push — relying on the ramdisk's own.")
        } else if case .failed(_, let message) = await FullDiagnosticsController.pushDiagnosticScripts(mine, via: shell, onLog: onLog) {
            onLog("couldn't copy \(scriptName) to the pod (\(message)) — trying the ramdisk's own copy.")
        }

        if Task.isCancelled { return .failed("The inspection was cancelled.") }
        onLog("running \(scriptName) (read-only: NVRAM, snapshot list, build identity)…")
        let text: String
        do {
            text = try await shell.run(DiagCommands.invocation(scriptName))
        } catch {
            return .failed("Couldn't run \(scriptName) on the pod: \(error.localizedDescription)")
        }

        var report: InstalledBuildReport
        do {
            report = try DiagParsers.decode(InstalledBuildReport.self, from: text)
        } catch let error as DiagParseError {
            switch error {
            case .toolMissing:
                return .failed("This ramdisk doesn't include \(scriptName), and copying it to the pod didn't work. Rebuild the SSH ramdisk with the current overlay, or check the log above for the push error.")
            default:
                return .failed(error.localizedDescription)
            }
        } catch {
            return .failed("The inspector's result couldn't be read: \(error.localizedDescription)")
        }

        if report.ok == false {
            return .failed(report.error ?? report.note ?? "The inspector reported a failure without saying why.")
        }
        report.serial = serial
        report.timestamp = Date()
        for line in report.summaryLines { onLog(line) }
        if let note = report.note, !note.isEmpty { onLog("note: \(note)") }
        return .ok(report)
    }
}
