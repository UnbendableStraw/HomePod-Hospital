import Foundation

/// What USB mode an Apple device is in, based on its USB product ID (and, for
/// the one product ID two different things share, its USB serial string).
public enum DeviceMode: String, Codable, Sendable {
    case dfu            // 0x1227 — where restores start
    case recovery       // 0x1280–0x1283 — iBoot recovery
    case restore        // restore ramdisk / SSH ramdisk (usbmux)
    /// The pod is fully booted into audioOS and speaking lockdown. It
    /// enumerates as "AudioAccessory" with product ID 0x12AC or 0x12B0 and a
    /// 40-hex UDID as its serial (R46.2, R46.3). This is the mode the Device
    /// Log, NAND health and crash-report pull need.
    case audioOS
    case unknown

    /// The two product IDs a booted 1st-gen HomePod has been seen with
    /// (R46.2: 0x12B0 at first, then 0x12AC after the OS re-enumerates).
    public static let audioOSProductIDs: Set<Int> = [0x12AC, 0x12B0]

    /// From the product ID alone. 0x12B0 is ambiguous on its own — the SSH
    /// ramdisk enumerates with the same ID — so it stays `.restore` here;
    /// `init(productID:serial:)` is the one that can tell the two apart.
    public init(productID: Int) {
        switch productID {
        case 0x1227: self = .dfu
        case 0x1280...0x1283: self = .recovery
        case 0x12AC: self = .audioOS      // only ever seen as the booted OS (R46.2)
        case 0x1200...0x12FF: self = .restore
        default: self = .unknown
        }
    }

    /// From the product ID and the USB serial string. 0x12B0 "AudioAccessory"
    /// is BOTH the SSH ramdisk and the booted OS: the ramdisk's serial is its
    /// build date ("ramdisk tool Aug 14 2022 …"), the OS's is the 40-hex UDID
    /// (research log, "Runner correction" under R10; R46.2/R46.3). So a UDID
    /// serial on any 0x12xx product that is not DFU/recovery means audioOS.
    public init(productID: Int, serial: String) {
        let byID = DeviceMode(productID: productID)
        if byID == .restore, ConnectedDevice.udid(fromUSBSerial: serial) != nil {
            self = .audioOS
        } else {
            self = byID
        }
    }

    public var displayName: String {
        switch self {
        case .dfu: return "DFU mode"
        case .recovery: return "Recovery mode"
        case .restore: return "Restore mode"
        case .audioOS: return "Running audioOS"
        case .unknown: return "Connected"
        }
    }

    /// Booted into the normal OS, so lockdown services (syslog, crash reports,
    /// NANDInfo) are available.
    public var isBootedOS: Bool { self == .audioOS }
}

/// Parsed iBoot USB serial string, e.g.
/// `CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:001A2B3C4D5E6F70 IBFL:1C SRTG:[iBoot-1704.10] PWND:[checkm8]`
public struct IBootSerial: Equatable, Sendable {
    public var cpid: UInt32?
    public var cprv: UInt32?
    /// Chip production/security mode: bit 0 production-fused, bit 1 secure mode.
    /// Read straight out of `[0x2_0E02A000]` bits 0 and 1. See `DFUBannerReport`.
    public var cpfm: UInt32?
    /// Security epoch.
    public var scep: UInt32?
    /// Security domain. Printed first by a loaded boot loader's DFU, absent in
    /// SecureROM DFU on this chip.
    public var sdom: UInt32?
    public var bdid: UInt32?
    public var ecid: UInt64?
    public var ibfl: UInt32?
    public var srtg: String?
    public var srnm: String?
    public var pwnd: String?
    /// Every KEY:VALUE on the banner, keys upper-cased, values exactly as
    /// printed. Anything that needs a field the typed properties above don't
    /// cover reads it from here: the app has ONE banner parser, and it is this
    /// initialiser. Don't add a second one.
    public var fields: [String: String] = [:]
    public var raw: String

    public init(_ raw: String) {
        self.raw = raw
        var fields: [String: String] = [:]
        // Tokens are KEY:VALUE separated by spaces; values in [brackets] may contain spaces.
        let scanner = raw
        var i = scanner.startIndex
        while i < scanner.endIndex {
            while i < scanner.endIndex, scanner[i] == " " { i = scanner.index(after: i) }
            guard i < scanner.endIndex else { break }
            guard let colon = scanner[i...].firstIndex(of: ":") else { break }
            let key = String(scanner[i..<colon]).uppercased()
            var j = scanner.index(after: colon)
            var value = ""
            if j < scanner.endIndex, scanner[j] == "[" {
                let start = scanner.index(after: j)
                if let close = scanner[start...].firstIndex(of: "]") {
                    value = String(scanner[start..<close])
                    j = scanner.index(after: close)
                } else {
                    value = String(scanner[start...]); j = scanner.endIndex
                }
            } else {
                let end = scanner[j...].firstIndex(of: " ") ?? scanner.endIndex
                value = String(scanner[j..<end])
                j = end
            }
            fields[key] = value
            i = j
        }
        self.fields = fields
        func hex32(_ k: String) -> UInt32? { fields[k].flatMap { UInt32($0, radix: 16) } }
        cpid = hex32("CPID")
        cprv = hex32("CPRV")
        cpfm = hex32("CPFM")
        scep = hex32("SCEP")
        sdom = hex32("SDOM")
        bdid = hex32("BDID")
        ibfl = hex32("IBFL")
        ecid = fields["ECID"].flatMap { UInt64($0, radix: 16) }
        srtg = fields["SRTG"]
        srnm = fields["SRNM"]
        pwnd = fields["PWND"]
    }

    public var isPwned: Bool { pwnd != nil }
    /// The chip's own DFU: only the boot ROM puts its name (SRTG) in the string.
    public var isBootROM: Bool { srtg != nil }
    /// CPFM, decoded. nil when the banner hasn't been read yet.
    public var productionMode: ChipProductionMode? { cpfm.map(ChipProductionMode.init) }
    /// Which boot stage answered this banner.
    public var stage: DFUStage { DFUStage(self) }
    /// The banner with its plain-English reading, row by row.
    public var bannerReport: DFUBannerReport { DFUBannerReport(self) }
    /// A8 (t7000) is the 1st-gen HomePod's SoC.
    public var isA8: Bool { cpid == 0x7000 }
    /// Which A8 board this is (nil when it isn't an A8 or the id is unknown).
    public var a8Board: A8Board? { isA8 ? A8Board.identify(bdid) : nil }
    /// A B238a (AudioAccessory1,1) board: production 0x38 or dev-fused 0x39.
    public var isHomePodBoard: Bool { a8Board?.kind == .homePod }
    public var ecidString: String? { ecid.map { String(format: "0x%016llX", $0) } }
}

/// One Apple USB device as seen by the Mac. The app's USB monitor produces these.
public struct ConnectedDevice: Identifiable, Equatable, Sendable {
    /// USB location ID — stable for a given physical port, so a HomePod keeps
    /// the same identity as it moves DFU → recovery → restore mode.
    public var locationID: UInt32
    public var productID: Int
    public var productName: String
    public var serial: String
    /// USB speed: 0 low, 1 full (12 Mbps), 2 high (480 Mbps), 3+ super
    public var speed: Int?

    public var id: UInt32 { locationID }
    /// Serial-aware: 0x12B0 with a UDID serial is the booted OS, 0x12B0 with
    /// the ramdisk's build-date serial is the SSH ramdisk (see `DeviceMode`).
    public var mode: DeviceMode { DeviceMode(productID: productID, serial: serial) }
    public var iboot: IBootSerial? { (mode == .dfu || mode == .recovery) ? IBootSerial(serial) : nil }

    /// The pod's UDID — what lockdown tools (`pymobiledevice3 --udid`,
    /// `idevicesyslog -u`, `idevicecrashreport -u`) want. A booted audioOS
    /// puts it in the USB serial string as 40 hex digits (R46.3). nil in DFU,
    /// recovery and the ramdisk, whose serials are the iBoot banner and the
    /// ramdisk build date.
    public var udid: String? { ConnectedDevice.udid(fromUSBSerial: serial) }

    /// "…c827f9dd1d9e6b" — enough of the UDID to tell two pods apart in a list.
    public var udidShort: String? { udid.map { "…" + String($0.suffix(8)) } }

    /// The SSH ramdisk the app boots announces itself in its USB serial
    /// ("ramdisk tool <build date>"), on the same 0x12B0 product ID as the OS.
    public var isSSHRamdisk: Bool {
        productID == 0x12B0 && serial.lowercased().contains("ramdisk tool")
    }

    /// Recognises a UDID in a USB serial string. On an A8 (1st-gen HomePod) it
    /// is 40 hex digits (R46.3); newer Apple devices use a 25-character
    /// `8hex-16hex` form, accepted too so a stray iPhone on the bench still
    /// gets the right `-u` argument. Anything else (an iBoot banner, a ramdisk
    /// build date, an empty string) is nil.
    public static func udid(fromUSBSerial serial: String) -> String? {
        let s = serial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.count == 40, s.allSatisfy(\.isHexDigit) { return s }
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 2, parts[0].count == 8, parts[1].count == 16,
           parts[0].allSatisfy(\.isHexDigit), parts[1].allSatisfy(\.isHexDigit) {
            return s
        }
        return nil
    }

    /// Whether `identity` names this pod: its UDID (what a booted pod shows on
    /// USB), its ECID (hex, with or without the 0x and leading zeros) or its
    /// device serial (SRNM) from the iBoot banner. The bench rule from R46.3:
    /// a job that acts on a booted pod has to be able to match the UDID,
    /// because the ECID and device serial are not in the booted OS's USB
    /// serial string at all.
    public func matches(identity: String) -> Bool {
        let want = identity.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !want.isEmpty else { return false }
        if let udid, udid.uppercased() == want { return true }
        if let ib = iboot {
            if let srnm = ib.srnm, srnm.uppercased() == want { return true }
            if let ecid = ib.ecid {
                let bare = want.hasPrefix("0X") ? String(want.dropFirst(2)) : want
                if let value = UInt64(bare, radix: 16), value == ecid { return true }
            }
        }
        return serial.uppercased() == want
    }

    /// In DFU, but not the chip's own: a boot loader is running its DFU, either
    /// the one on the pod's flash (after a failed start, or when asked through
    /// the power chip) or one that was just sent over USB. The USB product ID
    /// is the same as real DFU; the serial string has no SRTG field and reads
    /// `SDOM:… IBFL:1D`. gaster (checkm8) only works in the boot ROM and hangs here.
    /// False while the string hasn't been read yet.
    public var isBootLoaderDFU: Bool {
        guard mode == .dfu, let ib = iboot, ib.cpid != nil else { return false }
        return !ib.isBootROM
    }

    public init(locationID: UInt32, productID: Int, productName: String, serial: String, speed: Int?) {
        self.locationID = locationID
        self.productID = productID
        self.productName = productName
        self.serial = serial
        self.speed = speed
    }

    /// A short, human port label like "Port 1-3".
    public var portLabel: String {
        // locationID is 0xBBPPPPPP: bus in the top byte, then one nibble per hub hop.
        let bus = (locationID >> 24) & 0xFF
        var hops: [String] = []
        var rest = locationID & 0x00FF_FFFF
        for _ in 0..<6 {
            let nibble = (rest >> 20) & 0xF
            if nibble == 0 { break }
            hops.append(String(nibble))
            rest = (rest << 4) & 0x00FF_FFFF
        }
        return "USB \(bus)" + (hops.isEmpty ? "" : "-" + hops.joined(separator: "."))
    }

    public var speedDescription: String {
        switch speed {
        case 0: return "Low speed (1.5 Mbps)"
        case 1: return "Full speed (12 Mbps)"
        case 2: return "High speed (480 Mbps)"
        case .some(let s) where s >= 3: return "SuperSpeed"
        default: return "Unknown"
        }
    }
}
