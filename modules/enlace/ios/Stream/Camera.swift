import AVFoundation
import CoreImage
import ImageIO
import UIKit

/// La camara del iPad como webcam del PC: cuadros JPEG de 960 px de lado
/// mayor a 24 fps como mucho (unos 2 Mbps), derechos segun como se sostiene el
/// iPad. En el PC los escribe MoonlightWeb en la camara virtual de OBS ("OBS
/// Virtual Camera"), que los ajusta a 1280×720.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  /// En la cola de la camara: un cuadro listo.
  var onFrame: ((Data) -> Void)?
  /// En el hilo principal: la camara se interrumpio o volvio (segundo plano, otra app).
  var onInterrupted: ((Bool) -> Void)?

  private let session = AVCaptureSession()
  private let output = AVCaptureVideoDataOutput()
  private let queue = DispatchQueue(label: "enlace.camera")
  private let context = CIContext(options: [.useSoftwareRenderer: false])
  private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  private var device: AVCaptureDevice?
  private var rotation: AVCaptureDevice.RotationCoordinator?
  private var rotationWatch: NSKeyValueObservation?
  private var observers: [NSObjectProtocol] = []
  private(set) var running = false
  private(set) var front = true

  static func authorize(_ done: @escaping (Bool) -> Void) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: done(true)
    case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { done(ok) } }
    default: done(false)
    }
  }

  /// En el hilo principal. false = este iPad no tiene esa camara.
  func start(front: Bool = true) -> Bool {
    stop()
    guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: front ? .front : .back),
      let input = try? AVCaptureDeviceInput(device: d)
    else { return false }
    self.front = front
    device = d
    session.beginConfiguration()
    session.inputs.forEach(session.removeInput)
    session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
    if session.canAddInput(input) { session.addInput(input) }
    if session.outputs.isEmpty {
      output.alwaysDiscardsLateVideoFrames = true
      output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
      output.setSampleBufferDelegate(self, queue: queue)
      if session.canAddOutput(output) { session.addOutput(output) }
    }
    // Solo video: la sesion de audio es del microfono y del sonido del PC
    // (AudioOut), la camara no debe tocarla.
    session.automaticallyConfiguresApplicationAudioSession = false
    // Con el iPad en Split View o Stage Manager la camara sigue, si iPadOS lo permite.
    if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
    session.commitConfiguration()
    if let c = output.connection(with: .video), c.isVideoMirroringSupported {
      c.automaticallyAdjustsVideoMirroring = false
      c.isVideoMirrored = false
    }
    let r = AVCaptureDevice.RotationCoordinator(device: d, previewLayer: nil)
    rotation = r
    rotate(r.videoRotationAngleForHorizonLevelCapture)
    rotationWatch = r.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] r, _ in
      let a = r.videoRotationAngleForHorizonLevelCapture
      DispatchQueue.main.async { self?.rotate(a) }
    }
    let c = NotificationCenter.default
    observers = [
      c.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] _ in
        self?.onInterrupted?(true)
      },
      c.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
        self?.onInterrupted?(false)
      },
    ]
    running = true
    queue.async { self.session.startRunning() }
    return true
  }

  func stop() {
    guard running else { return }
    running = false
    rotationWatch = nil
    rotation = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    queue.async { self.session.stopRunning() }
  }

  private func rotate(_ angle: CGFloat) {
    guard let c = output.connection(with: .video), c.isVideoRotationAngleSupported(angle) else { return }
    c.videoRotationAngle = angle
  }

  private static let maxSide: CGFloat = 960
  private static let interval: CFTimeInterval = 1.0 / 24
  /// Solo en la cola de la camara.
  private var lastFrame: CFTimeInterval = 0

  func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
    guard let px = CMSampleBufferGetImageBuffer(s), let onFrame else { return }
    let now = CACurrentMediaTime()
    guard now - lastFrame >= Camera.interval - 0.004 else { return }
    lastFrame = now
    var image = CIImage(cvPixelBuffer: px)
    let side = max(image.extent.width, image.extent.height)
    if side > Camera.maxSide {
      let k = Camera.maxSide / side
      image = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
    }
    let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    guard let jpeg = context.jpegRepresentation(of: image, colorSpace: colorSpace, options: [key: 0.5]) else { return }
    onFrame(jpeg)
  }
}
