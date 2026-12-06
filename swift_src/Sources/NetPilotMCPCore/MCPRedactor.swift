import Foundation
import NetPilotCore

public enum MCPRedactor {

    public static func redactString(_ text: String, snapshot: HealthSnapshot? = nil) -> String {
        let ssid = snapshot?.wifi?.ssid
        let scrubSSID: String? = (ssid?.isEmpty == false && ssid != "Unknown" && !ssid!.hasPrefix("<")) ? ssid : nil
        return NetworkDossierReport.redactText(text, ssidToScrub: scrubSSID)
    }

    public static func redactCommandPreview(_ command: String, snapshot: HealthSnapshot) -> String {
        var out = redactString(command, snapshot: snapshot)
        if let router = snapshot.router, !router.isEmpty {
            out = out.replacingOccurrences(of: router, with: NetworkDossierReport.redactIP(router))
        }
        return out
    }

    public static func snapshotDTO(_ s: HealthSnapshot, redact: Bool) -> [String: Any] {
        let rawSSID = s.wifi?.ssid
        let shownSSID: Any = rawSSID.map { redact ? NetworkDossierReport.redactSSID($0) : $0 } ?? NSNull()
        let shownBSSID: Any = s.wifi?.bssid.map { redact ? NetworkDossierReport.redactMAC($0) : $0 } ?? NSNull()
        let rawIP = s.ip ?? s.ipv6
        let shownIP: Any = rawIP.map { redact ? NetworkDossierReport.redactIP($0) : $0 } ?? NSNull()
        let shownRouter: Any = s.router.map { redact ? NetworkDossierReport.redactIP($0) : $0 } ?? NSNull()

        var dict: [String: Any] = [
            "transport": s.transport.rawValue,
            "grade": s.grade.shortLabel,
            "headline": redact ? redactString(s.headline, snapshot: s) : s.headline,
            "interface": s.interface,
            "service_name": s.serviceName,
            "ip": shownIP,
            "gateway": shownRouter,
            "latency_ms": s.latencyMs ?? NSNull(),
            "jitter_ms": s.jitterMs ?? NSNull(),
            "packet_loss_pct": s.packetLossPct,
            "dns_system_ms": s.dnsSystemMs ?? NSNull(),
            "web_reachable": s.webReachable,
            "captive_portal": s.captivePortal ?? false,
            "is_benign_expected_overlay": s.resolver.isBenignExpectedOverlay,
            "overlay_name": s.resolver.overlayName ?? NSNull(),
        ]
        if let w = s.wifi {
            dict["wifi"] = [
                "ssid": shownSSID,
                "bssid": shownBSSID,
                "rssi_dbm": w.rssi,
                "noise_dbm": w.noise,
                "tx_rate_mbps": Int(w.txRateMbps),
                "channel": w.channel,
                "band": w.band,
            ]
        }
        if let eth = s.ethernetMetrics {
            dict["ethernet"] = [
                "bsd_device": eth.bsdDevice,
                "is_active": eth.isActive,
                "link_speed_mbps": eth.linkSpeedMbps ?? NSNull(),
                "duplex": eth.duplex.rawValue,
                "total_error_delta": eth.totalErrorDelta,
            ]
        }
        return dict
    }

    public static func evidenceDTO(_ e: ParsedEvidence) -> [String: Any] {
        [
            "has_path_mtu_blackhole": e.hasPathMTUBlackhole,
            "has_reduced_path_mtu": e.hasReducedPathMTU,
            "has_stale_proxy": e.hasStaleProxy,
            "has_broken_global_ipv6": e.hasBrokenGlobalIPv6,
            "gateway_reachable": e.gatewayReachable ?? NSNull(),
            "gateway_rtt_ms": e.gatewayRTTMs ?? NSNull(),
            "cloudflare_dns_ms": e.cloudflareDNSMs ?? NSNull(),
            "google_dns_ms": e.googleDNSMs ?? NSNull(),
            "tls_handshake_succeeded": e.tlsHandshakeSucceeded ?? NSNull(),
            "awdl_active": e.awdlActive,
            "executed_probes": e.executedProbes,
        ]
    }
}
