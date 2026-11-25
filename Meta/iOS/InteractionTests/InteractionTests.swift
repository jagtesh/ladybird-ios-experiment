import XCTest

final class InteractionTests: XCTestCase {
    struct Snapshot: Decodable {
        var initialized, checked, clicked, iframeClicked, submitted, inputFocused: Bool?
        var width: CGFloat?
        var checkbox, button, input, iframe, viewport: [CGFloat]?
        var title, url, color: String?
    }

    private var app: XCUIApplication!
    private var probe: XCUIElement!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "org.ladybird.Ladybird")
        app.launchEnvironment["LADYBIRD_INTERACTION_TEST"] = "1"
        probe = app.descendants(matching: .any)["InteractionProbe"]
    }

    private func openFixture() throws -> Snapshot {
        app.launch()
        XCTAssertTrue(probe.waitForExistence(timeout: 20), "Browser content failed to appear")
        return try wait("Packaged module did not initialize before input", timeout: 45) { $0.initialized == true }
    }

    private func wait(_ description: String, timeout: TimeInterval = 12, _ predicate: (Snapshot) -> Bool) throws -> Snapshot {
        let deadline = Date().addingTimeInterval(timeout)
        var last = ""
        repeat {
            last = probe.label
            if let state = try? JSONDecoder().decode(Snapshot.self, from: Data(last.utf8)), predicate(state) {
                return state
            }
            Thread.sleep(forTimeInterval: 0.12)
        } while Date() < deadline
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        throw NSError(domain: "Ladybird.Interaction", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "\(description). Last DOM snapshot: \(last)"])
    }

    private func tap(_ point: [CGFloat]?, _ state: Snapshot) throws {
        let xy = try XCTUnwrap(point)
        let width = try XCTUnwrap(state.width)
        XCTAssertEqual(xy.count, 2)
        XCTAssertGreaterThan(width, 0)
        let viewport = try XCTUnwrap(state.viewport)
        XCTAssertEqual(viewport.count, 3)
        let scale = viewport[2] / width
        let offset = CGVector(dx: viewport[0] - app.frame.minX + xy[0] * scale,
                              dy: viewport[1] - app.frame.minY + xy[1] * scale)
        let target = app.coordinate(withNormalizedOffset: .zero).withOffset(offset)
        print("Tap DOM point \(xy), viewport \(viewport), screen point \(target.screenPoint)")
        target.tap()
    }

    func testTouchControls() throws {
        var state = try openFixture()
        XCTAssertEqual(state.checked, false)
        XCTAssertEqual(state.color, "rgb(238, 238, 238)")
        try tap(state.checkbox, state)
        state = try wait("Checkbox default action failed") { $0.checked == true }
        XCTAssertEqual(state.color, "rgb(88, 214, 141)", "Checked state did not activate the CSS highlight")
        try tap(state.button, state)
        state = try wait("Click handler did not repaint") { $0.clicked == true }
        try tap(state.iframe, state)
        _ = try wait("Iframe button did not activate") { $0.iframeClicked == true }
    }

    func testLadybirdToolbar() throws {
        let state = try openFixture()
        let viewport = try XCTUnwrap(state.viewport)
        XCTAssertEqual(viewport.count, 3)
        let unzoomedWidth = viewport[2]
        let address = app.textFields["Address"]
        let menu = app.buttons["Ladybird menu"]
        XCTAssertTrue(address.exists)
        XCTAssertTrue(menu.exists)
        XCTAssertGreaterThanOrEqual(menu.frame.minX, address.frame.maxX)
        XCTAssertLessThanOrEqual(menu.frame.maxY, viewport[1])

        // iOS 12 XCTest extends accessibility frames to the top of the window.
        // Both horizontal edges and the bottom edge remain accurate.
        func tapButton(_ button: XCUIElement) {
            let target = CGVector(dx: button.frame.midX - app.frame.minX,
                                  dy: button.frame.maxY - 10 - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(target).tap()
        }

        func choose(_ title: String) {
            tapButton(menu)
            let action = app.buttons[title]
            XCTAssertTrue(action.waitForExistence(timeout: 5), "Missing Ladybird menu action: \(title)")
            if title == "Actual Size" {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "Ladybird toolbar and menu"
                shot.lifetime = .keepAlways
                add(shot)
            }
            tapButton(action)
        }

        choose("Actual Size")
        _ = try wait("Actual Size did not restore the viewport") {
            guard let width = $0.width else { return false }
            return abs(width - unzoomedWidth) <= 1
        }
        choose("Zoom In")
        _ = try wait("Zoom In did not change the page layout") {
            guard let width = $0.width else { return false }
            return width < unzoomedWidth - 1
        }
        choose("Zoom Out")
        _ = try wait("Zoom Out did not restore the page layout") {
            guard let width = $0.width else { return false }
            return abs(width - unzoomedWidth) <= 1
        }
        choose("Open Start Page")
        _ = try wait("Start page did not load") { $0.url == "about:newtab" && $0.title == "New tab" }
        // Xcode 14's iOS 12 driver omits values of unfocused text fields.
        // The DOM assertion above verifies navigation on every supported runtime.
        if #available(iOS 13.0, *) {
            XCTAssertEqual(address.value as? String, "about:newtab")
        }
    }

    func testKeyboardSubmission() throws {
        let state = try openFixture()
        try tap(state.input, state)
        _ = try wait("Tapped input did not receive DOM focus") { $0.inputFocused == true }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "UIKit keyboard did not appear")
        probe.typeText("bird\n")
        _ = try wait("Keyboard Return did not submit typed text") { $0.submitted == true }
    }

    func testRedirect() throws {
        let url = try XCTUnwrap(ProcessInfo.processInfo.environment["LADYBIRD_REDIRECT_URL"])
        app.launchEnvironment["LADYBIRD_INTERACTION_START_URL"] = url
        app.launch()
        XCTAssertTrue(probe.waitForExistence(timeout: 20))
        _ = try wait("Local HTTP redirect failed to load its destination", timeout: 45) {
            $0.url == url.replacingOccurrences(of: "/start", with: "/end") && $0.title == "Ladybird redirect arrived"
        }
    }
}
