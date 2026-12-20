import AppKit
import Foundation

enum AgentKind: String, CaseIterable, Codable {
    case claude
    case gpt
    case gemini

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .gpt: return "GPT"
        case .gemini: return "Gemini"
        }
    }

    /// How the pet is listed in the Pets menu: who she is and whose usage she shows.
    var menuTitle: String {
        switch self {
        case .claude: return "Claude"
        case .gpt: return "GPT (ChatGPT · Codex)"
        case .gemini: return "Gemini (Gemini · Antigravity)"
        }
    }

    var accentColor: NSColor {
        switch self {
        case .claude: return NSColor(calibratedRed: 0.94, green: 0.56, blue: 0.25, alpha: 1.0)
        case .gpt: return NSColor(calibratedRed: 0.85, green: 0.86, blue: 0.96, alpha: 1.0)
        case .gemini: return NSColor(calibratedRed: 0.62, green: 0.52, blue: 0.96, alpha: 1.0)
        }
    }

    var phaseOffset: Double {
        switch self {
        case .claude: return 0.0
        case .gpt: return 2.1
        case .gemini: return 4.2
        }
    }

    /// Height of the sprite's seat (where she sits) above her feet, as a fraction of the sprite height,
    /// measured from the artwork. Pets are lined up on their seats so they all sit on the same edge.
    var seatRatio: CGFloat {
        switch self {
        case .claude: return 0.15 // dress hem, legs hanging
        case .gpt: return 0.11    // knees up, sitting low
        case .gemini: return 0.20 // underside of the thighs, where her legs start to hang
        }
    }

    /// Drawing size relative to the chosen pet height. Gemini's sitting pose is drawn smaller inside
    /// her sprite, so she is scaled up to look about as tall as the other two.
    var displayScale: CGFloat {
        switch self {
        case .claude, .gpt: return 1
        case .gemini: return 1.1
        }
    }
}

/// Which drawing a pet shows: what she is doing, or, while idle, how much of her provider's usage is left
/// (sprites `<agent>_low.png`, `<agent>_critical.png`, `<agent>_depleted.png`).
enum SpritePose: Hashable {
    case activity(PetState)
    case usage(QuotaLevel)

    static let all: [SpritePose] = [
        .activity(.idle), .activity(.working), .activity(.done),
        .usage(.low), .usage(.critical), .usage(.exhausted)
    ]

    var fileSuffix: String {
        switch self {
        case .activity(let state): return state.rawValue
        case .usage(.low): return "low"
        case .usage(.critical): return "critical"
        case .usage(.exhausted): return "depleted"
        case .usage(.normal): return PetState.idle.rawValue
        }
    }
}

enum PetState: String, Codable {
    case idle
    case working
    case done
}

struct AgentStatus: Codable, Equatable {
    var state: PetState
    var updatedAt: TimeInterval
}

enum TargetAppKind: String, CaseIterable, Codable {
    case chatgpt
    case claude
    case gemini
    case vscode
    case antigravity

    var displayName: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .vscode: return "VS Code"
        case .antigravity: return "Antigravity"
        }
    }

    /// The pets this kind of window shows, minus those switched off in the menu.
    var shownAgents: [AgentKind] {
        agents.filter { Preferences.shared.isAgentEnabled($0) }
    }

    var agents: [AgentKind] {
        switch self {
        case .chatgpt: return [.gpt]
        case .claude: return [.claude]
        case .gemini: return [.gemini]
        // Matches the user's VS Code right-side tab order: Claude Code | Codex | Antigravity
        case .vscode: return [.claude, .gpt, .gemini]
        case .antigravity: return [.gemini]
        }
    }

    static func from(bundleIdentifier: String) -> TargetAppKind? {
        switch bundleIdentifier {
        case "com.openai.codex", "com.openai.chat":
            return .chatgpt
        case "com.anthropic.claudefordesktop":
            return .claude
        case "com.google.GeminiMacOS":
            return .gemini
        case "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders":
            return .vscode
        case "com.google.antigravity":
            return .antigravity
        default:
            return nil
        }
    }

    var defaultAnchor: AnchorConfig {
        switch self {
        case .chatgpt:
            return AnchorConfig(offsetFromRight: 110, offsetFromBottom: 88)
        case .claude:
            return AnchorConfig(offsetFromRight: 110, offsetFromBottom: 92)
        case .gemini:
            return AnchorConfig(offsetFromRight: 96, offsetFromBottom: 84)
        case .vscode:
            // Perched right on top of the right-hand Secondary Side Bar composer box
            return AnchorConfig(offsetFromRight: 22, offsetFromBottom: 112)
        case .antigravity:
            return AnchorConfig(offsetFromRight: 140, offsetFromBottom: 96)
        }
    }

    /// Seat used when the chat input box itself has been located (see InputBoxTracker): the seat line
    /// sits a little below the box's top border, so the pets cover the border as if sitting on it
    /// (their idle breathing lifts them up to 3pt), legs hanging over the box's front.
    var defaultInputAnchor: InputAnchorConfig {
        switch self {
        case .vscode:
            return InputAnchorConfig(offsetFromRight: 4, offsetFromTop: -4)
        default:
            return InputAnchorConfig(offsetFromRight: 12, offsetFromTop: -4)
        }
    }

    /// VS Code's own text fields (search, rename, SCM message…) live in the workbench page, while the AI chat
    /// panels are extension webviews, i.e. nested web areas. Only the latter count as chat input boxes there.
    var inputBoxLivesInWebview: Bool {
        self == .vscode
    }
}

enum DisplayMode: String, Codable {
    case multiWindow
    case frontmostOnly
}

enum PetSizePreset: String, CaseIterable, Codable {
    case small
    case medium
    case large

    var height: CGFloat {
        switch self {
        case .small: return 92
        case .medium: return 118
        case .large: return 144
        }
    }

    var label: String {
        switch self {
        case .small: return "Small (92pt)"
        case .medium: return "Medium (118pt)"
        case .large: return "Large (144pt)"
        }
    }
}

struct AnchorConfig: Codable, Equatable {
    /// Horizontal distance from the target window's right edge to the pet panel's right edge.
    var offsetFromRight: CGFloat
    /// Vertical distance from the target window's bottom edge to the pet's feet baseline.
    var offsetFromBottom: CGFloat
}

struct InputAnchorConfig: Codable, Equatable {
    /// Horizontal distance from the input box's right edge to the pet panel's right edge (positive = further left).
    var offsetFromRight: CGFloat
    /// Vertical distance from the input box's top border to the pets' seat line (positive = higher).
    var offsetFromTop: CGFloat
}

final class Preferences {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard
    private let kDisplayMode = "aiDeskPet.displayMode"
    private let kSizePreset = "aiDeskPet.sizePreset"
    private let kHoverFade = "aiDeskPet.hoverFade"
    private let kEnableAntigravity = "aiDeskPet.enableAntigravity"
    private let kPaused = "aiDeskPet.paused"
    private let kAnchors = "aiDeskPet.anchors"
    private let kInputAnchors = "aiDeskPet.inputAnchors"
    private let kFollowInputBox = "aiDeskPet.followInputBox"
    private let kShowUsageOnPets = "aiDeskPet.showUsageOnPets"
    private let kHiddenAgents = "aiDeskPet.hiddenAgents"

    /// Anchors are read for every window on every frame, so keep them decoded in memory.
    private var anchorCache: [String: AnchorConfig] = [:]
    private var inputAnchorCache: [String: InputAnchorConfig] = [:]

    var onChange: (() -> Void)?

    private init() {
        anchorCache = loadDictionary(kAnchors)
        inputAnchorCache = loadDictionary(kInputAnchors)
    }

    var displayMode: DisplayMode {
        get {
            guard let raw = defaults.string(forKey: kDisplayMode),
                  let mode = DisplayMode(rawValue: raw) else {
                return .multiWindow
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: kDisplayMode)
            onChange?()
        }
    }

    var sizePreset: PetSizePreset {
        get {
            guard let raw = defaults.string(forKey: kSizePreset),
                  let preset = PetSizePreset(rawValue: raw) else {
                return .medium
            }
            return preset
        }
        set {
            defaults.set(newValue.rawValue, forKey: kSizePreset)
            onChange?()
        }
    }

    var hoverFadeEnabled: Bool {
        get {
            if defaults.object(forKey: kHoverFade) == nil { return true }
            return defaults.bool(forKey: kHoverFade)
        }
        set {
            defaults.set(newValue, forKey: kHoverFade)
            onChange?()
        }
    }

    var enableAntigravityApp: Bool {
        get { defaults.bool(forKey: kEnableAntigravity) }
        set {
            defaults.set(newValue, forKey: kEnableAntigravity)
            onChange?()
        }
    }

    var isPaused: Bool {
        get { defaults.bool(forKey: kPaused) }
        set {
            defaults.set(newValue, forKey: kPaused)
            onChange?()
        }
    }

    /// Sweat drop / battery / dozing overlays on the pets when their provider's usage runs low.
    /// Which pets appear at all. Stored as the hidden ones, so every pet starts out shown.
    /// Read many times per scan, so kept in memory.
    private lazy var hiddenAgents: Set<String> = Set(defaults.stringArray(forKey: kHiddenAgents) ?? [])

    func isAgentEnabled(_ agent: AgentKind) -> Bool {
        !hiddenAgents.contains(agent.rawValue)
    }

    func setAgent(_ agent: AgentKind, enabled: Bool) {
        if enabled {
            hiddenAgents.remove(agent.rawValue)
        } else {
            hiddenAgents.insert(agent.rawValue)
        }
        defaults.set(hiddenAgents.sorted(), forKey: kHiddenAgents)
        onChange?()
    }

    var enabledAgents: [AgentKind] {
        AgentKind.allCases.filter { isAgentEnabled($0) }
    }

    var showUsageOnPets: Bool {
        get {
            if defaults.object(forKey: kShowUsageOnPets) == nil { return true }
            return defaults.bool(forKey: kShowUsageOnPets)
        }
        set {
            defaults.set(newValue, forKey: kShowUsageOnPets)
            onChange?()
        }
    }

    /// Sit on the chat input box (tracked through the Accessibility API) instead of a fixed window corner.
    var followInputBox: Bool {
        get {
            if defaults.object(forKey: kFollowInputBox) == nil { return true }
            return defaults.bool(forKey: kFollowInputBox)
        }
        set {
            defaults.set(newValue, forKey: kFollowInputBox)
            onChange?()
        }
    }

    func anchor(for app: TargetAppKind) -> AnchorConfig {
        anchorCache[app.rawValue] ?? app.defaultAnchor
    }

    func setAnchor(_ anchor: AnchorConfig, for app: TargetAppKind) {
        anchorCache[app.rawValue] = anchor
        saveDictionary(anchorCache, forKey: kAnchors)
    }

    /// Seat on the input box. In VS Code every extension (`host`: "Claude Code", "Codex", "Antigravity"…) keeps
    /// its own, falling back to the one saved for the whole app, then to the default.
    func inputAnchor(for app: TargetAppKind, host: String? = nil) -> InputAnchorConfig {
        if let host, let anchor = inputAnchorCache[Self.inputAnchorKey(app, host)] {
            return anchor
        }
        return inputAnchorCache[app.rawValue] ?? app.defaultInputAnchor
    }

    func setInputAnchor(_ anchor: InputAnchorConfig, for app: TargetAppKind, host: String? = nil) {
        inputAnchorCache[Self.inputAnchorKey(app, host)] = anchor
        saveDictionary(inputAnchorCache, forKey: kInputAnchors)
    }

    private static func inputAnchorKey(_ app: TargetAppKind, _ host: String?) -> String {
        host.map { "\(app.rawValue)/\($0)" } ?? app.rawValue
    }

    func resetAllAnchors() {
        anchorCache.removeAll()
        inputAnchorCache.removeAll()
        defaults.removeObject(forKey: kAnchors)
        defaults.removeObject(forKey: kInputAnchors)
        onChange?()
    }

    private func loadDictionary<T: Decodable>(_ key: String) -> [String: T] {
        guard let data = defaults.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: T].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveDictionary<T: Encodable>(_ dict: [String: T], forKey key: String) {
        if let encoded = try? JSONEncoder().encode(dict) {
            defaults.set(encoded, forKey: key)
        }
    }
}

/// Opt-in troubleshooting log: `defaults write com.bhgfpmk.ai-desk-pet aiDeskPet.debug -bool true`,
/// then read ~/.ai-desk-pet/debug.log.
enum DebugLog {
    static let isEnabled = UserDefaults.standard.bool(forKey: "aiDeskPet.debug")
    private static let queue = DispatchQueue(label: "com.bhgfpmk.ai-desk-pet.log")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".ai-desk-pet/debug.log")

    /// The last lines are always kept in memory for the diagnostics report, even with the file log off.
    private static var recent: [String] = []

    static func log(_ message: @autoclosure () -> String) {
        let line = "\(Date()) \(message())"
        queue.async {
            recent.append(line)
            if recent.count > 80 {
                recent.removeFirst(recent.count - 80)
            }
            guard isEnabled, let data = (line + "\n").data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    static func recentLines() -> [String] {
        queue.sync { recent }
    }
}

final class SpriteLibrary {
    static let shared = SpriteLibrary()

    private var cache: [String: NSImage] = [:]
    private var cgCache: [String: CGImage] = [:]
    private var slotRatioCache: [AgentKind: CGFloat] = [:]
    private var alphaCache: [String: AlphaMask] = [:]
    /// Files looked for and not found (e.g. an agent without usage artwork), so they are not searched again.
    private var missing = Set<String>()

    /// Alpha channel of a sprite, top row first, used to tell clicks on the pet from clicks next to her.
    private struct AlphaMask {
        let width: Int
        let height: Int
        let alpha: [UInt8]
    }

    /// Whether the sprite is drawn at a point given as fractions of its size (y measured from the bottom).
    func isOpaque(agent: AgentKind, pose: SpritePose, fx: CGFloat, fyFromBottom fy: CGFloat) -> Bool {
        guard (0...1).contains(fx), (0...1).contains(fy), let mask = alphaMask(for: agent, pose: pose) else {
            return false
        }
        let x = min(mask.width - 1, Int(fx * CGFloat(mask.width)))
        let y = min(mask.height - 1, Int((1 - fy) * CGFloat(mask.height)))
        // A few pixels of slack so the outline is easy to hit
        let slack = 2
        for dy in stride(from: -slack, through: slack, by: slack) {
            for dx in stride(from: -slack, through: slack, by: slack) {
                let px = x + dx, py = y + dy
                guard px >= 0, py >= 0, px < mask.width, py < mask.height else { continue }
                if mask.alpha[py * mask.width + px] > 40 {
                    return true
                }
            }
        }
        return false
    }

    private func alphaMask(for agent: AgentKind, pose: SpritePose) -> AlphaMask? {
        let key = Self.key(agent, pose)
        if let cached = alphaCache[key] {
            return cached
        }
        guard let image = cgImage(for: agent, pose: pose) else { return nil }
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let alpha = stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }
        let mask = AlphaMask(width: width, height: height, alpha: alpha)
        alphaCache[key] = mask
        return mask
    }

    private static func key(_ agent: AgentKind, _ pose: SpritePose) -> String {
        "\(agent.rawValue)_\(pose.fileSuffix)"
    }

    func hasImage(for agent: AgentKind, pose: SpritePose) -> Bool {
        image(for: agent, pose: pose) != nil
    }

    func cgImage(for agent: AgentKind, pose: SpritePose) -> CGImage? {
        let key = Self.key(agent, pose)
        if let cached = cgCache[key] {
            return cached
        }
        guard let cg = image(for: agent, pose: pose)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        cgCache[key] = cg
        return cg
    }

    /// Widest ratio across all poses so a slot never changes width when the pose changes.
    func slotAspectRatio(for agent: AgentKind) -> CGFloat {
        if let cached = slotRatioCache[agent] {
            return cached
        }
        let ratio = SpritePose.all
            .filter { hasImage(for: agent, pose: $0) }
            .map { aspectRatio(for: agent, pose: $0) }
            .max() ?? 0.68
        slotRatioCache[agent] = ratio
        return ratio
    }

    func image(for agent: AgentKind, pose: SpritePose) -> NSImage? {
        let key = Self.key(agent, pose)
        if let cached = cache[key] {
            return cached
        }
        if missing.contains(key) {
            return nil
        }
        if let url = Bundle.main.url(forResource: key, withExtension: "png", subdirectory: "sprites"),
           let img = NSImage(contentsOf: url) {
            cache[key] = img
            return img
        }
        // Fallback when running as a standalone binary next to Resources/sprites
        let exeDir = Bundle.main.executableURL?.deletingLastPathComponent()
        let fallbackCandidates = [
            exeDir?.appendingPathComponent("../Resources/sprites/\(key).png"),
            exeDir?.appendingPathComponent("Resources/sprites/\(key).png"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/sprites/\(key).png")
        ].compactMap { $0 }

        for url in fallbackCandidates {
            if FileManager.default.fileExists(atPath: url.path),
               let img = NSImage(contentsOf: url) {
                cache[key] = img
                return img
            }
        }
        missing.insert(key)
        return nil
    }

    func aspectRatio(for agent: AgentKind, pose: SpritePose) -> CGFloat {
        guard let img = image(for: agent, pose: pose), img.size.height > 0 else {
            return 0.66
        }
        return img.size.width / img.size.height
    }
}

final class HookStateStore {
    static let shared = HookStateStore()

    private let stateURL: URL
    private var lastModTime: timespec?
    private var rawStatuses: [AgentKind: AgentStatus] = [:]

    /// Done celebration automatically settles back to idle after 8 seconds.
    private let doneDuration: TimeInterval = 8.0
    /// Working state auto-recovers to idle if no stop/heartbeat arrives within 3 minutes.
    private let workingTimeout: TimeInterval = 180.0

    var onStateUpdated: (() -> Void)?

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ai-desk-pet")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateURL = dir.appendingPathComponent("state.json")
    }

    /// Called 10 times a second: a bare stat() (FileManager's attributes also read extended attributes, which made
    /// this the costliest part of the main loop).
    func pollIfNeeded() {
        var info = stat()
        guard stat(stateURL.path, &info) == 0 else { return }
        let modTime = info.st_mtimespec
        if let last = lastModTime, last.tv_sec == modTime.tv_sec, last.tv_nsec == modTime.tv_nsec {
            return
        }
        lastModTime = modTime
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode([String: AgentStatus].self, from: data) else {
            return
        }
        var updated: [AgentKind: AgentStatus] = [:]
        for (k, v) in decoded {
            if let agent = AgentKind(rawValue: k) {
                updated[agent] = v
            }
        }
        rawStatuses = updated
        onStateUpdated?()
    }

    func effectiveState(for agent: AgentKind, now: TimeInterval = Date().timeIntervalSince1970) -> PetState {
        guard let status = rawStatuses[agent] else { return .idle }
        let elapsed = max(0, now - status.updatedAt)
        switch status.state {
        case .idle:
            return .idle
        case .working:
            return elapsed > workingTimeout ? .idle : .working
        case .done:
            return elapsed > doneDuration ? .idle : .done
        }
    }

    /// Manually sets a state (used by the Menu Bar "Test Animation" actions).
    func setManualState(_ state: PetState, for agent: AgentKind) {
        let now = Date().timeIntervalSince1970
        rawStatuses[agent] = AgentStatus(state: state, updatedAt: now)
        persist()
        onStateUpdated?()
    }

    func resetAllToIdle() {
        let now = Date().timeIntervalSince1970
        for agent in AgentKind.allCases {
            rawStatuses[agent] = AgentStatus(state: .idle, updatedAt: now)
        }
        persist()
        onStateUpdated?()
    }

    private func persist() {
        var payload: [String: AgentStatus] = [:]
        for (k, v) in rawStatuses {
            payload[k.rawValue] = v
        }
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: stateURL, options: .atomic)
            var info = stat()
            if stat(stateURL.path, &info) == 0 {
                lastModTime = info.st_mtimespec
            }
        }
    }
}
