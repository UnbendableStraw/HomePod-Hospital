import Foundation

// MARK: - A boot set has to be ONE set
//
// RETRACTION of something this project believed all week: you CANNOT mix boot
// objects from different builds. Measured at instruction level on 2026-11-24
// (multipod/softdfu/FINDINGS-2026-11-23.md, "RETRACTION: cross-version
// mix-and-match is BLOCKED by manifest-digest pinning"):
//
//   * The SecureROM latches the SHA-1 of the verified LLB's IM4M into PMGR
//     scratch — `0x2_0E029000 +0x40..+0x53` — and sets +0x00 bit 4 ("pinned
//     digest valid") and bit 3 ("enforce pinning") for everything that comes
//     after it.
//   * LLB then memcmps stage 2's own manifest digest against that latched
//     value (compare call at `0x18038c6c8`, reject at `0x18038c6cc`) and
//     refuses to run it on mismatch. The identical gate is in all six images
//     we hold, ROM included.
//   * The one property that waives the check is `AMNM` ("allow mix and
//     match") in the loaded image's manifest. It is ABSENT from all four
//     genuine tickets we hold, for both ECIDs and both builds.
//
// The consequence for this app, in plain words: an LLB from one build with an
// iBoot from another is rejected by hardware before a single line of our code
// runs, and the pod then looks dead. Nobody gets a useful error out of that, so
// the app has to refuse the set itself, up front, and say why.
//
// Two things make a set one set, and this file checks both:
//
//  1. THE TICKET. The hardware compares IM4M digests, so every signed object in
//     a set must carry the same IM4M. That is stricter than "same build": the
//     same build signed with two different tickets is also a mismatch, because
//     the two IM4Ms hash differently. Verified on our own files — a flash set
//     built for one pod (llb/ibot/dtre/sepi) shares one IM4M; the DFU pair
//     built from a fresh nonce ticket shares a different one.
//  2. THE COMPONENT VERSION. Objects from the same Apple project carry the same
//     version string in their IM4P description, and in a genuine build they
//     match exactly: audioOS 18.3 (22K557) has `iBoot-11881.80.57` on all four
//     of LLB, iBoot, iBSS and iBEC; 13.4.8 (17M61) has `iBoot-5540.140.12` on
//     all four. A set with two different `iBoot-*` strings in it is a
//     hand-assembled mixture, whatever its BuildManifest claims.
//
// Scope, deliberately: pinning bites on a FLASH boot (stage 2 and later). An
// image the ROM loads over USB in DFU gets an exempt descriptor, which is why
// the DIAGS boot can legitimately drive an 11.2 kernelcache with 18.3 boot
// loaders over USB and does. So `BootSetDelivery` decides whether a mismatch
// is a refusal or a note.

/// Which Apple project a boot object was built by, taken from the part of its
/// IM4P description before the first "-" (`iBoot-11881.80.57` -> "iBoot").
/// Objects in one family must carry the identical version string.
public struct BootObjectFamily: Sendable, Equatable, Hashable {
    public let name: String
    public init(name: String) { self.name = name }

    /// nil when the description isn't a `Project-1234.5.6` version string
    /// (SEP firmware carries a hex blob there, ramdisks carry "Unknown").
    public static func from(description: String?) -> BootObjectFamily? {
        guard let description, let dash = description.firstIndex(of: "-") else { return nil }
        let name = String(description[..<dash])
        let rest = description[description.index(after: dash)...]
        guard !name.isEmpty, name.count <= 48, name.allSatisfy({ $0.isLetter || $0 == "_" }),
              let first = rest.first, first.isNumber else { return nil }
        return BootObjectFamily(name: name)
    }

    /// "boot loader" reads better than "iBoot" in a sentence about LLB + iBoot.
    public var plainName: String {
        switch name {
        case "iBoot": return "boot loader"
        case "EmbeddedDeviceTrees": return "device tree"
        case "KernelCacheBuilder", "KernelCacheBuilder_release": return "kernel"
        default: return name
        }
    }
}

/// One boot object in a set, as far as we can read it without Apple's keys.
public struct BootObject: Sendable, Equatable, Identifiable {
    /// What to call it in a message: the file name, or the BuildManifest key.
    public let name: String
    /// IM4P type, e.g. "illb", "ibot", "ibss", "ibec", "dtre", "rkrn".
    public let fourcc: String?
    /// The IM4P description — the component's own version string.
    public let version: String?
    /// SHA-1 (hex) of the attached IM4M. nil for a bare, unsigned .im4p.
    public let ticketDigest: String?
    /// The manifest carries `AMNM`, which waives digest pinning. No genuine
    /// HomePod ticket we have seen does.
    public let allowsMixAndMatch: Bool

    public var id: String { name }
    public var family: BootObjectFamily? { BootObjectFamily.from(description: version) }

    public init(name: String, fourcc: String?, version: String?,
                ticketDigest: String?, allowsMixAndMatch: Bool) {
        self.name = name
        self.fourcc = fourcc
        self.version = version
        self.ticketDigest = ticketDigest
        self.allowsMixAndMatch = allowsMixAndMatch
    }

    /// `LLB.b238a.RELEASE.im4p (illb, iBoot-11881.80.57)`
    public var label: String {
        var bits: [String] = []
        if let fourcc { bits.append(fourcc) }
        if let version { bits.append(version) }
        return bits.isEmpty ? name : "\(name) (\(bits.joined(separator: ", ")))"
    }
}

/// How the set reaches the HomePod. The hardware treats the two differently.
public enum BootSetDelivery: Sendable, Equatable {
    /// Written to the pod's flash and cold-booted. Digest pinning is enforced
    /// from stage 2 onwards: a mismatch is rejected by hardware.
    case flash
    /// Sent over USB to a HomePod in DFU. The ROM gives the image it loads an
    /// exempt descriptor, so a mixed set can still boot — our own DIAGS boot
    /// relies on that. Worth saying out loud, not worth refusing.
    case usbDFU

    public var enforcesPinning: Bool { self == .flash }
}

/// One reason a set isn't a set.
public struct BootSetMismatch: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// Two different IM4Ms — exactly what the hardware compares.
        case ticket
        /// Two different versions of the same component family.
        case componentVersion
    }

    public let kind: Kind
    /// The objects that disagree, grouped: one entry per distinct value.
    public let groups: [(value: String, objects: [BootObject])]
    /// One line: what disagrees.
    public let headline: String
    /// The paragraph a tech should read, naming both sides.
    public let explanation: String

    public static func == (a: BootSetMismatch, b: BootSetMismatch) -> Bool {
        a.kind == b.kind && a.headline == b.headline && a.explanation == b.explanation
            && a.groups.map(\.value) == b.groups.map(\.value)
            && a.groups.map(\.objects) == b.groups.map(\.objects)
    }
}

public enum BootSetConsistency {
    /// The catalog entry that explains this to the user. Raised by this
    /// preflight, never matched out of a log.
    public static let issueID = "fw.mixedBuild"

    /// Every way `objects` fail to be one set. Empty means consistent as far as
    /// we can tell — objects we can't read a version or a ticket out of are
    /// skipped rather than guessed at.
    public static func check(_ objects: [BootObject]) -> [BootSetMismatch] {
        var out: [BootSetMismatch] = []

        // 1. The ticket. Ignore unsigned .im4p files: they are not yet part of
        //    a signed set, and an object whose manifest carries AMNM is exempt.
        let signed = objects.filter { $0.ticketDigest != nil && !$0.allowsMixAndMatch }
        let byTicket = group(signed) { $0.ticketDigest ?? "" }
        if byTicket.count > 1 {
            let names = byTicket.map { g in
                "\(short(g.value)): " + g.objects.map(\.name).joined(separator: ", ")
            }
            out.append(BootSetMismatch(
                kind: .ticket,
                groups: byTicket,
                headline: "These files were signed with \(byTicket.count) different tickets.",
                explanation: """
                    The HomePod's boot ROM latches the SHA-1 of the first signed manifest it \
                    verifies and makes every later stage match it. These files carry \
                    \(byTicket.count) different manifests, so whichever one boots first will \
                    make the hardware reject the rest — before any of this app's code runs, and \
                    the pod will look dead rather than report an error. Use one set, signed in \
                    one go, for one HomePod.

                    """ + names.joined(separator: "\n")))
        }

        // 2. The component version, within each family.
        var families: [BootObjectFamily: [BootObject]] = [:]
        for o in objects {
            guard let f = o.family, let _ = o.version else { continue }
            families[f, default: []].append(o)
        }
        for (family, members) in families.sorted(by: { $0.key.name < $1.key.name }) {
            let byVersion = group(members) { $0.version ?? "" }
            guard byVersion.count > 1 else { continue }
            let lines = byVersion.map { g in
                "\(g.value): " + g.objects.map(\.name).joined(separator: ", ")
            }
            let versions = byVersion.map(\.value)
            out.append(BootSetMismatch(
                kind: .componentVersion,
                groups: byVersion,
                headline: "Two different \(family.plainName) builds in one set: " + versions.joined(separator: " and ") + ".",
                explanation: """
                    Every \(family.plainName) object in a genuine build carries the same version \
                    string. This set has \(versions.count) of them, so it was assembled by hand \
                    out of more than one build. The HomePod's boot ROM pins the first manifest it \
                    verifies and makes every later stage match, so a mixed set is rejected by the \
                    hardware itself — there is no flag in Apple's tickets that waives it \
                    (the one that would, AMNM, is in none of them).

                    """ + lines.joined(separator: "\n")))
        }
        return out
    }

    /// The refusal to show, or nil when the set may proceed. A mixed set sent
    /// over USB is a note, not a refusal: the ROM exempts the image it loads,
    /// which is what lets the DIAGS boot drive an old kernelcache on purpose.
    public static func refusal(for objects: [BootObject], delivery: BootSetDelivery, action: String) -> String? {
        let problems = check(objects)
        guard !problems.isEmpty, delivery.enforcesPinning else { return nil }
        return "\(action) was stopped before anything was written.\n\n"
            + problems.map { $0.headline + "\n\n" + $0.explanation }.joined(separator: "\n\n")
    }

    /// What to put in the log for a set that is going out over USB anyway.
    public static func note(for objects: [BootObject], delivery: BootSetDelivery) -> String? {
        let problems = check(objects)
        guard !problems.isEmpty else { return nil }
        let heads = problems.map(\.headline).joined(separator: " ")
        guard !delivery.enforcesPinning else { return heads }
        return heads + " Over USB that is allowed — the boot ROM exempts the image it loads — "
            + "but the same set written to flash would be rejected by the hardware."
    }

    // MARK: helpers

    private static func group(_ objects: [BootObject], by key: (BootObject) -> String) -> [(value: String, objects: [BootObject])] {
        var order: [String] = []
        var buckets: [String: [BootObject]] = [:]
        for o in objects {
            let k = key(o)
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(o)
        }
        return order.map { (value: $0, objects: buckets[$0] ?? []) }
    }

    private static func short(_ digest: String) -> String {
        "ticket " + String(digest.prefix(8))
    }
}

// MARK: - Reading a boot object
//
// The DER reader, the IM4P/IM4M readers and SHA-1 all live in IMG4.swift; this
// only asks them the three questions a set-consistency check needs.

public enum BootObjectReader {
    /// What this object is and which set it belongs to. nil when the bytes
    /// aren't an IMG4 container or a loose IM4P.
    public static func object(named name: String, from data: Data) -> BootObject? {
        guard let root = try? DER.element(in: data), root.isSequence,
              let children = try? DER.children(of: root, in: data),
              let first = children.first, let magic = DER.string(first, in: data) else { return nil }

        let payload: DERElement
        var ticket: Data?
        switch magic {
        case "IM4P":
            payload = root
        case "IMG4":
            guard let inner = children.dropFirst().first(where: { $0.isSequence }) else { return nil }
            payload = inner
            // The ticket rides in the [0] box next to the payload.
            if let box = children.first(where: { $0.cls == .contextSpecific && $0.tag == 0 }) {
                ticket = DER.bytes(of: box, in: data)
            }
        default:
            return nil
        }

        guard let parts = try? DER.children(of: payload, in: data) else { return nil }
        var strings = parts.compactMap { DER.string($0, in: data) }
        if strings.first == "IM4P" { strings.removeFirst() }

        // AMNM is read through the ticket parser rather than by searching for
        // the four letters, so a description that happens to contain them
        // can't be mistaken for the real property.
        let allowsMixAndMatch = ticket.flatMap { try? IM4M.parse($0) }?.hasAMNM ?? false
        return BootObject(name: name,
                          fourcc: strings.first,
                          version: strings.count > 1 ? strings[1] : nil,
                          ticketDigest: ticket.map { FirmwareHash.hex(FirmwareHash.sha1($0)) },
                          allowsMixAndMatch: allowsMixAndMatch)
    }

    public static func object(at url: URL) throws -> BootObject? {
        object(named: url.lastPathComponent, from: try Data(contentsOf: url))
    }

    /// Every `.img4` / `.im4p` in a folder, for a set that was built on disk
    /// (an SSHRD or DIAGS image set, a Nicotine payload's img4 folder).
    public static func objects(inFolder folder: URL) -> [BootObject] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        return names.compactMap { name in
            guard name.hasSuffix(".img4") || name.hasSuffix(".im4p") else { return nil }
            return (try? object(at: folder.appendingPathComponent(name))) ?? nil
        }
    }
}
