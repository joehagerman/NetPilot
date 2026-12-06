import Foundation
import Darwin

public enum DuplexMode: String, Codable, Sendable, Equatable {
    case full
    case half
    case unknown
}

public struct EthernetLinkMetrics: Codable, Sendable, Equatable {
    public let bsdDevice: String
    public let serviceName: String
    public let isActive: Bool
    public let mediaRaw: String?
    public let linkSpeedMbps: Int?
    public let duplex: DuplexMode
    public let inputPackets: UInt64
    public let outputPackets: UInt64
    public let inputErrors: UInt64
    public let outputErrors: UInt64
    public let collisions: UInt64
    public let inputErrorDelta: UInt64
    public let outputErrorDelta: UInt64
    public let collisionDelta: UInt64

    public init(
        bsdDevice: String,
        serviceName: String,
        isActive: Bool,
        mediaRaw: String? = nil,
        linkSpeedMbps: Int? = nil,
        duplex: DuplexMode = .unknown,
        inputPackets: UInt64 = 0,
        outputPackets: UInt64 = 0,
        inputErrors: UInt64 = 0,
        outputErrors: UInt64 = 0,
        collisions: UInt64 = 0,
        inputErrorDelta: UInt64 = 0,
        outputErrorDelta: UInt64 = 0,
        collisionDelta: UInt64 = 0
    ) {
        self.bsdDevice = bsdDevice
        self.serviceName = serviceName
        self.isActive = isActive
        self.mediaRaw = mediaRaw
        self.linkSpeedMbps = linkSpeedMbps
        self.duplex = duplex
        self.inputPackets = inputPackets
        self.outputPackets = outputPackets
        self.inputErrors = inputErrors
        self.outputErrors = outputErrors
        self.collisions = collisions
        self.inputErrorDelta = inputErrorDelta
        self.outputErrorDelta = outputErrorDelta
        self.collisionDelta = collisionDelta
    }

    public var totalErrorDelta: UInt64 {
        inputErrorDelta + outputErrorDelta + collisionDelta
    }

    public var formattedSpeedAndDuplex: String {
        let speedStr: String
        if let mbps = linkSpeedMbps {
            if mbps >= 1000 && mbps % 1000 == 0 {
                speedStr = "\(mbps / 1000) Gbps"
            } else if mbps == 2500 {
                speedStr = "2.5 Gbps"
            } else if mbps == 5000 {
                speedStr = "5 Gbps"
            } else {
                speedStr = "\(mbps) Mbps"
            }
        } else {
            speedStr = isActive ? "Active" : "Inactive"
        }
        let dupStr: String = switch duplex {
        case .full: "Full Duplex"
        case .half: "Half Duplex"
        case .unknown: ""
        }
        return dupStr.isEmpty ? speedStr : "\(speedStr) · \(dupStr)"
    }
}

public enum EthernetMetricsParser {

    public struct LinkCounters: Sendable, Equatable {
        public let inputPackets: UInt64
        public let outputPackets: UInt64
        public let inputErrors: UInt64
        public let outputErrors: UInt64
        public let collisions: UInt64
    }

    public static func collect(
        bsdDevice: String,
        serviceName: String,
        previous: EthernetLinkMetrics? = nil
    ) async -> EthernetLinkMetrics {
        let counters = readNativeLinkCounters(bsdDevice: bsdDevice)
        let ifOut = await Shell.run("/sbin/ifconfig", [bsdDevice], timeout: 1.5).output
        let parsed = parseIfconfigMedia(ifOut)

        let prevSameDevice = (previous?.bsdDevice == bsdDevice) ? previous : nil
        let inErrDelta = clampDelta(current: counters.inputErrors, previous: prevSameDevice?.inputErrors)
        let outErrDelta = clampDelta(current: counters.outputErrors, previous: prevSameDevice?.outputErrors)
        let colDelta = clampDelta(current: counters.collisions, previous: prevSameDevice?.collisions)

        return EthernetLinkMetrics(
            bsdDevice: bsdDevice,
            serviceName: serviceName,
            isActive: parsed.isActive,
            mediaRaw: parsed.mediaRaw,
            linkSpeedMbps: parsed.linkSpeedMbps,
            duplex: parsed.duplex,
            inputPackets: counters.inputPackets,
            outputPackets: counters.outputPackets,
            inputErrors: counters.inputErrors,
            outputErrors: counters.outputErrors,
            collisions: counters.collisions,
            inputErrorDelta: inErrDelta,
            outputErrorDelta: outErrDelta,
            collisionDelta: colDelta
        )
    }

    public static func clampDelta(current: UInt64, previous: UInt64?) -> UInt64 {
        guard let prev = previous, current >= prev else { return 0 }
        return current - prev
    }

    /// Reads `AF_LINK` `if_data` counters natively via POSIX `getifaddrs` (zero `netstat` subprocesses).
    public static func readNativeLinkCounters(bsdDevice: String) -> LinkCounters {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return LinkCounters(inputPackets: 0, outputPackets: 0, inputErrors: 0, outputErrors: 0, collisions: 0)
        }
        defer { freeifaddrs(firstAddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ifa = cursor?.pointee {
            if let sa = ifa.ifa_addr, Int32(sa.pointee.sa_family) == AF_LINK,
               String(cString: ifa.ifa_name) == bsdDevice,
               let rawData = ifa.ifa_data {
                let data = rawData.assumingMemoryBound(to: if_data.self).pointee
                return LinkCounters(
                    inputPackets: UInt64(data.ifi_ipackets),
                    outputPackets: UInt64(data.ifi_opackets),
                    inputErrors: UInt64(data.ifi_ierrors),
                    outputErrors: UInt64(data.ifi_oerrors),
                    collisions: UInt64(data.ifi_collisions)
                )
            }
            cursor = ifa.ifa_next
        }
        return LinkCounters(inputPackets: 0, outputPackets: 0, inputErrors: 0, outputErrors: 0, collisions: 0)
    }

    /// Pure parser for `ifconfig <bsdDevice>` media, link speed, duplex, and active status.
    public static func parseIfconfigMedia(_ output: String) -> (isActive: Bool, mediaRaw: String?, linkSpeedMbps: Int?, duplex: DuplexMode) {
        var isActive = false
        var mediaRaw: String? = nil

        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            if lower.hasPrefix("status:") {
                isActive = lower.contains("active") && !lower.contains("inactive")
            } else if lower.hasPrefix("media:") {
                let afterColon = String(line.dropFirst("media:".count)).trimmingCharacters(in: .whitespaces)
                // Prefer parenthesized active media when `autoselect (1000baseT <full-duplex>)` is present
                if let openParen = afterColon.firstIndex(of: "("),
                   let closeParen = afterColon.lastIndex(of: ")"),
                   openParen < closeParen {
                    mediaRaw = String(afterColon[afterColon.index(after: openParen)..<closeParen]).trimmingCharacters(in: .whitespaces)
                } else {
                    mediaRaw = afterColon
                }
            }
        }

        guard let media = mediaRaw else {
            return (isActive, nil, nil, .unknown)
        }

        let lowerMedia = media.lowercased()
        let duplex: DuplexMode
        if lowerMedia.contains("full-duplex") {
            duplex = .full
        } else if lowerMedia.contains("half-duplex") {
            duplex = .half
        } else {
            duplex = .unknown
        }

        let speedMbps: Int?
        if lowerMedia.contains("10gbase") {
            speedMbps = 10_000
        } else if lowerMedia.contains("5000base") {
            speedMbps = 5_000
        } else if lowerMedia.contains("2500base") {
            speedMbps = 2_500
        } else if lowerMedia.contains("1000base") {
            speedMbps = 1_000
        } else if lowerMedia.contains("100base") {
            speedMbps = 100
        } else if lowerMedia.contains("10base") {
            speedMbps = 10
        } else {
            speedMbps = nil
        }

        return (isActive, mediaRaw, speedMbps, duplex)
    }
}
