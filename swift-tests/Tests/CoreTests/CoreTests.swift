import CryptoKit
import XCTest

@testable import Core

final class CoreTests: XCTestCase {
  func testFraming() {
    XCTAssertEqual([UInt8](Wire.framed([Data("ab".utf8), Data(), Data([7])])), [0, 0, 0, 2, 97, 98, 0, 0, 0, 0, 0, 0, 0, 1, 7])
  }

  func testLaunchMessageFields() {
    let m = Wire.launchMessage(hostId: "h", nonce: Data([1, 2]), fields: ["start", "u", "1000", "0", "-1"])
    let want = Wire.framed(["MW-BIND-v1|launch", "h"].map { Data($0.utf8) } + [Data([1, 2])] + ["start", "u", "1000", "0", "-1"].map { Data($0.utf8) })
    XCTAssertEqual(m, want)
  }

  /// Igual que EnlaceDevices::message en MoonlightWeb (buildSignedMessage).
  func testDeviceMessageFields() {
    let m = Wire.deviceMessage(op: "login", hostId: "h", keyId: "k", nonce: Data([9]))
    let want = Wire.framed([Data("MW-ENLACE-DEVICE-v1|login".utf8), Data("h".utf8), Data("k".utf8), Data([9])])
    XCTAssertEqual(m, want)
    XCTAssertNotEqual(m, Wire.deviceMessage(op: "forget", hostId: "h", keyId: "k", nonce: Data([9])))
  }

  func testRawSignatureRoundTrip() throws {
    let k = P256.Signing.PrivateKey()
    XCTAssertEqual(k.publicKey.derRepresentation.count, 91)
    let sig = try k.signature(for: Data("x".utf8)).rawRepresentation
    XCTAssertEqual(sig.count, 64)
    XCTAssertTrue(k.publicKey.isValidSignature(try .init(rawRepresentation: sig), for: Data("x".utf8)))
  }

  func testFingerprint() {
    let f = (0..<32).map { String(format: "%02x", $0) }.joined(separator: ":")
    let a = "v=0\r\na=fingerprint:sha-256 \(f)\r\n"
    XCTAssertEqual(Wire.fingerprint(a), f.uppercased())
    XCTAssertEqual(Wire.fingerprint(a + a), f.uppercased())
    XCTAssertNil(Wire.fingerprint("v=0\r\n"))
    XCTAssertNil(Wire.fingerprint(a + "a=fingerprint:sha-1 00:11\r\n"))
    XCTAssertNil(Wire.fingerprint(a + "a=fingerprint:sha-256 \(f.replacingOccurrences(of: "1f", with: "ff"))\r\n"))
    XCTAssertNil(Wire.fingerprint("a=fingerprint:sha-256 00:11\r\n"))
  }

  func testTcpCandidatesInTrickleIceAndSdp() {
    let udp = "candidate:1 1 UDP 123 192.0.2.1 5000 typ host"
    let tcp = "candidate:2 1 TCP 124 192.0.2.1 5000 typ host tcptype passive"
    XCTAssertFalse(Wire.isTcpCandidate(udp))
    XCTAssertTrue(Wire.isTcpCandidate(tcp))
    XCTAssertFalse(Wire.isTcpCandidate("candidate:2"))
    for eol in ["\r\n", "\n"] {
      let offer = ["v=0", "a=\(udp)", "a=\(tcp)", "a=end-of-candidates", ""].joined(separator: eol)
      let expected = ["v=0", "a=\(tcp)", "a=end-of-candidates", ""].joined(separator: eol)
      XCTAssertEqual(Wire.tcpCandidatesOnly(offer), expected)
    }
  }

  func testOpusStereo() {
    let s = "a=rtpmap:111 opus/48000/2\r\na=fmtp:111 minptime=10;useinbandfec=1\r\n"
    XCTAssertTrue(Wire.opusStereo(s).contains("useinbandfec=1;stereo=1;sprop-stereo=1\r\n"))
    XCTAssertEqual(Wire.opusStereo(Wire.opusStereo(s)), Wire.opusStereo(s))
    XCTAssertTrue(Wire.opusStereo("a=rtpmap:96 opus/48000/2\r\n").contains("a=fmtp:96 stereo=1"))
  }

  func testPinchZoomIgnoresSmallMovementsThenSteps() {
    var zoom = PinchZoom()
    // Dentro de la zona muerta (15 %): nada.
    XCTAssertEqual(zoom.update(scale: 1.05, now: 0), 0)
    XCTAssertEqual(zoom.update(scale: 1.05, now: 0.02), 0)
    // Al salir de ella, el primer paso.
    XCTAssertEqual(zoom.update(scale: 1.05, now: 0.04), 1)
    // El siguiente pide un 35 % mas desde ahi.
    XCTAssertEqual(zoom.update(scale: 1.2, now: 0.2), 0)
    XCTAssertEqual(zoom.update(scale: 1.15, now: 0.3), 1)
    XCTAssertEqual(zoom.steps, 2)
    zoom = PinchZoom()
    XCTAssertEqual(zoom.update(scale: 1 / 1.1, now: 0), 0)
    XCTAssertEqual(zoom.update(scale: 1 / 1.1, now: 0.02), -1)
  }

  func testPinchZoomDoesNotQueueOrRushSteps() {
    var zoom = PinchZoom()
    XCTAssertEqual(zoom.update(scale: 8, now: 0), 1)
    // Lo que sobro no queda en cola.
    XCTAssertEqual(zoom.update(scale: 1, now: 0.5), 0)
    XCTAssertEqual(zoom.update(scale: .nan, now: 0.5), 0)
    XCTAssertEqual(zoom.update(scale: 0, now: 0.5), 0)
    // Un paso de vuelta, pero no antes de 100 ms del anterior.
    zoom = PinchZoom()
    XCTAssertEqual(zoom.update(scale: 1.2, now: 0), 1)
    XCTAssertEqual(zoom.update(scale: 1.5, now: 0.05), 0)
    XCTAssertEqual(zoom.update(scale: 1, now: 0.11), 1)
    // Cambiar de sentido pide un paso entero desde el ultimo.
    XCTAssertEqual(zoom.update(scale: 1 / 1.2, now: 0.3), 0)
    XCTAssertEqual(zoom.update(scale: 1 / 1.2, now: 0.4), -1)
  }

  private func chunk(_ id: UInt32, _ i: UInt16, _ n: UInt16, _ body: [UInt8], flags: UInt8 = 0) -> Data {
    var d = Data()
    func be<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
    be(id); be(i); be(n); d.append(flags); be(UInt32(body.count)); be(UInt32(99))
    d.append(contentsOf: body)
    return d
  }

  func testAssembler() {
    let a = FrameAssembler()
    XCTAssertNil(a.push(chunk(1, 0, 2, [1, 2], flags: 1)))
    let f = a.push(chunk(1, 1, 2, [3]))
    XCTAssertEqual(f?.data, Data([1, 2, 3]))
    XCTAssertEqual(f?.key, true)
    XCTAssertEqual(f?.hostMs, 99)
    // Se salto un fragmento: ese cuadro se descarta y el siguiente sale bien.
    XCTAssertNil(a.push(chunk(2, 0, 3, [1])))
    XCTAssertNil(a.push(chunk(2, 2, 3, [1])))
    XCTAssertEqual(a.push(chunk(3, 0, 1, [9]))?.data, Data([9]))
    XCTAssertEqual(a.dropped, 1)
    // Bloque previo.
    XCTAssertEqual(a.push(chunk(4, 0, 1, [0, 4, 7, 7, 5], flags: 2))?.data, Data([5]))
    // Basura.
    XCTAssertNil(a.push(Data([1])))
    var lie = chunk(5, 0, 1, [1]); lie[12] = 200
    XCTAssertNil(a.push(lie))
  }

  func testAssemblerOnSlice() {
    let whole = Data([9, 9, 9]) + chunk(1, 0, 1, [4])
    XCTAssertEqual(FrameAssembler().push(whole.dropFirst(3))?.data, Data([4]))
  }

  func testGate() {
    var g = FrameGate()
    XCTAssertFalse(g.accept(id: 1, key: false))
    XCTAssertTrue(g.shouldAsk(nowMs: 1000))
    XCTAssertFalse(g.shouldAsk(nowMs: 1100))
    XCTAssertTrue(g.accept(id: 2, key: true))
    XCTAssertTrue(g.accept(id: 3, key: false))
    XCTAssertFalse(g.accept(id: 5, key: false))
    XCTAssertEqual(g.lost, 1)
    XCTAssertFalse(g.accept(id: 6, key: false))
    XCTAssertTrue(g.accept(id: 7, key: true))
    XCTAssertFalse(g.needKey)
    var w = FrameGate()
    XCTAssertTrue(w.accept(id: .max, key: true))
    XCTAssertTrue(w.accept(id: 0, key: false))
  }

  func testLinkMeter() {
    var m = LinkMeter()
    m.arrival(hostMs: 100, nowMs: 1100)
    XCTAssertEqual(m.close(nowMs: 1500).rise, 0)
    m.arrival(hostMs: 200, nowMs: 1240)
    let r = m.close(nowMs: 2000)
    XCTAssertEqual(r.rise, 40)
    XCTAssertEqual(r.fps, 2)
  }

  func testNalsAndChroma() throws {
    let d444 = try XCTUnwrap(Data(base64Encoded: Fixtures.f444))
    let d420 = try XCTUnwrap(Data(base64Encoded: Fixtures.f420))
    for (d, want) in [(d444, 3), (d420, 1)] {
      let n = Hevc.nals(d)
      XCTAssertEqual(Array(n.map(\.type).filter { (32...34).contains($0) }), [32, 33, 34])
      let sps = try XCTUnwrap(n.first { $0.type == 33 })
      XCTAssertEqual(Hevc.chroma(sps: d.subdata(in: sps.range)), want)
    }
    XCTAssertNil(Hevc.chroma(sps: Data([1, 2, 3])))
    XCTAssertEqual(Hevc.nals(Data([0, 0, 1])).count, 0)
  }

  func testPhysicalKeyboardAccents() {
    let none = Mods()
    XCTAssertEqual(Keys.localAccent("´", unmodified: "´", mods: none), "´")
    XCTAssertEqual(Keys.localAccent("", unmodified: "'", mods: none), "´")
    XCTAssertNil(Keys.localAccent("'", unmodified: "'", mods: none))
    XCTAssertNil(Keys.localAccent("´", unmodified: " ", mods: none))
    XCTAssertNil(Keys.localAccent("´", unmodified: "´", mods: Mods(ctrl: true)))
    XCTAssertEqual(Keys.completeAccent("´", text: "á", base: "a", upper: false), "á")
    XCTAssertEqual(Keys.completeAccent("´", text: "a", base: "a", upper: true), "Á")
    XCTAssertEqual(Keys.completeAccent("´", text: " ", base: " ", upper: false), "´")
    XCTAssertEqual(Keys.completeAccent("´", text: "z", base: "z", upper: false), "ź")
    XCTAssertEqual(Keys.completeAccent("´", text: "1", base: "1", upper: false), "´1")
    // AltGr de la internacional de Windows, en una pulsacion.
    XCTAssertEqual(Keys.altGr(0x11, shift: false, caps: false), "ñ")
    XCTAssertEqual(Keys.altGr(0x11, shift: true, caps: false), "Ñ")
    XCTAssertEqual(Keys.altGr(0x11, shift: false, caps: true), "Ñ")
    XCTAssertEqual(Keys.altGr(0x16, shift: false, caps: true), "ß")
    XCTAssertEqual(Keys.altGr(0x38, shift: false, caps: false), "¿")
    XCTAssertNil(Keys.altGr(0x0a, shift: false, caps: false))
    XCTAssertNil(Keys.altGr(0x10, shift: true, caps: false))
    let n = Keys.table[0x11]!
    XCTAssertTrue(Keys.layoutMatchesUS(n, unmodified: "n"))
    XCTAssertTrue(Keys.layoutMatchesUS(n, unmodified: nil))
    XCTAssertFalse(Keys.layoutMatchesUS(Keys.table[0x2f]!, unmodified: "`"))
    // Internacional: el apostrofo solo, o ante un signo, es apostrofo.
    XCTAssertEqual(Keys.completeAccent("´", text: "[", base: "[", upper: false, spacing: "'"), "'[")
    XCTAssertEqual(Keys.completeAccent("´", text: " ", base: " ", upper: false, spacing: "'"), "'")
    XCTAssertEqual(Keys.completeAccent("¨", text: "u", base: "u", upper: false, spacing: "\""), "ü")
    XCTAssertEqual(Keys.completeAccent("´", text: "c", base: "c", upper: true, spacing: "'"), "Ç")
    XCTAssertEqual(Keys.completeAccent("´", text: "z", base: "z", upper: false, spacing: "'"), "'z")
  }

  func testSaverWatch() {
    var w = SaverWatch()
    var now = 0.0
    func run(_ bad: Bool, _ seconds: Double) {
      for _ in 0..<Int(seconds * 2) {
        now += 500
        w.tick(bad: bad, nowMs: now)
      }
    }
    run(false, 30)
    run(true, 2)
    run(false, 12)
    XCTAssertFalse(w.on)  // un tropiezo corto no cuenta
    run(true, 5)
    XCTAssertTrue(w.on)
    run(false, 40)
    XCTAssertTrue(w.on)
    run(false, 40)
    XCTAssertFalse(w.on)
    // Vuelve a fallar enseguida: la siguiente calma tiene que durar el doble.
    run(true, 5)
    XCTAssertTrue(w.on)
    run(false, 100)
    XCTAssertTrue(w.on)
    run(false, 40)
    XCTAssertFalse(w.on)
  }

  func testKeys() throws {
    let a = try XCTUnwrap(Keys.table[0x04]), two = try XCTUnwrap(Keys.table[0x1f]), semi = try XCTUnwrap(Keys.table[0x33])
    let quote = try XCTUnwrap(Keys.table[0x34]), space = try XCTUnwrap(Keys.table[0x2c]), up = try XCTUnwrap(Keys.table[0x52])
    let none = Mods()
    typealias T = Keys.Typed
    XCTAssertEqual(Keys.typed(a, text: "a", mods: none, leftAlt: false), T(char: "a"))
    // La mayuscula sale de Mayus y de la tecla fisica Bloq Mayus, no de iPadOS.
    XCTAssertEqual(Keys.typed(a, text: "A", mods: none, leftAlt: false), T(char: "a"))
    XCTAssertEqual(Keys.typed(a, text: "a", mods: none, leftAlt: false, caps: true), T(char: "A"))
    XCTAssertEqual(Keys.typed(a, text: "A", mods: Mods(shift: true), leftAlt: false, caps: true), T(char: "a"))
    XCTAssertEqual(Keys.typed(a, text: "a", mods: Mods(shift: true), leftAlt: false), T(char: "A"))
    XCTAssertEqual(Keys.typed(semi, text: "ñ", mods: none, leftAlt: false, caps: true), T(char: "Ñ", nonUs: true))
    XCTAssertEqual(Keys.typed(a, text: "A", mods: Mods(ctrl: true), leftAlt: false, caps: true), T(char: "a"))  // Ctrl+A, no Ctrl+Mayus+A
    XCTAssertEqual(Keys.typed(two, text: "2", mods: none, leftAlt: false, caps: true), T(char: "2"))
    XCTAssertEqual(Keys.cased("ß", upper: true), "ß")
    XCTAssertEqual(Keys.typed(semi, text: "ñ", mods: none, leftAlt: false), T(char: "ñ", nonUs: true))
    XCTAssertEqual(Keys.typed(two, text: "\"", mods: Mods(shift: true), leftAlt: false), T(char: "\"", nonUs: true))
    XCTAssertEqual(Keys.typed(a, text: "å", mods: Mods(alt: true), leftAlt: true), T())  // Alt+A
    XCTAssertEqual(Keys.typed(two, text: "@", mods: Mods(alt: true), leftAlt: true), T(char: "@", nonUs: true, altGraph: true))
    XCTAssertEqual(Keys.typed(space, text: "\u{a0}", mods: Mods(alt: true), leftAlt: true), T())  // Alt+Espacio
    XCTAssertEqual(Keys.typed(quote, text: "´", mods: none, leftAlt: false), T())
    XCTAssertEqual(Keys.typed(a, text: "a", mods: Mods(ctrl: true), leftAlt: false), T(char: "a"))
    XCTAssertEqual(Keys.typed(two, text: "2", mods: Mods(ctrl: true), leftAlt: false), T())
    XCTAssertEqual(Keys.typed(up, text: "\u{f700}", mods: none, leftAlt: false), T())
    XCTAssertEqual(Keys.table[0x64]?.vk, 0xe2)
    XCTAssertEqual(Keys.table[0x59]?.code, "Numpad1")
    XCTAssertEqual(Keys.table[0x62]?.vk, 0x60)
    XCTAssertEqual(Keys.table[0x45]?.code, "F12")
    XCTAssertEqual(Keys.table[0x68]?.vk, 0x7c)
    // La fila de numeros como F1…F12; las demas teclas no.
    let row = Array(0x1e...0x27) + [0x2d, 0x2e]
    XCTAssertEqual(row.map { Keys.function($0).flatMap { Keys.table[$0]?.code } }, (1...12).map { "F\($0)" })
    XCTAssertNil(Keys.function(0x04))
    XCTAssertNil(Keys.function(0x2f))
    XCTAssertNil(Keys.function(0x59))
  }
}
