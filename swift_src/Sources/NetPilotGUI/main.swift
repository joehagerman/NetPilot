import SwiftUI
import AppKit
import NetPilotCore

@main
struct NetPilotGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            MainWindowView(vm: appDelegate.vm)
                .frame(minWidth: 840, idealWidth: 880, minHeight: 640, idealHeight: 700)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
    }
}

// Extension for ChangeTrend color in GUI
extension ChangeTrend {
    public var color: Color {
        switch self {
        case .faster: return .green
        case .slower: return .red
        case .steady: return .secondary.opacity(0.6)
        }
    }
}

// MARK: - View Model

@MainActor
final class AppViewModel: ObservableObject {
    @Published var snapshot: HealthSnapshot = HealthSnapshot()
    @Published var previousSnapshot: HealthSnapshot? = nil
    @Published var assessment: Assessment? = nil
    @Published var isChecking: Bool = false
    @Published var executingFixID: String? = nil
    @Published var lastImpact: String? = nil
    @Published var deltas: [MetricDelta] = []
    @Published var autoPlan: AutoNetworkPlan? = nil
    @Published var isScanningNetworks: Bool = false
    @Published var isConnectingNetwork: Bool = false
    
    init() {
        Task {
            AFMAdvisor.prewarm()
            await refresh()
        }
    }
    
    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        
        let oldSnap = self.snapshot
        let newSnap = await HealthEngine.check()
        
        if oldSnap.hasIP {
            self.previousSnapshot = oldSnap
        }
        self.snapshot = newSnap
        isChecking = false
        
        if let prev = self.previousSnapshot {
            self.deltas = MetricDelta.compare(prev, newSnap)
        }
        
        Task.detached(priority: .userInitiated) {
            let res = await AFMAdvisor.assess(newSnap)
            await MainActor.run {
                self.assessment = res
            }
        }
    }
    
    func applyFix(_ fix: NetFix) async {
        guard executingFixID == nil else { return }
        executingFixID = fix.id
        
        let before = self.snapshot
        let res = await CommandExecutor.run(fix)
        let after = await HealthEngine.check()
        
        self.previousSnapshot = before
        self.snapshot = after
        self.deltas = MetricDelta.compare(before, after)
        
        if res.succeeded {
            let impactMsg = await AFMAdvisor.impact(of: fix, before: before, after: after)
            self.lastImpact = impactMsg
        } else {
            self.lastImpact = "Execution note: \(res.output)"
        }
        
        let newAssess = await AFMAdvisor.assess(after)
        self.assessment = newAssess
        self.executingFixID = nil
    }

    func scanAndRankNetworks() async {
        guard !isScanningNetworks else { return }
        isScanningNetworks = true
        let currentSnap = self.snapshot
        let candidates = AutoNetworkAdvisor.scanNetworks()
        let plan = await AutoNetworkAdvisor.decideLogicalOrder(current: currentSnap, candidates: candidates)
        self.autoPlan = plan
        self.isScanningNetworks = false
    }

    func autoConnect(to ssid: String) async {
        guard !isConnectingNetwork else { return }
        isConnectingNetwork = true
        let res = await AutoNetworkAdvisor.executeConnect(to: ssid, interface: self.snapshot.interface)
        if res.succeeded {
            self.lastImpact = "Auto-connection: Successfully joined \(ssid)."
            await refresh()
        } else {
            self.lastImpact = "Connection note: \(res.output)"
        }
        isConnectingNetwork = false
    }
}

// MARK: - Native NSMenu Bar (Instant Traffic Light & Trends)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var menu: NSMenu!
    let vm = AppViewModel()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "computer.netpilot.statusItem"
        statusItem.behavior = [.removalAllowed]
        statusItem.isVisible = true

        menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        updateStatusItemAppearance()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { !($0 is NSPanel) }) {
                window.center()
                window.makeKeyAndOrderFront(nil)
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                await self.vm.refresh()
                self.updateStatusItemAppearance()
            }
        }
    }

    func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }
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

        let trend = calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true)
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

        // 1. Status Header
        let statusTitle = "● \(snap.grade.label)"
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)

        let headlineItem = NSMenuItem(title: snap.headline, action: nil, keyEquivalent: "")
        headlineItem.isEnabled = false
        menu.addItem(headlineItem)

        menu.addItem(NSMenuItem.separator())

        // 2. Core Numbers Glance
        let latTrend = calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true)
        let lossTrend = calculateTrend(current: snap.lossPct, previous: prev?.lossPct, lowerIsBetter: true)
        let dnsTrend = calculateTrend(current: snap.dnsSystemMs, previous: prev?.dnsSystemMs, lowerIsBetter: true)
        
        let rtt = snap.latencyMs.map { "\(Int($0))ms \(latTrend.menuSymbol)" } ?? "Timeout"
        let loss = snap.lossPct.map { "\(Int($0))% \(lossTrend.menuSymbol)" } ?? "0%"
        let dns = snap.dnsSystemMs.map { "\(Int($0))ms \(dnsTrend.menuSymbol)" } ?? "Timeout"
        
        let glanceTitle = "Latency: \(rtt) • Loss: \(loss) • DNS: \(dns)"
        let glanceItem = NSMenuItem(title: glanceTitle, action: nil, keyEquivalent: "")
        glanceItem.isEnabled = false
        menu.addItem(glanceItem)

        let sigTrend = calculateTrend(current: Double(snap.wifi?.rssi ?? 0), previous: prev.map { Double($0.wifi?.rssi ?? 0) }, lowerIsBetter: false)
        let netTitle = "Wi-Fi: \(snap.wifi?.displayName ?? "Wired") • RSSI: \(snap.wifi?.rssi ?? 0) dBm \(sigTrend.menuSymbol) (\(Int(snap.wifi?.txRateMbps ?? 0)) Mbps)"
        let netItem = NSMenuItem(title: netTitle, action: nil, keyEquivalent: "")
        netItem.isEnabled = false
        menu.addItem(netItem)

        menu.addItem(NSMenuItem.separator())

        // 3. Recommended Actions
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
                fItem.representedObject = ranked.fix
                menu.addItem(fItem)
            }
            menu.addItem(NSMenuItem.separator())
        }

        // 4. Details Submenu
        let detailsItem = NSMenuItem(title: "Connection Details", action: nil, keyEquivalent: "")
        detailsItem.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        let detailsSub = NSMenu()

        detailsSub.addItem(NSMenuItem(title: "Interface: \(snap.interface) (\(snap.serviceName))", action: nil, keyEquivalent: ""))
        detailsSub.addItem(NSMenuItem(title: "Assigned IP: \(snap.ip ?? "None")", action: #selector(copyIP), keyEquivalent: ""))
        detailsSub.addItem(NSMenuItem(title: "Router Gateway: \(snap.router ?? "None")", action: #selector(copyGateway), keyEquivalent: ""))
        detailsSub.addItem(NSMenuItem(title: "DNS Servers: \(snap.dnsServers.joined(separator: ", "))", action: nil, keyEquivalent: ""))
        if let prof = snap.profile {
            let df = DateFormatter()
            df.dateStyle = .medium
            detailsSub.addItem(NSMenuItem.separator())
            detailsSub.addItem(NSMenuItem(title: "First Joined: \(prof.firstJoined.map { df.string(from: $0) } ?? "Unknown")", action: nil, keyEquivalent: ""))
            detailsSub.addItem(NSMenuItem(title: "Known APs: \(prof.knownAccessPoints) access points", action: nil, keyEquivalent: ""))
        }
        detailsItem.submenu = detailsSub
        menu.addItem(detailsItem)

        menu.addItem(NSMenuItem.separator())

        let refreshItem = NSMenuItem(title: "Refresh Telemetry Now", action: #selector(triggerRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let autoScanItem = NSMenuItem(title: "Scan & Auto-Select Best Network (AFM)...", action: #selector(triggerAutoScan), keyEquivalent: "s")
        autoScanItem.target = self
        menu.addItem(autoScanItem)

        let openItem = NSMenuItem(title: "Open NetPilot Dashboard...", action: #selector(openMainWindow), keyEquivalent: "d")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit NetPilot", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc func runFixFromMenu(_ sender: NSMenuItem) {
        if let fix = sender.representedObject as? NetFix {
            Task {
                await vm.applyFix(fix)
                self.updateStatusItemAppearance()
            }
        }
    }

    @objc func triggerRefresh() {
        Task {
            await vm.refresh()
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
        if let ip = vm.snapshot.ip {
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

// MARK: - Refactored Native macOS UI View

struct MainWindowView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Primary Status Banner
                StatusGlanceCard(snap: vm.snapshot)

                // 4-Column Live Metrics Grid
                MetricsGrid(
                    snap: vm.snapshot,
                    prev: vm.previousSnapshot,
                    isRefreshing: vm.isChecking
                )

                // Floating Minimalist AI Assessment Card
                AFMAssessmentCard(assessment: vm.assessment)

                // Autonomous Network Roaming & Selection Card (AFM Decides)
                AutoNetworkCard(
                    plan: vm.autoPlan,
                    isScanning: vm.isScanningNetworks,
                    isConnecting: vm.isConnectingNetwork,
                    onScanAndOptimize: {
                        Task { await vm.scanAndRankNetworks() }
                    },
                    onConnect: { targetSSID in
                        Task { await vm.autoConnect(to: targetSSID) }
                    }
                )

                // 1-Click Optimizations
                if let fixes = vm.assessment?.fixes, !fixes.isEmpty {
                    OptimizationsSection(fixes: fixes, executingID: vm.executingFixID) { fix in
                        Task { await vm.applyFix(fix) }
                    }
                }

                // Verified Impact Delta Card
                if !vm.deltas.isEmpty, let impact = vm.lastImpact {
                    ComparativeDeltaCard(deltas: vm.deltas, impact: impact)
                }

                // Native macOS Wi-Fi Profile History
                if let prof = vm.snapshot.profile {
                    ProfileHistoryCard(prof: prof)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // Native macOS Window Toolbar
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.shield.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                        .font(.system(size: 16, weight: .semibold))
                    Text("NetPilot")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: { Task { await vm.refresh() } }) {
                    if vm.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .help("Refresh connection telemetry (⌘R)")
                .disabled(vm.isChecking)
            }
        }
    }
}

// MARK: - 1. Status Glance Card

struct StatusGlanceCard: View {
    let snap: HealthSnapshot

    var statusSymbol: String {
        switch snap.grade {
        case .good: return "checkmark.circle.fill"
        case .fair: return "exclamationmark.triangle.fill"
        case .poor: return "xmark.circle.fill"
        case .captive: return "lock.circle.fill"
        case .offline: return "bolt.slash.circle.fill"
        }
    }

    var statusColor: Color {
        switch snap.grade {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        case .captive: return .blue
        case .offline: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: statusSymbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(statusColor)
                .font(.system(size: 26))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(snap.grade.label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)

                Text(snap.headline)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

// MARK: - 2. Metrics Grid

struct MetricsGrid: View {
    let snap: HealthSnapshot
    let prev: HealthSnapshot?
    let isRefreshing: Bool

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
            MetricTile(
                title: "Latency",
                value: snap.latencyMs.map { "\(Int($0))" } ?? "—",
                unit: "ms",
                subtext: "±\(snap.jitterMs.map { "\(Int($0)) ms" } ?? "0 ms") jitter",
                status: HealthGrader.latencyStatus(snap.latencyMs, highLatencyLink: snap.isHighLatencyLink),
                trend: calculateTrend(current: snap.latencyMs, previous: prev?.latencyMs, lowerIsBetter: true),
                isRefreshing: isRefreshing
            )
            MetricTile(
                title: "Packet Loss",
                value: snap.lossPct.map { "\(Int($0))" } ?? "0",
                unit: "%",
                subtext: snap.internetPing?.reachable == true ? "10 probes" : "Unreachable",
                status: HealthGrader.lossStatus(snap.lossPct),
                trend: calculateTrend(current: snap.lossPct, previous: prev?.lossPct, lowerIsBetter: true),
                isRefreshing: isRefreshing
            )
            MetricTile(
                title: "DNS Lookup",
                value: snap.dnsSystemMs.map { "\(Int($0))" } ?? "—",
                unit: "ms",
                subtext: snap.dnsServers.first ?? "Automatic",
                status: HealthGrader.dnsStatus(snap.dnsSystemMs, latency: snap.latencyMs),
                trend: calculateTrend(current: snap.dnsSystemMs, previous: prev?.dnsSystemMs, lowerIsBetter: true),
                isRefreshing: isRefreshing
            )
            MetricTile(
                title: "Wi-Fi Signal",
                value: "\(snap.wifi?.rssi ?? 0)",
                unit: "dBm",
                subtext: "\(Int(snap.wifi?.txRateMbps ?? 0)) Mbps PHY",
                status: HealthGrader.signalStatus(snap.wifi?.rssi),
                trend: calculateTrend(current: Double(snap.wifi?.rssi ?? 0), previous: prev.map { Double($0.wifi?.rssi ?? 0) }, lowerIsBetter: false),
                isRefreshing: isRefreshing
            )
        }
    }
}

// MARK: - Metric Tile with Clean Naked Trend & Subtle Sparkline

struct MetricTile: View {
    let title: String
    let value: String
    let unit: String
    let subtext: String
    let status: MetricStatus
    let trend: ChangeTrend
    let isRefreshing: Bool

    var statusColor: Color {
        switch status {
        case .good: return .green
        case .fair: return .orange
        case .poor: return .red
        case .unknown: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Header: Category Label & Clean Naked Trend Symbol
            HStack(alignment: .center) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: trend.sfSymbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(trend.color)
            }

            // Metric Value formatted with SF Pro Rounded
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

            // Secondary Details
            Text(subtext)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            // Ultra-thin subtle capsule sparkline
            CapsuleSparkline(isActive: isRefreshing, tintColor: statusColor)
                .padding(.top, 2)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

// MARK: - Ultra-Thin Minimalist Sparkline

struct CapsuleSparkline: View {
    let isActive: Bool
    let tintColor: Color
    @State private var phase: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Subtle neutral track
                Capsule()
                    .fill(Color.secondary.opacity(0.12))
                    .frame(height: 2)

                if isActive {
                    // Smooth animated pulse during refresh
                    Capsule()
                        .fill(tintColor)
                        .frame(width: max(geo.size.width * 0.3, 16), height: 2)
                        .offset(x: phase * (geo.size.width * 0.7))
                        .animation(
                            Animation.easeInOut(duration: 0.85).repeatForever(autoreverses: true),
                            value: phase
                        )
                } else {
                    // Rest state accent tick
                    Capsule()
                        .fill(tintColor.opacity(0.6))
                        .frame(width: max(geo.size.width * 0.25, 12), height: 2)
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

// MARK: - 3. AI Assessment Floating Card

struct AFMAssessmentCard: View {
    let assessment: Assessment?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.purple)
                    .font(.system(size: 13, weight: .semibold))

                Text("Apple Foundation Model")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                if let lat = assessment?.latencyMs {
                    Text("\(Int(lat)) ms on Neural Engine")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                }
            }

            Text(assessment?.verdict ?? "Evaluating live telemetry with Apple Silicon Neural Engine...")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

// MARK: - 4. 1-Click Optimizations Section

struct OptimizationsSection: View {
    let fixes: [RankedFix]
    let executingID: String?
    let onApply: (NetFix) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recommended Optimizations")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            ForEach(fixes) { rf in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rf.fix.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)

                        Text(rf.why)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(.secondary)

                        Text("$ \(rf.fix.command)")
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 1)
                    }

                    Spacer()

                    Button(action: { onApply(rf.fix) }) {
                        if executingID == rf.fix.id {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Apply")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(executingID != nil)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            }
        }
    }
}

// MARK: - 5. Verified Measured Impact Floating Card

struct ComparativeDeltaCard: View {
    let deltas: [MetricDelta]
    let impact: String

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
            }

            Text(impact)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineSpacing(2)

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

// MARK: - 6. Profile History Floating Card

struct ProfileHistoryCard: View {
    let prof: NetworkProfileInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13, weight: .semibold))

                Text("Network Profile History")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }

            let df = DateFormatter()
            let _ = { df.dateStyle = .medium; df.timeStyle = .short }()

            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("First Connected")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(prof.firstJoined.map { df.string(from: $0) } ?? "Unknown")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Last Active")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(prof.lastJoined.map { df.string(from: $0) } ?? "Unknown")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Access Points Visited")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text("\(prof.knownAccessPoints) BSSIDs")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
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
