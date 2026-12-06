import Foundation
import NetPilotCore

public final class MCPServerRouter: @unchecked Sendable {
    public let guardActor: MCPSessionGuard

    public init(policy: MCPServerPolicy = MCPServerPolicy()) {
        self.guardActor = MCPSessionGuard(policy: policy)
    }

    public func handleLine(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"],
            ])
        }

        let id = req["id"]
        guard let method = req["method"] as? String else {
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id ?? NSNull(),
                "error": ["code": -32600, "message": "Invalid Request"],
            ])
        }

        // Notifications have no id and expect no response
        if id == nil {
            return nil
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let params = req["params"] as? [String: Any] ?? [:]
        defer {
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            var payload: [String: Any] = [
                "method": method
            ]
            if let tool = params["name"] as? String { payload["tool_name"] = tool }
            if let uri = params["uri"] as? String { payload["uri"] = uri }
            NetPilotLogger.shared.logDataEvent(
                category: .lifecycle,
                event: "mcp_rpc",
                durationMs: ms,
                payload: payload
            )
        }

        switch method {
        case "initialize":
            let clientProto = (params["protocolVersion"] as? String) ?? "2025-03-26"
            let supportedProto = clientProto == "2024-11-05" ? "2024-11-05" : "2025-03-26"
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "protocolVersion": supportedProto,
                    "capabilities": [
                        "tools": [:],
                        "resources": [:],
                    ],
                    "serverInfo": [
                        "name": "netpilot-mcp",
                        "version": NetPilotCore.version(),
                    ],
                ],
            ])

        case "ping":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [:],
            ])

        case "tools/list":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": ["tools": Self.toolDefinitions()],
            ])

        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = await dispatchTool(name: name, arguments: args)
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": toolResult,
            ])

        case "resources/list":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": ["resources": Self.resourceDefinitions()],
            ])

        case "resources/read":
            let uri = params["uri"] as? String ?? ""
            let contents = await readResource(uri: uri)
            if let contents {
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "result": ["contents": contents],
                ])
            } else {
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "error": ["code": -32602, "message": "Unknown resource URI: \(uri)"],
                ])
            }

        default:
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "error": ["code": -32601, "message": "Method not found: \(method)"],
            ])
        }
    }

    // MARK: - Tool Dispatch (6 Bounded Tools)

    private func dispatchTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        let redact = guardActor.policy.redactOutput
        switch name {
        case "netpilot_status":
            let snap = await HeartbeatCollector.collectNative()
            DiagnosticPipeline.logSnapshotDataEvent(snap, trigger: "mcp_status")
            let signals = FaultClassifier.classify(snap)
            let payload: [String: Any] = [
                "snapshot": MCPRedactor.snapshotDTO(snap, redact: redact),
                "fault_signals": signals.map(\.rawValue).sorted(),
                "is_healthy": signals.isEmpty,
            ]
            return textResult(payload, isError: false)

        case "netpilot_diagnose":
            let eval = await DiagnosticPipeline.shared.evaluate(
                trigger: "mcp_diagnose",
                runLiveProbes: true,
                enableLocalAFM: false
            )
            let token = await guardActor.mintDiagnosisToken(evaluation: eval)
            let eligiblePayload: [[String: Any]] = eval.eligibleFixes.map { f in
                [
                    "id": f.id,
                    "title": f.title,
                    "category": f.categoryEnum.rawValue,
                    "privilege_tier": f.privilegeTier.rawValue,
                    "default_option_id": f.defaultOptionId ?? NSNull(),
                    "valid_options": (f.options ?? []).map { ["id": $0.id, "label": $0.label] },
                ]
            }
            let payload: [String: Any] = [
                "diagnosis_token": token,
                "ttl_seconds": Int(guardActor.policy.diagnosisTTLSeconds),
                "snapshot": MCPRedactor.snapshotDTO(eval.snapshot, redact: redact),
                "fault_signals": eval.signals.map(\.rawValue).sorted(),
                "evidence": MCPRedactor.evidenceDTO(eval.evidence),
                "eligible_fixes": eligiblePayload,
            ]
            return textResult(payload, isError: false)

        case "netpilot_run_probe":
            guard let probeID = arguments["probe_id"] as? String, !probeID.isEmpty else {
                return errorResult("Missing required argument 'probe_id'.")
            }
            do {
                let probe = try await guardActor.validateProbe(probeID: probeID)
                let target = NetworkTargetResolver.shared.resolveActiveTarget()
                let res = await CommandExecutor.execute(
                    probe,
                    targetService: target?.serviceName,
                    targetInterface: target?.bsdDevice,
                    asProbe: true
                )
                var redactionSnap = HealthSnapshot()
                if redact, let ssid = HealthEngine.readWiFi().link?.ssid {
                    var w = WiFiLink()
                    w.ssid = ssid
                    redactionSnap.wifi = w
                }
                let outText = redact ? MCPRedactor.redactString(res.output, snapshot: redactionSnap) : res.output
                return textResult([
                    "probe_id": probe.id,
                    "succeeded": res.succeeded,
                    "exit_code": res.exitCode,
                    "duration_ms": Int(res.durationMs),
                    "output": outText,
                ], isError: false)
            } catch {
                return errorResult(error.localizedDescription)
            }

        case "netpilot_plan_fix":
            guard let diagToken = arguments["diagnosis_token"] as? String,
                  let fixID = arguments["fix_id"] as? String else {
                return errorResult("Missing required arguments 'diagnosis_token' and 'fix_id'.")
            }
            let optID = arguments["option_id"] as? String
            do {
                let planned = try await guardActor.planFix(
                    diagnosisToken: diagToken,
                    fixID: fixID,
                    optionID: optID
                )
                return textResult([
                    "plan_token": planned.planToken,
                    "ttl_seconds": Int(guardActor.policy.planTTLSeconds),
                    "fix_id": planned.fix.id,
                    "option_id": planned.resolvedOptionID ?? NSNull(),
                    "privilege_tier": planned.privilegeTier.rawValue,
                    "requires_revert_capture": planned.requiresRevertCapture,
                    "command_preview": planned.commandPreview,
                ], isError: false)
            } catch {
                return errorResult(error.localizedDescription)
            }

        case "netpilot_apply_fix":
            guard let planToken = arguments["plan_token"] as? String else {
                return errorResult("Missing required argument 'plan_token'.")
            }
            do {
                let outcome = try await guardActor.applyPlannedFix(planToken: planToken)
                let deltasPayload: [[String: Any]] = outcome.deltas.map { d in
                    ["name": d.name, "formatted": d.formatted, "improved": d.improved ?? NSNull()]
                }
                let outText = redact ? MCPRedactor.redactString(outcome.commandResult.output, snapshot: outcome.afterSnapshot) : outcome.commandResult.output
                return textResult([
                    "succeeded": outcome.commandResult.succeeded,
                    "outcome_kind": outcome.verification.outcomeKind,
                    "verdict": outcome.verification.verdict,
                    "delta_summary": outcome.verification.deltaSummary,
                    "deltas": deltasPayload,
                    "revert_key": outcome.revertSnapshot?.compositeKey ?? NSNull(),
                    "output": outText,
                ], isError: !outcome.commandResult.succeeded)
            } catch {
                return errorResult(error.localizedDescription)
            }

        case "netpilot_revert_fix":
            guard let fixID = arguments["fix_id"] as? String else {
                return errorResult("Missing required argument 'fix_id'.")
            }
            let svc = arguments["service_name"] as? String
            do {
                let outcome = try await guardActor.revertFix(fixID: fixID, serviceName: svc)
                let deltasPayload: [[String: Any]] = outcome.deltas.map { d in
                    ["name": d.name, "formatted": d.formatted, "improved": d.improved ?? NSNull()]
                }
                let outText = redact ? MCPRedactor.redactString(outcome.commandResult.output, snapshot: outcome.afterSnapshot) : outcome.commandResult.output
                return textResult([
                    "succeeded": outcome.commandResult.succeeded,
                    "delta_summary": outcome.verification.deltaSummary,
                    "deltas": deltasPayload,
                    "output": outText,
                ], isError: !outcome.commandResult.succeeded)
            } catch {
                return errorResult(error.localizedDescription)
            }

        default:
            return errorResult("Unknown tool '\(name)'.")
        }
    }

    // MARK: - Resources (3 Read-Only Resources)

    private func readResource(uri: String) async -> [[String: Any]]? {
        let redact = guardActor.policy.redactOutput
        switch uri {
        case "netpilot://catalog/summary":
            let fixes = OptimizationCatalog.shared.loadFixes()
            let items: [[String: Any]] = fixes.map { f in
                [
                    "id": f.id,
                    "title": f.title,
                    "category": f.categoryEnum.rawValue,
                    "kind": f.fixKind.rawValue,
                    "privilege_level": f.privilegeTier.rawValue,
                    "supported_transports": f.catalogSupportedTransports ?? ["wifi", "ethernet"],
                    "revert_capture": f.revertCapture ?? "none",
                    "options": (f.options ?? []).map { ["id": $0.id, "label": $0.label] },
                ]
            }
            let json = encodeJSON(["count": items.count, "entries": items]) ?? "{}"
            return [["uri": uri, "mimeType": "application/json", "text": json]]

        case "netpilot://revert/pending":
            let snaps = await RevertStateStore.shared.allSnapshots()
            let items: [[String: Any]] = snaps.map { s in
                [
                    "fix_id": s.fixID,
                    "service_name": s.serviceName,
                    "interface": s.interfaceName,
                    "captured_at": LogFmt.iso(s.capturedAt),
                ]
            }
            let json = encodeJSON(["count": items.count, "pending": items]) ?? "{}"
            return [["uri": uri, "mimeType": "application/json", "text": json]]

        case "netpilot://logs/recent":
            let recent = Array(NetPilotLogger.shared.history.suffix(100))
            let lines = recent.map { entry -> String in
                let raw = entry.jsonLine
                return redact ? MCPRedactor.redactString(raw) : raw
            }
            return [["uri": uri, "mimeType": "application/x-ndjson", "text": lines.joined(separator: "\n")]]

        default:
            return nil
        }
    }

    // MARK: - Schemas & JSON Helpers

    private func textResult(_ payload: [String: Any], isError: Bool) -> [String: Any] {
        let json = encodeJSON(payload) ?? "{}"
        return [
            "content": [["type": "text", "text": json]],
            "isError": isError,
        ]
    }

    private func errorResult(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true,
        ]
    }

    private func encodeJSON(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "netpilot_status",
                "description": "Fast native macOS network heartbeat (<200ms, 0 probes, 0 AFM calls).",
                "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
            ],
            [
                "name": "netpilot_diagnose",
                "description": "Run deterministic fault classification, targeted probes, and FixEligibilityEngine, returning a 120s diagnosis_token.",
                "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
            ],
            [
                "name": "netpilot_run_probe",
                "description": "Execute a read-only privilege=none diagnostic probe from OptimizationCatalog.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["probe_id": ["type": "string"]],
                    "required": ["probe_id"],
                    "additionalProperties": false,
                ],
            ],
            [
                "name": "netpilot_plan_fix",
                "description": "Validate eligibility, privilege ceiling, and command safety for a fix and mint a single-use 60s plan_token.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "diagnosis_token": ["type": "string"],
                        "fix_id": ["type": "string"],
                        "option_id": ["type": "string"],
                    ],
                    "required": ["diagnosis_token", "fix_id"],
                    "additionalProperties": false,
                ],
            ],
            [
                "name": "netpilot_apply_fix",
                "description": "Atomically consume a plan_token, verify no transport drift, capture RevertStateStore baseline, and execute the fix.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["plan_token": ["type": "string"]],
                    "required": ["plan_token"],
                    "additionalProperties": false,
                ],
            ],
            [
                "name": "netpilot_revert_fix",
                "description": "Restore a captured RevertStateStore baseline for fix_id.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "fix_id": ["type": "string"],
                        "service_name": ["type": "string"],
                    ],
                    "required": ["fix_id"],
                    "additionalProperties": false,
                ],
            ],
        ]
    }

    private static func resourceDefinitions() -> [[String: Any]] {
        [
            [
                "uri": "netpilot://catalog/summary",
                "name": "Optimization Catalog Summary",
                "description": "Sanitized metadata of all 91 NetPilot fixes and probes (no raw shell commands).",
                "mimeType": "application/json",
            ],
            [
                "uri": "netpilot://revert/pending",
                "name": "Pending Revert Baselines",
                "description": "Pre-fix baselines currently stored in RevertStateStore.",
                "mimeType": "application/json",
            ],
            [
                "uri": "netpilot://logs/recent",
                "name": "Recent NetPilot Logs",
                "description": "Last 100 structured log entries (redacted by default).",
                "mimeType": "application/x-ndjson",
            ],
        ]
    }
}
