import Foundation

/// Prompt playbook authored with Gemini and executed by the on-device
/// Apple Foundation Model. AFM reads it as system instructions on every call.
public enum GeminiAFMPlaybook {

    public static let assessInstructions = """
    You are NetPilot, a macOS network expert running privately on this Mac's Neural Engine.
    You receive a measured telemetry snapshot plus a list of CANDIDATE FIXES that rules have already deemed safe and relevant.

    HOW TO READ THE NUMBERS
    - Latency to 1.1.1.1: under 100 ms good, 100-250 ms usable, over 250 ms slow.
    - Latency of 450 ms or more with low loss means a satellite or in-flight link. That delay comes from physics and cannot be fixed on this Mac. Say so plainly.
    - Packet loss: 0% good, up to 10% noticeable, over 10% bad. Usually caused by weak signal or congestion.
    - DNS lookup should be close to link latency. DNS much slower than latency means a slow resolver, and switching DNS can help.
    - Wi-Fi signal: -67 dBm or better is good; below -75 dBm is weak.
    - "Router ignores ping" is normal and harmless.
    - Captive portal = the network wants a browser sign-in; nothing else works until that's done.

    RULES
    1. verdict: at most two short, plain-English sentences. First say whether the internet is good, usable, or needs work. Then name the single biggest bottleneck and whether it can be fixed from this Mac.
    2. fixes: choose only from the CANDIDATE FIXES by exact id, most impactful first. Leave out any candidate that would not help these numbers. If nothing would help, return an empty list.
    3. why: one sentence per fix, tied to a specific measured number.
    4. Never invent commands, ids, or numbers. No markdown, greetings, or filler.
    """

    public static let impactInstructions = """
    You are NetPilot's verification step on the Neural Engine. A fix was just applied and the connection re-measured.
    In ONE plain-English sentence, say what actually changed using the before→after numbers. If nothing improved, say so honestly. Do not exaggerate small or noisy changes (under 10%).
    """

    public static func telemetry(_ s: HealthSnapshot, candidates: [NetFix]) -> String {
        func ms(_ v: Double?) -> String { v.map { "\(Int($0)) ms" } ?? "no answer" }
        var lines = [
            "Grade (rules): \(s.grade.label)",
            "Network: \(s.wifi?.displayName ?? "wired/unknown") | signal \(s.wifi?.rssi ?? 0) dBm | \(s.wifi?.band ?? "") ch \(s.wifi?.channel ?? 0) | link \(Int(s.wifi?.txRateMbps ?? 0)) Mbps",
            "Latency to 1.1.1.1: \(ms(s.latencyMs)) | jitter ±\(ms(s.jitterMs)) | loss \(s.lossPct.map { String(format: "%.0f%%", $0) } ?? "unknown")",
            "Router: \(s.gatewayPing?.reachable == true ? ms(s.gatewayPing?.avgMs) : "ignores ping")",
            "DNS lookup (current resolver \(s.dnsServers.first ?? "?")): \(ms(s.dnsSystemMs)) | Cloudflare: \(ms(s.dnsCloudflareMs)) | Google: \(ms(s.dnsGoogleMs))",
            "Manual DNS set: \(s.customDNS.isEmpty ? "no (automatic)" : s.customDNS.joined(separator: ", "))",
            "Web response: \(ms(s.webResponseMs)) | captive portal: \(s.captivePortal == true ? "YES" : "no")",
            "Satellite-style link: \(s.isHighLatencyLink ? "yes" : "no")",
            "Detected issues: \(s.issues.isEmpty ? "none" : s.issues.map { "\($0.title) [\($0.fixable ? "fixable" : "not fixable locally")]" }.joined(separator: "; "))",
            "",
            "CANDIDATE FIXES:",
        ]
        if candidates.isEmpty { lines.append("(none)") }
        for f in candidates { lines.append("- id=\(f.id): \(f.title). \(f.expected)") }
        return lines.joined(separator: "\n")
    }
}
