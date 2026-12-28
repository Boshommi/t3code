import SwiftUI
import T3Core

/// Appearance → "Sidebar thread rows" (SidebarRowLayoutRow.tsx): what each row shows, and where.
struct SidebarRowsSettingRow: View {
  private let rows = SidebarRows.shared
  @State private var customizing = false

  var body: some View {
    SettingsRow(
      "Sidebar thread rows", description: "Choose what sidebar thread cards show, and where.",
      reset: rows.layout == .standard ? nil : { rows.set([:]) }
    ) {
      WebButton("Customize", variant: .outline, size: .sm, fill: true) { customizing = true }.frame(width: Zoom.px(160))
    }
    .onAppear { if Debug.settingsSheet("sidebar-rows") { customizing = true } }
    .webDialog(isPresented: $customizing, width: 768) { SidebarRowEditor() }
  }
}
