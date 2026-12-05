import Foundation
import UIKit
import UniformTypeIdentifiers

@MainActor
final class FileClipboard {
  private static let maxBytes: Int64 = 256 * 1024 * 1024
  private static let maxFiles = 32
  private static let chunkSize = 24 * 1024
  /// Trozos en vuelo antes de esperar la confirmacion (16 × 24 KB).
  private static let window = 16

  private struct Entry {
    let name: String
    let size: Int64
  }

  private struct Candidate {
    let provider: NSItemProvider
    let type: String
  }

  private var reply: (id: String, seq: Int, done: CheckedContinuation<Void, Error>, timeout: DispatchWorkItem)?
  private nonisolated static func error(_ message: String) -> EnlaceError { EnlaceError(code: "files", message: message) }

  /// Solo mira los tipos (no pide permiso para pegar) antes de abrir el
  /// contenido. Con texto copiado gana el texto, aunque venga con imagenes
  /// (Notas, Safari): solo los archivos de Archivos van siempre como archivos.
  static func fileProviders(in pasteboard: UIPasteboard) -> [NSItemProvider] {
    guard pasteboard.numberOfItems > 0 else { return [] }
    let types = pasteboard.types.compactMap { UTType($0) }
    let fileURL = types.contains { $0.conforms(to: .fileURL) }
    if !fileURL {
      guard !pasteboard.hasStrings else { return [] }
      let fileLike: [UTType] = [.image, .audiovisualContent, .pdf, .archive, .data]
      guard types.contains(where: { t in fileLike.contains { t.conforms(to: $0) } }) else { return [] }
    }
    return pasteboard.itemProviders.filter { candidate(for: $0) != nil }
  }

  private static func candidate(for provider: NSItemProvider) -> Candidate? {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      return Candidate(provider: provider, type: UTType.fileURL.identifier)
    }
    let identifiers = provider.registeredTypeIdentifiers
    let type = identifiers.first { identifier in
      guard let type = UTType(identifier), !type.conforms(to: .url), !type.conforms(to: .directory) else { return false }
      if type.conforms(to: .text) { return provider.suggestedName != nil && type != .plainText }
      return type.conforms(to: .image) || type.conforms(to: .audiovisualContent) ||
        type.conforms(to: .pdf) || type.conforms(to: .archive) || (provider.suggestedName != nil && type.conforms(to: .data))
    }
    return type.map { Candidate(provider: provider, type: $0) }
  }

  func send(_ providers: [NSItemProvider], transmit: ([String: Any]) -> Bool) async throws -> Int {
    let files = providers.compactMap(Self.candidate)
    guard !files.isEmpty, files.count <= Self.maxFiles else { throw Self.error("Puedes pegar entre 1 y 32 archivos.") }
    let body = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    guard FileManager.default.createFile(atPath: body.path, contents: nil) else {
      throw Self.error("No se pudo preparar la transferencia.")
    }
    defer { try? FileManager.default.removeItem(at: body) }
    let output = try FileHandle(forWritingTo: body)
    var entries: [Entry] = []
    var remaining = Self.maxBytes
    do {
      for file in files {
        try Task.checkCancellation()
        let entry = try await Self.append(file, to: output, limit: remaining, transferLimit: Self.maxBytes)
        entries.append(entry)
        remaining -= entry.size
      }
      try output.close()
    } catch {
      try? output.close()
      throw error
    }

    let transfer = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    var completed = false
    defer {
      if !completed { _ = transmit(Self.message(transfer, seq: 0, op: "cancel")) }
    }
    var begin = Self.message(transfer, seq: 0, op: "begin")
    begin["files"] = entries.map { ["name": $0.name, "size": $0.size] }
    try await exchange([begin], id: transfer, seq: 0, transmit: transmit)

    let input = try FileHandle(forReadingFrom: body)
    defer { try? input.close() }
    var seq = 0
    var sent = Int64.zero
    let total = Self.maxBytes - remaining
    while sent < total {
      try Task.checkCancellation()
      var packets: [[String: Any]] = []
      while packets.count < Self.window, sent < total {
        guard let data = try input.read(upToCount: Self.chunkSize), !data.isEmpty else {
          throw Self.error("El archivo cambió durante el envío.")
        }
        seq += 1
        sent += Int64(data.count)
        var packet = Self.message(transfer, seq: seq, op: "chunk")
        packet["data"] = data.base64EncodedString()
        packets.append(packet)
      }
      packets[packets.count - 1]["reply"] = true
      try await exchange(packets, id: transfer, seq: seq, transmit: transmit)
    }
    try await exchange([Self.message(transfer, seq: seq + 1, op: "finish")], id: transfer, seq: seq + 1, transmit: transmit)
    completed = true
    return entries.count
  }

  private static func message(_ id: String, seq: Int, op: String) -> [String: Any] {
    ["type": "fileclipboard", "id": id, "seq": seq, "op": op]
  }

  private func exchange(_ packets: [[String: Any]], id: String, seq: Int, transmit: ([String: Any]) -> Bool) async throws {
    try Task.checkCancellation()
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
      let timeout = DispatchWorkItem { [weak self] in
        self?.complete(Self.error("Windows no confirmó la recepción de los archivos."))
      }
      reply = (id, seq, done, timeout)
      guard packets.allSatisfy({ transmit($0) }) else {
        return complete(Self.error("Se cerró la conexión con el PC."))
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }
  }

  func acknowledge(_ message: [String: Any]) {
    guard let reply, (message["id"] as? String) == reply.id else { return }
    if message["code"] as? String == "forbidden" {
      complete(Self.error("Esta sesión no tiene permiso para pegar archivos en el PC."))
    } else if message["error"] is String {
      complete(Self.error("Windows no pudo guardar los archivos del portapapeles."))
    } else if (message["seq"] as? Int) == reply.seq {
      complete()
    }
  }

  func cancel() { complete(CancellationError()) }

  private func complete(_ error: Error? = nil) {
    guard let pending = reply else { return }
    reply = nil
    pending.timeout.cancel()
    if let error { pending.done.resume(throwing: error) } else { pending.done.resume() }
  }

  private nonisolated static func append(_ file: Candidate, to output: FileHandle, limit: Int64, transferLimit: Int64) async throws -> Entry {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Entry, Error>) in
      let append: (URL?, Error?) -> Void = { url, failure in
        continuation.resume(with: Result {
          if let failure { throw failure }
          guard let url, url.isFileURL else { throw error("El iPad no pudo abrir uno de los archivos copiados.") }
          let scoped = url.startAccessingSecurityScopedResource()
          defer { if scoped { url.stopAccessingSecurityScopedResource() } }
          let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
          guard values.isRegularFile == true else { throw error("Selecciona archivos individuales en lugar de carpetas.") }
          guard let count = values.fileSize, count >= 0, Int64(count) <= limit else {
            throw error("La transferencia supera el límite de \(transferLimit / (1024 * 1024)) MB.")
          }
          let input = try FileHandle(forReadingFrom: url)
          defer { try? input.close() }
          var written: Int64 = 0
          while let block = try input.read(upToCount: 64 * 1024), !block.isEmpty {
            written += Int64(block.count)
            guard written <= limit else { throw error("La transferencia supera el límite de \(transferLimit / (1024 * 1024)) MB.") }
            try output.write(contentsOf: block)
          }
          var name = file.type == UTType.fileURL.identifier ? url.lastPathComponent : file.provider.suggestedName ?? url.lastPathComponent
          if URL(fileURLWithPath: name).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
          return Entry(name: String(name.prefix(180)), size: written)
        })
      }
      if file.type == UTType.fileURL.identifier {
        file.provider.loadItem(forTypeIdentifier: file.type, options: nil) { item, failure in
          if let url = item as? URL { append(url, failure) }
          else if let data = item as? Data { append(URL(dataRepresentation: data, relativeTo: nil), failure) }
          else { append(nil, failure) }
        }
      } else {
        file.provider.loadFileRepresentation(forTypeIdentifier: file.type, completionHandler: append)
      }
    }
  }

}
