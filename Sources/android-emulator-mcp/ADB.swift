import Foundation

enum SDK {
    static let root: String? = {
        let env = ProcessInfo.processInfo.environment
        let candidates = [
            env["ANDROID_HOME"],
            env["ANDROID_SDK_ROOT"],
            NSHomeDirectory() + "/Library/Android/sdk",
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) }
    }()

    static func path(_ relative: String) throws -> String {
        guard let root else {
            throw ToolError(
                "Android SDK not found. Set ANDROID_HOME to the SDK directory (Android Studio > Settings > Android SDK)."
            )
        }
        return root + "/" + relative
    }

    static func adb() throws -> String { try path("platform-tools/adb") }
    static func emulator() throws -> String { try path("emulator/emulator") }
}

struct Device {
    let serial: String
    let state: String
    var avd: String?

    var label: String { avd.map { "\(serial) (\($0))" } ?? serial }
}

/// Starts the adb daemon once, without pipes, so it can never hold our output pipes open.
private let adbServerStarted: Void = {
    guard let adb = try? SDK.adb() else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: adb)
    process.arguments = ["start-server"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
}()

@discardableResult
func adb(_ arguments: [String], timeout: TimeInterval = 30) throws -> RunResult {
    _ = adbServerStarted
    return try run(try SDK.adb(), arguments, timeout: timeout)
}

@discardableResult
func shell(_ serial: String, _ command: String, timeout: TimeInterval = 30) throws -> String {
    try adb(["-s", serial, "shell", command], timeout: timeout).text
}

/// Quote a string for the device-side shell.
func q(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

func listDevices() throws -> [Device] {
    var devices: [Device] = []
    for line in try adb(["devices"]).text.split(whereSeparator: \.isNewline).dropFirst() {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2 else { continue }
        devices.append(Device(serial: String(fields[0]), state: String(fields[1])))
    }
    for i in devices.indices where devices[i].serial.hasPrefix("emulator-") {
        // Fails while the emulator console is still coming up; that's fine.
        if let out = try? adb(["-s", devices[i].serial, "emu", "avd", "name"], timeout: 5).text,
           let name = out.split(whereSeparator: \.isNewline).first {
            devices[i].avd = name.trimmingCharacters(in: .whitespaces)
        }
    }
    return devices
}

func listAvds() throws -> [String] {
    try run(try SDK.emulator(), ["-list-avds"], timeout: 15).text
        .split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.contains(" ") }
}

/// The given serial, or the only running device.
func resolveSerial(_ serial: String?) throws -> String {
    if let serial, !serial.isEmpty { return serial }
    let online = try listDevices().filter { $0.state == "device" }
    switch online.count {
    case 1:
        return online[0].serial
    case 0:
        throw ToolError("No running device. Start one with start_emulator (see list_avds).")
    default:
        throw ToolError(
            "Multiple devices are running; pass \"serial\". Devices: "
                + online.map(\.label).joined(separator: ", ")
        )
    }
}
