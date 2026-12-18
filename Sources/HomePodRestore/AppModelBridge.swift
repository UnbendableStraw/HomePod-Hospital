import Foundation
import HomePodRestoreCore

/// Network bridge to a HomePod on the USB cable, so a pod booted into the Nicotine test payload
/// can push its own bench-test report to the repair portal. The work is done by
/// `scripts/setup-network.sh` (bundled by `scripts/build-app.sh`) behind macOS's administrator
/// prompt; the logic and its tests are `NetworkBridge` in the Core.
extension AppModel {
    /// The script inside the app. nil in a build that predates it.
    var networkBridgeScript: URL? { Bundle.main.url(forResource: "setup-network", withExtension: "sh") }
    var hasNetworkBridgeScript: Bool { networkBridgeScript != nil }

    /// Is sharing on, what does the pod say about its bench test, and is
    /// `~/.config/homepod-hospital/portal.env` usable? Needs no privileges.
    func refreshNetworkBridge() {
        Task { [weak self] in
            let on = await AppModel.networkBridgeIsOn()
            let pod = await AppModel.runBridgeTool("/usr/bin/curl", PodSelfTestStatus.curlArguments())
            let test = PodSelfTestStatus.parse(Data(pod.output.utf8))
            let portal = (NetworkBridge.PortalSettings.load() ?? NetworkBridge.PortalSettings(url: "", hasToken: false)).problem
            await MainActor.run {
                guard var st = self?.nicotine else { return }
                st.bridgeOn = on
                st.podSelfTest = test
                st.bridgePortalProblem = portal
                self?.nicotine = st
            }
        }
    }

    /// Is sharing on right now? The script's note is there and IP forwarding reads 1.
    static func networkBridgeIsOn() async -> Bool {
        let forwarding = await runBridgeTool("/usr/sbin/sysctl", ["-n", "net.inet.ip.forwarding"])
        return NetworkBridge.looksActive(
            stateFileExists: FileManager.default.fileExists(atPath: NetworkBridge.stateFile.path),
            forwarding: forwarding.output)
    }

    /// Started once, by `start()`. While "start by itself" is on, looks every few seconds for a
    /// pod on the USB cable and starts sharing when one has just come up. One try per arrival
    /// (`NetworkBridge.AutoStart`): a cancelled prompt or a failed start is not repeated until
    /// the pod has gone and come back. Sharing that is already on is left alone, so the
    /// administrator prompt comes once, not once per pod.
    func watchForPodNetwork() {
        Task { [weak self] in
            var auto = NetworkBridge.AutoStart()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let wanted = self?.nicotineBridgeAutoStart else { return }
                guard wanted else { auto = NetworkBridge.AutoStart(); continue }
                let links = await AppModel.runBridgeTool("/sbin/ifconfig", [])
                guard NetworkBridge.podLinkPresent(ifconfig: links.output) else { auto.linkGone(); continue }
                guard auto.needsAsking, await NicotinePod().isReachable(), auto.podAnswered() else { continue }
                let on = await AppModel.networkBridgeIsOn()
                guard let model = self, model.nicotineBridgeAutoStart else { continue }
                model.nicotine.bridgeOn = on
                if NetworkBridge.AutoStart.shouldStart(bridgeOn: on, busy: model.nicotine.bridgeBusy != nil) {
                    model.setNetworkBridge(true, automatic: true)
                } else {
                    model.refreshNetworkBridge()
                }
            }
        }
    }

    /// Start or stop sharing this Mac's network with the pod. macOS asks for an administrator
    /// password: the script loads a firewall (NAT) rule and switches IP forwarding.
    /// `automatic`: a pod came up and "start by itself" is on; nobody pressed the button.
    func setNetworkBridge(_ on: Bool, automatic: Bool = false) {
        guard nicotine.bridgeBusy == nil else { return }
        guard let script = networkBridgeScript else {
            nicotine.bridgeFailed = true
            nicotine.bridgeMessage = "This build of the app has no network script. Rebuild it with scripts/build-app.sh."
            return
        }
        let bridge = NetworkBridge(script: script, portalOnly: nicotine.bridgePortalOnly)
        if on, bridge.portalOnly,
           let problem = (NetworkBridge.PortalSettings.load() ?? NetworkBridge.PortalSettings(url: "", hasToken: false)).addressProblem {
            // Said here, before macOS asks for a password the script would then refuse to use.
            nicotine.bridgeFailed = true
            nicotine.bridgeMessage = "Not started. " + problem
            if automatic { appendNicotineLog("A HomePod came up, but its network was not started: \(problem)") }
            return
        }
        let action: NetworkBridge.Action = on ? .start : .stop
        nicotine.bridgeBusy = on ? "Starting…" : "Stopping…"
        nicotine.bridgeMessage = nil
        nicotine.bridgeFailed = false
        let scope = bridge.portalOnly ? " (repair portal only)" : ""
        appendNicotineLog(!on ? "Stopping the network share to the HomePod."
                          : automatic ? "A HomePod came up on the cable: sharing this Mac's network with it\(scope)."
                                      : "Sharing this Mac's network with the HomePod\(scope).")
        Task { [weak self] in
            let result = await AppModel.runBridgeTool("/usr/bin/osascript", ["-e", bridge.appleScript(for: action, automatic: automatic)])
            let outcome = NetworkBridge.outcome(of: action, output: result.output, exitCode: result.status)
            await MainActor.run {
                guard var st = self?.nicotine else { return }
                st.bridgeBusy = nil
                st.bridgeFailed = !outcome.ok
                st.bridgeMessage = outcome.message
                if outcome.ok { st.bridgeOn = on }
                self?.nicotine = st
                self?.appendNicotineLog(outcome.ok ? outcome.message : "Network share: \(outcome.message)")
                self?.refreshNetworkBridge()
            }
        }
    }

    /// Run a short command and collect what it printed (stdout and stderr together).
    static func runBridgeTool(_ path: String, _ arguments: [String]) async -> (status: Int32, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do { try process.run() } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: (process.terminationStatus, String(data: data, encoding: .utf8) ?? ""))
            }
        }
    }
}
