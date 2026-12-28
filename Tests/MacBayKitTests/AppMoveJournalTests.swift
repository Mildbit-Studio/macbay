import Foundation
import XCTest
@testable import MacBayKit

/// Stops an app move or restore at every point where the process could die, then checks
/// that diagnostics explain it and that recovery never costs the only good copy.
final class AppMoveJournalTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!
    private var apps: URL!
    private var volume: URL!
    private var app: URL!
    private var external: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("AppMoveJournal-\(UUID().uuidString)")
        apps = root.appendingPathComponent("Applications")
        volume = root.appendingPathComponent("ExtDrive")
        app = apps.appendingPathComponent("Example.app")
        external = MacBayPaths.applicationsRoot(on: volume).appendingPathComponent("Example.app")
        try files.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try files.createDirectory(at: volume, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: app.appendingPathComponent("Contents/data"))
        try Data("second".utf8).write(to: app.appendingPathComponent("Contents/other"))
        let info = ["CFBundleExecutable": "Example", "CFBundleIdentifier": "com.example.Example", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    override func tearDownWithError() throws { try? files.removeItemMakingWritable(at: root) }

    // MARK: Moves

    func testFinishedMoveAndRestoreLeaveNoJournal() throws {
        try dock()
        XCTAssertTrue(incomplete.isEmpty)
        XCTAssertTrue(try findings().isEmpty)
        try undock()
        XCTAssertTrue(incomplete.isEmpty)
        try assertLocal()
    }

    func testFailedCopyThatWasCleanedUpLeavesNoJournal() throws {
        let runner = StoppingRunner { try FileManager.default.removeItem(at: $0.appendingPathComponent("Contents/other")) }
        XCTAssertThrowsError(try migrator(files, runner).dock(appName: app.path, on: volume, dryRun: false, force: true))
        XCTAssertTrue(incomplete.isEmpty)
        try assertLocal()
    }

    func testMoveStoppedWhileCopying() throws {
        let dying = DyingFileManager { _, _ in false }
        try interruptDock(dying, StoppingRunner { copy in
            try FileManager.default.removeItem(at: copy.appendingPathComponent("Contents/other"))
            dying.isDead = true
        })
        XCTAssertEqual(incomplete.map(\.phase), [.started])
        try fixAutomatically(expecting: "original app is still at")
        try assertLocal()
        XCTAssertFalse(files.fileExists(atPath: external.path))
        try dock()
        XCTAssertTrue(isLink(app))
    }

    func testMoveStoppedBeforeOriginalIsSetAside() throws {
        try interruptDock(DyingFileManager { operation, path in operation == .move && path.contains(".macbay-") })
        XCTAssertEqual(incomplete.map(\.phase), [.copied])
        try fixAutomatically(expecting: "original app is still at")
        try assertLocal()
        try dock()
    }

    func testMoveStoppedWhileAppIsMissingPutsOriginalBack() throws {
        try interruptDock(DyingFileManager { operation, _ in operation == .link })
        XCTAssertFalse(files.fileExists(atPath: app.path))
        try fixAutomatically(expecting: "original is safe at")
        try assertLocal()
        XCTAssertFalse(files.fileExists(atPath: external.path))
        try dock()
    }

    func testMoveStoppedAfterLinkingKeepsOlderCopyUntilUserRemovesIt() throws {
        let app = self.app!
        try interruptDock(DyingFileManager { operation, path in
            operation == .createDirectory && path.hasSuffix(".operations")
                && (try? FileManager.default.destinationOfSymbolicLink(atPath: app.path)) != nil
        })
        XCTAssertEqual(incomplete.map(\.phase), [.copied])
        try assertNeedsPerson(expecting: "older local copy remains")
        try files.removeItem(at: hiddenCopy())
        try fixAutomatically(expecting: "record may be missing")
        try assertExternal()
        XCTAssertEqual(try ManifestStore().load(on: volume).items.map(\.sourcePath), [app.path])
        try undock()
    }

    func testMoveStoppedBeforeOlderCopyIsRemoved() throws {
        try interruptDock(DyingFileManager { operation, path in operation == .remove && path.contains(".macbay-") })
        XCTAssertEqual(incomplete.map(\.phase), [.linkSwapped])
        try assertNeedsPerson(expecting: "older local copy remains")
        try files.removeItem(at: hiddenCopy())
        try fixAutomatically(expecting: "record may be missing")
        try assertExternal()
        XCTAssertEqual(try ManifestStore().load(on: volume).items.count, 1)
    }

    // MARK: Restores

    func testRestoreStoppedWhileCopying() throws {
        try dock()
        let dying = DyingFileManager { _, _ in false }
        try interruptUndock(dying, StoppingRunner { copy in
            try FileManager.default.removeItem(at: copy.appendingPathComponent("Contents/other"))
            dying.isDead = true
        })
        try fixAutomatically(expecting: "Nothing was replaced")
        try assertExternal()
        try undock()
        try assertLocal()
    }

    func testRestoreStoppedWhileAppIsMissingLinksExternalAgain() throws {
        try dock()
        try interruptUndock(DyingFileManager { operation, path in operation == .move && path.hasSuffix("/Example.app") })
        XCTAssertFalse(files.fileExists(atPath: app.path))
        try fixAutomatically(expecting: "external app at")
        try assertExternal()
        try undock()
        try assertLocal()
    }

    func testRestoreStoppedBeforeExternalCopyIsRemovedKeepsBoth() throws {
        try dock()
        let external = self.external!
        try interruptUndock(DyingFileManager { operation, path in operation == .remove && path == external.path })
        try assertNeedsPerson(expecting: "may be partial or newer")
        try files.removeItem(at: external)
        try fixAutomatically(expecting: "old MacBay record may remain")
        try assertLocal()
        XCTAssertTrue(try ManifestStore().load(on: volume).items.isEmpty)
    }

    func testRestoreStoppedBeforeRecordIsRemoved() throws {
        try dock()
        let external = self.external!
        try interruptUndock(DyingFileManager { operation, path in
            operation == .createDirectory && path.hasSuffix("/MacBay") && !FileManager.default.fileExists(atPath: external.path)
        })
        XCTAssertEqual(try ManifestStore().load(on: volume).items.count, 1)
        try fixAutomatically(expecting: "old MacBay record may remain")
        try assertLocal()
        XCTAssertTrue(try ManifestStore().load(on: volume).items.isEmpty)
    }

    // MARK: Safety

    func testLaterSuccessClearsEarlierAttempt() throws {
        try interruptDock(DyingFileManager { operation, path in operation == .move && path.contains(".macbay-") })
        try files.removeItem(at: external)
        try dock()
        XCTAssertTrue(incomplete.isEmpty)
    }

    func testLaterSuccessKeepsAttemptWhoseHiddenCopyRemains() throws {
        try interruptDock(DyingFileManager { operation, _ in operation == .link })
        // The vendor app is installed again while the old original is still hidden.
        try files.copyItem(at: hiddenCopy(), to: app)
        try files.removeItem(at: external)
        try dock()
        XCTAssertEqual(incomplete.count, 1)
        XCTAssertTrue(files.fileExists(atPath: try hiddenCopy().path))
        try assertNeedsPerson(expecting: "older local copy remains")
    }

    func testJournalCannotPointRecoveryAtOtherFiles() throws {
        let victim = root.appendingPathComponent("Victim.app")
        try files.createDirectory(at: victim, withIntermediateDirectories: true)
        let hidden = apps.appendingPathComponent(".Example.app.macbay-X").path
        for (destination, backup) in [
            (victim.path, hidden),
            (MacBayPaths.applicationsRoot(on: volume).path + "/../../../Victim.app", hidden),
            (MacBayPaths.applicationsRoot(on: volume).path + "/Other.app", hidden),
            (external.path, victim.path)
        ] {
            let plan = AppMoveRecovery(fileManager: files).plan(record(destination: destination, hidden: backup), on: volume)
            XCTAssertEqual(plan.action, .manual, destination)
        }
        // A redirected Applications folder on the volume is refused as well.
        try files.createDirectory(at: MacBayPaths.externalRoot(on: volume), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: MacBayPaths.applicationsRoot(on: volume), withDestinationURL: root)
        let plan = AppMoveRecovery(fileManager: files).plan(record(destination: external.path, hidden: hidden), on: volume)
        XCTAssertEqual(plan.action, .manual)
    }

    func testRecoveryStopsWhenFilesChangeAfterReview() throws {
        try interruptDock(DyingFileManager { operation, _ in operation == .link })
        let recovery = AppMoveRecovery(fileManager: files)
        let record = try XCTUnwrap(incomplete.first)
        let plan = recovery.plan(record, on: volume)
        XCTAssertEqual(plan.action, .putBackOriginal)
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        XCTAssertFalse(try recovery.perform(plan, record: record, on: volume))
        XCTAssertTrue(files.fileExists(atPath: try hiddenCopy().path))
        XCTAssertTrue(files.fileExists(atPath: external.path))
        try files.removeItem(at: app)
        OperationJournal().removeMove(id: record.id, on: volume)
        XCTAssertFalse(try recovery.perform(plan, record: record, on: volume), "a finished operation must not be repeated")
    }

    func testFixWaitsForCopyThatOutlivedMacBay() throws {
        try interruptDock(DyingFileManager { operation, path in operation == .move && path.contains(".macbay-") })
        let before = try listing()
        for (output, status) in [("/usr/bin/ditto --rsrc \(app.path) \(external.path)\n", Int32(0)), ("", 1)] {
            let fixes = try doctor(fix: true, runner: ProcessListRunner(output: output, status: status)).fixes
            XCTAssertEqual(fixes.filter { $0.code == .incompleteOperation }.map(\.status), [.skipped])
            XCTAssertEqual(try listing(), before)
        }
        let other = ProcessListRunner(output: "/usr/bin/ditto --rsrc /a \(external.path)2\n", status: 0)
        XCTAssertEqual(try doctor(fix: true, runner: other).fixes.filter { $0.code == .incompleteOperation }.map(\.status), [.fixed])
        try assertLocal()
    }

    // MARK: Helpers

    private var incomplete: [MoveOperationRecord] { OperationJournal().listIncompleteMoves(on: volume) }

    private func record(destination: String, hidden: String) -> MoveOperationRecord {
        MoveOperationRecord(id: "x", kind: .move, name: "Example.app", sourcePath: app.path, destinationPath: destination,
            backupPath: hidden, volumePath: volume.path, phase: .copied, timestamp: "2026-12-28T00:00:00Z")
    }

    private func dock() throws { _ = try migrator().dock(appName: app.path, on: volume, dryRun: false, force: true) }
    private func undock() throws { _ = try migrator().undock(appName: app.path, from: volume, dryRun: false) }

    private func interruptDock(_ manager: DyingFileManager, _ runner: StoppingRunner = StoppingRunner()) throws {
        XCTAssertThrowsError(try migrator(manager, runner).dock(appName: app.path, on: volume, dryRun: false, force: true))
        XCTAssertTrue(manager.isDead, "the move never reached the stopping point")
    }

    private func interruptUndock(_ manager: DyingFileManager, _ runner: StoppingRunner = StoppingRunner()) throws {
        XCTAssertThrowsError(try migrator(manager, runner).undock(appName: app.path, from: volume, dryRun: false))
        XCTAssertTrue(manager.isDead, "the restore never reached the stopping point")
    }

    private func findings() throws -> [DoctorFinding] {
        try doctor().findings.filter { $0.code == .incompleteOperation }
    }

    /// Checks the explanation, that a preview changes nothing, and that the fix clears the journal.
    private func fixAutomatically(expecting text: String, line: UInt = #line) throws {
        let finding = try XCTUnwrap(findings().first, line: line)
        XCTAssertTrue(finding.detail.contains(text), finding.detail, line: line)
        XCTAssertTrue(finding.recommendation.contains("mb doctor --fix"), line: line)
        let before = try listing()
        let preview = try doctor(fix: true, dryRun: true).fixes.filter { $0.code == .incompleteOperation }
        XCTAssertEqual(preview.map(\.status), [.planned], line: line)
        XCTAssertEqual(try listing(), before, "a preview must not change files", line: line)
        let fixed = try doctor(fix: true).fixes.filter { $0.code == .incompleteOperation }
        XCTAssertEqual(fixed.map(\.status), [.fixed], fixed.map(\.detail).joined(), line: line)
        XCTAssertTrue(incomplete.isEmpty, line: line)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: apps.path), ["Example.app"], line: line)
    }

    private func assertNeedsPerson(expecting text: String, line: UInt = #line) throws {
        let finding = try XCTUnwrap(findings().first, line: line)
        XCTAssertTrue(finding.detail.contains(text), finding.detail, line: line)
        let before = try listing()
        let fixes = try doctor(fix: true).fixes.filter { $0.code == .incompleteOperation }
        XCTAssertEqual(fixes.map(\.status), [.skipped], line: line)
        XCTAssertEqual(try listing(), before, "nothing may change without a person", line: line)
    }

    private func listing() throws -> [String] {
        try files.subpathsOfDirectory(atPath: root.path).filter { !$0.hasSuffix(".lock") }.sorted()
    }

    private func hiddenCopy() throws -> URL {
        apps.appendingPathComponent(try XCTUnwrap(files.contentsOfDirectory(atPath: apps.path).first { $0.contains(".macbay-") }))
    }

    private func assertLocal(line: UInt = #line) throws {
        XCTAssertFalse(isLink(app), line: line)
        try assertContents(line: line)
    }

    private func assertExternal(line: UInt = #line) throws {
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: app.path), external.path, line: line)
        try assertContents(line: line)
    }

    private func assertContents(line: UInt) throws {
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/data")), Data("v1".utf8), line: line)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/other")), Data("second".utf8), line: line)
    }

    private func isLink(_ url: URL) -> Bool { (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil }

    private func volumeManager() -> VolumeManager {
        func info(_ path: String, isInternal: Bool) -> VolumeDiskInfo {
            VolumeDiskInfo(mountPoint: path, isInternal: isInternal, filesystemType: "apfs", isWritableVolume: true,
                busProtocol: isInternal ? "Apple Fabric" : "PCI-Express", volumeName: isInternal ? "Internal" : "ExtDrive",
                totalBytes: 1_000_000_000_000, availableBytes: 500_000_000_000, volumeUUID: path)
        }
        return VolumeManager(
            fileManager: MockFileManager(mountedPaths: ["/", volume.path]),
            diskInfoProvider: MockDiskInfoProvider(["/": info("/", isInternal: true), volume.path: info(volume.path, isInternal: false)]),
            volumeMountPrefix: root.path
        )
    }

    private func migrator(_ manager: FileManager = .default, _ runner: StoppingRunner = StoppingRunner()) -> BundleMigrator {
        BundleMigrator(fileManager: manager, commandRunner: runner, volumeManager: volumeManager(),
            operationLock: NoOpVolumeOperationLock())
    }

    private func doctor(
        fix: Bool = false, dryRun: Bool = false, runner: any CommandRunner = ProcessListRunner(output: "", status: 0)
    ) throws -> DoctorReport {
        try DoctorChecker(
            commandRunner: runner,
            volumeManager: volumeManager(),
            configStore: ConfigStore(environment: ["XDG_CONFIG_HOME": root.appendingPathComponent("config").path], homeDirectory: root),
            operationLock: NoOpVolumeOperationLock()
        ).check(volumePath: volume.path, applicationDirectories: [apps], developerCacheTargets: [], fix: fix, dryRun: dryRun)
    }
}

/// Fails every change from a chosen moment on, which leaves the disk as a killed process would.
private final class DyingFileManager: FileManager, @unchecked Sendable {
    enum Operation { case move, remove, link, createDirectory }
    var isDead = false
    private let diesBefore: (Operation, String) -> Bool

    init(diesBefore: @escaping (Operation, String) -> Bool) {
        self.diesBefore = diesBefore
        super.init()
    }

    private func check(_ operation: Operation, _ path: String) throws {
        if !isDead, diesBefore(operation, path) { isDead = true }
        if isDead { throw CocoaError(.fileWriteUnknown) }
    }

    override func moveItem(at source: URL, to destination: URL) throws {
        try check(.move, destination.path)
        try super.moveItem(at: source, to: destination)
    }

    override func removeItem(at url: URL) throws {
        try check(.remove, url.path)
        try super.removeItem(at: url)
    }

    override func createSymbolicLink(atPath path: String, withDestinationPath destination: String) throws {
        try check(.link, path)
        try super.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    override func createDirectory(at url: URL, withIntermediateDirectories: Bool, attributes: [FileAttributeKey: Any]? = nil) throws {
        try check(.createDirectory, url.path)
        try super.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories, attributes: attributes)
    }
}

private struct ProcessListRunner: CommandRunner {
    let output: String
    let status: Int32
    func run(_ executable: String, arguments: [String]) throws -> CommandResult {
        CommandResult(status: status, standardOutput: output, standardError: "")
    }
}

private final class StoppingRunner: CommandRunner, @unchecked Sendable {
    private let base = TestBundleCommandRunner(entitlementsXml: "<plist><dict></dict></plist>")
    private let afterCopy: (URL) throws -> Void

    init(_ afterCopy: @escaping (URL) throws -> Void = { _ in }) { self.afterCopy = afterCopy }

    func run(_ executable: String, arguments: [String]) throws -> CommandResult {
        let result = try base.run(executable, arguments: arguments)
        if executable.hasSuffix("/ditto"), let copy = arguments.last { try afterCopy(URL(fileURLWithPath: copy)) }
        return result
    }
}
