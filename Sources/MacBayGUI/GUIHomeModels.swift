import Foundation
import MacBayKit

/// One thing on the home screen that waits for the person, in the words of what happened.
public struct GUIAttentionItem: Identifiable, Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case update(GUIUpdateRequest)
        case open(GUISection)
    }
    public let id: String
    public let title: String
    public let detail: String
    public let buttonTitle: String
    public let action: Action
}

extension GUIStore {
    /// Apps that can move now. An app that is local only for its update goes back through that workflow.
    public var moveCandidates: [GUIApplication] {
        applications.filter { !$0.isExternal && $0.canPreview && updateRecord(for: $0) == nil }
    }
    public var moveCandidateBytes: UInt64 { moveCandidates.reduce(0) { $0 + ($1.sizeBytes ?? 0) } }
    public var removableCacheBytes: UInt64 { cacheItems.filter { !$0.isRunning }.reduce(0) { $0 + $1.sizeBytes } }
    /// Moving needs a chosen drive, so without one only caches count.
    public var reclaimableBytes: UInt64 { (selectedVolume == nil ? 0 : moveCandidateBytes) + removableCacheBytes }

    public func updateRecord(for app: GUIApplication) -> UpdateWorkflowRecord? {
        updateRecords.first { $0.sourcePath == app.path }
    }
    public func volumeName(for app: GUIApplication) -> String? {
        guard let external = app.externalPath else { return nil }
        return statusReport?.externalVolumes.first { external.hasPrefix($0.path + "/") }?.name
    }

    /// True only when every check finished, so a failed check never looks like a clean result.
    public var hasCompleteAttention: Bool {
        doctorReport != nil && recoverySnapshot != nil && doctorError == nil && recoveryError == nil && updateError == nil
    }
    public var attentionItems: [GUIAttentionItem] {
        var items = updateRecords.map { record -> GUIAttentionItem in
            let name = Self.displayName(record.appName), ready = record.phase == .awaitingUpdate
            return GUIAttentionItem(id: "update|" + record.sourcePath,
                title: ready ? "\(name) is waiting to go back to \(record.volumeName)" : "Preparing \(name) for its update was interrupted",
                detail: ready ? "Update \(name), quit it, then return it to the drive." : "Continue to get it ready for the update.",
                buttonTitle: ready ? "Return to Drive…" : "Continue…",
                action: .update(GUIUpdateRequest(action: ready ? .finish : .begin, appPath: record.sourcePath, expectedRecord: record)))
        }
        let interrupted = (recoverySnapshot?.items ?? []).filter { $0.source != .update }
        items += interrupted.map { item in
            GUIAttentionItem(id: "recovery|" + item.id, title: Self.interruptedTitle(item),
                             detail: "See what happened and the next step before you change anything.",
                             buttonTitle: "See Next Step", action: .open(.recovery))
        }
        // Interrupted operations are Diagnostics findings too. Count each problem once.
        let listed = doctorReport?.findings.filter { $0.code == .incompleteOperation }.count ?? 0
        let others = max(0, (attentionCount ?? 0) - (recoverySnapshot == nil ? 0 : listed))
        if others > 0 {
            items.append(GUIAttentionItem(id: "diagnostics", title: others == 1 ? "1 moved item needs a check" : "\(others) moved items need a check",
                detail: "MacBay found something unexpected in a file, link, or record.", buttonTitle: "See Details", action: .open(.diagnostics)))
        }
        if doctorError != nil || recoveryError != nil || updateError != nil {
            let section: GUISection = doctorError != nil ? .diagnostics : recoveryError != nil ? .recovery : .updates
            items.append(GUIAttentionItem(id: "unchecked", title: "MacBay couldn't finish its checks",
                detail: "Some problems may not be listed here.", buttonTitle: "See Details", action: .open(section)))
        }
        return items
    }

    private static func displayName(_ name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
    private static func interruptedTitle(_ item: GUIRecoveryItem) -> String {
        let name = displayName(item.name)
        switch item.source {
        case .move: return "Moving \(name) was interrupted"
        case .restore: return "Moving \(name) back to this Mac was interrupted"
        case .repair: return "Repairing \(name) was interrupted"
        case .adopt: return "Setting up \(name) on the drive was interrupted"
        case .update, .unknown: return "An operation on \(name) was interrupted"
        }
    }
}

extension GUIApplication {
    /// What the state means for the person, instead of the name of the state.
    func explanation(volumeName: String?) -> String {
        switch state {
        case .ready: return "Can be moved"
        case .review: return "Can be moved, but check the warnings first"
        case .blocked: return "Can't be moved safely"
        case .external: return "Opens from \(volumeName ?? "the external drive")"
        case .unmanaged: return "On an external drive, but not set up in MacBay"
        case .unverified: return "MacBay couldn't check this app"
        case .unavailable: return "Its drive or external copy can't be found"
        }
    }
}
