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

struct PullRequestLabelChip: View {
  let label: JSON

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Circle().fill(Color(label: label["color"]?.string) ?? Theme.mutedForeground).frame(width: Zoom.px(7), height: Zoom.px(7))
      Text(label["name"]?.string ?? "").lineLimit(1)
    }
    .font(.ui(.caption))
    .padding(.horizontal, Zoom.px(6)).padding(.vertical, 2)
    .overlay { Capsule().stroke(Theme.border) }
    .help(label["description"]?.string ?? "")
  }
}

/// Search over what the host offers, with each pick held until the popover
/// closes and then sent as one change (PullRequestCandidatePicker.tsx).
struct PullRequestCandidatePicker: View {
  enum Kind { case labels, reviewers }

  let model: PullRequestModel
  let kind: Kind
  @State private var open = false

  var body: some View {
    Button { open = true } label: { Image(systemName: "plus") }
      .buttonStyle(.borderless)
      .help(kind == .labels ? "Change labels" : "Request reviewers")
      .accessibilityLabel(kind == .labels ? "Change labels" : "Request reviewers")
      .popover(isPresented: $open, arrowEdge: .bottom) { PullRequestCandidateList(model: model, kind: kind) }
  }
}

private struct PullRequestCandidateList: View {
  let model: PullRequestModel
  let kind: PullRequestCandidatePicker.Kind
  @State private var query = ""
  @State private var loaded: JSON?
  @State private var searched: [JSON] = []
  @State private var error: String?
  /// Picks that differ from what the host holds.
  @State private var changes: [String: (candidate: JSON, on: Bool)] = [:]

  private func key(_ candidate: JSON) -> String {
    kind == .labels ? candidate["name"]?.string ?? "" : "\(candidate["kind"]?.string ?? "user"):\(candidate["id"]?.string ?? "")"
  }

  private func isOn(_ candidate: JSON) -> Bool {
    changes[key(candidate)]?.on ?? candidate[kind == .labels ? "isApplied" : "isRequested"]?.bool ?? false
  }

  private var candidates: [JSON] {
    let needle = query.trimmingCharacters(in: .whitespaces)
    let held = loaded?["candidates"]?.array ?? []
    let known = Set(held.map(key))
    let matches = held.filter { candidate in
      needle.isEmpty
        || ["name", "login", "description"].contains { candidate[$0]?.string?.localizedCaseInsensitiveContains(needle) == true }
    }
    return matches + searched.filter { !known.contains(key($0)) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(6)) {
      TextField(kind == .labels ? "Search labels" : "Search people and teams", text: $query).textFieldStyle(.roundedBorder)
      if let error {
        Text(error).foregroundStyle(Theme.error).textSelection(.enabled)
      } else if loaded == nil {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
      } else if candidates.isEmpty {
        Text(query.isEmpty ? (kind == .labels ? "This repository has no labels." : "Nobody can be asked to review.") : "No match.")
          .foregroundStyle(.secondary)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(candidates, id: \.self.serializedKey) { candidate in row(candidate) }
        }
      }
      .frame(height: Zoom.px(220))
      if loaded?["truncated"]?.bool == true {
        Text(kind == .labels ? "There are more labels than are listed here." : "Type a name to search for more people.")
          .foregroundStyle(.secondary)
      }
    }
    .font(.ui(.callout))
    .padding(Zoom.px(10))
    .frame(width: Zoom.px(280))
    .task { await load() }
    .task(id: query) { await search() }
    .onDisappear { send() }
  }

  private func row(_ candidate: JSON) -> some View {
    let on = isOn(candidate)
    return Button {
      let host = candidate[kind == .labels ? "isApplied" : "isRequested"]?.bool ?? false
      changes[key(candidate)] = !on == host ? nil : (candidate, !on)
    } label: {
      HStack(spacing: Zoom.px(6)) {
        if kind == .labels {
          Circle().fill(Color(label: candidate["color"]?.string) ?? Theme.mutedForeground).frame(width: Zoom.px(8), height: Zoom.px(8))
          Text(candidate["name"]?.string ?? "")
        } else {
          Image(systemName: candidate["kind"]?.string == "team" ? "person.2" : "person").foregroundStyle(.secondary)
          Text(candidate["login"]?.string ?? "")
          if let name = candidate["name"]?.string { Text(name).foregroundStyle(.secondary) }
        }
        Spacer(minLength: 0)
        if on { Image(systemName: "checkmark") }
      }
      .lineLimit(1)
      .padding(.vertical, Zoom.px(4))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(candidate["description"]?.string ?? "")
    .accessibilityAddTraits(on ? .isSelected : [])
  }

  private func load() async {
    do {
      loaded = try await model.connection.call(
        kind == .labels ? "pullRequests.labelCandidates" : "pullRequests.reviewerCandidates", payload: .object(model.ref.payload))
    } catch {
      if !Task.isCancelled { self.error = PullRequestModel.message(error) }
    }
  }

  /// Past the first page the host searches, where it can.
  private func search() async {
    searched = []
    let needle = query.trimmingCharacters(in: .whitespaces)
    guard kind == .reviewers, !needle.isEmpty, loaded?["truncated"]?.bool == true,
      model.detail?["capabilities"]?["reviewers"]?["searchCandidates"]?.bool == true
    else { return }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    let result = try? await model.connection.call("pullRequests.reviewerCandidates", payload: model.ref.reviewerCandidates(query: needle))
    if !Task.isCancelled { searched = result?["candidates"]?.array ?? [] }
  }

  /// Adding first keeps the row from showing empty between the two writes.
  private func send() {
    let picked = [true, false].map { on in changes.values.filter { $0.on == on }.map(\.candidate) }
    guard !changes.isEmpty else { return }
    let (model, kind) = (model, kind)
    Task {
      for (candidates, on) in zip(picked, [true, false]) {
        for start in stride(from: 0, to: candidates.count, by: 25) {
          let batch = candidates[start..<min(start + 25, candidates.count)]
          let done: Bool
          if kind == .labels {
            done = await model.mutate(
              "pullRequests.setLabels", model.ref.setLabels(batch.compactMap { $0["name"]?.string }, applied: on), reload: false)
          } else {
            let reviewers = batch.map { (id: $0["id"]?.string ?? "", kind: $0["kind"]?.string ?? "user") }
            done = await model.mutate(
              "pullRequests.requestReviewers", model.ref.requestReviewers(reviewers, requested: on), reload: false)
          }
          if !done { return }
        }
      }
      await model.load()
    }
  }
}

private extension JSON {
  /// Stable list identity for a candidate, which hosts name differently.
  var serializedKey: String { "\(self["kind"]?.string ?? "")|\(self["id"]?.string ?? "")|\(self["name"]?.string ?? "")" }
}

/// Emoji counts under a comment, and the menu that adds one (PullRequestReactions.tsx).
struct PullRequestReactionBar: View {
  let model: PullRequestModel
  /// Nil for the pull request's own description.
  let subject: String?
  let reactions: [JSON]
  let canReact: Bool
  /// This client's own toggles, shown until the next read brings them.
  @State private var choices: [String: Bool] = [:]

  private struct Item: Identifiable {
    let id: String
    let emoji: String
    let count: Int
    let mine: Bool
    let tooltip: String
  }

  private var items: [Item] {
    PullRequestRules.reactions.compactMap { content, emoji, _ in
      let held = reactions.first { $0["content"]?.string == content }
      let mine = held?["viewerHasReacted"]?.bool == true
      let choice = choices[content] ?? mine
      let count = (held?["count"]?.int ?? 0) + (choice == mine ? 0 : choice ? 1 : -1)
      guard count > 0 else { return nil }
      let shown = (held ?? ["content": .string(content), "actors": []])
        .setting("count", .number(Double(count))).setting("viewerHasReacted", .bool(choice))
      return Item(id: content, emoji: emoji, count: count, mine: choice, tooltip: PullRequestRules.reactionTooltip(shown))
    }
  }

  var body: some View {
    let items = items
    if canReact || !items.isEmpty {
      HStack(spacing: Zoom.px(4)) {
        ForEach(items) { item in
          Button { toggle(item.id, !item.mine) } label: {
            Text("\(item.emoji) \(item.count)").font(.ui(.caption)).monospacedDigit()
              .padding(.horizontal, Zoom.px(6)).padding(.vertical, 2)
              .background(item.mine ? Theme.primary.opacity(0.18) : Theme.accent.opacity(0.5), in: Capsule())
          }
          .buttonStyle(.plain)
          .disabled(!canReact)
          .help(item.tooltip)
          .accessibilityLabel(item.tooltip)
        }
        if canReact {
          Menu {
            ForEach(PullRequestRules.reactions, id: \.content) { reaction in
              let mine = items.first { $0.id == reaction.content }?.mine == true
              Toggle("\(reaction.emoji) \(reaction.name.capitalized)", isOn: Binding(get: { mine }, set: { toggle(reaction.content, $0) }))
            }
          } label: {
            Image(systemName: "face.smiling")
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .foregroundStyle(.secondary)
          .help("Add a reaction")
          .accessibilityLabel("Add a reaction")
        }
      }
      .onChange(of: reactions) { choices = [:] }
    }
  }

  private func toggle(_ content: String, _ reacted: Bool) {
    let previous = choices[content]
    choices[content] = reacted
    Task { if await !model.react(content, subject: subject, reacted: reacted) { choices[content] = previous } }
  }
}
