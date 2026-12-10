import QuartzCore
import UIKit

/// Lo que esta pulsado y lo que se le dice al PC. Solo en el hilo principal.
final class Input {
  var send: (([String: Any]) -> Void)?
  /// El mouse por su canal rapido, si el PC lo tiene (Session.transmitMotion).
  var motionReady: (() -> Bool)?
  var motion: (([String: Any]) -> Void)?
  var hostUsesCommand = false
  /// El host sincroniza el portapapeles.
  var clipboard = false { didSet { if !clipboard { pasteSeen = nil } } }
  var onPasteUnavailable: (() -> Void)?
  var onPasteFiles: (() -> Bool)?
  private var held: [(usage: Int, msg: [String: Any])] = []
  private var buttons = Set<Int>()
  private var lastBeatHeld = false
  private var beat: Timer?
  private var repeatTimer: Timer?
  private var repeating: Int?
  private var underMeta = Set<Int>()
  /// Teclas cuyo soltado ya se envio o no debe enviarse.
  private var swallow = Set<Int>()
  private var pasteSeen: Int?
  private var pendingAccent: String?
  /// Un acento espera la siguiente letra.
  var accentPending: Bool { pendingAccent != nil }
  /// La tecla que dejo el acento en espera, tal cual (' o " en la internacional).
  private var pendingAccentKey: String?
  /// Bloq Mayus segun la tecla fisica (GameController), no segun iPadOS.
  private(set) var caps = false
  private var dx = 0.0, dy = 0.0, wx = 0.0, wy = 0.0

  // El canal rapido no reenvia nada: cada aviso lleva todo lo recorrido (el
  // siguiente repara los que se pierdan) y cuantos botones fueron antes, para
  // que un clic que llega tarde caiga donde se hizo.
  private var run = 0.0, motionSeq = 0, buttonCount = 0
  private var travelX = 0, travelY = 0
  private var place: [String: Any]?
  private var trail: Timer?

  func begin() {
    run = (Date().timeIntervalSince1970 * 1000).rounded()
    motionSeq = 0
    buttonCount = 0
    travelX = 0
    travelY = 0
    place = nil
    caps = false
    lockSync()
    state(force: true)
    let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.state() }
    RunLoop.main.add(t, forMode: .common)
    beat = t
  }

  func end() {
    beat?.invalidate()
    beat = nil
    trail?.invalidate()
    trail = nil
    stopRepeat()
  }

  private func emit(_ o: [String: Any]) { send?(o) }

  /// El host lee su estado real y pulsa solo los bloqueos que difieren: un
  /// estado fijo no se desincroniza como un pulso de Bloq Mayus.
  private func lockSync() { emit(["type": "locksync", "numLock": true, "capsLock": caps, "scrollLock": false]) }

  /// La tecla fisica Bloq Mayus.
  func toggleCaps() {
    caps.toggle()
    lockSync()
  }

  private func has(_ u: [Int]) -> Bool { held.contains { u.contains($0.usage) } }
  func isHeld(_ u: Int) -> Bool { has([u]) }
  var mods: Mods { Mods(ctrl: has(Keys.ctrl), shift: has(Keys.shift), alt: has(Keys.alt), meta: has(Keys.meta)) }

  private func flags(_ m: Mods) -> [String: Any] { ["ctrlKey": m.ctrl, "shiftKey": m.shift, "altKey": m.alt, "metaKey": m.meta] }

  // MARK: - Teclado

  /// Diagnostico de las teclas [ y ] (y solo de esas dos, nada de lo demas
  /// que se escribe): por donde llego cada pulsacion, que caracter traia y
  /// que se mando al PC. Va al registro del PC una vez, al cerrar.
  private(set) var bracketLog: [String] = []

  func noteBracket(_ usage: Int, _ s: String) {
    guard usage == 0x2f || usage == 0x30, bracketLog.count < 60 else { return }
    let m = mods
    let held = [m.ctrl ? "ctrl" : "", m.shift ? "mayus" : "", m.alt ? "alt" : "", m.meta ? "cmd" : ""].filter { !$0.isEmpty }
    bracketLog.append((usage == 0x2f ? "[ " : "] ") + s + (held.isEmpty ? "" : " con " + held.joined(separator: "+")))
  }

  static func hex(_ s: String?) -> String {
    guard let s else { return "-" }
    return s.isEmpty ? "vacio" : s.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: ",")
  }

  /// El globo del teclado dentro de los modificadores de UIKit. Apple no lo
  /// documenta: si iPadOS no lo marca, queda Control+Option.
  static func globe(_ f: UIKeyModifierFlags) -> Bool { f.rawValue & (1 << 23) != 0 }

  /// Diagnostico del globo: que entrega iPadOS al pulsarlo. Solo teclas que
  /// la app no conoce o marcas de mas, nunca lo que se escribe.
  private(set) var globeLog: [String] = []

  func noteGlobe(_ s: String) {
    guard globeLog.count < 12, !globeLog.contains(s) else { return }
    globeLog.append(s)
  }

  /// F1 a F12 con Control+Option: al PC le llega la tecla sola (o con Mayus).
  private func functionTap(_ usage: Int) {
    let was = held.filter { Keys.ctrl.contains($0.usage) || Keys.alt.contains($0.usage) }
    mask()
    was.reversed().forEach { up($0.usage) }
    tap(usage)
    was.forEach { down($0.usage, text: "") }
  }

  /// Pulsacion fisica. false = atajo de la app, no va al PC.
  func down(_ usage: Int, text: String, unmodified: String? = nil, globe: Bool = false) {
    guard let k = Keys.table[usage], !isHeld(usage), !swallow.contains(usage) else {
      noteBracket(usage, "ignorada (ya pulsada o tragada)")
      return
    }
    let m = mods
    if let f = Keys.function(usage), let key = Keys.table[f] {
      if globe {
        pendingAccent = nil
        // Guardada con su uso fisico: se suelta al soltar el numero.
        let msg = message(key, Keys.Typed())
        held.append((usage, msg))
        press(msg, m)
        startRepeat(usage)
        return
      }
      if m.ctrl && m.alt && !m.meta {
        pendingAccent = nil
        stopRepeat()
        swallow.insert(usage)
        return functionTap(f)
      }
    }
    // unmodified solo falta cuando llega por GameController (UIKit no aviso a tiempo).
    let via = unmodified == nil ? "red" : "uikit"
    // iPadOS entrega pulsaciones de Bloq Mayus que nadie hizo: solo cuenta
    // la tecla fisica, por toggleCaps.
    if usage == 0x39 { return }
    if m.meta && !m.ctrl && !m.alt && !m.shift {
      if usage == 0x37 {  // ⌘. = Esc, como en todo iPadOS.
        swallow.insert(usage)
        return withoutMods { self.tap(0x29) }
      }
      if usage == 0x06 && clipboard && !hostUsesCommand {
        swallow.insert(usage)
        return withoutMods { self.chord([0xe0], 0x06) }
      }
      if usage == 0x19 && !hostUsesCommand {
        let sendingFiles = onPasteFiles?() == true
        if sendingFiles || clipboard {
          swallow.insert(usage)
          releaseMods()
          if !sendingFiles { paste() }
          return
        }
      }
    }
    let normalized = text.precomposedStringWithCanonicalMapping
    // Las dos Option como en el teclado del PC: la derecha es AltGr y escribe
    // en una pulsacion (Option derecha+N es ñ); la izquierda es Alt, y con
    // una letra es un atajo de Windows (Alt+D, Alt+F), no un acento del iPad.
    let rightAlt = isHeld(0xe6)
    let leftAlt = isHeld(0xe2) && !rightAlt
    var altGr: String?
    if rightAlt, m.alt, !m.ctrl, !m.meta, Keys.layoutMatchesUS(k, unmodified: unmodified) {
      altGr = Keys.altGr(usage, shift: m.shift, caps: caps)
    }
    if altGr != nil { pendingAccent = nil }
    let altShortcut = m.alt && leftAlt && !m.ctrl && !m.meta && k.code.hasPrefix("Key")
    if altGr == nil, !altShortcut, let unmodified, let accent = Keys.localAccent(normalized, unmodified: unmodified, mods: m) {
      noteBracket(usage, "\(via) car=\(Self.hex(normalized)) sin=\(Self.hex(unmodified)) -> acento en espera \(Self.hex(accent))")
      pendingAccent = accent
      pendingAccentKey = unmodified
      swallow.insert(usage)
      stopRepeat()
      return
    }
    if altGr == nil, !Keys.isModifier(usage), let accent = pendingAccent {
      pendingAccent = nil
      if !m.ctrl, !m.meta, !m.alt, let base = unmodified ?? k.us?[m.shift ? 1 : 0],
        let composed = Keys.completeAccent(
          accent, text: normalized, base: base, upper: m.shift != caps,
          spacing: ["'", "\""].contains(pendingAccentKey ?? "") ? pendingAccentKey : nil) {
        noteBracket(usage, "\(via) car=\(Self.hex(normalized)) tras acento \(Self.hex(accent)) -> texto \(Self.hex(composed))")
        swallow.insert(usage)
        stopRepeat()
        self.text(composed)
        return
      }
    }
    let t = altGr.map { Keys.Typed(char: $0, nonUs: true, altGraph: true) }
      ?? Keys.typed(k, text: normalized, mods: m, leftAlt: leftAlt, caps: caps)
    noteBracket(
      usage,
      "\(via) car=\(Self.hex(normalized)) sin=\(Self.hex(unmodified)) -> "
        + (t.char.map { "caracter \(Self.hex($0))\(t.nonUs ? " (no EE. UU.)" : "")" } ?? "posicion"))
    var next = m
    if Keys.ctrl.contains(usage) { next.ctrl = true }
    if Keys.shift.contains(usage) { next.shift = true }
    if Keys.alt.contains(usage) { next.alt = true }
    if Keys.meta.contains(usage) { next.meta = true }
    let msg = message(k, t)
    held.append((usage, msg))
    press(msg, next)
    if m.meta && !Keys.isModifier(usage) { underMeta.insert(usage) }
    if !Keys.isModifier(usage) { startRepeat(usage) }
  }

  private func message(_ k: KeyInfo, _ t: Keys.Typed) -> [String: Any] {
    [
      "keyCode": k.vk, "code": k.code, "key": t.char ?? k.code, "char": t.char as Any? ?? NSNull(), "nonUs": t.nonUs, "dead": false, "hold": false,
      "gaming": false, "altGraph": t.altGraph,
    ]
  }

  private func press(_ msg: [String: Any], _ m: Mods) {
    emit(msg.merging(flags(m)) { $1 }.merging(["type": "keydown"]) { $1 })
  }

  func up(_ usage: Int) {
    swallow.remove(usage)
    if repeating == usage { stopRepeat() }
    underMeta.remove(usage)
    guard let i = held.firstIndex(where: { $0.usage == usage }) else { return }
    let msg = held.remove(at: i).msg
    emit(msg.merging(flags(mods)) { $1 }.merging(["type": "keyup"]) { $1 })
    // Con ⌘ pulsada iPadOS puede no avisar de que se solto otra tecla.
    if Keys.meta.contains(usage) { underMeta.forEach { up($0) } }
  }

  func releaseAll() {
    pendingAccent = nil
    zoomCtrl = false
    stopRepeat()
    held.reversed().forEach { up($0.usage) }
    buttons.forEach { button($0, false) }
    swallow = []
    underMeta = []
    state(force: true)
  }

  /// Suelta los modificadores para un atajo de la app (⌘C, ⌘V, ⌘.). Win o Alt
  /// soltados sin otra tecla en medio abren el menu Inicio o la barra de menus
  /// en Windows: antes va una tecla que no escribe nada (VK 0xE8).
  private func releaseMods() {
    let mods = held.filter { Keys.isModifier($0.usage) }
    if mods.contains(where: { Keys.meta.contains($0.usage) || Keys.alt.contains($0.usage) }) { mask() }
    mods.reversed().forEach { up($0.usage) }
  }

  private func mask() {
    let m: [String: Any] = ["keyCode": Keys.maskVk, "code": "", "key": "", "char": NSNull(), "nonUs": false, "dead": false, "hold": false, "gaming": false]
    let f = flags(mods)
    emit(m.merging(f) { $1 }.merging(["type": "keydown"]) { $1 })
    emit(m.merging(f) { $1 }.merging(["type": "keyup"]) { $1 })
  }

  /// Suelta los modificadores, actua y los vuelve a poner.
  func withoutMods(_ f: () -> Void) {
    let was = held.filter { Keys.isModifier($0.usage) }
    releaseMods()
    f()
    // ⌘ no se repone: dejaria Win pulsada detras del atajo.
    was.filter { !Keys.meta.contains($0.usage) }.forEach { down($0.usage, text: "") }
  }

  func tap(_ usage: Int) {
    guard let k = Keys.table[usage] else { return }
    let m = message(k, Keys.Typed()), f = flags(mods)
    emit(m.merging(f) { $1 }.merging(["type": "keydown"]) { $1 })
    emit(m.merging(f) { $1 }.merging(["type": "keyup"]) { $1 })
  }

  func chord(_ mods: [Int], _ usage: Int) {
    mods.forEach { down($0, text: "") }
    tap(usage)
    mods.reversed().forEach { up($0) }
  }

  /// El paso de escala de EscalaPantalla en el PC.
  func scale(_ dir: Int) { withoutMods { chord([0xe0, 0xe2, 0xe1], dir > 0 ? 0x69 : 0x68) } }

  /// Ctrl puesto por el pellizco: se sostiene todo el gesto, como un
  /// trackpad de Windows, en vez de pulsarse y soltarse en cada paso.
  private var zoomCtrl = false

  func zoom(_ steps: Int) {
    if !zoomCtrl && !mods.ctrl {
      down(0xe0, text: "")
      zoomCtrl = true
    }
    emit(["type": "mousewheel", "delta": steps * 120])
  }

  func zoomEnd() {
    guard zoomCtrl else { return }
    zoomCtrl = false
    up(0xe0)
  }

  func secureAttention() { emit(["type": "secureattention"]) }

  func text(_ s: String) {
    var run = ""
    func flush() {
      if !run.isEmpty { emit(["type": "textinput", "text": run]) }
      run = ""
    }
    for c in s {
      if c == "\n" || c == "\r\n" {
        flush()
        tap(0x28)
      } else {
        run.append(c)
      }
    }
    flush()
  }

  // Nada repite una tecla inyectada: la repeticion sale de aqui.
  private func startRepeat(_ usage: Int) {
    stopRepeat()
    repeating = usage
    schedule(0.4)
  }

  private func schedule(_ delay: Double) {
    let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
      guard let self, let u = self.repeating, let h = self.held.first(where: { $0.usage == u }) else { return }
      self.press(h.msg, self.mods)
      self.schedule(0.033)
    }
    RunLoop.main.add(t, forMode: .common)
    repeatTimer = t
  }

  private func stopRepeat() {
    repeatTimer?.invalidate()
    repeatTimer = nil
    repeating = nil
  }

  // MARK: - Portapapeles

  /// changeCount no lee el contenido: iPadOS solo pregunta al leerlo.
  private var pasteboardIsNew: Bool { UIPasteboard.general.hasStrings && UIPasteboard.general.changeCount != pasteSeen }

  func pasteFilesOnHost() { withoutMods { chord([hostUsesCommand ? 0xe3 : 0xe0], 0x19) } }

  func pasteFromDevice() {
    if onPasteFiles?() == true { return }
    guard clipboard else {
      onPasteUnavailable?()
      return
    }
    withoutMods { paste(allowHostPaste: false) }
  }

  private func paste(allowHostPaste: Bool = true) {
    let t = pasteboardIsNew || !allowHostPaste ? UIPasteboard.general.string ?? "" : ""
    guard allowHostPaste || !t.isEmpty else {
      onPasteUnavailable?()
      return
    }
    if !t.isEmpty { pasteSeen = UIPasteboard.general.changeCount }
    emit(["type": "clipboardpaste", "text": String(t.prefix(100_000)), "injectCtrl": true])
  }

  func hostCopied(_ t: String) {
    guard !t.isEmpty else { return }
    UIPasteboard.general.string = t
    pasteSeen = UIPasteboard.general.changeCount
  }

  // MARK: - Mouse

  func move(dx x: Double, dy y: Double) {
    dx += x
    dy += y
    let ix = dx.rounded(.towardZero), iy = dy.rounded(.towardZero)
    guard ix != 0 || iy != 0 else { return }
    dx -= ix
    dy -= iy
    if motionReady?() == true {
      travelX += Int(ix)
      travelY += Int(iy)
      place = nil
      return moved()
    }
    emit(["type": "mousemove", "dx": Int(ix), "dy": Int(iy)])
  }

  private func motionBody() -> [String: Any] {
    motionSeq += 1
    return ["e": run, "s": motionSeq, "b": buttonCount, "tx": travelX, "ty": travelY].merging(place ?? [:]) { $1 }
  }

  /// Avisa del movimiento y lo repite dos veces al detenerse, por si el
  /// ultimo aviso se perdio.
  private func moved() {
    motion?(motionBody())
    repeatPlace(2)
  }

  private func repeatPlace(_ times: Int) {
    trail?.invalidate()
    guard times > 0 else { return }
    let t = Timer(timeInterval: 0.06, repeats: false) { [weak self] _ in
      guard let self, self.motionReady?() == true else { return }
      self.motion?(self.motionBody())
      self.repeatPlace(times - 1)
    }
    RunLoop.main.add(t, forMode: .common)
    trail = t
  }

  /// Un boton o la rueda: con el lugar del puntero en ese momento.
  private func emitAtPlace(_ o: [String: Any], button: Bool = false) {
    guard motionReady?() == true else { return emit(o) }
    if button { buttonCount += 1 }
    emit(o.merging(["motion": motionBody()]) { $1 })
  }

  func move(to p: CGPoint, in s: CGSize) {
    guard s.width > 1, s.height > 1 else { return }
    let w = Int(s.width.rounded()), h = Int(s.height.rounded())
    let x = min(max(Int(p.x.rounded()), 0), w - 1), y = min(max(Int(p.y.rounded()), 0), h - 1)
    if motionReady?() == true {
      place = ["x": x, "y": y, "w": w, "h": h]
      return moved()
    }
    emit(["type": "mousemove", "x": x, "y": y, "referenceWidth": w, "referenceHeight": h])
  }

  func button(_ b: Int, _ down: Bool) {
    guard down != buttons.contains(b) else { return }
    if down { buttons.insert(b) } else { buttons.remove(b) }
    emitAtPlace(["type": down ? "mousedown" : "mouseup", "button": b, "hold": false], button: true)
  }

  func click(_ b: Int) {
    button(b, true)
    button(b, false)
  }

  func wheel(x: Double, y: Double) {
    wx += x
    wy += y
    let ix = wx.rounded(.towardZero), iy = wy.rounded(.towardZero)
    wx -= ix
    wy -= iy
    if iy != 0 { emitAtPlace(["type": "mousewheel", "delta": Int(iy)]) }
    if ix != 0 { emitAtPlace(["type": "mousehwheel", "delta": Int(ix)]) }
  }

  // MARK: - Latido

  /// Lo que sigue pulsado: el host suelta lo que no aparezca aqui.
  private func state(force: Bool = false) {
    let has = !held.isEmpty || !buttons.isEmpty
    guard force || has || lastBeatHeld else { return }
    lastBeatHeld = has
    let f = flags(mods)
    let keys = held.map { h -> [String: Any] in
      var k = f
      for n in ["keyCode", "code", "char", "nonUs", "dead", "hold", "gaming"] { k[n] = h.msg[n] }
      k["chord"] = false
      k["altGrCtrl"] = false
      return k
    }
    emit([
      "type": "inputstate", "keys": keys, "buttons": buttons.reduce(0) { $0 | 1 << ($1 - 1) }, "buttonsHold": false,
      "t": Int(CACurrentMediaTime() * 1000),
    ])
  }
}
