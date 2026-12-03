import AppKit
import QuartzCore

enum LayoutMode: String, CaseIterable {
    case vertical
    case dualColumn
    case horizontal

    var displayTitle: String {
        switch self {
        case .vertical: return "单列竖排"
        case .dualColumn: return "双列竖排"
        case .horizontal: return "单行横排"
        }
    }
}

/// Pure transparent AppKit view displaying rock-steady, constant-width upload, download, CPU, and RAM metrics.
/// Distinguishes clean clicks (to toggle Top 5 panel) from drags (to reposition when unlocked).
@MainActor
final class TrafficOverlayView: NSView {
    var contextMenuProvider: (() -> NSMenu)?
    var onClick: (() -> Void)?
    var onDragFinished: ((NSPoint) -> Void)?

    var isPositionLocked: Bool = false {
        didSet {
            if isPositionLocked {
                setHovering(false)
            }
        }
    }

    private let containerStack = NSStackView()
    private let uploadLabel = NSTextField(labelWithString: "")
    private let downloadLabel = NSTextField(labelWithString: "")
    private let cpuLabel = NSTextField(labelWithString: "")
    private let ramLabel = NSTextField(labelWithString: "")

    private var currentLayoutMode: LayoutMode = .dualColumn
    private var currentVisibility: MetricVisibility = MetricVisibility()

    private var trackingArea: NSTrackingArea?
    private var isHovering = false

    // Click vs. drag tracking state
    private var dragStartMouseLocation: NSPoint = .zero
    private var dragStartWindowOrigin: NSPoint = .zero
    private var didDrag = false
    private let dragThreshold: CGFloat = 3.5

    private static let uploadColor = NSColor(srgbRed: 1.0, green: 0.65, blue: 0.2, alpha: 1.0)
    private static let downloadColor = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
    private static let cpuColor = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let ramColor = NSColor(srgbRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
    private static let unitColor = NSColor(white: 0.92, alpha: 0.92)

    // Full monospaced fonts guarantee identical advance width for digits, spaces, decimal points, and units.
    private static let arrowFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
    private static let metricTagFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
    private static let speedFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
    private static let unitFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    private static let prefixSpacerFont = NSFont.monospacedSystemFont(ofSize: 8.5, weight: .regular)
    private static let unitSpacerFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
    private static let percentSpacerFont = NSFont.monospacedSystemFont(ofSize: 6.0, weight: .regular)

    private static let textShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.92)
        shadow.shadowBlurRadius = 2.4
        shadow.shadowOffset = NSSize(width: 0, height: -0.8)
        return shadow
    }()

    private static let restBgColor = NSColor(white: 0.0, alpha: 0.005).cgColor
    private static let hoverBgColor = NSColor(white: 0.06, alpha: 0.34).cgColor
    private static let restBorderColor = NSColor.clear.cgColor
    private static let hoverBorderColor = NSColor(white: 1.0, alpha: 0.24).cgColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        return contextMenuProvider?()
    }

    override func mouseDown(with event: NSEvent) {
        guard event.buttonNumber == 0, let window else {
            super.mouseDown(with: event)
            return
        }
        dragStartMouseLocation = NSEvent.mouseLocation
        dragStartWindowOrigin = window.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isPositionLocked, let window else { return }

        let current = NSEvent.mouseLocation
        let dx = current.x - dragStartMouseLocation.x
        let dy = current.y - dragStartMouseLocation.y

        if !didDrag && hypot(dx, dy) >= dragThreshold {
            didDrag = true
        }

        if didDrag {
            window.setFrameOrigin(NSPoint(
                x: dragStartWindowOrigin.x + dx,
                y: dragStartWindowOrigin.y + dy
            ))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard event.buttonNumber == 0 else {
            super.mouseUp(with: event)
            return
        }

        if didDrag {
            didDrag = false
            if let origin = window?.frame.origin {
                onDragFinished?(origin)
            }
        } else {
            onClick?()
        }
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
        guard !isPositionLocked else { return }
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovering(false)
    }

    func setLayoutMode(_ mode: LayoutMode) {
        currentLayoutMode = mode
        rebuildLayout()
    }

    func setMetricVisibility(_ visibility: MetricVisibility) {
        currentVisibility = visibility
        rebuildLayout()
    }

    func update(speed: NetworkSpeed) {
        let up = SpeedFormatter.formatParts(speed.uploadBytesPerSec)
        let down = SpeedFormatter.formatParts(speed.downloadBytesPerSec)
        uploadLabel.attributedStringValue = Self.styledSpeedLine(symbol: "↑", arrowColor: Self.uploadColor, parts: up)
        downloadLabel.attributedStringValue = Self.styledSpeedLine(symbol: "↓", arrowColor: Self.downloadColor, parts: down)
    }

    func update(stats: SystemStats) {
        cpuLabel.attributedStringValue = Self.styledMetricLine(
            tag: "CPU",
            tagColor: Self.cpuColor,
            percent: stats.cpuPercent
        )
        ramLabel.attributedStringValue = Self.styledMetricLine(
            tag: "RAM",
            tagColor: Self.ramColor,
            percent: stats.ramPercent
        )
    }

    private func setupView() {
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.backgroundColor = Self.restBgColor
        layer?.borderColor = Self.restBorderColor

        for label in [uploadLabel, downloadLabel, cpuLabel, ramLabel] {
            configureLabel(label)
        }
        update(speed: .zero)
        update(stats: .zero)

        containerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(containerStack)
        NSLayoutConstraint.activate([
            containerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            containerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            containerStack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            containerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])

        rebuildLayout()
    }

    private func rebuildLayout() {
        // Detach previous arranged subviews cleanly before reassembling.
        for subview in containerStack.arrangedSubviews {
            containerStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        for label in [uploadLabel, downloadLabel, cpuLabel, ramLabel] {
            label.removeFromSuperview()
            label.isHidden = false
        }

        switch currentLayoutMode {
        case .vertical:
            containerStack.orientation = .vertical
            containerStack.alignment = .leading
            containerStack.spacing = 2
            if currentVisibility.showNetwork {
                containerStack.addArrangedSubview(uploadLabel)
                containerStack.addArrangedSubview(downloadLabel)
            }
            if currentVisibility.showCPU {
                containerStack.addArrangedSubview(cpuLabel)
            }
            if currentVisibility.showRAM {
                containerStack.addArrangedSubview(ramLabel)
            }

        case .dualColumn:
            // Two vertical columns side by side: CPU/RAM column on the left, Upload/Download column on the right.
            containerStack.orientation = .horizontal
            containerStack.alignment = .top
            containerStack.spacing = 12

            if currentVisibility.showCPU || currentVisibility.showRAM {
                let sysCol = NSStackView()
                sysCol.orientation = .vertical
                sysCol.alignment = .leading
                sysCol.spacing = 2
                if currentVisibility.showCPU {
                    sysCol.addArrangedSubview(cpuLabel)
                }
                if currentVisibility.showRAM {
                    sysCol.addArrangedSubview(ramLabel)
                }
                containerStack.addArrangedSubview(sysCol)
            }

            if currentVisibility.showNetwork {
                let netCol = NSStackView()
                netCol.orientation = .vertical
                netCol.alignment = .leading
                netCol.spacing = 2
                netCol.addArrangedSubview(uploadLabel)
                netCol.addArrangedSubview(downloadLabel)
                containerStack.addArrangedSubview(netCol)
            }

        case .horizontal:
            containerStack.orientation = .horizontal
            containerStack.alignment = .centerY
            containerStack.spacing = 10
            if currentVisibility.showNetwork {
                containerStack.addArrangedSubview(uploadLabel)
                containerStack.addArrangedSubview(downloadLabel)
            }
            if currentVisibility.showCPU {
                containerStack.addArrangedSubview(cpuLabel)
            }
            if currentVisibility.showRAM {
                containerStack.addArrangedSubview(ramLabel)
            }
        }

        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func configureLabel(_ label: NSTextField) {
        label.isEditable = false
        label.isSelectable = false
        label.isBezeled = false
        label.drawsBackground = false
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        label.cell?.isScrollable = false
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func setHovering(_ hovering: Bool) {
        guard isHovering != hovering else { return }
        isHovering = hovering

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        layer?.backgroundColor = hovering ? Self.hoverBgColor : Self.restBgColor
        layer?.borderColor = hovering ? Self.hoverBorderColor : Self.restBorderColor
        CATransaction.commit()
    }

    /// Renders arrow, constant-width 5-char number, and constant-width 3-char unit in one attributed string.
    private static func styledSpeedLine(symbol: String, arrowColor: NSColor, parts: FormattedSpeed) -> NSAttributedString {
        let result = NSMutableAttributedString()

        result.append(NSAttributedString(
            string: symbol,
            attributes: [
                .font: arrowFont,
                .foregroundColor: arrowColor,
                .shadow: textShadow
            ]
        ))

        result.append(NSAttributedString(
            string: " ",
            attributes: [
                .font: prefixSpacerFont,
                .foregroundColor: NSColor.clear
            ]
        ))

        result.append(NSAttributedString(
            string: parts.number,
            attributes: [
                .font: speedFont,
                .foregroundColor: NSColor.white,
                .shadow: textShadow
            ]
        ))

        result.append(NSAttributedString(
            string: " ",
            attributes: [
                .font: unitSpacerFont,
                .foregroundColor: NSColor.clear
            ]
        ))

        result.append(NSAttributedString(
            string: parts.unit,
            attributes: [
                .font: unitFont,
                .foregroundColor: unitColor,
                .shadow: textShadow
            ]
        ))

        return result
    }

    /// Renders 3-char tag ("CPU"/"RAM"), constant 5-char percentage ("  0.0".."100.0"), and "%" with zero jitter.
    private static func styledMetricLine(tag: String, tagColor: NSColor, percent: Double) -> NSAttributedString {
        let result = NSMutableAttributedString()

        result.append(NSAttributedString(
            string: tag,
            attributes: [
                .font: metricTagFont,
                .foregroundColor: tagColor,
                .shadow: textShadow
            ]
        ))

        result.append(NSAttributedString(
            string: " ",
            attributes: [
                .font: prefixSpacerFont,
                .foregroundColor: NSColor.clear
            ]
        ))

        result.append(NSAttributedString(
            string: PercentFormatter.formatFixed5(percent),
            attributes: [
                .font: speedFont,
                .foregroundColor: NSColor.white,
                .shadow: textShadow
            ]
        ))

        result.append(NSAttributedString(
            string: " ",
            attributes: [
                .font: percentSpacerFont,
                .foregroundColor: NSColor.clear
            ]
        ))

        result.append(NSAttributedString(
            string: "%",
            attributes: [
                .font: unitFont,
                .foregroundColor: unitColor,
                .shadow: textShadow
            ]
        ))

        return result
    }
}
