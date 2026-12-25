import Foundation

/// Cancels a running job, along with the program it is waiting for.
final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var current: Process?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let current { Self.stop(current) }
        }
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func track(_ process: Process?) {
        lock.withLock { current = process }
    }

    func checkpoint() throws {
        if isCancelled { throw CancellationError() }
    }
}

/// Makes Control-C cancel a command line patch the way the Cancel button does.
final class SignalCancellation {
    private var sources: [DispatchSourceSignal] = []
    init(token: CancellationToken) {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { token.cancel() }
            source.resume()
            sources.append(source)
        }
    }
    func stop() { for source in sources { source.cancel() }; sources = [] }
}
