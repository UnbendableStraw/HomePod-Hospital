import Foundation

// MARK: - A live UART console, decoded as it arrives
//
// `BootLogDecoder` summarises a whole captured boot log. This is the other
// half: a streaming decoder for the console as it comes off the wire, one line
// at a time, for the UART Console screen.
//
// The rule that shapes everything here: THE RAW LINE IS NEVER REPLACED. Every
// `UARTConsoleLine` keeps the exact text that arrived, and a decode is only
// ever added alongside it. A wrong translation that hid the original would be
// worse than no translation at all, and on a device this old a wrong
// translation is always possible — the tables cover the images we have
// analysed, not every image a pod can run.
//
// What the decode can say about a `<fileid>:<line>` line, in order of strength:
//   exact      a call site for this file id AND this line is in our tables
//   fileKnown  the source file is in our tables, that line is not
//   unknown     the file id is in no table we hold
// plus, independently of the tables, a note about what the line reliably sits
// NEXT TO in real captures. Those notes are marked INFERRED FROM CONTEXT; they
// are co-occurrence evidence, never a recovered message string.
//
// Nothing here claims a source FILENAME. The id is a 60-bit compile-time
// constant per source file; the function that maps a path to it has not been
// recovered, so no file name is ever shown. See `tools/ibootlog --explain`.

/// What a `<fileid>:<line>` tag reliably appears next to, mined from real
/// captures by `tools/ibootlog/gen_context.py`. Evidence, not a decode.
public struct UARTTagNote: Sendable, Equatable {
    /// Boot phases this tag has been seen in, e.g. "after the iBootStage2 banner".
    public let phases: [String]
    /// Nearest plain-text line above it — the same one on every occurrence.
    public let nearestTextAbove: String?
    /// Nearest plain-text line below it — the same one on every occurrence.
    public let nearestTextBelow: String?
    /// How many occurrences the claim rests on.
    public let support: Int
    /// The pod prints this tag twice (or more) in a row — a per-item loop.
    public let repeatsConsecutively: Bool

    public init(phases: [String], nearestTextAbove: String?, nearestTextBelow: String?,
                support: Int, repeatsConsecutively: Bool) {
        self.phases = phases
        self.nearestTextAbove = nearestTextAbove
        self.nearestTextBelow = nearestTextBelow
        self.support = support
        self.repeatsConsecutively = repeatsConsecutively
    }

    /// One line for the UI, always labelled as inference.
    public var sentence: String {
        var parts: [String] = []
        if let a = nearestTextAbove { parts.append("always just below “\(a)”") }
        if let b = nearestTextBelow { parts.append("always just above “\(b)”") }
        if repeatsConsecutively { parts.append("usually printed more than once in a row") }
        if !phases.isEmpty { parts.append("seen " + phases.joined(separator: " and ")) }
        guard !parts.isEmpty else { return "" }
        return "INFERRED FROM CONTEXT: " + parts.joined(separator: "; ")
            + (support > 1 ? " (\(support) occurrences)" : "")
    }
}

/// The optional context layer: `Resources/bootlog/CONTEXT.tsv`.
///
/// Absent is normal and harmless — the console then shows table decodes only.
public struct UARTTagContext: Sendable, Equatable {
    /// Key is "<15-hex tag>:<line>".
    public let notes: [String: UARTTagNote]

    public var isEmpty: Bool { notes.isEmpty }
    public init(notes: [String: UARTTagNote]) { self.notes = notes }

    public static let empty = UARTTagContext(notes: [:])

    public func note(tag: String, line: Int) -> UARTTagNote? { notes["\(tag):\(line)"] }

    /// Columns: `tag:line`, phases (`|`-separated), nearest text above,
    /// nearest text below, support, flags (`repeat`).
    public static func load(from file: URL) -> UARTTagContext {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .empty }
        var out: [String: UARTTagNote] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            if raw.hasPrefix("#") { continue }
            let c = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 5 else { continue }
            let key = c[0].split(separator: ":")
            guard key.count == 2,
                  let tag = BootLogTagIndex.normalise(tag: String(key[0])),
                  let line = Int(key[1]) else { continue }
            func opt(_ s: String) -> String? {
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : t
            }
            out["\(tag):\(line)"] = UARTTagNote(
                phases: c[1].split(separator: "|").map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty },
                nearestTextAbove: opt(c[2]),
                nearestTextBelow: opt(c[3]),
                support: Int(c[4].trimmingCharacters(in: .whitespaces)) ?? 1,
                repeatsConsecutively: c.count > 5 && c[5].contains("repeat"))
        }
        return UARTTagContext(notes: out)
    }

    /// Beside the shipped tag tables, when it is there.
    public static func bundled() -> UARTTagContext {
        guard let dir = BootLogTagIndex.bundledDirectory() else { return .empty }
        return load(from: dir.appendingPathComponent("CONTEXT.tsv"))
    }
}

/// The `tag:line` pairs that are a panic or a failed assertion rather than an
/// ordinary log call: `Resources/bootlog/FATAL.tsv`, columns `tag`, `line`,
/// `kind`. Absent is harmless — nothing is then marked fatal, and the console
/// says only what it can see.
public struct UARTFatalSites: Sendable, Equatable {
    /// "<tag>:<line>" -> "panic" | "assert"
    public let kinds: [String: String]

    public var isEmpty: Bool { kinds.isEmpty }
    public init(kinds: [String: String]) { self.kinds = kinds }
    public static let empty = UARTFatalSites(kinds: [:])

    public func kind(tag: String, line: Int) -> String? { kinds["\(tag):\(line)"] }

    public static func load(from file: URL) -> UARTFatalSites {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .empty }
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            if raw.hasPrefix("#") { continue }
            let c = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 3,
                  let tag = BootLogTagIndex.normalise(tag: c[0].trimmingCharacters(in: .whitespaces)),
                  let line = Int(c[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let kind = c[2].trimmingCharacters(in: .whitespaces)
            if !kind.isEmpty { out["\(tag):\(line)"] = kind }
        }
        return UARTFatalSites(kinds: out)
    }

    public static func bundled() -> UARTFatalSites {
        guard let dir = BootLogTagIndex.bundledDirectory() else { return .empty }
        return load(from: dir.appendingPathComponent("FATAL.tsv"))
    }
}

/// One decoded `<fileid>:<line>` found inside a console line.
public struct UARTConsoleTag: Sendable, Equatable, Identifiable {
    /// Normalised to 15 hex digits, the width of a 60-bit id. Wider than that
    /// and it cannot be an iBoot id at all.
    public let tag: String
    public let line: Int
    public let match: BootLogMatch
    /// Our subsystem label for the file, from `SUBSYSTEMS.tsv`, when there is one.
    public let subsystem: String?
    /// Images whose table holds this file id.
    public let images: [String]
    /// Call sites that emit exactly this `tag:line`.
    public let exactSites: [BootLogEmitSite]
    /// Known lines in this file nearest to `line`, when the exact line is missing.
    public let nearestKnownLines: [Int]
    public let note: UARTTagNote?
    /// "panic" or "assert" when our table says this exact site is fatal.
    public let fatalKind: String?

    public var id: String { "\(tag):\(line)" }

    /// A short, stable, table-independent handle for the source file, so even
    /// an unplaceable tag is something you can name and compare across boots.
    public var shortLabel: String { "id " + String(tag.prefix(7)) }

    /// Only a panic or a failed assertion is a fault. An ordinary tagged line
    /// is just a log call, and a healthy boot prints dozens of them.
    public var isFatal: Bool { fatalKind != nil }

    /// Wider than 60 bits, so it cannot be an iBoot file id at all.
    public var isTooWideForATag: Bool { tag.count > 15 }

    /// The decode, in one line, for display beside the raw text.
    public var summary: String {
        if isTooWideForATag {
            return "not an iBoot tag — wider than 60 bits, so another component’s output or coincidental hex"
        }
        var s: String
        switch match {
        case .exact:
            s = "\(shortLabel), source line \(line) — a call site in \(images.joined(separator: " + "))"
        case .fileKnown:
            s = "\(shortLabel) is a source file in \(images.joined(separator: " + ")), "
                + "but line \(line) is not among its known call sites"
            if !nearestKnownLines.isEmpty {
                s += " (nearest known: " + nearestKnownLines.map(String.init).joined(separator: ", ") + ")"
            }
        case .unknown:
            s = "\(shortLabel) is in no image we have analysed — iBSS, iBEC and the restore ramdisk are not covered"
        }
        if let subsystem { s += " · " + subsystem }
        if let fatalKind { s = fatalKind.uppercased() + " — " + s }
        return s
    }
}

/// One line of console output, raw plus whatever could be decoded in it.
public struct UARTConsoleLine: Sendable, Equatable, Identifiable {
    public let id: Int
    /// Exactly the bytes that arrived, minus the line terminator. Never edited.
    public let raw: String
    public let receivedAt: Date
    public let tags: [UARTConsoleTag]
    /// A plain-text line that changes how the capture reads: the kernel
    /// hand-off, a build-identity alarm, a patched boot loader. Independent
    /// of the tag tables (`BootLogDecoder.notable(in:)`).
    public let notable: BootLogNotableLine?

    public var hasDecode: Bool { !tags.isEmpty || notable != nil }
    public var isFatal: Bool { tags.contains { $0.isFatal } }
    /// Something to act on (not the hand-off marker, which is good news).
    public var isAlarm: Bool { notable?.isAlarm == true }
    /// Banner / separator lines, worth setting apart in the UI.
    public var isBanner: Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("::") || (t.hasPrefix("====") && t.count > 8)
    }

    public init(id: Int, raw: String, receivedAt: Date, tags: [UARTConsoleTag],
                notable: BootLogNotableLine? = nil) {
        self.id = id
        self.raw = raw
        self.receivedAt = receivedAt
        self.tags = tags
        self.notable = notable
    }
}

/// Splits an incoming UART byte stream into lines and decodes each one.
///
/// Not thread-safe on purpose: feed it from one place (the reader task) and
/// publish the lines it returns.
public final class UARTConsoleStream {
    private let index: BootLogTagIndex
    private let context: UARTTagContext
    private let fatal: UARTFatalSites
    private var pending = ""
    private var nextID = 0

    /// When `End of iBootStage2 serial output` last went by, and whether
    /// anything has arrived since. The UART Console uses this for the
    /// silence note (R38.3/R46.1): on a production pod the kernel prints
    /// nothing to the serial console, so quiet after the hand-off is a
    /// successful boot, not a hang. Reset by the next iBoot banner.
    public private(set) var handoffAt: Date?
    public private(set) var linesSinceHandoff = 0
    /// `BUILD_STYLE: RELEASE` was seen in an iBoot banner this session — the
    /// console cannot read CPFM, but a RELEASE build on a Local boot is what
    /// a production pod runs, so the silence note applies.
    public private(set) var sawReleaseBanner = false

    public init(index: BootLogTagIndex,
                context: UARTTagContext = .empty,
                fatal: UARTFatalSites = .empty) {
        self.index = index
        self.context = context
        self.fatal = fatal
    }

    /// The tables shipped with the app, plus the two optional layers.
    /// nil when the tag tables are missing, so the caller can say so rather
    /// than show an empty decode and imply nothing matched.
    public static func bundled() -> UARTConsoleStream? {
        guard let index = BootLogTagIndex.bundled() else { return nil }
        return UARTConsoleStream(index: index,
                                 context: UARTTagContext.bundled(),
                                 fatal: UARTFatalSites.bundled())
    }

    /// Images the tables cover, for the UI to be honest about coverage.
    public var coveredImages: [String] { index.images }
    public var tagCount: Int { index.tagCount }
    public var hasContextNotes: Bool { !context.isEmpty }
    public var hasFatalTable: Bool { !fatal.isEmpty }

    /// Feeds more of the stream in and returns the lines that completed.
    ///
    /// A HomePod's console ends lines with "\r\r\n", so splitting on "\n" and
    /// trimming trailing "\r" is what keeps the text as it was on the wire —
    /// Foundation's line splitting would invent a blank line after every one.
    ///
    /// The split is done on UTF-8 bytes, not Characters: Swift treats "\r\n"
    /// as ONE grapheme cluster, so `firstIndex(of: "\n")` on "abc\r\r\n" finds
    /// nothing and the whole session would arrive as a single line at
    /// `flush()`. (That is exactly what the first version did.)
    public func append(_ text: String) -> [UARTConsoleLine] {
        pending += text
        let (lines, rest) = UARTConsoleStream.splitLines(pending)
        pending = rest
        return lines.map(decode)
    }

    /// Every complete "\n"-terminated line in `buffer` (newline removed,
    /// trailing "\r"s removed), and whatever is left after the last newline.
    /// One pass over the bytes, so a whole saved capture is linear to load.
    static func splitLines(_ buffer: String) -> (lines: [String], rest: String) {
        let bytes = Array(buffer.utf8)
        var lines: [String] = []
        var start = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x0A {
                var end = i
                while end > start, bytes[end - 1] == 0x0D { end -= 1 }
                lines.append(String(decoding: bytes[start..<end], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        let rest = start < bytes.count ? String(decoding: bytes[start...], as: UTF8.self) : ""
        return (lines, rest)
    }

    /// Emits a trailing partial line — a prompt with no newline, or the end of
    /// a file. Call it when the stream stops, so nothing is silently withheld.
    public func flush() -> UARTConsoleLine? {
        guard !pending.isEmpty else { return nil }
        var bytes = Array(pending.utf8)
        pending = ""
        while let last = bytes.last, last == 0x0D { bytes.removeLast() }
        return decode(String(decoding: bytes, as: UTF8.self))
    }

    /// Decodes a whole capture in one go, for "open a saved log".
    public func decodeAll(_ text: String) -> [UARTConsoleLine] {
        var out = append(text)
        if let last = flush() { out.append(last) }
        return out
    }

    /// Forgets the hand-off and banner state (the console was cleared, or a
    /// new capture is being loaded). Pending partial-line text is kept.
    public func resetBootState() {
        handoffAt = nil
        linesSinceHandoff = 0
        sawReleaseBanner = false
    }

    /// Seconds of silence since the hand-off marker, or nil when iBoot has
    /// not handed off (or something has been printed since).
    public func silenceSinceHandoff(now: Date = Date()) -> TimeInterval? {
        guard let handoffAt, linesSinceHandoff == 0 else { return nil }
        return now.timeIntervalSince(handoffAt)
    }

    private func track(_ raw: String, notable: BootLogNotableLine?) {
        if raw.contains("BUILD_STYLE: RELEASE") { sawReleaseBanner = true }
        if notable == .endOfIBootStage2 {
            handoffAt = Date()
            linesSinceHandoff = 0
            return
        }
        if handoffAt != nil {
            // A new iBoot banner means a new boot: the old hand-off is over.
            if raw.contains(":: iBoot") || raw.contains("BUILD_TAG:") {
                handoffAt = nil
                linesSinceHandoff = 0
            } else if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !raw.unicodeScalars.allSatisfy({ $0.value == 0 }) {
                // A line of real text after the hand-off: the console is not
                // silent after all (a ramdisk kernel, or a DEBUG pod).
                linesSinceHandoff += 1
            }
        }
    }

    private func decode(_ raw: String) -> UARTConsoleLine {
        let id = nextID
        nextID += 1
        let notable = BootLogDecoder.notable(in: raw)
        track(raw, notable: notable)
        var tags: [UARTConsoleTag] = []
        for (tag, line) in BootLogDecoder.pairs(in: raw) {
            let all = index.sites[tag] ?? []
            let exact = all.filter { $0.line == line }
            let match: BootLogMatch = !exact.isEmpty ? .exact : (all.isEmpty ? .unknown : .fileKnown)
            var images: [String] = []
            for s in all where !images.contains(s.image) { images.append(s.image) }
            let near = exact.isEmpty
                ? Array(Set(all.compactMap { $0.line }.filter { abs($0 - line) <= 12 })).sorted()
                : []
            tags.append(UARTConsoleTag(
                tag: tag, line: line, match: match,
                subsystem: index.subsystems[tag], images: images, exactSites: exact,
                nearestKnownLines: near, note: context.note(tag: tag, line: line),
                fatalKind: fatal.kind(tag: tag, line: line)))
        }
        return UARTConsoleLine(id: id, raw: raw, receivedAt: Date(), tags: tags, notable: notable)
    }
}

// MARK: - Reading a console into a transcript, with no decoding in the way

/// Accumulates the raw console text exactly as received, so the decoded view
/// always has the untouched original to fall back on and to copy out.
public final class UARTRawTranscript {
    private var chunks: [String] = []
    private var total = 0
    private let limit: Int
    /// Bytes thrown away once `limit` was passed, so the UI can say so instead
    /// of quietly losing the start of a boot.
    public private(set) var discardedBytes = 0

    public init(limit: Int = 32 * 1024 * 1024) { self.limit = limit }

    public func append(_ text: String) {
        chunks.append(text)
        total += text.utf8.count
        while total > limit, chunks.count > 1 {
            let gone = chunks.removeFirst()
            total -= gone.utf8.count
            discardedBytes += gone.utf8.count
        }
    }

    public var text: String { chunks.joined() }
    public var isEmpty: Bool { chunks.isEmpty }
    public func clear() {
        chunks.removeAll()
        total = 0
        discardedBytes = 0
    }
}
