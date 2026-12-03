import AppKit
import QuartzCore

/// Frosted-glass floating HUD panel showing real-time Top 5 CPU and Top 5 RAM processes.
@MainActor
final class TopProcessesPanel: NSPanel {
    private let cpuSummaryLabel = NSTextField(labelWithString: "0.0%")
    private let ramSummaryLabel = NSTextField(labelWithString: "0.0%")
    private var cpuRows: [(rank: NSTextField, name: NSTextField, value: NSTextField)] = []
    private var ramRows: [(rank: NSTextField, name: NSTextField, value: NSTextField)] = []

    private let panelWidth: CGFloat = 286
    // Exact constant height matching all fixed-height headers, 10 rows, divider, paddings, and footer:
    // 12 (top) + 20 (cpuHeader) + 8 + 106 (5*18 + 4*4) + 10 + 1 (divider) + 10
    // + 20 (ramHeader) + 8 + 106 (5*18 + 4*4) + 10 + 16 (footer) + 10 (bottom) = 337pt
    private let panelHeight: CGFloat = 337

    private static let cpuAccent = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let ramAccent = NSColor(srgbRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
    private static let highUsageColor = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.28, alpha: 1.0)
    private static let mutedColor = NSColor(white: 1.0, alpha: 0.52)

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 286, height: 337),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false

        setupUI()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func updateStats(_ stats: SystemStats) {
        cpuSummaryLabel.stringValue = String(format: "%.1f%%", stats.cpuPercent)
        let summary = MemoryFormatter.formatCompactSummary(
            used: stats.ramUsedBytes,
            total: stats.ramTotalBytes
        )
        ramSummaryLabel.stringValue = String(format: "%.1f%% · %@", stats.ramPercent, summary)
    }

    func updateTopProcesses(_ snapshot: TopProcessesSnapshot) {
        for i in 0..<5 {
            if i < snapshot.topCPU.count {
                let proc = snapshot.topCPU[i]
                cpuRows[i].rank.stringValue = "\(i + 1)"
                cpuRows[i].name.stringValue = proc.name
                cpuRows[i].value.stringValue = PercentFormatter.formatProcessCPU(proc.cpuPercent)
                cpuRows[i].value.textColor = proc.cpuPercent >= 50.0 ? Self.highUsageColor : NSColor(white: 0.95, alpha: 0.95)
            } else {
                cpuRows[i].rank.stringValue = "\(i + 1)"
                cpuRows[i].name.stringValue = "—"
                cpuRows[i].value.stringValue = "—"
                cpuRows[i].value.textColor = Self.mutedColor
            }

            if i < snapshot.topRAM.count {
                let proc = snapshot.topRAM[i]
                ramRows[i].rank.stringValue = "\(i + 1)"
                ramRows[i].name.stringValue = proc.name
                ramRows[i].value.stringValue = MemoryFormatter.formatBytes(proc.ramBytes)
                ramRows[i].value.textColor = proc.ramBytes >= 2 * 1024 * 1024 * 1024 ? Self.highUsageColor : NSColor(white: 0.95, alpha: 0.95)
            } else {
                ramRows[i].rank.stringValue = "\(i + 1)"
                ramRows[i].name.stringValue = "—"
                ramRows[i].value.stringValue = "—"
                ramRows[i].value.textColor = Self.mutedColor
            }
        }
    }

    func showLoadingState() {
        for i in 0..<5 {
            cpuRows[i].rank.stringValue = "\(i + 1)"
            cpuRows[i].name.stringValue = i == 0 ? "正在采集…" : "—"
            cpuRows[i].value.stringValue = "—"
            cpuRows[i].value.textColor = Self.mutedColor

            ramRows[i].rank.stringValue = "\(i + 1)"
            ramRows[i].name.stringValue = i == 0 ? "正在采集…" : "—"
            ramRows[i].value.stringValue = "—"
            ramRows[i].value.textColor = Self.mutedColor
        }
    }

    /// Positions the popover neatly below (or above if near screen bottom) the anchor window,
    /// keeping it completely inside the visible screen frame with exact constant dimensions.
    func position(relativeTo anchorFrame: NSRect) {
        let size = NSSize(width: panelWidth, height: panelHeight)

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 8

        // Prefer aligning right edge with anchor if anchor is on right half, else align left edge.
        var originX: CGFloat
        if anchorFrame.midX > visible.midX {
            originX = anchorFrame.maxX - size.width
        } else {
            originX = anchorFrame.minX
        }
        originX = min(max(originX, visible.minX + 8), visible.maxX - size.width - 8)

        // Prefer below the anchor; flip above if there isn't enough room below.
        var originY = anchorFrame.minY - size.height - gap
        if originY < visible.minY + 8 {
            originY = anchorFrame.maxY + gap
        }
        originY = min(max(originY, visible.minY + 8), visible.maxY - size.height - 8)

        setFrame(NSRect(origin: NSPoint(x: originX, y: originY), size: size), display: true)
    }

    private func setupUI() {
        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        // CPU Section
        let cpuHeader = makeSectionHeader(title: "CPU 占用前五", accent: Self.cpuAccent, summaryLabel: cpuSummaryLabel)
        rootStack.addArrangedSubview(cpuHeader)
        cpuHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let cpuListStack = NSStackView()
        cpuListStack.orientation = .vertical
        cpuListStack.alignment = .leading
        cpuListStack.spacing = 4
        for i in 1...5 {
            let (rowView, refs) = makeProcessRow(rank: i)
            cpuRows.append(refs)
            cpuListStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: cpuListStack.widthAnchor).isActive = true
        }
        rootStack.addArrangedSubview(cpuListStack)
        cpuListStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Divider
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        rootStack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        rootStack.setCustomSpacing(10, after: cpuListStack)
        rootStack.setCustomSpacing(10, after: divider)

        // RAM Section
        let ramHeader = makeSectionHeader(title: "RAM 占用前五", accent: Self.ramAccent, summaryLabel: ramSummaryLabel)
        rootStack.addArrangedSubview(ramHeader)
        ramHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let ramListStack = NSStackView()
        ramListStack.orientation = .vertical
        ramListStack.alignment = .leading
        ramListStack.spacing = 4
        for i in 1...5 {
            let (rowView, refs) = makeProcessRow(rank: i)
            ramRows.append(refs)
            ramListStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: ramListStack.widthAnchor).isActive = true
        }
        rootStack.addArrangedSubview(ramListStack)
        ramListStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Footer hint
        let footer = NSTextField(labelWithString: "实时刷新 · 点击外部收起")
        footer.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footer.textColor = NSColor(white: 1.0, alpha: 0.42)
        footer.alignment = .center
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.heightAnchor.constraint(equalToConstant: 16).isActive = true
        rootStack.setCustomSpacing(10, after: ramListStack)
        rootStack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -10)
        ])

        contentView = effectView
    }

    private func makeSectionHeader(
        title: String,
        accent: NSColor,
        summaryLabel: NSTextField
    ) -> NSView {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = accent.cgColor
        dot.layer?.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7)
        ])

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor.white
        titleLabel.usesSingleLineMode = true
        titleLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        summaryLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        summaryLabel.textColor = accent
        summaryLabel.alignment = .right
        summaryLabel.usesSingleLineMode = true
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [dot, titleLabel, summaryLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return row
    }

    private func makeProcessRow(rank: Int) -> (NSView, (NSTextField, NSTextField, NSTextField)) {
        let rankLabel = NSTextField(labelWithString: "\(rank)")
        rankLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        rankLabel.textColor = Self.mutedColor
        rankLabel.alignment = .center
        rankLabel.usesSingleLineMode = true
        rankLabel.translatesAutoresizingMaskIntoConstraints = false
        rankLabel.widthAnchor.constraint(equalToConstant: 14).isActive = true

        let nameLabel = NSTextField(labelWithString: "—")
        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        nameLabel.textColor = NSColor(white: 0.94, alpha: 0.95)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.usesSingleLineMode = true
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let valueLabel = NSTextField(labelWithString: "—")
        valueLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = NSColor(white: 0.95, alpha: 0.95)
        valueLabel.alignment = .right
        valueLabel.usesSingleLineMode = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [rankLabel, nameLabel, valueLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 18).isActive = true

        return (row, (rankLabel, nameLabel, valueLabel))
    }
}
