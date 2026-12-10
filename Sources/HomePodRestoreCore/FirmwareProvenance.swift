import Foundation

// MARK: - Where an .ipsw's boot loaders come from
//
// On 2026-11-24 two IPSWs the bench had treated as stock for a day turned out
// to carry ra1nsn0w-patched DFU stages (`homepodstuff/18.3.ipsw` and
// `26.0.1.ipsw`, research log "CORRECTION: the 18.3 and 26.0.1 IPSWs on this
// Mac are CUSTOM builds"). Nothing about the files gave it away: same size,
// valid IM4P, same version string. Only Apple's per-object `Digest` in the
// BuildManifest caught it — DeviceTree, LLB, iBoot and the kernel cache all
// matched; iBSS and iBEC did not. Both patched iBECs print
// "Entering ra1nsn0w mode, starting command prompt" where Apple's prints
// "Entering recovery mode, …" (an in-place patch, same length).
//
// Two facts from the same correction make the DFU stages checkable even
// when the manifest's own iBSS/iBEC entry can't be trusted on its own:
//
//   The genuine iBSS im4p IS the genuine LLB im4p with its type four-character
//   code rewritten `illb` -> `ibss`, and iBEC is iBoot with `ibot` -> `ibec`.
//   Doing exactly that reproduces Apple's published SHA-1 for all four files
//   on both builds (22K557 and 23J362) — four matches — "exactly as in 5540".
//
// So for a DFU stage that fails its digest, this file asks two more
// questions: does the payload carry the ra1nsn0w banner, and does the flash
// twin in the same archive, with the 4CC rewritten, hash to what the manifest
// expects for the DFU stage? Either answer turns "doesn't match" into
// "patched DFU stages (ra1nsn0w)": the manifest's expectation is Apple's own,
// the file is a replacement, and the genuine one can be rebuilt from LLB /
// iBoot. A mismatch with neither answer is just "modified".
//
// This is a label, not a gate. The gate is FirmwareVerifier: a makeipsw.sh
// (or makeipsw13.sh) build replaces iBSS/iBEC on purpose — every restore this
// app does boots on ra1nsn0w-patched loaders — and the Firmware page should
// say so in plain words rather than hide it behind "custom build".

/// One of four words for where an archive's boot loaders come from.
public enum ProvenanceVerdict: String, Codable, Sendable, Equatable {
    /// iBSS, iBEC, LLB and iBoot all match Apple's digests.
    case stock
    /// LLB and iBoot are Apple's; iBSS and/or iBEC are replacements that
    /// carry the ra1nsn0w banner or whose manifest digest is confirmed from
    /// the flash twin. What every makeipsw.sh / makeipsw13.sh build is.
    case patchedDFUStages
    /// Something that should be Apple's isn't, and nothing explains it.
    case modified
    /// Apple's own file for another board (the j42dap Apple TV HD donor).
    case wrongDevice
    /// The four stages weren't all there to check.
    case unknown

    public var label: String {
        switch self {
        case .stock: return "stock"
        case .patchedDFUStages: return "patched DFU stages (ra1nsn0w)"
        case .modified: return "modified"
        case .wrongDevice: return "wrong device"
        case .unknown: return "not fully checked"
        }
    }

    /// One sentence for the Firmware page, or nil when the summary already
    /// says everything (wrong device) or nothing was looked at.
    public func sentence(for report: FirmwareVerification) -> String? {
        let stages = FirmwareProvenance.dfuStages + FirmwareProvenance.flashStages
        let seen = stages.compactMap { report.check($0) }
        guard !seen.isEmpty else { return nil }
        switch self {
        case .wrongDevice:
            return nil
        case .stock:
            return "Boot loaders: stock — iBSS, iBEC, LLB and iBoot all match Apple's digests."
        case .patchedDFUStages:
            let evidence = FirmwareProvenance.dfuStages.compactMap { key -> String? in
                guard let check = report.check(key), check.result != .verified else { return nil }
                var reasons: [String] = []
                if check.patchSignature != nil {
                    reasons.append("prints \"\(FirmwareProvenance.ra1nsn0wBanner)\"")
                }
                if let twin = check.genuineTwin {
                    reasons.append("the manifest's digest for it is \(twin)'s with the type rewritten, so the genuine one is recoverable from \(twin)")
                }
                return "\(key) " + (reasons.isEmpty ? "doesn't match" : reasons.joined(separator: "; "))
            }
            return "Boot loaders: patched DFU stages (ra1nsn0w) — " + evidence.joined(separator: ". ")
                + ". LLB and iBoot are Apple's own. This is what a makeipsw build looks like."
        case .modified:
            let bad = stages.filter { key in
                guard let check = report.check(key) else { return false }
                return check.result == .mismatch
                    || (check.result == .patched && check.patchSignature == nil && check.genuineTwin == nil)
            }
            return "Boot loaders: modified — \(bad.joined(separator: ", ")) " + (bad.count == 1 ? "doesn't" : "don't")
                + " match Apple's digests and carry no patch signature this app knows."
        case .unknown:
            let absent = stages.filter { key in
                guard let check = report.check(key) else { return true }
                return ![.verified, .patched, .mismatch].contains(check.result)
            }
            return "Boot loaders: not fully checked (\(absent.joined(separator: ", ")) " + (absent.count == 1 ? "wasn't" : "weren't") + " checked)."
        }
    }
}

public enum FirmwareProvenance {
    /// The two stages a restore sends over USB.
    public static let dfuStages = ["iBSS", "iBEC"]
    /// The two stages the pod boots from flash — and that the DFU stages are
    /// byte-for-byte copies of, four-character type aside.
    public static let flashStages = ["LLB", "iBoot"]
    /// DFU stage -> the flash stage it is a copy of.
    public static let flashTwin: [String: String] = ["iBSS": "LLB", "iBEC": "iBoot"]
    /// Manifest key -> the four-character type its IM4P carries.
    public static let fourCC: [String: String] = ["iBSS": "ibss", "iBEC": "ibec", "LLB": "illb", "iBoot": "ibot"]

    /// What a ra1nsn0w-patched boot loader prints where Apple's prints
    /// "Entering recovery mode" (same length, patched in place).
    public static let ra1nsn0wBanner = "Entering ra1nsn0w mode"
    public static let ra1nsn0w = "ra1nsn0w"

    /// Objects bigger than this aren't searched for a banner string (a boot
    /// loader is well under 1 MB; the search is linear).
    public static let searchLimit = 8 * 1024 * 1024

    /// The patch signature the bytes carry, if any. Looks at the raw IM4P:
    /// a ra1nsn0w-patched stage is re-packed unencrypted by makeipsw's
    /// `img4tool -e -p`, so the banner is in clear. Apple's encrypted
    /// 17M61 loaders never show a banner — and never need to, because they
    /// verify by digest.
    public static func patchSignature(in bytes: Data) -> String? {
        guard bytes.count <= searchLimit, !bytes.isEmpty else { return nil }
        return bytes.range(of: Data(ra1nsn0wBanner.utf8)) != nil ? ra1nsn0w : nil
    }

    /// SHA-1 of `twin`'s IM4P with its four-character type rewritten to the
    /// one `key` carries — what Apple's manifest holds for iBSS when `twin`
    /// is the genuine LLB (and for iBEC when it is iBoot).
    public static func digest(ofTwin twin: Data, as key: String) -> Data? {
        guard let type = fourCC[key] else { return nil }
        return IM4P.digest(in: twin, payloadType: type)
    }

    /// Fills `patchSignature` and `genuineTwin` on the DFU-stage checks.
    /// `stages` holds the bytes of whichever of iBSS/iBEC/LLB/iBoot the
    /// archive had; a stage that is missing is simply left unannotated.
    public static func annotate(_ checks: inout [FirmwareObjectCheck], stages: [String: Data],
                                identity: BuildManifestIdentity) {
        for index in checks.indices where dfuStages.contains(checks[index].key) {
            let key = checks[index].key
            guard let bytes = stages[key] else { continue }
            if checks[index].result != .verified, let signature = patchSignature(in: bytes) {
                checks[index].patchSignature = signature
            }
            // Only a stage that FAILED its own digest needs the twin: for one
            // that passed, the twin match is implied (four SHA-1 matches).
            guard checks[index].result == .patched || checks[index].result == .mismatch,
                  let twinKey = flashTwin[key], let twin = stages[twinKey],
                  let expected = identity.object(key)?.digest,
                  let fromTwin = digest(ofTwin: twin, as: key), fromTwin == expected else { continue }
            checks[index].genuineTwin = twinKey
        }
    }

    /// The verdict for a finished verification. Pure: reads only what the
    /// checks already carry, so a saved report can be re-assessed.
    public static func assess(_ report: FirmwareVerification) -> ProvenanceVerdict {
        if report.verdict == .wrongDevice { return .wrongDevice }
        if let deviceClass = report.deviceClass?.lowercased(), !deviceClass.isEmpty,
           deviceClass != BuildManifestReader.homePodDeviceClass {
            return .wrongDevice
        }
        let stageChecks = (dfuStages + flashStages).compactMap { report.check($0) }
        guard !stageChecks.isEmpty else { return .unknown }

        // Anything Apple ships that doesn't match, DFU stage or not, is
        // "modified" — a patched kernel cache with stock loaders is not stock.
        if report.checks.contains(where: { $0.result == .mismatch }) { return .modified }

        var signed = 0, unexplained = 0, verified = 0
        for key in dfuStages {
            guard let check = report.check(key) else { continue }
            switch check.result {
            case .verified:
                verified += 1
            case .patched, .mismatch:
                if check.patchSignature != nil || check.genuineTwin != nil { signed += 1 } else { unexplained += 1 }
            default:
                break
            }
        }
        if unexplained > 0 { return .modified }
        if signed > 0 { return .patchedDFUStages }
        let flashVerified = flashStages.allSatisfy { report.check($0)?.result == .verified }
        if verified == dfuStages.count && flashVerified { return .stock }
        return .unknown
    }
}
