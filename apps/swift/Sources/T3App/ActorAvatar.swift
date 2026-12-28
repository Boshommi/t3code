import SwiftUI
import T3Core

/// `PullRequestActorAvatar`: a tracker account's picture, else its first letter. `size` is in CSS px.
struct ActorAvatar: View {
  let actor: JSON?
  var size: CGFloat = 16
  /// `ring-1 ring-background`, where avatars overlap.
  var ringed = false
  @State private var loaded: NSImage?

  var body: some View {
    let url = actor?["avatarUrl"]?.string.flatMap(URL.init(string:))
    let image = loaded ?? url.flatMap(ActorAvatars.held)
    ZStack {
      Circle().fill(Theme.muted)
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFill().clipShape(Circle())
      } else {
        Text((actor?["login"]?.string ?? "ghost").prefix(1).uppercased())
          .font(TextStyle.xs3.font(.medium)).foregroundStyle(Theme.mutedForeground).fixedSize()
      }
    }
    .frame(width: Zoom.px(size), height: Zoom.px(size))
    .background { if ringed { Circle().fill(Theme.background).padding(-Theme.borderWidth) } }
    .accessibilityHidden(true)
    .task(id: url) {
      loaded = nil
      if let url, ActorAvatars.held(url) == nil { loaded = await ActorAvatars.load(url) }
    }
  }
}

@MainActor private enum ActorAvatars {
  private static let images = NSCache<NSURL, NSImage>()
  private static var failed: Set<URL> = []

  static func held(_ url: URL) -> NSImage? { images.object(forKey: url as NSURL) }

  static func load(_ url: URL) async -> NSImage? {
    guard ["https", "http"].contains(url.scheme), !failed.contains(url) else { return nil }
    guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
    guard let image = NSImage(data: data) else {
      failed.insert(url)
      return nil
    }
    images.setObject(image, forKey: url as NSURL)
    return image
  }
}

/// `PullRequestActorLabel`: the avatar and the login, with the full name in a tooltip.
struct ActorLabel: View {
  let actor: JSON?
  var tooltip = true

  var body: some View {
    let login = actor?["login"]?.string ?? "ghost"
    let label = HStack(spacing: Zoom.px(6)) {
      ActorAvatar(actor: actor)
      Text(login).textStyle(.xs, .medium).foregroundStyle(Theme.foreground).lineLimit(1)
    }
    if tooltip { label.webTooltip(Self.name(actor), describes: false) } else { label }
  }

  static func name(_ actor: JSON?) -> String {
    let login = actor?["login"]?.string ?? "ghost"
    if let name = actor?["name"]?.string, !name.isEmpty, name != login { return "\(name) (@\(login))" }
    return login
  }
}

/// `RelativeTime`: "5m ago", kept up to date.
struct RelativeTimeText: View {
  let iso: String?
  var prefix = ""

  var body: some View {
    // Its own date is the start of the minute, which would read an hour as 59 minutes.
    TimelineView(.everyMinute) { _ in Text("\(prefix)\(IssueText.ago(iso))").monospacedDigit().lineLimit(1).fixedSize() }
  }
}
