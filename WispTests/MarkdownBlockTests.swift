import XCTest
@testable import Wisp

final class MarkdownBlockTests: XCTestCase {
    func testParsesStandardTableSeparator() {
        let blocks = MarkdownBlock.parse("| Name | Value |\n| --- | :---: |\n| Wisp | 1 |")

        guard case .table(let headers, let rows) = blocks.first else {
            return XCTFail("Expected a Markdown table")
        }
        XCTAssertEqual(headers, ["Name", "Value"])
        XCTAssertEqual(rows, [["Wisp", "1"]])
    }

    /// 超长回答：前面照常排版，只有超出的部分是纯文本。整条一起翻成源码会让版面当场全变。
    func testOnlyTheTextBeyondTheLimitStaysPlain() {
        let short = MarkdownBlock.split("# Title\nbody", limit: 40)
        XCTAssertEqual(short.formatted, "# Title\nbody")
        XCTAssertEqual(short.plain, "")

        let cut = MarkdownBlock.split("# Title\nfirst line\nsecond line", limit: 22)
        XCTAssertEqual(cut.formatted, "# Title\nfirst line", "cuts at a line break, not inside a line")
        XCTAssertEqual(cut.plain, "second line")

        let unbroken = MarkdownBlock.split(String(repeating: "x", count: 50), limit: 40)
        XCTAssertEqual(unbroken.formatted.count, 40)
        XCTAssertEqual(unbroken.plain.count, 10)

        let long = "# Title\n" + String(repeating: "a line of text\n", count: 3_000)
        let parts = MarkdownBlock.split(long)
        XCTAssertLessThanOrEqual(parts.formatted.count, 40_000)
        XCTAssertEqual(parts.formatted + "\n" + parts.plain, long, "nothing is lost")
        guard case .heading = MarkdownBlock.parse(parts.formatted).first else {
            return XCTFail("The beginning of a long answer keeps its formatting")
        }
    }

    /// GFM 的分隔行每格至少一个短横：`|--|--|`、`|:-:|` 都算表格。
    func testParsesTableSeparatorsWithOneOrTwoDashes() {
        for separator in ["|--|--|", "|:-:|-|", "-|-", "| - | - |", "|:--|--:|"] {
            let source = "| A | B |\n\(separator)\n| 1 | 2 |"
            guard case .table(let headers, let rows) = MarkdownBlock.parse(source).first else {
                XCTFail("Expected a table for \(separator)")
                continue
            }
            XCTAssertEqual(headers, ["A", "B"], separator)
            XCTAssertEqual(rows, [["1", "2"]], separator)
        }
    }

    /// `- ` 开头的是列表项（GFM 里列表先于表格），不是分隔行。
    func testDoesNotTreatSingleDashesAsTableSeparator() {
        let blocks = MarkdownBlock.parse("A | B\n- | -")

        XCTAssertFalse(blocks.contains { block in
            if case .table = block { return true }
            return false
        })
    }
}
