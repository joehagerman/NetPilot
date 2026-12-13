import Darwin
import Foundation

public struct NetworkLoadSample: Sendable, Equatable {
    public let rxMbps: Double
    public let txMbps: Double
    public let totalMbps: Double
    public let level: String   // "Idle", "Light", "Moderate", "Heavy"
    public let grade: HealthGrade

    public static func classify(totalMbps: Double) -> (level: String, grade: HealthGrade) {
        if totalMbps < 0.5 { return ("Idle", .good) }
        if totalMbps < 10.0 { return ("Light", .good) }
        if totalMbps < 50.0 { return ("Moderate", .fair) }
        return ("Heavy", .poor)
    }
}

public final class NetworkLoadSampler: @unchecked Sendable {
    public static let shared = NetworkLoadSampler()

    private let lock = NSLock()
    private var lastBytes: (rx: UInt64, tx: UInt64, time: CFAbsoluteTime)?

    public init() {}

    public func sample(interface: String? = nil) -> NetworkLoadSample {
        let now = CFAbsoluteTimeGetCurrent()
        let (rx, tx) = Self.readInterfaceBytes(interface: interface)

        lock.lock()
        defer { lock.unlock() }

        guard let prev = lastBytes, now > prev.time, rx >= prev.rx, tx >= prev.tx else {
            lastBytes = (rx, tx, now)
            return NetworkLoadSample(rxMbps: 0, txMbps: 0, totalMbps: 0, level: "Idle", grade: .good)
        }

        let dt = now - prev.time
        let rxMbps = Double(rx - prev.rx) * 8.0 / (dt * 1_000_000.0)
        let txMbps = Double(tx - prev.tx) * 8.0 / (dt * 1_000_000.0)
        let total = rxMbps + txMbps
        lastBytes = (rx, tx, now)

        let (level, grade) = NetworkLoadSample.classify(totalMbps: total)
        return NetworkLoadSample(rxMbps: rxMbps, txMbps: txMbps, totalMbps: total, level: level, grade: grade)
    }

    private static func readInterfaceBytes(interface: String?) -> (rx: UInt64, tx: UInt64) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return (0, 0) }
        defer { freeifaddrs(ifaddr) }

        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let addr = current.pointee
            if let sa = addr.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
               let data = addr.ifa_data {
                let name = String(cString: addr.ifa_name)
                if let target = interface, !target.isEmpty {
                    if name == target {
                        let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                        totalRx &+= UInt64(ifData.ifi_ibytes)
                        totalTx &+= UInt64(ifData.ifi_obytes)
                    }
                } else if name.hasPrefix("en") {
                    let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                    totalRx &+= UInt64(ifData.ifi_ibytes)
                    totalTx &+= UInt64(ifData.ifi_obytes)
                }
            }
            ptr = addr.ifa_next
        }
        return (totalRx, totalTx)
    }
}
