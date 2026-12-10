import SwiftUI
import AppKit
import HomePodRestoreCore

/// Boot-chain backup: boot the SSH ramdisk, copy the firmware (iBoot + device
/// trees), LLB and panic-log areas off the pod's own flash, and read the
/// pod's personalised signing ticket out of the installed iBoot. Read-only.
/// The ticket goes into the Ticket Vault by itself; the dumps are kept beside
/// it, and can be saved anywhere else with Save…
struct BootChainSheet: View {
    let state: BootChainUIState
    private var current: BootChainUIState { model.bootChain ?? state }
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    private var device: ConnectedDevice? { model.devices.first { $0.locationID == current.locationID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.checkmark").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Back up boot chain").font(.title2.weight(.semibold))
                    Text(current.ecid == 0 ? "HomePod already in the ramdisk" : "HomePod • ID \(current.ecidShort)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            Banner(icon: "lock.shield",
                   text: "Read-only. Boots the SSH ramdisk and copies the signed boot chain (iBoot, device trees, LLB) and the panic-log area off the HomePod's own flash, then reads the pod's signing ticket out of the installed iBoot and keeps it in the Ticket Vault. Nothing on the HomePod is written.",
                   tint: .teal)

            if current.running {
                runningView
            } else if let err = current.error {
                errorView(err)
            } else if current.done, let backup = current.backup {
                ScrollView { resultView(backup) }
            }

            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { model.dismissBootChain(); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 560)
    }

    @ViewBuilder private var runningView: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(current.phase == .working ? "Reading the boot chain" : current.phase.title).font(.headline)
        }
        if (model.syscfgBootMode == .sshrd || model.syscfgBootMode == .diags) && current.phase <= .connecting {
            Text("The HomePod should be right-side up for this. If it's still upside down, turn it over now.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        logTail
    }

    private var logTail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(current.log.suffix(200).enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }.padding(8)
            }
            .frame(minHeight: 150)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onChange(of: current.log.count) { _ in proxy.scrollTo(min(current.log.count, 200) - 1, anchor: .bottom) }
        }
    }

    @ViewBuilder private func errorView(_ message: String) -> some View {
        Label("Couldn't back up the boot chain", systemImage: "xmark.octagon.fill")
            .font(.headline).foregroundStyle(.red)
        Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
        if !current.log.isEmpty { logTail }
    }

    @ViewBuilder private func resultView(_ backup: BootChainBackup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(backup.items.contains(where: \.readFailed) ? "Boot chain backed up, with gaps" : "Boot chain backed up",
                  systemImage: backup.items.contains(where: \.readFailed) ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(backup.items.contains(where: \.readFailed) ? Color.orange : Color.green)

            if let serial = backup.serial {
                Text("Serial \(serial)").font(.callout).foregroundStyle(.secondary)
            }

            itemsTable(backup)
            ticketCard(backup)

            if !backup.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(backup.notes.enumerated()), id: \.offset) { _, note in
                        Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let folder = current.savedTo {
                HStack {
                    Text("Kept in \(folder.path)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { NSWorkspace.shared.open(folder) } label: { Label("Show", systemImage: "folder") }
                        .buttonStyle(.borderless)
                }
            }
            Text("These dumps hold this HomePod's own signing ticket. Keep them on this Mac, like the Ticket Vault — never in a repository or a support report.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button { save(backup) } label: { Label("Save a copy…", systemImage: "square.and.arrow.down") }

            DisclosureGroup("Log") { logTail }.font(.callout)
        }
    }

    /// One row per area: name, bytes, short SHA-1, note.
    @ViewBuilder private func itemsTable(_ backup: BootChainBackup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Area").frame(width: 90, alignment: .leading)
                Text("Device").frame(width: 100, alignment: .leading)
                Text("Bytes").frame(width: 90, alignment: .trailing)
                Text("SHA-1").frame(width: 110, alignment: .leading)
                Text("Note")
                Spacer()
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(backup.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.name).frame(width: 90, alignment: .leading)
                    Text(item.device).frame(width: 100, alignment: .leading)
                    Text(item.readFailed ? "read failed" : Self.formatted(item.bytes.count))
                        .frame(width: 90, alignment: .trailing)
                        .foregroundStyle(item.readFailed ? Color.red : Color.primary)
                    Text(item.readFailed ? "—" : item.shortSHA1 + "…").frame(width: 110, alignment: .leading)
                    Text(item.note ?? "").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    /// The harvested ticket: build, iBoot version, ECID match, where it went.
    @ViewBuilder private func ticketCard(_ backup: BootChainBackup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let ticket = backup.harvested {
                Label("Signing ticket read from the installed iBoot", systemImage: "ticket.fill")
                    .font(.callout.weight(.semibold))
                row("Build", backup.identity?.description ?? "unknown")
                row("iBoot", ticket.iBootVersion ?? "not read")
                row("Size", "\(ticket.manifestDER.count) bytes at 0x\(String(ticket.sourceOffset, radix: 16))")
                HStack(alignment: .firstTextBaseline) {
                    Text("ECID").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    switch backup.ticketECIDMatches {
                    case true?:
                        Label("matches this HomePod", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case false?:
                        Label("does NOT match this HomePod", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    case nil:
                        Text(backup.ecidFromTicketOnly ? "taken from the ticket (the pod was already booted, so its own wasn't read)" : "not compared")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .font(.callout)
                if let url = current.bankedTicket {
                    Label("Saved to the Ticket Vault as \(url.lastPathComponent)", systemImage: "checkmark.seal.fill")
                        .font(.callout).foregroundStyle(.green)
                } else if let problem = current.bankingProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let url = current.bankedRecoveryTicket {
                    Label("Recovery volume ticket saved as \(url.lastPathComponent)", systemImage: "checkmark.seal")
                        .font(.callout).foregroundStyle(.green)
                } else if backup.recoveryTicket != nil {
                    Label("Recovery volume ticket read (\(backup.recoveryTicket?.count ?? 0) bytes)", systemImage: "ticket")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Label("No signing ticket could be read from the firmware dump", systemImage: "ticket")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                if let problem = current.bankingProblem {
                    Text(problem).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
    }

    private static func formatted(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: count)) ?? String(count)
    }

    private func save(_ backup: BootChainBackup) {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder for the boot-chain backup"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        if panel.runModal() == .OK, let dir = panel.url {
            if let err = model.saveBootChain(backup, to: dir) {
                let alert = NSAlert()
                alert.messageText = "Couldn't save the boot-chain backup"
                alert.informativeText = err
                alert.runModal()
            }
        }
    }
}
