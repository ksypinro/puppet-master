import Darwin
import Foundation

/// The supervisor retains action ownership when its client disappears. This monitor only asks
/// the coordinator to stop future units; the normal immutable report/cleanup path still settles.
/// It owns neither the socket nor target processes. Stop synchronizes before the owner closes fd.
final class NativeClientDisconnectMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var stopped = false
    private let fd: Int32
    private let onDisconnect: @Sendable () -> Void

    init(fd: Int32, onDisconnect: @escaping @Sendable () -> Void) {
        self.fd = fd; self.onDisconnect = onDisconnect
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInitiated))
        self.source = source
        source.setEventHandler { [weak self] in self?.check() }
        source.resume()
    }
    private func check() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        var byte: UInt8 = 0
        let count = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        let lost = count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR)
        // No further bytes are part of a one-request connection. Unexpected bytes are left
        // unread and treated as interruption, preventing a readable-socket busy loop.
        guard lost || count > 0 else { lock.unlock(); return }
        stopped = true; source?.cancel(); source = nil
        lock.unlock()
        onDisconnect()
    }
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true; source?.cancel(); source = nil
    }
    deinit { stop() }
}
