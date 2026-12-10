import XCTest
@testable import HomePodRestoreCore

/// Item 4: the 13.4.8 (17M61) recipe — which releases get it, how its
/// private folder is found, what the wrapper script passes, and what the
/// builder refuses before it touches the network.
final class IPSWBuilder13Tests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("build13-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func folder(_ name: String, files: [String]) throws -> URL {
        let url = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for file in files { try Data("x".utf8).write(to: url.appendingPathComponent(file)) }
        return url
    }

    // MARK: Which recipe

    func testThirteenGetsTheThirteenRecipeAndNothingElseDoes() {
        XCTAssertEqual(BuildRecipe.forVersion("13.4.8"), .makeipsw13)
        XCTAssertEqual(BuildRecipe.forVersion("13.2"), .makeipsw13)
        XCTAssertEqual(BuildRecipe.forVersion("14.0"), .makeipsw)
        XCTAssertEqual(BuildRecipe.forVersion("18.3"), .makeipsw)
        XCTAssertEqual(BuildRecipe.forVersion("26.0.1"), .makeipsw)
        XCTAssertEqual(BuildRecipe.makeipsw13.title, "makeipsw13 (experimental)")
        XCTAssertEqual(BuildRecipe.makeipsw.title, "makeipsw.sh")
    }

    /// ipsw.me's real lists (the fixtures): the 17M61 OTA is a full,
    /// no-prerequisite OTA, and it pairs with the Apple TV HD IPSW of the
    /// same build — the one the recipe was written for.
    func testSeventeenM61PairsWithTheAppleTVHDIPSWOfTheSameBuild() throws {
        let otas = try FirmwareCatalog.decode(fixture("ota"))
        let donors = try FirmwareCatalog.decode(fixture("atv"))
        let releases = FirmwareCatalog.buildableReleases(otas: otas, donors: donors)
        let r = try XCTUnwrap(releases.first { $0.build == "17M61" })
        XCTAssertEqual(r.version, "13.4.8")
        XCTAssertEqual(r.recipe, .makeipsw13)
        XCTAssertTrue(r.ota.isFullOTA)
        XCTAssertEqual(r.ota.filesize, 1_634_140_137, "the full OTA, not a 100 MB delta")
        XCTAssertEqual(r.ota.identifier, HomePodModel.identifier)
        let donor = try XCTUnwrap(r.donor)
        XCTAssertEqual(donor.buildid, "17M61")
        XCTAssertEqual(donor.identifier, "AppleTV5,3")
        XCTAssertTrue(donor.url.lastPathComponent.contains("AppleTV5,3_13.4.8_17M61"), donor.url.absoluteString)
        // And the 18.x entries keep the other recipe.
        XCTAssertEqual(releases.first { $0.build == "22K557" }?.recipe, .makeipsw)
    }

    // MARK: Finding the recipe folder

    func testNothingFoundNamesTheMissingFiles() {
        let empty = dir.appendingPathComponent("nowhere", isDirectory: true)
        let status = MakeIPSW13Recipe.locate(extraSearchPaths: [], searchPaths: [empty], bundled: nil)
        XCTAssertFalse(status.found)
        XCTAssertEqual(status.missing, ["makeipsw13.sh", "ota_payload_extract.py", "firmware_keys_17M61.zip"])
        XCTAssertTrue(status.line.hasPrefix("Missing: makeipsw13.sh, ota_payload_extract.py, firmware_keys_17M61.zip"), status.line)
        XCTAssertTrue(status.line.contains("nowhere"), status.line)

        // With the scripts shipped, only the private file is missing.
        let shipped = MakeIPSW13Recipe.locate(extraSearchPaths: [], searchPaths: [empty],
                                              bundled: MakeIPSW13Recipe.bundledScripts)
        XCTAssertEqual(shipped.missing, ["firmware_keys_17M61.zip"])
    }

    func testTheRepoShipsTheTwoScripts() throws {
        let bundled = try XCTUnwrap(MakeIPSW13Recipe.bundledScripts, "tools/makeipsw13 should be found from the sources")
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: bundled.appendingPathComponent("makeipsw13.sh").path))
        XCTAssertTrue(fm.fileExists(atPath: bundled.appendingPathComponent("ota_payload_extract.py").path))
        XCTAssertFalse(fm.fileExists(atPath: bundled.appendingPathComponent("firmware_keys_17M61.zip").path),
                       "the keys are private and must never be in the repo")
        XCTAssertFalse(fm.fileExists(atPath: bundled.appendingPathComponent("asr-13.4.8").path))
        // The script honours the app's pre-patched asr hook and still has its own patch.
        let script = try String(contentsOf: bundled.appendingPathComponent("makeipsw13.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains("PREPATCHED_ASR"))
        XCTAssertTrue(script.contains("patchasr \"${mntpoint}/usr/sbin/asr\""))
        XCTAssertTrue(script.contains("20110035"), "the byte check before the fixed-offset asr patch")
    }

    func testKeysInAFolderPlusScriptsFromTheBundle() throws {
        let keysOnly = try folder("keys-only", files: ["firmware_keys_17M61.zip"])
        let bundled = try folder("bundle", files: ["makeipsw13.sh", "ota_payload_extract.py"])
        let status = MakeIPSW13Recipe.locate(extraSearchPaths: [], searchPaths: [keysOnly], bundled: bundled)
        let recipe = try XCTUnwrap(status.recipe)
        XCTAssertEqual(recipe.folder.path, keysOnly.path)
        XCTAssertEqual(recipe.keys.lastPathComponent, "firmware_keys_17M61.zip")
        XCTAssertEqual(recipe.script.deletingLastPathComponent().path, bundled.path)
        XCTAssertTrue(recipe.scriptsFromBundle)
        XCTAssertNil(recipe.asr)
        XCTAssertTrue(status.line.hasPrefix("Recipe found at"), status.line)
        XCTAssertTrue(status.line.contains("scripts from the app"), status.line)
        XCTAssertTrue(status.line.contains("no asr-13.4.8"), status.line)
    }

    func testACompleteFolderWinsAndTheUsersChoiceComesFirst() throws {
        let full = try folder("full", files: ["makeipsw13.sh", "ota_payload_extract.py", "firmware_keys_17M61.zip", "asr-13.4.8"])
        let other = try folder("other", files: ["firmware_keys_17M61.zip"])
        let chosen = MakeIPSW13Recipe.locate(extraSearchPaths: [full], searchPaths: [other], bundled: nil)
        let recipe = try XCTUnwrap(chosen.recipe)
        XCTAssertEqual(recipe.folder.path, full.path)
        XCTAssertFalse(recipe.scriptsFromBundle)
        XCTAssertEqual(recipe.asr?.lastPathComponent, "asr-13.4.8")
        XCTAssertTrue(chosen.line.contains("asr-13.4.8 present"), chosen.line)

        // Without the bundle, a keys-only folder can't supply the scripts.
        let bare = MakeIPSW13Recipe.locate(extraSearchPaths: [], searchPaths: [other], bundled: nil)
        XCTAssertNil(bare.recipe)
        XCTAssertEqual(bare.missing, ["makeipsw13.sh", "ota_payload_extract.py"])
    }

    func testTheDefaultSearchPathsAreTheUsersFolders() {
        let paths = MakeIPSW13Recipe.defaultSearchPaths.map(\.path)
        XCTAssertEqual(paths.count, 3)
        XCTAssertTrue(paths[0].hasSuffix("homepod/multipod/makeipsw13"))
        XCTAssertTrue(paths[1].hasSuffix("/makeipsw13"))
        XCTAssertTrue(paths[2].hasSuffix("makeipsw13"))
        XCTAssertTrue(paths[2].contains(AppPaths.support.lastPathComponent))
    }

    // MARK: The wrapper script

    func testRunScriptPassesTheKeysAndTheAsr() {
        let base = (script: URL(fileURLWithPath: "/w/makeipsw13/makeipsw13.sh"),
                    ota: URL(fileURLWithPath: "/w/ota-17M61.zip"),
                    donor: URL(fileURLWithPath: "/w/donor-17M61.ipsw"),
                    output: URL(fileURLWithPath: "/w/HomePod-13.4.8-17M61.ipsw"),
                    keys: URL(fileURLWithPath: "/Users/n/homepod/multipod/makeipsw13/firmware_keys_17M61.zip"),
                    log: URL(fileURLWithPath: "/L/Logs/HomePod Hospital/build13.log"),
                    exitFile: URL(fileURLWithPath: "/w/exitcode"))
        let with = IPSWBuilder13.makeRunScript(script: base.script, ota: base.ota, donor: base.donor, output: base.output,
                                               keys: base.keys, asr: URL(fileURLWithPath: "/Users/n/homepod/multipod/makeipsw13/asr-13.4.8"),
                                               log: base.log, exitFile: base.exitFile, uid: 501, gid: 20)
        XCTAssertTrue(with.contains("export PREPATCHED_ASR='/Users/n/homepod/multipod/makeipsw13/asr-13.4.8'"), with)
        XCTAssertTrue(with.contains("'/w/makeipsw13/makeipsw13.sh' '/w/ota-17M61.zip' '/w/donor-17M61.ipsw' '/w/HomePod-13.4.8-17M61.ipsw' '/Users/n/homepod/multipod/makeipsw13/firmware_keys_17M61.zip'"), with)
        XCTAssertTrue(with.contains("cd '/w/makeipsw13'"), "runs from the staged folder, where the extractor is")
        XCTAssertTrue(with.contains("> '/L/Logs/HomePod Hospital/build13.log' 2>&1"))
        XCTAssertTrue(with.contains("chown 501:20"))
        XCTAssertTrue(with.contains("homepodtmp"), "cleans up the script's temp folder")

        let without = IPSWBuilder13.makeRunScript(script: base.script, ota: base.ota, donor: base.donor, output: base.output,
                                                  keys: base.keys, asr: nil, log: base.log, exitFile: base.exitFile,
                                                  uid: 501, gid: 20)
        XCTAssertFalse(without.contains("PREPATCHED_ASR"))
    }

    /// The 18.x wrapper is unchanged by the refactor that shares it.
    func testTheMakeipswWrapperStillLooksTheSame() {
        let s = IPSWBuilder.makeRunScript(script: URL(fileURLWithPath: "/w/makeipsw.sh"),
                                          ota: URL(fileURLWithPath: "/w/ota.zip"),
                                          donor: URL(fileURLWithPath: "/w/donor.ipsw"),
                                          output: URL(fileURLWithPath: "/w/out.ipsw"),
                                          keys: nil,
                                          log: URL(fileURLWithPath: "/w/b.log"),
                                          exitFile: URL(fileURLWithPath: "/w/exitcode"), uid: 501, gid: 20)
        XCTAssertTrue(s.contains("/bin/bash '/w/makeipsw.sh' '/w/ota.zip' '/w/donor.ipsw' '/w/out.ipsw' > '/w/b.log' 2>&1"), s)
        XCTAssertFalse(s.contains("PREPATCHED_ASR"))
        XCTAssertTrue(s.contains("makeipsw.sh as root"))
    }

    // MARK: Refusals before any download

    func testANonThirteenReleaseIsRefusedBeforeAnythingHappens() async throws {
        let otas = try FirmwareCatalog.decode(fixture("ota"))
        let donors = try FirmwareCatalog.decode(fixture("atv"))
        let r183 = try XCTUnwrap(FirmwareCatalog.buildableReleases(otas: otas, donors: donors).first { $0.build == "22K557" })
        let builder = IPSWBuilder13(release: r183)
        do {
            _ = try await builder.run { _ in }
            XCTFail("should refuse")
        } catch IPSWBuilder13.Failure.notA13Release(let version, let build) {
            XCTAssertEqual(version, "18.3")
            XCTAssertEqual(build, "22K557")
        }
    }

    /// Reads the OTA's manifest where an OTA keeps it (`AssetData/boot/`).
    func testManifestIsFoundInsideAnOTAZip() async throws {
        let manifest = FirmwareFixture.manifest(FirmwareFixture.Stages.genuine().objects)
        let ota = dir.appendingPathComponent("ota-17M61.zip")
        try FirmwareFixture.zip(["AssetData/boot/BuildManifest.plist": manifest,
                                 "AssetData/Info.plist": Data("<plist/>".utf8)], to: ota)
        let read = try await BuildSteps.manifest(inZip: ota)
        XCTAssertEqual(read, manifest)
        XCTAssertNoThrow(try DonorGuard.requireOTA(manifest: read, build: "17M61"))
    }

    // MARK: Words

    func testStageTitlesAndNotes() {
        for stage in IPSWBuilder.Stage.allCases {
            XCTAssertFalse(IPSWBuilder13.stageTitle(stage).isEmpty)
        }
        XCTAssertEqual(IPSWBuilder13.stageTitle(.downloadingScript), "Staging the makeipsw13 recipe")
        XCTAssertTrue(IPSWBuilder13.experimentalNote.contains("2026-11-25"))
        XCTAssertTrue(IPSWBuilder13.researchNote.contains("24K157"))
        XCTAssertTrue(IPSWBuilder13.researchNote.contains("R47.0"))
        XCTAssertFalse(IPSWBuilder13.notVerified.isEmpty)
        XCTAssertEqual(IPSWBuilder13.build, "17M61")
        let text = IPSWBuilder13.Failure.recipeMissing(
            MakeIPSW13Recipe.Status(recipe: nil, missing: ["firmware_keys_17M61.zip"], searched: [dir])).errorDescription ?? ""
        XCTAssertTrue(text.contains("Missing: firmware_keys_17M61.zip"), text)
    }
}
