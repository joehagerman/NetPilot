import Foundation

public struct DebugBundleInput: Sendable {
    public var appVersion: String
    public var experienceLevel: String
    public var macOSVersion: String
    public var arch: String
    public var generatedAt: Date
    public var afmAvailability: String
    public var afmState: String
    public var pipelinePhase: String
    public var locationAuth: String
    public var catalogCount: Int
    public var catalogSource: String
    public var promptCount: Int
    public var promptSource: String
    public var verbosity: String
    public var redactSensitive: Bool
    public var showMenuBarIcon: Bool
    public var visibleTopMenus: [String]
    public var visibleEditItems: [String]

    public var pollingMode: String
    public var pollingInterval: String
    public var onBattery: Bool
    public var lowPowerMode: Bool
    public var appActive: Bool
    public var windowVisible: Bool
    public var displayAsleep: Bool
    public var lastSnapshotAt: Date?
    public var lastEvaluatedAt: Date?
    public var lastWiFiScanAt: Date?
    public var lastLibraryQueryAt: Date?
    public var lastInteractiveActionAt: Date?

    public var activeSSID: String?
    public var networkTelemetrySummary: String
    public var assessmentSummary: String
    public var eligibleFixIDs: [String]
    public var capturedRevertKeys: [String]

    public var smartWiFiSummary: String?
    public var libraryAFMSummary: String?
    public var dossierAFMSummary: String?
    public var lastAppliedFixSummary: String?

    public var recentActivityLines: [String]
    public var recentJSONLLines: [String]

    public init(
        appVersion: String,
        experienceLevel: String = "intermediate",
        macOSVersion: String,
        arch: String,
        generatedAt: Date = Date(),
        afmAvailability: String,
        afmState: String,
        pipelinePhase: String,
        locationAuth: String,
        catalogCount: Int,
        catalogSource: String,
        promptCount: Int,
        promptSource: String,
        verbosity: String,
        redactSensitive: Bool,
        showMenuBarIcon: Bool,
        visibleTopMenus: [String],
        visibleEditItems: [String],
        pollingMode: String,
        pollingInterval: String,
        onBattery: Bool,
        lowPowerMode: Bool,
        appActive: Bool,
        windowVisible: Bool,
        displayAsleep: Bool,
        lastSnapshotAt: Date? = nil,
        lastEvaluatedAt: Date? = nil,
        lastWiFiScanAt: Date? = nil,
        lastLibraryQueryAt: Date? = nil,
        lastInteractiveActionAt: Date? = nil,
        activeSSID: String? = nil,
        networkTelemetrySummary: String,
        assessmentSummary: String,
        eligibleFixIDs: [String],
        capturedRevertKeys: [String],
        smartWiFiSummary: String? = nil,
        libraryAFMSummary: String? = nil,
        dossierAFMSummary: String? = nil,
        lastAppliedFixSummary: String? = nil,
        recentActivityLines: [String],
        recentJSONLLines: [String]
    ) {
        self.appVersion = appVersion
        self.experienceLevel = experienceLevel
        self.macOSVersion = macOSVersion
        self.arch = arch
        self.generatedAt = generatedAt
        self.afmAvailability = afmAvailability
        self.afmState = afmState
        self.pipelinePhase = pipelinePhase
        self.locationAuth = locationAuth
        self.catalogCount = catalogCount
        self.catalogSource = catalogSource
        self.promptCount = promptCount
        self.promptSource = promptSource
        self.verbosity = verbosity
        self.redactSensitive = redactSensitive
        self.showMenuBarIcon = showMenuBarIcon
        self.visibleTopMenus = visibleTopMenus
        self.visibleEditItems = visibleEditItems
        self.pollingMode = pollingMode
        self.pollingInterval = pollingInterval
        self.onBattery = onBattery
        self.lowPowerMode = lowPowerMode
        self.appActive = appActive
        self.windowVisible = windowVisible
        self.displayAsleep = displayAsleep
        self.lastSnapshotAt = lastSnapshotAt
        self.lastEvaluatedAt = lastEvaluatedAt
        self.lastWiFiScanAt = lastWiFiScanAt
        self.lastLibraryQueryAt = lastLibraryQueryAt
        self.lastInteractiveActionAt = lastInteractiveActionAt
        self.activeSSID = activeSSID
        self.networkTelemetrySummary = networkTelemetrySummary
        self.assessmentSummary = assessmentSummary
        self.eligibleFixIDs = eligibleFixIDs
        self.capturedRevertKeys = capturedRevertKeys
        self.smartWiFiSummary = smartWiFiSummary
        self.libraryAFMSummary = libraryAFMSummary
        self.dossierAFMSummary = dossierAFMSummary
        self.lastAppliedFixSummary = lastAppliedFixSummary
        self.recentActivityLines = recentActivityLines
        self.recentJSONLLines = recentJSONLLines
    }
}

public enum DebugBundleFormatter {
    public static let maxTotalChars = 32_000
    public static let maxJSONLLineChars = 1_200

    public static func format(_ input: DebugBundleInput, redact: Bool) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        func age(_ d: Date?) -> String {
            guard let d else { return "never" }
            return RelativeAgeFormatter.string(since: d, now: input.generatedAt)
        }

        var parts: [String] = []

        parts.append("""
        === 1. RUNTIME, CONFIG & MENU STATE ===
        App Version: \(input.appVersion)
        Experience Level: \(input.experienceLevel)
        macOS: \(input.macOSVersion)
        Arch: \(input.arch)
        Generated At: \(iso.string(from: input.generatedAt))
        AFM Availability: \(input.afmAvailability)
        AFM State: \(input.afmState)
        Pipeline Phase: \(input.pipelinePhase)
        Location Auth: \(input.locationAuth)
        Catalog: \(input.catalogCount) fixes (source: \(input.catalogSource))
        Prompts: \(input.promptCount) prompts (source: \(input.promptSource))
        Logging: verbosity=\(input.verbosity), redactSensitive=\(input.redactSensitive), showMenuBarIcon=\(input.showMenuBarIcon)
        Visible Top Menus: \(input.visibleTopMenus.isEmpty ? "(none)" : input.visibleTopMenus.joined(separator: ", "))
        Visible Edit Items: \(input.visibleEditItems.isEmpty ? "(none)" : input.visibleEditItems.joined(separator: ", "))
        """)

        parts.append("""
        === 2. ADAPTIVE POLLING & TIMERS ===
        Mode: \(input.pollingMode)
        Interval: \(input.pollingInterval)
        On Battery: \(input.onBattery)
        Low Power Mode: \(input.lowPowerMode)
        App Active: \(input.appActive)
        Window Visible: \(input.windowVisible)
        Display Asleep: \(input.displayAsleep)
        lastSnapshotAt: \(age(input.lastSnapshotAt))
        lastEvaluatedAt: \(age(input.lastEvaluatedAt))
        lastWiFiScanAt: \(age(input.lastWiFiScanAt))
        lastLibraryQueryAt: \(age(input.lastLibraryQueryAt))
        lastInteractiveActionAt: \(age(input.lastInteractiveActionAt))
        """)

        parts.append("""
        === 3. LIVE NETWORK TELEMETRY ===
        \(input.networkTelemetrySummary)
        """)

        parts.append("""
        === 4. ASSESSMENT, TRACE & ELIGIBLE FIXES ===
        \(input.assessmentSummary)
        Eligible Fix IDs: \(input.eligibleFixIDs.isEmpty ? "(none)" : input.eligibleFixIDs.joined(separator: ", "))
        Captured Revert Keys: \(input.capturedRevertKeys.isEmpty ? "(none)" : input.capturedRevertKeys.joined(separator: ", "))
        """)

        var interactiveLines: [String] = ["=== 5. LATEST INTERACTIVE RESULTS ==="]
        interactiveLines.append("Smart Wi-Fi Ranking: \(input.smartWiFiSummary ?? "(none)")")
        interactiveLines.append("Solution Library AFM: \(input.libraryAFMSummary ?? "(none)")")
        interactiveLines.append("Dossier AFM: \(input.dossierAFMSummary ?? "(none)")")
        interactiveLines.append("Last Applied Fix & Verified Impact: \(input.lastAppliedFixSummary ?? "(none)")")
        parts.append(interactiveLines.joined(separator: "\n"))

        let activitySlice = input.recentActivityLines.suffix(40)
        parts.append("""
        === 6. RECENT ACTIVITY LOG (LAST 40 ENTRIES) ===
        \(activitySlice.isEmpty ? "(none)" : activitySlice.joined(separator: "\n"))
        """)

        let jsonlSlice = input.recentJSONLLines.suffix(25).map { line -> String in
            if line.count > maxJSONLLineChars {
                return String(line.prefix(maxJSONLLineChars)) + "… [truncated]"
            }
            return line
        }
        parts.append("""
        === 7. RECENT STRUCTURED JSONL EVENTS (LAST 25 LINES) ===
        \(jsonlSlice.isEmpty ? "(none)" : jsonlSlice.joined(separator: "\n"))
        """)

        var output = parts.joined(separator: "\n\n")
        if redact {
            output = NetworkDossierReport.redactText(output, ssidToScrub: input.activeSSID)
        }
        if output.count > maxTotalChars {
            let suffix = "\n... [debug bundle truncated at 32,000 chars]"
            output = String(output.prefix(maxTotalChars - suffix.count)) + suffix
        }
        return output
    }
}
