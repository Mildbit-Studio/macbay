import Foundation
import MacBayKit

public struct GUIXcodeSelection: Equatable, Sendable {
    public enum DerivedDataAction: String, CaseIterable, Sendable {
        case keep = "Keep on This Mac"
        case move = "Move to the Drive"
        case clean = "Delete"
    }
    public var moveDeviceSupport = true
    public var moveArchives = true
    public var derivedData: DerivedDataAction = .keep
    public var cleanCaches = false
    public var deleteUnavailableSimulators = false
    public init() {}

    public var options: XcodeDoctorOptions {
        XcodeDoctorOptions(externalizeDeviceSupport: moveDeviceSupport, externalizeArchives: moveArchives,
            externalizeDerivedData: derivedData == .move, cleanDerivedData: derivedData == .clean,
            cleanCaches: cleanCaches, deleteUnavailableSimulators: deleteUnavailableSimulators)
    }
    public var hasActions: Bool { !options.actionDescriptions.isEmpty }
}

enum GUIXcodeWorkflow {
    /// Finder names of the Xcode folders, with what is in them.
    static func plainName(_ folder: String) -> String {
        switch folder {
        case "iOS DeviceSupport": return "Device support files"
        case "Archives": return "App archives"
        case "DerivedData": return "Build data"
        default: return folder
        }
    }

    static func preview(_ plan: XcodeStoragePlan, driveName: String? = nil) -> GUIActionPreview {
        let drive = driveName ?? URL(fileURLWithPath: plan.volumePath).lastPathComponent
        let options = plan.options
        let migrations = [plan.report.deviceSupport, plan.report.archives, plan.report.derivedData].compactMap { $0 }
        let moving = migrations.filter { !isAlreadyMoved($0) }
        let removesData = options.cleanDerivedData || options.cleanCaches || options.deleteUnavailableSimulators
        let hasChanges = plan.requiredBytes > 0 || plan.report.freedBytes > 0 || !plan.unavailableSimulatorIDs.isEmpty

        var rows = migrations.map {
            GUIInfoRow(plainName($0.name), isAlreadyMoved($0) ? "Already on an external drive" : "Move · " + GUIFormat.bytes($0.sizeBytes))
        }
        if options.cleanDerivedData { rows.append(GUIInfoRow("Build data", "Delete")) }
        if options.cleanCaches { rows.append(GUIInfoRow("Caches", "Delete")) }
        if options.deleteUnavailableSimulators {
            let count = plan.unavailableSimulatorIDs.count
            rows.append(GUIInfoRow("Unavailable simulators", count == 0 ? "None found" : "Delete · \(count)"))
        }
        if options.cleanDerivedData || options.cleanCaches {
            rows.append(GUIInfoRow("Files to delete", GUIFormat.bytes(plan.report.freedBytes)))
        }
        if !moving.isEmpty {
            rows.append(GUIInfoRow("Free on the drive", GUIFormat.bytes(plan.availableBytes)))
        }

        var technical = [GUIInfoRow("Drive", plan.volumePath), GUIInfoRow("Drive UUID", plan.volumeUUID ?? "Unavailable")]
        for migration in migrations {
            technical += [GUIInfoRow(migration.name, migration.sourcePath), GUIInfoRow(migration.name + " on drive", migration.destinationPath)]
        }
        technical += [plan.report.derivedDataCleanup, plan.report.cacheCleanup].compactMap { $0 }.map { GUIInfoRow($0.command, $0.output) }
        if !plan.unavailableSimulatorIDs.isEmpty {
            technical.append(GUIInfoRow("Simulator IDs", plan.unavailableSimulatorIDs.joined(separator: "\n")))
        }

        let title = moving.isEmpty ? (removesData ? "Delete the selected Xcode data?" : "Move Xcode data to \(drive)?")
            : removesData ? "Move and delete Xcode data?" : "Move Xcode data to \(drive)?"
        return GUIActionPreview(kind: .xcode,
            detail: GUIPreview(title: title, subtitle: "Keep Xcode closed until this finishes.", rows: rows,
                messages: (moving.isEmpty ? [] : ["Xcode finds moved data in the same place, while \(drive) is connected."])
                    + (removesData ? ["Deleted items can't be recovered. Xcode creates build data and caches again when it needs them."] : []),
                needsReview: plan.report.hasFailures,
                warnings: plan.report.failedActions.map { $0.action + ": " + $0.reason },
                technicalRows: technical, technicalMessages: migrations.flatMap(\.messages)),
            confirmTitle: moving.isEmpty && removesData ? "Delete Data" : removesData ? "Move and Delete" : "Move to Drive",
            canExecute: hasChanges && !plan.report.hasFailures,
            requiresXcodeRemovalConfirmation: removesData,
            blockedReason: plan.report.hasFailures ? "MacBay couldn't prepare every selected item. Nothing was changed."
                : hasChanges ? nil : "There's nothing to move or delete for this selection.",
            reviewStatement: moving.isEmpty ? nil : "I understand Xcode needs \(drive) connected to use the moved data.")
    }

    /// The engine reports a folder that is already linked to a drive as a result with nothing to copy.
    private static func isAlreadyMoved(_ migration: MigrationResult) -> Bool {
        migration.messages.contains { $0.contains(" is already externalized to ") || $0.contains(" is already linked to ") }
    }

    static func result(_ report: XcodeDoctorReport, recoveryRecords: [MoveOperationRecord] = []) -> GUIActionResult {
        let migrations = [report.deviceSupport, report.archives, report.derivedData].compactMap { $0 }
        let cleanups = [report.derivedDataCleanup, report.cacheCleanup, report.simulatorCleanup].compactMap { $0 }
        var messages: [String] = []
        var technical: [String] = []
        var paths: [String] = []
        for migration in migrations {
            messages.append(plainName(migration.name) + (isAlreadyMoved(migration) ? ": already on an external drive." : ": moved to the drive."))
            // After a failure every engine message may matter, so none is folded away.
            if report.hasFailures { messages.append(contentsOf: migration.messages) }
            else { technical.append(contentsOf: migration.messages) }
            paths.append(migration.sourcePath)
            if report.hasFailures { paths.append(migration.destinationPath) }
        }
        for cleanup in cleanups {
            let text = "\(cleanup.command)\n\(cleanup.output)"
            if cleanup.succeeded { technical.append(text) } else { messages.append("Couldn't finish: " + text) }
        }
        if report.derivedDataCleanup != nil || report.cacheCleanup != nil {
            messages.append("Deleted \(GUIFormat.bytes(report.freedBytes)) of build data and caches. Free space may change by a different amount.")
        }
        if report.simulatorCleanup?.succeeded == true { messages.append("Unavailable simulators were cleaned up.") }
        for failure in report.failedActions {
            messages.append("\(failure.action): \(failure.reason)")
        }
        if !recoveryRecords.isEmpty {
            messages.append("A move was interrupted, and MacBay kept its copies. Open Recovery Center before you try again.")
        }
        for record in recoveryRecords {
            paths.append(contentsOf: [record.sourcePath, record.destinationPath])
            if let backup = record.backupPath { paths.append(backup) }
        }
        return GUIActionResult(succeeded: !report.hasFailures,
            title: report.hasFailures ? "Some Xcode data needs attention" : "Xcode data updated",
            messages: messages, paths: paths, canOpenRecovery: !recoveryRecords.isEmpty, technicalMessages: technical)
    }
}
