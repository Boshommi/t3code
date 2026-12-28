import AppKit
import SwiftUI
import T3Core

/// Settings → Keybindings (`KeybindingsSettings.tsx`).
struct KeybindingsSettingsView: View {
  let scope: SettingsScope
  @State private var editor = KeybindingsEditor()
  @State private var query = ""
  @State private var adding = false

  var body: some View {
    let locked = notice
    SettingsSection("Keybindings") {
      HStack(spacing: Zoom.px(8)) {
        WebInput("Search keybindings", text: $query, icon: .search)
          .onKeyPress(.escape) {
            guard !query.isEmpty else { return .ignored }
            query = ""
            return .handled
          }
        WebButton("Add keybinding", icon: .plus, variant: .outline, size: .multiline) { adding = true }
          .webDisabled(adding || locked != nil).fixedSize()
        WebButton(icon: .fileJson, label: "Open keybindings.json", variant: .outline, size: .icon, action: openFile)
          .webDisabled(path == nil).webTooltip("Open keybindings.json", describes: false)
      }
      .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(12))
    }
    .settingsTarget("Keybindings")
    if let locked { Text(locked).textStyle(.xs).foregroundStyle(Theme.mutedForeground) }
    VStack(alignment: .leading, spacing: Zoom.px(32)) {
      if adding {
        SettingsCard { NewKeybindingRow(editor: editor) { adding = false } }
      }
      if editor.rows.isEmpty {
        ForEach([384.0, 288], id: \.self) { height in
          VStack(alignment: .leading, spacing: Zoom.px(10)) {
            WebSkeleton(.pill).frame(width: Zoom.px(96), height: Zoom.px(12))
            WebSkeleton(.card).frame(height: Zoom.px(height))
          }
        }
      } else {
        let groups = KeybindingRows.grouped(KeybindingRows.filter(editor.rows, query))
        ForEach(groups) { group in
          SettingsSection(group.title) { ForEach(group.rows) { KeybindingSettingsRow(row: $0, editor: editor).equatable() } }
        }
        if groups.isEmpty {
          SettingsCard {
            Text("No keybindings match your search.").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
              .padding(.horizontal, Zoom.px(16)).padding(.vertical, Zoom.px(48)).frame(maxWidth: .infinity)
          }
        }
      }
    }
    .allowsHitTesting(locked == nil)
    .onChange(of: SettingsModel.shared.target) { _, target in if target != nil { query = "" } }
    .task(id: scope.model.rules) {
      editor.models = scope.models
      // The page opens at once; its rows take a long frame.
      if editor.rows.isEmpty { try? await Task.sleep(for: .milliseconds(16)) }
      editor.rules = scope.model.rules
      if Debug.settingsSheet("new-keybinding") { adding = true }
    }
    .onChange(of: scope.models.map(\.key)) { editor.models = scope.models }
  }

  private var path: String? { scope.model.config["keybindingsConfigPath"]?.string }

  private var notice: String? {
    if scope.project != nil { return "Environment-wide setting. Select All projects to change it." }
    return scope.models.isEmpty ? "Connect an environment to change keybindings." : nil
  }

  private func openFile() {
    guard let path else { return }
    Task {
      do { try await scope.model.openInPreferredEditor(path) } catch {
        WebToasts.show(.error, "Unable to open keybindings file", description: "\(error)")
      }
    }
  }
}

private struct NoEditorError: Error, CustomStringConvertible {
  var description: String { "No available editors found." }
}

extension AppModel {
  /// `useOpenInPreferredEditor`: the editor picked last if the server has it, else its first.
  func openInPreferredEditor(_ path: String) async throws {
    let editors = config["availableEditors"]?.array?.compactMap(\.string) ?? []
    let preferred = UserDefaults.standard.string(forKey: "preferredEditor") ?? ""
    let editor = editors.contains(preferred) ? preferred : editors.first { $0 != "file-manager" } ?? editors.first
    guard let connection = viewConnection else { return }
    guard let editor else { throw NoEditorError() }
    _ = try await connection.call("shell.openInEditor", payload: ["cwd": .string(path), "editor": .string(editor)])
  }
}

@MainActor @Observable private final class KeybindingsEditor {
  @ObservationIgnored var models: [AppModel] = []
  private(set) var rows: [KeybindingRow] = []
  /// The command being saved.
  private(set) var saving: String?
  @ObservationIgnored var rules: [KeybindingRule] = [] { didSet { rows = KeybindingRows.build(rules) } }

  func save(command: String, key: String, when: String, replace: KeybindingRow?, saved: @escaping () -> Void = {}) {
    var payload = Self.target(command: command, key: key.trimmingCharacters(in: .whitespaces), when: when)
    if let replace, replace.rule != nil { payload["replace"] = .object(Self.target(replace)) }
    write("server.upsertKeybinding", command, payload, failure: "Unable to save keybinding", saved: saved)
  }

  func reset(_ row: KeybindingRow) {
    guard let key = row.defaultKey else { return }
    save(command: row.command, key: key, when: row.defaultWhen, replace: row)
  }

  func unassign(_ row: KeybindingRow) { save(command: row.command, key: row.key, when: "false", replace: row) }

  func remove(_ row: KeybindingRow) {
    write("server.removeKeybinding", row.command, Self.target(row), failure: "Unable to remove keybinding")
  }

  private static func target(_ row: KeybindingRow) -> [String: JSON] { target(command: row.command, key: row.key, when: row.when) }

  private static func target(command: String, key: String, when: String) -> [String: JSON] {
    var target: [String: JSON] = ["command": .string(command), "key": .string(key)]
    if !when.isEmpty { target["when"] = .string(when) }
    return target
  }

  private func write(
    _ method: String, _ command: String, _ payload: [String: JSON], failure: String, saved: @escaping () -> Void = {}
  ) {
    saving = command
    Task {
      var failed: Error?
      for model in models {
        guard let connection = model.connection else { continue }
        do {
          _ = try await connection.call(method, payload: .object(payload))
          await model.reloadConfig()
        } catch { failed = failed ?? error }
      }
      saving = nil
      if let failed { WebToasts.show(.error, failure, description: "\(failed)") } else { saved() }
    }
  }
}

private struct KeybindingSettingsRow: View, Equatable {
  let row: KeybindingRow
  let editor: KeybindingsEditor
  @State private var key: String
  @State private var when: WhenNode?
  @State private var whenValid = true
  @State private var recording = false
  @State private var hovering = false
  @State private var menuOpen = false

  init(row: KeybindingRow, editor: KeybindingsEditor) {
    (self.row, self.editor) = (row, editor)
    _key = State(initialValue: row.key)
    _when = State(initialValue: row.rule?.when)
  }

  nonisolated static func == (left: Self, right: Self) -> Bool { left.row == right.row }

  var body: some View {
    let expression = when?.withoutUnset?.expression ?? ""
    let dirty = key != row.key || expression != row.when
    let saving = editor.saving == row.command
    Group {
      if row.isUnassigned && !dirty {
        SettingsRow(row.label, description: "No keyboard shortcut assigned. Click Unassigned to set one.") {
          controls(dirty: dirty, saving: saving, expression: expression)
        }
        .titleAccessory(badge)
      } else {
        SettingsRow(row.label) {
          KeybindingWhen(label: row.label, expression: expression, node: $when, valid: $whenValid)
        } control: {
          controls(dirty: dirty, saving: saving, expression: expression)
        }
        .titleAccessory(badge)
      }
    }
    .onHover { hovering = $0 }
  }

  @ViewBuilder private var badge: some View {
    if row.source != .standard { WebBadge(row.source.rawValue, variant: .outline, size: .sm).webTooltip(row.command) }
  }

  @ViewBuilder private func controls(dirty: Bool, saving: Bool, expression: String) -> some View {
    HStack(spacing: Zoom.px(6)) {
      KeybindingConflictWarning(labels: KeybindingRows.conflicts(editor.rows, id: row.id, key: key, when: expression))
      menu(saving: saving).opacity(hovering || menuOpen ? 1 : 0)
      if dirty {
        WebButton(saving ? "Saving" : "Save", size: .sm) { editor.save(command: row.command, key: key, when: expression, replace: row) }
          .webDisabled(saving || key.isEmpty || !whenValid)
      }
      if recording || dirty {
        KeyCaptureField(label: "Keybinding for \(row.label)", value: key, recording: $recording) { press in
          guard let press else { return cancel(expression) }
          key = press
          // Giving an unassigned row a shortcut brings back its default condition.
          if row.isUnassigned, expression == "false" { when = WhenNode(parsing: row.defaultWhen) }
        }
      } else {
        pill
      }
    }
  }

  private func cancel(_ expression: String) {
    key = row.key
    if row.isUnassigned, expression == row.defaultWhen { when = row.rule?.when }
  }

  private var pill: some View {
    let shortcut = row.isUnassigned ? nil : row.rule?.shortcut
    return Button { recording = true } label: {
      WebHovering { hovered in
        Group {
          if let shortcut {
            HStack(spacing: Zoom.px(4)) { ForEach(Array(shortcut.keyParts.enumerated()), id: \.offset) { WebKbd($0.element) } }
          } else {
            Text("Unassigned").textStyle(.sm).foregroundStyle(Theme.mutedForeground)
          }
        }
        .padding(.horizontal, Zoom.px(6) + Theme.borderWidth).frame(height: Zoom.px(28))
        .box(hovered ? Theme.accent : .clear, border: hovered ? Theme.border.opacity(0.7) : .clear, radius: Theme.Radius.md)
      }
    }
    .buttonStyle(.webBare).padding(.trailing, -Zoom.px(6))
    .accessibilityLabel("Change shortcut for \(row.label), \(shortcut?.label ?? "Unassigned")")
  }

  @ViewBuilder private func menu(saving: Bool) -> some View {
    let canReset = row.source == .custom && row.defaultKey != nil
    let canUnassign = row.source == .standard && row.rule != nil
    // Reset to default is the way back; removing would drop the default for good.
    let canRemove = row.source != .standard && !row.isUnassigned
    if canReset || canUnassign || canRemove {
      WebMenu(align: .end, isOpen: $menuOpen) {
        if canReset { WebMenuItem("Reset to default") { editor.reset(row) } }
        if canUnassign { WebMenuItem("Unassign", role: .destructive) { editor.unassign(row) } }
        if canRemove { WebMenuItem("Remove", role: .destructive) { editor.remove(row) } }
      } label: {
        Icon(.ellipsis, size: 14)
      }
      .buttonStyle(.web(.ghostMuted, size: .iconSm)).webDisabled(saving)
      .accessibilityLabel("Actions for \(row.label)")
    }
  }
}

private struct NewKeybindingRow: View {
  let editor: KeybindingsEditor
  let close: () -> Void
  @State private var command: String?
  @State private var picking = true
  @State private var search = ""
  @State private var key = ""
  @State private var when: WhenNode?
  @State private var whenValid = true
  @State private var recording = false

  var body: some View {
    let expression = when?.withoutUnset?.expression ?? ""
    let label = command.map(KeybindingRows.label)
    let saving = editor.saving != nil
    SettingsRow("New keybinding") {
      KeybindingWhen(label: label ?? "new keybinding", expression: expression, node: $when, valid: $whenValid)
    } control: {
      WebCombobox(search: "Search", query: $search, width: 384, isOpen: $picking) {
        let shortcuts = Dictionary(grouping: editor.rows.filter { $0.when != "false" && $0.rule != nil }, by: \.command)
        KeybindingRows.options(editor.rules).filter { KeybindingRows.matches(command: $0, search) }.map { option in
          WebMenuEntry(
            title: KeybindingRows.label(option), mark: .check(option == command), action: { command = option },
            trailing: shortcuts[option].map(chips))
        }
      } label: {
        Text(label ?? "Command")
      }
      .buttonStyle(.webSelect(size: .sm, fill: true)).frame(width: Zoom.px(224))
      KeybindingConflictWarning(labels: KeybindingRows.conflicts(editor.rows, id: "new", key: key, when: expression))
      KeyCaptureField(label: "Keybinding for \(label ?? "new keybinding")", value: key, recording: $recording) { key = $0 ?? "" }
      WebButton(saving ? "Saving" : "Save", size: .sm) {
        if let command { editor.save(command: command, key: key, when: expression, replace: nil, saved: close) }
      }
      .webDisabled(saving || command == nil || key.isEmpty || !whenValid)
      WebButton(icon: .x, label: "Cancel new keybinding", variant: .ghostMuted, size: .iconSm, action: close)
        .webDisabled(saving).webTooltip("Cancel", describes: false)
    }
    .background(Theme.muted.opacity(0.15))
  }

  private func chips(_ rows: [KeybindingRow]) -> AnyView {
    AnyView(
      VStack(alignment: .trailing, spacing: Zoom.px(4)) {
        ForEach(rows) { row in if let shortcut = row.rule?.shortcut { WebKbd(shortcut.label) } }
      })
  }
}

private struct KeybindingConflictWarning: View {
  let labels: [String]

  var body: some View {
    if !labels.isEmpty {
      let list = labels.prefix(3).joined(separator: ", ")
      KeybindingWarning(
        label: "Conflicts with \(list)\(labels.count > 3 ? ", and more" : "").",
        detail: "The most recent matching binding wins when both conditions can apply.")
    }
  }
}

private struct UnknownConditionWarning: View {
  let names: [String]

  var body: some View {
    if !names.isEmpty {
      KeybindingWarning(
        label: names.count == 1 ? "Unknown condition: \(names[0])" : "Unknown conditions: \(names.joined(separator: ", "))",
        detail:
          "T3 Code does not recognize this condition yet. It can still be saved, but it may not match unless the runtime provides it.",
        size: 18, saysLabel: false)
    }
  }
}

private struct KeybindingWarning: View {
  let label: String
  let detail: String
  var size: CGFloat = 20
  var saysLabel = true

  var body: some View {
    WebHovering { hovered in
      Icon(.triangleAlert, size: 14).foregroundStyle(Theme.warning).frame(width: Zoom.px(size), height: Zoom.px(size))
        .background(hovered ? Theme.warning.opacity(0.1) : .clear, in: rounded(Theme.Radius.sm))
    }
    .webTooltip(saysLabel ? "\(label) \(detail)" : detail)
    .accessibilityElement().accessibilityLabel(label)
  }
}

/// The shortcut as a field that takes the next press while `recording`. Escape without modifiers gives nil.
private struct KeyCaptureField: View {
  let label: String
  let value: String
  @Binding var recording: Bool
  let captured: (String?) -> Void

  var body: some View {
    let empty = recording || value.isEmpty
    Button { recording = true } label: {
      Text(recording ? "Press shortcut" : value.isEmpty ? "Unassigned" : value).textStyle(.sm, mono: true).lineLimit(1)
        .foregroundStyle(empty ? Theme.placeholder : Theme.foreground)
        .padding(.horizontal, Zoom.px(10)).frame(width: Zoom.px(176), height: Zoom.px(28), alignment: .leading)
        .background { WebFieldSurface(shape: WebShape(radius: Zoom.px(8)), focused: recording) }
    }
    .buttonStyle(.webBare)
    .background {
      if recording {
        KeyRecorder { press in
          recording = false
          if let press { captured(press.isEmpty ? nil : press) }
        }
      }
    }
    .accessibilityLabel(label).accessibilityValue(value)
  }
}

/// Takes key presses while it is on screen: a shortcut, "" for Escape, nil when the field loses focus.
struct KeyRecorder: NSViewRepresentable {
  /// For a text field that is recording: it stays focused, and clicks do not end the recording.
  var keepsFocus = false
  let done: (String?) -> Void

  func makeNSView(context: Context) -> RecorderView {
    let view = RecorderView()
    view.keepsFocus = keepsFocus
    return view
  }

  func updateNSView(_ view: RecorderView, context: Context) { view.done = done }
  static func dismantleNSView(_ view: RecorderView, coordinator: ()) { view.stop() }

  final class RecorderView: NSView {
    var done: (String?) -> Void = { _ in }
    var keepsFocus = false
    private var monitor: Any?
    private var observer: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      Shortcuts.shared.recording = true
      if !keepsFocus { window.makeFirstResponder(nil) }
      monitor = NSEvent.addLocalMonitorForEvents(matching: keepsFocus ? .keyDown : [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
        guard let self else { return event }
        guard event.type == .keyDown else {
          // After the click, so that one on the field itself ends the recording too.
          DispatchQueue.main.async { self.done(nil) }
          return event
        }
        guard event.window === self.window else { return event }
        let bare = event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
        if event.keyCode == 53, bare { self.done("") } else if let press = KeyStroke(event)?.recorded { self.done(press) }
        return nil
      }
      observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.done(nil) }
      }
    }

    func stop() {
      if let monitor {
        NSEvent.removeMonitor(monitor)
        Shortcuts.shared.recording = false
      }
      if let observer { NotificationCenter.default.removeObserver(observer) }
      (monitor, observer) = (nil, nil)
    }
  }
}

// MARK: Conditions

private struct KeybindingWhen: View {
  let label: String
  let expression: String
  @Binding var node: WhenNode?
  @Binding var valid: Bool
  @State private var open = false

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Text("When").textStyle(.xs.leading(12)).foregroundStyle(Theme.mutedForeground.opacity(0.7))
      Button { open = true } label: {
        Text(expression.isEmpty ? "Always" : expression).textStyle(.xs2, mono: true).lineLimit(1).truncationMode(.tail)
        Icon(.chevronDown, size: 14).opacity(0.6)
      }
      .buttonStyle(.web(expression.isEmpty ? .ghostMuted : .ghost, size: .micro))
      .accessibilityLabel("Edit when clause for \(label)").accessibilityValue(expression.isEmpty ? "Always" : expression)
      .webPopover(isPresented: $open, align: .start, offset: 6, width: 578) { WhenEditor(node: $node, valid: $valid) }
    }
    .frame(height: Zoom.px(24))
    // The description of the original row starts 2 pixels higher than a status line.
    .padding(.top, -Zoom.px(2))
    .onChange(of: open) { if !open { valid = true } }
  }
}

/// `WhenExpressionBuilder`.
private struct WhenEditor: View {
  @Binding var node: WhenNode?
  @Binding var valid: Bool
  @State private var text: String

  init(node: Binding<WhenNode?>, valid: Binding<Bool>) {
    _node = node
    _valid = valid
    _text = State(initialValue: node.wrappedValue?.withoutUnset?.expression ?? "")
  }

  var body: some View {
    let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let parsed = WhenNode(parsing: text)
    let broken = !blank && parsed == nil
    VStack(alignment: .leading, spacing: Zoom.px(12)) {
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        Text("When").textStyle(.sm, .medium)
        Spacer(minLength: 0)
        AddButtons(condition: addCondition, group: addGroup).webDisabled(broken)
      }
      VStack(alignment: .leading, spacing: Zoom.px(6)) {
        WebInput(
          "Always", text: Binding(get: { text }, set: write), size: .compact, mono: true, invalid: broken
        ) {
          UnknownConditionWarning(names: KeybindingRows.unknownVariables(parsed))
        }
        .accessibilityLabel("When expression")
        if broken {
          HStack(spacing: Zoom.px(6)) {
            Icon(.circleX, size: 14)
            Text("Use variables with !, &&, ||, and parentheses.").textStyle(.xs2)
          }
          .foregroundStyle(Theme.destructive)
        }
      }
      Group {
        if let node {
          WhenNodeEditor(node: node, change: set, remove: { set(nil) })
        } else {
          HStack(spacing: Zoom.px(8)) { AddButtons(first: .default, condition: addCondition, group: addGroup) }
            .padding(Zoom.px(12)).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.muted.opacity(0.15), in: rounded(Theme.Radius.md))
            .overlay {
              rounded(Theme.Radius.md).inset(by: Theme.borderWidth / 2)
                .stroke(Theme.border.opacity(0.8), style: StrokeStyle(lineWidth: Theme.borderWidth, dash: [Zoom.px(3), Zoom.px(3)]))
            }
        }
      }
      .allowsHitTesting(!broken)
      .overlay {
        if broken {
          Text("Fix the expression above to continue editing visually.").textStyle(.xs).foregroundStyle(Theme.destructive)
            .multilineTextAlignment(.center).padding(Zoom.px(16)).frame(maxWidth: .infinity, maxHeight: .infinity)
            .box(Theme.background.opacity(0.75), border: Theme.destructive.opacity(0.3), radius: Theme.Radius.lg)
        }
      }
    }
  }

  private func write(_ next: String) {
    text = next
    let blank = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let parsed = WhenNode(parsing: next)
    valid = blank || parsed != nil
    if valid { node = parsed }
  }

  private func set(_ next: WhenNode?) {
    text = next?.withoutUnset?.expression ?? ""
    valid = true
    node = next
  }

  private func addCondition() { set(node.map { .and($0, .unset) } ?? .unset) }

  private func addGroup() {
    let group = WhenNode.group(or: true)
    set(node.map { .and($0, group) } ?? group)
  }
}

private struct AddButtons: View {
  var first = WebButtonVariant.outline
  let condition: () -> Void
  let group: () -> Void

  var body: some View {
    WebButton("Condition", icon: .plus, variant: first, size: .compact, action: condition)
    WebButton("Group", icon: .plus, variant: .outline, size: .compact, action: group)
  }
}

extension WhenNode {
  fileprivate static func group(or: Bool) -> WhenNode {
    let condition = WhenNode.identifier(KeybindingRows.variables[0])
    return or ? .or(condition, .not(condition)) : .and(condition, .not(condition))
  }

  fileprivate func flattened(or: Bool) -> [WhenNode] {
    switch self {
    case .and(let left, let right) where !or: left.flattened(or: or) + right.flattened(or: or)
    case .or(let left, let right) where or: left.flattened(or: or) + right.flattened(or: or)
    default: [self]
    }
  }

  fileprivate static func joined(_ nodes: [WhenNode], or: Bool) -> WhenNode? {
    nodes.dropFirst().reduce(nodes.first) { left, right in left.map { or ? .or($0, right) : .and($0, right) } }
  }

  fileprivate var condition: (name: String, negated: Bool)? {
    switch self {
    case .identifier(let name): (name, false)
    case .not(.identifier(let name)): (name, true)
    default: nil
    }
  }
}

/// `WhenExpressionNodeEditor`.
private struct WhenNodeEditor: View {
  let node: WhenNode
  var depth = 0
  let change: (WhenNode) -> Void
  var remove: (() -> Void)?

  var body: some View {
    if let condition = node.condition {
      HStack(spacing: Zoom.px(8)) {
        not(isOn: condition.negated) { change($0 ? .not(.identifier(condition.name)) : .identifier(condition.name)) }
          .accessibilityLabel(condition.name.isEmpty ? "Negate condition" : "Negate \(condition.name)")
        select(condition)
        removeButton
      }
      .padding(.horizontal, Zoom.px(8) + Theme.borderWidth).padding(.vertical, Zoom.px(8) + Theme.borderWidth)
      .box(Theme.background.opacity(0.6), border: Theme.border.opacity(0.7), radius: Theme.Radius.md)
    } else if case .not(let inner) = node {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        HStack(spacing: Zoom.px(8)) {
          not(isOn: true) { if !$0 { change(inner) } }
          Spacer(minLength: 0)
          removeButton
        }
        branch(Theme.border.opacity(0.7)) {
          WhenNodeEditor(node: inner, depth: depth + 1, change: { change(.not($0)) })
        }
      }
      .padding(Zoom.px(8) + Theme.borderWidth)
      .box(
        depth > 0 ? Theme.background.opacity(0.5) : Theme.muted.opacity(0.2), border: Theme.border.opacity(depth > 0 ? 0.5 : 0.7),
        radius: Theme.Radius.lg)
    } else {
      group
    }
  }

  private var group: some View {
    let isOr = if case .or = node { true } else { false }
    let children = node.flattened(or: isOr)
    let set = { (nodes: [WhenNode]) in change(WhenNode.joined(nodes, or: isOr) ?? .identifier(KeybindingRows.variables[0])) }
    return VStack(alignment: .leading, spacing: Zoom.px(8)) {
      HStack(spacing: Zoom.px(8)) {
        WebSelect(
          "Operator", selection: Binding(get: { isOr }, set: { or in WhenNode.joined(children, or: or).map(change) }),
          options: [WebOption(false, "and"), WebOption(true, "or")], size: .compact, fill: true
        )
        .frame(width: Zoom.px(96))
        AddButtons(condition: { set(children + [.unset]) }, group: { set(children + [.group(or: !isOr)]) })
        Spacer(minLength: 0)
        removeButton
      }
      ForEach(Array(children.enumerated()), id: \.offset) { index, child in
        branch(Theme.border.opacity(depth == 0 ? 1 : 0.7)) {
          WhenNodeEditor(
            node: child, depth: depth + 1,
            change: { next in
              var children = children
              children[index] = next
              set(children)
            },
            remove: {
              var children = children
              children.remove(at: index)
              set(children)
            })
        }
      }
    }
    .padding(Zoom.px(8) + Theme.borderWidth)
    .box(
      depth > 0 ? Theme.background.opacity(0.55) : Theme.muted.opacity(0.1), border: Theme.border.opacity(depth > 0 ? 0.7 : 0.6),
      radius: Theme.Radius.lg)
  }

  /// A child with the tree line at its left.
  private func branch(_ color: Color, @ViewBuilder content: () -> some View) -> some View {
    AnyView(content()).padding(.leading, Zoom.px(16))
      .overlay(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          color.frame(width: Theme.borderWidth)
          color.frame(width: Zoom.px(10), height: Theme.borderWidth).offset(y: Zoom.px(16))
        }
        .padding(.leading, Zoom.px(6)).allowsHitTesting(false)
      }
  }

  private func not(isOn: Bool, _ set: @escaping @MainActor (Bool) -> Void) -> some View {
    WebToggle("Not", isOn: Binding(get: { isOn }, set: set), variant: .outline, size: .compact).frame(minWidth: Zoom.px(40))
  }

  private func select(_ condition: (name: String, negated: Bool)) -> some View {
    let known = KeybindingRows.variables
    let names = condition.name.isEmpty || known.contains(condition.name) ? known : [condition.name] + known
    return HStack(spacing: Zoom.px(4)) {
      WebSelect(
        "Condition",
        selection: Binding(
          get: { condition.name }, set: { change(condition.negated ? .not(.identifier($0)) : .identifier($0)) }),
        options: names.map { WebOption($0, $0) }, placeholder: "Condition", size: .compact, fill: true)
      if !condition.name.isEmpty { UnknownConditionWarning(names: known.contains(condition.name) ? [] : [condition.name]) }
    }
  }

  @ViewBuilder private var removeButton: some View {
    if let remove {
      let label = depth == 0 ? "Clear all conditions" : node.condition != nil ? "Remove condition" : "Remove group and its conditions"
      WebButton(icon: .minus, label: label, variant: .ghost, size: .iconSm, action: remove).webTooltip(label, side: .top, describes: false)
    }
  }
}
