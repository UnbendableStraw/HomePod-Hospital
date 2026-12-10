import XCTest
@testable import HomePodRestoreCore

/// The device-log parser, highlighter and filters.
///
/// The sample lines are written here by hand in the two shapes a HomePod's log
/// really arrives in (`pymobiledevice3 syslog live`, and `log show --style
/// compact` over a .logarchive). No captured log is copied into the repo: real
/// captures carry the unit's identifiers.
final class DeviceLogTests: XCTestCase {

    private func entries(_ lines: [String]) -> [DeviceLogEntry] {
        var parser = DeviceLogParser()
        var out: [DeviceLogEntry] = []
        for line in lines {
            if let e = parser.consume(line) { out.append(e) }
        }
        if let last = parser.flush() { out.append(last) }
        return out
    }

    // MARK: Parsing

    func testParsesLiveLine() throws {
        let got = entries([
            "2026-01-02 03:04:05.678901 SoundBoard{CoreBrightness}[68] <DEBUG>: Setting BL nits value to 192.78",
        ])
        XCTAssertEqual(got.count, 1)
        let e = try XCTUnwrap(got.first)
        XCTAssertEqual(e.process, "SoundBoard")
        XCTAssertEqual(e.image, "CoreBrightness")
        XCTAssertEqual(e.pid, "68")
        XCTAssertEqual(e.level, .debug)
        XCTAssertEqual(e.message, "Setting BL nits value to 192.78")
        XCTAssertNotNil(e.timestamp)
    }

    func testParsesLiveLineWithLabelInMessage() throws {
        let e = try XCTUnwrap(entries([
            "2026-01-02 03:04:05.678901 homed{HomeKitBackingStore}[31] <ERROR>: "
            + "[com.apple.homekit.camera.clips] Manatee is not currently available",
        ]).first)
        XCTAssertEqual(e.subsystem, "com.apple.homekit.camera.clips")
        XCTAssertEqual(e.level, .error)
        XCTAssertEqual(e.message, "Manatee is not currently available")
    }

    /// pymobiledevice3 prints `<private>` when the level itself is redacted.
    func testUnknownLevelDoesNotLoseTheLine() throws {
        let e = try XCTUnwrap(entries([
            "2026-01-02 03:04:05.678901 cloudd{CloudKitDaemon}[40] <private>: something",
        ]).first)
        XCTAssertEqual(e.level, .unknown)
        XCTAssertEqual(e.message, "something")
    }

    func testParsesCompactKernelLineWithLibrary() throws {
        let e = try XCTUnwrap(entries([
            "2026-01-02 03:04:05.678 Df kernel[0:1a6] (apfs) apfs_module_start:1689: load: com.apple.filesystems.apfs",
        ]).first)
        XCTAssertEqual(e.process, "kernel")
        XCTAssertEqual(e.image, "apfs")
        XCTAssertEqual(e.pid, "0")
        XCTAssertEqual(e.level, .notice)
        XCTAssertTrue(e.message.hasPrefix("apfs_module_start:1689"))
    }

    func testParsesCompactLineWithSubsystemAndCategory() throws {
        let e = try XCTUnwrap(entries([
            "2026-01-02 03:04:05.490 I  softwareupdated[42:2ab] [com.apple.MobileSoftwareUpdate:Info] "
            + "0115e040 : MSU running in normal env",
        ]).first)
        XCTAssertEqual(e.process, "softwareupdated")
        XCTAssertEqual(e.subsystem, "com.apple.MobileSoftwareUpdate")
        XCTAssertEqual(e.category, "Info")
        XCTAssertEqual(e.level, .info)
    }

    /// libimobiledevice's idevicesyslog (the R46.4 fallback) prints the
    /// syslog_relay header: a 16-character stamp with no year, the process
    /// with its library in parentheses, and `<Notice>`-style levels.
    func testParsesIdevicesyslogLine() throws {
        let got = entries([
            "Nov 27 01:03:46 SoundBoard(CoreBrightness)[68] <Notice>: Min scaler: 1.0",
            "Nov  7 01:03:47 kernel[0] <Error>: AMFI: code signature validation failed.",
            "Nov 27 01:03:48 homed[31] <Warning>: [com.apple.homekit:Default] no network",
        ])
        XCTAssertEqual(got.count, 3)
        XCTAssertEqual(got[0].process, "SoundBoard")
        XCTAssertEqual(got[0].image, "CoreBrightness")
        XCTAssertEqual(got[0].pid, "68")
        XCTAssertEqual(got[0].level, .notice)
        XCTAssertEqual(got[0].message, "Min scaler: 1.0")
        let stamp = try XCTUnwrap(got[0].timestamp)
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute, .second], from: stamp)
        XCTAssertEqual([parts.month, parts.day, parts.hour, parts.minute, parts.second], [11, 27, 1, 3, 46])
        XCTAssertEqual(got[0].clock, "01:03:46.000")
        // Space-padded day, kernel with no library, error level.
        XCTAssertEqual(Calendar.current.component(.day, from: try XCTUnwrap(got[1].timestamp)), 7)
        XCTAssertEqual(got[1].process, "kernel")
        XCTAssertEqual(got[1].image, "")
        XCTAssertEqual(got[1].level, .error)
        XCTAssertTrue(got[1].marks.contains(.codeSigning))
        // The label in the message is lifted, as for the pymobiledevice3 shape.
        XCTAssertEqual(got[2].level, .error)
        XCTAssertEqual(got[2].subsystem, "com.apple.homekit")
        XCTAssertEqual(got[2].message, "no network")
    }

    func testIdevicesyslogContinuationLinesStayAttached() {
        let got = entries([
            "Nov 27 01:03:46 kernel[0] <Notice>: memory map:",
            "\tAMCC phys addr: 0x200000000",
            "Nov 27 01:03:47 kernel[0] <Notice>: next",
        ])
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got[0].lineCount, 2)
    }

    func testParsesCompactLineWithNoProcess() throws {
        let e = try XCTUnwrap(entries([
            "2026-01-02 03:04:05.760 Ts [0:0] === system boot: 00000000-0000-0000-0000-000000000000",
        ]).first)
        XCTAssertEqual(e.process, "")
        XCTAssertEqual(e.level, .activity)
        XCTAssertTrue(e.marks.contains(.bootTask))
    }

    // MARK: Multi-line messages

    func testContinuationLinesStayWithTheirEntry() {
        let got = entries([
            "2026-01-02 03:04:05.678 Df kernel[0:1a6] (AppleARMPlatform) memory map:",
            "\t\t\tAMCC virt addr: <private>, AMCC phys addr: 0x200000000",
            "\t\t\tCP virt addr: <private>, CP phys addr: 0x200d10000",
            "2026-01-02 03:04:06.000 Df kernel[0:1a6] (apfs) next line",
        ])
        XCTAssertEqual(got.count, 2)
        XCTAssertEqual(got[0].continuation.count, 2)
        XCTAssertEqual(got[0].lineCount, 3)
        XCTAssertTrue(got[0].body.contains("AMCC phys addr"))
        XCTAssertEqual(got[1].continuation.count, 0)
    }

    func testUnparseableLineOnItsOwnIsStillDelivered() {
        let got = entries(["this is not a log line at all"])
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].message, "this is not a log line at all")
        XCTAssertNil(got[0].timestamp)
    }

    func testLogShowHeaderIsSkipped() {
        let got = entries(["Timestamp               Ty Process[PID:TID]"])
        XCTAssertTrue(got.isEmpty)
    }

    // MARK: Highlighting

    func testHighlightsWhatMatters() throws {
        let got = entries([
            "2026-01-02 03:04:05.000 Df kernel[0:10b8] (AppleMobileFileIntegrity) AMFI: Successfully loaded a new image4 v1 trust cache",
            "2026-01-02 03:04:06.000 E  kernel[0:22a] (Sandbox) Sandbox: mediaserverd(27) deny(1) mach-lookup com.apple.example",
            "2026-01-02 03:04:07.000 Df DumpPanic[37:2b3] Matched registered panic device: <private>",
            "2026-01-02 03:04:08.000 I  softwareupdated[42:2ab] [com.apple.MobileSoftwareUpdate:Info] reverting system volume to snapshot",
            "2026-01-02 03:04:09.000123 SoundBoard{MiniDisplay}[68] <DEBUG>: -[MDFrame setElementAtIndex:red:green:blue:] 3 0.0 0.0 0.0",
        ])
        XCTAssertEqual(got.count, 5)
        XCTAssertTrue(got[0].marks.contains(.codeSigning))
        XCTAssertTrue(got[1].marks.contains(.codeSigning))
        XCTAssertTrue(got[1].marks.contains(.error))
        XCTAssertTrue(got[2].marks.contains(.panic))
        XCTAssertTrue(got[3].marks.contains(.apfs))
        XCTAssertTrue(got[3].marks.contains(.softwareUpdate))
        XCTAssertTrue(got[4].marks.isEmpty, "display spam should not be highlighted")
    }

    /// The marks the Nov 23–27 research added: sandbox denial (R48), the setup
    /// teardown loop (04:10), obliteration (R46.0) and the build-identity
    /// alarm (R57.6). Each one on a real line shape, and not on a quiet line.
    func testResearchMarks() throws {
        let got = entries([
            "2026-01-02 03:04:05.000 E  kernel[0:22a] (Sandbox) Sandbox: launchd(1) deny(1) process-exec-interpreter /usr/sbin/nvram",
            "2026-01-02 03:04:06.000123 SoundBoard{SetupAssistantSB}[66] <NOTICE>: -[SASBTouchRemoteSetupManager disassociateNetworkAndSignoutOfAllAccountsWithCompletion:]: Signing out of iCloud",
            "2026-01-02 03:04:07.000123 SoundBoard{SetupAssistantSB}[66] <ERROR>: Error Signing out of iTunes Account [Error Domain=com.apple.AppleID.Error Code=-1001]",
            "2026-01-02 03:04:08.000 Df mobile_obliterator[52:1a] OblitType: ObliterateDataPartition. Reason: Device was left in a partially-setup state",
            "2026-01-02 03:04:09.000 Df launchd[1:1] finish-obliteration: optional boot task not present",
            "2026-01-02 03:04:10.000 Df kernel[0:1a6] /usr/sbin/racoon (built for tvOS 27.2 which is newer than running OS)",
            "2026-01-02 03:04:11.000123 SoundBoard{CoreBrightness}[68] <DEBUG>: Setting BL nits value to 192.78",
        ])
        XCTAssertEqual(got.count, 7)
        XCTAssertTrue(got[0].marks.contains(.sandbox))
        XCTAssertTrue(got[0].marks.contains(.codeSigning), "a denial still counts as the enforcement family")
        XCTAssertTrue(got[1].marks.contains(.setup))
        XCTAssertTrue(got[2].marks.contains(.setup))
        XCTAssertTrue(got[3].marks.contains(.obliteration))
        XCTAssertTrue(got[3].marks.contains(.setup), "partially-setup is the loop's reason")
        XCTAssertTrue(got[4].marks.contains(.bootTask))
        XCTAssertTrue(got[4].marks.contains(.obliteration))
        XCTAssertTrue(got[5].marks.contains(.buildIdentity))
        XCTAssertTrue(got[6].marks.isEmpty)
        XCTAssertTrue(got[0].marks.labels.contains("SANDBOX"))
        XCTAssertTrue(got[5].marks.labels.contains("BUILD"))
    }

    /// Every bit has a label, so a mark can never show up as nothing.
    func testEveryMarkHasALabel() {
        let labelled = DeviceLogMark.all.reduce(DeviceLogMark()) { $0.union($1.mark) }
        for mark in [DeviceLogMark.panic, .abort, .codeSigning, .bootTask, .apfs, .softwareUpdate,
                     .error, .fault, .sandbox, .setup, .obliteration, .buildIdentity] {
            XCTAssertTrue(labelled.contains(mark), "\(mark.rawValue) has no label")
        }
        XCTAssertEqual(Set(DeviceLogMark.all.map(\.label)).count, DeviceLogMark.all.count, "labels are unique")
    }

    /// "msu" and "asr" are short: they must not fire inside a longer word.
    func testShortNeedlesRespectWordBoundaries() {
        XCTAssertTrue(DeviceLogMarker.containsWord("0115e040 : msu running", "msu"))
        XCTAssertFalse(DeviceLogMarker.containsWord("samsung msux thing", "msu"))
        XCTAssertFalse(DeviceLogMarker.containsWord("laser pointer", "asr"))
    }

    // MARK: Filters

    private func sample() -> [DeviceLogEntry] {
        entries([
            "2026-01-02 03:04:05.000123 SoundBoard{MiniDisplay}[68] <DEBUG>: -[MDFrame setElementAtIndex:red:green:blue:] 1",
            "2026-01-02 03:04:06.000 Df kernel[0:1a6] (apfs) apfs_module_start:1689: load",
            "2026-01-02 03:04:07.000 E  kernel[0:22a] (Sandbox) Sandbox: mediaserverd(27) deny(1) mach-lookup",
            "2026-01-02 03:04:08.000 Df identityservicesd[30:2a] (IDS) sending message",
        ])
    }

    func testIncludeAndExcludeRules() {
        let all = sample()
        let onlyKernel = DeviceLogFilter(include: [DeviceLogRule(.process, "^kernel$")], strict: true)
        XCTAssertEqual(all.filter(onlyKernel.shows).count, 2)

        let noDisplay = DeviceLogFilter(exclude: [DeviceLogRule(.image, "^MiniDisplay$")])
        XCTAssertEqual(all.filter(noDisplay.shows).count, 3)

        let byLibrary = DeviceLogFilter(include: [DeviceLogRule(.subsystem, "^apfs$")], strict: true)
        XCTAssertEqual(all.filter(byLibrary.shows).count, 1, "a subsystem rule also matches the library")
    }

    func testSearchIsASubstringOverEveryField() {
        let all = sample()
        XCTAssertEqual(all.filter(DeviceLogFilter(search: "mediaserverd").shows).count, 1)
        XCTAssertEqual(all.filter(DeviceLogFilter(search: "IDENTITYSERVICESD").shows).count, 1)
    }

    /// The point of the whole design: an exclude rule cannot hide a line that
    /// matters, unless the tech explicitly asks for strict filtering.
    func testHighlightedLinesSurviveAnExcludeRule() {
        let all = sample()
        let hideKernel = DeviceLogFilter(exclude: [DeviceLogRule(.process, "^kernel$")])
        let kept = all.filter(hideKernel.shows)
        XCTAssertTrue(kept.contains { $0.marks.contains(.codeSigning) },
                      "the sandbox denial has to survive")
        // Both kernel lines are highlighted (one sandbox denial, one apfs load),
        // so both are rescued; only the two unremarkable lines stay as they were.
        XCTAssertEqual(kept.count, 4)

        let strict = DeviceLogFilter(exclude: [DeviceLogRule(.process, "^kernel$")], strict: true)
        XCTAssertEqual(all.filter(strict.shows).count, 2)
    }

    func testVerdictSaysWhyALineWasHidden() throws {
        let all = sample()
        let filter = DeviceLogFilter(exclude: [DeviceLogRule(.image, "^MiniDisplay$")])
        let verdict = filter.verdict(for: all[0])
        guard case .hidden(let reason) = verdict else { return XCTFail("expected it to be hidden") }
        XCTAssertTrue(reason.contains("MiniDisplay"), reason)
    }

    func testMinLevelHidesChatterButNotHighlights() {
        let all = sample()
        let strict = DeviceLogFilter(minLevel: .error, strict: true)
        XCTAssertEqual(all.filter(strict.shows).count, 1)
        // Not strict: the apfs line is highlighted, so a level floor keeps it.
        let lenient = DeviceLogFilter(minLevel: .error)
        XCTAssertEqual(all.filter(lenient.shows).count, 2)
    }

    func testBrokenPatternMatchesNothingAndIsReported() {
        let filter = DeviceLogFilter(include: [DeviceLogRule(.message, "unclosed (group")])
        XCTAssertEqual(filter.brokenPatterns, ["unclosed (group"])
        XCTAssertTrue(sample().filter({ filter.shows($0) && $0.marks.isEmpty }).isEmpty)
    }

    // MARK: Profiles

    func testBuiltInProfilesAreUsable() throws {
        let quiet = try XCTUnwrap(DeviceLogProfiles.builtIn.first { $0.name == "quiet" })
        XCTAssertTrue(quiet.isBuiltIn)
        let filter = DeviceLogProfiles.filter(profiles: [quiet])
        let all = sample()
        XCTAssertFalse(filter.shows(all[0]), "quiet drops the MiniDisplay firehose")
        XCTAssertTrue(filter.shows(all[1]))

        let trouble = try XCTUnwrap(DeviceLogProfiles.builtIn.first { $0.name == "trouble" })
        let onlyMarked = DeviceLogProfiles.filter(profiles: [trouble])
        XCTAssertEqual(all.filter(onlyMarked.shows).count, 2, "the apfs load and the sandbox denial")

        XCTAssertFalse(DeviceLogProfiles.builtIn.contains { $0.include.isEmpty && $0.exclude.isEmpty && !$0.onlyMarked },
                       "every built-in profile should actually do something")
    }

    /// The research profiles (backlog item 5): each one matches the line the
    /// research log recorded and not a quiet display line. Strict filtering,
    /// so the highlight rescue can't do the matching for the profile.
    func testResearchProfilesMatchTheirLinesAndNotABenignOne() throws {
        let benign = try XCTUnwrap(entries([
            "2026-01-02 03:04:11.000123 SoundBoard{CoreBrightness}[68] <DEBUG>: Setting BL nits value to 192.78",
        ]).first)
        XCTAssertTrue(benign.marks.isEmpty)
        let cases: [(profile: String, line: String)] = [
            ("setup-deadlock", "2026-01-02 03:04:06.000123 SoundBoard{SetupAssistantSB}[66] <NOTICE>: -[SASBTouchRemoteSetupManager disassociateNetworkAndSignoutOfAllAccountsWithCompletion:]: Signing out of iCloud"),
            ("setup-deadlock", "2026-01-02 03:04:07.000123 SoundBoard{SetupAssistantSB}[66] <NOTICE>: Error Signing out of iTunes Account [Error Domain=com.apple.AppleID.Error Code=-1001]"),
            ("ota", "2026-01-02 03:04:08.000 Df kernel[0:1a6] (apfs) handle_snapshot_mount:490: mounting snapshot w/snap_xid 26"),
            ("ota", "2026-01-02 03:04:08.000 Df kernel[0:1a6] (apfs) revert_to_snapshot:1156: Reverting to snapshot"),
            ("obliteration", "2026-01-02 03:04:08.000 Df mobile_obliterator[52:1a] OblitType: ObliterateDataPartition. Reason: Device was left in a partially-setup state"),
            ("sandbox", "2026-01-02 03:04:05.000 Df kernel[0:22a] (Sandbox) Sandbox: launchd(1) deny(1) process-exec-interpreter /usr/sbin/nvram"),
            ("boot-tasks", "2026-01-02 03:04:09.000 Df launchd[1:1] finish-obliteration: optional boot task not present"),
            ("boot-tasks", "2026-01-02 03:04:09.000 Df launchd[1:1] MSUEarlyBootTask: boot task started"),
            ("amfi", "2026-01-02 03:04:10.000 Df ReportCrash[40:1b] com.apple.stability.crash {\"process\":\"CrashHousekeeping\",\"terminationReasonNamespace\":\"CODESIGNING\"}"),
            ("amfi", "2026-01-02 03:04:10.000 Df launchd[1:1] CrashHousekeeping: Killed: 9"),
        ]
        for c in cases {
            let profile = try XCTUnwrap(DeviceLogProfiles.builtIn.first { $0.name == c.profile }, c.profile)
            XCTAssertTrue(profile.isBuiltIn)
            XCTAssertFalse(profile.summary.isEmpty, "\(c.profile) needs a one-line summary")
            var filter = DeviceLogProfiles.filter(profiles: [profile])
            filter.strict = true
            XCTAssertTrue(filter.brokenPatterns.isEmpty, "\(c.profile): \(filter.brokenPatterns)")
            let hit = try XCTUnwrap(entries([c.line]).first)
            XCTAssertTrue(filter.shows(hit), "\(c.profile) should match: \(c.line)")
            XCTAssertFalse(filter.shows(benign), "\(c.profile) should not match the display line")
        }
        // The trouble profile sees every mark the research added.
        let trouble = try XCTUnwrap(DeviceLogProfiles.builtIn.first { $0.name == "trouble" })
        let onlyMarked = DeviceLogProfiles.filter(profiles: [trouble])
        for c in cases {
            let hit = try XCTUnwrap(entries([c.line]).first)
            XCTAssertTrue(onlyMarked.shows(hit), "trouble should keep: \(c.line)")
        }
    }

    // MARK: Boot coverage (archive lag)

    /// 2026-11-26 04:50: an archive collected soon after a reboot has no
    /// early-boot lines at all. Until one of the boot's own markers is in the
    /// capture, nothing may be called a quiet boot.
    func testBootCoverageNeedsTheBootsOwnMarker() {
        let lagged = entries([
            "2026-01-02 03:10:05.000 Df kernel[0:1a6] (apfs) apfs_module_start:1689: load",
            "2026-01-02 03:10:06.000 Df homed[31:2a] something ordinary",
        ])
        let coverage = DeviceLogBootMarkers.coverage(of: lagged)
        XCTAssertFalse(coverage.hasBootStart)
        XCTAssertFalse(coverage.isComplete)
        XCTAssertEqual(coverage.note, DeviceLogBootMarkers.missingBootStartNote)
        XCTAssertTrue(coverage.note.contains("5+ minutes"))
        XCTAssertEqual(coverage.entryCount, 2)
        XCTAssertEqual(coverage.span ?? -1, 1, accuracy: 0.01)

        let live = DeviceLogBootMarkers.coverage(of: lagged, isLive: true)
        XCTAssertFalse(live.hasBootStart)
        XCTAssertTrue(live.note.contains("started after"))

        let whole = entries([
            "2026-01-02 03:04:05.000 Df kernel[0:1a6] iBoot version: iBoot-5540.140.12",
            "2026-01-02 03:04:14.000123 SoundBoard[66] <NOTICE>: [com.apple.soundboard:log] bootargs is <private>",
            "2026-01-02 03:10:05.000 Df kernel[0:1a6] (apfs) apfs_module_start:1689: load",
        ])
        XCTAssertTrue(DeviceLogBootMarkers.isBootStart(whole[0]))
        XCTAssertTrue(DeviceLogBootMarkers.isBootStart(whole[1]))
        XCTAssertFalse(DeviceLogBootMarkers.isBootStart(whole[2]))
        let full = DeviceLogBootMarkers.coverage(of: whole)
        XCTAssertTrue(full.hasBootStart)
        XCTAssertTrue(full.isComplete)
        XCTAssertEqual(full.note, "")

        let nothing = DeviceLogBootMarkers.coverage(of: [])
        XCTAssertFalse(nothing.hasBootStart)
        XCTAssertEqual(nothing.note, "", "nothing to warn about in an empty buffer")

        // A live stream accumulates batch by batch; once the marker has been
        // seen it stays seen, whatever rolls out of the buffer later.
        var running = DeviceLogBootCoverage.empty
        running = running.merged(with: DeviceLogBootMarkers.coverage(of: Array(whole[2...])), isLive: true)
        XCTAssertFalse(running.hasBootStart)
        XCTAssertTrue(running.note.contains("started after"))
        running = running.merged(with: DeviceLogBootMarkers.coverage(of: Array(whole[0..<2])), isLive: true)
        XCTAssertTrue(running.hasBootStart)
        XCTAssertEqual(running.note, "")
        XCTAssertEqual(running.entryCount, 3)
        XCTAssertEqual(running.firstTimestamp, whole[0].timestamp)
        XCTAssertEqual(running.lastTimestamp, whole[2].timestamp)
        running = running.merged(with: DeviceLogBootMarkers.coverage(of: lagged), isLive: true)
        XCTAssertTrue(running.hasBootStart, "seen once is seen")
    }

    /// The on-disk shape podlog reads and writes.
    func testProfileJSONIsTheFormatPodlogUses() throws {
        let json = """
            {
              "name": "nand-swap",
              "description": "what I watch after a NAND swap",
              "include": [{"field": "process", "pattern": "^kernel$", "regex": true}],
              "exclude": [{"field": "image", "pattern": "^MiniDisplay$", "regex": true}],
              "min_level": 2,
              "only_marked": false
            }
            """
        let profile = try JSONDecoder().decode(DeviceLogProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.name, "nand-swap")
        XCTAssertEqual(profile.include.first?.field, .process)
        XCTAssertEqual(profile.exclude.first?.pattern, "^MiniDisplay$")
        XCTAssertEqual(profile.minLevel, .info)
        XCTAssertFalse(profile.isBuiltIn)

        // And back out again, with the same keys.
        let data = try JSONEncoder().encode(profile)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["min_level"] as? Int, 2)
        XCTAssertEqual(obj["only_marked"] as? Bool, false)
        XCTAssertNotNil(obj["description"])
    }

    func testRuleWithoutRegexKeyDefaultsToRegex() throws {
        let rule = try JSONDecoder().decode(
            DeviceLogRule.self, from: Data(#"{"field":"process","pattern":"^kernel$"}"#.utf8))
        XCTAssertTrue(rule.isRegex)
        XCTAssertEqual(rule.field, .process)
    }

    // MARK: Trouble messages

    func testDeviceTroubleSaysWhatToRun() {
        let notThere = DeviceLogTrouble.explain(output: "NoDeviceConnectedError", deviceListed: false)
        XCTAssertTrue(notThere.contains("usbmux list"), notThere)
        let notPaired = DeviceLogTrouble.explain(
            output: "pymobiledevice3.exceptions.PairingError: device is not paired", deviceListed: true)
        XCTAssertTrue(notPaired.contains("lockdown pair"), notPaired)
    }

    /// R46.4: "Device is not connected" from pymobiledevice3 is the cue to ask
    /// libimobiledevice instead, and the status text names the backend.
    func testFallbackCueAndBackendNames() {
        XCTAssertTrue(DeviceLogTrouble.looksLikeNotConnected("ERROR Device is not connected."))
        XCTAssertTrue(DeviceLogTrouble.looksLikeNotConnected("pymobiledevice3.exceptions.NoDeviceConnectedError"))
        XCTAssertFalse(DeviceLogTrouble.looksLikeNotConnected("PairingError: device is not paired"))
        XCTAssertTrue(DeviceLogTrouble.notInstalled.contains("idevicesyslog"))
        // The advice names the tool that was actually running.
        let viaLibimobiledevice = DeviceLogTrouble.explain(output: "ERROR: No device found!", deviceListed: false,
                                                           backend: .idevicesyslog)
        XCTAssertTrue(viaLibimobiledevice.contains("idevice_id -l"), viaLibimobiledevice)
        let pairViaLibimobiledevice = DeviceLogTrouble.explain(output: "Could not connect to lockdownd", deviceListed: true,
                                                               backend: .idevicesyslog)
        XCTAssertTrue(pairViaLibimobiledevice.contains("idevicepair pair"), pairViaLibimobiledevice)
        XCTAssertNotEqual(DeviceLogBackend.pymobiledevice3.title, DeviceLogBackend.idevicesyslog.title)
        XCTAssertTrue(DeviceLogBackend.idevicesyslog.note.contains("pymobiledevice3"))
        XCTAssertTrue(DeviceLogBackend.idevicesyslog.title.contains("libimobiledevice"))
    }

    // MARK: USB identity of a booted pod (R46.2, R46.3)

    func testBootedPodIsRecognisedByProductIDAndUDIDSerial() {
        let udid = String(repeating: "2e2d3aea", count: 5)   // 40 hex, synthetic
        XCTAssertEqual(udid.count, 40)
        // 0x12AC is only ever the booted OS.
        XCTAssertEqual(DeviceMode(productID: 0x12AC), .audioOS)
        XCTAssertEqual(DeviceMode(productID: 0x12AC, serial: udid), .audioOS)
        // 0x12B0 is the booted OS when the serial is a UDID …
        XCTAssertEqual(DeviceMode(productID: 0x12B0, serial: udid), .audioOS)
        // … and the SSH ramdisk when the serial is the ramdisk's build date.
        XCTAssertEqual(DeviceMode(productID: 0x12B0, serial: "ramdisk tool Aug 14 2022 12:34:56"), .restore)
        XCTAssertEqual(DeviceMode(productID: 0x12B0), .restore, "the PID alone can't tell them apart")
        // DFU and recovery are untouched, whatever the serial says.
        XCTAssertEqual(DeviceMode(productID: 0x1227, serial: "CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:0000000000000001 IBFL:1C SRTG:[iBoot-1704.10]"), .dfu)
        XCTAssertEqual(DeviceMode(productID: 0x1281, serial: udid), .recovery)
        XCTAssertEqual(DeviceMode(productID: 0x12A8, serial: ""), .restore)
        XCTAssertEqual(DeviceMode.audioOS.displayName, "Running audioOS")
        XCTAssertTrue(DeviceMode.audioOS.isBootedOS)
        XCTAssertFalse(DeviceMode.restore.isBootedOS)

        let booted = ConnectedDevice(locationID: 0x14100000, productID: 0x12AC, productName: "AudioAccessory",
                                     serial: udid, speed: 2)
        XCTAssertEqual(booted.mode, .audioOS)
        XCTAssertEqual(booted.udid, udid)
        XCTAssertEqual(booted.udidShort, "…" + udid.suffix(8))
        XCTAssertNil(booted.iboot)
        XCTAssertFalse(booted.isSSHRamdisk)

        let ramdisk = ConnectedDevice(locationID: 0x14100000, productID: 0x12B0, productName: "AudioAccessory",
                                      serial: "ramdisk tool Aug 14 2022 12:34:56", speed: 2)
        XCTAssertEqual(ramdisk.mode, .restore)
        XCTAssertNil(ramdisk.udid)
        XCTAssertTrue(ramdisk.isSSHRamdisk)

        let dfu = ConnectedDevice(locationID: 0x14100000, productID: 0x1227, productName: "Apple Mobile Device (DFU Mode)",
                                  serial: "CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:0000000000000001 IBFL:1C SRTG:[iBoot-1704.10]",
                                  speed: 2)
        XCTAssertNil(dfu.udid)
        XCTAssertEqual(dfu.mode, .dfu)
    }

    func testUDIDFromUSBSerial() {
        let a8 = String(repeating: "ab12", count: 10)
        XCTAssertEqual(ConnectedDevice.udid(fromUSBSerial: a8), a8)
        XCTAssertEqual(ConnectedDevice.udid(fromUSBSerial: " " + a8 + "\n"), a8)
        XCTAssertEqual(ConnectedDevice.udid(fromUSBSerial: "00008030-000A1B2C3D4E5F67"), "00008030-000A1B2C3D4E5F67")
        XCTAssertNil(ConnectedDevice.udid(fromUSBSerial: ""))
        XCTAssertNil(ConnectedDevice.udid(fromUSBSerial: "ramdisk tool Aug 14 2022"))
        XCTAssertNil(ConnectedDevice.udid(fromUSBSerial: String(repeating: "g", count: 40)))
        XCTAssertNil(ConnectedDevice.udid(fromUSBSerial: String(repeating: "a", count: 39)))
        XCTAssertNil(ConnectedDevice.udid(fromUSBSerial: "CPID:7000 CPRV:11 ECID:0000000000000001"))
    }

    /// R46.3: the `only` guard must be able to match a booted pod by UDID,
    /// because its ECID and device serial aren't in the USB serial string.
    func testMatchingAPodByUDIDECIDOrSerial() {
        let udid = String(repeating: "2e2d3aea", count: 5)
        let booted = ConnectedDevice(locationID: 1, productID: 0x12B0, productName: "AudioAccessory", serial: udid, speed: 2)
        XCTAssertTrue(booted.matches(identity: udid))
        XCTAssertTrue(booted.matches(identity: udid.uppercased()))
        XCTAssertFalse(booted.matches(identity: "0000000000000001"), "the ECID isn't in a booted pod's USB serial")
        XCTAssertFalse(booted.matches(identity: ""))

        let dfu = ConnectedDevice(locationID: 2, productID: 0x1227, productName: "DFU",
                                  serial: "CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:00000000000ABC01 IBFL:1C SRTG:[iBoot-1704.10]",
                                  speed: 2)
        XCTAssertTrue(dfu.matches(identity: "00000000000ABC01"))
        XCTAssertTrue(dfu.matches(identity: "0xABC01"))
        XCTAssertTrue(dfu.matches(identity: "abc01"))
        XCTAssertFalse(dfu.matches(identity: udid))

        let recovery = ConnectedDevice(locationID: 3, productID: 0x1281, productName: "Recovery",
                                       serial: "SDOM:01 CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:00000000000ABC01 IBFL:1C SRNM:[ABCDEFGH1234]",
                                       speed: 2)
        XCTAssertTrue(recovery.matches(identity: "ABCDEFGH1234"))
        XCTAssertTrue(recovery.matches(identity: "abcdefgh1234"))
        XCTAssertTrue(recovery.matches(identity: "ABC01"))
    }
}
