import SwiftUI
import T3Core

/// `PullRequestMetaLine`: its parts with a faint dot between them.
struct IssueMetaLine<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      Group(subviews: content) { parts in
        ForEach(parts) { part in
          if part.id != parts.first?.id {
            Text("·").textStyle(.xs).foregroundStyle(Theme.mutedForeground.opacity(0.5)).accessibilityHidden(true)
          }
          part
        }
      }
    }
    .foregroundStyle(Theme.mutedForeground)
  }
}

struct IssueHoverRow<Content: View>: View {
  @ViewBuilder let content: (Bool) -> Content
  @State private var hovering = false

  var body: some View { content(hovering).contentShape(Rectangle()).onHover { hovering = $0 } }
}

/// `PullRequestEditButton`, without its fade.
struct IssueEditButton: View {
  let label: String
  let action: () -> Void

  var body: some View { WebButton(icon: .pencil, label: label, variant: .ghostMuted, size: .iconXs, iconSize: 12, action: action) }
}

/// `PullRequestSection`: its title stays at the top while its content scrolls, and folds it away.
struct IssueSection<Actions: View, Content: View>: View {
  let title: String
  let key: String
  let model: IssueModel
  let actions: Actions
  let content: () -> Content
  @State private var hovering = false

  init(
    _ title: String, key: String? = nil, model: IssueModel, @ViewBuilder actions: () -> Actions,
    @ViewBuilder content: @escaping () -> Content
  ) {
    (self.title, self.key, self.model, self.actions, self.content) = (title, key ?? title, model, actions(), content)
  }

  var body: some View {
    let open = !model.folded.contains(key)
    Section {
      if open {
        content().frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(16))
      }
    } header: {
      HStack(spacing: 0) {
        Button {
          if open { model.folded.insert(key) } else { model.folded.remove(key) }
        } label: {
          HStack(spacing: Zoom.px(6)) {
            Text(title).textStyle(.xs, .medium).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
            Icon(.chevronRight, size: 14).foregroundStyle(Theme.mutedForeground.opacity(0.6)).rotationEffect(.degrees(open ? 90 : 0))
          }
          .padding(.horizontal, Zoom.px(16)).frame(maxWidth: .infinity, minHeight: Zoom.px(40), alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(.isHeader).accessibilityValue(open ? "Expanded" : "Collapsed")
        // Not 0: VoiceOver must still find them.
        IssueHoverRow { over in actions.opacity(hovering || over ? 1 : 0.001) }
      }
      .padding(.trailing, Zoom.px(16))
      .background(Theme.background)
    }
  }
}

extension IssueSection where Actions == EmptyView {
  init(_ title: String, key: String? = nil, model: IssueModel, @ViewBuilder content: @escaping () -> Content) {
    self.init(title, key: key, model: model, actions: { EmptyView() }, content: content)
  }
}

/// `PullRequestMarkdownEditor`.
struct IssueMarkdownEditor: View {
  @Binding var text: String
  let saving: Bool
  let cancel: () -> Void
  let save: () -> Void
  @State private var mode = "write"

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      WebToggleGroup(selection: $mode, options: [.init("write", "Write"), .init("preview", "Preview")], size: .xs)
      if mode == "write" {
        WebTextArea("", text: $text, rows: 8, onSubmit: save).accessibilityLabel("Description")
      } else {
        Group {
          if text.allSatisfy(\.isWhitespace) {
            Text("Nothing to preview.").textStyle(.xs).foregroundStyle(Theme.mutedForeground)
          } else {
            MarkdownView(text: text)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8))
        .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
      }
      HStack(spacing: Zoom.px(8)) {
        WebButton("Cancel", variant: .outline, size: .sm, action: cancel)
        WebButton(saving ? "Saving..." : "Save", size: .sm, action: save)
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .disabled(saving)
    .onExitCommand(perform: cancel)
  }
}

/// `LinkedPullRequestRow`. Opens on the host.
struct IssuePullRequestRow: View {
  let pull: JSON
  let scope: String
  @State private var hovering = false

  var body: some View {
    let repository = pull["repository"]?.string ?? ""
    let number = "\(repository.lowercased() == scope.lowercased() ? "" : repository)#\(pull["number"]?.int ?? 0)"
    let (icon, color, name) = look
    Button { IssueDetailView.url(pull).map { _ = NSWorkspace.shared.open($0) } } label: {
      HStack(spacing: Zoom.px(8)) {
        Icon(icon, size: 16).foregroundStyle(color).accessibilityLabel(name)
        Text(pull["title"]?.string ?? "").textStyle(.sm).foregroundStyle(Theme.foreground).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        IssueMetaLine {
          if pull["closesIssue"]?.bool == true { Text("Closes this issue").textStyle(.xs) }
          Text(number).textStyle(.xs).monospacedDigit()
        }
        .fixedSize()
      }
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(6))
      .background(hovering ? Theme.accent : .clear, in: rounded(Theme.Radius.md))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
  }

  private var look: (Lucide, Color, String) {
    switch pull["state"]?.string {
    case "merged": (.gitMerge, .tw("violet-600", dark: "violet-300/90"), "Merged")
    case "closed": (.gitPullRequestClosed, .tw("red-600", dark: "red-300/90"), "Closed")
    default:
      pull["isDraft"]?.bool == true
        ? (.gitPullRequestDraft, .tw("zinc-500", dark: "zinc-400/80"), "Draft")
        : (.gitPullRequestArrow, .tw("emerald-600", dark: "emerald-300/90"), "Open")
    }
  }
}

/// A comment's card, cut at 240 px until it is asked for in full (`PullRequestCommentBody`).
struct IssueComment: View {
  let model: IssueModel
  let comment: JSON
  @State private var height: CGFloat = 0

  var body: some View {
    let isInternal = comment["internal"]?.bool == true
    let id = comment.id ?? ""
    let limit = Zoom.px(240)
    let open = model.unfolded.contains(id)
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      IssueMetaLine {
        ActorLabel(actor: comment["author"])
        if isInternal { WebBadge("Internal note", variant: .warning, size: .sm) }
        let time = RelativeTimeText(iso: comment["createdAt"]?.string)
        if let url = IssueDetailView.url(comment) {
          Button { NSWorkspace.shared.open(url) } label: { time.textStyle(.xs, .medium) }.buttonStyle(.webInline(.muted))
        } else {
          time.textStyle(.xs)
        }
      }
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        MarkdownView(text: comment["body"]?.string ?? "").textSelection(.enabled)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
          .frame(maxWidth: .infinity, maxHeight: height > limit && !open ? limit : nil, alignment: .topLeading)
          .clipped()
          .overlay(alignment: .bottom) {
            if height > limit, !open {
              LinearGradient(colors: [Theme.background, Theme.background.opacity(0)], startPoint: .bottom, endPoint: .top)
                .frame(height: Zoom.px(40)).allowsHitTesting(false)
            }
          }
        if height > limit {
          WebButton(open ? "Show less" : "Show full comment", variant: .ghostMuted, size: .xs) {
            if open { model.unfolded.remove(id) } else { model.unfolded.insert(id) }
          }
        }
      }
      IssueReactions(model: model, reactions: comment["reactions"], subjectId: comment.id)
    }
    .padding(Zoom.px(12) + Theme.borderWidth)
    .frame(maxWidth: .infinity, alignment: .leading)
    .box(
      isInternal ? Theme.warningSurface : .clear, border: isInternal ? Theme.warning.opacity(0.32) : Theme.border.opacity(0.6),
      radius: Theme.Radius.lg)
  }
}

/// PullRequestReactions.tsx `ReactionBar`: the reactions there are, and a popover to add one.
struct IssueReactions: View {
  let model: IssueModel
  let reactions: JSON?
  /// A comment's id; nil for the issue itself.
  let subjectId: String?
  @State private var picking = false
  /// What was pressed, until the tracker has answered.
  @State private var pending: [String: Bool] = [:]

  private static let emoji = [
    ("thumbs-up", "👍"), ("thumbs-down", "👎"), ("laugh", "😄"), ("hooray", "🎉"), ("confused", "😕"), ("heart", "❤️"), ("rocket", "🚀"),
    ("eyes", "👀"),
  ]

  private struct Held: Identifiable {
    let id: String
    var count: Int
    var mine: Bool
    let actors: [String]
  }

  private var shown: [Held] {
    var held = (reactions?.array ?? []).map {
      Held(
        id: $0["content"]?.string ?? "", count: $0["count"]?.int ?? 0, mine: $0["viewerHasReacted"]?.bool == true,
        actors: ($0["actors"]?.array ?? []).compactMap(\.string))
    }
    for (content, on) in pending {
      if let index = held.firstIndex(where: { $0.id == content }) {
        if held[index].mine != on { (held[index].mine, held[index].count) = (on, held[index].count + (on ? 1 : -1)) }
      } else if on {
        held.append(Held(id: content, count: 1, mine: true, actors: []))
      }
    }
    return held.filter { $0.count > 0 }
  }

  var body: some View {
    let shown = shown
    let can = model.allowed.react
    // Absent means the tracker has no reactions here, which differs from none yet.
    if reactions != nil, !shown.isEmpty || can {
      IssueFlow(spacing: Zoom.px(4)) {
        ForEach(shown) { held in
          Button { react(held.id, !held.mine) } label: {
            HStack(spacing: Zoom.px(4)) {
              Text(Self.emoji.first { $0.0 == held.id }?.1 ?? held.id).font(.scaled(10.3)).fixedSize().frame(width: Zoom.px(15))
              Text(held.count, format: .number).textStyle(.xs).monospacedDigit()
            }
            .modifier(IssuePill(mine: held.mine, filled: true, padding: 8, live: can))
          }
          .buttonStyle(.webBare).disabled(!can)
          .webTooltip(tooltip(held), describes: false)
          .accessibilityLabel("\(Self.name(held.id)), \(held.count)")
          .accessibilityAddTraits(held.mine ? .isSelected : [])
        }
        if can {
          Button { picking = true } label: {
            Icon(.smilePlus, size: 14).modifier(IssuePill(mine: false, filled: false, padding: 6, live: true))
          }
          .buttonStyle(.webBare)
          .accessibilityLabel("Add a reaction")
          .webPopover(isPresented: $picking, side: .top, align: .start, padding: .compact) {
            HStack(spacing: Zoom.px(2)) {
              ForEach(Self.emoji, id: \.0) { content, emoji in
                IssueEmojiButton(emoji: emoji, name: Self.name(content), mine: shown.first { $0.id == content }?.mine == true) { mine in
                  picking = false
                  react(content, !mine)
                }
              }
            }
          }
        }
      }
    }
  }

  private static func name(_ content: String) -> String { content.replacingOccurrences(of: "-", with: " ") }

  private func tooltip(_ held: Held) -> String {
    let names = held.mine && held.actors.count < held.count ? ["You"] + held.actors : held.actors
    let named = Array(names.prefix(min(10, held.count)))
    let others = held.count - named.count
    let parts = named + (others > 0 ? [named.isEmpty ? "\(others) \(others == 1 ? "person" : "people")" : "\(others) more"] : [])
    return "\(parts.formatted(.list(type: .and).locale(Locale(identifier: "en")))) reacted with \(Self.name(held.id))"
  }

  private func react(_ content: String, _ reacted: Bool) {
    guard !model.busy else { return }
    pending[content] = reacted
    Task {
      await model.write(
        "issues.react", model.ref.react(content, reacted: reacted, subjectId: subjectId), failure: "The reaction could not be saved")
      pending[content] = nil
    }
  }
}

private struct IssuePill: ViewModifier {
  let mine: Bool
  let filled: Bool
  let padding: CGFloat
  let live: Bool
  @State private var hovering = false

  func body(content: Content) -> some View {
    content
      .foregroundStyle(mine || !filled && hovering ? Theme.foreground : Theme.mutedForeground)
      .padding(.horizontal, Zoom.px(padding) + Theme.borderWidth).frame(height: Zoom.px(24))
      .background(mine ? Theme.primary.opacity(0.1) : filled ? Theme.muted.opacity(0.4) : .clear, in: Capsule(style: .circular))
      .overlay { Capsule(style: .circular).strokeBorder(mine || hovering && live ? Theme.primary.opacity(0.6) : Theme.border.opacity(0.7)) }
      .onHover { hovering = $0 }
  }
}

private struct IssueEmojiButton: View {
  let emoji: String
  let name: String
  let mine: Bool
  let action: (Bool) -> Void
  @State private var hovering = false

  var body: some View {
    Button { action(mine) } label: {
      Text(emoji).font(.scaled(13.8)).frame(width: Zoom.px(28), height: Zoom.px(28))
        .background(hovering ? Theme.accent : mine ? Theme.primary.opacity(0.1) : .clear, in: rounded(Theme.Radius.md))
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
    .accessibilityLabel(name).accessibilityAddTraits(mine ? .isSelected : [])
  }
}

/// `IssueLabelPicker` and `IssueAssigneePicker`. A write replaces the whole set, so the picks become one when it closes.
struct IssuePicker: View {
  enum Kind { case labels, assignees }

  let model: IssueModel
  let kind: Kind
  let icon: Lucide
  let label: String
  /// Why the viewer may not.
  let blocked: String?
  @State private var isOpen = false
  @State private var query = ""
  @State private var picked: Set<String> = []

  var body: some View {
    if let blocked {
      WebButton(icon: icon, label: label, size: .iconXs, iconSize: 14) {}.opacity(0.64)
        .webTooltip(blocked, side: .bottom)
    } else {
      WebCombobox(
        search: kind == .labels ? "Search labels" : "Search people", query: $query, busy: model.candidates.loading, width: 288,
        isOpen: Binding { isOpen } set: { $0 ? open() : finish() }
      ) {
        entries
      } label: {
        WebButtonLabel(icon: icon, variant: .ghost, size: .iconXs, iconSize: 14)
      }
      .buttonStyle(.web(.ghost, size: .iconXs)).disabled(model.busy)
      .accessibilityLabel(label)
      .task(id: isOpen ? query : nil) {
        guard isOpen else { return }
        await model.loadCandidates()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard kind == .assignees, !needle.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(250))
        if !Task.isCancelled { await model.candidates.search(needle) }
      }
    }
  }

  @WebMenuBuilder private var entries: [WebMenuEntry] {
    let candidates = model.candidates
    let options = IssuePickerOption.shown(kind == .labels ? candidates.labels : candidates.people, held: held, query: query, kind: kind)
    for option in options { option.entry(picked: picked.contains(option.id)) { picked.formSymmetricDifference([option.id]) } }
    if options.isEmpty, !candidates.loading {
      IssuePickerOption.note(
        candidates.error.map { "\(kind == .labels ? "The labels could not be read." : "The people could not be read.") \($0)" }
          ?? (query.isEmpty
            ? kind == .labels ? "This tracker has no labels." : "Nobody can be assigned here."
            : kind == .labels ? "No label matches that." : "Nobody matches that."))
    }
    if candidates.truncated {
      IssuePickerOption.note(
        kind == .labels ? "More labels exist than are listed here." : "More people exist than are listed here.")
    }
  }

  private var held: [JSON] { model.detail?[kind == .labels ? "labels" : "assignees"]?.array ?? [] }

  private func open() {
    picked = Set(held.map { IssuePickerOption.id($0, kind) })
    (query, isOpen) = ("", true)
  }

  private func finish() {
    guard isOpen, let detail = model.detail else { return }
    isOpen = false
    let (ref, candidates) = (model.ref, model.candidates)
    let payload =
      kind == .labels
      ? IssueSelection.labels(detail, picked: picked, offered: candidates.labels.compactMap { $0["name"]?.string }).map { ref.update(labels: $0) }
      : IssueSelection.assignees(detail, picked: picked, offered: candidates.people).map { ref.update(assignees: $0) }
    guard let payload else { return }
    Task { await model.write("issues.update", payload, failure: kind == .labels ? "Could not change labels" : "Could not change assignees") }
  }
}

/// A label or a person in a picker.
struct IssuePickerOption {
  let id: String
  let json: JSON
  let kind: IssuePicker.Kind

  static func id(_ json: JSON, _ kind: IssuePicker.Kind) -> String {
    kind == .labels ? json["name"]?.string ?? "" : json["login"]?.string?.lowercased() ?? ""
  }

  /// What is held but no longer offered stays, to be removed.
  static func shown(_ offered: [JSON], held: [JSON], query: String, kind: IssuePicker.Kind) -> [IssuePickerOption] {
    let ids = Set(offered.map { id($0, kind) })
    let needle = query.trimmingCharacters(in: .whitespaces)
    return (held.filter { !ids.contains(id($0, kind)) } + offered)
      .filter { json in
        let fields = kind == .labels ? ["name", "description"] : ["login", "name"]
        return needle.isEmpty || fields.contains { json[$0]?.string?.localizedStandardContains(needle) == true }
      }
      .map { IssuePickerOption(id: id($0, kind), json: $0, kind: kind) }
  }

  @MainActor func entry(picked: Bool, toggle: @escaping @MainActor () -> Void) -> [WebMenuEntry] {
    switch kind {
    case .labels:
      let about = json["description"]?.string ?? ""
      let dot = Circle().fill(IssueLabelChip.color(json["color"]?.string) ?? Theme.mutedForeground)
        .frame(width: Zoom.px(8), height: Zoom.px(8))
      return [
        WebMenuEntry(
          title: id, image: AnyView(dot), mark: .trailingCheck(picked), staysOpen: true, action: toggle,
          suffix: about.isEmpty ? "" : " · \(about)")
      ]
    case .assignees:
      return [
        WebMenuEntry(
          title: json["login"]?.string ?? "", image: AnyView(ActorAvatar(actor: json)), mark: .trailingCheck(picked), staysOpen: true,
          action: toggle)
      ]
    }
  }

  @MainActor static func note(_ text: String) -> WebMenuCustom {
    WebMenuCustom { Text(text).textStyle(.xs).foregroundStyle(Theme.mutedForeground).padding(Zoom.px(8)) }
  }
}

/// IssueCommentComposer.tsx: the thread composer's card over the end of the issue. Where the issue has a customer, a
/// comment is an internal note unless the writer says otherwise.
struct IssueCommentComposer: View {
  let model: IssueModel
  let blocked: String?
  let audiences: Bool
  @State private var text = ""
  @State private var audience = "internal"
  @State private var posting = false
  /// Unsent comments, by issue, while the app runs.
  @MainActor private static var drafts: [String: String] = [:]

  private var key: String { "\(model.environment.key)|\(model.detail?["url"]?.string ?? "")" }
  private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var locked: Bool { blocked != nil || posting }

  var body: some View {
    let note = audiences && audience == "internal"
    VStack(spacing: 0) {
      WebTextArea(bare: blocked ?? "Leave a comment", text: $text, rows: audiences ? 3 : 2, onSubmit: send)
        .disabled(locked)
        .accessibilityLabel("Add a comment")
      HStack(spacing: Zoom.px(8)) {
        if audiences {
          WebMenu(align: .start) {
            WebMenuPicker(selection: $audience, options: [.init("internal", "Internal note"), .init("public", "Reply to customer")])
          } label: {
            HStack(spacing: Zoom.px(4)) {
              Text(audience == "internal" ? "Internal note" : "Reply to customer").textStyle(.xs, .medium)
              Icon(.chevronDown, size: 12).foregroundStyle(Theme.mutedForeground).webIconInset()
            }
          }
          .buttonStyle(.web(.ghost, size: .xs)).disabled(locked)
        }
        Spacer(minLength: 0)
        IssueSendButton(posting: posting, enabled: !trimmed.isEmpty && !locked, action: send)
      }
      .padding(.horizontal, Zoom.px(10)).padding(.top, Zoom.px(6)).padding(.bottom, Zoom.px(10))
    }
    .background { if note { rounded(Theme.Radius.xl2).fill(Theme.warningSurface) } }
    .glass(.composer, radius: Theme.Radius.xl2)
    .padding(.horizontal, Zoom.px(12)).padding(.bottom, Zoom.px(20))
    .onAppear { text = Self.drafts[key] ?? "" }
    .onChange(of: text) { Self.drafts[key] = text.isEmpty ? nil : text }
  }

  private func send() {
    let sent = trimmed
    guard !sent.isEmpty, !locked else { return }
    posting = true
    Task {
      let comment = model.ref.comment(sent, audience: audiences ? audience : nil)
      if await model.write("issues.comment", comment, failure: "The comment could not be posted") {
        if trimmed == sent { text = "" }
        // The next comment starts as a note again, so a reply is always a choice.
        audience = "internal"
      }
      posting = false
    }
  }
}

private struct IssueSendButton: View {
  let posting: Bool
  let enabled: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      ZStack { if posting { WebSpinner(size: 14) } else { Icon(.arrowUp, size: 16) } }
        .foregroundStyle(enabled ? Theme.messageActionForeground : Theme.mutedForeground)
        .frame(width: Zoom.px(32), height: Zoom.px(32))
        .background(
          enabled ? hovering ? Theme.messageActionHover : Theme.messageAction : Theme.foreground.opacity(0.12), in: Circle())
        .scaleEffect(enabled && hovering ? 1.05 : 1)
        .animation(.easeInOut(duration: 0.15), value: hovering)
    }
    .buttonStyle(.webBare).disabled(!enabled)
    .onHover { hovering = $0 }
    .accessibilityLabel(posting ? "Posting comment" : "Comment")
  }
}

/// IssueDetailGhost.tsx: the issue while it loads, with what its list row already knows.
struct IssueDetailGhost: View {
  let entry: JSON?

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(16)) {
      if let entry { seeded(entry) } else { blank }
      bars
    }
    .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(12)).padding(.bottom, Zoom.px(16))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .accessibilityElement(children: .contain).accessibilityLabel("Loading issue")
  }

  @ViewBuilder private func seeded(_ entry: JSON) -> some View {
    let kind = entry["tracker"]?.string ?? ""
    HStack(spacing: Zoom.px(8)) {
      IssueStateGlyph(state: entry["state"] ?? .null)
      Text(entry["displayKey"]?.string ?? "").textStyle(.xs, mono: true).fixedSize()
      HStack(spacing: Zoom.px(4)) {
        IssueTrackerIcon(kind: kind, size: 12)
        Text(entry["scope"]?.string ?? "").textStyle(.xs).lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      WebButton(icon: .externalLink, label: "Open on \(IssueText.trackerName(kind))", size: .iconXs, iconSize: 14) {
        IssueDetailView.url(entry).map { _ = NSWorkspace.shared.open($0) }
      }
    }
    .foregroundStyle(Theme.mutedForeground)
    Text(entry["title"]?.string ?? "").textStyle(.base.leading(22), .semibold).foregroundStyle(Theme.foreground)
      .padding(.trailing, Zoom.px(28))
    IssueMetaLine {
      ActorLabel(actor: entry["author"])
      RelativeTimeText(iso: entry["createdAt"]?.string, prefix: "opened ").textStyle(.xs)
      if let closed = entry["closedAt"]?.string { RelativeTimeText(iso: closed, prefix: "closed ").textStyle(.xs) }
    }
    let labels = entry["labels"]?.array ?? []
    let assignees = entry["assignees"]?.array ?? []
    IssueFlow(spacing: Zoom.px(6)) {
      Text("Labels").textStyle(.xs)
      if labels.isEmpty { Text("none").textStyle(.xs) }
      ForEach(labels.indices, id: \.self) { IssueLabelChip(label: labels[$0]) }
    }
    .foregroundStyle(Theme.mutedForeground).frame(minHeight: Zoom.px(24))
    IssueFlow(spacing: Zoom.px(6)) {
      Text("Assignees").textStyle(.xs)
      if assignees.isEmpty { Text("none").textStyle(.xs) }
      ForEach(assignees.indices, id: \.self) { ActorLabel(actor: assignees[$0]) }
    }
    .foregroundStyle(Theme.mutedForeground).frame(minHeight: Zoom.px(24))
  }

  @ViewBuilder private var blank: some View {
    HStack(spacing: Zoom.px(8)) {
      WebSkeleton(.pill).frame(width: Zoom.px(16), height: Zoom.px(16))
      bar(48)
      bar(128)
    }
    .frame(height: Zoom.px(28))
    share(3 / 4, 20)
    bar(192)
    bar(128)
  }

  @ViewBuilder private var bars: some View {
    VStack(alignment: .leading, spacing: Zoom.px(10)) {
      bar(80)
      ForEach([1, 5 / 6, 2 / 3, 3 / 4] as [CGFloat], id: \.self) { share($0, 14) }
    }
    .padding(Zoom.px(12) + Theme.borderWidth)
    .outline(Theme.border.opacity(0.6), radius: Theme.Radius.lg)
    bar(64)
    ForEach(0..<2, id: \.self) { _ in
      HStack(alignment: .top, spacing: Zoom.px(8)) {
        WebSkeleton(.pill).frame(width: Zoom.px(20), height: Zoom.px(20))
        VStack(alignment: .leading, spacing: Zoom.px(6)) {
          share(1 / 3, 12)
          share(1, 12)
          share(3 / 4, 12)
        }
      }
    }
  }

  private func bar(_ width: CGFloat) -> some View { WebSkeleton().frame(width: Zoom.px(width), height: Zoom.px(12)) }

  private func share(_ share: CGFloat, _ height: CGFloat) -> some View {
    GeometryReader { box in WebSkeleton().frame(width: box.size.width * share) }.frame(height: Zoom.px(height))
  }
}
