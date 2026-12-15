import Foundation

typealias Args = [String: Any]
typealias Content = [[String: Any]]

struct Tool {
    let name: String
    let description: String
    var properties: [String: [String: Any]] = [:]
    var required: [String] = []
    let handler: (Args) throws -> Content

    var definition: [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
                "required": required,
            ] as [String: Any],
        ]
    }
}

// MARK: - Argument and schema helpers

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func int(_ key: String) -> Int? { (self[key] as? NSNumber)?.intValue }
    func bool(_ key: String, default value: Bool = false) -> Bool { self[key] as? Bool ?? value }

    func requireString(_ key: String) throws -> String {
        guard let value = string(key) else { throw ToolError("Missing required string argument \"\(key)\".") }
        return value
    }

    func requireInt(_ key: String) throws -> Int {
        guard let value = int(key) else { throw ToolError("Missing required integer argument \"\(key)\".") }
        return value
    }
}

private func str(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
private func int(_ description: String) -> [String: Any] { ["type": "integer", "description": description] }
private func bool(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }

private let serialProp = str("Device serial (e.g. emulator-5554). Optional when exactly one device is running.")

private func text(_ s: String) -> Content {
    [["type": "text", "text": s.isEmpty ? "(no output)" : s]]
}

private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

// MARK: - Tools

let tools: [Tool] = [
    Tool(
        name: "list_avds",
        description:
            "List the Android Virtual Devices (emulators) defined in Android Studio, and which ones are currently running."
    ) { _ in
        let devices = try listDevices()
        let lines = try listAvds().map { name -> String in
            if let running = devices.first(where: { $0.avd == name }) {
                return "\(name)  (running: \(running.serial))"
            }
            return name
        }
        return text(lines.isEmpty ? "No AVDs found." : lines.joined(separator: "\n"))
    },

    Tool(
        name: "list_devices",
        description: "List devices currently connected to adb (running emulators and physical devices)."
    ) { _ in
        let lines = try listDevices().map { d in
            "\(d.serial)  \(d.state)" + (d.avd.map { "  avd=\($0)" } ?? "")
        }
        return text(lines.isEmpty ? "No devices connected." : lines.joined(separator: "\n"))
    },

    Tool(
        name: "start_emulator",
        description:
            "Boot an AVD by name and (by default) wait until Android has finished booting. Returns the device serial. If the AVD is already running, returns its serial immediately.",
        properties: [
            "avd": str("AVD name from list_avds"),
            "cold_boot": bool("Skip the quick-boot snapshot (default false)"),
            "wipe_data": bool("Reset the AVD's user data before booting (default false)"),
            "wait_for_boot": bool("Wait for boot to complete (default true)"),
            "timeout_sec": int("Boot timeout in seconds (default 180)"),
        ],
        required: ["avd"]
    ) { args in
        let avd = try args.requireString("avd")
        let avds = try listAvds()
        guard avds.contains(avd) else {
            throw ToolError("Unknown AVD \"\(avd)\". Available: \(avds.isEmpty ? "(none)" : avds.joined(separator: ", "))")
        }
        let existing = try listDevices().first { $0.avd == avd }
        if existing == nil {
            var emulatorArgs = ["-avd", avd]
            if args.bool("cold_boot") { emulatorArgs.append("-no-snapshot-load") }
            if args.bool("wipe_data") { emulatorArgs.append("-wipe-data") }
            try spawnDetached(try SDK.emulator(), emulatorArgs)
        }
        if !args.bool("wait_for_boot", default: true) {
            return text(existing.map { "Already running: \($0.serial)" } ?? "Starting \(avd) (not waiting for boot).")
        }
        let deadline = Date().addingTimeInterval(TimeInterval(args.int("timeout_sec") ?? 180))
        while Date() < deadline {
            if let device = try listDevices().first(where: { $0.avd == avd && $0.state == "device" }),
               let booted = try? shell(device.serial, "getprop sys.boot_completed", timeout: 5),
               trimmed(booted) == "1" {
                return text("\(avd) is ready: \(device.serial)")
            }
            Thread.sleep(forTimeInterval: 2)
        }
        throw ToolError("Timed out waiting for \(avd) to boot.")
    },

    Tool(
        name: "stop_emulator",
        description: "Shut down a running emulator.",
        properties: ["serial": serialProp]
    ) { args in
        let serial = try resolveSerial(args.string("serial"))
        try adb(["-s", serial, "emu", "kill"])
        return text("Stopped \(serial)")
    },

    Tool(
        name: "screenshot",
        description:
            "Capture the device screen as a PNG. The image may be downscaled; the response states the scale. tap/swipe coordinates are always in device pixels, so divide image coordinates by the scale (or use get_ui_tree, whose bounds are already in device pixels).",
        properties: [
            "serial": serialProp,
            "max_size": int("Maximum long-edge size of the returned image in pixels (default 1280)"),
        ]
    ) { args in
        let serial = try resolveSerial(args.string("serial"))
        let raw = try adb(["-s", serial, "exec-out", "screencap", "-p"]).stdout
        guard let device = pngSize(raw) else { throw ToolError("screencap returned no image.") }
        let png = downscale(raw, maxSize: args.int("max_size") ?? 1280)
        let image = pngSize(png) ?? device
        let info: String
        if image.width == device.width {
            info = "Device \(device.width)x\(device.height) px. Image is full size."
        } else {
            let scale = String(format: "%.4f", Double(image.width) / Double(device.width))
            info = "Device \(device.width)x\(device.height) px. Image \(image.width)x\(image.height) (scale \(scale)). device_xy = image_xy / \(scale)"
        }
        return [
            ["type": "text", "text": info],
            ["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
        ]
    },

    Tool(
        name: "get_ui_tree",
        description:
            "Dump the current screen's UI hierarchy (uiautomator): one line per element with text, content-desc, resource id, bounds and center in device pixels. Prefer this over screenshots for finding tap targets.",
        properties: [
            "serial": serialProp,
            "raw": bool("Return the raw XML instead of the compact form (default false)"),
        ]
    ) { args in
        let serial = try resolveSerial(args.string("serial"))
        let path = "/data/local/tmp/android-mcp-ui.xml"
        let dump = try adb(["-s", serial, "exec-out", "uiautomator dump \(path) >/dev/null && cat \(path)"])
        guard dump.text.contains("<hierarchy") else {
            throw ToolError("uiautomator dump failed: \(trimmed(dump.text))")
        }
        return text(args.bool("raw") ? dump.text : try compactUITree(dump.stdout))
    },

    Tool(
        name: "tap",
        description: "Tap at a point (device pixels). Set duration_ms for a long press.",
        properties: [
            "serial": serialProp,
            "x": int("X in device pixels"),
            "y": int("Y in device pixels"),
            "duration_ms": int("Hold time for a long press"),
        ],
        required: ["x", "y"]
    ) { args in
        let (x, y) = (try args.requireInt("x"), try args.requireInt("y"))
        let serial = try resolveSerial(args.string("serial"))
        if let duration = args.int("duration_ms") {
            try shell(serial, "input swipe \(x) \(y) \(x) \(y) \(duration)")
            return text("Tapped (\(x),\(y)) for \(duration)ms")
        }
        try shell(serial, "input tap \(x) \(y)")
        return text("Tapped (\(x),\(y))")
    },

    Tool(
        name: "swipe",
        description:
            "Swipe/drag from one point to another (device pixels). To scroll content down, swipe from bottom to top.",
        properties: [
            "serial": serialProp,
            "x1": int("Start X"),
            "y1": int("Start Y"),
            "x2": int("End X"),
            "y2": int("End Y"),
            "duration_ms": int("Default 300"),
        ],
        required: ["x1", "y1", "x2", "y2"]
    ) { args in
        let (x1, y1) = (try args.requireInt("x1"), try args.requireInt("y1"))
        let (x2, y2) = (try args.requireInt("x2"), try args.requireInt("y2"))
        let serial = try resolveSerial(args.string("serial"))
        try shell(serial, "input swipe \(x1) \(y1) \(x2) \(y2) \(args.int("duration_ms") ?? 300)")
        return text("Swiped (\(x1),\(y1)) -> (\(x2),\(y2))")
    },

    Tool(
        name: "input_text",
        description:
            "Type text into the focused field. ASCII only (adb `input text` cannot send non-ASCII such as Japanese). The text goes through the device's keyboard, so if the keyboard is in a Japanese (romaji) mode it gets converted to kana; switch the keyboard to English first.",
        properties: [
            "serial": serialProp,
            "text": str("Text to type"),
            "submit": bool("Press Enter afterwards (default false)"),
        ],
        required: ["text"]
    ) { args in
        let value = try args.requireString("text")
        guard value.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) else {
            throw ToolError("input_text supports printable ASCII only.")
        }
        let serial = try resolveSerial(args.string("serial"))
        try shell(serial, "input text " + q(value.replacingOccurrences(of: " ", with: "%s")))
        let submit = args.bool("submit")
        if submit { try shell(serial, "input keyevent KEYCODE_ENTER") }
        return text("Typed \(value.count) characters" + (submit ? " and pressed Enter" : ""))
    },

    Tool(
        name: "press_key",
        description:
            "Send a key event. Accepts an Android keycode name with or without the KEYCODE_ prefix (BACK, HOME, ENTER, APP_SWITCH, DEL, TAB, DPAD_DOWN, VOLUME_UP, POWER, MENU, ESCAPE ...) or a numeric keycode.",
        properties: [
            "serial": serialProp,
            "key": str("Keycode name or number"),
            "long_press": bool("Long-press the key (default false)"),
        ],
        required: ["key"]
    ) { args in
        let key = trimmed(try args.requireString("key")).uppercased()
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
        guard !key.isEmpty, key.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ToolError("Invalid key: \(key)")
        }
        let code = Int(key) != nil || key.hasPrefix("KEYCODE_") ? key : "KEYCODE_\(key)"
        let serial = try resolveSerial(args.string("serial"))
        try shell(serial, "input keyevent \(args.bool("long_press") ? "--longpress " : "")\(code)")
        return text("Pressed \(code)")
    },

    Tool(
        name: "install_apk",
        description: "Install an APK from the host machine onto the device (replaces an existing install).",
        properties: [
            "serial": serialProp,
            "apk_path": str("Absolute path to the .apk on the host"),
            "grant_permissions": bool("Grant all runtime permissions (-g)"),
        ],
        required: ["apk_path"]
    ) { args in
        let apk = try args.requireString("apk_path")
        let serial = try resolveSerial(args.string("serial"))
        var adbArgs = ["-s", serial, "install", "-r"]
        if args.bool("grant_permissions") { adbArgs.append("-g") }
        adbArgs.append(apk)
        return text(trimmed(try adb(adbArgs, timeout: 300).text))
    },

    Tool(
        name: "launch_app",
        description: "Launch an app by package name (its launcher activity), or a specific activity if given.",
        properties: [
            "serial": serialProp,
            "package": str("e.g. com.android.settings"),
            "activity": str("Activity class, e.g. .MainActivity"),
        ],
        required: ["package"]
    ) { args in
        let package = try args.requireString("package")
        let serial = try resolveSerial(args.string("serial"))
        let activity = args.string("activity")
        let out: String
        if let activity {
            out = try shell(serial, "am start -n " + q("\(package)/\(activity)"))
        } else {
            out = try shell(serial, "monkey -p \(q(package)) -c android.intent.category.LAUNCHER 1")
        }
        if out.contains("Error") || out.contains("No activities found") { throw ToolError(trimmed(out)) }
        return text("Launched \(package)" + (activity.map { "/\($0)" } ?? ""))
    },

    Tool(
        name: "stop_app",
        description: "Force-stop an app. Optionally clear its data as well.",
        properties: [
            "serial": serialProp,
            "package": str("Package name"),
            "clear_data": bool("Also wipe the app's data (pm clear)"),
        ],
        required: ["package"]
    ) { args in
        let package = try args.requireString("package")
        let serial = try resolveSerial(args.string("serial"))
        try shell(serial, "am force-stop \(q(package))")
        let clear = args.bool("clear_data")
        if clear { try shell(serial, "pm clear \(q(package))") }
        return text("Stopped \(package)" + (clear ? " and cleared its data" : ""))
    },

    Tool(
        name: "list_packages",
        description: "List installed packages. By default only third-party (user-installed) apps.",
        properties: [
            "serial": serialProp,
            "filter": str("Substring the package name must contain"),
            "include_system": bool("Include system packages (default false)"),
        ]
    ) { args in
        let serial = try resolveSerial(args.string("serial"))
        let filter = args.string("filter") ?? ""
        let packages = try shell(serial, "pm list packages" + (args.bool("include_system") ? "" : " -3"))
            .split(whereSeparator: \.isNewline)
            .map { trimmed(String($0)).replacingOccurrences(of: "package:", with: "") }
            .filter { !$0.isEmpty && (filter.isEmpty || $0.contains(filter)) }
            .sorted()
        return text(packages.isEmpty ? "No packages matched." : packages.joined(separator: "\n"))
    },

    Tool(
        name: "open_url",
        description: "Open a URL or deep link on the device (android.intent.action.VIEW).",
        properties: ["serial": serialProp, "url": str("URL or deep link")],
        required: ["url"]
    ) { args in
        let url = try args.requireString("url")
        let serial = try resolveSerial(args.string("serial"))
        let out = try shell(serial, "am start -a android.intent.action.VIEW -d \(q(url))")
        if out.contains("Error") { throw ToolError(trimmed(out)) }
        return text("Opened \(url)")
    },

    Tool(
        name: "logcat",
        description: "Read recent logcat output.",
        properties: [
            "serial": serialProp,
            "lines": int("Number of recent lines to read (default 200)"),
            "package": str("Only logs from this app's running process"),
            "priority": ["type": "string", "enum": ["V", "D", "I", "W", "E", "F"], "description": "Minimum priority (default V)"],
            "filter": str("Keep only lines containing this text (case-insensitive)"),
            "clear": bool("Clear the log buffer instead of reading it"),
        ]
    ) { args in
        let serial = try resolveSerial(args.string("serial"))
        if args.bool("clear") {
            try adb(["-s", serial, "logcat", "-c"])
            return text("Log buffer cleared.")
        }
        var adbArgs = ["-s", serial, "logcat", "-d", "-t", String(args.int("lines") ?? 200)]
        if let package = args.string("package") {
            let pids = (try? shell(serial, "pidof \(q(package))")) ?? ""
            guard let pid = pids.split(whereSeparator: \.isWhitespace).first else {
                throw ToolError("\(package) is not running.")
            }
            adbArgs.append("--pid=\(pid)")
        }
        if let priority = args.string("priority") {
            guard ["V", "D", "I", "W", "E", "F"].contains(priority) else {
                throw ToolError("Invalid priority: \(priority)")
            }
            adbArgs.append("*:\(priority)")
        }
        var out = try adb(adbArgs).text
        if let filter = args.string("filter"), !filter.isEmpty {
            out = out.split(whereSeparator: \.isNewline)
                .filter { $0.localizedCaseInsensitiveContains(filter) }
                .joined(separator: "\n")
        }
        return text(trimmed(out))
    },

    Tool(
        name: "shell",
        description: "Run an arbitrary `adb shell` command on the device and return its output.",
        properties: [
            "serial": serialProp,
            "command": str("Command line to run on the device"),
            "timeout_sec": int("Default 30"),
        ],
        required: ["command"]
    ) { args in
        let command = try args.requireString("command")
        let serial = try resolveSerial(args.string("serial"))
        let out = try shell(serial, command, timeout: TimeInterval(args.int("timeout_sec") ?? 30))
        return text(out.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
    },
]
