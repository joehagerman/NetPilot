import Foundation
import CoreWLAN

/// Reads history macOS already stores for known Wi-Fi networks
/// (first joined, last joined, access points seen). NetPilot stores nothing itself.
public enum NetworkProfiles {

    private struct Profile {
        let ssid: String
        let added: Date?
        let last: Date?
        let bss: [[String: Any]]
    }

    /// `responds(to:)` guard so a missing private key can never raise NSUndefinedKeyException.
    private static func value(_ o: NSObject, _ key: String) -> Any? {
        o.responds(to: NSSelectorFromString(key)) ? o.value(forKey: key) : nil
    }

    private static func profiles() -> [Profile] {
        guard let conf = CWWiFiClient.shared().interface()?.configuration() else { return [] }
        return conf.networkProfiles.compactMap { item -> Profile? in
            guard let p = item as? NSObject, let ssid = value(p, "ssid") as? String, !ssid.isEmpty else { return nil }
            let bss = (value(p, "bssidList") as? [NSDictionary])?.compactMap { $0 as? [String: Any] } ?? []
            return Profile(ssid: ssid,
                           added: value(p, "addedAt") as? Date,
                           last: value(p, "lastConnected") as? Date,
                           bss: bss)
        }
    }

    public static func lookup(ssid: String?, bssid: String?, routerIP: String?, routerMAC: String?) -> NetworkProfileInfo? {
        let all = profiles()
        guard !all.isEmpty else { return nil }

        func info(_ p: Profile, _ how: String) -> NetworkProfileInfo {
            NetworkProfileInfo(ssid: p.ssid, firstJoined: p.added, lastJoined: latestAssociation(p) ?? p.last,
                               knownAccessPoints: p.bss.count, matchedBy: how)
        }

        if let ssid, let p = all.first(where: { $0.ssid == ssid }) { return info(p, "name") }

        if let bssid = bssid.map(normalizeMAC),
           let p = all.first(where: { $0.bss.contains { normalizeMAC(($0["BSSID"] as? String) ?? "") == bssid } }) {
            return info(p, "access point")
        }

        if let routerIP, let routerMAC {
            let sig = "IPv4.Router=\(routerIP);IPv4.RouterHardwareAddress=\(normalizeMAC(routerMAC))"
            if let p = all.first(where: { $0.bss.contains { (($0["IPv4NetworkSignature"] as? String) ?? "").lowercased() == sig.lowercased() } }) {
                return info(p, "router fingerprint")
            }
        }

        return nil
    }

    /// Key wired/unknown network profile history by `(gatewayMAC, subnetCIDR)` rather than SSID.
    public static func wiredHistoryKey(gatewayMAC: String?, subnetCIDR: String?) -> String? {
        guard let mac = gatewayMAC.map(normalizeMAC), !mac.isEmpty,
              let cidr = subnetCIDR, !cidr.isEmpty else { return nil }
        return "\(mac)|\(cidr)"
    }

    private static func latestAssociation(_ p: Profile) -> Date? {
        p.bss.compactMap { $0["AssociatedAt"] as? Date }.max()
    }

    /// "0:a0:bc:dc:e7:e0" -> "00:a0:bc:dc:e7:e0"
    public static func normalizeMAC(_ mac: String) -> String {
        mac.lowercased().split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
    }
}
