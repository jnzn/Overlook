import AppKit
import CoreVideo
import Metal
import QuartzCore
import simd
#if canImport(WebRTC)
@preconcurrency import WebRTC
#endif

/// One decoded frame, ready to draw: an NV12 pixel buffer, the part of it that is the picture,
/// and how far it is turned.
struct DrawableVideoFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// The picture's rect in the buffer's pixels: a decoder's buffer can be larger than the
    /// picture.
    let crop: CGRect
    /// Clockwise quarter turns, 0 to 3, the picture needs to stand upright.
    let quarterTurns: Int

    /// The upright picture's size in pixels.
    var displaySize: CGSize {
        quarterTurns % 2 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    static func isNV12(_ buffer: CVPixelBuffer) -> Bool {
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return true
        default:
            return false
        }
    }
}

#if canImport(WebRTC)
extension DrawableVideoFrame {
    /// A WebRTC frame as it can be drawn: VideoToolbox's NV12 buffer as it is, with its crop; any
    /// other buffer (a software decoder's I420, and tests') copied into an NV12 buffer first.
    init?(_ frame: RTCVideoFrame) {
        let turns: Int = switch frame.rotation {
        case ._90: 1
        case ._180: 2
        case ._270: 3
        default: 0
        }
        if let buffer = frame.buffer as? RTCCVPixelBuffer, Self.isNV12(buffer.pixelBuffer) {
            let pixelBuffer = buffer.pixelBuffer
            var crop = CGRect(x: Int(buffer.cropX), y: Int(buffer.cropY), width: Int(buffer.cropWidth), height: Int(buffer.cropHeight))
            if crop.width <= 0 || crop.height <= 0 {
                crop = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
            }
            self.init(pixelBuffer: pixelBuffer, crop: crop, quarterTurns: turns)
        } else if let converted = VideoFrameConversion.makeNV12PixelBuffer(from: frame.buffer.toI420()) {
            let crop = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(converted), height: CVPixelBufferGetHeight(converted))
            self.init(pixelBuffer: converted, crop: crop, quarterTurns: turns)
        } else {
            return nil
        }
    }
}
#endif

/// How an NV12 frame's Y, Cb and Cr turn into RGB: its matrix (BT.601, BT.709 or BT.2020, as the
/// decoder tagged it) and range (video or full, from the pixel format).
struct YCbCrConversion: Equatable {
    /// Columns: what Y, Cb and Cr each add to R, G and B.
    let matrix: simd_float3x3
    let yOffset: Float
    let yScale: Float
    let chromaScale: Float

    enum Matrix: Equatable {
        case bt601, bt709, bt2020
    }

    init(matrix kind: Matrix, fullRange: Bool) {
        let (rCr, gCb, gCr, bCb): (Float, Float, Float, Float) = switch kind {
        case .bt601: (1.402, 0.344136, 0.714136, 1.772)
        case .bt709: (1.5748, 0.187324, 0.468124, 1.8556)
        case .bt2020: (1.4746, 0.164553, 0.571353, 1.8814)
        }
        matrix = simd_float3x3(columns: (
            SIMD3<Float>(1, 1, 1),
            SIMD3<Float>(0, -gCb, bCb),
            SIMD3<Float>(rCr, -gCr, 0)
        ))
        if fullRange {
            yOffset = 0
            yScale = 1
            chromaScale = 1
        } else {
            yOffset = 16.0 / 255.0
            yScale = 255.0 / 219.0
            chromaScale = 255.0 / 224.0
        }
    }

    /// The conversion `buffer` asks for. Untagged, an HD picture (720 lines or more) is taken as
    /// BT.709 and a smaller one as BT.601, as players do.
    init(for buffer: CVPixelBuffer) {
        let fullRange = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let tag = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let kind: Matrix
        if tag == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String) {
            kind = .bt709
        } else if tag == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
                    || tag == (kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String) {
            kind = .bt601
        } else if tag == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) {
            kind = .bt2020
        } else {
            kind = CVPixelBufferGetHeight(buffer) >= 720 ? .bt709 : .bt601
        }
        self.init(matrix: kind, fullRange: fullRange)
    }

    /// RGB for one sample, Y, Cb and Cr each 0 to 1 as the textures hold them. What the shader
    /// does, for tests.
    func rgb(y: Float, cb: Float, cr: Float) -> SIMD3<Float> {
        let yuv = SIMD3<Float>((y - yOffset) * yScale, (cb - 0.5) * chromaScale, (cr - 0.5) * chromaScale)
        return simd_clamp(matrix * yuv, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
    }
}

/// The video view. It draws each decoded NV12 frame on the GPU as it is, its luma and chroma
/// planes read straight from the decoder's buffer through a `CVMetalTextureCache`, into a
/// `CAMetalLayer` drawable the size of the picture; Core Animation scales the drawable to the
/// view with the layer's filters (nearest at exact scale, linear when fitted), keeping the
/// picture's shape inside the view.
///
/// It replaces `RTCMTLNSVideoView`, which converted every frame to I420 on the CPU (a new buffer
/// each time) and copied all three planes to the GPU on every draw.
///
/// It draws only when asked (`display(_:)`, from `VideoViewDrawer`), and again when it is put in
/// a window. A view in no window draws nothing.
final class VideoFrameView: NSView {
    private let renderer = VideoFrameRenderer.shared
    private var textureCache: CVMetalTextureCache?
    private var latest: DrawableVideoFrame?
    /// Frames drawn to the screen. For tests.
    private(set) var drawnFrames = 0

    static var isMetalAvailable: Bool { VideoFrameRenderer.shared != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = renderer?.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsGravity = .resizeAspect
        layer.allowsNextDrawableTimeout = true
        return layer
    }

    override var wantsUpdateLayer: Bool { true }
    override var isOpaque: Bool { true }

    /// The layer Core Animation scales the picture with: its filters decide how it looks.
    var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    /// Draws `frame` now, and keeps it to draw again when the view is put in a window.
    func display(_ frame: DrawableVideoFrame) {
        latest = frame
        draw(frame)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let latest { draw(latest) }
    }

    private func draw(_ frame: DrawableVideoFrame) {
        guard window != nil, let renderer, let layer = metalLayer else { return }
        if textureCache == nil {
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &textureCache)
        }
        guard let textureCache,
              let luma = Self.texture(from: frame.pixelBuffer, plane: 0, format: .r8Unorm, cache: textureCache),
              let chroma = Self.texture(from: frame.pixelBuffer, plane: 1, format: .rg8Unorm, cache: textureCache),
              let lumaTexture = CVMetalTextureGetTexture(luma),
              let chromaTexture = CVMetalTextureGetTexture(chroma) else { return }

        let size = frame.displaySize
        guard size.width >= 1, size.height >= 1 else { return }
        if layer.drawableSize != size {
            layer.drawableSize = size
        }
        guard let drawable = layer.nextDrawable(),
              let commandBuffer = renderer.queue.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let width = Float(CVPixelBufferGetWidth(frame.pixelBuffer))
        let height = Float(CVPixelBufferGetHeight(frame.pixelBuffer))
        let conversion = YCbCrConversion(for: frame.pixelBuffer)
        var uniforms = VideoFrameUniforms(
            textureRect: SIMD4<Float>(
                Float(frame.crop.minX) / width,
                Float(frame.crop.minY) / height,
                Float(frame.crop.maxX) / width,
                Float(frame.crop.maxY) / height
            ),
            quarterTurns: Int32(frame.quarterTurns),
            yOffset: conversion.yOffset,
            yScale: conversion.yScale,
            chromaScale: conversion.chromaScale,
            matrix: conversion.matrix
        )
        encoder.setRenderPipelineState(renderer.pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<VideoFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoFrameUniforms>.stride, index: 0)
        encoder.setFragmentTexture(lumaTexture, index: 0)
        encoder.setFragmentTexture(chromaTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        // The textures (and through them the decoder's buffer) are held until the GPU is done.
        let held = (luma, chroma, frame.pixelBuffer)
        commandBuffer.addCompletedHandler { _ in _ = held }
        commandBuffer.commit()
        drawnFrames += 1
    }

    private static func texture(from buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat, cache: CVMetalTextureCache) -> CVMetalTexture? {
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            buffer,
            nil,
            format,
            CVPixelBufferGetWidthOfPlane(buffer, plane),
            CVPixelBufferGetHeightOfPlane(buffer, plane),
            plane,
            &texture
        )
        return status == kCVReturnSuccess ? texture : nil
    }
}

/// What the shaders are given, laid out as `Uniforms` in `VideoFrameRenderer.source`.
struct VideoFrameUniforms {
    /// The crop in the buffer's 0–1 coordinates: minX, minY, maxX, maxY.
    var textureRect: SIMD4<Float>
    var quarterTurns: Int32
    var yOffset: Float
    var yScale: Float
    var chromaScale: Float
    var matrix: simd_float3x3
}

/// The Metal device, queue and pipeline every video view shares. Nil when the Mac has no Metal
/// device or the shaders don't compile.
final class VideoFrameRenderer: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    static let shared: VideoFrameRenderer? = VideoFrameRenderer()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil),
              let vertex = library.makeFunction(name: "videoFrameVertex"),
              let fragment = library.makeFunction(name: "videoFrameFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    /// A quad over the whole drawable, sampled at the drawable's own size, so each pixel is read
    /// once at its centre; the chroma plane, half the size, is filtered linearly.
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 textureRect;
        int quarterTurns;
        float yOffset;
        float yScale;
        float chromaScale;
        float3x3 matrix;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut videoFrameVertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 corner = float2(float(id & 1), float(id >> 1));
        VertexOut out;
        out.position = float4(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
        // Where in the upright picture this is (0,0 top left), then where that is in the frame
        // as it was decoded, then in the buffer.
        float2 p = corner;
        float2 s;
        switch (u.quarterTurns) {
            case 1: s = float2(p.y, 1.0 - p.x); break;
            case 2: s = float2(1.0 - p.x, 1.0 - p.y); break;
            case 3: s = float2(1.0 - p.y, p.x); break;
            default: s = p; break;
        }
        out.uv = mix(u.textureRect.xy, u.textureRect.zw, s);
        return out;
    }

    fragment float4 videoFrameFragment(VertexOut in [[stage_in]],
                                       texture2d<float> luma [[texture(0)]],
                                       texture2d<float> chroma [[texture(1)]],
                                       constant Uniforms &u [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = (luma.sample(s, in.uv).r - u.yOffset) * u.yScale;
        float2 c = (chroma.sample(s, in.uv).rg - 0.5) * u.chromaScale;
        float3 rgb = u.matrix * float3(y, c.x, c.y);
        return float4(saturate(rgb), 1.0);
    }
    """
}
