import XCTest

/// The screens as a person meets them, against made-up answers. Each also goes through Apple's accessibility audit:
/// contrast, touch targets, VoiceOver labels, text that is cut off or doesn't grow.
@MainActor
final class ScreenTests: XCTestCase {
    private var hub: StubHub!
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = true
        hub = try StubHub()
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        call["created_at"] = now - 200
        call["server_time"] = now
        var around = try StubHub.example("SizeUp")
        around["server_time"] = now
        hub.answer("/incidents/1042", call)
        hub.answer("/incidents/1042/size-up", around)
        try board([call])
    }

    private func board(_ calls: [StubHub.JSON], alarms: [StubHub.JSON] = []) throws {
        hub.answer("/snapshot", ["incidents": calls, "units": [], "alarms": alarms, "server_time": Date.now.timeIntervalSince1970,
                                 "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"])
    }

    private func open(_ call: String? = nil, textSize: String? = nil) {
        app.launchEnvironment["SIZEUP_HUB"] = hub.address
        app.launchEnvironment["SIZEUP_CALL"] = call
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
    }

    private func text(_ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func reach(_ part: String) -> Bool {
        for _ in 0..<12 where !(text(part).exists && text(part).isHittable) { app.swipeUp(velocity: .slow) }
        return text(part).exists
    }

    /// Everything but the map, whose street names and attribution button are not ours to draw.
    private func audit() throws {
        try app.performAccessibilityAudit { issue in
            guard let element = issue.element else { return false }
            let map = self.app.descendants(matching: .any)["Map of the call"].firstMatch
            return map.exists && map.frame.intersects(element.frame) && !element.label.contains("Hydrant")
        }
    }

    func testAnOpenCallOpensFromTheList() throws {
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        try audit()
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
    }

    func testASizeUpFromTopToBottom() throws {
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        try audit()
        XCTAssert(reach("Hydrant EX-1. 1,250 gpm"))
        XCTAssert(reach("OUT OF SERVICE"))
        try audit()
        XCTAssert(reach("Two family"))
        XCTAssert(reach("Knox box at the side door"))
        XCTAssert(reach("2 in all"))
        try audit()
    }

    func testVeryLargeTextIsNotCutOff() throws {
        open("1042", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        try audit()
        XCTAssert(reach("Hydrant EX-1"))
        try audit()
    }

    func testALostHubKeepsTheCallAndSaysSo() throws {
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        hub.goDown()
        XCTAssert(text("Last update").waitForExistence(timeout: 30))
        XCTAssert(text("100 Example Ave").exists)
        try audit()
    }

    func testNoOpenCalls() throws {
        try board([])
        open()
        XCTAssert(text("No open calls").waitForExistence(timeout: 10))
        try audit()
    }
}
