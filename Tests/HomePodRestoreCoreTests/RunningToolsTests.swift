import XCTest
@testable import HomePodRestoreCore

/// Tools must not outlive their job or the app: ProcessRunner's stop, reap and stop-all, and the
/// sweep for what an earlier run left behind. Uses /bin/sh only.
final class RunningToolsTests: XCTestCase {
    private let sh = URL(fileURLWithPath: "/bin/sh")

    private func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    /// A stand-in for idevicerestore: says who it is, then ignores the polite signals and stays.
    private func stubborn(_ words: String = "") -> ProcessRunner {
        ProcessRunner(executable: sh, arguments: ["-c", "trap '' INT TERM; echo pid=$$; \(words) while :; do sleep 0.1; done"])
    }

    private func pid(in line: String) -> Int32? { line.hasPrefix("pid=") ? Int32(line.dropFirst(4)) : nil }

    final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var _pid: Int32 = 0
        var pid: Int32 { get { lock.sync { _pid } } set { lock.sync { _pid = newValue } } }
    }

    func testStopBeforeStartMeansItNeverStarts() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("ran-\(UUID().uuidString)")
        let runner = ProcessRunner(executable: sh, arguments: ["-c", "touch '\(marker.path)'"])
        runner.cancel()
        let result = try await runner.run { _ in }
        XCTAssertTrue(result.wasCancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "a tool stopped before its start must not run")
    }

    func testReapEndsAToolThatIgnoresPoliteSignalsAndIsNotACancel() async throws {
        let runner = stubborn()
        let box = Box()
        let started = Date()
        async let result = runner.run { [weak self] line in if let p = self?.pid(in: line) { box.pid = p } }
        while box.pid == 0, Date().timeIntervalSince(started) < 10 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(alive(box.pid))
        runner.reap(grace: 0.5)
        let r = try await result
        XCTAssertFalse(r.wasCancelled, "ending a tool that is finished is not the user's Stop")
        XCTAssertLessThan(Date().timeIntervalSince(started), 8)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(alive(box.pid))
    }

    func testStopAllLeavesNothingRunning() async throws {
        let runners = [stubborn(), stubborn(), ProcessRunner(executable: sh, arguments: ["-c", "echo pid=$$; exec sleep 300"])]
        let boxes = runners.map { _ in Box() }
        let tasks = zip(runners, boxes).map { runner, box in
            Task { try await runner.run { [weak self] line in if let p = self?.pid(in: line) { box.pid = p } } }
        }
        let started = Date()
        while boxes.contains(where: { $0.pid == 0 }), Date().timeIntervalSince(started) < 10 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertGreaterThanOrEqual(RunningTools.count, 3)
        let t0 = Date()
        let n = RunningTools.stopAll(grace: 1)
        XCTAssertGreaterThanOrEqual(n, 3)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2.5, "must not hold up quitting")
        for t in tasks { _ = try await t.value }
        try await Task.sleep(nanoseconds: 300_000_000)
        for b in boxes { XCTAssertFalse(alive(b.pid), "pid \(b.pid) outlived stopAll") }
        XCTAssertEqual(RunningTools.stopAll(grace: 0), 0, "nothing left to stop")
    }

    func testElapsedTimes() {
        XCTAssertEqual(LeftoverTools.seconds(etime: "00:07"), 7)
        XCTAssertEqual(LeftoverTools.seconds(etime: "59:59"), 3599)
        XCTAssertEqual(LeftoverTools.seconds(etime: "01:00:00"), 3600)
        let twoDays: TimeInterval = 183_845          // 2 d 3 h 4 min 5 s
        XCTAssertEqual(LeftoverTools.seconds(etime: "2-03:04:05"), twoDays)
        XCTAssertNil(LeftoverTools.seconds(etime: "soon"))
        XCTAssertNil(LeftoverTools.seconds(etime: "1:2:3:4"))
    }

    func testOnlyTheAppsOwnOldOrphansAreLeftovers() {
        let cache = "/Users/nic/Library/Application Support/HomePod Hospital/RestoreCache"
        let fw = "/Users/nic/Library/Application Support/HomePod Hospital/Firmware/18.3 custom.ipsw"
        let ps = """
            1     0 5-02:11:09 /sbin/launchd
          412     1 3-01:02:03 /usr/local/bin/idevicerestore -d -e -y -i 0x001A2B3C4D5E6F70 -C \(cache) \(fw)
          413     1    20:00 /usr/local/bin/idevicerestore -d -e -y -i 0x0000000000000ABC -C \(cache) \(fw)
          414  9001 02:00:00 /usr/local/bin/idevicerestore -d -e -y -i 0x0000000000000DEF -C \(cache) \(fw)
          415     1 09:00:00 /usr/local/bin/idevicerestore -e -C /Users/nic/somewhere-else /tmp/fw.ipsw
          416     1 09:00:00 /bin/bash /Users/nic/bin/not-idevicerestore-at-all -C \(cache) x
          417     1 01:00:00 /Applications/HomePod Hospital.app/Contents/Resources/bin/idevicerestore -d -e -y -z -i 0x1 -C \(cache) \(fw)
          418     1 04:00:00 /usr/bin/tail -f /Users/nic/idevicerestore -C notes.txt
        garbage line
        """
        let procs = LeftoverTools.parse(ps: ps)
        XCTAssertEqual(procs.count, 8)
        XCTAssertEqual(procs[1].command.hasSuffix("18.3 custom.ipsw"), true, "the whole command line, spaces and all")
        let left = LeftoverTools.leftovers(in: procs, cache: cache).map(\.pid)
        // 413 is younger than an hour (could be a restore a crashed app left running), 414 still
        // has a parent (another copy of the app drives it), 415 is somebody's own idevicerestore,
        // 416 and 418 are not idevicerestore.
        XCTAssertEqual(left, [412, 417])
        XCTAssertEqual(LeftoverTools.leftovers(in: procs, cache: cache, olderThan: 60).map(\.pid), [412, 413, 417])
    }

    /// A scripts-only overlay inside the app must not hide a complete one in Application Support.
    func testTheCompleteOverlayWins() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("overlay-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        func make(_ name: String, dropbear: Bool) throws -> URL {
            let u = base.appendingPathComponent(name)
            try fm.createDirectory(at: u.appendingPathComponent("usr/local/bin"), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: u.appendingPathComponent("usr/local/bin/hpdiag-nand"))
            if dropbear { try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: u.appendingPathComponent("usr/local/bin/dropbear")) }
            return u
        }
        let scriptsOnly = try make("in-app-scripts", dropbear: false)
        let fullInApp = try make("in-app-full", dropbear: true)
        let fullInSupport = try make("support-full", dropbear: true)
        let emptySupport = base.appendingPathComponent("support-missing")
        XCTAssertEqual(SSHRamdiskBuilder.chooseOverlay(bundled: fullInApp, support: fullInSupport), fullInApp)
        XCTAssertEqual(SSHRamdiskBuilder.chooseOverlay(bundled: scriptsOnly, support: fullInSupport), fullInSupport,
                       "the notarized app's scripts-only overlay must not win over a complete one")
        XCTAssertEqual(SSHRamdiskBuilder.chooseOverlay(bundled: nil, support: fullInSupport), fullInSupport)
        XCTAssertEqual(SSHRamdiskBuilder.chooseOverlay(bundled: scriptsOnly, support: emptySupport), scriptsOnly,
                       "nothing complete anywhere: as before, so the error names the app's own")
        XCTAssertEqual(SSHRamdiskBuilder.chooseOverlay(bundled: nil, support: emptySupport), emptySupport)
    }

    /// The real `ps` on this machine understands the arguments and this test finds itself in it.
    func testRealPsListing() async throws {
        let ps = ProcessRunner(executable: URL(fileURLWithPath: "/bin/ps"), arguments: LeftoverTools.psArguments)
        let out = try await ps.run { _ in }
        XCTAssertEqual(out.exitCode, 0, out.output)
        let me = LeftoverTools.parse(ps: out.output).first { $0.pid == ProcessInfo.processInfo.processIdentifier }
        XCTAssertNotNil(me, "this process is in the listing")
        XCTAssertTrue(me?.command.contains("xctest") == true || me?.command.contains("PackageTests") == true, me?.command ?? "")
        let swept = await LeftoverTools.sweep(cache: URL(fileURLWithPath: "/nonexistent/cache-\(UUID().uuidString)"))
        XCTAssertEqual(swept, [], "nothing here was started with that cache folder")
    }
}
