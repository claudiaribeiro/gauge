// Native menu bar app showing Claude and Codex plan usage. Read-only, no network.
//
// Data sources:
//   Claude: ~/.claude/usage-cache.json, written by statusline.sh whenever Claude Code redraws its status line.
//   Codex:  ~/.codex/sessions/**/rollout-*.jsonl — Codex logs `rate_limits` in its token_count events.
//
// Keep awake: holds off idle sleep for a while, or while Claude Code or Codex is working, and can
// keep the Mac running with the lid closed (see "Keep awake" below).
//
// Dev helper: `Gauge --snapshot out.png [light|dark]` renders the panel (and out-menubar.png)
// with sample data and exits.

import SwiftUI
import ServiceManagement
import AppKit
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// MARK: - Model

struct Limit: Identifiable {
    let id: String
    let usedPercent: Double
    let resetsAt: Double         // Unix seconds
    let duration: TimeInterval   // window length

    var title: String { duration <= 86400 ? "Session" : "Weekly" }
    var subtitle: String {
        let hours = Int((duration / 3600).rounded())
        return hours < 48 ? "\(hours)-hour window" : "\(hours / 24)-day window"
    }

    /// Builds a limit from values read off disk, rejecting anything out of range (corrupt or
    /// hand-edited files) so later Double→Int conversions in the UI can never trap.
    static func validated(id: String, usedPercent: Double, resetsAt: Double, duration: Double) -> Limit? {
        guard usedPercent.isFinite, (0...10_000).contains(usedPercent),
              let resetsAt = validEpoch(resetsAt),
              duration.isFinite, (60...(366 * 86400)).contains(duration) else { return nil }
        return Limit(id: id, usedPercent: usedPercent, resetsAt: resetsAt, duration: duration)
    }
}

/// A Unix timestamp between 2000 and 2100, or nil.
func validEpoch(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (946_684_800...4_102_444_800).contains(value) else { return nil }
    return value
}

struct ProviderUsage {
    var model: String?
    var plan: String?
    var limits: [Limit]
    var updatedAt: Double?
}

enum Provider: String, CaseIterable, Identifiable {
    case claude, codex
    var id: String { rawValue }
    var name: String { self == .claude ? "Claude" : "Codex" }
    /// Provider logo (Claude Code / Codex mark), sized to sit inside the gauge dial. See icon/*.svg.
    var logo: NSImage { self == .claude ? Self.claudeLogo : Self.codexLogo }
    private static let claudeLogo = svg(#"<path transform="translate(4.44 4.125) scale(0.63)" fill-rule="evenodd" d="M20.998 10.949H24v3.102h-3v3.028h-1.487V20H18v-2.921h-1.487V20H15v-2.921H9V20H7.488v-2.921H6V20H4.487v-2.921H3V14.05H0V10.95h3V5h17.998v5.949zM6 10.949h1.488V8.102H6v2.847zm10.51 0H18V8.102h-1.49v2.847z"/>"#)
    private static let codexLogo = svg(#"<path transform="translate(4.56 4.56) scale(0.62)" fill-rule="evenodd" d="M 8.086 .457 a 6.105 6.105 0 0 1 3.046 -.415 c 1.333 .153 2.521 .72 3.564 1.7 a .117 .117 0 0 0 .107 .029 c 1.408 -.346 2.762 -.224 4.061 .366 l .063 .03 .154 .076 c 1.357 .703 2.33 1.77 2.918 3.198 .278 .679 .418 1.388 .421 2.126 a 5.655 5.655 0 0 1 -.18 1.631 .167 .167 0 0 0 .04 .155 5.982 5.982 0 0 1 1.578 2.891 c .385 1.901 -.01 3.615 -1.183 5.14 l -.182 .22 a 6.063 6.063 0 0 1 -2.934 1.851 .162 .162 0 0 0 -.108 .102 c -.255 .736 -.511 1.364 -.987 1.992 -1.199 1.582 -2.962 2.462 -4.948 2.451 -1.583 -.008 -2.986 -.587 -4.21 -1.736 a .145 .145 0 0 0 -.14 -.032 c -.518 .167 -1.04 .191 -1.604 .185 a 5.924 5.924 0 0 1 -2.595 -.622 6.058 6.058 0 0 1 -2.146 -1.781 c -.203 -.269 -.404 -.522 -.551 -.821 a 7.74 7.74 0 0 1 -.495 -1.283 6.11 6.11 0 0 1 -.017 -3.064 .166 .166 0 0 0 .008 -.074 .115 .115 0 0 0 -.037 -.064 5.958 5.958 0 0 1 -1.38 -2.202 5.196 5.196 0 0 1 -.333 -1.589 6.915 6.915 0 0 1 .188 -2.132 c .45 -1.484 1.309 -2.648 2.577 -3.493 .282 -.188 .55 -.334 .802 -.438 .286 -.12 .573 -.22 .861 -.304 a .129 .129 0 0 0 .087 -.087 A 6.016 6.016 0 0 1 5.635 2.31 C 6.315 1.464 7.132 .846 8.086 .457 z m -.804 7.85 a .848 .848 0 0 0 -1.473 .842 l 1.694 2.965 -1.688 2.848 a .849 .849 0 0 0 1.46 .864 l 1.94 -3.272 a .849 .849 0 0 0 .007 -.854 l -1.94 -3.393 z m 5.446 6.24 a .849 .849 0 0 0 0 1.695 h 4.848 a .849 .849 0 0 0 0 -1.696 h -4.848 z"/>"#)
    private static func svg(_ path: String) -> NSImage {
        let doc = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">"#
            + path + "</svg>"
        return NSImage(data: Data(doc.utf8)) ?? NSImage(size: NSSize(width: 24, height: 24))
    }
    var app: String { self == .claude ? "Claude Code" : "Codex" }
    var usageURL: URL {
        URL(string: self == .claude ? "https://claude.ai/settings/usage"
                                    : "https://chatgpt.com/codex/settings/usage")!
    }
}

// MARK: - Readers

let home = FileManager.default.homeDirectoryForCurrentUser

enum ClaudeReader {
    private struct Window: Decodable { let used_percentage: Double; let resets_at: Double }
    private struct RateLimits: Decodable { let five_hour: Window?; let seven_day: Window? }
    private struct Cache: Decodable { let rate_limits: RateLimits?; let model: String?; let updated_at: Double? }

    static func read() -> ProviderUsage? {
        let url = home.appendingPathComponent(".claude/usage-cache.json")
        guard let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return nil }
        var limits: [Limit] = []
        if let w = cache.rate_limits?.five_hour,
           let limit = Limit.validated(id: "session", usedPercent: w.used_percentage, resetsAt: w.resets_at, duration: 5 * 3600) {
            limits.append(limit)
        }
        if let w = cache.rate_limits?.seven_day,
           let limit = Limit.validated(id: "weekly", usedPercent: w.used_percentage, resetsAt: w.resets_at, duration: 7 * 86400) {
            limits.append(limit)
        }
        return ProviderUsage(model: cache.model, plan: nil, limits: limits, updatedAt: validEpoch(cache.updated_at))
    }
}

enum CodexReader {
    /// The newest rate limit event found in one session log, and when it was logged.
    private struct Snapshot { let usage: ProviderUsage; let time: Double }
    private struct FileInfo { let url: URL; let modified: Date; let size: Int }

    /// Parsed results per log file, reused until the file's size or modification date changes.
    private static var parsed: [URL: (modified: Date, size: Int, snapshot: Snapshot?)] = [:]

    static func read() -> ProviderUsage? {
        let root = home.appendingPathComponent(".codex/sessions")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return nil }

        var files: [FileInfo] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            files.append(FileInfo(url: url,
                                  modified: values.contentModificationDate ?? .distantPast,
                                  size: values.fileSize ?? 0))
        }
        // Forget files that no longer exist, so the cache doesn't grow forever.
        let present = Set(files.map(\.url))
        parsed = parsed.filter { present.contains($0.key) }

        // Pick the snapshot with the newest *event* timestamp across all sessions. Resuming an old
        // conversation touches its file, so modification time alone can point at stale limits.
        // A file can't hold an event newer than its own modification time, so once files are older
        // than the best event found, the search can stop.
        var best: Snapshot?
        for file in files.sorted(by: { $0.modified > $1.modified }) {
            if let best, file.modified.timeIntervalSince1970 < best.time { break }
            let snapshot: Snapshot?
            if let cached = parsed[file.url], cached.modified == file.modified, cached.size == file.size {
                snapshot = cached.snapshot
            } else {
                snapshot = parse(file.url, modified: file.modified)
                parsed[file.url] = (file.modified, file.size, snapshot)
            }
            if let snapshot, snapshot.time > (best?.time ?? -.infinity) { best = snapshot }
        }
        return best?.usage
    }

    /// Scans a session log backwards in 1 MB chunks, newest line first, until it has found the
    /// latest rate limit event and the model in use (or reaches the start of the file).
    private static func parse(_ url: URL, modified: Date) -> Snapshot? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var rateLimits: [String: Any]?
        var timestamp: Date?
        var model: String?

        let chunk: UInt64 = 1 << 20
        var offset = (try? handle.seekToEnd()) ?? 0
        var carry = Data()   // start of a line that continues into the chunk read before this one
        // Lines longer than this (e.g. a big tool output or embedded image) can't be rate limit or
        // model events, so they're skipped instead of being collected in memory.
        let maxLine = 8 << 20
        var skipping = false // inside an oversized line: drop everything up to its start

        scan: while offset > 0 {
            let start = offset > chunk ? offset - chunk : 0
            guard (try? handle.seek(toOffset: start)) != nil,
                  let data = try? handle.read(upToCount: Int(offset - start)) else { break }
            offset = start

            var lines = (data + carry).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            if skipping {
                // The last piece belongs to the oversized line. If there's anything before it,
                // this chunk contains that line's start, so the skip ends here.
                lines.removeLast()
                skipping = lines.isEmpty
            }
            // Unless we're at the start of the file, the first line may be cut off: finish it next round.
            carry = start > 0 && !lines.isEmpty ? Data(lines.removeFirst()) : Data()
            if carry.count > maxLine { carry = Data(); skipping = true }

            for raw in lines.reversed() where !raw.isEmpty {
                let line = String(decoding: raw, as: UTF8.self)
                if rateLimits == nil, line.contains("\"rate_limits\""),
                   let obj = json(line),
                   let payload = obj["payload"] as? [String: Any],
                   let rl = payload["rate_limits"] as? [String: Any],
                   (rl["limit_id"] as? String ?? "codex") == "codex",
                   // Either window may be missing on its own; accept an event with at least one.
                   rl["primary"] is [String: Any] || rl["secondary"] is [String: Any] {
                    rateLimits = rl
                    timestamp = (obj["timestamp"] as? String).flatMap(parseISO)
                }
                if model == nil, line.contains("\"turn_context\""),
                   let payload = json(line)?["payload"] as? [String: Any] {
                    model = payload["model"] as? String
                }
                if rateLimits != nil && model != nil { break scan }
            }
        }
        guard let rl = rateLimits else { return nil }

        let time = validEpoch(timestamp?.timeIntervalSince1970) ?? modified.timeIntervalSince1970
        var limits: [Limit] = []
        for (key, id) in [("primary", "session"), ("secondary", "weekly")] {
            guard let w = rl[key] as? [String: Any],
                  let used = number(w["used_percent"]),
                  let minutes = number(w["window_minutes"]) else { continue }
            // Newer Codex logs `resets_at`; older ones only `resets_in_seconds` relative to the event.
            let reset = number(w["resets_at"]) ?? number(w["resets_in_seconds"]).map { time + $0 }
            guard let reset,
                  let limit = Limit.validated(id: id, usedPercent: used, resetsAt: reset, duration: minutes * 60)
            else { continue }
            limits.append(limit)
        }
        guard !limits.isEmpty else { return nil }
        let usage = ProviderUsage(model: model,
                                  plan: (rl["plan_type"] as? String)?.capitalized,
                                  limits: limits,
                                  updatedAt: time)
        return Snapshot(usage: usage, time: time)
    }

    private static func json(_ line: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    }
    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
    private static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

// MARK: - Store

@MainActor
final class UsageStore: ObservableObject {
    @Published var usage: [Provider: ProviderUsage] = [:]
    @Published var now = Date()

    private var timer: Timer?
    private var isSample = false

    init(sample: [Provider: ProviderUsage]? = nil) {
        if let sample { usage = sample; isSample = true; return }
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func reload() {
        now = Date()
        if isSample { return }
        usage[.claude] = ClaudeReader.read()
        usage[.codex] = CodexReader.read()
    }

    /// Percent used, treating a window whose reset time has passed as back to 0.
    func used(_ limit: Limit) -> Int {
        limit.resetsAt <= now.timeIntervalSince1970 ? 0 : Int(limit.usedPercent.rounded())
    }

    /// How far through the window we are (0...1) — where usage would sit at an even pace.
    func elapsed(_ limit: Limit) -> Double? {
        let remaining = limit.resetsAt - now.timeIntervalSince1970
        guard remaining > 0 else { return nil }
        return min(max(1 - remaining / limit.duration, 0), 1)
    }

    /// The highest usage across a provider's windows — the limit you'll hit first.
    func tightest(_ provider: Provider) -> Int? {
        usage[provider]?.limits.map(used).max()
    }

    func minutesSinceUpdate(_ provider: Provider) -> Int? {
        usage[provider]?.updatedAt.map { Int(now.timeIntervalSince1970 - $0) / 60 }
    }

    var providersWithData: [Provider] {
        Provider.allCases.filter { !(usage[$0]?.limits.isEmpty ?? true) }
    }
}

// MARK: - Keep awake
//
// While a keep awake option is running, Gauge holds an idle sleep assertion, so the Mac doesn't
// fall asleep on its own (the display can still turn off).
//
// "Keep going with the lid closed" goes further and also sets `pmset disablesleep 1`, which turns
// off every kind of sleep, closing the lid included. That needs root, so the first time it's turned
// on, Gauge installs a sudoers rule that allows exactly `pmset disablesleep 1` and `0` for this user
// (the one administrator password prompt), and from then on uses `sudo -n`. The override is
// system-wide and outlives the app, so Gauge clears it as soon as it isn't needed, when it quits, and
// on the next launch if it crashed while the override was set.

enum AwakeOption: Hashable, Identifiable {
    case agents          // while Claude Code or Codex is working
    case minutes(Int)
    case forever

    static let timed: [AwakeOption] = [.minutes(60), .minutes(120), .minutes(240), .minutes(480), .forever]

    var id: String { key }
    var key: String {
        switch self {
        case .agents: "agents"
        case .minutes(let m): "\(m)m"
        case .forever: "forever"
        }
    }
    init?(key: String) {
        switch key {
        case "agents": self = .agents
        case "forever": self = .forever
        default:
            guard key.hasSuffix("m"), let m = Int(key.dropLast()), m > 0 else { return nil }
            self = .minutes(m)
        }
    }
    var label: String {
        switch self {
        case .agents: "While agents work"
        case .minutes(let m): m < 60 ? "\(m)m" : "\(m / 60)h"
        case .forever: "∞"
        }
    }
}

enum AgentActivity {
    /// How long after the last write to a session log an agent still counts as working. Agents can go
    /// quiet for minutes in the middle of a task (a long build or test run logs nothing until it ends).
    static let grace: TimeInterval = 10 * 60

    struct Scan {
        /// When each agent last worked.
        var latest: [Provider: Date] = [:]
        /// How many of each agent's sessions worked within the grace period.
        var working: [Provider: Int] = [:]
    }

    /// When Claude Code and Codex last worked, and how many sessions did, from their session logs: both
    /// append to them as they work. Only looks back as far as the grace period: anything older counts as idle.
    static func scan() -> Scan {
        var result = Scan()
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let cutoff = Date().addingTimeInterval(-grace)
        for (provider, root) in [(Provider.claude, ".claude/projects"), (.codex, ".codex/sessions")] {
            let rootURL = home.appendingPathComponent(root)
            guard let walker = FileManager.default.enumerator(
                at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
            ) else { continue }
            var sessions: Set<String> = []
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                // A log's last message can't be later than its last write, so an older log can't count.
                guard let modified = try? url.resourceValues(forKeys: Set(keys)).contentModificationDate,
                      modified > cutoff else { continue }
                // Codex only writes while it works. An idle Claude Code session still appends bookkeeping
                // (Remote Control, cost totals) every few minutes, which would keep the Mac awake for good,
                // so for Claude use the time of the last message instead.
                let date = provider == .claude ? lastMessage(in: url).map { min($0, modified) } : modified
                guard let date, date > cutoff else { continue }
                sessions.insert(sessionKey(url, root: rootURL, provider: provider))
                if date > (result.latest[provider] ?? .distantPast) { result.latest[provider] = date }
            }
            if !sessions.isEmpty { result.working[provider] = sessions.count }
        }
        return result
    }

    /// Which session a log belongs to, so subagents count with the session that started them.
    /// Claude: <project>/<session>.jsonl, and its subagents under <project>/<session>/subagents/.
    /// Codex: each thread has its own file, and every thread of a session shares the session_id in its first line.
    static func sessionKey(_ url: URL, root: URL, provider: Provider) -> String {
        if provider == .claude {
            let parts = url.pathComponents.dropFirst(root.pathComponents.count).prefix(2)
            return parts.map { $0.hasSuffix(".jsonl") ? String($0.dropLast(6)) : $0 }.joined(separator: "/")
        }
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 4096),
               let match = String(decoding: head, as: UTF8.self)
                   .firstMatch(of: #/"session_id"\s*:\s*"([^"]+)"/#) {
                return String(match.1)
            }
        }
        return url.path
    }

    /// The timestamp of the last user or assistant entry (tool calls and results included) in a Claude
    /// Code transcript, read from its tail. Nil if the tail has none.
    static func lastMessage(in url: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 256_000 ? size - 256_000 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = entry["type"] as? String, type == "user" || type == "assistant",
                  let stamp = entry["timestamp"] as? String, let date = formatter.date(from: stamp) else { continue }
            return date
        }
        return nil
    }
}

/// Claude Code and Codex sessions open in a terminal, from the process list. Each session is one
/// `claude` or `codex` process. Background ones without a terminal (Codex's app-server for the desktop app
/// and IDE extension, `claude -p` in scripts) aren't counted.
enum OpenSessions {
    static func count() -> [Provider: Int] {
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
        let found = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        // pid → (provider, parent pid), for this user's processes that have a terminal.
        var sessions: [pid_t: (provider: Provider, parent: pid_t)] = [:]
        for pid in pids.prefix(max(found, 0)) where pid > 0 {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
                  info.pbi_uid == getuid(), info.e_tdev != UInt32.max,   // NODEV: no terminal
                  let name = argv0(pid).map({ ($0 as NSString).lastPathComponent }),
                  let provider = Provider(rawValue: name) else { continue }
            sessions[pid] = (provider, pid_t(info.pbi_ppid))
        }
        // A launcher that runs the real binary as its child (npm's codex wrapper) is one session, not two.
        var counts: [Provider: Int] = [:]
        for (_, s) in sessions where sessions[s.parent]?.provider != s.provider {
            counts[s.provider, default: 0] += 1
        }
        return counts
    }

    /// The name a process was started as (what `ps` shows). Not the process name: Claude Code's binary
    /// is named after its version (…/claude/versions/2.1.352), reached through a `claude` symlink.
    private static func argv0(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        // Layout: argc (Int32), the executable path, NUL padding, then argv[0].
        var start = 4
        while start < size, buffer[start] != 0 { start += 1 }
        while start < size, buffer[start] == 0 { start += 1 }
        var end = start
        while end < size, buffer[end] != 0 { end += 1 }
        return end > start ? String(decoding: buffer[start..<end], as: UTF8.self) : nil
    }
}

/// `pmset disablesleep`, run through the password-free sudoers rule.
enum SleepOverride {
    static let rulePath = "/etc/sudoers.d/gauge-lid"
    /// Every pmset call goes through this queue, so an older "on" can never land after a newer "off".
    private static let queue = DispatchQueue(label: "local.gauge.pmset")

    static func async(_ work: @escaping () -> Bool, then done: @escaping @MainActor (Bool) -> Void) {
        queue.async {
            let ok = work()
            Task { @MainActor in done(ok) }
        }
    }
    static func sync(_ work: () -> Bool) -> Bool { queue.sync(execute: work) }

    /// Whether sleep is disabled system-wide right now, or nil if pmset couldn't be read.
    static func isSet() -> Bool? {
        let result = run("/usr/bin/pmset", ["-g"])
        guard result.status == 0 else { return nil }
        return result.output.range(of: #"SleepDisabled\s+1"#, options: .regularExpression) != nil
    }

    /// Sets the override without a password. Fails if the sudoers rule is missing or broken.
    static func set(_ on: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "disablesleep", on ? "1" : "0"]).status == 0
    }

    /// Clears the override, skipping the call when it's already clear (e.g. an earlier "on" failed).
    static func clear() -> Bool { isSet() == false || set(false) }

    /// Checks the rule by re-applying the current state, which changes nothing. This exercises
    /// the exact call Gauge makes, unlike `sudo -l`.
    static func ruleWorks() -> Bool {
        guard let current = isSet() else { return false }
        return set(current)
    }

    /// Writes the sudoers rule (validated by visudo, removed again if invalid) after the system password
    /// prompt. The rule names the user by uid, which can only ever be digits.
    static func installRule() -> Bool {
        let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset disablesleep 1, /usr/bin/pmset disablesleep 0"
        let command = "mkdir -p /etc/sudoers.d && echo '\(rule)' > \(rulePath) && chmod 0440 \(rulePath)"
            + " && /usr/sbin/visudo -c -f \(rulePath) >/dev/null || { rm -f \(rulePath); exit 1; }"
        return runAsAdmin(command, prompt: "Gauge will add a rule that lets it run only “pmset disablesleep”, "
            + "so the Mac can keep going with the lid closed. This is the only time it asks for your password.")
    }

    /// Last resort when the rule stopped working while the override is set.
    static func clearAsAdmin() -> Bool {
        runAsAdmin("/usr/bin/pmset disablesleep 0", prompt: "Gauge needs your password to let the Mac sleep normally again.")
    }

    /// Runs a shell command as root after the system administrator password dialog. Blocks until answered.
    private static func runAsAdmin(_ command: String, prompt: String) -> Bool {
        func quoted(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let script = "do shell script \(quoted(command)) with administrator privileges with prompt \(quoted(prompt))"
        return run("/usr/bin/osascript", ["-e", script]).status == 0
    }

    private static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// The lid, as the power manager sees it.
enum Lid {
    static var isClosed: Bool { rootDomain("AppleClamshellState") == true }
    /// False when a closed lid shouldn't sleep anyway: an external display is connected (clamshell mode).
    /// Not AppleClamshellCausesSleep: macOS only refreshes that when the lid moves, so it can still say
    /// No from while the override was on, which would leave a closed Mac running.
    static var closingSleeps: Bool { !externalDisplay }

    static var externalDisplay: Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    static func sleepNow() -> Bool {
        let port = IOPMFindPowerManagement(kIOMainPortDefault)
        guard port != 0 else { return false }
        defer { IOServiceClose(port) }
        return IOPMSleepSystem(port) == kIOReturnSuccess
    }

    private static func rootDomain(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }
}

/// The internal battery's state, or nil on a Mac without one.
enum Battery {
    static func read() -> (onBattery: Bool, percent: Int)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue, current * 100 / max)
        }
        return nil
    }
}

/// A dead man's switch for the sleep override, for when Gauge can't clear it itself: killed (`kill -9`),
/// crashed or hung. While the override is set, a small shell process watches a file holding Gauge's pid,
/// which Gauge touches every 30 seconds. If Gauge's process is gone, or the file goes 2 minutes without
/// a touch, the watchdog clears the override (the sudoers rule needs no password), puts the Mac to sleep
/// if its lid is closed, and exits. When Gauge clears the override normally it deletes the file, and the
/// watchdog exits without doing anything. The watchdog isn't Gauge's child in any way that matters:
/// it keeps running after Gauge dies, which is the point.
enum Watchdog {
    static let file = home.appendingPathComponent("Library/Application Support/Gauge/sleep-override")
    private static var process: Process?

    private static let script = #"""
    pid="$1"; file="$2"
    # Runs while the file names this Gauge. Another Gauge taking over writes its own pid, and this one bows out.
    while [ "$(cat "$file" 2>/dev/null)" = "$pid" ]; do
      if ! kill -0 "$pid" 2>/dev/null || [ -n "$(find "$file" -mmin +2 2>/dev/null)" ]; then
        rm -f "$file"
        /usr/bin/sudo -n /usr/bin/pmset disablesleep 0
        sleep 2
        # Gauge's binary answers whether an external display is connected. If it can't run, sleep anyway.
        if /usr/sbin/ioreg -r -k AppleClamshellState -d 1 | grep -q '"AppleClamshellState" = Yes' &&
           ! "$3" --external-display; then
          /usr/bin/pmset sleepnow
        fi
        exit 0
      fi
      sleep 15
    done
    """#

    /// Writes the file and starts the watchdog, unless one is already watching.
    static func arm() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("\(getpid())".utf8).write(to: file, options: .atomic)
        if process?.isRunning == true { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "gauge-watchdog", "\(getpid())", file.path,
                       Bundle.main.executablePath ?? "/nonexistent"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        process = p
    }

    /// Tells the watchdog Gauge is still alive. False if the file is gone, meaning the watchdog already
    /// gave up on Gauge (it hung) and cleared the override.
    static func beat() -> Bool {
        (try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)) != nil
    }

    /// The override was cleared normally: the watchdog exits on its next check.
    static func disarm() {
        try? FileManager.default.removeItem(at: file)
    }
}

@MainActor
final class KeepAwake: ObservableObject {
    // Snapshot renders get an inert stand-in, so rendering one never touches sleep settings.
    static let shared = ["--snapshot", "--external-display", "--agent-activity"].contains(where: CommandLine.arguments.contains)
        ? KeepAwake(sample: nil, lid: false) : KeepAwake()

    @Published private(set) var option: AwakeOption?
    @Published private(set) var until: Date?
    @Published private(set) var lastActivity: [Provider: Date] = [:]
    /// Sessions open in a terminal, and sessions that worked within the grace period (from their logs,
    /// so it can include sessions without a terminal, such as Claude Code in the desktop app).
    @Published private(set) var openSessions: [Provider: Int] = [:]
    @Published private(set) var workingSessions: [Provider: Int] = [:]
    @Published private(set) var lidPreferred: Bool
    @Published private(set) var lidReady = false     // the sudoers rule works
    @Published private(set) var lidActive = false    // Gauge has the override set right now
    @Published private(set) var lidBusy = false      // waiting on the password prompt
    @Published private(set) var lidFailed = false
    /// Why the lid override is paused even though it's wanted: low battery, heat, or the 12-hour cap.
    @Published private(set) var lidPause: String?

    /// Safety limits for the lid override. Below the battery threshold (on battery) or when the Mac gets
    /// hot, the override is lifted so a closed Mac in a bag can sleep; it comes back once things recover.
    static let lowBatteryPercent = 20, recoveredBatteryPercent = 25
    static let lidMaxDuration: TimeInterval = 12 * 3600

    private static let lidKey = "keepAwakeLidClosed"
    private static let lastKey = "keepAwakeLastOption"
    /// Saved before setting the override and removed once it's cleared, so a crash can be recovered from.
    private static let markerKey = "sleepOverrideSet"

    private let isSample: Bool
    private var assertion: IOPMAssertionID = 0
    private var ticker: Timer?
    private var expiry: Timer?
    private var lidWanted = false        // the override state last sent to pmset
    private var lidGeneration = 0        // cancels a pending sleep-after-restore when things change
    private var lidSince: Date?          // when this Keep awake session first set the override
    private var lidCapped = false        // hit lidMaxDuration; lifted when Keep awake restarts
    private var lowBattery = false
    private var activity: NSObjectProtocol?   // keeps App Nap from delaying timers while running
    private var observers: [Any] = []

    private init() {
        isSample = false
        lidPreferred = UserDefaults.standard.bool(forKey: Self.lidKey)
        let recover = UserDefaults.standard.bool(forKey: Self.markerKey)
        SleepOverride.async({ SleepOverride.ruleWorks() }) { [weak self] ok in
            guard let self else { return }
            self.lidReady = ok
            if !ok { self.savePreference(false) }
        }
        if recover { clearOverride() }

        // Re-check the safety limits as soon as power or heat changes, not just on the next tick.
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in KeepAwake.shared.apply() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in Task { @MainActor in KeepAwake.shared.apply() } })
    }

    /// A stand-in for snapshots: shows the given state, touches nothing.
    init(sample option: AwakeOption?, lid: Bool) {
        isSample = true
        self.option = option
        if case .minutes(let m) = option { until = Date().addingTimeInterval(Double(m) * 60 - 780) }
        lastActivity = [.claude: Date().addingTimeInterval(-90), .codex: Date().addingTimeInterval(-3 * 3600)]
        openSessions = [.claude: 3, .codex: 1]
        workingSessions = [.claude: 2]
        lidPreferred = lid
        lidReady = lid
        lidActive = lid && option != nil
    }

    var lastOption: AwakeOption {
        UserDefaults.standard.string(forKey: Self.lastKey).flatMap(AwakeOption.init(key:)) ?? .agents
    }

    func isWorking(_ provider: Provider) -> Bool {
        lastActivity[provider].map { Date().timeIntervalSince($0) < AgentActivity.grace } ?? false
    }

    var workingAgents: [Provider] { Provider.allCases.filter(isWorking) }

    /// How many of an agent's sessions are working: at least 1 while it counts as working.
    func workingCount(_ provider: Provider) -> Int {
        isWorking(provider) ? max(workingSessions[provider] ?? 0, 1) : 0
    }

    /// Who's working, by session: "Claude", "2 Claude sessions", "Claude and 3 Codex sessions".
    var workingPhrase: String {
        workingAgents.map { p in
            let n = workingCount(p)
            return n == 1 ? p.name : "\(n) \(p.name) sessions"
        }.joined(separator: " and ")
    }

    private func scanActivity() {
        let scan = AgentActivity.scan()
        lastActivity = scan.latest
        workingSessions = scan.working
        openSessions = OpenSessions.count()
    }
    var agentsWorking: Bool { !workingAgents.isEmpty }

    /// Re-reads agent activity, e.g. when the panel opens, so the logos on the button are current.
    func refreshActivity() {
        guard !isSample else { return }
        scanActivity()
        apply()
    }

    /// Whether the Mac is being kept awake right now.
    var engaged: Bool {
        switch option {
        case nil: false
        case .agents: agentsWorking
        default: true
        }
    }

    func toggle(_ new: AwakeOption) { option == new ? stop() : start(new) }

    func start(_ new: AwakeOption) {
        option = new
        lidCapped = false
        lidSince = nil
        // A background menu bar app gets App Napped, which delays its timers by minutes. That would
        // starve the watchdog's heartbeat (and the expiry and activity checks), so opt out while running.
        if activity == nil, !isSample {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Keep awake")
        }
        UserDefaults.standard.set(new.key, forKey: Self.lastKey)
        expiry?.invalidate()
        expiry = nil
        until = nil
        if case .minutes(let m) = new {
            let end = Date().addingTimeInterval(Double(m) * 60)
            until = end
            expiry = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            }
        }
        if ticker == nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    func stop() {
        option = nil
        until = nil
        expiry?.invalidate()
        expiry = nil
        ticker?.invalidate()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        lidSince = nil
        apply()
    }

    func setLidPreferred(_ on: Bool) {
        lidFailed = false
        guard on, !lidReady else {
            savePreference(on)
            apply()
            return
        }
        // First use: install the sudoers rule. The password dialog is attached to the active app, and
        // Gauge (a menu bar app) usually isn't, so bring it forward or the dialog can open behind others.
        lidBusy = true
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let installed = SleepOverride.installRule()   // false if the dialog was cancelled
            let works = installed && SleepOverride.sync { SleepOverride.ruleWorks() }
            Task { @MainActor in
                self.lidBusy = false
                self.lidReady = works
                self.lidFailed = installed && !works
                self.savePreference(works)
                self.apply()
            }
        }
    }

    /// Clears the override before the app exits. Runs synchronously: nothing scheduled survives quitting.
    func restoreForQuit() {
        guard !isSample, lidWanted || UserDefaults.standard.bool(forKey: Self.markerKey) else { return }
        lidWanted = false
        if SleepOverride.sync({ SleepOverride.clear() }) {
            UserDefaults.standard.set(false, forKey: Self.markerKey)
            Watchdog.disarm()
            // Quitting with the lid shut (logout, pkill) would otherwise leave the Mac running: the watchdog
            // stands down once disarmed. Same retries as sleepIfLidClosed, but blocking, since nothing
            // scheduled runs after quit.
            for _ in 0..<6 where Lid.isClosed {
                if Lid.closingSleeps, Lid.sleepNow() { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    func status(now: Date) -> String {
        switch option {
        case nil:
            return "The Mac follows its normal energy rules"
        case .agents:
            let working = workingAgents
            if working.isEmpty { return "Waiting for Claude or Codex to start working" }
            let several = working.map(workingCount).reduce(0, +) > 1
            return "Awake while \(workingPhrase) \(several ? "are" : "is") working"
        case .minutes:
            guard let until else { return "" }
            return "Awake until \(clock(until.timeIntervalSince1970, from: now)) · \(countdown(to: until.timeIntervalSince1970, from: now)) left"
        case .forever:
            return "Awake until you turn it off"
        }
    }

    /// One-word status for the collapsed header, or nil when off.
    func shortStatus(now: Date) -> String? {
        switch option {
        case nil: return nil
        case .agents:
            let working = workingAgents
            let total = working.map(workingCount).reduce(0, +)
            if working.isEmpty { return "On · waiting for agents" }
            return total > working.count ? "On · \(total) sessions working"
                : "On · \(working.map(\.name).joined(separator: " and ")) working"
        case .minutes: return until.map { "On · \(countdown(to: $0.timeIntervalSince1970, from: now)) left" }
        case .forever: return "On"
        }
    }

    /// The caption under the lid switch, and whether it's a warning.
    var lidCaption: (text: String, warning: Bool) {
        if lidBusy { return ("Waiting for the administrator password…", false) }
        if lidFailed { return ("Couldn't set up permission. Try again", true) }
        if !lidReady { return ("Will ask for the administrator password once", false) }
        if lidPreferred, option != nil, let lidPause { return (lidPause, true) }
        if lidActive {
            // Only a warning on battery: plugged in, a closed lid that stays awake costs nothing.
            if Battery.read()?.onBattery == true {
                return ("Sleep is off on battery. Stops at \(Self.lowBatteryPercent)%", true)
            }
            return ("Sleep is fully off, even with the lid closed", false)
        }
        return lidPreferred ? ("Applied whenever Keep awake is on", false) : ("Ready. Turns on without a password", false)
    }

    // MARK: Applying

    private func refresh() {
        if option == .agents { scanActivity() }
        if lidWanted, !Watchdog.beat() {
            // The watchdog cleared the override while Gauge wasn't responding. Start over cleanly.
            lidWanted = false
            lidActive = false
            UserDefaults.standard.set(false, forKey: Self.markerKey)
        }
        apply()
    }

    /// Lifts the lid override on low battery, heat, or after 12 hours. Hysteresis on the battery
    /// keeps it from flapping around the threshold.
    private func checkLimits() {
        if let battery = Battery.read() {
            if battery.onBattery, battery.percent < Self.lowBatteryPercent { lowBattery = true }
            if !battery.onBattery || battery.percent >= Self.recoveredBatteryPercent { lowBattery = false }
        } else {
            lowBattery = false
        }
        if let lidSince, Date().timeIntervalSince(lidSince) >= Self.lidMaxDuration { lidCapped = true }
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue

        if lowBattery {
            lidPause = "Paused: battery at \(Battery.read()?.percent ?? Self.lowBatteryPercent)%"
        } else if hot {
            lidPause = "Paused: the Mac is running hot"
        } else if lidCapped {
            lidPause = "Paused after 12 hours. Restart Keep awake to resume"
        } else {
            lidPause = nil
        }
    }

    fileprivate func apply() {
        guard !isSample else { return }
        checkLimits()
        let on = engaged
        if on, assertion == 0 {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Gauge: Keep awake" as CFString, &id) == kIOReturnSuccess {
                assertion = id
            }
        } else if !on, assertion != 0 {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
        setLid(on && lidPreferred && lidReady && lidPause == nil)
    }

    private func setLid(_ on: Bool) {
        guard on != lidWanted else { return }
        if on { setOverride() } else { clearOverride() }
    }

    private func setOverride() {
        lidWanted = true
        lidGeneration += 1
        // Saved, and the watchdog armed, before the call: quitting, crashing or hanging before it
        // answers must not leave an override nobody will clear.
        UserDefaults.standard.set(true, forKey: Self.markerKey)
        Watchdog.arm()
        SleepOverride.async({ SleepOverride.set(true) }) { [weak self] ok in
            guard let self, self.lidWanted else { return }
            if ok {
                self.lidActive = true
                if self.lidSince == nil { self.lidSince = Date() }
            } else {
                // The rule stopped working: turn the feature off and say so.
                self.lidReady = false
                self.lidFailed = true
                self.savePreference(false)
                self.clearOverride()
            }
        }
    }

    private func clearOverride() {
        lidWanted = false
        lidGeneration += 1
        let generation = lidGeneration
        SleepOverride.async({ SleepOverride.clear() }) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.overrideCleared(generation)
                return
            }
            self.lidReady = false
            self.savePreference(false)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = SleepOverride.sync { SleepOverride.clearAsAdmin() }
                Task { @MainActor in if ok { self.overrideCleared(generation) } }
            }
        }
    }

    private func overrideCleared(_ generation: Int) {
        guard !lidWanted else { return }   // a newer "on" is already on its way
        lidActive = false
        UserDefaults.standard.set(false, forKey: Self.markerKey)
        Watchdog.disarm()
        sleepIfLidClosed(generation: generation)
    }

    /// Clearing the override doesn't make macOS look at the lid again: it only checks when the lid opens
    /// or closes. If the lid was shut meanwhile, the Mac would stay awake until the battery ran out, so do
    /// the sleep closing it would have caused. powerd takes a moment to pick up the change, hence retries.
    private func sleepIfLidClosed(generation: Int, attempts: Int = 10) {
        // Keep awake itself may still be on (e.g. paused for low battery): its idle assertion doesn't
        // stop lid sleep, so only a newer override (a new generation) cancels this.
        guard attempts > 0, generation == lidGeneration, !lidWanted, Lid.isClosed else { return }
        if Lid.closingSleeps, Lid.sleepNow() { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            self?.sleepIfLidClosed(generation: generation, attempts: attempts - 1)
        }
    }

    private func savePreference(_ on: Bool) {
        lidPreferred = on
        UserDefaults.standard.set(on, forKey: Self.lidKey)
    }
}

// MARK: - Formatting

func countdown(to epoch: Double, from now: Date) -> String {
    let s = Int(epoch - now.timeIntervalSince1970)
    if s <= 0 { return "now" }
    if s < 3600 { return "\(max(s / 60, 1))m" }
    if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
    return "\(s / 86400)d \((s % 86400) / 3600)h"
}

func clock(_ epoch: Double, from now: Date) -> String {
    let date = Date(timeIntervalSince1970: epoch)
    if Calendar.current.isDate(date, inSameDayAs: now) {
        return date.formatted(date: .omitted, time: .shortened)
    }
    return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}

func ago(minutes m: Int) -> String {
    if m < 1 { return "Updated just now" }
    if m < 60 { return "Updated \(m)m ago" }
    if m < 1440 { return "Updated \(m / 60)h ago" }
    return "Updated \(m / 1440)d ago"
}

// MARK: - Palette
//
// Each provider gets its own hue so the two sections are told apart at a glance ("fill" for bars and
// icons, "ink" a deeper/lighter variant readable as small text). Status colours (amber, red) only appear
// when something needs attention. Neutrals are macOS system colours, matching native menu bar panels.

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

struct Palette {
    let scheme: ColorScheme
    private var dark: Bool { scheme == .dark }
    private func pick(_ light: UInt32, _ dark: UInt32) -> Color { Color(hex: self.dark ? dark : light) }
    private func system(_ c: NSColor) -> Color { Color(nsColor: c) }

    func fill(_ p: Provider) -> Color {
        p == .claude ? pick(0xC96442, 0xE0896A)   // clay
                     : Color(hex: 0x607CFF)       // Codex blue, the same in light and dark
    }
    func ink(_ p: Provider) -> Color {
        p == .claude ? pick(0xA34A2C, 0xEFA48A)
                     : Color(hex: 0x607CFF)
    }

    var text: Color { system(.labelColor) }
    var muted: Color { system(.secondaryLabelColor) }
    var faint: Color { system(.tertiaryLabelColor) }
    var track: Color { system(.quaternaryLabelColor) }   // empty part of a bar
    var marker: Color { system(.secondaryLabelColor) }   // pace tick
    var divider: Color { system(.separatorColor) }

    var warning: Color { pick(0x9A6410, 0xF0B44C) }   // amber: ≥70% used, above pace, stale data
    var critical: Color { pick(0xCC2F38, 0xFF6B6B) }  // red: ≥90% used
    var fresh: Color { pick(0x3A9A62, 0x5CC48C) }     // data is current

    /// Colour for a usage percentage as text: neutral until it needs attention.
    func status(_ pct: Int) -> Color? {
        pct >= 90 ? critical : pct >= 70 ? warning : nil
    }
    /// Bar colour: the provider's own hue until it's nearly full.
    func bar(_ pct: Int, _ p: Provider) -> Color {
        pct >= 90 ? critical : fill(p)
    }
}

/// The frosted "menu" material native menus and menu bar panels sit on.
struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Snapshots can't draw AppKit views, so they get a flat stand-in background.
var renderingSnapshot = false

// MARK: - Menu bar label

enum MenuBarMode: String, CaseIterable, Identifiable {
    case both, highest, lowest, claude, codex
    var id: String { rawValue }
    var label: String {
        switch self {
        case .both: "Both"
        case .highest: "Highest"
        case .lowest: "Lowest"
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

struct MenuBarItem {
    let provider: Provider?    // draw this provider's gauge icon, or nil for a plain usage ring
    let fraction: Double
    let text: String
}

/// A mark after the menu bar readout while Keep awake is on.
enum MenuBarBadge {
    case awake        // a cup: idle sleep is held off
    case lid          // an open laptop: sleep is fully off, closing the lid won't sleep
}

/// An open laptop seen from the front at three-quarters, transcribed from laptop-menu-bar.svg
/// (a 28×18 viewBox, y down): an outlined screen and base, and a filled keyboard.
func drawLaptopOutline(in r: NSRect) {
    let minX: CGFloat = -0.1, maxX: CGFloat = 28.3, minY: CGFloat = 0.85, maxY: CGFloat = 13.95
    let scale = min(r.width / (maxX - minX), r.height / (maxY - minY))
    let ox = r.midX - (maxX - minX) * scale / 2, oy = r.midY - (maxY - minY) * scale / 2
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: ox + (x - minX) * scale, y: oy + (maxY - y) * scale) }

    let body = NSBezierPath()
    body.windingRule = .evenOdd
    // Outer edge of screen and base
    body.move(to: p(2.1, 3.2))
    body.curve(to: p(3.1, 1), controlPoint1: p(1.285, 2.352), controlPoint2: p(1.924, 0.943))
    body.line(to: p(21.7, 1))
    body.curve(to: p(23.4, 1.9), controlPoint1: p(22.4, 1), controlPoint2: p(23.0, 1.3))
    body.line(to: p(27.6, 7.4))
    body.curve(to: p(27.2, 9.8), controlPoint1: p(28.2, 8.2), controlPoint2: p(28.0, 9.2))
    body.line(to: p(23.1, 13.1))
    body.curve(to: p(21.0, 13.8), controlPoint1: p(22.5, 13.6), controlPoint2: p(21.8, 13.8))
    body.line(to: p(1.5, 13.8))
    body.curve(to: p(0.8, 11.2), controlPoint1: p(0, 13.8), controlPoint2: p(-0.5, 11.9))
    body.line(to: p(6.6, 8.1))
    body.close()
    // Screen opening
    body.move(to: p(3.8, 2.3))
    body.line(to: p(8.8, 7.8))
    body.line(to: p(25.8, 7.8))
    body.line(to: p(22.3, 2.8))
    body.curve(to: p(21.5, 2.3), controlPoint1: p(22.1, 2.5), controlPoint2: p(21.9, 2.3))
    body.close()
    // Base opening
    body.move(to: p(8.6, 9.1))
    body.line(to: p(1.9, 12.5))
    body.line(to: p(21, 12.5))
    body.curve(to: p(22.3, 12.1), controlPoint1: p(21.5, 12.5), controlPoint2: p(21.9, 12.4))
    body.line(to: p(26.1, 9.1))
    body.close()
    body.fill()

    let keyboard = NSBezierPath()
    keyboard.move(to: p(9.5, 9.7))
    keyboard.line(to: p(23.5, 9.7))
    keyboard.line(to: p(21, 11.7))
    keyboard.line(to: p(5.8, 11.7))
    keyboard.close()
    keyboard.lineWidth = 0.3 * scale
    keyboard.lineJoinStyle = .round
    keyboard.fill()
    keyboard.stroke()
}

/// Draws the whole label into one template image — reliable in the menu bar, and follows its colour.
func menuBarImage(_ items: [MenuBarItem], badge: MenuBarBadge? = nil) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let icon: CGFloat = 18, gap: CGFloat = 4, spacing: CGFloat = 9, height: CGFloat = 18

    let widths = items.map { ($0.text as NSString).size(withAttributes: attrs).width }
    // Both badges share one width, so switching between them doesn't shift the label.
    let badgeWidthPt: CGFloat = 16
    let cup = badge == .awake
        ? NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        : nil
    let badgeSize: CGFloat? = switch badge {
    case .awake, .lid: badgeWidthPt
    case nil: nil
    }
    let badgeWidth = badgeSize.map { spacing - 3 + $0 } ?? 0
    let total = widths.map { icon + gap + $0 }.reduce(0, +)
        + spacing * CGFloat(max(items.count - 1, 0)) + badgeWidth

    let image = NSImage(size: NSSize(width: ceil(max(total, 1)), height: height), flipped: false) { _ in
        var x: CGFloat = 0
        for (item, width) in zip(items, widths) {
            let iconRect = NSRect(x: x, y: (height - icon) / 2, width: icon, height: icon)
            if let provider = item.provider {
                drawProviderIcon(provider, in: iconRect, fraction: item.fraction)
            } else {
                drawRing(in: iconRect, fraction: item.fraction)
            }
            x += icon + gap
            let textHeight = (item.text as NSString).size(withAttributes: attrs).height
            (item.text as NSString).draw(at: NSPoint(x: x, y: (height - textHeight) / 2), withAttributes: attrs)
            x += width + spacing
        }
        x -= 3
        // The badge is a quieter companion to the readout, so it's drawn partly transparent.
        let badgeAlpha: CGFloat = 0.55
        if let cup {
            let h = cup.size.height * badgeWidthPt / cup.size.width
            cup.draw(in: NSRect(x: x, y: (height - h) / 2, width: badgeWidthPt, height: h),
                     from: .zero, operation: .sourceOver, fraction: badgeAlpha)
        } else if badge == .lid, let cg = NSGraphicsContext.current?.cgContext {
            // One layer, so the base's fill and stroke don't double up where they overlap.
            cg.setAlpha(badgeAlpha)
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            NSColor.black.set()
            drawLaptopOutline(in: NSRect(x: x, y: 0, width: badgeWidthPt, height: height))
            cg.endTransparencyLayer()
            cg.setAlpha(1)
        }
        return true
    }
    image.isTemplate = true
    return image
}

/// A small ring that fills clockwise with usage.
func drawRing(in rect: NSRect, fraction: Double) {
    let line: CGFloat = 2
    let circle = rect.insetBy(dx: line / 2 + 0.5, dy: line / 2 + 0.5)

    let track = NSBezierPath(ovalIn: circle)
    track.lineWidth = line
    NSColor.black.withAlphaComponent(0.3).setStroke()
    track.stroke()

    let f = min(max(fraction, 0), 1)
    guard f > 0 else { return }
    let arc = NSBezierPath()
    arc.appendArc(withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2,
                  startAngle: 90, endAngle: 90 - 360 * f, clockwise: true)
    arc.lineWidth = line
    arc.lineCapStyle = .round
    NSColor.black.setStroke()
    arc.stroke()
}

/// A provider logo inside a gauge dial: a 270° track open at the bottom whose arc fills with usage.
func drawProviderIcon(_ provider: Provider, in rect: NSRect, fraction: Double) {
    let unit = rect.width / 24    // the design is drawn on a 24-unit grid (icon/*.svg)
    let center = NSPoint(x: rect.midX, y: rect.midY), radius = 10.8 * unit

    let track = NSBezierPath()
    track.appendArc(withCenter: center, radius: radius, startAngle: 225, endAngle: -45, clockwise: true)
    track.lineWidth = 1.7 * unit
    track.lineCapStyle = .round
    NSColor.black.withAlphaComponent(0.35).setStroke()
    track.stroke()

    let f = min(max(fraction, 0), 1)
    if f > 0 {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 225, endAngle: 225 - 270 * f, clockwise: true)
        arc.lineWidth = 2.4 * unit
        arc.lineCapStyle = .round
        NSColor.black.setStroke()
        arc.stroke()
    }
    provider.logo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.75)    // toned down so the dial leads
}

/// The provider's gauge icon as a template image, for SwiftUI.
func providerIcon(_ provider: Provider, fraction: Double, size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        drawProviderIcon(provider, in: rect, fraction: fraction)
        return true
    }
    image.isTemplate = true
    return image
}

/// The provider's logo alone, without the dial, as a template image for SwiftUI.
func providerLogo(_ provider: Provider, size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        // The logo sits inside the dial's 24-unit grid; without the dial, enlarge it to fill the space.
        // Both logos are the same width, but Codex is round and Claude is wide and short, so Codex is
        // drawn smaller to look the same size.
        let grow: CGFloat = provider == .codex ? 0.12 : 0.2
        provider.logo.draw(in: rect.insetBy(dx: -rect.width * grow, dy: -rect.height * grow))
        return true
    }
    image.isTemplate = true
    return image
}

@MainActor
func menuBarItems(store: UsageStore, mode: MenuBarMode) -> [MenuBarItem] {
    func item(_ p: Provider, icon: Bool) -> MenuBarItem {
        let pct = store.tightest(p)
        return MenuBarItem(provider: icon ? p : nil, fraction: Double(pct ?? 0) / 100, text: pct.map { "\($0)%" } ?? "–")
    }
    func ring(_ p: Provider) -> MenuBarItem { item(p, icon: false) }
    let available = store.providersWithData
    switch mode {
    case .claude: return [ring(.claude)]
    case .codex: return [ring(.codex)]
    case .highest, .lowest:
        let byUsage: (Provider, Provider) -> Bool = { (store.tightest($0) ?? 0) < (store.tightest($1) ?? 0) }
        let pick = (mode == .highest ? available.max(by: byUsage) : available.min(by: byUsage)) ?? .claude
        // Which provider this is changes as usage moves, so show its gauge icon to say which one it is.
        return [item(pick, icon: true)]
    case .both:
        // With two numbers side by side, label each with its provider's gauge icon instead of a plain ring.
        let shown = available.isEmpty ? [Provider.claude] : available
        if shown.count == 1 { return [ring(shown[0])] }
        return shown.map { item($0, icon: true) }
    }
}

// MARK: - Views

struct UsageBar: View {
    let fraction: Double
    let pace: Double?
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme: scheme)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.track)
                Capsule()
                    .fill(tint)
                    // Usage can exceed 100%; the text shows the real number, the bar stops at full.
                    .frame(width: fraction > 0 ? max(geo.size.width * min(fraction, 1), 6) : 0)
                if let pace {
                    // Where usage would be at an even pace through the window.
                    Capsule()
                        .fill(palette.marker)
                        .frame(width: 2, height: 12)
                        .offset(x: geo.size.width * pace - 1)
                }
            }
        }
        .frame(height: 6)
        .padding(.vertical, 3)
    }
}

struct LimitRow: View {
    let limit: Limit
    let provider: Provider
    @ObservedObject var store: UsageStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pct = store.used(limit)
        let pace = store.elapsed(limit)
        let palette = Palette(scheme: scheme)

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(limit.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.text)
                    Text(limit.subtitle).font(.system(size: 11)).foregroundStyle(palette.muted)
                }
                Spacer()
                (Text("\(pct)").font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundColor(palette.status(pct) ?? palette.text)
                 + Text("%").font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(palette.status(pct) ?? palette.muted))
                    .monospacedDigit()
            }

            UsageBar(fraction: Double(pct) / 100, pace: pace, tint: palette.bar(pct, provider))

            HStack(spacing: 4) {
                if limit.resetsAt > store.now.timeIntervalSince1970 {
                    Text("Resets \(clock(limit.resetsAt, from: store.now))")
                    Text("·").foregroundStyle(palette.faint)
                    Text("in \(countdown(to: limit.resetsAt, from: store.now))")
                } else {
                    Text("Reset — fresh window")
                }
                Spacer()
                if let pace, Double(pct) > pace * 100 + 10 {
                    Label("Above pace", systemImage: "arrow.up.right")
                        .foregroundStyle(palette.warning)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(palette.muted)
            .monospacedDigit()
        }
    }
}

struct ProviderSection: View {
    let provider: Provider
    @ObservedObject var store: UsageStore
    @ObservedObject var awake: KeepAwake
    @Environment(\.colorScheme) private var scheme

    /// "3 open · 2 working", or nil when there are no sessions to speak of.
    private var sessions: (text: String, help: String)? {
        let open = awake.openSessions[provider] ?? 0
        let working = awake.workingCount(provider)
        guard open > 0 || working > 0 else { return nil }
        let text = [open > 0 ? "\(open) open" : nil, working > 0 ? "\(working) working" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let sessions = open == 1 ? "1 \(provider.app) session" : "\(open) \(provider.app) sessions"
        let help = "\(sessions) open in a terminal. \(working) worked in the last 10 minutes, "
            + "which keeps the Mac awake when Keep awake is set to While agents work."
        return (text, help)
    }

    var body: some View {
        let usage = store.usage[provider]
        let palette = Palette(scheme: scheme)

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 6) {
                Image(nsImage: providerIcon(provider, fraction: Double(store.tightest(provider) ?? 0) / 100, size: 24))
                    .renderingMode(.template)
                    .foregroundStyle(palette.fill(provider))
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)    // the provider name follows
                Text(provider.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.text)
                if let plan = usage?.plan {
                    Text(plan).font(.system(size: 11)).foregroundStyle(palette.muted)
                }
                Spacer()
                if let model = usage?.model {
                    Text(model)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.ink(provider))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(palette.fill(provider).opacity(scheme == .dark ? 0.22 : 0.16), in: Capsule())
                }
            }

            if let limits = usage?.limits, !limits.isEmpty {
                ForEach(limits) { LimitRow(limit: $0, provider: provider, store: store) }
            } else {
                Text("No data yet. Send a message in \(provider.app) and it'll show up here.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Freshness + link to the provider's own usage page
            HStack(spacing: 5) {
                if let m = store.minutesSinceUpdate(provider) {
                    let stale = m >= 30
                    Circle().fill(stale ? palette.warning : palette.fresh).frame(width: 6, height: 6)
                    // The hint makes room for the session count: with a session open, it's less needed.
                    Text(stale && sessions == nil ? "\(ago(minutes: m)) · open \(provider.app) to refresh" : ago(minutes: m))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let sessions {
                    Text(sessions.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .help(sessions.help)
                }
                if renderingSnapshot {
                    Image(systemName: "arrow.up.forward.app")
                } else {
                    Button {
                        NSWorkspace.shared.open(provider.usageURL)
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderless)
                    .help("Open \(provider.name) usage page")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(palette.muted)
        }
    }
}

/// A pill button: the keep awake durations.
struct Chip: View {
    /// An icon shown after the label, in grey on a transparent background.
    struct Icon: Identifiable {
        let id: String
        let image: NSImage
    }

    let label: String
    var icons: [Icon] = []
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme: scheme)
        let face = HStack(spacing: 7) {
            Text(label)
            if !icons.isEmpty {
                HStack(spacing: 3) {
                    ForEach(icons) { icon in
                        Image(nsImage: icon.image)
                            .renderingMode(.template)
                            .foregroundStyle(palette.muted)
                            .frame(width: 18, height: 18)
                            .opacity(0.85)
                    }
                }
            }
        }
            .font(.system(size: 11, weight: selected ? .semibold : .medium))
            .foregroundStyle(palette.text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            // Selected: grey with a light wash and ring of the accent colour.
            .background(selected ? palette.text.opacity(0.12) : palette.track, in: Capsule())
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
            .overlay { if selected { Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1) } }
            .contentShape(Capsule())
        if renderingSnapshot {
            face
        } else {
            Button(action: action) { face }.buttonStyle(.plain)
        }
    }
}

/// A small switch, or a look-alike in snapshots (they can't draw AppKit controls).
struct PanelSwitch: View {
    let isOn: Bool
    let set: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if renderingSnapshot {
            Capsule().fill(isOn ? Color(nsColor: .controlAccentColor) : Palette(scheme: scheme).track)
                .frame(width: 26, height: 15)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(1.5).shadow(radius: 0.5)
                }
        } else {
            Toggle("", isOn: Binding(get: { isOn }, set: set))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

/// Collapsed by default to a single line, so it stays out of the way for people who don't use it.
struct KeepAwakeSection: View {
    @ObservedObject var awake: KeepAwake
    @ObservedObject var store: UsageStore
    @AppStorage("keepAwakeExpanded") private var expanded = false
    @Environment(\.colorScheme) private var scheme

    private var agentsHelp: String {
        let now = awake.agentsWorking ? "\(awake.workingPhrase) working now." : "Neither is working right now."
        return "Stay awake while Claude Code or Codex is working, and up to 10 minutes after. \(now)"
    }

    var body: some View {
        let palette = Palette(scheme: scheme)
        let caption = awake.lidCaption
        let open = expanded || renderingSnapshot
        let now = store.now
        // Each agent's logo on the button.
        let agentIcons = Provider.allCases.map { p in
            // Greyscale: the status line above says who's working.
            Chip.Icon(id: p.rawValue, image: providerLogo(p, size: 18))
        }

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Button { expanded.toggle() } label: {
                    HStack(alignment: open ? .firstTextBaseline : .center, spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.muted)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Keep awake").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.text)
                            if open {
                                Text(awake.status(now: now)).font(.system(size: 11)).foregroundStyle(palette.muted)
                                    .lineLimit(1)
                                    .monospacedDigit()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Hide Keep awake" : "Show Keep awake")

                if open {
                    PanelSwitch(isOn: awake.option != nil) { on in
                        on ? awake.start(awake.lastOption) : awake.stop()
                    }
                    .help("Start or stop keeping the Mac awake")
                } else if let short = awake.shortStatus(now: now) {
                    // Collapsed but running: still say so.
                    Text(short).font(.system(size: 11)).foregroundStyle(palette.muted).monospacedDigit()
                }
            }

            if open {
                VStack(spacing: 6) {
                    Chip(label: AwakeOption.agents.label, icons: agentIcons, selected: awake.option == .agents) {
                        awake.toggle(.agents)
                    }
                    .help(agentsHelp)
                    HStack(spacing: 6) {
                        ForEach(AwakeOption.timed) { option in
                            Chip(label: option.label, selected: awake.option == option) { awake.toggle(option) }
                        }
                    }
                }

                // An add-on to Keep awake: visible but dimmed and locked until Keep awake is on.
                let keepAwakeOn = awake.option != nil
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Keep going with the lid closed").font(.system(size: 12)).foregroundStyle(palette.text)
                        Text(keepAwakeOn ? caption.text : "Turn on Keep awake to use this").font(.system(size: 11))
                            .foregroundStyle(keepAwakeOn && caption.warning ? palette.warning : palette.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    PanelSwitch(isOn: awake.lidPreferred || awake.lidBusy) { awake.setLidPreferred($0) }
                        .disabled(awake.lidBusy || !keepAwakeOn)
                        .help(keepAwakeOn
                              ? "Turns sleep fully off while Keep awake is on, so closing the lid doesn't stop your agents"
                              : "Turn on Keep awake first")
                }
                .opacity(keepAwakeOn ? 1 : 0.45)
                .padding(.top, 2)
            }
        }
    }
}

struct UsageView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var awake: KeepAwake
    @AppStorage("menuBarMode") private var mode: MenuBarMode = .both
    @AppStorage("keepAwakeMenuBarIcon") private var keepAwakeIcon = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme: scheme)
        let divider = Rectangle().fill(palette.divider).frame(height: 1)

        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Provider.allCases.enumerated()), id: \.element) { index, provider in
                if index > 0 { divider.padding(.vertical, 14) }
                ProviderSection(provider: provider, store: store, awake: awake)
            }

            divider.padding(.vertical, 14)

            KeepAwakeSection(awake: awake, store: store)

            divider.padding(.vertical, 12)

            if renderingSnapshot { footerStandIn(palette) } else { footer(palette) }
        }
        .padding(16)
        .frame(width: 320)
        // Pinned to the top: when the panel shrinks (Keep awake collapsing), the window resizes a frame or
        // two after the content, which would otherwise sit centred in the old, taller window for a moment.
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            if renderingSnapshot { Color(nsColor: .windowBackgroundColor) } else { MenuMaterial() }
        }
        .onAppear { store.reload() }
        // Session counts and agent activity, kept current while the panel is open.
        .task {
            while !Task.isCancelled {
                awake.refreshActivity()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Snapshots can't draw AppKit controls (switch, pop-up menu), so they get look-alike shapes.
    private func footerStandIn(_ palette: Palette) -> some View {
        HStack(spacing: 10) {
            Text("Open at login")
            Capsule().fill(palette.track).frame(width: 26, height: 15)
                .overlay(alignment: .leading) { Circle().fill(.white).padding(1.5).shadow(radius: 0.5) }
            Spacer()
            Text("Menu bar")
            HStack(spacing: 4) {
                Text(mode.label).foregroundStyle(palette.text)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(palette.track, in: RoundedRectangle(cornerRadius: 4))
            Image(systemName: "power")
        }
        .font(.system(size: 11))
        .foregroundStyle(palette.muted)
    }

    private func footer(_ palette: Palette) -> some View {
            HStack(spacing: 10) {
                Toggle("Open at login", isOn: Binding(
                    get: { opensAtLogin },
                    set: { on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        opensAtLogin = SMAppService.mainApp.status == .enabled
                    }
                ))
                .toggleStyle(.switch)

                Spacer()

                Text("Menu bar")
                Menu {
                    Picker("Menu bar", selection: $mode) {
                        ForEach(MenuBarMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Divider()
                    // A cup while Keep awake is on, a laptop while sleep is fully off.
                    Toggle("Keep awake icon", isOn: $keepAwakeIcon)
                } label: {
                    Text(mode.label)
                }
                .fixedSize()
                .help("What the menu bar shows")

                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.borderless)
                    .help("Quit")
            }
            .controlSize(.mini)
            .font(.system(size: 11))
            .foregroundStyle(palette.muted)
    }
}

// MARK: - App

/// Makes sure the sleep override is cleared however Gauge quits: from the panel, at logout, or by a
/// plain `kill`/`pkill` (SIGTERM), which would otherwise end the process without any cleanup.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var terminateSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        terminateSignal = source
        // Start now, not when the panel first opens, so a leftover override from a crash is cleared.
        if !CommandLine.arguments.contains("--snapshot") { _ = KeepAwake.shared }
    }

    func applicationWillTerminate(_ notification: Notification) {
        KeepAwake.shared.restoreForQuit()
    }
}

@main
struct GaugeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = UsageStore()
    @ObservedObject private var awake = KeepAwake.shared
    @AppStorage("menuBarMode") private var mode: MenuBarMode = .both
    @AppStorage("keepAwakeMenuBarIcon") private var keepAwakeIcon = true

    init() {
        let args = CommandLine.arguments
        // For the watchdog and tests/keep-awake.sh: exit 0 if an external display is connected, else 1.
        if args.contains("--external-display") { exit(Lid.externalDisplay ? 0 : 1) }
        // For tests/keep-awake.sh: when an agent last worked, as Unix time (0 if not within the grace period).
        if args.contains("--agent-activity") {
            print(Int(AgentActivity.scan().latest.values.max()?.timeIntervalSince1970 ?? 0))
            exit(0)
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            let dark = args.dropFirst(i + 2).first == "dark"
            DispatchQueue.main.async { Self.snapshot(to: path, dark: dark) }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            UsageView(store: store, awake: KeepAwake.shared)
        } label: {
            // A laptop while sleep is fully off (lid closed won't sleep), a cup while Keep awake holds off
            // idle sleep, so neither is left on by accident. Can be hidden from the Menu bar menu.
            Image(nsImage: menuBarImage(menuBarItems(store: store, mode: mode),
                                        badge: !keepAwakeIcon ? nil : awake.lidActive ? .lid : awake.engaged ? .awake : nil))
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    static func snapshot(to path: String, dark: Bool) {
        renderingSnapshot = true
        let now = Date().timeIntervalSince1970
        let store = UsageStore(sample: [
            .claude: ProviderUsage(model: "Opus 5.5", plan: nil, limits: [
                Limit(id: "session", usedPercent: 34, resetsAt: now + 100 * 60, duration: 5 * 3600),
                Limit(id: "weekly", usedPercent: 82, resetsAt: now + 2 * 86400 + 3 * 3600, duration: 7 * 86400),
            ], updatedAt: now - 120),
            .codex: ProviderUsage(model: "gpt-6.3-astra", plan: "Plus", limits: [
                Limit(id: "session", usedPercent: 37, resetsAt: now + 4 * 3600, duration: 5 * 3600),
                Limit(id: "weekly", usedPercent: 1, resetsAt: now + 6 * 86400, duration: 7 * 86400),
            ], updatedAt: now - 50 * 60),
        ])

        func png(_ image: NSImage?, _ out: String) {
            if let tiff = image?.tiffRepresentation,
               let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
        }

        let view = UsageView(store: store, awake: KeepAwake(sample: .agents, lid: true))
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        png(renderer.nsImage, path)

        // Menu bar label in each mode, stacked, on a light strip.
        let labels = VStack(alignment: .leading, spacing: 6) {
            ForEach(MenuBarMode.allCases) { m in
                HStack {
                    Text(m.label).font(.caption).frame(width: 60, alignment: .leading)
                    Image(nsImage: menuBarImage(menuBarItems(store: store, mode: m)))
                }
            }
            ForEach([("Awake", MenuBarBadge.awake), ("Lid", .lid)], id: \.0) { label, badge in
                HStack {
                    Text(label).font(.caption).frame(width: 60, alignment: .leading)
                    Image(nsImage: menuBarImage(menuBarItems(store: store, mode: .both), badge: badge))
                }
            }
        }
        .padding(8)
        .background(Color.white)
        let labelRenderer = ImageRenderer(content: labels)
        labelRenderer.scale = 3
        png(labelRenderer.nsImage, path.replacingOccurrences(of: ".png", with: "-menubar.png"))
        exit(0)
    }
}
