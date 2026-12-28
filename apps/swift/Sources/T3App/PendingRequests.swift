import Foundation
import T3Core

/// A runtime request the agent is blocked on, with the turn item that
/// describes it (`approval_request` / `user_input_request`).
struct PendingRequest: Identifiable, Equatable {
  enum Kind: Equatable {
    case approval(ApprovalRequest)
    case input([UserInputQuestion])
  }

  let id: String
  let itemId: String
  let kind: Kind
  /// The provider process that asked has ended, so an answer reaches nobody.
  let gone: Bool
  /// Answered with a message, so it can also be put aside.
  let dismissible: Bool

  static func pending(in projection: JSON) -> [PendingRequest] {
    let requests = (projection["runtimeRequests"]?.array ?? []).filter { $0["status"]?.string == "pending" }
    guard !requests.isEmpty else { return [] }
    var items: [String: JSON] = [:]
    for item in projection["turnItems"]?.array ?? [] {
      if let request = item["requestId"]?.string { items[request] = item }
    }
    return requests.compactMap { request in
      guard let id = request.id, let item = items[id], let itemId = item.id else { return nil }
      let kind: Kind
      switch item["type"]?.string {
      case "approval_request": kind = .approval(ApprovalRequest(item))
      case "user_input_request": kind = .input((item["questions"]?.array ?? []).compactMap(UserInputQuestion.init))
      default: return nil
      }
      let response = request["responseCapability"]?["type"]?.string
      return PendingRequest(
        id: id, itemId: itemId, kind: kind, gone: response == "not_resumable",
        dismissible: response == "message" || item["responseMode"]?.string == "message")
    }
  }

  var isApproval: Bool { if case .approval = kind { true } else { false } }

  var noun: String {
    if case .approval = kind { return "Approval" }
    return "Answer"
  }
}

/// A subagent waiting for the reader, seen from the thread that started it.
struct ChildRequest: Identifiable, Equatable {
  let threadId: String
  let title: String
  let isApproval: Bool
  let isSideChat: Bool
  var id: String { threadId }

  /// Nil when the thread waits for nothing.
  init?(_ thread: JSON) {
    isApproval = Sidebar.hasPendingApprovals(thread)
    guard let id = thread.id, isApproval || Sidebar.hasPendingUserInput(thread) else { return nil }
    threadId = id
    isSideChat = thread["lineage"]?["sideChat"]?.bool == true
    title = thread["title"]?.string ?? "Subagent"
  }

  /// threadShell.ts `childThreadInputsTitle`.
  static func title(_ requests: [ChildRequest]) -> String {
    let approvals = requests.filter(\.isApproval).count
    let need = approvals == 0 ? "input" : approvals == requests.count ? "approval" : "you"
    let chats = requests.filter(\.isSideChat).count
    let kind = chats == requests.count ? "side chat" : chats == 0 ? "subagent" : "thread"
    return requests.count == 1 ? "\(kind.prefix(1).uppercased() + kind.dropFirst()) needs \(need)" : "\(requests.count) \(kind)s need \(need)"
  }
}

extension ThreadModel {
  /// `TimelineNotice.startup`, comparable so the transcript only hears of a change.
  struct Startup: Equatable {
    let instanceId: String
    let driver: String?
    let phase: String?

    init(_ startup: (instanceId: String, driver: String?, phase: String?)) {
      (instanceId, driver, phase) = startup
    }
  }

  /// What this thread's agents wait on, from the environment's thread list. Runs on every
  /// shell update, so it is published only when it changed.
  func follow(shell threads: [JSON]) {
    let waiting = threads.filter { !($0["pendingRuntimeRequest"] ?? .null).isNull }
    var requests: [ChildRequest] = []
    if !waiting.isEmpty {
      let byId = Dictionary(threads.compactMap { thread in thread.id.map { ($0, thread) } }, uniquingKeysWith: { _, last in last })
      requests = waiting.compactMap { child in
        guard let id = child.id, id != threadId, descends(child, in: byId) else { return nil }
        return ChildRequest(child)
      }
    }
    if requests != childRequests { childRequests = requests }
  }

  private func descends(_ thread: JSON, in threads: [String: JSON]) -> Bool {
    var current = thread
    // Bounded, so a lineage that points at itself cannot hang the app.
    for _ in 0..<16 {
      guard current["lineage"]?["relationshipToParent"]?.string == "subagent",
        let parent = current["lineage"]?["parentThreadId"]?.string
      else { return false }
      if parent == threadId { return true }
      guard let next = threads[parent] else { return false }
      current = next
    }
    return false
  }

  /// A subagent's own model, for answering it from here. The caller starts and stops it.
  func child(_ threadId: String) -> ThreadModel {
    ThreadModel(
      threadId: threadId, environment: environment, connection: connection, capabilities: capabilities, beside: true)
  }
}
