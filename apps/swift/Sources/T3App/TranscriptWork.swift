import AppKit
import SwiftUI
import T3Core

/// WorkLogRow: one line of the agent's work, or of what happened to the thread.
struct WorkRow {
  enum Tone { case quiet, info, strong, danger }

  var icon: Lucide?
  var label: String
  /// After the label, fainter.
  var detail = ""
  var tone = Tone.quiet
  /// A failed step keeps its words and turns its icon red.
  var failed = false
  /// The icon says more than the tone does.
  var iconColor: NSColor?
  var time: String?
  /// Nil when there is nothing to open.
  var expanded: Bool?
  /// Text links at the end of the line.
  var links: [(title: String, open: () -> Void)] = []
  /// Shows the whole label instead of one line of it.
  var wraps = false
  /// A group's own line, which its list overlaps a little.
  var short = false
  /// Inside a group's list.
  var nested = false
  /// The whole line's click: opening it, or where it leads.
  var action: (() -> Void)?
}

extension TranscriptTextBuilder {
  mutating func work(_ row: WorkRow) {
    let edge = style.px(row.nested ? 18 : 2)
    let right = style.laneWidth - style.px(row.nested ? 8 : 2)
    let line = TranscriptLineBox(font: style.font(14, weight: row.tone == .danger || row.tone == .strong ? .medium : .regular), height: style.px(28))
    let ink: NSColor =
      switch row.tone {
      case .quiet: Theme.ns(.secondaryLabel)
      case .info: foreground.opacity(0.8)
      case .strong: foreground
      case .danger: Theme.ns(.destructive)
      }
    let tint = row.iconColor ?? (row.failed ? Theme.ns(.toolErrorIcon).opacity(0.4) : row.tone == .danger ? ink : Theme.ns(.iconMuted))
    let content = NSMutableAttributedString()
    let box = style.px(24)
    let below = line.baseline - (line.height + box) / 2
    let quiet = row.iconColor == nil && !row.failed && row.tone != .danger
    let blank = NSImage(size: NSSize(width: 1, height: 1))
    content.append(
      icon(row.icon.map { Icon.image($0, size: style.px(16), color: tint, strokeWidth: 2) } ?? blank, box: box, below: below, trailing: style.px(6), opacity: quiet ? 0.7 : 1))
    if row.nested { content.addAttribute(.transcriptSkip, value: true, range: NSRange(location: 0, length: 1)) }

    let start = edge + box + style.px(6)
    let base: [NSAttributedString.Key: Any] = [.font: line.font, .foregroundColor: ink]
    let words = NSMutableAttributedString(string: row.label, attributes: base)
    if !row.detail.isEmpty {
      words.append(
        NSAttributedString(string: "  " + row.detail, attributes: [.font: style.font(14), .foregroundColor: ink.opacity(0.7)]))
    }
    let chevron = style.px(16)
    var room = right - start - style.px(22)
    var tail = NSMutableAttributedString()
    for link in row.links {
      tail.append(
        NSAttributedString(string: "   ", attributes: base))
      tail.append(
        NSAttributedString(
          string: link.title,
          attributes: [.font: style.font(12, weight: .medium), .foregroundColor: Theme.ns(.primary), .transcriptUnderline: true, .link: self.link(link.open)]))
    }
    room -= tail.size().width
    if !row.wraps {
      let shown = Self.truncated(words, to: room)
      content.append(shown)
      content.append(tail)
      tail = NSMutableAttributedString()
      let small = style.font(12)
      let time = row.time.map {
        NSAttributedString(string: $0, attributes: [.font: small, .foregroundColor: NSColor.clear, .transcriptReveal: muted, .transcriptSkip: true])
      }
      let fits = time.map { shown.size().width + $0.size().width + style.px(16) < room } ?? false
      tail.append(NSAttributedString(string: "\t", attributes: [.font: small, .transcriptSkip: true]))
      if let time, fits { tail.append(time) }
      if let expanded = row.expanded {
        let cell = TranscriptIconCell(
          image: Icon.image(expanded ? .chevronDown : .chevronRight, size: style.px(12), color: Theme.ns(.iconMuted)), box: chevron,
          below: line.baseline - (line.height + chevron) / 2, opacity: 0.7)
        cell.leading = style.px(10)
        cell.reveals = !expanded || row.short
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        let piece = NSMutableAttributedString(attachment: attachment)
        piece.addAttributes([.font: style.font(1), .transcriptSkip: true], range: NSRange(location: 0, length: 1))
        tail.append(piece)
      }
      content.append(tail)
    } else {
      content.append(words)
      content.append(tail)
    }
    if let action = row.action {
      let target = link(action)
      content.enumerateAttribute(.link, in: NSRange(location: 0, length: content.length)) { value, range, _ in
        if value == nil { content.addAttributes([.link: target], range: range) }
      }
    }
    let lineBox = row.wraps ? TranscriptLineBox(font: line.font, height: style.prose.height) : row.short ? TranscriptLineBox(font: line.font, height: style.px(26), baseline: line.baseline) : line
    if row.wraps { space(style.px(2.6)) }
    append(content, lineBox) { paragraph in
      paragraph.firstLineHeadIndent = edge
      paragraph.headIndent = start
      paragraph.tailIndent = 0
      paragraph.tabStops = [NSTextTab(textAlignment: .right, location: right)]
      paragraph.lineBreakMode = row.wraps ? .byWordWrapping : .byClipping
    }
    if row.wraps { space(style.px(2.6)) }
  }

  /// One line of `text` that ends in "…" where it is wider than `width`.
  static func truncated(_ text: NSAttributedString, to width: CGFloat) -> NSAttributedString {
    // Nothing past a few hundred characters can show, and a thought runs to thousands.
    let capped = text.length > 600 ? text.attributedSubstring(from: NSRange(location: 0, length: 600)) : text
    if capped.length == text.length, capped.size().width <= width { return text }
    let dots = NSAttributedString(string: "…", attributes: capped.attributes(at: 0, effectiveRange: nil))
    var (low, high) = (0, capped.length)
    while low < high {
      let middle = (low + high + 1) / 2
      if capped.attributedSubstring(from: NSRange(location: 0, length: middle)).size().width + dots.size().width <= width { low = middle } else { high = middle - 1 }
    }
    let end = (capped.string as NSString).rangeOfComposedCharacterSequence(at: min(low, max(0, capped.length - 1))).location
    let result = NSMutableAttributedString(attributedString: capped.attributedSubstring(from: NSRange(location: 0, length: end)))
    result.append(dots)
    return result
  }

  /// WorkLogDetails `text`: a thought in full, under its row's label.
  mutating func thought(_ text: String, nested: Bool) {
    leading = style.px(nested ? 48 : 32)
    trailing = style.px(4)
    space(style.px(2))
    markdown(text, look: .reasoning)
    dropMargin()
    space(style.px(6))
  }

  /// WorkLogDetails `compact-panel`: plain lines, as of a task list.
  mutating func lines(_ text: String, nested: Bool = false) {
    leading = style.px(nested ? 22 : 6)
    trailing = style.px(8)
    append(text, style.line(TextStyle(size: 13, lineHeight: 21.125), mono: true), color: muted)
    space(style.px(16))
  }

  /// WorkLogDetails `panel`: a view under the row.
  mutating func panel(_ key: String, nested: Bool, top: CGFloat = 0, bottom: CGFloat? = nil, _ content: @escaping () -> some View) {
    leading = style.px(nested ? 22 : 6)
    trailing = style.px(nested ? 8 : 2)
    space(style.px(top))
    embed(key, content)
    space(style.px(bottom ?? (nested ? 10 : 16)))
  }

  // MARK: Messages

  /// TimelineRowTimestamp and the buttons beside it, which show while the pointer is on the message.
  mutating func messageMeta(_ actions: [TranscriptAction], time: String?, trailing atEnd: Bool) {
    let height = style.px(24)
    let line = TranscriptLineBox(font: style.font(12), height: height)
    let below = line.baseline - height
    let content = NSMutableAttributedString()
    let stamp = time.map {
      NSAttributedString(string: $0, attributes: [.font: line.font, .foregroundColor: NSColor.clear, .transcriptReveal: muted, .transcriptSkip: true])
    }
    let gap = NSMutableAttributedString(
      attributedString: icon(NSImage(size: NSSize(width: 1, height: 1)), box: style.px(8), below: 0))
    if atEnd, let stamp {
      content.append(stamp)
      content.append(gap)
    }
    for action in actions {
      content.append(
        button(
          action.icon, label: action.label, filled: action.on, below: below, trailing: style.px(atEnd ? 2 : 8),
          confirms: action.icon == .copy || action.icon == .link, reveals: !action.on, action.run))
    }
    if !atEnd, let stamp { content.append(stamp) }
    let edge = style.px(2)
    append(content, line) { paragraph in
      guard atEnd else { return }
      paragraph.alignment = .right
      paragraph.tailIndent = -edge
    }
  }
}

/// A button under a message, also in its context menu.
struct TranscriptAction {
  let label: String
  let icon: Lucide
  /// Filled and always shown, as a pinned response's pin is.
  var on = false
  let run: () -> Void

  var menuItem: TranscriptMenuItem { TranscriptMenuItem(title: label, run: run) }
}

extension Comparable {
  fileprivate func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

extension TranscriptRow {
  /// Whether it can share a line with the steps around it.
  var steps: Bool { request == nil && page == nil && WorkEntry.groups(item) }

  /// When it happened, as the web's timestamps say it.
  @MainActor var time: String? {
    startedAt.flatMap(Sidebar.parse).map { ClientSettings.formatTime(Date(timeIntervalSince1970: $0 / 1000)) }
  }
}

// MARK: - Panels

/// ShellCommandBlock.tsx and CommandOutputPanel.tsx: the command and what it printed.
struct CommandPanel: View {
  let row: TranscriptRow
  let thread: ThreadModel
  @State private var output: String?
  @State private var loading = true
  @State private var running = false
  @State private var failure: String?
  @State private var expanded = false
  /// The height the reader dragged the output to.
  @State private var height: CGFloat?
  @State private var shownHeight: CGFloat = 0

  private var code: TextStyle { TextStyle(size: FontSettings.shared.codeSize, lineHeight: FontSettings.shared.codeSize * 4 / 3) }

  var body: some View {
    let command = WorkEntry.unwrapped(row.item["input"]?.string ?? row.title)
    let long = command.count > 320 || command.count(where: \.isNewline) > 3
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(8)) {
        Text("$").textStyle(code, mono: true).foregroundStyle(Theme.mutedForeground).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Zoom.px(4)) {
          Text(Self.highlighted(command)).textStyle(code, mono: true).foregroundStyle(Theme.foreground.opacity(0.85))
            .lineLimit(expanded ? nil : 4).selectableInTranscript()
          if long {
            Button(expanded ? "Show less" : "Show more") { expanded.toggle() }.buttonStyle(.webInline(.muted)).font(Theme.Text.xs)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Zoom.px(13)).padding(.top, Zoom.px(7)).padding(.bottom, Zoom.px(6))
      .background(Theme.foreground.opacity(0.05))
      Rectangle().fill(Theme.border).frame(height: 1)
      result
    }
    .background(Theme.code)
    .clipShape(rounded(Theme.Radius.lg))
    .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border) }
    .task(id: row.revision) { await follow() }
  }

  @ViewBuilder private var result: some View {
    let shown = Self.trimmed(output ?? row.item["output"]?.string.map(TerminalOutput.plainText) ?? "")
    if shown.isEmpty {
      if let failure {
        Text("Couldn't load output: \(failure)").foregroundStyle(Theme.destructive).modifier(Line(code: code))
      } else if loading || !running {
        Text(loading ? "Loading output…" : "No output.").italic().foregroundStyle(Theme.mutedForeground).modifier(Line(code: code))
      }
    } else {
      ScrollView {
        Text(shown).textStyle(code, mono: true).foregroundStyle(Theme.mutedForeground)
          .frame(maxWidth: .infinity, alignment: .leading).selectableInTranscript()
          .padding(.horizontal, Zoom.px(13))
      }
      .defaultScrollAnchor(running ? .bottom : .top)
      .frame(height: height)
      .frame(maxHeight: height ?? Zoom.px(320)).fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
      .padding(.top, Zoom.px(6))
      OutputResizeHandle(height: $height, shown: shownHeight)
    }
  }

  private struct Line: ViewModifier {
    let code: TextStyle
    func body(content: Content) -> some View {
      content.textStyle(code, mono: true).padding(.horizontal, Zoom.px(13)).padding(.vertical, Zoom.px(6))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func follow() async {
    defer { (loading, running) = (false, false) }
    guard row.item["output"]?.string == nil || WorkEntry(row.item, cwd: nil).status == .running else { return }
    do {
      for try await update in thread.commandOutput(itemId: row.id) { (output, running, loading) = (update.text, update.running, false) }
    } catch { failure = "\(error)" }
  }

  /// A native text lays out all of it at once.
  private static func trimmed(_ text: String) -> String {
    let end = text.trimmingCharacters(in: .newlines)
    return end.count > 20_000 ? "Earlier output not shown\n" + end.suffix(20_000) : end
  }

  /// Shiki's shell colors: the program, then its arguments.
  static func highlighted(_ command: String) -> AttributedString {
    let value = MarkdownCache.code(command, language: "sh")
    guard value.runs.allSatisfy({ $0.foregroundColor == nil }), let end = command.firstIndex(where: \.isWhitespace) else { return value }
    var program = AttributedString(String(command[..<end]))
    program.foregroundColor = SyntaxColors.color(.function)
    var rest = AttributedString(String(command[end...]))
    rest.foregroundColor = SyntaxColors.color(.variable)
    return program + rest
  }
}

/// OutputResizeHandle: a bar to drag the output taller; a double click undoes it.
private struct OutputResizeHandle: View {
  @Binding var height: CGFloat?
  let shown: CGFloat
  @State private var start: CGFloat?
  @State private var hovering = false

  var body: some View {
    Capsule().fill(hovering || start != nil ? Theme.mutedForeground : Theme.mutedForeground.opacity(0.35))
      .frame(width: Zoom.px(32), height: Zoom.px(2))
      .frame(maxWidth: .infinity).frame(height: Zoom.px(12))
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .pointerStyle(.rowResize)
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { drag in
            let from = start ?? shown
            start = from
            height = min(max(from + drag.translation.height, Zoom.px(16)), Zoom.px(640))
          }
          .onEnded { _ in start = nil })
      .onTapGesture(count: 2) { height = nil }
      .accessibilityLabel("Resize command output")
      .accessibilityAdjustableAction { change in
        height = min(max(shown + (change == .increment ? 16 : -16), Zoom.px(16)), Zoom.px(640))
      }
  }
}

/// FileReadResult.tsx: what a tool read or answered, under the path it is from.
struct FileReadPanel: View {
  let path: String?
  /// What the tool was asked, where no path says it.
  var arguments = ""
  /// Nil while it loads.
  let text: String?

  private var code: TextStyle { TextStyle(size: FontSettings.shared.codeSize, lineHeight: FontSettings.shared.codeSize * TextStyle.relaxed) }

  var body: some View {
    let (first, content) = Self.lines(text ?? "")
    VStack(alignment: .leading, spacing: 0) {
      if let path {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        HStack(spacing: Zoom.px(8)) {
          (Text(path.dropLast(name.count)).foregroundStyle(Theme.mutedForeground.opacity(0.7)) + Text(name).foregroundStyle(Theme.foreground))
            .lineLimit(1).truncationMode(.head)
          Spacer(minLength: 0)
          if let first {
            let last = first + content.count(where: \.isNewline)
            Text(first == last ? "L\(first)" : "L\(first)-\(last)").foregroundStyle(Theme.mutedForeground).fixedSize()
          }
        }
        .textStyle(code, mono: true)
        .padding(.horizontal, Zoom.px(11)).padding(.top, Zoom.px(7)).padding(.bottom, Zoom.px(6))
        Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1)
      } else if !arguments.isEmpty {
        section(arguments, language: "json")
        if text != "" { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
      }
      if text == nil {
        Text("Loading…").textStyle(code, mono: true).foregroundStyle(Theme.mutedForeground)
          .padding(.horizontal, Zoom.px(11)).padding(.top, Zoom.px(6)).padding(.bottom, Zoom.px(7))
      } else if !content.isEmpty {
        section(content, language: path.map { ($0 as NSString).pathExtension } ?? "json")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.foreground.opacity(0.0135), in: rounded(Theme.Radius.md))
    .overlay { rounded(Theme.Radius.md).strokeBorder(Theme.border.opacity(0.7)) }
  }

  private func section(_ text: String, language: String) -> some View {
    ScrollView {
      Text(MarkdownCache.code(text, language: language))
        .textStyle(code, mono: true).foregroundStyle(Theme.foreground.opacity(0.9))
        .frame(maxWidth: .infinity, alignment: .leading).selectableInTranscript()
        .padding(.horizontal, Zoom.px(11)).padding(.top, Zoom.px(6)).padding(.bottom, Zoom.px(7))
    }
    .frame(maxHeight: Zoom.px(256)).fixedSize(horizontal: false, vertical: true)
  }

  /// The numbers some tools print before each line, as the first one's number and the plain lines.
  /// A native text lays out all of it at once, hence the cap.
  private static func lines(_ text: String) -> (first: Int?, text: String) {
    let text = text.prefix(40_000).trimmingCharacters(in: .newlines)
    guard let start = text.prefixMatch(of: /\s*(\d+)(?:→|\t)/) else { return (nil, text) }
    var plain: [Substring] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      guard let number = line.prefixMatch(of: /\s*\d+(?:→|\t)/) else { return (nil, text) }
      plain.append(line[number.range.upperBound...])
    }
    return (Int(start.output.1), plain.joined(separator: "\n"))
  }

  static func arguments(_ item: JSON) -> String {
    guard let input = item["input"], !input.isNull, input.object?.isEmpty != true else { return "" }
    return input.string ?? input.serialized()
  }

  /// The text of a tool's result, wherever its provider puts it.
  static func output(_ item: JSON) -> String {
    let output = item["output"] ?? item["results"] ?? .null
    func text(_ value: JSON) -> [String] {
      if let string = value.string { return [string] }
      if let list = value.array { return list.flatMap(text) }
      if let string = value["text"]?.string { return [string] }
      return value["content"].map(text) ?? []
    }
    let found = text(output)
    if !found.isEmpty { return found.joined(separator: "\n") }
    return output.isNull ? "" : output.serialized()
  }
}

/// What an edit changed, with the way to its diff.
struct FileChangePanel: View {
  let item: JSON
  let open: () -> Void

  var body: some View {
    let lines = ([item["diffStr"]?.string] + (item["changes"]?.array ?? []).map { $0["diff"]?.string ?? $0["diffStr"]?.string })
      .compactMap { $0 }.flatMap { $0.split(separator: "\n") }
    let added = lines.count { $0.hasPrefix("+") && !$0.hasPrefix("+++") }
    let removed = lines.count { $0.hasPrefix("-") && !$0.hasPrefix("---") }
    HStack(spacing: Zoom.px(8)) {
      WebButton("Open diff", variant: .outline, size: .xs, action: open)
      if added + removed > 0 {
        (Text("+\(added)").foregroundStyle(Theme.color(.diffAddition)) + Text(" −\(removed)").foregroundStyle(Theme.color(.diffDeletion)))
          .textStyle(.xs, mono: true)
      }
    }
  }
}
