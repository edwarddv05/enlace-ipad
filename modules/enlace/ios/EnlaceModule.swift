import ExpoModulesCore
import UIKit

struct SaverRecord: Record {
  @Field var mode: String = "auto"
  @Field var kbps: Int = 8000
  @Field var fps: Int = 30
  @Field var qp: Int = 24
  @Field var audioKbps: Int = 96

  var options: SaverOptions { SaverOptions(mode: mode, kbps: max(1000, kbps), fps: max(15, fps), qp: qp, audioKbps: audioKbps) }
}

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
  @Field var saver: SaverRecord = SaverRecord()
}

struct WindowsStartOptions: Record {
  @Field var url: String = ""
  @Field var hostId: String = ""
  @Field var host: String = ""
  @Field var hostOs: String = ""
  @Field var appId: Int = 0
  @Field var fps: Int = 0
  @Field var kbps: Int = 50000
  @Field var tcpOnly: Bool = false
  @Field var chroma444: Bool = false
  @Field var scale: Int = 200
  @Field var saver: SaverRecord = SaverRecord()
  @Field var sensitivity: Double = 1
  @Field var naturalScroll: Bool = true
}

public class EnlaceModule: Module {
  private weak var current: StreamViewController?

  public func definition() -> ModuleDefinition {
    Name("Enlace")

    Events("onWindowsState", "onWindowsList", "onWindowsThumb", "onWindowsApps", "onWindowsGone")

    OnCreate {
      // La escena de cada ventana del PC se crea por nombre desde Info.plist.
      _ = PcWindowSceneDelegate.self
      DispatchQueue.main.async {
        WindowsHub.shared.emit = { [weak self] name, body in self?.sendEvent(name, body) }
      }
    }

    // MARK: Modo ventanas

    AsyncFunction("windowsConnect") { (o: WindowsStartOptions) in
      guard self.current == nil else { throw EnlaceError(code: "busy", message: "Cierra primero el escritorio.") }
      try WindowsHub.shared.connect(WindowsOptions(
        url: o.url, hostId: o.hostId, host: o.host, hostOs: o.hostOs, appId: o.appId, fps: o.fps, kbps: o.kbps,
        tcpOnly: o.tcpOnly, chroma444: o.chroma444, scale: max(100, min(o.scale, 300)), naturalScroll: o.naturalScroll,
        sensitivity: o.sensitivity, saver: o.saver.options))
    }.runOnQueue(.main)

    AsyncFunction("windowsDisconnect") { WindowsHub.shared.disconnect() }.runOnQueue(.main)

    AsyncFunction("windowsState") { () -> [String: Any] in
      let h = WindowsHub.shared
      return ["state": h.state, "message": h.message, "host": h.options?.host ?? "", "url": h.options?.url ?? ""]
    }.runOnQueue(.main)

    AsyncFunction("windowsSaver") { (on: Bool) in WindowsHub.shared.setSaver(on) }.runOnQueue(.main)

    AsyncFunction("windowsList") { (thumbs: Bool) in WindowsHub.shared.list(thumbs: thumbs) }.runOnQueue(.main)

    AsyncFunction("windowsApps") { WindowsHub.shared.apps() }.runOnQueue(.main)

    AsyncFunction("windowsLaunch") { (path: String) in WindowsHub.shared.launch(path) }.runOnQueue(.main)

    AsyncFunction("windowsQuit") { (id: Double) in WindowsHub.shared.quitOnPc(Int64(id)) }.runOnQueue(.main)

    /// Abre una ventana del PC en su propia ventana del iPad.
    AsyncFunction("windowsOpen") { (info: [String: Any]) in
      var w = info
      if let n = info["id"] as? NSNumber { w["id"] = NSNumber(value: n.int64Value) }
      let scene = self.appContext?.utilities?.currentViewController()?.view.window?.windowScene
      WindowsHub.shared.present(w, from: scene)
    }.runOnQueue(.main)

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
      // El PC transmite una sola cosa a la vez: el escritorio cierra el modo ventanas.
      WindowsHub.shared.disconnect()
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
        kbps: o.kbps, chroma444: o.chroma444, tcpOnly: o.tcpOnly, saver: o.saver.options)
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
