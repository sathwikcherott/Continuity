import AppKit
import ContinuityCore
import ServiceManagement
import SwiftUI

private final class WorkspaceState: ObservableObject {
    @Published var page: WorkspacePage = .dashboard
    @Published var hoveredPage: WorkspacePage?
    @Published var placeholder: String?
    @Published var alertsFeedback: String?
    @Published var album: PhoneAlbum = .all
    @Published var selection: [Data] = []
    @Published var photoPreview: PhotoPreviewSelection<Data>?
    @Published var multipleSelection = false
    @Published var fileDragIsTargeted = false
    @Published var galleryColumns = 1

    func open(_ album: PhoneAlbum) {
        self.album = album
        selection = []
        photoPreview = nil
    }

    func select(_ photo: PhonePhoto) {
        if !multipleSelection && !NSEvent.modifierFlags.contains(.command) {
            selection = [photo.id]
        } else if let index = selection.firstIndex(of: photo.id) {
            selection.remove(at: index)
        } else {
            selection.append(photo.id)
        }
    }
}

private enum DroppedFileProgressLocation: String {
    case dashboard
    case files

    var page: WorkspacePage { self == .dashboard ? .dashboard : .files }
}

private enum WorkspacePage: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case files = "Files"
    case photos = "Photos"
    case messages = "Messages"
    case clipboard = "Clipboard"
    case contacts = "Contacts"
    case mirror = "Screen Share"
    case notifications = "Notifications"
    case settings = "Settings"

    var id: Self { self }
    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2.fill"
        case .files: return "folder.fill"
        case .photos: return "photo.on.rectangle.angled"
        case .messages: return "bubble.left.and.bubble.right.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .contacts: return "person.2.fill"
        case .mirror: return "rectangle.on.rectangle"
        case .notifications: return "bell.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct ContinuityWorkspace: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("droppedFileProgressLocation") private var droppedFileProgressLocation: DroppedFileProgressLocation = .dashboard
    @AppStorage("largePhotoThumbnailsV1") private var largeThumbnails = false
    @ObservedObject var model: MacModel
    @StateObject private var state = WorkspaceState()
    @ObservedObject var phoneGallery: PhoneGallery
    @StateObject private var usbPhone = USBPhoneStatus()
    @StateObject private var mirror = USBMirrorSession()
    @StateObject private var wirelessMirrorWindow = WirelessMirrorWindowController()
    @StateObject private var phoneFiles = PhoneFilesPresentation()

    private var photos: [PhonePhoto] { phoneGallery.photos(in: state.album) }
    private var usesWirelessGallery: Bool { model.connected && phoneGallery.device == nil }
    private var galleryTotal: Int { phoneGallery.total(in: state.album) }

    private struct GalleryConnection: Equatable {
        let paired: Bool
        let hasScanned: Bool
        let device: USBPhoneStorage.Device?
    }

    private var selectedPhoto: PhonePhoto? { photos.first { $0.id == state.selection.last } }
    private var wirelessDndAvailable: Bool {
        model.phoneState?.dndAllowed == true && model.phoneState?.dndEnabled != nil
    }
    private var displayedSoundMode: String? {
        model.pendingSoundMode ?? model.phoneState?.soundMode
    }
    private var soundModeIcon: String {
        switch displayedSoundMode {
        case "sound": return "speaker.wave.2.fill"
        case "vibrate": return "iphone.radiowaves.left.and.right"
        case "mute": return "speaker.slash.fill"
        default: return "speaker.wave.2"
        }
    }
    private var soundModeHelp: String {
        if !model.connected { return "Connect your phone to change sound mode" }
        switch displayedSoundMode {
        case "sound": return "Sound mode: Sound · Click to switch to Vibrate"
        case "vibrate": return "Sound mode: Vibrate · Click to switch to Mute"
        case "mute": return "Sound mode: Mute · Click to switch to Sound"
        default: return "Update Continuity on your phone to control sound mode"
        }
    }
    private var dndEnabled: Bool? {
        wirelessDndAvailable ? model.phoneState?.dndEnabled : usbPhone.enabled ?? model.phoneState?.dndEnabled
    }
    private var canToggleDnd: Bool {
        model.pendingDnd == nil && !usbPhone.changing && (wirelessDndAvailable || usbPhone.enabled != nil)
    }
    private var dndHelp: String {
        if wirelessDndAvailable { return "Toggle Do Not Disturb on the phone over Wi-Fi" }
        if usbPhone.enabled != nil { return "Toggle Do Not Disturb on the phone over USB" }
        if model.phoneState?.dndAllowed == false { return "Allow Do Not Disturb access in Continuity on your phone" }
        return "Connect your phone to control Do Not Disturb"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 252)
                .background(GoogleTheme.rail(for: colorScheme))
            Rectangle()
                .fill(GoogleTheme.outlineVariant(for: colorScheme).opacity(0.45))
                .frame(width: 1)
            VStack(alignment: .leading, spacing: 18) {
                header
                pageContent
                if let placeholder = state.placeholder {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(GoogleTheme.primary(for: colorScheme))
                        Text(placeholder)
                            .font(.subheadline)
                            .foregroundStyle(GoogleTheme.onSurface(for: colorScheme))
                        Spacer()
                        Button {
                            state.placeholder = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss notice")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        GoogleTheme.surfaceTonal(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(GoogleTheme.canvas(for: colorScheme))
        }
        .contentShape(Rectangle())
        .overlay {
            let showDropPrompt = state.fileDragIsTargeted && model.canChooseFile
            ZStack {
                if showDropPrompt {
                    WindowFileDropPrompt()
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: showDropPrompt)
            .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            state.fileDragIsTargeted = false
            guard urls.count == 1, let url = urls.first, model.sendDroppedFile(url) else { return false }
            state.page = droppedFileProgressLocation.page
            state.placeholder = nil
            return true
        } isTargeted: { isTargeted in
            state.fileDragIsTargeted = isTargeted
        }
        .tint(GoogleTheme.primary(for: colorScheme))
        .onAppear {
            openNotificationsIfRequested()
            wirelessMirrorWindow.update(sharing: model.screenMirror.sharing, screen: model.screenMirror, server: model.server)
        }
        .onChange(of: model.shouldOpenNotifications) { _ in openNotificationsIfRequested() }
        .onChange(of: model.screenMirror.sharing) { sharing in
            wirelessMirrorWindow.update(sharing: sharing, screen: model.screenMirror, server: model.server)
        }
        .task { await usbPhone.watch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshDesktopAlerts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            mirror.stop()
            wirelessMirrorWindow.closeWithoutStopping()
        }
        .onChange(of: model.wirelessPhotoAccess) { access in
            if access != .allowed { phoneGallery.phonePreviews.reset() }
        }
        .task(id: GalleryConnection(paired: model.paired, hasScanned: usbPhone.hasScanned, device: usbPhone.device)) {
            guard usbPhone.hasScanned || !model.paired else { return }
            phoneGallery.updateDevice(usbPhone.device, paired: model.paired, album: state.album)
        }
        .task(id: state.alertsFeedback) {
            guard state.alertsFeedback != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { state.alertsFeedback = nil }
        }
        .sheet(isPresented: $phoneFiles.isPresented) {
            PhoneFilesView(connection: model) { phoneFiles.isPresented = false }
        }
    }

    private func openNotificationsIfRequested() {
        guard model.consumeNotificationOpenRequest() else { return }
        state.page = .notifications
        state.placeholder = nil
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(GoogleTheme.primary(for: colorScheme))
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(GoogleTheme.onPrimary(for: colorScheme))
                }
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Continuity")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                    Text("Local companion")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    GoogleIconBadge(systemImage: "iphone", tone: model.connected ? .primary : .neutral, size: 30, iconSize: 13, circular: true)
                    Text(model.phoneName ?? (model.paired ? "Android phone" : "No paired phone"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                GoogleStatusPill(
                    text: model.connected ? (model.usbLink ? "USB connected" : "LAN connected") : model.paired ? "Waiting to reconnect" : "Disconnected",
                    tone: model.connected ? .connected : (model.paired ? .warning : .neutral)
                )
                .help(model.status)
                batteryLabel
                if model.connected {
                    Button {
                        model.measurePing()
                    } label: {
                        HStack(spacing: 6) {
                            if model.pinging {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "waveform.path.ecg")
                                    .font(.caption.weight(.semibold))
                            }
                            Text(model.pinging ? "Pinging…" : model.pingLatencyMs.map { "\($0) ms" } ?? "Ping")
                                .contentTransition(.opacity)
                                .animation(.easeInOut(duration: 0.35), value: model.pingLatencyMs)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                    .disabled(model.pinging)
                    .help("Measure round-trip latency to your phone")
                } else {
                    Button {
                        model.reconnect()
                    } label: {
                        HStack(spacing: 6) {
                            if model.connecting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .font(.caption.weight(.semibold))
                            }
                            Text(model.connecting ? "Connecting…" : "Connect")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .filled, compact: true))
                    .disabled(model.connecting)
                    .help("Prompt for Keychain access if needed and refresh the connection search")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .googleCard(cornerRadius: 16)

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick controls")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .padding(.horizontal, 4)

                HStack(spacing: 8) {
                    quickToggleTile(
                        title: "Clipboard sharing",
                        icon: "doc.on.clipboard.fill",
                        active: model.clipboardEnabled,
                        help: "Clipboard sharing"
                    ) {
                        model.setClipboardEnabled(!model.clipboardEnabled)
                    }

                    quickToggleTile(
                        title: "Phone alerts",
                        icon: model.showsPhoneAlerts ? "bell.fill" : "bell.slash.fill",
                        active: model.showsPhoneAlerts,
                        accessibilityValue: model.showsPhoneAlerts ? "On" : "Off",
                        help: model.showsPhoneAlerts ? "Turn off phone alerts on this Mac" : "Turn on phone alerts on this Mac"
                    ) {
                        let enabled = !model.showsPhoneAlerts
                        model.setShowsPhoneAlerts(enabled)
                        state.alertsFeedback = enabled ? "Phone alerts on" : "Phone alerts off"
                    }

                    quickToggleTile(
                        title: "Phone Do Not Disturb",
                        icon: dndEnabled == true ? "moon.fill" : "moon",
                        active: dndEnabled == true,
                        disabled: !canToggleDnd,
                        accessibilityValue: dndEnabled.map { $0 ? "On" : "Off" } ?? "Unavailable",
                        help: dndHelp
                    ) {
                        if wirelessDndAvailable { model.toggleWirelessDnd() } else { usbPhone.toggle() }
                    }

                    quickToggleTile(
                        title: "Phone sound mode",
                        icon: soundModeIcon,
                        active: displayedSoundMode == "sound" || displayedSoundMode == "vibrate",
                        disabled: !model.connected || model.phoneState?.soundMode == nil || model.pendingSoundMode != nil,
                        accessibilityValue: displayedSoundMode?.capitalized ?? "Unavailable",
                        help: soundModeHelp
                    ) {
                        model.cycleSoundMode()
                    }
                }

                if let feedback = state.alertsFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .padding(.horizontal, 4)
                }
                if let message = model.soundMessage ?? model.dndMessage ?? usbPhone.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .padding(.horizontal, 4)
                } else if model.phoneState?.dndAllowed == false && usbPhone.enabled == nil {
                    Text("Allow DND access in Continuity on your phone.")
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .padding(.horizontal, 4)
                }
            }

            Divider()
                .opacity(0.6)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(WorkspacePage.allCases.filter { $0 != .settings }) { page in
                        navigationButton(page)
                    }
                }
            }

            Divider()
                .opacity(0.6)

            navigationButton(.settings)
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func quickToggleTile(
        title: String,
        icon: String,
        active: Bool,
        disabled: Bool = false,
        accessibilityValue: String? = nil,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(disabled
                                 ? GoogleTheme.onSurfaceVariant(for: colorScheme).opacity(0.4)
                                 : active
                                 ? GoogleTheme.onPrimaryContainer(for: colorScheme)
                                 : GoogleTheme.onSurfaceVariant(for: colorScheme))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    active
                        ? GoogleTheme.primaryContainer(for: colorScheme)
                        : GoogleTheme.surface(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            active ? Color.clear : GoogleTheme.outlineVariant(for: colorScheme).opacity(0.6),
                            lineWidth: 1
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue ?? (active ? "On" : "Off"))
    }

    private var batteryLabel: some View {
        let wirelessBattery = model.phoneState.flatMap { state in
            state.batteryLevel.map {
                USBPhoneStorage.BatteryStatus(percentage: $0, usbPowered: state.usbPowered,
                                              charging: state.charging, full: state.batteryFull)
            }
        }
        let battery = wirelessBattery ?? usbPhone.battery
        let text = battery.map { reading in
            let state: String
            if reading.full {
                state = reading.usbPowered ? " · Full on USB" : " · Full"
            } else if reading.charging {
                state = reading.usbPowered ? " · Charging via USB" : " · Charging"
            } else {
                state = reading.usbPowered ? " · USB power" : ""
            }
            return "\(reading.percentage)%\(state)"
        } ?? "Battery unavailable"
        let symbol: String
        if battery?.charging == true {
            symbol = "battery.100percent.bolt"
        } else {
            switch battery?.percentage ?? 0 {
            case 88...100: symbol = "battery.100percent"
            case 63...87: symbol = "battery.75percent"
            case 38...62: symbol = "battery.50percent"
            case 13...37: symbol = "battery.25percent"
            default: symbol = "battery.0percent"
            }
        }
        return Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            .help(wirelessBattery != nil ? "Live battery reported over Wi-Fi"
                  : battery != nil ? "Live battery reported over USB" : "Connect your phone to see its battery")
    }

    private func navigationButton(_ page: WorkspacePage) -> some View {
        let current = state.page == page
        let hovered = state.hoveredPage == page
        let badgeCount = page == .notifications ? model.phoneAlerts.count : 0

        return Button {
            state.page = page
            state.placeholder = nil
        } label: {
            HStack(spacing: 11) {
                Image(systemName: page.icon)
                    .font(.system(size: 15, weight: current ? .semibold : .medium))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(page.rawValue)
                    .font(.system(size: 14, weight: current ? .semibold : .medium))
                Spacer(minLength: 4)
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            current
                                ? GoogleTheme.primary(for: colorScheme)
                                : GoogleTheme.surfaceHighest(for: colorScheme),
                            in: Capsule()
                        )
                        .foregroundStyle(
                            current
                                ? GoogleTheme.onPrimary(for: colorScheme)
                                : GoogleTheme.onSurface(for: colorScheme)
                        )
                }
            }
            .foregroundStyle(current
                             ? GoogleTheme.onPrimaryContainer(for: colorScheme)
                             : GoogleTheme.onSurface(for: colorScheme).opacity(0.88))
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background(
                current
                    ? GoogleTheme.primaryContainer(for: colorScheme)
                    : hovered
                    ? GoogleTheme.surfaceHighest(for: colorScheme).opacity(0.5)
                    : Color.clear,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            state.hoveredPage = isHovering ? page : (state.hoveredPage == page ? nil : state.hoveredPage)
        }
        .accessibilityAddTraits(current ? [.isSelected] : [])
    }

    private var header: some View {
        HStack(spacing: 14) {
            GoogleIconBadge(systemImage: state.page.icon, tone: .primary, size: 42, iconSize: 18, circular: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.page.rawValue)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            Spacer()
            if state.page == .photos {
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        Button("Smaller thumbnails", systemImage: "minus.magnifyingglass") {
                            largeThumbnails = false
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .frame(width: 30, height: 28)
                        .disabled(!largeThumbnails)
                        .help("Smaller thumbnails")

                        Divider().frame(height: 16)

                        Button("Larger thumbnails", systemImage: "plus.magnifyingglass") {
                            largeThumbnails = true
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .frame(width: 30, height: 28)
                        .disabled(largeThumbnails)
                        .help("Larger thumbnails")
                    }
                    .padding(.horizontal, 4)
                    .background(GoogleTheme.surfaceTonal(for: colorScheme), in: Capsule())

                    if !usesWirelessGallery {
                        Button("Reload", systemImage: "arrow.clockwise") {
                            phoneGallery.refresh(state.album)
                        }
                        .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                        .disabled(phoneGallery.busy || phoneGallery.device == nil)
                        .help("Reload phone photos")
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .googleCard(cornerRadius: 18)
    }

    private var headerSubtitle: String? {
        switch state.page {
        case .dashboard:
            return model.connected ? "Everything synced across your devices" : "Ready on your local network"
        case .files:
            return "Send files or browse phone storage"
        case .messages:
            return "SMS from your Android phone"
        case .photos:
            return usesWirelessGallery ? "Wireless gallery"
                : phoneGallery.device == nil && phoneGallery.hasLoaded(state.album)
                ? "\(galleryTotal) items · Cached" : "\(galleryTotal) items · USB"
        case .clipboard:
            return "Private plain-text sync"
        case .contacts:
            return "Saved locally per paired device"
        case .mirror:
            return "Wireless display or USB scrcpy"
        case .notifications:
            return "Mirrored Android alerts"
        case .settings:
            return "Device pairing, transfers, and fallback"
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch state.page {
        case .dashboard:
            dashboard
        case .photos:
            if usesWirelessGallery {
                WirelessPhotoGallery(model: model, largeThumbnails: largeThumbnails)
            } else {
                gallery
                    .onAppear { phoneGallery.loadIfNeeded(state.album) }
                    .onChange(of: photos.map(\.id)) { ids in
                        let available = Set(ids)
                        state.selection.removeAll { !available.contains($0) }
                    }
            }
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Button("Browse Phone Files", systemImage: "folder") { phoneFiles.isPresented = true }
                            .buttonStyle(GooglePillButtonStyle(role: .tonal))
                        Button("Downloads", systemImage: "arrow.down.to.line") {
                            NSWorkspace.shared.open(URL.downloadsDirectory)
                        }
                        .buttonStyle(GooglePillButtonStyle(role: .outlined))
                    }
                    workspaceDropZone
                    if model.paired {
                        TransferCard(model: model)
                    } else {
                        PairingDashboard(model: model)
                    }
                }
                .padding(.bottom, 8)
            }
        case .messages:
            PhoneSMSView(model: model)
        case .notifications:
            PhoneNotificationsCard(
                showsPhoneAlerts: model.showsPhoneAlerts, desktopPermission: model.desktopAlertPermission,
                connected: model.connected,
                enabled: model.notificationsEnabled, alerts: model.phoneAlerts,
                knownApps: model.knownNotificationApps,
                isAppEnabled: model.isNotificationAppEnabled,
                setAppEnabled: model.setNotificationApp,
                setAllAppsEnabled: model.setAllNotificationApps,
                canUndoDismissal: model.alertToRestore != nil, dismiss: model.dismissNotification,
                undoDismissal: model.undoNotificationDismissal, copy: model.copyNotificationText
            )
        case .settings:
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.paired { DeviceCard(model: model) }
                    SettingsConnectionCard(model: model)
                    SettingsGeneralCard(
                        droppedFileProgressLocation: $droppedFileProgressLocation,
                        largeThumbnails: $largeThumbnails
                    )
                    FallbackCard(route: model.manualRoute)
                    SettingsAboutCard()
                }
                .padding(.bottom, 8)
            }
        case .clipboard:
            ClipboardCard(model: model)
        case .contacts:
            PhoneContactsView(model: model)
        case .mirror:
            USBMirrorView(
                session: mirror,
                device: usbPhone.device,
                model: model,
                bringWirelessWindowToFront: { wirelessMirrorWindow.bringToFront() }
            )
        }
    }

    private var dashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        dashboardDeviceSummary
                        Spacer(minLength: 12)
                        HStack(spacing: 8) {
                            screenShareButton
                            connectionDetailsButton
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        dashboardDeviceSummary
                        HStack(spacing: 8) {
                            screenShareButton
                            connectionDetailsButton
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .googleCard(cornerRadius: 22)

                if !model.paired { PairingDashboard(model: model) }

                workspaceDropZone

                if droppedFileProgressLocation == .dashboard, model.sendingFile, model.sendingDroppedFile {
                    DashboardTransferProgress(model: model)
                }

                Text("Quick access")
                    .font(.headline)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                    dashboardLink(
                        .mirror,
                        subtitle: (mirror.active || model.screenMirror.sharing) ? "Session active" : "Mirror phone screen",
                        tone: (mirror.active || model.screenMirror.sharing) ? .connected : .primary
                    )
                    dashboardLink(
                        .photos,
                        subtitle: "Phone gallery",
                        tone: .primary
                    )
                    dashboardLink(
                        .clipboard,
                        subtitle: model.clipboardEnabled ? "Sync enabled" : "Sync paused",
                        tone: .connected
                    )
                    dashboardLink(
                        .messages,
                        subtitle: "SMS conversations",
                        tone: .primary
                    )
                    dashboardLink(
                        .contacts,
                        subtitle: model.contacts.isEmpty ? "Saved contacts" : "\(model.contacts.count) saved",
                        tone: .primary
                    )
                    dashboardLink(
                        .files,
                        title: "Transfers",
                        subtitle: "Progress and recent files",
                        tone: .warning
                    )
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var dashboardDeviceSummary: some View {
        HStack(spacing: 14) {
            GoogleIconBadge(systemImage: "iphone", tone: model.connected ? .primary : .neutral, size: 54, iconSize: 24, circular: true)
            VStack(alignment: .leading, spacing: 6) {
                Text(model.phoneName ?? (model.paired ? "Paired phone" : "No paired phone"))
                    .font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    GoogleStatusPill(
                        text: model.connected ? (model.usbLink ? "Connected over USB" : "Connected over local network")
                            : model.paired ? "Waiting for your phone" : "Ready to pair",
                        tone: model.connected ? .connected : (model.paired ? .warning : .neutral)
                    )
                    if model.paired || model.connected { batteryLabel }
                }
            }
        }
    }

    private var screenShareButton: some View {
        Button("Share screen", systemImage: "rectangle.on.rectangle") {
            state.page = .mirror
            state.placeholder = nil
        }
        .buttonStyle(GooglePillButtonStyle(role: .filled))
    }

    private var connectionDetailsButton: some View {
        Button("Connection details", systemImage: "slider.horizontal.3") {
            state.page = model.paired ? .settings : .files
        }
        .buttonStyle(GooglePillButtonStyle(role: .tonal))
    }

    private var workspaceDropZone: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                fileTransferLabel
                Spacer(minLength: 12)
                chooseFileButton
            }
            VStack(alignment: .leading, spacing: 12) {
                fileTransferLabel
                chooseFileButton
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GoogleTheme.secondaryContainer(for: colorScheme).opacity(model.canChooseFile ? 0.55 : 0.25),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    GoogleTheme.primary(for: colorScheme).opacity(model.canChooseFile ? 0.45 : 0.2),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                )
                .allowsHitTesting(false)
        }
    }

    private var fileTransferLabel: some View {
        HStack(spacing: 14) {
            GoogleIconBadge(
                systemImage: "tray.and.arrow.up.fill",
                tone: model.canChooseFile ? .primary : .neutral,
                size: 42,
                iconSize: 18,
                circular: true
            )
            VStack(alignment: .leading, spacing: 3) {
                Text("Send a file")
                    .font(.headline)
                Text(model.canChooseFile ? "Drop a file anywhere in this window" : "Connect your phone to send a file")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
    }

    private var chooseFileButton: some View {
        Button("Choose File", action: model.chooseFile)
            .buttonStyle(GooglePillButtonStyle(role: .filled))
            .disabled(!model.canChooseFile)
    }

    private func dashboardLink(_ page: WorkspacePage, title: String? = nil, subtitle: String, tone: GoogleTone) -> some View {
        Button {
            state.page = page
        } label: {
            HStack(spacing: 12) {
                GoogleIconBadge(systemImage: page.icon, tone: tone, size: 38, iconSize: 16, circular: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title ?? page.rawValue)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .googleCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            details
            HStack(spacing: 8) {
                ForEach(PhoneAlbum.allCases) { album in
                    GoogleFilterChip(title: album.rawValue, selected: state.album == album) {
                        state.open(album)
                        phoneGallery.loadIfNeeded(album)
                    }
                    .disabled(phoneGallery.busy)
                }

                GoogleFilterChip(
                    title: "Multi-select",
                    selected: state.multipleSelection,
                    icon: "checkmark.circle"
                ) {
                    state.multipleSelection.toggle()
                }

                Spacer()
                if !state.selection.isEmpty {
                    GoogleStatusPill(text: "\(state.selection.count) selected", showDot: false, tone: .primary)
                    Button("Clear") { state.selection = [] }
                        .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                }
            }
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if photos.isEmpty && !phoneGallery.busy && phoneGallery.message == nil {
                            if phoneGallery.hasLoaded(state.album) {
                                Text("No items in this album.")
                                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                                    .padding(.vertical, 24)
                            } else if phoneGallery.device == nil {
                                Text("Connect your paired phone over USB to load photos.")
                                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                                    .padding(.vertical, 24)
                            }
                        }
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: largeThumbnails ? 148 : 104), spacing: 10)],
                            alignment: .leading,
                            spacing: 10
                        ) {
                            ForEach(photos) { photo in
                                photoTile(photo).id(photo.id)
                            }
                        }
                        .background(
                            GeometryReader { geo in
                                let minWidth: CGFloat = largeThumbnails ? 148 : 104
                                let cols = max(1, Int((geo.size.width + 10) / (minWidth + 10)))
                                Color.clear
                                    .onAppear { state.galleryColumns = cols }
                                    .onChange(of: cols) { newCols in state.galleryColumns = newCols }
                            }
                        )
                    }
                }
                .onChange(of: state.selection.last) { targetID in
                    if let targetID {
                        withAnimation(.easeOut(duration: 0.12)) {
                            scrollProxy.scrollTo(targetID)
                        }
                    }
                }
            }
            .background(
                GalleryGridKeyMonitor(
                    isEnabled: state.page == .photos && !usesWirelessGallery && state.photoPreview == nil,
                    onArrow: { direction in
                        let currentIndex = state.selection.last.flatMap { id in photos.firstIndex { $0.id == id } }
                        guard let nextIndex = galleryMoveIndex(current: currentIndex, count: photos.count, columns: state.galleryColumns, direction: direction) else { return }
                        let target = photos[nextIndex]
                        state.selection = [target.id]
                        target.loadPreview(on: phoneGallery.device, includeThumbnail: false)
                    },
                    onOpen: {
                        if let selectedPhoto {
                            state.photoPreview = PhotoPreviewSelection(id: selectedPhoto.id)
                        }
                    }
                )
            )
            if let activity = phoneGallery.activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activity)
                }
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            } else if let message = phoneGallery.message {
                Text(message).foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Preview", systemImage: "eye") {
                    if let selectedPhoto {
                        state.photoPreview = PhotoPreviewSelection(id: selectedPhoto.id)
                    }
                }
                .buttonStyle(GooglePillButtonStyle(role: .outlined))
                .keyboardShortcut(.space, modifiers: [])
                .disabled(selectedPhoto == nil)

                Button("Copy to Mac…", systemImage: "square.and.arrow.down") {
                    phoneGallery.chooseDestination(photos.filter { state.selection.contains($0.id) })
                }
                .buttonStyle(GooglePillButtonStyle(role: .filled))
                .disabled(!photos.contains { state.selection.contains($0.id) } || phoneGallery.busy || phoneGallery.device == nil)
            }
        }
        .sheet(item: $state.photoPreview) { selected in
            GalleryPhotoPreview(items: photos, selected: selected.id, name: { $0.name }, isVideo: { $0.isVideo },
                                thumbnail: { photo in
                if let id = photo.media.phonePreviewID,
                   let image = phoneGallery.phonePreviews.cachedPreview(for: id) { return image }
                return photo.thumbnailImage
            },
                                loadVideo: { await $0.videoPreview(on: phoneGallery.device) }) { photo in
                let server = model.usbLink && model.wirelessPhotoAccess == .allowed ? model.server : nil
                if photo.isVideo, let id = photo.media.phonePreviewID, let server {
                    return await phoneGallery.phonePreviews.preview(for: id, using: server)
                }
                return await photo.fullPreview(on: phoneGallery.device, using: server)
            }
        }
        .onChange(of: phoneGallery.device) { _ in state.photoPreview = nil }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview details").font(.subheadline.weight(.semibold))
                Spacer()
                GoogleStatusPill(text: state.album.rawValue, showDot: false, tone: .neutral)
            }
            if let photo = selectedPhoto {
                GalleryPhotoMetadata(photo: photo)
            } else {
                Text("Select a thumbnail to see its details.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
        .padding(14)
        .googleCard(cornerRadius: 16)
    }

    private func photoTile(_ photo: PhonePhoto) -> some View {
        let selected = state.selection.contains(photo.id)
        let server = model.usbLink && model.wirelessPhotoAccess == .allowed ? model.server : nil
        let actionTargets = selected ? photos.filter { state.selection.contains($0.id) } : [photo]
        return GalleryThumbnail(photo: photo, device: phoneGallery.device, background: GoogleTheme.surfaceTonal(for: colorScheme),
                                server: server, cache: phoneGallery.phonePreviews)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? GoogleTheme.primary(for: colorScheme) : .clear, lineWidth: 2.5)
            }
            .overlay(alignment: .topLeading) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white, GoogleTheme.primary(for: colorScheme))
                        .padding(6)
                }
            }
            .overlay {
                PhotoTileInteractionOverlay(
                    onClick: {
                        state.select(photo)
                        photo.loadPreview(on: phoneGallery.device, includeThumbnail: false)
                    },
                    onDoubleClick: {
                        state.photoPreview = PhotoPreviewSelection(id: photo.id)
                    },
                    draggedItems: {
                        let targets = state.selection.contains(photo.id) ? photos.filter { state.selection.contains($0.id) } : [photo]
                        let device = phoneGallery.device
                        return targets.map { target in
                            DraggedPhotoItem(
                                id: target.id.base64EncodedString(),
                                name: target.name,
                                thumbnail: target.thumbnailImage,
                                loadImage: {
                                    await target.fullPreview(on: device, using: server) ?? target.thumbnailImage
                                }
                            )
                        }
                    }
                )
            }
            .contextMenu {
                Button(actionTargets.count > 1 ? "Copy \(actionTargets.count) Photos" : "Copy", systemImage: "doc.on.doc") {
                    let device = phoneGallery.device
                    Task {
                        var images: [(name: String, image: CGImage)] = []
                        for target in actionTargets {
                            if let image = await target.fullPreview(on: device, using: server) ?? target.thumbnailImage {
                                images.append((name: target.name, image: image))
                            }
                        }
                        PhotoPasteboard.copy(images)
                    }
                }
            }
            .accessibilityLabel(photo.name)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .help(photo.name)
    }

    private func showPlaceholder(_ title: String) {
        state.placeholder = "\(title) is a preview control."
    }
}

private struct DashboardTransferProgress: View {
    @ObservedObject var model: MacModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sending file", systemImage: "arrow.up.circle.fill")
                    .font(.headline)
                Spacer()
                if model.canCancelFile {
                    Button("Cancel transfer", role: .destructive, action: model.cancelFile)
                        .buttonStyle(GooglePillButtonStyle(role: .destructiveTonal, compact: true))
                }
            }
            if let filename = model.outgoingFilename {
                Text(verbatim: filename)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            if let progress = model.sendProgress {
                TransferProgressView(label: "Sending file", progress: progress)
            } else {
                ProgressView("Preparing transfer…")
                    .controlSize(.small)
            }
        }
        .padding(18)
        .googleCard(prominent: true, cornerRadius: 18)
    }
}

private struct WindowFileDropPrompt: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.black.opacity(0.42))
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(GoogleTheme.primary(for: colorScheme), style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                .padding(14)
            VStack(spacing: 12) {
                GoogleIconBadge(systemImage: "tray.and.arrow.up.fill", tone: .primary, size: 54, iconSize: 22, circular: true)
                Text("Drop a file to send")
                    .font(.title3.weight(.semibold))
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .googleCard(prominent: true, cornerRadius: 22)
        }
    }
}

private struct GalleryThumbnail: View {
    @ObservedObject var photo: PhonePhoto
    let device: USBPhoneStorage.Device?
    let background: Color
    let server: ContinuityServer?
    let cache: PhonePreviewCache
    @StateObject private var phonePreview = WirelessPhotoPreview()

    private struct Source: Equatable {
        let device: USBPhoneStorage.Device?
        let phoneID: String?
    }

    private var source: Source {
        Source(device: device, phoneID: server == nil || device == nil ? nil : photo.media.phonePreviewID)
    }

    var body: some View {
        let usbThumbnail = photo.thumbnail
        let remoteThumbnail = source.phoneID == nil ? nil : phonePreview.image
        Rectangle()
            .fill(background)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = remoteThumbnail {
                    GeometryReader { geometry in
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                } else if let thumbnail = usbThumbnail {
                    GeometryReader { geometry in
                        Image(nsImage: thumbnail).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                } else {
                    Image(systemName: photo.isVideo ? "play.rectangle" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo.isVideo, remoteThumbnail != nil || usbThumbnail != nil {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .padding(6)
                        .background(.regularMaterial, in: Circle())
                        .padding(6)
                }
            }
            .task(id: source) {
                phonePreview.image = nil
                if let id = source.phoneID {
                    let image = await cache.preview(for: id, using: server)
                    guard !Task.isCancelled else { return }
                    phonePreview.image = image
                    if image != nil { return }
                }
                photo.loadPreview(on: device)
            }
            .onDisappear {
                photo.cancelPreview()
                phonePreview.image = nil
            }
    }
}

private struct GalleryPhotoMetadata: View {
    @ObservedObject var photo: PhonePhoto
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 18) {
            detail(photo.isVideo ? "Video" : "Photo", photo.name)
            detail("Modified", photo.fileInfo?.modified.formatted(date: .abbreviated, time: .shortened) ?? "—")
            detail("File size", photo.fileInfo.map { ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file) } ?? "—")
            detail("Format", photo.fileType?.preferredMIMEType ?? "—")
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            Text(value)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsConnectionCard: View {
    @ObservedObject var model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                GoogleIconBadge(
                    systemImage: "antenna.radiowaves.left.and.right",
                    tone: model.connected ? .connected : .primary,
                    size: 36,
                    iconSize: 15,
                    circular: true
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connection & Latency").font(.headline)
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                Spacer()
                GoogleStatusPill(
                    text: model.connected ? (model.usbLink ? "USB connected" : "LAN connected") : model.paired ? "Waiting" : "Disconnected",
                    tone: model.connected ? .connected : (model.paired ? .warning : .neutral)
                )
            }
            HStack(spacing: 10) {
                Button {
                    model.reconnect()
                } label: {
                    Label(model.connecting ? "Refreshing…" : "Refresh connection", systemImage: "arrow.clockwise")
                }
                .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                .disabled(model.connecting)

                if model.connected {
                    Button {
                        model.measurePing()
                    } label: {
                        Label(
                            model.pinging ? "Pinging…" : model.pingLatencyMs.map { "\($0) ms" } ?? "Ping",
                            systemImage: "waveform.path.ecg"
                        )
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                    .disabled(model.pinging)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .googleCard()
    }
}

private final class LaunchAtLoginController: ObservableObject {
    @Published var enabled = SMAppService.mainApp.status == .enabled
    @Published var error: String?

    func setEnabled(_ newValue: Bool) {
        error = nil
        do {
            if newValue {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            enabled = SMAppService.mainApp.status == .enabled
        } catch {
            enabled = SMAppService.mainApp.status == .enabled
            self.error = "Couldn’t update Launch at Login."
        }
    }
}

private struct SettingsGeneralCard: View {
    @Binding var droppedFileProgressLocation: DroppedFileProgressLocation
    @Binding var largeThumbnails: Bool
    @StateObject private var login = LaunchAtLoginController()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                GoogleIconBadge(systemImage: "slider.horizontal.3", tone: .primary, size: 36, iconSize: 15, circular: true)
                Text("General & Transfers").font(.headline)
            }
            Toggle("Launch Continuity at login", isOn: Binding(
                get: { login.enabled },
                set: { login.setEnabled($0) }
            ))
            if let error = login.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(GoogleTheme.foreground(.error, for: colorScheme))
            }
            Toggle("Use larger photo thumbnails", isOn: $largeThumbnails)
            Divider().opacity(0.5)
            Picker("After dropping a file", selection: $droppedFileProgressLocation) {
                Text("Show Dashboard progress").tag(DroppedFileProgressLocation.dashboard)
                Text("Open Files").tag(DroppedFileProgressLocation.files)
            }
            .pickerStyle(.inline)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .googleCard()
    }
}

private struct SettingsAboutCard: View {
    @Environment(\.colorScheme) private var colorScheme

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.4.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        HStack(spacing: 12) {
            GoogleIconBadge(systemImage: "laptopcomputer.and.iphone", tone: .neutral, size: 36, iconSize: 15, circular: true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Continuity").font(.headline)
                Text("\(versionText) · Saved files go to ~/Downloads/Continuity")
                    .font(.caption)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .googleCard()
    }
}
