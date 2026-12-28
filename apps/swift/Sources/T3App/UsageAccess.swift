import SwiftUI
import T3Core
import T3Net

/// Consent to read an agent's local usage files (client-runtime
/// state/usageAccess.ts). Servers skip agents without an answer and list them
/// in a summary's `accessRequests`, so until then their totals are empty.
enum UsageAccess {
  /// What showing an agent in Usage does; nil for one whose usage T3 Code can't read.
  static func sentence(_ driver: String) -> String? {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Counts its session history, and uses its sign-in to check limits."
    case "opencode": "Counts its usage history, and uses its Go key to check limits."
    case "cursor": "Gets your usage and limits from Grok Build."
    case "codex", "pi", "muse", "githubCopilot": "Counts its session history on your Usage page."
    default: nil
    }
  }

  static func reads(_ driver: String) -> String {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Session history and sign-in"
    case "opencode": "Usage database and Go key"
    case "cursor": "Account usage from Grok Build"
    default: "Session history"
    }
  }

  struct Prompt: Identifiable {
    let model: AppModel
    let environment: String
    let instanceId: String
    let driver: String
    let name: String
    let id: String
  }

  /// `unansweredUsageAccessRequests`: the summary's list, against the live
  /// settings, since a scan may have begun before the last answer.
  @MainActor static func prompts(_ model: AppModel, label: String, summary: JSON?) -> [Prompt] {
    let live = model.config["providers"]?.array ?? []
    guard !model.serverSettings.isNull, SessionAccess.shared.allows("providers:manage", on: model) else { return [] }
    return (summary?["accessRequests"]?.array ?? []).compactMap { request in
      guard let id = request["instanceId"]?.string, let driver = request["driver"]?.string,
        model.serverSettings["providerInstances"]?[id]?["usageAccess"] == nil,
        let provider = live.first(where: { $0["instanceId"]?.string == id }), provider["enabled"]?.bool == true
      else { return nil }
      return Prompt(
        model: model, environment: label, instanceId: id, driver: driver,
        name: provider["displayName"]?.string ?? ProviderDriver.label(driver) ?? driver, id: "\(model.key)\n\(id)")
    }
  }
}

/// "Show agent usage?" (UsageAccessDialog.tsx `UsageAccessQuestion`): the page's content until each agent has an answer.
struct UsageAccessQuestion: View {
  let prompts: [UsageAccess.Prompt]
  let answered: () -> Void
  @State private var declined: Set<String> = []
  @State private var saving = false

  var body: some View {
    let environments = prompts.reduce(into: [String]()) { if !$0.contains($1.model.key) { $0.append($1.model.key) } }
    VStack(alignment: .leading, spacing: Zoom.px(20)) {
      VStack(alignment: .leading, spacing: Zoom.px(4)) {
        Text("Show agent usage?").textStyle(.xl.leading(times: TextStyle.snug), .semibold).foregroundStyle(Theme.foreground)
          .accessibilityAddTraits(.isHeader)
        Text("T3 Code reads these from each agent, system-wide. Pick which agents to allow.")
          .textStyle(.sm).foregroundStyle(Theme.mutedForeground)
      }
      VStack(alignment: .leading, spacing: Zoom.px(16)) {
        ForEach(environments, id: \.self) { key in
          let group = prompts.filter { $0.model.key == key }
          VStack(alignment: .leading, spacing: Zoom.px(8)) {
            if environments.count > 1 {
              Text(group[0].environment).textStyle(.xs, .medium).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(4))
            }
            SettingsCard { ForEach(group, content: row) }
          }
        }
      }
      HStack(spacing: Zoom.px(8)) {
        Spacer(minLength: 0)
        WebButton("Don't allow", variant: .outline) { Task { await answer(allowing: false) } }
        WebButton("Allow") { Task { await answer(allowing: true) } }
          .disabled(prompts.allSatisfy { declined.contains($0.id) })
      }
    }
    .disabled(saving)
    .frame(maxWidth: Zoom.px(384))
    .containerRelativeFrame(.vertical, alignment: .center) { height, _ in min(Zoom.px(544), height * 0.8) }
    .frame(maxWidth: .infinity)
  }

  private func row(_ prompt: UsageAccess.Prompt) -> some View {
    HStack(spacing: Zoom.px(12)) {
      ProviderMarkView(driver: prompt.driver).frame(width: Zoom.px(20), height: Zoom.px(20))
      VStack(alignment: .leading, spacing: Zoom.px(2)) {
        Text(prompt.name).textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
        Text(UsageAccess.reads(prompt.driver)).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebSwitch(
        isOn: Binding { !declined.contains(prompt.id) } set: { if $0 { declined.remove(prompt.id) } else { declined.insert(prompt.id) } },
        label: prompt.name)
    }
    .padding(.horizontal, Zoom.px(14)).padding(.vertical, Zoom.px(12))
  }

  private func answer(allowing: Bool) async {
    saving = true
    defer { saving = false }
    // One at a time: each save rewrites one instance from the settings the last one returned.
    for prompt in prompts {
      let allowed = allowing && !declined.contains(prompt.id)
      let payload = SettingsPatch.usageAccess(
        settings: prompt.model.serverSettings, instanceId: prompt.instanceId, driver: prompt.driver, allowed: allowed)
      guard await prompt.model.updateSettings(payload) else {
        WebToasts.show(.error, "Could not save usage access", description: prompt.model.actionError)
        return
      }
    }
    answered()
  }
}
