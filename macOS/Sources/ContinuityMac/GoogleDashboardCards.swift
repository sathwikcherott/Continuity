import AppKit
import ContinuityCore
import SwiftUI

private final class NotificationFilterState: ObservableObject {
    @Published var showingAppFilter = false
}

struct PhoneNotificationsCard: View {
    let showsPhoneAlerts: Bool
    let desktopPermission: DesktopPhoneNotifications.Permission
    let connected: Bool
    let enabled: Bool
    let alerts: [PhoneAlert]
    let knownApps: [String]
    let isAppEnabled: (String) -> Bool
    let setAppEnabled: (String, Bool) -> Void
    let setAllAppsEnabled: (Bool) -> Void
    let canUndoDismissal: Bool
    let dismiss: (PhoneAlert) -> Void
    let undoDismissal: () -> Void
    let copy: (String) -> Void
    @StateObject private var filterState = NotificationFilterState()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                GoogleIconBadge(systemImage: "bell.fill", tone: .primary, size: 36, iconSize: 16, circular: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phone notifications")
                        .font(.headline)
                    if !alerts.isEmpty {
                        Text("\(alerts.count) recent alert\(alerts.count == 1 ? "" : "s")")
                            .font(.caption)
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    }
                }
                Spacer()
                if enabled && connected && showsPhoneAlerts {
                    GoogleStatusPill(text: "Live", tone: .connected)
                }
                Button {
                    filterState.showingAppFilter.toggle()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                .help("Choose which phone apps can send notifications")
                .accessibilityLabel("Notification app filter")
                .popover(isPresented: $filterState.showingAppFilter, arrowEdge: .bottom) {
                    NotificationAppFilterPopover(
                        knownApps: knownApps,
                        isAppEnabled: isAppEnabled,
                        setAppEnabled: setAppEnabled,
                        setAllAppsEnabled: setAllAppsEnabled
                    )
                }
            }

            if !showsPhoneAlerts {
                emptyBanner(
                    icon: "bell.slash",
                    title: "Phone alerts are paused on this Mac",
                    detail: "Turn on Phone alerts in Quick controls in the left rail to receive mirrored notifications."
                )
            } else if !connected {
                emptyBanner(
                    icon: "wifi.exclamationmark",
                    title: "Waiting for your phone to reconnect",
                    detail: "New phone notifications will appear here automatically once your phone reconnects."
                )
            } else if !enabled {
                emptyBanner(
                    icon: "bell.badge",
                    title: "Mirroring is off on Android",
                    detail: "On Android, open Continuity → Device details, turn on Mirror notifications, and grant notification access."
                )
            } else {
                if desktopPermission == .blocked {
                    HStack(spacing: 12) {
                        GoogleIconBadge(systemImage: "exclamationmark.triangle.fill", tone: .warning, size: 34, iconSize: 15, circular: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS banner permission is off")
                                .font(.subheadline.weight(.semibold))
                            Text("Allow Continuity notifications in System Settings to see desktop banners.")
                                .font(.caption)
                                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        }
                        Spacer()
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                    }
                    .padding(12)
                    .background(
                        GoogleTheme.container(.warning, for: colorScheme).opacity(0.45),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }

                if alerts.isEmpty {
                    emptyBanner(
                        icon: "tray",
                        title: "You’re all caught up",
                        detail: "New phone notifications will appear here."
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(alerts) { alert in
                                PhoneNotificationRow(alert: alert, dismiss: { dismiss(alert) }, copy: copy)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxHeight: .infinity)
                }

                if canUndoDismissal {
                    HStack(spacing: 12) {
                        Text("Notification dismissed")
                            .font(.subheadline)
                            .foregroundStyle(GoogleTheme.surface(for: colorScheme))
                        Spacer()
                        Button("Undo", action: undoDismissal)
                            .buttonStyle(.plain)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(GoogleTheme.hex(colorScheme == .dark ? 0x0B57D0 : 0xA8C7FA))
                            .accessibilityLabel("Undo notification dismissal")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(
                        GoogleTheme.onSurface(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .googleCard()
    }

    private func emptyBanner(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            GoogleIconBadge(systemImage: icon, tone: .neutral, size: 46, iconSize: 20, circular: true)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }
}

private final class NotificationSwipeState: ObservableObject {
    @Published var translation: CGFloat = 0
    @Published var copyRevealed = false
    @Published var hovered = false
}

private struct NotificationAppFilterPopover: View {
    let knownApps: [String]
    let isAppEnabled: (String) -> Bool
    let setAppEnabled: (String, Bool) -> Void
    let setAllAppsEnabled: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Allowed phone apps")
                    .font(.headline)
                Spacer()
                if !knownApps.isEmpty {
                    Button("All on") { setAllAppsEnabled(true) }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GoogleTheme.primary(for: colorScheme))
                    Text("·")
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    Button("Mute all") { setAllAppsEnabled(false) }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            if knownApps.isEmpty {
                Text("Apps will appear here automatically once they send a notification.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(knownApps, id: \.self) { app in
                            Toggle(isOn: Binding(
                                get: { isAppEnabled(app) },
                                set: { setAppEnabled(app, $0) }
                            )) {
                                Text(app)
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                            .toggleStyle(.switch)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(16)
        .frame(width: 280)
    }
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
            .background(GoogleTheme.surfaceTonal(for: colorScheme).opacity(colorScheme == .dark ? 0.85 : 0.55))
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
                    GoogleTheme.errorFill(for: colorScheme)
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
                            .foregroundStyle(GoogleTheme.onPrimary(for: colorScheme))
                            .frame(width: copyWidth)
                            .frame(maxHeight: .infinity)
                            .background(GoogleTheme.primary(for: colorScheme))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(swipe.copyRevealed)
                    .accessibilityHidden(!swipe.copyRevealed)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(GoogleTheme.outlineVariant(for: colorScheme).opacity(0.45), lineWidth: 1)
            }
            .background {
                NotificationHorizontalScroll(
                    onChange: { swipe.translation = $0 },
                    onFinish: finishSwipe
                )
            }
            .onHover { swipe.hovered = $0 }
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
        HStack(alignment: .top, spacing: 12) {
            if let data = alert.notification.icon, let icon = DesktopPhoneNotifications.iconImage(data) {
                Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                GoogleIconBadge(systemImage: "app.fill", tone: .neutral, size: 36, iconSize: 16, circular: false)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Text(verbatim: alert.notification.app)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    Text(alert.receivedAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    Spacer(minLength: 8)
                    if swipe.hovered {
                        HStack(spacing: 4) {
                            if let text = alert.visibleText {
                                Button {
                                    copy(text)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(width: 24, height: 24)
                                        .background(GoogleTheme.surface(for: colorScheme), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .help("Copy notification text")
                                .accessibilityLabel("Copy text")
                            }
                            Button(action: dismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 24, height: 24)
                                    .background(GoogleTheme.surface(for: colorScheme), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Dismiss notification")
                            .accessibilityLabel("Dismiss")
                        }
                    }
                }
                if let title = alert.notification.title {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let body = alert.notification.body {
                    Text(verbatim: body)
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurface(for: colorScheme).opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                } else if alert.notification.title == nil {
                    Text("Preview unavailable")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PairingDashboard: View {
    @ObservedObject var model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .center, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                GoogleStatusPill(text: "Local Wi-Fi Pairing", icon: "lock.shield.fill", tone: .primary)
                Text("Connect your Android phone")
                    .font(.title2.weight(.semibold))
                Text("Scan this one-time code from the Continuity Android app. Pairing stays on your local network and expires in two minutes.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(model.offer == nil ? "Create pairing code" : "Generate new code") {
                        model.server?.openPairing()
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .filled))
                    .disabled(!model.available)
                    .keyboardShortcut("p", modifiers: [.command])

                    if let offer = model.offer {
                        Button("Copy code") {
                            NSPasteboard.general.prepareForNewContents(with: [.currentHostOnly])
                            NSPasteboard.general.setString(offer, forType: .string)
                        }
                        .buttonStyle(GooglePillButtonStyle(role: .tonal))
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 10) {
                if let offer = model.offer, let code = PairingQRCode.image(for: offer) {
                    Image(code, scale: 1, label: Text("Android pairing QR code"))
                        .interpolation(.none)
                        .padding(14)
                        .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(GoogleTheme.outlineVariant(for: colorScheme), lineWidth: 1)
                        }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 64, weight: .light))
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme).opacity(0.6))
                        Text("QR code appears here")
                            .font(.caption)
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    }
                    .frame(width: 192, height: 192)
                    .background(
                        GoogleTheme.surfaceTonal(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                    )
                }
            }
        }
        .padding(26)
        .googleCard(cornerRadius: 24)
    }
}

private final class ForgetButtonHover: ObservableObject {
    @Published var isHovered = false
}

struct DeviceCard: View {
    @ObservedObject var model: MacModel
    @StateObject private var forgetButtonHover = ForgetButtonHover()
    @Environment(\.colorScheme) private var colorScheme
    private static let galaxyM34Image = Bundle.main.url(forResource: "GalaxyM34", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        HStack(spacing: 16) {
            Group {
                if model.connectedGalaxyM34, let image = Self.galaxyM34Image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    GoogleIconBadge(systemImage: "iphone.gen3", tone: .primary, size: 54, iconSize: 24, circular: true)
                }
            }
            .frame(width: 54, height: 54)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(model.phoneName ?? "Android phone")
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                GoogleStatusPill(
                    text: model.connected ? "Connected on your local network" : "Waiting for your phone to reconnect",
                    tone: model.connected ? .connected : .warning
                )
            }
            Spacer()
            Button("Forget Phone") {
                model.confirmingForget = true
            }
            .buttonStyle(GooglePillButtonStyle(
                role: forgetButtonHover.isHovered ? .destructiveFilled : .destructiveTonal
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
        .padding(22)
        .googleCard(cornerRadius: 22)
    }
}

struct TransferCard: View {
    @ObservedObject var model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    private var currentTransfer: (label: String, progress: ContinuityServer.TransferProgress)? {
        if let progress = model.sendProgress { return ("Sending file", progress) }
        if let progress = model.receiveProgress { return ("Receiving file", progress) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                GoogleIconBadge(
                    systemImage: currentTransfer != nil ? "arrow.up.arrow.down" : "doc.on.doc.fill",
                    tone: currentTransfer != nil ? .primary : .neutral,
                    size: 42,
                    iconSize: 18,
                    circular: true
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentTransfer?.label ?? (model.sendingFile ? "Sending file" : "Files"))
                        .font(.title3.weight(.semibold))
                    Text(transferSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                Spacer()
                Button("Send file", systemImage: "paperplane.fill", action: model.chooseFile)
                    .buttonStyle(GooglePillButtonStyle(role: .filled))
                    .disabled(!model.canChooseFile)
            }

            if let transfer = currentTransfer {
                TransferProgressView(label: transfer.label, progress: transfer.progress)
                HStack {
                    if let status = model.fileStatus {
                        Text(status)
                            .font(.subheadline)
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    }
                    Spacer()
                    if model.canCancelFile {
                        Button("Cancel transfer", role: .destructive, action: model.cancelFile)
                            .buttonStyle(GooglePillButtonStyle(role: .destructiveTonal, compact: true))
                    }
                }
            } else if model.sendingFile {
                ProgressView("Preparing transfer…")
                    .controlSize(.small)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right")
                        .foregroundStyle(GoogleTheme.primary(for: colorScheme))
                        .accessibilityHidden(true)
                    Text("Choose any file to send. There’s no app file-size limit.")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                if let status = model.fileStatus {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }

            if !model.recentTransfers.isEmpty {
                Divider()
                DisclosureGroup("Recent transfers (\(model.recentTransfers.count))") {
                    TimelineView(.periodic(from: .now, by: 60)) { timeline in
                        let cutoff = timeline.date.addingTimeInterval(-3600)
                        VStack(alignment: .leading, spacing: 10) {
                            transferSection("Last hour", model.recentTransfers.filter { $0.time > cutoff })
                            transferSection("Older", model.recentTransfers.filter { $0.time <= cutoff })
                        }
                    }
                    .padding(.top, 10)
                }
            }
        }
        .padding(22)
        .googleCard(prominent: currentTransfer != nil)
    }

    @ViewBuilder
    private func transferSection(_ title: String, _ transfers: [RecentTransfer]) -> some View {
        if !transfers.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(transfers) { transfer in
                if transfer.outgoing {
                    transferLabel(transfer)
                } else {
                    Button { model.openReceivedFile(transfer) } label: {
                        transferLabel(transfer)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open received file")
                }
            }
        }
    }

    private func transferLabel(_ transfer: RecentTransfer) -> some View {
        HStack(spacing: 10) {
            GoogleIconBadge(
                systemImage: transfer.outgoing ? "arrow.up" : "arrow.down",
                tone: transfer.outgoing ? .primary : .connected,
                size: 28,
                iconSize: 12,
                circular: true
            )
            Text(transfer.filename)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel("\(transfer.outgoing ? "Sent" : "Received") \(transfer.filename)")
            Spacer()
            Text(transfer.time.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            if !transfer.outgoing {
                Image(systemName: "arrow.up.forward.square").foregroundStyle(.secondary)
            }
        }
    }

    private var transferSubtitle: String {
        if !model.connected { return "Your phone will be ready when it reconnects." }
        if model.fileLimit == Wire.legacyFileLimit { return "Update Android to send files over 16 MiB." }
        return "Received files are saved in Downloads / Continuity."
    }
}

struct TransferProgressView: View {
    let label: String
    let progress: ContinuityServer.TransferProgress
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let total = progress.total, total > 0, !progress.finishing {
                let fraction = min(1, max(0, Double(progress.bytes) / Double(total)))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(GoogleTheme.surfaceHighest(for: colorScheme))
                        Capsule()
                            .fill(GoogleTheme.primary(for: colorScheme))
                            .frame(width: max(8, geo.size.width * fraction))
                    }
                }
                .frame(height: 8)
                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file))
                    Spacer()
                    Text("of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            } else {
                ProgressView()
                    .tint(GoogleTheme.primary(for: colorScheme))
                Text(progress.finishing ? "Finishing securely…" : ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) progress")
    }
}

struct ClipboardCard: View {
    @ObservedObject var model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                GoogleIconBadge(
                    systemImage: "doc.on.clipboard.fill",
                    tone: model.clipboardEnabled ? .primary : .neutral,
                    size: 40,
                    iconSize: 18,
                    circular: true
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clipboard sharing")
                        .font(.headline)
                    Text(model.clipboardEnabled ? "Enabled" : "Off")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(model.clipboardEnabled
                                         ? GoogleTheme.primary(for: colorScheme)
                                         : GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                Spacer()
                Toggle("Clipboard sharing", isOn: Binding(
                    get: { model.clipboardEnabled }, set: model.setClipboardEnabled
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("Clipboard sharing")
            }

            Text(model.clipboardEnabled
                 ? (model.clipboardReceiverReady ? "New plain-text copies on this Mac will be available to paste on your phone." : "Waiting for your phone to connect and start sharing.")
                 : "Turn on sharing here or on your phone.")
                .font(.subheadline)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)

            if model.clipboardEnabled {
                HStack(spacing: 10) {
                    Text("⌘⌥C")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(GoogleTheme.surfaceTonal(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("Send current Mac clipboard. On your phone, enable Auto-send to Mac or tap Send clipboard to Mac.")
                        .font(.caption)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let status = model.clipboardStatus {
                GoogleStatusPill(text: status, icon: "info.circle", showDot: false, tone: .primary)
            }
        }
        .padding(22)
        .googleCard()
    }
}

struct FallbackCard: View {
    let route: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                GoogleIconBadge(systemImage: "network", tone: .neutral, size: 36, iconSize: 16, circular: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connection fallback")
                        .font(.headline)
                    Text("If discovery is blocked by the network, enter this address in Continuity on Android.")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            if let route {
                HStack(spacing: 10) {
                    Text(route)
                        .font(.system(.body, design: .monospaced, weight: .medium))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(route, forType: .string)
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background(
                    GoogleTheme.surfaceTonal(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            } else {
                Text("Available after the local listener starts.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
        .padding(22)
        .googleCard()
    }
}

struct ChatView: View {
    @ObservedObject var model: MacModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView {
                    if model.chatMessages.isEmpty {
                        Text("No messages yet")
                            .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    } else {
                        LazyVStack(spacing: 8) {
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
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if model.draft.utf8.count > Wire.textLimit {
                Text("Message is too long.")
                    .font(.caption)
                    .foregroundStyle(GoogleTheme.foreground(.error, for: colorScheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            GlowingMessageField(
                text: $model.draft,
                isEnabled: model.connected &&
                    !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    model.draft.utf8.count <= Wire.textLimit,
                canAttach: model.canChooseFile,
                attach: { model.chooseChatAttachment() },
                send: model.send
            )
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420)
        .background(GoogleTheme.canvas(for: colorScheme).ignoresSafeArea())
    }
}

struct MacChatBubble: View {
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
                    .foregroundStyle(message.outgoing
                                     ? GoogleTheme.onPrimary(for: colorScheme)
                                     : GoogleTheme.onSurface(for: colorScheme))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        message.outgoing
                            ? GoogleTheme.primary(for: colorScheme)
                            : GoogleTheme.surfaceTonal(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
            }
            Text("\(message.outgoing ? "You" : model.phoneName ?? "Phone") · \(message.time.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: 380, alignment: message.outgoing ? .trailing : .leading)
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
                Image(systemName: "doc.fill")
                    .foregroundStyle(GoogleTheme.primary(for: colorScheme))
            }
            .font(.body.weight(.semibold))

            if active {
                if let progress = model.sendProgress {
                    TransferProgressView(label: "Attachment", progress: progress)
                } else {
                    ProgressView()
                        .tint(GoogleTheme.primary(for: colorScheme))
                        .accessibilityLabel("Attachment progress")
                }
                HStack {
                    Text(model.fileStatus ?? "Sending file…")
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    Spacer()
                    if model.canCancelFile {
                        Button("Cancel", role: .destructive, action: model.cancelFile)
                            .buttonStyle(GooglePillButtonStyle(role: .destructiveTonal, compact: true))
                            .accessibilityLabel("Cancel attachment transfer")
                    }
                }
                .font(.subheadline)
            } else {
                Text(attachment.result ?? "Transfer interrupted.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            }
        }
        .padding(14)
        .googleCard(tonal: true, cornerRadius: 18)
    }
}

struct GlowingMessageField: View {
    @Binding var text: String
    let isEnabled: Bool
    let canAttach: Bool
    let attach: () -> Void
    let send: () -> Void
    var placeholder = "Message to your phone…"
    var composerLabel = "Quick message"
    var sendLabel = "Send message"
    var attachmentHelp = "Attach file"
    var canEdit = true
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            Button(action: attach) {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(canAttach
                             ? GoogleTheme.onPrimaryContainer(for: colorScheme)
                             : GoogleTheme.onSurfaceVariant(for: colorScheme).opacity(0.45))
            .background(
                canAttach
                    ? GoogleTheme.primaryContainer(for: colorScheme)
                    : GoogleTheme.surfaceHighest(for: colorScheme).opacity(0.45),
                in: Circle()
            )
            .disabled(!canAttach)
            .accessibilityLabel("Attach file")
            .help(attachmentHelp)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(GoogleTheme.onSurface(for: colorScheme))
                .focused($focused)
                .disabled(!canEdit)
                .onSubmit { if isEnabled { send() } }

            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isEnabled
                             ? GoogleTheme.onPrimary(for: colorScheme)
                             : GoogleTheme.onSurfaceVariant(for: colorScheme).opacity(0.5))
            .background {
                Circle().fill(isEnabled
                              ? GoogleTheme.primary(for: colorScheme)
                              : GoogleTheme.surfaceHighest(for: colorScheme).opacity(0.5))
            }
            .disabled(!isEnabled)
            .accessibilityLabel(sendLabel)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(GoogleTheme.surfaceTonal(for: colorScheme), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(
                    focused ? GoogleTheme.primary(for: colorScheme) : GoogleTheme.outlineVariant(for: colorScheme).opacity(0.5),
                    lineWidth: focused ? 1.5 : 1
                )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(composerLabel)
    }
}
