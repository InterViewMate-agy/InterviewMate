import XCTest
@testable import InterviewMateCore

final class InterviewMateCoreTests: XCTestCase {
    func testCoreVersionIsNonEmpty() {
        XCTAssertFalse(InterviewMateCoreModule.version.isEmpty)
    }
}
