import XCTest
@testable import HomePodRestoreCore

/// Everything here is built from synthetic DER (`DERWriter`, `FakeTicket`):
/// no real ticket, ECID or dump ever appears in a test.
final class BootChainTests: XCTestCase {
    static let podECID: UInt64 = 0x0000_1234_5678_9ABC
    static let otherECID: UInt64 = 0x0000_FEDC_BA98_7654

    // MARK: Synthetic images

    /// `IM4P { "IM4P", type, description, payload }`.
    static func im4p(type: String, description: String, payload: Data) -> [UInt8] {
        DERWriter.sequence(DERWriter.ia5("IM4P") + DERWriter.ia5(type) + DERWriter.ia5(description) + DERWriter.octet(payload))
    }

    /// `[1] IM4R { "IM4R", SET { BNCN { "BNCN", OCTET(8) } } }` — the 37-byte
    /// element every firmware-partition image carries (R13's 37-byte rule).
    static func im4r(nonce: [UInt8]) -> [UInt8] {
        DERWriter.tlv([0xA1], DERWriter.sequence(DERWriter.ia5("IM4R")
                                                  + DERWriter.set(DERWriter.property("BNCN", DERWriter.octet(Data(nonce))))))
    }

    /// `IMG4 { "IMG4", IM4P, [0] IM4M, [1] IM4R? }`.
    static func img4(_ payload: [UInt8], manifest: Data, restoreInfo: [UInt8]? = nil) -> [UInt8] {
        DERWriter.sequence(DERWriter.ia5("IMG4") + payload + DERWriter.tlv([0xA0], [UInt8](manifest)) + (restoreInfo ?? []))
    }

    static let ibootDigest = Data((0..<20).map { UInt8($0 &* 7 &+ 3) })
    static let llbDigest = Data(repeating: 0x5B, count: 20)

    static func ticket(ecid: UInt64 = podECID) -> FakeTicket {
        FakeTicket(ecid: ecid, digests: ["ibot": ibootDigest, "illb": llbDigest, "dtre": Data(repeating: 0xD7, count: 20)])
    }

    /// A dump laid out like a real asp_fw: 0xFF padding, the iBoot IMG4 (with
    /// IM4R), zero padding with decoy 0x30 bytes, a device-tree IMG4 without
    /// IM4R, 0xFF padding to the end.
    struct Dump {
        var data: Data
        var ibootOffset: Int
        var ibootLength: Int
        var dtreOffset: Int
        var dtreLength: Int
        var manifest: Data
    }

    static func dump(ecid: UInt64 = podECID, leading: Int = 100, iBootVersion: String = "iBoot-5540.140.12") -> Dump {
        let manifest = ticket(ecid: ecid).im4m
        let payload = Data((0..<3000).map { UInt8(($0 * 13) & 0xFF) })
        let iboot = img4(im4p(type: "ibot", description: iBootVersion, payload: payload),
                         manifest: manifest, restoreInfo: im4r(nonce: [0x23, 0x42, 0x27, 0xDE, 0xF5, 0x31, 0x59, 0xC1]))
        let dtre = img4(im4p(type: "dtre", description: "DeviceTree-2661.3.4", payload: Data(repeating: 0xDD, count: 500)),
                        manifest: manifest)
        var bytes: [UInt8] = Array(repeating: 0xFF, count: leading)
        let ibootOffset = bytes.count
        bytes += iboot
        // Decoys: a valid SEQUENCE that isn't an IMG4, a lone 0x30 with a
        // ridiculous length, and 0x30 inside plain zero padding.
        bytes += Array(repeating: 0x00, count: 40)
        bytes += DERWriter.sequence(DERWriter.ia5("IMG5"))
        bytes += [0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF]
        bytes += Array(repeating: 0x00, count: 100) + [0x30] + Array(repeating: 0x00, count: 100)
        let dtreOffset = bytes.count
        bytes += dtre
        bytes += Array(repeating: 0xFF, count: 200)
        return Dump(data: Data(bytes), ibootOffset: ibootOffset, ibootLength: iboot.count,
                    dtreOffset: dtreOffset, dtreLength: dtre.count, manifest: manifest)
    }

    private func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bootchain-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Finding containers

    func testFindsEveryContainerAtItsOffset() {
        let dump = Self.dump()
        let found = BootChainImage.img4Containers(in: dump.data)
        XCTAssertEqual(found.count, 2, "two IMG4s, none of the decoys")
        XCTAssertEqual(found[0].offset, dump.ibootOffset)
        XCTAssertEqual(found[0].length, dump.ibootLength)
        XCTAssertEqual(found[0].payloadType, "ibot")
        XCTAssertEqual(found[0].payloadDescription, "iBoot-5540.140.12")
        XCTAssertEqual(found[0].manifest, dump.manifest)
        XCTAssertEqual(found[0].restoreInfoLength, 37, "R13: one BNCN in an IM4R is 37 bytes")
        XCTAssertEqual(found[1].offset, dump.dtreOffset)
        XCTAssertEqual(found[1].length, dump.dtreLength)
        XCTAssertEqual(found[1].payloadType, "dtre")
        XCTAssertNil(found[1].restoreInfoLength, "filesystem-style images carry no IM4R")
        XCTAssertEqual(found[1].range.upperBound, dump.dtreOffset + dump.dtreLength)
    }

    func testAContainerAtOffsetZeroIsFound() {
        let dump = Self.dump(leading: 0)
        let found = BootChainImage.img4Containers(in: dump.data)
        XCTAssertEqual(found.first?.offset, 0)
        XCTAssertEqual(found.count, 2)
    }

    func testPaddingAndGarbageYieldNothing() {
        XCTAssertEqual(BootChainImage.img4Containers(in: Data()), [])
        XCTAssertEqual(BootChainImage.img4Containers(in: Data(repeating: 0xFF, count: 5000)), [])
        XCTAssertEqual(BootChainImage.img4Containers(in: Data(repeating: 0x30, count: 5000)), [])
        let truncated = Self.dump().data.prefix(300)
        XCTAssertEqual(BootChainImage.img4Containers(in: Data(truncated)), [], "a container cut off by the end of the dump isn't one")
    }

    // MARK: Harvesting the ticket

    func testHarvestReturnsTheIBootManifestByteForByte() throws {
        let dump = Self.dump()
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: dump.data)
        XCTAssertEqual(ticket.manifestDER, dump.manifest, "exactly what the vault stores and IM4M.parse reads")
        XCTAssertEqual(ticket.iBootVersion, "iBoot-5540.140.12")
        XCTAssertEqual(ticket.ecid, Self.podECID)
        XCTAssertEqual(ticket.containerOffset, dump.ibootOffset)
        // The IM4M starts right after the [0] tag and its two-byte length.
        let region = dump.data.subdata(in: ticket.sourceOffset..<(ticket.sourceOffset + dump.manifest.count))
        XCTAssertEqual(region, dump.manifest)
        XCTAssertEqual(ticket.parsed.digest(of: "ibot"), Self.ibootDigest)
        XCTAssertEqual(ticket.parsed.chipID, 0x7000)
    }

    func testHarvestFailuresAreNamed() {
        XCTAssertThrowsError(try BootChainImage.harvestTicket(fromFirmwareDump: Data())) {
            XCTAssertEqual($0 as? BootChainImage.Failure, .emptyDump)
        }
        XCTAssertThrowsError(try BootChainImage.harvestTicket(fromFirmwareDump: Data(repeating: 0, count: 100))) {
            XCTAssertEqual($0 as? BootChainImage.Failure, .noContainers)
        }
        let onlyDtre = Data(Self.img4(Self.im4p(type: "dtre", description: "x", payload: Data([1, 2, 3])), manifest: Self.ticket().im4m))
        XCTAssertThrowsError(try BootChainImage.harvestTicket(fromFirmwareDump: onlyDtre)) {
            XCTAssertEqual($0 as? BootChainImage.Failure, .noIBoot(found: ["dtre"]))
        }
        let noManifest = Data(DERWriter.sequence(DERWriter.ia5("IMG4") + Self.im4p(type: "ibot", description: "x", payload: Data([1]))))
        XCTAssertThrowsError(try BootChainImage.harvestTicket(fromFirmwareDump: noManifest)) {
            XCTAssertEqual($0 as? BootChainImage.Failure, .noManifest(in: "ibot"))
        }
    }

    func testECIDMismatchIsRejected() throws {
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump(ecid: Self.otherECID).data)
        XCTAssertNoThrow(try BootChainImage.checkECID(ticket, expected: Self.otherECID))
        XCTAssertThrowsError(try BootChainImage.checkECID(ticket, expected: Self.podECID)) { error in
            XCTAssertEqual(error as? BootChainImage.Failure, .ecidMismatch(expected: Self.podECID, found: Self.otherECID))
            XCTAssertTrue(error.localizedDescription.contains("different HomePod"))
        }
    }

    // MARK: Which build

    private func candidate(_ version: String, _ build: String, iboot: Data, llb: Data? = nil) -> BuildDigestCandidate {
        var objects: [String: BuildManifestObject] = ["iBoot": BuildManifestObject(key: "iBoot", path: "Firmware/all_flash/iBoot.b238a.RELEASE.im4p", digest: iboot, trusted: true)]
        if let llb { objects["LLB"] = BuildManifestObject(key: "LLB", path: "Firmware/all_flash/LLB.b238a.RELEASE.im4p", digest: llb, trusted: true) }
        return BuildDigestCandidate(version: version, build: build,
                                    identity: BuildManifestIdentity(variant: "Customer Erase Install (IPSW)", deviceClass: "b238aap",
                                                                    boardID: 0x38, chipID: 0x7000, objects: objects))
    }

    func testIdentifiesTheBuildFromCachedManifestDigests() throws {
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump().data)
        let right = candidate("13.4.8", "17M61", iboot: Self.ibootDigest, llb: Self.llbDigest)
        let wrong = candidate("18.3", "22K557", iboot: Data(repeating: 0x11, count: 20), llb: Self.llbDigest)
        XCTAssertEqual(BootChainImage.identifyBuild(ticket.parsed, candidates: [wrong, right]), "17M61")
        XCTAssertNil(BootChainImage.identifyBuild(ticket.parsed, candidates: [wrong]), "an LLB match can't outvote a disagreeing iBoot")
        XCTAssertNil(BootChainImage.identifyBuild(ticket.parsed, candidates: []))

        let identity = BootChainImage.identify(ticket, candidates: [wrong, right])
        XCTAssertEqual(identity.build, "17M61")
        XCTAssertEqual(identity.version, "13.4.8")
        XCTAssertEqual(identity.source, .buildManifest)
        XCTAssertEqual(identity.matchedObjects, 2)
        XCTAssertEqual(identity.description, "13.4.8 (17M61)")
        XCTAssertEqual(identity.fileStem, "13.4.8-17M61")
    }

    func testFallsBackToTheIBootVersionTableThenUnknown() throws {
        let known = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump().data)
        let byVersion = BootChainImage.identify(known, candidates: [])
        XCTAssertEqual(byVersion.build, "17M61")
        XCTAssertEqual(byVersion.source, .versionTable)
        XCTAssertEqual(byVersion.description, "13.4.8 (17M61) (by iBoot version)")

        let newer = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump(iBootVersion: "iBoot-15391.80.1").data)
        let unknown = BootChainImage.identify(newer, candidates: [])
        XCTAssertNil(unknown.build)
        XCTAssertEqual(unknown.source, .unknown)
        XCTAssertEqual(unknown.description, "unknown build, iBoot-15391.80.1")
        XCTAssertEqual(unknown.fileStem, "unknown-iBoot-15391.80.1")
        XCTAssertEqual(BootChainImage.familyHint(forIBootVersion: "iBoot-15391.80.1"), "27.2 (24K122 / 24K157 family)")
        XCTAssertNil(BootChainImage.familyHint(forIBootVersion: "iBoot-9999.1"))
    }

    // MARK: The vault

    func testSaveHarvestedFilesTheTicketWithProvenance() async throws {
        let bank = TicketBank(directory: tempDirectory())
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump().data)
        let identity = bank.identify(ticket)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try await bank.saveHarvested(ecid: Self.podECID, ticket: ticket, identity: identity,
                                               note: "harvested from NAND (asp_fw) on 27 Nov 2026", now: first)
        XCTAssertEqual(url.lastPathComponent, "13.4.8-17M61-from-nand.im4m")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, TicketVault.ecidName(Self.podECID))
        XCTAssertEqual(try Data(contentsOf: url), ticket.manifestDER)

        // Saving the same bytes again is a no-op; different bytes never overwrite.
        let again = try await bank.saveHarvested(ecid: Self.podECID, ticket: ticket, identity: identity, note: "again",
                                                 now: first.addingTimeInterval(60))
        XCTAssertEqual(again, url)
        var changed = ticket
        changed.manifestDER = Self.ticket().im4m + Data([0x00])
        let other = try await bank.saveHarvested(ecid: Self.podECID, ticket: changed, identity: identity, note: "later",
                                                 now: first.addingTimeInterval(120))
        XCTAssertEqual(other.lastPathComponent, "13.4.8-17M61-2-from-nand.im4m")
        XCTAssertEqual(try Data(contentsOf: url), ticket.manifestDER, "the first file is untouched")

        let ledger = await TicketLedgerStore(directory: bank.directory).load()
        let harvested = ledger.harvestedEntries(ecid: Self.podECID)
        XCTAssertEqual(harvested.count, 2)
        XCTAssertEqual(harvested[0].source, .nand)
        XCTAssertEqual(harvested[0].provenance, "harvested from NAND (asp_fw) on 27 Nov 2026")
        XCTAssertEqual(harvested[0].fileName, "13.4.8-17M61-from-nand.im4m")
        XCTAssertEqual(harvested[0].build, "17M61")
        XCTAssertEqual(harvested[0].validated, true)
        XCTAssertEqual(harvested[0].savedAt, first, "a repeat save keeps the first date and provenance")
        XCTAssertEqual(harvested[0].lastCheckedAt, first.addingTimeInterval(60))
        XCTAssertEqual(harvested[1].provenance, "later")
        XCTAssertTrue(ledger.stillSigning.isEmpty, "a harvested ticket says nothing about what Apple signs")
        XCTAssertNil(ledger.entry(ecid: Self.podECID, build: "17M61"), "it never sits where a TSS answer would")

        // The vault's own listing and the overview show it, with its provenance.
        let vault = TicketVault(directory: bank.directory, tsschecker: URL(fileURLWithPath: "/nonexistent/tsschecker"))
        XCTAssertEqual(vault.savedTickets(ecid: Self.podECID), ["13.4.8-17M61-2-from-nand.im4m", "13.4.8-17M61-from-nand.im4m"])
        let overview = await bank.overview()
        let pod = try XCTUnwrap(overview.pods.first)
        XCTAssertEqual(pod.builds, [], "no TSS ticket")
        XCTAssertEqual(pod.harvested.count, 2)
        XCTAssertEqual(pod.harvested[1], "13.4.8 (17M61) — harvested from NAND (asp_fw) on 27 Nov 2026")
        XCTAssertEqual(overview.harvestedCount, 2)
        XCTAssertEqual(overview.ticketCount, 0)
        XCTAssertTrue(overview.problems.isEmpty)
    }

    func testSaveHarvestedRefusesAnotherPodsTicketAndAnUnknownECID() async throws {
        let bank = TicketBank(directory: tempDirectory())
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump(ecid: Self.otherECID).data)
        do {
            _ = try await bank.saveHarvested(ecid: Self.podECID, ticket: ticket, build: "17M61", note: "x")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BootChainImage.Failure, .ecidMismatch(expected: Self.podECID, found: Self.otherECID))
        }
        do {
            _ = try await bank.saveHarvested(ecid: 0, ticket: ticket, build: "17M61", note: "x")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? TicketBank.SaveFailure, .noECID)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bank.folder(ecid: Self.podECID).path), "nothing was written")
        XCTAssertEqual(bank.harvestedFiles(ecid: Self.podECID), [])
    }

    func testUnknownBuildFileNameAndRecoveryTicket() async throws {
        let bank = TicketBank(directory: tempDirectory())
        let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: Self.dump(iBootVersion: "iBoot-15391.80.1").data)
        let url = try await bank.saveHarvested(ecid: Self.podECID, ticket: ticket, build: nil, note: "harvested from NAND (asp_fw) on 27 Nov 2026")
        XCTAssertEqual(url.lastPathComponent, "unknown-iBoot-15391.80.1-from-nand.im4m")
        let parsed = TicketBank.versionAndBuild(fileName: url.lastPathComponent)
        XCTAssertEqual(parsed.version, "unknown")
        XCTAssertEqual(parsed.build, "iBoot-15391.80.1")

        let recovery = try await bank.saveRecoveryTicket(ecid: Self.podECID, der: Self.ticket().im4m,
                                                         note: "read from the Recovery volume on 27 Nov 2026")
        XCTAssertEqual(recovery.lastPathComponent, "recovery-apticket.der")
        do {
            _ = try await bank.saveRecoveryTicket(ecid: Self.otherECID, der: Self.ticket().im4m, note: "x")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BootChainImage.Failure, .ecidMismatch(expected: Self.otherECID, found: Self.podECID))
        }

        let overview = await bank.overview()
        let pod = try XCTUnwrap(overview.pods.first)
        XCTAssertEqual(pod.harvested, ["Recovery volume ticket — read from the Recovery volume on 27 Nov 2026",
                                       "unknown build, iBoot-15391.80.1 — harvested from NAND (asp_fw) on 27 Nov 2026"])
        XCTAssertEqual(TicketBank.versionAndBuild(fileName: "18.3-22K557.shsh2").build, "22K557")
    }

    // MARK: SysCfg backup files

    func testSysCfgBackupFileVerdicts() {
        let blob = SysCfgTests.makeBlob(serial: "BCKP00001", wifi: [1, 2, 3, 4, 5, 6], bt: [6, 5, 4, 3, 2, 1])
        let container = blob + Data(repeating: 0, count: SysCfgBackupFile.containerLength - blob.count)
        XCTAssertEqual(container.count, 131_072)
        XCTAssertEqual(SysCfgBackupFile.inspect(Data()), .empty)
        XCTAssertEqual(SysCfgBackupFile.inspect(container), .container)
        var element = Data(repeating: 0xEE, count: SysCfgBackupFile.containerOffsetInElement)
        element += container
        XCTAssertEqual(element.count, 0x24000)
        XCTAssertEqual(SysCfgBackupFile.inspect(element), .fullElement)
        XCTAssertEqual(SysCfgBackupFile.container(in: element), container)
        XCTAssertEqual(SysCfgBackupFile.inspect(Data(repeating: 0, count: 131_072)), .unknown(131_072), "right size, no signature")
        XCTAssertEqual(SysCfgBackupFile.inspect(Data(repeating: 0, count: 5)), .unknown(5))
        XCTAssertEqual(SysCfgBackupFile.inspect(container + Data([0])), .unknown(131_073))
        XCTAssertFalse(SysCfgBackupFile.Verdict.empty.isUsable)
        XCTAssertTrue(SysCfgBackupFile.Verdict.container.isUsable)
        XCTAssertTrue(SysCfgBackupFile.Verdict.container.summary.contains("first 0x4000"))
        XCTAssertTrue(SysCfgBackupFile.Verdict.empty.summary.contains("0 bytes"))
        XCTAssertNil(SysCfgBackupFile.container(in: Data()))
    }

    // MARK: Media by name

    static let ioregOutput = """
        +-o disk0  <class IOMedia, id 0x100000301, registered, matched, active, busy 0 (12 ms), retain 11>     "BSD Name" = "disk0"
          +-o Container@1  <class IOMedia, id 0x100000311, registered, matched, active, busy 0 (3 ms), retain 9>     "BSD Name" = "disk0s1"
          +-o RecoveryOSContainer@2  <class IOMedia, id 0x100000312, registered, matched, active, busy 0 (3 ms), retain 9>     "BSD Name" = "disk0s2"
        +-o Recovery@1  <class AppleAPFSVolume, id 0x100000390, registered, matched, active, busy 0 (0 ms), retain 8>     "BSD Name" = "disk1s1"
        +-o System@1  <class AppleAPFSVolume, id 0x100000381, registered, matched, active, busy 0 (0 ms), retain 8>     "BSD Name" = "disk2s1"
        +-o Data@2  <class AppleAPFSVolume, id 0x100000382, registered, matched, active, busy 0 (0 ms), retain 8>     "BSD Name" = "disk2s2"
        +-o Update@3  <class AppleAPFSVolume, id 0x100000383, registered, matched, active, busy 0 (0 ms), retain 8>     "BSD Name" = "disk2s3"
        | +-o Apple Firmware Media  <class IOMedia, id 0x100000320, registered, matched, active, busy 0 (0 ms), retain 7>     "BSD Name" = "disk3"
        | +-o Apple LLB Media  <class IOMedia, id 0x100000321, registered, matched, active, busy 0 (0 ms), retain 7>     "BSD Name" = "disk4"
        | +-o Apple PanicLog Media  <class IOMedia, id 0x100000322, registered, matched, active, busy 0 (0 ms), retain 7>     "BSD Name" = "disk5"
        """

    func testMediaAreResolvedByNameNeverByNumber() {
        let media = BootChainMedia.parse(Self.ioregOutput)
        XCTAssertEqual(media.nodes.count, 10)
        XCTAssertEqual(media.firmware, "disk3")
        XCTAssertEqual(media.llb, "disk4")
        XCTAssertEqual(media.panicLog, "disk5")
        XCTAssertEqual(media.recoveryVolume, "disk1s1")
        XCTAssertEqual(media.dataVolume, "disk2s2")
        XCTAssertEqual(media.nodes.first { $0.bsdName == "disk1s1" }?.className, "AppleAPFSVolume")
        XCTAssertEqual(media.nodes.first { $0.bsdName == "disk0s2" }?.name, "RecoveryOSContainer", "a container is not the volume")

        // The 17M61 layout: no Recovery container at all.
        let old = BootChainMedia.parse("""
            +-o Apple Firmware Media  <class IOMedia, id 0x1, registered>   "BSD Name" = "disk2"
            +-o Apple LLB Media  <class IOMedia, id 0x2, registered>   "BSD Name" = "disk3"
            +-o Apple PanicLog Media  <class IOMedia, id 0x3, registered>   "BSD Name" = "disk4"
            +-o System@1  <class AppleAPFSVolume, id 0x4>   "BSD Name" = "disk1s1"
            +-o Data@2  <class AppleAPFSVolume, id 0x5>   "BSD Name" = "disk1s2"
            """)
        XCTAssertNil(old.recoveryVolume)
        XCTAssertEqual(old.firmware, "disk2")
        XCTAssertEqual(old.dataVolume, "disk1s2")
        XCTAssertTrue(BootChainMedia.parse("garbage\nmore garbage").nodes.isEmpty)
        XCTAssertNil(BootChainMedia.parse("+-o Recovery  <class IOMedia>  \"BSD Name\" = \"disk7\"").recoveryVolume,
                     "a whole disk is never offered for a mount, whatever it is called")
    }

    // MARK: The controller, with a fake pod

    /// Answers the controller's commands the way the ramdisk would.
    final class FakePodShell: RamdiskShell, @unchecked Sendable {
        var areas: [String: Data]          // "/dev/rdisk3" -> bytes
        var ioreg: String
        var recoveryTicket: Data?
        var mountFails = false
        private let lock = NSLock()
        private(set) var commands: [String] = []

        init(areas: [String: Data], ioreg: String, recoveryTicket: Data?) {
            self.areas = areas; self.ioreg = ioreg; self.recoveryTicket = recoveryTicket
        }

        private func note(_ command: String) { lock.lock(); commands.append(command); lock.unlock() }

        func run(_ command: String) async throws -> String {
            note(command)
            if command.contains("ioreg") { return ioreg }
            if command.contains("HPDEV") {
                let device = command.components(separatedBy: " ").first { $0.hasPrefix("/dev/") } ?? ""
                return areas[device] != nil ? "HPDEV=present\n" : "HPDEV=missing\n"
            }
            if command.contains("mount_apfs") {
                XCTAssertTrue(command.contains("-o ro"), "the Recovery volume is only ever mounted read-only")
                XCTAssertFalse(command.contains("disk2s2"), "never the Data volume")
                if mountFails { return "mount_apfs: volume could not be mounted: Operation not permitted\nHPMOUNT=failed\n" }
                guard let recoveryTicket else { return "HPMOUNT=ok\nHPTICKET=missing\nboot\n" }
                return "HPMOUNT=ok\nHPTICKET=present\nHPSIZE=\(recoveryTicket.count)\n"
            }
            if command.contains("umount") { return "HPUMOUNT=0\n" }
            return ""
        }

        func dumpBinary(_ command: String) async throws -> Data {
            note(command)
            if command.contains("apticket.der") { return recoveryTicket ?? Data() }
            guard let device = command.components(separatedBy: " ").first(where: { $0.hasPrefix("if=") })?.dropFirst(3),
                  let skip = command.components(separatedBy: " ").first(where: { $0.hasPrefix("skip=") }).flatMap({ Int($0.dropFirst(5)) }),
                  command.contains("count=1"), command.contains("bs=1m") else {
                XCTFail("unexpected read: \(command)"); return Data()
            }
            guard let data = areas[String(device)] else { return Data() }
            let chunk = 1 << 20
            let start = min(skip * chunk, data.count)
            let end = min(start + chunk, data.count)
            return data.subdata(in: start..<end)
        }
    }

    struct Booter: RamdiskBooter {
        let pod: BootedPod
        func boot(ecid: UInt64, onLog: @escaping @Sendable (String) -> Void) async throws -> BootedPod { pod }
    }

    func testControllerBacksUpEveryAreaHarvestsTheTicketAndReadsTheRecoveryOne() async throws {
        let dump = Self.dump(leading: 0)
        var firmware = dump.data
        firmware += Data(repeating: 0, count: (2 << 20) - firmware.count)   // 2 MiB area: two full chunks, then nothing
        let llb = Data(Self.img4(Self.im4p(type: "illb", description: "iBoot-5540.140.12", payload: Data(repeating: 0x1B, count: 4000)),
                                 manifest: dump.manifest, restoreInfo: Self.im4r(nonce: [1, 2, 3, 4, 5, 6, 7, 8])))
            + Data(repeating: 0, count: 100_000)
        let recovery = FakeTicket(ecid: Self.podECID, digests: ["ibec": Data(repeating: 0xEC, count: 20)]).im4m
        let shell = FakePodShell(areas: ["/dev/rdisk3": firmware, "/dev/rdisk4": llb],   // no rdisk5: the panic log read fails
                                 ioreg: Self.ioregOutput, recoveryTicket: recovery)
        let sysCfg = SysCfgTests.makeBlob(serial: "BCKP00001", wifi: [1, 2, 3, 4, 5, 6], bt: [6, 5, 4, 3, 2, 1])
        let pod = BootedPod(transport: FakeSysCfgTransport(seed: sysCfg), shell: shell, teardown: {})
        let bank = TicketBank(directory: tempDirectory())
        let controller = BootChainBackupController(booter: Booter(pod: pod), bank: bank)
        let phases = Recorder<SysCfgPhase>()
        let log = Recorder<String>()

        guard case .ok(let backup) = await controller.run(ecid: Self.podECID, onPhase: { phases.add($0) }, onLog: { log.add($0) }) else {
            return XCTFail("expected a backup")
        }
        XCTAssertEqual(phases.all, [.unlocking, .bootingRamdisk, .working, .done])
        XCTAssertEqual(backup.serial, "BCKP00001")
        XCTAssertEqual(backup.ecid, Self.podECID)
        XCTAssertFalse(backup.ecidFromTicketOnly)

        let fw = try XCTUnwrap(backup.firmware)
        XCTAssertEqual(fw.device, "/dev/rdisk3", "resolved by IOMedia name, not the historical disk2")
        XCTAssertEqual(fw.bytes, firmware)
        XCTAssertEqual(fw.sha1, FirmwareHash.hex(FirmwareHash.sha1(firmware)))
        XCTAssertFalse(fw.readFailed)
        XCTAssertEqual(backup.llb?.device, "/dev/rdisk4")
        XCTAssertEqual(backup.llb?.bytes, llb)
        let panic = try XCTUnwrap(backup.panicLog)
        XCTAssertTrue(panic.readFailed, "0 bytes is a failed read")
        XCTAssertTrue(panic.note?.contains("read failed") == true || panic.note?.contains("READ FAILED") == true)
        XCTAssertEqual(panic.device, "/dev/rdisk5")

        XCTAssertEqual(backup.containers.map(\.payloadType), ["ibot", "dtre"])
        XCTAssertEqual(backup.harvested?.manifestDER, dump.manifest)
        XCTAssertEqual(backup.ticketECIDMatches, true)
        XCTAssertEqual(backup.identity?.build, "17M61")
        XCTAssertEqual(backup.iBootVersion, "iBoot-5540.140.12")
        XCTAssertTrue(backup.harvestedIsBankable)
        XCTAssertEqual(backup.recoveryTicket, recovery)
        XCTAssertEqual(backup.recoveryDevice, "/dev/disk1s1")

        // Reads were bounded 1 MiB chunks, with no unbounded dd anywhere.
        let reads = shell.commands.filter { $0.contains("dd if=") }
        XCTAssertEqual(reads.count, 3 + 1 + 0, "asp_fw: 2 full chunks + 1 empty; asp_llb: 1 short chunk; paniclog: device missing, never read")
        XCTAssertTrue(reads.allSatisfy { $0.contains("count=1") && $0.contains("bs=1m") })
        XCTAssertFalse(shell.commands.contains { $0.contains("ioreg -l") })
        let mounts = shell.commands.filter { $0.contains("mount_apfs") }
        XCTAssertEqual(mounts.count, 1)
        XCTAssertTrue(mounts[0].contains("/dev/disk1s1"))
        XCTAssertEqual(shell.commands.filter { $0.contains("umount /mnt3 2>&1") }.count, 1, "unmounted exactly once afterwards")

        // The log says what the bench expects to read.
        let lines = log.all.joined(separator: "\n")
        XCTAssertTrue(lines.contains("asp_fw: 2,097,152 bytes"), lines)
        XCTAssertTrue(lines.contains("ticket: ECID matches, build 13.4.8 (17M61)"), lines)
        XCTAssertTrue(lines.contains("paniclog: READ FAILED"), lines)
        XCTAssertTrue(lines.contains("recovery ticket: \(recovery.count) bytes"), lines)
        XCTAssertFalse(lines.contains(TicketVault.ecidName(Self.podECID)), "the ECID is never printed in full")

        // Saved on the Mac: the dumps, the recovery ticket and a manifest.
        let out = tempDirectory()
        let written = try backup.write(to: out, appVersion: "test")
        let names = Set(written.map(\.lastPathComponent))
        XCTAssertEqual(names, ["asp_fw.bin", "asp_llb.bin", "recovery-apticket.der", "manifest.json"], "a failed read writes no file")
        XCTAssertTrue(written[0].deletingLastPathComponent().lastPathComponent.hasPrefix("bootchain-BCKP00001-"))
        let manifest = try JSONDecoder.iso.decode(BootChainBackup.Manifest.self,
                                                  from: Data(contentsOf: written.first { $0.lastPathComponent == "manifest.json" }!))
        XCTAssertEqual(manifest.serial, "BCKP00001")
        XCTAssertEqual(manifest.ecid, TicketVault.ecidName(Self.podECID))
        XCTAssertEqual(manifest.items.map(\.name), ["asp_fw", "asp_llb", "paniclog"])
        XCTAssertEqual(manifest.items[2].readFailed, true)
        XCTAssertNil(manifest.items[2].file)
        XCTAssertEqual(manifest.ticket?.build, "17M61")
        XCTAssertEqual(manifest.ticket?.ecidMatchesPod, true)
        XCTAssertEqual(manifest.containers.first?.restoreInfoLength, 37)
        XCTAssertEqual(manifest.recoveryTicketBytes, recovery.count)
        XCTAssertEqual(manifest.appVersion, "test")
    }

    func testControllerOnAPreBootedPodTakesTheECIDFromTheTicketAndSurvivesAMountFailure() async throws {
        let dump = Self.dump(ecid: Self.otherECID, leading: 0)
        let shell = FakePodShell(areas: ["/dev/rdisk3": dump.data, "/dev/rdisk4": Data(repeating: 0x11, count: 10)],
                                 ioreg: Self.ioregOutput, recoveryTicket: nil)
        shell.mountFails = true
        let pod = BootedPod(transport: FakeSysCfgTransport(seed: Data()), shell: shell, teardown: {})
        let controller = BootChainBackupController(booter: Booter(pod: pod))
        let log = Recorder<String>()
        guard case .ok(let backup) = await controller.run(ecid: 0, onLog: { log.add($0) }) else { return XCTFail("expected a backup") }
        XCTAssertNil(backup.serial)
        XCTAssertEqual(backup.ecid, Self.otherECID)
        XCTAssertTrue(backup.ecidFromTicketOnly)
        XCTAssertNil(backup.ticketECIDMatches)
        XCTAssertTrue(backup.harvestedIsBankable)
        XCTAssertNil(backup.recoveryTicket)
        XCTAssertTrue(backup.notes.contains { $0.contains("couldn't be mounted read-only") })
        XCTAssertFalse(shell.commands.contains { $0.contains("umount /mnt3 2>&1") }, "nothing to unmount after a refused mount")
        XCTAssertTrue(backup.folderName.hasPrefix("bootchain-" + TicketVault.ecidName(Self.otherECID)))
    }

    func testControllerRefusesToBankAnotherPodsTicketAndFailsWhenNothingReads() async throws {
        let dump = Self.dump(ecid: Self.otherECID, leading: 0)
        let shell = FakePodShell(areas: ["/dev/rdisk3": dump.data], ioreg: Self.ioregOutput, recoveryTicket: nil)
        let pod = BootedPod(transport: FakeSysCfgTransport(seed: Data()), shell: shell, teardown: {})
        let log = Recorder<String>()
        guard case .ok(let backup) = await BootChainBackupController(booter: Booter(pod: pod)).run(ecid: Self.podECID, onLog: { log.add($0) }) else {
            return XCTFail("expected a backup")
        }
        XCTAssertEqual(backup.ticketECIDMatches, false)
        XCTAssertFalse(backup.harvestedIsBankable)
        XCTAssertTrue(log.all.contains { $0.contains("ECID does NOT match this pod") })
        XCTAssertTrue(backup.llb?.readFailed == true)

        // No readable area at all: a failure, not an empty backup.
        let dead = FakePodShell(areas: [:], ioreg: "", recoveryTicket: nil)
        let deadPod = BootedPod(transport: FakeSysCfgTransport(seed: Data()), shell: dead, teardown: {})
        let controller = BootChainBackupController(booter: Booter(pod: deadPod))
        guard case .failed(let message) = await controller.run(ecid: Self.podECID) else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.contains("0 bytes"), message)
        XCTAssertTrue(message.contains("UNVERIFIED"), "the numbered fallback was flagged: \(message)")
        XCTAssertFalse(dead.commands.contains { $0.contains("mount_apfs") }, "no name, no mount — ever")
    }
}
