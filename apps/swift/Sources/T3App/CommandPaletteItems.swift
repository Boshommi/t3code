import SwiftUI
import T3Core

/// One palette row (CommandPalette.logic.ts `CommandPaletteItem`).
struct PaletteItem: Identifiable {
  enum Action {
    case run(() -> Void)
    /// Opens a nested page (`kind: "submenu"`).
    case page(PalettePage)
    /// Puts text in the search field.
    case search(String)
  }

  enum Icon {
    case symbol(Lucide)
    case project(String)
    /// A theme's light and dark canvas and accent colors.
    case theme(ThemePalette)
  }

  enum Subtitle {
    case text(String)
    /// `Local · /path`, or a server icon with the host for remote environments.
    case location(remote: Bool, label: String, path: String)
    /// ThreadCommandSubtitle.tsx.
    case thread(project: String?, environment: String, branch: String?, worktree: Bool, current: Bool)
  }

  struct ContentMatch {
    let fromUser: Bool
    let snippet: String
    let query: String
    /// contracts `OrchestrationThreadSearchMatch.quality`; nil from older servers.
    var quality: Double?
  }

  let id: String
  let title: String
  /// Bold text after the title, as in "New thread in **t3code**".
  var emphasis: String?
  var subtitle: Subtitle?
  var icon: Icon
  /// The first term ranks highest; later terms rank lower.
  var searchTerms: [String]
  /// A keybinding command whose label shows on the right and which runs this item while the palette is open.
  var shortcut: String?
  var trailing: String?
  var timestamp: String?
  var recency: Double?
  var status: (icon: Lucide, color: Color, label: String)?
  var pullRequest: PullRequestBadge?
  var contentMatch: ContentMatch?
  var disabled = false
  let action: Action

  /// Normalized once, so filtering a keystroke is only substring checks.
  fileprivate(set) var normalizedTerms: [String] = []
  fileprivate(set) var haystack = ""

  init(
    id: String, title: String, emphasis: String? = nil, subtitle: Subtitle? = nil, icon: Icon, searchTerms: [String],
    shortcut: String? = nil, trailing: String? = nil, disabled: Bool = false, action: Action
  ) {
    self.id = id
    self.title = title
    self.emphasis = emphasis
    self.subtitle = subtitle
    self.icon = icon
    self.searchTerms = searchTerms
    self.shortcut = shortcut
    self.trailing = trailing
    self.disabled = disabled
    self.action = action
    reindex()
  }

  /// `item` listed at the root under its submenu's name.
  init(_ item: PaletteItem, nestedAs title: String) {
    self.init(
      id: "nested:\(item.id)", title: title, subtitle: item.subtitle, icon: item.icon, searchTerms: [title], shortcut: item.shortcut,
      trailing: item.trailing, disabled: item.disabled, action: item.action)
  }

  mutating func reindex() {
    normalizedTerms = searchTerms.filter { !$0.isEmpty }.map(PaletteSearch.normalize)
    haystack = PaletteSearch.normalize(searchTerms.joined(separator: " "))
  }

  var isPage: Bool { if case .page = action { true } else { false } }
}

struct PaletteGroup: Identifiable {
  let id: String
  let label: String
  var items: [PaletteItem]
}

/// A nested view pushed by a submenu item (`CommandPaletteView`).
struct PalettePage {
  let id: String
  let icon: Lucide
  let groups: [PaletteGroup]
  var placeholder = "Search..."
  var verb = "Select"
  /// At the footer's end.
  var note: String?
  /// Set for a picker of its own, with no way back to the whole palette: what it says without a match.
  var empty: String?
  var standsAlone: Bool { empty != nil }
}

/// CommandPalette.logic.ts `filterCommandPaletteGroups` and its ranking.
enum PaletteSearch {
  /// utils.ts `normalizeSearchText`: NFKD, marks removed, lowercased, whitespace collapsed.
  static func normalize(_ value: String) -> String {
    let scalars = value.decomposedStringWithCompatibilityMapping.unicodeScalars.filter {
      switch $0.properties.generalCategory {
      case .nonspacingMark, .spacingMark, .enclosingMark: false
      default: true
      }
    }
    return String(String.UnicodeScalarView(scalars)).lowercased()
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  static let threadLimit = 20
  static let messageLimit = 10
  static let nestedLimit = 3

  /// CommandPalette.logic.ts `buildNestedSearchItems`: every option inside a submenu as one
  /// row, such as "Change theme: Dracula".
  static func nested(_ items: [PaletteItem], query: String) -> [PaletteItem] {
    let names = Set(items.map(\.title))
    let needle = normalize(query)
    return items.flatMap { parent -> [PaletteItem] in
      guard case .page(let page) = parent.action else { return [] }
      let dotted = parent.title.hasSuffix("...")
      let stem = dotted ? String(parent.title.dropLast(3)) : parent.title
      // A query that only names the submenu wants the submenu row itself.
      if normalize(stem).hasPrefix(needle) { return [] }
      return page.groups.flatMap(\.items).compactMap { child in
        let title = dotted ? "\(stem) \(child.title)" : "\(stem): \(child.title)"
        if child.isPage || names.contains(title) { return nil }
        return PaletteItem(child, nestedAs: title)
      }
    }
  }

  static func filter(
    _ groups: [PaletteGroup], query: String, inPage: Bool, projects: [PaletteItem], threads: [PaletteItem],
    nested: [PaletteItem] = [], messages: [PaletteItem] = []
  ) -> [PaletteGroup] {
    let actionsOnly = query.hasPrefix(">")
    let parsed = SearchQuery(normalize(actionsOnly ? String(query.dropFirst()) : query))
    let needle = parsed.terms.joined(separator: " ")
    if needle.isEmpty {
      return actionsOnly ? groups.filter { $0.id == "actions" } : groups
    }
    var searchable = groups
    if actionsOnly {
      searchable = searchable.filter { $0.id == "actions" }
    } else if !inPage {
      searchable = searchable.filter { $0.id != "recent-threads" && $0.id != "recent-searches" }
      if !nested.isEmpty { searchable.append(PaletteGroup(id: "nested-search", label: "Suggestions", items: nested)) }
      if !threads.isEmpty { searchable.append(PaletteGroup(id: "threads-search", label: "Threads", items: threads)) }
      if !projects.isEmpty { searchable.append(PaletteGroup(id: "projects-search", label: "Projects", items: projects)) }
    }
    let messages = actionsOnly || inPage ? [] : messages
    // utils `isMessagePhraseMatch`: the message holds the words together, as typed.
    let phrases = messages.filter { ($0.contentMatch?.quality ?? 0) >= 1.25 }
    var exact: [PaletteGroup] = []
    var rest: [PaletteGroup] = []
    for group in searchable {
      let ranked = group.items.enumerated().compactMap { index, item -> (item: PaletteItem, index: Int, rank: Int)? in
        guard parsed.words.allSatisfy(item.haystack.contains),
          parsed.phrases.allSatisfy({ phrase in item.normalizedTerms.contains { $0.contains(phrase) } })
        else { return nil }
        return (item, index, rank(item, needle: needle, tokens: parsed.terms))
      }
      .sorted { left, right in
        if left.rank != right.rank { return left.rank > right.rank }
        let (a, b) = (left.item.recency ?? 0, right.item.recency ?? 0)
        if a != b { return a > b }
        return left.index < right.index
      }
      let limit = group.id == "threads-search" ? threadLimit : group.id == "nested-search" ? nestedLimit : ranked.count
      let items = ranked.prefix(limit).map(\.item)
      // Names that hold the whole query stay above messages that do.
      let whole = phrases.isEmpty ? [] : items.filter { $0.normalizedTerms.contains { $0.contains(needle) } }
      let wholeIds = Set(whole.map(\.id))
      let others = items.filter { !wholeIds.contains($0.id) }
      if !whole.isEmpty { exact.append(PaletteGroup(id: "\(group.id)-exact", label: group.label, items: whole)) }
      if !others.isEmpty { rest.append(PaletteGroup(id: group.id, label: group.label, items: others)) }
    }
    let phraseIds = Set(phrases.map(\.id))
    let named = Set(exact.flatMap(\.items).map(\.id))
    let shownPhrases = phrases.filter { !named.contains($0.id) }
    rest = rest.compactMap { group in
      let items = group.items.filter { !phraseIds.contains($0.id) }
      return items.isEmpty ? nil : PaletteGroup(id: group.id, label: group.label, items: items)
    }
    let listed = named.union(rest.flatMap(\.items).map(\.id))
    let others = messages.filter { !listed.contains($0.id) && !phraseIds.contains($0.id) }
    return exact
      + (shownPhrases.isEmpty ? [] : [PaletteGroup(id: "message-phrases", label: "In messages", items: Array(shownPhrases.prefix(messageLimit)))])
      + rest
      + (others.isEmpty ? [] : [PaletteGroup(id: "messages", label: "In messages", items: Array(others.prefix(messageLimit)))])
  }

  private static func rank(_ item: PaletteItem, needle: String, tokens: [String]) -> Int {
    for (index, field) in item.normalizedTerms.enumerated() {
      guard let fieldRank = rank(field: field, needle: needle, tokens: tokens) else { continue }
      if index == 0 && item.recency != nil { return 1_000 + (fieldRank == 3 ? 1 : 0) }
      return 1_000 - index * 100 + fieldRank
    }
    return 0
  }

  private static func rank(field: String, needle: String, tokens: [String]) -> Int? {
    guard !field.isEmpty, tokens.allSatisfy(field.contains) else { return nil }
    if field == needle { return 3 }
    if field.hasPrefix(needle) { return 2 }
    if field.contains(needle) { return 1 }
    return 0
  }

  /// timestampFormat.ts `formatRelativeTimeLabel`.
  static func relativeTime(_ ms: Double?, now: Date) -> String? {
    guard let ms else { return nil }
    let minutes = Int(max(0, now.timeIntervalSince1970 * 1000 - ms) / 60_000)
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes)m ago" }
    if minutes < 24 * 60 { return "\(minutes / 60)h ago" }
    return "\(minutes / (24 * 60))d ago"
  }
}
