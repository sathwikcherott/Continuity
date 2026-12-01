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

struct ContactStore: Sendable {
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory
        .appendingPathComponent("Continuity/Contacts", isDirectory: true)) {
        self.directory = directory
    }

    func load(pin: String) throws -> [Wire.Contact] {
        let url = try fileURL(pin)
        do {
            return try JSONDecoder().decode([Wire.Contact].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func merge(_ incoming: [Wire.Contact], pin: String) throws -> (contacts: [Wire.Contact], added: Int) {
        let saved = try load(pin: pin)
        var known = Set(saved.map(\.id))
        let additions = incoming.filter { known.insert($0.id).inserted }
        guard !additions.isEmpty else { return (saved, 0) }

        let all = (saved + additions).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let file = try fileURL(pin)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(all).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return (all, additions.count)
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

    private var results: [Wire.Contact] {
        let query = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.contacts }
        return model.contacts.filter {
            ([$0.name] + $0.phones + $0.emails).contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Search contacts", text: $search.query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search contacts")
                Button("Sync now", systemImage: "arrow.clockwise", action: model.syncContacts)
                    .disabled(!model.contactsAvailable)
            }
            HStack(alignment: .top) {
                Text(model.contactsStatus).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text("\(model.contacts.count) saved on this Mac")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if results.isEmpty {
                Text(model.contacts.isEmpty ? "No contacts saved yet." : "No matching contacts.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results) { contact in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(contact.name.isEmpty ? "Unnamed contact" : contact.name)
                                    .font(.headline)
                                ForEach(contact.phones, id: \.self) { phone in Text(phone) }
                                ForEach(contact.emails, id: \.self) { email in Text(email) }
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
