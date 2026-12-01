import AVFoundation
import WebRTC

/// Salida de audio propia. La de WebRTC usa el modo de llamada (mono, volumen de
/// voz, microfono); esta reproduce en estereo a 48 kHz como cualquier pelicula.
final class AudioOut: NSObject, RTCAudioDevice {
  private var delegate: RTCAudioDeviceDelegate?
  private var engine: AVAudioEngine?
  private var observers: [NSObjectProtocol] = []

  let deviceInputSampleRate: Double = 48000
  let inputIOBufferDuration: TimeInterval = 0.01
  let inputNumberOfChannels: Int = 1
  let inputLatency: TimeInterval = 0
  let deviceOutputSampleRate: Double = 48000
  var outputIOBufferDuration: TimeInterval { 0.01 }
  let outputNumberOfChannels: Int = 2
  var outputLatency: TimeInterval { AVAudioSession.sharedInstance().outputLatency }

  private(set) var isInitialized = false
  private(set) var isPlayoutInitialized = false
  private(set) var isPlaying = false
  let isRecordingInitialized = false
  let isRecording = false

  func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
    self.delegate = delegate
    isInitialized = true
    let c = NotificationCenter.default
    observers = [
      c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
        let t = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        if t == .ended { self?.restart() }
      },
      c.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in self?.restart() },
      c.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] n in
        // Auriculares conectados o quitados: el motor se para solo.
        if let self, n.object as? AVAudioEngine === self.engine { self.restart() }
      },
    ]
    return true
  }

  func terminateDevice() -> Bool {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    _ = stopPlayout()
    delegate = nil
    isInitialized = false
    isPlayoutInitialized = false
    return true
  }

  func initializePlayout() -> Bool {
    isPlayoutInitialized = true
    return true
  }

  func startPlayout() -> Bool {
    isPlaying = true
    DispatchQueue.main.async { self.run() }
    return true
  }

  func stopPlayout() -> Bool {
    isPlaying = false
    isPlayoutInitialized = false
    DispatchQueue.main.async { self.halt() }
    return true
  }

  func initializeRecording() -> Bool { false }
  func startRecording() -> Bool { false }
  func stopRecording() -> Bool { true }

  private func halt() {
    engine?.stop()
    engine = nil
  }

  private func restart() {
    guard isPlaying else { return }
    halt()
    run()
  }

  private func run() {
    guard isPlaying, engine == nil, let delegate else { return }
    let s = AVAudioSession.sharedInstance()
    try? s.setCategory(.playback, mode: .default, options: [])
    try? s.setPreferredSampleRate(48000)
    try? s.setPreferredIOBufferDuration(0.005)
    try? s.setActive(true)
    guard let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true),
      let mix = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)
    else { return }
    let get = delegate.getPlayoutData
    let src = AVAudioSourceNode(format: fmt) { silence, time, frames, list in
      var flags = AudioUnitRenderActionFlags()
      let st = get(&flags, time, 0, frames, list)
      if st != noErr {
        for b in UnsafeMutableAudioBufferListPointer(list) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
        silence.pointee = true
      }
      return noErr
    }
    let e = AVAudioEngine()
    e.attach(src)
    e.connect(src, to: e.mainMixerNode, format: mix)
    do {
      try e.start()
      engine = e
    } catch {
      NSLog("[Enlace] audio: \(error)")
    }
  }
}
