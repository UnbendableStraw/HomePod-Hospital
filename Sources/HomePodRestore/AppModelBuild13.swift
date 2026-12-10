import Foundation
import AppKit
@preconcurrency import UserNotifications
import HomePodRestoreCore

// MARK: - Build your own: the 13.4.8 (17M61) recipe
//
// The same shape as `AppModel.startBuild(_:)` in AppModel.swift, with
// IPSWBuilder13 doing the work and the same `BuildState` on `model.build`,
// so BuildFirmwareView shows a 13.4.8 build exactly like an 18.x one.
//
// Needs two lines in AppModel.swift (see INTEGRATION.md):
//   @Published var build: BuildState?        -- was `private(set)`: an extension
//                                               in another file can't set it
//   var builder13: IPSWBuilder13?            -- next to `private var builder`
//
// Why a second entry point rather than a branch inside startBuild: that
// function and its builder handle are private to AppModel.swift, which this
// package doesn't own. `startBuild` may dispatch here with one line once the
// lead merges (`if release.recipe == .makeipsw13 { startBuild13(release); return }`).

extension AppModel {
    /// UserDefaults key for the folder the user picked with "Choose folder…".
    static let makeipsw13FolderKey = "makeipsw13Folder"

    /// The recipe folder the user chose, if any. Looked in before the
    /// defaults (~/homepod/multipod/makeipsw13, ~/makeipsw13, Application
    /// Support/makeipsw13).
    var makeipsw13Folder: URL? {
        get {
            UserDefaults.standard.string(forKey: Self.makeipsw13FolderKey)
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue?.path, forKey: Self.makeipsw13FolderKey)
        }
    }

    private var makeipsw13SearchPaths: [URL] { makeipsw13Folder.map { [$0] } ?? [] }

    /// Where the private recipe files are (or which are missing), for the
    /// status line in the build sheet. Cheap: a handful of `fileExists`.
    func makeipsw13Status() -> MakeIPSW13Recipe.Status {
        MakeIPSW13Recipe.locate(extraSearchPaths: makeipsw13SearchPaths)
    }

    /// "Choose folder…": the folder that holds firmware_keys_17M61.zip.
    func chooseMakeipsw13Folder() {
        let panel = NSOpenPanel()
        panel.title = "Choose the 13.4.8 recipe folder"
        panel.message = "The folder with \(MakeIPSW13Recipe.keysName) (and \(MakeIPSW13Recipe.asrName), if you keep one). The two scripts come with the app."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use this folder"
        if let current = makeipsw13Folder ?? MakeIPSW13Recipe.defaultSearchPaths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            panel.directoryURL = current
        }
        if panel.runModal() == .OK, let url = panel.url {
            makeipsw13Folder = url
        }
    }

    /// "Reveal": the keys file when the recipe is found, else the first
    /// folder that exists, so the user sees where to put the keys.
    func revealMakeipsw13Folder() {
        if let recipe = makeipsw13Status().recipe {
            NSWorkspace.shared.activateFileViewerSelecting([recipe.keys])
            return
        }
        let fm = FileManager.default
        if let folder = (makeipsw13SearchPaths + MakeIPSW13Recipe.defaultSearchPaths).first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.open(folder)
        } else if let support = MakeIPSW13Recipe.defaultSearchPaths.last {
            // Nothing exists yet: make the Application Support one and open it.
            try? fm.createDirectory(at: support, withIntermediateDirectories: true)
            NSWorkspace.shared.open(support)
        }
    }

    /// Builds a 13.4.8 .ipsw with makeipsw13.sh. Mirrors `startBuild(_:)`.
    func startBuild13(_ release: BuildableRelease) {
        guard build?.running != true else { return }
        let b = IPSWBuilder13(release: release, recipeSearchPaths: makeipsw13SearchPaths)
        builder13 = b
        build = BuildState(release: release, update: .init(stage: .checking, progress: nil, detail: ""), log: [], error: nil, finished: nil)
        Task {
            do {
                let url = try await b.run { u in
                    Task { @MainActor in
                        guard var s = self.build else { return }
                        s.update = u
                        if let l = u.logLine { s.log.append(l); if s.log.count > 2000 { s.log.removeFirst(500) } }
                        self.build = s
                    }
                }
                let item = try await firmwareLibrary.add(url, origin: .built)
                reloadLibrary()
                selectedFirmwareID = item.id
                build?.finished = url
                notifyBuild13(title: "Firmware built",
                              body: "\(item.displayName) is ready to restore. \(IPSWBuilder13.researchNote)")
            } catch {
                build?.error = error.localizedDescription
            }
            builder13 = nil
        }
    }

    func cancelBuild13() { builder13?.cancel() }

    /// Same as AppModel's private `notify(title:body:)`, which this file
    /// can't call; kept identical so the two behave alike.
    private func notifyBuild13(title: String, body: String) {
        NSApp.requestUserAttention(.informationalRequest)
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
