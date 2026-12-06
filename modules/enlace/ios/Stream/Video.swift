import AVFoundation
import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import UIKit
import VideoToolbox

/// HEVC por hardware. Todo en la cola de quien llama; la salida llega en la de
/// VideoToolbox.
final class Decoder {
  enum Failure: Error { case format(OSStatus), session(OSStatus), noParameters }

  var onFrame: ((CVPixelBuffer) -> Void)?
  var onError: ((OSStatus) -> Void)?
  /// Cada cuadro comprimido, para la ventana flotante (PiP).
  var onSample: ((CMSampleBuffer, Bool) -> Void)?
  /// false en segundo plano: solo la ventana flotante decodifica.
  var local = true
  private(set) var chroma = 1
  private(set) var size = CGSize.zero
  private(set) var hardware = false
  private var session: VTDecompressionSession?
  private var format: CMVideoFormatDescription?
  private var sets: [Data] = []

  /// Annex B -> NAL con longitud de 4 bytes, sin los juegos de parametros.
  func decode(_ data: Data, key: Bool) throws {
    var avcc = Data(capacity: data.count + 64)
    try data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
      let nals = Hevc.nals(p)
      if key {
        let ps = nals.filter(\.isParameterSet).map { Data(p[$0.range]) }
        if !ps.isEmpty && ps != sets { try configure(ps) }
      }
      for n in nals where !n.isParameterSet && n.type != 35 && n.type != 38 {
        var len = UInt32(n.range.count).bigEndian
        withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
        avcc.append(contentsOf: p[n.range])
      }
    }
    guard let session, let format else { throw Failure.noParameters }
    guard !avcc.isEmpty else { return }

    var block: CMBlockBuffer?
    let count = avcc.count
    var st = CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
      dataLength: count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    guard st == noErr, let block else { throw Failure.format(st) }
    st = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count) }
    guard st == noErr else { throw Failure.format(st) }
    var sample: CMSampleBuffer?
    var size = count
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
    st = CMSampleBufferCreateReady(
      allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
      sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
    guard st == noErr, let sample else { throw Failure.format(st) }
    onSample?(sample, key)
    guard local else { return }
    st = VTDecompressionSessionDecodeFrame(
      session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback], infoFlagsOut: nil
    ) { [weak self] status, _, image, _, _ in
      guard let self else { return }
      if status == noErr, let image { self.onFrame?(image) } else if status != noErr { self.onError?(status) }
    }
    guard st == noErr else {
      // Al volver de segundo plano la sesion queda invalida: se rehace entera.
      if st == kVTInvalidSessionErr { reset() }
      throw Failure.session(st)
    }
  }

  private func configure(_ ps: [Data]) throws {
    reset()
    var fmt: CMFormatDescription?
    let ptrs = ps.map { d -> UnsafeMutablePointer<UInt8> in
      let p = UnsafeMutablePointer<UInt8>.allocate(capacity: d.count)
      d.copyBytes(to: p, count: d.count)
      return p
    }
    defer { ptrs.forEach { $0.deallocate() } }
    var st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
      allocator: nil, parameterSetCount: ps.count, parameterSetPointers: ptrs.map { UnsafePointer($0) }, parameterSetSizes: ps.map(\.count),
      nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
    guard st == noErr, let fmt else { throw Failure.format(st) }
    chroma = ps.first { $0.count > 1 && ($0[$0.startIndex] >> 1) & 0x3f == 33 }.flatMap { Hevc.chroma(sps: $0) } ?? 1
    let d = CMVideoFormatDescriptionGetDimensions(fmt)
    size = CGSize(width: Int(d.width), height: Int(d.height))
    let pixel = chroma == 3 ? kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    let attrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: pixel, kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
    ]
    var s: VTDecompressionSession?
    st = VTDecompressionSessionCreate(
      allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
      decompressionSessionOut: &s)
    guard st == noErr, let s else { throw Failure.session(st) }
    VTSessionSetProperty(s, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    var hw: CFTypeRef?
    VTSessionCopyProperty(s, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, allocator: nil, valueOut: &hw)
    hardware = (hw as? Bool) ?? false
    session = s
    format = fmt
    sets = ps
  }

  func flush() { if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) } }

  func reset() {
    if let session { VTDecompressionSessionInvalidate(session) }
    session = nil
    format = nil
    sets = []
  }

  deinit { if let session { VTDecompressionSessionInvalidate(session) } }
}

/// Dibuja el ultimo cuadro y solo ese: los que no llegaron a tiempo se saltan.
final class Renderer: FrameSink {
  let layer = CAMetalLayer()
  var onSize: ((CGSize) -> Void)?
  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pipeline: MTLRenderPipelineState
  private var cache: CVMetalTextureCache?
  private let draw = DispatchQueue(label: "enlace.draw", qos: .userInteractive)
  private let lock = NSLock()
  private var pending: CVPixelBuffer?
  private var scheduled = false
  private var stopped = false
  private var size = CGSize.zero
  private(set) var drawn = 0
  private(set) var skipped = 0

  init?() {
    guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(), let p = Renderer.makePipeline(d) else { return nil }
    device = d
    queue = q
    pipeline = p
    CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
    layer.device = d
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.isOpaque = true
    layer.maximumDrawableCount = 3
    layer.allowsNextDrawableTimeout = true
    layer.presentsWithTransaction = false
    // El PC captura en sRGB: sin conversion, los colores salen iguales.
    layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    layer.contentsGravity = .resize
    layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "contentsScale": NSNull()]
  }

  static func makePipeline(_ d: MTLDevice) -> MTLRenderPipelineState? {
    guard let lib = try? d.makeLibrary(source: shader, options: nil) else { return nil }
    let p = MTLRenderPipelineDescriptor()
    p.vertexFunction = lib.makeFunction(name: "v")
    p.fragmentFunction = lib.makeFunction(name: "f")
    p.colorAttachments[0].pixelFormat = .bgra8Unorm
    return try? d.makeRenderPipelineState(descriptor: p)
  }

  /// BT.709 de rango limitado. En 4:2:0 el croma esta alineado a la izquierda.
  private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; };
    vertex V v(uint i [[vertex_id]]) {
      float2 p = float2((i << 1) & 2, i & 2);
      V o; o.pos = float4(p * float2(2, -2) + float2(-1, 1), 0, 1); o.uv = p; return o;
    }
    fragment float4 f(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
      constexpr sampler s(filter::linear, address::clamp_to_edge);
      float2 off = c.get_width() < y.get_width() ? float2(0.5 / y.get_width(), 0) : float2(0);
      float l = (y.sample(s, in.uv).r * 255.0 - 16.0) / 219.0;
      float2 k = (c.sample(s, in.uv + off).rg * 255.0 - 128.0) / 224.0;
      return float4(saturate(float3(l + 1.5748 * k.y, l - 0.1873 * k.x - 0.4681 * k.y, l + 1.8556 * k.x)), 1);
    }
    """

  /// En segundo plano no se puede usar la GPU: no se dibuja nada.
  var paused: Bool {
    get { lock.lock(); defer { lock.unlock() }; return halted }
    set { lock.lock(); halted = newValue; if newValue { pending = nil }; lock.unlock() }
  }
  private var halted = false

  func submit(_ b: CVPixelBuffer) {
    lock.lock()
    if halted {
      lock.unlock()
      return
    }
    if pending != nil { skipped += 1 }
    pending = b
    let go = !scheduled && !stopped
    if go { scheduled = true }
    lock.unlock()
    if go { draw.async { [weak self] in self?.run() } }
  }

  func stop() {
    lock.lock()
    stopped = true
    pending = nil
    lock.unlock()
  }

  private func run() {
    while true {
      lock.lock()
      guard !stopped, let b = pending else {
        scheduled = false
        lock.unlock()
        return
      }
      pending = nil
      lock.unlock()
      autoreleasepool { render(b) }
    }
  }

  private func render(_ first: CVPixelBuffer) {
    // nextDrawable puede esperar: mientras, pudo llegar uno mas nuevo.
    guard layer.drawableSize.width >= 1, let drawable = layer.nextDrawable() else { return }
    lock.lock()
    let b = pending ?? first
    if pending != nil { skipped += 1 }
    pending = nil
    let halted = stopped || self.halted
    lock.unlock()
    guard !halted else { return }

    let s = CGSize(width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b))
    if s != size {
      size = s
      DispatchQueue.main.async { [weak self] in self?.onSize?(s) }
    }
    guard let cb = Renderer.encode(b, to: drawable.texture, queue: queue, pipeline: pipeline, cache: cache) else { return }
    cb.present(drawable)
    cb.commit()
    drawn += 1
  }

  static func encode(
    _ b: CVPixelBuffer, to target: MTLTexture, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState, cache: CVMetalTextureCache?
  ) -> MTLCommandBuffer? {
    guard let cache, CVPixelBufferGetPlaneCount(b) == 2 else { return nil }
    func plane(_ i: Int, _ f: MTLPixelFormat) -> CVMetalTexture? {
      var t: CVMetalTexture?
      CVMetalTextureCacheCreateTextureFromImage(
        nil, cache, b, nil, f, CVPixelBufferGetWidthOfPlane(b, i), CVPixelBufferGetHeightOfPlane(b, i), i, &t)
      return t
    }
    guard let y = plane(0, .r8Unorm), let c = plane(1, .rg8Unorm), let cb = queue.makeCommandBuffer() else { return nil }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    guard let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return nil }
    e.setRenderPipelineState(pipeline)
    e.setFragmentTexture(CVMetalTextureGetTexture(y), index: 0)
    e.setFragmentTexture(CVMetalTextureGetTexture(c), index: 1)
    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    e.endEncoding()
    // Las texturas y el cuadro viven hasta que la GPU termina.
    cb.addCompletedHandler { _ in withExtendedLifetime((y, c, b)) {} }
    return cb
  }
}

/// Decodifica y dibuja de verdad un cuadro 4:4:4: solo asi se sabe si este iPad
/// conserva el color de cada pixel o lo reduce a 4:2:0.
enum Probe444 {
  struct Result {
    let ok: Bool
    let contrast: Int
    let format: String
    let hardware: Bool
    let error: String
  }

  static func run() -> Result {
    let d = Decoder()
    guard let data = Data(base64Encoded: ProbeFrame.base64) else { return Result(ok: false, contrast: 0, format: "", hardware: false, error: "datos") }
    let done = DispatchSemaphore(value: 0)
    var image: CVPixelBuffer?
    var err = ""
    d.onFrame = { image = $0; done.signal() }
    d.onError = { err = "VideoToolbox \($0)"; done.signal() }
    do { try d.decode(data, key: true) } catch { return Result(ok: false, contrast: 0, format: "", hardware: d.hardware, error: "\(error)") }
    if done.wait(timeout: .now() + 3) == .timedOut { return Result(ok: false, contrast: 0, format: "", hardware: d.hardware, error: "sin respuesta") }
    guard let image else { return Result(ok: false, contrast: 0, format: "", hardware: d.hardware, error: err) }
    let f = CVPixelBufferGetPixelFormatType(image)
    let name = String(bytes: [24, 16, 8, 0].map { UInt8((f >> UInt32($0)) & 255) }, encoding: .ascii) ?? "\(f)"
    let c = contrast(image)
    return Result(ok: c > 150, contrast: c, format: name, hardware: d.hardware, error: c < 0 ? "dibujo" : "")
  }

  /// Rojo menos azul entre columnas vecinas: 255 en 4:4:4, cerca de 0 en 4:2:0.
  private static func contrast(_ b: CVPixelBuffer) -> Int {
    guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue(), let p = Renderer.makePipeline(dev) else { return -1 }
    var cache: CVMetalTextureCache?
    CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache)
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    td.usage = [.renderTarget, .shaderRead]
    td.storageMode = .shared
    guard w >= 200, h >= 130, let t = dev.makeTexture(descriptor: td),
      let cb = Renderer.encode(b, to: t, queue: q, pipeline: p, cache: cache)
    else { return -1 }
    cb.commit()
    cb.waitUntilCompleted()
    var row = [UInt8](repeating: 0, count: w * 4)
    t.getBytes(&row, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 128, w, 1), mipmapLevel: 0)
    var sum = 0
    for x in stride(from: 64, to: 192, by: 2) {
      sum += (Int(row[x * 4 + 2]) - Int(row[x * 4])) - (Int(row[x * 4 + 6]) - Int(row[x * 4 + 4]))
    }
    return sum / 64 / 2
  }
}
