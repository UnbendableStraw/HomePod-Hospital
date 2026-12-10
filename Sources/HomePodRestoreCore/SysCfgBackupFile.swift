import Foundation

// MARK: - What a SysCfg backup file on disk actually is
//
// SysCfg lives in the NAND controller's own `nand_syscfg` area (asp0n9), not
// on any /dev/diskN. The element there is 0x24000 bytes and the "SCfg"
// container the app reads through ioreg is the 128 KiB (0x20000) at offset
// 0x4000 of it (research log, 2026-11-24 "Also worth keeping"; R55.4). So the
// 131,072-byte syscfg.bin files the app has been saving are the container
// only: the element's first 0x4000 bytes are not in them, and a restore from
// one is not a complete element restore. There is no ramdisk route to those
// first 0x4000 bytes today.
//
// R55.4 found something worse on the bench: the file the safety rule pointed
// at as "the SysCfg baseline" was ZERO bytes, and had been taken for a backup.
// A 0-byte file must never pass as one. These checks are what the SysCfg
// sheet and the "Restore SysCfg…" pickers should run before trusting a file.

public enum SysCfgBackupFile {
    /// The "SCfg" container: what `SysCfgTransport.readRawBlob()` returns.
    public static let containerLength = 131_072
    /// The whole `nand_syscfg` element.
    public static let elementLength = 0x24000
    /// Where the container sits inside the element.
    public static let containerOffsetInElement = 0x4000

    public enum Verdict: Sendable, Equatable {
        /// 0 bytes. The zero-byte "baseline" trap (R55.4) — not a backup at all.
        case empty
        /// 131,072 bytes that parse as a SysCfg container. A restore from it
        /// rewrites the container only; see `restoreCaveat`.
        case container
        /// 0x24000 bytes whose container at 0x4000 parses: the whole element.
        case fullElement
        /// Some other size, or the right size but no SysCfg signature in it.
        case unknown(Int)

        /// Whether there is anything here a restore could use at all.
        public var isUsable: Bool {
            switch self {
            case .container, .fullElement: return true
            case .empty, .unknown: return false
            }
        }

        /// One line for a sheet or a log.
        public var summary: String {
            switch self {
            case .empty:
                return "This file is empty (0 bytes). It is not a SysCfg backup — a 0-byte file was once mistaken for one on the bench, and it would write nothing."
            case .container:
                return "SysCfg container, 128 KiB (131,072 bytes). " + SysCfgBackupFile.restoreCaveat
            case .fullElement:
                return "Whole nand_syscfg element, 0x24000 bytes, with the SysCfg container at 0x4000."
            case .unknown(let size):
                if size == SysCfgBackupFile.containerLength || size == SysCfgBackupFile.elementLength {
                    return "This file is \(size) bytes but has no SysCfg signature where one should be — not a SysCfg backup."
                }
                return "This file is \(size) bytes, which is neither a SysCfg container (131,072) nor a whole element (0x24000 = 147,456)."
            }
        }
    }

    /// The sentence to show before restoring from a 128 KiB file.
    public static let restoreCaveat =
        "A 128 KiB file is the SysCfg container only. The nand_syscfg element it lives in is 0x24000 bytes "
        + "and the container sits at offset 0x4000 of it, so the element's first 0x4000 bytes are not in this "
        + "file and a restore from it is not a complete element restore."

    /// What the bytes of a backup file are. Size first, then whether the
    /// SysCfg signature is where it should be for that size — never the
    /// other way round, so that 0 bytes can never look like a backup.
    public static func inspect(_ data: Data) -> Verdict {
        switch data.count {
        case 0:
            return .empty
        case containerLength:
            return SysCfgParser.parse(data).looksValid ? .container : .unknown(data.count)
        case elementLength:
            let container = data.subdata(in: containerOffsetInElement..<(containerOffsetInElement + containerLength))
            return SysCfgParser.parse(container).looksValid ? .fullElement : .unknown(data.count)
        default:
            return .unknown(data.count)
        }
    }

    public static func inspect(at url: URL) -> Verdict {
        guard let data = try? Data(contentsOf: url) else { return .empty }
        return inspect(data)
    }

    /// The 128 KiB container out of either usable shape — what the existing
    /// restore path writes. nil for anything that isn't usable.
    public static func container(in data: Data) -> Data? {
        switch inspect(data) {
        case .container: return data
        case .fullElement: return data.subdata(in: containerOffsetInElement..<(containerOffsetInElement + containerLength))
        case .empty, .unknown: return nil
        }
    }
}
