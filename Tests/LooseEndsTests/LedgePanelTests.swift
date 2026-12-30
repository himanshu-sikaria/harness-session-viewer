import XCTest
@testable import LooseEnds

final class LedgePanelTests: XCTestCase {
    func testCatchesClickOnlyOverACharacter() {
        let hits = [CGRect(x: 100, y: 60, width: 78, height: 120)]
        XCTAssertTrue(catchesClick(at: CGPoint(x: 140, y: 100), hits: hits))
        XCTAssertFalse(catchesClick(at: CGPoint(x: 300, y: 100), hits: hits))
        XCTAssertFalse(catchesClick(at: CGPoint(x: 140, y: 100), hits: []))
    }
    func testFrameSitsAboveTheDockAndFollowsTheScreen() {
        XCTAssertEqual(ledgeFrame(visible: CGRect(x: 0, y: 70, width: 1440, height: 800)), CGRect(x: 0, y: 70, width: 1440, height: 460))
        XCTAssertEqual(ledgeFrame(visible: CGRect(x: 60, y: 0, width: 2500, height: 1400)), CGRect(x: 60, y: 0, width: 2500, height: 460))
    }
    func testStripHidesBehindTheMainWindow() {
        var strip = LedgeState(on: true)
        XCTAssertTrue(strip.shows)
        strip.windowInFront = true
        XCTAssertFalse(strip.shows)
        strip.windowInFront = false
        XCTAssertTrue(strip.shows)
    }
    func testShortcutShowsAStripHiddenByTheWindow() {
        var strip = LedgeState(on: true, windowInFront: true)
        strip.toggle()
        XCTAssertTrue(strip.shows)
        strip.toggle()
        XCTAssertFalse(strip.shows)
        XCTAssertFalse(strip.on)
    }
    func testShortcutHidesWhateverIsUpAndBringsTheSameBack() {
        for place in [WindowPlace.closed, .behind, .front] {
            var all = HideAll()
            XCTAssertEqual(all.press(stripShows: place != .front, window: place), .hide)
            XCTAssertEqual(all.press(stripShows: false, window: .closed), .bringBack(place))
            XCTAssertEqual(all.press(stripShows: true, window: .closed), .hide, "ready for the next time")
        }
    }
    func testShortcutBringsTheStripWhenNothingWasUp() {
        var all = HideAll()
        XCTAssertEqual(all.press(stripShows: false, window: .closed), .bringBack(.closed))
    }
    func testNothingShowsTheStripWhileEverythingIsHidden() {
        var strip = LedgeState(on: true, windowInFront: true, hidden: true)
        strip.windowInFront = false
        XCTAssertFalse(strip.shows, "the window going away must not uncover it")
        strip.toggle()
        XCTAssertTrue(strip.shows, "asking for the strip itself still works")
    }
    func testPagePointCountsFromTheTop() {
        XCTAssertEqual(pagePoint(CGPoint(x: 70, y: 80), in: CGRect(x: 60, y: 70, width: 1000, height: 350)), CGPoint(x: 10, y: 340))
        XCTAssertNil(pagePoint(CGPoint(x: 70, y: 500), in: CGRect(x: 60, y: 70, width: 1000, height: 350)))
    }
}
