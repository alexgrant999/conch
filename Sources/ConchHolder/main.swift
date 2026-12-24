import Darwin
import Foundation

// Keeps a Conch session's program running when Conch quits, so it can reconnect on the next launch.
//
//   ConchHolder attach --socket <path> --pidfile <path> -- <executable> [args...]
//     What Conch runs in each pane. Connects to the holder listening on <path>, starting one that runs the command
//     when none is listening, then relays bytes both ways. Exits with the program's exit code when it ends, or when
//     Conch closes the pane or quits (the holder and its program keep running).
//   ConchHolder serve --socket <path> --pidfile <path> --rows <n> --cols <n> -- <executable> [args...]
//     The holder. Started by attach in its own session, never by hand. Runs the command on a pty, keeps the last
//     MiB of output to replay to the next pane that attaches, and exits when the program does.
//
// Frames on the socket: one kind byte, a 4-byte big-endian length, the payload.
//   Pane to holder: A attach (rows, cols as 2 bytes each), D input, W resize (rows, cols), T end the program.
//   Holder to pane: D output, R replay finished, X exited (4-byte exit code).

enum Kind {
    static let attach: UInt8 = 0x41  // A
    static let data: UInt8 = 0x44  // D
    static let resize: UInt8 = 0x57  // W
    static let terminate: UInt8 = 0x54  // T
    static let replayDone: UInt8 = 0x52  // R
    static let exited: UInt8 = 0x58  // X
}

let maxFrame = 16 << 20
let replayLimit = 1 << 20
let chunk = 64 << 10

// MARK: - I/O helpers

func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
    guard var base = bytes.baseAddress else { return true }
    var left = bytes.count
    while left > 0 {
        let n = write(fd, base, left)
        if n > 0 {
            base += n
            left -= n
        } else if n < 0 && errno == EINTR {
            continue
        } else if n < 0 && errno == EAGAIN {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            _ = poll(&p, 1, 1000)
        } else {
            return false
        }
    }
    return true
}

func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { writeAll(fd, $0) }
}

@discardableResult
func sendFrame(_ fd: Int32, _ kind: UInt8, _ payload: [UInt8] = []) -> Bool {
    let n = UInt32(payload.count)
    let header: [UInt8] = [kind, UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)]
    return writeAll(fd, header + payload)
}

func sizePayload(rows: UInt16, cols: UInt16) -> [UInt8] {
    [UInt8(rows >> 8), UInt8(rows & 0xff), UInt8(cols >> 8), UInt8(cols & 0xff)]
}

func readSize(_ payload: [UInt8]) -> (rows: UInt16, cols: UInt16)? {
    guard payload.count == 4 else { return nil }
    return (UInt16(payload[0]) << 8 | UInt16(payload[1]), UInt16(payload[2]) << 8 | UInt16(payload[3]))
}

struct FrameReader {
    private var buffer: [UInt8] = []
    private(set) var broken = false

    mutating func feed(_ bytes: ArraySlice<UInt8>) { buffer.append(contentsOf: bytes) }

    mutating func next() -> (kind: UInt8, payload: [UInt8])? {
        guard buffer.count >= 5 else { return nil }
        let length = Int(buffer[1]) << 24 | Int(buffer[2]) << 16 | Int(buffer[3]) << 8 | Int(buffer[4])
        guard length <= maxFrame else {
            broken = true
            return nil
        }
        guard buffer.count >= 5 + length else { return nil }
        let frame = (buffer[0], Array(buffer[5..<(5 + length)]))
        buffer.removeFirst(5 + length)
        return frame
    }
}

/// Reads what is available. nil on end of file or error.
func readSome(_ fd: Int32) -> ArraySlice<UInt8>? {
    var buffer = [UInt8](repeating: 0, count: chunk)
    while true {
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, chunk) }
        if n > 0 { return buffer[0..<n] }
        if n < 0 && errno == EINTR { continue }
        if n < 0 && errno == EAGAIN { return [] }
        return nil
    }
}

func address(_ path: String) -> sockaddr_un? {
    var addr = sockaddr_un()
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        raw.copyBytes(from: bytes)
        raw[bytes.count] = 0
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return addr
}

func connectSocket(_ path: String) -> Int32? {
    guard var addr = address(path) else { return nil }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard ok == 0, sameUser(fd) else {
        close(fd)
        return nil
    }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    return fd
}

func sameUser(_ fd: Int32) -> Bool {
    var uid: uid_t = 0
    var gid: gid_t = 0
    return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
}

func now() -> Double { Date().timeIntervalSince1970 }

// MARK: - Arguments

struct Options {
    var socket = ""
    var pidFile = ""
    var rows: UInt16 = 24
    var cols: UInt16 = 80
    var command: [String] = []
}

func parse(_ args: ArraySlice<String>) -> Options {
    var options = Options()
    var rest = args
    while let flag = rest.first {
        rest = rest.dropFirst()
        if flag == "--" {
            options.command = Array(rest)
            break
        }
        guard let value = rest.first else { break }
        rest = rest.dropFirst()
        switch flag {
        case "--socket": options.socket = value
        case "--pidfile": options.pidFile = value
        case "--rows": options.rows = UInt16(value) ?? 24
        case "--cols": options.cols = UInt16(value) ?? 80
        default: break
        }
    }
    return options
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("conch-holder: " + message + "\n").data(using: .utf8)!)
    exit(127)
}

// MARK: - Attach (runs in the pane)

/// The write end of the SIGWINCH self-pipe. A plain global, so the signal handler touches nothing else.
var winchWrite: Int32 = -1

func attach(_ options: Options) -> Never {
    guard !options.socket.isEmpty, !options.command.isEmpty else { fail("usage: attach --socket <path> --pidfile <path> -- <command>") }
    var size = winsize()
    if ioctl(0, TIOCGWINSZ, &size) != 0 || size.ws_row == 0 {
        size.ws_row = 24
        size.ws_col = 80
    }

    var connection = connectSocket(options.socket)
    if connection == nil {
        unlink(options.socket)
        startHolder(options, rows: size.ws_row, cols: size.ws_col)
        let deadline = now() + 3
        while connection == nil, now() < deadline {
            usleep(10_000)
            connection = connectSocket(options.socket)
        }
    }
    guard let fd = connection else { fail("could not start the session holder") }

    var original = termios()
    let isTerminal = tcgetattr(0, &original) == 0
    if isTerminal {
        var raw = original
        cfmakeraw(&raw)
        tcsetattr(0, TCSANOW, &raw)
    }
    func finish(_ code: Int32) -> Never {
        if isTerminal { tcsetattr(0, TCSANOW, &original) }
        exit(code)
    }

    var winchPipe: [Int32] = [-1, -1]
    pipe(&winchPipe)
    _ = fcntl(winchPipe[0], F_SETFL, O_NONBLOCK)
    winchWrite = winchPipe[1]
    signal(SIGWINCH) { _ in
        var byte: UInt8 = 1
        _ = write(winchWrite, &byte, 1)
    }
    signal(SIGPIPE, SIG_IGN)

    guard sendFrame(fd, Kind.attach, sizePayload(rows: size.ws_row, cols: size.ws_col)) else { finish(1) }

    // Replayed output can hold queries (cursor position, device attributes) that the terminal answers as if typed.
    // Those answers must not reach the program, so input is dropped until shortly after the replay.
    var acceptInputAfter = Double.infinity
    var reader = FrameReader()
    var fds = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0),
               pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
               pollfd(fd: winchPipe[0], events: Int16(POLLIN), revents: 0)]
    while true {
        let ready = poll(&fds, nfds_t(fds.count), -1)
        if ready < 0 {
            if errno == EINTR { continue }
            finish(1)
        }
        if fds[2].revents != 0 {
            _ = readSome(winchPipe[0])
            var next = winsize()
            if ioctl(0, TIOCGWINSZ, &next) == 0, next.ws_row > 0 {
                sendFrame(fd, Kind.resize, sizePayload(rows: next.ws_row, cols: next.ws_col))
            }
        }
        if fds[0].revents != 0 {
            // End of input means Conch closed the pane or quit. The holder keeps the program running.
            guard let input = readSome(0) else { finish(0) }
            if !input.isEmpty, now() >= acceptInputAfter, !sendFrame(fd, Kind.data, Array(input)) { finish(1) }
        }
        if fds[1].revents != 0 {
            guard let bytes = readSome(fd) else { finish(1) }
            reader.feed(bytes)
            while let frame = reader.next() {
                switch frame.kind {
                case Kind.data:
                    if !writeAll(1, frame.payload) { finish(0) }
                case Kind.replayDone:
                    acceptInputAfter = now() + 0.4
                case Kind.exited:
                    let code = frame.payload.count == 4
                        ? Int32(bitPattern: UInt32(frame.payload[0]) << 24 | UInt32(frame.payload[1]) << 16
                            | UInt32(frame.payload[2]) << 8 | UInt32(frame.payload[3]))
                        : 1
                    finish(code)
                default:
                    break
                }
            }
            if reader.broken { finish(1) }
        }
    }
}

/// Starts `serve` in its own session with no inherited descriptors, so it outlives the pane and Conch.
func startHolder(_ options: Options, rows: UInt16, cols: UInt16) {
    guard let me = Bundle.main.executablePath else { fail("cannot find its own path") }
    let args = ["ConchHolder", "serve", "--socket", options.socket, "--pidfile", options.pidFile,
                "--rows", String(rows), "--cols", String(cols), "--"] + options.command
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    for fd: Int32 in [0, 1, 2] {
        posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0)
    }
    var cArgs = args.map { strdup($0) } + [nil]
    var pid: pid_t = 0
    let result = posix_spawn(&pid, me, &actions, &attributes, &cArgs, environ)
    cArgs.forEach { free($0) }
    posix_spawn_file_actions_destroy(&actions)
    posix_spawnattr_destroy(&attributes)
    if result != 0 { fail("could not spawn the holder: \(String(cString: strerror(result)))") }
    // The holder is our child until we exit, so reap it if it dies early.
    DispatchQueue.global().async {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
    }
}

// MARK: - Serve (the holder)

func serve(_ options: Options) -> Never {
    guard !options.socket.isEmpty, !options.command.isEmpty else { exit(2) }
    signal(SIGPIPE, SIG_IGN)
    signal(SIGHUP, SIG_IGN)

    guard var addr = address(options.socket) else { exit(2) }
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { exit(2) }
    let bound = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0, listen(listener, 8) == 0 else { exit(2) }
    chmod(options.socket, 0o600)
    _ = fcntl(listener, F_SETFD, FD_CLOEXEC)

    // Everything the child needs is built before fork: only exec runs in the child.
    var size = winsize(ws_row: options.rows, ws_col: options.cols, ws_xpixel: 0, ws_ypixel: 0)
    let executable = strdup(options.command[0])
    var argv = options.command.map { strdup($0) } + [nil]
    var master: Int32 = -1
    let child = forkpty(&master, nil, nil, &size)
    if child == 0 {
        execv(executable, &argv)
        execvp(executable, &argv)
        _exit(127)
    }
    guard child > 0 else {
        unlink(options.socket)
        exit(2)
    }
    _ = fcntl(master, F_SETFL, O_NONBLOCK)
    _ = fcntl(master, F_SETFD, FD_CLOEXEC)
    if !options.pidFile.isEmpty {
        try? "\(child)\n".write(toFile: options.pidFile, atomically: true, encoding: .utf8)
    }

    var replay: [UInt8] = []
    var trimmed = false
    var client: Int32 = -1
    var clientReader = FrameReader()
    var nudgePending = false
    var pending: [(fd: Int32, reader: FrameReader, since: Double)] = []
    var masterOpen = true
    var killAt: Double?

    func cleanUp() {
        unlink(options.socket)
        if !options.pidFile.isEmpty { unlink(options.pidFile) }
    }
    func dropClient() {
        if client >= 0 { close(client) }
        client = -1
        clientReader = FrameReader()
    }
    func endProgram() {
        let group = tcgetpgrp(master)
        if group > 0, group != child {
            killpg(group, SIGHUP)
            // Servers such as gunicorn and nginx reload on SIGHUP instead of exiting.
            killpg(group, SIGTERM)
        }
        killpg(child, SIGHUP)
        kill(child, SIGTERM)
        killAt = now() + 2
    }
    func startClient(_ fd: Int32, size requested: (rows: UInt16, cols: UInt16)?) {
        dropClient()
        client = fd
        var start = 0
        if trimmed, let newline = replay.firstIndex(of: 0x0A) { start = newline + 1 }
        var offset = start
        while offset < replay.count {
            let end = min(offset + chunk, replay.count)
            if !sendFrame(fd, Kind.data, Array(replay[offset..<end])) {
                dropClient()
                return
            }
            offset = end
        }
        sendFrame(fd, Kind.replayDone)
        if let requested { resize(requested) }
        // A full-screen program (Claude Code, an editor) only redraws on SIGWINCH, and the kernel sends none when
        // the size is unchanged, so step the width down and back once.
        let group = tcgetpgrp(master)
        nudgePending = group > 0 && group != child
    }
    func handleClientFrames() {
        while let frame = clientReader.next() {
            switch frame.kind {
            case Kind.data: _ = writeAll(master, frame.payload)
            case Kind.resize: if let requested = readSize(frame.payload) { resize(requested) }
            case Kind.terminate: endProgram()
            default: break
            }
        }
        if clientReader.broken { dropClient() }
    }
    func resize(_ requested: (rows: UInt16, cols: UInt16)) {
        guard requested.rows > 0, requested.cols > 0 else { return }
        size.ws_row = requested.rows
        size.ws_col = requested.cols
        _ = ioctl(master, TIOCSWINSZ, &size)
    }
    func finish(status: Int32) -> Never {
        // Output the program wrote just before exiting.
        while masterOpen, let bytes = readSome(master), !bytes.isEmpty {
            if client >= 0 { sendFrame(client, Kind.data, Array(bytes)) }
        }
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        if client >= 0 {
            let value = UInt32(bitPattern: code)
            sendFrame(client, Kind.exited, [UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
        }
        cleanUp()
        exit(0)
    }

    while true {
        // Positions are fixed when the list is built: handlers below change client and pending.
        var fds = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
        let masterIndex = masterOpen ? fds.count : nil
        if masterOpen { fds.append(pollfd(fd: master, events: Int16(POLLIN), revents: 0)) }
        let polledClient = client
        let clientIndex = client >= 0 ? fds.count : nil
        if client >= 0 { fds.append(pollfd(fd: client, events: Int16(POLLIN), revents: 0)) }
        let pendingStart = fds.count
        let polledPending = pending
        pending = []
        for entry in polledPending { fds.append(pollfd(fd: entry.fd, events: Int16(POLLIN), revents: 0)) }
        let ready = poll(&fds, nfds_t(fds.count), 250)
        if ready < 0 && errno != EINTR { break }

        var status: Int32 = 0
        if waitpid(child, &status, WNOHANG) == child { finish(status: status) }
        if let deadline = killAt, now() >= deadline {
            let group = tcgetpgrp(master)
            if group > 0 { killpg(group, SIGKILL) }
            killpg(child, SIGKILL)
            kill(child, SIGKILL)
            killAt = nil
        }
        if nudgePending {
            nudgePending = false
            var narrower = size
            narrower.ws_col = max(1, size.ws_col - 1)
            _ = ioctl(master, TIOCSWINSZ, &narrower)
            usleep(30_000)
            _ = ioctl(master, TIOCSWINSZ, &size)
        }

        if fds[0].revents != 0 {
            let fd = accept(listener, nil, nil)
            if fd >= 0 {
                if sameUser(fd) {
                    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                    pending.append((fd, FrameReader(), now()))
                } else {
                    close(fd)
                }
            }
        }
        if let masterIndex, fds[masterIndex].revents != 0 {
            if let bytes = readSome(master) {
                if !bytes.isEmpty {
                    replay.append(contentsOf: bytes)
                    if replay.count > replayLimit * 2 {
                        replay.removeFirst(replay.count - replayLimit)
                        trimmed = true
                    }
                    if client >= 0, !sendFrame(client, Kind.data, Array(bytes)) { dropClient() }
                }
            } else {
                // EIO: the last process holding the pty's other end is gone. waitpid finishes the job.
                masterOpen = false
            }
        }
        if let clientIndex, client == polledClient, fds[clientIndex].revents != 0 {
            if let bytes = readSome(client) {
                clientReader.feed(bytes)
                handleClientFrames()
            } else {
                dropClient()
            }
        }
        // A new connection says what it wants first: attach (taking over from any earlier pane) or terminate.
        for (offset, polled) in polledPending.enumerated() {
            var entry = polled
            guard fds[pendingStart + offset].revents != 0 else {
                if now() - entry.since > 5 { close(entry.fd) } else { pending.append(entry) }
                continue
            }
            guard let bytes = readSome(entry.fd) else {
                close(entry.fd)
                continue
            }
            entry.reader.feed(bytes)
            guard let frame = entry.reader.next() else {
                if entry.reader.broken { close(entry.fd) } else { pending.append(entry) }
                continue
            }
            switch frame.kind {
            case Kind.attach:
                startClient(entry.fd, size: readSize(frame.payload))
                // Frames that arrived together with the attach.
                if client == entry.fd {
                    clientReader = entry.reader
                    handleClientFrames()
                }
            case Kind.terminate:
                endProgram()
                close(entry.fd)
            default:
                close(entry.fd)
            }
        }
    }
    cleanUp()
    exit(1)
}

// MARK: - Main

let arguments = CommandLine.arguments
guard arguments.count >= 2 else { fail("usage: ConchHolder attach|serve ...") }
let options = parse(arguments.dropFirst(2))
switch arguments[1] {
case "attach": attach(options)
case "serve": serve(options)
default: fail("unknown mode \(arguments[1])")
}
