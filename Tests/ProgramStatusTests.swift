import XCTest

final class ProgramStatusTests: XCTestCase {
  func testReplacementDropsOmittedFieldsAndInheritsNearestApp() {
    var statuses = ProgramStatuses()
    statuses.apply(.init(state: .working, app: "build"))
    statuses.apply(.init(state: .working, id: "build", app: "swift"))
    statuses.apply(
      .init(state: .blocked, id: "build/test", kind: "permission", progress: 40, message: "Allow?"))
    XCTAssertEqual(statuses.subtitle, "swift · Needs permission 40% · Allow?")
    statuses.apply(.init(state: .done, id: "build/test"))
    XCTAssertEqual(statuses.subtitle, "swift · Done")
  }

  func testClearRemovesOnlyTheRequestedTree() {
    var statuses = ProgramStatuses()
    statuses.apply(.init(state: .working, id: "job"))
    statuses.apply(.init(state: .blocked, id: "job/step"))
    statuses.apply(.init(state: .idle, id: "job2"))
    XCTAssertEqual(statuses.subtitle, "job/step · Blocked")
    statuses.apply(.init(state: .clear, id: "job"))
    XCTAssertEqual(statuses.records.map(\.id), ["job2"])
    statuses.apply(.init(state: .clear))
    XCTAssertEqual(statuses.subtitle, "")
  }

  func testRepetitionUpdatesOneRecordAndHistoryIsBounded() {
    var statuses = ProgramStatuses()
    for index in 0..<300 {
      statuses.apply(.init(state: .working, id: String(index)))
    }
    statuses.apply(.init(state: .idle, id: "150"))
    XCTAssertEqual(statuses.records.count, 256)
    XCTAssertEqual(statuses.records.first?.id, "44")
    XCTAssertEqual(statuses.records.last?.id, "150")
    XCTAssertEqual(statuses.records.last?.state, .idle)
  }
}
