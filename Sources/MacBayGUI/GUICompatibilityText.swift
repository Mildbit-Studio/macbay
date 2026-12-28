import Foundation

/// Says what an engine compatibility reason means for the person. The CLI keeps the original wording.
enum GUICompatibilityText {
    private static let helper = "It installs a helper that runs with administrator access. After the move, macOS may ask for your password or approval again."
    private static let system = "It adds a component to macOS itself, which only works while the app stays on this Mac."
    private static let unreadable = "MacBay couldn't finish checking this app, so it won't move it."
    private static let damaged = "The app looks damaged or incomplete. Reinstall it, then refresh."

    private static let risks = [
        "Application declares privileged helper tools": helper,
        "Application contains LaunchServices helper tools": helper,
        "Application contains DMG relocation prompt code": "It may ask to be moved to the Applications folder when it opens. Decline, or it may stop opening from the drive."
    ]
    private static let blockers = [
        "Application contains system extensions": system,
        "Application declares system extension usage description": system,
        "Application contains kernel extensions": system,
        "Application contains driver extensions": system,
        "Application declares kernel extension usage description": system,
        "Application requires virtualization entitlement": "It runs virtual machines, which may not work from an external drive.",
        "Circular link detected": "Its link points back to itself, so the app can't be found.",
        "Target unavailable": "Its drive may be disconnected, or the copy on it was moved or deleted.",
        "Volume check failed": "MacBay couldn't check the drive this app is on."
    ]
    private static let prefixes = [
        "Invalid or missing application bundle:": damaged,
        "Corrupted application bundle:": damaged,
        "Code signature inspection failed for ": unreadable,
        "Unable to inspect code signature entitlements:": unreadable,
        "Failed to scan bundle contents:": unreadable
    ]

    /// Each meaning once. When something blocks the move, risks that only matter after a move are left out.
    /// A reason with no plain wording is returned as it is, never dropped.
    static func explain(_ reasons: [String]) -> [String] {
        let blocking = reasons.filter { risks[$0] == nil }
        var seen = Set<String>()
        return (blocking.isEmpty ? reasons : blocking).map { reason in
            risks[reason] ?? blockers[reason] ?? prefixes.first { reason.hasPrefix($0.key) }?.value ?? reason
        }.filter { seen.insert($0).inserted }
    }
}
