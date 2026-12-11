import AppKit
import SwiftUI

private enum MirrorControl: Int {
    case back, home, recents, volumeUp, volumeDown, screenshot, power

    var androidKey: Int? {
        switch self {
        case .back: 4
        case .home: 3
        case .recents: 187
        case .volumeUp: 24
        case .volumeDown: 25
        case .screenshot: nil
        case .power: 26
        }
    }
}

@MainActor
final class USBMirrorSession: ObservableObject {
    enum Connection: String, CaseIterable { case usb = "USB", wifi = "Wi-Fi" }

    @Published var connection = Connection.wifi
    @Published private(set) var active = false
    @Published private(set) var stopping = false
    @Published private(set) var message: String?
    private var process: Process?
    private var controlOutput: FileHandle?
    private var controlEvents: Task<Void, Never>?
    private var commands: USBPreviewCancellation?
    private let controlQueue = DispatchQueue(label: "Continuity mirror controls", qos: .userInitiated)

    func clearMessage() { message = nil }

    func start(with device: USBPhoneStorage.Device) {
        guard process == nil else { return }
        message = nil
        do {
            let storage = try USBPhoneStorage()
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/scrcpy")
            guard let resources = Bundle.main.resourceURL?.appendingPathComponent("Mirroring"),
                  FileManager.default.isExecutableFile(atPath: helper.path) else {
                message = "Screen mirroring is unavailable in this build."
                return
            }

            let mirror = Process()
            mirror.executableURL = helper
            mirror.arguments = [
                "--serial", device.serial, "--window-title", "Continuity · Phone Screen",
                "--max-size", "1600", "--max-fps", "30", "--video-bit-rate", "4M",
                "--no-audio", "--no-clipboard-autosync", "--no-mouse-hover", "--pause-on-exit=false",
                "--background-color=#24272e"
            ]
            var environment = ProcessInfo.processInfo.environment
            environment["ADB"] = storage.adb.path
            environment["SCRCPY_SERVER_PATH"] = resources.appendingPathComponent("scrcpy-server").path
            environment["SCRCPY_ICON_DIR"] = resources.path
            mirror.environment = environment
            mirror.standardInput = FileHandle.nullDevice
            let output = Pipe()
            mirror.standardOutput = output
            mirror.standardError = FileHandle.nullDevice
            mirror.terminationHandler = { [weak self] finished in
                let status = finished.terminationStatus
                Task { @MainActor in
                    guard let self, self.process === finished else { return }
                    self.closeControls()
                    self.process = nil
                    self.active = false
                    if self.stopping {
                        self.stopping = false
                    } else if status == 2 {
                        self.message = "The phone disconnected. Reconnect it to start mirroring again."
                    } else if status != 0 {
                        self.message = "Mirroring couldn’t start. Make sure the phone is unlocked and USB debugging is authorized."
                    }
                }
            }
            try mirror.run()
            process = mirror
            let commands = USBPreviewCancellation()
            self.commands = commands
            let reader = output.fileHandleForReading
            controlOutput = reader
            controlEvents = Task { [weak self] in
                do {
                    for try await line in reader.bytes.lines {
                        guard !Task.isCancelled else { break }
                        let prefix = "continuity-control:"
                        guard line.hasPrefix(prefix),
                              let tag = Int(line.dropFirst(prefix.count)),
                              let control = MirrorControl(rawValue: tag) else { continue }
                        self?.send(control, using: storage, to: device, cancellation: commands)
                    }
                } catch {
                    // The helper closes its output when mirroring ends.
                }
            }
            active = true
        } catch {
            message = error.localizedDescription
        }
    }

    func stop() {
        closeControls()
        guard let process, process.isRunning, !stopping else { return }
        stopping = true
        process.terminate()
    }

    private func closeControls() {
        commands?.cancel()
        commands = nil
        controlEvents?.cancel()
        controlEvents = nil
        try? controlOutput?.close()
        controlOutput = nil
    }

    private func send(_ control: MirrorControl, using storage: USBPhoneStorage,
                      to device: USBPhoneStorage.Device, cancellation: USBPreviewCancellation) {
        controlQueue.async { [weak self] in
            if let key = control.androidKey {
                try? storage.sendMirrorKey(key, on: device, cancellation: cancellation)
            } else {
                let file = try? storage.saveMirrorScreenshot(on: device, cancellation: cancellation)
                Task { @MainActor in
                    guard !cancellation.isCancelled else { return }
                    self?.message = file == nil ? "Couldn’t save the screenshot." : "Screenshot saved to Downloads / Continuity."
                }
            }
        }
    }
}

struct USBMirrorView: View {
    @ObservedObject var session: USBMirrorSession
    let device: USBPhoneStorage.Device?
    @ObservedObject var model: MacModel
    var bringWirelessWindowToFront: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 18) {
            if session.active {
                GoogleIconBadge(systemImage: "iphone.radiowaves.left.and.right", tone: .connected, size: 56, iconSize: 24, circular: true)
                Text("Phone screen session active")
                    .font(.title3.weight(.semibold))
                Text(session.message ?? "Right-click the controls on the Phone Screen window to undock them.")
                    .font(.subheadline)
                    .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                    .multilineTextAlignment(.center)
                Button(session.stopping ? "Stopping…" : "Stop Mirroring", action: session.stop)
                    .buttonStyle(GooglePillButtonStyle(role: .destructiveTonal))
                    .disabled(session.stopping)
            } else {
                GoogleIconBadge(
                    systemImage: (session.connection == .wifi && model.screenMirror.sharing)
                        ? "iphone.radiowaves.left.and.right"
                        : "iphone",
                    tone: (session.connection == .wifi && model.screenMirror.sharing) ? .connected : .primary,
                    size: 54,
                    iconSize: 24,
                    circular: true
                )
                Text("Mirror your Android phone")
                    .font(.title3.weight(.semibold))

                HStack(spacing: 6) {
                    ForEach(USBMirrorSession.Connection.allCases, id: \.self) { connection in
                        GoogleFilterChip(
                            title: connection.rawValue,
                            selected: session.connection == connection,
                            icon: connection == .wifi ? "wifi" : "cable.connector"
                        ) {
                            session.connection = connection
                            session.clearMessage()
                        }
                    }
                }

                if session.connection == .wifi {
                    WirelessScreenView(
                        screen: model.screenMirror,
                        server: model.server,
                        connected: model.connected,
                        bringWindowToFront: bringWirelessWindowToFront
                    )
                } else {
                    Text("Connect your phone by USB, enable USB debugging, and unlock it.")
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .multilineTextAlignment(.center)
                    if device == nil {
                        GoogleStatusPill(
                            text: "USB mirror only works when USB debugging is on",
                            showDot: false,
                            tone: .warning
                        )
                    }
                    Button("Start Mirroring") {
                        if let device { session.start(with: device) }
                    }
                    .buttonStyle(GooglePillButtonStyle(role: .filled))
                    .disabled(device == nil)
                }
                if let message = session.message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(GoogleTheme.onSurfaceVariant(for: colorScheme))
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .googleCard(cornerRadius: 22)
    }
}
