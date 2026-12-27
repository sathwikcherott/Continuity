import AppKit
import ContinuityCore
import ImageIO
import SwiftUI

final class PhoneFilesPresentation: ObservableObject {
    @Published var isPresented = false
}

private struct PhoneFolder {
    let device: USBPhoneStorage.Device?
    let path: [String]
    let entries: [USBPhoneStorage.Entry]
}

@MainActor
private final class PhoneFilesModel: ObservableObject {
    @Published private(set) var folder: PhoneFolder?
    @Published private(set) var activity: String?
    @Published private(set) var error: String?
    @Published private(set) var savedFile: URL?
    @Published private(set) var choosingDestination = false

    weak var server: ContinuityServer?
    @Published private(set) var wireless = false

    func use(_ server: ContinuityServer?) {
        self.server = server
        wireless = server != nil
        folder = nil
        thumbnails.removeAll()
        refresh()
    }

    private func storageError(_ result: StorageResult) -> String {
        switch result {
        case .denied: return "On your phone, open Continuity → Device details → Wireless Files and allow file access. Then click Refresh."
        case .busy: return "Another transfer is in progress. Try again when it finishes."
        default: return "Couldn’t access this item. Check the phone connection and file permissions, then refresh."
        }
    }

    var busy: Bool { activity != nil || choosingDestination }
    private var thumbnails: [String: CGImage] = [:]
    private let thumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Continuity.PhoneFileThumbnails"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    func cachedThumbnail(for path: [String]) -> CGImage? {
        thumbnails[path.joined(separator: "/")]
    }

    func loadThumbnail(for path: [String], on device: USBPhoneStorage.Device, completion: @escaping (CGImage?) -> Void) {
        let key = path.joined(separator: "/")
        if let cached = thumbnails[key] {
            completion(cached)
            return
        }
        thumbnailQueue.addOperation {
            let image: CGImage? = autoreleasepool {
                guard let storage = try? USBPhoneStorage(),
                      let info = try? storage.fileInfo(path, on: device),
                      info.size > 0, info.size <= 16 * 1024 * 1024,
                      let data = try? storage.previewData(path, on: device, size: info.size),
                      !data.isEmpty else { return nil }
                return galleryPreviewImage(data, maxDimension: 64)
            }
            DispatchQueue.main.async { [weak self] in
                if let image {
                    self?.thumbnails[key] = image
                }
                completion(image)
            }
        }
    }

    func refresh() {
        load(folder?.path ?? [], discover: true)
    }

    func goBack() {
        guard let folder, !folder.path.isEmpty else { return }
        load(Array(folder.path.dropLast()))
    }

    func open(_ entry: USBPhoneStorage.Entry) {
        guard let folder, entry.isDirectory else { return }
        load(folder.path + [entry.name])
    }

    private func load(_ path: [String], discover: Bool = false) {
        guard !busy else { return }
        let previous = folder?.device
        activity = "Reading phone files…"
        error = nil
        savedFile = nil
        Task {
            defer { activity = nil }
            do {
                if wireless {
                    guard let server else { error = "Reconnect your phone and refresh."; return }
                    let result = await server.requestStorage(path: path)
                    guard case .folder(let items) = result else {
                        error = storageError(result)
                        if discover { folder = nil }
                        return
                    }
                    let entries = await Task.detached(priority: .userInitiated) {
                        items.map { USBPhoneStorage.Entry(name: $0.name, isDirectory: $0.isDirectory) }
                            .sorted { a, b in
                                if a.isDirectory != b.isDirectory { return a.isDirectory }
                                return a.name.localizedStandardCompare(b.name) == .orderedAscending
                            }
                    }.value
                    folder = PhoneFolder(device: nil, path: path, entries: entries)
                    return
                }
                folder = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let device = try (discover ? nil : previous) ?? storage.discover()
                    let target = previous?.serial == device.serial ? path : []
                    return PhoneFolder(device: device, path: target, entries: try storage.list(target, on: device))
                }.value
            } catch {
                if discover { folder = nil }
                self.error = error.localizedDescription
            }
        }
    }

    func chooseDestination(for entry: USBPhoneStorage.Entry) {
        guard !busy, !entry.isDirectory, let folder else { return }
        guard let device = folder.device else {
            guard let server else { error = "Reconnect your phone and refresh."; return }
            activity = "Copying \(entry.name) to Downloads / Continuity…"
            savedFile = nil
            error = nil
            Task {
                defer { activity = nil }
                let result = await server.requestStorage(path: folder.path + [entry.name], copy: true)
                if case .saved(let name) = result {
                    savedFile = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?
                        .appendingPathComponent("Continuity").appendingPathComponent(name)
                } else {
                    error = storageError(result)
                }
            }
            return
        }
        choosingDestination = true
        let panel = NSOpenPanel()
        panel.title = "Copy from Phone"
        panel.prompt = "Copy Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingDestination = false
            guard response == .OK, let destination = panel.url else { return }
            self.copy(folder.path + [entry.name], on: device, to: destination)
        }
    }

    private func copy(_ path: [String], on device: USBPhoneStorage.Device, to destination: URL) {
        activity = "Copying \(path.last ?? "file")…"
        savedFile = nil
        error = nil
        Task {
            defer { activity = nil }
            do {
                savedFile = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let current = try storage.discover()
                    guard current.serial == device.serial else {
                        throw USBPhoneStorage.Failure.unreadableFile
                    }
                    return try storage.copy(path, on: current, to: destination)
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct PhoneFilesView: View {
    @StateObject private var model = PhoneFilesModel()
    @ObservedObject var connection: MacModel
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                GoogleIconBadge(systemImage: "folder.fill", tone: .primary, size: 40, iconSize: 18, circular: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phone Files").font(.title3.weight(.semibold))
                    Text(model.wireless ? "Paired connection • Copies save to Downloads / Continuity." : "Browse shared storage and copy files over USB.")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                Spacer()
                if model.wireless || connection.wirelessFilesAvailable {
                    Button(model.wireless ? "Use USB" : "Use paired connection") {
                        model.use(model.wireless ? nil : connection.server)
                    }
                    .disabled(model.busy)
                }
                Button("Done", action: close)
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
            }

            HStack(spacing: 10) {
                Button(action: model.goBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(GoogleTheme.surfaceTonal(for: colorScheme), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to parent folder")
                .disabled(model.busy || model.folder?.path.isEmpty != false)

                Text((["Shared storage"] + (model.folder?.path ?? [])).joined(separator: "  ›  "))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
                    .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                    .disabled(model.busy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .googleCard(tonal: true, cornerRadius: 14)

            folderContents

            if let activity = model.activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activity).lineLimit(1)
                }
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            } else if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(GoogleTheme.foreground(.error, for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let saved = model.savedFile {
                HStack {
                    Label("Copied \(saved.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(GoogleTheme.foreground(.connected, for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                }
            }
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 450)
        .background(GoogleTheme.canvas(for: colorScheme))
        .interactiveDismissDisabled(model.busy)
        .onAppear { model.use(connection.wirelessFilesAvailable ? connection.server : nil) }
    }

    @ViewBuilder
    private var folderContents: some View {
        if let folder = model.folder, !folder.entries.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(folder.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().opacity(0.5) }
                        if entry.isDirectory {
                            Button { model.open(entry) } label: {
                                HStack(spacing: 12) {
                                    GoogleIconBadge(systemImage: "folder.fill", tone: .primary, size: 32, iconSize: 14, circular: false)
                                    Text(entry.name)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            PhoneFileRow(
                                entry: entry,
                                path: folder.path + [entry.name],
                                device: folder.device,
                                model: model
                            ) {
                                model.chooseDestination(for: entry)
                            }
                        }
                    }
                }
            }
            .googleCard(cornerRadius: 16)
            .disabled(model.busy)
        } else {
            Text(model.folder != nil ? "This folder is empty." : model.activity == nil ? "No folder open." : "")
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .googleCard(cornerRadius: 16)
        }
    }
}

private final class PhoneFileRowState: ObservableObject {
    @Published var isHovered = false
    @Published var thumbnail: CGImage?
}

private struct PhoneFileRow: View {
    let entry: USBPhoneStorage.Entry
    let path: [String]
    let device: USBPhoneStorage.Device?
    let model: PhoneFilesModel
    let onCopy: () -> Void
    @StateObject private var state = PhoneFileRowState()
    @Environment(\.colorScheme) private var colorScheme

    private var fileExtension: String {
        URL(fileURLWithPath: entry.name).pathExtension.lowercased()
    }

    private var isImage: Bool {
        ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tiff"].contains(fileExtension)
    }

    private var isVideo: Bool {
        ["mp4", "mov", "mkv", "webm", "m4v", "3gp"].contains(fileExtension)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let thumbnail = state.thumbnail ?? model.cachedThumbnail(for: path) {
                Image(decorative: thumbnail, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                GoogleIconBadge(
                    systemImage: isVideo ? "play.rectangle.fill" : isImage ? "photo.fill" : "doc.fill",
                    tone: .neutral,
                    size: 32,
                    iconSize: 14,
                    circular: false
                )
            }
            Text(entry.name)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if state.isHovered || device == nil {
                Button(action: onCopy) {
                    Label("Copy", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                .help("Copy \(entry.name) to Mac")
                .accessibilityLabel("Copy \(entry.name) to Mac")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(state.isHovered ? GoogleTheme.surfaceTonal(for: colorScheme).opacity(0.45) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            state.isHovered = hovering
        }
        .task(id: "\(device?.serial ?? "paired"):\(path.joined(separator: "/"))") {
            guard let device, isImage else { return }
            if let cached = model.cachedThumbnail(for: path) {
                state.thumbnail = cached
                return
            }
            model.loadThumbnail(for: path, on: device) { image in
                state.thumbnail = image
            }
        }
    }
}
