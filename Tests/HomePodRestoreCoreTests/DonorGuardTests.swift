import XCTest
@testable import HomePodRestoreCore

/// Item 4's donor guard. The 13.4.8 recipe borrows the Apple TV HD's restore
/// ramdisk, so `AppleTV5,3_13.4.8_17M61_Restore.ipsw` (j42dap) is RIGHT in
/// the donor slot and WRONG everywhere else — and it is Apple's own file, so
/// no digest will ever say so. Only the manifest's DeviceClass /
/// SupportedProductTypes can (R "03:50", 2026-11-26).
final class DonorGuardTests: XCTestCase {
    private var homePodOTA: Data {
        FirmwareFixture.manifest(FirmwareFixture.Stages.genuine().objects)
    }

    func testReadsWhatAManifestIsFor() throws {
        let donor = try DonorGuard.check(manifest: FirmwareFixture.appleTVDonorManifest())
        XCTAssertEqual(donor.kind, .appleTVDonor)
        XCTAssertTrue(donor.isAppleTVDonor)
        XCTAssertFalse(donor.isHomePod)
        XCTAssertEqual(donor.deviceClasses, ["j42dap"])
        XCTAssertEqual(donor.supportedProductTypes, ["AppleTV5,3"])
        XCTAssertEqual(donor.chipIDs, [0x7000])
        XCTAssertEqual(donor.boardIDs, [0x34])
        XCTAssertTrue(donor.isA8)
        XCTAssertEqual(donor.build, "17M61")
        XCTAssertEqual(donor.eraseRamdiskPath, "038-50764-064.dmg")
        XCTAssertEqual(donor.productName, "Apple TV HD (AppleTV5,3, j42dap) 13.4.8 (17M61)")
        XCTAssertTrue(donor.summary.contains("donor"), donor.summary)

        let pod = try DonorGuard.check(manifest: homePodOTA)
        XCTAssertEqual(pod.kind, .homePod)
        XCTAssertEqual(pod.productName, "HomePod (AudioAccessory1,1, b238aap) 13.4.8 (17M61)")
        XCTAssertTrue(pod.summary.hasPrefix("HomePod firmware"), pod.summary)
    }

    // MARK: Slot 1 — the donor

    func testTheAppleTVHDIsAcceptedAsTheDonor() throws {
        XCTAssertNoThrow(try DonorGuard.requireDonor(manifest: FirmwareFixture.appleTVDonorManifest(), build: "17M61"))
    }

    func testTheHomePodOTAIsRefusedAsTheDonor() {
        XCTAssertThrowsError(try DonorGuard.requireDonor(manifest: homePodOTA, build: "17M61")) { error in
            guard case DonorGuard.Failure.notTheDonor(let found) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(found.contains("HomePod"), found)
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("Apple TV HD (AppleTV5,3, board j42dap)"), text)
        }
    }

    func testADonorOfAnotherBuildIsRefused() {
        XCTAssertThrowsError(try DonorGuard.requireDonor(manifest: FirmwareFixture.appleTVDonorManifest(build: "17L570"),
                                                        build: "17M61")) { error in
            guard case DonorGuard.Failure.donorBuildMismatch(let found, let expected) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(found, "17L570")
            XCTAssertEqual(expected, "17M61")
        }
    }

    /// An Apple TV that is NOT the A8 one (an Apple TV 4K is t8011): its
    /// ramdisk can't run on the pod however the file is named.
    func testADonorForAnotherChipIsRefused() {
        let stages = FirmwareFixture.Stages.genuine(fill: 0x44)
        let atv4k = FirmwareFixture.manifest(stages.objects, deviceClass: "j105aap", productTypes: ["AppleTV6,2"],
                                             boardID: "0x02", chipID: "0x8011")
        XCTAssertThrowsError(try DonorGuard.requireDonor(manifest: atv4k, build: "17M61")) { error in
            guard case DonorGuard.Failure.notTheDonor(let found) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(found.contains("AppleTV6,2"), found)
        }
        // And a file that says j42dap but names another chip.
        let mislabelled = FirmwareFixture.appleTVDonorManifest(chipID: "0x8011")
        XCTAssertThrowsError(try DonorGuard.requireDonor(manifest: mislabelled, build: "17M61")) { error in
            guard case DonorGuard.Failure.donorNotA8(_, let chips) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(chips, [0x8011])
            XCTAssertTrue(((error as? LocalizedError)?.errorDescription ?? "").contains("0x8011"))
        }
    }

    func testADonorWithoutAnEraseRamdiskIsRefused() {
        let noRamdisk = FirmwareFixture.appleTVDonorManifest(ramdiskPath: nil)
        XCTAssertThrowsError(try DonorGuard.requireDonor(manifest: noRamdisk, build: "17M61")) { error in
            guard case DonorGuard.Failure.donorHasNoEraseRamdisk = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: Slot 2 — the OTA

    func testTheHomePodOTAIsAcceptedAndTheDonorIsNot() {
        XCTAssertNoThrow(try DonorGuard.requireOTA(manifest: homePodOTA, build: "17M61"))
        XCTAssertThrowsError(try DonorGuard.requireOTA(manifest: FirmwareFixture.appleTVDonorManifest(), build: "17M61")) { error in
            guard case DonorGuard.Failure.notHomePodOTA(let found) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(found.contains("j42dap"), found)
        }
        let wrongBuild = FirmwareFixture.manifest(FirmwareFixture.Stages.genuine().objects, version: "18.3", build: "22K557")
        XCTAssertThrowsError(try DonorGuard.requireOTA(manifest: wrongBuild, build: "17M61")) { error in
            guard case DonorGuard.Failure.otaBuildMismatch(let found, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(found, "22K557")
        }
    }

    /// Product types alone don't make an OTA buildable: the script reads
    /// `BuildIdentities.0`, so there has to be a b238aap identity.
    func testAnOTAWithoutAB238aapIdentityIsRefused() {
        let odd = FirmwareFixture.manifest(FirmwareFixture.Stages.genuine().objects, deviceClass: "j42dap",
                                           productTypes: ["AudioAccessory1,1"])
        XCTAssertEqual(try DonorGuard.check(manifest: odd).kind, .homePod, "the product type says HomePod…")
        XCTAssertThrowsError(try DonorGuard.requireOTA(manifest: odd, build: "17M61"), "…but the identity doesn't")
    }

    // MARK: Slot 3 — the library

    func testTheDonorUsedAsHomePodFirmwareIsNamedForWhatItIs() {
        XCTAssertNoThrow(try DonorGuard.requireHomePodFirmware(manifest: homePodOTA))
        XCTAssertThrowsError(try DonorGuard.requireHomePodFirmware(manifest: FirmwareFixture.appleTVDonorManifest())) { error in
            let text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertEqual(text, "This is Apple TV HD (AppleTV5,3, j42dap) 13.4.8 (17M61) firmware, not HomePod firmware.")
        }
    }

    func testDescribesBoardsFromTheA8Table() {
        XCTAssertEqual(DonorGuard.describe(deviceClass: "j42dap", productTypes: []), "Apple TV HD (AppleTV5,3, j42dap)")
        XCTAssertEqual(DonorGuard.describe(deviceClass: "B238AAP", productTypes: []), "HomePod (AudioAccessory1,1, b238aap)")
        XCTAssertEqual(DonorGuard.describe(deviceClass: "n61ap", productTypes: []), "iPhone 6 (iPhone7,2, n61ap)")
        XCTAssertEqual(DonorGuard.describe(deviceClass: "j105aap", productTypes: ["AppleTV6,2"]),
                       "a device listed as AppleTV6,2 / j105aap")
        XCTAssertEqual(DonorGuard.describe(deviceClass: "", productTypes: []), "an unknown device")
    }

    func testGarbageIsUnreadableNotMisread() {
        XCTAssertThrowsError(try DonorGuard.check(manifest: Data("not a plist".utf8)))
    }
}
