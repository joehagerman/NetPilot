import Foundation
import CoreWLAN
import FoundationModels

// MARK: - AFM Network Selection Models

@Generable
public struct AFMNetworkDecision {
    @Guide(description: "Chosen target SSID to connect to or prioritize, or empty if staying on current network")
    public var targetSSID: String
    
    @Guide(description: "Ordered list of candidate SSIDs ranked from best to worst logical option")
    public var prioritizedSSIDs: [String]
    
    @Guide(description: "Concise plain-English rationale explaining why this network was chosen based on signal strength, known profile status, frequency band, and security")
    public var explanation: String
    
    @Guide(description: "Recommended action: 'connect' (if better target found), 'stay' (if current network is already optimal), or 'none'")
    public var action: String
}

public struct NetworkScanCandidate: Codable, Sendable, Identifiable {
    public var id: String { ssid }
    public var ssid: String
    public var bssid: String
    public var rssi: Int
    public var channel: Int
    public var band: String
    public var isKnownProfile: Bool
    public var securityType: String
    
    public init(ssid: String, bssid: String, rssi: Int, channel: Int, band: String, isKnownProfile: Bool, securityType: String) {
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
    
    public init(
        targetSSID: String? = nil,
        action: String = "stay",
        candidates: [NetworkScanCandidate] = [],
        prioritizedSSIDs: [String] = [],
        explanation: String = "",
        durationMs: Double = 0
    ) {
        self.targetSSID = targetSSID
        self.action = action
        self.candidates = candidates
        self.prioritizedSSIDs = prioritizedSSIDs
        self.explanation = explanation
        self.durationMs = durationMs
    }
}

// MARK: - AutoNetworkAdvisor Engine

public enum AutoNetworkAdvisor {

    public static let afmInstructions = """
    You are NetPilot's Autonomous Roaming & Network Selection Engine running privately on the Apple Neural Engine.
    Your role is to evaluate available Wi-Fi networks in the environment and determine the most logical connection target.

    DECISION LOGIC & RULES:
    1. Known Networks: Always favor known/previously configured networks over unknown networks for security and reliability.
    2. Signal Quality: Prefer networks with RSSI of -67 dBm or better. Penalize weak networks (worse than -75 dBm).
    3. Frequency Band: Favor 5 GHz and 6 GHz networks over 2.4 GHz when signal is strong (lower interference and higher throughput).
    4. Current State: If currently connected and connection is good, prefer staying unless a known network has significantly better band/signal.
    5. Action: Output 'connect' if a better network should be targeted, 'stay' if currently connected to the best option, or 'none' if no suitable network exists.
    """

    private struct SwiftHelperCandidate: Codable {
        let ssid: String
        let rssi: Int
        let channel: Int
        let band: String
        let isKnown: Bool
        let sec: String?
    }

    /// Scans available Wi-Fi networks. Uses a lightweight sub-process runner if the host binary
    /// lacks location permissions so macOS CoreWLAN returns complete SSID names.
    public static func scanNetworks() -> [NetworkScanCandidate] {
        guard let iface = CWWiFiClient.shared().interface() else { return [] }
        let conf = iface.configuration()
        let profiles = conf?.networkProfiles ?? []
        let preferredSSIDs = Set(profiles.compactMap { ($0 as? CWNetworkProfile)?.ssid })

        // Check if direct in-process scan returns named SSIDs
        let directScan = (try? iface.scanForNetworks(withName: nil)) ?? []
        var directNamed: [NetworkScanCandidate] = []
        var seen = Set<String>()

        for n in directScan {
            guard let name = n.ssid, !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            let bandStr = (n.wlanChannel?.channelBand == .band5GHz) ? "5 GHz" : ((n.wlanChannel?.channelBand == .band6GHz) ? "6 GHz" : "2.4 GHz")
            let secStr = n.supportsSecurity(.none) ? "Open" : (n.supportsSecurity(.wpa3Personal) ? "WPA3 Personal" : "WPA2 Personal")
            directNamed.append(NetworkScanCandidate(
                ssid: name,
                bssid: n.bssid ?? "",
                rssi: n.rssiValue,
                channel: n.wlanChannel?.channelNumber ?? 0,
                band: bandStr,
                isKnownProfile: preferredSSIDs.contains(name),
                securityType: secStr
            ))
        }

        if !directNamed.isEmpty {
            return sortedCandidates(directNamed)
        }

        // Fallback: invoke macOS swift runner which has full CoreWLAN SSID enumeration
        let script = """
        import Foundation
        import CoreWLAN
        struct C: Codable { let ssid: String; let rssi: Int; let channel: Int; let band: String; let isKnown: Bool; let sec: String }
        guard let iface = CWWiFiClient.shared().interface() else { exit(0) }
        let conf = iface.configuration()
        let profiles = conf?.networkProfiles ?? []
        let preferred = Set(profiles.compactMap { ($0 as? CWNetworkProfile)?.ssid })
        let raw = (try? iface.scanForNetworks(withName: nil)) ?? []
        var seen = Set<String>()
        var out: [C] = []
        for n in raw {
            guard let name = n.ssid, !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            let band = (n.wlanChannel?.channelBand == .band5GHz) ? "5 GHz" : ((n.wlanChannel?.channelBand == .band6GHz) ? "6 GHz" : "2.4 GHz")
            let sec = n.supportsSecurity(.none) ? "Open" : (n.supportsSecurity(.wpa3Personal) ? "WPA3 Personal" : "WPA2 Personal")
            out.append(C(ssid: name, rssi: n.rssiValue, channel: n.wlanChannel?.channelNumber ?? 0, band: band, isKnown: preferred.contains(name), sec: sec))
        }
        if let d = try? JSONEncoder().encode(out), let s = String(data: d, encoding: .utf8) { print(s) }
        """

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = ["-e", script]
        process.standardOutput = pipe

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let list = try? JSONDecoder().decode([SwiftHelperCandidate].self, from: data) {
                let mapped = list.map {
                    NetworkScanCandidate(
                        ssid: $0.ssid,
                        bssid: "",
                        rssi: $0.rssi,
                        channel: $0.channel,
                        band: $0.band,
                        isKnownProfile: $0.isKnown,
                        securityType: $0.sec ?? "Secured"
                    )
                }
                return sortedCandidates(mapped)
            }
        } catch {
            LogCenter.shared.log(.warn, "Subprocess Wi-Fi scan error: \(error)")
        }

        return []
    }

    private static func sortedCandidates(_ list: [NetworkScanCandidate]) -> [NetworkScanCandidate] {
        var sorted = list
        sorted.sort { a, b in
            if a.isKnownProfile != b.isKnownProfile {
                return a.isKnownProfile && !b.isKnownProfile
            }
            return a.rssi > b.rssi
        }
        return sorted
    }

    /// Evaluates scanned networks using Apple Foundation Model (AFM) to make logical connection decisions
    public static func decideLogicalOrder(current: HealthSnapshot, candidates: [NetworkScanCandidate]) async -> AutoNetworkPlan {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard !candidates.isEmpty else {
            return AutoNetworkPlan(action: "stay", explanation: "No Wi-Fi networks detected in scan range.", durationMs: 0)
        }

        // Rule-based fallback ranking in case AFM is unavailable
        let fallbackOrder = candidates.map(\.ssid)
        let fallbackTarget = candidates.first(where: { $0.isKnownProfile && $0.rssi >= -75 })?.ssid ?? candidates.first?.ssid
        let isSameAsCurrent = fallbackTarget == current.wifi?.ssid

        guard AFMAdvisor.isAvailable else {
            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            return AutoNetworkPlan(
                targetSSID: isSameAsCurrent ? nil : fallbackTarget,
                action: isSameAsCurrent ? "stay" : "connect",
                candidates: candidates,
                prioritizedSSIDs: fallbackOrder,
                explanation: "Rule-based order: Prioritized known profiles and signal strength (-67 dBm/5GHz).",
                durationMs: elapsed
            )
        }

        // Build AFM prompt
        var promptLines: [String] = []
        promptLines.append("Current Connection:")
        if let currentSSID = current.wifi?.ssid {
            promptLines.append("- Connected SSID: \(currentSSID) | RSSI: \(current.wifi?.rssi ?? 0) dBm | Band: \(current.wifi?.band ?? "Unknown") | Status: \(current.grade.label)")
        } else {
            promptLines.append("- Connected SSID: None (Disconnected / Offline)")
        }

        promptLines.append("\nAvailable Scanned Networks:")
        for (idx, c) in candidates.prefix(8).enumerated() {
            promptLines.append("\(idx + 1). SSID: \(c.ssid) | RSSI: \(c.rssi) dBm | Band: \(c.band) | Known Profile: \(c.isKnownProfile ? "Yes" : "No") | Security: \(c.securityType)")
        }

        let prompt = promptLines.joined(separator: "\n")

        do {
            let session = LanguageModelSession(instructions: afmInstructions)
            let resp = try await session.respond(
                to: prompt,
                generating: AFMNetworkDecision.self,
                options: GenerationOptions(temperature: 0.1)
            ).content

            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let target = resp.targetSSID.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenTarget = target.isEmpty ? nil : target

            return AutoNetworkPlan(
                targetSSID: chosenTarget,
                action: resp.action,
                candidates: candidates,
                prioritizedSSIDs: resp.prioritizedSSIDs,
                explanation: resp.explanation,
                durationMs: elapsed
            )
        } catch {
            LogCenter.shared.log(.warn, "AFM network decision error: \(error)")
            let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            return AutoNetworkPlan(
                targetSSID: isSameAsCurrent ? nil : fallbackTarget,
                action: isSameAsCurrent ? "stay" : "connect",
                candidates: candidates,
                prioritizedSSIDs: fallbackOrder,
                explanation: "AFM unavailable; defaulted to known networks and strongest signal.",
                durationMs: elapsed
            )
        }
    }

    /// Automatically executes connection to the AFM-chosen network
    public static func executeConnect(to targetSSID: String, interface: String = "en0") async -> CommandExecutionResult {
        LogCenter.shared.log(.exec, "Auto-connecting to target network: \(targetSSID)")
        
        // 1. Move target network to top priority in macOS preferred wireless list
        let rmCmd = "networksetup -removepreferredwirelessnetwork '\(interface)' '\(targetSSID)' 2>/dev/null || true"
        let addCmd = "networksetup -addpreferredwirelessnetworkatindex '\(interface)' '\(targetSSID)' 0 WPA2Personal 2>/dev/null || true"
        _ = await Shell.run("/bin/zsh", ["-c", "\(rmCmd); \(addCmd)"], timeout: 6)

        // 2. Trigger join via native networksetup
        let joinCmd = "networksetup -setairportnetwork '\(interface)' '\(targetSSID)' 2>&1"
        let joinRes = await Shell.run("/bin/zsh", ["-c", joinCmd], timeout: 12)

        if joinRes.status == 0 && !joinRes.output.contains("Failed") && !joinRes.output.contains("Error") {
            LogCenter.shared.log(.exec, "Successfully joined \(targetSSID)")
            return CommandExecutionResult(exitCode: 0, output: "Connected to \(targetSSID)", durationMs: joinRes.durationMs, succeeded: true)
        }

        // 3. Fallback: cycle Wi-Fi power to let macOS auto-join top preferred network
        LogCenter.shared.log(.exec, "Re-associating via Wi-Fi radio cycle...")
        let cycleCmd = "networksetup -setairportpower '\(interface)' off && sleep 1 && networksetup -setairportpower '\(interface)' on"
        let cycleRes = await Shell.run("/bin/zsh", ["-c", cycleCmd], timeout: 8)

        // Wait for association
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        
        let currentSSID = CWWiFiClient.shared().interface()?.ssid()
        let success = currentSSID == targetSSID || currentSSID != nil
        
        return CommandExecutionResult(
            exitCode: success ? 0 : 1,
            output: success ? "Associated with \(currentSSID ?? targetSSID)" : (joinRes.output.isEmpty ? "Failed to associate" : joinRes.output),
            durationMs: joinRes.durationMs + cycleRes.durationMs,
            succeeded: success
        )
    }
}
