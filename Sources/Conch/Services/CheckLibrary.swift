import AppKit
import Combine

// Owner: checks builder (feature/checks).

/// The checks the sidebar, the Checks window and the palette show. Each reload reads the checks folder and syncs
/// the launchd jobs, off the main thread. Reloads on launch, when the app becomes active, when the checks folder
/// setting changes, after an edit, and on a timer: every 4 s while the Checks window is open or a run is going,
/// else every 60 s, which is also how finished runs turn into notifications.
@MainActor
final class CheckLibrary: ObservableObject {
    static let shared = CheckLibrary(settings: .shared)

    @Published private(set) var checks: [CheckInfo] = []
    /// The checks folder, tilde expanded. Empty before the first load.
    @Published private(set) var folder = ""
    @Published private(set) var hasLoaded = false
    /// Problems from the last launchd sync, one line each.
    @Published private(set) var syncProblems: [String] = []

    /// Set by the Checks window. Speeds up the timer so a run's status follows along.
    var isWindowVisible = false {
        didSet { if isWindowVisible != oldValue { scheduleTimer() } }
    }

    private let settings: AppSettings
    private var cancellables: Set<AnyCancellable> = []
    private var timer: Timer?
    private var isLoading = false
    private var reloadWhenDone = false
    private var hasSynced = false
    /// "<slug>/<run id>" of every finished run already seen, so each gets at most one notification.
    private var seenRuns: Set<String> = []

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Starts loading, syncing and watching. Called once at launch (never by the smoke test, which drives the
    /// index and the scheduler itself).
    func start() {
        guard cancellables.isEmpty else { return }
        settings.$checksFolder
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &cancellables)
        reload()
    }

    func check(withID id: String) -> CheckInfo? { checks.first { $0.id == id } }

    /// The folder checks live in, tilde expanded: the setting, or a folder next to the state file for an isolated
    /// instance so it never touches the real checks.
    static func folder(for settings: AppSettings) -> String {
        if ConchInfo.isIsolated {
            return (CheckScheduler.supportFolder as NSString).appendingPathComponent("Checks")
        }
        return (settings.checksFolder.expandingTilde as NSString).standardizingPath
    }

    /// Starts a reload off the main thread. A call while one runs queues exactly one more.
    func reload() {
        guard !isLoading else {
            reloadWhenDone = true
            return
        }
        isLoading = true
        let folder = Self.folder(for: settings)
        let verify = !hasSynced
        Task.detached(priority: .utility) { [weak self] in
            let checks = CheckIndex.load(folder: folder)
            let problems = CheckScheduler.sync(checks, verifyLoaded: verify)
            await self?.apply(checks, folder: folder, problems: problems)
        }
    }

    private func apply(_ loaded: [CheckInfo], folder loadedFolder: String, problems: [String]) {
        isLoading = false
        hasSynced = true
        notifyFinishedRuns(in: loaded, firstLoad: !hasLoaded)
        if checks != loaded { checks = loaded }
        if folder != loadedFolder { folder = loadedFolder }
        if syncProblems != problems { syncProblems = problems }
        if !hasLoaded { hasLoaded = true }
        scheduleTimer()
        if reloadWhenDone {
            reloadWhenDone = false
            reload()
        }
    }

    private func scheduleTimer() {
        guard !cancellables.isEmpty else { return }
        let interval: TimeInterval = isWindowVisible || checks.contains(where: \.isRunning) ? 4 : 60
        if let timer, timer.isValid, timer.timeInterval == interval { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        timer?.tolerance = interval / 4
    }

    /// The first load only records what is there. After that, a run that finished since the last look posts a
    /// notification when its check asks for one. Test in Terminal runs never do, you watched those.
    private func notifyFinishedRuns(in loaded: [CheckInfo], firstLoad: Bool) {
        for check in loaded {
            for run in check.runs where run.isFinished {
                let key = "\(check.slug)/\(run.id)"
                guard seenRuns.insert(key).inserted, !firstLoad, run.trigger != "terminal" else { continue }
                let failed = run.status != .ok
                switch check.config.notify {
                case .never:
                    continue
                case .failures where !failed:
                    continue
                case .replies where !failed && run.isQuiet:
                    continue
                default:
                    break
                }
                let body = failed
                    ? (run.status == .interrupted ? "The run was interrupted." : "The run failed (exit \(run.exitCode ?? -1)). Click to see it.")
                    : String(run.reply.prefix(240))
                Notifier.shared.postCheck(title: check.name, body: body, slug: check.slug, runID: run.id)
            }
        }
    }
}
