import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum PhoneAlbum: String, CaseIterable, Identifiable, Sendable {
    case camera = "Camera"
    case screenshots = "Screenshots"

    var id: Self { self }

    var folders: [[String]] {
        switch self {
        case .camera: return [["DCIM", "Camera"]]
        case .screenshots: return [["DCIM", "Screenshots"], ["Pictures", "Screenshots"]]
        }
    }
}

struct PhonePhoto: Identifiable {
    let path: [String]
    let thumbnail: CGImage?
    let fileInfo: USBPhoneStorage.FileInfo?
    var id: Data { Data(path.joined(separator: "/").utf8) }
    var name: String { path.last ?? "" }
    var fileType: UTType? { UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension) }
}

@MainActor
final class PhoneGallery: ObservableObject {
    private static let batchSize = 16

    @Published private(set) var photos: [PhonePhoto] = []
    @Published private(set) var total = 0
    @Published private(set) var activity: String?
    @Published private(set) var message: String?
    @Published private(set) var choosingDestination = false

    private var device: USBPhoneStorage.Device?
    private var paths: [[String]] = []
    var busy: Bool { activity != nil || choosingDestination }

    func refresh(_ album: PhoneAlbum) {
        guard !busy else { return }
        activity = "Reading phone photos…"
        message = nil
        photos = []
        paths = []
        total = 0
        device = nil
        Task {
            defer { activity = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let device = try storage.discover()
                    let paths = try Self.findPhotos(in: album, storage: storage, device: device)
                    return (storage, device, paths)
                }.value
                let (storage, device, paths) = result
                self.device = device
                self.paths = paths
                total = paths.count
                try await appendBatch(storage: storage, device: device)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func loadMore() {
        guard !busy, let device, photos.count < total else { return }
        activity = "Loading more photos…"
        message = nil
        Task {
            defer { activity = nil }
            do {
                try await appendBatch(storage: USBPhoneStorage(), device: device)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func appendBatch(storage: USBPhoneStorage, device: USBPhoneStorage.Device) async throws {
        let batch = Array(paths.dropFirst(photos.count).prefix(Self.batchSize))
        guard !batch.isEmpty else { return }
        let loaded = try await Task.detached(priority: .userInitiated) {
            let current = try storage.discover()
            guard current.serial == device.serial else { throw USBPhoneStorage.Failure.phoneUnavailable }
            return batch.map { Self.loadPhoto($0, storage: storage, device: current) }
        }.value
        photos.append(contentsOf: loaded)
    }

    nonisolated private static func findPhotos(
        in album: PhoneAlbum, storage: USBPhoneStorage, device: USBPhoneStorage.Device
    ) throws -> [[String]] {
        var result: [[String]] = []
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
            result += images.map { folder + [$0.name] }
        }
        return result.sorted {
            ($0.last ?? "").localizedStandardCompare($1.last ?? "") == .orderedDescending
        }
    }

    nonisolated private static func loadPhoto(
        _ path: [String], storage: USBPhoneStorage, device: USBPhoneStorage.Device
    ) -> PhonePhoto {
        let info = try? storage.fileInfo(path, on: device)
        var thumbnail: CGImage?
        if let info, let data = try? storage.previewData(path, on: device, size: info.size),
           let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
            ] as CFDictionary
            thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }
        return PhonePhoto(path: path, thumbnail: thumbnail, fileInfo: info)
    }

    func chooseDestination(_ selection: [PhonePhoto]) {
        guard !busy, let device, !selection.isEmpty else { return }
        choosingDestination = true
        let panel = NSOpenPanel()
        panel.title = "Copy Photos from Phone"
        panel.prompt = "Copy Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        let selectedPaths = selection.map(\.path)
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingDestination = false
            if response == .OK, let destination = panel.url {
                self.copy(selectedPaths, from: device, to: destination)
            }
        }
    }

    private func copy(_ paths: [[String]], from device: USBPhoneStorage.Device, to destination: URL) {
        activity = "Copying photos…"
        message = nil
        Task {
            defer { activity = nil }
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { () throws -> (Int, String?) in
                    let storage = try USBPhoneStorage()
                    let current = try storage.discover()
                    guard current.serial == device.serial else { throw USBPhoneStorage.Failure.phoneUnavailable }
                    var copied = 0
                    for path in paths {
                        do {
                            _ = try storage.copy(path, on: current, to: destination)
                            copied += 1
                        } catch {
                            return (copied, error.localizedDescription)
                        }
                    }
                    return (copied, nil)
                }.value
                message = ["Copied \(outcome.0) of \(paths.count) photos to \(destination.lastPathComponent).", outcome.1]
                    .compactMap { $0 }.joined(separator: " ")
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
