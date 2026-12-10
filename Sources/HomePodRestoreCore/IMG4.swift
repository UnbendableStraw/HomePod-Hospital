import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - DER
//
// IMG4 files, the payloads inside them (IM4P) and Apple's signing tickets
// (IM4M) are all ASN.1 DER. Apple writes its four-character names twice: once
// as a private-class tag number ("MANB" is the private tag 0x4D414E42) and
// once as an IA5String inside the element. This reader is the small part of
// DER those files use — enough to read a ticket and to measure a payload.

/// One DER element. Offsets are counted from the start of the `Data` it was
/// read from, so they can be used with `DER.bytes(of:in:)`.
public struct DERElement: Sendable, Equatable {
    public enum Class: UInt8, Sendable { case universal = 0, application = 1, contextSpecific = 2, `private` = 3 }

    public var cls: Class
    public var constructed: Bool
    public var tag: UInt64
    /// Tag, length and content together — what a digest over "the complete TLV" covers.
    public var range: Range<Int>
    /// Just the content.
    public var content: Range<Int>

    public init(cls: Class, constructed: Bool, tag: UInt64, range: Range<Int>, content: Range<Int>) {
        self.cls = cls; self.constructed = constructed; self.tag = tag
        self.range = range; self.content = content
    }

    /// Apple's four-character name for a private tag ("MANB", "ibss"); nil for
    /// anything that isn't one.
    public var fourCC: String? {
        guard cls == .private, tag <= UInt64(UInt32.max) else { return nil }
        var bytes: [UInt8] = []
        for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((tag >> UInt64(shift)) & 0xFF)) }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    public var isSequence: Bool { cls == .universal && tag == 0x10 }
    public var isSet: Bool { cls == .universal && tag == 0x11 }
}

/// One value out of a ticket: `ECID` is an integer, `CPRO` a boolean,
/// `DGST` a string of bytes, `love` a piece of text.
public enum IM4Property: Sendable, Equatable {
    case integer(UInt64)
    case boolean(Bool)
    case bytes(Data)
    case text(String)

    public var integerValue: UInt64? { if case .integer(let v) = self { return v }; return nil }
    public var booleanValue: Bool? { if case .boolean(let v) = self { return v }; return nil }
    public var bytesValue: Data? { if case .bytes(let v) = self { return v }; return nil }
    public var textValue: String? { if case .text(let v) = self { return v }; return nil }
}

public enum DER {
    public enum Failure: Error, LocalizedError, Equatable {
        case truncated
        case unsupported(String)

        public var errorDescription: String? {
            switch self {
            case .truncated: return "The file ends in the middle of a DER structure."
            case .unsupported(let what): return "This file uses a DER encoding the app doesn't read (\(what))."
            }
        }
    }

    /// Reads the element that starts at `offset` (counted from the start of `data`).
    public static func element(in data: Data, at offset: Int = 0) throws -> DERElement {
        let base = data.startIndex
        func byte(_ i: Int) throws -> UInt8 {
            guard i >= 0, base + i < data.endIndex else { throw Failure.truncated }
            return data[base + i]
        }
        var i = offset
        let first = try byte(i); i += 1
        let cls = DERElement.Class(rawValue: first >> 6) ?? .universal
        let constructed = (first & 0x20) != 0
        var tag = UInt64(first & 0x1F)
        if tag == 0x1F {
            tag = 0
            var seen = 0
            while true {
                let b = try byte(i); i += 1
                tag = (tag << 7) | UInt64(b & 0x7F)
                seen += 1
                if (b & 0x80) == 0 { break }
                if seen >= 8 { throw Failure.unsupported("a tag number longer than eight bytes") }
            }
        }
        var length = 0
        let l0 = try byte(i); i += 1
        if (l0 & 0x80) != 0 {
            let count = Int(l0 & 0x7F)
            guard count > 0 else { throw Failure.unsupported("an indefinite length") }
            guard count <= 8 else { throw Failure.unsupported("a length longer than eight bytes") }
            for _ in 0..<count {
                let b = try byte(i); i += 1
                length = (length << 8) | Int(b)
                guard length >= 0 else { throw Failure.unsupported("a length that doesn't fit") }
            }
        } else {
            length = Int(l0)
        }
        guard base + i + length <= data.endIndex else { throw Failure.truncated }
        return DERElement(cls: cls, constructed: constructed, tag: tag,
                          range: offset..<(i + length), content: i..<(i + length))
    }

    /// The elements directly inside a constructed one.
    public static func children(of parent: DERElement, in data: Data) throws -> [DERElement] {
        guard parent.constructed else { return [] }
        var out: [DERElement] = []
        var i = parent.content.lowerBound
        while i < parent.content.upperBound {
            let child = try element(in: data, at: i)
            guard child.range.upperBound > i, child.range.upperBound <= parent.content.upperBound else {
                throw Failure.truncated
            }
            out.append(child)
            i = child.range.upperBound
        }
        return out
    }

    /// The bytes of an element's content.
    public static func bytes(of element: DERElement, in data: Data) -> Data {
        let base = data.startIndex
        return data[(base + element.content.lowerBound)..<(base + element.content.upperBound)]
    }

    /// The bytes of the whole element — tag, length and content.
    public static func wholeBytes(of element: DERElement, in data: Data) -> Data {
        let base = data.startIndex
        return data[(base + element.range.lowerBound)..<(base + element.range.upperBound)]
    }

    /// IA5String / PrintableString / UTF8String as text.
    public static func string(_ element: DERElement, in data: Data) -> String? {
        guard element.cls == .universal, [0x0C, 0x13, 0x16].contains(element.tag) else { return nil }
        return String(decoding: bytes(of: element, in: data), as: UTF8.self)
    }

    /// An unsigned INTEGER of up to eight bytes.
    public static func integer(_ element: DERElement, in data: Data) -> UInt64? {
        guard element.cls == .universal, element.tag == 0x02 else { return nil }
        var value: UInt64 = 0
        var used = 0
        for byte in bytes(of: element, in: data) {
            if used == 0 && byte == 0 { continue }   // the leading zero of a positive integer
            guard used < 8 else { return nil }
            value = (value << 8) | UInt64(byte)
            used += 1
        }
        return value
    }

    /// Whatever kind of value this element holds, if it is one the tickets use.
    public static func property(_ element: DERElement, in data: Data) -> IM4Property? {
        guard element.cls == .universal else { return nil }
        switch element.tag {
        case 0x01: return .boolean(bytes(of: element, in: data).first.map { $0 != 0 } ?? false)
        case 0x02: return integer(element, in: data).map { IM4Property.integer($0) }
        case 0x04, 0x03: return .bytes(bytes(of: element, in: data))
        case 0x0C, 0x13, 0x16: return string(element, in: data).map { IM4Property.text($0) }
        default: return nil
        }
    }
}

// MARK: - IM4M (a signing ticket's manifest)

/// What a signing ticket says: which pod it is for, and the digest it allows
/// for every firmware object. The layout is
/// `IM4M { "IM4M", version, SET { MANB { "MANB", SET { MANP { … }, ibss { … } … } } }, signature, certificates }`.
public struct IM4MManifest: Sendable, Equatable {
    /// The MANP properties: the pod this ticket is for.
    public var deviceProperties: [String: IM4Property] = [:]
    /// One entry per firmware object: "ibss" → ["DGST": .bytes(…), "EPRO": .boolean(true)].
    public var objects: [String: [String: IM4Property]] = [:]
    /// Every four-character name seen anywhere in the manifest.
    public var tags: Set<String> = []

    public init() {}

    public var ecid: UInt64? { deviceProperties["ECID"]?.integerValue }
    public var boardID: UInt32? { deviceProperties["BORD"]?.integerValue.flatMap { UInt32(exactly: $0) } }
    public var chipID: UInt32? { deviceProperties["CHIP"]?.integerValue.flatMap { UInt32(exactly: $0) } }
    public var securityDomain: UInt32? { deviceProperties["SDOM"]?.integerValue.flatMap { UInt32(exactly: $0) } }
    public var isProduction: Bool? { deviceProperties["CPRO"]?.booleanValue }
    /// BNCH: the SHA-1 of the boot nonce this ticket was made for. On the A8's
    /// flash boot path the boot ROM only compares it when the image carries a
    /// BNCN of its own, which is why a saved ticket keeps working (see
    /// docs/ticket-vault.md).
    public var bootNonceHash: Data? { deviceProperties["BNCH"]?.bytesValue }

    /// AMNM is absent from every genuine HomePod ticket we have seen. Its
    /// presence means this ticket is not what we think it is — worth stopping over.
    public var hasAMNM: Bool { tags.contains("AMNM") }

    /// The digest this ticket allows for one object ("ibss", "illb", "rdsk"…).
    public func digest(of object: String) -> Data? { objects[object]?["DGST"]?.bytesValue }

    public var ecidName: String? { ecid.map { String(format: "%016llX", $0) } }
}

public enum IM4M {
    public enum Failure: Error, LocalizedError, Equatable {
        case notATicket
        case noManifestBody

        public var errorDescription: String? {
            switch self {
            case .notATicket: return "This isn't an Apple signing ticket (no IM4M inside)."
            case .noManifestBody: return "This signing ticket has no manifest body (no MANB)."
            }
        }
    }

    /// Reads a bare IM4M (the bytes of an `ApImg4Ticket`).
    public static func parse(_ der: Data) throws -> IM4MManifest {
        let root = try DER.element(in: der)
        let top = try DER.children(of: root, in: der)
        guard let name = top.first, DER.string(name, in: der) == "IM4M" else { throw Failure.notATicket }
        guard let body = top.first(where: { $0.isSet }) else { throw Failure.noManifestBody }
        var manifest = IM4MManifest()
        var found = false
        for entry in try DER.children(of: body, in: der) where entry.cls == .private {
            found = true
            try collect(entry, in: der, owner: nil, into: &manifest, depth: 0)
        }
        guard found else { throw Failure.noManifestBody }
        return manifest
    }

    /// A private element wraps `SEQUENCE { IA5 name, value-or-SET }`.
    private static func collect(_ element: DERElement, in data: Data, owner: String?,
                                into manifest: inout IM4MManifest, depth: Int) throws {
        guard depth < 8 else { return }
        guard let sequence = try DER.children(of: element, in: data).first(where: { $0.isSequence }) else { return }
        let parts = try DER.children(of: sequence, in: data)
        guard let first = parts.first, let name = DER.string(first, in: data) else { return }
        manifest.tags.insert(name)
        let rest = Array(parts.dropFirst())
        if let set = rest.first(where: { $0.isSet }) {
            for child in try DER.children(of: set, in: data) where child.cls == .private {
                try collect(child, in: data, owner: name, into: &manifest, depth: depth + 1)
            }
            return
        }
        guard let valueElement = rest.first, let value = DER.property(valueElement, in: data) else { return }
        switch owner {
        case "MANP": manifest.deviceProperties[name] = value
        case .some(let object) where object != "MANB": manifest.objects[object, default: [:]][name] = value
        default: break
        }
    }
}

/// A `.shsh2` file: the plist tsschecker writes, with the ticket in `ApImg4Ticket`.
public enum SigningTicketFile {
    public enum Failure: Error, LocalizedError {
        case notAPlist
        case noTicket

        public var errorDescription: String? {
            switch self {
            case .notAPlist: return "This isn't a signing ticket file (it isn't a property list)."
            case .noTicket: return "This file has no ApImg4Ticket in it, so it isn't a saved ticket."
            }
        }
    }

    /// The IM4M inside a .shsh2 file's bytes.
    public static func ticket(in plist: Data) throws -> Data {
        guard let object = try? PropertyListSerialization.propertyList(from: plist, format: nil),
              let dictionary = object as? [String: Any] else { throw Failure.notAPlist }
        guard let data = dictionary["ApImg4Ticket"] as? Data, !data.isEmpty else { throw Failure.noTicket }
        return data
    }

    public static func ticket(at url: URL) throws -> Data {
        try ticket(in: try Data(contentsOf: url))
    }

    /// What the ticket in a .shsh2 file says.
    public static func manifest(at url: URL) throws -> IM4MManifest {
        try IM4M.parse(try ticket(at: url))
    }
}

// MARK: - IM4P (a firmware object)

/// A firmware object as Apple ships it: `IM4P { "IM4P", fourcc, description,
/// payload }`, on its own in a `.im4p` file or inside an `IMG4` container
/// next to a ticket.
public enum IM4P {
    /// Where the IM4P element sits: the whole file for a loose `.im4p`, the
    /// inner element for an IMG4 container, nil when this isn't either.
    /// Only the first few bytes are read, so this is cheap for a big payload.
    public static func elementRange(in data: Data) -> Range<Int>? {
        guard let root = try? DER.element(in: data), root.isSequence,
              let children = try? DER.children(of: root, in: data),
              let first = children.first, let name = DER.string(first, in: data) else { return nil }
        switch name {
        case "IM4P": return root.range
        case "IMG4": return children.dropFirst().first(where: { $0.isSequence })?.range
        default: return nil
        }
    }

    /// The four-character kind of an object ("ibss", "illb", "krnl"…).
    public static func fourCC(in data: Data) -> String? {
        guard let range = elementRange(in: data) else { return nil }
        guard let element = try? DER.element(in: data, at: range.lowerBound),
              let children = try? DER.children(of: element, in: data),
              children.count >= 2 else { return nil }
        return DER.string(children[1], in: data)
    }

    /// What Apple's BuildManifest `Digest` and a ticket's `DGST` are: SHA-1
    /// over the complete IM4P element — its tag and length included, not just
    /// the payload. Measured on a 1st-gen HomePod (A8/t7000, board b238a) on
    /// 23 November 2026 and checked here against Apple's own build manifests.
    /// Returns nil when the data holds no IM4P.
    public static func digest(in data: Data) -> Data? {
        guard let range = elementRange(in: data) else { return nil }
        let base = data.startIndex
        return FirmwareHash.sha1(data[(base + range.lowerBound)..<(base + range.upperBound)])
    }

    /// Where the four-character payload type sits inside the IM4P: the four
    /// content bytes of its second element ("trst" in a trust cache, "krnl" in
    /// a kernel cache). Offsets are counted from the start of `data`, like
    /// every other offset here.
    public static func fourCCRange(in data: Data) -> Range<Int>? {
        guard let range = elementRange(in: data),
              let element = try? DER.element(in: data, at: range.lowerBound),
              let children = try? DER.children(of: element, in: data),
              children.count >= 2 else { return nil }
        let name = children[1]
        guard name.cls == .universal, name.tag == 0x16, name.content.count == 4 else { return nil }
        return name.content
    }

    /// The digest Apple's BuildManifest holds for an entry whose
    /// `Info -> Img4PayloadType` is not the payload type the file on disk
    /// carries, i.e. every `Restore…` object.
    ///
    /// An archive ships ONE copy of the device tree, the SEP firmware, the
    /// kernel cache and the restore trust cache, each wrapped as its install
    /// type ("dtre", "sepi", "krnl", "trst"). A restore sends the same payload
    /// again under a restore type ("rdtr", "rsep", "rkrn", "rtsc"), and the
    /// restore tool rewrites those four bytes on the way out — so the
    /// manifest's Digest for a Restore… entry is over the rewritten IM4P and
    /// never equals the SHA-1 of the file as stored. Measured on audioOS
    /// 13.4.8 17M61 (b238aap) on 27 November 2026 against Apple's own OTA
    /// manifest: Firmware/038-50764-064.dmg.trustcache is SHA-1 5c61f420… as
    /// stored, and rewriting its "trst" to "rtsc" gives 4c85532a… , which is
    /// exactly what the manifest holds for RestoreTrustCache. The same holds
    /// for RestoreDeviceTree, RestoreSEP and RestoreKernelCache.
    ///
    /// Returns nil when the data holds no IM4P, or when `payloadType` isn't
    /// four bytes — never a digest over something else.
    public static func digest(in data: Data, payloadType: String) -> Data? {
        let replacement = Array(payloadType.utf8)
        guard replacement.count == 4,
              let range = elementRange(in: data),
              let fourCC = fourCCRange(in: data),
              fourCC.lowerBound >= range.lowerBound, fourCC.upperBound <= range.upperBound else { return nil }
        let base = data.startIndex
        var element = Data(data[(base + range.lowerBound)..<(base + range.upperBound)])
        let offset = fourCC.lowerBound - range.lowerBound
        let start = element.startIndex + offset
        element.replaceSubrange(start..<(start + 4), with: replacement)
        return FirmwareHash.sha1(element)
    }
}

// MARK: - SHA-1

public enum FirmwareHash {
    /// SHA-1 of bytes. Apple's firmware digests are SHA-1, so this is for
    /// comparing against them, never for new security of our own.
    public static func sha1(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        return Data(Insecure.SHA1.hash(data: data))
        #else
        var hasher = PlainSHA1()
        hasher.update(data)
        return hasher.finalize()
        #endif
    }

    /// SHA-1 of a file, read a megabyte at a time.
    public static func sha1(contentsOf url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        #if canImport(CryptoKit)
        var hasher = Insecure.SHA1()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
        #else
        var hasher = PlainSHA1()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(chunk)
        }
        return hasher.finalize()
        #endif
    }

    /// The plain implementation, whatever platform this is. Only the tests
    /// need it (they check it against CryptoKit).
    public static func plainSHA1(_ data: Data) -> Data {
        var hasher = PlainSHA1()
        hasher.update(data)
        return hasher.finalize()
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Bytes from a hex string, nil if it isn't one.
    public static func data(hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count % 2 == 0 else { return nil }
        var out = Data()
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}

/// FIPS 180-4 SHA-1, straightforward and slow; only used where CryptoKit is
/// missing (Linux test runs).
struct PlainSHA1 {
    private var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
    private var pending: [UInt8] = []
    private var length: UInt64 = 0

    mutating func update(_ data: Data) {
        length &+= UInt64(data.count)
        var buffer = pending
        buffer.append(contentsOf: data)
        var offset = 0
        while buffer.count - offset >= 64 {
            Self.compress(&h, buffer, offset)
            offset += 64
        }
        pending = Array(buffer[offset...])
    }

    mutating func finalize() -> Data {
        var tail = pending
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        let bits = length &* 8
        for shift in stride(from: 56, through: 0, by: -8) { tail.append(UInt8((bits >> UInt64(shift)) & 0xFF)) }
        var offset = 0
        while offset < tail.count {
            Self.compress(&h, tail, offset)
            offset += 64
        }
        pending = []
        var out = Data()
        for word in h {
            for shift in stride(from: 24, through: 0, by: -8) { out.append(UInt8((word >> UInt32(shift)) & 0xFF)) }
        }
        return out
    }

    private static func compress(_ h: inout [UInt32], _ block: [UInt8], _ at: Int) {
        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        var w = [UInt32](repeating: 0, count: 80)
        for i in 0..<16 {
            let j = at + 4 * i
            w[i] = UInt32(block[j]) << 24 | UInt32(block[j + 1]) << 16 | UInt32(block[j + 2]) << 8 | UInt32(block[j + 3])
        }
        for i in 16..<80 { w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
        var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
        for i in 0..<80 {
            let f: UInt32
            let k: UInt32
            switch i {
            case 0..<20: f = (b & c) | (~b & d); k = 0x5A82_7999
            case 20..<40: f = b ^ c ^ d; k = 0x6ED9_EBA1
            case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1B_BCDC
            default: f = b ^ c ^ d; k = 0xCA62_C1D6
            }
            let t = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
            e = d; d = c; c = rotl(b, 30); b = a; a = t
        }
        h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
    }
}
