import SwiftUI
import T3Core

/// Settings → Labs (LabsSettingsPanel.tsx).
struct LabsSettingsView: View {
  let scope: SettingsScope

  var body: some View {
    let project = scope.project != nil
    SettingsSection("Beta") {
      if scope.supports("threadGroups") {
        SettingsToggleRow(
          "Thread groups",
          description:
            "In the sidebar, choose Add to group… or Move to group… (under Organize if shown). Forks and agent-started threads join automatically. Subagents stay separate.",
          setting: "threadGroupsEnabled")
      }
      guestLinks
      if scope.has("workflowsEnabled") {
        SettingsToggleRow(
          "Workflows",
          description:
            "Run multi-step workflows from files in the workflows folder of this server's T3 home. Open them from the command palette. While off, nothing in that folder runs; runs wait until it is on again.",
          setting: "workflowsEnabled")
        if scope.value("workflowsEnabled").bool == true, scope.has("workflowSkippedRunsKept") { skippedRuns }
      }
      if scope.has("backgroundCompactionEnabled") {
        SettingsToggleRow(
          "Background compaction",
          description:
            "Prepare context while the agent works with Codex, Claude, Pi, OpenCode 1.x. For OpenCode 2.3.1+, changes apply the next time T3 Code starts the server. In Codex tests, pauses fell from 7–8 seconds to about 20 ms. Codex requires remote compaction v2 and applies changes on the next turn.",
          setting: "backgroundCompactionEnabled")
      }
      if !project, scope.has("fastWorktreeCheckout"), scope.supports("fastWorktreeCheckout") {
        SettingsToggleRow(
          "Fast worktree checkout",
          description:
            "On Windows and Linux, prepares a new thread’s worktree while you type. If you don’t send, it’s deleted after five minutes. On a Mac, clones new worktrees from a cached checkout, which is deleted when you turn this off.",
          setting: "fastWorktreeCheckout")
      }
      if !project, scope.has("deleteOldToolCalls") {
        SettingsToggleRow(
          "Delete old tool calls",
          description:
            "Permanently delete tool calls and reasoning after a subagent is idle for 2 days or another thread for 30 days, and long tool input and output from before a compaction after 2 days. Messages and answers stay. Runs only when the database is over 1 GiB.",
          setting: "deleteOldToolCalls")
      }
    }
  }

  /// Signed out of T3 Connect, the row offers to sign in instead of its switch.
  @ViewBuilder private var guestLinks: some View {
    if T3Connect.shared.phase == .signedOut {
      SettingsRow(
        "Guest links",
        description:
          "Share a thread with a guest who watches it live in a browser and sends messages you approve. Sign in to T3 Connect to use guest links."
      ) { ConnectSignInButton() }
    } else if scope.has("guestSharingEnabled") {
      SettingsToggleRow(
        "Guest links",
        description:
          "Share a thread with a guest who watches it live in a browser and sends messages you approve. Needs T3 Connect: sign in and link this machine in [Sharing & access](t3-settings://access). Turning it off stops every guest link.",
        setting: "guestSharingEnabled"
      )
      .environment(\.openURL, OpenURLAction { _ in
        SettingsModel.shared.open(.access)
        return .handled
      })
    }
  }

  private var skippedRuns: some View {
    let key = "workflowSkippedRunsKept"
    return SettingsRow(
      "Skipped workflow runs kept",
      description:
        "How many skipped runs each workflow keeps in its history. Older skipped runs are deleted; runs that did something are always kept."
    ) {
      WebNumberField(
        "Skipped workflow runs kept",
        value: Binding(get: { scope.value(key).int ?? 0 }, set: { scope.set(key, .number(Double($0))) }), in: 0...10_000, size: .sm
      )
      .frame(width: Zoom.px(128))
    }
    .setting(key)
  }
}

private struct ConnectSignInButton: View {
  var body: some View {
    WebButton("Sign in", variant: .outline, size: .sm) { NotificationCenter.default.post(name: .showT3Connect, object: nil) }
  }
}

/// `LabsNotice`, above the page until it is closed for good.
struct LabsNotice: View {
  var body: some View {
    let prefs = ClientPrefs.shared
    if prefs["labsWarningAccepted"] != true {
      WebCallout(
        "These are EXPERIMENTAL features.", icon: .triangleAlert, description: "Things here can break, change and disappear at any point",
        variant: .warning, firstLine: true
      ) {
        WebButton(icon: .x, label: "Dismiss", variant: .ghostMuted, size: .iconXs) { prefs["labsWarningAccepted"] = true }
      }
    }
  }
}
