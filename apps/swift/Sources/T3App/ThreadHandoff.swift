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
        tint: Theme.error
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

/// ThreadHandoffDialog.tsx.
struct HandoffSheet: View {
  let thread: ThreadModel
  let close: () -> Void
  @State private var options: [JSON]?
  @State private var failure: String?
  @State private var picked: String?
  @State private var project: String?

  private var chosen: JSON? {
    options?.first { $0["environmentId"]?.string == picked } ?? options?.first(where: movable)
  }

  private func needsProject(_ option: JSON) -> Bool { option["projectSelectionRequired"]?.bool == true }

  /// Machines whose project is only cloned there by the web's importer stay disabled.
  private func movable(_ option: JSON) -> Bool {
    needsProject(option) ? option["projectChoices"]?.array?.isEmpty == false : (option["reason"] ?? .null).isNull
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      Text("Continue on another machine").font(.scaled(15, weight: .semibold))
      Text(
        "The thread moves with its conversation and its code, including commits you have not pushed and uncommitted changes. This copy becomes read-only."
      )
      .foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
      if let failure {
        Text(failure).foregroundStyle(Theme.error)
      } else if let options {
        if options.isEmpty {
          Text("This machine has no linked machines.").foregroundStyle(Theme.mutedForeground)
        } else {
          Picker("Machine to continue on", selection: Binding(get: { chosen?["environmentId"]?.string }, set: { picked = $0 })) {
            ForEach(options.indices, id: \.self) { index in
              let option = options[index]
              VStack(alignment: .leading, spacing: 1) {
                Text(option["label"]?.string ?? "Machine")
                if let reason = option["reason"]?.string { Text(reason).font(.scaled(12)).foregroundStyle(Theme.mutedForeground) }
              }
              .tag(option["environmentId"]?.string)
              .disabled(!movable(option))
            }
          }
          .pickerStyle(.radioGroup).labelsHidden()
          if let chosen, needsProject(chosen) {
            Picker("Project", selection: $project) {
              Text("Choose a project").tag(String?.none)
              ForEach(chosen["projectChoices"]?.array ?? [], id: \.id) { choice in
                Text("\(choice["title"]?.string ?? "Project"), \(choice["workspaceRoot"]?.string ?? "")").tag(choice.id)
              }
            }
          }
        }
      } else {
        HStack {
          ProgressView().controlSize(.small)
          Text("Asking linked machines…").foregroundStyle(Theme.mutedForeground)
        }
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
        Button(chosen.map { "Move to \($0["label"]?.string ?? "machine")" } ?? "Move thread", action: move)
          .keyboardShortcut(.defaultAction)
          .disabled(chosen.map { !movable($0) || (needsProject($0) && project == nil) } ?? true)
      }
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(20))
    .frame(width: Zoom.px(460))
    .onChange(of: picked) { project = nil }
    .task {
      do {
        let result = try await thread.connection.call("threadHandoff.options", payload: ThreadDetailsPayloads.thread(thread.threadId))
        options = result["options"]?.array ?? []
      } catch {
        failure = SendFailure.describe(error)
      }
    }
  }

  /// The move outlasts the sheet: the thread's own notice shows how it goes.
  private func move() {
    guard let chosen, let machine = chosen["environmentId"]?.string else { return }
    let target = needsProject(chosen) ? project : nil
    close()
    Task {
      await thread.rpc(
        "threadHandoff.start",
        ThreadDetailsPayloads.startHandoff(threadId: thread.threadId, environmentId: machine, projectId: target))
    }
  }
}
