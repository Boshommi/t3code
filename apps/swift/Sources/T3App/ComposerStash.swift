import Foundation
import T3Core
import T3Net

/// Saving and restoring a prompt with its attachments and thread links.
/// Restoring copies: the saved prompt stays until it is deleted.
extension PromptStash {
  struct Failure: Error { let message: String }

  struct Restored {
    var prompt = ""
    var images: [ImageDraft] = []
    /// Draft tokens for the prompt's thread links and saved keys.
    var tokens: [String: String] = [:]
    /// Attachments the entry names but does not hold.
    var missing: [String] = []
  }

  /// promptStashStore.ts `MAX_STASH_ENTRIES`: never drop a saved prompt to make room.
  private static let maxEntries = 100

  /// Answers the images that were too large to save. Images travel in the
  /// entry; other files are uploaded and belong to this environment.
  func save(_ prompt: String, images: [ImageDraft], environmentId: String, connection: RpcConnection) async
    -> Result<Set<UUID>, Failure>
  {
    guard entries.count < Self.maxEntries else {
      return .failure(Failure(message: "You have \(Self.maxEntries) saved prompts. Delete one to save another."))
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    do {
      let pictures = images.filter { $0.isImage && $0.uploaded == nil }
      let others = images.filter { !$0.isImage || $0.uploaded != nil }
      let uploads = try await uploadAttachments(others, connection: connection)
      let files = zip(others, uploads).map { file, upload -> JSON in
        [
          "id": .string(file.id.uuidString.lowercased()), "name": .string(file.name), "mimeType": .string(file.mimeType),
          "sizeBytes": .number(Double(file.byteCount)), "attachmentId": upload["id"] ?? .null,
          "environmentId": .string(environmentId),
        ]
      }
      let encoded = await Self.encode(pictures)
      let entry = ComposerPayloads.stashEntry(
        id: UUID().uuidString.lowercased(), createdAt: formatter.string(from: Date()), prompt: prompt, images: encoded,
        files: files, records: ComposerMentions.records(in: prompt), environmentId: environmentId)
      let kept = Set((entry["attachments"]?.array ?? []).compactMap(\.id))
      let dropped = pictures.filter { !kept.contains($0.id.uuidString.lowercased()) }
      if prompt.isEmpty, files.isEmpty, kept.isEmpty { return .failure(Failure(message: "These images are too large to save.")) }
      _ = try await connection.call("promptStash.save", payload: ["entry": entry])
      return .success(Set(dropped.map(\.id)))
    } catch {
      return .failure(Failure(message: "Could not save the prompt: \(SendFailure.describe(error))"))
    }
  }

  @concurrent private static func encode(_ images: [ImageDraft]) async -> [JSON] {
    images.map { image in
      var fields: [String: JSON] = [
        "id": .string(image.id.uuidString.lowercased()), "name": .string(image.name), "mimeType": .string(image.mimeType),
        "sizeBytes": .number(Double(image.data.count)),
        "dataUrl": .string("data:\(image.mimeType);base64,\(image.data.base64EncodedString())"),
      ]
      if let source = image.source { fields["source"] = source }
      return .object(fields)
    }
  }

  func restore(_ id: String, environmentId: String, connection: RpcConnection) async -> Result<Restored, Failure> {
    let entry: JSON
    do {
      entry = try await connection.call("promptStash.get", payload: ["id": .string(id)])
    } catch {
      return .failure(Failure(message: "Could not load the saved prompt: \(SendFailure.describe(error))"))
    }
    let files = entry["files"]?.array ?? []
    if files.contains(where: { $0["environmentId"]?.string != environmentId }) {
      return .failure(Failure(message: "The saved files belong to another environment. Restore this prompt there."))
    }
    if let owner = entry["secretEnvironmentId"]?.string, owner != environmentId {
      return .failure(Failure(message: "The saved keys belong to another environment. Restore this prompt there."))
    }
    var restored = Restored(prompt: entry["prompt"]?.string ?? "")
    for record in entry["records"]?.array ?? [] {
      ComposerMentions.remember(record)
      guard record["kind"]?.string == "thread", let owner = record["environmentId"]?.string,
        let threadId = record["threadId"]?.string, let title = record["title"]?.string
      else { continue }
      let link = ComposerReferences.thread(environmentId: owner, threadId: threadId, title: title).link
      restored.tokens["@\(title)"] = link
      restored.prompt = restored.prompt.replacingOccurrences(of: link, with: "@\(title)")
    }
    for secret in PastedSecret.references(in: restored.prompt) {
      restored.tokens["[\(secret.name)]"] = secret.text
      restored.prompt = restored.prompt.replacingOccurrences(of: secret.text, with: "[\(secret.name)]")
    }
    for image in entry["attachments"]?.array ?? [] {
      let name = image["name"]?.string ?? "image"
      guard let url = image["dataUrl"]?.string, let comma = url.firstIndex(of: ","),
        let data = Data(base64Encoded: String(url[url.index(after: comma)...])), !data.isEmpty
      else {
        restored.missing.append(name)
        continue
      }
      var draft = ImageDraft(name: name, mimeType: image["mimeType"]?.string ?? "image/png", data: data)
      draft.source = image["source"]
      restored.images.append(draft)
    }
    for file in files {
      guard let attachmentId = file["attachmentId"]?.string, let name = file["name"]?.string,
        let mimeType = file["mimeType"]?.string
      else { continue }
      var draft = ImageDraft(name: name, mimeType: mimeType, data: Data())
      var record: [String: JSON] = [
        "type": .string(ImageDraft.imageTypes.contains(mimeType) ? "image" : "file"), "id": .string(attachmentId),
        "name": .string(name), "mimeType": .string(mimeType), "sizeBytes": file["sizeBytes"] ?? 0,
      ]
      if let source = file["source"] { record["source"] = source }
      draft.uploaded = .object(record)
      restored.images.append(draft)
    }
    restored.missing += ["droppedImageNames", "unreadableImageNames"].flatMap { entry[$0]?.array ?? [] }.compactMap(\.string)
    return .success(restored)
  }
}
