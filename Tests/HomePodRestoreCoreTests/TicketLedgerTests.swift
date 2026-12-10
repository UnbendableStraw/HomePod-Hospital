import XCTest
@testable import HomePodRestoreCore

final class TicketLedgerTests: XCTestCase {
    // Made-up ECIDs. Real ones belong to real HomePods and never go in here.
    private let pod: UInt64 = 0x0011_2233_4455_6677
    private let otherPod: UInt64 = 0x00AA_BBCC_DDEE_FF01

    private let fw = TicketVault.Firmware(version: "18.3", build: "22K557",
                                          url: URL(string: "https://example.invalid/a.zip")!)
    private let old = TicketVault.Firmware(version: "13.4.8", build: "17M61",
                                           url: URL(string: "https://example.invalid/b.zip")!)

    private func tempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tickets-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: Apple's answer

    func testTSSStatusIsReadFromTsscheckerSOutput() {
        XCTAssertEqual(TicketVault.tssStatus(in: "Status: 0 (SUCCESS)\n18.3 22K557 ... IS signed!\ndone"), 0)
        XCTAssertEqual(TicketVault.tssStatus(in: """
            [TSSR] Status: 94 (This device isn't eligible for the requested build.)
            18.6 22M84 for AudioAccessory1,1 b238aap is NOT signed!
            done
            """), 94)
        XCTAssertNil(TicketVault.tssStatus(in: "nothing to see here"))
        // 94 is enough on its own, without the "is NOT signed" line.
        XCTAssertEqual(TicketVault.outcome(exitCode: 0, output: "Status: 94 (not eligible)\n", ticketWritten: false),
                       .notSigned)
    }

    // MARK: The book

    func testSavingThenLosingTheSigningWindow() {
        let day0 = Date(timeIntervalSince1970: 1_760_000_000)
        let day1 = day0.addingTimeInterval(86_400)
        var (entry, news) = TicketLedger.apply(outcome: .saved, status: 0, firmware: fw, ecid: pod, now: day0)
        XCTAssertEqual(entry.state, .saved)
        XCTAssertEqual(entry.savedAt, day0)
        XCTAssertEqual(entry.lastSignedAt, day0)
        XCTAssertEqual(entry.tssStatus, 0)
        XCTAssertNil(entry.stoppedSigningAt)
        XCTAssertTrue(news.isEmpty)

        // The day Apple stops signing it: the saved ticket still works, but no
        // other pod can ever be given one. That is the news.
        (entry, news) = TicketLedger.apply(outcome: .notSigned, status: 94, firmware: fw, ecid: pod,
                                           to: entry, now: day1)
        XCTAssertEqual(entry.state, .notSigned)
        XCTAssertEqual(entry.tssStatus, 94)
        XCTAssertEqual(entry.stoppedSigningAt, day1)
        XCTAssertEqual(entry.savedAt, day0, "the ticket we have keeps its date")
        XCTAssertEqual(news.count, 1)
        XCTAssertEqual(news.first?.kind, .stoppedSigning)
        XCTAssertTrue(news.first?.message.contains("18.3") == true)

        // Asking again later is not news a second time.
        let (again, quiet) = TicketLedger.apply(outcome: .notSigned, status: 94, firmware: fw, ecid: pod,
                                                to: entry, now: day1.addingTimeInterval(86_400))
        XCTAssertEqual(again.stoppedSigningAt, day1)
        XCTAssertTrue(quiet.isEmpty)
    }

    func testABuildThatWasNeverSignedIsNotNews() {
        let (entry, news) = TicketLedger.apply(outcome: .notSigned, status: 94, firmware: fw, ecid: pod)
        XCTAssertEqual(entry.state, .notSigned)
        XCTAssertNil(entry.stoppedSigningAt)
        XCTAssertTrue(news.isEmpty)
    }

    func testFailuresAreWrittenDownToo() {
        let (entry, news) = TicketLedger.apply(outcome: .failed("no network"), status: nil, firmware: fw, ecid: pod)
        XCTAssertEqual(entry.state, .failed)
        XCTAssertEqual(entry.message, "no network")
        XCTAssertTrue(news.isEmpty)
    }

    func testAnAMNMTicketIsShoutedAbout() {
        let check = TicketCheck(file: URL(fileURLWithPath: "/tmp/18.3-22K557.shsh2"), stem: "18.3-22K557",
                                version: "18.3", build: "22K557", manifest: IM4MManifest(),
                                problems: [.amnmPresent], size: 7000)
        let (entry, news) = TicketLedger.apply(outcome: .saved, status: 0, firmware: fw, ecid: pod, check: check)
        XCTAssertEqual(entry.validated, false)
        XCTAssertEqual(entry.problems?.count, 1)
        XCTAssertEqual(news.map(\.kind), [.anomalousTicket])
        XCTAssertTrue(news[0].message.contains("AMNM"))
    }

    func testTheLedgerOnDisk() async {
        let store = TicketLedgerStore(directory: tempDirectory())
        let empty = await store.load()
        XCTAssertEqual(empty, TicketLedger())
        _ = await store.record(ecid: pod, firmware: fw, outcome: .saved, status: 0)
        _ = await store.record(ecid: pod, firmware: old, outcome: .notSigned, status: 94)
        let ledger = await store.load()
        XCTAssertEqual(ledger.entry(ecid: pod, build: "22K557")?.state, .saved)
        XCTAssertEqual(ledger.entry(ecid: pod, build: "17M61")?.state, .notSigned)
        XCTAssertEqual(ledger.entries(ecid: pod).count, 2)
        XCTAssertEqual(ledger.stillSigning.map(\.build), ["22K557"])
        XCTAssertTrue(ledger.stoppedSigning.isEmpty, "17M61 was never seen signed here")
        XCTAssertNotNil(ledger.updatedAt)
        // A build that was saved and is then refused shows the window closing.
        _ = await store.record(ecid: pod, firmware: fw, outcome: .notSigned, status: 94)
        let closed = await store.load()
        XCTAssertEqual(closed.stoppedSigning.map(\.build), ["22K557"])
    }

    // MARK: Checking what is on disk

    func testFileNames() {
        XCTAssertEqual(TicketBank.versionAndBuild(fileName: "18.3-22K557.shsh2").version, "18.3")
        XCTAssertEqual(TicketBank.versionAndBuild(fileName: "18.3-22K557.shsh2").build, "22K557")
        XCTAssertEqual(TicketBank.versionAndBuild(fileName: "13.4.8-17M61.shsh2").version, "13.4.8")
        XCTAssertEqual(TicketBank.versionAndBuild(fileName: "nonsense").build, "")
    }

    private func write(_ ticket: FakeTicket, named name: String, in bank: TicketBank, ecid: UInt64) throws {
        let folder = bank.folder(ecid: ecid)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ticket.shsh2.write(to: folder.appendingPathComponent(name))
    }

    func testAGoodTicketChecksOut() throws {
        let bank = TicketBank(directory: tempDirectory())
        try write(FakeTicket(ecid: pod), named: "18.3-22K557.shsh2", in: bank, ecid: pod)
        let check = try XCTUnwrap(bank.checks(ecid: pod).first)
        XCTAssertTrue(check.isTrustworthy, "\(check.problems)")
        XCTAssertEqual(check.name, "18.3 (22K557)")
        XCTAssertEqual(check.manifest?.ecid, pod)
        XCTAssertEqual(bank.ecids(), [pod])
    }

    func testATicketForAnotherPodIsRefused() throws {
        let bank = TicketBank(directory: tempDirectory())
        try write(FakeTicket(ecid: otherPod), named: "18.3-22K557.shsh2", in: bank, ecid: pod)
        let check = try XCTUnwrap(bank.checks(ecid: pod).first)
        XCTAssertFalse(check.isTrustworthy)
        XCTAssertEqual(check.problems, [.wrongECID(expected: pod, found: otherPod)])
    }

    func testAnAMNMTicketAndARubbishOneAreBothFlagged() throws {
        let bank = TicketBank(directory: tempDirectory())
        var odd = FakeTicket(ecid: pod)
        odd.includeAMNM = true
        try write(odd, named: "18.3-22K557.shsh2", in: bank, ecid: pod)
        let folder = bank.folder(ecid: pod)
        try Data(repeating: 7, count: 4000).write(to: folder.appendingPathComponent("13.4.8-17M61.shsh2"))

        let checks = bank.checks(ecid: pod)
        XCTAssertEqual(checks.count, 2)
        let rubbish = try XCTUnwrap(checks.first { $0.build == "17M61" })
        XCTAssertNil(rubbish.manifest)
        XCTAssertFalse(rubbish.isTrustworthy)
        let amnm = try XCTUnwrap(checks.first { $0.build == "22K557" })
        XCTAssertEqual(amnm.problems, [.amnmPresent])

        // Neither of them counts as banked, and both are said out loud.
        let overview = bank.overview(ledger: TicketLedger())
        XCTAssertEqual(overview.podCount, 1)
        XCTAssertEqual(overview.ticketCount, 0)
        XCTAssertEqual(overview.problems.count, 2)
        XCTAssertTrue(overview.problems.allSatisfy { $0.contains(TicketVault.ecidName(pod)) })
    }

    func testOverviewCountsPodsAndBuilds() async throws {
        let bank = TicketBank(directory: tempDirectory())
        try write(FakeTicket(ecid: pod), named: "18.3-22K557.shsh2", in: bank, ecid: pod)
        try write(FakeTicket(ecid: pod), named: "13.4.8-17M61.shsh2", in: bank, ecid: pod)
        try write(FakeTicket(ecid: otherPod), named: "18.3-22K557.shsh2", in: bank, ecid: otherPod)

        let store = TicketLedgerStore(directory: bank.directory)
        _ = await store.record(ecid: pod, firmware: fw, outcome: .saved, status: 0)
        _ = await store.record(ecid: pod, firmware: fw, outcome: .notSigned, status: 94)
        let overview = await bank.overview()

        XCTAssertEqual(overview.podCount, 2)
        XCTAssertEqual(overview.ticketCount, 3)
        XCTAssertTrue(overview.problems.isEmpty)
        XCTAssertEqual(overview.stoppedSigning.count, 1)
        XCTAssertTrue(overview.stoppedSigning[0].contains("18.3 (22K557)"))
        let mine = try XCTUnwrap(overview.pods.first { $0.ecid == pod })
        XCTAssertEqual(mine.builds, ["13.4.8 (17M61)", "18.3 (22K557)"])
        XCTAssertNotNil(mine.lastSavedAt)
    }

    // MARK: Which builds get asked for

    func testBuildsWithACachedManifestKeepBeingAskedFor() throws {
        let vault = TicketVault(directory: tempDirectory(),
                                tsschecker: URL(fileURLWithPath: "/nonexistent/tsschecker"))
        try FileManager.default.createDirectory(at: vault.bank.manifestsDirectory, withIntermediateDirectories: true)
        for name in ["BuildManifest-18.3-22K557.plist", "BuildManifest-13.4.8-17M61.plist", "notes.txt"] {
            try Data(repeating: 0x20, count: 10).write(to: vault.bank.manifestsDirectory.appendingPathComponent(name))
        }
        let cached = vault.cachedManifestFirmwares()
        XCTAssertEqual(cached.map(\.build), ["22K557", "17M61"], "newest first, manifests only")
        XCTAssertEqual(cached.first?.version, "18.3")

        // ipsw.me has forgotten 18.3; this Mac hasn't, so it still gets asked for.
        let list = TicketVault.candidates(ipsws: [], otas: [], pinned: [], extra: cached)
        XCTAssertEqual(list.map(\.build), ["22K557", "17M61"])

        // And nothing is asked for twice.
        let listed = IPSWMeFirmware(identifier: "AudioAccessory1,1", buildid: "22K557", version: "18.3",
                                    url: URL(string: "https://example.invalid/22K557.zip")!, filesize: 1,
                                    signed: true, releasedate: nil, prerequisitebuildid: nil,
                                    releasetype: nil, sha256sum: nil)
        let both = TicketVault.candidates(ipsws: [listed], otas: [], pinned: [], extra: cached)
        XCTAssertEqual(both.map(\.build), ["22K557", "17M61"])
        XCTAssertEqual(both[0].url.absoluteString, "https://example.invalid/22K557.zip", "the real download wins")
    }
}
