import XCTest
@testable import Gian

final class DiffLineTests: XCTestCase {
    func testGitHeadersAreLeftOutAndLinesAreClassified() {
        let diff = """
            diff --git a/x.swift b/x.swift
            index 1234567..89abcde 100644
            --- a/x.swift
            +++ b/x.swift
            @@ -1,3 +1,3 @@ struct X {
             let a = 1
            -let b = 2
            +let b = 3
            \\ No newline at end of file

            """
        let lines = DiffLine.parse(diff)
        XCTAssertEqual(lines.map(\.kind), [.hunk, .context, .removed, .added])
        XCTAssertEqual(lines.map(\.text), ["@@ -1,3 +1,3 @@ struct X {", " let a = 1", "-let b = 2", "+let b = 3"])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2, 3])
    }

    func testANewFilesPlusPlusPlusHeaderIsNotAnAddedLine() {
        let lines = DiffLine.parse("--- /dev/null\n+++ b/new.md\n@@ -0,0 +1,2 @@\n+# New\n+\n")
        XCTAssertEqual(lines.map(\.kind), [.hunk, .added, .added])
    }

    func testEmptyOrBinaryDiffsHaveNoLines() {
        XCTAssertEqual(DiffLine.parse(""), [])
        XCTAssertEqual(DiffLine.parse("diff --git a/i.png b/i.png\nBinary files a/i.png and b/i.png differ\n"), [])
    }
}
