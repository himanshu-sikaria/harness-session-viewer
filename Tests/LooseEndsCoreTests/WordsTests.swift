import XCTest
@testable import LooseEndsCore

final class WordsTests: XCTestCase {
    func testModelNames() {
        let names = ["claude-opus-5-6": "Opus 5.6", "claude-opus-5[1m]": "Opus 5", "claude-sonnet-4-6": "Sonnet 4.6", "claude-haiku-4-5-20251001": "Haiku 4.5",
                     "claude-3-5-sonnet-20241022": "Sonnet 3.5", "example-model": "example-model"]
        for (id, name) in names { XCTAssertEqual(modelName(id), name, id) }
        for none in [nil, "", "<synthetic>"] { XCTAssertNil(modelName(none), none ?? "nil") }
    }

    func testTheFirstLineOfAMessageIsPlainWords() {
        XCTAssertEqual(firstLine("\n## **All** `tests` pass\nMore"), "All tests pass")
        XCTAssertEqual(firstLine("- See [the page](https://example.com/a) first"), "See the page first")
        XCTAssertEqual(firstLine("```\ncode\n```\n| a | b |\nDone with snake_case."), "Done with snake_case.")
        XCTAssertNil(firstLine(" \n---\n")); XCTAssertNil(firstLine("```\nonly code\n```"))
        XCTAssertEqual(firstLine(String(repeating: "a", count: 900))?.count, 240)
    }

    /// The address of a project's page has its id written another way.
    func testAProjectsIdInItsAddress() {
        XCTAssertEqual(projectID("11111111-2222-4333-8444-555555555555"), "chan_0137EWfXHPPeDwCqkCAyqKNk")
        XCTAssertEqual(projectID("00000000-0000-4000-8000-000000000001"), "chan_01111111114bZ6BZRUqUqZep", "always as long")
        for none in ["", "project-1", "../../x"] { XCTAssertNil(projectID(none), none) }
    }
}
