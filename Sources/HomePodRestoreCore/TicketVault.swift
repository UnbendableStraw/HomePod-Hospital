import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Saves Apple's signing tickets for a HomePod while Apple still hands them out.
///
/// A ticket is what makes one software version valid for one pod (it is tied
/// to the pod's ECID). Apple's server only gives tickets for the versions it
/// "signs" at that moment, and stops for a version without notice. A ticket
/// that was saved in time keeps working for boot loaders that start from the
/// pod's own flash, which is what any future way of starting a pod without
/// Apple's servers will need. So the app asks for them whenever it sees a
/// pod, once per pod and version, and keeps them on this Mac:
///
///     ~/Library/Application Support/HomePod Hospital/Tickets/
///         <ECID>/<version>-<build>.shsh2     one folder per pod
///         <ECID>/<version>-<build>-from-nand.im4m   read off the pod's own
///                                            firmware partition (R11/R13), no TSS
///         <ECID>/recovery-apticket.der       the Recovery volume's ticket
///         Manifests/BuildManifest-<version>-<build>.plist
///         ticket-ledger.json                 what Apple said, and when; and
///                                            where each harvested ticket came from
///
/// That location is `AppPaths.tickets`, and it is deliberately outside any
/// source tree: a ticket is an Apple-signed blob tied to one pod's ECID, so it
/// is private to this Mac and must never be committed anywhere. See
/// docs/ticket-vault.md.
///
/// Nothing is sent anywhere but to Apple's signing server (by tsschecker), and
/// the build manifests are read from Apple's own download servers.
public struct TicketVault: Sendable {
    /// One software version to ask a ticket for.
    public struct Firmware: Sendable, Hashable {
        /// "18.3"
        public var version: String
        /// "22K557"
        public var build: String
        /// The IPSW or full OTA on Apple's servers; its BuildManifest.plist is what the ticket is asked for.
        public var url: URL

        public init(version: String, build: String, url: URL) {
            self.version = version; self.build = build; self.url = url
        }

        /// "18.3-22K557": the name of the ticket and manifest files.
        public var name: String { "\(version)-\(build)" }
    }

    public enum Outcome: Sendable, Equatable {
        case saved
        case alreadySaved
        /// Apple's server no longer gives tickets for this version.
        case notSigned
        case failed(String)
    }

    /// The board the tickets are for (HomePod 1st gen, production board).
    public static let boardConfig = "b238aap"

    /// The generator every ticket is pinned to, in tsschecker's own
    /// `0x%16llx` format (which is also the only format NVRAM accepts).
    ///
    /// Why this exists at all: Apple signs a ticket for one ApNonce. Asked
    /// without a generator, tsschecker sends whatever random nonce the pod's
    /// ROM happens to hold, and that nonce cannot be reproduced later — such a
    /// ticket can still boot the pod tethered, but it is **not** valid for an
    /// untethered restore, and it can die at any moment (one was measured
    /// rotating 12 seconds after it was read: FINDINGS R341.1). Passing `-g`
    /// makes Apple sign for `SHA1(generator)` instead, so the ticket stays
    /// usable for as long as the pod's `com.apple.System.boot-nonce` can be
    /// set back to this value — that is the difference between
    /// "restorable while tethered" and "restorable forever".
    ///
    /// `0x726174736d686974` is `"tihmstar"` read little-endian. It is the
    /// value the bench pod's tickets were re-banked against by hand on
    /// 2026-12-01 (FINDINGS R341.3), confirmed by reading those blobs: their
    /// `BNCH` is `f757d3b21c2ac97cf29af67cc01cb0713f041432`, which is exactly
    /// `SHA1` of this generator's eight bytes little-endian. Using the same
    /// value here means one generator for every pod the app ever banks.
    ///
    /// **Changing this strands every ticket already banked under the old
    /// value**, because a ticket is only as good as the generator it was
    /// pinned to. Re-bank first, while Apple still signs. FINDINGS R344.5
    /// sketches letting each pod generate its own generator via
    /// `AppleMobileApNonce` and reading it back out of NVRAM; that value is
    /// per-pod, so taking that route means passing `generator:` per pod rather
    /// than editing this constant.
    public static let generator = "0x726174736d686974"

    /// audioOS 13.4.8: the last version with the boot loaders from before Apple
    /// hardened them, still signed in November 2026. ipsw.me's list is used
    /// first; this is here so the version is asked for even if it drops out of
    /// that list. The address is Apple's own.
    public static let pinned: [Firmware] = [
        Firmware(version: "13.4.8", build: "17M61",
                 url: URL(string: "https://updates.cdn-apple.com/2020SummerFCS/patches/061-92130/8A16C3EF-C092-49F3-B488-2E650E15A31E/com_apple_MobileAsset_SoftwareUpdate/4a4b05d1ce655293d7bbea24141c2fc9c0695cd4.zip")!)
    ]

    /// At most this many versions are asked for in one go.
    public static let limit = 6
    /// …plus the pinned and already-cached ones, never more than this in total.
    public static let hardLimit = 12

    public var directory: URL
    public var tsschecker: URL
    public var session: URLSession
    /// The generator the tickets this vault asks for are pinned to
    /// (`TicketVault.generator` unless a caller overrides it — a pod that has
    /// been given a generator of its own is banked against that one).
    public var generator: String

    public init(directory: URL = AppPaths.tickets,
                tsschecker: URL, session: URLSession = .shared,
                generator: String = TicketVault.generator) {
        self.directory = directory; self.tsschecker = tsschecker; self.session = session
        self.generator = generator
    }

    /// Reading what is already banked (no tsschecker needed).
    public var bank: TicketBank { TicketBank(directory: directory) }
    /// What Apple said for each pod and build, and when.
    public var ledger: TicketLedgerStore { TicketLedgerStore(directory: directory) }

    // MARK: Which versions

    /// api.ipsw.me hands back some of Apple's OTA assets as plain `http://`:
    /// audioOS 13.4.8 (17M61) among them, and 207 of the 1374 entries it
    /// listed for AudioAccessory1,1 on 2026-12-05. App Transport Security
    /// refuses to load those, so `fetchManifest` fails and the build can never
    /// be banked — which is exactly what the ledger recorded for the one build
    /// this vault exists for: "Couldn't read the build manifest for
    /// 13.4.8-17M61: … requires the use of a secure connection".
    ///
    /// `http://updates-http.cdn-apple.com/<path>` and
    /// `https://updates.cdn-apple.com/<path>` are the same CDN serving the same
    /// file. Checked on 2026-12-05 against 17M61's full OTA: both answered a
    /// range request with the same 1,634,140,137-byte asset and the same
    /// leading bytes, and that HTTPS form is character for character the URL
    /// `pinned` already carries.
    ///
    /// Only that one host pair is rewritten, because the swap is **not** a
    /// general rule for Apple's hosts. Upgrading the scheme alone does not
    /// work (`https://updates-http.cdn-apple.com` has no matching
    /// certificate), and the other plain-HTTP host in the list,
    /// `https://appldnld.apple.com`, answers 404. Anything else is returned
    /// untouched, so an address we have not checked fails loudly rather than
    /// quietly fetching the wrong thing.
    public static func secureURL(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              url.host?.lowercased() == "updates-http.cdn-apple.com",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        parts.scheme = "https"
        parts.host = "updates.cdn-apple.com"
        return parts.url ?? url
    }

    /// The versions worth asking for: everything ipsw.me marks as signed
    /// (IPSWs and full OTAs, no betas), one entry per build, newest first,
    /// then the pinned ones that are not in the list. ipsw.me can be wrong
    /// either way; Apple's server has the last word when the ticket is asked for.
    /// `extra` is for versions this Mac can ask for whatever ipsw.me says —
    /// the pinned ones and every build whose manifest is already cached.
    ///
    /// ipsw.me's plain-HTTP CDN addresses are made HTTPS on the way in: see
    /// `secureURL`, without which a build served over HTTP is listed here and
    /// then fails the manifest fetch under App Transport Security.
    public static func candidates(ipsws: [IPSWMeFirmware], otas: [IPSWMeFirmware],
                                  pinned: [Firmware] = TicketVault.pinned,
                                  extra: [Firmware] = []) -> [Firmware] {
        var byBuild: [String: Firmware] = [:]
        var order: [String] = []
        func add(_ f: Firmware) {
            guard byBuild[f.build] == nil else { return }
            byBuild[f.build] = f; order.append(f.build)
        }
        // An IPSW first: its manifest sits at the top of the zip and it is the release build.
        for f in ipsws where f.signed && !f.isBeta { add(Firmware(version: f.displayVersion, build: f.buildid, url: secureURL(f.url))) }
        for f in otas where f.signed && !f.isBeta && f.isFullOTA { add(Firmware(version: f.displayVersion, build: f.buildid, url: secureURL(f.url))) }
        var list = order.compactMap { byBuild[$0] }
            .sorted { FirmwareCatalog.compareVersions($0.version, $1.version) == .orderedDescending }
        for p in pinned where byBuild[p.build] == nil { list.append(p) }
        var result = Array(list.prefix(limit))
        for f in extra where !result.contains(where: { $0.build == f.build }) { result.append(f) }
        return Array(result.prefix(hardLimit))
    }

    /// The builds this Mac already has a build manifest for. A manifest is all
    /// a ticket needs, so these keep being asked for even after ipsw.me stops
    /// listing them — which is the difference between banking a pod that turns
    /// up late and losing it. The URL is only used if the cached file is gone.
    public func cachedManifestFirmwares() -> [Firmware] {
        let dir = bank.manifestsDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { name -> Firmware? in
            guard name.hasPrefix("BuildManifest-"), name.hasSuffix(".plist") else { return nil }
            let stem = String(name.dropFirst("BuildManifest-".count).dropLast(".plist".count))
            guard let dash = stem.range(of: "-", options: .backwards) else { return nil }
            let version = String(stem[..<dash.lowerBound])
            let build = String(stem[dash.upperBound...])
            guard !version.isEmpty, !build.isEmpty else { return nil }
            return Firmware(version: version, build: build, url: dir.appendingPathComponent(name))
        }
        .sorted { FirmwareCatalog.compareVersions($0.version, $1.version) == .orderedDescending }
    }

    // MARK: Where things are kept

    /// "00001A2B3C4D5E6F": sixteen hex digits, the way the pod's USB serial string shows it.
    public static func ecidName(_ ecid: UInt64) -> String { String(format: "%016llX", ecid) }

    public func folder(ecid: UInt64) -> URL { bank.folder(ecid: ecid) }

    public func ticketFile(ecid: UInt64, firmware: Firmware) -> URL {
        folder(ecid: ecid).appendingPathComponent(firmware.name + ".shsh2")
    }

    /// Build manifests are the same for every pod: kept once, next to the pods' folders.
    public func manifestFile(for firmware: Firmware) -> URL {
        bank.manifestsDirectory.appendingPathComponent("BuildManifest-" + firmware.name + ".plist")
    }

    /// A ticket of a believable size is on disk (a real one is several KB).
    public func hasTicket(ecid: UInt64, firmware: Firmware) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: ticketFile(ecid: ecid, firmware: firmware).path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 1000
    }

    /// The versions this pod has no ticket for yet.
    public func missing(ecid: UInt64, from firmwares: [Firmware]) -> [Firmware] {
        firmwares.filter { !hasTicket(ecid: ecid, firmware: $0) }
    }

    /// The saved tickets of one pod, by file name: Apple's `.shsh2` files and
    /// the ones read off the pod itself (`…-from-nand.im4m`, `recovery-apticket.der`).
    public func savedTickets(ecid: UInt64) -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder(ecid: ecid).path)) ?? []
        return items.filter { $0.hasSuffix(".shsh2") || TicketBank.isHarvestedFile($0) }.sorted()
    }

    // MARK: Tickets read off the pod itself (no TSS request)

    /// Which build a ticket harvested from the firmware partition belongs
    /// to, judged against the cached build manifests (see `TicketBank.identify`).
    public func identifyHarvested(_ ticket: HarvestedTicket) -> HarvestedTicketIdentity {
        bank.identify(ticket)
    }

    /// Banks a ticket read out of the installed iBoot (R11/R13), under the
    /// pod's ECID, with its provenance in the ledger. Refuses a ticket that
    /// names a different ECID. See `TicketBank.saveHarvested`.
    @discardableResult
    public func saveHarvested(ecid: UInt64, ticket: HarvestedTicket, build: String?, note: String) async throws -> URL {
        try await bank.saveHarvested(ecid: ecid, ticket: ticket, build: build, note: note)
    }

    // MARK: Asking Apple

    /// `tsschecker -d AudioAccessory1,1 -B b238aap -m <manifest> -e <ECID> -g <generator> -s<file>`.
    /// tsschecker wants the file name glued to `-s`.
    ///
    /// `-g` is what makes the saved ticket worth having: without it Apple
    /// signs for a random, unreproducible nonce and the ticket is
    /// tethered-only. See `TicketVault.generator`.
    public func arguments(ecid: UInt64, manifest: URL, output: URL) -> [String] {
        ["-d", HomePodModel.identifier, "-B", Self.boardConfig, "-m", manifest.path,
         "-e", Self.ecidName(ecid), "-g", generator, "-s" + output.path]
    }

    /// The `BNCH` a ticket pinned to `generator` has to carry: SHA-1 of the
    /// generator's eight bytes, little-endian. nil if the generator is not
    /// `0x` + sixteen hex digits, which is the only shape tsschecker and NVRAM
    /// accept. Checked against the two blobs banked by hand on 2026-12-01:
    /// `SHA1(0x726174736d686974 LE)` is their `BNCH`.
    public static func expectedBootNonce(for generator: String) -> Data? {
        var text = generator.lowercased()
        if text.hasPrefix("0x") { text.removeFirst(2) }
        guard text.count == 16, let value = UInt64(text, radix: 16) else { return nil }
        return FirmwareHash.sha1(withUnsafeBytes(of: value.littleEndian) { Data($0) })
    }

    /// Apple's own answer code, out of tsschecker's output: 0 while it signs a
    /// build, 94 ("This device isn't eligible for the requested build") once it
    /// has stopped. The last one printed is the one for this run.
    public static func tssStatus(in output: String) -> Int? {
        var found: Int?
        for line in output.split(separator: "\n") {
            guard let marker = line.range(of: "Status:", options: .caseInsensitive) else { continue }
            let digits = line[marker.upperBound...].trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
            if let value = Int(digits) { found = value }
        }
        return found
    }

    /// What a finished tsschecker run means.
    public static func outcome(exitCode: Int32, output: String, ticketWritten: Bool) -> Outcome {
        if ticketWritten { return .saved }
        if output.localizedCaseInsensitiveContains("is NOT signed") { return .notSigned }
        if tssStatus(in: output) == 94 { return .notSigned }
        let last = output.split(separator: "\n").map(String.init).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != "done" })
        return .failed(last ?? "tsschecker gave no ticket (exit \(exitCode)).")
    }

    /// The version's BuildManifest.plist, read out of Apple's zip with range
    /// requests (a few hundred KB of a file that is gigabytes) and kept on disk.
    public func fetchManifest(for firmware: Firmware) async throws -> URL {
        let file = manifestFile(for: firmware)
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue, size > 1000 { return file }
        let source = HTTPRangeSource(url: firmware.url, session: session)
        let zip = try await ZipDirectory.read(from: source)
        // An IPSW has it at the top; an audioOS OTA under AssetData/boot/.
        guard let entry = zip.entry(named: "BuildManifest.plist")
                ?? zip.entry(named: "AssetData/boot/BuildManifest.plist")
                ?? zip.entries.first(where: { $0.name.hasSuffix("/BuildManifest.plist") }) else {
            throw ZipError.entryNotFound("BuildManifest.plist")
        }
        let data = try await ZipDirectory.contents(of: entry, in: source)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// Asks Apple for one ticket and saves it. Does nothing if it is saved
    /// already — a saved ticket is never asked for twice and never overwritten.
    public func save(ecid: UInt64, firmware: Firmware, onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome {
        await attempt(ecid: ecid, firmware: firmware, onLog: onLog).outcome
    }

    /// Everything `save` does, and what the caller may want to say out loud:
    /// what the ticket on disk turned out to be, and any news (a build that
    /// has stopped being signed, a ticket that isn't this pod's, an AMNM).
    public func attempt(ecid: UInt64, firmware: Firmware,
                        onLog: @escaping @Sendable (String) -> Void = { _ in })
        async -> (outcome: Outcome, check: TicketCheck?, news: [TicketNews]) {
        let fm = FileManager.default
        if hasTicket(ecid: ecid, firmware: firmware) {
            // Banked already. Look at it anyway: a ticket is only worth
            // something if it parses, it is this pod's, and AMNM is absent.
            let check = bank.check(ticketFile(ecid: ecid, firmware: firmware), expecting: ecid)
            let news = await ledger.record(ecid: ecid, firmware: firmware, outcome: .alreadySaved,
                                           status: nil, check: check)
            return (.alreadySaved, check, news)
        }
        let manifest: URL
        do {
            manifest = try await fetchManifest(for: firmware)
        } catch {
            return await fail("Couldn't read the build manifest for \(firmware.name): \(error.localizedDescription)",
                              ecid: ecid, firmware: firmware)
        }
        let dir = folder(ecid: ecid)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return await fail("Couldn't create \(dir.path): \(error.localizedDescription)",
                              ecid: ecid, firmware: firmware)
        }
        // tsschecker writes straight to the name it is given: use a temporary one,
        // so that a cut-off answer never looks like a saved ticket.
        let part = dir.appendingPathComponent(firmware.name + ".part")
        let final = ticketFile(ecid: ecid, firmware: firmware)
        try? fm.removeItem(at: part)
        let runner = ProcessRunner(executable: tsschecker, arguments: arguments(ecid: ecid, manifest: manifest, output: part),
                                   currentDirectory: dir)
        onLog("$ tsschecker " + runner.arguments.joined(separator: " "))
        guard let result = try? await runner.run(onLine: { line in onLog("  " + line) }) else {
            try? fm.removeItem(at: part)
            return await fail("tsschecker could not be started.", ecid: ecid, firmware: firmware)
        }
        let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.intValue ?? 0
        var written = size > 1000
        if written {
            try? fm.removeItem(at: final)
            do { try fm.moveItem(at: part, to: final) } catch {
                return await fail("Couldn't save \(final.lastPathComponent): \(error.localizedDescription)",
                                  ecid: ecid, firmware: firmware)
            }
        } else {
            try? fm.removeItem(at: part)
        }
        var outcome = Self.outcome(exitCode: result.exitCode, output: result.output, ticketWritten: written)

        // Don't trust a fresh ticket before reading it. One that doesn't parse
        // or isn't this pod's is put aside, so the next pass asks again rather
        // than counting a useless file as banked. An AMNM is kept but shouted
        // about: no genuine ticket of ours has one.
        var check: TicketCheck?
        // Which generator this ticket is *proved* to be pinned to. A restore
        // has to set the pod's boot-nonce to the generator the ticket was
        // signed for, so a ticket banked with the generator unknown is no more
        // restorable than one with no generator at all. It is therefore only
        // written down once the saved ticket's own BNCH confirms it.
        var pinnedGenerator: String?
        if written {
            let fresh = bank.check(final, expecting: ecid)
            check = fresh
            let found: Data? = fresh.manifest?.bootNonceHash ?? nil
            if let want = Self.expectedBootNonce(for: generator) {
                if found == want {
                    pinnedGenerator = generator
                } else {
                    // Keep the file: while Apple is still signing, a ticket
                    // that boots the pod tethered beats no ticket at all. But
                    // say so plainly and leave the generator unrecorded.
                    onLog("  WARNING: the ticket for \(firmware.name) is NOT pinned to generator "
                          + "\(generator) — its BNCH is \(found.map(FirmwareHash.hex) ?? "absent"), "
                          + "expected \(FirmwareHash.hex(want)). It can still boot this pod tethered, "
                          + "but it is not valid for an untethered restore.")
                }
            } else {
                onLog("  WARNING: the generator \(generator) is not 0x followed by sixteen hex "
                      + "digits, so the ticket for \(firmware.name) could not be checked against it.")
            }
            let unusable = fresh.manifest == nil || fresh.problems.contains {
                if case .wrongECID = $0 { return true }
                return false
            }
            if unusable {
                let suspect = final.appendingPathExtension("suspect")
                try? fm.removeItem(at: suspect)
                try? fm.moveItem(at: final, to: suspect)
                written = false
                outcome = .failed("The ticket Apple sent for \(firmware.name) isn't usable: "
                                  + fresh.problems.map(\.description).joined(separator: "; ")
                                  + ". It is set aside as \(suspect.lastPathComponent).")
            }
        }
        let news = await ledger.record(ecid: ecid, firmware: firmware, outcome: outcome,
                                       status: Self.tssStatus(in: result.output), check: check,
                                       generator: pinnedGenerator)
        return (outcome, check, news)
    }

    /// One place for the "it didn't work" exits, so every one of them is written down.
    private func fail(_ message: String, ecid: UInt64, firmware: Firmware)
        async -> (outcome: Outcome, check: TicketCheck?, news: [TicketNews]) {
        let outcome = Outcome.failed(message)
        let news = await ledger.record(ecid: ecid, firmware: firmware, outcome: outcome, status: nil, check: nil)
        return (outcome, check: nil, news: news)
    }

    /// Saves every ticket this pod doesn't have yet. One line per version for the log.
    public func saveMissing(ecid: UInt64, firmwares: [Firmware],
                            onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> [(firmware: Firmware, outcome: Outcome)] {
        var results: [(firmware: Firmware, outcome: Outcome)] = []
        for firmware in missing(ecid: ecid, from: firmwares) {
            if Task.isCancelled { break }
            results.append((firmware, await save(ecid: ecid, firmware: firmware, onLog: onLog)))
        }
        return results
    }

    /// What one pass over one pod produced.
    public struct Run: Sendable {
        public var ecid: UInt64
        public var results: [(firmware: Firmware, outcome: Outcome)]
        public var checks: [TicketCheck]
        public var news: [TicketNews]

        public init(ecid: UInt64, results: [(firmware: Firmware, outcome: Outcome)],
                    checks: [TicketCheck], news: [TicketNews]) {
            self.ecid = ecid; self.results = results; self.checks = checks; self.news = news
        }

        /// One sentence for the log, or nothing when there is nothing to say.
        public var summary: String? { TicketVault.summary(results) }
        public var savedBuilds: [String] {
            results.filter { $0.outcome == .saved || $0.outcome == .alreadySaved }.map { $0.firmware.name }
        }
    }

    /// Banks one pod: asks Apple for every build it hasn't got, checks the
    /// ones it has, writes all of it down. Idempotent — call it every time the
    /// pod shows up.
    public func bankTickets(ecid: UInt64, firmwares: [Firmware],
                            onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Run {
        var results: [(firmware: Firmware, outcome: Outcome)] = []
        var checks: [TicketCheck] = []
        var news: [TicketNews] = []
        for firmware in firmwares {
            if Task.isCancelled { break }
            let one = await attempt(ecid: ecid, firmware: firmware, onLog: onLog)
            results.append((firmware, one.outcome))
            if let check = one.check { checks.append(check) }
            news.append(contentsOf: one.news)
        }
        return Run(ecid: ecid, results: results, checks: checks, news: news)
    }

    /// One sentence for the app's log.
    public static func summary(_ results: [(firmware: Firmware, outcome: Outcome)]) -> String? {
        guard !results.isEmpty else { return nil }
        let saved = results.filter { $0.outcome == .saved }.map { $0.firmware.version }
        let unsigned = results.filter { $0.outcome == .notSigned }.map { $0.firmware.version }
        let failed = results.filter { if case .failed = $0.outcome { return true }; return false }.map { $0.firmware.version }
        var parts: [String] = []
        if !saved.isEmpty { parts.append("saved for " + saved.joined(separator: ", ")) }
        if !unsigned.isEmpty { parts.append("Apple no longer signs " + unsigned.joined(separator: ", ")) }
        if !failed.isEmpty { parts.append("couldn't get " + failed.joined(separator: ", ") + " (will try again next time)") }
        return parts.isEmpty ? nil : "Signing tickets: " + parts.joined(separator: "; ") + "."
    }
}

/// Looks after the tickets of every HomePod the app sees: once per pod in each
/// run of the app, in the background, without anything for the user to do.
public actor TicketKeeper {
    public static let shared = TicketKeeper()

    /// UserDefaults key. Set it to false to stop the app asking Apple for
    /// tickets by itself (`defaults write … saveSigningTickets -bool NO`).
    public static let defaultsKey = "saveSigningTickets"

    private var asked: Set<UInt64> = []
    private var candidates: [TicketVault.Firmware]?

    public init() {}

    /// The pods in this list a ticket can be asked for: a production HomePod
    /// board (0x38) in DFU or recovery mode, where its ECID can be read.
    public static func ecids(in devices: [ConnectedDevice]) -> [UInt64] {
        var seen: Set<UInt64> = []
        return devices.compactMap { device -> UInt64? in
            guard let ib = device.iboot, ib.isA8, ib.bdid == 0x38, let ecid = ib.ecid, ecid != 0 else { return nil }
            return seen.insert(ecid).inserted ? ecid : nil
        }
    }

    /// Call with every change of the USB device list. Returns at once; the
    /// work runs in the background and `onSummary` gets one sentence per pod
    /// when something was saved or could not be.
    public static func note(_ devices: [ConnectedDevice], defaults: UserDefaults = .standard,
                            onSummary: @escaping @Sendable (String) -> Void) {
        let ecids = Self.ecids(in: devices)
        guard !ecids.isEmpty else { return }
        if let enabled = defaults.object(forKey: defaultsKey) as? Bool, !enabled { return }
        guard let tsschecker = ToolLocator.locate(.tsschecker)?.url else { return }
        let vault = TicketVault(tsschecker: tsschecker)
        Task { await shared.look(after: ecids, vault: vault, onSummary: onSummary) }
    }

    /// The pods of this list that have not been looked after in this run yet.
    func claim(_ ecids: [UInt64]) -> [UInt64] {
        ecids.filter { asked.insert($0).inserted }
    }

    func look(after ecids: [UInt64], vault: TicketVault, onSummary: @escaping @Sendable (String) -> Void) async {
        let fresh = claim(ecids)
        guard !fresh.isEmpty else { return }
        if candidates == nil {
            let ipsws = (try? await FirmwareCatalog.fetch(HomePodModel.identifier, type: "ipsw", session: vault.session)) ?? []
            let otas = (try? await FirmwareCatalog.fetch(HomePodModel.identifier, type: "ota", session: vault.session)) ?? []
            candidates = TicketVault.candidates(ipsws: ipsws, otas: otas,
                                                extra: vault.cachedManifestFirmwares())
        }
        let list = candidates ?? TicketVault.pinned
        for ecid in fresh {
            let run = await vault.bankTickets(ecid: ecid, firmwares: list)
            if let summary = run.summary {
                onSummary(summary + " They are kept in \(vault.folder(ecid: ecid).path).")
            }
            // A build that was signed and isn't any more, a ticket that isn't
            // this pod's, an AMNM where there has never been one: say it plainly.
            for item in run.news { onSummary("Heads up — " + item.message) }
        }
    }
}
