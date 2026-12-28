import SwiftUI
import T3Core

/// Appearance → "Sidebar thread rows" (SidebarRowLayoutRow.tsx): this app's own row, or one the user arranges.
struct SidebarRowsSettingRow: View {
  private let rows = SidebarRows.shared
  @State private var customizing = false

  var body: some View {
    SettingsRow("Sidebar thread rows", description: "Choose what each thread row shows, and where.") {
      if rows.layout != nil { Button("Reset") { rows.set([:]) }.controlSize(.small) }
      Button("Customize…") { customizing = true }.controlSize(.small)
    }
    .onAppear { if Debug.settingsSheet("sidebar-rows") { customizing = true } }
    .sheet(isPresented: $customizing) { SidebarRowEditor { customizing = false } }
  }
}

/// Lines of `id` or `id:form`, saved as they change. Until the first change the app keeps its own row.
private struct SidebarRowEditor: View {
  let done: () -> Void
  private let rows = SidebarRows.shared

  private static let lines = [("top", "Top line"), ("middle", "Middle line"), ("bottom", "Bottom line"), ("hidden", "Hidden")]
  private static let maxSpacers = 6

  private var layout: SidebarRowLayout? {
    rows.layout ?? SidebarRowLayout(stored: ["top": ["projectIcon", "projectName", "spacer", "time"]])
  }

  private func tokens(_ line: String) -> [SidebarRowLayout.Token] {
    switch line {
    case "top": layout?.top ?? []
    case "middle": layout?.middle ?? []
    case "bottom": layout?.bottom ?? []
    default: layout?.hidden ?? []
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Sidebar thread rows").font(.headline)
        Text(
          rows.layout == nil
            ? "The sidebar shows this app's own row. Change anything here to use your layout instead."
            : "Drag items to reorder them, or pick another line."
        )
        .font(Theme.Text.sm).foregroundStyle(Theme.mutedForeground)
      }
      List {
        ForEach(Self.lines, id: \.0) { line, title in
          Section(title) {
            ForEach(tokens(line)) { token in row(token, line) }
              .onMove { from, to in
                var next = tokens(line)
                next.move(fromOffsets: from, toOffset: to)
                save([line: next])
              }
          }
        }
      }
      .frame(height: 400)
      Toggle("Give every row the same height", isOn: Binding(get: { layout?.keepsLines ?? false }, set: { save([:], keep: $0) }))
      HStack {
        Button("Add spacer") {
          let line = "bottom"
          save([line: tokens(line) + [.init(id: "new", item: .spacer, form: nil)]])
        }
        .disabled(Self.lines.flatMap { tokens($0.0) }.count { $0.item == .spacer } >= Self.maxSpacers)
        Button("Reset") { rows.set([:]) }.disabled(rows.layout == nil)
        Spacer()
        Button("Done", action: done).keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 460)
  }

  private func row(_ token: SidebarRowLayout.Token, _ line: String) -> some View {
    HStack(spacing: 8) {
      Text(Self.label(token.item)).font(Theme.Text.sm)
      Spacer(minLength: 0)
      if let form = token.form {
        Picker("Look", selection: Binding(
          get: { form },
          set: { next in
            save([line: tokens(line).map { $0.id == token.id ? .init(id: $0.id, item: $0.item, form: next) : $0 }])
          })
        ) {
          if token.item == .title {
            Text("One line").tag("truncate")
            Text("Wrap").tag("wrap")
          } else {
            Text("Icon and name").tag("wide")
            Text("Icon only").tag("compact")
          }
        }
        .settingsPicker()
      }
      Picker("Line", selection: Binding(get: { line }, set: { move(token, from: line, to: $0) })) {
        ForEach(Self.lines, id: \.0) { id, title in
          // Every row needs its title.
          if id != "hidden" || token.item != .title { Text(token.item == .spacer && id == "hidden" ? "Remove" : title).tag(id) }
        }
      }
      .settingsPicker()
    }
  }

  private func move(_ token: SidebarRowLayout.Token, from: String, to: String) {
    guard from != to else { return }
    save([from: tokens(from).filter { $0.id != token.id }, to: tokens(to) + [token]])
  }

  private func save(_ changes: [String: [SidebarRowLayout.Token]], keep: Bool? = nil) {
    var stored: [String: JSON] = [:]
    for (line, _) in Self.lines {
      stored[line] = .array((changes[line] ?? tokens(line)).map { .string($0.item.rawValue + ($0.form.map { ":\($0)" } ?? "")) })
    }
    if keep ?? layout?.keepsLines ?? false { stored["keep"] = ["middle", "bottom"] }
    rows.set(.object(stored))
  }

  private static func label(_ item: SidebarRowLayout.Item) -> String {
    switch item {
    case .title: "Thread title"
    case .projectIcon: "Project icon"
    case .projectName: "Project name"
    case .environment: "Environment"
    case .branch: "Branch and worktree"
    case .terminals: "Running terminals (not shown in this app)"
    case .pullRequest: "Pull request"
    case .issues: "Linked issues"
    case .agents: "Provider"
    case .subagents: "Running subagents"
    case .time: "Time and status"
    case .spacer: "Spacer"
    }
  }
}

/// Server settings that shape the thread list: groups, tags and workflows.
struct ThreadOrganisationSettingsSection: View {
  let model: AppModel

  var body: some View {
    let groups = model.capabilities["threadGroups"]?.bool == true
    let tags = model.hasSetting("hiddenThreadTags")
    let workflows = model.hasSetting("workflowsEnabled")
    if groups || tags || workflows {
      SettingsSection("Organization") {
        if groups {
          SettingsToggleRow(
            "Thread groups",
            description:
              "In the sidebar, choose Add to group… or Move to group…. Forks and agent-started threads join automatically. Subagents stay separate.",
            isOn: model.settingToggle("threadGroupsEnabled"))
        }
        if tags {
          SettingsRow("Hidden tags", description: "Tags whose threads the sidebar can hide, separated by commas.") {
            SettingsTextField(value: model.hiddenTags.joined(separator: ", "), placeholder: "None") { text in
              var seen: Set<String> = []
              let next = text.split(separator: ",").map { SettingsPatch.trimmed(String($0)) }.filter { !$0.isEmpty && seen.insert($0).inserted }
              await model.updateSettings(SettingsPatch.set("hiddenThreadTags", .array(next.map(JSON.string))))
            }
          }
          SettingsToggleRow("Hide tagged threads", isOn: model.settingToggle("hideTaggedThreads")).disabled(model.hiddenTags.isEmpty)
        }
        if workflows {
          SettingsToggleRow(
            "Workflows",
            description:
              "Run multi-step workflows from files in the workflows folder of this server's T3 home. While off, nothing in that folder runs; runs wait until it is on again.",
            isOn: model.settingToggle("workflowsEnabled"))
        }
      }
    }
  }
}
