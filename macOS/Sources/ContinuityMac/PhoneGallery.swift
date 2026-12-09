import AppKit
import ContinuityCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum PhoneAlbum: String, CaseIterable, Identifiable, Sendable {
    case all = "All Photos & Videos"
    case camera = "Camera"
    case screenshots = "Screenshots"

    var id: Self { self }

    var folders: [[String]] {
        switch self {
        case .all: return []
        case .camera: return [["DCIM", "Camera"]]
        case .screenshots: return [["DCIM", "Screenshots"], ["Pictures", "Screenshots"]]
        }
    }
}

@MainActor
final class PhonePhoto: ObservableObject, Identifiable {
    private struct Preview {
        let thumbnail: Data?
        let fileInfo: USBPhoneStorage.FileInfo
        let thumbnailAttempted: Bool
    }

    private static let previewQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Continuity phone thumbnails"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    let media: USBPhoneStorage.MediaItem
    nonisolated let id: Data
    @Published private var preview: Preview?
    private var request: BlockOperation?
    private var requestedDevice: USBPhoneStorage.Device?
    private var requestedThumbnail = false

    init(media: USBPhoneStorage.MediaItem) {
        self.media = media
        id = media.id
    }

    var name: String { media.path.last ?? "" }
    var isVideo: Bool { media.isVideo }
    var fileType: UTType? { UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension) }
    var fileInfo: USBPhoneStorage.FileInfo? { preview?.fileInfo }
    var thumbnail: NSImage? { preview?.thumbnail.flatMap(NSImage.init(data:)) }
    var thumbnailImage: CGImage? { preview?.thumbnail.flatMap { galleryPreviewImage($0, maxDimension: 240) } }

    func loadPreview(on device: USBPhoneStorage.Device?, includeThumbnail: Bool = true) {
        if let preview, !includeThumbnail || preview.thumbnailAttempted { return }
        if request != nil && requestedDevice == device && (!includeThumbnail || requestedThumbnail) { return }
        cancelPreview()
        guard let device else { return }

        let media = self.media
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let result = Self.readPreview(media, on: device, includeThumbnail: includeThumbnail) {
                operation?.isCancelled != false
            }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, self.request === operation else { return }
                self.preview = result
                self.request = nil
            }
        }
        requestedDevice = device
        requestedThumbnail = includeThumbnail
        request = operation
        Self.previewQueue.addOperation(operation)
    }

    func fullPreview(on device: USBPhoneStorage.Device?, using server: ContinuityServer?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if media.isVideo { return thumbnailImage }
        let media = self.media
        if let device {
            let cancellation = USBPreviewCancellation()
            let read = Task.detached {
                guard let storage = try? USBPhoneStorage(),
                      let info = try? storage.fileInfo(media.path, on: device, volume: media.volume),
                      !Task.isCancelled,
                      let bytes = try? storage.previewData(media.path, on: device, size: info.size, volume: media.volume,
                                                           cancellation: cancellation),
                      !Task.isCancelled else { return nil as CGImage? }
                return galleryPreviewImage(bytes, maxDimension: 1_600)
            }
            let image = await withTaskCancellationHandler {
                await read.value
            } onCancel: {
                cancellation.cancel()
                read.cancel()
            }
            if let image, !Task.isCancelled { return image }
        }
        if let id = media.phonePreviewID, let image = await phonePhotoPreview(id, using: server) { return image }
        return thumbnailImage
    }

    func videoPreview(on device: USBPhoneStorage.Device?) async -> TemporaryVideo? {
        guard media.isVideo, let device, !Task.isCancelled else { return nil }
        let media = self.media
        let cancellation = USBPreviewCancellation()
        let copy = Task.detached(priority: .userInitiated) { () -> TemporaryVideo? in
            guard let storage = try? USBPhoneStorage(), let buffer = try? TemporaryVideo(),
                  let file = try? storage.copy(media.path, on: device, to: buffer.directory,
                                               volume: media.volume, cancellation: cancellation),
                  !Task.isCancelled else { return nil }
            buffer.use(filename: file.lastPathComponent)
            return buffer.url == nil ? nil : buffer
        }
        return await withTaskCancellationHandler {
            await copy.value
        } onCancel: {
            cancellation.cancel()
            copy.cancel()
        }
    }

    func cancelPreview() {
        request?.cancel()
        request = nil
    }

    nonisolated private static func readPreview(_ media: USBPhoneStorage.MediaItem, on device: USBPhoneStorage.Device,
                                               includeThumbnail: Bool, isCancelled: @escaping () -> Bool) -> Preview? {
        guard let storage = try? USBPhoneStorage(),
              let info = try? storage.fileInfo(media.path, on: device, volume: media.volume) else { return nil }
        let image: CGImage?
        if !includeThumbnail || isCancelled() {
            image = nil
        } else if media.isVideo {
            image = USBVideoThumbnail.frame(filename: media.path.last ?? "", size: info.size) { offset, count in
                if isCancelled() { throw CancellationError() }
                return try storage.previewRange(media.path, on: device, volume: media.volume, offset: offset, count: count)
            }
        } else {
            let data = try? storage.previewData(media.path, on: device, size: info.size, volume: media.volume)
            image = data.flatMap { galleryPreviewImage($0, maxDimension: 240) }
        }
        let compressed = NSMutableData()
        if let image, let destination = CGImageDestinationCreateWithData(compressed, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: 0.72
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return Preview(thumbnail: compressed as Data, fileInfo: info, thumbnailAttempted: true)
            }
        }
        return Preview(thumbnail: nil, fileInfo: info, thumbnailAttempted: includeThumbnail)
    }
}

@MainActor
final class PhoneGallery: ObservableObject {
    @Published private var albums: [PhoneAlbum: [PhonePhoto]] = [:]
    @Published private(set) var activity: String?
    @Published private(set) var message: String?
    @Published private(set) var choosingDestination = false
    @Published private(set) var device: USBPhoneStorage.Device?

    let phonePreviews = PhonePreviewCache()
    private var cachedSerial: String?
    private var revision = 0
    var busy: Bool { activity != nil || choosingDestination }

    func photos(in album: PhoneAlbum) -> [PhonePhoto] { albums[album] ?? [] }
    func total(in album: PhoneAlbum) -> Int { albums[album]?.count ?? 0 }
    func hasLoaded(_ album: PhoneAlbum) -> Bool { albums[album] != nil }

    func updateDevice(_ current: USBPhoneStorage.Device?, paired: Bool, album: PhoneAlbum) {
        guard paired else {
            guard device != nil || cachedSerial != nil else { return }
            invalidate()
            device = nil
            cachedSerial = nil
            albums = [:]
            return
        }
        if device != current {
            invalidate()
            device = current
        }
        guard let current else { return }
        if cachedSerial != current.serial {
            albums = [:]
            cachedSerial = current.serial
        }
        loadIfNeeded(album)
    }

    private func invalidate() {
        revision += 1
        phonePreviews.reset()
        for entries in albums.values { entries.forEach { $0.cancelPreview() } }
        activity = nil
        message = nil
    }

    func loadIfNeeded(_ album: PhoneAlbum) {
        if albums[album] == nil { refresh(album) }
    }

    func refresh(_ album: PhoneAlbum) {
        guard !busy, let device else { return }
        let currentRevision = revision
        activity = "Reading phone photos…"
        message = nil
        Task {
            defer { if currentRevision == revision { activity = nil } }
            do {
                let media = try await Task.detached(priority: .utility) {
                    let storage = try USBPhoneStorage()
                    guard try storage.discover() == device else { throw USBPhoneStorage.Failure.phoneUnavailable }
                    let paths = try Self.findPhotos(in: album, storage: storage, device: device)
                    guard try storage.discover() == device else { throw USBPhoneStorage.Failure.phoneUnavailable }
                    return paths
                }.value
                guard currentRevision == revision else { return }
                let cached = Dictionary(uniqueKeysWithValues: photos(in: album).map { ($0.id, $0) })
                let entries = media.map { cached[$0.id] ?? PhonePhoto(media: $0) }
                albums[album] = entries
            } catch {
                guard currentRevision == revision else { return }
                message = error.localizedDescription
            }
        }
    }

    nonisolated private static func findPhotos(
        in album: PhoneAlbum, storage: USBPhoneStorage, device: USBPhoneStorage.Device
    ) throws -> [USBPhoneStorage.MediaItem] {
        if album == .all { return try storage.mediaIndex(on: device) }
        var result: [USBPhoneStorage.MediaItem] = []
        let root = try storage.list([], on: device)
        for folder in album.folders {
            guard root.contains(where: { $0.isDirectory && $0.name == folder.first }) else { continue }
            let parent = Array(folder.dropLast())
            let folders = try storage.list(parent, on: device)
            guard folders.contains(where: { $0.isDirectory && $0.name == folder.last }) else { continue }
            let images = try storage.list(folder, on: device).filter { entry in
                !entry.isDirectory && !entry.name.hasPrefix(".") &&
                UTType(filenameExtension: URL(fileURLWithPath: entry.name).pathExtension)?.conforms(to: .image) == true
            }
            result += images.map { USBPhoneStorage.MediaItem(path: folder + [$0.name]) }
        }
        return result.sorted {
            ($0.path.last ?? "").localizedStandardCompare($1.path.last ?? "") == .orderedDescending
        }
    }

    func chooseDestination(_ selection: [PhonePhoto]) {
        guard !busy, let device, !selection.isEmpty else { return }
        choosingDestination = true
        let panel = NSOpenPanel()
        panel.title = "Copy from Phone Gallery"
        panel.prompt = "Copy Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let selectedPaths = selection.map(\.media)
        let currentRevision = revision
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingDestination = false
            if currentRevision == self.revision, response == .OK, let destination = panel.url {
                self.copy(selectedPaths, from: device, to: destination)
            }
        }
    }

    private func copy(_ paths: [USBPhoneStorage.MediaItem], from device: USBPhoneStorage.Device, to destination: URL) {
        let currentRevision = revision
        activity = "Copying gallery items…"
        message = nil
        Task {
            defer { if currentRevision == revision { activity = nil } }
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { () throws -> (Int, String?) in
                    let storage = try USBPhoneStorage()
                    let current = try storage.discover()
                    guard current.serial == device.serial else { throw USBPhoneStorage.Failure.phoneUnavailable }
                    var copied = 0
                    for path in paths {
                        do {
                            _ = try storage.copy(path.path, on: current, to: destination, volume: path.volume)
                            copied += 1
                        } catch {
                            return (copied, error.localizedDescription)
                        }
                    }
                    return (copied, nil)
                }.value
                guard currentRevision == revision else { return }
                message = ["Copied \(outcome.0) of \(paths.count) items to \(destination.lastPathComponent).", outcome.1]
                    .compactMap { $0 }.joined(separator: " ")
            } catch {
                guard currentRevision == revision else { return }
                message = error.localizedDescription
            }
        }
    }
}
