import Foundation
import NetPilotCore

private struct CLIStatusPayload: Codable {
    let runID: String
    let isHealthyFastPath: Bool
    let totalMs: Double
    let snapshot: HealthSnapshot
    let signals: [String]
    let evidence: ParsedEvidence
    let assessment: Assessment
}

@main
struct NetPilotCLIApp {
    static func main() async {
        let exitCode = await runMain(rawArgs: Array(CommandLine.arguments.dropFirst()))
        await NetPilotLogger.shared.flush()
        if exitCode != 0 {
            Foundation.exit(exitCode)
        }
    }

    private static func runMain(rawArgs: [String]) async -> Int32 {
        let jsonMode = rawArgs.contains { $0.lowercased() == "--json" }
        let connectFlag = rawArgs.contains {
            let l = $0.lowercased()
            return l == "--connect" || l == "-c"
        }

        if rawArgs.contains(where: { ["-h", "--help", "help"].contains($0.lowercased()) }) {
            printUsage()
            return 0
        }

        // Strip option flags to extract positional tokens preserving original casing for questions/SSIDs
        let positionals = rawArgs.filter { token in
            let l = token.lowercased()
            return l != "--json" && l != "--connect" && l != "-c"
        }

        let subcommand = (positionals.first ?? "status").lowercased()
        let rest = Array(positionals.dropFirst())

        switch subcommand {
        case "status", "dashboard", "examine":
            await printStatus(jsonMode: jsonMode)
            return 0

        case "scan", "roam", "auto":
            return await runAutoRoam(connect: connectFlag, jsonMode: jsonMode)

        case "optimize", "fix":
            return await runOptimize(explicitFixID: rest.first, explicitOptionID: rest.dropFirst().first, jsonMode: jsonMode)

        case "revert":
            guard let fixID = rest.first, !fixID.isEmpty else {
                writeStderr("Error: 'revert' requires a <fix_id> (e.g., netpilot revert dns_set_resolver).\n")
                return 1
            }
            return await runRevert(fixID: fixID, jsonMode: jsonMode)

        case "ask":
            let question = rest.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else {
                writeStderr("Error: 'ask' requires a question (e.g., netpilot ask \"Why is DNS slow?\").\n")
                return 1
            }
            await runAsk(question: question, jsonMode: jsonMode)
            return 0

        case "profile", "history":
            await printProfile(jsonMode: jsonMode)
            return 0

        default:
            writeStderr("Error: Unknown command '\(positionals.first ?? subcommand)'. Run 'netpilot --help' for usage.\n")
            return 1
        }
    }

    private static func writeStderr(_ message: String) {
        if let data = message.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    private static func makeISOEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func printJSON<T: Encodable>(_ value: T) {
        let encoder = makeISOEncoder()
        if let data = try? encoder.encode(value), let json = String(data: data, encoding: .utf8) {
            print(json)
        }
    }

    static func printUsage() {
        print("""
        \u{001B}[1;36mNetPilot \(NetPilotCore.version()) — Deterministic-First Apple Silicon Network Diagnostics\u{001B}[0m
        Built for Apple Silicon Neural Engine, CoreWLAN & Wired Ethernet

        \u{001B}[1mUSAGE:\u{001B}[0m
          netpilot [command] [arguments] [options]

        \u{001B}[1mCOMMANDS:\u{001B}[0m
          status, dashboard         Instant connection health & metrics (default)
          scan, roam, auto          Scan nearby Wi-Fi & rank deterministically
          optimize, fix [id] [opt]  Interactive optimization with substituted preview & rollback
          revert <fix_id>           Restore pre-fix baseline state from RevertStateStore
          ask "<question>"          Ask Apple Foundation Model about live network telemetry
          profile, history          Display native macOS Wi-Fi connection timestamps & AP count

        \u{001B}[1mOPTIONS:\u{001B}[0m
          --connect, -c             Auto-connect to top-ranked Wi-Fi network (used with 'scan')
          --json                    Encode subcommand output as ISO-8601 JSON
          -h, --help                Show this help screen
        """)
    }

    static func printStatus(jsonMode: Bool) async {
        if !jsonMode {
            print("\u{001B}[1;34m[NetPilot] Checking connection...\u{001B}[0m")
        }
        let eval = await DiagnosticPipeline.shared.evaluate(trigger: "cli_status")
        if jsonMode {
            let payload = CLIStatusPayload(
                runID: eval.runID,
                isHealthyFastPath: eval.isHealthyFastPath,
                totalMs: eval.totalMs,
                snapshot: eval.snapshot,
                signals: eval.signals.map(\.rawValue).sorted(),
                evidence: eval.evidence,
                assessment: eval.assessment
            )
            printJSON(payload)
            return
        }

        let snap = eval.snapshot
        print("\n\u{001B}[1;35m══════════════════════════════════════════════════════════════\u{001B}[0m")
        let gradeColor = snap.grade == .good ? "\u{001B}[1;32m" : (snap.grade == .fair ? "\u{001B}[1;33m" : "\u{001B}[1;31m")
        print("  \(gradeColor)● \(snap.grade.label.uppercased())\u{001B}[0m  [\(snap.transport.rawValue)]")
        print("  \(snap.headline)")
        print("\u{001B}[1;35m══════════════════════════════════════════════════════════════\u{001B}[0m\n")

        print("\u{001B}[1mConnection Details:\u{001B}[0m")
        let isWired = (snap.activeTarget?.physicalTransport == .ethernet) || (!snap.transport.usesWiFi && snap.transport != .offline)
        if isWired {
            let eth = snap.ethernetMetrics
            let speedText = eth?.formattedSpeedAndDuplex ?? "Active"
            let errDelta = eth?.totalErrorDelta ?? 0
            print("  • Ethernet:     \(snap.serviceName) (\(snap.interface))")
            print("  • Link Media:   \(speedText)  | Frame Error Delta: +\(errDelta)")
        } else {
            let bandText = (snap.wifi?.band.isEmpty == false) ? snap.wifi!.band : "Unknown"
            print("  • Wi-Fi:        \(snap.wifi?.displayName ?? snap.serviceName) (\(bandText), Ch \(snap.wifi?.channel ?? 0)) [\(snap.interface)]")
            print("  • Signal RSSI:  \(snap.wifi?.rssi ?? 0) dBm  | Negotiated PHY: \(Int(snap.wifi?.txRateMbps ?? 0)) Mbps")
        }
        print("  • Local IP:     \(snap.ip ?? snap.ipv6 ?? "None")  | Gateway: \(snap.router ?? "None")")
        print("  • Latency RTT:  \(snap.latencyMs.map { String(format: "%.1f ms", $0) } ?? "Timeout")  (Jitter: ±\(snap.jitterMs.map { String(format: "%.1f ms", $0) } ?? "0 ms"))")
        print("  • Packet Loss:  \(snap.lossPct.map { String(format: "%.0f%%", $0) } ?? "Unknown")")
        print("  • DNS System:   \(snap.dnsSystemMs.map { String(format: "%.0f ms", $0) } ?? "Timeout") (\(snap.dnsServers.joined(separator: ", ")))")

        if let prof = snap.profile {
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened)
            print("\n\u{001B}[1mNetwork History (Native macOS Profile):\u{001B}[0m")
            print("  • First Joined: \(prof.firstJoined.map { $0.formatted(style) } ?? "Unknown")")
            print("  • Last Active:  \(prof.lastJoined.map { $0.formatted(style) } ?? "Unknown")")
            print("  • Roaming APs:  \(prof.knownAccessPoints) known access points")
        }

        let headerTitle = eval.isHealthyFastPath ? "Healthy Fast-Path:" : "Diagnostic Assessment (\(eval.assessment.source.rawValue)):"
        print("\n\u{001B}[1;36m\(headerTitle)\u{001B}[0m")
        print("  \(eval.assessment.verdict)")
        for pt in eval.assessment.evidencePoints {
            print("    • \(pt)")
        }
        print("")
    }

    static func runOptimize(explicitFixID: String?, explicitOptionID: String?, jsonMode: Bool) async -> Int32 {
        let eval = await DiagnosticPipeline.shared.evaluate(trigger: "cli_optimize")
        let snap = eval.snapshot
        let assessment = eval.assessment

        if let explicitFixID {
            guard let chosenFix = OptimizationCatalog.shared.fix(withID: explicitFixID) else {
                writeStderr("Error: Unknown fix ID '\(explicitFixID)'.\n")
                return 1
            }
            var chosenOptID = explicitOptionID ?? chosenFix.defaultOptionId ?? chosenFix.options?.first?.id
            if explicitOptionID == nil, !jsonMode, let opts = chosenFix.options, opts.count > 1 {
                chosenOptID = promptOptionSelection(fix: chosenFix, defaultOptionID: chosenOptID)
            }
            return await executeAndVerifyCLI(fix: chosenFix, optionID: chosenOptID, snap: snap, jsonMode: jsonMode)
        }

        if jsonMode {
            printJSON(assessment)
            return 0
        }

        print("\n\u{001B}[1;36m== Available Optimizations ==\u{001B}[0m")
        if assessment.fixes.isEmpty {
            print("  ✓ No optimizations needed. Your connection is performing optimally.")
            return 0
        }

        for (i, rf) in assessment.fixes.enumerated() {
            let preview = CommandExecutor.previewSubstitutedCommand(
                rf.fix,
                optionID: rf.recommendedOptionID,
                targetService: snap.serviceName,
                targetInterface: snap.targetInterface
            )
            print("  [\(i + 1)] \(rf.fix.title) [\(rf.fix.id)] (\(rf.fix.privilegeTier.badgeLabel))")
            print("      Why: \(rf.why)")
            if let opts = rf.fix.options, !opts.isEmpty {
                let labels = opts.map { "\($0.id)\($0.id == rf.recommendedOptionID ? "*" : "")" }.joined(separator: ", ")
                print("      Options: \(labels)")
            }
            print("      Command: $ \(preview)\n")
        }

        print("Enter number to execute [1-\(assessment.fixes.count)] or press Enter to skip: ", terminator: "")
        fflush(stdout)
        guard let line = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines),
              let idx = Int(line), idx >= 1, idx <= assessment.fixes.count else {
            return 0
        }

        let rf = assessment.fixes[idx - 1]
        var selectedOptionID = rf.recommendedOptionID
        if let opts = rf.fix.options, opts.count > 1 {
            selectedOptionID = promptOptionSelection(fix: rf.fix, defaultOptionID: selectedOptionID)
        }
        return await executeAndVerifyCLI(fix: rf.fix, optionID: selectedOptionID, snap: snap, jsonMode: false)
    }

    private static func promptOptionSelection(fix: CatalogFix, defaultOptionID: String?) -> String? {
        guard let opts = fix.options, !opts.isEmpty else { return defaultOptionID }
        print("\nSelect option for '\(fix.title)':")
        for (idx, opt) in opts.enumerated() {
            let defMark = (opt.id == defaultOptionID) ? " (default)" : ""
            print("  (\(idx + 1)) \(opt.label) [\(opt.id)]\(defMark)")
        }
        print("Choice [1-\(opts.count)] (Enter for default): ", terminator: "")
        fflush(stdout)
        if let input = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines), !input.isEmpty {
            if let num = Int(input), num >= 1, num <= opts.count {
                return opts[num - 1].id
            }
            if opts.contains(where: { $0.id == input }) {
                return input
            }
        }
        return defaultOptionID ?? opts.first?.id
    }

    private static func executeAndVerifyCLI(fix: CatalogFix, optionID: String?, snap: HealthSnapshot, jsonMode: Bool) async -> Int32 {
        let preview = CommandExecutor.previewSubstitutedCommand(
            fix,
            optionID: optionID,
            targetService: snap.serviceName,
            targetInterface: snap.targetInterface
        )
        if !jsonMode {
            print("\n\u{001B}[1;34m▶ Executing '\(fix.title)'...\u{001B}[0m")
            print("  $ \(preview)")
        }
        let outcome = await DiagnosticPipeline.shared.applyFix(fix, optionID: optionID, snapshot: snap)
        if jsonMode {
            printJSON([
                "fixID": fix.id,
                "succeeded": outcome.commandResult.succeeded ? "true" : "false",
                "verdict": outcome.verification.verdict,
                "summary": outcome.verification.summary,
                "delta": outcome.verification.deltaSummary,
                "reversible": outcome.revertSnapshot != nil ? "true" : "false",
            ])
            return outcome.commandResult.succeeded ? 0 : 1
        }

        guard outcome.commandResult.succeeded else {
            writeStderr("\u{001B}[1;31m✗ Execution error: \(outcome.commandResult.output)\u{001B}[0m\n")
            return 1
        }

        print("\u{001B}[1;32m✓ Succeeded (\(String(format: "%.0f", outcome.commandResult.durationMs)) ms)\u{001B}[0m")
        print("\u{001B}[1;35mMeasured Impact (\(outcome.verification.verdict)):\u{001B}[0m \(outcome.verification.summary)\n")

        if let revSnap = outcome.revertSnapshot {
            let restorePreview = revSnap.restorationCommand() ?? CommandExecutor.previewSubstitutedCommand(fix, optionID: optionID, revert: true, targetService: snap.serviceName, targetInterface: snap.targetInterface)
            let promptMsg = outcome.verification.verdict == "revert"
                ? "⚠ Metrics regressed. Revert to captured baseline now (`\(restorePreview)`)? [Y/n]: "
                : "Revert to captured baseline (`\(restorePreview)`)? [y/N]: "
            print(promptMsg, terminator: "")
            fflush(stdout)
            if let ans = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                let shouldRevert = outcome.verification.verdict == "revert"
                    ? (ans.isEmpty || ans == "y" || ans == "yes")
                    : (ans == "y" || ans == "yes")
                if shouldRevert {
                    return await runRevert(fixID: fix.id, jsonMode: false)
                }
            }
            print("  Tip: You can roll back anytime with: netpilot revert \(fix.id)")
        }
        return 0
    }

    static func runRevert(fixID: String, jsonMode: Bool) async -> Int32 {
        guard let fix = OptimizationCatalog.shared.fix(withID: fixID) else {
            writeStderr("Error: Unknown fix ID '\(fixID)'.\n")
            return 1
        }
        let snap = await HealthEngine.check()
        let saved = await RevertStateStore.shared.snapshot(for: fixID, serviceName: snap.serviceName)
        let fallbackRev = CommandExecutor.previewSubstitutedCommand(
            fix,
            revert: true,
            targetService: snap.serviceName,
            targetInterface: snap.targetInterface
        )
        guard saved != nil || !fallbackRev.isEmpty else {
            writeStderr("Error: No captured baseline or revert command available for '\(fixID)'.\n")
            return 1
        }

        let cmdPreview = saved?.restorationCommand() ?? fallbackRev
        if !jsonMode {
            print("\u{001B}[1;34m↩ Reverting '\(fix.title)' (\(fix.id))...\u{001B}[0m")
            print("  $ \(cmdPreview)")
        }
        let outcome = await DiagnosticPipeline.shared.applyFix(fix, revert: true, snapshot: snap)
        if jsonMode {
            printJSON(outcome.commandResult)
            return outcome.commandResult.succeeded ? 0 : 1
        }
        if outcome.commandResult.succeeded {
            print("\u{001B}[1;32m✓ Reverted '\(fix.title)' (\(outcome.verification.deltaSummary)).\u{001B}[0m")
            return 0
        } else {
            writeStderr("\u{001B}[1;31m✗ Revert failed: \(outcome.commandResult.output)\u{001B}[0m\n")
            return 1
        }
    }

    static func runAsk(question: String, jsonMode: Bool) async {
        let eval = await DiagnosticPipeline.shared.evaluate(trigger: "cli_ask")
        let answer = await AFMAdvisor.ask(
            question,
            context: eval.snapshot,
            sessionEligible: eval.eligibleFixes
        )
        if jsonMode {
            printJSON([
                "question": question,
                "answer": answer,
                "transport": eval.snapshot.transport.rawValue,
                "grade": eval.snapshot.grade.shortLabel,
            ])
        } else {
            print("\n\u{001B}[1;36m[NetPilot AFM]\u{001B}[0m \(answer)\n")
        }
    }

    static func printProfile(jsonMode: Bool) async {
        let snap = await HealthEngine.check()
        if jsonMode {
            printJSON(snap.profile)
            return
        }
        guard let p = snap.profile else {
            print("No profile history found for currently associated network.")
            return
        }
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        print("Profile for: \(p.ssid)")
        print("  First Connected: \(p.firstJoined.map { $0.formatted(style) } ?? "Unknown")")
        print("  Last Active:     \(p.lastJoined.map { $0.formatted(style) } ?? "Unknown")")
        print("  Known BSSID APs: \(p.knownAccessPoints)")
        print("  Matched via:     \(p.matchedBy)")
    }

    static func runAutoRoam(connect: Bool, jsonMode: Bool) async -> Int32 {
        if !jsonMode {
            print("\u{001B}[1;34m[NetPilot] Scanning environment for available Wi-Fi networks...\u{001B}[0m")
        }
        let snap = await HealthEngine.check()
        guard let plan = await DiagnosticPipeline.shared.scanNearbyNetworks(currentSnapshot: snap) else {
            if jsonMode {
                printJSON(["error": "pipeline_busy"])
            } else {
                writeStderr("Scan skipped (pipeline busy).\n")
            }
            return 1
        }

        if jsonMode && !connect {
            printJSON(plan)
            return 0
        }

        if !jsonMode {
            let maxSSIDWidth = max(22, plan.candidates.prefix(10).map(\.ssid.count).max() ?? 22)
            print("\u{001B}[1;36mFound \(plan.candidates.count) network/band candidates in range:\u{001B}[0m")
            for (idx, c) in plan.candidates.prefix(10).enumerated() {
                let knownTag = c.isKnownProfile ? "\u{001B}[1;33m[KNOWN PROFILE]\u{001B}[0m" : "\u{001B}[2m[New]\u{001B}[0m"
                let sigColor = c.rssi >= -67 ? "\u{001B}[32m" : (c.rssi >= -75 ? "\u{001B}[33m" : "\u{001B}[31m")
                let paddedSSID = c.ssid + String(repeating: " ", count: max(0, maxSSIDWidth - c.ssid.count))
                print("  [\(idx + 1)] \(paddedSSID) | RSSI: \(sigColor)\(c.rssi) dBm\u{001B}[0m | Band: \(c.band) | \(c.securityType) \(knownTag)")
            }

            print("\n\u{001B}[1;32mRecommended Action: \(plan.action.uppercased())\u{001B}[0m")
            if let target = plan.targetSSID {
                print("\u{001B}[1mTarget Network:\u{001B}[0m \u{001B}[1;36m\(target)\u{001B}[0m")
            }
            print("\u{001B}[1mPrioritized Order:\u{001B}[0m \(plan.prioritizedSSIDs.joined(separator: "  →  "))")
            print("\u{001B}[1mRationale:\u{001B}[0m \(plan.explanation)")
        }

        if let target = plan.targetSSID, plan.action == "connect" {
            if connect {
                let wifiIface = AutoNetworkAdvisor.resolveWiFiBSDDevice()
                let targetCandidate = plan.candidates.first(where: { $0.ssid == target })
                if !jsonMode {
                    print("\n\u{001B}[1;34m▶ Auto-connecting '\(wifiIface)' to '\(target)'...\u{001B}[0m")
                }
                let res = await AutoNetworkAdvisor.executeConnect(
                    to: target,
                    interface: wifiIface,
                    trigger: "cli_scan_connect",
                    target: targetCandidate
                )
                if jsonMode {
                    printJSON(res)
                    return res.succeeded ? 0 : 1
                }
                if res.succeeded {
                    print("\u{001B}[1;32m✓ Successfully connected to '\(target)'\u{001B}[0m")
                    return 0
                } else {
                    writeStderr("\u{001B}[1;31m✗ Connection error: \(res.output)\u{001B}[0m\n")
                    return 1
                }
            } else if !jsonMode {
                print("\n\u{001B}[33mRun with --connect to automatically switch to '\(target)'\u{001B}[0m")
            }
        } else if jsonMode {
            printJSON(plan)
        }
        return 0
    }
}
