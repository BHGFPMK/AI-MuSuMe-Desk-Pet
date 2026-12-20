import AppKit

/// Usage rows for every provider, shown at the top of the menu bar menu and in the right-click menu on a pet.
enum QuotaMenu {
    static let rowTag = 7301

    static func rows(now: Date = Date()) -> [NSMenuItem] {
        Preferences.shared.enabledAgents.map { agent in
            let item = NSMenuItem()
            item.view = QuotaRowView(agent: agent, quota: QuotaStore.shared.quotas[agent], now: now)
            item.tag = rowTag
            return item
        }
    }

    static func title(for agent: AgentKind) -> String {
        switch agent {
        case .claude: return "Claude"
        case .gpt: return "GPT · Codex"
        case .gemini: return "Gemini · Antigravity"
        }
    }

    /// Shown in place of the bars when there are no numbers for a provider.
    static func emptyText(for agent: AgentKind) -> String {
        QuotaStore.shared.statuses[agent] ?? "Checking usage…"
    }
}

/// One provider: name, plan and age of the numbers, then one bar per limit (5-hour, weekly).
final class QuotaRowView: NSView {
    private let agent: AgentKind
    private let quota: ProviderQuota?
    private let now: Date

    private static let width: CGFloat = 350
    private static let inset: CGFloat = 14
    private static let headerHeight: CGFloat = 24
    private static let lineHeight: CGFloat = 19

    init(agent: AgentKind, quota: ProviderQuota?, now: Date) {
        self.agent = agent
        self.quota = quota
        self.now = now
        let lines = max(1, quota?.windows.count ?? 1)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.headerHeight + CGFloat(lines) * Self.lineHeight + 6))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let inset = Self.inset
        let textX = inset + 14

        // Header: colour dot, name, and on the right the plan and how old the numbers are
        let dot = NSBezierPath(ovalIn: NSRect(x: inset, y: 10, width: 8, height: 8))
        agent.accentColor.setFill()
        dot.fill()
        // GPT's colour is almost white: outline it so it shows on a light menu too
        NSColor.secondaryLabelColor.withAlphaComponent(0.45).setStroke()
        dot.lineWidth = 0.75
        dot.stroke()
        let nameAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        (QuotaMenu.title(for: agent) as NSString).draw(at: NSPoint(x: textX, y: 5), withAttributes: nameAttributes)

        let small: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        if let quota {
            let plan = quota.plan.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            let meta = [plan, "updated " + QuotaFormat.age(of: quota.reportedAt, now: now)]
                .compactMap { $0 }
                .joined(separator: " · ")
            drawRightAligned(meta, y: 7, attributes: small)
        }

        guard let quota, !quota.windows.isEmpty else {
            (QuotaMenu.emptyText(for: agent) as NSString).draw(at: NSPoint(x: textX, y: Self.headerHeight + 1), withAttributes: small)
            return
        }

        let barX: CGFloat = textX + 40
        let barWidth: CGFloat = 110
        for (index, window) in quota.windows.enumerated() {
            let y = Self.headerHeight + CGFloat(index) * Self.lineHeight
            (window.label as NSString).draw(at: NSPoint(x: textX, y: y + 1), withAttributes: small)

            let remaining = window.remainingPercent(now: now)
            let track = NSRect(x: barX, y: y + 6, width: barWidth, height: 6)
            NSColor.tertiaryLabelColor.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
            if remaining > 0 {
                var fill = track
                fill.size.width = max(6, track.width * CGFloat(remaining / 100))
                Self.color(forRemaining: remaining).setFill()
                NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
            }

            var text = String(format: "%.0f%% left", remaining)
            if let resetsAt = window.resetsAt, resetsAt > now {
                text += " · resets in " + QuotaFormat.duration(until: resetsAt, now: now)
            }
            drawRightAligned(text, y: y + 1, attributes: small)
        }
    }

    private func drawRightAligned(_ text: String, y: CGFloat, attributes: [NSAttributedString.Key: Any]) {
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: bounds.width - Self.inset - size.width, y: y), withAttributes: attributes)
    }

    private static func color(forRemaining remaining: Double) -> NSColor {
        switch QuotaLevel(remainingPercent: remaining) {
        case .normal: return .systemGreen
        case .low: return .systemYellow
        case .critical, .exhausted: return .systemRed
        }
    }
}
