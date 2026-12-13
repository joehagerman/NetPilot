import Foundation

public struct NetworkQualityResult: Sendable, Codable, Equatable {
    public let interface: String?
    public let sequential: Bool
    public let dlThroughputMbps: Double
    public let ulThroughputMbps: Double
    public let responsivenessRPM: Int
    public let dlResponsivenessRPM: Int?
    public let ulResponsivenessRPM: Int?
    public let idleLatencyMs: Double?
    public let loadedLatencyMs: Double?
    public let rating: String
    public let bufferbloatLikely: Bool
    public let durationMs: Double

    public init(
        interface: String?,
        sequential: Bool,
        dlThroughputMbps: Double,
        ulThroughputMbps: Double,
        responsivenessRPM: Int,
        dlResponsivenessRPM: Int?,
        ulResponsivenessRPM: Int?,
        idleLatencyMs: Double?,
        loadedLatencyMs: Double?,
        rating: String,
        bufferbloatLikely: Bool,
        durationMs: Double
    ) {
        self.interface = interface
        self.sequential = sequential
        self.dlThroughputMbps = dlThroughputMbps
        self.ulThroughputMbps = ulThroughputMbps
        self.responsivenessRPM = responsivenessRPM
        self.dlResponsivenessRPM = dlResponsivenessRPM
        self.ulResponsivenessRPM = ulResponsivenessRPM
        self.idleLatencyMs = idleLatencyMs
        self.loadedLatencyMs = loadedLatencyMs
        self.rating = rating
        self.bufferbloatLikely = bufferbloatLikely
        self.durationMs = durationMs
    }

    public static func rating(forRPM rpm: Int) -> String {
        if rpm >= 800 { return "High" }
        if rpm >= 200 { return "Medium" }
        return "Low"
    }
}

public enum NetworkQualityRunner {
    /// Parses `networkQuality -c` JSON output into a `NetworkQualityResult`.
    public static func parseJSON(
        _ data: Data,
        interface: String? = nil,
        sequential: Bool = false,
        durationMs: Double = 0
    ) -> NetworkQualityResult? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let dlBps = (obj["dl_throughput"] as? NSNumber)?.doubleValue ?? 0
        let ulBps = (obj["ul_throughput"] as? NSNumber)?.doubleValue ?? 0
        let dlMbps = dlBps / 1_000_000.0
        let ulMbps = ulBps / 1_000_000.0

        let dlRPM = (obj["dl_responsiveness"] as? NSNumber)?.intValue
        let ulRPM = (obj["ul_responsiveness"] as? NSNumber)?.intValue
        let overallRPM: Int
        if let r = (obj["responsiveness"] as? NSNumber)?.intValue {
            overallRPM = r
        } else if let dlRPM, let ulRPM {
            overallRPM = min(dlRPM, ulRPM)
        } else {
            overallRPM = dlRPM ?? ulRPM ?? 0
        }

        guard dlBps > 0 || ulBps > 0 || overallRPM > 0 else {
            return nil
        }

        let idleMs = (obj["base_rtt"] as? NSNumber)?.doubleValue
        let loadedMs = overallRPM > 0 ? (60_000.0 / Double(overallRPM)) : nil
        let bufferbloat: Bool = {
            if overallRPM > 0 && overallRPM < 200 { return true }
            if let idleMs, let loadedMs, idleMs > 0, loadedMs > idleMs * 3.0 && loadedMs > 150.0 {
                return true
            }
            return false
        }()

        return NetworkQualityResult(
            interface: interface,
            sequential: sequential,
            dlThroughputMbps: dlMbps,
            ulThroughputMbps: ulMbps,
            responsivenessRPM: overallRPM,
            dlResponsivenessRPM: dlRPM,
            ulResponsivenessRPM: ulRPM,
            idleLatencyMs: idleMs,
            loadedLatencyMs: loadedMs,
            rating: NetworkQualityResult.rating(forRPM: overallRPM),
            bufferbloatLikely: bufferbloat,
            durationMs: durationMs
        )
    }

    /// Runs `/usr/bin/networkQuality -c` on-demand (moves real traffic; never call in background polling).
    public static func run(interface: String? = nil, sequential: Bool = false) async -> NetworkQualityResult? {
        var args = ["-c"]
        if sequential {
            args.append("-s")
        }
        if let interface, !interface.isEmpty {
            args.append(contentsOf: ["-I", interface])
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        let res = await Shell.run("/usr/bin/networkQuality", args, timeout: 45)
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        guard res.status == 0, let data = res.output.data(using: .utf8) else {
            return nil
        }
        let parsed = parseJSON(data, interface: interface, sequential: sequential, durationMs: ms)
        if let parsed {
            NetPilotLogger.shared.logDataEvent(
                category: .probe,
                event: "network_quality_completed",
                durationMs: ms,
                payload: [
                    "interface": interface ?? "default",
                    "sequential": sequential,
                    "dl_mbps": parsed.dlThroughputMbps,
                    "ul_mbps": parsed.ulThroughputMbps,
                    "rpm": parsed.responsivenessRPM,
                    "rating": parsed.rating,
                    "bufferbloat_likely": parsed.bufferbloatLikely
                ]
            )
        }
        return parsed
    }
}
