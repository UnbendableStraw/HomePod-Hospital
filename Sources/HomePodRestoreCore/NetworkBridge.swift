import Foundation

/// The Mac's side of "give the HomePod a network": `scripts/setup-network.sh`, which loads one
/// NAT rule so a pod on the USB link can reach the repair portal (with `portalOnly`, the portal
/// and nothing else) and push its own bench-test report. The script needs root, so the app runs
/// it through an administrator prompt (`AppModelBridge.swift`). Everything in this file is plain
/// logic with no privileges, so it is tested on Linux too.
public struct NetworkBridge: Sendable, Equatable {
    public enum Action: String, Sendable { case start, stop }

    /// `~/.config/homepod-hospital/portal.env` on this Mac: the same file `scripts/pod-selftest.sh`
    /// and `nicotine/test-payload.sh` read.
    public struct PortalSettings: Sendable, Equatable {
        public var url: String
        public var hasToken: Bool

        public init(url: String, hasToken: Bool) { self.url = url; self.hasToken = hasToken }

        public static var defaultFile: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/homepod-hospital/portal.env")
        }

        /// KEY=value lines; quotes around the value are dropped; `#` lines are comments.
        public static func parse(_ text: String) -> PortalSettings {
            var url = "", token = ""
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
                if key == "PORTAL_URL" { url = value }
                if key == "PORTAL_TOKEN" { token = value }
            }
            return PortalSettings(url: url, hasToken: !token.isEmpty)
        }

        public static func load(from file: URL = defaultFile) -> PortalSettings? {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            return parse(text)
        }

        /// The host part of the address ("192.168.1.20"), or nil.
        public var host: String? {
            guard let parts = URLComponents(string: url), let host = parts.host, !host.isEmpty else { return nil }
            return host
        }

        /// A pod cannot look names up through the bridge, and it has no TLS.
        public var hostIsNumeric: Bool {
            guard let host else { return false }
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
        }

        /// What is wrong with the address, in one sentence; nil when a portal-only bridge can
        /// be started for it. (The bridge needs no token: that is baked into the test payload.)
        public var addressProblem: String? {
            if url.isEmpty { return "No PORTAL_URL in portal.env yet." }
            if !url.lowercased().hasPrefix("http://") {
                return "PORTAL_URL has to be the portal's plain http:// address on your own network: a HomePod has no way to use https."
            }
            if !hostIsNumeric { return "PORTAL_URL has to use a numeric address (like 192.168.1.20): a HomePod can't look names up through the bridge." }
            return nil
        }

        /// nil when a pod can push its report there; otherwise what is wrong, in one sentence.
        public var problem: String? {
            if let addressProblem { return addressProblem }
            if !hasToken { return "No PORTAL_TOKEN in portal.env yet. Make one on the portal's Tests page." }
            return nil
        }
    }

    public var script: URL
    /// The pod may reach the portal and nothing else (the script's `--portal-only`).
    public var portalOnly: Bool
    public var portalEnv: URL

    public init(script: URL, portalOnly: Bool = true, portalEnv: URL = PortalSettings.defaultFile) {
        self.script = script; self.portalOnly = portalOnly; self.portalEnv = portalEnv
    }

    /// What follows the script's path.
    public func arguments(for action: Action) -> [String] {
        switch action {
        case .start: return portalOnly ? ["start", "--portal-only"] : ["start"]
        case .stop: return ["stop"]
        }
    }

    /// One word for /bin/sh, whatever is in it.
    public static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The command the administrator shell runs. `PORTAL_ENV` is spelled out because that shell's
    /// home may be root's, not the user's, and the script looks for portal.env under `$HOME`.
    /// stderr joins stdout: on a failure AppleScript reports stderr alone when there is any,
    /// and the script's own "ERROR:" lines go to stdout.
    public func shellCommand(for action: Action) -> String {
        (["PORTAL_ENV=" + Self.shellQuoted(portalEnv.path), "/bin/bash", Self.shellQuoted(script.path)]
            + arguments(for: action) + ["2>&1"]).joined(separator: " ")
    }

    /// `osascript -e` source: the command above behind macOS's administrator prompt.
    /// `automatic`: nobody pressed a button (a pod came up and "start by itself" is on), so the
    /// prompt says why it appeared.
    public func appleScript(for action: Action, automatic: Bool = false) -> String {
        let cmd = shellCommand(for: action)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var why = action == .start ? "HomePod Hospital wants to share this Mac's network with the HomePod."
                                   : "HomePod Hospital wants to stop sharing this Mac's network with the HomePod."
        if automatic { why = "A HomePod came up on the USB cable. " + why }
        return "do shell script \"\(cmd)\" with prompt \"\(why)\" with administrator privileges"
    }

    /// The script writes this while sharing is on and removes it on stop. /tmp is emptied at
    /// restart, and so are the NAT rule and IP forwarding, so the file is an honest sign.
    public static let stateFile = URL(fileURLWithPath: "/tmp/homepod-nat.state")

    /// On = the state file is there and IP forwarding reads 1 (`sysctl -n net.inet.ip.forwarding`,
    /// which needs no privileges).
    public static func looksActive(stateFileExists: Bool, forwarding: String) -> Bool {
        stateFileExists && forwarding.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    // MARK: starting by itself when a pod comes up

    /// Does this Mac have an address on the pod's USB network? `ifconfig` is what `/sbin/ifconfig`
    /// printed. The pod hands the Mac one (172.16.42.2) when its USB network comes up, and that
    /// interface goes away with the pod, so this says "a pod is on the cable" without sending
    /// anything anywhere. It is the test `setup-network.sh` uses to find the interface.
    public static func podLinkPresent(ifconfig: String, podAddress: String = NicotinePod.usbAddress) -> Bool {
        guard let dot = podAddress.lastIndex(of: ".") else { return false }
        return ifconfig.contains("inet " + podAddress[...dot])      // "inet 172.16.42."
    }

    /// One try per arrival. A pod counts as arrived the first time it answers after its USB
    /// network appeared, and not again until that network has gone and come back. So a cancelled
    /// prompt, a failed start or a deliberate "Stop sharing" is not answered with another prompt
    /// while the same pod sits there.
    public struct AutoStart: Sendable, Equatable {
        /// The pod on the cable has been counted already.
        public private(set) var counted = false

        public init() {}

        /// No pod on the cable: the next one is new.
        public mutating func linkGone() { counted = false }

        /// Is it worth asking the pod (one `curl`) on this look?
        public var needsAsking: Bool { !counted }

        /// The pod answered. True the first time since its network appeared.
        public mutating func podAnswered() -> Bool {
            if counted { return false }
            counted = true
            return true
        }

        /// A pod has just arrived: start sharing? Not when it is on already (it stays on from
        /// one pod to the next) and not across a start or stop that is under way.
        public static func shouldStart(bridgeOn: Bool, busy: Bool) -> Bool { !bridgeOn && !busy }
    }

    /// What to tell the user after the script ran. `output` is what `osascript` printed: on
    /// success the script's output (AppleScript turns its line ends into carriage returns), on
    /// failure "0:123: execution error: <the script's output> (<exit status>)".
    public static func outcome(of action: Action, output: String, exitCode: Int32) -> (ok: Bool, message: String) {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if output.contains("User canceled") || output.contains("(-128)") {
            return (false, "Cancelled at the administrator prompt. Nothing was changed.")
        }
        if let error = lines.first(where: { $0.contains("ERROR:") }), let mark = error.range(of: "ERROR:") {
            return (false, tidy(String(error[mark.upperBound...])))
        }
        guard exitCode == 0 else {
            return (false, lines.last.map(tidy) ?? "The script failed (exit \(exitCode)).")
        }
        switch action {
        case .start:
            let reach = lines.first(where: { $0.hasPrefix("HomePod (") && $0.contains("can now reach") }) ?? "Sharing is on."
            let quiet = lines.contains(where: { $0.hasPrefix("WARNING:") && $0.contains("does not answer ping") })
            return (true, quiet ? reach + ". The HomePod does not answer yet; it will use the network once it has booted." : reach + ".")
        case .stop:
            return (true, "Sharing is off.")
        }
    }

    /// A line of the script's output without AppleScript's wrapping: no "execution error:" in
    /// front and no "(1)" exit status behind.
    static func tidy(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let lead = text.range(of: "execution error: ") { text = String(text[lead.upperBound...]) }
        if text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards),
           Int(text[open.upperBound...].dropLast()) != nil {
            text = String(text[..<open.lowerBound])
        }
        return text
    }
}

/// What a pod says about its bench test and about pushing the report itself
/// (`http://<pod>/cgi-bin/selftest.cgi?action=status`).
public struct PodSelfTestStatus: Sendable, Equatable {
    public var state: String          // idle, running, done
    public var step: String
    public var verdict: String        // pass, warn, fail
    public var upload: String         // "", off, waiting, uploaded, refused, failed
    public var ticket: String
    public var uploadDetail: String

    public static func parse(_ data: Data) -> PodSelfTestStatus? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = obj["state"] as? String else { return nil }
        let up = obj["upload"] as? [String: Any] ?? [:]
        return PodSelfTestStatus(state: state, step: obj["step"] as? String ?? "", verdict: obj["verdict"] as? String ?? "",
                                 upload: up["state"] as? String ?? "", ticket: up["ticket"] as? String ?? "",
                                 uploadDetail: up["detail"] as? String ?? "")
    }

    /// `curl` arguments that fetch it (the app talks to the pod with curl, like `NicotineStartup`).
    public static func curlArguments(host: String = NicotinePod.usbAddress) -> [String] {
        ["-s", "-m", "4", "http://\(host)/cgi-bin/selftest.cgi?action=status"]
    }

    /// One line for the page.
    public var line: String {
        switch state {
        case "running": return "Bench test running" + (step.isEmpty ? "…" : ": \(step)")
        case "done":
            let result = "Bench test: \(verdict.isEmpty ? "done" : verdict)."
            switch upload {
            case "uploaded": return result + (ticket.isEmpty ? " Filed in the portal; no ticket has this serial, so it is waiting on the Tests page."
                                                             : " Filed on ticket \(ticket).")
            case "waiting": return result + " Not filed yet: the HomePod is waiting for a network."
            case "refused", "failed": return result + " Not filed: \(uploadDetail)"
            default: return result + " This payload doesn't push its own report."
            }
        default: return "No bench test has run on this HomePod."
        }
    }
}
