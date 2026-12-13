import AppKit

/// Native macOS status bar view rendering zero-jitter monospaced network speed, CPU, and RAM metrics
/// with adaptive Light/Dark menu bar contrast and an optional update-ready badge dot.
@MainActor
final class StatusBarMonitorView: NSView {
    @MainActor
    private struct Typography {
        let tagFont: NSFont
        let arrowFont: NSFont
        let numberFont: NSFont
        let unitFont: NSFont
        let tagSpacerFont: NSFont
        let arrowSpacerFont: NSFont

        static let compact = Typography(
            tagFont: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .bold),
            arrowFont: NSFont.monospacedSystemFont(ofSize: 9.0, weight: .bold),
            numberFont: NSFont.monospacedSystemFont(ofSize: 9.0, weight: .medium),
            unitFont: NSFont.monospacedSystemFont(ofSize: 8.0, weight: .regular),
            tagSpacerFont: NSFont.monospacedSystemFont(ofSize: 3.5, weight: .regular),
            arrowSpacerFont: NSFont.monospacedSystemFont(ofSize: 2.5, weight: .regular)
        )

        static let singleLine = Typography(
            tagFont: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
            arrowFont: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold),
            numberFont: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
            unitFont: NSFont.monospacedSystemFont(ofSize: 10.0, weight: .regular),
            tagSpacerFont: NSFont.monospacedSystemFont(ofSize: 5.0, weight: .regular),
            arrowSpacerFont: NSFont.monospacedSystemFont(ofSize: 3.5, weight: .regular)
        )
    }

    private var layoutMode: StatusBarLayoutMode = .compactTwoLine
    private var visibility: MetricVisibility = MetricVisibility()
    private var speed: NetworkSpeed = .zero
    private var stats: SystemStats = .zero
    private var hasUpdateBadge: Bool = false

    private static let horizontalPadding: CGFloat = 6
    private static let compactColumnSpacing: CGFloat = 7
    private static let singleLineSegmentSpacing: CGFloat = 8
    private static let singleLineNetPairSpacing: CGFloat = 6
    private static let compactRowGap: CGFloat = -1.0
    private static let badgeGap: CGFloat = 5
    private static let badgeDiameter: CGFloat = 5.5

    // Adaptive accent colors optimized for both Light and Dark macOS menu bars.
    private static let uploadColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 1.0, green: 0.65, blue: 0.20, alpha: 1.0)
            : NSColor(srgbRed: 0.84, green: 0.40, blue: 0.0, alpha: 1.0)
    }

    private static let downloadColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
            : NSColor(srgbRed: 0.08, green: 0.56, blue: 0.24, alpha: 1.0)
    }

    private static let cpuColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
            : NSColor(srgbRed: 0.0, green: 0.45, blue: 0.82, alpha: 1.0)
    }

    private static let ramColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.50, green: 0.22, blue: 0.82, alpha: 1.0)
    }

    private static let valueColor = NSColor.labelColor

    private static let unitColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(white: 1.0, alpha: 0.78)
            : NSColor(white: 0.0, alpha: 0.66)
    }

    private static let updateBadgeColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0.28, green: 0.72, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
    }

    override var isFlipped: Bool { true }

    // Pass all mouse events and tooltips straight through to NSStatusBarButton.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func setLayoutMode(_ mode: StatusBarLayoutMode) {
        layoutMode = mode
        needsDisplay = true
    }

    func setMetricVisibility(_ visibility: MetricVisibility) {
        self.visibility = visibility
        needsDisplay = true
    }

    func setUpdateBadgeVisible(_ visible: Bool) {
        guard hasUpdateBadge != visible else { return }
        hasUpdateBadge = visible
        needsDisplay = true
    }

    func update(speed: NetworkSpeed) {
        self.speed = speed
        needsDisplay = true
    }

    func update(stats: SystemStats) {
        self.stats = stats
        needsDisplay = true
    }

    /// Computes constant width from fixed template strings so `statusItem.length` never jitters on value updates.
    var preferredWidth: CGFloat {
        let contentWidth: CGFloat

        switch layoutMode {
        case .singleLine:
            let typo = Typography.singleLine
            let metricTemplateWidth = Self.templateMetricWidth(typography: typo)
            let speedTemplateWidth = Self.templateSpeedWidth(typography: typo)

            var widths: [(width: CGFloat, isNetwork: Bool)] = []
            if visibility.showCPU { widths.append((metricTemplateWidth, false)) }
            if visibility.showRAM { widths.append((metricTemplateWidth, false)) }
            if visibility.showNetwork {
                widths.append((speedTemplateWidth, true))
                widths.append((speedTemplateWidth, true))
            }

            var sum: CGFloat = 0
            for (index, item) in widths.enumerated() {
                sum += item.width
                if index + 1 < widths.count {
                    let next = widths[index + 1]
                    sum += (item.isNetwork && next.isNetwork)
                        ? Self.singleLineNetPairSpacing
                        : Self.singleLineSegmentSpacing
                }
            }
            contentWidth = sum

        case .compactTwoLine:
            let isSingleMetricOnly = !visibility.showNetwork && (visibility.showCPU != visibility.showRAM)
            let typo = isSingleMetricOnly ? Typography.singleLine : Typography.compact
            let metricTemplateWidth = Self.templateMetricWidth(typography: typo)
            let speedTemplateWidth = Self.templateSpeedWidth(typography: typo)

            let hasSysCol = visibility.showCPU || visibility.showRAM
            let hasNetCol = visibility.showNetwork

            var sum: CGFloat = 0
            if hasSysCol {
                sum += metricTemplateWidth
            }
            if hasSysCol && hasNetCol {
                sum += Self.compactColumnSpacing
            }
            if hasNetCol {
                sum += speedTemplateWidth
            }
            contentWidth = sum
        }

        var total = Self.horizontalPadding * 2 + contentWidth
        if hasUpdateBadge {
            total += Self.badgeGap + Self.badgeDiameter
        }
        return ceil(total)
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawContent()
        }
    }

    private func drawContent() {
        switch layoutMode {
        case .singleLine:
            drawSingleLineLayout()
        case .compactTwoLine:
            drawCompactTwoLineLayout()
        }

        if hasUpdateBadge {
            let badgeX = bounds.width - Self.horizontalPadding - Self.badgeDiameter
            let badgeY = floor((bounds.height - Self.badgeDiameter) / 2.0)
            let badgeRect = NSRect(x: badgeX, y: badgeY, width: Self.badgeDiameter, height: Self.badgeDiameter)
            Self.updateBadgeColor.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
        }
    }

    private func drawSingleLineLayout() {
        let typo = Typography.singleLine
        let metricWidth = Self.templateMetricWidth(typography: typo)
        let speedWidth = Self.templateSpeedWidth(typography: typo)

        var segments: [(text: NSAttributedString, width: CGFloat, isNetwork: Bool)] = []
        if visibility.showCPU {
            segments.append((
                Self.attributedMetricLine(tag: "CPU", tagColor: Self.cpuColor, percent: stats.cpuPercent, typography: typo),
                metricWidth,
                false
            ))
        }
        if visibility.showRAM {
            segments.append((
                Self.attributedMetricLine(tag: "RAM", tagColor: Self.ramColor, percent: stats.ramPercent, typography: typo),
                metricWidth,
                false
            ))
        }
        if visibility.showNetwork {
            let upParts = SpeedFormatter.formatParts(speed.uploadBytesPerSec)
            let downParts = SpeedFormatter.formatParts(speed.downloadBytesPerSec)
            segments.append((
                Self.attributedSpeedLine(symbol: "↑", arrowColor: Self.uploadColor, parts: upParts, typography: typo),
                speedWidth,
                true
            ))
            segments.append((
                Self.attributedSpeedLine(symbol: "↓", arrowColor: Self.downloadColor, parts: downParts, typography: typo),
                speedWidth,
                true
            ))
        }

        var cursorX = Self.horizontalPadding
        for (index, segment) in segments.enumerated() {
            let lineHeight = ceil(segment.text.size().height)
            let y = floor((bounds.height - lineHeight) / 2.0)
            segment.text.draw(at: NSPoint(x: cursorX, y: y))

            cursorX += segment.width
            if index + 1 < segments.count {
                let next = segments[index + 1]
                cursorX += (segment.isNetwork && next.isNetwork)
                    ? Self.singleLineNetPairSpacing
                    : Self.singleLineSegmentSpacing
            }
        }
    }

    private func drawCompactTwoLineLayout() {
        let isSingleMetricOnly = !visibility.showNetwork && (visibility.showCPU != visibility.showRAM)
        if isSingleMetricOnly {
            let typo = Typography.singleLine
            let text: NSAttributedString = visibility.showCPU
                ? Self.attributedMetricLine(tag: "CPU", tagColor: Self.cpuColor, percent: stats.cpuPercent, typography: typo)
                : Self.attributedMetricLine(tag: "RAM", tagColor: Self.ramColor, percent: stats.ramPercent, typography: typo)
            let lineHeight = ceil(text.size().height)
            let y = floor((bounds.height - lineHeight) / 2.0)
            text.draw(at: NSPoint(x: Self.horizontalPadding, y: y))
            return
        }

        let typo = Typography.compact
        let metricWidth = Self.templateMetricWidth(typography: typo)
        let refLineHeight = ceil(
            Self.attributedSpeedLine(
                symbol: "↑",
                arrowColor: Self.uploadColor,
                parts: FormattedSpeed(number: "999.9", unit: "M/s"),
                typography: typo
            ).size().height
        )
        let twoRowTotalHeight = refLineHeight * 2.0 + Self.compactRowGap
        let topY = floor((bounds.height - twoRowTotalHeight) / 2.0)
        let bottomY = topY + refLineHeight + Self.compactRowGap
        let singleRowCenterY = floor((bounds.height - refLineHeight) / 2.0)

        var cursorX = Self.horizontalPadding
        let hasSysCol = visibility.showCPU || visibility.showRAM
        let hasNetCol = visibility.showNetwork

        if hasSysCol {
            if visibility.showCPU && visibility.showRAM {
                let cpuText = Self.attributedMetricLine(tag: "CPU", tagColor: Self.cpuColor, percent: stats.cpuPercent, typography: typo)
                let ramText = Self.attributedMetricLine(tag: "RAM", tagColor: Self.ramColor, percent: stats.ramPercent, typography: typo)
                cpuText.draw(at: NSPoint(x: cursorX, y: topY))
                ramText.draw(at: NSPoint(x: cursorX, y: bottomY))
            } else if visibility.showCPU {
                let cpuText = Self.attributedMetricLine(tag: "CPU", tagColor: Self.cpuColor, percent: stats.cpuPercent, typography: typo)
                cpuText.draw(at: NSPoint(x: cursorX, y: singleRowCenterY))
            } else if visibility.showRAM {
                let ramText = Self.attributedMetricLine(tag: "RAM", tagColor: Self.ramColor, percent: stats.ramPercent, typography: typo)
                ramText.draw(at: NSPoint(x: cursorX, y: singleRowCenterY))
            }
            cursorX += metricWidth
        }

        if hasSysCol && hasNetCol {
            cursorX += Self.compactColumnSpacing
        }

        if hasNetCol {
            let upParts = SpeedFormatter.formatParts(speed.uploadBytesPerSec)
            let downParts = SpeedFormatter.formatParts(speed.downloadBytesPerSec)
            let upText = Self.attributedSpeedLine(symbol: "↑", arrowColor: Self.uploadColor, parts: upParts, typography: typo)
            let downText = Self.attributedSpeedLine(symbol: "↓", arrowColor: Self.downloadColor, parts: downParts, typography: typo)
            upText.draw(at: NSPoint(x: cursorX, y: topY))
            downText.draw(at: NSPoint(x: cursorX, y: bottomY))
        }
    }

    private static func templateMetricWidth(typography: Typography) -> CGFloat {
        let sample = attributedMetricLine(tag: "CPU", tagColor: cpuColor, percent: 100.0, typography: typography)
        return ceil(sample.size().width)
    }

    private static func templateSpeedWidth(typography: Typography) -> CGFloat {
        let sample = attributedSpeedLine(
            symbol: "↑",
            arrowColor: uploadColor,
            parts: FormattedSpeed(number: "999.9", unit: "M/s"),
            typography: typography
        )
        return ceil(sample.size().width)
    }

    /// Renders 3-char tag ("CPU"/"RAM"), compact spacer, constant 5-char percentage ("  0.0".."100.0"), and "%".
    private static func attributedMetricLine(
        tag: String,
        tagColor: NSColor,
        percent: Double,
        typography: Typography
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(
            string: tag,
            attributes: [.font: typography.tagFont, .foregroundColor: tagColor]
        ))
        result.append(NSAttributedString(
            string: " ",
            attributes: [.font: typography.tagSpacerFont, .foregroundColor: NSColor.clear]
        ))
        result.append(NSAttributedString(
            string: PercentFormatter.formatFixed5(percent),
            attributes: [.font: typography.numberFont, .foregroundColor: valueColor]
        ))
        result.append(NSAttributedString(
            string: "%",
            attributes: [.font: typography.unitFont, .foregroundColor: unitColor]
        ))
        return result
    }

    /// Renders arrow, compact spacer, constant 5-char number ("  0.0".."999.9"), and constant 3-char unit ("K/s".."G/s").
    private static func attributedSpeedLine(
        symbol: String,
        arrowColor: NSColor,
        parts: FormattedSpeed,
        typography: Typography
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(
            string: symbol,
            attributes: [.font: typography.arrowFont, .foregroundColor: arrowColor]
        ))
        result.append(NSAttributedString(
            string: " ",
            attributes: [.font: typography.arrowSpacerFont, .foregroundColor: NSColor.clear]
        ))
        result.append(NSAttributedString(
            string: parts.number,
            attributes: [.font: typography.numberFont, .foregroundColor: valueColor]
        ))
        result.append(NSAttributedString(
            string: parts.unit,
            attributes: [.font: typography.unitFont, .foregroundColor: unitColor]
        ))
        return result
    }
}
