import Foundation
import CoreWLAN

/// Collects a HealthSnapshot on explicit demand, starting from the fast native `HeartbeatCollector`
/// and running extended interface metadata only when needed.
public enum HealthEngine {

    public static func check() async -> HealthSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        var s = await HeartbeatCollector.collectNative()

        guard s.hasIP else {
            s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
            HealthGrader.grade(&s)
            return s
        }

        // Read lightweight local interface metadata (MTU, IPv6 mode, router MAC) in parallel
        let iface = s.interface
        let service = s.serviceName
        let router = s.router

        async let infoOut = Shell.run("/usr/sbin/networksetup", ["-getinfo", service], timeout: 1.5)
        async let mtuOut = Shell.run("/usr/sbin/networksetup", ["-getMTU", iface], timeout: 1.5)
        async let mac: String? = router == nil ? nil : arpMAC(router!)
        async let ifaceOut = Shell.run("/sbin/ifconfig", [iface], timeout: 1.5)

        let infoText = await infoOut.output
        if infoText.localizedCaseInsensitiveContains("IPv6: Automatic") {
            s.currentIPv6Mode = "automatic"
        } else if infoText.localizedCaseInsensitiveContains("IPv6: Link-local") {
            s.currentIPv6Mode = "link_local"
        } else if infoText.localizedCaseInsensitiveContains("IPv6: Off") {
            s.currentIPv6Mode = "off"
        }

        let mtuText = await mtuOut.output
        if let mtuVal = mtuText.split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }).first {
            s.currentMTU = mtuVal
        }

        s.routerMAC = await mac
        let ifText = await ifaceOut.output
        s.isConstrained = ifText.localizedCaseInsensitiveContains("constrained") || (s.ip ?? "").hasPrefix("172.20.10.")

        if s.profile == nil {
            s.profile = NetworkProfiles.lookup(ssid: s.wifi?.ssid, bssid: s.wifi?.bssid, routerIP: s.router, routerMAC: s.routerMAC)
            if s.wifi?.ssid == nil, let p = s.profile, s.wifi?.associated == true {
                s.wifi?.ssid = p.ssid
                s.wifi?.ssidSource = "Known-network match (\(p.matchedBy))"
            }
        }

        s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        HealthGrader.grade(&s)
        return s
    }

    // MARK: - Wi-Fi (CoreWLAN, in-process, instant)

    public static func readWiFi() -> (interface: String, link: WiFiLink?) {
        guard let iface = CWWiFiClient.shared().interface() else { return ("en0", nil) }
        var l = WiFiLink()
        l.powerOn = iface.powerOn()
        l.rssi = iface.rssiValue()
        l.noise = iface.noiseMeasurement()
        l.txRateMbps = iface.transmitRate()
        l.bssid = iface.bssid()
        if let ch = iface.wlanChannel() {
            l.channel = ch.channelNumber
            switch ch.channelBand {
            case .band2GHz: l.band = "2.4 GHz"
            case .band5GHz: l.band = "5 GHz"
            case .band6GHz: l.band = "6 GHz"
            default: l.band = ch.channelNumber > 14 ? "5 GHz" : "2.4 GHz"
            }
        }
        if let name = iface.ssid(), !name.isEmpty {
            l.ssid = name
            l.ssidSource = "CoreWLAN"
        }
        return (iface.interfaceName ?? "en0", l)
    }

    // MARK: - Targeted Probes

    public static func ping(_ host: String, count: Int, deadline: Int) async -> PingStats? {
        let r = await Shell.run("/sbin/ping", ["-c", "\(count)", "-i", "0.2", "-t", "\(deadline)", "-q", host],
                                timeout: Double(deadline) + 1.5)
        return PingStats.parse(r.output)
    }

    public static func ping6(_ host: String, count: Int, timeout: Double) async -> PingStats? {
        let r = await Shell.run("/sbin/ping6", ["-c", "\(count)", "-i", "0.2", "-q", host], timeout: timeout)
        return PingStats.parse(r.output)
    }

    public static func dig(server: String?) async -> Double? {
        var args = ["+tries=1", "+time=2", "+noall", "+stats", "apple.com", "A"]
        if let server { args.insert("@\(server)", at: 0) }
        let r = await Shell.run("/usr/bin/dig", args, timeout: 3)
        guard let range = r.output.range(of: #"Query time: (\d+) msec"#, options: .regularExpression) else { return nil }
        let digits = r.output[range].filter(\.isNumber)
        return Double(digits)
    }

    public static func captiveCheck() async -> (reachable: Bool, captive: Bool?, ms: Double?) {
        let marker = "__NP__"
        let r = await Shell.run("/usr/bin/curl", ["-s", "-m", "4", "-o", "-", "-w", "\n\(marker)%{http_code} %{time_total}",
                                                  "http://captive.apple.com/hotspot-detect.html"], timeout: 5)
        guard let mr = r.output.range(of: marker) else { return (false, nil, nil) }
        let body = r.output[..<mr.lowerBound]
        let tail = r.output[mr.upperBound...].split(separator: " ")
        let code = Int(tail.first ?? "0") ?? 0
        let secs = Double(tail.dropFirst().first ?? "") ?? 0
        if code == 0 { return (false, nil, nil) }
        let captive = !(code == 200 && body.contains("Success"))
        return (true, captive, secs * 1000)
    }

    public static func arpMAC(_ ip: String) async -> String? {
        let r = await Shell.run("/usr/sbin/arp", ["-n", ip], timeout: 2)
        guard let at = r.output.range(of: " at ") else { return nil }
        let mac = r.output[at.upperBound...].split(separator: " ").first.map(String.init) ?? ""
        return mac.contains(":") ? NetworkProfiles.normalizeMAC(mac) : nil
    }

    public static func parseResolvers(from scutilOutput: String) -> [String] {
        var out: [String] = []
        for line in scutilOutput.split(separator: "\n") where line.contains("nameserver[") {
            if let c = line.firstIndex(of: ":") {
                let ns = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                if !ns.isEmpty, !out.contains(ns) { out.append(ns) }
            }
        }
        return Array(out.prefix(4))
    }
}
