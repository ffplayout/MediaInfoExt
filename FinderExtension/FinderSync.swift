import AppKit
import FinderSync
import os

final class FinderSync: FIFinderSync {
    private static let logger = Logger(subsystem: "dev.mediainfoext", category: "Finder")
    private let finder = FIFinderSyncController.default()
    private let reader = MenuReader()
    private var settings = MenuSettings.load()
    private var refreshTimer: Timer?

    override init() {
        super.init()
        finder.directoryURLs = settings.folders
        Self.logger.notice("Monitoring \(self.settings.folders.count) folders.")
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshSettings()
        }
    }

    deinit {
        refreshTimer?.invalidate()
    }

    private func refreshSettings() {
        let updated = MenuSettings.load()
        if settings.folders != updated.folders {
            finder.directoryURLs = updated.folders
        }
        settings = updated
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        Self.logger.debug("Finder requested menu type \(menuKind.rawValue).")
        guard menuKind == .contextualMenuForItems, let url = selectedMediaURL else { return nil }

        let submenu = NSMenu(title: "MediaInfo")
        submenu.autoenablesItems = false
        let fields = settings.fields
        if !fields.isEmpty {
            let summary = reader.summary(for: url)
            for (index, field) in MenuField.allCases.enumerated() where fields.contains(field) {
                guard let value = summary[field] else { continue }
                let row = NSMenuItem(
                    title: "\(field.title): \(value)",
                    action: #selector(copyField(_:)),
                    keyEquivalent: ""
                )
                row.indentationLevel = 1
                row.target = self
                row.tag = index
                submenu.addItem(row)
            }
        }

        let details = NSMenuItem(
            title: String(localized: "Open in MediaInfo"),
            action: #selector(openDetails),
            keyEquivalent: ""
        )
        details.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.controlAccentColor]))
        if #available(macOS 27, *) {
            details.preferredImageVisibility = .visible
        }
        details.target = self
        submenu.addItem(details)

        let item = NSMenuItem(title: "MediaInfo", action: nil, keyEquivalent: "")
        item.submenu = submenu
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }

    private var selectedMediaURL: URL? {
        guard let urls = finder.selectedItemURLs(), urls.count == 1,
              let url = urls.first, MenuSettings.isMediaFile(url)
        else { return nil }
        return url
    }

    @objc private func copyField(_ sender: NSMenuItem) {
        let fields = MenuField.allCases
        guard fields.indices.contains(sender.tag), let url = selectedMediaURL,
              let value = reader.summary(for: url)[fields[sender.tag]]
        else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    @objc private func openDetails() {
        guard let url = selectedMediaURL else { return }

        let app = Bundle(for: FinderSync.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
            guard let error else { return }
            Self.logger.error(
                "Could not open media details: \(error.localizedDescription, privacy: .private)"
            )
        }
    }
}

private final class MenuReader {
    private final class CachedSummary {
        let fields: [MenuField: String]

        init(_ fields: [MenuField: String]) {
            self.fields = fields
        }
    }

    private let worker = DispatchQueue(label: "dev.mediainfoext.menu-reader", qos: .userInitiated)
    private let available = DispatchSemaphore(value: 1)
    private let cache = NSCache<NSString, CachedSummary>()

    init() {
        cache.countLimit = 64
    }

    func summary(for url: URL) -> [MenuField: String] {
        // Finder needs the menu synchronously; allow only one pending read and cap its wait.
        guard available.wait(timeout: .now()) == .success else { return [:] }
        let result = OSAllocatedUnfairLock(initialState: [MenuField: String]())
        let finished = DispatchSemaphore(value: 0)

        worker.async { [self] in
            defer {
                available.signal()
                finished.signal()
            }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            guard let values = try? url.resourceValues(forKeys: [
                .volumeIsLocalKey, .isUbiquitousItemKey, .fileSizeKey, .contentModificationDateKey
            ]), values.volumeIsLocal == true, values.isUbiquitousItem != true else { return }

            let key = values.contentModificationDate.flatMap { modified in
                values.fileSize.map { size in
                    "\(url.path)|\(size)|\(modified.timeIntervalSinceReferenceDate)" as NSString
                }
            }
            if let key, let cached = cache.object(forKey: key) {
                result.withLock { $0 = cached.fields }
            } else if let fields = try? MediaReader.summary(url) {
                if let key { cache.setObject(CachedSummary(fields), forKey: key) }
                result.withLock { $0 = fields }
            }
        }

        guard finished.wait(timeout: .now() + .milliseconds(120)) == .success else { return [:] }
        return result.withLock { $0 }
    }
}
