import SwiftUI
import T3Core

/// A `table-fixed` table: columns take shares of the width, which scrolls sideways when too narrow.
struct DiagnosticsTable<Rows: View>: View {
  struct Column {
    let title: String
    let share: CGFloat
    var trailing = false

    init(_ title: String, _ share: CGFloat, trailing: Bool = false) { (self.title, self.share, self.trailing) = (title, share, trailing) }
  }

  let columns: [Column]
  let minWidth: CGFloat
  /// The padding between columns, above and below the head, and at the right edge.
  var gutter: CGFloat = 12
  var head: CGFloat = 8
  var end: CGFloat = 20
  var headStyle = TextStyle.xs2
  /// The rows' greatest height; they scroll under the head past it.
  var limit: CGFloat?
  var empty: String?
  var emptyPadding: CGFloat = 16
  @ViewBuilder let rows: Rows
  @State private var width: CGFloat = 0

  var body: some View {
    let layout = DiagnosticsColumns(shares: columns.map(\.share), trailing: columns.map(\.trailing), gutter: gutter, end: end)
    WebScrollArea(.horizontal, fade: true) {
      VStack(alignment: .leading, spacing: 0) {
        layout {
          ForEach(columns.indices, id: \.self) { index in
            Text(columns[index].title).textStyle(headStyle, .semibold).tracking(Zoom.px(headStyle.size * 0.1)).textCase(.uppercase).lineLimit(1)
              .foregroundStyle(Theme.mutedForeground.opacity(headStyle == .xs3 ? 0.65 : 0.7))
          }
        }
        .padding(.vertical, Zoom.px(head))
        Theme.border.opacity(0.6).frame(height: Theme.borderWidth)
        if let empty {
          Text(empty).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(20)).padding(.vertical, Zoom.px(emptyPadding))
        } else if let limit {
          WebHugHeight(limit: Zoom.px(limit)) { WebScrollArea(fade: true) { list } }
        } else {
          list
        }
      }
      .environment(\.diagnosticsColumns, layout)
      .frame(width: max(width, Zoom.px(minWidth)), alignment: .leading)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group(subviews: rows) { rows in
        ForEach(rows) { row in
          if row.id != rows.first?.id { SettingsHairline() }
          row
        }
      }
    }
  }
}

/// One cell for each column.
struct DiagnosticsRow<Cells: View>: View {
  var padding: CGFloat = 8
  var top = false
  @ViewBuilder let cells: Cells
  @State private var hovering = false
  @Environment(\.diagnosticsColumns) private var columns

  var body: some View {
    var layout = columns
    layout.top = top
    return layout { cells }
      .textStyle(.xs)
      .padding(.vertical, Zoom.px(padding))
      .background(hovering && !top ? Theme.muted.opacity(0.2) : .clear)
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
  }
}

extension EnvironmentValues {
  @Entry fileprivate(set) var diagnosticsColumns = DiagnosticsColumns(shares: [], trailing: [], gutter: 0, end: 0)
}

struct DiagnosticsColumns: Layout {
  let shares: [CGFloat]
  let trailing: [Bool]
  let gutter, end: CGFloat
  var top = false

  private func cells(_ width: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
    var x: CGFloat = 0
    return shares.indices.map { index in
      defer { x += width * shares[index] }
      let start = Zoom.px(index == 0 ? 20 : gutter)
      let end = Zoom.px(index == shares.count - 1 ? end : index == 0 ? 16 : gutter)
      return (x + start, max(0, width * shares[index] - start - end))
    }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 0
    let heights = zip(subviews, cells(width)).map { $0.sizeThatFits(ProposedViewSize(width: $1.width, height: nil)).height }
    return CGSize(width: width, height: heights.max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, (view, cell)) in zip(subviews, cells(bounds.width)).enumerated() {
      let right = trailing[index]
      view.place(
        at: CGPoint(x: bounds.minX + cell.x + (right ? cell.width : 0), y: top ? bounds.minY : bounds.midY),
        anchor: UnitPoint(x: right ? 1 : 0, y: top ? 0 : 0.5), proposal: ProposedViewSize(width: cell.width, height: nil))
    }
  }
}

/// A number in a column.
struct DiagnosticsValue: View {
  let text: String
  var color = Theme.foreground

  init(_ text: String, _ color: Color = Theme.foreground) { (self.text, self.color) = (text, color) }

  var body: some View { Text(text).textStyle(.xs, mono: true).monospacedDigit().foregroundStyle(color).lineLimit(1) }
}

/// ExpandableText.tsx.
struct DiagnosticsText: View {
  let text: String
  var lines = 3
  var expand = "Show full error"
  @State private var expanded = false

  var body: some View {
    let folds = text.count > 180 || text.contains("\n")
    VStack(alignment: .leading, spacing: Zoom.px(4)) {
      Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(folds && !expanded ? lines : nil).webLineBreaks()
        .textSelection(.enabled)
      if folds { Button(expanded ? "Show less" : expand) { expanded.toggle() }.buttonStyle(.webInline(.muted)).textStyle(.xs) }
    }
  }
}

/// A process's name behind its fold button and category dot.
struct DiagnosticsProcessName: View {
  let name, command: String
  let depth: Int
  let dot: Color
  /// nil without children.
  var collapsed: Bool?
  var toggle: () -> Void = {}

  var body: some View {
    HStack(spacing: Zoom.px(8)) {
      Group {
        if let collapsed {
          WebButton(
            icon: collapsed ? .chevronRight : .chevronDown, label: "\(collapsed ? "Expand" : "Collapse") \(name)", variant: .ghostMuted,
            size: .iconMicro, iconSize: 14, action: toggle)
        } else {
          Color.clear
        }
      }
      .frame(width: Zoom.px(20), height: Zoom.px(20))
      Circle().fill(dot).frame(width: Zoom.px(6), height: Zoom.px(6))
      Text(name).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1).webTooltip(command, variant: .code, describes: false)
    }
    .padding(.leading, Zoom.px(CGFloat(min(depth, 7)) * 10))
  }
}

/// ProcessSignalActions.tsx.
struct DiagnosticsSignals: View {
  let disabled: Bool
  let send: (String) -> Void

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      button("INT", "SIGINT", .muted)
      button("KILL", "SIGKILL", .destructive)
    }
    .disabled(disabled)
  }

  private func button(_ title: String, _ signal: String, _ tone: WebInlineButtonStyle.Tone) -> some View {
    Button(title) { send(signal) }.buttonStyle(.webInline(tone)).textStyle(.xs).fixedSize()
      .webTooltip("Send \(signal)", describes: false).accessibilityLabel("Send \(signal)")
  }
}

/// A failed request inside a card.
struct DiagnosticsError: View {
  let text: String
  var color = Theme.destructive

  init(_ text: String, color: Color = Theme.destructive) { (self.text, self.color) = (text, color) }

  var body: some View {
    HStack(alignment: .top, spacing: Zoom.px(8)) {
      Icon(.triangleAlert, size: 14).frame(height: Zoom.px(16))
      Text(text).textStyle(.xs).textSelection(.enabled)
    }
    .foregroundStyle(color)
  }
}

/// ResourceTelemetryDiagnostics.logic.ts, DiagnosticsSettings.logic.ts
enum DiagnosticsFormat {
  static func percent(_ value: Double?) -> String { String(format: "%.1f%%", ((value ?? 0) * 10).rounded() / 10) }
  static func bytes(_ value: JSON?) -> String { SettingsFormat.bytes(value?.number ?? 0) }
  static func rate(_ value: JSON?) -> String { "\(bytes(value))/s" }

  /// Two decimals, or none for a whole number.
  private static func short(_ value: Double, _ digits: Int = 2) -> String {
    let scale = pow(10, Double(digits))
    let rounded = (value * scale).rounded() / scale
    return String(format: "%.\(rounded == rounded.rounded() ? 0 : digits)f", rounded)
  }

  static func seconds(_ value: Double) -> String { short(value) }

  static func micros(_ value: Double) -> String {
    if value.rounded() < 1000 { return "\(Int(value.rounded())) µs" }
    return (value / 10).rounded() / 100 < 1000 ? "\(short(value / 1000)) ms" : "\(short(value / 1_000_000)) s"
  }

  static func cpuTime(_ seconds: Double) -> String {
    func fit(_ value: Double) -> String? {
      let digits = value >= 10 ? 1 : 2
      let scale = pow(10, Double(digits))
      return (value * scale).rounded() / scale < 60 ? short(value, digits) : nil
    }
    if let value = fit(seconds) { return "\(value)s" }
    if let value = fit(seconds / 60) { return "\(value)m" }
    return "\(short(seconds / 3600))h"
  }

  static func duration(_ ms: Double?) -> String {
    let ms = ms ?? 0
    return ms.rounded() < 1000 ? "\(Int(ms.rounded())) ms" : "\(short(ms / 1000, ms >= 10_000 ? 1 : 2)) s"
  }

  static func sampling(_ ms: Double) -> String {
    if ms <= 0 { return "Sampling on demand" }
    if ms < 1000 { return "Sampling every \(Int(ms.rounded())) ms" }
    let seconds = ms / 1000
    return "Sampling every \(seconds.formatted(.number.precision(.fractionLength(0...1)))) \(seconds == 1 ? "second" : "seconds")"
  }

  static func count(_ value: JSON?) -> String { (value?.int ?? 0).formatted() }

  static func ago(_ iso: JSON?, now: Date = .now) -> String {
    PaletteSearch.relativeTime(iso?.string.flatMap(Sidebar.parse), now: now) ?? ""
  }

  /// `formatProcessName`: the program's name without its folder.
  static func name(_ process: JSON) -> String {
    if let name = process["name"]?.string?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
    let command = process["command"]?.string ?? ""
    let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? command
    let bare = first.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
    return bare.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? bare
  }

  /// Server values are Effect `Option`s on the wire: `{_tag: "Some", value}`.
  static func some(_ value: JSON?) -> JSON? { value?["_tag"]?.string == "Some" ? value?["value"] : nil }
}
