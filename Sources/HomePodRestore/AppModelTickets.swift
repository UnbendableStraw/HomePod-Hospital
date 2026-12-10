import Foundation
import AppKit
import HomePodRestoreCore

// MARK: - Signing tickets and firmware checks
//
// Two jobs that belong together: making sure every pod that touches this Mac
// has its signing tickets while Apple still hands them out, and making sure
// nothing that isn't Apple's own file ever reaches a pod.

extension AppModel {
    /// Reads the ticket folder and its ledger again. Cheap — a ticket is a
    /// few kilobytes, and this only parses what is already on disk.
    func refreshTicketBank() async {
        ticketBank = await TicketBank().overview()
    }

    /// Keeps the ticket keeper's lines for the Firmware page.
    func noteTicketLine(_ line: String) {
        ticketLog.append(line)
        if ticketLog.count > 200 { ticketLog.removeFirst(ticketLog.count - 200) }
    }

    func openTicketFolder() {
        let dir = AppPaths.tickets
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(dir)
    }

    /// Compares every firmware object in one .ipsw with the Digest its own
    /// BuildManifest.plist gives for it, so the Firmware page can say whether
    /// the file is Apple's. A restore does this check again for itself before
    /// anything goes over USB (RestoreJob) — this is only for showing it.
    func checkFirmware(_ item: FirmwareItem, force: Bool = false) {
        guard item.exists, !checkingFirmware.contains(item.id) else { return }
        if !force, let done = firmwareChecks[item.id], done.checkedAt.timeIntervalSinceNow > -3600 { return }
        checkingFirmware.insert(item.id)
        Task {
            let result = try? await FirmwareVerifier.verify(ipsw: item.url)
            self.checkingFirmware.remove(item.id)
            if let result { self.firmwareChecks[item.id] = result }
        }
    }

    func firmwareCheck(_ item: FirmwareItem) -> FirmwareVerification? { firmwareChecks[item.id] }
    func isCheckingFirmware(_ item: FirmwareItem) -> Bool { checkingFirmware.contains(item.id) }

    /// Where the file's boot loaders come from, for the row under the badge:
    /// "Boot loaders: stock" / "patched DFU stages (ra1nsn0w)" / "modified".
    /// nil for a report saved before the provenance check existed (it is
    /// re-checked within the hour) and for one with nothing to say.
    func firmwareProvenanceText(_ item: FirmwareItem) -> String? {
        guard let check = firmwareChecks[item.id], let provenance = check.provenance else { return nil }
        let verdict = FirmwareProvenance.assess(check)
        guard verdict != .unknown, verdict != .wrongDevice else { return nil }
        return "Boot loaders: \(provenance)"
    }
}
