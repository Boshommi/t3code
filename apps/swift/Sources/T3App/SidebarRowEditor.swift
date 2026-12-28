import SwiftUI
import T3Core

/// SidebarRowLayoutRow.tsx: the dialog that decides what each thread row shows, and where.
struct SidebarRowEditor: View {
  private let rows = SidebarRows.shared
  @Environment(\.webDismiss) private var dismiss
  @Environment(\.webOverlayModel) private var overlay
  @State private var drag: Drag?
  @State private var frames = Frames()
  @FocusState private var focused: String?

  private struct Drag {
    let token: SidebarRowLayout.Token
    var offset = CGSize.zero
    var target: Target?
  }

  private struct Target: Equatable {
    let line: String
    let index: Int
  }

  /// Where the lanes and chips are, for drops; nothing draws from it but the insertion mark.
  private final class Frames {
    var lanes: [String: CGRect] = [:]
    var chips: [String: CGRect] = [:]
  }

  private static let lines = [("top", "Top"), ("middle", "Middle"), ("bottom", "Bottom"), ("hidden", "Hidden")]
  private nonisolated static let space = "sidebarRowEditor"

  private var layout: SidebarRowLayout { rows.layout }

  var body: some View {
    WebDialog("Sidebar thread rows", description: "Choose what each thread row shows, and where.", footerStyle: .bare) {
      VStack(alignment: .leading, spacing: Zoom.px(20)) {
        if let state = AppState.shown { SidebarRowPreview(state: state, layout: layout) }
        VStack(alignment: .leading, spacing: Zoom.px(8)) {
          HStack(spacing: Zoom.px(8)) {
            Text("Layout · drag items to move them").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            Spacer(minLength: 0)
            WebButton("Spacer", icon: .plus, variant: .ghostMuted, size: .xs) {
              save(["bottom": layout.bottom + [.init(id: "spacer-new", item: .spacer, form: nil)]])
            }
          }
          VStack(spacing: Zoom.px(6)) { ForEach(Self.lines, id: \.0) { lane($0, $1) } }
        }
        Text(
          "A thread's status, such as Working or Done, shows in place of its time. With the time hidden, the status stays at the end of the top line."
        )
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(.top, -Zoom.px(12))
        SidebarRowHeightChoice(same: Binding(get: { layout.keepsLines }, set: { save([:], keep: $0) }))
      }
      .coordinateSpace(.named(Self.space))
      .overlay(alignment: .topLeading) { overlayMarks }
    } footer: {
      WebButton("Reset", variant: .ghost) { rows.set([:]) }.disabled(layout == .standard)
      WebDialogAction("Done") { dismiss() }
    }
    .onDisappear { overlay?.onEscape = nil }
  }

  // MARK: - Lanes

  private func tokens(_ line: String) -> [SidebarRowLayout.Token] {
    switch line {
    case "top": layout.top
    case "middle": layout.middle
    case "bottom": layout.bottom
    default: layout.hidden
    }
  }

  private func lane(_ line: String, _ title: String) -> some View {
    let (hidden, tokens, targeted) = (line == "hidden", tokens(line), drag?.target?.line == line)
    return HStack(spacing: Zoom.px(12)) {
      Text(title).textStyle(.xs).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(56), alignment: .leading)
      ChipFlow(spacing: Zoom.px(6)) {
        ForEach(tokens) { chip($0, line) }
        if hidden, tokens.isEmpty, !targeted {
          Text("Drop an item here to hide it.").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.7))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(6))
    .frame(minHeight: Zoom.px(44))
    .background {
      let shape = rounded(Theme.Radius.lg)
      shape.fill(targeted ? Theme.accent.opacity(0.5) : hidden ? .clear : Theme.muted.opacity(0.5))
      if targeted {
        shape.strokeBorder(Theme.ring.opacity(0.5), lineWidth: 1)
      } else if hidden {
        shape.strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      }
    }
    .opacity(hidden && drag?.token.item == .title ? 0.5 : 1)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.lanes[line] = $0 }
    .accessibilityElement(children: .contain).accessibilityLabel(title)
  }

  @ViewBuilder private func chip(_ token: SidebarRowLayout.Token, _ line: String) -> some View {
    let dragging = drag?.token.id == token.id
    if token.item == .spacer {
      movable(token, line) { ItemChip(token: token) }.layoutValue(key: ChipFlow.Grows.self, value: true).opacity(dragging ? 0.4 : 1)
    } else {
      HStack(spacing: 0) {
        movable(token, line) { ItemChip(token: token) }
          .webTooltip(token.item == .terminals ? "Running terminals (not shown in this app)" : token.item.label, describes: false)
        if let form = token.form {
          WebMenu(align: .start) {
            WebMenuLabel("Show \(token.item.label) as")
            WebMenuPicker(
              selection: Binding(
                get: { form },
                set: { next in
                  save([line: tokens(line).map { $0.id == token.id ? .init(id: $0.id, item: $0.item, form: next) : $0 }])
                }),
              options: (token.item == .title ? ["truncate", "wrap"] : ["wide", "compact"]).map { WebOption($0, ItemChip.form($0)) })
          } label: { Icon(.chevronDown, size: 14) }
          .buttonStyle(.web(.ghostMuted, size: .iconXs)).padding(.trailing, Zoom.px(2))
          .accessibilityLabel("Show \(token.item.label) as")
        }
      }
      .modifier(ItemChip.Frame(shadow: false)).opacity(dragging ? 0.4 : 1)
    }
  }

  private func movable(_ token: SidebarRowLayout.Token, _ line: String, @ViewBuilder content: () -> some View) -> some View {
    content()
      .contentShape(Rectangle())
      .overlay { if focused == token.id { rounded(Theme.Radius.md).strokeBorder(Theme.ring, lineWidth: 2) } }
      .pointerStyle(.grabIdle)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.chips[token.id] = $0 }
      .focusable().focused($focused, equals: token.id).focusEffectDisabled()
      .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { step(token, line, $0.key) }
      .gesture(
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
          .onChanged { change in
            if !pressStarted { begin(token) }
            guard drag?.token.id == token.id else { return }
            drag?.offset = change.translation
            let target = target(token, at: change.location)
            if drag?.target != target { drag?.target = target }
          }
          .onEnded { change in
            if drag?.token.id == token.id, let target = target(token, at: change.location) { move(token, line, to: target) }
            end()
            pressStarted = false
          }
      )
      .accessibilityElement(children: .combine).accessibilityLabel("Move \(token.item.label)")
      .accessibilityHint("Use the arrow keys to move this item: left and right within its line, up and down to another line.")
  }

  /// Escape ends a drag before the button is up; the rest of that press then does nothing.
  @State private var pressStarted = false

  private func begin(_ token: SidebarRowLayout.Token) {
    pressStarted = true
    drag = Drag(token: token)
    overlay?.onEscape = {
      end()
      return true
    }
  }

  private func end() {
    drag = nil
    overlay?.onEscape = nil
  }

  @ViewBuilder private var overlayMarks: some View {
    if let drag {
      if let target = drag.target, let at = mark(target, drag.token.id) {
        Capsule().fill(Theme.primary).frame(width: Zoom.px(2), height: Zoom.px(20))
          .offset(x: at.x - Zoom.px(1), y: at.y - Zoom.px(10))
      }
      if let origin = frames.chips[drag.token.id] {
        ItemChip(token: drag.token, lifted: true)
          .frame(width: drag.token.item == .spacer ? origin.width : nil)
          .offset(x: origin.minX + drag.offset.width, y: origin.minY + drag.offset.height)
          .allowsHitTesting(false)
      }
    }
  }

  // MARK: - Moving

  /// The lane's other chips, whose count before the pointer is where a drop lands.
  private func others(_ line: String, _ id: String) -> [CGRect] { tokens(line).filter { $0.id != id }.compactMap { frames.chips[$0.id] } }

  private func target(_ token: SidebarRowLayout.Token, at point: CGPoint) -> Target? {
    guard
      let line = Self.lines.map(\.0).first(where: { frames.lanes[$0].map { $0.minY - 4 <= point.y && point.y <= $0.maxY + 4 } ?? false }),
      line != "hidden" || token.item != .title
    else { return nil }
    return Target(line: line, index: others(line, token.id).count { $0.maxY < point.y || $0.minY <= point.y && $0.midX < point.x })
  }

  private func mark(_ target: Target, _ id: String) -> CGPoint? {
    let others = others(target.line, id)
    if target.index < others.count { return CGPoint(x: others[target.index].minX - Zoom.px(3), y: others[target.index].midY) }
    if let last = tokens(target.line).last, let frame = frames.chips[last.id] {
      return CGPoint(x: frame.maxX + Zoom.px(last.form == nil ? 3 : 29), y: frame.midY)
    }
    return frames.lanes[target.line].map { CGPoint(x: $0.minX + Zoom.px(80), y: $0.midY) }
  }

  private func step(_ token: SidebarRowLayout.Token, _ line: String, _ key: KeyEquivalent) -> KeyPress.Result {
    let at = tokens(line).firstIndex(of: token) ?? 0
    var target: Target?
    switch key {
    case .leftArrow: if at > 0 { target = Target(line: line, index: at - 1) }
    case .rightArrow: if at < tokens(line).count - 1 { target = Target(line: line, index: at + 1) }
    default:
      let next = (Self.lines.firstIndex { $0.0 == line } ?? 0) + (key == .upArrow ? -1 : 1)
      if Self.lines.indices.contains(next), Self.lines[next].0 != "hidden" || token.item != .title {
        target = Target(line: Self.lines[next].0, index: min(at, tokens(Self.lines[next].0).count))
      }
    }
    guard let target else { return .handled }
    move(token, line, to: target)
    let moved = tokens(target.line)
    if token.item == .spacer, target.line == "hidden" {
      let left = tokens(line)
      focused = left.indices.contains(at) ? left[at].id : left.last?.id
      AccessibilityNotification.Announcement("Removed Spacer.").post()
    } else {
      // Saving renumbers spacers, so the focus follows the place.
      focused = moved.indices.contains(target.index) ? moved[target.index].id : nil
      let title = Self.lines.first { $0.0 == target.line }?.1 ?? ""
      AccessibilityNotification.Announcement(
        "\(token.item.label) moved to \(title), position \(target.index + 1) of \(moved.count).").post()
    }
    return .handled
  }

  private func move(_ token: SidebarRowLayout.Token, _ line: String, to target: Target) {
    var changes = [line: tokens(line).filter { $0.id != token.id }]
    if token.item != .spacer || target.line != "hidden" {
      var next = changes[target.line] ?? tokens(target.line)
      next.insert(token, at: min(target.index, next.count))
      changes[target.line] = next
    }
    save(changes)
  }

  private func save(_ changes: [String: [SidebarRowLayout.Token]], keep: Bool? = nil) {
    var stored: [String: JSON] = [:]
    for (line, _) in Self.lines {
      stored[line] = .array((changes[line] ?? tokens(line)).map { .string($0.item.rawValue + ($0.form.map { ":\($0)" } ?? "")) })
    }
    if keep ?? layout.keepsLines { stored["keep"] = ["middle", "bottom"] }
    rows.set(.object(stored))
  }
}

/// A chip names its item; the preview shows how the sidebar draws it.
private struct ItemChip: View {
  let token: SidebarRowLayout.Token
  var lifted = false

  struct Frame: ViewModifier {
    let shadow: Bool

    func body(content: Content) -> some View {
      content.frame(height: Zoom.px(28)).background(Theme.background, in: rounded(Theme.Radius.md))
        .outline(Theme.border, radius: Theme.Radius.md)
        .boxShadow(.md.opacity(shadow ? 1 : 0), radius: Theme.Radius.md)
    }
  }

  static func form(_ form: String) -> String {
    switch form {
    case "compact": "Icon only"
    case "wide": "Icon and name"
    case "truncate": "One line"
    default: "Wrap to two lines"
    }
  }

  var body: some View {
    if token.item == .spacer {
      Text("space").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.6))
        .frame(minWidth: Zoom.px(64), maxWidth: .infinity).frame(height: Zoom.px(28))
        .overlay {
          rounded(Theme.Radius.md).strokeBorder(Theme.mutedForeground.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    } else if lifted {
      face.modifier(Frame(shadow: true)).fixedSize()
    } else {
      face
    }
  }

  private var face: some View {
    HStack(spacing: Zoom.px(6)) {
      Icon(.gripVertical, size: 12).foregroundStyle(Theme.mutedForeground.opacity(0.5))
      Icon(token.item.icon, size: 14).foregroundStyle(Theme.mutedForeground)
      Text(token.item.label).lineLimit(1)
      if let form = token.form {
        Text(Self.form(form)).foregroundStyle(Theme.mutedForeground.opacity(0.7)).fixedSize()
        if lifted { Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground) }
      }
    }
    .textStyle(.xs)
    .padding(.leading, Zoom.px(4)).padding(.trailing, Zoom.px(token.form == nil || lifted ? 8 : 2))
    .frame(height: Zoom.px(28))
  }
}

extension SidebarRowLayout.Item {
  fileprivate var label: String {
    switch self {
    case .title: "Thread title"
    case .projectIcon: "Project icon"
    case .projectName: "Project name"
    case .environment: "Environment"
    case .branch: "Branch and worktree"
    case .terminals: "Running terminals"
    case .pullRequest: "Pull request"
    case .issues: "Linked issues"
    case .agents: "Provider"
    case .subagents: "Running subagents"
    case .time: "Time and status"
    case .spacer: "Spacer"
    }
  }

  fileprivate var icon: Lucide {
    switch self {
    case .title, .spacer: .type
    case .projectIcon: .squareDashed
    case .projectName: .folder
    case .environment: .laptop
    case .branch: .gitBranch
    case .terminals: .terminal
    case .pullRequest: .gitPullRequestArrow
    case .issues: .circleDot
    case .agents: .cpu
    case .subagents: .bot
    case .time: .clock
    }
  }
}

/// `flex-wrap items-center`, where a spacer takes the room its line has left.
private struct ChipFlow: Layout {
  struct Grows: LayoutValueKey { static let defaultValue = false }

  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(in: proposal.width ?? .infinity, subviews)
    return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, frame) in zip(subviews, frames(in: bounds.width, subviews)) {
      view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(in width: CGFloat, _ subviews: Subviews) -> [CGRect] {
    let sizes = subviews.map { $0.sizeThatFits($0[Grows.self] ? .zero : .unspecified) }
    var frames: [CGRect] = []
    var (y, start) = (CGFloat(0), 0)
    while start < sizes.count {
      var (end, used) = (start, -spacing)
      while end < sizes.count, end == start || used + spacing + sizes[end].width <= width {
        used += spacing + sizes[end].width
        end += 1
      }
      let growing = (start..<end).count { subviews[$0][Grows.self] }
      let extra = growing > 0 && width.isFinite ? max(0, width - used) / CGFloat(growing) : 0
      let height = sizes[start..<end].map(\.height).max() ?? 0
      var x = CGFloat(0)
      for index in start..<end {
        let size = CGSize(width: sizes[index].width + (subviews[index][Grows.self] ? extra : 0), height: sizes[index].height)
        frames.append(CGRect(origin: CGPoint(x: x, y: y + (height - size.height) / 2), size: size))
        x += size.width + spacing
      }
      (y, start) = (y + height + spacing, end)
    }
    return frames
  }
}

/// `RowHeightChoice`: rows that fold empty lines, or rows that all keep every line.
private struct SidebarRowHeightChoice: View {
  @Binding var same: Bool

  /// The lines each sketched thread has.
  private static let sketch = [[true, true, true], [false, true, false], [true, true, false]]
  private static let widths: [CGFloat] = [0.6, 1, 0.8]

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Text("Row height").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      HStack(spacing: Zoom.px(12)) {
        choice(false, "Fit each thread")
        choice(true, "Same height")
      }
    }
  }

  private func choice(_ value: Bool, _ title: String) -> some View {
    Button { same = value } label: {
      HStack(spacing: Zoom.px(12)) {
        sketch(value)
        WebRadioMark(isOn: same == value)
        Text(title).textStyle(.sm).foregroundStyle(Theme.foreground)
        Spacer(minLength: 0)
      }
      .padding(Zoom.px(10)).frame(maxHeight: .infinity)
      .background(same == value ? Theme.accent.opacity(0.4) : .clear, in: rounded(Theme.Radius.lg))
      .outline(same == value ? Theme.ring.opacity(0.6) : Theme.border, radius: Theme.Radius.lg)
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .accessibilityAddTraits(same == value ? .isSelected : [])
  }

  private func sketch(_ keeps: Bool) -> some View {
    VStack(spacing: Zoom.px(4)) {
      ForEach(Self.sketch.indices, id: \.self) { row in
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          ForEach(0..<3) { line in
            if Self.sketch[row][line] || keeps {
              Capsule()
                .fill(!Self.sketch[row][line] ? .clear : line == 1 ? Theme.foreground.opacity(0.7) : Theme.mutedForeground.opacity(0.5))
                .frame(width: Zoom.px(68) * Self.widths[line], height: Zoom.px(4))
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
        .background(Theme.background, in: rounded(Theme.Radius.sm))
        .outline(Theme.border.opacity(0.7), radius: Theme.Radius.sm)
      }
    }
    .padding(Zoom.px(6)).frame(width: Zoom.px(96))
    .background(Theme.muted, in: rounded(Theme.Radius.md)).outline(Theme.border, radius: Theme.Radius.md)
    .accessibilityHidden(true)
  }
}
