import Foundation

// MARK: - The DFU banner, in plain English
//
// A HomePod in DFU publishes a USB serial string at enumeration. It is not
// decoration: it carries most of what a tech needs to know before touching the
// pod, and the app already reads it (IBootSerial, DeviceInfo.swift). This file
// only INTERPRETS it — there is one banner parser in this app and it is
// IBootSerial's initialiser. Don't add a second one.
//
// Measured on a 1st-gen HomePod (A8 / T7000, board b238a), 2026-11-23
// (multipod/softdfu/FINDINGS-2026-11-23.md):
//
//   SecureROM DFU:      CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:… IBFL:1C
//                       SRTG:[iBoot-1992.0.0.1.19]
//   boot-loader DFU:    SDOM:01 CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:… IBFL:1D
//                       (no SRTG, and no PWND possible)
//
// Three of the fields change what you should do next, so they get the most
// words below: CPFM (is this board even capable of accepting unsigned code),
// SRTG (who is answering — the ROM, or a boot loader we or the pod loaded) and
// PWND (has checkm8 already run, which invalidates any signature test).

/// CPFM: the chip's production / security mode, straight out of
/// `[0x2_0E02A000]` bits 0 and 1 (`FUN_100011910` reads exactly these two).
///
/// Every retail HomePod reads `CPFM:03`. `CPFM:00` is the only state in which
/// the SecureROM's accept-an-unverified-image path is reachable, and it needs
/// fuses that aren't blown on a shipped part — so CPFM is the single most
/// diagnostic field on the banner, and the one that settles "could this board
/// ever boot unsigned code" without any guessing.
public struct ChipProductionMode: Sendable, Equatable {
    public let raw: UInt32

    public init(_ raw: UInt32) { self.raw = raw }

    /// Bit 0 — production-fused (effective production status).
    public var isProduction: Bool { raw & 0b01 != 0 }
    /// Bit 1 — secure mode: the ROM verifies what it boots.
    public var isSecure: Bool { raw & 0b10 != 0 }
    /// Both bits clear: a demoted / development part.
    public var isDemoted: Bool { !isProduction && !isSecure }
    /// What a shipped HomePod reads.
    public var isRetail: Bool { isProduction && isSecure }
    /// CPFM 02: bit 0 (production) clear while bit 1 (secure) is still set.
    ///
    /// On T7000 this is what SOFTWARE demotion leaves behind, never a fuse
    /// state a retail pod ships in: the ROM's own routine at `0x10000a030`
    /// clears the production bit, bit 1 is hardware write-protected (the
    /// store gadget that writes SRAM leaves it unchanged, job 450), and the
    /// effective register is one-way for bit 0 until a power cycle reloads
    /// it from fuses (jobs 500/501, 2026-11-25). It gains nothing — the
    /// accept-unverified gate tests secure mode first — and it breaks two
    /// things: a genuine, validly ticketed Apple image is REJECTED (expected
    /// EPRO is derived from the production bit; job 453), and the AES
    /// engine's GID key changes, so `gaster decrypt` returns wrong, plausible
    /// bytes with no error (R "15:47": wrong IV/key pairs at CPFM 02, correct
    /// ones after a power cycle at 03).
    public var isSoftDemoted: Bool { !isProduction && isSecure }

    /// "03 — production, secure".
    public var label: String {
        var parts: [String] = []
        parts.append(isProduction ? "production" : "not production-fused")
        parts.append(isSecure ? "secure" : "secure mode off")
        return String(format: "%02X", raw) + " — " + parts.joined(separator: ", ")
    }

    public var meaning: String {
        if isRetail {
            return "Normal for every HomePod Apple sold: the chip is production-fused and in secure mode, so its boot ROM only runs code Apple signed. Unsigned boot loaders are impossible on this board — checkm8 is the only way in, and that is what the app uses."
        }
        if isDemoted {
            return "This chip is DEMOTED: neither production nor secure. This is the one state in which the boot ROM will run an image that fails verification. Retail HomePods never read this, so either this is a factory/development part or something is wrong with how the banner was read."
        }
        if isProduction && !isSecure {
            return "Production-fused but secure mode is off. Retail HomePods never read this — treat it as a development part."
        }
        return "Secure mode is on but the production bit is clear: a SOFT-DEMOTED pod. On this chip that is what a software demotion through the boot ROM leaves behind until the next power cycle, not a fuse state Apple ships. It gains nothing (secure mode still gates every image) and it breaks two things: Apple-signed images are rejected, and the AES engine decrypts with the wrong GID keys and reports no error. Pull power, let it come back at CPFM 03, and only then decrypt or send anything."
    }
}

/// Which boot stage answered the DFU banner. Told apart by SRTG, which only
/// the SecureROM prints.
public enum DFUStage: String, Sendable, Equatable, Codable {
    /// The chip's own boot ROM. checkm8 (gaster) works here and nowhere else.
    case secureROM
    /// An iBSS/iBEC already loaded, or the pod's own LLB, running its DFU.
    /// Same USB product ID, no SRTG. gaster HANGS here rather than failing.
    case loadedBootLoader
    /// Nothing readable yet (the string hasn't arrived, or isn't a DFU banner).
    case unknown

    /// Which stage published this banner. SRTG is the discriminator: only the
    /// boot ROM prints it. A device that hasn't published a banner at all has
    /// no CPID either, and that is `.unknown` rather than a loaded stage.
    public init(_ ib: IBootSerial) {
        if ib.srtg != nil { self = .secureROM }
        else if ib.cpid != nil { self = .loadedBootLoader }
        else { self = .unknown }
    }

    public var title: String {
        switch self {
        case .secureROM: return "SecureROM (the chip's own DFU)"
        case .loadedBootLoader: return "A loaded boot loader's DFU"
        case .unknown: return "Not readable yet"
        }
    }

    public var meaning: String {
        switch self {
        case .secureROM:
            return "You are talking to the A8's boot ROM. This is where a restore, a diagnostic boot and checkm8 all have to start — upside-down DFU on a working unit lands here."
        case .loadedBootLoader:
            return "A boot loader is answering, not the ROM: either one the app just sent, the pod's own LLB after a failed start, or a \"soft DFU\" asked for through the power chip. gaster hangs here instead of failing, so nothing should start checkm8 against this. Unplug power, then USB, and go back into DFU from cold."
        case .unknown:
            return "The HomePod hasn't published a readable banner yet. Give it a moment, or re-seat the adapter."
        }
    }
}

/// The A8 SecureROM's own build string. A banner that reports this SRTG is the
/// ROM talking; anything else is a loaded stage that happens to print one.
public enum SecureROM {
    public static let a8SRTG = "iBoot-1992.0.0.1.19"
}

/// The whole banner, decoded: what each field is, what this one says, and what
/// that means for the job the tech is about to run.
public struct DFUBannerReport: Sendable, Equatable {
    public let serial: IBootSerial
    public let stage: DFUStage
    public let productionMode: ChipProductionMode?
    public let board: A8Board?
    /// Rows for the UI, in banner order. Same `DiagRow` the full-diagnostics
    /// report uses, so the existing row views render them unchanged.
    public let rows: [DiagRow]
    /// The one or two sentences worth putting above the rows.
    public let headline: String
    /// Things that change what the tech should do next, worst first.
    public let warnings: [String]

    /// Where the CPFM in this report came from. The USB serial string — and
    /// so this banner — is built ONCE, when the pod enumerates. A demotion
    /// done afterwards through the pwned ROM changes the register and not
    /// the string, so a banner can say 03 while the chip is at 02 (R "15:47",
    /// 2026-11-25: the wrong keys were measured on a pod whose banner still
    /// read CPFM:03). Always true for a report built from `IBootSerial`.
    /// Anything that depends on the production bit — a decrypt, a signed
    /// send after ROM work — reads the register, not this.
    public var cpfmIsFromEnumeration: Bool = true
    /// The sentence that goes with `cpfmIsFromEnumeration`.
    public static let cpfmEnumerationNote =
        "CPFM in this banner was built when the pod enumerated; read the register when it matters."

    /// CPFM 02 — see `ChipProductionMode.isSoftDemoted`. False when the
    /// banner carries no CPFM.
    public var isSoftDemoted: Bool { productionMode?.isSoftDemoted ?? false }

    /// The one thing a soft-demoted pod must not be asked to do. nil unless
    /// the banner says the pod is soft-demoted. Measured on 2026-11-25 15:47:
    /// `gaster decrypt_kbag` on the same key bags gave different, wrong
    /// IV/key pairs at CPFM 02 and the right ones after a power cycle at 03,
    /// with no error either time.
    public var decryptGuard: String? {
        guard isSoftDemoted else { return nil }
        return Self.decryptGuardText
    }
    public static let decryptGuardText =
        "Do not run gaster decrypt on this pod: a soft-demoted CPFM decrypts with the wrong GID keys and reports no error."

    public init(_ ib: IBootSerial) {
        serial = ib
        let stage = DFUStage(ib)
        self.stage = stage
        productionMode = ib.productionMode
        board = ib.a8Board

        var rows: [DiagRow] = []
        var warnings: [String] = []

        // --- SRTG / which stage is talking ------------------------------------
        if let srtg = ib.srtg {
            let isKnownROM = srtg == SecureROM.a8SRTG
            rows.append(DiagRow(id: "dfu.srtg", label: "Answering (SRTG)", value: srtg,
                                verdict: isKnownROM ? .pass : .info,
                                note: isKnownROM
                                    ? "The A8 boot ROM itself. " + DFUStage.secureROM.meaning
                                    : "A stage that prints its own SRTG, but not the A8 boot ROM we know (\(SecureROM.a8SRTG)). Treat it as a loaded boot loader until you know otherwise."))
            if !isKnownROM { warnings.append("SRTG is \(srtg), not the A8 boot ROM's \(SecureROM.a8SRTG).") }
        } else if ib.cpid != nil {
            rows.append(DiagRow(id: "dfu.srtg", label: "Answering (SRTG)", value: "absent",
                                verdict: .warn, note: DFUStage.loadedBootLoader.meaning))
            warnings.append("A loaded boot loader is answering, not the boot ROM — checkm8 will hang here, not fail.")
        }

        // --- CPFM: can this board ever accept unsigned code -------------------
        if let mode = productionMode {
            // The banner is a snapshot from enumeration: a demotion done since
            // (through the pwned ROM) is not in it. Say so on the row, every
            // time, so nobody reads 03 here as proof of 03 now.
            rows.append(DiagRow(id: "dfu.cpfm", label: "Chip mode (CPFM)", value: mode.label,
                                verdict: mode.isRetail ? .pass : (mode.isSoftDemoted ? .fail : .warn),
                                note: mode.meaning + " " + Self.cpfmEnumerationNote))
            if mode.isSoftDemoted {
                warnings.append("CPFM is 02: soft-demoted (production bit cleared by software). Pull power before decrypting or sending anything — it comes back at 03.")
                warnings.append(Self.decryptGuardText)
            } else if !mode.isRetail {
                warnings.append("CPFM is \(String(format: "%02X", mode.raw)), not the retail 03.")
            }
        }

        // --- PWND: has checkm8 already run ------------------------------------
        if let pwnd = ib.pwnd {
            rows.append(DiagRow(id: "dfu.pwnd", label: "Exploited (PWND)", value: pwnd, verdict: .info,
                                note: "The boot ROM is already unlocked by checkm8, so it will accept our boot loaders. It also means any test of how this pod treats signatures is meaningless right now — the signature checks are already patched out. Pull power to get a clean ROM back."))
            warnings.append("Already exploited (PWND:[\(pwnd)]) — signature-behaviour tests taken now mean nothing.")
        }

        // --- Chip ---------------------------------------------------------------
        if let cpid = ib.cpid {
            let isA8 = cpid == 0x7000
            rows.append(DiagRow(id: "dfu.cpid", label: "Chip (CPID)", value: String(format: "0x%04X", cpid),
                                verdict: isA8 ? .pass : .fail,
                                note: isA8 ? "Apple A8 (T7000) — the 1st-gen HomePod's processor."
                                           : "Not an A8 (T7000). This app only works on the 1st-gen HomePod."))
            if !isA8 { warnings.append("Chip is 0x\(String(format: "%04X", cpid)), not the A8's 0x7000.") }
        }
        if let cprv = ib.cprv {
            rows.append(DiagRow(id: "dfu.cprv", label: "Chip revision (CPRV)", value: String(format: "%02X", cprv),
                                verdict: .info, note: "Silicon revision. Every HomePod we have measured reads 11."))
        }

        // --- Board id: straps, not fuses ---------------------------------------
        if let bdid = ib.bdid {
            let value = String(format: "0x%02X", bdid)
            let note = "The board id is sampled from eight GPIO straps every single boot, not read from fuses — if it ever reads wrong, suspect those pins (or a bridge from a repair) rather than a blown fuse. "
            if let board {
                rows.append(DiagRow(id: "dfu.bdid", label: "Board (BDID)", value: "\(value) — \(board.codename)\(board.isDevFused ? " DEV" : ""), \(board.productName)",
                                    verdict: board.isRetailHomePod ? .pass : (board.kind == .otherProduct ? .fail : .warn),
                                    note: note + (board.isRetailHomePod
                                        ? "0x38 is the production HomePod board, the only one Apple shipped firmware for."
                                        : "Apple's retail HomePod firmware is built for 0x38 only.")))
                if !board.isRetailHomePod, let why = A8BoardGate.restoreBlocker(ib) { warnings.append(why) }
            } else {
                rows.append(DiagRow(id: "dfu.bdid", label: "Board (BDID)", value: value, verdict: .warn,
                                    note: note + "This isn't an A8 board id the app knows."))
                warnings.append("Board id \(value) isn't a known A8 board.")
            }
        }

        // --- Identity and flags --------------------------------------------------
        if let ecid = ib.ecid {
            rows.append(DiagRow(id: "dfu.ecid", label: "Chip ID (ECID)", value: String(format: "0x%016llX", ecid),
                                verdict: .info, note: "This chip's unique id. The app uses it to tell HomePods apart and to key saved tickets and health records. Don't post it in public."))
        }
        if let ibfl = ib.ibfl {
            let v = String(format: "%02X", ibfl)
            var note = "Boot flags. Measured on this board: 1C in SecureROM DFU, 1D once a boot loader is running its own DFU or recovery."
            if ibfl == 0x1D && stage == .secureROM {
                note += " Reading 1D while SRTG is present is unexpected — write down what you did to get here."
            }
            rows.append(DiagRow(id: "dfu.ibfl", label: "Boot flags (IBFL)", value: v, verdict: .info, note: note))
        }
        if let scep = ib.scep {
            rows.append(DiagRow(id: "dfu.scep", label: "Security epoch (SCEP)", value: String(format: "%02X", scep),
                                verdict: .info, note: "The chip's security epoch. Firmware signed for an older epoch is refused. Every HomePod we have measured reads 01."))
        }
        if let sdom = ib.sdom {
            rows.append(DiagRow(id: "dfu.sdom", label: "Security domain (SDOM)", value: String(format: "%02X", sdom),
                                verdict: .info, note: "The security domain the ticket must be issued for. On this board only a loaded boot loader's DFU prints it, which is a second way to tell that stage from the boot ROM."))
        }
        if let srnm = ib.srnm, !srnm.isEmpty {
            rows.append(DiagRow(id: "dfu.srnm", label: "Serial number (SRNM)", value: srnm, verdict: .info,
                                note: "The unit's serial as the boot loader reads it out of SysCfg. Blank or missing after a NAND swap until SysCfg is restored."))
        }
        if let nonce = ib.fields["NONC"] {
            rows.append(DiagRow(id: "dfu.nonc", label: "Boot nonce (NONC)", value: nonce, verdict: .info,
                                note: "The nonce a fresh signing ticket has to be issued against. It changes on every reset of this stage."))
        }

        self.rows = rows
        self.warnings = warnings

        // --- Headline -------------------------------------------------------------
        switch stage {
        case .unknown:
            headline = "No DFU banner read yet."
        case .loadedBootLoader:
            headline = "A boot loader is answering this DFU, not the chip's boot ROM."
        case .secureROM:
            var parts = ["Talking to the A8 boot ROM"]
            if let board, board.isRetailHomePod { parts.append("production HomePod board") }
            else if let board { parts.append(board.label) }
            if let mode = productionMode {
                parts.append(mode.isRetail ? "retail security (CPFM 03)"
                             : mode.isSoftDemoted ? "SOFT-DEMOTED (CPFM 02) — do not decrypt"
                             : "CPFM \(String(format: "%02X", mode.raw))")
            }
            if ib.isPwned { parts.append("already unlocked by checkm8") }
            headline = parts.joined(separator: ", ") + "."
        }
    }

    /// Nothing on the banner is out of the ordinary for a retail HomePod.
    public var isOrdinaryRetailPod: Bool { warnings.isEmpty && stage == .secureROM }

    /// Plain text for a support paste / the log. The ECID is shortened —
    /// `SupportReport.redact` does the same for log lines.
    public var supportText: String {
        var out = ["DFU banner: \(headline)"]
        for row in rows {
            let value = row.id == "dfu.ecid" ? "…" + String(row.value.suffix(6)) : row.value
            out.append("  \(row.label): \(value)")
        }
        for w in warnings { out.append("  ! \(w)") }
        return out.joined(separator: "\n")
    }
}
