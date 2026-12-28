import AppKit
import SwiftUI
import T3Core
import T3Net

/// `WizardSteps`: numbered steps in one bar, the current one raised.
struct WizardSteps: View {
  let steps: [String]
  let current: Int
  /// What a finished step was answered with.
  var summaries: [String?] = []
  let enabled: (Int) -> Bool
  let pick: (Int) -> Void
  @State private var hovered: Int?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    HStack(spacing: Zoom.px(4)) {
      ForEach(steps.indices, id: \.self) { index in
        let (done, now) = (index < current, index == current)
        Button { pick(index) } label: {
          HStack(spacing: Zoom.px(8)) {
            Group {
              if done { Icon(.check, size: 16) } else { Text("\(index + 1)").textStyle(.sm, .medium) }
            }
            .foregroundStyle(done ? Theme.primaryForeground : now ? Theme.primary : Theme.mutedForeground)
            .frame(width: Zoom.px(20), height: Zoom.px(20))
            .background {
              Circle().fill(done ? Theme.primary : now ? Theme.primary.opacity(0.1) : dark ? .white.opacity(0.05) : Theme.card)
                .overlay {
                  Circle().inset(by: -Theme.borderWidth / 2)
                    .stroke(done ? Theme.primary : now ? Theme.primary.opacity(0.3) : dark ? .white.opacity(0.1) : .black.opacity(0.1), lineWidth: Theme.borderWidth)
                }
            }
            Text(steps[index] + (done ? (summaries[safe: index] ?? nil).map { ": \($0)" } ?? "" : ""))
              .textStyle(.sm, .medium).lineLimit(1).foregroundStyle(now ? Theme.foreground : Theme.mutedForeground)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.horizontal, Zoom.px(10)).padding(.vertical, Zoom.px(8))
          .background {
            if now {
              Color.clear.box(Theme.card, border: dark ? .white.opacity(0.05) : .black.opacity(0.05), radius: Theme.Radius.lg, shadow: dark ? nil : .xs)
            } else if hovered == index, enabled(index) {
              rounded(Theme.Radius.lg).fill(Theme.card)
            }
          }
          .contentShape(rounded(Theme.Radius.lg))
        }
        .buttonStyle(.webBare).disabled(!enabled(index))
        .onHover { hovered = $0 ? index : hovered == index ? nil : hovered }
        .accessibilityLabel("\(steps[index]), step \(index + 1)").accessibilityAddTraits(now ? .isSelected : [])
      }
    }
    .padding(Zoom.px(4))
    .background {
      rounded(Theme.Radius.xl).fill(dark ? .white.opacity(0.04) : Theme.background)
        .overlay { rounded(Theme.Radius.xl).stroke(dark ? .white.opacity(0.05) : .black.opacity(0.05), lineWidth: Theme.borderWidth) }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Setup progress")
  }
}

extension View {
  /// `WizardPanel`: the step's own band across the dialog, inside a `WebDialog` panel.
  func wizardPanel() -> some View { modifier(WizardPanel()) }
}

private struct WizardPanel: ViewModifier {
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let dark = scheme == .dark
    let line = dark ? Color.white.opacity(0.05) : .black.opacity(0.05)
    content
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Zoom.px(24)).padding(.vertical, Zoom.px(20))
      .background { (dark ? Color.white.opacity(0.02) : Theme.background.opacity(0.8)).divider(.top, line).divider(.bottom, line) }
      .padding(.horizontal, -Zoom.px(24)).padding(.top, -Zoom.px(4)).padding(.bottom, -Zoom.px(4))
  }
}

/// The hosts a repository can be published to (packages/source-control-*/shared/definition.ts).
struct PublishHost: Identifiable {
  let id, label, hint: String
  /// Nil asks the server, which knows the checkout's own host.
  let host: String?
  /// The signed-in server's address stands in for `host`.
  var selfHosted = false

  static let all = [
    PublishHost(id: "github", label: "GitHub", hint: "owner/repo", host: "github.com"),
    PublishHost(id: "cursor-origin", label: "Cursor Origin", hint: "owner/repo", host: "origin.cursor.com"),
    PublishHost(id: "gitlab", label: "GitLab", hint: "group/project", host: nil),
    PublishHost(id: "gitcafe", label: "GitCafe", hint: "owner/repo", host: "git.cafe"),
    PublishHost(id: "tanstack-source", label: "TanStack Source", hint: "owner/repo", host: "source.tanstack.com"),
    PublishHost(id: "forgejo", label: "Forgejo / Gitea", hint: "owner/repo", host: "your server", selfHosted: true),
    PublishHost(id: "bitbucket", label: "Bitbucket", hint: "workspace/repository", host: "bitbucket.org"),
    PublishHost(id: "bitbucket-data-center", label: "Bitbucket Data Center", hint: "PROJECT/repository", host: "your server", selfHosted: true),
    PublishHost(id: "azure-devops", label: "Azure DevOps", hint: "project/repository", host: "dev.azure.com"),
  ]
}

/// PublishRepositoryDialog of GitActionsControl.tsx.
struct PublishDialog: View {
  let git: SourceControlModel
  @State private var step = 0
  @State private var discovered: [JSON] = []
  @State private var picked: String?
  @State private var path: String?
  @State private var visibility = "private"
  @State private var advanced = false
  @State private var remote = "origin"
  @State private var transport = "ssh"
  @State private var checkoutHost: String?
  @State private var publishing = false
  @State private var failure: String?
  @State private var result: JSON?
  @FocusState private var typing: Bool
  @Environment(\.webDismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme

  private func found(_ id: String) -> JSON? { discovered.first { $0["kind"]?.string == id } }

  /// Why a host cannot be used yet; nil when it can.
  private func problem(_ host: PublishHost) -> String? {
    guard let item = found(host.id) else { return "Provider status unavailable. Open Settings -> Source control & issues and rescan." }
    if item["status"]?.string != "available" {
      return item["installHint"]?.string ?? "Open Settings -> Source control & issues to configure this provider."
    }
    guard item["auth"]?["status"]?.string == "unauthenticated" else { return nil }
    return item["auth"]?["detail"]?.string
      ?? "\(item["label"]?.string ?? host.label) is not authenticated. Open Settings -> Source control & issues for setup guidance."
  }

  /// Those this server offers, the ready ones first.
  private var hosts: [PublishHost] {
    let offered = AppState.shown?.current?.serverSettings["offeredSourceControlProviders"]
    return PublishHost.all.filter { offered?[$0.id]?.bool ?? ($0.id == "github") }.sorted {
      let (left, right) = (problem($0) == nil, problem($1) == nil)
      return left == right ? $0.label.localizedCompare($1.label) == .orderedAscending : left
    }
  }

  private var host: PublishHost {
    let hosts = hosts
    let own = hosts.first { $0.id == picked }
    return own.flatMap { problem($0) == nil ? $0 : nil } ?? hosts.first { problem($0) == nil } ?? own ?? PublishHost.all[0]
  }

  private var address: String? {
    let host = host
    return (host.selfHosted ? found(host.id)?["auth"]?["host"]?.string : nil) ?? host.host ?? checkoutHost
  }

  private var repository: String { path ?? found(host.id)?["auth"]?["account"]?.string.map { "\($0)/" } ?? "" }

  private var ready: Bool {
    let parts = repository.trimmingCharacters(in: .whitespaces).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    return git.canWrite && problem(host) == nil && !publishing && parts.count == 2
      && parts.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
  }

  var body: some View {
    WebDialog(
      "Publish repository", description: "Pick where to host it, then point us at a repo to push to.", footerStyle: .bare
    ) {
      WizardSteps(
        steps: ["Provider", "Repository", "Summary"], current: step, summaries: [published?.label ?? host.label, result?["repository"]?["nameWithOwner"]?.string],
        enabled: { step != 2 && $0 < 2 && $0 <= step }, pick: { step = $0 }
      )
      .padding(.top, -Zoom.px(8))
      Group {
        switch step {
        case 0: provider
        case 1: target
        default: summary
        }
      }
      .wizardPanel()
    } footer: {
      if step == 2 {
        WebButton("Done") { dismiss() }
      } else {
        WebButton(step == 0 ? "Cancel" : "Back", variant: .outline) { if step == 0 { dismiss() } else { step = 0 } }.disabled(publishing)
        if step == 0 {
          WebButton("Next") {
            step = 1
            typing = true
          }
          .disabled(problem(host) != nil)
        } else {
          WebButton(publishing ? "Publishing..." : "Publish", loading: publishing, action: publish).disabled(!ready)
        }
      }
    }
    .task {
      if let found = try? await git.connection.call("server.discoverSourceControl", payload: [:]) {
        discovered = found["sourceControlProviders"]?.array ?? []
      }
    }
    .task(id: host.id) {
      checkoutHost = nil
      guard host.host == nil else { return }
      let found = try? await git.connection.call(
        "sourceControl.publishHost", payload: ["cwd": .string(git.cwd), "provider": .string(host.id)])
      checkoutHost = found?["host"]?.string
    }
  }

  private func label(_ text: String) -> some View { Text(text).textStyle(.xs, .medium).foregroundStyle(Theme.foreground) }

  private var provider: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      label("Provider")
      LazyVGrid(columns: [GridItem(.flexible(), spacing: Zoom.px(12)), GridItem(.flexible())], spacing: Zoom.px(12)) {
        ForEach(hosts) { host in
          if let problem = problem(host) {
            HStack(spacing: Zoom.px(12)) {
              GitHostIcon(provider: host.id, size: 20)
              Text(host.label).textStyle(.sm, .medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              WebButton("Setup Required", variant: .warningOutline, size: .micro) {
                dismiss()
                NotificationCenter.default.post(name: .showSettings, object: SettingsPage.sourceControl)
              }
              .webTooltip(problem, align: .end)
            }
            .padding(Zoom.px(12))
            .box(
              scheme == .dark ? .white.opacity(0.035) : Theme.background, border: scheme == .dark ? .clear : Theme.border, radius: Theme.Radius.lg
            )
            .opacity(0.64)
          } else {
            PublishCard(selected: self.host.id == host.id, padding: 12) {
              picked = host.id
              path = nil
            } content: {
              GitHostIcon(provider: host.id, size: 20)
              Text(host.label).textStyle(.sm, .medium).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
      }
    }
  }

  private var target: some View {
    VStack(alignment: .leading, spacing: Zoom.px(20)) {
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        label("Repository")
        HStack(spacing: 0) {
          HStack(spacing: Zoom.px(6)) {
            GitHostIcon(provider: host.id, size: 14)
            if let address { Text("\(address)/").textStyle(.xs, mono: true).lineLimit(1).webTooltip(address) }
          }
          .foregroundStyle(Theme.mutedForeground).padding(.horizontal, Zoom.px(10)).frame(maxHeight: .infinity)
          .background(Theme.muted.opacity(0.5)).divider(.trailing, Theme.input).fixedSize(horizontal: true, vertical: false)
          TextField(
            "", text: Binding(get: { repository }, set: { path = $0 }),
            prompt: Text(host.hint).foregroundStyle(Theme.mutedForeground.opacity(0.6))
          )
          .textFieldStyle(.plain).textStyle(.sm, mono: true).padding(.horizontal, Zoom.px(12))
          .focused($typing).onSubmit(publish).disabled(publishing).accessibilityLabel("Repository")
        }
        .frame(height: Zoom.px(36))
        .clipShape(rounded(Theme.Radius.md))
        .box(Theme.background, border: Theme.input, radius: Theme.Radius.md)
        .overlay { if typing { rounded(Theme.Radius.md).strokeBorder(Theme.ring, lineWidth: Zoom.px(2)) } }
      }
      VStack(alignment: .leading, spacing: Zoom.px(8)) {
        label("Visibility")
        HStack(spacing: Zoom.px(12)) {
          visibilityCard("private", "Private", "Only invited people", .lock)
          visibilityCard("public", "Public", "Anyone on the web", .globe)
        }
        .disabled(publishing)
      }
      VStack(alignment: .leading, spacing: Zoom.px(12)) {
        Button { advanced.toggle() } label: {
          HStack(spacing: Zoom.px(4)) {
            Icon(.chevronDown, size: 14).rotationEffect(.degrees(advanced ? 0 : -90))
            Text("Advanced").textStyle(.xs, .medium)
          }
        }
        .buttonStyle(.webInline(.muted)).accessibilityValue(advanced ? "expanded" : "collapsed")
        if advanced {
          HStack(alignment: .top, spacing: Zoom.px(12)) {
            VStack(alignment: .leading, spacing: Zoom.px(6)) {
              label("Remote")
              WebInput("origin", text: $remote) {}.accessibilityLabel("Remote")
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: Zoom.px(6)) {
              label("Protocol")
              WebToggleGroup(selection: $transport, options: [WebOption("ssh", "SSH"), WebOption("https", "HTTPS")])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .disabled(publishing)
        }
      }
      if publishing {
        HStack(spacing: Zoom.px(8)) {
          WebSpinner(size: 14)
          Text("Publishing repository to \(host.label)...")
        }
        .textStyle(.xs).foregroundStyle(Theme.mutedForeground).modifier(PublishNote())
      } else if let failure {
        VStack(alignment: .leading, spacing: Zoom.px(2)) {
          Text("Publish failed").textStyle(.xs, .medium)
          Text(failure).textStyle(.xs).opacity(0.9).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Theme.destructive)
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
        .box(Theme.destructive.opacity(0.1), border: Theme.destructive.opacity(0.4), radius: Theme.Radius.md)
      }
    }
  }

  private func visibilityCard(_ value: String, _ title: String, _ detail: String, _ icon: Lucide) -> some View {
    PublishCard(selected: visibility == value, padding: 10) { visibility = value } content: {
      Icon(icon, size: 16).foregroundStyle(Theme.mutedForeground)
      VStack(alignment: .leading, spacing: 0) {
        Text(title).textStyle(.sm, .medium)
        Text(detail).textStyle(.xs).foregroundStyle(Theme.mutedForeground)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var published: PublishHost? {
    result.flatMap { result in PublishHost.all.first { $0.id == result["repository"]?["provider"]?.string } }
  }

  @ViewBuilder private var summary: some View {
    if let result, let published {
      let pushed = result["status"]?.string == "pushed"
      VStack(spacing: Zoom.px(16)) {
        VStack(spacing: Zoom.px(8)) {
          Icon(.check, size: 16).foregroundStyle(Theme.success).frame(width: Zoom.px(32), height: Zoom.px(32))
            .background(Theme.success.opacity(0.15), in: Circle())
          Text(pushed ? "Repository published" : "Repository created").textStyle(.sm, .semibold)
          Text(
            pushed
              ? "\(result["branch"]?.string ?? "") is now live on \(published.label)."
              : "Remote \"\(result["remoteName"]?.string ?? remote)\" is set up. Make a commit and push it to share your code."
          )
          .textStyle(.xs).foregroundStyle(Theme.mutedForeground).multilineTextAlignment(.center).frame(maxWidth: Zoom.px(320))
        }
        .padding(.vertical, Zoom.px(4)).frame(maxWidth: .infinity)
        HStack(spacing: Zoom.px(8)) {
          GitHostIcon(provider: published.id, size: 14).foregroundStyle(Theme.mutedForeground)
          Text(result["repository"]?["nameWithOwner"]?.string ?? "").textStyle(.xs, mono: true).lineLimit(1)
        }
        .modifier(PublishNote(radius: Theme.Radius.lg))
        Button {
          if let url = result["repository"]?["url"]?.string.flatMap(URL.init) { NSWorkspace.shared.open(url) }
        } label: {
          WebButtonLabel(title: "Open on \(published.label)", variant: .outline, size: .sm).frame(maxWidth: .infinity)
        }
        .buttonStyle(.web(.outline, size: .sm))
      }
    } else {
      Text("Publish result unavailable.").textStyle(.xs).foregroundStyle(Theme.mutedForeground).modifier(PublishNote())
    }
  }

  private func publish() {
    guard ready else { return }
    (publishing, failure) = (true, nil)
    let name = remote.trimmingCharacters(in: .whitespaces)
    var input: [String: JSON] = [
      "cwd": .string(git.cwd), "provider": .string(host.id), "repository": .string(repository.trimmingCharacters(in: .whitespaces)),
      "visibility": .string(visibility), "remoteName": .string(name.isEmpty ? "origin" : name), "protocol": .string(transport),
    ]
    if host.host == nil, let checkoutHost { input["expectedHost"] = .string(checkoutHost) }
    Task {
      do {
        result = try await git.connection.call("sourceControl.publishRepository", payload: .object(input))
        step = 2
        git.refresh()
      } catch {
        failure = SendFailure.describe(error)
      }
      publishing = false
    }
  }
}

private struct PublishNote: ViewModifier {
  var radius = Theme.Radius.md
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
      .box(scheme == .dark ? .white.opacity(0.035) : Theme.muted.opacity(0.4), border: scheme == .dark ? .clear : Theme.input, radius: radius)
  }
}

/// A radio button drawn as a card.
private struct PublishCard<Content: View>: View {
  let selected: Bool
  let padding: CGFloat
  let action: () -> Void
  @ViewBuilder let content: Content
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let dark = scheme == .dark
    Button(action: action) {
      HStack(spacing: Zoom.px(12)) { content }
        .foregroundStyle(Theme.foreground)
        .padding(.horizontal, Zoom.px(12)).padding(.vertical, Zoom.px(padding))
        .box(fill(dark), border: dark ? .clear : selected ? Theme.primary : hovering ? Theme.foreground.opacity(0.2) : Theme.border, radius: Theme.Radius.lg)
        .overlay {
          if selected {
            rounded(Theme.Radius.lg).inset(by: dark ? 0 : Theme.borderWidth)
              .strokeBorder(Theme.primary.opacity(dark ? 0.3 : 0.35), lineWidth: dark ? Theme.borderWidth : Zoom.px(2))
          }
        }
        .contentShape(rounded(Theme.Radius.lg))
    }
    .buttonStyle(.webBare).onHover { hovering = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func fill(_ dark: Bool) -> Color {
    if selected { return dark ? Theme.primary.opacity(0.1) : Theme.background }
    if hovering { return dark ? Theme.accent : Theme.muted.opacity(0.5) }
    return dark ? .white.opacity(0.035) : Theme.background
  }
}
