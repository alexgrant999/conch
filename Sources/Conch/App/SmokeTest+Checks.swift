import Foundation

// Owner: checks builder (feature/checks).

extension SmokeTest {
    /// Smoke check 27. Runs the real runner script against a stub claude (CONCH_CLAUDE), in isolated state, so
    /// neither launchctl nor the user's checks are touched.
    func checkChecks(directory: String) async {
        var failures: [String] = []
        failures += checkCheckModel()

        let folder = CheckLibrary.folder(for: store.settings)
        guard folder.hasPrefix(CheckScheduler.supportFolder), !CheckScheduler.usesLaunchd else {
            record("27 checks", false, "checks folder \(folder) is not isolated")
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let first = try CheckIndex.create(in: folder, template: .inbox, workingFolder: directory)
            let second = try CheckIndex.create(in: folder, template: .inbox, workingFolder: directory)
            if (first as NSString).lastPathComponent != "inbox-watch" || (second as NSString).lastPathComponent != "inbox-watch-2" {
                failures.append("slugs were \(first) and \(second)")
            }
            try FileManager.default.removeItem(atPath: second)
            failures += await checkRunner(checkPath: first, workingFolder: directory, checksFolder: folder)
        } catch {
            failures.append("setup failed: \(error.localizedDescription)")
        }

        record("27 checks", failures.isEmpty,
               failures.isEmpty ? "config decoding, schedules, gates, launchd plists and the runner with a stub claude all hold"
                   : failures.joined(separator: "; "))
    }

    private func checkCheckModel() -> [String] {
        var failures: [String] = []
        let partial = #"{"name":"Partial","schedule":{"frequency":"weekly","weekday":7,"hour":30},"notify":"loud"}"#
        if let config = try? JSONDecoder().decode(CheckConfig.self, from: Data(partial.utf8)) {
            if !config.enabled || config.schedule.weekday != 0 || config.schedule.hour != 23 || config.notify != .failures
                || config.schedule.frequency != .weekly || config.maxMinutes != 60 {
                failures.append("partial check.json decoded as \(config)")
            }
        } else {
            failures.append("partial check.json did not decode")
        }

        let hourly = CheckSchedule(frequency: .hourly, minute: 5).launchdKeys["StartCalendarInterval"] as? [String: Int]
        let weekdays = CheckSchedule(frequency: .weekdays, minute: 13, hour: 7).launchdKeys["StartCalendarInterval"] as? [[String: Int]]
        let interval = CheckSchedule(frequency: .minutes, everyMinutes: 30).launchdKeys["StartInterval"] as? Int
        if hourly != ["Minute": 5] || weekdays?.count != 5 || weekdays?.first != ["Weekday": 1, "Hour": 7, "Minute": 13]
            || interval != 1800 {
            failures.append("launchd keys: \(String(describing: hourly)), \(String(describing: weekdays)), \(String(describing: interval))")
        }

        // An hourly check between 8 and 21 at 22:30 next fires tomorrow at 8. Once a day after a success today, too.
        let calendar = Calendar.current
        var config = CheckConfig(name: "Gate")
        config.schedule = CheckSchedule(frequency: .hourly)
        config.activeHours = true
        config.fromHour = 8
        config.toHour = 21
        let today = calendar.startOfDay(for: Date())
        let late = today.addingTimeInterval(22.5 * 3600)
        let tomorrow8 = calendar.date(byAdding: .hour, value: 8, to: calendar.date(byAdding: .day, value: 1, to: today)!)!
        let next = config.schedule.nextFiring(after: late) { config.wouldRun(at: $0, lastSuccessDay: nil) }
        config.oncePerDay = true
        let morning = today.addingTimeInterval(10.5 * 3600)
        let afterSuccess = config.schedule.nextFiring(after: morning) {
            config.wouldRun(at: $0, lastSuccessDay: CheckIndex.dayString(morning))
        }
        if next != tomorrow8 || afterSuccess != tomorrow8 {
            failures.append("next run was \(String(describing: next)) and \(String(describing: afterSuccess)), expected \(tomorrow8)")
        }

        let quiet = ["", "NOTHING", "Nothing."].allSatisfy { reply in
            CheckRun(id: "x", trigger: "now", started: Date(), status: .ok, reply: reply, logPath: "").isQuiet
        }
        if !quiet || CheckRun(id: "x", trigger: "now", started: Date(), status: .ok, reply: "Nothing urgent but…", logPath: "").isQuiet {
            failures.append("quiet replies misread")
        }
        return failures
    }

    private func checkRunner(checkPath: String, workingFolder: String, checksFolder: String) async -> [String] {
        var failures: [String] = []
        let stub = (checksFolder as NSString).appendingPathComponent("stub-claude")
        let stubScript = """
        #!/bin/bash
        printf '%s\\n' "$@" > "$CHECK_DIR/stub-args"
        [ -f "$CHECK_DIR/fail" ] && exit 3
        for last; do :; done
        echo "REPLY $last"
        """
        let check = CheckIndex.loadCheck(at: checkPath)
        var config = check.config
        config.name = "Smoke"
        config.model = "haiku"
        config.keepAwake = false
        // The inbox template only runs between 8 and 21, and the smoke test can run at any hour.
        config.activeHours = false
        config.enabled = true
        do {
            try stubScript.write(toFile: stub, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub)
            try CheckIndex.save(config: config, prompt: "Day {{TODAY}} in {{CHECK_DIR}} & co, last {{LAST_RUN}}",
                                before: "echo before > \"$CHECK_DIR/before-ran\"\npwd > \"$CHECK_DIR/before-pwd\"",
                                after: "echo after > \"$CHECK_DIR/after-ran\"", to: check)
        } catch {
            return ["could not write the stub: \(error.localizedDescription)"]
        }

        // Sync writes the runner and the plist, and removes the plist of a check that is gone.
        let orphan = CheckScheduler.plistPath(slug: "gone")
        FileManager.default.createFile(atPath: orphan, contents: Data())
        let problems = CheckScheduler.sync([CheckIndex.loadCheck(at: checkPath)], verifyLoaded: true)
        let plistData = FileManager.default.contents(atPath: CheckScheduler.plistPath(slug: "inbox-watch")) ?? Data()
        let plist = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any]
        if !problems.isEmpty || FileManager.default.fileExists(atPath: orphan)
            || plist?["ProgramArguments"] as? [String] != ["/bin/bash", CheckScheduler.runnerPath, checkPath]
            || plist?["Label"] as? String != CheckScheduler.labelPrefix + "inbox-watch" {
            failures.append("sync: problems \(problems), orphan kept \(FileManager.default.fileExists(atPath: orphan)), plist \(String(describing: plist))")
        }

        let environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CONCH_CLAUDE": stub]
        func run(_ mode: String) async -> Bool {
            guard let process = CheckScheduler.spawnRunner(checkPath, mode: mode, environment: environment) else { return false }
            return await waitUntil(15) { !process.isRunning }
        }

        // Run Now: before.sh in the working folder, the prompt filled in, the reply and record kept, after.sh.
        guard await run("now") else { return failures + ["the runner did not finish"] }
        var loaded = CheckIndex.loadCheck(at: checkPath)
        let today = CheckIndex.dayString(Date())
        let file = { (name: String) in (try? String(contentsOfFile: (checkPath as NSString).appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let args = file("stub-args").split(separator: "\n").map(String.init)
        if let run = loaded.runs.first {
            if run.status != .ok || run.trigger != "now" || run.sessionID == nil || run.finished == nil
                || run.reply != "REPLY Day \(today) in \(checkPath) & co, last never" {
                failures.append("run recorded as \(run.status) \(run.trigger) with reply \(run.reply.debugDescription)")
            }
            if !args.starts(with: ["-p", "--session-id", run.sessionID?.uuidString.lowercased() ?? "?"])
                || !args.contains("Check: Smoke") || !args.contains("haiku") || !args.contains("bypassPermissions")
                || args.dropLast().last != "--" {
                failures.append("claude got \(args.dropLast())")
            }
        } else {
            failures.append("no run recorded, log: \(file("runner.log").suffix(300))")
        }
        let workingFolder = (workingFolder as NSString).resolvingSymlinksInPath
        if file("before-ran").isEmpty || file("after-ran").isEmpty
            || (file("before-pwd").trimmingCharacters(in: .whitespacesAndNewlines) as NSString).resolvingSymlinksInPath != workingFolder
            || loaded.lastSuccessDay != today || loaded.isRunning {
            failures.append("hooks or last-success wrong: before \(file("before-pwd")), last \(String(describing: loaded.lastSuccess))")
        }

        // Scheduled firings respect the gates: off, then once a day after today's success.
        config.enabled = false
        try? CheckIndex.write(config: config, to: checkPath)
        _ = await run("scheduled")
        config.enabled = true
        config.oncePerDay = true
        try? CheckIndex.write(config: config, to: checkPath)
        _ = await run("scheduled")
        if CheckIndex.loadCheck(at: checkPath).runs.count != 1 { failures.append("a gated firing still ran") }

        // A failing claude is recorded with its exit code, and after.sh still runs.
        config.oncePerDay = false
        try? CheckIndex.write(config: config, to: checkPath)
        FileManager.default.createFile(atPath: (checkPath as NSString).appendingPathComponent("fail"), contents: Data())
        try? FileManager.default.removeItem(atPath: (checkPath as NSString).appendingPathComponent("after-ran"))
        _ = await run("scheduled")
        loaded = CheckIndex.loadCheck(at: checkPath)
        if loaded.runs.count != 2 || loaded.runs.first?.status != .failed || loaded.runs.first?.exitCode != 3
            || loaded.runs.first?.trigger != "scheduled" || file("after-ran").isEmpty {
            failures.append("failed run recorded as \(loaded.runs.map { "\($0.status) \($0.exitCode ?? -1)" })")
        }
        return failures
    }
}
