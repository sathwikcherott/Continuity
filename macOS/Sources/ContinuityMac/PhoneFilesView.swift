import AppKit
import SwiftUI

final class PhoneFilesPresentation: ObservableObject {
    @Published var isPresented = false
}

private struct PhoneFolder {
    let device: USBPhoneStorage.Device
    let path: [String]
    let entries: [USBPhoneStorage.Entry]
}

@MainActor
private final class PhoneFilesModel: ObservableObject {
    @Published private(set) var folder: PhoneFolder?
    @Published private(set) var activity: String?
    @Published private(set) var error: String?
    @Published private(set) var savedFile: URL?
    @Published private(set) var choosingDestination = false

    var busy: Bool { activity != nil || choosingDestination }

    func refresh() {
        load(folder?.path ?? [], discover: true)
    }

    func goBack() {
        guard let folder, !folder.path.isEmpty else { return }
        load(Array(folder.path.dropLast()))
    }

    func open(_ entry: USBPhoneStorage.Entry) {
        guard let folder, entry.isDirectory else { return }
        load(folder.path + [entry.name])
    }

    private func load(_ path: [String], discover: Bool = false) {
        guard !busy else { return }
        let previous = folder?.device
        activity = "Reading phone files…"
        error = nil
        savedFile = nil
        Task {
            defer { activity = nil }
            do {
                folder = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let device = try (discover ? nil : previous) ?? storage.discover()
                    let target = previous?.serial == device.serial ? path : []
                    return PhoneFolder(device: device, path: target, entries: try storage.list(target, on: device))
                }.value
            } catch {
                if discover { folder = nil }
                self.error = error.localizedDescription
            }
        }
    }

    func chooseDestination(for entry: USBPhoneStorage.Entry) {
        guard !busy, !entry.isDirectory, let folder else { return }
        choosingDestination = true
        let panel = NSOpenPanel()
        panel.title = "Copy from Phone"
        panel.prompt = "Copy Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.begin { [weak self] response in
            guard let self else { return }
            self.choosingDestination = false
            guard response == .OK, let destination = panel.url else { return }
            self.copy(folder.path + [entry.name], on: folder.device, to: destination)
        }
    }

    private func copy(_ path: [String], on device: USBPhoneStorage.Device, to destination: URL) {
        activity = "Copying \(path.last ?? "file")…"
        savedFile = nil
        error = nil
        Task {
            defer { activity = nil }
            do {
                savedFile = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let current = try storage.discover()
                    guard current.serial == device.serial else {
                        throw USBPhoneStorage.Failure.unreadableFile
                    }
                    return try storage.copy(path, on: current, to: destination)
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct PhoneFilesView: View {
    @StateObject private var model = PhoneFilesModel()
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                GoogleIconBadge(systemImage: "folder.fill", tone: .primary, size: 40, iconSize: 18, circular: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phone Files").font(.title3.weight(.semibold))
                    Text("Browse shared storage and copy files over USB.")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
            }

            HStack(spacing: 10) {
                Button(action: model.goBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(GoogleTheme.surfaceTonal(for: colorScheme), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to parent folder")
                .disabled(model.busy || model.folder?.path.isEmpty != false)

                Text((["Shared storage"] + (model.folder?.path ?? [])).joined(separator: "  ›  "))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
                    .buttonStyle(GooglePillButtonStyle(role: .outlined, compact: true))
                    .disabled(model.busy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .googleCard(tonal: true, cornerRadius: 14)

            folderContents

            if let activity = model.activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(activity).lineLimit(1)
                }
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
            } else if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(GoogleTheme.foreground(.error, for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let saved = model.savedFile {
                HStack {
                    Label("Copied \(saved.lastPathComponent)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(GoogleTheme.foreground(.connected, for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                }
            }
        }
        .padding(22)
        .frame(minWidth: 620, minHeight: 450)
        .background(GoogleTheme.canvas(for: colorScheme))
        .interactiveDismissDisabled(model.busy)
        .onAppear(perform: model.refresh)
    }

    @ViewBuilder
    private var folderContents: some View {
        if let folder = model.folder, !folder.entries.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(folder.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Divider().opacity(0.5) }
                        if entry.isDirectory {
                            Button { model.open(entry) } label: {
                                HStack(spacing: 12) {
                                    GoogleIconBadge(systemImage: "folder.fill", tone: .primary, size: 32, iconSize: 14, circular: false)
                                    Text(entry.name)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            HStack(spacing: 12) {
                                GoogleIconBadge(systemImage: "doc.fill", tone: .neutral, size: 32, iconSize: 14, circular: false)
                                Text(entry.name)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button("Copy to Mac…") { model.chooseDestination(for: entry) }
                                    .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                                    .accessibilityLabel("Copy \(entry.name) to Mac")
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                }
            }
            .googleCard(cornerRadius: 16)
            .disabled(model.busy)
        } else {
            Text(model.folder != nil ? "This folder is empty." : model.activity == nil ? "No USB folder open." : "")
                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .googleCard(cornerRadius: 16)
        }
    }
}
