import GameController
import UIKit

struct WindowsOptions {
  var url: String
  var hostId: String
  var host: String
  var hostOs: String
  var appId: Int
  var fps: Int
  var kbps: Int
  var tcpOnly: Bool
  var chroma444: Bool
  /// Pixeles del PC por punto del iPad, en %: 200 = nitido 1:1.
  var scale: Int
  var naturalScroll: Bool
  var sensitivity: Double
  var saver = SaverOptions()
}

/// Donde esta una ventana del PC en el lienzo (pixeles) y lo que tiene encima.
struct PcWindowLayout: Equatable {
  var rect: CGRect
  var popups: [CGRect]
  var title: String
  var visible: Bool
  var focused: Bool
}

/// El modo ventanas: una transmision del lienzo (entrada, sonido y el recorte
/// de reserva), un video propio por cada ventana abierta cuando el PC lo
/// puede dar, y una escena de iPadOS por cada ventana del PC. Todo en el hilo
/// principal.
final class WindowsHub {
  static let shared = WindowsHub()
  static let activityType = "com.edwarddv05.enlace.window"

  /// Eventos para la app (nombre, cuerpo).
  var emit: ((String, [String: Any]) -> Void)?
  let input = Input()
  let renderer = CanvasRenderer()
  private(set) var options: WindowsOptions?
  private(set) var state = "idle"
  private(set) var message = ""
  private(set) var canvas = CGSize.zero
  private(set) var ready = false
  /// Ya llego el primer cuadro de esta transmision.
  private(set) var framed = false
  private(set) var layouts: [Int64: PcWindowLayout] = [:]
  private(set) var infos: [Int64: [String: Any]] = [:]
  /// El video propio de cada ventana que lo tiene.
  private(set) var videos: [Int64: WindowVideo] = [:]
  private var session: StreamSession?
  /// Lo elegido en el boton del modo ahorro: sigue tras una reconexion.
  private var saverChoice: Bool?
  private var views: [Int64: Weak] = [:]
  private var listing: [[String: Any]] = []
  private var wantList = false
  private var wantThumbs = false
  private var capsSeen = false
  private var retries = 0
  private var backgroundEnd: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []
  /// El ultimo id con el foco del teclado.
  private(set) var focused: Int64 = 0

  private final class Weak {
    weak var vc: PcWindowViewController?
    init(_ v: PcWindowViewController) { vc = v }
  }

  private init() {
    let c = NotificationCenter.default
    observers.append(c.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
      self?.wentBackground()
    })
    observers.append(c.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
      self?.cameBack()
    })
    renderer?.onFirstFrame = { [weak self] in
      self?.framed = true
      self?.views.values.forEach { $0.vc?.firstFrame() }
    }
  }

  var connected: Bool { session.map { !$0.ended } ?? false }
  var pxPerPoint: CGFloat { CGFloat(options?.scale ?? 200) / 100 }

  // MARK: - Conexion

  func connect(_ o: WindowsOptions) throws {
    if connected, let old = options, old.url == o.url, old.host == o.host, old.appId == o.appId {
      options = o
      return announce()
    }
    disconnect(quiet: true)
    guard let renderer else { throw EnlaceError(code: "metal", message: "Este dispositivo no tiene Metal.") }
    let api = try Api.of(o.url)
    options = o
    retries = 0
    open(api, o, renderer)
  }

  private func open(_ api: Api, _ o: WindowsOptions, _ renderer: CanvasRenderer) {
    // 60 fps bastan para ventanas y dejan el codificador del PC holgado en 4K.
    let fps = min(o.fps > 0 ? o.fps : 60, 60)
    let c = StreamConfig(
      host: o.host, hostOs: o.hostOs, hostId: o.hostId, appId: o.appId, quitDesktopOnExit: true,
      width: Ventanas.canvasW, height: Ventanas.canvasH, fps: fps, kbps: o.kbps, chroma444: o.chroma444, tcpOnly: o.tcpOnly,
      windows: true, saver: o.saver)
    let s = StreamSession(api: api, config: c, renderer: renderer)
    s.onState = { [weak self, weak s] m in
      guard let self, s === self.session else { return }
      self.set("connecting", m)
    }
    s.onOpen = { [weak self, weak s] in
      guard let self, s === self.session else { return }
      self.opened()
    }
    s.onMessage = { [weak self, weak s] m in
      guard let self, s === self.session else { return }
      self.hostSaid(m)
    }
    s.onWindows = { [weak self, weak s] m in
      guard let self, s === self.session else { return }
      self.windowsSaid(m)
    }
    s.onSaver = { [weak self, weak s] _, _ in
      guard let self, s === self.session else { return }
      self.announce()
    }
    s.onEnd = { [weak self, weak s] reason, message in
      guard let self, let s, s === self.session else { return }
      self.ended(reason, message)
    }
    session = s
    ready = false
    framed = false
    capsSeen = false
    renderer.start()
    input.hostUsesCommand = o.hostOs == "macos"
    input.send = { [weak s] in s?.send($0) }
    input.motionReady = { [weak s] in s?.motionReady ?? false }
    input.motion = { [weak s] in s?.transmitMotion($0) }
    set("connecting", "Conectando con el PC…")
    s.start()
  }

  func disconnect(quiet: Bool = false) {
    backgroundEnd?.cancel()
    guard let s = session else {
      if !quiet { set("idle", "") }
      return
    }
    session = nil
    if !s.ended { s.sendWindows(["op": "bye"]) }
    input.end()
    input.releaseAll()
    watchCaps(false)
    // El PC devuelve cada ventana a su sitio al cerrarse el canal.
    s.finish("user")
    ready = false
    layouts = [:]
    endVideos()
    if !quiet {
      saverChoice = nil
      set("idle", "")
      closeAllScenes()
    }
  }

  private func opened() {
    input.begin()
    watchCaps(true)
    set("connecting", "Preparando las ventanas…")
    session?.sendWindows(["op": "hello", "scale": options?.scale ?? 200])
    let s = session
    // Sin respuesta, el MoonlightWeb del PC no tiene el canal de ventanas.
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
      guard let self, s === self.session, !self.ready, self.connected else { return }
      if !self.capsSeen {
        self.fail("El MoonlightWeb del PC todavía no tiene el modo ventanas. Instala la versión nueva en el PC.")
      } else {
        self.fail("EnlacePC no respondió. Ábrelo en el PC (o reinstálalo con windows\\instalar.ps1).")
      }
    }
  }

  private func fail(_ why: String) {
    session?.finish("error", why)
  }

  private func ended(_ reason: String, _ message: String) {
    let wasReady = ready
    ready = false
    input.end()
    input.releaseAll()
    watchCaps(false)
    session = nil
    endVideos()
    if reason == "background" {
      set("paused", "En pausa mientras Enlace está en segundo plano.")
      return
    }
    // Una caida con ventanas abiertas: se vuelve a intentar sola.
    if wasReady, reason == "lost" || reason == "error", !views.isEmpty, retries < 3, let o = options, let r = renderer,
      let api = try? Api.of(o.url) {
      retries += 1
      set("connecting", "Reconectando…")
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(retries)) { [weak self] in
        guard let self, self.session == nil, self.options != nil else { return }
        self.open(api, o, r)
      }
      return
    }
    let text = message.isEmpty ? (reason == "user" ? "" : "Se perdió la conexión con el PC.") : message
    set(reason == "user" ? "idle" : "error", text, reason: reason)
  }

  private func wentBackground() {
    guard connected else { return }
    session?.background(true)
    videos.values.forEach { $0.background(true) }
    let w = DispatchWorkItem { [weak self] in
      guard let self, UIApplication.shared.applicationState == .background else { return }
      self.session?.finish("background")
    }
    backgroundEnd?.cancel()
    backgroundEnd = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: w)
  }

  private func cameBack() {
    backgroundEnd?.cancel()
    backgroundEnd = nil
    if connected {
      session?.background(false)
      videos.values.forEach { $0.background(false) }
      return
    }
    // Volver a la app reabre las ventanas que seguian abiertas.
    if state == "paused", let o = options, let r = renderer, let api = try? Api.of(o.url) {
      retries = 0
      open(api, o, r)
    }
  }

  private func set(_ st: String, _ m: String, reason: String = "") {
    state = st
    message = m
    announce(reason: reason)
    views.values.forEach { $0.vc?.hubChanged() }
  }

  func announce(reason: String = "") {
    var body: [String: Any] = ["state": state, "message": message, "reason": reason, "open": Array(views.keys).map { NSNumber(value: $0) }]
    body["saver"] = session?.saving ?? false
    body["saverSupported"] = session?.saverSupported ?? false
    if let o = options { body["url"] = o.url; body["host"] = o.host }
    emit?("onWindowsState", body)
  }

  // MARK: - Lo que dice el PC

  private func hostSaid(_ m: [String: Any]) {
    switch m["type"] as? String {
    case "enlacecaps":
      if let saverChoice { session?.setSaver(saverChoice) }
      announce()
    case "windowscaps": capsSeen = m["available"] as? Bool == true
    case "clipboardcaps":
      let canInjectCommand = m["pasteModifier"] as? String == "meta"
      if canInjectCommand { input.hostUsesCommand = true }
      input.clipboard = (m["available"] as? Bool == true) && (!input.hostUsesCommand || canInjectCommand)
    case "clipboard": input.hostCopied(m["text"] as? String ?? "")
    default: break
    }
  }

  private static func id(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }

  private static func rect(_ v: Any?) -> CGRect? {
    guard let a = v as? [NSNumber], a.count == 4 else { return nil }
    return CGRect(x: a[0].doubleValue, y: a[1].doubleValue, width: a[2].doubleValue, height: a[3].doubleValue)
  }

  private func windowsSaid(_ m: [String: Any]) {
    switch m["op"] as? String {
    case "ready":
      if let c = m["canvas"] as? [NSNumber], c.count == 2 { canvas = CGSize(width: c[0].doubleValue, height: c[1].doubleValue) }
      ready = true
      retries = 0
      set("ready", "")
      // Las que ya estaban abiertas (una reconexion) vuelven al lienzo.
      for (id, w) in views { if let vc = w.vc { requestOpen(id, size: vc.contentSize) } }
      if wantList { list(thumbs: wantThumbs) }
    case "window":
      if let w = m["window"] as? [String: Any] {
        let id = Self.id(w["id"])
        infos[id] = w
        listing.append(w)
      }
    case "listend":
      emit?("onWindowsList", ["windows": listing])
      listing = []
    case "thumb":
      emit?("onWindowsThumb", ["id": NSNumber(value: Self.id(m["id"])), "jpeg": m["jpeg"] ?? "", "w": m["w"] ?? 0, "h": m["h"] ?? 0])
    case "apps":
      emit?("onWindowsApps", ["apps": m["apps"] ?? [], "done": m["done"] ?? true])
    case "layout":
      if let c = m["canvas"] as? [NSNumber], c.count == 2 { canvas = CGSize(width: c[0].doubleValue, height: c[1].doubleValue) }
      var next: [Int64: PcWindowLayout] = [:]
      for case let i as [String: Any] in (m["items"] as? [Any] ?? []) {
        guard let r = Self.rect(i["rect"]) else { continue }
        let id = Self.id(i["id"])
        let popups = (i["popups"] as? [Any] ?? []).compactMap { Self.rect($0) }
        next[id] = PcWindowLayout(
          rect: r, popups: popups, title: i["title"] as? String ?? "", visible: i["visible"] as? Bool ?? true,
          focused: i["focused"] as? Bool ?? false)
      }
      layouts = next
      for (id, w) in views { w.vc?.layoutChanged(next[id]) }
    case "stream":
      // MoonlightWeb manda esta ventana sola, en su propio canal.
      let id = Self.id(m["id"])
      guard let ch = (m["channel"] as? NSNumber)?.intValue, let c = session?.windowVideoChannel(ch),
        let v = WindowVideo(id: id, channel: c)
      else { break }
      videos[id]?.end()
      v.askKey = { [weak self, weak v] in
        guard let self, let v, self.videos[id] === v else { return }
        self.session?.sendWindows(["op": "keyframe", "id": NSNumber(value: id)])
      }
      v.onLost = { [weak self] in self?.session?.windowLost($0) }
      v.onFirstFrame = { [weak self] in self?.views[id]?.vc?.videoChanged() }
      videos[id] = v
      views[id]?.vc?.videoChanged()
    case "streamend", "streamfail":
      let id = Self.id(m["id"])
      if let why = m["why"] as? String { NSLog("[Enlace] ventana \(id) sin video propio: \(why)") }
      endVideo(id)
    case "gone":
      let id = Self.id(m["id"])
      layouts[id] = nil
      endVideo(id)
      emit?("onWindowsGone", ["id": NSNumber(value: id)])
      views[id]?.vc?.pcClosed()
    case "appeared":
      // Una ventana nueva de un programa abierto en el iPad: su propia ventana.
      if let w = m["window"] as? [String: Any] { present(w, from: nil) }
    case "unavailable":
      fail(m["why"] as? String ?? "EnlacePC no está disponible en el PC.")
    case "error":
      NSLog("[Enlace] ventanas: \(m["about"] ?? "") \(m["message"] ?? "")")
      if m["about"] as? String == "open" { views.values.forEach { $0.vc?.hubChanged() } }
    default: break
    }
  }

  private func endVideo(_ id: Int64) {
    guard let v = videos.removeValue(forKey: id) else { return }
    v.end()
    views[id]?.vc?.videoChanged()
  }

  private func endVideos() {
    let ids = Array(videos.keys)
    ids.forEach(endVideo)
  }

  // MARK: - Para la app

  func list(thumbs: Bool) {
    wantList = true
    wantThumbs = thumbs
    guard ready else { return }
    listing = []
    session?.sendWindows(["op": "list", "thumbs": thumbs])
  }

  func setSaver(_ on: Bool) {
    saverChoice = on
    session?.setSaver(on)
    announce()
  }

  func apps() { session?.sendWindows(["op": "apps"]) }

  func launch(_ path: String) { session?.sendWindows(["op": "launch", "path": path]) }

  func quitOnPc(_ id: Int64) { session?.sendWindows(["op": "quit", "id": NSNumber(value: id)]) }

  // MARK: - Escenas

  /// Abre la ventana del PC en una ventana propia del iPad (o la trae al frente).
  func present(_ info: [String: Any], from requesting: UIWindowScene?) {
    let id = Self.id(info["id"])
    guard id != 0 else { return }
    var w = info
    w["icon"] = info["icon"] ?? infos[id]?["icon"]
    infos[id] = w
    let title = w["title"] as? String ?? "Ventana del PC"
    let app = UIApplication.shared
    if let existing = app.openSessions.first(where: { ($0.userInfo?["enlace.window"] as? NSNumber)?.int64Value == id }) {
      let opts = UIScene.ActivationRequestOptions()
      opts.requestingScene = requesting
      app.requestSceneSessionActivation(existing, userActivity: nil, options: opts, errorHandler: nil)
      return
    }
    guard app.supportsMultipleScenes else { return presentModal(id) }
    let act = NSUserActivity(activityType: Self.activityType)
    act.title = title
    act.userInfo = ["id": NSNumber(value: id), "title": title]
    let opts = UIScene.ActivationRequestOptions()
    opts.requestingScene = requesting ?? app.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
    app.requestSceneSessionActivation(nil, userActivity: act, options: opts) { [weak self] e in
      NSLog("[Enlace] no se abrio la ventana: \(e)")
      DispatchQueue.main.async { self?.presentModal(id) }
    }
  }

  /// En iPhone (una sola ventana): a pantalla completa sobre la app.
  private func presentModal(_ id: Int64) {
    guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
      var top = scene.keyWindow?.rootViewController
    else { return }
    while let p = top.presentedViewController { top = p }
    let vc = PcWindowViewController(id: id, modal: true)
    vc.modalPresentationStyle = .fullScreen
    top.present(vc, animated: true)
  }

  private func closeAllScenes() {
    for s in UIApplication.shared.openSessions where s.userInfo?["enlace.window"] != nil {
      UIApplication.shared.requestSceneSessionDestruction(s, options: nil, errorHandler: nil)
    }
    views.values.forEach { $0.vc?.dismissIfModal() }
  }

  func destroy(_ scene: UIScene?) {
    guard let s = scene?.session else { return }
    let o = UIWindowSceneDestructionRequestOptions()
    o.windowDismissalAnimation = .standard
    UIApplication.shared.requestSceneSessionDestruction(s, options: o, errorHandler: nil)
  }

  // MARK: - Lo que pide cada ventana

  func attach(_ vc: PcWindowViewController) {
    views[vc.id] = Weak(vc)
    if videos[vc.id] != nil { vc.videoChanged() }
    announce()
    if ready { requestOpen(vc.id, size: vc.contentSize) }
  }

  func detach(_ vc: PcWindowViewController) {
    guard views[vc.id]?.vc === vc || views[vc.id]?.vc == nil else { return }
    views[vc.id] = nil
    layouts[vc.id] = nil
    endVideo(vc.id)
    if focused == vc.id {
      focused = 0
      input.releaseAll()
    }
    session?.sendWindows(["op": "close", "id": NSNumber(value: vc.id)])
    announce()
  }

  /// El tamaño en pixeles del PC para una ventana del iPad de @size puntos.
  private func px(_ size: CGSize) -> (Int, Int) {
    (Int((size.width * pxPerPoint).rounded()), Int((size.height * pxPerPoint).rounded()))
  }

  private func requestOpen(_ id: Int64, size: CGSize) {
    let (w, h) = px(size)
    session?.sendWindows(["op": "open", "id": NSNumber(value: id), "w": w, "h": h])
  }

  func resized(_ id: Int64, to size: CGSize) {
    guard ready, size.width > 40, size.height > 40 else { return }
    let (w, h) = px(size)
    session?.sendWindows(["op": "resize", "id": NSNumber(value: id), "w": w, "h": h])
  }

  func visible(_ id: Int64, _ on: Bool) {
    session?.sendWindows(["op": "show", "id": NSNumber(value: id), "visible": on])
  }

  func focus(_ id: Int64) {
    guard id != focused else { return }
    // Lo pulsado en otra ventana no sigue pulsado en esta.
    input.releaseAll()
    focused = id
    session?.sendWindows(["op": "focus", "id": NSNumber(value: id)])
  }

  // MARK: - Teclado

  func keyDown(_ u: Int, _ text: String, unmodified: String?, globe: Bool) {
    guard connected, ready, !input.isHeld(u) else { return }
    input.down(u, text: text, unmodified: unmodified, globe: globe)
  }

  func keyUp(_ u: Int) { input.up(u) }

  /// Bloq Mayus solo cuenta por la tecla fisica (iPadOS inventa pulsaciones).
  private func watchCaps(_ on: Bool) {
    let k = GCKeyboard.coalesced
    guard on else {
      k?.keyboardInput?.keyChangedHandler = nil
      return
    }
    k?.handlerQueue = .main
    k?.keyboardInput?.keyChangedHandler = { [weak self] _, _, code, down in
      guard let self, self.connected, down, code.rawValue == 0x39 else { return }
      self.input.toggleCaps()
    }
  }
}

/// Las medidas del lienzo que pide el iPad (las mismas que espera EnlacePC).
enum Ventanas {
  static let canvasW = 3840
  static let canvasH = 2160
}
