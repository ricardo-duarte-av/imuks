import XCTest

/// Takes the screenshots CI uploads: the only way the app's look gets reviewed without a device.
@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testLight() { capture("light") }

    func testDark() { capture("dark", dark: true) }

    func testLargeText() { capture("large-text", contentSize: "UICTContentSizeCategoryAccessibilityL") }

    private func capture(
        _ name: String,
        dark: Bool = false,
        contentSize: String = "UICTContentSizeCategoryL"
    ) {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-UIPreferredContentSizeCategoryName", contentSize] + (dark ? ["--dark"] : [])
        app.launch()
        XCTAssertTrue(room("Community Garden", in: app).waitForExistence(timeout: 30))
        XCTAssertEqual(Self.screenIsDark(), dark)
        screenshot("\(name)-chats")
        app.swipeUp()
        screenshot("\(name)-chats-scrolled")
        app.swipeDown()
        room("Community Garden", in: app).tap()
        XCTAssertTrue(message("Count me in for lunch", in: app).waitForExistence(timeout: 10))
        // A line of text, its sender and its time: taller would be a gap.
        let spade = message("I'll bring the good spade", in: app).frame
        let next = message("Priya", in: app, after: spade).frame
        XCTAssertLessThan(next.minY - spade.maxY, spade.height * 4)
        screenshot("\(name)-room")
        app.swipeDown()
        screenshot("\(name)-room-scrolled")
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Spaces"].tap()
        let space = room("Neighbourhood", in: app)
        XCTAssertTrue(space.waitForExistence(timeout: 10))
        screenshot("\(name)-spaces")
        space.tap()
        XCTAssertTrue(room("Book Club", in: app).waitForExistence(timeout: 10))
        screenshot("\(name)-space")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["account"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Sign out"].waitForExistence(timeout: 10))
        screenshot("\(name)-account")
    }

    func testLoggingIn() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo-login"]
        app.launch()
        let server = app.textFields["server"]
        XCTAssertTrue(server.waitForExistence(timeout: 30))
        screenshot("login")
        server.tap()
        server.typeText("gomuks.example.org\n")
        app.textFields["username"].typeText("robin\n")
        app.secureTextFields["password"].typeText("wrong\n")
        XCTAssertTrue(app.staticTexts["Wrong username or password."].waitForExistence(timeout: 10))
        screenshot("login-rejected")
        // A secure field starts over when it's edited again.
        app.secureTextFields["password"].tap()
        app.secureTextFields["password"].typeText("demo\n")
        XCTAssertTrue(room("Community Garden", in: app).waitForExistence(timeout: 10))
    }

    /// A page of history takes a second to come: what's on screen by then has to stay where it is.
    func testHistoryLoadsWithoutMovingWhatIsRead() throws {
        let app = openGarden()
        let latest = app.buttons["latest"]
        XCTAssertFalse(latest.exists)
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        let rows = app.tables.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'e:'"))
        let middle = app.frame.midY
        let row = try XCTUnwrap(rows.allElementsBoundByIndex.first { $0.frame.minY < middle && $0.frame.maxY > middle - 80 })
        let (id, before) = (row.identifier, row.frame)
        screenshot("history-before")
        Thread.sleep(forTimeInterval: 2.5)
        let after = app.tables.descendants(matching: .any)[id].firstMatch.frame
        screenshot("history-after")
        XCTAssertEqual(before.minY, after.minY, accuracy: 1)
        // All the way up, through every page, to the first message there is.
        let first = message("Morning!", in: app)
        for _ in 0..<12 { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        latest.tap()
        XCTAssertTrue(message("Saturday at 10", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(latest.waitForNonExistence(timeout: 5))
    }

    func testJumpingToWhatIsNewAndLookingAtAPicture() {
        let app = openGarden()
        let new = app.buttons["new-messages"]
        if new.waitForExistence(timeout: 2) { new.tap() }
        XCTAssertTrue(app.staticTexts["New messages"].firstMatch.waitForExistence(timeout: 5))
        screenshot("new-messages")
        let picture = app.buttons["Photo, beds.jpg"].firstMatch
        for _ in 0..<4 where !picture.isHittable { app.swipeDown() }
        picture.tap()
        XCTAssertTrue(app.buttons["share"].firstMatch.waitForExistence(timeout: 10))
        screenshot("picture")
    }

    private func openGarden() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let garden = room("Community Garden", in: app)
        XCTAssertTrue(garden.waitForExistence(timeout: 30))
        garden.tap()
        XCTAssertTrue(message("Saturday at 10", in: app).waitForExistence(timeout: 10))
        return app
    }

    private func message(_ start: String, in app: XCUIApplication, after frame: CGRect) -> XCUIElement {
        let all = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start))
        return all.allElementsBoundByIndex.first { $0.frame.minY > frame.maxY } ?? all.firstMatch
    }

    private func message(_ start: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// A row reads as one element, its name first.
    private func room(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Whether the screen's background is dark, from a pixel at its left edge, where no content goes.
    private static func screenIsDark() -> Bool {
        guard let image = XCUIScreen.main.screenshot().image.cgImage,
            let pixel = image.cropping(to: CGRect(x: 4, y: image.height / 2, width: 1, height: 1))
        else { return false }
        var gray: UInt8 = 0
        let context = CGContext(
            data: &gray, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        context?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return gray < 64
    }
}
