import Darwin
import Foundation

enum BrowserClient {
    static var workerURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("browser/worker.mjs")
    }

    static var socketURL: URL { RuntimePaths.stateDirectory.appendingPathComponent("browser.sock") }

    static func request(_ request: DriverRequest, payloadOverride: [String: Any]? = nil) throws -> Any {
        let socket = socketURL.path
        guard socket.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw DriverError(code: "BROWSER_SOCKET_PATH_TOO_LONG", message: "The runtime state path is too long for a local browser socket.")
        }
        let payload = payloadOverride ?? request.payload
        var response = try exchange(path: socket, body: body(request, payload: payload))
        if response == nil {
            let lockPath = RuntimePaths.stateDirectory.appendingPathComponent("browser.worker.lock").path
            let lock = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard lock >= 0 else { throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "Could not open the private browser worker lock.") }
            defer { _ = flock(lock, LOCK_UN); Darwin.close(lock) }
            var lockInfo = stat()
            guard fstat(lock, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG, lockInfo.st_uid == getuid(), lockInfo.st_mode & 0o077 == 0,
                  flock(lock, LOCK_EX) == 0 else { throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "Could not acquire the private browser worker lock.") }
            response = try exchange(path: socket, body: body(request, payload: payload))
            if response == nil { try startWorker(socket: socket) }
            let deadline = Date().addingTimeInterval(3)
            while response == nil && Date() < deadline {
                if let result = try exchange(path: socket, body: body(request, payload: payload)) { response = result; break }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        guard let response else { throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "The browser worker did not create its private socket.") }
        guard response["request_id"] as? String == request.requestID else { throw DriverError(code: "BROWSER_WORKER_IO", message: "Browser response correlation does not match the request.") }
        guard response["ok"] as? Bool == true, let result = response["result"] else {
            let error = response["error"] as? [String: Any]
            throw DriverError(code: error?["code"] as? String ?? "BROWSER_WORKER_ERROR", message: error?["message"] as? String ?? "Browser worker rejected the request.",
                dispatch: error?["dispatch"] as? String)
        }
        return result
    }

    private static func body(_ request: DriverRequest, payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["request_id": request.requestID, "operation": request.operation, "payload": payload], options: [.sortedKeys])
    }

    private static func startWorker(socket: String) throws {
        let state = RuntimePaths.stateDirectory
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(state.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "Browser worker state directory must be private and owned by the current user.")
        }
        guard FileManager.default.fileExists(atPath: workerURL.path) else {
            throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "The pinned browser worker is not installed beside the runtime.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", workerURL.path, "--socket", socket]
        process.standardInput = FileHandle.nullDevice
        let log = state.appendingPathComponent("browser-worker.log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }

    private static func exchange(path: String, body: Data) throws -> [String: Any]? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DriverError(code: "BROWSER_WORKER_UNAVAILABLE", message: "Could not create browser worker socket.") }
        defer { Darwin.close(fd) }
        var readTimeout = timeval(tv_sec: 40, tv_usec: 0) // Starting Chrome and opening its first page.
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let sunPathSize = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            _ = path.withCString { source in strlcpy(UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: CChar.self), source, sunPathSize) }
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return nil }
        var peerUID: uid_t = 0; var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == getuid() else { throw DriverError(code: "BROWSER_PEER_DENIED", message: "Browser worker socket is not owned by the current user.") }
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var message = body
        message.append(0x0A)
        try message.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count-offset)
                if wrote < 0 && errno == EINTR { continue }
                guard wrote > 0 else { throw DriverError(code: "BROWSER_WORKER_IO", message: "Could not write the browser request.") }
                offset += wrote
            }
        }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while data.count <= 1_048_576 {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            // One reply per connection, ended by a newline.
            if let end = chunk[..<count].firstIndex(of: 0x0A) { data.append(contentsOf: chunk[..<end]); break }
            data.append(contentsOf: chunk[..<count])
        }
        guard !data.isEmpty, data.count <= 1_048_576 else { throw DriverError(code: "BROWSER_WORKER_IO", message: "Browser worker returned no bounded response.") }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DriverError(code: "BROWSER_WORKER_IO", message: "Browser worker response was malformed.") }
        return object
    }
}
