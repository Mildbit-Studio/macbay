import Foundation
import XCTest
@testable import MacBayKit

/// Every case checks that a move or restore never deletes the only good copy
/// when the copy is incomplete or something changes while it runs.
final class CopyVerificationTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!
    private var home: URL!
    private var volume: URL!
    private var source: URL!
    private var external: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("CopyVerification-\(UUID().uuidString)")
        volume = root.appendingPathComponent("ExtDrive")
        try files.createDirectory(at: volume, withIntermediateDirectories: true)
        // Moves reject temporary locations, so sources need a unique folder in the home directory.
        home = files.homeDirectoryForCurrentUser.appendingPathComponent("MacBayTests-\(UUID().uuidString)")
        source = home.appendingPathComponent("Games")
        external = MacBayPaths.dataRoot(on: volume).appendingPathComponent("Games")
        try write("payload", to: source.appendingPathComponent("Sub/file.txt"))
        try write("second", to: source.appendingPathComponent("other.txt"))
    }

    override func tearDownWithError() throws {
        try? files.removeItemMakingWritable(at: root)
        try? files.removeItemMakingWritable(at: home)
    }

    // MARK: Moving a directory or file

    func testIncompleteCopyKeepsOriginalAndLeavesNothingBehind() throws {
        let manager = makeManager { _, copy in
            try FileManager.default.removeItem(at: copy.appendingPathComponent("other.txt"))
        }
        XCTAssertThrowsError(try manager.move(path: source.path, on: volume, dryRun: false)) {
            XCTAssertTrue($0.localizedDescription.contains("other.txt"), $0.localizedDescription)
        }
        try assertOriginalUntouched()
    }

    func testTruncatedCopyKeepsOriginal() throws {
        let manager = makeManager { _, copy in
            try Data("pay".utf8).write(to: copy.appendingPathComponent("Sub/file.txt"))
        }
        XCTAssertThrowsError(try manager.move(path: source.path, on: volume, dryRun: false))
        try assertOriginalUntouched()
    }

    func testOriginalChangedDuringMoveIsPutBackWithItsNewContents() throws {
        // Same length, so only the change check can notice it.
        let manager = makeManager { original, _ in
            try Data("PAYLOAD".utf8).write(to: original.appendingPathComponent("Sub/file.txt"))
        }
        XCTAssertThrowsError(try manager.move(path: source.path, on: volume, dryRun: false)) {
            XCTAssertTrue($0.localizedDescription.contains("changed while"), $0.localizedDescription)
        }
        try assertOriginalUntouched(payload: "PAYLOAD")
    }

    func testFileAddedDuringMoveIsKept() throws {
        let manager = makeManager { original, _ in
            try Data("new".utf8).write(to: original.appendingPathComponent("Sub/new.txt"))
        }
        XCTAssertThrowsError(try manager.move(path: source.path, on: volume, dryRun: false))
        try assertOriginalUntouched()
        XCTAssertEqual(try read(source.appendingPathComponent("Sub/new.txt")), "new")
    }

    func testSingleFileChangedDuringMoveIsKept() throws {
        let file = source.appendingPathComponent("other.txt")
        let manager = makeManager { original, _ in try Data("SECOND".utf8).write(to: original) }
        XCTAssertThrowsError(try manager.move(path: file.path, on: volume, dryRun: false))
        XCTAssertFalse(isLink(file))
        XCTAssertEqual(try read(file), "SECOND")
        XCTAssertTrue(OperationJournal().listIncompleteMoves(on: volume).isEmpty)
    }

    func testDirectoryMigratorKeepsOriginalChangedDuringCopy() throws {
        let migrator = DirectoryMigrator(commandRunner: InterferingRunner { original, _ in
            try Data("PAYLOAD".utf8).write(to: original.appendingPathComponent("Sub/file.txt"))
        })
        XCTAssertThrowsError(try migrator.migrate(source: source, destination: external, operation: "test", dryRun: false))
        try assertOriginalUntouched(payload: "PAYLOAD")
    }

    // MARK: Restoring

    func testIncompleteRestoreKeepsLinkAndExternalCopy() throws {
        try moveToVolume()
        let manager = makeManager { _, copy in
            try FileManager.default.removeItem(at: copy.appendingPathComponent("other.txt"))
        }
        XCTAssertThrowsError(try manager.unmove(path: source.path, from: nil, dryRun: false))
        try assertStillExternal()
    }

    func testExternalCopyChangedDuringRestoreIsKept() throws {
        try moveToVolume()
        let manager = makeManager { original, _ in
            try Data("PAYLOAD".utf8).write(to: original.appendingPathComponent("Sub/file.txt"))
        }
        XCTAssertThrowsError(try manager.unmove(path: source.path, from: nil, dryRun: false))
        try assertStillExternal(payload: "PAYLOAD")
    }

    func testDirectoryCreatedInPlaceOfLinkDuringRestoreIsNotDeleted() throws {
        try moveToVolume()
        let link = source!
        let manager = makeManager { _, _ in
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
            try Data("new data".utf8).write(to: link.appendingPathComponent("keep.txt"))
        }
        XCTAssertThrowsError(try manager.unmove(path: source.path, from: nil, dryRun: false)) {
            XCTAssertTrue($0.localizedDescription.contains("changed while"), $0.localizedDescription)
        }
        XCTAssertEqual(try read(source.appendingPathComponent("keep.txt")), "new data")
        XCTAssertEqual(try read(external.appendingPathComponent("Sub/file.txt")), "payload")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.path), ["Games"])
    }

    func testLinkRepointedDuringRestoreIsNotReplaced() throws {
        try moveToVolume()
        let link = source!
        let elsewhere = root.appendingPathComponent("elsewhere")
        let manager = makeManager { _, _ in
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        }
        XCTAssertThrowsError(try manager.unmove(path: source.path, from: nil, dryRun: false))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: source.path), elsewhere.path)
        XCTAssertEqual(try read(external.appendingPathComponent("Sub/file.txt")), "payload")
    }

    func testWriteToExternalCopyAfterSwapKeepsBothCopies() throws {
        try moveToVolume()
        let payload = external.appendingPathComponent("Sub/file.txt")
        let manager = makeManager(fileManager: SwapHookFileManager(suffix: "/Games") {
            try Data("PAYLOAD".utf8).write(to: payload)
        })
        XCTAssertThrowsError(try manager.unmove(path: source.path, from: nil, dryRun: false)) {
            XCTAssertTrue($0.localizedDescription.contains("Both copies were kept"), $0.localizedDescription)
        }
        XCTAssertEqual(try read(payload), "PAYLOAD")
        XCTAssertFalse(isLink(source))
        XCTAssertEqual(try read(source.appendingPathComponent("Sub/file.txt")), "payload")
        XCTAssertEqual(OperationJournal().listIncompleteMoves(on: volume).first?.phase, .linkSwapped)
    }

    // MARK: Applications

    func testAppChangedDuringDockIsPutBack() throws {
        let app = try makeApp()
        let migrator = makeMigrator { original, _ in
            try Data("v2".utf8).write(to: original.appendingPathComponent("Contents/data"))
        }
        XCTAssertThrowsError(try migrator.dock(appName: app.path, on: volume, dryRun: false, force: true))
        XCTAssertFalse(isLink(app))
        XCTAssertEqual(try read(app.appendingPathComponent("Contents/data")), "v2")
        XCTAssertFalse(files.fileExists(atPath: externalApp.path))
    }

    func testDockKeepsCompleteCopyWhenBackupRemovalStopsPartway() throws {
        let app = try makeApp()
        try write("first", to: app.appendingPathComponent("first.bin"))
        let failing = MigrationFailureFileManager()
        failing.failBackupRemoval = true
        XCTAssertThrowsError(try makeMigrator(fileManager: failing).dock(appName: app.path, on: volume, dryRun: false, force: true))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: app.path), externalApp.path)
        XCTAssertEqual(try read(app.appendingPathComponent("first.bin")), "first")
        XCTAssertEqual(try ManifestStore().load(on: volume).items.map(\.sourcePath), [app.path])
    }

    func testAppInstalledOverLinkDuringUndockIsNotDeleted() throws {
        let app = try makeApp()
        _ = try makeMigrator().dock(appName: app.path, on: volume, dryRun: false, force: true)
        let migrator = makeMigrator { _, _ in
            try FileManager.default.removeItem(at: app)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data("vendor".utf8).write(to: app.appendingPathComponent("updated"))
        }
        XCTAssertThrowsError(try migrator.undock(appName: app.path, from: volume, dryRun: false))
        XCTAssertEqual(try read(app.appendingPathComponent("updated")), "vendor")
        XCTAssertEqual(try read(externalApp.appendingPathComponent("Contents/data")), "v1")
    }

    func testAppRoundTripStillWorks() throws {
        let app = try makeApp()
        _ = try makeMigrator().dock(appName: app.path, on: volume, dryRun: false, force: true)
        XCTAssertTrue(isLink(app))
        _ = try makeMigrator().undock(appName: app.path, from: volume, dryRun: false)
        XCTAssertFalse(isLink(app))
        XCTAssertEqual(try read(app.appendingPathComponent("Contents/data")), "v1")
        XCTAssertFalse(files.fileExists(atPath: externalApp.path))
    }

    // MARK: Real ditto

    func testRealDittoCopyOfUnusualTreeIsAccepted() throws {
        try files.createSymbolicLink(atPath: source.path + "/broken", withDestinationPath: "/nonexistent")
        try files.createSymbolicLink(atPath: source.path + "/relative", withDestinationPath: "other.txt")
        try files.linkItem(atPath: source.path + "/other.txt", toPath: source.path + "/hardlink")
        try write("finder", to: source.appendingPathComponent(".DS_Store"))
        try write("", to: source.appendingPathComponent("한글 이름/empty"))
        // ditto folds AppleDouble files into metadata, so they never appear in the copy.
        try Data([0, 5, 0x16, 7, 0, 2, 0, 0]).write(to: source.appendingPathComponent("._other.txt"))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: source.path + "/Sub")

        let verification = try CopyVerification(original: source, fileManager: files)
        let copy = root.appendingPathComponent("copy")
        let result = try SystemCommandRunner().run(
            "/usr/bin/ditto", arguments: ["--rsrc", "--extattr", "--acl", source.path, copy.path]
        )
        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertNoThrow(try verification.requireComplete(copy: copy))
        XCTAssertNoThrow(try verification.requireUnchanged(original: source))
    }

    func testFinderMetadataDoesNotCountAsAChange() throws {
        let verification = try CopyVerification(original: source, fileManager: files)
        try write("finder", to: source.appendingPathComponent(".DS_Store"))
        XCTAssertNoThrow(try verification.requireUnchanged(original: source))
    }

    // MARK: Helpers

    private var externalApp: URL { MacBayPaths.applicationsRoot(on: volume).appendingPathComponent("Sample.app") }

    private func assertOriginalUntouched(
        payload: String = "payload", file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertFalse(isLink(source), file: file, line: line)
        XCTAssertEqual(try read(source.appendingPathComponent("Sub/file.txt")), payload, file: file, line: line)
        XCTAssertEqual(try read(source.appendingPathComponent("other.txt")), "second", file: file, line: line)
        XCTAssertFalse(files.fileExists(atPath: external.path), file: file, line: line)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.path), ["Games"], file: file, line: line)
        XCTAssertTrue(OperationJournal().listIncompleteMoves(on: volume).isEmpty, file: file, line: line)
    }

    private func assertStillExternal(
        payload: String = "payload", file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: source.path), external.path, file: file, line: line)
        XCTAssertEqual(try read(external.appendingPathComponent("Sub/file.txt")), payload, file: file, line: line)
        XCTAssertEqual(try read(external.appendingPathComponent("other.txt")), "second", file: file, line: line)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.path), ["Games"], file: file, line: line)
        XCTAssertEqual(try ManifestStore().load(on: volume).items.count, 1, file: file, line: line)
    }

    private func moveToVolume() throws {
        _ = try makeManager().move(path: source.path, on: volume, dryRun: false)
        XCTAssertTrue(isLink(source))
    }

    private func makeApp() throws -> URL {
        let app = home.appendingPathComponent("Sample.app")
        try write("v1", to: app.appendingPathComponent("Contents/data"))
        let info = ["CFBundleExecutable": "Sample", "CFBundleIdentifier": "com.example.Sample", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    private func makeVolumeManager() -> VolumeManager {
        func info(_ path: String, isInternal: Bool) -> VolumeDiskInfo {
            VolumeDiskInfo(mountPoint: path, isInternal: isInternal, filesystemType: "apfs", isWritableVolume: true,
                busProtocol: isInternal ? "Apple Fabric" : "PCI-Express", volumeName: isInternal ? "Internal" : "ExtDrive",
                totalBytes: 1_000_000_000_000, availableBytes: 500_000_000_000, volumeUUID: path)
        }
        return VolumeManager(
            fileManager: MockFileManager(mountedPaths: ["/", volume.path]),
            diskInfoProvider: MockDiskInfoProvider([
                "/": info("/", isInternal: true), volume.path: info(volume.path, isInternal: false)
            ]),
            volumeMountPrefix: root.path
        )
    }

    private func makeManager(
        fileManager: FileManager = .default,
        afterCopy: @escaping (URL, URL) throws -> Void = { _, _ in }
    ) -> DirectoryMoveManager {
        DirectoryMoveManager(fileManager: fileManager, commandRunner: InterferingRunner(afterCopy),
            volumeManager: makeVolumeManager(), operationLock: NoOpVolumeOperationLock())
    }

    private func makeMigrator(
        fileManager: FileManager = .default,
        afterCopy: @escaping (URL, URL) throws -> Void = { _, _ in }
    ) -> BundleMigrator {
        BundleMigrator(fileManager: fileManager, commandRunner: InterferingRunner(afterCopy),
            volumeManager: makeVolumeManager(), operationLock: NoOpVolumeOperationLock())
    }

    private func write(_ text: String, to url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }
    private func isLink(_ url: URL) -> Bool { (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil }
}

/// Copies like `ditto`, then lets a test act as another program touching the files.
private final class InterferingRunner: CommandRunner, @unchecked Sendable {
    private let base = TestBundleCommandRunner(entitlementsXml: "<plist><dict></dict></plist>")
    private let afterCopy: (URL, URL) throws -> Void

    init(_ afterCopy: @escaping (URL, URL) throws -> Void) { self.afterCopy = afterCopy }

    func run(_ executable: String, arguments: [String]) throws -> CommandResult {
        let result = try base.run(executable, arguments: arguments)
        if executable.hasSuffix("/ditto") {
            let paths = arguments.suffix(2).map { URL(fileURLWithPath: $0) }
            try afterCopy(paths[0], paths[1])
        }
        return result
    }
}

/// Runs an action right after a restored copy lands at its final path.
private final class SwapHookFileManager: FileManager, @unchecked Sendable {
    private let suffix: String
    private let action: () throws -> Void

    init(suffix: String, action: @escaping () throws -> Void) {
        self.suffix = suffix
        self.action = action
        super.init()
    }

    override func moveItem(at source: URL, to destination: URL) throws {
        try super.moveItem(at: source, to: destination)
        if destination.path.hasSuffix(suffix) { try action() }
    }
}
