import SwiftUI
import T3Core

extension EnvironmentValues {
  /// Whether a composer banner sits under another one and joins it with a square top.
  @Entry var composerBannerStacked = false
}

/// ComposerBanner.tsx `Attachment`: a surface that tucks its bottom under the composer's top edge.
struct ComposerDrawer<Content: View>: View {
  /// How far drawers sit in from the box's sides.
  nonisolated static var inset: CGFloat { 22 }
  nonisolated static var overlap: CGFloat { 17 }

  var tint: Color?
  /// `--glass` outlines of the colored variants: 28% for warnings, 32% for errors.
  var outline = 0.28
  var padding: CGFloat = 4
  @ViewBuilder let content: Content
  @Environment(\.composerBannerStacked) private var stacked

  var body: some View {
    content
      .font(Theme.Text.xs)
      .padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(padding))
      .padding(.bottom, Zoom.px(ComposerDrawer<EmptyView>.overlap))
      .background { surface }
  }

  private var surface: some View {
    let radius = stacked ? 0 : Theme.Radius.xl2
    return Color.clear.glass(.composer, radius: radius)
      .overlay {
        if let tint {
          rounded(radius).fill(tint.opacity(0.08))
          rounded(radius).strokeBorder(tint.opacity(outline), lineWidth: Theme.borderWidth)
        }
      }
      .padding(.top, stacked ? -Theme.borderWidth : 0)
      // A joined banner has no line on top; the shadow keeps its room on the other sides.
      .mask { Rectangle().padding(EdgeInsets(top: stacked ? 0 : -80, leading: -80, bottom: -80, trailing: -80)) }
  }
}

/// ComposerBanner.tsx `Row`: icon column, text, actions.
struct ComposerBannerRow<Content: View, Actions: View>: View {
  var icon: Lucide?
  var iconColor: Color = Theme.mutedForeground
  var busy = false
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Group {
        if busy { WebSpinner(size: 12) } else if let icon { Icon(icon, size: 12) } else { Color.clear }
      }
      .foregroundStyle(iconColor)
      .frame(width: Zoom.px(24), height: Zoom.px(24))
      .accessibilityHidden(true)
      HStack(spacing: Zoom.px(4)) { content }.lineLimit(1)
      Spacer(minLength: 0)
      HStack(spacing: Zoom.px(4)) { actions }.fixedSize()
    }
    .frame(minHeight: Zoom.px(24))
    .foregroundStyle(Theme.foreground)
  }
}

/// ComposerBannerStack.tsx `NoticeCard`: a notice about the next message.
struct ComposerNotice<Actions: View>: View {
  let icon: Lucide
  let title: String
  let detail: String?
  var tint: Color?
  var busy = false
  var dismiss: (label: String, run: () -> Void)?
  @ViewBuilder let actions: Actions

  var body: some View {
    ComposerDrawer(tint: tint, padding: 5) {
      ComposerBannerRow(icon: icon, busy: busy) {
        Text(title).fontWeight(.medium).layoutPriority(1)
        if let detail { Text(detail).foregroundStyle(Theme.mutedForeground).truncationMode(.tail).help(detail) }
      } actions: {
        actions
        if let dismiss {
          WebButton(icon: .x, label: dismiss.label, variant: .ghost, size: .iconXs, action: dismiss.run)
        }
      }
    }
  }
}

/// ComposerBanner.tsx `Dock` and `Column`: the banners share the row on the composer's top edge with the stash tab.
struct ComposerDock<Banners: View, Tab: View>: View {
  @ViewBuilder let banners: Banners
  @ViewBuilder let tab: Tab

  var body: some View {
    HStack(alignment: .bottom, spacing: Zoom.px(4)) {
      VStack(spacing: -Zoom.px(ComposerDrawer<EmptyView>.overlap)) {
        Group(subviews: banners) { parts in
          ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
            part.environment(\.composerBannerStacked, index > 0)
          }
        }
      }
      .frame(maxWidth: .infinity)
      tab
    }
    .padding(.horizontal, Zoom.px(ComposerDrawer<EmptyView>.inset))
    .padding(.bottom, -Zoom.px(ComposerDrawer<EmptyView>.overlap))
  }
}

/// ComposerStashBadge.tsx: the "Stash N" tab on the composer's top edge.
struct StashTab: View {
  let count: Int
  let open: () -> Void
  @State private var hovering = false

  var body: some View {
    ComposerDrawer(padding: 5) {
      Button(action: open) {
        HStack(spacing: Zoom.px(4)) {
          Icon(.bookmark, size: 12).frame(width: Zoom.px(24))
          Text("Stash")
          Text("\(count)").fontWeight(.medium).monospacedDigit().frame(minWidth: Zoom.px(24))
        }
        .foregroundStyle(Theme.mutedForeground)
        .frame(height: Zoom.px(24))
        .background(Theme.foreground.opacity(hovering ? 0.05 : 0), in: rounded(Zoom.px(12)))
        .contentShape(Rectangle())
      }
      .buttonStyle(.webBare)
      .onHover { hovering = $0 }
    }
    .fixedSize()
    .webTooltip("Stashed prompts", shortcut: Shortcuts.shared.label("composer.stash", when: ["composerFocus"]))
    .accessibilityLabel("Stashed prompts: \(count)")
  }
}

/// ComposerStashMenu.tsx: a drawer over the composer. Restoring copies a prompt and keeps it stashed.
struct StashDrawer: View {
  let stash: PromptStash
  @Binding var selected: Int
  let restore: (PromptStash.Entry) -> Void
  let delete: (PromptStash.Entry) -> Void
  let close: () -> Void
  @State private var hoveringHeader = false

  var body: some View {
    ComposerDrawer(padding: 4) {
      VStack(spacing: 0) {
        Button(action: close) {
          ComposerBannerRow(icon: .bookmark) {
            Text("Stash").foregroundStyle(Theme.mutedForeground)
          } actions: {
            Text("\(stash.entries.count)").fontWeight(.medium).monospacedDigit().foregroundStyle(Theme.mutedForeground)
              .frame(minWidth: Zoom.px(24))
            Icon(.chevronDown, size: 14).foregroundStyle(Theme.mutedForeground).frame(width: Zoom.px(24))
          }
          .background(Theme.foreground.opacity(hoveringHeader ? 0.05 : 0), in: rounded(Zoom.px(12)))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
        .onHover { hoveringHeader = $0 }
        .accessibilityLabel("Close stash")
        ComposerDrawerList(count: stash.entries.count, rowHeight: 24, spacing: 1, limit: 384, selected: selected) {
          if stash.entries.isEmpty {
            ComposerBannerRow {
              let shortcut = Shortcuts.shared.label("composer.stash", when: ["composerFocus"])
              Text("Nothing stashed yet." + (shortcut.map { " Press \($0) with a prompt in the composer to stash it." } ?? ""))
                .foregroundStyle(Theme.mutedForeground)
            } actions: {
            }
          }
          ForEach(Array(stash.entries.enumerated()), id: \.element.id) { index, entry in row(entry, index).id(index) }
        }
        if let error = stash.error {
          Text(error).foregroundStyle(Theme.destructiveForeground).lineLimit(2).padding(Zoom.px(4))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private func row(_ entry: PromptStash.Entry, _ index: Int) -> some View {
    Button { restore(entry) } label: {
      ComposerBannerRow(icon: .fileText) {
        Text(PromptStash.snippet(entry)).foregroundStyle(Theme.foreground.opacity(0.8))
      } actions: {
        if entry.missingCount > 0 {
          Text("\(entry.missingCount) image\(entry.missingCount == 1 ? "" : "s") dropped").foregroundStyle(Theme.warningForeground)
        }
        if entry.imageCount > 0 { count(.image, entry.imageCount) }
        if entry.fileCount > 0 { count(.file, entry.fileCount) }
        Text(RowTime.label(entry.createdAt, now: Date()) + " ago").monospacedDigit().foregroundStyle(Theme.mutedForeground)
        Color.clear.frame(width: Zoom.px(24), height: Zoom.px(24))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .overlay(alignment: .trailing) {
      WebButton(icon: .x, label: "Delete stashed prompt", variant: .ghost, size: .iconXs) { delete(entry) }
    }
    .background(index == selected ? Theme.accent : .clear, in: rounded(Theme.Radius.sm))
    .onContinuousHover { if case .active = $0, selected != index { selected = index } }
    .accessibilityLabel("Restore stashed prompt: \(PromptStash.snippet(entry))")
  }

  private func count(_ icon: Lucide, _ value: Int) -> some View {
    HStack(spacing: Zoom.px(4)) {
      Icon(icon, size: 12)
      Text("\(value)")
    }
    .foregroundStyle(Theme.mutedForeground)
  }
}

/// Rows of one height that scroll past `limit`, following the highlighted one.
struct ComposerDrawerList<Rows: View>: View {
  let count: Int
  let rowHeight: CGFloat
  var spacing: CGFloat = 0
  let limit: CGFloat
  let selected: Int
  @ViewBuilder let rows: Rows

  var body: some View {
    let lines = CGFloat(max(1, count))
    ScrollViewReader { scroll in
      ScrollView {
        LazyVStack(spacing: Zoom.px(spacing)) { rows }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(height: Zoom.px(min(limit, lines * rowHeight + (lines - 1) * spacing)))
      .onChange(of: selected) { _, index in scroll.scrollTo(index) }
    }
  }
}

/// ComposerCommandMenu.tsx: what `@`, `$` and `/` offer, and past prompts, in a drawer over the composer.
struct SuggestionDrawer: View {
  let suggestions: [ComposerSuggestion]
  @Binding var selected: Int
  /// Shown when there is nothing to offer.
  let empty: String
  let accept: (ComposerSuggestion) -> Void

  var body: some View {
    ComposerDrawer(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        if suggestions.isEmpty {
          Text(empty).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            .padding(.horizontal, Zoom.px(16)).padding(.top, Zoom.px(14)).padding(.bottom, Zoom.px(11))
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ComposerDrawerList(count: suggestions.count, rowHeight: 28, limit: 256, selected: selected) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
              SuggestionRow(suggestion: suggestion, selected: index == selected) { accept(suggestion) }
                .onContinuousHover { if case .active = $0, selected != index { selected = index } }
                .id(index)
            }
          }
          .padding(.horizontal, Zoom.px(4)).padding(.vertical, Zoom.px(8))
        }
      }
    }
  }
}

private struct SuggestionRow: View {
  let suggestion: ComposerSuggestion
  let selected: Bool
  let accept: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Button(action: accept) {
      HStack(spacing: Zoom.px(8)) {
        icon
        Text(suggestion.label).fontWeight(.medium).foregroundStyle(Theme.foreground).layoutPriority(1)
        Text(suggestion.detail).foregroundStyle(Theme.mutedForeground)
        Spacer(minLength: 0)
      }
      .textStyle(.xs)
      .lineLimit(1)
      .padding(.horizontal, Zoom.px(8))
      .frame(height: Zoom.px(28))
      .background(Theme.foreground.opacity(selected ? 0.08 : 0), in: rounded(Zoom.px(8)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.webBare)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  @ViewBuilder private var icon: some View {
    switch suggestion.mark {
    case .file(let path): FileTypeIcon(path: path)
    case .project(let name): ProjectMonogram(name: name, size: 16)
    case .provider(let driver): ProviderMarkView(driver: driver).frame(width: Zoom.px(16), height: Zoom.px(16))
    case .lucide(let icon): Icon(icon, size: 16).foregroundStyle(Theme.mutedForeground)
    case nil: EmptyView()
    }
  }
}

/// ThreadErrorBanner.tsx: why the thread's last action failed, over the top of the chat.
struct ThreadErrorBanner: View {
  let error: String
  let dismiss: () -> Void

  var body: some View {
    let callout = WebCallout(nil, icon: .circleAlert, description: error, variant: .error, glass: true) {
      WebButton(icon: .x, label: "Dismiss error", variant: .ghost, size: .iconXs, action: dismiss)
    }
    .lineLimit(4)
    ViewThatFits(in: .horizontal) {
      callout.fixedSize()
      callout.fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: Zoom.px(768)).padding(.horizontal, Zoom.px(16))
  }
}
