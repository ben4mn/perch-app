import XCTest
@testable import PerchKit

/// When Perch may come in front of the app being used. Reported: Perch popped in front while another app was in
/// app. The candidates in the code were the reopen that the update's relaunch sends while the old copy is
/// still quitting, the notch ordering its window front at every app switch, and the main window bringing
/// Perch forward whatever asked for it.
final class ActivationPolicyTests: XCTestCase {
    private func context(active: Bool = false, byUpdater: Bool = false, since: TimeInterval = 600, restarting: Bool = false) -> ActivationContext {
        ActivationContext(isActive: active, launchedByUpdater: byUpdater, secondsSinceLaunch: since, restartingForUpdate: restarting)
    }

    // MARK: The main window

    func testSomethingDoneInPerchBringsItForward() {
        // A button in the notch: the notch never makes Perch the app in front, so the window needs it.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .userAction, context: context()), .showAndActivate)
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .userAction, context: context(active: true)), .showAndActivate)
    }

    func testAReopenShowsTheWindowButLeavesBringingPerchForwardToMacOS() {
        // A click on the Dock, Finder or Spotlight: macOS brings Perch forward itself. `open -g` doesn't, and
        // Perch must not either.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .dockReopen, context: context()), .showOnly)
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .dockReopen, context: context(active: true)), .showOnly)
    }

    func testTheUpdatersOwnReopenIsIgnored() {
        // Just relaunched by the updater, in the background: a reopen with Perch behind is the updater's.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .dockReopen, context: context(byUpdater: true, since: 3)), .nothing)
        // A Dock click brings Perch in front first, so it still works.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .dockReopen, context: context(active: true, byUpdater: true, since: 3)), .showOnly)
        // And once the relaunch is well past, a reopen is an ordinary one.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .dockReopen, context: context(byUpdater: true, since: ActivationPolicy.updaterQuietPeriod + 1)), .showOnly)
    }

    func testACopyQuittingForAnUpdateShowsNothing() {
        for reason in ActivationReason.allCases {
            XCTAssertEqual(ActivationPolicy.mainWindow(for: reason, context: context(restarting: true)), .nothing, reason.rawValue)
        }
    }

    func testALinkBringsTheTaskForward() {
        // A perch:// link is a person asking for something in Perch from another app.
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .link, context: context()), .showAndActivate)
        XCTAssertEqual(ActivationPolicy.mainWindow(for: .link, context: context(byUpdater: true, since: 2)), .showAndActivate)
    }

    func testTheRelaunchArgumentIsRecognised() {
        XCTAssertTrue(ActivationContext.launchedByUpdater(arguments: ["/Applications/Perch.app/Contents/MacOS/Perch", ActivationPolicy.updaterRelaunchArgument]))
        XCTAssertFalse(ActivationContext.launchedByUpdater(arguments: ["/Applications/Perch.app/Contents/MacOS/Perch"]))
    }

    // MARK: The notch

    func testTheNotchIsOrderedFrontOnlyWhenItIsntShowing() {
        XCTAssertEqual(ActivationPolicy.notchPanel(putAway: false, isShowing: true), .leave, "every app switch used to order it front")
        XCTAssertEqual(ActivationPolicy.notchPanel(putAway: false, isShowing: false), .orderFront)
        XCTAssertEqual(ActivationPolicy.notchPanel(putAway: true, isShowing: true), .orderOut)
        XCTAssertEqual(ActivationPolicy.notchPanel(putAway: true, isShowing: false), .leave)
    }

    // MARK: The relaunch after an update

    func testTheRelaunchWaitsForThisCopyToQuitAndOpensQuietly() {
        let background = UpdateRelaunch.script(inBackground: true)
        XCTAssertTrue(background.contains("kill -0 \"$PERCH_PID\""), background)
        XCTAssertTrue(background.contains("/usr/bin/open -g \"$PERCH_APP\" --args \(ActivationPolicy.updaterRelaunchArgument)"), background)
        let asked = UpdateRelaunch.script(inBackground: false)
        XCTAssertTrue(asked.contains("kill -0 \"$PERCH_PID\""), asked)
        XCTAssertTrue(asked.hasSuffix("/usr/bin/open \"$PERCH_APP\""), "asked for in Settings, it comes back in front: \(asked)")
    }

    /// Runs the script for real, with a stand-in for `open` and for the copy that is quitting.
    func testTheRelaunchOpensOnlyOnceTheOldCopyHasGone() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("perch-relaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = folder.appendingPathComponent("opened.txt")
        let opener = folder.appendingPathComponent("open")
        try "#!/bin/sh\necho \"$@\" > \"\(record.path)\"\n".write(to: opener, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)

        // The copy that is quitting: it goes after 0.6 s.
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/sleep")
        old.arguments = ["0.6"]
        try old.run()
        let started = Date()

        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", UpdateRelaunch.script(inBackground: true, opener: opener.path)]
        relaunch.environment = ["PERCH_APP": "/Applications/Perch.app", "PERCH_PID": String(old.processIdentifier)]
        try relaunch.run()
        relaunch.waitUntilExit()

        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.5, "it waited for the old copy")
        let opened = try String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(opened, "-g /Applications/Perch.app --args \(ActivationPolicy.updaterRelaunchArgument)")
    }
}
