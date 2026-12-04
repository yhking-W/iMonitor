import AppKit
import QuartzCore

/// Frosted-glass floating HUD panel showing real-time Top 5 CPU, Top 5 RAM, and Top 5 network traffic processes.
@MainActor
final class TopProcessesPanel: NSPanel {
    var onTrafficModeChanged: ((TrafficRankMode) -> Void)?

    private let cpuSummaryLabel = NSTextField(labelWithString: "0.0%")
    private let ramSummaryLabel = NSTextField(labelWithString: "0.0%")
    private let trafficSummaryLabel = NSTextField(labelWithString: "0 B/s")
    private let trafficModeToggle = TrafficModeToggleView()

    private var cpuRows: [(rank: NSTextField, name: NSTextField, value: NSTextField)] = []
    private var ramRows: [(rank: NSTextField, name: NSTextField, value: NSTextField)] = []
    private var trafficRows: [(rank: NSTextField, name: NSTextField, value: NSTextField)] = []

    private var trafficMode: TrafficRankMode = .realtime
    private var latestSnapshot: TopProcessesSnapshot?
    private var latestNetworkSpeed: NetworkSpeed = .zero
    private var isLoading = true

    private let panelWidth: CGFloat = 286
    // Exact constant height matching all fixed-height headers, 15 rows, 2 dividers, paddings, and footer:
    // 12 (top)
    // + 20 (cpuHeader) + 8 + 106 (5*18 + 4*4) + 10 + 1 (divider) + 10
    // + 20 (ramHeader) + 8 + 106 (5*18 + 4*4) + 10 + 1 (divider) + 10
    // + 20 (trafficHeader) + 8 + 106 (5*18 + 4*4)
    // + 10 + 16 (footer) + 10 (bottom) = 492pt
    private let panelHeight: CGFloat = 492

    private static let cpuAccent = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let ramAccent = NSColor(srgbRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
    private static let trafficAccent = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
    private static let highUsageColor = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.28, alpha: 1.0)
    private static let normalNameColor = NSColor(white: 0.94, alpha: 0.95)
    private static let normalValueColor = NSColor(white: 0.95, alpha: 0.95)
    private static let mutedColor = NSColor(white: 1.0, alpha: 0.52)

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 286, height: 492),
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

    func setTrafficMode(_ mode: TrafficRankMode, notify: Bool = false) {
        trafficMode = mode
        trafficModeToggle.selectedMode = mode
        updateTrafficSummary()
        renderTrafficRows()
        if notify {
            onTrafficModeChanged?(mode)
        }
    }

    func updateStats(_ stats: SystemStats) {
        cpuSummaryLabel.stringValue = String(format: "%.1f%%", stats.cpuPercent)
        let summary = MemoryFormatter.formatCompactSummary(
            used: stats.ramUsedBytes,
            total: stats.ramTotalBytes
        )
        ramSummaryLabel.stringValue = String(format: "%.1f%% · %@", stats.ramPercent, summary)
    }

    func updateNetworkSpeed(_ speed: NetworkSpeed) {
        latestNetworkSpeed = speed
        if trafficMode == .realtime {
            updateTrafficSummary()
        }
    }

    func updateTopProcesses(_ snapshot: TopProcessesSnapshot) {
        isLoading = false
        latestSnapshot = snapshot

        for i in 0..<5 {
            if i < snapshot.topCPU.count {
                let proc = snapshot.topCPU[i]
                cpuRows[i].rank.stringValue = "\(i + 1)"
                cpuRows[i].name.stringValue = proc.name
                cpuRows[i].name.textColor = Self.normalNameColor
                cpuRows[i].value.stringValue = PercentFormatter.formatProcessCPU(proc.cpuPercent)
                cpuRows[i].value.textColor = proc.cpuPercent >= 50.0 ? Self.highUsageColor : Self.normalValueColor
            } else {
                cpuRows[i].rank.stringValue = "\(i + 1)"
                cpuRows[i].name.stringValue = "—"
                cpuRows[i].name.textColor = Self.mutedColor
                cpuRows[i].value.stringValue = "—"
                cpuRows[i].value.textColor = Self.mutedColor
            }

            if i < snapshot.topRAM.count {
                let proc = snapshot.topRAM[i]
                ramRows[i].rank.stringValue = "\(i + 1)"
                ramRows[i].name.stringValue = proc.name
                ramRows[i].name.textColor = Self.normalNameColor
                ramRows[i].value.stringValue = MemoryFormatter.formatBytes(proc.ramBytes)
                ramRows[i].value.textColor = proc.ramBytes >= 2 * 1024 * 1024 * 1024 ? Self.highUsageColor : Self.normalValueColor
            } else {
                ramRows[i].rank.stringValue = "\(i + 1)"
                ramRows[i].name.stringValue = "—"
                ramRows[i].name.textColor = Self.mutedColor
                ramRows[i].value.stringValue = "—"
                ramRows[i].value.textColor = Self.mutedColor
            }
        }

        updateTrafficSummary()
        renderTrafficRows()
    }

    func showLoadingState() {
        isLoading = true
        latestSnapshot = nil

        for i in 0..<5 {
            cpuRows[i].rank.stringValue = "\(i + 1)"
            cpuRows[i].name.stringValue = i == 0 ? "正在采集…" : "—"
            cpuRows[i].name.textColor = Self.mutedColor
            cpuRows[i].value.stringValue = "—"
            cpuRows[i].value.textColor = Self.mutedColor

            ramRows[i].rank.stringValue = "\(i + 1)"
            ramRows[i].name.stringValue = i == 0 ? "正在采集…" : "—"
            ramRows[i].name.textColor = Self.mutedColor
            ramRows[i].value.stringValue = "—"
            ramRows[i].value.textColor = Self.mutedColor
        }

        updateTrafficSummary()
        renderTrafficRows()
    }

    private func updateTrafficSummary() {
        switch trafficMode {
        case .realtime:
            let totalRate = latestNetworkSpeed.uploadBytesPerSec + latestNetworkSpeed.downloadBytesPerSec
            trafficSummaryLabel.stringValue = TrafficFormatter.formatRate(totalRate)
        case .cumulative:
            if let snapshot = latestSnapshot, snapshot.totalTrackedNetBytes > 0 {
                trafficSummaryLabel.stringValue = TrafficFormatter.formatTotalBytes(snapshot.totalTrackedNetBytes)
            } else {
                trafficSummaryLabel.stringValue = "—"
            }
        }
    }

    private func renderTrafficRows() {
        if isLoading || latestSnapshot == nil {
            fillTrafficPlaceholder(firstLine: "正在采集…")
            return
        }

        guard let snapshot = latestSnapshot else { return }

        switch trafficMode {
        case .realtime:
            guard snapshot.hasNetRateSample else {
                fillTrafficPlaceholder(firstLine: "正在测速…")
                return
            }

            if snapshot.topNetRate.isEmpty {
                fillTrafficPlaceholder(firstLine: "当前无活跃流量")
                return
            }

            for i in 0..<5 {
                trafficRows[i].rank.stringValue = "\(i + 1)"
                if i < snapshot.topNetRate.count {
                    let proc = snapshot.topNetRate[i]
                    trafficRows[i].name.stringValue = proc.name
                    trafficRows[i].name.textColor = Self.normalNameColor
                    trafficRows[i].value.stringValue = TrafficFormatter.formatRate(proc.bytesPerSec)
                    trafficRows[i].value.textColor = proc.bytesPerSec >= 1_048_576 ? Self.highUsageColor : Self.normalValueColor
                } else {
                    trafficRows[i].name.stringValue = "—"
                    trafficRows[i].name.textColor = Self.mutedColor
                    trafficRows[i].value.stringValue = "—"
                    trafficRows[i].value.textColor = Self.mutedColor
                }
            }

        case .cumulative:
            if snapshot.topNetTotal.isEmpty {
                fillTrafficPlaceholder(firstLine: "暂无流量数据")
                return
            }

            for i in 0..<5 {
                trafficRows[i].rank.stringValue = "\(i + 1)"
                if i < snapshot.topNetTotal.count {
                    let proc = snapshot.topNetTotal[i]
                    trafficRows[i].name.stringValue = proc.name
                    trafficRows[i].name.textColor = Self.normalNameColor
                    trafficRows[i].value.stringValue = TrafficFormatter.formatTotalBytes(proc.totalBytes)
                    trafficRows[i].value.textColor = proc.totalBytes >= 1_073_741_824 ? Self.highUsageColor : Self.normalValueColor
                } else {
                    trafficRows[i].name.stringValue = "—"
                    trafficRows[i].name.textColor = Self.mutedColor
                    trafficRows[i].value.stringValue = "—"
                    trafficRows[i].value.textColor = Self.mutedColor
                }
            }
        }
    }

    private func fillTrafficPlaceholder(firstLine: String) {
        for i in 0..<5 {
            trafficRows[i].rank.stringValue = "\(i + 1)"
            trafficRows[i].name.stringValue = i == 0 ? firstLine : "—"
            trafficRows[i].name.textColor = Self.mutedColor
            trafficRows[i].value.stringValue = "—"
            trafficRows[i].value.textColor = Self.mutedColor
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

        let cpuListStack = makeRowsStack(into: &cpuRows)
        rootStack.addArrangedSubview(cpuListStack)
        cpuListStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Divider 1
        let divider1 = makeDivider()
        rootStack.addArrangedSubview(divider1)
        divider1.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        rootStack.setCustomSpacing(10, after: cpuListStack)
        rootStack.setCustomSpacing(10, after: divider1)

        // RAM Section
        let ramHeader = makeSectionHeader(title: "RAM 占用前五", accent: Self.ramAccent, summaryLabel: ramSummaryLabel)
        rootStack.addArrangedSubview(ramHeader)
        ramHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let ramListStack = makeRowsStack(into: &ramRows)
        rootStack.addArrangedSubview(ramListStack)
        ramListStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Divider 2
        let divider2 = makeDivider()
        rootStack.addArrangedSubview(divider2)
        divider2.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        rootStack.setCustomSpacing(10, after: ramListStack)
        rootStack.setCustomSpacing(10, after: divider2)

        // Traffic Section
        trafficModeToggle.accentColor = Self.trafficAccent
        trafficModeToggle.onSelect = { [weak self] mode in
            self?.setTrafficMode(mode, notify: true)
        }
        let trafficHeader = makeSectionHeader(
            title: "流量消耗前五",
            accent: Self.trafficAccent,
            summaryLabel: trafficSummaryLabel,
            trailingAccessory: trafficModeToggle
        )
        rootStack.addArrangedSubview(trafficHeader)
        trafficHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let trafficListStack = makeRowsStack(into: &trafficRows)
        rootStack.addArrangedSubview(trafficListStack)
        trafficListStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Footer hint
        let footer = NSTextField(labelWithString: "实时刷新 · 点击外部收起")
        footer.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footer.textColor = NSColor(white: 1.0, alpha: 0.42)
        footer.alignment = .center
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.heightAnchor.constraint(equalToConstant: 16).isActive = true
        rootStack.setCustomSpacing(10, after: trafficListStack)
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

    private func makeDivider() -> NSView {
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return divider
    }

    private func makeRowsStack(
        into storage: inout [(rank: NSTextField, name: NSTextField, value: NSTextField)]
    ) -> NSStackView {
        let listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        for i in 1...5 {
            let (rowView, refs) = makeProcessRow(rank: i)
            storage.append(refs)
            listStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
        return listStack
    }

    private func makeSectionHeader(
        title: String,
        accent: NSColor,
        summaryLabel: NSTextField,
        trailingAccessory: NSView? = nil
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

        var views: [NSView] = [dot, titleLabel, summaryLabel]
        if let trailingAccessory {
            views.append(trailingAccessory)
        }

        let row = NSStackView(views: views)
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
        nameLabel.textColor = Self.normalNameColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.usesSingleLineMode = true
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let valueLabel = NSTextField(labelWithString: "—")
        valueLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        valueLabel.textColor = Self.normalValueColor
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

/// Compact pill segmented control ("实时" / "累计") that responds on first click inside a non-activating HUD panel.
@MainActor
private final class TrafficModeToggleView: NSView {
    var onSelect: ((TrafficRankMode) -> Void)?

    var accentColor: NSColor = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0) {
        didSet { updateAppearance() }
    }

    var selectedMode: TrafficRankMode = .realtime {
        didSet { updateAppearance() }
    }

    private let realtimeBg = NSView()
    private let cumulativeBg = NSView()
    private let realtimeLabel = NSTextField(labelWithString: "实时")
    private let cumulativeLabel = NSTextField(labelWithString: "累计")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 64, height: 18)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let targetMode: TrafficRankMode = point.x < bounds.midX ? .realtime : .cumulative
        guard targetMode != selectedMode else { return }
        selectedMode = targetMode
        onSelect?(targetMode)
    }

    private func setupView() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        layer?.cornerRadius = 5
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 1.0, alpha: 0.14).cgColor
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        for bg in [realtimeBg, cumulativeBg] {
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 3.5
            bg.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bg)
        }

        for label in [realtimeLabel, cumulativeLabel] {
            label.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            label.alignment = .center
            label.usesSingleLineMode = true
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 64),
            heightAnchor.constraint(equalToConstant: 18),

            realtimeBg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1.5),
            realtimeBg.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            realtimeBg.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            realtimeBg.trailingAnchor.constraint(equalTo: centerXAnchor, constant: -0.5),

            cumulativeBg.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 0.5),
            cumulativeBg.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            cumulativeBg.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            cumulativeBg.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1.5),

            realtimeLabel.centerXAnchor.constraint(equalTo: realtimeBg.centerXAnchor),
            realtimeLabel.centerYAnchor.constraint(equalTo: realtimeBg.centerYAnchor),

            cumulativeLabel.centerXAnchor.constraint(equalTo: cumulativeBg.centerXAnchor),
            cumulativeLabel.centerYAnchor.constraint(equalTo: cumulativeBg.centerYAnchor)
        ])

        updateAppearance()
    }

    private func updateAppearance() {
        let activeFill = accentColor.withAlphaComponent(0.24).cgColor
        let clearFill = NSColor.clear.cgColor
        let inactiveText = NSColor(white: 1.0, alpha: 0.54)

        let isRealtime = (selectedMode == .realtime)
        realtimeBg.layer?.backgroundColor = isRealtime ? activeFill : clearFill
        cumulativeBg.layer?.backgroundColor = isRealtime ? clearFill : activeFill

        realtimeLabel.textColor = isRealtime ? accentColor : inactiveText
        cumulativeLabel.textColor = isRealtime ? inactiveText : accentColor
    }
}
