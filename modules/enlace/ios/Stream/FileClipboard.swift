import CryptoKit
import Foundation
import Security
import UIKit
import UniformTypeIdentifiers

struct FileClipboard: Codable {
  private let url: URL
  private let fingerprint: String
  private let token: String
  private static let maxBytes: Int64 = 256 * 1024 * 1024
  private static let maxFiles = 32
  private static let internetLimit: Int64 = 90 * 1024 * 1024
  private var online: Bool { fingerprint == "internet" }

  private struct Entry: Encodable {
    let name: String
    let size: Int64
  }

  private struct Candidate {
    let provider: NSItemProvider
    let type: String
  }

  init(invite: String) throws {
    guard var parts = URLComponents(string: invite.trimmingCharacters(in: .whitespacesAndNewlines)),
      parts.scheme == "https", let host = parts.host, !host.isEmpty,
      parts.path.isEmpty || parts.path == "/", parts.user == nil, parts.password == nil, parts.query == nil,
      let fragment = parts.fragment
    else { throw Self.error("La invitación del receptor de archivos no es válida.") }
    let secret = fragment.split(separator: ".", omittingEmptySubsequences: false)
    guard secret.count == 2, secret[1].range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
      throw Self.error("La invitación del receptor de archivos no es válida.")
    }
    let online = secret[0] == "internet"
    let pinned = secret[0].range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil
    guard (online && parts.port == nil && host.contains(".") && host.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil)
      || (pinned && parts.port != nil) else {
      throw Self.error("La dirección del receptor no es válida.")
    }
    fingerprint = secret[0].lowercased()
    token = String(secret[1])
    parts.fragment = nil
    parts.path = online ? "/clipboard/encrypted" : "/clipboard/files"
    guard let endpoint = parts.url else { throw Self.error("La dirección del receptor no es válida.") }
    url = endpoint
  }

  private static func error(_ message: String) -> EnlaceError { EnlaceError(code: "files", message: message) }
  private static func account(_ pc: String) -> String { "files:" + pc }

  static func configure(pc: String, invite: String) async throws {
    let receiver = try FileClipboard(invite: invite)
    try await receiver.request()
    guard Keychain.set(account(pc), try JSONEncoder().encode(receiver)) else {
      throw error("No se pudo guardar el emparejamiento de archivos en el iPad.")
    }
  }

  static func forPc(_ pc: String) -> FileClipboard? {
    guard let data = Keychain.get(account(pc)) else { return nil }
    return try? JSONDecoder().decode(FileClipboard.self, from: data)
  }

  static func forget(pc: String) { Keychain.remove(account(pc)) }

  @MainActor
  static func fileProviders(in pasteboard: UIPasteboard) -> [NSItemProvider] {
    let knownTypes: [UTType] = [.fileURL, .image, .movie, .audio, .pdf, .archive]
    guard seenFileType(pasteboard, types: knownTypes) || (!pasteboard.hasStrings && !pasteboard.hasURLs) else { return [] }
    return pasteboard.itemProviders.filter { candidate(for: $0) != nil }
  }

  @MainActor
  private static func seenFileType(_ pasteboard: UIPasteboard, types: [UTType]) -> Bool {
    types.contains { pasteboard.contains(pasteboardTypes: [$0.identifier]) }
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

  func send(_ providers: [NSItemProvider]) async throws -> Int {
    let files = providers.compactMap(Self.candidate)
    guard !files.isEmpty, files.count <= Self.maxFiles else { throw Self.error("Puedes pegar entre 1 y 32 archivos.") }
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let body = temporary.appendingPathComponent("transfer")
    guard FileManager.default.createFile(atPath: body.path, contents: nil) else { throw Self.error("No se pudo preparar la transferencia.") }
    let output = try FileHandle(forWritingTo: body)
    defer { try? output.close() }

    var entries: [Entry] = []
    let limit = online ? Self.internetLimit : Self.maxBytes
    var remaining = limit
    for file in files {
      try Task.checkCancellation()
      let entry = try await Self.append(file, to: output, limit: remaining, transferLimit: limit)
      entries.append(entry)
      remaining -= entry.size
    }
    try output.synchronize()
    try Task.checkCancellation()
    try await request(body: body, entries: entries)
    return entries.count
  }

  private static func append(_ file: Candidate, to output: FileHandle, limit: Int64, transferLimit: Int64) async throws -> Entry {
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

  private func request(body: URL? = nil, entries: [Entry] = []) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 600
    config.httpShouldSetCookies = false
    let pin = FileReceiverPin(url: url, fingerprint: fingerprint)
    let session = URLSession(configuration: config, delegate: pin, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    if online { return try await internetRequest(session: session, request: request, body: body, entries: entries) }
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    let response: URLResponse
    if let body {
      request.httpMethod = "POST"
      request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
      let manifest = try JSONEncoder().encode(entries).base64EncodedString()
      guard manifest.count <= 48000 else { throw Self.error("Los nombres de los archivos son demasiado largos.") }
      request.setValue(manifest, forHTTPHeaderField: "X-Enlace-Manifest")
      request.setValue(String(entries.reduce(Int64.zero) { $0 + $1.size }), forHTTPHeaderField: "Content-Length")
      response = try await session.upload(for: request, fromFile: body).1
    } else {
      response = try await session.data(for: request).1
    }
    switch (response as? HTTPURLResponse)?.statusCode {
    case 204: return
    case 401: throw Self.error("El receptor rechazó la invitación. Vuelve a emparejarlo.")
    case 413: throw Self.error("La transferencia supera el límite de 256 MB.")
    default: throw Self.error("Windows no pudo preparar los archivos para pegarlos.")
    }
  }

  private func internetRequest(session: URLSession, request: URLRequest, body: URL?, entries: [Entry]) async throws {
    var request = request
    let tokenKey = SymmetricKey(data: Data(token.utf8))
    func derive(_ name: String) -> SymmetricKey {
      let mac = HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: tokenKey)
      return SymmetricKey(data: Data(mac))
    }
    let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    let upload = body.map { $0.deletingLastPathComponent().appendingPathComponent("encrypted") }
    if let body, let upload {
      try Self.encrypt(body, into: upload, entries: entries, key: derive("Enlace files v2 encryption"), nonce: nonce)
      request.httpMethod = "POST"
      request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
      let fileSize = try upload.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      request.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")
    }
    try Task.checkCancellation()
    let stamp = String(Int(Date().timeIntervalSince1970))
    let method = request.httpMethod ?? "GET"
    let auth = derive("Enlace files v2 auth")
    func signature(_ direction: String) -> String {
      let fields = [direction, method, url.path, stamp, nonce].joined(separator: "\n")
      return HMAC<SHA256>.authenticationCode(for: Data(fields.utf8), using: auth).map { String(format: "%02x", $0) }.joined()
    }
    request.setValue(stamp + "." + nonce + "." + signature("request"), forHTTPHeaderField: "X-Enlace-Auth")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    let result: URLResponse
    if let upload {
      result = try await session.upload(for: request, fromFile: upload).1
    } else {
      result = try await session.data(for: request).1
    }
    let response = result as? HTTPURLResponse
    switch response?.statusCode {
    case 204:
      guard response?.value(forHTTPHeaderField: "X-Enlace-Proof") == signature("response") else {
        throw Self.error("El receptor no pudo demostrar su identidad.")
      }
    case 401: throw Self.error("La invitación no coincide con el receptor o los relojes no están sincronizados.")
    case 413: throw Self.error("La transferencia por Internet supera 90 MB.")
    default: throw Self.error("El receptor de archivos por Internet no está disponible o no pudo guardar los archivos.")
    }
  }

  private static func encrypt(_ body: URL, into upload: URL, entries: [Entry], key: SymmetricKey, nonce: String) throws {
    guard FileManager.default.createFile(atPath: upload.path, contents: nil) else {
      throw error("No se pudo preparar el archivo cifrado.")
    }
    let output = try FileHandle(forWritingTo: upload)
    defer { try? output.close() }
    let input = try FileHandle(forReadingFrom: body)
    defer { try? input.close() }
    var index: UInt32 = 0
    func record(_ block: Data) throws {
      var aad = Data(nonce.utf8)
      var ordinal = index.bigEndian
      withUnsafeBytes(of: &ordinal) { aad.append(contentsOf: $0) }
      let encrypted = try AES.GCM.seal(block, using: key, authenticating: aad)
      guard let bytes = encrypted.combined else { throw error("No se pudo cifrar un bloque.") }
      var length = UInt32(bytes.count).bigEndian
      try output.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
      try output.write(contentsOf: bytes)
      index += 1
    }
    try record(JSONEncoder().encode(entries))
    while let block = try input.read(upToCount: 64 * 1024), !block.isEmpty {
      try Task.checkCancellation()
      try record(block)
    }
    try output.synchronize()
  }

}

private final class FileReceiverPin: NSObject, URLSessionTaskDelegate {
  let url: URL
  let fingerprint: String

  init(url: URL, fingerprint: String) {
    self.url = url
    self.fingerprint = fingerprint
  }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    if fingerprint == "internet" { return completionHandler(.performDefaultHandling, nil) }
    let source = challenge.protectionSpace
    guard source.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      source.host == url.host, source.port == url.port,
      let trust = source.serverTrust, let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    else { return completionHandler(.cancelAuthenticationChallenge, nil) }
    let data = SecCertificateCopyData(cert) as Data
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard hash == fingerprint else { return completionHandler(.cancelAuthenticationChallenge, nil) }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}
