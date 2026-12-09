import SwiftUI

@MainActor
final class USBPhoneStatus: ObservableObject {
    @Published private(set) var hasScanned = false
    @Published private(set) var device: USBPhoneStorage.Device?
    @Published private(set) var enabled: Bool?
    @Published private(set) var battery: USBPhoneStorage.BatteryStatus?
    @Published private(set) var changing = false
    @Published private(set) var message: String?

    private var revision = 0

    func watch() async {
        while !Task.isCancelled {
            if !changing {
                let currentRevision = revision
                let snapshot = await Task.detached {
                    try? Self.readState()
                }.value
                guard !Task.isCancelled else { return }
                if currentRevision == revision {
                    if device?.serial != snapshot?.device.serial { message = nil }
                    if device != snapshot?.device { device = snapshot?.device }
                    if enabled != snapshot?.enabled { enabled = snapshot?.enabled }
                    if battery != snapshot?.battery { battery = snapshot?.battery }
                    if !hasScanned { hasScanned = true }
                }
            }
            do {
                try await Task.sleep(nanoseconds: 3_000_000_000)
            } catch {
                return
            }
        }
    }

    func toggle() {
        guard let serial = device?.serial, enabled != nil, !changing else { return }
        revision += 1
        changing = true
        message = nil
        Task {
            defer { changing = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let storage = try USBPhoneStorage()
                    let device = try storage.discover()
                    guard device.serial == serial else { throw USBPhoneStorage.Failure.phoneUnavailable }
                    let requested = try !storage.doNotDisturbEnabled(on: device)
                    try storage.setDoNotDisturb(requested, on: device)
                    var actual = try storage.doNotDisturbEnabled(on: device)
                    for _ in 0..<5 where actual != requested {
                        try await Task.sleep(nanoseconds: 150_000_000)
                        actual = try storage.doNotDisturbEnabled(on: device)
                    }
                    return (requested, actual)
                }.value
                enabled = result.1
                if result.0 != result.1 {
                    message = "Android kept its current Do Not Disturb state."
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private nonisolated static func readState() throws -> (
        device: USBPhoneStorage.Device, enabled: Bool?, battery: USBPhoneStorage.BatteryStatus?
    ) {
        let storage = try USBPhoneStorage()
        let device = try storage.discover()
        return (device, try? storage.doNotDisturbEnabled(on: device), try? storage.batteryStatus(on: device))
    }
}
