import Foundation
import Darwin

/// Represents a snapshot of real-time network upload and download speeds in bytes per second.
struct NetworkSpeed: Sendable, Equatable {
    let uploadBytesPerSec: Double
    let downloadBytesPerSec: Double

    static let zero = NetworkSpeed(uploadBytesPerSec: 0, downloadBytesPerSec: 0)
}

/// Polls active physical network interfaces via `getifaddrs` and computes real-time upload/download throughput.
@MainActor
final class NetworkMonitor {
    var onUpdate: ((NetworkSpeed) -> Void)?
    private(set) var speed: NetworkSpeed = .zero

    private struct InterfaceCounters {
        let rxBytes: UInt32
        let txBytes: UInt32
    }

    private var timer: Timer?
    private var previousCounters: [String: InterfaceCounters] = [:]
    private var lastSampleTime: CFAbsoluteTime?
    private let sampleInterval: TimeInterval

    init(sampleInterval: TimeInterval = 1.0) {
        self.sampleInterval = sampleInterval
    }

    func start() {
        guard timer == nil else { return }

        // Capture initial baseline without emitting a spike.
        previousCounters = Self.readInterfaceCounters()
        lastSampleTime = CFAbsoluteTimeGetCurrent()
        onUpdate?(speed)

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
        let now = CFAbsoluteTimeGetCurrent()
        let currentCounters = Self.readInterfaceCounters()

        defer {
            previousCounters = currentCounters
            lastSampleTime = now
        }

        guard let lastTime = lastSampleTime else { return }
        let elapsed = now - lastTime

        // Guard against clock jumps or waking from sleep.
        guard elapsed > 0.1, elapsed < 10.0 else {
            speed = .zero
            onUpdate?(speed)
            return
        }

        var totalRxDelta: UInt64 = 0
        var totalTxDelta: UInt64 = 0

        for (name, current) in currentCounters {
            guard let previous = previousCounters[name] else { continue }
            totalRxDelta += Self.counterDelta(from: previous.rxBytes, to: current.rxBytes)
            totalTxDelta += Self.counterDelta(from: previous.txBytes, to: current.txBytes)
        }

        speed = NetworkSpeed(
            uploadBytesPerSec: Double(totalTxDelta) / elapsed,
            downloadBytesPerSec: Double(totalRxDelta) / elapsed
        )
        onUpdate?(speed)
    }

    /// Computes delta between two `UInt32` interface counters, handling 32-bit wraparound cleanly.
    private static func counterDelta(from old: UInt32, to new: UInt32) -> UInt64 {
        if new >= old {
            return UInt64(new - old)
        } else {
            return UInt64(UInt32.max - old) + UInt64(new) + 1
        }
    }

    /// Reads byte counters for all active physical network interfaces (Wi-Fi, Ethernet, USB/Thunderbolt, Cellular).
    /// Excludes loopback and virtual/tunnel interfaces (e.g. `lo*`, `utun*`, `awdl*`) to avoid double counting.
    private static func readInterfaceCounters() -> [String: InterfaceCounters] {
        var result: [String: InterfaceCounters] = [:]
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return result
        }
        defer { freeifaddrs(ifaddrPointer) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }

            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  let dataPtr = current.pointee.ifa_data else {
                continue
            }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback else {
                continue
            }

            let name = String(cString: current.pointee.ifa_name)
            guard shouldMonitorInterface(name) else {
                continue
            }

            let networkData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            result[name] = InterfaceCounters(
                rxBytes: networkData.ifi_ibytes,
                txBytes: networkData.ifi_obytes
            )
        }

        return result
    }

    private static func shouldMonitorInterface(_ name: String) -> Bool {
        // `en*` covers built-in Wi-Fi, Ethernet, Thunderbolt/USB adapters, and iPhone USB tethering.
        // `pdp_ip*` covers cellular interfaces if present.
        return name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }
}

/// Formats byte rates into constant-width strings starting at K/s (e.g. "  0.0" + "K/s", " 12.5" + "K/s", "  3.4" + "M/s")
/// so numbers, decimal points, and units never shift horizontally.
struct FormattedSpeed: Sendable, Equatable {
    /// Always 5 characters wide ("  0.0" .. "999.9").
    let number: String
    /// Always 3 characters wide ("K/s", "M/s", "G/s").
    let unit: String

    var text: String { "\(number) \(unit)" }
}

enum SpeedFormatter {
    static func formatParts(_ bytesPerSec: Double) -> FormattedSpeed {
        let kb = max(0, bytesPerSec) / 1024.0
        if kb < 999.95 {
            return FormattedSpeed(number: String(format: "%5.1f", kb), unit: "K/s")
        }

        let mb = kb / 1024.0
        if mb < 999.95 {
            return FormattedSpeed(number: String(format: "%5.1f", mb), unit: "M/s")
        }

        let gb = min(mb / 1024.0, 999.9)
        return FormattedSpeed(number: String(format: "%5.1f", gb), unit: "G/s")
    }

    static func format(_ bytesPerSec: Double) -> String {
        formatParts(bytesPerSec).text
    }
}
