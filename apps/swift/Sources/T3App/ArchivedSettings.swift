import SwiftUI
import T3Core

/// Settings → Archive (`ArchivedThreadsPanel`).
struct ArchivedSettingsView: View {
  let scope: SettingsScope
  @State private var query = ""
  @State private var pending: Set<String> = []
  @State private var loading = true
  @State private var error: String?

  private struct Archived: Identifiable {
    let environmentKey: String
    let model: AppModel
    let shell: JSON
    let title: String
    let project: String
    let path: String
    let environment: String
    var id: String { "\(environmentKey)|\(threadId)" }
    var threadId: String { shell.id ?? "" }
    var createdAt: String { shell["createdAt"]?.string ?? "" }
    var archivedAt: String { shell["archivedAt"]?.string ?? createdAt }
  }

  private struct Shelf: Identifiable {
    let id: String
    let title: String
    let icon: ProjectIconInfo
    var threads: [Archived]
  }

  var body: some View {
    let (shelves, several) = shelves
    Group {
      if !shelves.isEmpty {
        WebInput("Search archived threads", text: $query, icon: .search) {
          if !query.isEmpty { WebButton(icon: .x, label: "Clear search", variant: .ghostMuted, size: .iconMicro) { query = "" } }
        }
        .onKeyPress(.escape) {
          guard !query.isEmpty else { return .ignored }
          query = ""
          return .handled
        }
        .settingsTarget("Archived threads")
        let found = shelves.compactMap { filter($0, several: several) }
        if found.isEmpty {
          WebPageEmpty("No matching archived threads", icon: .search, description: "Try another title, project, or environment.")
            .padding(.vertical, Zoom.px(48))
        }
        ForEach(found) { shelf in
          VStack(alignment: .leading, spacing: Zoom.px(10)) {
            HStack(spacing: Zoom.px(8)) {
              ProjectIconView(info: shelf.icon, size: 16)
              Text(shelf.title).textStyle(.base, .semibold).foregroundStyle(Theme.foreground).accessibilityAddTraits(.isHeader)
            }
            .frame(minHeight: Zoom.px(28)).padding(.horizontal, Zoom.px(16))
            LazyVStack(spacing: 0) {
              ForEach(shelf.threads) { thread in
                if thread.id != shelf.threads.first?.id { SettingsHairline() }
                row(thread, several: several)
              }
            }
            .padding(Theme.borderWidth).settingsCardStyle()
          }
        }
      } else if loading || error != nil {
        SettingsSection("Archived threads") {
          VStack(alignment: .leading, spacing: Zoom.px(4)) {
            HStack(spacing: Zoom.px(8)) {
              if loading { WebSpinner(size: 14, color: Theme.mutedForeground) } else { Icon(.archive, size: 14).foregroundStyle(Theme.mutedForeground) }
              Text(loading ? "Loading archived threads" : "Could not load archived threads").textStyle(.sm, .medium)
                .foregroundStyle(Theme.foreground)
            }
            Text(loading ? "Checking connected environments." : error ?? "").textStyle(.xs.leading(18)).foregroundStyle(Theme.mutedForeground)
          }
          .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
        }
      } else {
        WebPageEmpty(
          "No archived threads", icon: .archive, description: "Threads you archive stay here and can be restored at any time."
        ) {
          WebEmptyTiles {
            WebEmptyTile("Archive a thread", icon: .archive, description: "From its menu in the sidebar.")
            WebEmptyTile("Settled threads", icon: .checkCheck, description: "Cleared from Settled.")
          }
        }
        .padding(.top, Zoom.px(80))
        // What the page has left under the sentence that names its scope.
        .containerRelativeFrame(.vertical) { height, _ in max(0, height - Zoom.px(132)) }
      }
    }
    .task(id: scope.models.map(\.key)) { await load() }
  }

  private func row(_ thread: Archived, several: Bool) -> some View {
    let busy = pending.contains(thread.id)
    return SettingsRow(
      thread.title,
      description: "\(several ? "\(thread.environment) · " : "")Archived \(Self.ago(thread.archivedAt)) · Created \(Self.ago(thread.createdAt))"
    ) {
      WebButton(icon: .archiveX, label: "Unarchive \(thread.title)", variant: .outline, size: .iconSm, iconSize: 14) {
        act(.unarchive, thread)
      }
      .webDisabled(busy).webTooltip("Unarchive", describes: false)
      WebButton(icon: .trash2, label: "Delete \(thread.title)", variant: .destructiveOutline, size: .iconSm, iconSize: 14) {
        act(.delete, thread)
      }
      .webDisabled(busy).webTooltip("Delete", describes: false)
    }
    .webContextMenu {
      WebMenuItem("Unarchive", disabled: busy) { act(.unarchive, thread) }
      WebMenuItem("Delete", role: .destructive, disabled: busy) { act(.delete, thread) }
    }
  }

  private static func ago(_ iso: String) -> String {
    let label = IssueText.ago(iso)
    return label == "now" ? "just now" : label
  }

  private func load() async {
    loading = scope.models.contains { $0.archived == nil }
    error = nil
    let requests = scope.models.map { model in Task { await model.loadArchived() } }
    for request in requests { if let failure = await request.value { error = failure } }
    loading = false
  }

  private func act(_ action: ThreadAction, _ thread: Archived) {
    guard !pending.contains(thread.id) else { return }
    Task {
      let deletes = if case .delete = action { true } else { false }
      if deletes, ClientSettings.confirmThreadDelete {
        let question = "Delete thread \"\(thread.title)\"?\nThis permanently clears conversation history for this thread."
        guard await WebConfirm.ask(question, variant: .destructive) else { return }
      }
      pending.insert(thread.id)
      await thread.model.perform(action, threadId: thread.threadId)
      pending.remove(thread.id)
      if let failure = thread.model.actionError {
        WebToasts.show(
          .error, deletes ? "Failed to delete thread" : "Failed to unarchive thread", description: failure, stacked: true)
      }
    }
  }

  /// Threads by project, the newest first; projects that belong together share a shelf once there are several environments.
  private var shelves: ([Shelf], several: Bool) {
    let wanted = scope.project.map { Set($0.members) }
    var threads: [(ref: ProjectRef, thread: Archived)] = []
    for model in scope.models {
      let projects = Dictionary((model.archived?["projects"]?.array ?? []).map { ($0.id ?? "", $0) }) { first, _ in first }
      for shell in model.archived?["threads"]?.array ?? [] {
        let ref = ProjectRef(environment: model.key, projectId: shell["projectId"]?.string ?? "")
        guard let project = projects[ref.projectId], wanted?.contains(ref) != false else { continue }
        let thread = Archived(
          environmentKey: model.key, model: model, shell: shell, title: shell["title"]?.string ?? "", project: project["title"]?.string ?? "",
          path: project["workspaceRoot"]?.string ?? "", environment: scope.state.label(model))
        threads.append((ref, thread))
      }
    }
    let several = Set(threads.map(\.ref.environment)).count > 1
    var shelves: [Shelf] = []
    var places: [String: Int] = [:]
    for (ref, thread) in threads {
      let group = several ? scope.state.sidebar.first { $0.members.contains(ref) } : nil
      let id = group?.id ?? "\(ref.environment)|\(ref.projectId)"
      if let place = places[id] {
        shelves[place].threads.append(thread)
      } else {
        places[id] = shelves.count
        let icon = ProjectIconInfo(ref.projectId, title: thread.project, model: thread.model)
        shelves.append(Shelf(id: id, title: group?.title ?? thread.project, icon: icon, threads: [thread]))
      }
    }
    for index in shelves.indices {
      shelves[index].threads.sort { ($0.archivedAt, $0.threadId) > ($1.archivedAt, $1.threadId) }
    }
    return (shelves, several)
  }

  private func filter(_ shelf: Shelf, several: Bool) -> Shelf? {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = { (text: String) in text.localizedStandardContains(query) }
    guard !query.isEmpty, !matches(shelf.title) else { return shelf }
    let words = query.split(separator: " ").map(String.init)
    var found = shelf
    found.threads = shelf.threads.filter { thread in
      matches(thread.project) || matches(thread.path) || (several && matches(thread.environment))
        || words.allSatisfy { thread.title.localizedStandardContains($0) }
    }
    return found.threads.isEmpty ? nil : found
  }
}
