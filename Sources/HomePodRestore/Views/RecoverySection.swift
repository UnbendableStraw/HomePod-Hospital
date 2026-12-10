import SwiftUI
import HomePodRestoreCore

/// "Recovery and reboot" card (backlog item 6).
///
/// Three homes, one view:
///  - a pod in DFU (`RecoverySection(device:)` on the Health page): "Reboot to
///    audioOS (hands-free)" — the job-514 sequence, no hands on the pod;
///  - a pod in recovery mode (same initialiser): "Leave recovery" — the
///    workflow win (`setenv auto-boot true`, `saveenv`, `reset`);
///  - a pod already booted into the SSH ramdisk (`RecoverySection.booted`,
///    Advanced only): "Park in recovery" / "Unpark" — NVRAM auto-boot.
///
/// Renders nothing for a device in any other mode, and nothing for the booted
/// card unless Advanced is on, so it can sit unconditionally in the layout.
struct RecoverySection: View {
    enum Context {
        case device(ConnectedDevice)
        case bootedRamdisk
    }

    let context: Context
    @EnvironmentObject var model: AppModel

    init(device: ConnectedDevice) { context = .device(device) }
    private init(context: Context) { self.context = context }

    /// The card for a pod already in the SSH ramdisk (Advanced only).
    static var booted: RecoverySection { RecoverySection(context: .bootedRamdisk) }

    var body: some View {
        switch context {
        case .device(let device):
            if device.mode == .dfu {
                card { dfuContent(device) }
            } else if device.mode == .recovery {
                card { recoveryContent(device) }
            }
        case .bootedRamdisk:
            if model.showAdvanced {
                card { bootedContent }
            }
        }
    }

    // MARK: Card

    private func card<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        Card {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
                Text("Recovery and reboot").font(.headline)
            }
            content()
            if let state = currentState {
                Divider()
                statusView(state)
            }
        }
    }

    /// The operation shown on this card, if one is running or finished here.
    private var currentState: RecoveryUIState? {
        guard let state = model.recovery else { return nil }
        switch context {
        case .device(let device): return state.locationID == device.locationID ? state : nil
        case .bootedRamdisk: return state.locationID == 0 ? state : nil
        }
    }

    private var busy: Bool { model.recovery?.running == true }

    // MARK: Pod in DFU

    @ViewBuilder private func dfuContent(_ device: ConnectedDevice) -> some View {
        Text("Bring this HomePod back to a normal boot without touching it: unlock (checkm8), send iBSS and iBEC, and let iBoot reboot into audioOS. About a minute; nothing is written.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if device.isBootLoaderDFU {
            Label("This is a boot loader's DFU (no SRTG), not the chip's. The hands-free reboot needs ROM DFU: turn the pod upside down and re-plug power, then right-side up.",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button { model.rebootPodHandsFree(from: device) } label: {
                Label("Reboot to audioOS (hands-free)", systemImage: "power")
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || device.isBootLoaderDFU)
        }
        Text("Keep the HomePod right-side up. If its NVRAM says auto-boot=false (parked), it stops in recovery mode instead — use Leave recovery from there.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Pod in recovery

    @ViewBuilder private func recoveryContent(_ device: ConnectedDevice) -> some View {
        Text("iBoot is holding this HomePod in recovery mode (NVRAM auto-boot=false, or a failed boot). Leave recovery sets auto-boot=true, saves it and resets — the pod boots audioOS.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button { model.leaveRecovery(on: device) } label: {
                Label("Leave recovery", systemImage: "arrow.uturn.forward")
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
        }
        Text("Keep the HomePod right-side up: it boots audioOS straight away (about 45–60 s to show up on USB).")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Pod booted into the ramdisk (Advanced)

    @ViewBuilder private var bootedContent: some View {
        Text("Park holds the HomePod in recovery mode at its next boot (NVRAM auto-boot=false, written with nvram -s and read back by value), where irecovery can drive it. Unpark sets auto-boot=true again without rebooting.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button { model.parkInRecoveryBooted() } label: {
                Label("Park in recovery", systemImage: "parkingsign.circle")
            }
            .disabled(busy)
            Button { model.unparkBooted() } label: {
                Label("Unpark", systemImage: "arrow.uturn.forward.circle")
            }
            .disabled(busy)
        }
        Label(RecoveryControl.parkNote, systemImage: "info.circle")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Label(RecoveryControl.orientationNote, systemImage: "arrow.uturn.up.circle")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text("Advanced: this writes one NVRAM variable (auto-boot). Undo: Unpark here, or Leave recovery once the pod is in recovery mode.")
            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Status and log

    @ViewBuilder private func statusView(_ state: RecoveryUIState) -> some View {
        HStack(spacing: 8) {
            if state.running {
                ProgressView().controlSize(.small)
            } else if let error = state.error {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    .help(error)
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(state.kind.title + " — " + state.phase).font(.callout.weight(.medium))
            Spacer()
            Button(state.running ? "Stop watching" : "Dismiss") { model.dismissRecovery() }
                .controlSize(.small)
        }
        if let error = state.error {
            Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        if !state.log.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(state.log.suffix(200).enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }.padding(8)
                }
                .frame(minHeight: 80, maxHeight: 180)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .onChange(of: state.log.count) { _ in proxy.scrollTo(min(state.log.count, 200) - 1, anchor: .bottom) }
            }
        }
    }
}
