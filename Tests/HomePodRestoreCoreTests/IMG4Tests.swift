import XCTest
@testable import HomePodRestoreCore

/// Writes the little bit of DER the tickets use, so the tests can build a
/// ticket of their own instead of carrying one of Apple's around. Apple's
/// tickets are tied to a pod's ECID and never belong in a repository.
enum DERWriter {
    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var value = n
        while value > 0 { bytes.insert(UInt8(value & 0xFF), at: 0); value >>= 8 }
        return [UInt8(0x80 | bytes.count)] + bytes
    }

    static func tlv(_ tag: [UInt8], _ content: [UInt8]) -> [UInt8] { tag + length(content.count) + content }
    static func ia5(_ text: String) -> [UInt8] { tlv([0x16], Array(text.utf8)) }
    static func sequence(_ content: [UInt8]) -> [UInt8] { tlv([0x30], content) }
    static func set(_ content: [UInt8]) -> [UInt8] { tlv([0x31], content) }
    static func boolean(_ value: Bool) -> [UInt8] { tlv([0x01], [value ? 0xFF : 0x00]) }
    static func octet(_ data: Data) -> [UInt8] { tlv([0x04], [UInt8](data)) }

    static func integer(_ value: UInt64) -> [UInt8] {
        var bytes: [UInt8] = []
        var rest = value
        while rest > 0 { bytes.insert(UInt8(rest & 0xFF), at: 0); rest >>= 8 }
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv([0x02], bytes)
    }

    /// `0xFF` + the four-character name as a base-128 private tag number.
    static func privateTag(_ name: String) -> [UInt8] {
        var value: UInt64 = 0
        for byte in Array(name.utf8) { value = (value << 8) | UInt64(byte) }
        var digits: [UInt8] = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            digits.insert(UInt8((rest & 0x7F) | 0x80), at: 0)
            rest >>= 7
        }
        return [0xFF] + digits
    }

    /// `PRIVATE name { SEQUENCE { IA5 name, value } }` — one property.
    static func property(_ name: String, _ value: [UInt8]) -> [UInt8] {
        tlv(privateTag(name), sequence(ia5(name) + value))
    }

    /// `PRIVATE name { SEQUENCE { IA5 name, SET { … } } }` — a group of them.
    static func group(_ name: String, _ children: [[UInt8]]) -> [UInt8] {
        tlv(privateTag(name), sequence(ia5(name) + set(children.flatMap { $0 })))
    }
}

/// A ticket like the ones tsschecker saves, built from nothing.
struct FakeTicket {
    var ecid: UInt64 = 0x0011_2233_4455_6677
    var boardID: UInt64 = 0x38
    var chipID: UInt64 = 0x7000
    var digests: [String: Data] = ["ibss": Data(repeating: 0xA1, count: 20),
                                   "illb": Data(repeating: 0xB2, count: 20)]
    var includeAMNM = false

    var im4m: Data {
        var properties: [[UInt8]] = [
            DERWriter.property("BNCH", DERWriter.octet(Data(repeating: 0xC3, count: 20))),
            DERWriter.property("BORD", DERWriter.integer(boardID)),
            DERWriter.property("CHIP", DERWriter.integer(chipID)),
            DERWriter.property("CPRO", DERWriter.boolean(true)),
            DERWriter.property("ECID", DERWriter.integer(ecid)),
            DERWriter.property("SDOM", DERWriter.integer(1)),
        ]
        if includeAMNM { properties.append(DERWriter.property("AMNM", DERWriter.boolean(true))) }
        var groups: [[UInt8]] = [DERWriter.group("MANP", properties)]
        for name in digests.keys.sorted() {
            groups.append(DERWriter.group(name, [
                DERWriter.property("DGST", DERWriter.octet(digests[name]!)),
                DERWriter.property("EPRO", DERWriter.boolean(true)),
            ]))
        }
        let body = DERWriter.set(DERWriter.group("MANB", groups))
        return Data(DERWriter.sequence(DERWriter.ia5("IM4M") + DERWriter.integer(0) + body
                                       + DERWriter.octet(Data(repeating: 0xEE, count: 256))
                                       + DERWriter.sequence(DERWriter.ia5("certificates would go here"))))
    }

    /// The plist tsschecker writes.
    var shsh2: Data {
        let plist: [String: Any] = ["@ServerVersion": "2.1.0", "ApImg4Ticket": im4m, "generator": "0x1111111111111111"]
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }
}

final class IMG4Tests: XCTestCase {
    // MARK: SHA-1

    func testSHA1KnownAnswers() {
        XCTAssertEqual(FirmwareHash.hex(FirmwareHash.sha1(Data())), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(FirmwareHash.hex(FirmwareHash.sha1(Data("abc".utf8))), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(FirmwareHash.hex(FirmwareHash.sha1(Data(String(repeating: "a", count: 1_000_000).utf8))),
                       "34aa973cd4c4daa4f61eeb2bdbad27316534016f")
    }

    /// The hand-written SHA-1 (used where CryptoKit isn't) has to agree with
    /// the platform one, including across block boundaries.
    func testPlainSHA1MatchesThePlatform() {
        for size in [0, 1, 55, 56, 63, 64, 65, 119, 120, 1_000, 100_000] {
            let data = Data((0..<size).map { UInt8(($0 * 37 + 11) & 0xFF) })
            XCTAssertEqual(FirmwareHash.hex(FirmwareHash.plainSHA1(data)),
                           FirmwareHash.hex(FirmwareHash.sha1(data)), "size \(size)")
        }
    }

    func testSHA1OfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sha1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data((0..<3_000_000).map { UInt8($0 & 0xFF) })
        try data.write(to: url)
        XCTAssertEqual(try FirmwareHash.sha1(contentsOf: url), FirmwareHash.sha1(data))
    }

    func testHexRoundTrip() {
        let data = Data([0x00, 0x01, 0xFE, 0xFF])
        XCTAssertEqual(FirmwareHash.hex(data), "0001feff")
        XCTAssertEqual(FirmwareHash.data(hex: "0001FEFF"), data)
        XCTAssertNil(FirmwareHash.data(hex: "abc"))
        XCTAssertNil(FirmwareHash.data(hex: "zz"))
    }

    // MARK: DER

    func testPrivateTagsCarryTheFourCharacterName() throws {
        let der = Data(DERWriter.property("ECID", DERWriter.integer(0x42)))
        let element = try DER.element(in: der)
        XCTAssertEqual(element.cls, .private)
        XCTAssertEqual(element.fourCC, "ECID")
        XCTAssertTrue(element.constructed)
        let sequence = try XCTUnwrap(try DER.children(of: element, in: der).first)
        let parts = try DER.children(of: sequence, in: der)
        XCTAssertEqual(DER.string(parts[0], in: der), "ECID")
        XCTAssertEqual(DER.integer(parts[1], in: der), 0x42)
        XCTAssertEqual(DER.property(parts[1], in: der), .integer(0x42))
    }

    func testLongFormLengthsAndOffsets() throws {
        let payload = Data(repeating: 0x5A, count: 500)
        let der = Data(DERWriter.sequence(DERWriter.octet(payload)))
        let root = try DER.element(in: der)
        XCTAssertEqual(root.range, 0..<der.count)
        let octet = try XCTUnwrap(try DER.children(of: root, in: der).first)
        XCTAssertEqual(DER.bytes(of: octet, in: der), payload)
        // tag + 0x82 + two length bytes, then the content
        XCTAssertEqual(DER.wholeBytes(of: octet, in: der).count, payload.count + 4)
        XCTAssertEqual(octet.range.lowerBound, 4, "after the sequence's own four-byte header")
        XCTAssertEqual(octet.content.lowerBound, 8)
    }

    func testTruncatedDERIsAnErrorAndNotACrash() {
        let full = Data(DERWriter.sequence(DERWriter.octet(Data(repeating: 1, count: 300))))
        for cut in [1, 2, 3, 10, 100, full.count - 1] {
            let partial = full.prefix(cut)
            XCTAssertThrowsError(try DER.children(of: DER.element(in: partial), in: partial), "cut at \(cut)")
        }
    }

    // MARK: Tickets

    func testTicketTellsUsWhichPodItIsFor() throws {
        let ticket = FakeTicket()
        let manifest = try IM4M.parse(ticket.im4m)
        XCTAssertEqual(manifest.ecid, 0x0011_2233_4455_6677)
        XCTAssertEqual(manifest.ecidName, "0011223344556677")
        XCTAssertEqual(manifest.boardID, 0x38)
        XCTAssertEqual(manifest.chipID, 0x7000)
        XCTAssertEqual(manifest.securityDomain, 1)
        XCTAssertEqual(manifest.isProduction, true)
        XCTAssertEqual(manifest.bootNonceHash?.count, 20)
        XCTAssertEqual(manifest.digest(of: "ibss"), Data(repeating: 0xA1, count: 20))
        XCTAssertEqual(manifest.digest(of: "illb"), Data(repeating: 0xB2, count: 20))
        XCTAssertNil(manifest.digest(of: "krnl"))
        XCTAssertTrue(manifest.tags.isSuperset(of: ["MANB", "MANP", "ECID", "BNCH", "DGST", "ibss", "illb"]))
    }

    /// AMNM is in none of the genuine HomePod tickets we hold. The app has to
    /// notice one that has it rather than quietly trusting it.
    func testAMNMIsNoticed() throws {
        XCTAssertFalse(try IM4M.parse(FakeTicket().im4m).hasAMNM)
        var odd = FakeTicket()
        odd.includeAMNM = true
        let manifest = try IM4M.parse(odd.im4m)
        XCTAssertTrue(manifest.hasAMNM)
        XCTAssertEqual(manifest.ecid, 0x0011_2233_4455_6677, "the rest of it still reads")
    }

    func testRubbishIsNotATicket() {
        XCTAssertThrowsError(try IM4M.parse(Data(repeating: 0, count: 64)))
        XCTAssertThrowsError(try IM4M.parse(Data(DERWriter.sequence(DERWriter.ia5("IMG4")))))
        XCTAssertThrowsError(try IM4M.parse(Data(DERWriter.sequence(DERWriter.ia5("IM4M") + DERWriter.integer(0)))))
    }

    func testReadingAShsh2File() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t-\(UUID().uuidString).shsh2")
        defer { try? FileManager.default.removeItem(at: url) }
        let ticket = FakeTicket()
        try ticket.shsh2.write(to: url)
        XCTAssertEqual(try SigningTicketFile.ticket(at: url), ticket.im4m)
        XCTAssertEqual(try SigningTicketFile.manifest(at: url).ecid, ticket.ecid)
        try Data("not a plist at all".utf8).write(to: url)
        XCTAssertThrowsError(try SigningTicketFile.ticket(at: url))
    }

    // MARK: IM4P

    /// Apple's BuildManifest `Digest` and a ticket's `DGST` are SHA-1 over the
    /// complete IM4P element — its tag and length included, not just the
    /// payload. Checked against Apple's own manifests for 17M61, 22K557 and
    /// 23J362 on 24 November 2026: every object in those builds matched, and
    /// the only mismatches were the two ra1nsn0w-patched boot loaders.
    func testIM4PDigestCoversTheWholeElement() throws {
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let im4p = Data(DERWriter.sequence(DERWriter.ia5("IM4P") + DERWriter.ia5("ibss")
                                           + DERWriter.ia5("iBoot-1234") + DERWriter.octet(payload)))
        let digest = try XCTUnwrap(IM4P.digest(in: im4p))
        XCTAssertEqual(digest, FirmwareHash.sha1(im4p), "the whole element, as it sits in the .im4p file")
        XCTAssertNotEqual(digest, FirmwareHash.sha1(payload), "not the payload on its own")
        XCTAssertEqual(IM4P.fourCC(in: im4p), "ibss")
        XCTAssertEqual(IM4P.elementRange(in: im4p), 0..<im4p.count)
    }

    /// Wrapping an object in an IMG4 with a ticket doesn't change its digest:
    /// the digest covers the IM4P inside, which is why the same object can be
    /// checked whether it came loose out of an OTA or wrapped for a boot.
    func testDigestIsTheSameWrappedOrLoose() throws {
        let payload = Data(repeating: 0x7E, count: 1000)
        let im4p = Data(DERWriter.sequence(DERWriter.ia5("IM4P") + DERWriter.ia5("ibec")
                                           + DERWriter.ia5("Unknown") + DERWriter.octet(payload)))
        let wrapped = IMG4Wrap.wrap(payload: payload, fourcc: "ibec", im4m: FakeTicket().im4m)
        XCTAssertEqual(IM4P.digest(in: wrapped), IM4P.digest(in: im4p))
        XCTAssertNotEqual(IM4P.digest(in: wrapped), FirmwareHash.sha1(wrapped), "not the container")
        XCTAssertEqual(IM4P.fourCC(in: wrapped), "ibec")
    }

    func testNotAnIM4PAtAll() {
        XCTAssertNil(IM4P.digest(in: Data("hello".utf8)))
        XCTAssertNil(IM4P.elementRange(in: Data()))
        XCTAssertNil(IM4P.fourCC(in: Data(DERWriter.sequence(DERWriter.ia5("IM4M")))))
    }
}
