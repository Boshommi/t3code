import AppKit
import SwiftUI
import T3Core

/// Settings → SnapShots (SnapShotSettings.tsx).
struct SnapShotSettingsView: View {
  @AppStorage("snapShot.modifier") private var modifier = "shift"
  /// macOS tells nobody when a permission changes, so they are read again whenever the app comes forward.
  @State private var screenRecording = SnapShotService.screenRecordingGranted
  @State private var accessibility = SnapShotService.accessibilityGranted

  var body: some View {
    let prefs = ClientPrefs.shared
    let enabled = prefs["snapShotEnabled"] == true
    let ready = screenRecording && accessibility
    SettingsSection("SnapShots") {
      SettingsRow("SnapShots", description: "Capture a window and attach it to your current draft.") {
        Text(!enabled ? "Turn this on to set up snapshots." : ready ? "Ready to capture" : "Check capture access in setup")
      } control: {
        if enabled, !ready { WebButton("Continue setup", variant: .outline, size: .sm) { request() } }
        WebSwitch(
          isOn: Binding(
            get: { enabled },
            set: { on in
              prefs["snapShotEnabled"] = .bool(on)
              if on { request() }
              SnapShotService.shared.configure()
            }), label: "SnapShots")
      }
      if enabled {
        SettingsToggleRow(
          "Include app text", description: "Include text and controls when the app makes them available.",
          isOn: prefs.toggle("snapShotIncludeAccessibility"))
        SettingsRow("Capture shortcut", description: "Capture the window you're using without switching apps.") {
          SettingsSelect(
            "Capture shortcut", selection: $modifier, options: SnapShotSettings.modifiers.map { .init($0, SnapShotSettings.label($0)) },
            width: 192)
        }
        SettingsRow("Capture sound", description: "Choose the sound played when capture starts.") { SoundMenu() }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      (screenRecording, accessibility) = (SnapShotService.screenRecordingGranted, SnapShotService.accessibilityGranted)
      SnapShotService.shared.configure()
    }
  }

  private func request() {
    guard !Debug.unseen else { return }
    SnapShotService.requestPermissions()
  }
}

private struct SoundMenu: View {
  var body: some View {
    let prefs = ClientPrefs.shared
    let sounds = SnapShotSettings.sounds
    let chosen = prefs["snapShotPlaySound"] == true ? prefs["snapShotSound"].string ?? "soft-pop" : "off"
    WebMenu(align: .end) {
      WebMenuPicker(
        selection: Binding(
          get: { chosen },
          set: { sound in
            prefs["snapShotPlaySound"] = .bool(sound != "off")
            if sound != "off" { prefs["snapShotSound"] = .string(sound) }
          }),
        options: [.init("off", "Off")] + sounds.map { .init($0.id, $0.label, detail: $0.detail) })
      WebMenuDivider()
      for sound in sounds { WebMenuItem("Play \(sound.label)", icon: .play, staysOpen: true) { SnapShotSettings.play(sound.id) } }
    } label: {
      let sound = sounds.first { $0.id == chosen }
      HStack(spacing: Zoom.px(4)) {
        Text(sound?.label ?? "Off")
        if let detail = sound?.detail { Text(detail).foregroundStyle(Theme.mutedForeground) }
      }
    }
    .buttonStyle(.webSelect(size: .sm)).accessibilityLabel("Capture sound").fixedSize()
  }
}
