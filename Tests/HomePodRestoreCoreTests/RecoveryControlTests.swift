import XCTest
@testable import HomePodRestoreCore

/// Recovery parking and the hands-free exits: the irecovery -q parser, the
/// NVRAM value check (R57.5) and the exact step order of each plan (job 514;
/// job 451's "no send before gaster reset"). No hardware.
final class RecoveryControlTests: XCTestCase {

    // MARK: irecovery -q

    /// The `state` readout of job 514 at 16:39:59 (pod in recovery after iBEC;
    /// ECID and nonce are made up here).
    static let recoveryOutput = """
    CPID: 0x7000
    CPRV: 0x11
    BDID: 0x38
    ECID: 0x0000111122223333
    CPFM: 0x03
    SCEP: 0x01
    IBFL: 0x1c
    SRTG: N/A
    SRNM: N/A
    IMEI: N/A
    NONC: df5c1751fa0a2819c10376255dc90b16976bcd97
    SNON: N/A
    MODE: Recovery
    MODEL: b238aap

    """

    /// The boot ROM's DFU, before and after gaster pwn.
    static let romDFUOutput = """
    CPID: 0x7000
    CPRV: 0x11
    BDID: 0x38
    ECID: 0x0000111122223333
    CPFM: 0x03
    SCEP: 0x01
    IBFL: 0x1c
    SRTG: iBoot-1704.10
    SRNM: N/A
    MODE: DFU
    """
    static let pwnedOutput = romDFUOutput + "\nPWND: checkm8\n"

    /// A boot loader's DFU: same product id, no SRTG (gaster hangs here).
    static let softDFUOutput = """
    CPID: 0x7000
    CPRV: 0x11
    BDID: 0x38
    ECID: 0x0000111122223333
    SDOM: 0x01
    IBFL: 0x1d
    SRTG: N/A
    MODE: DFU
    """

    func testParsesRecoveryMode() {
        let s = IRecoveryState.parse(Self.recoveryOutput)
        XCTAssertEqual(s.mode, .recovery)
        XCTAssertEqual(s.cpid, 0x7000)
        XCTAssertEqual(s.ecid, 0x0000111122223333)
        XCTAssertEqual(s.ibfl, 0x1c)
        XCTAssertNil(s.srtg, "N/A is absent, not a value")
        XCTAssertFalse(s.isBootROM)
        XCTAssertFalse(s.isPwned)
        XCTAssertEqual(s.nonce, "df5c1751fa0a2819c10376255dc90b16976bcd97")
        XCTAssertEqual(s.fields["MODEL"], "b238aap")
        XCTAssertNil(s.fields["SNON"])
        XCTAssertTrue(s.summary.hasPrefix("recovery mode"))
        XCTAssertTrue(s.summary.contains("…223333"))
    }

    func testTellsBootROMDFUFromABootLoadersDFU() {
        let rom = IRecoveryState.parse(Self.romDFUOutput)
        XCTAssertEqual(rom.mode, .dfu)
        XCTAssertTrue(rom.isBootROM)
        XCTAssertEqual(rom.srtg, "iBoot-1704.10")
        XCTAssertFalse(rom.isPwned)
        let pwned = IRecoveryState.parse(Self.pwnedOutput)
        XCTAssertTrue(pwned.isPwned)
        XCTAssertEqual(pwned.pwnd, "checkm8")
        XCTAssertTrue(pwned.summary.contains("pwned"))
        let soft = IRecoveryState.parse(Self.softDFUOutput)
        XCTAssertEqual(soft.mode, .dfu)
        XCTAssertFalse(soft.isBootROM)
        XCTAssertTrue(soft.summary.contains("boot loader"))
        // Brackets around a value (older irecovery prints `PWND: [checkm8]`).
        XCTAssertEqual(IRecoveryState.parse(Self.romDFUOutput + "\nPWND: [checkm8]\n").pwnd, "checkm8")
    }

    func testNoDeviceIsModeNone() {
        XCTAssertEqual(IRecoveryState.parse("ERROR: Unable to connect to device.\n", exitCode: 255).mode, .none)
        XCTAssertEqual(IRecoveryState.parse("", exitCode: 0).mode, .none)
        XCTAssertEqual(IRecoveryState.parse(Self.recoveryOutput, exitCode: 1).mode, .none, "a failed query is no device, whatever it printed")
        XCTAssertEqual(IRecoveryState.parse("MODE: WTF\n").mode, .other)
        XCTAssertEqual(IRecoveryState.parse("MODE: WTF\n").modeText, "WTF")
        XCTAssertEqual(IRecoveryState.none.summary, "no device")
    }

    // MARK: NVRAM value check (R57.5)

    func testNvramValueIsTestedNotJustTheName() {
        XCTAssertEqual(RecoveryControl.nvramValue(in: "auto-boot\tfalse\n", name: "auto-boot"), "false")
        XCTAssertTrue(RecoveryControl.nvramHasValue("auto-boot\tfalse\n", name: "auto-boot", expected: "false"))
        // The name alone, with an empty value, is NOT "set to false" (job 539's trap).
        XCTAssertEqual(RecoveryControl.nvramValue(in: "auto-boot\t\n", name: "auto-boot"), "")
        XCTAssertFalse(RecoveryControl.nvramHasValue("auto-boot\t\n", name: "auto-boot", expected: "false"))
        XCTAssertFalse(RecoveryControl.nvramHasValue("auto-boot\n", name: "auto-boot", expected: "false"))
        // Missing, the other value, a look-alike name, an error line.
        XCTAssertNil(RecoveryControl.nvramValue(in: "boot-args\t\n", name: "auto-boot"))
        XCTAssertFalse(RecoveryControl.nvramHasValue("auto-boot\ttrue\n", name: "auto-boot", expected: "false"))
        XCTAssertNil(RecoveryControl.nvramValue(in: "auto-boot-x\tfalse\n", name: "auto-boot"))
        XCTAssertNil(RecoveryControl.nvramValue(in: "nvram: Error getting variable - 'auto-boot': (iokit/common) data was not found\n", name: "auto-boot"))
        // SSH noise before the line, CRLF, a space instead of a tab.
        XCTAssertEqual(RecoveryControl.nvramValue(in: "Warning: Permanently added\r\nauto-boot false\r\n", name: "auto-boot"), "false")
    }

    func testNvramCommandsUseForceSyncAndNeverClear() {
        let set = RecoveryControl.nvramSetCommand("auto-boot", "false")
        XCTAssertTrue(set.hasSuffix("nvram -s auto-boot=false"))
        XCTAssertTrue(set.hasPrefix("PATH="))
        XCTAssertTrue(set.contains("/usr/sbin"), "nvram lives in /usr/sbin, which the ramdisk's default PATH lacks (R47.3)")
        XCTAssertFalse(set.contains("nvram -c"))
        XCTAssertFalse(RecoveryControl.rebootCommand.contains("nvram -c"))
        XCTAssertTrue(RecoveryControl.nvramReadCommand("auto-boot").hasSuffix("nvram auto-boot 2>&1"))
        XCTAssertTrue(RecoveryControl.rebootCommand.contains("reboot"))
        // The pod-side lines pass the ramdisk script rules too.
        for command in [set, RecoveryControl.nvramReadCommand("auto-boot"), RecoveryControl.rebootCommand] {
            let errors = RamdiskScriptLint.errors(in: "#!/bin/sh\n" + command + "\n", name: "recovery")
            XCTAssertTrue(errors.isEmpty, RamdiskScriptLint.summary(errors))
        }
    }

    // MARK: Plans

    func testHandsFreeRebootPlanIsJob514InOrderWithNoSendBeforeReset() {
        let iBSS = URL(fileURLWithPath: "/x/sshramdisk/iBSS.img4")
        let iBEC = URL(fileURLWithPath: "/x/sshramdisk/iBEC.img4")
        let plan = RecoveryControl.handsFreeRebootPlan(iBSS: iBSS, iBEC: iBEC)
        XCTAssertEqual(plan.map(\.kind), [
            .gaster(["pwn"]),
            .gaster(["reset"]),
            .irecovery(["-f", "/x/sshramdisk/iBSS.img4"]),
            .irecovery(["-f", "/x/sshramdisk/iBEC.img4"]),
            .expect(.recovery),
            .irecovery(["-c", "reboot"]),
        ])
        // Job 451: a send after pwn without gaster reset is silently ignored.
        let firstSend = plan.firstIndex { if case .irecovery(let a) = $0.kind { return a.first == "-f" } else { return false } }!
        let reset = plan.firstIndex { $0.kind == .gaster(["reset"]) }!
        let pwn = plan.firstIndex { $0.kind == .gaster(["pwn"]) }!
        XCTAssertLessThan(pwn, reset)
        XCTAssertLessThan(reset, firstSend)
        // The pauses job 514 used: 2 s after reset, 3 s after iBSS, 5 s after iBEC.
        XCTAssertEqual(plan[1].pauseAfterSeconds, 2)
        XCTAssertEqual(plan[2].pauseAfterSeconds, 3)
        XCTAssertEqual(plan[3].pauseAfterSeconds, 5)
        // pwn must succeed; reset and reboot make the device go away.
        XCTAssertFalse(plan[0].tolerateFailure)
        XCTAssertTrue(plan[1].tolerateFailure)
        XCTAssertTrue(plan[5].tolerateFailure)
        // Nothing in the plan boots a ramdisk or sends a kernel: it only gets
        // the pod to iBoot and tells iBoot to reboot.
        for step in plan {
            if case .irecovery(let a) = step.kind {
                XCTAssertFalse(a.contains("bootx"))
                XCTAssertFalse(a.contains { $0.contains("kernelcache") || $0.contains("ramdisk.img4") })
            }
        }
    }

    func testLeaveRecoveryPlanIsSetenvSaveenvReset() {
        XCTAssertEqual(RecoveryControl.leaveRecoveryPlan.map(\.kind), [
            .irecovery(["-c", "setenv auto-boot true"]),
            .irecovery(["-c", "saveenv"]),
            .irecovery(["-c", "reset"]),
        ])
        XCTAssertTrue(RecoveryControl.leaveRecoveryPlan.last?.tolerateFailure == true)
        XCTAssertFalse(RecoveryControl.leaveRecoveryPlan[0].tolerateFailure)
        XCTAssertFalse(RecoveryControl.leaveRecoveryPlan[1].tolerateFailure)
    }

    // MARK: Facts for the app layer

    func testAudioOSIsRecognisedByProductIDAndUDIDSerial() {
        XCTAssertEqual(RecoveryControl.audioOSProductIDs, [0x12AC, 0x12B0])
        XCTAssertTrue(RecoveryControl.isAudioOSSerial("0123456789abcdef0123456789abcdef01234567"))
        XCTAssertFalse(RecoveryControl.isAudioOSSerial("ramdisk tool Aug 14 2022 12:00:00"))
        XCTAssertFalse(RecoveryControl.isAudioOSSerial(""))
    }

    func testNotesSayRightSideUpAndDFUFirst() {
        XCTAssertTrue(RecoveryControl.orientationNote.contains("RIGHT-SIDE UP"))
        XCTAssertTrue(RecoveryControl.orientationNote.lowercased().contains("upside down"))
        XCTAssertTrue(RecoveryControl.parkNote.contains("job 513"))
        XCTAssertTrue(RecoveryControl.parkNote.contains("DFU"))
        XCTAssertTrue(RecoveryControl.parkNote.lowercased().contains("inferred"))
    }

    // MARK: setNVRAM against a fake shell

    final class FakeShell: RamdiskShell, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        var readback: String
        init(readback: String) { self.readback = readback }
        var commands: [String] { lock.lock(); defer { lock.unlock() }; return log }
        func run(_ command: String) async throws -> String {
            lock.lock(); log.append(command); lock.unlock()
            if command.hasSuffix("nvram auto-boot 2>&1") { return readback }
            return ""
        }
        func dumpBinary(_ command: String) async throws -> Data { Data() }
    }

    static let control = RecoveryControl(config: .init(gaster: URL(fileURLWithPath: "/nonexistent/gaster"),
                                                       irecovery: URL(fileURLWithPath: "/nonexistent/irecovery")))

    func testParkWritesWithForceSyncVerifiesByValueThenReboots() async throws {
        let shell = FakeShell(readback: "auto-boot\tfalse\n")
        let lines = DiagParserTests.Collector<String>()
        try await Self.control.parkInRecovery(shell: shell) { lines.add($0) }
        XCTAssertEqual(shell.commands.count, 3)
        XCTAssertTrue(shell.commands[0].hasSuffix("nvram -s auto-boot=false"))
        XCTAssertTrue(shell.commands[1].hasSuffix("nvram auto-boot 2>&1"))
        XCTAssertEqual(shell.commands[2], RecoveryControl.rebootCommand)
        XCTAssertTrue(lines.all.contains { $0.contains("[I]") && $0.contains("513") })
    }

    func testParkRefusesToRebootWhenTheValueDidNotTake() async {
        for readback in ["auto-boot\t\n", "auto-boot\ttrue\n", "", "nvram: Error getting variable - 'auto-boot': data was not found\n"] {
            let shell = FakeShell(readback: readback)
            do {
                try await Self.control.parkInRecovery(shell: shell)
                XCTFail("should have refused on \(readback.debugDescription)")
            } catch let error as RecoveryControlError {
                guard case .nvramNotSet(let name, let expected, _) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(name, "auto-boot")
                XCTAssertEqual(expected, "false")
                XCTAssertEqual(shell.commands.count, 2, "no reboot after a failed value check")
                XCTAssertFalse(shell.commands.contains(RecoveryControl.rebootCommand))
            } catch {
                XCTFail("unexpected \(error)")
            }
        }
    }

    func testUnparkSetsTrueAndDoesNotReboot() async throws {
        let shell = FakeShell(readback: "auto-boot\ttrue\n")
        try await Self.control.unparkFromRamdisk(shell: shell)
        XCTAssertEqual(shell.commands.count, 2)
        XCTAssertTrue(shell.commands[0].hasSuffix("nvram -s auto-boot=true"))
        XCTAssertFalse(shell.commands.contains(RecoveryControl.rebootCommand))
    }

    func testHandsFreeRebootNeedsTheBootFilesBeforeTouchingUSB() async {
        do {
            try await Self.control.rebootFromDFUHandsFree()
            XCTFail("no layout should be refused")
        } catch let error as RecoveryControlError {
            XCTAssertEqual(error, .noRamdiskLayout)
        } catch { XCTFail("unexpected \(error)") }

        let layout = SSHRDLayout(root: URL(fileURLWithPath: "/nonexistent/SSHRD_Script"))
        let withLayout = RecoveryControl(config: .init(gaster: Self.control.config.gaster, irecovery: Self.control.config.irecovery, layout: layout))
        do {
            try await withLayout.rebootFromDFUHandsFree()
            XCTFail("missing iBSS should be refused")
        } catch let error as RecoveryControlError {
            guard case .missingBootFile(let path) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(path.hasSuffix("sshramdisk/iBSS.img4"))
        } catch { XCTFail("unexpected \(error)") }
    }

    func testErrorsSayWhatToDo() {
        XCTAssertTrue(RecoveryControlError.notInBootROMDFU("DFU (a boot loader's, no SRTG)").localizedDescription.contains("upside down"))
        XCTAssertTrue(RecoveryControlError.stillInRecovery(30).localizedDescription.contains("auto-boot=false"))
        XCTAssertTrue(RecoveryControlError.nvramNotSet(name: "auto-boot", expected: "false", got: "").localizedDescription.contains("NOT rebooted"))
    }
}
