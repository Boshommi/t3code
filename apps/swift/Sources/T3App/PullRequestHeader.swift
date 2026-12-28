import SwiftUI
import T3Core

/// PullRequestDetailCrumbs.tsx and PullRequestDetailLayout.tsx: where the change is, its title, who, when, and its size.
struct PullRequestHeader<Actions: View>: View {
  let model: PullRequestModel
  let width: CGFloat
  let condensed: Bool
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: Zoom.px(8)) {
        crumbs
        Spacer(minLength: 0)
        actions
      }
      .frame(height: Zoom.px(28))
      .padding(.horizontal, Zoom.px(16))
      if let detail = model.detail {
        if condensed { summary(detail) } else { full(detail) }
      } else {
        ghost
      }
    }
  }

  private var url: String { model.detail?["url"]?.string ?? "" }

  // MARK: First line

  private var crumbs: some View {
    let state = model.detail.map { PullRequestLook.state($0) }
    let repository = url.range(of: #"/(-/)?(pull|merge_requests|pull-requests|pullrequest|pulls)/\d+$"#, options: .regularExpression)
    return HStack(spacing: Zoom.px(4)) {
      if !condensed {
        PullRequestLinkText(model.detail?["repository"]?.string ?? model.ref.repository, color: Theme.mutedForeground) {
          PullRequestLook.open(repository.map { String(url[..<$0.lowerBound]) } ?? url)
        }
      }
      Button { PullRequestLook.open(url) } label: {
        HStack(spacing: Zoom.px(2)) {
          Text(verbatim: "#\(model.ref.number)")
          Icon(.externalLink, size: 10)
        }
        .foregroundStyle(state?.color ?? Theme.mutedForeground)
      }
      .buttonStyle(.webBare).fixedSize()
      .webTooltip(PullRequestLook.openOnHost(model.detail?["provider"]?.string), side: .bottom)
      .webContextMenu { PullRequestLook.linkMenu(model.detail ?? .null) }
      .accessibilityLabel("#\(model.ref.number), \(state?.label ?? "loading")")
      if condensed {
        Text(model.detail?["title"]?.string ?? "").foregroundStyle(Theme.foreground).lineLimit(1)
          .webTooltip(model.detail?["title"]?.string, side: .bottom, describes: false)
      }
    }
    .textStyle(.xs, .medium)
    .lineLimit(1)
  }

  // MARK: Full

  private func full(_ detail: JSON) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      PullRequestTitle(model: model, title: detail["title"]?.string ?? "")
      HStack(spacing: Zoom.px(8)) {
        author(detail)
        Spacer(minLength: Zoom.px(8))
        if let command = checkoutCommand(detail), width >= Zoom.px(420) {
          PullRequestCopyableCode(text: command, tip: "Copy checkout command: \(command)")
        }
      }
      .frame(minHeight: Zoom.px(20)).padding(.top, Zoom.px(8))
      HStack(spacing: Zoom.px(8)) {
        branches(detail, icon: 14, style: .xs)
        Spacer(minLength: Zoom.px(8))
        HStack(spacing: Zoom.px(6)) {
          Icon(.fileDiff, size: 14)
          Text(PullRequestLook.plural(detail["changedFiles"]?.int ?? 0, "file")).textStyle(.xs)
        }
        .foregroundStyle(Theme.mutedForeground).fixedSize()
        PullRequestBreakdownStat(model: model, detail: detail).textStyle(.xs, mono: true)
      }
      .frame(minHeight: Zoom.px(20)).padding(.top, Zoom.px(16))
    }
    .padding(.top, Zoom.px(4)).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(16))
  }

  private func author(_ detail: JSON) -> some View {
    let author = detail["author"]
    return HStack(spacing: Zoom.px(6)) {
      PullRequestActor(actor: author)
      Text("·").opacity(0.5).accessibilityHidden(true)
      HStack(spacing: 0) {
        Text("updated ")
        PullRequestTime(iso: detail["updatedAt"]?.string)
      }
    }
    .textStyle(.xs).foregroundStyle(Theme.mutedForeground).lineLimit(1)
  }

  private func checkoutCommand(_ detail: JSON) -> String? {
    switch detail["provider"]?.string {
    case "github": "gh pr checkout \(model.ref.number)"
    case "gitlab": "glab mr checkout \(model.ref.number)"
    default: nil
    }
  }

  private func branches(_ detail: JSON, icon: CGFloat, style: TextStyle) -> some View {
    let head = detail["headBranch"]?.string ?? ""
    let color = Theme.mutedForeground.opacity(condensed ? 0.65 : 0.7)
    return HStack(spacing: Zoom.px(6)) {
      PullRequestBaseBranch(model: model, detail: detail, icon: icon, style: style, color: color).frame(maxWidth: width * 0.4, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
      Icon(.arrowLeft, size: icon).foregroundStyle(Theme.mutedForeground).opacity(0.6).accessibilityLabel("from")
      PullRequestCopyableCode(text: head, tip: "Copy pull request branch", style: style, color: color)
    }
  }

  // MARK: Condensed

  private func summary(_ detail: JSON) -> some View {
    HStack(spacing: Zoom.px(8)) {
      PullRequestAvatar(actor: detail["author"]).webTooltip(detail["author"]?["login"]?.string ?? "ghost", side: .bottom)
      PullRequestTime(iso: detail["updatedAt"]?.string).textStyle(.xs2).foregroundStyle(Theme.mutedForeground)
      Theme.border.frame(width: 1, height: Zoom.px(12))
      branches(detail, icon: 12, style: .xs2)
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(4)) {
        Icon(.fileDiff, size: 12)
        Text((detail["changedFiles"]?.int ?? 0).formatted()).textStyle(.xs2)
      }
      .foregroundStyle(Theme.mutedForeground)
      .webTooltip(PullRequestLook.plural(detail["changedFiles"]?.int ?? 0, "file"), side: .bottom)
      PullRequestBreakdownStat(model: model, detail: detail).textStyle(.xs2, mono: true)
    }
    .frame(height: Zoom.px(16))
    .padding(.top, Zoom.px(4)).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(8))
  }

  private var ghost: some View {
    VStack(alignment: .leading, spacing: 0) {
      WebSkeleton().frame(width: Zoom.px(420), height: Zoom.px(20)).padding(.vertical, Zoom.px(2))
      HStack(spacing: Zoom.px(6)) {
        WebSkeleton().frame(width: Zoom.px(16), height: Zoom.px(16)).clipShape(Circle())
        WebSkeleton().frame(width: Zoom.px(56), height: Zoom.px(12))
      }
      .frame(height: Zoom.px(20)).padding(.top, Zoom.px(8))
      WebSkeleton().frame(width: Zoom.px(180), height: Zoom.px(12)).frame(height: Zoom.px(20)).padding(.top, Zoom.px(16))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.top, Zoom.px(4)).padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(16))
  }
}

/// Text that is underlined under the pointer and opens something.
struct PullRequestLinkText: View {
  let title: String
  let color: Color
  let action: () -> Void
  @State private var hovering = false

  init(_ title: String, color: Color = Theme.mutedForeground, action: @escaping () -> Void) {
    (self.title, self.color, self.action) = (title, color, action)
  }

  var body: some View {
    Button(action: action) {
      Text(title).underline(hovering).lineLimit(1).truncationMode(.middle).foregroundStyle(hovering ? Theme.foreground : color)
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
  }
}

/// `PullRequestActorLabel`: the picture and the login.
struct PullRequestActor: View {
  let actor: JSON?

  static func name(_ actor: JSON?) -> String {
    let login = actor?["login"]?.string ?? "ghost"
    guard let name = actor?["name"]?.string, !name.isEmpty, name != login else { return login }
    return "\(name) (@\(login))"
  }

  var body: some View {
    HStack(spacing: Zoom.px(6)) {
      PullRequestAvatar(actor: actor)
      Text(actor?["login"]?.string ?? "ghost").textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
    }
    .webTooltip(Self.name(actor))
  }
}

/// PullRequestCopyableCode.tsx: a click copies it, and it says so for a moment.
struct PullRequestCopyableCode: View {
  let text: String
  let tip: String
  var style = TextStyle.xs
  var color = Theme.mutedForeground
  @State private var copied = false
  @State private var hovering = false

  var body: some View {
    Button {
      copyToPasteboard(text)
      copied = true
    } label: {
      ZStack(alignment: .leading) {
        Text(text).opacity(copied ? 0 : 1)
        if copied { Text("Copied") }
      }
      .textStyle(style, mono: true)
      .lineLimit(1).truncationMode(.middle)
      .foregroundStyle(hovering ? Theme.foreground : color)
      .padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(2))
      .background(hovering ? Theme.accent.opacity(0.45) : .clear, in: rounded(Theme.Radius.sm))
    }
    .buttonStyle(.webBare)
    .onHover { hovering = $0 }
    .accessibilityLabel(copied ? "Copied" : tip)
    .webTooltip(tip, side: .bottom, describes: false)
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.6))
      copied = false
    }
  }
}

/// PullRequestTitleEditor.tsx.
private struct PullRequestTitle: View {
  let model: PullRequestModel
  let title: String
  @State private var draft: String?
  @State private var hovering = false
  @FocusState private var focused: Bool

  var body: some View {
    if let text = draft {
      let saving = model.pending == "update"
      let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      HStack(spacing: Zoom.px(8)) {
        WebInput("Title", text: Binding { text } set: { draft = $0 }, size: .sm)
          .focused($focused)
          .onSubmit(save)
          .onKeyPress(.escape) {
            draft = nil
            return .handled
          }
          .onAppear { focused = true }
        WebButton("Cancel", variant: .ghost, size: .xs) { draft = nil }.disabled(saving)
        WebButton(saving ? "Saving..." : "Save", variant: .outline, size: .xs, action: save).disabled(saving || empty)
      }
    } else {
      HStack(alignment: .top, spacing: Zoom.px(4)) {
        Text(title).textStyle(TextStyle.base.leading(times: 1.375), .semibold).foregroundStyle(Theme.foreground).lineLimit(2)
          .frame(minHeight: Zoom.px(24)).textSelection(.enabled)
          .accessibilityAddTraits(.isHeader)
        if model.canEditChangeRequest {
          PullRequestEditButton(label: "Edit title", shown: hovering) { draft = title }
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
    }
  }

  private func save() {
    guard let text = draft?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
    guard text != title else { return draft = nil }
    Task { if await model.mutate("update", model.ref.update(title: text), failure: "The title could not be saved", hint: "The host refused the new title.") { draft = nil } }
  }
}

/// PullRequestEditButton.tsx: a pencil while the pointer is over what it edits.
struct PullRequestEditButton: View {
  let label: String
  let shown: Bool
  let action: () -> Void

  var body: some View {
    WebButton(icon: .pencil, label: label, variant: .ghostMuted, size: .iconXs, iconSize: 12, action: action)
      .opacity(shown ? 1 : 0)
      .webTooltip(label, describes: false)
  }
}

/// PullRequestBaseBranch.tsx: warns when this branch has fallen behind it.
private struct PullRequestBaseBranch: View {
  let model: PullRequestModel
  let detail: JSON
  let icon: CGFloat
  let style: TextStyle
  let color: Color
  @State private var open = false

  var body: some View {
    let base = detail["baseBranch"]?.string ?? ""
    let behind = model.isBehind
    let label = HStack(spacing: Zoom.px(4)) {
      if model.stack != nil { Icon(.layers, size: 12).accessibilityLabel("Stacked pull request") }
      Text(base).textStyle(style, mono: true).lineLimit(1).truncationMode(.middle)
      if behind { Icon(.triangleAlert, size: icon) }
    }
    .foregroundStyle(behind ? Theme.warningForeground : color)
    if behind {
      Button { open.toggle() } label: { label }
        .buttonStyle(.webBare)
        .accessibilityLabel(summary(base))
        .webPopover(isPresented: $open, align: .start, width: 320, padding: .compact) {
          VStack(alignment: .leading, spacing: 0) {
            Text(summary(base)).foregroundStyle(Theme.foreground)
            Text("Changes can be cleanly merged.").foregroundStyle(Theme.mutedForeground).padding(.top, Zoom.px(2))
            if model.can("update-branch") {
              HStack(spacing: Zoom.px(6)) {
                ForEach(PullRequestRules.updateMethods(detail), id: \.self) { method in
                  WebButton(method == "rebase" ? "Update with rebase" : "Update branch", icon: .gitMerge, variant: .outline, size: .xs) {
                    open = false
                    Task { await model.run("update-branch", updateMethod: method) }
                  }
                }
              }
              .disabled(model.busy).padding(.top, Zoom.px(8))
            }
          }
          .textStyle(.xs)
        }
    } else {
      label.webTooltip(model.stack == nil ? base : "Stacked on \(base)", side: .bottom)
    }
  }

  private func summary(_ base: String) -> String {
    "This branch is out-of-date with \(base)" + (detail["behindBy"]?.int.map { " by \(PullRequestLook.plural($0, "commit"))" } ?? "") + "."
  }
}

/// PullRequestChangeBreakdownStat.tsx: the counts by kind of file on hover.
private struct PullRequestBreakdownStat: View {
  let model: PullRequestModel
  let detail: JSON

  var body: some View {
    let (additions, deletions) = (detail["additions"]?.int ?? 0, detail["deletions"]?.int ?? 0)
    if additions > 0 || deletions > 0 {
      PullRequestStat(additions: additions, deletions: deletions)
        .webTooltip(side: .bottom) {
          Group {
            if let breakdown = model.breakdown { grid(breakdown, additions, deletions) } else { Text("Loading breakdown") }
          }
          .task { await model.loadBreakdown() }
        }
    }
  }

  private func grid(_ breakdown: JSON, _ additions: Int, _ deletions: Int) -> some View {
    let kinds = [("code", "Code"), ("tests", "Tests"), ("mocks", "Mocks"), ("generated", "Generated"), ("docs", "Docs")]
      .map { (title: $0.1, added: breakdown[$0.0]?["additions"]?.int ?? 0, removed: breakdown[$0.0]?["deletions"]?.int ?? 0) }
      .filter { $0.added > 0 || $0.removed > 0 }
    return Grid(alignment: .leading, horizontalSpacing: Zoom.px(16), verticalSpacing: Zoom.px(4)) {
      ForEach(kinds, id: \.title) { row($0.title, $0.added, $0.removed) }
      Theme.border.frame(height: 1).gridCellUnsizedAxes(.horizontal)
      row("Total", additions, deletions)
    }
    .padding(.vertical, Zoom.px(2))
  }

  private func row(_ title: String, _ added: Int, _ removed: Int) -> some View {
    GridRow {
      Text(title).textStyle(.xs)
      Text(verbatim: "+\(added.formatted())").foregroundStyle(Theme.diffAdditionForeground).textStyle(.xs, mono: true)
        .gridColumnAlignment(.trailing)
      Text(verbatim: "-\(removed.formatted())").foregroundStyle(Theme.diffDeletion).textStyle(.xs, mono: true).gridColumnAlignment(.trailing)
    }
  }
}

/// PullRequestChecksPopover.tsx: every check behind the icon that sums them up.
struct PullRequestChecksButton: View {
  let state: String
  let checks: [JSON]
  @State private var open = false

  var body: some View {
    let mark = PullRequestLook.checks(state)
    Button { open.toggle() } label: { Icon(mark.icon, size: 14).foregroundStyle(mark.color) }
      .buttonStyle(.webBare)
      .accessibilityLabel("Checks: \(mark.label)")
      .webPopover(isPresented: $open, align: .end, width: 320) {
        PullRequestChecksList(state: state, checks: checks)
      }
  }
}
