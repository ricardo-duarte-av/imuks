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
        let app = XCUIApplication()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", contentSize]
        app.launch()
        XCTAssertTrue(app.staticTexts["Chats"].firstMatch.waitForExistence(timeout: 30))
        // Only once the app is running: set before launching, it was silently ignored.
        XCUIDevice.shared.appearance = appearance
        let switched = expectation(
            for: NSPredicate { _, _ in MainActor.assumeIsolated { Self.screenIsDark() } == (appearance == .dark) },
            evaluatedWith: nil
        )
        wait(for: [switched], timeout: 15)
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
