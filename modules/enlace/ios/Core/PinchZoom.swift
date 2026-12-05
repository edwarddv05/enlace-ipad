import Foundation

/// El pellizco del trackpad convertido en pasos de Ctrl+rueda para el PC.
///
/// Un paso de rueda es un salto fijo en cada programa (10 % en un navegador,
/// un tamano de iconos entero en el Explorador), asi que lo que importa es
/// cuantos pasos salen y cuando, no su tamano:
///  - Zona muerta al empezar: los dedos que solo se acomodan, o un
///    desplazamiento con dos dedos que se abren un poco, no hacen zoom.
///  - Cada paso pide bastante pellizco, medido en escala (logaritmo), igual
///    al ampliar que al reducir.
///  - Como mucho un paso cada 100 ms y sin cola: un pellizco rapido no deja
///    pasos pendientes que sigan llegando cuando los dedos ya pararon.
///  - Cambiar de sentido pide un paso entero desde donde se dio el ultimo.
struct PinchZoom {
  static let deadZone = log(1.15)
  static let perStep = log(1.35)
  static let minInterval: Double = 0.1

  /// Escala acumulada desde el inicio del gesto, en logaritmo.
  private(set) var total = 0.0
  /// Donde se dio el ultimo paso (o donde termino la zona muerta).
  private var anchor = 0.0
  private var committed = false
  private var lastStep = -Double.infinity
  /// Pasos enviados en este gesto, para el registro.
  private(set) var steps = 0
  /// La mayor escala alcanzada, para el registro.
  private(set) var peak = 0.0

  /// `scale` es la del reconocedor desde la ultima llamada (se pone a 1 despues).
  mutating func update(scale: Double, now: Double) -> Int {
    guard scale.isFinite, scale > 0 else { return 0 }
    total += log(scale)
    if abs(total) > abs(peak) { peak = total }
    if !committed {
      guard abs(total) >= Self.deadZone else { return 0 }
      committed = true
      return step(total > 0 ? 1 : -1, now)
    }
    let d = total - anchor
    guard abs(d) >= Self.perStep, now - lastStep >= Self.minInterval else { return 0 }
    return step(d > 0 ? 1 : -1, now)
  }

  private mutating func step(_ dir: Int, _ now: Double) -> Int {
    // El ancla sigue a los dedos: lo que sobro de un pellizco rapido no se
    // guarda para despues.
    anchor = total
    lastStep = now
    steps += 1
    return dir
  }
}
