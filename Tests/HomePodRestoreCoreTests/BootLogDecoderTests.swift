import XCTest
@testable import HomePodRestoreCore

/// The RELEASE iBoot boot-log decoder, and the tag tables the app ships.
final class BootLogDecoderTests: XCTestCase {
    /// The tables as they will be shipped: `Resources/bootlog` in the repo is
    /// what build-app.sh copies into the bundle.
    private var shippedTables: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/bootlog", isDirectory: true)
    }

    private func index() throws -> BootLogTagIndex {
        let index = BootLogTagIndex.load(from: shippedTables)
        try XCTSkipIf(index.isEmpty, "Resources/bootlog isn't in this checkout")
        return index
    }

    // MARK: finding the pairs

    func testFindsTagLinePairs() {
        let pairs = BootLogDecoder.pairs(in: "junk 3f29a2871f24e38:176 more\n1766514c6672593:595\n")
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs[0].tag, "3f29a2871f24e38", "15 hex digits is the width of a 60-bit tag")
        XCTAssertEqual(pairs[0].line, 176)
        XCTAssertEqual(pairs[1].line, 595)
    }

    /// Tags are printed with "%llx", so the same tag can arrive with or
    /// without a leading zero and has to land on one key either way.
    func testNormalisesLeadingZeros() {
        XCTAssertEqual(BootLogTagIndex.normalise(tag: "3f29a2871f24e38"),
                       BootLogTagIndex.normalise(tag: "03f29a2871f24e38"))
        XCTAssertEqual(BootLogTagIndex.normalise(tag: "e51893b627f0e6e")?.count, 15)
        XCTAssertNil(BootLogTagIndex.normalise(tag: "nothex"))
    }

    func testIgnoresThingsThatAreNotTagLinePairs() {
        // Too short, embedded in a word, hex with no line, a line with no hex.
        let log = "abc:12 x3f29a2871f24e38:176 deadbeef:1 3f29a2871f24e38:xyz 0x1234:5"
        XCTAssertTrue(BootLogDecoder.pairs(in: log).isEmpty, "\(BootLogDecoder.pairs(in: log))")
    }

    func testEmptyLogDecodesToAnEmptyReport() throws {
        let report = BootLogDecoder.decode(log: "DIAGS boot, no tags here\n:-) ", index: try index())
        XCTAssertTrue(report.isEmpty)
        XCTAssertNil(report.lastReached)
        XCTAssertTrue(report.summary.contains("Nothing to decode") || report.summary.contains("nothing to decode"))
    }

    // MARK: the shipped tables

    /// Six images from decrypted .dec payloads, plus iBoot-15387 / LLB-15387
    /// indexed from the IM4P payloads (backlog item 16).
    func testShippedTablesCoverTheEightImagesWeHold() throws {
        let index = try index()
        XCTAssertEqual(index.images.sorted(),
                       ["LLB-11881", "LLB-13822", "LLB-15387", "LLB-5540",
                        "iBoot-11881", "iBoot-13822", "iBoot-15387", "iBoot-5540"])
        XCTAssertGreaterThan(index.tagCount, 50)
        XCTAssertGreaterThan(index.subsystems.count, 10)
    }

    /// The 15387 tables have the same three columns as the others, and the
    /// rows whose line number the indexer could not recover load with a nil
    /// line (identified file, unplaceable site) rather than being dropped.
    func testThe15387TablesLoadInTheSameFormat() throws {
        let index = try index()
        let iboot = index.sites.values.flatMap { $0 }.filter { $0.image == "iBoot-15387" }
        let llb = index.sites.values.flatMap { $0 }.filter { $0.image == "LLB-15387" }
        XCTAssertEqual(iboot.count, 82)
        XCTAssertEqual(llb.count, 39)
        XCTAssertEqual(iboot.filter { $0.line == nil }.count, 27)
        XCTAssertTrue(iboot.allSatisfy { $0.address.hasPrefix("0x8700") })
        XCTAssertTrue(llb.allSatisfy { $0.address.hasPrefix("0x1803") })
        // The one tag the research called "new in iBoot-15387" is now a known file.
        let newFile = try XCTUnwrap(BootLogTagIndex.normalise(tag: "78faf5021313e82"))
        XCTAssertEqual(index.sites[newFile]?.map(\.image).contains("iBoot-15387"), true)
    }

    /// The whole point of the tables: a tag resolves to a named subsystem even
    /// when the line number belongs to a build we don't hold.
    func testResolvesAKnownTagToItsSubsystem() throws {
        let report = BootLogDecoder.decode(log: "1766514c6672593:999999\n", index: try index())
        let e = try XCTUnwrap(report.emissions.first)
        XCTAssertEqual(e.match, .fileKnown)
        XCTAssertEqual(e.subsystemName, "NAND/ASP partition + bdev registration")
        XCTAssertFalse(e.images.isEmpty)
    }

    /// A line number from a build we DO hold resolves to the instruction.
    func testResolvesAnExactTagAndLineToAnAddress() throws {
        let report = BootLogDecoder.decode(log: "7ab90c923dae682:209\n", index: try index())
        let e = try XCTUnwrap(report.emissions.first)
        XCTAssertEqual(e.match, .exact)
        XCTAssertEqual(e.exactSites.first?.image, "iBoot-5540")
        XCTAssertEqual(e.exactSites.first?.address, "0x830001600")
    }

    func testAnUnknownTagIsReportedAsUnknownRatherThanGuessed() throws {
        let report = BootLogDecoder.decode(log: "111111111111111:42\n", index: try index())
        let e = try XCTUnwrap(report.emissions.first)
        XCTAssertEqual(e.match, .unknown)
        XCTAssertNil(e.subsystemName)
        XCTAssertEqual(report.resolvedCount, 0)
    }

    /// A 60-bit tag is at most 15 hex digits, so a 16-digit one is some other
    /// component's log and must not be called an unknown iBoot source file.
    func testSixteenHexDigitsIsNotAnIBootTag() throws {
        let report = BootLogDecoder.decode(log: "74ab585bd7cc1b8d:279\n", index: try index())
        let e = try XCTUnwrap(report.emissions.first)
        XCTAssertTrue(e.isTooWideForATag)
        XCTAssertTrue(e.sourceDescription.contains("not an iBoot tag"))
        XCTAssertNil(report.lastReached, "a non-tag isn't somewhere the boot reached")
    }

    // MARK: the report

    func testCountsRepeatsAndKeepsFirstAppearanceOrder() throws {
        let log = "e51893b627f0e6e:545\n1766514c6672593:353\ne51893b627f0e6e:545\n"
        let report = BootLogDecoder.decode(log: log, index: try index())
        XCTAssertEqual(report.totalLines, 3)
        XCTAssertEqual(report.distinctCount, 2)
        XCTAssertEqual(report.emissions.first?.occurrences, 2)
        XCTAssertEqual(report.emissions.first?.line, 545)
        XCTAssertEqual(report.emissions.last?.line, 353)
    }

    func testReportsWhereTheBootGotTo() throws {
        let log = """
            7ab90c923dae682:209
            3f29a2871f24e38:175
            1766514c6672593:252
            3b51ad5ff75856c:293
            """
        let report = BootLogDecoder.decode(log: log, index: try index())
        XCTAssertEqual(report.lastResolved?.tag, BootLogTagIndex.normalise(tag: "3b51ad5ff75856c"))
        XCTAssertEqual(report.subsystemsReached.last, "asp_nand driver")
        XCTAssertEqual(report.subsystemsReached.first, "boot-command / boot policy")
        XCTAssertTrue(report.rows.contains { $0.id == "bootlog.last" })
        XCTAssertTrue(report.summary.contains("asp_nand driver"))
        // "where it stopped" is not "where it failed", and the report says so.
        XCTAssertTrue(report.summary.contains("not necessarily where it failed"))
    }

    /// The distinct pairs out of a real UART capture (SSHRD_Script/screenlog.0,
    /// 369 tagged lines), with the result the python prototype gave for them
    /// against the six original tables, so the Swift port can't drift from
    /// it; then the same capture against all eight, where the one tag the
    /// prototype could not place (78faf5021313e82, "new in iBoot-15387") is
    /// now a known file.
    func testMatchesThePrototypeOnARealCapture() throws {
        let full = try index()
        let original: Set<String> = ["LLB-11881", "LLB-13822", "LLB-5540", "iBoot-11881", "iBoot-13822", "iBoot-5540"]
        var sixSites: [String: [BootLogEmitSite]] = [:]
        for (tag, sites) in full.sites {
            let kept = sites.filter { original.contains($0.image) }
            if !kept.isEmpty { sixSites[tag] = kept }
        }
        let index = BootLogTagIndex(sites: sixSites, subsystems: full.subsystems, images: original.sorted())
        var log = ""
        let pairs = [
            ("74ab585bd7cc1b8d", 279), ("e031d98cb5144f62", 87), ("7aa4175208fb8b7f", 294),
            ("e51893b627f0e6e", 542), ("7ab90c923dae682", 209), ("3f29a2871f24e38", 175),
            ("7ab90c923dae682", 669), ("89bd92a70b8b9f1", 352), ("089994699affdef", 138),
            ("8d3ff3cd3759614", 273), ("1766514c6672593", 252), ("3b51ad5ff75856c", 293),
            ("78faf5021313e82", 68), ("ee37000f60f2e6c", 128),
        ]
        for (tag, line) in pairs { log += "\(tag):\(line)\n" }
        let report = BootLogDecoder.decode(log: log, index: index)
        XCTAssertEqual(report.distinctCount, pairs.count)
        XCTAssertEqual(report.exactCount, 3, "209, 669 and 128 are in builds we hold")
        XCTAssertEqual(report.resolvedCount, 10)

        let withAll = BootLogDecoder.decode(log: log, index: full)
        XCTAssertEqual(withAll.resolvedCount, 11, "78faf5021313e82 is in the iBoot-15387 table")
        XCTAssertGreaterThanOrEqual(withAll.exactCount, 3)
    }

    // MARK: notable lines (backlog item 16)

    /// `End of iBootStage2 serial output` is the hand-off; on a production pod
    /// the silence after it is a successful boot (R38.3, R46.1), and the
    /// report says so instead of calling the last tag "where it stopped".
    func testHandoffMarkerTurnsSilenceIntoAGoodBoot() throws {
        let log = """
            :: iBootStage2 for b238a, Copyright 2007-2019, Apple Inc.
            ::   BUILD_TAG: iBoot-5540.140.12
            ::   BUILD_STYLE: RELEASE
            7ab90c923dae682:209
            End of iBootStage2 serial output
            """
        let report = BootLogDecoder.decode(log: log, index: try index())
        XCTAssertTrue(report.reachedKernelHandoff)
        XCTAssertTrue(report.alarms.isEmpty, "the hand-off is a landmark, not an alarm")
        XCTAssertTrue(report.summary.contains("Silence here is normal"))
        XCTAssertTrue(report.rows.contains { $0.id == "bootlog.handoff" && $0.verdict == .pass })
        XCTAssertTrue(report.rows.contains { $0.id == "bootlog.legend" && $0.value.contains("not error codes") })
    }

    /// R57.6: a cross-volume exec that reports a newer OS than the one
    /// running is a build-identity alarm, whether or not the capture has tags.
    func testNewerThanRunningOSIsABuildIdentityAlarm() throws {
        let line = "/mnt1/usr/sbin/racoon: /mnt1/usr/sbin/racoon (built for tvOS 27.2 which is newer than running OS)"
        guard case .buildIdentityAlarm(let detail)? = BootLogDecoder.notable(in: line) else {
            return XCTFail("expected a build-identity alarm")
        }
        XCTAssertEqual(detail, "built for tvOS 27.2 which is newer than running OS")
        XCTAssertNil(BootLogDecoder.notable(in: "7ab90c923dae682:209"))
        XCTAssertNil(BootLogDecoder.notable(in: "::   BUILD_STYLE: RELEASE"))

        let report = BootLogDecoder.decode(log: line + "\n", index: try index())
        XCTAssertTrue(report.isEmpty, "no tags in that line")
        XCTAssertEqual(report.alarms.count, 1)
        XCTAssertTrue(report.summary.contains("BUILD-IDENTITY ALARM"))
        XCTAssertTrue(report.rows.contains { $0.id.hasPrefix("bootlog.alarm") && $0.verdict == .warn })
    }

    /// The streaming decoder carries the same classification per line, keeps
    /// the raw text, and tracks the silence after the hand-off.
    /// The pod ends lines with "\r\r\n". Swift's Character treats "\r\n" as one
    /// grapheme, so a Character-level search for "\n" never splits those lines
    /// (the first version shipped that way); the split has to be on bytes.
    func testStreamingDecoderSplitsCRLFLinesAsTheyArrive() throws {
        let stream = UARTConsoleStream(index: try index())
        let first = stream.append("one\r\r\ntwo\r\n")
        XCTAssertEqual(first.map(\.raw), ["one", "two"])
        XCTAssertTrue(stream.append("partial").isEmpty, "no newline yet")
        let more = stream.append(" line\r\r\n")
        XCTAssertEqual(more.map(\.raw), ["partial line"])
        XCTAssertNil(stream.flush())
        _ = stream.append("prompt> ")
        XCTAssertEqual(stream.flush()?.raw, "prompt> ")
        XCTAssertEqual(stream.decodeAll("a\nb\r\n\nc").map(\.raw), ["a", "b", "", "c"])
    }

    func testStreamingDecoderTracksTheHandoff() throws {
        let stream = UARTConsoleStream(index: try index())
        var lines = stream.append("::   BUILD_STYLE: RELEASE\r\r\n7ab90c923dae682:209\r\r\n")
        XCTAssertNil(stream.silenceSinceHandoff())
        XCTAssertTrue(stream.sawReleaseBanner)
        lines += stream.append("End of iBootStage2 serial output\r\r\n")
        XCTAssertEqual(lines.last?.notable, .endOfIBootStage2)
        XCTAssertEqual(lines.last?.raw, "End of iBootStage2 serial output")
        XCTAssertFalse(lines.last?.isAlarm ?? true)
        XCTAssertNotNil(stream.silenceSinceHandoff(now: Date().addingTimeInterval(10)))
        XCTAssertGreaterThanOrEqual(stream.silenceSinceHandoff(now: Date().addingTimeInterval(10)) ?? 0, 9)
        // Text after the hand-off (a ramdisk kernel talking) ends the silence.
        _ = stream.append("AppleARMPlatform::init\r\r\n")
        XCTAssertNil(stream.silenceSinceHandoff())
        // A new iBoot banner is a new boot.
        _ = stream.append("End of iBootStage2 serial output\r\r\n")
        XCTAssertNotNil(stream.silenceSinceHandoff())
        _ = stream.append(":: iBootStage2 for b238a, Copyright 2007-2019, Apple Inc.\r\r\n")
        XCTAssertNil(stream.silenceSinceHandoff())

        let alarm = stream.append("x (built for tvOS 27.2 which is newer than running OS)\r\r\n")
        XCTAssertTrue(alarm.first?.isAlarm ?? false)
        XCTAssertTrue(alarm.first?.hasDecode ?? false)
    }
}
