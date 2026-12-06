import Foundation

/// Captured proxy & WPAD state for a macOS network service.
public struct CapturedProxyState: Codable, Sendable, Equatable {
    public var webEnabled: Bool
    public var webServer: String?
    public var webPort: Int?

    public var secureWebEnabled: Bool
    public var secureWebServer: String?
    public var secureWebPort: Int?

    public var socksEnabled: Bool
    public var socksServer: String?
    public var socksPort: Int?

    public var pacEnabled: Bool
    public var pacURL: String?

    public var autoDiscoveryEnabled: Bool

    public init(
        webEnabled: Bool = false,
        webServer: String? = nil,
        webPort: Int? = nil,
        secureWebEnabled: Bool = false,
        secureWebServer: String? = nil,
        secureWebPort: Int? = nil,
        socksEnabled: Bool = false,
        socksServer: String? = nil,
        socksPort: Int? = nil,
        pacEnabled: Bool = false,
        pacURL: String? = nil,
        autoDiscoveryEnabled: Bool = false
    ) {
        self.webEnabled = webEnabled
        self.webServer = webServer
        self.webPort = webPort
        self.secureWebEnabled = secureWebEnabled
        self.secureWebServer = secureWebServer
        self.secureWebPort = secureWebPort
        self.socksEnabled = socksEnabled
        self.socksServer = socksServer
        self.socksPort = socksPort
        self.pacEnabled = pacEnabled
        self.pacURL = pacURL
        self.autoDiscoveryEnabled = autoDiscoveryEnabled
    }

    /// Parses `networksetup -getwebproxy` / `-getsecurewebproxy` / `-getsocksfirewallproxy` output.
    public static func parseHostPortProxy(_ output: String) -> (enabled: Bool, server: String?, port: Int?) {
        var enabled = false
        var server: String? = nil
        var port: Int? = nil
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Enabled:") {
                let val = line.dropFirst("Enabled:".count).trimmingCharacters(in: .whitespaces).lowercased()
                enabled = (val == "yes" || val == "on" || val == "1")
            } else if line.hasPrefix("Server:") {
                let val = line.dropFirst("Server:".count).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { server = val }
            } else if line.hasPrefix("Port:") {
                let val = line.dropFirst("Port:".count).trimmingCharacters(in: .whitespaces)
                if let p = Int(val), p > 0 { port = p }
            }
        }
        return (enabled, server, port)
    }

    /// Parses `networksetup -getautoproxyurl` output.
    public static func parseAutoProxyURL(_ output: String) -> (enabled: Bool, url: String?) {
        var enabled = false
        var url: String? = nil
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Enabled:") {
                let val = line.dropFirst("Enabled:".count).trimmingCharacters(in: .whitespaces).lowercased()
                enabled = (val == "yes" || val == "on" || val == "1")
            } else if line.hasPrefix("URL:") {
                let val = line.dropFirst("URL:".count).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty && val != "(null)" { url = val }
            }
        }
        return (enabled, url)
    }

    /// Parses `networksetup -getproxyautodiscovery` output (`Auto Proxy Discovery: On` / `Off`).
    public static func parseAutoDiscovery(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains(": on") || lower.contains(": yes")
    }
}

/// Real pre-fix system state captured right before a setting-changing fix runs,
/// enabling true rollback instead of naive hardcoded `empty` / `1500` assumptions.
public struct RevertSnapshot: Codable, Sendable, Equatable {
    public let fixID: String
    public let serviceName: String
    public let interfaceName: String
    public let capturedAt: Date
    public var previousDNSServers: [String]?
    public var previousSearchDomains: [String]?
    public var previousMTU: Int?
    public var previousIPv6Mode: String?
    public var previousServiceOrder: [String]?
    public var previousProxyState: CapturedProxyState?

    public var compositeKey: String {
        Self.makeKey(fixID: fixID, serviceName: serviceName)
    }

    public static func makeKey(fixID: String, serviceName: String) -> String {
        "\(fixID)|\(serviceName)"
    }

    public init(
        fixID: String,
        serviceName: String,
        interfaceName: String,
        capturedAt: Date = Date(),
        previousDNSServers: [String]? = nil,
        previousSearchDomains: [String]? = nil,
        previousMTU: Int? = nil,
        previousIPv6Mode: String? = nil,
        previousServiceOrder: [String]? = nil,
        previousProxyState: CapturedProxyState? = nil
    ) {
        self.fixID = fixID
        self.serviceName = serviceName
        self.interfaceName = interfaceName
        self.capturedAt = capturedAt
        self.previousDNSServers = previousDNSServers
        self.previousSearchDomains = previousSearchDomains
        self.previousMTU = previousMTU
        self.previousIPv6Mode = previousIPv6Mode
        self.previousServiceOrder = previousServiceOrder
        self.previousProxyState = previousProxyState
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Synthesizes the exact shell command to restore captured pre-fix state, if applicable.
    public func restorationCommand() -> String? {
        let qSvc = Self.shellQuote(serviceName)
        if let dns = previousDNSServers {
            let safeServers = dns.filter { $0.range(of: #"^[A-Za-z0-9.:%-]+$"#, options: .regularExpression) != nil }
            let arg = safeServers.isEmpty ? "empty" : safeServers.joined(separator: " ")
            return "networksetup -setdnsservers \(qSvc) \(arg); dscacheutil -flushcache"
        }
        if let domains = previousSearchDomains {
            let safeDomains = domains.filter { $0.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil }
            let arg = safeDomains.isEmpty ? "empty" : safeDomains.joined(separator: " ")
            return "networksetup -setsearchdomains \(qSvc) \(arg); dscacheutil -flushcache"
        }
        if let mtu = previousMTU {
            let safeIface = interfaceName.range(of: #"^[a-z]+[0-9]+$"#, options: .regularExpression) != nil ? interfaceName : "en0"
            return "networksetup -setMTU \(safeIface) \(mtu)"
        }
        if let v6 = previousIPv6Mode {
            switch v6 {
            case "link_local": return "networksetup -setv6linklocal \(qSvc)"
            case "off": return "networksetup -setv6off \(qSvc)"
            default: return "networksetup -setv6automatic \(qSvc)"
            }
        }
        if let proxy = previousProxyState {
            var cmds: [String] = []
            if let host = proxy.webServer, let port = proxy.webPort,
               host.range(of: #"^[A-Za-z0-9._:-]+$"#, options: .regularExpression) != nil {
                cmds.append("networksetup -setwebproxy \(qSvc) \(Self.shellQuote(host)) \(port)")
            }
            cmds.append("networksetup -setwebproxystate \(qSvc) \(proxy.webEnabled ? "on" : "off")")

            if let host = proxy.secureWebServer, let port = proxy.secureWebPort,
               host.range(of: #"^[A-Za-z0-9._:-]+$"#, options: .regularExpression) != nil {
                cmds.append("networksetup -setsecurewebproxy \(qSvc) \(Self.shellQuote(host)) \(port)")
            }
            cmds.append("networksetup -setsecurewebproxystate \(qSvc) \(proxy.secureWebEnabled ? "on" : "off")")

            if let host = proxy.socksServer, let port = proxy.socksPort,
               host.range(of: #"^[A-Za-z0-9._:-]+$"#, options: .regularExpression) != nil {
                cmds.append("networksetup -setsocksfirewallproxy \(qSvc) \(Self.shellQuote(host)) \(port)")
            }
            cmds.append("networksetup -setsocksfirewallproxystate \(qSvc) \(proxy.socksEnabled ? "on" : "off")")

            if let url = proxy.pacURL, !url.isEmpty, !url.contains("\n"), !url.contains("\r") {
                cmds.append("networksetup -setautoproxyurl \(qSvc) \(Self.shellQuote(url))")
            }
            cmds.append("networksetup -setautoproxystate \(qSvc) \(proxy.pacEnabled ? "on" : "off")")
            cmds.append("networksetup -setproxyautodiscovery \(qSvc) \(proxy.autoDiscoveryEnabled ? "on" : "off")")
            return cmds.joined(separator: "; ")
        }
        if let order = previousServiceOrder, !order.isEmpty {
            let quoted = order.map { Self.shellQuote($0) }.joined(separator: " ")
            return "networksetup -ordernetworkservices \(quoted)"
        }
        return nil
    }
}

public actor RevertStateStore {
    public static let shared = RevertStateStore()

    private var snapshotsByKey: [String: RevertSnapshot] = [:]
    private let fileURL: URL

    public init(storageURL: URL? = nil) {
        let defaultURL: URL
        if NetPilotLogger.isRunningTests {
            defaultURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("netpilot-test-revert-\(ProcessInfo.processInfo.processIdentifier).json")
        } else {
            defaultURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".netpilot/revert_state.json")
        }
        self.fileURL = storageURL ?? defaultURL
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode([String: RevertSnapshot].self, from: data) {
            var normalized: [String: RevertSnapshot] = [:]
            for (_, snap) in decoded {
                normalized[snap.compositeKey] = snap
            }
            self.snapshotsByKey = normalized
        }
    }

    /// Looks up a captured baseline by `(fixID, serviceName)`.
    /// When `serviceName` is provided and non-empty, returns only that service's snapshot (never leaking across services).
    public func snapshot(for fixID: String, serviceName: String? = nil) -> RevertSnapshot? {
        if let serviceName, !serviceName.isEmpty {
            let exactKey = RevertSnapshot.makeKey(fixID: fixID, serviceName: serviceName)
            return snapshotsByKey[exactKey]
        }
        return snapshotsByKey.values
            .filter { $0.fixID == fixID }
            .max(by: { $0.capturedAt < $1.capturedAt })
    }

    public func storedCompositeKeys() -> Set<String> {
        Set(snapshotsByKey.keys)
    }

    public func allSnapshots() -> [RevertSnapshot] {
        snapshotsByKey.values.sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Records a pre-fix baseline, preserving any existing un-reverted baseline for `(fixID, serviceName)` unless `overwrite == true`.
    @discardableResult
    public func record(_ snapshot: RevertSnapshot, overwrite: Bool = false) -> RevertSnapshot {
        let key = snapshot.compositeKey
        if !overwrite, let existing = snapshotsByKey[key] {
            return existing
        }
        snapshotsByKey[key] = snapshot
        persist()
        return snapshot
    }

    /// Clears a stored snapshot once its revert has succeeded so subsequent applies capture fresh baseline state.
    public func clear(fixID: String, serviceName: String? = nil) {
        if let serviceName, !serviceName.isEmpty {
            let exactKey = RevertSnapshot.makeKey(fixID: fixID, serviceName: serviceName)
            if snapshotsByKey.removeValue(forKey: exactKey) != nil {
                persist()
                return
            }
        }
        let matchingKeys = snapshotsByKey.filter { $0.value.fixID == fixID }.map(\.key)
        if !matchingKeys.isEmpty {
            for k in matchingKeys { snapshotsByKey.removeValue(forKey: k) }
            persist()
        }
    }

    /// Infers the capture type strictly from `fix.revertCapture` (with clean fallback for programmatic `CatalogFix` instances).
    public static func effectiveCaptureMode(for fix: CatalogFix) -> String? {
        if let explicit = fix.revertCapture?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !explicit.isEmpty,
           explicit != "none" {
            return explicit
        }
        switch fix.id {
        case "dns_set_resolver", "captive_full_reset": return "dns"
        case "dns_clear_search_domains": return "search_domains"
        case "tcp_set_mtu": return "mtu"
        case "route_set_ipv6_mode": return "ipv6"
        case "proxy_disable_all", "proxy_disable_auto_discovery": return "proxy"
        case "iface_set_priority": return "service_order"
        default: return nil
        }
    }

    /// Captures live macOS state for `(fix.id, serviceName)` right before executing `fix`.
    /// If an un-reverted baseline already exists for `(fix.id, serviceName)`, returns that original baseline without overwriting it!
    public func capture(for fix: CatalogFix, serviceName: String, interfaceName: String) async -> RevertSnapshot? {
        guard let mode = Self.effectiveCaptureMode(for: fix) else {
            return nil
        }

        let key = RevertSnapshot.makeKey(fixID: fix.id, serviceName: serviceName)
        if let existing = snapshotsByKey[key] {
            return existing
        }

        var snap = RevertSnapshot(fixID: fix.id, serviceName: serviceName, interfaceName: interfaceName)
        var captured = false

        switch mode {
        case "dns":
            let out = await Shell.run("/usr/sbin/networksetup", ["-getdnsservers", serviceName], timeout: 2.5).output
            if out.contains("aren't any") {
                snap.previousDNSServers = []
                captured = true
            } else if !out.contains("Error") {
                snap.previousDNSServers = out.split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                captured = true
            }

        case "search_domains":
            let out = await Shell.run("/usr/sbin/networksetup", ["-getsearchdomains", serviceName], timeout: 2.5).output
            if out.contains("aren't any") {
                snap.previousSearchDomains = []
                captured = true
            } else if !out.contains("Error") {
                snap.previousSearchDomains = out.split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                captured = true
            }

        case "mtu":
            let out = await Shell.run("/usr/sbin/networksetup", ["-getMTU", interfaceName], timeout: 2.5).output
            if let mtu = out.split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }).first {
                snap.previousMTU = mtu
                captured = true
            }

        case "ipv6":
            let out = await Shell.run("/usr/sbin/networksetup", ["-getinfo", serviceName], timeout: 2.5).output
            if out.localizedCaseInsensitiveContains("IPv6: Link-local") {
                snap.previousIPv6Mode = "link_local"
                captured = true
            } else if out.localizedCaseInsensitiveContains("IPv6: Off") {
                snap.previousIPv6Mode = "off"
                captured = true
            } else if out.localizedCaseInsensitiveContains("IPv6: Automatic") {
                snap.previousIPv6Mode = "automatic"
                captured = true
            }

        case "proxy":
            async let webOut = Shell.run("/usr/sbin/networksetup", ["-getwebproxy", serviceName], timeout: 2.5)
            async let secOut = Shell.run("/usr/sbin/networksetup", ["-getsecurewebproxy", serviceName], timeout: 2.5)
            async let socksOut = Shell.run("/usr/sbin/networksetup", ["-getsocksfirewallproxy", serviceName], timeout: 2.5)
            async let pacOut = Shell.run("/usr/sbin/networksetup", ["-getautoproxyurl", serviceName], timeout: 2.5)
            async let wpadOut = Shell.run("/usr/sbin/networksetup", ["-getproxyautodiscovery", serviceName], timeout: 2.5)

            let (wRes, sRes, kRes, pRes, aRes) = await (webOut, secOut, socksOut, pacOut, wpadOut)
            if !wRes.output.contains("Error") {
                let web = CapturedProxyState.parseHostPortProxy(wRes.output)
                let sec = CapturedProxyState.parseHostPortProxy(sRes.output)
                let socks = CapturedProxyState.parseHostPortProxy(kRes.output)
                let pac = CapturedProxyState.parseAutoProxyURL(pRes.output)
                let wpad = CapturedProxyState.parseAutoDiscovery(aRes.output)
                snap.previousProxyState = CapturedProxyState(
                    webEnabled: web.enabled,
                    webServer: web.server,
                    webPort: web.port,
                    secureWebEnabled: sec.enabled,
                    secureWebServer: sec.server,
                    secureWebPort: sec.port,
                    socksEnabled: socks.enabled,
                    socksServer: socks.server,
                    socksPort: socks.port,
                    pacEnabled: pac.enabled,
                    pacURL: pac.url,
                    autoDiscoveryEnabled: wpad
                )
                captured = true
            }

        case "service_order":
            let out = await Shell.run("/usr/sbin/networksetup", ["-listallnetworkservices"], timeout: 2.5).output
            let services = out.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("An asterisk") }
                .map { $0.hasPrefix("*") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }
            if !services.isEmpty {
                snap.previousServiceOrder = services
                captured = true
            }

        default:
            break
        }

        guard captured else { return nil }
        return record(snap, overwrite: false)
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshotsByKey) {
            try? data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }
}
