import Foundation
import MacBayKit
import XCTest
@testable import MacBayGUI

final class GUIHomeTests: XCTestCase {
    @MainActor
    func testReclaimableSpaceSkipsAppsThatCannotMoveNow() async throws {
        let store = try await loadedStore()
        XCTAssertEqual(Set(store.moveCandidates.map(\.name)),
                       ["Xcode.app", "Android Studio.app", "Blender.app", "Slack.app"],
                       "Docker is blocked and Figma is local only for its update")
        XCTAssertEqual(store.moveCandidateBytes, 40_100_000_000)
        XCTAssertEqual(store.removableCacheBytes, 6_500_000_000, "A running app's cache is not removable")
        XCTAssertEqual(store.reclaimableBytes, 46_600_000_000)
        store.selectedVolumePath = nil
        XCTAssertEqual(store.reclaimableBytes, 6_500_000_000, "Apps cannot move without a drive")
    }

    @MainActor
    func testAttentionListsUpdatesInterruptionsAndOtherFindings() async throws {
        let store = try await loadedStore()
        let items = store.attentionItems
        let update = try XCTUnwrap(items.first)
        XCTAssertEqual(update.title, "Figma is waiting to go back to KLEVV SSD")
        guard case .update(let request) = update.action else { return XCTFail("Expected the update workflow") }
        XCTAssertEqual(request.action, .finish)
        XCTAssertNotNil(request.expectedRecord)
        XCTAssertTrue(items.contains { $0.title == "Moving Godot was interrupted" && $0.action == .open(.recovery) })
        XCTAssertTrue(items.contains { $0.title == "Moving Rider back to this Mac was interrupted" })
        XCTAssertEqual(items.filter { $0.title.contains("Figma") }.count, 1, "Recovery also lists updates")
        XCTAssertEqual(items.last?.title, "1 moved item needs a check")
        XCTAssertTrue(store.hasCompleteAttention)
    }

    @MainActor
    func testInterruptedFindingIsNotCountedAgainAsAnotherProblem() async {
        let finding = DoctorFinding(code: .incompleteOperation, status: .needsAttention, category: .applicationLink,
            name: "Godot.app", paths: [], detail: "", recommendation: "")
        let store = GUIStore(service: HomeService(findings: [finding]), isDemo: true, monitorVolumes: false)
        await store.refresh()
        XCTAssertEqual(store.attentionCount, 1)
        XCTAssertEqual(store.attentionItems.map(\.title), ["Moving Godot was interrupted"])
    }

    @MainActor
    func testFailedChecksAreNeverShownAsNothingToDo() async {
        let store = GUIStore(service: HomeService(findings: nil), isDemo: true, monitorVolumes: false)
        XCTAssertFalse(store.hasCompleteAttention, "Nothing has been checked yet")
        await store.refresh()
        XCTAssertFalse(store.hasCompleteAttention)
        XCTAssertEqual(store.attentionItems.last?.id, "unchecked")
        XCTAssertEqual(store.attentionItems.last?.action, .open(.diagnostics))
    }

    @MainActor
    func testRowButtonPreviewsThatAppAndOnlyWhenItCanMove() async throws {
        let store = try await loadedStore()
        func app(_ name: String) throws -> GUIApplication { try XCTUnwrap(store.applications.first { $0.name == name }) }
        await store.previewApplication(try app("Docker.app"))
        XCTAssertNil(store.actionPreview)
        await store.previewApplication(try app("Blender.app"))
        XCTAssertEqual(store.actionPreview?.kind, .migration(.move))
        XCTAssertEqual(store.selectedApplicationID, "/Applications/Blender.app")
        store.dismissAction()
        store.selectedVolumePath = nil
        XCTAssertFalse(store.canPreview(try app("Blender.app")))
        XCTAssertTrue(store.canPreview(try app("Visual Studio Code.app")), "Moving back does not need a chosen drive")
    }

    @MainActor
    private func loadedStore() async throws -> GUIStore {
        let store = GUIStore(service: DemoGUIService(), isDemo: true, monitorVolumes: false)
        await store.start()
        await store.scanCaches()
        return store
    }
}

/// Reports one interrupted move, with either the given Diagnostics findings or a failed check.
private actor HomeService: GUIServiceProtocol {
    let findings: [DoctorFinding]?
    private let demo = DemoGUIService()
    init(findings: [DoctorFinding]?) { self.findings = findings }
    func status() async throws -> StatusReport { await demo.status() }
    func scan() async -> ScanReport { await demo.scan() }
    func doctor() throws -> DoctorReport {
        guard let findings else { throw GUIError.unavailable("No answer") }
        return DoctorReport(generatedAt: "", volumes: [], findings: findings,
            summary: DoctorSummary(checked: 1, healthy: 0, unmanaged: 0, needsAttention: findings.count, unableToVerify: 0),
            warnings: [], notes: [])
    }
    func history() -> [HistoryEntry] { [] }
    func caches() -> [PurgeItem] { [] }
    func updates() -> [UpdateWorkflowRecord] { [] }
    func recovery() -> GUIRecoverySnapshot { GUIRecoverySnapshot(items: [GUIExamples.interruptedAppMoves[0]]) }
    func previewApplication(_ app: GUIApplication, volumePath: String?) throws -> GUIActionPreview { throw GUIError.unavailable("Unused") }
    func previewCaches(_ items: [PurgeItem]) throws -> GUIActionPreview { throw GUIError.unavailable("Unused") }
    func previewXcode(volumePath: String, options: XcodeDoctorOptions) throws -> GUIActionPreview { throw GUIError.unavailable("Unused") }
    func previewRecovery(_ item: GUIRecoveryItem) throws -> GUIActionPreview { throw GUIError.unavailable("Unused") }
    func previewUpdate(_ request: GUIUpdateRequest) throws -> GUIActionPreview { throw GUIError.unavailable("Unused") }
    func executeAction(_ confirmation: GUIActionConfirmation,
                       progress: @escaping @Sendable (GUIActionProgress) -> Void) throws -> GUIActionResult { throw GUIError.unavailable("Unused") }
    func discardAction(_ id: UUID) {}
}
