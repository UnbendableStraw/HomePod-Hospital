import XCTest
@testable import HomePodRestoreCore

/// Reading pulled crash reports for the one line that matters.
///
/// The fixtures are written here by hand in the two shapes a HomePod's
/// reports come in (a 109-style text body under a JSON header, and a
/// 309-style all-JSON report). Nothing is copied from a real pod: the UUIDs,
/// paths and times are made up.
final class CrashReportTests: XCTestCase {

    /// 13.4.8 wrote type '109' reports: JSON header, then the classic text.
    /// This is the shape of the 2026-11-26 04:50 CODESIGNING kill.
    private let codesigningIPS = """
        {"app_name":"CrashHousekeeping","timestamp":"1969-12-31 16:00:24.00 -0800","app_version":"","slice_uuid":"00000000-0000-0000-0000-000000000000","adam_id":0,"build_version":"","bundleID":"","share_with_app_devs":false,"is_first_party":true,"bug_type":"109","os_version":"audioOS 13.4.8 (17M61)","incident_id":"11111111-2222-3333-4444-555555555555","name":"CrashHousekeeping"}
        Incident Identifier: 11111111-2222-3333-4444-555555555555
        CrashReporter Key:   0000000000000000000000000000000000000000
        Hardware Model:      AudioAccessory1,1
        Process:             CrashHousekeeping [52]
        Path:                /usr/libexec/CrashHousekeeping
        Identifier:          CrashHousekeeping
        Version:             ???
        Code Type:           ARM-64 (Native)
        Role:                Unspecified
        Parent Process:      launchd [1]

        Date/Time:           1969-12-31 16:00:24.0000 -0800
        Launch Time:         1969-12-31 16:00:24.0000 -0800
        OS Version:          audioOS 13.4.8 (17M61)
        Release Type:        User
        Report Version:      104

        Exception Type:  EXC_BAD_ACCESS (SIGKILL (Code Signature Invalid))
        Exception Subtype: UNKNOWN_0x32 at 0x0000000100d704c4
        Termination Reason: Namespace CODESIGNING, Code 0x2
        Triggered by Thread:  0

        Thread 0 Crashed:
        0   CrashHousekeeping             	0x0000000100d704c4 0x100d6c000 + 17604
        """

    /// An ordinary crash in the newer all-JSON shape (bug_type 309), as a
    /// 24K157 pod would write: termination namespace SIGNAL, a bad access.
    private let ordinaryIPS = """
        {"app_name":"mediaserverd","timestamp":"2026-11-27 01:05:12.00 -0800","app_version":"","slice_uuid":"00000000-0000-0000-0000-000000000001","build_version":"","platform":8,"bundleID":"","share_with_app_devs":0,"is_first_party":1,"bug_type":"309","os_version":"audioOS 18.3 (24K157)","roots_installed":0,"incident_id":"66666666-7777-8888-9999-000000000000","name":"mediaserverd"}
        {
          "uptime" : 130,
          "procRole" : "Unspecified",
          "version" : 2,
          "userID" : 501,
          "deployVersion" : 210,
          "modelCode" : "AudioAccessory1,1",
          "coalitionID" : 42,
          "osVersion" : {"isEmbedded" : true, "train" : "audioOS 18.3", "build" : "24K157"},
          "captureTime" : "2026-11-27 01:05:12.0000 -0800",
          "incident" : "66666666-7777-8888-9999-000000000000",
          "pid" : 27,
          "cpuType" : "ARM-64",
          "procName" : "mediaserverd",
          "procPath" : "/usr/sbin/mediaserverd",
          "parentProc" : "launchd",
          "parentPid" : 1,
          "exception" : {"codes":"0x0000000000000001, 0x0000000000000010","rawCodes":[1,16],"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x0000000000000010"},
          "termination" : {"flags":0,"code":11,"namespace":"SIGNAL","indicator":"Segmentation fault: 11","byProc":"exc handler","byPid":27},
          "faultingThread" : 0,
          "threads" : []
        }
        """

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashReportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: the two shapes

    func testCodesigningKillIsThePositiveReadout() {
        let file = URL(fileURLWithPath: "/tmp/CrashHousekeeping-1969-12-31-160024.000.ips")
        let s = CrashReportParser.summarize(text: codesigningIPS, file: file)
        XCTAssertEqual(s.process, "CrashHousekeeping")
        XCTAssertEqual(s.bugType, "109")
        XCTAssertEqual(s.timestamp, "1969-12-31 16:00:24.00 -0800")
        XCTAssertEqual(s.namespace, "CODESIGNING")
        XCTAssertTrue(s.indicator.contains("Code 0x2"), s.indicator)
        XCTAssertTrue(s.indicator.contains("EXC_BAD_ACCESS"), s.indicator)
        XCTAssertTrue(s.isCodeSigning)
        XCTAssertTrue(s.isBadAccess)
        XCTAssertFalse(s.isPanic)
        XCTAssertFalse(s.isJetsam)
        XCTAssertTrue(s.headline.hasPrefix("CrashHousekeeping — killed by code signing (CODESIGNING)"), s.headline)
    }

    func testOrdinaryCrashIsNotCalledCodesigning() {
        let file = URL(fileURLWithPath: "/tmp/mediaserverd-2026-11-27-010512.ips")
        let s = CrashReportParser.summarize(text: ordinaryIPS, file: file)
        XCTAssertEqual(s.process, "mediaserverd")
        XCTAssertEqual(s.bugType, "309")
        XCTAssertEqual(s.namespace, "SIGNAL")
        XCTAssertTrue(s.indicator.hasPrefix("Segmentation fault: 11"), s.indicator)
        XCTAssertTrue(s.indicator.contains("EXC_BAD_ACCESS (SIGSEGV)"), s.indicator)
        XCTAssertFalse(s.isCodeSigning)
        XCTAssertTrue(s.isBadAccess)
        XCTAssertEqual(s.headline, "mediaserverd — SIGNAL: Segmentation fault: 11 — EXC_BAD_ACCESS (SIGSEGV) KERN_INVALID_ADDRESS at 0x0000000000000010 (2026-11-27 01:05:12.00 -0800)")
    }

    /// A jetsam report (298) and a panic (210) are named as such, and a file
    /// that is not a report at all is still listed rather than dropped.
    func testOtherKindsAreNamedAndNothingIsSkipped() {
        let jetsam = """
            {"app_name":"JetsamEvent","timestamp":"2026-11-27 01:06:00.00 -0800","bug_type":"298","os_version":"audioOS 18.3 (24K157)","name":"JetsamEvent"}
            {"largestProcess":"homed","reason":"per-process-limit","processes":[]}
            """
        let j = CrashReportParser.summarize(text: jetsam, file: URL(fileURLWithPath: "/tmp/JetsamEvent-2026-11-27-010600.ips"))
        XCTAssertTrue(j.isJetsam)
        XCTAssertEqual(j.namespace, "JETSAM")
        XCTAssertEqual(j.indicator, "per-process-limit")
        XCTAssertFalse(j.isCodeSigning)

        let panic = "panic(cpu 0 caller 0xfffffff007123456): \"something went wrong\"\nDebugger message: panic\n"
        let p = CrashReportParser.summarize(text: panic, file: URL(fileURLWithPath: "/tmp/panic-full-2026-11-27-010700.panic"))
        XCTAssertTrue(p.isPanic)
        XCTAssertEqual(p.namespace, "PANIC")
        XCTAssertEqual(p.process, "panic")
        XCTAssertTrue(p.headline.contains("panic(cpu 0"))

        let junk = CrashReportParser.summarize(text: "", file: URL(fileURLWithPath: "/tmp/odd-thing.crash"))
        XCTAssertEqual(junk.process, "odd")
        XCTAssertEqual(junk.timestamp, "thing")
        XCTAssertFalse(junk.isCodeSigning)
        XCTAssertTrue(junk.headline.contains("no termination reason"))
    }

    // MARK: scanning a pull directory

    func testScanOrdersCodesigningFirstAndReadsOnlyReports() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let nested = dir.appendingPathComponent("Retired", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try ordinaryIPS.write(to: dir.appendingPathComponent("mediaserverd-2026-11-27-010512.ips"), atomically: true, encoding: .utf8)
        try codesigningIPS.write(to: nested.appendingPathComponent("CrashHousekeeping-1969-12-31-160024.000.ips"), atomically: true, encoding: .utf8)
        try "not a report".write(to: dir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "<plist/>".write(to: dir.appendingPathComponent("something.plist"), atomically: true, encoding: .utf8)

        let found = CrashReportParser.scan(directory: dir)
        XCTAssertEqual(found.count, 2, "only .ips/.crash/.panic files are reports")
        XCTAssertTrue(found[0].isCodeSigning, "the CODESIGNING kill is listed first")
        XCTAssertEqual(found[0].process, "CrashHousekeeping")
        XCTAssertEqual(found[1].process, "mediaserverd")

        let result = CrashReportPullResult(directory: dir, summaries: found, copied: 2)
        XCTAssertEqual(result.codeSigningCount, 1)
    }

    // MARK: the pull itself (no device: only the plumbing is testable here)

    func testDestinationIsPerPodAndPerPull() {
        let udid = String(repeating: "ab12", count: 10)
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let dir = CrashReportPull.destination(udid: udid, now: when)
        XCTAssertEqual(dir.deletingLastPathComponent().lastPathComponent, udid)
        XCTAssertEqual(dir.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "crashreports")
        XCTAssertEqual(dir.lastPathComponent.count, "yyyyMMdd-HHmmss".count)
        XCTAssertTrue(dir.path.hasPrefix(AppPaths.logs.path))
        XCTAssertEqual(CrashReportPull.destination(udid: nil, now: when).deletingLastPathComponent().lastPathComponent,
                       "unknown-udid")
    }

    func testPullFailureTextsSayWhatToDo() {
        XCTAssertTrue(CrashReportPull.explain(output: "ERROR: No device found!").contains("fully booted"))
        XCTAssertTrue(CrashReportPull.explain(output: "ERROR: Could not connect to lockdownd").contains("replug"))
        XCTAssertTrue(CrashReportPull.explain(output: "ERROR: Could not start crash report mover service").contains("wait"))
        XCTAssertTrue(CrashReportPull.explain(output: "something else\nlast line").contains("last line"))
        XCTAssertTrue(CrashReportPull.notInstalled.contains("libimobiledevice"))
    }

    /// With no idevicecrashreport on this machine the pull says so instead of
    /// pretending; with one, this test is skipped rather than touching a pod.
    func testPullWithoutTheToolSaysNotInstalled() async throws {
        try XCTSkipIf(CrashReportPull.locateIdevicecrashreport() != nil, "idevicecrashreport is installed here")
        let outcome = await CrashReportPull().pull(udid: "0", onLog: { _ in })
        guard case .failed(let why) = outcome else { return XCTFail("expected a failure without the tool") }
        XCTAssertEqual(why, CrashReportPull.notInstalled)
    }
}
