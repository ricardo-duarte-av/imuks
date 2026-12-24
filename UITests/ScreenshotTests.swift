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
        assertReadable(message("I'll bring the good spade", in: app), in: app)
        assertReadable(message("Saturday at 10", in: app), in: app)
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

    func testWritingLight() { writeAndAnswer("write-light", arguments: ["--demo"]) }

    func testWritingDark() { writeAndAnswer("write-dark", arguments: ["--demo", "--dark"]) }

    private func writeAndAnswer(_ name: String, arguments: [String]) {
        let app = openGarden(arguments)
        let field = app.descendants(matching: .any)["composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let last = message("Saturday at 10", in: app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        // The conversation goes up with the keyboard, down to its last message.
        XCTAssertLessThan(last.frame.maxY, field.frame.minY)
        screenshot("\(name)-keyboard")
        assertReadable(last, in: app)
        field.typeText("I'll bring the cake")
        app.buttons["send"].tap()
        XCTAssertTrue(message("I'll bring the cake", in: app).waitForExistence(timeout: 5))
        XCTAssertLessThan(message("I'll bring the cake", in: app).frame.maxY, field.frame.minY)

        last.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.5)
        screenshot("\(name)-menu")
        app.buttons["Reply"].tap()
        XCTAssertTrue(app.buttons["cancel-mode"].waitForExistence(timeout: 5))
        field.typeText("Gloves packed, the thick ones, since the last pair didn't survive the brambles")
        Thread.sleep(forTimeInterval: 0.5)
        screenshot("\(name)-reply")
        app.buttons["send"].tap()
        XCTAssertTrue(app.buttons["cancel-mode"].waitForNonExistence(timeout: 5))

        field.typeText("Please refuse this")
        app.buttons["send"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        screenshot("\(name)-sent")
        let unsent = NSPredicate(format: "label CONTAINS 'Not sent'")
        XCTAssertTrue(app.descendants(matching: .any).matching(unsent).firstMatch.waitForExistence(timeout: 5))
    }

    /// Text is there for a test even when something covers it: this looks at the picture. Dark letters on a light
    /// bubble, or the other way round, make for a large difference in brightness.
    private func assertReadable(_ element: XCUIElement, in app: XCUIApplication, line: UInt = #line) {
        guard let image = element.screenshot().image.cgImage else { return XCTFail("No picture", line: line) }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context != nil
        }
        XCTAssertTrue(isDrawn, line: line)
        XCTAssertGreaterThan(Int(pixels.max() ?? 0) - Int(pixels.min() ?? 0), 150, "Can't be read", line: line)
    }

    func testReactingEditingAndSwipingToReply() {
        let app = openGarden()
        let mine = message("Count me in for lunch", in: app)
        mine.press(forDuration: 1)
        app.buttons["Edit"].tap()
        let field = app.descendants(matching: .any)["composer"].firstMatch
        XCTAssertTrue(app.buttons["cancel-mode"].waitForExistence(timeout: 5))
        field.typeText(", and dessert")
        screenshot("edit")
        app.buttons["send"].tap()
        XCTAssertTrue(message("Count me in for lunch too, and dessert", in: app).waitForExistence(timeout: 5))

        let last = message("Saturday at 10", in: app)
        last.press(forDuration: 1)
        app.buttons["More reactions…"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        screenshot("reactions")
        app.buttons["grinning face"].firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '😀'")).firstMatch.waitForExistence(timeout: 5))

        last.swipeLeft()
        XCTAssertTrue(app.buttons["cancel-mode"].waitForExistence(timeout: 5))
        screenshot("swiped")
    }

    func testSendingAPhoto() {
        let app = openGarden()
        app.descendants(matching: .any)["add-photos"].firstMatch.tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        // What's under a finger there belongs to the system: it doesn't call itself tappable.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        screenshot("photo-picker")
        app.buttons["Add"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove photo"].waitForExistence(timeout: 20))
        screenshot("photo-attached")
        app.buttons["send"].tap()
        XCTAssertTrue(app.buttons["Remove photo"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        screenshot("photo-sent")
    }

    func testARoomForReadingOnly() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let garden = room("Community Garden", in: app)
        XCTAssertTrue(garden.waitForExistence(timeout: 30))
        app.swipeUp()
        room("Local Radio", in: app).tap()
        XCTAssertTrue(app.staticTexts["You can't write in this room"].waitForExistence(timeout: 10))
        screenshot("read-only")
    }

    private func openGarden(_ arguments: [String] = ["--demo"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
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
