import ExpoModulesCore
import UIKit

struct StartOptions: Record {
  @Field var url: String = ""
  @Field var hostId: String = ""
  @Field var host: String = ""
  @Field var hostOs: String = ""
  @Field var appId: Int = 0
  @Field var quitDesktopOnExit: Bool = false
  @Field var fps: Int = 0
  @Field var kbps: Int = 50000
  @Field var tcpOnly: Bool = false
  @Field var chroma444: Bool = false
  @Field var capture: Bool = true
  @Field var sensitivity: Double = 1
  @Field var naturalScroll: Bool = true
  @Field var stats: Bool = false
}

public class EnlaceModule: Module {
  private weak var current: StreamViewController?

  public func definition() -> ModuleDefinition {
    Name("Enlace")

    AsyncFunction("pair") { (url: String, pin: String, name: String, promise: Promise) in
      self.run(promise) { try await Api.of(url).pair(pin: pin, name: name) }
    }

    AsyncFunction("apps") { (url: String, transmission: String, promise: Promise) in
      self.run(promise) { try await Api.of(url).apps(transmission: transmission) }
    }

    AsyncFunction("trust") { (url: String, fingerprint: String) in
      try Api.of(url).trust(fingerprint)
    }

    /// Olvida la clave y la sesion del PC, y el PC deja de confiar en este
    /// iPad: volver a usarlo exige el PIN.
    AsyncFunction("forget") { (url: String, hostId: String, promise: Promise) in
      self.run(promise) {
        let api = try Api.of(url)
        // hostId vacio: otra entrada usa el mismo PC y sigue confiando en el iPad.
        await api.forgetDevice(revoke: !hostId.isEmpty)
        if !hostId.isEmpty { Keychain.remove("host:" + hostId) }
        api.clearCookies()
        return true
      }
    }

    AsyncFunction("probe444") { (promise: Promise) in
      DispatchQueue.global(qos: .userInitiated).async {
        let r = Probe444.run()
        promise.resolve(["ok": r.ok, "contrast": r.contrast, "format": r.format, "hardware": r.hardware, "error": r.error])
      }
    }

    /// Presenta la pantalla del PC y responde cuando se cierra.
    AsyncFunction("start") { (o: StartOptions, promise: Promise) in
      guard self.current == nil else { return promise.reject("busy", "Ya hay una transmision abierta.") }
      guard let top = self.appContext?.utilities?.currentViewController() else { return promise.reject("view", "La app no esta visible.") }
      guard let renderer = Renderer() else { return promise.reject("metal", "Este dispositivo no tiene Metal.") }
      let api: Api
      do { api = try Api.of(o.url) } catch { return promise.reject("url", error.localizedDescription) }
      let screen = top.view.window?.screen ?? UIScreen.main
      let n = screen.nativeBounds.size
      let fps = o.fps > 0 ? min(o.fps, screen.maximumFramesPerSecond) : screen.maximumFramesPerSecond
      let c = StreamConfig(
        host: o.host, hostOs: o.hostOs, hostId: o.hostId, appId: o.appId, quitDesktopOnExit: o.quitDesktopOnExit,
        width: Int(max(n.width, n.height)), height: Int(min(n.width, n.height)), fps: fps,
        kbps: o.kbps, chroma444: o.chroma444, tcpOnly: o.tcpOnly)
      let vc = StreamViewController(
        session: StreamSession(api: api, config: c, renderer: renderer), renderer: renderer,
        options: StreamOptions(capture: o.capture, sensitivity: o.sensitivity, naturalScroll: o.naturalScroll, stats: o.stats))
      vc.onClose = { [weak self] reason, message in
        self?.current = nil
        promise.resolve(["reason": reason, "message": message])
      }
      self.current = vc
      top.present(vc, animated: true)
    }.runOnQueue(.main)
  }

  private func run(_ promise: Promise, _ f: @escaping () async throws -> Any) {
    Task {
      do {
        promise.resolve(try await f())
      } catch let e as EnlaceError {
        promise.reject(e.code, e.message)
      } catch {
        promise.reject("error", error.localizedDescription)
      }
    }
  }
}
