//
//  PreviewTests.swift
//  Auth for Tesla UI Tests
//
//  The App Preview take (DRSFramer#140), from DRSFramer's
//  templates/preview-harness. `drsframer preview record` runs
//  `testPreview` while `simctl io recordVideo` records the simulator.
//
//  Unlike the template, this test plays the beats with real taps through
//  the app's own controls, at a person's pace. The app's director
//  (`AuthPreviewScenes`) opens each beat (`go-<beat>`) and waits for this
//  test to finish it (`done-<beat>`), so its slates and marks frame the
//  footage. Each beat: the screen at rest while the title is read, one
//  action, then its result at rest.
//
//  capture.sh passes, through xcodebuild's TEST_RUNNER_ prefix:
//    PREVIEW_SCENARIO, PREVIEW_TIMELINE_FILE, PREVIEW_LAUNCH_ARGS,
//    PREVIEW_TIMEOUT, PREVIEW_CAPTURE_SPEED (see the template).
//

import XCTest

nonisolated final class PreviewTests: XCTestCase {
    /// English UI and metric units (en_IE) regardless of the Mac's locale.
    private static let localeArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_IE"]

    /// The still while a title is read, and the rest on a result.
    private static let still: TimeInterval = 1.4
    private static let rest: TimeInterval = 2.2

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPreview() throws {
        let env = ProcessInfo.processInfo.environment
        guard let scenario = env["PREVIEW_SCENARIO"], let timeline = env["PREVIEW_TIMELINE_FILE"] else {
            throw XCTSkip("Run by `drsframer preview record`")
        }
        let beats = URL(filePath: timeline + ".beats")
        try? FileManager.default.removeItem(at: beats)
        let extra = env["PREVIEW_LAUNCH_ARGS"].map { $0.split(separator: "\t").map(String.init) } ?? []
        let app = XCUIApplication()
        app.launchArguments = Self.localeArguments + ["enable-testing", "preview-\(scenario)"] + extra
        app.launchEnvironment["PREVIEW_TIMELINE_FILE"] = timeline
        app.launchEnvironment["PREVIEW_CAPTURE_SPEED"] = env["PREVIEW_CAPTURE_SPEED"] ?? "1"
        app.launch()

        try playBeats(app, in: beats)

        let timeout = Double(env["PREVIEW_TIMEOUT"] ?? "") ?? 120
        let deadline = Date.now.addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: timeline) {
            guard Date.now < deadline else {
                XCTFail("The preview director did not finish within \(Int(timeout)) s")
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    // MARK: - Beats

    /// The take's beats, in the director's order (`AuthPreviewScenes.beats`).
    @MainActor
    private func playBeats(_ app: XCUIApplication, in beats: URL) throws {
        // Owners API home: copy the access token (the card's checkmark).
        try beat("home", in: beats) {
            Self.pause(Self.still)
            app.staticTexts["Access Token"].firstMatch.tap()
            Self.pause(Self.rest)
        }

        // Tools → JWT Inspector: paste the token just copied; it decodes.
        try beat("jwt", in: beats) {
            select("Tools", in: app)
            open("JWT Inspector", in: app)
            Self.pause(Self.still)
            app.buttons["Paste"].firstMatch.tap()
            Self.pause(Self.rest)
        }

        // Test Your Token: run the read-only calls.
        try beat("test", in: beats) {
            back(in: app)
            open("Test Your Token", in: app)
            Self.pause(Self.still)
            app.buttons["runTestsButton"].firstMatch.tap()
            Self.pause(1.4 + Self.rest)
        }

        // Snippet Exporter: cURL, then Python.
        try beat("snippet", in: beats) {
            back(in: app)
            open("Snippet Exporter", in: app)
            Self.pause(Self.still)
            app.buttons["Python"].firstMatch.tap()
            Self.pause(Self.rest)
        }

        // Fleet API: the region is detected; show the token's details.
        try beat("fleet", in: beats) {
            back(in: app)
            select("Fleet API", in: app)
            Self.pause(Self.still)
            let toggle = app.switches["Show token details"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            // The element spans the row; the switch sits at its trailing edge.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -26, dy: 0))
                .tap()
            Self.pause(Self.rest)
        }

        // Back where it began, for the loop.
        try beat("home-end", in: beats) {
            select("Owners API", in: app)
            Self.pause(Self.still + 1)
        }
    }

    /// Waits for the director to open `id`, plays it, then hands it back.
    @MainActor
    private func beat(_ id: String, in beats: URL, _ play: () -> Void) throws {
        let opened = beats.appending(path: "go-\(id)").path(percentEncoded: false)
        let deadline = Date.now.addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: opened) {
            guard Date.now < deadline else {
                XCTFail("The director never opened \(id)")
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        play()
        try Data(id.utf8).write(to: beats.appending(path: "done-\(id)"), options: .atomic)
    }

    private static func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Taps the tab itself, never a same-named segment.
    @MainActor
    private func select(_ tab: String, in app: XCUIApplication) {
        let inTabBar = app.tabBars.buttons[tab].firstMatch
        let button = inTabBar.exists
            ? inTabBar
            : app.buttons.matching(NSPredicate(format: "label == %@", tab)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "\(tab) tab missing")
        button.tap()
    }

    @MainActor
    private func open(_ tool: String, in app: XCUIApplication) {
        let link = app.descendants(matching: .any)[tool].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), "\(tool) missing")
        link.tap()
        _ = app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 3)
    }

    @MainActor
    private func back(in app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "No back button")
        back.tap()
        _ = app.descendants(matching: .any)["JWT Inspector"].firstMatch.waitForExistence(timeout: 3)
    }
}
