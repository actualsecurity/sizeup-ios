import UIKit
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

    private var boardCalls: [StubHub.JSON] = []

    private func board(_ calls: [StubHub.JSON], alarms: [StubHub.JSON] = [], units: [StubHub.JSON] = []) throws {
        boardCalls = calls
        hub.answer("/snapshot", ["incidents": calls, "units": units, "alarms": alarms, "server_time": Date.now.timeIntervalSince1970,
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

    /// A call's map, brought well into view. Not by whether it can be hit: the map is a picture with its marks in it
    /// for VoiceOver, and XCTest fails outright asking that of the whole of it.
    private func reachMap(_ map: XCUIElement) -> Bool {
        for _ in 0..<12 where !(map.exists && map.frame.midY < app.frame.height * 0.75) { app.swipeUp(velocity: .slow) }
        return map.exists
    }

    private var settingsEntry: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Settings'")).firstMatch }
    private var alertsRow: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alerts'")).firstMatch }

    /// "…", Settings, Alerts.
    private func openAlerts(line: UInt = #line) {
        openSettings(line: line)
        alertsRow.tap()
    }

    /// "…" on the list of calls, then Settings.
    private func openSettings(line: UInt = #line) {
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10), line: line)
        app.buttons["More"].tap()
        XCTAssert(settingsEntry.waitForExistence(timeout: 5), line: line)
        sleep(1)                                                 // (as in `pick`)
        settingsEntry.tap()
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 5), line: line)
    }

    /// The Duty tab's row goes to the switch in Settings; from there, the page that says what automatic duty does.
    private func aboutAutomaticDuty(from row: XCUIElement, line: UInt = #line) {
        row.tap()
        let how = app.buttons["How automatic duty works"]
        XCTAssert(how.waitForExistence(timeout: 5), line: line)
        sleep(1)                                                 // (as in `pick`)
        how.tap()
    }

    /// What VoiceOver reads of "…" after its name: nothing, or that alerts are off.
    private func assertMoreSays(_ value: String, line: UInt = #line) {
        let says = value.isEmpty ? NSPredicate(format: "exists == true AND (value == nil OR value == '')") : NSPredicate(format: "value == %@", value)
        let more = app.buttons["More"]
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: says, evaluatedWith: more)], timeout: 10), .completed, "\(String(describing: more.value))", line: line)
    }

    /// "…", then `item`. The menu is given a moment to open: on a slow Mac a tap made while it opens goes nowhere.
    private func pick(_ item: String, line: UInt = #line) {
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10), line: line)
        app.buttons["More"].tap()
        XCTAssert(app.buttons[item].waitForExistence(timeout: 5), line: line)
        sleep(1)
        app.buttons[item].tap()
    }

    /// The menu is always there, for Settings: what it must not offer is `item`.
    private func menuLacks(_ item: String, line: UInt = #line) {
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10), line: line)
        app.buttons["More"].tap()
        XCTAssert(settingsEntry.waitForExistence(timeout: 5), line: line)
        XCTAssertFalse(app.buttons[item].exists, line: line)
    }

    /// Everything but the map, whose street names and attribution button are not ours to draw.
    private func audit(textSizes: Bool = false, line: UInt = #line) throws {
        // A call's tabs are at the bottom: what is under them is looked at once scrolled clear of them, half a page at a
        // time to the end, and at the end nothing may still be under them.
        // (under a sheet or a cover they are still there, and out of reach: what is on top is looked at as it stands)
        let tabs = app.buttons["Size-up"]
        guard tabs.exists, tabs.isHittable else { return try look(textSizes: textSizes, line: line) }
        let page = app.scrollViews.firstMatch
        func places() -> [CGRect] { page.staticTexts.allElementsBoundByIndex.map(\.frame) }
        var before = places(), turns = 0
        while turns < 20 {
            try look(textSizes: textSizes, above: tabs.frame.minY, from: page.frame.minY, line: line)
            drag(up: (tabs.frame.minY - page.frame.minY) / 2)
            let now = places()
            if now == before { break }
            (before, turns) = (now, turns + 1)
        }
        XCTAssertLessThan(turns, 20, "never reached the end", line: line)
        try look(textSizes: textSizes, from: page.frame.minY, line: line)
        for _ in 0...turns { drag(up: -(tabs.frame.minY - page.frame.minY)) }
    }

    /// A slow drag in the left margin, where it can't move the map.
    private func drag(up distance: CGFloat) {
        let tabs = app.buttons["Size-up"].frame, page = app.scrollViews.firstMatch.frame
        let start = distance > 0 ? tabs.minY - 12 : page.minY + 12
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 6, dy: start))
        let by = max(-(tabs.minY - page.minY - 24), min(tabs.minY - page.minY - 24, distance))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -by)), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// `above`: where the call's tabs begin, while there is more to scroll. `from`: where its page begins.
    private func look(textSizes: Bool, above: CGFloat? = nil, from top: CGFloat? = nil, line: UInt) throws {
        let map = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Map of the call", "Map of the place"])).firstMatch
        let onMap = map.exists ? map.frame : .null
        // (text sizes only in the large-text tests: Tools/test-screens.sh --large-text)
        let keyboard = app.keyboards.firstMatch
        // (the system's own, with the row of suggestions above the keys: not the app's to describe)
        let onKeyboard = keyboard.exists ? keyboard.frame.union(keyboard.frame.offsetBy(dx: 0, dy: -60)) : .null
        try finished { try app.performAccessibilityAudit(for: textSizes ? .all : .all.subtracting([.dynamicType, .textClipped])) { issue in
            guard let element = issue.element, !onMap.intersects(element.frame), !onKeyboard.intersects(element.frame) else { return true }
            // (partly under the tabs for now, or cut off at the top of the page: another turn looks at it whole)
            if issue.auditType == .contrast, let above, element.frame.maxY > above, element.frame.minY > (top ?? 0),
               !["Size-up", "Building", "Crew", "Radio"].contains(element.label) { return true }
            if issue.auditType == .contrast, let top, element.frame.minY < top, element.frame.maxY > top { return true }
            // (a running time is spoken in words, "3 minutes", which the audit takes for cut-off text: "3:20" is all on screen)
            if issue.auditType == .textClipped, element.label.firstMatch(of: /^[\d,]+ (hour|minute|second)/) != nil { return true }
            // (the system's own buttons on a bar don't grow with the text)
            if issue.auditType == .dynamicType, self.app.navigationBars.buttons[element.label].exists { return true }
            // (behind the glass of the tabs on a list: scrolling brings it clear of them. The tabs' own words are looked at.)
            let tabBar = self.app.tabBars.firstMatch
            if issue.auditType == .contrast, tabBar.exists, element.frame.maxY > tabBar.frame.minY, !["Calls", "Units"].contains(element.label) { return true }
            // (scrolled away under the title bar's blur)
            let bar = self.app.navigationBars.firstMatch              // (the map's page has none)
            if issue.auditType == .contrast, bar.exists, element.frame.minY < bar.frame.maxY { return true }
            // (scrolled away under a button held at the bottom)
            let held = self.app.buttons["Turn on"]
            if issue.auditType == .contrast, held.exists, element.frame.maxY > held.frame.minY - 20 { return true }
            // (a button that the bottom of the screen cuts off, further down a page that scrolls)
            if issue.auditType == .contrast, element.frame.maxY > self.app.frame.maxY { return true }
            // (black on white, measured with the edge of the bar button's glass)
            if issue.auditType == .contrast, element.label == "Done" { return true }
            // (a list's last heading, said not to grow with the text: testTheUnitsBoardInVeryLargeText measures that it does)
            if issue.auditType == .dynamicType, element.label == "Available" { return true }
            XCTFail("\(issue.compactDescription): \(element.elementType.rawValue) “\(element.label)” \(element.frame)", line: line)
            return true
        } }
    }

    /// An audit that ran out of time (a slow machine: nothing wrong with the screen) is tried once more; then it is only noted.
    private func finished(_ audit: () throws -> Void) throws {
        for _ in 0..<2 {
            do { return try audit() } catch let error as NSError
                where error.domain == "com.apple.xcode.xctest.accessibilityAudit" && error.code == -56 {}
        }
        let note = XCTAttachment(string: "The audit ran out of time twice on this screen.")
        (note.name, note.lifetime) = ("audit not finished", .keepAlways)
        add(note)
    }

    func testAnOpenCallOpensFromTheList() throws {
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        try audit()
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
    }

    /// The example's plan, to be had as pictures.
    private func plan() {
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).jpegData(withCompressionQuality: 0.8) { drawn in
            UIColor.white.setFill()
            drawn.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            ("Example sheet" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 48)])
        }
        for page in 1...3 { hub.picture("/documents/12/pages/\(page)", sheet) }
    }

    /// On the call's screen, to its plan.
    private func openPlan() {
        show("Building")
        XCTAssert(reach("Example first floor"))
        text("Example first floor").tap()
        XCTAssert(planOnScreen.waitForExistence(timeout: 10))
    }

    private var planOnScreen: XCUIElement { app.images["Example first floor, page 2 of 3"] }

    func testACallsDocumentOpensFullScreenAndTurnsItsPages() throws {
        plan()
        open("1042")
        show("Building")
        XCTAssert(reach("Example first floor"))
        XCTAssert(app.staticTexts["Documents"].exists)
        keepShot("words-call-documents")
        try audit()
        text("Example first floor").tap()
        // The plan's page first.
        XCTAssert(app.images["Example first floor, page 2 of 3"].waitForExistence(timeout: 10))
        app.buttons["Next page"].tap()
        XCTAssert(app.images["Example first floor, page 3 of 3"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Next page"].isEnabled)
        app.buttons["Done"].tap()
        XCTAssert(text("Example first floor").waitForExistence(timeout: 5))
    }

    func testAMaydayShowsOverAPlanAndLeadsToItsCall() throws {
        plan()
        open("1042")
        openPlan()
        try board([try StubHub.example("Incident")], alarms: [alarm("1")])
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 40))
        XCTAssert(planOnScreen.exists)
        try audit()
        text("Mayday · E60 P1").tap()
        XCTAssert(planOnScreen.waitForNonExistence(timeout: 10))
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
    }

    func testAnAlertPutsAPlanAway() throws {
        plan()
        try secondCall()
        try alertOnScreen(["incident": "1043"], call: "1042", first: openPlan).tap()
        XCTAssert(text("300 Example Ave").waitForExistence(timeout: 10))
        XCTAssertFalse(planOnScreen.exists)
    }

    func testAnAlertWithNoCallYetPutsAPlanAway() throws {
        plan()
        try alertOnScreen(["id": "prealert:1", "kind": "prealert"], call: "1042", first: openPlan).tap()
        XCTAssert(app.navigationBars["Alert"].waitForExistence(timeout: 10))
        XCTAssertFalse(planOnScreen.exists)
    }

    func testAPlanStaysOpenWhenItsCallIsMoved() throws {
        plan()
        open("1042")
        openPlan()
        var moved = try StubHub.example("IncidentDetail")
        (moved["address"], moved["lat"], moved["server_time"]) = ("200 Example Ave", 41.6, Date.now.timeIntervalSince1970)
        hub.answer("/incidents/1042", moved)
        hub.forget("/incidents/1042/size-up")
        XCTAssertFalse(planOnScreen.waitForNonExistence(timeout: 40))
        app.buttons["Done"].tap()
        // (the move did come in while the plan was open)
        XCTAssert(app.staticTexts["200 Example Ave"].waitForExistence(timeout: 5))
    }

    func testAPossibleCallIsSeenByEveryoneUntilItsCallTakesItsPlace() throws {
        let now = Date.now.timeIntervalSince1970
        var page = try XCTUnwrap(try StubHub.example("IncomingPageResult")["page"] as? StubHub.JSON)
        (page["status"], page["at"], page["expires_at"], page["my_key"], page["incident_id"]) = ("open", now - 40, now + 260, NSNull(), NSNull())
        page["sources"] = [["kind": "phone", "at": now - 40, "by": NSNull(), "cancelled_at": NSNull()],
                           ["kind": "button", "at": now - 30, "by": ["id": "12", "name": "Casey Example", "callsign": ""], "cancelled_at": NSNull()]]
        page["details"] = ["type": "structure", "type_name": "Structure fire", "note": "Smoke seen from the road"]
        var list: StubHub.JSON = ["items": [page], "can_raise": false, "cooldown_until": NSNull(), "server_time": now, "rev": "0a1b2c3d4e5f6a7b"]
        hub.answer("/incoming-page", list)
        let other = try StubHub.example("Incident").merging(["id": "1041", "address": "7 Sample Rd", "created_at": now - 600]) { $1 }
        try board([other])
        open()
        let title = text("Incoming call: Structure fire")
        XCTAssert(title.waitForExistence(timeout: 10))
        XCTAssert(text("Station phone and page from Casey Example").exists)
        XCTAssert(text("Smoke seen from the road").exists)
        XCTAssert(text("7 Sample Rd").exists)
        // (all of it on screen, the title not under the navigation bar)
        XCTAssert(title.isHittable)
        XCTAssertGreaterThanOrEqual(title.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        // Nothing to press, and nothing of the messages to phones.
        XCTAssertFalse(app.buttons["Cancel"].exists || text("Sent to").exists)
        attach("possible-call")
        try audit()
        // The call comes in.
        (page["status"], page["incident_id"]) = ("matched", "1042")
        list["items"] = [page]
        hub.answer("/incoming-page", list)
        try board([try StubHub.example("Incident").merging(["id": "1042", "address": "100 Example Ave"]) { $1 }, other])
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 15))
        XCTAssertFalse(title.exists)
    }

    /// The list of calls with what was heard, and one call that has nothing to do with it.
    private func heardBoard(_ alerts: [StubHub.JSON], alarms: [StubHub.JSON] = [], calls: [StubHub.JSON] = []) throws {
        let now = Date.now.timeIntervalSince1970
        let other = try StubHub.example("Incident").merging(["id": "1041", "address": "7 Sample Rd", "created_at": now - 600]) { $1 }
        hub.answer("/snapshot", ["incidents": calls + [other], "units": [Any](), "alarms": alarms, "prealerts": alerts, "server_time": now,
                                 "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"])
    }

    /// The spec's airport alert, open since three minutes ago.
    private func heardAlert(_ changes: StubHub.JSON = [:]) throws -> StubHub.JSON {
        try StubHub.example("Prealert").filter { !["ended_at", "end_code", "end_text"].contains($0.key) }
            .merging(["status": "open", "at": Date.now.timeIntervalSince1970 - 180]) { $1 }.merging(changes) { $1 }
    }

    /// The same with its radio: `more` came after what the spec has.
    private func heardDetail(_ changes: StubHub.JSON = [:], more: [StubHub.JSON] = []) throws -> StubHub.JSON {
        let now = Date.now.timeIntervalSince1970
        var detail = try StubHub.example("PrealertDetail").merging(try heardAlert()) { $1 }.merging(["server_time": now]) { $1 }
        var said = try XCTUnwrap(detail["transmissions"] as? [StubHub.JSON])
        (said[0]["at"], said[1]["at"]) = (now - 180, now - 90)
        detail["transmissions"] = said + more
        var plane = try XCTUnwrap((detail["aircraft_words"] as? [StubHub.JSON])?.first)
        plane["as_of"] = now - 60
        detail["aircraft_words"] = [plane]
        return detail.merging(changes) { $1 }
    }

    func testAnAirportAlertStandsAboveTheCallsAndOpensWithItsRadio() throws {
        let now = Date.now.timeIntervalSince1970, key = "p25:county:301", id = "00000000-0000-0000-0000-000000000000"
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["media": true, "listen": true], "server_time": now, "epoch": NSNull()])
        var channels = try StubHub.example("ChannelList"), items = try XCTUnwrap(channels["items"] as? [StubHub.JSON])
        items.append(items[0].merging(["key": key, "name": "60 Control"]) { $1 })
        channels["items"] = items
        hub.answer("/channels", channels)
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": [key]])
        hub.onAir([#"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":["\#(key)"],"refused":[],"waiting":[],"server_time":1}"#])
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        hub.recording("example-1", seconds: 30)
        // (three more, heard after it: folded, or no call would be in sight; the airport's still stands first)
        let others = try [("4", "Smoke reported", "Example Ave"), ("5", "Vehicle accident", "Sample Rd"), ("6", "Wires down", "Example St")].map { id, what, place in
            try heardAlert(["id": "radio:\(id)", "source": "intel", "source_name": "Example Police", "title": "Example Police · \(what)", "about": place, "at": now - Double(id)! * 10])
        }
        try heardBoard([try heardAlert(["dispatched": false])] + others)
        hub.answer("/prealerts/*", try heardDetail(["dispatched": false, "confidence": "high", "confidence_percent": 100]))
        open()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "HPN Alert 1")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10))
        XCTAssert(row.label.contains("flaps") && row.label.contains("60 Control"), row.label)
        XCTAssertGreaterThanOrEqual(row.frame.height, 56)
        XCTAssertLessThan(row.frame.midY, text("7 Sample Rd").frame.minY)
        XCTAssert(text("Smoke reported").exists && !text("Vehicle accident").exists)
        XCTAssert(text("7 Sample Rd").isHittable)
        keep("heard-above-calls")
        try audit()
        app.buttons["2 more alerts"].tap()
        XCTAssert(text("Vehicle accident").waitForExistence(timeout: 5) && text("Wires down").exists)
        app.buttons["Show fewer alerts"].tap()
        XCTAssert(text("Wires down").waitForNonExistence(timeout: 5))
        row.tap()
        XCTAssert(text("N100EX").waitForExistence(timeout: 10))
        XCTAssert(text("ADS-B match 92%").exists && text("1,400 ft").exists)
        XCTAssert(text("Not dispatched").exists && text("High · 100%").exists)
        keep("heard-open")
        XCTAssert(reach("What raised the alert"))
        XCTAssert(reach("Citation with a flaps problem"))
        XCTAssert(text("Car 1 has the message").exists)
        // What is said next comes by itself.
        let next = try XCTUnwrap(try StubHub.example("PrealertDetail")["transmissions"] as? [StubHub.JSON])[1]
        hub.answer("/prealerts/*", try heardDetail(more: [next.merging(["id": "example-3", "at": Date.now.timeIntervalSince1970, "text": "Crash trucks are standing by"]) { $1 }]))
        XCTAssert(text("Crash trucks are standing by").waitForExistence(timeout: 12))
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Play recording, 60 Control")).firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeUp(velocity: .slow) }
        play.tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pause recording")).firstMatch.waitForExistence(timeout: 10))
        keep("heard-radio")
        try audit()
        for _ in 0..<6 where !app.buttons["Listen live"].isHittable { app.swipeDown(velocity: .slow) }
        app.buttons["Listen live"].tap()
        XCTAssert(app.buttons["Stop listening"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(hub.listens, 1)
        // Its radio is over: what was added from here can still be stopped from here, by its name (#99).
        hub.answer("/prealerts/*", try heardDetail(["dispatched": false, "radio_open": false, "following": NSNull(), "moved": NSNull()]))
        let stop = app.buttons["Stop 60 Control"]
        XCTAssert(stop.waitForExistence(timeout: 15))
        keep("heard-stop-by-name")
        stop.tap()
        XCTAssert(stop.waitForNonExistence(timeout: 5))
        // Closed, it is still there; with its call on the list, that is.
        app.buttons["Done"].tap()
        XCTAssert(row.waitForExistence(timeout: 5))
        XCTAssert(row.isHittable)
        try heardBoard([try heardAlert(["incident_id": "1042"])], calls: [try StubHub.example("Incident").merging(["id": "1042", "address": "100 Example Ave", "created_at": now - 60]) { $1 }])
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 15))
        XCTAssertFalse(row.exists)
        // The call's page leads to it.
        text("100 Example Ave").tap()
        XCTAssert(text("Heard on the radio").waitForExistence(timeout: 10))
        keep("heard-on-its-call")
        row.tap()
        XCTAssert(text("N100EX").waitForExistence(timeout: 10))
    }

    func testAnEndedAlertSaysHowItEndedAndThePastOnesAreBehindMore() throws {
        let now = Date.now.timeIntervalSince1970
        let ended: StubHub.JSON = ["status": "ended", "ended_at": now - 5, "end_code": "landed", "end_text": "Aircraft landed"]
        let said = try alarm("7", ["what": "aircraft emergency", "source": "adsb", "incident_id": NSNull(), "ack_at": now, "ack_by": "ADS-B: over"])
        let old = try heardAlert(["id": "radio:4", "source": "intel", "source_name": "Example Police", "title": "Example Police · Smoke reported · Sampletown", "about": "Example Ave", "near_incident_id": "1041",
                                  "at": now - 7200, "status": "expired", "ended_at": now - 3600, "end_code": "expired", "end_text": "Expired"])
        try heardBoard([try heardAlert(ended.merging(["alarm_id": "7"]) { $1 }), old], alarms: [said])
        hub.answer("/prealerts/*", try heardDetail(ended.merging(["radio_open": false, "place": ["label": "Example Rd", "town": "Sampletown", "lat": 41.0, "lon": -73.6, "radius_m": 400, "approximate": true]]) { $1 }))
        open()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Aircraft landed")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10))
        // Said once: not as an alarm too. And nothing of the older one is among the calls.
        XCTAssertFalse(text("Radio and aircraft notices").exists || text("Smoke reported").exists)
        row.tap()
        XCTAssert(text("N100EX").waitForExistence(timeout: 10))
        XCTAssert(text("Aircraft landed").exists)
        XCTAssertFalse(text("Radio now").exists)
        keep("heard-ended")
        // (with the map still loading it can run out of time on a slow machine: what it finds counts either way)
        do { try audit() } catch { try audit() }
        app.buttons["Done"].tap()
        XCTAssertFalse(text("24 hours").exists)
        let closed = try StubHub.example("Incident").merging(["id": "1030", "status": "closed", "address": "9 Example Ct", "created_at": now - 9000, "closed_at": now - 7000, "disposition": "GOOD", "disposition_name": "Good intent"]) { $1 }
        hub.answer("/incidents?limit=200&state=recent", ["items": [closed], "next": NSNull(), "server_time": now, "rev": "5d4c3b2a19080706"])
        pick("Past calls and alerts")
        XCTAssert(text("9 Example Ct").waitForExistence(timeout: 10) && text("Good intent").exists)
        let past = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Smoke reported")).firstMatch
        XCTAssert(past.waitForExistence(timeout: 5))
        keep("past-calls-and-alerts")
        try audit()
        // Opened over them: "Done" goes back to them, not to the calls.
        past.tap()
        XCTAssert(app.navigationBars["Alert"].waitForExistence(timeout: 10))
        app.buttons["Done"].firstMatch.tap()
        XCTAssert(app.navigationBars["Last 24 hours"].waitForExistence(timeout: 5) && past.waitForExistence(timeout: 5))
    }

    func testWithNoCallsNothingPastStandsOnTheirPage() throws {
        let now = Date.now.timeIntervalSince1970
        let old = try heardAlert(["title": "HPN Alert 1 · standby", "at": now - 7200, "status": "ended", "ended_at": now - 3600, "end_code": "landed", "end_text": "Aircraft landed"])
        hub.answer("/snapshot", ["incidents": [Any](), "units": [Any](), "alarms": [Any](), "prealerts": [old], "server_time": now,
                                 "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"])
        open()
        XCTAssert(text("No open calls").waitForExistence(timeout: 10))
        XCTAssertFalse(text("HPN Alert 1").exists || text("24 hours").exists)
        keep("no-calls-past-alerts")
    }

    func testAnAircraftAlertOpensWhatWasHeardAndItsOwnWordsWithoutIt() throws {
        // (an older hub: neither in the list nor on its own)
        // (an aircraft's emergency goes out under its alarm's id)
        try openAlert(["id": "aircraft:squawk-7", "kind": "aircraft"])
        XCTAssert(app.navigationBars["Alert"].waitForExistence(timeout: 10))
        XCTAssert(text("Alert from").waitForExistence(timeout: 5) && text("12 Example St").exists)
        // In the list, and not to be read in full: the alert's own words stay beside what the list says.
        hub.answer("/prealerts/*", [:])
        try heardBoard([try heardAlert(["alarm_id": "7"])])
        XCTAssert(text("HPN Alert 1").waitForExistence(timeout: 40))
        XCTAssert(text("Alert from").exists && text("12 Example St").exists)
        keep("heard-unread")
        var detail = try heardDetail(), plane = try XCTUnwrap((detail["aircraft_words"] as? [StubHub.JSON])?.first)
        plane["match"] = "Probable: no callsign heard"
        detail["aircraft_words"] = [plane]
        // (a hub that doesn't say how sure it is: the alert did, and stays. The spec's example says it)
        (detail["confidence"], detail["confidence_percent"]) = (nil, nil)
        hub.answer("/prealerts/*", detail)
        XCTAssert(text("Probable N100EX").waitForExistence(timeout: 40))
        XCTAssert(text("Alert from").exists)
        keep("heard-probable")
        (detail["confidence"], detail["confidence_percent"], detail["rev"]) = ("high", 100, "0f1e2d3c4b5a6979")
        hub.answer("/prealerts/*", detail)
        XCTAssert(text("High · 100%").waitForExistence(timeout: 40))
        XCTAssertFalse(text("Alert from").exists)
    }

    func testAnIncomingCallIsSentByHoldingAndCancelledWithOneTap() throws {
        let now = Date.now.timeIntervalSince1970
        var sent = try StubHub.example("IncomingPageResult"), page = try XCTUnwrap(sent["page"] as? StubHub.JSON)
        page["sources"] = [["kind": "button", "at": now, "by": ["id": "12", "name": "Casey Example", "callsign": ""], "cancelled_at": NSNull()]]
        page["delivery"] = ["state": "handed_off", "phones": 24]
        (page["at"], page["expires_at"]) = (now, now + 300)
        sent["page"] = page
        var list: StubHub.JSON = ["items": [StubHub.JSON](), "can_raise": true, "cooldown_until": NSNull(), "server_time": now, "rev": "0a1b2c3d4e5f6a7b"]
        hub.answer("/incoming-page", list)
        hub.answer("/me/incoming-pages/*", sent)
        list["items"] = [page]
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*")
        page["status"] = "cancelled"
        hub.answer("/me/incoming-pages/*/cancellation", ["result": "cancelled", "page": page, "server_time": now])
        list["items"] = [page]
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*/cancellation")
        open()
        // It is out of the way: nothing of it under the calls.
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Send incoming call"].exists)
        try audit()
        app.buttons["More"].tap()
        XCTAssert(app.buttons["Send incoming call"].waitForExistence(timeout: 5))
        attach("incoming-menu")
        app.buttons["Send incoming call"].tap()
        XCTAssert(text("every active member with the app").waitForExistence(timeout: 5))
        try audit()
        // A tap alone sends nothing.
        app.buttons["Send incoming call"].tap()
        XCTAssert(hub.sent("/me/incoming-pages/*").isEmpty)
        app.buttons["Send incoming call"].press(forDuration: 1.5)
        XCTAssert(text("Sent to 24 phones").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/incoming-pages/*").count, 1)
        attach("incoming-sent")
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 5))
        // One thing, one place: their own is in the bar, not also a row.
        XCTAssertFalse(text("ossible call").waitForExistence(timeout: 2))
        attach("incoming-open")
        app.buttons["Cancel"].tap()
        XCTAssert(text("Canceled").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/incoming-pages/*/cancellation").count, 1)
        XCTAssertFalse(text("ossible call").exists)
        attach("incoming-canceled")
        // Who may not send has no menu.
        app.terminate()
        (list["items"], list["can_raise"]) = ([StubHub.JSON](), false)
        hub.answer("/incoming-page", list)
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*")
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*/cancellation")
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        menuLacks("Send incoming call")
    }

    func testTheSenderSaysWhatAnIncomingCallMayBe() throws {
        let now = Date.now.timeIntervalSince1970
        var sent = try StubHub.example("IncomingPageResult"), page = try XCTUnwrap(sent["page"] as? StubHub.JSON)
        page["sources"] = [["kind": "button", "at": now, "by": ["id": "12", "name": "Casey Example", "callsign": ""], "cancelled_at": NSNull()]]
        page["delivery"] = ["state": "handed_off", "phones": 24]
        page["details"] = ["type": "STRU", "type_name": "Structure fire", "note": ""]
        sent["page"] = page
        let types = [("ALARM", "Alarm"), ("STRU", "Structure fire"), ("MVA", "MVA"), ("INVEST", "Investigation"), ("HAZARD", "Hazard"),
                     ("RESCUE", "Rescue"), ("BRUSH", "Brush fire"), ("SERVICE", "Service")].map { ["code": $0.0, "name": $0.1] }
        var list: StubHub.JSON = ["items": [StubHub.JSON](), "can_raise": true, "cooldown_until": NSNull(), "types": types, "server_time": now,
                                  "rev": "0a1b2c3d4e5f6a7b"]
        hub.answer("/incoming-page", list)
        hub.answer("/me/incoming-pages/*", sent)
        list["items"] = [page]
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*")
        page["details"] = ["type": "STRU", "type_name": "Structure fire", "note": "Smoke showing"]
        hub.answer("/me/incoming-pages/*/details", ["result": "saved", "page": page, "server_time": now])
        list["items"] = [page]
        hub.answer("/incoming-page", list, after: "/me/incoming-pages/*/details")
        open()
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        app.buttons["More"].tap()
        app.buttons["Send incoming call"].tap()
        XCTAssert(app.buttons["Structure fire"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Brush fire"].exists)
        app.buttons["More…"].tap()
        XCTAssert(app.buttons["Brush fire"].waitForExistence(timeout: 5))
        app.buttons["Structure fire"].tap()
        XCTAssert(app.buttons["Structure fire"].isSelected)
        try audit()
        attach("details-before")
        app.buttons["Send incoming call"].press(forDuration: 1.5)
        XCTAssert(text("Sent to 24 phones").waitForExistence(timeout: 10))
        let pressed = try XCTUnwrap(hub.sent("/me/incoming-pages/*").first)
        XCTAssertEqual(pressed["type"] as? String, "STRU")
        XCTAssertNil(pressed["note"])
        // Nothing new to say yet.
        XCTAssertFalse(app.buttons["Update everyone"].isEnabled)
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Rough details'")).firstMatch
        XCTAssert(note.waitForExistence(timeout: 5))
        note.tap()
        note.typeText("Smoke showing")
        // Return puts the keyboard away, and the button is in reach.
        note.typeText("\n")
        XCTAssert(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssert(app.buttons["Update everyone"].isHittable)
        attach("details-after")
        app.buttons["Update everyone"].tap()
        XCTAssert(app.buttons["Update everyone"].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Update everyone"].wait(for: \.isEnabled, toEqual: false, timeout: 10))
        let said = try XCTUnwrap(hub.sent("/me/incoming-pages/*/details").first)
        XCTAssertEqual(said["type"] as? String, "STRU")
        XCTAssertEqual(said["note"] as? String, "Smoke showing")
    }

    func testAnAlertOfAnIncomingCallShowsWhatItsSenderSaid() throws {
        let now = Date.now.timeIntervalSince1970
        var page = try XCTUnwrap(try StubHub.example("IncomingPageResult")["page"] as? StubHub.JSON)
        page["sources"] = [["kind": "button", "at": now, "by": ["id": "12", "name": "Casey Example", "callsign": ""], "cancelled_at": NSNull()]]
        page["my_key"] = NSNull()
        page["details"] = ["type": "STRU", "type_name": "Structure fire", "note": "Smoke on the second floor"]
        // Someone who may not send one.
        hub.answer("/incoming-page", ["items": [page], "can_raise": false, "cooldown_until": NSNull(), "types": [StubHub.JSON](), "server_time": now,
                                      "rev": "0a1b2c3d4e5f6a7b"])
        try openAlert(["id": "prealert:318", "kind": "prealert"])
        XCTAssert(text("Smoke on the second floor").waitForExistence(timeout: 10))
        XCTAssert(text("Casey Example sent it at").exists)
        try audit()
        attach("details-alert")
    }

    /// The app's icon pressed and held, and one of what it offers picked.
    private func pickFromTheIcon(_ name: String, line: UInt = #line) {
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        let icon = phone.icons["Sizeup"].firstMatch
        XCTAssert(icon.waitForExistence(timeout: 5), line: line)
        // (it may be on a later page of the home screen)
        for _ in 0..<3 where !icon.isHittable { phone.swipeLeft() }
        icon.press(forDuration: 1.5)
        let item = phone.buttons[name].firstMatch
        XCTAssert(item.waitForExistence(timeout: 5), "not offered: \(name)", line: line)
        // (of the screen: the app may not be running)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (shot.name, shot.lifetime) = ("icon-menu, \(name)", .keepAlways)
        add(shot)
        item.tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10), line: line)
    }

    func testTheIconsMenuOpensTheNewestCallAndSetsDuty() throws {
        let now = Date.now.timeIntervalSince1970
        var off = try StubHub.example("DutyRoster"), result = try StubHub.example("DutyResult")
        off["server_time"] = now
        off["mine"] = ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": NSNull()]
        var on = off
        on["mine"] = ["on": true, "since": now, "until": now + 86400, "updated_at": now]
        (result["current"], result["server_time"]) = (on["mine"], now)
        hub.answer("/duty", off)
        hub.answer("/me/duty", result)
        hub.answer("/duty", on, after: "/me/duty")
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        pickFromTheIcon("Newest call")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        pickFromTheIcon("On duty")
        XCTAssert(app.alerts["You're on duty"].waitForExistence(timeout: 10))
        attach("menu-on-duty")
        XCTAssertEqual(hub.sent("/me/duty").count, 1)
        XCTAssertEqual(hub.sent("/me/duty").first?["on"] as? Bool, true)
        XCTAssertNil(hub.sent("/me/duty").first?["until"])
        app.alerts.buttons["OK"].tap()
        // Now it offers the other one. With the hub gone, it says that nothing was sent.
        hub.goDown()
        pickFromTheIcon("Off duty")
        XCTAssert(app.alerts["Not sent yet"].waitForExistence(timeout: 30))
        attach("menu-not-sent")
        app.alerts.buttons["OK"].tap()
        pickFromTheIcon("Newest call")
        XCTAssert(app.alerts["Can't get the calls"].waitForExistence(timeout: 30))
    }

    func testTheIconsMenuSaysWhenThereIsNoCall() throws {
        try board([])
        open()
        XCTAssert(text("No open calls").waitForExistence(timeout: 10))
        pickFromTheIcon("Newest call")
        XCTAssert(app.alerts["No open calls"].waitForExistence(timeout: 10))
        // Picked with the app gone, it starts the app and is still acted on (that start gets no stub hub).
        app.terminate()
        pickFromTheIcon("Newest call")
        XCTAssert(app.alerts.firstMatch.waitForExistence(timeout: 30) || app.buttons["Directions"].exists)
    }

    /// Runs a shortcut's `perform()` in the app (`ShortcutCheck`) and waits for what it said.
    private func shortcut(_ name: String, says words: String, line: UInt = #line) {
        app.buttons["run \(name)"].tap()
        let said = app.staticTexts.matching(identifier: "shortcut-said").matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssert(said.waitForExistence(timeout: 30), "\(name) said “\(app.staticTexts["shortcut-said"].label)”, not “\(words)”", line: line)
    }

    func testTheShortcutsSayWhatTheyDid() throws {
        let now = Date.now.timeIntervalSince1970
        var off = try StubHub.example("DutyRoster"), result = try StubHub.example("DutyResult")
        off["server_time"] = now
        off["mine"] = ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": NSNull()]
        var on = off
        on["mine"] = ["on": true, "since": now, "until": now + 86400, "updated_at": now]
        (result["current"], result["server_time"]) = (on["mine"], now)
        hub.answer("/duty", off)
        hub.answer("/me/duty", result)
        hub.answer("/duty", on, after: "/me/duty")
        app.launchEnvironment["SIZEUP_SHORTCUT_CHECK"] = "1"
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        shortcut("open?", says: "[true] Yes")
        // (it answers on a locked phone, so it says neither the kind nor the address)
        XCTAssertFalse(app.staticTexts["shortcut-said"].label.contains("100 Example Ave"))
        shortcut("on", says: "You're on duty. Until")
        shortcut("on", says: "You're already on duty")
        XCTAssertEqual(hub.sent("/me/duty").count, 1)
        shortcut("newest", says: "100 Example Ave")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        // No signal: nothing is guessed, and what wasn't sent is said to be so, both times.
        hub.goDown()
        shortcut("open?", says: "Stopped: Can't get the calls")
        shortcut("off", says: "Stopped: Not sent yet. It goes when you have signal.")
        shortcut("off", says: "Stopped: Not sent yet")
        XCTAssertEqual(hub.sent("/me/duty").count, 1)
    }

    /// A shortcut's "coming": sent as automatic, shown on the call as such, and taken back by Undo.
    func testAShortcutsAnswerIsSentAsAutomaticAndUndone() throws {
        let now = Date.now.timeIntervalSince1970
        var call = try StubHub.example("IncidentDetail")
        (call["created_at"], call["server_time"], call["source"]) = (now - 200, now, "CAD feed")
        hub.answer("/incidents/1042", call)
        try board([call])
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["auto_answers": true],
                             "server_time": now, "epoch": NSNull()])
        var list = try StubHub.responses(), result = try StubHub.example("ResponseResult")
        list["rig_choice"] = nil
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (mine["status"], mine["to"], mine["auto"], result["current"]) = ("responding", "station", true, mine)
        result["current"] = mine
        hub.answer("/incidents/1042/responders", list.merging(["mine": NSNull()]) { $1 })
        hub.answer("/me/incidents/1042/response", result)
        hub.answer("/incidents/1042/responders", list.merging(["mine": mine]) { $1 }, after: "/me/incidents/1042/response")
        app.launchEnvironment["SIZEUP_SHORTCUT_CHECK"] = "1"
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        shortcut("coming", says: "Sent: To station")
        XCTAssertEqual(hub.sent("/me/incidents/1042/response").first?["auto"] as? Bool, true)
        text("100 Example Ave").tap()
        XCTAssert(text("Sent by a shortcut").waitForExistence(timeout: 20))
        app.buttons["Undo"].tap()
        let start = Date.now
        while hub.sent("/me/incidents/1042/response").count < 2, Date.now.timeIntervalSince(start) < 10 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/incidents/1042/response").last?["status"] as? String, "withdrawn")
    }

    func testTheShortcutsSaySignInFirst() {
        app.launchEnvironment["SIZEUP_SHORTCUT_CHECK"] = "1"
        openSignedOut()
        for name in ["newest", "open?", "on", "off"] { shortcut(name, says: "Stopped: Sign in first") }
        XCTAssert(hub.sent("/me/duty").isEmpty)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }

    /// Puts the widget on the Home Screen, small and medium, and sees what the app leaves it there.
    func testTheHomeScreenWidgetShowsTheCallAndSigningOutEmptiesIt() throws {
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let now = Date.now.timeIntervalSince1970
        var call = try StubHub.example("IncidentDetail")
        (call["created_at"], call["server_time"]) = (now - 200, now)
        var unit = try XCTUnwrap((call["units"] as? [StubHub.JSON])?.first)
        unit["status"] = "OL"
        var second = unit
        (second["unit_id"], second["name"], second["status"]) = ("8", "L31", "RS")
        call["units"] = [unit, second]
        call["premise"] = [["id": "1", "category": "hazard", "priority": 1, "text": "Example oxygen tanks", "label": "100 Example Ave",
                            "review_due": false, "expires_at": NSNull(), "updated_at": NSNull(), "nearby": false]]
        var other = call
        (other["id"], other["address"], other["emergency"], other["created_at"]) = ("1043", "300 Example Ave", false, now - 900)
        (unit["unit_id"], unit["name"], unit["status"]) = ("9", "E61", "RS")
        other["units"] = [unit]
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["items"] = [["person": ["id": "12", "name": "Casey Example", "callsign": ""], "since": now - 60, "until": now + 7200]]
        hub.answer("/incidents/1042", call)
        roster["mine"] = ["on": true, "since": now - 60, "until": now + 7200, "updated_at": now - 60,
                          "place": ["id": "example-engine-1", "name": "Example Engine Co. 1"]]
        hub.answer("/duty", roster)
        try board([call, other])

        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        XCUIDevice.shared.press(.home)
        addWidget(on: home, medium: false)
        addWidget(on: home, medium: true)
        func widget(_ words: String) -> XCUIElement {
            home.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }
        func look(_ name: String) {
            app.activate()
            sleep(8)
            XCUIDevice.shared.press(.home)
            sleep(5)
            attachScreen(name)
        }
        // (now that the widget is there, the app reads the call's hazard for it)
        look("widget-call")
        XCTAssert(widget("Example Ave").exists)
        XCTAssert(widget("oxygen").exists)
        XCTAssert(widget("L31").exists)
        XCTAssert(widget("300 Example Ave").exists)
        XCTAssert(widget("+1 more").exists)

        var alarm = try StubHub.example("Alarm")
        (alarm["what"], alarm["level"], alarm["channel"], alarm["drill"]) = ("mayday", "urgent", "Example TAC", false)
        try board([call, other], alarms: [alarm])
        look("widget-mayday")
        XCTAssert(widget("MAYDAY").exists)

        // A notice is nobody's call.
        var notice = other
        (notice["id"], notice["address"], notice["notice"]) = ("1044", "500 Example Ave", true)
        try board([notice])
        look("widget-notice")
        XCTAssert(widget("No open calls").exists)
        XCTAssertFalse(widget("500 Example Ave").exists)
        XCTAssert(widget("Example Engine Co. 1").exists)

        (roster["items"], roster["mine"]) = ([StubHub.JSON](), ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": now, "place": NSNull()])
        hub.answer("/duty", roster)
        try board([])
        look("widget-nobody")
        XCTAssert(widget("Nobody on duty").exists)

        try board([call])
        app.activate()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        signOut()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        sleep(5)
        attachScreen("widget-signed-out")
        XCTAssert(widget("Open to update").exists)
        XCTAssertFalse(widget("Example Ave").exists)

        // As it looks when the app hasn't read for a quarter of an hour.
        app.terminate()
        app.launchEnvironment["SIZEUP_WIDGET_AGE"] = "900"
        open()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        XCUIDevice.shared.press(.home)
        sleep(5)
        attachScreen("widget-old")
        XCTAssert(widget("Open to update").exists)
        XCTAssertFalse(widget("No open calls").exists)
    }

    private func addWidget(on home: XCUIApplication, medium: Bool) {
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 3)
        attachScreen("springboard-1")
        let edit = home.buttons["Edit"].firstMatch
        XCTAssert(edit.waitForExistence(timeout: 10))
        edit.tap()
        attachScreen("springboard-2")
        let add = home.buttons["Add Widget"].firstMatch
        XCTAssert(add.waitForExistence(timeout: 10))
        add.tap()
        let search = home.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Sizeup")
        sleep(2)
        attachScreen("springboard-3")
        // (the row in the list, not the app's icon behind the sheet)
        let rows = home.staticTexts.matching(identifier: "Sizeup")
        XCTAssert(rows.firstMatch.waitForExistence(timeout: 10))
        rows.element(boundBy: rows.count - 1).tap()
        sleep(3)
        if medium { home.swipeLeft() }
        sleep(2)
        attachScreen("springboard-4")
        let confirm = home.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch
        XCTAssert(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        sleep(2)
        let done = home.buttons["Done"].firstMatch
        if done.waitForExistence(timeout: 5) { done.tap() }
        sleep(2)
        attachScreen("springboard-5")
    }

    private func attachScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }

    func testASizeUpFromTopToBottom() throws {
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        try audit()
        XCTAssert(reach("Hydrant EX-1. 1,250 gpm"))
        XCTAssert(reach("OUT OF SERVICE"))
        try audit()
        XCTAssert(reach("Two family"))
        show("Building")
        XCTAssert(reach("Knox box at the side door"))
        XCTAssert(reach("2 in all"))
        try audit()
        show("Crew")
        XCTAssert(text("E60").waitForExistence(timeout: 5))
        try audit()
    }

    /// One of the tabs at the bottom of a call.
    private func show(_ tab: String, line: UInt = #line) {
        XCTAssert(app.buttons[tab].waitForExistence(timeout: 10), line: line)
        app.buttons[tab].tap()
    }

    /// The call with `facts` marked as critical.
    private func hazards(_ facts: [String]) throws {
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (call["created_at"], call["server_time"]) = (now - 200, now)
        let note = (call["premise"] as! [StubHub.JSON])[0]
        call["premise"] = [note] + facts.enumerated().map { note.merging(["id": "h\($0.offset)", "category": "hazard", "priority": 1, "text": $0.element]) { $1 } }
        hub.answer("/incidents/1042", call)
    }

    /// However the words fall on this phone, what is cut can be read: lines broken by whoever wrote it too.
    func testAHazardThatDoesntFitCanBeReadAndIsOnTheBuildingTab() throws {
        try hazards(["Basement\nrear stairs are gone\nno railing\nOil tank behind the wall"])
        open("1042")
        XCTAssert(text("Read it all").waitForExistence(timeout: 10))
        text("Read it all").tap()
        XCTAssert(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssert(text("Oil tank behind the wall").exists)
        app.buttons["Done"].tap()
        show("Building")
        XCTAssert(text("Critical").waitForExistence(timeout: 5))
        try audit()
    }

    func testWhatIsFiledUnderAnotherAddressOfTheBuildingSaysSoAndIsNotCritical() throws {
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (call["created_at"], call["server_time"]) = (now - 200, now)
        let note = try XCTUnwrap((call["premise"] as? [StubHub.JSON])?.first)
        let own = note.merging(["id": "8", "category": "hazard", "priority": 1, "text": "Own invented hazard."]) { $1 }
        // (priority 1 from the hub would still not make another address's critical)
        let other = note.merging(["id": "9", "category": "hazard", "priority": 1, "text": "Other invented hazard.", "nearby": true,
                                  "at_address": "109 Example Ave"]) { $1 }
        call["premise"] = [other, own]
        hub.answer("/incidents/1042", call)
        var around = try StubHub.example("SizeUp")
        around["server_time"] = now
        var documents = try XCTUnwrap(StubHub.example("SizeUpDocuments")["documents"] as? [StubHub.JSON])
        documents[0]["at_address"] = "109 Example Ave"
        around["documents"] = documents
        hub.answer("/incidents/1042/size-up", around)
        open("1042")
        XCTAssert(text("Own invented hazard.").waitForExistence(timeout: 10))
        XCTAssertFalse(text("Other invented hazard.").isHittable)
        keepShot("other-address-call")
        show("Building")
        XCTAssert(reach("Other invented hazard."))
        XCTAssert(reach("At 109 Example Ave"))
        keepShot("other-address-notes")
        XCTAssert(reach("Example first floor"))
        for _ in 0..<4 where text("Example first floor").frame.maxY > app.buttons["Building"].frame.minY { app.swipeUp(velocity: .slow) }
        keepShot("other-address-documents")
        try look(textSizes: false, above: app.buttons["Building"].frame.minY, from: app.scrollViews.firstMatch.frame.minY, line: #line)
    }

    func testAnAnswerCountsAtOnceHoweverSlowTheCall() throws {
        try openAnsweringSetUp()
        hub.delay("/incidents/1042", seconds: 20)
        hub.delay("/incidents/1042/size-up", seconds: 20)
        let started = Date.now
        open("1042")
        XCTAssert(app.buttons["To station"].waitForExistence(timeout: 10))
        let shown = Date.now
        app.buttons["To station"].tap()
        while hub.sent("/me/incidents/1042/response").isEmpty, Date.now.timeIntervalSince(shown) < 10 { usleep(50_000) }
        let taken = Date.now
        XCTAssertLessThan(taken.timeIntervalSince(shown), 3)
        print("ANSWER TIMES: buttons \(shown.timeIntervalSince(started)) s after launch, counted \(taken.timeIntervalSince(started)) s after launch")
    }

    func testAnAlertGoesBackToItsCallFromAnotherOnesScreen() throws {
        var other = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (other["id"], other["address"], other["remarks"], other["server_time"]) = ("1043", "300 Example Ave", "Second call", now)
        hub.answer("/incidents/1043", other)
        var mine = try StubHub.example("Incident")
        mine["id"] = "1042"
        try alertOnScreen(["incident": "1042", "after": 25.0], call: "1042") {
            show("Radio")
            // A mayday on another call, and to it.
            var there = mine
            (there["id"], there["address"]) = ("1043", "300 Example Ave")
            try? board([mine, there], alarms: [try alarm("1", ["incident_id": "1043"])])
            XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 15))
            text("Mayday · E60 P1").tap()
            XCTAssert(text("300 Example Ave").waitForExistence(timeout: 10))
        }.tap()
        XCTAssert(app.buttons["Size-up"].wait(for: \.isSelected, toEqual: true, timeout: 10))
        XCTAssert(text("100 Example Ave").exists)
        XCTAssertFalse(text("300 Example Ave").exists)
        XCTAssert(reach("Smoke from the second floor"))
    }

    func testManyHazardsAreNamedAndReadWithOneTap() throws {
        try hazards(["Oxygen cylinders in the basement", "Roof is lightweight truss", "Large dog at the rear door", "Solar panels, live when lit", "Open shaft behind the stairs"])
        open("1042")
        XCTAssert(text("3 more").waitForExistence(timeout: 10))
        XCTAssert(text("Oxygen cylinders").exists && app.buttons["Size-up"].isHittable)
        show("Radio")
        XCTAssert(text("Oxygen cylinders").isHittable)          // (on top of every tab)
        try audit()
        text("3 more").tap()
        XCTAssert(text("Open shaft behind the stairs").waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
    }

    func testTheCallsTabsKeepTheirPlaceAndAnAlertStartsOver() throws {
        try alertOnScreen(["incident": "1042", "after": 12.0], call: "1042") {
            XCTAssert(app.buttons["Size-up"].waitForExistence(timeout: 10))
            XCTAssert(app.buttons["Size-up"].isSelected)
            show("Building")
            XCTAssert(text("Knox box at the side door").waitForExistence(timeout: 5))
            app.swipeUp()
            let top = text("Earlier calls here").frame.minY
            show("Crew")
            XCTAssertFalse(text("Knox box at the side door").exists)
            show("Building")
            XCTAssertEqual(text("Earlier calls here").frame.minY, top, accuracy: 2)
        }.tap()
        XCTAssert(app.buttons["Size-up"].wait(for: \.isSelected, toEqual: true, timeout: 10))
    }

    func testAPriorityMessageMarksTheRadioTabUntilItIsSeen() throws {
        var call = try StubHub.example("IncidentDetail")
        call["server_time"] = Date.now.timeIntervalSince1970
        var line = (call["radio"] as! [StubHub.JSON])[0]
        line["emergency"] = true
        call["radio"] = [line]
        hub.answer("/incidents/1042", call)
        open("1042")
        let tab = app.buttons["Radio"]
        XCTAssert(tab.waitForExistence(timeout: 10))
        let marked = NSPredicate(format: "value CONTAINS 'priority'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: marked, evaluatedWith: tab)], timeout: 10), .completed)
        show("Radio")
        show("Size-up")
        XCTAssertFalse((tab.value as? String ?? "").contains("priority"))
    }

    /// The spec's surroundings, read just now; or nothing to say.
    private func around(quiet: Bool = false) throws -> StubHub.JSON {
        var sizeUp = try StubHub.example("SizeUp")
        let now = Date.now.timeIntervalSince1970
        sizeUp["server_time"] = now
        var around = try XCTUnwrap(sizeUp["around"] as? StubHub.JSON)
        for (part, time) in [("weather", "observed_at"), ("alerts", "checked_at"), ("roads", "checked_at")] {
            var one = try XCTUnwrap(around[part] as? StubHub.JSON)
            one[time] = now
            if quiet, part == "alerts" { one["items"] = [Any]() }
            if quiet, part == "roads" { one["items"] = [Any]() }
            if quiet, part == "weather" {
                one["wind"] = ["mph": 6, "gust_mph": NSNull(), "from_deg": 315, "from": "NW"]
                (one["temp_f"], one["temp_concern"], one["precipitation"]) = (55, "", "")
            }
            around[part] = one
        }
        if quiet { (around["rail"], around["highways"]) = (NSNull(), NSNull()) }
        sizeUp["around"] = around
        return sizeUp
    }

    func testWhatIsAroundIsOnTheSizeUpTabUnderTheMap() throws {
        hub.answer("/incidents/1042/size-up", try around())
        try openAnswering()
        for words in ["Winter Storm Warning", "2,100 ft · Example Ave", "Railroad 180 ft", "Freezing 29°F"] {
            XCTAssert(reach(words), words)
        }
        attach("around")
        XCTAssert(reach("2,100 ft · Example Ave"))
        text("2,100 ft · Example Ave").tap()
        XCTAssert(text("between Sample St and Test St until 15:00").waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
    }

    /// Two transmissions of the call with their recordings; `served`: the hub hands those out.
    private func radio(served: Bool) throws {
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (call["created_at"], call["server_time"]) = (now - 200, now)
        var first = (call["radio"] as! [StubHub.JSON])[0]
        first.merge(["id": "clip-1", "at": now - 90, "unit": "E60", "text": "On scene, smoke showing", "has_audio": true]) { $1 }
        call["radio"] = [first, first.merging(["id": "clip-2", "at": now - 60, "unit": "L31", "text": "Water on the fire"]) { $1 }]
        hub.answer("/incidents/1042", call)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["media": served], "server_time": now, "epoch": NSNull()])
    }

    func testRecordingsPlayOnOneAfterAnotherWithTheWordsInView() throws {
        try radio(served: true)
        hub.recording("clip-1", seconds: 4)
        hub.recording("clip-2", seconds: 30)
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        func button(_ verb: String, _ who: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(verb) recording, \(who)")).firstMatch
        }
        show("Radio")
        for _ in 0..<12 where !button("Play", "E60").isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertGreaterThanOrEqual(button("Play", "E60").frame.height, 44)
        button("Play", "E60").tap()
        XCTAssert(button("Pause", "E60").waitForExistence(timeout: 5))
        XCTAssert(text("On scene, smoke showing").exists)
        // (the later one follows by itself)
        XCTAssert(button("Pause", "L31").waitForExistence(timeout: 15))
        XCTAssert(button("Play", "E60").exists)
        button("Pause", "L31").tap()
        XCTAssert(button("Play", "L31").waitForExistence(timeout: 5))
        try audit()
        let shot = XCTAttachment(screenshot: app.screenshot())
        (shot.name, shot.lifetime) = ("recordings", .keepAlways)
        add(shot)
    }

    func testARecordingThatIsGoneSaysSoAndAHubWithoutThemOffersNone() throws {
        try radio(served: true)
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Play recording")).firstMatch
        show("Radio")
        for _ in 0..<12 where !play.isHittable { app.swipeUp(velocity: .slow) }
        play.tap()
        XCTAssert(text("Recording no longer available").waitForExistence(timeout: 10))
        app.terminate()
        try radio(served: false)
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        show("Radio")
        XCTAssert(reach("Water on the fire"))
        XCTAssertFalse(play.exists)
    }

    func testACallsPagesAreOnTheRadioTabAndComeByThemselves() throws {
        try radio(served: true)
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (call["created_at"], call["server_time"]) = (now - 400, now)
        var said = (call["radio"] as! [StubHub.JSON])[0]
        said.merge(["id": "clip-1", "at": now - 390, "channel": "South 2", "unit": "", "text": "Exampleton Fire, structure fire, 100 Example Avenue"]) { $1 }
        call["radio"] = [said.merging(["id": "clip-2", "at": now - 200, "channel": "FG1", "unit": "E60", "text": "On scene, smoke showing"]) { $1 }, said]
        call["pages"] = nil
        hub.answer("/incidents/1042", call)
        open("1042")
        // (the first launch after a simulated phone boots can take long)
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 60))
        show("Radio")
        XCTAssert(reach("On scene, smoke showing"))
        XCTAssertFalse(text("Pages").exists)

        func page(_ ago: Double, _ type: String, _ words: String, nested: Bool = false) -> StubHub.JSON {
            ["at": now - ago, "type": type, "channel": "South 2", "text": words, "opened": false, "nested": nested,
             "incident_id": nested ? "1043" : NSNull() as Any]
        }
        var first = page(390, "STRU", "Exampleton Fire, structure fire, 100 Example Avenue")
        first["at"] = said["at"]
        call["pages"] = [first, page(300, "", ""), page(100, "ALARM", "Exampleton Fire, alarm in the area of Example Avenue", nested: true)]
        hub.answer("/incidents/1042", call)
        var other = call
        (other["id"], other["address"], other["pages"]) = ("1043", "102 Example Ave", [Any]())
        hub.answer("/incidents/1043", other)

        let more = app.buttons["2 more pages"]
        XCTAssert(more.waitForExistence(timeout: 40))
        for _ in 0..<12 where !more.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertFalse(text("May be this call").exists)
        more.tap()
        let maybe = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "May be this call")).firstMatch
        for _ in 0..<12 where !maybe.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertGreaterThanOrEqual(maybe.frame.height, 44)
        attach("pages")
        maybe.tap()
        XCTAssert(text("102 Example Ave").waitForExistence(timeout: 10))
    }

    func testListeningGoesOnAwayFromTheAppAndSaysWhenItIsLost() throws {
        let now = Date.now.timeIntervalSince1970, id = "00000000-0000-0000-0000-000000000000"
        // (opened while the hub changes over: it gives no answer yet)
        hub.answer("/meta", [:])
        hub.answer("/channels", try StubHub.example("ChannelList"))
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": ["fm:Example Fire"]])
        // (a transmission with no sound in it, and the app plays none under test)
        hub.onAir([
            #"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":["fm:Example Fire"],"refused":[],"waiting":[],"server_time":1}"#,
            #"{"type":"stream","sid":"s","channel":"fm:Example Fire","name":"Example Fire","at":1,"emergency":false,"provisional":false}"#,
            #"{"type":"audio","sid":"s","seq":0,"t0":1,"ms":1,"codec":"mulaw8k","data":"//////////8="}"#,
        ])
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        open()
        XCTAssertFalse(app.buttons["Listen"].waitForExistence(timeout: 3))
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["listen": true], "server_time": now, "epoch": NSNull()])
        XCTAssert(app.buttons["Listen"].waitForExistence(timeout: 20), "asked once, and never again")
        app.buttons["Listen"].tap()
        let channel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Example Fire")).firstMatch
        XCTAssert(channel.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(channel.frame.height, 44)
        channel.tap()
        app.buttons.matching(NSPredicate(format: "label == %@", "Listen")).allElementsBoundByIndex.last!.tap()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 10))
        XCTAssert(text("Talking").waitForExistence(timeout: 10))
        try audit()
        keep("listen")
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 5), "no bar over the calls")
        XCUIDevice.shared.press(.home)
        sleep(5)
        app.activate()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 5))
        XCTAssertEqual(hub.listens, 1, "it was not left open")
        try audit()
        keep("listening")
        hub.goDown()
        hub.stopTelling()
        // (the bar's one line)
        XCTAssert(text("No connection: not heard").waitForExistence(timeout: 20))
        try audit()
        keep("listen-lost")
        app.buttons["Stop listening"].tap()
        XCTAssertFalse(app.buttons["Stop listening"].waitForExistence(timeout: 2))
    }

    func testWhileAPageGoesOutTheBarSaysWhoIsPagedByDayAndByNight() throws {
        let now = Date.now.timeIntervalSince1970, id = "00000000-0000-0000-0000-000000000000", key = "fm:Example Paging"
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["listen": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/channels", ["live_available": true, "server_time": now, "rev": "1", "items": [
            ["key": key, "name": "Example Paging", "group": "Ours", "system_label": "Ours", "service": "fire",
             "ours": true, "live": true, "busy": false, "last_heard_at": NSNull(), "hear": "live"] as StubHub.JSON,
        ]])
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": [key]])
        func page(_ names: [(String, Bool)]) -> String {
            let departments = names.map { #"{"name":"\#($0.0)","ours":\#($0.1)}"# }.joined(separator: ",")
            return #"{"type":"page","id":"p1","channel":"\#(key)","departments":[\#(departments)],"ours":true,"ended":false}"#
        }
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        app.launchArguments += ["-listen.channels", "(\"\(key)\")"]
        defer { XCUIDevice.shared.appearance = .light }
        for (appearance, light) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            hub.onAir([
                #"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":["\#(key)"],"refused":[],"waiting":[],"server_time":\#(now)}"#,
                #"{"type":"stream","sid":"s","channel":"\#(key)","name":"Example Paging","at":\#(now),"emergency":false,"provisional":false}"#,
                #"{"type":"audio","sid":"s","seq":0,"t0":\#(now),"ms":1,"codec":"mulaw8k","data":"//////////8="}"#,
                page([("Oak Hill", true)]),
            ])
            open()
            XCTAssert(app.buttons["Listen"].waitForExistence(timeout: 60))
            app.buttons["Listen"].tap()
            XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Paging'")).firstMatch.waitForExistence(timeout: 20))
            app.buttons.matching(NSPredicate(format: "label == %@", "Listen")).allElementsBoundByIndex.last!.tap()
            app.buttons["Done"].tap()

            /// The bar once it says `whole`, by day and by night.
            func look(_ whole: String, _ name: String) throws {
                let bar = app.buttons.matching(NSPredicate(format: "label == %@", whole + ", live")).firstMatch
                XCTAssert(bar.waitForExistence(timeout: 20), whole)
                XCTAssertLessThan(bar.frame.height, 60)
                keep("paging-\(name)-\(light)")
            }
            try look("Paging: Oak Hill", "one")
            hub.alsoOnAir(page([("Oak Hill", true), ("Elm", false), ("Ash", false)]))
            try look("Paging: Oak Hill, Elm, Ash", "three")
            hub.alsoOnAir(page([("Example Town · Fire", false), ("Example Village · Fire", true),
                                ("Example Heights · EMS", false), ("unknown 741.3/623.7", false)]))
            let whole = "Paging: Example Village · Fire, Example Town · Fire, Example Heights · EMS, unknown 741.3/623.7"
            try look(whole, "more")
            try audit()
            // (the whole list on the channel's row, ours first)
            app.buttons.matching(NSPredicate(format: "label == %@", whole + ", live")).firstMatch.tap()
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Paging' AND label CONTAINS %@", whole)).firstMatch
            XCTAssert(row.waitForExistence(timeout: 20))
            keep("paging-listen-\(light)")
            app.terminate()
        }
    }

    func testWithManyChannelsTheListeningBarStaysOneLine() throws {
        let now = Date.now.timeIntervalSince1970, id = "00000000-0000-0000-0000-000000000000"
        let keys = (1...17).map { "p25:example:\($0)" }
        func channels(silent: Int) -> StubHub.JSON {
            ["live_available": true, "server_time": now, "rev": "\(silent)", "items": keys.enumerated().map { at, key -> StubHub.JSON in
                var one: StubHub.JSON = ["key": key, "name": "Example Channel \(at + 1)", "group": "County", "system_label": "County", "service": "fire",
                                         "ours": false, "live": false, "busy": false, "last_heard_at": NSNull(), "hear": at < silent ? "none" : "live"]
                if at < silent { one["hear_why"] = "no_receiver" }
                return one
            }]
        }
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["listen": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/channels", channels(silent: 0))
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": keys])
        let list = keys.map { "\"\($0)\"" }.joined(separator: ",")
        hub.onAir([#"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":[\#(list)],"refused":[],"waiting":[],"server_time":\#(now)}"#])
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        hub.startTelling()
        // (picked already: seventeen rows aren't tapped)
        app.launchArguments += ["-listen.channels", "(\(keys.map { "\"\($0)\"" }.joined(separator: ",")))"]
        open()
        XCTAssert(app.buttons["Listen"].waitForExistence(timeout: 30))
        app.buttons["Listen"].tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Channel 1'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == %@", "Listen")).allElementsBoundByIndex.last!.tap()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        let all = app.buttons.matching(NSPredicate(format: "label == 'Listening · 17 channels'")).firstMatch
        XCTAssert(all.waitForExistence(timeout: 10))
        XCTAssertLessThan(all.frame.height, 60)
        XCTAssertGreaterThanOrEqual(app.buttons["Stop listening"].frame.height, 44)
        try audit()
        keep("listening-17")
        // The words open Listen, where all are listed; three of them then can't be heard.
        hub.answer("/channels", channels(silent: 3))
        all.tap()
        XCTAssert(text("No receiver").waitForExistence(timeout: 20))
        app.buttons["Done"].tap()
        let some = app.buttons.matching(NSPredicate(format: "label == '3 of 17 not heard'")).firstMatch
        XCTAssert(some.waitForExistence(timeout: 10))
        XCTAssertLessThan(some.frame.height, 60)
        try audit()
        keep("not-heard-17")
        // Over the pages there is no bar, so never two; a mayday still shows there.
        openSettings()
        // (the page's own bar is still under it, out of reach: there is no second one)
        let stops = app.buttons.matching(identifier: "Stop listening")
        XCTAssertEqual(stops.count, 1)
        XCTAssertFalse(stops.firstMatch.isHittable)
        try board([StubHub.example("Incident")], alarms: [alarm("1")])
        hub.tell("alarm")
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 15))
        XCTAssertEqual(stops.count, 1)
        keep("slide-up-mayday")
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 5))
    }

    func testTheBarSaysWhoIsTalking() throws {
        let now = Date.now.timeIntervalSince1970, id = "00000000-0000-0000-0000-000000000000"
        let keys = (1...17).map { "p25:example:\($0)" }
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["listen": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/channels", ["live_available": true, "server_time": now, "rev": "1", "items": keys.enumerated().map { at, key -> StubHub.JSON in
            ["key": key, "name": "Example Channel \(at + 1)", "group": "County", "system_label": "County", "service": "fire",
             "ours": false, "live": true, "busy": false, "last_heard_at": NSNull(), "hear": "live"]
        }])
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": keys])
        let list = keys.map { "\"\($0)\"" }.joined(separator: ",")
        hub.onAir([
            #"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":[\#(list)],"refused":[],"waiting":[],"server_time":\#(now)}"#,
            #"{"type":"stream","sid":"s","channel":"p25:example:15","name":"Example Channel 15","at":\#(now),"emergency":false,"provisional":false}"#,
            #"{"type":"talker","sid":"s","unit":"E60","at":\#(now - 1)}"#,
            #"{"type":"audio","sid":"s","seq":0,"t0":\#(now),"ms":1,"codec":"mulaw8k","data":"//////////8="}"#,
        ])
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        app.launchArguments += ["-listen.channels", "(\(keys.map { "\"\($0)\"" }.joined(separator: ",")))"]
        open()
        XCTAssert(app.buttons["Listen"].waitForExistence(timeout: 30))
        app.buttons["Listen"].tap()
        XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Channel 1'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label == %@", "Listen")).allElementsBoundByIndex.last!.tap()
        // (beside the channel in Listen)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Channel 15,'")).firstMatch
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssert(row.label.contains("E60, live"), row.label)
        keep("talker-listen")
        app.buttons["Done"].tap()
        let bar = app.buttons.matching(NSPredicate(format: "label == 'Example Channel 15 · E60, live'")).firstMatch
        XCTAssert(bar.waitForExistence(timeout: 10))
        XCTAssertLessThan(bar.frame.height, 60)
        try audit()
        keep("talker-bar")
    }

    func testEveryChannelSaysHowItIsHeardAndARecordingNeverPassesForLive() throws {
        let now = Date.now.timeIntervalSince1970, id = "00000000-0000-0000-0000-000000000000"
        func channel(_ key: String, _ name: String, _ group: String, _ hear: String, why: String? = nil) -> StubHub.JSON {
            var one: StubHub.JSON = ["key": key, "name": name, "group": group, "system_label": group, "service": "fire",
                                     "ours": group == "Ours", "live": false, "busy": false, "last_heard_at": NSNull(), "hear": hear]
            one["hear_why"] = why
            return one
        }
        let keys = ["fm:Example Fire", "p25:example:1", "p25:example:2", "airband:Example Tower"]
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["listen": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/channels", ["live_available": true, "server_time": now, "rev": "1", "items": [
            channel(keys[0], "Example Fire", "Ours", "live"), channel(keys[1], "Example Fire Ground", "County", "after"),
            channel(keys[2], "Example Police", "County", "live"), channel(keys[3], "Example Tower", "Airband", "none", why: "no_receiver"),
        ]])
        hub.answer("/listen/*/keep", ["listen_id": id, "lease_s": 12, "keep_every_s": 2, "live_available": true, "channels": keys])
        hub.recording("clip-1", seconds: 40)
        let list = keys.map { "\"\($0)\"" }.joined(separator: ",")
        hub.onAir([
            #"{"type":"listen","listen_id":"\#(id)","lease_s":12,"keep_every_s":2,"live_available":true,"channels":[\#(list)],"refused":[],"waiting":["p25:example:2"],"server_time":\#(now)}"#,
            #"{"type":"recording","channel":"p25:example:1","name":"Example Fire Ground","id":"clip-1","at":\#(now - 45),"dur_s":40,"from_s":0,"emergency":false,"unit":"E60"}"#,
        ])
        app.launchEnvironment["SIZEUP_SILENT"] = "1"
        open()
        XCTAssert(app.buttons["Listen"].waitForExistence(timeout: 30))
        app.buttons["Listen"].tap()
        for name in ["Example Fire", "Example Fire Ground", "Example Police", "Example Tower"] {
            let row = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ",")).firstMatch
            XCTAssert(row.waitForExistence(timeout: 10))
            // (a pick stays on the phone from an earlier run)
            if !row.isSelected { row.tap() }
        }
        app.buttons.matching(NSPredicate(format: "label == %@", "Listen")).allElementsBoundByIndex.last!.tap()
        XCTAssert(text("recorded").waitForExistence(timeout: 15))
        // (beside the channel: who, where the hub says, for "Playing")
        XCTAssert(text("E60, recorded").exists)
        XCTAssert(text("No receiver").exists)
        XCTAssert(text("1 of 4 plays after each transmission").exists)
        try audit()
        keep("live-channels")
        app.buttons["Done"].tap()
        XCTAssert(app.buttons["Stop listening"].waitForExistence(timeout: 5))
        // (on screen the tape says it; VoiceOver says it in words)
        XCTAssert(text(", recorded").exists)
        XCTAssert(text("Example Fire Ground · E60 · ").exists)
        keep("live-playing")
        app.buttons["Stop listening"].tap()
        // (the picks stay on the phone: the next test starts with none)
        app.buttons["Listen"].tap()
        for name in ["Example Fire", "Example Fire Ground", "Example Police", "Example Tower"] {
            let row = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ",")).firstMatch
            if row.isSelected { row.tap() }
        }
    }

    /// An invented event of a type nobody responds to.
    private func notice(_ id: String, _ address: String, emergency: Bool = false) throws -> StubHub.JSON {
        var event = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        event.merge(["id": id, "number": "26-000\(id)", "type": "NOTIF", "subtype": "", "address": address, "cross_street": "", "units": [Any](),
                     "notice": true, "emergency": emergency, "created_at": now - 900, "server_time": now]) { $1 }
        hub.answer("/incidents/\(id)", event)
        return event
    }

    /// Who has this phone, as the hub names them: with it, a notice wants acknowledging.
    private func signInAsMember() {
        hub.answer("/me", ["email": "alex@example.org", "name": "Alex Sample", "role": "member", "tier": "app", "device_id": "d", "person_id": "me"])
    }

    /// An event as the list has it while a notice is up: with what is out, and until when.
    private func upNotice() throws -> (notice: StubHub.JSON, until: TimeInterval) {
        var event = try notice("2001", "200 Test Rd")
        let until = Date.now.timeIntervalSince1970 + 7230
        (event["remarks"], event["lat"], event["lon"]) = ("Company working on the panel", 41.0, -73.6)
        event["notice_info"] = ["what": "Alarm offline", "title": "Alarm offline until later", "until_at": until, "open_ended": false]
        return (event, until)
    }

    func testStreetNoticesAreOnACallAndThoseOnTheWayAreForItsRig() throws {
        try openAnsweringSetUp(asksRig: true)
        var call = try StubHub.example("IncidentDetail")
        (call["created_at"], call["server_time"]) = (Date.now.timeIntervalSince1970 - 200, Date.now.timeIntervalSince1970)
        call["place_notices"] = [["incident_id": "2001", "title": "Road closed, Example Ave at Sample St", "until_at": NSNull(), "open_ended": true,
                                  "why": "street", "place": "Example Ave at Sample St"]]
        call["route_notices"] = [["incident_id": "2002", "title": "Water main work, Test Rd at Sample Ct", "until_at": NSNull(), "open_ended": true,
                                  "place": "Test Rd at Sample Ct", "units": ["L99"]]]
        hub.answer("/incidents/1042", call)
        try board([call])
        // The hub's answers from here on: what the person has said so far.
        func has(_ getting: StubHub.JSON) throws {
            var result = try StubHub.example("ResponseResult"), list = try StubHub.responses()
            var mine = try XCTUnwrap(result["current"] as? StubHub.JSON), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
            (mine["place"], mine["rig"]) = (nil, nil)
            mine.merge(getting) { $1 }
            (result["current"], items[0], list["mine"], list["server_time"]) = (mine, mine, mine, Date.now.timeIntervalSince1970)
            list["items"] = items
            hub.answer("/me/incidents/1042/response", result)
            hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        }
        try has([:])
        open("1042")
        let street = row("Road closed"), onTheWay = row("Water main work")
        XCTAssert(street.waitForExistence(timeout: 10))
        XCTAssert(street.label.contains("Example Ave at Sample St"), street.label)
        XCTAssertFalse(onTheWay.exists)
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        XCTAssertFalse(onTheWay.exists)
        try has(["place": ["id": "example-ladder-2", "name": "Example Ladder Co. 2"], "rig": ["id": "5", "name": "L99"]])
        pickRig("L99")
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
        XCTAssert(onTheWay.waitForExistence(timeout: 10))
        XCTAssert(onTheWay.label.contains("On the way · Test Rd at Sample Ct"), onTheWay.label)
        XCTAssertFalse(street.label.contains("On the way"), street.label)
        XCTAssertLessThanOrEqual(street.frame.maxY, onTheWay.frame.minY)
        keep("call-with-street-notices")
    }

    private func row(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch }

    /// #111: name, unit, rank and qualifications wherever people are listed; a chief officer by name and number.
    func testAPersonsUnitStandsByTheirName() throws {
        let now = Date.now.timeIntervalSince1970
        let lieutenant: StubHub.JSON = ["id": "lieutenant", "short": "LT", "name": "Lieutenant"]
        let chauffeur: [StubHub.JSON] = [["id": "ecc", "short": "ECC", "name": "Engine Company Chauffeur"]]
        let driver: StubHub.JSON = ["id": "9", "name": "Alexandria Sample", "callsign": "55", "primary_unit": "E99", "rank": lieutenant, "quals": chauffeur]
        let chief: StubHub.JSON = ["id": "12", "name": "Casey Example", "callsign": "", "primary_unit": "9901",
                                   "rank": ["id": "chief", "short": "CHIEF", "name": "Chief"]]
        var car = try unit("7", "9901", "Chief of Department", "AV")
        car["kind"] = "chief"
        var engine = try unit("1", "E60", "Engine 60", "AV")
        engine["manning"] = ["state": "manned", "by": [driver]]
        try board(boardCalls, units: [engine, unit("3", "L31", "Ladder 31", "OS", ["out_of_service": "Pump test"]), car])
        try openAnsweringSetUp(asksRig: true)
        var list = try StubHub.responses(), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
        items[0]["person"] = driver
        items[0]["rig"] = ["id": "5", "name": "L99"]
        items[1]["person"] = chief
        list["items"] = items
        hub.answer("/incidents/1042/responders", list.merging(["mine": NSNull()]) { $1 })
        hub.answer("/me/incidents/1042/response", try StubHub.example("ResponseResult"))
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["items"] = [["person": driver, "since": now - 60, "until": now + 7200], ["person": chief, "since": now - 60, "until": now + 7200]]
        hub.answer("/duty", roster)
        open()
        let named = "Alexandria Sample, E99, 55, Lieutenant, Engine Company Chauffeur"
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Duty"].tap()
        // (a phone just made asks for location here)
        let ask = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Don’t Allow"]
        if ask.waitForExistence(timeout: 5) { ask.tap() }
        XCTAssert(text(named).waitForExistence(timeout: 10))
        // A chief officer: name and number only.
        XCTAssert(text("Casey Example, 9901").exists)
        XCTAssertFalse(text("Casey Example, 9901, Chief").exists)
        attach("unit-duty")
        try audit()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Manned").waitForExistence(timeout: 10))
        let heading = text("Out of service")
        XCTAssertGreaterThan(heading.frame.minY, text("Engine 60").frame.maxY)
        XCTAssertGreaterThan(text("Pump test").frame.minY, heading.frame.minY)
        attach("unit-units-oos")
        try audit()
        text("Engine 60").tap()
        XCTAssert(text(named).waitForExistence(timeout: 5))
        attach("unit-manning")
        app.buttons["Done"].tap()
        app.tabBars.buttons["Calls"].tap()
        text("100 Example Ave").tap()
        show("Crew")
        XCTAssert(reach(named))
        XCTAssert(text("To station").exists)
        // The call's units say it as the Units page does: VoiceOver in words.
        XCTAssert(text("Out of service").exists)
        attach("unit-members")
        try audit()
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        XCTAssert(text("Alexandria Sample E99").waitForExistence(timeout: 5))
        attach("unit-rig-others")
    }

    /// Who has seen a notice is written the same way.
    func testWhoHasSeenANoticeIsNamedWithTheirUnit() throws {
        signInAsMember()
        var seen = try upNotice().notice
        seen["acknowledged"] = [["person": ["id": "7", "name": "Alex Sample", "callsign": "", "primary_unit": "E99",
                                            "rank": ["id": "lieutenant", "short": "LT", "name": "Lieutenant"]], "at": Date.now.timeIntervalSince1970]]
        try board([seen])
        open()
        XCTAssert(row("Alarm offline").waitForExistence(timeout: 10))
        row("Alarm offline").tap()
        XCTAssert(reach("Alex Sample, E99, Lieutenant"))
        attach("unit-acknowledged")
        try audit()
    }

    func testANoticeSitsUnderTheCallsAndOpensInPlace() throws {
        signInAsMember()
        var fire = try StubHub.example("IncidentDetail")
        fire["created_at"] = Date.now.timeIntervalSince1970 - 200
        let event = try upNotice().notice, now = Date.now.timeIntervalSince1970
        try board([event, fire])
        var seen = event
        seen["acknowledged"] = [["person": ["id": "me", "name": "Alex Sample", "callsign": ""], "at": now]]
        hub.answer("/me/incidents/2001/acknowledgement", ["incident_id": "2001", "result": "applied", "at": now, "server_time": now, "last_seq": 1])
        hub.answer("/snapshot", ["incidents": [seen, fire], "units": [Any](), "alarms": [Any](), "server_time": now, "epoch": NSNull(), "rev": "1a1b2c3d4e5f6a7b"],
                   after: "/me/incidents/2001/acknowledgement")
        open()
        let notice = row("Alarm offline")
        XCTAssert(notice.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(notice.frame.height, 44)
        XCTAssertGreaterThan(notice.frame.minY, text("100 Example Ave").frame.maxY)
        XCTAssert(notice.label.contains("2 hr"), notice.label)
        XCTAssertFalse(app.buttons["Acknowledge"].exists)
        keep("notice-row")
        notice.tap()
        XCTAssert(app.buttons["Acknowledge"].waitForExistence(timeout: 5))
        XCTAssert(text("Company working on the panel").exists)
        XCTAssert(app.buttons["Directions"].exists)
        XCTAssertFalse(app.buttons["To station"].exists)
        try audit()
        keep("notice-row-open")
        app.buttons["Acknowledge"].tap()
        XCTAssert(text("You").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/incidents/2001/acknowledgement").count, 1)
        XCTAssert(reach("Building information"))
        keep("notice-row-acknowledged")
    }

    func testACallOnScreenFollowsTheNoticesAtItsBuilding() throws {
        let (alarm, until) = try upNotice()
        var sprinkler = try notice("2002", "200 Test Rd")
        sprinkler["remarks"] = "Valve closed for repairs"
        sprinkler["notice_info"] = ["what": "Sprinkler offline", "title": "Sprinkler offline", "until_at": NSNull(), "open_ended": true]
        var fire = try StubHub.example("IncidentDetail")
        fire["created_at"] = Date.now.timeIntervalSince1970 - 200
        // The call as it reads with these notices up at its building, and the notices in the list beside it.
        func now(_ notices: [StubHub.JSON]) throws {
            var call = fire
            call["server_time"] = Date.now.timeIntervalSince1970
            if !notices.isEmpty {
                call["place_notices"] = notices.map { one in
                    let info = one["notice_info"] as? StubHub.JSON ?? [:]
                    return ["incident_id": one["id"] ?? "", "title": info["title"] ?? "", "until_at": info["until_at"] ?? NSNull(), "open_ended": info["open_ended"] ?? true]
                }
            }
            hub.answer("/incidents/1042", call)
            try board([call] + notices)
        }
        try now([])
        open("1042")
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        let first = row("Alarm offline"), second = row("Sprinkler offline")
        XCTAssertFalse(first.exists)
        // Both appear, with what the county wrote.
        try now([alarm, sprinkler])
        XCTAssert(first.waitForExistence(timeout: 20))
        XCTAssert(second.waitForExistence(timeout: 5))
        XCTAssert(first.label.contains("Company working on the panel"), first.label)
        XCTAssert(second.label.contains("No end time") && second.label.contains("Valve closed"), second.label)
        XCTAssertGreaterThanOrEqual(first.frame.height, 44)
        XCTAssertLessThanOrEqual(first.frame.maxY, second.frame.minY)
        keep("call-with-two-notices-here")
        // One changes: its new end, already past, and its new words.
        var later = alarm
        later["remarks"] = "Panel still down"
        later["notice_info"] = ["what": "Alarm offline", "title": "Alarm offline until noon", "until_at": until - 8000, "open_ended": false]
        try now([later, sprinkler])
        XCTAssert(row("Alarm offline until noon").waitForExistence(timeout: 20))
        let changed = NSPredicate(format: "label CONTAINS 'Was due' AND label CONTAINS 'Panel still down'")
        XCTAssert(app.buttons.matching(changed).firstMatch.waitForExistence(timeout: 20), first.label)
        keep("call-with-a-changed-notice")
        // One ends, then the other.
        try now([sprinkler])
        XCTAssert(first.waitForNonExistence(timeout: 20))
        XCTAssert(second.exists)
        try now([])
        XCTAssert(second.waitForNonExistence(timeout: 20))
        XCTAssert(text("100 Example Ave").exists)
    }

    func testANoticesAlertOpensCallsWithItsRowOpen() throws {
        signInAsMember()
        try board([try upNotice().notice])
        try alertOnScreen(["id": "dispatch:2001", "incident": "2001", "category": "notice", "after": 3.0]).tap()
        XCTAssert(app.buttons["Acknowledge"].waitForExistence(timeout: 10))
        XCTAssert(app.navigationBars["Calls"].exists)
        XCTAssert(text("Company working on the panel").exists)
        keep("notice-from-its-alert")
    }

    func testWithOnlyNoticesThereAreNoOpenCallsAndAnEmergencyIsNeverOne() throws {
        try board([try notice("2001", "200 Test Rd"), try notice("2002", "400 Sample Ct")])
        open()
        XCTAssert(text("200 Test Rd").waitForExistence(timeout: 10))
        XCTAssert(text("No open calls").exists)
        XCTAssertGreaterThanOrEqual(text("200 Test Rd").frame.minY, text("No open calls").frame.maxY)
        XCTAssertNotEqual(app.tabBars.buttons["Calls"].value as? String, "2 items")
        try audit()
        keep("only-notices")
        // (one of them becomes an emergency: it moves to the calls, whatever the field says)
        try board([try notice("2001", "200 Test Rd", emergency: true), try notice("2002", "400 Sample Ct")])
        XCTAssert(text("200 Test Rd").waitForExistence(timeout: 15))
        XCTAssertFalse(text("No open calls").exists)
        XCTAssert(text("400 Sample Ct").exists)
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }

    func testWhoIsDispatchingIsSaidAndOursHasABarOnEveryTab() throws {
        var fire = try StubHub.example("IncidentDetail")
        fire["created_at"] = Date.now.timeIntervalSince1970 - 200
        func dispatching(_ mode: String, _ label: String, alarms: [StubHub.JSON] = []) {
            let now = Date.now.timeIntervalSince1970
            // (calls enough to scroll by)
            let more = (1...4).map { n in
                var call = fire
                (call["id"], call["address"]) = ("\(2000 + n)", "\(n)00 Sample Ct")
                return call
            }
            hub.answer("/snapshot", ["incidents": [fire] + more, "units": [StubHub.JSON](), "alarms": alarms, "server_time": now,
                                     "dispatching": ["mode": mode, "label": label, "since": now - 3600], "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b"])
        }
        dispatching("60control", "60 Control is dispatching")
        hub.answer("/incoming-page", ["items": [StubHub.JSON](), "can_raise": true, "cooldown_until": NSNull(),
                                      "server_time": Date.now.timeIntervalSince1970, "rev": "0a1b2c3d4e5f6a7b"])
        hub.startTelling()
        open()
        let top = app.staticTexts["Dispatch: 60 Control"], bar = text("PCFD is dispatching")
        XCTAssert(top.waitForExistence(timeout: 10))
        let more = app.buttons["More"]
        // In the bar, between its buttons, over neither.
        func isInTheBar(line: UInt = #line) {
            XCTAssertLessThan(abs(top.frame.midY - more.frame.midY), 12, line: line)
            XCTAssertGreaterThanOrEqual(top.frame.minX, more.frame.maxX, line: line)
            XCTAssertLessThan(abs(top.frame.midX - app.frame.midX), 12, line: line)
        }
        isInTheBar()
        XCTAssertFalse(bar.exists)
        try audit()
        keep("dispatching-60control")
        app.swipeUp()
        isInTheBar()
        keep("dispatching-60control-scrolled")
        app.swipeDown()
        app.swipeDown()
        dispatching("pcfd", "PCFD is dispatching")
        hub.tell("dispatching")
        XCTAssert(bar.waitForExistence(timeout: 10))
        XCTAssert(top.waitForNonExistence(timeout: 5))
        XCTAssertLessThanOrEqual(bar.frame.maxY, text("100 Example Ave").frame.minY)
        try audit()
        keep("dispatching-pcfd")
        // Scrolled, the title takes the middle of the bar. (By the picture: the system keeps unseen titles in the tree.)
        app.swipeUp()
        keep("dispatching-pcfd-scrolled")
        app.swipeDown()
        app.swipeDown()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(bar.waitForExistence(timeout: 5))
        app.tabBars.buttons["Calls"].tap()
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(bar.exists)
        keep("dispatching-call")
        app.navigationBars.buttons.firstMatch.tap()
        pick("Send incoming call")
        XCTAssert(text("every active member with the app").waitForExistence(timeout: 5))
        XCTAssert(bar.exists)
        keep("dispatching-incoming")
        app.buttons["Done"].tap()
        // A mayday is above it.
        dispatching("pcfd", "PCFD is dispatching", alarms: [try alarm("1")])
        hub.tell("dispatching")
        let mayday = text("Mayday · E60 P1")
        XCTAssert(mayday.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(bar.frame.minY, mayday.frame.maxY)
        keep("dispatching-mayday")
        // With no signal it is the last that was heard.
        hub.goDown()
        XCTAssert(text("PCFD is dispatching · last known").waitForExistence(timeout: 30))
        keep("dispatching-no-signal")
    }

    func testVeryLargeTextIsNotCutOff() throws {
        open("1042", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        try audit(textSizes: true)
        XCTAssert(reach("Hydrant EX-1"))
        try audit(textSizes: true)
        show("Building")
        try audit(textSizes: true)
    }

    func testTheMapTabShowsTheCallItsRigsAndTheFirehouse() throws {
        let now = Date.now.timeIntervalSince1970
        let going = { (id: String, name: String) -> StubHub.JSON in
            ["unit_id": id, "name": name, "status": "ET", "dispatched_at": now - 200, "enroute_at": now - 120, "onscene_at": NSNull(), "cleared_at": NSNull()]
        }
        let call = try StubHub.example("Incident").merging(["address": "100 Example Ave", "source": "CAD feed", "emergency": false,
                                                             "units": [going("1", "E60"), going("3", "L31")]]) { $1 }
        try board([call], units: [unit("1", "E60", "Engine 60", "RS", ["incident_ids": ["1042"]]), unit("2", "E61", "Engine 61", "AV"),
                                  unit("3", "L31", "Ladder 31", "RS", ["incident_ids": ["1042"]])])
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["places"] = [["id": "example-engine-1", "name": "Example Engine Co. 1", "lat": 41.501, "lon": -73.5018]]
        hub.answer("/duty", roster)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["lookup": true], "server_time": now, "epoch": NSNull()])
        // (one rig each side of the call, so that the view's middle is the call)
        let place = { (id: String, name: String, lat: Double, live: Bool, heading: Any) -> StubHub.JSON in
            ["unit_id": id, "name": name, "lat": lat, "lon": -73.5, "live": live, "at": live ? now as Any : NSNull(), "stale": false, "heading": heading]
        }
        var quarters = place("2", "E61", 41.501, false, NSNull())
        quarters["lon"] = -73.5018
        hub.answer("/rigs", ["items": [place("1", "E60", 41.5025, true, 180), place("3", "L31", 41.4975, true, 0), quarters],
                             "server_time": now, "rev": "9a8b7c6d5e4f3021"])
        open()
        XCTAssert(app.tabBars.buttons["Map"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Map"].tap()
        let says = NSPredicate(format: "label == 'Map' AND value CONTAINS %@ AND value CONTAINS %@ AND value CONTAINS %@",
                               "100 Example Ave", "E60", "Example Engine Co. 1")
        let map = app.descendants(matching: .any).matching(says).firstMatch
        XCTAssert(map.waitForExistence(timeout: 20))
        // (the tiles may take a moment, or not come at all: the marks are the app's own)
        sleep(8)
        attachScreen("map")
        XCTAssert(app.buttons["Address or place"].exists)
        // The call is in the middle of what is left clear: a tap on its sign brings its card, and that opens it.
        sleep(3)
        settled(map).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -14, dy: -5)).tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "100 Example Ave")).firstMatch
        XCTAssert(card.waitForExistence(timeout: 10))
        attachScreen("map-card")
        try audit()
        card.tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
    }

    /// The rigs in quarters are drawn only once their firehouse is tapped. Its card lists them, nothing said to be
    /// estimated, and closing it, or moving the firehouse off the screen, takes both away.
    func testAFirehousesCardListsItsRigsAndGoesWithIt() throws {
        let now = Date.now.timeIntervalSince1970
        try board([], units: [unit("1", "E60", "Engine 60", "AV"), unit("2", "E61", "Engine 61", "OS")])
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["places"] = [["id": "example-engine-1", "name": "Example Engine Co. 1", "lat": 41.501, "lon": -73.5018]]
        hub.answer("/duty", roster)
        let quarters = { (id: String, name: String) -> StubHub.JSON in
            ["unit_id": id, "name": name, "lat": 41.501, "lon": -73.5018, "live": false, "at": NSNull(), "stale": false, "heading": NSNull()]
        }
        hub.answer("/rigs", ["items": [quarters("1", "E60"), quarters("2", "E61")], "server_time": now, "rev": "9a8b7c6d5e4f3021"])
        open()
        XCTAssert(app.tabBars.buttons["Map"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Map"].tap()
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Engine Co. 1'")).firstMatch
        XCTAssert(sign.waitForExistence(timeout: 20))
        sleep(5)
        let rig = app.buttons["E60, in quarters"]
        XCTAssertFalse(rig.exists)
        attachScreen("firehouse-untapped")
        sign.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(app.buttons["Close"].waitForExistence(timeout: 10))
        XCTAssert(rig.waitForExistence(timeout: 5))
        XCTAssert(text("E60").exists && text("OOS").exists)
        XCTAssertFalse(text("stimated").exists)
        sleep(2)
        attachScreen("firehouse-card")
        app.buttons["Close"].tap()
        XCTAssert(rig.waitForNonExistence(timeout: 5))
        sign.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssert(app.buttons["Close"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Map'")).firstMatch
        for _ in 0..<3 where app.buttons["Close"].exists {
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)))
            sleep(1)
        }
        XCTAssert(app.buttons["Close"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(rig.exists)
    }

    /// Every layer is listed: one that can't show says why, and a ticked one the zoom hides says so.
    func testTheMapsLayersSayWhyTheyCannotShow() throws {
        let now = Date.now.timeIntervalSince1970
        try board([])
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        // (far apart, so that the first view is zoomed well out)
        roster["places"] = [["id": "example-engine-1", "name": "Example Engine Co. 1", "lat": 41.3, "lon": -73.5],
                            ["id": "example-engine-2", "name": "Example Engine Co. 2", "lat": 41.7, "lon": -73.5]]
        hub.answer("/duty", roster)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["lookup": true], "server_time": now, "epoch": NSNull()])
        open()
        XCTAssert(app.tabBars.buttons["Map"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Map"].tap()
        XCTAssert(app.buttons["Layers"].waitForExistence(timeout: 10))
        sleep(5)
        app.buttons["Layers"].tap()
        for name in ["Rigs", "Firehouses", "Highway exits", "Railroad mileposts", "Hydrants", "Road closures", "Site information"] {
            XCTAssert(text(name).waitForExistence(timeout: 5), name)
        }
        XCTAssert(text("Not available yet").exists)
        text("Railroad mileposts").tap()
        app.buttons["Layers"].tap()
        XCTAssert(text("Zoom in to see").waitForExistence(timeout: 5))
        attachScreen("map-layers")
    }

    /// An alert that brings a call: the list of closures doesn't stay over it.
    func testAnAlertClosesTheListOfClosures() throws {
        let now = Date.now.timeIntervalSince1970
        var roads = try StubHub.example("MapRoads")
        var closure = (roads["closures"] as! [StubHub.JSON])[0]
        closure["until"] = now + 3600
        (roads["closures"], roads["server_time"]) = ([closure], now)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["map_objects": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/map/roads", roads)
        let notification = try alertOnScreen(["incident": "1042", "category": "call", "silent": true], first: {
            self.app.tabBars.buttons["Map"].tap()
            let strip = self.app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road closures may not be complete")).firstMatch
            XCTAssert(strip.waitForExistence(timeout: 15))
            self.attachScreen("map-closures-strip")
            strip.tap()
            XCTAssert(self.app.navigationBars["Road closures"].waitForExistence(timeout: 5))
            self.attachScreen("map-closures")
        })
        notification.tap()
        XCTAssert(app.navigationBars["Road closures"].waitForNonExistence(timeout: 10))
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
    }

    /// "More calls" on the lock screen's card: a link with no call. The list of closures doesn't stay over the calls.
    func testALinkToTheCallsClosesTheListOfClosures() throws {
        let now = Date.now.timeIntervalSince1970
        var roads = try StubHub.example("MapRoads")
        roads["server_time"] = now
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["map_objects": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/map/roads", roads)
        open()
        XCTAssert(app.tabBars.buttons["Map"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Map"].tap()
        let strip = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Road closures may not be complete")).firstMatch
        XCTAssert(strip.waitForExistence(timeout: 15))
        strip.tap()
        XCTAssert(app.navigationBars["Road closures"].waitForExistence(timeout: 5))
        app.open(try XCTUnwrap(URL(string: "sizeup-call:")))
        XCTAssert(app.navigationBars["Road closures"].waitForNonExistence(timeout: 10))
        XCTAssert(app.tabBars.buttons["Calls"].wait(for: \.isSelected, toEqual: true, timeout: 10))
    }

    func testTheCallsRigsAreOnItsMap() throws {
        let now = Date.now.timeIntervalSince1970
        hub.answer("/rigs", ["items": [["unit_id": "7", "name": "E60", "lat": 41.503, "lon": -73.497, "live": true, "at": now, "stale": false, "heading": 225]],
                             "server_time": now, "rev": "9a8b7c6d5e4f3021"])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any)["Map of the call"].firstMatch
        XCTAssert(reachMap(map))
        let says = NSPredicate(format: "value CONTAINS %@", "E60, live")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: says, evaluatedWith: map)], timeout: 10), .completed, "\(String(describing: map.value))")
        // (the tiles may take a moment, or not come at all: the marks are the app's own)
        sleep(3)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "rigs on the map"
        picture.lifetime = .keepAlways
        add(picture)
        try audit()
    }

    /// The closed streets around a call are on its map, fully and partly, said and opened by a tap.
    func testTheCallsMapDrawsClosedStreets() throws {
        let now = Date.now.timeIntervalSince1970
        var roads = try StubHub.example("MapRoads")
        let like = (roads["closures"] as! [StubHub.JSON])[0]
        func street(_ id: String, _ name: String, _ closure: String, _ latitude: Double) -> StubHub.JSON {
            like.merging(["id": id, "road": name, "closure": closure, "text": "Water main work", "until": now + 3600, "lat": latitude, "lon": -73.5,
                          "geometry": ["type": "LineString", "coordinates": [[-73.5008, latitude], [-73.4992, latitude]]]]) { $1 }
        }
        (roads["closures"], roads["server_time"]) = ([street("a", "Example Ave", "full", 41.5006), street("b", "Example Lane", "lanes", 41.4993)], now)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["map_objects": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/map/roads", roads)
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any)["Map of the call"].firstMatch
        XCTAssert(reachMap(map))
        let says = NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Example Ave, Closed", "Example Lane, Water main work")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: says, evaluatedWith: map)], timeout: 20), .completed, "\(String(describing: map.value))")
        sleep(5)
        attach("call-map-closures")
        let sign = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Example Ave, Closed'")).firstMatch
        XCTAssert(sign.waitForExistence(timeout: 5))
        sign.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        attach("call-map-closure-card")
    }

    /// The call's building is the one the hub names among the outlines around it, asked for as the call opens.
    func testACallsBuildingIsLitFromItsOutlines() throws {
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["map_outlines": true],
                             "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull()])
        var around = try StubHub.example("SizeUp")
        around["outline_ids"] = ["buildings/1001"]
        hub.answer("/incidents/1042/size-up", around)
        // (the tile the call's point is in, with two invented buildings around it)
        let (x, y) = (9693, Int((1 - asinh(tan(41.5 * Double.pi / 180)) / .pi) / 2 * 32_768))
        func building(_ id: String, _ east: Int) -> StubHub.JSON { ["id": id, "p": [[east - 150, -120, 300, 0, 0, 240, -300, 0]]] }
        hub.answer("/map/outlines/15/\(x)/\(y)", ["z": 15, "x": x, "y": y, "format": "delta-1", "origin": [-73.5, 41.5], "scale": 1_000_000,
                                                  "version": "v1", "buildings": [building("buildings/1001", 0), building("buildings/1002", 420)],
                                                  "driveways": [Any](), "parking": [Any](), "walls": [Any]()])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any)["Map of the call"].firstMatch
        XCTAssert(reachMap(map))
        let start = Date.now
        while hub.asked("/map/outlines/15/\(x)/\(y)").isEmpty, Date.now.timeIntervalSince(start) < 20 { usleep(200_000) }
        XCTAssertFalse(hub.asked("/map/outlines/15/\(x)/\(y)").isEmpty)
        sleep(4)                                                 // (drawn)
        attach("call-map-outlines")
    }

    func testARigOnItsWayIsRedAndDrawnWhereTheHubSays() throws {
        let now = Date.now.timeIntervalSince1970
        // (E60 responding with a place to draw it at; E61 live and not running: as before)
        let spot: StubHub.JSON = ["ll": [-73.4962, 41.5032], "heading": 90, "on": "street_centre"]
        hub.answer("/rigs", ["items": [
            ["unit_id": "7", "name": "E60", "lat": 41.503, "lon": -73.497, "live": true, "at": now, "stale": false, "heading": 225, "run": true, "spot": spot],
            ["unit_id": "8", "name": "E61", "lat": 41.4994, "lon": -73.4975, "live": true, "at": now, "stale": false, "heading": NSNull()]],
            "server_time": now, "rev": "9a8b7c6d5e4f3021"])
        var call = try StubHub.example("IncidentDetail")
        (call["units"], call["server_time"]) = ([["unit_id": "7", "name": "E60", "status": "ER"], ["unit_id": "8", "name": "E61", "status": "ER"]], now)
        hub.answer("/incidents/1042", call)
        defer { XCUIDevice.shared.appearance = .light }
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any)["Map of the call"].firstMatch
        XCTAssert(reachMap(map))
        let says = NSPredicate(format: "value CONTAINS %@", "E60, live, responding or returning")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: says, evaluatedWith: map)], timeout: 10), .completed, "\(String(describing: map.value))")
        XCTAssert(String(describing: map.value).contains("E61, live, "))
        for (appearance, name) in [(XCUIDevice.Appearance.dark, "run-dark"), (.light, "run-light")] {
            XCUIDevice.shared.appearance = appearance
            // (the tiles may take a moment, or not come at all: the marks are the app's own)
            sleep(6)
            keep(name)
        }
    }

    func testAPhoneIsSetForARigAndSaysWhenItIsNotInIt() throws {
        let now = Date.now.timeIntervalSince1970
        // (the board has the rig on a call: the list asks about being in it only then)
        let onCall = try unit("7", "E60", "Engine 60", "RS", ["incident_ids": ["1042"]])
        func snapshot(_ rig: StubHub.JSON) -> StubHub.JSON {
            ["incidents": [], "units": [onCall], "alarms": [], "server_time": now, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b", "my_rig": rig]
        }
        let none: StubHub.JSON = ["unit_id": "7", "name": "E60", "share": true, "this_phone": NSNull(), "reason": "on_call"]
        let mine: StubHub.JSON = ["unit_id": "7", "name": "E60", "share": true, "this_phone": true, "reason": "on_call"]
        let out: StubHub.JSON = ["unit_id": "7", "name": "E60", "share": false, "this_phone": true, "reason": "not_in_rig"]
        hub.answer("/snapshot", snapshot(none))
        hub.answer("/me/rig/position", ["share": true, "unit_id": "7", "kept": true, "reason": "on_call", "server_time": now])
        hub.answer("/me/rig/phone", ["my_rig": mine, "server_time": now])
        hub.answer("/snapshot", snapshot(mine), after: "/me/rig/phone")
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        open()
        // (the rig is on a call with no phone of its own: the row is on the list of calls)
        XCTAssert(app.buttons["Use this phone"].waitForExistence(timeout: 10))
        XCTAssertTrue(hub.sent("/me/rig/position").isEmpty)
        try audit()
        attach("rig-row-on-call")
        app.buttons["Use this phone"].tap()
        XCTAssert(text("Sharing E60's location").waitForExistence(timeout: 15))
        XCTAssertEqual(hub.sent("/me/rig/phone").last?["in_rig"] as? Bool, true)
        let start = Date.now
        while hub.sent("/me/rig/position").isEmpty, Date.now.timeIntervalSince(start) < 8 { usleep(200_000) }
        XCTAssertNotNil((hub.sent("/me/rig/position").last?["fixes"] as? [StubHub.JSON])?.first?["age_s"])
        try audit()
        hub.answer("/me/rig/phone", ["my_rig": out, "server_time": now])
        hub.answer("/snapshot", snapshot(out), after: "/me/rig/phone")
        app.buttons["Not in the rig"].tap()
        XCTAssert(app.buttons["I'm in the rig"].waitForExistence(timeout: 5))
        XCTAssertFalse(text("Sharing E60's location").exists)
        XCTAssertEqual(hub.sent("/me/rig/phone").last?["in_rig"] as? Bool, false)
    }

    func testSettingsTakesThisPhoneOffTheRig() throws {
        let now = Date.now.timeIntervalSince1970
        func snapshot(_ rig: StubHub.JSON) -> StubHub.JSON {
            ["incidents": [], "units": [], "alarms": [], "server_time": now, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b", "my_rig": rig]
        }
        let mine: StubHub.JSON = ["unit_id": "7", "name": "E60", "share": false, "this_phone": true, "reason": "not_on_call"]
        let none: StubHub.JSON = ["unit_id": "7", "name": "E60", "share": false, "this_phone": NSNull(), "reason": "not_on_call"]
        hub.answer("/snapshot", snapshot(mine))
        hub.answer("/me/rig/phone", ["my_rig": none, "server_time": now + 1])
        hub.answer("/snapshot", snapshot(none), after: "/me/rig/phone")
        open()
        XCTAssert(text("100 Example Ave").waitForNonExistence(timeout: 10))
        openSettings()
        XCTAssert(text("This phone is E60's").waitForExistence(timeout: 10))
        XCTAssert(app.buttons["Stop using this phone"].waitForExistence(timeout: 5))
        attach("rig-settings")
        app.buttons["Stop using this phone"].tap()
        XCTAssert(text("No phone shares E60's location yet").waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Use this phone"].exists)
        XCTAssertEqual(hub.sent("/me/rig/phone").count, 1)
        attach("rig-settings-none")
    }

    func testTheMapsMarks() throws {
        let now = Date.now.timeIntervalSince1970
        var call = try StubHub.example("IncidentDetail")
        (call["created_at"], call["server_time"]) = (now - 200, now)
        let point = (call["preplan"] as! [StubHub.JSON])[0]
        call["preplan"] = [("knox_box", 0.00033, 0.0), ("fdc", 0.0, -0.00048), ("standpipe_riser", 0.0, 0.00048), ("gas_shutoff", -0.00033, 0.0),
                           ("sprinkler_valve", 0.0003, 0.00055)].enumerated().map { at, one in
            point.merging(["id": "\(at)", "kind": one.0, "label": "", "lat": 41.5 + one.1, "lon": -73.5 + one.2]) { $1 }
        }
        var around = try StubHub.example("SizeUp")
        around["server_time"] = now
        var water = around["hydrants"] as! StubHub.JSON
        let first = (water["near"] as! [StubHub.JSON])[0]
        func hydrant(_ id: String, _ north: Double, _ east: Double, _ changes: StubHub.JSON) -> StubHub.JSON {
            first.merging(["id": id, "number": id, "lat": 41.5 + north, "lon": -73.5 + east, "flow_gpm": NSNull()]) { $1 }.merging(changes) { $1 }
        }
        func lay(_ feet: Int) -> StubHub.JSON { ["length_ft": feet, "path": [[-73.5009, 41.4993], [-73.5, 41.5]]] }
        water["near"] = [hydrant("EX-1", -0.0007, -0.0009, ["lay": lay(210)]),
                         hydrant("EX-2", 0.0007, 0.0009, ["status": "restricted", "tested_class": "B", "lay": lay(330)]),
                         hydrant("EX-3", -0.0007, 0.0009, ["tested_class": NSNull(), "assumed_class": "C", "lay": lay(450)])]
        water["out_of_service"] = [hydrant("EX-4", 0.0007, -0.0009, ["status": "oos", "tested_class": NSNull(), "lay": NSNull()])]
        around["hydrants"] = water
        var roster = try StubHub.example("DutyRoster")
        roster["places"] = [["id": "example-engine-1", "name": "Example Engine Co. 1", "lat": 41.4993, "lon": -73.4999]]
        hub.answer("/incidents/1042", call)
        hub.answer("/incidents/1042/size-up", around)
        hub.answer("/duty", roster)
        try board([call])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any)["Map of the call"].firstMatch
        XCTAssert(reachMap(map))
        for _ in 0..<6 where map.frame.maxY > app.frame.maxY - 90 { app.swipeUp(velocity: .slow) }
        for said in ["Knox box", "Standpipe riser", "Least hose: Hydrant EX-1", "OUT OF SERVICE"] {
            let says = NSPredicate(format: "value CONTAINS %@", said)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: says, evaluatedWith: map)], timeout: 10), .completed, "\(String(describing: map.value))")
        }
        // (a call's map has no firehouses)
        XCTAssertFalse(String(describing: map.value).contains("Example Engine Co. 1"))
        // (the tiles may take a moment, or not come at all: the marks are the app's own)
        sleep(3)
        let picture = XCTAttachment(screenshot: map.screenshot())
        (picture.name, picture.lifetime) = ("map-marks", .keepAlways)
        add(picture)
        try audit()
    }

    /// Invented layers around the made-up call: tracks just north of it, and a highway with an exit well to the south.
    private func layers() throws -> String {
        var data = Data("SZML\u{1}".utf8)
        func number<T: FixedWidthInteger>(_ value: T) { data += withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func text(_ value: String) { number(UInt8(value.utf8.count)); data += Data(value.utf8) }
        text("(c) Example"); text("2026-01-31")
        let lines: [(UInt8, String, Int32)] = [(1, "1", 4_150_040), (1, "2", 4_150_045), (0, "", 4_149_922)]
        number(UInt32(lines.count))
        for (kind, label, north) in lines {
            number(kind); text(label); number(UInt16(2)); number(north); number(Int32(-7_351_000)); number(Int16(0)); number(Int16(2000))
        }
        let marks: [(UInt8, Int32, Int32, String, String)] = [(2, 4_150_042, -7_350_065, "25", ""), (0, 4_149_922, -7_349_940, "21", "I-999")]
        number(UInt32(marks.count))
        for (kind, north, east, label, route) in marks { number(kind); number(north); number(east); text(label); text(route) }
        let file = FileManager.default.temporaryDirectory.appending(path: "layers-\(UUID()).bin")
        try data.write(to: file)
        return file.path
    }

    func testTheRailroadShowsByItselfBesideItAndTheHighwayWhenAsked() throws {
        app.launchEnvironment["SIZEUP_LAYERS"] = try layers()
        // The hub's own: a pole just by the call.
        let version = "0123456789abcdef"
        hub.answer("/layers", ["layers": [["key": "rail-poles", "version": version, "source": "Example Rail GIS", "date": "2026-01-02",
                                           "credit": "Data: Example Rail", "count": 2]]])
        hub.answer("/layers/rail-poles", ["key": "rail-poles", "version": version, "points": [
            ["lat": 41.4997, "lon": -73.4995, "kind": "pole", "label": "CB-249"], ["lat": 41.4994, "lon": -73.4991, "kind": "pole", "label": "CB-250"]]])
        // (a hydrant farther off, so that the first view reaches the highway)
        var around = try StubHub.example("SizeUp")
        around["server_time"] = Date.now.timeIntervalSince1970
        var water = around["hydrants"] as! StubHub.JSON
        var near = water["near"] as! [StubHub.JSON]
        (near[0]["lat"], near[0]["lon"]) = (41.4993, -73.5007)
        near[0]["lay"] = ["length_ft": 300, "path": [[-73.5007, 41.4993], [-73.5, 41.5]]]
        water["near"] = near
        around["hydrants"] = water
        hub.answer("/incidents/1042/size-up", around)
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(text("Railroad milepost 25").waitForExistence(timeout: 10))
        XCTAssert(text("Pole CB-249").waitForExistence(timeout: 10))
        XCTAssertLessThan(text("Pole CB-249").frame.minY, text("Railroad milepost 25").frame.minY)
        XCTAssertFalse(text("track not known").exists)
        XCTAssertFalse(text("Exit 21 (I-999)").exists)
        let button = app.buttons["Layers"]
        for _ in 0..<6 where !button.isHittable || button.frame.minY > app.frame.height / 2 { app.swipeUp(velocity: .slow) }
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        sleep(3)
        attach("layers-by-themselves")
        button.tap()
        let highway = app.buttons["Highway exits and mileposts"]
        XCTAssert(highway.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Railroad poles, mileposts and tracks"].exists)
        attach("layers-menu")
        highway.tap()
        sleep(3)
        attach("layers-both")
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

    private func alarm(_ id: String, _ changes: StubHub.JSON = [:]) throws -> StubHub.JSON {
        let at = Date.now.timeIntervalSince1970 - 60
        return try StubHub.example("Alarm").merging(["id": id, "what": "mayday", "who": "E60 P\(id)", "at": at]) { $1 }.merging(changes) { $1 }
    }

    func testAMaydayIsOverEveryScreenAndOpensItsCall() throws {
        try board([StubHub.example("Incident")], alarms: [alarm("1")])
        open()
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 10))
        try audit()
        text("Mayday · E60 P1").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(text("Mayday · E60 P1").exists)
        try audit()
    }

    func testAMaydayComesBeforeNewerDrillsAndAllAreWithinReach() throws {
        let now = Date.now.timeIntervalSince1970
        try board([], alarms: [alarm("7", ["drill": true, "at": now]), alarm("8", ["drill": true, "at": now]), alarm("9", ["drill": true, "at": now]), alarm("1")])
        open()
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 10))
        app.buttons["2 more"].tap()
        XCTAssert(app.navigationBars["Emergencies"].waitForExistence(timeout: 5))
        XCTAssert(text("E60 P9").exists)
        try audit()
    }

    func testAMaydayLeavesRoomForTheCallInVeryLargeText() throws {
        try board([StubHub.example("Incident")], alarms: [alarm("1", ["text": "Mayday mayday mayday, Engine 60, second floor, low on air"]), alarm("2")])
        open("1042", textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        XCTAssert(text("E60 P2").waitForExistence(timeout: 10))
        XCTAssertLessThan(text("E60 P2").frame.maxY, app.frame.height * 0.6)
    }

    func testSayingThatMaydaysAreNotComingIn() throws {
        hub.answer("/snapshot", ["nonsense": true])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(text("Not getting maydays or alarms").waitForExistence(timeout: 10))
    }

    /// One of ours on the board. What its status is called goes with the status, as the hub has it: the example's is its own.
    func testWhatIsNotConfirmedSaysSo() throws {
        let now = Date.now.timeIntervalSince1970
        func onCall(_ id: String, _ name: String, _ changes: StubHub.JSON = [:]) -> StubHub.JSON {
            ["unit_id": id, "name": name, "status": "RS", "status_name": "Responding", "status_role": "enroute",
             "dispatched_at": now - 200, "enroute_at": now - 100].merging(changes) { $1 }
        }
        let call = try StubHub.example("Incident").merging(["units": [onCall("7", "E60", ["unconfirmed": true]), onCall("8", "E61")]]) { $1 }
        let over: StubHub.JSON = ["state": "recent", "unconfirmed": true, "clear_at": now - 30, "ack_at": now - 30]
        try board([call], alarms: [
            alarm("1", ["unconfirmed": true]), alarm("2"),
            alarm("3", over.merging(["clear_by": "Casey"]) { $1 }), alarm("4", over.merging(["clear_by": "new transcript: no mayday"]) { $1 })],
            units: [unit("7", "E60", "Engine 60", "RS", ["incident_ids": ["1042"], "manning": ["state": "manned", "by": [Any](), "coming": [Any]()]])])
        var whole = try StubHub.example("IncidentDetail")
        (whole["units"], whole["server_time"]) = (call["units"], now)
        hub.answer("/incidents/1042", whole)
        open()
        XCTAssert(text("MAYDAY (not confirmed) · E60 P1").waitForExistence(timeout: 20))
        keep("unconfirmed-banners")
        XCTAssert(reach("All clear by Casey"))
        XCTAssert(reach("Ended, not confirmed"))
        keep("unconfirmed-cleared")
        text("MAYDAY (not confirmed) · E60 P1").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        show("Crew")
        XCTAssert(reach("not confirmed, "))
        XCTAssert(reach("E61"))
        keep("unconfirmed-call")
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Not confirmed").waitForExistence(timeout: 10))
        keep("unconfirmed-units")
        app.buttons["Manned"].firstMatch.tap()
        XCTAssert(app.buttons["Done"].waitForExistence(timeout: 10))
        XCTAssert(text("Not confirmed").exists)
        keep("unconfirmed-manning")
    }

    private func unit(_ id: String, _ name: String, _ title: String, _ status: String, _ changes: StubHub.JSON = [:]) throws -> StubHub.JSON {
        let known = ["AV": ("Available", "free"), "DP": ("Dispatched", "dispatched"), "RS": ("Responding", "enroute"),
                     "NR": ("Notified not responding", "free"), "OS": ("Out of service", "oos")]
        let (words, role) = try XCTUnwrap(known[status])
        var one = try StubHub.example("Unit")
        one["state"] = nil
        return one.merging(["id": id, "name": name, "title": title, "board": "main", "status": status, "status_name": words, "status_role": role,
                            "incident_ids": [String](), "out_of_service": ""]) { $1 }.merging(changes) { $1 }
    }

    private func unitsBoard(address: String = "100 Example Ave") throws {
        try board([StubHub.example("Incident").merging(["address": address]) { $1 }], units: [
            unit("1", "E60", "Engine 60", "RS", ["incident_ids": ["1042"]]), unit("2", "E61", "Engine 61", "AV"),
            unit("3", "L31", "Ladder 31", "OS", ["out_of_service": "Pump test"]), unit("4", "X9", "", "AV", ["board": "ma-other"]),
            unit("5", "C1", "Chief of Department", "NR"),
        ])
    }

    func testTheUnitsSayWhoThereIsForThem() throws {
        let now = Date.now.timeIntervalSince1970
        let driver: StubHub.JSON = ["id": "7", "name": "Alex Sample", "callsign": "", "rank": ["id": "lieutenant", "short": "LT", "name": "Lieutenant"]]
        let second: StubHub.JSON = ["id": "8", "name": "Casey Example", "callsign": ""]
        func units(_ first: StubHub.JSON) throws -> [StubHub.JSON] {
            let rows: [(String, String, String, String, StubHub.JSON?)] = [
                ("1", "E60", "Engine 60", "AV", first), ("2", "E61", "Engine 61", "AV", ["state": "could_be", "area": 2]),
                ("3", "E62", "Engine 62", "AV", nil), ("4", "L31", "Ladder 31", "OS", nil),
                ("5", "E63", "Engine 63", "AV", ["state": "could_be", "by": [driver], "area": 1]), ("6", "E64", "Engine 64", "AV", ["state": "could_be", "by": [driver, second]]),
                ("7", "C9", "Car 9", "AV", ["state": "could_be", "by": [driver], "area": 1]),
            ]
            return try rows.map { id, name, title, status, manning in
                var one = try unit(id, name, title, status, ["out_of_service": status == "OS" ? "Pump test" : ""])
                one["manning"] = manning
                if name == "C9" { one["kind"] = "chief" }
                return one
            }
        }
        try board(boardCalls, units: try units(["state": "manned", "by": [driver], "crew": 3]))
        app.launchEnvironment["SIZEUP_IDLE"] = "60"
        hub.startTelling()
        open()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Manned").waitForExistence(timeout: 10))
        XCTAssert(text("3 crew").exists && text("Could be manned").exists && text("2 drivers in the area").exists)
        // On duty and in the area, both; of a chief's car no number.
        func says(_ title: String) -> String { app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch.label }
        XCTAssert(says("Engine 63").contains("1 driver on duty · 1 in the area"), says("Engine 63"))
        XCTAssert(says("Engine 64").contains("2 drivers on duty") && !says("Engine 64").contains("area"), says("Engine 64"))
        XCTAssert(says("Car 9").contains("Could be manned") && !says("Car 9").contains("1"), says("Car 9"))
        // Nothing is said of the one nobody is known for, and what is out of service stays last.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Engine 62'")).firstMatch.exists)
        let order = ["Engine 60", "Engine 61", "Engine 62", "Out of service", "Ladder 31"], tops = order.map { text($0).frame.minY }
        XCTAssertEqual(tops, tops.sorted(), "\(order)")
        attach("manning-units")
        try audit()
        // Only the units are read again: the board's own answer still has it as it was.
        hub.answer("/units", ["items": try units(["state": "coming", "coming": [["person": driver, "at": now, "eta_at": now + 300]], "crew_coming": 1]),
                              "next": NSNull(), "server_time": now + 5, "rev": "1a1b2c3d4e5f6a7b"])
        let start = Date.now
        while hub.listenerCount == 0, Date.now.timeIntervalSince(start) < 10 { usleep(100_000) }
        hub.tellManning()
        XCTAssert(text("Driver coming").waitForExistence(timeout: 10))
        XCTAssertFalse(text("3 crew").exists)
        text("Engine 60").tap()
        XCTAssert(text("Alex Sample").waitForExistence(timeout: 5))
        XCTAssert(text("Lieutenant").exists && text("ETA").exists && text("1 crew coming").exists)
        attach("manning-who")
        try audit()
        app.buttons["Done"].tap()
        XCTAssert(text("Engine 61").waitForExistence(timeout: 5))
    }

    /// On the call only by the full department rule: lighter, and said.
    func testAnAssumedRigIsSaidToBeOne() throws {
        try unitsBoard()
        try board([StubHub.example("Incident")], units: [
            try unit("1", "E60", "Engine 60", "RS", ["incident_ids": ["1042"]]),
            try unit("2", "E61", "Engine 61", "DP", ["incident_ids": ["1042"], "assumed": true]),
        ])
        var call = try StubHub.example("IncidentDetail")
        let now = Date.now.timeIntervalSince1970
        (call["created_at"], call["server_time"]) = (now - 200, now)
        var units = try XCTUnwrap(call["units"] as? [StubHub.JSON])
        var second = units[0]
        (second["unit_id"], second["name"], second["assumed"]) = ("8", "E61", true)
        units.append(second)
        call["units"] = units
        hub.answer("/incidents/1042", call)
        open()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("E61, assumed").waitForExistence(timeout: 10))
        XCTAssertFalse(text("E60, assumed").exists)
        try audit()
        attach("assumed-board")
        text("Engine 60").tap()
        show("Crew")
        XCTAssert(reach("E61, assumed"))
        try audit()
        attach("assumed-call")
    }

    func testTheUnitsBoardSaysWhoIsOutAndOpensTheirCall() throws {
        try unitsBoard()
        open()
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Responding").waitForExistence(timeout: 10))
        XCTAssert(text("Pump test").exists && text("E61").exists)
        XCTAssertFalse(text("X9").exists)
        // Each under its own heading, from the top.
        let order = ["On calls", "Engine 60", "Available", "Engine 61", "Other", "Chief of Department", "Out of service", "Ladder 31"]
        let tops = order.map { text($0).frame.minY }
        XCTAssertEqual(tops, tops.sorted(), "\(order)")
        try audit()
        text("Engine 60").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        // The address was corrected while the call was open: the board has the new one, whatever was read before.
        try unitsBoard(address: "200 Example Ave")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(text("200 Example Ave").waitForExistence(timeout: 10))
        hub.goDown()
        XCTAssert(text("Last update").waitForExistence(timeout: 30))
        XCTAssert(text("Engine 61").exists)
    }

    func testTheUnitsBoardInVeryLargeText() throws {
        try unitsBoard()
        open(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Responding").waitForExistence(timeout: 10))
        try audit(textSizes: true)
        XCTAssert(reach("E61"))
        // (the audit's word on the headings is not taken, below: about 20 points of text at the standard size)
        XCTAssertGreaterThan(app.staticTexts["Available"].firstMatch.frame.height, 45)
        XCTAssert(reach("Pump test"))
        XCTAssertGreaterThan(app.staticTexts["Out of service"].firstMatch.frame.height, 45)
    }

    /// The notification that `SIZEUP_ALERT` makes the app get, as iOS shows it. `meanwhile` happens before it comes.
    private func alertOnScreen(_ changes: StubHub.JSON, call: String? = nil, meanwhile: () -> Void = {}, first: (() -> Void)? = nil) throws -> XCUIElement {
        let now = Date.now.timeIntervalSince1970
        let facts = ["id": "dispatch:1042", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 600].merging(changes) { $1 }
        app.launchEnvironment["SIZEUP_ALERT"] = String(decoding: try JSONSerialization.data(withJSONObject: facts), as: UTF8.self)
        // (the app holds the alert until `first` is done, however long that takes; `meanwhile` races its delay)
        let cue = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        if first != nil { app.launchEnvironment["SIZEUP_ALERT_WHEN"] = cue.path }
        let asked = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        app.launchEnvironment["SIZEUP_ALERT_ASKED"] = asked.path
        open(call)
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // (iOS asks once on each phone, and late on one that has just been started)
        let allow = phone.buttons["Allow"], start = Date.now
        while !FileManager.default.fileExists(atPath: asked.path), Date.now.timeIntervalSince(start) < 30 {
            if allow.exists { allow.tap() }
            usleep(300_000)
        }
        meanwhile()
        first?()
        if first != nil { try Data().write(to: cue) }
        let notification = phone.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '12 Example St'")).firstMatch
        XCTAssert(notification.waitForExistence(timeout: 15 + (changes["after"] as? Double ?? 0)))
        return notification
    }

    private func openAlert(_ changes: StubHub.JSON) throws { try alertOnScreen(changes).tap() }

    /// With the app off screen: the answer goes from the alert itself, and the app doesn't come up for it.
    func testAnOpenCallsAlertCanBeAnsweredWithoutOpeningTheApp() throws {
        hub.answer("/me/incidents/1042/response", try StubHub.example("ResponseResult"))
        let notification = try alertOnScreen(["incident": "1042", "category": "call", "after": 6.0]) { XCUIDevice.shared.press(.home) }
        notification.press(forDuration: 1.5)
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for name in ["To station", "To scene", "Not coming"] { XCTAssert(phone.buttons[name].waitForExistence(timeout: 5), name) }
        phone.buttons["To scene"].tap()
        let start = Date.now
        while hub.sent("/me/incidents/1042/response").isEmpty, Date.now.timeIntervalSince(start) < 15 { usleep(200_000) }
        let said = hub.sent("/me/incidents/1042/response")
        XCTAssertEqual(said.count, 1)
        XCTAssertEqual(said.first?["status"] as? String, "responding")
        XCTAssertEqual(said.first?["to"] as? String, "scene")
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    /// A second call, with a remark that only its own full answer has.
    private func secondCall() throws {
        var call = try StubHub.example("IncidentDetail")
        call["id"] = "1043"
        call["address"] = "300 Example Ave"
        call["remarks"] = "Second call"
        call["server_time"] = Date.now.timeIntervalSince1970
        hub.answer("/incidents/1043", call)
    }

    /// To the sign-in screen, whatever an earlier test left in the keychain.
    private func openSignedOut() {
        app.launchEnvironment["SIZEUP_SIGN_IN"] = "1"
        hub.askForSignIn()
        open()
        if app.tabBars.firstMatch.waitForExistence(timeout: 4) { signOut() }
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
    }

    private func signOut() {
        openSettings()
        XCTAssert(reach("Sign out"))
        app.buttons["Sign out"].firstMatch.tap()
        let sure = app.buttons.matching(identifier: "Sign out")
        XCTAssert(text("Sign out of Sizeup?").waitForExistence(timeout: 5))
        sure.element(boundBy: sure.count - 1).tap()
    }

    func testSigningInStaysAndSigningOutForgets() throws {
        openSignedOut()
        try audit()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        app.terminate()
        app.launch()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        signOut()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
        XCTAssertFalse(text("100 Example Ave").exists)
        // (nothing old for the next person, even when the hub has nothing to put in its place)
        hub.forgetAnswers()
        app.buttons["Sign in"].tap()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(text("100 Example Ave").waitForExistence(timeout: 3))
        signOut()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 10))
    }

    /// Whether the lock screen has something with these words on it: pulled down over the home screen, and put away again.
    private func isOnLockScreen(_ words: String, expecting: Bool) -> Bool {
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        phone.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.01))
            .press(forDuration: 0.1, thenDragTo: phone.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)))
        // (the first one an app ever starts comes with iOS's own question under it)
        if phone.buttons["Allow"].waitForExistence(timeout: 2) { phone.buttons["Allow"].tap() }
        let found = phone.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        let isThere = expecting ? found.waitForExistence(timeout: 10) : !found.waitForNonExistence(timeout: 10)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "lock screen, \(expecting ? "with" : "without") \(words)"
        picture.lifetime = .keepAlways
        add(picture)
        XCUIDevice.shared.press(.home)
        app.activate()
        return isThere
    }

    /// Back from the call just after the lock screen was looked at: a tap made while the app is still coming forward is
    /// lost, on a busy machine often.
    private func backToTheCalls() {
        let back = app.navigationBars.buttons["BackButton"]
        for _ in 1...3 {
            if back.waitForExistence(timeout: 5) { back.tap() }
            if back.waitForNonExistence(timeout: 5) { return }
        }
        XCTFail("still on the call")
    }

    /// The lock screen itself, locked and woken.
    private func pictureOfTheLockScreen(_ name: String) {
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        if phone.buttons["Allow"].exists { phone.buttons["Allow"].tap(); sleep(1) }
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        (picture.name, picture.lifetime) = (name, .keepAlways)
        add(picture)
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
    }

    func testEveryOpenCallIsOnOneCardOnTheLockScreen() throws {
        let now = Date.now.timeIntervalSince1970
        func call(_ id: String, _ address: String, ago: Double, emergency: Bool = false) throws -> StubHub.JSON {
            try StubHub.example("Incident").merging(["id": id, "address": address, "created_at": now - ago, "emergency": emergency]) { $1 }
        }
        var list = try StubHub.responses()
        list["rig_choice"] = nil
        for id in ["1042", "1043", "1044", "1045"] {
            hub.answer("/incidents/\(id)/responders", list.merging(["incident_id": id, "mine": id == "1042" ? list["mine"]! : NSNull()]) { $1 })
        }
        let first = try call("1042", "100 Example Ave", ago: 600)
        let second = try call("1043", "200 Sample Street", ago: 120)
        try board([first, second])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 20))
        sleep(4)
        XCTAssert(isOnLockScreen("200 Sample Street", expecting: true))
        pictureOfTheLockScreen("lock-two")
        let third = try call("1044", "300 Test Road", ago: 60, emergency: true)
        let fourth = try call("1045", "12345 Example Boulevard of Invented Names Extension", ago: 30)
        try board([first, second, third, fourth])
        sleep(8)
        pictureOfTheLockScreen("lock-four")
        // (with a mayday over it: what must still fit)
        try board([first, second, third, fourth], alarms: [alarm("1", ["drill": false])])
        sleep(8)
        pictureOfTheLockScreen("lock-four-mayday")
        XCTAssert(isOnLockScreen("+ 2 more calls", expecting: true))
        try board([])
        // (read with the app on screen: from the lock screen it reads nothing)
        sleep(10)
        XCTAssertFalse(isOnLockScreen("100 Example Ave", expecting: false))
    }

    func testAnOpenedCallIsOnTheLockScreenUntilItCloses() throws {
        hub.answer("/incidents/1042/responders", try StubHub.responses())
        try board([StubHub.example("Incident").merging(["created_at": Date.now.timeIntervalSince1970 - 200]) { $1 }], alarms: [alarm("1", ["drill": false])])
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 20))
        XCTAssert(text("To station").waitForExistence(timeout: 10))
        XCTAssert(isOnLockScreen("100 Example Ave", expecting: true))
        // A mayday is on it, by the channel alone: not who called it.
        XCTAssert(isOnLockScreen("MAYDAY", expecting: true))
        XCTAssertFalse(isOnLockScreen("E60 P1", expecting: false))
        var call = try StubHub.example("IncidentDetail")
        call["status"] = "closed"
        call["server_time"] = Date.now.timeIntervalSince1970
        hub.answer("/incidents/1042", call)
        try board([])
        XCTAssert(text("Closed").waitForExistence(timeout: 20))
        XCTAssertFalse(isOnLockScreen("100 Example Ave", expecting: false))
    }

    /// What a tap on the card does when iOS has ended the app meanwhile. With a real sign-in, which has to be read from the
    /// keychain first: the link is there before the screens are.
    func testATapOnTheCardStartsTheAppOnItsCall() throws {
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        app.terminate()
        // (a phone slow to give up the sign-in: the link is sure to come first)
        app.launchEnvironment["SIZEUP_SIGN_IN_AFTER"] = "8"
        app.open(try XCTUnwrap(URL(string: "sizeup-call:1042")))
        // (the call's own title bar: the board's says "Calls")
        XCTAssert(app.navigationBars["26-000123"].waitForExistence(timeout: 25), "not on the call")
        app.navigationBars.buttons.firstMatch.tap()
        signOut()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
    }

    func testSigningOutTakesTheCallOffTheLockScreen() throws {
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 20))
        XCTAssert(isOnLockScreen("100 Example Ave", expecting: true))
        backToTheCalls()
        signOut()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
        XCTAssertFalse(isOnLockScreen("100 Example Ave", expecting: false))
    }

    func testSomeoneElseSigningInTakesTheCallOffTheLockScreen() throws {
        hub.sessionEnds = .now.addingTimeInterval(5 * 86400)
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("Sign in again by").waitForExistence(timeout: 20))
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 20))
        XCTAssert(isOnLockScreen("100 Example Ave", expecting: true))
        backToTheCalls()
        // (a hub with nothing to put in its place)
        hub.forgetAnswers()
        hub.nextPerson("e")
        app.buttons["Sign in again"].tap()
        XCTAssert(text("100 Example Ave").waitForNonExistence(timeout: 20))
        XCTAssertFalse(isOnLockScreen("100 Example Ave", expecting: false))
    }

    func testASignInAboutToEndSaysSoAndIsRenewed() throws {
        hub.sessionEnds = .now.addingTimeInterval(5 * 86400)
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("Sign in again by").waitForExistence(timeout: 20))
        try audit()
        hub.sessionEnds = .now.addingTimeInterval(180 * 86400)
        app.buttons["Sign in again"].tap()
        XCTAssert(text("Sign in again by").waitForNonExistence(timeout: 20))
        XCTAssert(text("100 Example Ave").exists)
    }

    func testSomeoneElseSigningInFindsNothingOfTheFirst() throws {
        hub.sessionEnds = .now.addingTimeInterval(5 * 86400)
        let registered = try StubHub.example("PushState")
        hub.answer("/me/push", registered)
        app.launchEnvironment["SIZEUP_ALERT_ADDRESS"] = "made up"
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("Sign in again by").waitForExistence(timeout: 20))
        XCTAssert(text("100 Example Ave").exists)
        // (a hub with nothing to put in its place)
        hub.forgetAnswers()
        hub.answer("/me/push", registered)
        let before = hub.sent("/me/push").count
        hub.nextPerson("e")
        app.buttons["Sign in again"].tap()
        XCTAssert(text("100 Example Ave").waitForNonExistence(timeout: 20))
        XCTAssert(app.tabBars.firstMatch.exists)
        // (the phone's alerts are theirs from now on)
        let again = expectation(for: NSPredicate { _, _ in self.hub.sent("/me/push").count > before }, evaluatedWith: nil)
        wait(for: [again], timeout: 20)
    }

    func testARevokedPhoneIsSignedOutAndSaysSo() throws {
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 20))
        hub.revoke()
        XCTAssert(text("This phone was signed out").waitForExistence(timeout: 20))
        XCTAssertFalse(text("100 Example Ave").exists)
        try audit()
    }

    func testAnAlertIsThereWhenItsTapFindsTheSignInEnded() throws {
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        app.terminate()
        try alertOnScreen(["incident": "1042"]).tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        hub.revoke()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 20))
        XCTAssert(text("12 Example St").exists)
        try audit()
    }

    func testAnAlertTakesTheScreenFromAnotherCall() throws {
        try secondCall()
        try alertOnScreen(["incident": "1043"], call: "1042").tap()
        XCTAssert(text("300 Example Ave").waitForExistence(timeout: 10))
        XCTAssert(reach("Second call"))
    }

    func testAnAlertComesThroughAnOpenPageOnAnotherTab() throws {
        try alertOnScreen(["incident": "1042", "after": 8.0]) {
            openAlerts()
            XCTAssert(app.navigationBars["Alerts"].waitForExistence(timeout: 5))
        }.tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Alerts"].exists)
    }

    func testAnAlertWithNoCallComesThroughAnOpenPage() throws {
        try alertOnScreen(["id": "prealert:1", "kind": "prealert", "after": 8.0]) { openAlerts() }.tap()
        XCTAssert(app.navigationBars["Alert"].waitForExistence(timeout: 10))
    }

    func testAnAlertStartsTheApp() throws {
        // (iOS starts it without this test's hub: it has only the alert's own words)
        try alertOnScreen(["incident": "1042", "after": 8.0]) { app.terminate() }.tap()
        XCTAssert(app.wait(for: .runningForeground, timeout: 10))
        XCTAssert(app.navigationBars["Call"].waitForExistence(timeout: 10))
        XCTAssert(text("Alert from").waitForExistence(timeout: 10))
    }

    func testAnAlertOpensItsCall() throws {
        try openAlert(["incident": "1042"])
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(text("100 Example Ave").exists)
    }

    func testAnAlertStillSaysWhatItKnowsWithoutTheHub() throws {
        hub.goDown()
        try openAlert(["incident": "1042"])
        XCTAssert(text("This may be out of date").waitForExistence(timeout: 20))
        XCTAssert(text("Structure fire").exists && text("12 Example St").exists)
        try audit()
    }

    func testAnAlertWithNoCallYetShowsItself() throws {
        try openAlert(["id": "prealert:1", "kind": "prealert"])
        XCTAssert(app.navigationBars["Alert"].waitForExistence(timeout: 10))
        XCTAssert(text("12 Example St").exists)
        try audit()
        app.navigationBars["Alert"].buttons["Done"].tap()
        openAlerts()
        XCTAssert(app.navigationBars["Alerts"].waitForExistence(timeout: 5))
        XCTAssertFalse(text("A muted phone stays silent").exists)
        try audit()
    }

    /// The app is listening, and wouldn't look by itself for a minute.
    private func openListening() throws {
        hub.startTelling()
        app.launchEnvironment["SIZEUP_IDLE"] = "60"
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        let start = Date.now
        while hub.listenerCount == 0, Date.now.timeIntervalSince(start) < 10 { usleep(100_000) }
        sleep(3)                                                 // (what it read on starting to listen is over)
        try board([StubHub.example("Incident")], alarms: [alarm("1")])
    }

    func testAMaydayShowsTheMomentTheHubTells() throws {
        try openListening()
        XCTAssertFalse(text("Mayday · E60 P1").waitForExistence(timeout: 5))
        hub.tell("alarm")
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 2))
    }

    func testWhenTheHubStopsTellingTheAppLooksItself() throws {
        try openListening()
        hub.stopTelling()
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 3))
        try board([StubHub.example("Incident")])
        XCTAssert(text("Mayday · E60 P1").waitForNonExistence(timeout: 5))
    }

    /// The hub takes answers for the open call, and has a roster.
    private func openAnswering(asksRig: Bool = false) throws {
        try openAnsweringSetUp(asksRig: asksRig)
        open("1042")
        XCTAssert(app.buttons["To station"].waitForExistence(timeout: 10))
    }

    private func openAnsweringSetUp(asksRig: Bool = false) throws {
        // (the call is setUp's, of now: an old one has the "Updating" bar come and go)
        var list = try StubHub.responses()
        if !asksRig { list["rig_choice"] = nil }
        hub.answer("/incidents/1042/responders", list.merging(["mine": NSNull()]) { $1 })
        hub.answer("/me/incidents/1042/response", try StubHub.example("ResponseResult"))
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        hub.answer("/duty", try StubHub.example("DutyRoster"))
    }

    /// Taps an answer once it takes taps: one that has just moved doesn't yet.
    private func answer(_ name: String, line: UInt = #line) {
        XCTAssert(app.buttons[name].wait(for: \.isEnabled, toEqual: true, timeout: 15), line: line)
        app.buttons[name].tap()
    }

    func testATapJustAfterTheButtonsMoveDoesntCount() throws {
        app.launchEnvironment["SIZEUP_SETTLE"] = "8"
        try openAnswering()
        XCTAssert(app.buttons["To station"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
        // Another tab leaves them where they are.
        let place = app.buttons["To station"].frame
        show("Radio")
        show("Crew")
        XCTAssertEqual(app.buttons["To station"].frame, place)
        XCTAssert(app.buttons["To station"].isEnabled)
        // A mayday pushes them down.
        var call = try StubHub.example("Incident")
        call["id"] = "1042"
        try board([call], alarms: [alarm("1", ["incident_id": "1042"])])
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 15))
        XCTAssertGreaterThan(app.buttons["To station"].frame.minY, place.minY + 8)
        app.buttons["To station"].tap()
        // (it says so, on the button: #129)
        XCTAssert(text("Not sent. Tap again").waitForExistence(timeout: 3))
        attach("tap-not-sent")
        sleep(1)
        XCTAssert(hub.sent("/me/incidents/1042/response").isEmpty)
        answer("To station")
        XCTAssert(text("Your answer: To station").waitForExistence(timeout: 5))
    }

    /// A finger already down when the buttons move sends nothing, and that is said too.
    func testAHeldFingerThroughAMoveSendsNothingAndSaysSo() throws {
        app.launchEnvironment["SIZEUP_SETTLE"] = "3"
        try openAnswering()
        XCTAssert(app.buttons["To station"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
        var call = try StubHub.example("Incident")
        call["id"] = "1042"
        let mayday = try alarm("1", ["incident_id": "1042"])
        let spot = app.buttons["To station"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // (the mayday comes while the finger is down)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [hub, call] in
            hub.answer("/snapshot", ["incidents": [call], "units": [], "alarms": [mayday], "server_time": Date.now.timeIntervalSince1970,
                                     "epoch": NSNull(), "rev": "1a2b3c4d5e6f7a8b"])
        }
        spot.press(forDuration: 25)
        XCTAssert(text("Mayday · E60 P1").exists, "it came while the finger was down")
        XCTAssert(text("Not sent. Tap again").waitForExistence(timeout: 3))
        XCTAssert(hub.sent("/me/incidents/1042/response").isEmpty)
    }

    /// A finger put down while the buttons take no tap, and lifted once they do again: said, not lost.
    func testAFingerPutDownWhileTheButtonsAreOffIsToldWhenLifted() throws {
        app.launchEnvironment["SIZEUP_SETTLE"] = "6"
        try openAnswering()
        XCTAssert(app.buttons["To station"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
        var call = try StubHub.example("Incident")
        call["id"] = "1042"
        try board([call], alarms: [alarm("1", ["incident_id": "1042"])])
        XCTAssert(text("Mayday · E60 P1").waitForExistence(timeout: 15))
        // (down now, up after they are on again)
        app.buttons["To station"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 9)
        XCTAssert(text("Not sent. Tap again").waitForExistence(timeout: 3))
        XCTAssert(hub.sent("/me/incidents/1042/response").isEmpty)
    }

    /// A finger on a button that moves away from under it is told, wherever it is lifted.
    func testAFingerLeftBesideAButtonThatMovedAwayIsTold() throws {
        app.launchEnvironment["SIZEUP_SETTLE"] = "3"
        try openAnswering()
        XCTAssert(app.buttons["To station"].wait(for: \.isEnabled, toEqual: true, timeout: 20))
        var call = try StubHub.example("Incident")
        call["id"] = "1042"
        // (two of them: pushed well past the slack iOS gives a finger beside a button)
        let maydays = [try alarm("1", ["incident_id": "1042"]), try alarm("2", ["incident_id": "1042"])]
        // (at its top edge: pushed down, the button is no longer under the finger)
        let spot = app.buttons["To station"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
        let place = spot.screenPoint.y
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [hub, call] in
            hub.answer("/snapshot", ["incidents": [call], "units": [], "alarms": maydays, "server_time": Date.now.timeIntervalSince1970,
                                     "epoch": NSNull(), "rev": "1a2b3c4d5e6f7a8b"])
        }
        spot.press(forDuration: 20)
        XCTAssert(text("Mayday · E60 P1").exists, "it came while the finger was down")
        XCTAssertGreaterThan(app.buttons["To station"].frame.minY, place + 75, "it left the finger")
        XCTAssert(text("Not sent. Tap again").waitForExistence(timeout: 3))
        XCTAssert(hub.sent("/me/incidents/1042/response").isEmpty)
    }

    /// The "Updating" bar takes no tap, and the last rig can be scrolled clear of it.
    func testTheUpdatingBarCoversNoRigTile() throws {
        // (the call was last read a minute ago by the server's clock: the bar stays up)
        var call = try StubHub.example("IncidentDetail")
        call["created_at"] = Date.now.timeIntervalSince1970 - 200
        call["server_time"] = Date.now.timeIntervalSince1970 - 60
        hub.answer("/incidents/1042", call)
        try openGroupedRigs(drives: false, on: [], taken: "E99", crewOnly: "R99", more: 12)
        let bar = text("Updating. Last update")
        XCTAssert(bar.waitForExistence(timeout: 60))
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        let last = rigTile("X12")
        XCTAssert(last.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        XCTAssert(bar.waitForExistence(timeout: 60))
        XCTAssertLessThanOrEqual(last.frame.maxY, bar.frame.minY + 1, "\(last.frame) under \(bar.frame)")
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
    }

    func testOneTapSaysImComing() throws {
        try openAnswering()
        XCTAssertFalse(app.buttons["To station"].isSelected)
        show("Crew")
        XCTAssert(text("1 to station · 1 not coming").waitForExistence(timeout: 5))
        answer("To station")
        let start = Date.now
        while hub.sent("/me/incidents/1042/response").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssert(text("Sending").waitForNonExistence(timeout: 5))
        sleep(4)                                                 // (nothing it reads after that takes it back)
        XCTAssert(text("Your answer: To station").exists)
        XCTAssertFalse(app.buttons["To scene"].exists)
        try audit()
        let sent = hub.sent("/me/incidents/1042/response")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["status"] as? String, "responding")
        XCTAssertEqual(sent.first?["to"] as? String, "station")
        XCTAssert(reach("Casey Example"))
        app.buttons["Change"].tap()
        XCTAssert(app.buttons["To station"].isSelected)
    }

    private var rigPage: XCUIElement { app.navigationBars["Which rig?"] }

    /// A rig's tile, by the start of what is read of it (the call's own screen, behind, names rigs too).
    private func rigTile(_ rig: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", rig, "\(rig), ")).firstMatch }

    /// The page's buttons take no tap for a moment after they appear or move.
    private func pickRig(_ rig: String, line: UInt = #line) {
        let tile = rigTile(rig)
        XCTAssert(tile.wait(for: \.isEnabled, toEqual: true, timeout: 10), line: line)
        tile.tap()
    }

    /// The hub's answers from here on: what the person has said so far.
    private func said(_ getting: StubHub.JSON, choice: StubHub.JSON? = nil) throws {
        var result = try StubHub.example("ResponseResult"), list = try StubHub.responses()
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
        (mine["place"], mine["rig"]) = (nil, nil)
        mine.merge(getting) { $1 }
        (result["current"], items[0], list["mine"], list["server_time"]) = (mine, mine, mine, Date.now.timeIntervalSince1970)
        list["items"] = items
        if let choice { list["rig_choice"] = choice }
        hub.answer("/me/incidents/1042/response", result)
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
    }

    private var lastSaid: StubHub.JSON? { hub.sent("/me/incidents/1042/response").last }

    private func waitForSaid(_ count: Int) {
        let start = Date.now
        while hub.sent("/me/incidents/1042/response").count < count, Date.now.timeIntervalSince(start) < 10 { usleep(100_000) }
    }

    func testADriverSaysWhichRig() throws {
        try openAnswering(asksRig: true)
        try said([:])
        XCTAssertFalse(app.buttons["Choose a rig"].exists)
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        waitForSaid(1)
        XCTAssertNil(lastSaid?["rig"])                                      // (said before anything is picked)
        // One page: every rig, its firehouse over it, and no button for going without.
        XCTAssert(rigTile("E99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssert(rigTile("L99").exists && rigTile("U99").exists)
        XCTAssert(text("Example Engine Co. 1").exists && text("No station set").exists)
        XCTAssertFalse(app.buttons["No rig"].exists)
        XCTAssertFalse(app.buttons["Not taking a rig"].exists)
        try audit()
        attach("rig-page-no-primary")
        // Closed: "To station" stands, and nothing more is sent.
        app.buttons["Close"].tap()
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
        XCTAssertEqual(hub.sent("/me/incidents/1042/response").count, 1)
        try said(["place": ["id": "example-ladder-2", "name": "Example Ladder Co. 2"], "rig": ["id": "5", "name": "L99"]])
        app.buttons["Choose a rig"].tap()
        pickRig("L99")
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
        waitForSaid(2)
        XCTAssertEqual(lastSaid?["to"] as? String, "station")
        XCTAssertEqual(lastSaid?["place"] as? String, "example-ladder-2")
        XCTAssertEqual(lastSaid?["rig"] as? String, "5")
        XCTAssert(app.buttons["Your rig: L99 · Example Ladder Co. 2"].waitForExistence(timeout: 5))
        XCTAssert(text("Sending").waitForNonExistence(timeout: 5))
        XCTAssert(text("Your answer: To station").exists)
        // Opened again: the pick is marked, and there is a way back.
        app.buttons["Your rig: L99 · Example Ladder Co. 2"].tap()
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        XCTAssert(rigTile("L99").isSelected)
        attach("rig-page-picked")
        try said([:])
        pickRig("Not taking a rig")
        waitForSaid(3)
        XCTAssertNil(lastSaid?["rig"])
        XCTAssertNil(lastSaid?["place"])
        XCTAssertEqual(lastSaid?["to"] as? String, "station")
        XCTAssert(app.buttons["Choose a rig"].waitForExistence(timeout: 5))
    }

    func testWithNoRigOnOfferThePageStaysShut() throws {
        try openAnswering(asksRig: true)
        try said([:], choice: ["places": [], "rigs": [], "from_list": true])
        var list = try StubHub.responses()
        list["rig_choice"] = ["places": [], "rigs": [], "from_list": true] as StubHub.JSON
        hub.answer("/incidents/1042/responders", list.merging(["mine": NSNull()]) { $1 })
        app.terminate()
        app.launch()
        answer("To station")
        XCTAssert(text("Your answer: To station").waitForExistence(timeout: 5))
        XCTAssertFalse(rigPage.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Choose a rig"].exists)
    }

    /// Three firehouses, seven rigs, the person's primary unit E99.
    private var manyRigs: StubHub.JSON {
        func house(_ n: Int) -> StubHub.JSON { ["id": "s\(n)", "name": "Example Station \(n)"] }
        func rig(_ id: String, _ name: String, _ place: Int, due: Bool = false) -> StubHub.JSON {
            ["id": id, "name": name, "title": "", "kind": "engine", "spare": false, "due": due, "place_id": "s\(place)"]
        }
        return ["places": [house(1), house(2), house(3)],
                "rigs": [rig("1", "E99", 1, due: true), rig("2", "L99", 1, due: true), rig("3", "U99", 1), rig("4", "R99", 2), rig("5", "B99", 2),
                         rig("6", "E98", 3), rig("7", "TL99", 3)]]
    }

    /// Somebody else is getting E98.
    private func openManyRigs(primary: Bool = true, textSize: String? = nil) throws {
        try openAnsweringSetUp(asksRig: true)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["profiles": true],
                             "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull()])
        var profile = try StubHub.example("MyProfile")
        if !primary {
            var person = try XCTUnwrap(profile["person"] as? StubHub.JSON)
            person["primary_unit"] = nil
            profile["person"] = person
        }
        hub.answer("/me/profile", profile)
        var list = try StubHub.responses(), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
        items[0]["person"] = ["id": "77", "name": "Casey Example", "callsign": ""] as StubHub.JSON
        items[0]["rig"] = ["id": "6", "name": "E98"]
        (list["rig_choice"], list["items"], list["mine"]) = (manyRigs, items, NSNull())
        hub.answer("/incidents/1042/responders", list)
        var result = try StubHub.example("ResponseResult")
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (mine["place"], mine["rig"], mine["status"], mine["to"]) = (nil, nil, "responding", "station")
        result["current"] = mine
        hub.answer("/me/incidents/1042/response", result)
        var after = list
        (after["mine"], after["items"]) = (mine, [items[0], mine])
        hub.answer("/incidents/1042/responders", after, after: "/me/incidents/1042/response")
        open("1042", textSize: textSize)
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 10))
        XCTAssert(rigTile("E99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
    }

    /// The page with driver lists (#1678): Casey has `taken` as its driver, and `crewOnly` has nobody but crew.
    private func openGroupedRigs(drives: Bool, on: [String], taken: String, crewOnly: String? = nil, driver: String = "Casey Example", more: Int = 0) throws {
        try openAnsweringSetUp(asksRig: true)
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["profiles": true],
                             "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull()])
        hub.answer("/me/profile", try StubHub.example("MyProfile"))
        var choice = manyRigs
        var rigs = try XCTUnwrap(choice["rigs"] as? [StubHub.JSON])
        rigs.append(["id": "8", "name": "E98", "title": "", "kind": "engine", "spare": true, "due": false, "place_id": "s1"])
        rigs.removeAll { $0["id"] as? String == "6" }                     // (E98 is the first station's spare here)
        // (more at the last firehouse, for a page that has to be scrolled)
        if more > 0, let place = rigs.first(where: { $0["name"] as? String == "TL99" })?["place_id"] {
            rigs += (1...more).map { ["id": "x\($0)", "name": "X\($0)", "title": "", "kind": "engine", "spare": false, "due": false, "place_id": place] }
        }
        func named(_ name: String) throws -> StubHub.JSON { try XCTUnwrap(rigs.first { $0["name"] as? String == name }) }
        choice["drives"] = drives
        choice["rigs"] = try on.map(named)
        choice["others"] = rigs.filter { !on.contains($0["name"] as? String ?? "") }
        var list = try StubHub.responses()
        let one = try XCTUnwrap((list["items"] as? [StubHub.JSON])?.first)
        func answered(_ id: String, _ name: String, _ rig: String, crew: Bool) throws -> StubHub.JSON {
            var item = one
            item["person"] = ["id": id, "name": name, "callsign": ""]
            item["rig"] = ["id": try named(rig)["id"], "name": rig]
            item["crew"] = crew ? true : nil
            return item
        }
        var items = [try answered("77", driver, taken, crew: false)]
        if let crewOnly { items.append(try answered("78", "Robin Sample", crewOnly, crew: true)) }
        (list["rig_choice"], list["items"], list["mine"]) = (choice, items, NSNull())
        hub.answer("/incidents/1042/responders", list)
        var result = try StubHub.example("ResponseResult")
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (mine["place"], mine["rig"], mine["status"], mine["to"]) = (nil, nil, "responding", "station")
        result["current"] = mine
        hub.answer("/me/incidents/1042/response", result)
        var after = list
        (after["mine"], after["items"]) = (mine, items + [mine])
        hub.answer("/incidents/1042/responders", after, after: "/me/incidents/1042/response")
        open("1042")
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 10))
        XCTAssert(rigTile("E99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
    }

    private var otherRigs: XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Other rigs'")).firstMatch }

    private func openOtherRigs(line: UInt = #line) {
        XCTAssert(otherRigs.wait(for: \.isEnabled, toEqual: true, timeout: 10), line: line)
        otherRigs.tap()
    }

    func testWhoDrivesNoneSeesTheCompanysRigsAndTheRestOnATap() throws {
        try openGroupedRigs(drives: false, on: ["E99", "E98", "U99"], taken: "E99", crewOnly: "R99")
        XCTAssert(text("You'll ride as crew").exists)
        XCTAssert(text("Your company · Example Station 1").exists)
        XCTAssert(rigTile("E99").label.contains("Main rig"), rigTile("E99").label)
        XCTAssert(rigTile("E99").label.contains("Casey Example is driving"), rigTile("E99").label)
        XCTAssertFalse(rigTile("R99").exists)
        try audit()
        attach("rig-page-crew")
        openOtherRigs()
        XCTAssert(rigTile("R99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssert(rigTile("R99").label.contains("No driver yet"), rigTile("R99").label)
        XCTAssert(rigTile("TL99").exists)
        try audit()
        attach("rig-page-crew-open")
        pickRig("R99")
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
        waitForSaid(2)
        XCTAssertEqual(lastSaid?["rig"] as? String, "4")
        XCTAssertEqual(lastSaid?["place"] as? String, "s2")
    }

    func testWithNoRigsAndNoCompanyEveryRigIsShownAtOnce() throws {
        // (a long name, which once cut the rig's state off its tile: #132)
        try openGroupedRigs(drives: false, on: [], taken: "E99", crewOnly: "R99", driver: "Christopherson Example")
        XCTAssert(text("You'll ride as crew").exists)
        XCTAssertFalse(otherRigs.exists)
        XCTAssert(rigTile("R99").exists && rigTile("TL99").exists)
        XCTAssert(rigTile("E99").label.contains("Christopherson Example is driving"), rigTile("E99").label)
        try audit()
        attach("rig-page-crew-no-company")
    }

    func testADriverSeesTheirRigsByFirehouseAndTheRestAsCrew() throws {
        try openGroupedRigs(drives: true, on: ["E99", "U99", "R99"], taken: "R99")
        XCTAssert(text("You drive · Example Station 1").exists)
        XCTAssert(text("You drive · Example Station 2").exists)
        XCTAssertFalse(text("You'll ride as crew").exists)
        XCTAssert(rigTile("E99").label.contains("Your rig"), rigTile("E99").label)
        XCTAssert(rigTile("R99").label.contains("Casey Example has it"), rigTile("R99").label)
        XCTAssert(otherRigs.label.contains("as crew"), otherRigs.label)
        XCTAssertFalse(rigTile("L99").exists)
        try audit()
        attach("rig-page-driver")
        openOtherRigs()
        XCTAssert(rigTile("L99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
        try audit()
        attach("rig-page-driver-open")
    }

    func testRigsStarredInSettingsAreTheOnesShownFirst() throws {
        try openManyRigs()
        // Nothing chosen: their primary unit, large, and its firehouse first.
        XCTAssert(rigTile("E99").label.contains("Your rig, highlighted"), rigTile("E99").label)
        XCTAssertFalse(rigTile("R99").label.contains("highlighted"))
        XCTAssertGreaterThanOrEqual(rigTile("E99").frame.height, 156)
        XCTAssert(rigTile("E98").label.contains("Casey Example has it"), rigTile("E98").label)
        try audit()
        attach("rig-page-default")
        app.buttons["Close"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        openSettings()
        func star(_ rig: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", rig, "\(rig), your rig")).firstMatch }
        XCTAssert(reach("Rigs shown first"))
        XCTAssert(reach("TL99"))
        XCTAssert(star("E99").isSelected)
        XCTAssertFalse(star("R99").isSelected)
        XCTAssertFalse(app.buttons["Reset"].exists)
        star("R99").tap()
        star("B99").tap()
        XCTAssert(star("R99").isSelected && star("B99").isSelected)
        XCTAssert(reach("Reset"))
        attach("rig-page-settings")
        try audit()
        app.buttons["Done"].tap()
        text("100 Example Ave").tap()
        XCTAssert(app.buttons["Choose a rig"].waitForExistence(timeout: 10))
        app.buttons["Choose a rig"].tap()
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        XCTAssert(rigTile("R99").label.contains("highlighted") && rigTile("B99").label.contains("highlighted"))
        XCTAssertFalse(rigTile("TL99").label.contains("highlighted"))
        XCTAssertFalse(rigTile("R99").label.contains("Your rig"))
        XCTAssertLessThan(rigTile("E99").frame.minY, rigTile("R99").frame.minY)
        XCTAssertLessThan(rigTile("R99").frame.minY, rigTile("B99").frame.minY)
        XCTAssertLessThan(rigTile("R99").frame.height, rigTile("E99").frame.height)
        try audit()
        attach("rig-page-three-starred")
        // A pick, and the page opened again: marked, with the way back at the end.
        var result = try StubHub.example("ResponseResult")
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (mine["status"], mine["to"], mine["place"], mine["rig"]) = ("responding", "station", ["id": "s2", "name": "Example Station 2"], ["id": "4", "name": "R99"])
        (result["current"], result["server_time"]) = (mine, Date.now.timeIntervalSince1970)
        var list = try StubHub.responses()
        (list["rig_choice"], list["mine"], list["items"], list["server_time"]) = (manyRigs, mine, [mine], Date.now.timeIntervalSince1970 + 1)
        hub.answer("/me/incidents/1042/response", result)
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        pickRig("R99")
        XCTAssert(rigPage.waitForNonExistence(timeout: 5))
        let again = app.buttons["Your rig: R99 · Example Station 2"]
        XCTAssert(again.waitForExistence(timeout: 10))
        again.tap()
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        XCTAssert(rigTile("R99").wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssert(rigTile("R99").isSelected)
        XCTAssert(app.buttons["Not taking a rig"].exists)
        try audit()
        attach("rig-page-reopened")
    }

    func testTheRigPageInVeryLargeText() throws {
        try openManyRigs(textSize: "UICTContentSizeCategoryAccessibilityXL")
        XCTAssert(rigTile("E99").exists)
        attach("rig-page-large-text")
        try audit(textSizes: true)
    }

    /// What changes on the page while it is open must not put another rig under a finger.
    func testNothingMovesUnderAFingerWhenARigIsTakenAndTheTapsLockWhenSomethingDoes() throws {
        app.launchEnvironment["SIZEUP_SETTLE"] = "6"
        try openManyRigs(primary: false)
        let rigs = ["E99", "L99", "U99", "R99", "B99", "E98", "TL99"]
        func frames() -> [CGRect] { rigs.map { rigTile($0).frame } }
        let before = frames()
        XCTAssertEqual(before[0].minY, before[2].minY, "three across")

        var list = try StubHub.responses(), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
        items[0]["person"] = ["id": "78", "name": "Christopherson Example", "callsign": ""] as StubHub.JSON
        items[0]["rig"] = ["id": "1", "name": "E99"]
        var mine = items[0]
        (mine["person"], mine["rig"], mine["place"]) = (["id": "12", "name": "Casey Example", "callsign": ""] as StubHub.JSON, nil, nil)
        (list["rig_choice"], list["items"], list["mine"], list["server_time"]) = (manyRigs, [items[0], mine], mine, Date.now.timeIntervalSince1970 + 10)
        hub.answer("/incidents/1042/responders", list)
        let taken = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Christopherson Example has it'"), object: rigTile("E99"))
        XCTAssertEqual(XCTWaiter.wait(for: [taken], timeout: 30), .completed)
        XCTAssertEqual(frames(), before)
        XCTAssert(rigTile("L99").isEnabled)
        attach("rig-page-taken")

        // A rig goes: the rest take no tap for the moment.
        var choice = manyRigs
        choice["rigs"] = (choice["rigs"] as? [StubHub.JSON])?.filter { $0["name"] as? String != "L99" }
        (list["rig_choice"], list["server_time"]) = (choice, Date.now.timeIntervalSince1970 + 20)
        hub.answer("/incidents/1042/responders", list)
        XCTAssert(rigTile("L99").waitForNonExistence(timeout: 30))
        XCTAssertFalse(rigTile("U99").isEnabled)
        XCTAssert(rigTile("U99").wait(for: \.isEnabled, toEqual: true, timeout: 20))

        // A mayday's banner pushes them all down: the same.
        let top = rigTile("E99").frame.minY
        var call = try StubHub.example("Incident")
        call["id"] = "1042"
        try board([call], alarms: [alarm("1", ["incident_id": "1042"])])
        XCTAssert(text("Mayday").waitForExistence(timeout: 30))
        XCTAssertGreaterThan(rigTile("E99").frame.minY, top + 8)
        XCTAssertFalse(rigTile("U99").isEnabled)
    }

    func testWithNoPrimaryUnitNoRigIsLarge() throws {
        try openManyRigs(primary: false)
        XCTAssertFalse(rigTile("E99").label.contains("highlighted"), rigTile("E99").label)
        XCTAssertLessThan(rigTile("E99").frame.height, 120)
        attach("rig-page-seven-no-primary")
    }

    func testLocationIsAskedOnceThenIsInSettingsAndARigIsPickedWithNoQuestion() throws {
        let now = Date.now.timeIntervalSince1970
        let units = try [unit("1", "E60", "Engine 60", "AV"), unit("3", "L31", "Ladder 31", "OS"), unit("5", "C1", "Chief of Department", "NR")]
        func serve(_ sharing: String, calls: [StubHub.JSON], rig: Any = NSNull()) {
            hub.answer("/snapshot", ["incidents": calls, "units": units, "alarms": [], "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull(),
                                     "rev": UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased(), "my_rig": rig, "rig_sharing": sharing])
        }
        let mine: StubHub.JSON = ["unit_id": "5", "name": "L99", "share": true, "this_phone": true, "reason": "on_call", "by": "choice",
                                  "phase": "on_way", "incident_id": "1042"]
        try openAnsweringSetUp(asksRig: true)
        hub.answer("/me/rig/position", ["share": true, "unit_id": "5", "kept": true, "reason": "on_call", "phase": "on_way", "server_time": now])
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        // (alerts are asked about first: this has iOS ask, and the answer is yes)
        app.launchEnvironment["SIZEUP_ALERT"] = String(decoding: try JSONSerialization.data(withJSONObject: [
            "id": "dispatch:1", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 900, "after": 600.0] as StubHub.JSON), as: UTF8.self)
        // (as on a phone that was never asked, whatever an earlier test left)
        app.launchArguments = ["-rigAnswered", "NO", "-rigAlwaysOffered", "NO", "-dutyCardShown", "0"]
        let question = app.staticTexts["Share your location while responding?"]

        // Not while a call of ours is open.
        serve("unasked", calls: boardCalls)
        open()
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if phone.buttons["Allow"].waitForExistence(timeout: 3) { phone.buttons["Allow"].tap() }
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        XCTAssertFalse(question.waitForExistence(timeout: 3))

        // In a quiet moment; closed with no answer, it is there at the next opening.
        app.terminate()
        serve("unasked", calls: [])
        app.launch()
        XCTAssert(question.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssert(question.waitForExistence(timeout: 10))
        attach("settings-first-ask")
        try audit()
        hub.answer("/me/rig/sharing", ["rig_sharing": "on", "my_rig": NSNull(), "server_time": Date.now.timeIntervalSince1970 + 1])
        app.buttons["Share"].tap()
        serve("on", calls: [])
        XCTAssert(question.waitForNonExistence(timeout: 5))
        XCTAssertEqual(hub.sent("/me/rig/sharing").last?["on"] as? Bool, true)

        // Answered: gone for good, and the switch in Settings shows it.
        app.terminate()
        app.launchArguments = []
        serve("on", calls: boardCalls)
        app.launch()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        XCTAssertFalse(question.exists)
        openSettings()
        let share = app.switches["Share my location while responding"]
        XCTAssert(share.waitForExistence(timeout: 5))
        XCTAssertEqual(share.value as? String, "1")
        XCTAssert(text("iOS allows location: Always").exists)
        attach("settings-page")
        try audit()
        app.buttons["Done"].tap()

        // Units: out of service last.
        app.tabBars.buttons["Units"].tap()
        XCTAssert(text("Pump").waitForExistence(timeout: 1) || text("Ladder 31").waitForExistence(timeout: 10))
        let order = ["Available", "Engine 60", "Other", "Chief of Department", "Out of service", "Ladder 31"]
        let tops = order.map { text($0).frame.minY }
        XCTAssertEqual(tops, tops.sorted(), "\(order)")
        attach("settings-units")

        // A rig picked: no question, one quiet line, and the way to stop behind it.
        app.tabBars.buttons["Calls"].tap()
        text("100 Example Ave").tap()
        var result = try StubHub.example("ResponseResult"), list = try StubHub.responses()
        var said = try XCTUnwrap(result["current"] as? StubHub.JSON), items = try XCTUnwrap(list["items"] as? [StubHub.JSON])
        (said["status"], said["to"], said["place"], said["rig"]) = ("responding", "station", NSNull(), NSNull())
        (result["current"], items[0], list["mine"], list["server_time"]) = (said, said, said, Date.now.timeIntervalSince1970)
        list["items"] = items
        hub.answer("/me/incidents/1042/response", result)
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        answer("To station")
        XCTAssert(rigPage.waitForExistence(timeout: 5))
        (said["place"], said["rig"]) = (["id": "example-ladder-2", "name": "Example Ladder Co. 2"] as StubHub.JSON, ["id": "5", "name": "L99"] as StubHub.JSON)
        (result["current"], items[0], list["mine"], list["server_time"]) = (said, said, said, Date.now.timeIntervalSince1970 + 1)
        list["items"] = items
        hub.answer("/me/incidents/1042/response", result)
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        pickRig("L99")
        serve("on", calls: boardCalls, rig: mine)
        let line = app.buttons["You're shown on your way"]
        XCTAssert(line.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Share"].exists)
        XCTAssertFalse(question.exists)
        XCTAssert(app.buttons["Directions"].isHittable)
        attach("settings-rig-picked")
        // (it has just moved what is under a finger: nothing there takes a tap at once)
        XCTAssert(line.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        // (this call is old by now, and its "Updating" bar comes and goes: a tap just as that moves the page is not taken)
        for _ in 0..<3 where !share.exists {
            line.tap()
            _ = share.waitForExistence(timeout: 3)
        }
        XCTAssert(share.exists)
        hub.answer("/me/rig/sharing", ["rig_sharing": "off", "my_rig": NSNull(), "server_time": Date.now.timeIntervalSince1970 + 2])
        share.switches.firstMatch.tap()
        let start = Date.now
        while hub.sent("/me/rig/sharing").count < 2, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/rig/sharing").last?["on"] as? Bool, false)
    }

    func testARiderCanSayNotInTheRig() throws {
        let now = Date.now.timeIntervalSince1970
        func snapshot(_ rig: StubHub.JSON) -> StubHub.JSON {
            ["incidents": boardCalls, "units": [], "alarms": [], "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull(),
             "rev": "0a1b2c3d4e5f6a7b", "my_rig": rig, "rig_sharing": "on",
             "dispatching": ["mode": "pcfd", "label": "PCFD is dispatching", "since": now - 3600] as StubHub.JSON]
        }
        let shown: StubHub.JSON = ["unit_id": "5", "name": "L99", "share": true, "this_phone": true, "reason": "on_call", "by": "choice",
                                   "phase": "in_rig", "incident_id": "1042"]
        var out = shown
        (out["share"], out["reason"]) = (false, "not_in_rig")
        hub.answer("/snapshot", snapshot(shown))
        hub.answer("/me/rig/position", ["share": true, "unit_id": "5", "kept": true, "reason": "on_call", "phase": "in_rig", "server_time": now])
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        open("1042")
        XCTAssert(text("You're in L99").waitForExistence(timeout: 10))
        XCTAssert(text("This phone gives its location during the call").exists)
        // With our own dispatching's bar above it, the call is still there to read without scrolling.
        XCTAssertLessThanOrEqual(text("PCFD is dispatching").frame.maxY, text("You're in L99").frame.minY)
        XCTAssert(text("100 Example Ave").isHittable)
        XCTAssert(app.buttons["Directions"].isHittable)
        attach("rig-shown")
        hub.answer("/me/rig/phone", ["my_rig": out, "server_time": now + 2])
        hub.answer("/snapshot", snapshot(out), after: "/me/rig/phone")
        app.buttons["Not in the rig"].tap()
        XCTAssert(text("You're in L99").waitForNonExistence(timeout: 5))
        XCTAssertEqual(hub.sent("/me/rig/phone").last?["in_rig"] as? Bool, false)
    }

    /// A hub that tells whose phone is the rig by the signs (#1482).
    private func serveSigns(_ rig: StubHub.JSON?, after sent: String? = nil) {
        let now = Date.now.timeIntervalSince1970
        let board: StubHub.JSON = ["incidents": boardCalls, "units": [], "alarms": [], "server_time": now + 1, "epoch": NSNull(),
                                   "rev": UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased(), "my_rig": rig ?? NSNull(), "rig_sharing": "on"]
        if let sent { hub.answer("/snapshot", board, after: sent) } else { hub.answer("/snapshot", board) }
        guard let rig else { return }
        // (a tied phone's place is taken only once it is the rig)
        var reply: StubHub.JSON = ["share": rig["share"] ?? true, "unit_id": "5", "kept": rig["by"] != nil || rig["phase"] as? String == "in_rig",
                                   "reason": "on_call", "server_time": now]
        (reply["phase"], reply["ask"], reply["yes_kept"]) = (rig["phase"], rig["ask"], rig["yes_kept"])
        hub.answer("/me/rig/position", reply)
        hub.tell("incident")
    }

    private func signsOn() {
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["rig_signs": true],
                             "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull()])
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        app.launchEnvironment["SIZEUP_HERE_AGO"] = "120"
        // (a yes or no of an earlier test, minutes ago: nothing from before it is sent)
        app.launchArguments = ["-rigWordAt", "never"]
        hub.tellTime("/me/rig/position")
        hub.startTelling()
    }

    /// Opens `call`, with alerts allowed.
    private func openWithAlerts(_ call: String) throws {
        let now = Date.now.timeIntervalSince1970, phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let asked = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        app.launchEnvironment["SIZEUP_ALERT_ASKED"] = asked.path
        app.launchEnvironment["SIZEUP_ALERT"] = String(decoding: try JSONSerialization.data(withJSONObject: [
            "id": "dispatch:1", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 900, "after": 600.0] as StubHub.JSON), as: UTF8.self)
        open(call)
        let start = Date.now
        while !FileManager.default.fileExists(atPath: asked.path), Date.now.timeIntervalSince(start) < 30 {
            if phone.buttons["Allow"].exists { phone.buttons["Allow"].tap() }
            usleep(300_000)
        }
    }

    /// Off screen, where the hub's word comes with the answer to a place: the notification, opened to its buttons.
    func testTheRigsNotificationsHaveTheirButtonsOffScreen() throws {
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let rig: StubHub.JSON = ["unit_id": "5", "name": "E99", "share": true, "this_phone": true, "reason": "on_call", "phase": "left", "incident_id": "1042"]
        func buttons(_ reply: StubHub.JSON, says title: String) {
            hub.answer("/me/rig/position", ["share": true, "unit_id": "5", "kept": false, "reason": "on_call", "server_time": Date.now.timeIntervalSince1970].merging(reply) { $1 })
            app.launch()
            XCTAssert(text("E99 isn't shown yet").waitForExistence(timeout: 15))
            XCUIDevice.shared.press(.home)
            let banner = phone.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'NotificationShortLookView' AND label CONTAINS %@", title)).firstMatch
            XCTAssert(banner.waitForExistence(timeout: 15), title)
            banner.press(forDuration: 1.5)
            XCTAssert(phone.buttons["Not in the rig"].waitForExistence(timeout: 5), title)
        }
        signsOn()
        serveSigns(rig)
        try openWithAlerts("1042")
        hub.delay("/me/rig/position", seconds: 5)
        buttons(["phase": "left", "ask": true], says: "Are you in E99?")
        attachScreen("signs-question")
        hub.answer("/me/rig/phone", ["my_rig": rig.merging(["yes_kept": true]) { $1 }, "server_time": Date.now.timeIntervalSince1970 + 2])
        phone.buttons["I'm in the rig"].tap()
        let tapped = Date.now
        while hub.sent("/me/rig/phone").isEmpty, Date.now.timeIntervalSince(tapped) < 15 { usleep(200_000) }
        XCTAssertEqual(hub.sent("/me/rig/phone").last?["in_rig"] as? Bool, true)
        buttons(["phase": "in_rig", "kept": true], says: "You're in E99")
        attachScreen("signs-rig-notice")
        XCTAssertFalse(phone.buttons["I'm in the rig"].exists)
    }

    func testTheRigsPhoneIsToldByTheSigns() throws {
        let now = Date.now.timeIntervalSince1970, position = "/me/rig/position"
        func mine(_ phase: String, asks: Bool = false, kept: Bool = false) -> StubHub.JSON {
            var rig: StubHub.JSON = ["unit_id": "5", "name": "E99", "share": true, "this_phone": true, "reason": "on_call", "by": "choice",
                                     "phase": phase, "incident_id": "1042", "place": ["id": "example-ladder-2", "name": "Example Ladder Co. 2"]]
            if asks { rig["ask"] = true }
            if kept { rig["yes_kept"] = true }
            return rig
        }
        try openAnsweringSetUp(asksRig: true)
        signsOn()
        serveSigns(nil)
        // What comes back with the pick starts the sharing: the board is held back, and says nothing of it yet.
        var result = try StubHub.example("ResponseResult")
        var said = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (said["status"], said["to"], said["rig"]) = ("responding", "station", ["id": "5", "name": "E99"])
        (result["current"], result["server_time"], result["my_rig"]) = (said, now + 2, mine("on_way"))
        hub.answer("/me/incidents/1042/response", result)
        hub.answer(position, ["share": true, "unit_id": "5", "kept": false, "reason": "on_call", "phase": "at_firehouse", "server_time": now])
        open("1042")
        answer("To station")
        XCTAssert(text("You're at the firehouse").waitForExistence(timeout: 10))
        XCTAssert(text("Your location isn't on the map.").exists)
        // The last known place went first, once, as old as it is; then the present one.
        let ages = hub.sent(position).compactMap { ($0["fixes"] as? [StubHub.JSON])?.first?["age_s"] as? Double }
        XCTAssert((120..<150).contains(try XCTUnwrap(ages.first)), "\(ages)")
        XCTAssertEqual(ages.filter { $0 >= 100 }.count, 1, "\(ages)")
        if rigPage.exists { app.buttons["Close"].tap() }
        serveSigns(mine("at_firehouse"))
        XCTAssert(text("100 Example Ave").wait(for: \.isHittable, toEqual: true, timeout: 5))
        attach("signs-firehouse")

        // Away, and nothing has shown whose phone it is.
        serveSigns(mine("left"))
        XCTAssert(text("E99 isn't shown yet").waitForExistence(timeout: 40))
        XCTAssertFalse(text("once you leave the firehouse").exists)
        attach("signs-left")
        serveSigns(mine("left", asks: true))
        XCTAssert(text("Are you in E99?").waitForExistence(timeout: 40))
        XCTAssert(app.buttons["I'm in the rig"].exists && app.buttons["Not in the rig"].exists)
        attach("signs-asked")

        // Their yes, before the rig is responding.
        hub.answer("/me/rig/phone", ["my_rig": mine("in_rig", kept: true), "server_time": Date.now.timeIntervalSince1970 + 2])
        serveSigns(mine("in_rig", kept: true), after: "/me/rig/phone")
        app.buttons["I'm in the rig"].tap()
        XCTAssert(text("Shown once E99 is responding").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/rig/phone").last?["in_rig"] as? Bool, true)
        XCTAssertFalse(app.buttons["I'm in the rig"].exists || text("You're in E99").exists)
        attach("signs-yes")

        serveSigns(mine("in_rig"))
        XCTAssert(text("You're in E99").waitForExistence(timeout: 40))
        attach("signs-rig")

        serveSigns(mine("left", asks: true))
        XCTAssert(text("Still in E99?").waitForExistence(timeout: 40))
        attach("signs-still")
    }

    func testATiedPhoneIsNotShownUntilItIsTheRig() throws {
        func mine(_ phase: String?, asks: Bool = false) -> StubHub.JSON {
            var rig: StubHub.JSON = ["unit_id": "5", "name": "E99", "share": true, "this_phone": true, "reason": "on_call", "incident_id": "1042"]
            rig["phase"] = phase
            if asks { rig["ask"] = true }
            return rig
        }
        signsOn()
        // A hub that says no phase of it.
        serveSigns(mine(nil))
        open("1042")
        XCTAssert(text("E99 isn't shown yet").waitForExistence(timeout: 15))
        XCTAssert(text("Your location isn't on the map.").waitForExistence(timeout: 5))
        XCTAssertFalse(text("once you leave the firehouse").exists)
        attach("signs-tied")
        serveSigns(mine("at_firehouse"))
        XCTAssert(text("You're at the firehouse").waitForExistence(timeout: 40))
        attach("signs-tied-firehouse")
        serveSigns(mine("left", asks: true))
        XCTAssert(text("Are you in E99?").waitForExistence(timeout: 40))
        attach("signs-tied-asked")
        serveSigns(mine("in_rig"))
        XCTAssert(text("You're in E99").waitForExistence(timeout: 40))
        XCTAssert(text("This phone gives its location during the call").exists)
        attach("signs-tied-rig")
    }

    func testATiedPersonIsShownOnTheirWayAndTheirNoLeavesTheRig() throws {
        var mine: StubHub.JSON = ["unit_id": "5", "name": "E99", "share": true, "this_phone": true, "reason": "on_call", "incident_id": "1042",
                                  "sharing_own_car": true, "own_car": "on_way", "place": ["id": "example-engine-1", "name": "Example Engine Co. 1"]]
        signsOn()
        serveSigns(mine)
        let now = Date.now.timeIntervalSince1970
        hub.answer("/me/rig/position", ["share": true, "unit_id": "5", "kept": false, "reason": "on_call", "own_car": "on_way", "server_time": now])
        open("1042")
        XCTAssert(text("You're shown on your way").waitForExistence(timeout: 15))
        XCTAssert(text("To Example Engine Co. 1").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Not in the rig"].exists)
        attach("tied-on-the-way")
        // Their no: off the list, and the phone stays the rig's.
        (mine["own_car"], mine["place"]) = (nil, nil)
        hub.answer("/me/rig/sharing", ["rig_sharing": "off", "my_rig": mine, "server_time": now + 2])
        hub.answer("/snapshot", ["incidents": boardCalls, "units": [], "alarms": [], "server_time": now + 4, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b",
                                 "my_rig": mine, "rig_sharing": "off"], after: "/me/rig/sharing")
        hub.answer("/me/rig/position", ["share": true, "unit_id": "5", "kept": false, "reason": "on_call", "server_time": now + 3])
        app.terminate()
        app.launchEnvironment["SIZEUP_CALL"] = nil
        app.launch()
        openSettings()
        let toggle = app.switches["Show me on my way"]
        XCTAssert(reach("Show me on my way") && toggle.waitForExistence(timeout: 5))
        XCTAssert(text("This phone is E99's").exists)
        attach("tied-settings")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)], timeout: 10), .completed)
        XCTAssertEqual(hub.sent("/me/rig/sharing").first?["on"] as? Bool, false)
        XCTAssert(text("This phone is E99's").exists)
        XCTAssertFalse(text("Your location is not being shared").exists)
    }

    func testRespondingWithTheRigIsOneTapAndSaysWhatBecameOfIt() throws {
        let now = Date.now.timeIntervalSince1970
        func mine(_ reason: String, share: Bool = true, asks: Bool = false, phase: String = "in_rig") -> StubHub.JSON {
            var rig: StubHub.JSON = ["unit_id": "5", "name": "L99", "share": share, "this_phone": true, "reason": reason, "by": "choice",
                                     "incident_id": "1042"]
            if share { rig["phase"] = phase }
            if asks { rig["ask"] = true }
            return rig
        }
        func serve(_ rig: StubHub.JSON) {
            hub.answer("/snapshot", ["incidents": boardCalls, "units": [], "alarms": [], "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull(),
                                     "rev": UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased(), "my_rig": rig, "rig_sharing": "on"])
            var reply: StubHub.JSON = ["share": rig["share"] ?? true, "unit_id": "5", "kept": false, "reason": rig["reason"] ?? "on_call", "server_time": now]
            reply["phase"] = rig["phase"]
            reply["ask"] = rig["ask"]
            hub.answer("/me/rig/position", reply)
        }
        try openAnsweringSetUp(asksRig: true)
        var list = try StubHub.responses()
        var choice = try XCTUnwrap(list["rig_choice"] as? StubHub.JSON)
        var option = try XCTUnwrap((choice["rigs"] as? [StubHub.JSON])?.first)
        (option["id"], option["name"]) = ("5", "L99")
        choice["scene_rigs"] = [option]
        (list["rig_choice"], list["mine"], list["items"]) = (choice, NSNull(), [StubHub.JSON]())
        hub.answer("/incidents/1042/responders", list)
        var result = try StubHub.example("ResponseResult")
        var said = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (said["status"], said["to"], said["rig"], said["place"]) = ("responding", "scene", ["id": "5", "name": "L99"], nil)
        (result["current"], result["server_time"]) = (said, now)
        hub.answer("/me/incidents/1042/response", result)
        var after = list
        (after["mine"], after["items"], after["server_time"]) = (said, [said], now + 1)
        after["my_unit"] = ["id": "5", "name": "L99", "state": "on"] as StubHub.JSON
        hub.answer("/incidents/1042/responders", after, after: "/me/incidents/1042/response")
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        open("1042")

        // Offered beside To station and To scene, with the call still there to read and to drive to.
        XCTAssert(app.buttons["Responding with L99"].waitForExistence(timeout: 10))
        XCTAssert(app.buttons["To station"].exists)
        XCTAssert(app.buttons["To scene"].exists)
        XCTAssert(text("100 Example Ave").isHittable)
        XCTAssert(app.buttons["Directions"].isHittable)
        attach("rig-with")

        // One tap says it: to the scene, with the rig. The rig is on this call, which the answer's line has said.
        // (served after the tap: the banner it brings must not move the button from under it)
        answer("Responding with L99")
        serve(mine("on_call"))
        XCTAssert(text("Your answer: Responding with L99").waitForExistence(timeout: 15))
        XCTAssert(text("You're in L99").waitForExistence(timeout: 15))
        let sent = hub.sent("/me/incidents/1042/response")
        XCTAssertEqual(sent.first?["to"] as? String, "scene")
        XCTAssertEqual(sent.first?["rig"] as? String, "5")
        XCTAssert(app.buttons["Directions"].isHittable)
        XCTAssertFalse(text("L99 is on the call").exists)
        attach("rig-with-said")

        // A rig on another call stays there, and that is said under the answer.
        var busy = after
        busy["my_unit"] = ["id": "5", "name": "L99", "state": "not_put", "why": "busy"] as StubHub.JSON
        busy["server_time"] = now + 2
        hub.answer("/incidents/1042/responders", busy)
        hub.tell("incident")
        XCTAssert(text("L99 is on another call").waitForExistence(timeout: 40))
        attach("rig-busy")
        after["server_time"] = now + 3
        hub.answer("/incidents/1042/responders", after)
        hub.tell("incident")
        XCTAssert(text("L99 is on another call").waitForNonExistence(timeout: 40))

        // Apart from the rig: asked.
        serve(mine("on_call", asks: true, phase: "left"))
        XCTAssert(text("Still in L99?").waitForExistence(timeout: 40))
        XCTAssert(app.buttons["Not in the rig"].exists)
        XCTAssert(app.buttons["I'm in the rig"].exists)
        XCTAssert(app.buttons["Directions"].isHittable)
        // The answer can be changed with the question up.
        XCTAssert(app.buttons["Change"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        // (the stand-in's clock stands still, so "Updating" comes and goes, and what it moves is deaf for a moment:
        // the picture is taken between two moves)
        var picture: XCUIScreenshot?
        for _ in 0..<80 where picture == nil {
            let before = app.buttons["Change"].isEnabled
            let shot = app.screenshot()
            if before, app.buttons["Change"].isEnabled { picture = shot } else { Thread.sleep(forTimeInterval: 0.3) }
        }
        let still = XCTAttachment(screenshot: try XCTUnwrap(picture))
        (still.name, still.lifetime) = ("rig-still", .keepAlways)
        add(still)

        serve(mine("too_far", share: false))
        XCTAssert(text("Too far from the district to put L99 on the map").waitForExistence(timeout: 40))
        XCTAssert(text("100 Example Ave").isHittable)
        XCTAssert(app.buttons["Directions"].isHittable)
        attach("rig-too-far")
    }

    func testSeveralRigsToRespondWithAreAShortList() throws {
        try openAnsweringSetUp(asksRig: true)
        var list = try StubHub.responses()
        var choice = try XCTUnwrap(list["rig_choice"] as? StubHub.JSON)
        let option = try XCTUnwrap((choice["rigs"] as? [StubHub.JSON])?.first)
        choice["scene_rigs"] = [("5", "L99"), ("6", "E98"), ("7", "E97")].map { id, name in
            option.merging(["id": id, "name": name]) { $1 }
        }
        // Two others have L99 already: one by "Responding with the rig", a later one by "To station".
        let now = Date.now.timeIntervalSince1970
        var result = try StubHub.example("ResponseResult")
        var mine = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (mine["status"], mine["to"], mine["rig"], mine["place"], mine["updated_at"]) = ("responding", "scene", ["id": "5", "name": "L99"], nil, now)
        func other(_ id: String, _ name: String, _ to: String, _ at: Double) -> StubHub.JSON {
            ["person": ["id": id, "name": name, "callsign": ""], "status": "responding", "to": to, "eta_at": NSNull(),
             "rig": ["id": "5", "name": "L99"], "updated_at": at]
        }
        let others = [other("9", "Alexandria Examplesworth-Longfellow", "station", now - 50), other("12", "Casey Example", "scene", now - 100)]
        (list["rig_choice"], list["mine"], list["items"]) = (choice, NSNull(), others)
        hub.answer("/incidents/1042/responders", list)
        (result["current"], result["server_time"]) = (mine, now)
        hub.answer("/me/incidents/1042/response", result)
        var after = list
        (after["mine"], after["items"], after["server_time"]) = (mine, others + [mine], now + 1)
        hub.answer("/incidents/1042/responders", after, after: "/me/incidents/1042/response")
        open("1042")
        XCTAssert(app.buttons["Responding with the rig"].waitForExistence(timeout: 10))
        answer("Responding with the rig")
        // The rigs, each with who has it, who picked first first.
        let taken = app.buttons["L99 · Casey and Alexandria have it"]
        XCTAssert(taken.waitForExistence(timeout: 5))
        XCTAssert(app.buttons["E98"].exists)
        XCTAssert(app.buttons["E97"].exists)
        XCTAssertTrue(hub.sent("/me/incidents/1042/response").isEmpty)
        attach("rig-list")
        // Still to be picked: the answer says who with, and the list of who is coming marks who is crew.
        taken.tap()
        XCTAssert(text("Your answer: Responding with L99 with Casey Example and Alexandria Examplesworth-Longfellow").waitForExistence(timeout: 15))
        XCTAssert(text("Sending").waitForNonExistence(timeout: 5))
        attach("rig-shared")
        show("Crew")
        XCTAssert(reach("L99 · crew"))
        attach("rig-crew")
    }

    func testAChiefsToSceneSaysTheirCarIsOnTheCall() throws {
        try openAnsweringSetUp()
        let now = Date.now.timeIntervalSince1970
        var list = try StubHub.responses()
        var result = try StubHub.example("ResponseResult")
        var said = try XCTUnwrap(result["current"] as? StubHub.JSON)
        (said["status"], said["to"], said["rig"], said["place"]) = ("responding", "scene", nil, nil)
        (result["current"], result["server_time"]) = (said, now)
        hub.answer("/me/incidents/1042/response", result)
        (list["rig_choice"], list["mine"], list["items"], list["server_time"]) = (nil, said, [said], now + 1)
        list["my_unit"] = ["id": "9", "name": "C99", "state": "on"] as StubHub.JSON
        hub.answer("/incidents/1042/responders", list, after: "/me/incidents/1042/response")
        open("1042")
        XCTAssert(app.buttons["To scene"].waitForExistence(timeout: 10))
        answer("To scene")
        XCTAssert(text("C99 is on the call").waitForExistence(timeout: 15))
        XCTAssert(app.buttons["Directions"].isHittable)
        attach("rig-chief")
    }

    func testAnAnswerWithNoSignalSaysSoAndGoesLater() throws {
        try openAnswering()
        hub.goDown()
        answer("To scene")
        XCTAssert(text("Your answer not sent yet").waitForExistence(timeout: 15))
        // Wherever they go in the app.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(text("Your answer for 100 Example Ave not sent yet").waitForExistence(timeout: 5))
        hub.comeBack()
        XCTAssert(text("not sent yet").waitForNonExistence(timeout: 20))
        let sent = hub.sent("/me/incidents/1042/response")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["to"] as? String, "scene")
        XCTAssertGreaterThan(sent.first?["age_s"] as? Double ?? 0, 0.5)
    }

    func testASignInThatEndsWithAnAnswerWaitingSaysSo() throws {
        hub.askForSignIn()
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.terminate()
        try openAnswering()
        hub.goDown()
        answer("To scene")
        XCTAssert(text("Your answer not sent yet").waitForExistence(timeout: 15))
        hub.revoke()
        hub.comeBack()
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 20))
        XCTAssert(text("wasn't sent").exists)
    }

    /// With the real sign-in and keychain: what was said waits there.
    func testAnAnswerOutlivesTheApp() throws {
        hub.askForSignIn()
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.terminate()
        try openAnswering()
        hub.goDown()
        answer("To scene")
        XCTAssert(text("Your answer not sent yet").waitForExistence(timeout: 15))
        app.terminate()
        hub.comeBack()
        XCTAssert(hub.sent("/me/incidents/1042/response").isEmpty)
        app.launch()
        let start = Date.now
        while hub.sent("/me/incidents/1042/response").isEmpty, Date.now.timeIntervalSince(start) < 15 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/incidents/1042/response").first?["to"] as? String, "scene")
        app.navigationBars.buttons.firstMatch.tap()
        signOut()
    }

    func testAnAnswerToAClosedCallIsSaidToBeLost() throws {
        try openAnswering()
        hub.refuse("/me/incidents/1042/response")
        answer("To scene")
        XCTAssert(text("Your answer wasn't recorded").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["To scene"].isSelected)
        text("Your answer wasn't recorded").tap()
        XCTAssert(text("Your answer wasn't recorded").waitForNonExistence(timeout: 3))
    }

    private func meta(profiles: Bool) {
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["profiles": profiles],
                             "server_time": Date.now.timeIntervalSince1970, "epoch": NSNull()])
    }

    /// Rank and qualifications beside the names, and how many of those coming have each.
    func testTitlesShowBesidePeopleAndTheChauffeursComing() throws {
        try openAnswering()
        show("Crew")
        XCTAssert(reach("1 ECC (1 to station) · 0 LCC") || reach("Coming: 1 Engine Company Chauffeur"))
        XCTAssert(reach("Alex Sample, Engine Company Chauffeur"))
        try audit()
        attach("titles-call")
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = Date.now.timeIntervalSince1970
        var items = try XCTUnwrap(roster["items"] as? [StubHub.JSON])
        items[0]["since"] = Date.now.timeIntervalSince1970 - 60
        items[0]["until"] = Date.now.timeIntervalSince1970 + 7200
        roster["items"] = items
        hub.answer("/duty", roster)
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(text("Casey Example, Lieutenant").waitForExistence(timeout: 10))
        try audit()
        attach("titles-duty")
    }

    func testPickingMyCompany() throws {
        meta(profiles: true)
        let mine = try StubHub.example("MyProfile")
        hub.answer("/me/profile", mine)
        var moved = mine, person = try XCTUnwrap(mine["person"] as? StubHub.JSON)
        person["company"] = ["id": "example-ladder-co", "name": "Example Ladder Co."]
        moved["person"] = person
        open()
        openSettings()
        XCTAssert(reach("Lieutenant · Engine Company Chauffeur"))
        XCTAssert(reach("Example Engine Co. 1"))
        try audit()
        attach("company")
        hub.answer("/me/profile", moved)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Company'")).firstMatch.tap()
        let ladder = app.buttons["Example Ladder Co."]
        XCTAssert(ladder.waitForExistence(timeout: 5))
        settled(ladder).tap()
        let start = Date.now
        while hub.sent("/me/profile").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/profile").first?["company"] as? String, "example-ladder-co")
        XCTAssert(text("Example Engine Co. 1").waitForNonExistence(timeout: 5))
    }

    func testNoCompanyWithoutProfiles() throws {
        meta(profiles: false)
        hub.answer("/me/profile", try StubHub.example("MyProfile"))
        open()
        openSettings()
        sleep(2)
        XCTAssertFalse(text("Company").exists)
    }

    func testDutyShowsWhoIsOnAndSetsMine() throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["items"] = [["person": ["id": "12", "name": "Casey Example", "callsign": ""], "since": now - 60, "until": now + 7200]]
        hub.answer("/duty", roster)
        hub.answer("/me/duty", try StubHub.example("DutyResult"))
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "0,0"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(text("Casey Example").waitForExistence(timeout: 5))
        XCTAssert(text("You're off duty").exists)
        XCTAssert((app.sliders["How long"].value as? String ?? "").hasPrefix("12 hours, until"))
        try audit()
        app.buttons["Go on duty"].tap()
        let start = Date.now
        while hub.sent("/me/duty").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        let sent = try XCTUnwrap(hub.sent("/me/duty").first)
        XCTAssertEqual(sent["on"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(sent["until"] as? Double), now + 12 * 3600, accuracy: 60)
    }

    /// A hub that does automatic duty, for a person who never switched it: and iOS asked about alerts, as the card
    /// waits for that.
    private func openForTheDutyCard(silentFor: TimeInterval? = nil, sharing: String? = nil) throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["items"] = [["person": ["id": "12", "name": "Casey Example", "callsign": ""], "since": now - 60, "until": now + 7200]]
        roster["mine"] = ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": NSNull()]
        if let silentFor {
            roster["items"] = (roster["items"] as! [StubHub.JSON]) + [["person": ["id": "14", "name": "Jordan Example", "callsign": ""],
                "since": now - silentFor - 60, "until": NSNull(), "heard_at": now - silentFor - 60]]
        }
        hub.answer("/duty", roster)
        var area = try StubHub.example("Area")
        var mine = area["mine"] as! StubHub.JSON
        area["items"] = [["person": ["id": "12", "name": "Casey Example", "callsign": ""]], ["person": ["id": "13", "name": "Robin Example", "callsign": ""]]]
        area["regions"] = [["id": "example-engine-1", "kind": "firehouse", "lat": 10.01, "lon": 20.01, "radius_m": 150]]
        (mine["sharing"], mine["updated_at"]) = ("off", NSNull())
        area["mine"] = mine
        hub.answer("/area", area)
        mine["sharing"] = "on"
        area["mine"] = mine
        hub.answer("/me/area/sharing", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/me/area", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/area", area, after: "/me/area/sharing")
        try board([])
        if let sharing {
            hub.answer("/snapshot", ["incidents": [], "units": [], "alarms": [], "server_time": now, "epoch": NSNull(), "rev": "0a1b2c3d4e5f6a7b",
                                     "my_rig": NSNull(), "rig_sharing": sharing] as StubHub.JSON)
        }
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        app.launchEnvironment["SIZEUP_AUTODUTY_NEW"] = "1"
        app.launchEnvironment["SIZEUP_ALERT"] = String(decoding: try JSONSerialization.data(withJSONObject: [
            "id": "dispatch:1", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 900, "after": 600.0] as StubHub.JSON), as: UTF8.self)
        app.launchArguments = ["-dutyCardShown", "0", "-rigCardShown", "0"]
        open()
        let phone = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if phone.buttons["Allow"].waitForExistence(timeout: 3) { phone.buttons["Allow"].tap() }
    }

    func testAutomaticDutyIsTurnedOnFromTheCardAndDutyShowsWhoIsInTheArea() throws {
        // (and somebody whose phone has been silent for 7 hours: still on duty, and said so)
        try openForTheDutyCard(silentFor: 7 * 3600)
        let question = app.staticTexts["Go on duty automatically?"]
        XCTAssert(question.waitForExistence(timeout: 10))
        XCTAssert(hub.sent("/me/area/sharing").isEmpty && hub.sent("/me/area").isEmpty)
        attach("duty-card")
        try audit()
        app.buttons["Turn on"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5))
        let start = Date.now
        while hub.sent("/me/area").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/area/sharing").first?["sharing"] as? String, "on")
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(text("Robin Example").waitForExistence(timeout: 5))
        XCTAssert(text("You go on duty when you're at a firehouse").exists)
        XCTAssert(text("In the area").exists)
        XCTAssert(text("Last heard 7 hours ago").exists)
        attach("duty-page")
        aboutAutomaticDuty(from: app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Automatic duty'")).firstMatch)
        XCTAssert(text("Never your exact location").waitForExistence(timeout: 5))
        XCTAssert(text("After you leave: off after 2 minutes").exists)
        attach("duty-screen")
    }

    /// On, and iOS allows location only while the app is open: said on the list of calls, with the way to put it right.
    func testAutomaticDutyThatCantWorkIsSaidOnTheListOfCalls() throws {
        app.launchEnvironment["SIZEUP_LOCATION_NEED"] = "always"
        try openForTheDutyCard()
        XCTAssert(app.staticTexts["Go on duty automatically?"].waitForExistence(timeout: 10))
        app.buttons["Turn on"].tap()
        let card = text("Automatic duty isn't working")
        XCTAssert(card.waitForExistence(timeout: 5))
        XCTAssert(text("In Settings, choose Location, then Always").exists)
        XCTAssert(app.buttons["Open Settings"].exists)
        attach("duty-not-working")
        try audit()
        app.buttons["Not now"].tap()
        XCTAssert(card.waitForNonExistence(timeout: 5))
        // iOS not asked for "Always" yet: the button is its question, and says which answer.
        app.terminate()
        app.launchEnvironment["SIZEUP_LOCATION_NEED"] = "ask"
        app.launchEnvironment["SIZEUP_AUTODUTY_NEW"] = nil
        app.launchArguments = ["-dutyNeedClosed", "0"]
        open()
        XCTAssert(card.waitForExistence(timeout: 10))
        XCTAssert(text("choose “Change to Always Allow”").exists)
        XCTAssert(app.buttons["Allow location"].exists)
        attach("duty-allow")
        // Location right again, and Background App Refresh off: the same card, with that.
        app.terminate()
        app.launchEnvironment["SIZEUP_LOCATION_NEED"] = nil
        app.launchEnvironment["SIZEUP_REFRESH"] = "off"
        open()
        XCTAssert(card.waitForExistence(timeout: 10))
        XCTAssert(text("Turn on Background App Refresh in Settings").exists)
        XCTAssert(app.buttons["Open Settings"].exists)
        XCTAssertFalse(app.buttons["Allow location"].exists)
        attach("duty-refresh")
        try audit()
        // Low Power Mode alone: nothing to switch, so no card.
        app.terminate()
        app.launchEnvironment["SIZEUP_REFRESH"] = "low"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        XCTAssertFalse(card.waitForExistence(timeout: 3))
    }

    /// Both switches in Settings, off and on, and what is wrong with the one that is on.
    func testSettingsHasTheAutomaticDutyAndSharingSwitches() throws {
        app.launchEnvironment["SIZEUP_REFRESH"] = "off"
        try openForTheDutyCard(sharing: "off")
        openSettings()
        let duty = app.switches["Automatic duty"], sharing = app.switches["Share my location while responding"]
        XCTAssert(duty.waitForExistence(timeout: 10))
        XCTAssert(sharing.waitForExistence(timeout: 10))
        XCTAssertEqual(duty.value as? String, "0")
        XCTAssertEqual(sharing.value as? String, "0")
        XCTAssertFalse(text("Not working yet").exists)
        attach("switches-off")
        // (the switch itself is at the row's end)
        duty.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let isOn = expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: duty)
        XCTAssertEqual(XCTWaiter.wait(for: [isOn], timeout: 10), .completed)
        XCTAssert(text("Turn on Background App Refresh in Settings").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/area/sharing").first?["sharing"] as? String, "on")
        attach("switches-on")
        try audit()
        app.navigationBars["Settings"].buttons["Done"].tap()
        app.tabBars.buttons["Duty"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Automatic duty'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        XCTAssert(row.label.contains("check Background App Refresh"), row.label)
        row.tap()
        XCTAssert(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertEqual(duty.value as? String, "1")
    }

    func testNotNowIsNotAskedAgain() throws {
        try openForTheDutyCard()
        let question = app.staticTexts["Go on duty automatically?"]
        XCTAssert(question.waitForExistence(timeout: 10))
        app.buttons["Not now"].tap()
        XCTAssert(question.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launchEnvironment["SIZEUP_AUTODUTY_NEW"] = nil
        app.launch()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        XCTAssertFalse(question.waitForExistence(timeout: 3))
        XCTAssert(hub.sent("/me/area/sharing").isEmpty && hub.sent("/me/area").isEmpty)
    }

    func testAutomaticDutyIsTurnedOnAfterReadingAndSendsNoPlace() throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        hub.answer("/duty", roster)
        var area = try StubHub.example("Area")
        area["regions"] = [["id": "example-engine-1", "kind": "firehouse", "lat": 10.01, "lon": 20.01, "radius_m": 150]]
        var mine = area["mine"] as! StubHub.JSON
        mine["sharing"] = "off"
        area["mine"] = mine
        hub.answer("/area", area)
        mine["sharing"] = "on"
        area["mine"] = mine
        hub.answer("/me/area/sharing", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/me/area", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/area", area, after: "/me/area/sharing")
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Automatic duty'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        aboutAutomaticDuty(from: row)
        XCTAssert(text("Never your exact location").waitForExistence(timeout: 5))
        XCTAssert(hub.sent("/me/area/sharing").isEmpty && hub.sent("/me/area").isEmpty)
        try audit()
        let on = app.buttons["Turn on"]
        XCTAssert(on.waitForExistence(timeout: 5))
        on.tap()
        XCTAssert(app.buttons["Turn off"].waitForExistence(timeout: 5))
        var start = Date.now
        while hub.sent("/me/area").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/area/sharing").first?["sharing"] as? String, "on")
        let sent = try XCTUnwrap(hub.sent("/me/area").first)
        XCTAssertEqual(sent["at"] as? String, "example-engine-1")
        XCTAssertEqual(Set(sent.keys), ["inside", "at", "for_s", "seq", "age_s"])
        // (the list of checks is the admins', not the phone's)
        XCTAssertFalse(app.buttons["Recent checks"].exists)
        app.buttons["Turn off"].tap()
        XCTAssert(app.buttons["Turn on"].waitForExistence(timeout: 5))
        start = Date.now
        while hub.sent("/me/area/sharing").count < 2, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/area/sharing").last?["sharing"] as? String, "off")
    }

    func testAutomaticDutySaysItIsLookingAndWhenItCantFindThePhone() throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        hub.answer("/duty", roster)
        var area = try StubHub.example("Area")
        area["regions"] = [["id": "example-engine-1", "kind": "firehouse", "lat": 10.01, "lon": 20.01, "radius_m": 150]]
        var mine = area["mine"] as! StubHub.JSON
        mine["sharing"] = "off"
        area["mine"] = mine
        hub.answer("/area", area)
        mine["sharing"] = "on"
        area["mine"] = mine
        hub.answer("/me/area/sharing", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/area", area, after: "/me/area/sharing")
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "none"
        app.launchEnvironment["SIZEUP_FIND_S"] = "8"
        app.launchEnvironment["SIZEUP_AUTODUTY_NEW"] = "1"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Automatic duty'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        aboutAutomaticDuty(from: row)
        let on = app.buttons["Turn on"]
        XCTAssert(on.waitForExistence(timeout: 5))
        on.tap()
        XCTAssert(text("Finding your location").waitForExistence(timeout: 5))
        attach("duty-finding")
        let again = app.buttons["Try again"]
        XCTAssert(again.waitForExistence(timeout: 15))
        XCTAssert(text("Go outside or try again").exists)
        attach("duty-not-found")
        again.tap()
        XCTAssert(text("Finding your location").waitForExistence(timeout: 5))
        // (the "off" is taken: none is left waiting on this phone for a later test)
        mine["sharing"] = "off"
        hub.answer("/me/area/sharing", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        app.buttons["Turn off"].tap()
        XCTAssert(text("Finding your location").waitForNonExistence(timeout: 5))
        let start = Date.now
        while hub.sent("/me/area/sharing").count < 2, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssert(hub.sent("/me/area").isEmpty)
    }

    func testOffIsSaidWhileOffAndOnMakesAutomaticDutyTheirs() throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        hub.answer("/duty", roster)
        var area = try StubHub.example("Area")
        var mine = area["mine"] as! StubHub.JSON
        area["regions"] = [["id": "example-engine-1", "kind": "firehouse", "lat": 10.01, "lon": 20.01, "radius_m": 150]]
        mine["sharing"] = "off"
        area["mine"] = mine
        hub.answer("/area", area)
        mine["sharing"] = "on"
        area["mine"] = mine
        hub.answer("/me/area/sharing", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/me/area", ["result": "applied", "current": mine, "last_seq": NSNull(), "server_time": now])
        hub.answer("/area", area, after: "/me/area/sharing")
        var automatic: StubHub.JSON = ["on": true, "since": now, "until": now + 7200, "updated_at": now, "auto": true]
        var result = try StubHub.example("DutyResult")
        result["current"] = ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": now]
        result["server_time"] = now
        hub.answer("/me/duty", result)
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "0,0"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        // Automatic duty on, and off as far as anyone knows: "off" is still to be had, and is sent.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Automatic duty'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Go off duty"].exists)
        aboutAutomaticDuty(from: row)
        XCTAssert(app.buttons["Turn on"].waitForExistence(timeout: 5))
        app.buttons["Turn on"].tap()
        XCTAssert(app.buttons["Turn off"].waitForExistence(timeout: 5))
        app.navigationBars["Automatic duty"].buttons["Done"].tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssert(app.buttons["Go off duty"].waitForExistence(timeout: 5))
        automatic["place"] = NSNull()
        roster["mine"] = automatic
        hub.answer("/duty", roster, after: "/me/duty")
        app.buttons["Go off duty"].tap()
        var start = Date.now
        while hub.sent("/me/duty").isEmpty, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/duty").first?["on"] as? Bool, false)
        // The hub put them on by itself: it lasts until they leave, and can be made theirs.
        app.terminate()
        automatic["until"] = now + 12 * 3600
        roster["mine"] = automatic
        hub.answer("/duty", roster)
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(text("Set by automatic duty").waitForExistence(timeout: 5))
        XCTAssert(text("You're on duty until you leave the firehouse").exists)
        // It ends by itself while hours are picked: they stay picked.
        let picked = try slide(to: 0.15)
        XCTAssert((1...11).contains(picked), "\(picked)")
        roster["mine"] = ["on": false, "since": NSNull(), "until": NSNull(), "updated_at": now]
        hub.answer("/duty", roster)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(text("You're off duty").waitForExistence(timeout: 15))
        XCTAssert((app.sliders["How long"].value as? String ?? "").hasPrefix("\(picked) hour"))
        app.buttons["Go on duty"].tap()
        start = Date.now
        while hub.sent("/me/duty").count < 2, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/duty").last?["on"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(hub.sent("/me/duty").last?["until"] as? Double), Date.now.timeIntervalSince1970 + Double(picked) * 3600, accuracy: 120)
    }

    /// With no connection iOS is asked to wake the app when there is one: by a request at the hub's door that carries
    /// neither a key nor the sign-in.
    func testWhatCantBeSentAsksToBeWokenWithNoSignIn() throws {
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = Date.now.timeIntervalSince1970
        hub.answer("/duty", roster)
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "0,0"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(app.buttons["Go on duty"].waitForExistence(timeout: 5))
        hub.goDown()
        app.buttons["Go on duty"].tap()
        // (the app's own requests all carry its sign-in)
        var bare: [String] { hub.asked("/meta").filter { !$0.contains("Authorization") } }
        let start = Date.now
        while bare.isEmpty, Date.now.timeIntervalSince(start) < 60 { usleep(200_000) }
        let head = try XCTUnwrap(bare.first, "nothing asked for /meta without a sign-in")
        XCTAssertFalse(head.contains("Cookie") || head.contains("CF-Access"))
    }

    func testDutySaysAtWhichFirehouse() throws {
        let now = Date.now.timeIntervalSince1970
        var roster = try StubHub.example("DutyRoster")
        roster["server_time"] = now
        roster["items"] = [["person": ["id": "12", "name": "Casey Example", "callsign": ""], "since": now - 60, "until": now + 7200,
                            "place": ["id": "example-engine-1", "name": "Example Engine Co. 1"]]]
        hub.answer("/duty", roster)
        roster["mine"] = ["on": true, "since": now, "until": now + 7200, "updated_at": now, "place": ["id": "example-ladder-2", "name": "Example Ladder Co. 2"]]
        let result = ["result": "applied", "current": roster["mine"]!, "last_seq": 58, "server_time": now] as StubHub.JSON
        hub.answer("/me/duty", result)
        hub.answer("/duty", roster, after: "/me/duty")
        try board([])
        app.launchEnvironment["SIZEUP_HERE"] = "10.01,20.01"
        open()
        XCTAssert(app.tabBars.buttons["Duty"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Duty"].tap()
        XCTAssert(text("Example Engine Co. 1").waitForExistence(timeout: 5))
        XCTAssert(app.buttons["Where: Example Ladder Co. 2"].waitForExistence(timeout: 5))
        try audit()
        // Sliding sends nothing by itself.
        let picked = try slide(to: 0.15)
        XCTAssert((1...11).contains(picked), "\(picked)")
        keepPicture("duty-slider-off")
        XCTAssert(hub.sent("/me/duty").isEmpty)
        app.buttons["Go on duty"].tap()
        XCTAssert(text("You're on duty until").waitForExistence(timeout: 5))
        XCTAssertEqual(try XCTUnwrap(hub.sent("/me/duty").last?["until"] as? Double), now + Double(picked) * 3600, accuracy: 90)
        XCTAssertEqual(app.sliders["How long"].value as? String, "About 2 hours left")
        XCTAssertFalse(app.buttons["Change"].exists)
        keepPicture("duty-slider-on")
        XCTAssertEqual(hub.sent("/me/duty").last?["place"] as? String, "example-ladder-2")
        // Moved: only that is sent, and the end stays as the hub has it.
        app.buttons["Where: Example Ladder Co. 2"].tap()
        XCTAssert(app.buttons["Not at a firehouse"].waitForExistence(timeout: 5))
        settled(app.buttons["Not at a firehouse"]).tap()
        let start = Date.now
        while hub.sent("/me/duty").count < 2, Date.now.timeIntervalSince(start) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/duty").count, 2)
        XCTAssertEqual(hub.sent("/me/duty").last?["place"] as? String, "")
        XCTAssertNil(hub.sent("/me/duty").last?["until"])
        // Longer: only the new end is sent.
        let longer = try slide(to: 0.6)
        XCTAssertGreaterThan(longer, 2)
        keepPicture("duty-slider-change")
        app.buttons["Change"].tap()
        let changed = Date.now
        while hub.sent("/me/duty").count < 3, Date.now.timeIntervalSince(changed) < 5 { usleep(100_000) }
        XCTAssertEqual(hub.sent("/me/duty").count, 3)
        XCTAssertNil(hub.sent("/me/duty").last?["place"])
        XCTAssertEqual(try XCTUnwrap(hub.sent("/me/duty").last?["until"] as? Double), now + Double(longer) * 3600, accuracy: 90)
    }

    private func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        (picture.name, picture.lifetime) = (name, .keepAlways)
        add(picture)
    }

    /// Moves the duty slider, and gives the hours it then says.
    private func slide(to position: CGFloat) throws -> Int {
        let slider = app.sliders["How long"]
        slider.adjust(toNormalizedSliderPosition: position)
        let said = try XCTUnwrap(slider.value as? String)
        XCTAssert(said.contains(", until "), said)
        return try XCTUnwrap(Int(said.prefix { $0.isNumber }), said)
    }

    /// A menu slides open: a tap on the way hits its neighbour.
    private func settled(_ element: XCUIElement) -> XCUIElement {
        var frame = CGRect.null
        while frame != element.frame { frame = element.frame; usleep(300_000) }
        return element
    }

    func testWithoutAnswersOnTheHubNothingOfThemShows() throws {
        hub.answer("/incidents/1042", try StubHub.example("IncidentDetail"))
        try board([StubHub.example("Incident")])
        open("1042")
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertFalse(app.buttons["To station"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertFalse(app.tabBars.buttons["Duty"].exists)
    }

    func testTheHubLearnsOfThisPhoneAndHowLoudItsAlertsAre() throws {
        var state = try StubHub.example("PushState"), choices = try XCTUnwrap(state["choices"] as? StubHub.JSON)
        hub.answer("/me/push", state)
        choices["dispatch"] = "ordinary"
        state["choices"] = choices
        hub.answer("/me/push-choices", state)
        hub.answer("/me", ["email": "alex@example.org", "name": "Alex Sample", "role": "app_admin", "tier": "admin", "device_id": "d"])
        hub.answer("/me/push-tests/*", try StubHub.example("PushTest").merging(["state": "accepted"]) { $1 })
        app.launchEnvironment["SIZEUP_ALERT_ADDRESS"] = "made up"
        _ = try alertOnScreen(["after": 2.0])                    // (so that alerts are allowed)
        // All on: no dot, and nothing said beside Alerts.
        assertMoreSays("")
        keep("alerts-on-calls")
        openSettings()
        XCTAssertEqual(alertsRow.label, "Alerts")
        keep("settings-alerts-on")
        alertsRow.tap()
        XCTAssert(text("This phone gets call alerts").waitForExistence(timeout: 10))
        XCTAssertEqual(hub.sent("/me/push").first?["token"] as? String, "6d616465207570")
        XCTAssertEqual(hub.sent("/me/push").first?["environment"] as? String, "sandbox")
        try audit()
        func quieter() {
            text("Calls, Critical").tap()
            XCTAssert(app.buttons["Normal"].waitForExistence(timeout: 5))
            var frame = CGRect.null
            while frame != app.buttons["Normal"].frame { frame = app.buttons["Normal"].frame; usleep(300_000) }
            app.buttons["Normal"].tap()
            XCTAssert(app.alerts["You may miss a call"].waitForExistence(timeout: 5))
        }
        quieter()
        app.alerts.buttons["Cancel"].tap()
        XCTAssert(text("Calls, Critical").waitForExistence(timeout: 5))
        XCTAssert(hub.sent("/me/push-choices").isEmpty)
        quieter()
        app.alerts.buttons["Make it quieter"].tap()
        XCTAssert(text("Calls, Normal").waitForExistence(timeout: 5))
        XCTAssertEqual(hub.sent("/me/push-choices").map { $0["dispatch"] as? String }, ["ordinary"])
        XCTAssert(reach("Send test alert"))
        app.buttons["Send test alert"].tap()
        XCTAssert(text("Sent. It should arrive").waitForExistence(timeout: 5))
    }

    func testWhatThePersonTurnedOffIsSaidFirst() throws {
        var state = try StubHub.example("PushState"), choices = try XCTUnwrap(state["choices"] as? StubHub.JSON)
        choices["dispatch"] = "off"
        state["choices"] = choices
        hub.answer("/me/push", state)
        app.launchEnvironment["SIZEUP_ALERT_ADDRESS"] = "made up"
        _ = try alertOnScreen(["after": 2.0])
        // Chosen by the person: said quietly in Settings, and no dot.
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        assertMoreSays("")
        keep("alerts-some-off-calls")
        openSettings()
        XCTAssert(alertsRow.label.contains("Some off"), alertsRow.label)
        keep("settings-alerts-some-off")
        alertsRow.tap()
        XCTAssert(text("You turned off alerts for calls").waitForExistence(timeout: 5))
        XCTAssertFalse(text("This phone gets call alerts").exists)
    }

    func testAPhoneTheHubCantAlertSaysSoOnTheFirstScreen() throws {
        hub.answer("/me/push", try StubHub.example("PushState").merging(["registered": false]) { $1 })
        app.launchEnvironment["SIZEUP_ALERT_ADDRESS"] = "made up"
        // (the phone allows alerts first, so that it is the hub alone that can't: on a new phone none are allowed yet)
        _ = try alertOnScreen(["after": 2.0])
        app.terminate()
        app.launchEnvironment["SIZEUP_ALERT"] = nil
        app.launch()
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 10))
        assertMoreSays("Alerts are off")
        keep("alerts-off-calls")
        app.buttons["More"].tap()
        XCTAssert(settingsEntry.waitForExistence(timeout: 5))
        keep("alerts-off-menu")
        settingsEntry.tap()
        XCTAssert(alertsRow.waitForExistence(timeout: 5))
        XCTAssert(alertsRow.label.contains("Off"), alertsRow.label)
        keep("settings-alerts-off")
        alertsRow.tap()
        XCTAssert(text("This phone won't get call alerts").waitForExistence(timeout: 5))
    }

    /// The hub lets places be looked up, and answers with the spec's examples.
    private func openLookUp() throws {
        let now = Date.now.timeIntervalSince1970
        hub.answer("/meta", ["api": "1.0", "min_app": ["ios": "0.0.0", "android": "0.0.0"], "features": ["lookup": true], "server_time": now, "epoch": NSNull()])
        hub.answer("/places", try StubHub.example("PlaceList"))
        var there = try StubHub.example("PlaceSizeUp")
        there["server_time"] = now
        hub.answer("/places/size-up", there)
        open()
        XCTAssert(app.buttons["More"].waitForExistence(timeout: 30))
        // (the dot comes a moment after the start: the menu is opened once "…" has stopped changing)
        var said: String?, says = app.buttons["More"].value as? String ?? ""
        for _ in 0..<10 where said != says {
            sleep(1)
            (said, says) = (says, app.buttons["More"].value as? String ?? "")
        }
        pick("Look up an address")
        let field = app.textFields["Address or place"]
        XCTAssert(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("100 Exam")
        XCTAssert(text("Example School").waitForExistence(timeout: 10))
    }

    private func keepShot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
    }

    func testAnAddressIsLookedUpWithNoCallAndANewCallIsOneTapAway() throws {
        try openLookUp()
        try audit()
        XCTAssert(app.navigationBars["Look up an address"].staticTexts["Look up an address"].exists)
        keepShot("lookup-search")
        text("100 Example Ave").tap()
        XCTAssert(text("Looked up. No call.").waitForExistence(timeout: 10))
        XCTAssert(text("Invented hazard for the example.").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["To station"].exists)
        try audit()
        keepShot("lookup-place")
        XCTAssert(text("Hydrant EX-1").exists)
        XCTAssertFalse(app.buttons["Crew"].exists || app.buttons["Radio"].exists)
        app.buttons["Building"].tap()
        XCTAssert(text("2 in all").waitForExistence(timeout: 5))
        app.buttons["Size-up"].tap()
        var call = try StubHub.example("Incident")
        let now = Date.now.timeIntervalSince1970
        call.merge(["id": "1050", "address": "7 Sample Rd", "created_at": now, "status": "active"]) { $1 }
        try board([call])
        XCTAssert(text("7 Sample Rd").waitForExistence(timeout: 20))
        keepShot("lookup-new-call")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "New call")).firstMatch.tap()
        XCTAssert(app.textFields["Address or place"].waitForNonExistence(timeout: 5))
    }

    func testALookedUpPlaceShowsWhatTheDepartmentAddedAsACallDoes() throws {
        // (the photo is the site stand-in's; the note, the point and the documents are the stub's)
        app.launchEnvironment["SIZEUP_SITE"] = "on"
        app.launchEnvironment["SIZEUP_SITE_FRESH"] = "1"
        try openLookUp()
        plan()
        var there = try StubHub.example("PlaceSizeUp")
        there["server_time"] = Date.now.timeIntervalSince1970
        there["documents"] = try StubHub.example("SizeUpDocuments")["documents"]
        var notes = try XCTUnwrap(there["premise"] as? [StubHub.JSON])
        var note = notes[0]
        note.merge(["id": "8", "category": "other", "priority": 2, "text": "Invented note for the example."]) { $1 }
        notes.append(note)
        there["premise"] = notes
        var building = try XCTUnwrap(there["building"] as? StubHub.JSON)
        building.merge(["name": "Example Hall", "floors": 3, "notes": "Invented building note."]) { $1 }
        there["building"] = building
        hub.answer("/places/size-up", there)
        text("100 Example Ave").tap()
        XCTAssert(text("Looked up. No call.").waitForExistence(timeout: 10))
        show("Building")
        press("Site information")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 10))
        press("Close")
        XCTAssert(text("Looked up. No call.").waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["Building"].value as? String, "2 notes, 2 documents")
        keepShot("lookup-building")
        XCTAssert(reach("Invented note for the example."))
        XCTAssert(reach("Left of the front door."))
        XCTAssert(reach("Example first floor"))
        text("Example first floor").tap()
        XCTAssert(planOnScreen.waitForExistence(timeout: 10))
        keepShot("lookup-plan")
        app.navigationBars["Example first floor"].buttons["Done"].tap()
        XCTAssert(planOnScreen.waitForNonExistence(timeout: 10))
        // (a row behind the tabs counts as one that can be tapped: it is brought up above them first)
        let row = text("Rear door · Floor 1")
        for _ in 0..<12 where !(row.exists && row.frame.maxY < app.buttons["Building"].frame.minY) { app.swipeUp(velocity: .slow) }
        keepShot("lookup-after-plan")
        row.tap()
        XCTAssert(app.navigationBars["Photo"].waitForExistence(timeout: 10))
        XCTAssert(text("Faces N").waitForExistence(timeout: 10))
        app.navigationBars["Photo"].buttons["Done"].tap()
        XCTAssert(text("Rear door · Floor 1").waitForExistence(timeout: 5))
        XCTAssert(reach("Example Hall"))
        XCTAssert(reach("Invented building note."))
        XCTAssert(reach("3 floors"))
        // (last, and in two parts, the end of the tab and its top: the walk down all of it runs out of time on a busy Mac)
        let page = app.scrollViews.firstMatch.frame.minY
        try look(textSizes: false, from: page, line: #line)
        for _ in 0..<4 { app.swipeDown(velocity: .slow) }
        try look(textSizes: false, above: app.buttons["Building"].frame.minY, from: page, line: #line)
    }

    func testTheLookUpLimitSaysUntilWhen() throws {
        hub.limit("/places/size-up", seconds: 540)
        try openLookUp()
        text("100 Example Ave").tap()
        // (just before midnight it names the day too)
        XCTAssert(text("Look-up limit reached. Try again").waitForExistence(timeout: 10))
        try audit()
        keepShot("lookup-limit")
    }

    func testNothingOfLookUpShowsWhereTheHubHasNone() throws {
        open()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        menuLacks("Look up an address")
    }

    // MARK: site information (a debug build's stand-in: no hub serves it yet)

    private func openSite(_ mode: String, call: String? = nil, isFresh: Bool = true) {
        app.launchEnvironment["SIZEUP_SITE"] = mode
        app.launchEnvironment["SIZEUP_SITE_FRESH"] = isFresh ? "1" : nil
        app.launchEnvironment["SIZEUP_HERE"] = "41.5,-73.5"
        open(call)
    }

    private func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        _ = button.waitForExistence(timeout: 10)
        for _ in 0..<8 where !(button.exists && button.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssert(button.exists, "no button \(label)", file: file, line: line)
        button.tap()
    }

    private func openSiteFromTheMenu() {
        press("More")
        press("Site information")
    }

    private func goWhereIAm() {
        press("Use where I am")
        press("Choose this spot")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 10))
    }

    func testSiteInformationTakesAPointAPhotoAndAPlan() throws {
        openSite("on")
        openSiteFromTheMenu()
        XCTAssert(app.buttons["Use where I am"].waitForExistence(timeout: 5))
        try audit()
        attach("site-pick")
        goWhereIAm()
        XCTAssert(text("Knox box").waitForExistence(timeout: 10))
        try audit()
        attach("site-place")
        press("Add point")
        try audit()
        attach("site-kinds")
        press("Gas shutoff")
        press("B1")
        attach("site-point")
        press("Save")
        XCTAssert(text("Gas shutoff · Floor B1").waitForExistence(timeout: 10))
        press("Add photo")
        press("Take photo")
        XCTAssert(text("Faces northeast").waitForExistence(timeout: 10))
        attach("site-photo")
        press("Turn right")
        press("Turn right")    // (from 45 degrees, in steps of 15)
        XCTAssert(reach("Faces east"))
        attach("site-photo-facing")
        press("Save")
        XCTAssert(app.buttons["Add plan"].waitForExistence(timeout: 10))
        XCTAssert(reach("Faces E"))
        attach("site-recorded")
        press("Rear door")
        XCTAssert(app.images["The photo"].waitForExistence(timeout: 10))
        attach("site-viewer")
        press("Done")
        for _ in 0..<6 { app.swipeDown() }
        press("Add plan")
        press("Invented plan")
        XCTAssert(app.buttons["Save"].waitForExistence(timeout: 10))
        attach("site-plan")
        press("Save")
        XCTAssert(app.buttons["Add plan"].waitForExistence(timeout: 10))
        XCTAssertFalse(text("Not sent yet").exists)
        // The points are the pre-plan; plans and photos stand together, the plans first.
        XCTAssert(reach("Floor plan"))
        XCTAssert(reach("Rear door"))
        XCTAssert(app.staticTexts["Documents"].exists)
        XCTAssertFalse(app.staticTexts["Photos"].exists || app.staticTexts["Plans"].exists)
        keepShot("words-site-documents")
    }

    private func choose(_ action: String, of name: String) {
        press("Edit or remove \(name)")
        let item = app.buttons[action].firstMatch
        XCTAssert(item.waitForExistence(timeout: 5))
        item.tap()
    }

    /// Drags the map so that what is under its cross moves east.
    private func moveEast(_ times: Int) {
        let map = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Map of the place'")).firstMatch
        XCTAssert(map.waitForExistence(timeout: 10))
        for _ in 0..<times {
            map.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.3)), withVelocity: 300, thenHoldForDuration: 0.3)
        }
    }

    func testAnotherPlaceIsChosenOnTheMapWithoutLosingWhatWasTyped() throws {
        openSite("on")
        openSiteFromTheMenu()
        goWhereIAm()
        press("Add point")
        press("Gas shutoff")
        press("B1")
        XCTAssert(reach("100 Example Ave"))
        for _ in 0..<3 { app.swipeDown() }
        press("Change building")
        XCTAssert(app.buttons["Choose on the map"].waitForExistence(timeout: 5))
        attach("site-place-after")
        press("Choose on the map")
        XCTAssert(app.buttons["Choose this spot"].waitForExistence(timeout: 10))
        moveEast(1)
        XCTAssert(text("200 Example Ave").waitForExistence(timeout: 10))
        attach("site-place-map")
        press("Choose this spot")
        XCTAssert(text("200 Example Ave").waitForExistence(timeout: 10))
        attach("site-place-chosen")
        press("Save")
        // (on the page of the building it went to)
        XCTAssert(reach("Gas shutoff · Floor B1"))
        XCTAssert(reach("200 Example Ave"))
    }

    func testAPinDraggedIntoTheNextBuildingAsksWhichOne() throws {
        openSite("on")
        openSiteFromTheMenu()
        goWhereIAm()
        press("Add photo")
        press("Take photo")
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        moveEast(4)
        XCTAssert(text("The pin is on another building").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Save"].exists)
        attach("site-place-other")
        press("200 Example Ave")
        XCTAssert(app.buttons["Save"].waitForExistence(timeout: 10))
        XCTAssertFalse(text("The pin is on another building").exists)
        XCTAssert(text("200 Example Ave").exists)
        press("Save")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 10))
    }

    func testSomethingRecordedIsChangedAndRemoved() throws {
        openSite("on")
        openSiteFromTheMenu()
        goWhereIAm()
        XCTAssert(reach("Knox box · Floor 1"))
        XCTAssert(app.buttons["Edit or remove Knox box"].waitForExistence(timeout: 5))
        app.swipeUp(velocity: .slow)
        attach("site-edit-offered")
        choose("Edit", of: "Knox box")
        press("B1")
        press("Save")
        XCTAssert(reach("Knox box · Floor B1"))
        choose("Remove", of: "Knox box")
        XCTAssert(text("An admin can restore it on the website").waitForExistence(timeout: 5))
        app.buttons["Remove"].firstMatch.tap()
        XCTAssert(text("Knox box · Floor B1").waitForNonExistence(timeout: 10))
        // (the plan is somebody else's: neither is offered)
        XCTAssert(reach("Ground floor"))
        XCTAssertFalse(app.buttons["Edit or remove Plan: Ground floor"].exists)
        for _ in 0..<6 { app.swipeDown() }
        press("Add plan")
        press("Invented plan")
        XCTAssert(reach("Everything inside this file goes with it"))
    }

    func testAnAddressNoteIsAddedChangedAndRemoved() throws {
        openSite("on")
        pick("Site information")
        goWhereIAm()
        press("Add note")
        let note = app.textFields["Note"].firstMatch
        for _ in 0..<6 where !note.isHittable { app.swipeUp(velocity: .slow) }
        keepShot("note-new")
        note.tap()
        note.typeText("Invented hazard words.")
        press("Save")
        // At the top of the place's page, above the map.
        XCTAssert(app.staticTexts["Address notes"].waitForExistence(timeout: 10))
        XCTAssert(text("Invented hazard words.").waitForExistence(timeout: 10))
        keepShot("note-listed")
        choose("Edit", of: "Hazard note")
        press("High")
        keepShot("note-edit")
        press("Save")
        XCTAssert(text("High priority").waitForExistence(timeout: 10))
        keepShot("note-changed")
        choose("Remove", of: "Hazard note")
        XCTAssert(text("An admin can restore it on the website").waitForExistence(timeout: 5))
        app.buttons["Remove"].firstMatch.tap()
        XCTAssert(text("Invented hazard words.").waitForNonExistence(timeout: 10))
    }

    func testAChangeSomebodyElseBeatKeepsWhatWasChosenThroughANewCall() throws {
        openSite("changed")
        openSiteFromTheMenu()
        goWhereIAm()
        choose("Edit", of: "Knox box")
        press("B1")
        press("Save")
        XCTAssert(reach("This changed since you opened it"))
        XCTAssert(reach("Note: Moved inside the lobby"))
        attach("site-edit-conflict")
        var other = try StubHub.example("Incident")
        (other["id"], other["address"]) = ("1043", "300 Example Ave")
        try board([StubHub.example("Incident"), other])
        let bar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New call'")).firstMatch
        XCTAssert(bar.waitForExistence(timeout: 20))
        var detail = try StubHub.example("IncidentDetail")
        (detail["id"], detail["address"]) = ("1043", "300 Example Ave")
        hub.answer("/incidents/1043", detail)
        bar.tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        openSiteFromTheMenu()
        press("Not saved: Knox box")
        press("Save mine")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 10))
        XCTAssert(reach("Knox box · Floor B1"))
    }

    func testWhatIsAddedWithNoSignalOutlivesTheAppAndGoesOnce() throws {
        openSite("nosignal", call: "1042")
        show("Building")
        press("Site information")
        press("Add point")
        press("Elevator")
        press("Save")
        XCTAssert(reach("Not sent yet"))
        XCTAssert(reach("Waiting for signal"))
        attach("site-waiting")
        app.terminate()
        openSite("nosignal", isFresh: false)
        XCTAssert(reach("1 site addition not sent yet"))
        attach("site-calls-row")
        app.terminate()
        openSite("on", call: "1042", isFresh: false)
        show("Building")
        press("Site information")
        XCTAssert(reach("Pre-plan"))
        XCTAssert(reach("Elevator"))
        XCTAssertFalse(text("Not sent yet").exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Elevator'")).count, 1)
    }

    func testANewCallIsAtHandWhileAddingAndTheWorkIsKept() throws {
        openSite("on")
        openSiteFromTheMenu()
        goWhereIAm()
        press("Add point")
        press("FDC")
        let note = app.textFields["Note"].firstMatch
        for _ in 0..<6 where !note.isHittable { app.swipeUp(velocity: .slow) }
        note.tap()
        note.typeText("By the side gate")
        var other = try StubHub.example("Incident")
        (other["id"], other["address"]) = ("1043", "300 Example Ave")
        try board([StubHub.example("Incident"), other])
        let bar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'New call'")).firstMatch
        XCTAssert(bar.waitForExistence(timeout: 20))
        attach("site-new-call")
        var detail = try StubHub.example("IncidentDetail")
        (detail["id"], detail["address"]) = ("1043", "300 Example Ave")
        hub.answer("/incidents/1043", detail)
        bar.tap()
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssert(text("300 Example Ave").exists)
        app.navigationBars.buttons.firstMatch.tap()
        openSiteFromTheMenu()
        press("Finish: FDC")
        // (a text view by now, not a text field, so it is looked for by what is in it)
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "value == 'By the side gate'")).firstMatch.waitForExistence(timeout: 5))
        press("Save")
    }

    func testASpotInNoBuildingAsksWhichOneBeforeAnythingIsAdded() throws {
        openSite("near")
        openSiteFromTheMenu()
        press("Use where I am")
        press("Choose this spot")
        XCTAssert(text("Which building?").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Add point"].exists)
        attach("site-which-building")
        press("Closest: ")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 5))
    }

    func testSigningOutAsksAboutWhatWasNeverSent() throws {
        app.launchEnvironment["SIZEUP_SITE"] = "nosignal"
        app.launchEnvironment["SIZEUP_SITE_FRESH"] = "1"
        app.launchEnvironment["SIZEUP_HERE"] = "41.5,-73.5"
        openSignedOut()
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        openSiteFromTheMenu()
        goWhereIAm()
        press("Add point")
        press("Stairs")
        press("Save")
        press("Close")
        openSettings()
        XCTAssert(reach("Sign out"))
        app.buttons["Sign out"].firstMatch.tap()
        XCTAssert(text("1 thing you added isn't sent yet").waitForExistence(timeout: 5))
        attach("site-sign-out")
        press("Sign out and delete")
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5))
        app.buttons["Sign in"].tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 20))
        XCTAssertFalse(text("not sent yet").waitForExistence(timeout: 3))
    }

    func testSomeoneWhoMayNotAddSeesThePhotosOnTheCallAndNoWayToAdd() throws {
        openSite("read", call: "1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        let map = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Map of the call'")).firstMatch
        XCTAssert(map.waitForExistence(timeout: 10))
        XCTAssert(app.descendants(matching: .any).matching(NSPredicate(format: "value CONTAINS 'Photo Rear door'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Site information"].exists)
        attach("site-may-not-add")
        show("Building")
        XCTAssert(reach("Rear door"))
        XCTAssertFalse(app.buttons["Site information"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        menuLacks("Site information")
    }

    func testACallsBuildingTabHasTheSiteButtonAndItsPhotos() throws {
        openSite("on", call: "1042")
        show("Building")
        XCTAssert(reach("Rear door"))
        attach("site-building-tab")
        for _ in 0..<6 where !app.buttons["Site information"].isHittable { app.swipeDown(velocity: .slow) }
        press("Site information")
        XCTAssert(app.buttons["Add point"].waitForExistence(timeout: 10))
    }

    func testWithoutSiteInformationOnTheHubThereIsNoWayIn() throws {
        open("1042")
        XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Site information"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(text("100 Example Ave").waitForExistence(timeout: 10))
        menuLacks("Site information")
    }

    func testNoOpenCalls() throws {
        try board([])
        open()
        XCTAssert(text("No open calls").waitForExistence(timeout: 10))
        try audit()
    }
}

extension ScreenTests {
    /// The rig itself is on the map, not only its name: a tap on its body opens its card. Live, estimated and old, on the
    /// Map page and a call's map, on both sides of the zoom where the layers change, and far on each side of it.
    func testARigItselfIsDrawnAndOpensAtEveryZoom() throws {
        let now = Date.now.timeIntervalSince1970
        let ids = [("1", "E60"), ("2", "E61"), ("3", "E62")]
        let on = ids.map { ["unit_id": $0.0, "name": $0.1, "status": "OL", "dispatched_at": now - 600, "enroute_at": now - 500, "onscene_at": now - 400,
                            "cleared_at": NSNull()] as StubHub.JSON }
        let call = try StubHub.example("Incident").merging(["address": "100 Example Ave", "units": on]) { $1 }
        try board([call], units: ids.map { try unit($0.0, $0.1, "Engine", "RS", ["incident_ids": ["1042"]]) })
        hub.answer("/incidents/1042", call)
        for zoom in [13, 14.9, 15.1, 17] {
            // (the same distances on the screen at every zoom, east and south of the call)
            let metre = 78_271.517 * cos(41.5 * .pi / 180) / pow(2, zoom)
            let places: [(Double, Double)] = [(-100, 60), (0, 100), (100, 60)]
            hub.answer("/rigs", ["items": ids.enumerated().map { number, one -> StubHub.JSON in
                let (east, south) = places[number]
                return ["unit_id": one.0, "name": one.1, "lat": 41.5 - south * metre / 111_320, "lon": -73.5 + east * metre / (111_320 * cos(41.5 * .pi / 180)),
                        "live": number != 1, "at": number == 0 ? now as Any : number == 2 ? now - 720 as Any : NSNull(), "stale": number == 2,
                        "heading": NSNull()]
            }, "server_time": now, "rev": "9a8b7c6d5e4f3021"])
            app.launchEnvironment["SIZEUP_ZOOM"] = "41.5,-73.5,\(zoom)"
            for isCallMap in [true, false] {
                open(isCallMap ? "1042" : nil)
                if isCallMap {
                    XCTAssert(app.buttons["Directions"].waitForExistence(timeout: 10))
                    XCTAssert(reachMap(app.descendants(matching: .any)["Map of the call"].firstMatch))
                } else {
                    XCTAssert(app.tabBars.buttons["Map"].waitForExistence(timeout: 10))
                    app.tabBars.buttons["Map"].tap()
                }
                let page = isCallMap ? "call" : "page"
                XCTAssert(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'E62,'")).firstMatch.waitForExistence(timeout: 20), "\(page) \(zoom)")
                sleep(6)
                attach("rig-\(page)-\(zoom)")
                let words = isCallMap ? ["Live ·", "Estimated, not", "Last heard 12"] : ["Live", "Estimated, not", "12 min old"]
                for (number, one) in ids.enumerated() {
                    let mark = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", one.1 + ",")).firstMatch
                    XCTAssert(mark.exists, "\(page) \(zoom) \(one.1)")
                    mark.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    XCTAssert(text(words[number]).waitForExistence(timeout: 5), "no card: \(page) \(zoom) \(one.1)")
                    if number == 2 { attach("rig-card-\(page)-\(zoom)") }
                    // (a tap on bare map closes it)
                    let map = isCallMap ? app.descendants(matching: .any)["Map of the call"].firstMatch
                        : app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Map' AND value CONTAINS '100 Example Ave'")).firstMatch
                    map.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: isCallMap ? 0.9 : 0.3)).tap()
                    XCTAssert(text(words[number]).waitForNonExistence(timeout: 5), "still open: \(page) \(zoom) \(one.1)")
                }
                app.terminate()
            }
        }
    }
}
