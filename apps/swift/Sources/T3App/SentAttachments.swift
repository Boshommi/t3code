import AppKit
import SwiftUI
import T3Core
import T3Net

/// TimelineUserMessageRow.tsx, over the bubble: the images as one shape, then a card per file.
struct SentAttachments: View {
  let attachments: [AttachmentRef]
  /// Whether the message, or its own bubble, continues above and below.
  let joins: (above: Bool, below: Bool)
  @State private var showingAll = false
  @Environment(\.rpcConnection) private var connection
  @State private var problem: String?
  /// Past this many, one fewer shows and the rest fold behind a toggle.
  private static let foldAt = 4

  var body: some View {
    let images = attachments.filter(\.isImage)
    let files = attachments.filter { !$0.isImage }
    let folds = files.count > Self.foldAt
    let shown = folds && !showingAll ? Array(files.prefix(Self.foldAt - 1)) : files
    let shape = corners(top: joins.above, bottom: joins.below || !files.isEmpty)
    VStack(alignment: .trailing, spacing: Zoom.px(4)) {
      if let only = images.first, images.count == 1 {
        LoneImage(attachment: only).mediaEdge(shape)
      } else if !images.isEmpty {
        ImageCollage(images: images).mediaEdge(shape)
      }
      ForEach(shown) { file in
        FileCard(attachment: file, shape: corners(top: false, bottom: joins.below && file == files.last && !folds)) { download(file) }
      }
      if folds {
        WebButton(showingAll ? "Show less" : "Show \(files.count - shown.count) more", variant: .ghostMuted, size: .xs) { showingAll.toggle() }
      }
      if let problem { Text(problem).textStyle(.xs).foregroundStyle(Theme.destructive) }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }

  private func corners(top: Bool, bottom: Bool) -> UnevenRoundedRectangle {
    let round = Theme.Radius.xl2
    return UnevenRoundedRectangle(
      topLeadingRadius: round, bottomLeadingRadius: round, bottomTrailingRadius: bottom ? Theme.Radius.md : round,
      topTrailingRadius: top ? Theme.Radius.md : round, style: .circular)
  }

  private func download(_ file: AttachmentRef) {
    guard let connection else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = file.name
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    problem = nil
    Task {
      do {
        try await AttachmentImages.data(id: file.id, name: file.name, mimeType: file.mimeType, connection: connection).write(to: destination)
      } catch { problem = "Could not download \(file.name)." }
    }
  }
}

extension View {
  /// `MEDIA_EDGE_CLASS_NAME`: a line inside the media, so a dark picture keeps its edge.
  fileprivate func mediaEdge(_ shape: UnevenRoundedRectangle) -> some View { modifier(MediaEdge(shape: shape)) }
}

private struct MediaEdge: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  let shape: UnevenRoundedRectangle

  func body(content: Content) -> some View {
    content.clipShape(shape)
      .overlay { shape.strokeBorder(scheme == .dark ? Color.white.opacity(0.12) : .black.opacity(0.09), lineWidth: 1).allowsHitTesting(false) }
  }
}

/// Its own shape, at most 192 tall and never enlarged; the same height is kept free until it loads.
private struct LoneImage: View {
  let attachment: AttachmentRef

  var body: some View {
    SentImage(attachment: attachment) { image in
      if let image {
        let height = min(image.size.height * Zoom.shared.factor, Zoom.px(192))
        let width = height * image.size.width / max(image.size.height, 1)
        Image(nsImage: image).resizable().scaledToFit()
          .frame(maxWidth: max(width, min(Zoom.px(24), image.size.width)), maxHeight: height)
      } else {
        SentImage<EmptyView>.placeholder(attachment.name).frame(width: Zoom.px(256), height: Zoom.px(192))
      }
    }
  }
}

/// Several images share one 320 wide shape, split by hairlines.
private struct ImageCollage: View {
  @Environment(\.colorScheme) private var scheme
  let images: [AttachmentRef]

  var body: some View {
    let width = Zoom.px(320)
    let half = (width - 1) / 2
    VStack(alignment: .leading, spacing: 1) {
      if images.count == 2 {
        HStack(spacing: 1) { ForEach(images) { cell($0, half, Zoom.px(192)) } }
      } else if images.count == 3 {
        let wide = (width - 1) * 3 / 5
        let row = Zoom.px(96) - 0.5
        HStack(spacing: 1) {
          cell(images[0], wide, 2 * row + 1)
          VStack(spacing: 1) { ForEach(images.dropFirst()) { cell($0, width - 1 - wide, row) } }
        }
      } else {
        ForEach(Array(stride(from: 0, to: images.count, by: 2)), id: \.self) { index in
          HStack(spacing: 1) {
            let alone = index + 1 == images.count
            cell(images[index], alone ? width : half, Zoom.px(96))
            if !alone { cell(images[index + 1], half, Zoom.px(96)) }
          }
        }
      }
    }
    .background(scheme == .dark ? Color.white.opacity(0.12) : .black.opacity(0.09))
  }

  private func cell(_ image: AttachmentRef, _ width: CGFloat, _ height: CGFloat) -> some View {
    SentImage(attachment: image) { loaded in
      Group {
        if let loaded { Image(nsImage: loaded).resizable().scaledToFill() } else { SentImage<EmptyView>.placeholder(image.name) }
      }
      .frame(width: width, height: height).clipped()
    }
    .background(Theme.background)
  }
}

private struct SentImage<Content: View>: View {
  let attachment: AttachmentRef
  @ViewBuilder let content: (NSImage?) -> Content
  @Environment(\.rpcConnection) private var connection
  @State private var image: NSImage?

  var body: some View {
    Button { FileLinks.open(attachment) } label: { content(image).contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .pointerStyle(.zoomIn)
      .accessibilityLabel("Preview \(attachment.name)")
      .task {
        guard image == nil, let connection else { return }
        image = await AttachmentImages.image(
          id: attachment.id, name: attachment.name, mimeType: attachment.mimeType, connection: connection)
      }
  }

  static func placeholder(_ name: String) -> some View {
    Text(name).textStyle(.xs2).foregroundStyle(Theme.mutedForeground.opacity(0.7)).multilineTextAlignment(.center)
      .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(12))
      .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background.opacity(0.7))
  }
}

/// UserFileCard.
private struct FileCard: View {
  let attachment: AttachmentRef
  let shape: UnevenRoundedRectangle
  let download: () -> Void
  @State private var hovered = false

  var body: some View {
    let label = attachment.pasted ? "Pasted text" : attachment.name
    HStack(spacing: Zoom.px(4)) {
      Button { FileLinks.open(attachment) } label: {
        HStack(spacing: Zoom.px(12)) {
          FileTypeIcon(path: attachment.name, size: 16)
            .frame(width: Zoom.px(36), height: Zoom.px(36))
            .background(Theme.background.opacity(0.6), in: rounded(Theme.Radius.lg))
          VStack(alignment: .leading, spacing: 0) {
            Text(label).textStyle(.sm, .medium).underline(hovered).lineLimit(1).truncationMode(.tail)
            Text(detail).textStyle(.xs).monospacedDigit().foregroundStyle(Theme.mutedForeground)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).onHover { hovered = $0 }
      .accessibilityLabel("Preview \(label)")
      WebButton(icon: .download, label: "Download \(label)", variant: .ghostMuted, size: .iconXs, action: download)
    }
    .foregroundStyle(Theme.messageForeground)
    .padding(.vertical, Zoom.px(8)).padding(.leading, Zoom.px(8)).padding(.trailing, Zoom.px(4))
    .frame(width: Zoom.px(256))
    .background(Theme.message, in: shape)
  }

  private var detail: String {
    let size = attachment.sizeBytes.map(Bytes.format)
    if attachment.pasted { return size ?? "" }
    let type = attachment.name.firstMatch(of: /\.([A-Za-z0-9]{1,8})$/).map { $0.1.uppercased() } ?? "File"
    return [type, size].compactMap { $0 }.joined(separator: " · ")
  }
}
