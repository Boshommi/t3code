import Foundation

/// providerModels.ts: a provider's models as its page lists them.
public struct ProviderModelList: Sendable {
  public enum Group: Sendable { case favorite, visible, hidden }

  public struct Model: Sendable, Equatable, Identifiable {
    public let slug: String
    public let name: String
    public let isCustom: Bool
    public let capabilities: JSON
    public var id: String { slug }

    var descriptors: [JSON] { capabilities["optionDescriptors"]?.array ?? [] }

    /// `REASONING_EFFORT_OPTION_IDS`.
    private static let reasoningIds: Set = [
      "reasoningEffort", "effort", "reasoning", "variant", "reasoning_effort", "thinking_level", "thought_level", "thinking",
    ]

    var reasons: Bool {
      descriptors.contains {
        ($0["type"]?.string == "select" && $0["role"]?.string == "reasoning")
          || Self.reasoningIds.contains($0["id"]?.string ?? "")
      }
    }

    /// Whether the ID only repeats the name: "Claude Opus 5.6" and "claude-opus-5-6".
    public var slugRepeatsName: Bool {
      let fold = { (text: String) in text.lowercased().replacing(/[\s._-]+/, with: "-") }
      return fold(name) == fold(slug)
    }

    /// `describeModelCapabilities`.
    public func labels(flagMissingReasoning: Bool) -> [String] {
      var labels: [String] = []
      let fast = descriptors.contains { descriptor in
        descriptor["id"]?.string == "fastMode"
          || (descriptor["id"]?.string == "serviceTier" && descriptor["type"]?.string == "select"
            && (descriptor["options"]?.array ?? []).contains { $0["id"]?.string == "fast" || $0["label"]?.string == "Fast" })
      }
      if fast { labels.append("Fast mode") }
      if flagMissingReasoning, !isCustom, capabilities.object != nil, slug != "default", slug != "auto", !reasons {
        labels.append("No reasoning")
      }
      return labels
    }
  }

  public struct Row: Sendable, Identifiable {
    public let model: Model
    public let group: Group
    /// Left out of the model picker. A custom model always shows there.
    public let hidden: Bool
    public var id: String { model.slug }
  }

  public let models: [Model]
  public let rows: [Row]
  /// The rows the filter leaves.
  public let shown: [Row]
  public let filterable: Bool
  public let filtering: Bool
  public let flagMissingReasoning: Bool

  /// The provider's reported models and the saved custom ones, which it may not report yet.
  public static func models(reported: [JSON], custom: [JSON]) -> [Model] {
    let server = reported.filter { $0["isCustom"]?.bool != true }
      .map { Model(slug: $0["slug"]?.string ?? "", name: $0["name"]?.string ?? $0["slug"]?.string ?? "", isCustom: false, capabilities: $0["capabilities"] ?? .null) }
    let known = Set(server.map(\.slug))
    return server + custom.compactMap { entry in
      guard let slug = entry.string ?? entry["slug"]?.string, !known.contains(slug) else { return nil }
      let live = reported.first { $0["isCustom"]?.bool == true && $0["slug"]?.string == slug }?["capabilities"]
      let own = entry["capabilities"].flatMap { $0.isNull ? nil : $0 }
      return Model(slug: slug, name: entry["name"]?.string ?? slug, isCustom: true, capabilities: own ?? live ?? .null)
    }
  }

  /// `held` keeps a model toggled on its own in its group: true for hidden.
  public init(models: [Model], hidden: [String], favorites: [String], order: [String], held: [String: Bool] = [:], filter: String = "") {
    let (hiddenSet, favoriteSet, reported) = (Set(hidden), Set(favorites), Set(models.map(\.slug)))
    // A favorite the provider no longer reports still needs a row, or its star could never be cleared.
    let unreported = favorites.filter { !reported.contains($0) }.map { Model(slug: $0, name: $0, isCustom: false, capabilities: .null) }
    let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    let sorted = (models + unreported).enumerated().sorted {
      (rank[$0.element.slug] ?? .max, $0.offset) < (rank[$1.element.slug] ?? .max, $1.offset)
    }
    let placed = sorted.map(\.element).map { model in
      Row(
        model: model,
        group: favoriteSet.contains(model.slug) ? .favorite
          : !model.isCustom && (held[model.slug] ?? hiddenSet.contains(model.slug)) ? .hidden : .visible,
        hidden: !model.isCustom && hiddenSet.contains(model.slug))
    }
    self.models = models
    rows = [.favorite, .visible, .hidden].flatMap { group in placed.filter { $0.group == group } }
    filterable = models.count > 8
    let fold = { (text: String) in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    let needle = fold(filter.trimmingCharacters(in: .whitespacesAndNewlines))
    let filtering = filterable && !needle.isEmpty
    self.filtering = filtering
    shown = filtering ? rows.filter { fold($0.model.name).contains(needle) || fold($0.model.slug).contains(needle) } : rows
    flagMissingReasoning = models.contains(where: \.reasons)
  }

  public var favoriteCount: Int { rows.count { $0.group == .favorite } }
  public var hiddenCount: Int { rows.count(where: \.hidden) }
  public var builtInCount: Int { models.count { !$0.isCustom } }

  /// The first rows of a long list, plus every favorite, custom model and `kept` one further down.
  public func folded(kept: Set<String>) -> [Row] {
    shown.count <= 25 ? shown
      : shown.enumerated().filter { $0 < 20 || $1.group == .favorite || $1.model.isCustom || kept.contains($1.model.slug) }.map(\.element)
  }

  /// What one press hides or shows: only the models the filter leaves, and only those it changes.
  public var bulk: (hidden: Bool, slugs: [String]) {
    let reported = Set(models.filter { !$0.isCustom }.map(\.slug))
    let targets = shown.filter { reported.contains($0.model.slug) }
    let visible = targets.filter { !$0.hidden }
    return (!visible.isEmpty, (visible.isEmpty ? targets : visible).map(\.model.slug))
  }

  /// The order to save with a model moved one place within its group, or nil when it can't move.
  public func moving(_ slug: String, by step: Int) -> [String]? {
    guard let from = rows.firstIndex(where: { $0.model.slug == slug }) else { return nil }
    let target = from + step
    guard rows.indices.contains(target), rows[target].group == rows[from].group else { return nil }
    var order = rows.map(\.model.slug)
    order.swapAt(from, target)
    return order
  }

  /// "40 models · 3 favorites · 28 hidden"
  public var counts: String {
    let plural = { (count: Int, one: String) in "\(count) \(one)\(count == 1 ? "" : "s")" }
    return ([plural(models.count, "model")] + (favoriteCount > 0 ? [plural(favoriteCount, "favorite")] : [])
      + (hiddenCount > 0 ? ["\(hiddenCount) hidden"] : [])).joined(separator: " · ")
  }
}
