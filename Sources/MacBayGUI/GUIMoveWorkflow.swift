import Foundation
import MacBayKit

/// The confirmation and result text for moving an app, shared by the live and demo services.
enum GUIMoveWorkflow {
    struct Space {
        let available: UInt64?
        let freeAfterCopy: Int64?
        let shortfall: UInt64
        let isSufficient: Bool
    }

    static func preview(app: GUIApplication, driveName: String, report: MigrationResult, space: Space,
                        requiresRisk: Bool, technical: [GUIInfoRow]) -> GUIActionPreview {
        let name = app.displayName, restore = app.isRestore
        let target = restore ? "this Mac" : driveName
        var rows = [GUIInfoRow("From", restore ? driveName : "This Mac"), GUIInfoRow("To", restore ? "This Mac" : driveName),
                    GUIInfoRow("App size", GUIFormat.bytes(report.sizeBytes))]
        if space.shortfall > 0 {
            rows.append(GUIInfoRow("Free space there", GUIFormat.bytes(space.available)))
            rows.append(GUIInfoRow("More space needed", GUIFormat.bytes(space.shortfall)))
        } else if let after = space.freeAfterCopy, after >= 0 {
            rows.append(GUIInfoRow("Free space there after", GUIFormat.bytes(UInt64(after))))
        } else {
            rows.append(GUIInfoRow("Free space there", GUIFormat.bytes(space.available)))
        }
        let detail = GUIPreview(title: "Move \(name) to \(target)?",
            subtitle: restore ? "It will open without the external drive again."
                              : "It opens the same way as before, while \(driveName) is connected.",
            rows: rows,
            messages: restore
                ? ["MacBay checks the copy on this Mac before it removes the one on \(driveName)."]
                : ["MacBay checks the copy on \(driveName) before it removes the one on this Mac.",
                   "Some apps can't update themselves from an external drive. If that happens, use Update… next to the app."],
            needsReview: requiresRisk || !space.isSufficient,
            warnings: warnings(requiresRisk: requiresRisk, reasons: report.compatibility?.reasons ?? app.reasons),
            technicalRows: [GUIInfoRow("Current location", report.sourcePath), GUIInfoRow("New location", report.destinationPath)] + technical,
            technicalMessages: report.messages.filter { !$0.hasPrefix("Dry run:") })
        return GUIActionPreview(kind: .migration(restore ? .restore : .move), detail: detail,
            confirmTitle: restore ? "Move to This Mac" : "Move to Drive", requiresRiskAcknowledgment: requiresRisk,
            canExecute: space.isSufficient,
            blockedReason: space.isSufficient ? nil : "There isn't enough free space on \(target). Free up space, then try again.",
            reviewStatement: restore ? "Move \(name) back and remove its copy from \(driveName)."
                                     : "I understand \(name) needs \(driveName) connected to open.")
    }

    /// The person must accept these, so there is always something to read.
    static func warnings(requiresRisk: Bool, reasons: [String]) -> [String] {
        guard requiresRisk else { return [] }
        return reasons.isEmpty ? ["This app may show prompts or need extra steps after it moves."] : GUICompatibilityText.explain(reasons)
    }

    /// Keeps anything unexpected in view and folds away only the messages the confirmation already covered.
    static func result(action: ApplicationMigrationAction, name: String, driveName: String,
                       messages: [String], reviewed: [String], paths: [String]) -> GUIActionResult {
        let routine = Set(reviewed + ["Migration completed"])
        // Space figures are measured again when the move runs, so they differ from the reviewed ones.
        let isRoutine = { (message: String) in routine.contains(message) || message.hasPrefix("Space: ") }
        let move = action == .move
        return GUIActionResult(succeeded: true, title: move ? "\(name) moved to \(driveName)" : "\(name) moved to this Mac",
            messages: [move ? "Open it the same way as before. Keep \(driveName) connected while you use it."
                            : "It no longer needs \(driveName) to open."] + messages.filter { !isRoutine($0) },
            paths: paths, technicalMessages: messages.filter(isRoutine))
    }
}
