import XCTest
@testable import LooseEndsCore

final class ProjectPageTests: XCTestCase {
    private func page(_ url: String?, _ title: String?, _ links: [String] = []) -> ProjectPage { ProjectPage(allowed: true, url: url, title: title, links: links) }

    func testAnOpenProjectGivesItsNameAddressAndSessions() {
        let open = page("https://claude.ai/epitaxy/project/chan_01Ab9?thread=cse_01ThreadOne", "Garden - Shed - Claude Code",
                        ["https://claude.ai/epitaxy/project/chan_01Ab9?thread=cse_01ThreadTwo", "https://claude.ai/epitaxy/project/chan_01Ab9"]).project
        XCTAssertEqual(open?.id, "chan_01Ab9"); XCTAssertEqual(open?.name, "Garden - Shed")
        XCTAssertEqual(open?.sessions, ["session_01ThreadOne", "session_01ThreadTwo"])
        XCTAssertEqual(page("https://claude.ai/code/project/chan_01Ab9", "Garden - Claude Code").project?.id, "chan_01Ab9")
    }
    func testAnythingElseIsNoProject() {
        XCTAssertNil(page(nil, nil).project)
        for url in ["https://claude.ai/epitaxy/session_01Ab12345", "https://example.com/epitaxy/project/chan_01Ab9", "https://claude.ai/epitaxy/project/chan_01Ab9/../x", "https://claude.ai/project/chan_"] { XCTAssertNil(page(url, "Garden - Claude Code").project, url) }
    }
    func testAPageWithoutItsTitleYetHasNoName() {
        for title in [nil, "", "Claude Code", "Claude", " - Claude Code"] { let open = page("https://claude.ai/code/project/chan_01Ab9", title).project; XCTAssertNotNil(open); XCTAssertNil(open?.name, title ?? "none") }
    }
    func testReadsWhatTheHelperWroteAndOnlyWhenItChanged() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("project.json"), pages = ProjectPages(file: file)
        XCTAssertNil(pages.next())
        try Data(#"{"allowed":true,"url":"https://claude.ai/code/project/chan_01Ab9","title":"Garden - Claude Code","links":[]}"#.utf8).write(to: file)
        let written = Date(timeIntervalSinceReferenceDate: 700_000_000); try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)
        let first = pages.next(); XCTAssertEqual(first?.name, "Garden"); XCTAssertEqual(first?.at, written, "an old file is no news"); XCTAssertNil(pages.next(), "nothing new")
        try Data(#"{"allowed":false}"#.utf8).write(to: file); XCTAssertNil(pages.next()); XCTAssertEqual(ProjectPages.allowed(file), false)
        try Data("not json".utf8).write(to: file); XCTAssertNil(pages.next()); XCTAssertNil(ProjectPages.allowed(file))
    }
}
