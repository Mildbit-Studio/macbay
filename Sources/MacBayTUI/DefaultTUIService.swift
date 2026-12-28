import Foundation
import MacBayKit

public struct DefaultTUIService: @unchecked Sendable, TUIServiceProtocol {
    private let fileManager: FileManager
    private let service: MacBayService
    private let volumeManager: VolumeManager
    private let configStore: ConfigStore
    private let applicationDirectories: [URL]?
    private let historyStore: HistoryStore

    public init(
        fileManager: FileManager = .default,
        service: MacBayService? = nil,
        volumeManager: VolumeManager? = nil,
        configStore: ConfigStore? = nil,
        applicationDirectories: [URL]? = nil,
        historyStore: HistoryStore = HistoryStore()
    ) {
        self.fileManager = fileManager
        self.service = service ?? MacBayService(fileManager: fileManager, historyStore: historyStore)
        self.volumeManager = volumeManager ?? VolumeManager(fileManager: fileManager)
        self.configStore = configStore ?? ConfigStore(fileManager: fileManager)
        self.applicationDirectories = applicationDirectories
        self.historyStore = historyStore
    }

    public func scanPurge() throws -> [PurgeItem] {
        service.scanPurge()
    }

    public func history(limit: Int?) -> [HistoryEntry] {
        service.history(limit: limit)
    }

    public func planUndo() throws -> UndoPlan {
        try service.planUndo()
    }

    public func undo(_ plan: UndoPlan, volumePath: String?, dryRun: Bool, progress: ProgressHandler?) throws -> UndoReport {
        try service.undo(plan, volumePath: volumePath, dryRun: dryRun, progress: progress)
    }

    public func isXcodeRunning() throws -> Bool { try service.isXcodeRunning() }

    public func planXcode(volumePath: String, options: XcodeDoctorOptions) throws -> XcodeStoragePlan {
        try service.planXcode(volumePath: volumePath, options: options)
    }

    public func executeXcode(plan: XcodeStoragePlan) throws -> XcodeDoctorReport {
        try service.executeXcode(plan: plan)
    }

    public func executePurge(items: [PurgeItem]) throws -> PurgeReport {
        guard !items.isEmpty else {
            return PurgeReport(dryRun: false, purgedItems: [], totalReclaimedBytes: 0)
        }
        do {
            let report = try service.purge(items: items, dryRun: false)
            historyStore.record(HistoryEntry(
                command: "purge", subject: "\(report.purgedItems.count) item(s)",
                outcome: report.failedItems.isEmpty ? .success : .partial,
                detail: "freed \(OutputFormatter.humanBytes(report.totalReclaimedBytes))"
                    + (report.failedItems.isEmpty ? "" : ", \(report.failedItems.count) failed")
            ))
            return report
        } catch {
            historyStore.record(HistoryEntry(
                command: "purge", subject: "\(items.count) item(s)",
                outcome: .failure, detail: error.localizedDescription
            ))
            throw error
        }
    }

    private func recoveryVolume(finding: DoctorFinding) throws -> String {
        guard finding.paths.count >= 2 else { throw MacBayError.unsupportedOperation("Missing external path") }
        var path = URL(fileURLWithPath: finding.paths[1]).standardizedFileURL
        while !fileManager.fileExists(atPath: path.path), path.path != "/" { path.deleteLastPathComponent() }
        guard let volume = volumePath(containing: path.path),
              try eligibleVolumes().contains(where: { $0.path == volume }) else {
            throw MacBayError.invalidVolume("Connect the external drive for this finding and refresh diagnosis.")
        }
        return volume
    }

    public func compareRepair(finding: DoctorFinding) throws -> RepairComparison {
        guard finding.code == .localDataDetected, finding.name.hasSuffix(".app") else {
            throw MacBayError.unsupportedOperation("This finding does not describe duplicate applications.")
        }
        let comparison = try service.compareApp(appName: finding.name, volumePath: recoveryVolume(finding: finding))
        guard comparison.localCopy.path == finding.paths[0], comparison.externalCopy.path == finding.paths[1] else {
            throw MacBayError.unsupportedOperation("Application paths changed. Refresh diagnosis before repairing.")
        }
        return comparison
    }

    public func planRepair(comparison: RepairComparison, action: RepairAction) throws -> RepairPlan {
        let plan = try service.planRepair(appName: comparison.appName, action: action, volumePath: comparison.volumePath)
        guard plan.localURL.path == comparison.localCopy.path, plan.externalURL.path == comparison.externalCopy.path else {
            throw MacBayError.unsupportedOperation("Application paths changed. Refresh diagnosis.")
        }
        return plan
    }

    public func executeRepair(plan: RepairPlan, force: Bool) throws -> RepairExecutionResult {
        // Re-plan immediately before mutation; do not execute a stale confirmation.
        let current = try service.planRepair(appName: plan.appName, action: plan.action, volumePath: plan.volumeURL.path)
        guard current.localURL == plan.localURL, current.externalURL == plan.externalURL,
              current.status == plan.status, current.sizeBytes == plan.sizeBytes,
              current.requiredExternalSpaceBytes == plan.requiredExternalSpaceBytes else {
            throw MacBayError.unsupportedOperation("Repair conditions changed. Review a new preview before retrying.")
        }
        return try service.executeRepair(plan: plan, force: force)
    }

    public func previewRollback(finding: DoctorFinding) throws -> RepairJournalRecord {
        let volume = try recoveryVolume(finding: finding)
        guard finding.code == .incompleteOperation,
              let record = DarwinRepairJournal(fileManager: fileManager).load(appName: finding.name, on: URL(fileURLWithPath: volume)),
              record.localPath == finding.paths[0], record.externalPath == finding.paths[1],
              record.volumePath == volume, record.phase != .completed else {
            throw MacBayError.unsupportedOperation("No matching interrupted repair journal. Follow this finding's guidance; adoption recovery is a separate operation.")
        }
        return record
    }

    public func executeRollback(record: RepairJournalRecord) throws -> RepairExecutionResult {
        guard DarwinRepairJournal(fileManager: fileManager).load(appName: record.appName, on: URL(fileURLWithPath: record.volumePath)) == record else {
            throw MacBayError.unsupportedOperation("Repair journal changed. Refresh diagnosis before rollback.")
        }
        guard try eligibleVolumes().contains(where: { $0.path == record.volumePath }) else {
            throw MacBayError.invalidVolume("Reconnect the repair volume before rollback.")
        }
        let inspector = ProcessInspector(fileManager: fileManager)
        for path in [record.localPath, record.externalPath, record.backupPath, record.localBackupPath, record.stagingPath] {
            if fileManager.fileExists(atPath: path) {
                try inspector.assertSafeToMove(path: URL(fileURLWithPath: path))
            }
        }
        return try service.rollbackRepair(appName: record.appName, volumePath: record.volumePath)
    }

    public func loadRecoverySnapshot() throws -> RecoverySnapshot {
        let doctor = try service.doctor(volumePath: nil)
        var items = doctor.findings
            .filter { $0.code == .incompleteOperation }
            .map(recoveryItem(for:))

        do {
            items.append(contentsOf: try service.updateStatus().map(updateRecoveryItem))
        } catch {
            items.append(RecoveryItem(
                id: "update-state|unreadable",
                source: .update,
                name: "Update workflow state",
                phase: nil,
                detail: "Update workflow records could not be read: \(error.localizedDescription)",
                paths: [],
                volumePath: nil,
                capability: .manual(command: "mb update status"),
                guidance: "Run 'mb update status' to inspect the update workflow state. No changes are made from this screen."
            ))
        }

        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.id).inserted }
        return RecoverySnapshot(
            doctor: doctor,
            items: unique.sorted(by: Self.recoveryItemOrder)
        )
    }

    private func recoveryItem(for finding: DoctorFinding) -> RecoveryItem {
        let volumePath: String
        do {
            volumePath = try recoveryVolume(finding: finding)
        } catch {
            return RecoveryItem(
                id: "manual|\(finding.code.rawValue)|\(finding.name)|\(finding.paths.joined(separator: "|"))",
                source: .unknown,
                name: finding.name,
                phase: nil,
                detail: finding.detail,
                paths: finding.paths,
                volumePath: nil,
                capability: .manual(command: nil),
                guidance: "Reconnect the volume used by this operation, then refresh the Recovery Center. \(finding.recommendation)",
                doctorFinding: finding
            )
        }

        let volumeURL = URL(fileURLWithPath: volumePath)

        if let record = DarwinRepairJournal(fileManager: fileManager).load(appName: finding.name, on: volumeURL),
           record.phase != .completed,
           samePath(record.volumePath, volumePath),
           finding.paths.count >= 2,
           samePath(record.localPath, finding.paths[0]),
           samePath(record.externalPath, finding.paths[1]) {
            return RecoveryItem(
                id: "repair|\(record.id)|\(volumePath)",
                source: .repair,
                name: finding.name,
                phase: record.phase.rawValue,
                detail: "Interrupted repair stopped at phase \(record.phase.rawValue). The local and external copies and the manifest may be in an intermediate state.",
                paths: [record.localPath, record.externalPath, record.backupPath, record.stagingPath, record.localBackupPath]
                    .filter { !$0.isEmpty },
                volumePath: volumePath,
                capability: .rollback,
                guidance: "MacBay can roll back this repair from its recorded journal. Review the rollback preview; cancelling makes no changes.",
                doctorFinding: finding
            )
        }

        if let record = OperationJournal(fileManager: fileManager).load(for: finding.name, on: volumeURL),
           record.phase != .completed,
           samePath(record.volumePath, volumePath),
           finding.paths.count >= 2,
           samePath(record.sourcePath, finding.paths[0]),
           samePath(record.targetExternalPath, finding.paths[1]) {
            let command = "mb adopt \"\(finding.name)\" --volume \"\(volumePath)\" --dry-run"
            return RecoveryItem(
                id: "adopt|\(record.id)|\(volumePath)",
                source: .adopt,
                name: finding.name,
                phase: record.phase.rawValue,
                detail: "Interrupted adoption stopped at phase \(record.phase.rawValue). The external copy, link, or manifest record may be incomplete.",
                paths: [record.sourcePath, record.originalExternalPath, record.targetExternalPath],
                volumePath: volumePath,
                capability: .retryViaCLI(command: command),
                guidance: "The TUI does not resume adoption in this version. Inspect the paths, run the dry-run command below, then rerun without --dry-run. 'mb adopt' reuses the recorded journal.",
                doctorFinding: finding
            )
        }

        if let record = OperationJournal(fileManager: fileManager).listIncompleteMoves(on: volumeURL).first(where: {
            samePath($0.volumePath, volumePath)
                && finding.paths.count >= 2
                && samePath($0.sourcePath, finding.paths[0])
                && samePath($0.destinationPath, finding.paths[1])
                && ($0.matches(finding) || $0.backupPath == nil || finding.paths.count < 3)
        }) {
            if let app = record.appRecoveryCommand(quotedVolume: "\"\(volumePath)\"", fileManager: fileManager) {
                return RecoveryItem(
                    id: "\(record.kind.rawValue)|\(record.id)|\(volumePath)",
                    source: record.kind == .move ? .move : .restore,
                    name: record.name,
                    phase: record.phase.rawValue,
                    detail: finding.detail,
                    paths: record.recordedPaths,
                    volumePath: volumePath,
                    capability: .manual(command: app.command),
                    guidance: finding.recommendation,
                    doctorFinding: finding
                )
            }
            switch record.kind {
            case .move:
                if record.phase == .linkSwapped || record.phase == .manifestSaved {
                    return RecoveryItem(
                        id: "move|\(record.id)|\(volumePath)",
                        source: .move,
                        name: record.name,
                        phase: record.phase.rawValue,
                        detail: "Interrupted move reached phase \(record.phase.rawValue). The source link was replaced, but the manifest may not be saved.",
                        paths: [record.sourcePath, record.destinationPath],
                        volumePath: volumePath,
                        capability: .manual(command: "mb doctor --fix --dry-run"),
                        guidance: "Run 'mb doctor --fix --dry-run', review the planned link and record repairs, then run 'mb doctor --fix'. Inspect both paths if the dry run does not cover the finding.",
                        doctorFinding: finding
                    )
                }
                let command = "mb move \"\(record.sourcePath)\" --volume \"\(volumePath)\" --dry-run"
                return RecoveryItem(
                    id: "move|\(record.id)|\(volumePath)",
                    source: .move,
                    name: record.name,
                    phase: record.phase.rawValue,
                    detail: "Interrupted move stopped at phase \(record.phase.rawValue). The external copy may be partial or orphaned.",
                    paths: [record.sourcePath, record.destinationPath],
                    volumePath: volumePath,
                    capability: .retryViaCLI(command: command),
                    guidance: "Reconnect the volume, inspect any partial copy at the destination, then run the dry-run command below before retrying the move.",
                    doctorFinding: finding
                )
            case .restore:
                let command = "mb unmove \"\(record.sourcePath)\" --dry-run"
                return RecoveryItem(
                    id: "restore|\(record.id)|\(volumePath)",
                    source: .restore,
                    name: record.name,
                    phase: record.phase.rawValue,
                    detail: "Interrupted restore stopped at phase \(record.phase.rawValue). The internal and external copies may both contain staged data.",
                    paths: [record.sourcePath, record.destinationPath],
                    volumePath: volumePath,
                    capability: .retryViaCLI(command: command),
                    guidance: "Inspect both paths before retrying. Run the dry-run command below, then rerun without --dry-run after reviewing the output.",
                    doctorFinding: finding
                )
            }
        }

        return RecoveryItem(
            id: "manual|\(finding.code.rawValue)|\(finding.name)|\(finding.paths.joined(separator: "|"))",
            source: .unknown,
            name: finding.name,
            phase: nil,
            detail: finding.detail,
            paths: finding.paths,
            volumePath: volumePath,
            capability: .manual(command: nil),
            guidance: "No matching journal could be validated for this finding. \(finding.recommendation) Refresh diagnosis before retrying."
        )
    }

    private func updateRecoveryItem(_ record: UpdateWorkflowRecord) -> RecoveryItem {
        let phaseText: String
        switch record.phase {
        case .preparing:
            phaseText = "preparing"
        case .awaitingUpdate:
            phaseText = "awaiting the vendor update"
        }

        let volumeAvailable = (try? eligibleVolumes().contains { samePath($0.path, record.volumePath) }) ?? false
        let finishCommand = "mb update finish \"\(record.appName)\" --dry-run"
        let capability: RecoveryCapability = volumeAvailable
            ? .finishViaCLI(command: finishCommand)
            : .manual(command: "mb update status")
        let guidance = volumeAvailable
            ? "The update workflow is \(phaseText). Run 'mb update status' to confirm the recorded state, then preview 'mb update finish'. The TUI does not run vendor updaters in this version."
            : "Reconnect \(record.volumeName) (\(record.volumePath)) before finishing the update. Run 'mb update status' to inspect the record."

        return RecoveryItem(
            id: "update|\(record.appName.lowercased())",
            source: .update,
            name: record.appName,
            phase: record.phase.rawValue,
            detail: "Update workflow started \(record.startedAt) and is \(phaseText). The app is kept in /Applications with its workflow record until the update is finished.",
            paths: [record.sourcePath, record.externalPath],
            volumePath: record.volumePath,
            capability: capability,
            guidance: guidance
        )
    }

    private func samePath(_ lhs: String, _ rhs: String) -> Bool {
        let left = URL(fileURLWithPath: lhs).standardizedFileURL.path
        let right = URL(fileURLWithPath: rhs).standardizedFileURL.path
        return left.caseInsensitiveCompare(right) == .orderedSame
    }

    private static func recoveryItemOrder(_ lhs: RecoveryItem, _ rhs: RecoveryItem) -> Bool {
        if lhs.source.sortOrder != rhs.source.sortOrder {
            return lhs.source.sortOrder < rhs.source.sortOrder
        }
        let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return lhs.id < rhs.id
    }

    public func loadStatus() throws -> StatusReport {
        try service.status()
    }

    public func loadScan() throws -> ScanReport {
        if let applicationDirectories {
            return service.scan(applicationDirectories: applicationDirectories)
        } else {
            return service.scan()
        }
    }

    public func loadDoctor(volumePath: String?) throws -> DoctorReport {
        try service.doctor(volumePath: volumePath)
    }

    public func eligibleVolumes() throws -> [StorageVolume] {
        try volumeManager.externalVolumes()
    }

    public func defaultVolume() throws -> DefaultVolume? {
        try configStore.load().defaultVolume
    }

    public func dock(
        appName: String,
        volumePath: String?,
        dryRun: Bool,
        force: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        try service.dock(
            appName: appName,
            volumePath: volumePath,
            dryRun: dryRun,
            force: force,
            progress: progress
        )
    }

    public func undock(
        appName: String,
        volumePath: String?,
        dryRun: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        try service.undock(
            appName: appName,
            volumePath: volumePath,
            dryRun: dryRun,
            progress: progress
        )
    }

    public func explore(path: String) throws -> ExplorerScanReport {
        try service.explore(path: path)
    }

    public func exploreMovePreview(path: String, volumePath: String?) throws -> MigrationResult {
        try service.exploreMovePreview(path: path, volumePath: volumePath)
    }

    public func refreshExplorer(root: String, changedPaths: [String], droppedEvents: Bool) -> ExplorerRefreshResult? {
        service.refreshExplorer(root: root, changedPaths: changedPaths, droppedEvents: droppedEvents)
    }

    public func move(
        path: String,
        volumePath: String?,
        dryRun: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        try service.move(
            path: path,
            volumePath: volumePath,
            dryRun: dryRun,
            progress: progress
        )
    }

    public func volumePath(containing path: String) -> String? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard let values = try? url.resourceValues(forKeys: [.volumeURLKey]),
              let volumeURL = values.volume else {
            return nil
        }
        return volumeURL.standardizedFileURL.path
    }

    public func availableBytes(atPath path: String) -> UInt64? {
        guard let info = try? volumeManager.diskInfoProvider.diskInfo(for: path), info.totalBytes > 0 else { return nil }
        return info.availableBytes
    }

    public func planAdopt(
        appName: String,
        volumePath: String,
        progress: ProgressHandler?
    ) throws -> AdoptPlan {
        try service.planAdopt(appName: appName, volumePath: volumePath, progress: progress)
    }

    public func executeAdopt(
        plan: AdoptPlan,
        force: Bool,
        progress: ProgressHandler?
    ) throws -> AdoptExecutionResult {
        try service.executeAdopt(plan: plan, force: force, progress: progress)
    }
}
