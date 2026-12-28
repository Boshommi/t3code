import SwiftUI

/// `SidebarMenuButton size="icon"`: a muted glyph on a hover surface.
struct SidebarIconButton: View {
  let label: String
  var size: CGFloat = 32
  let icon: Lucide
  var glyphSize: CGFloat = 16
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Icon(icon, size: glyphSize)
        .foregroundStyle(hovered ? Theme.InSidebar.foreground : SidebarTone.control)
        .frame(width: Zoom.px(size), height: Zoom.px(size))
        .background(hovered ? Theme.InSidebar.sidebarRowHover : .clear, in: rounded(Zoom.px(8)))
        .contentShape(Rectangle())
    }
    .buttonStyle(BareButtonStyle())
    .onHover { hovered = $0 }
    .webTooltip(label, describes: false)
    .accessibilityLabel(label)
  }
}
