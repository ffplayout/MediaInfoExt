import AppKit
import FinderSync
import os

final class FinderSync: FIFinderSync {
    private struct MonitoredFolder {
        let appBookmark: Data
        let access: FolderAccess
    }

    private static let folderBookmarkKey = "FinderFolderBookmarks"
    private static let logger = Logger(subsystem: "dev.mediainfoext", category: "Finder")
    private let finder = FIFinderSyncController.default()
    private let reader = MenuReader()
    private var copyValues: [Int: String] = [:]
    private var nextCopyTag = 1
    private var activeFolders: [String: MonitoredFolder] = [:]
    private var settings = MenuSettings()
    private var refreshTimer: Timer?

    override init() {
        super.init()
        refreshSettings()
        Self.logger.notice("Monitoring \(self.finder.directoryURLs.count) folders.")
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshSettings()
        }
    }

    deinit {
        refreshTimer?.invalidate()
    }

    private func refreshSettings() {
        settings = MenuSettings.load()
        let bookmarks = settings.folderBookmarks ?? [:]
        let defaults = UserDefaults.standard
        let stored = defaults.dictionary(forKey: Self.folderBookmarkKey) as? [String: [String: Data]] ?? [:]
        var updatedStored = stored.filter { path, record in
            bookmarks[path] != nil && record["app"] == bookmarks[path]
        }

        var updatedFolders: [String: MonitoredFolder] = [:]
        for path in settings.folderPaths {
            guard let bookmark = bookmarks[path] else { continue }
            if let existing = activeFolders[path], existing.appBookmark == bookmark {
                updatedFolders[path] = existing
                continue
            }

            let saved = updatedStored[path]?["finder"]
            let persistent = saved.flatMap { try? FolderAccess(bookmark: $0, persistent: true) }
            let handoff = settings.folderHandoffs?[path]
            guard let access = persistent ?? handoff.flatMap({ try? FolderAccess(bookmark: $0, persistent: false) })
            else { continue }

            updatedFolders[path] = MonitoredFolder(appBookmark: bookmark, access: access)
            // App-scoped bookmarks belong to their creator. Save a separate one for Finder.
            if persistent == nil || access.isStale,
               let finderBookmark = try? FolderAccess.persistentBookmark(for: access.url) {
                updatedStored[path] = ["app": bookmark, "finder": finderBookmark]
            }
        }

        activeFolders = updatedFolders
        if updatedStored != stored { defaults.set(updatedStored, forKey: Self.folderBookmarkKey) }
        let folders = Set(MenuSettings.defaultFolders + activeFolders.values.map { $0.access.url })
        if finder.directoryURLs != folders { finder.directoryURLs = folders }
    }

    private func folderAccess(for url: URL) -> FolderAccess? {
        let filePath = url.standardizedFileURL.path
        return activeFolders.values.lazy.map(\.access).first { access in
            let folderPath = access.url.standardizedFileURL.path
            return filePath.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/")
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        Self.logger.debug("Finder requested menu type \(menuKind.rawValue).")
        guard menuKind == .contextualMenuForItems, let url = selectedMediaURL else { return nil }

        let submenu = NSMenu(title: "MediaInfo")
        submenu.autoenablesItems = false
        let fields = settings.fields
        if !fields.isEmpty {
            let summary = reader.summary(for: url, folder: folderAccess(for: url))
            for field in MenuField.allCases where fields.contains(field) {
                guard let value = summary[field] else { continue }
                let row = NSMenuItem(
                    title: "\(field.title): \(value)",
                    action: #selector(copyField(_:)),
                    keyEquivalent: ""
                )
                row.indentationLevel = 1
                row.target = self
                row.tag = nextCopyTag
                copyValues[nextCopyTag] = value
                nextCopyTag += 1
                submenu.addItem(row)
            }
        }

        // Keep recent menu snapshots so an action always copies what the menu displayed.
        if copyValues.count > 256 {
            let oldestTag = nextCopyTag - 256
            copyValues = copyValues.filter { $0.key >= oldestTag }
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
        guard let value = copyValues[sender.tag] else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    @objc private func openDetails() {
        guard let url = selectedMediaURL else { return }

        let app = Bundle(for: FinderSync.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = folderAccess(for: url)
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, error in
            defer { withExtendedLifetime(folder) {} }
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

    func summary(for url: URL, folder: FolderAccess?) -> [MenuField: String] {
        // Finder needs the menu synchronously; allow only one pending read and cap its wait.
        guard available.wait(timeout: .now()) == .success else { return [:] }
        let result = OSAllocatedUnfairLock(initialState: [MenuField: String]())
        let finished = DispatchSemaphore(value: 0)

        worker.async { [self] in
            defer {
                withExtendedLifetime(folder) {}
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
