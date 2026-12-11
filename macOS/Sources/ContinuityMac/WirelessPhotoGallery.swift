import AppKit
import ContinuityCore
import ImageIO
import SwiftUI

enum WirelessPhotoAccess {
    case unavailable, denied, allowed
}

@MainActor
private final class WirelessPhotoBrowser: ObservableObject {
    @Published var album: PhoneAlbum = .all
    @Published var selectedIDs: [String] = []
    @Published var photoPreview: PhotoPreviewSelection<String>?
    @Published var gridColumns = 1
    @Published private(set) var items: [RemotePhoto] = []
    @Published private(set) var next: Int?
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var message: String?

    var selected: RemotePhoto? { items.first { $0.id == selectedIDs.last } }
    var selectedItems: [RemotePhoto] { items.filter { selectedIDs.contains($0.id) } }

    let previews = PhonePreviewCache()
    private(set) var revision = 0

    func select(_ item: RemotePhoto) {
        if NSEvent.modifierFlags.contains(.command) {
            if let index = selectedIDs.firstIndex(of: item.id) {
                selectedIDs.remove(at: index)
            } else {
                selectedIDs.append(item.id)
            }
        } else {
            selectedIDs = [item.id]
        }
    }

    func moveSelection(direction: Int) {
        let currentIndex = selectedIDs.last.flatMap { id in items.firstIndex { $0.id == id } }
        guard let nextIndex = galleryMoveIndex(current: currentIndex, count: items.count, columns: gridColumns, direction: direction) else { return }
        selectedIDs = [items[nextIndex].id]
    }

    func reset() {
        revision += 1
        items = []
        next = nil
        selectedIDs = []
        photoPreview = nil
        message = nil
        loading = false
        saving = false
        previews.reset()
    }

    func load(using server: ContinuityServer?, offset: Int = 0, pages: Int = 1) async {
        guard !loading else { return }
        if offset == 0 { reset() }
        let current = revision
        let key: String = switch album {
            case .all: "all"
            case .camera: "camera"
            case .screenshots: "screenshots"
        }
        loading = true
        defer { if current == revision { loading = false } }

        var cursor = offset
        var seen = Set(items.map(\.id))
        for _ in 0..<pages {
            guard !Task.isCancelled else { return }
            let result = await server?.requestPhoto(.list(album: key, offset: cursor))
            guard !Task.isCancelled, current == revision else { return }
            guard result?.status == "ok", let incoming = result?.items else {
                message = result?.status == "denied" ? "Allow photo access in Continuity on your phone." : "Couldn’t load photos. Try refreshing."
                return
            }
            items.append(contentsOf: incoming.prefix(24).filter { seen.insert($0.id).inserted })
            next = result?.next.flatMap { $0 > cursor ? $0 : nil }
            message = nil
            guard let next else { return }
            cursor = next
        }
    }

    func save(using server: ContinuityServer?) async {
        guard let selected, !saving else { return }
        saving = true
        let current = revision
        let response = await server?.requestPhoto(.save(selected.id))
        guard current == revision else { return }
        saving = false
        switch response?.status {
        case "queued": message = "Save requested. The original goes to Downloads / Continuity."
        case "busy": message = "A download is already queued. Try again shortly."
        case "denied": message = "This item is no longer available to Continuity on your phone."
        default: message = "Couldn’t request the original. Try again."
        }
    }

    func copy(_ targets: [RemotePhoto], using server: ContinuityServer?) async {
        guard !targets.isEmpty else { return }
        var images: [(name: String, image: CGImage)] = []
        for target in targets {
            let full = target.video ? nil : await phonePhotoPreview(target.id, using: server)
            let fallback: CGImage?
            if let full {
                fallback = full
            } else if let cached = previews.cachedPreview(for: target.id) {
                fallback = cached
            } else {
                fallback = await previews.preview(for: target.id, using: server)
            }
            if let image = fallback {
                images.append((name: target.name, image: image))
            }
        }
        guard !images.isEmpty else {
            message = "Couldn’t load photo data to copy."
            return
        }
        PhotoPasteboard.copy(images)
        message = images.count == 1 ? "Copied \(images[0].name) to clipboard." : "Copied \(images.count) photos to clipboard."
    }
}

@MainActor
final class PhonePreviewCache {
    private let maxPreviewBytes = 20 * 1024 * 1024
    private var previews: [String: CGImage] = [:]
    private var previewOrder: [String] = []
    private var previewBytes = 0
    private var previewRequests = 0
    private var revision = 0

    func reset() {
        revision += 1
        previews.removeAll()
        previewOrder.removeAll()
        previewBytes = 0
    }

    func cachedPreview(for id: String) -> CGImage? { previews[id] }

    func preview(for id: String, using server: ContinuityServer?, inPreview: Bool = false) async -> CGImage? {
        let current = revision
        if let image = previews[id] { return image }
        let requestLimit = inPreview ? 4 : 3
        while previewRequests >= requestLimit {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            guard current == revision else { return nil }
            if let image = previews[id] { return image }
        }
        guard !Task.isCancelled, current == revision else { return nil }
        if let image = previews[id] { return image }
        previewRequests += 1
        defer { previewRequests -= 1 }
        guard let result = await server?.requestPhoto(.thumbnail(id)), result.status == "ok",
              !Task.isCancelled, current == revision,
              let data = result.thumbnail, data.count <= 16_000,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 192
              ] as CFDictionary) else { return nil }
        if let cached = previews[id] { return cached }
        let cost = image.bytesPerRow * image.height
        guard cost <= maxPreviewBytes else { return image }
        while previewBytes + cost > maxPreviewBytes, let oldest = previewOrder.first {
            previewOrder.removeFirst()
            if let evicted = previews.removeValue(forKey: oldest) {
                previewBytes -= evicted.bytesPerRow * evicted.height
            }
        }
        previewOrder.append(id)
        previews[id] = image
        previewBytes += cost
        return image
    }
}

struct WirelessPhotoGallery: View {
    @ObservedObject var model: MacModel
    let largeThumbnails: Bool
    @StateObject private var browser = WirelessPhotoBrowser()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch model.wirelessPhotoAccess {
            case .allowed:
                gallery
            case .denied:
                emptyState("Photo access is off",
                           detail: "On your phone, open Continuity → Device → Wireless Photos and tap Allow photo access.")
            case .unavailable:
                emptyState("Wireless Photos unavailable",
                           detail: "Update Continuity on your phone to browse over Wi-Fi, or connect it over USB.")
            }
        }
        .task(id: model.wirelessPhotoAccess) {
            if model.wirelessPhotoAccess == .allowed {
                await browser.load(using: model.server)
            } else {
                browser.reset()
            }
        }
    }

    private func emptyState(_ title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            GoogleIconBadge(systemImage: "photo.on.rectangle.angled", tone: .primary, size: 52, iconSize: 22, circular: true)
            Text(title).font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .googleCard()
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(PhoneAlbum.allCases) { album in
                    GoogleFilterChip(title: album.rawValue, selected: browser.album == album) {
                        browser.album = album
                        Task { await browser.load(using: model.server) }
                    }
                }
                Spacer()
                Button("Reload", systemImage: "arrow.clockwise") {
                    Task { await browser.load(using: model.server) }
                }
                .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                .disabled(browser.loading)
            }
            .disabled(browser.loading || browser.saving)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: largeThumbnails ? 148 : 104), spacing: 10)], spacing: 10) {
                        ForEach(browser.items) { item in
                            let isSelected = browser.selectedIDs.contains(item.id)
                            let actionTargets = isSelected ? browser.selectedItems : [item]
                            WirelessPhotoTile(item: item, browser: browser, server: model.server)
                                .id(item.id)
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(GoogleTheme.primary(for: colorScheme), lineWidth: 2.5)
                                    }
                                }
                                .overlay(alignment: .topLeading) {
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 18))
                                            .foregroundStyle(.white, GoogleTheme.primary(for: colorScheme))
                                            .padding(6)
                                    }
                                }
                                .overlay {
                                    PhotoTileInteractionOverlay(
                                        onClick: { browser.select(item) },
                                        onDoubleClick: { browser.photoPreview = PhotoPreviewSelection(id: item.id) },
                                        draggedItems: {
                                            let targets = browser.selectedIDs.contains(item.id) ? browser.selectedItems : [item]
                                            return targets.map { target in
                                                DraggedPhotoItem(
                                                    id: target.id,
                                                    name: target.name,
                                                    thumbnail: browser.previews.cachedPreview(for: target.id),
                                                    loadImage: {
                                                        if !target.video, let full = await phonePhotoPreview(target.id, using: model.server) {
                                                            return full
                                                        }
                                                        return await browser.previews.preview(for: target.id, using: model.server)
                                                    }
                                                )
                                            }
                                        }
                                    )
                                }
                                .contextMenu {
                                    Button(actionTargets.count > 1 ? "Copy \(actionTargets.count) Photos" : "Copy", systemImage: "doc.on.doc") {
                                        Task { await browser.copy(actionTargets, using: model.server) }
                                    }
                                }
                                .accessibilityLabel(item.name)
                                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                        }
                    }
                    .background(
                        GeometryReader { geo in
                            let minWidth: CGFloat = largeThumbnails ? 148 : 104
                            let cols = max(1, Int((geo.size.width + 10) / (minWidth + 10)))
                            Color.clear
                                .onAppear { browser.gridColumns = cols }
                                .onChange(of: cols) { newCols in browser.gridColumns = newCols }
                        }
                    )
                    if browser.items.isEmpty && !browser.loading && browser.message == nil {
                        Text("No accessible items in this album.")
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                            .padding(.vertical, 24)
                    }
                    if let offset = browser.next {
                        Button("Load more") {
                            Task { await browser.load(using: model.server, offset: offset, pages: 5) }
                        }
                        .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                        .disabled(browser.loading || browser.saving)
                        .padding(.vertical, 10)
                    }
                }
                .onChange(of: browser.selectedIDs.last) { targetID in
                    if let targetID {
                        withAnimation(.easeOut(duration: 0.12)) {
                            scrollProxy.scrollTo(targetID)
                        }
                    }
                }
            }
            .background(
                GalleryGridKeyMonitor(
                    isEnabled: browser.photoPreview == nil,
                    onArrow: { browser.moveSelection(direction: $0) },
                    onOpen: {
                        if let item = browser.selected {
                            browser.photoPreview = PhotoPreviewSelection(id: item.id)
                        }
                    }
                )
            )
            if browser.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading phone photos…")
                }
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
            if let status = browser.message {
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
            if let progress = model.receiveProgress {
                TransferProgressView(label: "Receiving file", progress: progress)
            } else if let error = model.fileReceiveError {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.foreground(.error, for: colorScheme))
            }
            HStack(spacing: 10) {
                if browser.selectedItems.count > 1 {
                    Text("\(browser.selectedItems.count) items selected")
                        .font(.subheadline.weight(.medium))
                } else if let item = browser.selected {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.width > 0 && item.height > 0
                             ? "\(item.width) × \(item.height) · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))"
                             : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    }
                }
                Spacer()
                Button("Preview", systemImage: "eye") {
                    if let item = browser.selected {
                        browser.photoPreview = PhotoPreviewSelection(id: item.id)
                    }
                }
                .buttonStyle(GooglePillButtonStyle(role: .outlined))
                .keyboardShortcut(.space, modifiers: [])
                .disabled(browser.selected == nil)

                Button("Save original to Mac", systemImage: "square.and.arrow.down") {
                    Task { await browser.save(using: model.server) }
                }
                .buttonStyle(GooglePillButtonStyle(role: .filled))
                .disabled(browser.selected == nil || browser.saving || browser.loading || model.receiveProgress != nil || !model.filesAvailable)
            }
            .padding(14)
            .googleCard(cornerRadius: 16)
        }
        .sheet(item: $browser.photoPreview) { selected in
            GalleryPhotoPreview(items: browser.items, selected: selected.id, name: { $0.name }, isVideo: { $0.video },
                                thumbnail: { browser.previews.cachedPreview(for: $0.id) },
                                loadThumbnail: { await browser.previews.preview(for: $0.id, using: model.server, inPreview: true) },
                                loadMore: browser.next == nil ? nil : morePreviewPhotos,
                                loadVideo: { await model.server?.requestVideoPreview($0.id) }) { photo in
                guard !photo.video else { return nil }
                return await phonePhotoPreview(photo.id, using: model.server)
            }
        }
    }

    private func morePreviewPhotos() async -> (items: [RemotePhoto], hasMore: Bool) {
        if let offset = browser.next { await browser.load(using: model.server, offset: offset) }
        return (browser.items, browser.next != nil)
    }
}

@MainActor
final class WirelessPhotoPreview: ObservableObject {
    @Published var image: CGImage?
}

private struct WirelessPhotoTile: View {
    let item: RemotePhoto
    let browser: WirelessPhotoBrowser
    let server: ContinuityServer?
    @StateObject private var preview = WirelessPhotoPreview()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(GoogleTheme.surfaceTonal(for: colorScheme))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = preview.image {
                    GeometryReader { geometry in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                } else {
                    Image(systemName: item.video ? "play.rectangle" : "photo")
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.video && preview.image != nil {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .padding(6)
                        .background(.regularMaterial, in: Circle())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: browser.revision) {
                let image = await browser.previews.preview(for: item.id, using: server)
                if !Task.isCancelled { preview.image = image }
            }
            .onDisappear { preview.image = nil }
    }
}
