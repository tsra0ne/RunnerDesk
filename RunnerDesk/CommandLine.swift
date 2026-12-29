import Foundation

struct CommandResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var output: String { String(decoding: stdout, as: UTF8.self) }
    var diagnostic: String { String(decoding: stderr, as: UTF8.self) }
}

enum Commands {
    static let toolPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static var environment: [String: String] {
        var values = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE"].contains($0.key)
        }
        values["PATH"] = toolPath
        return values
    }

    static func run(
        _ executable: URL,
        _ arguments: [String],
        in directory: URL? = nil,
        environment: [String: String] = Commands.environment,
        timeout: TimeInterval = 25,
        capture: Bool = true
    ) async throws -> CommandResult {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = capture ? output : FileHandle.nullDevice
        process.standardError = capture ? errors : FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw RunnerError("Could not start \(executable.lastPathComponent). Check that it is installed and executable.")
        }

        let deadline = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }

        async let stdout = Task.detached { capture ? output.fileHandleForReading.readDataToEndOfFile() : Data() }.value
        async let stderr = Task.detached { capture ? errors.fileHandleForReading.readDataToEndOfFile() : Data() }.value
        let status = await Task.detached {
            process.waitUntilExit()
            return process.terminationStatus
        }.value
        guard process.terminationReason == .exit else {
            // A script's children can still be closing their file descriptors after a signal.
            throw RunnerError("\(executable.lastPathComponent) was interrupted or timed out. Try again.")
        }
        return await CommandResult(status: status, stdout: stdout, stderr: stderr)
    }
}
