import Foundation

/// Port of components/settings/KeybindingsSettings.logic.ts: what Settings → Keybindings lists.
public struct KeybindingRow: Identifiable, Equatable, Sendable {
  public enum Source: String, Sendable { case standard = "Default", custom = "Custom", project = "Project" }

  public let id: String
  public let command: String
  public let label: String
  public let key: String
  public let when: String
  public let source: Source
  public let isUnassigned: Bool
  public let defaultKey: String?
  public let defaultWhen: String
  /// Nil for a command that has no shortcut at all.
  public let rule: KeybindingRule?
}

public struct KeybindingGroup: Identifiable, Sendable {
  public let id: String
  public let title: String
  public let rows: [KeybindingRow]
}

public enum KeybindingRows {
  /// `buildKeybindingRows`: every rule, then the commands without one.
  public static func build(_ rules: [KeybindingRule]) -> [KeybindingRow] {
    var rows: [String: KeybindingRow] = [:]
    let defaults = Dictionary(grouping: Keybindings.defaults, by: \.command)
    let own = Dictionary(grouping: rules, by: \.command)
    for rule in rules {
      let standard = defaultRule(for: rule, defaults: defaults[rule.command] ?? [], bound: own[rule.command] ?? [])
      let (key, when) = (rule.shortcut.input, rule.when?.expression ?? "")
      let id = [rule.command, key, when].joined(separator: "\0")
      let isDefault = standard.map { $0.shortcut.input == key && ($0.when?.expression ?? "") == when } ?? false
      rows[id] = KeybindingRow(
        id: id, command: rule.command, label: label(rule.command), key: key, when: when,
        source: rule.command.hasPrefix("script.") ? .project : isDefault ? .standard : .custom,
        isUnassigned: when == "false" && standard?.shortcut.input == key, defaultKey: standard?.shortcut.input,
        defaultWhen: standard?.when?.expression ?? "", rule: rule)
    }
    for command in commands where own[command] == nil {
      let id = "\(command)\0\0"
      rows[id] = KeybindingRow(
        id: id, command: command, label: label(command), key: "", when: "", source: .standard, isUnassigned: true,
        defaultKey: nil, defaultWhen: "", rule: nil)
    }
    return rows.values.sorted {
      let order = compare($0.command, $1.command) { $0 }
      return (order == .orderedSame ? $0.key.localizedStandardCompare($1.key) : order) == .orderedAscending
    }
  }

  /// `defaultBindingForBinding`. An edited row does not record which default it replaced; a default the command
  /// still has, or that is unassigned, cannot be it.
  private static func defaultRule(for rule: KeybindingRule, defaults: [KeybindingRule], bound: [KeybindingRule]) -> KeybindingRule? {
    if let same = defaults.first(where: { $0.shortcut.input == rule.shortcut.input && $0.when == rule.when }) { return same }
    if rule.when == .identifier("false"), let same = defaults.first(where: { $0.shortcut.input == rule.shortcut.input }) { return same }
    func find(_ list: [KeybindingRule]) -> KeybindingRule? {
      list.first { entry in
        !bound.contains { $0.shortcut.input == entry.shortcut.input && ($0.when == entry.when || $0.when == .identifier("false")) }
      } ?? list.first
    }
    return find(defaults.filter { $0.when == rule.when }) ?? find(defaults)
  }

  /// `keybindingConflictLabels`, for the row `id` with this key and condition.
  public static func conflicts(_ rows: [KeybindingRow], id: String, key: String, when: String) -> [String] {
    guard !key.trimmingCharacters(in: .whitespaces).isEmpty, when != "false", let shortcut = KeyShortcut(parsing: key) else { return [] }
    let conflictKey = shortcut.conflictKey
    let always = { (when: String) in when.isEmpty || when == "true" }
    var labels = Set<String>()
    for row in rows where row.id != id && row.when != "false" && row.rule?.shortcut.conflictKey == conflictKey {
      if always(when) || always(row.when) || when == row.when { labels.insert(row.label) }
    }
    return labels.sorted()
  }

  // MARK: Groups

  private static let groups: [(id: String, title: String, prefixes: [String])] = [
    ("navigation", "Navigation", ["navigation", "sidebar", "rightPanel", "commandPalette", "filePicker", "projectSearch", "editor"]),
    ("threads", "Threads", ["thread", "chat", "pullRequest"]),
    ("composer", "Composer", ["composer", "modelPicker"]),
    ("terminal", "Terminal", ["terminal"]),
    ("preview", "Preview & diff", ["preview", "diff"]),
    ("appearance", "Appearance", ["theme", "appearance", "themeEditor"]),
    ("scripts", "Project scripts", ["script"]),
    ("other", "Other", []),
  ]

  public static func grouped(_ rows: [KeybindingRow]) -> [KeybindingGroup] {
    let byGroup = Dictionary(grouping: rows) { row in
      let prefix = String(row.command.prefix { $0 != "." })
      return groups.first { $0.prefixes.contains(prefix) }?.id ?? "other"
    }
    return groups.compactMap { group in byGroup[group.id].map { KeybindingGroup(id: group.id, title: group.title, rows: $0) } }
  }

  // MARK: Search

  private static let aliases = [
    "cmd": "meta", "command": "meta", "⌘": "meta", "control": "ctrl", "⌃": "ctrl", "option": "alt", "⌥": "alt",
    "⇧": "shift", "escape": "esc",
  ]

  /// `filterKeybindingRows`.
  public static func filter(_ rows: [KeybindingRow], _ query: String) -> [KeybindingRow] {
    let query = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
    if query.isEmpty { return rows }
    if query == "+" { return rows.filter { !$0.isUnassigned && $0.rule?.shortcut.key == "+" } }
    let matches = { (text: String) in fold(text).contains(query) }
    var spaced = ""
    for character in query { spaced += "⌘⌃⌥⇧".contains(character) ? " \(character) " : String(character) }
    var tokens = spaced.split { $0 == "+" || $0.isWhitespace }.map { aliases[String($0)] ?? String($0) }
    // A leading +, a doubled separator (cmd++), or a trailing + in ⌘+ denotes the key itself.
    if query.range(of: #"^\+|\+\s*\+|[⌘⌃⌥⇧]\s*\+$"#, options: .regularExpression) != nil { tokens.append("+") }
    let (unassigned, always) = (matches("Unassigned"), matches("Always"))
    return rows.filter { row in
      if matches(row.command) || matches(row.label) || matches(row.source.rawValue) { return true }
      // An unassigned row hides its old shortcut and condition, so neither may match.
      if row.isUnassigned { return unassigned }
      if matches(row.key) || matches(row.when) || (row.when.isEmpty && always) { return true }
      guard let shortcut = row.rule?.shortcut else { return false }
      if matches(shortcut.label) { return true }
      let parts = Set((shortcut.input.replacingOccurrences(of: "+", with: "\0").split(separator: "\0").map(String.init) + shortcut.keyParts + [shortcut.key])
        .map { aliases[fold($0)] ?? fold($0) })
      return !tokens.isEmpty && tokens.allSatisfy(parts.contains)
    }
  }

  public static func matches(command: String, _ query: String) -> Bool {
    fold("\(command) \(label(command))").contains(fold(query.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  private static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

  // MARK: Commands

  /// `STATIC_KEYBINDING_COMMANDS` with their labels, as the settings search lists them.
  private static let staticLabels: [String: String] = {
    let prefix = "keybinding-"
    let items = SettingsCatalog.searchItems.filter { $0.page == "keybindings" && $0.id.hasPrefix(prefix) }
    return Dictionary(items.map { (String($0.id.dropFirst(prefix.count)), $0.title) }) { first, _ in first }
  }()

  public static var commands: [String] { Array(staticLabels.keys) }

  public static func options(_ rules: [KeybindingRule]) -> [String] {
    Set(commands + rules.map(\.command)).sorted { compare($0, $1, by: label) == .orderedAscending }
  }

  /// `commandLabel`: "sidebar.toggle" reads "Sidebar: Toggle".
  public static func label(_ command: String) -> String {
    if let label = staticLabels[command] { return label }
    if command.hasPrefix("script."), command.hasSuffix(".run") {
      return "Run Script: " + titleCase(String(command.dropFirst("script.".count).dropLast(".run".count)))
    }
    return command.split(separator: ".", omittingEmptySubsequences: false).map { titleCase(String($0)) }.joined(separator: ": ")
  }

  private static func titleCase(_ segment: String) -> String {
    segment.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
      .split { $0 == "-" || $0 == "_" || $0.isWhitespace }
      .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  private static let usage = [
    "usage.open", "usage.cost", "usage.tokens", "usage.limits", "usage.period.day", "usage.period.week", "usage.period.month",
    "usage.period.quarter",
  ]

  /// `compareCommands`: the usage commands stay together, in their own order.
  private static func compare(_ left: String, _ right: String, by key: (String) -> String) -> ComparisonResult {
    let (a, b) = (usage.firstIndex(of: left), usage.firstIndex(of: right))
    if let a, let b { return a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending }
    return key(a == nil ? left : usage[1]).localizedStandardCompare(key(b == nil ? right : usage[1]))
  }

  // MARK: Conditions

  private static let coreVariables = [
    "terminalFocus", "terminalOpen", "previewOpen", "composerEmpty", "isWeb", "isDesktop", "true", "false",
  ]

  /// `buildWhenVariableOptions`.
  public static let variables: [String] = {
    let used = Set(Keybindings.defaults.flatMap { $0.when?.identifiers ?? [] }).subtracting(coreVariables)
    return coreVariables + used.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }()

  public static func unknownVariables(_ node: WhenNode?) -> [String] {
    Set(node?.identifiers ?? []).subtracting(variables).sorted()
  }
}

extension KeyShortcut {
  /// `shortcutToKeybindingInput`: the stored form, "mod+shift+k".
  public var input: String {
    var parts: [String] = []
    if mod { parts.append("mod") }
    if meta { parts.append("meta") }
    if ctrl { parts.append("ctrl") }
    if alt { parts.append("alt") }
    if shift { parts.append("shift") }
    parts.append(key == " " ? "space" : key == "escape" ? "esc" : key)
    return parts.joined(separator: "+")
  }

  /// `formatShortcutKeyParts` on macOS.
  public var keyParts: [String] {
    [ctrl ? "⌃" : nil, alt ? "⌥" : nil, shift ? "⇧" : nil, needsMeta ? "⌘" : nil, Self.keyLabel(key)].compactMap { $0 }
  }
}

extension WhenNode {
  /// A condition with no variable picked yet; parsing never yields an empty name.
  public static let unset = WhenNode.identifier("")

  /// `whenAstToExpression`: the server compares this text with its own when it replaces a rule.
  public var expression: String {
    switch self {
    case .identifier(let name): name
    case .not(let node): "!\(node.wrapped)"
    case .and(let left, let right): "\(left.wrapped) && \(right.wrapped)"
    case .or(let left, let right): "\(left.wrapped) || \(right.wrapped)"
    }
  }

  private var wrapped: String {
    switch self {
    case .identifier, .not: expression
    case .and, .or: "(\(expression))"
    }
  }

  public var identifiers: [String] {
    switch self {
    case .identifier(let name): [name]
    case .not(let node): node.identifiers
    case .and(let left, let right), .or(let left, let right): left.identifiers + right.identifiers
    }
  }

  /// `omitUnsetWhenConditions`.
  public var withoutUnset: WhenNode? {
    switch self {
    case .identifier(let name): return name.isEmpty ? nil : self
    case .not(let node): return node.withoutUnset.map(WhenNode.not)
    case .and(let left, let right):
      guard let left = left.withoutUnset, let right = right.withoutUnset else { return left.withoutUnset ?? right.withoutUnset }
      return .and(left, right)
    case .or(let left, let right):
      guard let left = left.withoutUnset, let right = right.withoutUnset else { return left.withoutUnset ?? right.withoutUnset }
      return .or(left, right)
    }
  }
}

extension KeyStroke {
  private static let unshifted: [String: String] = [
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0", "~": "`", "_": "-",
    "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
  ]
  private static let namedKeys: Set<String> = [
    "arrowup", "arrowdown", "arrowleft", "arrowright", "enter", "tab", "backspace", "delete", "home", "end", "insert", "pageup",
    "pagedown",
  ]

  /// `keybindingFromKeyboardEvent` with `layoutCharacter`: the press as a stored shortcut, nil for one that cannot be.
  public var recorded: String? {
    let key = recordedKey
    let token: String
    switch key {
    case " ": token = "space"
    case "escape": token = "esc"
    default:
      guard key.utf16.count == 1 || Self.namedKeys.contains(key) || key.range(of: #"^f\d{1,2}$"#, options: .regularExpression) != nil else {
        return nil
      }
      token = key
    }
    let parts = [meta ? "mod" : nil, ctrl ? "ctrl" : nil, alt ? "alt" : nil, shift ? "shift" : nil, token]
    return parts.compactMap { $0 }.joined(separator: "+")
  }

  /// `recordedLayoutShortcutKey`.
  private var recordedKey: String {
    let letter = code.count == 4 && code.hasPrefix("Key") ? code.suffix(1).lowercased() : nil
    let layout = punctuationKey ?? layoutKey
    let physical = Self.physicalKey(code) ?? (alt && layout.utf8.count > 1 ? letter : nil) ?? layout
    if layout == "dead", alt || meta || ctrl { return letter ?? physical }
    guard layout.utf16.count == 1, let character = layout.unicodeScalars.first else { return physical }
    // A non-Latin letter stops matching once the user switches to a Latin layout.
    if character.properties.isAlphabetic, character.value > 0x24F { return letter ?? physical }
    if alt { return physical }
    // Only US shifted glyphs at their US position: other layouts type them elsewhere, or without Shift.
    return shift && Self.unshifted[layout] == physical ? physical : layout
  }
}
