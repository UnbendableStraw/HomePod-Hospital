import SwiftUI
import HomePodRestoreCore

struct HelpView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Help & Credits", subtitle: "Answers to the most common questions, and the people who made this possible.")
                VStack(alignment: .leading, spacing: 18) {
                    supportCard
                    whatThisFixes
                    healthToolsHelp
                    deviceLogNotes
                    recoveryHelp
                    faq
                    credits
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
    }

    private var supportCard: some View {
        HStack(alignment: .top, spacing: 16) {
            Card {
                Label("Get help", systemImage: "bubble.left.and.bubble.right.fill").font(.headline)
                Text("Stuck? Ask in the Nic's Fix Discord. Click “Copy support info” on the HomePod's card first and paste it into your message — it includes the details people need to help.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Link(destination: model.discordURL) { Label("Open Discord", systemImage: "arrow.up.right.square") }
                        .buttonStyle(.borderedProminent)
                    Link("Read the full guide", destination: Links.guide)
                }
            }
            Card {
                Label("Support this project", systemImage: "heart.fill").font(.headline).foregroundStyle(.pink)
                Text("This app and the prebuilt firmware are free. If it saved your HomePod, a donation helps keep the downloads online and the tools updated.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Link(destination: model.donateURL) { Label("Donate with PayPal", systemImage: "heart") }
                        .buttonStyle(.borderedProminent).tint(.pink)
                    Link("Professional repair", destination: Links.website)
                }
            }
        }
    }

    private var whatThisFixes: some View {
        Card {
            Text("What a restore can fix").font(.headline)
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Boot loops", systemImage: "checkmark").foregroundStyle(.green)
                    Label("Blinking volume buttons", systemImage: "checkmark").foregroundStyle(.green)
                    Label("Setup or update failures", systemImage: "checkmark").foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label("No power at all", systemImage: "xmark").foregroundStyle(.red)
                    Label("Failed storage (NAND) or processor", systemImage: "xmark").foregroundStyle(.red)
                    Label("Other hardware damage", systemImage: "xmark").foregroundStyle(.red)
                }
            }
            .font(.callout)
            Text("Only 1st-gen HomePods (A1639). Not HomePod mini or HomePod 2nd gen.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The read-only looks at a pod that the Health page gained from the
    /// Nov 2026 research (FINDINGS R41–R57): installed-OS inspector, boot-chain
    /// backup, and — with Advanced on — the research-pod switches.
    private var healthToolsHelp: some View {
        Card {
            Text("Health Check: looking inside a HomePod without erasing it").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("“Inspect installed OS” boots the SSH ramdisk and reads, without writing anything: the build on the HomePod (from SystemVersion.plist on both the live System volume and Apple's boot snapshot), which of the two it boots from, NVRAM's update history (the ota-* keys — the Home app never shows these), and the obliteration flags. A pod that “won't connect to Wi-Fi” and keeps returning to setup is usually stuck in the setup-teardown loop: NVRAM says it was left partially set up, it erases its Data partition on every boot, and each setup attempt first tries to sign out of iCloud (which needs the network it is about to forget). The card names that state and says what to do — finish setup on the network it was last on, or restore and set up straight away.")
                Text("“Back up boot chain” copies iBoot, LLB and the device trees off the pod's own flash (asp_fw, asp_llb) plus the panic-log area, and reads the installed signing ticket out of the iBoot image into the Ticket Vault — no Apple server and no signing window needed. A pod on 15.x/16.x/17.x gives up a ticket for the build it is on, which Apple would never issue again. Writing the boot chain back is not built yet (docs/boot-chain-rebuild.md).")
                Text("SysCfg backups: a saved dump is the 128 KiB SysCfg container, not the whole 0x24000 nand_syscfg element. The app now refuses a 0-byte file as a backup and says what a file is before writing it.")
                if model.showAdvanced {
                    Text("Research pod switches (Advanced): for research pods only. They rename two launchd boot-task programs on the live System volume — finish-obliteration and the software-update early-boot task — which is the verified-benign way to switch those off, and undo is the exact reverse rename. The “let it update” experiment deletes Apple's boot snapshot so a 13.4.8 pod boots its live volume; the hypothesis is that this is what lets a stuck 13.x pod update itself. Keep such a pod off Wi-Fi — with network a 13.4.8 pod updated itself to 24K157 in 17 minutes. Every change asks first and is read back from the pod afterwards.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deviceLogNotes: some View {
        Card {
            Text("Reading a HomePod's log (Device Log page)").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("A booted HomePod shows up on USB as “AudioAccessory” with product ID 0x12AC or 0x12B0 and its 40-character UDID as the serial. Only a booted pod has a log to read: DFU, recovery and the SSH ramdisk don't speak lockdown.")
                Text("Two tools can read it. pymobiledevice3 is tried first; if it says “Device is not connected” while libimobiledevice can see the pod, the page switches to idevicesyslog and says so in the status line. Pair with `pymobiledevice3 lockdown pair` or `idevicepair pair`.")
                Text("“Pull crash reports” copies the pod's crash reports to ~/Library/Logs/HomePod Hospital/crashreports (the pod keeps its copies). A report marked CODESIGNING means AMFI killed that process because its signature was not accepted — that is the positive readout. A process merely missing from the log proves nothing.")
                Text("A saved archive (`pymobiledevice3 syslog collect`) lags the boot by five minutes or more and leaves out the first ~45 seconds. The page shows an orange warning until the boot's own marker lines (“bootargs is”, “iBoot version:”) are in the capture; until then, don't read silence as a quiet boot.")
                Text("On the serial console (UART), output stops at “End of iBootStage2 serial output” on every good boot: a production pod's kernel never prints there, whatever boot-args says. The `<hash>:<line>` tokens before it are source-file:line log sites, not error codes.")
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recoveryHelp: some View {
        Card {
            Text("Recovery mode, and reboots with no hands on the pod").font(.headline)
            Text("A HomePod in DFU can be brought back to a normal boot from the Health page: Reboot to audioOS (hands-free) unlocks it, sends the two boot loaders and tells iBoot to reboot — about a minute, nothing written. A HomePod that iBoot is holding in recovery mode (its NVRAM says auto-boot=false, or a boot failed) leaves with one click: Leave recovery sets auto-boot=true, saves it and resets. With Advanced on, a pod booted into the SSH ramdisk can be parked in recovery for the next boot and unparked again. Orientation matters: right-side up to boot anything; upside down when power arrives puts the chip in DFU in about five seconds.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var faq: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Common messages, explained").font(.title3.weight(.semibold))
            Card {
                ForEach(ErrorCatalog.all) { issue in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(issue.explanation)
                            ForEach(Array(issue.suggestions.enumerated()), id: \.offset) { _, s in
                                Label(s, systemImage: "arrow.right.circle")
                            }
                        }
                        .font(.callout)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        HStack {
                            Image(systemName: icon(issue)).foregroundStyle(color(issue))
                            Text(issue.title)
                        }
                    }
                    if issue.id != ErrorCatalog.all.last?.id { Divider() }
                }
            }
            Link("Known errors spreadsheet →", destination: Links.knownErrorsSheet).font(.callout)
        }
    }

    private func icon(_ i: KnownIssue) -> String {
        switch i.severity {
        case .normal: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .fatal: return i.isHardware ? "cpu" : "xmark.octagon.fill"
        }
    }

    private func color(_ i: KnownIssue) -> Color {
        switch i.severity {
        case .normal: return .blue
        case .warning: return .orange
        case .fatal: return i.isHardware ? .purple : .red
        }
    }

    private var credits: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Credits").font(.title3.weight(.semibold))
            Card {
                Text("HomePod USB restores exist thanks to years of work by these people. Please support them.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(Credit.all) { c in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name).font(.headline)
                            Text(c.role).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ForEach(c.links, id: \.url) { l in
                            Link(l.title, destination: l.url).font(.callout)
                        }
                    }
                    if c.id != Credit.all.last?.id { Divider() }
                }
            }
        }
    }
}
