import Foundation
import XCTest
@testable import InterviewMateCore

final class CodeDiffEngineTests: XCTestCase {

    // MARK: - Code Block Extraction

    func testExtractPrimaryCodeBlockHandlesLanguageTagsMultipleBlocksNestedAndStreamingFences() {
        // 1. Standard language-tagged solution block preferred over small snippet and empty block
        let markdown = """
        **Lead:** Use a dictionary for O(1) complement lookups.

        ```
        ```

        Example input:
        ```
        nums = [2, 7]
        ```

        ```swift
        func twoSum(_ nums: [Int], _ target: Int) -> [Int] {
            var seen: [Int: Int] = [:]
            for (i, n) in nums.enumerated() {
                if let j = seen[target - n] { return [j, i] }
                seen[n] = i
            }
            return []
        }
        ```
        """
        let extracted = CodeDiffEngine.extractPrimaryCodeBlock(from: markdown)
        XCTAssertEqual(
            extracted,
            """
            func twoSum(_ nums: [Int], _ target: Int) -> [Int] {
                var seen: [Int: Int] = [:]
                for (i, n) in nums.enumerated() {
                    if let j = seen[target - n] { return [j, i] }
                    seen[n] = i
                }
                return []
            }
            """
        )

        // 2. Untagged fenced block works cleanly
        let untagged = "Here:\n```\nlet x = 1\nlet y = 2\n```\n"
        XCTAssertEqual(CodeDiffEngine.extractPrimaryCodeBlock(from: untagged), "let x = 1\nlet y = 2")

        // 3. Nested shorter fence inside 4-backtick outer fence does not prematurely close
        let nested = """
        ````python
        doc = \"\"\"
        ```
        nested example
        ```
        \"\"\"
        def solve():
            return 42
        ````
        """
        let nestedExtracted = CodeDiffEngine.extractPrimaryCodeBlock(from: nested)
        XCTAssertTrue(nestedExtracted?.contains("nested example") == true)
        XCTAssertTrue(nestedExtracted?.contains("return 42") == true)

        // 4. Unclosed streaming fence still extracts cleanly
        let streaming = "**Lead:** Fix bounds check.\n\n```swift\nfunc clamp(_ x: Int) -> Int {\n    return max(0, x)"
        XCTAssertEqual(
            CodeDiffEngine.extractPrimaryCodeBlock(from: streaming),
            "func clamp(_ x: Int) -> Int {\n    return max(0, x)"
        )

        // 5. No code blocks returns nil
        XCTAssertNil(CodeDiffEngine.extractPrimaryCodeBlock(from: "Just plain prose with `inline` code."))
    }

    // MARK: - Line-Level Diff Computation

    func testComputeCodeDiffHandlesAdditionsRemovalsModificationsIdenticalAndEmpty() {
        // 1. Both empty
        XCTAssertEqual(CodeDiffEngine.computeCodeDiff(oldCode: "", newCode: ""), [])

        // 2. Empty old -> pure additions
        let created = CodeDiffEngine.computeCodeDiff(oldCode: "", newCode: "let a = 1\nlet b = 2")
        XCTAssertEqual(created.map(\.kind), [.added, .added])
        XCTAssertEqual(created.map(\.oldLineNumber), [nil, nil])
        XCTAssertEqual(created.map(\.newLineNumber), [1, 2])
        XCTAssertEqual(created.map(\.id), [0, 1])

        // 3. Empty new -> pure removals
        let deleted = CodeDiffEngine.computeCodeDiff(oldCode: "let a = 1\nlet b = 2", newCode: "")
        XCTAssertEqual(deleted.map(\.kind), [.removed, .removed])
        XCTAssertEqual(deleted.map(\.oldLineNumber), [1, 2])
        XCTAssertEqual(deleted.map(\.newLineNumber), [nil, nil])

        // 4. Identical code (including CRLF vs LF normalization)
        let identical = CodeDiffEngine.computeCodeDiff(
            oldCode: "line1\r\nline2\r\nline3",
            newCode: "line1\nline2\nline3"
        )
        XCTAssertEqual(identical.map(\.kind), [.unchanged, .unchanged, .unchanged])
        XCTAssertEqual(identical.map(\.oldLineNumber), [1, 2, 3])
        XCTAssertEqual(identical.map(\.newLineNumber), [1, 2, 3])

        // 5. Mixed modification, addition, and removal
        let oldCode = """
        func fib(_ n: Int) -> Int {
            if n <= 1 { return n }
            return fib(n - 1) + fib(n - 2)
        }
        """
        let newCode = """
        func fib(_ n: Int) -> Int {
            guard n > 1 else { return max(0, n) }
            var a = 0, b = 1
            for _ in 2...n { (a, b) = (b, a + b) }
            return b
        }
        """
        let diff = CodeDiffEngine.computeCodeDiff(oldCode: oldCode, newCode: newCode)

        // Sequential deterministic IDs
        XCTAssertEqual(diff.map(\.id), Array(0..<diff.count))

        // First and last lines unchanged
        XCTAssertEqual(diff.first?.kind, .unchanged)
        XCTAssertEqual(diff.first?.text, "func fib(_ n: Int) -> Int {")
        XCTAssertEqual(diff.last?.kind, .unchanged)
        XCTAssertEqual(diff.last?.text, "}")

        // Reconstructing old from unchanged + removed must equal exact old lines
        let reconstructedOld = diff.filter { $0.kind != .added }.map(\.text)
        XCTAssertEqual(reconstructedOld, oldCode.components(separatedBy: "\n"))

        // Reconstructing new from unchanged + added must equal exact new lines
        let reconstructedNew = diff.filter { $0.kind != .removed }.map(\.text)
        XCTAssertEqual(reconstructedNew, newCode.components(separatedBy: "\n"))

        // PromptBuilder protocol methods delegate cleanly to CodeDiffEngine
        let builder = PromptBuilder()
        XCTAssertEqual(builder.computeCodeDiff(oldCode: oldCode, newCode: newCode), diff)
        XCTAssertEqual(builder.extractPrimaryCodeBlock(from: "```swift\n\(newCode)\n```"), newCode)
    }
}
