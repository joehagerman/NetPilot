import SwiftUI
import NetPilotCore

struct AutoNetworkCard: View {
    let plan: AutoNetworkPlan?
    let isScanning: Bool
    let isConnecting: Bool
    var scanStepStatus: String = ""
    var lastScannedAt: Date? = nil
    let onScanAndOptimize: () -> Void
    let onConnect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.blue)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Smart Wi-Fi Ranking")
                            .font(.system(size: 13, weight: .semibold, design: .default))
                            .foregroundStyle(.primary)
                        ElapsedAgeBadge(
                            since: lastScannedAt,
                            isRefreshing: isScanning,
                            onRefresh: (isScanning || isConnecting) ? nil : onScanAndOptimize
                        )
                    }
                    Text("Ranks nearby networks deterministically by saved profile, signal strength, band, and security.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isScanning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(scanStepStatus.isEmpty ? "Scanning..." : scanStepStatus)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.blue)
                    }
                } else {
                    Button(action: onScanAndOptimize) {
                        HStack(spacing: 4) {
                            Image(systemName: "wifi.circle")
                            Text("Scan Nearby Wi-Fi")
                        }
                        .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .controlSize(.small)
                }
            }

            if let p = plan {
                // Decision Banner
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: p.action == "connect" ? "arrow.triangle.swap" : "checkmark.seal.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(p.action == "connect" ? Color.blue : Color.green)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(p.action == "connect" ? "Recommendation: Switch Wi-Fi Network" : "Verdict: Current Network Optimal")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)

                                Spacer()

                                if let target = p.targetSSID, p.action == "connect" {
                                    Button(action: { onConnect(target) }) {
                                        if isConnecting {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            HStack(spacing: 4) {
                                                Image(systemName: "link")
                                                Text("Connect to \(target)")
                                            }
                                            .font(.system(size: 11, weight: .semibold))
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.blue)
                                    .controlSize(.small)
                                    .disabled(isConnecting)
                                }
                            }

                            Text(p.explanation)
                                .font(.system(size: 12, design: .default))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.8))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                // Prioritized Networks Table (identified by "\(c.ssid)_\(c.band)_\(c.bssid)" so dual-band/mesh APs stay distinct)
                if !p.candidates.isEmpty {
                    let orderedCandidates: [NetworkScanCandidate] = {
                        var seen = Set<String>()
                        var out: [NetworkScanCandidate] = []
                        for ssid in p.prioritizedSSIDs {
                            for c in p.candidates where c.ssid == ssid {
                                let rowKey = "\(c.ssid)_\(c.band)_\(c.bssid)"
                                if seen.insert(rowKey).inserted {
                                    out.append(c)
                                }
                            }
                        }
                        for c in p.candidates {
                            let rowKey = "\(c.ssid)_\(c.band)_\(c.bssid)"
                            if seen.insert(rowKey).inserted {
                                out.append(c)
                            }
                        }
                        return out
                    }()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ranked Candidates (Deterministic Signal, Band & Profile Scoring):")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)

                        ForEach(Array(orderedCandidates.prefix(6)), id: \.id) { c in
                            HStack(spacing: 8) {
                                Image(systemName: c.isKnownProfile ? "star.fill" : "wifi")
                                    .font(.system(size: 10))
                                    .foregroundStyle(c.isKnownProfile ? Color.yellow : Color.secondary)

                                Text(c.ssid)
                                    .font(.system(size: 11, weight: c.ssid == p.targetSSID ? .bold : .medium))
                                    .foregroundStyle(.primary)

                                if c.isKnownProfile {
                                    Text("Known Profile")
                                        .font(.system(size: 9, weight: .medium))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.15))
                                        .foregroundStyle(Color.blue)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }

                                Spacer()

                                Text(c.band)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                Text("\(c.rssi) dBm")
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .foregroundStyle(c.rssi >= -67 ? Color.green : (c.rssi >= -75 ? Color.orange : Color.red))

                                if c.ssid == p.targetSSID && p.action == "connect" && c.id == orderedCandidates.first(where: { $0.ssid == p.targetSSID })?.id {
                                    Text("Top Pick")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.blue.opacity(0.18))
                                        .foregroundStyle(Color.blue)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(16)
        .background(Color.blue.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.blue.opacity(0.22), lineWidth: 1)
        )
    }
}
