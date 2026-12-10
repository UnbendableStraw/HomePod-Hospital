import Foundation

// MARK: - The boot chain as it sits on the pod's own flash
//
// A 1st-gen HomePod does not keep its boot loaders on any mounted volume. iBoot
// reads them from two raw ASP NAND areas that the SSH ramdisk exposes as plain
// block devices (R10, R11): "Apple Firmware Media" (bdev asp_fw, 4 MiB as
// dumped) holds the installed iBoot as a bare IMG4 followed by two device-tree
// IMG4s, and "Apple LLB Media" (asp_llb, 1 MiB) holds the LLB IMG4. The rest
// of each area is padding.
//
// The IM4M inside the iBoot IMG4 is the pod's personalised APTicket for the
// installed build (R11: 4818 bytes at 0xa92ee of the 17M61 dump, covering ibot,
// illb, ibss, ibec, dtre, krnl, sepi, rdsk, rdtr, trst, snon, srvn and more).
// R13 proved that this ticket plus the public IPSW payloads rebuilds Apple's
// personalised boot files byte for byte. So a raw dump of asp_fw gives up a
// ticket for whatever build the pod is on, with no TSS request and no signing
// window — a ticket Apple would never issue again for a build it has stopped
// signing. This file reads that dump.

/// One IMG4 container found in a raw firmware-partition dump.
///
/// `IMG4 { "IMG4", IM4P { "IM4P", type, description, payload }, [0] IM4M, [1] IM4R }`.
/// Offsets are counted from the start of the dump.
public struct IMG4Container: Sendable, Equatable {
    /// Where the container's SEQUENCE starts in the dump.
    public var offset: Int
    /// Tag, length and content together.
    public var length: Int
    /// The IM4P's four-character type: "ibot", "illb", "dtre"…
    public var payloadType: String?
    /// The IM4P's description string, e.g. "iBoot-5540.140.12".
    public var payloadDescription: String?
    /// The bare IM4M — the content of the `[0]` element, which is exactly what
    /// a `.shsh2` file's ApImg4Ticket holds, what `IM4M.parse` reads, and
    /// what R11 saved as apticket-17M61.im4m. nil when the container has no
    /// manifest.
    public var manifest: Data?
    /// Length of the `[1]` IM4R element (tag, length and content), nil when
    /// absent. R13's 37-byte rule: images on the firmware partitions carry an
    /// IM4R with one BNCN (37 bytes); images on a filesystem do not.
    public var restoreInfoLength: Int?

    public init(offset: Int, length: Int, payloadType: String?, payloadDescription: String?,
                manifest: Data?, restoreInfoLength: Int? = nil) {
        self.offset = offset; self.length = length
        self.payloadType = payloadType; self.payloadDescription = payloadDescription
        self.manifest = manifest; self.restoreInfoLength = restoreInfoLength
    }

    public var range: Range<Int> { offset..<(offset + length) }
    /// Where the manifest's own bytes start in the dump (R11 quotes "IM4M @0xa92ee").
    public var manifestOffset: Int?
}

/// The ticket read out of the installed iBoot.
public struct HarvestedTicket: Sendable, Equatable {
    /// The bare IM4M, byte for byte as it sits in the dump.
    public var manifestDER: Data
    public var parsed: IM4MManifest
    /// The iBoot's description string, e.g. "iBoot-5540.140.12".
    public var iBootVersion: String?
    /// Where `manifestDER` starts in the dump.
    public var sourceOffset: Int
    /// Where the iBoot IMG4 that carries it starts (0 on every dump so far).
    public var containerOffset: Int

    public init(manifestDER: Data, parsed: IM4MManifest, iBootVersion: String?,
                sourceOffset: Int, containerOffset: Int = 0) {
        self.manifestDER = manifestDER; self.parsed = parsed; self.iBootVersion = iBootVersion
        self.sourceOffset = sourceOffset; self.containerOffset = containerOffset
    }

    /// The ECID the ticket names, if it names one.
    public var ecid: UInt64? { parsed.ecid }
}

/// A build whose BuildManifest digests a harvested ticket can be compared with.
public struct BuildDigestCandidate: Sendable {
    /// "13.4.8"
    public var version: String
    /// "17M61"
    public var build: String
    public var identity: BuildManifestIdentity

    public init(version: String, build: String, identity: BuildManifestIdentity) {
        self.version = version; self.build = build; self.identity = identity
    }

    /// "13.4.8 (17M61)".
    public var name: String { "\(version) (\(build))" }
}

/// Which build a harvested ticket belongs to, and how sure that is.
public struct HarvestedTicketIdentity: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// The ticket's digests match a cached BuildManifest — certain.
        case buildManifest
        /// Only the iBoot version string was recognised, from a table of
        /// builds seen on the bench — right in practice, not proven.
        case versionTable
        /// Nothing matched.
        case unknown
    }

    public var build: String?
    public var version: String?
    public var iBootVersion: String?
    public var source: Source
    /// How many ticket objects agreed with the manifest (buildManifest only).
    public var matchedObjects: Int

    public init(build: String?, version: String?, iBootVersion: String?, source: Source, matchedObjects: Int = 0) {
        self.build = build; self.version = version; self.iBootVersion = iBootVersion
        self.source = source; self.matchedObjects = matchedObjects
    }

    /// "13.4.8 (17M61)", or "unknown build, iBoot-15391.80.1".
    public var description: String {
        if let build {
            let name = version.map { "\($0) (\(build))" } ?? build
            return source == .versionTable ? name + " (by iBoot version)" : name
        }
        return "unknown build, " + (iBootVersion ?? "iBoot version not read")
    }

    /// What goes into a file name: "13.4.8-17M61" or "unknown-iBoot-15391.80.1".
    public var fileStem: String {
        let raw: String
        if let build { raw = (version.map { "\($0)-" } ?? "") + build }
        else { raw = "unknown-" + (iBootVersion ?? "iBoot") }
        return raw.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }.map(String.init).joined()
    }
}

public enum BootChainImage {
    public enum Failure: Error, LocalizedError, Equatable {
        case emptyDump
        case noContainers
        case noIBoot(found: [String])
        case noManifest(in: String)
        case unreadableManifest(String)
        case ecidMismatch(expected: UInt64, found: UInt64?)

        public var errorDescription: String? {
            switch self {
            case .emptyDump:
                return "The firmware partition read returned no data, so nothing could be looked for in it. That is a failed read, not an empty partition."
            case .noContainers:
                return "No IMG4 container was found in the firmware partition dump. Either the read came back as padding only, or this isn't the asp_fw area."
            case .noIBoot(let found):
                let list = found.isEmpty ? "nothing recognisable" : found.joined(separator: ", ")
                return "The dump holds no iBoot (ibot) image — only \(list)."
            case .noManifest(let type):
                return "The \(type) image has no signing manifest (no [0] IM4M) in it."
            case .unreadableManifest(let why):
                return "The signing manifest inside the installed iBoot couldn't be read: \(why)"
            case .ecidMismatch(let expected, let found):
                let got = found.map { String(format: "0x%016llX", $0) } ?? "no ECID"
                return "The ticket on this HomePod's flash is for a different HomePod (its ECID is \(got), this pod is \(String(format: "0x%016llX", expected))). Not saving it under this pod."
            }
        }
    }

    // MARK: Finding the containers

    /// Every top-level IMG4 container in a raw partition dump, in order.
    ///
    /// The dump is raw NAND: the first container starts at 0, the next ones
    /// follow at whatever offset the previous ended (R11: ibot at 0, dtre at
    /// 0xaa5e5 and 0xc6197), and the rest of the area is 0x00 or 0xFF padding
    /// — or whatever an older write left there. So every 0x30 byte outside a
    /// container is tried as a SEQUENCE and only kept when it really is
    /// `SEQUENCE { IA5String "IMG4", … }` that fits inside the dump. A
    /// container's own bytes are skipped whole, so the payload inside it can
    /// never be mistaken for another one.
    public static func img4Containers(in data: Data) -> [IMG4Container] {
        var found: [IMG4Container] = []
        let count = data.count
        guard count > 0 else { return found }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var i = 0
            while i < count {
                guard raw[i] == 0x30 else { i += 1; continue }
                if let container = container(in: data, at: i) {
                    found.append(container)
                    i = container.offset + max(container.length, 1)
                } else {
                    i += 1
                }
            }
        }
        return found
    }

    /// The container that starts at `offset`, or nil when the bytes there are
    /// not an IMG4.
    static func container(in data: Data, at offset: Int) -> IMG4Container? {
        guard let root = try? DER.element(in: data, at: offset), root.isSequence, root.constructed,
              let children = try? DER.children(of: root, in: data),
              let name = children.first, DER.string(name, in: data) == "IMG4" else { return nil }
        var result = IMG4Container(offset: offset, length: root.range.count,
                                   payloadType: nil, payloadDescription: nil, manifest: nil)
        for child in children.dropFirst() {
            if child.isSequence, result.payloadType == nil {
                if let parts = try? DER.children(of: child, in: data), parts.count >= 3,
                   DER.string(parts[0], in: data) == "IM4P" {
                    result.payloadType = DER.string(parts[1], in: data)
                    result.payloadDescription = DER.string(parts[2], in: data)
                }
            } else if child.cls == .contextSpecific && child.tag == 0 {
                // [0] IM4M. Apple writes it constructed (A0) around the IM4M
                // SEQUENCE; the content is the bare ticket either way.
                result.manifest = Data(DER.bytes(of: child, in: data))
                result.manifestOffset = child.content.lowerBound
            } else if child.cls == .contextSpecific && child.tag == 1 {
                result.restoreInfoLength = child.range.count
            }
        }
        return result
    }

    // MARK: The ticket

    /// The IM4M of the installed iBoot: the first container whose payload
    /// type is "ibot". Everything else in the dump is left alone.
    public static func harvestTicket(fromFirmwareDump data: Data) throws -> HarvestedTicket {
        guard !data.isEmpty else { throw Failure.emptyDump }
        let containers = img4Containers(in: data)
        guard !containers.isEmpty else { throw Failure.noContainers }
        guard let iboot = containers.first(where: { $0.payloadType == "ibot" }) else {
            throw Failure.noIBoot(found: containers.compactMap(\.payloadType))
        }
        guard let manifest = iboot.manifest, let manifestOffset = iboot.manifestOffset else {
            throw Failure.noManifest(in: iboot.payloadType ?? "?")
        }
        let parsed: IM4MManifest
        do { parsed = try IM4M.parse(manifest) }
        catch { throw Failure.unreadableManifest(error.localizedDescription) }
        return HarvestedTicket(manifestDER: manifest, parsed: parsed,
                               iBootVersion: iboot.payloadDescription,
                               sourceOffset: manifestOffset, containerOffset: iboot.offset)
    }

    /// Throws unless the ticket is this pod's. A ticket without an ECID (none
    /// of Apple's lack one, but a damaged dump might) is let through: there is
    /// nothing to compare, and the caller says so.
    public static func checkECID(_ ticket: HarvestedTicket, expected: UInt64) throws {
        if let found = ticket.ecid, found != expected {
            throw Failure.ecidMismatch(expected: expected, found: found)
        }
    }

    // MARK: Which build the ticket belongs to

    /// A ticket keys its objects by four-character type ("ibot"); a
    /// BuildManifest keys them by name ("iBoot"). The DGST of one is the
    /// Digest of the other (R13: SHA-1 over the complete IM4P).
    public static let manifestKeyForTicketObject: [String: String] = [
        "ibot": "iBoot", "illb": "LLB", "ibss": "iBSS", "ibec": "iBEC",
        "dtre": "DeviceTree", "krnl": "KernelCache", "sepi": "SEP",
        "rdsk": "RestoreRamDisk", "rdtr": "RestoreDeviceTree", "rkrn": "RestoreKernelCache",
        "rsep": "RestoreSEP", "rtsc": "RestoreTrustCache", "trst": "StaticTrustCache",
        "rlgo": "RestoreLogo", "logo": "AppleLogo",
    ]

    /// The candidate whose BuildManifest agrees with the ticket's digests.
    /// The iBoot digest must agree when both sides have one — it is the one
    /// object we know the ticket was read from — and more agreeing objects
    /// break a tie. nil when no candidate agrees on anything.
    public static func identifyBuild(_ ticket: IM4MManifest, candidates: [BuildDigestCandidate]) -> String? {
        bestMatch(ticket, candidates: candidates)?.candidate.build
    }

    static func bestMatch(_ ticket: IM4MManifest, candidates: [BuildDigestCandidate])
        -> (candidate: BuildDigestCandidate, matched: Int)? {
        var best: (candidate: BuildDigestCandidate, matched: Int)?
        for candidate in candidates {
            var matched = 0
            var ibootDisagrees = false
            for (type, object) in ticket.objects {
                guard let key = manifestKeyForTicketObject[type],
                      let expected = candidate.identity.object(key)?.digest,
                      let digest = object["DGST"]?.bytesValue else { continue }
                if digest == expected { matched += 1 }
                else if type == "ibot" { ibootDisagrees = true }
            }
            guard matched > 0, !ibootDisagrees else { continue }
            if best == nil || matched > best!.matched { best = (candidate, matched) }
        }
        return best
    }

    /// iBoot version strings seen on the bench, and the build each belongs
    /// to. Used only when no cached BuildManifest matches — a hint, not proof,
    /// which is why `HarvestedTicketIdentity.source` says where it came from.
    /// Sources: research log 2026-11-24 build table (17M61, 22K557, 23J362),
    /// R12 baseline (iBoot-5540.140.12 = 17M61), the 20L497 note (iBoot-8422),
    /// the 2026-11-24 "anrd" entry (iBoot-15387 = 24J361) and the 2026-11-23
    /// pod notes (iBoot-15391 = 24K122).
    public static let knownIBootBuilds: [String: (version: String, build: String)] = [
        "iBoot-5540.140.12": ("13.4.8", "17M61"),
        "iBoot-8422.100.650": ("16.4", "20L497"),
        "iBoot-11881.80.57": ("18.3", "22K557"),
        "iBoot-13822.3.2": ("26.0.1", "23J362"),
    ]

    /// iBoot families whose exact dotted version the research log does not
    /// record. These give a version family, never a build.
    public static let knownIBootFamilies: [String: String] = [
        "iBoot-15387": "27.0 (24J361 family)",
        "iBoot-15391": "27.2 (24K122 / 24K157 family)",
    ]

    /// Puts a name on a harvested ticket: the cached manifests first, the
    /// version table second, "unknown build, iBoot-X" last.
    public static func identify(_ ticket: HarvestedTicket, candidates: [BuildDigestCandidate]) -> HarvestedTicketIdentity {
        if let match = bestMatch(ticket.parsed, candidates: candidates) {
            return HarvestedTicketIdentity(build: match.candidate.build, version: match.candidate.version,
                                           iBootVersion: ticket.iBootVersion, source: .buildManifest,
                                           matchedObjects: match.matched)
        }
        if let version = ticket.iBootVersion, let known = knownIBootBuilds[version] {
            return HarvestedTicketIdentity(build: known.build, version: known.version,
                                           iBootVersion: version, source: .versionTable)
        }
        return HarvestedTicketIdentity(build: nil, version: nil, iBootVersion: ticket.iBootVersion, source: .unknown)
    }

    /// "iBoot-15391.80.1" → "27.2 (24K122 / 24K157 family)" when the family is
    /// known; nil otherwise. For the log line of an unidentified ticket.
    public static func familyHint(forIBootVersion version: String?) -> String? {
        guard let version else { return nil }
        for (prefix, family) in knownIBootFamilies where version == prefix || version.hasPrefix(prefix + ".") {
            return family
        }
        return nil
    }
}
