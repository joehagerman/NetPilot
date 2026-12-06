import Foundation

// MARK: - Unified Optimization Catalog Models

public enum FixCategory: String, Codable, Sendable, CaseIterable {
    case captive
    case dns
    case routing
    case ipv6
    case wifi
    case proxy
    case tcp
    case hotspot
    case printers
    case diagnostics
    case dhcp
    case interface
    case vpn
    case security
    case location
    case bandwidth
    case probe
    case general
}

public enum FixKind: String, Codable, Sendable {
    case changesSetting
    case refresh
    case opensUI
    case advisory
    case diagnostic
}

public enum PrivilegeLevel: String, Codable, Sendable {
    case none
    case admin_conditional
    case root

    public var badgeLabel: String {
        switch self {
        case .none: return "No Password"
        case .admin_conditional: return "Admin (Prompt if locked)"
        case .root: return "Root / sudo Required"
        }
    }

    public var rank: Int {
        switch self {
        case .none: return 0
        case .admin_conditional: return 1
        case .root: return 2
        }
    }
}

public struct NetFixOption: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var label: String
    public var shortLabel: String?
    public var detail: String?
    public var command: String
    public var revertCommand: String?

    public init(
        id: String,
        label: String,
        shortLabel: String? = nil,
        detail: String? = nil,
        command: String,
        revertCommand: String? = nil
    ) {
        self.id = id
        self.label = label
        self.shortLabel = shortLabel
        self.detail = detail
        self.command = command
        self.revertCommand = revertCommand
    }
}

/// Consolidated representation of a diagnostic probe or optimization fix in NetPilot.
/// Replaces the duplicate `NetFix` and `NetworkFix` structs and all legacy catalog paths.
public struct CatalogFix: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var categoryEnum: FixCategory
    public var summary: String
    public var expectedImpact: String
    public var command: String
    public var revertCommand: String?
    public var needsAdmin: Bool
    public var privilegeTier: PrivilegeLevel
    public var authNote: String?
    public var fixKind: FixKind
    public var priority: Int
    public var defaultOptionId: String?
    public var options: [NetFixOption]?
    public var verifyProbeId: String?
    public var allowExitCodes: [Int]?
    public var timeoutSeconds: Int?
    public var parser: String?
    public var revertCapture: String?
    public var catalogSupportedTransports: [String]?

    // Backward-compatible accessors for UI / CLI / Tests
    public var expected: String { expectedImpact }
    public var category: String? { categoryEnum.rawValue }
    public var privilegeLevel: String? { privilegeTier.rawValue }
    public var effectivePrivilege: String { privilegeTier.rawValue }
    public var isDiagnostic: Bool? { fixKind == .diagnostic }
    public var isSafeAutomatedProbe: Bool { fixKind == .diagnostic && privilegeTier == .none }
    public var hasOptions: Bool { !(options ?? []).isEmpty }

    /// Higher number = higher deterministic priority; favors lower privilege tiers first, then catalog priority.
    public var deterministicPriority: Int {
        let privBonus = (2 - privilegeTier.rank) * 100
        return privBonus + max(0, 100 - priority)
    }

    /// Transports on which this fix is valid to offer.
    public var supportedTransports: Set<ActiveTransport> {
        if let explicit = catalogSupportedTransports, !explicit.isEmpty {
            var out = Set<ActiveTransport>()
            if explicit.contains("wifi") {
                out.insert(.wifi)
                out.insert(.vpnOverWiFi)
            }
            if explicit.contains("ethernet") {
                out.insert(.wiredEthernet)
                out.insert(.vpnOverEthernet)
            }
            if id.hasPrefix("dhcp_") || id == "wifi_soft_bounce" || id == "wifi_open_settings" {
                out.insert(.offline)
            }
            return out
        }
        if id.hasPrefix("wifi_") || categoryEnum == .wifi {
            if id == "wifi_open_settings" || id == "wifi_soft_bounce" || id == "wifi_launch_wireless_diag" {
                return [.wifi, .vpnOverWiFi, .offline]
            }
            return [.wifi, .vpnOverWiFi]
        }
        if categoryEnum == .captive || id.hasPrefix("captive_") {
            return [.wifi, .wiredEthernet, .vpnOverWiFi, .vpnOverEthernet]
        }
        if id.hasPrefix("dhcp_") || categoryEnum == .dhcp {
            return [.wifi, .wiredEthernet, .vpnOverWiFi, .vpnOverEthernet, .offline]
        }
        if id == "iface_set_priority" {
            return [.wifi, .wiredEthernet, .vpnOverWiFi, .vpnOverEthernet]
        }
        return [.wifi, .wiredEthernet, .vpnOverWiFi, .vpnOverEthernet]
    }

    /// Fault signals that can trigger this fix in `FixEligibilityEngine`.
    public var triggerSignals: Set<FaultSignal> {
        switch id {
        case "dns_flush_cache", "dns_set_resolver", "dns_clear_search_domains":
            return [.dnsHighLatency, .dnsResolutionFailed, .captivePortalDetected]
        case "captive_open_signin", "captive_full_reset", "captive_restart_cna":
            return [.captivePortalDetected]
        case "proxy_disable_all", "proxy_disable_auto_discovery":
            return [.staleProxyOrWPAD]
        case "route_set_ipv6_mode", "route_flush_ndp":
            return [.brokenGlobalIPv6]
        case "tcp_set_mtu", "tcp_set_pmtud_blackhole":
            return [.pathMTUSuspected]
        case "wifi_soft_bounce", "wifi_open_settings", "wifi_launch_wireless_diag":
            return [.wifiWeakSignal, .gatewayUnreachable, .externalPacketLoss]
        case "eth_soft_bounce":
            return [.ethernetLinkDegraded, .ethernetPacketErrors, .gatewayUnreachable, .externalPacketLoss]
        case "wifi_set_awdl", "wifi_open_airdrop_settings":
            return [.externalPacketLoss, .wifiWeakSignal]
        case "dhcp_renew_en0", "dhcp_bootp_reset_en0", "dhcp_scutil_refresh", "dhcp_set_wifi_dhcp":
            return [.gatewayUnreachable, .captivePortalDetected]
        case "route_flush_arp":
            return [.gatewayUnreachable, .externalPacketLoss]
        case "tcp_window_high_latency", "tcp_set_ecn", "tcp_delayed_ack_tune":
            return [.externalPacketLoss, .pathMTUSuspected]
        case "bw_pause_sync":
            return [.externalPacketLoss, .dnsHighLatency]
        case "vpn_open_network_settings":
            return [.dnsResolutionFailed, .gatewayUnreachable, .pathMTUSuspected]
        case "location_switch_automatic":
            return [.staleProxyOrWPAD, .dnsResolutionFailed, .gatewayUnreachable]
        case "iface_set_priority":
            return [.wifiWeakSignal, .externalPacketLoss]
        default:
            switch categoryEnum {
            case .dns: return [.dnsHighLatency, .dnsResolutionFailed]
            case .captive: return [.captivePortalDetected]
            case .proxy: return [.staleProxyOrWPAD]
            case .ipv6: return [.brokenGlobalIPv6]
            case .routing: return [.gatewayUnreachable, .brokenGlobalIPv6]
            case .wifi: return [.wifiWeakSignal, .externalPacketLoss]
            case .dhcp: return [.gatewayUnreachable]
            case .tcp: return [.pathMTUSuspected, .externalPacketLoss]
            case .bandwidth, .hotspot: return [.externalPacketLoss]
            default: return []
            }
        }
    }

    public init(
        id: String,
        title: String,
        category: FixCategory = .general,
        summary: String,
        expectedImpact: String,
        command: String? = nil,
        revertCommand: String? = nil,
        needsAdmin: Bool = false,
        privilegeLevel: PrivilegeLevel? = nil,
        authNote: String? = nil,
        kind: FixKind = .refresh,
        priority: Int = 50,
        defaultOptionId: String? = nil,
        options: [NetFixOption]? = nil,
        verifyProbeId: String? = nil,
        allowExitCodes: [Int]? = nil
    ) {
        self.id = id
        self.title = title
        self.categoryEnum = category
        self.summary = summary
        self.expectedImpact = expectedImpact
        self.command = command ?? options?.first?.command ?? ""
        self.revertCommand = revertCommand
        self.needsAdmin = needsAdmin
        self.privilegeTier = privilegeLevel ?? (needsAdmin ? .root : .none)
        self.authNote = authNote
        self.fixKind = kind
        self.priority = priority
        self.defaultOptionId = defaultOptionId
        self.options = options
        self.verifyProbeId = verifyProbeId
        self.allowExitCodes = allowExitCodes
    }

    /// Convenience legacy-compatible initializer matching old `NetFix(...)` call sites.
    public init(
        id: String,
        title: String,
        summary: String,
        expected: String,
        command: String,
        revertCommand: String? = nil,
        needsAdmin: Bool = false,
        kind: FixKind = .refresh,
        category: String? = nil,
        privilegeLevel: String? = nil,
        authNote: String? = nil,
        isDiagnostic: Bool? = nil,
        defaultOptionId: String? = nil,
        options: [NetFixOption]? = nil,
        verifyProbeId: String? = nil,
        priority: Int = 50
    ) {
        let resolvedCat = category.flatMap(FixCategory.init(rawValue:)) ?? .general
        let resolvedKind: FixKind = (isDiagnostic == true) ? .diagnostic : kind
        let resolvedPriv = privilegeLevel.flatMap(PrivilegeLevel.init(rawValue:)) ?? (needsAdmin ? .root : .none)
        self.init(
            id: id,
            title: title,
            category: resolvedCat,
            summary: summary,
            expectedImpact: expected,
            command: command,
            revertCommand: revertCommand,
            needsAdmin: needsAdmin,
            privilegeLevel: resolvedPriv,
            authNote: authNote,
            kind: resolvedKind,
            priority: priority,
            defaultOptionId: defaultOptionId,
            options: options,
            verifyProbeId: verifyProbeId
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, category, summary, expectedImpact, expected, command, revertCommand
        case needsAdmin, privilegeLevel, authNote, kind, isDiagnostic, priority
        case defaultOptionId, options, verifyProbeId, allowExitCodes
        case timeoutSeconds, parser, revertCapture
        case catalogSupportedTransports = "supportedTransports"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let title = try c.decode(String.self, forKey: .title)
        let catStr = try c.decodeIfPresent(String.self, forKey: .category)
        let cat = catStr.flatMap(FixCategory.init(rawValue:)) ?? .general
        let summary = try c.decode(String.self, forKey: .summary)
        let expected = try c.decodeIfPresent(String.self, forKey: .expectedImpact)
            ?? c.decodeIfPresent(String.self, forKey: .expected)
            ?? ""
        let opts = try c.decodeIfPresent([NetFixOption].self, forKey: .options)
        let cmd = try c.decodeIfPresent(String.self, forKey: .command) ?? opts?.first?.command ?? ""
        let rev = try c.decodeIfPresent(String.self, forKey: .revertCommand)
        let needsAdmin = try c.decodeIfPresent(Bool.self, forKey: .needsAdmin) ?? false
        let privStr = try c.decodeIfPresent(String.self, forKey: .privilegeLevel)
        let priv = privStr.flatMap(PrivilegeLevel.init(rawValue:)) ?? (needsAdmin ? .root : .none)
        let authNote = try c.decodeIfPresent(String.self, forKey: .authNote)
        let isDiag = try c.decodeIfPresent(Bool.self, forKey: .isDiagnostic) ?? false
        let rawKind = try c.decodeIfPresent(String.self, forKey: .kind)
        let parsedKind = rawKind.flatMap(FixKind.init(rawValue:)) ?? .refresh
        let finalKind: FixKind = isDiag ? .diagnostic : parsedKind
        let priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 50
        let defaultOpt = try c.decodeIfPresent(String.self, forKey: .defaultOptionId)
        let verifyProbe = try c.decodeIfPresent(String.self, forKey: .verifyProbeId)
        let allowCodes = try c.decodeIfPresent([Int].self, forKey: .allowExitCodes)
        let timeoutSec = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
        let parserKey = try c.decodeIfPresent(String.self, forKey: .parser)
        let revCapture = try c.decodeIfPresent(String.self, forKey: .revertCapture)
        let supTransports = try c.decodeIfPresent([String].self, forKey: .catalogSupportedTransports)

        self.init(
            id: id,
            title: title,
            category: cat,
            summary: summary,
            expectedImpact: expected,
            command: cmd,
            revertCommand: rev,
            needsAdmin: needsAdmin,
            privilegeLevel: priv,
            authNote: authNote,
            kind: finalKind,
            priority: priority,
            defaultOptionId: defaultOpt,
            options: opts,
            verifyProbeId: verifyProbe,
            allowExitCodes: allowCodes
        )
        self.timeoutSeconds = timeoutSec
        self.parser = parserKey
        self.revertCapture = revCapture
        self.catalogSupportedTransports = supTransports
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(categoryEnum.rawValue, forKey: .category)
        try c.encode(summary, forKey: .summary)
        try c.encode(expectedImpact, forKey: .expectedImpact)
        try c.encode(command, forKey: .command)
        try c.encodeIfPresent(revertCommand, forKey: .revertCommand)
        try c.encode(needsAdmin, forKey: .needsAdmin)
        try c.encode(privilegeTier.rawValue, forKey: .privilegeLevel)
        try c.encodeIfPresent(authNote, forKey: .authNote)
        try c.encode(fixKind.rawValue, forKey: .kind)
        try c.encode(priority, forKey: .priority)
        try c.encodeIfPresent(defaultOptionId, forKey: .defaultOptionId)
        try c.encodeIfPresent(options, forKey: .options)
        try c.encodeIfPresent(verifyProbeId, forKey: .verifyProbeId)
        try c.encodeIfPresent(allowExitCodes, forKey: .allowExitCodes)
        try c.encodeIfPresent(timeoutSeconds, forKey: .timeoutSeconds)
        try c.encodeIfPresent(parser, forKey: .parser)
        try c.encodeIfPresent(revertCapture, forKey: .revertCapture)
        try c.encodeIfPresent(catalogSupportedTransports, forKey: .catalogSupportedTransports)
    }

    public func resolvedOption(id: String?) -> NetFixOption? {
        guard let opts = options, !opts.isEmpty else { return nil }
        if let id, !id.isEmpty, let match = opts.first(where: { $0.id == id }) {
            return match
        }
        if let def = defaultOptionId, let match = opts.first(where: { $0.id == def }) {
            return match
        }
        return opts.first
    }

    public func resolvedCommand(optionID: String? = nil, revert: Bool = false) -> String {
        if hasOptions, let opt = resolvedOption(id: optionID) {
            return revert ? (opt.revertCommand ?? "") : opt.command
        }
        return revert ? (revertCommand ?? "") : command
    }
}

public typealias NetFix = CatalogFix
public typealias NetworkFix = CatalogFix

public struct OptimizationLibrary: Codable, Sendable {
    public let schemaVersion: String
    public let generatedAt: Date?
    public let model: String
    public let diagnosedEnvironment: String
    public let privilegeTiers: [String: String]?
    public let fixes: [CatalogFix]

    public static func load(from url: URL) throws -> OptimizationLibrary {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded: OptimizationLibrary
        do {
            decoded = try decoder.decode(OptimizationLibrary.self, from: data)
        } catch {
            NetPilotLogger.shared.log(.error, .config, "optimization_library_decode_failed", fields: [
                LogField("path", url.path),
                LogField("error", String(describing: error)),
            ])
            throw error
        }
        guard decoded.schemaVersion.hasPrefix("2.") else {
            let err = NSError(
                domain: "NetPilot.OptimizationLibrary",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported schemaVersion '\(decoded.schemaVersion)' (expected 2.x)"]
            )
            NetPilotLogger.shared.log(.error, .config, "optimization_library_unsupported_schema", fields: [
                LogField("path", url.path),
                LogField("schemaVersion", decoded.schemaVersion),
            ])
            throw err
        }
        let validated = decoded.fixes.filter { entry in
            let safe = OptimizationCatalog.isSafeCatalogEntry(entry)
            if !safe {
                NetPilotLogger.shared.log(.error, .config, "catalog_entry_rejected_unsafe", fields: [
                    LogField("id", entry.id),
                ])
            }
            return safe
        }
        return OptimizationLibrary(
            schemaVersion: decoded.schemaVersion,
            generatedAt: decoded.generatedAt,
            model: decoded.model,
            diagnosedEnvironment: decoded.diagnosedEnvironment,
            privilegeTiers: decoded.privilegeTiers,
            fixes: validated
        )
    }
}

public struct CustomOptimizationLibrary: Codable, Sendable {
    public var generatedAt: String
    public var model: String
    public var diagnosedEnvironment: String
    public var fixes: [CatalogFix]

    public init(
        generatedAt: String = ISO8601DateFormatter().string(from: Date()),
        model: String = "netpilot-catalog-v2.2",
        diagnosedEnvironment: String = "Default macOS",
        fixes: [CatalogFix] = []
    ) {
        self.generatedAt = generatedAt
        self.model = model
        self.diagnosedEnvironment = diagnosedEnvironment
        self.fixes = fixes
    }
}

/// Single canonical validator for all catalog and hot-loaded user commands.
public enum FixCatalogValidator {
    public static func isSafeCommand(_ command: String?) -> Bool {
        OptimizationCatalog.isSafePlaybookCommand(command)
    }
}

// MARK: - Single Mtime-Cached OptimizationCatalog

public final class OptimizationCatalog: @unchecked Sendable {
    public static let shared = OptimizationCatalog()

    private let lock = NSLock()
    private var cachedURL: URL?
    private var cachedMTime: Date?
    private var cachedFixes: [CatalogFix]?

    public let userLibraryURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".netpilot/optimization_library.json")

    private init() {}

    private func resolveDefaultURL() -> URL? {
        let fm = FileManager.default
        if !NetPilotLogger.isRunningTests && fm.fileExists(atPath: userLibraryURL.path) {
            return userLibraryURL
        }
        if let bundled = Bundle.main.url(forResource: "optimization_library", withExtension: "json") {
            return bundled
        }
        // Development / swift test fallback: walk up from source/working directory if present
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for candidate in [
            cwd.appendingPathComponent("optimization_library.json"),
            cwd.deletingLastPathComponent().appendingPathComponent("optimization_library.json"),
        ] where fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    /// Loads and safety-validates all catalog entries, mtime-cached for the active library file.
    public func loadFixes(from explicitURL: URL? = nil) -> [CatalogFix] {
        if let explicitURL {
            return Self.decodeAndValidate(from: explicitURL)
        }

        lock.lock()
        defer { lock.unlock() }

        guard let url = resolveDefaultURL() else {
            return cachedFixes ?? Self.minimalBuiltInFallback()
        }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if cachedURL == url, cachedMTime == mtime, let cachedFixes {
            return cachedFixes
        }

        let loaded = Self.decodeAndValidate(from: url)
        if !loaded.isEmpty {
            cachedURL = url
            cachedMTime = mtime
            cachedFixes = loaded
            return loaded
        }
        return cachedFixes ?? Self.minimalBuiltInFallback()
    }

    public func actionableFixes(from explicitURL: URL? = nil) -> [CatalogFix] {
        loadFixes(from: explicitURL).filter { $0.fixKind != .diagnostic }
    }

    public func diagnosticProbes(from explicitURL: URL? = nil) -> [CatalogFix] {
        loadFixes(from: explicitURL).filter { $0.fixKind == .diagnostic }
    }

    public func fix(withID id: String) -> CatalogFix? {
        loadFixes().first(where: { $0.id == id })
    }

    private static func decodeAndValidate(from url: URL) -> [CatalogFix] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            NetPilotLogger.shared.log(.error, .config, "catalog_file_read_failed", fields: [
                LogField("path", url.path),
                LogField("error", String(describing: error)),
            ])
            return []
        }

        // Reject any file that explicitly declares a non-2.x schemaVersion before falling back to CustomOptimizationLibrary
        if let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rawSchema = rootObj["schemaVersion"] as? String,
           !rawSchema.hasPrefix("2.") {
            NetPilotLogger.shared.log(.error, .config, "optimization_library_unsupported_schema", fields: [
                LogField("path", url.path),
                LogField("schemaVersion", rawSchema),
            ])
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let rawFixes: [CatalogFix]
        do {
            let v2 = try decoder.decode(OptimizationLibrary.self, from: data)
            guard v2.schemaVersion.hasPrefix("2.") else {
                NetPilotLogger.shared.log(.error, .config, "optimization_library_unsupported_schema", fields: [
                    LogField("path", url.path),
                    LogField("schemaVersion", v2.schemaVersion),
                ])
                return []
            }
            rawFixes = v2.fixes
        } catch let primaryErr {
            do {
                let custom = try JSONDecoder().decode(CustomOptimizationLibrary.self, from: data)
                rawFixes = custom.fixes
            } catch {
                NetPilotLogger.shared.log(.error, .config, "optimization_library_decode_failed", fields: [
                    LogField("path", url.path),
                    LogField("error", String(describing: primaryErr)),
                ])
                return []
            }
        }

        let safe = rawFixes.filter { entry in
            let opts = entry.options ?? []
            let hasCmd = !entry.command.isEmpty || (!opts.isEmpty && opts.allSatisfy { !$0.command.isEmpty })
            guard hasCmd else { return false }
            guard isSafeCatalogEntry(entry) else {
                NetPilotLogger.shared.log(.error, .config, "catalog_entry_rejected_unsafe", fields: [
                    LogField("id", entry.id),
                ])
                return false
            }
            return true
        }
        NetPilotLogger.shared.logConfigLoaded(name: "optimization_library.json", url: url, count: safe.count, countKey: "items")
        return safe
    }

    /// Enforces command allowlisting across main command, revertCommand, and all parameterized options.
    public static func isSafeCatalogEntry(_ fix: CatalogFix) -> Bool {
        if !fix.command.isEmpty && !isSafePlaybookCommand(fix.command) {
            return false
        }
        if let rev = fix.revertCommand, !rev.isEmpty, !isSafePlaybookCommand(rev) {
            return false
        }
        for opt in fix.options ?? [] {
            if !isSafePlaybookCommand(opt.command) { return false }
            if let optRev = opt.revertCommand, !optRev.isEmpty, !isSafePlaybookCommand(optRev) {
                return false
            }
        }
        return true
    }

    /// Strictly validates playbook/catalog shell commands against destructive operations, command substitution,
    /// metacharacter injection, leaving Wi-Fi powered off, or unapproved binaries/flags.
    public static func isSafePlaybookCommand(_ command: String?) -> Bool {
        guard let raw = command else {
            return true
        }
        // Reject raw control / newline injection before trimming!
        if raw.contains("\n") || raw.contains("\r") || raw.contains("\0") {
            return false
        }
        let cmd = raw.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else {
            return true
        }

        if cmd.contains("$(") || cmd.contains("`") {
            return false
        }

        // Exact full-string audited regex for dhcp_scutil_refresh (either substituted enX or catalog placeholder)
        if cmd.range(
            of: #"^printf 'add State:/Network/Interface/(?:[a-z]+[0-9]+|\{(?:active|wifi|ethernet)_device\})/RefreshConfiguration temporary\\n' \| scutil$"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return true
        }

        // Reject shell metacharacters outside quotes (<, >, >>, <(, >(, ||, single &) and unclosed quotes
        if hasForbiddenUnquotedMetacharacters(cmd) {
            return false
        }

        let lower = cmd.lowercased()
        let forbiddenPatterns = [
            "rm -rf",
            "rm -f /",
            "mkfs",
            "dd if=",
            "shutdown",
            "reboot",
            "halt",
            "> /etc/",
            "| sh",
            "| zsh",
            "| bash"
        ]
        if forbiddenPatterns.contains(where: { lower.contains($0) }) {
            return false
        }

        // Never allow turning Wi-Fi off unless the exact same command turns it back on (soft bounce).
        if lower.contains("setairportpower") {
            let turnsOff = lower.range(of: #"setairportpower\s+\S+\s+off"#, options: .regularExpression) != nil
            let turnsOn = lower.range(of: #"setairportpower\s+\S+\s+on"#, options: .regularExpression) != nil
            if turnsOff && !turnsOn {
                return false
            }
        }

        let allowedPrefixes = [
            "networksetup ",
            "dscacheutil ",
            "killall ",
            "arp ",
            "ndp ",
            "sysctl ",
            "cupsenable ",
            "cupsaccept ",
            "scutil ",
            "dig ",
            "wdutil ",
            "system_profiler ",
            "ipconfig ",
            "netstat ",
            "networkquality ",
            "/usr/libexec/applicationfirewall/socketfilterfw ",
            "systemextensionsctl ",
            "lsof ",
            "nettop ",
            "pgrep ",
            "lpstat ",
            "dns-sd ",
            "ping ",
            "ping6 ",
            "traceroute ",
            "sleep ",
            "echo "
        ]

        let rawSegments = splitLogicalAndSemicolonSegments(cmd)
        let segments = rawSegments.compactMap { rawSeg -> String? in
            let s = rawSeg.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { return nil }
            let pipeParts = splitOutsideQuotes(s, separator: "|")
            if pipeParts.count > 1 {
                let rhs = pipeParts[1].trimmingCharacters(in: .whitespaces).lowercased()
                if pipeParts.count == 2 && rhs.hasPrefix("grep ") {
                    return pipeParts[0].trimmingCharacters(in: .whitespaces)
                }
                return "__disallowed_pipe__"
            }
            return s
        }

        guard !segments.isEmpty else { return false }

        return segments.allSatisfy { seg in
            let segLower = seg.lowercased()
            if segLower.hasPrefix("curl ") || segLower == "curl" {
                return isSafeCurlSegment(seg)
            }
            if segLower.hasPrefix("open ") || segLower == "open" {
                return isSafeOpenSegment(seg)
            }
            if segLower.hasPrefix("nc ") || segLower == "nc" {
                return isSafeNetcatSegment(seg)
            }
            if segLower.hasPrefix("route ") || segLower == "route" {
                return isSafeRouteSegment(seg)
            }
            if segLower.hasPrefix("ifconfig ") || segLower == "ifconfig" {
                return isSafeIfconfigSegment(seg)
            }
            if segLower.hasPrefix("pfctl ") || segLower == "pfctl" {
                return segLower == "pfctl -s info"
            }
            if segLower.hasPrefix("cat ") || segLower == "cat" {
                return segLower == "cat /etc/hosts" || segLower == "cat /etc/resolv.conf"
            }
            return allowedPrefixes.contains {
                segLower == $0.trimmingCharacters(in: .whitespaces) || segLower.hasPrefix($0)
            }
        }
    }

    private static func isSafeIfconfigSegment(_ seg: String) -> Bool {
        if seg == "ifconfig" || seg == "ifconfig -a" {
            return true
        }
        if seg == "ifconfig awdl0 up" || seg == "ifconfig awdl0 down" {
            return true
        }
        return seg.range(of: #"^ifconfig\s+[a-z]+[0-9]+$"#, options: .regularExpression) != nil
    }

    private static func isSafeCurlSegment(_ seg: String) -> Bool {
        let lower = seg.lowercased()
        let forbiddenFlags = [" -o", " --output", " -d", " --data", " -f", " --form", " -t", " --upload-file", " -k"]
        if forbiddenFlags.contains(where: { lower.contains($0) }) || seg.contains(" -O") {
            return false
        }
        return seg.range(
            of: #"^curl\s+-sI\s+-m\s+\d+\s+'?(?:http://captive\.apple\.com(?:/[^\s']*)?|https://www\.apple\.com(?:/[^\s']*)?)'?$"#,
            options: .regularExpression
        ) != nil
    }

    private static func isSafeOpenSegment(_ seg: String) -> Bool {
        if seg == "open -a 'Wireless Diagnostics'" || seg == "open -a \"Wireless Diagnostics\"" {
            return true
        }
        if seg == "open 'http://captive.apple.com/hotspot-detect.html'"
            || seg == "open \"http://captive.apple.com/hotspot-detect.html\""
            || seg == "open http://captive.apple.com/hotspot-detect.html" {
            return true
        }
        if seg.range(
            of: #"^open\s+'?x-apple\.systempreferences:[A-Za-z0-9._-]+'?$"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        return false
    }

    private static func isSafeNetcatSegment(_ seg: String) -> Bool {
        seg.range(
            of: #"^nc\s+-zv(?:\s+-G\s+\d+|\s+-w\s+\d+)?\s+[A-Za-z0-9.:_-]+\s+\d+$"#,
            options: .regularExpression
        ) != nil
    }

    private static func isSafeRouteSegment(_ seg: String) -> Bool {
        let lower = seg.lowercased()
        if lower.contains("flush") || lower.contains("delete") || lower.contains("add") || lower.contains("change") {
            return false
        }
        return seg.range(
            of: #"^route\s+-n\s+get(?:\s+-inet6)?\s+[A-Za-z0-9.:/_-]+$"#,
            options: .regularExpression
        ) != nil
    }

    private static func hasForbiddenUnquotedMetacharacters(_ text: String) -> Bool {
        let chars = Array(text)
        var inSingle = false
        var inDouble = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && inDouble && i + 1 < chars.count {
                i += 2
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                i += 1
                continue
            }
            if !inSingle && !inDouble {
                if ch == ">" || ch == "<" || ch == "(" || ch == ")" {
                    return true
                }
                if ch == "|" && i + 1 < chars.count && chars[i + 1] == "|" {
                    return true
                }
                if ch == "&" {
                    if i + 1 < chars.count && chars[i + 1] == "&" {
                        i += 2
                        continue
                    }
                    return true // single `&` backgrounding disallowed
                }
            }
            i += 1
        }
        return inSingle || inDouble
    }

    private static func splitLogicalAndSemicolonSegments(_ text: String) -> [String] {
        let chars = Array(text)
        var parts: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && inDouble && i + 1 < chars.count {
                current.append(ch)
                current.append(chars[i + 1])
                i += 2
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                current.append(ch)
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
                current.append(ch)
            } else if !inSingle && !inDouble && ch == ";" {
                parts.append(current)
                current = ""
            } else if !inSingle && !inDouble && ch == "&" && i + 1 < chars.count && chars[i + 1] == "&" {
                parts.append(current)
                current = ""
                i += 2
                continue
            } else {
                current.append(ch)
            }
            i += 1
        }
        parts.append(current)
        return parts
    }

    private static func splitOutsideQuotes(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        for ch in text {
            if ch == "'" && !inDouble {
                inSingle.toggle()
                current.append(ch)
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
                current.append(ch)
            } else if ch == separator && !inSingle && !inDouble {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    private static func minimalBuiltInFallback() -> [CatalogFix] {
        var dnsFix = CatalogFix(
            id: "dns_set_resolver",
            title: "Set DNS Resolver",
            category: .dns,
            summary: "Switches DNS on the active network service to a public anycast resolver or restores automatic router DHCP DNS.",
            expectedImpact: "Fixes slow or failing domain lookups.",
            revertCommand: nil,
            needsAdmin: true,
            privilegeLevel: .admin_conditional,
            kind: .changesSetting,
            priority: 11,
            defaultOptionId: "cloudflare",
            options: [
                NetFixOption(id: "cloudflare", label: "Cloudflare (1.1.1.1)", shortLabel: "Cloudflare", command: "networksetup -setdnsservers {active_service} 1.1.1.1 1.0.0.1; dscacheutil -flushcache", revertCommand: "networksetup -setdnsservers {active_service} empty; dscacheutil -flushcache"),
                NetFixOption(id: "google", label: "Google (8.8.8.8)", shortLabel: "Google", command: "networksetup -setdnsservers {active_service} 8.8.8.8 8.8.4.4; dscacheutil -flushcache", revertCommand: "networksetup -setdnsservers {active_service} empty; dscacheutil -flushcache"),
                NetFixOption(id: "dhcp", label: "Automatic (Router DHCP)", shortLabel: "DHCP", command: "networksetup -setdnsservers {active_service} empty; dscacheutil -flushcache", revertCommand: nil),
            ]
        )
        dnsFix.revertCapture = "dns"
        dnsFix.catalogSupportedTransports = ["wifi", "ethernet"]

        return [
            CatalogFix(
                id: "dns_flush_cache",
                title: "Flush DNS Cache & Reload mDNSResponder",
                category: .dns,
                summary: "Clears cached name lookups and sends SIGHUP to mDNSResponder.",
                expectedImpact: "Resolves stale or poisoned DNS entries immediately.",
                command: "dscacheutil -flushcache; killall -HUP mDNSResponder",
                needsAdmin: true,
                privilegeLevel: .root,
                kind: .refresh,
                priority: 10
            ),
            CatalogFix(
                id: "captive_open_signin",
                title: "Open Captive Portal Sign-In Page",
                category: .captive,
                summary: "Opens http://captive.apple.com/hotspot-detect.html in your browser.",
                expectedImpact: "Unlocks internet once you sign in or accept portal terms.",
                command: "open 'http://captive.apple.com/hotspot-detect.html'",
                needsAdmin: false,
                privilegeLevel: PrivilegeLevel.none,
                kind: .opensUI,
                priority: 14
            ),
            dnsFix,
        ]
    }
}
