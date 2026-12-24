import Foundation

// Owner: checks builder (feature/checks).

/// How often a check's launchd job fires.
enum CheckFrequency: String, Codable, CaseIterable, Identifiable {
    case minutes, hourly, daily, weekdays, weekly
    var id: String { rawValue }

    var title: String {
        switch self {
        case .minutes: "Every few minutes"
        case .hourly: "Every hour"
        case .daily: "Every day"
        case .weekdays: "Weekdays"
        case .weekly: "Every week"
        }
    }

    /// The window and once-a-day options only make sense when the job fires several times a day.
    var firesOften: Bool { self == .minutes || self == .hourly }
}

struct CheckSchedule: Equatable, Codable {
    var frequency: CheckFrequency = .daily
    /// `.minutes`: launchd's StartInterval, in minutes.
    var everyMinutes = 30
    /// Minute past the hour for every calendar frequency.
    var minute = 0
    /// `.daily`, `.weekdays` and `.weekly`.
    var hour = 9
    /// `.weekly`: 0 Sunday to 6 Saturday, the way launchd counts.
    var weekday = 1

    static let minuteChoices = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 720]

    init(frequency: CheckFrequency = .daily, everyMinutes: Int = 30, minute: Int = 0, hour: Int = 9, weekday: Int = 1) {
        self.frequency = frequency
        self.everyMinutes = everyMinutes
        self.minute = minute
        self.hour = hour
        self.weekday = weekday
        clamp()
    }

    /// Missing or out-of-range values fall back to the defaults, since check.json is also edited by hand and by Claude.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frequency = (try? c.decodeIfPresent(CheckFrequency.self, forKey: .frequency)) ?? .daily
        everyMinutes = (try? c.decodeIfPresent(Int.self, forKey: .everyMinutes)) ?? 30
        minute = (try? c.decodeIfPresent(Int.self, forKey: .minute)) ?? 0
        hour = (try? c.decodeIfPresent(Int.self, forKey: .hour)) ?? 9
        weekday = (try? c.decodeIfPresent(Int.self, forKey: .weekday)) ?? 1
        clamp()
    }

    private mutating func clamp() {
        everyMinutes = min(max(everyMinutes, 1), 1440)
        minute = min(max(minute, 0), 59)
        hour = min(max(hour, 0), 23)
        weekday = weekday == 7 ? 0 : min(max(weekday, 0), 6)
    }

    /// "Every 30 minutes", "Every hour at :05", "Every day at 7:00 AM", "Weekdays at 7:00 AM", "Mondays at 7:13 AM".
    var summary: String {
        switch frequency {
        case .minutes:
            if everyMinutes % 60 == 0 {
                let hours = everyMinutes / 60
                return hours == 1 ? "Every hour" : "Every \(hours) hours"
            }
            return "Every \(everyMinutes) minutes"
        case .hourly:
            return minute == 0 ? "Every hour" : String(format: "Every hour at :%02d", minute)
        case .daily:
            return "Every day at \(Self.timeText(hour: hour, minute: minute))"
        case .weekdays:
            return "Weekdays at \(Self.timeText(hour: hour, minute: minute))"
        case .weekly:
            return "\(Self.weekdayNames[weekday])s at \(Self.timeText(hour: hour, minute: minute))"
        }
    }

    static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    static func timeText(hour: Int, minute: Int) -> String {
        var parts = DateComponents()
        parts.hour = hour
        parts.minute = minute
        guard let date = Calendar.current.date(from: parts) else { return String(format: "%d:%02d", hour, minute) }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// The launchd keys for this schedule: StartInterval in seconds, or StartCalendarInterval.
    var launchdKeys: [String: Any] {
        switch frequency {
        case .minutes:
            return ["StartInterval": everyMinutes * 60]
        case .hourly:
            return ["StartCalendarInterval": ["Minute": minute]]
        case .daily:
            return ["StartCalendarInterval": ["Hour": hour, "Minute": minute]]
        case .weekdays:
            return ["StartCalendarInterval": (1...5).map { ["Weekday": $0, "Hour": hour, "Minute": minute] }]
        case .weekly:
            return ["StartCalendarInterval": ["Weekday": weekday, "Hour": hour, "Minute": minute]]
        }
    }

    /// The first time the job fires after `date` that `accept` takes, looking about a week ahead. nil for
    /// `.minutes`, whose interval counts from when launchd loaded the job.
    func nextFiring(after date: Date, calendar: Calendar = .current, days: Int = 8,
                    where accept: (Date) -> Bool = { _ in true }) -> Date? {
        guard let end = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        let matches: [DateComponents]
        switch frequency {
        case .minutes: return nil
        case .hourly: matches = [DateComponents(minute: minute)]
        case .daily: matches = [DateComponents(hour: hour, minute: minute)]
        case .weekdays: matches = (2...6).map { DateComponents(hour: hour, minute: minute, weekday: $0) }
        case .weekly: matches = [DateComponents(hour: hour, minute: minute, weekday: weekday + 1)]
        }
        var best: Date?
        for match in matches {
            var cursor = date
            while let next = calendar.nextDate(after: cursor, matching: match, matchingPolicy: .nextTime),
                  next < (best ?? end) {
                if accept(next) {
                    best = next
                    break
                }
                cursor = next
            }
        }
        return best
    }
}

/// When Conch posts a notification for a finished run.
enum CheckNotify: String, Codable, CaseIterable, Identifiable {
    case never, failures, replies
    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: "Never"
        case .failures: "When it fails"
        case .replies: "When it has something to say"
        }
    }
}

/// check.json. The runner reads the run-time keys with plutil on every run, so the key names here are part of the
/// runner's contract (see CheckScheduler.runnerScript).
struct CheckConfig: Equatable, Codable {
    var name: String
    var enabled = true
    var schedule = CheckSchedule()
    /// The folder Claude runs in, stored with a tilde.
    var folder = "~"
    /// Passed as `--model`. "" leaves it to Claude Code's default.
    var model = ""
    /// `--permission-mode bypassPermissions`. Nobody is there to answer a permission prompt, so without it a run
    /// can only use tools that never ask.
    var fullAccess = true
    /// Once a run succeeds, later firings that day do nothing. With an hourly schedule this retries a failed or
    /// missed run every hour until one works.
    var oncePerDay = false
    /// Firings outside fromHour..<toHour do nothing. A window that crosses midnight (22 to 6) works.
    var activeHours = false
    var fromHour = 8
    var toHour = 22
    /// Skip a firing while on battery below this percentage. 0 never skips.
    var minBattery = 0
    /// caffeinate for as long as the runner runs, so idle sleep never stops a run.
    var keepAwake = true
    /// A run still going after this many minutes is stopped and counts as failed.
    var maxMinutes = 60
    var notify: CheckNotify = .failures

    static let maxMinuteChoices = [10, 15, 30, 60, 90, 120, 180]
    static let batteryChoices = [0, 20, 30, 50]

    init(name: String) {
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        name = value(.name, "")
        enabled = value(.enabled, true)
        schedule = value(.schedule, CheckSchedule())
        folder = value(.folder, "~")
        model = value(.model, "")
        fullAccess = value(.fullAccess, true)
        oncePerDay = value(.oncePerDay, false)
        activeHours = value(.activeHours, false)
        fromHour = min(max(value(.fromHour, 8), 0), 23)
        toHour = min(max(value(.toHour, 22), 1), 24)
        minBattery = min(max(value(.minBattery, 0), 0), 100)
        keepAwake = value(.keepAwake, true)
        maxMinutes = min(max(value(.maxMinutes, 60), 1), 24 * 60)
        notify = value(.notify, .failures)
    }

    var expandedFolder: String { (folder.expandingTilde as NSString).standardizingPath }

    /// True when a firing at `date` would get past the enabled, window and once-a-day gates.
    func wouldRun(at date: Date, lastSuccessDay: String?, calendar: Calendar = .current) -> Bool {
        guard enabled else { return false }
        if activeHours, fromHour != toHour {
            let hour = calendar.component(.hour, from: date)
            let inside = fromHour < toHour ? (hour >= fromHour && hour < toHour) : (hour >= fromHour || hour < toHour)
            if !inside { return false }
        }
        if oncePerDay, let lastSuccessDay, lastSuccessDay == CheckIndex.dayString(date, calendar: calendar) {
            return false
        }
        return true
    }
}

enum CheckRunStatus: String {
    case running, ok, failed, interrupted, unknown
}

/// One run, from runs/<id>.json, .out and .log.
struct CheckRun: Identifiable, Equatable {
    var id: String
    /// "scheduled", "now" (Run Now) or "terminal" (Test in Terminal).
    var trigger: String
    var sessionID: UUID?
    var started: Date
    var finished: Date?
    var exitCode: Int?
    var status: CheckRunStatus
    /// What Claude printed (the final reply of `claude -p`), trimmed, at most 4,000 characters.
    var reply: String
    var logPath: String

    var isFinished: Bool { status == .ok || status == .failed || status == .interrupted }

    /// Empty, or just "NOTHING", is how a check says there is nothing to tell.
    var isQuiet: Bool {
        let word = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return word.isEmpty || word.caseInsensitiveCompare("nothing") == .orderedSame
    }

    var duration: TimeInterval? { finished.map { $0.timeIntervalSince(started) } }
}

/// One check folder: check.json, the prompt, the optional scripts, and its recent runs.
struct CheckInfo: Identifiable, Equatable {
    /// Folder name, also the launchd label's last part.
    var slug: String
    var path: String
    var config: CheckConfig
    var prompt: String
    /// before.sh and after.sh, "" when the file is missing.
    var before: String
    var after: String
    /// prompt.md, or PROMPT.md when only that exists.
    var promptPath: String
    /// Newest first, at most `CheckIndex.runLimit`.
    var runs: [CheckRun]
    /// runs/last-success: the local start time of the last run that worked ("2026-12-04 03:00 EST").
    var lastSuccess: String?
    /// runs/last-skip: why the last firing was skipped (only the battery gate writes it).
    var lastSkip: String?
    /// A runner holds the check's lock with a live process.
    var isRunning: Bool
    /// check.json could not be parsed. The other fields hold defaults.
    var configError: String?

    var id: String { slug }
    var name: String { config.name.isEmpty ? slug : config.name }
    var label: String { CheckScheduler.labelPrefix + slug }
    var lastRun: CheckRun? { runs.first { $0.isFinished } }
    var lastSuccessDay: String? { lastSuccess.map { String($0.prefix(10)) } }

    /// The next firing that gets past the gates, within about a week. nil for `.minutes` schedules and when off.
    func nextRun(after date: Date = Date()) -> Date? {
        config.schedule.nextFiring(after: date) { config.wouldRun(at: $0, lastSuccessDay: lastSuccessDay) }
    }
}

/// What a new check starts from.
enum CheckTemplate: String, CaseIterable, Identifiable {
    case blank, inbox, brief
    var id: String { rawValue }

    var title: String {
        switch self {
        case .blank: "Blank Check"
        case .inbox: "Inbox Watch"
        case .brief: "Morning Brief"
        }
    }

    var detail: String {
        switch self {
        case .blank: "A daily prompt to fill in"
        case .inbox: "Hourly, tells you only about mail that cannot wait"
        case .brief: "Every morning, today's calendar and the mail to answer"
        }
    }

    func config() -> CheckConfig {
        var config = CheckConfig(name: title)
        switch self {
        case .blank:
            config.name = "New Check"
            config.schedule = CheckSchedule(frequency: .daily, hour: 9)
            config.enabled = false
        case .inbox:
            config.schedule = CheckSchedule(frequency: .hourly)
            config.activeHours = true
            config.fromHour = 8
            config.toHour = 21
            config.notify = .replies
            config.maxMinutes = 15
            config.model = "sonnet"
            config.enabled = false
        case .brief:
            config.schedule = CheckSchedule(frequency: .weekdays, hour: 7)
            config.notify = .replies
            config.maxMinutes = 30
            config.enabled = false
        }
        return config
    }

    var prompt: String {
        switch self {
        case .blank:
            return """
            Today is {{TODAY}}. The last successful run of this check started {{LAST_RUN}}.

            Describe what this check should look at and what it should do.

            Work without asking questions, nobody is watching this run. Finish with a short reply. If there is \
            nothing worth telling me, reply with just NOTHING.

            """
        case .inbox:
            return """
            You are watching my inbox. It is {{NOW}}. The last successful check started {{LAST_RUN}} (if that says \
            never, look at the last 24 hours).

            Search my Gmail for threads with new messages since then. Skip newsletters, receipts, notifications and \
            anything automated unless it carries a deadline, a payment problem or a security alert. Open the rest.

            Decide what cannot wait until tomorrow: a reply someone needs within hours, a deadline today or \
            tomorrow, money at risk, a change to something on my calendar today.

            Read only. Do not reply, label, archive or send anything.

            If nothing is urgent, reply with just NOTHING. Otherwise reply with one short line per item: who, what \
            they need, by when.

            """
        case .brief:
            return """
            Today is {{TODAY}}. Write my morning brief.

            1. My Google Calendar for today and tomorrow morning: times, who, and anything to prepare.
            2. Gmail since {{LAST_RUN}} (if that says never, the last 24 hours): threads that need a reply from me, \
            oldest first. Skip newsletters and automated mail.

            Read only. Do not reply, label, archive or send anything.

            Reply in plain text, at most 12 short lines, the most time-sensitive first.

            """
        }
    }
}

/// Reads and writes check folders. Blocking file IO, so call it off the main thread (writes are small enough for
/// the main thread when the user saves).
enum CheckIndex {
    static let runLimit = 30
    static let configFile = "check.json"
    static let beforeFile = "before.sh"
    static let afterFile = "after.sh"

    /// Each child folder of `folder` with a check.json, sorted by name. Folders that cannot be a launchd label
    /// suffix are skipped.
    static func load(folder: String) -> [CheckInfo] {
        let fileManager = FileManager.default
        guard let children = try? fileManager.contentsOfDirectory(atPath: folder) else { return [] }
        var checks: [CheckInfo] = []
        for child in children where isValidSlug(child) {
            let path = (folder as NSString).appendingPathComponent(child)
            guard fileManager.fileExists(atPath: (path as NSString).appendingPathComponent(configFile)) else { continue }
            checks.append(loadCheck(at: path))
        }
        return checks.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.slug < $1.slug : order == .orderedAscending
        }
    }

    static func loadCheck(at path: String) -> CheckInfo {
        let slug = (path as NSString).lastPathComponent
        var configError: String?
        var config = CheckConfig(name: slug)
        if let data = FileManager.default.contents(atPath: (path as NSString).appendingPathComponent(configFile)) {
            do {
                config = try JSONDecoder().decode(CheckConfig.self, from: data)
            } catch {
                configError = "check.json could not be read: \(error.localizedDescription)"
            }
        }
        let promptPath = promptPath(in: path)
        let runsFolder = (path as NSString).appendingPathComponent("runs")
        let isRunning = runnerIsAlive(lockFolder: (path as NSString).appendingPathComponent(".running"))
        return CheckInfo(slug: slug, path: path, config: config,
                         prompt: read(promptPath) ?? "",
                         before: read((path as NSString).appendingPathComponent(beforeFile)) ?? "",
                         after: read((path as NSString).appendingPathComponent(afterFile)) ?? "",
                         promptPath: promptPath,
                         runs: loadRuns(in: runsFolder, isRunning: isRunning),
                         lastSuccess: read((runsFolder as NSString).appendingPathComponent("last-success"))?.trimmed,
                         lastSkip: read((runsFolder as NSString).appendingPathComponent("last-skip"))?.trimmed,
                         isRunning: isRunning, configError: configError)
    }

    /// prompt.md, or PROMPT.md when only that one exists (on a case-sensitive volume).
    static func promptPath(in path: String) -> String {
        let lower = (path as NSString).appendingPathComponent("prompt.md")
        let upper = (path as NSString).appendingPathComponent("PROMPT.md")
        return !FileManager.default.fileExists(atPath: lower) && FileManager.default.fileExists(atPath: upper) ? upper : lower
    }

    static func loadRuns(in folder: String, isRunning: Bool) -> [CheckRun] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        let ids = names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted(by: >).prefix(runLimit)
        return ids.compactMap { id in
            let base = (folder as NSString).appendingPathComponent(id)
            guard let data = FileManager.default.contents(atPath: base + ".json"),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let started = json["started"] as? Double else { return nil }
            var status = CheckRunStatus(rawValue: json["status"] as? String ?? "") ?? .unknown
            // The runner died without finishing the record. The next firing marks it, this shows it meanwhile.
            if status == .running && !isRunning { status = .interrupted }
            var reply = read(base + ".out")?.trimmed ?? ""
            if reply.count > 4000 { reply = String(reply.prefix(4000)) + "…" }
            return CheckRun(id: id, trigger: json["trigger"] as? String ?? "scheduled",
                            sessionID: (json["sessionId"] as? String).flatMap(UUID.init(uuidString:)),
                            started: Date(timeIntervalSince1970: started),
                            finished: (json["finished"] as? Double).map(Date.init(timeIntervalSince1970:)),
                            exitCode: json["exitCode"] as? Int, status: status, reply: reply, logPath: base + ".log")
        }
    }

    /// The lock folder holds the runner's pid. A pid that is gone means the runner died.
    static func runnerIsAlive(lockFolder: String) -> Bool {
        guard let text = read((lockFolder as NSString).appendingPathComponent("pid"))?.trimmed,
              let pid = pid_t(text), pid > 0 else {
            // A lock without a pid yet is a runner in its first moments.
            guard let created = (try? FileManager.default.attributesOfItem(atPath: lockFolder))?[.creationDate] as? Date
            else { return false }
            return Date().timeIntervalSince(created) < 10
        }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: - Writing

    /// Writes check.json, the prompt and the scripts. An empty script is removed rather than written.
    static func save(config: CheckConfig, prompt: String, before: String, after: String, to check: CheckInfo) throws {
        try write(config: config, to: check.path)
        try prompt.write(toFile: check.promptPath, atomically: true, encoding: .utf8)
        try writeScript(before, named: beforeFile, in: check.path)
        try writeScript(after, named: afterFile, in: check.path)
    }

    static func write(config: CheckConfig, to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A)
        try data.write(to: URL(fileURLWithPath: (path as NSString).appendingPathComponent(configFile)), options: .atomic)
    }

    private static func writeScript(_ text: String, named name: String, in folder: String) throws {
        let path = (folder as NSString).appendingPathComponent(name)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
            return
        }
        try (text.hasSuffix("\n") ? text : text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// Creates `<folder>/<slug>/` from a template and returns its path.
    static func create(in folder: String, template: CheckTemplate, workingFolder: String) throws -> String {
        var config = template.config()
        config.folder = workingFolder
        let slug = uniqueSlug(for: config.name, in: folder)
        let path = (folder as NSString).appendingPathComponent(slug)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try write(config: config, to: path)
        try template.prompt.write(toFile: (path as NSString).appendingPathComponent("prompt.md"), atomically: true,
                                  encoding: .utf8)
        return path
    }

    /// "Inbox Watch" becomes "inbox-watch", then "inbox-watch-2" and so on while taken.
    static func uniqueSlug(for name: String, in folder: String) -> String {
        var base = String(name.lowercased().unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : "-"
        })
        while base.contains("--") { base = base.replacingOccurrences(of: "--", with: "-") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "check" }
        var slug = base
        var number = 2
        while FileManager.default.fileExists(atPath: (folder as NSString).appendingPathComponent(slug)) {
            slug = "\(base)-\(number)"
            number += 1
        }
        return slug
    }

    /// Letters, digits, "-", "_" and "." (not first), as a launchd label part and a shell-safe folder name.
    static func isValidSlug(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first != ".", first != "-", name.count <= 64 else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
    }

    static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func read(_ path: String) -> String? {
        try? String(contentsOfFile: path, encoding: .utf8)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
