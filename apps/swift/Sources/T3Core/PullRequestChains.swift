import Foundation

/// source-control-core threadPullRequests.ts: a thread's linked pull requests
/// with the current one first, then stacks and singles by latest update.
public enum PullRequestChains {
  /// The same order as `ordered`'s stacks and singles, each stack kept together from its base up.
  public static func groups(_ links: [JSON]) -> [[JSON]] {
    chains(links).enumerated().sorted {
      let (a, b) = ($0.element.map(updatedAt).max() ?? 0, $1.element.map(updatedAt).max() ?? 0)
      return a != b ? a > b : $0.offset < $1.offset
    }.map(\.element)
  }

  public static func ordered(_ links: [JSON]) -> [JSON] {
    let chains = chains(links)
    guard let current = current(links, chains: chains) else { return [] }
    let lines = groups(links).flatMap(\.self)
    return [current] + lines.filter { key($0) != key(current) }
  }

  private static func visible(_ links: [JSON]) -> [JSON] { links.filter { $0["source"]?.string != "stack-dismissed" } }

  private static func snapshot(_ link: JSON) -> JSON? { link["snapshot"].flatMap { $0.isNull ? nil : $0 } }
  private static func open(_ link: JSON) -> Bool { snapshot(link).map { $0["state"]?.string == "open" } ?? true }
  private static func time(_ value: JSON?) -> Double? { value?.string.flatMap(Sidebar.parse) }

  private static func repository(_ link: JSON) -> String {
    "\(link["host"]?.string ?? "")/\(link["repository"]?.string ?? "")".lowercased()
  }

  private static func key(_ link: JSON) -> String { "\(repository(link))#\(link["number"]?.int ?? 0)" }

  private static func updatedAt(_ link: JSON) -> Double {
    time(snapshot(link)?["updatedAt"]) ?? time(link["linkedAt"]) ?? 0
  }

  /// Base first; a layer sits after the one its branch targets.
  private static func chains(_ links: [JSON]) -> [[JSON]] {
    let visible = visible(links)
    var chains: [[JSON]] = []
    var placed: Set<String> = []
    var stacks: [(id: String, members: [JSON])] = []
    for link in visible {
      guard let stack = link["stack"], !stack.isNull else { continue }
      let id = "\(repository(link))#stack:\(stack["id"]?.serialized() ?? "")"
      if let index = stacks.firstIndex(where: { $0.id == id }) { stacks[index].members.append(link) } else { stacks.append((id, [link])) }
    }
    for (_, members) in stacks {
      let numbers = Set(members.compactMap { $0["number"]?.int })
      let layers = members.map { ($0["stack"]?["layers"]?.array ?? []).compactMap { $0["number"]?.int } }
      // Saved snapshots can lag behind newer members of the same stack.
      let best = layers.enumerated().max { a, b in
        let (left, right) = (a.element.filter(numbers.contains).count, b.element.filter(numbers.contains).count)
        return (left, a.element.count, -a.offset) < (right, b.element.count, -b.offset)
      }?.element ?? []
      let order = { (link: JSON) in best.firstIndex(of: link["number"]?.int ?? -1) ?? best.count }
      chains.append(members.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element))
      placed.formUnion(members.map(key))
    }
    let remaining = visible.filter { !placed.contains(key($0)) }
    let heads = Dictionary(grouping: remaining.filter { snapshot($0) != nil }) {
      "\(repository($0)):\(snapshot($0)?["headBranch"]?.string ?? "")"
    }
    func parent(_ link: JSON) -> JSON? {
      guard let own = snapshot(link), let candidates = heads["\(repository(link)):\(own["baseBranch"]?.string ?? "")"]
      else { return nil }
      let pick = candidates.count == 1 ? candidates : candidates.filter(open)
      guard pick.count == 1, key(pick[0]) != key(link) else { return nil }
      // A PR that landed before its base's PR was linked is not a layer on it.
      if !open(link), let landed = time(own["mergedAt"]) ?? time(own["closedAt"]), let linked = time(pick[0]["linkedAt"]), landed < linked {
        return nil
      }
      return pick[0]
    }
    let children = Dictionary(grouping: remaining.filter { parent($0) != nil }) { key(parent($0)!) }
    func collect(_ link: JSON, into layers: inout [JSON]) {
      guard placed.insert(key(link)).inserted else { return }
      layers.append(link)
      for child in children[key(link)] ?? [] { collect(child, into: &layers) }
    }
    for base in remaining.filter({ parent($0) == nil }) + remaining {
      var layers: [JSON] = []
      collect(base, into: &layers)
      if !layers.isEmpty { chains.append(layers) }
    }
    return chains
  }

  /// `resolveThreadCurrentPullRequestLink`. A chain's top is its last layer.
  private static func current(_ links: [JSON], chains: [[JSON]]) -> JSON? {
    let visible = visible(links)
    let openLinks = visible.filter(open)
    if openLinks.count == 1 { return openLinks[0] }
    if openLinks.count > 1 {
      let linkedAt = { (link: JSON) in time(link["linkedAt"]) ?? 0 }
      let candidates = chains.map { $0.filter(open) }.filter { !$0.isEmpty }
      return candidates.enumerated().max {
        let (a, b) = ($0.element.map(linkedAt).max() ?? 0, $1.element.map(linkedAt).max() ?? 0)
        return a != b ? a < b : $0.offset > $1.offset
      }?.element.last
    }
    if chains.count == 1 { return chains[0].last }
    return visible.enumerated().max {
      let (a, b) = (updatedAt($0.element), updatedAt($1.element))
      return a != b ? a < b : $0.offset > $1.offset
    }?.element
  }
}
