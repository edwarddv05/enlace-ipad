import CryptoKit
import Foundation
import Security

struct EnlaceError: Error, LocalizedError {
  let code: String
  let message: String
  var errorDescription: String? { message }

  static let identity = EnlaceError(code: "identity", message: "Este PC no pudo demostrar que es el que emparejaste. Si lo reinstalaste, olvidalo y vuelve a emparejar con el PIN.")
  static let needsPin = EnlaceError(code: "pin", message: "Hay que emparejar de nuevo con el PIN.")
}

/// Claves en el llavero: no salen del iPad ni entran en las copias.
enum Keychain {
  private static func query(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "enlace", kSecAttrAccount as String: account]
  }

  static func get(_ account: String) -> Data? {
    var q = query(account)
    q[kSecReturnData as String] = true
    var out: CFTypeRef?
    return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
  }

  @discardableResult
  static func set(_ account: String, _ data: Data) -> Bool {
    SecItemDelete(query(account) as CFDictionary)
    var q = query(account)
    q[kSecValueData as String] = data
    q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
  }

  static func remove(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}

enum Identity {
  static func key() throws -> P256.Signing.PrivateKey {
    if let d = Keychain.get("device-key"), let k = try? P256.Signing.PrivateKey(rawRepresentation: d) { return k }
    let k = P256.Signing.PrivateKey()
    guard Keychain.set("device-key", k.rawRepresentation) else {
      throw EnlaceError(code: "keychain", message: "No se pudo guardar la clave en el llavero.")
    }
    return k
  }

  /// La clave del PC, guardada al emparejar.
  static func hostKey(_ hostId: String) -> P256.Signing.PublicKey? {
    Keychain.get("host:" + hostId).flatMap { try? P256.Signing.PublicKey(derRepresentation: $0) }
  }

  static func sign(_ message: Data) throws -> String {
    try key().signature(for: message).rawRepresentation.base64EncodedString()
  }

  static func verify(_ sig: String, _ message: Data, _ key: P256.Signing.PublicKey) -> Bool {
    guard let d = Data(base64Encoded: sig), let s = try? P256.Signing.ECDSASignature(rawRepresentation: d) else { return false }
    return key.isValidSignature(s, for: message)
  }

  static var clientId: String {
    if let s = UserDefaults.standard.string(forKey: "enlace.client") { return s }
    let s = (0..<8).map { _ in String(format: "%02X", UInt8.random(in: 0...255)) }.joined()
    UserDefaults.standard.set(s, forKey: "enlace.client")
    return s
  }
}

/// Las peticiones al host. Certificado valido, o uno propio que el usuario
/// aprobo por su huella (solo en direcciones de la red local).
final class Api: NSObject, URLSessionDelegate {
  let base: URL
  private let pinned: String?
  private(set) var seenFingerprint: String?
  private(set) lazy var session: URLSession = {
    let c = URLSessionConfiguration.default
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.urlCache = nil
    c.waitsForConnectivity = false
    c.timeoutIntervalForRequest = 25
    return URLSession(configuration: c, delegate: self, delegateQueue: nil)
  }()

  init(_ url: String) throws {
    let raw = url.trimmingCharacters(in: .whitespacesAndNewlines)
    let full = raw.contains("://") ? raw : "https://" + raw
    guard let c = URLComponents(string: full), c.scheme == "https", let h = c.host, !h.isEmpty else {
      throw EnlaceError(code: "url", message: "La direccion debe ser https.")
    }
    var o = URLComponents()
    o.scheme = "https"
    o.host = c.host
    o.port = c.port
    base = o.url!
    pinned = UserDefaults.standard.string(forKey: "enlace.cert." + Api.hostKey(o.url!))
  }

  private static var cache: [String: Api] = [:]
  private static let lock = NSLock()

  /// Una por direccion: cada URLSession conserva sus conexiones abiertas.
  static func of(_ url: String) throws -> Api {
    let a = try Api(url)
    let k = a.base.absoluteString + (a.pinned ?? "")
    lock.lock()
    defer { lock.unlock() }
    if let old = cache[k] { return old }
    cache[k] = a
    return a
  }

  static func hostKey(_ u: URL) -> String { "\(u.host ?? ""):\(u.port ?? 443)" }

  var isLocal: Bool { Api.isLocal(base.host ?? "") }

  static func isLocal(_ h: String) -> Bool {
    if h.hasSuffix(".local") { return true }
    let p = h.split(separator: ".").compactMap { UInt8($0) }
    guard p.count == 4, h.split(separator: ".").count == 4 else { return false }
    return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254)
  }

  func trust(_ fingerprint: String) throws {
    guard isLocal else { throw EnlaceError(code: "tls", message: "Solo se puede aprobar un certificado en la red local.") }
    UserDefaults.standard.set(fingerprint, forKey: "enlace.cert." + Api.hostKey(base))
  }

  func urlSession(
    _ s: URLSession, didReceive ch: URLAuthenticationChallenge,
    completionHandler done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard ch.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let t = ch.protectionSpace.serverTrust,
      isLocal, let chain = SecTrustCopyCertificateChain(t) as? [SecCertificate], let leaf = chain.first
    else { return done(.performDefaultHandling, nil) }
    let fp = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
    seenFingerprint = fp
    if fp == pinned { return done(.useCredential, URLCredential(trust: t)) }
    done(.performDefaultHandling, nil)
  }

  private var origin: String { "https://" + (base.host ?? "") + (base.port.map { ":\($0)" } ?? "") }

  private func request(_ path: String) -> URLRequest {
    var r = URLRequest(url: URL(string: path, relativeTo: base)!)
    r.setValue(origin, forHTTPHeaderField: "Origin")
    r.setValue("Enlace/1.0", forHTTPHeaderField: "User-Agent")
    return r
  }

  /// Una peticion. Si el PC ya no conoce la sesion (caduco, se revoco, se
  /// perdio la cookie) y este iPad es de confianza, entra con su clave y la
  /// repite: el PIN solo hace falta la primera vez.
  @discardableResult
  func call(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
    do {
      return try await send(path, body)
    } catch let e as EnlaceError where e.code == EnlaceError.needsPin.code && !path.hasPrefix("/api/auth/") && trustedHost != nil {
      try await signIn()
      return try await send(path, body)
    }
  }

  private func send(_ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
    var r = request(path)
    if let body {
      r.httpMethod = "POST"
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let data: Data
    let resp: URLResponse
    do {
      (data, resp) = try await session.data(for: r)
    } catch let e as URLError {
      switch e.code {
      case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .secureConnectionFailed,
        .cancelled:
        if isLocal, let fp = seenFingerprint {
          throw EnlaceError(code: "cert:" + fp, message: "El certificado de este PC es propio y hay que aprobarlo.")
        }
        throw EnlaceError(code: "tls", message: "El certificado de esa direccion no es valido.")
      case .cannotFindHost, .dnsLookupFailed:
        throw EnlaceError(code: "network", message: "Esa direccion no existe. Revisa que este bien escrita.")
      case .timedOut: throw EnlaceError(code: "network", message: "El PC no respondio a tiempo.")
      case .notConnectedToInternet: throw EnlaceError(code: "network", message: "El iPad no tiene conexion.")
      default: throw EnlaceError(code: "network", message: "No se pudo conectar con el PC.")
      }
    }
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let any = try? JSONSerialization.jsonObject(with: data)
    let json = any as? [String: Any] ?? (any as? [Any]).map { ["list": $0] } ?? [:]
    guard (200..<300).contains(status) else {
      let code = json["code"] as? String ?? ""
      if status == 401 || code == "key_refused" || code == "launch_proof_required" { throw EnlaceError.needsPin }
      if status == 429 { throw EnlaceError(code: "wait", message: "Demasiados intentos. Espera un poco.") }
      if status == 530 || status == 502 { throw EnlaceError(code: "network", message: "El tunel responde, pero el PC no. Revisa que este encendido.") }
      let m = json["error"] as? String ?? json["message"] as? String
      throw EnlaceError(code: code.isEmpty ? "http\(status)" : code, message: m ?? "El PC respondio con el error \(status).")
    }
    return json
  }

  /// El WebSocket no siempre recibe las cookies de URLSession: van a mano.
  func socket(_ path: String) throws -> URLSessionWebSocketTask {
    var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
    // Solo cuenta la ruta: el resto de la URL lo pone el propio servidor.
    let p = URLComponents(string: path)
    c.scheme = "wss"
    c.path = p?.path.isEmpty == false ? p!.path : "/ws"
    c.percentEncodedQuery = p?.percentEncodedQuery
    guard let u = c.url else { throw EnlaceError(code: "url", message: "Direccion de senalizacion no valida.") }
    var r = URLRequest(url: u)
    r.timeoutInterval = 15
    r.setValue(origin, forHTTPHeaderField: "Origin")
    r.setValue("Enlace/1.0", forHTTPHeaderField: "User-Agent")
    r.httpShouldHandleCookies = false
    let cookies = session.configuration.httpCookieStorage?.cookies(for: base) ?? []
    for (k, v) in HTTPCookie.requestHeaderFields(with: cookies) { r.setValue(v, forHTTPHeaderField: k) }
    let t = session.webSocketTask(with: r)
    t.maximumMessageSize = 4 << 20
    return t
  }

  func clearCookies() {
    let s = session.configuration.httpCookieStorage
    s?.cookies(for: base)?.forEach { s?.deleteCookie($0) }
  }

  // MARK: - Operaciones

  /// Empareja: el PIN registra la clave de este iPad y trae la del PC. El PC
  /// guarda el iPad como dispositivo de confianza y no vuelve a pedir el PIN.
  func pair(pin: String, name: String) async throws -> String {
    let spki = try Identity.key().publicKey.derRepresentation
    let r = try await call(
      "/api/auth/validate",
      ["pin": pin, "machine_name": name, "remember": true, "public_key": spki.base64EncodedString(), "trusted_device": true])
    guard let hostId = r["host_id"] as? String, !hostId.isEmpty, let s = r["host_public_key"] as? String, let d = Data(base64Encoded: s),
      let k = try? P256.Signing.PublicKey(derRepresentation: d)
    else { throw EnlaceError(code: "pin", message: r["error"] as? String ?? "El PIN no es correcto o el PC no envio su clave.") }
    // Confianza en el primer uso: otra clave para el mismo PC se rechaza.
    if let old = Identity.hostKey(hostId), old.derRepresentation != k.derRepresentation { throw EnlaceError.identity }
    guard Keychain.set("host:" + hostId, k.derRepresentation) else {
      throw EnlaceError(code: "keychain", message: "No se pudo guardar la clave del PC.")
    }
    if r["trusted_device"] as? String == "saved" {
      UserDefaults.standard.set(hostId, forKey: trustKey)
    } else {
      // Un MoonlightWeb sin dispositivos de confianza: sigue con la sesion.
      UserDefaults.standard.removeObject(forKey: trustKey)
    }
    return hostId
  }

  // MARK: - Dispositivo de confianza

  private var trustKey: String { "enlace.device." + Api.hostKey(base) }

  /// El PC que guardo este iPad como de confianza, si lo hizo.
  var trustedHost: String? { UserDefaults.standard.string(forKey: trustKey) }

  private var signingIn: Task<Void, Error>?
  private let signLock = NSLock()

  /// Una sola entrada aunque fallen varias peticiones a la vez.
  private func signIn() async throws {
    let t: Task<Void, Error> = locked {
      if let t = signingIn { return t }
      let t = Task { try await self.deviceLogin() }
      signingIn = t
      return t
    }
    defer { locked { if signingIn == t { signingIn = nil } } }
    try await t.value
  }

  private func locked<T>(_ f: () -> T) -> T {
    signLock.lock()
    defer { signLock.unlock() }
    return f()
  }

  /// El PC da un nonce y este iPad lo firma con su clave del llavero.
  private func deviceNonce(_ hostId: String) async throws -> (keyId: String, nonce: String, data: Data) {
    let keyId = Wire.keyId(spki: try Identity.key().publicKey.derRepresentation)
    let s: [String: Any]
    do {
      s = try await send("/api/auth/device/start", ["key_id": keyId])
    } catch let e as EnlaceError where e.code == "unknown_device" || e.code.hasPrefix("http") {
      // El PC ya no lo tiene (lo quitaron) o no sabe hacerlo: PIN.
      if e.code == "unknown_device" { UserDefaults.standard.removeObject(forKey: trustKey) }
      throw EnlaceError.needsPin
    }
    guard s["host_id"] as? String == hostId, let n = s["nonce"] as? String, let d = Data(base64Encoded: n) else {
      throw EnlaceError.identity
    }
    return (keyId, n, d)
  }

  private func deviceLogin() async throws {
    guard let hostId = trustedHost, let hostKey = Identity.hostKey(hostId) else { throw EnlaceError.needsPin }
    let (keyId, n, nonce) = try await deviceNonce(hostId)
    let sig = try Identity.sign(Wire.deviceMessage(op: "login", hostId: hostId, keyId: keyId, nonce: nonce))
    let r = try await send("/api/auth/device/finish", ["key_id": keyId, "nonce": n, "sig": sig])
    // Debe ser el mismo PC que se emparejo.
    guard let s = r["host_public_key"] as? String, Data(base64Encoded: s) == hostKey.derRepresentation else {
      throw EnlaceError.identity
    }
  }

  /// "Olvidar este PC": el PC deja de confiar en este iPad. Sin conexion se
  /// olvida igual en el iPad; en el PC se puede quitar a mano.
  func forgetDevice(revoke: Bool) async {
    guard let hostId = trustedHost else { return }
    UserDefaults.standard.removeObject(forKey: trustKey)
    guard revoke, let d = try? await deviceNonce(hostId),
      let sig = try? Identity.sign(Wire.deviceMessage(op: "forget", hostId: hostId, keyId: d.keyId, nonce: d.data))
    else { return }
    _ = try? await send("/api/auth/device/forget", ["key_id": d.keyId, "nonce": d.nonce, "sig": sig])
  }

  /// Los PC y sus aplicaciones, en una sola lista.
  func apps(transmission: String) async throws -> [[String: Any]] {
    let h = try await call("/api/hosts")
    let hosts = (h["hosts"] ?? h["list"]) as? [[String: Any]] ?? []
    let native = hosts.filter { $0["backendType"] as? String == "native" }
    let selected: [[String: Any]]
    switch transmission {
    case "apollo":
      selected = hosts.filter {
        // MoonlightWeb uses GameStream when a paired host has no explicit backend.
        let type = $0["backendType"] as? String ?? ""
        return type.isEmpty || type == "gamestream"
      }
      if selected.isEmpty {
        throw EnlaceError(code: "host-unavailable", message: "Apollo no está disponible en este PC.")
      }
    case "moonlightweb":
      selected = native
      if selected.isEmpty {
        throw EnlaceError(code: "host-unavailable", message: "El host nativo de MoonlightWeb no está disponible en este PC.")
      }
    default:
      selected = native.isEmpty ? hosts : native
    }

    var out: [[String: Any]] = []
    for x in selected {
      guard let uuid = (x["uuid"] ?? x["id"]) as? String else { continue }
      let r = try await call("/api/hosts/\(Api.escape(uuid))/apps")
      for a in (r["apps"] ?? r["list"]) as? [[String: Any]] ?? [] {
        guard let id = a["id"] as? Int, let name = a["name"] as? String else { continue }
        out.append(["id": id, "name": name, "host": uuid, "hostName": x["name"] as? String ?? "",
                    "hostOs": x["hostOs"] as? String ?? ""])
      }
    }
    return out
  }

  static func escape(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? s
  }

  /// Firma de uso unico que el host exige para abrir o cerrar un escritorio.
  func launchProof(host: String, fields: [String]) async throws -> [String: Any]? {
    let r = try await call("/api/hosts/\(Api.escape(host))/launch-proof", [:])
    guard r["required"] as? Bool == true else { return nil }
    guard let n = r["nonce"] as? String, let nonce = Data(base64Encoded: n), let id = r["host_id"] as? String else { throw EnlaceError.needsPin }
    return ["nonce": n, "sig": try Identity.sign(Wire.launchMessage(hostId: id, nonce: nonce, fields: fields))]
  }

  func start(host: String, appId: Int, body: [String: Any]) async throws -> [String: Any] {
    var b = body
    if let p = try await launchProof(host: host, fields: ["start", host, String(appId), "0", "-1"]) { b["launch_proof"] = p }
    return try await call("/api/hosts/\(Api.escape(host))/start", b)
  }

  func quit(host: String, slot: Int, quitApp: Bool = false) async throws {
    var b: [String: Any] = ["client_uniqueid": Identity.clientId, "session_slot": slot, "quit_app": quitApp]
    if let p = try await launchProof(host: host, fields: ["quit", host, String(slot)]) { b["launch_proof"] = p }
    try await call("/api/hosts/\(Api.escape(host))/quit", b)
  }

  func log(_ lines: [String]) async {
    let now = Int(Date().timeIntervalSince1970 * 1000)
    _ = try? await call(
      "/api/logs/client",
      ["id": Identity.clientId, "page": "enlace", "ua": "Enlace/1.0", "seq": 1, "dropped": 0, "lines": lines.map { ["t": now, "l": "warn", "m": $0] }])
  }
}
