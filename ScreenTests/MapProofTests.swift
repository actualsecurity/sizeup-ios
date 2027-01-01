import XCTest

/// The streets from a file, with every request refused. The file is no part of the repository: its path comes in
/// `SIZEUP_TOWN` (`TEST_RUNNER_SIZEUP_TOWN` to xcodebuild), and without it these are skipped.
@MainActor final class MapProofTests: XCTestCase {
    /// The middle of the file's town.
    private static let centre = "42.3900,-71.1000"

    private func town() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["SIZEUP_TOWN"] else { throw XCTSkip("no town file given") }
        return URL(filePath: path)
    }

    private func open(_ file: URL, zoom: String, isNight: Bool = false, hasMarks: Bool = false, centre: String = MapProofTests.centre, hasRings: Bool = false, isStrip: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SIZEUP_BASEMAP"] = file.path
        app.launchEnvironment["SIZEUP_MAP_PROOF"] = "\(centre),\(zoom)"
        app.launchEnvironment["SIZEUP_SHAPES"] = ProcessInfo.processInfo.environment["SIZEUP_SHAPES"]
        if isNight { app.launchEnvironment["SIZEUP_MAP_NIGHT"] = "1" }
        if hasMarks { app.launchEnvironment["SIZEUP_MAP_MARKS"] = "1" }
        if hasRings { app.launchEnvironment["SIZEUP_MAP_RINGS"] = "1" }
        if isStrip { app.launchEnvironment["SIZEUP_MAP_STRIP"] = "1" }
        app.launch()
        return app
    }

    /// What the map says it draws from.
    private func source(_ app: XCUIApplication) -> String {
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        XCTAssert(map.waitForExistence(timeout: 30))
        return map.value as? String ?? ""
    }

    private func picture(_ name: String) {
        // (the tiles and the letters are drawn a moment after the map is there)
        Thread.sleep(forTimeInterval: 7)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// A file of the test's own beside the given one.
    private func copy(of data: Data, named name: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: name)
        try data.write(to: file, options: .atomic)
        return file
    }

    func testTheStreetsDrawFromTheFileWithNoNetwork() throws {
        let file = try town()
        for (look, isNight) in [("day", false), ("night", true)] {
            for zoom in [13, 15, 17] {
                let app = open(file, zoom: "\(zoom)", isNight: isNight)
                XCTAssert(source(app).hasSuffix(".pmtiles"), source(app))
                picture("\(look)-\(zoom)")
                app.terminate()
            }
        }
    }

    /// The call as the drawings have it, over the town's streets with invented marks.
    func testTheMarksOfACall() throws {
        let file = try town()
        // (buildings for them, and where to look: a file of the machine's own, as the town's is)
        let shapes = ProcessInfo.processInfo.environment["SIZEUP_SHAPES"]
        let said = try shapes.flatMap { try JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: $0))) as? [String: Any] }
        let centre = said?["centre"] as? String ?? Self.centre
        for (look, isNight) in [("day", false), ("night", true)] {
            for (zoom, rings) in [("15.6", false), ("15.6", true), ("17.6", false)] {
                let app = open(file, zoom: zoom, isNight: isNight, hasMarks: true, centre: centre, hasRings: rings)
                XCTAssert(app.descendants(matching: .any)["Call"].firstMatch.waitForExistence(timeout: 30))
                picture("marks-\(look)-\(rings ? "rings" : "plain")-\(zoom.replacingOccurrences(of: ".", with: "p"))")
                app.terminate()
            }
        }
    }

    /// A photo lying with other points: the list of them opens it.
    func testARowOfAStacksListOpensIt() throws {
        let file = try town()
        let app = XCUIApplication()
        app.launchEnvironment["SIZEUP_BASEMAP"] = file.path
        app.launchEnvironment["SIZEUP_MAP_PROOF"] = "\(Self.centre),17"
        app.launchEnvironment["SIZEUP_MAP_MARKS"] = "1"
        app.launchEnvironment["SIZEUP_MAP_PHOTO"] = "1"
        app.launch()
        let shutoff = app.descendants(matching: .any)["Gas shutoff"].firstMatch
        XCTAssert(shutoff.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 5)
        shutoff.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let row = app.buttons["row photo:1"]
        XCTAssert(row.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(source(app).contains("picked photo:1"), "nothing opens before a row is tapped")
        picture("stack-list")
        row.tap()
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        let said = NSPredicate { _, _ in (map.value as? String)?.contains("picked photo:1") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: said, evaluatedWith: map)], timeout: 10), .completed, "\(String(describing: map.value))")
    }

    /// The same rigs at the same places on the screen, farther out and closer in: one size until the real one is bigger.
    func testTheRigsAtEveryZoom() throws {
        let file = try town()
        for (look, isNight) in [("day", false), ("night", true)] {
            for zoom in ["13", "14", "15", "16", "17"] {
                let app = open(file, zoom: zoom, isNight: isNight, isStrip: true)
                XCTAssert(app.descendants(matching: .any)["E99"].firstMatch.waitForExistence(timeout: 30))
                picture("strip-\(look)-\(zoom)")
                app.terminate()
            }
        }
    }

    /// Ten rigs turning while the map goes out and in: what the app holds in memory, for the log.
    func testTheMemoryHeldWhileZoomingWithTenRigs() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SIZEUP_MAP_DRIVE"] = "1"
        app.launchEnvironment["SIZEUP_BASEMAP"] = try town().path
        app.launchEnvironment["SIZEUP_MAP_PROOF"] = "\(Self.centre),15"
        app.launch()
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        XCTAssert(map.waitForExistence(timeout: 30))
        let said = NSPredicate { _, _ in (map.value as? String)?.hasPrefix("memory") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: said, evaluatedWith: map)], timeout: 240), .completed)
        print("DRIVE", map.value as? String ?? "")
    }

    func testACutOffFileIsLeftAloneAndADamagedOneDoesNotCrash() throws {
        let whole = try Data(contentsOf: town())
        let cut = open(try copy(of: whole.prefix(whole.count / 2), named: "cut.pmtiles"), zoom: "15")
        XCTAssert(source(cut).hasPrefix("internet"), source(cut))
        let map = cut.descendants(matching: .any)["Proof map"].firstMatch
        let said = NSPredicate { _, _ in (map.value as? String)?.contains("Map not available") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: said, evaluatedWith: map)], timeout: 15), .completed, "\(String(describing: map.value))")
        picture("cut-off")
        cut.terminate()
        var damaged = whole
        let middle = damaged.count / 4
        damaged.replaceSubrange(middle..<middle * 3, with: Data(repeating: 0x5A, count: middle * 2))
        let app = open(try copy(of: damaged, named: "damaged.pmtiles"), zoom: "15")
        _ = source(app)
        picture("damaged")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testStreetsMissingAfterAMoveAreSaidToo() throws {
        let app = XCUIApplication()
        app.launchEnvironment["SIZEUP_BASEMAP"] = try town().path
        app.launchEnvironment["SIZEUP_MAP_PROOF"] = "\(Self.centre),15"
        app.launchEnvironment["SIZEUP_MAP_MOVE"] = "10.0,20.0"
        app.launch()
        XCTAssert(source(app).hasSuffix(".pmtiles"), source(app))
        Thread.sleep(forTimeInterval: 7)
        XCTAssertFalse(source(app).contains("Map not available"), source(app))
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        let said = NSPredicate { _, _ in (map.value as? String)?.contains("Map not available") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: said, evaluatedWith: map)], timeout: 25), .completed, "\(String(describing: map.value))")
        picture("moved-away")
    }

    func testAKeptFileThatDrawsNothingIsDropped() throws {
        var damaged = try Data(contentsOf: town())
        // (the header and the first directory as they were, everything after them spoilt)
        damaged.replaceSubrange(16384..<damaged.count, with: Data(repeating: 0x5A, count: damaged.count - 16384))
        let app = open(try copy(of: damaged, named: "spoilt.pmtiles"), zoom: "15")
        _ = source(app)
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        // (no signal here: the internet's tiles can't come either, and that is said)
        let said = NSPredicate { _, _ in (map.value as? String).map { $0.hasPrefix("internet") && $0.contains("Map not available") } == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: said, evaluatedWith: map)], timeout: 40), .completed, "\(String(describing: map.value))")
        picture("spoilt")
    }

    func testANewFileIsTakenUpWhileTheMapIsOpen() throws {
        let data = try Data(contentsOf: town())
        let file = try copy(of: data, named: "swapped.pmtiles")
        let app = open(file, zoom: "15")
        let before = source(app)
        XCTAssert(before.hasSuffix(".pmtiles"), before)
        Thread.sleep(forTimeInterval: 2)
        _ = try copy(of: data, named: "swapped.pmtiles")
        let map = app.descendants(matching: .any)["Proof map"].firstMatch
        let changed = NSPredicate { _, _ in (map.value as? String).map { $0 != before && $0.hasSuffix(".pmtiles") } == true }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: changed, evaluatedWith: map)], timeout: 15), .completed, "\(String(describing: map.value))")
        picture("swapped")
    }
}
