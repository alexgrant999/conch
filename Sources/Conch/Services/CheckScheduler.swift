import Foundation

// Owner: checks builder (feature/checks).

/// Turns check folders into launchd jobs. Each check gets `~/Library/LaunchAgents/<labelPrefix><slug>.plist`, which
/// runs one shared runner script on the check's schedule, so checks keep running while Conch is closed. The runner
/// reads check.json on every run, so only a schedule change needs the plist rewritten.
///
/// An isolated instance (CONCH_STATE_PATH, the smoke test) writes its plists next to its state file and never calls
/// launchctl.
enum CheckScheduler {
    static let labelPrefix = ConchInfo.bundleID + ".check."
    /// Where launchd looks for each job's PATH. The runner also searches the usual install folders and the login
    /// shell for claude.
    static let jobPath = "~/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static var usesLaunchd: Bool { !ConchInfo.isIsolated }

    static var supportFolder: String { Persistence.stateURL.deletingLastPathComponent().path }
    static var runnerPath: String { (supportFolder as NSString).appendingPathComponent("check-runner.sh") }
    static var launchAgentsFolder: String {
        usesLaunchd ? "~/Library/LaunchAgents".expandingTilde : (supportFolder as NSString).appendingPathComponent("LaunchAgents")
    }

    static func plistPath(slug: String) -> String {
        (launchAgentsFolder as NSString).appendingPathComponent(labelPrefix + slug + ".plist")
    }

    static func plist(for check: CheckInfo) -> Data {
        var job: [String: Any] = [
            "Label": check.label,
            "ProgramArguments": ["/bin/bash", runnerPath, check.path],
            "EnvironmentVariables": ["PATH": jobPath.split(separator: ":").map { String($0).expandingTilde }.joined(separator: ":")],
            "StandardOutPath": (check.path as NSString).appendingPathComponent("runner.log"),
            "StandardErrorPath": (check.path as NSString).appendingPathComponent("runner.log"),
        ]
        job.merge(check.config.schedule.launchdKeys) { _, new in new }
        return (try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)) ?? Data()
    }

    // MARK: - Sync

    /// Brings the runner script and the launchd jobs in line with `checks`: writes changed plists and reloads them,
    /// loads jobs launchd lost when `verifyLoaded`, and removes the jobs of checks that are gone. Returns one line per
    /// problem. Blocking, call it off the main thread.
    static func sync(_ checks: [CheckInfo], verifyLoaded: Bool) -> [String] {
        var problems: [String] = []
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(atPath: supportFolder, withIntermediateDirectories: true)
            if fileManager.contents(atPath: runnerPath) != Data(runnerScript.utf8) {
                try runnerScript.write(toFile: runnerPath, atomically: true, encoding: .utf8)
            }
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runnerPath)
            try fileManager.createDirectory(atPath: launchAgentsFolder, withIntermediateDirectories: true)
        } catch {
            return ["Could not write \(runnerPath.abbreviatingHome): \(error.localizedDescription)"]
        }

        for check in checks {
            let path = plistPath(slug: check.slug)
            let data = plist(for: check)
            let changed = fileManager.contents(atPath: path) != data
            // Reloading a job stops its running process, so a changed schedule waits until the run ends.
            if changed && check.isRunning { continue }
            if changed {
                do {
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                } catch {
                    problems.append("\(check.name): could not write its launchd job (\(error.localizedDescription))")
                    continue
                }
            }
            guard usesLaunchd else { continue }
            if changed {
                _ = launchctl(["bootout", "\(domain)/\(check.label)"])
                if let error = launchctl(["bootstrap", domain, path]) { problems.append("\(check.name): \(error)") }
            } else if verifyLoaded, launchctl(["print", "\(domain)/\(check.label)"]) != nil {
                if let error = launchctl(["bootstrap", domain, path]) { problems.append("\(check.name): \(error)") }
            }
        }

        let wanted = Set(checks.map { $0.label + ".plist" })
        let existing = (try? fileManager.contentsOfDirectory(atPath: launchAgentsFolder)) ?? []
        for file in existing where file.hasPrefix(labelPrefix) && file.hasSuffix(".plist") && !wanted.contains(file) {
            if usesLaunchd { _ = launchctl(["bootout", "\(domain)/\(String(file.dropLast(6)))"]) }
            try? fileManager.removeItem(atPath: (launchAgentsFolder as NSString).appendingPathComponent(file))
        }
        return problems
    }

    /// Unloads and deletes a check's job. Blocking.
    static func remove(slug: String) {
        if usesLaunchd { _ = launchctl(["bootout", "\(domain)/\(labelPrefix)\(slug)"]) }
        try? FileManager.default.removeItem(atPath: plistPath(slug: slug))
    }

    // MARK: - Running

    /// Starts a run now, skipping the enabled, window, once-a-day and battery gates. Through launchd when the job
    /// is loaded, so the run is the job's own (same privacy permissions as a scheduled one); else directly.
    /// Blocking, returns an error line or nil.
    static func runNow(_ check: CheckInfo) -> String? {
        let marker = (check.path as NSString).appendingPathComponent(".run-now")
        guard usesLaunchd else {
            return spawnRunner(check.path, mode: "now", environment: nil) == nil ? "Could not start the runner" : nil
        }
        FileManager.default.createFile(atPath: marker, contents: Data())
        if launchctl(["kickstart", "\(domain)/\(check.label)"]) == nil { return nil }
        // The job is not loaded: load it and try once more.
        _ = launchctl(["bootstrap", domain, plistPath(slug: check.slug)])
        if let error = launchctl(["kickstart", "\(domain)/\(check.label)"]) {
            try? FileManager.default.removeItem(atPath: marker)
            return error
        }
        return nil
    }

    /// Runs the runner as a child of Conch, detached from its terminal. The smoke test passes its own environment.
    @discardableResult
    static func spawnRunner(_ checkPath: String, mode: String, environment: [String: String]?) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [runnerPath, checkPath, mode]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if let environment { process.environment = environment }
        do {
            try process.run()
            return process
        } catch {
            return nil
        }
    }

    /// The command Test in Terminal types: the runner in terminal mode, which runs claude interactively.
    static func terminalCommand(for check: CheckInfo) -> String {
        ["/bin/bash", runnerPath, check.path, "terminal"].map(LaunchCommand.shellQuote).joined(separator: " ")
    }

    // MARK: - launchctl

    private static var domain: String { "gui/\(getuid())" }

    /// nil on success, else launchctl's message.
    @discardableResult
    static func launchctl(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return "launchctl \(arguments.first ?? "") failed (\(process.terminationStatus))" + (text.isEmpty ? "" : ": \(text.prefix(200))")
    }

    // MARK: - Runner

    /// Written to `runnerPath`. Keep the check.json keys in step with CheckConfig.
    static let runnerScript = #"""
    #!/bin/bash
    # Conch check runner. Conch writes this file and replaces it when it changes, so edits here are lost.
    # Usage: check-runner.sh <check folder> [scheduled|now|terminal]
    #   scheduled  launchd's firing: the enabled, window, once-a-day and battery gates apply
    #   now        Run Now: no gates
    #   terminal   Test in Terminal: no gates, claude runs interactively in the terminal
    # check.json is read on every run. The run is recorded in runs/<id>.json, its output in runs/<id>.log and
    # Claude's reply in runs/<id>.out.
    set -u
    CHECK="${1:?usage: check-runner.sh <check folder> [scheduled|now|terminal]}"
    CHECK="${CHECK%/}"
    MODE="${2:-scheduled}"
    CONFIG="$CHECK/check.json"
    RUNS="$CHECK/runs"
    LOCK="$CHECK/.running"
    [ -f "$CONFIG" ] || exit 0
    mkdir -p "$RUNS"
    export PATH="$HOME/.local/bin:$HOME/.claude/local:/opt/homebrew/bin:/usr/local/bin:${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}"

    cfg() {
      local value
      value=$(/usr/bin/plutil -extract "$1" raw -o - "$CONFIG" 2>/dev/null) || value="$2"
      printf '%s' "$value"
    }
    num() {
      local value
      value=$(cfg "$1" "$2")
      case "$value" in ''|*[!0-9]*) value="$2" ;; esac
      printf '%s' "$value"
    }
    note() { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$CHECK/runner.log"; }
    say() {
      echo "$*" >>"$LOG"
      [ "$MODE" = terminal ] && echo "$*"
      return 0
    }
    hook() {
      [ -f "$CHECK/$1.sh" ] || return 0
      echo "=== $1.sh $(date '+%T')"
      (cd "$FOLDER" && /bin/bash "$CHECK/$1.sh")
      local status=$?
      [ "$status" -eq 0 ] || echo "=== $1.sh exited $status"
      return "$status"
    }

    # Run Now leaves this marker and kickstarts the job. One left over from a kickstart that found a run already
    # going is stale, and must not turn a later firing into a run that skips the gates.
    if [ -f "$CHECK/.run-now" ]; then
      FRESH=$(find "$CHECK/.run-now" -mmin -2)
      rm -f "$CHECK/.run-now"
      [ "$MODE" = scheduled ] && [ -n "$FRESH" ] && MODE=now
    fi

    NAME=$(cfg name "$(basename "$CHECK")")
    FOLDER=$(cfg folder "~")
    case "$FOLDER" in
      "~") FOLDER="$HOME" ;;
      "~/"*) FOLDER="$HOME/${FOLDER#"~/"}" ;;
    esac
    if [ ! -d "$FOLDER" ]; then note "$NAME: folder $FOLDER does not exist"; exit 1; fi

    # A runner that died left its lock behind: finish its after.sh and its record, then go on.
    if [ -d "$LOCK" ]; then
      OLD_PID=$(cat "$LOCK/pid" 2>/dev/null)
      if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then exit 0; fi
      if [ -z "$OLD_PID" ] && [ -z "$(find "$LOCK" -maxdepth 0 -mmin +1)" ]; then exit 0; fi
      OLD_RUN=$(cat "$LOCK/run" 2>/dev/null)
      if [ -n "$OLD_RUN" ] && [ -f "$RUNS/$OLD_RUN.json" ]; then
        sed -i '' 's/"status":"running"/"status":"interrupted"/' "$RUNS/$OLD_RUN.json"
        hook after >>"$RUNS/$OLD_RUN.log" 2>&1
      fi
      rm -rf "$LOCK"
    fi

    if [ "$MODE" = scheduled ]; then
      [ "$(cfg enabled true)" = true ] || exit 0
      HOUR=$((10#$(date +%H)))
      if [ "$(cfg activeHours false)" = true ]; then
        FROM=$(num fromHour 0)
        TO=$(num toHour 24)
        if [ "$FROM" -lt "$TO" ]; then
          { [ "$HOUR" -lt "$FROM" ] || [ "$HOUR" -ge "$TO" ]; } && exit 0
        elif [ "$FROM" -gt "$TO" ]; then
          { [ "$HOUR" -lt "$FROM" ] && [ "$HOUR" -ge "$TO" ]; } && exit 0
        fi
      fi
      if [ "$(cfg oncePerDay false)" = true ] && [ -f "$RUNS/last-success" ]; then
        [ "$(cut -c1-10 "$RUNS/last-success")" = "$(date +%F)" ] && exit 0
      fi
      MIN_BATTERY=$(num minBattery 0)
      if [ "$MIN_BATTERY" -gt 0 ]; then
        BATT=$(pmset -g batt)
        if echo "$BATT" | grep -q "Battery Power"; then
          PCT=$(echo "$BATT" | grep -Eo '[0-9]+%' | head -1 | tr -d '%')
          if [ "${PCT:-100}" -lt "$MIN_BATTERY" ]; then
            printf '%s on battery at %s%%\n' "$(date '+%F %H:%M')" "$PCT" >"$RUNS/last-skip"
            exit 0
          fi
        fi
      fi
    fi

    mkdir "$LOCK" 2>/dev/null || exit 0
    echo $$ >"$LOCK/pid"
    RUN_ID=$(date +%Y%m%d-%H%M%S)
    [ -e "$RUNS/$RUN_ID.json" ] && RUN_ID="$RUN_ID-$$"
    echo "$RUN_ID" >"$LOCK/run"
    LOG="$RUNS/$RUN_ID.log"
    OUT="$RUNS/$RUN_ID.out"
    STARTED=$(date +%s)
    SESSION_ID=$(uuidgen | tr 'A-Z' 'a-z')
    LAST_RUN=$(cat "$RUNS/last-success" 2>/dev/null)
    export CONCH_CHECK=1 CHECK_DIR="$CHECK" CHECK_NAME="$NAME" RUN_ID SESSION_ID
    export TODAY="$(date +%F)" NOW="$(date '+%F %H:%M %Z')" LAST_RUN="${LAST_RUN:-never}"

    record() {
      local extra=""
      [ -n "${3:-}" ] && extra=",\"exitCode\":$2,\"finished\":$3"
      printf '{"id":"%s","trigger":"%s","sessionId":"%s","started":%s,"status":"%s"%s}\n' \
        "$RUN_ID" "$MODE" "$SESSION_ID" "$STARTED" "$1" "$extra" >"$RUNS/$RUN_ID.json.tmp" \
        && mv -f "$RUNS/$RUN_ID.json.tmp" "$RUNS/$RUN_ID.json"
    }
    FINISHED=""
    finish() {
      local status=$?
      trap - EXIT
      [ -n "${CLAUDE_PID:-}" ] && kill -TERM "$CLAUDE_PID" 2>/dev/null
      if [ -z "$FINISHED" ]; then
        hook after >>"$LOG" 2>&1
        record failed "$status" "$(date +%s)"
      fi
      rm -rf "$LOCK"
      exit "$status"
    }
    trap finish EXIT
    trap 'exit 143' TERM HUP INT
    record running

    [ "$(cfg keepAwake true)" = true ] && caffeinate -ims -w $$ &

    {
      echo "=== $NAME, $MODE run $RUN_ID, $(date)"
      echo "=== folder $FOLDER, session $SESSION_ID"
    } >>"$LOG"

    CLAUDE="${CONCH_CLAUDE:-}"
    [ -n "$CLAUDE" ] || CLAUDE=$(command -v claude)
    [ -n "$CLAUDE" ] || CLAUDE=$("${SHELL:-/bin/zsh}" -lc 'command -v claude' 2>/dev/null | tail -1)

    PROMPT_FILE="$CHECK/prompt.md"
    [ -f "$PROMPT_FILE" ] || PROMPT_FILE="$CHECK/PROMPT.md"
    PROMPT=$(cat "$PROMPT_FILE" 2>/dev/null)
    PROMPT=${PROMPT//"{{TODAY}}"/$TODAY}
    PROMPT=${PROMPT//"{{NOW}}"/$NOW}
    PROMPT=${PROMPT//"{{LAST_RUN}}"/$LAST_RUN}
    PROMPT=${PROMPT//"{{CHECK_DIR}}"/$CHECK}
    # One word could be read as a claude subcommand.
    case "$PROMPT" in *[[:space:]]*) ;; *) PROMPT="$PROMPT " ;; esac

    ARGS=(--session-id "$SESSION_ID" --name "Check: $NAME")
    MODEL=$(cfg model "")
    [ -n "$MODEL" ] && ARGS+=(--model "$MODEL")
    [ "$(cfg fullAccess true)" = true ] && ARGS+=(--permission-mode bypassPermissions)

    STATUS=0
    if [ -z "$CLAUDE" ]; then
      say "=== claude not found. Install Claude Code, or set CONCH_CLAUDE in the job's environment."
      STATUS=127
    elif [ -z "${PROMPT// /}" ]; then
      say "=== the prompt is empty"
      STATUS=1
    fi

    if [ "$STATUS" -eq 0 ]; then
      if [ "$MODE" = terminal ]; then
        echo "Running $NAME in $FOLDER. Session $SESSION_ID"
        hook before 2>&1 | tee -a "$LOG"
        STATUS=${PIPESTATUS[0]}
      else
        hook before >>"$LOG" 2>&1
        STATUS=$?
      fi
      [ "$STATUS" -eq 0 ] || say "=== before.sh failed, Claude not started"
    fi

    if [ "$STATUS" -eq 0 ]; then
      cd "$FOLDER" || exit 1
      if [ "$MODE" = terminal ]; then
        "$CLAUDE" "${ARGS[@]}" -- "$PROMPT"
        STATUS=$?
      else
        MAX_MINUTES=$(num maxMinutes 60)
        "$CLAUDE" -p "${ARGS[@]}" -- "$PROMPT" >"$OUT" 2>>"$LOG" &
        CLAUDE_PID=$!
        (
          for ((i = 0; i < MAX_MINUTES * 6; i++)); do
            sleep 10
            kill -0 "$CLAUDE_PID" 2>/dev/null || exit 0
          done
          echo "=== stopped after $MAX_MINUTES minutes"
          kill -TERM "$CLAUDE_PID" 2>/dev/null
        ) >>"$LOG" 2>&1 &
        wait "$CLAUDE_PID"
        STATUS=$?
        CLAUDE_PID=""
        [ -s "$OUT" ] && { echo "=== reply"; cat "$OUT"; } >>"$LOG"
      fi
      echo "=== claude exited $STATUS $(date '+%T')" >>"$LOG"
    fi

    hook after >>"$LOG" 2>&1
    FINISHED=$(date +%s)
    if [ "$STATUS" -eq 0 ]; then
      date -r "$STARTED" '+%F %H:%M %Z' >"$RUNS/last-success"
      record ok 0 "$FINISHED"
    else
      record failed "$STATUS" "$FINISHED"
    fi
    [ "$MODE" = terminal ] && echo "Run finished, exit $STATUS. It is listed in Conch's Checks window."

    # Keep the newest 100 runs.
    ls -1 "$RUNS" | grep '\.json$' | sort -r | tail -n +101 | while read -r old; do
      rm -f "$RUNS/${old%.json}".*
    done
    exit "$STATUS"
    """#
}
