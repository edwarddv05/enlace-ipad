import Foundation

struct PinchZoom {
  private static let scalePerStep = log(1.25)
  private var pending = 0.0

  mutating func update(scale: Double) -> Int {
    guard scale.isFinite, scale > 0 else { return 0 }
    pending += log(scale) / Self.scalePerStep
    let steps = pending.rounded(.towardZero)
    pending -= steps
    return Int(min(max(steps, -1), 1))
  }
}
