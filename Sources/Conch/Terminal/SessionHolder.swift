import Darwin
import Foundation

// Owner: session holder (feature/session-holder).

/// Keeps session programs running when Conch quits (see Sources/ConchHolder). A held pane runs
/// `ConchHolder attach`, which relays to a holder process that owns the program's pty. The holder lives in its own
/// session, so quitting Conch only ends the attach process, and the next launch attaches again to the same program.
///
/// Sockets and pid files live in /tmp/conch-<uid>/<hash of the state path>/, so a smoke test or second instance
/// with its own CONCH_STATE_PATH never touches the real sessions. The path stays short: a unix socket path is
/// limited to 104 bytes.
enum SessionHolder {
    static let binaryName = "ConchHolder"

    /// The helper next to the Conch binary (Contents/MacOS in the app, the build folder for `swift run`).
    static var binaryPath: String? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let path = executable.deletingLastPathComponent().appendingPathComponent(binaryName).path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Created on first use with mode 0700. nil when it cannot be made safely (owned by someone else, a symlink,
    /// group or world accessible), and then sessions run unheld.
    static let directory: String? = {
        let base = "/tmp/conch-\(getuid())"
        let path = base + "/" + stateHash
        for dir in [base, path] {
            if mkdir(dir, 0o700) != 0, errno != EEXIST { return nil }
            var info = stat()
            guard lstat(dir, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
                  (info.st_mode & 0o077) == 0 else { return nil }
        }
        return path
    }()

    static var isAvailable: Bool { binaryPath != nil && directory != nil }

    static func socketPath(_ id: UUID) -> String? { directory.map { "\($0)/\(id.uuidString.lowercased()).sock" } }

    static func pidPath(_ id: UUID) -> String? { directory.map { "\($0)/\(id.uuidString.lowercased()).pid" } }

    /// The plan run inside a holder: `ConchHolder attach` with the original command after `--`. The banner only
    /// shows for a fresh start, since reattaching replays what was on screen.
    static func wrap(_ plan: LaunchPlan, id: UUID, attaching: Bool) -> LaunchPlan? {
        guard let binary = binaryPath, let socket = socketPath(id), let pid = pidPath(id) else { return nil }
        var held = plan
        held.executable = binary
        held.args = ["attach", "--socket", socket, "--pidfile", pid, "--", plan.executable] + plan.args
        if attaching { held.banner = nil }
        return held
    }

    /// True when a holder is listening for this session.
    static func isRunning(_ id: UUID) -> Bool {
        guard let socket = socketPath(id), let fd = connect(socket) else { return false }
        close(fd)
        return true
    }

    /// The program's pid as the holder wrote it, when that process is still alive.
    static func programPid(_ id: UUID) -> pid_t? {
        guard let path = pidPath(id), let text = try? String(contentsOfFile: path, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, kill(pid, 0) == 0 else {
            return nil
        }
        return pid
    }

    /// Asks the holder to end its program: SIGHUP and SIGTERM, then SIGKILL after 2 s. The holder exits with it.
    static func stop(_ id: UUID) {
        guard let socket = socketPath(id), let fd = connect(socket) else { return }
        var frame: [UInt8] = [0x54, 0, 0, 0, 0]
        _ = write(fd, &frame, frame.count)
        close(fd)
    }

    /// Session ids with a live holder in this state's folder.
    static func runningIDs() -> [UUID] {
        guard let directory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return names.compactMap { name -> UUID? in
            guard name.hasSuffix(".sock") else { return nil }
            return UUID(uuidString: String(name.dropLast(5)))
        }.filter(isRunning)
    }

    // MARK: Private

    /// FNV-1a of the state file path, as 8 hex digits.
    private static var stateHash: String {
        var hash: UInt32 = 0x811C_9DC5
        for byte in Persistence.stateURL.standardizedFileURL.path.utf8 {
            hash = (hash ^ UInt32(byte)) &* 0x0100_0193
        }
        return String(format: "%08x", hash)
    }

    private static func connect(_ path: String) -> Int32? {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard result == 0, getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return nil
        }
        return fd
    }
}
