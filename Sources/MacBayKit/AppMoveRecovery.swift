import Foundation

/// Explains and, where the files leave no doubt, finishes or reverses an app move or
/// restore that stopped partway. Decisions come from what is on disk rather than the
/// journal phase alone, because the process can die between a change and its record.
struct AppMoveRecovery {
    enum Action: Equatable {
        /// The original never moved; drop the unlinked external copy.
        case discardCopy
        /// The original was set aside but nothing replaced it; put it back.
        case putBackOriginal
        /// The app already runs from the external drive; save its record.
        case finishMove
        /// The app still runs from the external drive; drop the unfinished local copy.
        case discardRestore
        /// The link was removed before the local copy took its place; link the external app again.
        case relink
        /// The app is local and the external copy is gone; remove the old record.
        case finishRestore
        /// Something needs a person to look at it. Nothing is changed.
        case manual
    }

    struct Plan: Equatable {
        let action: Action
        let state: String
        let nextStep: String
        var isAutomatic: Bool { action != .manual }
    }

    private let fileManager: FileManager
    private let journal: OperationJournal
    private let manifestStore: ManifestStore

    init(fileManager: FileManager) {
        self.fileManager = fileManager
        journal = OperationJournal(fileManager: fileManager)
        manifestStore = ManifestStore(fileManager: fileManager)
    }

    func plan(_ record: MoveOperationRecord, on volume: URL) -> Plan {
        let source = record.sourcePath, external = record.destinationPath
        guard let hidden = record.backupPath, hasExpectedPaths(record, hidden: hidden, on: volume) else {
            return manual("The recorded paths do not match an app managed on this volume.",
                          "Inspect \(source) and \(external) yourself. MacBay will not change either one.")
        }
        let link = try? fileManager.destinationOfSymbolicLink(atPath: source)
        let isLinked = link.map { samePath($0, external) } ?? false
        let hasLocalApp = link == nil && fileManager.fileExists(atPath: source)
        let isMissing = link == nil && !hasLocalApp
        let hasExternal = isRealItem(external)
        let hasHidden = exists(hidden)
        // The hidden original is deleted only after this phase, so before it the original is whole.
        let beforeSwap = record.phase == .started || record.phase == .copied

        switch record.kind {
        case .move:
            if beforeSwap, hasLocalApp, !hasHidden {
                return automatic(.discardCopy, "The original app is still at \(source). The external copy at \(external) may be partial.",
                                 "remove the unfinished external copy, then move the app again")
            }
            if beforeSwap, isMissing, isRealItem(hidden) {
                return automatic(.putBackOriginal, "The app is missing from \(source), but the original is safe at \(hidden).",
                                 "put the original back and remove the unlinked external copy")
            }
            if isLinked, hasExternal {
                if hasHidden {
                    return manual("The app now runs from \(external). An older local copy remains at \(hidden).",
                                  "Open the app to confirm it works, delete \(hidden), then run 'mb doctor --fix'.")
                }
                return automatic(.finishMove, "The app now runs from \(external), but its MacBay record may be missing.",
                                 "save the record")
            }
        case .restore:
            if isLinked, hasExternal {
                return automatic(.discardRestore, "The app still runs from \(external). Nothing was replaced.",
                                 "remove the unfinished local copy, then restore the app again")
            }
            if beforeSwap, isMissing, hasExternal {
                return automatic(.relink, "The link at \(source) is missing, but the external app at \(external) was kept.",
                                 "link the external app again and remove the unfinished local copy")
            }
            if hasLocalApp, hasExternal {
                return manual("The app is at \(source), and an external copy that may be partial or newer remains at \(external).",
                              "Open the local app to confirm it works, delete \(external), then run 'mb doctor --fix'.")
            }
            if hasLocalApp, hasHidden {
                return manual("The app is at \(source). An unfinished copy remains at \(hidden).",
                              "Open the app to confirm it works, delete \(hidden), then run 'mb doctor --fix'.")
            }
            if hasLocalApp {
                return automatic(.finishRestore, "The app is back at \(source), but its old MacBay record may remain.",
                                 "remove the old record")
            }
        }
        return manual("The files do not match any known stopping point.",
                      "Inspect \(source), \(external), and \(hidden) before changing anything.")
    }

    /// Call while holding the volume lock. Returns nil when the operation moved on since it was
    /// planned, in which case nothing is changed.
    func perform(_ expected: Plan, record: MoveOperationRecord, on volume: URL) throws -> Bool {
        guard expected.isAutomatic, let hidden = record.backupPath,
              journal.listIncompleteMoves(on: volume).contains(record),
              plan(record, on: volume) == expected else { return false }
        let source = URL(fileURLWithPath: record.sourcePath)
        let external = URL(fileURLWithPath: record.destinationPath)
        let hiddenURL = URL(fileURLWithPath: hidden)

        switch expected.action {
        case .manual:
            return false
        case .discardCopy:
            try removeIfPresent(external)
        case .putBackOriginal:
            try fileManager.moveItemPreservingPermissions(at: hiddenURL, to: source)
            try removeIfPresent(external)
        case .finishMove:
            let isRecorded = try manifestStore.load(on: volume).items.contains {
                samePath($0.sourcePath, source.path) && samePath($0.externalPath, external.path)
            }
            if !isRecorded {
                let item = DockedItem(
                    name: record.name, sourcePath: source.path, externalPath: external.path,
                    sizeBytes: try FileSizeCalculator(fileManager: fileManager).size(of: external),
                    kind: .application, dockedAt: macBayTimestamp()
                )
                try manifestStore.updating(on: volume) { manifest in
                    manifest.items.removeAll { $0.sourcePath == item.sourcePath }
                    manifest.items.append(item)
                }
            }
        case .discardRestore:
            try removeIfPresent(hiddenURL)
        case .relink:
            try fileManager.createSymbolicLink(atPath: source.path, withDestinationPath: external.path)
            try removeIfPresent(hiddenURL)
        case .finishRestore:
            try manifestStore.updating(on: volume) { manifest in
                manifest.items.removeAll { $0.sourcePath == source.path || $0.externalPath == external.path }
            }
        }
        journal.removeMove(id: record.id, on: volume)
        return true
    }

    private func automatic(_ action: Action, _ state: String, _ step: String) -> Plan {
        Plan(action: action, state: state, nextStep: "'mb doctor --fix' can \(step). Add --dry-run to preview.")
    }

    private func manual(_ state: String, _ step: String) -> Plan {
        Plan(action: .manual, state: state, nextStep: step)
    }

    /// Recovery deletes and renames files, so an edited journal must not be able to point it
    /// anywhere but this app, its hidden sibling, and its place on this volume.
    private func hasExpectedPaths(_ record: MoveOperationRecord, hidden: String, on volume: URL) -> Bool {
        let source = URL(fileURLWithPath: record.sourcePath)
        let hiddenURL = URL(fileURLWithPath: hidden)
        let expected = MacBayPaths.applicationsRoot(on: volume).appendingPathComponent(source.lastPathComponent)
        let external = URL(fileURLWithPath: record.destinationPath)
        let marker = record.kind == .move ? "macbay-" : "macbay-restore-"
        let realRoot = MacBayPaths.applicationsRoot(on: volume.resolvingSymlinksInPath()).path
        return source.pathExtension.lowercased() == "app"
            && samePath(record.volumePath, volume.path)
            && samePath(external.path, expected.path)
            && external.deletingLastPathComponent().resolvingSymlinksInPath().path == realRoot
            && samePath(hiddenURL.path, source.deletingLastPathComponent().appendingPathComponent(hiddenURL.lastPathComponent).path)
            && hiddenURL.lastPathComponent.hasPrefix(".\(source.lastPathComponent).\(marker)")
    }

    private func removeIfPresent(_ url: URL) throws {
        if exists(url.path) { try fileManager.removeItemMakingWritable(at: url) }
    }

    private func exists(_ path: String) -> Bool {
        fileManager.fileExists(atPath: path) || (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil
    }

    private func isRealItem(_ path: String) -> Bool {
        fileManager.fileExists(atPath: path) && (try? fileManager.destinationOfSymbolicLink(atPath: path)) == nil
    }

    private func samePath(_ left: String, _ right: String) -> Bool {
        // `standardizedFileURL` answers differently once a path is gone, and here one side often is,
        // so only the parent folder is resolved.
        func resolved(_ path: String) -> String {
            let url = URL(fileURLWithPath: path)
            return url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
        }
        return resolved(left) == resolved(right)
    }
}

extension MoveOperationRecord {
    /// Diagnostics report these paths in this order.
    public var recordedPaths: [String] { [sourcePath, destinationPath] + [backupPath].compactMap { $0 } }

    /// The hidden copy tells apart several interrupted attempts for the same app or folder.
    public func matches(_ finding: DoctorFinding) -> Bool { finding.paths == recordedPaths }

    /// Apps live in their own folder on the volume and use `mb dock` and `mb undock`.
    var isApplicationMove: Bool {
        let folder = MacBayPaths.applicationsRoot(on: URL(fileURLWithPath: volumePath))
        return destinationPath.hasPrefix(folder.path + "/")
            || URL(fileURLWithPath: destinationPath).deletingLastPathComponent().resolvingSymlinksInPath().path
                == folder.resolvingSymlinksInPath().path
    }

    /// The command to show for an interrupted app move: a preview when MacBay can finish it,
    /// nothing when a person has to look first. Nil for folders and Xcode data.
    public func appRecoveryCommand(quotedVolume: String, fileManager: FileManager = .default) -> AppRecoveryCommand? {
        guard isApplicationMove else { return nil }
        let plan = AppMoveRecovery(fileManager: fileManager).plan(self, on: URL(fileURLWithPath: volumePath))
        return AppRecoveryCommand(command: plan.isAutomatic ? "mb doctor --volume \(quotedVolume) --fix --dry-run" : nil)
    }
}

public struct AppRecoveryCommand: Equatable, Sendable {
    public let command: String?
}
