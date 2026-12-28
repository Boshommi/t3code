import AppKit
import SwiftUI
import T3Core
import T3Net

/// `T3_PR_SAMPLES=<file>` answers every pull request request from a file of invented ones
/// (`harness/pull-request-samples.json`), so scripted checks neither read nor write a real host.
struct PullRequestSamples: Sendable {
  static let shared: PullRequestSamples? = Debug.environment["T3_PR_SAMPLES"].map { path in
    let data = FileManager.default.contents(atPath: path) ?? Data()
    return PullRequestSamples(answers: (try? JSON.parse(data)) ?? .null)
  }
  fileprivate let answers: JSON

  fileprivate func answer(_ method: String, _ payload: JSON) throws -> JSON {
    let number = payload["number"]?.int.map { "\(method)#\($0)" }
    guard let answer = number.flatMap({ answers[$0] }) ?? answers[method] else {
      throw RpcError.failure(["message": "No sample."])
    }
    guard method == "pullRequests.list", let viewers = answer["viewers"] else { return answer }
    let entries = (answer["entries"]?.array ?? []).filter { entry in
      switch payload["involvement"]?.string {
      case "authored": PullRequestRows.authored(entry, viewers: viewers)
      case "reviewing": entry["viewerReviewRequested"]?.bool == true
      default: true
      }
    }
    return answer.setting("entries", .array(entries))
  }
}

extension RpcConnection {
  func pullRequests(_ method: String, _ payload: JSON) async throws -> JSON {
    if let samples = PullRequestSamples.shared { return try samples.answer("pullRequests.\(method)", payload) }
    return try await call("pullRequests.\(method)", payload: payload)
  }

  func pullRequestDiff(_ body: JSON) async throws -> JSON {
    if let samples = PullRequestSamples.shared { return try samples.answer("diff", body) }
    return try await post("/api/pull-requests/diff", body: body)
  }
}

/// Icons, colors and words of pullRequestPresentation.tsx.
enum PullRequestLook {
  static let open = Color.tw("emerald-600", dark: "emerald-300/90")
  static let pending = Color.tw("amber-600", dark: "amber-400/90")

  struct Mark {
    let label: String
    let icon: Lucide
    let color: Color
  }

  static func state(_ state: String?, draft: Bool) -> Mark {
    switch state {
    case "merged": Mark(label: "Merged", icon: .gitMerge, color: .tw("violet-600", dark: "violet-300/90"))
    case "closed": Mark(label: "Closed", icon: .gitPullRequestClosed, color: .tw("red-600", dark: "red-300/90"))
    default:
      draft
        ? Mark(label: "Draft", icon: .gitPullRequestDraft, color: .tw("zinc-500", dark: "zinc-400/80"))
        : Mark(label: "Open", icon: .gitPullRequestArrow, color: open)
    }
  }

  static func state(_ entry: JSON) -> Mark { state(entry["state"]?.string, draft: entry["isDraft"]?.bool == true) }

  /// `resolvePullRequestConflict`.
  static func conflict(_ entry: JSON, evenDraft: Bool = false) -> Mark? {
    guard entry["state"]?.string == "open", entry["mergeability"]?.string == "conflicting", evenDraft || entry["isDraft"]?.bool != true
    else { return nil }
    return Mark(
      label: entry["baseBranch"]?.string.map { "Conflicts with \($0)" } ?? "Has conflicts", icon: .triangleAlert, color: Theme.destructive)
  }

  /// All checks together: passing, failing or pending.
  static func checks(_ state: String) -> Mark {
    switch state {
    case "passing": Mark(label: "All checks have passed", icon: .circleCheck, color: open)
    case "failing": Mark(label: "Some checks were not successful", icon: .circleX, color: Theme.destructive)
    default: Mark(label: "Some checks haven't completed yet", icon: .circleDot, color: pending)
    }
  }

  /// One check. A pending one shows a spinner instead of the icon.
  static func check(_ check: JSON) -> Mark {
    let quiet = Theme.mutedForeground.opacity(0.7)
    switch check["status"]?.string {
    case "action-required":
      let workflow = check["url"]?.string?.contains(/\/actions\/runs\/\d+(\/|$)/) == true
      return Mark(label: workflow ? "Awaiting approval" : "Awaiting action", icon: .circleDot, color: pending)
    case "success": return Mark(label: "Passed", icon: .circleCheck, color: open)
    case "failure": return Mark(label: "Failed", icon: .circleX, color: Theme.destructive)
    case "cancelled": return Mark(label: "Cancelled", icon: .octagonX, color: quiet)
    case "skipped": return Mark(label: "Skipped", icon: .circleSlash, color: quiet)
    case "neutral": return Mark(label: "Neutral", icon: .circleDashed, color: quiet)
    default: return Mark(label: "Running", icon: .loaderCircle, color: .tw("amber-500"))
    }
  }

  static func decision(_ decision: String?) -> Mark? {
    switch decision {
    case "approved": Mark(label: "Approved", icon: .userCheck, color: open)
    case "changes-requested": Mark(label: "Changes requested", icon: .userRoundX, color: .tw("amber-600/90", dark: "amber-400/80"))
    case "review-required": Mark(label: "Awaiting review", icon: .userRound, color: Theme.mutedForeground.opacity(0.6))
    default: nil
    }
  }

  /// A review someone gave.
  static func outcome(_ outcome: String) -> Mark? {
    switch outcome {
    case "approved": Mark(label: "Approved", icon: .circleCheck, color: open)
    case "changes-requested": Mark(label: "Changes requested", icon: .circleX, color: Theme.destructive)
    case "dismissed": Mark(label: "Review dismissed", icon: .circleDashed, color: Theme.mutedForeground.opacity(0.7))
    default: nil
    }
  }

  static func hostName(_ provider: String?) -> String? {
    ["github": "GitHub", "gitlab": "GitLab", "bitbucket": "Bitbucket", "azure-devops": "Azure DevOps", "forgejo": "Forgejo"][provider ?? ""]
  }

  static func logo(_ provider: String?) -> Brand {
    switch provider {
    case "gitlab": .hostGitlab
    case "bitbucket": .hostBitbucket
    case "azure-devops": .hostAzureDevops
    case "forgejo": .hostForgejo
    default: .hostGithub
    }
  }

  static func openOnHost(_ provider: String?) -> String { "Open on \(hostName(provider) ?? "host")" }

  static func open(_ url: String?) {
    if let url = url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(url) }
  }

  @MainActor static func copy(_ text: String, _ message: String) {
    copyToPasteboard(text)
    WebToasts.show(.success, message, description: text)
  }

  /// `summarizePullRequestChecks`.
  static func summary(_ checks: [JSON]) -> String {
    if checks.isEmpty { return "No checks reported" }
    let total = checks.count
    let count = { (statuses: Set<String>) in checks.count { statuses.contains($0["status"]?.string ?? "") } }
    let waiting = checks.filter { $0["status"]?.string == "action-required" }
    let workflows = waiting.count { check($0).label == "Awaiting approval" }
    let others = waiting.count - workflows
    let (failed, pending, passed) = (count(["failure", "cancelled"]), count(["pending"]), count(["success"]))
    if failed > 0 { return "\(failed) of \(total) failing" }
    if workflows > 0, others > 0 { return "\(plural(workflows, "workflow")) and \(plural(others, "check")) awaiting action" }
    if workflows > 0 { return "\(plural(workflows, "workflow")) awaiting approval" }
    if others > 0 { return "\(plural(others, "check")) awaiting action" }
    if pending > 0 { return "\(pending) of \(total) running" }
    return passed == total ? "All checks passed" : "\(passed) of \(total) passing"
  }

  static func plural(_ count: Int, _ noun: String) -> String { "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")" }

  /// `showPullRequestLinkContextMenu`.
  @MainActor @WebMenuBuilder static func linkMenu(_ entry: JSON) -> [WebMenuEntry] {
    let url = entry["url"]?.string ?? ""
    WebMenuItem("Copy link", icon: .copy) { copyToPasteboard(url) }
    WebMenuItem(openOnHost(entry["provider"]?.string)) { open(url) }
  }
}

/// `RelativeTime`: "5h ago", with the full date on hover. A `TimelineView` above it sets the minute.
struct PullRequestTime: View {
  let iso: String?
  /// Without its own tooltip.
  var plain = false
  @Environment(\.pullRequestNow) private var now

  var body: some View {
    let date = iso.flatMap(Sidebar.parse)
    Text(PaletteSearch.relativeTime(date, now: now ?? .now) ?? "")
      .monospacedDigit()
      .lineLimit(1).fixedSize()
      .webTooltip(plain ? nil : date.map { ClientSettings.formatDateTime(Date(timeIntervalSince1970: $0 / 1000)) })
  }
}

extension EnvironmentValues {
  @Entry var pullRequestNow: Date?
}

/// `PullRequestActorAvatar`: the picture, or the login's first letter.
struct PullRequestAvatar: View {
  let actor: JSON?
  var size: CGFloat = 16
  @State private var loaded: NSImage?
  @MainActor private static var cache: [URL: NSImage] = [:]

  private var url: URL? { actor?["avatarUrl"]?.string.flatMap(URL.init(string:)) }

  var body: some View {
    let image = loaded ?? url.flatMap { Self.cache[$0] }
    ZStack {
      Circle().fill(Theme.muted)
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
      } else {
        Text((actor?["login"]?.string ?? "ghost").prefix(1).uppercased()).textStyle(.xs3, .medium)
          .foregroundStyle(Theme.mutedForeground)
      }
    }
    .frame(width: Zoom.px(size), height: Zoom.px(size))
    .clipShape(Circle())
    .accessibilityHidden(true)
    .task(id: url) {
      loaded = nil
      guard let url, Self.cache[url] == nil, let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled else { return }
      loaded = NSImage(data: data)
      Self.cache[url] = loaded
    }
  }
}

struct PullRequestStateBadge: View {
  let state: String?
  let draft: Bool

  var body: some View {
    let mark = PullRequestLook.state(state, draft: draft)
    Icon(mark.icon).foregroundStyle(mark.color).webTooltip(mark.label).accessibilityLabel(mark.label)
  }
}

/// `+148 −37`.
struct PullRequestStat: View {
  let additions: Int
  let deletions: Int

  var body: some View {
    HStack(spacing: Zoom.px(4)) {
      Text(verbatim: "+\(additions.formatted())").foregroundStyle(Theme.diffAdditionForeground)
      Text(verbatim: "-\(deletions.formatted())").foregroundStyle(Theme.diffDeletion)
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(additions) additions, \(deletions) deletions")
  }
}
