import SwiftUI
import T3Core

/// PullRequestArtifactsTab.tsx: what the host's workflows attached to the head commit.
struct PullRequestArtifactsTab: View {
  let model: PullRequestModel
  @State private var result: JSON?
  @State private var page = 1
  @State private var expanded: Int?
  @State private var error: String?
  @State private var attempt = 0

  var body: some View {
    let items = result?["items"]?.array ?? []
    Group {
      if result == nil, error == nil {
        WebSpinner(size: 20, color: Theme.mutedForeground).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if error == nil, items.isEmpty, page == 1 {
        WebEmpty("No artifacts for this revision", icon: .packageOpen, size: .compact).frame(maxHeight: .infinity, alignment: .top)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if let error {
              WebEmpty("Could not load artifacts", icon: .packageOpen, description: error, size: .compact) {
                WebButton("Retry", icon: .refreshCw, variant: .outline, size: .sm) { attempt += 1 }
              }
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in row(item) }
            if page > 1 || result?["hasNextPage"]?.bool == true {
              HStack {
                WebButton("Previous", variant: .outline, size: .xs) { page -= 1 }.disabled(page == 1)
                Spacer(minLength: 0)
                WebButton("Next", variant: .outline, size: .xs) { page += 1 }.disabled(result?["hasNextPage"]?.bool != true)
              }
              .padding(.vertical, Zoom.px(12))
            }
          }
          .padding(.horizontal, Zoom.px(16)).padding(.bottom, Zoom.px(80))
        }
        .id(page)
      }
    }
    .task(id: "\(page)|\(attempt)|\(model.detail?["headSha"]?.string ?? "")") {
      do {
        result = try await model.connection.pullRequests("artifacts", model.ref.artifacts(page: page, head: model.detail?["headSha"]?.string))
        error = nil
      } catch {
        if !Task.isCancelled { self.error = PullRequestModel.message(error) }
      }
    }
  }

  private func row(_ item: JSON) -> some View {
    let number = item["number"]?.int
    let markdown = item["markdown"]?.string
    let isOpen = markdown != nil && expanded == number
    let host = { PullRequestLook.open("\(model.detail?["url"]?.string ?? "")/artifacts/\(number ?? 0)") }
    return VStack(alignment: .leading, spacing: 0) {
      PullRequestHovering { hovering in
        Button { if markdown == nil { host() } else { expanded = isOpen ? nil : number } } label: {
          HStack(spacing: Zoom.px(12)) {
            Icon(item["htmlUpdatedAt"]?.string == nil ? .fileText : .codeXml, size: 16).foregroundStyle(Theme.mutedForeground)
            VStack(alignment: .leading, spacing: 0) {
              Text(item["name"]?.string ?? "").textStyle(.sm, .medium).foregroundStyle(Theme.foreground)
              HStack(spacing: Zoom.px(8)) {
                if let author = item["author"]?.string { Text("@\(author)").lineLimit(1) }
                if let sha = item["commitSha"]?.string { Text(sha.prefix(7)).textStyle(.xs, mono: true) }
              }
              .textStyle(.xs).foregroundStyle(Theme.mutedForeground)
            }
            Spacer(minLength: 0)
            if markdown == nil {
              Icon(.externalLink, size: 14).foregroundStyle(Theme.mutedForeground)
            } else {
              Icon(.chevronRight, size: 16).foregroundStyle(Theme.mutedForeground).rotationEffect(.degrees(isOpen ? 90 : 0))
            }
          }
          .padding(.horizontal, Zoom.px(8)).padding(.vertical, Zoom.px(10))
          .background(hovering ? Theme.accent.opacity(0.5) : .clear, in: rounded(Theme.Radius.md))
          .contentShape(Rectangle())
        }
        .buttonStyle(.webBare)
      }
      if isOpen, let markdown {
        MarkdownView(text: markdown).textSelection(.enabled).padding(Zoom.px(8)).frame(maxWidth: .infinity, alignment: .leading)
        PullRequestHovering { hovering in
          Button(action: host) {
            HStack(spacing: Zoom.px(4)) {
              Text(PullRequestLook.openOnHost(model.detail?["provider"]?.string))
              Icon(.externalLink, size: 14)
            }
            .textStyle(.xs).foregroundStyle(hovering ? Theme.foreground : Theme.mutedForeground)
            .padding(Zoom.px(8))
          }
          .buttonStyle(.webBare)
        }
      }
    }
    .padding(.vertical, Zoom.px(4))
    .overlay(alignment: .bottom) { Theme.border.opacity(0.6).frame(height: Theme.borderWidth) }
  }
}
