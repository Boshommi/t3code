import SwiftUI
import T3Core

/// The MCP servers and skills this thread's sessions get. A switch that matches Settings follows
/// Settings again; the server keeps only the thread's own choices.
struct ThreadToolsView: View {
  let thread: ThreadModel
  @State private var tools: JSON?
  @State private var failure: String?
  @State private var query = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack {
        Text("MCP servers and skills").font(.scaled(13, weight: .semibold))
        Spacer()
        Button("Follow Settings") { save(ToolOverrides()) }.controlSize(.small).disabled(thread.details.tools.isEmpty)
          .help("Drop this thread's own choices")
      }
      Text("For this thread only, from its next message.").foregroundStyle(Theme.mutedForeground)
      if let tools {
        let (servers, skills) = (tools["mcpServers"]?.array ?? [], tools["skills"]?.array ?? [])
        if servers.isEmpty, skills.isEmpty {
          Text("Add servers and skills in Settings to use them here.").foregroundStyle(Theme.mutedForeground)
        } else {
          if skills.count > 12 { TextField("Filter", text: $query).textFieldStyle(.roundedBorder) }
          ScrollView {
            VStack(alignment: .leading, spacing: Zoom.px(2)) {
              list("MCP servers", servers, detail: "summary", \.mcpServers)
              list("Skills", skills, detail: "description", \.skills)
            }
          }
          .frame(maxHeight: Zoom.px(380))
        }
      } else if let failure {
        Text(failure).foregroundStyle(Theme.error)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .font(.scaled(12))
    .padding(Zoom.px(14))
    .frame(width: Zoom.px(360), alignment: .leading)
    .task(id: thread.details.tools) {
      do {
        tools = try await thread.connection.call("tools.list", payload: ThreadDetailsPayloads.thread(thread.threadId))
        failure = nil
      } catch {
        failure = SendFailure.describe(error)
      }
    }
  }

  @ViewBuilder private func list(
    _ title: String, _ entries: [JSON], detail: String, _ kind: WritableKeyPath<ToolOverrides, [String: Bool]>
  ) -> some View {
    let shown = query.isEmpty ? entries : entries.filter { $0["name"]?.string?.localizedStandardContains(query) == true }
    if !shown.isEmpty {
      Text(title).font(.scaled(11, weight: .medium)).foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(4))
      ForEach(shown, id: \.self) { entry in
        let name = entry["name"]?.string ?? ""
        let standard = entry["settingsEnabled"]?.bool ?? true
        let own = thread.details.tools[keyPath: kind][name]
        HStack(spacing: Zoom.px(8)) {
          VStack(alignment: .leading, spacing: 0) {
            Text(name).lineLimit(1)
            if let text = entry[detail]?.string, !text.isEmpty {
              Text(text).font(.scaled(11)).foregroundStyle(Theme.mutedForeground).lineLimit(1).help(text)
            }
          }
          Spacer(minLength: Zoom.px(4))
          if own != nil { Text("This thread").font(.scaled(10)).foregroundStyle(Theme.mutedForeground) }
          Toggle(
            name,
            isOn: Binding(
              get: { own ?? standard },
              set: { on in
                var next = thread.details.tools
                next[keyPath: kind][name] = on == standard ? nil : on
                save(next)
              })
          )
          .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.vertical, Zoom.px(3))
      }
    }
  }

  private func save(_ overrides: ToolOverrides) {
    Task { await thread.dispatch(ThreadCommands.setToolOverrides(threadId: thread.threadId, overrides)) }
  }
}
