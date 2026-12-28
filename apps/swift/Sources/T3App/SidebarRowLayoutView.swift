import SwiftUI
import T3Core

/// The arrangement of thread rows: the web's `sidebarRowLayout` client setting, kept here as
/// JSON text. Empty means this app's own Mail-style row.
@MainActor @Observable final class SidebarRows {
  static let shared = SidebarRows()
  private(set) var stored: JSON
  private(set) var layout: SidebarRowLayout?

  private init() {
    let text = UserDefaults.standard.string(forKey: "sidebarRowLayout") ?? "{}"
    stored = (try? JSON.parse(Data(text.utf8))) ?? [:]
    layout = SidebarRowLayout(stored: stored)
  }

  /// Settings → Appearance calls this; `{}` restores the app's row.
  func set(_ stored: JSON, at date: String = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))) {
    self.stored = stored
    layout = SidebarRowLayout(stored: stored)
    UserDefaults.standard.set(stored.serialized(), forKey: "sidebarRowLayout")
    UserDefaults.standard.set(date, forKey: "sidebarRowLayoutSetAt")
  }

  /// An agent's `defaultSidebarRowLayout` applies once, when it is newer than the last change here.
  func adoptDefault(settings: JSON) {
    guard let setAt = settings["defaultSidebarRowLayoutSetAt"]?.string, let at = Sidebar.parse(setAt),
      let layout = settings["defaultSidebarRowLayout"]
    else { return }
    let last = UserDefaults.standard.string(forKey: "sidebarRowLayoutSetAt").flatMap(Sidebar.parse) ?? -.infinity
    if at > last { set(layout, at: setAt) }
  }
}

/// What a row shows about its surroundings, looked up by the list.
struct RowContext: Equatable {
  var project: String?
  var environment = ""
  /// Drivers of `ThreadRow.providers`, for their marks.
  var drivers: [String] = []
}

/// The current provider's mark over up to two earlier ones.
struct ProviderStack: View {
  let drivers: [String]

  var body: some View {
    HStack(spacing: -Zoom.px(4)) {
      ForEach(drivers.indices, id: \.self) { index in
        let current = index == drivers.count - 1
        ProviderMarkView(driver: drivers[index])
          .frame(width: Zoom.px(12), height: Zoom.px(12))
          .grayscale(current ? 0 : 1).opacity(current ? 1 : 0.5)
      }
    }
    .accessibilityHidden(true)
  }
}

/// A thread row drawn from `SidebarRowLayout`; the reply preview stays below it.
struct LayoutThreadRow: View {
  let layout: SidebarRowLayout
  let thread: ThreadRow
  let time: String
  let context: RowContext
  let selected: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(2)) {
      line(layout.top, keep: true)
      line(layout.middle, keep: layout.keepsLines)
      line(layout.bottom, keep: layout.keepsLines)
      if let preview = thread.preview, !preview.isEmpty {
        Text(preview).font(.scaled(12)).lineLimit(2).foregroundStyle(muted)
      }
    }
    .font(.scaled(11))
  }

  private var muted: Color { selected ? .white.opacity(0.85) : .secondary }

  @ViewBuilder private func line(_ tokens: [SidebarRowLayout.Token], keep: Bool) -> some View {
    if tokens.contains(where: { $0.item != .spacer && has($0.item) }) {
      HStack(spacing: Zoom.px(5)) {
        ForEach(tokens) { token in if token.item == .spacer || has(token.item) { item(token) } }
        if !tokens.contains(where: { $0.item == .spacer }) { Spacer(minLength: 0) }
      }
      .foregroundStyle(muted)
    } else if keep {
      Text(" ").accessibilityHidden(true)
    }
  }

  private func has(_ item: SidebarRowLayout.Item) -> Bool {
    switch item {
    case .title, .time, .spacer: true
    case .projectIcon, .projectName: context.project != nil
    case .environment: !context.environment.isEmpty
    case .branch: thread.branch != nil
    case .pullRequest: thread.pullRequest != nil
    case .issues: thread.issues > 0
    case .agents: !context.drivers.isEmpty
    case .subagents: thread.subagents > 0
    // The shell does not say which terminals run.
    case .terminals: false
    }
  }

  @ViewBuilder private func item(_ token: SidebarRowLayout.Token) -> some View {
    switch token.item {
    case .title:
      Text(thread.title).font(.scaled(13, weight: .semibold)).lineLimit(token.form == "wrap" ? 2 : 1)
        .foregroundStyle(selected ? .white : thread.section == .settled ? .secondary : .primary)
    case .projectIcon: ProjectMonogram(name: context.project ?? "")
    case .projectName: Text(context.project ?? "").lineLimit(1)
    case .environment: named(context.environment, "laptopcomputer", compact: token.form == "compact")
    case .branch: named(thread.branch ?? "", "arrow.triangle.branch", compact: token.form == "compact")
    case .pullRequest:
      if let pr = thread.pullRequest {
        Label(pr.text, systemImage: pr.icon).monospacedDigit().foregroundStyle(selected ? .white : pr.color)
      }
    case .issues: Label("\(thread.issues)", systemImage: "smallcircle.filled.circle").help("Linked issues")
    case .agents: ProviderStack(drivers: context.drivers)
    case .subagents: Label("\(thread.subagents)", systemImage: "person.2").help("Subagents")
    case .time: RowTimeView(thread: thread, time: time, selected: selected)
    case .spacer: Spacer(minLength: 0)
    case .terminals: EmptyView()
    }
  }

  @ViewBuilder private func named(_ text: String, _ icon: String, compact: Bool) -> some View {
    if compact {
      Image(systemName: icon).help(text).accessibilityLabel(text)
    } else {
      HStack(spacing: Zoom.px(3)) {
        Image(systemName: icon).font(.scaled(10))
        Text(text).lineLimit(1).truncationMode(.middle)
      }
    }
  }
}

/// The row's time, or the state that takes its place.
struct RowTimeView: View {
  let thread: ThreadRow
  let time: String
  let selected: Bool

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      if thread.section == .pinned { Image(systemName: "pin.fill").font(.scaled(9)).accessibilityLabel("Pinned") }
      if thread.section == .snoozed { Image(systemName: "moon.zzz").font(.scaled(10)).accessibilityLabel("Snoozed") }
      switch thread.status {
      case "working": Text("Working…")
      case "preparing": Text("Preparing…")
      default:
        if thread.woke {
          Text("Woke").fontWeight(.medium).foregroundStyle(selected ? .white : Theme.info).help("Its snooze ended")
        } else {
          Text(time).monospacedDigit()
        }
      }
    }
  }
}
