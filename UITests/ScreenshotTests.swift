import XCTest

/// Takes the screenshots CI uploads: the only way the app's look gets reviewed without a device.
@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws { XCUIDevice.shared.appearance = .light }

    func testLight() { capture("light") }

    func testDark() { capture("dark", appearance: .dark) }

    func testLargeText() { capture("large-text", contentSize: "UICTContentSizeCategoryAccessibilityL") }

    private func capture(
        _ name: String,
        appearance: XCUIDevice.Appearance = .light,
        contentSize: String = "UICTContentSizeCategoryL"
    ) {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", contentSize]
        app.launch()

        XCTAssertTrue(app.staticTexts["Chats"].firstMatch.waitForExistence(timeout: 30))
        screenshot("\(name)-chats")
        app.swipeUp()
        screenshot("\(name)-chats-scrolled")
        app.swipeDown()
        app.tabBars.buttons["Spaces"].tap()
        XCTAssertTrue(app.staticTexts["No spaces yet"].waitForExistence(timeout: 10))
        screenshot("\(name)-spaces")
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
