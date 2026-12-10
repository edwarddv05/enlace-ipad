import CryptoKit
import Foundation
import Network
import QuartzCore
import Security
import UIKit
import WebRTC

struct StreamConfig {
  var host: String
  var hostOs: String
  var hostId: String
  var appId: Int
  var quitDesktopOnExit: Bool
  var width: Int
  var height: Int
  var fps: Int
  var kbps: Int
  var chroma444: Bool
  var tcpOnly: Bool
  /// Modo ventanas: la pantalla virtual es un lienzo con las ventanas que abre
  /// el iPad, y los monitores del PC siguen encendidos.
  var windows = false
  var saver = SaverOptions()
}

/// Quien recibe los cuadros decodificados: la pantalla completa o el lienzo.
protocol FrameSink: AnyObject {
  func submit(_ b: CVPixelBuffer)
  func stop()
  var paused: Bool { get set }
}

struct StreamStats {
  var fps = 0
  var mbps = 0.0
  var rttMs = 0
  var lost = 0
  var width = 0
  var height = 0
  var chroma444 = false
  var path = ""
}

/// Una transmision: arranque, negociacion firmada, video y entrada. Todo en el
/// hilo principal salvo el video, que va por su propia cola.
final class StreamSession: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
  let api: Api
  let config: StreamConfig
  let renderer: FrameSink
  var onState: ((String) -> Void)?
  var onOpen: (() -> Void)?
  var onMessage: (([String: Any]) -> Void)?
  var onEnd: ((String, String) -> Void)?
  /// Lo que llega por el canal de ventanas (id 8).
  var onWindows: (([String: Any]) -> Void)?
  /// El modo ahorro se encendio o apago, y si fue por la red (no por el menu).
  var onSaver: ((_ on: Bool, _ byNetwork: Bool) -> Void)?
  private(set) var saving = false
  /// El PC sabe cambiar de calidad en marcha (enlacecaps).
  private(set) var saverSupported = false
  /// Lo elegido en el menu: manda sobre lo automatico hasta el final.
  private var saverChoice: Bool?
  private var saverWatch = SaverWatch()
  private var lowData = false
  private var pathMonitor: NWPathMonitor?
  private var openedMs = 0.0
  /// Cuadros perdidos de los videos de las ventanas, desde el ultimo aviso.
  private var windowsLost = 0
  /// Donde esta el mouse (id 9, negociado): sin orden y sin reenviar nada, asi
  /// un paquete perdido no frena a los siguientes. Solo si el PC lo anuncia.
  private var motionCh: RTCDataChannel?
  private var motionAnnounced = false
  private var quitDesktop = false
  private(set) var stats = StreamStats()
  private(set) var open = false
  /// El PC acepta el microfono; si no, por que (mic_why).
  private(set) var micAllowed = false
  private(set) var micWhy = ""
  private var micTrack: RTCAudioTrack?

  private static let sslReady: Bool = RTCInitializeSSL()
  private var audio: AudioOut?
  private var factory: RTCPeerConnectionFactory?
  private var pc: RTCPeerConnection?
  private var videoCh: RTCDataChannel?
  private var inputCh: RTCDataChannel?
  /// Archivos pegados (id 6, negociado): su propio flujo SCTP, para que un
  /// envio grande no retrase el mouse ni el teclado. Solo se usa si el PC lo
  /// anuncia en clipboardcaps; si no, los archivos van por el de entrada.
  private var filesCh: RTCDataChannel?
  private var filesChannelAnnounced = false
  /// La camara del iPad (id 7, negociado): sin orden y sin reenviar lo que
  /// tarda mas de 150 ms. Solo se usa si el PC la anuncia en cameracaps.
  private var cameraCh: RTCDataChannel?
  /// El modo ventanas (id 8, negociado): mensajes con EnlacePC, en orden.
  private var windowsCh: RTCDataChannel?
  /// Lo que se mando antes de que abriera.
  private var windowsQueue: [[String: Any]] = []
  private var ws: URLSessionWebSocketTask?
  /// El modo -tcp del PC ofrece UDP y TCP a la vez: ICE prueba los dos en la
  /// misma conexion y se queda con UDP si llega. Sin reabrir la sesion ni
  /// esperar a que UDP falle. Solo TCP descarta los candidatos UDP.
  /// El segundo intento es un reintento por si la negociacion se corta.
  private var modes: [String] {
    config.tcpOnly ? ["webrtc-dc-tcp"] : ["webrtc-dc-tcp", "webrtc-dc-udp"]
  }
  private var attempt = 0
  private var slot = -1
  private var started = false
  /// Terminada: puede faltar la respuesta del PC al cierre del escritorio.
  private(set) var ended = false
  private var iceServers: [RTCIceServer] = []
  private var iceTimeout = 10.0
  private var iceConnected = false
  private var nonceB = Data()
  private var remoteSet = false
  private var heldCandidates: [(String, String)] = []
  private var timers: [Timer] = []
  private var pingSeq = 0
  private var pings: [Int: Double] = [:]

  // Solo en `video`.
  private let video = DispatchQueue(label: "enlace.video", qos: .userInteractive)
  private let assembler = FrameAssembler()
  private var gate = FrameGate()
  private var meter = LinkMeter()
  private let decoder = Decoder()
  private var bytes = 0
  private var lastFrameMs = 0.0
  private var dropsSeen = 0
  private var lostTold = 0
  private var pipKeyAskedMs = 0.0

  init(api: Api, config: StreamConfig, renderer: FrameSink) {
    self.api = api
    self.config = config
    self.renderer = renderer
    super.init()
    _ = Self.sslReady
    decoder.onFrame = { [weak renderer] in renderer?.submit($0) }
    decoder.onError = { [weak self] _ in
      self?.video.async {
        self?.gate.broken()
        self?.askKeyIfNeeded()
      }
    }
  }

  static func nowMs() -> Double { CACurrentMediaTime() * 1000 }

  // MARK: - Arranque

  func start() {
    onState?("Iniciando el escritorio…")
    let body: [String: Any] = [
      "appId": config.appId, "client_uniqueid": Identity.clientId, "ride_out_loss": false, "ref_invalidation": false,
      "crops_to_frame": false, "client_refresh_mhz": config.fps * 1000, "client_vsync": true, "client_tearing_real": false, "mwsr_map": false,
      "video_codec": "hevc", "codec_auto": false, "hdr_enabled": false, "chroma_444_enabled": config.chroma444, "stream_fps": config.fps,
      "stream_bitrate": config.kbps, "stream_bitrate_auto": false, "stream_height": config.height,
      "stream_aspect": "\(config.width):\(config.height)", "follow_display_shape": true, "stream_fit_box": true, "stream_allow_upscale": true,
      "stream_match_display": true, "stream_fallback_width": 0, "stream_fallback_height": 0, "mic_enabled": true,
      // Solo la pantalla del iPad: las del PC se apagan mientras dura. En el
      // modo ventanas siguen encendidas: alli se quedan las que no se abren.
      "others_off": !config.windows,
      "transport_mode": modes[attempt],
    ]
    Task { @MainActor in
      do {
        let r = try await api.start(host: config.host, appId: config.appId, body: body)
        started = true
        slot = r["slot"] as? Int ?? -1
        micAllowed = r["mic"] as? Bool == true
        micWhy = r["mic_why"] as? String ?? ""
        if ended {
          // Se cerro mientras el PC abria el escritorio: hay que soltarlo.
          try? await api.quit(host: config.host, slot: slot, quitApp: quitDesktop)
          return
        }
        let mode = r["transport_mode"] as? String ?? r["transport"] as? String ?? ""
        guard r["transport"] as? String == "webrtc" else {
          return finish("error", "El PC eligio un modo que la app no usa (\(mode)).")
        }
        if let c = r["videoCodec"] as? String, !c.lowercased().contains("hevc"), !c.lowercased().contains("265") {
          return finish("error", "El PC envia \(c) y la app solo decodifica HEVC.")
        }
        stats.width = r["stream_width"] as? Int ?? 0
        stats.height = r["stream_height"] as? Int ?? 0
        connect(r["signalingUrl"] as? String ?? "/ws")
      } catch let e as EnlaceError {
        finish(e.code == "pin" ? "pin" : "error", e.message)
      } catch {
        finish("error", error.localizedDescription)
      }
    }
  }

  private func connect(_ path: String) {
    onState?("Conectando…")
    var n = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, n.count, &n) == errSecSuccess, let spki = try? Identity.key().publicKey.derRepresentation,
      Identity.hostKey(config.hostId) != nil
    else { return finish("pin", EnlaceError.needsPin.message) }
    nonceB = Data(n)
    do {
      let t = try api.socket(path)
      ws = t
      t.resume()
      signal(["type": "hello", "protocol": Wire.proto, "key_id": Wire.keyId(spki: spki), "nonce": nonceB.base64EncodedString()])
      listen(t)
    } catch { return finish("error", error.localizedDescription) }
    // Incluye la espera por el servidor, no solo la de ICE.
    let a = attempt
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
      guard let self, self.attempt == a, !self.open else { return }
      self.retry("El PC no completo la conexion.")
    }
  }

  private func signal(_ o: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) else { return }
    ws?.send(.string(s)) { _ in }
  }

  private func listen(_ t: URLSessionWebSocketTask) {
    t.receive { [weak self] r in
      DispatchQueue.main.async {
        guard let self, t === self.ws, !self.ended else { return }
        switch r {
        case .success(let m):
          var d: Data?
          if case .string(let s) = m { d = Data(s.utf8) }
          if case .data(let x) = m { d = x }
          if let d, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { self.handle(o) }
          self.listen(t)
        case .failure(let e):
          guard !self.open else { return }
          let why = t.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
          if t.closeCode == .policyViolation && why.contains("pairing") { return self.finish("pin", EnlaceError.needsPin.message) }
          // Con ICE conectado, los canales pueden abrirse aun sin el socket.
          if !self.iceConnected { self.retry("Se corto la negociacion: \(why.isEmpty ? e.localizedDescription : why)") }
        }
      }
    }
  }

  private func handle(_ m: [String: Any]) {
    switch m["type"] as? String {
    case "ice-config":
      iceServers = ((m["iceServers"] as? [[String: Any]]) ?? []).compactMap { s in
        let urls = (s["urls"] as? [String]) ?? (s["urls"] as? String).map { [$0] } ?? []
        let stun = urls.filter { $0.hasPrefix("stun:") }
        return stun.isEmpty ? nil : RTCIceServer(urlStrings: stun)
      }
      if let t = m["iceTimeoutMs"] as? Double { iceTimeout = min(max(t, 3000), 30000) / 1000 }
      makePeer()
    case "sdp": offer(m)
    case "ice":
      if let c = m["candidate"] as? String { remoteCandidate(c, m["mid"] as? String ?? "0") }
    case "error": retry(m["message"] as? String ?? m["error"] as? String ?? "El PC rechazo la conexion.")
    default: break
    }
  }

  private func makePeer() {
    guard pc == nil else { return }
    let a = AudioOut()
    a.media.press = { [weak self] in self?.pressPlayPause() ?? false }
    let f = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: a)
    let c = RTCConfiguration()
    c.iceServers = iceServers
    c.bundlePolicy = .maxBundle
    c.rtcpMuxPolicy = .require
    c.sdpSemantics = .unifiedPlan
    c.tcpCandidatePolicy = .enabled
    c.continualGatheringPolicy = .gatherOnce
    c.audioJitterBufferFastAccelerate = true
    guard let p = f.peerConnection(with: c, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: self) else {
      return finish("error", "No se pudo crear la conexion.")
    }
    let v = RTCDataChannelConfiguration()
    v.isNegotiated = true
    v.channelId = 0
    v.isOrdered = true
    v.maxPacketLifeTime = 500
    let i = RTCDataChannelConfiguration()
    i.isNegotiated = true
    i.channelId = 2
    i.isOrdered = true
    let fc = RTCDataChannelConfiguration()
    fc.isNegotiated = true
    fc.channelId = 6
    fc.isOrdered = true
    let cc = RTCDataChannelConfiguration()
    cc.isNegotiated = true
    cc.channelId = 7
    cc.isOrdered = false
    cc.maxPacketLifeTime = 150
    let wc = RTCDataChannelConfiguration()
    wc.isNegotiated = true
    wc.channelId = 8
    wc.isOrdered = true
    let mc = RTCDataChannelConfiguration()
    mc.isNegotiated = true
    mc.channelId = 9
    mc.isOrdered = false
    mc.maxRetransmits = 0
    audio = a
    factory = f
    pc = p
    videoCh = p.dataChannel(forLabel: "video", configuration: v)
    inputCh = p.dataChannel(forLabel: "input", configuration: i)
    filesCh = p.dataChannel(forLabel: "files", configuration: fc)
    cameraCh = p.dataChannel(forLabel: "camera", configuration: cc)
    motionCh = p.dataChannel(forLabel: "motion", configuration: mc)
    if config.windows { windowsCh = p.dataChannel(forLabel: "windows", configuration: wc) }
    videoCh?.delegate = self
    inputCh?.delegate = self
    filesCh?.delegate = self
    cameraCh?.delegate = self
    windowsCh?.delegate = self
  }

  /// La firma del PC se comprueba ANTES de aceptar nada de su oferta.
  private func offer(_ m: [String: Any]) {
    guard let sdp = m["sdp"] as? String else { return }
    guard let key = Identity.hostKey(config.hostId) else { return finish("pin", EnlaceError.needsPin.message) }
    guard let sig = m["sig"] as? String, let n = m["nonce"] as? String, let nonceH = Data(base64Encoded: n), let fpH = Wire.fingerprint(sdp),
      (m["host_id"] as? String ?? config.hostId) == config.hostId, let spki = try? Identity.key().publicKey.derRepresentation,
      Identity.verify(
        sig, Wire.hostMessage(hostId: config.hostId, keyId: Wire.keyId(spki: spki), nonceB: nonceB, fingerprint: fpH), key)
    else { return finish("identity", EnlaceError.identity.message) }
    makePeer()
    guard let pc else { return }
    let hostId = config.hostId
    func fail(_ e: Error) { DispatchQueue.main.async { [weak self] in self?.retry("Negociacion: \(e.localizedDescription)") } }
    let remoteSdp = config.tcpOnly ? Wire.tcpCandidatesOnly(sdp) : sdp
    pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: remoteSdp)) { [weak self] e in
      if let e { return fail(e) }
      DispatchQueue.main.async {
        guard let self, pc === self.pc else { return }
        self.remoteSet = true
        self.heldCandidates.forEach { self.addCandidate($0.0, $0.1) }
        self.heldCandidates = []
        self.attachMic(pc, offer: sdp)
        pc.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { a, e in
          if let e { return fail(e) }
          guard let a else { return }
          let mine = RTCSessionDescription(type: .answer, sdp: Wire.opusStereo(a.sdp))
          pc.setLocalDescription(mine) { e in
            if let e { return fail(e) }
            DispatchQueue.main.async {
              let local = pc.localDescription?.sdp ?? mine.sdp
              guard let fp = Wire.fingerprint(local),
                let s = try? Identity.sign(Wire.clientMessage(hostId: hostId, nonceH: nonceH, hostFingerprint: fpH, fingerprint: fp))
              else { return self.finish("identity", EnlaceError.identity.message) }
              let answer = self.config.tcpOnly ? Wire.tcpCandidatesOnly(local) : local
              self.signal(["type": "sdp", "sdp": answer, "sig": s])
              let at = self.attempt
              DispatchQueue.main.asyncAfter(deadline: .now() + self.iceTimeout) { [weak self] in
                guard let self, self.attempt == at, !self.iceConnected, !self.open else { return }
                let message = self.config.tcpOnly
                  ? "No se pudo conectar por TCP. Puedes volver a Automático en Ajustes."
                  : "No hubo camino directo hasta el PC."
                self.retry(message)
              }
            }
          }
        }
      }
    }
  }

  /// Con el audio ofrecido en los dos sentidos, la respuesta lleva el microfono
  /// (cerrado hasta que se abra desde el menu).
  private func attachMic(_ pc: RTCPeerConnection, offer sdp: String) {
    let audioBoth = sdp.components(separatedBy: "\nm=").contains { $0.hasPrefix("audio") && $0.contains("a=sendrecv") }
    guard audioBoth, let f = factory,
      let t = pc.transceivers.first(where: { $0.mediaType == .audio })
    else { return }
    micAllowed = true
    let track = f.audioTrack(with: f.audioSource(with: nil), trackId: "mic")
    track.isEnabled = audio?.micOpen ?? false
    t.sender.track = track
    var e: NSError?
    t.setDirection(.sendRecv, error: &e)
    if let e { NSLog("[Enlace] microfono: \(e)") }
    micTrack = track
  }

  var micOpen: Bool { audio?.micOpen ?? false }
  /// En el hilo principal: si el iPad esta captando audio, y el detalle para
  /// el registro del PC.
  func micReport(_ done: @escaping (Bool, String) -> Void) {
    guard let audio else { return done(false, "sin audio") }
    audio.report { [weak self] flowing, line in
      done(flowing, line + " pista=\(self?.micTrack?.isEnabled ?? false)")
    }
  }

  func setMic(_ on: Bool) {
    audio?.micOpen = on
    micTrack?.isEnabled = on
  }

  private func remoteCandidate(_ c: String, _ mid: String) {
    if remoteSet { addCandidate(c, mid) } else { heldCandidates.append((c, mid)) }
  }

  private func addCandidate(_ c: String, _ mid: String) {
    guard allowsCandidate(c) else { return }
    let s = c.hasPrefix("a=") ? String(c.dropFirst(2)) : c
    pc?.add(RTCIceCandidate(sdp: s, sdpMLineIndex: 0, sdpMid: mid)) { _ in }
  }

  private func allowsCandidate(_ candidate: String) -> Bool {
    !candidate.isEmpty && !candidate.contains(" typ relay") &&
      (!config.tcpOnly || Wire.isTcpCandidate(candidate))
  }

  /// El siguiente transporte, o el final si no queda otro.
  private func retry(_ why: String) {
    guard !ended, !open else { return }
    NSLog("[Enlace] intento \(attempt): \(why)")
    closePeer()
    attempt += 1
    guard attempt < modes.count else {
      return finish("error", why)
    }
    start()
  }

  private func closePeer() {
    ws?.cancel(with: .normalClosure, reason: nil)
    ws = nil
    videoCh?.delegate = nil
    inputCh?.delegate = nil
    filesCh?.delegate = nil
    videoCh = nil
    inputCh = nil
    filesCh = nil
    filesChannelAnnounced = false
    motionCh = nil
    motionAnnounced = false
    saverSupported = false
    cameraCh?.delegate = nil
    cameraCh = nil
    windowsCh?.delegate = nil
    windowsCh = nil
    pc?.delegate = nil
    pc?.close()
    pc = nil
    micTrack = nil
    factory = nil
    audio?.media.end()
    audio = nil
    remoteSet = false
    iceConnected = false
    heldCandidates = []
  }

  // MARK: - Final

  /// Cierra y avisa al PC. reason: user, background, error, pin, identity,
  /// takeover, revoked, host-ended, lost.
  func finish(_ reason: String, _ message: String = "") {
    guard !ended else { return }
    quitDesktop = reason == "user" && config.quitDesktopOnExit
    ended = true
    open = false
    timers.forEach { $0.invalidate() }
    timers = []
    pathMonitor?.cancel()
    pathMonitor = nil
    renderer.stop()
    let api = api, host = config.host, slot = slot
    closePeer()
    video.async { self.decoder.reset() }
    if started && quitDesktop {
      onState?("Cerrando el escritorio…")
      let bg = UIApplication.shared.beginBackgroundTask()
      Task { @MainActor in
        defer { UIApplication.shared.endBackgroundTask(bg) }
        do {
          try await api.quit(host: host, slot: slot, quitApp: true)
          onEnd?(reason, message)
        } catch {
          onEnd?("error", "El PC no confirmó el cierre del escritorio. \(error.localizedDescription)")
        }
      }
      return
    }
    // Al irse a segundo plano se deja el escritorio abierto para volver a el.
    if started, reason == "user" || reason == "error" {
      let bg = UIApplication.shared.beginBackgroundTask()
      Task { @MainActor in
        try? await api.quit(host: host, slot: slot)
        UIApplication.shared.endBackgroundTask(bg)
      }
    }
    onEnd?(reason, message)
  }

  // MARK: - Entrada

  func send(_ o: [String: Any]) {
    _ = transmit(o)
  }

  /// false = el canal de entrada no esta abierto o no admite mas datos.
  func transmit(_ o: [String: Any]) -> Bool { transmit(o, on: inputCh) }

  /// El PC tiene el canal rapido del mouse y esta abierto.
  var motionReady: Bool { motionAnnounced && motionCh?.readyState == .open }

  /// Donde esta el mouse. Con avisos esperando salir se salta: el siguiente
  /// lleva lo mismo y mas.
  func transmitMotion(_ o: [String: Any]) {
    guard let c = motionCh, c.bufferedAmount < 2048 else { return }
    _ = transmit(o, on: c)
  }

  // MARK: - Modo ahorro

  /// Desde el menu.
  func setSaver(_ on: Bool) {
    saverChoice = on
    refreshSaver(byNetwork: false)
  }

  private func refreshSaver(byNetwork: Bool) {
    let want = saverChoice ?? (config.saver.mode == "always" || (config.saver.mode == "auto" && (lowData || saverWatch.on)))
    let on = want && saverSupported
    guard open, on != saving else { return }
    saving = on
    applyLink()
    onSaver?(on, byNetwork)
  }

  /// La calidad de ahora: la normal o la del modo ahorro. El PC la cambia
  /// entre dos cuadros, sin reconectar.
  private func applyLink() {
    guard open, saverSupported else { return }
    let s = config.saver
    let fps = saving ? min(s.fps, config.fps) : config.fps
    send([
      "type": "enlacelink", "saver": saving, "kbps": saving ? min(s.kbps, config.kbps) : config.kbps, "fps": saving ? fps : 0,
      "qp": saving ? s.qp : 21, "floor": 1500, "audio": saving ? s.audioKbps : 0, "still": saving ? 4 : 10,
    ])
    send(["type": "framefloor", "fps": fps])
  }

  /// Hilo principal: un video de ventana perdio cuadros.
  func windowLost(_ n: Int) { windowsLost += n }

  /// iPadOS avisa si la red tiene puesto «Modo de datos reducidos».
  private func watchLowData() {
    guard pathMonitor == nil else { return }
    let m = NWPathMonitor()
    m.pathUpdateHandler = { [weak self] p in
      let low = p.isConstrained
      DispatchQueue.main.async {
        guard let self, !self.ended, self.lowData != low else { return }
        self.lowData = low
        self.refreshSaver(byNetwork: true)
      }
    }
    m.start(queue: DispatchQueue(label: "enlace.path"))
    pathMonitor = m
  }

  /// Cada medio segundo: ¿va mal la red? Hilo principal.
  private func judgeLink(rise: Int, lost: Int) {
    let now = Self.nowMs()
    guard saverSupported, now - openedMs > 5000 else { return }
    let waiting = pings.values.min().map { now - $0 } ?? 0
    saverWatch.tick(bad: rise >= 60 || lost > 0 || stats.rttMs > 250 || waiting > 1000, nowMs: now)
    refreshSaver(byNetwork: true)
  }

  /// La tecla multimedia Reproducir/Pausa (VK_MEDIA_PLAY_PAUSE).
  private func pressPlayPause() -> Bool {
    let key: [String: Any] = [
      "keyCode": 0xb3, "code": "MediaPlayPause", "key": "MediaPlayPause", "char": NSNull(), "nonUs": false, "dead": false, "hold": false,
      "gaming": false, "altGraph": false, "ctrlKey": false, "shiftKey": false, "altKey": false, "metaKey": false,
    ]
    guard transmit(key.merging(["type": "keydown"]) { $1 }) else { return false }
    return transmit(key.merging(["type": "keyup"]) { $1 })
  }

  /// Los archivos del portapapeles: por su canal si el PC lo tiene.
  func transmitFile(_ o: [String: Any]) -> Bool {
    transmit(o, on: filesChannelAnnounced && filesCh?.readyState == .open ? filesCh : inputCh)
  }

  /// Un cuadro de la camara. Desde cualquier hilo. false = canal cerrado o
  /// con medio segundo de cuadros por salir: este se descarta.
  /// Comparte la conexion con el mouse y el teclado: con mas de un cuadro
  /// esperando se salta este, para que la entrada nunca haga cola detras de
  /// imagenes (eso era el retraso del puntero con la camara abierta).
  func transmitCamera(_ jpeg: Data) -> Bool {
    guard let c = cameraCh, c.readyState == .open, c.bufferedAmount < 32 * 1024 else { return false }
    return c.sendData(RTCDataBuffer(data: jpeg, isBinary: true))
  }

  /// La camara se apago en el iPad: el PC muestra la imagen de espera de OBS.
  func cameraOff() {
    guard let c = cameraCh, c.readyState == .open, let d = try? JSONSerialization.data(withJSONObject: ["type": "camera", "on": false]) else { return }
    c.sendData(RTCDataBuffer(data: d, isBinary: false))
  }

  /// Un mensaje para EnlacePC; espera a que el canal abra.
  func sendWindows(_ o: [String: Any]) {
    var m = o
    m["type"] = "win"
    guard let c = windowsCh, c.readyState == .open else {
      if windowsQueue.count < 64 { windowsQueue.append(m) }
      return
    }
    _ = transmit(m, on: c)
  }

  /// El canal del video propio de una ventana (modo ventanas): negociado,
  /// con el mismo trato que el del video principal.
  func windowVideoChannel(_ channelId: Int) -> RTCDataChannel? {
    guard let pc, !ended else { return nil }
    let c = RTCDataChannelConfiguration()
    c.isNegotiated = true
    c.channelId = Int32(channelId)
    c.isOrdered = true
    c.maxPacketLifeTime = 500
    return pc.dataChannel(forLabel: "enlace-win-\(channelId)", configuration: c)
  }

  private func flushWindows() {
    guard let c = windowsCh, c.readyState == .open else { return }
    let q = windowsQueue
    windowsQueue = []
    q.forEach { _ = transmit($0, on: c) }
  }

  private func transmit(_ o: [String: Any], on channel: RTCDataChannel?) -> Bool {
    guard let c = channel, c.readyState == .open, let d = try? JSONSerialization.data(withJSONObject: o) else { return false }
    return c.sendData(RTCDataBuffer(data: d, isBinary: false))
  }

  // MARK: - Video

  private func chunk(_ d: Data) {
    bytes += d.count
    let f = assembler.push(d)
    if assembler.dropped != dropsSeen {
      dropsSeen = assembler.dropped
      gate.broken()
    }
    guard let f else { return askKeyIfNeeded() }
    let now = Self.nowMs()
    meter.arrival(hostMs: f.hostMs, nowMs: now)
    lastFrameMs = now
    if gate.accept(id: f.id, key: f.key) {
      do { try decoder.decode(f.data, key: f.key) } catch {
        NSLog("[Enlace] decodificador: \(error)")
        gate.broken()
      }
    }
    askKeyIfNeeded()
  }

  /// La ventana flotante recibe cada cuadro comprimido.
  func attach(_ pip: Pip) {
    decoder.onSample = { [weak self, weak pip] s, key in
      guard let self, let pip, !pip.enqueue(s, key: key) else { return }
      let now = Self.nowMs()
      guard now - self.pipKeyAskedMs > 500 else { return }
      self.pipKeyAskedMs = now
      DispatchQueue.main.async { self.send(["type": "requestidr"]) }
    }
  }

  func requestKey() { send(["type": "requestidr"]) }

  /// En segundo plano solo dibuja la ventana flotante; al volver, el
  /// decodificador propio empieza de nuevo desde un cuadro completo.
  func background(_ on: Bool) {
    renderer.paused = on
    video.async {
      self.decoder.local = !on
      if !on {
        self.decoder.reset()
        self.gate.broken()
      }
    }
    if !on {
      // Los pings sin respuesta de mientras no dicen nada de la red.
      pings = [:]
      saverWatch.forget()
      requestKey()
    }
  }

  private func askKeyIfNeeded() {
    if gate.shouldAsk(nowMs: Self.nowMs()) { DispatchQueue.main.async { self.send(["type": "requestidr"]) } }
  }

  private func opened() {
    guard !open, !ended, videoCh?.readyState == .open, inputCh?.readyState == .open else { return }
    open = true
    openedMs = Self.nowMs()
    ws?.cancel(with: .normalClosure, reason: nil)
    ws = nil
    // En el modo ventanas se ve el puntero del iPad: el del PC no se dibuja.
    send(["type": "cursormode", "composite": !config.windows, "cursorPx": 0])
    // Los fps elegidos son constantes: sin esto el host de MoonlightWeb solo
    // manda un cuadro cuando algo cambia en pantalla (30-45 fps con un video o
    // el escritorio quieto). Tras dos segundos sin cambios el PC los reduce
    // (applyLink). Apollo hace lo mismo con su minimum_fps_target.
    send(["type": "framefloor", "fps": config.fps])
    send(["type": "requestidr"])
    func every(_ s: Double, _ f: @escaping () -> Void) {
      let t = Timer(timeInterval: s, repeats: true) { _ in f() }
      RunLoop.main.add(t, forMode: .common)
      timers.append(t)
    }
    every(0.5) { [weak self] in self?.tick() }
    every(2) { [weak self] in
      self?.ping()
      self?.refreshPath()
    }
    ping()
    if config.saver.mode == "auto" { watchLowData() }
    onOpen?()
    // El PC pudo anunciarse antes de que abriera el canal del video.
    applyLink()
    refreshSaver(byNetwork: false)
  }

  private var beats = 0
  private func tick() {
    beats += 1
    let second = beats % 2 == 0
    video.async { [weak self] in
      guard let self else { return }
      let now = Self.nowMs()
      let r = self.meter.close(nowMs: now)
      let lost = self.gate.lost + self.assembler.dropped
      // El PC quiere los perdidos desde el ultimo aviso, no el total: con el
      // total, tras la primera perdida creia que la red seguia mal.
      let newLost = max(0, lost - self.lostTold)
      self.lostTold = lost
      let b = self.bytes
      if second { self.bytes = 0 }
      let size = self.decoder.size, c = self.decoder.chroma
      // Con el escritorio quieto el host puede no enviar nada: solo se pide un
      // cuadro clave cuando de verdad falta.
      self.askKeyIfNeeded()
      DispatchQueue.main.async {
        guard self.open else { return }
        let gaps = newLost + self.windowsLost
        self.windowsLost = 0
        self.send(["type": "linkstats", "owdRiseMs": r.rise, "gaps": gaps, "fps": r.fps, "late": 0])
        self.judgeLink(rise: r.rise, lost: gaps)
        self.stats.fps = r.fps
        self.stats.lost = lost
        if second { self.stats.mbps = Double(b) * 8 / 1e6 }
        if size.width > 0 {
          self.stats.width = Int(size.width)
          self.stats.height = Int(size.height)
        }
        self.stats.chroma444 = c == 3
      }
    }
  }

  private func ping() {
    pingSeq += 1
    let now = Self.nowMs()
    pings[pingSeq] = now
    pings = pings.filter { $0.key > pingSeq - 8 }
    send(["type": "ping", "seq": pingSeq, "ts": now])
  }

  private func hostSaid(_ m: [String: Any]) {
    switch m["type"] as? String {
    case "pong":
      if let s = m["seq"] as? Int, let t = pings.removeValue(forKey: s) { stats.rttMs = Int((Self.nowMs() - t).rounded()) }
    case "takeover": finish("takeover", "La sesion se abrio en otro dispositivo.")
    case "revoked": finish("revoked", "El PC retiro el acceso a este iPad.")
    case "session-ended", "host-ended": finish("host-ended", "El PC cerro la sesion.")
    case "host-lost": finish("lost", "El PC dejo de responder.")
    case "enlacecaps":
      motionAnnounced = (m["motion"] as? Int) == 9
      saverSupported = m["link"] as? Bool == true
      applyLink()
      refreshSaver(byNetwork: false)
      onMessage?(m)
    case "clipboardcaps":
      filesChannelAnnounced = (m["filesChannel"] as? Int) == 6
      onMessage?(m)
    default: onMessage?(m)
    }
  }

  /// UDP o TCP, segun el par de candidatos que eligio ICE.
  private func refreshPath() {
    guard let pc else { return }
    pc.statistics { [weak self] r in
      var path = ""
      for (_, s) in r.statistics where s.type == "candidate-pair" {
        guard (s.values["nominated"] as? NSNumber)?.boolValue == true, s.values["state"] as? String == "succeeded",
          let id = s.values["localCandidateId"] as? String, let local = r.statistics[id]
        else { continue }
        path = (local.values["protocol"] as? String ?? "").uppercased()
      }
      DispatchQueue.main.async { self?.stats.path = path }
    }
  }

  /// Datos para el registro del PC: el camino usado y el audio recibido.
  func report(_ done: @escaping (String) -> Void) {
    guard let pc else { return done("sin conexion") }
    pc.statistics { r in
      var out: [String] = []
      for (_, s) in r.statistics {
        if s.type == "candidate-pair", (s.values["nominated"] as? NSNumber)?.boolValue == true, s.values["state"] as? String == "succeeded" {
          let l = (s.values["localCandidateId"] as? String).flatMap { r.statistics[$0] }
          let m = (s.values["remoteCandidateId"] as? String).flatMap { r.statistics[$0] }
          out.append("camino \(l?.values["protocol"] as? String ?? "?") \(l?.values["candidateType"] as? String ?? "?")/\(m?.values["candidateType"] as? String ?? "?")")
        }
        if s.type == "inbound-rtp", s.values["kind"] as? String == "audio" {
          out.append("audio \((s.values["bytesReceived"] as? NSNumber)?.intValue ?? 0) bytes, perdidos \((s.values["packetsLost"] as? NSNumber)?.intValue ?? 0)")
        }
      }
      DispatchQueue.main.async { done(out.sorted().joined(separator: "; ")) }
    }
  }

  // MARK: - RTCDataChannelDelegate

  func dataChannelDidChangeState(_ c: RTCDataChannel) {
    DispatchQueue.main.async {
      if c === self.windowsCh, c.readyState == .open { self.flushWindows() }
      guard c === self.videoCh || c === self.inputCh else { return }
      if c.readyState == .open { self.opened() }
      if c.readyState == .closed && self.open { self.finish("lost", "Se perdio la conexion con el PC.") }
    }
  }

  func dataChannel(_ c: RTCDataChannel, didReceiveMessageWith b: RTCDataBuffer) {
    if b.isBinary {
      guard c.channelId == 0 else { return }
      let d = b.data
      video.async { self.chunk(d) }
    } else if let o = try? JSONSerialization.jsonObject(with: b.data) as? [String: Any] {
      if c.channelId == 8 {
        DispatchQueue.main.async {
          guard c === self.windowsCh, !self.ended else { return }
          self.onWindows?(o)
        }
        return
      }
      DispatchQueue.main.async {
        let isAck = (o["type"] as? String) == "fileclipboardack"
        // El canal de archivos solo trae sus confirmaciones.
        guard c === self.inputCh || c === self.videoCh || (isAck && c === self.filesCh) else { return }
        if isAck, c === self.videoCh { return }
        self.hostSaid(o)
      }
    }
  }

  // MARK: - RTCPeerConnectionDelegate

  func peerConnection(_ p: RTCPeerConnection, didChange s: RTCSignalingState) {}
  func peerConnection(_ p: RTCPeerConnection, didAdd s: RTCMediaStream) {}
  func peerConnection(_ p: RTCPeerConnection, didRemove s: RTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ p: RTCPeerConnection) {}
  func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceGatheringState) {}
  func peerConnection(_ p: RTCPeerConnection, didRemove c: [RTCIceCandidate]) {}
  func peerConnection(_ p: RTCPeerConnection, didOpen c: RTCDataChannel) {}

  func peerConnection(_ p: RTCPeerConnection, didGenerate c: RTCIceCandidate) {
    let sdp = c.sdp, mid = c.sdpMid ?? "0"
    DispatchQueue.main.async {
      guard p === self.pc, self.allowsCandidate(sdp) else { return }
      self.signal(["type": "ice", "candidate": sdp, "mid": mid])
    }
  }

  func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceConnectionState) {
    DispatchQueue.main.async {
      guard p === self.pc else { return }
      switch s {
      case .connected, .completed:
        self.iceConnected = true
        if !self.open { self.onState?("Abriendo el video…") }
      case .failed:
        if self.open { self.finish("lost", "Se perdio la conexion con el PC.") } else { self.retry("No hubo camino directo hasta el PC.") }
      case .disconnected: if self.open { self.onState?("Reconectando…") }
      default: break
      }
    }
  }
}
