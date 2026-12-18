import Foundation
import CoreWLAN
import SystemConfiguration
import CFNetwork
import Darwin
import dnssd

/// Lightweight native heartbeat collector for 15-second background polling.
/// Uses CoreWLAN, SCDynamicStore, POSIX `getifaddrs`, uncached `mDNSResponder` DNS queries (`dnssd`),
/// and a single 3-packet ICMP check — zero `dig`, zero `curl`, zero `system_profiler`, zero active Wi-Fi scans.
public enum HeartbeatCollector {

    /// Thread-safe store tracking previous `EthernetLinkMetrics` per `bsdDevice` so frame error deltas populate accurately.
    private final class EthernetBaselineStore: @unchecked Sendable {
        private let lock = NSLock()
        private var byDevice: [String: EthernetLinkMetrics] = [:]

        func previous(for bsdDevice: String) -> EthernetLinkMetrics? {
            lock.lock()
            defer { lock.unlock() }
            return byDevice[bsdDevice]
        }

        func update(_ metrics: EthernetLinkMetrics) {
            lock.lock()
            byDevice[metrics.bsdDevice] = metrics
            lock.unlock()
        }
    }

    private static let ethernetBaselines = EthernetBaselineStore()

    public struct NativeAddressing: Sendable {
        public var primaryInterface: String = "en0"
        public var serviceName: String = "Wi-Fi"
        public var router: String?
        public var ipv4ByInterface: [String: String] = [:]
        public var ipv6ByInterface: [String: String] = [:]
        public var activeVPNInterfaces: [String] = []
        public var activeEthernetInterface: String?
        public var dnsServers: [String] = []
        public var customDNS: [String] = []
        public var searchDomains: [String] = []
        public var proxySuspected: Bool = false
    }

    public static func collectNative() async -> HealthSnapshot {
        let start = CFAbsoluteTimeGetCurrent()
        var s = HealthSnapshot()

        // 1. In-process CoreWLAN read (< 1 ms, zero subprocesses)
        let wifi = HealthEngine.readWiFi()
        s.wifi = wifi.link

        // 2. In-process SCDynamicStore + POSIX getifaddrs (< 2 ms, zero subprocesses)
        let resolvedTarget = NetworkTargetResolver.shared.resolveActiveTarget()
        s.activeTarget = resolvedTarget
        let addr = readNativeSystemState(defaultWiFiDevice: wifi.interface)
        s.interface = resolvedTarget?.bsdDevice ?? addr.primaryInterface
        s.serviceName = resolvedTarget?.serviceName ?? addr.serviceName
        s.router = addr.router
        s.activeEthernetInterface = addr.activeEthernetInterface
        s.ip = addr.ipv4ByInterface[s.interface]
        s.ipv6 = addr.ipv6ByInterface[s.interface]
        s.dnsServers = addr.dnsServers
        s.customDNS = addr.customDNS
        s.isConstrained = (s.ip ?? "").hasPrefix("172.20.10.")

        // Determine ActiveTransport deterministically
        let hasVPN = !addr.activeVPNInterfaces.isEmpty || resolvedTarget?.activeVPNInterface != nil
        let onEthernet = resolvedTarget?.physicalTransport == .ethernet
            || (s.activeEthernetInterface != nil && s.interface == s.activeEthernetInterface)
            || (!s.interface.isEmpty && s.interface != wifi.interface && s.hasIP && wifi.link?.associated != true)

        if onEthernet {
            let prev = ethernetBaselines.previous(for: s.interface)
            let collected = await EthernetMetricsParser.collect(
                bsdDevice: s.interface,
                serviceName: s.serviceName,
                previous: prev
            )
            ethernetBaselines.update(collected)
            s.ethernetMetrics = collected
        }

        if !s.hasIP {
            s.transport = .offline
            s.resolver = ResolverContext(
                systemDNSLatencyMs: nil,
                scopedSplitDNSDomains: addr.searchDomains,
                activeVPNInterfaces: addr.activeVPNInterfaces,
                usesLocalLoopbackResolver: false,
                isBenignExpectedOverlay: false
            )
            s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
            HealthGrader.grade(&s)
            return s
        }

        if onEthernet {
            s.transport = hasVPN ? .vpnOverEthernet : .wiredEthernet
        } else {
            s.transport = hasVPN ? .vpnOverWiFi : .wifi
        }

        // 3. Concurrent lightweight reachability: uncached system DNS via mDNSResponder + 3-packet ICMP check
        let isV6Only = !s.hasRoutableIPv4 && s.hasRoutableIPv6
        async let dnsMs = measureSystemDNSLatency(host: "apple.com", timeoutSeconds: 2.0)
        async let edgePing: PingStats? = isV6Only
            ? HealthEngine.ping6("2606:4700:4700::1111", count: 3, timeout: 2.5)
            : HealthEngine.ping("1.1.1.1", count: 3, deadline: 2)

        let measuredDNS = await dnsMs
        let measuredPing = await edgePing

        s.dnsSystemMs = measuredDNS
        s.internetPing = measuredPing
        s.webReachable = (measuredPing?.reachable == true) && (measuredDNS != nil)

        // Only if ICMP failed or DNS failed on a link with an IP, check captive portal / gateway
        if !(measuredPing?.reachable ?? false) || measuredDNS == nil || addr.proxySuspected {
            let router = s.router
            let v4Router = router != nil && !(router ?? "").contains(":")
            async let gw: PingStats? = v4Router ? HealthEngine.ping(router!, count: 2, deadline: 2) : nil
            async let cap = HealthEngine.captiveCheck()
            s.gatewayPing = await gw
            let c = await cap
            s.webReachable = c.reachable
            s.webResponseMs = c.ms
            s.captivePortal = c.captive
        } else {
            s.captivePortal = false
        }

        // Build ResolverContext without subprocess if healthy; parse scutil --dns only if VPN/overlay or DNS anomaly
        let usesLoopbackOrMagic = s.dnsServers.contains { ns in
            let l = ns.lowercased()
            return l == "100.100.100.100" || l == "fd7a:115c:a1e0::53" || l.hasPrefix("127.") || l == "::1"
        }
        let slowCutoff = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: s.latencyMs)
        if hasVPN || usesLoopbackOrMagic || measuredDNS == nil || (measuredDNS ?? 0) >= slowCutoff {
            let scutil = await Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 1.5).output
            s.resolver = ResolverContext.parse(
                scutilDNS: scutil,
                systemDNSLatencyMs: measuredDNS,
                linkLatencyMs: s.latencyMs,
                captivePortal: s.captivePortal
            )
            if s.dnsServers.isEmpty {
                s.dnsServers = HealthEngine.parseResolvers(from: scutil)
            }
        } else {
            s.resolver = ResolverContext(
                systemDNSLatencyMs: measuredDNS,
                scopedSplitDNSDomains: addr.searchDomains,
                activeVPNInterfaces: addr.activeVPNInterfaces,
                usesLocalLoopbackResolver: usesLoopbackOrMagic,
                isBenignExpectedOverlay: false,
                overlayName: nil
            )
        }

        if s.routerMAC == nil, let router = s.router, !router.isEmpty, router != "--" {
            let arpOut = await Shell.run("/usr/sbin/arp", ["-n", router], timeout: 1.0).output
            if let macRange = arpOut.range(of: #"([0-9a-fA-F]{1,2}:){5}[0-9a-fA-F]{1,2}"#, options: .regularExpression) {
                s.routerMAC = String(arpOut[macRange]).lowercased()
            }
        }

        // Known Wi-Fi profile lookup (in-process plist/CoreWLAN read, zero subprocesses)
        s.profile = NetworkProfiles.lookup(ssid: s.wifi?.ssid, bssid: s.wifi?.bssid, routerIP: s.router, routerMAC: s.routerMAC)
        if s.wifi?.ssid == nil, let p = s.profile, s.wifi?.associated == true {
            s.wifi?.ssid = p.ssid
            s.wifi?.ssidSource = "Known-network match (\(p.matchedBy))"
        }

        s.durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        HealthGrader.grade(&s)
        return s
    }

    // MARK: - In-Process System State Readers

    static func readNativeSystemState(defaultWiFiDevice: String) -> NativeAddressing {
        var out = NativeAddressing()
        out.primaryInterface = defaultWiFiDevice

        // 1. POSIX getifaddrs for active IPv4, global IPv6, and VPN utun interfaces
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr {
            defer { freeifaddrs(firstAddr) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
            while let ifa = cursor?.pointee {
                let flags = Int32(ifa.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                let name = String(cString: ifa.ifa_name)

                if isUp, !isLoopback, let sa = ifa.ifa_addr {
                    let family = Int32(sa.pointee.sa_family)
                    if family == AF_INET {
                        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let bytes = hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                            let ip = String(decoding: bytes, as: UTF8.self)
                            if !ip.isEmpty {
                                out.ipv4ByInterface[name] = ip
                                if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                                    if !out.activeVPNInterfaces.contains(name) {
                                        out.activeVPNInterfaces.append(name)
                                    }
                                } else if name.hasPrefix("en") && name != defaultWiFiDevice && !ip.hasPrefix("169.254.") {
                                    out.activeEthernetInterface = out.activeEthernetInterface ?? name
                                }
                            }
                        }
                    } else if family == AF_INET6 {
                        var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let bytes = hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                            var ip6 = String(decoding: bytes, as: UTF8.self)
                            if let scopeIdx = ip6.firstIndex(of: "%") {
                                ip6 = String(ip6[..<scopeIdx])
                            }
                            let lower = ip6.lowercased()
                            if !lower.isEmpty
                                && !lower.hasPrefix("fe80:")
                                && !lower.hasPrefix("fc")
                                && !lower.hasPrefix("fd")
                                && lower != "::1" {
                                if out.ipv6ByInterface[name] == nil {
                                    out.ipv6ByInterface[name] = ip6
                                }
                                if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") {
                                    if !out.activeVPNInterfaces.contains(name) {
                                        out.activeVPNInterfaces.append(name)
                                    }
                                } else if name.hasPrefix("en") && name != defaultWiFiDevice {
                                    out.activeEthernetInterface = out.activeEthernetInterface ?? name
                                }
                            }
                        }
                    }
                }
                cursor = ifa.ifa_next
            }
        }

        // 2. SCDynamicStore global IPv4 + IPv6 fallback, DNS, and primary service name
        if let store = SCDynamicStoreCreate(nil, "computer.netpilot.heartbeat" as CFString, nil, nil) {
            var primaryServiceID: String?
            let globalIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
            let globalIPv6 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any]

            if let globalIPv4 {
                if let iface = globalIPv4["PrimaryInterface"] as? String, !iface.isEmpty, !iface.hasPrefix("utun") {
                    out.primaryInterface = iface
                }
                if let router = globalIPv4["Router"] as? String, !router.isEmpty {
                    out.router = router
                }
                primaryServiceID = globalIPv4["PrimaryService"] as? String
            }

            if let globalIPv6 {
                if out.ipv4ByInterface[out.primaryInterface] == nil,
                   let iface6 = globalIPv6["PrimaryInterface"] as? String, !iface6.isEmpty, !iface6.hasPrefix("utun") {
                    out.primaryInterface = iface6
                }
                if out.router == nil, let router6 = globalIPv6["Router"] as? String, !router6.isEmpty {
                    out.router = router6
                }
                if primaryServiceID == nil {
                    primaryServiceID = globalIPv6["PrimaryService"] as? String
                }
            }

            if let svcID = primaryServiceID {
                if let setupSvc = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(svcID)" as CFString) as? [String: Any],
                   let userDefined = setupSvc["UserDefinedName"] as? String, !userDefined.isEmpty {
                    out.serviceName = userDefined
                }
                if let setupDNS = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(svcID)/DNS" as CFString) as? [String: Any],
                   let manualServers = setupDNS["ServerAddresses"] as? [String] {
                    out.customDNS = manualServers
                }
                // If PrimaryInterface was a VPN utun, inspect PrimaryService's underlying hardware interface
                if out.ipv4ByInterface[out.primaryInterface] == nil && out.ipv6ByInterface[out.primaryInterface] == nil {
                    if let stateIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svcID)/IPv4" as CFString) as? [String: Any],
                       let hwIface = stateIPv4["InterfaceName"] as? String, !hwIface.isEmpty {
                        out.primaryInterface = hwIface
                        if out.router == nil, let r = stateIPv4["Router"] as? String {
                            out.router = r
                        }
                    } else if let stateIPv6 = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svcID)/IPv6" as CFString) as? [String: Any],
                              let hwIface = stateIPv6["InterfaceName"] as? String, !hwIface.isEmpty {
                        out.primaryInterface = hwIface
                        if out.router == nil, let r = stateIPv6["Router"] as? String {
                            out.router = r
                        }
                    }
                }
            }

            if let globalDNS = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] {
                if let servers = globalDNS["ServerAddresses"] as? [String] {
                    out.dnsServers = Array(servers.prefix(4))
                }
                if let domains = globalDNS["SearchDomains"] as? [String] {
                    out.searchDomains = domains
                }
            }
        }

        // Fallback to active Ethernet if primary interface has neither IPv4 nor global IPv6
        if out.ipv4ByInterface[out.primaryInterface] == nil,
           out.ipv6ByInterface[out.primaryInterface] == nil,
           let eth = out.activeEthernetInterface {
            out.primaryInterface = eth
            if out.serviceName == "Wi-Fi" {
                out.serviceName = "Ethernet"
            }
        }

        // 3. In-process CFNetwork proxy + WPAD check (zero network I/O unless enabled)
        if let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            let httpOn = (raw[kCFNetworkProxiesHTTPEnable as String] as? Int) == 1
            let httpsOn = (raw[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1
            let socksOn = (raw[kCFNetworkProxiesSOCKSEnable as String] as? Int) == 1
            let pacOn = (raw[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int) == 1
            let wpadOn = (raw[kCFNetworkProxiesProxyAutoDiscoveryEnable as String] as? Int) == 1
            out.proxySuspected = httpOn || httpsOn || socksOn || pacOn || wpadOn
        }

        return out
    }

    // MARK: - Uncached System DNS Latency via mDNSResponder (`kDNSServiceFlagsForceMulticast == 0`, `kDNSServiceFlagsSuppressUnusable` + cache-bypassing `kDNSServiceFlagsReturnIntermediates` / unique NX/SOA or `DNSServiceQueryRecord`)

    private final class DNSSDCallbackState: @unchecked Sendable {
        var answered = false
        var allowNegativeReply = false
        var errorCode: DNSServiceErrorType = 0
    }

    /// Queries macOS `mDNSResponder` directly with `kDNSServiceFlagsSuppressUnusable` on a unique cache-busting label
    /// (`np-<nonce>.cloudflare.com` or `host` fallback) within one shared `timeoutSeconds` budget.
    static func measureSystemDNSLatency(host: String, timeoutSeconds: Double) async -> Double? {
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds

        if host == "apple.com" {
            let nonce = UInt32.random(in: 100_000...999_999_999)
            let uncachedName = "np-\(nonce).cloudflare.com"
            let rem = deadline - CFAbsoluteTimeGetCurrent()
            if rem > 0.15,
               let ms = await queryUncachedViaDNSSD(
                   name: uncachedName,
                   recordType: UInt16(kDNSServiceType_A),
                   allowNegativeReply: true,
                   timeoutSeconds: min(0.8, rem)
               ) {
                return ms
            }
        }
        // Fallback / explicit host lookup: require positive answer (A or AAAA for NAT64/IPv6-only).
        let remA = deadline - CFAbsoluteTimeGetCurrent()
        guard remA > 0.15 else { return nil }
        if let msA = await queryUncachedViaDNSSD(
            name: host,
            recordType: UInt16(kDNSServiceType_A),
            allowNegativeReply: false,
            timeoutSeconds: min(1.2, remA)
        ) {
            return msA
        }

        let remAAAA = deadline - CFAbsoluteTimeGetCurrent()
        if remAAAA > 0.15,
           let msAAAA = await queryUncachedViaDNSSD(
               name: host,
               recordType: UInt16(kDNSServiceType_AAAA),
               allowNegativeReply: false,
               timeoutSeconds: min(1.2, remAAAA)
           ) {
            return msAAAA
        }

        let remFallback = deadline - CFAbsoluteTimeGetCurrent()
        guard remFallback > 0.05 else { return nil }
        return await withDeadline(remFallback) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Double, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    var hints = addrinfo()
                    hints.ai_family = AF_UNSPEC
                    hints.ai_socktype = SOCK_STREAM
                    var res: UnsafeMutablePointer<addrinfo>?
                    let rc = getaddrinfo(host, nil, &hints, &res)
                    if let res { freeaddrinfo(res) }
                    if rc == 0 {
                        cont.resume(returning: max(0.1, (CFAbsoluteTimeGetCurrent() - t0) * 1000.0))
                    } else {
                        cont.resume(throwing: NSError(domain: "NetPilotGetAddrInfo", code: Int(rc)))
                    }
                }
            }
        }
    }

    private static func queryUncachedViaDNSSD(
        name: String,
        recordType: UInt16,
        allowNegativeReply: Bool,
        timeoutSeconds: Double
    ) async -> Double? {
        await withDeadline(timeoutSeconds) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Double, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    let state = DNSSDCallbackState()
                    state.allowNegativeReply = allowNegativeReply
                    let statePtr = Unmanaged.passRetained(state).toOpaque()
                    defer { Unmanaged<DNSSDCallbackState>.fromOpaque(statePtr).release() }

                    var sdRef: DNSServiceRef?
                    let callback: DNSServiceQueryRecordReply = { _, _, _, errorCode, _, _, _, rdlen, _, _, context in
                        guard let context else { return }
                        let st = Unmanaged<DNSSDCallbackState>.fromOpaque(context).takeUnretainedValue()
                        st.errorCode = errorCode
                        if errorCode == kDNSServiceErr_NoError {
                            if rdlen > 0 || st.allowNegativeReply {
                                st.answered = true
                            } else {
                                st.errorCode = DNSServiceErrorType(kDNSServiceErr_NoSuchRecord)
                            }
                        } else if st.allowNegativeReply && (errorCode == kDNSServiceErr_NoSuchRecord || errorCode == kDNSServiceErr_NoSuchName) {
                            st.answered = true
                        }
                    }

                    let flags: DNSServiceFlags = allowNegativeReply
                        ? DNSServiceFlags(kDNSServiceFlagsSuppressUnusable | kDNSServiceFlagsReturnIntermediates)
                        : DNSServiceFlags(kDNSServiceFlagsSuppressUnusable)
                    let createErr = DNSServiceQueryRecord(
                        &sdRef,
                        flags,
                        0,
                        name,
                        recordType,
                        UInt16(kDNSServiceClass_IN),
                        callback,
                        statePtr
                    )
                    guard createErr == kDNSServiceErr_NoError, let activeRef = sdRef else {
                        cont.resume(throwing: NSError(domain: "NetPilotDNSSD", code: Int(createErr)))
                        return
                    }
                    defer { DNSServiceRefDeallocate(activeRef) }

                    let fd = DNSServiceRefSockFD(activeRef)
                    guard fd >= 0 else {
                        cont.resume(throwing: NSError(domain: "NetPilotDNSSD", code: -1))
                        return
                    }

                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds
                    while !state.answered {
                        let remainingMs = Int32(max(1, (deadline - CFAbsoluteTimeGetCurrent()) * 1000.0))
                        if remainingMs <= 1 && CFAbsoluteTimeGetCurrent() >= deadline {
                            break
                        }
                        let ready = Darwin.poll(&pfd, 1, remainingMs)
                        if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                            let procErr = DNSServiceProcessResult(activeRef)
                            if procErr != kDNSServiceErr_NoError {
                                break
                            }
                            if state.errorCode != kDNSServiceErr_NoError && (!state.allowNegativeReply || state.errorCode != kDNSServiceErr_NoSuchRecord) {
                                break
                            }
                        } else if ready == 0 {
                            break
                        } else if errno != EINTR {
                            break
                        }
                    }

                    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    if state.answered {
                        cont.resume(returning: ms)
                    } else {
                        cont.resume(throwing: NSError(domain: "NetPilotDNSSD", code: Int(state.errorCode == 0 ? -2 : state.errorCode)))
                    }
                }
            }
        }
    }
}
