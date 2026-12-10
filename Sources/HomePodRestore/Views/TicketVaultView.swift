import SwiftUI
import AppKit
import HomePodRestoreCore

/// The ticket bank, on the Firmware page.
///
/// A signing ticket is what makes one software version valid for one HomePod.
/// Apple hands them out only while it still signs that version, and stops
/// without notice — after that no pod can ever be given one again. So the app
/// saves them by itself for every pod that turns up in DFU (TicketKeeper in
/// the core), and this card is where Nic can see what is banked and what has
/// just become impossible.
struct TicketBankCard: View {
    @EnvironmentObject var model: AppModel

    private var bank: TicketVaultOverview? { model.ticketBank }

    private var tint: Color? {
        guard let bank else { return nil }
        if !bank.problems.isEmpty { return .red }
        if !bank.stoppedSigning.isEmpty { return .orange }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing tickets").font(.title3.weight(.semibold))
            Card(tint: tint) {
                headline
                if let bank, !bank.isEmpty {
                    Divider()
                    ForEach(bank.pods) { pod in
                        podRow(pod)
                        if pod.id != bank.pods.last?.id { Divider() }
                    }
                }
                if let bank {
                    ForEach(bank.stoppedSigning, id: \.self) { line in
                        Label(line, systemImage: "clock.badge.exclamationmark")
                            .font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(bank.problems, id: \.self) { line in
                        Label(line, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                explanation
                footer
            }
        }
        .task { await model.refreshTicketBank() }
    }

    @ViewBuilder private var headline: some View {
        HStack(alignment: .firstTextBaseline) {
            if let bank, !bank.isEmpty {
                Label("\(bank.podCount) HomePod\(bank.podCount == 1 ? "" : "s") banked",
                      systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("\(bank.ticketCount) ticket\(bank.ticketCount == 1 ? "" : "s")"
                     + (bank.harvestedCount > 0 ? " · \(bank.harvestedCount) read off the pods themselves" : ""))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Label("No tickets saved yet", systemImage: "ticket")
                    .font(.headline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await model.refreshTicketBank() }
            } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Read the ticket folder again")
        }
    }

    @ViewBuilder private func podRow(_ pod: TicketVaultOverview.Pod) -> some View {
        let hasSomething = !pod.builds.isEmpty || !pod.harvested.isEmpty
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: pod.warnings.isEmpty && hasSomething ? "homepod.fill" : "homepod")
                .foregroundStyle(pod.warnings.isEmpty && hasSomething ? Color.green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(pod.name).font(.callout.monospaced())
                if pod.builds.isEmpty {
                    Text(pod.harvested.isEmpty ? "No usable ticket" : "No ticket from Apple's server")
                        .font(.caption).foregroundStyle(pod.harvested.isEmpty ? Color.orange : Color.secondary)
                } else {
                    Text(pod.builds.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                // Tickets read off the pod's own flash (Back up boot chain on
                // the Health page): a build Apple may no longer sign, with no
                // server behind it — so each says where it came from.
                ForEach(pod.harvested, id: \.self) { line in
                    Label(line, systemImage: "externaldrive.badge.checkmark")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(pod.warnings, id: \.self) { warning in
                    Text(warning).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let when = pod.lastSavedAt {
                Text(when, style: .date).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var explanation: some View {
        Text("A ticket makes one software version valid for one HomePod, for good — booting from the HomePod's own flash never checks whether Apple still signs it. But Apple only hands tickets out while it signs that version, so every pod that gets plugged in is banked automatically while the window is open. A pod's flash also holds the ticket for whatever version is on it right now, even one Apple no longer signs: Back up boot chain on the Health page reads it out and keeps it here too.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var footer: some View {
        HStack {
            Text(verbatim: AppPaths.tickets.path)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button { model.openTicketFolder() } label: { Label("Open folder", systemImage: "folder") }
                .buttonStyle(.borderless)
        }
        Text("Tickets belong to the HomePod they were made for. Keep them on this Mac — never in a repository or a support report.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if !model.ticketLog.isEmpty {
            DisclosureGroup("What the app has been doing") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.ticketLog.suffix(12).enumerated()), id: \.offset) { item in
                        Text(item.element).font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)
        }
    }
}

/// Whether a firmware file is the one Apple signed, object by object.
struct FirmwareCheckBadge: View {
    let verification: FirmwareVerification?
    var checking: Bool = false

    var body: some View {
        if let verification {
            switch verification.verdict {
            case .stock:
                Label("Apple's own file", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.green)
                    .help(verification.summary)
            case .customBuild:
                Label("Custom build, checked", systemImage: "hammer.circle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.blue)
                    .help(verification.summary)
            case .tampered:
                Label("Doesn't match Apple", systemImage: "xmark.seal.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.red)
                    .help(verification.summary)
            case .unknown:
                Label("Not fully checked", systemImage: "questionmark.diamond.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    .help(verification.summary)
            case .wrongDevice:
                // The 13.4.8 donor (AppleTV5,3, j42dap) picked as HomePod firmware.
                Label("Not HomePod firmware", systemImage: "xmark.seal.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(.red)
                    .help(verification.summary)
            }
        } else if checking {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Checking against Apple's manifest…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
