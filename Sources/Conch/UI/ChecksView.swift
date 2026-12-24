import SwiftUI

// Owner: checks builder (feature/checks).

/// Content of the Checks window: the check list on the left, the selected check on the right.
struct ChecksView: View {
    @ObservedObject var library: CheckLibrary
    @ObservedObject var model: ChecksWindowModel

    var body: some View {
        Group {
            if library.checks.isEmpty {
                ChecksEmptyState(library: library)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        List(selection: $model.selectedID) {
                            ForEach(library.checks) { check in
                                CheckListRow(check: check, isEdited: model.drafts[check.id] != nil)
                                    .tag(check.id)
                            }
                        }
                        .listStyle(.sidebar)
                        if !library.syncProblems.isEmpty {
                            SyncProblems(problems: library.syncProblems)
                        }
                        Divider()
                        HStack(spacing: 8) {
                            NewCheckMenu()
                            Spacer()
                            Button {
                                AppActions.revealInFinder(library.folder)
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless)
                            .help("Show the checks folder, \(library.folder.abbreviatingHome)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .frame(width: 240)

                    Divider()

                    if let check = selectedCheck {
                        CheckDetailView(check: check, model: model)
                            .id(check.id)
                    } else {
                        Color.clear
                    }
                }
            }
        }
        .frame(minWidth: 700, minHeight: 460)
        .onAppear(perform: keepSelectionValid)
        .onChange(of: library.checks.map(\.id)) { keepSelectionValid() }
    }

    private var selectedCheck: CheckInfo? {
        model.selectedID.flatMap(library.check(withID:))
    }

    private func keepSelectionValid() {
        guard selectedCheck == nil, let first = library.checks.first else { return }
        model.selectedID = first.id
    }
}

private struct CheckListRow: View {
    let check: CheckInfo
    let isEdited: Bool

    var body: some View {
        HStack(spacing: 8) {
            CheckStatusIcon(check: check)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(check.name)
                        .lineLimit(1)
                    if isEdited {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 6, height: 6)
                            .help("Unsaved changes")
                    }
                }
                Text(CheckText.status(of: check))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .opacity(check.config.enabled ? 1 : 0.6)
    }
}

/// Running spinner, else the last run's outcome, else a clock.
struct CheckStatusIcon: View {
    let check: CheckInfo

    var body: some View {
        if check.isRunning {
            ProgressView()
                .controlSize(.mini)
        } else if check.configError != nil {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if let run = check.lastRun {
            RunStatusIcon(status: run.status)
        } else {
            Image(systemName: "clock").foregroundStyle(.secondary)
        }
    }
}

struct RunStatusIcon: View {
    let status: CheckRunStatus

    var body: some View {
        switch status {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .interrupted: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .running: ProgressView().controlSize(.mini)
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

struct NewCheckMenu: View {
    var body: some View {
        Menu {
            ForEach(CheckTemplate.allCases) { template in
                Button {
                    CheckActions.newCheck(template)
                } label: {
                    Text(template.title)
                    Text(template.detail)
                }
            }
        } label: {
            Label("New Check", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Add a check. New checks start turned off.")
    }
}

private struct SyncProblems: View {
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Some schedules could not be loaded", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ChecksEmptyState: View {
    @ObservedObject var library: CheckLibrary

    var body: some View {
        VStack(spacing: 10) {
            if library.hasLoaded {
                Image(systemName: "checklist")
                    .font(.system(size: 34))
                    .foregroundStyle(.tertiary)
                Text("No Checks")
                    .font(.title3.weight(.semibold))
                Text("A check is a Claude prompt that runs on a schedule, even while Conch is closed: a morning brief, an inbox watch, a weekly report.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                NewCheckMenu()
                    .padding(.top, 4)
                Text("Checks live in \(library.folder.abbreviatingHome). Change the folder in Settings.")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Detail

private struct CheckDetailView: View {
    let check: CheckInfo
    @ObservedObject var model: ChecksWindowModel
    @State private var showScripts: Bool

    init(check: CheckInfo, model: ChecksWindowModel) {
        self.check = check
        self.model = model
        _showScripts = State(initialValue: !check.before.isEmpty || !check.after.isEmpty)
    }

    private var draft: Binding<CheckDraft> {
        Binding {
            model.drafts[check.id] ?? CheckDraft(check)
        } set: { newValue in
            model.drafts[check.id] = newValue == CheckDraft(check) ? nil : newValue
        }
    }

    private var isEdited: Bool { model.drafts[check.id] != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
            Divider()
            Form {
                if let error = check.configError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                CheckRunsSection(check: check, model: model)
                promptSection
                CheckScheduleSection(config: draft.config)
                CheckRunSection(config: draft.config)
                scriptsSection
            }
            .formStyle(.grouped)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                TextField("Name", text: draft.config.name)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                Toggle("On", isOn: enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help(check.config.enabled ? "Turn the schedule off" : "Turn the schedule on")
            }
            Text(CheckText.headline(of: check))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actionButtons; Spacer(minLength: 8); saveButtons }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { actionButtons }
                    HStack(spacing: 8) { saveButtons }
                }
            }
        }
    }

    /// Applies at once and keeps any unsaved edits.
    private var enabled: Binding<Bool> {
        Binding {
            check.config.enabled
        } set: { value in
            if var edited = model.drafts[check.id] {
                edited.config.enabled = value
                model.drafts[check.id] = edited
            }
            CheckActions.setEnabled(check, value)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        Button {
            CheckActions.runNow(check)
        } label: {
            Label("Run Now", systemImage: "play.fill")
        }
        .disabled(check.isRunning || isEdited)
        .help(isEdited ? "Save first, runs use the saved check" : "Run it in the background now, whatever the schedule says")
        Button("Test in Terminal") { CheckActions.testInTerminal(check) }
            .disabled(check.isRunning || isEdited)
            .help("Run it in a new terminal with Claude interactive, so you can watch and step in")
        Button("Edit with Claude") { CheckActions.editWithClaude(check) }
            .help("Open Claude in the check's folder to change the prompt or schedule by describing what you want")
        Menu {
            Button("Reveal in Finder") { CheckActions.reveal(check) }
            Button("Open Working Folder in Assistant") { CheckActions.openFolder(check) }
            Divider()
            Button("Delete Check…", role: .destructive) { CheckActions.confirmDelete(check) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    private var saveButtons: some View {
        if isEdited {
            Button("Revert") { model.drafts[check.id] = nil }
            Button("Save") {
                if let edited = model.drafts[check.id], CheckActions.save(edited, to: check) {
                    model.drafts[check.id] = nil
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(.borderedProminent)
        }
    }

    private var promptSection: some View {
        Section {
            TextEditor(text: draft.prompt)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 240)
                .scrollContentBackground(.hidden)
        } header: {
            Text("Prompt")
        } footer: {
            Text("Filled in on every run: {{TODAY}}, {{NOW}}, {{LAST_RUN}} (when the last successful run started, or \"never\") and {{CHECK_DIR}}. To stay quiet, the check can reply with just NOTHING.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var scriptsSection: some View {
        Section {
            DisclosureGroup("Before and after scripts", isExpanded: $showScripts) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("before.sh")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    TextEditor(text: draft.before)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                    Text("after.sh")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                    TextEditor(text: draft.after)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 60)
                        .scrollContentBackground(.hidden)
                }
                .padding(.top, 4)
            }
        } footer: {
            Text("Shell steps that run with bash in the working folder. before.sh runs before Claude starts, and a failure stops the run. after.sh runs after it ends, even when it fails. Both get $TODAY, $NOW, $LAST_RUN, $CHECK_DIR, $RUN_ID and $SESSION_ID.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct CheckScheduleSection: View {
    @Binding var config: CheckConfig

    var body: some View {
        Section("Schedule") {
            Picker("Runs", selection: $config.schedule.frequency) {
                ForEach(CheckFrequency.allCases) { Text($0.title).tag($0) }
            }
            switch config.schedule.frequency {
            case .minutes:
                Picker("Every", selection: $config.schedule.everyMinutes) {
                    ForEach(choices(CheckSchedule.minuteChoices, including: config.schedule.everyMinutes), id: \.self) {
                        Text(CheckText.minutes($0)).tag($0)
                    }
                }
            case .hourly:
                Stepper(value: $config.schedule.minute, in: 0...59) {
                    LabeledContent("At minute", value: String(format: ":%02d", config.schedule.minute))
                }
            case .daily, .weekdays:
                DatePicker("At", selection: time, displayedComponents: .hourAndMinute)
            case .weekly:
                Picker("On", selection: $config.schedule.weekday) {
                    ForEach(0..<7, id: \.self) { Text(CheckSchedule.weekdayNames[$0]).tag($0) }
                }
                DatePicker("At", selection: time, displayedComponents: .hourAndMinute)
            }
            if config.schedule.frequency.firesOften {
                Toggle("Only between certain hours", isOn: $config.activeHours)
                if config.activeHours {
                    Picker("From", selection: $config.fromHour) {
                        ForEach(0..<24, id: \.self) { Text(CheckText.hour($0)).tag($0) }
                    }
                    Picker("Until", selection: $config.toHour) {
                        ForEach(1...24, id: \.self) { Text(CheckText.hour($0)).tag($0) }
                    }
                }
                Toggle(isOn: $config.oncePerDay) {
                    Text("Once a day")
                    Text("After a run succeeds, the rest of the day's firings do nothing. A failed or missed run tries again at the next one.")
                }
            }
            Picker("Skip on battery below", selection: $config.minBattery) {
                ForEach(choices(CheckConfig.batteryChoices, including: config.minBattery), id: \.self) {
                    Text($0 == 0 ? "Never skip" : "\($0)%").tag($0)
                }
            }
        }
    }

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(from: DateComponents(hour: config.schedule.hour, minute: config.schedule.minute)) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            config.schedule.hour = parts.hour ?? config.schedule.hour
            config.schedule.minute = parts.minute ?? config.schedule.minute
        }
    }
}

private struct CheckRunSection: View {
    @Binding var config: CheckConfig

    var body: some View {
        Section("Run") {
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text(config.folder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(FileManager.default.fileExists(atPath: config.expandedFolder) ? .primary : Color.red)
                    Button("Choose…") { chooseFolder() }
                }
            }
            Picker("Model", selection: $config.model) {
                Text("Claude Code's default").tag("")
                Divider()
                ForEach(ClaudeModels.families) { family in
                    Text(family.latest.name).tag(family.alias)
                }
                Divider()
                ForEach(ClaudeModels.families.flatMap(\.versions)) { choice in
                    Text(choice.name).tag(choice.model)
                }
                if !config.model.isEmpty, !ClaudeModels.all.contains(where: { $0.model == config.model }) {
                    Text(config.model).tag(config.model)
                }
            }
            Toggle(isOn: $config.fullAccess) {
                Text("Full access")
                Text("No permission prompts, since nobody is there to answer them. Without it a run can only use tools that never ask.")
            }
            Toggle("Keep the Mac awake while it runs", isOn: $config.keepAwake)
            Picker("Stop a run after", selection: $config.maxMinutes) {
                ForEach(choices(CheckConfig.maxMinuteChoices, including: config.maxMinutes), id: \.self) {
                    Text(CheckText.minutes($0)).tag($0)
                }
            }
            Picker("Notify me", selection: $config.notify) {
                ForEach(CheckNotify.allCases) { Text($0.title).tag($0) }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: config.expandedFolder, isDirectory: true)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            config.folder = url.path.abbreviatingHome
        }
        if let window = ChecksWindowController.shared.window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}

/// The fixed choices plus the current value when a hand edit set something else.
private func choices(_ list: [Int], including value: Int) -> [Int] {
    list.contains(value) ? list : (list + [value]).sorted()
}

private struct CheckRunsSection: View {
    let check: CheckInfo
    @ObservedObject var model: ChecksWindowModel
    @State private var showAll = false

    private static let shortList = 5

    /// The newest few, plus the selected run when it is further down (a notification can point at any of them).
    private var visibleRuns: [CheckRun] {
        guard !showAll else { return check.runs }
        let selected = check.runs.firstIndex { $0.id == model.selectedRunID } ?? 0
        return Array(check.runs.prefix(max(Self.shortList, selected + 1)))
    }

    var body: some View {
        Section {
            if let skip = check.lastSkip {
                Label("Last skipped \(skip)", systemImage: "battery.25")
                    .foregroundStyle(.secondary)
            }
            if check.runs.isEmpty {
                Text("No runs yet. Run Now starts one in the background, Test in Terminal lets you watch it.")
                    .foregroundStyle(.secondary)
            }
            ForEach(visibleRuns) { run in
                CheckRunRow(run: run, check: check, isExpanded: model.selectedRunID == run.id) {
                    model.selectedRunID = model.selectedRunID == run.id ? nil : run.id
                }
            }
            if check.runs.count > visibleRuns.count || showAll && check.runs.count > Self.shortList {
                Button(showAll ? "Show Fewer" : "Show All \(check.runs.count) Runs") { showAll.toggle() }
                    .buttonStyle(.link)
            }
        } header: {
            Text("Runs")
        } footer: {
            if !check.runs.isEmpty {
                Text("Open in Conch resumes a run's conversation, so you can ask Claude about it or carry on from there.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CheckRunRow: View {
    let run: CheckRun
    let check: CheckInfo
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 8) {
                    RunStatusIcon(status: run.status)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(CheckText.when(run.started))
                                .fontWeight(.medium)
                            if let duration = run.duration {
                                Text(CheckText.duration(duration))
                                    .foregroundStyle(.secondary)
                            }
                            if let badge = CheckText.trigger(run.trigger) {
                                Text(badge)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5)))
                            }
                        }
                        Text(CheckText.runSummary(run))
                            .foregroundStyle(.secondary)
                            .lineLimit(isExpanded ? nil : 1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if !run.reply.isEmpty {
                    Text(run.reply)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                }
                HStack(spacing: 8) {
                    Button("Open in Conch") { CheckActions.openInConch(run, of: check) }
                        .disabled(run.sessionID == nil || run.status == .running)
                    Button(run.status == .running ? "Follow Log" : "Show Log") { CheckActions.showLog(run, of: check) }
                }
                .controlSize(.small)
                .padding(.leading, 24)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Wording

/// Wording shared by the sidebar, the Checks window and the palette.
enum CheckText {
    /// The sidebar and list line under a check's name.
    static func status(of check: CheckInfo, now: Date = Date()) -> String {
        if check.isRunning { return "Running…" }
        if check.configError != nil { return "check.json has an error" }
        guard check.config.enabled else { return "Off" }
        if let run = check.lastRun, run.status != .ok {
            return "\(run.status == .interrupted ? "Interrupted" : "Failed") \(when(run.finished ?? run.started, now: now))"
        }
        if let next = check.nextRun(after: now) { return "Next \(when(next, now: now))" }
        return schedule(of: check.config)
    }

    /// The schedule plus its window and once-a-day option: "Every hour, 3:00 AM to midnight, once a day".
    static func schedule(of config: CheckConfig) -> String {
        var text = config.schedule.summary
        guard config.schedule.frequency.firesOften else { return text }
        if config.activeHours, config.fromHour != config.toHour {
            text += ", \(hour(config.fromHour)) to \(hour(config.toHour).lowercased())"
        }
        if config.oncePerDay { text += ", once a day" }
        return text
    }

    /// The detail header's line: schedule, next run and last run.
    static func headline(of check: CheckInfo, now: Date = Date()) -> String {
        let schedule = schedule(of: check.config)
        var parts = [check.config.enabled ? schedule : "Off, \(schedule.lowercasedFirst)"]
        if check.isRunning {
            parts.append("running now")
        } else if check.config.enabled, let next = check.nextRun(after: now) {
            parts.append("next \(when(next, now: now))")
        }
        if let run = check.lastRun {
            let outcome = run.status == .ok ? "worked" : run.status == .interrupted ? "was interrupted" : "failed"
            parts.append("last run \(when(run.started, now: now)) \(outcome)")
        }
        return parts.joined(separator: " · ")
    }

    static func runSummary(_ run: CheckRun) -> String {
        switch run.status {
        case .running: return "Running…"
        case .interrupted: return "Interrupted before it finished"
        case .failed:
            let firstLine = run.reply.split(separator: "\n").first.map(String.init)
            return firstLine ?? "Failed with exit \(run.exitCode ?? -1). The log says why."
        case .ok, .unknown:
            if run.isQuiet { return run.reply.isEmpty ? "No reply" : "Nothing to report" }
            return run.reply.split(separator: "\n").first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).map(String.init) ?? ""
        }
    }

    static func trigger(_ trigger: String) -> String? {
        switch trigger {
        case "now": "Run Now"
        case "terminal": "Test"
        default: nil
        }
    }

    /// "today 7:00 AM", "tomorrow 7:00 AM", "Monday 7:13 AM", "Dec 3, 7:13 AM".
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "tomorrow \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday \(time)"
        }
        if abs(date.timeIntervalSince(now)) < 6 * 86_400 {
            return "\(date.formatted(.dateTime.weekday(.wide))) \(time)"
        }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func minutes(_ count: Int) -> String {
        if count % 60 == 0 { return count == 60 ? "1 hour" : "\(count / 60) hours" }
        return "\(count) minutes"
    }

    static func hour(_ hour: Int) -> String {
        hour == 24 ? "Midnight" : CheckSchedule.timeText(hour: hour, minute: 0)
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
