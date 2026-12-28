import Foundation

/// Port of packages/client-runtime/src/threadRowLayout.ts `resolveSidebarRowLayout`:
/// what each line of a thread row shows.
public struct SidebarRowLayout: Equatable, Sendable {
  public enum Item: String, CaseIterable, Sendable {
    case title, projectIcon, projectName, environment, branch, terminals, pullRequest, issues, agents, subagents, time, spacer
  }

  public struct Token: Equatable, Sendable, Identifiable {
    /// Unique in the layout, so several spacers can be told apart.
    public let id: String
    public let item: Item
    /// "wide", "compact", "truncate" or "wrap", for the items that have forms.
    public let form: String?

    public init(id: String, item: Item, form: String?) {
      self.id = id
      self.item = item
      self.form = form
    }
  }

  public var top: [Token] = []
  public var middle: [Token] = []
  public var bottom: [Token] = []
  public var hidden: [Token] = []
  /// Every row keeps both lower lines, so all have one height.
  public var keepsLines = false

  static let forms: [Item: [String]] = [
    .environment: ["wide", "compact"], .branch: ["wide", "compact"], .title: ["truncate", "wrap"],
  ]
  static let lines = ["top", "middle", "bottom", "hidden"]
  static let defaults: [String: [String]] = [
    "top": ["projectIcon", "projectName", "spacer", "time"],
    "middle": ["title"],
    "bottom": ["environment:wide", "spacer", "terminals", "subagents", "pullRequest", "issues", "agents"],
    "hidden": ["branch:wide"],
  ]

  /// The layout of a client that stored none.
  public static let standard = SidebarRowLayout(stored: .object(defaults.mapValues { .array($0.map(JSON.string)) }))!

  /// Nil for an empty layout, which stands for `standard`.
  public init?(stored: JSON?) {
    let read = { (line: String) in stored?[line]?.array?.compactMap(\.string) ?? [] }
    guard Self.lines.contains(where: { !read($0).isEmpty }) else { return nil }
    var placed = Set<Item>()
    var spacers = 0
    var tokens: [String: [Token]] = [:]
    func place(_ line: String, _ value: String) {
      let parts = value.split(separator: ":").map(String.init)
      guard let item = parts.first.flatMap(Item.init) else { return }
      if item == .spacer {
        guard line != "hidden" else { return }
        tokens[line, default: []].append(Token(id: "spacer-\(spacers)", item: item, form: nil))
        spacers += 1
        return
      }
      guard placed.insert(item).inserted else { return }
      let forms = Self.forms[item]
      let form = forms.map { forms in parts.dropFirst().first.flatMap { forms.contains($0) ? $0 : nil } ?? forms[0] }
      tokens[item == .title && line == "hidden" ? "middle" : line, default: []]
        .append(Token(id: item.rawValue, item: item, form: form))
    }
    for line in Self.lines { for value in read(line) { place(line, value) } }
    // Items the layout never mentions, such as ones added later, take their default line.
    for line in Self.lines { for value in Self.defaults[line]! where value != "spacer" { place(line, value) } }
    top = tokens["top"] ?? []
    middle = tokens["middle"] ?? []
    bottom = tokens["bottom"] ?? []
    hidden = tokens["hidden"] ?? []
    keepsLines = read("keep").contains { $0 == "middle" || $0 == "bottom" }
  }
}
