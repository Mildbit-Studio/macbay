import Foundation
import MacBayKit
import XCTest
@testable import MacBayGUI

final class GUICompatibilityTextTests: XCTestCase {
    /// Uses the real inspector, so a reworded engine reason fails here instead of reaching the app untranslated.
    func testEveryReasonFromTheInspectorHasPlainWording() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Fixture.app"), contents = app.appendingPathComponent("Contents")
        for folder in ["Library/SystemExtensions", "Extensions", "Library/DriverExtensions", "Library/LaunchServices"] {
            let url = contents.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("item"))
        }
        let info: [String: Any] = ["NSSystemExtensionUsageDescription": "x", "OSKernelExtensionUsageDescription": "x",
                                   "SMPrivilegedExecutables": ["helper": "x"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let reasons = AppInspector().assess(bundleURL: app).reasons
            + AppInspector().assess(bundleURL: root.appendingPathComponent("Missing.app")).reasons
        XCTAssertGreaterThanOrEqual(reasons.count, 8)
        for reason in reasons { XCTAssertNotEqual(GUICompatibilityText.explain([reason]), [reason]) }
    }

    func testRepeatedMeaningsAreShownOnce() {
        let text = GUICompatibilityText.explain(["Application declares privileged helper tools",
                                                 "Application contains LaunchServices helper tools"])
        XCTAssertEqual(text.count, 1)
        XCTAssertTrue(text[0].contains("administrator"))
    }

    func testBlockedAppsShowOnlyWhatBlocksThem() {
        let text = GUICompatibilityText.explain(["Application requires virtualization entitlement",
                                                 "Application declares privileged helper tools"])
        XCTAssertEqual(text.count, 1)
        XCTAssertTrue(text[0].contains("virtual machines"))
    }

    func testUnknownReasonsAreKept() {
        XCTAssertEqual(GUICompatibilityText.explain(["Something new"]), ["Something new"])
    }
}
