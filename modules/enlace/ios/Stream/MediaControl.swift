import AVFoundation
import MediaPlayer

/// Los AirPods mandan en lo que suena en el PC: quitarselos (o desconectar
/// cualquier auricular) lo pausa, y ponerselos otra vez lo reanuda.
///
/// iPadOS avisa de dos maneras: con una orden de pausa a la app que suena
/// (sacarse uno) o con un cambio de salida (se van del iPad). Al PC va la tecla
/// Reproducir/Pausa, que ALTERNA: por eso solo se manda para pausar si se oye
/// algo, y solo para reanudar si la pausa fue nuestra. Todo en el hilo
/// principal, salvo `heardAt` y `muteUntil`, que tambien usa el del sonido.
final class MediaControl {
  /// Pulsa Reproducir/Pausa en el PC. false = no se pudo enviar.
  var press: (() -> Bool)?
  /// La ultima vez que el PC mando sonido de verdad, no silencio.
  var heardAt: CFTimeInterval = 0
  /// Silencio breve al irse los auriculares, para que lo que tarda en llegar
  /// la pausa no salga por el altavoz.
  var muteUntil: CFTimeInterval = 0

  /// Lo que sigue llegando tras la pausa no cuenta como que se reanudo.
  private static let tail: CFTimeInterval = 2
  private var pausedAt: CFTimeInterval?
  private var targets: [(MPRemoteCommand, Any)] = []
  private var watch: Timer?
  private var closed = false

  /// Sigue en pausa por orden nuestra: desde entonces no volvio a sonar.
  private var paused: Bool { pausedAt.map { heardAt < $0 + Self.tail } ?? false }
  private var sounding: Bool { CACurrentMediaTime() - heardAt < Self.tail }

  /// iPadOS solo manda las ordenes a la app que figura como la que suena.
  func begin() {
    guard !closed, targets.isEmpty else { return }
    let c = MPRemoteCommandCenter.shared()
    add(c.pauseCommand) { $0.pause() }
    add(c.playCommand) { $0.play() }
    add(c.togglePlayPauseCommand) { $0.toggle() }
    show(playing: true)
  }

  func end() {
    closed = true
    watch?.invalidate()
    watch = nil
    guard !targets.isEmpty else { return }
    targets.forEach { $0.0.removeTarget($0.1) }
    targets = []
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
  }

  private func add(_ command: MPRemoteCommand, _ act: @escaping (MediaControl) -> Void) {
    let t = command.addTarget { [weak self] _ in
      DispatchQueue.main.async { if let self { act(self) } }
      return .success
    }
    targets.append((command, t))
  }

  /// Los auriculares se fueron del iPad.
  func headphonesGone() {
    if sounding { muteUntil = CACurrentMediaTime() + 0.8 }
    pause()
  }

  private func pause() {
    guard !closed, !paused, sounding, press?() == true else { return }
    pausedAt = CACurrentMediaTime()
    show(playing: false)
    // Si se reanuda desde el PC, iPadOS tiene que volver a verla sonando.
    watch?.invalidate()
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      guard let self, !self.paused else { return }
      self.resumed()
    }
    RunLoop.main.add(t, forMode: .common)
    watch = t
  }

  private func play() {
    guard !closed, paused, press?() == true else { return }
    resumed()
  }

  /// El toque en el AirPod: a diferencia de ponerselo, es a proposito.
  private func toggle() {
    if paused { return play() }
    if sounding { return pause() }
    if !closed { _ = press?() }
  }

  private func resumed() {
    pausedAt = nil
    muteUntil = 0
    watch?.invalidate()
    watch = nil
    show(playing: true)
  }

  private func show(playing: Bool) {
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: "Enlace",
      MPNowPlayingInfoPropertyIsLiveStream: true,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
    ]
  }

  /// Auriculares, con cable o sin el: no el altavoz, ni AirPlay, ni HDMI.
  static func hasHeadphones(_ r: AVAudioSessionRouteDescription) -> Bool {
    let kinds: [AVAudioSession.Port] = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
    return r.outputs.contains { kinds.contains($0.portType) }
  }

  /// Hilo del sonido: anota si se oye algo y aplica el silencio breve.
  func filter(_ list: UnsafeMutablePointer<AudioBufferList>) {
    let now = CACurrentMediaTime()
    let mute = now < muteUntil
    for b in UnsafeMutableAudioBufferListPointer(list) {
      guard let p = b.mData else { continue }
      let n = Int(b.mDataByteSize) / MemoryLayout<Int16>.size
      let s = p.assumingMemoryBound(to: Int16.self)
      var i = 0
      while i < n {
        if s[i] > 64 || s[i] < -64 {
          heardAt = now
          break
        }
        i += 1
      }
      if mute { memset(p, 0, Int(b.mDataByteSize)) }
    }
  }
}
