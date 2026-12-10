import XCTest
@testable import HomePodRestoreCore

/// The DFU banner decode. The two strings below are what a 1st-gen HomePod
/// actually printed on 2026-11-23 — one from SecureROM DFU, one from a
/// boot-loader DFU reached through the power chip — with the ECID and serial
/// replaced by made-up values.
final class DFUBannerTests: XCTestCase {
    private let secureROM = "CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:0000000000000003 IBFL:1C SRTG:[iBoot-1992.0.0.1.19]"
    private let bootLoader = "SDOM:01 CPID:7000 CPRV:11 CPFM:03 SCEP:01 BDID:38 ECID:0000000000000003 IBFL:1D"

    func testParsesTheFieldsTheBannerCarries() {
        let ib = IBootSerial(secureROM)
        XCTAssertEqual(ib.cpid, 0x7000)
        XCTAssertEqual(ib.cprv, 0x11)
        XCTAssertEqual(ib.cpfm, 0x03)
        XCTAssertEqual(ib.scep, 0x01)
        XCTAssertEqual(ib.bdid, 0x38)
        XCTAssertEqual(ib.ibfl, 0x1C)
        XCTAssertNil(ib.sdom)
        // Every field stays reachable without a second parser.
        XCTAssertEqual(ib.fields["SRTG"], "iBoot-1992.0.0.1.19")
        XCTAssertEqual(ib.fields["CPFM"], "03")
    }

    func testCPFM03IsProductionAndSecure() {
        let mode = try! XCTUnwrap(IBootSerial(secureROM).productionMode)
        XCTAssertTrue(mode.isProduction)
        XCTAssertTrue(mode.isSecure)
        XCTAssertTrue(mode.isRetail)
        XCTAssertFalse(mode.isDemoted)
        XCTAssertEqual(mode.label, "03 — production, secure")
    }

    /// CPFM:00 is the one state in which the boot ROM runs an unverified
    /// image, so the decode has to call it out rather than shrug.
    func testCPFM00IsADemotedBoard() {
        let mode = ChipProductionMode(0x00)
        XCTAssertTrue(mode.isDemoted)
        XCTAssertFalse(mode.isRetail)
        XCTAssertTrue(mode.meaning.contains("DEMOTED"))
        let report = IBootSerial(secureROM.replacingOccurrences(of: "CPFM:03", with: "CPFM:00")).bannerReport
        XCTAssertFalse(report.isOrdinaryRetailPod)
        XCTAssertTrue(report.warnings.contains { $0.contains("CPFM") })
    }

    func testSRTGTellsTheBootROMFromALoadedStage() {
        XCTAssertEqual(IBootSerial(secureROM).stage, .secureROM)
        XCTAssertEqual(IBootSerial(bootLoader).stage, .loadedBootLoader)
        XCTAssertEqual(IBootSerial("").stage, .unknown)
    }

    func testALoadedBootLoaderIsWarnedAboutBecauseGasterHangsThere() {
        let report = IBootSerial(bootLoader).bannerReport
        XCTAssertEqual(report.stage, .loadedBootLoader)
        XCTAssertFalse(report.isOrdinaryRetailPod)
        XCTAssertTrue(report.warnings.contains { $0.contains("checkm8") })
        let srtg = try! XCTUnwrap(report.rows.first { $0.id == "dfu.srtg" })
        XCTAssertEqual(srtg.value, "absent")
        XCTAssertEqual(srtg.verdict, .warn)
    }

    func testAHealthyRetailPodHasNothingToWarnAbout() {
        let report = IBootSerial(secureROM).bannerReport
        XCTAssertTrue(report.isOrdinaryRetailPod, "warnings: \(report.warnings)")
        XCTAssertEqual(report.rows.first { $0.id == "dfu.cpid" }?.verdict, .pass)
        XCTAssertEqual(report.rows.first { $0.id == "dfu.cpfm" }?.verdict, .pass)
        XCTAssertEqual(report.rows.first { $0.id == "dfu.bdid" }?.verdict, .pass)
        XCTAssertTrue(report.headline.contains("boot ROM"))
    }

    /// After checkm8 any signature-behaviour test is meaningless, and the
    /// decode has to say so where someone will read it.
    func testPWNDSaysTheSignatureTestsAreAlreadyPatchedOut() {
        let report = IBootSerial(secureROM + " PWND:[checkm8]").bannerReport
        let row = try! XCTUnwrap(report.rows.first { $0.id == "dfu.pwnd" })
        XCTAssertEqual(row.value, "checkm8")
        XCTAssertTrue(report.warnings.contains { $0.contains("checkm8") })
        XCTAssertFalse(report.isOrdinaryRetailPod)
    }

    /// BDID comes from GPIO straps that are re-sampled every boot, which is
    /// what a tech needs to know when it reads wrong after a repair.
    func testBoardRowExplainsThatTheBoardIDIsStrapped() {
        let row = try! XCTUnwrap(IBootSerial(secureROM).bannerReport.rows.first { $0.id == "dfu.bdid" })
        XCTAssertTrue(row.value.contains("B238a"))
        XCTAssertTrue(try! XCTUnwrap(row.note).contains("strap"))
    }

    func testAnAppleTVOnTheSameChipFailsTheChecks() {
        let report = IBootSerial(secureROM.replacingOccurrences(of: "BDID:38", with: "BDID:34")).bannerReport
        XCTAssertEqual(report.rows.first { $0.id == "dfu.bdid" }?.verdict, .fail)
        XCTAssertTrue(report.warnings.contains { $0.contains("Apple TV") })
    }

    func testSupportTextShortensTheECID() {
        let text = IBootSerial(secureROM).bannerReport.supportText
        XCTAssertFalse(text.contains("0x0000000000000003"))
        XCTAssertTrue(text.contains("…000003"))
    }

    func testAnEmptyStringDecodesToNothingRatherThanGuessing() {
        let report = IBootSerial("").bannerReport
        XCTAssertEqual(report.stage, .unknown)
        XCTAssertTrue(report.rows.isEmpty)
        XCTAssertTrue(report.warnings.isEmpty)
        XCTAssertFalse(report.isSoftDemoted)
        XCTAssertNil(report.decryptGuard)
    }

    // MARK: Item 17 — the soft-demoted pod and the enumeration-time CPFM

    /// CPFM 02 is bit 0 clear, bit 1 set: what the ROM's own demote routine
    /// leaves until a power cycle (jobs 450/453, 2026-11-25). Neither 00
    /// (fully demoted) nor 01 nor 03 is "soft-demoted".
    func testSoftDemotionIsBit0ClearWithBit1Set() {
        XCTAssertTrue(ChipProductionMode(0x02).isSoftDemoted)
        XCTAssertFalse(ChipProductionMode(0x02).isDemoted)
        XCTAssertFalse(ChipProductionMode(0x03).isSoftDemoted)
        XCTAssertFalse(ChipProductionMode(0x00).isSoftDemoted, "both bits clear is a demoted part, not a soft demotion")
        XCTAssertFalse(ChipProductionMode(0x01).isSoftDemoted)
        XCTAssertTrue(ChipProductionMode(0x02).meaning.contains("SOFT-DEMOTED"))
        XCTAssertTrue(ChipProductionMode(0x02).meaning.contains("wrong GID keys"))
    }

    /// The one rule from R "15:47": never decrypt on a soft-demoted pod. The
    /// wrong keys come back with no error, so the banner has to say it
    /// before anyone presses the button.
    func testASoftDemotedPodCarriesTheDecryptGuard() {
        let report = IBootSerial(secureROM.replacingOccurrences(of: "CPFM:03", with: "CPFM:02")).bannerReport
        XCTAssertTrue(report.isSoftDemoted)
        let guardText = try! XCTUnwrap(report.decryptGuard)
        XCTAssertEqual(guardText, "Do not run gaster decrypt on this pod: a soft-demoted CPFM decrypts with the wrong GID keys and reports no error.")
        XCTAssertTrue(report.warnings.contains(guardText))
        XCTAssertTrue(report.warnings.contains { $0.contains("CPFM is 02") })
        XCTAssertFalse(report.isOrdinaryRetailPod)
        let row = try! XCTUnwrap(report.rows.first { $0.id == "dfu.cpfm" })
        XCTAssertEqual(row.verdict, .fail)
        XCTAssertTrue(report.headline.contains("SOFT-DEMOTED"), report.headline)
        XCTAssertTrue(report.headline.contains("do not decrypt"), report.headline)
        XCTAssertTrue(report.supportText.contains("gaster decrypt"))
    }

    func testARetailPodHasNoDecryptGuard() {
        let report = IBootSerial(secureROM).bannerReport
        XCTAssertFalse(report.isSoftDemoted)
        XCTAssertNil(report.decryptGuard)
        XCTAssertFalse(report.warnings.contains { $0.contains("gaster decrypt") })
    }

    /// The banner's CPFM is a snapshot from enumeration. A demotion done
    /// afterwards through the pwned ROM is not in it, so every CPFM row says
    /// so, and the flag is there for code that needs to know what it read.
    func testCPFMIsMarkedAsFromEnumerationOnEveryBanner() {
        for banner in [secureROM, bootLoader, secureROM.replacingOccurrences(of: "CPFM:03", with: "CPFM:02")] {
            let report = IBootSerial(banner).bannerReport
            XCTAssertTrue(report.cpfmIsFromEnumeration)
            let row = try! XCTUnwrap(report.rows.first { $0.id == "dfu.cpfm" })
            XCTAssertTrue(try! XCTUnwrap(row.note).contains(DFUBannerReport.cpfmEnumerationNote), banner)
        }
        XCTAssertEqual(DFUBannerReport.cpfmEnumerationNote,
                       "CPFM in this banner was built when the pod enumerated; read the register when it matters.")
    }
}
