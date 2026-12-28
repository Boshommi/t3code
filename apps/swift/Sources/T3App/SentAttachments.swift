import AppKit
import SwiftUI
import T3Core
import T3Net

/// A sent message's attachments: images over the bubble, files as cards when the message has
/// no text of its own, else as chips.
struct SentAttachments: View {
  let attachments: [AttachmentRef]
  let asCards: Bool
  @State private var showingAll = false
  private static let limit = 4

  var body: some View {
    let images = attachments.filter(\.isImage)
    let files = attachments.filter { !$0.isImage }
    let shown = showingAll ? files : Array(files.prefix(Self.limit))
    VStack(alignment: .trailing, spacing: Zoom.px(6)) {
      if let only = images.first, images.count == 1 {
        SentImage(attachment: only, maxSize: CGSize(width: Zoom.px(320), height: Zoom.px(192)), open: { FileLinks.open(only) })
      } else if !images.isEmpty {
        // A fixed grid, so an image that loads never moves the text.
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Zoom.px(157)), spacing: Zoom.px(6)), count: 2), spacing: Zoom.px(6)) {
          ForEach(images) { image in SentImage(attachment: image, maxSize: nil, open: { FileLinks.open(image) }) }
        }
        .fixedSize()
      }
      ForEach(shown) { file in
        Button { FileLinks.open(file) } label: {
          if asCards { FileCard(attachment: file) } else { chip(file) }
        }
        .buttonStyle(.plain)
        .rowHelp("Preview \(file.name)")
      }
      if files.count > shown.count { Button("Show \(files.count - shown.count) more") { showingAll = true }.buttonStyle(.link) }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
  }

  private func chip(_ file: AttachmentRef) -> some View {
    Label(file.pasted ? "Pasted text" : file.name, systemImage: "doc").font(Theme.Text.xs).lineLimit(1)
      .padding(Zoom.px(6)).background(Theme.muted, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
  }
}

private struct SentImage: View {
  let attachment: AttachmentRef
  /// Nil in a grid, whose cells are all one size.
  let maxSize: CGSize?
  let open: () -> Void
  @Environment(\.rpcConnection) private var connection
  @State private var image: NSImage?

  var body: some View {
    Button(action: open) {
      if let image, let maxSize {
        let scale = min(1, maxSize.width / max(image.size.width, 1), maxSize.height / max(image.size.height, 1))
        Image(nsImage: image).resizable().frame(width: image.size.width * scale, height: image.size.height * scale)
      } else {
        Rectangle().fill(.quaternary)
          .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
          .frame(width: maxSize == nil ? Zoom.px(157) : Zoom.px(192), height: maxSize?.height ?? Zoom.px(118))
      }
    }
    .buttonStyle(.plain)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.lg))
    .rowHelp(attachment.name)
    .accessibilityLabel("Preview \(attachment.name)")
    .task {
      guard image == nil, let connection else { return }
      image = await AttachmentImages.image(
        id: attachment.id, name: attachment.name, mimeType: attachment.mimeType, connection: connection)
    }
  }
}

private struct FileCard: View {
  let attachment: AttachmentRef

  private var detail: String {
    let type = attachment.pasted ? "" : (attachment.name as NSString).pathExtension.uppercased()
    let size = attachment.sizeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    return [type.isEmpty ? nil : type, size].compactMap { $0 }.joined(separator: " · ")
  }

  var body: some View {
    HStack(spacing: Zoom.px(10)) {
      Image(systemName: attachment.pasted ? "doc.plaintext" : "doc").font(.scaled(18)).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 2) {
        Text(attachment.pasted ? "Pasted text" : attachment.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
        if !detail.isEmpty { Text(detail).font(Theme.Text.xs).foregroundStyle(Theme.mutedForeground) }
      }
      Spacer(minLength: 0)
    }
    .font(Theme.Text.sm)
    .padding(Zoom.px(10))
    .frame(width: Zoom.px(256))
    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.lg).strokeBorder(Theme.border) }
    .contentShape(Rectangle())
  }
}
