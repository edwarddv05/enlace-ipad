import CryptoKit
import Foundation

/// MW-BIND-v1: cada lado firma la huella DTLS que usa. Los bytes deben ser
/// identicos a los del host.
enum Wire {
  static let proto = "MW-BIND-v1"

  /// Cada campo precedido de su longitud en 4 bytes big endian.
  static func framed(_ fields: [Data]) -> Data {
    var out = Data()
    for f in fields {
      var n = UInt32(f.count).bigEndian
      withUnsafeBytes(of: &n) { out.append(contentsOf: $0) }
      out.append(f)
    }
    return out
  }

  static func hostMessage(hostId: String, keyId: String, nonceB: Data, fingerprint: String) -> Data {
    framed([Data("\(proto)|host".utf8), Data(hostId.utf8), Data(keyId.utf8), nonceB, Data(fingerprint.utf8)])
  }

  static func clientMessage(hostId: String, nonceH: Data, hostFingerprint: String, fingerprint: String) -> Data {
    framed([Data("\(proto)|browser".utf8), Data(hostId.utf8), nonceH, Data(hostFingerprint.utf8), Data(fingerprint.utf8)])
  }

  static func launchMessage(hostId: String, nonce: Data, fields: [String]) -> Data {
    framed([Data("\(proto)|launch".utf8), Data(hostId.utf8), nonce] + fields.map { Data($0.utf8) })
  }

  /// Lo que firma un dispositivo de confianza para entrar sin PIN, o para
  /// dejar de serlo (op = "login" | "forget").
  static func deviceMessage(op: String, hostId: String, keyId: String, nonce: Data) -> Data {
    framed([Data("MW-ENLACE-DEVICE-v1|\(op)".utf8), Data(hostId.utf8), Data(keyId.utf8), nonce])
  }

  static func base64url(_ d: Data) -> String {
    d.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func keyId(spki: Data) -> String { base64url(Data(SHA256.hash(data: spki))) }

  static func isTcpCandidate(_ candidate: String) -> Bool {
    let fields = candidate.split(maxSplits: 3, whereSeparator: { $0.isWhitespace })
    return fields.count >= 4 && fields[2].lowercased() == "tcp"
  }

  static func tcpCandidatesOnly(_ sdp: String) -> String {
    let eol = sdp.contains("\r\n") ? "\r\n" : "\n"
    return sdp.components(separatedBy: eol).filter {
      !$0.hasPrefix("a=candidate:") || isTcpCandidate($0)
    }.joined(separator: eol)
  }

  /// La unica huella sha-256 de un SDP; nil si no hay exactamente una.
  static func fingerprint(_ sdp: String) -> String? {
    var found: String?
    for raw in sdp.split(whereSeparator: { $0.isNewline }) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      guard line.lowercased().hasPrefix("a=fingerprint:") else { continue }
      let parts = line.dropFirst("a=fingerprint:".count).split(separator: " ", maxSplits: 1)
      guard parts.count == 2, parts[0].lowercased() == "sha-256" else { return nil }
      let value = parts[1].trimmingCharacters(in: .whitespaces).uppercased()
      guard value.range(of: "^([0-9A-F]{2}:){31}[0-9A-F]{2}$", options: .regularExpression) != nil else { return nil }
      if let f = found, f != value { return nil }
      found = value
    }
    return found
  }

  /// Sin stereo=1 en la respuesta, WebRTC decodifica Opus en mono.
  static func opusStereo(_ sdp: String) -> String {
    let eol = sdp.contains("\r\n") ? "\r\n" : "\n"
    var lines = sdp.components(separatedBy: eol)
    guard
      let map = lines.firstIndex(where: { $0.lowercased().hasPrefix("a=rtpmap:") && $0.lowercased().contains(" opus/48000") }),
      let pt = lines[map].dropFirst("a=rtpmap:".count).split(separator: " ").first
    else { return sdp }
    if let f = lines.firstIndex(where: { $0.hasPrefix("a=fmtp:\(pt) ") }) {
      if !lines[f].contains("stereo=1") { lines[f] += ";stereo=1;sprop-stereo=1" }
    } else {
      lines.insert("a=fmtp:\(pt) stereo=1;sprop-stereo=1", at: map + 1)
    }
    return lines.joined(separator: eol)
  }
}

/// Un cuadro de video completo, en Annex B.
struct VideoFrame {
  let id: UInt32
  let key: Bool
  let hostMs: UInt32
  let data: Data
}

/// Une los fragmentos (17 bytes de cabecera). El canal es ordenado: si llega
/// otro cuadro, o se salta un fragmento, el que estaba a medias se perdio.
final class FrameAssembler {
  static let header = 17
  private var id: UInt32 = 0
  private var next = 0
  private var total = 0
  private var active = false
  private var side = false
  private var key = false
  private var ts: UInt32 = 0
  private var buf = Data()
  private(set) var dropped = 0

  func push(_ m: Data) -> VideoFrame? {
    guard m.count >= Self.header else { return nil }
    return m.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> VideoFrame? in
      let fid = UInt32(bigEndian: p.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
      let index = Int(UInt16(bigEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt16.self)))
      let count = Int(UInt16(bigEndian: p.loadUnaligned(fromByteOffset: 6, as: UInt16.self)))
      let flags = p[8]
      let size = Int(UInt32(bigEndian: p.loadUnaligned(fromByteOffset: 9, as: UInt32.self)))
      guard count > 0, size <= p.count - Self.header else { return nil }

      if active && (fid != id || index != next) {
        dropped += 1
        active = false
      }
      if !active {
        guard index == 0 else { return nil }
        id = fid
        total = count
        next = 0
        key = flags & 1 != 0
        side = flags & 2 != 0
        ts = UInt32(bigEndian: p.loadUnaligned(fromByteOffset: 13, as: UInt32.self))
        buf = Data()
        buf.reserveCapacity(count * size)
        active = true
      }
      buf.append(contentsOf: p[Self.header..<(Self.header + size)])
      next += 1
      guard next == total else { return nil }
      active = false
      var out = buf
      buf = Data()
      if side {
        // Bloque previo [longitud:2]... que la app no usa.
        let n = out.count > 2 ? Int(out[out.startIndex]) << 8 | Int(out[out.startIndex + 1]) : 0
        guard n >= 2, n < out.count else {
          dropped += 1
          return nil
        }
        out = out.subdata(in: (out.startIndex + n)..<out.endIndex)
      }
      return VideoFrame(id: id, key: key, hostMs: ts, data: out)
    }
  }
}

/// Que cuadros se pueden decodificar y cuando hay que pedir uno clave.
struct FrameGate {
  private var last: UInt32?
  private(set) var needKey = true
  private(set) var lost = 0
  private var askedAt = -1e9
  private var wait = 500.0

  /// true = decodificar. Un hueco en la numeracion rompe las referencias.
  mutating func accept(id: UInt32, key: Bool) -> Bool {
    if let l = last {
      let diff = Int32(bitPattern: id &- l)
      if diff <= 0 && !key { return false }
      if diff > 1 {
        lost += Int(min(diff - 1, 1000))
        if !key { needKey = true }
      }
    }
    last = id
    if key {
      needKey = false
      wait = 500
      askedAt = -1e9
    }
    return !needKey
  }

  mutating func broken() { needKey = true }

  /// Pide un cuadro clave con espera creciente (0,5 s a 4 s).
  mutating func shouldAsk(nowMs: Double) -> Bool {
    guard needKey, nowMs - askedAt >= wait else { return false }
    if askedAt > 0 { wait = min(wait * 2, 4000) }
    askedAt = nowMs
    return true
  }
}

/// Lo que el enlace hizo con los cuadros, para el regulador del host.
struct LinkMeter {
  private var windowMin = Double.infinity
  private var sessionMin = Double.infinity
  private var recentMin = Double.infinity
  private var recentSince: Double?
  private var frames = 0

  mutating func arrival(hostMs: UInt32, nowMs: Double) {
    let offset = nowMs - Double(hostMs)
    frames += 1
    windowMin = min(windowMin, offset)
    sessionMin = min(sessionMin, offset)
    recentMin = min(recentMin, offset)
  }

  /// Cierra una ventana de 500 ms. La referencia se renueva cada 30 s.
  mutating func close(nowMs: Double) -> (rise: Int, fps: Int) {
    let rise = windowMin.isFinite && sessionMin.isFinite ? min(max(0, (windowMin - sessionMin).rounded()), 1e6) : 0
    let fps = frames * 2
    windowMin = .infinity
    frames = 0
    let since = recentSince ?? nowMs
    recentSince = since
    if nowMs - since > 30000 {
      if recentMin.isFinite { sessionMin = recentMin }
      recentMin = .infinity
      recentSince = nowMs
    }
    return (Int(rise), fps)
  }
}
