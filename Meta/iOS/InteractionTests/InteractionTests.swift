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

    func testTouchActivatedMenu() throws {
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>closed</title>
        <button id="apps" style="position:fixed;inset:0;width:100%;height:100%">Apps</button>
        <div id="panel" hidden>Products</div>
        <script>
        let events = [];
        for (const type of ['touchstart', 'touchend', 'click']) {
            apps.addEventListener(type, e => {
                if (e.isTrusted) events.push(type);
                if (type === 'click' && navigator.maxTouchPoints > 0 &&
                    events.join(',') === 'touchstart,touchend,click') {
                    panel.hidden = false;
                    document.title = 'Products open';
                }
            });
        }
        </script>
        """
        app.launchEnvironment["LADYBIRD_INTERACTION_START_URL"] = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
        app.launch()
        _ = try wait("Menu fixture did not load") { $0.title == "closed" }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        _ = try wait("Trusted touch sequence did not open the products panel") { $0.title == "Products open" }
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

    func testNightModeAndHome() throws {
        let html = """
        <style>@media (prefers-color-scheme:dark){body{background:#222;color:#fff}}</style>
        <p>Theme probe</p>
        <script>
        const theme = matchMedia('(prefers-color-scheme:dark)');
        function update() { document.title = theme.matches ? 'Dark' : 'Light'; }
        theme.addListener(update); update();
        </script>
        """
        app.launchEnvironment["LADYBIRD_INTERACTION_START_URL"] = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
        app.launch()
        let initial = try wait("Theme probe failed to load") { $0.title == "Dark" || $0.title == "Light" }
        func press(_ label: String) {
            let button = app.buttons[label]
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: button.frame.midX - app.frame.minX,
                dy: button.frame.maxY - 10 - app.frame.minY)).tap()
        }
        press("Night mode")
        _ = try wait("Website color scheme did not change") { $0.title == (initial.title == "Light" ? "Dark" : "Light") }
        press("Night mode")
        _ = try wait("Website color scheme did not revert") { $0.title == initial.title }
        press("Home")
        _ = try wait("Home did not open the start page") { $0.url == "about:newtab" }
    }

    func testDarkMenuAndNewTabRotation() throws {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchEnvironment["LADYBIRD_INTERACTION_START_URL"] = "about:newtab"
        app.launch()
        _ = try wait("New Tab did not load") { $0.title == "New tab" }

        func press(_ button: XCUIElement) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: button.frame.midX - app.frame.minX,
                dy: button.frame.maxY - 10 - app.frame.minY)).tap()
        }

        func readPixel(_ image: CGImage, x: CGFloat, y: CGFloat) throws -> [UInt8] {
            let sample = try XCTUnwrap(image.cropping(to: CGRect(x: Int(x * CGFloat(image.width)),
                y: Int(y * CGFloat(image.height)), width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            let drew = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            XCTAssertTrue(drew)
            return Array(rgba.prefix(3))
        }

        let night = app.buttons["Night mode"]
        let initiallyDark = night.value as? String == "On"
        if initiallyDark { press(night) }
        defer { if !initiallyDark { press(night) } }

        func sampleMenu() throws -> [UInt8] {
            press(app.buttons["Ladybird menu"])
            let item = app.buttons["Open Start Page"]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            let shot = try XCTUnwrap(app.screenshot().image.cgImage)
            let color = try readPixel(shot, x: (item.frame.minX - app.frame.minX - 5) / app.frame.width,
                y: (item.frame.midY - app.frame.minY) / app.frame.height)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
            return color
        }

        XCTAssertTrue(try sampleMenu().allSatisfy { $0 > 220 }, "Light mode menu should have a light panel")
        press(night)
        XCTAssertTrue(try sampleMenu().allSatisfy { $0 < 90 }, "Dark mode menu should have a dark panel")

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            let oldWidth = try XCTUnwrap(try wait("New Tab viewport unavailable") { $0.width != nil }.width)
            XCUIDevice.shared.orientation = orientation
            let shot = try XCTUnwrap(app.screenshot().image.cgImage)
            for (x, y) in [(0.03, 0.79), (0.96, 0.79), (0.5, 0.96)] {
                let color = try readPixel(shot, x: x, y: y)
                XCTAssertTrue(color.allSatisfy { $0 < 90 }, "Unexpected light pixels at the New Tab edge: \(color)")
            }
            _ = try wait("New Tab did not reflow after rotation") {
                guard let width = $0.width else { return false }
                return $0.title == "New tab" && abs(width - oldWidth) > 100
            }
        }
    }

    func testAnimatedPageDoesNotSurviveHome() throws {
        let html = """
        <!doctype html>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Animated page</title>
        <style>
        html, body { margin: 0; height: 100%; background: #ff00ff; }
        button { position: fixed; inset: 0 auto auto 0; width: 30vw; height: 24vh; }
        iframe { position: fixed; top: 15%; right: 7%; width: 42%; height: 34%; border: 0; }
        </style>
        <button>Toggle panel</button>
        <script>
        let taps = 0;
        document.querySelector('button').onclick = () => {
            const panel = document.querySelector('iframe');
            panel.hidden = !panel.hidden;
            document.title = 'Animated page ' + (++taps);
        };
        </script>
        <iframe srcdoc="<style>body{background:#222}@keyframes spin{to{transform:rotate(360deg)}}div{width:50px;height:50px;border:6px solid lime;border-right-color:transparent;border-radius:50%;animation:spin 0.2s linear infinite}</style><div></div>"></iframe>
        """
        app.launchEnvironment["LADYBIRD_INTERACTION_START_URL"] = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
        app.launch()

        func showsMagenta() throws -> Bool {
            let image = try XCTUnwrap(app.screenshot().image.cgImage)
            let center = try XCTUnwrap(image.cropping(to: CGRect(x: image.width / 2, y: image.height * 3 / 4, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            let drew = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            XCTAssertTrue(drew, "Could not sample the screenshot")
            return rgba[0] > 240 && rgba[1] < 20 && rgba[2] > 240
        }

        func waitForPixels(magenta: Bool) throws {
            let deadline = Date().addingTimeInterval(4)
            repeat {
                if try showsMagenta() == magenta { return }
                Thread.sleep(forTimeInterval: 0.1)
            } while Date() < deadline
            XCTAssertEqual(try showsMagenta(), magenta,
                magenta ? "The test page was never visibly presented" : "Navigation completed but the previous page pixels stayed onscreen")
        }

        func press(_ label: String) {
            let button = app.buttons[label]
            XCTAssertTrue(button.exists)
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: button.frame.midX - app.frame.minX,
                dy: button.frame.maxY - 10 - app.frame.minY)).tap()
        }

        for cycle in 0..<5 {
            let page = try wait("Animated page did not load in cycle \(cycle)") { $0.title?.hasPrefix("Animated page") == true }
            let previousTaps = Int(page.title?.split(separator: " ").last ?? "") ?? 0
            try waitForPixels(magenta: true)
            let toggle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.055, dy: 0.14))
            toggle.tap()
            toggle.tap()
            _ = try wait("Panel taps did not reach the animated page") { $0.title == "Animated page \(previousTaps + 2)" }
            press("Home")
            _ = try wait("Home did not load in cycle \(cycle)") { $0.url == "about:newtab" && $0.title == "New tab" }
            try waitForPixels(magenta: false)
            if cycle < 4 { press("Back") }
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
