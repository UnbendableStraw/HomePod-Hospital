import Foundation

// MARK: - Boot-chain backup (read-only)
//
// Copies the pod's signed boot chain off its own flash while it still boots:
// the firmware partition (asp_fw: iBoot + two device trees, and inside the
// iBoot the pod's personalised APTicket), the LLB partition (asp_llb) and the
// panic-log area — as raw dumps, kept per pod on this Mac, with their SHA-1s
// (R10, R11). R13 proved that the ticket in such a dump plus Apple's public
// payloads rebuilds the personalised boot files byte for byte, so these dumps
// plus a saved ticket are the un-brick recipe for the day Apple stops signing.
//
// This controller READS. It never writes disk2/disk3 — that half (the
// rebuild/write-back) is specified in docs/boot-chain-rebuild.md and is not
// built here. Same boot-once-then-probe shape as `DiagnosticsController.pull`
// and `FullDiagnosticsController.run`, same plumbing (`RamdiskShell`).
//
// Device nodes are resolved by IOMedia NAME, never by number: BSD numbering
// differs between ramdisk boots (research log 2026-11-24: on one boot the main
// APFS container was disk2 via disk0s1, Firmware disk3, LLB disk4 and the
// Recovery container disk0s2 → disk1 → disk1s1; on the 17M61 pod Firmware was
// disk2, LLB disk3, PanicLog disk4). "Identify by content, never by disk
// number." A numbered fallback is used for READS only, and is flagged.

/// Pod-side commands this feature runs. Every one is bounded and read-only.
public enum BootChainCommands {
    public static let basePath = "PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin"

    /// The one `ioreg` form this feature uses: the targeted IOMedia query the
    /// app already runs for the panic device (`DiagnosticsController.panicDeviceProbeCommand`;
    /// job 569 ran `ioreg -c IOMedia -r -l` to completion). ANSI colour is
    /// stripped on the pod, and each media node is folded into one line —
    /// `+-o <name>  <class …>  "BSD Name" = "diskN"` — for `BootChainMedia.parse`
    /// on the Mac. Never `ioreg -l`.
    public static let mediaProbeCommand = #"PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin; E=$(printf '\033'); ioreg -w 0 -r -c IOMedia -l 2>/dev/null | sed -e "s/$E\[[0-9;]*m//g" | sed -n -e '/+-o /h' -e '/"BSD Name" = /{H;g;s/\n/ /;p;}'"#

    /// `HPDEV=present|missing` for a device node, so a 0-byte read can be told
    /// from a device that isn't there.
    public static func deviceCheck(_ device: String) -> String {
        "\(basePath); if [ -c \(device) ]; then echo HPDEV=present; else echo HPDEV=missing; fi"
    }

    /// One megabyte of a raw area. Big aligned blocks: 512-byte reads return
    /// nothing on this NAND (DiagnosticsController). One MiB per command keeps
    /// each SSH round trip well inside the transport's timeout — job 568's
    /// `dd bs=1m count=64 | hexdump` and job 567's unbounded dd each killed
    /// the session (R56.3), so every read here has an explicit `count`.
    public static func readChunk(device: String, index: Int) -> String {
        "\(basePath); dd if=\(device) bs=1m count=1 skip=\(index) 2>/dev/null"
    }

    /// Mount point for the Recovery volume. The ramdisk's /mnt1 is the System
    /// volume's by convention; /mnt3 is what the research jobs used for a
    /// second, read-only mount.
    public static let recoveryMountPoint = "/mnt3"

    /// Mounts the Recovery volume READ-ONLY and reports what it found. The
    /// device must come from `BootChainMedia.recoveryVolume` — a volume named
    /// "Recovery" — never a guessed number: mounting the Data volume hangs
    /// the session (R: "NEVER mount /dev/disk1s2"). mount_apfs' own message is
    /// kept on failure, so a refused mount is never silent.
    public static func mountRecovery(device: String) -> String {
        // R62.2: the ramdisk root is read-only, so a missing mount point can
        // only be created after a RAM-only `mount -uw /` (NAND untouched).
        "\(basePath); export PATH; mkdir -p \(recoveryMountPoint) 2>/dev/null || { mount -uw / >/dev/null 2>&1; mkdir -p \(recoveryMountPoint) 2>/dev/null; }; umount \(recoveryMountPoint) 2>/dev/null; "
        + "if mount_apfs -o ro \(device) \(recoveryMountPoint) 2>&1; then echo HPMOUNT=ok; "
        + "if [ -f \(recoveryMountPoint)/boot/apticket.der ]; then echo HPTICKET=present; wc -c < \(recoveryMountPoint)/boot/apticket.der | sed 's/^ *//;s/^/HPSIZE=/'; "
        + "else echo HPTICKET=missing; ls \(recoveryMountPoint) 2>&1 | head -20; fi; else echo HPMOUNT=failed; fi"
    }

    public static let readRecoveryTicket = "\(basePath); cat \(recoveryMountPoint)/boot/apticket.der"

    /// Always runs after a successful mount, whatever happened in between.
    public static let unmountRecovery = "\(basePath); umount \(recoveryMountPoint) 2>&1; echo HPUMOUNT=$?"
}

/// What the IORegistry says about the pod's media, from `mediaProbeCommand`.
public struct BootChainMedia: Sendable, Equatable {
    public struct Node: Sendable, Equatable {
        /// The node name without its `@location` suffix ("Apple Firmware Media", "Recovery").
        public var name: String
        /// "disk2", "disk1s1".
        public var bsdName: String
        /// "IOMedia", "AppleAPFSVolume", … when the line carried one.
        public var className: String?

        public init(name: String, bsdName: String, className: String? = nil) {
            self.name = name; self.bsdName = bsdName; self.className = className
        }

        /// disk1s1 is a slice (an APFS volume); disk2 is a whole media.
        public var isSlice: Bool { bsdName.range(of: "^disk[0-9]+s[0-9]+$", options: .regularExpression) != nil }
    }

    public var nodes: [Node]

    public init(nodes: [Node]) { self.nodes = nodes }

    /// One node per `+-o name  <class …>  "BSD Name" = "diskN"` line.
    public static func parse(_ output: String) -> BootChainMedia {
        var nodes: [Node] = []
        for raw in output.components(separatedBy: .newlines) {
            guard let marker = raw.range(of: "+-o "),
                  let bsd = raw.range(of: #""BSD Name" = ""#) else { continue }
            let afterBSD = raw[bsd.upperBound...]
            guard let quote = afterBSD.firstIndex(of: "\"") else { continue }
            let bsdName = String(afterBSD[..<quote])
            guard bsdName.range(of: "^disk[0-9]+(s[0-9]+)?$", options: .regularExpression) != nil else { continue }
            var name = String(raw[marker.upperBound...])
            var className: String?
            if let cls = name.range(of: "<class ") {
                let rest = name[cls.upperBound...]
                className = String(rest.prefix { $0 != "," && $0 != ">" }).trimmingCharacters(in: .whitespaces)
                name = String(name[..<cls.lowerBound])
            } else if let bsdInName = name.range(of: #""BSD Name""#) {
                name = String(name[..<bsdInName.lowerBound])
            }
            name = name.trimmingCharacters(in: .whitespaces)
            if let at = name.range(of: "@", options: .backwards) { name = String(name[..<at.lowerBound]) }
            name = name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            nodes.append(Node(name: name, bsdName: bsdName, className: className))
        }
        return BootChainMedia(nodes: nodes)
    }

    func wholeMedia(named fragment: String) -> String? {
        nodes.first { !$0.isSlice && $0.name.range(of: fragment, options: .caseInsensitive) != nil }?.bsdName
    }

    /// "Apple Firmware Media" → asp_fw (iBoot + device trees).
    public var firmware: String? { wholeMedia(named: "Firmware Media") }
    /// "Apple LLB Media" → asp_llb.
    public var llb: String? { wholeMedia(named: "LLB Media") }
    /// "Apple PanicLog Media".
    public var panicLog: String? { wholeMedia(named: "PanicLog") }

    /// The APFS volume named exactly "Recovery" (role 0x4 on the
    /// RecoveryOSContainer; its whole content is one `boot/` directory). Only
    /// a sliced BSD name qualifies, and nothing named anything else — in
    /// particular never "Data" — is ever offered for a mount. nil on a pod
    /// without a Recovery container (the 17M61 pod's device list had none, R10).
    public var recoveryVolume: String? {
        nodes.first { $0.isSlice && $0.name.caseInsensitiveCompare("Recovery") == .orderedSame }?.bsdName
    }

    /// Any volume named "Data" — the encrypted one that hangs SSH if mounted.
    /// Listed so the log can say it was seen and left alone.
    public var dataVolume: String? {
        nodes.first { $0.isSlice && $0.name.caseInsensitiveCompare("Data") == .orderedSame }?.bsdName
    }
}

/// One raw area as read off the pod.
public struct BootChainItem: Sendable, Equatable {
    /// "asp_fw", "asp_llb", "paniclog".
    public var name: String
    /// The node it was read from, e.g. "/dev/rdisk2".
    public var device: String
    public var bytes: Data
    /// Hex SHA-1 of `bytes` (empty string when nothing was read).
    public var sha1: String
    public var note: String?

    public init(name: String, device: String, bytes: Data, sha1: String, note: String? = nil) {
        self.name = name; self.device = device; self.bytes = bytes; self.sha1 = sha1; self.note = note
    }

    /// 0 bytes is a FAILED read, never an empty or healthy area (R46.5, R57.3).
    public var readFailed: Bool { bytes.isEmpty }
    public var shortSHA1: String { String(sha1.prefix(12)) }
}

/// What the backup produced.
public struct BootChainBackup: Sendable {
    public var serial: String?
    /// The pod's ECID when known: from DFU for a pod the app booted, from the
    /// ticket itself for a pod that was already in the ramdisk.
    public var ecid: UInt64?
    /// Whether `ecid` came from the pod (DFU banner) or only from the ticket.
    public var ecidFromTicketOnly: Bool
    public var items: [BootChainItem]
    public var containers: [IMG4Container]
    public var harvested: HarvestedTicket?
    public var identity: HarvestedTicketIdentity?
    /// nil when there was nothing to compare (no pod ECID, or no ticket).
    public var ticketECIDMatches: Bool?
    /// The Recovery volume's `/boot/boot/apticket.der`, when the pod has one.
    public var recoveryTicket: Data?
    public var recoveryDevice: String?
    public var notes: [String]
    public var date: Date

    public init(serial: String? = nil, ecid: UInt64? = nil, ecidFromTicketOnly: Bool = false,
                items: [BootChainItem] = [], containers: [IMG4Container] = [],
                harvested: HarvestedTicket? = nil, identity: HarvestedTicketIdentity? = nil,
                ticketECIDMatches: Bool? = nil, recoveryTicket: Data? = nil, recoveryDevice: String? = nil,
                notes: [String] = [], date: Date = Date()) {
        self.serial = serial; self.ecid = ecid; self.ecidFromTicketOnly = ecidFromTicketOnly
        self.items = items; self.containers = containers
        self.harvested = harvested; self.identity = identity
        self.ticketECIDMatches = ticketECIDMatches; self.recoveryTicket = recoveryTicket
        self.recoveryDevice = recoveryDevice; self.notes = notes; self.date = date
    }

    public func item(_ name: String) -> BootChainItem? { items.first { $0.name == name } }
    public var firmware: BootChainItem? { item("asp_fw") }
    public var llb: BootChainItem? { item("asp_llb") }
    public var panicLog: BootChainItem? { item("paniclog") }
    public var iBootVersion: String? { harvested?.iBootVersion ?? containers.first { $0.payloadType == "ibot" }?.payloadDescription }
    public var ecidName: String? { ecid.map(TicketVault.ecidName) }

    /// The ticket can be filed: there is one, it is readable, and it is not
    /// known to belong to another pod.
    public var harvestedIsBankable: Bool { harvested != nil && ecid != nil && ticketECIDMatches != false }

    /// "bootchain-<serial-or-ECID>-<timestamp>".
    public var folderName: String {
        let who = serial ?? ecidName ?? "unknown"
        let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        return "bootchain-\(who)-\(stamp)"
    }

    /// Where backups go by default: beside the tickets, one folder per pod.
    public static func defaultDirectory(ecid: UInt64?) -> URL {
        let base = AppPaths.bootChain
        guard let ecid else { return base }
        return base.appendingPathComponent(TicketVault.ecidName(ecid), isDirectory: true)
    }

    /// What manifest.json holds. No ticket bytes: the dump files carry them,
    /// and this file is for reading.
    public struct Manifest: Codable, Sendable {
        public struct Item: Codable, Sendable {
            public var name: String
            public var device: String
            public var bytes: Int
            public var sha1: String
            public var readFailed: Bool
            public var file: String?
            public var note: String?
        }
        public struct Container: Codable, Sendable {
            public var offset: Int
            public var length: Int
            public var payloadType: String?
            public var description: String?
            public var hasManifest: Bool
            public var manifestLength: Int?
            public var restoreInfoLength: Int?
        }
        public struct Ticket: Codable, Sendable {
            public var iBootVersion: String?
            public var build: String?
            public var version: String?
            public var identifiedBy: String
            public var sourceOffset: Int
            public var manifestLength: Int
            public var ecidMatchesPod: Bool?
            public var sha1: String
        }
        public var date: Date
        public var appVersion: String?
        public var serial: String?
        public var ecid: String?
        public var ecidFromTicketOnly: Bool
        public var items: [Item]
        public var containers: [Container]
        public var ticket: Ticket?
        public var recoveryTicketBytes: Int?
        public var recoveryTicketSHA1: String?
        public var recoveryDevice: String?
        public var notes: [String]
    }

    public func manifest(appVersion: String?) -> Manifest {
        Manifest(
            date: date, appVersion: appVersion, serial: serial, ecid: ecidName,
            ecidFromTicketOnly: ecidFromTicketOnly,
            items: items.map { item in
                Manifest.Item(name: item.name, device: item.device, bytes: item.bytes.count, sha1: item.sha1,
                              readFailed: item.readFailed, file: item.readFailed ? nil : item.name + ".bin",
                              note: item.note)
            },
            containers: containers.map { c in
                Manifest.Container(offset: c.offset, length: c.length, payloadType: c.payloadType,
                                   description: c.payloadDescription, hasManifest: c.manifest != nil,
                                   manifestLength: c.manifest?.count, restoreInfoLength: c.restoreInfoLength)
            },
            ticket: harvested.map { t in
                Manifest.Ticket(iBootVersion: t.iBootVersion, build: identity?.build, version: identity?.version,
                                identifiedBy: identity?.source.rawValue ?? "unknown",
                                sourceOffset: t.sourceOffset, manifestLength: t.manifestDER.count,
                                ecidMatchesPod: ticketECIDMatches,
                                sha1: FirmwareHash.hex(FirmwareHash.sha1(t.manifestDER)))
            },
            recoveryTicketBytes: recoveryTicket?.count,
            recoveryTicketSHA1: recoveryTicket.map { FirmwareHash.hex(FirmwareHash.sha1($0)) },
            recoveryDevice: recoveryDevice,
            notes: notes)
    }

    /// Writes `asp_fw.bin`, `asp_llb.bin`, `paniclog.bin` (only the ones that
    /// were read — a failed read writes no file and says so in the manifest),
    /// `recovery-apticket.der` when there is one, and `manifest.json`, into
    /// `<directory>/bootchain-<serial-or-ECID>-<timestamp>/`. The folder is
    /// private to this Mac like the ticket vault: the firmware dump carries
    /// the pod's ticket.
    @discardableResult
    public func write(to directory: URL, appVersion: String? = nil) throws -> [URL] {
        let fm = FileManager.default
        let base = directory.appendingPathComponent(folderName, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var written: [URL] = []
        for item in items where !item.readFailed {
            let url = base.appendingPathComponent(item.name + ".bin")
            try item.bytes.write(to: url, options: .atomic)
            written.append(url)
        }
        if let recoveryTicket, !recoveryTicket.isEmpty {
            let url = base.appendingPathComponent("recovery-apticket.der")
            try recoveryTicket.write(to: url, options: .atomic)
            written.append(url)
        }
        let manifestURL = base.appendingPathComponent("manifest.json")
        try JSONEncoder.iso.encode(manifest(appVersion: appVersion)).write(to: manifestURL, options: .atomic)
        written.append(manifestURL)
        return written
    }
}

// MARK: - The controller

public final class BootChainBackupController: @unchecked Sendable {
    let booter: RamdiskBooter
    /// Where cached build manifests are, for naming the ticket's build. nil
    /// falls back to the iBoot version table alone.
    public var bank: TicketBank?
    /// asp_fw is registered by iBoot as 8 MiB though every dump so far was
    /// 4 MiB (research log "Also worth keeping"): up to this many 1 MiB reads
    /// are tried, and what came back is what is recorded.
    public var firmwareChunks = 8
    public var llbChunks = 1
    public var panicLogChunks = 1
    /// Used for READS only when the IORegistry gave no name, and flagged in
    /// the notes as unverified. Never used for a mount.
    public var fallbackDevices = ["asp_fw": "/dev/rdisk2", "asp_llb": "/dev/rdisk3", "paniclog": "/dev/rdisk4"]

    public init(booter: RamdiskBooter, bank: TicketBank? = nil) {
        self.booter = booter
        self.bank = bank
    }

    public enum Outcome: Sendable {
        case ok(BootChainBackup)
        case failed(String)
    }

    public func run(ecid: UInt64,
                    onPhase: @escaping @Sendable (SysCfgPhase) -> Void = { _ in },
                    onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome {
        onPhase(.unlocking)
        let pod: BootedPod
        do {
            onPhase(.bootingRamdisk)
            pod = try await booter.boot(ecid: ecid, onLog: onLog)
        } catch {
            return .failed(error.localizedDescription)
        }
        defer { Task { await pod.teardown() } }
        onPhase(.working)
        let outcome = await Self.run(on: pod, ecid: ecid, bank: bank,
                                     chunks: (firmwareChunks, llbChunks, panicLogChunks),
                                     fallbacks: fallbackDevices, onLog: onLog)
        onPhase(.done)
        return outcome
    }

    /// The whole job on a pod that is already booted. Does not tear it down.
    public static func run(on pod: BootedPod, ecid: UInt64, bank: TicketBank? = nil,
                           chunks: (firmware: Int, llb: Int, panicLog: Int) = (8, 1, 1),
                           fallbacks: [String: String] = ["asp_fw": "/dev/rdisk2", "asp_llb": "/dev/rdisk3", "paniclog": "/dev/rdisk4"],
                           onLog: @escaping @Sendable (String) -> Void = { _ in }) async -> Outcome {
        guard let shell = pod.shell else {
            return .failed("This booter doesn't expose a shell, so the firmware partitions can't be read.")
        }
        var backup = BootChainBackup(ecid: ecid == 0 ? nil : ecid)

        // 1. Who is this? Best-effort, like FullDiagnosticsController: a pod
        //    with a blank chip has no serial, and that is not a reason to
        //    skip backing up its boot chain.
        onLog("identifying the unit (SysCfg read)…")
        do {
            let blob = try await pod.transport.readRawBlob()
            let parsed = SysCfgParser.parse(blob)
            backup.serial = parsed.serialNumber
            onLog("serial \(parsed.serialNumber ?? "not found").")
        } catch {
            onLog("couldn't read SysCfg for the serial: \(error.localizedDescription)")
            backup.notes.append("Serial not read: \(error.localizedDescription)")
        }

        // 2. Which device is which — by name.
        if Task.isCancelled { return .failed("The backup was cancelled.") }
        onLog("resolving the firmware, LLB and panic-log media by IORegistry name…")
        var media = BootChainMedia(nodes: [])
        do {
            media = BootChainMedia.parse(try await shell.run(BootChainCommands.mediaProbeCommand))
            let seen = media.nodes.map { "\($0.bsdName) = \($0.name)" }.joined(separator: ", ")
            onLog("media: " + (seen.isEmpty ? "(nothing recognisable in the IORegistry output)" : seen))
        } catch {
            onLog("couldn't query the IORegistry for the media names: \(error.localizedDescription)")
            backup.notes.append("IORegistry media query failed: \(error.localizedDescription)")
        }
        if let data = media.dataVolume {
            onLog("the encrypted Data volume is \(data) — it is never touched.")
        }

        func resolve(_ name: String, _ named: String?) -> (device: String, note: String?)? {
            if let named { return ("/dev/r" + named, nil) }
            guard let fallback = fallbacks[name] else { return nil }
            let note = "\(name): the IORegistry gave no name for it, so the historical \(fallback) was read instead — UNVERIFIED: device numbers differ between boots, so this may be a different area."
            onLog(note)
            return (fallback, note)
        }

        // 3. The dumps. Every read is bounded; 0 bytes is a failed read.
        let plan: [(name: String, named: String?, maxChunks: Int)] = [
            ("asp_fw", media.firmware, chunks.firmware),
            ("asp_llb", media.llb, chunks.llb),
            ("paniclog", media.panicLog, chunks.panicLog),
        ]
        for step in plan {
            if Task.isCancelled { return .failed("The backup was cancelled.") }
            guard let target = resolve(step.name, step.named) else {
                let note = "\(step.name): no device could be resolved; not read."
                backup.items.append(BootChainItem(name: step.name, device: "?", bytes: Data(), sha1: "", note: note))
                backup.notes.append(note)
                continue
            }
            var item = await readArea(name: step.name, device: target.device, maxChunks: step.maxChunks,
                                      shell: shell, onLog: onLog)
            if let extra = target.note {
                item.note = [item.note, extra].compactMap { $0 }.joined(separator: " ")
                backup.notes.append(extra)
            }
            if item.readFailed, let note = item.note { backup.notes.append(note) }
            backup.items.append(item)
        }

        // 4. What is in the firmware dump: the containers, and the ticket.
        if let firmware = backup.firmware, !firmware.readFailed {
            backup.containers = BootChainImage.img4Containers(in: firmware.bytes)
            let list = backup.containers.map { c in
                "\(c.payloadType ?? "?")\(c.payloadDescription.map { " (\($0))" } ?? "") at 0x\(String(c.offset, radix: 16)), \(c.length) bytes"
                    + (c.manifest != nil ? ", with IM4M" : "") + (c.restoreInfoLength.map { ", IM4R \($0) bytes" } ?? "")
            }
            onLog("asp_fw holds \(backup.containers.count) IMG4 container\(backup.containers.count == 1 ? "" : "s"): "
                  + (list.isEmpty ? "none" : list.joined(separator: "; ")))
            do {
                let ticket = try BootChainImage.harvestTicket(fromFirmwareDump: firmware.bytes)
                backup.harvested = ticket
                let identity = bank?.identify(ticket) ?? BootChainImage.identify(ticket, candidates: [])
                backup.identity = identity
                var line = "ticket: "
                if let podECID = backup.ecid {
                    if let found = ticket.ecid {
                        backup.ticketECIDMatches = found == podECID
                        line += found == podECID ? "ECID matches" : "ECID does NOT match this pod — it will not be banked under this pod"
                    } else {
                        line += "names no ECID (unusual)"
                    }
                } else if let found = ticket.ecid {
                    // Pre-booted pod: the app never saw its DFU banner, so the
                    // ticket's own ECID is the only one there is.
                    backup.ecid = found
                    backup.ecidFromTicketOnly = true
                    line += "names an ECID; the pod's own wasn't read (it was already booted), so the ticket's is used for filing"
                    backup.notes.append("ECID taken from the ticket, not from the pod's DFU banner.")
                } else {
                    line += "names no ECID and the pod's wasn't read"
                }
                line += ", build \(identity.description)"
                if identity.source == .unknown, let family = BootChainImage.familyHint(forIBootVersion: ticket.iBootVersion) {
                    line += " (\(family))"
                }
                if identity.source == .buildManifest {
                    line += " — \(identity.matchedObjects) object digest\(identity.matchedObjects == 1 ? "" : "s") agree with the cached BuildManifest"
                }
                line += "; IM4M \(ticket.manifestDER.count) bytes at 0x\(String(ticket.sourceOffset, radix: 16))."
                onLog(line)
                if ticket.parsed.hasAMNM {
                    let note = "The harvested ticket carries AMNM, which no genuine HomePod ticket of ours does."
                    onLog("heads up: " + note)
                    backup.notes.append(note)
                }
            } catch {
                onLog("no ticket harvested: \(error.localizedDescription)")
                backup.notes.append("No ticket harvested: \(error.localizedDescription)")
            }
        } else {
            backup.notes.append("asp_fw was not read, so no ticket could be harvested.")
        }

        // 5. The Recovery volume's own ticket. Best-effort and never fatal.
        if Task.isCancelled { return .failed("The backup was cancelled.") }
        if let device = media.recoveryVolume {
            await readRecoveryTicket(device: "/dev/" + device, shell: shell, into: &backup, onLog: onLog)
        } else {
            let note = media.nodes.isEmpty
                ? "Recovery volume not looked for: the IORegistry media list was empty."
                : "No volume named \"Recovery\" in the IORegistry — a 13.4.8 pod has no RecoveryOSContainer (R10's device list had none); newer builds do. Nothing was mounted."
            onLog(note)
            backup.notes.append(note)
        }

        if backup.items.allSatisfy(\.readFailed) {
            return .failed("None of the firmware areas could be read (every dd returned 0 bytes). "
                           + backup.notes.joined(separator: " "))
        }
        onLog("boot-chain backup finished.")
        return .ok(backup)
    }

    /// Reads an area 1 MiB at a time until a short or empty chunk. 0 bytes
    /// overall is recorded as a failed read, never as empty (R46.5, R57.3).
    static func readArea(name: String, device: String, maxChunks: Int, shell: RamdiskShell,
                         onLog: @escaping @Sendable (String) -> Void) async -> BootChainItem {
        let chunk = 1 << 20
        var present = true
        if let check = try? await shell.run(BootChainCommands.deviceCheck(device)), check.contains("HPDEV=missing") {
            present = false
        }
        guard present else {
            let note = "\(name): READ FAILED — \(device) does not exist on this ramdisk."
            onLog(note)
            return BootChainItem(name: name, device: device, bytes: Data(), sha1: "", note: note)
        }
        onLog("reading \(name) from \(device) (up to \(maxChunks) MiB)…")
        var data = Data()
        var failure: String?
        for index in 0..<max(1, maxChunks) {
            if Task.isCancelled { break }
            do {
                let part = try await shell.dumpBinary(BootChainCommands.readChunk(device: device, index: index))
                data.append(part)
                if part.count < chunk { break }
            } catch {
                failure = error.localizedDescription
                break
            }
        }
        if data.isEmpty {
            let why = failure.map { " (\($0))" } ?? ""
            let note = "\(name): READ FAILED — \(device) returned 0 bytes\(why). This is a failed read, not an empty area."
            onLog(note)
            return BootChainItem(name: name, device: device, bytes: Data(), sha1: "", note: note)
        }
        let sha1 = FirmwareHash.hex(FirmwareHash.sha1(data))
        var note: String?
        if let failure {
            note = "\(name): the read stopped early after \(data.count) bytes: \(failure)"
            onLog(note!)
        }
        if name == "asp_fw" && data.count == maxChunks * chunk {
            note = [note, "asp_fw returned the full \(maxChunks) MiB that was asked for; the area may be larger still (iBoot registers it as 8 MiB)."].compactMap { $0 }.joined(separator: " ")
        }
        if name == "paniclog" && data.allSatisfy({ $0 == 0 }) {
            note = [note, "paniclog: all zero — never written (R57.3). Not evidence of anything either way."].compactMap { $0 }.joined(separator: " ")
        }
        onLog("\(name): \(Self.formatted(data.count)) bytes, SHA-1 \(sha1).")
        return BootChainItem(name: name, device: device, bytes: data, sha1: sha1, note: note)
    }

    /// Mounts the named Recovery volume read-only, copies `boot/apticket.der`
    /// out of it, and unmounts. Only ever called with a device that the
    /// IORegistry named "Recovery".
    static func readRecoveryTicket(device: String, shell: RamdiskShell, into backup: inout BootChainBackup,
                                   onLog: @escaping @Sendable (String) -> Void) async {
        onLog("mounting the Recovery volume \(device) read-only for its apticket.der…")
        let mount: String
        do { mount = try await shell.run(BootChainCommands.mountRecovery(device: device)) }
        catch {
            let note = "Recovery volume: the mount command failed to run (\(error.localizedDescription)); its ticket wasn't read."
            onLog(note); backup.notes.append(note); return
        }
        guard mount.contains("HPMOUNT=ok") else {
            let said = mount.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("HPMOUNT") }.suffix(2).joined(separator: " / ")
            let note = "Recovery volume \(device) couldn't be mounted read-only" + (said.isEmpty ? "." : ": \(said)") + " Its ticket wasn't read."
            onLog(note); backup.notes.append(note); return
        }
        backup.recoveryDevice = device
        // From here on the unmount must happen whatever else does.
        if mount.contains("HPTICKET=present") {
            let expected = mount.components(separatedBy: .newlines)
                .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("HPSIZE=") }
                .flatMap { Int($0.trimmingCharacters(in: .whitespaces).dropFirst("HPSIZE=".count).trimmingCharacters(in: .whitespaces)) }
            do {
                let der = try await shell.dumpBinary(BootChainCommands.readRecoveryTicket)
                if der.isEmpty {
                    let note = "Recovery ticket: READ FAILED — cat returned 0 bytes."
                    onLog(note); backup.notes.append(note)
                } else if let expected, expected != der.count {
                    let note = "Recovery ticket: \(der.count) bytes came back but the file is \(expected) bytes — not kept."
                    onLog(note); backup.notes.append(note)
                } else if (try? IM4M.parse(der)) == nil {
                    let note = "Recovery ticket: \(der.count) bytes read but it doesn't parse as an IM4M — not kept."
                    onLog(note); backup.notes.append(note)
                } else {
                    backup.recoveryTicket = der
                    onLog("recovery ticket: \(der.count) bytes (apticket.der on \(device)).")
                }
            } catch {
                let note = "Recovery ticket: couldn't read apticket.der: \(error.localizedDescription)"
                onLog(note); backup.notes.append(note)
            }
        } else {
            let note = "Recovery volume \(device) mounted, but it has no boot/apticket.der."
            onLog(note); backup.notes.append(note)
        }
        let unmount = (try? await shell.run(BootChainCommands.unmountRecovery)) ?? ""
        if unmount.contains("HPUMOUNT=0") {
            onLog("Recovery volume unmounted.")
        } else {
            let note = "Recovery volume: umount \(BootChainCommands.recoveryMountPoint) did not confirm (read-only mount, so nothing is lost)."
            onLog(note); backup.notes.append(note)
        }
    }

    static func formatted(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: count)) ?? String(count)
    }
}
