import Foundation
import HomePodRestoreCore

// MARK: - Boot-chain backup ("Back up boot chain")
//
// Same shape as the diagnostics pull in AppModelSysCfg.swift and the full
// diagnostics in AppModelDiagnostics.swift: build a controller, publish a
// UI-state struct, run the work in a Task, hop back to the main actor for
// every state change. Read-only on the pod: it copies the firmware (asp_fw),
// LLB (asp_llb) and panic-log areas off the pod's own flash and reads the
// pod's personalised APTicket out of the installed iBoot (R11, R13). The
// ticket is banked in the Ticket Vault by itself, with its provenance.
//
// Wired in: `bootChain` / `bootChainTask` live in AppModel.swift, the buttons
// are in HealthView.swift (`HealthDeviceCard` for a pod in DFU, `BootedPodCard`
// for one already in the ramdisk) and the sheet is `BootChainSheet` — see
// INTEGRATION.md for the exact lines.

/// UI state for a boot-chain backup shown in `BootChainSheet`.
struct BootChainUIState: Identifiable {
    var id: UInt32 { locationID }
    var locationID: UInt32
    var ecid: UInt64
    var phase: SysCfgPhase
    var log: [String]
    var backup: BootChainBackup?
    /// Where the harvested ticket was filed in the vault, once it has been.
    var bankedTicket: URL?
    /// Where the Recovery volume's ticket was filed, if there was one.
    var bankedRecoveryTicket: URL?
    /// Why the ticket was NOT banked, when it wasn't.
    var bankingProblem: String?
    /// Where the dumps were written by default, once they have been.
    var savedTo: URL?
    var done: Bool
    var error: String?
    var running: Bool

    var ecidShort: String { "…" + String(format: "%016llX", ecid).suffix(6) }
}

@MainActor
extension AppModel {

    // MARK: Run on a pod in DFU (the app boots the ramdisk)

    func backUpBootChain(on device: ConnectedDevice) {
        guard let ecid = device.iboot?.ecid else { return }
        let loc = device.locationID

        // A pod on this card is in DFU, so the ramdisk has to be BOOTED first
        // — exactly like `pullDiagnostics(on:)` and `runFullDiagnostics(on:)`.
        let (maybeBooter, setupError) = makeDFUBooter(ecid: ecid)
        guard let booter = maybeBooter else {
            bootChain = BootChainUIState(locationID: loc, ecid: ecid, phase: .bootingRamdisk, log: [],
                                         backup: nil, done: false, error: setupError, running: false)
            return
        }

        bootChain = BootChainUIState(locationID: loc, ecid: ecid, phase: .unlocking,
                                     log: ["Ensure the HomePod is right-side up — it will reboot during this process."],
                                     backup: nil, done: false, error: nil, running: true)
        startBootChainBackup(BootChainBackupController(booter: booter, bank: TicketBank()), ecid: ecid)
    }

    // MARK: Run on a pod already booted into the ramdisk
    //
    // Not a DFU device, so the USB scanner can't list it — same sentinel
    // location/ecid convention as `pullDiagnosticsBooted()`. The pod's ECID
    // is then taken from the ticket itself (the controller says so in its log).

    func backUpBootChainBooted() {
        bootChain = BootChainUIState(locationID: 0, ecid: 0, phase: .connecting, log: [],
                                     backup: nil, done: false, error: nil, running: true)
        let cfg = PreBootedBooter.Config(sshTool: URL(fileURLWithPath: "/usr/bin/ssh"),
                                         sshpass: bestSSHpass())
        let controller = BootChainBackupController(booter: PreBootedBooter(config: cfg, forwarder: bestIproxy()),
                                                   bank: TicketBank())
        startBootChainBackup(controller, ecid: 0)
    }

    private func startBootChainBackup(_ controller: BootChainBackupController, ecid: UInt64) {
        bootChainTask?.cancel()
        bootChainTask = Task { [weak self] in
            let outcome = await controller.run(
                ecid: ecid,
                onPhase: { p in Task { @MainActor in self?.bootChain?.phase = p } },
                onLog: { line in Task { @MainActor in self?.appendBootChainLog(line) } })
            switch outcome {
            case .ok(let backup):
                // Keep the dumps on this Mac first, then bank the ticket, then
                // show the result. Each step reports into the sheet's log.
                let saved: URL? = await self?.saveBootChainByDefault(backup) ?? nil
                let banked = await self?.bankHarvestedTicket(from: backup)
                await MainActor.run {
                    guard var st = self?.bootChain else { return }
                    st.running = false
                    st.backup = backup
                    st.savedTo = saved
                    st.bankedTicket = banked?.ticket
                    st.bankedRecoveryTicket = banked?.recovery
                    st.bankingProblem = banked?.problem
                    if let ecid = backup.ecid, st.ecid == 0 { st.ecid = ecid }
                    st.done = true
                    st.phase = .done
                    self?.bootChain = st
                }
                await self?.refreshTicketBank()
            case .failed(let msg):
                await MainActor.run {
                    guard var st = self?.bootChain else { return }
                    st.running = false
                    st.error = msg
                    self?.bootChain = st
                }
            }
        }
    }

    func dismissBootChain() {
        bootChainTask?.cancel()
        bootChainTask = nil
        bootChain = nil
    }

    // MARK: Saving

    /// Writes the dumps to the default place (beside the tickets, one folder
    /// per pod) and returns the folder. Never fatal: a failure is logged and
    /// the tech can still Save… somewhere else from the sheet.
    private func saveBootChainByDefault(_ backup: BootChainBackup) async -> URL? {
        let directory = BootChainBackup.defaultDirectory(ecid: backup.ecid)
        do {
            let written = try backup.write(to: directory, appVersion: appVersion)
            let folder = written.first?.deletingLastPathComponent() ?? directory
            appendBootChainLog("saved \(written.count) file\(written.count == 1 ? "" : "s") to \(folder.path).")
            return folder
        } catch {
            appendBootChainLog("couldn't save the dumps to \(directory.path): \(error.localizedDescription) — use Save… to choose another place.")
            return nil
        }
    }

    /// Save the dumps into a folder the tech picks. Returns an error message,
    /// or nil on success (same convention as `writeDump` / `saveDiagnostics`).
    func saveBootChain(_ backup: BootChainBackup, to directory: URL) -> String? {
        do {
            let written = try backup.write(to: directory, appVersion: appVersion)
            appendBootChainLog("saved \(written.count) file\(written.count == 1 ? "" : "s") to \(written.first?.deletingLastPathComponent().path ?? directory.path).")
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: Banking the harvested ticket

    /// Files the harvested ticket (and the Recovery volume's, when there is
    /// one) in the Ticket Vault under the pod's ECID. The vault refuses a
    /// ticket that names another pod, and never overwrites anything.
    private func bankHarvestedTicket(from backup: BootChainBackup) async -> (ticket: URL?, recovery: URL?, problem: String?) {
        guard let ticket = backup.harvested else {
            return (nil, nil, "No ticket was harvested, so there is nothing to bank.")
        }
        guard let ecid = backup.ecid else {
            return (nil, nil, "The pod's ECID isn't known, so the ticket can't be filed under it.")
        }
        if backup.ticketECIDMatches == false {
            let problem = "The ticket on this pod's flash names a different HomePod, so it was not banked under this pod. The dump still holds it."
            noteTicketLine("Boot chain of …" + String(TicketVault.ecidName(ecid).suffix(6)) + ": ticket not banked — it names a different pod.")
            return (nil, nil, problem)
        }
        let bank = TicketBank()
        let day = TicketVaultOverview.day.string(from: backup.date)
        let identity = backup.identity ?? bank.identify(ticket)
        var bankedTicket: URL?
        var bankedRecovery: URL?
        var problem: String?
        do {
            let url = try await bank.saveHarvested(ecid: ecid, ticket: ticket, identity: identity,
                                                   note: "harvested from NAND (asp_fw) on \(day)")
            bankedTicket = url
            appendBootChainLog("ticket banked as \(url.lastPathComponent) (\(identity.description)).")
            noteTicketLine("Harvested the installed ticket from the HomePod's own flash: \(identity.description) — kept as \(url.lastPathComponent) in \(url.deletingLastPathComponent().path).")
        } catch {
            problem = error.localizedDescription
            appendBootChainLog("ticket NOT banked: \(error.localizedDescription)")
            noteTicketLine("Heads up — a harvested ticket wasn't banked: \(error.localizedDescription)")
        }
        if let der = backup.recoveryTicket {
            do {
                let url = try await bank.saveRecoveryTicket(ecid: ecid, der: der,
                                                            note: "read from the Recovery volume (/boot/boot/apticket.der) on \(day)")
                bankedRecovery = url
                appendBootChainLog("recovery ticket banked as \(url.lastPathComponent).")
            } catch {
                appendBootChainLog("recovery ticket NOT banked: \(error.localizedDescription)")
                if problem == nil { problem = "The Recovery volume's ticket wasn't banked: " + error.localizedDescription }
            }
        }
        return (bankedTicket, bankedRecovery, problem)
    }

    // MARK: Helpers

    private func appendBootChainLog(_ line: String) {
        guard var st = bootChain else { return }
        st.log.append(line)
        if st.log.count > 400 { st.log.removeFirst(st.log.count - 400) }
        bootChain = st
    }
}
