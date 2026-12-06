import Foundation
import NetPilotCore
import NetPilotMCPCore

@main
struct NetPilotMCPApp {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("-h") || args.contains("--help") {
            writeStderr("""
            netpilot-mcp \(NetPilotCore.version()) — Bounded stdio MCP Server
            Usage: netpilot-mcp [--max-privilege <none|admin_conditional|root>] [--redact|--unredacted] [--allow-wifi-scan]
            """)
            return
        }
        if args.contains("--version") {
            writeStderr("netpilot-mcp \(NetPilotCore.version())\n")
            return
        }

        var maxPrivilege: PrivilegeLevel = .none
        var redactOutput = true
        var allowWiFiScan = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--max-privilege":
                guard i + 1 < args.count, let parsed = PrivilegeLevel(rawValue: args[i + 1]) else {
                    writeStderr("Error: --max-privilege requires one of: none, admin_conditional, root\n")
                    Foundation.exit(1)
                }
                maxPrivilege = parsed
                i += 2
            case "--redact":
                redactOutput = true
                i += 1
            case "--unredacted":
                redactOutput = false
                i += 1
            case "--allow-wifi-scan":
                allowWiFiScan = true
                i += 1
            default:
                writeStderr("Error: Unknown flag '\(args[i])'\n")
                Foundation.exit(1)
            }
        }

        let policy = MCPServerPolicy(
            maxPrivilege: maxPrivilege,
            redactOutput: redactOutput,
            allowWiFiScan: allowWiFiScan
        )
        let router = MCPServerRouter(policy: policy)

        // Retain signal sources for process lifetime so SIGINT/SIGTERM flush NetPilotLogger cleanly
        let sigQueue = DispatchQueue(label: "netpilot.mcp.signals")
        var signalSources: [DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: sigQueue)
            src.setEventHandler {
                Task {
                    await NetPilotLogger.shared.flush()
                    Foundation.exit(0)
                }
            }
            src.resume()
            signalSources.append(src)
        }
        defer { signalSources.forEach { $0.cancel() } }

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if let response = await router.handleLine(trimmed),
               let outData = (response + "\n").data(using: .utf8) {
                FileHandle.standardOutput.write(outData)
                fflush(stdout)
            }
        }

        await NetPilotLogger.shared.flush()
    }

    private static func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}
