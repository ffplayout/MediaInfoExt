import Darwin
import Foundation

@main
struct VerifyRuntime {
    static func main() throws {
        let arguments = CommandLine.arguments
        let library = arguments[1]
        let sample = URL(fileURLWithPath: arguments[2])
        guard let handle = dlopen(library, RTLD_NOW) else {
            if let error = dlerror() {
                fputs("error: \(String(cString: error))\n", stderr)
            }
            exit(1)
        }
        defer { dlclose(handle) }

        try wave().write(to: sample)
        let summary = try MediaReader.summary(sample)
        let report = try MediaReader.report(sample)
        guard summary[.container] == "Wave", summary[.audioCodec] == "PCM",
              summary[.channels] == "1", report.tracks.count == 2
        else {
            fputs("error: The packaged library did not read the PCM fixture as expected.\n", stderr)
            exit(1)
        }
        print("Verified metadata with packaged libmediainfo.")
    }

    private static func wave() -> Data {
        let sampleRate: UInt32 = 8_000
        let sampleCount = sampleRate
        var data = Data()

        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        append(36 + sampleCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // Mono
        append(sampleRate)
        append(sampleRate)
        append(UInt16(1))
        append(UInt16(8))
        data.append(contentsOf: "data".utf8)
        append(sampleCount)
        data.append(Data(repeating: 128, count: Int(sampleCount)))
        return data
    }
}
