import Foundation

public enum TickerDirection: String, Codable, Sendable, Equatable {
    case up
    case down
    case flat
}

public struct MetricTickerMark: Sendable, Equatable {
    public let direction: TickerDirection
    public let deltaLabel: String?

    public var symbol: String {
        switch direction {
        case .up: return "▲"
        case .down: return "▼"
        case .flat: return "—"
        }
    }

    public init(direction: TickerDirection, deltaLabel: String? = nil) {
        self.direction = direction
        self.deltaLabel = deltaLabel
    }

    public static let flat = MetricTickerMark(direction: .flat, deltaLabel: nil)
}

public struct SnapshotTickerComparison: Sendable, Equatable {
    public let overall: MetricTickerMark
    public let latency: MetricTickerMark
    public let packetLoss: MetricTickerMark
    public let dns: MetricTickerMark
    public let signal: MetricTickerMark

    public static let allFlat = SnapshotTickerComparison(
        overall: .flat,
        latency: .flat,
        packetLoss: .flat,
        dns: .flat,
        signal: .flat
    )
}

public enum StatusTickerEvaluator {
    public static func compare(current: HealthSnapshot, previous: HealthSnapshot?) -> SnapshotTickerComparison {
        guard let previous else { return .allFlat }

        let lat = compareLowerIsBetter(
            cur: current.latencyMs,
            prev: previous.latencyMs,
            threshold: 5.0,
            unit: "ms"
        )
        let loss = compareLowerIsBetter(
            cur: current.lossPct,
            prev: previous.lossPct,
            threshold: 1.0,
            unit: "%"
        )
        let curDNS = current.resolver.systemDNSLatencyMs ?? current.dnsSystemMs
        let prevDNS = previous.resolver.systemDNSLatencyMs ?? previous.dnsSystemMs
        let dns = compareLowerIsBetter(
            cur: curDNS,
            prev: prevDNS,
            threshold: 5.0,
            unit: "ms"
        )
        let sig = compareSignal(current: current, previous: previous)

        let overall = compareOverall(current: current, previous: previous, metrics: [lat, loss, dns, sig])

        return SnapshotTickerComparison(
            overall: overall,
            latency: lat,
            packetLoss: loss,
            dns: dns,
            signal: sig
        )
    }

    private static func compareLowerIsBetter(
        cur: Double?,
        prev: Double?,
        threshold: Double,
        unit: String
    ) -> MetricTickerMark {
        switch (cur, prev) {
        case (.some(let c), .some(let p)):
            let diff = c - p
            if diff <= -threshold {
                return MetricTickerMark(direction: .up, deltaLabel: "\(Int(diff.rounded())) \(unit)")
            } else if diff >= threshold {
                return MetricTickerMark(direction: .down, deltaLabel: "+\(Int(diff.rounded())) \(unit)")
            }
            return .flat
        case (.some, .none):
            return MetricTickerMark(direction: .up, deltaLabel: nil)
        case (.none, .some):
            return MetricTickerMark(direction: .down, deltaLabel: nil)
        case (.none, .none):
            return .flat
        }
    }

    private static func compareSignal(current: HealthSnapshot, previous: HealthSnapshot) -> MetricTickerMark {
        if let cRSSI = current.wifi?.rssi, let pRSSI = previous.wifi?.rssi, cRSSI != 0, pRSSI != 0 {
            let diff = cRSSI - pRSSI
            if diff >= 2 {
                return MetricTickerMark(direction: .up, deltaLabel: "+\(diff) dB")
            } else if diff <= -2 {
                return MetricTickerMark(direction: .down, deltaLabel: "\(diff) dB")
            }
            return .flat
        }
        if let cEth = current.ethernetMetrics, let pEth = previous.ethernetMetrics {
            if let cs = cEth.linkSpeedMbps, let ps = pEth.linkSpeedMbps {
                if cs > ps { return MetricTickerMark(direction: .up, deltaLabel: "+\(cs - ps) Mbps") }
                if cs < ps { return MetricTickerMark(direction: .down, deltaLabel: "\(cs - ps) Mbps") }
            }
            if cEth.totalErrorDelta > pEth.totalErrorDelta {
                return MetricTickerMark(direction: .down, deltaLabel: "+\(cEth.totalErrorDelta - pEth.totalErrorDelta) err")
            }
        }
        return .flat
    }

    private static func compareOverall(
        current: HealthSnapshot,
        previous: HealthSnapshot,
        metrics: [MetricTickerMark]
    ) -> MetricTickerMark {
        let curRank = gradeRank(current.grade)
        let prevRank = gradeRank(previous.grade)
        if curRank < prevRank {
            return MetricTickerMark(direction: .up, deltaLabel: nil)
        } else if curRank > prevRank {
            return MetricTickerMark(direction: .down, deltaLabel: nil)
        }
        let ups = metrics.filter { $0.direction == .up }.count
        let downs = metrics.filter { $0.direction == .down }.count
        if ups > downs {
            return MetricTickerMark(direction: .up, deltaLabel: nil)
        } else if downs > ups {
            return MetricTickerMark(direction: .down, deltaLabel: nil)
        }
        return .flat
    }

    private static func gradeRank(_ grade: HealthGrade) -> Int {
        switch grade {
        case .good: return 0
        case .fair: return 1
        case .poor: return 2
        case .captive: return 3
        case .offline: return 4
        }
    }
}
