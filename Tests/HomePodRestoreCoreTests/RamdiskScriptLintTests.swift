import XCTest
@testable import HomePodRestoreCore

/// The ramdisk script rules (R47.3, R56.8, R57.9) as a lint: every rule has a
/// script that trips it and one that does not, and the real overlay scripts
/// pass with zero errors.
final class RamdiskScriptLintTests: XCTestCase {

    static let header = "#!/bin/sh\nPATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin; export PATH\n"

    func rules(_ script: String) -> [String] {
        RamdiskScriptLint.lint(script, name: "hpdiag-test").map(\.rule)
    }
    func errorRules(_ script: String) -> [String] {
        RamdiskScriptLint.errors(in: script, name: "hpdiag-test").map(\.rule)
    }

    /// The overlay directory, found from this file's location in the repo.
    static var overlayBin: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // HomePodRestoreCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("scripts/ssh-ramdisk-overlay/usr/local/bin", isDirectory: true)
    }

    // MARK: The overlay itself

    /// Every hpdiag-* script the app ships passes the rules it enforces on push.
    func testEveryOverlayScriptPassesWithNoErrors() throws {
        let results = RamdiskScriptLint.lintOverlay(at: Self.overlayBin)
        try XCTSkipIf(results.isEmpty, "overlay not found at \(Self.overlayBin.path)")
        XCTAssertGreaterThanOrEqual(results.count, 10, "expected the whole hpdiag suite")
        for (name, findings) in results.sorted(by: { $0.key < $1.key }) {
            let errors = RamdiskScriptLint.errors(in: findings)
            XCTAssertTrue(errors.isEmpty, "\(name):\n" + RamdiskScriptLint.summary(errors))
        }
    }

    // MARK: Rule 1 — PATH first (R47.3)

    func testFirstCommandLineMustSetPath() {
        XCTAssertTrue(errorRules("#!/bin/sh\necho hi\n").contains("path-first"))
        XCTAssertTrue(errorRules("#!/bin/sh\n# comment\n\nnvram -p\nPATH=/usr/sbin\n").contains("path-first"))
        XCTAssertFalse(errorRules("#!/bin/sh\n# a comment first is fine\nPATH=/usr/bin:/usr/sbin:/bin:/sbin\nexport PATH\nnvram -p\n").contains("path-first"))
        XCTAssertFalse(errorRules("#!/bin/sh\nexport PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/bin:/usr/libexec\nnvram -p\n").contains("path-first"))
        XCTAssertFalse(errorRules(Self.header + "nvram -p\n").contains("path-first"))
        // Set but not exported, and without /usr/sbin: advice, not a block.
        let weak = rules("#!/bin/sh\nPATH=/usr/bin:/bin\nnvram -p\n")
        XCTAssertTrue(weak.contains("path-export"))
        XCTAssertTrue(weak.contains("path-usr-sbin"))
        XCTAssertFalse(weak.contains("path-first"))
    }

    // MARK: Rule 3 — here-documents (R56.6)

    func testHereDocumentsAreErrors() {
        XCTAssertTrue(errorRules(Self.header + "cat <<EOF > /mnt1/x\nhello\nEOF\n").contains("heredoc"))
        XCTAssertTrue(errorRules(Self.header + "sed -e 's/x/y/' <<'EOF'\nhello\nEOF\n").contains("heredoc"))
        // Not here-documents: a shift, a quoted <<, a comment.
        XCTAssertFalse(rules(Self.header + "x=$(( 1 << 4 ))\nprintf '%s\\n' \"$x\"\n").contains("heredoc"))
        XCTAssertFalse(rules(Self.header + "printf '%s' 'a << b'\n").contains("heredoc"))
        XCTAssertFalse(rules(Self.header + "printf ok # never use << here\n").contains("heredoc"))
    }

    // MARK: Rule 2 — absent tools (R56.1)

    func testCallingAnAbsentToolIsAnError() {
        for tool in RamdiskScriptLint.absentTools {
            XCTAssertTrue(errorRules(Self.header + "\(tool) -x\n").contains("absent-tool"), tool)
        }
        // In every command position the shell has.
        XCTAssertTrue(errorRules(Self.header + "x=$(printf '%s' \"$y\" | awk '{print $1}')\n").contains("absent-tool"))
        XCTAssertTrue(errorRules(Self.header + "[ -n \"$x\" ] && sort /tmp/x\n").contains("absent-tool"))
        XCTAssertTrue(errorRules(Self.header + "if true; then od -c f; fi\n").contains("absent-tool"))
        XCTAssertTrue(errorRules(Self.header + "for f in a b; do basename \"$f\"; done\n").contains("absent-tool"))
        XCTAssertTrue(errorRules(Self.header + "ls | tr a b\n").contains("absent-tool"))
        XCTAssertTrue(errorRules(Self.header + "/usr/bin/strings f\n").contains("absent-tool"))
        // Not calls: the name as an argument, in a string, in a comment, a variable.
        XCTAssertFalse(rules(Self.header + "printf '%s\\n' awk\n").contains("absent-tool"))
        XCTAssertFalse(rules(Self.header + "note \"neither hexdump nor od available\"\n").contains("absent-tool"))
        XCTAssertFalse(rules(Self.header + "# awk is absent here\nprintf ok\n").contains("absent-tool"))
        XCTAssertFalse(rules(Self.header + "sort=1\nprintf '%s' \"$sort\"\n").contains("absent-tool"))
        XCTAssertFalse(rules(Self.header + "for t in sed grep awk; do have \"$t\"; done\n").contains("absent-tool"))
        // A script that defines its own function with that name is using the function.
        XCTAssertFalse(rules(Self.header + "sort() { sed -n p; }\nprintf 'a\\nb\\n' | sort\n").contains("absent-tool"))
        // Guarded by a presence check (the overlay's tmo helper): a warning, not an error.
        let guarded = RamdiskScriptLint.lint(Self.header + "tmo() { if have timeout; then timeout 20 \"$@\"; else \"$@\"; fi; }\n", name: "t")
        XCTAssertEqual(guarded.filter { $0.rule == "absent-tool-guarded" }.count, 1)
        XCTAssertTrue(RamdiskScriptLint.errors(in: guarded).isEmpty)
    }

    func testHidingStderrOnAnUnknownToolIsAWarning() {
        let f = RamdiskScriptLint.lint(Self.header + "mystery -q 2>/dev/null | head -1\n", name: "t")
        XCTAssertTrue(f.contains { $0.rule == "hidden-stderr" && $0.severity == .warning })
        XCTAssertFalse(rules(Self.header + "ioreg -r -c IOMedia -l 2>/dev/null | head -1\n").contains("hidden-stderr"))
        XCTAssertFalse(rules(Self.header + "printf '%d' \"$v\" 2>/dev/null\n").contains("hidden-stderr"))
        XCTAssertFalse(rules(Self.header + "have() { command -v \"$1\" >/dev/null 2>&1; }\nhave x 2>/dev/null\n").contains("hidden-stderr"))
    }

    // MARK: Rule 5 — ioreg (R56.3)

    func testIoregMustBeTargeted() {
        XCTAssertTrue(errorRules(Self.header + "ioreg -l\n").contains("ioreg-l"))
        XCTAssertTrue(errorRules(Self.header + "ioreg -w 0 -l | grep x\n").contains("ioreg-l"))
        XCTAssertTrue(errorRules(Self.header + "ioreg -l -w0 | grep x\n").contains("ioreg-l"))
        XCTAssertTrue(errorRules(Self.header + "ior() { ioreg -w 0 \"$@\" 2>/dev/null; }\nior -l\n").contains("ioreg-l"))
        XCTAssertTrue(errorRules(Self.header + "ioreg | head\n").contains("ioreg-untargeted"))
        XCTAssertFalse(errorRules(Self.header + "ioreg -r -c IOMedia -l\n").contains("ioreg-l"))
        XCTAssertFalse(errorRules(Self.header + "ioreg -w 0 -r -c IOMedia -l 2>/dev/null\n").contains("ioreg-l"))
        XCTAssertFalse(errorRules(Self.header + "ior() { ioreg -w 0 \"$@\" 2>/dev/null; }\nior -p IODeviceTree -r -d 1 -n wlan -l\n").contains("ioreg-l"))
        XCTAssertFalse(errorRules(Self.header + "ior() { ioreg -w 0 \"$@\" 2>/dev/null; }\nior -r -c ASPStorage\n").contains("ioreg-untargeted"))
        XCTAssertFalse(errorRules(Self.header + "ioreg -p IODeviceTree -n options\n").contains("ioreg-untargeted"))
        XCTAssertFalse(errorRules(Self.header + "# never \"ioreg -l\"\nprintf ok\n").contains("ioreg-l"))
    }

    // MARK: Rule 6 — forbidden operations

    func testForbiddenOperationsAreErrors() {
        XCTAssertTrue(errorRules(Self.header + "mount_apfs -o ro /dev/disk1s2 /mnt2\n").contains("disk1s2"))
        XCTAssertTrue(errorRules(Self.header + "snaputil -r com.apple.os.update-x /mnt1\n").contains("snaputil-r"))
        XCTAssertTrue(errorRules(Self.header + "nvram -c\n").contains("nvram-c"))
        XCTAssertTrue(errorRules(Self.header + "dd if=/dev/disk0 bs=1m | hexdump -C | head\n").contains("dd-unbounded"))
        XCTAssertTrue(errorRules(Self.header + "dd if=/dev/rdisk0 bs=1m of=/mnt1/x\n").contains("dd-unbounded"))
        XCTAssertTrue(errorRules(Self.header + "rm -rf /\n").contains("rm-root"))
        XCTAssertTrue(errorRules(Self.header + "rm -rf /$d\n").contains("rm-root"))
        XCTAssertTrue(errorRules(Self.header + "FORMAT_NAND\n").contains("format"))
        XCTAssertTrue(errorRules(Self.header + "/usr/local/bin/NANDInfoTool -p\n").contains("nandinfotool"))
        // Allowed forms.
        XCTAssertFalse(errorRules(Self.header + "snaputil -l /mnt1\n").contains("snaputil-r"))
        XCTAssertFalse(errorRules(Self.header + "nvram -s auto-boot=false\nnvram -p\n").contains("nvram-c"))
        XCTAssertFalse(errorRules(Self.header + "dd if=/dev/rdisk0 bs=1048576 count=1 2>/dev/null | wc -c\n").contains("dd-unbounded"))
        XCTAssertFalse(errorRules(Self.header + "dd if=/dev/rdisk0s1 bs=4096 2>/dev/null | head -c 16\n").contains("dd-unbounded"))
        XCTAssertFalse(errorRules(Self.header + "rm -rf /private/var/tmp/hpdiag\n").contains("rm-root"))
        XCTAssertFalse(errorRules(Self.header + "# NANDInfoTool is not used\nprintf ok\n").contains("nandinfotool"))
    }

    // MARK: Rule 4 — bounded walks

    func testUnboundedWalksAreErrors() {
        XCTAssertTrue(errorRules(Self.header + "find /mnt1 -name '*.plist' | head\n").contains("find-unbounded"))
        XCTAssertTrue(errorRules(Self.header + "ls -lR /mnt1\n").contains("ls-recursive"))
        XCTAssertTrue(errorRules(Self.header + "ls -R /mnt1/usr | head -50\n").contains("ls-recursive"))
        XCTAssertFalse(errorRules(Self.header + "find /mnt1/usr/libexec -maxdepth 1 -type f | head -200\n").contains("find-unbounded"))
        XCTAssertFalse(errorRules(Self.header + "ls -la /dev/disk* 2>/dev/null\n").contains("ls-recursive"))
    }

    // MARK: Rule 7 — write sessions end with sync; umount (R56.0)

    func testWriteSessionsMustEndWithSyncAndUmount() {
        let bad = Self.header + "mkdir -p /mnt1\nmount_apfs /dev/disk1s1 /mnt1\nprintf 'x' > /mnt1/nf/marker\numount /mnt1\n"
        XCTAssertTrue(rules(bad).contains("write-unmount"))
        let good = Self.header + "mkdir -p /mnt1\nmount_apfs /dev/disk1s1 /mnt1\nprintf 'x' > /mnt1/nf/marker\nsync; umount /mnt1\n"
        XCTAssertFalse(rules(good).contains("write-unmount"))
        let goodLines = Self.header + "mount_apfs /dev/disk1s1 /mnt1\nprintf 'x' > /mnt1/nf/marker\nsync\numount /mnt1\nexit 0\n"
        XCTAssertFalse(rules(goodLines).contains("write-unmount"))
        // A read-only mount is not a write session.
        let ro = Self.header + "mount_apfs -o ro /dev/disk1s1 /mnt1\ncat /mnt1/x\numount /mnt1\n"
        XCTAssertFalse(rules(ro).contains("write-unmount"))
        // Every mount gets an umount.
        XCTAssertTrue(rules(Self.header + "mount_apfs -o ro /dev/disk1s1 /mnt1\ncat /mnt1/x\n").contains("mount-balance"))
        XCTAssertFalse(rules(Self.header + "m=$(mount 2>/dev/null | grep ' on / ')\n").contains("mount-balance"))
        // Warnings never count as errors.
        XCTAssertTrue(RamdiskScriptLint.errors(in: bad, name: "t").isEmpty)
    }

    // MARK: Enforced in the push path

    static let good = DiagScript(name: "hpdiag-good", text: header + "printf '%s\\n' ok\n")
    static let bad = DiagScript(name: "hpdiag-bad", text: "#!/bin/sh\nawk 'BEGIN{print 1}'\nioreg -l\n")

    func testAScriptWithErrorsIsNotPushedAndTheRestAre() async {
        let pod = ScriptPushTests.FakePod(directory: "/private/var/tmp/hpdiag")
        let lines = DiagParserTests.Collector<String>()
        let result = await FullDiagnosticsController.pushDiagnosticScripts([Self.bad, Self.good], via: pod, lintBeforePush: true) { lines.add($0) }
        XCTAssertEqual(result, .rejected(pushed: ["hpdiag-good"], rejected: ["hpdiag-bad"]))
        XCTAssertEqual(pod.files["/private/var/tmp/hpdiag/hpdiag-good"], Self.good.content)
        XCTAssertNil(pod.files["/private/var/tmp/hpdiag/hpdiag-bad"])
        XCTAssertTrue(lines.all.contains { $0.contains("not pushing hpdiag-bad") })
        XCTAssertTrue(lines.all.contains { $0.contains("[absent-tool]") && $0.contains("awk") })
        XCTAssertTrue(lines.all.contains { $0.contains("[path-first]") })
        XCTAssertTrue(lines.all.contains { $0.contains("[ioreg-l]") })
        // A second run on the same boot still reports the rejection.
        let again = await FullDiagnosticsController.pushDiagnosticScripts([Self.bad, Self.good], via: pod, lintBeforePush: true)
        XCTAssertEqual(again, .rejected(pushed: ["hpdiag-good"], rejected: ["hpdiag-bad"]))
    }

    func testWhenEveryScriptFailsNothingTouchesThePod() async {
        let pod = ScriptPushTests.FakePod(directory: "/private/var/tmp/hpdiag")
        let result = await FullDiagnosticsController.pushDiagnosticScripts([Self.bad], via: pod, lintBeforePush: true)
        guard case .failed(let pushed, let message) = result else { return XCTFail("expected a failure, got \(result)") }
        XCTAssertTrue(pushed.isEmpty)
        XCTAssertTrue(message.contains("ramdisk script rules"))
        XCTAssertTrue(message.contains("hpdiag-bad"))
        XCTAssertEqual(pod.commands.count, 0, "a rejected set must not even run the check command")
    }

    func testWithoutTheFlagThePushIsUnchanged() async {
        let pod = ScriptPushTests.FakePod(directory: "/private/var/tmp/hpdiag")
        let result = await FullDiagnosticsController.pushDiagnosticScripts([Self.bad, Self.good], via: pod, lintBeforePush: false)
        XCTAssertEqual(result, .pushed(["hpdiag-bad", "hpdiag-good"]))
    }

    // MARK: Plumbing

    func testMaskKeepsLineStructureAndBlanksQuotesAndComments() {
        let script = "a='x\ny' # c\nb=\"q'r\" ; printf '%s' \"$b\" # tail\n"
        let masked = RamdiskScriptLint.mask(script)
        XCTAssertEqual(masked.count, script.count)
        XCTAssertEqual(masked.components(separatedBy: "\n").count, script.components(separatedBy: "\n").count)
        XCTAssertFalse(masked.contains("'"))
        XCTAssertFalse(masked.contains("tail"))
        XCTAssertFalse(masked.contains(" c"))
        XCTAssertTrue(masked.contains("b=\"q r\""))
    }

    func testCommandWordsAreFoundInEveryPosition() {
        let line = "x=$(printf '%s' \"$y\" | sed -n p); [ -n \"$x\" ] && od -c f || { tr a b; }; if have z; then timeout 1 q; fi"
        let words = RamdiskScriptLint.commandsIn(RamdiskScriptLint.mask(line)).map(\.word)
        XCTAssertEqual(words, ["printf", "sed", "[", "od", "tr", "have", "timeout"])
        let pattern = "  0*|*[!0-9]*) jstr \"$1\" ;;"
        XCTAssertEqual(RamdiskScriptLint.commandsIn(RamdiskScriptLint.mask(pattern)).map(\.word), ["jstr"])
        let args = RamdiskScriptLint.commandsIn("dd if=/dev/rdisk0 bs=1048576 count=1 2>/dev/null").first
        XCTAssertEqual(args?.args, ["if=/dev/rdisk0", "bs=1048576", "count=1", "2>/dev/null"])
        XCTAssertEqual(args?.hidesStderr, true)
    }

    func testFindingDescriptionNamesRuleAndLine() {
        let f = RamdiskScriptLint.lint("#!/bin/sh\necho hi\n", name: "hpdiag-x")
        XCTAssertEqual(f.first?.line, 2)
        XCTAssertEqual(f.first?.text, "echo hi")
        XCTAssertTrue(f.first?.description.hasPrefix("error [path-first] line 2:") == true)
    }
}

extension RamdiskScriptLintTests {
    /// `mount -uw /` is the ramdisk's RAM root (DiagCommands.scriptCheck does
    /// it to find a writable push directory) — not a NAND write session.
    func testRemountingTheRamRootIsNotAWriteSession() {
        XCTAssertFalse(rules(Self.header + "mkdir -p /private/var/tmp/x 2>/dev/null || { mount -uw / >/dev/null 2>&1; mkdir -p /private/var/tmp/x; }\n").contains("write-unmount"))
        XCTAssertTrue(rules(Self.header + "mount -uw /mnt1\nprintf x > /mnt1/y\numount /mnt1\n").contains("write-unmount"))
    }
}
