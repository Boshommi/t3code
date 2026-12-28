import SwiftUI
import T3Core

extension AppState {
  /// The checkouts of a project on the picked environment, or all of them.
  func checkouts(of section: ProjectSection, on machine: String?) -> [ProjectRef] {
    section.members.filter { (machine == nil || $0.environment == machine) && project($0) != nil }
  }

  func project(_ ref: ProjectRef) -> JSON? { environment(ref.environment)?.project(ref.projectId) }

  func mayEdit(_ members: [ProjectRef]) -> Bool {
    members.allSatisfy { member in environment(member.environment).map { SessionAccess.shared.allows("orchestration:operate", on: $0) } == true }
  }

  /// `updateProjectGroup`: one machine at a time, and nothing unless every one of them is connected.
  @discardableResult func update(_ members: [ProjectRef], failure: String, _ fields: (ProjectRef) -> [String: JSON]) async -> Bool {
    guard isReachable(members, failure: failure) else { return false }
    for member in members {
      guard let model = environment(member.environment) else { return false }
      let change = fields(member).merging(["type": "project.update", "projectId": .string(member.projectId)]) { $1 }
      if await model.mutateProject(change) { continue }
      let title = members.count > 1 ? "\(failure) on \(label(model))" : failure
      WebToasts.show(.error, title, description: model.actionError ?? "An error occurred.", stacked: true)
      model.actionError = nil
      return false
    }
    return true
  }

  private func isReachable(_ members: [ProjectRef], failure: String) -> Bool {
    for member in members {
      guard let model = environment(member.environment), model.phase == .live else {
        let name = environment(member.environment).map(label) ?? "the selected environment"
        WebToasts.show(.error, failure, description: "Connect \(name) and try again.", stacked: true)
        return false
      }
      if !SessionAccess.shared.allows("orchestration:operate", on: model) {
        WebToasts.show(.error, failure, description: "This connection cannot change projects in \(label(model)).", stacked: true)
        return false
      }
    }
    return true
  }

  /// `planProjectRemoval`: asks, then deletes only the threads the question counted. True once nothing of the
  /// project is left.
  func remove(_ members: [ProjectRef], of section: ProjectSection) async -> Bool {
    let failure = "Failed to remove project"
    guard isReachable(members, failure: failure) else { return false }
    // Read before asking: a later sequence would vouch for threads the question never counted.
    let threads = members.map { member in
      (environment(member.environment)?.snapshot?["threads"]?.array ?? []).filter { $0["projectId"]?.string == member.projectId }
    }
    let sequences = members.map { environment($0.environment)?.snapshot?["snapshotSequence"] ?? .null }
    guard await WebConfirm.ask(question(members, of: section, threads: threads.joined().count(where: Sidebar.isListed)), variant: .destructive),
      isReachable(members, failure: failure)
    else { return false }
    for (index, member) in members.enumerated() {
      guard let model = environment(member.environment) else { return false }
      var mutation: [String: JSON] = ["type": "project.delete", "projectId": .string(member.projectId), "force": true]
      if !sequences[index].isNull {
        mutation["expectedThreadIds"] = .array(threads[index].compactMap { $0.id.map(JSON.string) })
        mutation["snapshotSequence"] = sequences[index]
      }
      let title = model.project(member.projectId)?["title"]?.string ?? section.title
      if await model.mutateProject(mutation) { continue }
      WebToasts.show(.error, "Failed to remove \"\(title)\"", description: model.actionError ?? "An error occurred.", stacked: true)
      model.actionError = nil
      return false
    }
    return members.count == section.members.count
  }

  private func question(_ members: [ProjectRef], of section: ProjectSection, threads: Int) -> String {
    let whole = members.count == section.members.count
    let only = members.count == 1 ? members[0] : nil
    let project = only.flatMap(project)
    let subject = "\(whole ? "project" : "checkout") \"\(project?["title"]?.string ?? section.title)\""
    var lines = ["Remove \(subject)\(threads > 0 ? " and delete its \(threads) thread\(threads == 1 ? "" : "s")" : "")?"]
    if let only {
      lines.append("Path: \(project?["workspaceRoot"]?.string ?? "")")
      if let model = environment(only.environment) { lines.append("Environment: \(label(model))") }
    } else {
      lines.append("This removes \(members.count) grouped project entries.")
    }
    lines += [
      "\(threads > 0 ? "Those threads and any" : "Any") archived threads are deleted from T3 Code. Provider sessions are kept.",
      whole ? "This removes only the project entries, not the files on disk." : "Other entries in this grouped project are unaffected.",
      "This action cannot be undone.",
    ]
    return lines.joined(separator: "\n")
  }
}
