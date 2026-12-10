import AVFoundation
import GameController
import UIKit

struct StreamOptions {
  var capture = true
  var sensitivity = 1.0
  var naturalScroll = true
  var stats = false
}

/// La pantalla del PC: ocupa todo, sin barras, sin puntero de iPadOS y con el
/// mouse y el teclado capturados.
final class StreamViewController: UIViewController, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
  var onClose: ((String, String) -> Void)?
  private let session: StreamSession
  private let renderer: Renderer
  private let input = Input()
  private let fileClipboard = FileClipboard()
  private var fileClipboardAvailable = false
  private var fileTransfer: Task<Void, Never>?
  private var options: StreamOptions
  private let stage = KeyStage()
  private let soft = SoftKeyboard()
  private let hud = Hud()
  private let pip = Pip()
  private let camera = Camera()
  /// El PC anuncio la camara (cameracaps) y por que no, si no.
  private var cameraAvailable = false
  private var cameraWhy = ""
  private let status = StatusView()
  private let statsLabel = PaddedLabel()
  private let note = PaddedLabel()
  private var noteHide: DispatchWorkItem?
  private var backgroundExit: DispatchWorkItem?
  private var videoSize = CGSize.zero
  private var videoRect = CGRect.zero
  private var capture: Bool
  private var closed = false
  private var observers: [NSObjectProtocol] = []
  private var link: CADisplayLink?
  private var statsTimer: Timer?
  private var glide = CGPoint.zero
  private var glideTime: CFTimeInterval = 0
  private var panWorks = false
  private var pendingUp = Set<Int>()
  private var pinchZoom = PinchZoom()
  private var pinchStart: CFTimeInterval = 0
  /// Un resumen por pellizco; se manda al PC una vez, al cerrar.
  private var pinchLog: [String] = []
  private var pendingDown: [Int: DispatchWorkItem] = [:]
  private var uikitDown = Set<Int>()
  private var indirectButtons = 0

  init(session: StreamSession, renderer: Renderer, options: StreamOptions) {
    self.session = session
    self.renderer = renderer
    self.options = options
    capture = options.capture
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    modalTransitionStyle = .crossDissolve
    input.hostUsesCommand = session.config.hostOs == "macos"
    input.send = { [weak session] in session?.send($0) }
    input.motionReady = { [weak session] in session?.motionReady ?? false }
    input.motion = { [weak session] in session?.transmitMotion($0) }
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: - Sin barras ni puntero

  override var prefersStatusBarHidden: Bool { true }
  override var prefersHomeIndicatorAutoHidden: Bool { true }
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
  override var prefersPointerLocked: Bool { capture && hud.isHidden && !pip.active && !closed }

  private var locked: Bool { view.window?.windowScene?.pointerLockState?.isLocked ?? false }

  func pointerInteraction(_ i: UIPointerInteraction, styleFor r: UIPointerRegion) -> UIPointerStyle? { .hidden() }

  // MARK: - Vista

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    overrideUserInterfaceStyle = .dark
    stage.isMultipleTouchEnabled = true
    stage.owner = self
    view.addSubview(stage)
    stage.layer.addSublayer(pip.layer)
    stage.layer.addSublayer(renderer.layer)
    session.attach(pip)
    pip.onNeedKey = { [weak self] in self?.session.requestKey() }
    pip.onActive = { [weak self] on in
      if on { self?.releaseInput() }
      self?.refreshChrome()
    }
    pip.onUnavailable = { [weak self] in self?.say("La ventana flotante no está disponible en este momento.") }
    input.onPasteUnavailable = { [weak self] in self?.say("No hay texto disponible para pegar en este PC.") }
    input.onPasteFiles = { [weak self] in self?.pasteFiles() ?? false }
    pip.onClosed = { [weak self] in self?.session.finish("background") }
    camera.onFrame = { [weak session] jpeg in
      DispatchQueue.main.async { _ = session?.transmitCamera(jpeg) }
    }
    stage.addInteraction(UIPointerInteraction(delegate: self))
    soft.input = input
    soft.onVisibility = { [weak self] shown in
      guard let self, !self.closed else { return }
      self.hud.keyboard = shown
      self.view.setNeedsLayout()
      if !shown { self.stage.becomeFirstResponder() }
    }
    view.addSubview(soft)
    view.addSubview(statsLabel)
    note.numberOfLines = 0
    note.isHidden = true
    view.addSubview(note)
    view.addSubview(status)
    view.addSubview(hud)
    statsLabel.isHidden = !options.stats
    hud.stats = options.stats
    hud.isHidden = true
    hud.capture = capture
    hud.onAction = { [weak self] in self?.act($0) }
    status.onCancel = { [weak self] in
      guard let self else { return }
      // Ya termino y solo espera la confirmacion del cierre: esa sigue sola.
      if self.session.ended { self.close("user", "") } else { self.session.finish("user") }
    }
    renderer.onSize = { [weak self] s in
      self?.videoSize = s
      self?.view.setNeedsLayout()
    }
    gestures()
    session.onState = { [weak self] in self?.status.show($0) }
    session.onOpen = { [weak self] in self?.opened() }
    session.onMessage = { [weak self] in self?.hostSaid($0) }
    session.onSaver = { [weak self] on, byNetwork in
      guard let self, !self.closed else { return }
      self.hud.saver = on
      self.updateStats()
      if byNetwork { self.say(on ? "Modo ahorro activado: la red va justa." : "La red ya va bien: modo ahorro desactivado.") }
    }
    session.onEnd = { [weak self] in self?.close($0, $1) }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard link == nil, !closed else { return }
    UIApplication.shared.isIdleTimerDisabled = true
    stage.becomeFirstResponder()
    refreshChrome()
    observe()
    // Mantiene ProMotion a su maximo mientras hay video, y mueve la inercia.
    let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
    let top = Float(view.window?.screen.maximumFramesPerSecond ?? 60)
    l.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, top), maximum: top, preferred: top)
    l.add(to: .main, forMode: .common)
    link = l
    session.start()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let b = view.bounds
    stage.frame = b
    let scale = view.window?.screen.nativeScale ?? 2
    var r = b
    if videoSize.width > 0, b.width > 0 {
      let k = min(b.width / videoSize.width, b.height / videoSize.height)
      r.size = CGSize(width: videoSize.width * k, height: videoSize.height * k)
      // A un pixel de llenar la pantalla se llena: sin borde ni reescalado.
      if b.width - r.width < 2 / scale { r.size.width = b.width }
      if b.height - r.height < 2 / scale { r.size.height = b.height }
      r.origin = CGPoint(x: ((b.width - r.width) / 2 * scale).rounded() / scale, y: ((b.height - r.height) / 2 * scale).rounded() / scale)
    }
    videoRect = r
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    renderer.layer.frame = r
    pip.layer.frame = r
    renderer.layer.contentsScale = scale
    renderer.layer.drawableSize = CGSize(width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
    CATransaction.commit()
    status.frame = b
    let safe = view.safeAreaLayoutGuide.layoutFrame
    let available = safe.insetBy(dx: 12, dy: 12)
    let keyboardTop = view.keyboardLayoutGuide.layoutFrame.minY
    let menuBottom = keyboardTop > available.minY ? min(available.maxY, keyboardTop - 8) : available.maxY
    let s = hud.sizeThatFits(CGSize(width: available.width, height: menuBottom - available.minY))
    hud.frame = CGRect(x: safe.midX - s.width / 2, y: available.minY, width: s.width, height: s.height)
    statsLabel.sizeToFit()
    statsLabel.frame.origin = CGPoint(x: 12, y: b.height - statsLabel.bounds.height - 12)
    let n = note.sizeThatFits(CGSize(width: max(0, min(safe.width - 32, 560)), height: safe.height))
    let noteY = hud.isHidden ? available.minY : min(hud.frame.maxY + 12, menuBottom - n.height)
    note.frame = CGRect(x: safe.midX - n.width / 2, y: max(available.minY, noteY), width: n.width, height: n.height)
    soft.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
  }

  private func refreshChrome() {
    setNeedsUpdateOfPrefersPointerLocked()
    setNeedsStatusBarAppearanceUpdate()
    setNeedsUpdateOfHomeIndicatorAutoHidden()
    setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
  }

  private func opened() {
    status.hide()
    input.begin()
    pip.automatic = true
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateStats() }
    RunLoop.main.add(t, forMode: .common)
    statsTimer = t
    if !UserDefaults.standard.bool(forKey: "enlace.hint") {
      UserDefaults.standard.set(true, forKey: "enlace.hint")
      toggleHud()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
      guard let self, !self.closed else { return }
      self.session.report { s in
        let st = self.session.stats
        let line =
          "[Enlace] \(s); video \(st.width)x\(st.height) \(st.fps) fps \(String(format: "%.1f", st.mbps)) Mbps rtt \(st.rttMs) ms 4:4:4=\(st.chroma444) dibujados=\(self.renderer.drawn) saltados=\(self.renderer.skipped) bloqueo=\(self.locked)"
        Task { await self.session.api.log([line]) }
      }
    }
  }

  private func updateStats() {
    let s = session.stats
    statsLabel.text =
      "\(s.width)×\(s.height)  \(s.chroma444 ? "4:4:4" : "4:2:0")  \(s.fps) fps  \(String(format: "%.1f", s.mbps)) Mbps  \(s.rttMs) ms\(s.path.isEmpty ? "" : " " + s.path)  perdidos \(s.lost)\(session.saving ? "  ahorro" : "")"
    if !statsLabel.isHidden { view.setNeedsLayout() }
  }

  private func hostSaid(_ m: [String: Any]) {
    switch m["type"] as? String {
    case "clipboardcaps":
      let canInjectCommand = m["pasteModifier"] as? String == "meta"
      if canInjectCommand { input.hostUsesCommand = true }
      input.clipboard = (m["available"] as? Bool == true) && (!input.hostUsesCommand || canInjectCommand)
      fileClipboardAvailable = input.clipboard && (m["files"] as? Bool ?? false)
      hud.pasteAvailable = input.clipboard
    case "fileclipboardack": fileClipboard.acknowledge(m)
    case "cameracaps":
      cameraAvailable = m["available"] as? Bool == true && m["channel"] as? Int == 7
      cameraWhy = m["why"] as? String ?? ""
    case "camerastatus":
      if m["ok"] as? Bool == true {
        say("Cámara del iPad en el PC: elige «OBS Virtual Camera» en Discord, Zoom o Teams.")
      } else {
        say("El PC no muestra la cámara: \(m["why"] as? String ?? "error desconocido").")
      }
    case "clipboard": input.hostCopied(m["text"] as? String ?? "")
    default: break
    }
  }

  private func close(_ reason: String, _ message: String) {
    guard !closed else { return }
    closed = true
    // Los diagnosticos de la sesion, en una sola peticion.
    var lines: [String] = []
    if !pinchLog.isEmpty { lines.append("[Enlace] pellizcos: " + pinchLog.joined(separator: " | ")) }
    if !input.bracketLog.isEmpty { lines.append("[Enlace] corchetes: " + input.bracketLog.joined(separator: " | ")) }
    if !input.globeLog.isEmpty { lines.append("[Enlace] globo: " + input.globeLog.joined(separator: " | ")) }
    if !lines.isEmpty {
      let api = session.api
      Task { await api.log(lines) }
    }
    pip.reset()
    if camera.running {
      camera.stop()
      session.cameraOff()
    }
    backgroundExit?.cancel()
    fileTransfer?.cancel()
    fileClipboard.cancel()
    input.end()
    link?.invalidate()
    link = nil
    statsTimer?.invalidate()
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    releaseDevices()
    UIApplication.shared.isIdleTimerDisabled = false
    setNeedsUpdateOfPrefersPointerLocked()
    let done = onClose
    onClose = nil
    if presentingViewController != nil {
      dismiss(animated: reason != "background") { done?(reason, message) }
    } else {
      done?(reason, message)
    }
  }

  // MARK: - Menu

  private func toggleHud() {
    hud.isHidden.toggle()
    if !hud.isHidden { input.releaseAll() }
    view.setNeedsLayout()
    refreshChrome()
    if !soft.isFirstResponder { stage.becomeFirstResponder() }
  }

  private func act(_ a: Hud.Action) {
    switch a {
    case .close: toggleHud()
    case .quit: session.finish("user")
    case .smaller: input.scale(-1)
    case .bigger: input.scale(1)
    case .keyboard:
      if soft.isFirstResponder { soft.resignFirstResponder() } else { soft.becomeFirstResponder() }
    case .capture:
      capture.toggle()
      hud.capture = capture
      refreshChrome()
    case .stats:
      statsLabel.isHidden.toggle()
      hud.stats = !statsLabel.isHidden
      updateStats()
      view.setNeedsLayout()
    case .secure: input.secureAttention()
    case .saver: toggleSaver()
    case .mic: toggleMic()
    case .camera: toggleCamera()
    case .paste:
      guard session.open else { return }
      input.pasteFromDevice()
    case .key(let u): input.tap(u)
    }
  }

  private func pasteFiles() -> Bool {
    guard session.open else { return false }
    if fileTransfer != nil {
      say("El envío anterior todavía está en curso.")
      return true
    }
    let providers = FileClipboard.fileProviders(in: .general)
    guard !providers.isEmpty else { return false }
    guard fileClipboardAvailable else {
      say("El MoonlightWeb de este PC aún no admite pegar archivos.")
      return true
    }
    say("Enviando archivos al PC…")
    let clipboard = fileClipboard
    fileTransfer = Task { [weak self, weak session = self.session] in
      defer { self?.fileTransfer = nil }
      do {
        let count = try await clipboard.send(providers) { session?.transmitFile($0) ?? false }
        guard !Task.isCancelled, let self, self.session.open, !self.closed else { return }
        if UIApplication.shared.applicationState == .active {
          self.input.pasteFilesOnHost()
        }
        self.say(count == 1 ? "Archivo disponible en el portapapeles de Windows." : "Archivos disponibles en el portapapeles de Windows.")
      } catch {
        guard !Task.isCancelled else { return }
        self?.say(error.localizedDescription)
      }
    }
    return true
  }

  // MARK: - Camara

  private func toggleCamera() {
    if camera.running {
      camera.stop()
      session.cameraOff()
      hud.camera = false
      return say("Cámara cerrada.")
    }
    guard session.open else { return }
    guard cameraAvailable else {
      return say(cameraWhy.isEmpty ? "El MoonlightWeb de este PC aún no admite la cámara del iPad." : cameraWhy)
    }
    Camera.authorize { [weak self] ok in
      guard let self, !self.closed, self.session.open else { return }
      guard ok else { return self.say("Enlace no tiene permiso para la cámara: actívalo en Ajustes › Enlace.") }
      guard self.camera.start(front: true) else { return self.say("No se pudo abrir la cámara del iPad.") }
      self.hud.camera = true
      self.say("Abriendo la cámara…")
    }
  }

  private func toggleSaver() {
    guard session.open else { return }
    guard session.saverSupported else { return say("Para usar el modo ahorro, actualiza MoonlightWeb en el PC.") }
    session.setSaver(!session.saving)
    say(session.saving ? "Modo ahorro activado." : "Modo ahorro desactivado.")
  }

  // MARK: - Microfono

  private func toggleMic() {
    if session.micOpen {
      session.setMic(false)
      hud.mic = false
      return say("Micrófono cerrado.")
    }
    guard session.micAllowed else {
      return say(session.micWhy.isEmpty ? "El PC no acepta el micrófono." : "El PC no acepta el micrófono: \(session.micWhy)")
    }
    AVAudioApplication.requestRecordPermission { ok in
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.closed else { return }
        guard ok else { return self.say("Enlace no tiene permiso para el micrófono: actívalo en Ajustes › Enlace.") }
        self.session.setMic(true)
        self.hud.mic = true
        self.say("Micrófono abierto: en el PC es «CABLE Output».")
        self.checkMic()
      }
    }
  }

  /// Unos segundos despues: si el iPad no capta nada, se dice aqui y queda en
  /// el registro del PC (moonlightweb-client.log) con el motivo.
  private func checkMic() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
      guard let self, !self.closed, self.session.micOpen else { return }
      self.session.micReport { [weak self] flowing, detail in
        guard let self, !self.closed else { return }
        let line = "[Enlace] microfono \(flowing ? "capta audio" : "SIN AUDIO"): \(detail)"
        Task { await self.session.api.log([line]) }
        if !flowing { self.say("El micrófono del iPad no está dando audio. Quedó anotado en el PC para revisarlo.") }
      }
    }
  }

  /// Un aviso breve sobre el video.
  private func say(_ t: String) {
    note.text = t
    note.isHidden = false
    view.setNeedsLayout()
    noteHide?.cancel()
    let w = DispatchWorkItem { [weak self] in self?.note.isHidden = true }
    noteHide = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: w)
  }

  // MARK: - Teclado

  /// true = atajo de la app.
  private func shortcut(_ u: Int) -> Bool {
    let m = input.mods
    guard m.ctrl, m.alt, !m.meta, !m.shift else { return false }
    switch u {
    case 0x10: toggleHud()  // ⌃⌥M
    case 0x52: input.scale(1)
    case 0x51: input.scale(-1)
    default: return false
    }
    return true
  }

  private var shortcutsDown = Set<Int>()

  private func keyDown(_ u: Int, _ text: String, unmodified: String? = nil, globe: Bool = false) {
    pendingDown.removeValue(forKey: u)?.cancel()
    pendingUp.remove(u)
    if session.open, unmodified != nil, input.isHeld(u) {
      input.noteBracket(u, "uikit llego tarde (ya enviada por la red) car=\(Input.hex(text))")
    }
    guard session.open, !shortcutsDown.contains(u), !input.isHeld(u) else { return }
    if shortcut(u) {
      shortcutsDown.insert(u)
      return
    }
    if hud.isHidden || soft.isFirstResponder || Keys.isModifier(u) { input.down(u, text: text, unmodified: unmodified, globe: globe) }
    if !hud.isHidden && u == 0x29 { toggleHud() }
  }

  private func keyUp(_ u: Int) {
    pendingDown.removeValue(forKey: u)?.cancel()
    pendingUp.remove(u)
    uikitDown.remove(u)
    shortcutsDown.remove(u)
    input.up(u)
  }

  fileprivate func presses(_ set: Set<UIPress>, down: Bool) -> Set<UIPress> {
    var rest = set
    for p in set {
      guard let k = p.key else { continue }
      let u = k.keyCode.rawValue
      let globe = Input.globe(k.modifierFlags)
      if down, globe || Keys.table[u] == nil {
        // Sin decir que tecla es si es una conocida.
        input.noteGlobe("uikit \(Keys.table[u] == nil ? String(format: "0x%02x", u) : "tecla") marcas 0x\(String(k.modifierFlags.rawValue, radix: 16))")
      }
      guard Keys.table[u] != nil else { continue }
      rest.remove(p)
      if down {
        uikitDown.insert(u)
        // Tras un acento en espera el caracter ya viene compuesto (á): ese no
        // es el de la tecla y no se guarda.
        if !Keys.isModifier(u), !input.accentPending, !globe {
          lastChars[charSlot(u)] = (k.characters, k.charactersIgnoringModifiers)
        }
        keyDown(u, k.characters, unmodified: k.charactersIgnoringModifiers, globe: globe)
      } else {
        keyUp(u)
      }
    }
    return rest
  }

  private func watch(_ k: GCKeyboard) {
    k.handlerQueue = .main
    k.keyboardInput?.keyChangedHandler = { [weak self] _, _, code, down in
      guard let self, self.session.open, UIApplication.shared.applicationState == .active else { return }
      let u = code.rawValue
      // Bloq Mayus solo cuenta por la tecla fisica: iPadOS inventa pulsaciones.
      if u == 0x39 {
        if down { self.input.toggleCaps() }
        return
      }
      guard Keys.table[u] != nil else {
        if down { self.input.noteGlobe(String(format: "teclado 0x%02x", u)) }
        return
      }
      if !down {
        if self.uikitDown.contains(u) { return }
        if self.pendingDown[u] != nil {
          self.pendingUp.insert(u)
          return
        }
        return self.keyUp(u)
      }
      // UIKit trae el caracter y va primero; si no llega, esta es la red.
      guard !self.uikitDown.contains(u), !self.soft.isFirstResponder else { return }
      if self.pendingUp.contains(u) {
        self.fallbackDown(u)
        self.keyUp(u)
      }
      guard self.pendingDown[u] == nil else { return }
      if Keys.isModifier(u) { return self.keyDown(u, "") }
      let w = DispatchWorkItem { [weak self] in
        guard let self else { return }
        let released = self.pendingUp.contains(u)
        self.fallbackDown(u)
        if released { self.keyUp(u) }
      }
      self.pendingDown[u] = w
      // Sin caracter guardado de esta tecla, UIKit tiene mas margen: la
      // posicion sola la lee el PC en su distribucion, no en la del iPad.
      let wait = self.lastChars[self.charSlot(u)] == nil ? 0.08 : 0.012
      DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }
  }

  /// Lo ultimo que UIKit dio para cada tecla con cada combinacion de
  /// modificadores. Cuando UIKit no avisa a tiempo y la tecla llega solo por
  /// GameController, se manda este caracter: con la posicion sola el PC
  /// escribia lo de SU distribucion, y la tecla junto a la L salia unas veces
  /// ñ (la del iPad) y otras ; (la del PC).
  private var lastChars: [Int: (text: String, plain: String)] = [:]

  private func charSlot(_ u: Int) -> Int {
    let m = input.mods
    return u << 4 | (m.shift ? 1 : 0) | (m.alt ? 2 : 0) | (m.ctrl ? 4 : 0) | (m.meta ? 8 : 0)
  }

  /// Pulsacion que solo trajo GameController.
  private func fallbackDown(_ u: Int) {
    if let c = lastChars[charSlot(u)] {
      input.noteBracket(u, "red con el caracter guardado")
      keyDown(u, c.text, unmodified: c.plain)
    } else {
      keyDown(u, "")
    }
  }

  private func releaseInput() {
    pendingDown.values.forEach { $0.cancel() }
    pendingDown = [:]
    pendingUp = []
    uikitDown = []
    shortcutsDown = []
    indirectButtons = 0
    glide = .zero
    input.releaseAll()
  }

  // MARK: - Mouse y trackpad

  private func watch(_ m: GCMouse) {
    guard let i = m.mouseInput else { return }
    i.mouseMovedHandler = { [weak self] _, x, y in
      guard let self, self.locked, self.session.open else { return }
      self.glide = .zero
      let k = self.options.sensitivity * Double(self.view.window?.screen.scale ?? 2) / 2
      self.input.move(dx: Double(x) * k, dy: -Double(y) * k)
    }
    func bind(_ b: GCControllerButtonInput?, _ n: Int) {
      b?.pressedChangedHandler = { [weak self] _, _, down in
        guard let self, self.session.open else { return }
        if self.locked { self.input.button(n, down) } else if !down { self.input.button(n, false) }
      }
    }
    bind(i.leftButton, 1)
    bind(i.rightButton, 3)
    bind(i.middleButton, 2)
    i.auxiliaryButtons?.enumerated().forEach { bind($1, 4 + $0) }
    i.scroll.valueChangedHandler = { [weak self] _, x, y in
      // Respaldo: solo si el gesto de UIKit no llega con el puntero bloqueado.
      guard let self, self.locked, !self.panWorks else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
        guard let self, !self.panWorks else { return }
        self.input.wheel(x: Double(x) * 12, y: Double(y) * 12)
      }
    }
  }

  private func observe() {
    let c = NotificationCenter.default
    func on(_ n: Notification.Name, _ f: @escaping (Notification) -> Void) {
      observers.append(c.addObserver(forName: n, object: nil, queue: .main, using: f))
    }
    on(.GCMouseDidConnect) { [weak self] in if let m = $0.object as? GCMouse { self?.watch(m) } }
    on(.GCKeyboardDidConnect) { [weak self] in if let k = $0.object as? GCKeyboard { self?.watch(k) } }
    GCMouse.mice().forEach(watch)
    if let k = GCKeyboard.coalesced { watch(k) }
    on(UIPointerLockState.didChangeNotification) { [weak self] _ in
      self?.releaseButtons()
    }
    on(UIApplication.willResignActiveNotification) { [weak self] _ in
      self?.releaseInput()
      if let self, self.session.open, !self.closed { self.pip.refresh() }
    }
    on(UIApplication.willEnterForegroundNotification) { [weak self] _ in
      self?.backgroundExit?.cancel()
      self?.backgroundExit = nil
      self?.session.background(false)
      self?.view.setNeedsLayout()
    }
    on(UIApplication.didBecomeActiveNotification) { [weak self] _ in
      guard let self, !self.closed else { return }
      // De vuelta en la app: la transmision vuelve a pantalla completa.
      if self.pip.active { self.pip.stop() }
      self.refreshChrome()
      if !self.soft.isFirstResponder { self.stage.becomeFirstResponder() }
    }
    on(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
      guard let self else { return }
      self.session.background(true)
      // Sin ventana flotante (no empezo o se cerro) la transmision termina.
      self.backgroundExit?.cancel()
      let timeout = DispatchWorkItem { [weak self] in
        guard let self, !self.closed, UIApplication.shared.applicationState == .background, !self.pip.busy else { return }
        self.session.finish("background")
      }
      self.backgroundExit = timeout
      DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }
  }

  private func releaseDevices() {
    for m in GCMouse.mice() {
      guard let i = m.mouseInput else { continue }
      i.mouseMovedHandler = nil
      i.scroll.valueChangedHandler = nil
      ([i.leftButton, i.rightButton, i.middleButton].compactMap { $0 } + (i.auxiliaryButtons ?? [])).forEach { $0.pressedChangedHandler = nil }
    }
    GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
  }

  private func releaseButtons() {
    indirectButtons = 0
    (1...5).forEach { input.button($0, false) }
  }

  private func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - videoRect.minX, y: p.y - videoRect.minY) }

  /// Puntero sin capturar: clics de mouse o trackpad.
  fileprivate func indirect(_ touches: Set<UITouch>, _ e: UIEvent?, ended: Bool) {
    guard let t = touches.first(where: { $0.type == .indirectPointer }), session.open else { return }
    if locked && !GCMouse.mice().isEmpty { return }
    if !locked { input.move(to: local(t.location(in: view)), in: videoRect.size) }
    let mask = ended ? 0 : e?.buttonMask.rawValue ?? 0
    for (bit, b) in [(0, 1), (1, 3), (2, 2)] {
      let on = mask & (1 << bit) != 0
      if on != (indirectButtons & (1 << bit) != 0) { input.button(b, on) }
    }
    indirectButtons = mask
  }

  // MARK: - Gestos

  private func gestures() {
    let direct = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.pencil.rawValue as NSNumber]
    func add<T: UIGestureRecognizer>(_ g: T, _ types: [NSNumber]) -> T {
      g.allowedTouchTypes = types
      g.delegate = self
      stage.addGestureRecognizer(g)
      return g
    }
    // Solo el puntero del trackpad o el mouse: el Apple Pencil cerca de la
    // pantalla no mueve el del PC.
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
    hover.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
    stage.addGestureRecognizer(hover)

    let wheel = add(UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:))), [])
    wheel.allowedScrollTypesMask = .all
    wheel.maximumNumberOfTouches = 0

    // Pellizco solo del trackpad: con los dedos en la pantalla no llega al PC.
    let pinch = add(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))),
                    [UITouch.TouchType.indirectPointer.rawValue as NSNumber])
    _ = pinch

    // La pantalla tactil no maneja el PC durante la transmision: ni clics, ni
    // arrastres, ni rueda. Solo queda el toque de tres dedos del menu, que
    // no se envian al PC.
    let menu = add(UITapGestureRecognizer(target: self, action: #selector(menuTap)), direct)
    menu.numberOfTouchesRequired = 3
  }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { false }

  @objc private func hovered(_ g: UIHoverGestureRecognizer) {
    guard !locked, session.open, hud.isHidden || !hud.frame.contains(g.location(in: view)) else { return }
    if g.state == .began || g.state == .changed { input.move(to: local(g.location(in: view)), in: videoRect.size) }
  }

  @objc private func menuTap() { toggleHud() }

  @objc private func pinched(_ g: UIPinchGestureRecognizer) {
    guard session.open else { return }
    switch g.state {
    case .began, .changed:
      if g.state == .began {
        pinchZoom = PinchZoom()
        pinchStart = CACurrentMediaTime()
      }
      glide = .zero
      let steps = pinchZoom.update(scale: Double(g.scale), now: CACurrentMediaTime())
      g.scale = 1
      if steps != 0 { input.zoom(steps) }
    default:
      input.zoomEnd()
      // Para ajustar la sensibilidad con datos: escala alcanzada y pasos, sin
      // una peticion por gesto (van juntos al cerrar).
      if pinchLog.count < 30 {
        pinchLog.append(
          String(format: "x%.2f %ld pasos %.1fs", exp(pinchZoom.peak), pinchZoom.steps, CACurrentMediaTime() - pinchStart))
      }
      pinchZoom = PinchZoom()
    }
  }

  @objc private func scrolled(_ g: UIPanGestureRecognizer) {
    guard session.open else { return }
    if g.allowedScrollTypesMask != [] { panWorks = true }
    switch g.state {
    case .began, .changed:
      glide = .zero
      let t = g.translation(in: view)
      g.setTranslation(.zero, in: view)
      wheel(t)
    case .ended:
      // Inercia corta, como en el resto del iPad. La rueda fisica no llega aqui
      // con velocidad.
      let v = g.velocity(in: view)
      if hypot(v.x, v.y) > 250 {
        glide = v
        glideTime = CACurrentMediaTime()
      }
    default: glide = .zero
    }
  }

  private func wheel(_ p: CGPoint) {
    let k = (options.naturalScroll ? 1.0 : -1.0) * 120 / 45
    input.wheel(x: -Double(p.x) * k, y: Double(p.y) * k)
  }

  @objc private func frame(_ l: CADisplayLink) {
    guard glide != .zero else { return }
    let now = CACurrentMediaTime(), dt = min(now - glideTime, 0.05)
    glideTime = now
    wheel(CGPoint(x: glide.x * dt, y: glide.y * dt))
    let decay = pow(0.02, dt)
    glide = CGPoint(x: glide.x * decay, y: glide.y * decay)
    if hypot(glide.x, glide.y) < 25 { glide = .zero }
  }
}

/// Recibe el teclado fisico y los clics; nunca muestra el teclado en pantalla.
final class KeyStage: UIView {
  weak var owner: StreamViewController?
  override var canBecomeFirstResponder: Bool { true }
  override var canBecomeFocused: Bool { false }

  // Atajos que iPadOS usaria para si (cerrar, nueva ventana, minimizar...): se
  // reclaman con prioridad y llegan al PC por GameController.
  private static let claimed: [UIKeyCommand] = {
    var out: [UIKeyCommand] = []
    for k in ["w", "q", "n", "o", "p", "t", "f", "m", "r", "s", "a", "c", "v", "x", "z", ",", "."] {
      for m in [UIKeyModifierFlags.command, [.command, .shift], [.command, .alternate]] {
        let c = UIKeyCommand(input: k, modifierFlags: m, action: #selector(KeyStage.ignore))
        c.wantsPriorityOverSystemBehavior = true
        out.append(c)
      }
    }
    return out
  }()

  override var keyCommands: [UIKeyCommand]? { Self.claimed }
  @objc private func ignore() {}

  override func pressesBegan(_ p: Set<UIPress>, with e: UIPressesEvent?) {
    let rest = owner?.presses(p, down: true) ?? p
    if !rest.isEmpty { super.pressesBegan(rest, with: e) }
  }
  override func pressesEnded(_ p: Set<UIPress>, with e: UIPressesEvent?) {
    let rest = owner?.presses(p, down: false) ?? p
    if !rest.isEmpty { super.pressesEnded(rest, with: e) }
  }
  override func pressesCancelled(_ p: Set<UIPress>, with e: UIPressesEvent?) {
    let rest = owner?.presses(p, down: false) ?? p
    if !rest.isEmpty { super.pressesCancelled(rest, with: e) }
  }

  override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { owner?.indirect(t, e, ended: false) }
  override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { owner?.indirect(t, e, ended: false) }
  override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { owner?.indirect(t, e, ended: true) }
  override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { owner?.indirect(t, e, ended: true) }
}

/// Teclado en pantalla, solo cuando se pide desde el menu.
final class SoftKeyboard: UIView, UIKeyInput {
  var input: Input?
  var onVisibility: ((Bool) -> Void)?
  var autocorrectionType: UITextAutocorrectionType = .no
  var autocapitalizationType: UITextAutocapitalizationType = .none
  var spellCheckingType: UITextSpellCheckingType = .no
  var smartQuotesType: UITextSmartQuotesType = .no
  var smartDashesType: UITextSmartDashesType = .no
  var keyboardAppearance: UIKeyboardAppearance = .dark
  override var canBecomeFirstResponder: Bool { true }
  var hasText: Bool { true }
  func insertText(_ t: String) { input?.text(t) }
  func deleteBackward() { input?.tap(0x2a) }
  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { onVisibility?(true) }
    return ok
  }
  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { DispatchQueue.main.async { [weak self] in
      guard let self, !self.isFirstResponder else { return }
      self.onVisibility?(false)
    } }
    return ok
  }
}

final class PaddedLabel: UILabel {
  override init(frame: CGRect) {
    super.init(frame: frame)
    font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    textColor = .white
    backgroundColor = UIColor.black.withAlphaComponent(0.6)
    layer.cornerRadius = 6
    layer.masksToBounds = true
    textAlignment = .center
    isUserInteractionEnabled = false
  }
  required init?(coder: NSCoder) { fatalError() }
  override func sizeThatFits(_ s: CGSize) -> CGSize {
    let t = super.sizeThatFits(s)
    return CGSize(width: t.width + 16, height: t.height + 8)
  }
}

/// La aurora de Enlace: tres luces de color sobre casi negro, como en el inicio.
final class AuroraView: UIView {
  private let base = CAGradientLayer()
  private let glows: [(CAGradientLayer, CGPoint, CGFloat)] = [
    (CAGradientLayer(), CGPoint(x: 0.05, y: 0), 620),
    (CAGradientLayer(), CGPoint(x: 0.95, y: 0.05), 560),
    (CAGradientLayer(), CGPoint(x: 0.7, y: 1), 600),
  ]

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    base.colors = [UIColor(red: 0.043, green: 0.047, blue: 0.078, alpha: 1).cgColor, UIColor(red: 0.02, green: 0.02, blue: 0.027, alpha: 1).cgColor]
    layer.addSublayer(base)
    let colors: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(94, 92, 230, 0.55), (10, 132, 255, 0.45), (48, 176, 199, 0.32)]
    for (i, g) in glows.enumerated() {
      let (r, gr, b, a) = colors[i]
      let c = UIColor(red: r / 255, green: gr / 255, blue: b / 255, alpha: 1)
      g.0.type = .radial
      g.0.colors = [c.withAlphaComponent(a).cgColor, c.withAlphaComponent(0).cgColor]
      g.0.startPoint = CGPoint(x: 0.5, y: 0.5)
      g.0.endPoint = CGPoint(x: 1, y: 1)
      layer.addSublayer(g.0)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    base.frame = bounds
    for (g, p, r) in glows {
      g.frame = CGRect(x: p.x * bounds.width - r, y: p.y * bounds.height - r, width: 2 * r, height: 2 * r)
    }
    CATransaction.commit()
  }
}

/// SF redondeada, la letra de los nombres en Enlace.
func roundedFont(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
  let size = UIFont.preferredFont(forTextStyle: style).pointSize
  let f = UIFont.systemFont(ofSize: size, weight: weight)
  return UIFontMetrics(forTextStyle: style).scaledFont(for: f.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? f)
}

/// Conectando: la aurora, el estado y una salida.
final class StatusView: UIView {
  var onCancel: (() -> Void)?
  private let aurora = AuroraView()
  private let label = UILabel()
  private let spin = UIActivityIndicatorView(style: .large)
  private lazy var button: UIButton = {
    var c: UIButton.Configuration
    if #available(iOS 26.0, *) { c = .glass() } else { c = .gray() }
    c.title = "Cancelar"
    c.cornerStyle = .capsule
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 30, bottom: 12, trailing: 30)
    let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.onCancel?() })
    b.isPointerInteractionEnabled = true
    return b
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    aurora.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(aurora)
    spin.color = .white
    label.font = roundedFont(.title2, .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .white
    label.textAlignment = .center
    label.numberOfLines = 0
    let s = UIStackView(arrangedSubviews: [spin, label])
    s.axis = .vertical
    s.alignment = .center
    s.spacing = 18
    s.translatesAutoresizingMaskIntoConstraints = false
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(s)
    addSubview(button)
    NSLayoutConstraint.activate([
      s.centerXAnchor.constraint(equalTo: centerXAnchor), s.centerYAnchor.constraint(equalTo: centerYAnchor),
      s.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -64),
      button.centerXAnchor.constraint(equalTo: centerXAnchor),
      button.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -40),
    ])
    spin.startAnimating()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layoutSubviews() {
    super.layoutSubviews()
    aurora.frame = bounds
  }

  func show(_ t: String) {
    label.text = t.replacingOccurrences(of: "…", with: "")
    isHidden = false
    spin.startAnimating()
  }
  func hide() {
    isHidden = true
    spin.stopAnimating()
  }
}

/// El menu flotante: tres dedos o ⌃⌥M.
final class Hud: UIView {
  enum Action { case close, quit, smaller, bigger, keyboard, capture, mic, camera, saver, stats, paste, secure, key(Int) }
  var onAction: ((Action) -> Void)?
  var capture = true { didSet { captureButton.isSelected = capture } }
  var mic = false {
    didSet {
      micButton.isSelected = mic
      micButton.configuration?.image = UIImage(systemName: mic ? "mic.fill" : "mic.slash")
    }
  }
  var camera = false {
    didSet {
      cameraButton.isSelected = camera
      cameraButton.configuration?.image = UIImage(systemName: camera ? "video.fill" : "video.slash")
    }
  }
  var saver = false {
    didSet {
      saverButton.isSelected = saver
      saverButton.configuration?.image = UIImage(systemName: saver ? "leaf.fill" : "leaf")
    }
  }
  var keyboard = false { didSet { keyboardButton.isSelected = keyboard } }
  var stats = false { didSet { statsButton.isSelected = stats } }
  var pasteAvailable = false { didSet { pasteButton.isEnabled = pasteAvailable } }
  private lazy var keyboardButton = make("keyboard", "Teclado", .keyboard, toggle: true)
  private lazy var saverButton = make("leaf", "Ahorro", .saver, toggle: true, spoken: "Modo ahorro")
  private lazy var statsButton = make("chart.bar", "Estadísticas", .stats, toggle: true)
  private lazy var pasteButton = small("Pegar del iPad", .paste)
  private lazy var micButton = make("mic.slash", "Micrófono", .mic, toggle: true)
  private lazy var cameraButton = make("video.slash", "Cámara", .camera, toggle: true)
  /// Liquid Glass en iOS 26; antes, el material oscuro.
  private let blur: UIVisualEffectView = {
    if #available(iOS 26.0, *) { return UIVisualEffectView(effect: UIGlassEffect()) }
    return UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
  }()
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private var groups: [[UIButton]] = []
  private var rowWidth: CGFloat = 0
  private var rows: [[UIButton]] = []
  private let inset: CGFloat = 16
  private let gap: CGFloat = 4
  private lazy var captureButton = make("cursorarrow.rays", "Mouse", .capture, toggle: true, spoken: "Capturar mouse")

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = 30
    layer.cornerCurve = .continuous
    clipsToBounds = true
    blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    blur.isUserInteractionEnabled = false
    addSubview(blur)

    let main = [
      make("chevron.up", "Ocultar", .close), make("minus.magnifyingglass", "Alejar", .smaller, spoken: "Reducir escala"),
      make("plus.magnifyingglass", "Acercar", .bigger, spoken: "Aumentar escala"), keyboardButton, captureButton, micButton, cameraButton,
      saverButton, statsButton, make("rectangle.portrait.and.arrow.right", "Salir", .quit),
    ]
    let keys: [(String, Action)] = [("Esc", .key(0x29))] + (1...12).map { ("F\($0)", .key(0x39 + $0)) }
    let extra: [(String, Action)] = [
      ("Tab", .key(0x2b)), ("Win", .key(0xe3)), ("Supr", .key(0x4c)), ("Inicio", .key(0x4a)), ("Fin", .key(0x4d)), ("Re Pág", .key(0x4b)),
      ("Av Pág", .key(0x4e)), ("Impr", .key(0x46)), ("Ctrl+Alt+Supr", .secure),
    ]
    groups = [main, keys.map { small($0.0, $0.1) }, extra.map { small($0.0, $0.1) } + [pasteButton]]
    pasteButton.isEnabled = pasteAvailable

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scroll.frame = bounds
    addSubview(scroll)
    scroll.addSubview(stack)
    let content = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: content.topAnchor, constant: inset),
      stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -inset),
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
      stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -2 * inset),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  override func sizeThatFits(_ s: CGSize) -> CGSize {
    guard s.width >= 2 * inset + 44, s.height > 0 else { return .zero }
    let ideal = groups.map { group in
      group.reduce(0) { $0 + buttonWidth($1) } + CGFloat(group.count - 1) * gap
    }.max() ?? 0
    let width = min(ideal, s.width - 2 * inset).rounded(.down)
    if rowWidth != width { arrangeRows(in: width) }
    let controlsHeight = rows.reduce(CGFloat.zero) { total, row in
      let height = row.map { max(44, $0.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height) }.max() ?? 0
      return total + height
    }
    let height = ceil(controlsHeight + CGFloat(max(0, rows.count - 1)) * stack.spacing) + 2 * inset
    scroll.isScrollEnabled = height > s.height
    if !scroll.isScrollEnabled { scroll.setContentOffset(.zero, animated: false) }
    return CGSize(width: width + 2 * inset, height: min(height, s.height))
  }

  /// Los botones con icono, todos del mismo ancho: una rejilla tranquila.
  private let iconWidth: CGFloat = 88

  private func buttonWidth(_ button: UIButton) -> CGFloat {
    button.tag == 1 ? iconWidth : max(44, ceil(button.intrinsicContentSize.width))
  }

  private func arrangeRows(in width: CGFloat) {
    rowWidth = width
    rows.removeAll()
    for view in stack.arrangedSubviews {
      if let row = view as? UIStackView { row.arrangedSubviews.forEach { $0.removeFromSuperview() } }
      view.removeFromSuperview()
    }
    for group in groups {
      var buttons: [UIButton] = []
      var used: CGFloat = 0
      for button in group {
        let w = buttonWidth(button)
        if !buttons.isEmpty && used + gap + w > width {
          addRow(buttons)
          buttons = []
          used = 0
        }
        used += (buttons.isEmpty ? 0 : gap) + w
        buttons.append(button)
      }
      if !buttons.isEmpty { addRow(buttons) }
    }
  }

  private func addRow(_ buttons: [UIButton]) {
    rows.append(buttons)
    let row = UIStackView(arrangedSubviews: buttons)
    row.spacing = gap
    row.alignment = .center
    stack.addArrangedSubview(row)
    row.widthAnchor.constraint(lessThanOrEqualToConstant: rowWidth).isActive = true
  }

  private func make(_ icon: String, _ title: String, _ a: Action, toggle: Bool = false, spoken: String? = nil) -> UIButton {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: icon)
    c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20)
    c.imagePlacement = .top
    c.imagePadding = 6
    c.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: roundedFont(.caption1, .semibold)]))
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 4, bottom: 10, trailing: 4)
    let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.onAction?(a) })
    b.isPointerInteractionEnabled = true
    if let spoken { b.accessibilityLabel = spoken }
    b.tag = 1
    b.configuration?.titleLineBreakMode = .byTruncatingTail
    b.titleLabel?.adjustsFontForContentSizeCategory = true
    b.widthAnchor.constraint(equalToConstant: iconWidth).isActive = true
    b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    if case .quit = a { b.configuration?.baseForegroundColor = .systemRed }
    if toggle {
      b.configurationUpdateHandler = { b in
        b.configuration?.background.backgroundColor = b.isSelected ? UIColor.white.withAlphaComponent(0.22) : .clear
        b.configuration?.background.cornerRadius = 16
        b.accessibilityValue = b.isSelected ? "Activado" : "Desactivado"
      }
    }
    return b
  }

  private func small(_ title: String, _ a: Action) -> UIButton {
    var c = UIButton.Configuration.plain()
    c.title = title
    c.background.backgroundColor = UIColor.white.withAlphaComponent(0.12)
    c.background.cornerRadius = 12
    c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { i in
      var o = i
      o.font = roundedFont(.footnote, .medium)
      return o
    }
    c.titleLineBreakMode = .byClipping
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
    let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.onAction?(a) })
    b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    b.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    return b
  }
}
