import AVKit
import CoreMedia
import UIKit

/// La pantalla del PC en una ventana flotante (PiP) cuando la app pasa a segundo
/// plano. La capa decodifica el HEVC por su cuenta: en segundo plano la app no
/// puede usar Metal, y la capa del sistema si sigue dibujando.
final class Pip: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
  let layer = AVSampleBufferDisplayLayer()
  /// En el hilo principal: true al empezar, false al terminar.
  var onActive: ((Bool) -> Void)?
  /// En el hilo principal: el PiP pide el primer cuadro completo.
  var onNeedKey: (() -> Void)?
  var onUnavailable: (() -> Void)?
  /// En el hilo principal: se cerro desde la ventana (no para volver a la app).
  var onClosed: (() -> Void)?
  private var controller: AVPictureInPictureController?
  private let lock = NSLock()
  private var feeding = false
  private var needKey = true
  private var primed = false
  private var restoring = false
  private var wantsStart = false
  private var starting = false
  private var possible: NSKeyValueObservation?
  private var startTimeout: DispatchWorkItem?
  private(set) var active = false
  /// Activo o a punto: la app no debe cerrar la transmision por estar en segundo plano.
  var busy: Bool { active || starting || wantsStart }
  /// Solo con la transmision en marcha: al ir al inicio o a otra app, iPadOS
  /// pasa la pantalla del PC a la ventana flotante. Fuera de ella, nunca.
  var automatic = false {
    didSet { controller?.canStartPictureInPictureAutomaticallyFromInline = automatic }
  }

  override init() {
    super.init()
    layer.videoGravity = .resizeAspect
    var tb: CMTimebase?
    CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb)
    if let tb {
      CMTimebaseSetTime(tb, time: CMClockGetTime(CMClockGetHostTimeClock()))
      CMTimebaseSetRate(tb, rate: 1)
      layer.controlTimebase = tb
    }
    guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
    let c = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
    c.delegate = self
    c.canStartPictureInPictureAutomaticallyFromInline = false
    c.requiresLinearPlayback = true
    controller = c
    possible = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async { self?.startIfPossible() }
    }
  }

  var supported: Bool { controller != nil }

  func start() {
    guard supported, !active, !starting, !wantsStart else { return }
    wantsStart = true
    onNeedKey?()
    startIfPossible()
    guard wantsStart else { return }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.wantsStart else { return }
      self.clearStartRequest()
      self.onUnavailable?()
    }
    startTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: timeout)
  }

  private func startIfPossible() {
    guard wantsStart, let controller, controller.isPictureInPicturePossible else { return }
    clearStartRequest()
    starting = true
    controller.startPictureInPicture()
  }

  private func clearStartRequest() {
    wantsStart = false
    startTimeout?.cancel()
    startTimeout = nil
  }

  func stop() {
    clearStartRequest()
    controller?.stopPictureInPicture()
  }

  /// La app esta por salir: la capa toma el proximo cuadro completo, para que
  /// la ventana flotante no empiece con una imagen vieja.
  func refresh() {
    lock.lock()
    if !feeding { primed = false }
    needKey = true
    lock.unlock()
    onNeedKey?()
  }

  /// Fin de la transmision: sin inicio automatico y sin la ultima imagen.
  func reset() {
    automatic = false
    stop()
    lock.lock()
    feeding = false
    primed = true
    needKey = true
    lock.unlock()
    layer.flush()
  }

  /// Cola de video. false = hace falta un cuadro completo.
  @discardableResult
  func enqueue(_ s: CMSampleBuffer, key: Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard supported else { return true }
    if layer.status == .failed {
      NSLog("[Enlace] PiP: la capa fallo (\(layer.error?.localizedDescription ?? "?"))")
      layer.flush()
      primed = false
      needKey = true
    }
    guard feeding || !primed else { return true }
    if needKey && !key { return false }
    guard layer.isReadyForMoreMediaData else {
      needKey = true
      return false
    }
    if let a = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true), CFArrayGetCount(a) > 0 {
      let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    layer.enqueue(s)
    primed = true
    needKey = false
    return true
  }

  private func feed(_ on: Bool) {
    lock.lock()
    defer { lock.unlock() }
    feeding = on
    if !on { primed = false }
    needKey = true
  }

  // MARK: - AVPictureInPictureControllerDelegate
  func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
    clearStartRequest()
    starting = true
    restoring = false
    feed(true)
    onNeedKey?()
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
    starting = false
    active = true
    onActive?(true)
  }

  func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError e: Error) {
    clearStartRequest()
    starting = false
    active = false
    feed(false)
    onActive?(false)
    onUnavailable?()
    NSLog("[Enlace] PiP no empezo: \(e)")
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void
  ) {
    restoring = true
    done(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
    starting = false
    active = false
    feed(false)
    onActive?(false)
    // Cerrado con la X de la ventana con la app en segundo plano: fin.
    if !restoring && UIApplication.shared.applicationState == .background { onClosed?() }
    restoring = false
  }

  // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate (en directo, sin pausa)

  func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

  func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
    CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
  }

  func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }

  func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize s: CMVideoDimensions) {}

  func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval i: CMTime, completion: @escaping () -> Void) { completion() }
}
