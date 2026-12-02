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
  /// En el hilo principal: se cerro desde la ventana (no para volver a la app).
  var onClosed: (() -> Void)?
  private var controller: AVPictureInPictureController?
  private let lock = NSLock()
  private var feeding = false
  private var needKey = true
  private var failures = 0
  private var restoring = false
  private var goHome = false
  private(set) var active = false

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
    c.canStartPictureInPictureAutomaticallyFromInline = true
    c.requiresLinearPlayback = true
    controller = c
  }

  var supported: Bool { controller != nil }

  /// Gesto de tres dedos: PiP y a la pantalla de inicio.
  func startAndLeave() {
    guard let controller, !active else { return }
    goHome = true
    controller.startPictureInPicture()
  }

  func stop() {
    controller?.stopPictureInPicture()
  }

  /// Cola de video. false = hace falta un cuadro completo.
  @discardableResult
  func enqueue(_ s: CMSampleBuffer, key: Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard feeding, failures < 3 else { return true }
    if layer.status == .failed {
      failures += 1
      NSLog("[Enlace] PiP: la capa fallo (\(layer.error?.localizedDescription ?? "?"))")
      layer.flush()
      needKey = true
    }
    if needKey && !key { return false }
    needKey = false
    if let a = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true), CFArrayGetCount(a) > 0 {
      let d = unsafeBitCast(CFArrayGetValueAtIndex(a, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    if layer.isReadyForMoreMediaData { layer.enqueue(s) }
    return true
  }

  private func feed(_ on: Bool) {
    lock.lock()
    feeding = on
    needKey = true
    failures = 0
    lock.unlock()
    if on { layer.flush() } else { layer.flushAndRemoveImage() }
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
    active = true
    restoring = false
    feed(true)
    onActive?(true)
    onNeedKey?()
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
    guard goHome else { return }
    goHome = false
    // Lo mismo que el gesto de inicio de iPadOS (app instalada a mano, no de la App Store).
    UIApplication.shared.perform(NSSelectorFromString("suspend"))
  }

  func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError e: Error) {
    goHome = false
    NSLog("[Enlace] PiP no empezo: \(e)")
  }

  func pictureInPictureController(
    _ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void
  ) {
    restoring = true
    done(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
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
