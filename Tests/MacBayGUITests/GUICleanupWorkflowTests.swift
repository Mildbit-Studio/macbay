import MacBayKit
import XCTest
@testable import MacBayGUI

final class GUICleanupWorkflowTests: XCTestCase {
    private func item(_ app: String, _ path: String, _ bytes: UInt64, category: PurgeCategory = .chromiumCache, running: Bool = false) -> PurgeItem {
        PurgeItem(appName: app, path: path, category: category, sizeBytes: bytes, isRunning: running)
    }

    func testPreviewGroupsByAppAndKeepsEveryPathInDetails() {
        let preview = GUICleanupWorkflow.preview([item("Slack", "/a", 1_000_000), item("Slack", "/b", 1_000_000), item("Chrome", "/c", 5_000_000)])
        XCTAssertEqual(preview.detail.rows.map(\.label), ["Chrome", "Slack"])
        XCTAssertTrue(preview.detail.rows[1].value.hasPrefix("2 items"))
        XCTAssertEqual(preview.detail.technicalRows.count, 3)
        XCTAssertTrue(preview.requiresCacheRemovalConfirmation)
        XCTAssertFalse(preview.detail.messages.contains { $0.contains("logs") })
    }

    func testDeletingLogsIsSaidPlainly() {
        let preview = GUICleanupWorkflow.preview([item("Tool", "/log", 1, category: .diagnosticLog)])
        XCTAssertTrue(preview.detail.messages.contains { $0.contains("logs can't be recovered") })
    }

    func testAlreadyMovedXcodeDataIsNotPresentedAsAMove() {
        let archives = MigrationResult(operation: "externalize Archives", name: "Archives", sourcePath: "/s", destinationPath: "/d",
            sizeBytes: 9_000, dryRun: true, messages: ["Archives is already externalized to /d"])
        let plan = XcodeStoragePlan(volumePath: "/Volumes/Test", volumeUUID: "TEST", availableBytes: 10_000, requiredBytes: 0,
            options: GUIXcodeSelection().options, report: XcodeDoctorReport(archives: archives), xcodeRunning: false,
            unavailableSimulatorIDs: [], fingerprints: [:])
        let preview = GUIXcodeWorkflow.preview(plan)
        XCTAssertEqual(preview.detail.rows.first?.value, "Already on an external drive")
        XCTAssertFalse(preview.canExecute)
    }
}
