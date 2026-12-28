import Foundation
import MacBayKit
@testable import MacBayTUI

/// Guards one fake value that a test and the TUI worker queues use from different threads.
/// A class, so that reaching the lock never touches unguarded storage.
@propertyWrapper
public final class Locked<Value> {
    private let lock = NSLock()
    private var value: Value

    public init(wrappedValue: Value) { value = wrappedValue }

    public var wrappedValue: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &value
        }
    }
}

public final class FakeTUIService: @unchecked Sendable, TUIServiceProtocol {
    @Locked public var statusToReturn: StatusReport
    @Locked public var scanToReturn: ScanReport
    @Locked public var doctorToReturn: DoctorReport
    @Locked public var eligibleVolumesToReturn: [StorageVolume]
    @Locked public var defaultVolumeToReturn: DefaultVolume?

    @Locked public var statusCalls = 0
    @Locked public var scanCalls = 0
    @Locked public var doctorCalls = 0
    @Locked public var dockCalls: [(appName: String, volumePath: String?, dryRun: Bool, force: Bool)] = []
    @Locked public var undockCalls: [(appName: String, volumePath: String?, dryRun: Bool)] = []
    @Locked public var moveCalls: [(path: String, volumePath: String?, dryRun: Bool)] = []
    @Locked public var exploreCalls: [String] = []
    @Locked public var exploreReportToReturn: ExplorerScanReport?
    @Locked public var exploreMovePreviewToReturn: MigrationResult?
    @Locked public var adoptPlanCalls: [(appName: String, volumePath: String)] = []
    @Locked public var adoptExecuteCalls: [(appName: String, force: Bool)] = []

    @Locked public var shouldThrowStatus: Error?
    @Locked public var shouldThrowScan: Error?
    @Locked public var shouldThrowDoctor: Error?
    @Locked public var shouldThrowDock: Error?
    @Locked public var shouldThrowUndock: Error?
    @Locked public var shouldThrowDockOnMutate: Error?
    @Locked public var shouldThrowUndockOnMutate: Error?
    @Locked public var shouldThrowPlanAdopt: Error?
    @Locked public var shouldThrowExecuteAdopt: Error?

    @Locked public var adoptPlanToReturn: AdoptPlan?
    @Locked public var adoptResultToReturn: AdoptExecutionResult?

    /// Per-app failures and drift used by batch tests. `*ErrorsByApp` fail dry runs and real runs.
    @Locked var dockErrorsByApp: [String: Error] = [:]
    @Locked var dockMutateErrorsByApp: [String: Error] = [:]
    @Locked var undockErrorsByApp: [String: Error] = [:]
    @Locked var undockMutateErrorsByApp: [String: Error] = [:]
    @Locked var destinationOverrides: [String: String] = [:]
    @Locked var compatibilityByApp: [String: CompatibilityAssessment] = [:]
    @Locked var availableBytesByPath: [String: UInt64] = [:]

    public func availableBytes(atPath path: String) -> UInt64? {
        availableBytesByPath[path]
    }

    /// Mount points the fake reports for `volumePath(containing:)`; the longest match wins.
    @Locked public var mountedVolumePaths: [String] = []

    /// Simulates slow storage/service calls so tests can observe in-flight request handling.
    @Locked public var artificialDelay: TimeInterval = 0
    @Locked var historyEntries: [HistoryEntry] = []
    @Locked var undoDryRunError: Error?
    @Locked var undoExecutionError: Error?
    @Locked var undoCalls: [(plan: UndoPlan, dryRun: Bool)] = []
    @Locked var onUndoExecution: (() -> Void)?

    public func history(limit: Int?) -> [HistoryEntry] {
        historyCalls += 1
        simulateWorkload()
        return limit.map { Array(historyEntries.prefix($0)) } ?? historyEntries
    }

    public func planUndo() throws -> UndoPlan {
        try UndoPlanner.plan(from: historyEntries)
    }

    public func undo(_ plan: UndoPlan, volumePath: String?, dryRun: Bool, progress: ProgressHandler?) throws -> UndoReport {
        undoCalls.append((plan, dryRun))
        simulateWorkload()
        if dryRun {
            if let undoDryRunError { throw undoDryRunError }
        } else {
            if let undoExecutionError { throw undoExecutionError }
            onUndoExecution?()
        }
        let result = MigrationResult(
            operation: plan.operation.rawValue, name: URL(fileURLWithPath: plan.target).lastPathComponent,
            sourcePath: "/Volumes/External/MacBay/" + plan.target, destinationPath: "/Applications/" + plan.target,
            sizeBytes: 2048, dryRun: dryRun, messages: [])
        return UndoReport(entry: plan.entry, command: plan.command, result: result, dryRun: dryRun)
    }

    @Locked var xcodeRunning = false
    @Locked var xcodeEnvironmentError: Error?
    @Locked var xcodePlanError: Error?
    @Locked var xcodeExecutionError: Error?
    @Locked var xcodePlans: [(String, XcodeDoctorOptions)] = []
    @Locked var xcodeExecutions: [XcodeStoragePlan] = []
    @Locked var xcodeReport = XcodeDoctorReport(simulatorCleanup: CommandResultSummary(command: "delete unavailable simulators", succeeded: true, output: "Done"))
    @Locked var xcodePlanReport = XcodeDoctorReport(simulatorCleanup: CommandResultSummary(command: "delete unavailable simulators", succeeded: true, output: "Dry run"))

    public func isXcodeRunning() throws -> Bool {
        simulateWorkload()
        if let xcodeEnvironmentError { throw xcodeEnvironmentError }
        return xcodeRunning
    }

    public func planXcode(volumePath: String, options: XcodeDoctorOptions) throws -> XcodeStoragePlan {
        xcodePlans.append((volumePath, options))
        simulateWorkload()
        if let xcodePlanError { throw xcodePlanError }
        if xcodeRunning && !options.force {
            throw MacBayError.unsupportedOperation(XcodeDoctor.xcodeRunningMessage)
        }
        return XcodeStoragePlan(volumePath: volumePath, volumeUUID: "test-volume", availableBytes: 1_000_000_000,
                                requiredBytes: 0, options: options, report: xcodePlanReport,
                                xcodeRunning: xcodeRunning, unavailableSimulatorIDs: [], fingerprints: [:])
    }

    public func executeXcode(plan: XcodeStoragePlan) throws -> XcodeDoctorReport {
        xcodeExecutions.append(plan)
        simulateWorkload()
        if let xcodeExecutionError { throw xcodeExecutionError }
        return xcodeReport
    }
    @Locked var purgeItemsToReturn: [PurgeItem] = []
    @Locked var purgeReportToReturn: PurgeReport?
    @Locked var purgeScanError: Error?
    @Locked var purgeExecutionError: Error?
    @Locked var purgeScanCalls = 0
    @Locked var purgeExecutions: [[PurgeItem]] = []

    public func scanPurge() throws -> [PurgeItem] {
        purgeScanCalls += 1
        simulateWorkload()
        if let purgeScanError { throw purgeScanError }
        return purgeItemsToReturn
    }

    public func executePurge(items: [PurgeItem]) throws -> PurgeReport {
        purgeExecutions.append(items)
        simulateWorkload()
        if let purgeExecutionError { throw purgeExecutionError }
        return purgeReportToReturn ?? PurgeReport(dryRun: false, purgedItems: items,
                                                totalReclaimedBytes: items.reduce(0) { $0 + $1.sizeBytes })
    }

    public init(
        status: StatusReport? = nil,
        scan: ScanReport? = nil,
        doctor: DoctorReport? = nil,
        eligibleVolumes: [StorageVolume] = [],
        defaultVolume: DefaultVolume? = nil
    ) {
        let dummyInternal = StorageVolume(
            name: "Macintosh HD",
            path: "/",
            isInternal: true,
            totalBytes: 500_000_000_000,
            availableBytes: 250_000_000_000
        )
        self.statusToReturn = status ?? StatusReport(
            generatedAt: macBayTimestamp(),
            internalVolume: dummyInternal,
            externalVolumes: eligibleVolumes,
            defaultVolume: defaultVolume.map { StatusDefaultVolume(name: $0.name, path: $0.path) },
            dockedItems: []
        )
        self.scanToReturn = scan ?? ScanReport(
            generatedAt: macBayTimestamp(),
            minimumApplicationSizeBytes: 100_000_000,
            candidates: [],
            externalApplications: [],
            unresolvedApplicationLinks: []
        )
        self.doctorToReturn = doctor ?? DoctorReport(
            generatedAt: macBayTimestamp(),
            volumes: [],
            findings: [],
            summary: DoctorSummary(checked: 0, healthy: 0, unmanaged: 0, needsAttention: 0, unableToVerify: 0),
            warnings: []
        )
        self.eligibleVolumesToReturn = eligibleVolumes
        self.defaultVolumeToReturn = defaultVolume
    }

    @Locked var repairComparison: RepairComparison?
    @Locked var repairPlan: RepairPlan?
    @Locked var rollbackRecord: RepairJournalRecord?
    @Locked var repairError: Error?
    @Locked var repairExecutions: [(RepairPlan, Bool)] = []
    @Locked var rollbackExecutions = 0
    @Locked var previewRollbackCalls = 0
    @Locked var previewRollbackError: Error?
    @Locked var rollbackExecutionError: Error?
    @Locked var recoverySnapshotToReturn: RecoverySnapshot?
    @Locked var recoverySnapshotCalls = 0
    @Locked var shouldThrowRecoverySnapshot: Error?
    @Locked var historyCalls = 0

    public func compareRepair(finding: DoctorFinding) throws -> RepairComparison {
        simulateWorkload()
        guard let value = repairComparison else { throw MacBayError.unsupportedOperation("No comparison") }
        return value
    }
    public func planRepair(comparison: RepairComparison, action: RepairAction) throws -> RepairPlan {
        guard let value = repairPlan else { throw MacBayError.unsupportedOperation("No plan") }
        return value
    }
    public func executeRepair(plan: RepairPlan, force: Bool) throws -> RepairExecutionResult {
        repairExecutions.append((plan, force))
        if let repairError { throw repairError }
        return RepairExecutionResult(action: plan.action, appName: plan.appName, outcome: .completed, localPath: plan.localURL.path, externalPath: plan.externalURL.path)
    }
    public func previewRollback(finding: DoctorFinding) throws -> RepairJournalRecord {
        previewRollbackCalls += 1
        simulateWorkload()
        if let previewRollbackError { throw previewRollbackError }
        guard let value = rollbackRecord else { throw MacBayError.unsupportedOperation("No repair journal") }
        return value
    }
    public func executeRollback(record: RepairJournalRecord) throws -> RepairExecutionResult {
        rollbackExecutions += 1
        simulateWorkload()
        if let rollbackExecutionError { throw rollbackExecutionError }
        return RepairExecutionResult(action: .redock, appName: record.appName, outcome: .completed, localPath: record.localPath, externalPath: record.externalPath)
    }
    public func loadRecoverySnapshot() throws -> RecoverySnapshot {
        recoverySnapshotCalls += 1
        simulateWorkload()
        if let shouldThrowRecoverySnapshot { throw shouldThrowRecoverySnapshot }
        if let recoverySnapshotToReturn { return recoverySnapshotToReturn }
        return RecoverySnapshot(doctor: doctorToReturn, items: [])
    }

    private func simulateWorkload() {
        if artificialDelay > 0 {
            Thread.sleep(forTimeInterval: artificialDelay)
        }
    }

    public func loadStatus() throws -> StatusReport {
        statusCalls += 1
        simulateWorkload()
        if let err = shouldThrowStatus {
            throw err
        }
        return statusToReturn
    }

    public func loadScan() throws -> ScanReport {
        scanCalls += 1
        simulateWorkload()
        if let err = shouldThrowScan {
            throw err
        }
        return scanToReturn
    }

    public func loadDoctor(volumePath: String?) throws -> DoctorReport {
        doctorCalls += 1
        simulateWorkload()
        if let err = shouldThrowDoctor {
            throw err
        }
        return doctorToReturn
    }

    public func eligibleVolumes() throws -> [StorageVolume] {
        eligibleVolumesToReturn
    }

    public func defaultVolume() throws -> DefaultVolume? {
        defaultVolumeToReturn
    }

    public func dock(
        appName: String,
        volumePath: String?,
        dryRun: Bool,
        force: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        dockCalls.append((appName, volumePath, dryRun, force))
        simulateWorkload()
        if let err = shouldThrowDock {
            throw err
        }
        if !dryRun, let err = shouldThrowDockOnMutate {
            throw err
        }
        if let err = dockErrorsByApp[appName] { throw err }
        if !dryRun, let err = dockMutateErrorsByApp[appName] { throw err }
        progress?(.validating)
        progress?(.copying)
        progress?(.updatingLink)
        return MigrationResult(
            operation: "dock",
            name: appName,
            sourcePath: "/Applications/\(appName)",
            destinationPath: destinationOverrides[appName] ?? "\(volumePath ?? "/Volumes/External")/MacBay/Applications/\(appName)",
            sizeBytes: 1_000_000_000,
            dryRun: dryRun,
            messages: [
                "Destination available: 50 GB",
                "Estimated internal space freed: 1 GB"
            ],
            compatibility: compatibilityByApp[appName]
        )
    }

    public func undock(
        appName: String,
        volumePath: String?,
        dryRun: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        undockCalls.append((appName, volumePath, dryRun))
        simulateWorkload()
        if let err = shouldThrowUndock {
            throw err
        }
        if !dryRun, let err = shouldThrowUndockOnMutate {
            throw err
        }
        if let err = undockErrorsByApp[appName] { throw err }
        if !dryRun, let err = undockMutateErrorsByApp[appName] { throw err }
        progress?(.validating)
        progress?(.copying)
        progress?(.updatingLink)
        return MigrationResult(
            operation: "undock",
            name: appName,
            sourcePath: "\(volumePath ?? "/Volumes/External")/MacBay/Applications/\(appName)",
            destinationPath: "/Applications/\(appName)",
            sizeBytes: 1_000_000_000,
            dryRun: dryRun,
            messages: [
                "Internal space required: 1 GB",
                "Internal space available: 200 GB"
            ]
        )
    }

    public func refreshExplorer(root: String, changedPaths: [String], droppedEvents: Bool) -> ExplorerRefreshResult? {
        guard let report = exploreReportToReturn else { return nil }
        return ExplorerRefreshResult(report: report, refreshedPaths: changedPaths, fullRescan: droppedEvents)
    }

    public func volumePath(containing path: String) -> String? {
        mountedVolumePaths
            .filter { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            .max { $0.count < $1.count }
    }

    public func explore(path: String) throws -> ExplorerScanReport {
        exploreCalls.append(path)
        if let report = exploreReportToReturn {
            return report
        }
        return ExplorerScanReport(
            rootPath: path,
            generatedAt: macBayTimestamp(),
            entries: [],
            totalLogicalBytes: 0,
            totalAllocatedBytes: 0
        )
    }

    public func exploreMovePreview(path: String, volumePath: String?) throws -> MigrationResult {
        if let preview = exploreMovePreviewToReturn {
            return preview
        }
        return MigrationResult(
            operation: "move",
            name: URL(fileURLWithPath: path).lastPathComponent,
            sourcePath: path,
            destinationPath: "\(volumePath ?? "/Volumes/External")/MacBay/Data/\(URL(fileURLWithPath: path).lastPathComponent)",
            sizeBytes: 1_000_000_000,
            dryRun: true,
            messages: ["Space: estimated internal space freed 1 GB"]
        )
    }

    public func move(
        path: String,
        volumePath: String?,
        dryRun: Bool,
        progress: ProgressHandler?
    ) throws -> MigrationResult {
        moveCalls.append((path, volumePath, dryRun))
        progress?(.validating)
        progress?(.copying)
        progress?(.updatingLink)
        return MigrationResult(
            operation: "move",
            name: URL(fileURLWithPath: path).lastPathComponent,
            sourcePath: path,
            destinationPath: "\(volumePath ?? "/Volumes/External")/MacBay/Data/\(URL(fileURLWithPath: path).lastPathComponent)",
            sizeBytes: 1_000_000_000,
            dryRun: dryRun,
            messages: ["Migration completed"]
        )
    }

    public func planAdopt(
        appName: String,
        volumePath: String,
        progress: ProgressHandler?
    ) throws -> AdoptPlan {
        adoptPlanCalls.append((appName, volumePath))
        simulateWorkload()
        if let err = shouldThrowPlanAdopt {
            throw err
        }
        progress?(.validating)
        progress?(.inspectingStorage)
        return adoptPlanToReturn ?? FakeTUIService.makeAdoptPlan(appName: appName, volumePath: volumePath)
    }

    public func executeAdopt(
        plan: AdoptPlan,
        force: Bool,
        progress: ProgressHandler?
    ) throws -> AdoptExecutionResult {
        adoptExecuteCalls.append((plan.appName, force))
        simulateWorkload()
        if let err = shouldThrowExecuteAdopt {
            throw err
        }
        if let result = adoptResultToReturn {
            return result
        }
        progress?(.savingManifest)
        progress?(.moving)
        progress?(.updatingLink)
        return AdoptExecutionResult(
            outcome: .completed,
            appName: plan.appName,
            sourcePath: plan.targetURL.path,
            destinationPath: plan.destinationURL.path,
            symlinkPath: plan.symlinkURL.path,
            sizeBytes: plan.sizeBytes,
            mode: plan.mode,
            rollback: .notRequired
        )
    }

    public static func makeAdoptPlan(
        appName: String = "UnmanagedApp.app",
        volumePath: String = "/Volumes/KLEVV",
        status: AdoptPlanStatus = .ready,
        mode: AdoptMode = .moveAndAdopt,
        sizeBytes: UInt64 = 1_000_000_000,
        targetPath: String? = nil,
        destinationPath: String? = nil
    ) -> AdoptPlan {
        let volume = URL(fileURLWithPath: volumePath)
        let source = URL(fileURLWithPath: "/Applications/\(appName)")
        let destination = URL(fileURLWithPath: destinationPath ?? volume.appendingPathComponent("MacBay/Applications/\(appName)").path)

        let compatibility: CompatibilityAssessment
        switch status {
        case .blocked:
            compatibility = CompatibilityAssessment(
                grade: .blocked,
                reasons: ["Hypervisor entitlement present"],
                evidence: ["com.apple.security.hypervisor"]
            )
        case let .reviewRequired(reasons, evidence):
            compatibility = CompatibilityAssessment(grade: .popupRisk, reasons: reasons, evidence: evidence)
        default:
            compatibility = CompatibilityAssessment(grade: .safe)
        }

        return AdoptPlan(
            appName: appName,
            sourceURL: source,
            targetURL: URL(fileURLWithPath: targetPath ?? volume.appendingPathComponent(appName).path),
            destinationURL: destination,
            symlinkURL: source,
            volumeURL: volume,
            mode: mode,
            status: status,
            sizeBytes: sizeBytes,
            compatibility: compatibility,
            steps: []
        )
    }
}
