import Foundation
import SystemConfiguration
import Network

public enum PhysicalTransport: String, Codable, Sendable, Equatable {
    case ethernet
    case wifi
    case other
}

public struct OrderedNetworkService: Codable, Sendable, Equatable {
    public let serviceID: String
    public let serviceName: String
    public let bsdDevice: String
    public let physicalTransport: PhysicalTransport
    public let isEnabled: Bool

    public init(
        serviceID: String,
        serviceName: String,
        bsdDevice: String,
        physicalTransport: PhysicalTransport,
        isEnabled: Bool
    ) {
        self.serviceID = serviceID
        self.serviceName = serviceName
        self.bsdDevice = bsdDevice
        self.physicalTransport = physicalTransport
        self.isEnabled = isEnabled
    }
}

public struct ActiveNetworkTarget: Codable, Sendable, Equatable {
    public let bsdDevice: String
    public let serviceName: String
    public let serviceID: String
    public let physicalTransport: PhysicalTransport
    public let activeVPNInterface: String?
    public let allOrderedServices: [OrderedNetworkService]

    public init(
        bsdDevice: String,
        serviceName: String,
        serviceID: String = "",
        physicalTransport: PhysicalTransport,
        activeVPNInterface: String? = nil,
        allOrderedServices: [OrderedNetworkService] = []
    ) {
        self.bsdDevice = bsdDevice
        self.serviceName = serviceName
        self.serviceID = serviceID
        self.physicalTransport = physicalTransport
        self.activeVPNInterface = activeVPNInterface
        self.allOrderedServices = allOrderedServices
    }

    /// Validated BSD device name (`^[a-z]+[0-9]+$`).
    public var isValidBSDDevice: Bool {
        bsdDevice.range(of: #"^[a-z]+[0-9]+$"#, options: .regularExpression) != nil
    }
}

/// Native `SystemConfiguration`-based active connection resolver with zero subprocesses.
/// Automatically invalidates its cache when `State:/Network/Global/IPv4` or `IPv6` changes.
public final class NetworkTargetResolver: @unchecked Sendable {
    public static let shared = NetworkTargetResolver()

    private let lock = NSLock()
    private var cachedTarget: ActiveNetworkTarget?
    private var monitorStarted = false
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "netpilot.target.resolver")

    private init() {
        startObserving()
    }

    private func startObserving() {
        lock.lock()
        guard !monitorStarted else { lock.unlock(); return }
        monitorStarted = true
        lock.unlock()

        pathMonitor.pathUpdateHandler = { [weak self] _ in
            self?.invalidate()
        }
        pathMonitor.start(queue: monitorQueue)
    }

    public func invalidate() {
        lock.lock()
        cachedTarget = nil
        lock.unlock()
    }

    public func resolveActiveTarget() -> ActiveNetworkTarget? {
        lock.lock()
        if let cached = cachedTarget {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolved = Self.computeActiveTarget()
        lock.lock()
        cachedTarget = resolved
        lock.unlock()
        return resolved
    }

    private static func isExcludedInterface(name: String, device: String) -> Bool {
        if device.hasPrefix("bridge") || device.hasPrefix("anpi") { return true }
        if name.localizedCaseInsensitiveContains("Thunderbolt Bridge") { return true }
        return false
    }

    private static func isVPNInterface(_ device: String) -> Bool {
        device.hasPrefix("utun") || device.hasPrefix("ppp") || device.hasPrefix("ipsec")
    }

    private static func classifyTransport(interface: SCNetworkInterface) -> PhysicalTransport {
        guard let type = SCNetworkInterfaceGetInterfaceType(interface) as String? else {
            return .other
        }
        if type == (kSCNetworkInterfaceTypeIEEE80211 as String) {
            return .wifi
        }
        if type == (kSCNetworkInterfaceTypeEthernet as String) {
            return .ethernet
        }
        return .other
    }

    private static func computeActiveTarget() -> ActiveNetworkTarget? {
        guard let prefs = SCPreferencesCreate(nil, "computer.netpilot.resolver" as CFString, nil),
              let set = SCNetworkSetCopyCurrent(prefs),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else {
            return nil
        }

        let order = (SCNetworkSetGetServiceOrder(set) as? [String]) ?? []
        let orderRank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })

        var orderedList: [OrderedNetworkService] = []
        for svc in services {
            guard let svcID = SCNetworkServiceGetServiceID(svc) as String?,
                  let name = SCNetworkServiceGetName(svc) as String?,
                  let iface = SCNetworkServiceGetInterface(svc),
                  let bsd = SCNetworkInterfaceGetBSDName(iface) as String? else {
                continue
            }
            guard !isExcludedInterface(name: name, device: bsd) else { continue }
            let transport = classifyTransport(interface: iface)
            let enabled = SCNetworkServiceGetEnabled(svc)
            orderedList.append(OrderedNetworkService(
                serviceID: svcID,
                serviceName: name,
                bsdDevice: bsd,
                physicalTransport: transport,
                isEnabled: enabled
            ))
        }

        orderedList.sort {
            (orderRank[$0.serviceID] ?? Int.max) < (orderRank[$1.serviceID] ?? Int.max)
        }

        guard let store = SCDynamicStoreCreate(nil, "computer.netpilot.resolver" as CFString, nil, nil) else {
            if let first = orderedList.first(where: { $0.isEnabled }) {
                return ActiveNetworkTarget(
                    bsdDevice: first.bsdDevice,
                    serviceName: first.serviceName,
                    serviceID: first.serviceID,
                    physicalTransport: first.physicalTransport,
                    activeVPNInterface: nil,
                    allOrderedServices: orderedList
                )
            }
            return nil
        }

        let globalIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let globalIPv6 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any]

        let primaryIface = (globalIPv4?["PrimaryInterface"] as? String)
            ?? (globalIPv6?["PrimaryInterface"] as? String)
        let primarySvcID = (globalIPv4?["PrimaryService"] as? String)
            ?? (globalIPv6?["PrimaryService"] as? String)

        let vpnIface: String? = primaryIface.flatMap { isVPNInterface($0) ? $0 : nil }

        // 1. Direct physical match via PrimaryService / PrimaryInterface
        if vpnIface == nil, let svcID = primarySvcID,
           let matched = orderedList.first(where: { $0.serviceID == svcID && $0.isEnabled }) {
            return ActiveNetworkTarget(
                bsdDevice: matched.bsdDevice,
                serviceName: matched.serviceName,
                serviceID: matched.serviceID,
                physicalTransport: matched.physicalTransport,
                activeVPNInterface: nil,
                allOrderedServices: orderedList
            )
        }

        // 2. If PrimaryInterface is a VPN (utun*/ppp*/ipsec*) or unmatched, pick highest-priority enabled physical service with a routable IPv4 or IPv6 state
        for svc in orderedList where svc.isEnabled {
            let v4Dict = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svc.serviceID)/IPv4" as CFString) as? [String: Any]
            let v6Dict = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(svc.serviceID)/IPv6" as CFString) as? [String: Any]
            if Self.hasRoutableServiceState(ipv4: v4Dict, ipv6: v6Dict) {
                return ActiveNetworkTarget(
                    bsdDevice: svc.bsdDevice,
                    serviceName: svc.serviceName,
                    serviceID: svc.serviceID,
                    physicalTransport: svc.physicalTransport,
                    activeVPNInterface: vpnIface,
                    allOrderedServices: orderedList
                )
            }
        }

        // 3. Fallback to first enabled physical service
        if let first = orderedList.first(where: { $0.isEnabled }) {
            return ActiveNetworkTarget(
                bsdDevice: first.bsdDevice,
                serviceName: first.serviceName,
                serviceID: first.serviceID,
                physicalTransport: first.physicalTransport,
                activeVPNInterface: vpnIface,
                allOrderedServices: orderedList
            )
        }
        return nil
    }

    /// Validates that a `State:/Network/Service/<id>/IPv4` or `/IPv6` dictionary carries a real router or non-link-local address.
    public static func hasRoutableServiceState(ipv4: [String: Any]?, ipv6: [String: Any]?) -> Bool {
        if let ipv4 {
            if let router = ipv4["Router"] as? String, !router.isEmpty, !router.hasPrefix("169.254.") {
                return true
            }
            if let addrs = ipv4["Addresses"] as? [String],
               addrs.contains(where: { !$0.isEmpty && !$0.hasPrefix("169.254.") && !$0.hasPrefix("127.") }) {
                return true
            }
        }
        if let ipv6 {
            if let router = ipv6["Router"] as? String, !router.isEmpty {
                return true
            }
            if let addrs = ipv6["Addresses"] as? [String],
               addrs.contains(where: { addr in
                   let l = addr.lowercased()
                   return !l.isEmpty && !l.hasPrefix("fe80:") && l != "::1"
               }) {
                return true
            }
        }
        return false
    }
}
