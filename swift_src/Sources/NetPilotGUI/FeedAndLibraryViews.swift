import SwiftUI
import NetPilotCore

struct InlineAskAFMComposer: View {
    @Bindable var vm: AppViewModel
    @FocusState private var isFocused: Bool

    private let starterPrompts = [
        "Why is my internet slow?",
        "Should I switch Wi-Fi?",
        "Is my connection working well?"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField(
                    vm.experienceLevel == .beginner
                        ? "Ask a question about your internet or Wi-Fi..."
                        : "Ask AFM about live telemetry, dossier, or 91 fixes...",
                    text: $vm.libraryQuestion
                )
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit {
                    Task { await vm.submitLibraryQuery() }
                }

                if vm.experienceLevel == .professional {
                    Toggle("Include Full Dossier", isOn: $vm.includeDossierInLibraryQuery)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                }

                Button("Ask") {
                    Task { await vm.submitLibraryQuery() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(vm.libraryQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isQueryingLibrary)

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        vm.showAskAFMComposer = false
                    }
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            if vm.isQueryingLibrary {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(vm.libraryStepStatus.isEmpty ? "Thinking..." : vm.libraryStepStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else if vm.experienceLevel == .beginner {
                HStack(spacing: 6) {
                    ForEach(starterPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            vm.libraryQuestion = prompt
                            Task { await vm.submitLibraryQuery() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.purple.opacity(0.28), lineWidth: 1)
        )
        .onAppear { isFocused = true }
        .onChange(of: vm.focusLibraryPromptTrigger) { _, _ in
            isFocused = true
        }
    }
}

struct ActivityFeedTabView: View {
    @Bindable var vm: AppViewModel

    private var filteredItems: [DashboardFeedItem] {
        if vm.feedFilter == .all { return vm.feedItems }
        return vm.feedItems.filter { $0.category == vm.feedFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if vm.isChecking || vm.isScanningNetworks || vm.isQueryingLibrary || vm.isRunningNetworkQuality {
                        let runningLabel: String = {
                            if vm.isRunningNetworkQuality { return "Running Speed & Responsiveness test..." }
                            if vm.isScanningNetworks { return "Scanning nearby Wi-Fi networks..." }
                            if vm.isQueryingLibrary { return "Asking Apple Foundation Model..." }
                            return "Evaluating network health..."
                        }()
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(runningLabel)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(14)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.blue.opacity(0.28), lineWidth: 1)
                        )
                    }

                    if filteredItems.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "tray")
                                .font(.system(size: 24))
                                .foregroundStyle(.tertiary)
                            Text("Press Evaluate & Recommend, Scan Wi-Fi, Speed & RPM, or Ask AFM above to start recording results.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { idx, item in
                            FeedCardView(item: item, isNewest: idx == 0, vm: vm)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
    }
}

struct FeedCardView: View {
    let item: DashboardFeedItem
    let isNewest: Bool
    @Bindable var vm: AppViewModel

    private var iconName: String {
        switch item.kind {
        case .evaluation: return "checkmark.shield"
        case .wifiScan: return "antenna.radiowaves.left.and.right"
        case .speedTest: return "speedometer"
        case .afmAnswer: return "sparkles"
        case .fixImpact: return "wrench.and.screwdriver"
        case .connectionEvent: return "bolt.horizontal.circle"
        case .modeChanged: return "slider.horizontal.3"
        case .metricsSample: return "waveform.path.ecg"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.blue)
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(item.networkLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(Capsule())
                Spacer()
                ElapsedAgeBadge(since: item.timestamp)
            }

            switch item.kind {
            case .evaluation(let eval, _):
                Text(eval.assessment.verdict)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                if !eval.assessment.fixes.isEmpty {
                    let isExpired = FeedHistoryPolicy.isCorrectionActionExpired(recordedAt: item.timestamp)
                    if isExpired {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.badge.exclamationmark")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text("Correction methods expired (10m+) — re-run check to apply")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Re-run") {
                                Task { await vm.refresh(.manual) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    OptimizationsSection(
                        fixes: eval.assessment.fixes,
                        snapshot: eval.snapshot,
                        executingID: vm.executingFixID,
                        hasRevertCheck: { fix, optID in vm.hasRevertAvailable(for: fix, optionID: optID) }
                    ) { fix, optID, revert in
                        Task { await vm.applyFix(fix, optionID: optID, revert: revert) }
                    }
                    .disabled(isExpired)
                    .opacity(isExpired ? 0.45 : 1.0)
                    .saturation(isExpired ? 0.15 : 1.0)
                    .help(isExpired ? "Expired in feed — re-run or open the hop in Your Connection to act" : "")
                }

            case .wifiScan(let plan):
                let isExpired = FeedHistoryPolicy.isCorrectionActionExpired(recordedAt: item.timestamp)
                AutoNetworkCard(
                    plan: plan,
                    isScanning: vm.isScanningNetworks,
                    isConnecting: vm.isConnectingNetwork,
                    scanStepStatus: vm.scanStepStatus,
                    lastScannedAt: item.timestamp,
                    experienceLevel: vm.experienceLevel,
                    onScanAndOptimize: { Task { await vm.scanAndRankNetworks() } },
                    onConnect: { ssid in Task { await vm.autoConnect(to: ssid) } }
                )
                .disabled(isExpired)
                .opacity(isExpired ? 0.45 : 1.0)
                .saturation(isExpired ? 0.15 : 1.0)
                .help(isExpired ? "Scan expired — re-scan Wi-Fi to switch" : "")

            case .speedTest(let res):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Text(String(format: "↓ %.1f Mbps", res.dlThroughputMbps))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(String(format: "↑ %.1f Mbps", res.ulThroughputMbps))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("\(res.responsivenessRPM) RPM (\(res.rating))")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        if let idle = res.idleLatencyMs {
                            Text(String(format: "Idle %.0f ms", idle))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        if let loaded = res.loadedLatencyMs {
                            Text(String(format: "Loaded %.0f ms", loaded))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        if res.bufferbloatLikely {
                            Text("Bufferbloat (<200 RPM)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                    Text(
                        res.bufferbloatLikely
                            ? "Under active upload/download load, round-trip latency rose to \(Int((res.loadedLatencyMs ?? 0).rounded())) ms (\(res.responsivenessRPM) RPM). This queuing delay (bufferbloat) can make video calls lag and DNS lookups appear slow during heavy traffic."
                            : "Measured \(String(format: "%.1f", res.dlThroughputMbps)) Mbps down / \(String(format: "%.1f", res.ulThroughputMbps)) Mbps up with \(res.responsivenessRPM) RPM (\(res.rating) responsiveness). Calls and DNS lookups remain responsive under load."
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }

            case .afmAnswer(let res):
                Text("“\(res.question)”")
                    .font(.system(size: 12, weight: .semibold))
                Text(res.answer)
                    .font(.system(size: 12))
                    .textSelection(.enabled)

            case .fixImpact(_, _, _, _, let impactText):
                Text(impactText)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)

            case .connectionEvent(_, let detail, _):
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

            case .modeChanged(_, let to):
                Text("\(to.displayName) — \(to.shortSubtitle)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

            case .metricsSample(let snap, _, let trigger):
                HStack(spacing: 12) {
                    Text(trigger)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                    if vm.experienceLevel == .beginner {
                        let tiles = QualitativeMetricsFormatter.tiles(for: snap, isScanning: false)
                        Text(tiles.map { "\($0.title): \($0.value)" }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Latency: \(snap.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "—")")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                        Text("Loss: \(snap.lossPct.map { "\(Int($0))%" } ?? "0%")")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                        Text("DNS: \(snap.dnsSystemMs.map { "\(Int($0.rounded())) ms" } ?? "—")")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                        if let w = snap.wifi {
                            Text("Signal: \(w.rssi) dBm")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                        } else if let eth = snap.ethernetMetrics {
                            Text(eth.formattedSpeedAndDuplex)
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isNewest ? Color.blue.opacity(0.32) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct SolutionsLibraryTabView: View {
    @Bindable var vm: AppViewModel

    private let allFixes: [CatalogFix] = OptimizationCatalog.shared.loadFixes()

    private var filteredFixes: [CatalogFix] {
        if let hop = vm.selectedTopologyHop {
            return PacketPathHop.fixes(for: hop, from: allFixes, searchText: vm.librarySearchText)
        }
        let q = vm.librarySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allFixes }
        return allFixes.filter {
            $0.title.lowercased().contains(q)
                || $0.summary.lowercased().contains(q)
                || ($0.category?.lowercased().contains(q) ?? false)
                || $0.id.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter \(allFixes.count) fixes, probes, and commands...", text: $vm.librarySearchText)
                    .textFieldStyle(.roundedBorder)
                Text("\(filteredFixes.count) items")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Copy All") {
                    NSApp.sendAction(#selector(AppDelegate.copyAllAction), to: nil, from: nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()

            ScrollView {
                SolutionLibrarySection(
                    fixes: filteredFixes,
                    recommendedIDs: Set((vm.assessment?.fixes ?? []).map(\.fix.id)),
                    executingID: vm.executingFixID,
                    vm: vm
                ) { fix, optID in
                    Task { await vm.applyFix(fix, optionID: optID, revert: false) }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
        }
    }
}
