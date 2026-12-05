import Foundation

/// Una tecla fisica como la nombra el host.
struct KeyInfo {
  let code: String
  let vk: Int
  /// Lo que imprime la distribucion de EE. UU.: [sin Mayus, con Mayus].
  var us: [String]?
}

struct Mods: Equatable {
  var ctrl = false
  var shift = false
  var alt = false
  var meta = false
}

enum Keys {
  /// Uso HID -> tecla.
  static let table: [Int: KeyInfo] = {
    var t: [Int: KeyInfo] = [:]
    func add(_ u: Int, _ c: String, _ vk: Int, _ us: [String]? = nil) { t[u] = KeyInfo(code: c, vk: vk, us: us) }
    for i in 0..<26 {
      let up = String(UnicodeScalar(UInt8(65 + i)))
      add(0x04 + i, "Key" + up, 0x41 + i, [up.lowercased(), up])
    }
    let shifted = ["!", "@", "#", "$", "%", "^", "&", "*", "(", ")"]
    for i in 0..<10 {
      let d = (i + 1) % 10
      add(0x1e + i, "Digit\(d)", 0x30 + d, ["\(d)", shifted[i]])
    }
    add(0x28, "Enter", 0x0d)
    add(0x29, "Escape", 0x1b)
    add(0x2a, "Backspace", 0x08)
    add(0x2b, "Tab", 0x09)
    add(0x2c, "Space", 0x20, [" ", " "])
    add(0x2d, "Minus", 0xbd, ["-", "_"])
    add(0x2e, "Equal", 0xbb, ["=", "+"])
    add(0x2f, "BracketLeft", 0xdb, ["[", "{"])
    add(0x30, "BracketRight", 0xdd, ["]", "}"])
    add(0x31, "Backslash", 0xdc, ["\\", "|"])
    add(0x32, "Backslash", 0xdc, ["\\", "|"])
    add(0x33, "Semicolon", 0xba, [";", ":"])
    add(0x34, "Quote", 0xde, ["'", "\""])
    add(0x35, "Backquote", 0xc0, ["`", "~"])
    add(0x36, "Comma", 0xbc, [",", "<"])
    add(0x37, "Period", 0xbe, [".", ">"])
    add(0x38, "Slash", 0xbf, ["/", "?"])
    add(0x39, "CapsLock", 0x14)
    for i in 0..<12 { add(0x3a + i, "F\(i + 1)", 0x70 + i) }
    for i in 0..<12 { add(0x68 + i, "F\(i + 13)", 0x7c + i) }
    add(0x46, "PrintScreen", 0x2c)
    add(0x47, "ScrollLock", 0x91)
    add(0x48, "Pause", 0x13)
    add(0x49, "Insert", 0x2d)
    add(0x4a, "Home", 0x24)
    add(0x4b, "PageUp", 0x21)
    add(0x4c, "Delete", 0x2e)
    add(0x4d, "End", 0x23)
    add(0x4e, "PageDown", 0x22)
    add(0x4f, "ArrowRight", 0x27)
    add(0x50, "ArrowLeft", 0x25)
    add(0x51, "ArrowDown", 0x28)
    add(0x52, "ArrowUp", 0x26)
    add(0x53, "NumLock", 0x90)
    add(0x54, "NumpadDivide", 0x6f)
    add(0x55, "NumpadMultiply", 0x6a)
    add(0x56, "NumpadSubtract", 0x6d)
    add(0x57, "NumpadAdd", 0x6b)
    add(0x58, "NumpadEnter", 0x0d)
    for i in 1...9 { add(0x58 + i, "Numpad\(i)", 0x60 + i) }
    add(0x62, "Numpad0", 0x60)
    add(0x63, "NumpadDecimal", 0x6e)
    add(0x64, "IntlBackslash", 0xe2)
    add(0x65, "ContextMenu", 0x5d)
    add(0xe0, "ControlLeft", 0x11)
    add(0xe1, "ShiftLeft", 0x10)
    add(0xe2, "AltLeft", 0x12)
    add(0xe3, "MetaLeft", 0x5b)
    add(0xe4, "ControlRight", 0x11)
    add(0xe5, "ShiftRight", 0x10)
    add(0xe6, "AltRight", 0xa5)
    add(0xe7, "MetaRight", 0x5c)
    return t
  }()

  static let ctrl = [0xe0, 0xe4], shift = [0xe1, 0xe5], alt = [0xe2, 0xe6], meta = [0xe3, 0xe7]
  /// Tecla virtual que ninguna distribucion usa: separa la pulsacion y el
  /// soltado de Win o Alt para que Windows no los tome por un toque.
  static let maskVk = 0xe8
  static func isModifier(_ u: Int) -> Bool { (0xe0...0xe7).contains(u) }

  struct Typed: Equatable {
    var char: String?
    var nonUs = false
    var altGraph = false
  }

  /// Acentos que esperan otra letra: van por posicion y los compone el PC.
  static let accents: Set<String> = ["\u{b4}", "`", "\u{a8}", "^", "~", "\u{2c6}", "\u{2dc}"]

  static func localAccent(_ raw: String, unmodified: String, mods: Mods) -> String? {
    guard !mods.ctrl, !mods.meta else { return nil }
    if ["´", "¨", "ˆ", "˜"].contains(raw), unmodified != " " { return raw }
    guard raw.isEmpty else { return nil }
    switch unmodified {
    case "'": return "´"
    case "\"": return "¨"
    default: return accents.contains(unmodified) ? unmodified : nil
    }
  }

  /// `spacing`: lo que la tecla del acento escribe sola, si no es el acento.
  /// En la distribucion internacional el apostrofo y las comillas esperan una
  /// vocal, pero solos o ante algo que no se acentua escriben ' y ", no ´ y ¨:
  /// ' y luego [ es '[ en Windows, y aqui salia ´[.
  static func completeAccent(_ accent: String, text: String, base: String, upper: Bool, spacing: String? = nil) -> String? {
    let raw = text.precomposedStringWithCanonicalMapping
    let alone = spacing ?? accent
    guard base.count == 1, base.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0xf700 }) else { return nil }
    if !raw.isEmpty && raw.lowercased() != base.lowercased() { return cased(raw, upper: upper) }
    if base == " " { return alone }
    let marks = ["´": "\u{301}", "`": "\u{300}", "¨": "\u{308}", "^": "\u{302}", "ˆ": "\u{302}", "~": "\u{303}", "˜": "\u{303}"]
    guard let mark = marks[accent] else { return alone + raw }
    let unaccented = cased(raw.isEmpty ? base : raw, upper: upper)
    if spacing != nil {
      // La internacional de Windows solo acentua vocales (y la y), y ' con c
      // es ç; con cualquier otra letra escribe el signo y la letra.
      let lower = unaccented.lowercased()
      if spacing == "'" && lower == "c" { return upper ? "Ç" : "ç" }
      guard "aeiouy".contains(lower), lower.count == 1 else { return alone + unaccented }
    }
    let composed = (unaccented + mark).precomposedStringWithCanonicalMapping
    return composed.unicodeScalars.count == 1 ? composed : alone + unaccented
  }

  /// Que caracter acompana a una tecla, o ninguno si cuenta su posicion.
  /// leftAlt: solo esta pulsada la Option izquierda.
  /// caps: Bloq Mayus segun la tecla fisica, no segun iPadOS.
  static func typed(_ k: KeyInfo, text raw: String, mods m: Mods, leftAlt: Bool, caps: Bool = false) -> Typed {
    let letter = k.code.hasPrefix("Key")
    let typingAlt = m.alt && !m.ctrl && !m.meta
    // Option izquierda + letra es Alt; con signos, o la derecha, escribe (@, #).
    if typingAlt && leftAlt && letter { return Typed() }
    guard raw.count == 1, let c = raw.unicodeScalars.first, c.value >= 0x20, c.value != 0x7f,
      !(0xf700...0xf8ff).contains(c.value)
    else { return Typed() }
    if typingAlt {
      // Espacio, Enter y las teclas sin signo propio conservan el Alt (Alt+Espacio).
      guard k.us != nil, raw != " ", raw != "\u{a0}" else { return Typed() }
      return accents.contains(raw) ? Typed() : Typed(char: raw, nonUs: true, altGraph: true)
    }
    // La mayuscula la deciden Mayus y la tecla fisica Bloq Mayus, no el
    // estado de iPadOS, que cambia sin que nadie pulse nada. En un atajo
    // (Ctrl, Cmd) Bloq Mayus no cuenta: Ctrl+A no es Ctrl+Mayus+A.
    let text = cased(raw, upper: m.shift != (caps && !m.ctrl && !m.meta))
    let us = k.us?[m.shift ? 1 : 0]
    if accents.contains(text) && us != text { return Typed() }
    if m.ctrl || m.meta || m.alt {
      guard letter, c.isASCII, c.properties.isAlphabetic else { return Typed() }
    }
    // Bloq Mayus no es otra distribucion: las letras se comparan sin mayusculas.
    let same = letter ? text.lowercased() == k.us?[0] : text == us
    return Typed(char: text, nonUs: !same, altGraph: false)
  }

  /// Una letra con mayuscula y minuscula de un solo caracter; lo demas, igual.
  static func cased(_ s: String, upper: Bool) -> String {
    let u = s.uppercased(), l = s.lowercased()
    guard u != l, u.count == 1, l.count == 1 else { return s }
    return upper ? u : l
  }
}
