import SwiftUI
import T3Core

/// Settings → Chat (`ChatSettingsPanel`).
struct ChatSettingsView: View {
  var body: some View {
    let inPanel = ClientPrefs.shared["sideThreadOpenTarget"] == "panel"
    SettingsSection("Follow-ups") {
      ClientChoiceRow(
        title: "Follow-up behavior",
        description: "Queue follow-ups while the agent runs or steer the current run. Press ⌘ + Enter to do the opposite for one message.",
        key: "followUpBehavior", options: [.init("queue", "Queue"), .init("steer", "Steer")])
    }
    SettingsSection("Subagents and side chats") {
      ClientChoiceRow(
        title: "Open subagents and side chats in",
        description:
          "Where a click opens a subagent, a side chat, or a thread on a linked environment. ⌘-click or middle-click opens it in the \(inPanel ? "main view" : "side panel") instead.",
        key: "sideThreadOpenTarget", options: [.init("panel", "Side panel"), .init("main", "Main view")])
    }
    SettingsSection("Opening threads") {
      ClientToggleRow(
        title: "Open threads at your last message",
        description: "Show your last message at the top with the reply below it, instead of jumping to the end.",
        key: "openThreadsAtLastUserMessage")
    }
  }
}

/// Settings → Diffs & pull requests (`DiffsSettingsPanel`).
struct DiffsSettingsView: View {
  var body: some View {
    let themes = ThemeStore.shared
    let scheme = Binding(get: { themes.diffColors }, set: { themes.diffColors = $0 })
    SettingsSection("Diffs") {
      ClientToggleRow(
        title: "Hide whitespace changes", description: "Set whether the diff panel ignores whitespace-only edits by default.",
        key: "diffIgnoreWhitespace")
      SettingsRow(
        "Diff colors", description: "Choose colors for additions and deletions, including change counts.",
        reset: scheme.wrappedValue == "red-green" ? nil : { scheme.wrappedValue = "red-green" }
      ) { DiffColorsSelect(scheme: scheme) }
    }
    SettingsSection("Pull requests") {
      ClientToggleRow(
        title: "Open pull requests in T3 Code",
        description:
          "Clicking a pull request link opens it in T3 Code. Turn off to open pull request links like any other link, on GitHub or your git host. Hold ⌘ to open one in the browser.",
        key: "pullRequestLinksOpenInApp")
    }
  }
}

/// The colours in use sit in the control as two dots.
private struct DiffColorsSelect: View {
  @Binding var scheme: String

  var body: some View {
    WebMenu(side: .bottom, align: .end) {
      WebMenuPicker(selection: $scheme, options: [.init("red-green", "Red & green (default)"), .init("blue-orange", "Blue & orange")])
    } label: {
      HStack(spacing: Zoom.px(8)) {
        HStack(spacing: Zoom.px(4)) {
          Circle().fill(scheme == "blue-orange" ? Theme.diffAddition : Theme.diffDeletion).frame(width: Zoom.px(8), height: Zoom.px(8))
          Circle().fill(scheme == "blue-orange" ? Theme.diffDeletion : Theme.diffAddition).frame(width: Zoom.px(8), height: Zoom.px(8))
        }
        Text(scheme == "blue-orange" ? "Blue & orange" : "Red & green")
      }
    }
    .buttonStyle(.webSelect(size: .sm, fill: true))
    .accessibilityLabel("Diff colors").accessibilityValue(scheme == "blue-orange" ? "Blue & orange" : "Red & green")
    .frame(idealWidth: Zoom.px(160), maxWidth: .infinity)
  }
}
