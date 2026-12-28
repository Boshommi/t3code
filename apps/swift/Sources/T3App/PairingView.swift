import AppKit
import SwiftUI
import T3Core

/// What the window holds before it has a server: the splash, or why there is none and how to get one.
struct FirstScreen: View {
  let state: AppState
  @State private var starting = Date()

  /// Saved servers and this Mac's own are still on their way.
  private var connecting: Bool {
    if state.pairing { return true }
    switch state.localBackend.phase {
    case .starting, .ready: return true
    case .failed: return false
    case .off: return LocalBackend.enabled && Debug.environment["T3_PAIRING_URL"] == nil
    }
  }

  var body: some View {
    Group {
      if connecting {
        BootSplash(since: starting, upgrade: state.localBackend.upgrade)
      } else if case .failed(let reason) = state.localBackend.phase {
        StartupRecovery(state: state, reason: reason)
      } else {
        empty
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.background)
    .font(Theme.Text.sm)
    .onChange(of: connecting) { _, on in if on { starting = Date() } }
  }

  /// HostedEmptyState.tsx with the local environment off.
  private var empty: some View {
    WebEmpty("This computer is off", description: state.pairingError ?? "Turn it back on, or connect a different computer.") {
      HStack(spacing: Zoom.px(8)) {
        WebButton("Turn on", size: .sm) {
          UserDefaults.standard.set(true, forKey: LocalBackend.Key.enabled)
          state.localBackend.start()
        }
        WebButton("Add environment", icon: .plus, variant: .outline, size: .sm) {
          NotificationCenter.default.post(name: .addServer, object: nil)
        }
        WebButton("T3 Connect", variant: .outline, size: .sm) { NotificationCenter.default.post(name: .showT3Connect, object: nil) }
      }
    }
  }
}

/// index.html `#boot-shell`: the logo, and after five seconds what it waits for.
private struct BootSplash: View {
  let since: Date
  let upgrade: DatabaseUpgrade?
  @State private var step = (key: "", since: Date())

  var body: some View {
    Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).accessibilityLabel("T3 Code")
      // A Mac icon's artwork leaves a margin the web's logo does not have.
      .frame(width: Zoom.px(64) * 1024 / 826, height: Zoom.px(64) * 1024 / 826)
      .frame(width: Zoom.px(96), height: Zoom.px(96))
      .overlay(alignment: .top) {
        TimelineView(.periodic(from: since, by: 1)) { tick in
          progress(tick.date).frame(width: Zoom.px(280)).fixedSize(horizontal: false, vertical: true)
        }
        .offset(y: Zoom.px(104))
      }
      .onChange(of: upgrade?.current) { step = ("\(upgrade?.current ?? 0)", Date()) }
      .onAppear { step.since = since }
  }

  @ViewBuilder private func progress(_ now: Date) -> some View {
    if let upgrade {
      let elapsed = now.timeIntervalSince(step.since)
      VStack(spacing: Zoom.px(8)) {
        Text("Finishing update").fontWeight(.medium)
        if let current = upgrade.current, let total = upgrade.total, total > 0 {
          bar(done: Double(current - 1) / Double(total), step: Double(current) / Double(total))
          Text("Step \(current) of \(total)" + (elapsed >= 3 ? " · \(Self.clock(elapsed))" : "")).monospacedDigit().opacity(0.6)
        }
        if upgrade.long || elapsed >= 15 {
          Text("This step can take a while with a lot of chat history. T3 Code opens when it's done.").font(.scaled(12)).opacity(0.6)
        }
      }
      .font(.scaled(13)).multilineTextAlignment(.center)
    } else if now.timeIntervalSince(since) >= 5 {
      Text("Connecting to environment · \(Self.clock(now.timeIntervalSince(since)))").font(.scaled(13)).monospacedDigit().opacity(0.6)
    }
  }

  private func bar(done: Double, step: Double) -> some View {
    GeometryReader { box in
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.foreground.opacity(0.12))
        Capsule().fill(Theme.foreground.opacity(0.3)).frame(width: box.size.width * step)
        Capsule().fill(Theme.foreground).frame(width: box.size.width * done)
      }
    }
    .frame(height: Zoom.px(4)).accessibilityHidden(true)
  }

  static func clock(_ seconds: TimeInterval) -> String {
    let seconds = max(0, Int(seconds))
    return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
  }
}

/// DesktopStartupRecovery.ts, in the app's own window.
private struct StartupRecovery: View {
  let state: AppState
  let reason: String

  var body: some View {
    ScrollView {
      StandalonePage("T3 Code could not start", description: reason) {
        HStack(spacing: Zoom.px(8)) {
          WebButton("Try again", size: .sm) { state.localBackend.restart() }
          WebButton("Copy details", variant: .outline, size: .sm) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("T3 Code could not start.\n\(reason)\nLog: \(state.localBackend.logPath)", forType: .string)
          }
          WebButton("Add environment", icon: .plus, variant: .outline, size: .sm) {
            NotificationCenter.default.post(name: .addServer, object: nil)
          }
          WebButton("T3 Connect", variant: .outline, size: .sm) { NotificationCenter.default.post(name: .showT3Connect, object: nil) }
        }
        LocalServerSettingsView(backend: state.localBackend)
      }
      .frame(maxWidth: .infinity).padding(.vertical, Zoom.px(40))
    }
    .defaultScrollAnchor(.center)
  }
}

/// `StandalonePage` with its header: a card in the middle of the window.
struct StandalonePage<Content: View>: View {
  let title: String
  let description: String
  let content: Content

  init(_ title: String, description: String, @ViewBuilder content: () -> Content) {
    (self.title, self.description, self.content) = (title, description, content())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Zoom.px(6)) {
        BrandIcon(.t3Wordmark, size: 20).foregroundStyle(Theme.foreground).frame(height: Zoom.px(12))
        Text("Code").textStyle(.lg, .medium).tracking(Zoom.px(-0.45)).foregroundStyle(Theme.mutedForeground)
      }
      .accessibilityElement(children: .ignore).accessibilityLabel("T3 Code")
      Text(title).textStyle(.xl.leading(25), .semibold).foregroundStyle(Theme.foreground).padding(.top, Zoom.px(24))
        .accessibilityAddTraits(.isHeader)
      Text(description).textStyle(.sm).foregroundStyle(Theme.mutedForeground).textSelection(.enabled).padding(.top, Zoom.px(8))
      VStack(alignment: .leading, spacing: Zoom.px(24)) { content }.padding(.top, Zoom.px(24))
    }
    .padding(Zoom.px(24)).padding(Theme.borderWidth)
    .frame(maxWidth: Zoom.px(576), alignment: .leading)
    .glass(.dialog, radius: Theme.Radius.xl2)
    .padding(.horizontal, Zoom.px(24))
  }
}
