import Foundation
import Darwin

/// Snapshot of overall system CPU and RAM utilization.
struct SystemStats: Sendable, Equatable {
    let cpuPercent: Double
    let ramPercent: Double
    let ramUsedBytes: UInt64
    let ramTotalBytes: UInt64

    static let zero = SystemStats(cpuPercent: 0, ramPercent: 0, ramUsedBytes: 0, ramTotalBytes: 0)
}

/// Snapshot of a single process's CPU and memory usage.
struct ProcessMetric: Sendable, Equatable {
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let ramBytes: UInt64
}

/// Top 5 CPU and Top 5 RAM consumers.
struct TopProcessesSnapshot: Sendable, Equatable {
    let topCPU: [ProcessMetric]
    let topRAM: [ProcessMetric]

    static let empty = TopProcessesSnapshot(topCPU: [], topRAM: [])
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

    /// Asynchronously fetches Top 5 CPU and Top 5 RAM processes using `/bin/ps`.
    /// Intended to be called only while the Top 5 popover is visible.
    nonisolated static func fetchTopProcesses(
        limit: Int = 5,
        completion: @escaping @Sendable (TopProcessesSnapshot) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            let snapshot = sampleProcessesViaPS(limit: limit)
            completion(snapshot)
        }
    }

    nonisolated static func parsePSOutput(_ output: String, limit: Int = 5) -> TopProcessesSnapshot {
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
            guard !rawName.isEmpty, rawName != "ps" else { continue }

            let name = (rawName as NSString).lastPathComponent
            processes.append(ProcessMetric(
                pid: pid,
                name: name.isEmpty ? rawName : name,
                cpuPercent: max(0, cpu),
                ramBytes: rssKiB * 1024
            ))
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

        return TopProcessesSnapshot(topCPU: topCPU, topRAM: topRAM)
    }

    nonisolated private static func sampleProcessesViaPS(limit: Int) -> TopProcessesSnapshot {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-Aco", "pid=,pcpu=,rss=,comm="]

        let stdout = Pipe()
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
        } catch {
            return .empty
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard task.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            return .empty
        }

        return parsePSOutput(output, limit: limit)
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
