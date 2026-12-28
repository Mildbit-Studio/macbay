import Foundation
import MacBayKit

/// The confirmation and result text for clearing caches, shared by the live and demo services.
enum GUICleanupWorkflow {
    static func preview(_ items: [PurgeItem]) -> GUIActionPreview {
        let total = bytes(items)
        let groups: [(name: String, items: [PurgeItem])] = Dictionary(grouping: items, by: \.appName)
            .map { (name: $0.key, items: $0.value) }
            .sorted { bytes($0.items) == bytes($1.items) ? $0.name < $1.name : bytes($0.items) > bytes($1.items) }
        let rows: [GUIInfoRow] = groups.map { group in
            let count = group.items.count > 1 ? "\(group.items.count) items · " : ""
            return GUIInfoRow(group.name, count + GUIFormat.bytes(bytes(group.items)))
        }
        var messages = ["Apps rebuild or download caches again when they need them. The next launch may be slower."]
        if items.contains(where: { $0.category == .diagnosticLog }) {
            messages.append("Deleted logs can't be recovered. Keep them if you're reporting a problem.")
        }
        messages.append("MacBay skips an app's caches if you open it before this runs.")
        let technical = items.map { GUIInfoRow($0.appName, $0.path + " · " + GUIFormat.bytes($0.sizeBytes)) }
        return GUIActionPreview(kind: .cleanup,
            detail: GUIPreview(title: "Clear \(GUIFormat.bytes(total)) of caches?",
                subtitle: "Accounts, sign-ins, and settings stay.",
                rows: rows, messages: messages, technicalRows: technical),
            confirmTitle: "Clear Caches",
            reviewStatement: "I checked which apps are listed above.")
    }

    static func result(_ result: PurgeReport) -> GUIActionResult {
        let complete = result.failedItems.isEmpty && result.skippedItems.isEmpty
        var messages = ["Cleared \(GUIFormat.bytes(result.totalReclaimedBytes)). Free space on this Mac may change by a different amount."]
        for item in result.skippedItems {
            let reason = item.isRunning ? "the app is open. Quit it and try again." : "it changed. Check again before you retry."
            messages.append("Skipped \(item.appName): \(reason)\n\(item.path)")
        }
        for item in result.failedItems { messages.append("Couldn't clear \(item.path): \(item.reason)") }
        return GUIActionResult(succeeded: complete, title: complete ? "Caches cleared" : "Some caches weren't cleared",
                               messages: messages, technicalMessages: result.messages)
    }

    private static func bytes(_ items: [PurgeItem]) -> UInt64 { items.reduce(0) { $0 + $1.sizeBytes } }
}

extension PurgeCategory {
    /// Plain wording for the app. The CLI keeps `displayName`.
    var plainName: String {
        switch self {
        case .chromiumCache: return "Web content the app can load again"
        case .updateArchive: return "Downloaded update files"
        case .homebrewCache: return "Homebrew downloads"
        case .diagnosticLog: return "Diagnostic logs"
        }
    }
}
