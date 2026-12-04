import Foundation
import Darwin
import os

/// Snapshot of overall system CPU and RAM utilization.
struct SystemStats: Sendable, Equatable {
    let cpuPercent: Double
    let ramPercent: Double
    let ramUsedBytes: UInt64
    let ramTotalBytes: UInt64

    static let zero = SystemStats(cpuPercent: 0, ramPercent: 0, ramUsedBytes: 0, ramTotalBytes: 0)
}

/// Display mode for the network traffic ranking section.
enum TrafficRankMode: String, Sendable, Equatable, CaseIterable {
    case realtime
    case cumulative
}

/// Number of top processes displayed per section in the ranking panel.
enum ProcessRankLimit: Int, Sendable, Equatable, CaseIterable {
    case top5 = 5
    case top10 = 10

    var displayTitle: String {
        switch self {
        case .top5: return "前 5 名"
        case .top10: return "前 10 名"
        }
    }

    var shortTitle: String {
        switch self {
        case .top5: return "前5"
        case .top10: return "前10"
        }
    }
}

/// Snapshot of a single process's CPU and memory usage.
struct ProcessMetric: Sendable, Equatable {
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let ramBytes: UInt64
}

/// Snapshot of a single process's network traffic consumption (realtime rate + cumulative bytes).
struct ProcessTrafficMetric: Sendable, Equatable {
    let pid: Int32
    let name: String
    let bytesPerSec: Double
    let totalBytes: UInt64
}

/// Raw per-process cumulative byte counters captured at a specific timestamp for computing rate deltas.
struct ProcessNetworkBaseline: Sendable, Equatable {
    let timestamp: CFAbsoluteTime
    let totalsByPID: [Int32: UInt64]
}

/// Top 5 CPU, Top 5 RAM, and Top 5 network traffic consumers.
struct TopProcessesSnapshot: Sendable, Equatable {
    let topCPU: [ProcessMetric]
    let topRAM: [ProcessMetric]
    let topNetRate: [ProcessTrafficMetric]
    let topNetTotal: [ProcessTrafficMetric]
    let totalTrackedNetBytes: UInt64
    let hasNetRateSample: Bool
    let netBaseline: ProcessNetworkBaseline?

    static let empty = TopProcessesSnapshot(
        topCPU: [],
        topRAM: [],
        topNetRate: [],
        topNetTotal: [],
        totalTrackedNetBytes: 0,
        hasNetRateSample: false,
        netBaseline: nil
    )
}

/// Samples overall CPU & Activity-Monitor-style RAM usage via lightweight Darwin Mach APIs,
/// and fetches Top 5 CPU/RAM processes on demand without blocking the main thread.
@MainActor
final class SystemMonitor {
    var onUpdate: ((SystemStats) -> Void)?
    private(set) var stats: SystemStats = .zero

    private struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64

        var active: UInt64 { user &+ system &+ nice }
        var total: UInt64 { active &+ idle }
    }

    private var timer: Timer?
    private var previousTicks: CPUTicks?
    private let sampleInterval: TimeInterval
    private let totalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory

    init(sampleInterval: TimeInterval = 1.0) {
        self.sampleInterval = sampleInterval
    }

    func start() {
        guard timer == nil else { return }

        previousTicks = Self.readCPUTicks()
        let (ramPct, ramUsed) = Self.readMemoryUsage(totalBytes: totalMemoryBytes)
        stats = SystemStats(
            cpuPercent: 0,
            ramPercent: ramPct,
            ramUsedBytes: ramUsed,
            ramTotalBytes: totalMemoryBytes
        )
        onUpdate?(stats)

        let timer = Timer(timeInterval: sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sample()
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        let currentTicks = Self.readCPUTicks()
        var cpuPct = stats.cpuPercent

        if let prev = previousTicks, let curr = currentTicks {
            let activeDelta = curr.active &- prev.active
            let totalDelta = curr.total &- prev.total
            if totalDelta > 0 {
                let raw = (Double(activeDelta) / Double(totalDelta)) * 100.0
                cpuPct = min(max(raw, 0.0), 100.0)
            }
        }
        previousTicks = currentTicks

        let (ramPct, ramUsed) = Self.readMemoryUsage(totalBytes: totalMemoryBytes)
        stats = SystemStats(
            cpuPercent: cpuPct,
            ramPercent: ramPct,
            ramUsedBytes: ramUsed,
            ramTotalBytes: totalMemoryBytes
        )
        onUpdate?(stats)
    }

    /// Reads aggregate CPU load ticks across all logical cores via `host_processor_info`.
    private static func readCPUTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &numCPUInfo
        )
        guard result == KERN_SUCCESS, let info = cpuInfo else {
            return nil
        }

        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(cpuCount) {
            let base = core * stride
            user &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            system &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            idle &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            nice &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }

        return CPUTicks(user: user, system: system, idle: idle, nice: nice)
    }

    /// Computes Activity-Monitor-style memory used:
    /// App Memory (`internal - purgeable`) + Wired + Compressed, excluding reclaimable file cache.
    private static func readMemoryUsage(totalBytes: UInt64) -> (percent: Double, usedBytes: UInt64) {
        guard totalBytes > 0 else { return (0, 0) }

        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else {
            return (0, 0)
        }

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }

        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStats.wire_count)
        let compressedPages = UInt64(vmStats.compressor_page_count)

        let usedBytes = (appPages + wiredPages + compressedPages) * UInt64(pageSize)
        let clampedUsed = min(usedBytes, totalBytes)
        let percent = min(max((Double(clampedUsed) / Double(totalBytes)) * 100.0, 0.0), 100.0)
        return (percent, clampedUsed)
    }

    /// Asynchronously fetches Top 5 CPU, Top 5 RAM, and Top 5 network traffic processes
    /// using `/bin/ps` and `/usr/bin/nettop` in parallel.
    /// Intended to be called only while the Top 5 popover is visible.
    nonisolated static func fetchTopProcesses(
        limit: Int = 5,
        previousNetBaseline: ProcessNetworkBaseline? = nil,
        completion: @escaping @Sendable (TopProcessesSnapshot) -> Void
    ) {
        let group = DispatchGroup()
        let psBox = OSAllocatedUnfairLock<String?>(initialState: nil)
        let netBox = OSAllocatedUnfairLock<(output: String, timestamp: CFAbsoluteTime)?>(initialState: nil)

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            let output = runCommand(
                executablePath: "/bin/ps",
                arguments: ["-Aco", "pid=,pcpu=,rss=,comm="]
            )
            psBox.withLock { $0 = output }
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            if let output = runCommand(
                executablePath: "/usr/bin/nettop",
                arguments: ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"]
            ) {
                let timestamp = CFAbsoluteTimeGetCurrent()
                netBox.withLock { $0 = (output, timestamp) }
            }
        }

        group.notify(queue: DispatchQueue.global(qos: .utility)) {
            let psOutput = psBox.withLock { $0 }
            let netResult = netBox.withLock { $0 }

            let processes = psOutput.map { parsePSProcesses($0) } ?? []
            var pidToName: [Int32: String] = [:]
            pidToName.reserveCapacity(processes.count)
            for proc in processes {
                pidToName[proc.pid] = proc.name
            }

            let topCPU = Array(
                processes.sorted { lhs, rhs in
                    if lhs.cpuPercent != rhs.cpuPercent {
                        return lhs.cpuPercent > rhs.cpuPercent
                    }
                    return lhs.ramBytes > rhs.ramBytes
                }.prefix(limit)
            )

            let topRAM = Array(
                processes.sorted { lhs, rhs in
                    if lhs.ramBytes != rhs.ramBytes {
                        return lhs.ramBytes > rhs.ramBytes
                    }
                    return lhs.cpuPercent > rhs.cpuPercent
                }.prefix(limit)
            )

            let traffic: TrafficSnapshotResult
            if let netResult {
                traffic = parseNettopSnapshot(
                    netResult.output,
                    sampleTime: netResult.timestamp,
                    pidToName: pidToName,
                    previousBaseline: previousNetBaseline,
                    limit: limit
                )
            } else {
                traffic = TrafficSnapshotResult(
                    topRate: [],
                    topTotal: [],
                    totalTrackedBytes: 0,
                    hasRateSample: false,
                    baseline: previousNetBaseline
                )
            }

            let snapshot = TopProcessesSnapshot(
                topCPU: topCPU,
                topRAM: topRAM,
                topNetRate: traffic.topRate,
                topNetTotal: traffic.topTotal,
                totalTrackedNetBytes: traffic.totalTrackedBytes,
                hasNetRateSample: traffic.hasRateSample,
                netBaseline: traffic.baseline
            )
            completion(snapshot)
        }
    }

    nonisolated static func parsePSOutput(_ output: String, limit: Int = 5) -> TopProcessesSnapshot {
        let processes = parsePSProcesses(output)

        let topCPU = Array(
            processes.sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent {
                    return lhs.cpuPercent > rhs.cpuPercent
                }
                return lhs.ramBytes > rhs.ramBytes
            }.prefix(limit)
        )

        let topRAM = Array(
            processes.sorted { lhs, rhs in
                if lhs.ramBytes != rhs.ramBytes {
                    return lhs.ramBytes > rhs.ramBytes
                }
                return lhs.cpuPercent > rhs.cpuPercent
            }.prefix(limit)
        )

        return TopProcessesSnapshot(
            topCPU: topCPU,
            topRAM: topRAM,
            topNetRate: [],
            topNetTotal: [],
            totalTrackedNetBytes: 0,
            hasNetRateSample: false,
            netBaseline: nil
        )
    }

    nonisolated static func parsePSProcesses(_ output: String) -> [ProcessMetric] {
        var processes: [ProcessMetric] = []
        processes.reserveCapacity(256)

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Expected format: "<pid> <pcpu> <rss_kib> <comm (may contain spaces)>"
            var index = line.startIndex

            func nextToken() -> Substring? {
                while index < line.endIndex, line[index].isWhitespace {
                    index = line.index(after: index)
                }
                guard index < line.endIndex else { return nil }
                let start = index
                while index < line.endIndex, !line[index].isWhitespace {
                    index = line.index(after: index)
                }
                return line[start..<index]
            }

            guard let pidStr = nextToken(), let pid = Int32(pidStr),
                  let cpuStr = nextToken(), let cpu = Double(cpuStr),
                  let rssStr = nextToken(), let rssKiB = UInt64(rssStr) else {
                continue
            }

            while index < line.endIndex, line[index].isWhitespace {
                index = line.index(after: index)
            }
            guard index < line.endIndex else { continue }
            let rawName = String(line[index...]).trimmingCharacters(in: .whitespaces)
            guard !rawName.isEmpty, rawName != "ps", rawName != "nettop" else { continue }

            let name = (rawName as NSString).lastPathComponent
            processes.append(ProcessMetric(
                pid: pid,
                name: name.isEmpty ? rawName : name,
                cpuPercent: max(0, cpu),
                ramBytes: rssKiB * 1024
            ))
        }

        return processes
    }

    struct TrafficSnapshotResult: Sendable, Equatable {
        let topRate: [ProcessTrafficMetric]
        let topTotal: [ProcessTrafficMetric]
        let totalTrackedBytes: UInt64
        let hasRateSample: Bool
        let baseline: ProcessNetworkBaseline?
    }

    /// Parses `nettop -P -L 1 -n -x -J bytes_in,bytes_out` CSV output and computes both
    /// cumulative totals and realtime per-second rates against `previousBaseline`.
    nonisolated static func parseNettopSnapshot(
        _ output: String,
        sampleTime: CFAbsoluteTime,
        pidToName: [Int32: String],
        previousBaseline: ProcessNetworkBaseline?,
        limit: Int = 5
    ) -> TrafficSnapshotResult {
        var entriesByPID: [Int32: (name: String, totalBytes: UInt64)] = [:]
        entriesByPID.reserveCapacity(128)

        for rawLine in output.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            // `nettop -L 1` appends a trailing comma to each CSV line.
            if line.hasSuffix(",") {
                line.removeLast()
            }

            // Parse last two numeric columns from the right so process names containing commas remain safe.
            guard let lastComma = line.lastIndex(of: ",") else { continue }
            let outStr = line[line.index(after: lastComma)...].trimmingCharacters(in: .whitespaces)
            guard let bytesOut = UInt64(outStr) else { continue }

            let beforeOut = line[..<lastComma]
            guard let secondLastComma = beforeOut.lastIndex(of: ",") else { continue }
            let inStr = beforeOut[beforeOut.index(after: secondLastComma)...].trimmingCharacters(in: .whitespaces)
            guard let bytesIn = UInt64(inStr) else { continue }

            let procToken = beforeOut[..<secondLastComma].trimmingCharacters(in: .whitespaces)
            guard let dotIndex = procToken.lastIndex(of: ".") else { continue }
            let pidStr = procToken[procToken.index(after: dotIndex)...]
            guard let pid = Int32(pidStr) else { continue }

            let fallbackName = String(procToken[..<dotIndex]).trimmingCharacters(in: .whitespaces)
            let resolvedName = pidToName[pid] ?? fallbackName
            guard !resolvedName.isEmpty, resolvedName != "nettop" else { continue }

            let (sum, overflow) = bytesIn.addingReportingOverflow(bytesOut)
            let totalBytes = overflow ? UInt64.max : sum

            if let existing = entriesByPID[pid] {
                if totalBytes > existing.totalBytes {
                    entriesByPID[pid] = (name: resolvedName, totalBytes: totalBytes)
                }
            } else {
                entriesByPID[pid] = (name: resolvedName, totalBytes: totalBytes)
            }
        }

        var totalsByPID: [Int32: UInt64] = [:]
        totalsByPID.reserveCapacity(entriesByPID.count)
        var totalTrackedBytes: UInt64 = 0

        let elapsed = previousBaseline.map { sampleTime - $0.timestamp }
        let hasValidDelta = elapsed.map { $0 > 0.1 && $0 < 15.0 } ?? false

        var metrics: [ProcessTrafficMetric] = []
        metrics.reserveCapacity(entriesByPID.count)

        for (pid, entry) in entriesByPID {
            totalsByPID[pid] = entry.totalBytes
            let (acc, overflow) = totalTrackedBytes.addingReportingOverflow(entry.totalBytes)
            totalTrackedBytes = overflow ? UInt64.max : acc

            var rate: Double = 0
            if hasValidDelta,
               let dt = elapsed,
               let prevTotal = previousBaseline?.totalsByPID[pid],
               entry.totalBytes >= prevTotal {
                let delta = entry.totalBytes - prevTotal
                rate = Double(delta) / dt
            }

            metrics.append(ProcessTrafficMetric(
                pid: pid,
                name: entry.name,
                bytesPerSec: rate,
                totalBytes: entry.totalBytes
            ))
        }

        let topRate: [ProcessTrafficMetric]
        if hasValidDelta {
            topRate = Array(
                metrics
                    .filter { $0.bytesPerSec > 0 }
                    .sorted { lhs, rhs in
                        if lhs.bytesPerSec != rhs.bytesPerSec {
                            return lhs.bytesPerSec > rhs.bytesPerSec
                        }
                        return lhs.totalBytes > rhs.totalBytes
                    }
                    .prefix(limit)
            )
        } else {
            topRate = []
        }

        let topTotal = Array(
            metrics
                .filter { $0.totalBytes > 0 }
                .sorted { lhs, rhs in
                    if lhs.totalBytes != rhs.totalBytes {
                        return lhs.totalBytes > rhs.totalBytes
                    }
                    return lhs.bytesPerSec > rhs.bytesPerSec
                }
                .prefix(limit)
        )

        return TrafficSnapshotResult(
            topRate: topRate,
            topTotal: topTotal,
            totalTrackedBytes: totalTrackedBytes,
            hasRateSample: hasValidDelta,
            baseline: ProcessNetworkBaseline(timestamp: sampleTime, totalsByPID: totalsByPID)
        )
    }

    nonisolated private static func runCommand(executablePath: String, arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executablePath)
        task.arguments = arguments

        let stdout = Pipe()
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
        } catch {
            return nil
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard task.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            return nil
        }

        return output
    }
}

/// Formats percentages cleanly for the overlay and Top 5 panel.
enum PercentFormatter {
    static func formatCompact(_ percent: Double) -> String {
        let clamped = min(max(percent, 0.0), 100.0)
        return String(format: "%.1f", clamped)
    }

    static func formatFixed5(_ percent: Double) -> String {
        let clamped = min(max(percent, 0.0), 100.0)
        return String(format: "%5.1f", clamped)
    }

    static func formatProcessCPU(_ percent: Double) -> String {
        let value = max(0.0, percent)
        if value >= 100.0 {
            return String(format: "%5.0f%%", value)
        }
        return String(format: "%5.1f%%", value)
    }
}

/// Formats memory sizes into compact readable strings for the Top 5 panel.
enum MemoryFormatter {
    static func formatBytes(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb < 1024.0 {
            return String(format: "%.0f MB", mb)
        }
        let gb = mb / 1024.0
        if gb < 10.0 {
            return String(format: "%.2f GB", gb)
        }
        return String(format: "%.1f GB", gb)
    }

    static func formatCompactSummary(used: UInt64, total: UInt64) -> String {
        let usedGB = Double(used) / (1024.0 * 1024.0 * 1024.0)
        let totalGB = Double(total) / (1024.0 * 1024.0 * 1024.0)
        return String(format: "%.1f/%.0fG", usedGB, totalGB)
    }
}

/// Formats per-process network rates and cumulative traffic totals into compact readable strings.
enum TrafficFormatter {
    static func formatRate(_ bytesPerSec: Double) -> String {
        let bps = max(0.0, bytesPerSec)
        if bps < 1024.0 {
            if bps <= 0.0 {
                return "0 B/s"
            }
            return "\(max(1, Int(bps.rounded()))) B/s"
        }

        let kb = bps / 1024.0
        if kb < 999.95 {
            return String(format: "%.1f K/s", kb)
        }

        let mb = kb / 1024.0
        if mb < 999.95 {
            return String(format: "%.1f M/s", mb)
        }

        let gb = mb / 1024.0
        return String(format: "%.2f G/s", gb)
    }

    static func formatTotalBytes(_ bytes: UInt64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }

        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return kb < 100.0 ? String(format: "%.1f KB", kb) : String(format: "%.0f KB", kb)
        }

        let mb = kb / 1024.0
        if mb < 1024.0 {
            return mb < 10.0 ? String(format: "%.1f MB", mb) : String(format: "%.0f MB", mb)
        }

        let gb = mb / 1024.0
        if gb < 1024.0 {
            return gb < 10.0 ? String(format: "%.2f GB", gb) : String(format: "%.1f GB", gb)
        }

        let tb = gb / 1024.0
        return String(format: "%.2f TB", tb)
    }
}
