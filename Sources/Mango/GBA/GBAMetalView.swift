import SwiftUI
import AppKit
import MetalKit

/// 把 GBA 核心的 240×160 RGBA 帧缓冲画到 MTKView。
/// 每帧（Metal 渲染循环）推进核心一帧并上传纹理——对演示核心够用；
/// 接真实 mGBA 后若要精确音视频同步，可改由独立线程定速 step、本视图只负责呈现。
struct GBAMetalView: NSViewRepresentable {
    let core: GBACore
    @SwiftUI.Binding var running: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        if let dev = context.coordinator.device { view.device = dev }
        view.delegate = context.coordinator
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
        view.isPaused = false
        context.coordinator.attach(core: core, view: view)
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.running = running
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let device: MTLDevice?
        private let queue: MTLCommandQueue?
        private let pipeline: MTLRenderPipelineState?
        private var texture: MTLTexture?
        private var core: GBACore?
        var running = false

        override init() {
            // Metal 不可用（如 CI / 无 GPU 环境）时退化为空实现，避免崩溃。
            guard let dev = MTLCreateSystemDefaultDevice(),
                  let q = dev.makeCommandQueue(),
                  let lib = try? dev.makeLibrary(source: Self.shaderSource, options: nil),
                  let vs = lib.makeFunction(name: "vmain"),
                  let fs = lib.makeFunction(name: "fmain") else {
                self.device = nil
                self.queue = nil
                self.pipeline = nil
                super.init()
                return
            }
            self.device = dev
            self.queue = q
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.pipeline = try? dev.makeRenderPipelineState(descriptor: desc)
            super.init()
        }

        func attach(core: GBACore, view: MTKView) {
            self.core = core
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let core, let device, let queue, let pipeline,
                  let drawable = view.currentDrawable else { return }
            if running { core.step() }
            guard let frame = core.currentFrame() else { return }
            ensureTexture(width: frame.width, height: frame.height)
            guard let texture else { return }

            let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0),
                                  size: MTLSize(width: frame.width, height: frame.height, depth: 1))
            frame.rgba.withUnsafeBytes { ptr in
                texture.replace(region: region, mipmapLevel: 0,
                               withBytes: ptr.baseAddress!, bytesPerRow: frame.width * 4)
            }

            guard let pass = view.currentRenderPassDescriptor else { return }
            guard let commandBuffer = queue.makeCommandBuffer(),
                  let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }

        private func ensureTexture(width: Int, height: Int) {
            if texture?.width == width, texture?.height == height { return }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            desc.usage = .shaderRead
            texture = device?.makeTexture(descriptor: desc)
        }

        private static let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;
        struct VOut { float4 pos [[position]]; float2 uv; };
        constant float2 pos[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
        constant float2 uv[4]  = { float2(0,1), float2(1,1), float2(0,0), float2(1,0) };
        vertex VOut vmain(uint vid [[vertex_id]]) {
            VOut o; o.pos = float4(pos[vid], 0, 1); o.uv = uv[vid]; return o;
        }
        fragment half4 fmain(VOut i [[stage_in]], texture2d<half> tex [[texture(0)]]) {
            constexpr sampler s(filter::nearest, address::clamp_to_edge);
            return tex.sample(s, i.uv);
        }
        """
    }
}
