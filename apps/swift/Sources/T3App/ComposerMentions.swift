import Foundation
import T3Core

/// Records behind the thread links composers have inserted, by context id. A
/// message carries the ones its text still links to.
@MainActor enum ComposerMentions {
  private static var known: [String: JSON] = [:]

  static func remember(_ record: JSON) {
    if let id = record["contextId"]?.string { known[id] = record }
  }

  static func records(in text: String) -> [JSON] {
    ComposerReferences.contextIds(in: text).compactMap { known[$0] }
  }
}

extension AppModel {
  /// useComposerMenuItems.ts: threads, then models, then projects, ahead of files.
  func mentionSuggestions(_ query: String, threadId: String?) -> [ComposerSuggestion] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    return threadMentions(needle, except: threadId) + modelMentions(needle) + projectMentions(needle)
  }

  private func threadMentions(_ query: String, except current: String?) -> [ComposerSuggestion] {
    guard let environmentId = config["environment"]?["environmentId"]?.string else { return [] }
    let matches = (snapshot?["threads"]?.array ?? []).filter { thread in
      thread.id != current && (thread["archivedAt"] ?? .null).isNull && thread["handoff"]?["state"]?.string != "departed"
        && (thread["delegatedFrom"] ?? .null).isNull && thread["lineage"]?["relationshipToParent"]?.string != "subagent"
        && thread["lineage"]?["sideChat"]?.bool != true
        && (query.isEmpty || thread["title"]?.string?.localizedStandardContains(query) == true)
    }
    return matches.sorted { ($0["updatedAt"]?.string ?? "") > ($1["updatedAt"]?.string ?? "") }.prefix(5).compactMap { thread in
      guard let id = thread.id, let title = thread["title"]?.string else { return nil }
      let made = ComposerReferences.thread(environmentId: environmentId, threadId: id, title: title)
      ComposerMentions.remember(made.record)
      return ComposerSuggestion(
        id: "thread:\(id)", label: title,
        detail: thread["projectId"]?.string.flatMap { project($0)?["title"]?.string } ?? "Thread",
        insert: "@\(made.record["label"]?.string ?? title)", mark: .project(thread["projectId"]?.string.flatMap { project($0)?["title"]?.string } ?? "Thread"), serialized: made.link)
    }
  }

  /// composerModelMentions.ts: every word starts a word of the model's names;
  /// one letter would fill the menu and push files out of it.
  private func modelMentions(_ query: String) -> [ComposerSuggestion] {
    let words = query.lowercased().split { ":/- ".contains($0) }
    guard words.reduce(0, { $0 + $1.count }) >= 2 else { return [] }
    let shared = Set(Dictionary(grouping: providers, by: \.driver).filter { $0.value.count > 1 }.keys)
    var result: [(rank: Int, suggestion: ComposerSuggestion)] = []
    for provider in providers where provider.ready && provider.available {
      for model in provider.models where !model.isLegacy {
        let names = "\(model.name) \(model.shortName) \(model.id) \(provider.driver) \(provider.name)".lowercased()
          .split { !$0.isLetter && !$0.isNumber }
        guard words.allSatisfy({ word in names.contains { $0.hasPrefix(word) } }) else { continue }
        let token = shared.contains(provider.driver) ? "@\(model.name) (\(provider.name))" : "@\(model.name)"
        result.append((
          model.name.localizedCaseInsensitiveContains(query) ? 0 : 1,
          ComposerSuggestion(
            id: "model:\(provider.id):\(model.id)", label: model.name, detail: provider.name, insert: token, mark: .provider(provider.driver),
            serialized: ComposerReferences.model(instanceId: provider.id, model: model.id))))
      }
    }
    return result.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.prefix(8)
      .map(\.element.suggestion)
  }

  private func projectMentions(_ query: String) -> [ComposerSuggestion] {
    guard !query.isEmpty else { return [] }
    let matches = (snapshot?["projects"]?.array ?? []).compactMap { project -> (Int, ComposerSuggestion)? in
      guard let title = project["title"]?.string, let root = project["workspaceRoot"]?.string,
        (project["archivedAt"] ?? .null).isNull, project["isScratch"]?.bool != true,
        root != config["scratchWorkspaceRoot"]?.string
      else { return nil }
      let folder = root.split(separator: "/").last.map(String.init) ?? root
      let exact = [title, folder].contains { $0.caseInsensitiveCompare(query) == .orderedSame }
      guard exact || title.localizedStandardContains(query) || folder.localizedStandardContains(query) else { return nil }
      return (
        exact ? 0 : 1,
        ComposerSuggestion(
          id: "project:\(root)", label: title, detail: root, insert: "@\(title)", mark: .project(title),
          serialized: ComposerReferences.fileLink(root))
      )
    }
    return matches.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.prefix(5).map(\.element.1)
  }
}
