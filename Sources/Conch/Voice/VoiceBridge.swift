import Foundation

/// Claude Code starts its tool server as a program and talks to it over stdin and stdout. That program is Conch again
/// (`Conch voice-tools <socket>`), which only passes lines between Claude and the running app, where the tools are.
enum VoiceBridge {
    static let command = "voice-tools"
    private static let keyVariable = "CONCH_VOICE_KEY"

    /// Called before the app starts. Returns for any other command line.
    static func runCommandLine() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == command else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, withAddress(arguments[2], { connect(fd, $0, $1) }) == 0 else { exit(1) }
        _ = writeAll(fd, Data((ProcessInfo.processInfo.environment[keyVariable] ?? "").utf8) + Data([10]))
        Thread.detachNewThread {
            pump(from: fd, to: STDOUT_FILENO)
            exit(0)
        }
        pump(from: STDIN_FILENO, to: fd)
        exit(0)
    }

    private static func pump(from source: Int32, to target: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0, writeAll(target, Data(buffer[0..<count])) else { return }
        }
    }

    fileprivate static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    fileprivate static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// The app's end. Takes one connection, from a program of the same user that knows the key, then closes the door:
    /// whatever is on the other side can move the mouse.
    final class Server: @unchecked Sendable {
        let path: String
        private let key = UUID().uuidString
        private let listener: Int32
        private let lock = NSLock()
        private var connection: Int32 = -1
        private var isClosed = false
        private let onRequest: @Sendable ([String: Any]) async -> [String: Any]?

        /// What Claude Code's `--mcp-config` needs to start the other end.
        var configuration: String {
            let server: [String: Any] = ["command": Bundle.main.executablePath ?? CommandLine.arguments[0],
                                         "args": [VoiceBridge.command, path], "env": [VoiceBridge.keyVariable: key]]
            let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": ["mac": server]])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }

        init?(onRequest: @escaping @Sendable ([String: Any]) async -> [String: Any]?) {
            self.onRequest = onRequest
            // The per-user temporary folder is closed to other users, and short enough for a socket path.
            path = (NSTemporaryDirectory() as NSString).appendingPathComponent("conch-voice-\(UUID().uuidString.prefix(8)).sock")
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            guard listener >= 0 else { return nil }
            _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
            guard VoiceBridge.withAddress(path, { bind(listener, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(listener, 1) == 0 else {
                Darwin.close(listener)
                return nil
            }
            Thread.detachNewThread { [self] in serve() }
        }

        private func serve() {
            while true {
                let fd = accept(listener, nil, nil)
                if fd < 0 {
                    if errno == EINTR { continue }
                    return
                }
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                var noSignal: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
                var uid: uid_t = 0
                var gid: gid_t = 0
                var reader = LineReader(fd: fd)
                guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(), reader.next() == Data(key.utf8) else {
                    Darwin.close(fd)
                    continue
                }
                lock.lock()
                connection = fd
                let closed = isClosed
                lock.unlock()
                unlink(path)
                if !closed { answer(&reader, fd) }
                Darwin.close(fd)
                return
            }
        }

        private func answer(_ reader: inout LineReader, _ fd: Int32) {
            let output = NSLock()
            while let line = reader.next() {
                guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                let box = Request(request)
                Task { [onRequest] in
                    guard let reply = await onRequest(box.value),
                          let data = try? JSONSerialization.data(withJSONObject: reply) else { return }
                    output.withLock { _ = VoiceBridge.writeAll(fd, data + Data([10])) }
                }
            }
        }

        func close() {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed else { return }
            isClosed = true
            unlink(path)
            shutdown(connection, SHUT_RDWR)
            Darwin.close(listener)
        }
    }

    private struct Request: @unchecked Sendable {
        let value: [String: Any]
        init(_ value: [String: Any]) { self.value = value }
    }

    private struct LineReader {
        let fd: Int32
        var pending = Data()

        init(fd: Int32) { self.fd = fd }

        mutating func next() -> Data? {
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                if let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    return line
                }
                let count = read(fd, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0, pending.count < 8_000_000 else { return nil }
                pending.append(contentsOf: buffer[0..<count])
            }
        }
    }

    /// The part of the Model Context Protocol a tool server needs. nil for notifications, which get no answer.
    @MainActor
    static func reply(to request: [String: Any], tools: VoiceTools) async -> [String: Any]? {
        guard let id = request["id"], let method = request["method"] as? String else { return nil }
        let parameters = request["params"] as? [String: Any] ?? [:]
        var result: [String: Any] = [:]
        switch method {
        case "initialize":
            result = ["protocolVersion": parameters["protocolVersion"] as? String ?? "2025-06-18",
                      "capabilities": ["tools": [String: Any]()],
                      "serverInfo": ["name": ConchInfo.appName, "version": ConchInfo.version]]
        case "ping":
            break
        case "tools/list":
            result = ["tools": VoiceTools.definitions]
        case "tools/call":
            let reply = await tools.call(parameters["name"] as? String ?? "", parameters["arguments"] as? [String: Any] ?? [:])
            var content: [[String: Any]] = [["type": "text", "text": reply.text]]
            if let jpeg = reply.jpeg {
                content.append(["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"])
            }
            result = ["content": content, "isError": reply.isError]
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method \(method)"]]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}
