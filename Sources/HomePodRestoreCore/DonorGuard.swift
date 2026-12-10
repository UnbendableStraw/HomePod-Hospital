import Foundation

// MARK: - Which device a BuildManifest is for
//
// The 13.4.8 (17M61) recipe takes two Apple files: the HomePod's own 13.4.8
// OTA (board b238aap, AudioAccessory1,1) and the Apple TV HD's 13.4.8 IPSW
// (board j42dap, AppleTV5,3), which only lends its restore ramdisk —
// `restored_external` and the `asr` the 2020 restore needs. Both are "13.4.8
// 17M61" and both are Apple's own files, which is the trap: on 2026-11-26
// 03:50 `AppleTV5,3_13.4.8_17M61_Restore.ipsw` was nearly analysed as the
// pod's firmware, and had it been picked as the firmware to restore every
// digest in it would have verified. Only the manifest's `DeviceClass` /
// `SupportedProductTypes` tell the two apart, so that is what this reads —
// once, for three different questions:
//
//   1. the DONOR slot of the recipe: is this the Apple TV HD IPSW, same
//      build, same A8 chip, with an erase-install ramdisk to borrow?
//   2. the OTA slot: is this the HomePod's own OTA, build 17M61?
//   3. the firmware library: is this HomePod firmware at all, or the donor
//      put in the wrong place?
//
// The donor is j42dap and that is EXPECTED there; the same file in the
// library is a refusal. The verdict carries the facts and the slot decides.

/// What a BuildManifest says about the device it was built for.
public struct DonorVerdict: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// A b238aap identity or AudioAccessory1,1 in SupportedProductTypes.
        case homePod
        /// A j42dap identity or AppleTV5,3 in SupportedProductTypes: the
        /// Apple TV HD, the recipe's donor.
        case appleTVDonor
        /// Neither.
        case other
    }

    public let kind: Kind
    public let version: String
    public let build: String
    /// Every identity's `Info -> DeviceClass`, in manifest order, deduplicated.
    public let deviceClasses: [String]
    public let supportedProductTypes: [String]
    /// Every identity's ApChipID. The donor ramdisk runs on the pod's own
    /// A8, so anything but 0x7000 is the wrong donor however it is named.
    public let chipIDs: [UInt32]
    public let boardIDs: [UInt32]
    /// The restore ramdisk the recipe borrows: `Manifest.RestoreRamDisk.Info.Path`
    /// of the "Customer Erase Install (IPSW)" identity, as makeipsw13.sh and
    /// makeipsw.sh both select it.
    public let eraseRamdiskPath: String?

    public var isHomePod: Bool { kind == .homePod }
    public var isAppleTVDonor: Bool { kind == .appleTVDonor }
    /// True when every identity names the A8 (t7000), or none names a chip.
    public var isA8: Bool { chipIDs.allSatisfy { $0 == DonorGuard.a8ChipID } }

    /// "Apple TV HD (AppleTV5,3, j42dap) 13.4.8 (17M61)".
    public var productName: String {
        DonorGuard.describe(deviceClass: deviceClasses.first ?? "", productTypes: supportedProductTypes)
            + " \(version) (\(build))"
    }

    public var summary: String {
        switch kind {
        case .homePod: return "HomePod firmware: \(productName)."
        case .appleTVDonor: return "Apple TV HD firmware (the recipe's donor): \(productName)."
        case .other: return "Firmware for another device: \(productName)."
        }
    }
}

public enum DonorGuard {
    public enum Failure: Error, LocalizedError, Equatable {
        /// Slot 1 (donor): not the Apple TV HD.
        case notTheDonor(found: String)
        case donorBuildMismatch(found: String, expected: String)
        case donorNotA8(found: String, chips: [UInt32])
        case donorHasNoEraseRamdisk(found: String)
        /// Slot 2 (OTA): not the HomePod's own software.
        case notHomePodOTA(found: String)
        case otaBuildMismatch(found: String, expected: String)
        /// Slot 3 (library): the donor, or anything else, used as HomePod firmware.
        case usedAsHomePodFirmware(found: String)

        public var errorDescription: String? {
            switch self {
            case .notTheDonor(let found):
                return "The donor has to be the Apple TV HD (AppleTV5,3, board j42dap) 13.4.8 IPSW — the 2020 recipe borrows its restore ramdisk. This file is \(found)."
            case .donorBuildMismatch(let found, let expected):
                return "The donor is build \(found), but the recipe needs the Apple TV HD IPSW of the same build as the HomePod software (\(expected))."
            case .donorNotA8(let found, let chips):
                let list = chips.map { String(format: "0x%04X", $0) }.joined(separator: ", ")
                return "The donor's restore ramdisk has to run on the HomePod's own A8 (chip 0x7000); this file (\(found)) is built for chip \(list)."
            case .donorHasNoEraseRamdisk(let found):
                return "The donor (\(found)) has no \"Customer Erase Install (IPSW)\" identity, so there is no restore ramdisk to borrow."
            case .notHomePodOTA(let found):
                return "The HomePod software has to be the HomePod's own OTA (AudioAccessory1,1, board b238aap). This file is \(found)."
            case .otaBuildMismatch(let found, let expected):
                return "The HomePod software is build \(found); this recipe is for \(expected)."
            case .usedAsHomePodFirmware(let found):
                return DonorGuard.wrongDeviceSentence(found: found)
            }
        }
    }

    public static let homePodDeviceClass = BuildManifestReader.homePodDeviceClass
    public static let donorDeviceClass = "j42dap"
    public static let donorProductType = HomePodModel.donorIdentifier
    public static let a8ChipID: UInt32 = 0x7000
    /// audioOS 13.4.8 — the build the 2020 recipe, its keys and its asr patch are for.
    public static let build13 = "17M61"

    /// Reads the manifest once and says what it is for. `expectedBoardConfig`
    /// is the HomePod's board config, the one that makes it HomePod firmware.
    public static func check(manifest: Data, expectedBoardConfig: String = homePodDeviceClass) throws -> DonorVerdict {
        let identities = try BuildManifestReader.identities(manifest)
        let (version, build) = BuildManifestReader.version(manifest)
        let types = BuildManifestReader.supportedProductTypes(manifest)
        var classes: [String] = []
        for identity in identities {
            let cls = identity.deviceClass.lowercased()
            if !cls.isEmpty, !classes.contains(cls) { classes.append(cls) }
        }
        let chips = Array(Set(identities.compactMap(\.chipID))).sorted()
        let boards = Array(Set(identities.compactMap(\.boardID))).sorted()
        let ramdisk = IPSWBuilder.donorRamdiskPath(manifest)

        let kind: DonorVerdict.Kind
        if classes.contains(expectedBoardConfig.lowercased()) || types.contains(HomePodModel.identifier) {
            kind = .homePod
        } else if classes.contains(donorDeviceClass) || types.contains(donorProductType) {
            kind = .appleTVDonor
        } else {
            kind = .other
        }
        return DonorVerdict(kind: kind, version: version, build: build, deviceClasses: classes,
                            supportedProductTypes: types, chipIDs: chips, boardIDs: boards,
                            eraseRamdiskPath: ramdisk)
    }

    /// Slot 1: the file in the donor slot has to be the Apple TV HD IPSW of
    /// the same build, for the A8, with an erase-install ramdisk.
    @discardableResult
    public static func requireDonor(manifest: Data, build: String) throws -> DonorVerdict {
        let verdict = try check(manifest: manifest)
        let found = verdict.productName
        guard verdict.isAppleTVDonor else { throw Failure.notTheDonor(found: found) }
        guard verdict.isA8 else { throw Failure.donorNotA8(found: found, chips: verdict.chipIDs) }
        guard verdict.build == build else { throw Failure.donorBuildMismatch(found: verdict.build, expected: build) }
        guard verdict.eraseRamdiskPath != nil else { throw Failure.donorHasNoEraseRamdisk(found: found) }
        return verdict
    }

    /// Slot 2: the file in the OTA slot has to be the HomePod's own software
    /// for `build`, with a b238aap identity (the script reads
    /// `BuildIdentities.0`, so the product types alone are not enough).
    @discardableResult
    public static func requireOTA(manifest: Data, build: String,
                                  expectedBoardConfig: String = homePodDeviceClass) throws -> DonorVerdict {
        let verdict = try check(manifest: manifest, expectedBoardConfig: expectedBoardConfig)
        guard verdict.isHomePod, verdict.deviceClasses.contains(expectedBoardConfig.lowercased()) else {
            throw Failure.notHomePodOTA(found: verdict.productName)
        }
        guard verdict.build == build else { throw Failure.otaBuildMismatch(found: verdict.build, expected: build) }
        return verdict
    }

    /// Slot 3: anything imported as HomePod firmware has to be for the
    /// HomePod. The donor in the wrong place is the case this is for.
    @discardableResult
    public static func requireHomePodFirmware(manifest: Data) throws -> DonorVerdict {
        let verdict = try check(manifest: manifest)
        guard verdict.isHomePod else { throw Failure.usedAsHomePodFirmware(found: verdict.productName) }
        return verdict
    }

    /// "Apple TV HD (AppleTV5,3, j42dap)" — the product behind a board config,
    /// from the A8 board table, with the product types as a fallback.
    public static func describe(deviceClass: String, productTypes: [String]) -> String {
        let cls = deviceClass.lowercased()
        let codename = cls.hasSuffix("ap") ? String(cls.dropLast(2)) : cls
        if let product = A8Board.products.first(where: { $0.codename.lowercased() == codename }) {
            return "\(product.name) (\(product.type), \(cls))"
        }
        var parts: [String] = []
        if !productTypes.isEmpty { parts.append(productTypes.joined(separator: ", ")) }
        if !cls.isEmpty { parts.append(cls) }
        return parts.isEmpty ? "an unknown device" : "a device listed as \(parts.joined(separator: " / "))"
    }

    /// The sentence the Firmware page and the library show for a file that is
    /// Apple's own but not for a HomePod.
    public static func wrongDeviceSentence(found: String) -> String {
        "This is \(found) firmware, not HomePod firmware."
    }

    public static func wrongDeviceSentence(deviceClass: String, productTypes: [String]) -> String {
        wrongDeviceSentence(found: describe(deviceClass: deviceClass, productTypes: productTypes))
    }
}
