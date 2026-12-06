import CoreVideo
import Metal
import QuartzCore
import UIKit

/// Un trozo del lienzo en una capa: de src (pixeles del lienzo) a dst (puntos de la capa).
struct CanvasRegion: Equatable {
  var src: CGRect
  var dst: CGRect
}

/// La capa de una ventana del PC: muestra su recorte del lienzo, y encima sus
/// menus y dialogos.
final class CanvasTarget {
  let layer = CAMetalLayer()
  /// Solo en el hilo de dibujo, bajo el candado del lienzo.
  fileprivate var regions: [CanvasRegion] = []
  fileprivate var canvas = CGSize.zero
  fileprivate var size = CGSize.zero
  fileprivate var visible = true

  init(device: MTLDevice) {
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    // Transparente: la del lienzo va encima del video propio de la ventana y
    // solo pinta sus menus; el fondo oscuro es el de la vista.
    layer.isOpaque = false
    layer.maximumDrawableCount = 3
    layer.allowsNextDrawableTimeout = true
    layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsScale": NSNull()]
  }
}

/// Un video para una o varias capas: el del lienzo (la pantalla virtual del
/// PC) se dibuja recortado en la capa de cada ventana visible; el propio de
/// una ventana, en la suya.
final class CanvasRenderer: FrameSink {
  let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState
  private var cache: CVMetalTextureCache?
  private let draw = DispatchQueue(label: "enlace.canvas", qos: .userInteractive)
  private let lock = NSLock()
  private var pending: CVPixelBuffer?
  private var last: CVPixelBuffer?
  private var scheduled = false
  private var stopped = false
  private var halted = false
  private var targets: [CanvasTarget] = []
  /// Algo cambio en una capa sin cuadro nuevo: se redibuja el ultimo.
  private var redrawAll = false
  /// El primer cuadro tras empezar, para quitar el "cargando".
  var onFirstFrame: (() -> Void)?
  private var sawFrame = false

  init?() {
    guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(), let p = Self.makePipeline(d) else { return nil }
    device = d
    queue = q
    pipeline = p
    CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
  }

  private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; };
    struct Q { float4 dst; float4 src; };
    vertex V v(uint i [[vertex_id]], constant Q& q [[buffer(0)]]) {
      float2 t = float2(i & 1, i >> 1);
      V o; o.pos = float4(mix(q.dst.xy, q.dst.zw, t), 0, 1); o.uv = mix(q.src.xy, q.src.zw, t); return o;
    }
    fragment float4 f(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
      constexpr sampler s(filter::linear, address::clamp_to_edge);
      float2 off = c.get_width() < y.get_width() ? float2(0.5 / y.get_width(), 0) : float2(0);
      float l = (y.sample(s, in.uv).r * 255.0 - 16.0) / 219.0;
      float2 k = (c.sample(s, in.uv + off).rg * 255.0 - 128.0) / 224.0;
      return float4(saturate(float3(l + 1.5748 * k.y, l - 0.1873 * k.x - 0.4681 * k.y, l + 1.8556 * k.x)), 1);
    }
    """

  private static func makePipeline(_ d: MTLDevice) -> MTLRenderPipelineState? {
    guard let lib = try? d.makeLibrary(source: shader, options: nil) else { return nil }
    let p = MTLRenderPipelineDescriptor()
    p.vertexFunction = lib.makeFunction(name: "v")
    p.fragmentFunction = lib.makeFunction(name: "f")
    p.colorAttachments[0].pixelFormat = .bgra8Unorm
    return try? d.makeRenderPipelineState(descriptor: p)
  }

  // MARK: - Capas

  func makeTarget() -> CanvasTarget {
    let t = CanvasTarget(device: device)
    lock.lock()
    targets.append(t)
    lock.unlock()
    return t
  }

  func remove(_ t: CanvasTarget) {
    lock.lock()
    targets.removeAll { $0 === t }
    lock.unlock()
  }

  /// Desde el hilo principal: que mostrar en la capa y su tamaño en puntos.
  func update(_ t: CanvasTarget, regions: [CanvasRegion], canvas: CGSize, size: CGSize, visible: Bool) {
    lock.lock()
    let changed = t.regions != regions || t.canvas != canvas || t.size != size || t.visible != visible
    t.regions = regions
    t.canvas = canvas
    t.size = size
    t.visible = visible
    lock.unlock()
    if changed { redraw() }
  }

  /// Dibuja otra vez el ultimo cuadro (cambio el tamaño o la posicion).
  func redraw() {
    lock.lock()
    redrawAll = true
    let go = !scheduled && !stopped && !halted && last != nil
    if go { scheduled = true }
    lock.unlock()
    if go { draw.async { [weak self] in self?.run() } }
  }

  // MARK: - FrameSink

  var paused: Bool {
    get { lock.lock(); defer { lock.unlock() }; return halted }
    set { lock.lock(); halted = newValue; if newValue { pending = nil }; lock.unlock() }
  }

  /// Otra sesion con el mismo lienzo.
  func start() {
    lock.lock()
    stopped = false
    sawFrame = false
    pending = nil
    last = nil
    lock.unlock()
  }

  func stop() {
    lock.lock()
    stopped = true
    pending = nil
    lock.unlock()
  }

  func submit(_ b: CVPixelBuffer) {
    lock.lock()
    if halted || stopped {
      lock.unlock()
      return
    }
    pending = b
    let first = !sawFrame
    sawFrame = true
    let go = !scheduled
    if go { scheduled = true }
    lock.unlock()
    if first { DispatchQueue.main.async { [weak self] in self?.onFirstFrame?() } }
    if go { draw.async { [weak self] in self?.run() } }
  }

  private func run() {
    while true {
      lock.lock()
      guard !stopped, !halted, let b = pending ?? (redrawAll ? last : nil) else {
        scheduled = false
        lock.unlock()
        return
      }
      pending = nil
      redrawAll = false
      last = b
      let jobs = targets.filter { $0.visible && !$0.regions.isEmpty && $0.size.width >= 1 }.map { ($0, $0.regions, $0.canvas, $0.size) }
      lock.unlock()
      for (t, regions, canvas, size) in jobs { autoreleasepool { render(b, t, regions, canvas, size) } }
    }
  }

  private func render(_ b: CVPixelBuffer, _ t: CanvasTarget, _ regions: [CanvasRegion], _ canvas: CGSize, _ size: CGSize) {
    guard let cache, CVPixelBufferGetPlaneCount(b) == 2, t.layer.drawableSize.width >= 1 else { return }
    let full = canvas.width > 0 ? canvas : CGSize(width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b))
    guard let drawable = t.layer.nextDrawable() else { return }
    func plane(_ i: Int, _ f: MTLPixelFormat) -> CVMetalTexture? {
      var tex: CVMetalTexture?
      CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, f, CVPixelBufferGetWidthOfPlane(b, i), CVPixelBufferGetHeightOfPlane(b, i), i, &tex)
      return tex
    }
    guard let y = plane(0, .r8Unorm), let c = plane(1, .rg8Unorm), let cb = queue.makeCommandBuffer() else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    guard let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
    e.setRenderPipelineState(pipeline)
    e.setFragmentTexture(CVMetalTextureGetTexture(y), index: 0)
    e.setFragmentTexture(CVMetalTextureGetTexture(c), index: 1)
    for r in regions {
      var q: [Float] = [
        Float(r.dst.minX / size.width * 2 - 1), Float(1 - r.dst.minY / size.height * 2),
        Float(r.dst.maxX / size.width * 2 - 1), Float(1 - r.dst.maxY / size.height * 2),
        Float(r.src.minX / full.width), Float(r.src.minY / full.height),
        Float(r.src.maxX / full.width), Float(r.src.maxY / full.height),
      ]
      e.setVertexBytes(&q, length: q.count * MemoryLayout<Float>.stride, index: 0)
      e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    e.endEncoding()
    cb.addCompletedHandler { _ in withExtendedLifetime((y, c, b)) {} }
    cb.present(drawable)
    cb.commit()
  }
}
