import SwiftUI
import T3Core

/// Appearance → "Sidebar thread rows" (SidebarRowLayoutRow.tsx): what each row shows, and where.
struct SidebarRowsSettingRow: View {
  private let rows = SidebarRows.shared
  @State private var customizing = false

  var body: some View {
    SettingsRow(
      "Sidebar thread rows", description: "Choose what sidebar thread cards show, and where.",
      reset: rows.layout == .standard ? nil : { rows.set([:]) }
    ) {
      WebButton("Customize", variant: .outline, size: .sm, fill: true) { customizing = true }.frame(width: Zoom.px(160))
    }
    .onAppear { if Debug.settingsSheet("sidebar-rows") { customizing = true } }
    .webDialog(isPresented: $customizing, width: 768) { SidebarRowEditor() }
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
