import SwiftUI
import T3Core

extension Color {
  /// A host label's color: six hex digits, with or without `#`.
  init?(label: String?) {
    guard let text = label?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), text.count == 6,
      let value = UInt32(text, radix: 16)
    else { return nil }
    self.init(hex: value)
  }
}

/// `PullRequestLabelChip`: a `Badge` tinted with the label's color.
struct PullRequestLabelChip: View {
  let label: JSON
  var size = WebBadge.Size.default
  /// Labels left out after this one, as "+2" inside it.
  var more = 0
  var maxWidth: CGFloat = 160

  var body: some View {
    let name = label["name"]?.string ?? ""
    WebBadge(
      name, variant: Color(label: label["color"]?.string).map { .label($0) } ?? .secondary, size: size, maxWidth: maxWidth, trailing: more > 0 ? "+\(more)" : nil
    )
    .webTooltip(label["description"]?.string)
  }
}

/// PullRequestLabelPicker.tsx and PullRequestReviewerPicker.tsx: a searched list whose picks are held until
/// it closes and then sent as one change.
struct PullRequestCandidatePicker: View {
  enum Kind { case labels, reviewers }

  let model: PullRequestModel
  let kind: Kind
  @State private var open = false
  @State private var query = ""
  @State private var loaded: JSON?
  @State private var searched: JSON?
  @State private var searching = false
  @State private var error: String?
  /// Picks that differ from what the host holds.
  @State private var changes: [String: (candidate: JSON, on: Bool)] = [:]

  private var title: String { kind == .labels ? "Change labels" : "Request a review" }
  private var icon: Lucide { kind == .labels ? .tag : .userPlus }
  private var allowed: Bool { kind == .labels ? model.canChangeLabels : model.canRequestReviewers }
  private var held: String { kind == .labels ? "isApplied" : "isRequested" }
  private var needle: String { query.trimmingCharacters(in: .whitespaces) }

  var body: some View {
    if allowed {
      WebCombobox(
        search: kind == .labels ? "Search labels" : "Search people with access", empty: empty, query: $query,
        busy: loaded == nil && error == nil || searching, width: 288, isOpen: $open
      ) {
        for candidate in candidates { row(candidate) }
        if let note { WebMenuLabel(note) }
      } label: {
        Icon(icon, size: 14)
      }
      .buttonStyle(.web(.ghost, size: .iconXs))
      .accessibilityLabel(title)
      .onChange(of: open) { if open { reopen() } else { send() } }
      .task(id: open) { if open { await load() } }
      .task(id: query) { if open { await search() } }
    } else {
      WebButton(icon: icon, label: title, variant: .ghost, size: .iconXs, iconSize: 14) {}
        .webTooltip(
          kind == .labels
            ? "Changing labels needs triage access on this repository" : "Asking someone to review needs write access on this repository",
          side: .bottom)
    }
  }

  private var empty: String {
    if let error { return (kind == .labels ? "The labels could not be read. " : "The people with access could not be read. ") + error }
    return switch (kind, needle.isEmpty) {
    case (.labels, true): "This repository has no labels."
    case (.labels, false): "No label matches that."
    case (.reviewers, true): "Nobody else has access to this repository."
    case (.reviewers, false): "Nobody with access matches that."
    }
  }

  private var note: String? {
    if kind == .labels {
      return loaded?["truncated"]?.bool == true ? "This repository has more labels than are listed here. Apply the rest on the host." : nil
    }
    if searched?["truncated"]?.bool == true { return "More people match than the host returned. Keep typing to narrow it down." }
    guard loaded?["truncated"]?.bool == true, searched == nil else { return nil }
    return "This repository has more people with access than are listed here. "
      + (searches ? "Search to find them." : "Ask for the rest on the host.")
  }

  private var searches: Bool { model.detail?["capabilities"]?["reviewers"]?["searchCandidates"]?.bool == true }

  private var candidates: [JSON] {
    let all = loaded?["candidates"]?.array ?? []
    let known = Set(all.map(key))
    let matches = all.filter { candidate in
      needle.isEmpty
        || ["name", "login", "description"].contains { candidate[$0]?.string?.localizedCaseInsensitiveContains(needle) == true }
    }
    return matches + (searched?["candidates"]?.array ?? []).filter { !known.contains(key($0)) }
  }

  private func key(_ candidate: JSON) -> String {
    kind == .labels ? candidate["name"]?.string ?? "" : "\(candidate["kind"]?.string ?? "user"):\(candidate["id"]?.string ?? "")"
  }

  private func row(_ candidate: JSON) -> [WebMenuEntry] {
    let host = candidate[held]?.bool ?? false
    let on = changes[key(candidate)]?.on ?? host
    let image =
      kind == .labels
      ? AnyView(
        Circle().fill(Color(label: candidate["color"]?.string) ?? Theme.mutedForeground).frame(width: Zoom.px(8), height: Zoom.px(8)))
      : AnyView(PullRequestAvatar(actor: candidate))
    return [
      WebMenuEntry(
        title: (kind == .labels ? candidate["name"]?.string : candidate["login"]?.string) ?? "", image: image,
        detail: kind == .labels ? candidate["description"]?.string : candidate["kind"]?.string == "team" ? "team" : nil,
        mark: .trailingCheck(on), staysOpen: true
      ) { changes[key(candidate)] = !on == host ? nil : (candidate, !on) }
    ]
  }

  private func reopen() { (query, changes, searched, error) = ("", [:], nil, nil) }

  private func load() async {
    do {
      loaded = try await model.connection.pullRequests(
        kind == .labels ? "labelCandidates" : "reviewerCandidates", .object(model.ref.payload))
      error = nil
    } catch {
      if !Task.isCancelled, loaded == nil { self.error = PullRequestModel.message(error) }
    }
  }

  /// Past the first page the host searches, where it can.
  private func search() async {
    searched = nil
    guard kind == .reviewers, !needle.isEmpty, loaded?["truncated"]?.bool == true, searches else { return searching = false }
    searching = true
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    let result = try? await model.connection.pullRequests("reviewerCandidates", model.ref.reviewerCandidates(query: needle))
    guard !Task.isCancelled else { return }
    (searched, searching) = (result, false)
  }

  /// Labels go on before others come off, so the row never shows empty between the two writes. Reviewers
  /// come off first, so a host that keeps one reviewer takes the new one.
  private func send() {
    guard !changes.isEmpty else { return }
    let (model, kind, changes) = (model, kind, Array(changes.values))
    self.changes = [:]
    Task {
      for on in kind == .labels ? [true, false] : [false, true] {
        let picked = changes.filter { $0.on == on }.map(\.candidate)
        for start in stride(from: 0, to: picked.count, by: 25) {
          let batch = picked[start..<min(start + 25, picked.count)]
          let names = batch.compactMap { $0[kind == .labels ? "name" : "login"]?.string }
          let list = names.joined(separator: ", ")
          if kind == .labels {
            await model.mutate(
              "setLabels", model.ref.setLabels(names, applied: on), reload: false,
              failure: on ? "Could not put \(list) on" : "Could not take \(list) off",
              hint: "The host refused it. Check that you have triage access on this repository.")
          } else {
            await model.mutate(
              "requestReviewers",
              model.ref.requestReviewers(batch.map { ($0["id"]?.string ?? "", $0["kind"]?.string ?? "user") }, requested: on), reload: false,
              failure: on ? "Could not ask \(list) for a review" : "Could not take back the review request to \(list)",
              hint: "The host refused it. Check that you have write access on this repository, and that they still have access to it.")
          }
        }
      }
      await model.load()
    }
  }
}

/// PullRequestReactions.tsx: emoji counts, and the button that adds one.
struct PullRequestReactionBar: View {
  let model: PullRequestModel
  let comment: JSON
  /// This client's own toggles, shown until the next read brings them.
  @State private var choices: [String: Bool] = [:]
  @State private var picking = false

  private struct Item: Identifiable {
    let id: String
    let emoji: String
    let name: String
    let count: Int
    let mine: Bool
    let tooltip: String
  }

  private var items: [Item] {
    let reactions = comment["reactions"]?.array ?? []
    return PullRequestRules.reactions.compactMap { content, emoji, name in
      let held = reactions.first { $0["content"]?.string == content }
      let mine = held?["viewerHasReacted"]?.bool == true
      let choice = choices[content] ?? mine
      let count = (held?["count"]?.int ?? 0) + (choice == mine ? 0 : choice ? 1 : -1)
      guard count > 0 else { return nil }
      let shown = (held ?? ["content": .string(content), "actors": []])
        .setting("count", .number(Double(count))).setting("viewerHasReacted", .bool(choice))
      return Item(id: content, emoji: emoji, name: name, count: count, mine: choice, tooltip: PullRequestRules.reactionTooltip(shown))
    }
  }

  var body: some View {
    let items = items
    let canReact = model.canReact(comment["kind"]?.string)
    if canReact || !items.isEmpty {
      HStack(spacing: Zoom.px(4)) {
        ForEach(items) { item in
          Button { toggle(item.id, !item.mine) } label: {
            HStack(spacing: Zoom.px(4)) {
              Text(item.emoji)
              Text(item.count.formatted()).monospacedDigit()
            }
          }
          .buttonStyle(PullRequestPill(mine: item.mine, padding: 8, enabled: canReact))
          .allowsHitTesting(canReact)
          .accessibilityLabel("\(item.name), \(item.count)")
          .accessibilityAddTraits(item.mine ? .isSelected : [])
          .webTooltip(item.tooltip, describes: false)
        }
        if canReact {
          Button { picking.toggle() } label: { Icon(.smilePlus, size: 14) }
            .buttonStyle(PullRequestPill(mine: false, padding: 6, enabled: true, plain: true))
            .accessibilityLabel("Add a reaction")
            .webPopover(isPresented: $picking, side: .top, align: .start, padding: .compact) {
              HStack(spacing: Zoom.px(2)) {
                ForEach(PullRequestRules.reactions, id: \.content) { reaction in
                  let mine = items.first { $0.id == reaction.content }?.mine == true
                  Button {
                    picking = false
                    toggle(reaction.content, !mine)
                  } label: {
                    Text(reaction.emoji).font(Theme.Text.base).frame(width: Zoom.px(28), height: Zoom.px(28))
                  }
                  .buttonStyle(PullRequestEmojiStyle(mine: mine))
                  .accessibilityLabel(reaction.name)
                  .accessibilityAddTraits(mine ? .isSelected : [])
                }
              }
            }
        }
      }
      .fixedSize()
      .onChange(of: comment["reactions"]) { choices = [:] }
    }
  }

  private func toggle(_ content: String, _ reacted: Bool) {
    let previous = choices[content]
    choices[content] = reacted
    Task { if await !model.react(content, subject: comment.id, reacted: reacted) { choices[content] = previous } }
  }
}

private struct PullRequestPill: ButtonStyle {
  let mine: Bool
  let padding: CGFloat
  let enabled: Bool
  var plain = false

  func makeBody(configuration: Configuration) -> some View { Look(style: self, label: configuration.label) }

  private struct Look<Label: View>: View {
    let style: PullRequestPill
    let label: Label
    @State private var hovering = false

    var body: some View {
      let lit = hovering && style.enabled
      let shape = Capsule()
      label
        .textStyle(.xs)
        .foregroundStyle(style.mine || (style.plain && lit) ? Theme.foreground : Theme.mutedForeground)
        .padding(.horizontal, Zoom.px(style.padding) + 1)
        .frame(height: Zoom.px(24))
        .background(style.mine ? Theme.primary.opacity(0.1) : style.plain ? .clear : Theme.muted.opacity(0.4), in: shape)
        .overlay {
          shape.strokeBorder(style.mine || lit ? Theme.primary.opacity(0.6) : Theme.border.opacity(0.7), lineWidth: Theme.borderWidth)
        }
        .contentShape(shape)
        .onHover { hovering = $0 }
    }
  }
}

private struct PullRequestEmojiStyle: ButtonStyle {
  let mine: Bool

  func makeBody(configuration: Configuration) -> some View { Look(mine: mine, label: configuration.label) }

  private struct Look<Label: View>: View {
    let mine: Bool
    let label: Label
    @State private var hovering = false

    var body: some View {
      label
        .background(hovering ? Theme.accent : mine ? Theme.primary.opacity(0.1) : .clear, in: rounded(Theme.Radius.md))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
  }
}
