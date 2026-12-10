import Foundation

// MARK: - NVRAM snapshot (`nvram -p` text, parsed)
//
// The SSH ramdisk's `nvram -p` reads the IORegistry /options node and prints
// one variable per line as `name<TAB>value` (job 618; research log R30.3,
// R47.0). Non-printable bytes inside a value are printed by nvram itself as
// `%xx` (`obliteration  handle_message: Obliteration Complete%0a`), so a value
// never spans lines. The hpdiag-installed script carries that text to the Mac
// with TABs turned into spaces (its JSON cleaner does that), so the parser
// accepts either separator.
//
// Two rules from the research log are built in rather than left to callers:
// - R57.5: a presence test must look at the VALUE. `boot-args` was present
//   with an empty value after a write had been lost, and a `grep '^boot-args'`
//   guard never fired. `isSet(_:)` is the value test; `names` is the name test.
// - Nothing here writes. `nvram -c` deletes every variable and `nvram -d`
//   deletes one; neither string is emitted anywhere in this feature.

public struct NVRAMSnapshot: Codable, Sendable, Equatable {
    /// One variable as printed, in `nvram -p` order.
    public struct Variable: Codable, Sendable, Equatable, Identifiable {
        public let name: String
        /// The value exactly as `nvram -p` printed it (`%xx` escapes kept).
        public let value: String
        public var id: String { name }

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }

        /// `value` with nvram's `%xx` escapes decoded (`%0a` → newline).
        public var decodedValue: String { NVRAMSnapshot.percentDecoded(value) }
        /// True when the value is non-empty (R57.5: the VALUE, not the name).
        public var isSet: Bool { !value.isEmpty }
    }

    public let variables: [Variable]

    public init(variables: [Variable]) {
        self.variables = variables
    }

    public static let empty = NVRAMSnapshot(variables: [])

    // MARK: Parsing

    /// Parse `nvram -p` output. Tolerant: TAB or a run of spaces separates
    /// name from value; blank lines and nvram's own `nvram: …` messages are
    /// skipped; order is kept; a repeated name keeps its first occurrence for
    /// `value(_:)` but every line stays in `variables`.
    public static func parse(_ text: String) -> NVRAMSnapshot {
        var out: [Variable] = []
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var line = Substring(rawLine)
            while line.last == "\r" { line = line.dropLast() }
            guard !line.isEmpty else { continue }
            // nvram's own diagnostics ("nvram: Error getting variable - …").
            if line.hasPrefix("nvram:") { continue }
            // A line that starts with whitespace is a continuation we do not
            // expect; keep it out rather than inventing a variable.
            guard let first = line.first, !first.isWhitespace else { continue }

            let name: Substring
            let value: Substring
            if let tab = line.firstIndex(of: "\t") {
                name = line[..<tab]
                value = line[line.index(after: tab)...]
            } else if let space = line.firstIndex(where: { $0 == " " }) {
                name = line[..<space]
                value = line[space...].drop(while: { $0 == " " })
            } else {
                name = line
                value = ""
            }
            guard isPlausibleName(name) else { continue }
            out.append(Variable(name: String(name), value: String(value)))
        }
        return NVRAMSnapshot(variables: out)
    }

    /// Variable names are ASCII words: letters, digits and `-_.:,`
    /// (`com.apple.System.boot-nonce`, `OTA-fsck-metrics`, `nicsfix-pre`).
    static func isPlausibleName(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 128 else { return false }
        return s.unicodeScalars.allSatisfy { c in
            (c.value >= 48 && c.value <= 57) || (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122)
                || c == "-" || c == "_" || c == "." || c == ":" || c == ","
        }
    }

    /// `%xx` → the byte, for the escapes nvram prints. Anything that is not a
    /// well-formed two-hex-digit escape is left alone.
    public static func percentDecoded(_ s: String) -> String {
        guard s.contains("%") else { return s }
        var bytes: [UInt8] = []
        let scalars = Array(s.utf8)
        var i = 0
        while i < scalars.count {
            if scalars[i] == 0x25,
               let hi = hexValue(scalars[safe: i + 1]), let lo = hexValue(scalars[safe: i + 2]) {
                bytes.append(hi << 4 | lo)
                i += 3
            } else {
                bytes.append(scalars[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ c: UInt8?) -> UInt8? {
        guard let c else { return nil }
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    // MARK: Lookup

    /// Every name present, in order (presence by NAME — see `isSet` for value).
    public var names: [String] { variables.map(\.name) }

    /// The value as printed, or nil when the name is absent. An empty string
    /// means "present but empty" — a different state from absent (R57.5).
    public func value(_ name: String) -> String? {
        variables.first { $0.name == name }?.value
    }

    /// Case-insensitive variant for keys whose case varies (`OTA-fsck-metrics`).
    public func value(caseInsensitive name: String) -> String? {
        let lower = name.lowercased()
        return variables.first { $0.name.lowercased() == lower }?.value
    }

    /// True only when the variable is present AND its value is non-empty.
    public func isSet(_ name: String) -> Bool {
        guard let v = value(name) else { return false }
        return !v.isEmpty
    }

    /// Present at all (even with an empty value).
    public func isPresent(_ name: String) -> Bool { value(name) != nil }

    /// The variables whose name starts with `prefix` (case-insensitive), in order.
    public func variables(withPrefix prefix: String) -> [Variable] {
        let p = prefix.lowercased()
        return variables.filter { $0.name.lowercased().hasPrefix(p) }
    }

    /// `ota-*` and `OTA-*`: the update history the Home app never shows (R47.0).
    public var otaKeys: [Variable] { variables(withPrefix: "ota-") }

    /// The obliteration flags (R46.0): `oblit-begins` carries the reason,
    /// `obliteration` the completion message.
    public var oblitKeys: [Variable] {
        variables.filter { $0.name == "oblit-begins" || $0.name == "obliteration" }
    }

    /// Our own markers (`nicsfix-*`), written from the ramdisk during research.
    public var ourKeys: [Variable] { variables(withPrefix: "nicsfix-") }

    /// The iBoot / recovery / OTA breadcrumb trails.
    public var breadcrumbKeys: [Variable] {
        variables.filter { $0.name.hasSuffix("-breadcrumbs") }
    }

    /// The names the inspector reads by name (the brief's list).
    public static let keysOfInterest: [String] = [
        "ota-original-os-version", "ota-original-base-os-version", "ota-os-version",
        "ota-brain-version", "ota-result", "ota-outcome", "ota-uuid", "ota-breadcrumbs",
        "ota-retry-enabled", "OTA-fsck-metrics",
        "boot-breadcrumbs", "recovery-breadcrumbs",
        "oblit-begins", "obliteration",
        "root-live-fs", "auto-boot", "bootdelay", "boot-args",
        "backlight-nits", "backlight-level", "SystemAudioVolumeSaved", "debug-uarts",
    ]

    /// The keys of interest that are present, plus every `nicsfix-*` marker.
    public var interesting: [Variable] {
        var seen = Set<String>()
        var out: [Variable] = []
        for v in variables where Self.keysOfInterest.contains(v.name) || v.name.lowercased().hasPrefix("nicsfix-") {
            if seen.insert(v.name).inserted { out.append(v) }
        }
        return out
    }

    /// The text as `nvram -p` would print it (TAB-separated), for display or export.
    public var text: String {
        variables.map { "\($0.name)\t\($0.value)" }.joined(separator: "\n")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
