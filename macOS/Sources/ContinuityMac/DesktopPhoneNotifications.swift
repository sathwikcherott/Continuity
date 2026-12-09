import AppKit
import ContinuityCore
import ImageIO
import UniformTypeIdentifiers
import Foundation
import UserNotifications

final class DesktopPhoneNotifications: NSObject, UNUserNotificationCenterDelegate {
    enum Permission {
        case unknown, allowed, blocked
    }

    private let center = UNUserNotificationCenter.current()
    private var enabled = false
    private var asked = false
    var onPermissionChanged: ((Permission) -> Void)?
    var onOpen: (() -> Void)?

    override init() {
        super.init()
        center.delegate = self
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if enabled {
            refreshPermission()
        } else {
            center.removeAllPendingNotificationRequests()
        }
    }

    func refreshPermission() {
        center.getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self else { return }
                switch settings.authorizationStatus {
                case .notDetermined:
                    self.onPermissionChanged?(.unknown)
                    guard self.enabled, !self.asked else { return }
                    self.asked = true
                    self.center.requestAuthorization(options: [.alert]) { [weak self] _, _ in
                        DispatchQueue.main.async { self?.refreshPermission() }
                    }
                case .authorized, .provisional, .ephemeral:
                    self.onPermissionChanged?(.allowed)
                default:
                    self.onPermissionChanged?(.blocked)
                }
            }
        }
    }

    func present(_ item: Wire.MirroredNotification) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = item.title ?? item.app
        if item.title != nil { content.subtitle = item.app }
        content.body = item.body ?? (item.title == nil ? "New phone notification" : "")
        content.threadIdentifier = "phone-app-\(item.app)"
        let key = identifier(for: item.id)
        guard let data = item.icon, Self.iconImage(data) != nil else {
            center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
            return
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            let iconURL = folder.appendingPathComponent("source-app.png")
            try data.write(to: iconURL)
            content.attachments = [try UNNotificationAttachment(identifier: "source-app", url: iconURL, options: [
                UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier
            ])]
            center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil)) { [weak self] error in
                try? FileManager.default.removeItem(at: folder)
                if error != nil {
                    DispatchQueue.main.async {
                        guard let self, self.enabled else { return }
                        content.attachments = []
                        self.center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            content.attachments = []
            center.add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
        }
    }

    static func iconImage(_ data: Data) -> NSImage? {
        guard (24...8192).contains(data.count),
              data.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]),
              data.dropFirst(12).prefix(4).elementsEqual([73, 72, 68, 82]) else { return nil }
        let width = data.dropFirst(16).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let height = data.dropFirst(20).prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...64).contains(width), (1...64).contains(height),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(width), height: CGFloat(height)))
    }

    func dismiss(_ id: String) {
        let key = identifier(for: id)
        center.removePendingNotificationRequests(withIdentifiers: [key])
        center.removeDeliveredNotifications(withIdentifiers: [key])
    }

    func clear() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    private func identifier(for id: String) -> String { "phone-\(id)" }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.identifier.hasPrefix("phone-") else {
            completionHandler()
            return
        }

        DispatchQueue.main.async {
            self.onOpen?()
            completionHandler()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        DispatchQueue.main.async { completionHandler(self.enabled ? [.banner, .list] : []) }
    }
}
