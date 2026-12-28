import AppKit
import MacBayKit
import SwiftUI
import XCTest
@testable import MacBayGUI

final class GUIMoveWorkflowTests: XCTestCase {
    private let app = GUIApplication(name: "Blender.app", path: "/Applications/Blender.app", sizeBytes: 100, state: .ready)
    private let roomy = GUIMoveWorkflow.Space(available: 500, freeAfterCopy: 400, shortfall: 0, isSufficient: true)

    func testMovePreviewSaysWhatHappensAndKeepsPathsInDetails() {
        let preview = make(app, space: roomy)
        XCTAssertEqual(preview.detail.title, "Move Blender to Work SSD?")
        XCTAssertEqual(preview.reviewStatement, "I understand Blender needs Work SSD connected to open.")
        XCTAssertFalse(preview.detail.rows.contains { $0.value.contains("/") })
        XCTAssertEqual(preview.detail.technicalRows.map(\.value), ["/source", "/destination", "UUID"])
        XCTAssertTrue(preview.detail.technicalMessages.contains("Space: 500 free"))
        XCTAssertFalse(preview.detail.technicalMessages.contains { $0.hasPrefix("Dry run") })
        XCTAssertTrue(preview.detail.messages.contains { $0.contains("can't update themselves") })
        XCTAssertTrue(preview.detail.warnings.isEmpty)
        XCTAssertTrue(preview.canExecute)
    }

    func testMovingBackNamesThisMac() {
        let external = GUIApplication(name: "Blender.app", path: "/Applications/Blender.app",
                                      externalPath: "/Volumes/Work/Blender.app", sizeBytes: 100, state: .external)
        let preview = make(external, space: roomy)
        XCTAssertEqual(preview.kind, .migration(.restore))
        XCTAssertEqual(preview.detail.title, "Move Blender to this Mac?")
        XCTAssertEqual(preview.detail.rows.first?.value, "Work SSD")
    }

    func testWarningsAreNeverFoldedAwayOrEmptyWhenTheyMustBeAccepted() {
        XCTAssertEqual(make(app, space: roomy, reasons: ["Installs a helper"], risk: true).detail.warnings, ["Installs a helper"])
        XCTAssertEqual(make(app, space: roomy, reasons: [], risk: true).detail.warnings.count, 1)
    }

    func testMissingSpaceStopsTheMoveAndSaysHowMuch() {
        let preview = make(app, space: .init(available: 40, freeAfterCopy: -60, shortfall: 60, isSufficient: false))
        XCTAssertFalse(preview.canExecute)
        XCTAssertTrue(preview.detail.rows.contains { $0.label == "More space needed" && $0.value == GUIFormat.bytes(60) })
        XCTAssertNotNil(preview.blockedReason)
    }

    func testResultKeepsUnexpectedMessagesVisible() {
        let result = GUIMoveWorkflow.result(action: .move, name: "Blender", driveName: "Work SSD",
            messages: ["Space: 499 free", "Migration completed", "Dock could not refresh"], reviewed: ["Space: 500 free"], paths: [])
        XCTAssertEqual(result.title, "Blender moved to Work SSD")
        XCTAssertEqual(result.messages.last, "Dock could not refresh")
        XCTAssertEqual(result.technicalMessages, ["Space: 499 free", "Migration completed"])
    }

    @MainActor
    func testSheetFitsItsContentAndTheSmallestWindow() async throws {
        let store = GUIStore(service: DemoGUIService(), isDemo: true, monitorVolumes: false)
        await store.start()
        for name in ["Blender.app", "Xcode.app"] {
            await store.previewApplication(try XCTUnwrap(store.applications.first { $0.name == name }))
            let host = NSHostingView(rootView: GUIWorkflowSheet(store: store))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 560, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertGreaterThan(host.fittingSize.height, 200, name)
            XCTAssertLessThan(host.fittingSize.height, 560, name)
            store.dismissAction()
        }
    }

    private func make(_ app: GUIApplication, space: GUIMoveWorkflow.Space, reasons: [String] = [], risk: Bool = false) -> GUIActionPreview {
        let report = MigrationResult(operation: "dock", name: app.name, sourcePath: "/source", destinationPath: "/destination",
            sizeBytes: 100, dryRun: true, messages: ["Space: 500 free", "Dry run: no files were changed"],
            compatibility: CompatibilityAssessment(grade: risk ? .popupRisk : .safe, reasons: reasons))
        return GUIMoveWorkflow.preview(app: app, driveName: "Work SSD", report: report, space: space,
                                       requiresRisk: risk, technical: [GUIInfoRow("Drive UUID", "UUID")])
    }
}
