import Foundation
import CoreWLAN

// MARK: - Deterministic Wi-Fi Scan & Roaming Models

public struct NetworkScanCandidate: Codable, Sendable, Identifiable, Equatable {
    public var id: String { "\(ssid)_\(band)_\(bssid)" }
    public var ssid: String
    public var bssid: String
    public var rssi: Int
    public var channel: Int
    public var band: String
    public var isKnownProfile: Bool
    public var securityType: String

    public init(
        ssid: String,
        bssid: String,
        rssi: Int,
        channel: Int,
        band: String,
        isKnownProfile: Bool,
        securityType: String
    ) {
        self.ssid = ssid
        self.bssid = bssid
        self.rssi = rssi
        self.channel = channel
        self.band = band
        self.isKnownProfile = isKnownProfile
        self.securityType = securityType
    }
}

public struct AutoNetworkPlan: Codable, Sendable {
    public var targetSSID: String?
    public var action: String
    public var candidates: [NetworkScanCandidate]
    public var prioritizedSSIDs: [String]
    public var explanation: String
    public var durationMs: Double
    public var source: Assessment.Source

    public init(
        targetSSID: String? = nil,
        action: String = "stay",
        candidates: [NetworkScanCandidate] = [],
        prioritizedSSIDs: [String] = [],
        explanation: String = "",
        durationMs: Double = 0,
        source: Assessment.Source = .rules
    ) {
        self.targetSSID = targetSSID
        self.action = action
        self.candidates = candidates
        self.prioritizedSSIDs = prioritizedSSIDs
        self.explanation = explanation
        self.durationMs = durationMs
        self.source = source
    }
}

// MARK: - AutoNetworkAdvisor Engine (100% Deterministic Swift Scoring)

public enum AutoNetworkAdvisor {

    /// Deterministic score for a Wi-Fi scan candidate:
    /// Known profile > RSSI >= -67 dBm > 5/6 GHz over 2.4 GHz when strong > WPA3/WPA2 over Open.
    public static func candidateScore(_ c: NetworkScanCandidate) -> Int {
        var score = 0
        if c.isKnownProfile {
            score += 10_000
        }

        // Signal quality tier
        if c.rssi >= -67 {
            score += 2_000
        } else if c.rssi >= -72 {
            score += 900
        } else if c.rssi >= -78 {
            score += 200
        } else {
            score -= 600
        }

        // Frequency band preference when signal is strong enough (>= -72 dBm)
        let normBand = normalizeBand(c.band)
        if c.rssi >= -72 {
            if normBand == "6 GHz" {
                score += 450
            } else if normBand == "5 GHz" {
                score += 350
            }
        } else if normBand == "2.4 GHz" && c.rssi >= -78 {
            // At fringe distances, 2.4 GHz penetrates better than marginal 5/6 GHz
            score += 60
        }

        // Security tier
        let secLower = c.securityType.lowercased()
        if secLower.contains("wpa3") {
            score += 120
        } else if secLower.contains("wpa2") || secLower.contains("secured") || secLower.contains("enterprise") {
            score += 90
        } else if secLower.contains("open") {
            score -= 150
        }

        // Fine-grained RSSI tiebreaker (-100 ... -20 -> +0 ... +80)
        score += max(0, min(100, c.rssi + 100))
        return score
    }

    public static func normalizeBand(_ raw: String) -> String {
        let l = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if l.contains("6ghz") { return "6 GHz" }
        if l.contains("5ghz") { return "5 GHz" }
        if l.contains("2.4ghz") || l.contains("2ghz") { return "2.4 GHz" }
        return raw.isEmpty ? "2.4 GHz" : raw
    }

    /// Deduplicates raw mesh / dual-band scan entries by `(ssid, band)` keeping the strongest BSSID per band,
    /// then sorts deterministically by `candidateScore`.
    public static func deduplicateAndRank(_ rawCandidates: [NetworkScanCandidate]) -> [NetworkScanCandidate] {
        var bestBySSIDAndBand: [String: NetworkScanCandidate] = [:]
        for var c in rawCandidates {
            guard !c.ssid.isEmpty else { continue }
            c.band = normalizeBand(c.band)
            let key = "\(c.ssid)|\(c.band)"
            if let existing = bestBySSIDAndBand[key] {
                if candidateScore(c) > candidateScore(existing) || (candidateScore(c) == candidateScore(existing) && c.rssi > existing.rssi) {
                    bestBySSIDAndBand[key] = c
                }
            } else {
                bestBySSIDAndBand[key] = c
            }
        }
        return bestBySSIDAndBand.values.sorted { a, b in
            let sa = candidateScore(a)
            let sb = candidateScore(b)
            if sa != sb { return sa > sb }
            if a.rssi != b.rssi { return a.rssi > b.rssi }
            if a.ssid != b.ssid { return a.ssid < b.ssid }
            return a.band > b.band
        }
    }

    /// Scans available Wi-Fi networks. Uses `system_profiler` fallback only when `CoreWLAN` returns no SSIDs.
    public static func scanNetworksAsync() async -> [NetworkScanCandidate] {
        let direct = scanCoreWLANOnly()
        if !direct.isEmpty { return direct }

        let spRes = await Shell.run("/usr/sbin/system_profiler", ["-json", "SPAirPortDataType"], timeout: 10)
        guard let data = spRes.output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["SPAirPortDataType"] as? [[String: Any]] else {
            return []
        }
        let conf = CWWiFiClient.shared().interface()?.configuration()
        let profiles = conf?.networkProfiles.array as? [CWNetworkProfile] ?? []
        let preferredSSIDs = Set(profiles.compactMap(\.ssid))
        var spList: [NetworkScanCandidate] = []
        for entry in arr {
            if let ifaces = entry["spairport_airport_interfaces"] as? [[String: Any]] {
                for iface in ifaces {
                    if let nets = iface["spairport_airport_other_local_wireless_networks"] as? [[String: Any]] {
                        for n in nets {
                            guard let name = n["_name"] as? String, !name.isEmpty else { continue }
                            let rssi = (n["spairport_signal_noise"] as? String).flatMap { Int($0.split(separator: " ").first ?? "") } ?? -70
                            let chStr = (n["spairport_network_channel"] as? String) ?? ""
                            let ch = Int(chStr.split(separator: " ").first ?? "") ?? 0
                            let band: String
                            if chStr.localizedCaseInsensitiveContains("6GHz") {
                                band = "6 GHz"
                            } else if chStr.localizedCaseInsensitiveContains("5GHz") {
                                band = "5 GHz"
                            } else if chStr.localizedCaseInsensitiveContains("2GHz") {
                                band = "2.4 GHz"
                            } else {
                                band = ch > 14 ? "5 GHz" : "2.4 GHz"
                            }
                            let sec = (n["spairport_security_mode"] as? String) ?? "Secured"
                            spList.append(NetworkScanCandidate(
                                ssid: name, bssid: "", rssi: rssi, channel: ch, band: band,
                                isKnownProfile: preferredSSIDs.contains(name), securityType: sec
                            ))
                        }
                    }
                }
            }
        }
        return deduplicateAndRank(spList)
    }

    private static func scanCoreWLANOnly() -> [NetworkScanCandidate] {
        guard let iface = CWWiFiClient.shared().interface() else { return [] }
        let conf = iface.configuration()
        let profiles = conf?.networkProfiles.array as? [CWNetworkProfile] ?? []
        let preferredSSIDs = Set(profiles.compactMap(\.ssid))
        let raw = (try? iface.scanForNetworks(withName: nil)) ?? []
        var out: [NetworkScanCandidate] = []
        for n in raw {
            guard let name = n.ssid, !name.isEmpty else { continue }
            let band = bandName(n.wlanChannel)
            let sec: String
            if n.supportsSecurity(.wpa3Personal) || n.supportsSecurity(.wpa3Enterprise) {
                sec = "WPA3 Personal"
            } else if n.supportsSecurity(.wpa2Personal) || n.supportsSecurity(.wpa2Enterprise) {
                sec = "WPA2 Personal"
            } else if n.supportsSecurity(.none) {
                sec = "Open"
            } else {
                sec = "Secured"
            }
            out.append(NetworkScanCandidate(
                ssid: name,
                bssid: n.bssid ?? "",
                rssi: n.rssiValue,
                channel: n.wlanChannel?.channelNumber ?? 0,
                band: band.isEmpty ? "2.4 GHz" : band,
                isKnownProfile: preferredSSIDs.contains(name),
                securityType: sec
            ))
        }
        return deduplicateAndRank(out)
    }

    /// Evaluates scanned Wi-Fi networks deterministically in pure Swift (< 1 ms, zero AFM calls).
    public static func decideLogicalOrder(current: HealthSnapshot, candidates: [NetworkScanCandidate]) async -> AutoNetworkPlan {
        let t0 = CFAbsoluteTimeGetCurrent()
        let ranked = deduplicateAndRank(candidates)
        guard let top = ranked.first else {
            return AutoNetworkPlan(
                action: "none",
                explanation: "No Wi-Fi networks detected in scan range.",
                durationMs: 0,
                source: .rules
            )
        }

        var seenSSIDs = Set<String>()
        var prioritizedSSIDs: [String] = []
        for c in ranked where seenSSIDs.insert(c.ssid).inserted {
            prioritizedSSIDs.append(c.ssid)
        }

        let currentSSID = current.wifi?.ssid
        let currentRSSI = current.wifi?.rssi ?? 0
        let currentBand = normalizeBand(current.wifi?.band ?? "")
        let ssidRedacted = (currentSSID == nil || currentSSID?.isEmpty == true) && current.hasIP && current.wifi?.associated == true

        let action: String
        let targetSSID: String?
        let explanation: String

        if !current.transport.usesWiFi && current.hasIP && current.grade == .good {
            action = "stay"
            targetSSID = nil
            explanation = "Currently connected via healthy wired Ethernet (\(current.serviceName)). Top nearby Wi-Fi backup is '\(top.ssid)' (\(top.band), \(top.rssi) dBm)."
        } else if ssidRedacted && current.grade == .good && currentRSSI >= -70 {
            action = "stay"
            targetSSID = nil
            explanation = "Current Wi-Fi link is healthy (\(currentRSSI) dBm, \(current.grade.shortLabel)); active SSID is hidden by Location Services, so staying connected."
        } else if let curName = currentSSID, !curName.isEmpty {
            if curName == top.ssid {
                action = "stay"
                targetSSID = nil
                explanation = "Already connected to top-ranked known network '\(curName)' (\(top.band), \(top.rssi) dBm, \(top.securityType))."
            } else if current.grade == .good && currentRSSI >= -67 && (currentBand == "5 GHz" || currentBand == "6 GHz") {
                action = "stay"
                targetSSID = nil
                explanation = "Current connection '\(curName)' already has strong \(currentBand) signal (\(currentRSSI) dBm) and healthy internet; no roam needed."
            } else if top.isKnownProfile && top.rssi >= -75 && (current.grade != .good || top.rssi >= currentRSSI + 8 || (currentBand == "2.4 GHz" && top.band != "2.4 GHz" && top.rssi >= -67)) {
                action = "connect"
                targetSSID = top.ssid
                explanation = "Recommend switching from '\(curName)' (\(currentRSSI) dBm) to saved network '\(top.ssid)' (\(top.band), \(top.rssi) dBm, \(top.securityType)) for stronger signal and higher throughput."
            } else {
                action = "stay"
                targetSSID = nil
                explanation = "Staying on '\(curName)' (\(currentRSSI) dBm); no saved candidate offers a materially stronger link (top scanned: '\(top.ssid)' at \(top.rssi) dBm)."
            }
        } else {
            // Disconnected / offline or weak unassociated state
            if let bestKnown = ranked.first(where: { $0.isKnownProfile && $0.rssi >= -80 }) {
                action = "connect"
                targetSSID = bestKnown.ssid
                explanation = "Selected saved network '\(bestKnown.ssid)' (\(bestKnown.band), \(bestKnown.rssi) dBm, \(bestKnown.securityType)) as the strongest known recovery option."
            } else if top.rssi >= -78 {
                action = "connect"
                targetSSID = top.ssid
                explanation = "No saved profiles in range; '\(top.ssid)' (\(top.band), \(top.rssi) dBm, \(top.securityType)) has the strongest available signal."
            } else {
                action = "none"
                targetSSID = nil
                explanation = "All detected Wi-Fi networks have very weak signal (best: '\(top.ssid)' at \(top.rssi) dBm)."
            }
        }

        let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        NetPilotLogger.shared.log(.info, .roam, ms: elapsed, fields: [
            LogField("event", "wifi_rank_complete"),
            LogField("action", action),
            LogField("target_ssid", targetSSID ?? "-"),
            LogField("candidates", "\(ranked.count)"),
            LogField("ms", String(format: "%.1f", elapsed)),
        ])

        return AutoNetworkPlan(
            targetSSID: targetSSID,
            action: action,
            candidates: ranked,
            prioritizedSSIDs: prioritizedSSIDs,
            explanation: explanation,
            durationMs: elapsed,
            source: .rules
        )
    }

    // MARK: - Roam execution (cooldown + outcome logging)

    private final class CooldownStore: @unchecked Sendable {
        private let lock = NSLock()
        private var lastJoin: [String: Date] = [:]
        func recentJoin(_ ssid: String, within seconds: TimeInterval) -> TimeInterval? {
            lock.lock(); defer { lock.unlock() }
            guard let d = lastJoin[ssid] else { return nil }
            let age = Date().timeIntervalSince(d)
            return age < seconds ? age : nil
        }
        func markJoined(_ ssid: String) { lock.lock(); lastJoin[ssid] = Date(); lock.unlock() }
    }
    private static let cooldowns = CooldownStore()

    /// Never re-join the same SSID within this window after a successful join.
    public static let roamCooldownSeconds: TimeInterval = 60

    /// Resolves the Mac's actual Wi-Fi BSD device (`en0` etc.), never returning an Ethernet interface.
    public static func resolveWiFiBSDDevice() -> String {
        if let cwName = CWWiFiClient.shared().interface()?.interfaceName, !cwName.isEmpty {
            return cwName
        }
        return CommandExecutor.resolvePlaceholders().wifiDevice
    }

    /// Builds safe argument array for `networksetup -setairportnetwork` (zero shell interpolation).
    public static func networksetupJoinArguments(interface: String, targetSSID: String) -> [String] {
        ["-setairportnetwork", interface, targetSSID]
    }

    /// Executes a connection to the chosen network.
    public static func executeConnect(
        to targetSSID: String,
        interface: String? = nil,
        trigger: String = "user_click",
        target: NetworkScanCandidate? = nil,
        runID: String? = nil
    ) async -> CommandExecutionResult {
        let log = NetPilotLogger.shared
        let wifiIface = interface ?? resolveWiFiBSDDevice()
        let wifi = CWWiFiClient.shared().interface()
        let beforeSSID = wifi?.ssid() ?? "<redacted>"
        let beforeRSSI = wifi?.rssiValue() ?? 0
        let beforeBand = wifi.map { Self.bandName($0.wlanChannel()) } ?? ""

        var base: [LogField] = [
            LogField("trigger", trigger),
            LogField("iface", wifiIface),
            LogField("from_ssid", beforeSSID),
            LogField("from_rssi", "\(beforeRSSI)dBm"),
            LogField("from_band", beforeBand),
            LogField("target_ssid", targetSSID),
        ]
        if let t = target {
            base.append(LogField("target_rssi", "\(t.rssi)dBm"))
            base.append(LogField("target_band", t.band))
            base.append(LogField("target_security", t.securityType))
        }

        if let age = cooldowns.recentJoin(targetSSID, within: roamCooldownSeconds) {
            log.log(.notice, .roam, run: runID, fields: base + [
                LogField("radio_cycle", "false"),
                LogField("result", "skipped: cooldown"),
                LogField("last_join_s_ago", String(format: "%.0f", age)),
                LogField("cooldown_s", String(format: "%.0f", roamCooldownSeconds)),
            ])
            return CommandExecutionResult(exitCode: 0, output: "Skipped: already joined \(targetSSID) \(Int(age))s ago (cooldown).",
                                          durationMs: 0, succeeded: true)
        }

        let t0 = CFAbsoluteTimeGetCurrent()

        // 1. Trigger join via native networksetup with argument array (no shell interpolation, no destructive profile rewrite)
        let joinRes = await Shell.run("/usr/sbin/networksetup", networksetupJoinArguments(interface: wifiIface, targetSSID: targetSSID), timeout: 12)

        if joinRes.status == 0 && !joinRes.output.contains("Failed") && !joinRes.output.contains("Error") {
            cooldowns.markJoined(targetSSID)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            log.log(.info, .roam, run: runID, ms: ms, fields: base + [
                LogField("radio_cycle", "false"),
                LogField("result", "success"),
                LogField("outcome", "joined"),
                LogField("ms", String(format: "%.0f", ms)),
            ])
            return CommandExecutionResult(exitCode: 0, output: "Connected to \(targetSSID)", durationMs: joinRes.durationMs, succeeded: true)
        }
        let joinError = LogFmt.oneLine(joinRes.output, max: 200)

        // 2. Fallback: cycle Wi-Fi power via direct argument arrays
        let offRes = await Shell.run("/usr/sbin/networksetup", ["-setairportpower", wifiIface, "off"], timeout: 5)
        try? await Task.sleep(for: .seconds(1))
        let onRes = await Shell.run("/usr/sbin/networksetup", ["-setairportpower", wifiIface, "on"], timeout: 5)
        let cycleResDuration = offRes.durationMs + onRes.durationMs
        let cycleResOutput = onRes.output.isEmpty ? offRes.output : onRes.output

        // Wait for association and DHCP IP assignment (up to 6s)
        var hasIP = false
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 750_000_000)
            let ipCheck = await Shell.run("/usr/sbin/ipconfig", ["getifaddr", wifiIface], timeout: 1.5)
            if !ipCheck.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasIP = true
                break
            }
        }

        let afterIface = CWWiFiClient.shared().interface()
        let currentSSID = afterIface?.ssid()
        let success = currentSSID == targetSSID
        if success { cooldowns.markJoined(targetSSID) }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        var after: [LogField] = [
            LogField("radio_cycle", "true"),
            LogField("result", success ? "success" : "failed"),
            LogField("outcome", success ? "joined" : "failed"),
            LogField("to_ssid", currentSSID ?? "<redacted>"),
            LogField("to_rssi", "\(afterIface?.rssiValue() ?? 0)dBm"),
            LogField("has_ip", hasIP ? "true" : "false"),
            LogField("ms", String(format: "%.0f", ms)),
        ]
        if !success {
            let err = joinError.isEmpty ? LogFmt.oneLine(cycleResOutput, max: 200) : joinError
            after.append(LogField("error", err.isEmpty ? "association did not complete" : err))
        }
        log.log(success ? .info : .error, .roam, run: runID, ms: ms, fields: base + after)

        return CommandExecutionResult(
            exitCode: success ? 0 : 1,
            output: success ? "Associated with \(currentSSID ?? targetSSID)" : (joinRes.output.isEmpty ? "Failed to associate" : joinRes.output),
            durationMs: joinRes.durationMs + cycleResDuration,
            succeeded: success
        )
    }

    private static func bandName(_ ch: CWChannel?) -> String {
        guard let ch else { return "" }
        switch ch.channelBand {
        case .band2GHz: return "2.4 GHz"
        case .band5GHz: return "5 GHz"
        case .band6GHz: return "6 GHz"
        case .bandUnknown: return ""
        @unknown default: return ""
        }
    }
}
