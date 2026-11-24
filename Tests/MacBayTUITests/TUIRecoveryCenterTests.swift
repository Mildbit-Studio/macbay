import Foundation
import XCTest
import MacBayKit
@testable import MacBayTUI

final class TUIRecoveryCenterTests: XCTestCase {
    @discardableResult
    private func waitUntil(
        _ app: TUIApp,
        timeout: TimeInterval = 3.0,
        _ condition: () -> Bool
    ) -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if condition() { return true }
            usleep(20_000)
        }
        return condition()
    }

    private func waitForIdle(_ app: TUIApp) {
        XCTAssertTrue(waitUntil(app) { !app.state.isLoading })
    }

    private func makeFinding(
        name: String = "Example.app",
        paths: [String] = ["/Applications/Example.app", "/Volumes/SSD/MacBay/Applications/Example.app"],
        detail: String = "Incomplete repair operation detected"
    ) -> DoctorFinding {
        DoctorFinding(
            code: .incompleteOperation,
            status: .needsAttention,
            category: .applicationLink,
            name: name,
            paths: paths,
            detail: detail,
            recommendation: "Run 'mb repair \"\(name)\" --rollback' to restore, or inspect the paths manually."
        )
    }

    private func makeDoctor(_ findings: [DoctorFinding]) -> DoctorReport {
        DoctorReport(
            generatedAt: "",
            volumes: [],
            findings: findings,
            summary: DoctorSummary(
                checked: findings.count,
                healthy: 0,
                unmanaged: 0,
                needsAttention: findings.count,
                unableToVerify: 0
            ),
            warnings: []
        )
    }

    private func makeRecord(
        appName: String = "Example.app",
        localPath: String = "/Applications/Example.app",
        externalPath: String = "/Volumes/SSD/MacBay/Applications/Example.app",
        volumePath: String = "/Volumes/SSD",
        phase: RepairPhase = .staged
    ) -> RepairJournalRecord {
        let item = DockedItem(
            name: appName,
            sourcePath: localPath,
            externalPath: externalPath,
            sizeBytes: 100,
            kind: .application,
            dockedAt: ""
        )
        return RepairJournalRecord(
            id: "repair-fixture",
            appName: appName,
            localPath: localPath,
            externalPath: externalPath,
            backupPath: "\(volumePath)/MacBay/Backups/repair-fixture/\(appName)",
            stagingPath: "\(volumePath)/MacBay/.operations/.staging-repair-fixture/\(appName)",
            localBackupPath: "\(localPath).macbay-local-backup-repair-fixture",
            volumePath: volumePath,
            phase: phase,
            timestamp: "",
            originalManifestItem: item
        )
    }

    private func makeRepairItem(
        finding: DoctorFinding,
        record: RepairJournalRecord
    ) -> RecoveryItem {
        RecoveryItem(
            id: "repair|\(record.id)|\(record.volumePath)",
            source: .repair,
            name: finding.name,
            phase: record.phase.rawValue,
            detail: "Interrupted repair stopped at phase \(record.phase.rawValue).",
            paths: [record.localPath, record.externalPath, record.backupPath],
            volumePath: record.volumePath,
            capability: .rollback,
            guidance: "Review the rollback journal; cancelling makes no changes.",
            doctorFinding: finding
        )
    }

    private func makeCLIItem(
        source: RecoverySource,
        name: String,
        phase: String,
        capability: RecoveryCapability,
        guidance: String
    ) -> RecoveryItem {
        RecoveryItem(
            id: "\(source.rawValue)|\(name)|fixture",
            source: source,
            name: name,
            phase: phase,
            detail: "Interrupted \(source.label.lowercased()) fixture.",
            paths: ["/Applications/\(name)", "/Volumes/SSD/MacBay/\(name)"],
            volumePath: "/Volumes/SSD",
            capability: capability,
            guidance: guidance
        )
    }

    private func openCenterFromHome(_ app: TUIApp) {
        for _ in 0..<7 {
            app.handleKey(.down)
        }
        app.handleKey(.enter)
    }

    private func makeApp(
        service: FakeTUIService
    ) -> TUIApp {
        let app = TUIApp(service: service)
        app.loadInitialData()
        waitForIdle(app)
        return app
    }

    func testRecoveryCenterGroupsRepairAndUpdateWork() {
        let finding = makeFinding()
        let record = makeRecord()
        let repairItem = makeRepairItem(finding: finding, record: record)
        let updateItem = makeCLIItem(
            source: .update,
            name: "Kiro CLI.app",
            phase: UpdateWorkflowPhase.awaitingUpdate.rawValue,
            capability: .finishViaCLI(command: "mb update finish \"Kiro CLI.app\" --dry-run"),
            guidance: "Run 'mb update status', then preview the finish command."
        )
        let snapshot = RecoverySnapshot(doctor: makeDoctor([finding]), items: [repairItem, updateItem])
        let service = FakeTUIService(doctor: snapshot.doctor)
        service.recoverySnapshotToReturn = snapshot
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)

        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertEqual(app.state.recoveryItems.count, 2)
        XCTAssertEqual(service.recoverySnapshotCalls, 1)

        let frame = app.renderString()
        XCTAssertTrue(frame.contains("Recovery Center"))
        XCTAssertTrue(frame.contains("Interrupted operations"))
        XCTAssertTrue(frame.contains("Example.app"))
        XCTAssertTrue(frame.contains("Kiro CLI.app"))
        XCTAssertTrue(frame.contains("Rollback in TUI"))
        XCTAssertTrue(frame.contains("Finish via CLI"))
    }

    func testRecoveryCenterRepairRollbackRequiresPreviewAndCancelMakesNoChanges() {
        let finding = makeFinding()
        let record = makeRecord()
        let repairItem = makeRepairItem(finding: finding, record: record)
        let snapshot = RecoverySnapshot(doctor: makeDoctor([finding]), items: [repairItem])
        let service = FakeTUIService(doctor: snapshot.doctor)
        service.recoverySnapshotToReturn = snapshot
        service.rollbackRecord = record
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)
        app.handleKey(.enter)
        XCTAssertEqual(app.state.currentScreen, .recoveryDetail(repairItem))
        XCTAssertTrue(app.renderString().contains("Rollback in TUI"))

        app.handleKey(.enter)
        waitForIdle(app)
        XCTAssertEqual(app.state.currentScreen, .recovery(.rollback(record)))
        XCTAssertEqual(service.rollbackExecutions, 0)
        XCTAssertTrue(app.renderString().contains("Confirm rollback"))

        app.handleKey(.enter) // Cancel is selected by default
        XCTAssertEqual(service.rollbackExecutions, 0)
        XCTAssertEqual(app.state.currentScreen, .recoveryDetail(repairItem))

        app.handleKey(.char("b"))
        waitForIdle(app)
        app.handleKey(.right)
        app.handleKey(.enter)
        XCTAssertTrue(waitUntil(app) { !app.state.isMutating && !app.state.isLoading })
        XCTAssertEqual(service.rollbackExecutions, 1)
        XCTAssertEqual(app.state.currentScreen, .recovery(.result(
            OutputFormatter(useColor: false).formatRepairExecutionResult(
                RepairExecutionResult(
                    action: .redock,
                    appName: record.appName,
                    outcome: .completed,
                    localPath: record.localPath,
                    externalPath: record.externalPath
                )
            )
        )))

        app.handleKey(.enter)
        waitForIdle(app)
        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertGreaterThan(service.recoverySnapshotCalls, 1)
        XCTAssertGreaterThan(service.historyCalls, 0)
    }

    func testCLIOnlyRecoveryItemsAreReadOnlyAndExposeCommands() {
        let items = [
            makeCLIItem(
                source: .adopt,
                name: "Adopt.app",
                phase: AdoptOperationRecord.Phase.linkReplaced.rawValue,
                capability: .retryViaCLI(command: "mb adopt \"Adopt.app\" --volume \"/Volumes/SSD\" --dry-run"),
                guidance: "Inspect paths and preview the adopt command."
            ),
            makeCLIItem(
                source: .move,
                name: "Move.app",
                phase: MoveOperationRecord.Phase.copied.rawValue,
                capability: .retryViaCLI(command: "mb move \"/Applications/Move.app\" --volume \"/Volumes/SSD\" --dry-run"),
                guidance: "Inspect any partial external copy."
            ),
            makeCLIItem(
                source: .move,
                name: "Moved.app",
                phase: MoveOperationRecord.Phase.linkSwapped.rawValue,
                capability: .manual(command: "mb doctor --fix --dry-run"),
                guidance: "Review doctor repairs before applying them."
            ),
            makeCLIItem(
                source: .restore,
                name: "Restore.app",
                phase: MoveOperationRecord.Phase.copied.rawValue,
                capability: .retryViaCLI(command: "mb unmove \"/Applications/Restore.app\" --dry-run"),
                guidance: "Inspect both copies before restoring."
            ),
            makeCLIItem(
                source: .update,
                name: "Update.app",
                phase: UpdateWorkflowPhase.preparing.rawValue,
                capability: .finishViaCLI(command: "mb update finish \"Update.app\" --dry-run"),
                guidance: "Run 'mb update status' before finishing."
            )
        ]
        let service = FakeTUIService()
        service.recoverySnapshotToReturn = RecoverySnapshot(doctor: service.doctorToReturn, items: items)
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)
        XCTAssertEqual(app.state.recoveryItems.count, items.count)

        for index in items.indices {
            if index > 0 { app.handleKey(.down) }
            app.handleKey(.enter)
            XCTAssertEqual(app.state.currentScreen, .recoveryDetail(items[index]))
            let frame = app.renderString(width: 160, height: 40)
            XCTAssertTrue(frame.contains(items[index].capability.label))
            if let command = items[index].capability.command {
                XCTAssertTrue(frame.contains(command))
            }
            XCTAssertTrue(frame.contains("No changes can be made from this screen"))

            app.handleKey(.char("b"))
            XCTAssertEqual(app.state.currentScreen, .recoveryDetail(items[index]))
            app.handleKey(.enter)
            XCTAssertEqual(app.state.currentScreen, .recoveryList)
        }

        XCTAssertEqual(service.previewRollbackCalls, 0)
        XCTAssertEqual(service.rollbackExecutions, 0)
        XCTAssertEqual(service.adoptPlanCalls.count, 0)
        XCTAssertEqual(service.adoptExecuteCalls.count, 0)
        XCTAssertEqual(service.dockCalls.count, 0)
        XCTAssertEqual(service.moveCalls.count, 0)
    }

    func testStaleRollbackPreviewShowsRefreshGuidanceAndDoesNotExecute() {
        let finding = makeFinding()
        let record = makeRecord()
        let snapshot = RecoverySnapshot(doctor: makeDoctor([finding]), items: [makeRepairItem(finding: finding, record: record)])
        let service = FakeTUIService(doctor: snapshot.doctor)
        service.recoverySnapshotToReturn = snapshot
        service.previewRollbackError = MacBayError.unsupportedOperation(
            "No matching interrupted repair journal. Refresh diagnosis."
        )
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)
        let callsBefore = service.recoverySnapshotCalls
        app.handleKey(.enter)
        app.handleKey(.enter)
        waitForIdle(app)

        XCTAssertEqual(service.rollbackExecutions, 0)
        XCTAssertEqual(service.previewRollbackCalls, 1)
        guard case .recovery(.result(let message)) = app.state.currentScreen else {
            return XCTFail("Expected a recovery result, got \(app.state.currentScreen)")
        }
        XCTAssertTrue(message.contains("No matching interrupted repair journal"))
        XCTAssertTrue(message.contains("Refresh the Recovery Center"))

        app.handleKey(.enter)
        waitForIdle(app)
        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertGreaterThan(service.recoverySnapshotCalls, callsBefore)
    }

    func testPartialRollbackFailureReturnsToCenterAndRefreshes() {
        let finding = makeFinding()
        let record = makeRecord()
        let snapshot = RecoverySnapshot(doctor: makeDoctor([finding]), items: [makeRepairItem(finding: finding, record: record)])
        let service = FakeTUIService(doctor: snapshot.doctor)
        service.recoverySnapshotToReturn = snapshot
        service.rollbackRecord = record
        service.rollbackExecutionError = MacBayError.unsupportedOperation(
            "Rollback incomplete for Example.app: could not restore local copy"
        )
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)
        app.handleKey(.enter)
        app.handleKey(.enter)
        waitForIdle(app)
        app.handleKey(.right)
        app.handleKey(.enter)
        XCTAssertTrue(waitUntil(app) { !app.state.isMutating && !app.state.isLoading })

        XCTAssertEqual(service.rollbackExecutions, 1)
        guard case .recovery(.result(let message)) = app.state.currentScreen else {
            return XCTFail("Expected a recovery result, got \(app.state.currentScreen)")
        }
        XCTAssertTrue(message.contains("Recovery failed"))
        XCTAssertTrue(message.contains("Rollback incomplete"))
        XCTAssertTrue(message.contains("Refresh the Recovery Center before retrying"))

        app.handleKey(.enter)
        waitForIdle(app)
        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertGreaterThan(service.historyCalls, 0)
    }

    func testDoctorIncompleteFindingOpensFocusedRecoveryCenter() {
        let finding = makeFinding()
        let record = makeRecord()
        let repairItem = makeRepairItem(finding: finding, record: record)
        let updateItem = makeCLIItem(
            source: .update,
            name: "Kiro CLI.app",
            phase: UpdateWorkflowPhase.awaitingUpdate.rawValue,
            capability: .finishViaCLI(command: "mb update finish \"Kiro CLI.app\" --dry-run"),
            guidance: "Preview the finish command."
        )
        let doctor = makeDoctor([finding])
        let service = FakeTUIService(doctor: doctor)
        service.recoverySnapshotToReturn = RecoverySnapshot(doctor: doctor, items: [updateItem, repairItem])
        let app = makeApp(service: service)

        app.handleKey(.down); app.handleKey(.down); app.handleKey(.down)
        app.handleKey(.enter)
        XCTAssertEqual(app.state.currentScreen, .doctorSummary)
        app.handleKey(.enter)
        XCTAssertEqual(app.state.currentScreen, .doctorFindingDetail(finding))
        app.handleKey(.char("b"))
        waitForIdle(app)

        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertEqual(app.state.recoveryListIndex, 1)
        XCTAssertTrue(app.renderString().contains("Rollback in TUI"))
    }

    func testEmptyRecoveryCenterShowsNoInterruptedOperations() {
        let service = FakeTUIService()
        service.recoverySnapshotToReturn = RecoverySnapshot(doctor: service.doctorToReturn, items: [])
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)

        XCTAssertEqual(app.state.currentScreen, .recoveryList)
        XCTAssertTrue(app.state.recoveryItems.isEmpty)
        let frame = app.renderString()
        XCTAssertTrue(frame.contains("No interrupted operations found."))
        XCTAssertEqual(frame.components(separatedBy: "\r\n").count, 24)
    }

    func testRecoveryCenterUnavailableCanRetry() {
        let service = FakeTUIService()
        service.shouldThrowRecoverySnapshot = MacBayError.unsupportedOperation("recovery unavailable")
        let app = makeApp(service: service)

        openCenterFromHome(app)
        waitForIdle(app)
        XCTAssertTrue(app.renderString().contains("Recovery information is unavailable"))

        service.shouldThrowRecoverySnapshot = nil
        service.recoverySnapshotToReturn = RecoverySnapshot(doctor: service.doctorToReturn, items: [])
        app.handleKey(.char("r"))
        waitForIdle(app)
        XCTAssertTrue(app.renderString().contains("No interrupted operations found."))
    }
}
