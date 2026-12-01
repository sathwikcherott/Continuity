import Foundation

struct USBPhoneStorage: Sendable {
    struct BatteryStatus: Equatable, Sendable {
        let percentage: Int
        let usbPowered: Bool
        let charging: Bool
        let full: Bool

        init(percentage: Int, usbPowered: Bool, charging: Bool, full: Bool) {
            self.percentage = percentage
            self.usbPowered = usbPowered
            self.charging = charging
            self.full = full
        }

        init?(diagnostics: String) {
            var values: [String: String] = [:]
            for line in diagnostics.split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: ":", maxSplits: 1)
                guard fields.count == 2 else { continue }
                let key = fields[0].trimmingCharacters(in: .whitespaces)
                values[key] = fields[1].trimmingCharacters(in: .whitespaces)
            }
            guard let level = values["level"].flatMap(Int.init),
                  let scale = values["scale"].flatMap(Int.init),
                  scale > 0, (0...scale).contains(level) else { return nil }

            percentage = Int((Double(level) / Double(scale) * 100).rounded())
            usbPowered = values["USB powered"] == "true"
            charging = values["status"] == "2"
            full = values["status"] == "5"
        }
    }

    struct Entry: Identifiable, Sendable {
        let name: String
        let isDirectory: Bool
        var id: Data { Data(name.utf8) }
    }

    struct Device: Sendable {
        let serial: String
        let transportID: UInt64
    }

    struct FileInfo: Sendable {
        let size: Int64
        let modified: Date
    }

    enum Failure: LocalizedError {
        case missingPlatformTools, noPhone, multiplePhones, phoneUnavailable, unreadableFolder
        case unreadableFile, incompleteCopy, copyFailed, doNotDisturbUnavailable

        var errorDescription: String? {
            switch self {
            case .missingPlatformTools: return "Install Android SDK Platform-Tools to use Phone Files."
            case .noPhone: return "Connect your Android phone by USB with USB debugging enabled, then click Refresh."
            case .multiplePhones: return "Connect just one Android device by USB, then click Refresh."
            case .phoneUnavailable: return "Unlock your phone, authorize USB debugging on it if prompted, then click Refresh."
            case .unreadableFolder: return "Couldn’t read this folder. Check the USB connection or go back to shared storage."
            case .unreadableFile: return "Couldn’t read this file. Check the USB connection and refresh the folder."
            case .incompleteCopy: return "The copy was incomplete. Check the USB cable and available Mac storage, then try again."
            case .copyFailed: return "Couldn’t save the copy. Check that the destination is writable and has enough space."
            case .doNotDisturbUnavailable: return "Couldn’t access Do Not Disturb on the phone. Check the USB connection and try again."
            }
        }
    }

    private let adb: URL

    init() throws {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let environment = ProcessInfo.processInfo.environment
        let sdk = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]]
            .compactMap { $0 }
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: $0).appendingPathComponent("platform-tools/adb") }
        let candidates = sdk + [
            home.appendingPathComponent("Library/Android/sdk/platform-tools/adb"),
            URL(fileURLWithPath: "/opt/homebrew/bin/adb"),
            URL(fileURLWithPath: "/usr/local/bin/adb")
        ]
        guard let executable = candidates.first(where: { fileManager.isExecutableFile(atPath: $0.path) }) else {
            throw Failure.missingPlatformTools
        }
        adb = executable
    }

    func discover() throws -> Device {
        let listing = String(decoding: try run(["devices", "-l"], failure: .phoneUnavailable), as: UTF8.self)
        let usbDevices = listing.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace) }
            .filter { $0.count >= 2 && $0.dropFirst(2).contains { $0.hasPrefix("usb:") } }
        guard let fields = usbDevices.first else { throw Failure.noPhone }
        guard usbDevices.count == 1 else { throw Failure.multiplePhones }
        guard fields[1] == "device",
              let transport = fields.first(where: { $0.hasPrefix("transport_id:") }),
              let id = UInt64(transport.dropFirst("transport_id:".count)) else { throw Failure.phoneUnavailable }
        return Device(serial: String(fields[0]), transportID: id)
    }

    func connectContactsBridge(to port: UInt16, on device: Device) throws {
        let target = "tcp:\(port)"
        let args = ["-t", String(device.transportID), "reverse"]
        let devicePort = "tcp:54522"
        do {
            _ = try run(args + ["--no-rebind", devicePort, target], failure: .phoneUnavailable)
        } catch {
            let mapping = try run(args + ["--list"], failure: .phoneUnavailable)
            let entries = String(decoding: mapping, as: UTF8.self).split(whereSeparator: \.isNewline)
            guard entries.contains(where: { line in
                let fields = line.split(whereSeparator: \.isWhitespace)
                return fields.count >= 2 && fields[fields.count - 2] == devicePort && fields[fields.count - 1] == target
            }) else { throw error }
        }
    }

    func list(_ components: [String], on device: Device) throws -> [Entry] {
        let script = """
        \(resolve(components)) &&
        [ -d "$target" ] && [ -r "$target" ] && [ -x "$target" ] || exit 1
        for item in "$target"/* "$target"/.[!.]* "$target"/..?*; do
            [ -L "$item" ] && continue
            name=${item##*/}
            if [ -d "$item" ]; then
                printf 'd%s\\000' "$name"
            elif [ -f "$item" ]; then
                printf 'f%s\\000' "$name"
            fi
        done
        exit 0
        """
        let data = try shell(script, on: device, failure: .unreadableFolder)
        return data.split(separator: 0).compactMap { record in
            guard let type = record.first, type == 100 || type == 102,
                  let name = String(bytes: record.dropFirst(), encoding: .utf8),
                  !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
            return Entry(name: name, isDirectory: type == 100)
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func copy(_ components: [String], on device: Device, to directory: URL) throws -> URL {
        guard let filename = components.last else { throw Failure.unreadableFile }
        let expectedSize = try fileInfo(components, on: device).size

        let manager = FileManager.default
        let staging = directory.appendingPathComponent(".continuity-\(UUID().uuidString)", isDirectory: true)
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure.copyFailed
        }
        defer { try? manager.removeItem(at: staging) }

        let partial = staging.appendingPathComponent("copy")
        guard manager.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.copyFailed
        }
        do {
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            let script = """
            \(resolve(components)) && [ -f "$target" ] && cat -- "$target"
            """
            _ = try shell(script, on: device, failure: .incompleteCopy, output: output)
            try output.synchronize()
        } catch {
            throw Failure.incompleteCopy
        }
        guard let actualSize = try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(actualSize) == expectedSize else { throw Failure.incompleteCopy }

        let original = directory.appendingPathComponent(filename)
        let destination: URL
        if manager.fileExists(atPath: original.path) {
            let stem = original.deletingPathExtension().lastPathComponent
            let ext = original.pathExtension
            let duplicateName = "\(stem)-\(UUID().uuidString.prefix(8))"
            let alternate = directory.appendingPathComponent(duplicateName)
            destination = ext.isEmpty ? alternate : alternate.appendingPathExtension(ext)
        } else {
            destination = original
        }
        do {
            try manager.moveItem(at: partial, to: destination)
        } catch {
            throw Failure.copyFailed
        }
        return destination
    }

    func fileInfo(_ components: [String], on device: Device) throws -> FileInfo {
        let probe = """
        \(resolve(components)) && [ -f "$target" ] && [ -r "$target" ] && stat -c '%s %Y' -- "$target"
        """
        let response = try shell(probe, on: device, failure: .unreadableFile)
        let fields = String(decoding: response, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, let size = Int64(fields[0]), size >= 0, let seconds = Int64(fields[1]) else {
            throw Failure.unreadableFile
        }
        return FileInfo(size: size, modified: Date(timeIntervalSince1970: Double(seconds)))
    }

    func previewData(_ components: [String], on device: Device, size: Int64) throws -> Data {
        let limit: Int64 = 24 * 1024 * 1024
        guard size <= limit else { return Data() }
        let script = """
        \(resolve(components)) && [ -f "$target" ] && head -c \(size + 1) -- "$target"
        """
        let data = try shell(script, on: device, failure: .unreadableFile)
        guard Int64(data.count) == size else { throw Failure.incompleteCopy }
        return data
    }

    func batteryStatus(on device: Device) throws -> BatteryStatus? {
        let data = try shell("dumpsys battery", on: device, failure: .phoneUnavailable)
        return BatteryStatus(diagnostics: String(decoding: data, as: UTF8.self))
    }

    func doNotDisturbEnabled(on device: Device) throws -> Bool {
        let result = try shell("settings get global zen_mode", on: device, failure: .doNotDisturbUnavailable)
        let value = String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mode = Int(value), (0...3).contains(mode) else { throw Failure.doNotDisturbUnavailable }
        return mode != 0
    }

    func setDoNotDisturb(_ enabled: Bool, on device: Device) throws {
        let mode = enabled ? "priority" : "off"
        _ = try shell("cmd notification set_dnd \(mode)", on: device, failure: .doNotDisturbUnavailable)
    }

    // Keep the path under shared storage and reject symlinks in its components.
    private func resolve(_ components: [String]) -> String {
        let suffix = components.isEmpty ? "" : "/" + components.joined(separator: "/")
        let quoted = "'" + suffix.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return """
        root=$(realpath /sdcard) &&
        [ -n "$root" ] &&
        path="$root"\(quoted) &&
        target=$(realpath -- "$path" && printf .) &&
        target=${target%??} &&
        [ "$target" = "$path" ]
        """
    }

    private func shell(_ script: String, on device: Device, failure: Failure, output: FileHandle? = nil) throws -> Data {
        try run(["-t", String(device.transportID), "shell", "-T", "-n", script], failure: failure, output: output)
    }

    private func run(_ arguments: [String], failure: Failure, output: FileHandle? = nil) throws -> Data {
        let process = Process()
        process.executableURL = adb
        process.arguments = ["-H", "localhost", "-P", "5037"] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        if let output {
            process.standardOutput = output
        } else {
            process.standardOutput = pipe
        }
        do {
            try process.run()
            let data = output == nil ? try pipe.fileHandleForReading.readToEnd() ?? Data() : Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw failure }
            return data
        } catch {
            if process.isRunning { process.terminate() }
            throw failure
        }
    }
}
