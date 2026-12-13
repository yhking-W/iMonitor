import AppKit
import QuartzCore

/// Frosted-glass floating HUD panel showing real-time CPU, RAM, and network traffic rankings.
/// Uses a compact 3-section vertical layout for Top 5 and automatically switches to a 3-column
/// horizontal layout for Top 10 so all 30 processes remain visible without overflowing laptop screens.
@MainActor
final class TopProcessesPanel: NSPanel {
    var onTrafficModeChanged: ((TrafficRankMode) -> Void)?
    var onRankLimitChanged: ((ProcessRankLimit) -> Void)?
    var onOpenSettingsMenu: ((NSView) -> Void)?

    private struct ProcessRowRef {
        let container: NSView
        let rank: NSTextField
        let name: NSTextField
        let value: NSTextField
    }

    private let cpuSummaryLabel = NSTextField(labelWithString: "0.0%")
    private let ramSummaryLabel = NSTextField(labelWithString: "0.0%")
    private let trafficSummaryLabel = NSTextField(labelWithString: "0 B/s")
    private let trafficModeToggle = TrafficModeToggleView()
    private let rankLimitToggle = RankLimitToggleView()
    private let settingsButton = SettingsButtonView()

    private var cpuRows: [ProcessRowRef] = []
    private var ramRows: [ProcessRowRef] = []
    private var trafficRows: [ProcessRowRef] = []

    private let rootStack = NSStackView()
    private let sectionsStack = NSStackView()
    private var cpuSectionView: NSView!
    private var ramSectionView: NSView!
    private var trafficSectionView: NSView!
    private var activeSectionConstraints: [NSLayoutConstraint] = []

    private var trafficMode: TrafficRankMode = .realtime
    private var rankLimit: ProcessRankLimit = .top5
    private var latestSnapshot: TopProcessesSnapshot?
    private var latestNetworkSpeed: NetworkSpeed = .zero
    private var isLoading = true

    // Exact dimensions for Top 5 vertical layout:
    // 12 + (20+8+106)*3 + (10+1+10)*2 + 10 + 18 (footer) + 10 = 494pt
    private let verticalWidth: CGFloat = 286
    private let verticalHeight: CGFloat = 494

    // Exact dimensions for Top 10 3-column horizontal layout:
    // Width: 14 + 260*3 + (12+1+12)*2 + 14 = 858pt
    // Height: 12 + (20+8+216) + 10 + 18 (footer) + 10 = 294pt
    private let horizontalColumnWidth: CGFloat = 260
    private let horizontalWidth: CGFloat = 858
    private let horizontalHeight: CGFloat = 294

    private var currentPanelSize: NSSize {
        switch rankLimit {
        case .top5: return NSSize(width: verticalWidth, height: verticalHeight)
        case .top10: return NSSize(width: horizontalWidth, height: horizontalHeight)
        }
    }

    private static let cpuAccent = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let ramAccent = NSColor(srgbRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
    private static let trafficAccent = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
    private static let highUsageColor = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.28, alpha: 1.0)
    private static let normalNameColor = NSColor(white: 0.94, alpha: 0.95)
    private static let normalValueColor = NSColor(white: 0.95, alpha: 0.95)
    private static let mutedColor = NSColor(white: 1.0, alpha: 0.52)

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 286, height: 494),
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

    func setRankLimit(_ limit: ProcessRankLimit, notify: Bool = false) {
        let changed = (rankLimit != limit)
        rankLimit = limit
        rankLimitToggle.selectedLimit = limit
        if changed {
            applySectionLayout()
            renderAllRows()
        }
        if notify {
            onRankLimitChanged?(limit)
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
        renderAllRows()
    }

    func showLoadingState() {
        isLoading = true
        latestSnapshot = nil
        renderAllRows()
    }

    private func renderAllRows() {
        let count = rankLimit.rawValue

        if isLoading || latestSnapshot == nil {
            for i in 0..<10 {
                let first = (i == 0)
                setRowPlaceholder(cpuRows[i], rank: i + 1, text: first ? "正在采集…" : "—")
                setRowPlaceholder(ramRows[i], rank: i + 1, text: first ? "正在采集…" : "—")
            }
            updateTrafficSummary()
            renderTrafficRows()
            return
        }

        guard let snapshot = latestSnapshot else { return }

        for i in 0..<count {
            if i < snapshot.topCPU.count {
                let proc = snapshot.topCPU[i]
                cpuRows[i].rank.stringValue = "\(i + 1)"
                cpuRows[i].name.stringValue = proc.name
                cpuRows[i].name.textColor = Self.normalNameColor
                cpuRows[i].value.stringValue = PercentFormatter.formatProcessCPU(proc.cpuPercent)
                cpuRows[i].value.textColor = proc.cpuPercent >= 50.0 ? Self.highUsageColor : Self.normalValueColor
            } else {
                setRowPlaceholder(cpuRows[i], rank: i + 1, text: "—")
            }

            if i < snapshot.topRAM.count {
                let proc = snapshot.topRAM[i]
                ramRows[i].rank.stringValue = "\(i + 1)"
                ramRows[i].name.stringValue = proc.name
                ramRows[i].name.textColor = Self.normalNameColor
                ramRows[i].value.stringValue = MemoryFormatter.formatBytes(proc.ramBytes)
                ramRows[i].value.textColor = proc.ramBytes >= 2 * 1024 * 1024 * 1024 ? Self.highUsageColor : Self.normalValueColor
            } else {
                setRowPlaceholder(ramRows[i], rank: i + 1, text: "—")
            }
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
        let count = rankLimit.rawValue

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

            for i in 0..<count {
                if i < snapshot.topNetRate.count {
                    let proc = snapshot.topNetRate[i]
                    trafficRows[i].rank.stringValue = "\(i + 1)"
                    trafficRows[i].name.stringValue = proc.name
                    trafficRows[i].name.textColor = Self.normalNameColor
                    trafficRows[i].value.stringValue = TrafficFormatter.formatRate(proc.bytesPerSec)
                    trafficRows[i].value.textColor = proc.bytesPerSec >= 1_048_576 ? Self.highUsageColor : Self.normalValueColor
                } else {
                    setRowPlaceholder(trafficRows[i], rank: i + 1, text: "—")
                }
            }

        case .cumulative:
            if snapshot.topNetTotal.isEmpty {
                fillTrafficPlaceholder(firstLine: "暂无流量数据")
                return
            }

            for i in 0..<count {
                if i < snapshot.topNetTotal.count {
                    let proc = snapshot.topNetTotal[i]
                    trafficRows[i].rank.stringValue = "\(i + 1)"
                    trafficRows[i].name.stringValue = proc.name
                    trafficRows[i].name.textColor = Self.normalNameColor
                    trafficRows[i].value.stringValue = TrafficFormatter.formatTotalBytes(proc.totalBytes)
                    trafficRows[i].value.textColor = proc.totalBytes >= 1_073_741_824 ? Self.highUsageColor : Self.normalValueColor
                } else {
                    setRowPlaceholder(trafficRows[i], rank: i + 1, text: "—")
                }
            }
        }
    }

    private func setRowPlaceholder(_ row: ProcessRowRef, rank: Int, text: String) {
        row.rank.stringValue = "\(rank)"
        row.name.stringValue = text
        row.name.textColor = Self.mutedColor
        row.value.stringValue = "—"
        row.value.textColor = Self.mutedColor
    }

    private func fillTrafficPlaceholder(firstLine: String) {
        for i in 0..<10 {
            setRowPlaceholder(trafficRows[i], rank: i + 1, text: i == 0 ? firstLine : "—")
        }
    }

    /// Positions the popover neatly below (or above if near screen bottom) the anchor window,
    /// keeping it completely inside the visible screen frame with exact dimensions for the active layout.
    func position(relativeTo anchorFrame: NSRect) {
        let size = currentPanelSize

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchorFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 8

        var originX: CGFloat
        if anchorFrame.midX > visible.midX {
            originX = anchorFrame.maxX - size.width
        } else {
            originX = anchorFrame.minX
        }
        originX = min(max(originX, visible.minX + 8), visible.maxX - size.width - 8)

        var originY = anchorFrame.minY - size.height - gap
        if originY < visible.minY + 8 {
            originY = anchorFrame.maxY + gap
        }
        originY = min(max(originY, visible.minY + 8), visible.maxY - size.height - 8)

        setFrame(NSRect(origin: NSPoint(x: originX, y: originY), size: size), display: true)
    }

    // MARK: - UI Setup & Dynamic Layout Switching

    private func setupUI() {
        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: verticalWidth, height: verticalHeight))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor

        // Build the 3 reusable section views
        let cpuHeader = makeSectionHeader(title: "CPU 占用", accent: Self.cpuAccent, summaryLabel: cpuSummaryLabel)
        cpuSectionView = makeSectionView(header: cpuHeader, storage: &cpuRows)

        let ramHeader = makeSectionHeader(title: "RAM 占用", accent: Self.ramAccent, summaryLabel: ramSummaryLabel)
        ramSectionView = makeSectionView(header: ramHeader, storage: &ramRows)

        trafficModeToggle.accentColor = Self.trafficAccent
        trafficModeToggle.onSelect = { [weak self] mode in
            self?.setTrafficMode(mode, notify: true)
        }
        let trafficHeader = makeSectionHeader(
            title: "流量消耗",
            accent: Self.trafficAccent,
            summaryLabel: trafficSummaryLabel,
            trailingAccessory: trafficModeToggle
        )
        trafficSectionView = makeSectionView(header: trafficHeader, storage: &trafficRows)

        sectionsStack.translatesAutoresizingMaskIntoConstraints = false

        // Footer bar: subtle hint on left + Top 5 / Top 10 pill toggle on right
        let footerHint = NSTextField(labelWithString: "实时刷新 · 点击外部收起")
        footerHint.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerHint.textColor = NSColor(white: 1.0, alpha: 0.42)
        footerHint.usesSingleLineMode = true
        footerHint.setContentHuggingPriority(.init(1), for: .horizontal)
        footerHint.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        rankLimitToggle.accentColor = Self.cpuAccent
        rankLimitToggle.onSelect = { [weak self] limit in
            self?.setRankLimit(limit, notify: true)
        }

        settingsButton.onClick = { [weak self] anchorView in
            self?.onOpenSettingsMenu?(anchorView)
        }

        let footerRow = NSStackView(views: [footerHint, rankLimitToggle, settingsButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.distribution = .fill
        footerRow.spacing = 6
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        footerRow.heightAnchor.constraint(equalToConstant: 18).isActive = true

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(sectionsStack)
        rootStack.addArrangedSubview(footerRow)

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -10),
            sectionsStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        contentView = effectView
        applySectionLayout()
    }

    private func applySectionLayout() {
        NSLayoutConstraint.deactivate(activeSectionConstraints)
        activeSectionConstraints.removeAll()

        for subview in sectionsStack.arrangedSubviews {
            sectionsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let visibleCount = rankLimit.rawValue
        for i in 0..<10 {
            let hidden = (i >= visibleCount)
            cpuRows[i].container.isHidden = hidden
            ramRows[i].container.isHidden = hidden
            trafficRows[i].container.isHidden = hidden
        }

        switch rankLimit {
        case .top5:
            sectionsStack.orientation = .vertical
            sectionsStack.alignment = .leading
            sectionsStack.spacing = 10

            let div1 = makeDivider(vertical: false)
            let div2 = makeDivider(vertical: false)
            for view in [cpuSectionView!, div1, ramSectionView!, div2, trafficSectionView!] {
                sectionsStack.addArrangedSubview(view)
                activeSectionConstraints.append(view.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor))
            }

        case .top10:
            sectionsStack.orientation = .horizontal
            sectionsStack.alignment = .top
            sectionsStack.spacing = 12

            let div1 = makeDivider(vertical: true)
            let div2 = makeDivider(vertical: true)
            for view in [cpuSectionView!, div1, ramSectionView!, div2, trafficSectionView!] {
                sectionsStack.addArrangedSubview(view)
            }

            let columnHeight: CGFloat = 20 + 8 + (10 * 18 + 9 * 4) // 244pt
            activeSectionConstraints.append(contentsOf: [
                cpuSectionView.widthAnchor.constraint(equalToConstant: horizontalColumnWidth),
                ramSectionView.widthAnchor.constraint(equalToConstant: horizontalColumnWidth),
                trafficSectionView.widthAnchor.constraint(equalToConstant: horizontalColumnWidth),
                div1.heightAnchor.constraint(equalToConstant: columnHeight),
                div2.heightAnchor.constraint(equalToConstant: columnHeight)
            ])
        }

        NSLayoutConstraint.activate(activeSectionConstraints)
        contentView?.needsLayout = true
        contentView?.layoutSubtreeIfNeeded()
    }

    private func makeDivider(vertical: Bool) -> NSView {
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false
        if vertical {
            divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        } else {
            divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        }
        return divider
    }

    private func makeSectionView(header: NSView, storage: inout [ProcessRowRef]) -> NSView {
        let listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.detachesHiddenViews = true
        listStack.translatesAutoresizingMaskIntoConstraints = false

        for i in 1...10 {
            let ref = makeProcessRow(rank: i)
            storage.append(ref)
            listStack.addArrangedSubview(ref.container)
            ref.container.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }

        let section = NSStackView(views: [header, listStack])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        section.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        listStack.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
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

    private func makeProcessRow(rank: Int) -> ProcessRowRef {
        let rankLabel = NSTextField(labelWithString: "\(rank)")
        rankLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        rankLabel.textColor = Self.mutedColor
        rankLabel.alignment = .center
        rankLabel.usesSingleLineMode = true
        rankLabel.translatesAutoresizingMaskIntoConstraints = false
        rankLabel.widthAnchor.constraint(equalToConstant: 18).isActive = true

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
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 18).isActive = true

        return ProcessRowRef(container: row, rank: rankLabel, name: nameLabel, value: valueLabel)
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

/// Compact pill segmented control ("前5" / "前10") in the ranking footer.
@MainActor
private final class RankLimitToggleView: NSView {
    var onSelect: ((ProcessRankLimit) -> Void)?

    var accentColor: NSColor = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0) {
        didSet { updateAppearance() }
    }

    var selectedLimit: ProcessRankLimit = .top5 {
        didSet { updateAppearance() }
    }

    private let top5Bg = NSView()
    private let top10Bg = NSView()
    private let top5Label = NSTextField(labelWithString: "前5")
    private let top10Label = NSTextField(labelWithString: "前10")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 68, height: 18)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let target: ProcessRankLimit = point.x < bounds.midX ? .top5 : .top10
        guard target != selectedLimit else { return }
        selectedLimit = target
        onSelect?(target)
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

        for bg in [top5Bg, top10Bg] {
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 3.5
            bg.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bg)
        }

        for label in [top5Label, top10Label] {
            label.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            label.alignment = .center
            label.usesSingleLineMode = true
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 68),
            heightAnchor.constraint(equalToConstant: 18),

            top5Bg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1.5),
            top5Bg.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            top5Bg.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            top5Bg.trailingAnchor.constraint(equalTo: centerXAnchor, constant: -0.5),

            top10Bg.leadingAnchor.constraint(equalTo: centerXAnchor, constant: 0.5),
            top10Bg.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            top10Bg.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            top10Bg.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1.5),

            top5Label.centerXAnchor.constraint(equalTo: top5Bg.centerXAnchor),
            top5Label.centerYAnchor.constraint(equalTo: top5Bg.centerYAnchor),

            top10Label.centerXAnchor.constraint(equalTo: top10Bg.centerXAnchor),
            top10Label.centerYAnchor.constraint(equalTo: top10Bg.centerYAnchor)
        ])

        updateAppearance()
    }

    private func updateAppearance() {
        let activeFill = accentColor.withAlphaComponent(0.24).cgColor
        let clearFill = NSColor.clear.cgColor
        let inactiveText = NSColor(white: 1.0, alpha: 0.54)

        let isTop5 = (selectedLimit == .top5)
        top5Bg.layer?.backgroundColor = isTop5 ? activeFill : clearFill
        top10Bg.layer?.backgroundColor = isTop5 ? clearFill : activeFill

        top5Label.textColor = isTop5 ? accentColor : inactiveText
        top10Label.textColor = isTop5 ? inactiveText : accentColor
    }
}

/// Compact gear button in the ranking footer for opening the settings menu with a single left click.
@MainActor
private final class SettingsButtonView: NSView {
    var onClick: ((NSView) -> Void)?

    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isHovering = false {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 22, height: 18)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovering = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovering = false
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(self)
    }

    private func setupView() {
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.borderWidth = 0.5
        toolTip = "设置菜单"
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)

        let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
        iconView.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置菜单")?
            .withSymbolConfiguration(config)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 18),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateAppearance()
    }

    private func updateAppearance() {
        layer?.backgroundColor = NSColor(white: 1.0, alpha: isHovering ? 0.16 : 0.08).cgColor
        layer?.borderColor = NSColor(white: 1.0, alpha: isHovering ? 0.24 : 0.14).cgColor
        iconView.contentTintColor = NSColor(white: 1.0, alpha: isHovering ? 0.92 : 0.72)
    }
}
