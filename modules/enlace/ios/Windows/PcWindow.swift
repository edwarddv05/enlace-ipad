import GameController
import UIKit

/// La escena de iPadOS de una ventana del PC ("PC Window" en Info.plist).
@objc(EnlacePcWindowSceneDelegate)
final class PcWindowSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var controller: PcWindowViewController?

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let ws = scene as? UIWindowScene else { return }
    let act = options.userActivities.first { $0.activityType == WindowsHub.activityType } ?? session.stateRestorationActivity
    let id = (act?.userInfo?["id"] as? NSNumber)?.int64Value ?? (session.userInfo?["enlace.window"] as? NSNumber)?.int64Value ?? 0
    // Tras reiniciar la app no hay transmision: una ventana vieja se cierra.
    guard id != 0, WindowsHub.shared.options != nil else {
      DispatchQueue.main.async { WindowsHub.shared.destroy(scene) }
      return
    }
    session.userInfo = ["enlace.window": NSNumber(value: id)]
    ws.sizeRestrictions?.minimumSize = CGSize(width: 320, height: 220)
    let w = UIWindow(windowScene: ws)
    let vc = PcWindowViewController(id: id, modal: false)
    w.rootViewController = vc
    w.makeKeyAndVisible()
    window = w
    controller = vc
    if let t = act?.userInfo?["title"] as? String { ws.title = t }
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    controller?.sceneGone()
    controller = nil
    window = nil
  }

  func sceneWillEnterForeground(_ scene: UIScene) { controller?.setShown(true) }
  func sceneDidEnterBackground(_ scene: UIScene) { controller?.setShown(false) }
  func sceneDidBecomeActive(_ scene: UIScene) { controller?.becameActive() }

  func stateRestorationActivity(for scene: UIScene) -> NSUserActivity? { nil }
}

/// Una ventana del PC: su video propio (o, mientras no lo hay, su recorte del
/// lienzo), ajustado al tamaño de la ventana del iPad, con el mouse, el
/// trackpad, el toque y el teclado.
final class PcWindowViewController: UIViewController, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
  let id: Int64
  private let modal: Bool
  private let hub = WindowsHub.shared
  private var target: CanvasTarget?
  /// El video propio de la ventana y su capa, debajo de la del lienzo.
  private weak var video: WindowVideo?
  private var own: CanvasTarget?
  private let stage = WindowStage()
  private let surface = UIView()
  private let placeholder = PlaceholderView()
  private let soft = SoftKeyboard()
  private let bar = TouchBar()
  private let titleBar = WindowTitleBar()
  private var layout: PcWindowLayout?
  /// Region dibujada -> region del lienzo, de arriba abajo (las emergentes primero).
  private var hits: [CanvasRegion] = []
  private var shown = true
  private var gone = false
  private lazy var closeButton: UIButton = {
    var c = UIButton.Configuration.filled()
    c.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
    c.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
    c.baseForegroundColor = .white
    c.cornerStyle = .capsule
    c.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
    let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.closeWindow() })
    b.accessibilityLabel = "Cerrar"
    return b
  }()
  private var resizeWork: DispatchWorkItem?
  private var sentSize = CGSize.zero
  private var indirectButtons = 0
  /// La inercia del scroll; el reloj de pantalla solo corre mientras dura.
  private var glide = CGPoint.zero {
    didSet {
      if glide == .zero {
        link?.invalidate()
        link = nil
      } else if link == nil {
        let l = CADisplayLink(target: LinkProxy(self), selector: #selector(LinkProxy.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
      }
    }
  }
  private var glideTime: CFTimeInterval = 0
  private var link: CADisplayLink?
  private var touchScrolling = false
  private var observers: [NSObjectProtocol] = []

  init(id: Int64, modal: Bool) {
    self.id = id
    self.modal = modal
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError() }

  /// Lo que la ventana del PC debe medir: el espacio libre de la ventana del iPad.
  var contentSize: CGSize {
    let a = area.size
    return a.width > 0 ? a : (view.window?.windowScene?.coordinateSpace.bounds.size ?? CGSize(width: 900, height: 640))
  }

  /// Donde se dibuja la ventana del PC: lejos de la barra de estado y de los
  /// controles de ventana de iPadOS (cerrar, minimizar), que la tapaban.
  private var area: CGRect {
    let b = view.bounds
    var a = view.safeAreaLayoutGuide.layoutFrame
    if #available(iOS 26.0, *) { a = view.layoutGuide(for: .safeArea(cornerAdaptation: .vertical)).layoutFrame }
    return a.width > 0 && a.height > 0 ? a : b
  }

  override var prefersHomeIndicatorAutoHidden: Bool { true }
  // Una ventana suelta deja la barra de estado: si la oculta, iPadOS la trata
  // como inmersiva (un juego) y esconde tambien cerrar/minimizar/ampliar.
  override var prefersStatusBarHidden: Bool { modal }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor(white: 0.06, alpha: 1)
    overrideUserInterfaceStyle = .dark
    surface.isUserInteractionEnabled = false
    surface.alpha = 0
    view.addSubview(surface)
    if let r = hub.renderer {
      let t = r.makeTarget()
      surface.layer.addSublayer(t.layer)
      target = t
    }
    stage.owner = self
    stage.isMultipleTouchEnabled = true
    view.addSubview(stage)
    view.addSubview(placeholder)
    view.addSubview(titleBar)
    view.addSubview(soft)
    view.addSubview(bar)
    if modal { view.addSubview(closeButton) }
    placeholder.info = hub.infos[id] ?? [:]
    placeholder.onClose = { [weak self] in self?.closeWindow() }
    placeholder.onRetry = { [weak self] in
      guard let self, let o = self.hub.options else { return }
      try? self.hub.connect(o)
    }
    soft.input = hub.input
    soft.onVisibility = { [weak self] shown in
      self?.bar.keyboardOn = shown
      if !shown { self?.stage.becomeFirstResponder() }
    }
    bar.onAction = { [weak self] in self?.barAction($0) }
    titleBar.onAction = { [weak self] in self?.barAction($0) }
    titleBar.show(hub.infos[id] ?? [:])
    bar.alpha = 0
    stage.addInteraction(UIPointerInteraction(delegate: self))
    gestures()
    let c = NotificationCenter.default
    observers.append(c.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in self?.showBar(false) })
    hubChanged()
    hub.attach(self)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    stage.becomeFirstResponder()
  }

  deinit {
    link?.invalidate()
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let b = view.bounds
    surface.frame = b
    stage.frame = b
    placeholder.frame = b
    soft.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    let s = bar.sizeThatFits(b.size)
    let safe = view.safeAreaLayoutGuide.layoutFrame
    let kb = view.keyboardLayoutGuide.layoutFrame.minY
    let bottom = min(safe.maxY, kb > safe.minY ? kb : safe.maxY) - 12
    bar.frame = CGRect(x: (b.width - s.width) / 2, y: bottom - s.height, width: s.width, height: s.height)
    if modal { closeButton.frame = CGRect(x: safe.minX + 12, y: safe.minY + 8, width: 36, height: 36) }
    // Los controles de ventana de iPadOS van dentro de una barra de titulo,
    // como en las apps del sistema, y no sobre un hueco vacio.
    let top = area.minY - b.minY
    titleBar.isHidden = modal || top < 20
    titleBar.frame = CGRect(x: 0, y: 0, width: b.width, height: max(top, 0))
    if #available(iOS 26.0, *) {
      titleBar.leadingInset = view.layoutGuide(for: .safeArea(cornerAdaptation: .horizontal)).layoutFrame.minX
    } else {
      titleBar.leadingInset = view.safeAreaInsets.left
    }
    [target, own].compactMap { $0 }.forEach(fit)
    place()
    // El PC sigue el tamaño de la ventana del iPad, cuando deja de cambiar.
    let want = area.size
    if want != sentSize, want.width > 0 {
      resizeWork?.cancel()
      let w = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.sentSize = self.area.size
        self.hub.resized(self.id, to: self.sentSize)
      }
      resizeWork = w
      DispatchQueue.main.asyncAfter(deadline: .now() + (sentSize == .zero ? 0 : 0.25), execute: w)
    }
  }

  private func fit(_ t: CanvasTarget) {
    let b = view.bounds
    let scale = view.window?.screen.scale ?? 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    t.layer.frame = b
    t.layer.contentsScale = scale
    t.layer.drawableSize = CGSize(width: (b.width * scale).rounded(), height: (b.height * scale).rounded())
    CATransaction.commit()
  }

  // MARK: - Lo que dice el hub

  /// La ventana tiene (o perdio) su video propio, o llego su primer cuadro.
  func videoChanged() {
    let v = hub.videos[id]
    if v !== video {
      if let o = own { video?.renderer.remove(o) }
      own?.layer.removeFromSuperlayer()
      own = nil
      video = v
      if let v {
        let o = v.renderer.makeTarget()
        surface.layer.insertSublayer(o.layer, at: 0)
        own = o
        if isViewLoaded { fit(o) }
      }
    }
    place()
  }

  func hubChanged() {
    placeholder.info = hub.infos[id] ?? placeholder.info
    titleBar.show(placeholder.info)
    switch hub.state {
    case "ready":
      if layout == nil || !hub.framed { placeholder.show(.loading("Abriendo la ventana…")) } else { reveal() }
    case "connecting": placeholder.show(.loading(hub.message.isEmpty ? "Conectando…" : hub.message))
    case "paused": placeholder.show(.loading("Reconectando…"))
    case "error": placeholder.show(.failed(hub.message.isEmpty ? "Se perdió la conexión con el PC." : hub.message))
    default: placeholder.show(.failed("Desconectado del PC."))
    }
  }

  func firstFrame() { reveal() }

  func layoutChanged(_ l: PcWindowLayout?) {
    guard let l else { return }
    let first = layout == nil
    layout = l
    if !l.title.isEmpty, view.window?.windowScene?.title != l.title {
      view.window?.windowScene?.title = l.title
      titleBar.title = l.title
    }
    place()
    if first { reveal() }
  }

  /// El contenido aparece con un leve zoom cuando ya hay imagen y posicion.
  private func reveal() {
    guard hub.state == "ready", layout != nil, hub.framed else { return }
    placeholder.hide()
    guard surface.alpha < 1 else { return }
    surface.transform = CGAffineTransform(scaleX: 0.985, y: 0.985)
    UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
      self.surface.alpha = 1
      self.surface.transform = .identity
    }
  }

  func pcClosed() {
    gone = true
    placeholder.show(.failed("La ventana se cerró en el PC."))
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.closeWindow() }
  }

  func setShown(_ on: Bool) {
    shown = on
    hub.visible(id, on)
    place()
  }

  func becameActive() {
    hub.focus(id)
    stage.becomeFirstResponder()
  }

  func sceneGone() {
    glide = .zero
    target.map { hub.renderer?.remove($0) }
    target = nil
    if let o = own { video?.renderer.remove(o) }
    own = nil
    hub.detach(self)
  }

  func dismissIfModal() {
    if modal, presentingViewController != nil { dismiss(animated: true) }
  }

  private func closeWindow() {
    if modal {
      sceneGone()
      dismiss(animated: true)
    } else {
      hub.destroy(view.window?.windowScene)
    }
  }

  // MARK: - Recorte

  /// La ventana del PC encaja entera en la del iPad (sin deformarse); sus
  /// menus y dialogos se dibujan encima, desplazados si se salen. Con video
  /// propio la ventana sale de el (con lo que tenga dentro); del lienzo solo
  /// lo que se sale de ella.
  private func place() {
    guard let t = target, let l = layout, let r = hub.renderer else {
      if let t = target { hub.renderer?.update(t, regions: [], canvas: hub.canvas, size: view.bounds.size, visible: false) }
      if let o = own { video?.renderer.update(o, regions: [], canvas: .zero, size: view.bounds.size, visible: false) }
      hits = []
      return
    }
    let b = view.bounds, a = area
    guard a.width > 0, l.rect.width > 0, l.rect.height > 0 else { return }
    let k = min(a.width / l.rect.width, a.height / l.rect.height)
    let scale = view.window?.screen.scale ?? 2
    func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    let base = CGRect(
      x: snap(a.minX + (a.width - l.rect.width * k) / 2), y: snap(a.minY + (a.height - l.rect.height * k) / 2),
      width: snap(l.rect.width * k), height: snap(l.rect.height * k))
    var regions = [CanvasRegion(src: l.rect, dst: base)]
    for p in l.popups {
      // Fuera de la ventana: se mete dentro, a la misma escala si cabe.
      var kk = k
      if p.width * kk > a.width || p.height * kk > a.height { kk = min(a.width / p.width, a.height / p.height) }
      var d = CGRect(
        x: base.minX + (p.minX - l.rect.minX) * k, y: base.minY + (p.minY - l.rect.minY) * k, width: p.width * kk, height: p.height * kk)
      d.origin.x = min(max(d.minX, a.minX), a.maxX - d.width)
      d.origin.y = min(max(d.minY, a.minY), a.maxY - d.height)
      regions.append(CanvasRegion(src: p, dst: CGRect(x: snap(d.minX), y: snap(d.minY), width: snap(d.width), height: snap(d.height))))
    }
    hits = regions.reversed()
    let on = shown && l.visible
    if let v = video, let o = own, v.framed {
      // El cuadro del video es la ventana entera: src en unidades del cuadro.
      let unit = CGSize(width: 1, height: 1)
      v.renderer.update(o, regions: [CanvasRegion(src: CGRect(origin: .zero, size: unit), dst: base)], canvas: unit, size: b.size, visible: on)
      let inside = l.rect.insetBy(dx: -1, dy: -1)
      let outside = regions.dropFirst().filter { !inside.contains($0.src) }
      t.layer.isHidden = outside.isEmpty
      r.update(t, regions: Array(outside), canvas: hub.canvas, size: b.size, visible: on && !outside.isEmpty)
    } else {
      if let o = own { video?.renderer.update(o, regions: [], canvas: .zero, size: b.size, visible: false) }
      t.layer.isHidden = false
      r.update(t, regions: regions, canvas: hub.canvas, size: b.size, visible: on)
    }
  }

  /// Un punto de la ventana del iPad en pixeles del lienzo.
  private func canvasPoint(_ p: CGPoint) -> CGPoint? {
    guard let r = hits.first(where: { $0.dst.contains(p) }) ?? hits.last else { return nil }
    let x = r.src.minX + (p.x - r.dst.minX) / max(r.dst.width, 1) * r.src.width
    let y = r.src.minY + (p.y - r.dst.minY) / max(r.dst.height, 1) * r.src.height
    return CGPoint(x: min(max(x, r.src.minX), r.src.maxX - 1), y: min(max(y, r.src.minY), r.src.maxY - 1))
  }

  private func move(to p: CGPoint) {
    guard hub.ready, let c = canvasPoint(p), hub.canvas.width > 0 else { return }
    hub.input.move(to: c, in: hub.canvas)
  }

  // MARK: - Puntero

  func pointerInteraction(_ i: UIPointerInteraction, styleFor r: UIPointerRegion) -> UIPointerStyle? { nil }

  /// Clics del mouse o el trackpad (sin capturar: el puntero es el del iPad).
  fileprivate func indirect(_ touches: Set<UITouch>, _ e: UIEvent?, ended: Bool) {
    guard let t = touches.first(where: { $0.type == .indirectPointer }), hub.ready else { return }
    hub.focus(id)
    showBar(false)
    move(to: t.location(in: view))
    let mask = ended ? 0 : e?.buttonMask.rawValue ?? 0
    for (bit, b) in [(0, 1), (1, 3), (2, 2)] {
      let on = mask & (1 << bit) != 0
      if on != (indirectButtons & (1 << bit) != 0) { hub.input.button(b, on) }
    }
    indirectButtons = mask
  }

  private func gestures() {
    let direct = [UITouch.TouchType.direct.rawValue as NSNumber, UITouch.TouchType.pencil.rawValue as NSNumber]
    func add<T: UIGestureRecognizer>(_ g: T, _ types: [NSNumber]) -> T {
      g.allowedTouchTypes = types
      g.delegate = self
      stage.addGestureRecognizer(g)
      return g
    }
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
    hover.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
    stage.addGestureRecognizer(hover)

    let wheel = add(UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:))), [])
    wheel.allowedScrollTypesMask = .all
    wheel.maximumNumberOfTouches = 0

    let pinch = add(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))), [UITouch.TouchType.indirectPointer.rawValue as NSNumber])
    _ = pinch

    // Con el dedo: tocar es un clic, mantener es el clic derecho y arrastrar desplaza.
    let tap = add(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))), direct)
    let twoTap = add(UITapGestureRecognizer(target: self, action: #selector(rightTapped(_:))), direct)
    twoTap.numberOfTouchesRequired = 2
    let press = add(UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:))), direct)
    press.minimumPressDuration = 0.45
    let drag = add(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))), direct)
    drag.maximumNumberOfTouches = 2
    tap.require(toFail: press)
    _ = drag
  }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { false }

  @objc private func hovered(_ g: UIHoverGestureRecognizer) {
    guard g.state == .began || g.state == .changed else { return }
    move(to: g.location(in: view))
  }

  @objc private func tapped(_ g: UITapGestureRecognizer) {
    guard hub.ready else { return }
    hub.focus(id)
    showBar(true)
    move(to: g.location(in: view))
    hub.input.click(1)
    tapFeedback(at: g.location(in: view))
  }

  @objc private func rightTapped(_ g: UITapGestureRecognizer) {
    guard hub.ready else { return }
    hub.focus(id)
    move(to: g.location(in: view))
    hub.input.click(3)
    tapFeedback(at: g.location(in: view))
  }

  @objc private func pressed(_ g: UILongPressGestureRecognizer) {
    guard g.state == .began, hub.ready else { return }
    hub.focus(id)
    move(to: g.location(in: view))
    hub.input.click(3)
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    tapFeedback(at: g.location(in: view))
  }

  @objc private func dragged(_ g: UIPanGestureRecognizer) {
    guard hub.ready else { return }
    switch g.state {
    case .began:
      hub.focus(id)
      showBar(true)
      move(to: g.location(in: view))
      glide = .zero
    case .changed:
      let t = g.translation(in: view)
      g.setTranslation(.zero, in: view)
      wheel(t)
    case .ended:
      let v = g.velocity(in: view)
      if hypot(v.x, v.y) > 250 {
        glide = v
        glideTime = CACurrentMediaTime()
      }
    default: glide = .zero
    }
  }

  @objc private func pinched(_ g: UIPinchGestureRecognizer) {
    guard hub.ready, g.state == .changed else {
      if g.state == .ended || g.state == .cancelled { hub.input.zoomEnd() }
      return
    }
    let steps = Int((log(Double(g.scale)) * 6).rounded())
    if steps != 0 {
      g.scale = 1
      hub.input.zoom(steps)
    }
  }

  @objc private func scrolled(_ g: UIPanGestureRecognizer) {
    guard hub.ready else { return }
    switch g.state {
    case .began, .changed:
      if g.state == .began { move(to: g.location(in: view)) }
      glide = .zero
      let t = g.translation(in: view)
      g.setTranslation(.zero, in: view)
      wheel(t)
    case .ended:
      let v = g.velocity(in: view)
      if hypot(v.x, v.y) > 250 {
        glide = v
        glideTime = CACurrentMediaTime()
      }
    default: glide = .zero
    }
  }

  private func wheel(_ p: CGPoint) {
    let k = ((hub.options?.naturalScroll ?? true) ? 1.0 : -1.0) * 120 / 45
    hub.input.wheel(x: -Double(p.x) * k, y: Double(p.y) * k)
  }

  @objc fileprivate func tick(_ l: CADisplayLink) {
    guard glide != .zero else { return }
    let now = CACurrentMediaTime(), dt = min(now - glideTime, 0.05)
    glideTime = now
    wheel(CGPoint(x: glide.x * dt, y: glide.y * dt))
    let decay = pow(0.02, dt)
    glide = CGPoint(x: glide.x * decay, y: glide.y * decay)
    if hypot(glide.x, glide.y) < 25 { glide = .zero }
  }

  /// Un anillo que se abre donde se toco: el toque llego al PC.
  private func tapFeedback(at p: CGPoint) {
    let ring = UIView(frame: CGRect(x: p.x - 18, y: p.y - 18, width: 36, height: 36))
    ring.isUserInteractionEnabled = false
    ring.layer.cornerRadius = 18
    ring.layer.borderWidth = 2
    ring.layer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
    ring.backgroundColor = UIColor.white.withAlphaComponent(0.12)
    ring.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
    view.insertSubview(ring, belowSubview: bar)
    UIView.animate(withDuration: 0.38, delay: 0, options: [.curveEaseOut]) {
      ring.transform = CGAffineTransform(scaleX: 1.15, y: 1.15)
      ring.alpha = 0
    } completion: { _ in ring.removeFromSuperview() }
  }

  // MARK: - Barra tactil

  private func showBar(_ on: Bool) {
    let want: CGFloat = on && GCKeyboard.coalesced == nil ? 1 : 0
    guard bar.alpha != want else { return }
    if want == 1 { bar.transform = CGAffineTransform(translationX: 0, y: 16) }
    UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
      self.bar.alpha = want
      self.bar.transform = .identity
    }
  }

  private func barAction(_ a: TouchBar.Action) {
    guard hub.ready else { return }
    hub.focus(id)
    UISelectionFeedbackGenerator().selectionChanged()
    switch a {
    case .keyboard: if soft.isFirstResponder { _ = soft.resignFirstResponder() } else { _ = soft.becomeFirstResponder() }
    case .undo: hub.input.chord([0xe0], 0x1d)
    case .copy: hub.input.chord([0xe0], 0x06)
    case .paste: hub.input.pasteFromDevice()
    case .escape: hub.input.tap(0x29)
    case .tab: hub.input.tap(0x2b)
    case .windows: hub.input.tap(0xe3)
    case .delete: hub.input.tap(0x4c)
    case .closeOnPc: hub.quitOnPc(id)
    case .hide: showBar(false)
    }
  }

  // MARK: - Teclado

  fileprivate func presses(_ set: Set<UIPress>, down: Bool) -> Set<UIPress> {
    var rest = set
    for p in set {
      guard let k = p.key else { continue }
      let u = k.keyCode.rawValue
      guard Keys.table[u] != nil, u != 0x39 else { continue }
      rest.remove(p)
      hub.focus(id)
      if down {
        showBar(false)
        hub.keyDown(u, k.characters, unmodified: k.charactersIgnoringModifiers, globe: Input.globe(k.modifierFlags))
      } else {
        hub.keyUp(u)
      }
    }
    return rest
  }
}

/// Recibe el teclado fisico y los clics de la ventana.
final class WindowStage: UIView {
  weak var owner: PcWindowViewController?
  override var canBecomeFirstResponder: Bool { true }
  override var canBecomeFocused: Bool { false }

  // Los atajos que iPadOS usaria (cerrar, buscar, nueva ventana...) van al PC.
  private static let claimed: [UIKeyCommand] = {
    var out: [UIKeyCommand] = []
    for k in ["q", "n", "o", "p", "t", "f", "m", "r", "s", "a", "c", "v", "x", "z", ",", "."] {
      for m in [UIKeyModifierFlags.command, [.command, .shift], [.command, .alternate]] {
        let c = UIKeyCommand(input: k, modifierFlags: m, action: #selector(WindowStage.ignore))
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

/// Mientras conecta o si algo falla: el icono y el nombre de la ventana.
final class PlaceholderView: UIView {
  enum Mode { case loading(String), failed(String) }
  var onClose: (() -> Void)?
  var onRetry: (() -> Void)?
  var info: [String: Any] = [:] {
    didSet {
      title.text = (info["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Ventana del PC"
      app.text = info["app"] as? String
      if let s = info["icon"] as? String, let d = Data(base64Encoded: s), let i = UIImage(data: d) {
        icon.image = i
      } else {
        icon.image = UIImage(systemName: "macwindow")
      }
    }
  }
  private let icon = UIImageView()
  private let title = UILabel()
  private let app = UILabel()
  private let status = UILabel()
  private let spin = UIActivityIndicatorView(style: .medium)
  private lazy var retry = UIButton(configuration: .filled(), primaryAction: UIAction(title: "Reintentar") { [weak self] _ in self?.onRetry?() })
  private lazy var close = UIButton(configuration: .gray(), primaryAction: UIAction(title: "Cerrar") { [weak self] _ in self?.onClose?() })
  private let stack = UIStackView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = UIColor(white: 0.06, alpha: 1)
    icon.contentMode = .scaleAspectFit
    icon.tintColor = .secondaryLabel
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
    icon.layer.shadowColor = UIColor.black.cgColor
    icon.layer.shadowOpacity = 0.35
    icon.layer.shadowRadius = 14
    icon.layer.shadowOffset = CGSize(width: 0, height: 6)
    title.font = .preferredFont(forTextStyle: .headline)
    title.textColor = .label
    title.textAlignment = .center
    title.numberOfLines = 2
    app.font = .preferredFont(forTextStyle: .subheadline)
    app.textColor = .secondaryLabel
    status.font = .preferredFont(forTextStyle: .footnote)
    status.textColor = .secondaryLabel
    status.textAlignment = .center
    status.numberOfLines = 0
    let row = UIStackView(arrangedSubviews: [spin, status])
    row.spacing = 8
    row.alignment = .center
    let buttons = UIStackView(arrangedSubviews: [close, retry])
    buttons.spacing = 10
    [icon, title, app, row, buttons].forEach { stack.addArrangedSubview($0) }
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 8
    stack.setCustomSpacing(16, after: icon)
    stack.setCustomSpacing(18, after: app)
    stack.setCustomSpacing(18, after: row)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
    ])
    retry.isHidden = true
    close.isHidden = true
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(_ m: Mode) {
    let wasHidden = isHidden || alpha < 1
    isHidden = false
    switch m {
    case .loading(let t):
      status.text = t
      status.textColor = .secondaryLabel
      spin.startAnimating()
      retry.isHidden = true
      close.isHidden = true
      breathe(true)
    case .failed(let t):
      status.text = t
      status.textColor = .systemOrange
      spin.stopAnimating()
      retry.isHidden = false
      close.isHidden = false
      breathe(false)
    }
    if wasHidden {
      alpha = 0
      UIView.animate(withDuration: 0.25) { self.alpha = 1 }
    }
  }

  func hide() {
    guard !isHidden else { return }
    UIView.animate(withDuration: 0.3, animations: { self.alpha = 0 }) { _ in
      if self.alpha == 0 {
        self.isHidden = true
        self.breathe(false)
      }
    }
  }

  /// El icono respira mientras espera.
  private func breathe(_ on: Bool) {
    icon.layer.removeAnimation(forKey: "breathe")
    guard on, !UIAccessibility.isReduceMotionEnabled else { return }
    let a = CABasicAnimation(keyPath: "transform.scale")
    a.fromValue = 1
    a.toValue = 1.06
    a.duration = 1.1
    a.autoreverses = true
    a.repeatCount = .infinity
    a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    icon.layer.add(a, forKey: "breathe")
  }
}

/// La barra de titulo de una ventana del PC: el icono y el nombre del programa,
/// a la derecha de los controles de ventana de iPadOS, y un menu con lo que la
/// ventana del PC no tiene en el iPad (teclado, teclas, cerrarla en el PC).
final class WindowTitleBar: UIView {
  var onAction: ((TouchBar.Action) -> Void)?
  /// Donde terminan los controles de ventana: nada se dibuja a su izquierda.
  var leadingInset: CGFloat = 0 { didSet { if leadingInset != oldValue { setNeedsLayout() } } }
  var title: String {
    get { label.text ?? "" }
    set {
      guard label.text != newValue else { return }
      label.text = newValue
      setNeedsLayout()
    }
  }
  private let icon = UIImageView()
  private let label = UILabel()
  private let line = UIView()
  private lazy var more: UIButton = {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: "ellipsis.circle")
    c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
    c.baseForegroundColor = UIColor.white.withAlphaComponent(0.75)
    c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
    let b = UIButton(configuration: c)
    b.accessibilityLabel = "Opciones de la ventana"
    b.showsMenuAsPrimaryAction = true
    b.isPointerInteractionEnabled = true
    b.menu = UIMenu(children: [
      UIAction(title: "Teclado", image: UIImage(systemName: "keyboard")) { [weak self] _ in self?.onAction?(.keyboard) },
      UIMenu(title: "Teclas", image: UIImage(systemName: "command"), children: [
        UIAction(title: "Esc", image: UIImage(systemName: "escape")) { [weak self] _ in self?.onAction?(.escape) },
        UIAction(title: "Tab", image: UIImage(systemName: "arrow.right.to.line")) { [weak self] _ in self?.onAction?(.tab) },
        UIAction(title: "Tecla Windows", image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in self?.onAction?(.windows) },
        UIAction(title: "Suprimir", image: UIImage(systemName: "delete.right")) { [weak self] _ in self?.onAction?(.delete) },
      ]),
      UIMenu(options: .displayInline, children: [
        UIAction(title: "Cerrar la ventana en el PC", image: UIImage(systemName: "xmark.rectangle"), attributes: .destructive) {
          [weak self] _ in self?.onAction?(.closeOnPc)
        }
      ]),
    ])
    return b
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = UIColor(white: 0.11, alpha: 1)
    icon.contentMode = .scaleAspectFit
    icon.tintColor = .secondaryLabel
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.textColor = UIColor.white.withAlphaComponent(0.85)
    label.lineBreakMode = .byTruncatingTail
    line.backgroundColor = UIColor.white.withAlphaComponent(0.08)
    [icon, label, line, more].forEach(addSubview)
    isAccessibilityElement = false
    label.accessibilityTraits = .header
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(_ info: [String: Any]) {
    if let s = info["icon"] as? String, let d = Data(base64Encoded: s), let i = UIImage(data: d) {
      icon.image = i
    } else {
      icon.image = UIImage(systemName: "macwindow")
    }
    if let t = info["title"] as? String, !t.isEmpty, label.text?.isEmpty ?? true { title = t }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let b = bounds, scale = window?.screen.scale ?? 2
    line.frame = CGRect(x: 0, y: b.height - 1 / scale, width: b.width, height: 1 / scale)
    let m = more.sizeThatFits(b.size)
    more.frame = CGRect(x: b.width - m.width - 10, y: (b.height - m.height) / 2, width: m.width, height: m.height)
    // El titulo centrado en la ventana, salvo que choque con los controles o el menu.
    let side: CGFloat = 16, gap: CGFloat = 7
    let lo = leadingInset + 12, hi = more.frame.minX - 8
    let room = max(0, hi - lo - side - gap)
    let w = min(label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: b.height)).width, room)
    let row = side + gap + w
    let x = min(max((b.width - row) / 2, lo), hi - row)
    icon.frame = CGRect(x: x, y: (b.height - side) / 2, width: side, height: side)
    label.frame = CGRect(x: x + side + gap, y: 0, width: w, height: b.height)
  }
}

/// Para usar la ventana sin teclado: aparece al tocar con el dedo.
final class TouchBar: UIView {
  enum Action { case keyboard, undo, copy, paste, escape, tab, windows, delete, closeOnPc, hide }
  var onAction: ((Action) -> Void)?
  var keyboardOn = false { didSet { keyboardButton.isSelected = keyboardOn } }
  private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
  private let stack = UIStackView()
  private lazy var keyboardButton = button("keyboard", "Teclado", .keyboard)

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = 26
    layer.cornerCurve = .continuous
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.3
    layer.shadowRadius = 18
    layer.shadowOffset = CGSize(width: 0, height: 8)
    blur.layer.cornerRadius = 26
    blur.layer.cornerCurve = .continuous
    blur.clipsToBounds = true
    blur.layer.borderWidth = 0.5
    blur.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
    addSubview(blur)
    let more = UIButton(configuration: Self.config("ellipsis"))
    more.accessibilityLabel = "Más teclas"
    more.showsMenuAsPrimaryAction = true
    more.menu = UIMenu(children: [
      UIAction(title: "Esc", image: UIImage(systemName: "escape")) { [weak self] _ in self?.onAction?(.escape) },
      UIAction(title: "Tab", image: UIImage(systemName: "arrow.right.to.line")) { [weak self] _ in self?.onAction?(.tab) },
      UIAction(title: "Tecla Windows", image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in self?.onAction?(.windows) },
      UIAction(title: "Suprimir", image: UIImage(systemName: "delete.right")) { [weak self] _ in self?.onAction?(.delete) },
      UIMenu(options: .displayInline, children: [
        UIAction(title: "Cerrar la ventana en el PC", image: UIImage(systemName: "xmark.rectangle"), attributes: .destructive) { [weak self] _ in
          self?.onAction?(.closeOnPc)
        },
        UIAction(title: "Ocultar esta barra", image: UIImage(systemName: "chevron.down")) { [weak self] _ in self?.onAction?(.hide) },
      ]),
    ])
    [keyboardButton, button("arrow.uturn.backward", "Deshacer", .undo), button("doc.on.doc", "Copiar", .copy),
     button("doc.on.clipboard", "Pegar del iPad", .paste), more].forEach { stack.addArrangedSubview($0) }
    stack.spacing = 2
    blur.contentView.addSubview(stack)
  }

  required init?(coder: NSCoder) { fatalError() }

  private static func config(_ icon: String) -> UIButton.Configuration {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: icon)
    c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 13, bottom: 12, trailing: 13)
    return c
  }

  private func button(_ icon: String, _ label: String, _ a: Action) -> UIButton {
    let b = UIButton(configuration: Self.config(icon), primaryAction: UIAction { [weak self] _ in self?.onAction?(a) })
    b.accessibilityLabel = label
    b.isPointerInteractionEnabled = true
    b.configurationUpdateHandler = { b in
      b.configuration?.background.backgroundColor = b.isSelected ? UIColor.white.withAlphaComponent(0.2) : .clear
      b.configuration?.background.cornerRadius = 20
    }
    return b
  }

  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let s = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    return CGSize(width: s.width + 12, height: max(52, s.height + 8))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    blur.frame = bounds
    let s = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    stack.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 26).cgPath
  }
}

/// El reloj de pantalla retiene a su objetivo: este intermediario no retiene
/// la ventana, asi que al cerrarla no queda nada corriendo.
@MainActor private final class LinkProxy {
  weak var owner: PcWindowViewController?
  init(_ o: PcWindowViewController) { owner = o }
  @objc func tick(_ l: CADisplayLink) {
    if let o = owner { o.tick(l) } else { l.invalidate() }
  }
}
