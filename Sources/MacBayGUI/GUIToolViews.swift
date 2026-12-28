import MacBayKit
import SwiftUI

struct GUIDeveloperView: View {
    @ObservedObject var store: GUIStore
    private var candidates: [AppCandidate] { store.scanReport?.candidates.filter { $0.kind == .developerCache } ?? [] }
    private var managed: [DockedItem] { store.statusReport?.dockedItems.filter { $0.kind != .application } ?? [] }
    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    GUISectionIcon(section: .developer)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Xcode Data").fontWeight(.medium)
                        Text("Choose what to move or delete. Nothing changes until you confirm.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                GUIVolumePicker(store: store, title: "Move to")
            }
            Section {
                Toggle(isOn: $store.xcodeSelection.moveDeviceSupport) {
                    option("Device support files", "iOS DeviceSupport: used to debug on your devices")
                }
                Toggle(isOn: $store.xcodeSelection.moveArchives) {
                    option("App archives", "Archives: builds you made to share or submit")
                }
                Picker(selection: $store.xcodeSelection.derivedData) {
                    ForEach(GUIXcodeSelection.DerivedDataAction.allCases, id: \.self) { action in
                        Text(action.rawValue).tag(action)
                    }
                } label: {
                    option("Build data", "DerivedData: Xcode creates it again when you build")
                }
            } header: {
                Text("Move")
            } footer: {
                Text("Xcode finds moved data in the same place. Keep the drive connected while you use Xcode.")
            }
            Section {
                Toggle(isOn: $store.xcodeSelection.cleanCaches) {
                    option("Xcode and simulator caches", "Created again when needed")
                }
                Toggle(isOn: $store.xcodeSelection.deleteUnavailableSimulators) {
                    option("Unavailable simulators", "Simulators this version of Xcode can't run, and the data in them")
                }
            } header: {
                Text("Delete")
            } footer: {
                Text("Deleted items can't be recovered. You confirm this separately.")
            }
            Section {
                HStack {
                    if store.isPreparingPreview { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Continue…") { Task { await store.previewXcode() } }
                        .disabled(store.selectedVolume == nil || !store.xcodeSelection.hasActions || !store.canPrepareWorkflow)
                }
            } footer: {
                Text(store.selectedVolume == nil ? "Choose an external drive above to continue." : "Quit Xcode first. You can check everything before it runs.")
            }
            Section("Developer Folders on This Mac") {
                if candidates.isEmpty {
                    Text(store.isScanning ? "Checking developer folders…" : "No developer folders found.")
                        .foregroundStyle(.secondary)
                }
                ForEach(candidates) { candidate in
                    GUIDataRow(name: candidate.name, detail: candidate.path, size: candidate.sizeBytes, symbol: "folder")
                }
            }
            Section("Already on Your Drive") {
                if managed.isEmpty { Text("No developer data moved yet, or its drive isn't connected.").foregroundStyle(.secondary) }
                ForEach(managed) { item in
                    GUIDataRow(name: item.name, detail: item.externalPath, size: item.sizeBytes, symbol: "link")
                }
            }
        }.formStyle(.grouped).disabled(store.isPerformingMutation)
    }

    private func option(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GUICleanupView: View {
    @ObservedObject var store: GUIStore
    private var available: Set<String> { Set(store.cacheItems.filter { !$0.isRunning }.map(\.id)) }
    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Choose what to clear. Nothing is deleted until you confirm.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Again") { Task { await store.scanCaches() } }.disabled(store.isScanningCaches)
                }
            }
            Section {
                if store.isScanningCaches {
                    ProgressView("Checking caches…").controlSize(.small)
                } else if store.cacheItems.isEmpty {
                    Text("No caches to clear.").foregroundStyle(.secondary)
                } else {
                    ForEach(store.cacheItems) { item in
                        HStack(spacing: 10) {
                            Toggle(isOn: Binding(
                                get: { store.selectedCacheIDs.contains(item.id) },
                                set: { selected in
                                    if selected { store.selectedCacheIDs.insert(item.id) }
                                    else { store.selectedCacheIDs.remove(item.id) }
                                }
                            )) { Text("Select " + item.appName) }.labelsHidden().toggleStyle(.checkbox)
                                .disabled(item.isRunning).accessibilityLabel("Select " + item.appName)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.appName).fontWeight(.medium)
                                Text(item.category.plainName).font(.caption).foregroundStyle(.secondary)
                                Text(item.path).font(.caption).foregroundStyle(.tertiary).textSelection(.enabled)
                                    .lineLimit(1).truncationMode(.middle).help(item.path)
                            }
                            Spacer()
                            if item.isRunning { GUIBadge(title: "Open now · Quit it to clear", color: .orange) }
                            Text(GUIFormat.bytes(item.sizeBytes)).font(.caption).monospacedDigit()
                        }.padding(.vertical, 3)
                    }
                }
            } header: {
                HStack {
                    Text("Caches")
                    Spacer()
                    if !available.isEmpty {
                        let all = store.selectedCacheIDs.isSuperset(of: available)
                        Button(all ? "Deselect All" : "Select All") { store.selectedCacheIDs = all ? [] : available }
                            .buttonStyle(.link).disabled(store.isScanningCaches)
                    }
                }
            } footer: {
                Text("Accounts, sign-ins, and settings stay. Only files that apps can do without are listed.")
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text(store.selectedCaches.isEmpty ? "Nothing selected"
                    : "\(store.selectedCaches.count) selected · \(GUIFormat.bytes(store.selectedCaches.reduce(0) { $0 + $1.sizeBytes }))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Clear Selected…") { Task { await store.previewCleanup() } }
                    .guiButton(prominent: true)
                    .disabled(store.selectedCaches.isEmpty || store.isPreparingPreview || store.isScanningCaches)
            }.padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }
}

struct GUIDiagnosticsView: View {
    @ObservedObject var store: GUIStore
    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Check managed files, links, and operation records.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Again") { Task { await store.refresh() } }.disabled(store.isRefreshing)
                }
            }
            if let error = store.doctorError {
                Section {
                    Label("Unable to verify storage health", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(error).textSelection(.enabled)
                }
            } else if let report = store.doctorReport {
                Section { summary(report) }
                Section("Checks") {
                    LabeledContent("Checked", value: String(report.summary.checked))
                    LabeledContent("Healthy", value: String(report.summary.healthy))
                    LabeledContent("Needs attention", value: String(report.summary.needsAttention))
                    LabeledContent("Unable to verify", value: String(report.summary.unableToVerify))
                }
                let findings = report.findings.filter { $0.status != .healthy }
                if !findings.isEmpty {
                    Section("Findings") {
                        ForEach(findings) { finding in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(finding.name, systemImage: finding.code == .incompleteOperation ? "arrow.uturn.backward.circle" : "exclamationmark.triangle")
                                        .fontWeight(.medium)
                                    Spacer()
                                    GUIBadge(title: finding.status == .needsAttention ? "Needs attention" : "Unable to verify", color: .orange)
                                }
                                Text(finding.detail)
                                ForEach(finding.paths, id: \.self) { path in
                                    Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Text(finding.recommendation).foregroundStyle(.secondary).textSelection(.enabled)
                            }.padding(.vertical, 3)
                        }
                    }
                }
                if !report.notes.isEmpty {
                    Section {
                        DisclosureGroup("Scope & Details") {
                            ForEach(report.notes, id: \.self) { note in
                                Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }
                if !report.warnings.isEmpty {
                    Section("Warnings") {
                        ForEach(report.warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                        }
                    }
                }
            } else {
                Section { ProgressView("Checking managed storage…").controlSize(.small) }
            }
            Section {
                Button("Open Recovery Center…") { store.section = .recovery }
            } footer: {
                Text("Diagnostics are read-only. Review supported actions in Recovery Center.")
            }
        }.formStyle(.grouped)
    }

    private func summary(_ report: DoctorReport) -> some View {
        let attention = report.summary.needsAttention + report.summary.unableToVerify
        let checked = report.summary.checked
        let healthy = checked > 0 && attention == 0
        let color: Color = healthy ? .green : checked == 0 ? .blue : .orange
        return HStack(spacing: 10) {
            Image(systemName: healthy ? "checkmark.shield.fill" : checked == 0 ? "externaldrive" : "exclamationmark.shield.fill")
                .font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(healthy ? "All checks passed." : checked == 0 ? "Ready for your first check." : "A few items need a closer look.")
                    .fontWeight(.medium)
                Text(checked == 0 ? "No managed items were found in the current scope." : "\(checked) items checked across the current storage scope.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3)
    }
}

struct GUIHistoryView: View {
    @ObservedObject var store: GUIStore
    var body: some View {
        Form {
            Section {
                if store.historyEntries.isEmpty {
                    Text("No recorded operations. Dry-run previews do not create history entries.").foregroundStyle(.secondary)
                }
                ForEach(Array(store.historyEntries.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: entry.outcome == .success ? "checkmark.circle" : "exclamationmark.circle")
                            .foregroundStyle(entry.outcome == .success ? .green : .orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.subject).fontWeight(.medium)
                            Text(entry.command).font(.caption).foregroundStyle(.secondary)
                            if let detail = entry.detail { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(GUIFormat.date(entry.timestamp)).font(.caption).foregroundStyle(.secondary)
                            GUIBadge(title: entry.outcome.rawValue.capitalized, color: entry.outcome == .success ? .green : .orange)
                        }
                    }.padding(.vertical, 3)
                }
            } footer: {
                Text("History is a reference log. Storage health comes from Diagnostics.")
            }
        }.formStyle(.grouped)
    }
}

private struct GUIDataRow: View {
    let name: String
    let detail: String
    let size: UInt64
    let symbol: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Text(GUIFormat.bytes(size)).foregroundStyle(.secondary).monospacedDigit()
        }.padding(.vertical, 3)
    }
}
