import AppKit
import SwiftUI

@main
struct MediaInfoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("MediaInfoExt", id: "inspector") {
            InspectorView(model: delegate.model)
                .frame(minWidth: 650, minHeight: 470)
        }
        .defaultSize(width: 820, height: 610)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open File…", action: delegate.model.chooseFile)
                    .keyboardShortcut("o")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = InspectorModel()

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshFolderHandoffs()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { $0.isFileURL }) else { return }
        model.inspect(url)
        application.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class InspectorModel: ObservableObject {
    enum Tab: CaseIterable {
        case details
        case settings

        var title: String {
            switch self {
            case .details: String(localized: "Media Details")
            case .settings: String(localized: "Finder Menu")
            }
        }
    }

    @Published var tab: Tab = .details
    @Published var query = ""
    var showWindow: (() -> Void)?
    @Published private(set) var file: URL?
    @Published private(set) var report: MediaReport?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var settings = MenuSettings.load()
    @Published private(set) var settingsError: String?
    @Published private(set) var foldersNeedingAccess: Set<String> = []

    private let reader = InspectorReader()
    private var request: Task<Void, Never>?

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inspect(url)
    }

    func inspect(_ url: URL) {
        request?.cancel()
        showWindow?()
        query = ""
        tab = .details
        file = url
        report = nil
        error = nil
        loading = true

        request = Task {
            do {
                let report = try await reader.report(url)
                try Task.checkCancellation()
                self.report = report
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    func setField(_ field: MenuField, enabled: Bool) {
        var updated = MenuSettings.load()
        if enabled {
            updated.fields.insert(field)
        } else {
            updated.fields.remove(field)
        }
        save(updated)
    }

    func resetFields() {
        var updated = MenuSettings.load()
        updated.fields = MenuField.defaults
        save(updated)
    }

    func addFolder(replacing oldPath: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add")
        if let oldPath {
            panel.directoryURL = URL(fileURLWithPath: oldPath, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        guard !MenuSettings.defaultFolders.contains(where: { $0.path == path }) else { return }

        do {
            let bookmark = try FolderAccess.persistentBookmark(for: url)
            let handoff = try FolderAccess.handoffBookmark(for: url)
            var updated = MenuSettings.load()
            if let oldPath, oldPath != path {
                updated.folderPaths.removeAll { $0 == oldPath }
                updated.folderBookmarks?.removeValue(forKey: oldPath)
                updated.folderHandoffs?.removeValue(forKey: oldPath)
            }
            if !updated.folderPaths.contains(path) { updated.folderPaths.append(path) }
            updated.folderBookmarks = updated.folderBookmarks ?? [:]
            updated.folderBookmarks?[path] = bookmark
            updated.folderHandoffs = updated.folderHandoffs ?? [:]
            updated.folderHandoffs?[path] = handoff
            save(updated)
            if settingsError == nil {
                foldersNeedingAccess.remove(path)
                if let oldPath { foldersNeedingAccess.remove(oldPath) }
            }
        } catch {
            settingsError = String(localized: "Could not grant Finder access to this folder.")
        }
    }

    func removeFolder(_ path: String) {
        var updated = MenuSettings.load()
        updated.folderPaths.removeAll { $0 == path }
        updated.folderBookmarks?.removeValue(forKey: path)
        updated.folderHandoffs?.removeValue(forKey: path)
        save(updated)
        if settingsError == nil { foldersNeedingAccess.remove(path) }
    }

    func refreshFolderHandoffs() {
        var updated = MenuSettings.load()
        var unavailable: Set<String> = []
        for path in updated.folderPaths {
            guard let bookmark = updated.folderBookmarks?[path],
                  let access = try? FolderAccess(bookmark: bookmark, persistent: true),
                  let handoff = try? FolderAccess.handoffBookmark(for: access.url)
            else {
                unavailable.insert(path)
                continue
            }
            if access.isStale, let refreshed = try? FolderAccess.persistentBookmark(for: access.url) {
                updated.folderBookmarks?[path] = refreshed
            }
            updated.folderHandoffs = updated.folderHandoffs ?? [:]
            updated.folderHandoffs?[path] = handoff
        }
        foldersNeedingAccess = unavailable
        if updated != settings { save(updated) }
    }

    private func save(_ updated: MenuSettings) {
        do {
            try updated.save()
            settings = updated
            settingsError = nil
        } catch {
            settingsError = String(localized: "Could not save Finder settings. Check the App Group signing configuration for both targets.")
        }
    }
}

// Keep synchronous libmediainfo calls off the main actor and run only one analysis at a time.
private actor InspectorReader {
    func report(_ url: URL) throws -> MediaReport {
        try Task.checkCancellation()
        return try MediaReader.report(url)
    }
}
