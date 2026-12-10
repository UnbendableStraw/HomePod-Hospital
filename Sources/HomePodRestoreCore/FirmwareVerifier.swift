import Foundation

// MARK: - Build manifest
//
// Every object Apple ships in an IPSW or OTA is listed in BuildManifest.plist
// with a Digest: SHA-1 over the complete IM4P element — over the IM4P as the
// restore SENDS it. For most objects that is the file as stored
// (see IM4P.digest). For a Restore… object it is the same payload with its
// four-character type rewritten to the one in `Info -> Img4PayloadType`
// ("trst" on disk, "rtsc" on the wire), because an archive ships one copy and
// the restore rewraps it — see IM4P.digest(in:payloadType:). Hashing the file
// as stored for those objects calls Apple's own firmware tampered, which is
// what stopped a 13.4.8 (17M61) restore in November 2026.
//
// That digest is what the signing ticket signs, so it is the one cheap way to
// tell Apple's own iBSS from a patched one that looks exactly like it. Two
// IPSWs we treated as stock in November 2026 turned out to carry
// ra1nsn0w-patched boot loaders, and a day of work was built on them before
// anyone noticed. Nothing goes to a pod now without this check.

/// One entry of a build identity's Manifest dictionary.
public struct BuildManifestObject: Sendable, Hashable {
    public var key: String          // "iBSS"
    public var path: String?        // "Firmware/dfu/iBSS.b238a.RELEASE.im4p"
    public var digest: Data?        // SHA-1 over the complete IM4P
    public var trusted: Bool
    /// `Info -> Img4PayloadType`: the four-character type this object is sent
    /// as. Present on the Restore… objects, whose file on disk carries the
    /// install type instead ("trst" on disk, sent as "rtsc"), and on
    /// StaticTrustCache, where it is the type the file already has.
    public var payloadType: String?

    public init(key: String, path: String?, digest: Data?, trusted: Bool, payloadType: String? = nil) {
        self.key = key; self.path = path; self.digest = digest; self.trusted = trusted
        self.payloadType = payloadType
    }
}

/// One BuildIdentity — one board and one kind of install.
public struct BuildManifestIdentity: Sendable {
    public var variant: String
    public var deviceClass: String
    /// `Info -> RestoreBehavior`: "Erase" or "Update".
    public var restoreBehavior: String
    public var boardID: UInt32?
    public var chipID: UInt32?
    public var objects: [String: BuildManifestObject]

    public init(variant: String, deviceClass: String, restoreBehavior: String = "",
                boardID: UInt32?, chipID: UInt32?,
                objects: [String: BuildManifestObject]) {
        self.variant = variant; self.deviceClass = deviceClass
        self.restoreBehavior = restoreBehavior
        self.boardID = boardID; self.chipID = chipID; self.objects = objects
    }

    /// How this identity is named in an error or a report. Every identity has
    /// its own Digest for every object, so a digest mismatch means nothing
    /// unless the identity it was compared against is named.
    public var label: String {
        var parts: [String] = [variant.isEmpty ? "(no Variant)" : "\"\(variant)\""]
        if !restoreBehavior.isEmpty { parts.append(restoreBehavior) }
        if !deviceClass.isEmpty { parts.append(deviceClass) }
        if let boardID { parts.append(String(format: "board 0x%02X", boardID)) }
        if let chipID { parts.append(String(format: "chip 0x%04X", chipID)) }
        return parts.joined(separator: ", ")
    }

    public func object(_ key: String) -> BuildManifestObject? { objects[key] }

    /// Every object that names the same file. Apple's manifests list some
    /// paths twice with different digests (RestoreDeviceTree and DeviceTree
    /// are both `Firmware/all_flash/DeviceTree.b238aap.im4p`), and an archive
    /// only holds one of the two files.
    public func objects(atPath path: String) -> [BuildManifestObject] {
        objects.values.filter { $0.path == path }.sorted { $0.key < $1.key }
    }
}

public enum BuildManifestReader {
    public enum Failure: Error, LocalizedError {
        case unreadable
        case noIdentity(deviceClass: String)

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "BuildManifest.plist couldn't be read."
            case .noIdentity(let board): return "This firmware has nothing in it for a \(board) board (a 1st-gen HomePod)."
            }
        }
    }

    public static let homePodDeviceClass = "b238aap"

    /// "0x38" → 0x38. Apple writes these as strings; a number is accepted too.
    static func hexNumber(_ any: Any?) -> UInt32? {
        if let i = any as? Int { return UInt32(exactly: i) }
        if let n = any as? NSNumber { return UInt32(exactly: n.uint64Value) }
        guard var text = any as? String else { return nil }
        text = text.lowercased()
        if text.hasPrefix("0x") { text = String(text.dropFirst(2)) }
        return UInt32(text, radix: 16)
    }

    static func flag(_ any: Any?) -> Bool {
        if let b = any as? Bool { return b }
        if let n = any as? NSNumber { return n.boolValue }
        return false
    }

    public static func identities(_ manifest: Data) throws -> [BuildManifestIdentity] {
        guard let object = try? PropertyListSerialization.propertyList(from: manifest, format: nil),
              let plist = object as? [String: Any] else { throw Failure.unreadable }
        let raw = plist["BuildIdentities"] as? [[String: Any]] ?? []
        return raw.map { identity in
            let info = identity["Info"] as? [String: Any] ?? [:]
            var objects: [String: BuildManifestObject] = [:]
            for (key, value) in identity["Manifest"] as? [String: Any] ?? [:] {
                guard let entry = value as? [String: Any] else { continue }
                let entryInfo = entry["Info"] as? [String: Any]
                let path = entryInfo?["Path"] as? String
                let payloadType = entryInfo?["Img4PayloadType"] as? String
                let digest = entry["Digest"] as? Data
                let trusted = flag(entry["Trusted"])
                objects[key] = BuildManifestObject(key: key, path: path, digest: digest, trusted: trusted,
                                                   payloadType: payloadType)
            }
            return BuildManifestIdentity(variant: info["Variant"] as? String ?? "",
                                         deviceClass: info["DeviceClass"] as? String ?? "",
                                         restoreBehavior: info["RestoreBehavior"] as? String ?? "",
                                         boardID: hexNumber(identity["ApBoardID"]),
                                         chipID: hexNumber(identity["ApChipID"]),
                                         objects: objects)
        }
    }

    /// Which BuildIdentity was used, what else the manifest held, and why.
    /// An Apple manifest usually holds several identities — an Erase variant,
    /// an Update variant, sometimes more boards — and each carries its OWN
    /// Digest for every object, so a mismatch has to name the identity it was
    /// measured against or the user has nothing to act on.
    public struct IdentityChoice: Sendable {
        public var chosen: BuildManifestIdentity
        public var index: Int
        public var all: [BuildManifestIdentity]
        public var reason: String

        public init(chosen: BuildManifestIdentity, index: Int, all: [BuildManifestIdentity], reason: String) {
            self.chosen = chosen; self.index = index; self.all = all; self.reason = reason
        }

        /// One sentence for an error, a badge or a report.
        public var note: String {
            var text = "Checked against BuildIdentity [\(index)] of \(all.count): \(chosen.label)"
            if !reason.isEmpty { text += " — chosen as \(reason)" }
            let others = all.indices.filter { $0 != index }.map { "[\($0)] " + all[$0].label }
            if !others.isEmpty { text += ". The manifest also holds: " + others.joined(separator: "; ") }
            return text + "."
        }
    }

    /// The identity a HomePod restore uses: the b238aap erase install.
    public static func homePodIdentityChoice(_ manifest: Data,
                                             deviceClass: String = homePodDeviceClass) throws -> IdentityChoice {
        let all = try identities(manifest)
        guard !all.isEmpty else { throw Failure.noIdentity(deviceClass: deviceClass) }
        let forBoard = all.indices.filter { all[$0].deviceClass.lowercased() == deviceClass.lowercased() }
        let pool = forBoard.isEmpty ? Array(all.indices) : forBoard
        let which = forBoard.isEmpty
            ? "no identity names a \(deviceClass) board, so this is the first one in the manifest"
            : (pool.count == 1 ? "the only \(deviceClass) identity" : "a \(deviceClass) identity")
        if let erase = pool.first(where: { all[$0].variant.contains("Erase") }) {
            return IdentityChoice(chosen: all[erase], index: erase, all: all,
                                  reason: "\(which), and an Erase install")
        }
        guard let first = pool.first else { throw Failure.noIdentity(deviceClass: deviceClass) }
        return IdentityChoice(chosen: all[first], index: first, all: all,
                              reason: "\(which); none of them is an Erase install")
    }

    /// Just the identity, for callers that don't report on the choice.
    public static func homePodIdentity(_ manifest: Data,
                                       deviceClass: String = homePodDeviceClass) throws -> BuildManifestIdentity {
        try homePodIdentityChoice(manifest, deviceClass: deviceClass).chosen
    }

    public static func version(_ manifest: Data) -> (version: String, build: String) {
        guard let object = try? PropertyListSerialization.propertyList(from: manifest, format: nil),
              let plist = object as? [String: Any] else { return ("?", "?") }
        return (plist["ProductVersion"] as? String ?? "?", plist["ProductBuildVersion"] as? String ?? "?")
    }

    /// The manifest's top-level `SupportedProductTypes` ("AudioAccessory1,1"
    /// for a HomePod OTA, "AppleTV5,3" for the Apple TV HD donor). Empty when
    /// the manifest has none or can't be read.
    public static func supportedProductTypes(_ manifest: Data) -> [String] {
        guard let object = try? PropertyListSerialization.propertyList(from: manifest, format: nil),
              let plist = object as? [String: Any] else { return [] }
        return plist["SupportedProductTypes"] as? [String] ?? []
    }
}

// MARK: - Checking one object

public enum FirmwareObjectResult: String, Codable, Sendable {
    /// Matches the Digest in the build manifest: this is Apple's own file.
    case verified
    /// Doesn't match, and this is one of the objects a makeipsw.sh build
    /// replaces or patches on purpose (its boot loaders, root filesystem and
    /// restore ramdisk). Expected in a custom .ipsw; it means the object
    /// can't be told apart from a tampered one, so it is never "verified".
    case patched
    /// Doesn't match and should have. The file is not what Apple signed.
    case mismatch
    /// The file in the archive belongs to another object that shares its path
    /// (Apple lists two digests for one path), so this object's own digest
    /// can't be checked here.
    case sharedPath
    /// The manifest names a file the archive doesn't hold.
    case missing
    /// The manifest has no Digest for this object.
    case noDigest
    /// Too big to hash in memory (the root filesystem); not checked.
    case tooLarge

    public var isTrouble: Bool { self == .mismatch }
}

public struct FirmwareObjectCheck: Codable, Sendable, Hashable, Identifiable {
    public var key: String
    public var path: String
    public var expected: String?
    public var actual: String?
    public var result: FirmwareObjectResult
    /// The `Img4PayloadType` the digest was measured under, when it isn't the
    /// type the file on disk carries — so a report can say why `actual` is not
    /// what `shasum` prints for the file.
    public var payloadType: String?
    /// Whose patch this is, when the bytes say so: "ra1nsn0w" for a DFU stage
    /// that prints "Entering ra1nsn0w mode" where Apple's prints "Entering
    /// recovery mode" (the bench 18.3 and 26.0.1 IPSWs, CORRECTION of
    /// 2026-11-24). nil when nothing was found or nothing was looked for.
    /// Optional, so a report saved before this field existed still decodes.
    public var patchSignature: String?
    /// For iBSS and iBEC only: the flash stage in the same archive (LLB for
    /// iBSS, iBoot for iBEC) whose IM4P, with its four-character type
    /// rewritten to this object's, hashes to the Digest the manifest holds
    /// for this object. Apple's iBSS IS its LLB with `illb` rewritten to
    /// `ibss`, and iBEC its iBoot with `ibot` to `ibec` (four SHA-1 matches
    /// on 22K557 and 23J362, 2026-11-24) — so when this is set, the manifest's
    /// expectation is Apple's own, the file here is a replacement, and the
    /// genuine one can be rebuilt from the named flash stage. See
    /// `FirmwareProvenance`.
    public var genuineTwin: String?
    public var id: String { key }

    public init(key: String, path: String, expected: String?, actual: String?, result: FirmwareObjectResult,
                payloadType: String? = nil, patchSignature: String? = nil, genuineTwin: String? = nil) {
        self.key = key; self.path = path; self.expected = expected; self.actual = actual; self.result = result
        self.payloadType = payloadType
        self.patchSignature = patchSignature
        self.genuineTwin = genuineTwin
    }
}

public enum FirmwareVerdict: String, Codable, Sendable {
    /// Every object checked is Apple's own.
    case stock
    /// A makeipsw.sh build: Apple's untouched parts verify, the parts such a
    /// build replaces don't (and can't).
    case customBuild
    /// At least one object that should be Apple's isn't. Nothing gets sent to a pod.
    case tampered
    /// Not enough of it could be checked to say.
    case unknown
    /// Apple's own file, for another device. The manifest has no b238aap
    /// (HomePod) identity, so every digest may match and it is still not
    /// HomePod firmware. The case this exists for: the 13.4.8 donor
    /// `AppleTV5,3_13.4.8_17M61_Restore.ipsw` is j42dap (Apple TV HD), and
    /// picking it as the firmware to restore would have read "verified"
    /// (R "03:50", 2026-11-26). Added after the other cases; never rename
    /// them — this enum is stored in saved reports.
    case wrongDevice

    public var isSafeToSend: Bool { self != .tampered && self != .wrongDevice }

    public var label: String {
        switch self {
        case .stock: return "Verified against Apple's manifest"
        case .customBuild: return "Custom build — Apple's own parts verified"
        case .tampered: return "Doesn't match Apple's manifest"
        case .unknown: return "Not fully checked"
        case .wrongDevice: return "Not HomePod firmware"
        }
    }
}

public struct FirmwareVerification: Codable, Sendable, Hashable {
    public var version: String
    public var build: String
    public var checkedAt: Date
    public var verdict: FirmwareVerdict
    public var checks: [FirmwareObjectCheck]
    public var summary: String
    /// The BuildIdentity these checks were measured against, and the ones the
    /// manifest also held. Optional: an older saved report has neither.
    public var identity: String?
    public var identityCandidates: [String]?
    /// `Info -> DeviceClass` of the identity checked ("b238aap" for a
    /// HomePod, "j42dap" for the Apple TV HD donor). Optional: older reports
    /// don't carry it.
    public var deviceClass: String?
    /// The manifest's top-level `SupportedProductTypes`. Optional, as above.
    public var supportedProductTypes: [String]?
    /// Where the DFU stages come from, in two or three words — "stock",
    /// "patched DFU stages (ra1nsn0w)", "modified", "wrong device" — from
    /// `FirmwareProvenance.assess`. Optional: older reports don't carry it.
    public var provenance: String?

    public init(version: String, build: String, checkedAt: Date, verdict: FirmwareVerdict,
                checks: [FirmwareObjectCheck], summary: String,
                identity: String? = nil, identityCandidates: [String]? = nil,
                deviceClass: String? = nil, supportedProductTypes: [String]? = nil,
                provenance: String? = nil) {
        self.version = version; self.build = build; self.checkedAt = checkedAt
        self.verdict = verdict; self.checks = checks; self.summary = summary
        self.identity = identity; self.identityCandidates = identityCandidates
        self.deviceClass = deviceClass; self.supportedProductTypes = supportedProductTypes
        self.provenance = provenance
    }

    public var verifiedKeys: [String] { checks.filter { $0.result == .verified }.map(\.key).sorted() }
    public var mismatchedKeys: [String] { checks.filter { $0.result == .mismatch }.map(\.key).sorted() }
    public var patchedKeys: [String] { checks.filter { $0.result == .patched }.map(\.key).sorted() }
    public func check(_ key: String) -> FirmwareObjectCheck? { checks.first { $0.key == key } }
}

public enum FirmwareVerifyError: Error, LocalizedError {
    case digestMismatch(object: String, source: String, expected: String, actual: String,
                        identity: String?, payloadType: String?)
    case noDigest(object: String, source: String)
    case notAnObject(object: String, source: String)

    public var errorDescription: String? {
        switch self {
        case .digestMismatch(let object, let source, let expected, let actual, let identity, let payloadType):
            var text = """
            \(object) from \(source) is not the file Apple signed, so it wasn't sent to the HomePod.
            BuildManifest.plist expects SHA-1 \(expected)
            this file is          SHA-1 \(actual)
            """
            if let identity { text += "\n\(identity)" }
            if let payloadType {
                text += "\nMeasured as payload type \(payloadType): the manifest's digest for this object is "
                    + "over the IM4P with its four-character type rewritten, which is how a restore sends it, "
                    + "so it is not the SHA-1 of the file as stored."
            }
            text += "\n\nA patched boot loader looks exactly like a stock one, which is why this is checked. "
                + "Delete the download and fetch it again from Apple; if it still doesn't match, the "
                + "source isn't stock."
            return text
        case .noDigest(let object, let source):
            return "BuildManifest.plist has no Digest for \(object) in \(source), so it can't be checked — and nothing unchecked is sent to a HomePod."
        case .notAnObject(let object, let source):
            return "\(object) in \(source) isn't an Apple firmware object (no IM4P inside)."
        }
    }
}

public enum FirmwareVerifier {
    /// The objects that get sent over USB or written to the pod's flash — the
    /// ones worth checking before anything happens. The root filesystem is
    /// left out: it is gigabytes, and it carries its own root hash.
    public static let bootObjects = [
        "iBSS", "iBEC", "LLB", "iBoot", "DeviceTree", "KernelCache", "SEP",
        "RestoreDeviceTree", "RestoreKernelCache", "RestoreSEP", "RestoreRamDisk",
        "RestoreTrustCache", "StaticTrustCache",
    ]

    /// What tihmstar's makeipsw.sh replaces or patches when it builds a
    /// restorable HomePod .ipsw. These never match the manifest in a custom
    /// build — by design, not by tampering.
    public static let customisedObjects: Set<String> = ["iBSS", "iBEC", "OS", "RestoreRamDisk", "RestoreKernelCache"]

    /// File names only a locally built .ipsw has.
    public static let customArtefacts: Set<String> = ["myrootfs.dmg", "myramdisk.dmg", "restorekernel.im4p"]

    /// Objects bigger than this aren't hashed (they would be read into memory).
    public static let inMemoryLimit = 192 * 1024 * 1024

    // MARK: One object

    /// Every digest the manifest could legitimately hold for these bytes, best
    /// first. An archive ships one copy of a payload and the restore sends it
    /// under the type in `Info -> Img4PayloadType`, so for a Restore… object
    /// the manifest's digest is over the IM4P with that type written in — not
    /// over the file as stored (see IM4P.digest(in:payloadType:)).
    static func candidateDigests(of bytes: Data, for entry: BuildManifestObject?) -> [Data] {
        var out: [Data] = []
        if let type = entry?.payloadType, let sent = IM4P.digest(in: bytes, payloadType: type) { out.append(sent) }
        if let inner = IM4P.digest(in: bytes), !out.contains(inner) { out.append(inner) }
        let whole = FirmwareHash.sha1(bytes)
        if !out.contains(whole) { out.append(whole) }
        return out
    }

    /// The payload type to name in a report: only when it isn't the type the
    /// file already carries, because only then is `actual` not the file's own
    /// SHA-1.
    static func reportedPayloadType(of bytes: Data, for entry: BuildManifestObject?) -> String? {
        guard let type = entry?.payloadType, type != IM4P.fourCC(in: bytes) else { return nil }
        return type
    }

    /// Compares one object's bytes with the Digest the manifest has for it.
    public static func check(bytes: Data, key: String, in identity: BuildManifestIdentity) -> FirmwareObjectCheck {
        let entry = identity.object(key)
        let path = entry?.path ?? key
        let payloadType = reportedPayloadType(of: bytes, for: entry)
        guard let expected = entry?.digest else {
            return FirmwareObjectCheck(key: key, path: path, expected: nil, actual: nil, result: .noDigest,
                                       payloadType: payloadType)
        }
        let candidates = candidateDigests(of: bytes, for: entry)
        if candidates.contains(expected) {
            return FirmwareObjectCheck(key: key, path: path, expected: FirmwareHash.hex(expected),
                                       actual: FirmwareHash.hex(expected), result: .verified,
                                       payloadType: payloadType)
        }
        let actual = FirmwareHash.hex(candidates[0])
        let sharesPath = identity.objects(atPath: path).contains { other in
            guard other.key != key, let digest = other.digest else { return false }
            return candidateDigests(of: bytes, for: other).contains(digest)
        }
        let result: FirmwareObjectResult
        if sharesPath {
            result = .sharedPath
        } else if customisedObjects.contains(key) || customArtefacts.contains((path as NSString).lastPathComponent) {
            result = .patched
        } else {
            result = .mismatch
        }
        return FirmwareObjectCheck(key: key, path: path, expected: FirmwareHash.hex(expected),
                                   actual: actual, result: result, payloadType: payloadType)
    }

    /// Checks one object and throws unless it is Apple's own file. This is the
    /// gate in front of anything that goes to a pod: there is no
    /// warn-and-continue, because a patched boot loader looks normal.
    public static func require(bytes: Data, key: String, in identity: BuildManifestIdentity,
                               source: String, identityNote: String? = nil) throws {
        let check = check(bytes: bytes, key: key, in: identity)
        switch check.result {
        case .verified:
            return
        case .noDigest:
            throw FirmwareVerifyError.noDigest(object: key, source: source)
        default:
            throw FirmwareVerifyError.digestMismatch(object: key, source: source,
                                                     expected: check.expected ?? "?",
                                                     actual: check.actual ?? "?",
                                                     identity: identityNote
                                                        ?? "Checked against BuildIdentity: \(identity.label).",
                                                     payloadType: check.payloadType)
        }
    }

    /// Checks a file on disk the same way.
    public static func require(file: URL, key: String, in identity: BuildManifestIdentity,
                               source: String, identityNote: String? = nil) throws {
        try require(bytes: try Data(contentsOf: file), key: key, in: identity, source: source,
                    identityNote: identityNote)
    }

    // MARK: A whole .ipsw

    /// The four boot-loader stages, every one of which is checked whatever
    /// list a caller passes: the two DFU stages (sent over USB) and the two
    /// flash stages they are copies of. A patched iBSS/iBEC is what the bench
    /// 18.3 and 26.0.1 IPSWs turned out to carry (2026-11-24), and only the
    /// Digest comparison catches it.
    public static let dfuStageObjects = ["iBSS", "iBEC", "LLB", "iBoot"]

    /// Hashes the firmware objects inside an .ipsw and compares each with the
    /// Digest in the archive's own BuildManifest.plist. The four boot-loader
    /// stages are always among them, and the DFU stages are also read for the
    /// ra1nsn0w signature and against their flash-stage twins (see
    /// `FirmwareProvenance`).
    public static func verify(ipsw url: URL, objects: [String] = bootObjects,
                              limit: Int = inMemoryLimit, now: Date = Date()) async throws -> FirmwareVerification {
        let source = LocalFileSource(url: url)
        let directory = try await ZipDirectory.read(from: source)
        guard let manifestEntry = directory.entry(named: "BuildManifest.plist")
                ?? directory.entries.first(where: { $0.name.hasSuffix("BuildManifest.plist") }) else {
            throw IPSWInspector.Failure.noManifest
        }
        let prefix = String(manifestEntry.name.dropLast("BuildManifest.plist".count))
        let manifest = try await ZipDirectory.contents(of: manifestEntry, in: source)
        let choice = try BuildManifestReader.homePodIdentityChoice(manifest)
        let identity = choice.chosen
        let (version, build) = BuildManifestReader.version(manifest)
        let productTypes = BuildManifestReader.supportedProductTypes(manifest)

        var keys = objects
        for key in dfuStageObjects where !keys.contains(key) { keys.append(key) }

        var checks: [FirmwareObjectCheck] = []
        var stageBytes: [String: Data] = [:]
        for key in keys {
            guard let entry = identity.object(key), let path = entry.path else { continue }
            guard let zipEntry = directory.entry(named: prefix + path) ?? directory.entry(named: path) else {
                checks.append(FirmwareObjectCheck(key: key, path: path,
                                                  expected: entry.digest.map(FirmwareHash.hex),
                                                  actual: nil, result: .missing,
                                                  payloadType: entry.payloadType))
                continue
            }
            if zipEntry.uncompressedSize > UInt64(limit) {
                checks.append(FirmwareObjectCheck(key: key, path: path,
                                                  expected: entry.digest.map(FirmwareHash.hex),
                                                  actual: nil, result: .tooLarge,
                                                  payloadType: entry.payloadType))
                continue
            }
            let bytes = try await ZipDirectory.contents(of: zipEntry, in: source)
            if dfuStageObjects.contains(key) { stageBytes[key] = bytes }
            checks.append(check(bytes: bytes, key: key, in: identity))
        }
        FirmwareProvenance.annotate(&checks, stages: stageBytes, identity: identity)
        return verification(version: version, build: build, checks: checks, now: now, identity: choice,
                            supportedProductTypes: productTypes)
    }

    /// Turns a set of object checks into one verdict and one sentence. Pass
    /// the identity choice whenever there is one: a digest mismatch is not
    /// actionable unless the message says which BuildIdentity it came from,
    /// and an identity for another board is the only way to tell Apple's own
    /// Apple TV firmware from HomePod firmware.
    public static func verification(version: String, build: String, checks: [FirmwareObjectCheck],
                                    now: Date = Date(),
                                    identity: BuildManifestReader.IdentityChoice? = nil,
                                    supportedProductTypes: [String]? = nil) -> FirmwareVerification {
        let verified = checks.filter { $0.result == .verified }
        let mismatched = checks.filter { $0.result == .mismatch }
        let patched = checks.filter { $0.result == .patched }
        let deviceClass = identity.map { $0.chosen.deviceClass.lowercased() }
        let forAnotherBoard = (deviceClass.map { !$0.isEmpty && $0 != BuildManifestReader.homePodDeviceClass } ?? false)
            || (supportedProductTypes.map { !$0.isEmpty && !$0.contains(HomePodModel.identifier) } ?? false)
        let verdict: FirmwareVerdict
        if forAnotherBoard {
            verdict = .wrongDevice
        } else if !mismatched.isEmpty {
            verdict = .tampered
        } else if verified.count < 3 {
            verdict = .unknown
        } else if !patched.isEmpty {
            verdict = .customBuild
        } else {
            verdict = .stock
        }
        var summary: String
        switch verdict {
        case .stock:
            summary = "All \(verified.count) firmware objects match Apple's build manifest."
        case .customBuild:
            summary = "\(verified.count) of Apple's own objects match its build manifest. "
                + "\(patched.map(\.key).sorted().joined(separator: ", ")) don't — that is what a locally built .ipsw replaces, "
                + "so those parts can't be checked against Apple."
        case .tampered:
            summary = "Doesn't match Apple's build manifest: "
                + mismatched.map { entry -> String in
                    var text = "\(entry.key) (expected \(entry.expected ?? "?"), found \(entry.actual ?? "?")"
                    if let type = entry.payloadType { text += ", measured as payload type \(type)" }
                    return text + ")"
                }.joined(separator: "; ")
                + ". Nothing from this firmware is sent to a HomePod."
        case .unknown:
            summary = "Only \(verified.count) objects could be checked against Apple's build manifest."
        case .wrongDevice:
            summary = DonorGuard.wrongDeviceSentence(deviceClass: deviceClass ?? "",
                                                     productTypes: supportedProductTypes ?? [])
                + " Its digests may all match — it is Apple's own file — but it is not HomePod firmware and "
                + "nothing from it is sent to a HomePod. (It is the right DONOR for the 13.4.8 build recipe, "
                + "which only borrows its restore ramdisk.)"
        }
        if let identity { summary += " " + identity.note }
        var report = FirmwareVerification(version: version, build: build, checkedAt: now,
                                          verdict: verdict, checks: checks, summary: summary,
                                          identity: identity?.chosen.label,
                                          identityCandidates: identity?.all.map(\.label),
                                          deviceClass: identity?.chosen.deviceClass,
                                          supportedProductTypes: supportedProductTypes)
        let provenance = FirmwareProvenance.assess(report)
        report.provenance = provenance.label
        if let sentence = provenance.sentence(for: report) { report.summary += " " + sentence }
        return report
    }
}
