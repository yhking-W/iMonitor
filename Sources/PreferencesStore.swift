import Foundation

/// Which metric rows are currently visible in the status bar monitor.
struct MetricVisibility: Equatable, Sendable {
    var showNetwork: Bool = true
    var showCPU: Bool = true
    var showRAM: Bool = true

    var visibleCount: Int {
        (showNetwork ? 1 : 0) + (showCPU ? 1 : 0) + (showRAM ? 1 : 0)
    }
}

/// Supported status bar arrangement modes.
/// Reuses legacy raw values (`dualColumn` / `horizontal`) so existing preferences migrate cleanly.
enum StatusBarLayoutMode: String, CaseIterable, Sendable {
    case compactTwoLine = "dualColumn"
    case singleLine = "horizontal"

    var displayTitle: String {
        switch self {
        case .compactTwoLine: return "紧凑双行"
        case .singleLine: return "单行横排"
        }
    }
}

/// Handles persisting user preferences for status bar layout, visible metrics, and process ranking options.
enum PreferencesStore {
    private static let layoutKey = "FloatingWindowLayoutMode"
    private static let showNetworkKey = "ShowMetricNetwork"
    private static let showCPUKey = "ShowMetricCPU"
    private static let showRAMKey = "ShowMetricRAM"
    private static let trafficRankModeKey = "TopProcessesTrafficRankMode"
    private static let processRankLimitKey = "TopProcessesRankLimit"

    static func saveLayoutMode(_ mode: StatusBarLayoutMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: layoutKey)
    }

    static func loadLayoutMode() -> StatusBarLayoutMode {
        guard let raw = UserDefaults.standard.string(forKey: layoutKey),
              let mode = StatusBarLayoutMode(rawValue: raw) else {
            // Any legacy value such as "vertical" falls back cleanly to compactTwoLine.
            return .compactTwoLine
        }
        return mode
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
}
