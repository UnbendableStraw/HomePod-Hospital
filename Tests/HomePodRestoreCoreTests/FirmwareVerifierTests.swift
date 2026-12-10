import XCTest
@testable import HomePodRestoreCore

final class FirmwareVerifierTests: XCTestCase {
    /// An IM4P like the ones in `Firmware/dfu/`.
    private func im4p(_ fourcc: String, _ fill: UInt8, size: Int = 2048) -> Data {
        Data(DERWriter.sequence(DERWriter.ia5("IM4P") + DERWriter.ia5(fourcc) + DERWriter.ia5("iBoot-11881.80.57")
                                + DERWriter.octet(Data(repeating: fill, count: size))))
    }

    /// A BuildManifest.plist shaped like Apple's: one b238aap identity, every
    /// object with a Path and a Digest, and an `Img4PayloadType` where Apple
    /// puts one (every Restore… object).
    private func manifest(_ objects: [(key: String, path: String, digest: Data)],
                          payloadTypes: [String: String] = [:],
                          version: String = "18.3", build: String = "22K557",
                          identities: [[String: Any]]? = nil) -> Data {
        var entries: [String: Any] = [:]
        for object in objects {
            var info: [String: Any] = ["Path": object.path]
            if let type = payloadTypes[object.key] { info["Img4PayloadType"] = type }
            entries[object.key] = ["Info": info, "Digest": object.digest, "Trusted": true] as [String: Any]
        }
        let plist: [String: Any] = [
            "ProductVersion": version,
            "ProductBuildVersion": build,
            "SupportedProductTypes": ["AudioAccessory1,1"],
            "BuildIdentities": identities ?? [[
                "ApBoardID": "0x38",
                "ApChipID": "0x7000",
                "Info": ["Variant": "Customer Erase Install (IPSW)", "DeviceClass": "b238aap",
                         "RestoreBehavior": "Erase"],
                "Manifest": entries,
            ]],
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }

    private func identity(_ objects: [(key: String, path: String, digest: Data)],
                          payloadTypes: [String: String] = [:]) throws -> BuildManifestIdentity {
        try BuildManifestReader.homePodIdentity(manifest(objects, payloadTypes: payloadTypes))
    }

    /// The same IM4P with its four-character payload type rewritten — what a
    /// restore sends for a Restore… object, and what the manifest's Digest for
    /// one is taken over.
    private func sentAs(_ type: String, _ bytes: Data) -> Data {
        guard let digest = IM4P.digest(in: bytes, payloadType: type) else {
            XCTFail("couldn't rewrap as \(type)"); return Data()
        }
        return digest
    }

    func testReadingABuildManifest() throws {
        let bss = im4p("ibss", 0x11)
        let data = manifest([("iBSS", "Firmware/dfu/iBSS.b238a.RELEASE.im4p", FirmwareHash.sha1(bss))])
        let identity = try BuildManifestReader.homePodIdentity(data)
        XCTAssertEqual(identity.deviceClass, "b238aap")
        XCTAssertEqual(identity.boardID, 0x38)
        XCTAssertEqual(identity.chipID, 0x7000)
        XCTAssertEqual(identity.variant, "Customer Erase Install (IPSW)")
        XCTAssertEqual(identity.object("iBSS")?.path, "Firmware/dfu/iBSS.b238a.RELEASE.im4p")
        XCTAssertEqual(identity.object("iBSS")?.trusted, true)
        XCTAssertEqual(identity.object("iBSS")?.digest, FirmwareHash.sha1(bss))
        XCTAssertNil(identity.object("iBEC"))
        XCTAssertEqual(BuildManifestReader.version(data).build, "22K557")
        XCTAssertThrowsError(try BuildManifestReader.homePodIdentity(Data("nope".utf8)))
    }

    func testAppleSOwnObjectVerifies() throws {
        let bss = im4p("ibss", 0x11)
        let id = try identity([("iBSS", "Firmware/dfu/iBSS.b238a.RELEASE.im4p", FirmwareHash.sha1(bss))])
        let check = FirmwareVerifier.check(bytes: bss, key: "iBSS", in: id)
        XCTAssertEqual(check.result, .verified)
        XCTAssertEqual(check.expected, check.actual)
        XCTAssertNoThrow(try FirmwareVerifier.require(bytes: bss, key: "iBSS", in: id, source: "a test"))
    }

    /// The case this whole thing exists for: a boot loader that has been
    /// patched. It is still a valid IM4P and still the right size, and only
    /// the digest gives it away.
    func testAPatchedBootLoaderIsRefused() throws {
        let stock = im4p("ibss", 0x11)
        var patched = stock
        patched[patched.count - 1] ^= 0x01
        XCTAssertEqual(patched.count, stock.count)
        let id = try identity([("iBSS", "Firmware/dfu/iBSS.b238a.RELEASE.im4p", FirmwareHash.sha1(stock))])
        // iBSS is one of the objects a local build replaces, so on its own it
        // reads as "patched"; either way it is never "verified" and never sent.
        let check = FirmwareVerifier.check(bytes: patched, key: "iBSS", in: id)
        XCTAssertNotEqual(check.result, .verified)
        XCTAssertEqual(check.expected, FirmwareHash.hex(FirmwareHash.sha1(stock)))
        XCTAssertEqual(check.actual, FirmwareHash.hex(FirmwareHash.sha1(patched)))

        XCTAssertThrowsError(try FirmwareVerifier.require(bytes: patched, key: "iBSS", in: id, source: "Apple's download")) { error in
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            XCTAssertTrue(message.contains("iBSS"), message)
            XCTAssertTrue(message.contains(FirmwareHash.hex(FirmwareHash.sha1(stock))), "names the expected digest")
            XCTAssertTrue(message.contains(FirmwareHash.hex(FirmwareHash.sha1(patched))), "names the one it found")
            XCTAssertTrue(message.contains("not the file Apple signed"), message)
        }
    }

    /// An object Apple ships and nothing patches: a mismatch there is tampering.
    func testAChangedDeviceTreeIsAMismatch() throws {
        let tree = im4p("dtre", 0x22)
        var changed = tree
        changed[10] ^= 0xFF
        let id = try identity([("DeviceTree", "Firmware/all_flash/DeviceTree.b238aap.im4p", FirmwareHash.sha1(tree))])
        XCTAssertEqual(FirmwareVerifier.check(bytes: changed, key: "DeviceTree", in: id).result, .mismatch)
    }

    /// Apple's manifests list `Firmware/all_flash/DeviceTree.b238aap.im4p`
    /// twice — as DeviceTree and as RestoreDeviceTree — with two different
    /// digests, and an archive only holds one of the two files. That is not a
    /// mismatch and must not be reported as one.
    func testTwoObjectsSharingOnePath() throws {
        let tree = im4p("dtre", 0x22)
        let path = "Firmware/all_flash/DeviceTree.b238aap.im4p"
        let id = try identity([("DeviceTree", path, FirmwareHash.sha1(tree)),
                               ("RestoreDeviceTree", path, Data(repeating: 0x99, count: 20))])
        XCTAssertEqual(FirmwareVerifier.check(bytes: tree, key: "DeviceTree", in: id).result, .verified)
        XCTAssertEqual(FirmwareVerifier.check(bytes: tree, key: "RestoreDeviceTree", in: id).result, .sharedPath)
    }

    func testNoDigestIsNeverTrusted() throws {
        let data = manifest([])
        let id = try BuildManifestReader.homePodIdentity(data)
        let check = FirmwareVerifier.check(bytes: im4p("ibss", 1), key: "iBSS", in: id)
        XCTAssertEqual(check.result, .noDigest)
        XCTAssertThrowsError(try FirmwareVerifier.require(bytes: im4p("ibss", 1), key: "iBSS", in: id, source: "a test"))
    }

    // MARK: Restore… objects, whose digest is over a rewritten payload type

    /// The bug that stopped a 13.4.8 (17M61) restore in November 2026.
    ///
    /// An archive holds ONE trust cache for the restore ramdisk, wrapped as
    /// "trst". The restore sends it as "rtsc", and Apple's manifest Digest for
    /// RestoreTrustCache is over the IM4P with those four bytes rewritten — so
    /// it never equals the SHA-1 of the file as stored, and the verifier used
    /// to call Apple's own file tampered and refuse to restore. Measured on
    /// Apple's own 17M61 OTA: the file is SHA-1 5c61f420…, rewrapped as "rtsc"
    /// it is 4c85532a…, and 4c85532a… is what the manifest holds.
    func testRestoreTrustCacheIsMeasuredAsItIsSent() throws {
        let cache = im4p("trst", 0x44, size: 3544)
        let path = "Firmware/038-50764-064.dmg.trustcache"
        let asStored = FirmwareHash.sha1(cache)
        let asSent = sentAs("rtsc", cache)
        XCTAssertNotEqual(asStored, asSent, "rewriting the payload type has to change the digest")

        let id = try identity([("RestoreTrustCache", path, asSent)],
                              payloadTypes: ["RestoreTrustCache": "rtsc"])
        XCTAssertEqual(id.object("RestoreTrustCache")?.payloadType, "rtsc")
        let check = FirmwareVerifier.check(bytes: cache, key: "RestoreTrustCache", in: id)
        XCTAssertEqual(check.result, .verified, "Apple's own trust cache must verify")
        XCTAssertNoThrow(try FirmwareVerifier.require(bytes: cache, key: "RestoreTrustCache", in: id,
                                                      source: "a test"))
        XCTAssertEqual(check.payloadType, "rtsc", "the report says which type it was measured as")
    }

    /// RestoreDeviceTree, RestoreSEP and RestoreKernelCache work the same way,
    /// and so does StaticTrustCache — whose Img4PayloadType is the type the
    /// file already carries, so it is measured as stored.
    func testEveryRestoreObjectIsMeasuredAsItIsSent() throws {
        for (key, type, stored) in [("RestoreDeviceTree", "rdtr", "dtre"),
                                    ("RestoreSEP", "rsep", "sepi"),
                                    ("RestoreKernelCache", "rkrn", "krnl")] {
            let bytes = im4p(stored, 0x55)
            let id = try identity([(key, "Firmware/all_flash/\(stored).im4p", sentAs(type, bytes))],
                                  payloadTypes: [key: type])
            XCTAssertEqual(FirmwareVerifier.check(bytes: bytes, key: key, in: id).result, .verified, key)
        }
        let cache = im4p("trst", 0x66)
        let id = try identity([("StaticTrustCache", "Firmware/038-50758-064.dmg.trustcache",
                                FirmwareHash.sha1(cache))],
                              payloadTypes: ["StaticTrustCache": "trst"])
        let check = FirmwareVerifier.check(bytes: cache, key: "StaticTrustCache", in: id)
        XCTAssertEqual(check.result, .verified)
        XCTAssertNil(check.payloadType, "the file already carries this type, so there is nothing to explain")
    }

    /// The point of the whole file: a trust cache that is NOT Apple's is still
    /// refused, and the refusal says what it was measured as and against which
    /// identity.
    func testATamperedRestoreTrustCacheIsStillRefused() throws {
        let cache = im4p("trst", 0x44, size: 3544)
        var changed = cache
        changed[changed.count - 1] ^= 0x01
        let path = "Firmware/038-50764-064.dmg.trustcache"
        let id = try identity([("RestoreTrustCache", path, sentAs("rtsc", cache))],
                              payloadTypes: ["RestoreTrustCache": "rtsc"])
        let check = FirmwareVerifier.check(bytes: changed, key: "RestoreTrustCache", in: id)
        XCTAssertEqual(check.result, .mismatch)
        XCTAssertEqual(check.actual, FirmwareHash.hex(sentAs("rtsc", changed)),
                       "the number reported is the one that was compared")
        XCTAssertThrowsError(try FirmwareVerifier.require(bytes: changed, key: "RestoreTrustCache", in: id,
                                                          source: "a test")) { error in
            let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            XCTAssertTrue(message.contains("rtsc"), message)
            XCTAssertTrue(message.contains("Customer Erase Install (IPSW)"), message)
            XCTAssertTrue(message.contains("b238aap"), message)
        }
    }

    // MARK: Which identity was used

    /// A manifest with an Erase identity and an Update one: the restore uses
    /// the Erase one, and the choice has to be reportable, because each
    /// identity has its own Digest for every object.
    func testIdentityChoiceNamesWhatItPickedAndWhatElseThereWas() throws {
        let tree = im4p("dtre", 0x22)
        let path = "Firmware/all_flash/DeviceTree.b238aap.im4p"
        let entries: [String: Any] = [
            "DeviceTree": ["Info": ["Path": path], "Digest": FirmwareHash.sha1(tree), "Trusted": true] as [String: Any],
        ]
        let update: [String: Any] = [
            "ApBoardID": "0x38", "ApChipID": "0x7000",
            "Info": ["Variant": "Customer Software Update", "DeviceClass": "b238aap", "RestoreBehavior": "Update"],
            "Manifest": entries,
        ]
        let erase: [String: Any] = [
            "ApBoardID": "0x38", "ApChipID": "0x7000",
            "Info": ["Variant": "Customer Erase Install (IPSW)", "DeviceClass": "b238aap",
                     "RestoreBehavior": "Erase"],
            "Manifest": entries,
        ]
        let data = manifest([], identities: [update, erase])
        let choice = try BuildManifestReader.homePodIdentityChoice(data)
        XCTAssertEqual(choice.index, 1, "the Erase identity, not identity[0]")
        XCTAssertEqual(choice.chosen.variant, "Customer Erase Install (IPSW)")
        XCTAssertEqual(choice.chosen.restoreBehavior, "Erase")
        XCTAssertEqual(choice.all.count, 2)
        XCTAssertTrue(choice.note.contains("BuildIdentity [1] of 2"), choice.note)
        XCTAssertTrue(choice.note.contains("Customer Software Update"), "it lists the candidates: " + choice.note)

        // And the verdict carries that note, so the Firmware page can say it.
        let report = FirmwareVerifier.verification(version: "13.4.8", build: "17M61", checks: [
            check("RestoreTrustCache", .mismatch), check("LLB", .verified),
        ], identity: choice)
        XCTAssertEqual(report.identity, choice.chosen.label)
        XCTAssertEqual(report.identityCandidates?.count, 2)
        XCTAssertTrue(report.summary.contains("BuildIdentity [1] of 2"), report.summary)
        // Still recognised by the error catalogue after the extra sentence.
        XCTAssertEqual(ErrorCatalog.matches(in: report.summary).first?.id, "fw.digest")
    }

    // MARK: Verdicts

    private func check(_ key: String, _ result: FirmwareObjectResult) -> FirmwareObjectCheck {
        FirmwareObjectCheck(key: key, path: "Firmware/\(key)", expected: "aa", actual: "bb", result: result)
    }

    func testVerdicts() {
        let stock = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            check("iBSS", .verified), check("iBEC", .verified), check("LLB", .verified), check("iBoot", .verified),
        ])
        XCTAssertEqual(stock.verdict, .stock)
        XCTAssertTrue(stock.verdict.isSafeToSend)
        XCTAssertEqual(stock.verifiedKeys, ["LLB", "iBEC", "iBSS", "iBoot"])

        // What a makeipsw.sh build looks like: its boot loaders, root
        // filesystem and restore ramdisk are replaced on purpose.
        let custom = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            check("DeviceTree", .verified), check("LLB", .verified), check("iBoot", .verified),
            check("SEP", .verified), check("iBSS", .patched), check("iBEC", .patched),
            check("RestoreRamDisk", .patched), check("RestoreDeviceTree", .sharedPath),
        ])
        XCTAssertEqual(custom.verdict, .customBuild)
        XCTAssertTrue(custom.verdict.isSafeToSend)
        XCTAssertEqual(custom.patchedKeys, ["RestoreRamDisk", "iBEC", "iBSS"])
        XCTAssertTrue(custom.summary.contains("iBSS"))

        let tampered = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            check("iBSS", .verified), check("iBEC", .verified), check("LLB", .verified),
            check("DeviceTree", .mismatch),
        ])
        XCTAssertEqual(tampered.verdict, .tampered)
        XCTAssertFalse(tampered.verdict.isSafeToSend)
        XCTAssertEqual(tampered.mismatchedKeys, ["DeviceTree"])
        XCTAssertTrue(tampered.summary.contains("doesn't match Apple's build manifest")
                        || tampered.summary.contains("Doesn't match Apple's build manifest"))
        // The refusal has to be recognised by the error catalogue, so the user
        // gets the plain-English explanation instead of a digest dump.
        XCTAssertEqual(ErrorCatalog.matches(in: tampered.summary).first?.id, "fw.digest")

        let thin = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            check("iBSS", .missing), check("iBEC", .tooLarge),
        ])
        XCTAssertEqual(thin.verdict, .unknown)
    }

    /// The 13.4.8 donor trap (R "03:50"): Apple's own Apple TV HD file, every
    /// digest matching, is still not HomePod firmware. The identity's board
    /// decides, and so do the product types on their own.
    func testAppleSOwnFileForAnotherBoardIsTheWrongDevice() throws {
        let tree = im4p("dtre", 0x22)
        let path = "Firmware/all_flash/DeviceTree.j42dap.im4p"
        let atv: [String: Any] = [
            "ApBoardID": "0x34", "ApChipID": "0x7000",
            "Info": ["Variant": "Customer Erase Install (IPSW)", "DeviceClass": "j42dap", "RestoreBehavior": "Erase"],
            "Manifest": ["DeviceTree": ["Info": ["Path": path], "Digest": FirmwareHash.sha1(tree), "Trusted": true] as [String: Any]],
        ]
        let data = manifest([], identities: [atv])
        let choice = try BuildManifestReader.homePodIdentityChoice(data)
        XCTAssertEqual(choice.chosen.deviceClass, "j42dap", "falls back to the first identity, which is the trap")
        let report = FirmwareVerifier.verification(version: "13.4.8", build: "17M61", checks: [
            check("DeviceTree", .verified), check("LLB", .verified), check("iBoot", .verified), check("iBSS", .verified),
        ], identity: choice, supportedProductTypes: ["AppleTV5,3"])
        XCTAssertEqual(report.verdict, .wrongDevice)
        XCTAssertFalse(report.verdict.isSafeToSend)
        XCTAssertEqual(report.deviceClass, "j42dap")
        XCTAssertTrue(report.summary.contains("Apple TV HD"), report.summary)
        XCTAssertTrue(report.summary.contains("not HomePod firmware"), report.summary)

        // Product types alone, with no identity to go on, are enough too.
        let byTypes = FirmwareVerifier.verification(version: "13.4.8", build: "17M61", checks: [
            check("DeviceTree", .verified), check("LLB", .verified), check("iBoot", .verified),
        ], supportedProductTypes: ["AppleTV5,3"])
        XCTAssertEqual(byTypes.verdict, .wrongDevice)
        // And the HomePod's own manifest is unaffected.
        let pod = FirmwareVerifier.verification(version: "13.4.8", build: "17M61", checks: [
            check("DeviceTree", .verified), check("LLB", .verified), check("iBoot", .verified),
        ], supportedProductTypes: ["AudioAccessory1,1"])
        XCTAssertEqual(pod.verdict, .stock)
    }

    func testTheObjectsWeCheckAreTheOnesThatReachThePod() {
        // The root filesystem is deliberately not in the list (gigabytes, and
        // it carries its own root hash), but everything sent over DFU is.
        XCTAssertFalse(FirmwareVerifier.bootObjects.contains("OS"))
        for key in ["iBSS", "iBEC", "DeviceTree", "KernelCache", "RestoreRamDisk", "RestoreTrustCache"] {
            XCTAssertTrue(FirmwareVerifier.bootObjects.contains(key), key)
        }
    }
}
