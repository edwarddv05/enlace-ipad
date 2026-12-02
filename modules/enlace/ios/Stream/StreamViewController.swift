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
  private var options: StreamOptions
  private let stage = KeyStage()
  private let soft = SoftKeyboard()
  private let hud = Hud()
  private let pip = Pip()
  private let status = StatusView()
  private let statsLabel = PaddedLabel()
  private let note = PaddedLabel()
  private var noteHide: DispatchWorkItem?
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
    input.send = { [weak session] in session?.send($0) }
  }

  required init?(coder: NSCoder) { fatalError() }

  // MARK: - Sin barras ni puntero

  override var prefersStatusBarHidden: Bool { true }
  override var prefersHomeIndicatorAutoHidden: Bool { true }
  override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
  override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
  override var prefersPointerLocked: Bool { capture && hud.isHidden && !closed }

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
    pip.onActive = { [weak self] on in if on { self?.releaseInput() } }
    pip.onClosed = { [weak self] in self?.session.finish("background") }
    stage.addInteraction(UIPointerInteraction(delegate: self))
    soft.input = input
    soft.onHide = { [weak self] in self?.stage.becomeFirstResponder() }
    view.addSubview(soft)
    view.addSubview(statsLabel)
    note.numberOfLines = 0
    note.isHidden = true
    view.addSubview(note)
    view.addSubview(status)
    view.addSubview(hud)
    statsLabel.isHidden = !options.stats
    hud.isHidden = true
    hud.capture = capture
    hud.onAction = { [weak self] in self?.act($0) }
    status.onCancel = { [weak self] in self?.session.finish("user") }
    renderer.onSize = { [weak self] s in
      self?.videoSize = s
      self?.view.setNeedsLayout()
    }
    gestures()
    session.onState = { [weak self] in self?.status.show($0) }
    session.onOpen = { [weak self] in self?.opened() }
    session.onMessage = { [weak self] in self?.hostSaid($0) }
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
    let s = hud.sizeThatFits(CGSize(width: b.width - 32, height: b.height))
    hud.frame = CGRect(x: ((b.width - s.width) / 2).rounded(), y: max(view.safeAreaInsets.top, 16), width: s.width, height: s.height)
    statsLabel.sizeToFit()
    statsLabel.frame.origin = CGPoint(x: 12, y: b.height - statsLabel.bounds.height - 12)
    let n = note.sizeThatFits(CGSize(width: min(b.width - 64, 560), height: b.height))
    note.frame = CGRect(x: ((b.width - n.width) / 2).rounded(), y: hud.isHidden ? 24 : hud.frame.maxY + 12, width: n.width, height: n.height)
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
      "\(s.width)×\(s.height)  \(s.chroma444 ? "4:4:4" : "4:2:0")  \(s.fps) fps  \(String(format: "%.1f", s.mbps)) Mbps  \(s.rttMs) ms  perdidos \(s.lost)"
    if !statsLabel.isHidden { view.setNeedsLayout() }
  }

  private func hostSaid(_ m: [String: Any]) {
    switch m["type"] as? String {
    case "clipboardcaps": input.clipboard = m["available"] as? Bool ?? false
    case "clipboard": input.hostCopied(m["text"] as? String ?? "")
    default: break
    }
  }

  private func close(_ reason: String, _ message: String) {
    guard !closed else { return }
    closed = true
    pip.stop()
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
      updateStats()
      view.setNeedsLayout()
    case .secure: input.secureAttention()
    case .mic: toggleMic()
    case .pip: floatAway()
    case .key(let u): input.tap(u)
    }
  }

  // MARK: - Ventana flotante

  private func floatAway() {
    guard pip.supported else { return say("Este iPad no permite la ventana flotante.") }
    if !hud.isHidden { toggleHud() }
    pip.startAndLeave()
  }

  @objc private func swipedUp() { floatAway() }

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
  private var capsNotes: [String] = []
  private var capsNoted = 0

  /// Diagnostico en el registro del PC: de donde sale cada Bloq Mayus.
  private func noteCaps(_ s: String) {
    guard capsNoted < 12 else { return }
    capsNoted += 1
    capsNotes.append("[Enlace] bloq mayus: " + s)
    guard capsNotes.count == 1 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self else { return }
      let lines = self.capsNotes
      self.capsNotes = []
      Task { await self.session.api.log(lines) }
    }
  }

  private func keyDown(_ u: Int, _ text: String) {
    pendingDown.removeValue(forKey: u)?.cancel()
    guard session.open, !shortcutsDown.contains(u), !input.isHeld(u) else { return }
    if shortcut(u) {
      shortcutsDown.insert(u)
      return
    }
    if hud.isHidden || soft.isFirstResponder || Keys.isModifier(u) { input.down(u, text: text) }
    if !hud.isHidden && u == 0x29 { toggleHud() }
  }

  private func keyUp(_ u: Int) {
    // Pulsacion mas corta que la espera del respaldo: se envia entera.
    if let w = pendingDown.removeValue(forKey: u) {
      w.cancel()
      keyDown(u, "")
    }
    uikitDown.remove(u)
    shortcutsDown.remove(u)
    input.up(u)
  }

  fileprivate func presses(_ set: Set<UIPress>, down: Bool) -> Set<UIPress> {
    var rest = set
    for p in set {
      guard let k = p.key else { continue }
      let u = k.keyCode.rawValue
      guard Keys.table[u] != nil else { continue }
      rest.remove(p)
      if u == 0x39 && down { noteCaps("de iPadOS, ignorado (alphaShift=\(k.modifierFlags.contains(.alphaShift)))") }
      if down {
        uikitDown.insert(u)
        keyDown(u, k.characters)
      } else {
        keyUp(u)
      }
    }
    return rest
  }

  private func watch(_ k: GCKeyboard) {
    k.keyboardInput?.keyChangedHandler = { [weak self] _, _, code, down in
      guard let self, self.session.open, UIApplication.shared.applicationState == .active else { return }
      let u = code.rawValue
      if u == 0x39 {
        guard down else { return }
        self.input.toggleCaps()
        return self.noteCaps("tecla fisica, \(self.input.caps ? "activado" : "desactivado")")
      }
      guard Keys.table[u] != nil else { return }
      if !down { return self.keyUp(u) }
      // UIKit trae el caracter y va primero; si no llega, esta es la red.
      guard !self.uikitDown.contains(u), self.pendingDown[u] == nil, !self.soft.isFirstResponder else { return }
      if Keys.isModifier(u) { return self.keyDown(u, "") }
      let w = DispatchWorkItem { [weak self] in
        self?.pendingDown[u] = nil
        self?.keyDown(u, "")
      }
      self.pendingDown[u] = w
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: w)
    }
  }

  private func releaseInput() {
    pendingDown.values.forEach { $0.cancel() }
    pendingDown = [:]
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
    on(UIApplication.willResignActiveNotification) { [weak self] _ in self?.releaseInput() }
    on(UIApplication.willEnterForegroundNotification) { [weak self] _ in self?.session.background(false) }
    on(UIApplication.didBecomeActiveNotification) { [weak self] _ in
      guard let self, !self.closed else { return }
      if self.pip.active { self.pip.stop() }
      self.refreshChrome()
      if !self.soft.isFirstResponder { self.stage.becomeFirstResponder() }
    }
    on(UIApplication.didEnterBackgroundNotification) { [weak self] _ in
      guard let self else { return }
      self.session.background(true)
      // Sin ventana flotante (no empezo o se cerro) la transmision termina.
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
        guard let self, !self.closed, UIApplication.shared.applicationState == .background, !self.pip.active else { return }
        self.session.finish("background")
      }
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
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
    stage.addGestureRecognizer(hover)

    let wheel = add(UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:))), [])
    wheel.allowedScrollTypesMask = .all
    wheel.maximumNumberOfTouches = 0

    let menu = add(UITapGestureRecognizer(target: self, action: #selector(menuTap)), direct)
    menu.numberOfTouchesRequired = 3
    let up = add(UISwipeGestureRecognizer(target: self, action: #selector(swipedUp)), direct)
    up.direction = .up
    up.numberOfTouchesRequired = 3
    let tap = add(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))), direct)
    let tap2 = add(UITapGestureRecognizer(target: self, action: #selector(tapped2(_:))), direct)
    tap2.numberOfTouchesRequired = 2
    let long = add(UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:))), direct)
    let drag = add(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))), direct)
    drag.maximumNumberOfTouches = 1
    drag.allowedScrollTypesMask = []
    let two = add(UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:))), direct)
    two.minimumNumberOfTouches = 2
    two.maximumNumberOfTouches = 2
    two.allowedScrollTypesMask = []
    _ = (tap, long)
  }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { false }

  @objc private func hovered(_ g: UIHoverGestureRecognizer) {
    guard !locked, session.open, hud.isHidden || !hud.frame.contains(g.location(in: view)) else { return }
    if g.state == .began || g.state == .changed { input.move(to: local(g.location(in: view)), in: videoRect.size) }
  }

  @objc private func menuTap() { toggleHud() }

  @objc private func tapped(_ g: UITapGestureRecognizer) {
    guard session.open else { return }
    input.move(to: local(g.location(in: view)), in: videoRect.size)
    input.click(1)
  }

  @objc private func tapped2(_ g: UITapGestureRecognizer) {
    guard session.open else { return }
    input.move(to: local(g.location(in: view)), in: videoRect.size)
    input.click(3)
  }

  @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
    guard g.state == .began, session.open else { return }
    input.move(to: local(g.location(in: view)), in: videoRect.size)
    input.click(3)
  }

  @objc private func dragged(_ g: UIPanGestureRecognizer) {
    guard session.open else { return }
    let p = g.location(in: view), t = g.translation(in: view)
    switch g.state {
    case .began:
      input.move(to: local(CGPoint(x: p.x - t.x, y: p.y - t.y)), in: videoRect.size)
      input.button(1, true)
      input.move(to: local(p), in: videoRect.size)
    case .changed: input.move(to: local(p), in: videoRect.size)
    case .ended, .cancelled, .failed: input.button(1, false)
    default: break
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
  var onHide: (() -> Void)?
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
  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { DispatchQueue.main.async { self.onHide?() } }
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

/// Conectando: estado y una salida.
final class StatusView: UIView {
  var onCancel: (() -> Void)?
  private let label = UILabel()
  private let spin = UIActivityIndicatorView(style: .large)
  private lazy var button = UIButton(configuration: .gray(), primaryAction: UIAction(title: "Cancelar") { [weak self] _ in self?.onCancel?() })

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .preferredFont(forTextStyle: .body)
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 0
    let s = UIStackView(arrangedSubviews: [spin, label, button])
    s.axis = .vertical
    s.alignment = .center
    s.spacing = 20
    s.translatesAutoresizingMaskIntoConstraints = false
    addSubview(s)
    NSLayoutConstraint.activate([
      s.centerXAnchor.constraint(equalTo: centerXAnchor), s.centerYAnchor.constraint(equalTo: centerYAnchor),
      s.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -64),
    ])
    spin.startAnimating()
  }
  required init?(coder: NSCoder) { fatalError() }

  func show(_ t: String) {
    label.text = t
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
  enum Action { case close, quit, smaller, bigger, keyboard, capture, mic, pip, stats, secure, key(Int) }
  var onAction: ((Action) -> Void)?
  var capture = true { didSet { captureButton.isSelected = capture } }
  var mic = false {
    didSet {
      micButton.isSelected = mic
      micButton.configuration?.image = UIImage(systemName: mic ? "mic.fill" : "mic.slash")
    }
  }
  private lazy var micButton = make("mic.slash", "Micrófono", .mic, toggle: true)
  private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
  private let stack = UIStackView()
  private lazy var captureButton = make("cursorarrow.rays", "Capturar mouse", .capture, toggle: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = 20
    layer.cornerCurve = .continuous
    clipsToBounds = true
    blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(blur)

    let main = row([
      make("chevron.up", "Ocultar", .close), make("minus.magnifyingglass", "Reducir escala", .smaller),
      make("plus.magnifyingglass", "Aumentar escala", .bigger), make("keyboard", "Teclado", .keyboard), captureButton, micButton, make("pip.enter", "Flotante", .pip),
      make("chart.bar", "Estadísticas", .stats), make("rectangle.portrait.and.arrow.right", "Salir", .quit),
    ])
    main.spacing = 8
    let keys: [(String, Action)] = [("Esc", .key(0x29))] + (1...12).map { ("F\($0)", .key(0x39 + $0)) }
    let extra: [(String, Action)] = [
      ("Tab", .key(0x2b)), ("Win", .key(0xe3)), ("Supr", .key(0x4c)), ("Inicio", .key(0x4a)), ("Fin", .key(0x4d)), ("Re Pág", .key(0x4b)),
      ("Av Pág", .key(0x4e)), ("Impr", .key(0x46)), ("Ctrl+Alt+Supr", .secure),
    ]
    let hint = UILabel()
    hint.text = "Menú: toca con tres dedos o ⌃⌥M  ·  Ventana flotante: desliza tres dedos hacia arriba  ·  Escala: ⌃⌥↑ y ⌃⌥↓  ·  Esc: ⌘."
    hint.font = .preferredFont(forTextStyle: .footnote)
    hint.textColor = .secondaryLabel
    hint.textAlignment = .center
    hint.numberOfLines = 0
    for v in [main, row(keys.map { small($0.0, $0.1) }), row(extra.map { small($0.0, $0.1) }), hint] { stack.addArrangedSubview(v) }
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
    let right = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
    bottom.priority = .defaultHigh
    right.priority = .defaultHigh
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 16), stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), bottom, right,
    ])
  }
  required init?(coder: NSCoder) { fatalError() }

  override func sizeThatFits(_ s: CGSize) -> CGSize {
    let t = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    return CGSize(width: min(t.width + 32, s.width), height: t.height + 32)
  }

  private func row(_ v: [UIView]) -> UIStackView {
    let s = UIStackView(arrangedSubviews: v)
    s.spacing = 4
    s.alignment = .center
    return s
  }

  private func make(_ icon: String, _ title: String, _ a: Action, toggle: Bool = false) -> UIButton {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: icon)
    c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20)
    c.imagePlacement = .top
    c.imagePadding = 6
    c.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.preferredFont(forTextStyle: .caption1)]))
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
    let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.onAction?(a) })
    b.isPointerInteractionEnabled = true
    if case .quit = a { b.configuration?.baseForegroundColor = .systemRed }
    if toggle {
      b.configurationUpdateHandler = { b in
        b.configuration?.background.backgroundColor = b.isSelected ? UIColor.white.withAlphaComponent(0.18) : .clear
        b.configuration?.background.cornerRadius = 10
      }
    }
    return b
  }

  private func small(_ title: String, _ a: Action) -> UIButton {
    var c = UIButton.Configuration.gray()
    c.title = title
    c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { i in
      var o = i
      o.font = .preferredFont(forTextStyle: .footnote)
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
