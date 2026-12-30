import Foundation
import GhosttyKit

struct ProgramStatus: Equatable {
  enum State: String {
    case idle, working, done, blocked, error, clear
  }

  let state: State
  var id = ""
  var app = ""
  var kind: String?
  var progress: Int?
  var title = ""
  var message = ""
}

extension ProgramStatus {
  init?(_ report: ghostty_program_status_s) {
    guard let name = report.state, let state = State(rawValue: String(cString: name)) else {
      return nil
    }
    self.init(
      state: state, id: report.id.text, app: report.app.text,
      kind: report.kind.map { String(cString: $0) },
      progress: report.progress < 0 ? nil : Int(report.progress),
      title: report.title.text, message: report.message.text)
  }
}

extension ghostty_status_text_s {
  fileprivate var text: String {
    String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
  }
}

struct ProgramStatuses {
  // A program can print an unlimited number of distinct IDs.
  private static let limit = 256
  private(set) var records: [ProgramStatus] = []

  mutating func apply(_ report: ProgramStatus) {
    if report.state == .clear {
      records.removeAll {
        report.id.isEmpty || $0.id == report.id || $0.id.hasPrefix(report.id + "/")
      }
      return
    }
    records.removeAll { $0.id == report.id }
    if records.count == Self.limit { records.removeFirst() }
    records.append(report)
  }

  var subtitle: String {
    guard let report = records.last(where: { $0.state == .blocked }) ?? records.last else {
      return ""
    }
    let name = report.title.isEmpty ? app(for: report) : report.title
    let state = report.kind.map { "Needs \($0)" } ?? report.state.rawValue.capitalized
    let progress = report.progress.map { " \($0)%" } ?? ""
    return [name, state + progress, report.message].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private func app(for report: ProgramStatus) -> String {
    if !report.app.isEmpty { return report.app }
    var path = report.id.split(separator: "/")
    while !path.isEmpty {
      path.removeLast()
      let parent = path.joined(separator: "/")
      if let ancestor = records.first(where: { $0.id == parent && !$0.app.isEmpty }) {
        return ancestor.app
      }
    }
    return report.id
  }
}
