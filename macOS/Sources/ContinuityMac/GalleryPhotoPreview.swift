import AppKit
import AVKit
import Carbon.HIToolbox
import ContinuityCore
import ImageIO
import SwiftUI

struct PhotoPreviewSelection<ID: Hashable>: Identifiable {
    let id: ID
}

@MainActor
private final class GalleryPreviewState<Item: Identifiable>: ObservableObject {
    @Published var items: [Item]
    @Published var index: Int
    @Published var image: CGImage?
    @Published var loading = true
    @Published var loadingMore = false
    @Published var hasMore: Bool
    @Published var playbackRetry = 0
    @Published var player: AVPlayer?
    @Published var videoFailed = false
    private var videoBuffer: TemporaryVideo?
    private let previewBudget = 32 * 1024 * 1024
    private var previewBytes = 0
    private var previews: [Item.ID: CGImage] = [:]
    private var recentPreviews: [Item.ID] = []
    private var pending: (id: Item.ID, task: Task<CGImage?, Never>)?
    var direction = 1

    init(items: [Item], index: Int, hasMore: Bool) {
        self.items = items
        self.index = index
        self.hasMore = hasMore
    }

    func startPlayback(_ buffer: TemporaryVideo, asset: AVURLAsset) {
        videoBuffer = buffer
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        self.player = player
        player.play()
    }

    func clearPlayback() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        videoBuffer = nil
        videoFailed = false
    }

    func cachedImage(for id: Item.ID) -> CGImage? {
        guard let image = previews[id] else { return nil }
        recentPreviews.removeAll { $0 == id }
        recentPreviews.append(id)
        return image
    }

    func loadImage(for item: Item, using load: @escaping (Item) async -> CGImage?) async -> CGImage? {
        if let cached = cachedImage(for: item.id) { return cached }
        if let pending, pending.id == item.id { return await pending.task.value }

        cancelImageLoad()
        let task = Task { [weak self] () -> CGImage? in
            let image = await load(item)
            guard !Task.isCancelled else { return nil }
            self?.pending = nil
            if let image { self?.remember(image, for: item.id) }
            return image
        }
        pending = (item.id, task)
        return await task.value
    }

    func cancelImageLoad() {
        pending?.task.cancel()
        pending = nil
    }

    private func remember(_ image: CGImage, for id: Item.ID) {
        let cost = image.bytesPerRow * image.height
        guard cost <= previewBudget else { return }
        while previewBytes + cost > previewBudget, let oldest = recentPreviews.first {
            recentPreviews.removeFirst()
            if let evicted = previews.removeValue(forKey: oldest) {
                previewBytes -= evicted.bytesPerRow * evicted.height
            }
        }
        previews[id] = image
        recentPreviews.append(id)
        previewBytes += cost
    }
}

struct GalleryPhotoPreview<Item: Identifiable>: View {
    private struct PlaybackRequest: Equatable {
        let itemID: Item.ID
        let retry: Int
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var state: GalleryPreviewState<Item>
    let name: (Item) -> String
    let isVideo: (Item) -> Bool
    let thumbnail: (Item) -> CGImage?
    let loadThumbnail: ((Item) async -> CGImage?)?
    let load: (Item) async -> CGImage?
    let loadMore: (() async -> (items: [Item], hasMore: Bool))?
    let loadVideo: (Item) async -> TemporaryVideo?

    init(items: [Item], selected: Item.ID, name: @escaping (Item) -> String,
         isVideo: @escaping (Item) -> Bool,
         thumbnail: @escaping (Item) -> CGImage? = { _ in nil },
         loadThumbnail: ((Item) async -> CGImage?)? = nil,
         loadMore: (() async -> (items: [Item], hasMore: Bool))? = nil,
         loadVideo: @escaping (Item) async -> TemporaryVideo?,
         load: @escaping (Item) async -> CGImage?) {
        self.name = name
        self.isVideo = isVideo
        self.thumbnail = thumbnail
        self.loadThumbnail = loadThumbnail
        self.load = load
        self.loadMore = loadMore
        self.loadVideo = loadVideo
        _state = StateObject(wrappedValue: GalleryPreviewState(
            items: items, index: items.firstIndex { $0.id == selected } ?? 0, hasMore: loadMore != nil
        ))
    }

    var body: some View {
        if state.items.indices.contains(state.index) {
            let item = state.items[state.index]
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text(verbatim: name(item))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(state.index + 1) of \(state.items.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.16), in: Capsule())
                    if state.loadingMore { ProgressView().controlSize(.small) }
                    Button("Previous item", systemImage: "chevron.left") { move(-1) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(state.index == 0)
                    Button("Next item", systemImage: "chevron.right", action: advance)
                        .labelStyle(.iconOnly)
                        .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(state.loadingMore || (state.index == state.items.count - 1 && !state.hasMore))
                    Button("Close preview", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                        .keyboardShortcut(.space, modifiers: [])
                }
                preview(for: item)
            }
            .padding(18)
            .frame(width: 810, height: 580)
            .background(GoogleTheme.canvas(for: .dark).opacity(0.02))
            .background(GalleryPreviewKeyboard(onClickOutside: { dismiss() }) { key in
                switch Int(key) {
                case kVK_Space, kVK_Escape: dismiss()
                case kVK_LeftArrow: move(-1)
                case kVK_RightArrow: advance()
                default: return false
                }
                return true
            })
            .onExitCommand { dismiss() }
            .onDisappear {
                state.cancelImageLoad()
                state.clearPlayback()
            }
            .task(id: item.id) {
                await loadNearbyThumbnails(for: item, startingAt: state.index)
            }
            .task(id: item.id) {
                let requestedIndex = state.index
                let image = await state.loadImage(for: item, using: load)
                guard !Task.isCancelled, state.items.indices.contains(state.index),
                      state.items[state.index].id == item.id else { return }
                if let image { state.image = image }
                state.loading = false
                let neighbor = requestedIndex + state.direction
                guard !isVideo(item), state.items.indices.contains(neighbor),
                      !isVideo(state.items[neighbor]) else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard !Task.isCancelled, state.index == requestedIndex else { return }
                _ = await state.loadImage(for: state.items[neighbor], using: load)
            }
            .task(id: PlaybackRequest(itemID: item.id, retry: state.playbackRetry)) {
                guard isVideo(item) else { return }
                let buffer = await loadVideo(item)
                guard !Task.isCancelled else { return }
                let asset = buffer?.url.map { AVURLAsset(url: $0) }
                let playable = (try? await asset?.load(.isPlayable)) == true
                guard !Task.isCancelled, state.items.indices.contains(state.index),
                      state.items[state.index].id == item.id else { return }
                if let buffer, let asset, playable {
                    state.startPlayback(buffer, asset: asset)
                } else {
                    state.videoFailed = true
                }
            }
        }
    }

    private func loadNearbyThumbnails(for item: Item, startingAt index: Int) async {
        guard let loadThumbnail else { return }
        if state.image == nil, thumbnail(item) == nil {
            let image = await loadThumbnail(item)
            guard !Task.isCancelled, state.index == index else { return }
            if state.image == nil { state.image = image }
        }

        // Warm both arrow directions, prioritizing the direction of travel.
        let step = state.direction
        for offset in [step, -step, 2 * step, -2 * step] {
            guard !Task.isCancelled, state.index == index else { return }
            let neighbor = index + offset
            guard state.items.indices.contains(neighbor) else { continue }
            let candidate = state.items[neighbor]
            if thumbnail(candidate) == nil {
                _ = await loadThumbnail(candidate)
            }
        }
    }

    private func preview(for item: Item) -> some View {
        let displayedImage = state.image ?? thumbnail(item)
        return ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(GoogleTheme.hex(0x131314))
            if let player = state.player {
                GalleryVideoPlayer(player: player)
            } else {
                if let image = displayedImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .accessibilityLabel(name(item))
                }
                if isVideo(item) {
                    videoControls
                } else if displayedImage == nil {
                    if state.loading {
                        ProgressView("Loading preview…")
                            .colorScheme(.dark)
                    } else {
                        Label("Preview unavailable", systemImage: "photo")
                            .foregroundStyle(Color.white.opacity(0.7))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var videoControls: some View {
        VStack(spacing: 10) {
            if state.videoFailed {
                Text("Couldn’t open this video preview.").font(.subheadline)
                Button("Retry") {
                    state.videoFailed = false
                    state.playbackRetry += 1
                }
            } else {
                ProgressView("Preparing video…")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func move(_ direction: Int) {
        let next = state.index + direction
        guard state.items.indices.contains(next) else { return }
        state.clearPlayback()
        state.direction = direction
        state.image = state.cachedImage(for: state.items[next].id)
        state.loading = state.image == nil
        state.index = next
    }

    private func advance() {
        guard !state.loadingMore else { return }
        if state.index + 1 < state.items.count {
            move(1)
        } else if state.hasMore, !state.loadingMore, let loadMore {
            state.loadingMore = true
            let index = state.index
            Task {
                let result = await loadMore()
                state.items = result.items
                state.hasMore = result.hasMore
                state.loadingMore = false
                if state.index == index { move(1) }
            }
        }
    }
}

private struct GalleryVideoPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(frame: .zero)
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

private struct GalleryPreviewKeyboard: NSViewRepresentable {
    let onClickOutside: () -> Void
    let handle: (UInt16) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onClickOutside = onClickOutside
        view.handle = handle
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onClickOutside = onClickOutside
        view.handle = handle
    }

    final class MonitorView: NSView {
        var onClickOutside: (() -> Void)?
        var handle: ((UInt16) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                guard let self, let window = self.window else { return event }
                if event.type == .leftMouseDown {
                    if let parent = window.sheetParent, event.window === parent {
                        self.onClickOutside?()
                        return nil
                    }
                    return event
                }
                guard event.window === window,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
                if event.isARepeat && [kVK_Space, kVK_Escape].contains(Int(event.keyCode)) { return nil }
                return self.handle?(event.keyCode) == true ? nil : event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

nonisolated func galleryPreviewImage(_ data: Data, maxDimension: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxDimension
    ] as CFDictionary)
}

func phonePhotoPreview(_ id: String, using server: ContinuityServer?) async -> CGImage? {
    guard !Task.isCancelled, let result = await server?.requestPhoto(.preview(id)),
          !Task.isCancelled, result.status == "ok", let bytes = result.thumbnail, bytes.count <= 16_000 else { return nil }
    return galleryPreviewImage(bytes, maxDimension: 640)
}
