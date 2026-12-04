import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import T3Core
import T3Net

/// Settings → Connections: devices with access and open pairing links
/// (`subscribeAuthAccess`), revoking either, and minting a new pairing link.
struct ConnectionsSettingsView: View {
  let model: AppModel
  @State private var links: [JSON] = []
  @State private var clients: [JSON] = []
  @State private var newLink: (url: String, expires: String)?
  @State private var label = ""
  @State private var error: String?

  var body: some View {
    Form {
      Section("Pair a device") {
        HStack {
          TextField("Label (optional)", text: $label)
          Button("Create pairing link") { Task { await create() } }
        }
        if let newLink {
          HStack(alignment: .top, spacing: 12) {
            if let qr = Self.qr(newLink.url) {
              Image(nsImage: qr).interpolation(.none).resizable().frame(width: 128, height: 128)
            }
            VStack(alignment: .leading, spacing: 6) {
              Text(newLink.url).font(.caption.monospaced()).textSelection(.enabled)
              Text("One use, expires \(newLink.expires.prefix(16))").font(.caption).foregroundStyle(.secondary)
              Button("Copy link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(newLink.url, forType: .string)
              }
            }
          }
        }
      }
      Section("Devices with access") {
        ForEach(clients, id: \.self) { client in
          HStack {
            Circle().fill(client["connected"]?.bool == true ? Color.green : Color.gray).frame(width: 7, height: 7)
            VStack(alignment: .leading) {
              Text(client["client"]?["label"]?.string ?? client["client"]?["deviceType"]?.string ?? "Device")
                + Text(client["current"]?.bool == true ? " (this app)" : "").foregroundStyle(.secondary)
              Text([client["client"]?["os"]?.string, client["client"]?["browser"]?.string, client["method"]?.string]
                .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if client["current"]?.bool != true {
              Button("Revoke", role: .destructive) {
                Task { await post("/api/auth/clients/revoke", ["sessionId": client["sessionId"] ?? .null]) }
              }
            }
          }
        }
      }
      Section("Open pairing links") {
        if links.isEmpty { Text("None").foregroundStyle(.secondary) }
        ForEach(links, id: \.self) { link in
          HStack {
            Text(link["label"]?.string ?? "Pairing link")
            Text("expires \(link["expiresAt"]?.string?.prefix(16) ?? "")").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Revoke", role: .destructive) { Task { await post("/api/auth/pairing-links/revoke", ["id": link["id"] ?? .null]) } }
          }
        }
      }
      if let error { Text(error).foregroundStyle(.red).font(.caption) }
    }
    .formStyle(.grouped)
    .task { await watch() }
  }

  /// state/auth.ts `applyAuthAccessStreamEvent`.
  private func watch() async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await events in connection.stream("subscribeAuthAccess", payload: [:]) {
        for event in events {
          let payload = event["payload"] ?? .null
          switch event["type"]?.string {
          case "snapshot":
            links = payload["pairingLinks"]?.array ?? []
            clients = payload["clientSessions"]?.array ?? []
          case "pairingLinkUpserted": links = links.filter { $0.id != payload.id } + [payload]
          case "pairingLinkRemoved": links.removeAll { $0.id == payload.id }
          case "clientUpserted": clients = clients.filter { $0["sessionId"] != payload["sessionId"] } + [payload]
          case "clientRemoved": clients.removeAll { $0["sessionId"] == payload["sessionId"] }
          default: break
          }
        }
      }
    } catch {
      self.error = "\(error)"
    }
  }

  private func create() async {
    guard let connection = model.viewConnection else { return }
    let trimmed = label.trimmingCharacters(in: .whitespaces)
    do {
      let result = try await connection.post("/api/auth/pairing-token", body: trimmed.isEmpty ? [:] : ["label": .string(trimmed)])
      guard let credential = result["credential"]?.string else { return }
      var base = connection.server.httpBase.absoluteString
      if base.hasSuffix("/") { base.removeLast() }
      newLink = ("\(base)/pair#token=\(credential)", result["expiresAt"]?.string ?? "")
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }

  private func post(_ path: String, _ body: [String: JSON]) async {
    guard let connection = model.viewConnection else { return }
    do {
      _ = try await connection.post(path, body: .object(body))
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }

  static func qr(_ text: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
    let rep = NSCIImageRep(ciImage: output)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}

/// Settings → Storage: database size and worktree / attachment cleanup.
struct StorageSettingsView: View {
  let model: AppModel
  @State private var database: JSON = .null
  @State private var report: JSON = .null
  @State private var running = false
  @State private var error: String?

  var body: some View {
    Form {
      Section("Database") {
        LabeledContent("Size", value: Self.bytes(database["databaseBytes"]?.number))
        LabeledContent("Reclaimable", value: Self.bytes(database["reclaimableBytes"]?.number))
        if database["incrementalVacuumEnabled"]?.bool == false, let command = database["compactCommand"]?.string {
          Text("To reclaim space, run on the host: \(command)").font(.caption).textSelection(.enabled)
        }
      }
      Section("Cleanup") {
        if !report.isNull {
          let counts = report["counts"] ?? .null
          Text("Last cleanup (\(report["trigger"]?.string ?? "")) \(report["finishedAt"]?.string?.prefix(16) ?? ""): removed \(Int(counts["removed"]?.number ?? 0)), kept \(Int(counts["kept"]?.number ?? 0)), failed \(Int(counts["failed"]?.number ?? 0)), freed \(Self.bytes(report["bytesFreed"]?.number))")
            .font(.callout)
        }
        Button(running ? "Cleaning up…" : "Clean up now") { Task { await run() } }.disabled(running)
      }
      if let error { Text(error).foregroundStyle(.red).font(.caption) }
    }
    .formStyle(.grouped)
    .task { await follow("server.getDatabaseStorage") { database = $0 } }
    .task { await follow("server.getStorageCleanupReport") { report = $0 } }
  }

  static func bytes(_ value: Double?) -> String {
    value.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—"
  }

  /// Both are streams in the contract: the latest value, then updates.
  private func follow(_ method: String, into apply: @escaping (JSON) -> Void) async {
    guard let connection = model.viewConnection else { return }
    do {
      for try await values in connection.stream(method, payload: [:]) {
        if let last = values.last { apply(last) }
      }
    } catch {}
  }

  private func run() async {
    guard let connection = model.viewConnection else { return }
    running = true
    defer { running = false }
    do {
      report = try await connection.call("server.runStorageCleanup", payload: [:])
      error = nil
    } catch {
      self.error = "\(error)"
    }
  }
}

/// Settings → Appearance: follow the system or force light / dark.
struct AppearanceSettingsView: View {
  @AppStorage("appearance") private var appearance = "system"

  var body: some View {
    Form {
      Picker("Appearance", selection: $appearance) {
        Text("System").tag("system")
        Text("Light").tag("light")
        Text("Dark").tag("dark")
      }
      .pickerStyle(.radioGroup)
      .onChange(of: appearance) { _, value in Self.apply(value) }
    }
    .formStyle(.grouped)
  }

  static func apply(_ value: String) {
    NSApplication.shared.appearance =
      value == "light" ? NSAppearance(named: .aqua) : value == "dark" ? NSAppearance(named: .darkAqua) : nil
  }
}
