import AppKit

/// Which metric rows are currently visible in the floating overlay.
struct MetricVisibility: Equatable, Sendable {
    var showNetwork: Bool = true
    var showCPU: Bool = true
    var showRAM: Bool = true

    var visibleCount: Int {
        (showNetwork ? 1 : 0) + (showCPU ? 1 : 0) + (showRAM ? 1 : 0)
    }
}

/// Borderless, transparent, always-on-top floating panel that stays above normal and full-screen apps.
final class FloatingTrafficPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        // Status bar level stays above standard windows and full-screen spaces (when LSUIElement = true).
        level = .statusBar
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false

        // Dragging vs click-to-open-Top-5 is handled explicitly by TrafficOverlayView.
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Handles persisting and clamping the floating window's screen position, layout mode, lock state, and visible metrics.
enum WindowPositionStore {
    private static let xKey = "FloatingWindowOriginX"
    private static let yKey = "FloatingWindowOriginY"
    private static let layoutKey = "FloatingWindowLayoutMode"
    private static let lockedKey = "FloatingWindowPositionLocked"
    private static let showNetworkKey = "ShowMetricNetwork"
    private static let showCPUKey = "ShowMetricCPU"
    private static let showRAMKey = "ShowMetricRAM"
    private static let trafficRankModeKey = "TopProcessesTrafficRankMode"
    private static let processRankLimitKey = "TopProcessesRankLimit"

    static func saveOrigin(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(origin.x, forKey: xKey)
        defaults.set(origin.y, forKey: yKey)
    }

    static func savedOrigin() -> NSPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: xKey) != nil,
              defaults.object(forKey: yKey) != nil else {
            return nil
        }
        return NSPoint(
            x: defaults.double(forKey: xKey),
            y: defaults.double(forKey: yKey)
        )
    }

    static func clearOrigin() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: xKey)
        defaults.removeObject(forKey: yKey)
    }

    static func saveLayoutMode(_ mode: LayoutMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: layoutKey)
    }

    static func loadLayoutMode() -> LayoutMode {
        guard let raw = UserDefaults.standard.string(forKey: layoutKey),
              let mode = LayoutMode(rawValue: raw) else {
            return .dualColumn
        }
        return mode
    }

    static func savePositionLocked(_ locked: Bool) {
        UserDefaults.standard.set(locked, forKey: lockedKey)
    }

    static func loadPositionLocked() -> Bool {
        UserDefaults.standard.bool(forKey: lockedKey)
    }

    static func saveMetricVisibility(_ visibility: MetricVisibility) {
        let defaults = UserDefaults.standard
        defaults.set(visibility.showNetwork, forKey: showNetworkKey)
        defaults.set(visibility.showCPU, forKey: showCPUKey)
        defaults.set(visibility.showRAM, forKey: showRAMKey)
    }

    static func loadMetricVisibility() -> MetricVisibility {
        let defaults = UserDefaults.standard
        let showNetwork = defaults.object(forKey: showNetworkKey) as? Bool ?? true
        let showCPU = defaults.object(forKey: showCPUKey) as? Bool ?? true
        let showRAM = defaults.object(forKey: showRAMKey) as? Bool ?? true
        var result = MetricVisibility(showNetwork: showNetwork, showCPU: showCPU, showRAM: showRAM)
        if result.visibleCount == 0 {
            result.showNetwork = true
        }
        return result
    }

    static func saveTrafficRankMode(_ mode: TrafficRankMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: trafficRankModeKey)
    }

    static func loadTrafficRankMode() -> TrafficRankMode {
        guard let raw = UserDefaults.standard.string(forKey: trafficRankModeKey),
              let mode = TrafficRankMode(rawValue: raw) else {
            return .realtime
        }
        return mode
    }

    static func saveProcessRankLimit(_ limit: ProcessRankLimit) {
        UserDefaults.standard.set(limit.rawValue, forKey: processRankLimitKey)
    }

    static func loadProcessRankLimit() -> ProcessRankLimit {
        let raw = UserDefaults.standard.integer(forKey: processRankLimitKey)
        return ProcessRankLimit(rawValue: raw) ?? .top5
    }

    /// Computes default top-right position below the macOS menu bar.
    static func defaultOrigin(for windowSize: NSSize) -> NSPoint {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(
            x: visibleFrame.maxX - windowSize.width - 20,
            y: visibleFrame.maxY - windowSize.height - 16
        )
    }

    /// Ensures a saved origin remains visible on at least one active display.
    static func clampedOrigin(_ origin: NSPoint, for windowSize: NSSize) -> NSPoint {
        let candidateRect = NSRect(origin: origin, size: windowSize)
        let screens = NSScreen.screens

        if screens.contains(where: { $0.visibleFrame.intersects(candidateRect) }) {
            return origin
        }
        return defaultOrigin(for: windowSize)
    }
}
