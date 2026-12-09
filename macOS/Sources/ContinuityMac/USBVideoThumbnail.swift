import AVFoundation
import ImageIO

enum USBVideoThumbnail {
    static func frame(filename: String, size: Int64,
                      read: (Int64, Int) throws -> Data) -> CGImage? {
        let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
        guard ["mp4", "mov", "m4v", "3gp", "3g2"].contains(ext) else { return nil }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sample = directory.appendingPathComponent("thumbnail.\(ext)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data().write(to: sample)
            try writeSample(to: sample, size: size, read: read)

            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: sample))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 240, height: 240)
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 1)
            if let image = try? generator.copyCGImage(at: .zero, actualTime: nil) { return image }
            return softwareFrame(at: sample)
        } catch {
            return nil
        }
    }

    private static func softwareFrame(at url: URL) -> CGImage? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let decoder = Process()
        decoder.executableURL = URL(fileURLWithPath: executable)
        decoder.arguments = ["-nostdin", "-v", "error", "-i", url.path, "-map", "0:v:0", "-frames:v", "1",
                             "-vf", "scale=240:240:force_original_aspect_ratio=decrease",
                             "-f", "image2pipe", "-c:v", "mjpeg", "-"]
        let output = Pipe()
        decoder.standardOutput = output
        decoder.standardError = FileHandle.nullDevice
        do {
            try decoder.run()
            let bytes = try output.fileHandleForReading.readToEnd()
            decoder.waitUntilExit()
            guard decoder.terminationStatus == 0, let bytes,
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        } catch {
            if decoder.isRunning { decoder.terminate() }
            return nil
        }
    }

    // Preserve the movie's byte offsets in a sparse file. The metadata and early
    // media data are enough to decode an opening frame in a typical phone video.
    static func writeSample(to url: URL, size: Int64, read: (Int64, Int) throws -> Data) throws {
        guard size >= 8 else { throw CocoaError(.fileReadCorruptFile) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(size))
        var mediaBudget = 2 * 1024 * 1024
        var metadataBudget = 4 * 1024 * 1024
        var offset: Int64 = 0
        var foundMovie = false
        var foundMedia = false
        var remainingBoxes = 128

        while size - offset >= 8, remainingBoxes > 0 {
            remainingBoxes -= 1
            let header = try read(offset, Int(min(16, size - offset)))
            guard header.count >= 8 else { throw CocoaError(.fileReadCorruptFile) }
            let shortSize = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let type = String(decoding: header[4..<8], as: UTF8.self)
            let boxSize: UInt64
            switch shortSize {
            case 0: boxSize = UInt64(size - offset)
            case 1:
                guard header.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
                boxSize = header[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            default: boxSize = shortSize
            }
            let headerLength = shortSize == 1 ? 16 : 8
            guard boxSize >= headerLength, boxSize <= size - offset else { throw CocoaError(.fileReadCorruptFile) }

            let count: Int
            switch type {
            case "ftyp", "moov", "moof":
                guard boxSize <= metadataBudget else { throw CocoaError(.fileReadTooLarge) }
                count = Int(boxSize)
                metadataBudget -= count
                if type == "moov" { foundMovie = true }
            case "mdat":
                let mediaBytes = min(Int(boxSize) - headerLength, mediaBudget)
                count = headerLength + mediaBytes
                mediaBudget -= mediaBytes
                foundMedia = foundMedia || mediaBytes > 0
            default:
                count = headerLength
            }

            try file.seek(toOffset: UInt64(offset))
            let prefix = header.prefix(count)
            try file.write(contentsOf: prefix)
            var written = prefix.count
            while written < count {
                let length = min(count - written, 512 * 1024)
                let chunk = try read(offset + Int64(written), length)
                guard chunk.count == length else { throw CocoaError(.fileReadCorruptFile) }
                try file.write(contentsOf: chunk)
                written += chunk.count
            }
            offset += Int64(boxSize)
            if foundMovie && foundMedia { return }
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}
