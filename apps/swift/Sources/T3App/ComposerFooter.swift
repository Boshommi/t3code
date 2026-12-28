import AppKit
import SwiftUI
import T3Core

/// ProviderModelPicker.tsx's trigger in the composer: the provider's logo, the model and its effort.
/// Equatable on the values, so typing in the prompt does not rebuild it.
struct ComposerModelTrigger: View, @MainActor Equatable {
  let settings: ComposerSettings
  let providers: [ProviderOption]
  let open: Bool
  let toggle: () -> Void

  static func == (left: Self, right: Self) -> Bool {
    left.settings == right.settings && left.providers == right.providers && left.open == right.open
  }

  var body: some View {
    let provider = providers.first { $0.id == settings.instanceId }
    let model = provider?.models.first { $0.id == settings.model }
    let name = model?.shortName ?? settings.label(in: providers)
    let effort = settings.effortWord(in: providers)
    Button(action: toggle) {
      HStack(spacing: Zoom.px(6)) {
        ProviderMarkView(driver: provider?.driver ?? "").frame(width: Zoom.px(16), height: Zoom.px(16))
        HStack(spacing: Zoom.px(4)) {
          Text(name).layoutPriority(1)
          let (fast, window) = (settings.isFast(in: providers), settings.contextWindow(in: providers))
          if effort != nil || fast || window != nil {
            TriggerTraits(effort: effort, fast: fast, claude: provider?.driver == "claudeAgent", window: window)
          }
        }
        QuotaBadge(limits: provider?.limits)
        if model == nil, provider?.models.isEmpty == false { WebBadge("Unavailable", variant: .outline, size: .sm) }
      }
    }
    .buttonStyle(ComposerControlStyle(open: open))
    .accessibilityLabel(["Model: \(name)", effort].compactMap(\.self).joined(separator: ", "))
  }

  private struct TriggerTraits: View {
    let effort: String?
    let fast: Bool
    let claude: Bool
    let window: String?
    @Environment(\.composerControlLit) private var lit

    var body: some View {
      HStack(spacing: Zoom.px(6)) {
        if let effort { Text(effort) }
        if fast {
          Icon(.zap, size: 14, filled: true).foregroundStyle(claude ? Color(.sRGB, red: 217 / 255, green: 119 / 255, blue: 87 / 255) : Theme.foreground).opacity(0.8)
            .accessibilityLabel("Fast mode on")
        }
        if let window { Text(window).textStyle(.xs, .medium) }
      }
      .foregroundStyle(lit ? Theme.foreground : Theme.mutedForeground)
    }
  }
}

/// The round send, queue, steer or stop button (ComposerPrimaryActions.tsx).
struct ComposerSendStyle: ButtonStyle {
  var stop = false
  var size: CGFloat = 32

  func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, stop: stop, size: size) }

  private struct Look: View {
    let configuration: Configuration
    let stop: Bool
    let size: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
      let fill =
        stop ? Theme.destructive.opacity(hovering && enabled ? 1 : 0.9)
        : !enabled ? Theme.foreground.opacity(0.12) : hovering ? Theme.messageActionHover : Theme.messageAction
      let side = Zoom.px(size)
      configuration.label
        .foregroundStyle(stop ? .white : enabled ? Theme.messageActionForeground : Theme.mutedForeground)
        .frame(width: side, height: side)
        .background {
          Circle().fill(fill)
            .shadow(color: enabled && !configuration.isPressed ? (stop ? Theme.destructive : Theme.messageAction).opacity(0.24) : .clear, radius: 1, y: 1)
          if enabled {
            Color.clear.insetLine(configuration.isPressed ? .black.opacity(0.08) : .white.opacity(0.16), radius: side / 2)
          }
        }
        .opacity(stop && !enabled ? 0.64 : 1)
        .scaleEffect(hovering && enabled && !stop ? 1.05 : 1)
        .contentShape(Circle())
        .onHover { hovering = $0 }
    }
  }
}

/// The web's own arrow, a little heavier than the icon set's.
struct ComposerSendArrow: View {
  var body: some View {
    ComposerArrowShape()
      .stroke(style: StrokeStyle(lineWidth: Zoom.px(1.8), lineCap: .round, lineJoin: .round))
      .frame(width: Zoom.px(14), height: Zoom.px(14))
  }
}

private struct ComposerArrowShape: Shape {
  func path(in rect: CGRect) -> Path {
    let unit = rect.width / 14
    return Path { path in
      path.move(to: CGPoint(x: 7 * unit, y: 11.5 * unit))
      path.addLine(to: CGPoint(x: 7 * unit, y: 2.5 * unit))
      path.move(to: CGPoint(x: 3 * unit, y: 6.5 * unit))
      path.addLine(to: CGPoint(x: 7 * unit, y: 2.5 * unit))
      path.addLine(to: CGPoint(x: 11 * unit, y: 6.5 * unit))
    }
  }
}

/// ComposerAttachmentStrip.tsx: a picked image as a tile that opens large, any other file as a chip.
struct ComposerAttachments: View {
  @Binding var images: [ImageDraft]
  @State private var shown: ImageDraft?

  var body: some View {
    let (pictures, files) = (images.filter(\.isImage), images.filter { !$0.isImage })
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      if !pictures.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: Zoom.px(8)) {
            ForEach(pictures) { image in
              PictureTile(draft: image, open: { shown = image }) { images.removeAll { $0.id == image.id } }
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      }
      ForEach(files) { file in
        HStack(spacing: Zoom.px(6)) {
          FileTypeIcon(path: file.name, size: 14)
          Text(file.name).foregroundStyle(Theme.foreground)
          Text(file.byteCount.formatted(.byteCount(style: .file))).foregroundStyle(Theme.mutedForeground)
          WebButton(icon: .x, label: "Remove \(file.name)", variant: .ghostMuted, size: .iconMicro) { images.removeAll { $0.id == file.id } }
        }
        .textStyle(.xs).lineLimit(1)
        .padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(2))
        .frame(height: Zoom.px(24))
        .box(.clear, border: Theme.border, radius: Zoom.px(6))
      }
    }
    .webMediaDialog(isPresented: $shown.present()) {
      if let shown, let image = NSImage(data: shown.data) {
        Image(nsImage: image).resizable().scaledToFit()
          .frame(maxWidth: image.size.width, maxHeight: image.size.height)
          .accessibilityLabel(shown.name)
      }
    }
  }
}

private struct PictureTile: View {
  let draft: ImageDraft
  let open: () -> Void
  let remove: () -> Void
  @State private var thumbnail: NSImage?

  var body: some View {
    let side = Zoom.px(64)
    Button(action: open) {
      ZStack {
        Theme.background
        if let thumbnail {
          Image(nsImage: thumbnail).resizable().scaledToFill()
        } else {
          Icon(.image, size: 16).foregroundStyle(Theme.mutedForeground)
        }
      }
      .frame(width: side, height: side)
      .clipShape(rounded(Theme.Radius.lg))
      .overlay { rounded(Theme.Radius.lg).strokeBorder(Theme.border.opacity(0.8), lineWidth: Theme.borderWidth) }
    }
    .buttonStyle(.webBare)
    .disabled(draft.data.isEmpty)
    .accessibilityLabel("Preview \(draft.name)")
    .overlay(alignment: .topTrailing) {
      WebButton(icon: .x, label: "Remove \(draft.name)", variant: .mediaClose, size: .iconXs, action: remove).padding(Zoom.px(4))
    }
    .task(id: draft.id) { thumbnail = Self.thumbnail(draft.data) }
  }

  /// Decodes a small thumbnail once instead of the full image on every render.
  private static func thumbnail(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 256,
        ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: .zero)
  }
}
