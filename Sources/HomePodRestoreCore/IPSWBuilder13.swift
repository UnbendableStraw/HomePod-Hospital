import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Building audioOS 13.4.8 (17M61)
//
// 13.4.8 is the last build with the iBoot-5540 boot loaders and the build
// every R27–R50 finding describes; Apple still signs it. tihmstar's
// makeipsw.sh cannot build it (five blockers, each checked against the real
// files on 2026-11-25: pbzx payloads instead of AppleArchive, a non-empty
// `data_payload`, four manifest keys that did not exist in 2020, encrypted
// loaders with no 17M61 entry in the shared keys file, two donor Info keys).
// `makeipsw13.sh` + `ota_payload_extract.py` address them, and with one more
// patch — the 2020 `asr`'s `--expectedhash` compare, `0x10002469c` cbnz ->
// NOP — the recipe restored 13.4.8 end to end on the bench pod on
// 2026-11-25 16:17 (research log, "audioOS 13.4.8 restored on the bench pod
// and working").
//
// What is in the repo and what is not: the two scripts are the user's own
// and ship under tools/makeipsw13/. The 17M61 keys
// (`firmware_keys_17M61.zip`, IV/key pairs the pod produced on 2026-11-23)
// are private, and so is a pre-patched `asr-13.4.8` if one is kept. The app
// looks for a recipe folder on this Mac (the same pattern as the DIAGS boot
// files, AppModelSysCfg.diagsSearchPaths) and refuses, naming the missing
// files, when the keys aren't there.
//
// The donor trap this guards against (R "03:50", 2026-11-26): the donor
// `AppleTV5,3_13.4.8_17M61_Restore.ipsw` is j42dap, the Apple TV HD, not
// b238aap — expected in the donor slot, wrong anywhere else. See DonorGuard.

/// The files the 13.4.8 recipe runs with, and where they were found.
public struct MakeIPSW13Recipe: Sendable, Equatable {
    public static let scriptName = "makeipsw13.sh"
    public static let extractorName = "ota_payload_extract.py"
    /// Private: the 17M61 iBSS/iBEC/LLB/iBoot keys in firmware_keys.zip's JSON
    /// shape (`firmware/AudioAccessory1,1/0x7000/17M61`). Never in the repo.
    public static let keysName = "firmware_keys_17M61.zip"
    /// Optional and private: the donor's `asr` with the hash compare already
    /// NOPed and re-signed. When present it is dropped into the ramdisk as it
    /// is; when absent makeipsw13.sh applies the same patch itself (it checks
    /// the four bytes at 0x2469c are `20110035` first and stops otherwise).
    public static let asrName = "asr-13.4.8"
    public static let requiredNames = [scriptName, extractorName, keysName]

    public let script: URL
    public let extractor: URL
    public let keys: URL
    public let asr: URL?
    /// The folder the private files came from.
    public let folder: URL
    /// True when the two scripts came from the app bundle (or the repo) and
    /// only the keys (and asr) from `folder`.
    public let scriptsFromBundle: Bool

    /// What a search found, for the Firmware page's status line.
    public struct Status: Sendable, Equatable {
        public let recipe: MakeIPSW13Recipe?
        /// Required files no folder had.
        public let missing: [String]
        public let searched: [URL]
        public var found: Bool { recipe != nil }

        /// "Recipe found at ~/homepod/multipod/makeipsw13 (asr-13.4.8 present)"
        /// or "Missing: firmware_keys_17M61.zip — looked in …".
        public var line: String {
            if let recipe {
                var text = "Recipe found at \(Status.short(recipe.folder))"
                var notes: [String] = []
                if recipe.scriptsFromBundle { notes.append("scripts from the app") }
                notes.append(recipe.asr != nil ? "\(asrName) present" : "no \(asrName): the script patches asr itself")
                text += " (" + notes.joined(separator: "; ") + ")"
                return text
            }
            let folders = searched.map(Status.short).joined(separator: ", ")
            return "Missing: \(missing.joined(separator: ", ")) — looked in \(folders)"
        }

        static func short(_ url: URL) -> String {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
        }
    }

    /// Where the private recipe folder is looked for, in order.
    public static var defaultSearchPaths: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent("homepod/multipod/makeipsw13", isDirectory: true),
            home.appendingPathComponent("makeipsw13", isDirectory: true),
            AppPaths.support.appendingPathComponent("makeipsw13", isDirectory: true),
        ]
    }

    /// The two scripts as the app ships them: `Resources/makeipsw13/` in the
    /// bundle (build-app.sh copies tools/makeipsw13 there), or the repo's
    /// tools/makeipsw13 when running from source.
    public static var bundledScripts: URL? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("makeipsw13", isDirectory: true)
            if fm.fileExists(atPath: bundled.appendingPathComponent(scriptName).path) { return bundled }
        }
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tools/makeipsw13", isDirectory: true)
        return fm.fileExists(atPath: dev.appendingPathComponent(scriptName).path) ? dev : nil
    }

    /// Finds the recipe. The keys decide which folder is "the" recipe folder
    /// (the first one that has them); the scripts come from that folder when
    /// it has them, else from the bundle; the asr is taken when present.
    public static func locate(extraSearchPaths: [URL] = [],
                              searchPaths: [URL] = defaultSearchPaths,
                              bundled: URL? = bundledScripts) -> Status {
        let fm = FileManager.default
        let folders = (extraSearchPaths + searchPaths).reduce(into: [URL]()) { out, url in
            if !out.contains(where: { $0.path == url.path }) { out.append(url) }
        }
        func file(_ name: String, in folder: URL) -> URL? {
            let url = folder.appendingPathComponent(name)
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        for folder in folders {
            guard let keys = file(keysName, in: folder) else { continue }
            let ownScript = file(scriptName, in: folder)
            let ownExtractor = file(extractorName, in: folder)
            let script = ownScript ?? bundled.flatMap { file(scriptName, in: $0) }
            let extractor = ownExtractor ?? bundled.flatMap { file(extractorName, in: $0) }
            guard let script, let extractor else {
                var missing: [String] = []
                if script == nil { missing.append(scriptName) }
                if extractor == nil { missing.append(extractorName) }
                return Status(recipe: nil, missing: missing, searched: folders)
            }
            return Status(recipe: MakeIPSW13Recipe(script: script, extractor: extractor, keys: keys,
                                                   asr: file(asrName, in: folder), folder: folder,
                                                   scriptsFromBundle: ownScript == nil || ownExtractor == nil),
                          missing: [], searched: folders)
        }
        var missing = [keysName]
        if bundled.flatMap({ file(scriptName, in: $0) }) == nil { missing.insert(scriptName, at: 0) }
        if bundled.flatMap({ file(extractorName, in: $0) }) == nil { missing.insert(extractorName, at: missing.count - 1) }
        return Status(recipe: nil, missing: missing, searched: folders)
    }
}

/// Builds a restorable HomePod 13.4.8 .ipsw with makeipsw13.sh. Same stages
/// and updates as IPSWBuilder, so the app's build sheet shows it unchanged:
///   1. checks (tools, python3, free space, the recipe folder, the keys)
///   2. stage the recipe scripts into the work folder
///   3. download the 17M61 OTA (resumable) and check it IS the HomePod's
///   4. copy BuildManifest + restore ramdisk out of the Apple TV HD IPSW,
///      after checking it IS the Apple TV HD, same build, A8 (DonorGuard)
///   5. run makeipsw13.sh with administrator privileges
public final class IPSWBuilder13: @unchecked Sendable {
    public typealias Stage = IPSWBuilder.Stage
    public typealias Update = IPSWBuilder.Update

    public enum Failure: Error, LocalizedError {
        case notA13Release(version: String, build: String)
        case recipeMissing(MakeIPSW13Recipe.Status)
        case keysLackBuild(keys: URL, build: String)
        case pythonMissing
        case wrongDonor(String)
        case wrongOTA(String)
        case scriptFailed(code: Int, lastLines: String)

        public var errorDescription: String? {
            switch self {
            case .notA13Release(let version, let build):
                return "HomePod \(version) (\(build)) is not a 13.x release; build it with the makeipsw.sh recipe instead."
            case .recipeMissing(let status):
                return "The 13.4.8 build recipe isn't complete on this Mac. \(status.line). "
                    + "Put \(MakeIPSW13Recipe.keysName) (and optionally \(MakeIPSW13Recipe.asrName)) in one of those folders, "
                    + "or choose the folder in Firmware → Build your own."
            case .keysLackBuild(let keys, let build):
                return "\(keys.lastPathComponent) has no entry for build \(build) (expected firmware/AudioAccessory1,1/0x7000/\(build)), so ra1nsn0w couldn't decrypt the boot loaders."
            case .pythonMissing:
                return "/usr/bin/python3 isn't installed. The recipe's OTA extractor needs it — install the Xcode Command Line Tools (xcode-select --install)."
            case .wrongDonor(let why):
                return "Wrong donor for the 13.4.8 recipe. \(why)"
            case .wrongOTA(let why):
                return "Wrong HomePod software for the 13.4.8 recipe. \(why)"
            case .scriptFailed(let code, let last):
                return "makeipsw13.sh failed (exit \(code)).\n\n\(last)"
            }
        }
    }

    /// The one build the recipe, its keys and its asr patch are for.
    public static let build = DonorGuard.build13

    /// Shown next to the recipe in the build sheet.
    public static let experimentalNote =
        "Experimental: first verified restore 2026-11-25 (one bench pod). The script is the user's own makeipsw13.sh; "
        + "the 17M61 keys and the asr patch are private and come from a folder on this Mac."

    /// The README's "Not verified" list, 2026-11-25, in the order trouble is
    /// expected. The README's first item — the asr patch finder — was
    /// settled the same day (a fixed-offset NOP guarded by a byte check,
    /// 16:05; the restore completed, 16:17), so it is last here with what
    /// was learnt. The rest stand as written.
    public static let notVerified: [String] = [
        "APFS made by a current macOS, mounted by a 2020 kernel: diskutil may set container or volume features the 13.4.8 kernel refuses. If a restore fails at mount or first boot, look here first. (The bench restore of 2026-11-25 went through.)",
        "KPP: the 13.4.8 kernelcache carries a KPP image; whether ra1nsn0w's kernel patches are tolerated for the length of a restore on every unit is not established beyond the bench pod.",
        "The volume name (<train><build>.AudioAccessoryOS) is a guess, believed cosmetic.",
        "Whether the tvOS 13 restored_external accepts an AudioAccessory target on units other than the bench pod the way the 18.x one does.",
        "The asr patch finder: the message has no trailing full stop on 13.x, so the binrider search misses it and the script falls back to a fixed-offset patch that it only applies when the four bytes at 0x2469c are exactly the expected instruction.",
    ]

    /// What to tell the user once a 17M61 build is restored. R47.0 / R51.0:
    /// a 13.4.8 pod with network OTA'd itself to 24K157 during a 17-minute
    /// boot (2026-11-27 00:54–01:11).
    public static let researchNote =
        "If this pod is for research: do not complete setup and keep it off Wi-Fi — a 13.4.8 pod with network self-updated to 24K157 in 17 minutes (R47.0, R51.0)."

    /// Stage titles for this recipe (the stages are IPSWBuilder's, the words
    /// aren't: nothing is downloaded from GitHub here).
    public static func stageTitle(_ stage: Stage) -> String {
        switch stage {
        case .checking: return "Checking your Mac and the recipe folder"
        case .downloadingScript: return "Staging the makeipsw13 recipe"
        case .downloadingOTA: return "Downloading HomePod 13.4.8 from Apple"
        case .downloadingDonor: return "Downloading Apple TV HD 13.4.8 restore files"
        case .building: return "Building the .ipsw (makeipsw13.sh)"
        case .done: return "Done"
        }
    }

    public static let requiredFreeSpace = IPSWBuilder.requiredFreeSpace
    public static let python = URL(fileURLWithPath: "/usr/bin/python3")

    public let release: BuildableRelease
    public let keepOTA: Bool
    /// Folders to look in before the defaults (the user's "Choose folder…").
    public let recipeSearchPaths: [URL]
    private var cancelled = false
    private var runner: ProcessRunner?
    private var downloader: FileDownloader?

    public init(release: BuildableRelease, keepOTA: Bool = false, recipeSearchPaths: [URL] = []) {
        self.release = release
        self.keepOTA = keepOTA
        self.recipeSearchPaths = recipeSearchPaths
    }

    public func cancel() {
        cancelled = true
        downloader?.cancel()
        runner?.cancel()
    }

    private func checkCancelled() throws { if cancelled { throw DownloadError.cancelled } }

    /// Runs the whole build. Returns the finished .ipsw (in the Firmware
    /// folder); the app layer adds it to the library.
    public func run(update: @escaping @Sendable (Update) -> Void) async throws -> URL {
        let work = IPSWBuilder.workDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        AppPaths.ensure()

        // 1. Checks
        update(Update(stage: .checking, detail: "Looking for build tools and the recipe folder…"))
        guard release.recipe == .makeipsw13 else {
            throw Failure.notA13Release(version: release.version, build: release.build)
        }
        let missing = Tool.allCases.filter { $0.isRequiredForBuild && ToolLocator.locate($0) == nil }
        guard missing.isEmpty else { throw IPSWBuilder.Failure.missingTools(missing) }
        guard fm.fileExists(atPath: Self.python.path) else { throw Failure.pythonMissing }
        if let free = AppPaths.freeSpace(at: work), free < Self.requiredFreeSpace {
            throw IPSWBuilder.Failure.lowDiskSpace(needed: Self.requiredFreeSpace, available: free)
        }
        guard let donor = release.donor else { throw IPSWBuilder.Failure.noDonor }
        let status = MakeIPSW13Recipe.locate(extraSearchPaths: recipeSearchPaths)
        guard let recipe = status.recipe else { throw Failure.recipeMissing(status) }
        guard await BuildSteps.zipContainsBuild(recipe.keys, build: release.build) else {
            throw Failure.keysLackBuild(keys: recipe.keys, build: release.build)
        }
        // Cheap identity checks before any download; the manifests are
        // checked again once they are on disk (DonorGuard).
        guard release.ota.identifier == HomePodModel.identifier else {
            throw Failure.wrongOTA("ipsw.me lists this OTA for \(release.ota.identifier), not \(HomePodModel.identifier).")
        }
        guard donor.identifier == HomePodModel.donorIdentifier else {
            throw Failure.wrongDonor("ipsw.me lists this donor for \(donor.identifier), not \(HomePodModel.donorIdentifier).")
        }
        guard donor.buildid == release.build else {
            throw Failure.wrongDonor(DonorGuard.Failure.donorBuildMismatch(found: donor.buildid, expected: release.build).errorDescription ?? "")
        }

        // 2. Stage the recipe: both scripts side by side in a path without
        //    spaces (makeipsw13.sh finds its extractor next to itself).
        update(Update(stage: .downloadingScript, detail: "makeipsw13.sh from \(MakeIPSW13Recipe.Status.short(recipe.script.deletingLastPathComponent()))"))
        let staged = work.appendingPathComponent("makeipsw13", isDirectory: true)
        try? fm.removeItem(at: staged)
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        let script = staged.appendingPathComponent(MakeIPSW13Recipe.scriptName)
        let extractor = staged.appendingPathComponent(MakeIPSW13Recipe.extractorName)
        try fm.copyItem(at: recipe.script, to: script)
        try fm.copyItem(at: recipe.extractor, to: extractor)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extractor.path)

        // 3. OTA (resumable), then prove it is the HomePod's own 17M61.
        let ota = work.appendingPathComponent("ota-\(release.build).zip")
        if !(await BuildSteps.isCompleteZip(ota)) {
            let d = FileDownloader(); downloader = d
            _ = try await d.download(release.ota.url, to: ota) { p in
                update(Update(stage: .downloadingOTA, progress: p.fraction, detail: ByteFormat.progress(p)))
            }
        }
        try checkCancelled()
        update(Update(stage: .downloadingOTA, progress: 1, detail: "Checking the OTA's build manifest…"))
        do {
            try DonorGuard.requireOTA(manifest: try await BuildSteps.manifest(inZip: ota), build: release.build)
        } catch let error as DonorGuard.Failure {
            throw Failure.wrongOTA(error.errorDescription ?? "\(error)")
        }

        // 4. Donor: the two entries makeipsw13.sh reads, with the identity
        //    check on the manifest before the ramdisk is fetched.
        let donorZip = work.appendingPathComponent("donor-\(donor.buildid).ipsw")
        let build = release.build
        if await BuildSteps.isCompleteZip(donorZip) {
            do {
                try DonorGuard.requireDonor(manifest: try await BuildSteps.manifest(inZip: donorZip), build: build)
            } catch let error as DonorGuard.Failure {
                try? fm.removeItem(at: donorZip)
                throw Failure.wrongDonor(error.errorDescription ?? "\(error)")
            }
        } else {
            do {
                try await BuildSteps.buildMiniDonor(from: donor.url, to: donorZip,
                                                    checkCancelled: { [self] in try self.checkCancelled() },
                                                    manifestCheck: { try DonorGuard.requireDonor(manifest: $0, build: build) }) { done, total in
                    let p = DownloadProgress(received: done, total: total, bytesPerSecond: nil)
                    update(Update(stage: .downloadingDonor, progress: p.fraction, detail: ByteFormat.progress(p) + " (instead of the full IPSW)"))
                }
            } catch let error as DonorGuard.Failure {
                throw Failure.wrongDonor(error.errorDescription ?? "\(error)")
            }
        }
        try checkCancelled()

        // 5. Build
        let out = work.appendingPathComponent("HomePod-\(release.version)-\(release.build).ipsw")
        try? fm.removeItem(at: out)
        let log = AppPaths.logs.appendingPathComponent("build13-\(release.build)-\(IPSWBuilder.stamp()).log")
        update(Update(stage: .building, detail: "Waiting for your password…"))
        let exitFile = work.appendingPathComponent("exitcode")
        let runScript = work.appendingPathComponent("run-build13.sh")
        try Self.makeRunScript(script: script, ota: ota, donor: donorZip, output: out, keys: recipe.keys,
                               asr: recipe.asr, log: log, exitFile: exitFile, uid: getuid(), gid: getgid())
            .write(to: runScript, atomically: true, encoding: .utf8)
        let prompt = "HomePod Hospital needs your password to build the 13.4.8 firmware. (makeipsw13.sh creates and mounts disk images and patches the restore ramdisk.)"
        do {
            try await BuildSteps.runPrivileged(runScript: runScript, prompt: prompt, log: log, exitFile: exitFile,
                                               output: out, register: { self.runner = $0 }, update: update)
        } catch IPSWBuilder.Failure.buildFailed(let code, let last) {
            throw Failure.scriptFailed(code: code, lastLines: last)
        }

        // 6. Into the Firmware folder; the app layer registers it.
        let final = AppPaths.firmware.appendingPathComponent(out.lastPathComponent)
        if fm.fileExists(atPath: final.path) { try fm.removeItem(at: final) }
        try fm.moveItem(at: out, to: final)
        if !keepOTA { try? fm.removeItem(at: ota) }
        update(Update(stage: .done, progress: 1, detail: final.lastPathComponent))
        return final
    }

    /// The wrapper bash for makeipsw13.sh: the keys are always passed (17M61
    /// loaders are encrypted), and a pre-patched asr goes in through
    /// `PREPATCHED_ASR`, which the script honours in place of its own patch.
    static func makeRunScript(script: URL, ota: URL, donor: URL, output: URL, keys: URL, asr: URL?,
                              log: URL, exitFile: URL, uid: uid_t, gid: gid_t) -> String {
        var env: [String: String] = [:]
        if let asr { env["PREPATCHED_ASR"] = asr.path }
        return BuildSteps.runScriptText(comment: "Runs makeipsw13.sh (the 13.4.8 recipe) as root.",
                                        script: script, arguments: [ota.path, donor.path, output.path, keys.path],
                                        environment: env, log: log, exitFile: exitFile, output: output,
                                        uid: uid, gid: gid)
    }
}
