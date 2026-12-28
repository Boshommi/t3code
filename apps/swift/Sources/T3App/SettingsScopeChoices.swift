import SwiftUI
import T3Core

/// SettingsScopeNotice.tsx: a card of environments or projects that narrows what Settings applies to.
struct SettingsScopeChoices<Row: View>: View {
  var notice: String?
  @ViewBuilder let rows: Row

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      if let notice {
        Text(notice).textStyle(.sm).foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(16))
      }
      SettingsCard { rows }
    }
  }
}

struct SettingsScopeChoice<Mark: View, Action: View>: View {
  let title: String
  let detail: String
  let pick: () -> Void
  @ViewBuilder let mark: Mark
  /// Shown while the pointer is over the row.
  @ViewBuilder let action: Action
  @State private var hovering = false

  var body: some View {
    let acts = Action.self != EmptyView.self
    Button(action: pick) {
      HStack(spacing: Zoom.px(12)) {
        mark
        HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
          Text(title).textStyle(.sm, .medium).foregroundStyle(Theme.foreground).lineLimit(1).layoutPriority(1)
          Text(detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1).webTooltip(detail, describes: false)
          Spacer(minLength: 0)
        }
        if acts { Color.clear.frame(width: Zoom.px(24), height: 0) }
        Icon(.chevronRight, size: 16).foregroundStyle(Theme.mutedForeground)
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
      .background(hovering ? Theme.accent.opacity(0.5) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .overlay(alignment: .trailing) { action.opacity(hovering ? 1 : 0).padding(.trailing, Zoom.px(44)) }
    .onHover { hovering = $0 }
  }
}

extension SettingsScopeChoices where Row == ForEach<[AppModel], String, SettingsScopeChoice<SettingsEnvironmentMark, EmptyView>> {
  /// Picks one environment, for what only one can answer.
  @MainActor init(environments state: AppState, notice: String) {
    self.init(notice: notice) {
      ForEach(state.environments, id: \.key) { model in
        SettingsScopeChoice(title: model.label, detail: state.address(model)) {
          (SettingsModel.shared.project, SettingsModel.shared.machine) = (nil, model.key)
        } mark: { SettingsEnvironmentMark(kind: model.machineKind) } action: { EmptyView() }
      }
    }
  }
}

struct SettingsEnvironmentMark: View {
  let kind: String

  var body: some View { MachineIcon(kind: kind, size: 16).foregroundStyle(Theme.mutedForeground) }
}
