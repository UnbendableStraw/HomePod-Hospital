import XCTest
@testable import HomePodRestoreCore

/// Synthetic firmware objects and manifests for the provenance, donor-guard
/// and 13.4.8-builder tests. Nothing here is Apple's: the payloads are made
/// up, the digests are computed over them, and the only real strings are the
/// two boot-loader banners the check looks for.
enum FirmwareFixture {
    /// What Apple's iBoot prints, and what a ra1nsn0w patch overwrites it
    /// with (same length, in place).
    static let appleBanner = "Entering recovery mode, starting command prompt"
    static let ra1nsn0wBanner = "Entering ra1nsn0w mode, starting command prompt"

    /// A boot-loader payload: filler with the recovery banner in the middle.
    static func payload(fill: UInt8, size: Int = 4096, banner: String = appleBanner) -> Data {
        var data = Data(repeating: fill, count: size)
        let text = Data(banner.utf8)
        data.replaceSubrange(1000..<(1000 + text.count), with: text)
        return data
    }

    /// `IM4P { "IM4P", fourcc, description, payload }`, like a loose .im4p.
    static func im4p(_ fourcc: String, payload: Data, description: String = "iBoot-5540.140.12") -> Data {
        Data(DERWriter.sequence(DERWriter.ia5("IM4P") + DERWriter.ia5(fourcc) + DERWriter.ia5(description)
                                + DERWriter.octet(payload)))
    }

    /// The same IM4P with its four-character type rewritten — how Apple's
    /// iBSS relates to its LLB (`illb` -> `ibss`) and iBEC to iBoot.
    static func retyped(_ bytes: Data, as fourcc: String) -> Data {
        var out = bytes
        let range = IM4P.fourCCRange(in: bytes)!
        out.replaceSubrange(range, with: Data(fourcc.utf8))
        return out
    }

    /// The four stages of one build, genuine: iBSS is LLB retyped, iBEC is
    /// iBoot retyped.
    struct Stages {
        var llb: Data
        var iboot: Data
        var ibss: Data
        var ibec: Data
        /// Not a boot loader; here so the gate has a third Apple object to
        /// verify, as a real archive always has (DeviceTree, SEP, kernel…).
        var deviceTree: Data

        static func genuine(fill: UInt8 = 0x5A) -> Stages {
            let llb = im4p("illb", payload: payload(fill: fill))
            let iboot = im4p("ibot", payload: payload(fill: fill &+ 1))
            let tree = im4p("dtre", payload: Data(repeating: fill &+ 2, count: 512), description: "DeviceTree")
            return Stages(llb: llb, iboot: iboot, ibss: retyped(llb, as: "ibss"), ibec: retyped(iboot, as: "ibec"),
                          deviceTree: tree)
        }

        /// Apple's manifest entries for these: every Digest is Apple's own.
        var objects: [(key: String, path: String, digest: Data)] {
            [("LLB", "Firmware/all_flash/LLB.b238a.RELEASE.im4p", FirmwareHash.sha1(llb)),
             ("iBoot", "Firmware/all_flash/iBoot.b238a.RELEASE.im4p", FirmwareHash.sha1(iboot)),
             ("iBSS", "Firmware/dfu/iBSS.b238a.RELEASE.im4p", FirmwareHash.sha1(ibss)),
             ("iBEC", "Firmware/dfu/iBEC.b238a.RELEASE.im4p", FirmwareHash.sha1(ibec)),
             ("DeviceTree", "Firmware/all_flash/DeviceTree.b238aap.im4p", FirmwareHash.sha1(deviceTree))]
        }

        var files: [String: Data] {
            ["Firmware/all_flash/LLB.b238a.RELEASE.im4p": llb,
             "Firmware/all_flash/iBoot.b238a.RELEASE.im4p": iboot,
             "Firmware/dfu/iBSS.b238a.RELEASE.im4p": ibss,
             "Firmware/dfu/iBEC.b238a.RELEASE.im4p": ibec,
             "Firmware/all_flash/DeviceTree.b238aap.im4p": deviceTree]
        }
    }

    /// A ra1nsn0w-patched copy of a DFU stage: the banner swapped in place,
    /// then re-packed unencrypted (what `img4tool -e -p` does).
    static func ra1nsn0wPatched(_ bytes: Data) -> Data {
        var out = bytes
        let from = Data(appleBanner.utf8), to = Data(ra1nsn0wBanner.utf8)
        let range = out.range(of: from)!
        out.replaceSubrange(range, with: to)
        return out
    }

    /// One flipped byte deep in the payload: not Apple's, no banner.
    static func silentlyPatched(_ bytes: Data) -> Data {
        var out = bytes
        out[out.count - 7] ^= 0x01
        return out
    }

    /// A BuildManifest.plist shaped like Apple's.
    static func manifest(_ objects: [(key: String, path: String, digest: Data)],
                         deviceClass: String = "b238aap", productTypes: [String] = ["AudioAccessory1,1"],
                         boardID: String = "0x38", chipID: String = "0x7000",
                         version: String = "13.4.8", build: String = "17M61",
                         variant: String = "Customer Erase Install (IPSW)",
                         ramdiskPath: String? = "038-50764-064.dmg",
                         extraIdentities: [[String: Any]] = []) -> Data {
        var entries: [String: Any] = [:]
        for object in objects {
            entries[object.key] = ["Info": ["Path": object.path], "Digest": object.digest, "Trusted": true] as [String: Any]
        }
        if let ramdiskPath {
            entries["RestoreRamDisk"] = ["Info": ["Path": ramdiskPath], "Trusted": true] as [String: Any]
        }
        let identity: [String: Any] = [
            "ApBoardID": boardID, "ApChipID": chipID,
            "Info": ["Variant": variant, "DeviceClass": deviceClass, "RestoreBehavior": "Erase"],
            "Manifest": entries,
        ]
        let plist: [String: Any] = [
            "ProductVersion": version,
            "ProductBuildVersion": build,
            "SupportedProductTypes": productTypes,
            "BuildIdentities": [identity] + extraIdentities,
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }

    /// The Apple TV HD 13.4.8 donor's manifest, as far as the guard reads it.
    static func appleTVDonorManifest(build: String = "17M61", chipID: String = "0x7000",
                                     ramdiskPath: String? = "038-50764-064.dmg") -> Data {
        let stages = Stages.genuine(fill: 0x77)
        return manifest(stages.objects, deviceClass: "j42dap", productTypes: ["AppleTV5,3"],
                        boardID: "0x34", chipID: chipID, version: "13.4.8", build: build,
                        ramdiskPath: ramdiskPath)
    }

    /// Writes a zip (an .ipsw) with these entries, through python so the
    /// archive is one a real tool made rather than our own writer's. Entries
    /// are stored, not deflated: the Core's inflater is Darwin-only.
    static func zip(_ entries: [String: Data], to url: URL) throws {
        let dir = url.deletingLastPathComponent().appendingPathComponent("zip-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var names: [String] = []
        for (name, data) in entries {
            let file = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            names.append(name)
        }
        let list = names.map { "'" + $0 + "'" }.joined(separator: ",")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", "-c", """
        import zipfile
        z = zipfile.ZipFile('\(url.path)', 'w')
        for n in [\(list)]:
            z.write('\(dir.path)/' + n, n, zipfile.ZIP_STORED)
        z.close()
        """]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, out)
    }
}

/// Item 13: the IPSW provenance check. The bench 18.3 and 26.0.1 IPSWs were
/// taken for stock for a day because nothing about them looked patched —
/// only Apple's per-object Digest told. These tests build the same shapes
/// out of synthetic IM4Ps and make sure each one gets the right word.
final class ProvenanceTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("provenance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func identity(_ manifest: Data) throws -> BuildManifestReader.IdentityChoice {
        try BuildManifestReader.homePodIdentityChoice(manifest)
    }

    /// Runs the per-object checks the way `verify(ipsw:)` does, on bytes.
    private func report(files: [String: Data], manifest: Data,
                        now: Date = Date(timeIntervalSince1970: 1_800_000_000)) throws -> FirmwareVerification {
        let choice = try identity(manifest)
        var checks: [FirmwareObjectCheck] = []
        var stages: [String: Data] = [:]
        for key in FirmwareVerifier.bootObjects {
            guard let path = choice.chosen.object(key)?.path, let bytes = files[path] else { continue }
            if FirmwareVerifier.dfuStageObjects.contains(key) { stages[key] = bytes }
            checks.append(FirmwareVerifier.check(bytes: bytes, key: key, in: choice.chosen))
        }
        FirmwareProvenance.annotate(&checks, stages: stages, identity: choice.chosen)
        let (version, build) = BuildManifestReader.version(manifest)
        return FirmwareVerifier.verification(version: version, build: build, checks: checks, now: now,
                                             identity: choice,
                                             supportedProductTypes: BuildManifestReader.supportedProductTypes(manifest))
    }

    // MARK: The four-SHA-1 fact the check rests on

    func testGenuineDFUStagesAreTheFlashStagesRetyped() {
        let stages = FirmwareFixture.Stages.genuine()
        XCTAssertEqual(IM4P.fourCC(in: stages.ibss), "ibss")
        XCTAssertEqual(IM4P.fourCC(in: stages.llb), "illb")
        XCTAssertEqual(FirmwareProvenance.digest(ofTwin: stages.llb, as: "iBSS"), FirmwareHash.sha1(stages.ibss),
                       "LLB with illb->ibss hashes to Apple's iBSS digest")
        XCTAssertEqual(FirmwareProvenance.digest(ofTwin: stages.iboot, as: "iBEC"), FirmwareHash.sha1(stages.ibec))
        XCTAssertEqual(IM4P.digest(in: stages.ibss, payloadType: "illb"), FirmwareHash.sha1(stages.llb),
                       "and back: iBSS retyped illb is LLB")
        XCTAssertNil(FirmwareProvenance.digest(ofTwin: stages.llb, as: "DeviceTree"), "only the four stages have a twin type")
    }

    func testTheBannerIsFoundOnlyInAPatchedStage() {
        let stages = FirmwareFixture.Stages.genuine()
        XCTAssertNil(FirmwareProvenance.patchSignature(in: stages.ibec))
        XCTAssertEqual(FirmwareProvenance.patchSignature(in: FirmwareFixture.ra1nsn0wPatched(stages.ibec)), "ra1nsn0w")
        XCTAssertNil(FirmwareProvenance.patchSignature(in: Data()))
    }

    // MARK: (a) all four match

    func testAllFourMatchingIsStock() throws {
        let stages = FirmwareFixture.Stages.genuine()
        let report = try report(files: stages.files, manifest: FirmwareFixture.manifest(stages.objects))
        XCTAssertEqual(report.verdict, .stock)
        XCTAssertEqual(FirmwareProvenance.assess(report), .stock)
        XCTAssertEqual(report.provenance, "stock")
        XCTAssertEqual(report.deviceClass, "b238aap")
        XCTAssertEqual(report.supportedProductTypes, ["AudioAccessory1,1"])
        XCTAssertTrue(report.summary.contains("Boot loaders: stock"), report.summary)
        for check in report.checks {
            XCTAssertNil(check.patchSignature, check.key)
            XCTAssertNil(check.genuineTwin, check.key)
        }
    }

    // MARK: (b) iBSS/iBEC replaced, LLB/iBoot Apple's

    /// The bench 18.3/26.0.1 shape: the DFU stages fail their digests, print
    /// the ra1nsn0w banner, and the manifest's digest for each is the flash
    /// twin's with the type rewritten — so the manifest is Apple's and the
    /// files are replacements.
    func testRa1nsn0wPatchedDFUStagesAreNamedAsSuch() throws {
        let stages = FirmwareFixture.Stages.genuine()
        var files = stages.files
        files["Firmware/dfu/iBSS.b238a.RELEASE.im4p"] = FirmwareFixture.ra1nsn0wPatched(stages.ibss)
        files["Firmware/dfu/iBEC.b238a.RELEASE.im4p"] = FirmwareFixture.ra1nsn0wPatched(stages.ibec)
        let report = try report(files: files, manifest: FirmwareFixture.manifest(stages.objects))

        // The gate's verdict is unchanged: a custom build, safe to send.
        XCTAssertEqual(report.verdict, .customBuild)
        XCTAssertTrue(report.verdict.isSafeToSend)
        let ibss = try XCTUnwrap(report.check("iBSS"))
        XCTAssertEqual(ibss.result, .patched)
        XCTAssertEqual(ibss.patchSignature, "ra1nsn0w")
        XCTAssertEqual(ibss.genuineTwin, "LLB")
        XCTAssertEqual(try XCTUnwrap(report.check("iBEC")).genuineTwin, "iBoot")
        XCTAssertEqual(try XCTUnwrap(report.check("LLB")).result, .verified)
        XCTAssertEqual(try XCTUnwrap(report.check("iBoot")).result, .verified)

        XCTAssertEqual(FirmwareProvenance.assess(report), .patchedDFUStages)
        XCTAssertEqual(report.provenance, "patched DFU stages (ra1nsn0w)")
        XCTAssertTrue(report.summary.contains("patched DFU stages (ra1nsn0w)"), report.summary)
        XCTAssertTrue(report.summary.contains("Entering ra1nsn0w mode"), report.summary)
        XCTAssertTrue(report.summary.contains("recoverable from LLB"), report.summary)
    }

    /// No banner (an iBSS has no recovery prompt to patch), but the twin
    /// check alone says what it is.
    func testATwinConfirmedReplacementCountsWithoutTheBanner() throws {
        let stages = FirmwareFixture.Stages.genuine()
        var files = stages.files
        files["Firmware/dfu/iBSS.b238a.RELEASE.im4p"] = FirmwareFixture.silentlyPatched(stages.ibss)
        let report = try report(files: files, manifest: FirmwareFixture.manifest(stages.objects))
        let ibss = try XCTUnwrap(report.check("iBSS"))
        XCTAssertNil(ibss.patchSignature)
        XCTAssertEqual(ibss.genuineTwin, "LLB")
        XCTAssertEqual(FirmwareProvenance.assess(report), .patchedDFUStages)
    }

    /// A replacement that no evidence explains — and a manifest whose iBSS
    /// digest is NOT LLB's retyped, so it can't be Apple's — is "modified".
    func testAnUnexplainedReplacementIsModified() throws {
        let stages = FirmwareFixture.Stages.genuine()
        var files = stages.files
        files["Firmware/dfu/iBSS.b238a.RELEASE.im4p"] = FirmwareFixture.silentlyPatched(stages.ibss)
        var objects = stages.objects
        objects[2] = ("iBSS", objects[2].path, Data(repeating: 0xAB, count: 20))
        let report = try report(files: files, manifest: FirmwareFixture.manifest(objects))
        XCTAssertNil(try XCTUnwrap(report.check("iBSS")).genuineTwin)
        XCTAssertEqual(FirmwareProvenance.assess(report), .modified)
        XCTAssertEqual(report.provenance, "modified")
        XCTAssertTrue(report.summary.contains("Boot loaders: modified"), report.summary)
    }

    /// Stock DFU stages over a patched flash stage: not stock, and not the
    /// makeipsw shape either.
    func testAPatchedFlashStageIsModifiedAndTampered() throws {
        let stages = FirmwareFixture.Stages.genuine()
        var files = stages.files
        files["Firmware/all_flash/iBoot.b238a.RELEASE.im4p"] = FirmwareFixture.silentlyPatched(stages.iboot)
        let report = try report(files: files, manifest: FirmwareFixture.manifest(stages.objects))
        XCTAssertEqual(report.verdict, .tampered)
        XCTAssertEqual(FirmwareProvenance.assess(report), .modified)
    }

    // MARK: (c) a j42dap manifest

    func testTheAppleTVDonorIsTheWrongDevice() throws {
        let stages = FirmwareFixture.Stages.genuine(fill: 0x33)
        let manifest = FirmwareFixture.manifest(stages.objects, deviceClass: "j42dap", productTypes: ["AppleTV5,3"],
                                                boardID: "0x34")
        let report = try report(files: stages.files, manifest: manifest)
        // Every digest matches — it is Apple's own file — and it is still refused.
        XCTAssertEqual(report.verifiedKeys.count, 5)
        XCTAssertEqual(report.verdict, .wrongDevice)
        XCTAssertFalse(report.verdict.isSafeToSend)
        XCTAssertEqual(FirmwareProvenance.assess(report), .wrongDevice)
        XCTAssertEqual(report.provenance, "wrong device")
        XCTAssertTrue(report.summary.contains("Apple TV HD (AppleTV5,3, j42dap)"), report.summary)
        XCTAssertTrue(report.summary.contains("not HomePod firmware"), report.summary)
        XCTAssertTrue(report.summary.contains("DONOR"), "says what the file is good for: " + report.summary)
        XCTAssertEqual(report.verdict.label, "Not HomePod firmware")
    }

    // MARK: The whole-archive path

    func testVerifyingAnArchiveAnnotatesTheDFUStages() async throws {
        let stages = FirmwareFixture.Stages.genuine()
        var files = stages.files
        files["Firmware/dfu/iBSS.b238a.RELEASE.im4p"] = FirmwareFixture.ra1nsn0wPatched(stages.ibss)
        files["Firmware/dfu/iBEC.b238a.RELEASE.im4p"] = FirmwareFixture.ra1nsn0wPatched(stages.ibec)
        files["BuildManifest.plist"] = FirmwareFixture.manifest(stages.objects)
        let ipsw = dir.appendingPathComponent("custom.ipsw")
        try FirmwareFixture.zip(files, to: ipsw)

        // Ask for just the DFU stages: the flash stages are checked anyway.
        let report = try await FirmwareVerifier.verify(ipsw: ipsw, objects: ["iBSS", "iBEC", "DeviceTree"])
        XCTAssertEqual(Set(report.checks.map(\.key)), ["iBSS", "iBEC", "DeviceTree", "LLB", "iBoot"])
        XCTAssertEqual(report.verdict, .customBuild)
        XCTAssertEqual(report.provenance, "patched DFU stages (ra1nsn0w)")
        XCTAssertEqual(report.check("iBSS")?.patchSignature, "ra1nsn0w")
        XCTAssertEqual(report.check("iBEC")?.genuineTwin, "iBoot")
        XCTAssertEqual(report.build, "17M61")
    }

    func testVerifyingTheDonorArchiveSaysWrongDevice() async throws {
        let stages = FirmwareFixture.Stages.genuine(fill: 0x11)
        var files = stages.files
        files["BuildManifest.plist"] = FirmwareFixture.appleTVDonorManifest()
        let ipsw = dir.appendingPathComponent("AppleTV5,3_13.4.8_17M61_Restore.ipsw")
        try FirmwareFixture.zip(files, to: ipsw)
        let report = try await FirmwareVerifier.verify(ipsw: ipsw)
        XCTAssertEqual(report.verdict, .wrongDevice)
        XCTAssertEqual(report.provenance, "wrong device")
        XCTAssertEqual(report.deviceClass, "j42dap")
        XCTAssertEqual(report.supportedProductTypes, ["AppleTV5,3"])
    }

    // MARK: Saved reports

    /// Reports are stored as JSON in the app's defaults; one written before
    /// these fields existed must still decode, and one written now must
    /// round-trip.
    func testOlderSavedReportsStillDecode() throws {
        let old = """
        {"version":"18.3","build":"22K557","checkedAt":"2026-11-20T10:00:00Z","verdict":"customBuild",
         "summary":"old","checks":[{"key":"iBSS","path":"Firmware/dfu/iBSS.b238a.RELEASE.im4p",
         "expected":"aa","actual":"bb","result":"patched"}]}
        """
        let decoded = try JSONDecoder.iso.decode(FirmwareVerification.self, from: Data(old.utf8))
        XCTAssertNil(decoded.provenance)
        XCTAssertNil(decoded.deviceClass)
        XCTAssertNil(decoded.checks[0].patchSignature)
        XCTAssertEqual(FirmwareProvenance.assess(decoded), .modified,
                       "an old report has no evidence for its patched iBSS, so it is not called ra1nsn0w")

        let stages = FirmwareFixture.Stages.genuine()
        let fresh = try report(files: stages.files, manifest: FirmwareFixture.manifest(stages.objects))
        let again = try JSONDecoder.iso.decode(FirmwareVerification.self, from: JSONEncoder.iso.encode(fresh))
        XCTAssertEqual(again, fresh)
        XCTAssertEqual(try JSONDecoder().decode(FirmwareVerdict.self, from: Data("\"wrongDevice\"".utf8)), .wrongDevice)
    }

    func testNothingToLookAtIsNotFullyChecked() {
        let thin = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            FirmwareObjectCheck(key: "DeviceTree", path: "x", expected: "aa", actual: "aa", result: .verified),
        ])
        XCTAssertEqual(FirmwareProvenance.assess(thin), .unknown)
        XCTAssertFalse(thin.summary.contains("Boot loaders"), "no sentence when no stage was looked at")
        let partial = FirmwareVerifier.verification(version: "18.3", build: "22K557", checks: [
            FirmwareObjectCheck(key: "iBSS", path: "x", expected: "aa", actual: "aa", result: .verified),
            FirmwareObjectCheck(key: "iBEC", path: "x", expected: "aa", actual: nil, result: .missing),
        ])
        XCTAssertEqual(FirmwareProvenance.assess(partial), .unknown)
        XCTAssertTrue(partial.summary.contains("not fully checked"), partial.summary)
    }
}
