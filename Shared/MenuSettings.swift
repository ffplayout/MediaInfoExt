import Darwin
import Foundation
import UniformTypeIdentifiers

enum MenuField: String, Codable, CaseIterable, Identifiable {
    case container, duration, videoCodec, dimensions, frameRate, hdr
    case audioCodec, channels, sampleRate, bitRate, subtitles

    static let defaults: Set<Self> = [.container, .duration, .videoCodec, .dimensions, .frameRate, .audioCodec, .channels]
    var id: String { rawValue }

    var title: String {
        switch self {
        case .container: String(localized: "Container")
        case .duration: String(localized: "Duration")
        case .videoCodec: String(localized: "Video Codec")
        case .dimensions: String(localized: "Resolution")
        case .frameRate: String(localized: "Frame Rate")
        case .hdr: String(localized: "HDR")
        case .audioCodec: String(localized: "Audio Codec")
        case .channels: String(localized: "Audio Channels")
        case .sampleRate: String(localized: "Sample Rate")
        case .bitRate: String(localized: "Overall Bitrate")
        case .subtitles: String(localized: "Subtitle Tracks")
        }
    }
}

struct MenuSettings: Codable, Equatable {
    var fields = MenuField.defaults
    var folderPaths: [String] = []

    static let defaultFolders: [URL] = {
        // Foundation can report the app container as the home directory of a sandboxed process.
        let accountHome = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        let home = URL(fileURLWithPath: accountHome ?? NSHomeDirectory(), isDirectory: true)
        return ["Movies", "Music", "Downloads"].map { home.appendingPathComponent($0, isDirectory: true) }
    }()

    var folders: Set<URL> {
        Set(Self.defaultFolders + folderPaths.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    static var sharedFile: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MediaInfoAppGroup") as? String,
              !group.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }

        return container.appendingPathComponent("MenuSettings.json")
    }

    static func load() -> Self {
        guard let url = sharedFile, let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return settings
    }

    func save() throws {
        guard let url = Self.sharedFile else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func isMediaFile(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath else { return false }
        let ext = url.pathExtension.lowercased()
        if ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mxf", "mpg", "mpeg", "mts", "m2ts", "ts",
            "3gp", "asf", "wmv", "vob", "ogv", "wav", "wave", "mp3", "m4a", "m4b", "aac",
            "aiff", "aif", "aifc", "caf", "flac", "opus", "ogg", "oga", "mka", "ac3", "eac3",
            "dts", "ape", "wv", "wma"].contains(ext) {
            return true
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audiovisualContent)
    }
}
