import SwiftUI
import T3Core
import UniformTypeIdentifiers

/// The web's "Move to project…" picker: the server's other projects, and "No project".
struct MoveThreadSheet: View {
  let state: AppState
  let row: ThreadRow
  /// The project the thread was dropped on, listed first and chosen.
  let first: String?
  let close: () -> Void
  @State private var query = ""
  @State private var selected: String?

  private static let scratch = "scratch"

  private struct Target: Identifiable {
    let id: String
    let title: String
    let path: String
  }

  private var targets: [Target] {
    guard let model = state.environment(row.environment), let shell = model.shell(row.threadId) else { return [] }
    let projects = (model.snapshot?["projects"]?.array ?? []).filter { ThreadOrganise.canMove(shell, to: $0) && !model.isScratch($0) }
    let titles = Dictionary(
      state.sidebar.flatMap { section in section.members.map { ($0, section.title) } }, uniquingKeysWith: { first, _ in first })
    var targets = projects.map { project in
      Target(
        id: project.id ?? "",
        title: titles[ProjectRef(environment: row.environment, projectId: project.id ?? "")] ?? project["title"]?.string ?? "",
        path: project["workspaceRoot"]?.string ?? "")
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    if !(row.projectId.map { model.isScratch(model.project($0)) } ?? false) {
      targets.append(Target(id: Self.scratch, title: "No project", path: "Its own folder on the server"))
    }
    if let first, let index = targets.firstIndex(where: { $0.id == first }) { targets.insert(targets.remove(at: index), at: 0) }
    let query = query.trimmingCharacters(in: .whitespaces)
    return query.isEmpty
      ? targets : targets.filter { $0.title.localizedStandardContains(query) || $0.path.localizedStandardContains(query) }
  }

  var body: some View {
    let targets = targets
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Move “\(row.title)” to a project").font(.ui(.headline)).lineLimit(2)
        Text("Files don't move. The next turn works in the new project's folder.").font(Theme.Text.xs)
          .foregroundStyle(Theme.mutedForeground)
      }
      TextField("Search projects", text: $query).textFieldStyle(.roundedBorder)
      List(targets, selection: $selected) { target in
        HStack(spacing: Zoom.px(8)) {
          if target.id == Self.scratch { Image(systemName: "tray") } else { ProjectMonogram(name: target.title) }
          VStack(alignment: .leading, spacing: 1) {
            Text(target.title).lineLimit(1)
            Text(target.path).font(Theme.Text.xs2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
        }
        .tag(target.id)
      }
      .listStyle(.bordered)
      .overlay { if targets.isEmpty { Text("No other projects").foregroundStyle(.secondary) } }
      .frame(height: Zoom.px(240))
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
        Button("Move") { move(selected ?? targets.first?.id) }.keyboardShortcut(.defaultAction).disabled(targets.isEmpty)
      }
    }
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(420))
    .onAppear { selected = first ?? targets.first?.id }
    .onChange(of: query) { selected = self.targets.first?.id }
  }

  private func move(_ id: String?) {
    guard let id else { return }
    close()
    Task {
      await state.environment(row.environment)?.organise(
        "threads.moveWorkspace", ThreadOrganise.moveWorkspace(threadId: row.threadId, to: id == Self.scratch ? .scratch : .project(id)))
    }
  }
}

/// A thread row being dragged inside this window: onto a project to move it, onto a group to join it.
@MainActor enum ThreadDrag {
  /// Private to the app, so a row dropped on the composer or another app does nothing.
  static let type = UTType(exportedAs: "codes.t3.swift.thread-row")
  private(set) static var row: ThreadRow?

  static func provider(_ row: ThreadRow) -> NSItemProvider {
    self.row = row
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
      done(Data(row.id.utf8), nil)
      return nil
    }
    return provider
  }
}

extension View {
  /// Highlights while a thread row that `accepts` is over this view, and hands it over on drop.
  func threadDrop(accepts: @escaping (ThreadRow) -> Bool, perform: @escaping (ThreadRow) -> Void) -> some View {
    modifier(ThreadDropTarget(accepts: accepts, perform: perform))
  }
}

private struct ThreadDropTarget: ViewModifier {
  let accepts: (ThreadRow) -> Bool
  let perform: (ThreadRow) -> Void
  @State private var targeted = false

  func body(content: Content) -> some View {
    content
      .background(targeted ? Theme.primary.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(5)))
      .onDrop(of: [ThreadDrag.type], delegate: Delegate(accepts: accepts, perform: perform, targeted: $targeted))
  }

  private struct Delegate: DropDelegate {
    let accepts: (ThreadRow) -> Bool
    let perform: (ThreadRow) -> Void
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool { ThreadDrag.row.map(accepts) ?? false }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
      targeted = false
      guard let row = ThreadDrag.row, accepts(row) else { return false }
      perform(row)
      return true
    }
  }
}
