import AppKit
import ContinuityCore
import SwiftUI

@main
struct ContinuityApp: App {
    @StateObject private var model = MacModel()

    var body: some Scene {
        WindowGroup("Continuity") {
            ContinuityWorkspace(model: model)
                .frame(minWidth: 920, minHeight: 620)
        }
        .defaultSize(width: 1160, height: 760)
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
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
    @Published var status = "Starting"
    @Published var offer: String?
    @Published var manualRoute: String?
    @Published var paired = false
    @Published var connected = false
    @Published private(set) var connectedGalaxyM34 = false
    @Published private(set) var phoneName: String?
    @Published private(set) var usbLink = false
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
    @Published private(set) var phoneState: Wire.PhoneState?
    @Published private(set) var pendingDnd: Bool?
    @Published private(set) var dndMessage: String?
    private var dndTimeout: DispatchWorkItem?
    @Published private(set) var phoneAlerts: [PhoneAlert] = []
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
    private var outgoingFilename: String?
    var canChooseFile: Bool { connected && filesAvailable && !sendingFile && !choosingFile }
    @Published private(set) var sendingFile = false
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
    var server: ContinuityServer?

    init() {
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
                            self.contactsStatus = result.added == 0 ? "No new contacts." : "Added \(result.added) new contacts."
                        }
                    case .failure:
                        self.contactsStatus = "Couldn’t save contacts on this Mac. Try syncing again."
                    }
                }
            }
        case .connected(let value, let galaxyM34, let name):
            connectedGalaxyM34 = value && galaxyM34
            connected = value
            if value {
                phoneName = name ?? (galaxyM34 ? "Galaxy M34 5G" : nil)
                setClipboardEnabled(true)
            }
        case .paired(let value):
            paired = value
            selectContactPeer(value ? UserDefaults.standard.string(forKey: "trustedAndroidPinV1") : nil)
            contactsBridge.configure(port: value ? usbBridgePort : nil)
            if !value {
                pairingRevision += 1
                phoneName = nil
                dismissedNotifications = []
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
        case .dndResult(let result):
            if pendingDnd != nil {
                if result == "denied" {
                    finishDnd("Allow Do Not Disturb access in Continuity on your phone.")
                } else if result == "failed" {
                    finishDnd("Couldn’t change Do Not Disturb on the phone.")
                }
            }
        case .notificationsEnabled(let enabled):
            notificationsEnabled = enabled
            if !enabled {
                phoneAlerts = []
                clearAlertUndo()
            }
        case .notification(let notification):
            guard !dismissedNotifications.contains(notification) else { return }
            dismissedNotifications.removeAll { $0.id == notification.id }
            if alertToRestore?.id == notification.id { clearAlertUndo() }
            let previous = phoneAlerts.filter { $0.id != notification.id }
            phoneAlerts = Array(([PhoneAlert(notification: notification)] + previous).prefix(30))
        case .clipboardReceiverReady(let value):
            clipboardReceiverReady = value
            updateClipboardWatcher()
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

    func syncContacts() {
        guard contactsAvailable else { return }
        server?.requestContacts()
    }

    func setClipboardEnabled(_ enabled: Bool) {
        clipboardEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "clipboardEnabledV1")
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

    private func checkClipboard() {
        let board = NSPasteboard.general
        let count = board.changeCount
        guard count != clipboardChangeCount else { return }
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
              !text.hasPrefix("privcont://pair/"),
              (1...Wire.textLimit).contains(text.utf8.count) else {
            clipboardStatus = "Sync supports plain text up to 4 KB. Protected copies stay on the Mac."
            return
        }
        guard board.changeCount == count else { return }
        server?.sendClipboard(text)
        clipboardStatus = "Forwarded the latest Mac copy."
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

    private func recordTransfer(_ filename: String, outgoing: Bool) {
        recentTransfers = Array(
            ([RecentTransfer(filename: filename, outgoing: outgoing)] + recentTransfers).prefix(Self.transferHistoryLimit)
        )
        if let data = try? JSONEncoder().encode(recentTransfers) {
            UserDefaults.standard.set(data, forKey: Self.transferHistoryKey)
        }
    }

    func forget() {
        setClipboardEnabled(false)
        receivedFile = nil
        fileReceiveError = nil
        fileStatus = nil
        server?.forgetPhone()
    }

    func chooseFile() {
        presentFilePicker(showInChat: false)
    }

    func chooseChatAttachment() {
        presentFilePicker(showInChat: true)
    }

    private func presentFilePicker(showInChat: Bool) {
        guard canChooseFile else { return }
        choosingFile = true
        let revision = pairingRevision
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Send"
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
                let message = ChatMessage(text: filename, outgoing: true, attachment: .init())
                self.activeAttachmentID = message.id
                self.appendChat(message)
            }
            server.sendFile(url)
        }
    }
}

struct PhoneNotificationsCard: View {
    let connected: Bool
    let enabled: Bool
    let alerts: [PhoneAlert]
    let canUndoDismissal: Bool
    let dismiss: (PhoneAlert) -> Void
    let undoDismissal: () -> Void
    let copy: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Phone notifications", systemImage: "bell")
                .font(.headline)
            if !connected {
                Text("Waiting for your phone to reconnect.")
                    .foregroundStyle(.secondary)
            } else if !enabled {
                Text("On Android, tap your Mac card, turn on Mirror notifications, and grant notification access.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if alerts.isEmpty {
                    Text("New phone notifications will appear here.")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(alerts) { alert in
                                PhoneNotificationRow(alert: alert, dismiss: { dismiss(alert) }, copy: copy)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                if canUndoDismissal {
                    HStack {
                        Text("Notification dismissed").foregroundStyle(.secondary)
                        Spacer()
                        Button("Undo", action: undoDismissal)
                            .accessibilityLabel("Undo notification dismissal")
                    }
                    .font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .continuityCard()
    }

}

private final class NotificationSwipeState: ObservableObject {
    @Published var translation: CGFloat = 0
    @Published var copyRevealed = false
}

private struct PhoneNotificationRow: View {
    let alert: PhoneAlert
    let dismiss: () -> Void
    let copy: (String) -> Void
    @StateObject private var swipe = NotificationSwipeState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let copyWidth: CGFloat = 94
    private var cardOffset: CGFloat {
        let origin = swipe.copyRevealed ? -copyWidth : 0
        return min(110, max(alert.visibleText == nil ? 0 : -copyWidth, origin + swipe.translation))
    }

    var body: some View {
        content
            .background {
                ContinuityPalette.card(for: colorScheme)
                    .overlay { Rectangle().fill(.quaternary) }
            }
            .contentShape(Rectangle())
            .offset(x: cardOffset)
            .gesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { value in
                    let delta = value.translation
                    swipe.translation = abs(delta.width) > abs(delta.height) ? delta.width : 0
                }
                .onEnded { value in
                    let delta = value.translation
                    finishSwipe(abs(delta.width) > abs(delta.height) ? delta.width : 0)
                })
            .background {
                if cardOffset > 0 {
                    Color.red.opacity(0.85)
                    Image(systemName: "xmark")
                        .foregroundStyle(.white)
                        .frame(width: 48)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                } else if cardOffset < 0, let text = alert.visibleText {
                    Button {
                        copy(text)
                        settle(revealCopy: false)
                    } label: {
                        Label("Copy text", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: copyWidth)
                            .frame(maxHeight: .infinity)
                            .background(ContinuityPalette.actionBlue)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(swipe.copyRevealed)
                    .accessibilityHidden(!swipe.copyRevealed)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .background {
                NotificationHorizontalScroll(
                    onChange: { swipe.translation = $0 },
                    onFinish: finishSwipe
                )
            }
            .contextMenu {
                if let text = alert.visibleText {
                    Button("Copy text", systemImage: "doc.on.doc") { copy(text) }
                }
                Button("Dismiss", systemImage: "xmark", action: dismiss)
            }
    }

    private func finishSwipe(_ translation: CGFloat) {
        if translation >= 64, !swipe.copyRevealed {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { dismiss() }
        } else if translation >= 28 {
            settle(revealCopy: false)
        } else if translation <= -32, alert.visibleText != nil {
            settle(revealCopy: true)
        } else {
            settle(revealCopy: swipe.copyRevealed)
        }
    }

    private func settle(revealCopy: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            swipe.translation = 0
            swipe.copyRevealed = revealCopy
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: alert.notification.app).font(.caption.bold()).lineLimit(1)
                Spacer(minLength: 8)
                Text(alert.receivedAt, style: .time).font(.caption)
            }
            .foregroundStyle(.secondary)
            if let title = alert.notification.title {
                Text(verbatim: title).font(.subheadline.bold())
            }
            if let body = alert.notification.body {
                Text(verbatim: body).font(.subheadline)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PairingDashboard: View {
    @ObservedObject var model: MacModel

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect your Android phone")
                    .font(.title2.bold())
                Text("Scan a one-time code from the Continuity Android app. Pairing stays on your local network and the code expires in two minutes.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(model.offer == nil ? "Create pairing code" : "Generate new code") {
                    model.server?.openPairing()
                }
                .buttonStyle(ContinuityPrimaryButtonStyle())
                .disabled(!model.available)
                .keyboardShortcut("p", modifiers: [.command])
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 12) {
                if let offer = model.offer, let code = PairingQRCode.image(for: offer) {
                    Image(code, scale: 1, label: Text("Android pairing QR code"))
                        .interpolation(.none)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Button("Copy pairing code") {
                        NSPasteboard.general.prepareForNewContents(with: [.currentHostOnly])
                        NSPasteboard.general.setString(offer, forType: .string)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 78, weight: .light))
                        .foregroundStyle(.tertiary)
                        .frame(width: 190, height: 190)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .padding(28)
        .continuityCard()
    }
}

private final class ForgetButtonHover: ObservableObject {
    @Published var isHovered = false
}

struct DeviceCard: View {
    @ObservedObject var model: MacModel
    @StateObject private var forgetButtonHover = ForgetButtonHover()
    private static let galaxyM34Image = Bundle.main.url(forResource: "GalaxyM34", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        HStack(spacing: 16) {
            Group {
                if model.connectedGalaxyM34, let image = Self.galaxyM34Image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    ZStack {
                        Circle().fill(ContinuityPalette.brandGradient.opacity(0.16))
                        Image(systemName: "iphone.gen3")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(ContinuityPalette.blue)
                    }
                }
            }
            .frame(width: 54, height: 54)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.phoneName ?? "Android phone")
                    .font(.headline)
                    .lineLimit(2)
                Label(model.connected ? "Connected on your local network" : "Waiting for your phone to reconnect", systemImage: model.connected ? "checkmark.circle.fill" : "clock")
                    .font(.subheadline)
                    .foregroundStyle(model.connected ? .green : .secondary)
            }
            Spacer()
            Button("Forget Phone") {
                model.confirmingForget = true
            }
            .buttonStyle(ContinuityPrimaryButtonStyle(
                showsDestructiveHover: forgetButtonHover.isHovered
            ))
            .fixedSize()
            .onHover { forgetButtonHover.isHovered = $0 }
            .alert("Forget this phone?", isPresented: $model.confirmingForget) {
                Button("Cancel", role: .cancel) {}
                Button("Forget Phone", role: .destructive, action: model.forget)
            } message: {
                Text("You’ll need a new pairing code to connect it again.")
            }
        }
        .padding(20)
        .continuityCard()
    }
}

struct TransferCard: View {
    @ObservedObject var model: MacModel

    private var currentTransfer: (label: String, progress: ContinuityServer.TransferProgress)? {
        if let progress = model.sendProgress { return ("Sending file", progress) }
        if let progress = model.receiveProgress { return ("Receiving file", progress) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(currentTransfer?.label ?? "Files")
                        .font(.title3.bold())
                    Text(transferSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Send file", systemImage: "paperplane.fill", action: model.chooseFile)
                    .buttonStyle(ContinuityPrimaryButtonStyle())
                    .disabled(!model.canChooseFile)
            }

            if let transfer = currentTransfer {
                TransferProgressView(label: transfer.label, progress: transfer.progress)
                HStack {
                    if let status = model.fileStatus { Text(status).foregroundStyle(.secondary) }
                    Spacer()
                    if model.canCancelFile {
                        Button("Cancel transfer", role: .destructive, action: model.cancelFile)
                            .buttonStyle(.bordered)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.left.arrow.right")
                        .foregroundStyle(ContinuityPalette.blue)
                        .accessibilityHidden(true)
                    Text("Choose any file to send. There’s no app file-size limit.")
                        .foregroundStyle(.secondary)
                }
                if let status = model.fileStatus { Text(status).font(.subheadline).foregroundStyle(.secondary) }
            }
            if !model.recentTransfers.isEmpty {
                DisclosureGroup("Recent transfers") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.recentTransfers) { transfer in
                            HStack(spacing: 8) {
                                Label(transfer.filename, systemImage: transfer.outgoing ? "arrow.up" : "arrow.down")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .accessibilityLabel("\(transfer.outgoing ? "Sent" : "Received") \(transfer.filename)")
                                Spacer()
                                Text(transfer.time.formatted(date: .abbreviated, time: .shortened))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                        }
                    }
                    .padding(.top, 10)
                }
            }
        }
        .padding(22)
        .continuityCard(prominent: currentTransfer != nil)
    }

    private var transferSubtitle: String {
        if !model.connected { return "Your phone will be ready when it reconnects." }
        if model.fileLimit == Wire.legacyFileLimit { return "Update Android to send files over 16 MiB." }
        return "Received files are saved in Downloads / Continuity."
    }
}

private struct TransferProgressView: View {
    let label: String
    let progress: ContinuityServer.TransferProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let total = progress.total, total > 0, !progress.finishing {
                ProgressView(value: min(1, Double(progress.bytes) / Double(total)))
                    .tint(ContinuityPalette.blue)
                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file))
                    Spacer()
                    Text("of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .tint(ContinuityPalette.blue)
                Text(progress.finishing ? "Finishing securely…" : ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) progress")
    }
}

struct ClipboardCard: View {
    @ObservedObject var model: MacModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: "doc.on.clipboard")
                    .font(.title3)
                    .foregroundStyle(ContinuityPalette.blue)
                    .accessibilityHidden(true)
                Spacer()
                Toggle("Clipboard sharing", isOn: Binding(
                    get: { model.clipboardEnabled }, set: model.setClipboardEnabled
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("Clipboard sharing")
            }
            Text("Clipboard sharing").font(.headline)
            Text(model.clipboardEnabled
                 ? (model.clipboardReceiverReady ? "New plain-text copies on this Mac will be available to paste on your phone." : "Waiting for Android to enable clipboard sharing.")
                 : "Keep copied text on this Mac until you turn it on.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let status = model.clipboardStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .continuityCard()
    }
}

struct ActivityCard: View {
    @ObservedObject var model: MacModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Latest activity").font(.headline)
            if let error = model.fileReceiveError {
                ActivityRow(icon: "exclamationmark.triangle.fill", color: .red, title: "File transfer needs attention", detail: error)
            } else if let name = model.receivedFile {
                ActivityRow(icon: "arrow.down.doc.fill", color: .green, title: "Received \(name)", detail: "Saved to Downloads / Continuity")
            } else if let received = model.received {
                ActivityRow(icon: "text.bubble.fill", color: ContinuityPalette.blue, title: "Message received", detail: received)
            } else {
                ActivityRow(icon: "shield.checkered", color: ContinuityPalette.blue, title: "Ready for a private transfer", detail: "Pairing and transfer stay on your local network.")
            }
        }
        .padding(20)
        .continuityCard()
    }
}

private struct ActivityRow: View {
    let icon: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct FallbackCard: View {
    let route: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connection fallback").font(.headline)
            Text("If discovery is blocked by the network, enter this address in Continuity on Android.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let route {
                Text(route)
                    .font(.system(.body, design: .monospaced, weight: .medium))
                    .textSelection(.enabled)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Text("Available after the local listener starts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .continuityCard()
    }
}

struct ChatView: View {
    @ObservedObject var model: MacModel

    var body: some View {
        VStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView {
                    if model.chatMessages.isEmpty {
                        Text("No messages yet")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(model.chatMessages) { message in
                                MacChatBubble(message: message, model: model)
                                    .id(message.id)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .onAppear {
                    if let last = model.chatMessages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
                .onChange(of: model.chatMessages.last?.id) { id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            if !model.connected {
                Text("Waiting for your phone to reconnect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if model.draft.utf8.count > Wire.textLimit {
                Text("Message is too long.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            GlowingMessageField(
                text: $model.draft,
                isEnabled: model.connected &&
                    !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    model.draft.utf8.count <= Wire.textLimit,
                canAttach: model.canChooseFile,
                attach: model.chooseChatAttachment,
                send: model.send
            )
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420)
        .background(ContinuityBackground())
    }
}

private struct MacChatBubble: View {
    let message: ChatMessage
    let model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
            if let attachment = message.attachment {
                attachmentBubble(attachment)
            } else {
                Text(message.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(message.outgoing ? Color.white : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        message.outgoing ? ContinuityPalette.actionBlue : ContinuityPalette.card(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 14)
                    )
            }
            Text("\(message.outgoing ? "You" : model.phoneName ?? "Phone") · \(message.time.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 360, alignment: message.outgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: message.outgoing ? .trailing : .leading)
    }

    private func attachmentBubble(_ attachment: ChatMessage.Attachment) -> some View {
        let active = message.id == model.activeAttachmentID
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(message.text)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } icon: {
                Image(systemName: "doc")
                    .foregroundStyle(ContinuityPalette.blue)
            }
            .font(.body.weight(.semibold))

            if active {
                if let progress = model.sendProgress {
                    TransferProgressView(label: "Attachment", progress: progress)
                } else {
                    ProgressView()
                        .tint(ContinuityPalette.blue)
                        .accessibilityLabel("Attachment progress")
                }
                HStack {
                    Text(model.fileStatus ?? "Sending file…")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.canCancelFile {
                        Button("Cancel", role: .destructive, action: model.cancelFile)
                            .accessibilityLabel("Cancel attachment transfer")
                    }
                }
                .font(.subheadline)
            } else {
                Text(attachment.result ?? "Transfer interrupted.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(ContinuityPalette.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct GlowingMessageField: View {
    @Binding var text: String
    let isEnabled: Bool
    let canAttach: Bool
    let attach: () -> Void
    let send: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            TextField("Message to your phone…", text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.94) : Color.black.opacity(0.88))
                .onSubmit(send)

            Button(action: attach) {
                Image(systemName: "paperclip")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canAttach ? Color.primary : Color.secondary.opacity(0.55))
            .background(Color.secondary.opacity(0.12), in: Circle())
            .disabled(!canAttach)
            .accessibilityLabel("Attach file")
            .help("Attach file")

            Button(action: send) {
                Image(systemName: "paperplane")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isEnabled ? .white : .secondary)
            .background {
                Circle().fill(isEnabled ? ContinuityPalette.actionBlue : Color.secondary.opacity(0.18))
            }
            .disabled(!isEnabled)
            .accessibilityLabel("Send message")
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background {
            Capsule()
                .fill(fieldFill)
                .shadow(color: ContinuityPalette.blue.opacity(colorScheme == .dark ? 0.28 : 0.2), radius: 12, y: 4)
        }
        .overlay {
            Capsule()
                .strokeBorder(ContinuityPalette.blue, lineWidth: 1.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick message")
    }

    private var fieldFill: LinearGradient {
        let base = ContinuityPalette.canvas(for: colorScheme)
        return LinearGradient(
            colors: [ContinuityPalette.blue.opacity(colorScheme == .dark ? 0.18 : 0.08), base, base],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

private struct ContinuityBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ContinuityPalette.canvas(for: colorScheme)
            .ignoresSafeArea()
    }
}

private enum ContinuityPalette {
    static let blue = color(0x2D7FF9)
    static let actionBlue = color(0x1764D6)
    static let actionRed = color(0xB42335)
    static let brandGradient = LinearGradient(
        colors: [color(0x1C2C41), actionBlue], startPoint: .topLeading, endPoint: .bottomTrailing
    )

    static func canvas(for scheme: ColorScheme) -> Color {
        color(scheme == .dark ? 0x101317 : 0xF4F6F8)
    }

    static func card(for scheme: ColorScheme) -> Color {
        scheme == .dark ? color(0x1D242D) : .white
    }

    static func color(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

private struct ContinuityPrimaryButtonStyle: ButtonStyle {
    var showsDestructiveHover = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showsDestructiveHover)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        guard isEnabled else {
            return ContinuityPalette.color(colorScheme == .dark ? 0x2A333E : 0xEFF2F6)
        }
        let color = showsDestructiveHover ? ContinuityPalette.actionRed : ContinuityPalette.actionBlue
        return color.opacity(isPressed ? 0.8 : 1)
    }
}

private struct ContinuityCardModifier: ViewModifier {
    let prominent: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(ContinuityPalette.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(prominent ? ContinuityPalette.blue.opacity(0.3) : Color.primary.opacity(0.08), lineWidth: prominent ? 1.5 : 1)
            }
            .shadow(color: Color.black.opacity(0.045), radius: 16, y: 6)
    }
}

private extension View {
    func continuityCard(prominent: Bool = false) -> some View {
        modifier(ContinuityCardModifier(prominent: prominent))
    }
}
