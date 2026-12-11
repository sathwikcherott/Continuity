import AppKit
import Carbon.HIToolbox
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum PhotoPasteboard {
    @MainActor
    static func copy(_ items: [(name: String, image: CGImage)]) {
        guard !items.isEmpty else { return }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ContinuityCopy-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var urls: [NSURL] = []
        var firstImage: NSImage?
        for (index, item) in items.enumerated() {
            let url = uniqueFileURL(in: dir, preferredName: item.name, fallbackIndex: index)
            if writeImage(item.image, to: url) {
                urls.append(url as NSURL)
            }
            if index == 0 {
                firstImage = NSImage(cgImage: item.image, size: NSSize(width: item.image.width, height: item.image.height))
            }
        }

        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = urls
        if items.count == 1, let firstImage {
            objects.append(firstImage)
        }
        if !objects.isEmpty {
            board.writeObjects(objects)
        }
    }

    static func writeImage(_ image: CGImage, to url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let type: CFString = (ext == "png") ? UTType.png.identifier as CFString : UTType.jpeg.identifier as CFString
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    static func uniqueFileURL(in directory: URL, preferredName: String, fallbackIndex: Int) -> URL {
        let raw = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.isEmpty ? "Photo-\(fallbackIndex + 1).jpg" : raw
        var url = directory.appendingPathComponent(base)
        let ext = url.pathExtension.lowercased()
        if ext != "jpg" && ext != "jpeg" && ext != "png" {
            url = url.deletingPathExtension().appendingPathExtension("jpg")
        }
        var candidate = url
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let stem = url.deletingPathExtension().lastPathComponent
            candidate = directory
                .appendingPathComponent("\(stem)-\(counter)")
                .appendingPathExtension(url.pathExtension)
            counter += 1
        }
        return candidate
    }
}

struct DraggedPhotoItem {
    let id: String
    let name: String
    let thumbnail: CGImage?
    let loadImage: () async -> CGImage?
}

struct PhotoTileInteractionOverlay: NSViewRepresentable {
    let onClick: () -> Void
    let onDoubleClick: () -> Void
    let draggedItems: () -> [DraggedPhotoItem]

    func makeNSView(context: Context) -> PhotoTileNSView {
        let view = PhotoTileNSView()
        view.onClick = onClick
        view.onDoubleClick = onDoubleClick
        view.draggedItems = draggedItems
        return view
    }

    func updateNSView(_ nsView: PhotoTileNSView, context: Context) {
        nsView.onClick = onClick
        nsView.onDoubleClick = onDoubleClick
        nsView.draggedItems = draggedItems
    }
}

final class PhotoTileNSView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var draggedItems: (() -> [DraggedPhotoItem])?

    private var mouseDownEvent: NSEvent?
    private var didDrag = false
    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Continuity.PhotoDragPromise"
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let downEvent = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - downEvent.locationInWindow.x
        let dy = event.locationInWindow.y - downEvent.locationInWindow.y
        guard hypot(dx, dy) >= 4 else { return }

        let items = draggedItems?() ?? []
        guard !items.isEmpty else { return }
        didDrag = true

        let draggingItems: [NSDraggingItem] = items.enumerated().map { index, item in
            let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
            let uti = (ext == "png") ? UTType.png.identifier : UTType.jpeg.identifier
            let provider = NSFilePromiseProvider(fileType: uti, delegate: self)
            provider.userInfo = item
            let draggingItem = NSDraggingItem(pasteboardWriter: provider)
            let previewImage: NSImage
            if let cg = item.thumbnail {
                previewImage = NSImage(cgImage: cg, size: bounds.size)
            } else {
                previewImage = NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage()
            }
            let offset = CGFloat(min(index, 4)) * 6
            let frame = bounds.offsetBy(dx: offset, dy: -offset)
            draggingItem.setDraggingFrame(frame, contents: previewImage)
            return draggingItem
        }

        beginDraggingSession(with: draggingItems, event: downEvent, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownEvent = nil
            didDrag = false
        }
        guard !didDrag else { return }
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            onClick?()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : .copy
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        guard let item = filePromiseProvider.userInfo as? DraggedPhotoItem else {
            return "Photo.jpg"
        }
        let raw = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = raw.isEmpty ? "Photo.jpg" : raw
        let ext = URL(fileURLWithPath: base).pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" || ext == "png" {
            return base
        }
        return URL(fileURLWithPath: base).deletingPathExtension().appendingPathExtension("jpg").lastPathComponent
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        promiseQueue
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                             writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let item = filePromiseProvider.userInfo as? DraggedPhotoItem else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }
        Task {
            let image = await item.loadImage() ?? item.thumbnail
            guard let image else {
                completionHandler(CocoaError(.fileReadUnknown))
                return
            }
            let ok = PhotoPasteboard.writeImage(image, to: url)
            completionHandler(ok ? nil : CocoaError(.fileWriteUnknown))
        }
    }
}

struct GalleryGridKeyMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onArrow: (Int) -> Void
    let onOpen: () -> Void

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.isEnabled = isEnabled
        view.onArrow = onArrow
        view.onOpen = onOpen
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.isEnabled = isEnabled
        view.onArrow = onArrow
        view.onOpen = onOpen
    }

    final class KeyView: NSView {
        var isEnabled = true
        var onArrow: ((Int) -> Void)?
        var onOpen: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled, let window = self.window, event.window === window,
                      event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
                if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
                    return event
                }
                switch Int(event.keyCode) {
                case kVK_LeftArrow:
                    self.onArrow?(-1)
                    return nil
                case kVK_RightArrow:
                    self.onArrow?(1)
                    return nil
                case kVK_UpArrow:
                    self.onArrow?(-2)
                    return nil
                case kVK_DownArrow:
                    self.onArrow?(2)
                    return nil
                case kVK_Return:
                    self.onOpen?()
                    return nil
                default:
                    return event
                }
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

func galleryMoveIndex(current: Int?, count: Int, columns: Int, direction: Int) -> Int? {
    guard count > 0 else { return nil }
    guard let current else { return 0 }
    let step: Int
    switch direction {
    case -1: step = -1
    case 1: step = 1
    case -2: step = -max(1, columns)
    case 2: step = max(1, columns)
    default: return nil
    }
    return min(max(0, current + step), count - 1)
}
