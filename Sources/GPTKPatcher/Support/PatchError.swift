import Foundation

enum PatchError: LocalizedError {
    case firstLaunchRequired
    case notCrossOver(String)
    case unsupportedLayout(String)
    case notGPTK(String)
    case destinationExists(String)
    case command(String, CommandResult)
    case io(String)
    /// Services a bottle left behind, which won't close by themselves.
    case leftoverServices(app: String)
    /// CrossOver, or something it started, is still running.
    case stillRunning(String)

    var errorDescription: String? {
        switch self {
        case .firstLaunchRequired:
            return "Launch CrossOver once and finish its setup, then quit CrossOver and its games before patching."
        case .notCrossOver(let why): return "That isn't a CrossOver app: \(why)"
        case .unsupportedLayout(let why): return "Unsupported CrossOver layout: \(why)"
        case .notGPTK(let why): return "That doesn't look like a Game Porting Toolkit disk image: \(why)"
        case .destinationExists(let path): return "\(path) already exists."
        case .command(let cmd, let result):
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "`\(cmd)` exited with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")"
        case .io(let why), .stillRunning(let why): return why
        case .leftoverServices(let app):
            return "Background services from a \(app) bottle are still running, though nothing is open. They don't close by themselves. Quit them to continue."
        }
    }
}
