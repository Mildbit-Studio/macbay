import AppKit
import MacBayKit
import SwiftUI

struct GUIApplicationsView: View {
    @ObservedObject var store: GUIStore
    @AppStorage("macbay.gui.compactRows") private var compactRows = false
    @State private var detailID: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                GUIVolumePicker(store: store, title: "Move to")
                Spacer(minLength: 8)
                GUISearchField(text: $store.search, focusRequest: store.searchFocusRequest).frame(width: 180)
            }.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            if !store.hasScanned {
                GUIEmptyView(symbol: "magnifyingglass", title: "Checking your apps…",
                             message: "The first check reads app sizes and what can be moved.")
            } else if store.visibleApplications.isEmpty {
                GUIEmptyView(symbol: "app.dashed", title: store.search.isEmpty ? "No large apps found" : "No matching apps",
                             message: store.search.isEmpty ? store.scanReport?.warnings.first ?? sizeNote : "Try another name.")
            } else {
                list
            }
        }
    }

    private var list: some View {
        let local = store.visibleApplications.filter { !$0.isExternal }
        let external = store.visibleApplications.filter(\.isExternal)
        return Form {
            if !local.isEmpty {
                Section {
                    ForEach(local) { row($0) }
                } header: {
                    Text("On This Mac")
                } footer: {
                    Text((store.selectedVolume == nil ? "Choose an external drive above to move apps. " : "Moved apps open the same way as before. ") + sizeNote)
                }
            }
            if !external.isEmpty {
                Section {
                    ForEach(external) { row($0) }
                } header: {
                    Text("On External Drives")
                } footer: {
                    Text("Update… brings an app back to this Mac so its own updater can run.")
                }
            }
        }.formStyle(.grouped)
    }

    private var sizeNote: String {
        "Apps smaller than \(GUIFormat.bytes(store.scanReport?.minimumApplicationSizeBytes ?? AppScanner.defaultMinimumApplicationSizeBytes)) aren't listed."
    }

    private func row(_ app: GUIApplication) -> some View {
        let record = store.updateRecord(for: app)
        return HStack(spacing: 10) {
            GUIAppIcon(app: app, demo: store.isDemo).frame(width: compactRows ? 22 : 30, height: compactRows ? 22 : 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName).fontWeight(.medium).lineLimit(1)
                Text(record == nil ? app.explanation(volumeName: store.volumeName(for: app)) : "On this Mac for its update")
                    .font(.caption).foregroundStyle(app.state == .review && record == nil ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(GUIFormat.bytes(app.sizeBytes)).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing: 8) { actions(app, record: record) }.frame(minWidth: 128, alignment: .trailing).fixedSize()
            Button { detailID = app.id } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless).help("Show details")
                .accessibilityLabel("Show \(app.displayName) details")
                .popover(isPresented: Binding(get: { detailID == app.id }, set: { if !$0, detailID == app.id { detailID = nil } })) {
                    details(app).frame(width: 300)
                }
        }
        .padding(.vertical, compactRows ? 0 : 3)
        .contextMenu {
            Button("Show in Finder") { GUIFileActions.reveal(app.path) }.disabled(store.isDemo)
            Button("Copy App Path") { GUIFileActions.copyPath(app.path) }
            if let external = app.externalPath {
                Button("Copy External Path") { GUIFileActions.copyPath(external) }
            }
        }
    }

    @ViewBuilder private func actions(_ app: GUIApplication, record: UpdateWorkflowRecord?) -> some View {
        if let record {
            let ready = record.phase == .awaitingUpdate
            Button(ready ? "Return to Drive…" : "Continue…") {
                update(GUIUpdateRequest(action: ready ? .finish : .begin, appPath: app.path, expectedRecord: record))
            }
            .accessibilityLabel(ready ? "Return \(app.displayName) to its drive" : "Continue preparing " + app.displayName)
            .disabled(!store.canPrepareWorkflow)
        } else if app.isRestore {
            Button("Update…") { update(GUIUpdateRequest(action: .begin, appPath: app.path)) }
                .accessibilityLabel("Update " + app.displayName).disabled(!store.canPrepareWorkflow)
            Button("Move to Mac…") { Task { await store.previewApplication(app) } }
                .accessibilityLabel("Move \(app.displayName) back to this Mac").disabled(!store.canPreview(app))
        } else if app.canPreview {
            Button(app.state == .review ? "Review…" : "Move…") { Task { await store.previewApplication(app) } }
                .accessibilityLabel((app.state == .review ? "Review moving " : "Move ") + app.displayName)
                .accessibilityIdentifier("preview-application")
                .disabled(!store.canPreview(app))
        } else {
            Button("Why?") { detailID = app.id }
                .accessibilityLabel("Why \(app.displayName) can't be moved")
        }
    }

    private func update(_ request: GUIUpdateRequest) { Task { await store.previewUpdate(request) } }

    private func details(_ app: GUIApplication) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName).font(.headline)
                Text(app.explanation(volumeName: store.volumeName(for: app))).foregroundStyle(.secondary)
            }
            let explanations = GUICompatibilityText.explain(app.reasons)
            ForEach(explanations, id: \.self) { reason in
                Text(reason).fixedSize(horizontal: false, vertical: true)
            }
            if !app.reasons.isEmpty, explanations != app.reasons {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Technical reason").font(.caption).foregroundStyle(.secondary)
                    Text(app.reasons.joined(separator: "\n")).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("App location").font(.caption).foregroundStyle(.secondary)
                GUIPathActions(path: app.path, demo: store.isDemo)
            }
            if let target = app.externalPath {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stored at").font(.caption).foregroundStyle(.secondary)
                    Text(target).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if [.unmanaged, .unverified, .unavailable].contains(app.state) {
                Button("Open Diagnostics") { detailID = nil; store.section = .diagnostics }.controlSize(.small)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GUIAppIcon: View {
    let app: GUIApplication
    let demo: Bool
    var body: some View {
        if demo {
            Image(systemName: app.name == "Xcode.app" ? "hammer.fill" : app.name == "Android Studio.app" ? "gearshape.fill" : "app.fill")
                .resizable().scaledToFit().padding(5).foregroundStyle(.blue)
                .background(.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().scaledToFit()
        }
    }
}
