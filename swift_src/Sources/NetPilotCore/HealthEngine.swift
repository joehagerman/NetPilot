import Foundation
import CoreWLAN

/// Collects a full HealthSnapshot with every probe running concurrently.
/// Typical: ~1.5 s. Worst case is bounded at ~4.5 s (satellite / dead links).
/// Read-only: never toggles the radio, renews DHCP, or changes settings.
public enum HealthEngine {

    public static func check() async -> HealthSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        var s = HealthSnapshot()

        let wifi = readWiFi()
        s.interface = wifi.interface
        s.wifi = wifi.link

        // Stage 1: addressing (fast, local)
        let ifaceName = s.interface
        async let ipR = Shell.run("/usr/sbin/ipconfig", ["getifaddr", ifaceName], timeout: 2)
        async let rtR = Shell.run("/usr/sbin/ipconfig", ["getoption", ifaceName, "router"], timeout: 2)
        async let svc = serviceName(for: ifaceName)
        s.ip = nonEmpty(await ipR.output)
        s.router = nonEmpty(await rtR.output)
        s.serviceName = await svc

        guard s.hasIP else {
            s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
            HealthGrader.grade(&s)
            return s
        }

        // Stage 2: every network probe in parallel
        let router = s.router
        let service = s.serviceName
        async let internet = ping("1.1.1.1", count: 10, deadline: 4)
        async let gateway: PingStats? = router == nil ? nil : ping(router!, count: 3, deadline: 2)
        async let dnsSys = dig(server: nil)
        async let dnsCF = dig(server: "1.1.1.1")
        async let dnsG = dig(server: "8.8.8.8")
        async let web = captiveCheck()
        async let resolvers = systemResolvers()
        async let custom = customDNS(service: service)
        async let mac: String? = router == nil ? nil : arpMAC(router!)

        s.internetPing = await internet
        s.gatewayPing = await gateway
        s.dnsSystemMs = await dnsSys
        s.dnsCloudflareMs = await dnsCF
        s.dnsGoogleMs = await dnsG
        let w = await web
        s.webReachable = w.reachable
        s.webResponseMs = w.ms
        s.captivePortal = w.captive
        s.dnsServers = await resolvers
        s.customDNS = await custom
        s.routerMAC = await mac

        // Name + history from macOS's own known-network store
        s.profile = NetworkProfiles.lookup(ssid: s.wifi?.ssid, bssid: s.wifi?.bssid, routerIP: s.router, routerMAC: s.routerMAC)
        if s.wifi?.ssid == nil, let p = s.profile, s.wifi?.associated == true {
            s.wifi?.ssid = p.ssid
            s.wifi?.ssidSource = "Known-network match (\(p.matchedBy))"
        }

        s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        HealthGrader.grade(&s)
        return s
    }

    // MARK: - Wi-Fi (CoreWLAN, in-process, instant)

    static func readWiFi() -> (interface: String, link: WiFiLink?) {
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

    // MARK: - Probes

    static func ping(_ host: String, count: Int, deadline: Int) async -> PingStats? {
        let r = await Shell.run("/sbin/ping", ["-c", "\(count)", "-i", "0.2", "-t", "\(deadline)", "-q", host],
                                timeout: Double(deadline) + 1.5)
        return PingStats.parse(r.output)
    }

    static func dig(server: String?) async -> Double? {
        var args = ["+tries=1", "+time=2", "+noall", "+stats", "apple.com", "A"]
        if let server { args.insert("@\(server)", at: 0) }
        let r = await Shell.run("/usr/bin/dig", args, timeout: 3)
        guard let range = r.output.range(of: #"Query time: (\d+) msec"#, options: .regularExpression) else { return nil }
        let digits = r.output[range].filter(\.isNumber)
        return Double(digits)
    }

    /// Apple's own captive-portal probe. Uses curl so ATS doesn't block plain HTTP.
    static func captiveCheck() async -> (reachable: Bool, captive: Bool?, ms: Double?) {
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

    static func arpMAC(_ ip: String) async -> String? {
        let r = await Shell.run("/usr/sbin/arp", ["-n", ip], timeout: 2)
        guard let at = r.output.range(of: " at ") else { return nil }
        let mac = r.output[at.upperBound...].split(separator: " ").first.map(String.init) ?? ""
        return mac.contains(":") ? NetworkProfiles.normalizeMAC(mac) : nil
    }

    static func systemResolvers() async -> [String] {
        let r = await Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 2)
        var out: [String] = []
        for line in r.output.split(separator: "\n") where line.contains("nameserver[") {
            if let c = line.firstIndex(of: ":") {
                let ns = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                if !ns.isEmpty, !out.contains(ns) { out.append(ns) }
            }
        }
        return Array(out.prefix(4))
    }

    static func customDNS(service: String) async -> [String] {
        let r = await Shell.run("/usr/sbin/networksetup", ["-getdnsservers", service], timeout: 3)
        if r.output.contains("aren't any") || r.output.contains("Error") { return [] }
        return r.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private actor ServiceCache {
        static let shared = ServiceCache()
        private var cache: [String: String] = [:]
        func get(_ key: String) -> String? { cache[key] }
        func set(_ key: String, _ val: String) { cache[key] = val }
    }

    static func serviceName(for device: String) async -> String {
        if let hit = await ServiceCache.shared.get(device) { return hit }
        
        let r = await Shell.run("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 3)
        var port: String?
        var name = "Wi-Fi"
        for line in r.output.split(separator: "\n") {
            if line.hasPrefix("Hardware Port: ") { port = String(line.dropFirst(15)) }
            if line == "Device: \(device)", let port { name = port; break }
        }
        
        await ServiceCache.shared.set(device, name)
        return name
    }

    private static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
