import AVFoundation
import WebRTC

/// Audio propio. La de WebRTC usa el modo de llamada (mono, volumen de voz);
/// esta reproduce en estereo a 48 kHz como cualquier pelicula, y solo con el
/// microfono abierto pasa a grabar.
///
/// Todo el trabajo con la sesion de audio va en una cola propia: activarla o
/// cambiar de ruta tarda cientos de milisegundos, y en el hilo principal eso
/// frenaba el puntero.
final class AudioOut: NSObject, RTCAudioDevice {
  private var delegate: RTCAudioDeviceDelegate?
  private var engine: AVAudioEngine?
  let media = MediaControl()
  private var observers: [NSObjectProtocol] = []
  private let q = DispatchQueue(label: "enlace.audio", qos: .userInitiated)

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
    didSet {
      if micOpen != oldValue {
        q.async {
          self.revivals = 0
          self.restart()
        }
      }
    }
  }
  private var converter: AVAudioConverter?
  /// Cuando arranco el motor: los avisos de cambio de configuracion que llegan
  /// justo despues son del propio arranque y no deben reiniciarlo otra vez.
  private var startedAt: CFTimeInterval = 0

  // Diagnostico del microfono (solo en la cola `q`, salvo micFrames, que lo
  // suma el hilo de la grabacion).
  private var micFrames = 0
  private var micIssue = ""
  private var micFormat = "-"
  private var micRoute = "-"
  private var micEcho = false

  /// En el hilo principal: si el iPad capta audio, y el detalle para el registro del PC.
  func report(_ done: @escaping (Bool, String) -> Void) {
    q.async {
      let cat = AVAudioSession.sharedInstance().category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")
      let line = "abierto=\(self.micOpen) grabando=\(self.isRecording) reproduciendo=\(self.isPlaying) motor=\(self.engine?.isRunning ?? false) "
        + "categoria=\(cat) \(self.micRoute) eco=\(self.micEcho ? "si" : "no") entrada=\(self.micFormat) cuadros=\(self.micFrames) reanudado=\(self.revivals)"
        + (self.micIssue.isEmpty ? "" : " problema=\(self.micIssue)")
      let flowing = self.micFrames > 0
      DispatchQueue.main.async { done(flowing, line) }
    }
  }

  func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
    self.delegate = delegate
    isInitialized = true
    let c = NotificationCenter.default
    observers = [
      c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
        let t = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        if t == .ended { self?.q.async { self?.restart() } }
      },
      c.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
        self?.q.async { self?.restart() }
      },
      c.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] n in
        // El motor se para solo: auriculares conectados o quitados, o la
        // cancelacion de eco, que al activarse cambia la salida justo despues
        // de arrancar (con el altavoz del iPad el microfono se quedaba mudo).
        guard let self, let e = n.object as? AVAudioEngine else { return }
        self.q.async { self.revive(e) }
      },
      c.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] n in
        // Con el microfono abierto, unos AirPods que se conectan o se van
        // cambian si hace falta la cancelacion de eco.
        let r = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
        guard let self, r == .newDeviceAvailable || r == .oldDeviceUnavailable else { return }
        if r == .oldDeviceUnavailable, let was = n.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription,
          MediaControl.hasHeadphones(was), !MediaControl.hasHeadphones(AVAudioSession.sharedInstance().currentRoute) {
          DispatchQueue.main.async { self.media.headphonesGone() }
        }
        self.q.async {
          guard self.capturing, CACurrentMediaTime() - self.startedAt > 1 else { return }
          self.restart()
        }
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
    q.async { self.run() }
    DispatchQueue.main.async { self.media.begin() }
    return true
  }

  func stopPlayout() -> Bool {
    isPlaying = false
    isPlayoutInitialized = false
    q.async { self.halt() }
    return true
  }

  func initializeRecording() -> Bool {
    isRecordingInitialized = true
    return true
  }

  func startRecording() -> Bool {
    isRecording = true
    q.async { self.restart() }
    return true
  }

  func stopRecording() -> Bool {
    isRecording = false
    isRecordingInitialized = false
    q.async { self.restart() }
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

  /// Veces que el motor se paro solo desde que se abrio o cerro el microfono:
  /// un motor que no se mantiene no debe reiniciarse sin fin.
  private var revivals = 0

  /// El motor actual se paro solo: primero el mismo motor otra vez (lo normal
  /// tras el cambio de la cancelacion de eco), y si no arranca, uno nuevo.
  private func revive(_ e: AVAudioEngine) {
    guard e === engine, isPlaying, !e.isRunning else { return }
    // Un motor que llevaba rato bien (unos auriculares quitados): cuenta de cero.
    if CACurrentMediaTime() - startedAt > 10 { revivals = 0 }
    guard revivals < 5 else { return }
    revivals += 1
    do {
      try e.start()
      startedAt = CACurrentMediaTime()
      return
    } catch {
      NSLog("[Enlace] audio reanudar: \(error)")
      if capturing { micIssue = "el motor se paro: \(error.localizedDescription)" }
    }
    restart()
  }

  private var capturing: Bool { micOpen && isRecording }

  private func run() {
    guard isPlaying, engine == nil, let delegate else { return }
    let s = AVAudioSession.sharedInstance()
    var mic = capturing
    if mic {
      micFrames = 0
      micIssue = ""
      micEcho = false
      if AVAudioApplication.shared.recordPermission != .granted {
        micIssue = "sin permiso del microfono"
        mic = false
      }
    }
    if mic {
      // Solo A2DP: los AirPods siguen en alta calidad y la voz sale del
      // microfono del iPad. El modo manos libres (HFP) bajaria el sonido del
      // PC a calidad de telefono y le quitaria ancho de banda al mouse Bluetooth.
      do { try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP]) } catch {
        micIssue = "categoria: \(error.localizedDescription)"
        mic = false
      }
    }
    if !mic { try? s.setCategory(.playback, mode: .default, options: []) }
    try? s.setPreferredSampleRate(48000)
    try? s.setPreferredIOBufferDuration(0.005)
    do { try s.setActive(true) } catch {
      NSLog("[Enlace] audio activar: \(error)")
      if mic { micIssue = "activar: \(error.localizedDescription)" }
    }
    if mic {
      if let builtIn = s.availableInputs?.first(where: { $0.portType == .builtInMic }) { try? s.setPreferredInput(builtIn) }
      let outs = s.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+")
      let ins = s.currentRoute.inputs.map(\.portType.rawValue).joined(separator: "+")
      micRoute = "salida=\(outs.isEmpty ? "-" : outs) entrada=\(ins.isEmpty ? "-" : ins) disponible=\(s.isInputAvailable)"
      if start(delegate, mic: true) { return }
      // Sin microfono, pero el sonido del PC sigue: antes se cortaba todo.
      try? s.setCategory(.playback, mode: .default, options: [])
      try? s.setActive(true)
    }
    _ = start(delegate, mic: false)
  }

  private func start(_ delegate: RTCAudioDeviceDelegate, mic: Bool) -> Bool {
    guard let fmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true),
      let mix = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)
    else { return false }
    let get = delegate.getPlayoutData
    let media = media
    let src = AVAudioSourceNode(format: fmt) { silence, time, frames, list in
      var flags = AudioUnitRenderActionFlags()
      let st = get(&flags, time, 0, frames, list)
      if st != noErr {
        for b in UnsafeMutableAudioBufferListPointer(list) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
        silence.pointee = true
      } else {
        media.filter(list)
      }
      return noErr
    }
    let e = AVAudioEngine()
    if mic, !listen(e) { return false }
    e.attach(src)
    e.connect(src, to: e.mainMixerNode, format: mix)
    do {
      try e.start()
      engine = e
      startedAt = CACurrentMediaTime()
      // Por si el aviso de que se paro no llega: se mira una vez mas.
      q.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.revive(e) }
      return true
    } catch {
      NSLog("[Enlace] audio: \(error)")
      if mic {
        micIssue = "motor: \(error.localizedDescription)"
        e.inputNode.removeTap(onBus: 0)
        converter = nil
      }
      return false
    }
  }

  /// El microfono a 48 kHz mono. La cancelacion de eco de iPadOS solo hace
  /// falta si el sonido sale por el altavoz del iPad (si no, el PC se oiria a
  /// si mismo); con AirPods o auriculares no hay eco, y ademas con salida
  /// Bluetooth deja la entrada sin formato (0 Hz) y el motor no arranca.
  private func listen(_ e: AVAudioEngine) -> Bool {
    let input = e.inputNode
    let s = AVAudioSession.sharedInstance()
    let speaker = s.currentRoute.outputs.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    if speaker {
      do {
        try input.setVoiceProcessingEnabled(true)
        micEcho = true
      } catch {
        NSLog("[Enlace] eco: \(error)")
      }
    }
    var inFmt = input.outputFormat(forBus: 0)
    if inFmt.sampleRate == 0, micEcho {
      try? input.setVoiceProcessingEnabled(false)
      micEcho = false
      inFmt = input.outputFormat(forBus: 0)
    }
    micFormat = "\(Int(inFmt.sampleRate))Hz/\(inFmt.channelCount)ch"
    guard inFmt.sampleRate > 0, inFmt.channelCount > 0,
      let want = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true),
      let conv = AVAudioConverter(from: inFmt, to: want), let deliver = delegate?.deliverRecordedData
    else {
      micIssue = "sin entrada utilizable (\(micFormat))"
      return false
    }
    converter = conv
    let ratio = 48000 / inFmt.sampleRate
    var reported = false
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
      var problem: String?
      if err == nil, out.frameLength > 0 {
        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        let st = deliver(&flags, &ts, 1, out.frameLength, out.audioBufferList, nil, nil)
        if st == noErr { self?.micFrames += Int(out.frameLength) } else { problem = "WebRTC rechazo el audio (\(st))" }
      } else {
        problem = "conversion: \(err?.localizedDescription ?? "0 cuadros")"
      }
      // Una sola vez por apertura, y en la cola del audio.
      if let problem, !reported {
        reported = true
        self?.q.async { self?.micIssue = problem }
      }
    }
    return true
  }
}
