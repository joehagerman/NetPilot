import Foundation
import NetPilotCore

@main
struct NetPilotCLIApp {
    static func main() async {
        let args = CommandLine.arguments.dropFirst().map { $0.lowercased() }
        
        if args.contains("-h") || args.contains("--help") || args.contains("help") {
            printUsage()
            return
        }
        
        if args.contains("--json") {
            let snap = await HealthEngine.check()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            if let data = try? encoder.encode(snap), let json = String(data: data, encoding: .utf8) {
                print(json)
            }
            return
        }
        
        let command = args.first ?? "status"
        switch command {
        case "status", "dashboard", "examine":
            await printStatus()
        case "scan", "roam", "auto":
            await runAutoRoam(connect: args.contains("--connect") || args.contains("-c"))
        case "optimize", "fix":
            await runOptimize()
        case "profile", "history":
            await printProfile()
        default:
            await printStatus()
        }
    }
    
    static func printUsage() {
        print("""
        \u{001B}[1;36mNetPilot 3.0 — High-Speed Apple Silicon Network Diagnostics\u{001B}[0m
        Built for Apple Silicon Neural Engine & CoreWLAN
        
        \u{001B}[1mUSAGE:\u{001B}[0m
          netpilot [command] [options]
        
        \u{001B}[1mCOMMANDS:\u{001B}[0m
          status, dashboard  Instant connection health & metrics (default)
          scan, roam, auto   Scan environment & let AFM rank & select best network
          optimize, fix      Interactive 1-click optimization powered by AFM
          profile, history   Display native macOS connection timestamps and AP counts
        
        \u{001B}[1mOPTIONS:\u{001B}[0m
          --connect, -c      Auto-connect to the AFM-selected network (used with 'scan')
          --json             Output full telemetry snapshot as JSON
          -h, --help         Show this help screen
        """)
    }
    
    static func printStatus() async {
        print("\u{001B}[1;34m[NetPilot] Checking connection...\u{001B}[0m")
        let snap = await HealthEngine.check()
        
        // Header
        print("\n\u{001B}[1;35m══════════════════════════════════════════════════════════════\u{001B}[0m")
        let gradeColor = snap.grade == .good ? "\u{001B}[1;32m" : (snap.grade == .fair ? "\u{001B}[1;33m" : "\u{001B}[1;31m")
        print("  \(gradeColor)● \(snap.grade.label.uppercased())\u{001B}[0m")
        print("  \(snap.headline)")
        print("\u{001B}[1;35m══════════════════════════════════════════════════════════════\u{001B}[0m\n")
        
        // Metrics Summary
        print("\u{001B}[1mConnection Details:\u{001B}[0m")
        print("  • Network:      \(snap.wifi?.displayName ?? "Wired") (\(snap.wifi?.band ?? ""), Ch \(snap.wifi?.channel ?? 0))")
        print("  • Signal RSSI:  \(snap.wifi?.rssi ?? 0) dBm  | Negotiated: \(Int(snap.wifi?.txRateMbps ?? 0)) Mbps")
        print("  • Local IP:     \(snap.ip ?? "None")  | Gateway: \(snap.router ?? "None")")
        print("  • Latency RTT:  \(snap.latencyMs.map { String(format: "%.1f ms", $0) } ?? "Timeout")  (Jitter: ±\(snap.jitterMs.map { String(format: "%.1f ms", $0) } ?? "0 ms"))")
        print("  • Packet Loss:  \(snap.lossPct.map { String(format: "%.0f%%", $0) } ?? "Unknown")")
        print("  • DNS System:   \(snap.dnsSystemMs.map { String(format: "%.0f ms", $0) } ?? "Timeout") (\(snap.dnsServers.joined(separator: ", ")))")
        
        if let prof = snap.profile {
            let df = DateFormatter()
            df.dateStyle = .medium
            df.timeStyle = .short
            print("\n\u{001B}[1mNetwork History (Native macOS Profile):\u{001B}[0m")
            print("  • First Joined: \(prof.firstJoined.map { df.string(from: $0) } ?? "Unknown")")
            print("  • Last Active:  \(prof.lastJoined.map { df.string(from: $0) } ?? "Unknown")")
            print("  • Roaming APs:  \(prof.knownAccessPoints) known access points")
        }
        
        // AFM Neural Engine Evaluation
        print("\n\u{001B}[1;36mAFM Neural Engine Assessment:\u{001B}[0m")
        let assessment = await AFMAdvisor.assess(snap)
        print("  \(assessment.verdict)\n")
    }
    
    static func runOptimize() async {
        let snap = await HealthEngine.check()
        let assessment = await AFMAdvisor.assess(snap)
        
        print("\n\u{001B}[1;36m== Available Optimizations (Authored by AFM) ==\u{001B}[0m")
        if assessment.fixes.isEmpty {
            print("  ✓ No optimizations needed. Your connection is performing optimally.")
            return
        }
        
        for (i, rf) in assessment.fixes.enumerated() {
            print("  [\(i + 1)] \(rf.fix.title)")
            print("      Why: \(rf.why)")
            print("      Command: $ \(rf.fix.command)\n")
        }
        
        print("Enter number to execute [1-\(assessment.fixes.count)] or press Enter to skip: ", terminator: "")
        fflush(stdout)
        if let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines),
           let idx = Int(line), idx >= 1, idx <= assessment.fixes.count {
            let chosen = assessment.fixes[idx - 1].fix
            print("\n\u{001B}[1;34m▶ Executing '\(chosen.title)'...\u{001B}[0m")
            let res = await CommandExecutor.run(chosen)
            if res.succeeded {
                print("\u{001B}[1;32m✓ Succeeded (\(String(format: "%.0f", res.durationMs)) ms)\u{001B}[0m")
                let postSnap = await HealthEngine.check()
                let impact = await AFMAdvisor.impact(of: chosen, before: snap, after: postSnap)
                print("\u{001B}[1;35mMeasured Impact:\u{001B}[0m \(impact)\n")
            } else {
                print("\u{001B}[1;31m✗ Execution error: \(res.output)\u{001B}[0m")
            }
        }
    }
    
    static func printProfile() async {
        let snap = await HealthEngine.check()
        guard let p = snap.profile else {
            print("No profile history found for currently associated network.")
            return
        }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        print("Profile for: \(p.ssid)")
        print("  First Connected: \(p.firstJoined.map { df.string(from: $0) } ?? "Unknown")")
        print("  Last Active:     \(p.lastJoined.map { df.string(from: $0) } ?? "Unknown")")
        print("  Known BSSID APs: \(p.knownAccessPoints)")
        print("  Matched via:     \(p.matchedBy)")
    }

    static func runAutoRoam(connect: Bool) async {
        print("\u{001B}[1;34m[NetPilot] Scanning environment for available Wi-Fi networks...\u{001B}[0m")
        let snap = await HealthEngine.check()
        let candidates = AutoNetworkAdvisor.scanNetworks()

        print("\u{001B}[1;36mFound \(candidates.count) networks in range:\u{001B}[0m")
        for (idx, c) in candidates.prefix(8).enumerated() {
            let knownTag = c.isKnownProfile ? "\u{001B}[1;33m[KNOWN PROFILE]\u{001B}[0m" : "\u{001B}[2m[New]\u{001B}[0m"
            let sigColor = c.rssi >= -67 ? "\u{001B}[32m" : (c.rssi >= -75 ? "\u{001B}[33m" : "\u{001B}[31m")
            print("  [\(idx + 1)] \(c.ssid.padding(toLength: 22, withPad: " ", startingAt: 0)) | RSSI: \(sigColor)\(c.rssi) dBm\u{001B}[0m | Band: \(c.band) | \(c.securityType) \(knownTag)")
        }

        print("\n\u{001B}[1;35m[Apple Foundation Model] Reasoning over optimal connection target on Neural Engine...\u{001B}[0m")
        let plan = await AutoNetworkAdvisor.decideLogicalOrder(current: snap, candidates: candidates)

        print("\n\u{001B}[1;32mAFM Recommended Action: \(plan.action.uppercased())\u{001B}[0m")
        if let target = plan.targetSSID {
            print("\u{001B}[1mTarget Network:\u{001B}[0m \u{001B}[1;36m\(target)\u{001B}[0m")
        }
        print("\u{001B}[1mPrioritized Order:\u{001B}[0m \(plan.prioritizedSSIDs.joined(separator: "  →  "))")
        print("\u{001B}[1mAFM Rationale:\u{001B}[0m \(plan.explanation)")

        if let target = plan.targetSSID, plan.action == "connect" {
            if connect {
                print("\n\u{001B}[1;34m▶ Auto-connecting to '\(target)'...\u{001B}[0m")
                let res = await AutoNetworkAdvisor.executeConnect(to: target, interface: snap.interface)
                if res.succeeded {
                    print("\u{001B}[1;32m✓ Successfully connected to '\(target)'\u{001B}[0m")
                } else {
                    print("\u{001B}[1;31m✗ Connection error: \(res.output)\u{001B}[0m")
                }
            } else {
                print("\n\u{001B}[33mRun with --connect to automatically switch to '\(target)'\u{001B}[0m")
            }
        }
    }
}
