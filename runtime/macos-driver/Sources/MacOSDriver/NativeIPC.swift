import Darwin
import Foundation

enum NativeIPCError: Error, Equatable {
    case invalidDirectory, invalidSocket, socketPathTooLong, addressInUse
    case timeout, eof, malformedFrame, oversizedFrame, wrongVersion, wrongRequestID
    case peerDenied, handshakeMismatch, io(String), invalidRequest
}

struct NativeIPCIdentity: Codable, Equatable, Sendable {
    let instanceID: String
    let processID: Int32
    let processStartIdentity: String

    init(instanceID: String, processID: Int32 = getpid(), processStartIdentity: String) throws {
        guard !instanceID.isEmpty, instanceID.utf8.count <= 128,
              !processStartIdentity.isEmpty, processStartIdentity.utf8.count <= 128 else {
            throw NativeIPCError.handshakeMismatch
        }
        self.instanceID = instanceID
        self.processID = processID
        self.processStartIdentity = processStartIdentity
    }
}

enum NativeIPCChannel: String, Codable, Sendable { case work, control }

struct NativeIPCRequest: Codable, Sendable {
    let protocolVersion: Int
    let instanceID: String
    let requestID: String
    let channel: NativeIPCChannel
    let payload: Data
}

struct NativeIPCReply: Codable, Sendable {
    let protocolVersion: Int
    let instanceID: String
    let requestID: String
    let payload: Data
}

/// Bounded, deadline-driven framing shared by the two independently used lanes.
enum NativeIPC {
    static let protocolVersion = 1
    static let maximumFrameSize = 1_048_576
    static let maximumResponseFrameSize = 4_194_304
    static let defaultTimeout: TimeInterval = 2

    static func validateDirectory(_ url: URL, owner: uid_t = getuid()) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == owner, st.st_mode & 0o777 == 0o700 else { throw NativeIPCError.invalidDirectory }
    }

    static func socketPath(_ url: URL) throws -> String {
        let path = url.path
        guard path.utf8.count + 1 < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw NativeIPCError.socketPathTooLong }
        return path
    }

    static func validateSocket(_ url: URL, owner: uid_t = getuid()) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK,
              st.st_uid == owner, st.st_mode & 0o777 == 0o600 else { throw NativeIPCError.invalidSocket }
    }

    static func removeStaleSocket(_ url: URL, owner: uid_t = getuid()) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 { if errno == ENOENT { return }; throw NativeIPCError.invalidSocket }
        guard st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == owner, st.st_mode & 0o777 == 0o600 else { throw NativeIPCError.invalidSocket }
        let probe = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw NativeIPCError.io("socket") }
        let flags = fcntl(probe, F_GETFL, 0)
        guard flags >= 0, fcntl(probe, F_SETFL, flags | O_NONBLOCK) == 0 else { Darwin.close(probe); throw NativeIPCError.io("nonblocking probe") }
        var address: sockaddr_un
        do { address = try makeAddress(for: url.path) } catch { Darwin.close(probe); throw error }
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if connected == 0 { Darwin.close(probe); throw NativeIPCError.addressInUse }
        var connectError = errno
        if connectError == EINPROGRESS {
            do { try wait(probe, events: Int16(POLLOUT), until: deadline(0.1)) }
            catch { Darwin.close(probe); throw NativeIPCError.addressInUse }
            var socketError: Int32 = 0; var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(probe, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else { Darwin.close(probe); throw NativeIPCError.io("socket probe") }
            connectError = socketError
            if connectError == 0 { Darwin.close(probe); throw NativeIPCError.addressInUse }
        }
        Darwin.close(probe)
        guard connectError == ECONNREFUSED || connectError == ENOENT else { throw NativeIPCError.io("socket probe") }
        var current = stat()
        guard lstat(url.path, &current) == 0, current.st_dev == st.st_dev, current.st_ino == st.st_ino,
              current.st_mode & S_IFMT == S_IFSOCK, current.st_uid == owner, current.st_mode & 0o777 == 0o600 else { throw NativeIPCError.addressInUse }
        guard unlink(url.path) == 0 else { throw NativeIPCError.io("unlink") }
    }

    static func listen(path: String, directory: URL, backlog: Int32 = 8) throws -> Int32 {
        try validateDirectory(directory)
        let url = URL(fileURLWithPath: path)
        _ = try socketPath(url)
        guard url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else { throw NativeIPCError.invalidSocket }
        let lockFD = open(directory.path, O_RDONLY)
        guard lockFD >= 0 else { throw NativeIPCError.invalidDirectory }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(lockFD); throw NativeIPCError.addressInUse }
        defer { _ = flock(lockFD, LOCK_UN); Darwin.close(lockFD) }
        var st = stat()
        if lstat(path, &st) == 0 { try removeStaleSocket(url) }
        else if errno != ENOENT { throw NativeIPCError.invalidSocket }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NativeIPCError.io("socket") }
        var address = try makeAddress(for: path)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard result == 0 else { Darwin.close(fd); throw errno == EADDRINUSE ? NativeIPCError.addressInUse : NativeIPCError.io("bind") }
        guard chmod(path, mode_t(0o600)) == 0, Darwin.listen(fd, backlog) == 0 else { Darwin.close(fd); _ = unlink(path); throw NativeIPCError.io("listen") }
        let listenerFlags = fcntl(fd, F_GETFL, 0)
        guard listenerFlags >= 0, fcntl(fd, F_SETFL, listenerFlags | O_NONBLOCK) == 0 else { Darwin.close(fd); _ = unlink(path); throw NativeIPCError.io("nonblocking listener") }
        do { try validateSocket(url) } catch { Darwin.close(fd); _ = unlink(path); throw error }
        return fd
    }

    static func connect(path: String, timeout: TimeInterval = defaultTimeout, expectedPeer: uid_t = getuid()) throws -> Int32 {
        let url = URL(fileURLWithPath: path)
        try validateDirectory(url.deletingLastPathComponent())
        try validateSocket(url)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NativeIPCError.io("socket") }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { Darwin.close(fd); throw NativeIPCError.io("nonblocking connect") }
        var address: sockaddr_un
        do { address = try makeAddress(for: path) } catch { Darwin.close(fd); throw error }
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        if result != 0 && errno != EINPROGRESS { Darwin.close(fd); throw NativeIPCError.io("connect") }
        do { try wait(fd, events: Int16(POLLOUT), until: deadline(timeout)); var error: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size); guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len) == 0, error == 0 else { throw NativeIPCError.io("connect") }
            var uid: uid_t = 0; var gid: gid_t = 0; guard getpeereid(fd, &uid, &gid) == 0, uid == expectedPeer else { throw NativeIPCError.peerDenied }
            var noSignal: Int32 = 1; _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            return fd
        } catch { Darwin.close(fd); throw error }
    }

    static func accept(_ listener: Int32, timeout: TimeInterval = defaultTimeout, expectedPeer: uid_t = getuid()) throws -> Int32 {
        try wait(listener, events: Int16(POLLIN), until: deadline(timeout))
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { throw NativeIPCError.io("accept") }
        var uid: uid_t = 0; var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == expectedPeer else { Darwin.close(fd); throw NativeIPCError.peerDenied }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { Darwin.close(fd); throw NativeIPCError.io("nonblocking accepted socket") }
        var noSignal: Int32 = 1; _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func exchange(_ fd: Int32, request: NativeIPCRequest, identity: NativeIPCIdentity, timeout: TimeInterval = defaultTimeout) throws -> NativeIPCReply {
        guard request.protocolVersion == protocolVersion, request.instanceID == identity.instanceID,
              !request.requestID.isEmpty, request.requestID.utf8.count <= 128 else { throw NativeIPCError.invalidRequest }
        try setNonBlocking(fd)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(request)
        guard body.count <= maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        var frame = Data(); var size = UInt32(body.count).bigEndian
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }; frame.append(body)
        let deadline = try deadline(timeout)
        suppressBrokenPipe(fd)
        try writeAll(fd, data: frame, until: deadline)
        let header = try readExactly(fd, count: 4, until: deadline)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0 else { throw NativeIPCError.malformedFrame }
        guard length <= maximumResponseFrameSize else { throw NativeIPCError.oversizedFrame }
        let bytes = try readExactly(fd, count: Int(length), until: deadline)
        let reply: NativeIPCReply
        do { reply = try JSONDecoder().decode(NativeIPCReply.self, from: bytes) } catch { throw NativeIPCError.malformedFrame }
        guard reply.protocolVersion == protocolVersion else { throw NativeIPCError.wrongVersion }
        guard reply.instanceID == identity.instanceID else { throw NativeIPCError.handshakeMismatch }
        guard reply.requestID == request.requestID else { throw NativeIPCError.wrongRequestID }
        return reply
    }

    static func send(_ fd: Int32, value: NativeIPCReply, timeout: TimeInterval = defaultTimeout) throws {
        try setNonBlocking(fd)
        let data = try JSONEncoder().encode(value); guard data.count <= maximumResponseFrameSize else { throw NativeIPCError.oversizedFrame }
        var frame = Data(); var length = UInt32(data.count).bigEndian; withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }; frame.append(data)
        suppressBrokenPipe(fd)
        try writeAll(fd, data: frame, until: deadline(timeout))
    }

    static func receiveRequest(_ fd: Int32, identity: NativeIPCIdentity, timeout: TimeInterval = defaultTimeout, expectedPeer: uid_t = getuid()) throws -> NativeIPCRequest {
        var uid: uid_t = 0; var gid: gid_t = 0; guard getpeereid(fd, &uid, &gid) == 0, uid == expectedPeer else { throw NativeIPCError.peerDenied }
        try setNonBlocking(fd)
        let deadline = try deadline(timeout); let header = try readExactly(fd, count: 4, until: deadline)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }; guard length > 0 else { throw NativeIPCError.malformedFrame }; guard length <= maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        let data = try readExactly(fd, count: Int(length), until: deadline)
        let request: NativeIPCRequest; do { request = try JSONDecoder().decode(NativeIPCRequest.self, from: data) } catch { throw NativeIPCError.malformedFrame }
        guard request.protocolVersion == protocolVersion else { throw NativeIPCError.wrongVersion }
        guard !request.requestID.isEmpty, request.requestID.utf8.count <= 128,
              request.instanceID == identity.instanceID else { throw NativeIPCError.handshakeMismatch }
        return request
    }

    private static func makeAddress(for path: String) throws -> sockaddr_un {
        guard path.utf8.count + 1 < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw NativeIPCError.socketPathTooLong }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { ptr in _ = path.withCString { strlcpy(UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self), $0, capacity) } }
        return address
    }

    static func deadline(_ timeout: TimeInterval) throws -> UInt64 {
        let span = timeout * 1_000_000_000
        guard timeout.isFinite, timeout > 0, span.isFinite, span >= 1, span < Double(UInt64.max) else { throw NativeIPCError.timeout }
        let (value, overflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(UInt64(span.rounded(.up)))
        guard !overflow else { throw NativeIPCError.timeout }
        return value
    }

    private static func suppressBrokenPipe(_ fd: Int32) {
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func setNonBlocking(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw NativeIPCError.io("nonblocking I/O") }
    }

    private static func wait(_ fd: Int32, events: Int16, until deadline: UInt64) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline > now else { throw NativeIPCError.timeout }
            let remaining = deadline - now
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let wholeMilliseconds = remaining / 1_000_000
            let roundedMilliseconds = wholeMilliseconds + (remaining % 1_000_000 == 0 ? 0 : 1)
            let ms = max(1, Int32(min(roundedMilliseconds, 1000)))
            let result = Darwin.poll(&pfd, 1, ms)
            if result < 0 && errno == EINTR { continue }
            if result == 0 { continue }
            guard result > 0 else { throw NativeIPCError.io("poll") }
            if pfd.revents & Int16(POLLERR | POLLNVAL) != 0 { throw NativeIPCError.io("socket") }
            return
        }
    }

    static func writeAll(_ fd: Int32, data: Data, until deadline: UInt64) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try wait(fd, events: Int16(POLLOUT), until: deadline)
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                guard n > 0 else { throw NativeIPCError.io("write") }; offset += n
            }
        }
    }

    static func readExactly(_ fd: Int32, count: Int, until deadline: UInt64) throws -> Data {
        var data = Data(); data.reserveCapacity(count)
        while data.count < count {
            try wait(fd, events: Int16(POLLIN), until: deadline)
            var buffer = [UInt8](repeating: 0, count: count - data.count)
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard n > 0 else { throw NativeIPCError.eof }
            data.append(contentsOf: buffer.prefix(n))
        }
        return data
    }
}
