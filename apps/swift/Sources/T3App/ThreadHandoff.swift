import SwiftUI
import T3Core

extension AppModel {
  /// peerLinks.ts
  var offersLinkedEnvironments: Bool {
    supports("peerLinks") && config["managedPolicy"]?["limits"]?["linkedEnvironments"]?.bool != false
  }
}

extension ThreadModel {
  /// For a thread that can leave.
  var canHandOff: Bool {
    guard can("peerLinks"), app?.offersLinkedEnvironments == true,
      !details.isSideChat, !extras.isSubagent, details.started
    else { return false }
    return details.handoff == nil || details.handoff?["state"]?.string == "failed"
  }
}

/// ThreadHandoffBanner.tsx: a thread's move to a linked machine, from waiting to moved or failed.
struct HandoffNotice: View {
  let thread: ThreadModel
  let handoff: JSON
  @State private var busy = false

  var body: some View {
    let machine = handoff["label"]?.string ?? "another machine"
    switch handoff["state"]?.string {
    case "pending":
      ThreadNotice(
        icon: .monitorUp, title: "Moving to \(machine) when this turn ends",
        detail: "Sending a message keeps it here instead."
      ) { Button("Keep it here", action: cancel).disabled(busy) }
    case "departing": ThreadNotice(icon: .monitorUp, title: "Moving to \(machine)…") {}
    case "departed":
      ThreadNotice(
        icon: .monitorUp, title: "This thread continues on \(machine)", detail: "This copy is read-only."
      ) {
        if let there = handoff["environmentId"]?.string.flatMap({ AppState.shown?.machine(id: $0) }),
          let id = handoff["threadId"]?.string
        {
          Button("Open on \(machine)") { there.open(threadId: id) }
        }
      }
    case "failed":
      ThreadNotice(
        icon: .triangleAlert, title: "Could not move to \(machine)", detail: handoff["lastError"]?.string,
        tint: Theme.destructive
      ) {
        if thread.canHandOff { Button("Try again") { Shortcuts.shared.menu(SideCommand.handoff) } }
        Button("Dismiss", action: cancel).disabled(busy)
      }
    default: EmptyView()
    }
  }

  /// Keeps a waiting thread here, or clears a failed move.
  private func cancel() {
    busy = true
    Task {
      await thread.rpc("threadHandoff.cancel", ThreadDetailsPayloads.thread(thread.threadId))
      busy = false
    }
  }
}

/// ThreadHandoffDialog.tsx with useHandoffProject.tsx.
struct HandoffDialog: View {
  let thread: ThreadModel
  @State private var options: [JSON]?
  @State private var failure: String?
  @State private var picked: String?
  @State private var projects: [String: String] = [:]
  @Environment(\.webDismiss) private var dismiss

  /// `defaultHandoffTarget`: several machines with none picked leave the choice blank.
  private var chosen: JSON? {
    let movable = options?.filter(movable) ?? []
    return movable.first { $0["environmentId"]?.string == picked } ?? (movable.count == 1 ? movable[0] : nil)
  }

  private func needsProject(_ option: JSON) -> Bool { option["projectSelectionRequired"]?.bool == true }
  private func movable(_ option: JSON) -> Bool { (option["reason"] ?? .null).isNull || needsProject(option) }

  private var project: String? { chosen?["environmentId"]?.string.flatMap { projects[$0] } }

  var body: some View {
    WebDialog(
      "Continue on another machine",
      description:
        "The thread moves with its conversation and its code, including commits you have not pushed and uncommitted changes. This copy becomes read-only."
    ) {
      VStack(alignment: .leading, spacing: 0) {
        machines
        if let chosen, needsProject(chosen) { projectPicker(chosen) }
      }
      .textStyle(.sm).frame(maxWidth: .infinity, alignment: .leading)
    } footer: {
      WebButton("Cancel", variant: .outline, size: .sm) { dismiss() }
      // A project this Mac would have to clone there first can't be picked: that importer is the web's.
      WebButton(chosen.map { "Move to \($0["label"]?.string ?? "")" } ?? "Move thread", size: .sm, action: move)
        .disabled(chosen.map { needsProject($0) && project == nil } ?? true)
    }
    .task {
      do {
        let result = try await thread.connection.call("threadHandoff.options", payload: ThreadDetailsPayloads.thread(thread.threadId))
        options = result["options"]?.array ?? []
      } catch {
        failure = SendFailure.describe(error)
      }
    }
  }

  @ViewBuilder private var machines: some View {
    if let failure {
      Text(failure).foregroundStyle(Theme.destructive)
    } else if let options {
      if options.isEmpty {
        HStack(spacing: 0) {
          Text("This machine has no linked machines. ")
          Button {
            NotificationCenter.default.post(name: .showSettings, object: SettingsPage.connections)
            dismiss()
          } label: {
            Text("Link one in Settings").underline()
          }
          .buttonStyle(.webBare)
        }
        .foregroundStyle(Theme.mutedForeground)
      } else {
        VStack(alignment: .leading, spacing: Zoom.px(12)) {
          ForEach(options.indices, id: \.self) { row(options[$0]) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Machine to continue on")
      }
    } else {
      HStack(spacing: Zoom.px(8)) {
        WebSpinner(size: 14, color: Theme.mutedForeground)
        Text("Asking linked machines…").foregroundStyle(Theme.mutedForeground)
      }
    }
  }

  private func row(_ option: JSON) -> some View {
    let id = option["environmentId"]?.string
    let on = id == chosen?["environmentId"]?.string
    let disabled = !movable(option)
    return Button { picked = id } label: {
      HStack(alignment: .top, spacing: Zoom.px(10)) {
        WebRadioMark(isOn: on).opacity(disabled ? 0.64 : 1).padding(.top, Zoom.px(2))
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          HStack(spacing: Zoom.px(6)) {
            MachineIcon(kind: id.flatMap { AppState.shown?.machine(id: $0)?.machineKind } ?? "server", size: 14)
            Text(option["label"]?.string ?? "").fontWeight(.medium).lineLimit(1)
          }
          if let reason = option["reason"]?.string { Text(reason).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
        }
      }
      .foregroundStyle(disabled ? Theme.mutedForeground : Theme.foreground)
    }
    .buttonStyle(.webBare).disabled(disabled).accessibilityAddTraits(on ? .isSelected : [])
  }

  @ViewBuilder private func projectPicker(_ option: JSON) -> some View {
    let machine = option["environmentId"]?.string ?? ""
    let choices = option["projectChoices"]?.array ?? []
    if !choices.isEmpty {
      WebSelect(
        "Choose a project", selection: Binding(get: { projects[machine] }, set: { projects[machine] = $0 }),
        options: choices.map { .init($0.id, "\($0["title"]?.string ?? "") · \($0["workspaceRoot"]?.string ?? "")") },
        placeholder: "Choose a project", size: .sm, fill: true)
    }
  }

  /// The move outlasts the dialog: the thread's own notice shows how it goes.
  private func move() {
    guard let chosen, let machine = chosen["environmentId"]?.string else { return }
    let input = ThreadDetailsPayloads.startHandoff(
      threadId: thread.threadId, environmentId: machine, projectId: needsProject(chosen) ? project : nil)
    let connection = thread.connection
    dismiss()
    Task {
      do { _ = try await connection.call("threadHandoff.start", payload: input) } catch {
        WebToasts.show(
          .error, "Could not move the thread to \(chosen["label"]?.string ?? "")", description: SendFailure.describe(error), stacked: true)
      }
    }
  }
}
