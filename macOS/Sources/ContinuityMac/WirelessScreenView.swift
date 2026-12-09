import AppKit
import ContinuityCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

final class WirelessScreenMirror: ObservableObject {
    @Published var available = false
    @Published var sharing = false
    @Published var image: CGImage?

    func receive(_ bytes: Data) {
        guard sharing, bytes.starts(with: [0xff, 0xd8]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...1_200).contains(width), (1...1_200).contains(height) else { return }
        image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

@MainActor
final class WirelessMirrorWindowController: NSObject, ObservableObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onCloseStop: (() -> Void)?
    private var closingProgrammatically = false

    func update(sharing: Bool, screen: WirelessScreenMirror, server: ContinuityServer?) {
        if sharing {
            onCloseStop = { [weak server] in server?.stopMirror() }
            if let existing = window {
                if !existing.isVisible {
                    existing.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                return
            }

            let popup = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 470, height: 780),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            popup.title = "Continuity · Phone Screen"
            popup.isReleasedWhenClosed = false
            popup.minSize = NSSize(width: 340, height: 520)
            popup.appearance = NSAppearance(named: .darkAqua)
            popup.backgroundColor = NSColor(red: 19 / 255, green: 19 / 255, blue: 20 / 255, alpha: 1)
            popup.delegate = self
            popup.contentView = NSHostingView(
                rootView: WirelessMirrorPopupContent(screen: screen, server: server)
                    .preferredColorScheme(.dark)
            )
            popup.center()
            window = popup
            popup.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            closeWithoutStopping()
        }
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeWithoutStopping() {
        onCloseStop = nil
        guard let window else { return }
        closingProgrammatically = true
        window.close()
        self.window = nil
        closingProgrammatically = false
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        let stop = closingProgrammatically ? nil : onCloseStop
        onCloseStop = nil
        stop?()
    }
}

struct WirelessScreenView: View {
    @ObservedObject var screen: WirelessScreenMirror
    let server: ContinuityServer?
    let connected: Bool
    var bringWindowToFront: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if screen.sharing {
            VStack(spacing: 12) {
                Text("Wi-Fi screen session active")
                    .font(.headline)
                Text("Control your phone in the Phone Screen window. Enable Accessibility controls on Android for touch and key input.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                HStack(spacing: 10) {
                    Button("Show Phone Window", systemImage: "macwindow", action: bringWindowToFront)
                        .buttonStyle(GooglePillButtonStyle(role: .tonal))
                    Button("Stop Mirroring", systemImage: "stop.fill") { server?.stopMirror() }
                        .buttonStyle(GooglePillButtonStyle(role: .destructiveTonal))
                }
            }
        } else {
            Text(connected
                 ? screen.available ? "Tap Share screen on your phone’s home screen to open the Phone Screen window."
                                    : "Update Continuity on your phone, then reconnect."
                 : "Open Continuity on both devices and connect them to the same Wi-Fi.")
                .font(.subheadline)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
    }
}

private struct WirelessMirrorPopupContent: View {
    @ObservedObject var screen: WirelessScreenMirror
    let server: ContinuityServer?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black.opacity(0.4))
                    if let image = screen.image {
                        WirelessMirrorImage(image: image) { server?.sendMirrorInput($0) }
                            .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } else {
                        ProgressView("Waiting for the screen…")
                            .colorScheme(.dark)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 8) {
                    control("Back", "chevron.left", "back")
                    control("Home", "house", "home")
                    control("Recents", "square.on.square", "recents")
                    Divider().frame(width: 24).opacity(0.5)
                    control("Volume up", "speaker.plus", "volume-up")
                    control("Volume down", "speaker.minus", "volume-down")
                    Button {
                        if let image = screen.image { saveScreenshot(image) }
                    } label: {
                        Image(systemName: "camera")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(GoogleTheme.onSurface(for: .dark))
                            .frame(width: 36, height: 36)
                            .background(GoogleTheme.surface(for: .dark), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Screenshot")
                    .help("Save a screenshot")
                    .disabled(screen.image == nil)
                    control("Lock screen", "lock", "lock")
                    Divider().frame(width: 24).opacity(0.5)
                    Button {
                        server?.stopMirror()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(GoogleTheme.foreground(.error, for: .dark))
                            .frame(width: 36, height: 36)
                            .background(GoogleTheme.container(.error, for: .dark), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop sharing")
                    .help("Stop sharing")
                }
                .padding(8)
                .background(GoogleTheme.surfaceTonal(for: .dark), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(GoogleTheme.outlineVariant(for: .dark), lineWidth: 1)
                }
            }

            Text("Touch, Back, Home, Recents, & Lock require ‘Continuity screen controls’ enabled in Android Accessibility.")
                .font(.caption2)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: .dark))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GoogleTheme.canvas(for: .dark))
    }

    private func control(_ title: String, _ icon: String, _ input: String) -> some View {
        Button {
            server?.sendMirrorInput(input)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(GoogleTheme.onSurface(for: .dark))
                .frame(width: 36, height: 36)
                .background(GoogleTheme.surface(for: .dark), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }

    private func saveScreenshot(_ image: CGImage) {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Continuity Screenshot.png"
        if let targetWindow = NSApp.windows.first(where: { $0.title == "Continuity · Phone Screen" }) {
            panel.beginSheetModal(for: targetWindow) { response in
                guard response == .OK, let url = panel.url else { return }
                do { try data.write(to: url, options: .atomic) }
                catch { NSAlert(error: error).runModal() }
            }
        } else {
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                do { try data.write(to: url, options: .atomic) }
                catch { NSAlert(error: error).runModal() }
            }
        }
    }
}

private struct WirelessMirrorImage: NSViewRepresentable {
    let image: CGImage
    let send: (String) -> Void

    func makeNSView(context: Context) -> Display { Display() }

    func updateNSView(_ view: Display, context: Context) {
        view.send = send
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resizeAspect
        view.ratio = CGFloat(image.width) / CGFloat(image.height)
        view.setAccessibilityLabel("Mirrored phone screen")
    }

    final class Display: NSView {
        var send: ((String) -> Void)?
        var ratio: CGFloat = 1
        private var start: CGPoint?
        private var lastScroll = TimeInterval.zero

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            start = point(event)
        }

        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            let end = point(event)
            if hypot(start.x - end.x, start.y - end.y) < 0.02 {
                send?("tap \(end.x) \(end.y)")
            } else {
                send?("swipe \(start.x) \(start.y) \(end.x) \(end.y)")
            }
        }

        override func scrollWheel(with event: NSEvent) {
            guard abs(event.scrollingDeltaY) > 1, event.timestamp - lastScroll > 0.2 else { return }
            lastScroll = event.timestamp
            let end = event.scrollingDeltaY > 0 ? 0.74 : 0.26
            let x = point(event).x
            send?("swipe \(x) 0.5 \(x) \(end)")
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 51 { send?("delete") }
            else if event.keyCode == 53 { send?("back") }
            else if event.modifierFlags.intersection([.command, .control]).isEmpty,
                    let text = event.characters, !text.isEmpty,
                    text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value) }) {
                send?("text \(text)")
            }
        }

        private func point(_ event: NSEvent) -> CGPoint {
            let p = convert(event.locationInWindow, from: nil)
            let width = max(1, min(bounds.width, bounds.height * ratio))
            let height = max(1, width / ratio)
            let x = (p.x - (bounds.width - width) / 2) / width
            let y = (p.y - (bounds.height - height) / 2) / height
            return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, 1 - y)))
        }
    }
}
