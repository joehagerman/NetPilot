import Foundation
import CoreWLAN

/// Facade forwarding directly to the consolidated mtime-cached `OptimizationCatalog`.
public enum FixCatalog {
    public static var libraryFileURL: URL { OptimizationCatalog.shared.userLibraryURL }

    public static func loadCustomLibrary(from url: URL? = nil) -> [CatalogFix] {
        OptimizationCatalog.shared.loadFixes(from: url)
    }

    public static func saveCustomLibrary(_ library: CustomOptimizationLibrary, to url: URL = libraryFileURL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(library) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func allCatalogFixes(for _: HealthSnapshot = HealthSnapshot()) -> [CatalogFix] {
        OptimizationCatalog.shared.loadFixes()
    }

    public static func isSafePlaybookCommand(_ command: String?) -> Bool {
        OptimizationCatalog.isSafePlaybookCommand(command)
    }
}

/// Executes allowlisted fixes. Admin fixes use the native macOS password / Touch ID prompt.
public enum CommandExecutor {

    public struct ResolvedPlaceholders: Sendable, Equatable {
        public let activeService: String
        public let activeDevice: String
        public let wifiService: String
        public let wifiDevice: String
        public let ethernetService: String
        public let ethernetDevice: String

        public init(
            activeService: String,
            activeDevice: String,
            wifiService: String,
            wifiDevice: String,
            ethernetService: String,
            ethernetDevice: String
        ) {
            self.activeService = activeService
            self.activeDevice = activeDevice
            self.wifiService = wifiService
            self.wifiDevice = wifiDevice
            self.ethernetService = ethernetService
            self.ethernetDevice = ethernetDevice
        }
    }

    /// Resolves placeholders natively from `NetworkTargetResolver.shared.resolveActiveTarget()` (zero subprocesses).
    public static func resolvePlaceholders(
        targetService: String? = nil,
        targetInterface: String? = nil
    ) -> ResolvedPlaceholders {
        let resolved = NetworkTargetResolver.shared.resolveActiveTarget()
        let ordered = resolved?.allOrderedServices ?? []

        let wifiEntry = ordered.first(where: { $0.physicalTransport == .wifi && $0.isEnabled })
            ?? ordered.first(where: { $0.physicalTransport == .wifi })
        let ethEntry = ordered.first(where: {
            $0.physicalTransport == .ethernet && $0.isEnabled && !$0.serviceName.localizedCaseInsensitiveContains("Thunderbolt Bridge")
        }) ?? ordered.first(where: {
            $0.physicalTransport == .ethernet && !$0.serviceName.localizedCaseInsensitiveContains("Thunderbolt Bridge")
        })

        let cwWiFiDev = CWWiFiClient.shared().interface()?.interfaceName
        let wifiSvc = wifiEntry?.serviceName ?? "Wi-Fi"
        let wifiDev = sanitizeBSDDevice(wifiEntry?.bsdDevice ?? cwWiFiDev, fallback: "en0")

        let ethSvc = ethEntry?.serviceName ?? "Ethernet"
        let ethDev = sanitizeBSDDevice(ethEntry?.bsdDevice, fallback: resolved?.physicalTransport == .ethernet ? resolved?.bsdDevice ?? "en1" : "en1")

        let activeSvc = (targetService?.isEmpty == false ? targetService : nil)
            ?? resolved?.serviceName
            ?? wifiSvc
        let activeDev = sanitizeBSDDevice(
            (targetInterface?.isEmpty == false ? targetInterface : nil) ?? resolved?.bsdDevice,
            fallback: resolved?.physicalTransport == .ethernet ? ethDev : wifiDev
        )

        return ResolvedPlaceholders(
            activeService: activeSvc,
            activeDevice: activeDev,
            wifiService: wifiSvc,
            wifiDevice: wifiDev,
            ethernetService: ethSvc,
            ethernetDevice: ethDev
        )
    }

    private static func sanitizeBSDDevice(_ raw: String?, fallback: String) -> String {
        guard let raw, raw.range(of: #"^[a-z]+[0-9]+$"#, options: .regularExpression) != nil else {
            return fallback
        }
        return raw
    }

    /// Substitutes `{active_service}`, `{active_device}`, `{wifi_service}`, `{wifi_device}`, `{ethernet_service}`, and `{ethernet_device}`.
    public static func substitutePlaceholders(
        _ command: String,
        placeholders p: ResolvedPlaceholders,
        fix: CatalogFix? = nil
    ) -> String {
        let isWiFiOnly = fix.map { ($0.id.hasPrefix("wifi_") || $0.categoryEnum == .wifi) && !$0.supportedTransports.contains(.wiredEthernet) } ?? false
        let isEthOnly = fix.map { $0.id.hasPrefix("eth_") && !$0.supportedTransports.contains(.wifi) } ?? false

        let targetSvc = isWiFiOnly ? p.wifiService : (isEthOnly ? p.ethernetService : p.activeService)
        let targetDev = isWiFiOnly ? p.wifiDevice : (isEthOnly ? p.ethernetDevice : p.activeDevice)

        func quote(_ s: String) -> String {
            "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'"
        }

        let qActive = quote(targetSvc)
        let qWiFi = quote(p.wifiService)
        let qEth = quote(p.ethernetService)

        var out = command
            .replacingOccurrences(of: "{active_service}", with: qActive)
            .replacingOccurrences(of: "{active_device}", with: targetDev)
            .replacingOccurrences(of: "{wifi_service}", with: qWiFi)
            .replacingOccurrences(of: "{wifi_device}", with: p.wifiDevice)
            .replacingOccurrences(of: "{ethernet_service}", with: qEth)
            .replacingOccurrences(of: "{ethernet_device}", with: p.ethernetDevice)
            .replacingOccurrences(of: "'Wi-Fi'", with: qActive)
            .replacingOccurrences(of: "'USB 10/100/1000 LAN'", with: qEth)
        if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])en0(?![A-Za-z0-9_])"#) {
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: targetDev)
        }
        return out
    }

    /// Returns the substituted shell preview string for a fix + option (used by CLI & UI).
    public static func previewSubstitutedCommand(
        _ fix: CatalogFix,
        optionID: String? = nil,
        revert: Bool = false,
        targetService: String? = nil,
        targetInterface: String? = nil
    ) -> String {
        let raw = fix.resolvedCommand(optionID: optionID, revert: revert)
        guard !raw.isEmpty else { return "" }
        let p = resolvePlaceholders(targetService: targetService, targetInterface: targetInterface)
        return substitutePlaceholders(raw, placeholders: p, fix: fix)
    }

    public static func execute(
        _ fix: CatalogFix,
        optionID: String? = nil,
        revert: Bool = false,
        targetService: String? = nil,
        targetInterface: String? = nil,
        revertSnapshot: RevertSnapshot? = nil,
        runID: String? = nil,
        asProbe: Bool = false
    ) async -> CommandExecutionResult {
        let resolvedOpt = fix.resolvedOption(id: optionID)

        // When reverting, prefer captured RevertSnapshot restoration command over static fallback
        let rawCmd: String
        if revert, let savedCmd = revertSnapshot?.restorationCommand(), !savedCmd.isEmpty {
            rawCmd = savedCmd
        } else {
            rawCmd = fix.resolvedCommand(optionID: optionID, revert: revert)
        }

        guard !rawCmd.isEmpty else {
            return .init(exitCode: -1, output: "Nothing to run.", durationMs: 0, succeeded: false)
        }

        guard FixCatalogValidator.isSafeCommand(rawCmd) else {
            return .init(exitCode: -1, output: "Blocked unsafe command syntax.", durationMs: 0, succeeded: false)
        }

        // Dedicated native Swift handlers (except when running a captured dynamic revert command)
        if !(revert && revertSnapshot?.restorationCommand() != nil),
           let native = await runNativeHandlerIfApplicable(fix.id, optionID: optionID, revert: revert, runID: runID, asProbe: asProbe) {
            return native
        }

        let placeholders = resolvePlaceholders(targetService: targetService, targetInterface: targetInterface)
        let cmd = (revert && revertSnapshot?.restorationCommand() != nil)
            ? rawCmd
            : substitutePlaceholders(rawCmd, placeholders: placeholders, fix: fix)

        guard FixCatalogValidator.isSafeCommand(cmd) else {
            return .init(exitCode: -1, output: "Blocked unsafe substituted command syntax.", durationMs: 0, succeeded: false)
        }

        let level = fix.effectivePrivilege
        let cmdTimeout = TimeInterval(fix.timeoutSeconds ?? 15)
        var elevated = false
        var r: Shell.Result
        if level == "none" {
            r = await Shell.run("/bin/zsh", ["-c", cmd], timeout: cmdTimeout)
        } else if level == "admin_conditional" {
            let direct = await Shell.run("/bin/zsh", ["-c", cmd], timeout: cmdTimeout)
            let lower = direct.output.lowercased()
            if direct.status == 0 || (!lower.contains("requires admin") && !lower.contains("not authorized") && !lower.contains("permission denied")) {
                r = direct
            } else {
                elevated = true
                let escaped = escapeAppleScriptString(cmd)
                let safeTitle = escapeAppleScriptString(fix.title)
                r = await Shell.run(
                    "/usr/bin/osascript",
                    ["-e", "do shell script \"\(escaped)\" with prompt \"NetPilot wants to: \(safeTitle)\" with administrator privileges"],
                    timeout: 120
                )
            }
        } else {
            elevated = true
            let escaped = escapeAppleScriptString(cmd)
            let safeTitle = escapeAppleScriptString(fix.title)
            r = await Shell.run(
                "/usr/bin/osascript",
                ["-e", "do shell script \"\(escaped)\" with prompt \"NetPilot wants to: \(safeTitle)\" with administrator privileges"],
                timeout: 120
            )
        }

        let out = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedCodes = fix.allowExitCodes ?? [0]
        let ok = allowedCodes.contains(Int(r.status))

        var fields: [LogField] = [LogField("id", fix.id)]
        if let opt = resolvedOpt {
            fields.append(LogField("option", opt.id))
        }
        fields.append(contentsOf: [
            LogField("priv", level),
            LogField("elevated", elevated ? "true" : "false"),
            LogField("exit", "\(r.status)"),
            LogField("ms", String(format: "%.0f", r.durationMs)),
        ])
        if revert { fields.append(LogField("revert", "true")) }
        if r.status == -2 { fields.append(LogField("timeout", "true")) }
        if asProbe {
            fields.append(LogField("summary", LogFmt.oneLine(out, max: 200)))
        } else {
            fields.append(LogField("cmd", LogFmt.oneLine(cmd, max: 200)))
            fields.append(LogField("out", LogFmt.oneLine(out, max: 200)))
        }
        NetPilotLogger.shared.log(ok ? .info : .warn, asProbe ? .probe : .exec, run: runID, ms: r.durationMs, fields: fields)

        return .init(
            exitCode: r.status,
            output: out.isEmpty ? (ok ? "Done." : "Exited with code \(r.status).") : (out.contains("-128") ? "Cancelled." : out),
            durationMs: r.durationMs,
            succeeded: ok
        )
    }

    public static func run(
        _ fix: CatalogFix,
        optionID: String? = nil,
        revert: Bool = false,
        runID: String? = nil,
        asProbe: Bool = false
    ) async -> CommandExecutionResult {
        await execute(fix, optionID: optionID, revert: revert, runID: runID, asProbe: asProbe)
    }

    private static func runNativeHandlerIfApplicable(_ fixID: String, optionID: String? = nil, revert: Bool = false, runID: String?, asProbe: Bool) async -> CommandExecutionResult? {
        let t0 = CFAbsoluteTimeGetCurrent()
        switch fixID {
        case "wifi_check_current_ssid":
            if let iface = CWWiFiClient.shared().interface() {
                let ssid = iface.ssid() ?? "<redacted>"
                let bssid = iface.bssid() ?? "unknown"
                let rssi = iface.rssiValue()
                let noise = iface.noiseMeasurement()
                let ch = iface.wlanChannel()?.channelNumber ?? 0
                let band: String = switch iface.wlanChannel()?.channelBand {
                case .band5GHz: "5 GHz"
                case .band6GHz: "6 GHz"
                case .band2GHz: "2.4 GHz"
                default: "unknown"
                }
                let tx = Int(iface.transmitRate().rounded())
                let power = iface.powerOn() ? "on" : "off"
                let out = "Interface: \(iface.interfaceName ?? "en0") | Power: \(power) | SSID: \(ssid) | BSSID: \(bssid) | RSSI: \(rssi) dBm | Noise: \(noise) dBm | Channel: \(ch) (\(band)) | TxRate: \(tx) Mbps"
                return logNative(fixID: fixID, ok: iface.powerOn(), priv: "none", elevated: false, out: out, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)
            }
            let dev = resolvePlaceholders().wifiDevice
            let r = await Shell.run("/usr/sbin/ipconfig", ["getsummary", dev], timeout: 3)
            return logNative(fixID: fixID, ok: r.status == 0, priv: "none", elevated: false, out: r.output.isEmpty ? "Wi-Fi interface unavailable" : r.output, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "tcp_check_sysctl":
            let ecnProbe = await Shell.run("/usr/sbin/sysctl", ["-n", "net.inet.tcp.ecn"], timeout: 3)
            let ecnKeys = ecnProbe.status == 0 ? ["net.inet.tcp.ecn"] : ["net.inet.tcp.ecn_initiate_out", "net.inet.tcp.ecn_negotiate_in"]
            let keys = ["net.inet.tcp.pmtud_blackhole_detection"] + ecnKeys + ["net.inet.tcp.win_scale_factor", "net.inet.tcp.autorcvbufmax"]
            let r = await Shell.run("/usr/sbin/sysctl", keys, timeout: 3)
            return logNative(fixID: fixID, ok: r.status == 0, priv: "none", elevated: false, out: r.output, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "iface_set_priority":
            let resolvedTarget = NetworkTargetResolver.shared.resolveActiveTarget()
            let orderedKnown = resolvedTarget?.allOrderedServices ?? []

            // Also read full service list from networksetup so disabled/VPN/Bluetooth/Thunderbolt Bridge services are preserved at the tail
            let svcRes = await Shell.run("/usr/sbin/networksetup", ["-listallnetworkservices"], timeout: 3)
            let allSystemServices = svcRes.output.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("An asterisk") }
                .map { $0.hasPrefix("*") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }

            let wifiSvc: String? = orderedKnown.first(where: { $0.physicalTransport == .wifi && $0.isEnabled })?.serviceName
                ?? allSystemServices.first(where: { $0.localizedCaseInsensitiveContains("Wi-Fi") || $0.localizedCaseInsensitiveContains("AirPort") })
            guard let wifiSvc else {
                return logNative(fixID: fixID, ok: false, priv: "admin_conditional", elevated: false, out: "No active Wi-Fi service found.", ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)
            }

            let knownEthNames = orderedKnown
                .filter { $0.physicalTransport == .ethernet && $0.isEnabled && !$0.serviceName.localizedCaseInsensitiveContains("Thunderbolt Bridge") }
                .map(\.serviceName)
            let ethSvcs: [String]
            if !knownEthNames.isEmpty {
                ethSvcs = knownEthNames.filter { allSystemServices.isEmpty || allSystemServices.contains($0) }
            } else {
                ethSvcs = allSystemServices.filter { name in
                    guard name != wifiSvc, !name.localizedCaseInsensitiveContains("Thunderbolt Bridge") else { return false }
                    return name.localizedCaseInsensitiveContains("Ethernet")
                        || name.localizedCaseInsensitiveContains("LAN")
                        || name.localizedCaseInsensitiveContains("USB 10/")
                }
            }
            guard !ethSvcs.isEmpty else {
                return logNative(fixID: fixID, ok: false, priv: "admin_conditional", elevated: false, out: "No wired Ethernet service is currently configured on this Mac.", ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)
            }

            let baseOrder = allSystemServices.isEmpty ? orderedKnown.map(\.serviceName) : allSystemServices
            let others = baseOrder.filter { $0 != wifiSvc && !ethSvcs.contains($0) }
            let wantWifiFirst = revert ? (optionID != "wifi_first") : (optionID == "wifi_first")
            let ordered: [String] = wantWifiFirst ? ([wifiSvc] + ethSvcs + others) : (ethSvcs + [wifiSvc] + others)
            var r = await Shell.run("/usr/sbin/networksetup", ["-ordernetworkservices"] + ordered, timeout: 10)
            var elevated = false
            let lower = r.output.lowercased()
            if r.status != 0 && (lower.contains("requires admin") || lower.contains("not authorized") || lower.contains("permission denied")) {
                elevated = true
                let quotedArgs = ordered.map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
                let cmd = "/usr/sbin/networksetup -ordernetworkservices \(quotedArgs)"
                let escaped = escapeAppleScriptString(cmd)
                r = await Shell.run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with prompt \"NetPilot wants to: Set Network Service Priority\" with administrator privileges"], timeout: 120)
            }
            let ok = r.status == 0
            if ok {
                NetworkTargetResolver.shared.invalidate()
            }
            return logNative(fixID: fixID, ok: ok, priv: "admin_conditional", elevated: elevated, out: ok ? "Ordered services: \(ordered.joined(separator: " -> "))" : r.output, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "captive_restart_cna":
            if revert { return nil }
            _ = await Shell.run("/usr/bin/killall", ["Captive Network Assistant"], timeout: 3)
            let openRes = await Shell.run("/usr/bin/open", ["http://captive.apple.com/hotspot-detect.html"], timeout: 5)
            let ok = openRes.status == 0
            return logNative(fixID: fixID, ok: ok, out: ok ? "Restarted Captive Network Assistant and opened portal URL." : openRes.output, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "vpn_check_utun":
            if revert { return nil }
            let r = await Shell.run("/sbin/ifconfig", [], timeout: 3)
            let utunBlocks = parseUtunBlocks(from: r.output)
            return logNative(fixID: fixID, ok: r.status == 0, out: utunBlocks.isEmpty ? "No active utun interfaces." : utunBlocks, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "captive_check_private_relay":
            if revert { return nil }
            let r = await Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 3)
            let relay = filterPrivateRelayLines(from: r.output)
            return logNative(fixID: fixID, ok: r.status == 0, out: relay.isEmpty ? "No Private Relay resolvers found." : relay, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "print_unpause_all":
            if revert { return nil }
            let r = await Shell.run("/usr/bin/lpstat", ["-p"], timeout: 3)
            let printers = r.output.split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(separator: " ")
                guard parts.count >= 2, parts[0] == "printer" else { return nil }
                return String(parts[1])
            }
            var allOK = true
            var details: [String] = []
            for p in printers {
                let en = await Shell.run("/usr/sbin/cupsenable", [p], timeout: 3)
                let ac = await Shell.run("/usr/sbin/cupsaccept", [p], timeout: 3)
                if en.status != 0 || ac.status != 0 {
                    allOK = false
                    details.append("\(p): cupsenable=\(en.status) cupsaccept=\(ac.status)")
                } else {
                    details.append("\(p): enabled & accepting")
                }
            }
            return logNative(fixID: fixID, ok: allOK, out: printers.isEmpty ? "No paused printers found." : details.joined(separator: "; "), ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        case "bonjour_scan_airprint", "bonjour_scan_smb":
            if revert { return nil }
            let serviceType = fixID == "bonjour_scan_airprint" ? "_ipp._tcp" : "_smb._tcp"
            let r = await Shell.run("/usr/bin/dns-sd", ["-B", serviceType, "local."], timeout: 2.0)
            let out = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = r.status == 0 || r.status == -2 || !out.isEmpty
            return logNative(fixID: fixID, ok: ok, out: out.isEmpty ? "No \(serviceType) services discovered within 2s." : out, ms: (CFAbsoluteTimeGetCurrent() - t0) * 1000, runID: runID, asProbe: asProbe)

        default:
            return nil
        }
    }

    public static func escapeAppleScriptString(_ raw: String) -> String {
        let stripped = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        return stripped
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    public static func parseUtunBlocks(from ifconfigOutput: String) -> String {
        var blocks: [String] = []
        var current: [String] = []
        var inUtun = false
        for rawLine in ifconfigOutput.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let isHeader = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("\t")
            if isHeader {
                if inUtun && !current.isEmpty {
                    blocks.append(current.joined(separator: "\n"))
                }
                current = []
                inUtun = line.hasPrefix("utun")
            }
            if inUtun && !line.isEmpty {
                current.append(line)
            }
        }
        if inUtun && !current.isEmpty {
            blocks.append(current.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n")
    }

    public static func filterPrivateRelayLines(from scutilOutput: String) -> String {
        scutilOutput.split(separator: "\n")
            .map(String.init)
            .filter {
                $0.localizedCaseInsensitiveContains("mask")
                    || $0.localizedCaseInsensitiveContains("icloud")
                    || $0.localizedCaseInsensitiveContains("relay")
            }
            .prefix(12)
            .joined(separator: "\n")
    }

    private static func logNative(fixID: String, ok: Bool, priv: String = "none", elevated: Bool = false, out: String, ms: Double, runID: String?, asProbe: Bool) -> CommandExecutionResult {
        NetPilotLogger.shared.log(ok ? .info : .warn, asProbe ? .probe : .exec, run: runID, ms: ms, fields: [
            LogField("id", fixID),
            LogField("priv", priv),
            LogField("elevated", elevated ? "true" : "false"),
            LogField("exit", ok ? "0" : "1"),
            LogField("ms", String(format: "%.0f", ms)),
            LogField(asProbe ? "summary" : "out", LogFmt.oneLine(out, max: 200)),
        ])
        NetPilotLogger.shared.logDataEvent(
            category: asProbe ? .probe : .exec,
            event: "command_executed",
            runID: runID,
            durationMs: ms,
            payload: [
                "fix_id": fixID,
                "as_probe": asProbe,
                "privilege_tier": priv,
                "elevated": elevated,
                "exit_code": ok ? 0 : 1,
                "succeeded": ok,
                "output": out
            ]
        )
        return CommandExecutionResult(exitCode: ok ? 0 : 1, output: out, durationMs: ms, succeeded: ok)
    }
}
