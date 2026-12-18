import XCTest
@testable import HomePodRestoreCore

final class NetworkBridgeTests: XCTestCase {
    func testPortalSettings() {
        let good = NetworkBridge.PortalSettings.parse("# shop\nPORTAL_URL=\"http://192.168.1.20:5050\"\nPORTAL_TOKEN=abc\nPOD=172.16.42.1\n")
        XCTAssertEqual(good.url, "http://192.168.1.20:5050")
        XCTAssertEqual(good.host, "192.168.1.20")
        XCTAssertTrue(good.hostIsNumeric)
        XCTAssertNil(good.problem)
        XCTAssertNotNil(NetworkBridge.PortalSettings.parse("PORTAL_URL=https://portal.example.com\nPORTAL_TOKEN=x").problem)
        XCTAssertNotNil(NetworkBridge.PortalSettings.parse("PORTAL_URL=http://studio.local:5050\nPORTAL_TOKEN=x").problem)
        XCTAssertNotNil(NetworkBridge.PortalSettings.parse("PORTAL_URL=http://192.168.1.20:5050").problem)
        XCTAssertNotNil(NetworkBridge.PortalSettings.parse("").problem)
        XCTAssertFalse(NetworkBridge.PortalSettings.parse("PORTAL_URL=http://1.2.3.999:80").hostIsNumeric)
    }

    func testCommandsSurviveAwkwardPaths() {
        let script = URL(fileURLWithPath: "/Applications/HomePod Hospital.app/Contents/Resources/setup-network.sh")
        let env = URL(fileURLWithPath: "/Users/o'brien/.config/homepod-hospital/portal.env")
        let bridge = NetworkBridge(script: script, portalOnly: true, portalEnv: env)
        XCTAssertEqual(bridge.arguments(for: .start), ["start", "--portal-only"])
        XCTAssertEqual(NetworkBridge(script: script, portalOnly: false).arguments(for: .start), ["start"])
        XCTAssertEqual(bridge.arguments(for: .stop), ["stop"])
        XCTAssertEqual(bridge.shellCommand(for: .start),
                       "PORTAL_ENV='/Users/o'\\''brien/.config/homepod-hospital/portal.env' /bin/bash '/Applications/HomePod Hospital.app/Contents/Resources/setup-network.sh' start --portal-only 2>&1")
        let source = bridge.appleScript(for: .stop)
        XCTAssertTrue(source.hasPrefix("do shell script \"PORTAL_ENV='/Users/o'\\\\''brien/"))
        XCTAssertTrue(source.hasSuffix("with administrator privileges"))
        XCTAssertTrue(source.contains("setup-network.sh' stop 2>&1\" with prompt"))
    }

    /// The command really reaches /bin/sh as the words it was built from.
    func testShellQuotingRoundTrip() throws {
        for word in ["plain", "two words", "o'brien", "a\"b", "$HOME `id` \\ ;", "'"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "printf %s " + NetworkBridge.shellQuoted(word)]
            let out = Pipe(); p.standardOutput = out
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), word)
        }
    }

    func testStateAndOutcome() {
        XCTAssertTrue(NetworkBridge.looksActive(stateFileExists: true, forwarding: "1\n"))
        XCTAssertFalse(NetworkBridge.looksActive(stateFileExists: true, forwarding: "0\n"))
        XCTAssertFalse(NetworkBridge.looksActive(stateFileExists: false, forwarding: "1"))
        // On success AppleScript hands the script's output back with carriage returns.
        let started = "Found HomePod USB interface: en7\rnet.inet.ip.forwarding: 0 -> 1\r\r=== Network sharing active ===\rHomePod (en7) can now reach 192.168.1.20 through en0, and nothing else\rHomePod 172.16.42.1 answers ping.\rTo stop: x stop\n"
        XCTAssertEqual(NetworkBridge.outcome(of: .start, output: started, exitCode: 0).message,
                       "HomePod (en7) can now reach 192.168.1.20 through en0, and nothing else.")
        XCTAssertTrue(NetworkBridge.outcome(of: .start, output: started, exitCode: 0).ok)
        let quiet = started.replacingOccurrences(of: "HomePod 172.16.42.1 answers ping.", with: "WARNING: HomePod 172.16.42.1 does not answer ping yet.")
        XCTAssertTrue(NetworkBridge.outcome(of: .start, output: quiet, exitCode: 0).ok)
        XCTAssertTrue(NetworkBridge.outcome(of: .start, output: quiet, exitCode: 0).message.contains("does not answer yet"))
        // On failure osascript wraps the output: "0:185: execution error: <output> (1)".
        let noPod = NetworkBridge.outcome(of: .start, output: "0:185: execution error: ERROR: Cannot find USB ethernet interface to HomePod.\rMake sure the HomePod is booted into Linux and USB is connected. (1)\n", exitCode: 1)
        XCTAssertFalse(noPod.ok)
        XCTAssertEqual(noPod.message, "Cannot find USB ethernet interface to HomePod.")
        let later = NetworkBridge.outcome(of: .start, output: "0:185: execution error: Found HomePod USB interface: en7\rInternet interface: en0\rERROR: NAT rule is not loaded. Check: sudo pfctl -s nat (1)\n", exitCode: 1)
        XCTAssertEqual(later.message, "NAT rule is not loaded. Check: sudo pfctl -s nat")
        let password = NetworkBridge.outcome(of: .start, output: "0:185: execution error: The administrator user name or password was incorrect. (-60007)\n", exitCode: 1)
        XCTAssertFalse(password.ok)
        XCTAssertEqual(password.message, "The administrator user name or password was incorrect.")
        XCTAssertEqual(NetworkBridge.outcome(of: .start, output: "", exitCode: 9).message, "The script failed (exit 9).")
        let cancelled = NetworkBridge.outcome(of: .start, output: "0:185: execution error: User canceled. (-128)\n", exitCode: 1)
        XCTAssertFalse(cancelled.ok)
        XCTAssertTrue(cancelled.message.hasPrefix("Cancelled"))
        XCTAssertTrue(NetworkBridge.outcome(of: .stop, output: "Stopping HomePod network sharing...\rnet.inet.ip.forwarding: 1 -> 0\rStopped. NAT rule removed, IP forwarding off.\n", exitCode: 0).ok)
        XCTAssertEqual(NetworkBridge.tidy("plain line (not a status)"), "plain line (not a status)")
    }

    func testStartingByItself() {
        let withPod = "lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384\n\tinet 127.0.0.1 netmask 0xff000000\nen0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500\n\tinet 192.168.1.50 netmask 0xffffff00 broadcast 192.168.1.255\nen7: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500\n\tether 02:00:00:00:00:01\n\tinet 172.16.42.2 netmask 0xffffff00 broadcast 172.16.42.255\n"
        XCTAssertTrue(NetworkBridge.podLinkPresent(ifconfig: withPod))
        XCTAssertFalse(NetworkBridge.podLinkPresent(ifconfig: withPod.replacingOccurrences(of: "inet 172.16.42.2 ", with: "inet 172.16.4.2 ")))
        // The broadcast address of some other network is not a pod.
        XCTAssertFalse(NetworkBridge.podLinkPresent(ifconfig: "en0: flags\n\tinet 10.0.0.5 netmask 0xff000000 broadcast 172.16.42.255\n"))
        XCTAssertFalse(NetworkBridge.podLinkPresent(ifconfig: ""))

        var auto = NetworkBridge.AutoStart()
        XCTAssertTrue(auto.needsAsking)
        XCTAssertTrue(auto.podAnswered(), "first answer since the cable came up")
        XCTAssertFalse(auto.needsAsking, "the same pod is not asked again")
        XCTAssertFalse(auto.podAnswered(), "and never counts twice, whatever happened to the first try")
        auto.linkGone()
        XCTAssertTrue(auto.needsAsking)
        XCTAssertTrue(auto.podAnswered(), "the next pod is a new arrival")

        XCTAssertTrue(NetworkBridge.AutoStart.shouldStart(bridgeOn: false, busy: false))
        XCTAssertFalse(NetworkBridge.AutoStart.shouldStart(bridgeOn: true, busy: false), "sharing stays on between pods: no second prompt")
        XCTAssertFalse(NetworkBridge.AutoStart.shouldStart(bridgeOn: false, busy: true))

        let bridge = NetworkBridge(script: URL(fileURLWithPath: "/x/setup-network.sh"))
        XCTAssertTrue(bridge.appleScript(for: .start, automatic: true).contains("with prompt \"A HomePod came up on the USB cable. HomePod Hospital wants"))
        XCTAssertFalse(bridge.appleScript(for: .start).contains("came up"))

        // Starting needs the address, not the token.
        let noToken = NetworkBridge.PortalSettings.parse("PORTAL_URL=http://192.168.1.20:5050")
        XCTAssertNil(noToken.addressProblem)
        XCTAssertNotNil(noToken.problem)
        XCTAssertNotNil(NetworkBridge.PortalSettings.parse("PORTAL_URL=http://studio.local:5050\nPORTAL_TOKEN=x").addressProblem)
    }

    func testPodStatus() throws {
        let waiting = try XCTUnwrap(PodSelfTestStatus.parse(Data(#"{"ok":true,"upload":{"tries": 3, "detail": "Network unreachable. Waiting", "state": "waiting", "time": 1},"state": "done", "step": "", "verdict": "warn", "time": 2}"#.utf8)))
        XCTAssertEqual(waiting.upload, "waiting")
        XCTAssertTrue(waiting.line.contains("waiting for a network"))
        let filed = try XCTUnwrap(PodSelfTestStatus.parse(Data(#"{"ok":true,"upload":{"state":"uploaded","ticket":"AHP-5005","matched":true},"state":"done","verdict":"pass"}"#.utf8)))
        XCTAssertEqual(filed.line, "Bench test: pass. Filed on ticket AHP-5005.")
        let running = try XCTUnwrap(PodSelfTestStatus.parse(Data(#"{"ok":true,"state":"running","step":"Wi-Fi chip"}"#.utf8)))
        XCTAssertEqual(running.line, "Bench test running: Wi-Fi chip")
        XCTAssertNil(PodSelfTestStatus.parse(Data("<html>404".utf8)))
        XCTAssertEqual(PodSelfTestStatus.curlArguments(host: "172.16.42.1").last, "http://172.16.42.1/cgi-bin/selftest.cgi?action=status")
    }
}
