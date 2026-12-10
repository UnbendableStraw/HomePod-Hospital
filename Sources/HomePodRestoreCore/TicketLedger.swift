import Foundation

// MARK: - What the ticket bank knows
//
// Tickets are perishable: Apple signs a build until it doesn't, without
// notice, and after that no pod can ever have a ticket for it again. In
// November 2026 only audioOS 13.4.8 (17M61) and 18.3 (22K557) were still
// signed; 18.6 and 26.0.1 already answered TSS status 94. So the app writes
// down what Apple said for every pod and build, with the date — a build that
// used to be signed and now answers 94 is the news that the window has shut.

/// One pod, one build, and the last thing Apple said about it.
public struct TicketLedgerEntry: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case saved
        /// Apple answered TSS status 94 — it no longer signs this build.
        case notSigned
        case failed
    }

    /// Where a ticket came from. Absent in entries written before harvesting
    /// existed, which all came from Apple's signing server.
    public enum Source: String, Codable, Sendable {
        /// Asked for from Apple's TSS server by tsschecker.
        case tss
        /// Read out of the installed iBoot on the pod's own firmware
        /// partition (asp_fw) — no server involved (R11, R13).
        case nand
        /// Read from the pod's Recovery volume (`/boot/boot/apticket.der`).
        case recovery
    }

    public var version: String
    public var build: String
    public var state: State
    public var lastCheckedAt: Date
    public var savedAt: Date?
    /// The last time Apple was seen signing this build for this pod.
    public var lastSignedAt: Date?
    /// When Apple first refused a build it had signed before.
    public var stoppedSigningAt: Date?
    /// Apple's own TSS status: 0 when it signs, 94 when it doesn't.
    public var tssStatus: Int?
    public var message: String?
    /// The saved ticket parses, its ECID is this pod's, and AMNM is absent.
    public var validated: Bool?
    public var problems: [String]?
    /// nil means `.tss` (the only source there was before harvesting).
    public var source: Source?
    /// For a harvested ticket: "harvested from NAND (asp_fw) on 27 Nov 2026".
    public var provenance: String?
    /// For a harvested ticket: the file it was written to, inside the pod's folder.
    public var fileName: String?
    /// The generator this ticket is pinned to, e.g. "0x726174736d686974" —
    /// written down only when the saved ticket's own BNCH proved it (see
    /// `TicketVault.expectedBootNonce`). nil means not pinned, or pinned to
    /// something unknown: either way the ticket is good for a tethered boot
    /// but not for an untethered restore, and the pod wants re-banking while
    /// Apple still signs. Absent in every entry written before the app passed
    /// `-g` at all.
    public var generator: String?

    public init(version: String, build: String, state: State, lastCheckedAt: Date,
                savedAt: Date? = nil, lastSignedAt: Date? = nil, stoppedSigningAt: Date? = nil,
                tssStatus: Int? = nil, message: String? = nil,
                validated: Bool? = nil, problems: [String]? = nil,
                source: Source? = nil, provenance: String? = nil, fileName: String? = nil,
                generator: String? = nil) {
        self.version = version; self.build = build; self.state = state
        self.lastCheckedAt = lastCheckedAt; self.savedAt = savedAt
        self.lastSignedAt = lastSignedAt; self.stoppedSigningAt = stoppedSigningAt
        self.tssStatus = tssStatus; self.message = message
        self.validated = validated; self.problems = problems
        self.source = source; self.provenance = provenance; self.fileName = fileName
        self.generator = generator
    }

    /// "18.3 (22K557)".
    public var name: String { "\(version) (\(build))" }
    /// "18.3-22K557": the ticket's file name.
    public var fileStem: String { "\(version)-\(build)" }
    /// Came from Apple's server (the default), as opposed to off the pod.
    public var isFromTSS: Bool { (source ?? .tss) == .tss }
    /// The key this entry is filed under in `TicketLedger.pods[ecid]`: the
    /// build for a TSS ticket, so that it can never collide with a harvested
    /// one for the same build.
    public var ledgerKey: String {
        switch source ?? .tss {
        case .tss: return build
        case .nand: return "nand:" + (fileName ?? fileStem)
        case .recovery: return "recovery:" + (fileName ?? fileStem)
        }
    }
}

/// Something that shouldn't pass unnoticed.
public struct TicketNews: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// A build that was signed before and isn't any more.
        case stoppedSigning
        /// The ticket carries AMNM, which no genuine HomePod ticket of ours does.
        case anomalousTicket
        /// The ticket is for a different pod.
        case wrongECID
        /// The ticket on disk can't be read.
        case unreadableTicket
    }

    public var kind: Kind
    public var ecid: UInt64
    public var version: String
    public var build: String
    public var message: String

    public init(kind: Kind, ecid: UInt64, version: String, build: String, message: String) {
        self.kind = kind; self.ecid = ecid; self.version = version; self.build = build; self.message = message
    }
}

/// The whole book: every pod the app has banked for, by ECID.
public struct TicketLedger: Codable, Sendable, Equatable {
    /// ECID (sixteen hex digits) → build → entry.
    public var pods: [String: [String: TicketLedgerEntry]]
    public var updatedAt: Date?

    public init(pods: [String: [String: TicketLedgerEntry]] = [:], updatedAt: Date? = nil) {
        self.pods = pods; self.updatedAt = updatedAt
    }

    public func entry(ecid: UInt64, build: String) -> TicketLedgerEntry? {
        pods[TicketVault.ecidName(ecid)]?[build]
    }

    public func entries(ecid: UInt64) -> [TicketLedgerEntry] {
        (pods[TicketVault.ecidName(ecid)] ?? [:]).values.sorted { $0.build < $1.build }
    }

    /// The tickets read off this pod itself (NAND and Recovery volume).
    public func harvestedEntries(ecid: UInt64) -> [TicketLedgerEntry] {
        entries(ecid: ecid).filter { !$0.isFromTSS }
            .sorted { ($0.savedAt ?? .distantPast, $0.fileName ?? "") < ($1.savedAt ?? .distantPast, $1.fileName ?? "") }
    }

    public var allEntries: [TicketLedgerEntry] {
        pods.values.flatMap { $0.values }
    }

    /// Builds Apple has stopped signing since this Mac first saw them signed,
    /// newest refusal first. Harvested tickets say nothing about signing, so
    /// they are left out.
    public var stoppedSigning: [TicketLedgerEntry] {
        var byBuild: [String: TicketLedgerEntry] = [:]
        for entry in allEntries where entry.stoppedSigningAt != nil && entry.isFromTSS {
            if let existing = byBuild[entry.build], (existing.stoppedSigningAt ?? .distantPast) >= (entry.stoppedSigningAt ?? .distantPast) { continue }
            byBuild[entry.build] = entry
        }
        return byBuild.values.sorted { ($0.stoppedSigningAt ?? .distantPast) > ($1.stoppedSigningAt ?? .distantPast) }
    }

    /// Builds Apple was still signing the last time the app asked. A
    /// harvested ticket is not Apple's answer to anything, so it is left out.
    public var stillSigning: [TicketLedgerEntry] {
        var byBuild: [String: TicketLedgerEntry] = [:]
        for entry in allEntries where entry.stoppedSigningAt == nil && entry.state == .saved && entry.isFromTSS {
            if byBuild[entry.build] == nil { byBuild[entry.build] = entry }
        }
        return byBuild.values.sorted { $0.build < $1.build }
    }

    // MARK: Writing one result down

    /// What one finished attempt means for the book. Pure, so the rules can be
    /// tested without touching disk.
    public static func apply(outcome: TicketVault.Outcome, status: Int?,
                             firmware: TicketVault.Firmware, ecid: UInt64,
                             check: TicketCheck? = nil, to existing: TicketLedgerEntry? = nil,
                             now: Date = Date(),
                             generator: String? = nil) -> (entry: TicketLedgerEntry, news: [TicketNews]) {
        var entry = existing ?? TicketLedgerEntry(version: firmware.version, build: firmware.build,
                                                  state: .failed, lastCheckedAt: now)
        var news: [TicketNews] = []
        entry.version = firmware.version
        entry.build = firmware.build
        entry.lastCheckedAt = now
        switch outcome {
        case .saved:
            entry.state = .saved
            entry.savedAt = now
            entry.lastSignedAt = now
            entry.stoppedSigningAt = nil
            entry.tssStatus = status ?? 0
            entry.message = nil
            // Only a ticket just fetched and checked can say what it is pinned
            // to. `.alreadySaved` deliberately leaves this alone: the file on
            // disk may predate `-g`, and claiming a generator it does not have
            // would be worse than admitting none.
            entry.generator = generator
        case .alreadySaved:
            entry.state = .saved
            if entry.savedAt == nil { entry.savedAt = now }
            entry.message = nil
        case .notSigned:
            entry.state = .notSigned
            entry.tssStatus = status ?? 94
            entry.message = nil
            let wasSigned = entry.savedAt != nil || entry.lastSignedAt != nil
            if wasSigned && entry.stoppedSigningAt == nil {
                entry.stoppedSigningAt = now
                news.append(TicketNews(kind: .stoppedSigning, ecid: ecid,
                                       version: firmware.version, build: firmware.build,
                                       message: "Apple has stopped signing \(firmware.version) (\(firmware.build)). "
                                            + "No HomePod can be given a ticket for it from now on — the ones already saved keep working."))
            }
        case .failed(let message):
            entry.state = .failed
            entry.message = message
            if let status { entry.tssStatus = status }
        }
        if let check {
            entry.validated = check.isTrustworthy
            entry.problems = check.problems.isEmpty ? nil : check.problems.map(\.description)
            for problem in check.problems {
                switch problem {
                case .amnmPresent:
                    news.append(TicketNews(kind: .anomalousTicket, ecid: ecid,
                                           version: firmware.version, build: firmware.build,
                                           message: "The ticket saved for \(firmware.version) (\(firmware.build)) has an AMNM entry in it. "
                                                + "No genuine HomePod ticket we hold does. Don't rely on this ticket until it has been looked at: "
                                                + check.file.path))
                case .wrongECID(_, _):
                    news.append(TicketNews(kind: .wrongECID, ecid: ecid,
                                           version: firmware.version, build: firmware.build,
                                           message: "The ticket at \(check.file.path) is for a different HomePod (\(problem.description))."))
                case .unreadable(_):
                    news.append(TicketNews(kind: .unreadableTicket, ecid: ecid,
                                           version: firmware.version, build: firmware.build,
                                           message: "The ticket at \(check.file.path) can't be read: \(problem.description)."))
                case .notA8(_):
                    break
                }
            }
        }
        return (entry, news)
    }
}

/// The ledger on disk: one small JSON file beside the tickets.
public actor TicketLedgerStore {
    public static let fileName = "ticket-ledger.json"

    public let fileURL: URL

    public init(directory: URL = AppPaths.tickets) {
        fileURL = directory.appendingPathComponent(Self.fileName)
    }

    public func load() -> TicketLedger {
        guard let data = try? Data(contentsOf: fileURL),
              let ledger = try? JSONDecoder.iso.decode(TicketLedger.self, from: data) else { return TicketLedger() }
        return ledger
    }

    public func save(_ ledger: TicketLedger) {
        var copy = ledger
        copy.updatedAt = Date()
        guard let data = try? JSONEncoder.iso.encode(copy) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Writes one attempt down and hands back anything worth shouting about.
    @discardableResult
    public func record(ecid: UInt64, firmware: TicketVault.Firmware, outcome: TicketVault.Outcome,
                       status: Int? = nil, check: TicketCheck? = nil, now: Date = Date(),
                       generator: String? = nil) -> [TicketNews] {
        var ledger = load()
        let key = TicketVault.ecidName(ecid)
        let (entry, news) = TicketLedger.apply(outcome: outcome, status: status, firmware: firmware,
                                               ecid: ecid, check: check,
                                               to: ledger.pods[key]?[firmware.build], now: now,
                                               generator: generator)
        ledger.pods[key, default: [:]][firmware.build] = entry
        save(ledger)
        return news
    }

    /// Writes a harvested ticket down, under its own key so that it never
    /// displaces what Apple said about the same build.
    public func recordHarvested(ecid: UInt64, entry: TicketLedgerEntry) {
        var ledger = load()
        ledger.pods[TicketVault.ecidName(ecid), default: [:]][entry.ledgerKey] = entry
        save(ledger)
    }
}

// MARK: - Checking a saved ticket

/// Why a ticket on disk shouldn't be trusted.
public enum TicketProblem: Sendable, Equatable, CustomStringConvertible {
    case unreadable(String)
    case wrongECID(expected: UInt64, found: UInt64?)
    /// AMNM is in the manifest. It is in none of the genuine tickets we hold.
    case amnmPresent
    /// The ticket isn't for an A8 (the chip ID isn't 0x7000).
    case notA8(chipID: UInt32?)

    public var description: String {
        switch self {
        case .unreadable(let why): return why
        case .wrongECID(let expected, let found):
            let got = found.map { String(format: "0x%016llX", $0) } ?? "no ECID"
            return "its ECID is \(got), not \(String(format: "0x%016llX", expected))"
        case .amnmPresent: return "it has an AMNM entry, which no genuine HomePod ticket of ours has"
        case .notA8(let chip):
            let got = chip.map { String(format: "0x%04X", $0) } ?? "none"
            return "its chip ID is \(got), not an A8's 0x7000"
        }
    }
}

/// What one `.shsh2` file on disk turned out to be.
public struct TicketCheck: Sendable, Equatable {
    public var file: URL
    /// "18.3-22K557".
    public var stem: String
    public var version: String
    public var build: String
    public var manifest: IM4MManifest?
    public var problems: [TicketProblem]
    public var size: Int

    public init(file: URL, stem: String, version: String, build: String,
                manifest: IM4MManifest?, problems: [TicketProblem], size: Int) {
        self.file = file; self.stem = stem; self.version = version; self.build = build
        self.manifest = manifest; self.problems = problems; self.size = size
    }

    /// It parses, it is for this pod, and nothing about it is odd.
    public var isTrustworthy: Bool { manifest != nil && problems.isEmpty }
    public var name: String { "\(version) (\(build))" }
}

/// The folder of saved tickets, read-only. Everything here is cheap: a ticket
/// is a few kilobytes.
///
/// The tickets live in
/// `~/Library/Application Support/HomePod Hospital/Tickets/<ECID>/<version>-<build>.shsh2`
/// — Apple-signed blobs tied to one pod's ECID, so they stay on this Mac and
/// never go near the source tree. See docs/ticket-vault.md.
public struct TicketBank: Sendable {
    public var directory: URL

    public init(directory: URL = AppPaths.tickets) {
        self.directory = directory
    }

    public func folder(ecid: UInt64) -> URL {
        directory.appendingPathComponent(TicketVault.ecidName(ecid), isDirectory: true)
    }

    /// Where the build manifests are cached (shared by every pod).
    public var manifestsDirectory: URL {
        directory.appendingPathComponent("Manifests", isDirectory: true)
    }

    /// Every pod with a folder of its own, by ECID.
    public func ecids() -> [UInt64] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.count == 16, let ecid = UInt64(name, radix: 16), ecid != 0 else { return nil }
            return ecid
        }.sorted()
    }

    public func ticketFiles(ecid: UInt64) -> [URL] {
        let folder = folder(ecid: ecid)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".shsh2") }.sorted().map { folder.appendingPathComponent($0) }
    }

    // MARK: Tickets read off the pod itself

    /// Suffix of a ticket harvested from the firmware partition:
    /// `13.4.8-17M61-from-nand.im4m`. Can never collide with a TSS ticket
    /// (`13.4.8-17M61.shsh2`) or be mistaken for one.
    public static let harvestedSuffix = "-from-nand.im4m"
    /// The Recovery volume's own ticket: `recovery-apticket.der`
    /// (`recovery-apticket-2.der` if a different one turns up later).
    public static let recoveryStem = "recovery-apticket"

    public static func isHarvestedFile(_ name: String) -> Bool {
        name.hasSuffix(harvestedSuffix) || (name.hasPrefix(recoveryStem) && name.hasSuffix(".der"))
    }

    /// Every ticket in this pod's folder that was read off the pod rather
    /// than fetched from Apple.
    public func harvestedFiles(ecid: UInt64) -> [URL] {
        let folder = folder(ecid: ecid)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(Self.isHarvestedFile).sorted().map { folder.appendingPathComponent($0) }
    }

    /// "18.3-22K557.shsh2" → ("18.3", "22K557").
    /// "13.4.8-17M61-from-nand.im4m" → ("13.4.8", "17M61");
    /// "unknown-iBoot-15391.80.1-from-nand.im4m" → ("unknown", "iBoot-15391.80.1").
    public static func versionAndBuild(fileName: String) -> (version: String, build: String) {
        var stem = fileName
        if let dot = stem.range(of: ".shsh2", options: .backwards) { stem = String(stem[..<dot.lowerBound]) }
        if let nand = stem.range(of: harvestedSuffix, options: .backwards) { stem = String(stem[..<nand.lowerBound]) }
        if stem.hasPrefix("unknown-") { return ("unknown", String(stem.dropFirst("unknown-".count))) }
        guard let dash = stem.range(of: "-", options: .backwards) else { return (stem, "") }
        return (String(stem[..<dash.lowerBound]), String(stem[dash.upperBound...]))
    }

    /// Reads one ticket and says whether it can be trusted for this pod: the
    /// IM4M parses, its ECID is the pod's, and AMNM is absent. A `.shsh2` is
    /// tsschecker's plist; a harvested `.im4m` / `.der` is the bare IM4M.
    public func check(_ file: URL, expecting ecid: UInt64?) -> TicketCheck {
        let name = file.lastPathComponent
        let (version, build) = Self.versionAndBuild(fileName: name)
        let stem = version.isEmpty ? name : "\(version)-\(build)"
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
        var problems: [TicketProblem] = []
        let manifest: IM4MManifest?
        do {
            if Self.isHarvestedFile(name) {
                manifest = try IM4M.parse(try Data(contentsOf: file))
            } else {
                manifest = try SigningTicketFile.manifest(at: file)
            }
        } catch {
            manifest = nil
            problems.append(.unreadable(error.localizedDescription))
        }
        if let manifest {
            if let ecid, manifest.ecid != ecid {
                problems.append(.wrongECID(expected: ecid, found: manifest.ecid))
            }
            if manifest.hasAMNM { problems.append(.amnmPresent) }
            if manifest.chipID != 0x7000 { problems.append(.notA8(chipID: manifest.chipID)) }
        }
        return TicketCheck(file: file, stem: stem, version: version, build: build,
                           manifest: manifest, problems: problems, size: size)
    }

    public func checks(ecid: UInt64) -> [TicketCheck] {
        ticketFiles(ecid: ecid).map { check($0, expecting: ecid) }
    }

    /// The same look at the tickets read off the pod itself.
    public func harvestedChecks(ecid: UInt64) -> [TicketCheck] {
        harvestedFiles(ecid: ecid).map { check($0, expecting: ecid) }
    }

    // MARK: Identifying and saving a harvested ticket

    public enum SaveFailure: Error, LocalizedError, Equatable {
        case noECID
        case nothingToSave

        public var errorDescription: String? {
            switch self {
            case .noECID:
                return "This HomePod's ECID isn't known, so the ticket can't be filed under it. Read the pod in DFU (its ECID is in the USB serial) or use the ECID the ticket itself names."
            case .nothingToSave:
                return "The ticket is empty, so there is nothing to save."
            }
        }
    }

    /// Every build this Mac has a BuildManifest for, with its digests — what
    /// a harvested ticket is compared against to find out which build it
    /// belongs to. The manifests are the ones `TicketVault.fetchManifest`
    /// cached beside the pods' folders.
    public func cachedBuildCandidates() -> [BuildDigestCandidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: manifestsDirectory.path)) ?? []
        return names.sorted().compactMap { name -> BuildDigestCandidate? in
            guard name.hasPrefix("BuildManifest-"), name.hasSuffix(".plist") else { return nil }
            let stem = String(name.dropFirst("BuildManifest-".count).dropLast(".plist".count))
            guard let dash = stem.range(of: "-", options: .backwards) else { return nil }
            let version = String(stem[..<dash.lowerBound])
            let build = String(stem[dash.upperBound...])
            guard !version.isEmpty, !build.isEmpty,
                  let data = try? Data(contentsOf: manifestsDirectory.appendingPathComponent(name)),
                  let identity = try? BuildManifestReader.homePodIdentity(data) else { return nil }
            return BuildDigestCandidate(version: version, build: build, identity: identity)
        }
    }

    /// Which build a harvested ticket is for: the cached manifests decide
    /// when one of them matches; otherwise the iBoot version string is looked
    /// up in the table of builds seen on the bench.
    public func identify(_ ticket: HarvestedTicket) -> HarvestedTicketIdentity {
        BootChainImage.identify(ticket, candidates: cachedBuildCandidates())
    }

    /// Files a ticket read out of the pod's firmware partition under the
    /// pod's ECID, as `<version>-<build>-from-nand.im4m` (or
    /// `unknown-iBoot-X-from-nand.im4m`), and writes it in the ledger with
    /// its provenance. Refuses a ticket that names another pod's ECID.
    /// Saving the same bytes twice returns the file already there; different
    /// bytes under the same name get a numbered name — nothing is ever
    /// overwritten.
    @discardableResult
    public func saveHarvested(ecid: UInt64, ticket: HarvestedTicket, identity: HarvestedTicketIdentity,
                              note: String, now: Date = Date()) async throws -> URL {
        guard ecid != 0 else { throw SaveFailure.noECID }
        guard !ticket.manifestDER.isEmpty else { throw SaveFailure.nothingToSave }
        try BootChainImage.checkECID(ticket, expected: ecid)
        let (url, existed) = try writeNew(ticket.manifestDER, ecid: ecid, stem: identity.fileStem, suffix: Self.harvestedSuffix)
        let check = check(url, expecting: ecid)
        let entry = TicketLedgerEntry(version: identity.version ?? "unknown",
                                      build: identity.build ?? (identity.iBootVersion ?? "unknown"),
                                      state: .saved, lastCheckedAt: now, savedAt: now,
                                      message: identity.source == .buildManifest ? nil : "Build identified by " + identity.description,
                                      validated: check.isTrustworthy,
                                      problems: check.problems.isEmpty ? nil : check.problems.map(\.description),
                                      source: .nand, provenance: note, fileName: url.lastPathComponent)
        await record(entry, ecid: ecid, existed: existed, now: now)
        return url
    }

    /// A ticket that was already on disk keeps its first provenance and date;
    /// only "last checked" moves. A new file gets a new entry.
    private func record(_ entry: TicketLedgerEntry, ecid: UInt64, existed: Bool, now: Date) async {
        let store = TicketLedgerStore(directory: directory)
        if existed, var previous = await store.load().pods[TicketVault.ecidName(ecid)]?[entry.ledgerKey] {
            previous.lastCheckedAt = now
            previous.validated = entry.validated
            previous.problems = entry.problems
            await store.recordHarvested(ecid: ecid, entry: previous)
        } else {
            await store.recordHarvested(ecid: ecid, entry: entry)
        }
    }

    /// The same, for callers that only know the build name.
    @discardableResult
    public func saveHarvested(ecid: UInt64, ticket: HarvestedTicket, build: String?, note: String,
                              now: Date = Date()) async throws -> URL {
        let version = build.flatMap { b in BootChainImage.knownIBootBuilds.values.first { $0.build == b }?.version }
        let identity = HarvestedTicketIdentity(build: build, version: version, iBootVersion: ticket.iBootVersion,
                                               source: build == nil ? .unknown : .versionTable)
        return try await saveHarvested(ecid: ecid, ticket: ticket, identity: identity, note: note, now: now)
    }

    /// Files the Recovery volume's `apticket.der` beside the others, with the
    /// same never-overwrite rule. Its ECID is checked the same way.
    @discardableResult
    public func saveRecoveryTicket(ecid: UInt64, der: Data, note: String, now: Date = Date()) async throws -> URL {
        guard ecid != 0 else { throw SaveFailure.noECID }
        guard !der.isEmpty else { throw SaveFailure.nothingToSave }
        let parsed = try IM4M.parse(der)
        if let found = parsed.ecid, found != ecid {
            throw BootChainImage.Failure.ecidMismatch(expected: ecid, found: found)
        }
        let (url, existed) = try writeNew(der, ecid: ecid, stem: Self.recoveryStem, suffix: ".der")
        let check = check(url, expecting: ecid)
        let entry = TicketLedgerEntry(version: "recovery", build: "apticket.der",
                                      state: .saved, lastCheckedAt: now, savedAt: now,
                                      validated: check.isTrustworthy,
                                      problems: check.problems.isEmpty ? nil : check.problems.map(\.description),
                                      source: .recovery, provenance: note, fileName: url.lastPathComponent)
        await record(entry, ecid: ecid, existed: existed, now: now)
        return url
    }

    /// Writes `data` as `<stem><suffix>` in the pod's folder without ever
    /// replacing a file: identical bytes return the existing file (`existed`),
    /// different bytes get `<stem>-2<suffix>`, `-3`, …
    func writeNew(_ data: Data, ecid: UInt64, stem: String, suffix: String) throws -> (url: URL, existed: Bool) {
        let fm = FileManager.default
        let dir = folder(ecid: ecid)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var index = 1
        while index < 1000 {
            let name = index == 1 ? stem + suffix : "\(stem)-\(index)\(suffix)"
            let url = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                if let existing = try? Data(contentsOf: url), existing == data { return (url, true) }
                index += 1
                continue
            }
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return (url, false)
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// What the Firmware page shows, reading the ledger from disk. Needs no
    /// tools — it only looks at what is already there.
    public func overview() async -> TicketVaultOverview {
        overview(ledger: await TicketLedgerStore(directory: directory).load())
    }

    /// Everything the Firmware page shows about the bank.
    public func overview(ledger: TicketLedger) -> TicketVaultOverview {
        var pods: [TicketVaultOverview.Pod] = []
        var problems: [String] = []
        for ecid in ecids() {
            let checks = checks(ecid: ecid)
            let entries = ledger.entries(ecid: ecid)
            var warnings: [String] = []
            for check in checks where !check.isTrustworthy {
                let why = check.problems.map(\.description).joined(separator: "; ")
                warnings.append("\(check.name): \(why)")
            }
            // Tickets read off the pod itself: shown with where they came
            // from, because that is what makes them worth having (a build
            // Apple no longer signs) and what makes them different (no TSS
            // answer behind them).
            var harvested: [String] = []
            let harvestedEntries = ledger.harvestedEntries(ecid: ecid)
            for check in harvestedChecks(ecid: ecid) {
                let fileName = check.file.lastPathComponent
                let entry = harvestedEntries.first { $0.fileName == fileName }
                let label: String
                if fileName.hasPrefix(Self.recoveryStem) {
                    label = "Recovery volume ticket"
                } else if check.version == "unknown" {
                    label = "unknown build, \(check.build)"
                } else {
                    label = check.name
                }
                let origin = entry?.provenance ?? (fileName.hasPrefix(Self.recoveryStem)
                                                   ? "read from the Recovery volume" : "harvested from NAND (asp_fw)")
                if check.isTrustworthy {
                    harvested.append("\(label) — \(origin)")
                } else {
                    let why = check.problems.map(\.description).joined(separator: "; ")
                    harvested.append("\(label) — \(origin) — \(why)")
                    warnings.append("\(label) (\(fileName)): \(why)")
                }
            }
            let name = TicketVault.ecidName(ecid)
            problems.append(contentsOf: warnings.map { "\(name) — \($0)" })
            pods.append(TicketVaultOverview.Pod(
                ecid: ecid,
                name: name,
                builds: checks.filter { $0.isTrustworthy }.map(\.name),
                warnings: warnings,
                lastSavedAt: entries.compactMap(\.savedAt).max(),
                harvested: harvested))
        }
        return TicketVaultOverview(
            directory: directory,
            pods: pods,
            signing: ledger.stillSigning.map(\.name).sorted(),
            stoppedSigning: ledger.stoppedSigning.map { entry in
                let when = entry.stoppedSigningAt.map { TicketVaultOverview.day.string(from: $0) } ?? "recently"
                return "\(entry.name) — Apple stopped signing it on \(when)"
            },
            problems: problems)
    }
}

/// What the UI shows for the ticket bank.
public struct TicketVaultOverview: Sendable, Equatable {
    public struct Pod: Sendable, Equatable, Identifiable {
        public var ecid: UInt64
        /// Sixteen hex digits, as the pod's USB serial string shows it.
        public var name: String
        /// "18.3 (22K557)" for every ticket that checked out.
        public var builds: [String]
        public var warnings: [String]
        public var lastSavedAt: Date?
        /// Tickets read off the pod itself, one line each with where it came
        /// from: "13.4.8 (17M61) — harvested from NAND (asp_fw) on 27 Nov 2026".
        public var harvested: [String]
        public var id: UInt64 { ecid }

        public init(ecid: UInt64, name: String, builds: [String], warnings: [String], lastSavedAt: Date?,
                    harvested: [String] = []) {
            self.ecid = ecid; self.name = name; self.builds = builds
            self.warnings = warnings; self.lastSavedAt = lastSavedAt
            self.harvested = harvested
        }
    }

    public var directory: URL
    public var pods: [Pod]
    /// Builds Apple was still signing the last time the app asked.
    public var signing: [String]
    /// Builds Apple has stopped signing since this Mac first saw them signed.
    public var stoppedSigning: [String]
    public var problems: [String]

    public init(directory: URL, pods: [Pod], signing: [String], stoppedSigning: [String], problems: [String]) {
        self.directory = directory; self.pods = pods
        self.signing = signing; self.stoppedSigning = stoppedSigning; self.problems = problems
    }

    public var podCount: Int { pods.count }
    /// Tickets Apple handed out, checked and usable.
    public var ticketCount: Int { pods.reduce(0) { $0 + $1.builds.count } }
    /// Tickets read off pods themselves (NAND and Recovery volume).
    public var harvestedCount: Int { pods.reduce(0) { $0 + $1.harvested.count } }
    public var isEmpty: Bool { pods.isEmpty }

    /// "27 Nov 2026" in the user's locale, for provenance lines.
    public static var day: DateFormatter {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }
}
