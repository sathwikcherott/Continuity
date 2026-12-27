import AppKit
import ContinuityCore
import SwiftUI

@main
struct ContinuityApp: App {
    @StateObject private var model: MacModel
    @StateObject private var phoneGallery = PhoneGallery()

    init() {
        // Register the notification delegate before macOS finishes launching the app.
        let model = MacModel()
        _model = StateObject(wrappedValue: model)
    }

    var body: some Scene {
        WindowGroup("Continuity") {
            ContinuityWorkspace(model: model, phoneGallery: phoneGallery)
                .frame(minWidth: 920, minHeight: 620)
        }
        .defaultSize(width: 1160, height: 760)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .pasteboard) {
                Button("Send Clipboard to Phone", action: model.sendCurrentClipboard)
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(!model.canSendClipboard)
            }
        }

        MenuBarExtra(
            "Continuity",
            systemImage: model.connected ? "laptopcomputer.and.iphone" : "iphone.slash"
        ) {
            Text(model.phoneName ?? (model.paired ? "Android phone" : "No paired phone"))
            Text(model.connected
                 ? (model.usbLink ? "USB connected" : "LAN connected")
                 : (model.paired ? "Waiting to reconnect" : "Disconnected"))
            Divider()
            if !model.connected {
                Button(model.connecting ? "Connecting…" : "Connect") {
                    model.reconnect()
                }
                .disabled(model.connecting)
            }
            Button(model.clipboardEnabled ? "Disable Clipboard Sharing" : "Enable Clipboard Sharing") {
                model.setClipboardEnabled(!model.clipboardEnabled)
            }
            Button("Send Clipboard to Phone", action: model.sendCurrentClipboard)
                .disabled(!model.canSendClipboard)
            Divider()
            Button("Open Continuity") {
                NSApp.activate(ignoringOtherApps: true)
                NSWorkspace.shared.open(Bundle.main.bundleURL)
            }
            Button("Quit Continuity") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

struct ChatMessage: Codable, Identifiable {
    struct Attachment: Codable {
        var result: String?
    }

    var id = UUID()
    let text: String
    let outgoing: Bool
    var time = Date()
    var attachment: Attachment?
    var smsThread: Int64?
}

struct RecentTransfer: Codable, Identifiable {
    var id = UUID()
    let filename: String
    let outgoing: Bool
    var time = Date()
}

struct PhoneAlert: Identifiable {
    let notification: Wire.MirroredNotification
    let receivedAt = Date()
    var id: String { notification.id }

    var visibleText: String? {
        let parts = [notification.title, notification.body].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

final class MacModel: ObservableObject {
    private static let chatHistoryKey = "chatHistoryV1"
    private static let chatHistoryLimit = 200
    private static let transferHistoryKey = "transferHistoryV1"
    private static let transferHistoryLimit = 20
    private static let knownNotificationAppsKey = "knownNotificationAppsV1"
    private static let mutedNotificationAppsKey = "mutedNotificationAppsV1"
    @Published var status = "Starting"
    @Published var offer: String?
    @Published var manualRoute: String?
    @Published var paired = false
    @Published var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var pinging = false
    @Published private(set) var pingLatencyMs: Int?
    private var pingResetWorkItem: DispatchWorkItem?
    @Published private(set) var connectedGalaxyM34 = false
    @Published private(set) var phoneName: String?
    @Published private(set) var usbLink = false
    @Published private(set) var wirelessPhotoAccess = WirelessPhotoAccess.unavailable
    @Published private(set) var smsAvailable = false
    @Published private(set) var directSMSAvailable = false
    @Published private(set) var directSMSAllowed = false
    @Published private(set) var smsSending = false
    @Published private(set) var smsSendStatus: String?
    @Published private(set) var smsMessages: [Wire.SMS] = []
    @Published private(set) var smsStatus = "Connect your phone to view SMS."
    private var smsPeerPin: String?
    @Published private(set) var contacts: [Wire.Contact] = []
    @Published private(set) var contactsAvailable = false
    @Published private(set) var contactsStatus = "Connect your phone to check for new contacts."
    private let contactStore = ContactStore()
    private let contactQueue = DispatchQueue(label: "local.continuity.contacts-store")
    private var contactsPin: String?
    private var usbBridgePort: UInt16?
    private lazy var contactsBridge = USBContactsBridge { [weak self] in
        DispatchQueue.main.async { self?.server?.requestContacts() }
    }
    @Published private(set) var notificationsEnabled = false
    @Published private(set) var desktopAlertPermission = DesktopPhoneNotifications.Permission.unknown
    @Published private(set) var shouldOpenNotifications = false
    private let desktopNotifications = DesktopPhoneNotifications()
    @Published private(set) var showsPhoneAlerts =
        UserDefaults.standard.object(forKey: "showsPhoneAlertsV1") as? Bool ?? true
    @Published private(set) var phoneState: Wire.PhoneState?
    @Published private(set) var pendingDnd: Bool?
    @Published private(set) var dndMessage: String?
    private var dndTimeout: DispatchWorkItem?
    @Published private(set) var pendingSoundMode: String?
    @Published private(set) var soundMessage: String?
    private var soundTimeout: DispatchWorkItem?
    @Published private(set) var phoneAlerts: [PhoneAlert] = []
    @Published private(set) var knownNotificationApps: [String] =
        (UserDefaults.standard.stringArray(forKey: "knownNotificationAppsV1") ?? []).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    @Published private(set) var mutedNotificationApps: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "mutedNotificationAppsV1") ?? [])
    @Published private(set) var alertToRestore: PhoneAlert?
    private var dismissedNotifications: [Wire.MirroredNotification] = []
    private var alertUndoTimeout: DispatchWorkItem?
    @Published private(set) var chatMessages: [ChatMessage] = {
        guard let data = UserDefaults.standard.data(forKey: chatHistoryKey),
              let history = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return [] }
        return Array(history.suffix(chatHistoryLimit))
    }()
    var received: String? { chatMessages.last { !$0.outgoing }?.text }
    @Published var draft = ""
    @Published var available = false
    @Published private(set) var clipboardReceiverReady = false
    @Published private(set) var clipboardEnabled = UserDefaults.standard.bool(forKey: "clipboardEnabledV1")
    private var clipboardRevision = UserDefaults.standard.integer(forKey: "clipboardRevisionV1")
    private var clipboardSetting: ClipboardSetting {
        ClipboardSetting(enabled: clipboardEnabled, revision: clipboardRevision)
    }
    @Published private(set) var clipboardStatus: String?
    private var clipboardWatcher: Timer?
    private var clipboardChangeCount = 0
    @Published var confirmingForget = false
    @Published private(set) var fileLimit: Int64?
    var filesAvailable: Bool { fileLimit != nil }
    @Published private(set) var recentTransfers: [RecentTransfer] = {
        guard let data = UserDefaults.standard.data(forKey: transferHistoryKey),
              let history = try? JSONDecoder().decode([RecentTransfer].self, from: data) else { return [] }
        return Array(history.prefix(transferHistoryLimit))
    }()
    @Published private var choosingFile = false
    private var pairingRevision = 0
    private(set) var outgoingFilename: String?
    var canChooseFile: Bool { connected && filesAvailable && !sendingFile && !choosingFile }
    @Published private(set) var sendingFile = false
    private(set) var sendingDroppedFile = false
    @Published private(set) var activeAttachmentID: UUID?
    @Published private(set) var fileStatus: String?
    @Published private(set) var receivedFile: String?
    @Published private(set) var fileReceiveError: String?
    private var transferActivity: NSObjectProtocol?
    @Published private var cancelAvailable = false
    @Published private var cancelling = false
    @Published private(set) var sendProgress: ContinuityServer.TransferProgress?
    @Published private(set) var receiveProgress: ContinuityServer.TransferProgress?
    var canCancelFile: Bool { sendingFile && cancelAvailable && !cancelling && sendProgress?.finishing != true }
    let screenMirror = WirelessScreenMirror()
    @Published private(set) var wirelessFilesAvailable = false
    var server: ContinuityServer?

    init() {
        desktopNotifications.onPermissionChanged = { [weak self] permission in
            guard self?.desktopAlertPermission != permission else { return }
            self?.desktopAlertPermission = permission
        }
        desktopNotifications.onOpen = { [weak self] in
            self?.shouldOpenNotifications = true
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
        selectContactPeer(UserDefaults.standard.string(forKey: "trustedAndroidPinV1"))
        do {
            server = ContinuityServer(identity: try MacIdentity.load()) { [weak self] event in
                DispatchQueue.main.async { self?.apply(event) }
            }
            available = true
        } catch {
            status = error.localizedDescription
        }
    }

    private func apply(_ event: ContinuityServer.Event) {
        switch event {
        case .status(let value): status = value
        case .offer(let value): offer = value
        case .manualRoute(let value): manualRoute = value
        case .listenerPort(let port):
            usbBridgePort = port
            contactsBridge.configure(port: paired ? port : nil)
        case .mirrorAvailability(let available):
            screenMirror.available = available
        case .mirrorSharing(let sharing):
            screenMirror.sharing = sharing
            if !sharing { screenMirror.image = nil }
        case .mirrorFrame(let bytes):
            screenMirror.receive(bytes)
        case .storageAvailable(let available):
            wirelessFilesAvailable = available
        case .photosAccess(let supported, let allowed):
            wirelessPhotoAccess = allowed ? .allowed : supported ? .denied : .unavailable
        case .smsAvailable(let value):
            smsAvailable = value
            if value {
                smsStatus = "Loading recent SMS…"
                refreshSMS()
            } else if connected {
                smsStatus = "Update Continuity on your phone to load SMS."
            } else {
                smsStatus = smsMessages.isEmpty ? "Connect your phone to view SMS."
                    : "Showing the last loaded SMS. Waiting for your phone to reconnect."
            }
        case .directSMS(let available, let allowed):
            directSMSAvailable = available
            directSMSAllowed = allowed
        case .smsSendResult(let result):
            smsSending = false
            switch result {
            case "sent":
                smsSendStatus = "SMS sent."
                refreshSMS()
            case "denied": smsSendStatus = "On Android, open Continuity → Device → Allow sending SMS from Mac."
            case "no-sim": smsSendStatus = "Choose a default SMS SIM in your phone’s settings."
            case "busy": smsSendStatus = "The phone is still sending another SMS."
            case "partial", "unknown":
                smsSendStatus = "The phone couldn’t confirm the full send. Check Messages on your phone before retrying."
            default: smsSendStatus = "The phone could not send the SMS. Check its cellular service."
            }
        case .smsStatus(let value): smsStatus = value
        case .smsSnapshot(let value):
            var seen = Set<Int64>()
            smsMessages = value.filter { seen.insert($0.id).inserted }
            smsStatus = smsMessages.isEmpty ? "No recent SMS." : "Showing recent SMS from your phone."
        case .usbLink(let value): usbLink = value
        case .contactsAvailability(let available): contactsAvailable = available
        case .contactsStatus(let value): contactsStatus = value
        case .contactsSnapshot(let pin, let incoming):
            guard pin == contactsPin else { return }
            contactQueue.async { [weak self, contactStore] in
                let outcome = Result { try contactStore.merge(incoming, pin: pin) }
                DispatchQueue.main.async {
                    guard let self, self.contactsPin == pin else { return }
                    switch outcome {
                    case .success(let result):
                        self.contacts = result.contacts
                        if self.connected && self.contactsAvailable {
                            var updates: [String] = []
                            if result.added > 0 { updates.append("New contacts: \(result.added).") }
                            if result.named > 0 { updates.append("Names recovered: \(result.named).") }
                            self.contactsStatus = updates.isEmpty ? "Contacts are up to date." : updates.joined(separator: " ")
                        }
                    case .failure:
                        self.contactsStatus = "Couldn’t save contacts on this Mac. Try syncing again."
                    }
                }
            }
        case .connected(let value, let galaxyM34, let name):
            connectedGalaxyM34 = value && galaxyM34
            connected = value
            if !value {
                pingResetWorkItem?.cancel()
                pinging = false
                pingLatencyMs = nil
            }
            if value {
                phoneName = name ?? (galaxyM34 ? "Galaxy M34 5G" : nil)
                if UserDefaults.standard.object(forKey: "clipboardEnabledV1") == nil {
                    applyClipboardSetting(ClipboardSetting(enabled: true, revision: 0))
                } else {
                    server?.syncClipboardSetting(clipboardSetting)
                }
            }
        case .paired(let value):
            paired = value
            let pin = value ? UserDefaults.standard.string(forKey: "trustedAndroidPinV1") : nil
            if smsPeerPin != pin || !value {
                smsPeerPin = pin
                smsMessages = []
                smsStatus = "Connect your phone to view SMS."
            }
            selectContactPeer(pin)
            contactsBridge.configure(port: value ? usbBridgePort : nil)
            if !value {
                pairingRevision += 1
                phoneName = nil
                dismissedNotifications = []
                desktopNotifications.clear()
                clearAlertUndo()
                chatMessages = []
                draft = ""
                UserDefaults.standard.removeObject(forKey: Self.chatHistoryKey)
            }
        case .text(let value): appendChat(value, outgoing: false)
        case .phoneState(let value):
            phoneState = value
            if value == nil || (pendingDnd != nil && pendingDnd == value?.dndEnabled) {
                finishDnd()
            }
            if value == nil || (pendingSoundMode != nil && pendingSoundMode == value?.soundMode) {
                finishSoundMode()
            }
        case .dndResult(let result):
            if pendingDnd != nil {
                if result == "denied" {
                    finishDnd("Allow Do Not Disturb access in Continuity on your phone.")
                } else if result == "failed" {
                    finishDnd("Couldn’t change Do Not Disturb on the phone.")
                }
            }
        case .soundResult(let result):
            if result == "denied" {
                finishSoundMode("Allow Do Not Disturb access in Continuity on your phone for Mute.")
            } else if result == "failed" {
                finishSoundMode("Couldn’t change sound mode on the phone.")
            } else if let current = phoneState {
                phoneState = current.withSoundMode(result)
                finishSoundMode()
            } else {
                finishSoundMode()
            }
        case .notificationsEnabled(let enabled):
            notificationsEnabled = enabled
            desktopNotifications.setEnabled(enabled && showsPhoneAlerts)
            if !enabled {
                phoneAlerts = []
                clearAlertUndo()
            }
        case .notification(let notification):
            recordNotificationApp(notification.app)
            guard showsPhoneAlerts,
                  !mutedNotificationApps.contains(notification.app),
                  !dismissedNotifications.contains(notification) else { return }
            dismissedNotifications.removeAll { $0.id == notification.id }
            if alertToRestore?.id == notification.id { clearAlertUndo() }
            if !phoneAlerts.contains(where: { $0.notification == notification }) {
                desktopNotifications.present(notification)
            }
            let previous = phoneAlerts.filter { $0.id != notification.id }
            phoneAlerts = Array(([PhoneAlert(notification: notification)] + previous).prefix(30))
        case .clipboardSetting(let remote):
            if remote.supersedes(clipboardSetting) { applyClipboardSetting(remote) }
        case .clipboardReceiverReady(let value):
            clipboardReceiverReady = value
            updateClipboardWatcher()
        case .clipboardReceived(let text, let reply):
            reply(receiveClipboard(text))
        case .filesAvailable(let value): fileLimit = value
        case .cancelAvailable(let value): cancelAvailable = value
        case .fileReceived(let value):
            receivedFile = value
            fileReceiveError = nil
            recordTransfer(value, outgoing: false)
        case .fileReceiveFailed(let value): fileReceiveError = value
        case .fileSent(let value, let saved):
            if let id = activeAttachmentID, let index = chatMessages.firstIndex(where: { $0.id == id }) {
                chatMessages[index].attachment?.result = value
                saveChat()
            }
            activeAttachmentID = nil
            if saved, let filename = outgoingFilename { recordTransfer(filename, outgoing: true) }
            outgoingFilename = nil
            sendingDroppedFile = false
            sendingFile = false
            cancelling = false
            sendProgress = nil
            fileStatus = value
        case .sendProgress(let progress):
            sendProgress = progress
            if progress.finishing && !cancelling { fileStatus = "Waiting for Android to save…" }
        case .receiveProgress(let progress):
            receiveProgress = progress
            if progress?.bytes == 0 { fileReceiveError = nil }
        }
        let transferring = sendingFile || receiveProgress != nil
        if transferring && transferActivity == nil {
            transferActivity = ProcessInfo.processInfo.beginActivity(
                options: .idleSystemSleepDisabled, reason: "Continuity file transfer"
            )
        } else if !transferring, let activity = transferActivity {
            ProcessInfo.processInfo.endActivity(activity)
            transferActivity = nil
        }
    }

    private func selectContactPeer(_ pin: String?) {
        guard contactsPin != pin else { return }
        contactsPin = pin
        contacts = []
        guard let pin else { return }
        contactQueue.async { [weak self, contactStore] in
            let saved = Result { try contactStore.load(pin: pin) }
            DispatchQueue.main.async {
                guard let self, self.contactsPin == pin else { return }
                switch saved {
                case .success(let contacts): self.contacts = contacts
                case .failure: self.contactsStatus = "Couldn’t open the contact list saved on this Mac."
                }
            }
        }
    }

    func refreshSMS() { server?.requestSMS() }

    func clearSMSSendStatus() { smsSendStatus = nil }

    func sendSMS(address: String, body: String) {
        guard let server, directSMSAllowed, !smsSending, Wire.smsDraft(address: address, body: body) != nil else { return }
        smsSendStatus = nil
        smsSending = true
        server.sendSMS(address: address, body: body)
    }

    func syncContacts() {
        guard contactsAvailable else { return }
        server?.requestContacts()
    }

    func setClipboardEnabled(_ enabled: Bool) {
        guard enabled != clipboardEnabled else { return }
        applyClipboardSetting(ClipboardSetting(enabled: enabled, revision: clipboardRevision + 1))
    }

    private func applyClipboardSetting(_ setting: ClipboardSetting) {
        clipboardEnabled = setting.enabled
        clipboardRevision = setting.revision
        UserDefaults.standard.set(setting.enabled, forKey: "clipboardEnabledV1")
        UserDefaults.standard.set(setting.revision, forKey: "clipboardRevisionV1")
        server?.syncClipboardSetting(setting)
        updateClipboardWatcher()
    }

    func toggleWirelessDnd() {
        guard connected, let state = phoneState, state.dndAllowed,
              let enabled = state.dndEnabled, let server, pendingDnd == nil else { return }
        pendingDnd = !enabled
        dndMessage = nil
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishDnd("Android hasn’t confirmed the Do Not Disturb change.")
        }
        dndTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: timeout)
        server.setPhoneDoNotDisturb(!enabled)
    }

    private func finishDnd(_ message: String? = nil) {
        dndTimeout?.cancel()
        dndTimeout = nil
        pendingDnd = nil
        dndMessage = message
    }

    func cycleSoundMode() {
        guard connected, let current = phoneState?.soundMode, let server, pendingSoundMode == nil else { return }
        let next: String
        switch current {
        case "sound": next = "vibrate"
        case "vibrate": next = "mute"
        default: next = "sound"
        }
        pendingSoundMode = next
        soundMessage = nil
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishSoundMode("Android hasn’t confirmed the sound mode change.")
        }
        soundTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: timeout)
        server.setPhoneSoundMode(next)
    }

    private func finishSoundMode(_ message: String? = nil) {
        soundTimeout?.cancel()
        soundTimeout = nil
        pendingSoundMode = nil
        soundMessage = message
    }

    private func updateClipboardWatcher() {
        clipboardWatcher?.invalidate()
        clipboardWatcher = nil
        clipboardStatus = nil
        guard clipboardEnabled && clipboardReceiverReady else { return }

        // Start with the next copy, without sending content copied before the link was ready.
        clipboardChangeCount = NSPasteboard.general.changeCount
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        timer.tolerance = 0.1
        clipboardWatcher = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    var canSendClipboard: Bool { connected && clipboardEnabled && clipboardReceiverReady }

    func sendCurrentClipboard() {
        checkClipboard(force: true)
    }

    private func checkClipboard(force: Bool = false) {
        guard canSendClipboard else { return }
        let board = NSPasteboard.general
        let count = board.changeCount
        guard force || count != clipboardChangeCount else { return }
        clipboardChangeCount = count

        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            clipboardStatus = "macOS denied clipboard access for Continuity."
            return
        }

        let protectedTypes = [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "org.nspasteboard.AutoGeneratedType"
        ].map(NSPasteboard.PasteboardType.init(rawValue:))
        guard let items = board.pasteboardItems else {
            clipboardStatus = "Could not read the Mac clipboard. Allow access if macOS asks, then copy again."
            return
        }
        guard items.count == 1, let item = items.first,
              !item.types.contains(where: protectedTypes.contains),
              let text = item.string(forType: .string) ?? board.string(forType: .string),
              !text.isEmpty,
              !text.hasPrefix("privcont://pair/") else {
            clipboardStatus = "Sync supports plain text. Protected copies stay on the Mac."
            return
        }
        guard board.changeCount == count else { return }
        server?.sendClipboard(text)
        clipboardStatus = "Forwarded the latest Mac copy."
    }

    private func receiveClipboard(_ text: String) -> String {
        guard connected, clipboardEnabled else { return "disabled" }
        guard !text.hasPrefix("privcont://pair/") else { return "failed" }
        let board = NSPasteboard.general
        board.clearContents()
        let copied = board.setString(text, forType: .string)
        clipboardChangeCount = board.changeCount
        if copied { clipboardStatus = "Copied from your phone. Ready to paste on this Mac." }
        return copied ? "copied" : "failed"
    }

    func setShowsPhoneAlerts(_ enabled: Bool) {
        showsPhoneAlerts = enabled
        UserDefaults.standard.set(enabled, forKey: "showsPhoneAlertsV1")
        desktopNotifications.setEnabled(enabled && notificationsEnabled)
        if !enabled { clearAlertUndo() }
    }

    func isNotificationAppEnabled(_ app: String) -> Bool {
        !mutedNotificationApps.contains(app)
    }

    func setNotificationApp(_ app: String, enabled: Bool) {
        if enabled {
            mutedNotificationApps.remove(app)
        } else {
            mutedNotificationApps.insert(app)
        }
        UserDefaults.standard.set(Array(mutedNotificationApps).sorted(), forKey: Self.mutedNotificationAppsKey)
    }

    func setAllNotificationApps(enabled: Bool) {
        if enabled {
            mutedNotificationApps.removeAll()
        } else {
            mutedNotificationApps = Set(knownNotificationApps)
        }
        UserDefaults.standard.set(Array(mutedNotificationApps).sorted(), forKey: Self.mutedNotificationAppsKey)
    }

    private func recordNotificationApp(_ app: String) {
        let name = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !knownNotificationApps.contains(name) else { return }
        knownNotificationApps.append(name)
        knownNotificationApps.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        UserDefaults.standard.set(knownNotificationApps, forKey: Self.knownNotificationAppsKey)
    }

    func refreshDesktopAlerts() { desktopNotifications.refreshPermission() }

    func consumeNotificationOpenRequest() -> Bool {
        guard shouldOpenNotifications else { return false }
        shouldOpenNotifications = false
        return true
    }

    func copyNotificationText(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        // Keep text from a mirrored notification on the Mac clipboard.
        clipboardChangeCount = board.changeCount
    }

    func dismissNotification(_ alert: PhoneAlert) {
        guard phoneAlerts.contains(where: { $0.id == alert.id }) else { return }
        clearAlertUndo()
        phoneAlerts.removeAll { $0.id == alert.id }
        desktopNotifications.dismiss(alert.id)
        dismissedNotifications = Array(([alert.notification] + dismissedNotifications).prefix(100))
        alertToRestore = alert
        let timeout = DispatchWorkItem { [weak self] in self?.clearAlertUndo() }
        alertUndoTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timeout)
    }

    func undoNotificationDismissal() {
        guard let alert = alertToRestore else { return }
        clearAlertUndo()
        dismissedNotifications.removeAll { $0.id == alert.id }
        phoneAlerts = ([alert] + phoneAlerts.prefix(29)).sorted { $0.receivedAt > $1.receivedAt }
    }

    private func clearAlertUndo() {
        alertUndoTimeout?.cancel()
        alertUndoTimeout = nil
        alertToRestore = nil
    }

    func cancelFile() {
        guard canCancelFile else { return }
        cancelling = true
        fileStatus = "Cancelling transfer…"
        server?.cancelFile()
    }

    func send() {
        guard connected, let server,
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...Wire.textLimit).contains(draft.utf8.count) else { return }
        server.sendText(draft)
        appendChat(draft, outgoing: true)
        draft = ""
    }

    private func appendChat(_ text: String, outgoing: Bool) {
        appendChat(ChatMessage(text: text, outgoing: outgoing))
    }

    private func appendChat(_ message: ChatMessage) {
        chatMessages = Array((chatMessages + [message]).suffix(Self.chatHistoryLimit))
        saveChat()
    }

    private func saveChat() {
        if let data = try? JSONEncoder().encode(chatMessages) {
            UserDefaults.standard.set(data, forKey: Self.chatHistoryKey)
        }
    }

    func openReceivedFile(_ transfer: RecentTransfer) {
        guard !transfer.outgoing else { return }
        let name = transfer.filename
        guard !name.isEmpty, !name.contains("/"), name != ".", name != "..",
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        else { return }
        let directory = downloads.appendingPathComponent("Continuity", isDirectory: true)
        let url = directory.appendingPathComponent(name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else {
            fileStatus = "Couldn’t find “\(name)” in Downloads / Continuity. It may have moved."
            return
        }
        if !NSWorkspace.shared.open(url) {
            fileStatus = "Couldn’t open “\(name)”. Try Open With in Finder."
        }
    }

    private func recordTransfer(_ filename: String, outgoing: Bool) {
        recentTransfers = Array(
            ([RecentTransfer(filename: filename, outgoing: outgoing)] + recentTransfers).prefix(Self.transferHistoryLimit)
        )
        if let data = try? JSONEncoder().encode(recentTransfers) {
            UserDefaults.standard.set(data, forKey: Self.transferHistoryKey)
        }
    }

    func forget() {
        applyClipboardSetting(ClipboardSetting(enabled: false, revision: 0))
        receivedFile = nil
        fileReceiveError = nil
        fileStatus = nil
        server?.forgetPhone()
    }

    func reconnect() {
        guard !connecting, let server else { return }
        connecting = true
        status = "Connecting…"
        server.reconnect { [weak self] in
            DispatchQueue.main.async {
                self?.connecting = false
            }
        }
    }

    func measurePing() {
        guard connected, !pinging, let server else { return }
        pinging = true
        pingResetWorkItem?.cancel()
        server.ping { [weak self] ms in
            DispatchQueue.main.async {
                guard let self else { return }
                self.pinging = false
                self.pingLatencyMs = ms
                guard ms != nil else { return }
                let reset = DispatchWorkItem { [weak self] in
                    self?.pingLatencyMs = nil
                }
                self.pingResetWorkItem = reset
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: reset)
            }
        }
    }

    func sendDroppedFile(_ url: URL) -> Bool {
        guard canChooseFile, url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let server else { return false }
        outgoingFilename = url.lastPathComponent
        sendingDroppedFile = true
        sendingFile = true
        fileStatus = "Sending file…"
        server.sendFile(url)
        return true
    }

    func chooseFile() {
        presentFilePicker(showInChat: false)
    }

    func chooseChatAttachment(smsThread: Int64? = nil) {
        presentFilePicker(showInChat: true, smsThread: smsThread)
    }

    private func presentFilePicker(showInChat: Bool, smsThread: Int64? = nil) {
        guard canChooseFile else { return }
        choosingFile = true
        let revision = pairingRevision
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Send"
        if smsThread != nil {
            panel.message = "Send a file to your paired phone through Continuity."
        }
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingFile = false
            guard response == .OK, let url = panel.url, self.canChooseFile,
                  self.pairingRevision == revision, let server = self.server else { return }
            let filename = url.lastPathComponent
            self.outgoingFilename = filename
            self.sendingFile = true
            self.fileStatus = "Sending file…"
            if showInChat {
                let message = ChatMessage(text: filename, outgoing: true, attachment: .init(), smsThread: smsThread)
                self.activeAttachmentID = message.id
                self.appendChat(message)
            }
            server.sendFile(url)
        }
    }
}
