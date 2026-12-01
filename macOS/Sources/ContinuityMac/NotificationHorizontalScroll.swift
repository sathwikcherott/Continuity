import AppKit
import SwiftUI

struct NotificationHorizontalScroll: NSViewRepresentable {
    let onChange: (CGFloat) -> Void
    let onFinish: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollTarget { ScrollTarget() }

    func updateNSView(_ view: ScrollTarget, context: Context) {
        view.onChange = onChange
        view.onFinish = onFinish
    }

    final class ScrollTarget: NSView {
        var onChange: ((CGFloat) -> Void)?
        var onFinish: ((CGFloat) -> Void)?
        private var monitor: Any?
        private var isTracking = false
        private var isHorizontal = false
        private var translation: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            isTracking = false
            if window != nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self else { return event }
                    return self.handle(event)
                }
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, window.attachedSheet == nil else { return event }
            if !event.momentumPhase.isEmpty { return event }

            let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            let horizontal = abs(dx) > abs(event.scrollingDeltaY)
            let inside = visibleRect.contains(convert(event.locationInWindow, from: nil))
            if event.phase.isEmpty {
                guard inside, horizontal else { return event }
                onFinish?(dx * (event.hasPreciseScrollingDeltas ? 1 : 10))
                return nil
            }
            if event.phase.contains(.began) {
                isTracking = inside
                isHorizontal = false
                translation = 0
            }
            guard isTracking else { return event }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                isTracking = false
                guard isHorizontal else { return event }
                onFinish?(event.phase.contains(.cancelled) ? 0 : translation)
            } else {
                if !isHorizontal {
                    guard dx != 0 || event.scrollingDeltaY != 0 else { return event }
                    guard horizontal else {
                        isTracking = false
                        return event
                    }
                    isHorizontal = true
                }
                translation += dx
                onChange?(translation)
            }
            return nil
        }
    }
}
