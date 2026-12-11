import AppKit
import ContinuityCore
import SwiftUI

final class USBContactsBridge {
    private let queue = DispatchQueue(label: "local.continuity.usb-contacts")
    private let onAttach: () -> Void
    private var timer: DispatchSourceTimer?
    private var lastTransport: String?
    private var configuredPort: UInt16?

    init(onAttach: @escaping () -> Void) {
        self.onAttach = onAttach
    }

    func configure(port: UInt16?) {
        queue.async { [weak self] in
            guard let self, configuredPort != port else { return }
            configuredPort = port
            timer?.cancel()
            timer = nil
            lastTransport = nil
            guard let port else { return }
            let monitor = DispatchSource.makeTimerSource(queue: queue)
            monitor.schedule(deadline: .now(), repeating: .seconds(4), leeway: .milliseconds(500))
            monitor.setEventHandler { [weak self] in self?.check(port: port) }
            timer = monitor
            monitor.resume()
        }
    }

    private func check(port: UInt16) {
        guard let storage = try? USBPhoneStorage(), let device = try? storage.discover() else {
            lastTransport = nil
            return
        }
        let transport = "\(device.serial):\(device.transportID)"
        guard transport != lastTransport else { return }
        guard (try? storage.connectContactsBridge(to: port, on: device)) != nil else { return }
        lastTransport = transport
        onAttach()
    }

    deinit { timer?.cancel() }
}

private extension Wire.Contact {
    var hasName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasDetails: Bool { hasName || !phones.isEmpty || !emails.isEmpty }
    var displayName: String { hasName ? name : phones.first ?? emails.first ?? "" }
}

struct ContactStore: Sendable {
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Continuity/Contacts", isDirectory: true)) {
        self.directory = directory
    }

    func load(pin: String) throws -> [Wire.Contact] {
        try read(pin: pin).filter(\.hasDetails)
    }

    private func read(pin: String) throws -> [Wire.Contact] {
        let url = try fileURL(pin)
        do {
            return try JSONDecoder().decode([Wire.Contact].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func merge(_ incoming: [Wire.Contact], pin: String) throws -> (contacts: [Wire.Contact], added: Int, named: Int) {
        let saved = try read(pin: pin)
        var all = saved
        var positions: [String: Int] = [:]
        for (index, contact) in saved.enumerated() { positions[contact.id] = index }
        var added = 0
        var named = 0
        for contact in incoming where contact.hasDetails {
            if let index = positions[contact.id] {
                let original = all[index]
                guard !original.hasName, contact.hasName else { continue }
                all[index] = Wire.Contact(
                    id: original.id, name: contact.name,
                    phones: original.phones.isEmpty ? contact.phones : original.phones,
                    emails: original.emails.isEmpty ? contact.emails : original.emails
                )
                named += 1
            } else {
                positions[contact.id] = all.count
                all.append(contact)
                added += 1
            }
        }
        guard added > 0 || named > 0 else { return (saved.filter(\.hasDetails), 0, 0) }
        all.sort {
            if $0.hasName != $1.hasName { return $0.hasName }
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let file = try fileURL(pin)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return (all.filter(\.hasDetails), added, named)
    }

    private func fileURL(_ pin: String) throws -> URL {
        guard pin.count == 64, pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return directory.appendingPathComponent(pin).appendingPathExtension("json")
    }
}

private final class ContactSearch: ObservableObject {
    @Published var query = ""
}

struct PhoneContactsView: View {
    @ObservedObject var model: MacModel
    @StateObject private var search = ContactSearch()
    @Environment(\.colorScheme) private var colorScheme

    private var results: [Wire.Contact] {
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.contacts }
        return model.contacts.filter {
            ([$0.name] + $0.phones + $0.emails).contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .accessibilityHidden(true)
                    TextField("Search contacts", text: $search.query)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Search contacts")
                    if !search.query.isEmpty {
                        Button {
                            search.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(GoogleTheme.surface(for: colorScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(GoogleTheme.outlineVariant(for: colorScheme), lineWidth: 1)
                }

                Button("Sync now", systemImage: "arrow.clockwise", action: model.syncContacts)
                    .buttonStyle(GooglePillButtonStyle(role: .tonal))
                    .disabled(!model.contactsAvailable)
            }

            HStack(alignment: .center) {
                Text(model.contactsStatus)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                Spacer()
                GoogleStatusPill(text: "\(model.contacts.count) saved", showDot: false, tone: .neutral)
            }
            .font(.subheadline)

            if results.isEmpty {
                VStack(spacing: 10) {
                    GoogleIconBadge(systemImage: "person.2.fill", tone: .neutral, size: 46, iconSize: 20, circular: true)
                    Text(model.contacts.isEmpty ? "No contacts saved yet." : "No matching contacts.")
                        .font(.headline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .googleCard()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, contact in
                            if index > 0 {
                                Divider().opacity(0.55)
                            }
                            ContactRow(contact: contact)
                        }
                    }
                }
                .googleCard()
            }
        }
    }
}

private final class ContactRowState: ObservableObject {
    @Published var isHovered = false
    @Published var copied = false
}

private struct ContactRow: View {
    let contact: Wire.Contact
    @StateObject private var state = ContactRowState()
    @Environment(\.colorScheme) private var colorScheme

    private var phoneNumber: String? {
        contact.phones.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            GoogleMonogramAvatar(name: contact.displayName, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(contact.displayName)
                    .font(.headline)
                ForEach(contact.phones.filter { contact.hasName || $0 != contact.displayName }, id: \.self) { phone in
                    Label(phone, systemImage: "phone")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
                ForEach(contact.emails.filter { contact.hasName || $0 != contact.displayName }, id: \.self) { email in
                    Label(email, systemImage: "envelope")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                }
            }
            .textSelection(.enabled)

            Spacer(minLength: 8)

            if let phoneNumber, state.isHovered || state.copied {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(phoneNumber, forType: .string)
                    state.copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        state.copied = false
                    }
                } label: {
                    Label(state.copied ? "Copied" : "Copy", systemImage: state.copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(GooglePillButtonStyle(role: .tonal, compact: true))
                .help("Copy \(phoneNumber)")
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .onHover { hovering in
            state.isHovered = hovering
        }
    }
}
