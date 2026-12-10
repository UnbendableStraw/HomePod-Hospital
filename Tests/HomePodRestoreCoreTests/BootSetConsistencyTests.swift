import XCTest
@testable import HomePodRestoreCore

/// Refusing a boot set assembled out of more than one build.
///
/// The version strings here are real ones, read out of Apple's own files:
/// audioOS 18.3 (22K557) stamps `iBoot-11881.80.57` on all four of LLB, iBoot,
/// iBSS and iBEC, and 13.4.8 (17M61) stamps `iBoot-5540.140.12` on all four.
/// That is what makes a mixture detectable before anything is written.
final class BootSetConsistencyTests: XCTestCase {

    private func object(_ name: String, _ fourcc: String, _ version: String?,
                        ticket: String? = nil, amnm: Bool = false) -> BootObject {
        BootObject(name: name, fourcc: fourcc, version: version,
                   ticketDigest: ticket, allowsMixAndMatch: amnm)
    }

    private let oneEightThree = "iBoot-11881.80.57"
    private let thirteenFourEight = "iBoot-5540.140.12"

    // MARK: families

    func testFamilyComesFromTheVersionString() {
        XCTAssertEqual(BootObjectFamily.from(description: oneEightThree)?.name, "iBoot")
        XCTAssertEqual(BootObjectFamily.from(description: "EmbeddedDeviceTrees-9682.80.53")?.name,
                       "EmbeddedDeviceTrees")
        XCTAssertEqual(BootObjectFamily.from(description: "KernelCacheBuilder_release-2931.60.50")?.name,
                       "KernelCacheBuilder_release")
        // A ramdisk says "Unknown"; SEP firmware carries a hex blob. Neither
        // is a version, and guessing a family from them would be worse than
        // skipping them.
        XCTAssertNil(BootObjectFamily.from(description: "Unknown"))
        XCTAssertNil(BootObjectFamily.from(description: nil))
        XCTAssertNil(BootObjectFamily.from(description: "ff86cbb5e06c30302e1604696d706c31"))
    }

    // MARK: a set that is one set

    func testAGenuineBuildPasses() {
        let set = [
            object("LLB", "illb", oneEightThree, ticket: "aaaa"),
            object("iBoot", "ibot", oneEightThree, ticket: "aaaa"),
            object("iBSS", "ibss", oneEightThree, ticket: "aaaa"),
            object("iBEC", "ibec", oneEightThree, ticket: "aaaa"),
            object("DeviceTree", "dtre", "EmbeddedDeviceTrees-9682.80.53", ticket: "aaaa"),
            object("SEP", "sepi", "ff86cbb5e06c30302e16", ticket: "aaaa"),
            object("RestoreRamDisk", "rdsk", "Unknown", ticket: "aaaa"),
        ]
        XCTAssertTrue(BootSetConsistency.check(set).isEmpty)
        XCTAssertNil(BootSetConsistency.refusal(for: set, delivery: .flash, action: "This restore"))
        XCTAssertNil(BootSetConsistency.note(for: set, delivery: .usbDFU))
    }

    /// The objects inside an .ipsw are unsigned — idevicerestore personalises
    /// them at restore time — so "no ticket at all" must not read as a mismatch.
    func testUnsignedObjectsAreNotATicketMismatch() {
        let set = [object("LLB", "illb", oneEightThree), object("iBoot", "ibot", oneEightThree)]
        XCTAssertTrue(BootSetConsistency.check(set).isEmpty)
    }

    // MARK: a set that is two sets

    func testTwoIBootBuildsAreRefusedAndBothAreNamed() {
        let set = [
            object("LLB", "illb", thirteenFourEight),
            object("iBoot", "ibot", oneEightThree),
        ]
        let problems = BootSetConsistency.check(set)
        XCTAssertEqual(problems.count, 1)
        XCTAssertEqual(problems.first?.kind, .componentVersion)
        let refusal = try! XCTUnwrap(BootSetConsistency.refusal(for: set, delivery: .flash,
                                                                action: "This restore"))
        // Both builds by name, and the plain statement that this is hardware.
        XCTAssertTrue(refusal.contains(thirteenFourEight))
        XCTAssertTrue(refusal.contains(oneEightThree))
        XCTAssertTrue(refusal.contains("rejected by the hardware"))
        XCTAssertTrue(refusal.contains("before anything was written"))
    }

    /// The hardware compares IM4M digests, so the same build signed with two
    /// tickets is a mismatch too.
    func testTwoTicketsAreRefusedEvenWithinOneBuild() {
        let set = [
            object("LLB", "illb", oneEightThree, ticket: "1111111111"),
            object("iBoot", "ibot", oneEightThree, ticket: "2222222222"),
        ]
        let problems = BootSetConsistency.check(set)
        XCTAssertEqual(problems.map(\.kind), [.ticket])
        XCTAssertNotNil(BootSetConsistency.refusal(for: set, delivery: .flash, action: "This restore"))
    }

    /// AMNM is the one property that waives pinning. No genuine HomePod ticket
    /// we hold carries it — but if one did, the check has to honour it.
    func testAMNMWaivesTheTicketCheck() {
        let set = [
            object("LLB", "illb", oneEightThree, ticket: "1111111111"),
            object("iBoot", "ibot", oneEightThree, ticket: "2222222222", amnm: true),
        ]
        XCTAssertTrue(BootSetConsistency.check(set).isEmpty)
    }

    // MARK: delivery

    /// Over USB the ROM exempts the image it loads, which is what lets the
    /// DIAGS boot drive an 11.2 kernelcache with 18.3 boot loaders on purpose.
    /// A mixture there is a note, never a stop.
    func testAMixtureOverUSBIsANoteNotARefusal() {
        let set = [
            object("iBSS.img4", "ibss", oneEightThree),
            object("iBoot.img4", "ibot", thirteenFourEight),
        ]
        XCTAssertNil(BootSetConsistency.refusal(for: set, delivery: .usbDFU, action: "This boot"))
        let note = try! XCTUnwrap(BootSetConsistency.note(for: set, delivery: .usbDFU))
        XCTAssertTrue(note.contains("Over USB that is allowed"))
        XCTAssertTrue(note.contains("written to flash"))
    }

    func testTheRefusalPointsAtTheCatalogEntryThatExplainsIt() {
        let issue = try! XCTUnwrap(ErrorCatalog.issue(id: BootSetConsistency.issueID))
        XCTAssertEqual(issue.severity, .fatal)
        XCTAssertEqual(issue.category, .firmware)
        // Raised by the preflight, so it must never match a log line.
        XCTAssertTrue(issue.patterns.isEmpty)
        XCTAssertTrue(ErrorCatalog.matches(in: "anything at all").allSatisfy { $0.id != issue.id })
    }

    // MARK: reading an object

    /// Builds the smallest thing the reader has to accept: an IMG4 holding an
    /// IM4P and a ticket box. Written here rather than with IMG4Wrap so the
    /// test covers the reader on its own.
    private func img4(fourcc: String, description: String, ticket: Data?) -> Data {
        func len(_ n: Int) -> [UInt8] {
            if n < 0x80 { return [UInt8(n)] }
            var bytes: [UInt8] = []
            var v = n
            while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
            return [UInt8(0x80 | bytes.count)] + bytes
        }
        func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag] + len(body.count) + body }
        func ia5(_ s: String) -> [UInt8] { tlv(0x16, Array(s.utf8)) }
        var im4p = ia5("IM4P") + ia5(fourcc) + ia5(description) + tlv(0x04, [1, 2, 3, 4])
        im4p = tlv(0x30, im4p)
        var body = ia5("IMG4") + im4p
        if let ticket { body += tlv(0xA0, [UInt8](ticket)) }
        return Data(tlv(0x30, body))
    }

    func testReadsAnIM4PInsideAnIMG4() throws {
        let ticket = Data(repeating: 0x5A, count: 64)
        let object = try XCTUnwrap(BootObjectReader.object(named: "iBoot.img4",
                                                          from: img4(fourcc: "ibot",
                                                                     description: oneEightThree,
                                                                     ticket: ticket)))
        XCTAssertEqual(object.fourcc, "ibot")
        XCTAssertEqual(object.version, oneEightThree)
        XCTAssertEqual(object.ticketDigest, FirmwareHash.hex(FirmwareHash.sha1(ticket)))
        XCTAssertFalse(object.allowsMixAndMatch)
        XCTAssertEqual(object.family?.name, "iBoot")
    }

    func testReadsALooseIM4PWithNoTicket() throws {
        let data = img4(fourcc: "illb", description: thirteenFourEight, ticket: nil)
        let object = try XCTUnwrap(BootObjectReader.object(named: "LLB.im4p", from: data))
        XCTAssertEqual(object.fourcc, "illb")
        XCTAssertNil(object.ticketDigest)
    }

    func testRejectsBytesThatArentAnIMG4() {
        XCTAssertNil(BootObjectReader.object(named: "x", from: Data("not DER at all".utf8)))
        XCTAssertNil(BootObjectReader.object(named: "x", from: Data()))
    }

    /// Two files from the same signing run share one IM4M, so their digests
    /// come out equal — the property the hardware's memcmp relies on.
    func testTwoObjectsFromOneSigningRunShareATicketDigest() throws {
        let ticket = Data(repeating: 0x31, count: 128)
        let llb = try XCTUnwrap(BootObjectReader.object(named: "LLB",
                                                        from: img4(fourcc: "illb", description: oneEightThree, ticket: ticket)))
        let iboot = try XCTUnwrap(BootObjectReader.object(named: "iBoot",
                                                          from: img4(fourcc: "ibot", description: oneEightThree, ticket: ticket)))
        XCTAssertEqual(llb.ticketDigest, iboot.ticketDigest)
        XCTAssertTrue(BootSetConsistency.check([llb, iboot]).isEmpty)
    }
}
