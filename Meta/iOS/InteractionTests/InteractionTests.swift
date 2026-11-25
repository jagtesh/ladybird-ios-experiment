import XCTest

final class InteractionTests: XCTestCase {
    struct Snapshot: Decodable {
        var initialized, checked, clicked, iframeClicked, submitted: Bool?
        var width: CGFloat?
        var checkbox, button, input, iframe: [CGFloat]?
        var title, url, color: String?
    }

    func testInteraction() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "org.ladybird.Ladybird")
        app.launchEnvironment["LADYBIRD_INTERACTION_TEST"] = "1"
        app.launch()
        let probe = app.descendants(matching: .any)["InteractionProbe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 8), "Browser content failed to appear")
        func wait(_ description: String, _ predicate: (Snapshot) -> Bool) throws -> Snapshot {
            let deadline = Date().addingTimeInterval(6)
            var last = ""
            repeat {
                last = probe.value as? String ?? ""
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
        func tap(_ point: [CGFloat]?, _ state: Snapshot) throws {
            let xy = try XCTUnwrap(point)
            let width = try XCTUnwrap(state.width)
            XCTAssertEqual(xy.count, 2)
            XCTAssertGreaterThan(width, 0)
            let scale = probe.frame.width / width
            let offset = CGVector(dx: xy[0] * scale, dy: xy[1] * scale)
            probe.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        }
        var state = try wait("Packaged module did not initialize before input") { $0.initialized == true }
        XCTAssertEqual(state.checked, false)
        XCTAssertEqual(state.color, "rgb(238, 238, 238)")
        try tap(state.checkbox, state)
        state = try wait("Checkbox default action failed") { $0.checked == true }
        XCTAssertEqual(state.color, "rgb(88, 214, 141)", "Checked state did not activate the CSS highlight")
        try tap(state.button, state)
        state = try wait("Click handler did not repaint") { $0.clicked == true }
        try tap(state.iframe, state)
        state = try wait("Iframe button did not activate") { $0.iframeClicked == true }
        try tap(state.input, state)
        app.typeText("bird\n")
        _ = try wait("Keyboard Return did not submit typed text") { $0.submitted == true }
        let url = try XCTUnwrap(ProcessInfo.processInfo.environment["LADYBIRD_REDIRECT_URL"])
        let address = app.textFields.firstMatch
        address.tap()
        address.buttons.firstMatch.tap()
        address.typeText(url + "\n")
        _ = try wait("Local HTTP redirect failed to load its destination") {
            $0.url == url.replacingOccurrences(of: "/start", with: "/end") && $0.title == "Ladybird redirect arrived"
        }
    }
}
