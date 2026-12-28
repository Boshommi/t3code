import SwiftUI
import T3Core

/// Side chats of a thread (useSideChat.ts): hidden forks that never interrupt it.
struct SideChatsView: View {
  let thread: ThreadModel
  let chats: [JSON]
  let openThread: (String) -> Void
  @State private var question = ""
  @State private var starting = false

  private var text: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(alignment: .leading, spacing: Zoom.px(8)) {
      Text("Side chats").font(.ui(.headline))
      if chats.isEmpty {
        Text("Ask something about this thread without interrupting it.").foregroundStyle(.secondary)
      }
      ForEach(chats, id: \.id) { chat in
        HStack {
          Button(chat["title"]?.string ?? "Side chat") { chat.id.map(openThread) }.buttonStyle(.link).lineLimit(1)
          Spacer()
          Button("Delete", role: .destructive) { if let id = chat.id { Task { await thread.deleteSideChat(id) } } }
            .buttonStyle(.borderless).font(.ui(.caption))
        }
      }
      HStack {
        TextField("Ask in a new side chat", text: $question).textFieldStyle(.roundedBorder).onSubmit(ask)
        Button("Ask", action: ask).disabled(text.isEmpty || starting)
      }
      if let error = thread.error { Text(error).font(.ui(.caption)).foregroundStyle(Theme.error) }
    }
    .padding(Zoom.px(12))
    .frame(width: Zoom.px(360))
  }

  private func ask() {
    let message = text
    guard !message.isEmpty, !starting else { return }
    starting = true
    Task {
      let started = await thread.startSideChat(message)
      starting = false
      guard let started else { return }
      question = ""
      openThread(started)
    }
  }
}
