import AppKit
import SwiftUI

private final class WorkspaceState: ObservableObject {
    @Published var page: WorkspacePage = .files
    @Published var placeholder: String?
    @Published var album: PhoneAlbum = .camera
    @Published var selection: [Data] = []
    @Published var multipleSelection = false
    @Published var largeThumbnails = false

    func open(_ album: PhoneAlbum) {
        self.album = album
        selection = []
    }

    func select(_ photo: PhonePhoto) {
        if !multipleSelection {
            selection = [photo.id]
        } else if let index = selection.firstIndex(of: photo.id) {
            selection.remove(at: index)
        } else {
            selection.append(photo.id)
        }
    }
}

private enum WorkspacePage: String, CaseIterable, Identifiable {
    case files = "Files"
    case photos = "Photos"
    case messages = "Messages"
    case contacts = "Contacts"
    case mirror = "Mirror"
    case notifications = "Notifications"
    case settings = "Settings"

    var id: Self { self }
    var icon: String {
        switch self {
        case .files: return "folder"
        case .photos: return "photo.on.rectangle.angled"
        case .messages: return "bubble.left"
        case .contacts: return "person.2"
        case .mirror: return "rectangle.on.rectangle"
        case .notifications: return "bell"
        case .settings: return "gearshape"
        }
    }
}

struct ContinuityWorkspace: View {
    @ObservedObject var model: MacModel
    @StateObject private var state = WorkspaceState()
    @StateObject private var phoneGallery = PhoneGallery()
    @StateObject private var usbPhone = USBPhoneStatus()
    @StateObject private var phoneFiles = PhoneFilesPresentation()

    private let accent = Color(red: 0.49, green: 0.70, blue: 1)
    private let filledAccent = Color(red: 0.13, green: 0.34, blue: 0.77)
    private let rail = Color(red: 0.105, green: 0.128, blue: 0.170)
    private let workspace = Color(red: 0.071, green: 0.086, blue: 0.116)
    private let surface = Color(red: 0.139, green: 0.169, blue: 0.218)
    private let selectedSurface = Color(red: 0.155, green: 0.226, blue: 0.333)
    private var photos: [PhonePhoto] { phoneGallery.photos }
    private var selectedPhoto: PhonePhoto? { photos.first { $0.id == state.selection.last } }
    private var wirelessDndAvailable: Bool {
        model.phoneState?.dndAllowed == true && model.phoneState?.dndEnabled != nil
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
            sidebar.frame(width: 212)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                header
                pageContent
                if let placeholder = state.placeholder {
                    Label(placeholder, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(rail, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(workspace)
        }
        .tint(accent)
        .preferredColorScheme(.dark)
        .task { await usbPhone.watch() }
        .sheet(isPresented: $phoneFiles.isPresented) {
            PhoneFilesView { phoneFiles.isPresented = false }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(filledAccent, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text("Continuity").font(.title3.bold())
            }
            VStack(alignment: .leading, spacing: 7) {
                Label(model.phoneName ?? (model.paired ? "Android phone" : "No paired phone"), systemImage: "iphone")
                    .font(.headline)
                    .lineLimit(1)
                Label(model.connected ? (model.usbLink ? "USB connected" : "LAN connected") : model.paired ? "Waiting to reconnect" : "Disconnected",
                      systemImage: model.connected ? "circle.fill" : "circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(model.connected ? Color(red: 0.46, green: 0.84, blue: 0.65) : .secondary)
                    .help(model.status)
                batteryLabel
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick controls").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 7) {
                    Toggle(isOn: Binding(get: { model.clipboardEnabled }, set: model.setClipboardEnabled)) {
                        Label("Clipboard sharing", systemImage: "doc.on.clipboard")
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .help("Clipboard sharing")
                    Button {
                        if wirelessDndAvailable { model.toggleWirelessDnd() } else { usbPhone.toggle() }
                    } label: {
                        Label("Phone Do Not Disturb", systemImage: dndEnabled == true ? "moon.fill" : "moon")
                            .foregroundStyle(dndEnabled == true ? accent : .primary)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!canToggleDnd)
                    .accessibilityValue(dndEnabled.map { $0 ? "On" : "Off" } ?? "Unavailable")
                    .help(dndHelp)
                    Button { showPlaceholder("Remote camera") } label: {
                        Label("Remote camera", systemImage: "camera")
                    }
                    .labelStyle(.iconOnly)
                    .help("Remote camera · Preview only")
                }
                if let message = model.dndMessage ?? usbPhone.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                } else if model.phoneState?.dndAllowed == false && usbPhone.enabled == nil {
                    Text("Allow DND access in Continuity on your phone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Divider()
            VStack(spacing: 4) {
                ForEach(WorkspacePage.allCases.filter { $0 != .settings }) { page in
                    navigationButton(page)
                }
            }
            Spacer(minLength: 8)
            navigationButton(.settings)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(rail)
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
            .foregroundStyle(.secondary)
            .help(wirelessBattery != nil ? "Live battery reported over Wi-Fi"
                  : battery != nil ? "Live battery reported over USB" : "Connect your phone to see its battery")
    }

    private func navigationButton(_ page: WorkspacePage) -> some View {
        let current = state.page == page
        return Button {
            state.page = page
            state.placeholder = nil
        } label: {
            HStack {
                Label(page.rawValue, systemImage: page.icon)
                    .font(.subheadline.weight(current ? .semibold : .medium))
                Spacer()
                if page == .mirror {
                    Text("Demo").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(current ? accent : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(current ? selectedSurface : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? [.isSelected] : [])
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(systemName: state.page.icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 44, height: 44)
                .background(selectedSurface, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(state.page.rawValue).font(.title2.bold())
                if state.page == .photos {
                    Text("\(phoneGallery.total) photos · USB")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if state.page == .photos {
                Button("Smaller thumbnails", systemImage: "minus.magnifyingglass") {
                    state.largeThumbnails = false
                }
                .disabled(!state.largeThumbnails)
                .help("Smaller thumbnails")
                Button("Larger thumbnails", systemImage: "plus.magnifyingglass") {
                    state.largeThumbnails = true
                }
                .disabled(state.largeThumbnails)
                .help("Larger thumbnails")
                Button("Reload gallery", systemImage: "arrow.clockwise") {
                    state.open(state.album)
                    phoneGallery.refresh(state.album)
                }
                .disabled(phoneGallery.busy)
                .help("Reload phone photos")
            }
        }
        .labelStyle(.iconOnly)
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 13))
    }

    @ViewBuilder
    private var pageContent: some View {
        switch state.page {
        case .photos:
            gallery.onAppear {
                state.selection = []
                phoneGallery.refresh(state.album)
            }
        case .files:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button("Browse Phone Files", systemImage: "folder") { phoneFiles.isPresented = true }
                        .buttonStyle(.borderedProminent)
                    if model.paired {
                        TransferCard(model: model)
                        ActivityCard(model: model)
                    } else {
                        PairingDashboard(model: model)
                    }
                }
            }
        case .messages:
            ChatView(model: model)
        case .notifications:
            PhoneNotificationsCard(
                connected: model.connected, enabled: model.notificationsEnabled, alerts: model.phoneAlerts,
                canUndoDismissal: model.alertToRestore != nil, dismiss: model.dismissNotification,
                undoDismissal: model.undoNotificationDismissal, copy: model.copyNotificationText
            )
        case .settings:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.paired { DeviceCard(model: model) }
                    ClipboardCard(model: model)
                    FallbackCard(route: model.manualRoute)
                }
            }
        case .contacts:
            PhoneContactsView(model: model)
        case .mirror:
            placeholderPage("Phone screen", action: "Start Mirroring", icon: "iphone")
        }
    }

    private func placeholderPage(_ title: String, action: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 29)).foregroundStyle(accent)
            Text(title).font(.headline)
            Button(action) { showPlaceholder(title) }.buttonStyle(.borderedProminent)
            Text("Preview only").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 12) {
            details
            HStack(spacing: 12) {
                Picker("Album", selection: Binding(get: { state.album }, set: { album in
                    state.open(album)
                    phoneGallery.refresh(album)
                })) {
                    ForEach(PhoneAlbum.allCases) { album in Text(album.rawValue).tag(album) }
                }
                .fixedSize()
                .disabled(phoneGallery.busy)
                Toggle("Multi-select", isOn: $state.multipleSelection).toggleStyle(.button)
                Spacer()
                if !state.selection.isEmpty {
                    Text("\(state.selection.count) selected").font(.caption).foregroundStyle(.secondary)
                    Button("Clear") { state.selection = [] }.buttonStyle(.link)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if photos.isEmpty && !phoneGallery.busy && phoneGallery.message == nil {
                        Text("No photos in this album.").foregroundStyle(.secondary)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: state.largeThumbnails ? 142 : 100), spacing: 9)],
                        alignment: .leading,
                        spacing: 9
                    ) {
                        ForEach(photos, content: photoTile)
                    }
                }
            }
            if let activity = phoneGallery.activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activity)
                }
                .foregroundStyle(.secondary)
            } else if let message = phoneGallery.message {
                Text(message).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if photos.count < phoneGallery.total {
                    Button("Load more", systemImage: "photo.stack", action: phoneGallery.loadMore)
                        .disabled(phoneGallery.busy)
                }
                Button("Copy to Mac…", systemImage: "square.and.arrow.down") {
                    phoneGallery.chooseDestination(photos.filter { state.selection.contains($0.id) })
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.selection.isEmpty || phoneGallery.busy)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Preview details").font(.headline)
                Spacer()
                Text(state.album.rawValue).font(.caption).foregroundStyle(.secondary)
            }
            if let photo = selectedPhoto {
                HStack(spacing: 18) {
                    detail("Photo", photo.name)
                    detail("Modified", photo.fileInfo?.modified.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    detail("File size", photo.fileInfo.map { ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file) } ?? "—")
                    detail("Format", photo.fileType?.preferredMIMEType ?? "—")
                }
            } else {
                Text("Select a thumbnail to see its details.").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .background(surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.16)) }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func photoTile(_ photo: PhonePhoto) -> some View {
        let selected = state.selection.contains(photo.id)
        return Button { state.select(photo) } label: {
            Rectangle()
                .fill(rail)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail = photo.thumbnail {
                        GeometryReader { geometry in
                            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        }
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? accent : .clear, lineWidth: 2)
                }
                .overlay(alignment: .topLeading) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, filledAccent)
                            .padding(6)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.name)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(photo.name)
    }

    private func showPlaceholder(_ title: String) {
        state.placeholder = "\(title) is a preview control."
    }
}
