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
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MediaReader.report(url) }
            }.value

            guard !Task.isCancelled else { return }
            loading = false
            switch result {
            case .success(let report): self.report = report
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }

    func setField(_ field: MenuField, enabled: Bool) {
        var updated = settings
        if enabled {
            updated.fields.insert(field)
        } else {
            updated.fields.remove(field)
        }
        save(updated)
    }

    func resetFields() {
        var updated = settings
        updated.fields = MenuField.defaults
        save(updated)
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL,
              !settings.folders.contains(url)
        else { return }

        var updated = settings
        updated.folderPaths.append(url.path)
        save(updated)
    }

    func removeFolder(_ path: String) {
        var updated = settings
        updated.folderPaths.removeAll { $0 == path }
        save(updated)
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
