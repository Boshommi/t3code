import SwiftTerm
import SwiftUI
import T3Core
import T3Net

/// A thread's shell (`terminal.attach` / `write` / `resize` / `clear` /
/// `restart` / `close`), emulated by SwiftTerm so full-screen TUIs work.
@MainActor @Observable
final class TerminalModel {
  var status = "starting"
  var error: String?

  /// Raw output since the last snapshot, replayed when a view attaches.
  @ObservationIgnored private var history = ""
  /// The attached emulator; output goes straight to it.
  @ObservationIgnored var sink: ((String) -> Void)? {
    didSet { sink?(Self.reset + history) }
  }
  @ObservationIgnored private let connection: RpcConnection
  @ObservationIgnored private let threadId: String
  @ObservationIgnored private let cwd: String
  @ObservationIgnored private let worktreePath: String?
  @ObservationIgnored let terminalId = "swift-default"
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var size = (cols: 120, rows: 32)
  @ObservationIgnored private var scriptedInput = false

  static let reset = "\u{1b}c"
  static let historyLimit = 1_000_000

  init(connection: RpcConnection, threadId: String, cwd: String, worktreePath: String?) {
    self.connection = connection
    self.threadId = threadId
    self.cwd = cwd
    self.worktreePath = worktreePath
  }

  private var session: [String: JSON] { ["threadId": .string(threadId), "terminalId": .string(terminalId)] }

  private var launch: [String: JSON] {
    var input = session
    input["cwd"] = .string(cwd)
    input["worktreePath"] = worktreePath.map(JSON.string) ?? .null
    input["cols"] = .number(Double(size.cols))
    input["rows"] = .number(Double(size.rows))
    return input
  }

  func start() {
    task?.cancel()
    var input = launch
    input["restartIfNotRunning"] = true
    input["resume"] = true
    task = Task { [weak self, connection] in
      do {
        for try await events in connection.stream("terminal.attach", payload: .object(input)) {
          for event in events { self?.apply(event) }
        }
      } catch {
        self?.error = "\(error)"
      }
    }
  }

  func stop() { task?.cancel() }

  private func apply(_ event: JSON) {
    switch event["type"]?.string {
    case "snapshot", "started", "restarted":
      history = event["snapshot"]?["history"]?.string ?? ""
      sink?(Self.reset + history)
      status = event["snapshot"]?["status"]?.string ?? "running"
      if let input = Debug.environment["T3_TERMINAL_INPUT"], !scriptedInput {
        scriptedInput = true
        Task { try? await Task.sleep(for: .seconds(1)); await write(input.replacingOccurrences(of: "\\r", with: "\r")) }
      }
    case "output":
      let data = event["data"]?.string ?? ""
      history += data
      if history.utf8.count > Self.historyLimit { history = String(history.suffix(Self.historyLimit / 2)) }
      sink?(data)
    case "cleared":
      history = ""
      sink?(Self.reset)
    case "exited":
      status = "exited (\(event["exitCode"]?.number.map { JSON.format($0) } ?? "signal"))"
    case "closed": status = "closed"
    case "activity":
      status = event["hasRunningSubprocess"]?.bool == true ? "running \(event["label"]?.string ?? "")" : "idle"
    case "error": error = event["message"]?.string
    default: return
    }
  }

  func resize(cols: Int, rows: Int) async {
    guard cols >= 20, rows >= 4, (cols, rows) != size else { return }
    size = (cols, rows)
    var input = session
    input["cols"] = .number(Double(cols))
    input["rows"] = .number(Double(rows))
    await call("terminal.resize", input)
  }

  func write(_ data: String) async {
    guard !data.isEmpty else { return }
    var input = session
    input["data"] = .string(data)
    await call("terminal.write", input)
  }

  func clear() async { await call("terminal.clear", session) }

  func restart() async { await call("terminal.restart", launch) }

  func close() async {
    stop()
    await call("terminal.close", session)
  }

  private func call(_ method: String, _ input: [String: JSON]) async {
    do {
      _ = try await connection.call(method, payload: .object(input))
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }
}

struct TerminalPanel: View {
  let model: TerminalModel
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label("Terminal", systemImage: "terminal").font(.caption.bold())
        Text(model.status).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Clear") { Task { await model.clear() } }
        Button("Restart") { Task { await model.restart() } }
        Button { Task { await model.close(); close() } } label: { Image(systemName: "xmark") }.help("Close the shell")
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 8).padding(.vertical, 4)
      .background(.bar)
      EmulatorView(model: model).frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
      if let error = model.error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 8) }
    }
    .frame(height: 260)
    .onAppear { model.start() }
    .onDisappear { model.stop() }
  }
}

/// SwiftTerm's view: keystrokes go to `terminal.write`, size to `terminal.resize`.
struct EmulatorView: NSViewRepresentable {
  let model: TerminalModel

  func makeNSView(context: Context) -> SwiftTerm.TerminalView {
    // A zero frame would start a 1×1 terminal and resize the server's shell to it.
    let view = SwiftTerm.TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 230))
    view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    view.nativeBackgroundColor = .textBackgroundColor
    view.nativeForegroundColor = .textColor
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.terminalDelegate = context.coordinator
    model.sink = { [weak view] text in view?.feed(text: text) }
    return view
  }

  func updateNSView(_ view: SwiftTerm.TerminalView, context: Context) {}

  /// The emulator's intrinsic width would otherwise widen the whole window.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: SwiftTerm.TerminalView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 400, height: proposal.height ?? 230)
  }

  static func dismantleNSView(_ view: SwiftTerm.TerminalView, coordinator: Coordinator) {
    coordinator.model.sink = nil
  }

  func makeCoordinator() -> Coordinator { Coordinator(model: model) }

  final class Coordinator: NSObject, TerminalViewDelegate {
    let model: TerminalModel
    init(model: TerminalModel) { self.model = model }

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
      let text = String(decoding: data, as: UTF8.self)
      let model = model
      Task { @MainActor in await model.write(text) }
    }

    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
      let model = model
      Task { @MainActor in await model.resize(cols: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(String(decoding: content, as: UTF8.self), forType: .string)
    }
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
  }
}
