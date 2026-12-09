import Foundation

public final class TemporaryVideo {
    public let directory: URL
    public private(set) var url: URL?

    public init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Continuity-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func use(filename: String) {
        guard filename == URL(fileURLWithPath: filename).lastPathComponent,
              !filename.hasPrefix(".") else { return }
        url = directory.appendingPathComponent(filename)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
