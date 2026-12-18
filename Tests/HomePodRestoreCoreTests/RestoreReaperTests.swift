import XCTest
@testable import HomePodRestoreCore

/// idevicerestore does not always exit when a restore is over. These run RestoreJob's
/// idevicerestore step against stand-ins that print what the real tool prints and then stay.
/// Opt-in, like JobTests, because the stand-in goes into the user tools folder:
///   HOMEPOD_FAKE_TOOLS=1 swift test --filter RestoreReaperTests
final class RestoreReaperTests: XCTestCase {
    var bin: URL { ToolLocator.userToolsDirectory }

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HOMEPOD_FAKE_TOOLS"] == "1")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: bin.appendingPathComponent("idevicerestore"))
    }

    /// Like the real one, the stand-in shrugs off SIGINT and SIGTERM.
    func install(_ body: String) throws {
        let u = bin.appendingPathComponent("idevicerestore")
        try ("#!/bin/bash\ntrap '' INT TERM\necho \"pid=$$\"\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
    }

    static let stay = #"while :; do echo "No data to read (timeout)"; sleep 0.2; done"#

    func firmware() -> FirmwareItem {
        FirmwareItem(path: "/tmp/fake 18.3.ipsw",
                     info: IPSWInfo(productVersion: "18.3", buildVersion: "22K557", supportedProductTypes: ["AudioAccessory1,1"],
                                    osPath: "myrootfs.dmg", osCompressed: false, osUncompressedSize: nil, isCustomHomePodBuild: true),
                     origin: .prebuilt, addedAt: Date())
    }

    func job(overGrace: TimeInterval, lastWordGrace: TimeInterval = 30) -> RestoreJob {
        let j = RestoreJob(kind: .restore, ecid: 0xABC, locationID: 1, firmware: firmware(), gasterTargetsECID: true) { _ in }
        j.overGrace = overGrace
        j.lastWordGrace = lastWordGrace
        return j
    }

    func toolPID(_ j: RestoreJob) -> Int32 {
        j.currentSnapshot.recentLines.compactMap { $0.hasPrefix("pid=") ? Int32($0.dropFirst(4)) : nil }.first ?? 0
    }

    func gone(_ pid: Int32) async throws -> Bool {
        for _ in 0..<20 where kill(pid, 0) == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        return kill(pid, 0) != 0
    }

    func testAFinishedRestoreWhoseToolStaysIsEndedAndCountsAsDone() async throws {
        try install("""
        echo "Device is now in restore mode"
        echo "Restoring image (13)"
        echo "Got status message"
        echo "Status: Restore Finished"
        \(Self.stay)
        """)
        let j = job(overGrace: 1)
        let t0 = Date()
        try await j.runIdevicerestore(firmware: firmware())
        let took = Date().timeIntervalSince(t0)
        XCTAssertEqual(j.currentSnapshot.outcome, .succeeded, j.currentSnapshot.status)
        XCTAssertGreaterThan(took, 0.9, "it gets its time to leave by itself")
        XCTAssertLessThan(took, 8)
        let pid = toolPID(j)
        XCTAssertGreaterThan(pid, 0)
        let isGone = try await gone(pid)
        XCTAssertTrue(isGone, "idevicerestore \(pid) is still running")
        let log = try String(contentsOf: j.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("after the restore ended (\"Status: Restore Finished\"): stopping it"), log)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testAFailureStatusWhoseToolStaysIsEndedAndDiagnosed() async throws {
        try install("""
        echo "Device is now in restore mode"
        echo "Got status message"
        echo "Status: Failed to mount filesystems."
        \(Self.stay)
        """)
        let j = job(overGrace: 1)
        var thrown = ""
        do { try await j.runIdevicerestore(firmware: firmware()) } catch { thrown = "\(error)" }
        XCTAssertTrue(thrown.contains("hw.nand"), "the usual diagnosis, not \"cancelled\": \(thrown)")
        let isGone = try await gone(toolPID(j))
        XCTAssertTrue(isGone)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testAStatusNobodyKnowsStillEndsItWithThatLineAsTheReason() async throws {
        try install("""
        echo "Device is now in restore mode"
        echo "Status: Fail"
        \(Self.stay)
        """)
        let j = job(overGrace: 1)
        var thrown = ""
        do { try await j.runIdevicerestore(firmware: firmware()) } catch { thrown = "\(error)" }
        XCTAssertTrue(thrown.contains("The restore stopped: Status: Fail"), thrown)
        XCTAssertFalse(thrown.contains("cancelled"), thrown)
        let isGone = try await gone(toolPID(j))
        XCTAssertTrue(isGone)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testWorkAfterAFailureStatusHoldsItOff() async throws {
        // 3 s of progress after the status: longer than the grace. It must live through that
        // and be ended only once the work has stopped.
        try install("""
        echo "Device is now in restore mode"
        echo "Status: Fail"
        for i in $(seq 1 15); do echo "[====      ]  $i.0%"; sleep 0.2; done
        \(Self.stay)
        """)
        let j = job(overGrace: 1)
        let t0 = Date()
        var thrown = ""
        do { try await j.runIdevicerestore(firmware: firmware()) } catch { thrown = "\(error)" }
        let took = Date().timeIntervalSince(t0)
        XCTAssertGreaterThan(took, 3.8, "ended while it was still working (\(took)s)")
        XCTAssertLessThan(took, 10)
        XCTAssertFalse(thrown.isEmpty)
        let isGone = try await gone(toolPID(j))
        XCTAssertTrue(isGone)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testAfterItsLastWordTheToolGetsTheShortGrace() async throws {
        try install("""
        echo "ERROR: Unable to successfully restore device"
        echo "ERROR: Unable to restore device"
        \(Self.stay)
        """)
        let j = job(overGrace: 60, lastWordGrace: 0.5)
        let t0 = Date()
        var thrown = ""
        do { try await j.runIdevicerestore(firmware: firmware()) } catch { thrown = "\(error)" }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 6)
        XCTAssertTrue(thrown.contains("Unable to restore device"), thrown)
        let isGone = try await gone(toolPID(j))
        XCTAssertTrue(isGone)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testAToolThatLeavesByItselfIsLeftAlone() async throws {
        try install("""
        echo "Device is now in restore mode"
        echo "Status: Restore Finished"
        sleep 0.6
        echo "DONE"
        exit 0
        """)
        let j = job(overGrace: 5, lastWordGrace: 5)
        try await j.runIdevicerestore(firmware: firmware())
        XCTAssertEqual(j.currentSnapshot.outcome, .succeeded)
        let log = try String(contentsOf: j.logURL, encoding: .utf8)
        XCTAssertFalse(log.contains("stopping it"), log)
        XCTAssertTrue(log.contains("[idevicerestore exit 0 "), log)
        try? FileManager.default.removeItem(at: j.logURL)
    }

    func testStopStillWinsOverTheReaper() async throws {
        try install("""
        echo "Device is now in restore mode"
        echo "Restoring image (13)"
        \(Self.stay)
        """)
        let j = job(overGrace: 1)
        let run = Task { () -> String in
            do { try await j.runIdevicerestore(firmware: self.firmware()); return "" } catch { return "\(error)" }
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(kill(toolPID(j), 0), 0, "a restore that is going is not touched")
        j.cancel()
        let thrown = await run.value
        XCTAssertTrue(thrown.contains("cancelled"), thrown)
        let isGone = try await gone(toolPID(j))
        XCTAssertTrue(isGone)
        try? FileManager.default.removeItem(at: j.logURL)
    }
}
