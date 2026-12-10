import Foundation

// MARK: - Decoding a RELEASE iBoot boot log
//
// A HomePod's UART boot log is almost unreadable on a shipped unit, because
// RELEASE builds of iBoot and LLB strip their log message strings. What is
// left is lines like
//
//     3f29a2871f24e38:176
//     1766514c6672593:595
//
// Every log call still emits `<tag>:<line>` with "%llx:%d": `line` is the
// source line number and `tag` is a 60-bit constant identifying the source
// FILE. The tag is not a stored literal — a tiny per-file helper assembles it
// at run time (`movz x9` + three `movk`, then `stp x9, x8, [sp]`, then `ret`),
// which is why byte-searching an image for one finds nothing, and why these
// logs have stayed opaque.
//
// The tags are build constants and survive recompilation: 29 of them are
// shared by all three iBoot generations we hold (5540 / 11881 / 13822), so a
// log from a build we do not have still resolves to a known source file. On a
// real log from iBoot-15387 — a build we have never held — 32 of 35 distinct
// `tag:line` pairs resolved.
//
// What ships here is OURS: the index tables in `Resources/bootlog/*.tags.tsv`
// and the subsystem labels in `SUBSYSTEMS.tsv`, both produced by our own
// analysis. Building a new index needs a decrypted Apple image and stays
// outside the app (multipod/bootlog/bootlog.py); none of Apple's bytes are in
// this repository or in the app.
//
// Honest limits, carried over from that work:
//   * Line numbers match exactly only for a build we hold an index for.
//     Across builds you get file-level attribution, which is most of the value.
//   * Five of the seventeen tags in our sample log have no string references in
//     the functions that emit them, so they are identified but unnamed.
//   * `tag:line` is a log line, not a failure. A perfectly healthy boot prints
//     dozens of them.

/// One place in one image that emits a given `tag:line`.
public struct BootLogEmitSite: Sendable, Equatable, Hashable {
    /// Index name, e.g. "iBoot-11881" or "LLB-5540".
    public let image: String
    /// Source line number, when the indexer could recover it.
    public let line: Int?
    /// Virtual address of the emitting instruction, e.g. "0x87000b42c".
    public let address: String

    public init(image: String, line: Int?, address: String) {
        self.image = image
        self.line = line
        self.address = address
    }
}

/// How well a logged `tag:line` matched our tables.
public enum BootLogMatch: String, Sendable, Equatable, Codable {
    /// This exact tag AND line number are in an index: we know the instruction.
    case exact
    /// The tag is known (so the source file is), the line isn't in our builds.
    case fileKnown
    /// The tag appears in no index we hold: a source file we have never seen.
    case unknown

    public var label: String {
        switch self {
        case .exact: return "exact"
        case .fileKnown: return "file known"
        case .unknown: return "unknown file"
        }
    }
}

/// The shipped tag tables: tag -> emit sites, and tag -> subsystem label.
public struct BootLogTagIndex: Sendable, Equatable {
    /// Normalised tag -> every site that emits it, across every loaded index.
    public let sites: [String: [BootLogEmitSite]]
    /// Normalised tag -> our subsystem label. A tag can be in `sites` without
    /// a label: identified, but with no strings to name it from.
    public let subsystems: [String: String]
    /// Which index files were loaded, e.g. ["LLB-5540", "iBoot-11881", …].
    public let images: [String]

    public var tagCount: Int { sites.count }
    public var isEmpty: Bool { sites.isEmpty }

    public init(sites: [String: [BootLogEmitSite]], subsystems: [String: String], images: [String]) {
        self.sites = sites
        self.subsystems = subsystems
        self.images = images
    }

    /// Tags are printed with "%llx", so the same tag can arrive with a
    /// different number of leading zeros. Everything is keyed on 15 hex digits,
    /// the width of a 60-bit tag.
    public static func normalise(tag: String) -> String? {
        guard let v = UInt64(tag, radix: 16) else { return nil }
        return String(format: "%015llx", v)
    }

    /// Reads every `*.tags.tsv` in `directory`, plus `SUBSYSTEMS.tsv` if it is
    /// there. A file that can't be read is skipped rather than fatal: a partly
    /// loaded index still decodes most of a log.
    public static func load(from directory: URL) -> BootLogTagIndex {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        var sites: [String: [BootLogEmitSite]] = [:]
        var images: [String] = []
        for name in names.sorted() where name.hasSuffix(".tags.tsv") {
            let image = String(name.dropLast(".tags.tsv".count))
            guard let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) else { continue }
            var found = false
            for raw in text.split(whereSeparator: \.isNewline) {
                if raw.hasPrefix("#") { continue }
                let cols = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 3, let tag = normalise(tag: cols[0].trimmingCharacters(in: .whitespaces)) else { continue }
                let line = Int(cols[1].trimmingCharacters(in: .whitespaces))
                sites[tag, default: []].append(BootLogEmitSite(image: image, line: line,
                                                               address: cols[2].trimmingCharacters(in: .whitespaces)))
                found = true
            }
            if found { images.append(image) }
        }
        var subsystems: [String: String] = [:]
        if let text = try? String(contentsOf: directory.appendingPathComponent("SUBSYSTEMS.tsv"), encoding: .utf8) {
            for raw in text.split(whereSeparator: \.isNewline) {
                if raw.hasPrefix("#") { continue }
                let cols = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard cols.count >= 2, let tag = normalise(tag: cols[0].trimmingCharacters(in: .whitespaces)) else { continue }
                let label = cols[1].trimmingCharacters(in: .whitespaces)
                if !label.isEmpty { subsystems[tag] = label }
            }
        }
        return BootLogTagIndex(sites: sites, subsystems: subsystems, images: images)
    }

    /// The tables shipped with the app: `…/HomePod Hospital.app/Contents/Resources/bootlog`,
    /// falling back to `Resources/bootlog` beside the sources when running from
    /// a checkout. Same shape as `SSHRamdiskBuilder.locateScript()`.
    public static func bundledDirectory() -> URL? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let u = res.appendingPathComponent("bootlog", isDirectory: true)
            if fm.fileExists(atPath: u.appendingPathComponent("SUBSYSTEMS.tsv").path) { return u }
        }
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/bootlog", isDirectory: true)
        return fm.fileExists(atPath: dev.appendingPathComponent("SUBSYSTEMS.tsv").path) ? dev : nil
    }

    /// nil when the tables aren't where they should be (a damaged app bundle).
    public static func bundled() -> BootLogTagIndex? {
        guard let dir = bundledDirectory() else { return nil }
        let index = load(from: dir)
        return index.isEmpty ? nil : index
    }
}

/// One distinct `tag:line` seen in a log, resolved against the tables.
public struct BootLogEmission: Identifiable, Sendable, Equatable {
    public let tag: String
    public let line: Int
    public let match: BootLogMatch
    /// Our label for the source file, when we have one.
    public let subsystem: String?
    /// Images whose index holds this tag.
    public let images: [String]
    /// Exact `tag:line` hits, with the address that emits them.
    public let exactSites: [BootLogEmitSite]
    /// How many times the log printed this pair.
    public let occurrences: Int
    /// 0-based position of its first appearance among the distinct pairs.
    public let order: Int

    public var id: String { "\(tag):\(line)" }

    /// A 60-bit tag prints as at most 15 hex digits. Anything wider cannot be
    /// an iBoot source-file tag, so it is another component's log or a hex
    /// string in the output that happens to have this shape.
    public var isTooWideForATag: Bool { tag.count > 15 }

    /// What the source file is called, as far as we can say.
    public var sourceDescription: String {
        if let subsystem { return subsystem }
        switch match {
        case .unknown:
            return isTooWideForATag
                ? "not an iBoot tag — wider than 60 bits, so another component's log or coincidental hex"
                : "a source file that is in no build we hold"
        default:
            return "an identified source file we have no name for (no strings in the functions that emit it)"
        }
    }

    /// The label without its parenthesised list of strings, for a one-line
    /// chain of what the boot reached. nil for a tag we can't name.
    public var subsystemName: String? {
        guard let subsystem, !subsystem.hasPrefix("("), !subsystem.hasPrefix("UNKNOWN") else { return nil }
        if let cut = subsystem.range(of: " (") { return String(subsystem[..<cut.lowerBound]) }
        return subsystem
    }

    /// `1766514c6672593:595  NAND/ASP partition + bdev registration  (exact, iBoot-11881@0x…)`
    public var displayLine: String {
        var s = "\(id)  \(sourceDescription)"
        switch match {
        case .exact:
            let where_ = exactSites.prefix(2).map { "\($0.image)@\($0.address)" }.joined(separator: ", ")
            s += "  (exact: \(where_))"
        case .fileKnown:
            s += "  (file known from \(images.joined(separator: ", ")); line \(line) isn't in those builds)"
        case .unknown:
            break
        }
        if occurrences > 1 { s += "  ×\(occurrences)" }
        return s
    }
}

/// A decoded boot log: which subsystems the boot reached, and where it stopped.
public struct BootLogReport: Sendable, Equatable {
    /// Distinct pairs, in the order they first appear in the log.
    public let emissions: [BootLogEmission]
    /// How many `tag:line` lines the log held in total.
    public let totalLines: Int
    /// The last pair the log printed that could be an iBoot tag at all — where
    /// the boot got to before it stopped talking. That is not the same as where
    /// it FAILED (see `summary`).
    public let lastReached: BootLogEmission?
    /// The last pair that resolved to a source file we know. Preferred for
    /// "where it stopped", because it is the last point we can name.
    public let lastResolved: BootLogEmission?
    /// Named subsystems the boot touched, in the order they first appear.
    public let subsystemsReached: [String]
    /// Which of our indexes the log's tags matched.
    public let imagesSeen: [String]
    /// Plain-text lines that change how the capture reads (hand-off marker,
    /// build-identity alarm, patched boot loader), in the order they appear.
    public let notable: [BootLogNotableLine]

    public init(emissions: [BootLogEmission], totalLines: Int, lastReached: BootLogEmission?,
                lastResolved: BootLogEmission?, subsystemsReached: [String], imagesSeen: [String],
                notable: [BootLogNotableLine] = []) {
        self.emissions = emissions
        self.totalLines = totalLines
        self.lastReached = lastReached
        self.lastResolved = lastResolved
        self.subsystemsReached = subsystemsReached
        self.imagesSeen = imagesSeen
        self.notable = notable
    }

    /// iBoot printed its hand-off line: whatever follows is the kernel's, and
    /// on a production pod the kernel prints nothing (R38.3).
    public var reachedKernelHandoff: Bool { notable.contains(.endOfIBootStage2) }
    /// The lines worth acting on.
    public var alarms: [BootLogNotableLine] { notable.filter(\.isAlarm) }

    public var distinctCount: Int { emissions.count }
    public var exactCount: Int { emissions.filter { $0.match == .exact }.count }
    public var resolvedCount: Int { emissions.filter { $0.match != .unknown }.count }
    public var isEmpty: Bool { totalLines == 0 }

    /// Rows for the UI, in the same shape the full-diagnostics report uses.
    public var rows: [DiagRow] {
        var rows: [DiagRow] = []
        for (i, line) in alarms.enumerated() {
            rows.append(DiagRow(id: "bootlog.alarm.\(i)", label: line.title, value: line.explanation,
                                verdict: .warn, note: nil))
        }
        guard !isEmpty else {
            rows.append(DiagRow(id: "bootlog.none", label: "Boot log", value: "no tagged lines",
                                verdict: .info,
                                note: "Nothing in this capture looks like iBoot's `tag:line` output. A DIAGS or Linux boot log won't have any; a RELEASE iBoot/LLB log will."))
            return rows
        }
        rows.append(DiagRow(id: "bootlog.lines", label: "Tagged log lines",
                            value: "\(totalLines) lines, \(distinctCount) distinct",
                            verdict: .info,
                            note: "A healthy boot prints plenty of these — a tagged line is a log call, not a failure."))
        rows.append(DiagRow(id: "bootlog.resolved", label: "Resolved",
                            value: "\(resolvedCount) of \(distinctCount) to a known source file, \(exactCount) exactly",
                            verdict: resolvedCount == distinctCount ? .pass : .info,
                            note: imagesSeen.isEmpty ? nil
                                : "Matched against our indexes for " + imagesSeen.joined(separator: ", ")
                                  + ". An unresolved tag means a source file that is in no build we hold, not a fault."))
        if !subsystemsReached.isEmpty {
            rows.append(DiagRow(id: "bootlog.subsystems", label: "Subsystems reached",
                                value: subsystemsReached.joined(separator: " → "),
                                verdict: .info,
                                note: "In the order the boot first logged from each one."))
        }
        if let last = lastResolved ?? lastReached {
            var note = "The last tagged line in the capture that we can place. If the log just ends here, this is the furthest the boot got — though iBoot may have gone on to something that logs nothing at all."
            if let raw = lastReached, raw.id != last.id {
                note += " The very last tagged line was \(raw.id), which we can't place."
            }
            if reachedKernelHandoff {
                note += " " + BootLogDecoder.silenceAfterStage2Note
            }
            rows.append(DiagRow(id: "bootlog.last", label: "Stopped at", value: last.displayLine,
                                verdict: .info, note: note))
        }
        if reachedKernelHandoff {
            rows.append(DiagRow(id: "bootlog.handoff", label: "Kernel hand-off",
                                value: "iBoot printed “\(BootLogDecoder.endOfIBootStage2Marker)”",
                                verdict: .pass, note: BootLogDecoder.silenceAfterStage2Note))
        }
        rows.append(DiagRow(id: "bootlog.legend", label: "About the tags", value: BootLogDecoder.hashLineLegend,
                            verdict: .info, note: nil))
        return rows
    }

    /// The paragraph to drop into the DIAGS transcript or a support paste.
    public var summary: String {
        guard !isEmpty else {
            var out = ["No iBoot `tag:line` lines in this capture — nothing to decode. RELEASE iBoot and LLB print them; a DIAGS shell or a Linux boot does not."]
            for a in alarms { out.append(a.title.uppercased() + ": " + a.explanation) }
            return out.joined(separator: "\n")
        }
        var out = ["Boot log: \(totalLines) tagged lines, \(distinctCount) distinct, \(resolvedCount) resolved to a known source file (\(exactCount) exactly)."]
        if !subsystemsReached.isEmpty {
            out.append("Reached: " + subsystemsReached.joined(separator: " → ") + ".")
        }
        if let last = lastResolved ?? lastReached {
            out.append("Last line we can place: \(last.displayLine)")
            out.append("That is the furthest this capture shows, not necessarily where it failed — a tagged line is an ordinary log call.")
        }
        if reachedKernelHandoff {
            out.append("iBoot handed off to the kernel. " + BootLogDecoder.silenceAfterStage2Note)
        }
        for a in alarms { out.append(a.title.uppercased() + ": " + a.explanation) }
        out.append("")
        for e in emissions { out.append("  " + e.displayLine) }
        return out.joined(separator: "\n")
    }
}

/// A plain-text console line that changes how the rest of the capture should
/// be read. These are the few lines the research log turned into reading
/// rules; a tagged `<hash>:<line>` is never one of them.
public enum BootLogNotableLine: Equatable, Sendable {
    /// `End of iBootStage2 serial output`: iBoot has handed off to the kernel.
    /// On a production (CPFM:03) pod the kernel's serial console is off
    /// whatever boot-args says, so silence from here on is a SUCCESSFUL boot
    /// (R38.3, R46.1) — confirm it on USB, never from the UART.
    case endOfIBootStage2
    /// `… (built for tvOS 27.2 which is newer than running OS)`: a binary on
    /// the System volume is from a newer build than the one booting. That is a
    /// build-identity alarm — an OTA has landed, or the volume and snapshot
    /// disagree (R57.6).
    case buildIdentityAlarm(String)
    /// `Entering ra1nsn0w mode`: the iBSS/iBEC on the wire is the patched one,
    /// not Apple's (2026-11-24 IPSW provenance correction).
    case patchedBootloader

    public var title: String {
        switch self {
        case .endOfIBootStage2: return "iBoot handed off to the kernel"
        case .buildIdentityAlarm: return "Build-identity alarm"
        case .patchedBootloader: return "Patched boot loader on the wire"
        }
    }

    /// The reading rule, in plain words.
    public var explanation: String {
        switch self {
        case .endOfIBootStage2:
            return BootLogDecoder.silenceAfterStage2Note
        case .buildIdentityAlarm(let detail):
            return "This binary was built for a newer OS than the one running (\(detail)). The System volume "
                + "is carrying files from another build — an OTA has landed, or the live volume and the boot "
                + "snapshot disagree. Check what is actually installed before trusting any result from this "
                + "boot (R57.6)."
        case .patchedBootloader:
            return "The iBSS/iBEC that just ran is a ra1nsn0w-patched one, not Apple's. Fine for an SSH "
                + "ramdisk boot; not fine inside an IPSW that is supposed to be stock."
        }
    }

    /// Something to act on, rather than a landmark.
    public var isAlarm: Bool {
        switch self {
        case .endOfIBootStage2: return false
        case .buildIdentityAlarm, .patchedBootloader: return true
        }
    }
}

public enum BootLogDecoder {
    /// What the `<hash>:<line>` tokens are, for every place the decode is
    /// explained (R12 retraction 1, R46.1): they are log sites, not codes.
    public static let hashLineLegend =
        "`<hash>:<line>` tokens are source-file-hash:line log sites, not error codes. RELEASE iBoot strips "
        + "its message strings and prints the 60-bit id of the source file plus the line number instead; a "
        + "healthy boot prints dozens. An earlier error-code table built on the other reading was wrong and "
        + "has been withdrawn — don't re-derive it."

    /// The reading rule for the end of iBoot's output on a production pod.
    public static let silenceAfterStage2Note =
        "Silence here is normal: on a production pod the kernel's serial console is off regardless of "
        + "boot-args. If the pod enumerates as AudioAccessory on USB, the boot succeeded."

    /// The exact text iBoot prints when it hands off.
    public static let endOfIBootStage2Marker = "End of iBootStage2 serial output"

    /// Classifies one console line. nil for the overwhelming majority.
    public static func notable(in line: String) -> BootLogNotableLine? {
        if line.contains(endOfIBootStage2Marker) { return .endOfIBootStage2 }
        if let r = line.range(of: "which is newer than running OS", options: .caseInsensitive) {
            // Keep "built for tvOS 27.2" from just before the phrase.
            let before = line[..<r.lowerBound]
            let detail: String
            if let b = before.range(of: "built for", options: [.caseInsensitive, .backwards]) {
                detail = String(line[b.lowerBound..<r.upperBound]).trimmingCharacters(in: .whitespaces)
            } else {
                detail = String(line[r]).trimmingCharacters(in: .whitespaces)
            }
            return .buildIdentityAlarm(detail)
        }
        if line.contains("Entering ra1nsn0w mode") { return .patchedBootloader }
        return nil
    }

    /// Every `tag:line` in `log`, in order, as (normalised tag, line).
    ///
    /// iBoot prints the tag with "%llx", so: 13–16 lower-case hex digits, a
    /// colon, then decimal digits, with no letter or digit either side.
    public static func pairs(in log: String) -> [(tag: String, line: Int)] {
        let b = Array(log.utf8)
        func isHex(_ c: UInt8) -> Bool { (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66) }
        func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        func isWordByte(_ c: UInt8) -> Bool {
            isDigit(c) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
        }
        var out: [(String, Int)] = []
        var i = 0
        while i < b.count {
            guard isHex(b[i]), i == 0 || !isWordByte(b[i - 1]) else { i += 1; continue }
            var j = i
            while j < b.count, isHex(b[j]) { j += 1 }
            let hexLength = j - i
            guard hexLength >= 13, hexLength <= 16, j < b.count, b[j] == 0x3A, j + 1 < b.count, isDigit(b[j + 1]) else {
                i = j > i ? j : i + 1
                continue
            }
            var k = j + 1
            while k < b.count, isDigit(b[k]) { k += 1 }
            if k < b.count, isWordByte(b[k]) { i = k; continue }
            let tagText = String(decoding: b[i..<j], as: UTF8.self)
            let lineText = String(decoding: b[(j + 1)..<k], as: UTF8.self)
            if let tag = BootLogTagIndex.normalise(tag: tagText), let line = Int(lineText) {
                out.append((tag, line))
            }
            i = k
        }
        return out
    }

    /// Decodes a captured boot log against the tag tables.
    public static func decode(log: String, index: BootLogTagIndex) -> BootLogReport {
        let found = pairs(in: log)
        var order: [String: Int] = [:]
        var counts: [String: Int] = [:]
        var keys: [String] = []
        for (tag, line) in found {
            let key = "\(tag):\(line)"
            if order[key] == nil { order[key] = keys.count; keys.append(key) }
            counts[key, default: 0] += 1
        }

        var emissions: [BootLogEmission] = []
        var subsystems: [String] = []
        var images: [String] = []
        for (position, key) in keys.enumerated() {
            let parts = key.split(separator: ":")
            let tag = String(parts[0])
            let line = Int(parts[1]) ?? 0
            let all = index.sites[tag] ?? []
            let exact = all.filter { $0.line == line }
            let match: BootLogMatch = !exact.isEmpty ? .exact : (all.isEmpty ? .unknown : .fileKnown)
            var tagImages: [String] = []
            for site in all where !tagImages.contains(site.image) { tagImages.append(site.image) }
            let label = index.subsystems[tag]
            emissions.append(BootLogEmission(tag: tag, line: line, match: match, subsystem: label,
                                             images: tagImages, exactSites: exact,
                                             occurrences: counts[key] ?? 1, order: position))
            if let name = emissions[emissions.count - 1].subsystemName, !subsystems.contains(name) {
                subsystems.append(name)
            }
            for image in tagImages where !images.contains(image) { images.append(image) }
        }

        // Where the boot got to: walk the log backwards, not the distinct list.
        // A 16-digit "tag" can't be an iBoot one, so it doesn't count as a
        // place the boot reached.
        func emission(_ tag: String, _ line: Int) -> BootLogEmission? {
            emissions.first { $0.tag == tag && $0.line == line }
        }
        var lastReached: BootLogEmission?
        var lastResolved: BootLogEmission?
        for (tag, line) in found.reversed() {
            guard let e = emission(tag, line) else { continue }
            if lastReached == nil, !e.isTooWideForATag { lastReached = e }
            if lastResolved == nil, e.match != .unknown { lastResolved = e }
            if lastReached != nil && lastResolved != nil { break }
        }
        var notable: [BootLogNotableLine] = []
        for raw in log.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if let n = BootLogDecoder.notable(in: String(raw)), !notable.contains(n) { notable.append(n) }
        }
        return BootLogReport(emissions: emissions, totalLines: found.count, lastReached: lastReached,
                             lastResolved: lastResolved,
                             subsystemsReached: subsystems, imagesSeen: images.sorted(),
                             notable: notable)
    }

    /// Decodes against the tables shipped with the app. nil when they are
    /// missing, so the caller can say so instead of reporting an empty result.
    public static func decodeWithBundledTables(log: String) -> BootLogReport? {
        guard let index = BootLogTagIndex.bundled() else { return nil }
        return decode(log: log, index: index)
    }
}
