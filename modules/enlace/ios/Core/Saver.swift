import Foundation

/// Lo que el usuario eligio en Ajustes > Modo ahorro.
struct SaverOptions: Equatable {
  /// manual (solo desde el menu), auto (tambien si la red va mal) o always.
  var mode = "auto"
  var kbps = 8000
  var fps = 30
  /// Cuanta calidad se permite como mucho: mas alto, mas compresion.
  var qp = 24
  var audioKbps = 96
}

/// Decide por si solo cuando conviene ahorrar: se enciende con unos 10 s de
/// red mala y se apaga con un minuto estable. Si al apagarlo la red vuelve a
/// fallar enseguida, la siguiente vez espera el doble, hasta 10 minutos.
struct SaverWatch {
  private static let window = 20  // medidas, una cada medio segundo
  private static let badToStart = 8
  private static let badToStay = 2
  private static let firstWaitMs = 60_000.0
  private static let maxWaitMs = 600_000.0

  private(set) var on = false
  private var recent: [Bool] = []
  private var calmSince: Double?
  private var stoppedAt = -Double.infinity
  private var waitMs = 60_000.0

  init() {}

  mutating func tick(bad: Bool, nowMs: Double) {
    recent.append(bad)
    if recent.count > Self.window { recent.removeFirst() }
    let count = recent.filter { $0 }.count
    if !on {
      guard count >= Self.badToStart else { return }
      on = true
      calmSince = nil
      waitMs = nowMs - stoppedAt < 120_000 ? min(waitMs * 2, Self.maxWaitMs) : Self.firstWaitMs
      return
    }
    guard count <= Self.badToStay else {
      calmSince = nil
      return
    }
    let since = calmSince ?? nowMs
    calmSince = since
    if nowMs - since >= waitMs {
      on = false
      stoppedAt = nowMs
      recent = []
    }
  }

  /// Lo medido no vale (la app estuvo en segundo plano).
  mutating func forget() {
    recent = []
    calmSince = nil
  }
}
