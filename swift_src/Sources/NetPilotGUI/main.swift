import SwiftUI
import AppKit
import Observation
import CoreLocation
import Network
import IOKit.ps
import NetPilotCore

@main
struct NetPilotGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        UserDefaults.standard.set(true, forKey: "NSDisabledDictationMenuItem")
        UserDefaults.standard.set(true, forKey: "NSDisabledCharacterPaletteMenuItem")
    }

    var body: some Scene {
        WindowGroup {
            MainWindowView(vm: appDelegate.vm)
                .frame(minWidth: 720, idealWidth: 800, minHeight: 380)
                .navigationTitle("")
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .saveItem) {}
            CommandGroup(replacing: .importExport) {}
            CommandGroup(replacing: .printItem) {}
            CommandGroup(replacing: .undoRedo) {}
            CommandGroup(replacing: .pasteboard) {
                Button("Copy Network Summary") {
                    appDelegate.copyNetworkAction()
                }
                .keyboardShortcut("n", modifiers: [.command, .option])

                Button("Copy Solution Library") {
                    appDelegate.copyNetLibraryAction()
                }
                .keyboardShortcut("l", modifiers: [.command, .option])

                Button("Copy Full Audit Bundle") {
                    appDelegate.copyAllAction()
                }
                .keyboardShortcut("a", modifiers: [.command, .option])

                Button("Copy Evaluation Prompt") {
                    appDelegate.copyPromptAction()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Copy Recent JSONL Logs") {
                    appDelegate.copyRecentJSONLAction()
                }
                .keyboardShortcut("j", modifiers: [.command, .option])

                Button("Copy Debug Info") {
                    appDelegate.copyDebugInfoAction()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()
                Button("Copy Interface") {
                    appDelegate.copyEntireInterfaceAction()
                }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            }
            CommandGroup(after: .appInfo) {
                Divider()
                Toggle("Show Menu Bar Icon", isOn: Binding(
                    get: { appDelegate.vm.showMenuBarIcon },
                    set: { appDelegate.setMenuBarIconVisible($0) }
                ))
            }
            CommandGroup(replacing: .appInfo) {
                Button("About NetPilot") {
                    appDelegate.vm.showAboutSheet = true
                }
            }
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .toolbar) {}
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .windowSize) {}
            CommandGroup(replacing: .windowArrangement) {}
            CommandMenu("Network") {
                Button("Open System Information (.spx)...") {
                    Task { await appDelegate.vm.openSystemInfoNetwork() }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Evaluate and Recommend") {
                    Task { await appDelegate.vm.refresh(.manual) }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button("Scan Nearby Wi-Fi") {
                    Task { await appDelegate.vm.scanAndRankNetworks() }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Ask AFM...") {
                    appDelegate.vm.openLibraryAssistant()
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Menu("Dashboard Level") {
                    Button("netpilot (Simple)") { appDelegate.vm.experienceLevel = .beginner }
                        .keyboardShortcut("1", modifiers: [.command, .option])
                    Button("NETPILOT (Pro)") { appDelegate.vm.experienceLevel = .professional }
                        .keyboardShortcut("2", modifiers: [.command, .option])
                }
                Button("Toggle Day / Night Mode") {
                    appDelegate.vm.toggleDayNightMode()
                }
                .keyboardShortcut("t", modifiers: [.command, .option])

                Divider()

                Button("Show Activity Log") {
                    appDelegate.vm.showLogSheet = true
                }
                .keyboardShortcut("l", modifiers: .command)

                Button("Reveal Logs Folder in Finder") {
                    NSWorkspace.shared.open(NetPilotLogger.shared.logsDirectory)
                }
            }
        }
    }
}

func locationAuthString(_ status: CLAuthorizationStatus? = nil) -> String {
    switch status ?? CLLocationManager().authorizationStatus {
    case .authorizedAlways, .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
}

extension ChangeTrend {
    public var color: Color {
        switch self {
        case .faster: return .green
        case .slower: return .red
        case .steady: return .secondary.opacity(0.6)
        }
    }
}

// MARK: - Activity Feed & Tabs

enum DashboardTab: String, CaseIterable, Identifiable {
    case feed = "Activity Feed"
    case systemInfo = "System Info"
    case library = "Solutions Library"
    var id: String { rawValue }
}

struct DashboardFeedItem: Identifiable {
    enum Kind {
        case evaluation(eval: PipelineEvaluation, trigger: String)
        case wifiScan(plan: AutoNetworkPlan)
        case speedTest(result: NetworkQualityResult)
        case afmAnswer(result: LibraryAssistantResult)
        case fixImpact(fix: CatalogFix, optionID: String?, revert: Bool, outcome: FixExecutionOutcome, impactText: String)
        case connectionEvent(title: String, detail: String, grade: HealthGrade)
        case modeChanged(from: ExperienceLevel, to: ExperienceLevel)
        case metricsSample(snapshot: HealthSnapshot, previous: HealthSnapshot?, trigger: String)
    }

    let id: UUID
    let timestamp: Date
    let networkLabel: String
    let kind: Kind

    init(id: UUID = UUID(), timestamp: Date = Date(), networkLabel: String, kind: Kind) {
        self.id = id
        self.timestamp = timestamp
        self.networkLabel = networkLabel
        self.kind = kind
    }

    var category: FeedCategory {
        switch kind {
        case .evaluation: return .evaluations
        case .wifiScan: return .wifi
        case .speedTest: return .speed
        case .afmAnswer: return .afm
        case .fixImpact: return .fixes
        case .connectionEvent: return .events
        case .modeChanged: return .events
        case .metricsSample: return .metrics
        }
    }

    var title: String {
        switch kind {
        case .evaluation(_, let trigger):
            return trigger == "auto_escalation" ? "Auto-Escalated Evaluation" : "Network Evaluation"
        case .wifiScan: return "Wi-Fi Scan & Ranking"
        case .speedTest: return "Speed & Responsiveness"
        case .afmAnswer: return "AFM Answer"
        case .fixImpact(let fix, _, let revert, _, _):
            return revert ? "Reverted: \(fix.title)" : "Applied: \(fix.title)"
        case .connectionEvent(let title, _, _):
            return title
        case .modeChanged(let from, let to):
            return "View Changed: \(from.brandWordmark) → \(to.brandWordmark)"
        case .metricsSample(let snap, _, _):
            return snap.grade.label
        }
    }

    func toPersistedRecord() -> PersistedFeedRecord {
        switch kind {
        case .metricsSample(let snap, let prev, let trigger):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .metricsSample,
                networkLabel: networkLabel,
                title: title,
                summary: snap.headline,
                gradeRaw: String(snap.grade.rawValue),
                trigger: trigger,
                latencyMs: snap.latencyMs,
                lossPct: snap.lossPct,
                dnsMs: snap.dnsSystemMs,
                rssi: snap.wifi?.rssi,
                snapshot: PersistedSnapshotData(from: snap),
                previousSnapshot: prev.map { PersistedSnapshotData(from: $0) }
            )
        case .evaluation(let eval, let trigger):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .evaluation,
                networkLabel: networkLabel,
                title: title,
                summary: eval.assessment.verdict,
                gradeRaw: String(eval.snapshot.grade.rawValue),
                trigger: trigger,
                latencyMs: eval.snapshot.latencyMs,
                lossPct: eval.snapshot.lossPct,
                dnsMs: eval.snapshot.dnsSystemMs,
                rssi: eval.snapshot.wifi?.rssi,
                snapshot: PersistedSnapshotData(from: eval.snapshot)
            )
        case .wifiScan(let plan):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .wifiScan,
                networkLabel: networkLabel,
                title: title,
                summary: plan.explanation
            )
        case .speedTest(let res):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .speedTest,
                networkLabel: networkLabel,
                title: title,
                summary: "\(res.responsivenessRPM) RPM (\(res.rating))",
                latencyMs: res.idleLatencyMs,
                dlMbps: res.dlThroughputMbps,
                ulMbps: res.ulThroughputMbps,
                rpm: res.responsivenessRPM,
                bufferbloatLikely: res.bufferbloatLikely
            )
        case .afmAnswer(let res):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .afmAnswer,
                networkLabel: networkLabel,
                title: title,
                summary: res.answer,
                question: res.question,
                answer: res.answer
            )
        case .fixImpact(let fix, let optionID, let revert, _, let impactText):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .fixImpact,
                networkLabel: networkLabel,
                title: title,
                summary: impactText,
                fixID: fix.id,
                optionID: optionID,
                revert: revert
            )
        case .connectionEvent(let t, let detail, let grade):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .connectionEvent,
                networkLabel: networkLabel,
                title: t,
                summary: detail,
                gradeRaw: String(grade.rawValue)
            )
        case .modeChanged(let from, let to):
            return PersistedFeedRecord(
                id: id,
                timestamp: timestamp,
                kind: .modeChanged,
                networkLabel: networkLabel,
                title: title,
                summary: to.shortSubtitle,
                fromLevelRaw: from.rawValue,
                toLevelRaw: to.rawValue
            )
        }
    }

    static func fromPersisted(_ rec: PersistedFeedRecord) -> DashboardFeedItem? {
        switch rec.kind {
        case .metricsSample:
            var snap = rec.snapshot?.toHealthSnapshot() ?? HealthSnapshot()
            if rec.snapshot == nil {
                snap.grade = HealthGrade(rawValue: Int(rec.gradeRaw ?? "") ?? 0) ?? .good
                snap.headline = rec.summary
                snap.dnsSystemMs = rec.dnsMs
                snap.resolver.systemDNSLatencyMs = rec.dnsMs
                if let rssi = rec.rssi {
                    var w = WiFiLink()
                    w.rssi = rssi
                    snap.wifi = w
                }
            }
            let prev = rec.previousSnapshot?.toHealthSnapshot()
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .metricsSample(snapshot: snap, previous: prev, trigger: rec.trigger ?? "Auto"))
        case .speedTest:
            let rpm = rec.rpm ?? 0
            let res = NetworkQualityResult(
                interface: nil,
                sequential: false,
                dlThroughputMbps: rec.dlMbps ?? 0,
                ulThroughputMbps: rec.ulMbps ?? 0,
                responsivenessRPM: rpm,
                dlResponsivenessRPM: nil,
                ulResponsivenessRPM: nil,
                idleLatencyMs: rec.latencyMs,
                loadedLatencyMs: rpm > 0 ? (60_000.0 / Double(rpm)) : nil,
                rating: NetworkQualityResult.rating(forRPM: rpm),
                bufferbloatLikely: rec.bufferbloatLikely ?? (rpm > 0 && rpm < 200),
                durationMs: 0
            )
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .speedTest(result: res))
        case .afmAnswer:
            let res = LibraryAssistantResult(
                question: rec.question ?? "",
                answer: rec.answer ?? rec.summary,
                matches: [],
                usedDossier: false,
                requestedDossierSections: [],
                source: .rules,
                note: nil,
                latencyMs: 0
            )
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .afmAnswer(result: res))
        case .connectionEvent:
            let grade = HealthGrade(rawValue: Int(rec.gradeRaw ?? "") ?? 0) ?? .good
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .connectionEvent(title: rec.title, detail: rec.summary, grade: grade))
        case .modeChanged:
            let from = ExperienceLevel(rawValue: rec.fromLevelRaw ?? 1) ?? .professional
            let to = ExperienceLevel(rawValue: rec.toLevelRaw ?? 1) ?? .professional
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .modeChanged(from: from, to: to))
        case .evaluation, .wifiScan, .fixImpact:
            let grade = HealthGrade(rawValue: Int(rec.gradeRaw ?? "") ?? 0) ?? .good
            return DashboardFeedItem(id: rec.id, timestamp: rec.timestamp, networkLabel: rec.networkLabel, kind: .connectionEvent(title: rec.title, detail: rec.summary, grade: grade))
        }
    }
}

// MARK: - @Observable AppViewModel Fed Directly by DiagnosticPipeline

enum AFMActivityState: Equatable {
    case ready
    case evaluatingTriage
    case askingQuestion
    case fastPathZeroCalls
    case queryReturned

    var label: String {
        switch self {
        case .ready: return "Ready"
        case .evaluatingTriage: return "Evaluating..."
        case .askingQuestion: return "Query sent • Processing..."
        case .fastPathZeroCalls: return "Fast-Path (0 calls)"
        case .queryReturned: return "Query returned"
        }
    }

    var isBusy: Bool {
        switch self {
        case .evaluatingTriage, .askingQuestion: return true
        case .ready, .fastPathZeroCalls, .queryReturned: return false
        }
    }
}

@Observable
@MainActor
final class AppViewModel {
    var snapshot: HealthSnapshot = HealthSnapshot()
    var previousSnapshot: HealthSnapshot? = nil
    var assessment: Assessment? = nil
    var triageTrace: [TriageStageTrace] = []
    var activeSignals: Set<FaultSignal> = []
    var eligibleFixes: [CatalogFix] = []
    var capturedRevertKeys: Set<String> = []

    var phase: DiagnosticPipeline.Phase = .idle
    var isConnectingNetwork: Bool = false
    var networkIOStatus: String = "Idle"
    var afmState: AFMActivityState = .ready
    @ObservationIgnored var onSnapshotUpdated: (() -> Void)? = nil
    @ObservationIgnored private var afmResetTask: Task<Void, Never>?

    var dossier: NetworkDossierReport? = nil
    var isLoadingDossier: Bool = false
    var redactDossier: Bool = true
    var sysInfoStatus: String? = nil

    var showAboutSheet: Bool = false
    var showLogSheet: Bool = false
    let logModel = LogViewModel()

    var lastImpact: String? = nil
    var lastVerification: PostFixVerificationResult? = nil
    var deltas: [MetricDelta] = []
    var lastAppliedFix: CatalogFix? = nil
    var lastAppliedOptionID: String? = nil

    var autoPlan: AutoNetworkPlan? = nil
    var scanStepStatus: String = ""

    var showNetworkDetails: Bool = false
    var focusLibraryPromptTrigger: Int = 0
    var libraryQuestion: String = ""
    var libraryResult: LibraryAssistantResult? = nil
    var isQueryingLibrary: Bool = false
    var libraryStepStatus: String = ""
    var includeDossierInLibraryQuery: Bool = true

    var dossierQuestion: String = ""
    var dossierAnswer: DossierAssistantResult? = nil
    var isQueryingDossier: Bool = false
    var dossierStepStatus: String = ""

    var showMenuBarIcon: Bool = UserDefaults.standard.bool(forKey: "netpilot.showMenuBarIcon")
    @ObservationIgnored private var levelCycler = ExperienceLevelCycler(level: ExperienceLevel.loadPersisted())

    var experienceLevel: ExperienceLevel = ExperienceLevel.loadPersisted() {
        didSet {
            guard experienceLevel != oldValue else { return }
            levelCycler.select(experienceLevel)
            UserDefaults.standard.set(experienceLevel.rawValue, forKey: ExperienceLevel.defaultsKey)
            NetPilotLogger.shared.logDataEvent(
                category: .lifecycle,
                event: "experience_level_changed",
                payload: ["level": experienceLevel.displayName.lowercased(), "wordmark": experienceLevel.brandWordmark]
            )
            prependFeed(.modeChanged(from: oldValue, to: experienceLevel))
        }
    }

    @MainActor
    func cycleExperienceLevelFromLogo() {
        let next = levelCycler.advance()
        experienceLevel = next
    }

    var lastEvaluatedAt: Date? = nil
    var lastWiFiScanAt: Date? = nil
    var lastLibraryQueryAt: Date? = nil
    var networkQualityResult: NetworkQualityResult? = nil
    var isRunningNetworkQuality: Bool = false
    var lastNetworkQualityAt: Date? = nil
    var selectedTab: DashboardTab = .feed
    var feedItems: [DashboardFeedItem] = []
    var feedFilter: FeedCategory = .all
    var showAskAFMComposer: Bool = false
    var librarySearchText: String = ""
    var selectedTopologyHop: PacketPathHop? = nil

    private func currentNetworkLabel() -> String {
        if snapshot.transport == .wifi {
            return snapshot.displayNetworkLabel
        }
        return snapshot.serviceName.isEmpty ? snapshot.transport.rawValue : snapshot.serviceName
    }

    private func prependFeed(_ kind: DashboardFeedItem.Kind) {
        let item = DashboardFeedItem(networkLabel: currentNetworkLabel(), kind: kind)
        feedItems = FeedHistoryPolicy.prepend(item, to: feedItems)
        let records = feedItems.map { $0.toPersistedRecord() }
        Task {
            await FeedHistoryStore.shared.save(records, redact: false)
        }
    }

    func loadPersistedFeed() async {
        let records = await FeedHistoryStore.shared.load()
        let restored = records.compactMap { DashboardFeedItem.fromPersisted($0) }
        if !restored.isEmpty {
            feedItems = restored
        }
    }

    func clearFeed() {
        feedItems.removeAll()
        Task {
            await FeedHistoryStore.shared.clear()
        }
    }
    var liveLoad: NetworkLoadSample = NetworkLoadSampler.shared.sample()

    func updateLiveLoad() {
        let iface = snapshot.interface.isEmpty ? nil : snapshot.interface
        liveLoad = NetworkLoadSampler.shared.sample(interface: iface)
    }

    func runNetworkQualityTest(sequential: Bool = false) async {
        guard !isRunningNetworkQuality, !isChecking, !isScanningNetworks else { return }
        isRunningNetworkQuality = true
        networkIOStatus = "Running networkQuality..."
        onPollingContextChanged?()
        defer {
            isRunningNetworkQuality = false
            if networkIOStatus == "Running networkQuality..." {
                networkIOStatus = "Idle"
            }
            onPollingContextChanged?()
        }
        let iface = snapshot.interface.isEmpty ? nil : snapshot.interface
        if let res = await NetworkQualityRunner.run(interface: iface, sequential: sequential) {
            networkQualityResult = res
            lastNetworkQualityAt = Date()
            lastInteractiveActionAt = Date()
            prependFeed(.speedTest(result: res))
            selectedTab = .feed
        }
    }
    var lastSnapshotAt: Date? = nil
    var lastInteractiveActionAt: Date? = nil
    var pollingMode: PollingMode = .activeFocused
    var pollingIntervalSeconds: TimeInterval? = 15
    @ObservationIgnored private var lastEvaluationRunID: String? = nil
    @ObservationIgnored var onPollingContextChanged: (() -> Void)? = nil

    var isAskingAFM: Bool { isQueryingLibrary || isQueryingDossier }

    var isChecking: Bool {
        if case .triaging = phase { return true }
        return false
    }

    var isScanningNetworks: Bool {
        if case .scanningWiFi = phase { return true }
        return false
    }

    var executingFixID: String? {
        if case .executingFix(let id) = phase { return id }
        return nil
    }

    init() {}

    enum RefreshReason { case launch, manual, periodic, telemetryOnly }

    func refresh(_ reason: RefreshReason = .manual) async {
        switch reason {
        case .periodic, .telemetryOnly:
            guard phase == .idle else { return }
            phase = .heartbeating
            networkIOStatus = "Heartbeat..."
            let allowAFM = (pollingMode == .activeFocused && !ProcessInfo.processInfo.isLowPowerModeEnabled)
            if let eval = await DiagnosticPipeline.shared.runPeriodicHeartbeat(enableLocalAFM: allowAFM) {
                let prev = self.previousSnapshot
                applyEvaluation(eval)
                let change = FeedHistoryPolicy.shouldRecordConnectionChange(previous: prev, current: eval.snapshot)
                if change.shouldRecord {
                    prependFeed(.connectionEvent(title: change.title, detail: change.detail, grade: eval.snapshot.grade))
                }
                if (!eval.isHealthyFastPath && eval.runID != lastEvaluationRunID) || lastEvaluatedAt == nil {
                    if !eval.isHealthyFastPath && eval.runID != lastEvaluationRunID {
                        prependFeed(.evaluation(eval: eval, trigger: "auto_escalation"))
                    } else {
                        prependFeed(.metricsSample(snapshot: eval.snapshot, previous: prev, trigger: "Auto"))
                    }
                    lastEvaluatedAt = Date()
                    lastEvaluationRunID = eval.runID
                } else {
                    prependFeed(.metricsSample(snapshot: eval.snapshot, previous: prev, trigger: "Auto"))
                }
            }
            if phase == .heartbeating { phase = .idle }
            networkIOStatus = "Idle"

        case .launch, .manual:
            guard phase == .idle else { return }
            phase = .triaging
            networkIOStatus = "Checking telemetry..."
            onPollingContextChanged?()
            if !isAskingAFM {
                afmState = .evaluatingTriage
            }
            let eval = await DiagnosticPipeline.shared.evaluate(
                trigger: reason == .launch ? "launch" : "manual"
            )
            applyEvaluation(eval)
            prependFeed(.evaluation(eval: eval, trigger: reason == .launch ? "launch" : "manual"))
            lastEvaluatedAt = Date()
            lastEvaluationRunID = eval.runID
            if reason == .manual {
                lastInteractiveActionAt = Date()
            }
            phase = .idle
            networkIOStatus = "Idle"
            onPollingContextChanged?()
            if !isAskingAFM {
                if eval.isHealthyFastPath {
                    afmState = .fastPathZeroCalls
                    scheduleAFMReadyReset(from: .fastPathZeroCalls)
                } else if eval.assessment.source == .afm {
                    setAFMReturned()
                } else {
                    afmState = .ready
                }
            }
        }
    }

    private func applyEvaluation(_ eval: PipelineEvaluation) {
        if self.snapshot.hasIP {
            self.previousSnapshot = self.snapshot
        }
        self.snapshot = eval.snapshot
        if let prev = self.previousSnapshot {
            self.deltas = MetricDelta.compare(prev, eval.snapshot)
        }
        self.activeSignals = eval.signals
        self.eligibleFixes = eval.eligibleFixes
        self.assessment = eval.assessment
        self.triageTrace = eval.trace
        self.lastSnapshotAt = Date()
        self.onSnapshotUpdated?()
    }

    func applyFix(_ fix: CatalogFix, optionID: String? = nil, revert: Bool = false) async {
        guard phase == .idle else { return }
        phase = .executingFix(fixID: fix.id)
        networkIOStatus = revert ? "Reverting \(fix.title)..." : "Applying \(fix.title)..."

        let outcome = await DiagnosticPipeline.shared.applyFix(
            fix,
            optionID: optionID,
            revert: revert,
            snapshot: self.snapshot
        )

        self.capturedRevertKeys = await RevertStateStore.shared.storedCompositeKeys()

        self.previousSnapshot = outcome.beforeSnapshot
        self.snapshot = outcome.afterSnapshot
        self.deltas = outcome.deltas
        self.lastAppliedFix = fix
        self.lastAppliedOptionID = optionID
        self.lastVerification = outcome.verification
        let impactText = outcome.verification.summary
        prependFeed(.fixImpact(fix: fix, optionID: optionID, revert: revert, outcome: outcome, impactText: impactText))
        selectedTab = .feed
        self.lastImpact = outcome.verification.isAFM
            ? "[\(outcome.verification.verdict.uppercased())] \(outcome.verification.summary)"
            : outcome.verification.summary

        phase = .triaging
        let postEval = await DiagnosticPipeline.shared.evaluate(
            snapshot: outcome.afterSnapshot,
            trigger: "post_fix",
            runLiveProbes: false
        )
        self.activeSignals = postEval.signals
        self.eligibleFixes = postEval.eligibleFixes
        self.assessment = postEval.assessment
        self.triageTrace = postEval.trace
        self.onSnapshotUpdated?()

        phase = .idle
        networkIOStatus = "Idle"
        if !isAskingAFM {
            if outcome.verification.isAFM || postEval.assessment.source == .afm {
                setAFMReturned()
            } else {
                afmState = .ready
            }
        }
    }

    func hasRevertAvailable(for fix: CatalogFix, optionID: String?) -> Bool {
        let key = RevertSnapshot.makeKey(fixID: fix.id, serviceName: snapshot.serviceName)
        if capturedRevertKeys.contains(key) { return true }
        return !fix.resolvedCommand(optionID: optionID, revert: true).isEmpty
    }

    func scanAndRankNetworks() async {
        guard phase == .idle else { return }
        phase = .scanningWiFi
        networkIOStatus = "Scanning 802.11 Wi-Fi radio..."
        scanStepStatus = "Scanning nearby Wi-Fi networks & ranking..."

        let currentSnap = self.snapshot
        if let plan = await DiagnosticPipeline.shared.scanNearbyNetworks(currentSnapshot: currentSnap) {
            self.autoPlan = plan
            prependFeed(.wifiScan(plan: plan))
            selectedTab = .feed
            self.lastWiFiScanAt = Date()
            self.lastInteractiveActionAt = Date()
            self.onPollingContextChanged?()
            self.scanStepStatus = "Recommendation ready"
        } else {
            self.scanStepStatus = ""
        }

        networkIOStatus = "Idle"
        phase = .idle
    }

    func autoConnect(to ssid: String) async {
        guard !isConnectingNetwork else { return }
        isConnectingNetwork = true
        defer { isConnectingNetwork = false }
        let target = autoPlan?.candidates.first(where: { $0.ssid == ssid })
        let wifiIface = AutoNetworkAdvisor.resolveWiFiBSDDevice()
        let res = await AutoNetworkAdvisor.executeConnect(
            to: ssid,
            interface: wifiIface,
            trigger: "user_click",
            target: target
        )
        self.lastImpact = res.succeeded ? "Auto-connection: \(res.output)" : "Connection note: \(res.output)"
        await refresh(.periodic)
    }

    func loadDossier(force: Bool = false) async {
        guard !isLoadingDossier else { return }
        if !force && dossier != nil { return }
        isLoadingDossier = true
        let snap = self.snapshot
        let report = await NetworkDossier.collectFullNetworkDossier(snapshot: snap, forceRefresh: force)
        self.dossier = report
        isLoadingDossier = false
    }

    func openSystemInfoNetwork() async {
        sysInfoStatus = "Generating .spx report..."
        let res = await NetworkDossier.openSystemInformationNetwork(launch: true)
        sysInfoStatus = res.ok ? "Opened System Information" : (res.error ?? "Failed")
    }

    var locationAuthStatus: CLAuthorizationStatus = CLLocationManager().authorizationStatus
    @ObservationIgnored var onRequestLocationAuth: (() -> Void)? = nil

    func requestLocationServices() {
        onRequestLocationAuth?()
    }

    func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    var isDarkMode: Bool = {
        if let saved = UserDefaults.standard.string(forKey: "netpilot.appearanceMode") {
            return saved == "dark"
        }
        return NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }()

    func toggleDayNightMode() {
        isDarkMode.toggle()
        UserDefaults.standard.set(isDarkMode ? "dark" : "light", forKey: "netpilot.appearanceMode")
        NSApp?.appearance = NSAppearance(named: isDarkMode ? .darkAqua : .aqua)
        NetPilotLogger.shared.logDataEvent(
            category: .lifecycle,
            event: "appearance_mode_changed",
            payload: ["mode": isDarkMode ? "dark" : "light"]
        )
    }

    enum PullDownDrawerContent: Equatable {
        case askAFM
        case helpTopic(ContextualHelpTopic)
        case packetPathGuide
    }
    var activeDrawer: PullDownDrawerContent? = nil

    func toggleAskAFMDrawer() {
        if activeDrawer == .askAFM {
            activeDrawer = nil
        } else {
            activeDrawer = .askAFM
        }
    }

    func openHelpDrawer(_ topic: ContextualHelpTopic) {
        activeDrawer = .helpTopic(topic)
    }

    func openPacketPathDrawer() {
        activeDrawer = .packetPathGuide
    }

    func dismissDrawer() {
        activeDrawer = nil
    }

    func openLibraryAssistant() {
        activeDrawer = .askAFM
        selectedTab = .feed
        showAskAFMComposer = true
        focusLibraryPromptTrigger += 1
    }

    func submitLibraryQuery() async {
        let q = libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isQueryingLibrary else { return }
        libraryQuestion = ""
        dismissDrawer()
        selectedTab = .feed
        selectedTopologyHop = nil
        isQueryingLibrary = true
        libraryStepStatus = "Starting Solution Library search..."
        afmState = .askingQuestion
        onPollingContextChanged?()
        let snap = self.snapshot
        let cachedDossier = self.dossier
        let includeDossier = self.includeDossierInLibraryQuery
        let res = await LibraryAssistant.query(
            q,
            snapshot: snap,
            dossier: cachedDossier,
            includeDossier: includeDossier,
            plainEnglishMode: experienceLevel == .beginner,
            dossierProvider: { [weak self] in
                guard let self else { return nil }
                await self.loadDossier()
                return await MainActor.run { self.dossier }
            },
            onStepChange: { [weak self] step in
                await MainActor.run { self?.libraryStepStatus = step }
            }
        )
        libraryResult = res
        libraryQuestion = ""
        lastLibraryQueryAt = Date()
        lastInteractiveActionAt = Date()
        libraryStepStatus = ""
        isQueryingLibrary = false
        prependFeed(.afmAnswer(result: res))
        selectedTab = .feed
        setAFMReturned()
        onPollingContextChanged?()
    }

    func clearLibraryResult() {
        libraryResult = nil
        libraryQuestion = ""
        libraryStepStatus = ""
        lastLibraryQueryAt = nil
    }

    func refreshLastLibraryQuery() async {
        if libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let prevQ = libraryResult?.question, !prevQ.isEmpty {
            libraryQuestion = prevQ
        }
        await submitLibraryQuery()
    }

    func submitDossierQuery() async {
        let q = dossierQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isQueryingDossier else { return }
        isQueryingDossier = true
        dossierStepStatus = "Loading System Information dossier..."
        afmState = .askingQuestion
        if self.dossier == nil {
            await self.loadDossier()
        }
        guard let report = self.dossier else {
            dossierStepStatus = ""
            isQueryingDossier = false
            setAFMReturned()
            onPollingContextChanged?()
            return
        }
        let snap = self.snapshot
        let res = await DossierAssistant.query(
            q,
            snapshot: snap,
            dossier: report,
            onStepChange: { [weak self] step in
                await MainActor.run { self?.dossierStepStatus = step }
            }
        )
        dossierAnswer = res
        lastInteractiveActionAt = Date()
        dossierStepStatus = ""
        isQueryingDossier = false
        setAFMReturned()
        onPollingContextChanged?()
    }

    func clearDossierAnswer() {
        dossierAnswer = nil
        dossierQuestion = ""
        dossierStepStatus = ""
    }

    private func setAFMReturned() {
        afmState = .queryReturned
        scheduleAFMReadyReset(from: .queryReturned)
    }

    private func scheduleAFMReadyReset(from expectedState: AFMActivityState) {
        afmResetTask?.cancel()
        afmResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.afmState == expectedState && !self.afmState.isBusy {
                self.afmState = .ready
            }
        }
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - Edit Menu Copy Summaries

    func networkSettingsSummary() -> String {
        let s = snapshot
        let ssid = s.displayNetworkLabel
        let dnsCF = s.dnsCloudflareMs.map { "\(Int($0.rounded())) ms" } ?? "N/A"
        let dnsGoogle = s.dnsGoogleMs.map { "\(Int($0.rounded())) ms" } ?? "N/A"
        let sigList = activeSignals.map(\.rawValue).sorted().joined(separator: ", ")
        let ethSummary: String
        if let eth = s.ethernetMetrics {
            ethSummary = "\(eth.serviceName) (\(eth.bsdDevice)) — \(eth.formattedSpeedAndDuplex), errorDelta=+\(eth.totalErrorDelta) (inErr=\(eth.inputErrors), outErr=\(eth.outputErrors), col=\(eth.collisions))"
        } else {
            ethSummary = s.activeEthernetInterface ?? "None"
        }
        return """
        NetPilot — Mac Network Settings
        Grade: \(s.grade.label) (\(s.headline))
        Transport: \(s.transport.rawValue) | Active Signals: \(sigList.isEmpty ? "none" : sigList)
        SSID: \(ssid) (\(s.wifi?.band ?? "?"), ch \(s.wifi?.channel ?? 0))
        Interface: \(s.interface) (\(s.serviceName))
        Ethernet Link: \(ethSummary)
        IP Address: \(s.ip ?? s.ipv6 ?? "None")
        Router / Gateway: \(s.router ?? "None") (MAC: \(s.routerMAC ?? "Unknown"))
        DNS Servers: \(s.dnsServers.isEmpty ? "Automatic" : s.dnsServers.joined(separator: ", "))
        Custom DNS: \(s.customDNS.isEmpty ? "None (DHCP)" : s.customDNS.joined(separator: ", "))
        Resolver Context: isBenignExpectedOverlay=\(s.resolver.isBenignExpectedOverlay), overlayName=\(s.resolver.overlayName ?? "None"), usesLocalLoopback=\(s.resolver.usesLocalLoopbackResolver), vpnInterfaces=[\(s.resolver.activeVPNInterfaces.joined(separator: ", "))], splitDomains=[\(s.resolver.scopedSplitDNSDomains.joined(separator: ", "))]
        Latency: \(s.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "N/A") (Jitter: ±\(s.jitterMs.map { "\(Int($0.rounded())) ms" } ?? "0 ms"))
        Packet Loss: \(s.lossPct.map { "\(Int($0))%" } ?? "0%")
        DNS Lookup: System \(s.dnsSystemMs.map { "\(Int($0.rounded())) ms" } ?? "N/A") | Cloudflare \(dnsCF) | Google \(dnsGoogle)
        Wi-Fi Signal: \(s.wifi?.rssi ?? 0) dBm (\(Int(s.wifi?.txRateMbps ?? 0)) Mbps PHY)
        IPv6 Mode: \(s.currentIPv6Mode ?? "Unknown") | MTU: \(s.currentMTU.map(String.init) ?? "Unknown") | Constrained: \(s.isConstrained) | Captive Portal: \(s.captivePortal ?? false)
        Probe Flags: hasPathMTUBlackhole=\(s.probeResults?.hasPathMTUBlackhole ?? false), hasReducedPathMTU=\(s.probeResults?.hasReducedPathMTU ?? false), hasStaleProxy=\(s.probeResults?.hasStaleProxy ?? false), hasBrokenIPv6=\(s.probeResults?.hasBrokenIPv6 ?? false), encryptedDNSOverrideName=\(s.probeResults?.encryptedDNSOverrideName ?? s.resolver.overlayName ?? "None")
        """
    }

    func solutionLibrarySummary(fixes customFixes: [CatalogFix]? = nil) -> String {
        let list = customFixes ?? OptimizationCatalog.shared.loadFixes()
        return list.map { f in
            let cat = f.category ?? "general"
            let tier = f.effectivePrivilege
            if let opts = f.options, !opts.isEmpty {
                let optLines = opts.map { "    - option_id: \($0.id) [\($0.label)] $ \($0.command)" }.joined(separator: "\n")
                return "• fix_id: \(f.id) | \(f.title) [category: \(cat), tier: \(tier)]\n  \(f.summary)\n\(optLines)"
            }
            return "• fix_id: \(f.id) | \(f.title) [category: \(cat), tier: \(tier)]\n  \(f.summary)\n  $ \(f.command)"
        }.joined(separator: "\n\n")
    }

    func afmAssessmentSummary() -> String {
        guard let a = assessment else {
            return "Assessment: None (not yet evaluated)"
        }
        var lines: [String] = []
        lines.append("Source: \(a.source.rawValue)")
        lines.append("Verdict: \(a.verdict)")
        if let conf = a.confidence {
            lines.append("Confidence: \(conf)")
        }
        for pt in a.evidencePoints {
            lines.append("  • \(pt)")
        }
        if let note = a.note, !note.isEmpty {
            lines.append("Note: \(note)")
        }
        if !triageTrace.isEmpty {
            lines.append("Pipeline Trace (\(triageTrace.count) steps):")
            for step in triageTrace {
                lines.append("  - [\(step.stage)] (\(step.source)): \(step.summary)")
            }
        }
        if a.fixes.isEmpty {
            lines.append("Recommended Fixes: None (no action needed)")
        } else {
            lines.append("Recommended Fixes (\(a.fixes.count)):")
            for rf in a.fixes {
                let opt = rf.recommendedOptionID.map { " (option_id: \($0))" } ?? ""
                lines.append("  - fix_id: \(rf.fix.id)\(opt) — \(rf.why)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func allAuditBundleSummary() -> String {
        """
        === 1. LIVE NETWORK SETTINGS & TELEMETRY ===
        \(networkSettingsSummary())

        === 2. CURRENT DIAGNOSTIC ASSESSMENT ===
        \(afmAssessmentSummary())

        === 3. NETPILOT SOLUTION LIBRARY ===
        \(solutionLibrarySummary())
        """
    }

    func crossModelEvaluationPrompt() -> String {
        let allFixes = OptimizationCatalog.shared.loadFixes()
        let actionable = allFixes.filter { $0.isDiagnostic != true }
        let diagnostics = allFixes.filter { $0.isDiagnostic == true }

        return """
        You are a senior macOS network engineer. Evaluate the live macOS network telemetry below against NetPilot's allowlisted optimization library (schema 2.3.0). Select 0 to 3 exact `fix_id` (and `option_id`, if parameterized) actions—least-invasive first—or explicitly recommend **no action** if the connection is already healthy. Treat `isBenignExpectedOverlay=true` as normal intentional user VPN/encrypted DNS software.

        ## Live macOS Telemetry & Probes
        \(networkSettingsSummary())

        ## Available Allowlisted Library & Options
        ### Actionable Fixes
        \(solutionLibrarySummary(fixes: actionable))

        ### Read-Only Diagnostics
        \(solutionLibrarySummary(fixes: diagnostics))

        ## Current On-Device NetPilot Output (For Comparison)
        \(afmAssessmentSummary())

        ## Requested Output Format
        1. **Independent Root-Cause Verdict**: Grounded in the exact telemetry numbers and probe flags above.
        2. **Recommended Fixes (0–3)**: Exact `fix_id` + `option_id` picks from the actionable library (least-invasive first), or "None (no action needed)".
        3. **Comparison with On-Device NetPilot**: Explain where you agree or disagree with NetPilot's assessment and recommendations.
        """
    }
}

// MARK: - Native NSMenu Bar (Instant Traffic Light & Trends)

@MainActor
final class EditMenuPruner: NSObject, NSMenuDelegate {
    private let allowlist: Set<String> = [
        "Copy Network Summary",
        "Copy Solution Library",
        "Copy Full Audit Bundle",
        "Copy Evaluation Prompt",
        "Copy Recent JSONL Logs",
        "Copy Debug Info",
        "Copy Interface"
    ]

    func menuWillOpen(_ menu: NSMenu) {
        prune(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        prune(menu)
    }

    func prune(_ menu: NSMenu) {
        for item in menu.items where !item.isSeparatorItem {
            item.isHidden = !allowlist.contains(item.title)
        }
        var seenVisibleItem = false
        var lastWasSeparator = false
        for item in menu.items {
            if item.isSeparatorItem {
                if !seenVisibleItem || lastWasSeparator {
                    item.isHidden = true
                } else {
                    item.isHidden = false
                    lastWasSeparator = true
                }
            } else if !item.isHidden {
                seenVisibleItem = true
                lastWasSeparator = false
            }
        }
        if let lastVisibleSep = menu.items.last(where: { !$0.isHidden }), lastVisibleSep.isSeparatorItem {
            lastVisibleSep.isHidden = true
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, CLLocationManagerDelegate {
    var statusItem: NSStatusItem?
    var menu: NSMenu!
    let vm = AppViewModel()
    private let locationManager = CLLocationManager()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !vm.showMenuBarIcon
    }

    func setMenuBarIconVisible(_ visible: Bool) {
        vm.showMenuBarIcon = visible
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.autosaveName = "computer.netpilot.statusItem"
                item.behavior = [.removalAllowed]
                item.menu = menu
                statusItem = item
            }
            statusItem?.isVisible = true
            updateStatusItemAppearance()
        } else {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        locationManager.delegate = self
        vm.locationAuthStatus = locationManager.authorizationStatus
        vm.onRequestLocationAuth = { [weak self] in
            self?.requestLocationAccess()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            if self.locationManager.authorizationStatus == .notDetermined {
                self.requestLocationAccess()
            }
        }

        menu = NSMenu()
        menu.delegate = self

        if vm.showMenuBarIcon {
            setMenuBarIconVisible(true)
        }

        vm.onSnapshotUpdated = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        updateStatusItemAppearance()

        // Run session start + hydrate revert keys + launch refresh AFTER Location Services authorization request has been initiated.
        Task { @MainActor [weak self] in
            guard let self else { return }
            NetPilotLogger.shared.logSessionStart(locationAuth: locationAuthString(self.locationManager.authorizationStatus))
            if self.locationManager.authorizationStatus == .notDetermined {
                self.locationManager.requestWhenInUseAuthorization()
            }
            self.vm.capturedRevertKeys = await RevertStateStore.shared.storedCompositeKeys()
            await self.vm.loadPersistedFeed()
            await self.vm.refresh(.launch)
            self.updateStatusItemAppearance()
        }

        enforceCleanMenuBar()
        installTextFieldShortcutMonitor()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.enforceCleanMenuBar()
            for window in NSApp.windows {
                if window.tabGroup?.isTabBarVisible == true {
                    window.toggleTabBar(nil)
                }
                window.tabbingMode = .disallowed
            }
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { !($0 is NSPanel) }) {
                window.standardWindowButton(.zoomButton)?.isHidden = true
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                window.collectionBehavior.insert(.fullScreenNone)
                window.styleMask.insert(.resizable)
                window.center()
                window.makeKeyAndOrderFront(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            self.enforceCleanMenuBar()
        }

        vm.onPollingContextChanged = { [weak self] in
            self?.rescheduleHeartbeatTimer(reason: "vm_state")
        }
        setupAdaptiveObserversAndPathMonitor()
        rescheduleHeartbeatTimer(reason: "launch")
    }

    private var heartbeatTimer: Timer?
    private var isDisplayAsleep: Bool = false
    private var lastLoggedPollingState: (PollingMode, TimeInterval?)?
    private var pathMonitor: NWPathMonitor?
    private var lastPathFingerprint: NetworkPathFingerprint?
    private var pathDebounceWork: DispatchWorkItem?
    private var wakeCatchUpWork: DispatchWorkItem?
    private let pathQueue = DispatchQueue(label: "com.netpilot.path-monitor", qos: .utility)

    private static func isOnBatteryPower() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String? else {
            return false
        }
        return type == kIOPSBatteryPowerValue
    }

    private func currentPollingContext() -> PollingContext {
        let mainWindow = NSApp.windows.first(where: { !($0 is NSPanel) })
        let windowVisible = mainWindow.map {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
        } ?? false
        let isBusy = vm.phase != .idle || vm.isAskingAFM || vm.isConnectingNetwork || vm.isRunningNetworkQuality
        let sinceInteractive = vm.lastInteractiveActionAt.map { Date().timeIntervalSince($0) }
        return PollingContext(
            isDisplayAsleep: isDisplayAsleep,
            isAppActive: NSApp.isActive,
            isWindowVisible: windowVisible,
            isOnBattery: Self.isOnBatteryPower(),
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isBusy: isBusy,
            secondsSinceInteractiveAction: sinceInteractive
        )
    }

    private func rescheduleHeartbeatTimer(reason: String) {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil

        let ctx = currentPollingContext()
        let decision = AdaptivePollingPolicy.decide(ctx)
        vm.pollingMode = decision.mode
        vm.pollingIntervalSeconds = decision.intervalSeconds

        if lastLoggedPollingState?.0 != decision.mode || lastLoggedPollingState?.1 != decision.intervalSeconds {
            lastLoggedPollingState = (decision.mode, decision.intervalSeconds)
            NetPilotLogger.shared.logDataEvent(
                category: .lifecycle,
                event: "polling_mode_changed",
                payload: [
                    "reason": reason,
                    "mode": decision.mode.rawValue,
                    "interval_s": decision.intervalSeconds ?? -1,
                    "tolerance_s": decision.toleranceSeconds,
                    "app_active": ctx.isAppActive,
                    "window_visible": ctx.isWindowVisible,
                    "on_battery": ctx.isOnBattery,
                    "low_power": ctx.isLowPowerMode,
                    "display_asleep": ctx.isDisplayAsleep
                ]
            )
        }

        guard let interval = decision.intervalSeconds else { return }
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                await self.vm.refresh(.periodic)
                self.updateStatusItemAppearance()
                self.rescheduleHeartbeatTimer(reason: "tick")
            }
        }
        t.tolerance = decision.toleranceSeconds
        RunLoop.main.add(t, forMode: .common)
        heartbeatTimer = t
    }

    private let editMenuPruner = EditMenuPruner()
    private var keyMonitor: Any?
    private var lastMenuBarSignature: String?

    private func installTextFieldShortcutMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.keyWindow?.firstResponder is NSTextView else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags.contains(.command), !flags.contains(.option), !flags.contains(.control) else { return event }
            let hasShift = flags.contains(.shift)
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c" where !hasShift:
                NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                return nil
            case "v" where !hasShift:
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                return nil
            case "x" where !hasShift:
                NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                return nil
            case "a" where !hasShift:
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                return nil
            case "z" where !hasShift:
                NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                return nil
            case "z" where hasShift:
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                return nil
            default:
                return event
            }
        }
    }

    private func enforceCleanMenuBar() {
        guard let mainMenu = NSApp.mainMenu else { return }
        let allowedTopLevelTitles: Set<String> = ["Edit", "Network", "Help"]
        for (index, item) in mainMenu.items.enumerated() {
            if index == 0 {
                item.isHidden = false
                continue
            }
            item.isHidden = !allowedTopLevelTitles.contains(item.title)
            if item.title == "Edit", let submenu = item.submenu {
                if submenu.delegate !== editMenuPruner {
                    submenu.delegate = editMenuPruner
                }
                editMenuPruner.prune(submenu)
            }
        }
        let visibleTop = mainMenu.items.filter { !$0.isHidden }.map(\.title)
        let visibleEdit = mainMenu.items.first(where: { $0.title == "Edit" })?.submenu?.items
            .filter { !$0.isHidden && !$0.isSeparatorItem }
            .map(\.title) ?? []
        let sig = "\(visibleTop.joined(separator: ","))|\(visibleEdit.joined(separator: ","))|\(vm.showMenuBarIcon)"
        if sig != lastMenuBarSignature {
            lastMenuBarSignature = sig
            NetPilotLogger.shared.logDataEvent(
                category: .lifecycle,
                event: "menu_bar_enforced",
                payload: [
                    "visible_top_menus": visibleTop,
                    "visible_edit_items": visibleEdit,
                    "show_menu_bar_icon": vm.showMenuBarIcon
                ]
            )
        }
    }

    private func setupAdaptiveObserversAndPathMonitor() {
        let nc = NotificationCenter.default
        let wnc = NSWorkspace.shared.notificationCenter

        for name in [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification,
            NSWindow.didBecomeKeyNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange
        ] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let noteName = note.name
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if noteName == NSApplication.didBecomeActiveNotification || noteName == NSWindow.didBecomeKeyNotification {
                        self.enforceCleanMenuBar()
                    }
                    if noteName == NSApplication.didBecomeActiveNotification || noteName == NSWindow.didDeminiaturizeNotification {
                        let sinceInteractive = self.vm.lastInteractiveActionAt.map { Date().timeIntervalSince($0) }
                        if AdaptivePollingPolicy.shouldTriggerCatchUpOnFocus(
                            lastSnapshotAt: self.vm.lastSnapshotAt,
                            secondsSinceInteractiveAction: sinceInteractive
                        ) {
                            await self.vm.refresh(.periodic)
                        }
                    }
                    self.rescheduleHeartbeatTimer(reason: noteName.rawValue)
                }
            }
        }

        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isDisplayAsleep = true
                    self.wakeCatchUpWork?.cancel()
                    self.rescheduleHeartbeatTimer(reason: "sleep")
                }
            }
        }

        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isDisplayAsleep = false
                    self.rescheduleHeartbeatTimer(reason: "wake")
                    self.wakeCatchUpWork?.cancel()
                    let work = DispatchWorkItem { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, !self.isDisplayAsleep else { return }
                            await self.vm.refresh(.periodic)
                            self.rescheduleHeartbeatTimer(reason: "wake_catchup")
                        }
                    }
                    self.wakeCatchUpWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
                }
            }
        }

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let fp = NetworkPathFingerprint(
                status: "\(path.status)",
                interfaceNames: path.availableInterfaces.map(\.name).sorted(),
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.lastPathFingerprint == nil {
                    self.lastPathFingerprint = fp
                    return
                }
                guard fp != self.lastPathFingerprint, !self.isDisplayAsleep else { return }
                self.lastPathFingerprint = fp
                self.pathDebounceWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isDisplayAsleep else { return }
                        NetPilotLogger.shared.logDataEvent(
                            category: .telemetry,
                            event: "network_path_changed",
                            payload: [
                                "status": fp.status,
                                "interfaces": fp.interfaceNames,
                                "expensive": fp.isExpensive,
                                "constrained": fp.isConstrained
                            ]
                        )
                        await self.vm.refresh(.periodic)
                        self.rescheduleHeartbeatTimer(reason: "path_changed")
                    }
                }
                self.pathDebounceWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            }
        }
        monitor.start(queue: pathQueue)
        self.pathMonitor = monitor
    }

    @objc func copyNetworkAction() {
        vm.copyToClipboard(vm.networkSettingsSummary())
    }

    @objc func copyNetLibraryAction() {
        vm.copyToClipboard(vm.solutionLibrarySummary())
    }

    @objc func copyAllAction() {
        vm.copyToClipboard(vm.allAuditBundleSummary())
    }

    @objc func copyPromptAction() {
        vm.copyToClipboard(vm.crossModelEvaluationPrompt())
    }

    @objc func copyRecentJSONLAction() {
        let lines = NetPilotLogger.shared.recentDataEvents(limit: 100).joined(separator: "\n")
        vm.copyToClipboard(lines)
    }

    @objc func triggerAskAFM() {
        openMainWindow()
        vm.openLibraryAssistant()
    }

    @objc func copyDebugInfoAction() {
        let ctx = currentPollingContext()
        let visibleTopMenus = (NSApp.mainMenu?.items ?? []).filter { !$0.isHidden }.map(\.title)
        let editMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu
        let visibleEditItems = (editMenu?.items ?? []).filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title)
        let catalogFixes = OptimizationCatalog.shared.loadFixes()
        let promptCount = AFMPromptRegistry.shared.load()?.prompts.count ?? 0

        let smartWiFiSummary: String? = vm.lastWiFiScanAt.map { "lastScanAt=\($0.ISO8601Format())" }
        let libraryAFMSummary: String? = vm.libraryResult.map { res in
            let matches = res.matches.map { "\($0.fix.id)(\($0.recommendedOptionID ?? "default"))" }.joined(separator: ", ")
            return "source=\(res.source), ms=\(Int(res.latencyMs)), usedDossier=\(res.usedDossier), sections=\(res.requestedDossierSections.joined(separator: ",")), matches=[\(matches)], q=\"\(res.question)\", note=\(res.note ?? ""), answer=\(res.answer)"
        }
        let dossierAFMSummary: String? = vm.dossierAnswer.map { res in
            "source=\(res.source), ms=\(Int(res.latencyMs)), sections=\(res.inspectedSections.joined(separator: ",")), q=\"\(res.question)\", note=\(res.note ?? ""), answer=\(res.answer)"
        }
        let lastAppliedFixSummary: String? = vm.lastVerification.map { v in
            let fixID = vm.lastAppliedFix?.id ?? "unknown"
            return "fix=\(fixID), verdict=\(v.verdict), outcome=\(v.outcomeKind), isAFM=\(v.isAFM), delta=\(v.deltaSummary), impact=\(v.summary)"
        }

        let appVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "4.0.0"
        let decision = AdaptivePollingPolicy.decide(ctx)
        let intervalStr = decision.intervalSeconds.map { "\(Int($0))s" } ?? "paused"
        let input = DebugBundleInput(
            appVersion: appVer,
            experienceLevel: vm.experienceLevel.displayName.lowercased(),
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            arch: "arm64",
            afmAvailability: AFMAdvisor.availability,
            afmState: String(describing: vm.afmState),
            pipelinePhase: String(describing: vm.phase),
            locationAuth: locationAuthString(locationManager.authorizationStatus),
            catalogCount: catalogFixes.count,
            catalogSource: "bundle",
            promptCount: promptCount,
            promptSource: "bundle",
            verbosity: NetPilotLogger.shared.verbosity.rawValue,
            redactSensitive: NetPilotLogger.shared.redactSensitive,
            showMenuBarIcon: vm.showMenuBarIcon,
            visibleTopMenus: visibleTopMenus,
            visibleEditItems: visibleEditItems,
            pollingMode: String(describing: vm.pollingMode),
            pollingInterval: intervalStr,
            onBattery: ctx.isOnBattery,
            lowPowerMode: ctx.isLowPowerMode,
            appActive: ctx.isAppActive,
            windowVisible: ctx.isWindowVisible,
            displayAsleep: ctx.isDisplayAsleep,
            lastSnapshotAt: vm.lastSnapshotAt,
            lastEvaluatedAt: vm.lastEvaluatedAt,
            lastWiFiScanAt: vm.lastWiFiScanAt,
            lastLibraryQueryAt: vm.lastLibraryQueryAt,
            lastInteractiveActionAt: vm.lastInteractiveActionAt,
            activeSSID: vm.snapshot.wifi?.ssid,
            networkTelemetrySummary: vm.networkSettingsSummary(),
            assessmentSummary: vm.afmAssessmentSummary(),
            eligibleFixIDs: vm.eligibleFixes.map(\.id),
            capturedRevertKeys: Array(vm.capturedRevertKeys).sorted(),
            smartWiFiSummary: smartWiFiSummary,
            libraryAFMSummary: libraryAFMSummary,
            dossierAFMSummary: dossierAFMSummary,
            lastAppliedFixSummary: lastAppliedFixSummary,
            recentActivityLines: NetPilotLogger.shared.history.suffix(40).map(\.textLine),
            recentJSONLLines: NetPilotLogger.shared.recentDataEvents(limit: 25)
        )

        let text = DebugBundleFormatter.format(input, redact: NetPilotLogger.shared.redactSensitive)
        vm.copyToClipboard(text)
        let kb = String(format: "%.1f", Double(text.utf8.count) / 1024.0)
        let statusMsg = "Copied Debug Info (\(kb) KB)"
        vm.networkIOStatus = statusMsg
        NetPilotLogger.shared.logDataEvent(
            category: .lifecycle,
            event: "debug_info_copied",
            payload: ["chars": text.count, "redacted": NetPilotLogger.shared.redactSensitive]
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            if self.vm.networkIOStatus == statusMsg {
                self.vm.networkIOStatus = "Idle"
            }
        }
    }

    @objc func copyEntireInterfaceAction() {
        if let res = InterfaceSnapshotter.copyMainWindowToPasteboard() {
            let statusMsg = "Copied UI (\(res.pixelWidth)×\(res.pixelHeight))"
            vm.networkIOStatus = statusMsg
            NetPilotLogger.shared.logDataEvent(
                category: .lifecycle,
                event: "interface_screenshot_copied",
                payload: [
                    "pixel_width": res.pixelWidth,
                    "pixel_height": res.pixelHeight,
                    "bytes": res.byteCount,
                    "included_titlebar": res.includedTitlebar,
                    "show_network_details": vm.showNetworkDetails
                ]
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                if self.vm.networkIOStatus == statusMsg {
                    self.vm.networkIOStatus = "Idle"
                }
            }
        } else {
            NSSound.beep()
            NetPilotLogger.shared.log(.warn, .lifecycle, "interface_screenshot_failed")
        }
    }

    private func requestLocationAccess() {
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        manager.stopUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.vm.locationAuthStatus = status
            NetPilotLogger.shared.log(.notice, .lifecycle, fields: [
                LogField("event", "location_auth_changed"), LogField("location_auth", locationAuthString(status)),
            ])
            if status == .authorizedAlways || status == .authorized {
                self.locationManager.stopUpdatingLocation()
                if self.vm.phase == .idle {
                    await self.vm.refresh(.manual)
                } else {
                    try? await Task.sleep(for: .seconds(1.5))
                    await self.vm.refresh(.manual)
                }
            }
        }
    }

    func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let snap = vm.snapshot
        let prev = vm.previousSnapshot

        let iconName: String
        switch snap.grade {
        case .good: iconName = "checkmark.shield.fill"
        case .fair: iconName = "exclamationmark.triangle.fill"
        case .poor: iconName = "xmark.shield.fill"
        case .captive: iconName = "lock.shield.fill"
        case .offline: iconName = "bolt.slash.fill"
        }

        button.image = NSImage(systemSymbolName: iconName, accessibilityDescription: snap.grade.label)

        let trend = calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true, thresholdPct: 25.0, minAbsDelta: 10.0)
        let trendSymbol = trend == .steady ? "" : " \(trend.menuSymbol)"

        if let lat = snap.latencyMs {
            button.title = " \(Int(lat))ms\(trendSymbol)"
        } else {
            button.title = " \(snap.grade.shortLabel)"
        }
        button.toolTip = "NetPilot: \(snap.grade.label) (\(snap.headline))"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let snap = vm.snapshot
        let prev = vm.previousSnapshot

        let statusTitle = "● \(snap.grade.label)"
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        let headlineItem = NSMenuItem(title: snap.headline, action: nil, keyEquivalent: "")
        headlineItem.isEnabled = false
        menu.addItem(headlineItem)

        menu.addItem(NSMenuItem.separator())

        let latTrend = calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true, minAbsDelta: 10.0)
        let lossTrend = calculateTrend(current: snap.lossPct, previous: prev?.lossPct, lowerIsBetter: true, minAbsDelta: 1.0)
        let dnsTrend = calculateTrend(current: snap.dnsSystemMs, previous: prev?.dnsSystemMs, lowerIsBetter: true, minAbsDelta: 8.0)

        let rtt = snap.latencyMs.map { "\(Int($0))ms \(latTrend.menuSymbol)" } ?? "Timeout"
        let loss = snap.lossPct.map { "\(Int($0))% \(lossTrend.menuSymbol)" } ?? "0%"
        let dns = snap.dnsSystemMs.map { "\(Int($0))ms \(dnsTrend.menuSymbol)" } ?? "Timeout"

        let glanceItem = NSMenuItem(title: "Latency: \(rtt) • Loss: \(loss) • DNS: \(dns)", action: nil, keyEquivalent: "")
        glanceItem.isEnabled = false
        menu.addItem(glanceItem)

        let isWired = (snap.activeTarget?.physicalTransport == .ethernet) || (!snap.transport.usesWiFi && snap.transport != .offline)
        let netTitle: String
        if isWired {
            let speedStr = snap.ethernetMetrics?.formattedSpeedAndDuplex ?? "Active"
            let errDelta = snap.ethernetMetrics?.totalErrorDelta ?? 0
            netTitle = errDelta > 0
                ? "Ethernet: \(snap.serviceName) (\(snap.interface)) • \(speedStr) • +\(errDelta) errors"
                : "Ethernet: \(snap.serviceName) (\(snap.interface)) • \(speedStr)"
        } else {
            let sigTrend = calculateRSSITrend(current: snap.wifi?.rssi, previous: prev?.wifi?.rssi)
            netTitle = "Wi-Fi: \(snap.wifi?.displayName ?? "Not connected") • RSSI: \(snap.wifi?.rssi ?? 0) dBm \(sigTrend.menuSymbol) (\(Int(snap.wifi?.txRateMbps ?? 0)) Mbps)"
        }
        let netItem = NSMenuItem(title: netTitle, action: nil, keyEquivalent: "")
        netItem.isEnabled = false
        menu.addItem(netItem)

        menu.addItem(NSMenuItem.separator())

        if let assess = vm.assessment, !assess.fixes.isEmpty {
            let actionHeader = NSMenuItem(title: "Recommended Optimizations:", action: nil, keyEquivalent: "")
            actionHeader.isEnabled = false
            menu.addItem(actionHeader)

            for (idx, ranked) in assess.fixes.enumerated() {
                let fItem = NSMenuItem(
                    title: "\(idx + 1). \(ranked.fix.title)",
                    action: #selector(runFixFromMenu(_:)),
                    keyEquivalent: idx < 9 ? "\(idx + 1)" : ""
                )
                fItem.target = self
                fItem.representedObject = ranked
                menu.addItem(fItem)
            }
            menu.addItem(NSMenuItem.separator())
        }

        let detailsItem = NSMenuItem(title: "Connection Details", action: nil, keyEquivalent: "")
        detailsItem.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        let detailsSub = NSMenu()
        detailsSub.addItem(NSMenuItem(title: "Transport: \(snap.transport.rawValue)", action: nil, keyEquivalent: ""))
        detailsSub.addItem(NSMenuItem(title: "Interface: \(snap.interface) (\(snap.serviceName))", action: nil, keyEquivalent: ""))
        let ipMenuItem = NSMenuItem(title: "Copy Assigned IP: \(snap.ip ?? snap.ipv6 ?? "None")", action: #selector(copyIP), keyEquivalent: "")
        ipMenuItem.target = self
        detailsSub.addItem(ipMenuItem)
        let gwMenuItem = NSMenuItem(title: "Copy Router Gateway: \(snap.router ?? "None")", action: #selector(copyGateway), keyEquivalent: "")
        gwMenuItem.target = self
        detailsSub.addItem(gwMenuItem)
        detailsSub.addItem(NSMenuItem(title: "DNS Servers: \(snap.dnsServers.joined(separator: ", "))", action: nil, keyEquivalent: ""))
        detailsSub.addItem(NSMenuItem.separator())
        let copySummaryItem = NSMenuItem(title: "Copy Network Summary", action: #selector(copyNetworkAction), keyEquivalent: "")
        copySummaryItem.target = self
        detailsSub.addItem(copySummaryItem)
        detailsItem.submenu = detailsSub
        menu.addItem(detailsItem)

        menu.addItem(NSMenuItem.separator())

        let refreshItem = NSMenuItem(title: "Evaluate and Recommend", action: #selector(triggerRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let autoScanItem = NSMenuItem(title: "Scan Nearby Wi-Fi", action: #selector(triggerAutoScan), keyEquivalent: "s")
        autoScanItem.keyEquivalentModifierMask = [.command, .shift]
        autoScanItem.target = self
        menu.addItem(autoScanItem)

        let askAFMItem = NSMenuItem(title: "Ask AFM...", action: #selector(triggerAskAFM), keyEquivalent: "k")
        askAFMItem.target = self
        menu.addItem(askAFMItem)

        let openItem = NSMenuItem(title: "Open NetPilot Dashboard", action: #selector(openMainWindow), keyEquivalent: "d")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit NetPilot", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc func runFixFromMenu(_ sender: NSMenuItem) {
        if let ranked = sender.representedObject as? RankedFix {
            Task {
                await vm.applyFix(ranked.fix, optionID: ranked.recommendedOptionID)
                self.updateStatusItemAppearance()
            }
        }
    }

    @objc func triggerRefresh() {
        Task {
            await vm.refresh(.manual)
            self.updateStatusItemAppearance()
        }
    }

    @objc func triggerAutoScan() {
        Task {
            openMainWindow()
            await vm.scanAndRankNetworks()
        }
    }

    @objc func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    @objc func copyIP() {
        if let ip = vm.snapshot.ip ?? vm.snapshot.ipv6 {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ip, forType: .string)
        }
    }

    @objc func copyGateway() {
        if let router = vm.snapshot.router {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(router, forType: .string)
        }
    }

    @objc func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Main Window View

struct MainWindowView: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            // Zone 2: Control Strip
            HStack(alignment: .center, spacing: 10) {
                Text({
                    let isWired = (vm.snapshot.activeTarget?.physicalTransport == .ethernet)
                        || (!vm.snapshot.transport.usesWiFi && vm.snapshot.transport != .offline)
                    if isWired {
                        return vm.experienceLevel == .beginner ? "Ethernet" : "\(vm.snapshot.serviceName) (\(vm.snapshot.interface))"
                    }
                    let rawName = vm.snapshot.displayNetworkLabel
                    let locStatus = vm.locationAuthStatus
                    let isWiFiOrVPN = vm.snapshot.transport.usesWiFi
                    let isRedacted = isWiFiOrVPN && rawName == "Wi-Fi" && (locStatus == .notDetermined || locStatus == .denied || locStatus == .restricted)
                    let name = isRedacted
                        ? "redacted (allow location services for SSID names)"
                        : rawName
                    if let wifi = vm.snapshot.wifi {
                        if vm.experienceLevel == .professional, wifi.channel > 0, !wifi.band.isEmpty {
                            return "\(name) (\(wifi.band), ch \(wifi.channel))"
                        }
                        return name
                    }
                    return name
                }())
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

                if vm.experienceLevel.showsDossierButton {
                    SSIDInfoButton(vm: vm)
                }

                Spacer()

                if vm.experienceLevel.showsTelemetryStatusPill {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down.circle.fill")
                                .foregroundStyle(vm.networkIOStatus == "Idle" ? Color.secondary.opacity(0.6) : Color.blue)
                            Text("Net: \(vm.networkIOStatus)")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(vm.networkIOStatus == "Idle" ? .secondary : .primary)
                        .help("Polling: \(vm.pollingMode.displayLabel) (\(vm.pollingIntervalSeconds.map { "\(Int($0))s" } ?? "Paused"))")

                        Text("•").foregroundStyle(.tertiary)

                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(vm.afmState.isBusy ? Color.purple : Color.green)
                            Text("AFM: \(vm.afmState.label)")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(vm.afmState.isBusy ? .primary : .secondary)
                        .onTapGesture { vm.openLibraryAssistant() }

                        InfoPopoverButton(
                            topic: ContextualHelpCatalog.telemetryAndAFMHelp(
                                snapshot: vm.snapshot,
                                pollingMode: vm.pollingMode,
                                pollingIntervalSeconds: vm.pollingIntervalSeconds,
                                afmStateLabel: vm.afmState.label,
                                loadSummary: vm.networkIOStatus,
                                level: vm.experienceLevel
                            ),
                            accessibilityLabel: "Telemetry, polling, and on-device AFM details"
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Zone 3: Pinned Live Dashboard (Non-Scrolling)
            VStack(alignment: .leading, spacing: 10) {
                MetricsGrid(
                    snap: vm.snapshot,
                    prev: vm.previousSnapshot,
                    isRefreshing: vm.isChecking,
                    isScanning: vm.isScanningNetworks,
                    experienceLevel: vm.experienceLevel
                )

                StatusGlanceCard(snap: vm.snapshot, liveLoad: vm.liveLoad, experienceLevel: vm.experienceLevel, isInitializing: vm.lastSnapshotAt == nil)
                    .task {
                        while !Task.isCancelled {
                            vm.updateLiveLoad()
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                PinnedPacketPathStrip(vm: vm)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            // Zone 5: Scrollable Lower Pane + Siri-Style Pull-Down Drawer
            ZStack(alignment: .top) {
                switch vm.selectedTab {
                case .feed:
                    ActivityFeedTabView(vm: vm)
                case .systemInfo:
                    SystemInfoTabView(vm: vm)
                case .library:
                    SolutionsLibraryTabView(vm: vm)
                }

                if let drawer = vm.activeDrawer {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.18)) {
                                vm.dismissDrawer()
                            }
                        }

                    DashboardPullDownDrawer(vm: vm, content: drawer)
                        .padding(.horizontal, 24)
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(10)
                }
            }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 740, idealWidth: 840, minHeight: 560)
        .preferredColorScheme(vm.isDarkMode ? .dark : .light)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowChromeConfigurator())
        .overlay(alignment: .bottomTrailing) {
            WindowResizeGrip()
        }
        .sheet(isPresented: $vm.showAboutSheet) {
            AboutNetPilotSheet()
        }
        .sheet(isPresented: $vm.showLogSheet) {
            ActivityLogView(model: vm.logModel) {
                NSApp.sendAction(#selector(AppDelegate.copyDebugInfoAction), to: nil, from: nil)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        vm.cycleExperienceLevelFromLogo()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(vm.experienceLevel.brandWordmark)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                            .frame(minWidth: 68, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to switch between netpilot (Simple) and NETPILOT (Pro)")
                .accessibilityLabel("NetPilot view mode: \(vm.experienceLevel.displayName)")

                ExperienceLevelInfoButton(vm: vm)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: {
                    Task { await vm.runNetworkQualityTest(sequential: false) }
                }) {
                    ZStack {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 12, weight: .semibold))
                            .opacity(vm.isRunningNetworkQuality ? 0 : 1)
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .opacity(vm.isRunningNetworkQuality ? 1 : 0)
                    }
                    .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Speed & RPM Test")
                .help("Run Speed & Responsiveness (Bufferbloat) Test")
                .disabled(vm.isRunningNetworkQuality || vm.isChecking || vm.isScanningNetworks)

                Button(action: {
                    Task { await vm.scanAndRankNetworks() }
                }) {
                    ZStack {
                        Image(systemName: "wifi")
                            .font(.system(size: 12, weight: .semibold))
                            .opacity(vm.isScanningNetworks ? 0 : 1)
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .opacity(vm.isScanningNetworks ? 1 : 0)
                    }
                    .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Scan Wi-Fi")
                .help("Scan Nearby Wi-Fi Networks & Rank Best Options (⇧⌘S)")
                .disabled(vm.isScanningNetworks || vm.isChecking || vm.isRunningNetworkQuality)

                Button(action: {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        vm.toggleAskAFMDrawer()
                    }
                }) {
                    ZStack {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(vm.activeDrawer == .askAFM ? Color.accentColor : Color.primary)
                            .opacity(vm.isQueryingLibrary ? 0 : 1)
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .opacity(vm.isQueryingLibrary ? 1 : 0)
                    }
                    .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Ask AFM")
                .help("Ask on-device Apple Foundation Model about your network or solutions (⌘K)")

                Button(action: {
                    Task { await vm.refresh(.manual) }
                }) {
                    ZStack {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                            .opacity(vm.isChecking ? 0 : 1)
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                            .opacity(vm.isChecking ? 1 : 0)
                    }
                    .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Refresh")
                .help("Refresh Live Metrics & Evaluate Connection Health (⌘R)")
                .disabled(vm.isChecking || vm.isScanningNetworks || vm.isRunningNetworkQuality)

                Button(action: {
                    vm.toggleDayNightMode()
                }) {
                    Image(systemName: vm.isDarkMode ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Toggle Day and Night Mode")
                .help(vm.isDarkMode ? "Switch to Day (Light) Mode" : "Switch to Night (Dark) Mode")
            }
        }
    }
}

// MARK: - 1. Status Glance Card

struct ExperienceLevelSlider: View {
    @Binding var selection: ExperienceLevel

    var body: some View {
        HStack(spacing: 12) {
            Text("View")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Slider(
                value: Binding(
                    get: { Double(selection.rawValue) },
                    set: { newVal in
                        let rounded = Int(newVal.rounded())
                        if let lvl = ExperienceLevel(rawValue: rounded), lvl != selection {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selection = lvl
                            }
                        }
                    }
                ),
                in: 0...2,
                step: 1
            )
            .controlSize(.small)
            .frame(width: 150)

            HStack(spacing: 10) {
                ForEach(ExperienceLevel.allCases, id: \.rawValue) { level in
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selection = level
                        }
                    }) {
                        Text(level.displayName)
                            .font(.system(size: 11, weight: selection == level ? .semibold : .regular))
                            .foregroundStyle(selection == level ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            Text(selection.shortSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .help(selection.shortSubtitle)
    }
}

struct PinnedPacketPathStrip: View {
    @Bindable var vm: AppViewModel
    @State private var copiedContext: Bool = false

    var body: some View {
        let isFeedActive = (vm.selectedTab == .feed)
        HStack(spacing: 4) {
            Button(action: {
                vm.selectedTab = .feed
                vm.selectedTopologyHop = nil
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "house.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text("Your Connection")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isFeedActive ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isFeedActive ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.10), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Show Activity Feed (\(vm.feedItems.count) events)")

            Text("[")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)

            let isSysInfo = (vm.selectedTab == .systemInfo)
            Button(action: {
                if isSysInfo {
                    vm.selectedTab = .feed
                    vm.selectedTopologyHop = nil
                } else {
                    vm.selectedTab = .systemInfo
                    vm.selectedTopologyHop = nil
                    Task { await vm.loadDossier() }
                }
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 10, weight: .medium))
                    Text("System Info")
                        .font(.system(size: 11, weight: isSysInfo ? .semibold : .medium))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isSysInfo ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(isSysInfo ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Inspect Network Dossier, System Information (.spx), and Ask AFM about System Info")

            Text("|")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.tertiary)

            ForEach(Array(PacketPathHop.allCases.enumerated()), id: \.element.id) { idx, hop in
                let status = PacketPathHop.healthStatus(for: hop, snapshot: vm.snapshot, signals: vm.activeSignals)
                let dotColor: Color = switch status {
                case .good: .green
                case .fair: .orange
                case .poor: .red
                case .unknown: .secondary
                }
                let isSelectedHop = (vm.selectedTab == .library && vm.selectedTopologyHop == hop)
                let isWarning = (status == .fair || status == .poor)

                Button(action: {
                    if isSelectedHop {
                        vm.selectedTab = .feed
                        vm.selectedTopologyHop = nil
                    } else {
                        vm.selectedTopologyHop = hop
                        vm.selectedTab = .library
                        vm.librarySearchText = ""
                    }
                }) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                        Image(systemName: hop.iconName)
                            .font(.system(size: 10, weight: .medium))
                        Text(hop.label(for: vm.experienceLevel))
                            .font(.system(size: 11, weight: (isSelectedHop || isWarning) ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isSelectedHop ? Color.accentColor.opacity(0.14) : (isWarning ? dotColor.opacity(0.12) : Color.primary.opacity(0.04)))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(isSelectedHop ? Color.accentColor.opacity(0.75) : (isWarning ? dotColor.opacity(0.45) : Color.primary.opacity(0.08)), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("\(hop.label(for: vm.experienceLevel)) — Click to view solutions for this hop")

                if idx < PacketPathHop.allCases.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            Text("]")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)

            PacketPathHelpButton(vm: vm)

            Spacer()

            HStack(spacing: 10) {
                if vm.selectedTab == .feed {
                    Menu {
                        ForEach(FeedCategory.allCases) { cat in
                            Button(action: { vm.feedFilter = cat }) {
                                HStack {
                                    Text(cat.displayName)
                                    if vm.feedFilter == cat {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Clear Feed") {
                            vm.clearFeed()
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(vm.feedFilter != .all ? Color.accentColor : Color.secondary.opacity(0.8))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Filter Activity Feed")
                }

                Button(action: {
                    let text = buildContextCopyText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copiedContext = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedContext = false
                    }
                }) {
                    Image(systemName: copiedContext ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(copiedContext ? Color.green : Color.secondary.opacity(0.85))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.borderless)
                .help(copyHelpText)
            }
        }
        .frame(height: 28)
    }

    private var copyHelpText: String {
        switch vm.selectedTab {
        case .feed:
            return vm.feedFilter == .all ? "Copy Activity Feed" : "Copy Filtered Activity Feed (\(vm.feedFilter.displayName))"
        case .systemInfo:
            return "Copy System Info Dossier"
        case .library:
            let hop = vm.selectedTopologyHop ?? .localDevice
            return "Copy \(hop.label(for: vm.experienceLevel)) Solutions"
        }
    }

    private func buildContextCopyText() -> String {
        switch vm.selectedTab {
        case .feed:
            let items = (vm.feedFilter == .all ? vm.feedItems : vm.feedItems.filter { $0.category == vm.feedFilter }).prefix(25)
            let lines = items.map { "[\($0.category.displayName)] \($0.title)" }
            return ([vm.networkSettingsSummary()] + lines).joined(separator: "\n")
        case .systemInfo:
            return vm.dossier?.formattedText(redact: vm.redactDossier) ?? "System Info Dossier not loaded."
        case .library:
            let hop = vm.selectedTopologyHop ?? .localDevice
            let fixes = PacketPathHop.fixes(for: hop, from: OptimizationCatalog.shared.loadFixes(), searchText: vm.librarySearchText)
            return fixes.map { f in
                if vm.experienceLevel == .professional {
                    return "• \(f.title) (\(f.id)) [\(f.effectivePrivilege)]\n  \(f.summary)\n  $ \(f.command)"
                }
                return "• \(f.title)\n  \(f.summary)"
            }.joined(separator: "\n")
        }
    }
}

private struct PacketPathHelpButton: View {
    @Bindable var vm: AppViewModel
    @State private var showInfo: Bool = false

    var body: some View {
        Button(action: { showInfo.toggle() }) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.8))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Packet path hop details")
        .help("Show what each packet-path hop tests")
        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("5-Hop Packet Path")
                    .font(.system(size: 13, weight: .semibold))
                ForEach(ContextualHelpCatalog.packetPathHelp(snapshot: vm.snapshot, signals: vm.activeSignals, level: vm.experienceLevel), id: \.hop.id) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(item.status == .good ? Color.green : (item.status == .fair ? Color.orange : Color.red))
                            .frame(width: 7, height: 7)
                            .padding(.top, 4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(item.description)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Solutions →") {
                            vm.selectedTopologyHop = item.hop
                            vm.selectedTab = .library
                            vm.librarySearchText = ""
                            showInfo = false
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 10.5, weight: .medium))
                    }
                }
            }
            .padding(14)
            .frame(width: 380, alignment: .leading)
        }
    }
}

struct StatusGlanceCard: View {
    let snap: HealthSnapshot
    var liveLoad: NetworkLoadSample? = nil
    var experienceLevel: ExperienceLevel = .professional
    var isInitializing: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    var statusSymbol: String {
        if isInitializing { return "hourglass" }
        switch snap.grade {
        case .good: return "checkmark.circle.fill"
        case .fair: return "exclamationmark.triangle.fill"
        case .poor: return "xmark.circle.fill"
        case .captive: return "lock.circle.fill"
        case .offline: return "bolt.slash.circle.fill"
        }
    }

    var statusColor: Color {
        if isInitializing { return .secondary }
        switch snap.grade {
        case .good: return .green
        case .fair: return colorScheme == .dark ? .yellow : Color(red: 0.80, green: 0.62, blue: 0.0)
        case .poor: return .red
        case .offline: return .red
        case .captive: return .blue
        }
    }

    private var bannerFill: Color {
        if isInitializing { return Color.secondary.opacity(0.14) }
        switch snap.grade {
        case .good: return Color.green.opacity(0.18)
        case .fair: return Color.yellow.opacity(colorScheme == .dark ? 0.22 : 0.28)
        case .poor: return Color.red.opacity(0.20)
        case .offline: return Color.red.opacity(0.18)
        case .captive: return Color.blue.opacity(0.16)
        }
    }

    private var bannerBorder: Color {
        if isInitializing { return Color.secondary.opacity(0.30) }
        switch snap.grade {
        case .good: return Color.green.opacity(0.38)
        case .fair: return Color.yellow.opacity(0.55)
        case .poor: return Color.red.opacity(0.42)
        case .offline: return Color.red.opacity(0.38)
        case .captive: return Color.blue.opacity(0.36)
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: statusSymbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(statusColor)
                .font(.system(size: 24))

            VStack(alignment: .leading, spacing: 3) {
                Text(isInitializing ? "Initializing" : snap.grade.label)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(isInitializing ? "Checking live network telemetry..." : (experienceLevel == .beginner ? QualitativeMetricsFormatter.friendlyHeadline(for: snap) : snap.headline))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.75))
                    .lineSpacing(2)
            }
            Spacer()
            if let liveLoad {
                let loadColor: Color = switch liveLoad.grade {
                case .good: .green
                case .fair: colorScheme == .dark ? .yellow : Color(red: 0.80, green: 0.62, blue: 0.0)
                default: .red
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(loadColor)
                        .frame(width: 7, height: 7)
                    Text(String(format: "Load: %@ (↓%.1f ↑%.1f Mbps)", liveLoad.level, liveLoad.rxMbps, liveLoad.txMbps))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }
            let latStatus: MetricStatus = (snap.latencyMs ?? 999) < 60 ? .good : ((snap.latencyMs ?? 999) <= 150 ? .fair : .poor)
            let lossStatus: MetricStatus = (snap.lossPct ?? 0) == 0 ? .good : ((snap.lossPct ?? 0) <= 3 ? .fair : .poor)
            let dnsCutoff = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: snap.latencyMs)
            let dnsStatus: MetricStatus = (snap.dnsSystemMs ?? 999) <= dnsCutoff ? .good : ((snap.dnsSystemMs ?? 999) <= 250 ? .fair : .poor)
            let sigStatus: MetricStatus = {
                if let w = snap.wifi {
                    return w.rssi >= -65 ? .good : (w.rssi >= -75 ? .fair : .poor)
                }
                return snap.grade == .good ? .good : (snap.grade == .fair ? .fair : .poor)
            }()
            let statuses = [latStatus, lossStatus, dnsStatus, sigStatus]
            let greenCount = statuses.filter { $0 == .good }.count
            let yellowCount = statuses.filter { $0 == .fair }.count
            let redCount = statuses.filter { $0 == .poor }.count
            HStack(spacing: 4) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text("\(greenCount)")
                if yellowCount > 0 {
                    Circle().fill(colorScheme == .dark ? Color.yellow : Color(red: 0.80, green: 0.62, blue: 0.0)).frame(width: 7, height: 7)
                    Text("\(yellowCount)")
                }
                if redCount > 0 {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("\(redCount)")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06))
            .clipShape(Capsule())
            .help("Stoplight sum across Latency, Packet Loss, DNS Lookup, and Signal/Link")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(bannerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(bannerBorder, lineWidth: 1)
        )
    }
}

// MARK: - 2. Metrics Grid (Pure Native Telemetry — Zero AI Tooltip Gimmicks)

struct MetricsGrid: View {
    let snap: HealthSnapshot
    let prev: HealthSnapshot?
    let isRefreshing: Bool
    let isScanning: Bool
    var experienceLevel: ExperienceLevel = .professional

    var body: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12)
            ],
            spacing: 12
        ) {
            if !experienceLevel.showsNumericMetrics {
                ForEach(QualitativeMetricsFormatter.tiles(for: snap, isScanning: isScanning), id: \.title) { qt in
                    MetricTile(
                        title: qt.title,
                        value: qt.value,
                        unit: "",
                        subtext: qt.subtext,
                        health: qt.health,
                        status: qt.status,
                        trend: .steady,
                        isRefreshing: isRefreshing || isScanning,
                        helpTopic: ContextualHelpCatalog.metricHelp(
                            for: .latency,
                            snapshot: snap,
                            level: experienceLevel
                        )
                    )
                }
            } else {
            MetricTile(
                title: "Latency",
                value: isScanning ? "--" : (snap.latencyMs.map { "\(Int($0))" } ?? "—"),
                unit: isScanning ? "" : "ms",
                subtext: isScanning ? "Paused during scan" : "±\(snap.jitterMs.map { "\(Int($0)) ms" } ?? "0 ms") jitter",
                health: {
                    if isScanning { return 0.5 }
                    guard let ms = snap.latencyMs else { return 0.1 }
                    if ms < 25 { return 1.0 }
                    if ms > 200 { return 0.1 }
                    return max(0.1, 1.0 - ((ms - 25.0) / 175.0) * 0.9)
                }(),
                status: isScanning ? .unknown : HealthGrader.latencyStatus(snap.latencyMs, highLatencyLink: snap.isHighLatencyLink),
                trend: isScanning ? .steady : calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true, thresholdPct: 25.0, minAbsDelta: 10.0),
                isRefreshing: isRefreshing || isScanning
            )
            MetricTile(
                title: "Packet Loss",
                value: isScanning ? "--" : (snap.lossPct.map { "\(Int($0))" } ?? "0"),
                unit: isScanning ? "" : "%",
                subtext: isScanning ? "Paused during scan" : (snap.internetPing?.reachable == true ? "\(snap.internetPing?.sent ?? 3) ICMP probes" : "Unreachable"),
                health: {
                    if isScanning { return 0.5 }
                    let loss = snap.lossPct ?? 0
                    if loss <= 0 { return 1.0 }
                    if loss >= 5 { return 0.1 }
                    return max(0.1, 1.0 - (loss / 5.0) * 0.9)
                }(),
                status: isScanning ? .unknown : HealthGrader.lossStatus(snap.lossPct),
                trend: isScanning ? .steady : calculateTrend(current: snap.lossPct, previous: prev?.lossPct, lowerIsBetter: true, thresholdPct: 25.0),
                isRefreshing: isRefreshing || isScanning
            )
            MetricTile(
                title: "DNS Lookup",
                value: isScanning ? "--" : (snap.dnsSystemMs.map { "\(Int($0))" } ?? "—"),
                unit: isScanning ? "" : "ms",
                subtext: isScanning ? "Paused during scan" : {
                    if let overlay = snap.resolver.overlayName { return overlay }
                    return snap.dnsServers.first ?? "Automatic"
                }(),
                health: {
                    if isScanning { return 0.5 }
                    guard let ms = snap.dnsSystemMs else { return 0.1 }
                    if ms < 15 { return 1.0 }
                    if ms > 150 { return 0.1 }
                    return max(0.1, 1.0 - ((ms - 15.0) / 135.0) * 0.9)
                }(),
                status: isScanning ? .unknown : HealthGrader.dnsStatus(snap.dnsSystemMs, latency: snap.latencyMs),
                trend: isScanning ? .steady : calculateTrend(current: snap.dnsSystemMs, previous: prev?.dnsSystemMs, lowerIsBetter: true, thresholdPct: 25.0, minAbsDelta: 8.0),
                isRefreshing: isRefreshing || isScanning
            )
        // 4th Tile: Wired Ethernet Link Speed & Duplex OR Wi-Fi Signal
            if (snap.activeTarget?.physicalTransport == .ethernet) || (!snap.transport.usesWiFi && snap.ethernetMetrics != nil) {
                let eth = snap.ethernetMetrics
                let errDelta = eth?.totalErrorDelta ?? 0
                MetricTile(
                    title: "Ethernet Link",
                    value: isScanning ? "--" : (eth?.formattedSpeedAndDuplex ?? "Wired"),
                    unit: "",
                    subtext: errDelta > 0 ? "\(snap.interface) · +\(errDelta) errors" : "\(snap.serviceName) (\(snap.interface))",
                    health: (eth?.isActive == true && eth?.duplex != .half) ? 1.0 : 0.3,
                    status: (eth?.isActive == false || eth?.duplex == .half) ? .poor : (errDelta > 0 ? .fair : .good),
                    trend: .steady,
                    isRefreshing: isRefreshing || isScanning
                )
            } else {
                MetricTile(
                    title: "Wi-Fi Signal",
                    value: isScanning ? "--" : "\(snap.wifi?.rssi ?? 0)",
                    unit: isScanning ? "" : "dBm",
                    subtext: isScanning ? "Paused during scan" : "\(Int(snap.wifi?.txRateMbps ?? 0)) Mbps PHY",
                    health: {
                        if isScanning { return 0.5 }
                        guard let rssi = snap.wifi?.rssi, rssi != 0 else { return 0.1 }
                        if rssi >= -55 { return 1.0 }
                        if rssi <= -85 { return 0.1 }
                        return max(0.1, 1.0 - (Double(-55 - rssi) / 30.0) * 0.9)
                    }(),
                    status: isScanning ? .unknown : HealthGrader.signalStatus(snap.wifi?.rssi),
                    trend: isScanning ? .steady : calculateRSSITrend(current: snap.wifi?.rssi, previous: prev?.wifi?.rssi),
                    isRefreshing: isRefreshing || isScanning
                )
            }
            }
        }
    }
}

struct SystemInfoTabView: View {
    @Bindable var vm: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .foregroundStyle(.blue)
                    Text("Network Dossier & System Information")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Toggle("Redact MAC/IP", isOn: $vm.redactDossier)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                    Button("Open .spx") {
                        Task { await vm.openSystemInfoNetwork() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Refresh") {
                        Task { await vm.loadDossier(force: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if vm.isLoadingDossier {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Collecting macOS System Information...")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else if let d = vm.dossier {
                    Text(d.formattedText(redact: vm.redactDossier))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Text("Click Refresh to load the full macOS Network Dossier.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
    }
}

struct DashboardPullDownDrawer: View {
    @Bindable var vm: AppViewModel
    let content: AppViewModel.PullDownDrawerContent
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isPromptFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: headerIcon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.blue)
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: {
                    withAnimation(.easeOut(duration: 0.18)) {
                        vm.dismissDrawer()
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.escape, modifiers: [])
            }

            if case .askAFM = content {
                EmptyView()
            } else {
                ScrollView {
                    switch content {
                    case .helpTopic(let topic):
                        ContextualHelpPopoverView(topic: topic)
                            .padding(-14)
                    case .packetPathGuide:
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(ContextualHelpCatalog.packetPathHelp(snapshot: vm.snapshot, signals: vm.activeSignals, level: vm.experienceLevel), id: \.hop.id) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Circle()
                                        .fill(item.status == .good ? Color.green : (item.status == .fair ? Color.orange : Color.red))
                                        .frame(width: 7, height: 7)
                                        .padding(.top, 4)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.label)
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(item.description)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Solutions →") {
                                        vm.selectedTopologyHop = item.hop
                                        vm.selectedTab = .library
                                        vm.librarySearchText = ""
                                        vm.dismissDrawer()
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: 10.5, weight: .medium))
                                }
                            }
                        }
                    case .askAFM:
                        EmptyView()
                    }
                }
                .frame(maxHeight: 280)

                Divider()
            }

            HStack(spacing: 8) {
                Button(action: { vm.includeDossierInLibraryQuery.toggle() }) {
                    Image(systemName: vm.includeDossierInLibraryQuery ? "plus.circle.fill" : "plus.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(vm.includeDossierInLibraryQuery ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help("Include System Information Dossier")

                TextField("Ask AFM about your network...", text: $vm.libraryQuestion)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isPromptFocused)
                    .onSubmit {
                        Task { await vm.submitLibraryQuery() }
                    }

                Button(action: {
                    Task { await vm.submitLibraryQuery() }
                }) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(vm.libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.4) : Color.accentColor)
                }
                .buttonStyle(.borderless)
                .disabled(vm.libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isQueryingLibrary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06))
            .clipShape(Capsule())
        }
        .padding(14)
        .frame(maxWidth: 520)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(colorScheme == .dark ? 0.35 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .onAppear {
            if case .askAFM = content {
                isPromptFocused = true
            }
        }
    }

    private var headerIcon: String {
        switch content {
        case .askAFM: return "sparkles"
        case .helpTopic: return "info.circle.fill"
        case .packetPathGuide: return "point.3.connected.trianglepath.dotted"
        }
    }

    private var headerTitle: String {
        switch content {
        case .askAFM: return "Ask On-Device AFM"
        case .helpTopic(let topic): return topic.title
        case .packetPathGuide: return "5-Hop Packet Path"
        }
    }
}

struct InfoPopoverButton: View {
    let topic: ContextualHelpTopic
    var accessibilityLabel: String = "Show details"
    @State private var showInfo: Bool = false

    var body: some View {
        Button(action: { showInfo.toggle() }) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.8))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(accessibilityLabel)
        .help("Show details")
        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            ContextualHelpPopoverView(topic: topic)
        }
    }
}

struct ContextualHelpPopoverView: View {
    let topic: ContextualHelpTopic

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)
                Text(topic.title)
                    .font(.system(size: 13, weight: .semibold))
            }

            Text(topic.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let note = topic.liveValueNote, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if !topic.thresholds.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(topic.thresholds.enumerated()), id: \.offset) { _, band in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(band.status == .good ? Color.green : (band.status == .fair ? Color.orange : Color.red))
                                .frame(width: 7, height: 7)
                            Text(band.label)
                                .font(.system(size: 11, weight: .semibold))
                            Text(band.range)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !topic.bullets.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(topic.bullets.enumerated()), id: \.offset) { _, bullet in
                        HStack(alignment: .top, spacing: 5) {
                            Text("•")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)
                            Text(bullet)
                                .font(.system(size: 11))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }
}

struct ExperienceLevelInfoButton: View {
    @Bindable var vm: AppViewModel
    @State private var showInfo: Bool = false

    var body: some View {
        Button(action: { showInfo.toggle() }) {
            Image(systemName: "info.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.8))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("View mode details")
        .help("Inspect or switch NetPilot view mode")
        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                ContextualHelpPopoverView(topic: ContextualHelpCatalog.experienceLevelHelp(current: vm.experienceLevel))
                    .padding(-14)
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ExperienceLevel.allCases, id: \.rawValue) { lvl in
                        Button(action: {
                            vm.experienceLevel = lvl
                            showInfo = false
                        }) {
                            HStack {
                                Text("\(lvl.brandWordmark) · \(lvl.displayName)")
                                    .font(.system(size: 11.5, weight: lvl == vm.experienceLevel ? .semibold : .regular))
                                Spacer()
                                if lvl == vm.experienceLevel {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.blue)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .frame(width: 340, alignment: .leading)
        }
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let unit: String
    let subtext: String
    let health: Double
    let status: MetricStatus
    let trend: ChangeTrend
    let isRefreshing: Bool
    var helpTopic: ContextualHelpTopic? = nil
    var tickerMark: MetricTickerMark? = nil

    var statusColor: Color {
        switch status {
        case .good: return .green
        case .fair: return .yellow
        case .poor: return .red
        case .unknown: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 4) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                if let helpTopic {
                    InfoPopoverButton(topic: helpTopic, accessibilityLabel: "\(title) details")
                }
                Spacer()
                if let ticker = tickerMark {
                    HStack(spacing: 2) {
                        Text(ticker.symbol)
                            .font(.system(size: 10, weight: .bold))
                        if let delta = ticker.deltaLabel, !delta.isEmpty {
                            Text(delta)
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(ticker.direction == .up ? Color.green : (ticker.direction == .down ? Color.red : Color.secondary.opacity(0.45)))
                } else {
                    Image(systemName: trend.sfSymbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(trend.color)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)

                if !unit.isEmpty && value != "—" {
                    Text(unit)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }

            Text(subtext)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HealthGaugeBar(isActive: isRefreshing, tintColor: statusColor, health: health)
                .padding(.top, 2)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

struct HealthGaugeBar: View {
    let isActive: Bool
    let tintColor: Color
    var health: Double = 0.25
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.12))
                    .frame(height: 2)

                if isActive {
                    Capsule()
                        .fill(tintColor)
                        .frame(width: max(geo.size.width * 0.3, 16), height: 2)
                        .offset(x: phase * (geo.size.width * 0.7))
                        .animation(
                            Animation.easeInOut(duration: 0.85).repeatForever(autoreverses: true),
                            value: phase
                        )
                } else {
                    Capsule()
                        .fill(tintColor.opacity(0.6))
                        .frame(width: max(geo.size.width * min(max(health, 0.12), 1.0), 12), height: 2)
                }
            }
        }
        .frame(height: 2)
        .onAppear {
            if isActive { phase = 1.0 }
        }
        .onChange(of: isActive) { _, newValue in
            phase = newValue ? 1.0 : 0.0
        }
    }
}

// MARK: - 3. Diagnostic & Single-Call AFM Synthesis Card

struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.standardWindowButton(.zoomButton)?.isHidden = true
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                window.collectionBehavior.insert(.fullScreenNone)
                window.styleMask.insert(.resizable)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct WindowResizeGrip: View {
    var body: some View {
        Canvas { context, size in
            let color = Color.secondary.opacity(0.38)
            for offset in stride(from: 3.0, through: 9.0, by: 3.0) {
                var path = Path()
                path.move(to: CGPoint(x: size.width - offset, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: size.height - offset))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            }
        }
        .frame(width: 12, height: 12)
        .padding(.trailing, 5)
        .padding(.bottom, 5)
        .allowsHitTesting(false)
    }
}

struct ElapsedAgeBadge: View {
    let since: Date?
    var staleAfterSeconds: TimeInterval = RelativeAgeFormatter.defaultStaleThresholdSeconds
    var isRefreshing: Bool = false
    var onRefresh: (() -> Void)? = nil

    var body: some View {
        if let date = since {
            TimelineView(AdaptiveAgeSchedule(since: date, staleAfterSeconds: staleAfterSeconds)) { context in
                let stale = RelativeAgeFormatter.isStale(since: date, now: context.date, thresholdSeconds: staleAfterSeconds)
                let tint: Color = (stale && onRefresh != nil) ? .orange : .secondary
                HStack(spacing: 4) {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.system(size: 9))
                        Text(RelativeAgeFormatter.string(since: date, now: context.date))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                    }
                    .foregroundStyle(tint)
                    .help("Last updated \(date.formatted(date: .abbreviated, time: .shortened))")

                    if stale, let onRefresh {
                        Button(action: onRefresh) {
                            if isRefreshing {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRefreshing)
                        .help("Data is over 3 minutes old and may be stale — click to refresh")
                    }
                }
            }
        }
    }
}

private struct AdaptiveAgeSchedule: TimelineSchedule {
    let since: Date
    var staleAfterSeconds: TimeInterval = RelativeAgeFormatter.defaultStaleThresholdSeconds

    func entries(from start: Date, mode: Mode) -> Entries {
        Entries(since: since, staleAfterSeconds: staleAfterSeconds, current: start)
    }

    struct Entries: Sequence, IteratorProtocol {
        let since: Date
        let staleAfterSeconds: TimeInterval
        var current: Date
        private var emittedStaleBoundary = false

        mutating func next() -> Date? {
            let result = current
            let elapsed = Swift.max(0, current.timeIntervalSince(since))
            let step: TimeInterval
            if elapsed < 60 {
                step = 1
            } else if elapsed < 3600 {
                step = 30
            } else if elapsed < 86_400 {
                step = 900
            } else {
                step = 3600
            }
            let candidate = current.addingTimeInterval(step)
            let staleDate = since.addingTimeInterval(staleAfterSeconds)
            if !emittedStaleBoundary && current < staleDate && candidate > staleDate {
                emittedStaleBoundary = true
                current = staleDate
            } else {
                current = candidate
            }
            return result
        }
    }
}

struct AFMAssessmentCard: View {
    let assessment: Assessment?
    var trace: [TriageStageTrace] = []
    var isChecking: Bool = false
    var isScanning: Bool = false
    var lastCheckedAt: Date? = nil
    var experienceLevel: ExperienceLevel = .professional
    var onEvaluate: () -> Void = {}
    @State private var showTrace: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                let isAFM = assessment?.source == .afm
                let isFastPath = !isAFM && (assessment?.note?.localizedCaseInsensitiveContains("healthy") == true || assessment?.note?.localizedCaseInsensitiveContains("fast-path") == true)
                Image(systemName: isAFM ? "sparkles" : (isFastPath ? "checkmark.shield" : "cpu"))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isAFM ? Color.purple : (isFastPath ? Color.green : Color.secondary))
                    .font(.system(size: 13, weight: .semibold))

                Text(isAFM ? "Apple Foundation Model" : (isFastPath ? "Healthy Fast-Path" : "Deterministic Rules"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                if let conf = assessment?.confidence, isAFM {
                    Text(conf.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.purple.opacity(0.14))
                        .foregroundStyle(Color.purple)
                        .clipShape(Capsule())
                }

                ElapsedAgeBadge(
                    since: lastCheckedAt,
                    isRefreshing: isChecking,
                    onRefresh: (isChecking || isScanning) ? nil : onEvaluate
                )

                Spacer()

                Button(action: onEvaluate) {
                    HStack(spacing: 5) {
                        if isChecking {
                            ProgressView()
                                .controlSize(.small)
                            Text("Evaluating...")
                        } else {
                            Image(systemName: "sparkles")
                            Text("Evaluate and Recommend")
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("Re-test Wi-Fi, DNS, and internet health, then run AFM evaluation (⌘R)")
                .disabled(isChecking || isScanning)
            }

            Text(assessment?.verdict ?? "Evaluating live telemetry...")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineSpacing(3)

            if let points = assessment?.evidencePoints, !points.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(points, id: \.self) { pt in
                        Text("• \(pt)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let note = assessment?.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if !trace.isEmpty {
                DisclosureGroup("Pipeline Trace (\(trace.count) steps)", isExpanded: $showTrace) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(trace) { step in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(step.stage)
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    Spacer()
                                    Text(step.source)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                                Text(step.summary)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - 4. 1-Click Optimizations Section

struct OptimizationsSection: View {
    let fixes: [RankedFix]
    var snapshot: HealthSnapshot = HealthSnapshot()
    let executingID: String?
    var hasRevertCheck: (CatalogFix, String?) -> Bool = { fix, optID in !fix.resolvedCommand(optionID: optID, revert: true).isEmpty }
    let onApply: (CatalogFix, String?, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Recommended Optimizations")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("\(fixes.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.blue.opacity(0.15))
                    .foregroundStyle(Color.blue)
                    .clipShape(Capsule())
            }

            ForEach(fixes) { rf in
                RankedFixCard(
                    rf: rf,
                    snapshot: snapshot,
                    executingID: executingID,
                    hasRevertCheck: hasRevertCheck,
                    onApply: onApply
                )
            }
        }
    }
}

private struct RankedFixCard: View {
    let rf: RankedFix
    let snapshot: HealthSnapshot
    let executingID: String?
    let hasRevertCheck: (CatalogFix, String?) -> Bool
    let onApply: (CatalogFix, String?, Bool) -> Void
    @State private var selectedOptionID: String

    init(
        rf: RankedFix,
        snapshot: HealthSnapshot,
        executingID: String?,
        hasRevertCheck: @escaping (CatalogFix, String?) -> Bool,
        onApply: @escaping (CatalogFix, String?, Bool) -> Void
    ) {
        self.rf = rf
        self.snapshot = snapshot
        self.executingID = executingID
        self.hasRevertCheck = hasRevertCheck
        self.onApply = onApply
        let initial = rf.recommendedOptionID ?? rf.fix.defaultOptionId ?? rf.fix.options?.first?.id ?? ""
        _selectedOptionID = State(initialValue: initial)
    }

    var body: some View {
        let opts = rf.fix.options ?? []
        let optArg: String? = opts.isEmpty ? nil : selectedOptionID
        let activeOpt = rf.fix.resolvedOption(id: optArg)
        let activeCmd = CommandExecutor.previewSubstitutedCommand(
            rf.fix,
            optionID: optArg,
            revert: false,
            targetService: snapshot.serviceName,
            targetInterface: snapshot.targetInterface
        )
        let hasRevert = hasRevertCheck(rf.fix, optArg)

        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(rf.fix.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)

                Text(rf.why)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)

                if !opts.isEmpty {
                    FixOptionPicker(
                        fixID: rf.fix.id,
                        options: opts,
                        recommendedOptionID: rf.recommendedOptionID,
                        snapshot: snapshot,
                        selectedOptionID: $selectedOptionID
                    )
                    if let detail = activeOpt?.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Text("$ \(activeCmd)")
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                Button(action: { onApply(rf.fix, optArg, false) }) {
                    if executingID == rf.fix.id {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Apply")
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .controlSize(.small)
                .disabled(executingID != nil)

                if hasRevert {
                    Button("Revert") {
                        onApply(rf.fix, optArg, true)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(executingID != nil)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .onChange(of: rf.recommendedOptionID) { _, newVal in
            selectedOptionID = newVal ?? rf.fix.defaultOptionId ?? rf.fix.options?.first?.id ?? ""
        }
    }
}

private struct FixOptionPicker: View {
    let fixID: String
    let options: [NetFixOption]
    let recommendedOptionID: String?
    let snapshot: HealthSnapshot
    @Binding var selectedOptionID: String

    private func label(for opt: NetFixOption, short: Bool) -> String {
        var base = short ? (opt.shortLabel ?? opt.label) : opt.label
        if fixID == "dns_set_resolver" {
            if opt.id == "cloudflare", let ms = snapshot.dnsCloudflareMs {
                base += " · \(Int(ms)) ms"
            } else if opt.id == "google", let ms = snapshot.dnsGoogleMs {
                base += " · \(Int(ms)) ms"
            }
        }
        if opt.id == recommendedOptionID {
            base += " (Recommended)"
        }
        return base
    }

    var body: some View {
        if options.count <= 3 {
            Picker("", selection: $selectedOptionID) {
                ForEach(options) { opt in
                    Text(label(for: opt, short: true)).tag(opt.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } else {
            Picker("", selection: $selectedOptionID) {
                ForEach(options) { opt in
                    Text(label(for: opt, short: false)).tag(opt.id)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 280, alignment: .leading)
        }
    }
}

// MARK: - 5. Verified Measured Impact Card

struct ComparativeDeltaCard: View {
    let deltas: [MetricDelta]
    let impact: String
    var verification: PostFixVerificationResult? = nil
    var lastAppliedFix: CatalogFix? = nil
    var lastAppliedOptionID: String? = nil
    var hasRevert: Bool = false
    var onRevert: ((CatalogFix, String?) -> Void)? = nil
    var onFollowUp: ((CatalogFix) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.green)
                    .font(.system(size: 13, weight: .semibold))

                Text("Verified Measured Impact")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                if let v = verification {
                    let vColor: Color = v.verdict == "keep" ? .green : (v.verdict == "revert" ? .orange : (v.verdict == "followup" ? .blue : .secondary))
                    Text(v.verdict.replacingOccurrences(of: "_", with: " ").capitalized)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(vColor.opacity(0.15))
                        .foregroundStyle(vColor)
                        .clipShape(Capsule())

                    Text(v.isAFM ? "AFM Tradeoff" : "Deterministic")
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((v.isAFM ? Color.purple : Color.secondary).opacity(0.14))
                        .foregroundStyle(v.isAFM ? Color.purple : Color.secondary)
                        .clipShape(Capsule())
                }

                Spacer()
            }

            Text(impact)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineSpacing(2)

            if let v = verification,
               (v.verdict == "revert" && hasRevert && lastAppliedFix != nil) || v.nextFixID != nil {
                HStack(spacing: 8) {
                    if v.verdict == "revert", let applied = lastAppliedFix, hasRevert {
                        Button("Revert Applied Fix") {
                            onRevert?(applied, lastAppliedOptionID)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                    if let followID = v.nextFixID,
                       let followFix = OptimizationCatalog.shared.fix(withID: followID) {
                        Button("Apply Follow-up: \(followFix.title)") {
                            onFollowUp?(followFix)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 16) {
                ForEach(deltas) { d in
                    let isBetter = d.improved == true
                    let isWorse = d.improved == false
                    let arrowSymbol = isBetter ? "arrow.up.right" : (isWorse ? "arrow.down.right" : "minus")
                    let arrowColor = isBetter ? Color.green : (isWorse ? Color.red : Color.secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            Text(d.name)
                                .font(.system(size: 10, weight: .regular))
                                .foregroundStyle(.secondary)
                            Image(systemName: arrowSymbol)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(arrowColor)
                        }
                        Text(d.formatted)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(arrowColor)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

// MARK: - Solution Library Section

private struct LibraryFixRow: View {
    let fix: CatalogFix
    let isRecommended: Bool
    let executingID: String?
    let snapshot: HealthSnapshot
    let rationale: String?
    let recommendedOptionID: String?
    let hasRevert: Bool
    let onApply: (CatalogFix, String?) -> Void
    let onRevert: ((CatalogFix, String?) -> Void)?
    @State private var selectedOptionID: String

    init(
        fix: CatalogFix,
        isRecommended: Bool,
        executingID: String?,
        snapshot: HealthSnapshot,
        rationale: String? = nil,
        recommendedOptionID: String? = nil,
        hasRevert: Bool = false,
        onApply: @escaping (CatalogFix, String?) -> Void,
        onRevert: ((CatalogFix, String?) -> Void)? = nil
    ) {
        self.fix = fix
        self.isRecommended = isRecommended
        self.executingID = executingID
        self.snapshot = snapshot
        self.rationale = rationale
        self.recommendedOptionID = recommendedOptionID
        self.hasRevert = hasRevert
        self.onApply = onApply
        self.onRevert = onRevert
        _selectedOptionID = State(initialValue: recommendedOptionID ?? fix.defaultOptionId ?? fix.options?.first?.id ?? "")
    }

    var body: some View {
        let optArg: String? = (fix.options?.isEmpty == false) ? selectedOptionID : nil
        let activeCmd = CommandExecutor.previewSubstitutedCommand(
            fix,
            optionID: optArg,
            revert: false,
            targetService: snapshot.serviceName,
            targetInterface: snapshot.targetInterface
        )
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(fix.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    InfoPopoverButton(
                        topic: ContextualHelpCatalog.fixHelp(
                            for: fix,
                            hasCapturedRevert: hasRevert,
                            level: .professional
                        ),
                        accessibilityLabel: "\(fix.title) details"
                    )
                    let tier = fix.effectivePrivilege
                    let tierLabel = fix.privilegeTier.badgeLabel
                    let tierColor: Color = tier == "root" ? .orange : (tier == "admin_conditional" ? .yellow : .green)
                    Text(tierLabel)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tierColor.opacity(0.14))
                        .foregroundStyle(tier == "none" ? Color.green : (tier == "root" ? Color.orange : Color.secondary))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .help(fix.authNote ?? tierLabel)
                    if isRecommended {
                        Text("Recommended")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(Color.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(rationale ?? fix.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let opts = fix.options, !opts.isEmpty {
                    FixOptionPicker(
                        fixID: fix.id,
                        options: opts,
                        recommendedOptionID: recommendedOptionID,
                        snapshot: snapshot,
                        selectedOptionID: $selectedOptionID
                    )
                }
                Text("$ \(activeCmd)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Button(action: { onApply(fix, optArg) }) {
                    if executingID == fix.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(fix.isDiagnostic == true ? "Run Probe" : "Apply")
                            .font(.system(size: 11, weight: isRecommended ? .semibold : .medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(isRecommended ? .blue : .secondary)
                .controlSize(.small)
                .disabled(executingID != nil)

                if hasRevert, let onRevert, fix.isDiagnostic != true {
                    Button("Revert") {
                        onRevert(fix, optArg)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(executingID != nil)
                }
            }
        }
        .onChange(of: recommendedOptionID) { _, newValue in
            if let newValue, !newValue.isEmpty {
                selectedOptionID = newValue
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }
}

struct SolutionLibrarySection: View {
    let fixes: [CatalogFix]
    let recommendedIDs: Set<String>
    let executingID: String?
    let vm: AppViewModel
    let onApply: (CatalogFix, String?) -> Void
    @State private var copiedAll: Bool = false
    @State private var expandedCategories: Set<String> = []

    private var groupedFixes: [(category: String, items: [CatalogFix])] {
        let groups = Dictionary(grouping: fixes) { fix in
            (fix.category?.isEmpty == false ? fix.category! : "general").uppercased()
        }
        return groups.keys.sorted().map { key in
            (category: key, items: groups[key] ?? [])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Solution Library")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: {
                    let text = vm.solutionLibrarySummary(fixes: fixes)
                    vm.copyToClipboard(text)
                    copiedAll = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedAll = false
                    }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: copiedAll ? "checkmark" : "doc.on.doc")
                        Text(copiedAll ? "Copied All" : "Copy All")
                    }
                    .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copiedAll ? Color.green : Color.secondary)
                .help("Copy all solutions in the library to clipboard")

                Text("• \(fixes.count) available in \(groupedFixes.count) categories")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            ForEach(groupedFixes, id: \.category) { group in
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { expandedCategories.contains(group.category) },
                        set: { isOpen in
                            if isOpen { expandedCategories.insert(group.category) }
                            else { expandedCategories.remove(group.category) }
                        }
                    )
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(group.items) { fix in
                            LibraryFixRow(
                                fix: fix,
                                isRecommended: recommendedIDs.contains(fix.id),
                                executingID: executingID,
                                snapshot: vm.snapshot,
                                onApply: onApply
                            )
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 8) {
                        Text(group.category)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("\(group.items.count)")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - Inline 2-Call Solution Library Assistant Card

struct NetworkQualityCard: View {
    @Bindable var vm: AppViewModel
    @State private var sequentialMode = false
    @State private var showInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "speedometer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("Responsiveness & Bufferbloat (networkQuality)")
                    .font(.system(size: 13, weight: .semibold))
                Button(action: { showInfo.toggle() }) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("What does networkQuality test?")
                .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("About macOS networkQuality")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Measures real-world responsiveness under load (RPM = round trips per minute while uploading & downloading), not just raw speed.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text("• 800+ RPM (<75 ms): Rock solid for video calls.\n• 200–400 RPM: Noticeable delay during uploads.\n• <200 RPM (300+ ms): Bufferbloat — calls lag when backups/downloads run.\n• Sequential (-s): Tests upload and download separately to isolate which direction lags.")
                            .font(.system(size: 11))
                            .foregroundStyle(.primary)
                        Text("Note: Pauses background DNS/ping polling while running so ~500 MB test traffic never skews DNS latency.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(width: 340)
                }
                ElapsedAgeBadge(
                    since: vm.lastNetworkQualityAt,
                    isRefreshing: vm.isRunningNetworkQuality,
                    onRefresh: { Task { await vm.runNetworkQualityTest(sequential: sequentialMode) } }
                )
                Spacer()
                Toggle("Sequential (-s)", isOn: $sequentialMode)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .help("Run upload and download sequentially (-s) to isolate which direction causes lag")
                Button(action: {
                    Task { await vm.runNetworkQualityTest(sequential: sequentialMode) }
                }) {
                    HStack(spacing: 5) {
                        if vm.isRunningNetworkQuality {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(vm.isRunningNetworkQuality ? "Testing..." : "Run Speed & RPM Test")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(vm.isRunningNetworkQuality || vm.isChecking || vm.isScanningNetworks)
                .help("Runs macOS networkQuality -c on demand (~500 MB real traffic; not run in background)")
            }

            if let res = vm.networkQualityResult {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Downlink")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f Mbps", res.dlThroughputMbps))
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Uplink")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f Mbps", res.ulThroughputMbps))
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Responsiveness")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text("\(res.responsivenessRPM) RPM (\(res.rating))")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                            if let loaded = res.loadedLatencyMs {
                                Text(String(format: "%.0f ms loaded", loaded))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    if let idle = res.idleLatencyMs {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Idle Latency")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.0f ms", idle))
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                        }
                    }
                    Spacer()
                    if res.bufferbloatLikely {
                        Text("Bufferbloat (<200 RPM)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(Capsule())
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Text("Measures loaded latency (RPM) and bufferbloat during active upload/download using macOS networkQuality. On-demand only (moves ~500 MB).")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct LibraryAssistantCard: View {
    @Bindable var vm: AppViewModel
    @FocusState private var isPromptFocused: Bool
    @State private var copiedAnswer: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.purple)
                Text("Ask AFM About the Solution Library")
                    .font(.system(size: 13, weight: .semibold))
                ElapsedAgeBadge(
                    since: vm.lastLibraryQueryAt,
                    isRefreshing: vm.isQueryingLibrary,
                    onRefresh: { Task { await vm.refreshLastLibraryQuery() } }
                )
                Spacer()
                Toggle("Include Full Dossier", isOn: $vm.includeDossierInLibraryQuery)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                if vm.dossier != nil {
                    Button("Refresh Dossier") {
                        Task { await vm.loadDossier(force: true) }
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .disabled(vm.isLoadingDossier)
                }
            }

            HStack(spacing: 8) {
                TextField(
                    "Ask about any of the 91 fixes, probes, options, or your Mac's network dossier...",
                    text: $vm.libraryQuestion
                )
                .textFieldStyle(.roundedBorder)
                .focused($isPromptFocused)
                .onSubmit {
                    Task { await vm.submitLibraryQuery() }
                }

                Button(action: {
                    Task { await vm.submitLibraryQuery() }
                }) {
                    if vm.isQueryingLibrary {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Ask")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(vm.isQueryingLibrary || vm.libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if vm.libraryResult != nil {
                    Button("Clear") {
                        vm.clearLibraryResult()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if !vm.libraryStepStatus.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(vm.libraryStepStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if let res = vm.libraryResult {
                let isAFM = res.source == .afm
                let badgeColor: Color = isAFM ? .purple : .blue
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(isAFM ? "AFM 2-Call" : "Deterministic Match")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(badgeColor.opacity(0.14))
                            .foregroundStyle(badgeColor)
                            .clipShape(Capsule())
                        if res.usedDossier {
                            Text("Dossier Included")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.12))
                                .foregroundStyle(Color.green)
                                .clipShape(Capsule())
                        }
                        Text("\(Int(res.latencyMs)) ms")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(action: {
                            vm.copyToClipboard(res.answer)
                            copiedAnswer = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedAnswer = false
                            }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: copiedAnswer ? "checkmark" : "doc.on.doc")
                                Text(copiedAnswer ? "Copied" : "Copy")
                            }
                            .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(copiedAnswer ? Color.green : Color.secondary)
                    }

                    Text(res.answer)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if let note = res.note, !note.isEmpty {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    if !res.matches.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(res.matches) { match in
                                LibraryFixRow(
                                    fix: match.fix,
                                    isRecommended: res.source == .afm && match.fix.isDiagnostic != true,
                                    executingID: vm.executingFixID,
                                    snapshot: vm.snapshot,
                                    rationale: match.whyRelevant,
                                    recommendedOptionID: match.recommendedOptionID,
                                    hasRevert: vm.hasRevertAvailable(for: match.fix, optionID: match.recommendedOptionID),
                                    onApply: { fix, optID in
                                        Task { await vm.applyFix(fix, optionID: optID) }
                                    },
                                    onRevert: { fix, optID in
                                        Task { await vm.applyFix(fix, optionID: optID, revert: true) }
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .onChange(of: vm.focusLibraryPromptTrigger) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                isPromptFocused = true
            }
        }
    }
}

// MARK: - Network Dossier & System Info Popover

struct SSIDInfoButton: View {
    @Bindable var vm: AppViewModel
    @State private var showInfo: Bool = false

    var body: some View {
        Button(action: {
            showInfo = true
            Task { await vm.loadDossier() }
        }) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Inspect Full Network Dossier & System Information")
        .popover(isPresented: $showInfo, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: "network")
                            .foregroundStyle(.blue)
                        Text("Network Dossier & System Info")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("System Info") {
                            Task { await vm.openSystemInfoNetwork() }
                        }
                        .font(.system(size: 10, weight: .medium))
                    }

                    HStack(spacing: 8) {
                        Menu("Copy") {
                            Button("Copy Full Network Dossier") {
                                let txt = vm.dossier?.formattedText(redact: vm.redactDossier)
                                    ?? vm.networkSettingsSummary()
                                vm.copyToClipboard(txt)
                            }
                            Button("Copy Live Network Summary") {
                                vm.copyToClipboard(vm.networkSettingsSummary())
                            }
                            if let ans = vm.dossierAnswer {
                                Button("Copy AFM Dossier Answer") {
                                    vm.copyToClipboard(ans.answer)
                                }
                            }
                            if let links = vm.dossier?.links, !links.isEmpty {
                                Divider()
                                ForEach(links) { link in
                                    Button("Copy Link: \(link.label)") {
                                        vm.copyToClipboard(link.url)
                                    }
                                }
                            }
                        }
                        .font(.system(size: 10, weight: .medium))

                        Button("Refresh") {
                            Task { await vm.loadDossier(force: true) }
                        }
                        .font(.system(size: 10, weight: .medium))
                        .disabled(vm.isLoadingDossier)

                        Toggle("Redact MAC/IP", isOn: $vm.redactDossier)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 10))
                    }

                    if let status = vm.sysInfoStatus {
                        Text(status)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    // Inline 2-Step AFM Dossier Q&A Box
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.purple)
                                .font(.system(size: 11))
                            Text("Ask AFM About System Info")
                                .font(.system(size: 11, weight: .semibold))
                        }

                        HStack(spacing: 6) {
                            TextField("Ask AFM about your Mac's System Information...", text: $vm.dossierQuestion)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                                .onSubmit {
                                    Task { await vm.submitDossierQuery() }
                                }

                            Button(action: {
                                Task { await vm.submitDossierQuery() }
                            }) {
                                if vm.isQueryingDossier {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Ask")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(vm.isQueryingDossier || vm.isLoadingDossier || vm.dossierQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !vm.dossierStepStatus.isEmpty {
                            Text(vm.dossierStepStatus)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }

                        if let res = vm.dossierAnswer {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(res.source == .afm ? "AFM 2-Call" : "Excerpt Match")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((res.source == .afm ? Color.purple : Color.blue).opacity(0.14))
                                        .foregroundStyle(res.source == .afm ? Color.purple : Color.blue)
                                        .clipShape(Capsule())
                                    if !res.inspectedSections.isEmpty {
                                        Text(res.inspectedSections.joined(separator: ", "))
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Clear") {
                                        vm.clearDossierAnswer()
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.system(size: 10))
                                }

                                Text(res.answer)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let note = res.note, !note.isEmpty {
                                    Text(note)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }

                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Full Wi-Fi & Network Dossier")
                            .font(.system(size: 11, weight: .semibold))
                        if vm.isLoadingDossier {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Collecting System Profiler & live telemetry...")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        } else if let d = vm.dossier {
                            Text(d.formattedText(redact: vm.redactDossier))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 480, height: 560)
        }
    }
}

// MARK: - Clean Static About Sheet (Zero AI Calls)

struct AboutNetPilotSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.blue)
                    Text("About NetPilot \(NetPilotCore.version())")
                        .font(.system(size: 16, weight: .bold))
                    Text("Apple Silicon (M-series) only")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Text(NetPilotAbout.oneLiner)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Architecture Overview")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(NetPilotAbout.technicalPitch)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(20)
        .frame(width: 520)
    }
}
