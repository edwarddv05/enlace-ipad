import Foundation

/// Lo justo de HEVC para alimentar VideoToolbox.
enum Hevc {
  struct Nal {
    let range: Range<Int>
    let type: UInt8
    var isParameterSet: Bool { (32...34).contains(type) }
  }

  /// Las NAL de un flujo Annex B, sin sus codigos de inicio.
  static func nals(_ p: UnsafeRawBufferPointer) -> [Nal] {
    var starts: [(code: Int, body: Int)] = []
    let n = p.count
    var i = 0
    while i + 2 < n {
      if p[i + 2] > 1 {
        i += 3
      } else if p[i + 2] == 1 && p[i] == 0 && p[i + 1] == 0 {
        starts.append((i > 0 && p[i - 1] == 0 ? i - 1 : i, i + 3))
        i += 3
      } else {
        i += 1
      }
    }
    var out: [Nal] = []
    for (k, s) in starts.enumerated() {
      let end = k + 1 < starts.count ? starts[k + 1].code : n
      if s.body < end { out.append(Nal(range: s.body..<end, type: (p[s.body] >> 1) & 0x3f)) }
    }
    return out
  }

  static func nals(_ d: Data) -> [Nal] { d.withUnsafeBytes { nals($0) } }

  /// chroma_format_idc de un SPS: 1 = 4:2:0, 3 = 4:4:4.
  static func chroma(sps: Data) -> Int? {
    // Sin los bytes de prevencion de emulacion.
    var b: [UInt8] = []
    var zeros = 0
    for v in sps {
      if zeros >= 2 && v == 3 {
        zeros = 0
        continue
      }
      zeros = v == 0 ? zeros + 1 : 0
      b.append(v)
    }
    // 2 de cabecera, 1 con max_sub_layers y 12 de perfil y nivel.
    guard b.count > 15, (b[2] >> 1) & 7 == 0 else { return nil }
    var bit = 15 * 8
    func read() -> Int? {
      guard bit / 8 < b.count else { return nil }
      let v = Int(b[bit / 8] >> UInt8(7 - bit % 8)) & 1
      bit += 1
      return v
    }
    func ue() -> Int? {
      var zeros = 0
      while true {
        guard let v = read() else { return nil }
        if v == 1 { break }
        zeros += 1
        if zeros > 16 { return nil }
      }
      var v = 1
      for _ in 0..<zeros {
        guard let x = read() else { return nil }
        v = v << 1 | x
      }
      return v - 1
    }
    guard ue() != nil else { return nil }  // sps_seq_parameter_set_id
    return ue()
  }
}
