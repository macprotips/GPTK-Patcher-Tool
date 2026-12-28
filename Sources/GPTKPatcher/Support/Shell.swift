import Foundation

struct CommandResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

enum Shell {
    /// Runs a program and waits for it. Its output goes to files, since a pipe can fill up or be
    /// held open by a child process.
    @discardableResult
    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                    token: CancellationToken? = nil, timeout: TimeInterval = 900) throws -> CommandResult {
        try token?.checkpoint()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        // Apps opened from Finder have no locale, and ps and lsof then garble accented paths.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
            .merging(environment ?? [:]) { $1 }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("GPTKPatcher-command-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        guard fm.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              fm.createFile(atPath: stderr.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PatchError.io("Could not create command output files. Check free disk space.")
        }
        let out = try FileHandle(forWritingTo: stdout)
        let err = try FileHandle(forWritingTo: stderr)
        defer { try? out.close(); try? err.close() }
        process.standardOutput = out
        process.standardError = err
        try process.run()
        token?.track(process)
        defer { token?.track(nil) }
        if token?.isCancelled == true { CancellationToken.stop(process) }
        let timedOut = TimeoutState()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            if process.isRunning {
                timedOut.expire()
                CancellationToken.stop(process)
            }
        }
        timer.resume()
        defer { timer.cancel() }

        process.waitUntilExit()
        if timedOut.expired { throw PatchError.io("\(URL(fileURLWithPath: executable).lastPathComponent) took too long and was stopped. Try again after checking the disk and available space.") }
        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: try Data(contentsOf: stdout), as: UTF8.self),
            stderr: String(decoding: try Data(contentsOf: stderr), as: UTF8.self)
        )
    }

    /// Like `run`, but throws when the program fails.
    @discardableResult
    static func check(_ executable: String, _ arguments: [String], token: CancellationToken? = nil,
                      timeout: TimeInterval = 900) throws -> CommandResult {
        let result = try run(executable, arguments, token: token, timeout: timeout)
        try token?.checkpoint()
        guard result.status == 0 else {
            throw PatchError.command("\(executable) \(arguments.joined(separator: " "))", result)
        }
        return result
    }
}

private final class TimeoutState: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var expired: Bool { lock.withLock { value } }
    func expire() { lock.withLock { value = true } }
}
