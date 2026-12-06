import SwiftUI
import AppKit
import Observation
import UniformTypeIdentifiers
import NetPilotCore

enum LogCategoryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case afm = "AFM"
    case telemetry = "Telemetry"
    case exec = "Exec"
    case probes = "Probes"
    case roam = "Roam"
    case errors = "Errors Only"

    var id: String { rawValue }

    func matches(_ e: LogEntry) -> Bool {
        switch self {
        case .all: return true
        case .afm: return e.category == .afm
        case .telemetry: return e.category == .telemetry
        case .exec: return e.category == .exec
        case .probes: return e.category == .probe
        case .roam: return e.category == .roam
        case .errors: return e.level >= .warn
        }
    }
}

struct CachedLogRowItem: Identifiable, Sendable {
    let entry: LogEntry
    let timeText: String
    let bodyWithoutRun: String
    let lowercasedSearchText: String

    var id: UUID { entry.id }

    private static let timeStyle = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    init(_ entry: LogEntry) {
        self.entry = entry
        self.timeText = entry.date.formatted(Self.timeStyle)
        var parts: [String] = []
        if !entry.message.isEmpty { parts.append(entry.message) }
        for f in entry.fields { parts.append("\(f.key)=\(LogFmt.value(f.value))") }
        let body = parts.joined(separator: " ")
        self.bodyWithoutRun = body
        self.lowercasedSearchText = "\(entry.level.name) \(entry.category.rawValue) \(entry.runID ?? "") \(body)".lowercased()
    }
}

@Observable
@MainActor
final class LogViewModel {
    private(set) var rows: [CachedLogRowItem] = []
    var category: LogCategoryFilter = .all
    var search: String = ""
    var runFilter: String? = nil
    var extensiveLogging: Bool = (NetPilotLogger.shared.verbosity == .extensive) {
        didSet {
            NetPilotLogger.shared.verbosity = extensiveLogging ? .extensive : .standard
        }
    }
    var redactSensitive: Bool = NetPilotLogger.shared.redactSensitive {
        didSet {
            NetPilotLogger.shared.redactSensitive = redactSensitive
        }
    }
    var showDebug: Bool = false

    init() {
        rows = NetPilotLogger.shared.history.suffix(2000).map(CachedLogRowItem.init)
        Task { @MainActor [weak self] in
            for await entry in NetPilotLogger.shared.entryStream() {
                guard let self else { break }
                self.rows.append(CachedLogRowItem(entry))
                if self.rows.count > 2000 {
                    self.rows.removeFirst(self.rows.count - 2000)
                }
            }
        }
    }

    var filteredRows: [CachedLogRowItem] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return rows.filter { item in
            let e = item.entry
            if !showDebug && e.level == .debug { return false }
            if !category.matches(e) { return false }
            if let run = runFilter, e.runID != run { return false }
            if q.isEmpty { return true }
            return item.lowercasedSearchText.contains(q)
        }
    }

    var recentRuns: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in rows.reversed() {
            if let r = item.entry.runID, !seen.contains(r) { seen.insert(r); out.append(r) }
            if out.count >= 25 { break }
        }
        return out
    }

    func clearView() {
        rows.removeAll()
    }

    func copyFiltered() {
        let text = filteredRows.map(\.entry.textLine).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportJSONL() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "netpilot-export.jsonl"
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let body = filteredRows.map(\.entry.jsonLine).joined(separator: "\n") + "\n"
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Failed to Export JSONL Log"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    func revealLogsFolder() {
        NSWorkspace.shared.open(NetPilotLogger.shared.logsDirectory)
    }
}

struct ActivityLogView: View {
    @Bindable var model: LogViewModel
    var onCopyDebugInfo: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            filters
            Divider()
            logList
        }
        .frame(minWidth: 900, minHeight: 540)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Activity Log")
                .font(.system(size: 15, weight: .bold))
            Text("\(model.filteredRows.count) of \(model.rows.count) events")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Toggle("Extensive Logging", isOn: $model.extensiveLogging)
            .toggleStyle(.checkbox)
            .font(.system(size: 11))

            Toggle("Redact Sensitive", isOn: $model.redactSensitive)
            .toggleStyle(.checkbox)
            .font(.system(size: 11))

            Button("Copy Debug Info") {
                onCopyDebugInfo?()
            }
            Button("Copy Recent JSONL") {
                let lines = NetPilotLogger.shared.recentDataEvents(limit: 100).joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines, forType: .string)
            }
            Button("Reveal JSONL") {
                let url = NetPilotLogger.shared.currentDataLogURL
                if FileManager.default.fileExists(atPath: url.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    model.revealLogsFolder()
                }
            }
            Button("Copy Filtered Log") { model.copyFiltered() }
            Button("Export JSONL") { model.exportJSONL() }
            Button("Reveal Logs Folder") { model.revealLogsFolder() }
            Button("Clear View") { model.clearView() }
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.small)
        .padding(12)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(LogCategoryFilter.allCases) { f in
                    Button(action: { model.category = f }) {
                        Text(f.rawValue)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(model.category == f ? Color.accentColor : Color.primary.opacity(0.08))
                            .foregroundStyle(model.category == f ? Color.white : Color.primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Toggle("Debug", isOn: $model.showDebug)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search log (text, id, stage, ssid…)", text: $model.search)
                        .textFieldStyle(.plain)
                }
                .padding(6)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Menu {
                    Button("All runs") { model.runFilter = nil }
                    Divider()
                    ForEach(model.recentRuns, id: \.self) { run in
                        Button("run=\(run)") { model.runFilter = run }
                    }
                } label: {
                    Text(model.runFilter.map { "run=\($0)" } ?? "Group by run…")
                        .font(.system(size: 11))
                }
                .frame(width: 140)

                if model.runFilter != nil {
                    Button("Clear run filter") { model.runFilter = nil }
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var logList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(model.filteredRows) { item in
                    LogRow(item: item, onSelectRun: { model.runFilter = $0 })
                }
            }
            .padding(10)
        }
        .defaultScrollAnchor(.bottom)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct LogRow: View {
    let item: CachedLogRowItem
    let onSelectRun: (String) -> Void

    private var levelColor: Color {
        switch item.entry.level {
        case .debug: return .gray
        case .info: return .blue
        case .notice: return .teal
        case .warn: return .orange
        case .error: return .red
        }
    }

    var body: some View {
        let entry = item.entry
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.timeText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(entry.level.name)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .frame(width: 50)
                .background(levelColor.opacity(0.18))
                .foregroundStyle(levelColor)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(entry.category.rawValue.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            if let run = entry.runID {
                Button(run) { onSelectRun(run) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .help("Show only run \(run)")
            }
            Text(item.bodyWithoutRun)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(entry.level >= .warn ? levelColor : Color.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
