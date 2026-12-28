import AppKit
import ServiceManagement
import SwiftUI

/// Settings for what the desktop shell adds: window capture, quit shortcut,
/// open at login.
struct DesktopShellSettingsSections: View {
  @State private var captureEnabled = SnapShotSettings.enabled
  @State private var modifier = SnapShotSettings.modifier
  @State private var includeText = SnapShotSettings.includeAccessibility
  @State private var sound = SnapShotSettings.playSound
  @State private var quitMode = QuitShortcut.mode
  @State private var openAtLogin = SMAppService.mainApp.status == .enabled
  @State private var screenRecording = SnapShotService.screenRecordingGranted
  @State private var accessibility = SnapShotService.accessibilityGranted
  @State private var loginError: String?

  var body: some View {
    SettingsSection("Window capture") {
      SettingsToggleRow(
        "Capture shortcut",
        description: "Press both \(SnapShotSettings.label(modifier).components(separatedBy: " + ")[0]) keys to capture the window in front and attach it to the composer.",
        isOn: $captureEnabled
      )
      .onChange(of: captureEnabled) { _, value in
        SnapShotSettings.enabled = value
        if value { SnapShotService.requestPermissions() }
        SnapShotService.shared.configure()
      }
      if captureEnabled {
        SettingsRow("Shortcut") {
          Picker("Shortcut", selection: $modifier) {
            ForEach(SnapShotSettings.modifiers, id: \.self) { Text(SnapShotSettings.label($0)).tag($0) }
          }
          .settingsPicker()
          .onChange(of: modifier) { _, value in SnapShotSettings.modifier = value }
        }
        SettingsToggleRow("Include window text", description: "Send the window's accessible text with the image.", isOn: $includeText)
          .onChange(of: includeText) { _, value in SnapShotSettings.includeAccessibility = value }
        SettingsToggleRow("Capture sound", description: "Play a sound when a window is captured.", isOn: $sound)
          .onChange(of: sound) { _, value in SnapShotSettings.playSound = value }
        SettingsRow(
          "Permissions",
          description: "Screen Recording captures the window. Accessibility lets the shortcut work in other apps and reads window text."
        ) {
          HStack(spacing: 8) {
            permission("Screen Recording", screenRecording, pane: "Privacy_ScreenCapture")
            permission("Accessibility", accessibility, pane: "Privacy_Accessibility")
          }
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      screenRecording = SnapShotService.screenRecordingGranted
      accessibility = SnapShotService.accessibilityGranted
      SnapShotService.shared.configure()
    }
    SettingsSection("App") {
      SettingsRow("Quit shortcut", description: "How ⌘Q quits, so a stray press does not close T3 Code.") {
        Picker("Quit shortcut", selection: $quitMode) {
          ForEach(QuitShortcut.modes, id: \.0) { Text($0.1).tag($0.0) }
        }
        .settingsPicker()
        .onChange(of: quitMode) { _, value in QuitShortcut.mode = value }
      }
      SettingsToggleRow("Open at login", description: loginError ?? "Start T3 Code when you log in.", isOn: $openAtLogin)
        .onChange(of: openAtLogin) { _, value in
          do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
          } catch {
            loginError = "macOS refused: \(error.localizedDescription)"
            openAtLogin = SMAppService.mainApp.status == .enabled
          }
        }
    }
  }

  private func permission(_ title: String, _ granted: Bool, pane: String) -> some View {
    Button {
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    } label: {
      Label(title, icon: granted ? .circleCheck : .circleAlert)
    }
    .controlSize(.small)
    .help(granted ? "\(title) is allowed." : "Open System Settings to allow \(title).")
  }
}
