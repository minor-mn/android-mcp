import Foundation

struct ToolError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

struct RunResult {
    let stdout: Data
    var text: String { String(decoding: stdout, as: UTF8.self) }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Run a command to completion and return its stdout. Throws on non-zero exit or timeout.
@discardableResult
func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> RunResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    // Never let a child read the MCP channel on our stdin.
    process.standardInput = FileHandle.nullDevice
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    try process.run()

    let outData = Box(Data())
    let errData = Box(Data())
    let readers = DispatchGroup()
    DispatchQueue.global().async(group: readers) {
        outData.value = outPipe.fileHandleForReading.readDataToEndOfFile()
    }
    DispatchQueue.global().async(group: readers) {
        errData.value = errPipe.fileHandleForReading.readDataToEndOfFile()
    }

    let timedOut = Box(false)
    let killer = DispatchWorkItem {
        if process.isRunning {
            timedOut.value = true
            process.terminate()
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    process.waitUntilExit()
    killer.cancel()
    // A grandchild holding the pipe open must not hang us forever.
    _ = readers.wait(timeout: .now() + 5)

    if timedOut.value {
        throw ToolError("Timed out after \(Int(timeout))s: \(([executable] + arguments).joined(separator: " "))")
    }
    let result = RunResult(stdout: outData.value)
    if process.terminationStatus != 0 {
        let stderr = String(decoding: errData.value, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        throw ToolError(!stderr.isEmpty ? stderr : !stdout.isEmpty ? stdout : "Exited with status \(process.terminationStatus)")
    }
    return result
}

/// Start a long-lived process in its own session so it outlives this server.
func spawnDetached(_ executable: String, _ arguments: [String]) throws {
    var fileActions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

    let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }

    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable, &fileActions, &attributes, argv, environ)
    guard rc == 0 else {
        throw ToolError("Failed to start \(executable): \(String(cString: strerror(rc)))")
    }
}
