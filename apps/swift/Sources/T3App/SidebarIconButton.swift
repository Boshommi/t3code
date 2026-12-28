import SwiftUI

/// `SidebarMenuButton size="icon"`: a muted glyph on a hover surface.
struct SidebarIconButton: View {
  let icon: String
  let label: String
  var size: CGFloat = 32
  var glyph: Lucide?
  var glyphSize: CGFloat = 16
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Group {
        if let glyph { Icon(glyph, size: glyphSize) } else { Image(systemName: icon).font(.scaled(14)) }
      }
        .foregroundStyle(hovered ? Theme.InSidebar.foreground : SidebarTone.control)
        .frame(width: Zoom.px(size), height: Zoom.px(size))
        .background(hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: RoundedRectangle(cornerRadius: Zoom.px(8)))
        .contentShape(Rectangle())
    }
    .buttonStyle(BareButtonStyle())
    .onHover { hovered = $0 }
    .help(label)
    .accessibilityLabel(label)
  }
}
