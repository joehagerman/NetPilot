import SwiftUI
import NetPilotCore

struct AutoNetworkCard: View {
    let plan: AutoNetworkPlan?
    let isScanning: Bool
    let isConnecting: Bool
    let onScanAndOptimize: () -> Void
    let onConnect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.cyan)
                
                Text("Autonomous Network Roaming & Selection")
                    .font(.system(size: 13, weight: .semibold, design: .default))
                    .foregroundStyle(.primary)

                Spacer()

                if isScanning {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("AFM Scanning & Reasoning...")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button(action: onScanAndOptimize) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("Scan & Rank")
                        }
                        .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if let p = plan {
                // AFM Decision Banner
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: p.action == "connect" ? "sparkles" : "checkmark.seal.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(p.action == "connect" ? Color.purple : Color.green)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(p.action == "connect" ? "AFM Recommendation: Switch Network" : "AFM Verdict: Current Network Optimal")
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

                // Prioritized Networks Table
                if !p.candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ranked Candidates (Evaluated on Apple Neural Engine):")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)

                        ForEach(Array(p.candidates.prefix(4)), id: \.ssid) { c in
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

                                if c.ssid == p.targetSSID && p.action == "connect" {
                                    Text("AFM Pick")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.purple.opacity(0.2))
                                        .foregroundStyle(Color.purple)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(.top, 4)
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.purple)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Autonomous Environmental Network Order")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("Scans all in-range Wi-Fi networks and lets the Apple Foundation Model rank and connect to the most logical target based on known profiles, frequency band, and signal strength.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button(action: onScanAndOptimize) {
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                            Text("Scan Networks")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
