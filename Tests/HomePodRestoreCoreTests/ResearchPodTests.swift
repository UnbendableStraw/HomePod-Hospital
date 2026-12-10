import XCTest
@testable import HomePodRestoreCore

/// Research-pod switches (boot-task renames, item 9) and "let it update"
/// (item 8): the status decoder, the completeness rule, the switch metadata,
/// the experiment plan, the controller's gates (no hardware), and a lint of
/// the pod-side script against the ramdisk rules.
final class ResearchPodTests: XCTestCase {

    // MARK: - Fixtures (values from jobs 606 / 608 / 618)

    static func framed(_ json: String, exit: Int = 0) -> String {
        "Warning: Permanently added '[127.0.0.1]:2222' to the list of known hosts.\n"
            + "\(DiagCommands.beginMarker)\n\(json)\n\(DiagCommands.endMarker)\n\(DiagCommands.exitMarkerPrefix)\(exit)===\n"
    }

    /// Job 606: a stock 17M61 restore. Live volume sparse (49 entries, no
    /// launchd), the snapshot is the system.
    static let status606 = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":false,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"absent","present":false,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"absent","present":false,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"absent","present":false,"renamedBackupPresent":false},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"absent","present":false,"renamedBackupPresent":false},{"path":"/usr/libexec/mobileassetd","kind":"absent","present":false,"renamedBackupPresent":false}],\
    "snapshots":["com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F",\
    "libexecCount":49,"launchdPresent":false,"mrmPlistPresent":false,"liveVolumeLooksComplete":false,\
    "nvramTool":true,"rootLiveFSPresent":false,\
    "note":"/dev/disk1s1 is mounted but does not look like the System volume (no SystemVersion.plist / launchd / usr/libexec) - a sparse stock-restore live volume (job 606) or another volume at this disk number"}
    """

    /// Job 608 Q1: the same pod after one normal boot. Live complete (132
    /// entries, launchd 365,776 = 17M61), Apple's snapshot still there.
    static let status608 = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"file","present":true,"size":214432,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":65312,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"file","present":true,"renamedBackupPresent":false,"size":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"file","present":true,"renamedBackupPresent":false,"size":223632},{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}],\
    "snapshots":["com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F",\
    "libexecCount":132,"launchdPresent":true,"launchdSize":365776,"mrmPlistPresent":true,"productBuildVersion":"17M61",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":false}
    """

    /// Job 608 after Q5: snapshot deleted, live still complete, root-live-fs=1.
    static let status608After = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"file","present":true,"size":214432,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":65312,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"file","present":true,"renamedBackupPresent":false,"size":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"file","present":true,"renamedBackupPresent":false,"size":223632},{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}],\
    "snapshots":[],"appleSnapshotCount":0,\
    "libexecCount":132,"launchdPresent":true,"launchdSize":365776,"mrmPlistPresent":true,"productBuildVersion":"17M61",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":true,"rootLiveFS":"1"}
    """

    /// Job 618: the pod after it OTA'd itself to 24K157 (R47.0 table).
    static let status618 = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"file","present":true,"size":230000,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":70000,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"file","present":true,"renamedBackupPresent":false,"size":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"file","present":true,"renamedBackupPresent":false,"size":223632},{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}],\
    "snapshots":["com.apple.os.update-2207559BA69BADEE0572B523421F442BBCDE0C19"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-2207559BA69BADEE0572B523421F442BBCDE0C19",\
    "libexecCount":227,"launchdPresent":true,"launchdSize":588512,"mrmPlistPresent":false,"productBuildVersion":"24K157",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":true,"rootLiveFS":"1"}
    """

    /// 608-shaped status with obliteration switched off.
    static let status608OblitOff = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"absent","present":false,"renamedBackupPresent":true,"backupSize":214432},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":65312,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"file","present":true,"renamedBackupPresent":false,"size":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"file","present":true,"renamedBackupPresent":false,"size":223632},{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}],\
    "snapshots":["com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F",\
    "libexecCount":132,"launchdPresent":true,"launchdSize":365776,"mrmPlistPresent":true,"productBuildVersion":"17M61",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":false}
    """

    /// 608-shaped status with the three OTA daemons switched off (all renamed).
    static let status608OtaOff = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"file","present":true,"size":214432,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":65312,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"absent","present":false,"renamedBackupPresent":true,"backupSize":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"absent","present":false,"renamedBackupPresent":true,"backupSize":223632},{"path":"/usr/libexec/mobileassetd","kind":"absent","present":false,"renamedBackupPresent":true,"backupSize":554368}],\
    "snapshots":["com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F",\
    "libexecCount":132,"launchdPresent":true,"launchdSize":365776,"mrmPlistPresent":true,"productBuildVersion":"17M61",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":false}
    """

    /// 608-shaped status with root-live-fs=1 armed (job 614 / job 624 state), snapshot kept.
    static let status608Armed = """
    {"tool":"research","ok":true,"verdict":"info","mode":"status","volume":"/dev/disk1s1","looksLikeSystemVolume":true,\
    "tasks":{"obliteration":{"path":"/usr/libexec/mobile_obliterator","kind":"file","present":true,"size":214432,"renamedBackupPresent":false},\
    "softwareUpdateEarlyBoot":{"path":"/usr/libexec/MSUEarlyBootTask","kind":"file","present":true,"size":65312,"renamedBackupPresent":false}},\
    "daemons":[{"path":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","kind":"file","present":true,"renamedBackupPresent":false,"size":353408},{"path":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","kind":"file","present":true,"renamedBackupPresent":false,"size":223632},{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}],\
    "snapshots":["com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"],"appleSnapshotCount":1,\
    "bootSnapshotName":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F",\
    "libexecCount":132,"launchdPresent":true,"launchdSize":365776,"mrmPlistPresent":true,"productBuildVersion":"17M61",\
    "liveVolumeLooksComplete":true,"nvramTool":true,"rootLiveFSPresent":true,"rootLiveFS":"1"}
    """

    static let otaOffOK = """
    {"tool":"research","ok":true,"verdict":"pass","mode":"ota-off","action":"rename-set","direction":"off",\
    "renames":[{"from":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","to":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd.nicsfix-orig","mvRC":0,"verified":true},\
    {"from":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated","to":"/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated.nicsfix-orig","mvRC":0,"verified":true},\
    {"from":"/usr/libexec/mobileassetd","to":"/usr/libexec/mobileassetd.nicsfix-orig","mvRC":0,"verified":true}],"umountRC":0,"verified":true}
    """

    static let rootliveOnOK = """
    {"tool":"research","ok":true,"verdict":"pass","mode":"rootlive-on","action":"nvram","variable":"root-live-fs","direction":"on",\
    "libexecCount":132,"launchdPresent":true,"liveVolumeLooksComplete":true,"nvramRC":0,"readbackPresent":true,"readback":"1","verified":true}
    """

    static let rootliveOffOK = """
    {"tool":"research","ok":true,"verdict":"pass","mode":"rootlive-off","action":"nvram","variable":"root-live-fs","direction":"off",\
    "libexecCount":132,"launchdPresent":true,"liveVolumeLooksComplete":true,"nvramRC":0,"readbackPresent":false,"verified":true}
    """

    static let renameOK = """
    {"tool":"research","ok":true,"verdict":"pass","mode":"oblit-off","action":"rename",\
    "from":"/usr/libexec/mobile_obliterator","to":"/usr/libexec/mobile_obliterator.nicsfix-orig",\
    "mvRC":0,"sourceGone":true,"targetPresent":true,"targetSize":214432,"umountRC":0,"verified":true}
    """

    static let deleteOK = """
    {"tool":"research","ok":true,"verdict":"pass","mode":"snapshot-delete","action":"snapshot-delete",\
    "snapshot":"com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F","libexecCount":132,"launchdPresent":true,\
    "liveVolumeLooksComplete":true,"deleteRC":0,"snapshotGone":true,"snapshotsAfter":[],"umountRC":0,"verified":true}
    """

    static let snapshot17M61 = "com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F"

    // MARK: - Status decoding

    func testDecodesSparseStockRestore() throws {
        let s = try ResearchPodStatus.decode(from: Self.framed(Self.status606))
        XCTAssertEqual(s.looksLikeSystemVolume, false)
        XCTAssertEqual(s.libexecCount, 49)
        XCTAssertEqual(s.launchdPresent, false)
        XCTAssertFalse(s.liveVolumeLooksComplete, "job 606: sparse live volume, the snapshot is the system")
        XCTAssertEqual(s.liveVolumeLooksCompleteReported, false)
        XCTAssertEqual(s.bootSnapshotName, Self.snapshot17M61)
        XCTAssertEqual(s.state(of: .obliteration), .absent)
        XCTAssertEqual(s.state(of: .softwareUpdateEarlyBoot), .absent)
        XCTAssertEqual(s.bootsFromSnapshot, true, "no root-live-fs: the snapshot boots (R41)")
        XCTAssertFalse(s.buildLooksLike17M61, "nothing on a sparse volume says which build it is")
    }

    func testDecodesCompleteLiveVolume() throws {
        let s = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        XCTAssertEqual(s.looksLikeSystemVolume, true)
        XCTAssertTrue(s.liveVolumeLooksComplete, "job 608: 132 entries + launchd")
        XCTAssertEqual(s.launchdSize, 365_776)
        XCTAssertTrue(s.buildLooksLike17M61)
        XCTAssertEqual(s.state(of: .obliteration), .enabled)
        XCTAssertEqual(s.task(.obliteration)?.size, 214_432)
        XCTAssertEqual(s.bootsFromSnapshot, true)
        XCTAssertEqual(s.appleSnapshotCount, 1)
    }

    func testDecodesModernBuildAndLiveBoot() throws {
        let s = try ResearchPodStatus.decode(from: Self.framed(Self.status618))
        XCTAssertTrue(s.liveVolumeLooksComplete)
        XCTAssertEqual(s.productBuildVersion, "24K157")
        XCTAssertFalse(s.buildLooksLike17M61, "R47.0 table: 227 entries / 588,512-byte launchd is 24K157")
        XCTAssertEqual(s.bootsFromSnapshot, false, "root-live-fs=1 picks the live volume (R41)")
        XCTAssertEqual(s.bootSnapshotName, "com.apple.os.update-2207559BA69BADEE0572B523421F442BBCDE0C19")
    }

    func testSwitchStateFromFiles() throws {
        let off = try ResearchPodStatus.decode(from: Self.framed(Self.status608OblitOff))
        XCTAssertEqual(off.state(of: .obliteration), .disabled)
        XCTAssertEqual(off.task(.obliteration)?.backupSize, 214_432)
        XCTAssertEqual(off.state(of: .softwareUpdateEarlyBoot), .enabled)

        let both = ResearchPodStatus.BootTask(path: "/usr/libexec/mobile_obliterator", kind: "file", present: true, renamedBackupPresent: true)
        XCTAssertEqual(ResearchPodStatus.state(for: both), .inconsistent, "both files: hands off")
        let link = ResearchPodStatus.BootTask(path: "/usr/libexec/mobile_obliterator", kind: "symlink", present: false, renamedBackupPresent: false)
        XCTAssertEqual(ResearchPodStatus.state(for: link), .inconsistent, "a symlink is never renamed")

        var none = off
        none.tasks = nil
        XCTAssertEqual(none.state(of: .obliteration), .unknown)
    }

    func testOtaDaemonSetStateIsAllOrNothing() throws {
        let on = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        XCTAssertEqual(on.state(of: .otaDaemons), .enabled)
        XCTAssertEqual(on.daemons?.map(\.path), ResearchPodSwitch.otaDaemons.programPaths, "same order as the switch's paths")
        XCTAssertEqual(on.daemons?.map { $0.size ?? 0 }, [353_408, 223_632, 554_368], "R61.4 sizes")

        let off = try ResearchPodStatus.decode(from: Self.framed(Self.status608OtaOff))
        XCTAssertEqual(off.state(of: .otaDaemons), .disabled)

        var mixed = on
        mixed.daemons?[2] = ResearchPodStatus.BootTask(path: "/usr/libexec/mobileassetd", kind: "absent", present: false, renamedBackupPresent: true)
        XCTAssertEqual(mixed.state(of: .otaDaemons), .inconsistent, "two present, one renamed: hands off")

        var absent = on
        absent.daemons = absent.daemons?.map { ResearchPodStatus.BootTask(path: $0.path, kind: "absent", present: false, renamedBackupPresent: false) }
        XCTAssertEqual(absent.state(of: .otaDaemons), .absent)

        var sparse = try ResearchPodStatus.decode(from: Self.framed(Self.status606))
        XCTAssertEqual(sparse.state(of: .otaDaemons), .absent, "job 606: nothing on the sparse live volume")
        sparse.daemons = nil
        XCTAssertEqual(sparse.state(of: .otaDaemons), .unknown)
        var wrongPaths = on
        wrongPaths.daemons?.removeLast()
        XCTAssertEqual(wrongPaths.state(of: .otaDaemons), .unknown, "an older script reporting fewer paths is not trusted")
    }

    func testBootLiveVolumeStateIsTheNVRAMValue() throws {
        let armed = try ResearchPodStatus.decode(from: Self.framed(Self.status608Armed))
        XCTAssertEqual(armed.state(of: .bootLiveVolume), .enabled)
        XCTAssertEqual(armed.rootLiveFSValue, "1")
        XCTAssertEqual(armed.rootLiveFSArmed, true)
        XCTAssertEqual(armed.bootsFromSnapshot, false, "snapshot kept, but root-live-fs picks the live volume (R61.4)")
        XCTAssertEqual(armed.bootSnapshotName, Self.snapshot17M61, "the snapshot is still there as the fallback")

        var s = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        XCTAssertEqual(s.state(of: .bootLiveVolume), .disabled)
        XCTAssertNil(s.rootLiveFSValue)
        s.rootLiveFSPresent = true; s.rootLiveFS = "0"
        XCTAssertEqual(s.state(of: .bootLiveVolume), .disabled, "0 is not armed (R41: != 0)")
        s.rootLiveFS = ""
        XCTAssertEqual(s.state(of: .bootLiveVolume), .disabled, "an emptied variable is not armed (R57.5)")
        s.rootLiveFS = "true"
        XCTAssertEqual(s.state(of: .bootLiveVolume), .inconsistent, "armed by the != 0 rule, but not a value this tool wrote")
        s.nvramTool = false
        XCTAssertEqual(s.state(of: .bootLiveVolume), .unknown)
        XCTAssertNil(s.task(.bootLiveVolume))
        XCTAssertNil(s.task(.otaDaemons))
    }

    func testLiveVolumeCompletenessBoundaries() throws {
        var s = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        s.libexecCount = 99; s.launchdPresent = true
        XCTAssertFalse(s.liveVolumeLooksComplete, "99 entries is below the 100 line")
        s.libexecCount = 100
        XCTAssertTrue(s.liveVolumeLooksComplete, "100 entries + launchd is the minimum")
        s.libexecCount = 132; s.launchdPresent = false
        XCTAssertFalse(s.liveVolumeLooksComplete, "no launchd: Process 1 exec fails (job 560)")
        s.libexecCount = nil; s.launchdPresent = true
        XCTAssertFalse(s.liveVolumeLooksComplete, "unknown count is not complete")
        XCTAssertEqual(ResearchPodStatus.libexecCompleteMinimum, 100)
    }

    func testBuildIdentityFallbacks() throws {
        var s = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        s.productBuildVersion = nil
        XCTAssertTrue(s.buildLooksLike17M61, "launchd 365,776 bytes is 17M61 (R47.0)")
        s.launchdSize = 588_512
        XCTAssertFalse(s.buildLooksLike17M61)
        s.launchdSize = nil
        XCTAssertTrue(s.buildLooksLike17M61, "mrm.plist only exists on 17M61")
        s.mrmPlistPresent = false
        XCTAssertFalse(s.buildLooksLike17M61)
    }

    func testBootsFromSnapshotNeedsNVRAM() throws {
        var s = try ResearchPodStatus.decode(from: Self.framed(Self.status608))
        s.nvramTool = false
        XCTAssertNil(s.bootsFromSnapshot, "no nvram on the ramdisk: unknown, not a guess")
        s.nvramTool = true; s.rootLiveFSPresent = true; s.rootLiveFS = ""
        XCTAssertEqual(s.bootsFromSnapshot, true, "an emptied variable is not a set one (R57.5)")
        s.rootLiveFS = "0"
        XCTAssertEqual(s.bootsFromSnapshot, true)
        s.rootLiveFS = "1"
        XCTAssertEqual(s.bootsFromSnapshot, false)
        s.bootSnapshotName = nil
        XCTAssertEqual(s.bootsFromSnapshot, false, "no snapshot: nothing else to boot")
    }

    func testDecodesWriteResults() throws {
        let r = try ResearchPodWriteResult.decode(from: Self.framed(Self.renameOK))
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.to, "/usr/libexec/mobile_obliterator.nicsfix-orig")
        XCTAssertEqual(r.umountRC, 0)
        XCTAssertEqual(r.verified, true)

        let refused = try ResearchPodWriteResult.decode(from: Self.framed(
            #"{"tool":"research","ok":false,"verdict":"fail","mode":"oblit-off","action":"rename","error":"/usr/libexec/mobile_obliterator.nicsfix-orig already exists. Nothing was changed.","umountRC":0}"#, exit: 2))
        XCTAssertFalse(refused.ok)
        XCTAssertTrue(refused.error?.contains("Nothing was changed") ?? false)

        let d = try ResearchPodWriteResult.decode(from: Self.framed(Self.deleteOK))
        XCTAssertEqual(d.snapshotGone, true)
        XCTAssertEqual(d.snapshotsAfter, [])

        let set = try ResearchPodWriteResult.decode(from: Self.framed(Self.otaOffOK))
        XCTAssertEqual(set.action, "rename-set")
        XCTAssertEqual(set.renames?.count, 3)
        XCTAssertEqual(set.renames?.last?.to, "/usr/libexec/mobileassetd.nicsfix-orig")
        XCTAssertEqual(set.renames?.allSatisfy { $0.verified == true }, true)

        let rolled = try ResearchPodWriteResult.decode(from: Self.framed(
            #"{"tool":"research","ok":false,"verdict":"fail","mode":"ota-off","action":"rename-set","direction":"off","renames":[{"from":"a","to":"a.nicsfix-orig","mvRC":0,"verified":true},{"from":"b","to":"b.nicsfix-orig","mvRC":1,"verified":false}],"rolledBack":["a"],"umountRC":0,"error":"mv b failed (rc=1): Read-only file system. Renaming the ones already done back."}"#, exit: 2))
        XCTAssertFalse(rolled.ok)
        XCTAssertEqual(rolled.rolledBack, ["a"])

        let nv = try ResearchPodWriteResult.decode(from: Self.framed(Self.rootliveOnOK))
        XCTAssertEqual(nv.action, "nvram")
        XCTAssertEqual(nv.variable, "root-live-fs")
        XCTAssertEqual(nv.readback, "1")
        XCTAssertEqual(nv.readbackPresent, true)
        let nvOff = try ResearchPodWriteResult.decode(from: Self.framed(Self.rootliveOffOK))
        XCTAssertEqual(nvOff.readbackPresent, false)
        XCTAssertNil(nvOff.readback)
    }

    // MARK: - Switch metadata

    func testSwitchMetadata() {
        XCTAssertEqual(ResearchPodSwitch.allCases, [.obliteration, .softwareUpdateEarlyBoot, .otaDaemons, .bootLiveVolume])
        XCTAssertEqual(ResearchPodSwitch.obliteration.programPath, "/usr/libexec/mobile_obliterator")
        XCTAssertEqual(ResearchPodSwitch.softwareUpdateEarlyBoot.programPath, "/usr/libexec/MSUEarlyBootTask")
        XCTAssertEqual(ResearchPodSwitch.obliteration.backupPath, "/usr/libexec/mobile_obliterator.nicsfix-orig")
        XCTAssertEqual(ResearchPodSwitch.obliteration.mode(enabled: false), "oblit-off")
        XCTAssertEqual(ResearchPodSwitch.obliteration.mode(enabled: true), "oblit-on")
        XCTAssertEqual(ResearchPodSwitch.softwareUpdateEarlyBoot.mode(enabled: false), "msu-off")
        XCTAssertEqual(ResearchPodSwitch.softwareUpdateEarlyBoot.mode(enabled: true), "msu-on")
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.mode(enabled: false), "ota-off")
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.mode(enabled: true), "ota-on")
        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.mode(enabled: true), "rootlive-on")
        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.mode(enabled: false), "rootlive-off")

        // The three OTA daemons, in the script's order (R61.4).
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.programPaths, [
            "/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd",
            "/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated",
            "/usr/libexec/mobileassetd",
        ])
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.backupPaths.last, "/usr/libexec/mobileassetd.nicsfix-orig")
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.kind, .renameProgramSet)
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.programPath, "", "no single program")
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.evidenceTag, "[I]", "stated benign in R61.4, not yet run on a pod")
        XCTAssertTrue(ResearchPodSwitch.otaDaemons.explanation.hasPrefix("[I]"))
        XCTAssertTrue(ResearchPodSwitch.otaDaemons.explanation.contains("R61.4") && ResearchPodSwitch.otaDaemons.explanation.contains("not yet run on a pod"))
        XCTAssertTrue(ResearchPodSwitch.otaDaemons.explanation.contains("R39.2"), "the cached-executable landmine is named")

        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.kind, .nvramFlag)
        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.programPaths, [])
        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.nvramVariable, "root-live-fs")
        XCTAssertEqual(ResearchPodSwitch.bootLiveVolume.evidenceTag, "[V]")
        XCTAssertTrue(ResearchPodSwitch.bootLiveVolume.explanation.contains("R61.1") && ResearchPodSwitch.bootLiveVolume.explanation.contains("R61.4"))
        XCTAssertTrue(ResearchPodSwitch.bootLiveVolume.explanation.contains("R59.0"), "-s is the persistence discriminator")

        for s in ResearchPodSwitch.allCases {
            XCTAssertFalse(s.title.isEmpty)
            XCTAssertFalse(s.toggleLabel.isEmpty)
            XCTAssertFalse(s.warning.isEmpty)
            XCTAssertTrue(s.warning.contains("Research pods only"))
            XCTAssertEqual(s.rawValue, ResearchPodSwitch(rawValue: s.rawValue)?.rawValue)
            XCTAssertNil(s.nvramVariable == nil ? nil : s.programPaths.first, "a switch is either files or a variable")
            for state in [ResearchPodStatus.SwitchState.enabled, .disabled, .absent, .inconsistent, .unknown] {
                XCTAssertFalse(s.describe(state).isEmpty)
            }
        }
        for s in [ResearchPodSwitch.obliteration, .softwareUpdateEarlyBoot] {
            XCTAssertEqual(s.kind, .renameProgram)
            // R62.0: the boot reverts the live volume, so a rename's persistence
            // across a boot is inferred at best — and the warning must say so.
            XCTAssertEqual(s.evidenceTag, "[I]")
            XCTAssertTrue(s.warning.contains("R62.0"), "\(s): carry the boot-revert caveat")
            XCTAssertTrue(s.explanation.contains("R47.1"), "\(s): cite the finding")
            XCTAssertTrue(s.explanation.contains("R39.2"), "\(s): cite the launchd semantics")
        }
        XCTAssertTrue(ResearchPodSwitch.softwareUpdateEarlyBoot.warning.contains("Wi-Fi"), "pair with keep-off-WiFi (item 4)")
        XCTAssertTrue(ResearchPodSwitch.bootLiveVolume.describe(.enabled).contains("live volume"))
        XCTAssertTrue(ResearchPodSwitch.bootLiveVolume.describe(.disabled).contains("snapshot"))
    }

    // MARK: - The experiment plan

    func testLetItUpdatePlanIsAHypothesisWithSteps() {
        XCTAssertEqual(LetItUpdatePlan.evidenceTag, "[U]")
        XCTAssertTrue(LetItUpdatePlan.isHypothesis)
        XCTAssertTrue(LetItUpdatePlan.hypothesis.contains("second unit"))
        XCTAssertTrue(LetItUpdatePlan.citation.contains("R51.0"))
        XCTAssertGreaterThanOrEqual(LetItUpdatePlan.steps.count, 6)
        XCTAssertEqual(LetItUpdatePlan.steps.map(\.id), Array(1...LetItUpdatePlan.steps.count), "numbered in order")
        for step in LetItUpdatePlan.steps {
            XCTAssertFalse(step.title.isEmpty)
            XCTAssertFalse(step.detail.isEmpty)
        }
        XCTAssertTrue(LetItUpdatePlan.steps.contains { $0.stopIf != nil }, "the checklist says when to stop")
        XCTAssertTrue(LetItUpdatePlan.steps.first?.title.contains("17M61") ?? false)
        // Stage 1's one variable is the non-destructive live boot (R61.1/R61.4) — no delete in stage 1.
        let armStep = LetItUpdatePlan.steps.first { $0.title.contains("root-live-fs=1") }
        XCTAssertNotNil(armStep, "stage 1 arms root-live-fs=1")
        XCTAssertEqual(armStep?.id, 4)
        XCTAssertTrue(armStep?.detail.contains("nvram -s root-live-fs=1") ?? false)
        XCTAssertTrue(armStep?.detail.contains("snapshot stays") ?? false)
        XCTAssertFalse(LetItUpdatePlan.steps.contains { $0.title.lowercased().contains("delete the snapshot") }, "the delete is stage 2")
        XCTAssertTrue(LetItUpdatePlan.secondStageTitle.lowercased().contains("only if stage 1 was null"))
        XCTAssertFalse(LetItUpdatePlan.secondStage.isEmpty)
        XCTAssertTrue(LetItUpdatePlan.secondStage.contains { $0.title.lowercased().contains("delete the snapshot") })
        XCTAssertTrue(LetItUpdatePlan.secondStage.contains { $0.stopIf != nil })
        XCTAssertTrue(LetItUpdatePlan.whyLiveBootFirst.contains("608") && LetItUpdatePlan.whyLiveBootFirst.contains("614"),
                      "the bench OTA came after both changes, so either could be the cause")
        XCTAssertTrue(LetItUpdatePlan.hypothesis.contains("either could be the cause"))
        XCTAssertTrue(LetItUpdatePlan.citation.contains("R61.1"))
        XCTAssertTrue(LetItUpdatePlan.expectedOutcome.contains("24K157"))
        XCTAssertTrue(LetItUpdatePlan.successCriteria.contains { $0.contains("ota-result") })
        XCTAssertTrue(LetItUpdatePlan.successCriteria.contains { $0.contains("24K157") })
        XCTAssertFalse(LetItUpdatePlan.stopConditions.isEmpty)
        XCTAssertTrue(LetItUpdatePlan.caveat.contains("not that it is a repair"))
    }

    // MARK: - Controller gates (no hardware)

    /// Pod-side shell answering `hpdiag-research <mode>` from queues, so the
    /// before/after status reads can differ. Records every command.
    final class ScriptedShell: RamdiskShell, @unchecked Sendable {
        private let lock = NSLock()
        private var queues: [String: [String]]
        private(set) var commands: [String] = []

        init(_ queues: [String: [String]]) { self.queues = queues }

        func run(_ command: String) async throws -> String { answer(command) }

        private func answer(_ command: String) -> String {
            lock.lock(); defer { lock.unlock() }
            commands.append(command)
            guard let range = command.range(of: "hpdiag-research ") else {
                // script check / push / stamp commands
                return "\(DiagCommands.dirMarkerPrefix)\(DiagCommands.pushDirectory)\n\(DiagCommands.stampMarkerPrefix)\n\(DiagCommands.pushedMarkerPrefix)1\n"
            }
            let rest = command[range.upperBound...]
            let mode = String(rest.prefix { $0 != ";" && $0 != " " })
            guard var queue = queues[mode], !queue.isEmpty else {
                return ResearchPodTests.framed("sh: hpdiag-research: not found", exit: 127)
            }
            let out = queue.removeFirst()
            queues[mode] = queue
            return out
        }

        func dumpBinary(_ command: String) async throws -> Data { Data() }
        var modesRun: [String] {
            commands.compactMap { c in
                guard let r = c.range(of: "hpdiag-research ") else { return nil }
                return String(c[r.upperBound...].prefix { $0 != ";" })
            }
        }
    }

    static func blob(serial: String) -> Data {
        var d = Data("gfCS".utf8)
        d.append(contentsOf: [0, 0, 0, 0])
        d.append(Data("mNrS".utf8)); d.append(Data(serial.utf8)); d.append(0)
        return d
    }

    func pod(serial: String? = "SERIAL000001", shell: ScriptedShell) -> BootedPod {
        BootedPod(transport: FakeSysCfgTransport(seed: serial.map(Self.blob) ?? Data()), shell: shell, teardown: {})
    }

    func testStatusOnBootedPod() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)]])
        guard case .ok(let report) = await ResearchPodController.status(on: pod(shell: shell)) else { return XCTFail("expected a report") }
        XCTAssertEqual(report.serial, "SERIAL000001")
        XCTAssertEqual(report.status.state(of: .obliteration), .enabled)
        XCTAssertEqual(shell.modesRun, ["status"])
    }

    func testSwitchOffReadsBeforeAndAfter() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608OblitOff)],
                                   "oblit-off": [Self.framed(Self.renameOK)]])
        let outcome = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell))
        guard case .ok(let change) = outcome else { return XCTFail("expected a change, got \(outcome)") }
        XCTAssertEqual(change.before.state(of: .obliteration), .enabled)
        XCTAssertEqual(change.after.state(of: .obliteration), .disabled)
        XCTAssertEqual(change.result.to, "/usr/libexec/mobile_obliterator.nicsfix-orig")
        XCTAssertEqual(change.serial, "SERIAL000001")
        XCTAssertEqual(change.action, .setSwitch(.obliteration, enabled: false))
        XCTAssertTrue(change.summary.contains("present") && change.summary.contains("off"))
        XCTAssertEqual(shell.modesRun, ["status", "oblit-off", "status"], "value is read before and AFTER, in a fresh mount")
    }

    func testSwitchBackOn() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608OblitOff), Self.framed(Self.status608)],
                                   "oblit-on": [Self.framed(Self.renameOK.replacingOccurrences(of: "oblit-off", with: "oblit-on"))]])
        guard case .ok(let change) = await ResearchPodController.set(.obliteration, enabled: true, on: pod(shell: shell)) else { return XCTFail("expected ok") }
        XCTAssertEqual(change.after.state(of: .obliteration), .enabled)
        XCTAssertEqual(shell.modesRun, ["status", "oblit-on", "status"])
    }

    func testWriteRefusesWithoutIdentity() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)], "oblit-off": [Self.framed(Self.renameOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(serial: nil, shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("serial"), why)
        XCTAssertEqual(shell.modesRun, ["status"], "nothing written")
    }

    func testWriteRefusesOnSparseVolume() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status606)], "oblit-off": [Self.framed(Self.renameOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("System volume"), why)
        XCTAssertEqual(shell.modesRun, ["status"])
    }

    func testWriteRefusesOnUnverifiedBuild() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status618)], "oblit-off": [Self.framed(Self.renameOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("24K157") && why.contains("17M61"), why)
        XCTAssertEqual(shell.modesRun, ["status"])
    }

    func testWriteRefusesWhenAlreadyInThatState() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608OblitOff)], "oblit-off": [Self.framed(Self.renameOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("already off"), why)
        XCTAssertEqual(shell.modesRun, ["status"])
    }

    func testWriteFailsWhenAfterReadDoesNotShowTheChange() async {
        // The script said ok, but the fresh mount still shows the file: refuse to call it done.
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608)],
                                   "oblit-off": [Self.framed(Self.renameOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected failure") }
        XCTAssertTrue(why.contains("follow-up read"), why)
    }

    func testScriptRefusalIsSurfaced() async {
        let refused = Self.framed(#"{"tool":"research","ok":false,"verdict":"fail","mode":"oblit-off","error":"/usr/libexec/mobile_obliterator.nicsfix-orig already exists. Nothing was changed."}"#, exit: 2)
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)], "oblit-off": [refused]])
        guard case .failed(let why) = await ResearchPodController.set(.obliteration, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected failure") }
        XCTAssertTrue(why.contains("already exists"), why)
    }

    // MARK: root-live-fs (bootLiveVolume)

    func testArmRootLiveFSReadsBeforeAndAfter() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608Armed)],
                                   "rootlive-on": [Self.framed(Self.rootliveOnOK)]])
        let outcome = await ResearchPodController.set(.bootLiveVolume, enabled: true, on: pod(shell: shell))
        guard case .ok(let change) = outcome else { return XCTFail("expected a change, got \(outcome)") }
        XCTAssertEqual(change.before.state(of: .bootLiveVolume), .disabled)
        XCTAssertEqual(change.after.state(of: .bootLiveVolume), .enabled)
        XCTAssertEqual(change.after.rootLiveFSValue, "1")
        XCTAssertEqual(change.after.bootSnapshotName, Self.snapshot17M61, "the snapshot is untouched")
        XCTAssertEqual(change.result.readback, "1")
        XCTAssertEqual(shell.modesRun, ["status", "rootlive-on", "status"])
        XCTAssertTrue(change.summary.contains("not set") && change.summary.contains("set to 1"))
    }

    func testDisarmRootLiveFS() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608Armed), Self.framed(Self.status608)],
                                   "rootlive-off": [Self.framed(Self.rootliveOffOK)]])
        guard case .ok(let change) = await ResearchPodController.set(.bootLiveVolume, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected ok") }
        XCTAssertEqual(change.after.state(of: .bootLiveVolume), .disabled)
        XCTAssertEqual(shell.modesRun, ["status", "rootlive-off", "status"])
    }

    func testArmRootLiveFSRefusesOnSparseLiveVolume() async {
        // Complete-looking volume whose count fell below the line: the live
        // volume cannot boot, so root-live-fs=1 would be job 560's brick.
        let sparse = Self.status608.replacingOccurrences(of: "\"libexecCount\":132", with: "\"libexecCount\":54")
        let shell = ScriptedShell(["status": [Self.framed(sparse)], "rootlive-on": [Self.framed(Self.rootliveOnOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.bootLiveVolume, enabled: true, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("job 560"), why)
        XCTAssertEqual(shell.modesRun, ["status"], "nothing written")

        // Disarming has no such gate.
        let shell2 = ScriptedShell(["status": [Self.framed(sparse.replacingOccurrences(of: "\"rootLiveFSPresent\":false", with: "\"rootLiveFSPresent\":true,\"rootLiveFS\":\"1\"")),
                                               Self.framed(sparse)],
                                    "rootlive-off": [Self.framed(Self.rootliveOffOK)]])
        guard case .ok = await ResearchPodController.set(.bootLiveVolume, enabled: false, on: pod(shell: shell2)) else { return XCTFail("disarm should not be gated on completeness") }
    }

    func testArmRootLiveFSRefusesWhenAlreadyArmedOrOdd() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608Armed)], "rootlive-on": [Self.framed(Self.rootliveOnOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.bootLiveVolume, enabled: true, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("already on"), why)

        let odd = Self.status608Armed.replacingOccurrences(of: "\"rootLiveFS\":\"1\"", with: "\"rootLiveFS\":\"true\"")
        let shell2 = ScriptedShell(["status": [Self.framed(odd)], "rootlive-off": [Self.framed(Self.rootliveOffOK)]])
        guard case .failed(let why2) = await ResearchPodController.set(.bootLiveVolume, enabled: false, on: pod(shell: shell2)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why2.contains("won't interpret"), why2)
        XCTAssertEqual(shell2.modesRun, ["status"])
    }

    func testArmRootLiveFSFailsWhenReadBackDoesNotShowIt() async {
        // Script said ok but the follow-up status still shows it unset (a lost write): not done.
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608)],
                                   "rootlive-on": [Self.framed(Self.rootliveOnOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.bootLiveVolume, enabled: true, on: pod(shell: shell)) else { return XCTFail("expected failure") }
        XCTAssertTrue(why.contains("follow-up read"), why)
    }

    // MARK: OTA daemons (all or nothing)

    func testOtaDaemonsOffReadsBeforeAndAfter() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608OtaOff)],
                                   "ota-off": [Self.framed(Self.otaOffOK)]])
        let outcome = await ResearchPodController.set(.otaDaemons, enabled: false, on: pod(shell: shell))
        guard case .ok(let change) = outcome else { return XCTFail("expected a change, got \(outcome)") }
        XCTAssertEqual(change.before.state(of: .otaDaemons), .enabled)
        XCTAssertEqual(change.after.state(of: .otaDaemons), .disabled)
        XCTAssertEqual(change.result.renames?.count, 3)
        XCTAssertEqual(shell.modesRun, ["status", "ota-off", "status"])
        XCTAssertTrue(change.summary.contains("all three"))
    }

    func testOtaDaemonsBackOn() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608OtaOff), Self.framed(Self.status608)],
                                   "ota-on": [Self.framed(Self.otaOffOK.replacingOccurrences(of: "\"ota-off\"", with: "\"ota-on\"").replacingOccurrences(of: "\"direction\":\"off\"", with: "\"direction\":\"on\""))]])
        guard case .ok(let change) = await ResearchPodController.set(.otaDaemons, enabled: true, on: pod(shell: shell)) else { return XCTFail("expected ok") }
        XCTAssertEqual(change.after.state(of: .otaDaemons), .enabled)
        XCTAssertEqual(shell.modesRun, ["status", "ota-on", "status"])
    }

    func testOtaDaemonsRefuseOnAMixedSet() async {
        let mixed = Self.status608.replacingOccurrences(
            of: #"{"path":"/usr/libexec/mobileassetd","kind":"file","present":true,"renamedBackupPresent":false,"size":554368}"#,
            with: #"{"path":"/usr/libexec/mobileassetd","kind":"absent","present":false,"renamedBackupPresent":false}"#)
        let shell = ScriptedShell(["status": [Self.framed(mixed)], "ota-off": [Self.framed(Self.otaOffOK)]])
        guard case .failed(let why) = await ResearchPodController.set(.otaDaemons, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("mixed"), why)
        XCTAssertEqual(shell.modesRun, ["status"], "nothing written")
    }

    func testOtaDaemonsRollbackIsReported() async {
        let rolled = Self.framed(#"{"tool":"research","ok":false,"verdict":"fail","mode":"ota-off","action":"rename-set","direction":"off","renames":[{"from":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd","to":"/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd.nicsfix-orig","mvRC":0,"verified":true},{"from":"/usr/libexec/mobileassetd","to":"/usr/libexec/mobileassetd.nicsfix-orig","mvRC":1,"verified":false}],"rolledBack":["/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd"],"umountRC":0,"error":"mv /usr/libexec/mobileassetd failed (rc=1): Read-only file system. Renaming the ones already done back."}"#, exit: 2)
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)], "ota-off": [rolled]])
        guard case .failed(let why) = await ResearchPodController.set(.otaDaemons, enabled: false, on: pod(shell: shell)) else { return XCTFail("expected failure") }
        XCTAssertTrue(why.contains("Rolled back: /System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd"), why)
        XCTAssertFalse(why.contains("ROLLBACK FAILED"))
    }

    func testDeleteBootSnapshotHappyPath() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608After)],
                                   "snapshot-delete": [Self.framed(Self.deleteOK)]])
        let outcome = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell), expectedName: Self.snapshot17M61)
        guard case .ok(let change) = outcome else { return XCTFail("expected ok, got \(outcome)") }
        XCTAssertEqual(change.before.bootSnapshotName, Self.snapshot17M61)
        XCTAssertNil(change.after.bootSnapshotName)
        XCTAssertTrue(change.after.liveVolumeLooksComplete)
        XCTAssertEqual(shell.modesRun, ["status", "snapshot-delete \(Self.snapshot17M61)", "status"], "the exact name is passed to the pod")
    }

    func testDeleteRefusesOnSparseLiveVolume() async {
        // 606 reports the volume as not-system AND sparse; both gates fire — the
        // point is that nothing reaches the pod.
        let shell = ScriptedShell(["status": [Self.framed(Self.status606)], "snapshot-delete": [Self.framed(Self.deleteOK)]])
        guard case .failed = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell), expectedName: Self.snapshot17M61) else { return XCTFail("expected refusal") }
        XCTAssertEqual(shell.modesRun, ["status"])

        // A complete-looking volume whose count fell below the line.
        var sparse = Self.status608
        sparse = sparse.replacingOccurrences(of: "\"libexecCount\":132", with: "\"libexecCount\":54")
        let shell2 = ScriptedShell(["status": [Self.framed(sparse)], "snapshot-delete": [Self.framed(Self.deleteOK)]])
        guard case .failed(let why) = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell2), expectedName: Self.snapshot17M61) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("job 560"), why)
        XCTAssertEqual(shell2.modesRun, ["status"])
    }

    func testDeleteRefusesWhenTheNameDiffers() async {
        let other = "com.apple.os.update-2207559BA69BADEE0572B523421F442BBCDE0C19"
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)], "snapshot-delete": [Self.framed(Self.deleteOK)]])
        guard case .failed(let why) = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell), expectedName: other) else { return XCTFail("expected refusal") }
        XCTAssertTrue(why.contains("not the one shown"), why)
        XCTAssertEqual(shell.modesRun, ["status"])
    }

    func testDeleteRejectsAnythingButASnapshotName() async {
        let shell = ScriptedShell([:])
        for bad in ["", "com.apple.os.update-3E3F", "com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1F; rm -rf /mnt1",
                    "nicsfix-134-good", "com.apple.os.update-3E3FF731963C097F35DCDAA52441EFAE2E768E1FA"] {
            XCTAssertFalse(ResearchPodController.isValidSnapshotName(bad), bad)
            guard case .failed = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell), expectedName: bad) else { return XCTFail("accepted \(bad)") }
        }
        XCTAssertTrue(ResearchPodController.isValidSnapshotName(Self.snapshot17M61))
        XCTAssertTrue(shell.commands.isEmpty, "nothing was sent to the pod")
    }

    func testDeleteFailsWhenSnapshotStillListedAfterwards() async {
        let shell = ScriptedShell(["status": [Self.framed(Self.status608), Self.framed(Self.status608)],
                                   "snapshot-delete": [Self.framed(Self.deleteOK)]])
        guard case .failed(let why) = await ResearchPodController.deleteBootSnapshot(on: pod(shell: shell), expectedName: Self.snapshot17M61) else { return XCTFail("expected failure") }
        XCTAssertTrue(why.contains("still listed"), why)
    }

    func testControllerBootsThroughTheBooter() async {
        struct Booter: RamdiskBooter {
            let pod: BootedPod
            func boot(ecid: UInt64, onLog: @escaping @Sendable (String) -> Void) async throws -> BootedPod { pod }
        }
        let shell = ScriptedShell(["status": [Self.framed(Self.status608)]])
        let controller = ResearchPodController(booter: Booter(pod: pod(shell: shell)))
        guard case .ok(let report) = await controller.status(ecid: 1) else { return XCTFail("expected a report") }
        XCTAssertEqual(report.status.productBuildVersion, "17M61")
    }

    // MARK: - Script lint (the ramdisk rules, enforced)

    static var scriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/ssh-ramdisk-overlay/usr/local/bin/hpdiag-research")
    }

    func scriptText() throws -> String {
        let url = Self.scriptURL
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "overlay script isn't in this checkout")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Lines that are commands: not blank, not comments.
    static func commandLines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// The body of a `name() {` … `}` function (top-level, closing brace at column 0).
    static func functionBody(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "\n\(name)() {\n") else { return nil }
        guard let end = text.range(of: "\n}\n", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }

    func testScriptHasASafeNameAndIsBundled() throws {
        XCTAssertTrue(DiagScript(name: ResearchPodController.scriptName, text: "x").hasSafeName)
        let text = try scriptText()
        XCTAssertTrue(text.hasPrefix("#!/bin/sh\n"))
        XCTAssertTrue(text.contains(DiagCommands.beginMarker) && text.contains(DiagCommands.endMarker))
    }

    func testScriptSetsPathFirst() throws {
        let text = try scriptText()
        let first = Self.commandLines(text).first(where: { !$0.hasPrefix("#!") })
        XCTAssertEqual(first, "PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin; export PATH",
                       "R47.3: the ramdisk's default PATH lacks /usr/sbin; set and export it before anything else")
    }

    /// Every command word in the script's command lines: the first word after
    /// a line start, `;`, `|`, `&&`, `||`, `(`, `{`, `$(` or a backtick, with
    /// leading `VAR=value` assignments skipped. Comment text is never scanned.
    static func commandWords(_ text: String) -> [(word: String, line: String)] {
        var out: [(String, String)] = []
        for line in commandLines(text) {
            let pieces = line.replacingOccurrences(of: "$(", with: ";")
                .components(separatedBy: CharacterSet(charactersIn: ";|&(){`"))
            let keywords: Set<String> = ["if", "then", "else", "elif", "fi", "while", "do", "done", "!", "case", "esac", "in"]
            for piece in pieces {
                let words = piece.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")
                    .filter { !$0.isEmpty }
                var i = 0
                while i < words.count, words[i].contains("=") || keywords.contains(words[i]) { i += 1 }
                guard i < words.count else { continue }
                out.append((words[i], line))
            }
        }
        return out
    }

    func testScriptUsesNoHeredocAndNoAbsentTool() throws {
        let text = try scriptText()
        XCTAssertFalse(text.contains("<<"), "a heredoc eats the rest of a script arriving on stdin (R56.8)")
        // Tools job 589 showed to be ABSENT from the ramdisk, as command words.
        let absent = ["awk", "tr", "sort", "uniq", "od", "strings", "cmp", "diff", "df", "md5", "shasum",
                      "plutil", "defaults", "python", "perl", "ps", "touch", "diskutil", "gpt", "base64",
                      "readlink", "basename", "dirname", "timeout"]
        for (word, line) in Self.commandWords(text) {
            XCTAssertFalse(absent.contains(word), "absent tool \"\(word)\" in: \(line)")
            XCTAssertNotEqual(word, "ioreg", "never ioreg here (R56.3): \(line)")
        }
    }

    func testScriptNeverRevertsCreatesOrClearsAndNeverTouchesTheDataVolume() throws {
        let text = try scriptText()
        XCTAssertFalse(text.contains("snaputil -r"), "R38.1: the revert destroyed a volume")
        XCTAssertFalse(text.contains("snaputil -c"), "never create a snapshot (snapswap.sh is not to be copied)")
        XCTAssertFalse(text.contains("snaputil -n"))
        XCTAssertFalse(text.contains("snaputil -s"))
        XCTAssertFalse(text.contains("nvram -c"), "deletes every variable")
        XCTAssertFalse(text.contains("nvram -p"), "never the whole variable list here")
        XCTAssertFalse(text.contains("nvram -f") || text.contains("nvram -b") || text.contains("nvram -r"))
        // The ONLY nvram invocations: one read of root-live-fs, the force-synced
        // set, and the force-synced delete (R59.0/R60: "-s" is what reaches NOR).
        let nvramLines = Self.commandWords(text).filter { $0.word == "nvram" }.map(\.line)
        let allowed = ["nvram \"$RLFS\"", "nvram -s \"$RLFS=1\"", "nvram -s -d \"$RLFS\""]
        for line in nvramLines {
            XCTAssertTrue(allowed.contains { line.contains($0) }, "unexpected nvram use: \(line)")
        }
        XCTAssertEqual(Set(nvramLines.filter { $0.contains("nvram -s") }).count, 2, "one set, one delete, both with -s")
        XCTAssertTrue(text.contains("RLFS=root-live-fs\n"), "the one variable this script writes")
        XCTAssertFalse(text.contains("disk1s2"), "the encrypted Data volume hangs the ramdisk")
        XCTAssertFalse(text.contains("disk1s3"))
        // As command words (comments may mention them): no raw device reads,
        // no delete, no copy (R39.1: nothing executable at a boot-task path),
        // no mode or owner changes. The script renames, and that is all.
        let banned = ["dd", "rm", "rmdir", "cp", "chmod", "chown", "ln", "cat", "newfs_apfs", "asr", "hdik", "reboot", "halt"]
        for (word, line) in Self.commandWords(text) {
            XCTAssertFalse(banned.contains(word), "\"\(word)\" in: \(line)")
        }
        // The only writes to the mounted volume: mv in do_rename (1), mv in
        // do_rename_set (forward + rollback = 2), and one snaputil -d.
        let mvs = Self.commandWords(text).filter { $0.word == "mv" }.map(\.line)
        XCTAssertEqual(mvs.count, 3, mvs.joined(separator: "\n"))
        XCTAssertEqual(Self.commandWords(text).filter { $0.word == "snaputil" && $0.line.contains("snaputil -d") }.count, 1)
        XCTAssertEqual(Self.commandWords(text).filter { $0.word == "snaputil" && !$0.line.contains("snaputil -l") && !$0.line.contains("snaputil -d") }.count, 0, "snaputil is only ever -l or -d")
        for fn in ["do_rename", "do_rename_set"] {
            let body = try XCTUnwrap(Self.functionBody(fn, in: text), fn)
            for line in Self.commandWords(body).filter({ $0.word == "mv" }).map(\.line) {
                XCTAssertTrue(line.contains("\"$MNT$"), "\(fn): every mv is rooted at the mount point: \(line)")
            }
        }
        // Nothing redirects into the mounted volume.
        XCTAssertFalse(text.contains("> \"$MNT") || text.contains(">\"$MNT") || text.contains("> /mnt1") || text.contains(">/mnt1"),
                       "no file is created on the System volume")
    }

    func testScriptHardcodesExactlyTheRenamePaths() throws {
        let text = try scriptText()
        let regex = try NSRegularExpression(pattern: "/usr/libexec/([A-Za-z0-9_.-]+)")
        var found = Set<String>()
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range(at: 1), in: text) { found.insert(String(text[r])) }
        }
        XCTAssertEqual(found, ["mobile_obliterator", "MSUEarlyBootTask", "mobileassetd"],
                       "R47.1 + R61.4: these and nothing else; the backup name is built from a suffix variable")
        let fw = try NSRegularExpression(pattern: "/System/Library/PrivateFrameworks/([A-Za-z0-9_./-]+)")
        var frameworks = Set<String>()
        for m in fw.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range(at: 1), in: text) { frameworks.insert(String(text[r])) }
        }
        XCTAssertEqual(frameworks, ["SoftwareUpdateController.framework/Support/sucontrollerd",
                                    "MobileSoftwareUpdate.framework/Support/softwareupdated"], "R61.4's two framework daemons and no other")
        XCTAssertTrue(text.contains("OBLIT=/usr/libexec/mobile_obliterator\n"))
        XCTAssertTrue(text.contains("MSU=/usr/libexec/MSUEarlyBootTask\n"))
        XCTAssertTrue(text.contains("SUCTRL=/System/Library/PrivateFrameworks/SoftwareUpdateController.framework/Support/sucontrollerd\n"))
        XCTAssertTrue(text.contains("SWUPD=/System/Library/PrivateFrameworks/MobileSoftwareUpdate.framework/Support/softwareupdated\n"))
        XCTAssertTrue(text.contains("MASSET=/usr/libexec/mobileassetd\n"))
        XCTAssertTrue(text.contains("BACKUP_SUFFIX=\(ResearchPodSwitch.backupSuffix)\n"))
        // The Swift side and the script agree on the three daemons, in order.
        let dispatch = try XCTUnwrap(Self.commandLines(text).first { $0.hasPrefix("ota-off)") })
        XCTAssertTrue(dispatch.contains("do_rename_set off \"$SUCTRL\" \"$SWUPD\" \"$MASSET\""), dispatch)
        XCTAssertEqual(ResearchPodSwitch.otaDaemons.programPaths.map { $0.components(separatedBy: "/").last! }, ["sucontrollerd", "softwareupdated", "mobileassetd"])
        // No mode takes a path argument: the only argv use is the mode and the snapshot name.
        XCTAssertFalse(text.contains("$3"))
        XCTAssertTrue(text.contains("MODE=${1:-status}"))
        XCTAssertTrue(text.contains("EXPECT=${2:-}"))
    }

    func testStatusModeMountsReadOnly() throws {
        let text = try scriptText()
        XCTAssertTrue(text.contains("mount_apfs -o ro \"$VOL\" \"$MNT\""), "the tolerant read-only form (sysvol-mount2.sh)")
        let status = try XCTUnwrap(Self.functionBody("do_status", in: text))
        XCTAssertTrue(status.contains("mount_sysvol ro"))
        XCTAssertFalse(status.contains("mount_sysvol rw"))
        XCTAssertFalse(status.contains("mv "))
        XCTAssertFalse(status.contains("snaputil -d"))
    }

    func testWriteModesCheckTheVolumeReadOnlyBeforeRemountingReadWrite() throws {
        let text = try scriptText()
        XCTAssertTrue(text.contains("SystemVersion.plist\" ]") && text.contains("sbin/launchd\" ]") && text.contains("usr/libexec\" ]"),
                      "the content check that stands in for a stable disk number")
        for fn in ["do_rename", "do_rename_set", "do_snapshot_delete"] {
            let body = try XCTUnwrap(Self.functionBody(fn, in: text), fn)
            let ro = try XCTUnwrap(body.range(of: "mount_sysvol ro"), "\(fn) mounts read-only first")
            let check = try XCTUnwrap(body.range(of: "is_system_volume"), "\(fn) checks the volume by content")
            let rw = try XCTUnwrap(body.range(of: "mount_sysvol rw"), "\(fn) then remounts read-write")
            XCTAssertLessThan(ro.lowerBound, check.lowerBound, "\(fn): read-only mount before the check")
            XCTAssertLessThan(check.lowerBound, rw.lowerBound, "\(fn): check before the read-write remount")
            XCTAssertTrue(body.contains("[ -z \"$ERR\" ] && mount_sysvol rw"), "\(fn): no remount after a failed check")
        }
    }

    func testEveryWriteModeEndsWithSyncThenUmount() throws {
        let text = try scriptText()
        for fn in ["do_rename", "do_rename_set", "do_snapshot_delete"] {
            let body = try XCTUnwrap(Self.functionBody(fn, in: text), fn)
            let lines = Self.commandLines(body)
            XCTAssertGreaterThan(lines.count, 2)
            let last = lines[lines.count - 1], beforeLast = lines[lines.count - 2]
            XCTAssertEqual(beforeLast, "sync", "\(fn): sync before the final umount (R56.0)")
            XCTAssertTrue(last.contains("umount \"$MNT\""), "\(fn): umount is the last pod action, got: \(last)")
        }
        // The dispatcher calls the write function, then only the report (no pod action after it).
        for mode in ["oblit-off", "oblit-on", "msu-off", "msu-on"] {
            XCTAssertTrue(text.contains("\(mode))"), mode)
            let line = try XCTUnwrap(Self.commandLines(text).first { $0.hasPrefix("\(mode))") })
            XCTAssertTrue(line.contains("do_rename ") && line.contains("report_rename "), line)
        }
        for mode in ["ota-off", "ota-on"] {
            let line = try XCTUnwrap(Self.commandLines(text).first { $0.hasPrefix("\(mode))") })
            XCTAssertTrue(line.contains("do_rename_set \(mode.hasSuffix("off") ? "off" : "on") ") && line.contains("report_rename_set "), line)
        }
        for mode in ["rootlive-on", "rootlive-off"] {
            let line = try XCTUnwrap(Self.commandLines(text).first { $0.hasPrefix("\(mode))") })
            XCTAssertTrue(line.contains("do_rootlive \(mode.hasSuffix("on") ? "on" : "off");") && line.contains("report_rootlive "), line)
        }
        let del = try XCTUnwrap(Self.commandLines(text).first { $0.hasPrefix("snapshot-delete)") })
        XCTAssertTrue(del.contains("do_snapshot_delete; report_snapshot_delete"))
        XCTAssertFalse(text.contains("mount_apfs \"$VOL\" \"$MNT\" 2>&1); MOUNT_RC=$?\n  fi\n  sync"), "sanity: helpers are not confused with the epilogue")
    }

    func testRenameModeVerifiesByValueAndRefusesLoudly() throws {
        let text = try scriptText()
        let body = try XCTUnwrap(Self.functionBody("do_rename", in: text))
        XCTAssertTrue(body.contains("[ -L \"$MNT$dr_src\" ] || [ ! -f \"$MNT$dr_src\" ]"), "regular file only")
        XCTAssertTrue(body.contains("[ -e \"$MNT$dr_dst\" ] || [ -L \"$MNT$dr_dst\" ]"), "target must not exist")
        XCTAssertEqual(body.components(separatedBy: "mv \"").count - 1, 1, "exactly one mv")
        XCTAssertTrue(body.contains("SRC_GONE=") && body.contains("DST_PRESENT="), "verified by VALUE after the mv")
        let report = try XCTUnwrap(Self.functionBody("report_rename", in: text))
        XCTAssertTrue(report.contains("refuse \"$ERR\""))
        XCTAssertTrue(report.contains("rename did not verify by value"))
        let refuse = try XCTUnwrap(Self.functionBody("refuse", in: text))
        XCTAssertTrue(refuse.contains("exit 2"), "a refusal exits non-zero")
        XCTAssertTrue(refuse.contains("\"ok\":false"))
    }

    func testSnapshotDeleteModeIsGatedAndUsesOnlyTheDeleteForm() throws {
        let text = try scriptText()
        let body = try XCTUnwrap(Self.functionBody("do_snapshot_delete", in: text))
        XCTAssertTrue(body.contains("[ \"$LIVE_COMPLETE\" = true ] ||"), "refuses on a sparse live volume (job 560 vs 608)")
        XCTAssertTrue(body.contains("[ \"$APPLE_N\" -eq 1 ]"), "exactly one Apple snapshot")
        XCTAssertTrue(body.contains("[ \"$EXPECT\" != \"$SNAP\" ]"), "the name the app showed must match")
        XCTAssertTrue(body.contains("snaputil -d \"$SNAP\" \"$MNT\""), "the form job 608 used")
        XCTAssertEqual(body.components(separatedBy: "snaputil -d").count - 1, 1)
        XCTAssertTrue(body.contains("GONE=true;") && body.contains("GONE=false"), "listed again afterwards")
        XCTAssertTrue(text.contains("grep -q -E -e '^com\\.apple\\.os\\.update-[0-9A-Fa-f]{40}$'"), "only that name shape")
        XCTAssertEqual(text.components(separatedBy: "LIBEXEC_COMPLETE_MIN=").count - 1, 1)
        XCTAssertTrue(text.contains("LIBEXEC_COMPLETE_MIN=\(ResearchPodStatus.libexecCompleteMinimum)\n"), "same rule as the Swift side")
    }

    func testRenameSetIsAllOrNothing() throws {
        let text = try scriptText()
        let check = try XCTUnwrap(Self.functionBody("rs_check", in: text))
        XCTAssertTrue(check.contains("for rc_p in \"$@\"; do"), "every path is checked")
        XCTAssertTrue(check.contains("[ -L \"$MNT$rs_src\" ] || [ ! -f \"$MNT$rs_src\" ]"), "regular file only")
        XCTAssertTrue(check.contains("[ -e \"$MNT$rs_dst\" ] || [ -L \"$MNT$rs_dst\" ]"), "no target may exist")
        XCTAssertTrue(check.contains("return 1"), "the first problem stops the whole set")

        let body = try XCTUnwrap(Self.functionBody("do_rename_set", in: text))
        let checkRO = try XCTUnwrap(body.range(of: "rs_check \"$rs_dir\" \"$@\""), "checked before the first mv")
        let firstMv = try XCTUnwrap(body.range(of: "mv \"$MNT$rs_src\" \"$MNT$rs_dst\""))
        XCTAssertLessThan(checkRO.lowerBound, firstMv.lowerBound)
        XCTAssertEqual(body.components(separatedBy: "rs_check \"$rs_dir\" \"$@\"").count - 1, 2, "once on the read-only view, once again on the read-write view")
        XCTAssertTrue(body.contains("[ -z \"$ERR\" ] && rs_check"), "no mv after a failed check")
        // Rollback: the done ones are renamed back when a later mv fails.
        let forward = body.range(of: "mv \"$MNT$rs_src\" \"$MNT$rs_dst\"")!
        let back = try XCTUnwrap(body.range(of: "mv \"$MNT$rs_dst\" \"$MNT$rs_src\""), "rollback mv")
        XCTAssertLessThan(forward.lowerBound, back.lowerBound)
        XCTAssertTrue(body.contains("if [ -n \"$ERR\" ] && [ -n \"$RS_DONE\" ]; then"), "rollback only after a failure with something done")
        XCTAssertTrue(body.contains("RS_ROLLED=") && body.contains("RS_ROLLFAIL="), "both outcomes reported")
        XCTAssertTrue(body.contains("break"), "stop at the first failed mv")
        let report = try XCTUnwrap(Self.functionBody("report_rename_set", in: text))
        XCTAssertTrue(report.contains("[ \"$rs_n\" -eq 3 ]"), "three verified renames or a refusal")
        XCTAssertTrue(report.contains("mixed state"), "a failed rollback says so loudly")
    }

    func testRootLiveFSModeReleasesTheVolumeBeforeTheForceSyncedWrite() throws {
        let text = try scriptText()
        let body = try XCTUnwrap(Self.functionBody("do_rootlive", in: text))
        XCTAssertTrue(body.contains("mount_sysvol ro"), "the live-volume check needs a read-only mount")
        XCTAssertFalse(body.contains("mount_sysvol rw"), "never read-write: this mode writes NVRAM, not the volume")
        XCTAssertFalse(body.contains("mv "))
        XCTAssertTrue(body.contains("[ \"$rl_dir\" = on ] && [ \"$LIVE_COMPLETE\" != true ]"), "on refuses when the live volume is sparse (job 560)")
        let umount = try XCTUnwrap(body.range(of: "umount \"$MNT\""))
        let set = try XCTUnwrap(body.range(of: "nvram -s \"$RLFS=1\""), "R61.1 / jobs 614, 624 form")
        let del = try XCTUnwrap(body.range(of: "nvram -s -d \"$RLFS\""), "force-synced delete (R59.0/R60)")
        XCTAssertLessThan(umount.lowerBound, set.lowerBound, "volume released before the NVRAM write")
        XCTAssertLessThan(umount.lowerBound, del.lowerBound)
        let readback = try XCTUnwrap(body.range(of: "read_root_live_fs"), "VALUE read-back after the write")
        XCTAssertLessThan(set.lowerBound, readback.lowerBound)
        XCTAssertLessThan(del.lowerBound, readback.lowerBound)
        XCTAssertFalse(body.contains("nvram \"$RLFS=1\""), "a plain set never reaches NOR (R59.0)")
        XCTAssertFalse(body.contains("nvram -d \"$RLFS\""), "nor a plain delete")
        let reader = try XCTUnwrap(Self.functionBody("read_root_live_fs", in: text))
        XCTAssertTrue(reader.contains("RLFS_PRESENT=true") && reader.contains("RLFS_VALUE="), "presence and value reported apart (R57.5)")
        let report = try XCTUnwrap(Self.functionBody("report_rootlive", in: text))
        XCTAssertTrue(report.contains("[ \"$RLFS_VALUE\" = 1 ]"), "on verifies the value is exactly 1")
        XCTAssertTrue(report.contains("[ \"$RLFS_PRESENT\" = false ]"), "off verifies the variable is gone")
    }
}
