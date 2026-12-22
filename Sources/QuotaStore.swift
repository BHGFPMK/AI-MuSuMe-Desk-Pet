import Foundation

// MARK: - Model

/// One usage limit of a provider, such as the 5-hour or the weekly window.
struct QuotaWindow: Equatable {
    let label: String
    /// Share of the window used when the provider reported it, 0…100.
    let usedPercent: Double
    let resetsAt: Date?

    /// Share left right now: once the reset time has passed the window is full again.
    func remainingPercent(now: Date) -> Double {
        if let resetsAt, resetsAt <= now {
            return 100
        }
        return max(0, min(100, 100 - usedPercent))
    }

    func isUsedUp(now: Date) -> Bool {
        QuotaLevel(remainingPercent: remainingPercent(now: now)) == .exhausted
    }
}

/// Usage of one provider, as last reported by its own tools.
struct ProviderQuota: Equatable {
    let agent: AgentKind
    let windows: [QuotaWindow]
    /// When the provider reported these numbers.
    let reportedAt: Date
    let plan: String?

    /// The 5-hour window decides how the pet looks. The weekly one only counts once it is used up, because nothing
    /// works until it resets; when both are used up, the later reset is the one to wait for.
    func moodWindow(now: Date) -> QuotaWindow? {
        let fiveHour = windows.first { $0.label == "5h" }
        guard let week = windows.first(where: { $0.label == "Week" }), week.isUsedUp(now: now) else {
            return fiveHour
        }
        if let fiveHour, fiveHour.isUsedUp(now: now),
           let fiveHourReset = fiveHour.resetsAt, let weekReset = week.resetsAt, fiveHourReset > weekReset {
            return fiveHour
        }
        return week
    }

    func level(now: Date) -> QuotaLevel {
        guard let window = moodWindow(now: now) else { return .normal }
        return QuotaLevel(remainingPercent: window.remainingPercent(now: now))
    }
}

enum QuotaLevel: Int, Comparable, CaseIterable {
    case normal
    /// Under 30% left: a sweat drop.
    case low
    /// Under 10% left: a red battery and slower breathing.
    case critical
    /// Nothing left: she dozes until the reset.
    case exhausted

    init(remainingPercent: Double) {
        if remainingPercent < 0.5 {
            self = .exhausted
        } else if remainingPercent < 10 {
            self = .critical
        } else if remainingPercent < 30 {
            self = .low
        } else {
            self = .normal
        }
    }

    static func < (lhs: QuotaLevel, rhs: QuotaLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What one pet shows about her provider's usage.
struct QuotaIndicator: Equatable {
    var level: QuotaLevel
    /// Time until the limit resets, shown while she sleeps (e.g. "1h 20m").
    var resetText: String?

    static let none = QuotaIndicator(level: .normal, resetText: nil)
}

enum QuotaFormat {
    static func duration(until date: Date, now: Date) -> String {
        let minutes = max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours == 0 ? "\(days)d" : "\(days)d \(restHours)h"
    }

    static func age(of date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 90 {
            return "just now"
        }
        return "\(duration(until: now, now: date)) ago"
    }

    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 10080: return "Week"
        case let m where m % 1440 == 0: return "\(m / 1440)d"
        case let m where m % 60 == 0: return "\(m / 60)h"
        default: return "\(minutes)m"
        }
    }
}

// MARK: - Store

/// Usage of every provider, read from what each provider's own tools already keep on this Mac.
/// No logins and no network: a provider without local data is simply shown as not connected.
final class QuotaStore {
    static let shared = QuotaStore()

    /// Latest numbers per provider (main thread).
    private(set) var quotas: [AgentKind: ProviderQuota] = [:]
    /// Why a provider has no numbers, for the menus (main thread).
    private(set) var statuses: [AgentKind: String] = [:]
    /// Forced levels from the Test menu, to preview the looks without using up a limit (main thread).
    private(set) var previewLevels: [AgentKind: QuotaLevel] = [:]
    var onChange: (() -> Void)?

    private let codex = CodexQuotaReader()
    private let claude = ClaudeQuotaReader()
    private let gemini = GeminiQuotaReader()
    /// One queue per provider: Claude may wait on a Keychain prompt and Gemini on its CLI, neither may hold up
    /// the others.
    private let queues: [AgentKind: DispatchQueue] = Dictionary(uniqueKeysWithValues: AgentKind.allCases.map {
        ($0, DispatchQueue(label: "ai-desk-pet.quota.\($0.rawValue)", qos: .utility))
    })
    private var inFlight = Set<AgentKind>()
    private var timer: Timer?
    /// Providers whose pets are switched off are not read at all (no Keychain prompt, no CLI runs).
    private var enabled = Set(Preferences.shared.enabledAgents)

    /// How often each source is looked at. The readers themselves decide when to actually fetch.
    private static let tickInterval: TimeInterval = 20

    func start() {
        guard timer == nil else { return }
        refresh(force: false)
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.refresh(force: false)
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Re-reads the sources; `force` skips the readers' own schedules (Refresh Usage in the menus).
    func refresh(force: Bool = true) {
        for agent in AgentKind.allCases where enabled.contains(agent) && !inFlight.contains(agent) {
            inFlight.insert(agent)
            queues[agent]?.async { [weak self] in
                guard let self else { return }
                let result: (ProviderQuota?, String?)
                switch agent {
                case .gpt:
                    let quota = self.codex.read()
                    result = (quota, quota == nil ? "No recent Codex usage found on this Mac" : nil)
                case .claude:
                    result = (self.claude.read(force: force), self.claude.status)
                case .gemini:
                    result = (self.gemini.read(force: force), self.gemini.status)
                }
                DispatchQueue.main.async {
                    self.inFlight.remove(agent)
                    self.apply(agent, quota: result.0, status: result.1)
                }
            }
        }
    }

    func setEnabledAgents(_ agents: [AgentKind]) {
        let now = Set(agents)
        let added = now.subtracting(enabled)
        enabled = now
        for agent in AgentKind.allCases where !now.contains(agent) {
            quotas.removeValue(forKey: agent)
            statuses.removeValue(forKey: agent)
            previewLevels.removeValue(forKey: agent)
        }
        onChange?()
        if !added.isEmpty {
            refresh(force: false)
        }
    }

    private func apply(_ agent: AgentKind, quota: ProviderQuota?, status: String?) {
        // A read that finished after her pet was switched off
        guard enabled.contains(agent) else { return }
        guard quotas[agent] != quota || statuses[agent] != status else { return }
        if quota == nil, let status {
            DebugLog.log("Usage \(agent.rawValue): \(status)")
        }
        quotas[agent] = quota
        statuses[agent] = status
        onChange?()
    }

    func setPreviewLevel(_ level: QuotaLevel?, for agent: AgentKind) {
        previewLevels[agent] = level
        onChange?()
    }

    func clearPreviews() {
        previewLevels.removeAll()
        onChange?()
    }

    /// What a pet should show right now.
    func indicator(for agent: AgentKind, now: Date = Date()) -> QuotaIndicator {
        if let preview = previewLevels[agent] {
            return QuotaIndicator(level: preview, resetText: preview == .exhausted ? "1h 20m" : nil)
        }
        guard let quota = quotas[agent], let window = quota.moodWindow(now: now) else {
            return .none
        }
        let level = QuotaLevel(remainingPercent: window.remainingPercent(now: now))
        var resetText: String?
        if level == .exhausted, let resetsAt = window.resetsAt {
            resetText = QuotaFormat.duration(until: resetsAt, now: now)
        }
        return QuotaIndicator(level: level, resetText: resetText)
    }

    /// One line per provider for the diagnostics report.
    func diagnosticsLines(now: Date = Date()) -> [String] {
        AgentKind.allCases.map { agent in
            guard enabled.contains(agent) else { return "quota \(agent.rawValue): off (pet switched off)" }
            guard let quota = quotas[agent] else {
                return "quota \(agent.rawValue): none (\(statuses[agent] ?? "-"))"
            }
            let windows = quota.windows.map { window in
                let reset = window.resetsAt.map { QuotaFormat.duration(until: $0, now: now) } ?? "-"
                return String(format: "%@ used %.0f%% left %.0f%% resets in %@",
                              window.label, window.usedPercent, window.remainingPercent(now: now), reset)
            }.joined(separator: "; ")
            return "quota \(agent.rawValue): \(windows) | reported \(QuotaFormat.age(of: quota.reportedAt, now: now))"
                + " plan=\(quota.plan ?? "-") level=\(quota.level(now: now)) status=\(statuses[agent] ?? "-")"
        }
    }
}

/// Dates in the providers' answers: with or without fractional seconds, any number of digits.
enum QuotaDate {
    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parse(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let seconds = number.doubleValue > 10_000_000_000 ? number.doubleValue / 1000 : number.doubleValue
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard let text = value as? String, !text.isEmpty else { return nil }
        // Drop the fractional seconds: precision below a second does not matter here
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return plain.date(from: trimmed)
    }
}

// MARK: - Claude

/// Claude: the usage endpoint behind Claude Code's own `/usage`, called with the login Claude Code keeps in the
/// macOS Keychain ("Claude Code-credentials"). Strictly read-only: the token is never refreshed here, since that
/// would replace Claude Code's own and sign it out. When it has expired we wait for Claude Code to renew it.
final class ClaudeQuotaReader {
    private(set) var status: String? = "Checking Claude usage…"

    private var token: String?
    private var tokenExpiry: Date?
    private var plan: String?
    private var keychainDeclined = false
    private var nextFetch = Date.distantPast
    private var nextKeychainRead = Date.distantPast
    private var last: ProviderQuota?

    private static let interval: TimeInterval = 180
    private static let keychainService = "Claude Code-credentials"
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    func read(force: Bool) -> ProviderQuota? {
        let now = Date()
        if force {
            keychainDeclined = false
            nextFetch = .distantPast
            nextKeychainRead = .distantPast
        }
        guard now >= nextFetch else { return last }
        nextFetch = now.addingTimeInterval(Self.interval)

        guard let token = currentToken(now: now) else { return last }
        switch fetch(token: token) {
        case .success(let quota):
            last = quota
            status = nil
        case .unauthorized:
            // Claude Code has probably renewed its login: read it again next time
            self.token = nil
            nextKeychainRead = .distantPast
            nextFetch = now.addingTimeInterval(60)
            status = "Claude Code's login was not accepted; it renews the next time Claude Code runs"
        case .rateLimited:
            nextFetch = now.addingTimeInterval(600)
        case .failed(let message):
            if last == nil {
                status = message
            }
        }
        return last
    }

    /// Claude Code's access token, from memory or (at most every 15 minutes) from the Keychain.
    private func currentToken(now: Date) -> String? {
        if let token, let expiry = tokenExpiry, expiry > now.addingTimeInterval(60) {
            return token
        }
        token = nil
        guard !keychainDeclined, now >= nextKeychainRead else { return nil }
        nextKeychainRead = now.addingTimeInterval(15 * 60)

        guard let data = credentialsData() else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String, !accessToken.isEmpty else {
            let keys = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys.sorted() ?? []
            DebugLog.log("Claude usage: saved login has keys \(keys)")
            status = "Claude Code's saved login has an unexpected format"
            return nil
        }
        plan = oauth["subscriptionType"] as? String
        let expiry = QuotaDate.parse(oauth["expiresAt"]) ?? now.addingTimeInterval(3600)
        guard expiry > now.addingTimeInterval(60) else {
            status = "Claude Code's login has expired; it renews the next time Claude Code runs"
            return nil
        }
        token = accessToken
        tokenExpiry = expiry
        return accessToken
    }

    private func credentialsData() -> Data? {
        // Claude Code creates and reads this item through Apple's `security` tool, so the item already trusts that
        // tool: reading through it shows no prompt. Asking the Keychain directly would prompt again after every
        // rebuild of this (ad-hoc signed) app, even after "Always Allow".
        switch readWithSecurityTool() {
        case .found(let data):
            return data
        case .notFound:
            return credentialsFile()
        case .failed:
            return readKeychainDirectly()
        }
    }

    private enum ToolResult {
        case found(Data)
        case notFound
        case failed
    }

    private func readWithSecurityTool() -> ToolResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", Self.keychainService, "-w"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failed
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        switch process.terminationStatus {
        case 0:
            // The password is printed followed by a newline
            var trimmed = data
            while let last = trimmed.last, last == 0x0A || last == 0x0D {
                trimmed.removeLast()
            }
            return trimmed.isEmpty ? .failed : .found(trimmed)
        case 44: // errSecItemNotFound
            return .notFound
        default:
            DebugLog.log("Claude usage: security tool exited with \(process.terminationStatus)")
            return .failed
        }
    }

    /// Claude Code on Linux-style setups keeps the same JSON in a file.
    private func credentialsFile() -> Data? {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: file) {
            return data
        }
        status = "Claude Code is not signed in on this Mac"
        return nil
    }

    private func readKeychainDirectly() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        if code != errSecSuccess {
            DebugLog.log("Claude usage: Keychain read status \(code)")
        }
        switch code {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return credentialsFile()
        case errSecUserCanceled, errSecAuthFailed:
            keychainDeclined = true
            status = "Keychain access was declined; choose Refresh Usage to be asked again"
            return nil
        default:
            status = "Could not read Claude Code's login (Keychain error \(code))"
            return nil
        }
    }

    private enum FetchResult {
        case success(ProviderQuota)
        case unauthorized
        case rateLimited
        case failed(String)
    }

    private func fetch(token: String) -> FetchResult {
        var request = URLRequest(url: Self.usageURL, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var outcome: FetchResult = .failed("Could not reach Claude")
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            if (response as? HTTPURLResponse)?.statusCode != 200 {
                DebugLog.log("Claude usage: HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                    + (error.map { " error \($0.localizedDescription)" } ?? ""))
            }
            guard let http = response as? HTTPURLResponse else {
                outcome = .failed("Could not reach Claude\(error.map { ": \($0.localizedDescription)" } ?? "")")
                return
            }
            switch http.statusCode {
            case 200:
                outcome = data.flatMap { self.parse($0) }.map { .success($0) }
                    ?? .failed("Claude's usage answer has an unexpected format")
            case 401, 403:
                outcome = .unauthorized
            case 429:
                outcome = .rateLimited
            default:
                outcome = .failed("Claude usage returned HTTP \(http.statusCode)")
            }
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return outcome
    }

    private func parse(_ data: Data) -> ProviderQuota? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            DebugLog.log("Claude usage: answer is not a JSON object (\(data.count) bytes)")
            return nil
        }
        var windows: [QuotaWindow] = []
        for (key, label) in [("five_hour", "5h"), ("seven_day", "Week")] {
            guard let window = object[key] as? [String: Any],
                  let used = (window["utilization"] as? NSNumber)?.doubleValue else { continue }
            windows.append(QuotaWindow(label: label, usedPercent: used, resetsAt: QuotaDate.parse(window["resets_at"])))
        }
        guard !windows.isEmpty else {
            DebugLog.log("Claude usage: no five_hour/seven_day in answer keys \(object.keys.sorted())")
            return nil
        }
        return ProviderQuota(agent: .claude, windows: windows, reportedAt: Date(), plan: plan)
    }
}

// MARK: - Gemini

/// Gemini: Antigravity's own command line tool, `agy usage --json`, which prints the account's limits.
/// Only the "Gemini Models" group is shown; the tool answers in about two seconds.
final class GeminiQuotaReader {
    private(set) var status: String? = "Checking Antigravity usage…"

    private var nextRun = Date.distantPast
    private var last: ProviderQuota?

    /// Each run costs about a third of a CPU second; the limits move slowly.
    private static let interval: TimeInterval = 360

    func read(force: Bool) -> ProviderQuota? {
        let now = Date()
        guard force || now >= nextRun else { return last }
        nextRun = now.addingTimeInterval(Self.interval)

        guard let binary = Self.binary() else {
            status = "Antigravity's command line tool (agy) is not installed"
            nextRun = now.addingTimeInterval(30 * 60)
            return last
        }
        guard let output = run(binary, arguments: ["usage", "--json"]) else {
            if last == nil {
                status = "Antigravity's usage could not be read"
            }
            return last
        }
        if let quota = parse(output) {
            last = quota
            status = nil
        } else if last == nil {
            status = "Antigravity did not report usage (signed in?)"
            nextRun = now.addingTimeInterval(15 * 60)
        }
        return last
    }

    private static func binary() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".gemini/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func run(_ binary: URL, arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return process.terminationStatus == 0 ? data : nil
    }

    private func parse(_ data: Data) -> ProviderQuota? {
        // Skip anything printed before the JSON (update notices and the like)
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let object = try? JSONSerialization.jsonObject(with: data[start...]) as? [String: Any],
              (object["status"] as? String) == "SUCCESS",
              let command = object["command"] as? [String: Any],
              let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else {
            return nil
        }
        let group = groups.first { ($0["name"] as? String)?.localizedCaseInsensitiveContains("gemini") == true }
            ?? groups.first
        guard let buckets = group?["buckets"] as? [[String: Any]] else { return nil }

        var windows: [QuotaWindow] = []
        for bucket in buckets {
            guard let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
            let window = (bucket["window"] as? String) ?? ""
            let label = window == "weekly" ? "Week" : (window.isEmpty ? (bucket["name"] as? String ?? "?") : window)
            windows.append(QuotaWindow(
                label: label,
                usedPercent: max(0, min(100, (1 - remaining) * 100)),
                resetsAt: QuotaDate.parse(bucket["reset_time"])
            ))
        }
        // 5-hour first, like the other providers
        windows.sort { ($0.label == "5h" ? 0 : 1) < ($1.label == "5h" ? 0 : 1) }
        guard !windows.isEmpty else { return nil }
        return ProviderQuota(agent: .gemini, windows: windows, reportedAt: Date(), plan: nil)
    }
}

// MARK: - Codex

/// Codex (CLI, IDE extension and the ChatGPT app's Codex mode) writes a `token_count` event with the account's
/// rate limits into its session log after every model response: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
/// The newest such event is the current usage. Logs can be tens of MB and a resumed session keeps writing to its
/// old file, so every recently changed file is searched from the end once, then only its new bytes are read.
final class CodexQuotaReader {
    private struct Snapshot {
        let timestamp: Date
        let quota: ProviderQuota
    }

    private struct FileState {
        var size: UInt64
        var scannedTo: UInt64
        var latest: Snapshot?
    }

    private var files: [String: FileState] = [:]
    private let marker = Data("\"rate_limits\":{".utf8)
    private let newline = UInt8(ascii: "\n")

    /// Older logs cannot hold anything current: the longest window is a week.
    private static let maxAge: TimeInterval = 8 * 24 * 3600
    private static let chunkSize = 1 << 20
    /// When first opening a log, give up looking back after this much: such a file holds no recent usage anyway.
    private static let maxBackwardScan: UInt64 = 32 << 20

    private var sessionsDirectory: URL {
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
        let home = env ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("sessions")
    }

    func read() -> ProviderQuota? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let cutoff = Date().addingTimeInterval(-Self.maxAge)
        var seen = Set<String>()
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  modified >= cutoff,
                  let size = values.fileSize.map(UInt64.init) else {
                continue
            }
            let path = url.path
            seen.insert(path)
            update(path: path, size: size)
        }
        files = files.filter { seen.contains($0.key) }

        let newest = files.values.compactMap(\.latest).max { $0.timestamp < $1.timestamp }
        return newest?.quota
    }

    /// Newest complete snapshot found, plus where to read again if the newest record was still being written.
    private struct ScanResult {
        var snapshot: Snapshot?
        var pendingOffset: UInt64?
    }

    private enum LineResult {
        case snapshot(Snapshot)
        case incomplete
        case invalid
    }

    private func update(path: String, size: UInt64) {
        var state = files[path]
        if let existing = state, size < existing.size {
            state = nil // rewritten: start over
        }
        if let existing = state, size == existing.size {
            return
        }
        let result = state.map { scanForward(path: path, from: $0.scannedTo, to: size) }
            ?? scanBackward(path: path, size: size)
        var updated = state ?? FileState(size: size, scannedTo: size, latest: nil)
        if let snapshot = result.snapshot {
            updated.latest = snapshot // later in the file, so newer
        }
        updated.size = size
        updated.scannedTo = result.pendingOffset ?? size
        files[path] = updated
    }

    /// Newest snapshot in the whole file, looking back from its end.
    private func scanBackward(path: String, size: UInt64) -> ScanResult {
        guard let handle = FileHandle(forReadingAtPath: path) else { return ScanResult() }
        defer { try? handle.close() }

        var result = ScanResult()
        var end = size
        let floor = size > Self.maxBackwardScan ? size - Self.maxBackwardScan : 0
        while end > floor {
            let start = max(floor, end > UInt64(Self.chunkSize) ? end - UInt64(Self.chunkSize) : 0)
            // Overlap by the marker length so a marker cut by the chunk edge is still found
            let readEnd = min(size, end + UInt64(marker.count))
            guard let chunk = read(handle, from: start, to: readEnd) else { return result }
            var searchEnd = chunk.endIndex
            while let range = chunk.range(of: marker, options: .backwards, in: chunk.startIndex..<searchEnd) {
                let offset = start + UInt64(range.lowerBound - chunk.startIndex)
                searchEnd = range.lowerBound
                guard offset < end || end == size else { continue } // seen in the previous chunk
                switch line(in: handle, around: offset, fileSize: size) {
                case .snapshot(let snapshot):
                    result.snapshot = snapshot
                    return result
                case .incomplete:
                    result.pendingOffset = min(result.pendingOffset ?? offset, offset)
                case .invalid:
                    break
                }
            }
            end = start
        }
        return result
    }

    /// Newest snapshot among the bytes appended since the previous read.
    private func scanForward(path: String, from: UInt64, to size: UInt64) -> ScanResult {
        guard let handle = FileHandle(forReadingAtPath: path) else { return ScanResult() }
        defer { try? handle.close() }

        var offsets: [UInt64] = []
        var start = from > UInt64(marker.count) ? from - UInt64(marker.count) : 0
        while start < size {
            let end = min(size, start + UInt64(Self.chunkSize))
            guard let chunk = read(handle, from: start, to: end) else { break }
            var searchStart = chunk.startIndex
            while let range = chunk.range(of: marker, in: searchStart..<chunk.endIndex) {
                let offset = start + UInt64(range.lowerBound - chunk.startIndex)
                if offset >= from || from == 0, offsets.last != offset {
                    offsets.append(offset)
                }
                searchStart = range.upperBound
            }
            if end == size { break }
            start = end - UInt64(marker.count)
        }

        var result = ScanResult()
        for offset in offsets.reversed() {
            switch line(in: handle, around: offset, fileSize: size) {
            case .snapshot(let snapshot):
                result.snapshot = snapshot
                return result
            case .incomplete:
                result.pendingOffset = min(result.pendingOffset ?? offset, offset)
            case .invalid:
                continue
            }
        }
        return result
    }

    private func read(_ handle: FileHandle, from start: UInt64, to end: UInt64) -> Data? {
        guard end > start else { return Data() }
        do {
            try handle.seek(toOffset: start)
            return try handle.read(upToCount: Int(end - start))
        } catch {
            return nil
        }
    }

    /// Parses the JSON line that contains `offset`. A `token_count` line is about 1 KB.
    private func line(in handle: FileHandle, around offset: UInt64, fileSize: UInt64) -> LineResult {
        let window: UInt64 = 64 * 1024
        let start = offset > window ? offset - window : 0
        let end = min(fileSize, offset + window)
        guard let data = read(handle, from: start, to: end) else { return .invalid }
        let local = data.startIndex + Int(offset - start)
        let lineStart = data[data.startIndex..<local].lastIndex(of: newline).map { $0 + 1 } ?? data.startIndex
        guard let lineEnd = data[local..<data.endIndex].firstIndex(of: newline) else {
            // No line end yet: still being written if it runs to the end of the file
            return end == fileSize ? .incomplete : .invalid
        }
        return parse(line: data[lineStart..<lineEnd]).map { .snapshot($0) } ?? .invalid
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func parse(line: Data) -> Snapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = object["payload"] as? [String: Any],
              let limits = payload["rate_limits"] as? [String: Any] else {
            return nil
        }
        if let id = limits["limit_id"] as? String, id != "codex" {
            return nil
        }
        let timestamp = (object["timestamp"] as? String).flatMap { Self.timestampFormatter.date(from: $0) } ?? Date.distantPast

        var windows: [QuotaWindow] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percent"] as? NSNumber)?.doubleValue else {
                continue
            }
            let minutes = (window["window_minutes"] as? NSNumber)?.intValue
            let resetsAt = (window["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            windows.append(QuotaWindow(
                label: minutes.map(QuotaFormat.windowLabel) ?? (key == "primary" ? "5h" : "Week"),
                usedPercent: used,
                resetsAt: resetsAt
            ))
        }
        guard !windows.isEmpty else { return nil }
        let quota = ProviderQuota(agent: .gpt, windows: windows, reportedAt: timestamp, plan: limits["plan_type"] as? String)
        return Snapshot(timestamp: timestamp, quota: quota)
    }
}
