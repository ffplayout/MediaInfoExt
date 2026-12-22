import Darwin
import Foundation

struct MediaReport {
    struct Track: Identifiable {
        let id: Int
        let title: String
        let fields: [Field]
    }

    struct Field: Identifiable {
        let id: String
        let value: String
    }

    let json: String
    let tracks: [Track]

    init(json: String) throws {
        self.json = json
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let media = root["media"] as? [String: Any],
              let rawTracks = media["track"] as? [[String: Any]],
              !rawTracks.isEmpty
        else { throw MediaReader.Failure.unreadable }

        var counts: [String: Int] = [:]
        tracks = rawTracks.enumerated().map { index, track in
            let type = track["@type"] as? String ?? ""
            let count = counts[type, default: 0] + 1
            counts[type] = count
            let title = switch type {
            case "General": String(localized: "General")
            case "Video": String(localized: "Video \(count)")
            case "Audio": String(localized: "Audio \(count)")
            case "Text": String(localized: "Subtitles \(count)")
            case "Image": String(localized: "Image \(count)")
            case "Menu": String(localized: "Menu \(count)")
            case "Other": String(localized: "Other \(count)")
            case "": String(localized: "Track \(count)")
            default: "\(type) \(count)"
            }
            return Track(id: index, title: title, fields: Self.fields(in: track.filter { $0.key != "@type" }))
        }
    }

    private static func fields(in values: [String: Any], prefix: String = "") -> [Field] {
        values.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.flatMap { key in
            let path = prefix + key
            if let nested = values[key] as? [String: Any] {
                return fields(in: nested, prefix: path + " / ")
            }
            if let string = values[key] as? String {
                return [Field(id: path, value: string)]
            }
            if let number = values[key] as? NSNumber {
                return [Field(id: path, value: number.stringValue)]
            }
            if let value = values[key],
               JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
               let string = String(data: data, encoding: .utf8) {
                return [Field(id: path, value: string)]
            }
            return []
        }
    }
}

enum MediaReader {
    enum Failure: LocalizedError {
        case unreadable

        var errorDescription: String? {
            String(localized: "The file could not be read or contains no recognized media tracks.")
        }
    }

    static func summary(_ url: URL) throws -> [MenuField: String] {
        try withFile(url) { handle in
            func value(_ stream: MediaInfo_stream_C, _ field: String) -> String? {
                guard let result = MediaInfo_Get(handle, stream, 0, wide(field), MediaInfo_Info_Text, MediaInfo_Info_Name)
                else { return nil }
                let text = string(result).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }

            var fields: [MenuField: String] = [:]
            fields[.container] = value(MediaInfo_Stream_General, "Format")
            if let milliseconds = value(MediaInfo_Stream_General, "Duration").flatMap(Double.init),
               milliseconds.isFinite, milliseconds >= 0, milliseconds < Double(Int.max) {
                let seconds = Int(milliseconds / 1000)
                fields[.duration] = seconds >= 3600
                    ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                    : String(format: "%d:%02d", seconds / 60, seconds % 60)
            }
            fields[.videoCodec] = value(MediaInfo_Stream_Video, "Format")
            if let width = value(MediaInfo_Stream_Video, "Width"), let height = value(MediaInfo_Stream_Video, "Height") {
                fields[.dimensions] = "\(width) × \(height)"
            }
            if let fps = value(MediaInfo_Stream_Video, "FrameRate").flatMap(Double.init), fps.isFinite {
                fields[.frameRate] = "\(fps.formatted(.number.precision(.fractionLength(0...3)))) fps"
            }
            fields[.hdr] = value(MediaInfo_Stream_Video, "HDR_Format")
            fields[.audioCodec] = value(MediaInfo_Stream_Audio, "Format")
            fields[.channels] = value(MediaInfo_Stream_Audio, "Channel(s)")
            if let rate = value(MediaInfo_Stream_Audio, "SamplingRate").flatMap(Double.init), rate.isFinite {
                fields[.sampleRate] = "\((rate / 1000).formatted(.number.precision(.fractionLength(0...3)))) kHz"
            }
            if let rate = value(MediaInfo_Stream_General, "OverallBitRate").flatMap(Double.init), rate.isFinite {
                fields[.bitRate] = "\((rate / 1000).formatted(.number.precision(.fractionLength(0)))) kbit/s"
            }
            if let count = value(MediaInfo_Stream_General, "TextCount"), let tracks = Int(count), tracks > 0 {
                fields[.subtitles] = count
            }
            return fields
        }
    }

    static func report(_ url: URL) throws -> MediaReport {
        try withFile(url) { handle in
            try Task.checkCancellation()
            _ = MediaInfo_Option(handle, wide("Output"), wide("JSON"))
            _ = MediaInfo_Option(handle, wide("Complete"), wide("1"))
            guard let output = MediaInfo_Inform(handle, 0) else { throw Failure.unreadable }
            try Task.checkCancellation()
            return try MediaReport(json: string(output))
        }
    }

    private static func withFile<T>(_ url: URL, read: (UnsafeMutableRawPointer) throws -> T) throws -> T {
        // ZenLib converts Unicode paths to filesystem bytes using the thread's C locale.
        let utf8Locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil)
        let previousLocale = utf8Locale.flatMap { uselocale($0) }
        defer {
            if let utf8Locale {
                _ = uselocale(previousLocale)
                freelocale(utf8Locale)
            }
        }

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = MediaInfo_New()
        else { throw Failure.unreadable }
        defer { MediaInfo_Delete(handle) }

        let opened = MediaInfo_Open(handle, wide(url.path))
        guard opened > 0 else { throw Failure.unreadable }
        defer { MediaInfo_Close(handle) }

        guard let format = MediaInfo_Get(handle, MediaInfo_Stream_General, 0, wide("Format"), MediaInfo_Info_Text, MediaInfo_Info_Name),
              format.pointee != 0
        else { throw Failure.unreadable }

        return try read(handle)
    }

    // On macOS, the library's wide-character API uses 32-bit Unicode code points.
    private static func wide(_ string: String) -> [wchar_t] {
        string.unicodeScalars.map { wchar_t($0.value) } + [0]
    }

    private static func string(_ characters: UnsafePointer<wchar_t>) -> String {
        var scalars = String.UnicodeScalarView()
        var cursor = characters
        while cursor.pointee != 0 {
            scalars.append(Unicode.Scalar(UInt32(bitPattern: cursor.pointee)) ?? "\u{FFFD}")
            cursor = cursor.advanced(by: 1)
        }
        return String(scalars)
    }

}
