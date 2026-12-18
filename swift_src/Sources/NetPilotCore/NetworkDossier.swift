import Foundation

public struct DossierLink: Codable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let url: String

    public init(id: String, label: String, url: String) {
        self.id = id
        self.label = label
        self.url = url
    }
}

public struct NetworkDossierReport: Codable, Sendable {
    public let generatedAt: String
    public let spxPath: String
    public let ssid: String
    public let bssid: String
    public let interfaceName: String
    public let gateway: String
    public let localIP: String
    public let dnsServers: [String]
    public let hardwareSummary: String
    public let wifiSummary: String
    public let firewallSummary: String
    public let locationsSummary: String
    public let volumesSummary: String
    public let liveTelemetrySnippet: String
    public let links: [DossierLink]

    public init(
        generatedAt: String,
        spxPath: String,
        ssid: String,
        bssid: String,
        interfaceName: String,
        gateway: String,
        localIP: String,
        dnsServers: [String],
        hardwareSummary: String,
        wifiSummary: String,
        firewallSummary: String,
        locationsSummary: String,
        volumesSummary: String,
        liveTelemetrySnippet: String,
        links: [DossierLink]
    ) {
        self.generatedAt = generatedAt
        self.spxPath = spxPath
        self.ssid = ssid
        self.bssid = bssid
        self.interfaceName = interfaceName
        self.gateway = gateway
        self.localIP = localIP
        self.dnsServers = dnsServers
        self.hardwareSummary = hardwareSummary
        self.wifiSummary = wifiSummary
        self.firewallSummary = firewallSummary
        self.locationsSummary = locationsSummary
        self.volumesSummary = volumesSummary
        self.liveTelemetrySnippet = liveTelemetrySnippet
        self.links = links
    }

    public func formattedText(redact: Bool) -> String {
        let shownSSID = redact ? Self.redactSSID(ssid) : ssid
        let shownIP = redact ? Self.redactIP(localIP) : localIP
        let shownBSSID = redact ? Self.redactMAC(bssid) : bssid
        let shownGW = redact ? Self.redactIP(gateway) : gateway
        let scrubSSID: String? = (redact && !ssid.isEmpty && ssid != "Unknown" && ssid != "--" && !ssid.hasPrefix("<")) ? ssid : nil
        let shownHW = redact ? Self.redactText(hardwareSummary, ssidToScrub: scrubSSID) : hardwareSummary
        let shownWiFi = redact ? Self.redactText(wifiSummary, ssidToScrub: scrubSSID) : wifiSummary
        let shownFW = redact ? Self.redactText(firewallSummary, ssidToScrub: scrubSSID) : firewallSummary
        let shownLoc = redact ? Self.redactText(locationsSummary, ssidToScrub: scrubSSID) : locationsSummary
        let shownVol = redact ? Self.redactText(volumesSummary, ssidToScrub: scrubSSID) : volumesSummary
        let shownLive = redact ? Self.redactText(liveTelemetrySnippet, ssidToScrub: scrubSSID) : liveTelemetrySnippet

        let shownDNS = redact ? dnsServers.map { Self.redactIP($0) } : dnsServers
        let shownLinks = links.map { link -> String in
            let safeURL = redact ? Self.redactText(link.url, ssidToScrub: scrubSSID) : link.url
            return "\(link.label): \(safeURL)"
        }

        var lines: [String] = [
            "NetPilot Wi-Fi & Network Dossier",
            "Generated: \(generatedAt)",
            "SSID: \(shownSSID)",
            "BSSID: \(shownBSSID)",
            "Interface: \(interfaceName)",
            "Local IP: \(shownIP)",
            "Gateway: \(shownGW)",
            "DNS Servers: \(shownDNS.joined(separator: ", "))",
            "",
            "[System Information — Network]",
            shownHW,
            "",
            "[System Information — Wi-Fi / AirPort]",
            shownWiFi,
            "",
            "[System Information — Firewall]",
            shownFW,
            "",
            "[System Information — Locations]",
            shownLoc,
            "",
            "[System Information — WWAN]",
            shownVol,
            "",
            "[Live Telemetry]",
            shownLive,
            "",
            "[Links]"
        ]
        lines.append(contentsOf: shownLinks)
        return lines.joined(separator: "\n")
    }

    public static let preservedPublicDNSResolvers: Set<String> = [
        "1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4", "9.9.9.9", "149.112.112.112"
    ]

    private static let nonSensitiveNetworkLabels: Set<String> = [
        "wi-fi", "wifi", "ethernet", "lan", "unknown", "--", "not connected", "offline", "wired", "active"
    ]

    public static func redactSSID(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("<"),
              !trimmed.hasPrefix("["),
              !nonSensitiveNetworkLabels.contains(trimmed.lowercased()) else {
            return value
        }
        return "[REDACTED-SSID]"
    }

    public static func redactIP(_ value: String) -> String {
        guard !value.isEmpty, value != "--" else { return value }
        if preservedPublicDNSResolvers.contains(value) {
            return value
        }
        if isValidIPv4(value) {
            let parts = value.split(separator: ".")
            if isPrivateIPv4(value) {
                return "\(parts[0]).\(parts[1]).x.x"
            }
            return "[REDACTED-IP]"
        }
        if value.contains(":") {
            return "[REDACTED-IPv6]"
        }
        return value
    }

    public static func redactMAC(_ value: String) -> String {
        guard !value.isEmpty, value != "--" else { return value }
        let parts = value.split(separator: ":")
        if parts.count == 6 {
            return "\(parts[0]):\(parts[1]):\(parts[2]):xx:xx:xx"
        }
        return value
    }

    public static func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false).compactMap { Int($0) }
        return parts.count == 4 && parts.allSatisfy { (0...255).contains($0) }
    }

    public static func isPrivateIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        let (a, b) = (parts[0], parts[1])
        if a == 10 { return true }
        if a == 127 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 169 && b == 254 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        return false
    }

    public static func redactText(_ text: String, ssidToScrub: String? = nil) -> String {
        var out = text
        if let ssid = ssidToScrub?.trimmingCharacters(in: .whitespacesAndNewlines),
           ssid.count >= 2,
           !ssid.hasPrefix("<"),
           !ssid.hasPrefix("["),
           !Self.nonSensitiveNetworkLabels.contains(ssid.lowercased()) {
            out = out.replacingOccurrences(of: ssid, with: "[REDACTED-SSID]")
        }
        // Redact neighboring SSIDs inside spairport_airport_other_local_wireless_networks blocks
        if out.contains("spairport_airport_other_local_wireless_networks:") {
            var lines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var blockHeaderIndent: Int?
            for idx in lines.indices {
                let line = lines[idx]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                if trimmed.hasPrefix("spairport_airport_other_local_wireless_networks:") {
                    blockHeaderIndent = indent
                    continue
                }
                if let headerIndent = blockHeaderIndent {
                    if !trimmed.isEmpty && indent <= headerIndent {
                        blockHeaderIndent = nil
                    } else if trimmed.hasPrefix("_name:") {
                        let prefix = String(line.prefix(indent))
                        lines[idx] = "\(prefix)_name: [REDACTED-SSID]"
                    }
                }
            }
            out = lines.joined(separator: "\n")
        }
        // Redact local macOS home directory usernames
        if let userRegex = try? NSRegularExpression(pattern: #"/Users/[^/\s"']+/"#) {
            let range = NSRange(out.startIndex..., in: out)
            out = userRegex.stringByReplacingMatches(in: out, range: range, withTemplate: "/Users/[REDACTED-USER]/")
        }
        // Redact NetBIOSName lines
        if let netbiosRegex = try? NSRegularExpression(pattern: #"(?m)^([ \t]*NetBIOSName:[ \t]*).*$"#) {
            let range = NSRange(out.startIndex..., in: out)
            out = netbiosRegex.stringByReplacingMatches(in: out, range: range, withTemplate: "$1[REDACTED-HOST]")
        }
        if let macRegex = try? NSRegularExpression(pattern: #"\b([0-9A-Fa-f]{1,2}:){5}[0-9A-Fa-f]{1,2}\b"#) {
            let range = NSRange(out.startIndex..., in: out)
            out = macRegex.stringByReplacingMatches(in: out, range: range, withTemplate: "xx:xx:xx:xx:xx:xx")
        }
        if let v6Regex = try? NSRegularExpression(pattern: #"\b(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}\b"#) {
            let ns = out as NSString
            let matches = v6Regex.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed()
            for m in matches {
                let candidate = ns.substring(with: m.range)
                // Do not clobber already-redacted MAC placeholders or HH:MM:SS timestamps (2 colons, all 2-digit numbers)
                if candidate.lowercased() == "xx:xx:xx:xx:xx:xx" { continue }
                let afterLoc = m.range.location + m.range.length
                if afterLoc < ns.length {
                    let tail = ns.substring(from: afterLoc).lowercased()
                    if tail.hasPrefix("xx:xx:xx") || tail.hasPrefix("xx:") { continue }
                }
                if candidate.lowercased().hasSuffix(":xx:xx") || candidate.lowercased().hasSuffix(":xx") {
                    continue
                }
                let colonCount = candidate.filter { $0 == ":" }.count
                if (candidate.contains("::") || colonCount >= 3), let r = Range(m.range, in: out) {
                    out.replaceSubrange(r, with: "[REDACTED-IPv6]")
                }
            }
        }
        if let ipRegex = try? NSRegularExpression(pattern: #"\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b"#) {
            let ns = out as NSString
            let matches = ipRegex.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed()
            for m in matches {
                let candidate = ns.substring(with: m.range)
                guard isValidIPv4(candidate), !preservedPublicDNSResolvers.contains(candidate) else { continue }
                if m.range.location > 0 {
                    let prevChar = ns.substring(with: NSRange(location: m.range.location - 1, length: 1))
                    if prevChar == "." { continue }
                }
                if m.range.location + m.range.length < ns.length {
                    let nextChar = ns.substring(with: NSRange(location: m.range.location + m.range.length, length: 1))
                    if nextChar == "." { continue }
                }
                if let r = Range(m.range, in: out) {
                    if isPrivateIPv4(candidate) {
                        let p = candidate.split(separator: ".")
                        out.replaceSubrange(r, with: "\(p[0]).\(p[1]).x.x")
                    } else {
                        out.replaceSubrange(r, with: "[REDACTED-IP]")
                    }
                }
            }
        }
        return out
    }
}

public enum NetworkDossier {
    public static let spDataTypes = [
        "SPNetworkDataType",
        "SPAirPortDataType",
        "SPFirewallDataType",
        "SPNetworkLocationDataType",
        "SPWWANDataType"
    ]

    /// Caches slow `system_profiler -json` output for 60s and coalesces concurrent requests so clicking `(i)` stays snappy.
    private actor SystemProfilerCache {
        static let shared = SystemProfilerCache()
        private var cached: (parsed: [String: String], at: Date)?
        private var inFlight: Task<[String: String], Never>?

        func getParsed(force: Bool = false) async -> [String: String] {
            if !force, let c = cached, Date().timeIntervalSince(c.at) < 60 {
                return c.parsed
            }
            if let running = inFlight {
                return await running.value
            }
            let task = Task<[String: String], Never> {
                let res = await Shell.run("/usr/sbin/system_profiler", ["-json"] + NetworkDossier.spDataTypes, timeout: 15)
                return NetworkDossier.parseSystemProfilerJSON(res.output)
            }
            inFlight = task
            let result = await task.value
            inFlight = nil
            if !result.isEmpty {
                cached = (result, Date())
            }
            return result
        }
    }

    public static var spxReportURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".netpilot", isDirectory: true)
            .appendingPathComponent("network_report.spx")
    }

    public static func openSystemInformationNetwork(launch: Bool = true) async -> (ok: Bool, path: String, error: String?) {
        let outURL = spxReportURL
        let dirURL = outURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            return (false, outURL.path, "Failed to create ~/.netpilot directory: \(error.localizedDescription)")
        }

        let res = await Shell.run("/usr/sbin/system_profiler", ["-xml"] + spDataTypes, timeout: 15)
        guard res.status == 0, !res.output.isEmpty else {
            return (false, outURL.path, "system_profiler -xml failed (status \(res.status))")
        }

        do {
            try res.output.write(to: outURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outURL.path)
        } catch {
            return (false, outURL.path, "Failed writing \(outURL.path): \(error.localizedDescription)")
        }

        if launch {
            let openRes = await Shell.run("/usr/bin/open", ["-a", "System Information", outURL.path], timeout: 5)
            if openRes.status != 0 {
                return (false, outURL.path, "Wrote report but failed launching System Information: \(openRes.output)")
            }
        }
        return (true, outURL.path, nil)
    }

    private static func activeDefaultInterface() async -> String {
        let r = await Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 2)
        return extractField(r.output, prefix: "interface:") ?? "en0"
    }

    public static func collectFullNetworkDossier(snapshot: HealthSnapshot? = nil, forceRefresh: Bool = false) async -> NetworkDossierReport {
        let t0 = CFAbsoluteTimeGetCurrent()
        let iface: String
        if let snapIface = snapshot?.interface, !snapIface.isEmpty {
            iface = snapIface
        } else {
            iface = await activeDefaultInterface()
        }

        async let spParsedTask = SystemProfilerCache.shared.getParsed(force: forceRefresh)
        async let ifconfigAll = Shell.run("/sbin/ifconfig", [], timeout: 3)
        async let ipconfigPkt = Shell.run("/usr/sbin/ipconfig", ["getpacket", iface], timeout: 3)
        async let scutilDns = Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 3)
        async let scutilProxy = Shell.run("/usr/sbin/scutil", ["--proxy"], timeout: 3)
        async let routeDef = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 3)
        async let arpOut = Shell.run("/usr/sbin/arp", ["-a"], timeout: 3)

        let parsed = await spParsedTask
        let allIfOut = await ifconfigAll.output
        let ifaceOut = extractInterfaceBlock(allIfOut, interface: iface)
        let awdlOut = extractInterfaceBlock(allIfOut, interface: "awdl0")
        let pktOut = await ipconfigPkt.output
        let dnsOut = await scutilDns.output
        let proxyOut = await scutilProxy.output
        let routeOut = await routeDef.output
        let arpText = await arpOut.output

        let ssid = snapshot?.wifi?.ssid ?? "Unknown"
        let bssid = snapshot?.wifi?.bssid ?? "--"
        let gw = snapshot?.router ?? extractField(routeOut, prefix: "gateway:") ?? "--"
        let localIP = snapshot?.ip ?? snapshot?.ipv6 ?? extractInet(ifaceOut) ?? "--"
        let dnsServers = snapshot?.dnsServers ?? []

        var links: [DossierLink] = [
            DossierLink(id: "spx", label: "System Report (.spx)", url: spxReportURL.absoluteString)
        ]
        if !gw.isEmpty && gw != "--" && !gw.contains(":") {
            links.append(DossierLink(id: "router", label: "Router Admin", url: "http://\(gw)/"))
        }
        if let captiveURL = extractCaptivePortalURL(pktOut) {
            links.append(DossierLink(id: "captive", label: "Captive Portal (RFC 8910)", url: captiveURL))
        } else {
            links.append(DossierLink(id: "captive", label: "Captive Portal Check", url: "http://captive.apple.com/hotspot-detect.html"))
        }

        let snippet = [
            "--- ifconfig \(iface) ---\n\(ifaceOut.trimmingCharacters(in: .whitespacesAndNewlines))",
            "--- ifconfig awdl0 ---\n\(awdlOut.split(separator: "\n").prefix(4).joined(separator: "\n"))",
            "--- ipconfig getpacket \(iface) ---\n\(pktOut.trimmingCharacters(in: .whitespacesAndNewlines))",
            "--- scutil --dns ---\n\(dnsOut.split(separator: "\n").prefix(20).joined(separator: "\n"))",
            "--- scutil --proxy ---\n\(proxyOut.trimmingCharacters(in: .whitespacesAndNewlines))",
            "--- route -n get default ---\n\(routeOut.trimmingCharacters(in: .whitespacesAndNewlines))",
            "--- arp -a ---\n\(arpText.split(separator: "\n").prefix(15).joined(separator: "\n"))"
        ].joined(separator: "\n\n")

        let report = NetworkDossierReport(
            generatedAt: LogFmt.iso(Date()),
            spxPath: spxReportURL.path,
            ssid: ssid,
            bssid: bssid,
            interfaceName: iface,
            gateway: gw,
            localIP: localIP,
            dnsServers: dnsServers,
            hardwareSummary: parsed["SPNetworkDataType"] ?? "No SPNetworkDataType data",
            wifiSummary: parsed["SPAirPortDataType"] ?? "No SPAirPortDataType data",
            firewallSummary: parsed["SPFirewallDataType"] ?? "No SPFirewallDataType data",
            locationsSummary: parsed["SPNetworkLocationDataType"] ?? "No SPNetworkLocationDataType data",
            volumesSummary: parsed["SPWWANDataType"] ?? "No SPWWANDataType data",
            liveTelemetrySnippet: snippet,
            links: links
        )
        var dossierPayload: [String: Any] = [
            "spx_path": report.spxPath,
            "ssid": report.ssid,
            "links_count": report.links.count,
            "hardware_chars": report.hardwareSummary.count,
            "wifi_chars": report.wifiSummary.count,
            "firewall_chars": report.firewallSummary.count,
            "locations_chars": report.locationsSummary.count,
            "volumes_chars": report.volumesSummary.count
        ]
        if NetPilotLogger.shared.verbosity == .extensive {
            dossierPayload["hardware_excerpt"] = report.hardwareSummary
            dossierPayload["wifi_excerpt"] = DossierDigestBuilder.stripNearbyWiFiNetworks(from: report.wifiSummary)
            dossierPayload["firewall_excerpt"] = report.firewallSummary
        }
        NetPilotLogger.shared.logDataEvent(
            category: .probe,
            event: "dossier_collected",
            durationMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000.0,
            payload: dossierPayload
        )
        return report
    }

    private static func extractInterfaceBlock(_ allIfconfig: String, interface: String) -> String {
        var lines: [String] = []
        var active = false
        for rawLine in allIfconfig.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let isHeader = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("\t")
            if isHeader {
                if active { break }
                if line.hasPrefix("\(interface):") {
                    active = true
                }
            }
            if active && !line.isEmpty {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    fileprivate static func parseSystemProfilerJSON(_ jsonString: String) -> [String: String] {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for key in spDataTypes {
            if let arr = root[key] as? [[String: Any]] {
                out[key] = arr.map { formatDict($0, indent: 0) }.joined(separator: "\n---\n")
            }
        }
        return out
    }

    private static func formatDict(_ dict: [String: Any], indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        var lines: [String] = []
        for k in dict.keys.sorted() {
            let v = dict[k]!
            if let sub = v as? [String: Any] {
                lines.append("\(pad)\(k):")
                lines.append(formatDict(sub, indent: indent + 1))
            } else if let arr = v as? [[String: Any]] {
                lines.append("\(pad)\(k): (\(arr.count))")
                for item in arr.prefix(8) {
                    lines.append(formatDict(item, indent: indent + 1))
                    lines.append("\(pad)  ---")
                }
            } else if let arr = v as? [Any] {
                let joined = arr.map { "\($0)" }.joined(separator: ", ")
                lines.append("\(pad)\(k): [\(joined)]")
            } else {
                lines.append("\(pad)\(k): \(v)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func extractCaptivePortalURL(_ pktOut: String) -> String? {
        for line in pktOut.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.localizedCaseInsensitiveContains("captive_portal_url") || trimmed.contains("option 114") {
                if let range = trimmed.range(of: #"https?://\S+"#, options: .regularExpression) {
                    return String(trimmed[range]).trimmingCharacters(in: CharacterSet(charactersIn: "\";,)"))
                }
            }
        }
        return nil
    }

    private static func extractField(_ text: String, prefix: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(prefix) {
                return trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func extractInet(_ text: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("inet ") {
                let parts = trimmed.split(separator: " ")
                if parts.count >= 2 { return String(parts[1]) }
            }
        }
        return nil
    }
}
