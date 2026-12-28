import SwiftUI
import T3Core

/// ThreadGroupDialog.tsx "Add to group": pick a group or type a new one's name.
struct AddToGroupDialog: View {
  let state: AppState
  let rows: [ThreadRow]
  @State private var name = ""
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    let groups = state.joinableGroups
    let typed = ThreadGroups.name(name)
    let named = typed.flatMap { typed in groups.first { $0.name.lowercased() == typed.lowercased() } }
    let listed = groups.filter { group in
      rows.contains { $0.group?.id != group.id } && (typed.map { group.name.localizedStandardContains($0) } ?? true)
    }
    WebDialog("Add to group") {
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        WebInput("Group name", text: $name).webAutoFocus()
        if !groups.isEmpty {
          VStack(spacing: 0) { ForEach(listed) { group in GroupChoice(group: group) { join(group) } } }
        }
      }
    } footer: {
      WebDialogClose()
      WebDialogAction(named == nil ? "Create group" : "Add to group") {
        if let group = named ?? typed.map({ ThreadGroup(id: UUID().uuidString.lowercased(), name: $0, icon: nil) }) { join(group) }
      }
      .disabled(typed == nil)
    }
    .titleIcon(.listTree)
  }

  private func join(_ group: ThreadGroup) {
    dismiss()
    Task { await state.setGroup(group, for: rows) }
  }
}

private struct GroupChoice: View {
  let group: ThreadGroup
  let pick: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: pick) {
      HStack(spacing: Zoom.px(8)) {
        GroupIconView(icon: group.icon)
        Text(group.name).textStyle(.sm).lineLimit(1)
      }
      .padding(.horizontal, Zoom.px(8))
      .frame(maxWidth: .infinity, alignment: .leading).frame(height: Zoom.px(36))
      .background(hovered ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovered = $0 }
  }
}

/// ThreadGroupDialog.tsx "Edit group" with ThreadGroupIconEditor.tsx: name, icon and color.
struct EditGroupDialog: View {
  let state: AppState
  let group: ThreadGroup
  @State private var name: String
  @State private var draft: IconDraft
  /// `.some(nil)` removes the icon; nil while the draft is not valid.
  @State private var icon: JSON??
  @Environment(\.webDismiss) private var dismiss

  init(state: AppState, group: ThreadGroup) {
    (self.state, self.group) = (state, group)
    _name = State(initialValue: group.name)
    _draft = State(initialValue: IconDraft(icon: group.icon, name: group.name))
    _icon = State(initialValue: .some(group.icon))
  }

  var body: some View {
    let typed = ThreadGroups.name(name)
    WebDialog("Edit group", description: "Change the group's name, icon, and color.") {
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        WebLabel("Name")
        WebInput(text: $name, invalid: typed == nil).accessibilityLabel("Name")
          .webAutoFocus()
      }
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        HStack {
          WebLabel("Preview")
          Spacer()
          if icon != .some(nil) { WebButton("Remove icon", variant: .ghostDestructive, size: .xs) { icon = .some(nil) } }
        }
        .frame(height: Zoom.px(24))
        HStack(spacing: Zoom.px(8)) {
          if case .some(.some(let icon)) = icon { GroupIconView(icon: icon) }
          Text(typed ?? group.name).textStyle(.sm, .medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          Text("\(state.members(of: group.id).count)").textStyle(.xs).monospacedDigit().foregroundStyle(Theme.secondaryLabel)
        }
        .padding(.horizontal, Zoom.px(8)).frame(height: Zoom.px(36))
        .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.6), lineWidth: 1) }
        .accessibilityHidden(true)
      }
      IconPicker(draft: $draft, saved: group.icon?["name"]?.string)
        .onChange(of: draft) { icon = draft.icon.map { .some($0) } }
    } footer: {
      WebDialogClose()
      WebDialogAction("Save") {
        guard let typed, let icon else { return }
        dismiss()
        Task { await state.editGroup(group, to: ThreadGroup(id: group.id, name: typed, icon: icon)) }
      }
      .disabled(typed == nil || icon == nil)
    }
    .titleIcon(.listTree)
  }
}

/// ThreadGroupDialog.tsx "Ungroup threads".
struct UngroupDialog: View {
  let state: AppState
  let group: ThreadGroup
  @Environment(\.webDismiss) private var dismiss

  var body: some View {
    WebDialog("Ungroup threads", description: "Threads stay in their current lists.", footer: {
      WebDialogClose()
      WebDialogAction("Ungroup threads") {
        dismiss()
        Task { await state.setGroup(nil, for: state.members(of: group.id)) }
      }
    })
    .titleIcon(.listTree)
  }
}
