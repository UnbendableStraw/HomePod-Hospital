import XCTest
@testable import HomePodRestoreCore

/// The "what is actually installed" inspector: JSON decoding, the derived
/// facts (boot root, OTA history, obliteration / setup deadlock, breadcrumbs,
/// summary), the NVRAM parser, the panic-log read classification, and a lint
/// of the pod-side script against the ramdisk rules.
///
/// Fixture values follow the bench pod after its self-OTA (jobs 618 / 620,
/// R47.0): 24K157 (27.2.1), 227 libexec entries, launchd 588,512 bytes, 2
/// exclaves, xpc/launchd.plist 756,594 bytes, 17M61 → 24K157 success. The
/// snapshot hash and the OTA UUID are fakes; no ticket, ECID or serial from
/// the bench appears here.
final class InstalledBuildTests: XCTestCase {

    // MARK: Fixtures

    static let fakeSnapshot = "com.apple.os.update-0123456789ABCDEF0123456789ABCDEF01234567"

    /// `nvram -p` as the ramdisk prints it: TAB-separated, nvram's own order,
    /// `%0a` for the newline inside `obliteration`, an empty `boot-args`.
    static let nvramText = """
    ramrod-nvram-shadow-path\t/mnt2/nvram.plist
    ota-result\tsuccess
    nicsfix-pre\tv614
    ota-brain-version\t24K157
    ota-outcome\tsuccess
    backlight-nits\t0x00cd0000
    ota-uuid\t00000000-0000-4000-8000-000000000000
    ramrod-nvram-sequence\t1065
    OTA-fsck-metrics\tdev= vers=3288.43.1 default_ans=y result=0 wr=-7 wl=1591 fp=0 fl=-1 repairs=0 time=1 iter=1
    root-live-fs\t1
    backlight-level\t3286109
    ota-original-base-os-version\t17M61
    ota-breadcrumbs\t2:BDCoAFGKlgPmRaebSTUWXZ
    SystemAudioVolumeSaved\ttrue
    ota-original-os-version\t17M61
    auto-boot\ttrue
    ota-os-version\t24K157
    ota-retry-enabled\ttrue
    boot-args\t
    bootdelay\t0
    oblit-begins\tOblitType: ObliterateDataPartition. Reason: Device was left in a partially-setup state
    obliteration\thandle_message: Obliteration Complete%0a
    boot-breadcrumbs\t<BOOT> 1c002b(2007d00) 3000c(7264736b) 3000c(72647472) 3000c(74727374) 3000c(726b726e) 3000c(73657069) 400d0008 20023(3) <DONE> <COMMIT>
    recovery-breadcrumbs\t<BOOT> 1c002b(2007d00) 4011000c <COMMIT>
    """

    /// One `BuildIdentity` object as the script prints it.
    /// `cache`: "xpc" (24K157), "mrm" (17M61) or nil (a sparse live volume, job 606).
    static func identityJSON(root: String, build: String? = "24K157", version: String? = "27.2.1",
                             libexec: Int = 227, launchd: Int? = 588_512, exclaves: Int = 2,
                             cache: String? = "xpc") -> String {
        var fields: [String] = ["\"root\":\"\(root)\"", "\"systemVersionBytes\":471", "\"systemVersionFormat\":\"bplist\""]
        if let build { fields.append("\"productBuildVersion\":\"\(build)\"") }
        if let version { fields.append("\"productVersion\":\"\(version)\"") }
        fields.append("\"systemVersionRaw\":[\"bplist00\",\"ProductBuildVersion_\",\"ProductVersionV\(build ?? "")_\"]")
        fields.append("\"libexecCount\":\(libexec)")
        fields.append("\"exclaves\":\(exclaves)")
        fields.append("\"launchDaemonsCount\":\(libexec > 200 ? 299 : 185)")
        if let launchd { fields.append("\"launchdBytes\":\(launchd)") }
        fields.append("\"launchdPresent\":\(launchd != nil)")
        switch cache {
        case "xpc":
            fields.append("\"xpcLaunchdPlistBytes\":756594")
            fields.append("\"launchdCache\":\"/System/Library/xpc/launchd.plist\"")
        case "mrm":
            fields.append("\"mrmPlistBytes\":256299")
            fields.append("\"launchdCache\":\"/System/Library/Caches/com.apple.xpc.launchd/mrm.plist\"")
        default:
            break
        }
        fields.append("\"obliteratorPresent\":true,\"obliteratorRenamed\":false")
        fields.append("\"msuEarlyBootPresent\":true,\"msuEarlyBootRenamed\":false")
        fields.append("\"binCount\":2,\"sbinCount\":12")
        return "{" + fields.joined(separator: ",") + "}"
    }

    /// The whole document, with knobs for the states the tests exercise.
    static func reportJSON(nvram: String = nvramText,
                           snapshot: String? = fakeSnapshot,
                           live: String = identityJSON(root: "/mnt1"),
                           snapshotIdentity: String? = identityJSON(root: "/mnt2"),
                           systemMounted: Bool = true) -> String {
        // The script's `vars` map carries the keys of interest; the raw text
        // has TABs turned into spaces by its JSON cleaner.
        let snap = NVRAMSnapshot.parse(nvram)
        let vars = snap.interesting.map { "\"\($0.name)\":\"\(jsonEscape($0.value))\"" }.joined(separator: ",")
        let names = snap.names.map { "\"\($0)\"" }.joined(separator: ",")
        let raw = jsonEscape(nvram.replacingOccurrences(of: "\t", with: " "))
        let nvramJSON = "{\"available\":\(!snap.variables.isEmpty),\"count\":\(snap.variables.count),\"vars\":{\(vars)},\"allNames\":[\(names)],\"raw\":\"\(raw)\"}"

        let sysvol = systemMounted
            ? "{\"state\":\"mounted\",\"device\":\"/dev/disk1s1\",\"isDisk1s1\":true,\"mountedBy\":\"script\",\"detail\":\"mounted read-only at /mnt1\"}"
            : "{\"state\":\"not-system\",\"isDisk1s1\":false,\"detail\":\"no System volume found at disk1s1 or disk2s1\",\"tried\":\"/dev/disk1s1 (Recovery volume: only boot/)\"}"
        var parts = ["\"tool\":\"installed\"", "\"ok\":true", "\"verdict\":\"pass\"", "\"nvram\":\(nvramJSON)", "\"systemVolume\":\(sysvol)"]
        if systemMounted {
            if let snapshot {
                parts.append("\"snapshots\":{\"listed\":true,\"names\":[\"\(snapshot)\"],\"bootSnapshot\":\"\(snapshot)\",\"raw\":\"\(snapshot)\"}")
            } else {
                parts.append("\"snapshots\":{\"listed\":true,\"names\":[]}")
            }
            parts.append("\"live\":\(live)")
            if let snapshot, let snapshotIdentity {
                let body = String(snapshotIdentity.dropLast())
                parts.append("\"snapshot\":\(body),\"absent\":false,\"mounted\":true,\"name\":\"\(snapshot)\"}")
            } else {
                parts.append("\"snapshot\":{\"absent\":true}")
            }
            parts.append("\"updateVolume\":{\"device\":\"/dev/disk1s3\",\"mounted\":true,\"entries\":[],\"entryCount\":0}")
        } else {
            parts.append("\"snapshots\":{\"listed\":false,\"names\":[],\"note\":\"System volume not mounted\"}")
        }
        parts.append("\"bootsFrom\":\"live\"")
        parts.append("\"rootLiveFSPresent\":\(snap.isPresent("root-live-fs"))")
        if let v = snap.value("root-live-fs") { parts.append("\"rootLiveFS\":\"\(v)\"") }
        parts.append("\"obliterationFlagged\":\(snap.isSet("oblit-begins") || snap.isSet("obliteration"))")
        return "{" + parts.joined(separator: ",") + "}"
    }

    static func jsonEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// The pod's output as the app sees it: SSH noise, the sentinels, the trailer.
    static func framed(_ json: String) -> String {
        "Warning: Permanently added '[127.0.0.1]:2222' (RSA) to the list of known hosts.\n"
            + "\(DiagCommands.beginMarker)\n\(json)\n\n\(DiagCommands.endMarker)\n\(DiagCommands.exitMarkerPrefix)0===\n"
    }

    static func decode(_ json: String) throws -> InstalledBuildReport {
        try DiagParsers.decode(InstalledBuildReport.self, from: framed(json))
    }

    /// nvram text without one or more names.
    static func nvram(without names: [String]) -> String {
        nvramText.split(separator: "\n").filter { line in
            !names.contains { line.hasPrefix($0 + "\t") }
        }.joined(separator: "\n")
    }

    /// nvram text with one value replaced (an empty value keeps the name).
    static func nvram(setting name: String, to value: String, in base: String = nvramText) -> String {
        base.split(separator: "\n").map { line -> String in
            line.hasPrefix(name + "\t") ? "\(name)\t\(value)" : String(line)
        }.joined(separator: "\n")
    }

    // MARK: Decoding

    func testDecodesTheBenchShapedDocument() throws {
        let r = try Self.decode(Self.reportJSON())
        XCTAssertEqual(r.tool, "installed")
        XCTAssertEqual(r.ok, true)
        XCTAssertEqual(r.systemVolume?.isMounted, true)
        XCTAssertEqual(r.systemVolume?.isDisk1s1, true)
        XCTAssertEqual(r.snapshots?.bootSnapshot, Self.fakeSnapshot)
        XCTAssertEqual(r.live?.productBuildVersion, "24K157")
        XCTAssertEqual(r.live?.productVersion, "27.2.1")
        XCTAssertEqual(r.live?.libexecCount, 227)
        XCTAssertEqual(r.live?.launchdBytes, 588_512)
        XCTAssertEqual(r.live?.exclaves, 2)
        XCTAssertEqual(r.live?.launchdCache, "/System/Library/xpc/launchd.plist")
        XCTAssertEqual(r.live?.xpcLaunchdPlistBytes, 756_594)
        XCTAssertNil(r.live?.mrmPlistBytes)
        XCTAssertEqual(r.snapshot?.mounted, true)
        XCTAssertEqual(r.snapshot?.name, Self.fakeSnapshot)
        XCTAssertEqual(r.snapshot?.identity?.libexecCount, 227)
        XCTAssertEqual(r.updateVolume?.mounted, true)
        XCTAssertEqual(r.nvram?.count, 24)
        XCTAssertEqual(r.nvram?.vars?["ota-os-version"], "24K157")
        XCTAssertEqual(r.podBootsFrom, "live")
        XCTAssertEqual(r.installedBuildLabel, "24K157 (27.2.1)")
    }

    func testLenientNumbersAndMissingBlocks() throws {
        // jnum quotes anything that is not a plain decimal; counts may be absent.
        let live = "{\"root\":\"/mnt1\",\"libexecCount\":\"0x3\",\"launchdBytes\":\"n/a\",\"systemVersionFormat\":\"missing\"}"
        let r = try Self.decode(Self.reportJSON(snapshot: nil, live: live, snapshotIdentity: nil))
        XCTAssertEqual(r.live?.libexecCount, 3)
        XCTAssertNil(r.live?.launchdBytes)
        XCTAssertNil(r.live?.productBuildVersion)
        XCTAssertNil(r.installedBuildLabel)
        XCTAssertEqual(r.snapshot?.absent, true)
        XCTAssertNil(r.snapshot?.identity)
        XCTAssertTrue(r.summaryLines[0].contains("not readable"), r.summaryLines[0])
    }

    func testExportRoundTripsIncludingTheSnapshotIdentity() throws {
        var r = try Self.decode(Self.reportJSON())
        r.serial = "SERIAL-REDACTED"
        r.timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let data = try r.exportJSON()
        let back = try InstalledBuildReport.importJSON(data)
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.snapshot?.identity?.launchdBytes, 588_512)
        XCTAssertEqual(back.snapshot?.name, Self.fakeSnapshot)
        XCTAssertEqual(back.serial, "SERIAL-REDACTED")
        XCTAssertEqual(try InstalledBuildReport.importJSON(try back.exportJSON()), r, "stable across a second round")
        XCTAssertTrue(r.suggestedFileName.hasPrefix("homepod-installed-SERIAL-REDACTED-"))
        XCTAssertFalse(r.suggestedFileName.contains(":"))
    }

    // MARK: NVRAM parser

    func testNVRAMParserKeepsOrderAndSeparatesPresentFromSet() {
        let s = NVRAMSnapshot.parse(Self.nvramText)
        XCTAssertEqual(s.variables.count, 24)
        XCTAssertEqual(s.names.first, "ramrod-nvram-shadow-path")
        XCTAssertEqual(s.value("ota-os-version"), "24K157")
        XCTAssertEqual(s.value("OTA-fsck-metrics")?.hasPrefix("dev= vers=3288.43.1"), true, "a value with spaces survives")
        // R57.5: boot-args is PRESENT with an EMPTY value.
        XCTAssertTrue(s.isPresent("boot-args"))
        XCTAssertFalse(s.isSet("boot-args"))
        XCTAssertEqual(s.value("boot-args"), "")
        XCTAssertFalse(s.isPresent("nicsfix-sh"))
        XCTAssertFalse(s.isSet("nicsfix-sh"))
        XCTAssertEqual(s.otaKeys.map(\.name).sorted(), ["OTA-fsck-metrics", "ota-brain-version", "ota-breadcrumbs", "ota-original-base-os-version", "ota-original-os-version", "ota-os-version", "ota-outcome", "ota-result", "ota-retry-enabled", "ota-uuid"])
        XCTAssertEqual(s.oblitKeys.map(\.name), ["oblit-begins", "obliteration"])
        XCTAssertEqual(s.ourKeys.map(\.name), ["nicsfix-pre"])
        XCTAssertEqual(s.breadcrumbKeys.map(\.name), ["ota-breadcrumbs", "boot-breadcrumbs", "recovery-breadcrumbs"])
        XCTAssertEqual(s.variables.first { $0.name == "obliteration" }?.decodedValue, "handle_message: Obliteration Complete\n")
        XCTAssertTrue(s.text.contains("ota-result\tsuccess"))
    }

    func testNVRAMParserToleratesSpacesAndSkipsNvramMessages() {
        let text = """
        nvram: Error getting variable - 'nicsfix-sh': (iokit/common) data was not found
        ota-result success
        boot-args
        oblit-begins   OblitType: ObliterateDataPartition. Reason: Device was left in a partially-setup state
        backlight-nits\t0x00cd0000\r
        """
        let s = NVRAMSnapshot.parse(text)
        XCTAssertEqual(s.names, ["ota-result", "boot-args", "oblit-begins", "backlight-nits"])
        XCTAssertEqual(s.value("ota-result"), "success")
        XCTAssertEqual(s.value("boot-args"), "")
        XCTAssertEqual(s.value("oblit-begins"), "OblitType: ObliterateDataPartition. Reason: Device was left in a partially-setup state")
        XCTAssertEqual(s.value("backlight-nits"), "0x00cd0000")
        XCTAssertEqual(NVRAMSnapshot.percentDecoded("a%0ab%zz%4"), "a\nb%zz%4")
    }

    // MARK: Boot-root resolution (R41.2)

    func testBootsFromLiveWhenRootLiveFSIsSet() throws {
        let r = try Self.decode(Self.reportJSON())            // root-live-fs = 1, snapshot present
        XCTAssertEqual(r.bootsFrom, .liveVolume)
        XCTAssertTrue(r.rootLiveFSSet)
        XCTAssertEqual(r.installedBuild?.root, "/mnt1")
        XCTAssertTrue(r.summaryLines.contains { $0.hasPrefix("Boots from the live System volume (NVRAM root-live-fs is set; the Apple snapshot is ignored)") }, r.summaryLines.joined(separator: "\n"))
    }

    func testBootsFromSnapshotWhenRootLiveFSIsAbsentOrZero() throws {
        let absent = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["root-live-fs"])))
        XCTAssertEqual(absent.bootsFrom, .snapshot(Self.fakeSnapshot))
        XCTAssertEqual(absent.installedBuild?.root, "/mnt2", "the snapshot block is what the pod boots")
        XCTAssertTrue(absent.summaryLines.contains("Boots from snapshot com.apple.os.update-01234567…."), absent.summaryLines.joined(separator: "\n"))

        let zero = try Self.decode(Self.reportJSON(nvram: Self.nvram(setting: "root-live-fs", to: "0")))
        XCTAssertEqual(zero.bootsFrom, .snapshot(Self.fakeSnapshot))

        // Present but EMPTY is not "set" (R57.5).
        let empty = try Self.decode(Self.reportJSON(nvram: Self.nvram(setting: "root-live-fs", to: "")))
        XCTAssertEqual(empty.bootsFrom, .snapshot(Self.fakeSnapshot))
        XCTAssertFalse(empty.rootLiveFSSet)
    }

    func testBootsFromLiveWhenThereIsNoSnapshot() throws {
        let r = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["root-live-fs"]), snapshot: nil, snapshotIdentity: nil))
        XCTAssertEqual(r.bootsFrom, .liveVolume)
        XCTAssertEqual(r.snapshot?.absent, true)
        XCTAssertNil(r.liveDiffersFromSnapshot)
        XCTAssertTrue(r.summaryLines.contains("Boots from the live System volume (no Apple snapshot on the System volume)."), r.summaryLines.joined(separator: "\n"))
        XCTAssertTrue(r.summaryLines.contains { $0.contains("no snapshot to compare") })
    }

    func testBootSourceUnknownWhenNothingCouldBeRead() throws {
        let r = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["root-live-fs"]), systemMounted: false))
        XCTAssertEqual(r.bootsFrom, .unknown)
        XCTAssertNil(r.installedBuild)
        XCTAssertEqual(r.overall, .info)
        XCTAssertTrue(r.summaryLines[0].contains("no System volume found"), r.summaryLines[0])
        XCTAssertEqual(r.headline, "Could not read the installed build")
    }

    // MARK: Live vs snapshot

    func testLiveMatchesSnapshotOnTheBenchPod() throws {
        let r = try Self.decode(Self.reportJSON())
        XCTAssertEqual(r.liveDiffersFromSnapshot, false)
        XCTAssertTrue(r.summaryLines.contains("Live volume differs from snapshot: no."))
    }

    func testSparseLiveVolumeDiffersFromA17M61Snapshot() throws {
        // Job 606: stock 17M61 restore — live has 49 libexec entries and no
        // launchd, the snapshot has 132 and the 365,776-byte launchd.
        let live = Self.identityJSON(root: "/mnt1", build: nil, version: nil, libexec: 49, launchd: nil, exclaves: 0, cache: nil)
        let snap = Self.identityJSON(root: "/mnt2", build: "17M61", version: "13.4.8", libexec: 132, launchd: 365_776, exclaves: 0, cache: "mrm")
        let r = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["root-live-fs", "oblit-begins", "obliteration"]), live: live, snapshotIdentity: snap))
        XCTAssertEqual(r.liveDiffersFromSnapshot, true)
        XCTAssertEqual(r.bootsFrom, .snapshot(Self.fakeSnapshot))
        XCTAssertEqual(r.installedBuildLabel, "17M61 (13.4.8)", "the snapshot's build is the installed one")
        XCTAssertEqual(r.live?.isSparse, true)
        XCTAssertEqual(r.live?.markerGuess, "sparse volume (49 libexec entries)")
        XCTAssertEqual(r.snapshot?.identity?.markerGuess, "17M61-era (13.4.8) markers")
        let line = try XCTUnwrap(r.summaryLines.first { $0.hasPrefix("Live volume differs from snapshot: yes") })
        XCTAssertTrue(line.contains("libexec entries 49 vs 132"), line)
        XCTAssertTrue(line.contains("launchd absent vs 365776 bytes"), line)
        XCTAssertEqual(r.overall, .warn)
    }

    // MARK: OTA history

    func testLastOTAFromTheOTAKeys() throws {
        let r = try Self.decode(Self.reportJSON())
        let ota = try XCTUnwrap(r.lastOTA)
        XCTAssertEqual(ota.from, "17M61")
        XCTAssertEqual(ota.to, "24K157")
        XCTAssertEqual(ota.result, "success")
        XCTAssertEqual(ota.uuid, "00000000-0000-4000-8000-000000000000")
        XCTAssertTrue(r.summaryLines.contains("Last OTA: 17M61 → 24K157, success."))

        let none = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["ota-os-version", "ota-brain-version"])))
        XCTAssertNil(none.lastOTA)
        XCTAssertTrue(none.summaryLines.contains("Last OTA: none recorded in NVRAM."))

        // Fallbacks: base-os-version and ota-outcome when the primaries are gone.
        let fallback = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["ota-original-os-version", "ota-result"])))
        XCTAssertEqual(fallback.lastOTA?.from, "17M61")
        XCTAssertEqual(fallback.lastOTA?.result, "success")
    }

    // MARK: Obliteration / setup deadlock (items 3 and 7, R57.5)

    func testObliterationLoopIsDetectedByValueNotName() throws {
        let active = try Self.decode(Self.reportJSON())
        XCTAssertTrue(active.obliterationLoop)
        XCTAssertTrue(active.partiallySetUp)
        XCTAssertEqual(active.obliterationReasonShort, "device was left in a partially-setup state")
        XCTAssertTrue(active.summaryLines.contains("Obliteration loop: active (device was left in a partially-setup state)."), active.summaryLines.joined(separator: "\n"))
        let d = try XCTUnwrap(active.setupDeadlock)
        XCTAssertTrue(d.partiallySetUp)
        XCTAssertTrue(d.explanation.contains("sign out of iCloud"))
        XCTAssertTrue(d.explanation.contains("-1001"))
        XCTAssertTrue(d.explanation.contains("exit code 89"))
        XCTAssertEqual(d.whatToDo.count, 3)
        XCTAssertTrue(d.whatToDo[2].contains("mobile_obliterator.nicsfix-orig"))
        XCTAssertTrue(d.evidence.contains { $0.hasPrefix("NVRAM oblit-begins:") })
        XCTAssertEqual(active.overall, .warn)
        XCTAssertEqual(active.headline, "Stuck in setup — the pod erases itself on every boot")

        // Present-but-EMPTY oblit-begins and obliteration must NOT count.
        let emptiedText = Self.nvram(setting: "obliteration", to: "", in: Self.nvram(setting: "oblit-begins", to: ""))
        let emptyBoth = try Self.decode(Self.reportJSON(nvram: emptiedText))
        XCTAssertTrue(emptyBoth.nvramSnapshot.isPresent("oblit-begins"))
        XCTAssertTrue(emptyBoth.nvramSnapshot.isPresent("obliteration"))
        XCTAssertFalse(emptyBoth.obliterationLoop)
        XCTAssertNil(emptyBoth.setupDeadlock)
        XCTAssertTrue(emptyBoth.summaryLines.contains("Obliteration loop: not flagged."), emptyBoth.summaryLines.joined(separator: "\n"))

        // Absent entirely.
        let absent = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["oblit-begins", "obliteration"])))
        XCTAssertFalse(absent.obliterationLoop)
        XCTAssertEqual(absent.overall, .pass)
        XCTAssertEqual(absent.headline, "Installed: 24K157 (27.2.1)")

        // Only the completion message, no reason: flagged, but not the deadlock wording.
        let completionOnly = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["oblit-begins"])))
        XCTAssertTrue(completionOnly.obliterationLoop)
        XCTAssertFalse(completionOnly.partiallySetUp)
        XCTAssertEqual(completionOnly.setupDeadlock?.partiallySetUp, false)
        XCTAssertTrue(completionOnly.summaryLines.contains { $0.hasPrefix("Obliteration loop: flagged") })
    }

    // MARK: Breadcrumbs (item 11, R30.3)

    func testBreadcrumbTrailDecodes() throws {
        let r = try Self.decode(Self.reportJSON())
        let trail = r.breadcrumbs
        XCTAssertEqual(trail.count, 11)
        XCTAssertEqual(trail.first?.code, "<BOOT>")
        XCTAssertEqual(trail.last?.code, "<COMMIT>")
        let rdsk = try XCTUnwrap(trail.first { $0.fourCC == "rdsk" })
        XCTAssertEqual(rdsk.code, "3000c")
        XCTAssertEqual(rdsk.argument, "7264736b")
        XCTAssertTrue(rdsk.meaning.contains("restore ramdisk"), rdsk.meaning)
        XCTAssertEqual(trail.compactMap(\.fourCC), ["rdsk", "rdtr", "trst", "rkrn", "sepi"])
        let plain = try XCTUnwrap(trail.first { $0.raw == "1c002b(2007d00)" })
        XCTAssertNil(plain.fourCC)
        XCTAssertEqual(plain.code, "1c002b")
        XCTAssertEqual(plain.argument, "2007d00")
        XCTAssertEqual(trail.first { $0.raw == "400d0008" }?.argument, nil)
        XCTAssertEqual(r.bootsInTrail, 1)
        XCTAssertEqual(r.lastBootCompleted, true)
        XCTAssertEqual(r.recoveryBreadcrumbs.count, 4)

        let noTrail = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["boot-breadcrumbs"])))
        XCTAssertTrue(noTrail.breadcrumbs.isEmpty)
        XCTAssertNil(noTrail.lastBootCompleted)
    }

    // MARK: Summary text

    func testSummaryLinesReadLikeTheBacklogExample() throws {
        let r = try Self.decode(Self.reportJSON(nvram: Self.nvram(without: ["root-live-fs"])))
        XCTAssertEqual(r.summaryLines, [
            "Installed: 24K157 (27.2.1).",
            "Boots from snapshot com.apple.os.update-01234567….",
            "Live volume differs from snapshot: no.",
            "Last OTA: 17M61 → 24K157, success.",
            "Obliteration loop: active (device was left in a partially-setup state).",
        ])
        XCTAssertTrue(r.summaryText.contains("Stuck in setup"))
        XCTAssertEqual(InstalledBuildReport.shortSnapshotName("other"), "other")
    }

    func testSummaryNotesAnAlternateSystemDevice() throws {
        let json = Self.reportJSON().replacingOccurrences(
            of: "\"device\":\"/dev/disk1s1\",\"isDisk1s1\":true",
            with: "\"device\":\"/dev/disk2s1\",\"isDisk1s1\":false")
        let r = try Self.decode(json)
        XCTAssertTrue(r.summaryLines.contains("Note: the System volume was /dev/disk2s1 on this boot, not disk1s1."), r.summaryLines.joined(separator: "\n"))
    }

    // MARK: Controller

    /// Answers the push check and the script invocation; records what ran.
    final class FakeShell: RamdiskShell, @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        let output: String
        init(output: String) { self.output = output }
        var commands: [String] { lock.lock(); defer { lock.unlock() }; return log }
        func run(_ command: String) async throws -> String {
            lock.lock(); log.append(command); lock.unlock()
            if command.contains("pick()") { return "HPDIAG_DIR /private/var/tmp/hpdiag\nHPDIAG_STAMP \n" }
            if command.contains("printf '") { return "\(DiagCommands.pushedMarkerPrefix) \(pushedBytes(in: command))\n" }
            if command.hasPrefix("echo '") { return "" }
            if command.contains("hpdiag-installed; rc=$?") { return output }
            throw SysCfgError.transportUnavailable("unexpected command: \(command.prefix(60))")
        }
        func dumpBinary(_ command: String) async throws -> Data { Data() }
        private func pushedBytes(in command: String) -> Int {
            guard let format = ScriptPushTests.printfFormat(in: command),
                  let bytes = ScriptPushTests.decodePrintfFormat(format) else { return 0 }
            return bytes.count
        }
    }

    struct FakeShellBooter: RamdiskBooter {
        let shell: FakeShell
        func boot(ecid: UInt64, onLog: @escaping @Sendable (String) -> Void) async throws -> BootedPod {
            onLog("[fake] booted")
            return BootedPod(transport: FakeSysCfgTransport(seed: DiagParserTests.sysCfgBlob(serial: "TESTSERIAL00", wifi: [0, 1, 2, 3, 4, 5], bt: [0, 1, 2, 3, 4, 6])), shell: shell, teardown: {})
        }
    }

    func testControllerPushesOnlyItsScriptAndDecodes() async throws {
        let shell = FakeShell(output: Self.framed(Self.reportJSON()))
        let scripts = [
            // PATH first so the push path's lint (RamdiskScriptLint) lets them through.
            DiagScript(name: "hpdiag-nand", text: "#!/bin/sh\nPATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin; export PATH\necho no\n"),
            DiagScript(name: "hpdiag-installed", text: "#!/bin/sh\nPATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin; export PATH\necho yes\n"),
        ]
        let controller = InstalledBuildController(booter: FakeShellBooter(shell: shell), scripts: scripts)
        let phases = DiagParserTests.Collector<SysCfgPhase>()
        let lines = DiagParserTests.Collector<String>()
        let outcome = await controller.run(ecid: 1, onPhase: { phases.add($0) }, onLog: { lines.add($0) })
        guard case .ok(let report) = outcome else { return XCTFail("expected ok, got \(outcome)") }
        XCTAssertEqual(report.serial, "TESTSERIAL00")
        XCTAssertNotNil(report.timestamp)
        XCTAssertEqual(report.installedBuildLabel, "24K157 (27.2.1)")
        XCTAssertEqual(phases.all.last, .done)
        XCTAssertTrue(shell.commands.contains { $0.contains("/private/var/tmp/hpdiag/hpdiag-installed") })
        XCTAssertFalse(shell.commands.contains { $0.contains("hpdiag-nand") }, "only our script is pushed")
        XCTAssertTrue(lines.all.contains("Installed: 24K157 (27.2.1)."))
    }

    func testControllerReportsAMissingScript() async {
        let shell = FakeShell(output: "sh: hpdiag-installed: command not found\n\(DiagCommands.exitMarkerPrefix)127===\n")
        let outcome = await InstalledBuildController(booter: FakeShellBooter(shell: shell)).run(ecid: 1)
        guard case .failed(let message) = outcome else { return XCTFail("expected failure") }
        XCTAssertTrue(message.contains("doesn't include hpdiag-installed"), message)
    }

    func testControllerSurfacesAScriptFailure() async {
        let json = "{\"tool\":\"installed\",\"ok\":false,\"verdict\":\"info\",\"error\":\"required tool 'sed' not found on this ramdisk\"}"
        let shell = FakeShell(output: Self.framed(json))
        let outcome = await InstalledBuildController(booter: FakeShellBooter(shell: shell)).run(ecid: 1)
        guard case .failed(let message) = outcome else { return XCTFail("expected failure") }
        XCTAssertEqual(message, "required tool 'sed' not found on this ramdisk")
    }

    // MARK: Panic log classification (item 11, R46.5 / R57.3)

    func testPanicLogClassifyKeepsFailedReadApartFromNothingRecorded() throws {
        XCTAssertEqual(PanicLogReport.classify(nil), .readFailed("the pod returned no bytes — this is a failed read, not an empty log"))
        XCTAssertEqual(PanicLogReport.classify(Data()), .readFailed("the pod returned no bytes — this is a failed read, not an empty log"))
        XCTAssertEqual(PanicLogReport.classify(Data(count: 1 << 20)), .nothingRecorded)
        XCTAssertEqual(PanicLogReport.classify(Data(repeating: 0xFF, count: 4096)), .nothingRecorded)
        XCTAssertTrue(PanicLogReadResult.nothingRecorded.summary.contains("236 bench jobs"))
        XCTAssertTrue(PanicLogReadResult.readFailed("x").summary.hasPrefix("Panic log: read failed"))

        let region = PanicLogTests.region(panic: "panic(cpu 0 caller 0xfffffff007123456): \"SEP ROM boot panic\"\n")
        guard case .report(let report) = PanicLogReport.classify(region) else { return XCTFail("expected a decoded report") }
        XCTAssertEqual(report.headline, "panic(cpu 0 caller 0xfffffff007123456): \"SEP ROM boot panic\"")

        XCTAssertEqual(PanicLogReport.classify(Data("nothing to see here".utf8) + Data(count: 100)), .unrecognised(byteCount: 119))
    }

    // MARK: Script lint (the ramdisk rules from the brief, enforced)

    private var scriptURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/ssh-ramdisk-overlay/usr/local/bin/hpdiag-installed")
    }

    /// Lines of the script with comment-only lines and trailing comments removed.
    private func scriptCode() throws -> [String] {
        let text = try String(contentsOf: scriptURL, encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { return nil }
            // A trailing " # comment" (outside quotes — the script never puts # in a quoted string after a space).
            if let r = line.range(of: " # ") { return String(line[..<r.lowerBound]) }
            return line
        }
    }

    private func usesTool(_ tool: String, in lines: [String]) -> [String] {
        let pattern = "(^|[[:space:];|&(`$])" + NSRegularExpression.escapedPattern(for: tool) + "([[:space:]]|$)"
        let re = try! NSRegularExpression(pattern: pattern)
        return lines.filter { re.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    func testScriptObeysTheRamdiskRules() throws {
        let text = try String(contentsOf: scriptURL, encoding: .utf8)
        try XCTSkipIf(text.isEmpty, "script not in this checkout")
        let lines = try scriptCode()
        XCTAssertEqual(lines.first, "PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin:/usr/local/sbin; export PATH",
                       "rule 1: the first non-comment line sets PATH")
        XCTAssertFalse(lines.contains { $0.contains("<<") }, "rule 3: no here-documents (the script arrives on stdin)")
        for tool in ["awk", "tr", "sort", "uniq", "od", "strings", "df", "basename", "dirname", "plutil", "python", "perl", "timeout", "diskutil", "readlink", "touch", "ps"] {
            XCTAssertTrue(usesTool(tool, in: lines).isEmpty, "rule 2: \(tool) is not on the ramdisk (job 589): \(usesTool(tool, in: lines))")
        }
        XCTAssertFalse(lines.contains { $0.contains("ioreg") && $0.contains(" -l") && !$0.contains(" -r") }, "rule 5: never ioreg -l without -r")
        XCTAssertFalse(text.contains("disk1s2"), "rule 6: never the encrypted Data volume")
        XCTAssertFalse(text.contains("s2 "), "rule 6: no s2 volume of any container")
        XCTAssertFalse(lines.contains { $0.contains("snaputil -r") || $0.contains("snaputil -d") || $0.contains("snaputil -c") }, "rule 6: snaputil -l only")
        XCTAssertFalse(lines.contains { $0.contains("nvram -c") || $0.contains("nvram -d") || $0.contains("nvram -s") || $0.range(of: "nvram [A-Za-z-]+=", options: .regularExpression) != nil }, "rule 6: nvram is read-only here")
        XCTAssertFalse(lines.contains { $0.contains("dd if=") }, "rule 4: no raw dd in this script")
        XCTAssertFalse(lines.contains { $0.contains("find ") }, "rule 4: no find at all here")
        XCTAssertFalse(lines.contains { $0.contains("ls -lR") || $0.contains("ls -R") }, "rule 4: no recursive ls")
        // Every mount is read-only and has its umount.
        let mounts = lines.filter { $0.contains("mount_apfs ") }
        XCTAssertFalse(mounts.isEmpty)
        for m in mounts { XCTAssertTrue(m.contains("-o ro"), "rule 8: read-only mount: \(m)") }
        for point in ["/mnt1", "/mnt2", "/mnt3"] {
            XCTAssertTrue(mounts.contains { $0.contains(point) }, "\(point) is mounted somewhere")
            XCTAssertTrue(lines.contains { $0.contains("umount \(point)") }, "rule 7: \(point) is unmounted")
        }
        // The JSON goes out after the unmounts: `cleanup` precedes the final `finish`.
        let cleanupIndex = try XCTUnwrap(lines.lastIndex { $0.trimmingCharacters(in: .whitespaces) == "cleanup" })
        let finishIndex = try XCTUnwrap(lines.lastIndex { $0.hasPrefix("finish true") })
        XCTAssertLessThan(cleanupIndex, finishIndex, "rule 7: nothing fragile after the final umount")
        // The script has a safe name and the markers the parser looks for.
        XCTAssertTrue(DiagScript(name: "hpdiag-installed", text: text).hasSafeName)
        XCTAssertTrue(text.contains(DiagCommands.beginMarker) && text.contains(DiagCommands.endMarker))
        XCTAssertEqual(InstalledBuildController.scriptName, "hpdiag-installed")
    }
}
