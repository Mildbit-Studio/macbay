import MacBayKit
import SwiftUI

/// Answers three questions in order: how much space can I free, how, and does anything need me?
struct GUIOverviewView: View {
    @ObservedObject var store: GUIStore
    private static let visibleAttentionCount = 4

    var body: some View {
        Form {
            Section { storageSummary }
            if store.statusReport != nil {
                Section("Free Up Space") {
                    moveRow
                    cacheRow
                    row(symbol: GUISection.developer.symbol, title: "Move or clean up Xcode data",
                        detail: "Device support files, archives, and build data", size: nil) {
                        Button("Review") { store.section = .developer }.accessibilityLabel("Review Xcode data")
                    }
                }
                attention
                externalDrive
            }
            if !store.warnings.isEmpty {
                Section {
                    DisclosureGroup("Warnings (\(store.warnings.count))") {
                        ForEach(store.warnings, id: \.self) { warning in
                            Text(warning).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
        }.formStyle(.grouped)
    }

    @ViewBuilder private var storageSummary: some View {
        if let error = store.statusError {
            VStack(alignment: .leading, spacing: 6) {
                Label("Unable to read disk status", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(error).font(.caption).textSelection(.enabled)
            }
        } else if let mac = store.statusReport?.internalVolume {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text("\(GUIFormat.bytes(mac.availableBytes)) free of \(GUIFormat.bytes(mac.totalBytes)) on this Mac")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                GUIReclaimBar(volume: mac, reclaimable: isReady ? store.reclaimableBytes : 0)
            }.padding(.vertical, 4)
        } else {
            ProgressView("Reading storage…").controlSize(.small)
        }
    }

    private var isReady: Bool { store.hasScanned && store.hasScannedCaches }
    private var headline: String {
        guard isReady else { return "Checking what you can free up…" }
        let bytes = store.reclaimableBytes
        if bytes > 0 { return "You can free up to \(GUIFormat.bytes(bytes))" }
        return store.selectedVolume == nil && !store.moveCandidates.isEmpty
            ? "Choose an external drive to free up space" : "Nothing large to free up right now"
    }

    private var moveRow: some View {
        let count = store.moveCandidates.count
        let apps = count == 1 ? "1 large app" : "\(count) large apps"
        let title: String, detail: String
        if !store.hasScanned {
            (title, detail) = ("Checking your apps…", "This checks app sizes and what can be moved.")
        } else if count == 0 {
            (title, detail) = ("No large apps to move", "See the apps already on your drive.")
        } else if let volume = store.selectedVolume {
            (title, detail) = ("Move \(apps) to \(volume.name)", "They open the same way as before.")
        } else {
            (title, detail) = ("Move \(apps) to an external drive", "Connect or choose a drive below.")
        }
        return row(symbol: GUISection.applications.symbol, title: title, detail: detail,
                   size: count > 0 ? store.moveCandidateBytes : nil) {
            Button(count > 0 ? "Choose Apps" : "See Apps") { store.section = .applications }
                .guiButton(prominent: count > 0 && store.selectedVolume != nil)
        }
    }

    private var cacheRow: some View {
        let bytes = store.removableCacheBytes
        let title = !store.hasScannedCaches ? "Checking caches…" : bytes > 0 ? "Clear caches that apps can rebuild" : "No caches to clear"
        return row(symbol: GUISection.cleanup.symbol, title: title, detail: "Accounts, sign-ins, and settings stay.",
                   size: bytes > 0 ? bytes : nil) {
            Button("Review") { store.section = .cleanup }.accessibilityLabel("Review caches")
        }
    }

    @ViewBuilder private var attention: some View {
        let items = store.attentionItems
        Section("Needs You") {
            if items.isEmpty {
                if store.hasCompleteAttention {
                    Label("Nothing needs your attention.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    ProgressView("Checking moved items…").controlSize(.small)
                }
            }
            ForEach(items.prefix(Self.visibleAttentionCount)) { item in
                row(symbol: "exclamationmark.triangle", tint: .orange, title: item.title, detail: item.detail, size: nil) {
                    Button(item.buttonTitle) { perform(item.action) }
                        .accessibilityLabel(item.buttonTitle + " " + item.title)
                        .disabled(item.isUpdate && !store.canPrepareWorkflow)
                }
            }
            if items.count > Self.visibleAttentionCount {
                Text("\(items.count - Self.visibleAttentionCount) more in Recovery Center and Diagnostics")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var externalDrive: some View {
        Section("External Drive") {
            GUIVolumePicker(store: store, title: "Drive")
            if let volume = store.selectedVolume {
                Text("\(GUIFormat.bytes(volume.usedBytes)) of \(GUIFormat.bytes(volume.totalBytes)) used")
                    .foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text(store.statusReport?.externalVolumes.isEmpty == true
                    ? "Connect an external APFS drive to get started." : "Choose the drive to use with your Mac.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func perform(_ action: GUIAttentionItem.Action) {
        switch action {
        case .open(let section): store.section = section
        case .update(let request): Task { await store.previewUpdate(request) }
        }
    }

    private func row(symbol: String, tint: Color = .secondary, title: String, detail: String, size: UInt64?,
                     @ViewBuilder button: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let size { Text(GUIFormat.bytes(size)).foregroundStyle(.secondary).monospacedDigit() }
            button()
        }.padding(.vertical, 3)
    }
}

private extension GUIAttentionItem {
    var isUpdate: Bool { if case .update = action { return true } else { return false } }
}

/// Used space, with the part that can be freed marked at its end.
private struct GUIReclaimBar: View {
    let volume: StorageVolume
    let reclaimable: UInt64
    var body: some View {
        let total = Double(max(1, volume.totalBytes))
        let free = Double(min(reclaimable, volume.usedBytes)) / total
        let used = Double(volume.usedBytes) / total - free
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    Rectangle().fill(Color.secondary).frame(width: geometry.size.width * used)
                    Rectangle().fill(Color.accentColor).frame(width: geometry.size.width * free)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 8).background(.quaternary).clipShape(Capsule())
            HStack(spacing: 14) {
                legend("Used", .secondary)
                if reclaimable > 0 { legend("Can be freed", .accentColor) }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage on this Mac")
        .accessibilityValue("\(GUIFormat.bytes(volume.usedBytes)) used of \(GUIFormat.bytes(volume.totalBytes))"
            + (reclaimable > 0 ? ", up to \(GUIFormat.bytes(reclaimable)) can be freed" : ""))
    }
    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) { Circle().fill(color).frame(width: 7, height: 7); Text(title) }
    }
}
