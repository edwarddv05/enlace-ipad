import AVFoundation
import WebRTC

/// Audio propio. La de WebRTC usa el modo de llamada (mono, volumen de voz);
/// esta reproduce en estereo a 48 kHz como cualquier pelicula, y solo con el
/// microfono abierto pasa al modo con cancelacion de eco.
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
  private(set) var isRecordingInitialized = false
  private(set) var isRecording = false
  /// Abierto desde el menu. Cerrado no se captura nada ni se ve el indicador.
  var micOpen = false {
    didSet { if micOpen != oldValue { DispatchQueue.main.async { self.restart() } } }
  }
  private var converter: AVAudioConverter?

  /// Diagnostico del microfono: cuadros entregados a WebRTC desde que se abrio
  /// y el ultimo problema visto. Lo lee la vista unos segundos despues.
  private(set) var micFrames = 0
  private(set) var micIssue = ""
  private var micFormat = "-"

  var micState: String {
    let cat = AVAudioSession.sharedInstance().category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
    return "abierto=\(micOpen) grabando=\(isRecording) reproduciendo=\(isPlaying) motor=\(engine?.isRunning ?? false) "
      + "categoria=\(cat) entrada=\(micFormat) cuadros=\(micFrames)" + (micIssue.isEmpty ? "" : " problema=\(micIssue)")
  }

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

  func initializeRecording() -> Bool {
    isRecordingInitialized = true
    return true
  }

  func startRecording() -> Bool {
    isRecording = true
    DispatchQueue.main.async { self.restart() }
    return true
  }

  func stopRecording() -> Bool {
    isRecording = false
    isRecordingInitialized = false
    DispatchQueue.main.async { self.restart() }
    return true
  }

  private func halt() {
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    engine = nil
    converter = nil
  }

  private func restart() {
    guard isPlaying else { return }
    halt()
    run()
  }

  private var capturing: Bool { micOpen && isRecording }

  private func run() {
    guard isPlaying, engine == nil, let delegate else { return }
    let s = AVAudioSession.sharedInstance()
    let mic = capturing
    if mic {
      micFrames = 0
      micIssue = ""
      do { try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP]) } catch {
        micIssue = "categoria: \(error.localizedDescription)"
      }
    } else {
      try? s.setCategory(.playback, mode: .default, options: [])
    }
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
    if mic { listen(e) }
    e.attach(src)
    e.connect(src, to: e.mainMixerNode, format: mix)
    do {
      try e.start()
      engine = e
    } catch {
      NSLog("[Enlace] audio: \(error)")
      if mic { micIssue = "motor: \(error.localizedDescription)" }
    }
  }

  /// El microfono a 48 kHz mono, con la cancelacion de eco de iPadOS: sin ella
  /// el PC se oiria a si mismo por el altavoz del iPad.
  private func listen(_ e: AVAudioEngine) {
    let input = e.inputNode
    do { try input.setVoiceProcessingEnabled(true) } catch {
      NSLog("[Enlace] eco: \(error)")
      micIssue = "eco: \(error.localizedDescription)"
    }
    let inFmt = input.outputFormat(forBus: 0)
    micFormat = "\(Int(inFmt.sampleRate))Hz/\(inFmt.channelCount)ch"
    guard inFmt.sampleRate > 0, let want = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true),
      let conv = AVAudioConverter(from: inFmt, to: want), let deliver = delegate?.deliverRecordedData
    else {
      micIssue = "sin entrada utilizable (\(micFormat))"
      return
    }
    converter = conv
    let ratio = 48000 / inFmt.sampleRate
    input.installTap(onBus: 0, bufferSize: 480, format: inFmt) { [weak self] b, _ in
      guard let out = AVAudioPCMBuffer(pcmFormat: want, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * ratio) + 64) else { return }
      var fed = false
      var err: NSError?
      conv.convert(to: out, error: &err) { _, st in
        if fed {
          st.pointee = .noDataNow
          return nil
        }
        fed = true
        st.pointee = .haveData
        return b
      }
      guard err == nil, out.frameLength > 0 else {
        self?.micIssue = "conversion: \(err?.localizedDescription ?? "0 cuadros")"
        return
      }
      var flags = AudioUnitRenderActionFlags()
      var ts = AudioTimeStamp()
      let st = deliver(&flags, &ts, 1, out.frameLength, out.audioBufferList, nil, nil)
      if st == noErr { self?.micFrames += Int(out.frameLength) } else { self?.micIssue = "WebRTC rechazo el audio (\(st))" }
    }
  }
}
