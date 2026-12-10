import CoreVideo
import Foundation
import QuartzCore
import WebRTC

/// El video propio de una ventana del PC: MoonlightWeb la captura sola y la
/// manda por un canal suyo, en los mismos fragmentos que el video principal.
/// Se decodifica aparte y se dibuja con un renderer propio, a su tamaño.
final class WindowVideo: NSObject, RTCDataChannelDelegate {
  let id: Int64
  let renderer: CanvasRenderer
  /// Ya llego el primer cuadro: la ventana puede dejar de recortar el lienzo.
  private(set) var framed = false
  /// Hilo principal: pedir un cuadro clave al PC.
  var askKey: (() -> Void)?
  /// Hilo principal: se perdieron estos cuadros.
  var onLost: ((Int) -> Void)?
  /// Hilo principal: llego el primer cuadro.
  var onFirstFrame: (() -> Void)?

  private let channel: RTCDataChannel
  private let queue = DispatchQueue(label: "enlace.window.video", qos: .userInteractive)
  private let assembler = FrameAssembler()
  private var gate = FrameGate()
  private let decoder = Decoder()
  private var dropsSeen = 0
  private var lostSeen = 0

  init?(id: Int64, channel: RTCDataChannel) {
    guard let r = CanvasRenderer() else { return nil }
    self.id = id
    self.channel = channel
    renderer = r
    super.init()
    r.start()
    r.onFirstFrame = { [weak self] in
      guard let self else { return }
      self.framed = true
      self.onFirstFrame?()
    }
    decoder.onFrame = { [weak r] in r?.submit($0) }
    decoder.onError = { [weak self] _ in
      self?.queue.async {
        self?.gate.broken()
        self?.askIfNeeded()
      }
    }
    channel.delegate = self
    // Negociado, el canal suele nacer ya abierto (sin aviso de cambio).
    if channel.readyState == .open { queue.async { self.askIfNeeded() } }
  }

  /// Ya no hay video: el canal se cierra y el renderer deja de dibujar.
  func end() {
    channel.delegate = nil
    channel.close()
    renderer.stop()
    queue.async { self.decoder.reset() }
  }

  /// En segundo plano no se dibuja; al volver se empieza de un cuadro clave.
  func background(_ on: Bool) {
    renderer.paused = on
    guard !on else { return }
    queue.async {
      self.decoder.reset()
      self.gate.broken()
      self.askIfNeeded()
    }
  }

  private func chunk(_ d: Data) {
    let f = assembler.push(d)
    if assembler.dropped != dropsSeen {
      dropsSeen = assembler.dropped
      gate.broken()
    }
    guard let f else { return askIfNeeded() }
    if gate.accept(id: f.id, key: f.key) {
      do { try decoder.decode(f.data, key: f.key) } catch {
        gate.broken()
      }
    }
    let lost = gate.lost + assembler.dropped
    if lost > lostSeen {
      let n = lost - lostSeen
      lostSeen = lost
      DispatchQueue.main.async { [weak self] in self?.onLost?(n) }
    }
    askIfNeeded()
  }

  private func askIfNeeded() {
    guard gate.shouldAsk(nowMs: CACurrentMediaTime() * 1000) else { return }
    DispatchQueue.main.async { [weak self] in self?.askKey?() }
  }

  // MARK: - RTCDataChannelDelegate

  func dataChannelDidChangeState(_ c: RTCDataChannel) {
    // Abierto el canal, el PC ya puede mandar: se pide el primer cuadro clave
    // (el que salio antes de que el iPad tuviera el canal se perdio).
    guard c.readyState == .open else { return }
    queue.async { self.askIfNeeded() }
  }

  func dataChannel(_ c: RTCDataChannel, didReceiveMessageWith b: RTCDataBuffer) {
    guard b.isBinary else { return }
    let d = b.data
    queue.async { self.chunk(d) }
  }
}
